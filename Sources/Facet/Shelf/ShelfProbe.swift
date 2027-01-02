#if DEBUG
import AppKit
import SwiftUI

/// `--check-shelf`：自前のダミーアイコンだけを動かし、二段構えの収納が実機で成り立つかを調べる。
///
/// 稼働中の Facet を終了させず、本物のアイコンと本番の設定には触れない。カーソルは、手が止まっているときにだけ一瞬借りる。
@MainActor enum ShelfProbe {
    private static let names = ["FacetProbeA", "FacetProbeB"]
    private static let suite = "dev.tndd.Facet.shelf-probe"
    private static let spacerPrefix = "FacetProbeSpacer"

    /// 押すと、キー入力を奪わない小さな面を少しの間だけ出す。
    @MainActor private final class Target: NSObject {
        @objc func pressed(_ sender: NSStatusBarButton) {
            let panel = NSPanel(contentRect: NSRect(x: 40, y: 40, width: 60, height: 20), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .popUpMenu
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { panel.orderOut(nil) }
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
            item.button?.target = target
            item.button?.action = #selector(Target.pressed(_:))
            return item
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { exit(0) }
        withExtendedLifetime((items, target)) { app.run() }
    }

    /// 操作の邪魔をしていた時間を、別スレッドで細かく測る。
    private final class Disturbance: @unchecked Sendable {
        private let lock = NSLock()
        private var running = true
        private var command = 0.0, away = 0.0, longest = 0.0
        private let home = CGEvent(source: nil)?.location ?? .zero

        func start() {
            Thread.detachNewThread { [self] in
                var last = ProcessInfo.processInfo.systemUptime, run = 0.0
                while lock.withLock({ running }) {
                    usleep(300)
                    let now = ProcessInfo.processInfo.systemUptime, step = now - last
                    last = now
                    let held = [CGEventSourceStateID.combinedSessionState, .hidSystemState].contains { CGEventSource.flagsState($0).contains(.maskCommand) }
                    let moved = CGEvent(source: nil).map { hypot($0.location.x - home.x, $0.location.y - home.y) > 1 } ?? false
                    run = moved ? run + step : 0
                    lock.withLock {
                        if held { command += step }
                        if moved { away += step }
                        longest = max(longest, run)
                    }
                }
            }
        }

        func stop() -> String {
            lock.withLock {
                running = false
                return String(format: "⌘ %.1fms カーソル 計%.0fms・最長%.0fms", command * 1_000, away * 1_000, longest * 1_000)
            }
        }
    }

    static func run(output: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var log = ""
        func say(_ text: String) {
            log += text + "\n"
            try? log.write(to: output, atomically: true, encoding: .utf8)
        }
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--check-shelf-target"]
        try? process.run()
        let pid = process.processIdentifier
        let defaults = UserDefaults(suiteName: suite)!
        func cleanUp() {
            kill(pid, SIGTERM)
            defaults.removePersistentDomain(forName: suite)
            for name in names + ["Inner", "Outer"].map({ spacerPrefix + $0 }) {
                UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position \(name)")
            }
        }
        defaults.removePersistentDomain(forName: suite)
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) { say("時間切れ → 失敗"); cleanUp(); exit(1) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            say("アクセシビリティ: \(AXIsProcessTrusted())")
            let others = { StatusWindows.list().filter { $0.pid != pid && $0.pid != getpid() }.map { "\($0.name)#\($0.id)" } }
            let before = others()
            var system = ShelfSystem.live(prefix: spacerPrefix)
            system.list = { StatusWindows.list().filter { $0.pid == pid } }
            var engine = ShelfEngine(defaults: defaults, system: system)
            @MainActor func dump(_ title: String) async -> [ShelfItem] {
                let items = await engine.items()
                say("\(title): " + items.map { "\($0.icon.detail) \($0.tier.rawValue) x=\(Int($0.icon.frame.minX))" }.joined(separator: " / "))
                return items
            }
            do {
                var items = await dump("初期")
                guard items.count == 2 else { say("ダミーが見つからない → 失敗"); cleanUp(); exit(1) }
                let a = items[0].id, b = items[1].id
                @MainActor func step(_ title: String, _ plan: [CGWindowID: ShelfTier], order: [CGWindowID]? = nil) async throws {
                    let start = Date(), disturbance = Disturbance()
                    disturbance.start()
                    defer { _ = disturbance.stop() }
                    try await engine.apply(plan, order: order)
                    let cost = disturbance.stop()
                    items = await dump("\(title) \(String(format: "%.2f", Date().timeIntervalSince(start)))秒")
                    let placed = items.allSatisfy { plan[$0.id] == $0.tier } && (order == nil || items.map(\.id) == order)
                    say("  → \(placed ? "成功" : "失敗") \(cost) ⌘の残り \(CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) ? "あり → 失敗" : "なし")")
                }
                try await step("バーの中で並び替え", [a: .bar, b: .bar], order: [b, a])
                try await step("aを二段目、bを完全に隠す", [a: .shelf, b: .hidden])
                try await engine.press(items.first { $0.tier == .shelf }!) { say("  押すために戻った位置: \($0.values.map { Int($0.minX) })") }
                _ = await dump("押し終わり")
                try await step("入れ替え", [a: .hidden, b: .shelf])
                try await step("二段目に並べる", [a: .shelf, b: .shelf], order: [b, a])

                // 起動し直した後と同じ状態から、覚えた置き場所へ戻す。
                let tiers = defaults.object(forKey: "facet.shelf.tiers")
                try await engine.apply([a: .bar, b: .bar])
                defaults.set(tiers, forKey: "facet.shelf.tiers")
                engine = ShelfEngine(defaults: defaults, system: system)
                try await engine.reconcile()
                let restored = await engine.items()
                say("起動時の復元: \(restored.map(\.tier.rawValue)) → \(restored.allSatisfy { $0.tier == .shelf } ? "成功" : "失敗")")
                try await engine.apply([a: .bar, b: .bar])

                // 画面側の処理も通す。面は出すが、クリックもキー入力も受け取らせない。
                let screenSide = ShelfCoordinator(engine: engine)
                screenSide.takesInput = false
                let screen = NSScreen.screens[0]
                let icon = NSRect(x: screen.frame.maxX - 300, y: screen.frame.maxY - 37, width: 40, height: 37)
                @MainActor func until(_ title: String, _ seconds: Double, _ done: @MainActor () -> Bool) async {
                    let start = Date()
                    while !done(), Date().timeIntervalSince(start) < seconds { try? await Task.sleep(nanoseconds: 20_000_000) }
                    say("画面 \(title): \(done() ? "成功" : "失敗") \(String(format: "%.2f", Date().timeIntervalSince(start)))秒 \(screenSide.model.message ?? "")")
                }
                @MainActor func panelVisible() -> Bool { NSApp.windows.contains { $0 is NSPanel && $0.isVisible } }
                screenSide.open(under: icon, on: screen)
                await until("開く", 2) { screenSide.model.stage == .shelf && panelVisible() }
                screenSide.edit()
                screenSide.model.move(a, to: .shelf)
                screenSide.model.move(b, to: .bar)
                screenSide.finishEditing()
                await until("完了で置き場所が変わる", 6) { !screenSide.model.isBusy && screenSide.storedCount == 1 }
                screenSide.dismiss()
                await until("外側クリックの処理で閉じる", 2) { !panelVisible() }
                screenSide.open(under: icon, on: screen)
                await until("再び開く", 2) { screenSide.model.stage == .shelf && screenSide.model.ids(in: .shelf) == [a] }
                // ⌘ドラッグ。本物のカーソルと入力は使わず、面がバーの上でいちばん手前にあることと、受け取った後の動きを分けて確かめる。
                if let panel = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }), let from = StatusWindows.frame(b) {
                    let tray = screenSide.model.surface
                    let start = NSPoint(x: from.midX - panel.frame.minX, y: panel.frame.height - from.midY)
                    // 面は左へ1つ分広がるので、今の左端の少し外が先頭になる。
                    let end = NSPoint(x: tray.minX - 10, y: panel.frame.height - tray.midY)
                    panel.ignoresMouseEvents = false
                    try await Task.sleep(nanoseconds: 100_000_000)
                    let front = NSWindow.windowNumber(at: panel.convertPoint(toScreen: start), belowWindowWithWindowNumber: 0)
                    say("  バーの上で面が手前: \(front == panel.windowNumber ? "成功" : "失敗")")
                    for (type, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
                        NSEvent.mouseEvent(with: type, location: point, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map(panel.sendEvent)
                        try await Task.sleep(nanoseconds: 15_000_000)
                    }
                }
                await until("⌘ドラッグで二段目に入る", 6) { !screenSide.model.isBusy && screenSide.model.ids(in: .shelf) == [b, a] && screenSide.storedCount == 2 }
                say("  二段目の並び: \(screenSide.model.ids(in: .shelf).map { $0 == a ? "a" : "b" }) \(screenSide.storedCount)件")
                // 二段目からメニューバーの左端へ戻す。並びは［b, a］の b だけが出る。
                if let held = screenSide.model.items.first(where: { $0.id == b }), let bar = StatusWindows.list().filter({ $0.frame.minX > 0 && $0.pid != getpid() }).first {
                    let tray = screenSide.model.surface
                    screenSide.lift(held, at: CGPoint(x: tray.minX + 20, y: tray.midY))
                    screenSide.drop(at: CGPoint(x: bar.frame.minX + 2, y: 18))
                }
                await until("二段目からバーへ戻す", 6) { !screenSide.model.isBusy && screenSide.model.ids(in: .bar) == [b] && screenSide.model.ids(in: .shelf) == [a] && screenSide.storedCount == 1 }
                screenSide.press(screenSide.model.items.first { $0.id == a }!)
                await until("押すとバーへ変形する", 2) { if case .flight = screenSide.model.stage { return true } else { return false } }
                await until("面が消えたら片付く", 4) { !screenSide.isOpen && !panelVisible() && !engine.isBusy }
                try await engine.apply([a: .bar, b: .bar])
            } catch { say("エラー: \(error.localizedDescription) → 失敗"); _ = await dump("エラー時") }
            await engine.shutdown()
            try? await Task.sleep(nanoseconds: 500_000_000)
            let after = others()
            say("他のアイコンの並びは不変: \(before == after)" + (before == after ? "" : " → 失敗 \(before) → \(after)"))
            say("終了")
            cleanUp()
            exit(0)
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
            let system = ShelfSystem(makeSpacer: { _, _ in Spacer() }, list: { fixed }, frame: { _ in nil },
                                     move: { _, _, _ in }, press: { _ in }, usableAreas: { [] })
            let shelf = ShelfCoordinator(engine: ShelfEngine(defaults: UserDefaults(suiteName: suite)!, system: system))
            shelf.takesInput = false
            @MainActor func shot(_ name: String) {
                let area = CGRect(x: NSScreen.screens[0].frame.maxX - 760, y: 0, width: 760, height: 460)
                guard let window = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible && $0.frame.width > 1_000 }),
                      let image = CGWindowListCreateImage(area, .optionIncludingWindow, CGWindowID(window.windowNumber), .nominalResolution) else { return }
                let rep = NSBitmapImageRep(cgImage: image)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
            }
            func wait(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
            let screen = NSScreen.screens[0]
            let top = screen.frame.maxY
            let facet = NSRect(x: screen.frame.maxX - 260, y: top - 37, width: 40, height: 37)
            // いつもの画面から二段目へ変わる間を続けて撮る。背後が透ける素材の明るさは画面そのものを撮らないと写らないので、
            // 許可があるときは、見本の下敷きを置いた範囲だけを画面から撮る。
            let onScreen = CGPreflightScreenCaptureAccess()
            let dashboard = DashboardPopoverView()
            shelf.dashboard = dashboard
            shelf.resizeDashboard(dashboard.size)
            let backdrop = NSPanel(contentRect: NSRect(x: facet.midX - 260, y: top - 37 - 480, width: 440, height: 480), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            backdrop.level = .statusBar
            backdrop.backgroundColor = .systemIndigo
            backdrop.ignoresMouseEvents = true
            backdrop.orderFrontRegardless()
            shelf.openDashboard(under: facet, on: screen, preparesShelf: true)
            await wait(700)
            let face = shelf.model.surface
            let crop = CGRect(x: screen.frame.minX + face.minX, y: face.minY, width: face.width, height: face.height)
            func panels() -> [Int] { NSApp.windows.filter { $0.isVisible && $0 !== backdrop }.map(\.windowNumber).sorted() }
            let windowsBefore = panels()
            var film: [(ms: Int, image: CGImage, windows: [Int])] = []
            let began = Date()
            let filming = Task { @MainActor in
                while Date().timeIntervalSince(began) < 0.6 {
                    let now = panels()
                    let image = onScreen ? CGWindowListCreateImage(crop, .optionOnScreenOnly, kCGNullWindowID, .nominalResolution)
                        : CGWindowListCreateImage(crop, .optionIncludingWindow, CGWindowID(now.first ?? 0), .nominalResolution)
                    if let image { film.append((Int(Date().timeIntervalSince(began) * 1_000), image, now)) }
                    await wait(6)
                }
            }
            await wait(40)
            shelf.openShelf()
            // 実際と同じように、変形が始まる前に置き場所を決めておく。
            while shelf.model.items.isEmpty { await wait(1) }
            for id in shelf.model.items.prefix(6).enumerated() {
                shelf.model.move(id.element.id, to: id.offset < 4 ? .shelf : .hidden)
            }
            await filming.value
            // 変形の間もずっと面の中にあり、文字やアイコンの載らない点の明るさ。
            func tone(_ image: CGImage) -> String {
                let color = NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2 - 10, y: 5)?.usingColorSpace(.deviceRGB)
                return color.map { String(format: "%.3f α%.2f", ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3, $0.alphaComponent) } ?? "-"
            }
            let report = "画面から撮影: \(onScreen)\n" + film.map { "\($0.ms)ms \(tone($0.image)) 窓は同じ: \($0.windows == windowsBefore)" }.joined(separator: "\n") + "\n"
            try? report.write(to: folder.appendingPathComponent("film.txt"), atomically: true, encoding: .utf8)
            for (index, frame) in film.enumerated() {
                try? NSBitmapImageRep(cgImage: frame.image).representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent(String(format: "film-%02d-%03dms.png", index, frame.ms)))
            }
            shot("2-二段目")
            if let id = shelf.model.ids(in: .bar).first {
                let over = CGPoint(x: shelf.model.surface.midX - 40, y: shelf.model.surface.midY)
                shelf.model.beginIncoming(id, at: over)
                shelf.carry(to: over)
                await wait(500); shot("2b-⌘ドラッグで運ぶ途中")
                shelf.model.endIncoming(keep: false)
            }
            if let id = shelf.model.ids(in: .shelf).first {
                let over = CGPoint(x: facet.minX - 60, y: 18)
                shelf.model.beginIncoming(id, at: over)
                shelf.model.moveIncoming(to: over)
                withAnimation(ShelfMotion.morph(false)) { shelf.model.previewIncoming(at: .bar(0)) }
                shelf.model.barMark = over.x
                await wait(500); shot("2c-バーへ戻す途中")
                shelf.model.endIncoming(keep: false)
            }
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
