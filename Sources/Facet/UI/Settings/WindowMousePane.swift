import SwiftUI
import FacetCore

struct WindowMousePane: View {
    @ObservedObject var state: AppState
    @State private var showSpaceAdvanced = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    WindowGestureVisualCard(
                        mode: .move,
                        enabled: $state.config.windowControl.moveEnabled,
                        modifier: $state.config.windowControl.moveModifier
                    )
                    WindowGestureVisualCard(
                        mode: .resize,
                        enabled: $state.config.windowControl.resizeEnabled,
                        modifier: $state.config.windowControl.resizeModifier
                    )
                }
                .padding(.vertical, 4)
            } header: {
                Text("ウィンドウ操作")
            } footer: {
                Text("修飾キーを押しながらウィンドウ上でポインタを動かすだけで操作できます。キーボードショートカット使用時は自動で一時停止します。")
            }

            Section {
                Toggle("縦スクロールの方向を反転", isOn: $state.config.scroll.reverseMouseVertical)

                Picker("スクロール単位", selection: $state.config.scroll.scrollUnitMode) {
                    Text("行").tag(ScrollUnitMode.byLines)
                    Text("ピクセル").tag(ScrollUnitMode.byPixels)
                    Text("倍率").tag(ScrollUnitMode.multiplier)
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    switch state.config.scroll.scrollUnitMode {
                    case .byLines:
                        HStack {
                            Text("スクロール量")
                            Spacer()
                            Text("\(Int(state.config.scroll.scrollLines)) 行")
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Slider(value: $state.config.scroll.scrollLines, in: 1...12, step: 1)

                    case .byPixels:
                        HStack {
                            Text("スクロール量")
                            Spacer()
                            Text("\(Int(state.config.scroll.scrollPixels)) px")
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Slider(value: $state.config.scroll.scrollPixels, in: 10...160, step: 2)

                    case .multiplier:
                        HStack {
                            Text("速度倍率")
                            Spacer()
                            Text(String(format: "%.1fx", state.config.scroll.mouseScrollSpeed))
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Slider(value: $state.config.scroll.mouseScrollSpeed, in: 0.4...4.0, step: 0.1)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: state.config.scroll.scrollUnitMode)
            } header: {
                Text("外付けマウスのスクロール")
            } footer: {
                Text("トラックパッドの「ナチュラルなスクロール」はそのまま維持し、外付けマウスのホイール操作だけを独立して調整します。")
            }

            Section {
                Toggle("横スクロールで操作スペースを切り替え", isOn: $state.config.scroll.horizontalSpaceSwitchEnabled)

                Toggle("左右の移動方向を反転", isOn: $state.config.scroll.horizontalSpaceInvert)
                    .disabled(!state.config.scroll.horizontalSpaceSwitchEnabled)

                DisclosureGroup("詳細設定", isExpanded: $showSpaceAdvanced) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("連続切り替えの防止間隔")
                            Spacer()
                            Text("\(state.config.scroll.horizontalSpaceCooldownMs) ms")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Slider(
                            value: Binding(
                                get: { Double(state.config.scroll.horizontalSpaceCooldownMs) },
                                set: { state.config.scroll.horizontalSpaceCooldownMs = Int($0) }
                            ),
                            in: 120...600,
                            step: 20
                        )
                        .disabled(!state.config.scroll.horizontalSpaceSwitchEnabled)
                    }
                }
            } header: {
                Text("操作スペースの切り替え")
            } footer: {
                Text("外付けマウスのチルトホイールや横スクロールホイールに対応しています。トラックパッドのスワイプには干渉しません。")
            }
        }
        .formStyle(.grouped)
    }
}
