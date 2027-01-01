import Foundation

/// One app or background process that consumed energy while the display was off / sleeping.
public struct IdleCulpritItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let bundleID: String?
    public let displayName: String
    public let appPath: String?
    public let energyJoules: Double
    public let sharePercent: Double
    public let cpuSeconds: Double
    public let gpuJoules: Double
    public let idleWakeups: Double
    public let tag: String?

    public init(
        id: String,
        bundleID: String?,
        displayName: String,
        appPath: String?,
        energyJoules: Double,
        sharePercent: Double,
        cpuSeconds: Double,
        gpuJoules: Double,
        idleWakeups: Double,
        tag: String? = nil
    ) {
        self.id = id
        self.bundleID = bundleID
        self.displayName = displayName
        self.appPath = appPath
        self.energyJoules = energyJoules
        self.sharePercent = sharePercent
        self.cpuSeconds = cpuSeconds
        self.gpuJoules = gpuJoules
        self.idleWakeups = idleWakeups
        self.tag = tag
    }
}

/// One display-off / sleep stretch on battery (>= 30 min) with its battery drop and top culprits.
public struct IdleStretch: Identifiable, Equatable, Sendable {
    public let id: String
    public let start: Date
    public let end: Date
    public let startPercent: Int?
    public let endPercent: Int?
    public let totalEnergyJoules: Double
    public let topCulprits: [IdleCulpritItem]
    public let sustainedDrop: Bool

    public init(
        start: Date,
        end: Date,
        startPercent: Int?,
        endPercent: Int?,
        totalEnergyJoules: Double,
        topCulprits: [IdleCulpritItem],
        sustainedDrop: Bool = false
    ) {
        self.id = "\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))"
        self.start = start
        self.end = end
        self.startPercent = startPercent
        self.endPercent = endPercent
        self.totalEnergyJoules = totalEnergyJoules
        self.topCulprits = topCulprits
        self.sustainedDrop = sustainedDrop
    }

    public var durationHours: Double {
        max(0, end.timeIntervalSince(start) / 3600.0)
    }

    public var drainPercent: Int? {
        guard let s = startPercent, let e = endPercent else { return nil }
        return max(0, s - e)
    }

    public var drainPerHour: Double? {
        guard let d = drainPercent, durationHours > 0 else { return nil }
        return Double(d) / durationHours
    }

    public var energyPerHour: Double {
        durationHours > 0 ? totalEnergyJoules / durationHours : 0
    }

    public var uncertainDrop: Bool {
        guard let rate = drainPerHour, let drop = drainPercent else { return true }
        return rate > 1.2 && !DrainEvidence.elevated(hours: durationHours, drop: Double(drop), sustained: sustainedDrop)
    }

    public var isAnomalous: Bool {
        if let rate = drainPerHour, rate > 1.2, !uncertainDrop { return true }
        return totalEnergyJoules >= 80.0 || (durationHours >= 0.5 && energyPerHour >= 35.0)
    }
}

/// Automatic Powerlog-derived idle/sleep health report for the past window.
public struct IdleDrainReport: Equatable, Sendable {
    public let windowHours: Double
    /// Battery display-off stretches (>= 30 min), newest first.
    public let stretches: [IdleStretch]
    /// Aggregated culprits across battery display-off stretches in the window, sorted by energy.
    public let culprits: [IdleCulpritItem]
    public let totalIdleHours: Double
    public let totalIdleEnergyJoules: Double

    public init(
        windowHours: Double = 24.0,
        stretches: [IdleStretch] = [],
        culprits: [IdleCulpritItem] = [],
        totalIdleHours: Double = 0,
        totalIdleEnergyJoules: Double = 0
    ) {
        self.windowHours = windowHours
        self.stretches = stretches
        self.culprits = culprits
        self.totalIdleHours = totalIdleHours
        self.totalIdleEnergyJoules = totalIdleEnergyJoules
    }

    public var hasAnomaly: Bool {
        stretches.contains(where: \.isAnomalous)
            || culprits.contains(where: { $0.energyJoules >= 40.0 || $0.cpuSeconds >= 60.0 })
    }

    /// Longest battery idle stretch for calm summary display.
    public var longestStretch: IdleStretch? {
        stretches.max(by: { $0.durationHours < $1.durationHours })
    }

    /// Most concerning stretch (largest drain, breaking ties by highest idle energy).
    public var worstStretch: IdleStretch? {
        stretches.max { a, b in
            let ad = a.drainPercent ?? -1
            let bd = b.drainPercent ?? -1
            if ad != bd { return ad < bd }
            return a.totalEnergyJoules < b.totalEnergyJoules
        }
    }
}

public enum DrainEvidence {
    /// 短い区間では単発の残量補正と継続的な低下を区別する。
    public static func sustained(_ points: [(time: Double, level: Double)]) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        let drop = first.level - last.level
        guard drop > 0 else { return false }
        return points.contains {
            $0.time - first.time >= 300 && last.time - $0.time >= 300 &&
                first.level - $0.level >= drop * 0.2 && $0.level - last.level >= drop * 0.2
        }
    }

    public static func elevated(hours: Double, drop: Double, sustained: Bool, resolution: Double = 1) -> Bool {
        guard hours >= 0.5, hours >= 2 || sustained else { return false }
        return drop - resolution > 1.2 * hours
    }
}
