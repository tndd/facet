import AppKit
import SwiftUI

private final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// 二段目の開閉と、並べ替え・押下の進行。
@MainActor final class ShelfCoordinator: ObservableObject {
    let engine: ShelfEngine
    let model = ShelfModel()
    /// 自動で並べ直してよい状態か。
    var canReconcile: () -> Bool = { false }
    var onCountChanged: (() -> Void)?
    /// `false` なら面を出すだけで、クリックもキー入力も受け取らない。検証で作業の邪魔をしないために使う。
    var takesInput = true

    private(set) var storedCount = 0
    /// 二段目と、完全に隠したものの合計。
    @Published private(set) var concealedCount = 0
    @Published private(set) var isRestoring = false
    @Published private(set) var restoreFailure: String?
    private(set) var isOpen = false
    private var panel: ShelfPanel?
    private var origin = CGRect.zero
    private var monitors: [Any] = []
    private var closing: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?
    /// 二段目を開いている間に見送った並べ直し。
    private var owesReconcile = false

    init(engine: ShelfEngine) {
        self.engine = engine
    }

    private func animate(_ change: () -> Void) {
        withAnimation(ShelfMotion.morph(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), change)
    }

    // MARK: - 開閉

    /// - Parameters:
    ///   - icon: Facet のアイコンの位置（画面座標）。
    ///   - source: 変形の出発点になるポップオーバーの位置と見た目。
    func open(under icon: NSRect, on screen: NSScreen, from source: (frame: NSRect, image: NSImage?)?) {
        guard !isOpen, !engine.isBusy else { return }
        closing?.cancel()
        isOpen = true
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let height = min(820, screen.frame.height)
        panel.setFrame(NSRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height), display: false)
        func local(_ rect: NSRect) -> CGRect {
            CGRect(x: rect.minX - panel.frame.minX, y: panel.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        origin = local(icon)
        model.panelWidth = screen.frame.width
        model.anchorX = origin.maxX
        model.barBottom = origin.maxY
        model.visible = false
        model.message = nil
        model.snapshot = source?.image
        model.stage = .origin(source.map { local($0.frame) } ?? origin)
        Task { @MainActor in
            model.load(await engine.items())
            guard isOpen else { return }
            panel.ignoresMouseEvents = !takesInput
            panel.orderFrontRegardless()
            if takesInput { panel.makeKey() }
            installMonitors()
            // 出発点の形を1度描いてから変形を始める。
            try? await Task.sleep(nanoseconds: 16_000_000)
            animate {
                model.visible = true
                model.stage = .shelf
            }
        }
    }

    func close() {
        guard isOpen, !model.isBusy else { return }
        isOpen = false
        removeMonitors()
        model.dragging = nil
        panel?.ignoresMouseEvents = true
        animate { model.stage = .origin(origin) }
        closing = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 320_000_000) } catch { return }
            panel?.orderOut(nil)
            model.snapshot = nil
        }
        payReconcile()
    }

    private func makePanel() -> ShelfPanel {
        let panel = ShelfPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: ShelfView(
            model: model,
            onPress: { [weak self] in self?.press($0) },
            onEdit: { [weak self] in self?.edit() },
            onDone: { [weak self] in self?.finishEditing() },
            onDismiss: { [weak self] in self?.dismiss() }
        ))
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    /// 面の外のクリック。整理中は、まだ反映していない並べ替えを失わないように閉じない（Esc では閉じる）。
    func dismiss() {
        guard model.stage == .shelf else { return }
        close()
    }

    private func installMonitors() {
        removeMonitors()
        guard takesInput else { return }
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }) { monitors.append(outside) }
        if let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.close() }
            return nil
        }) { monitors.append(escape) }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    // MARK: - 操作

    func edit() {
        animate {
            model.message = nil
            model.stage = .edit
        }
    }

    func finishEditing() {
        let plan = model.plan
        let order = model.order
        setBusy(true)
        animate { model.stage = .shelf }
        Task { @MainActor in
            // 変形が終わってからカーソルを借りる。
            try? await Task.sleep(nanoseconds: 300_000_000)
            var failure: String?
            do { try await engine.apply(plan, order: order) } catch { failure = error.localizedDescription }
            let items = await engine.items()
            animate {
                model.load(items)
                model.message = failure
                setBusy(false)
            }
            updateCount(items)
            payReconcile()
        }
    }

    func press(_ item: ShelfItem) {
        guard !model.isBusy, let panel else { return }
        setBusy(true)
        removeMonitors()
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - panel.frame.maxY
        Task { @MainActor in
            do {
                try await engine.press(item) { frames in
                    animate {
                        model.stage = .flight(frames.mapValues { $0.offsetBy(dx: -panel.frame.minX, dy: -top) })
                    }
                }
                setBusy(false)
                isOpen = false
                panel.orderOut(nil)
                payReconcile()
            } catch {
                animate {
                    setBusy(false)
                    model.stage = .shelf
                    model.message = error.localizedDescription
                }
                installMonitors()
            }
        }
    }

    private func setBusy(_ busy: Bool) {
        model.isBusy = busy
        panel?.ignoresMouseEvents = busy || !takesInput
    }

    // MARK: - 起動・終了

    func scheduleReconcile(delayNanoseconds: UInt64) {
        guard engine.isActive || engine.hasSavedItems else { return }
        reconcileTask?.cancel()
        reconcileTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
                // 頼まれていない移動なので、手が止まるまで待つ。
                while !ShelfDrag.userIsIdle() { try await Task.sleep(nanoseconds: 300_000_000) }
            } catch { return }
            guard let self, canReconcile() else { return }
            guard !isOpen, !engine.isBusy else { owesReconcile = true; return }
            // 並べ直しの途中で取り消さないよう、ここからは別の Task で進める。
            await Task { @MainActor in
                do { try await self.engine.reconcile() } catch {
                    if (error as? ShelfFailure)?.isTemporary == true { self.owesReconcile = true }
                }
                self.updateCount(await self.engine.items())
            }.value
            if !Task.isCancelled { payReconcile(after: 10) }
        }
    }

    private func payReconcile(after seconds: UInt64 = 1) {
        guard owesReconcile else { return }
        owesReconcile = false
        scheduleReconcile(delayNanoseconds: seconds * 1_000_000_000)
    }

    /// 二段目と完全に隠したものを、すべてメニューバーへ戻す。Facet のアイコンを出していなくても設定画面から使える。
    func restoreAll() {
        guard !isRestoring, !isOpen else { return }
        isRestoring = true
        restoreFailure = nil
        Task { @MainActor in
            do {
                let plan = Dictionary(uniqueKeysWithValues: await engine.items().filter { $0.icon.protectedReason == nil }.map { ($0.id, ShelfTier.bar) })
                try await engine.apply(plan)
            } catch { restoreFailure = error.localizedDescription }
            updateCount(await engine.items())
            isRestoring = false
            payReconcile()
        }
    }

    private func updateCount(_ items: [ShelfItem]) {
        storedCount = items.filter { $0.tier == .shelf }.count
        concealedCount = items.filter { $0.tier != .bar }.count
        onCountChanged?()
    }

    func shutdown() async {
        reconcileTask?.cancel()
        removeMonitors()
        panel?.orderOut(nil)
        await engine.shutdown()
    }
}
