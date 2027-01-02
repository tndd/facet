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
    /// 二段目と同じ面に載せる、いつもの画面。
    var dashboard: NSView?
    var onDashboardVisible: ((Bool) -> Void)?
    private var panel: ShelfPanel?
    private weak var dashboardHost: NSView?
    private var cursorTimer: Timer?
    private var origin = CGRect.zero
    private var monitors: [Any] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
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
        withAnimation(ShelfMotion.morph(reducesMotion), change)
    }

    // MARK: - 開閉

    /// 一覧の取得はほかのアプリへの問い合わせで時間がかかるので、画面を開いた時点で始めておく。
    private func prepare() {
        guard !engine.isBusy else { return }
        prepared = (engine.generation, Date(), Task { @MainActor [engine] in await engine.items() })
    }

    private func latestItems() async -> [ShelfItem] {
        defer { prepared = nil }
        guard let prepared, prepared.generation == engine.generation, Date().timeIntervalSince(prepared.at) < 10 else { return await engine.items() }
        return await prepared.items.value
    }

    /// いつもの画面の大きさが変わった。
    func resizeDashboard(_ size: CGSize) { model.dashboardSize = size }

    private var lastDashboardUse: ContinuousClock.Instant?

    // 通り過ぎるたびに描画しない。閉じる途中の再配置も避ける。
    var canPrewarmDashboard: Bool {
        guard !isOpen else { return false }
        guard let lastDashboardUse else { return true }
        return lastDashboardUse.duration(to: .now) >= .seconds(10)
    }

    /// 起動時と、しばらく使わなかった後のポインタ進入時に実寸で描画する。
    func prewarm(under icon: NSRect, on screen: NSScreen) {
        guard canPrewarmDashboard else { return }
        lastDashboardUse = .now
        var anchor = icon
        // 起動直後のステータス項目にはまだ画面外の仮座標が入っていることがある。
        if !screen.frame.intersects(anchor) {
            anchor.origin = CGPoint(x: screen.frame.midX - icon.width / 2, y: screen.frame.maxY - icon.height)
        }
        let panel = place(under: anchor, on: screen)
        isOpen = false
        panel.alphaValue = 0
        // 準備中は透明なウインドウもメニューバーより下の階層に置く。
        panel.level = .normal
        model.folded = nil
        panel.ignoresMouseEvents = true
        model.stage = .dashboard
        model.visible = true
        panel.orderFrontRegardless()
        // 実際の開閉が始まったら place がこの後始末を取り消す。
        closing = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            panel.orderOut(nil)
            model.visible = false
        }
    }

    /// Facet のアイコンの下に、いつもの画面を出す。
    /// - Parameter icon: Facet のアイコンの位置（画面座標）。
    func openDashboard(under icon: NSRect, on screen: NSScreen, preparesShelf: Bool) {
        guard !isOpen else { return }
        let panel = place(under: icon, on: screen)
        if preparesShelf { prepare() }
        model.folded = nil
        model.stage = .dashboard
        model.visible = true
        animateDashboardEntrance()
        show(panel)
        onDashboardVisible?(true)
    }

    private let response = 0.22
    private let damping = 0.86
    private var dashboardMotion: Animation? { reducesMotion ? nil : .spring(response: response, dampingFraction: damping) }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// 実寸で一度レイアウトし、合成時に面全体をアイコンから広げる。
    /// SwiftUI の frame を毎フレーム変えると、ぼかしと AppKit のカードも再描画される。
    private func animateDashboardEntrance() {
        guard let host = dashboardHost, let layer = host.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.07
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "dashboardFade")
        let surface = model.surface
        guard !reducesMotion, !surface.isEmpty else { return }
        let sx = origin.width / surface.width
        let sy = origin.height / surface.height
        // 親の NSView は左下原点、面とアイコンは左上原点。支点は AppKit が決める。
        let center = CGPoint(x: layer.anchorPoint.x * host.bounds.width,
                             y: (1 - layer.anchorPoint.y) * host.bounds.height)
        var start = CATransform3DMakeScale(sx, sy, 1)
        start.m41 = origin.midX - center.x - sx * (surface.midX - center.x)
        start.m42 = center.y - origin.midY + sy * (surface.midY - center.y)
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = start
        spring.toValue = CATransform3DIdentity
        let frequency = 2 * CGFloat.pi / response
        spring.stiffness = frequency * frequency
        spring.damping = 2 * damping * frequency
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "dashboardEntrance")
    }

    /// いつもの画面を、同じ面のまま二段目へ変える。
    func openShelf() {
        guard isOpen, model.stage == .dashboard, opening == nil else { return }
        opening = Task { @MainActor in
            while engine.isBusy, !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
            let items = await latestItems()
            guard !Task.isCancelled, isOpen else { return }
            model.load(items)
            // 同時に変形を始めると、載せたばかりのアイコンが途中を経ずに現れる。見えない形で1度描いてから動かす。
            try? await Task.sleep(nanoseconds: 24_000_000)
            guard !Task.isCancelled, isOpen else { return }
            stopFollowingCursor()
            panel?.ignoresMouseEvents = !takesInput
            animate { model.stage = .shelf }
            onDashboardVisible?(false)
            opening = nil
        }
    }

    /// 画面を経ずに二段目だけを出す。
    func open(under icon: NSRect, on screen: NSScreen) {
        guard !isOpen, !engine.isBusy else { return }
        let panel = place(under: icon, on: screen)
        opening = Task { @MainActor in
            let items = await latestItems()
            guard !Task.isCancelled else { return }
            model.load(items)
            model.stage = .origin(origin)
            show(panel)
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled else { return }
            animate {
                model.visible = true
                model.stage = .shelf
            }
            opening = nil
        }
    }

    private func place(under icon: NSRect, on screen: NSScreen) -> ShelfPanel {
        closing?.cancel()
        dashboardHost?.layer?.removeAnimation(forKey: "dashboardEntrance")
        dashboardHost?.layer?.removeAnimation(forKey: "dashboardFade")
        isOpen = true
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let height = min(820, screen.frame.height)
        panel.setFrame(NSRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height), display: false)
        origin = CGRect(x: icon.minX - panel.frame.minX, y: panel.frame.maxY - icon.maxY, width: icon.width, height: icon.height)
        model.panelWidth = screen.frame.width
        model.anchorX = origin.maxX
        model.iconX = origin.midX
        model.barBottom = origin.maxY
        model.visible = false
        model.message = nil
        return panel
    }

    private func show(_ panel: ShelfPanel) {
        // いつもの画面では、面の外のクリックを下のアプリへ通す。
        panel.ignoresMouseEvents = !takesInput || model.stage == .dashboard
        if panel.alphaValue == 0 {
            panel.level = .popUpMenu
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            panel.alphaValue = 1
        }
        panel.orderFrontRegardless()
        if takesInput { panel.makeKey() }
        installMonitors()
        if model.stage == .dashboard { followCursor() }
    }

    /// パネルは画面の幅いっぱいにあるので、カーソルが面の上にいる間だけ操作を受け取る。
    private func followCursor() {
        stopFollowingCursor()
        guard takesInput else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, self.model.stage == .dashboard, NSEvent.pressedMouseButtons == 0 else { return }
                let cursor = NSEvent.mouseLocation
                let inside = self.model.surface.contains(CGPoint(x: cursor.x - panel.frame.minX, y: panel.frame.maxY - cursor.y))
                if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        cursorTimer = timer
    }

    private func stopFollowingCursor() {
        cursorTimer?.invalidate()
        cursorTimer = nil
    }

    func close() {
        guard isOpen, !model.isBusy else { return }
        isOpen = false
        opening?.cancel()
        opening = nil
        prepared = nil
        removeMonitors()
        stopFollowingCursor()
        model.dragging = nil
        model.endIncoming(keep: false)
        panel?.ignoresMouseEvents = true
        lastDashboardUse = .now
        if model.stage == .dashboard {
            withAnimation(dashboardMotion) {
                model.folded = reducesMotion ? nil : origin
                model.visible = false
            }
            onDashboardVisible?(false)
        } else {
            animate { model.stage = .origin(origin) }
        }
        closing = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 320_000_000) } catch { return }
            panel?.orderOut(nil)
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
            dashboard: dashboard,
            onPress: { [weak self] in self?.press($0) },
            onEdit: { [weak self] in self?.edit() },
            onDone: { [weak self] in self?.finishEditing() },
            onDismiss: { [weak self] in self?.dismiss() },
            onPick: { [weak self] in self?.pick(at: $0) ?? false },
            onLift: { [weak self] in self?.lift($0, at: $1) },
            onCarry: { [weak self] in self?.carry(to: $0) },
            onDrop: { [weak self] in self?.drop(at: $0) }
        ))
        host.sizingOptions = []
        let container = NSView()
        container.wantsLayer = true
        host.wantsLayer = true
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        dashboardHost = host
        return panel
    }

    /// 面の外のクリック。整理中は、まだ反映していない並べ替えを失わないように閉じない（Esc では閉じる）。
    func dismiss() {
        guard model.stage == .shelf || model.stage == .dashboard else { return }
        close()
    }

    /// Facet のアイコンを押している。閉じるのはアイコン側の処理に任せ、離したときに開き直さないようにする。
    private var isPressingIcon: Bool {
        guard let panel, NSEvent.pressedMouseButtons != 0 else { return false }
        let cursor = NSEvent.mouseLocation
        return origin.insetBy(dx: 0, dy: -1).contains(CGPoint(x: cursor.x - panel.frame.minX, y: panel.frame.maxY - cursor.y))
    }

    private func installMonitors() {
        removeMonitors()
        guard takesInput else { return }
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPressingIcon else { return }
                self.dismiss()
            }
        }) { monitors.append(outside) }
        // 設定画面など、Facet のほかのウインドウを押したとき。
        if let own = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let window = event.window, window !== self.panel, window.parent !== self.panel,
                      CGWindowID(max(0, window.windowNumber)) != self.engine.ownIcon() else { return }
                self.dismiss()
            }
            return event
        }) { monitors.append(own) }
        if let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.close() }
            return nil
        }) { monitors.append(escape) }
        // ほかのアプリやランチャーへ移ったら、いつもの画面は閉じる。
        let leave: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.stage == .dashboard, !self.isPressingIcon else { return }
                self.close()
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (.default, NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main, using: leave)),
            (workspace, workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: leave))
        ]
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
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

    /// 二段目のアイコンを掴んだ。
    func lift(_ item: ShelfItem, at point: CGPoint) {
        guard model.stage == .shelf, !model.isBusy, model.incoming == nil else { return }
        animate {
            model.message = nil
            model.beginIncoming(item.id, at: point)
        }
    }

    func carry(to point: CGPoint) {
        guard let incoming = model.incoming else { return }
        model.moveIncoming(to: point)
        let landing = landing(at: point)
        guard landing != incoming.landing else { return }
        animate { model.previewIncoming(at: landing) }
        if case .bar(let index) = landing { model.barMark = barMark(at: index) } else { model.barMark = nil }
    }

    private func landing(at point: CGPoint) -> ShelfModel.Landing? {
        guard let panel, point.y < model.barBottom else { return model.incomingSlot(at: point).map { .shelf($0) } }
        let place = CGPoint(x: point.x + panel.frame.minX, y: max(point.y, 1) + panelTop)
        guard engine.canPlace(at: place) else { return nil }
        return .bar(model.others(in: .bar).filter { (engine.frame(of: $0)?.midX ?? .infinity) < place.x }.count)
    }

    /// 実際に入る場所。左隣のアイコンの右端か、先頭ならいちばん左。
    private func barMark(at index: Int) -> CGFloat? {
        let row = model.others(in: .bar)
        let x = index > 0 ? engine.frame(of: row[index - 1])?.maxX
            : (row + model.locked.map(\.id) + [engine.ownIcon()].compactMap { $0 }).compactMap { engine.frame(of: $0)?.minX }.filter { $0 > 0 }.min()
        return x.map { $0 - (panel?.frame.minX ?? 0) }
    }

    func drop(at point: CGPoint) {
        guard model.incoming != nil else { return }
        carry(to: point)
        let changes = model.incomingChanges
        animate { model.endIncoming(keep: changes) }
        if changes { finishEditing() }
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
