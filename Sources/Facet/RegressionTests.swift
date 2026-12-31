#if DEBUG
import AppKit
import FacetCore

/// 本番の設定・履歴を使わず、アプリ層の非同期処理を実際のファイルで検証する。
@MainActor
func runRegressionTests() throws {
    let suites: [(String, @MainActor (URL) throws -> Void)] = [
        ("input", { _ in testInput() }),
        ("terminal", testTerminal),
        ("launcher", testLauncher),
        ("notes", testNotes)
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
    panel.close()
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
