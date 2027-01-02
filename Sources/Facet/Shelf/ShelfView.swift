import AppKit
import SwiftUI

/// 1枚の面が、二段目・整理画面・メニューバーの並びへ形を変える。
struct ShelfView: View {
    @ObservedObject var model: ShelfModel
    /// いつもの画面。同じ面に載せておくので、二段目へ変わるときに何も入れ替わらない。
    let dashboard: NSView?
    let onPress: (ShelfItem) -> Void
    let onEdit: () -> Void
    let onDone: () -> Void
    /// 面の外がクリックされた。
    let onDismiss: () -> Void
    /// メニューバーからの⌘ドラッグ。`onPick` はアイコンを掴めたら `true` を返す。
    let onPick: (CGPoint) -> Bool
    /// 二段目のアイコンを掴んだ。
    let onLift: (ShelfItem, CGPoint) -> Void
    let onCarry: (CGPoint) -> Void
    let onDrop: (CGPoint) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lifting = false

    private var inDashboard: Bool { model.stage == .dashboard }
    private var inEdit: Bool { model.stage == .edit }
    private var inShelf: Bool { model.stage == .shelf }
    private var radius: CGFloat { inEdit ? 14 : 12 }

    var body: some View {
        let area = model.surface
        ZStack(alignment: .topLeading) {
            ShelfMaterial()
            if let dashboard {
                Hosted(view: dashboard)
                    .frame(width: model.dashboardSize.width, height: model.dashboardSize.height)
                    // 消える速さの指定は、面と一緒に動く位置には及ばせない。
                    .animation(.easeOut(duration: 0.12)) { $0.opacity(inDashboard ? 1 : 0) }
                    .frame(width: area.width, height: area.height, alignment: .top)
                    .allowsHitTesting(inDashboard)
                    .accessibilityHidden(!inDashboard)
            }
            lanes.opacity(inEdit ? 1 : 0).allowsHitTesting(inEdit)
            shelfControls(area).opacity(inShelf ? 1 : 0).allowsHitTesting(inShelf)
            ForEach(model.items) { item in icon(item) }
            footer(area).opacity(inEdit ? 1 : 0).allowsHitTesting(inEdit)
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.accentColor, lineWidth: receives ? 2 : 0))
        .compositingGroup()
        .shadow(color: .black.opacity(0.22), radius: 9, y: 4)
        // いつもの画面の濃さは大きさより先に上げきる。ばねに合わせると、出始めが見えず遅れて感じる。
        .transaction {
            if inDashboard { $0.animation = .easeOut(duration: model.visible ? 0.07 : 0.16) }
        } body: { $0.opacity(surfaceOpacity) }
        .offset(x: area.minX, y: area.minY)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 透明な部分もこのパネルがクリックを受け取るので、ここで閉じる。
        .background(OutsideClick(action: onDismiss, pick: onPick, carry: onCarry, drop: onDrop))
        .overlay(alignment: .topLeading) { barMark }
        .overlay(alignment: .topLeading) { carried }
        .coordinateSpace(name: Self.space)
        .allowsHitTesting(!model.isBusy)
    }

    private var receives: Bool { model.incoming.map { model.plan[$0.id] == .shelf } ?? false }

    private static let space = "panel"

    @ViewBuilder private var barMark: some View {
        if let x = model.barMark {
            Capsule().fill(Color.accentColor)
                .frame(width: 3, height: max(12, model.barBottom - 12))
                .position(x: x, y: model.barBottom / 2)
                .allowsHitTesting(false)
        }
    }

    /// カーソルについてくる、運んでいる途中のアイコン。
    @ViewBuilder private var carried: some View {
        if let incoming = model.incoming, let item = model.items.first(where: { $0.id == incoming.id }) {
            ShelfIconImage(icon: item.icon)
                .frame(width: 26, height: 26)
                .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                .position(incoming.point)
                .allowsHitTesting(false)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    private var surfaceOpacity: Double {
        switch model.stage {
        case .origin, .flight: return 0
        default: return model.visible ? 1 : 0
        }
    }

    // MARK: - アイコン

    private func icon(_ item: ShelfItem) -> some View {
        let held = model.dragging?.id == item.id ? model.dragging?.offset : nil
        let center = model.center(of: item.id)
        return VStack(spacing: 3) {
            ShelfIconImage(icon: item.icon)
                .frame(width: inEdit ? 24 : 20, height: inEdit ? 24 : 20)
            if inEdit {
                Text(item.icon.shelfLabel)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: ShelfModel.chip.width - 6)
                    .transition(.opacity)
            }
        }
        .frame(width: inEdit ? ShelfModel.chip.width : 36, height: inEdit ? ShelfModel.chip.height : 36)
        .modifier(HoverHighlight(enabled: !model.isBusy, lifted: held != nil))
        .contentShape(Rectangle())
        .scaleEffect(held == nil ? 1 : 1.1)
        .help(item.icon.title)
        .onTapGesture { if inShelf { onPress(item) } }
        .gesture(drag(item), including: inEdit || inShelf ? .all : .none)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.icon.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if inShelf { onPress(item) } }
        .accessibilityActions {
            if inEdit {
                ForEach(ShelfTier.allCases, id: \.self) { tier in
                    Button("「\(tier.title)」へ移す") { model.move(item.id, to: tier) }
                }
            }
        }
        .accessibilityHidden(!model.isShown(item.id))
        .opacity(model.isShown(item.id) ? ((model.isBusy && inShelf) || model.incoming?.id == item.id ? 0.45 : 1) : 0)
        // 運んでいる途中で見えなくなっても、ドラッグは受け取り続ける。
        .allowsHitTesting(model.isShown(item.id) || model.incoming?.id == item.id)
        .position(x: center.x + (held?.width ?? 0), y: center.y + (held?.height ?? 0))
        .zIndex(held == nil ? 0 : 1)
    }

    private func drag(_ item: ShelfItem) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if inEdit { model.dragging = (item.id, value.translation); return }
                // 途中で取り消された後の動きで、掴み直さない。
                if !lifting { lifting = true; onLift(item, value.startLocation) }
                onCarry(value.location)
            }
            .onEnded { value in
                if lifting { lifting = false; onDrop(value.location); return }
                guard inEdit else { return }
                let from = model.center(of: item.id)
                let point = CGPoint(x: from.x + value.translation.width, y: from.y + value.translation.height)
                withAnimation(ShelfMotion.morph(reduceMotion)) {
                    model.dragging = nil
                    if let drop = model.drop(item.id, at: point) { model.move(item.id, to: drop.tier, at: drop.index) }
                }
            }
    }

    // MARK: - 二段目

    private func shelfControls(_ area: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            if model.ids(in: .shelf).isEmpty {
                Text("⌘ドラッグでアイコンを追加").font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize().position(x: 90, y: 23)
            }
            Group {
                if model.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Button(action: onEdit) {
                        Text("整理").font(.system(size: 12, weight: .semibold))
                            .frame(width: 54, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .position(x: area.width - 36, y: 23)
            if let message = model.message {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    .frame(width: max(0, area.width - 24), alignment: .leading)
                    .position(x: area.width / 2, y: 56)
            }
        }
    }

    // MARK: - 整理

    private var lanes: some View {
        let target = model.dragging.flatMap { held -> (id: CGWindowID, tier: ShelfTier, index: Int)? in
            let center = model.center(of: held.id)
            let point = CGPoint(x: center.x + held.offset.width, y: center.y + held.offset.height)
            return model.drop(held.id, at: point).map { (held.id, $0.tier, $0.index) }
        }
        return ZStack(alignment: .topLeading) {
            ForEach(model.lanes, id: \.tier) { lane in
                Text(lane.tier.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 10).padding(.top, 7)
                    .frame(width: lane.rect.width, height: lane.rect.height, alignment: .topLeading)
                    .background(.primary.opacity(lane.tier == .hidden ? 0.09 : 0.045), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: target?.tier == lane.tier ? 2 : 0))
                    .offset(x: lane.rect.minX, y: lane.rect.minY)
            }
            if let target {
                // 掴んでいるアイコンを除いた並びで数えるので、元の段では目印を1つ分ずらす。
                let from = model.ids(in: target.tier).firstIndex(of: target.id)
                let mark = model.insertionMark(in: target.tier, at: target.index + (from.map { target.index > $0 ? 1 : 0 } ?? 0))
                Capsule().fill(Color.accentColor)
                    .frame(width: 2, height: 34)
                    .offset(x: mark.x - 1, y: mark.y - 17)
            }
        }
    }

    private func footer(_ area: CGRect) -> some View {
        HStack {
            Button("元に戻す") { withAnimation(ShelfMotion.morph(reduceMotion)) { model.undo() } }
                .disabled(!model.canUndo)
            Spacer()
            Button("完了", action: onDone).buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 12)
        .frame(width: area.width, height: 46)
        .offset(y: area.height - 48)
    }
}

enum ShelfMotion {
    static func morph(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82)
    }
}

private struct HoverHighlight: ViewModifier {
    let enabled: Bool
    let lifted: Bool
    @State private var hovered = false
    func body(content: Content) -> some View {
        content
            .background(.primary.opacity(lifted ? 0.16 : (enabled && hovered ? 0.1 : 0)), in: RoundedRectangle(cornerRadius: 8))
            .onHover { hovered = $0 }
    }
}

private struct Hosted: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct OutsideClick: NSViewRepresentable {
    let action: () -> Void
    let pick: (CGPoint) -> Bool
    let carry: (CGPoint) -> Void
    let drop: (CGPoint) -> Void

    final class View: NSView {
        var action: () -> Void = {}
        var pick: (CGPoint) -> Bool = { _ in false }
        var carry: (CGPoint) -> Void = { _ in }
        var drop: (CGPoint) -> Void = { _ in }
        private var carrying = false

        /// パネル左上を原点とした位置。
        private func point(_ event: NSEvent) -> CGPoint {
            CGPoint(x: event.locationInWindow.x, y: (window?.frame.height ?? 0) - event.locationInWindow.y)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            carrying = event.modifierFlags.contains(.command) && pick(point(event))
            if !carrying { action() }
        }
        override func mouseDragged(with event: NSEvent) { if carrying { carry(point(event)) } }
        override func mouseUp(with event: NSEvent) {
            guard carrying else { return }
            carrying = false
            drop(point(event))
        }
        override func rightMouseDown(with event: NSEvent) { action() }
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {
        view.action = action
        view.pick = pick
        view.carry = carry
        view.drop = drop
    }
}

private struct ShelfMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct ShelfIconImage: View {
    let icon: MenuIcon
    var body: some View {
        if let symbol = icon.systemSymbol {
            Image(systemName: symbol).resizable().scaledToFit().padding(2)
        } else if let image = DashboardIconCache.shared.icon(forAppPath: icon.appPath) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
        } else {
            Image(systemName: "app.dashed").resizable().scaledToFit().padding(2)
        }
    }
}

extension MenuIcon {
    /// macOS 標準の項目は同じアプリに属し、アプリのアイコンでは見分けられない。
    var systemSymbol: String? {
        guard isMacStandard else { return nil }
        let key = (identifier + " " + detail).lowercased()
        let symbols: [(String, String)] = [
            ("wifi", "wifi"), ("wi-fi", "wifi"), ("battery", "battery.75percent"), ("バッテリー", "battery.75percent"),
            ("bluetooth", "wave.3.right"), ("sound", "speaker.wave.2.fill"), ("サウンド", "speaker.wave.2.fill"),
            ("focus", "moon.fill"), ("集中", "moon.fill"), ("nowplaying", "play.circle"), ("再生中", "play.circle"),
            ("display", "sun.max.fill"), ("screenmirroring", "rectangle.on.rectangle"), ("airdrop", "dot.radiowaves.left.and.right"),
            ("keyboard", "keyboard"), ("user", "person.crop.circle")
        ]
        if let match = symbols.first(where: { key.contains($0.0) }) { return match.1 }
        if bundleID.lowercased().contains("textinput") { return "character.cursor.ibeam" }
        if bundleID.lowercased().contains("spotlight") { return "magnifyingglass" }
        return nil
    }

    var shelfLabel: String {
        isMacStandard && !detail.isEmpty ? String(detail.prefix { $0 != "、" && $0 != "," }) : name
    }
}
