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
        let mode: Mode
        let window: AXUIElement
        let initialCursor: CGPoint
        let initialFrame: CGRect
        var lastApplyTime: TimeInterval
    }

    private var session: DragSession?
    private let systemWide = AXUIElementCreateSystemWide()
    var isActive: Bool { session != nil }

    func beginDrag(at cursor: CGPoint, isResize: Bool, excludedBundleIDs: [String]) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard let (window, frame, bundleID) = resolveWindow(at: cursor) else { return false }
        if let bundleID, excludedBundleIDs.contains(bundleID) { return false }

        let mode: Mode = isResize ? .resize(ResizeAnchor.detect(cursor: cursor, in: frame)) : .move
        session = DragSession(
            mode: mode,
            window: window,
            initialCursor: cursor,
            initialFrame: frame,
            lastApplyTime: 0
        )
        return true
    }

    func updateDrag(to cursor: CGPoint, now: TimeInterval) {
        guard var s = session else { return }
        // Throttle AX updates to ~120Hz (8ms) so heavy apps never back up the CGEventTap queue
        guard now - s.lastApplyTime >= 0.008 else { return }
        s.lastApplyTime = now
        session = s

        let dx = cursor.x - s.initialCursor.x
        let dy = cursor.y - s.initialCursor.y

        switch s.mode {
        case .move:
            var targetPos = CGPoint(x: s.initialFrame.minX + dx, y: s.initialFrame.minY + dy)
            if let axPos = AXValueCreate(.cgPoint, &targetPos) {
                AXUIElementSetAttributeValue(s.window, kAXPositionAttribute as CFString, axPos)
            }
        case .resize(let anchor):
            let updated = WindowResizeGeometry.resizedFrame(
                initial: s.initialFrame,
                anchor: anchor,
                delta: CGSize(width: dx, height: dy)
            )
            var pos = updated.origin
            var size = updated.size
            if updated.origin != s.initialFrame.origin, let axPos = AXValueCreate(.cgPoint, &pos) {
                AXUIElementSetAttributeValue(s.window, kAXPositionAttribute as CFString, axPos)
            }
            if let axSize = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(s.window, kAXSizeAttribute as CFString, axSize)
            }
        }
    }

    func endDrag() {
        session = nil
    }

    // MARK: - Window Resolution under Cursor
    private func resolveWindow(at point: CGPoint) -> (AXUIElement, CGRect, String?)? {
        // 1. Fast path: AXUIElementCopyElementAtPosition (works even for unfocused background windows)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
           let element = hit {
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
            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let windows = windowsRef as? [AXUIElement] else { continue }
            for win in windows {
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
