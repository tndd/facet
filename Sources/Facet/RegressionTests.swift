#if DEBUG
import AppKit
import FacetCore

/// 本番の設定・履歴を使わず、アプリ層の非同期処理を実際のファイルで検証する。
@MainActor
func runRegressionTests() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func waitFor(_ predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !predicate() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(predicate())
    }
    let vm = LauncherViewModel(appIndex: AppIndexService(), fileSearch: SpotlightFileSearch(),
        clipboardMonitor: ClipboardMonitor(maxItems: 5, url: root.appendingPathComponent("clips")),
        frecency: FrecencyStore())
    func candidate(_ url: URL) -> LauncherResultKind {
        .file(SpotlightFileHit(id: url.path, name: url.lastPathComponent, path: url.path,
            parentDisplayPath: "", isDirectory: false, isApplication: false, lastUsedDate: nil))
    }
    let file = root.appendingPathComponent("active.txt")
    let moved = root.appendingPathComponent("moved.txt")
    try Data().write(to: file)
    vm.validate([candidate(file)])
    waitFor { vm.results.first?.filePath == file.path }
    try fm.moveItem(at: file, to: moved)
    waitFor { vm.results.isEmpty }
    vm.validate([candidate(moved)])
    vm.validate([candidate(file), candidate(moved)])
    waitFor { vm.results.count == 1 && vm.results.first?.filePath == moved.path }
    let sub = root.appendingPathComponent("Utilities")
    try fm.createDirectory(at: sub, withIntermediateDirectories: true)
    let index = AppIndexService(roots: [root.path])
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
    print("アプリ層の回帰テスト成功")
}
#endif
