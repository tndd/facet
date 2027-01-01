import FacetCore
import Foundation
import SwiftUI

struct LauncherCommand: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: ActionSymbol
    let tint: Color
    let keywords: [String]
    let action: ActionKind

    enum ActionKind: Sendable {
        case openFacetSettings
        case toggleAppearance
        case toggleAntiSleep
        case lockScreen
        case startScreenSaver
        case openClipboardHistory
        case openNotesBoard
        case openQuickTerminal
    }
}

enum LauncherResultKind: Identifiable {
    case app(IndexedApp)
    case file(SpotlightFileHit)
    case clipboard(ClipboardEntry)
    case command(LauncherCommand)

    var id: String {
        switch self {
        case .app(let app):       return app.id
        case .file(let hit):      return hit.id
        case .clipboard(let c):   return "clip:\(c.id.uuidString)"
        case .command(let cmd):   return cmd.id
        }
    }

    var title: String {
        switch self {
        case .app(let app):       return app.localizedName
        case .file(let hit):      return hit.name
        case .clipboard(let c):   return c.singleLinePreview
        case .command(let cmd):   return cmd.title
        }
    }

    var subtitle: String {
        switch self {
        case .app(let app):       return app.subtitle
        case .file(let hit):      return hit.parentDisplayPath
        case .clipboard(let c):
            let appLabel = c.sourceAppName ?? "クリップボード"
            let timeLabel = LauncherViewModel.relativeTimeString(from: c.copiedAt)
            return "\(appLabel) · \(timeLabel)"
        case .command(let cmd):   return cmd.subtitle
        }
    }

    var badgeText: String? {
        switch self {
        case .app(let app):
            switch app.kind {
            case .application:    return nil
            case .systemSetting:  return "設定"
            }
        case .file(let hit):      return hit.isApplication ? "アプリ" : (hit.isDirectory ? "フォルダ" : "ドキュメント")
        case .clipboard:          return nil
        case .command:            return "Facet"
        }
    }

    var canRevealInFinder: Bool {
        filePath != nil
    }

    var isApplication: Bool {
        switch self {
        case .app(let app):
            if case .application = app.kind { return true }
            return false
        case .file(let hit): return hit.isApplication
        default: return false
        }
    }

    var diagnostic: String {
        switch self {
        case .app(let app): return app.origin + " · " + app.path
        case .file(let hit): return hit.origin + " · " + hit.path
        default: return title
        }
    }

    var filePath: String? {
        switch self {
        case .app(let app):
            if case .application = app.kind { return app.path }
            return nil
        case .file(let hit):      return hit.path
        case .clipboard, .command: return nil
        }
    }
}
