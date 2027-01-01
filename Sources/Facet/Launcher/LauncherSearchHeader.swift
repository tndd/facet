import AppKit
import SwiftUI
import FacetCore

extension LauncherViewModel {
    var layoutMetrics: LauncherLayoutMetrics {
        LauncherLayoutMetrics(
            windowScale: windowScale,
            widthScale: widthScale,
            terminalWidth: terminalWidth,
            terminalHeight: terminalHeight
        )
    }

    /// 現在のモードを示す色。入力欄・枠・選択行でそろえる。
    var modeAccent: Color {
        switch effectiveMode {
        case .all:       return .accentColor
        case .files:     return .orange
        case .clipboard: return .teal
        case .terminal:  return Color(red: 0.24, green: 0.78, blue: 0.68)
        case .note:
            return quickNoteColor == .neutral
                ? Color(red: 0.94, green: 0.72, blue: 0.14)
                : quickNoteColor.swatchColor
        }
    }
}

/// 入力欄と、モードの記号・名前。
struct LauncherSearchHeader: View {
    @ObservedObject var vm: LauncherViewModel
    let searchFocused: FocusState<Bool>.Binding

    private var s: CGFloat { vm.layoutMetrics.scale }
    private var headerAccent: Color { vm.modeAccent }

    var body: some View {
        HStack(alignment: (vm.effectiveMode == .note || vm.effectiveMode == .terminal) ? .top : .center, spacing: round(10 * s)) {
            if vm.effectiveMode == .note {
                ZStack {
                    RoundedRectangle(cornerRadius: round(7 * s), style: .continuous)
                        .fill(headerAccent.opacity(0.16))
                    Image(systemName: headerSymbol)
                        .font(.system(size: round(14 * s), weight: .semibold))
                        .foregroundStyle(headerAccent)
                }
                .frame(width: round(26 * s), height: round(26 * s))
                .padding(.top, round(1 * s))
            } else {
                Image(systemName: headerSymbol)
                    .font(.system(size: round(18 * s), weight: .medium))
                    .foregroundStyle(headerAccent)
                    .frame(width: round(24 * s))
                    .padding(.top, vm.effectiveMode == .terminal ? round(2 * s) : 0)
            }

            if vm.effectiveMode == .note {
                TextField(placeholderText, text: $vm.query, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: round(17 * s), weight: .regular))
                    .lineLimit(1...10)
                    .focused(searchFocused)
                    .disableAutocorrection(true)
                    .padding(.top, round(1 * s))
            } else if vm.effectiveMode == .terminal {
                TextField(placeholderText, text: $vm.query, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: round(17.5 * s), weight: .regular, design: .monospaced))
                    .lineLimit(1...4)
                    .focused(searchFocused)
                    .disableAutocorrection(true)
                    .disabled(vm.terminalSession.isFullscreenTerminalActive)
                    .opacity(vm.terminalSession.isFullscreenTerminalActive ? 0.45 : 1.0)
                    .padding(.top, round(1 * s))
            } else {
                TextField(placeholderText, text: $vm.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: round(20 * s), weight: .regular))
                    .focused(searchFocused)
                    .disableAutocorrection(true)
            }

            if vm.isSearchingFiles {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.78 * s)
            } else if !vm.query.isEmpty {
                Button {
                    vm.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: round(14 * s)))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, (vm.effectiveMode == .note || vm.effectiveMode == .terminal) ? round(4 * s) : 0)
            }

            if let badge = modeHeaderBadge {
                Text(badge)
                    .font(.system(size: round(11 * s), weight: .semibold))
                    .foregroundStyle(headerAccent)
                    .padding(.horizontal, round(8 * s))
                    .padding(.vertical, round(3.5 * s))
                    .background(headerAccent.opacity(0.14), in: Capsule())
                    .fixedSize()
                    .padding(.top, vm.effectiveMode == .terminal ? round(2 * s) : 0)
            }
        }
        .padding(.horizontal, round(16 * s))
        .padding(.vertical, round(13 * s))
    }

    private var headerSymbol: String {
        switch vm.effectiveMode {
        case .all:       return "magnifyingglass"
        case .files:     return "doc.text.magnifyingglass"
        case .clipboard: return "doc.on.clipboard"
        case .note:      return "square.and.pencil"
        case .terminal:  return "terminal.fill"
        }
    }

    private var modeHeaderBadge: String? {
        switch vm.effectiveMode {
        case .files:     return "ドキュメント"
        case .clipboard: return "クリップボード"
        case .terminal:  return "ターミナル"
        case .all, .note: return nil
        }
    }

    private var placeholderText: String {
        switch vm.effectiveMode {
        case .all:       return "アプリを検索"
        case .files:     return "ドキュメントを検索"
        case .clipboard: return "クリップボードを検索"
        case .note:      return "メモを入力…（#タグ で分類）"
        case .terminal:
            if vm.terminalSession.isFullscreenTerminalActive {
                return "フルスクリーン TUI 実行中（キー入力は下の端末へ送信）"
            }
            return vm.terminalSession.isCommandRunning ? "標準入力を送信…" : "コマンドを入力…"
        }
    }
}
