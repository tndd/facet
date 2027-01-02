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
    var makeSpacer: (_ name: String) -> ShelfSpacer
    var list: @Sendable () -> [MenuIcon]
    var frame: (CGWindowID) -> CGRect?
    /// アイコンを、仕切りや別のアイコンの左または右の隣へ移す。
    var move: (_ icon: CGWindowID, _ spacer: CGWindowID, _ left: Bool) async throws -> Void
    /// アイコンを押し、開いたメニューが閉じるまで待つ。
    var press: (_ icon: MenuIcon) async throws -> Void
    /// アイコンを置ける範囲（左上原点）。ノッチがある画面では右側だけ。
    var usableAreas: () -> [CGRect]

    static func live() -> ShelfSystem {
        let pid = getpid()
        return ShelfSystem(
            makeSpacer: { StatusItemSpacer(name: $0) },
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

    init(name: String) {
        // 覚えている位置がなければ、いちばん左に置く。
        let key = "NSStatusItem Preferred Position \(name)"
        if UserDefaults.standard.object(forKey: key) == nil {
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
    static func userIsIdle() -> Bool {
        let held = CGEventSource.flagsState(.hidSystemState)
            .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        return held.isEmpty
            && !CGEventSource.buttonState(.hidSystemState, button: .left)
            && !CGEventSource.buttonState(.hidSystemState, button: .right)
    }

    #if DEBUG
    static var inputState: String {
        func state(_ id: CGEventSourceStateID) -> String {
            String(format: "0x%llx", CGEventSource.flagsState(id).rawValue) + (CGEventSource.buttonState(id, button: .left) ? "+左ボタン" : "")
        }
        return "hid=\(state(.hidSystemState)) session=\(state(.combinedSessionState))"
    }
    #endif

    static func isPlaced(_ icon: CGRect, beside spacer: CGRect, left: Bool) -> Bool {
        abs(left ? icon.maxX - spacer.minX : icon.minX - spacer.maxX) <= 2
    }

    static func move(_ icon: CGWindowID, beside spacer: CGWindowID, left: Bool) async throws {
        guard AXIsProcessTrusted() else { throw ShelfFailure(message: "アイコンの移動にはアクセシビリティの許可が必要です") }
        for attempt in 0..<3 {
            let from = try await ShelfWait.stableFrame(icon)
            let to = try await ShelfWait.stableFrame(spacer)
            if isPlaced(from, beside: to, left: left) { return }
            let idleUntil = Date().addingTimeInterval(3)
            while !userIsIdle() {
                guard Date() < idleUntil else { throw ShelfFailure(message: "マウスと修飾キーを離してから、もう一度お試しください") }
                try await Task.sleep(nanoseconds: 30_000_000)
            }
            // 行き過ぎると隣のアイコンまで越えるので、仕切りの端から少しずつ先へ伸ばす。
            let overshoot = CGFloat(attempt) * 6
            let x = left ? to.minX + 2 - overshoot : to.maxX - 2 + overshoot
            try await drag(from: CGPoint(x: from.midX, y: from.midY), to: CGPoint(x: x, y: from.midY))
            let settled = Date().addingTimeInterval(0.6)
            while Date() < settled {
                if let a = StatusWindows.frame(icon), let b = StatusWindows.frame(spacer), isPlaced(a, beside: b, left: left) { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        throw ShelfFailure(message: "アイコンの移動を確認できませんでした")
    }

    private static func drag(from: CGPoint, to: CGPoint) async throws {
        guard let source = CGEventSource(stateID: .hidSystemState), let cursor = CGEvent(source: nil)?.location else {
            throw ShelfFailure(message: "マウスの状態を取得できません")
        }
        func post(_ type: CGEventType, _ point: CGPoint) {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
        CGDisplayHideCursor(CGMainDisplayID())
        defer {
            CGWarpMouseCursorPosition(cursor)
            CGDisplayShowCursor(CGMainDisplayID())
        }
        func release() {
            post(.leftMouseUp, to)
            // ⌘ 付きのイベントだけで終えると、システムに ⌘ が押されたままの状態として残る。
            let clear = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: cursor, mouseButton: .left)
            clear?.flags = []
            clear?.post(tap: .cghidEventTap)
        }
        post(.leftMouseDown, from)
        // 途中で取り消されても、ボタンや ⌘ を押したままにはしない。
        defer { release() }
        try await Task.sleep(nanoseconds: 30_000_000)
        let steps = 10
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y))
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        try await Task.sleep(nanoseconds: 30_000_000)
    }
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
        var goneSince: Date?
        while true {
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
