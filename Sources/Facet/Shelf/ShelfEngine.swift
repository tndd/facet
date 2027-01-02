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
    private static let orderKey = "facet.shelf.order"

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

    private var savedOrder: [String] {
        get { defaults.stringArray(forKey: Self.orderKey) ?? [] }
        set { defaults.set(newValue, forKey: Self.orderKey) }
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

    /// 置き場所と並びをまとめて変える。途中で失敗しても、動かせた分はそのまま隠す。
    /// - Parameter order: 左からの並び。省くと今の並びを保つ。
    func apply(_ plan: [CGWindowID: ShelfTier], order: [CGWindowID]? = nil) async throws {
        try await exclusively { try await rearrange(plan, order: order, remember: true) }
    }

    /// 段ごとの、左からの並び。macOS が移動を禁じる項目は数えない。
    private func layout(_ items: [ShelfItem], order: [CGWindowID], plan: [CGWindowID: ShelfTier]) -> [ShelfTier: [CGWindowID]] {
        let movable = items.filter { $0.icon.protectedReason == nil }
        let tiers = Dictionary(uniqueKeysWithValues: movable.map { ($0.id, plan[$0.id] ?? $0.tier) })
        let listed = order.filter { tiers[$0] != nil }
        let all = listed + movable.map(\.id).filter { !listed.contains($0) }
        return Dictionary(grouping: all) { tiers[$0]! }
    }

    /// `sequence` のうち、並び順が `wanted` と合っていて動かさずに済む最長の組。
    static func settled(_ sequence: [CGWindowID], wanted: [CGWindowID]) -> Set<CGWindowID> {
        let ranked = sequence.compactMap { id in wanted.firstIndex(of: id).map { (id: id, rank: $0) } }
        var runs: [(rank: Int, ids: [CGWindowID])] = []
        for item in ranked {
            let best = runs.filter { $0.rank < item.rank }.max { $0.ids.count < $1.ids.count }
            runs.append((item.rank, (best?.ids ?? []) + [item.id]))
        }
        return Set(runs.max { $0.ids.count < $1.ids.count }?.ids ?? [])
    }

    private func rearrange(_ plan: [CGWindowID: ShelfTier], order: [CGWindowID]?, remember: Bool) async throws {
        let current = await items()
        let changes = current.filter { item in plan[item.id].map { $0 != item.tier } ?? false }
        if let locked = changes.compactMap(\.icon.protectedReason).first { throw ShelfFailure(message: locked) }
        if remember { save(current, plan: plan) }
        let order = order ?? current.map(\.id)
        let wanted = layout(current, order: order, plan: plan)
        guard wanted != layout(current, order: current.map(\.id), plan: [:]) else { return }

        var failure: Error?
        do {
            try await makeSpacers()
            try await setLengths(inner: Self.narrow, outer: Self.narrow)
            onMovingChanged?(true)
            defer { onMovingChanged?(false) }
            guard let innerID = inner?.windowID, let outerID = outer?.windowID else {
                throw ShelfFailure(message: "仕切りを置けませんでした")
            }
            let shown = await items()
            let have = layout(shown, order: shown.map(\.id), plan: [:])
            func move(_ id: CGWindowID, beside neighbor: CGWindowID, left: Bool) async throws {
                try requireVisible([id, neighbor])
                try await system.move(id, neighbor, left)
            }
            // 完全に隠す段は右から、ほかは左から、仕切りを起点に順に並べる。
            let hidden = wanted[.hidden] ?? []
            let staying = Self.settled(have[.hidden] ?? [], wanted: hidden)
            for (index, id) in hidden.enumerated().reversed() where !staying.contains(id) {
                try await move(id, beside: index + 1 < hidden.count ? hidden[index + 1] : outerID, left: true)
            }
            for (tier, boundary) in [(ShelfTier.shelf, outerID), (.bar, innerID)] {
                let row = wanted[tier] ?? []
                let staying = Self.settled(have[tier] ?? [], wanted: row)
                for (index, id) in row.enumerated() where !staying.contains(id) {
                    try await move(id, beside: index > 0 ? row[index - 1] : boundary, left: false)
                }
            }
        } catch { failure = error }

        let now = await items()
        // 実際に動いた結果を正とする。
        if remember { save(now, plan: [:]) }
        if now.contains(where: { $0.tier != .bar }) { try await conceal() } else { removeSpacers() }
        if let failure { throw failure }
    }

    private func save(_ items: [ShelfItem], plan: [CGWindowID: ShelfTier]) {
        var tiers = savedTiers
        for item in items { if let key = item.icon.stableKey { tiers[key] = (plan[item.id] ?? item.tier).rawValue } }
        savedTiers = tiers
        let present = items.compactMap(\.icon.stableKey)
        savedOrder = present + savedOrder.filter { !present.contains($0) }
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
            let found = await items()
            for item in found where item.icon.protectedReason == nil {
                let known = item.icon.stableKey.flatMap { saved[$0] }.flatMap(ShelfTier.init)
                plan[item.id] = known ?? (item.tier == .bar ? .bar : .shelf)
            }
            // 隠す側は覚えた並びに戻す。メニューバーは、手で並べ替えた今の順を保つ。
            let rank = Dictionary(savedOrder.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            let hiddenSide = found.filter { plan[$0.id] != .bar }.enumerated().sorted { a, b in
                let x = a.element.icon.stableKey.flatMap { rank[$0] } ?? Int.max
                let y = b.element.icon.stableKey.flatMap { rank[$0] } ?? Int.max
                return x == y ? a.offset < b.offset : x < y
            }.map(\.element.id)
            let order = hiddenSide + found.filter { plan[$0.id] == .bar }.map(\.id)
            try await rearrange(plan, order: order, remember: false)
            if await items().contains(where: { $0.tier != .bar }) { try await conceal() } else { removeSpacers() }
        }
    }

    /// 終了前に、隠しているアイコンを画面へ戻す。仕切りの位置は次回のために残す。
    func shutdown() async {
        try? await setLengths(inner: Self.narrow, outer: Self.narrow)
    }
}
