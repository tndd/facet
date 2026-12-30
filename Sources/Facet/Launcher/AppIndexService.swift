import AppKit
import Foundation
import FacetCore

struct IndexedApp: Identifiable, Sendable {
    let id: String          // "app:<path>" or "pref:<bundleID>"
    let name: String        // Raw English/filesystem name without .app
    let localizedName: String
    let path: String
    let subtitle: String
    let kind: Kind
    let keywords: [String]
    var origin = "アプリ索引"

    enum Kind: Sendable {
        case application
        case systemSetting(urlString: String)
    }

    var searchCandidates: [String] {
        var list = [localizedName]
        if name != localizedName { list.append(name) }
        list.append(contentsOf: keywords)
        return list
    }
}

/// Zero-idle-cost application & System Settings indexer.
/// Uses a one-time shallow scan + kernel kqueue (O_EVTONLY) watchers on /Applications & ~/Applications
/// so idle CPU usage and timer wakeups are literally 0.
final class AppIndexService {
    private let roots: [String]
    private let rescanDelay: TimeInterval
    init(roots: [String] = LauncherAppDiscovery.roots, rescanDelay: TimeInterval = 1.2) {
        self.rescanDelay = rescanDelay
        self.roots = roots
    }

    private let lock = NSLock()
    private var items: [IndexedApp] = []
    private var includeSystemSettings: Bool = true
    private let scanQueue = DispatchQueue(label: "facet.launcher.appindex", qos: .utility)
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var rescanWorkItem: DispatchWorkItem?
    private static let cachedSystemSettingsPanes: [IndexedApp] = scanSystemSettingsPanes()
    private let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    deinit {
        rescanWorkItem?.cancel()
        for source in watchers {
            source.cancel()
        }
        watchers.removeAll()
    }

    var onIndexUpdated: ((Int) -> Void)?

    func snapshot() -> [IndexedApp] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    func start(includeSystemSettings: Bool) {
        scanQueue.async { [weak self] in
            guard let self else { return }
            self.includeSystemSettings = includeSystemSettings
            self.scheduleRescanOnQueue(delay: 0)
        }
    }

    func update(includeSystemSettings: Bool) {
        scanQueue.async { [weak self] in
            guard let self else { return }
            guard self.includeSystemSettings != includeSystemSettings else { return }
            self.includeSystemSettings = includeSystemSettings
            self.scheduleRescanOnQueue(delay: 0.05)
        }
    }

    func stop() {
        scanQueue.async { [weak self] in
            guard let self else { return }
            self.rescanWorkItem?.cancel()
            self.rescanWorkItem = nil
            for source in self.watchers {
                source.cancel()
            }
            self.watchers.removeAll()
        }
        iconCache.removeAllObjects()
    }

    /// Lazily fetches and caches a truly rasterized 32x32pt (@2x) bitmap thumbnail so 512/1024px `.icns`
    /// representations are never retained in memory.
    func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        let raw = NSWorkspace.shared.icon(forFile: path)
        let thumb = Self.rasterizeThumbnail(raw, pointSize: 32)
        iconCache.setObject(thumb, forKey: key)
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

    // MARK: - kqueue Directory Watchers (0% idle CPU)

    private func setupDirectoryWatchersOnQueue() {
        watchers.forEach { $0.cancel() }
        watchers.removeAll()
        let watchedDirs = LauncherAppDiscovery.watchDirectories(in: roots)

        for dir in watchedDirs {
            let fd = open(dir, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete],
                queue: scanQueue
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.scheduleRescanOnQueue(delay: self.rescanDelay)
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            watchers.append(source)
        }
    }

    private func scheduleRescanOnQueue(delay: TimeInterval) {
        rescanWorkItem?.cancel()
        let includeSettings = includeSystemSettings
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.setupDirectoryWatchersOnQueue()
            let scanned = self.scanAll(includeSystemSettings: includeSettings)
            self.lock.lock()
            self.items = scanned
            self.lock.unlock()
            let count = scanned.count
            DispatchQueue.main.async {
                self.onIndexUpdated?(count)
            }
        }
        rescanWorkItem = work
        if delay <= 0 {
            scanQueue.async(execute: work)
        } else {
            scanQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    // MARK: - Shallow Native Scan (~25-75ms off main thread)

    private func scanAll(includeSystemSettings: Bool) -> [IndexedApp] {
        let fm = FileManager.default
        var results: [IndexedApp] = []
        var seenPaths = Set<String>()

        func appendApp(at url: URL) {
            let path = url.path
            guard seenPaths.insert(path).inserted else { return }
            let rawName = url.deletingPathExtension().lastPathComponent
            let localizedRaw = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? rawName
            let localized = localizedRaw.hasSuffix(".app")
                ? String(localizedRaw.dropLast(4))
                : localizedRaw
            let displayDir = LauncherPathUtilities.abbreviatePath(url.deletingLastPathComponent().path)
            results.append(
                IndexedApp(
                    id: "app:\(path)",
                    name: rawName,
                    localizedName: localized,
                    path: path,
                    subtitle: displayDir,
                    kind: .application,
                    keywords: []
                )
            )
        }

        // Include Finder explicitly
        let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        if fm.fileExists(atPath: finderURL.path) {
            appendApp(at: finderURL)
        }

        for url in LauncherAppDiscovery.applications(in: roots) {
            appendApp(at: url)
        }

        if includeSystemSettings {
            results.append(contentsOf: Self.cachedSystemSettingsPanes)
        }

        results.sort { $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending }
        return results
    }

    private static func scanSystemSettingsPanes() -> [IndexedApp] {
        let extDir = "/System/Library/ExtensionKit/Extensions"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: extDir) else {
            return []
        }

        let settingsAppPath = "/System/Applications/System Settings.app"
        var panes: [IndexedApp] = []
        var seenBundleIDs = Set<String>()

        for name in names where name.hasSuffix(".appex") {
            let fullPath = "\(extDir)/\(name)"
            let bundle = Bundle(path: fullPath)
            guard let info = bundle?.infoDictionary,
                  let exAttrs = info["EXAppExtensionAttributes"] as? [String: Any],
                  let point = exAttrs["EXExtensionPointIdentifier"] as? String,
                  point.localizedCaseInsensitiveContains("settings"),
                  let bundleID = bundle?.bundleIdentifier,
                  seenBundleIDs.insert(bundleID).inserted else {
                continue
            }

            let localized = (bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                ?? (bundle?.localizedInfoDictionary?["CFBundleName"] as? String)
                ?? (info["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleName"] as? String)
                ?? ""
            let english = (info["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleName"] as? String)
                ?? localized
            let cleanedLoc = localized.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedLoc.isEmpty, cleanedLoc.count <= 40 else { continue }
            // Skip internal non-UI or helper extensions whose name looks like a raw class/bundle name
            if cleanedLoc.contains("Extension") || cleanedLoc.contains("SettingsExt") { continue }

            panes.append(
                IndexedApp(
                    id: "pref:\(bundleID)",
                    name: english,
                    localizedName: cleanedLoc,
                    path: settingsAppPath,
                    subtitle: "システム設定",
                    kind: .systemSetting(urlString: "x-apple.systempreferences:\(bundleID)"),
                    keywords: ["設定", "settings", "preferences", english]
                )
            )
        }
        return panes
    }
}
