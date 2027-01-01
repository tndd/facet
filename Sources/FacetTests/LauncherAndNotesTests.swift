import Foundation
import FacetCore

func runLauncherAndNotesTests() throws {
    do {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        // 名前を固定して、実行のたびに設定ファイルが増えないようにする。
        let suiteName = "dev.tndd.Facet.test.recovery"
        let suite = UserDefaults(suiteName: suiteName)!
        suite.removePersistentDomain(forName: suiteName)
        defer { suite.removePersistentDomain(forName: suiteName) }
        let clips = root.appendingPathComponent("clipboard.json")
        let ranking = root.appendingPathComponent("frecency.json")
        func pending() -> RecoveryNotice? { RecoveryNotice.pending(historyFiles: [clips, ranking], defaults: suite) }
        check(pending() == nil, "退避がなければ知らせない")
        try Data("broken".utf8).write(to: ranking)
        _ = FrecencyStore(url: ranking)
        let notice = pending()
        check(notice?.files.count == 1 && notice?.message.contains("起動履歴") == true
              && notice?.message.contains(notice!.files[0].lastPathComponent) == true, "起動履歴の退避先を知らせる")
        notice?.acknowledge(in: suite)
        check(pending() == nil && AtomicJSONStore.quarantinedFiles(of: ranking).count == 1, "確認後は知らせず、ファイルは残す")
        try Data("broken".utf8).write(to: clips)
        _ = AtomicJSONStore.quarantine(clips)
        check(pending()?.message.contains("クリップボード履歴") == true && pending()?.files.count == 1, "新しい退避だけを知らせる")
    }

    do {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let system = root.appendingPathComponent("Cryptexes/App/System/Applications")
        let apps = root.appendingPathComponent("Applications")
        let safari = system.appendingPathComponent("Safari.app")
        for folder in [safari, apps.appendingPathComponent("Utilities/Example.APP"), apps.appendingPathComponent(".Hidden.app")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: apps.appendingPathComponent("Safari.app"), withDestinationURL: safari)
        let file = root.appendingPathComponent("example.txt")
        try Data().write(to: file)
        let cached: [String?] = [file.path, nil, safari.path]
        func visible() -> [String?] {
            LauncherPathUtilities.visibleResults(cached, limit: 2) { $0 }
        }
        check(visible() == [file.path, nil], "削除前のファイルとパスのないコマンドを表示する")
        try fm.removeItem(at: file)
        check(visible() == [nil, safari.path], "同じキャッシュから削除済みファイルを除き次候補で埋める")
        try Data().write(to: file)
        check(visible() == [file.path, nil], "同一パスが復活すれば候補に戻す")
        let trash = root.appendingPathComponent(".Trashes/501/old.txt")
        try fm.createDirectory(at: trash.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: file, to: trash)
        check(!LauncherPathUtilities.isAvailable(trash.path), "外付けのゴミ箱は実在しても除外")
        check(!LauncherPathUtilities.isAvailable(file.path), "移動前の履歴を除外")
        let watched = LauncherAppDiscovery.watchDirectories(in: [apps.path])
        check(Set(watched.map { URL(fileURLWithPath: $0).lastPathComponent }) == ["Applications", "Utilities"], "索引と同じ一階層を監視")
        let history = root.appendingPathComponent("history")
        let ranking = FrecencyStore(url: history)
        ranking.recordUse(id: "file:example")
        try fm.createDirectory(at: history, withIntermediateDirectories: false)
        ranking.flush()
        check(ranking.persistenceFailed, "起動履歴の書き込み失敗を検知")
        try fm.removeItem(at: history)
        ranking.flush()
        check(!ranking.persistenceFailed && fm.fileExists(atPath: history.path), "失敗後に履歴を再保存")
        // 破損した履歴は原本を退避し、記録を再開する。
        func backups(of url: URL) -> [URL] {
            let names = (try? fm.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
            return names.filter { $0.hasPrefix(url.lastPathComponent + ".corrupt-") }
                .map { url.deletingLastPathComponent().appendingPathComponent($0) }
        }
        try Data("invalid".utf8).write(to: history)
        let broken = FrecencyStore(url: history)
        broken.recordUse(id: "file:another")
        broken.flush()
        check(!broken.persistenceFailed && backups(of: history).count == 1
              && (try? Data(contentsOf: backups(of: history)[0])) == Data("invalid".utf8), "起動履歴の原本を退避")
        check(FrecencyStore(url: history).knownFilePaths().map(\.path) == ["another"], "退避後の記録を保存")

        let clips = root.appendingPathComponent("clips")
        try Data("secret".utf8).write(to: clips)
        let clipboard = ClipboardHistoryStore(maxItems: 10, url: clips)
        check(!clipboard.persistenceFailed && backups(of: clips).count == 1, "クリップボード履歴の原本を退避")
        clipboard.clear()
        check(backups(of: clips).isEmpty, "履歴の消去で退避ファイルも消す")
        let found = LauncherAppDiscovery.applications(in: [apps.path, system.path])
        check(found.map(\.lastPathComponent).sorted() == ["Example.APP", "Safari.app"], "リンクと実体を重複させず、サブフォルダのアプリも検索する")
        check(LauncherAppDiscovery.roots.contains("/System/Cryptexes/App/System/Applications"), "Cryptex 内のシステムアプリを検索対象に含める")

        // isLaunchable supports standard macOS bundles, omitted CFBundleExecutable, and Apple Silicon Wrapped iOS apps
        let stdApp = root.appendingPathComponent("StdApp.app")
        try fm.createDirectory(at: stdApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try Data("<plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>StdBin</string></dict></plist>".utf8)
            .write(to: stdApp.appendingPathComponent("Contents/Info.plist"))
        let stdBin = stdApp.appendingPathComponent("Contents/MacOS/StdBin")
        try Data("#!/bin/sh\n".utf8).write(to: stdBin)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stdBin.path)
        check(LauncherAppDiscovery.isLaunchable(stdApp.path), "isLaunchable accepts standard macOS app bundle")

        let iosApp = root.appendingPathComponent("WrappedIOS.app")
        let innerApp = iosApp.appendingPathComponent("Wrapper/WrappedIOS.app")
        try fm.createDirectory(at: innerApp, withIntermediateDirectories: true)
        try Data("<plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>WrappedIOS</string></dict></plist>".utf8)
            .write(to: innerApp.appendingPathComponent("Info.plist"))
        let iosBin = innerApp.appendingPathComponent("WrappedIOS")
        try Data("#!/bin/sh\n".utf8).write(to: iosBin)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: iosBin.path)
        try fm.createSymbolicLink(at: iosApp.appendingPathComponent("WrappedBundle"), withDestinationURL: innerApp)
        check(LauncherAppDiscovery.isLaunchable(iosApp.path), "isLaunchable accepts Apple Silicon Wrapped iOS app bundle")
        if fm.fileExists(atPath: "/Applications/Safari.app") {
            check(LauncherAppDiscovery.applications().filter { $0.lastPathComponent == "Safari.app" }.count == 1, "実機の Safari を一件だけ検出する")
        }
    }

    // 8. LauncherCore: Query Parser, FuzzyMatcher, FrecencyStore, ClipboardHistoryStore, backward-compatible AppConfig
    do {
        let qAll = ParsedLauncherQuery.parse("safari")
        check(qAll.mode == .all && qAll.term == "safari" && !qAll.explicitPrefix, "Plain query parses as .all")
        let qQuote = ParsedLauncherQuery.parse("'README")
        check(qQuote.mode == .files && qQuote.term == "README" && qQuote.explicitPrefix, "Leading quote enters file mode")
        let qSpace = ParsedLauncherQuery.parse(" Package.swift")
        check(qSpace.mode == .files && qSpace.term == "Package.swift" && qSpace.explicitPrefix, "Leading space enters file mode")
        let qSpaceOnly = ParsedLauncherQuery.parse(" ")
        check(qSpaceOnly.mode == .files && qSpaceOnly.term == "" && qSpaceOnly.explicitPrefix, "Single leading space enters file mode immediately")
        let qF = ParsedLauncherQuery.parse("f invoice")
        check(qF.mode == .files && qF.term == "invoice" && qF.explicitPrefix, "Leading 'f ' enters file mode")
        let qCb = ParsedLauncherQuery.parse("cb token")
        check(qCb.mode == .clipboard && qCb.term == "token" && qCb.explicitPrefix, "Leading 'cb ' enters clipboard mode")
        let qCbOnly = ParsedLauncherQuery.parse("cb")
        check(qCbOnly.mode == .clipboard && qCbOnly.term == "" && qCbOnly.explicitPrefix, "Bare 'cb' enters clipboard mode")
        let qNote = ParsedLauncherQuery.parse("k buy milk")
        check(qNote.mode == .note && qNote.term == "buy milk" && qNote.explicitPrefix, "Leading 'k ' enters note mode preserving body")
        let qNoteEmpty = ParsedLauncherQuery.parse("k ")
        check(qNoteEmpty.mode == .note && qNoteEmpty.term == "" && qNoteEmpty.explicitPrefix, "Bare 'k ' enters note mode with empty body")
        let qNoteM = ParsedLauncherQuery.parse("m call alice")
        check(qNoteM.mode == .note && qNoteM.term == "call alice" && qNoteM.explicitPrefix, "Leading 'm ' enters note mode preserving body")
        let qNoteMEmpty = ParsedLauncherQuery.parse("m ")
        check(qNoteMEmpty.mode == .note && qNoteMEmpty.term == "" && qNoteMEmpty.explicitPrefix, "Bare 'm ' enters note mode with empty body")
        let qMailWord = ParsedLauncherQuery.parse("mail")
        check(qMailWord.mode == .all && qMailWord.term == "mail", "Word 'mail' without space after m stays in .all mode")
        let qKeepWord = ParsedLauncherQuery.parse("keep")
        check(qKeepWord.mode == .all && qKeepWord.term == "keep", "Word 'keep' without space after k stays in .all mode")
        let qNoteN = ParsedLauncherQuery.parse("n buy coffee")
        check(qNoteN.mode == .note && qNoteN.term == "buy coffee" && qNoteN.explicitPrefix, "Leading 'n ' enters note mode preserving body")
        let qNoteNEmpty = ParsedLauncherQuery.parse("n ")
        check(qNoteNEmpty.mode == .note && qNoteNEmpty.term == "" && qNoteNEmpty.explicitPrefix, "Bare 'n ' enters note mode with empty body")
        let qNotesWord = ParsedLauncherQuery.parse("notes")
        check(qNotesWord.mode == .all && qNotesWord.term == "notes", "Word 'notes' without space after n stays in .all mode")
        let qCustomPrefix = ParsedLauncherQuery.parse("memo buy eggs", notePrefixes: ["memo", "q"])
        check(qCustomPrefix.mode == .note && qCustomPrefix.term == "buy eggs" && qCustomPrefix.explicitPrefix, "Custom multi-char note prefix enters note mode")
        let qCustomUpper = ParsedLauncherQuery.parse("Q quick idea", notePrefixes: ["memo", "q"])
        check(qCustomUpper.mode == .note && qCustomUpper.term == "quick idea" && qCustomUpper.explicitPrefix, "Custom note prefix matches case-insensitively")
        let qRemovedDefault = ParsedLauncherQuery.parse("k keep app", notePrefixes: ["q"])
        check(qRemovedDefault.mode == .all && qRemovedDefault.term == "k keep app", "Removed default prefix 'k' no longer triggers note mode")
        let qEmptyPrefixes = ParsedLauncherQuery.parse("k keep app", notePrefixes: [])
        check(qEmptyPrefixes.mode == .all && qEmptyPrefixes.term == "k keep app", "Empty notePrefixes list disables prefix-triggered note mode")

        let sExact = FuzzyMatcher.score(query: "Safari", target: "Safari") ?? -1
        let sPrefix = FuzzyMatcher.score(query: "saf", target: "Safari") ?? -1
        let sAcronym = FuzzyMatcher.score(query: "am", target: "Activity Monitor") ?? -1
        let sSubseq = FuzzyMatcher.score(query: "sfr", target: "Safari") ?? -1
        let sNone = FuzzyMatcher.score(query: "xyz", target: "Safari")
        check(sExact > sPrefix && sPrefix > sSubseq && sAcronym > 0 && sNone == nil, "FuzzyMatcher ranks exact > prefix > subsequence and matches acronyms")
        let sJa = FuzzyMatcher.score(query: "設定", target: "システム設定") ?? -1
        check(sJa > 0, "FuzzyMatcher matches Japanese localized names")

        let frec = FrecencyStore()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        frec.recordUse(id: "app:Chrome", query: "ch", now: t0)
        let chessScore = (FuzzyMatcher.score(query: "ch", target: "Chess") ?? 0) + frec.bonus(for: "app:Chess", query: "ch", now: t0.addingTimeInterval(60))
        let chromeScore = (FuzzyMatcher.score(query: "ch", target: "Google Chrome") ?? 0) + frec.bonus(for: "app:Chrome", query: "ch", now: t0.addingTimeInterval(60))
        check(chromeScore > chessScore, "Recent query latch promotes Google Chrome above Chess for 'ch'")

        for i in 1...10 {
            frec.recordUse(id: "app:Chrome", query: "ch", now: t0.addingTimeInterval(Double(-86_400 * (35 + i))))
        }
        frec.recordUse(id: "app:Chrome", query: "ch", now: t0.addingTimeInterval(-3600))
        frec.recordUse(id: "app:Chess", query: "ch", now: t0.addingTimeInterval(120))
        let chessScoreAfter = (FuzzyMatcher.score(query: "ch", target: "Chess") ?? 0) + frec.bonus(for: "app:Chess", query: "ch", now: t0.addingTimeInterval(180))
        let chromeScoreAfter = (FuzzyMatcher.score(query: "ch", target: "Google Chrome") ?? 0) + frec.bonus(for: "app:Chrome", query: "ch", now: t0.addingTimeInterval(180))
        check(chessScoreAfter > chromeScoreAfter, "Recency-based latch lets newer choice beat older cumulative launches")

        frec.recordUse(id: "app:OldApp", now: t0.addingTimeInterval(-86_400 * 40))
        frec.recordUse(id: "app:Safari", now: t0.addingTimeInterval(60))
        check(frec.bonus(for: "app:Safari", now: t0.addingTimeInterval(120)) > frec.bonus(for: "app:OldApp", now: t0.addingTimeInterval(120)), "Global recency favors recently used apps over stale entries")

        let trimmedURL = FileManager.default.temporaryDirectory.appendingPathComponent("facet-trim-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trimmedURL) }
        let trimmed = ClipboardHistoryStore(maxItems: 20, url: trimmedURL)
        for i in 0..<20 { trimmed.record(text: "item \(i)") }
        trimmed.flush()
        trimmed.maxItems = 10
        trimmed.flush()
        check(ClipboardHistoryStore(maxItems: 20, url: trimmedURL).entries.count == 10, "Lowering the clipboard limit also trims the saved file")

        let cb = ClipboardHistoryStore(maxItems: 10)
        check(!cb.record(text: "   \n\t  "), "Clipboard skips whitespace-only strings")
        check(!cb.record(text: String(repeating: "a", count: ClipboardHistoryStore.maxStoredBytes + 1)), "Clipboard skips oversized >256KB text")
        check(cb.record(text: "hello world", sourceAppName: "Terminal", now: t0), "Clipboard records valid text")
        check(!cb.record(text: "hello world", sourceAppName: "Terminal", now: t0.addingTimeInterval(1)), "Clipboard ignores duplicate top entry")
        check(cb.record(text: "second item", sourceAppName: "Safari", now: t0.addingTimeInterval(2)), "Clipboard prepends new item")
        check(cb.record(text: "hello world", sourceAppName: "Notes", now: t0.addingTimeInterval(3)), "Re-copying older item moves it back to top")
        check(cb.entries.count == 2 && cb.entries[0].text == "hello world" && cb.entries[0].sourceAppName == "Notes", "Clipboard deduplicates and refreshes metadata")
        check(cb.search(query: "safari").count == 1 && cb.search(query: "hello").count == 1, "Clipboard search matches text and source app")
        let multilineEntry = ClipboardEntry(text: "  line1\n\tline2\r\nline3  ")
        check(multilineEntry.singleLinePreview == "line1  line2 line3" && multilineEntry.lineCount == 3 && multilineEntry.characterCount == "  line1\n\tline2\r\nline3  ".count, "ClipboardEntry precomputes preview, lineCount, and characterCount")
        let exact140WithTrailingNewline = ClipboardEntry(text: String(repeating: "a", count: 140) + "\n  ")
        check(exact140WithTrailingNewline.singleLinePreview == String(repeating: "a", count: 140), "ClipboardEntry does not append ellipsis when only trailing whitespace follows 140 chars")
        let over140 = ClipboardEntry(text: String(repeating: "a", count: 140) + "b")
        check(over140.singleLinePreview == String(repeating: "a", count: 140) + "…", "ClipboardEntry appends ellipsis when non-whitespace exceeds 140 chars")

        let legacyJSON = #"{"menuBarMode":"hidden","remapTopRowWithoutFn":true,"antiSleepOnLaunch":false}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AppConfig.self, from: legacyJSON)
        check(decodedLegacy.menuBarMode == .hidden && decodedLegacy.launcher == LauncherConfig(), "Legacy AppConfig JSON decodes cleanly with default LauncherConfig")
        check(decodedLegacy.notes == NotesConfig() && abs(decodedLegacy.notes.detailUIScale - 1.0) < 0.001 && abs(decodedLegacy.notes.bodyFontSizePx - 16.0) < 0.001, "Legacy AppConfig JSON decodes cleanly with default NotesConfig (1.0 / 16px)")
        let migratedLegacyFontScale = try JSONDecoder().decode(NotesConfig.self, from: #"{"detailUIScale": 1.15, "fontScale": 1.2}"#.data(using: .utf8)!)
        check(abs(migratedLegacyFontScale.detailUIScale - 1.15) < 0.001 && abs(migratedLegacyFontScale.bodyFontSizePx - 19.0) < 0.001, "Legacy NotesConfig fontScale migrates cleanly to bodyFontSizePx")
        let clampedHighNotes = try JSONDecoder().decode(NotesConfig.self, from: #"{"detailUIScale": 2.5, "bodyFontSizePx": 40}"#.data(using: .utf8)!)
        let clampedLowNotes = try JSONDecoder().decode(NotesConfig.self, from: #"{"detailUIScale": 0.2, "bodyFontSizePx": 4}"#.data(using: .utf8)!)
        check(abs(clampedHighNotes.detailUIScale - 1.4) < 0.001 && abs(clampedLowNotes.detailUIScale - 0.75) < 0.001, "NotesConfig clamps detailUIScale to 0.75...1.4")
        check(abs(clampedHighNotes.bodyFontSizePx - 24.0) < 0.001 && abs(clampedLowNotes.bodyFontSizePx - 10.0) < 0.001, "NotesConfig clamps bodyFontSizePx to 10...24")
        check(abs(NotesConfig.steppedDetailUIScale(from: 1.0, deltaPercent: 5) - 1.05) < 0.0001 && abs(NotesConfig.steppedDetailUIScale(from: 0.75, deltaPercent: -5) - 0.75) < 0.0001, "NotesConfig steps detailUIScale cleanly in 5% increments within bounds")
        check(abs(NotesConfig.steppedBodyFontSizePx(from: 14.0, deltaPx: 1) - 15.0) < 0.0001 && abs(NotesConfig.steppedBodyFontSizePx(from: 24.0, deltaPx: 1) - 24.0) < 0.0001, "NotesConfig steps bodyFontSizePx cleanly in 1px increments within bounds")
        check(decodedLegacy.notes.quickNotePrefixes == ["k", "n", "m"], "Legacy NotesConfig defaults quickNotePrefixes to [k, n, m]")
        let customPrefixNotes = try JSONDecoder().decode(NotesConfig.self, from: #"{"quickNotePrefixes": ["Q", "memo", "t", "f", "q", "bad space", ""]}"#.data(using: .utf8)!)
        check(customPrefixNotes.quickNotePrefixes == ["q", "memo"], "NotesConfig sanitizes, lowercases, deduplicates, and filters reserved/invalid quickNotePrefixes")
        let emptyPrefixNotes = try JSONDecoder().decode(NotesConfig.self, from: #"{"quickNotePrefixes": []}"#.data(using: .utf8)!)
        check(emptyPrefixNotes.quickNotePrefixes.isEmpty, "NotesConfig preserves explicit empty quickNotePrefixes array")
        if case .failure(.reserved("t")) = NotesConfig.validateQuickNotePrefix("T", existing: ["k"]) {
            check(true, "validateQuickNotePrefix rejects reserved launcher prefix 't'")
        } else {
            check(false, "validateQuickNotePrefix should reject reserved launcher prefix 't'")
        }
        if case .failure(.duplicate("k")) = NotesConfig.validateQuickNotePrefix("K", existing: ["k", "n"]) {
            check(true, "validateQuickNotePrefix rejects case-insensitive duplicate")
        } else {
            check(false, "validateQuickNotePrefix should reject duplicate")
        }
        if case .failure(.containsWhitespace) = NotesConfig.validateQuickNotePrefix("a b", existing: []) {
            check(true, "validateQuickNotePrefix rejects prefixes containing whitespace")
        } else {
            check(false, "validateQuickNotePrefix should reject whitespace")
        }
        check(decodedLegacy.launcher.maxVisibleResults == 5, "Default maxVisibleResults is 5")
        check(abs(decodedLegacy.launcher.uiScale - 1.0) < 0.001, "Default uiScale is 1.0 (100%)")
        check(LauncherConfig.steppedScale(from: 1.0, deltaPercent: 5, in: LauncherConfig.uiScaleRange) == 1.05, "steppedScale moves by 5%")
        check(LauncherConfig.steppedScale(from: 1.4, deltaPercent: 5, in: LauncherConfig.uiScaleRange) == 1.4, "steppedScale stops at the upper bound")
        check(LauncherConfig.steppedScale(from: 0.7, deltaPercent: -5, in: LauncherConfig.widthScaleRange) == 0.7, "steppedScale stops at the lower bound")
        check(decodedLegacy.launcher.forceAsciiInputSource == true, "Default forceAsciiInputSource is true")
        check(decodedLegacy.launcher.autoPasteClipboard == false, "Default autoPasteClipboard is false (copy-only)")
        check(abs(decodedLegacy.launcher.backdropOpacity - 0.45) < 0.001, "Default backdropOpacity is 0.45")

        check(LauncherPathUtilities.abbreviatePath("/Users/alice/Documents", homeDirectory: "/Users/alice") == "~/Documents", "abbreviatePath collapses home directory prefix")
        check(LauncherPathUtilities.abbreviatePath("/Users/alice", homeDirectory: "/Users/alice") == "~", "abbreviatePath collapses exact home directory")
        check(SpotlightQueryHelper.escapeQueryLiteral("foo*bar?baz'qux\"") == #"foo\*bar\?baz\'qux\""#, "escapeQueryLiteral escapes Spotlight wildcards (*, ?) and quotes")
        check(SpotlightQueryHelper.isExcludedSpotlightPath("/Users/alice/repo/dev/arch/dist/Arch.app/Contents/MacOS/Arch"), "isExcludedSpotlightPath skips files inside .app bundles")
        check(SpotlightQueryHelper.isExcludedSpotlightPath("/Users/alice/.Trash/old.txt"), "isExcludedSpotlightPath skips Trash entries")
        check(!SpotlightQueryHelper.isExcludedSpotlightPath("/Users/alice/repo/dev/arch/dist/Arch.app"), "isExcludedSpotlightPath keeps top-level .app bundles")
        check(SpotlightQueryHelper.isNoisyPath("/Users/alice/repo/node_modules/pkg/index.js"), "isNoisyPath filters node_modules")
        check(SpotlightQueryHelper.isNoisyPath("/Users/alice/repo/dev/proj/venv/lib/python3.9/site-packages/pkg/arch"), "isNoisyPath flags venv and site-packages")
        check(SpotlightQueryHelper.isNoisyPath("/Users/alice/repo/dev/arch-android/app/build/intermediates/project_dex_archive/debug/ArchIconsKt.dex"), "isNoisyPath flags Gradle intermediate artifacts")
        check(SpotlightQueryHelper.noisePenalty(forPath: "/Users/alice/repo/dev/arch/dist/Arch.app") == 0, "noisePenalty keeps dist/ bundles unpenalized")
        check(SpotlightQueryHelper.noisePenalty(forPath: "/Users/alice/repo/dev/_archived/old/arch.md") < 0 && SpotlightQueryHelper.noisePenalty(forPath: "/Users/alice/repo/dev/_archived") == 0, "noisePenalty gently demotes items inside _archived/ without penalizing _archived itself")
        check(!SpotlightQueryHelper.isNoisyPath("/Users/alice/Documents/notes.md"), "isNoisyPath keeps normal user paths")
        check(SpotlightQueryHelper.appPathPenalty(forPath: "/Users/alice/repo/dev/arch/dist/Arch.app") == 0, "appPathPenalty keeps dist/*.app unpenalized")
        check(SpotlightQueryHelper.appPathPenalty(forPath: "/Users/alice/repo/dev/foo/.build/debug/Foo.app") < 0, "appPathPenalty demotes intermediate .build/*.app")
        let exactRank = SpotlightQueryHelper.rankFileHit(name: "README.md", path: "/Users/alice/README.md", isDirectory: false, lowerTerm: "readme.md")
        let deepRank = SpotlightQueryHelper.rankFileHit(name: "my_readme.md", path: "/Users/alice/a/b/c/d/my_readme.md", isDirectory: false, lowerTerm: "readme.md")
        check(exactRank > deepRank, "rankFileHit prefers exact & shallow matches")
        let projectFolderRank = SpotlightQueryHelper.rankFileHit(
            name: "arch",
            path: "/Users/alice/repo/dev/arch",
            isDirectory: true,
            lowerTerm: "arch",
            lastUsedDate: t0.addingTimeInterval(-86_400 * 5),
            frecencyBonus: 0,
            now: t0
        )
        let gradleArtifactRank = SpotlightQueryHelper.rankFileHit(
            name: "archproto",
            path: "/Users/alice/repo/dev/arch-android/app/build/tmp/kotlin-classes/debug/ai/muse/archproto",
            isDirectory: true,
            lowerTerm: "arch",
            lastUsedDate: t0,
            frecencyBonus: 0,
            now: t0
        )
        check(projectFolderRank > gradleArtifactRank + 800, "rankFileHit strongly prefers project folder ~/repo/dev/arch over Gradle build artifacts")
        let recentFileRank = SpotlightQueryHelper.rankFileHit(
            name: "arch-notes.md",
            path: "/Users/alice/Documents/arch-notes.md",
            isDirectory: false,
            lowerTerm: "arch",
            lastUsedDate: t0.addingTimeInterval(-300),
            frecencyBonus: 0,
            now: t0
        )
        let staleFileRank = SpotlightQueryHelper.rankFileHit(
            name: "arch-notes.md",
            path: "/Users/alice/Documents/arch-notes.md",
            isDirectory: false,
            lowerTerm: "arch",
            lastUsedDate: nil,
            frecencyBonus: 0,
            now: t0
        )
        check(recentFileRank > staleFileRank, "rankFileHit boosts recently used Spotlight items via lastUsedDate")
        let latchedFileRank = SpotlightQueryHelper.rankFileHit(
            name: "arch-notes.md",
            path: "/Users/alice/Documents/arch-notes.md",
            isDirectory: false,
            lowerTerm: "arch",
            lastUsedDate: nil,
            frecencyBonus: 900,
            now: t0
        )
        check(latchedFileRank > recentFileRank, "rankFileHit incorporates Alfred-style frecency/query-latch bonuses")

        // Multi-token path-hierarchy (`dev arch` -> `**/dev/**/arch`) & multi-word filename (`mac pass`) matching
        let devArchTokens = SpotlightQueryHelper.parseFileSearchTokens("  dev   arch ")
        check(devArchTokens == ["dev", "arch"], "parseFileSearchTokens splits and lowercases whitespace-delimited tokens")
        let directDevArch = SpotlightQueryHelper.rankFileHitIfMatching(
            name: "arch",
            path: "/Users/alice/repo/dev/arch",
            isDirectory: true,
            tokens: devArchTokens,
            now: t0
        )
        let nestedDevArch = SpotlightQueryHelper.rankFileHitIfMatching(
            name: "Arch",
            path: "/Users/alice/repo/dev/arch/Sources/Arch",
            isDirectory: true,
            tokens: devArchTokens,
            now: t0
        )
        let nonDevArch = SpotlightQueryHelper.rankFileHitIfMatching(
            name: "Arch",
            path: "/Users/alice/probe/Sources/Arch",
            isDirectory: true,
            tokens: devArchTokens,
            now: t0
        )
        let reversedOrder = SpotlightQueryHelper.rankFileHitIfMatching(
            name: "arch",
            path: "/Users/alice/dev/repo/arch",
            isDirectory: true,
            tokens: ["repo", "dev", "arch"],
            now: t0
        )
        let forwardOrder = SpotlightQueryHelper.rankFileHitIfMatching(
            name: "arch",
            path: "/Users/alice/repo/dev/arch",
            isDirectory: true,
            tokens: ["repo", "dev", "arch"],
            now: t0
        )
        check(directDevArch != nil && nestedDevArch != nil && directDevArch! > nestedDevArch!, "Multi-token path search prefers direct parent match ~/repo/dev/arch over deeper nested matches")
        check(nonDevArch == nil, "Multi-token path search rejects matches without required parent segment")
        check(forwardOrder != nil && reversedOrder == nil, "Multi-token path search enforces segment order (**/repo/**/dev/**/arch)")
        let multiWordName = SpotlightQueryHelper.rankFileHitIfMatching(
            name: "Mac Passthrough.app",
            path: "/Users/alice/Downloads/Mac Passthrough.app",
            isDirectory: false,
            tokens: ["mac", "pass"],
            now: t0
        )
        check(multiWordName != nil, "Multi-token search still matches multi-word filenames like 'mac pass'")

        let fileFrec = FrecencyStore()
        fileFrec.recordUse(id: "app:/Applications/Safari.app", query: "saf", now: t0)
        fileFrec.recordUse(id: "file:/Users/alice/repo/dev/old", query: "old", now: t0.addingTimeInterval(-60))
        fileFrec.recordUse(id: "file:/Users/alice/repo/dev/arch", query: "dev arch", now: t0.addingTimeInterval(60))
        let knownFiles = fileFrec.knownFilePaths()
        check(knownFiles.map(\.path) == ["/Users/alice/repo/dev/arch", "/Users/alice/repo/dev/old"], "knownFilePaths returns file entries newest-first while excluding apps")
    }

    // 9. NotesCore: hashtag parser, backward-compatible snapshot decoding, archive/trash/label scopes, NotesDocument
    do {
        let mdText = """
        # 前提
        これは C# と https://example.com#top の話。
        #AI と #Prompt、さらに #医療。
        """
        check(NoteTagParser.extractTags(from: mdText) == ["AI", "Prompt", "医療"], "NoteTagParser extracts #tags while ignoring Markdown headings, C#, and URL fragments")

        let quick = NoteTagParser.parseQuickNote("牛乳を買う #買い物 #今日")
        check(quick.body == "牛乳を買う" && quick.tags == ["買い物", "今日"], "parseQuickNote extracts tags and cleans trailing hashtags from body")
        let tagOnly = NoteTagParser.parseQuickNote("#買い物")
        check(tagOnly.body == "#買い物" && tagOnly.tags == ["買い物"], "parseQuickNote preserves body when input is only hashtags")
        check(NoteTagParser.trailingTagPrefix(in: "メモ #Pr") == "Pr", "trailingTagPrefix detects live hashtag prefix")
        check(NoteTagParser.trailingTagPrefix(in: "メモ #") == "", "trailingTagPrefix detects bare '#' trigger")
        check(NoteTagParser.trailingTagPrefix(in: "メモ # ") == nil, "trailingTagPrefix ignores '# ' with space")

        let legacyNoteJSON = #"""
        [
          {
            "id": "11111111-1111-1111-1111-111111111111",
            "title": "買い物",
            "body": "牛乳と卵",
            "color": "yellow",
            "isPinned": true,
            "isFloating": false,
            "updatedAt": "2026-12-22T10:00:00Z"
          },
          {
            "id": "22222222-2222-2222-2222-222222222222",
            "title": "",
            "body": "未知カラーテスト",
            "color": "future_color_v9",
            "isPinned": false,
            "isFloating": true,
            "updatedAt": "2026-12-23T01:00:00Z"
          }
        ]
        """#.data(using: .utf8)!
        let decodedSnapshot = try NotesSnapshot.decodeFlexible(from: legacyNoteJSON)
        check(decodedSnapshot.notes.count == 2, "NotesSnapshot decodes legacy v1 notes.json array")
        check(decodedSnapshot.notes[0].createdAt == decodedSnapshot.notes[0].updatedAt, "Missing createdAt defaults to updatedAt")
        check(decodedSnapshot.notes[1].color == .neutral, "Unknown NoteColor rawValue safely falls back to .neutral")
        let legacyPaletteJSON = #"["coral","teal","pink","red","orange","yellow","green","blue","purple","gray"]"#.data(using: .utf8)!
        let decodedColors = try JSONDecoder().decode([NoteColor].self, from: legacyPaletteJSON)
        check(decodedColors == [.red, .blue, .purple, .red, .orange, .yellow, .green, .blue, .purple, .gray], "NoteColor decodes macOS 7-color palette and migrates legacy coral/teal/pink safely")
        check(decodedSnapshot.notes[0].plainTextForClipboard == "買い物\n\n牛乳と卵", "plainTextForClipboard joins title and body")
        check(decodedSnapshot.notes[1].plainTextForClipboard == "未知カラーテスト", "plainTextForClipboard omits empty title")

        let t1 = Date(timeIntervalSince1970: 1_800_000_000)
        let t2 = t1.addingTimeInterval(600)
        let t3 = t1.addingTimeInterval(1200)
        let notes = [
            NoteItem(title: "Old Pin", body: "alpha", color: .yellow, labels: ["AI"], isPinned: true, isFloating: false, updatedAt: t1),
            NoteItem(title: "New Pin", body: "beta", color: .blue, labels: ["AI", "Prompt"], isPinned: true, isFloating: true, updatedAt: t3),
            NoteItem(title: "Other A", body: "alpha item", color: .neutral, labels: ["Link"], isPinned: false, isFloating: false, updatedAt: t2),
            NoteItem(title: "Archived AI", body: "old research", color: .green, labels: ["AI"], isPinned: false, isFloating: false, isArchived: true, updatedAt: t2),
            NoteItem(title: "Trashed Note", body: "delete me", color: .yellow, labels: ["AI"], isPinned: false, isFloating: false, isArchived: false, trashedAt: t3, updatedAt: t1)
        ]

        let mainScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .notes)
        check(mainScope.pinned.map(\.title) == ["New Pin", "Old Pin"], "Notes scope sorts pinned newest-first and excludes archive/trash")
        check(mainScope.others.map(\.title) == ["Other A"], "Notes scope excludes archived and trashed notes")

        let labelAI = NoteQueryEngine.filterAndPartition(notes: notes, scope: .label("ai"))
        check(labelAI.pinned.count == 2 && labelAI.archived.map(\.title) == ["Archived AI"] && labelAI.totalCount == 3, "Label scope matches case-insensitively, partitions archived separately, and excludes trash")

        let archiveScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .archive)
        check(archiveScope.others.map(\.title) == ["Archived AI"], "Archive scope shows only archived non-trashed notes")

        let trashScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .trash)
        check(trashScope.others.map(\.title) == ["Trashed Note"], "Trash scope shows only trashed notes")

        let tagSearch = NoteQueryEngine.filterAndPartition(notes: notes, scope: .notes, searchText: "#prompt")
        check(tagSearch.pinned.map(\.title) == ["New Pin"] && tagSearch.totalCount == 1, "Search supports '#label' matching")

        let floatingScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .floating)
        check(floatingScope.others.map(\.title) == ["New Pin"], "Floating scope shows active floating notes only")

        let yellowScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .color(.yellow))
        check(yellowScope.pinned.map(\.title) == ["Old Pin"] && yellowScope.totalCount == 1, "Color scope filters non-trashed notes by color")

        let greenScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .color(.green))
        check(greenScope.archived.map(\.title) == ["Archived AI"] && greenScope.totalCount == 1, "Color scope places archived matching notes in archived section")

        check(NoteTagParser.strippingTrailingTagPrefix(from: "メモ #Pr") == "メモ", "strippingTrailingTagPrefix removes trailing hashtag token")
        check(NoteTagParser.strippingTrailingTagPrefix(from: "メモ 通常") == "メモ 通常", "strippingTrailingTagPrefix leaves non-tag text untouched")
        check(NoteTagParser.deduplicatedLabels(["#AI", "ai", "Prompt", " "]) == ["AI", "Prompt"], "deduplicatedLabels normalizes and deduplicates case-insensitively")

        var doc = NotesDocument()
        let created = doc.createNote(title: "議事録", body: "決定事項 #Work", color: .blue, labels: ["work", "Project"], isPinned: true, now: t1)
        check(doc.activeNotesCount == 1 && doc.allLabels == ["Project", "work"], "NotesDocument registers canonical labels on createNote")
        check(doc.syncInlineHashtags(for: created.id) == false, "syncInlineHashtags avoids duplicate case-insensitive label")
        check(doc.renameLabel(from: "work", to: "仕事") && doc.note(id: created.id)?.labels == ["仕事", "Project"], "NotesDocument renames labels across managed list and notes")
        var merging = NotesDocument()
        let old = merging.createNote(labels: ["work"], now: t1)
        merging.createNote(labels: ["Project"], now: t1)
        check(merging.renameLabel(from: "work", to: "project") && merging.allLabels == ["Project"] && merging.note(id: old.id)?.labels == ["Project"],
              "Renaming onto another label adopts its spelling")
        check(merging.renameLabel(from: "Project", to: "project") && merging.allLabels == ["project"], "Renaming can change only the case")
        let archOutcome = doc.toggleArchive(id: created.id)
        check(archOutcome?.archiving == true && doc.archivedCount == 1 && doc.note(id: created.id)?.isPinned == false, "Archiving unpins and updates archivedCount")
        let trashedPrev = doc.moveToTrash(id: created.id, now: t2)
        check(trashedPrev != nil && doc.trashedCount == 1 && doc.restoreFromTrash(id: created.id) && doc.trashedCount == 0, "Trash and restore lifecycle preserves note state")

        let paragraphs = NoteTagParser.parseQuickNote("段落1\n\n  字下げ\n#仕事\n段落2 #tag")
        check(paragraphs.body == "段落1\n\n  字下げ\n段落2" && paragraphs.tags == ["仕事", "tag"], "parseQuickNote keeps blank lines and indentation")

        var undo = NotesDocument()
        let draft = undo.createNote(body: "before", isPinned: true, now: t1)
        let beforeTrash = undo.moveToTrash(id: draft.id, now: t2)
        undo.updateNote(draft.id) { $0.body = "after" }
        undo.addLabel("tag", to: draft.id)
        if let beforeTrash { undo.restoreState(beforeTrash) }
        let undone = undo.note(id: draft.id)
        check(undone?.isTrashed == false && undone?.isPinned == true, "Undo restores the note lifecycle")
        check(undone?.body == "after" && undone?.labels == ["tag"], "Undo keeps edits made after the action")
    }
}
