#if DEBUG
import AppKit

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

    static func run(output: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var log = ""
        func say(_ text: String) {
            log += text + "\n"
            try? log.write(to: output, atomically: true, encoding: .utf8)
        }
        Task { @MainActor in
            let process = Process()
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--check-shelf-target"]
            try? process.run()
            let pid = process.processIdentifier
            let suite = "dev.tndd.Facet.shelf-probe"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            for name in ["FacetShelfInner", "FacetShelfOuter"] {
                UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position \(name)")
            }
            defer {
                process.terminate()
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
                try await step("aを二段目、bを完全に隠す", [a: .shelf, b: .hidden])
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
                try await step("入れ替え", [a: .hidden, b: .shelf])
                try await step("すべてバーへ", [a: .bar, b: .bar])
            } catch { say("エラー: \(error.localizedDescription)"); _ = await dump("エラー時") }
            await engine.shutdown()
            try? await Task.sleep(nanoseconds: 500_000_000)
            say("他のアイコンの並びは不変: \(before == others())")
        }
        app.run()
    }
}
#endif
