import AppKit
import SwiftUI

/// 二段目の表示状態と、状態ごとの配置。座標はすべてパネル左上が原点。
@MainActor final class ShelfModel: ObservableObject {
    enum Stage: Equatable {
        /// Facet のアイコンに重なった、消えている形。
        case origin(CGRect)
        /// アイコンのクリックで開く、いつもの画面。
        case dashboard
        case shelf
        case edit
        /// 二段目のアイコンが本来の位置へ飛んでいく形。
        case flight([CGWindowID: CGRect])
    }

    @Published var stage: Stage = .origin(.zero)
    @Published var visible = false
    @Published private(set) var items: [ShelfItem] = []
    @Published private(set) var plan: [CGWindowID: ShelfTier] = [:]
    @Published private(set) var order: [CGWindowID] = []
    @Published var isBusy = false
    @Published var message: String?
    /// いつもの画面の大きさ。
    @Published var dashboardSize = CGSize.zero
    /// いつもの画面を出し入れする間の、アイコンに重なった小さい形。`nil` なら開ききった形。
    @Published var folded: CGRect?
    @Published var dragging: (id: CGWindowID, offset: CGSize)?

    /// 離したときに入る段と、左から何番目か。
    enum Landing: Equatable { case shelf(Int), bar(Int) }

    /// メニューバーと二段目の間で運んでいる途中のアイコン。
    struct Incoming {
        let id: CGWindowID
        var point: CGPoint
        fileprivate(set) var landing: Landing?
        fileprivate let plan: [CGWindowID: ShelfTier]
        fileprivate let order: [CGWindowID]
    }
    @Published private(set) var incoming: Incoming?
    /// macOS が移動を禁じているもの。
    private(set) var locked: [MenuIcon] = []

    private var history: [(plan: [CGWindowID: ShelfTier], order: [CGWindowID])] = []
    var canUndo: Bool { !history.isEmpty }

    /// 右端をそろえる位置、使える幅、メニューバーの下端。
    var anchorX: CGFloat = 0
    var panelWidth: CGFloat = 0
    var barBottom: CGFloat = 0
    /// Facet のアイコンの中央。
    var iconX: CGFloat = 0
    /// メニューバーの差し込む位置。
    @Published var barMark: CGFloat?

    static let chip = CGSize(width: 66, height: 54)
    private static let slot: CGFloat = 38
    private static let laneHeader: CGFloat = 24
    private static let margin: CGFloat = 10

    func load(_ items: [ShelfItem]) {
        self.items = items.filter { $0.icon.protectedReason == nil }
        locked = items.map(\.icon).filter { $0.protectedReason != nil }
        plan = Dictionary(uniqueKeysWithValues: self.items.map { ($0.id, $0.tier) })
        order = self.items.map(\.id)
        history = []
        dragging = nil
        incoming = nil
        barMark = nil
    }

    func ids(in tier: ShelfTier) -> [CGWindowID] { order.filter { plan[$0] == tier } }

    /// - Parameter index: 移す先の段で何番目に置くか（左から）。省くと右端。
    func move(_ id: CGWindowID, to tier: ShelfTier, at index: Int? = nil) {
        let arranged = arranged(id, to: tier, at: index)
        var next = plan
        next[id] = tier
        guard next != plan || arranged.filter({ next[$0] == tier }) != ids(in: tier) else { return }
        history.append((plan, order))
        plan = next
        order = arranged
    }

    private func arranged(_ id: CGWindowID, to tier: ShelfTier, at index: Int?) -> [CGWindowID] {
        let others = ids(in: tier).filter { $0 != id }
        let slot = min(max(index ?? others.count, 0), others.count)
        var arranged = order.filter { $0 != id }
        if slot < others.count {
            arranged.insert(id, at: arranged.firstIndex(of: others[slot])!)
        } else if let last = others.last {
            arranged.insert(id, at: arranged.firstIndex(of: last)! + 1)
        } else {
            arranged.append(id)
        }
        return arranged
    }

    // MARK: - メニューバーと二段目の間のドラッグ

    func beginIncoming(_ id: CGWindowID, at point: CGPoint) {
        incoming = Incoming(id: id, point: point, plan: plan, order: order)
    }

    /// 二段目の上にいれば入る位置。入れた後の幅で数えるので、面が広がっても行き来しない。
    func incomingSlot(at point: CGPoint) -> Int? {
        guard let incoming else { return nil }
        let count = others(in: .shelf).count
        let tray = shelfRect(count: count + 1)
        guard tray.union(shelfRect(count: max(count, ids(in: .shelf).count))).insetBy(dx: -12, dy: -12).contains(point) else { return nil }
        return min(max(Int((point.x - tray.minX - 6) / Self.slot), 0), count)
    }

    /// 運んでいるものを除いた、掴む前の並び。
    func others(in tier: ShelfTier) -> [CGWindowID] {
        guard let incoming else { return [] }
        return incoming.order.filter { $0 != incoming.id && incoming.plan[$0] == tier }
    }

    /// 掴む前と置き場所か並びが変わるか。
    var incomingChanges: Bool {
        guard let incoming else { return false }
        return ShelfTier.allCases.contains { tier in incoming.order.filter { incoming.plan[$0] == tier } != ids(in: tier) }
    }

    func moveIncoming(to point: CGPoint) { incoming?.point = point }

    /// 入る位置を空けて見せる。`nil` なら元の並びに戻す。
    func previewIncoming(at landing: Landing?) {
        guard let incoming else { return }
        plan = incoming.plan
        order = incoming.order
        self.incoming?.landing = landing
        let tier: ShelfTier, index: Int
        switch landing {
        case .shelf(let slot): (tier, index) = (.shelf, slot)
        case .bar(let slot): (tier, index) = (.bar, slot)
        case nil: return
        }
        order = arranged(incoming.id, to: tier, at: index)
        plan[incoming.id] = tier
    }

    func endIncoming(keep: Bool) {
        if !keep { previewIncoming(at: nil) }
        incoming = nil
        barMark = nil
    }

    func undo() {
        guard let last = history.popLast() else { return }
        plan = last.plan
        order = last.order
    }

    // MARK: - 配置

    private func rightAligned(width: CGFloat, height: CGFloat) -> CGRect {
        let width = min(width, panelWidth - 16)
        let x = min(max(8, anchorX - width), panelWidth - 8 - width)
        return CGRect(x: x, y: barBottom + 6, width: width, height: height)
    }

    private func shelfRect(count: Int) -> CGRect {
        let icons = count == 0 ? 168 : CGFloat(count) * Self.slot
        return rightAligned(width: max(icons + 76, message == nil ? 0 : 330), height: message == nil ? 46 : 72)
    }

    var surface: CGRect {
        switch stage {
        case .origin(let rect): return rect
        case .dashboard:
            if let folded { return folded }
            let x = min(max(8, iconX - dashboardSize.width / 2), panelWidth - 8 - dashboardSize.width)
            return CGRect(origin: CGPoint(x: x, y: barBottom + 6), size: dashboardSize)
        case .shelf:
            return shelfRect(count: ids(in: .shelf).count)
        case .edit:
            return rightAligned(width: 520, height: lanes.last!.rect.maxY + 50)
        case .flight(let frames):
            return frames.values.reduce(CGRect.null) { $0.union($1) }
        }
    }

    private var columns: Int { max(1, Int((min(520, panelWidth - 16) - Self.margin * 2 - 12) / Self.chip.width)) }

    /// 整理画面の3つの段。座標は面の左上が原点。
    var lanes: [(tier: ShelfTier, rect: CGRect)] {
        var y = Self.margin
        let width = min(520, panelWidth - 16) - Self.margin * 2
        return ShelfTier.allCases.map { tier in
            let rows = max(1, (ids(in: tier).count + columns - 1) / columns)
            let rect = CGRect(x: Self.margin, y: y, width: width, height: Self.laneHeader + CGFloat(rows) * Self.chip.height + 6)
            y = rect.maxY + 8
            return (tier, rect)
        }
    }

    /// 面の左上を原点とした、アイコンの中心。
    func center(of id: CGWindowID) -> CGPoint {
        let tier = plan[id] ?? .bar
        switch stage {
        case .origin(let rect):
            return CGPoint(x: rect.width / 2, y: rect.height / 2)
        case .dashboard:
            // 「収納」ボタンのあたりから出てくる。
            return CGPoint(x: dashboardSize.width - 62, y: 49)
        case .shelf:
            guard tier == .shelf, let index = ids(in: .shelf).firstIndex(of: id) else {
                return CGPoint(x: surface.width - 36, y: 23)
            }
            return CGPoint(x: 6 + Self.slot * (CGFloat(index) + 0.5), y: 23)
        case .edit:
            let lane = lanes.first { $0.tier == tier }!.rect
            let index = ids(in: tier).firstIndex(of: id) ?? 0
            return CGPoint(
                x: lane.minX + 6 + Self.chip.width * (CGFloat(index % columns) + 0.5),
                y: lane.minY + Self.laneHeader + Self.chip.height * (CGFloat(index / columns) + 0.5)
            )
        case .flight(let frames):
            let area = surface
            guard let frame = frames[id] else { return CGPoint(x: area.width / 2, y: area.height / 2) }
            return CGPoint(x: frame.midX - area.minX, y: frame.midY - area.minY)
        }
    }

    func isShown(_ id: CGWindowID) -> Bool {
        switch stage {
        case .origin, .dashboard: return false
        case .shelf: return plan[id] == .shelf
        case .edit: return true
        case .flight(let frames): return frames[id] != nil
        }
    }

    func lane(at point: CGPoint) -> ShelfTier? {
        lanes.first { $0.rect.insetBy(dx: -8, dy: -4).contains(point) }?.tier
    }

    /// `id` を `point` で離したときに入る段と、その中の順番。
    func drop(_ id: CGWindowID, at point: CGPoint) -> (tier: ShelfTier, index: Int)? {
        guard let tier = lane(at: point), let rect = lanes.first(where: { $0.tier == tier })?.rect else { return nil }
        let column = min(max(Int((point.x - rect.minX - 6) / Self.chip.width), 0), columns - 1)
        let row = max(Int((point.y - rect.minY - Self.laneHeader) / Self.chip.height), 0)
        return (tier, min(row * columns + column, ids(in: tier).filter { $0 != id }.count))
    }

    /// 段の中で `index` 番目の左端。差し込む位置の目印に使う。
    func insertionMark(in tier: ShelfTier, at index: Int) -> CGPoint {
        let rect = lanes.first { $0.tier == tier }!.rect
        let row = index > 0 && index % columns == 0 ? index / columns - 1 : index / columns
        let column = index - row * columns
        return CGPoint(x: rect.minX + 6 + Self.chip.width * CGFloat(column),
                       y: rect.minY + Self.laneHeader + Self.chip.height * (CGFloat(row) + 0.5))
    }
}
