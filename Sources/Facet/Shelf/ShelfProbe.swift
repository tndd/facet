#if DEBUG
import AppKit
import SwiftUI

/// `--check-shelf`：自前のダミーアイコンだけを動かし、二段構えの収納が実機で成り立つかを調べる。
@MainActor enum ShelfProbe {
    private static let names = ["FacetProbeA", "FacetProbeB"]

    private final class Target: NSObject, NSMenuDelegate {
        func menuWillOpen(_ menu: NSMenu) {
            let timer = Timer(timeInterval: 0.8, repeats: false) { _ in MainActor.assumeIsolated { menu.cancelTracking() } }
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    static func runTarget() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let target = Target()
        let items = names.map { name -> NSStatusItem in
            UserDefaults.standard.set(100_000, forKey: "NSStatusItem Preferred Position \(name)")
            let item = NSStatusBar.system.statusItem(withLength: 6)
            item.autosaveName = name
            item.button?.title = String(name.last!)
            item.button?.setAccessibilityIdentifier(name)
            let menu = NSMenu()
            menu.addItem(withTitle: name, action: nil, keyEquivalent: "")
            menu.delegate = target
            item.menu = menu
            return item
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(0) }
        withExtendedLifetime((items, target)) { app.run() }
    }

    /// - Parameter resuming: 前回の検証が残したダミーの pid。指定すると、再起動後に置き場所が戻るかを調べる。
    static func run(output: URL, resuming: pid_t? = nil, leaving: Bool = false) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var log = ""
        func say(_ text: String) {
            log += text + "\n"
            try? log.write(to: output, atomically: true, encoding: .utf8)
        }
        Task { @MainActor in
            let pid: pid_t
            if let resuming { pid = resuming } else {
                let process = Process()
                process.executableURL = Bundle.main.executableURL
                process.arguments = ["--check-shelf-target"]
                try? process.run()
                pid = process.processIdentifier
            }
            let suite = "dev.tndd.Facet.shelf-probe"
            let defaults = UserDefaults(suiteName: suite)!
            if resuming == nil {
                defaults.removePersistentDomain(forName: suite)
                for name in ["FacetShelfInner", "FacetShelfOuter"] {
                    UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position \(name)")
                }
            }
            defer {
                if leaving { exit(0) }
                kill(pid, SIGTERM)
                defaults.removePersistentDomain(forName: suite)
                for name in names + ["FacetShelfInner", "FacetShelfOuter"] {
                    UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position \(name)")
                }
                exit(0)
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            say("アクセシビリティ: \(AXIsProcessTrusted())")
            let others = { StatusWindows.list().filter { $0.pid != pid && $0.pid != getpid() }.map { "\($0.id)@\(Int($0.frame.minX))" } }
            let before = others()
            var system = ShelfSystem.live()
            system.list = { StatusWindows.list().filter { $0.pid == pid } }
            let engine = ShelfEngine(defaults: defaults, system: system)
            @MainActor func dump(_ title: String) async -> [ShelfItem] {
                let items = await engine.items()
                say("\(title): " + items.map { "\($0.icon.detail) \($0.tier.rawValue) x=\(Int($0.icon.frame.minX))" }.joined(separator: " / "))
                return items
            }
            do {
                var items = await dump("初期")
                guard items.count == 2 else { say("ダミーが見つからない"); return }
                let a = items[0].id, b = items[1].id
                @MainActor func step(_ title: String, _ plan: [CGWindowID: ShelfTier]) async throws {
                    let start = Date()
                    try await engine.apply(plan)
                    let seconds = Date().timeIntervalSince(start)
                    items = await dump("\(title) \(String(format: "%.2f", seconds))秒")
                    let ok = items.allSatisfy { plan[$0.id] == $0.tier }
                    say(ok ? "  → 成功" : "  → 失敗")
                }
                if resuming != nil {
                    let start = Date()
                    try await engine.reconcile()
                    items = await dump("再起動後の復元 \(String(format: "%.2f", Date().timeIntervalSince(start)))秒")
                    say(items.filter { $0.tier == .shelf }.count == 1 && items.filter { $0.tier == .hidden }.count == 1 ? "  → 成功" : "  → 失敗")
                    try await step("すべてバーへ", [a: .bar, b: .bar])
                    say("終了")
                    return
                }
                try await step("aを二段目、bを完全に隠す", [a: .shelf, b: .hidden])
                if leaving {
                    await engine.shutdown()
                    say("pid=\(pid)")
                    return
                }
                let shelf = items.first { $0.tier == .shelf }!
                let watcher = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                    let menus = windows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) > 25 }
                    say("  開いたメニュー: \(menus.map { $0[kCGWindowBounds as String]! })")
                    _ = await dump("  押している間")
                }
                let start = Date()
                try await engine.press(shelf) { say("  戻った位置: \($0.values.map { Int($0.minX) })") }
                await watcher.value
                _ = await dump("押し終わり \(String(format: "%.2f", Date().timeIntervalSince(start)))秒")
                for round in 1...4 {
                    try await step("入れ替え\(round)", round % 2 == 1 ? [a: .hidden, b: .shelf] : [a: .shelf, b: .hidden])
                    say("  残った入力状態: " + ShelfDrag.inputState + (ShelfDrag.userIsIdle() ? "" : " → 失敗"))
                }
                try await step("すべてバーへ", [a: .bar, b: .bar])

                // 画面側の処理も通す：開く → 整理 → 完了 → 閉じる → 開く → 押す。
                let screenSide = ShelfCoordinator(engine: engine)
                let screen = NSScreen.screens[0]
                let icon = NSRect(x: screen.frame.maxX - 300, y: screen.frame.maxY - 37, width: 40, height: 37)
                @MainActor func until(_ title: String, _ seconds: Double, _ done: @MainActor () -> Bool) async {
                    let start = Date()
                    while !done(), Date().timeIntervalSince(start) < seconds { try? await Task.sleep(nanoseconds: 20_000_000) }
                    say("画面 \(title): \(done() ? "成功" : "失敗") \(String(format: "%.2f", Date().timeIntervalSince(start)))秒 \(screenSide.model.message ?? "")")
                }
                @MainActor func panelVisible() -> Bool { NSApp.windows.contains { $0 is NSPanel && $0.isVisible } }
                screenSide.open(under: icon, on: screen, from: nil)
                await until("開く", 2) { screenSide.model.stage == .shelf && panelVisible() }
                screenSide.edit()
                screenSide.model.move(a, to: .shelf)
                screenSide.model.move(b, to: .hidden)
                screenSide.finishEditing()
                await until("完了で置き場所が変わる", 6) { !screenSide.model.isBusy && screenSide.storedCount == 1 }
                screenSide.close()
                await until("閉じる", 2) { !panelVisible() }
                screenSide.open(under: icon, on: screen, from: nil)
                await until("再び開く", 2) { screenSide.model.stage == .shelf && screenSide.model.ids(in: .shelf) == [a] }
                screenSide.press(screenSide.model.items.first { $0.id == a }!)
                await until("押すとバーへ変形する", 2) { if case .flight = screenSide.model.stage { return true } else { return false } }
                await until("メニューが閉じたら片付く", 4) { !screenSide.isOpen && !panelVisible() && !engine.isBusy }
                try await engine.apply([a: .bar, b: .bar])
            } catch { say("エラー: \(error.localizedDescription) " + ShelfDrag.inputState); _ = await dump("エラー時") }
            await engine.shutdown()
            try? await Task.sleep(nanoseconds: 500_000_000)
            say("他のアイコンの並びは不変: \(before == others())")
        }
        app.run()
    }

    /// `--check-shelf-real`：本物の「収納」ボタンから開き、他社製アイコンを1個だけ移して元の並びへ戻す。
    /// 起動中の Facet は先に終了させておく。
    static func runReal(folder: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var log = ""
        func say(_ text: String) {
            log += text + "\n"
            try? log.write(to: folder.appendingPathComponent("real.log"), atomically: true, encoding: .utf8)
        }
        Task { @MainActor in
            let state = AppState()
            let controller = StatusItemController(state: state) { _ in say("設定画面を開こうとした → 失敗") }
            controller.applyMode()
            let shelf = state.shelf
            let savedTiers = UserDefaults.standard.object(forKey: "facet.shelf.tiers")
            let savedOrder = UserDefaults.standard.object(forKey: "facet.shelf.order")
            @MainActor func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
            @MainActor func until(_ title: String, _ seconds: Double, _ done: @MainActor () -> Bool) async -> Bool {
                let start = Date()
                while !done(), Date().timeIntervalSince(start) < seconds { await pause(0.02) }
                let ok = done()
                say("\(title): \(ok ? "成功" : "失敗") \(String(format: "%.2f", Date().timeIntervalSince(start)))秒 \(shelf.model.message ?? "")")
                return ok
            }
            @MainActor func panel() -> NSWindow? { NSApp.windows.first { $0 is NSPanel && $0.isVisible && $0.level == .popUpMenu && $0.frame.height > 300 } }
            @MainActor func shot(_ name: String) {
                guard let window = panel(), let screen = window.screen,
                      let image = CGWindowListCreateImage(CGRect(x: screen.frame.maxX - 760, y: 0, width: 760, height: 420),
                                                          .optionIncludingWindow, CGWindowID(window.windowNumber), .nominalResolution) else { return }
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent(name + ".png"))
            }
            /// 画面に出ている他社・標準アイコンの並び（左から）。
            @MainActor func order() -> [String] {
                StatusWindows.list(excludingPID: getpid()).filter { $0.frame.minX >= 0 }.map { "\($0.bundleID)#\($0.id)" }
            }
            @MainActor func openFromPopover(_ title: String) async -> Bool {
                let parts = controller.probeParts
                parts.button?.performClick(nil)
                await pause(0.6)
                func find(_ view: NSView) -> ControlCenterPillButton? {
                    if let pill = view as? ControlCenterPillButton, pill.title.hasPrefix("収納") { return pill }
                    return view.subviews.lazy.compactMap(find).first
                }
                guard let pill = find(parts.dashboard), parts.dashboard.window != nil else { say("\(title): ポップオーバーの「収納」が無い → 失敗"); return false }
                guard pill.accessibilityPerformPress() else { return false }
                return await until("\(title)（「収納」ボタン → 二段目）", 2) { shelf.model.stage == .shelf && panel() != nil }
            }

            await pause(1.5)
            say("アクセシビリティ: \(AXIsProcessTrusted())")
            let before = order()
            say("開始前の並び: \(before.joined(separator: " "))")
            let icons = StatusWindows.list(excludingPID: getpid())
            guard let target = icons.first(where: { !$0.isMacStandard && $0.protectedReason == nil && $0.stableKey != nil && $0.frame.minX >= 0 && $0.frame.width < 60 }) else {
                say("移せる他社製アイコンが無い"); exit(1)
            }
            say("対象: \(target.name)")
            guard let other = icons.first(where: { $0.isMacStandard && $0.protectedReason == nil && $0.frame.minX >= 0 }) else {
                say("移せる標準アイコンが無い"); exit(1)
            }
            say("相方: \(other.shelfLabel)")
            let a = target.id, b = other.id
            var original: [CGWindowID] = []

            /// 整理画面で並べ替えて「完了」し、画面の並びと実際の並びが一致するかを調べる。
            @MainActor func arrange(_ title: String, _ change: () -> Void) async {
                shelf.edit()
                await pause(0.5)
                change()
                let wanted = ShelfTier.allCases.map { shelf.model.ids(in: $0) }
                shelf.finishEditing()
                _ = await until("\(title) の適用", 10) { !shelf.model.isBusy }
                await pause(0.8)
                let actual = await shelf.engine.items().filter { $0.icon.protectedReason == nil }
                let real = ShelfTier.allCases.map { tier in actual.filter { $0.tier == tier }.map(\.id) }
                say("  画面 \(wanted) / 実際 \(real) → \(wanted == real && shelf.model.message == nil ? "一致" : "失敗")")
            }

            let parts = controller.probeParts
            parts.button?.performClick(nil)
            await pause(0.6)
            func find(_ view: NSView) -> ControlCenterPillButton? {
                if let pill = view as? ControlCenterPillButton, pill.title.hasPrefix("収納") { return pill }
                return view.subviews.lazy.compactMap(find).first
            }
            _ = find(parts.dashboard)?.accessibilityPerformPress()
            var elapsed = 0.0
            for (index, moment) in [0.06, 0.12, 0.2, 0.8].enumerated() {
                await pause(moment - elapsed); elapsed = moment
                shot("開く-\(index + 1)")
            }
            original = shelf.model.ids(in: .bar)
            say("最初の並び: \(original)")
            if !original.isEmpty {
                await arrange("バーの中で並び替え") { shelf.model.move(a, to: .bar, at: 2) }
                await arrange("2個を二段目へ") { shelf.model.move(a, to: .shelf); shelf.model.move(b, to: .shelf) }
                shot("整理後の二段目")
                await arrange("二段目の中で並び替え") { shelf.model.move(b, to: .shelf, at: 0) }
                await arrange("完全に隠すへ逆順で") { shelf.model.move(a, to: .hidden); shelf.model.move(b, to: .hidden) }
                await arrange("元の場所へ戻す") {
                    for id in [b, a].sorted(by: { original.firstIndex(of: $0)! < original.firstIndex(of: $1)! }) {
                        shelf.model.move(id, to: .bar, at: original.firstIndex(of: id)!)
                    }
                }
                // 面の外を実際にクリックする。
                let source = CGEventSource(stateID: .hidSystemState)
                let cursor = CGEvent(source: nil)?.location ?? .zero
                for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: 200, y: 400), mouseButton: .left)?.post(tap: .cghidEventTap)
                    await pause(0.05)
                }
                CGWarpMouseCursorPosition(cursor)
                _ = await until("面の外のクリックで閉じる", 2) { !shelf.isOpen && panel() == nil }
            }
            await shelf.shutdown()
            await pause(1)
            let after = order()
            say("終了後の並び: \(after.joined(separator: " "))")
            say("並びは開始前と同じ: \(before == after)")
            UserDefaults.standard.set(savedTiers, forKey: "facet.shelf.tiers")
            UserDefaults.standard.set(savedOrder, forKey: "facet.shelf.order")
            say("終了")
            exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 75) { say("時間切れ"); exit(1) }
        app.run()
    }

    /// `--check-shelf-ui`：見本のアイコンで各状態と変形の途中を画像に残す。本物のアイコンは動かさない。
    static func runUI(folder: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            var icons = StatusWindows.list(excludingPID: getpid()).filter { $0.protectedReason == nil }
            for index in icons.count..<max(icons.count, 7) {
                icons.append(MenuIcon(id: CGWindowID(900_000 + index), pid: 0, bundleID: "probe.\(index)", name: "見本\(index)",
                                      detail: "", frame: CGRect(x: CGFloat(1_000 + index * 24), y: 0, width: 24, height: 37), stableKey: nil))
            }
            final class Spacer: ShelfSpacer {
                var length: CGFloat = 1
                var windowID: CGWindowID? { nil }
                func remove() {}
            }
            let fixed = icons
            let system = ShelfSystem(makeSpacer: { _ in Spacer() }, list: { fixed }, frame: { _ in nil },
                                     move: { _, _, _ in }, press: { _ in }, usableAreas: { [] })
            let shelf = ShelfCoordinator(engine: ShelfEngine(defaults: UserDefaults(suiteName: "dev.tndd.Facet.shelf-probe")!, system: system))
            @MainActor func shot(_ name: String) {
                let area = CGRect(x: NSScreen.screens[0].frame.maxX - 760, y: 0, width: 760, height: 460)
                guard let window = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }),
                      let image = CGWindowListCreateImage(area, .optionIncludingWindow, CGWindowID(window.windowNumber), .nominalResolution) else { return }
                let rep = NSBitmapImageRep(cgImage: image)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
            }
            func wait(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
            let screen = NSScreen.screens[0]
            let top = screen.frame.maxY
            let facet = NSRect(x: screen.frame.maxX - 260, y: top - 37, width: 40, height: 37)
            shelf.open(under: facet, on: screen, from: (NSRect(x: facet.midX - 141, y: top - 37 - 420, width: 282, height: 410), NSImage(size: NSSize(width: 282, height: 410), flipped: false) { rect in
                NSColor.systemTeal.setFill(); rect.fill()
                // 引き伸ばされると楕円になるので、歪みが画像で分かる。
                NSColor.white.setFill()
                for row in 0..<6 { for column in 0..<4 {
                    NSBezierPath(ovalIn: NSRect(x: 16 + column * 68, y: 16 + row * 68, width: 40, height: 40)).fill()
                } }
                return true
            }))
            // 実際と同じように、変形が始まる前に置き場所を決めておく。
            while shelf.model.items.isEmpty { await wait(1) }
            for id in shelf.model.items.prefix(6).enumerated() {
                shelf.model.move(id.element.id, to: id.offset < 4 ? .shelf : .hidden)
            }
            await wait(90); shot("1-開く途中"); await wait(600); shot("2-二段目")
            shelf.edit(); await wait(90); shot("3-整理へ変形中"); await wait(600); shot("4-整理")
            withAnimation(ShelfMotion.morph(false)) { shelf.model.stage = .shelf }
            await wait(600)
            let frames = Dictionary(uniqueKeysWithValues: shelf.model.ids(in: .shelf).enumerated().map {
                ($0.element, CGRect(x: facet.minX - 130 + CGFloat($0.offset) * 30, y: 0, width: 30, height: 37))
            })
            withAnimation(ShelfMotion.morph(false)) { shelf.model.stage = .flight(frames) }
            await wait(110); shot("5-バーへ戻る途中")
            exit(0)
        }
        app.run()
    }
}
#endif
