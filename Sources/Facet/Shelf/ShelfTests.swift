#if DEBUG
import AppKit

/// 左から並べた項目の幅だけで位置を決める、模擬のメニューバー。右端は 1470。
@MainActor private final class FakeBar {
    final class Spacer: ShelfSpacer {
        let id: CGWindowID
        weak var bar: FakeBar?
        var length: CGFloat = 1
        init(id: CGWindowID, bar: FakeBar) { self.id = id; self.bar = bar }
        var windowID: CGWindowID? { id }
        func remove() { bar?.order.removeAll { $0 == id }; bar?.spacers[id] = nil }
    }

    nonisolated(unsafe) var order: [CGWindowID] = [1, 2, 3, 4]
    nonisolated(unsafe) var spacers: [CGWindowID: Spacer] = [:]
    var moves = 0
    var made = 0
    /// 覚えている仕切りの位置（左から何番目か）。
    var rememberedIndex = 0
    /// 名前を問い合わせても答えない項目。
    nonisolated(unsafe) var nameless: Set<CGWindowID> = []
    /// Facet 自身のアイコン。一覧には出ない。
    nonisolated(unsafe) var own: CGWindowID?
    var onMove: (() async -> Void)?
    var failMoves = false
    var onPress: (() -> Void)?
    private var nextID: CGWindowID = 100

    func frame(_ id: CGWindowID) -> CGRect? {
        var x: CGFloat = 1_470
        for other in order.reversed() {
            let width = spacers[other].map { $0.length + 16 } ?? 30
            x -= width
            if other == id { return CGRect(x: x, y: 0, width: width, height: 37) }
        }
        return nil
    }

    private func icons() -> [MenuIcon] {
        order.filter { spacers[$0] == nil && $0 != own }.map {
            MenuIcon(id: $0, pid: 1, bundleID: "test.\($0)", name: "\($0)", detail: "", frame: frame($0)!, stableKey: nameless.contains($0) ? nil : "test.\($0)")
        }
    }

    func system() -> ShelfSystem {
        ShelfSystem(
            makeSpacer: { name, fresh in
                self.made += 1
                let spacer = Spacer(id: self.nextID, bar: self)
                self.nextID += 1
                self.spacers[spacer.id] = spacer
                self.order.insert(spacer.id, at: fresh ? 0 : min(self.rememberedIndex, self.order.count))
                return spacer
            },
            list: { DispatchQueue.main.sync { MainActor.assumeIsolated { self.icons() } } },
            frame: { self.frame($0) },
            move: { icon, spacer, left in
                if self.failMoves { throw ShelfFailure(message: "失敗") }
                self.moves += 1
                await self.onMove?()
                self.order.removeAll { $0 == icon.id }
                let index = self.order.firstIndex(of: spacer)!
                self.order.insert(icon.id, at: left ? index : index + 1)
            },
            press: { _ in self.onPress?() },
            usableAreas: { [CGRect(x: 825, y: 0, width: 645, height: 60)] }
        )
    }

    func isOnScreen(_ id: CGWindowID) -> Bool { frame(id).map { $0.maxX > 0 } ?? false }
}

@MainActor func testShelf() {
    var finished = false
    Task { @MainActor in
        await checkShelf()
        finished = true
    }
    let deadline = Date().addingTimeInterval(20)
    while !finished, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    precondition(finished, "二段収納の検証が終わらない")
}

@MainActor private func checkShelf() async {
    let suite = "dev.tndd.Facet.regression.shelf"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }

    let bar = FakeBar()
    let engine = ShelfEngine(defaults: defaults, system: bar.system())
    await checkDashboardWarmup(engine)
    func tiers(_ engine: ShelfEngine) async -> [CGWindowID: ShelfTier] {
        Dictionary(uniqueKeysWithValues: await engine.items().map { ($0.id, $0.tier) })
    }

    // 置き場所どおりに分かれ、バーに残すものだけが画面内にある。
    try! await engine.apply([1: .bar, 2: .shelf, 3: .hidden, 4: .bar])
    var now = await tiers(engine)
    precondition(now == [1: .bar, 2: .shelf, 3: .hidden, 4: .bar])
    precondition(bar.isOnScreen(1) && bar.isOnScreen(4) && !bar.isOnScreen(2) && !bar.isOnScreen(3))

    // 押している間は二段目だけが戻り、完全に隠したものは出ない。終われば元どおり隠れる。
    var shown: [Bool] = []
    bar.onPress = { shown = [bar.isOnScreen(2), bar.isOnScreen(3)] }
    let item = await engine.items().first { $0.id == 2 }!
    var revealed: [CGWindowID] = []
    try! await engine.press(item) { revealed = Array($0.keys) }
    precondition(shown == [true, false] && revealed == [2] && !bar.isOnScreen(2))

    // 新しく増えたアイコンは左端（隠れる側）に出るので、二段目へ置き直す。
    bar.order.insert(5, at: 0)
    try! await engine.reconcile()
    now = await tiers(engine)
    precondition(now[5] == .shelf && now[3] == .hidden)

    // 指定した並びが、そのまま実際の左右の順になる。動かすのは順が合わないものだけ。
    func sequence() async -> [CGWindowID] { await engine.items().map(\.id) }
    var tiersNow = await tiers(engine)
    try! await engine.apply(tiersNow, order: [3, 5, 2, 4, 1])
    var arranged = await sequence()
    precondition(arranged == [3, 5, 2, 4, 1], "\(arranged)")
    var before = bar.moves
    try! await engine.apply(tiersNow, order: [3, 5, 2, 4, 1])
    precondition(bar.moves == before)
    try! await engine.apply(tiersNow, order: [3, 2, 5, 4, 1])
    precondition(bar.moves == before + 1)
    // バーへ戻すときも、指定した位置に入る。
    try! await engine.apply([1: .bar, 2: .bar, 3: .hidden, 4: .bar, 5: .shelf], order: [3, 5, 4, 2, 1])
    arranged = await sequence()
    precondition(arranged == [3, 5, 4, 2, 1], "\(arranged)")
    before = bar.moves
    try! await engine.apply([1: .bar, 2: .shelf, 3: .hidden, 4: .bar, 5: .shelf], order: [3, 5, 2, 4, 1])
    precondition(bar.moves == before + 1)
    tiersNow = await tiers(engine)
    precondition(tiersNow[2] == .shelf)
    precondition(ShelfEngine.settled([1, 2, 3, 4], wanted: [4, 1, 2, 3]) == [1, 2, 3])

    // 移動に失敗しても、すでに隠しているものは隠れたままで、記録は実際の並びに合う。
    bar.failMoves = true
    do { try await engine.apply([1: .shelf, 2: .shelf, 3: .hidden, 4: .bar, 5: .shelf]); preconditionFailure("失敗が伝わらない") } catch {}
    bar.failMoves = false
    now = await tiers(engine)
    precondition(now[1] == .bar && !bar.isOnScreen(2) && !bar.isOnScreen(3) && !engine.isBusy)

    // 再起動後は、覚えている置き場所へ戻す。並びが残っていれば動かさない。
    let next = FakeBar()
    let restarted = ShelfEngine(defaults: defaults, system: next.system())
    try! await restarted.reconcile()
    now = await tiers(restarted)
    precondition(now == [1: .bar, 2: .shelf, 3: .hidden, 4: .bar])
    let moves = next.moves
    try! await restarted.reconcile()
    precondition(next.moves == moves)

    // すべてバーへ戻せば仕切りも消える。起動していないアプリ（5）の置き場所は覚えておく。
    try! await restarted.apply([1: .bar, 2: .bar, 3: .bar, 4: .bar])
    precondition(next.spacers.isEmpty && !restarted.isActive && restarted.hasSavedItems)

    await checkShelfSafety()
    checkShelfLayout()
}

/// 利用者の邪魔をしない、取り残さないための決まり。
@MainActor private func checkShelfSafety() async {
    let suite = "dev.tndd.Facet.regression.shelf-safety"
    let defaults = UserDefaults(suiteName: suite)!
    func clear() { defaults.removePersistentDomain(forName: suite) }
    clear()
    defer { clear() }
    func tiers(_ engine: ShelfEngine) async -> [CGWindowID: ShelfTier] {
        Dictionary(uniqueKeysWithValues: await engine.items().map { ($0.id, $0.tier) })
    }

    // 名前の取れない項目や、途中で名前が取れなくなった項目も、並べ直しで別の段へ移らない。
    var bar = FakeBar()
    bar.nameless = [2]
    var engine = ShelfEngine(defaults: defaults, system: bar.system())
    try! await engine.apply([1: .hidden, 2: .hidden, 3: .shelf, 4: .bar])
    bar.nameless = [1, 2]
    var moves = bar.moves
    try! await engine.reconcile()
    var now = await tiers(engine)
    precondition(now == [1: .hidden, 2: .hidden, 3: .shelf, 4: .bar] && bar.moves == moves)
    precondition((defaults.dictionary(forKey: "facet.shelf.tiers") ?? [:]).keys.allSatisfy { !$0.hasPrefix("#") })

    // 隠すものが起動していなければ、仕切りも出さない。
    clear()
    defaults.set(["test.9": "hidden"], forKey: "facet.shelf.tiers")
    bar = FakeBar()
    engine = ShelfEngine(defaults: defaults, system: bar.system())
    try! await engine.reconcile()
    precondition(bar.made == 0 && !engine.isActive)

    // 失敗した並べ直しは、同じ状態では繰り返さない。アイコンが増えれば試し直す。
    clear()
    defaults.set(["test.1": "hidden"], forKey: "facet.shelf.tiers")
    bar = FakeBar()
    bar.failMoves = true
    engine = ShelfEngine(defaults: defaults, system: bar.system())
    do { try await engine.reconcile(); preconditionFailure("失敗が伝わらない") } catch {}
    let made = bar.made
    try! await engine.reconcile()
    precondition(bar.made == made)
    bar.failMoves = false
    bar.order.append(5)
    try! await engine.reconcile()
    now = await tiers(engine)
    precondition(now[1] == .hidden)

    // 仕切りが Facet のアイコンより右に戻ってきたら、左端から置き直す。Facet は隠れない。
    clear()
    bar = FakeBar()
    bar.order = [1, 50, 2, 3]
    bar.own = 50
    bar.rememberedIndex = 2
    engine = ShelfEngine(defaults: defaults, system: bar.system())
    engine.ownIcon = { 50 }
    try! await engine.apply([1: .bar, 2: .shelf, 3: .hidden])
    now = await tiers(engine)
    precondition(now == [1: .bar, 2: .shelf, 3: .hidden] && bar.isOnScreen(50))

    // 終了するときは、進行中の移動が済むのを待ち、次の移動は始めない。
    clear()
    bar = FakeBar()
    engine = ShelfEngine(defaults: defaults, system: bar.system())
    var moving = false
    bar.onMove = {
        moving = true
        try? await Task.sleep(nanoseconds: 100_000_000)
        moving = false
    }
    let work = Task { @MainActor in try await engine.apply([1: .hidden, 2: .hidden, 3: .hidden, 4: .hidden]) }
    while !moving { await Task.yield() }
    await engine.shutdown()
    moves = bar.moves
    precondition(!moving && !engine.isBusy && moves == 1)
    _ = await work.result
    precondition(bar.moves == moves)
}

/// 準備中に開き、そのまま閉じて開き直しても、古い後始末が表示を取り消さない。
@MainActor private func checkDashboardWarmup(_ engine: ShelfEngine) async {
    _ = NSApplication.shared
    guard let screen = NSScreen.main else { return }
    let shelf = ShelfCoordinator(engine: engine)
    shelf.takesInput = false
    shelf.resizeDashboard(CGSize(width: 282, height: 372))
    let icon = CGRect(x: screen.frame.midX, y: screen.frame.maxY - 24, width: 24, height: 24)
    var changes: [Bool] = []
    shelf.onDashboardVisible = { changes.append($0) }
    precondition(shelf.canPrewarmDashboard)
    // ステータス項目が画面外の仮座標を返す起動直後も、実寸で準備する。
    let before = Set(NSApp.windows.map(ObjectIdentifier.init))
    shelf.prewarm(under: icon.offsetBy(dx: 0, dy: -screen.frame.height), on: screen)
    let panel = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0 is NSPanel && $0.isVisible }!
    precondition(panel.level.rawValue < NSWindow.Level.statusBar.rawValue && panel.alphaValue == 0)
    precondition(shelf.model.surface.minY == icon.height + 6)
    precondition(!shelf.isOpen && !shelf.canPrewarmDashboard && changes.isEmpty)
    shelf.openDashboard(under: icon, on: screen, preparesShelf: false)
    precondition(panel.level == .popUpMenu && panel.alphaValue == 1)
    precondition(shelf.model.visible && shelf.model.folded == nil)
    let layer = panel.contentView?.subviews.first?.layer
    precondition(layer?.animation(forKey: "dashboardFade") != nil)
    let expands = layer?.animation(forKey: "dashboardEntrance") != nil
    precondition(expands != NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    shelf.close()
    precondition(!shelf.canPrewarmDashboard)
    shelf.openDashboard(under: icon, on: screen, preparesShelf: false)
    try? await Task.sleep(for: .milliseconds(400))
    precondition(shelf.isOpen && shelf.model.visible && shelf.model.folded == nil)
    shelf.close()
    precondition(changes == [true, false, true, false])
}

@MainActor private func checkShelfLayout() {
    let model = ShelfModel()
    model.panelWidth = 1_470
    model.anchorX = 1_200
    model.barBottom = 37
    let tiers: [ShelfTier] = [.bar, .shelf, .shelf, .hidden] + Array(repeating: .bar, count: 8)
    model.load(tiers.enumerated().map { index, tier in
        ShelfItem(icon: MenuIcon(id: CGWindowID(index + 1), pid: 1, bundleID: "b\(index)", name: "", detail: "", frame: .zero, stableKey: nil), tier: tier)
    })
    // 二段目も整理画面も、見えるアイコンはすべて面の中に収まり、重ならない。
    for stage in [ShelfModel.Stage.shelf, .edit] {
        model.stage = stage
        let size = model.surface.size
        let centers = model.items.filter { model.isShown($0.id) }.map { model.center(of: $0.id) }
        precondition(centers.allSatisfy { CGRect(origin: .zero, size: size).insetBy(dx: 10, dy: 10).contains($0) })
        precondition(Set(centers.map { "\($0)" }).count == centers.count)
        precondition(model.surface.maxX <= 1_200)
    }
    for item in model.items { precondition(model.lane(at: model.center(of: item.id)) == model.plan[item.id]) }
    model.move(1, to: .hidden)
    precondition(model.ids(in: .hidden) == [4, 1] && model.canUndo)
    model.undo()
    precondition(model.plan[1] == .bar && !model.canUndo)
    // 段の中の並び替えと、落とした位置への差し込み。
    let row = model.ids(in: .bar)
    model.move(row[0], to: .bar, at: 2)
    precondition(model.ids(in: .bar)[2] == row[0] && model.ids(in: .bar)[0] == row[1])
    model.undo()
    model.move(row[0], to: .bar, at: 0)
    precondition(!model.canUndo, "同じ場所へ落としても履歴は増えない")
    model.stage = .edit
    for (index, id) in model.ids(in: .bar).enumerated() {
        let drop = model.drop(id, at: model.center(of: id))
        precondition(drop?.tier == .bar && drop?.index == index)
    }
    let shelfDrop = model.drop(1, at: model.center(of: 2))
    precondition(shelfDrop?.tier == .shelf && shelfDrop?.index == 0)

    // メニューバーから運ぶ：二段目の上では入る位置が空き、外れれば元へ戻る。同じ場所にいる間は位置が変わらない。
    model.stage = .shelf
    let plan = model.plan, order = model.order
    let tray = model.surface
    model.beginIncoming(1, at: .zero)
    precondition(model.incomingSlot(at: CGPoint(x: tray.midX, y: 10)) == nil)
    for x in stride(from: tray.minX - 40, through: tray.maxX, by: 3) {
        let point = CGPoint(x: x, y: tray.midY)
        let slot = model.incomingSlot(at: point)
        model.previewIncoming(at: slot.map { .shelf($0) })
        precondition(model.incomingSlot(at: point) == slot)
        precondition(model.ids(in: .shelf).firstIndex(of: 1) == slot)
    }
    model.previewIncoming(at: .shelf(0))
    precondition(model.ids(in: .shelf) == [1, 2, 3])
    model.endIncoming(keep: false)
    precondition(model.plan == plan && model.order == order && model.incoming == nil)
    model.beginIncoming(1, at: .zero)
    model.previewIncoming(at: .shelf(2))
    model.endIncoming(keep: true)
    precondition(model.ids(in: .shelf) == [2, 3, 1] && model.incoming == nil)

    // 二段目から運ぶ：バーの指した位置へ入り、掴んだ場所へ戻せば何も変わらない。
    model.beginIncoming(3, at: .zero)
    precondition(model.others(in: .shelf) == [2, 1])
    model.previewIncoming(at: .shelf(1))
    precondition(!model.incomingChanges)
    let bars = model.ids(in: .bar)
    model.previewIncoming(at: .bar(1))
    precondition(model.incomingChanges && model.ids(in: .shelf) == [2, 1])
    precondition(model.ids(in: .bar) == [bars[0], 3] + bars.dropFirst())
    model.previewIncoming(at: .bar(bars.count))
    precondition(model.ids(in: .bar) == bars + [3])
    model.endIncoming(keep: false)
    precondition(model.ids(in: .shelf) == [2, 3, 1] && model.ids(in: .bar) == bars)

    // いつもの画面は、大きさどおりにアイコンの真下へ出て、画面からはみ出さない。
    model.dashboardSize = CGSize(width: 300, height: 400)
    model.iconX = 1_000
    model.stage = .dashboard
    precondition(model.surface == CGRect(x: 850, y: 43, width: 300, height: 400))
    model.iconX = 1_460
    precondition(model.surface.maxX == 1_462)
}
#endif
