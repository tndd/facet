import AppKit
import SwiftUI
import FacetCore

struct LauncherView: View {
    @ObservedObject var vm: LauncherViewModel
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var metrics: LauncherLayoutMetrics { vm.layoutMetrics }
    private var s: CGFloat { metrics.scale }
    private var panelWidth: CGFloat { metrics.panelWidth }

    private var hasBodyContent: Bool {
        if vm.effectiveMode == .clipboard || vm.effectiveMode == .note || vm.effectiveMode == .terminal {
            return true
        }
        return !vm.results.isEmpty
    }

    private var dynamicListHeight: CGFloat {
        metrics.listHeight(resultCount: vm.results.count, maxVisibleResults: vm.maxVisibleResults)
    }

    var body: some View {
        VStack(spacing: 0) {
            LauncherSearchHeader(vm: vm, searchFocused: $searchFocused)

            if hasBodyContent {
                Divider().opacity(colorScheme == .dark ? 0.55 : 0.45)

                if vm.effectiveMode == .terminal {
                    TerminalModeView(
                        vm: vm,
                        session: vm.terminalSession,
                        scale: min(1.15, max(0.85, s / 1.2))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if vm.effectiveMode == .clipboard {
                    LauncherClipboardView(vm: vm)
                } else if vm.effectiveMode == .note {
                    LauncherNoteHintBar(vm: vm, searchFocused: $searchFocused)
                } else {
                    standardListBody
                }
            }
        }
        .frame(
            width: vm.morphWidth ?? panelWidth,
            height: vm.morphHeight,
            alignment: .top
        )
        .background(
            ZStack {
                VisualEffectBackdrop()
                launcherBackdropTint
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: round(16 * s), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: round(16 * s), style: .continuous)
                .strokeBorder(
                    vm.effectiveMode == .all
                        ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.14))
                        : vm.modeAccent.opacity(colorScheme == .dark ? 0.52 : 0.45),
                    lineWidth: vm.effectiveMode == .all ? 0.75 : 1.25
                )
        )
        .onAppear {
            if !(vm.effectiveMode == .terminal && vm.terminalSession.isFullscreenTerminalActive) {
                searchFocused = true
            }
        }
        .onChange(of: vm.effectiveMode) { _, newMode in
            if !(newMode == .terminal && vm.terminalSession.isFullscreenTerminalActive) {
                searchFocused = true
                DispatchQueue.main.async {
                    searchFocused = true
                }
            }
        }
    }

    private var launcherBackdropTint: Color {
        let opacity = max(0.0, min(0.85, vm.backdropOpacity))
        if colorScheme == .dark {
            // Preserve the translucent glass material while darkening enough to keep text readable over bright backgrounds.
            return Color(red: 0.08, green: 0.08, blue: 0.10).opacity(opacity)
        } else {
            return Color.white.opacity(opacity)
        }
    }

    // MARK: - Standard Results List (Apps / Commands / Files)

    private var standardListBody: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: round(2 * s)) {
                    ForEach(Array(vm.results.enumerated()), id: \.element.id) { idx, item in
                        LauncherRowView(
                            item: item,
                            icon: vm.icon(for: item),
                            index: idx,
                            isSelected: idx == vm.selectedIndex,
                            showRevealInFinder: vm.isCommandHeld && idx == vm.selectedIndex && item.canRevealInFinder,
                            accent: vm.modeAccent,
                            scale: s
                        )
                        .help(item.diagnostic)
                        .id(item.id)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            vm.activate(index: idx)
                        }
                    }
                }
                .padding(.horizontal, round(8 * s))
                .padding(.vertical, round(6 * s))
            }
            .onChange(of: vm.selectedIndex) { _, newIdx in
                if vm.results.indices.contains(newIdx) {
                    proxy.scrollTo(vm.results[newIdx].id, anchor: .center)
                }
            }
        }
        .frame(height: dynamicListHeight)
    }
}

// MARK: - Translucent Native Material Backdrop

private struct VisualEffectBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
