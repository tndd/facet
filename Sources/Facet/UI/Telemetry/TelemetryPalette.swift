import SwiftUI
import AppKit

// MARK: - Approved Natural Hardware Color Palette

enum TelemetryPalette {
    static let eLow    = Color(red: 0.169, green: 0.702, blue: 0.753) // #2BB3C0 Soft Apple Teal
    static let eHigh   = Color(red: 0.055, green: 0.647, blue: 0.914) // #0EA5E9 Bright Sky
    static let pLow    = Color(red: 0.231, green: 0.510, blue: 0.965) // #3B82F6 Apple Blue
    static let pMid    = Color(red: 0.961, green: 0.620, blue: 0.043) // #F59E0B Warm Amber
    static let pHot    = Color(red: 0.937, green: 0.267, blue: 0.267) // #EF4444 Coral Red
    static let gpuLow  = Color(red: 0.388, green: 0.400, blue: 0.945) // #6366F1 Calm Indigo
    static let gpuHigh = Color(red: 0.545, green: 0.361, blue: 0.965) // #8B5CF6 Luminous Violet
    static let pwrLow  = Color(red: 0.133, green: 0.773, blue: 0.545) // #22C58B Mint Emerald
    static let pwrMid  = Color(red: 0.220, green: 0.741, blue: 0.973) // #38BDF8 Sky
    static let pwrHigh = Color(red: 0.961, green: 0.620, blue: 0.043) // #F59E0B Amber
    static let pwrHot  = Color(red: 0.937, green: 0.267, blue: 0.267) // #EF4444 Coral

    static let memApp   = Color(red: 0.878, green: 0.569, blue: 0.271) // #E09145 Warm Muted Amber
    static let memWired = Color(red: 0.612, green: 0.639, blue: 0.686) // #9CA3AF Pewter Gray
    static let memComp  = Color(red: 0.376, green: 0.647, blue: 0.980) // #60A5FA Soft Sky

    // Shared AppKit counterparts for DashboardPopoverView so color tokens stay in sync
    static let nsCpuTint = NSColor(calibratedRed: 0.169, green: 0.702, blue: 0.753, alpha: 1.0)
    static let nsGpuTint = NSColor(calibratedRed: 0.388, green: 0.400, blue: 0.945, alpha: 1.0)
    static let nsMemTint = NSColor(calibratedRed: 0.878, green: 0.569, blue: 0.271, alpha: 1.0)

    static let appSeries: [Color] = [
        Color(red: 0.231, green: 0.510, blue: 0.965), // #3B82F6
        Color(red: 0.169, green: 0.702, blue: 0.753), // #2BB3C0
        Color(red: 0.878, green: 0.569, blue: 0.271), // #E09145
        Color(red: 0.392, green: 0.455, blue: 0.545)  // #64748B
    ]

    static func colorForEfficiency(_ pct01: Double) -> Color {
        pct01 > 0.60 ? eHigh : eLow
    }

    static func colorForPerformance(_ pct01: Double) -> Color {
        if pct01 > 0.75 { return pHot }
        if pct01 > 0.45 { return pMid }
        return pLow
    }

    static func colorForGPU(_ pct01: Double) -> Color {
        pct01 > 0.55 ? gpuHigh : gpuLow
    }

    static func colorForPowerWatts(_ watts: Double) -> Color {
        if watts > 15.0 { return pwrHot }
        if watts > 10.0 { return pwrHigh }
        if watts > 6.0  { return pwrMid }
        return pwrLow
    }
}

// MARK: - Cached App Icon Lookup (zero disk thrashing on 2s redraws)

@MainActor
final class DashboardIconCache {
    static let shared = DashboardIconCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 96
        return c
    }()
    private var missingPaths: [String: TimeInterval] = [:]
    private static let negativeTTL: TimeInterval = 60.0

    func icon(forAppPath path: String?) -> NSImage? {
        guard let path, !path.isEmpty else { return nil }
        let key = path as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let now = ProcessInfo.processInfo.systemUptime
        if let missedAt = missingPaths[path], (now - missedAt) < Self.negativeTTL {
            return nil
        }

        guard FileManager.default.fileExists(atPath: path) else {
            if missingPaths.count >= 64 { missingPaths.removeAll() }
            missingPaths[path] = now
            return nil
        }
        missingPaths.removeValue(forKey: path)

        let raw = NSWorkspace.shared.icon(forFile: path)
        // Truly rasterize to a compact 22pt (@2x = 44px) bitmap so 512/1024px .icns reps are not pinned in memory.
        let thumb = Self.rasterizeThumbnail(raw, pointSize: 22)
        cache.setObject(thumb, forKey: key)
        return thumb
    }

    private static func rasterizeThumbnail(_ raw: NSImage, pointSize: CGFloat) -> NSImage {
        let pixels = Int((pointSize * 2).rounded())
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = raw.copy() as? NSImage ?? raw
            fallback.size = NSSize(width: pointSize, height: pointSize)
            return fallback
        }
        rep.size = NSSize(width: pointSize, height: pointSize)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            raw.draw(
                in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
                from: .zero,
                operation: .copy,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        let thumb = NSImage(size: NSSize(width: pointSize, height: pointSize))
        thumb.addRepresentation(rep)
        return thumb
    }
}
