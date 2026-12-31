import Cocoa

/// 収納位置を示す仕切り。実体はメニューバーの `NSStatusItem`。
@MainActor protocol DrawerBoundary: AnyObject {
    var length: CGFloat { get set }
    var windowID: CGWindowID? { get }
    func remove()
}

/// `StorageEngine` が OS に触れる操作の一式。回帰テストでは模擬実装へ差し替える。
@MainActor struct DrawerSystem {
    var makeBoundary: () -> DrawerBoundary
    var list: @Sendable (_ excludingPID: pid_t?) -> [MenuIcon]
    var frame: (CGWindowID) -> CGRect?
    var stableFrame: (CGWindowID) async throws -> CGRect
    var move: (_ icon: MenuIcon, _ target: CGWindowID, _ left: Bool) async throws -> Void
    /// 各画面の範囲と、ノッチがある画面の右側領域（左上原点）。
    var screens: () -> [(bounds: CGRect, topRight: CGRect?)]

    static func live(mover: IconMover) -> DrawerSystem {
        DrawerSystem(
            makeBoundary: { StatusItemBoundary() },
            list: { StatusWindows.list(excludingPID: $0) },
            frame: { StatusWindows.frame($0) },
            stableFrame: { try await StatusWindows.waitForStableFrame($0) },
            move: { try await mover.move($0, beside: $1, left: $2) },
            screens: {
                let height = NSScreen.screens.first?.frame.height ?? 0
                return NSScreen.screens.map { screen in
                    (CGRect(x: screen.frame.minX, y: height - screen.frame.maxY,
                            width: screen.frame.width, height: screen.frame.height),
                     screen.auxiliaryTopRightArea)
                }
            }
        )
    }
}

@MainActor private final class StatusItemBoundary: DrawerBoundary {
    private let item: NSStatusItem

    init() {
        UserDefaults.standard.set(100_000, forKey: "NSStatusItem Preferred Position FacetDrawerDivider")
        item = NSStatusBar.system.statusItem(withLength: 8)
        item.autosaveName = "FacetDrawerDivider"
        item.button?.setAccessibilityLabel("収納境界")
        item.button?.isEnabled = false
    }

    var length: CGFloat {
        get { item.length }
        set { item.length = newValue }
    }

    var windowID: CGWindowID? {
        guard let number = item.button?.window?.windowNumber, number > 0 else { return nil }
        return CGWindowID(number)
    }

    func remove() {
        NSStatusBar.system.removeStatusItem(item)
    }
}
