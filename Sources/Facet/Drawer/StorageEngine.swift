import Cocoa
import ApplicationServices

struct RestorePosition {
    let right: [CGWindowID]
    let left: [CGWindowID]
    func destination(available: Set<CGWindowID>, hidden: Set<CGWindowID>, boundary: CGWindowID) -> (CGWindowID, Bool) {
        if let id = right.first(where: { available.contains($0) && !hidden.contains($0) }) { return (id, true) }
        if let id = left.first(where: { available.contains($0) && !hidden.contains($0) }) { return (id, false) }
        return (boundary, false)
    }
}

@MainActor final class StorageEngine {
    static func controlsAreRight(of divider: CGRect, frames: [CGRect], allowEmpty: Bool) -> Bool {
        if frames.isEmpty { return allowEmpty }
        return frames.allSatisfy { $0.minX >= divider.maxX - 1 }
    }

    private let defaults: UserDefaults
    private var boundary: NSStatusItem?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }
    private var selected: [CGWindowID: MenuIcon] = [:]
    private var positions: [CGWindowID: RestorePosition] = [:]
    private var originalOrder: [CGWindowID] = []
    private var insertionOrder: [CGWindowID] = []
    let mover = IconMover()
    private(set) var isBusy = false
    /// Returns true if our own app currently hides its own menu bar icon (.hidden mode).
    var ownIconIsHidden: () -> Bool = { false }
    var onChange: (() -> Void)?

    var count: Int { selected.count }
    var selectedIDs: Set<CGWindowID> { Set(selected.keys) }
    var isCollapsed: Bool { boundary.map { $0.length > 100 } ?? false }
    var hasStoredOrSavedItems: Bool { !selected.isEmpty || !savedKeys.isEmpty || boundary != nil }

    private var savedKeys: Set<String> {
        get { Set(defaults.stringArray(forKey: "facet.drawer.selectedIdentities") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "facet.drawer.selectedIdentities") }
    }

    func items() -> [MenuIcon] {
        applySelectedMetadata(to: StatusWindows.list(excludingPID: getpid()))
    }

    func itemsAsync() async -> [MenuIcon] {
        let myPID = getpid()
        let live = await Task.detached(priority: .utility) {
            StatusWindows.list(excludingPID: myPID)
        }.value
        return applySelectedMetadata(to: live)
    }

    private func applySelectedMetadata(to live: [MenuIcon]) -> [MenuIcon] {
        live.map { icon in
            guard let saved = selected[icon.id] else { return icon }
            return MenuIcon(
                id: icon.id, pid: icon.pid, bundleID: icon.bundleID,
                name: saved.name, detail: saved.detail, frame: icon.frame,
                stableKey: saved.stableKey, identifier: saved.identifier, appPath: icon.appPath ?? saved.appPath
            )
        }
    }

    private func restorationItems() -> [MenuIcon] {
        let divider = boundary?.button?.window?.windowNumber
        return StatusWindows.list().filter { Int($0.id) != divider }
    }

    private func rememberPosition(of id: CGWindowID) throws {
        let current = restorationItems().map(\.id)
        if selected.isEmpty {
            originalOrder = current
        } else {
            for (index, newID) in current.enumerated() where !originalOrder.contains(newID) {
                if let right = current.dropFirst(index + 1).first(where: { originalOrder.contains($0) && !selectedIDs.contains($0) }),
                   let insertion = originalOrder.firstIndex(of: right) {
                    originalOrder.insert(newID, at: insertion)
                } else {
                    originalOrder.append(newID)
                }
            }
        }
        guard let index = originalOrder.firstIndex(of: id) else { throw SwitchFailure(message: "元の並びが見つかりません") }
        positions[id] = RestorePosition(
            right: Array(originalOrder.dropFirst(index + 1)),
            left: Array(originalOrder.prefix(index).reversed())
        )
    }

    private func boundaryID() throws -> CGWindowID {
        guard let number = boundary?.button?.window?.windowNumber, number > 0 else {
            throw SwitchFailure(message: "収納境界が見つかりません")
        }
        return CGWindowID(number)
    }

    private func removeBoundary() {
        if let boundary { NSStatusBar.system.removeStatusItem(boundary) }
        boundary = nil
        originalOrder.removeAll()
    }

    private func resetRuntimeStorage(clearSavedKeys: Bool) {
        removeBoundary()
        selected.removeAll()
        positions.removeAll()
        insertionOrder.removeAll()
        if clearSavedKeys {
            savedKeys = []
        }
        onChange?()
    }

    private func ensureBoundary() async throws -> CGWindowID {
        if boundary == nil {
            UserDefaults.standard.set(100_000, forKey: "NSStatusItem Preferred Position FacetDrawerDivider")
            boundary = NSStatusBar.system.statusItem(withLength: 8)
            boundary?.autosaveName = "FacetDrawerDivider"
            boundary?.button?.setAccessibilityLabel("収納境界")
            boundary?.button?.isEnabled = false
        }
        let id = try boundaryID()
        let divider = try await StatusWindows.waitForStableFrame(id)
        let controls = ownIconIsHidden() ? [] : restorationItems().filter { $0.pid == getpid() }
        guard Self.controlsAreRight(of: divider, frames: controls.map(\.frame), allowEmpty: ownIconIsHidden()) else {
            throw SwitchFailure(message: "収納境界が操作ボタンの右にあるため、アイコンを動かさず中止しました")
        }
        return id
    }

    private func controlsAreVisible(_ ids: [CGWindowID]) -> Bool {
        if ids.isEmpty && ownIconIsHidden() { return true }
        let height = NSScreen.screens.first?.frame.height ?? 0
        return ids.allSatisfy { id in
            guard let frame = StatusWindows.frame(id) else { return false }
            return NSScreen.screens.contains { screen in
                let bounds = CGRect(x: screen.frame.minX, y: height - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
                guard bounds.contains(frame) else { return false }
                guard let right = screen.auxiliaryTopRightArea else { return true }
                return frame.minX >= right.minX && frame.maxX <= right.maxX
            }
        }
    }

    private func expand() async throws {
        guard let boundary else { return }
        boundary.length = 8
        let id = try boundaryID()
        let until = Date().addingTimeInterval(1)
        while Date() < until {
            if let f = StatusWindows.frame(id), f.width < 100 { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw SwitchFailure(message: "収納境界の展開を確認できません")
    }

    private func collapse() async throws {
        guard let boundary else { return }
        if selected.isEmpty { removeBoundary(); return }
        let id = try boundaryID()
        guard let divider = StatusWindows.frame(id) else { throw SwitchFailure(message: "収納境界の位置を確認できません") }
        let controls = ownIconIsHidden() ? [] : restorationItems().filter { $0.pid == getpid() }
        guard Self.controlsAreRight(of: divider, frames: controls.map(\.frame), allowEmpty: ownIconIsHidden()) else {
            throw SwitchFailure(message: "操作ボタンが収納側にあるため、収納を中止しました")
        }
        let unselected = items().filter { !selectedIDs.contains($0.id) && abs($0.frame.midY - divider.midY) < 2 && $0.frame.maxX <= divider.minX + 1 }
        for icon in unselected.reversed() { try await mover.move(icon, beside: id, left: false) }
        let width = min(10_000, max(500, (NSScreen.screens.map(\.frame.width).max() ?? 1470) * 2))
        boundary.length = width
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let screenBounds: [CGRect] = NSScreen.screens.map { screen in
            CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        }
        let deadline = Date().addingTimeInterval(1)
        do {
            while Date() < deadline {
                guard controlsAreVisible(controls.map(\.id)) else {
                    throw SwitchFailure(message: "操作ボタンがノッチや画面外に隠れるため、収納を解除しました")
                }
                if selected.keys.allSatisfy({ key in
                    // A zero-width/unmapped status window (frame == nil) is already hidden off-screen.
                    guard let f = StatusWindows.frame(key) else { return true }
                    return !screenBounds.contains { f.intersects($0) }
                }) { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            throw SwitchFailure(message: "選んだアイコンの画面外への収納を確認できませんでした。")
        } catch {
            // Always restore the divider to 8pt on any failure or cancellation so Facet's own controls
            // never stay stuck behind the notch or off-screen at 10,000pt.
            boundary.length = 8
            throw error
        }
    }

    func setHidden(_ icon: MenuIcon, _ hidden: Bool) async throws {
        guard !isBusy else { throw SwitchFailure(message: "アイコンを処理中です") }
        isBusy = true
        defer { isBusy = false; onChange?() }
        do {
            try await change(icon, hidden, persist: true, shouldCollapse: false)
        } catch {
            // Preserve existing stored icons on transient move failure (e.g., user moved mouse);
            // only clean up boundary if nothing is stored, or re-collapse previously stored icons.
            if selected.isEmpty {
                removeBoundary()
            } else if !isCollapsed {
                try? await collapse()
            }
            throw error
        }
        if selected.isEmpty {
            removeBoundary()
        } else {
            try await collapse()
        }
    }

    private func change(_ icon: MenuIcon, _ hidden: Bool, persist: Bool, shouldCollapse: Bool = true) async throws {
        if hidden == selectedIDs.contains(icon.id) { return }
        guard icon.protectedReason == nil else { throw SwitchFailure(message: icon.protectedReason!) }
        if isCollapsed {
            try await expand()
        }
        let live = items()
        guard let current = live.first(where: { $0.id == icon.id && $0.pid == icon.pid }) else {
            throw SwitchFailure(message: "対象のアイコンが終了しました。一覧を更新してください。")
        }
        if hidden {
            try rememberPosition(of: icon.id)
            let id = try await ensureBoundary()
            try await mover.move(current, beside: id, left: true)
            selected[icon.id] = current
            insertionOrder.append(icon.id)
            if persist, let key = current.stableKey { var keys = savedKeys; keys.insert(key); savedKeys = keys }
        } else {
            let id = try boundaryID()
            let destination = (positions[icon.id] ?? RestorePosition(right: [], left: []))
                .destination(available: Set(restorationItems().map(\.id)), hidden: selectedIDs.subtracting([icon.id]), boundary: id)
            try await mover.move(current, beside: destination.0, left: destination.1)
            selected.removeValue(forKey: icon.id)
            positions.removeValue(forKey: icon.id)
            insertionOrder.removeAll { $0 == icon.id }
            if persist, let key = current.stableKey { var keys = savedKeys; keys.remove(key); savedKeys = keys }
        }
        if shouldCollapse {
            try await collapse()
        }
    }

    func toggleTemporaryReveal() async throws {
        guard !isBusy, !selected.isEmpty else { return }
        if isCollapsed {
            isBusy = true
            defer { isBusy = false; onChange?() }
            try await expand()
        } else {
            try await rehide()
        }
    }

    func rehide() async throws {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false; onChange?() }
        do { try await collapse() } catch {
            if selected.isEmpty { removeBoundary() }
            throw error
        }
    }

    func restoreAll(keepSelection: Bool) async throws {
        guard !isBusy else { throw SwitchFailure(message: "アイコンを処理中です") }
        isBusy = true
        defer { isBusy = false; onChange?() }
        let saved = savedKeys
        do {
            if isCollapsed {
                try await expand()
            }
            for id in insertionOrder.reversed() {
                guard let icon = selected[id] else { continue }
                if StatusWindows.frame(id) == nil { selected.removeValue(forKey: id); continue }
                try await change(icon, false, persist: !keepSelection, shouldCollapse: false)
            }
        } catch { resetRuntimeStorage(clearSavedKeys: !keepSelection); throw error }
        removeBoundary()
        selected.removeAll()
        positions.removeAll()
        insertionOrder.removeAll()
        savedKeys = keepSelection ? saved : []
    }

    func reconcile() async throws {
        guard !isBusy else { return }
        let keys = savedKeys
        guard !selected.isEmpty || !keys.isEmpty || boundary != nil else { return }
        isBusy = true
        defer { isBusy = false; onChange?() }

        let live = await itemsAsync()
        guard !Task.isCancelled else { return }

        let available = Set(live.map(\.id))
        let currentlyCollapsed = isCollapsed
        for (id, storedIcon) in Array(selected) where !available.contains(id) {
            // While collapsed, an off-screen/zero-width status window may temporarily disappear from
            // StatusWindows.list() (frame == nil) even though its owning app is still running.
            if currentlyCollapsed && NSRunningApplication(processIdentifier: storedIcon.pid) != nil {
                continue
            }
            selected.removeValue(forKey: id)
            positions.removeValue(forKey: id)
            insertionOrder.removeAll { $0 == id }
        }
        let toHide = live.filter { !selectedIDs.contains($0.id) && $0.stableKey.map(keys.contains) == true && $0.protectedReason == nil }
        if !toHide.isEmpty {
            // Run the actual move + collapse sequence inside an unstructured @MainActor task so a
            // debounced scheduleDrawerReconcile cancel cannot leave the drawer half-moved or expanded.
            try await Task { @MainActor in
                do {
                    if self.isCollapsed { try await self.expand() }
                    for icon in toHide {
                        try await self.change(icon, true, persist: false, shouldCollapse: false)
                    }
                    if self.selected.isEmpty {
                        self.removeBoundary()
                    } else if self.boundary != nil {
                        try await self.collapse()
                    }
                } catch {
                    if self.selected.isEmpty {
                        self.removeBoundary()
                    } else if !self.isCollapsed {
                        try? await self.collapse()
                    }
                    throw error
                }
            }.value
        } else if boundary != nil {
            if selected.isEmpty {
                removeBoundary()
            } else if !isCollapsed {
                try await Task { @MainActor in
                    try await self.collapse()
                }.value
            }
        }
    }
}
