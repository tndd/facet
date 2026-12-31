import FacetCore
import Foundation

/// 表示候補の実在確認と、表示中のパスの kqueue 監視。
///
/// 検証・監視の世代はここだけで管理する。`cancel()` と次の `validate()` の後は、
/// 古い検証結果も古い監視イベントも届かない。
@MainActor
final class LauncherResultValidator {
    /// 表示中の項目が削除・移動されたときに呼ばれる。
    var onPathInvalidated: ((String) -> Void)?
    private(set) var isValidating = false

    private var task: Task<Void, Never>?
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var generation = 0

    deinit {
        task?.cancel()
        watchers.forEach { $0.cancel() }
    }

    func cancel() {
        isValidating = false
        generation &+= 1
        task?.cancel()
        task = nil
        stopWatching()
    }

    /// 先頭から実在する候補を `limit` 件まで選び、監視を張ってから `publish` に渡す。
    func validate(_ ranked: [LauncherResultKind], limit: Int, publish: @escaping @MainActor ([LauncherResultKind]) -> Void) {
        task?.cancel()
        isValidating = true
        generation &+= 1
        let id = generation
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var visible: [LauncherResultKind] = []
            var watchedPaths: [String] = []
            for var item in ranked {
                if Task.isCancelled || visible.count >= limit { break }
                if let path = item.filePath {
                    guard !SpotlightQueryHelper.isExcludedSpotlightPath(path) else { continue }
                    if item.isApplication && !LauncherAppDiscovery.isLaunchable(path) { continue }
                    var directory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: path, isDirectory: &directory) else {
                        continue
                    }
                    if case .file(var hit) = item {
                        hit.isDirectory = directory.boolValue && !hit.isApplication
                        item = .file(hit)
                    }
                    watchedPaths.append(path)
                }
                visible.append(item)
            }
            await self?.finish(visible, watchedPaths: watchedPaths, id: id, publish: publish)
        }
    }

    private func finish(_ items: [LauncherResultKind], watchedPaths: [String], id: Int,
                        publish: @MainActor ([LauncherResultKind]) -> Void) {
        guard !Task.isCancelled, generation == id else { return }
        stopWatching()
        // 監視は公開する時点でだけ作る。打ち切られた検証が FD やソースを残さないようにするため。
        for path in watchedPaths {
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.delete, .rename, .revoke], queue: .main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == id else { return }
                    self.onPathInvalidated?(path)
                }
            }
            source.resume()
            watchers.append(source)
        }
        isValidating = false
        publish(items)
    }

    private func stopWatching() {
        watchers.forEach { $0.cancel() }
        watchers.removeAll(keepingCapacity: true)
    }
}
