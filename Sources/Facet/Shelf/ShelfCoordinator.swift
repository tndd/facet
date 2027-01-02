import AppKit
import SwiftUI

private final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// 二段目の開閉と、並べ替え・押下の進行。
@MainActor final class ShelfCoordinator {
    let engine: ShelfEngine
    let model = ShelfModel()
    /// 自動で並べ直してよい状態か。
    var canReconcile: () -> Bool = { false }
    var onCountChanged: (() -> Void)?

    private(set) var storedCount = 0
    private(set) var isOpen = false
    private var panel: ShelfPanel?
    private var origin = CGRect.zero
    private var monitors: [Any] = []
    private var closing: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?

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
            panel.ignoresMouseEvents = false
            panel.orderFrontRegardless()
            panel.makeKey()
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
        panel?.ignoresMouseEvents = true
        animate { model.stage = .origin(origin) }
        closing = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 320_000_000) } catch { return }
            panel?.orderOut(nil)
            model.snapshot = nil
        }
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
        panel?.ignoresMouseEvents = busy
    }

    // MARK: - 起動・終了

    func scheduleReconcile(delayNanoseconds: UInt64) {
        guard engine.isActive || engine.hasSavedItems else { return }
        reconcileTask?.cancel()
        reconcileTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delayNanoseconds) } catch { return }
            guard let self, canReconcile(), !isOpen else { return }
            // 並べ直しの途中で取り消さないよう、ここからは別の Task で進める。
            await Task { @MainActor in
                try? await self.engine.reconcile()
                self.updateCount(await self.engine.items())
            }.value
        }
    }

    private func updateCount(_ items: [ShelfItem]) {
        storedCount = items.filter { $0.tier == .shelf }.count
        onCountChanged?()
    }

    func shutdown() async {
        reconcileTask?.cancel()
        removeMonitors()
        panel?.orderOut(nil)
        await engine.shutdown()
    }
}
