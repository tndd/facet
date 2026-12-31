import AppKit
import SwiftUI
import FacetCore

// MARK: - Notes UI & Font Scale Environment

private struct NotesUIScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.0
}

private struct NotesFontScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.0
}

extension EnvironmentValues {
    var notesUIScale: CGFloat {
        get { self[NotesUIScaleKey.self] }
        set { self[NotesUIScaleKey.self] = newValue }
    }

    var notesFontScale: CGFloat {
        get { self[NotesFontScaleKey.self] }
        set { self[NotesFontScaleKey.self] = newValue }
    }
}

/// Helper to round scaled dimensions to crisp half-points / whole points.
@inline(__always)
func nscaled(_ value: CGFloat, by scale: CGFloat) -> CGFloat {
    round(value * scale)
}

@inline(__always)
func nfont(_ value: CGFloat, by scale: CGFloat) -> CGFloat {
    round(value * scale * 2) / 2
}
