import AppKit
import FacetCore
import MonitorCore
import SwiftUI

// MARK: - Live Glass Trackpad Visual (3-Finger Force Touch)

struct LiveTrackpadPadView: View {
    let fingers: Int
    let stage: Int
    let pressure: Double
    let requiredStage: Int
    let enabled: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let isForceActive = stage >= requiredStage && fingers >= 3

        HStack(spacing: 16) {
            // Miniature Force Touch Trackpad
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(white: 0.21), Color(white: 0.16)]
                                : [Color(white: 0.94), Color(white: 0.89)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isForceActive
                                    ? Color.accentColor
                                    : (isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.14)),
                                lineWidth: isForceActive ? 1.8 : 0.75
                            )
                    )
                    .shadow(color: isForceActive ? Color.accentColor.opacity(0.28) : .clear, radius: 6)

                // Touch points (live fingers if touching, subtle 3-dot hint when idle)
                HStack(spacing: 14) {
                    let displayCount = fingers > 0 ? min(fingers, 4) : 3
                    let isLive = fingers > 0
                    ForEach(0..<displayCount, id: \.self) { idx in
                        let yOffset: CGFloat = (displayCount == 3 && idx == 1) ? -5 : 0
                        Circle()
                            .fill(
                                isLive
                                    ? (stage >= 2 ? Color.accentColor : Color.accentColor.opacity(0.65))
                                    : Color.primary.opacity(0.14)
                            )
                            .frame(
                                width: isLive ? (stage >= 2 ? 17 : 13) : 11,
                                height: isLive ? (stage >= 2 ? 17 : 13) : 11
                            )
                            .overlay(
                                Circle()
                                    .stroke(Color.accentColor.opacity(isLive && stage >= 1 ? 0.5 : 0), lineWidth: 3)
                                    .scaleEffect(stage >= 2 ? 1.35 : 1.15)
                            )
                            .offset(y: yOffset)
                            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: fingers)
                            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: stage)
                    }
                }
            }
            .frame(width: 118, height: 74)
            .opacity(enabled ? 1.0 : 0.45)

            // Live 2-stage pressure feedback readout
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(fingers > 0 ? "\(fingers)本指を検出中" : "トラックパッドで試せます")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(fingers > 0 ? .primary : .secondary)
                    Spacer()
                    if stage > 0 {
                        Text(stage >= 2 ? "フォースタッチ" : "クリック")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(stage >= 2 ? .white : Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(stage >= 2 ? Color.accentColor : Color.accentColor.opacity(0.14))
                            )
                    }
                }

                // 2-Segment Pressure Meter
                HStack(spacing: 4) {
                    stageSegment(
                        label: "1段目 クリック",
                        fillFraction: stage >= 2 ? 1.0 : (stage == 1 ? max(0.35, pressure) : 0.0),
                        isTarget: requiredStage == 1
                    )
                    stageSegment(
                        label: "2段目 強く押す",
                        fillFraction: stage >= 2 ? max(0.45, pressure) : 0.0,
                        isTarget: requiredStage == 2
                    )
                }
            }
            .opacity(enabled ? 1.0 : 0.5)
        }
        .padding(.vertical, 4)
    }

    private func stageSegment(label: String, fillFraction: Double, isTarget: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(isTarget ? Color.accentColor : Color.accentColor.opacity(0.65))
                        .frame(width: geo.size.width * CGFloat(min(1, max(0, fillFraction))))
                        .animation(.easeOut(duration: 0.12), value: fillFraction)
                }
            }
            .frame(height: 6)

            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(isTarget ? .secondary : .tertiary)
        }
        .frame(maxWidth: .infinity)
    }
}
