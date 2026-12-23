import Carbon
import Foundation
import FacetCore

/// Zero-polling Carbon RegisterEventHotKey registrar.
/// Used in Staging mode (where InputEngine's CGEventTap is paused to avoid colliding with production Facet)
/// and as a permission-free fallback if Accessibility is not yet granted.
final class GlobalHotKeyRegistrar {
    private static let signature: OSType = 0x4643544C // 'FCTL'
    private static let launcherID: UInt32 = 1
    private static let clipboardID: UInt32 = 2

    private var eventHandler: EventHandlerRef?
    private var launcherHotKeyRef: EventHotKeyRef?
    private var clipboardHotKeyRef: EventHotKeyRef?

    var onLauncherHotKey: (() -> Void)?
    var onClipboardHotKey: (() -> Void)?

    func configure(launcher: LauncherConfig) {
        unregisterAll()
        guard launcher.enabled else { return }

        installHandlerIfNeeded()

        // Launcher main hotkey
        let (lCode, lMods) = carbonSpec(for: launcher.hotkey)
        let lID = EventHotKeyID(signature: Self.signature, id: Self.launcherID)
        var lRef: EventHotKeyRef?
        if RegisterEventHotKey(lCode, lMods, lID, GetEventDispatcherTarget(), 0, &lRef) == noErr {
            launcherHotKeyRef = lRef
        }

        // Clipboard direct hotkey (optional)
        if launcher.clipboardEnabled, let (cCode, cMods) = carbonSpec(for: launcher.clipboardHotkey) {
            let cID = EventHotKeyID(signature: Self.signature, id: Self.clipboardID)
            var cRef: EventHotKeyRef?
            if RegisterEventHotKey(cCode, cMods, cID, GetEventDispatcherTarget(), 0, &cRef) == noErr {
                clipboardHotKeyRef = cRef
            }
        }
    }

    func unregisterAll() {
        if let ref = launcherHotKeyRef {
            UnregisterEventHotKey(ref)
            launcherHotKeyRef = nil
        }
        if let ref = clipboardHotKeyRef {
            UnregisterEventHotKey(ref)
            clipboardHotKeyRef = nil
        }
    }

    deinit {
        unregisterAll()
        if let handler = eventHandler {
            RemoveEventHandler(handler)
            eventHandler = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr, hotKeyID.signature == GlobalHotKeyRegistrar.signature else {
                return noErr
            }
            let registrar = Unmanaged<GlobalHotKeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { [weak registrar] in
                if hotKeyID.id == GlobalHotKeyRegistrar.launcherID {
                    registrar?.onLauncherHotKey?()
                } else if hotKeyID.id == GlobalHotKeyRegistrar.clipboardID {
                    registrar?.onClipboardHotKey?()
                }
            }
            return noErr
        }
        InstallEventHandler(GetEventDispatcherTarget(), callback, 1, &eventSpec, userData, &eventHandler)
    }

    private func carbonSpec(for hotkey: LauncherHotkey) -> (UInt32, UInt32) {
        let code = UInt32(hotkey.keyCode)
        switch hotkey {
        case .optionSpace:  return (code, UInt32(optionKey))
        case .commandSpace: return (code, UInt32(cmdKey))
        case .controlSpace: return (code, UInt32(controlKey))
        }
    }

    private func carbonSpec(for hotkey: ClipboardHotkey) -> (UInt32, UInt32)? {
        let code = UInt32(hotkey.keyCode)
        switch hotkey {
        case .optionShiftV:  return (code, UInt32(optionKey | shiftKey))
        case .commandShiftV: return (code, UInt32(cmdKey | shiftKey))
        case .disabled:      return nil
        }
    }
}
