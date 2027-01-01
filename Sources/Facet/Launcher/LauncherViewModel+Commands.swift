import SwiftUI

extension LauncherViewModel {
    static let builtInCommands: [LauncherCommand] = [
        LauncherCommand(
            id: "cmd:facet.settings",
            title: "Facet 設定を開く",
            subtitle: "ダッシュボード・キー設定・バッテリー監視",
            symbol: .system("slider.horizontal.3"),
            tint: .indigo,
            keywords: ["facet", "settings", "設定", "preferences"],
            action: .openFacetSettings
        ),
        LauncherCommand(
            id: "cmd:facet.clipboard",
            title: "クリップボード履歴を開く",
            subtitle: "最近コピーしたテキストを検索・ペースト",
            symbol: .system("doc.on.clipboard"),
            tint: .teal,
            keywords: ["clipboard", "clip", "cb", "クリップボード", "履歴", "copy"],
            action: .openClipboardHistory
        ),
        LauncherCommand(
            id: "cmd:facet.notesboard",
            title: "メモボードを開く",
            subtitle: "保存したメモの閲覧・検索・付箋表示",
            symbol: .system("note.text"),
            tint: .yellow,
            keywords: ["note", "notes", "board", "keep", "memo", "メモ", "付箋", "付箋ボード", "メモ一覧"],
            action: .openNotesBoard
        ),
        LauncherCommand(
            id: "cmd:facet.terminal",
            title: "クイックターミナルを開く",
            subtitle: "使い捨ての Warp 風ターミナル（t + Space）",
            symbol: .system("terminal.fill"),
            tint: .teal,
            keywords: ["terminal", "shell", "zsh", "bash", "cli", "warp", "ターミナル", "シェル"],
            action: .openQuickTerminal
        ),
        LauncherCommand(
            id: "cmd:facet.appearance",
            title: "ライト / ダークモード切替",
            subtitle: "macOS の外観モードを即時切り替え",
            symbol: .system("circle.lefthalf.filled"),
            tint: .orange,
            keywords: ["dark", "light", "appearance", "theme", "ダーク", "ライト", "外観"],
            action: .toggleAppearance
        ),
        LauncherCommand(
            id: "cmd:facet.antisleep",
            title: "スリープ防止を切替",
            subtitle: "Facet Anti-Sleep のオン / オフ",
            symbol: .mug(filled: true),
            tint: .green,
            keywords: ["sleep", "antisleep", "awake", "caffeine", "スリープ", "防止"],
            action: .toggleAntiSleep
        ),
        LauncherCommand(
            id: "cmd:facet.lock",
            title: "画面をロック",
            subtitle: "macOS を即座にロック画面へ",
            symbol: .system("lock.fill"),
            tint: .blue,
            keywords: ["lock", "screen", "ロック"],
            action: .lockScreen
        ),
        LauncherCommand(
            id: "cmd:facet.screensaver",
            title: "スクリーンセーバーを起動",
            subtitle: "ScreenSaverEngine を開始",
            symbol: .system("sparkles.tv"),
            tint: .purple,
            keywords: ["screensaver", "saver", "スクリーンセーバー"],
            action: .startScreenSaver
        )
    ]
}
