import AppKit
import FacetCore

extension LauncherViewModel {
    func recomputeResults() {
        cancelValidation(clearResults: false)
        let parsed = ParsedLauncherQuery.parse(
            query,
            forcedMode: activeTab == .all ? nil : activeTab,
            notePrefixes: quickNotePrefixes
        )

        // When entering a sub-mode via explicit prefix (" ", "'", "f ", "cb", "cb ", "clip ", "k "),
        // promote to that sticky mode and strip the prefix cleanly from the search box.
        if activeTab == .all && parsed.explicitPrefix && parsed.mode != .all {
            isBatchUpdating = true
            activeTab = parsed.mode
            query = parsed.term
            isBatchUpdating = false
        }

        effectiveMode = parsed.mode

        switch parsed.mode {
        case .terminal:
            fileSearch.cancelAll()
            isSearchingFiles = false
            results = []
            selectedIndex = 0
            startTerminalSessionIfNeeded()
            return

        case .note:
            fileSearch.cancelAll()
            isSearchingFiles = false
            results = []
            selectedIndex = 0
            return

        case .clipboard:
            fileSearch.cancelAll()
            isSearchingFiles = false
            let hits = clipboardMonitor.store.search(query: parsed.term)
            results = hits.map { .clipboard($0) }
            clampSelection()

        case .files:
            fileSearch.cancelAppSearch()
            let term = parsed.term
            let tokens = SpotlightQueryHelper.parseFileSearchTokens(term)
            let candidatePoolLimit = max(maxVisibleResults * 4, 40)
            if term.count < 2 || tokens.isEmpty {
                fileSearch.cancel()
                cachedFileHits = []
                lastFileQueryTerm = ""
                isSearchingFiles = false
                results = []
                selectedIndex = 0
            } else {
                if term == lastFileQueryTerm {
                    validate(rankFileHits(mergeWithKnownFiles(cachedFileHits, tokens: tokens), term: term, tokens: tokens))
                } else {
                    // Instant 0ms path: cache hit or Alfred-style known-file hints + local refinement while Spotlight runs
                    if let cached = fileSearch.cachedResults(for: term) {
                        cachedFileHits = cached
                        lastFileQueryTerm = term
                        isSearchingFiles = false
                        validate(rankFileHits(mergeWithKnownFiles(cached, tokens: tokens), term: term, tokens: tokens))
                    } else {
                        var instantPool = matchKnownFiles(tokens: tokens)
                        if !lastFileQueryTerm.isEmpty && term.lowercased().hasPrefix(lastFileQueryTerm.lowercased()) {
                            let narrowed = cachedFileHits.filter {
                                SpotlightQueryHelper.rankFileHitIfMatching(
                                    name: $0.name,
                                    path: $0.path,
                                    isDirectory: $0.isDirectory,
                                    tokens: tokens
                                ) != nil
                            }
                            if !narrowed.isEmpty {
                                var seen = Set(instantPool.map(\.path))
                                for hit in narrowed where seen.insert(hit.path).inserted {
                                    instantPool.append(hit)
                                }
                            }
                        }
                        validate(rankFileHits(instantPool, term: term, tokens: tokens))
                        triggerSpotlightSearch(term: term, tokens: tokens, limit: candidatePoolLimit)
                    }
                }
                clampSelection()
            }

        case .all:
            // Instant 0ms in-memory matching (standard apps, session-cached custom apps, settings, commands),
            // augmented asynchronously by an on-demand Spotlight `.app` lane for custom bundles like `dist/*.app`.
            fileSearch.cancel()
            isSearchingFiles = false
            validate(matchAppsAndCommands(term: parsed.term))
            if parsed.term.count >= 2 {
                triggerSpotlightAppSearch(term: parsed.term)
            } else {
                fileSearch.cancelAppSearch()
            }
            clampSelection()
        }
    }

    private func triggerSpotlightSearch(term: String, tokens: [String], limit: Int) {
        isSearchingFiles = true
        let generation = searchGeneration
        let expectedQuery = query
        let expectedTab = activeTab
        fileSearch.search(term: term, limit: limit, debounceMs: 65) { [weak self] hits in
            Task { @MainActor in
                guard let self else { return }
                guard generation == self.searchGeneration, self.query == expectedQuery, self.activeTab == expectedTab else { return }
                self.cachedFileHits = hits
                self.lastFileQueryTerm = term
                self.isSearchingFiles = false
                let merged = self.mergeWithKnownFiles(hits, tokens: tokens)
                self.validate(self.rankFileHits(merged, term: term, tokens: tokens))
                self.clampSelection()
            }
        }
    }

    /// Instant 0ms Alfred-style Knowledge lookup against previously opened file/folder paths in `FrecencyStore`.
    private func matchKnownFiles(tokens: [String]) -> [SpotlightFileHit] {
        guard !tokens.isEmpty else { return [] }
        var hits: [SpotlightFileHit] = []
        for entry in frecency.knownFilePaths() {
            let path = entry.path
            if SpotlightQueryHelper.isExcludedSpotlightPath(path) { continue }
            let url = URL(fileURLWithPath: path, isDirectory: false)
            let name = url.lastPathComponent
            guard SpotlightQueryHelper.rankFileHitIfMatching(
                name: name,
                path: path,
                isDirectory: false,
                tokens: tokens
            ) != nil else {
                continue
            }
            let isApp = url.pathExtension.lowercased() == "app"
            let parent = LauncherPathUtilities.abbreviatePath(url.deletingLastPathComponent().path)
            hits.append(
                SpotlightFileHit(
                    id: "file:\(path)",
                    name: name,
                    path: path,
                    parentDisplayPath: parent,
                    isDirectory: false,
                    isApplication: isApp,
                    lastUsedDate: entry.lastUsed, origin: "起動履歴"
                )
            )
        }
        return hits
    }

    private func mergeWithKnownFiles(_ hits: [SpotlightFileHit], tokens: [String]) -> [SpotlightFileHit] {
        let known = matchKnownFiles(tokens: tokens)
        guard !known.isEmpty else { return hits }
        var seen = Set(hits.map(\.path))
        var merged = hits
        for item in known where seen.insert(item.path).inserted {
            merged.append(item)
        }
        return merged
    }

    private func triggerSpotlightAppSearch(term: String) {
        let generation = searchGeneration
        let expectedQuery = query
        let expectedTab = activeTab
        fileSearch.searchApplications(term: term, debounceMs: 80) { [weak self] didDiscoverNew in
            guard didDiscoverNew else { return }
            Task { @MainActor in
                guard let self else { return }
                guard generation == self.searchGeneration, self.query == expectedQuery, self.activeTab == expectedTab, self.effectiveMode == .all else { return }
                self.validate(self.matchAppsAndCommands(term: term))
                self.clampSelection()
            }
        }
    }

    private func rankFileHits(_ hits: [SpotlightFileHit], term: String, tokens: [String]) -> [LauncherResultKind] {
        let now = Date()
        var scored: [(hit: SpotlightFileHit, score: Int)] = []
        scored.reserveCapacity(hits.count)

        for hit in hits {
            let frecBonus = frecency.bonus(for: hit.id, query: term, now: now)
            guard let score = SpotlightQueryHelper.rankFileHitIfMatching(
                name: hit.name,
                path: hit.path,
                isDirectory: hit.isDirectory,
                tokens: tokens,
                lastUsedDate: hit.lastUsedDate,
                frecencyBonus: frecBonus,
                now: now
            ) else {
                continue
            }
            scored.append((hit, score))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.hit.name.localizedCaseInsensitiveCompare(rhs.hit.name) == .orderedAscending
        }

        return scored.map { .file($0.hit) }
    }

    private func matchAppsAndCommands(term: String) -> [LauncherResultKind] {
        let now = Date()
        let standardApps = appIndex.snapshot()
        let discoveredApps = fileSearch.cachedDiscoveredApps()

        if term.isEmpty {
            // Keep launcher minimal until the user actually types a query
            return []
        }

        var scored: [(item: LauncherResultKind, score: Int)] = []
        scored.reserveCapacity(16)
        var seenAppPaths = Set<String>()

        func scoreApp(_ app: IndexedApp) {
            if case .application = app.kind {
                guard seenAppPaths.insert(app.path).inserted else { return }
            }
            if let s = FuzzyMatcher.bestScore(query: term, candidates: app.searchCandidates) {
                let kindBonus: Int
                let pathPenalty: Int
                switch app.kind {
                case .application:
                    kindBonus = 120
                    pathPenalty = SpotlightQueryHelper.appPathPenalty(forPath: app.path)
                case .systemSetting:
                    kindBonus = 0
                    pathPenalty = 0
                }
                let total = s + kindBonus + pathPenalty + frecency.bonus(for: app.id, query: term, now: now)
                scored.append((.app(app), total))
            }
        }

        for app in standardApps {
            scoreApp(app)
        }
        for app in discoveredApps {
            scoreApp(app)
        }

        for cmd in Self.builtInCommands {
            let candidates = [cmd.title] + cmd.keywords
            if let s = FuzzyMatcher.bestScore(query: term, candidates: candidates) {
                let total = s + 60 + frecency.bonus(for: cmd.id, query: term, now: now)
                scored.append((.command(cmd), total))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.title.localizedCaseInsensitiveCompare(rhs.item.title) == .orderedAscending
        }

        return scored.map(\.item)
    }
}
