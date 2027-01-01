import AppKit
import FacetCore

/// 選ばれた項目の実行。
extension LauncherPanelController {
    func execute(_ item: LauncherResultKind, alternate: Bool) {
        let targetApp = previousApp

        switch item {
        case .app(let app):
            viewModel.frecency.recordUse(id: app.id, query: viewModel.query)
            hide(restoreFocus: false)
            switch app.kind {
            case .application:
                let url = URL(fileURLWithPath: app.path)
                if alternate {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: config)
                }
            case .systemSetting(let urlString):
                if let url = URL(string: urlString) {
                    NSWorkspace.shared.open(url)
                }
            }

        case .file(let hit):
            let parsedTerm = ParsedLauncherQuery.parse(
                viewModel.query,
                forcedMode: viewModel.activeTab == .all ? nil : viewModel.activeTab,
                notePrefixes: viewModel.quickNotePrefixes
            ).term
            viewModel.frecency.recordUse(id: hit.id, query: parsedTerm)
            hide(restoreFocus: false)
            let url = URL(fileURLWithPath: hit.path)
            if alternate {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url)
            }

        case .clipboard(let entry):
            let shouldAutoPaste = getConfig().autoPasteClipboard && !alternate
            hide(restoreFocus: false)
            viewModel.clipboardMonitor.copyAndOptionallyPaste(
                entry,
                autoPaste: shouldAutoPaste,
                targetApp: targetApp,
                actions: actions
            )
            if !shouldAutoPaste {
                toast.show(message: "クリップボードにコピーしました")
            }

        case .command(let cmd):
            viewModel.frecency.recordUse(id: cmd.id, query: viewModel.query)
            hide(restoreFocus: false)
            switch cmd.action {
            case .openFacetSettings:
                onOpenFacetSettings()
            case .toggleAppearance:
                actions.perform(.toggleAppearance)
            case .toggleAntiSleep:
                actions.perform(.toggleAntiSleep)
            case .lockScreen:
                actions.perform(.lockScreen)
            case .startScreenSaver:
                actions.perform(.startScreenSaver)
            case .openClipboardHistory:
                show(mode: .clipboard)
            case .openNotesBoard:
                onOpenNotesBoard()
            case .openQuickTerminal:
                show(mode: .terminal)
            }
        }
    }
}
