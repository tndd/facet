import AppKit
import FacetCore

/// メモの保存先と、メモボード・付箋ウィンドウ。
@MainActor
final class NotesCoordinator {
    let store: NoteStore
    private let floating: FloatingNoteWindowController
    private let board: NotesBoardWindowController

    init(environment: AppEnvironment, config: NotesConfig,
         onScaleChange: @escaping (Double) -> Void, onOpenSettings: @escaping () -> Void) {
        let store = NoteStore(fileURL: environment.notesFileURL)
        let board = NotesBoardWindowController(
            store: store,
            defaults: environment.defaults,
            frameAutosaveName: environment.notesBoardWindowAutosaveName,
            initialDetailUIScale: config.detailUIScale,
            initialBodyFontSizePx: config.bodyFontSizePx,
            initialQuickNotePrefixes: config.quickNotePrefixes,
            onScaleChange: onScaleChange,
            onOpenSettings: onOpenSettings
        )
        self.store = store
        self.board = board
        floating = FloatingNoteWindowController(store: store, onOpenBoard: { [weak board] in board?.show() })
    }

    func start() {
        floating.start()
    }

    func openBoard() {
        board.show()
    }

    func owns(_ window: NSWindow) -> Bool {
        board.owns(window) || floating.owns(window)
    }

    func apply(_ cfg: NotesConfig, from old: NotesConfig) {
        if cfg.detailUIScale != old.detailUIScale {
            board.updateDetailUIScale(cfg.detailUIScale)
        }
        if cfg.bodyFontSizePx != old.bodyFontSizePx {
            board.updateBodyFontSizePx(cfg.bodyFontSizePx)
        }
        if cfg.quickNotePrefixes != old.quickNotePrefixes {
            board.updateQuickNotePrefixes(cfg.quickNotePrefixes)
        }
    }

    /// ランチャーから `k ` などで保存するクイックメモ。読み込みに失敗している間は上書きしない。
    func saveQuickNote(_ rawBody: String, color: NoteColor) -> Bool {
        guard !store.readBlocked else { return false }
        let parsed = NoteTagParser.parseQuickNote(rawBody)
        store.createNote(title: "", body: parsed.body, color: color, labels: parsed.tags, isFloating: false)
        return true
    }
}
