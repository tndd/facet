#if DEBUG
import AppKit
import FacetCore
import MonitorCore
import ServiceManagement

/// 本番の設定・履歴を使わず、アプリ層の非同期処理を実際のファイルで検証する。
@MainActor
func runRegressionTests() throws {
    let suites: [(String, @MainActor (URL) throws -> Void)] = [
        ("input", { _ in testInput(); testKeyMapping(); testKeyMappingNeedsTap(); testLoginLaunch(); testLoginItemIssue(); testMouseMonitor() }),
        ("clipboard", testClipboard),
        ("terminal", testTerminal),
        ("launcher", { testLauncherPlacement(); try testLauncher(root: $0) }),
        ("notes", { try testNotes(root: $0); try testNoteConflict(root: $0) }),
        ("board", testNotesBoard),
        ("drawer", testDrawer),
        ("shelf", { _ in testShelf() }),
        ("telemetry", testTelemetry),
        ("antiSleepDisplay", { _ in testAntiSleepDisplay() })
    ]
    let selected = Set(CommandLine.arguments.dropFirst(2))
    guard selected.isSubset(of: suites.map(\.0)) else {
        fputs("Usage: Facet --regression-tests [\(suites.map(\.0).joined(separator: " "))]\n", stderr)
        exit(2)
    }
    for (name, run) in suites where selected.isEmpty || selected.contains(name) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let elapsed = try ContinuousClock().measure { try run(root) }
        print("app/\(name): \(elapsed)")
    }
    print("アプリ層の回帰テスト成功")
}

@MainActor
private func testInput() {
    precondition(ForceTouchMonitor.gestureType == 29 && ForceTouchMonitor.gestureType != NSEvent.EventType.pressure.rawValue)
    for symbol in ["+", "=", "＋", "＝"] { precondition(BoardZoom.step(symbol) == 5) }
    for symbol in ["-", "−", "－"] { precondition(BoardZoom.step(symbol) == -5) }
    precondition(BoardZoom.step("f") == nil && BoardZoom.percent(1.15) == 115)
}

/// `hidutil` を実行せず、適用が失敗した後でも終了時に割当を解除することを確認する。
@MainActor
private func testKeyMapping() {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        var succeeds = true
        func set(_ json: String) -> Bool { lock.withLock { list.append(json); return succeeds } }
        var all: [String] { lock.withLock { list } }
    }
    let calls = Calls()
    let mapper = FunctionKeyMapper(setMapping: { json, _ in calls.set(json) })
    var config = AppConfig()
    mapper.apply(config: config)
    spin { calls.all.count == 1 && !mapper.hardwareHandledKeyCodes.isEmpty }
    calls.succeeds = false
    mapper.apply(config: config, force: true)
    spin { calls.all.count == 2 && mapper.hardwareHandledKeyCodes.isEmpty }
    calls.succeeds = true
    mapper.resetSync()
    precondition(calls.all.count == 3 && calls.all.last == "{\"UserKeyMapping\":[]}", "失敗後も割当を解除する")
    // 解除できた後は、何も割り当てない設定で OS の割当を上書きしない。
    config.remapTopRowWithoutFn = false
    mapper.apply(config: config)
    mapper.resetSync()
    precondition(calls.all.count == 3)
}

/// アクセシビリティ未許可（タップなし）では割り当てず、失ったら解除する。
@MainActor
private func testKeyMappingNeedsTap() {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func set(_ json: String) -> Bool { lock.withLock { list.append(json); return true } }
        var all: [String] { lock.withLock { list } }
    }
    let calls = Calls()
    let mapper = FunctionKeyMapper(setMapping: { json, _ in calls.set(json) })
    var trusted = false
    let engine = InputEngine(config: AppConfig(), actions: SystemActions(),
                             functionKeyMapper: mapper, canRemap: { trusted })
    engine.update(config: AppConfig())
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    precondition(calls.all.isEmpty, "未許可ではキー割当を適用しない")
    trusted = true
    engine.update(config: AppConfig())
    spin { calls.all.count == 1 && !mapper.hardwareHandledKeyCodes.isEmpty }
    trusted = false
    engine.update(config: AppConfig())
    spin { calls.all.count == 2 && mapper.hardwareHandledKeyCodes.isEmpty }
    precondition(calls.all.last == "{\"UserKeyMapping\":[]}", "許可を失ったら解除する")
}

@MainActor
private func testLoginLaunch() {
    func launchEvent(_ reason: Int?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let reason {
            event.setParam(NSAppleEventDescriptor(enumCode: OSType(reason)), forKeyword: AEKeyword(keyAEPropData))
        }
        return event
    }
    precondition(AppDelegate.isLoginItemLaunch(launchEvent(Int(keyAELaunchedAsLogInItem))))
    precondition(!AppDelegate.isLoginItemLaunch(launchEvent(nil)) && !AppDelegate.isLoginItemLaunch(nil))
}

@MainActor
private func testLoginItemIssue() {
    let failure = CocoaError(.featureUnsupported)
    precondition(LaunchAtLoginIssue(enabling: true, status: .enabled, error: nil) == nil)
    precondition(LaunchAtLoginIssue(enabling: false, status: .notRegistered, error: nil) == nil)
    let approval = LaunchAtLoginIssue(enabling: true, status: .requiresApproval, error: failure)
    precondition(approval?.needsApproval == true && approval?.isResolved(by: .enabled) == true)
    let failed = LaunchAtLoginIssue(enabling: true, status: .notRegistered, error: failure)
    precondition(failed?.needsApproval == false && failed?.message.contains(failure.localizedDescription) == true)
    precondition(LaunchAtLoginIssue(enabling: false, status: .enabled, error: failure) != nil)
}

/// 接続台数は環境で変わるため、開始・停止・再開で結果が変わらないことだけを確認する。
@MainActor
private func testMouseMonitor() {
    let monitor = ExternalMouseMonitor()
    monitor.start()
    let connected = monitor.isConnected
    monitor.stop()
    precondition(!monitor.isConnected)
    monitor.start()
    precondition(monitor.isConnected == connected)
    monitor.stop()
    print("外付けマウス: \(connected ? "あり" : "なし")")
}

/// 利用者のクリップボードに触れないよう、専用のペーストボードで検証する。
@MainActor
private func testClipboard(root: URL) {
    let pb = NSPasteboard(name: NSPasteboard.Name("dev.tndd.Facet.regression.\(UUID().uuidString)"))
    defer { pb.releaseGlobally() }
    let monitor = ClipboardMonitor(maxItems: 5, url: root.appendingPathComponent("clips"), pasteboard: pb)
    var texts: [String] { monitor.store.entries.map(\.text) }
    func copy(_ text: String, concealed: Bool = false) {
        pb.clearContents()
        pb.setString(text, forType: .string)
        if concealed { pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
        monitor.checkNow()
    }
    copy("first")
    spin { texts == ["first"] }
    // 秘匿指定と上限超えは残さず、その後のコピーは記録する。
    copy("secret", concealed: true)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    copy(String(repeating: "a", count: ClipboardHistoryStore.maxStoredBytes + 1))
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    copy("second")
    spin { texts == ["second", "first"] }
    // 読み取り中に内容が変わっても、最後の内容は取りこぼさない。
    for i in 0..<50 { copy("burst \(i)") }
    spin { texts.first == "burst 49" }
    // 有効のまま設定を変えても、まだ確認していないコピーを取りこぼさない。
    pb.clearContents()
    pb.setString("during settings", forType: .string)
    monitor.update(enabled: true, maxItems: 6)
    monitor.checkNow()
    spin { texts.first == "during settings" }
    // 読み取り中に消去したら、その内容を履歴へ戻さない。
    copy("pending")
    monitor.clearHistory()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    precondition(texts.isEmpty)
    monitor.stop()
}

@MainActor
private func makeLauncher(root: URL) -> LauncherViewModel {
    LauncherViewModel(appIndex: AppIndexService(), fileSearch: SpotlightFileSearch(),
        clipboardMonitor: ClipboardMonitor(maxItems: 5, url: root.appendingPathComponent("clips")),
        frecency: FrecencyStore())
}

@MainActor
private func testTerminal(root: URL) {
    let vm = makeLauncher(root: root)
    // 実際のキーハンドラーを通してターミナルの空入力と実行中の操作を検証する。
    _ = NSApplication.shared
    let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    let keyHandler = LauncherKeyHandler(viewModel: vm, onHide: { preconditionFailure("ランチャーが閉じられた") },
        onSaveQuickNote: { _, _ in false })
    func deleteEvent(modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
    }
    vm.prepareForOpen(initialMode: .terminal)
    vm.query = "echo"
    precondition(keyHandler.handleKeyDown(deleteEvent(), in: panel) != nil && vm.effectiveMode == .terminal)
    vm.query = ""
    precondition(keyHandler.handleKeyDown(deleteEvent(modifiers: .option), in: panel) != nil && vm.effectiveMode == .terminal)
    vm.terminalSession.forceFullscreenView = true
    precondition(keyHandler.handleKeyDown(deleteEvent(), in: panel) != nil && vm.effectiveMode == .terminal)
    vm.terminalSession.forceFullscreenView = false
    precondition(keyHandler.handleKeyDown(deleteEvent(), in: panel) == nil && vm.effectiveMode == .all)
    vm.prepareForOpen(initialMode: .terminal)
    vm.terminalSession.executeCommand("sleep 10")
    precondition(vm.terminalSession.isCommandRunning)
    precondition(keyHandler.handleKeyDown(deleteEvent(), in: panel) != nil && vm.effectiveMode == .terminal)
    vm.returnToAllMode()
    // 実行中にシェルが強制終了されたら、失敗として記録を残す。
    vm.prepareForOpen(initialMode: .terminal)
    vm.startTerminalSessionIfNeeded()
    let session = vm.terminalSession
    spin { session.isShellReady }
    session.executeCommand("kill -9 $$")
    spin { !session.isCommandRunning }
    precondition(session.blocks.last?.shellExited == true && session.blocks.last?.exitCode == 137)
    precondition(vm.effectiveMode == .terminal && session.hasShellExited)
    session.executeCommand("echo")
    precondition(vm.effectiveMode == .all, "次の入力で閉じる")
    panel.close()
}

@MainActor
private func testLauncherPlacement() {
    let screen = NSRect(x: 100, y: 0, width: 1440, height: 900)
    let anchor = LauncherPanelAnchor(screen: screen)
    precondition(anchor.origin(for: NSSize(width: 624, height: 300)) == NSPoint(x: 508, y: 438), "上端中央をそろえる")
    let tall = NSSize(width: 2000, height: 800)
    precondition(anchor.origin(for: tall) == NSPoint(x: 116, y: 24), "画面からはみ出さない")
    precondition(anchor.origin(for: tall, keepingAbove: anchor.minY) == NSPoint(x: 116, y: 40))
    let metrics = LauncherLayoutMetrics(windowScale: 1, widthScale: 1, terminalWidth: 821, terminalHeight: 960)
    precondition(anchor.terminalSize(metrics) == NSSize(width: 821, height: 852))
    precondition(anchor.evenTerminalSize(metrics).width.truncatingRemainder(dividingBy: 2) == 0)

    let morph = LauncherMorphAnimator()
    let start = NSSize(width: 624, height: 100), end = NSSize(width: 820, height: 520)
    var frames: [NSSize] = []
    var finished = 0
    morph.start(from: start, to: end, duration: 0.05, refreshRate: 120, shouldContinue: { true },
                onFrame: { frames.append($0) }, onFinish: { finished += 1 })
    precondition(frames == [start] && morph.isRunning)
    spin { finished == 1 }
    precondition(frames.last == end && !morph.isRunning)
    var checks = 0
    morph.start(from: start, to: end, duration: 5, refreshRate: 60, shouldContinue: { checks += 1; return false },
                onFrame: { _ in }, onFinish: { finished += 1 })
    spin { !morph.isRunning }
    precondition(checks == 1 && finished == 1, "閉じたら完了を呼ばずに止まる")
}

@MainActor
private func testLauncher(root: URL) throws {
    _ = NSApplication.shared
    let vm = makeLauncher(root: root)
    let fm = FileManager.default
    func waitFor(file: StaticString = #fileID, line: UInt = #line, _ predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !predicate() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(predicate(), "条件の成立を待機中にタイムアウト", file: file, line: line)
    }
    func candidate(_ url: URL) -> LauncherResultKind {
        .file(SpotlightFileHit(id: url.path, name: url.lastPathComponent, path: url.path,
            parentDisplayPath: "", isDirectory: false, isApplication: false, lastUsedDate: nil))
    }
    let file = root.appendingPathComponent("active.txt")
    let moved = root.appendingPathComponent("moved.txt")
    try Data().write(to: file)
    vm.validate([candidate(file)])
    waitFor { vm.results.first?.filePath == file.path }
    // 検索語を変えたら、前の語で動かした選択位置を引き継がない。
    vm.selectedIndex = 3
    vm.query = "a"
    precondition(vm.selectedIndex == 0)
    vm.query = ""
    // 後から届いた結果で順位が変わっても、選んだ項目を選び続ける。
    let other = root.appendingPathComponent("other.txt"), late = root.appendingPathComponent("late.txt")
    try Data().write(to: other)
    try Data().write(to: late)
    vm.validate([candidate(file), candidate(other)])
    waitFor { vm.results.count == 2 }
    vm.moveSelection(delta: 1)
    vm.validate([candidate(late), candidate(file), candidate(other)])
    waitFor { vm.results.count == 3 }
    precondition(vm.selectedIndex == 2 && vm.selectedResult?.filePath == other.path)
    // 選択を動かしていなければ、新しい先頭を選ぶ。
    vm.selectedIndex = 0
    vm.validate([candidate(file), candidate(late)])
    waitFor { vm.results.count == 2 }
    precondition(vm.selectedIndex == 0)
    // 古い表示で待ちを抜けないよう空にし、監視が張り直されてから移動する。
    vm.results = []
    vm.validate([candidate(file)])
    waitFor { vm.results.first?.filePath == file.path }
    try fm.moveItem(at: file, to: moved)
    waitFor { vm.results.isEmpty }
    vm.validate([candidate(moved)])
    vm.validate([candidate(file), candidate(moved)])
    waitFor { vm.results.count == 1 && vm.results.first?.filePath == moved.path }
    let sub = root.appendingPathComponent("Utilities")
    try fm.createDirectory(at: sub, withIntermediateDirectories: true)
    let index = AppIndexService(roots: [root.path], rescanDelay: 0.05)
    index.start(includeSystemSettings: false)
    defer { index.stop() }
    waitFor { !index.snapshot().isEmpty }
    let app = sub.appendingPathComponent("Transient.app")
    try fm.copyItem(at: URL(fileURLWithPath: "/System/Applications/Calculator.app"), to: app)
    waitFor { index.snapshot().filter { $0.name == "Transient" }.count == 1 }
    let application = LauncherResultKind.app(IndexedApp(id: app.path, name: "Transient", localizedName: "Transient",
        path: app.path, subtitle: "", kind: .application, keywords: [], origin: "Spotlight"))
    vm.validate([application])
    waitFor { vm.results.first?.filePath == app.path }
    try fm.removeItem(at: app)
    waitFor { vm.results.isEmpty }
    waitFor { !index.snapshot().contains { $0.name == "Transient" } }
    try fm.createDirectory(at: app, withIntermediateDirectories: true)
    vm.validate([application, candidate(moved)])
    waitFor { vm.results.first?.filePath == moved.path }
    var executed = false
    vm.onRequestExecute = { _, _ in executed = true }
    try fm.removeItem(at: moved)
    vm.activateSelected()
    waitFor { vm.results.isEmpty }
    vm.cleanupOnClose()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    precondition(!executed && vm.results.isEmpty)
}

/// 実行ループを回しながら条件の成立を待つ。非同期テストの完了待ちにも使う。
@MainActor
private func spin(until predicate: () -> Bool, file: StaticString = #fileID, line: UInt = #line) {
    let deadline = Date().addingTimeInterval(5)
    while !predicate() && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    precondition(predicate(), "条件の成立を待機中にタイムアウト", file: file, line: line)
}

@MainActor
private func testNotesBoard(root: URL) throws {
    _ = NSApplication.shared
    let store = NoteStore(fileURL: root.appendingPathComponent("notes.json"))
    let active = store.createNote(title: "active", color: .yellow, labels: ["Work"])
    let archived = store.createNote(title: "archived", color: .yellow, labels: ["work"])
    let trashed = store.createNote(title: "trashed", color: .yellow, labels: ["work"])
    store.toggleArchive(id: archived.id)
    store.moveToTrash(id: trashed.id)
    store.dismissUndoToast()

    // サイドバーの件数はアーカイブを含み、ゴミ箱を含まない。絞り込み結果もこれに一致する。
    precondition(store.activeNotesCount == 1 && store.archivedCount == 1 && store.trashedCount == 1)
    precondition(store.noteCount(forLabel: "WORK") == 2 && store.noteCount(forColor: .yellow) == 2)
    func ids(_ scope: NotesBoardScope, search: String = "") -> Set<UUID> {
        let result = store.partitionedNotes(scope: scope, searchText: search)
        return Set((result.pinned + result.others + result.archived).map(\.id))
    }
    precondition(ids(.label("work")) == [active.id, archived.id])
    precondition(ids(.notes) == [active.id] && ids(.trash) == [trashed.id])
    precondition(ids(.notes, search: "trashed").isEmpty)

    let defaults = UserDefaults(suiteName: "dev.tndd.Facet.regression")!
    defer { defaults.removePersistentDomain(forName: "dev.tndd.Facet.regression") }
    let controller = NotesBoardWindowController(store: store, defaults: defaults,
        frameAutosaveName: "FacetRegressionBoard", onScaleChange: { _ in })
    let bus = controller.commandBus
    var closeRequests = 0
    func escape(_ window: NSWindow) {
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
    }
    // 画面には出さず、SwiftUI の `onAppear` が走るまでレイアウトだけ行う。
    func open() -> NSWindow {
        let window = controller.prepareWindow()
        window.contentView?.layoutSubtreeIfNeeded()
        spin { bus.onEscape != nil }
        bus.onCloseWindow = { closeRequests += 1 }
        return window
    }
    let first = open()
    bus.isComposerExpanded = true
    first.close()
    precondition(!bus.isComposerExpanded && bus.onEscape == nil)

    let reopened = open()
    escape(reopened)
    precondition(closeRequests == 1, "開き直した後の Esc でウィンドウを閉じられる")
    reopened.close()
}

/// メニューバーを操作せずに `StorageEngine` を動かすための模擬環境。
@MainActor
private final class FakeMenuBar {
    final class Boundary: DrawerBoundary {
        var length: CGFloat = 8
        var windowID: CGWindowID? { 1 }
        var removed = false
        func remove() { removed = true }
    }
    let icon = MenuIcon(id: 2, pid: 999_999, bundleID: "test.icon", name: "Icon", detail: "",
                        frame: CGRect(x: 800, y: 0, width: 20, height: 24), stableKey: "test.icon")
    let boundary = Boundary()
    var moves = 0
    /// `true` の間は収納しても画面内に残り、収納の確認が失敗する。
    var staysVisible = false
    var moveGate: (() async throws -> Void)?

    func system() -> DrawerSystem {
        let icon = icon
        return DrawerSystem(
            makeBoundary: { self.boundary },
            list: { _ in [icon] },
            frame: { id in
                if id == 1 { return CGRect(x: 900, y: 0, width: self.boundary.length, height: 24) }
                if self.boundary.length > 100 && !self.staysVisible { return nil }
                return icon.frame
            },
            stableFrame: { _ in CGRect(x: 900, y: 0, width: 8, height: 24) },
            move: { _, _, _ in
                try await self.moveGate?()
                self.moves += 1
            },
            screens: { [(CGRect(x: 0, y: 0, width: 1440, height: 900), nil)] }
        )
    }
}

@MainActor
private func testDrawer(root: URL) {
    let defaults = UserDefaults(suiteName: "dev.tndd.Facet.regression.drawer")!
    defaults.removePersistentDomain(forName: "dev.tndd.Facet.regression.drawer")
    defer { defaults.removePersistentDomain(forName: "dev.tndd.Facet.regression.drawer") }
    var finished = false
    Task { @MainActor in
        // 収納を確認できなければ仕切りを 8pt に戻し、エラーを返す。
        let failing = FakeMenuBar()
        failing.staysVisible = true
        let first = StorageEngine(defaults: defaults, system: failing.system())
        first.ownIconIsHidden = { true }
        do {
            try await first.setHidden(failing.icon, true)
            preconditionFailure("収納の失敗が通知されない")
        } catch {}
        precondition(failing.boundary.length == 8 && !first.isBusy && !first.isCollapsed)

        // 収納の確認中に打ち切られても、幅は戻る。
        let cancelled = Task { @MainActor in try await first.rehide() }
        while failing.boundary.length == 8 { await Task.yield() }
        cancelled.cancel()
        let cancelledResult = await cancelled.result
        precondition((try? cancelledResult.get()) == nil && failing.boundary.length == 8 && !first.isBusy)

        // 再収納の実行中は、並行する操作を受け付けない。
        let bar = FakeMenuBar()
        let engine = StorageEngine(defaults: defaults, system: bar.system())
        engine.ownIconIsHidden = { true }
        var release: CheckedContinuation<Void, Never>?
        bar.moveGate = { await withCheckedContinuation { release = $0 } }
        defaults.set(["test.icon"], forKey: "facet.drawer.selectedIdentities")
        let reconcile = Task { @MainActor in try await engine.reconcile() }
        while release == nil { await Task.yield() }
        precondition(engine.isBusy)
        do {
            try await engine.setHidden(bar.icon, false)
            preconditionFailure("処理中の操作が受け付けられた")
        } catch {}
        try? await engine.reconcile()
        // 予約し直しで打ち切られても、移動と収納は最後まで行う。
        reconcile.cancel()
        bar.moveGate = nil
        release?.resume()
        _ = await reconcile.result
        precondition(bar.moves == 1 && engine.selectedIDs == [2] && engine.isCollapsed && !engine.isBusy)
        finished = true
    }
    spin { finished }
}

/// スリープ防止を切り替えても表示幅を変えず、余白まで半透明の緑で覆う。
@MainActor
private func testAntiSleepDisplay() {
    for dark in [false, true] {
        for active in [false, true] {
            let image = MenuBarRenderer.expandedImage(snapshot: Snapshot(), antiSleepActive: active, isDarkMenuBar: dark)
            precondition(image.size == MenuBarRenderer.metricsSize)
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            let pixel = bitmap.colorAt(x: 2, y: bitmap.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
            if active {
                precondition(pixel.alphaComponent > 0 && pixel.alphaComponent < 0.5)
                precondition(pixel.greenComponent > max(pixel.redComponent, pixel.blueComponent))
            } else {
                precondition(pixel.alphaComponent == 0)
            }
            let mug = ActionSymbol.mugImage(filled: active, color: .black)
            let icon = NSBitmapImageRep(data: mug.tiffRepresentation!)!
            let center = icon.colorAt(x: icon.pixelsWide / 2, y: icon.pixelsHigh / 2)!
            precondition((center.alphaComponent > 0.5) == active)
        }
    }
}

/// 電力ログの集計が終わらなくても、計測は進む。
@MainActor
private func testTelemetry(root: URL) throws {
    let release = DispatchSemaphore(value: 0)
    let coordinator = TelemetryCoordinator(
        batteryHistoryURL: root.appendingPathComponent("battery.json"),
        readPowerlog: { _, hours, _ in
            release.wait()
            return .init(battery: nil, energy: .init(items: [], totalJoules: 0, windowHours: hours),
                         idleReport: .init(windowHours: 7))
        }
    )
    coordinator.refreshPowerlogData(includeBatteryBackfill: true)
    let requested = Date()
    coordinator.sampleOnce()
    spin { coordinator.telemetry.snapshot.date >= requested }
    precondition(coordinator.analytics.idleDrainReport.windowHours != 7, "集計はまだ終わっていない")
    release.signal()
    spin { coordinator.analytics.idleDrainReport.windowHours == 7 }
    coordinator.stop()
}

/// 保存先がほかで変更されても、どちらの内容も失わずに保存を再開できる。
@MainActor
private func testNoteConflict(root: URL) throws {
    let url = root.appendingPathComponent("conflict.json")
    func titles(_ file: URL) -> Set<String> { Set(NoteStore(fileURL: file).notes.map(\.title)) }
    func changeExternally(_ title: String) {
        let other = NoteStore(fileURL: url)
        other.createNote(title: title)
        other.flush()
        precondition(!other.saveFailed)
    }
    let store = NoteStore(fileURL: url)
    store.createNote(title: "元")
    store.flush()

    changeExternally("外1")
    store.createNote(title: "手元1")
    store.flush()
    store.retry()
    precondition(store.saveFailed && store.conflict?.externalIsReadable == true, "上書きせずに止める")
    precondition(titles(url) == ["元", "外1"])
    store.resolveConflictKeepingCurrent()
    precondition(!store.saveFailed && store.conflict == nil && titles(url) == ["元", "手元1"])
    precondition(titles(store.setAsideFile!) == ["元", "外1"])

    changeExternally("外2")
    store.createNote(title: "手元2")
    store.flush()
    store.resolveConflictAdoptingExternal()
    precondition(!store.saveFailed && Set(store.notes.map(\.title)) == ["元", "手元1", "外2"])
    precondition(titles(store.setAsideFile!) == ["元", "手元1", "手元2"])
    store.createNote(title: "続き")
    store.flush()
    precondition(!store.saveFailed && titles(url) == ["元", "手元1", "外2", "続き"], "解消後は普通に保存できる")

    let broken = Data("broken".utf8)
    try broken.write(to: url)
    store.createNote(title: "手元3")
    store.flush()
    precondition(store.conflict?.externalIsReadable == false)
    store.resolveConflictAdoptingExternal()
    precondition(store.saveFailed && store.notes.count == 5, "読めない内容には置き換えない")
    store.resolveConflictKeepingCurrent()
    let aside = try Data(contentsOf: store.setAsideFile!)
    precondition(!store.saveFailed && titles(url).count == 5 && aside == broken)

    try FileManager.default.removeItem(at: url)
    store.createNote(title: "手元4")
    store.flush()
    precondition(!store.saveFailed && titles(url).count == 6, "消されただけなら書き直す")
}

@MainActor
private func testNotes(root: URL) throws {
    let fm = FileManager.default
    let url = root.appendingPathComponent("notes.json")
    let store = NoteStore(fileURL: url)
    store.flush()
    precondition(!fm.fileExists(atPath: url.path))
    store.createNote(title: "first")
    store.flush()
    let first = try Data(contentsOf: url)
    try fm.removeItem(at: url)
    try fm.createDirectory(at: url, withIntermediateDirectories: false)
    let blocked = NoteStore(fileURL: url)
    precondition(blocked.readBlocked)
    var notices = 0
    store.onSaveFailure = { notices += 1 }
    store.createNote(title: "second")
    store.flush()
    precondition(store.saveFailed && notices == 1)
    try fm.removeItem(at: url)
    try first.write(to: url)
    blocked.flush()
    blocked.retry()
    precondition(blocked.notes.count == 1)
    store.retry()
    precondition(!store.saveFailed && NoteStore(fileURL: url).notes.count == 2)
    try Data("broken".utf8).write(to: url)
    let recovered = NoteStore(fileURL: url)
    precondition(recovered.recovered && recovered.notes.count == 1)
    recovered.flush()
    let unchanged = try Data(contentsOf: url)
    precondition(unchanged == Data("broken".utf8))
}
#endif
