import AppKit
import SwiftUI

/// Lightweight non-activating floating toast used to confirm actions such as copying a clipboard entry.
/// Holds zero timers when hidden and ignores mouse events so it never steals focus.
@MainActor
final class LauncherToast {
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private var showGeneration: UInt64 = 0

    func show(message: String, symbol: String = "checkmark.circle.fill", duration: TimeInterval = 1.4) {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        showGeneration &+= 1
        let gen = showGeneration

        let toastPanel = ensurePanel(message: message, symbol: symbol)
        position(toastPanel)

        toastPanel.alphaValue = 0
        toastPanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            toastPanel.animator().alphaValue = 1
        }

        let work = DispatchWorkItem { [weak self, weak toastPanel] in
            guard let self, let toastPanel, self.showGeneration == gen else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                toastPanel.animator().alphaValue = 0
            }, completionHandler: { [weak self, weak toastPanel] in
                Task { @MainActor in
                    guard let self, self.showGeneration == gen else { return }
                    toastPanel?.orderOut(nil)
                }
            })
            self.hideWorkItem = nil
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func ensurePanel(message: String, symbol: String) -> NSPanel {
        let content = ToastPillView(message: message, symbol: symbol)
        let hosting = NSHostingController(rootView: content)
        hosting.sizingOptions = [.preferredContentSize]

        if let existing = panel {
            existing.contentViewController = hosting
            existing.contentView?.layoutSubtreeIfNeeded()
            let size = existing.contentView?.fittingSize ?? NSSize(width: 180, height: 40)
            existing.setContentSize(size)
            return existing
        }

        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 180, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.contentViewController = hosting
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.level = .statusBar
        created.ignoresMouseEvents = true
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        created.hidesOnDeactivate = false
        created.contentView?.layoutSubtreeIfNeeded()
        let size = created.contentView?.fittingSize ?? NSSize(width: 180, height: 40)
        created.setContentSize(size)
        panel = created
        return created
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }

        let size = panel.frame.size
        let x = round(visible.midX - size.width / 2.0)
        let y = round(visible.maxY - min(124, visible.height * 0.12) - size.height)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

private struct ToastPillView: View {
    let message: String
    let symbol: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.teal)
            Text(message)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            ZStack {
                ToastBackdrop()
                (colorScheme == .dark
                    ? Color(red: 0.10, green: 0.10, blue: 0.12).opacity(0.82)
                    : Color.white.opacity(0.78))
            }
        )
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12),
                    lineWidth: 0.75
                )
        )
        .fixedSize()
    }
}

private struct ToastBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
