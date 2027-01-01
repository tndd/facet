import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case dashboard = "概要"
    case performance = "パフォーマンス"
    case battery = "バッテリー"
    case keys = "キーとジェスチャー"
    case mouse = "ウィンドウとマウス"
    case menuBar = "メニューバー"
    case launcher = "ランチャー"
    case notes = "メモ"
    case sound = "サウンド"

    var id: String { rawValue }
    var title: String { rawValue }

    var symbol: String {
        switch self {
        case .dashboard:   return "square.grid.2x2.fill"
        case .performance: return "gauge.with.dots.needle.33percent"
        case .battery:     return "battery.100percent.bolt"
        case .keys:        return "keyboard"
        case .mouse:       return "computermouse.fill"
        case .menuBar:     return "menubar.rectangle"
        case .launcher:    return "magnifyingglass"
        case .notes:       return "note.text"
        case .sound:       return "speaker.wave.2.fill"
        }
    }

    var badgeColors: (top: Color, bottom: Color) {
        switch self {
        case .dashboard:   return (Color(red: 0.20, green: 0.52, blue: 1.00), Color(red: 0.10, green: 0.36, blue: 0.92))
        case .performance: return (Color(red: 1.00, green: 0.56, blue: 0.18), Color(red: 0.90, green: 0.36, blue: 0.12))
        case .battery:     return (Color(red: 0.24, green: 0.78, blue: 0.36), Color(red: 0.11, green: 0.60, blue: 0.26))
        case .keys:        return (Color(red: 0.36, green: 0.44, blue: 0.98), Color(red: 0.25, green: 0.29, blue: 0.85))
        case .mouse:       return (Color(red: 0.68, green: 0.36, blue: 0.96), Color(red: 0.52, green: 0.20, blue: 0.84))
        case .menuBar:     return (Color(red: 0.16, green: 0.72, blue: 0.70), Color(red: 0.08, green: 0.54, blue: 0.56))
        case .launcher:    return (Color(red: 0.26, green: 0.64, blue: 0.98), Color(red: 0.14, green: 0.42, blue: 0.90))
        case .notes:       return (Color(red: 0.98, green: 0.80, blue: 0.22), Color(red: 0.92, green: 0.62, blue: 0.10))
        case .sound:       return (Color(red: 1.00, green: 0.38, blue: 0.52), Color(red: 0.86, green: 0.20, blue: 0.36))
        }
    }
}
