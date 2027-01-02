import SwiftUI
import AppKit
import FacetCore

struct MenuBarSettingsPane: View {
    @ObservedObject var state: AppState
    @ObservedObject var shelf: ShelfCoordinator

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ForEach(MenuBarMode.allCases, id: \.self) { mode in
                        MenuBarModePreviewCard(
                            mode: mode,
                            isSelected: state.config.menuBarMode == mode,
                            antiSleepActive: state.antiSleepState.isActive
                        ) {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                state.config.menuBarMode = mode
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("表示スタイル")
            } footer: {
                Text("「非表示」を選んでもランチャーや Alfred から Facet を開くことでいつでも設定画面を表示できます。表示位置はメニューバー上で ⌘ ドラッグした場所が記憶されます。")
            }

            if shelf.concealedCount > 0 || shelf.isRestoring {
                Section {
                    HStack {
                        Text("隠しているアイコン \(shelf.concealedCount)件")
                        Spacer()
                        Button("すべてメニューバーへ戻す") { shelf.restoreAll() }
                            .disabled(shelf.isRestoring)
                    }
                } header: {
                    Text("収納")
                } footer: {
                    if let failure = shelf.restoreFailure { Text(failure).foregroundStyle(.red) }
                }
            }
        }
        .formStyle(.grouped)
    }
}
