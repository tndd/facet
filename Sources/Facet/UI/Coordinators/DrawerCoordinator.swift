import FacetCore
import Foundation

/// メニューバー収納の一覧更新、収納／取り出し、自動再収納。
@MainActor
final class DrawerCoordinator {
    let store = DrawerStore()
    let engine: StorageEngine

    /// 自動再収納してよい状態か（サービス稼働中かつ画面オン）。
    var canReconcile: () -> Bool = { false }
    /// 設定画面で一覧を表示しているか。
    var needsList: () -> Bool = { false }
    /// 再収納の直前に競合アプリを調べ直し、自動再収納を止めるべきなら `true` を返す。
    var checkConflicts: () -> Bool = { false }
    var onStatusVisualsChanged: (() -> Void)?

    private var reconcileTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    init(engine: StorageEngine) {
        self.engine = engine
        engine.onChange = { [weak self] in
            self?.refreshList()
            self?.onStatusVisualsChanged?()
        }
    }

    func stop() {
        reconcileTask?.cancel()
        refreshTask?.cancel()
    }

    func scheduleReconcile(delayNanoseconds: UInt64) {
        reconcileTask?.cancel()
        reconcileTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                do { try await Task.sleep(nanoseconds: delayNanoseconds) } catch { return }
            }
            guard let self, self.canReconcile() else { return }
            let needsReconcile = self.engine.hasStoredOrSavedItems
            let needsUIList = self.needsList()
            // 収納もしておらず一覧も見えていなければ、競合を調べても使い道がない。
            guard needsReconcile || needsUIList else { return }
            let blocked = self.checkConflicts()
            if needsReconcile && !blocked {
                try? await self.engine.reconcile()
            }
            self.refreshList()
        }
    }

    func refreshList() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let icons = await self.engine.itemsAsync()
            guard !Task.isCancelled else { return }
            self.store.update(
                icons: icons,
                hiddenIDs: self.engine.selectedIDs,
                isBusy: self.engine.isBusy
            )
        }
    }

    func toggle(_ icon: MenuIcon) {
        let hide = !engine.selectedIDs.contains(icon.id)
        perform(success: hide ? "「\(icon.title)」を収納しました" : "「\(icon.title)」を取り出しました") {
            try await $0.setHidden(icon, hide)
        }
    }

    func restoreAll() {
        perform(success: "すべてのアイコンを取り出しました") {
            try await $0.restoreAll(keepSelection: false)
        }
    }

    private func perform(success: String, _ operation: @escaping @MainActor (StorageEngine) async throws -> Void) {
        store.statusMessage = nil
        store.setBusy(true)
        Task {
            do {
                try await operation(engine)
                store.statusMessage = success
            } catch {
                store.statusMessage = error.localizedDescription
            }
            refreshList()
        }
    }
}
