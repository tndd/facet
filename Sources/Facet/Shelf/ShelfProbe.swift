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
                NSColor.systemTeal.setFill(); rect.fill(); return true
            }))
            while !shelf.model.visible { await wait(4) }
            for id in shelf.model.items.prefix(6).enumerated() {
                shelf.model.move(id.element.id, to: id.offset < 4 ? .shelf : .hidden)
            }
            await wait(70); shot("1-開く途中"); await wait(600); shot("2-二段目")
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
