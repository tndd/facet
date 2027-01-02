import AppKit
import ApplicationServices

/// メニューバーアイコンの置き場所。
enum ShelfTier: String, CaseIterable {
    case bar, shelf, hidden

    var title: String {
        switch self {
        case .bar: return "メニューバー"
        case .shelf: return "二段目"
        case .hidden: return "完全に隠す"
        }
    }
}

struct ShelfFailure: LocalizedError {
    let message: String
    /// 利用者が操作中だったなど、時間をおけば成功しうる失敗。
    var isTemporary = false
    var errorDescription: String? { message }
}

/// 左側のアイコンを画面外へ押し出す、見えない仕切り。
@MainActor protocol ShelfSpacer: AnyObject {
    var length: CGFloat { get set }
    var windowID: CGWindowID? { get }
    func remove()
}

/// `ShelfEngine` が OS に触れる操作の一式。回帰テストでは模擬実装へ差し替える。
@MainActor struct ShelfSystem {
    /// - Parameter fresh: 覚えている位置を使わず、いちばん左に置く。
    var makeSpacer: (_ name: String, _ fresh: Bool) -> ShelfSpacer
    var list: @Sendable () -> [MenuIcon]
    var frame: (CGWindowID) -> CGRect?
    /// アイコンを、仕切りや別のアイコンの左または右の隣へ移す。
    var move: (_ icon: MenuIcon, _ neighbor: CGWindowID, _ left: Bool) async throws -> Void
    /// アイコンを押し、開いたメニューが閉じるまで待つ。
    var press: (_ icon: MenuIcon) async throws -> Void
    /// アイコンを置ける範囲（左上原点）。ノッチがある画面では右側だけ。
    var usableAreas: () -> [CGRect]

    /// - Parameter prefix: 仕切りの位置を覚える名前の頭。検証では本番と分ける。
    static func live(prefix: String = "FacetShelf") -> ShelfSystem {
        let pid = getpid()
        return ShelfSystem(
            makeSpacer: { StatusItemSpacer(name: prefix + $0, fresh: $1) },
            list: { StatusWindows.list(excludingPID: pid) },
            frame: { StatusWindows.frame($0) },
            move: { try await ShelfDrag.move($0, beside: $1, left: $2) },
            press: { try await ShelfPress.press($0) },
            usableAreas: {
                let height = NSScreen.screens.first?.frame.height ?? 0
                return NSScreen.screens.map { screen in
                    let left = screen.auxiliaryTopRightArea?.minX ?? screen.frame.minX
                    return CGRect(x: left, y: height - screen.frame.maxY, width: screen.frame.maxX - left, height: 60)
                }
            }
        )
    }
}

@MainActor private final class StatusItemSpacer: ShelfSpacer {
    private let item: NSStatusItem

    init(name: String, fresh: Bool) {
        // 覚えている位置がなければ、いちばん左に置く。
        let key = "NSStatusItem Preferred Position \(name)"
        if fresh || UserDefaults.standard.object(forKey: key) == nil {
            UserDefaults.standard.set(100_000, forKey: key)
        }
        item = NSStatusBar.system.statusItem(withLength: ShelfEngine.narrow)
        item.autosaveName = name
        item.button?.isEnabled = false
        item.button?.setAccessibilityElement(false)
    }

    var length: CGFloat {
        get { item.length }
        set { item.length = newValue }
    }

    var windowID: CGWindowID? {
        guard let number = item.button?.window?.windowNumber, number > 0 else { return nil }
        return CGWindowID(number)
    }

    func remove() { NSStatusBar.system.removeStatusItem(item) }
}

/// macOS 標準の「⌘ を押しながらドラッグ」を再現して、アイコンの並びを変える。
@MainActor enum ShelfDrag {
    /// カーソルを借りてよい状態か。操作の途中には割り込まない。
    static func userIsIdle() -> Bool {
        func since(_ type: CGEventType) -> TimeInterval {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
        }
        let held = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        return held.isEmpty
            && !CGEventSource.buttonState(.combinedSessionState, button: .left)
            && !CGEventSource.buttonState(.combinedSessionState, button: .right)
            && [.mouseMoved, .keyDown, .scrollWheel].allSatisfy { since($0) > 0.2 }
    }

    static func isPlaced(_ icon: CGRect, beside spacer: CGRect, left: Bool) -> Bool {
        abs(left ? icon.maxX - spacer.minX : icon.minX - spacer.maxX) <= 2
    }

    static func move(_ item: MenuIcon, beside spacer: CGWindowID, left: Bool) async throws {
        let icon = item.id
        guard AXIsProcessTrusted() else { throw ShelfFailure(message: "アイコンの移動にはアクセシビリティの許可が必要です") }
        for attempt in 0..<3 {
            if isPlaced(try await ShelfWait.stableFrame(icon), beside: try await ShelfWait.stableFrame(spacer), left: left) { return }
            let idleUntil = Date().addingTimeInterval(10)
            while !userIsIdle() {
                guard Date() < idleUntil else { throw ShelfFailure(message: "操作が続いているため、移動を見送りました", isTemporary: true) }
                try await Task.sleep(nanoseconds: 30_000_000)
            }
            // 待っている間に並びが変わることがあるので、掴む直前の位置を使う。
            guard let from = StatusWindows.frame(icon), let to = StatusWindows.frame(spacer) else { continue }
            // 行き過ぎると隣のアイコンまで越えるので、仕切りの端から少しずつ先へ伸ばす。
            let overshoot = CGFloat(attempt) * 6
            let x = left ? to.minX + 2 - overshoot : to.maxX - 2 + overshoot
            try await drag(icon, from: CGPoint(x: from.midX, y: from.midY), to: CGPoint(x: x, y: from.midY))
            let settled = Date().addingTimeInterval(0.6)
            while Date() < settled {
                if let a = StatusWindows.frame(icon), let b = StatusWindows.frame(spacer), isPlaced(a, beside: b, left: left) { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        throw ShelfFailure(message: "アイコンの移動を確認できませんでした")
    }

    /// アイコンの位置は macOS がカーソルとボタンを追って決めるので、対象のアプリだけにイベントを渡しても動かない。
    /// カーソルは数十ミリ秒だけ借りてすぐ元へ戻し、⌘ は掴む瞬間にだけ付ける。
    private static func drag(_ icon: CGWindowID, from: CGPoint, to: CGPoint) async throws {
        guard let source = CGEventSource(stateID: .privateState), let cursor = CGEvent(source: nil)?.location else {
            throw ShelfFailure(message: "移動の準備ができませんでした")
        }
        func post(_ type: CGEventType, _ point: CGPoint) {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
            event.flags = type == .leftMouseDown ? .maskCommand : []
            // Facet 自身の入力処理（ウインドウ移動や英数／かな）に拾わせない。
            event.setIntegerValueField(.eventSourceUserData, value: SystemActions.syntheticEventTag)
            for field in [CGEventField.mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowNumber] {
                event.setIntegerValueField(field, value: Int64(icon))
            }
            event.post(tap: .cgSessionEventTap)
        }
        CGDisplayHideCursor(CGMainDisplayID())
        defer {
            CGWarpMouseCursorPosition(cursor)
            CGDisplayShowCursor(CGMainDisplayID())
        }
        post(.leftMouseDown, from)
        // 途中で取り消されても、ボタンを押したままにはしない。
        defer { post(.leftMouseUp, to) }
        // ⌘ が要るのは掴む瞬間だけ。続く打鍵に混ざらないよう、すぐに外す。
        post(.leftMouseDragged, from)
        try await Task.sleep(nanoseconds: 16_000_000)
        let steps = 2
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y)
            post(.leftMouseDragged, point)
            try await Task.sleep(nanoseconds: 12_000_000)
        }
    }

    /// イベントの宛先ウインドウ。公開された名前がないので番号で指す。
    private static let windowNumber = CGEventField(rawValue: 0x33)!
}

@MainActor enum ShelfWait {
    static func stableFrame(_ id: CGWindowID) async throws -> CGRect {
        var last: CGRect?
        var since = Date()
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            let now = StatusWindows.frame(id)
            if now == nil || now != last { last = now; since = Date() }
            else if let now, Date().timeIntervalSince(since) >= 0.06 { return now }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        throw ShelfFailure(message: "メニューバーの位置を確認できませんでした")
    }
}

@MainActor enum ShelfPress {
    static func press(_ icon: MenuIcon) async throws {
        let frame = try await ShelfWait.stableFrame(icon.id)
        let pid = icon.pid
        let before = overlays(of: pid)
        // メニューを開くアプリは、閉じるまで応答を返さないことがある。
        let result = Task.detached(priority: .userInitiated) { pressElement(pid: pid, near: frame) }
        let appearBy = Date().addingTimeInterval(0.8)
        var opened = false
        while Date() < appearBy {
            if !overlays(of: pid).subtracting(before).isEmpty { opened = true; break }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        guard opened else {
            if await result.value == .noValue { throw ShelfFailure(message: "「\(icon.name)」を押せませんでした") }
            return
        }
        // 出しっぱなしのパネルを開くアプリもあるので、待ち続けない。
        let giveUp = Date().addingTimeInterval(60)
        var goneSince: Date?
        while Date() < giveUp {
            if overlays(of: pid).subtracting(before).isEmpty {
                if let goneSince, Date().timeIntervalSince(goneSince) > 0.15 { return }
                if goneSince == nil { goneSince = Date() }
            } else { goneSince = nil }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
    }

    /// メニューやポップオーバーなど、通常のウインドウより手前に出ているもの。
    static func overlays(of pid: pid_t) -> Set<CGWindowID> {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(windows.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let layer = window[kCGWindowLayer as String] as? Int, layer > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat], bounds["Height"] ?? 0 > 0 else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        })
    }

    nonisolated private static func pressElement(pid: pid_t, near frame: CGRect) -> AXError {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXExtrasMenuBarAttribute as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return .noValue }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(unsafeBitCast(bar, to: AXUIElement.self), kAXChildrenAttribute as CFString, &children)
        for child in children as? [AXUIElement] ?? [] {
            var value: CFTypeRef?
            var point = CGPoint.zero, size = CGSize.zero
            guard AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &value) == .success,
                  let position = value, AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &point),
                  AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &value) == .success,
                  let extent = value, AXValueGetValue(unsafeBitCast(extent, to: AXValue.self), .cgSize, &size) else { continue }
            if abs(point.x + size.width / 2 - frame.midX) < 4 {
                return AXUIElementPerformAction(child, kAXPressAction as CFString)
            }
        }
        return .noValue
    }
}
