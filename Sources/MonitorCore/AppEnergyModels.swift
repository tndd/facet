import Foundation

public struct AppEnergyItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let bundleID: String
    public let displayName: String
    public let appPath: String?
    public let energyJoules: Double
    public let sharePercent: Double
    public let cpuSeconds: Double
    public let gpuJoules: Double
    /// Actual screen-on foreground duration (seconds) derived from FrontmostApp × Backlight=1.
    public let foregroundSeconds: Double
    /// Energy consumed while the display was off / sleeping (Joules).
    public let idleEnergyJoules: Double
    /// CPU execution time while the display was off / sleeping (seconds).
    public let idleCpuSeconds: Double
    /// Platform idle wakeups recorded while the display was off / sleeping.
    public let idleWakeups: Double
    public let tag: String?

    public init(
        id: String,
        bundleID: String,
        displayName: String,
        appPath: String?,
        energyJoules: Double,
        sharePercent: Double,
        cpuSeconds: Double,
        gpuJoules: Double,
        foregroundSeconds: Double = 0,
        idleEnergyJoules: Double = 0,
        idleCpuSeconds: Double = 0,
        idleWakeups: Double = 0,
        tag: String?
    ) {
        self.id = id
        self.bundleID = bundleID
        self.displayName = displayName
        self.appPath = appPath
        self.energyJoules = energyJoules
        self.sharePercent = sharePercent
        self.cpuSeconds = cpuSeconds
        self.gpuJoules = gpuJoules
        self.foregroundSeconds = foregroundSeconds
        self.idleEnergyJoules = idleEnergyJoules
        self.idleCpuSeconds = idleCpuSeconds
        self.idleWakeups = idleWakeups
        self.tag = tag
    }

    /// True when the app consumed meaningful energy while the display was off / sleeping.
    public var hasNotableIdleActivity: Bool {
        idleEnergyJoules >= 20.0 || idleCpuSeconds >= 30.0
    }
}

/// Foreground power intensity (average Watts while actively used on screen) for comparing app/browser efficiency.
public struct AppPowerRateItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let bundleID: String
    public let displayName: String
    public let appPath: String?
    public let foregroundSeconds: Double
    public let foregroundEnergyJoules: Double
    public let foregroundCpuSeconds: Double
    public let foregroundGpuJoules: Double
    public let isBrowser: Bool

    public init(
        id: String,
        bundleID: String,
        displayName: String,
        appPath: String?,
        foregroundSeconds: Double,
        foregroundEnergyJoules: Double,
        foregroundCpuSeconds: Double,
        foregroundGpuJoules: Double,
        isBrowser: Bool
    ) {
        self.id = id
        self.bundleID = bundleID
        self.displayName = displayName
        self.appPath = appPath
        self.foregroundSeconds = foregroundSeconds
        self.foregroundEnergyJoules = foregroundEnergyJoules
        self.foregroundCpuSeconds = foregroundCpuSeconds
        self.foregroundGpuJoules = foregroundGpuJoules
        self.isBrowser = isBrowser
    }

    /// Average SoC compute power draw (W = J/s = Wh/h) while actively in foreground.
    public var watts: Double {
        foregroundSeconds > 0 ? (foregroundEnergyJoules / foregroundSeconds) : 0
    }

    /// Average single-core-equivalent CPU load % while in foreground.
    public var cpuLoadPercent: Double {
        foregroundSeconds > 0 ? (foregroundCpuSeconds / foregroundSeconds) * 100.0 : 0
    }

    /// Estimated battery percentage drained per hour of active use attributable to this app's compute draw.
    public func batteryPercentPerHour(capacityWh: Double?) -> Double? {
        guard let cap = capacityWh, cap > 1.0, watts > 0 else { return nil }
        return (watts / cap) * 100.0
    }

    public var efficiencyBandLabel: String {
        if watts < 0.10 { return "省電力" }
        if watts < 0.25 { return "標準" }
        return "重め"
    }

    public static func isBrowserBundleID(_ bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        let exact: Set<String> = [
            "com.apple.safari",
            "com.apple.safaritechnologypreview",
            "com.google.chrome",
            "com.google.chrome.canary",
            "com.google.chrome.beta",
            "org.chromium.chromium",
            "company.thebrowser.browser",
            "company.thebrowser.dia",
            "dev.arch.browser",
            "app.zen-browser.zen",
            "org.mozilla.firefox",
            "org.mozilla.firefoxdeveloperedition",
            "org.mozilla.nightly",
            "com.brave.browser",
            "com.brave.browser.beta",
            "com.brave.browser.nightly",
            "com.microsoft.edgemac",
            "com.vivaldi.vivaldi",
            "com.operasoftware.opera",
            "com.operasoftware.operagx",
            "com.kagi.kagimacos",
            "com.sigmaos.sigmaos.macos",
            "com.duckduckgo.macos.browser",
            "org.torproject.torbrowser",
            "net.imput.helium"
        ]
        if exact.contains(lower) { return true }
        return lower.contains(".browser") || lower.contains("firefox") || lower.contains("chromium")
    }
}
