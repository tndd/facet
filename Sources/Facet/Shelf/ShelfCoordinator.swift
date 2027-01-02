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
    private var opening: Task<Void, Never>?
    private var prepared: (generation: Int, at: Date, items: Task<[ShelfItem], Never>)?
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

    /// 一覧の取得はほかのアプリへの問い合わせで時間がかかるので、ポップオーバーを開いた時点で始めておく。
    func prepare() {
        guard !isOpen, !engine.isBusy else { return }
        prepared = (engine.generation, Date(), Task { @MainActor [engine] in await engine.items() })
    }

    private func latestItems() async -> [ShelfItem] {
        defer { prepared = nil }
        guard let prepared, prepared.generation == engine.generation, Date().timeIntervalSince(prepared.at) < 10 else { return await engine.items() }
        return await prepared.items.value
    }

    /// - Parameters:
    ///   - icon: Facet のアイコンの位置（画面座標）。
    ///   - popover: 変形の出発点。二段目の面が同じ場所に描き終わるまで、閉じずに残す。
    func open(under icon: NSRect, on screen: NSScreen, from popover: NSPopover?) {
        guard !isOpen else { return }
        guard !engine.isBusy else { popover?.performClose(nil); return }
        closing?.cancel()
        isOpen = true
        let panel = self.panel ?? makePanel()
        self.panel = panel
        opening = Task { @MainActor in
            let items = await latestItems()
            guard !Task.isCancelled else { return }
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
            model.load(items)
            let source = popover.flatMap(Self.capture)
            model.snapshot = source?.image
            model.stage = .origin(source.map { local($0.frame) } ?? origin)
            panel.ignoresMouseEvents = !takesInput
            if let source {
                // 真下で描き終えてから上を外すので、何も出ていない瞬間がない。
                panel.level = source.window.level
                panel.order(.below, relativeTo: source.window.windowNumber)
            } else {
                panel.level = .popUpMenu
                panel.orderFrontRegardless()
            }
            installMonitors()
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            CATransaction.flush()
            try? await Task.sleep(nanoseconds: 34_000_000)
            if let source, let popover { await Self.dissolve(source.window, of: popover) }
            guard !Task.isCancelled else { return }
            panel.level = .popUpMenu
            if takesInput { panel.makeKey() }
            animate {
                model.visible = true
                model.stage = .shelf
            }
        }
    }

    private static func capture(_ popover: NSPopover) -> (window: NSWindow, frame: NSRect, image: NSImage)? {
        guard popover.isShown, let view = popover.contentViewController?.view, let window = view.window,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        // 背景の素材は写しでは灰色に化けるので外し、面が持つ本物の素材に重ねる。
        let materials = view.subviews.filter { $0 is NSVisualEffectView && !$0.isHidden }
        materials.forEach { $0.isHidden = true }
        view.cacheDisplay(in: view.bounds, to: rep)
        materials.forEach { $0.isHidden = false }
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return (window, window.convertToScreen(view.convert(view.bounds, to: nil)), image)
    }

    /// 下の面と重なったまま短く溶かして閉じる。吹き出しの矢印や影の差を目立たせない。
    private static func dissolve(_ window: NSWindow, of popover: NSPopover) async {
        NSAnimationContext.runAnimationGroup({
            $0.duration = 0.06
            window.animator().alphaValue = 0
        }, completionHandler: nil)
        try? await Task.sleep(nanoseconds: 70_000_000)
        let animates = popover.animates
        popover.animates = false
        popover.close()
        popover.animates = animates
        window.alphaValue = 1
    }

    func close() {
        guard isOpen, !model.isBusy else { return }
        isOpen = false
        opening?.cancel()
        removeMonitors()
        model.dragging = nil
        model.endIncoming(keep: false)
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
            onDismiss: { [weak self] in self?.dismiss() },
            onPick: { [weak self] in self?.pick(at: $0) ?? false },
            onCarry: { [weak self] in self?.carry(to: $0) },
            onDrop: { [weak self] in self?.drop(at: $0) }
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

    /// メニューバーの上で⌘を押しながら掴んだ。開いている間はパネルがバーも覆うので、macOS の並べ替えには渡らない。
    func pick(at point: CGPoint) -> Bool {
        guard model.stage == .shelf, !model.isBusy, let panel else { return false }
        let place = CGPoint(x: point.x + panel.frame.minX, y: point.y + panelTop)
        if let reason = model.locked.first(where: { engine.frame(of: $0.id)?.contains(place) == true })?.protectedReason {
            animate { model.message = reason }
            return true
        }
        guard let item = model.items.first(where: { model.plan[$0.id] == .bar && engine.frame(of: $0.id)?.contains(place) == true }) else { return false }
        animate {
            model.message = nil
            model.beginIncoming(item.id, at: point)
        }
        return true
    }

    func carry(to point: CGPoint) {
        guard let incoming = model.incoming else { return }
        model.moveIncoming(to: point)
        let slot = model.incomingSlot(at: point)
        let now = model.plan[incoming.id] == .shelf ? model.ids(in: .shelf).firstIndex(of: incoming.id) : nil
        if slot != now { animate { model.previewIncoming(at: slot) } }
    }

    func drop(at point: CGPoint) {
        guard model.incoming != nil else { return }
        carry(to: point)
        let lands = model.incomingSlot(at: point) != nil
        animate { model.endIncoming(keep: lands) }
        if lands { finishEditing() }
    }

    /// パネルの上端（画面左上が原点）。
    private var panelTop: CGFloat { (NSScreen.screens.first?.frame.maxY ?? 0) - (panel?.frame.maxY ?? 0) }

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
        let top = panelTop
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
