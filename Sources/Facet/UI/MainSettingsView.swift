import SwiftUI
import AppKit
import FacetCore

struct MainSettingsView: View {
    @ObservedObject var state: AppState

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    FacetAppIconView(size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text("Facet")
                                .font(.system(size: 13.5, weight: .semibold))
                            if state.isStaging {
                                Text("STAGING")
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.indigo, in: Capsule())
                            }
                        }
                        Text(state.antiSleepState.isActive ? "スリープ防止中" : "常駐ユーティリティ")
                            .font(.system(size: 10.5))
                            .foregroundStyle(state.antiSleepState.isActive ? .green : .secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 10)

                List(SettingsTab.allCases, selection: $state.selectedTab) { tab in
                    HStack(spacing: 9) {
                        SidebarIconBadge(
                            symbol: tab.symbol,
                            topColor: tab.badgeColors.top,
                            bottomColor: tab.badgeColors.bottom
                        )
                        Text(tab.title)
                            .font(.system(size: 13))
                    }
                    .padding(.vertical, 2)
                    .tag(tab)
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 196, ideal: 210, max: 235)
        } detail: {
            Group {
                switch state.selectedTab {
                case .dashboard:   OverviewSettingsPane(state: state, drawer: state.drawer)
                case .performance: PerformanceMonitorPane(state: state, telemetry: state.telemetry, analytics: state.analytics)
                case .battery:     BatteryAnalyticsPane(state: state, telemetry: state.telemetry, analytics: state.analytics)
                case .keys:        KeysTriggersPane(state: state, trackpad: state.trackpad)
                case .mouse:       WindowMousePane(state: state)
                case .menuBar:     MenuBarDrawerPane(state: state, drawer: state.drawer)
                case .launcher:    LauncherSettingsPane(state: state, launcherStats: state.launcherStats)
                case .notes:       NotesSettingsPane(store: state.noteStore, detailUIScale: $state.config.notes.detailUIScale, bodyFontSizePx: $state.config.notes.bodyFontSizePx, quickNotePrefixes: $state.config.notes.quickNotePrefixes, onOpenBoard: { state.openNotesBoard() })
                case .sound:       SoundSettingsPane(state: state, store: state.soundStore)
                }
            }
            .navigationTitle(state.selectedTab.title)
            .frame(minWidth: 490, minHeight: 460)
        }
        .frame(minWidth: 700, idealWidth: 760, minHeight: 500, idealHeight: 580)
    }
}
