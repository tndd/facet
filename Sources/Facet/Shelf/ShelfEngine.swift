import AppKit

struct ShelfItem: Identifiable, Equatable {
    let icon: MenuIcon
    var tier: ShelfTier
    var id: CGWindowID { icon.id }
}

/// 二段構えの収納。並びは左から「完全に隠す｜外の仕切り｜二段目｜内の仕切り｜メニューバー」。
/// 仕切りを広げると、その左側がまとめて画面外へ出る。
@MainActor final class ShelfEngine {
    static let narrow: CGFloat = 1
    private static let tiersKey = "facet.shelf.tiers"

    private let defaults: UserDefaults
    private let system: ShelfSystem
    private var inner: ShelfSpacer?
    private var outer: ShelfSpacer?
    private(set) var isBusy = false
    /// 移動用のドラッグを Facet 自身の入力処理に拾わせないための通知。
    var onMovingChanged: ((Bool) -> Void)?
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard, system: ShelfSystem? = nil) {
        self.defaults = defaults
        self.system = system ?? .live()
    }

    private var savedTiers: [String: String] {
        get { defaults.dictionary(forKey: Self.tiersKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Self.tiersKey) }
    }

    var isActive: Bool { inner != nil }
    var hasSavedItems: Bool { savedTiers.values.contains { $0 != ShelfTier.bar.rawValue } }

    // MARK: - 一覧

    func items() async -> [ShelfItem] {
        let list = system.list
        let icons = await Task.detached(priority: .userInitiated) { list() }.value
        return classify(icons)
    }

    private func classify(_ icons: [MenuIcon]) -> [ShelfItem] {
        let innerX = inner?.windowID.flatMap(system.frame)?.midX
        let outerX = outer?.windowID.flatMap(system.frame)?.midX
        return icons.map { icon in
            guard let innerX, let outerX else { return ShelfItem(icon: icon, tier: .bar) }
            let x = icon.frame.midX
            return ShelfItem(icon: icon, tier: x > innerX ? .bar : (x > outerX ? .shelf : .hidden))
        }
    }

    // MARK: - 隠す・戻す

    private var wide: CGFloat {
        min(5_000, max(1_500, (NSScreen.screens.map(\.frame.width).max() ?? 1_500) * 2))
    }

    private func setLengths(inner innerLength: CGFloat, outer outerLength: CGFloat) async throws {
        guard let inner, let outer else { return }
        outer.length = outerLength
        inner.length = innerLength
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            if let a = inner.windowID.flatMap(system.frame), let b = outer.windowID.flatMap(system.frame),
               (a.width > 500) == (innerLength > 500), (b.width > 500) == (outerLength > 500) { return }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        throw ShelfFailure(message: "仕切りの幅が変わりませんでした")
    }

    private func conceal() async throws { try await setLengths(inner: wide, outer: wide) }

    private func makeSpacers() async throws {
        guard inner == nil else { return }
        // 後から作ったものが左に並ぶ。
        let first = system.makeSpacer("FacetShelfInner")
        inner = first
        try await waitForWindow(first)
        let second = system.makeSpacer("FacetShelfOuter")
        outer = second
        try await waitForWindow(second)
        guard let a = first.windowID.flatMap(system.frame), let b = second.windowID.flatMap(system.frame), b.midX < a.midX else {
            removeSpacers()
            throw ShelfFailure(message: "仕切りを正しい順に置けませんでした")
        }
    }

    private func waitForWindow(_ spacer: ShelfSpacer) async throws {
        var last: CGRect?
        for _ in 0..<80 {
            let now = spacer.windowID.flatMap(system.frame)
            if let now, now == last { return }
            last = now
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw ShelfFailure(message: "仕切りを置けませんでした")
    }

    private func removeSpacers() {
        outer?.remove()
        inner?.remove()
        outer = nil
        inner = nil
    }

    private func exclusively<T>(_ work: () async throws -> T) async throws -> T {
        guard !isBusy else { throw ShelfFailure(message: "アイコンを処理中です") }
        isBusy = true
        defer { isBusy = false; onChange?() }
        return try await work()
    }

    /// 置き場所をまとめて変える。途中で失敗しても、動かせた分はそのまま隠す。
    func apply(_ plan: [CGWindowID: ShelfTier]) async throws {
        try await exclusively { try await rearrange(plan, remember: true) }
    }

    private func rearrange(_ plan: [CGWindowID: ShelfTier], remember: Bool) async throws {
        let current = await items()
        let changes = current.filter { item in plan[item.id].map { $0 != item.tier } ?? false }
        if remember {
            var saved = savedTiers
            for item in current { if let key = item.icon.stableKey { saved[key] = (plan[item.id] ?? item.tier).rawValue } }
            savedTiers = saved
        }
        guard !changes.isEmpty else { return }
        if let locked = changes.compactMap(\.icon.protectedReason).first { throw ShelfFailure(message: locked) }

        var failure: Error?
        do {
            try await makeSpacers()
            try await setLengths(inner: Self.narrow, outer: Self.narrow)
            onMovingChanged?(true)
            defer { onMovingChanged?(false) }
            for item in changes {
                guard let target = plan[item.id], let innerID = inner?.windowID, let outerID = outer?.windowID else { continue }
                try requireVisible([item.id, innerID, outerID])
                switch (item.tier, target) {
                case (_, .bar): try await system.move(item.id, innerID, false)
                case (_, .hidden): try await system.move(item.id, outerID, true)
                case (.hidden, .shelf): try await system.move(item.id, outerID, false)
                case (_, .shelf): try await system.move(item.id, innerID, true)
                }
            }
        } catch { failure = error }

        let now = await items()
        if remember {
            // 実際に動いた結果を正とする。
            var saved = savedTiers
            for item in now { if let key = item.icon.stableKey { saved[key] = item.tier.rawValue } }
            savedTiers = saved
        }
        if now.contains(where: { $0.tier != .bar }) { try await conceal() } else { removeSpacers() }
        if let failure { throw failure }
    }

    private func requireVisible(_ ids: [CGWindowID]) throws {
        let areas = system.usableAreas()
        for id in ids {
            guard let frame = system.frame(id), areas.contains(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }) else {
                throw ShelfFailure(message: "アイコンが多く、メニューバーに並べきれません")
            }
        }
    }

    /// 二段目だけを本来の位置へ戻してから押し、メニューが閉じたら隠し直す。
    /// `onReveal` には、戻ったアイコンの位置を渡す。
    func press(_ item: ShelfItem, onReveal: ([CGWindowID: CGRect]) -> Void) async throws {
        try await exclusively {
            var failure: Error?
            do {
                try await setLengths(inner: Self.narrow, outer: wide)
                try requireVisible([item.id])
                let shown = await items().filter { $0.tier == .shelf }
                onReveal(Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0.icon.frame) }))
                try await system.press(item.icon)
            } catch { failure = error }
            try await conceal()
            if let failure { throw failure }
        }
    }

    /// 覚えている置き場所へ戻す。初めて見るアイコンが隠れる側に出たら、二段目に置く。
    func reconcile() async throws {
        guard !isBusy, isActive || hasSavedItems else { return }
        try await exclusively {
            if !isActive { try await makeSpacers() }
            let saved = savedTiers
            var plan: [CGWindowID: ShelfTier] = [:]
            for item in await items() where item.icon.protectedReason == nil {
                let known = item.icon.stableKey.flatMap { saved[$0] }.flatMap(ShelfTier.init)
                plan[item.id] = known ?? (item.tier == .bar ? .bar : .shelf)
            }
            try await rearrange(plan, remember: false)
            if await items().contains(where: { $0.tier != .bar }) { try await conceal() } else { removeSpacers() }
        }
    }

    /// 終了前に、隠しているアイコンを画面へ戻す。仕切りの位置は次回のために残す。
    func shutdown() async {
        try? await setLengths(inner: Self.narrow, outer: Self.narrow)
    }
}
