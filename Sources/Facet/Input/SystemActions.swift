import AppKit
import Carbon
import Darwin
import FacetCore
import MonitorCore

/// Executes all curated system actions cleanly with zero external helper scripts.
final class SystemActions {
    /// Magic userData tag placed on synthetic events we post so our own CGEventTap ignores them.
    static let syntheticEventTag: Int64 = 0x46414345545F4556

    var onToggleAntiSleep: (() -> Void)?

    // SkyLight private functions for instant, permission-free Light/Dark appearance toggling
    private typealias SLSGetAppearanceFn = @convention(c) () -> Bool
    private typealias SLSSetAppearanceFn = @convention(c) (Bool) -> Void
    private typealias SACLockScreenFn = @convention(c) () -> Void

    private typealias KbdGetBrightnessFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias KbdSetBrightnessFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private let spaceSwitchQueue = DispatchQueue(label: "facet.actions.spaceSwitch", qos: .userInteractive)
    private let kbdBacklightQueue = DispatchQueue(label: "facet.actions.kbdBacklight", qos: .userInteractive)

    // Thread-safe static dlopen handles & resolved symbols (initialized once via dispatch_once semantics)
    private static let skyLightHandle: UnsafeMutableRawPointer? = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let loginHandle: UnsafeMutableRawPointer? = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY)
    private static let coreBrightnessHandle: UnsafeMutableRawPointer? = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)

    private static let slsGetAppearance: SLSGetAppearanceFn? = {
        guard let h = skyLightHandle, let sym = dlsym(h, "SLSGetAppearanceThemeLegacy") else { return nil }
        return unsafeBitCast(sym, to: SLSGetAppearanceFn.self)
    }()
    private static let slsSetAppearance: SLSSetAppearanceFn? = {
        guard let h = skyLightHandle, let sym = dlsym(h, "SLSSetAppearanceThemeLegacy") else { return nil }
        return unsafeBitCast(sym, to: SLSSetAppearanceFn.self)
    }()
    private static let sacLockScreen: SACLockScreenFn? = {
        guard let h = loginHandle, let sym = dlsym(h, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(sym, to: SACLockScreenFn.self)
    }()

    private struct CachedKbdBrightness {
        let client: NSObject
        let getSel: Selector
        let setSel: Selector
        let getFn: KbdGetBrightnessFn
        let setFn: KbdSetBrightnessFn
    }

    private static let cachedKbdBrightness: CachedKbdBrightness? = {
        guard coreBrightnessHandle != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let client = cls.init()
        let getSel = NSSelectorFromString("brightnessForKeyboard:")
        let setSel = NSSelectorFromString("setBrightness:forKeyboard:")
        guard client.responds(to: getSel), client.responds(to: setSel) else { return nil }
        let getFn = unsafeBitCast(client.method(for: getSel), to: KbdGetBrightnessFn.self)
        let setFn = unsafeBitCast(client.method(for: setSel), to: KbdSetBrightnessFn.self)
        return CachedKbdBrightness(client: client, getSel: getSel, setSel: setSel, getFn: getFn, setFn: setFn)
    }()

    func perform(_ action: CuratedAction) {
        switch action {
        case .keyboardBacklightDown:
            adjustKeyboardBacklight(delta: -0.0625, fallbackKeyType: 22) // NX_KEYTYPE_ILLUMINATION_DOWN
        case .keyboardBacklightUp:
            adjustKeyboardBacklight(delta: 0.0625, fallbackKeyType: 21)  // NX_KEYTYPE_ILLUMINATION_UP
        case .toggleAppearance:
            toggleSystemAppearance()
        case .launchApp(let path, let toggleHide):
            launchOrToggleApp(at: path, toggleHide: toggleHide)
        case .startScreenSaver:
            startScreenSaver()
        case .lockScreen:
            lockScreen()
        case .switchSpaceLeft:
            switchSpace(directionKeyCode: 123) // Ctrl + Left Arrow
        case .switchSpaceRight:
            switchSpace(directionKeyCode: 124) // Ctrl + Right Arrow
        case .displayBrightnessDown:
            postSystemDefinedKey(3) // NX_KEYTYPE_BRIGHTNESS_DOWN
        case .displayBrightnessUp:
            postSystemDefinedKey(2) // NX_KEYTYPE_BRIGHTNESS_UP
        case .volumeDown:
            postSystemDefinedKey(1) // NX_KEYTYPE_SOUND_DOWN
        case .volumeUp:
            postSystemDefinedKey(0) // NX_KEYTYPE_SOUND_UP
        case .volumeMute:
            postSystemDefinedKey(7) // NX_KEYTYPE_MUTE
        case .eisu:
            postKeyCombo(keyCode: 102, flags: []) // kVK_JIS_Eisu
        case .kana:
            postKeyCombo(keyCode: 104, flags: []) // kVK_JIS_Kana
        case .toggleAntiSleep:
            DispatchQueue.main.async { [weak self] in
                self?.onToggleAntiSleep?()
            }
        }
    }

    // MARK: - Appearance (Light / Dark Mode)
    private func toggleSystemAppearance() {
        if let getTheme = Self.slsGetAppearance, let setTheme = Self.slsSetAppearance {
            let currentlyDark = getTheme()
            setTheme(!currentlyDark)
            if getTheme() != currentlyDark {
                return
            }
        }
        // Fallback via AppleScript if SkyLight symbol unavailable or did not flip
        DispatchQueue.global(qos: .userInitiated).async {
            _ = CommandRunner.run("/usr/bin/osascript", [
                "-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"
            ])
        }
    }

    // MARK: - Keyboard Backlight
    private func adjustKeyboardBacklight(delta: Float, fallbackKeyType: Int) {
        // Reuse a single CoreBrightness XPC client off the main thread so 30Hz key repeat never churns XPC connections.
        if let kbd = Self.cachedKbdBrightness {
            kbdBacklightQueue.async { [weak self] in
                let current = kbd.getFn(kbd.client, kbd.getSel, 1)
                if current >= 0 {
                    let target = max(0.0, min(1.0, current + delta))
                    if kbd.setFn(kbd.client, kbd.setSel, target, 1) {
                        return
                    }
                }
                DispatchQueue.main.async {
                    self?.postSystemDefinedKey(fallbackKeyType)
                }
            }
            return
        }
        postSystemDefinedKey(fallbackKeyType)
    }

    // MARK: - Launch or Toggle App
    private func launchOrToggleApp(at path: String, toggleHide: Bool) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return }
        DispatchQueue.main.async {
            if toggleHide,
               let bundle = Bundle(url: url)?.bundleIdentifier,
               let front = NSWorkspace.shared.frontmostApplication,
               front.bundleIdentifier == bundle {
                front.hide()
                return
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
    }

    // MARK: - Screen Saver & Lock Screen
    private func startScreenSaver() {
        let engineURL = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        DispatchQueue.main.async {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: engineURL, configuration: config) { _, error in
                if let error { NSLog("スクリーンセーバー起動失敗 (%ld)", (error as NSError).code) }
            }
        }
    }

    private func lockScreen() {
        if let fn = Self.sacLockScreen {
            fn()
            return
        }
        postKeyCombo(keyCode: 12, flags: [.maskControl, .maskCommand]) // Ctrl+Cmd+Q fallback
    }

    // MARK: - Virtual Desktop (Spaces) Switching
    /// Explicitly pulses Ctrl + Arrow with hardware arrow flags (.maskControl | .maskSecondaryFn | .maskNumericPad)
    /// so macOS Dock / WindowServer Symbolic HotKeys (79/81) trigger reliably across all apps.
    private func switchSpace(directionKeyCode: CGKeyCode) {
        spaceSwitchQueue.async {
            let src = CGEventSource(stateID: .hidSystemState)
            let arrowFlags: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
            guard let ctrlDown = CGEvent(keyboardEventSource: src, virtualKey: 59, keyDown: true),
                  let keyDown = CGEvent(keyboardEventSource: src, virtualKey: directionKeyCode, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: src, virtualKey: directionKeyCode, keyDown: false),
                  let ctrlUp = CGEvent(keyboardEventSource: src, virtualKey: 59, keyDown: false) else { return }

            ctrlDown.flags = .maskControl
            keyDown.flags = arrowFlags
            keyUp.flags = arrowFlags
            ctrlUp.flags = []

            for ev in [ctrlDown, keyDown, keyUp, ctrlUp] {
                ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            }

            ctrlDown.post(tap: .cghidEventTap)
            usleep(8_000)
            keyDown.post(tap: .cghidEventTap)
            usleep(12_000)
            keyUp.post(tap: .cghidEventTap)
            usleep(8_000)
            ctrlUp.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Synthetic Key & Media Event Posting
    func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func postSystemDefinedKey(_ keyType: Int) {
        func send(keyDown: Bool) {
            let flags: UInt = keyDown ? 0x0A00 : 0x0B00
            let data1 = (keyType << 16) | Int(flags)
            guard let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )?.cgEvent else { return }
            ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            ev.post(tap: .cghidEventTap)
        }
        send(keyDown: true)
        send(keyDown: false)
    }
}
