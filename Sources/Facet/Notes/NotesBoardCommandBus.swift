import FacetCore
import Foundation
import SwiftUI

// MARK: - Board Layout & Command Bridge

enum NotesBoardLayoutMode: String {
    case grid
    case list
}

@MainActor
final class NotesBoardCommandBus: ObservableObject {
    @Published var focusSearchTrigger: Int = 0
    @Published var focusComposerTrigger: Int = 0
    @Published var toggleSidebarTrigger: Int = 0
    @Published var detailUIScale: Double = NotesConfig.defaultDetailUIScale
    @Published var bodyFontSizePx: Double = NotesConfig.defaultBodyFontSizePx
    @Published var quickNotePrefixes: [String] = NotesConfig.defaultQuickNotePrefixes

    /// Non-published state so toggling composer expansion never animates or re-renders the whole board.
    var isComposerExpanded: Bool = false

    var onOpenSettings: (() -> Void)?
    var onCloseWindow: (() -> Void)?
    var onEscape: (() -> Bool)?
    /// Direct non-published trigger to close an open note editor overlay without re-rendering the board.
    var onRequestCloseEditor: (() -> Void)?

    func requestFocusSearch() {
        focusSearchTrigger &+= 1
    }

    func requestFocusComposer() {
        focusComposerTrigger &+= 1
    }

    func requestToggleSidebar() {
        toggleSidebarTrigger &+= 1
    }

    func requestOpenSettings() {
        onOpenSettings?()
    }

    func requestCloseWindow() {
        onCloseWindow?()
    }
}
