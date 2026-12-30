import AppKit
import ApplicationServices
import FacetCore

/// Handles smooth Ctrl+Click-Drag window moving and Alt+Click-Drag intuitive 9-zone window resizing.
final class WindowController {
    enum Mode {
        case move
        case resize(ResizeAnchor)
    }

    private struct DragSession {
        let generation: UInt64
        let mode: Mode
        let window: AXUIElement
        let initialCursor: CGPoint
        let initialFrame: CGRect
        var lastApplyTime: TimeInterval
        var lastAppliedOrigin: CGPoint
    }

    private struct PendingApply {
        let generation: UInt64
        let window: AXUIElement
        let origin: CGPoint?
        let size: CGSize?
        let anchorRightX: CGFloat?
        let anchorBottomY: CGFloat?
    }

    private static let axTimeoutSeconds: Float = 0.08
    private var session: DragSession?
    private var sessionGeneration: UInt64 = 0
    private let systemWide: AXUIElement = {
        let el = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(el, WindowController.axTimeoutSeconds)
        return el
    }()
    private let axApplyQueue = DispatchQueue(label: "facet.window.axApply", qos: .userInteractive)
    private let applyLock = NSLock()
    private var pendingApply: PendingApply?
    private var applyScheduled = false

    var isActive: Bool { session != nil }

    func beginDrag(at cursor: CGPoint, isResize: Bool, excludedBundleIDs: [String]) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard let (window, frame, bundleID) = resolveWindow(at: cursor) else { return false }
        if let bundleID, excludedBundleIDs.contains(bundleID) { return false }

        AXUIElementSetMessagingTimeout(window, Self.axTimeoutSeconds)
        applyLock.lock()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        pendingApply = nil
        applyLock.unlock()
        let mode: Mode = isResize ? .resize(ResizeAnchor.detect(cursor: cursor, in: frame)) : .move
        session = DragSession(
            generation: gen,
            mode: mode,
            window: window,
            initialCursor: cursor,
            initialFrame: frame,
            lastApplyTime: 0,
            lastAppliedOrigin: frame.origin
        )
        return true
    }

    func updateDrag(to cursor: CGPoint, now: TimeInterval) {
        guard var s = session else { return }
        // Throttle AX updates to ~120Hz (8ms) so heavy apps never back up the CGEventTap queue
        guard now - s.lastApplyTime >= 0.008 else { return }
        s.lastApplyTime = now

        let dx = cursor.x - s.initialCursor.x
        let dy = cursor.y - s.initialCursor.y

        switch s.mode {
        case .move:
            let targetPos = CGPoint(x: s.initialFrame.minX + dx, y: s.initialFrame.minY + dy)
            s.lastAppliedOrigin = targetPos
            session = s
            enqueueApply(PendingApply(
                generation: s.generation,
                window: s.window,
                origin: targetPos,
                size: nil,
                anchorRightX: nil,
                anchorBottomY: nil
            ))
        case .resize(let anchor):
            let updated = WindowResizeGeometry.resizedFrame(
                initial: s.initialFrame,
                anchor: anchor,
                delta: CGSize(width: dx, height: dy)
            )
            let movesOrigin = anchor.horizontal == .left || anchor.vertical == .top
            let originToSet: CGPoint? = (movesOrigin || updated.origin != s.lastAppliedOrigin) ? updated.origin : nil
            if let originToSet {
                s.lastAppliedOrigin = originToSet
            }
            session = s
            enqueueApply(PendingApply(
                generation: s.generation,
                window: s.window,
                origin: originToSet,
                size: updated.size,
                anchorRightX: anchor.horizontal == .left ? s.initialFrame.maxX : nil,
                anchorBottomY: anchor.vertical == .top ? s.initialFrame.maxY : nil
            ))
        }
    }

    func endDrag() {
        session = nil
        applyLock.lock()
        sessionGeneration &+= 1
        pendingApply = nil
        applyLock.unlock()
    }

    private func enqueueApply(_ item: PendingApply) {
        applyLock.lock()
        guard item.generation == sessionGeneration else {
            applyLock.unlock()
            return
        }
        pendingApply = item
        let shouldSchedule = !applyScheduled
        if shouldSchedule { applyScheduled = true }
        applyLock.unlock()

        guard shouldSchedule else { return }
        axApplyQueue.async { [weak self] in
            self?.drainApplyQueue()
        }
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        applyLock.lock()
        defer { applyLock.unlock() }
        return sessionGeneration == gen
    }

    private func drainApplyQueue() {
        while true {
            applyLock.lock()
            let next = pendingApply
            let currentGen = sessionGeneration
            pendingApply = nil
            if next == nil {
                applyScheduled = false
                applyLock.unlock()
                return
            }
            applyLock.unlock()

            guard let work = next, work.generation == currentGen else { continue }
            if let size = work.size {
                if work.anchorRightX != nil || work.anchorBottomY != nil {
                    // Apply size first when anchoring right/bottom edges so app-enforced minimum sizes
                    // do not slide the window across the screen.
                    var s = size
                    if let axSize = AXValueCreate(.cgSize, &s) {
                        AXUIElementSetAttributeValue(work.window, kAXSizeAttribute as CFString, axSize)
                    }
                    guard isCurrentGeneration(work.generation) else { continue }
                    var actualSize = size
                    var sizeRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(work.window, kAXSizeAttribute as CFString, &sizeRef) == .success,
                       let sizeRef, CFGetTypeID(sizeRef) == AXValueGetTypeID() {
                        _ = AXValueGetValue(unsafeBitCast(sizeRef, to: AXValue.self), .cgSize, &actualSize)
                    }
                    guard isCurrentGeneration(work.generation) else { continue }
                    var pos = work.origin ?? .zero
                    if let rightX = work.anchorRightX { pos.x = rightX - actualSize.width }
                    if let bottomY = work.anchorBottomY { pos.y = bottomY - actualSize.height }
                    if let axPos = AXValueCreate(.cgPoint, &pos) {
                        AXUIElementSetAttributeValue(work.window, kAXPositionAttribute as CFString, axPos)
                    }
                } else {
                    if var pos = work.origin, let axPos = AXValueCreate(.cgPoint, &pos) {
                        AXUIElementSetAttributeValue(work.window, kAXPositionAttribute as CFString, axPos)
                    }
                    guard isCurrentGeneration(work.generation) else { continue }
                    var s = size
                    if let axSize = AXValueCreate(.cgSize, &s) {
                        AXUIElementSetAttributeValue(work.window, kAXSizeAttribute as CFString, axSize)
                    }
                }
            } else if var pos = work.origin, let axPos = AXValueCreate(.cgPoint, &pos) {
                AXUIElementSetAttributeValue(work.window, kAXPositionAttribute as CFString, axPos)
            }
        }
    }

    // MARK: - Window Resolution under Cursor
    private func resolveWindow(at point: CGPoint) -> (AXUIElement, CGRect, String?)? {
        // 1. Fast path: AXUIElementCopyElementAtPosition (works even for unfocused background windows)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
           let element = hit {
            AXUIElementSetMessagingTimeout(element, Self.axTimeoutSeconds)
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            if let win = enclosingWindow(for: element), let frame = windowFrame(win) {
                return (win, frame, bundleID)
            }
        }

        // 2. Fallback: match CGWindowListCopyWindowInfo under point -> AXUIElementCreateApplication
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.contains(point) else { continue }
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, Self.axTimeoutSeconds)
            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let windows = windowsRef as? [AXUIElement] else { continue }
            for win in windows {
                AXUIElementSetMessagingTimeout(win, Self.axTimeoutSeconds)
                if let frame = windowFrame(win), abs(frame.minX - bounds.minX) < 4, abs(frame.minY - bounds.minY) < 4 {
                    let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                    return (win, frame, bundleID)
                }
            }
        }
        return nil
    }

    private func enclosingWindow(for element: AXUIElement) -> AXUIElement? {
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &winRef) == .success, let winRef {
            return unsafeBitCast(winRef, to: AXUIElement.self)
        }
        var current = element
        for _ in 0..<12 {
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &roleRef) == .success,
               (roleRef as? String) == (kAXWindowRole as String) {
                return current
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef else { break }
            current = unsafeBitCast(parentRef, to: AXUIElement.self)
        }
        return nil
    }

    private func windowFrame(_ window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(posRef, to: AXValue.self), .cgPoint, &pos),
              AXValueGetValue(unsafeBitCast(sizeRef, to: AXValue.self), .cgSize, &size) else { return nil }
        guard size.width > 10, size.height > 10 else { return nil }
        return CGRect(origin: pos, size: size)
    }
}
