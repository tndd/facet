import AppKit
import FacetCore
import SwiftUI

// MARK: - Fast Native AppKit Output Renderer for Warp-Style Command Blocks

/// High-performance, read-only, selectable `NSTextView` bridge that renders `NSAttributedString` directly.
/// Eliminates the super-linear O(S^2) layout/draw bottleneck of SwiftUI's `Text(AttributedString)` on heavily colored output (`eza`/`la`, `rg`, `git diff`).
struct TerminalBlockOutputView: NSViewRepresentable {
    let lines: [[TerminalStyledSpan]]
    let revision: UInt64
    let fontSize: CGFloat
    let isDark: Bool

    final class Coordinator {
        var lastRevision: UInt64 = .max
        var lastFontSize: CGFloat = -1
        var lastIsDark: Bool?
        var cachedWidth: CGFloat = -1
        var cachedHeight: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> TerminalOutputNSTextView {
        let textView = TerminalOutputNSTextView(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.usesFindBar = false
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.required, for: .vertical)
        applyContentIfNeeded(to: textView, coordinator: context.coordinator)
        return textView
    }

    func updateNSView(_ nsView: TerminalOutputNSTextView, context: Context) {
        applyContentIfNeeded(to: nsView, coordinator: context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TerminalOutputNSTextView, context: Context) -> CGSize? {
        let proposedWidth: CGFloat
        if let w = proposal.width, w.isFinite, w > 20 {
            proposedWidth = floor(w)
        } else if nsView.bounds.width > 20 {
            proposedWidth = floor(nsView.bounds.width)
        } else {
            proposedWidth = 680
        }

        let coordinator = context.coordinator
        applyContentIfNeeded(to: nsView, coordinator: coordinator)

        if abs(coordinator.cachedWidth - proposedWidth) < 0.5 && coordinator.cachedHeight > 0 {
            return CGSize(width: proposedWidth, height: coordinator.cachedHeight)
        }

        guard let container = nsView.textContainer, let layoutManager = nsView.layoutManager else {
            return CGSize(width: proposedWidth, height: 18)
        }
        if abs(container.containerSize.width - proposedWidth) >= 0.5 {
            container.containerSize = NSSize(width: proposedWidth, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        let height = max(ceil(fontSize + 4), ceil(used.height))
        coordinator.cachedWidth = proposedWidth
        coordinator.cachedHeight = height
        return CGSize(width: proposedWidth, height: height)
    }

    private func applyContentIfNeeded(to textView: TerminalOutputNSTextView, coordinator: Coordinator) {
        if coordinator.lastRevision == revision
            && abs(coordinator.lastFontSize - fontSize) < 0.01
            && coordinator.lastIsDark == isDark {
            return
        }
        coordinator.lastRevision = revision
        coordinator.lastFontSize = fontSize
        coordinator.lastIsDark = isDark
        coordinator.cachedWidth = -1
        coordinator.cachedHeight = 0

        let attributed = TerminalColorPalette.nsAttributedString(for: lines, fontSize: fontSize, isDark: isDark)
        textView.textStorage?.setAttributedString(attributed)
    }
}

final class TerminalOutputNSTextView: NSTextView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let container = textContainer, newSize.width > 20, abs(container.containerSize.width - newSize.width) >= 0.5 {
            container.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // Never trap scroll wheel inside non-scrolling block output; forward to enclosing SwiftUI ScrollView
        nextResponder?.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // Read-only block output should not beep on stray keypresses
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods == .command {
            super.keyDown(with: event)
        }
    }
}
