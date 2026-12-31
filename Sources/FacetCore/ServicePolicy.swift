public struct ConfigChanges {
    public let input, launcher, forceTouch, menuBar: Bool

    public init(_ oldCfg: AppConfig, _ newCfg: AppConfig) {
        input = oldCfg.windowControl != newCfg.windowControl
            || oldCfg.eikana != newCfg.eikana
            || oldCfg.scroll != newCfg.scroll
            || oldCfg.keyBindings != newCfg.keyBindings
            || oldCfg.remapTopRowWithoutFn != newCfg.remapTopRowWithoutFn
            || oldCfg.launcher.enabled != newCfg.launcher.enabled
            || oldCfg.launcher.hotkey != newCfg.launcher.hotkey
            || oldCfg.launcher.clipboardEnabled != newCfg.launcher.clipboardEnabled
            || oldCfg.launcher.clipboardHotkey != newCfg.launcher.clipboardHotkey
        launcher = oldCfg.launcher != newCfg.launcher
        forceTouch = oldCfg.forceTouch != newCfg.forceTouch
        menuBar = oldCfg.menuBarMode != newCfg.menuBarMode
    }
}

public struct ServicePolicy {
    public enum Event: Sendable { case screenOff, screenOn, sleeping, awake }
    public enum Transition { case pause, resume, unchanged }
    private var screenOff = false
    private var sleeping = false
    public var paused: Bool { screenOff || sleeping }
    public init() {}

    public mutating func handle(_ event: Event) -> Transition {
        let wasPaused = paused
        switch event {
        case .screenOff: screenOff = true
        case .screenOn: screenOff = false
        case .sleeping: sleeping = true
        case .awake: sleeping = false
        }
        guard wasPaused != paused else { return .unchanged }
        return paused ? .pause : .resume
    }

    public func cadence(live: Bool, expanded: Bool, battery: Bool, idle: Bool = false) -> (seconds: Double, tolerance: Double)? {
        guard !paused else { return nil }
        if live { return (2, 0.4) }
        if expanded && !idle { return (5, 1) }
        if battery { return (10, 2) }
        if expanded { return (30, 5) }
        return (300, 30)
    }
}
