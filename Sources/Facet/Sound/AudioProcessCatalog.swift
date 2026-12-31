import AppKit
import CoreAudio
import Darwin
import FacetCore

/// 音声を扱うプロセスを、利用者が見分けられるアプリの単位にまとめる。
@MainActor
final class AudioProcessCatalog {
    struct Identity {
        let id: String
        let name: String
        /// .app を持たない常駐プロセスは nil。一覧には出さない。
        let bundlePath: String?
    }

    struct Process {
        let objectID: AudioObjectID
        let identity: Identity
        let isRunningOutput: Bool
    }

    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t
    private static let responsiblePID: ResponsiblePID? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: ResponsiblePID.self) }

    private var cache: [pid_t: Identity] = [:]

    @available(macOS 14.2, *)
    func processes() -> [Process] {
        let own = getpid()
        var alive: Set<pid_t> = []
        let result: [Process] = AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyProcessObjectList).compactMap { object in
            guard let pid = AudioHAL.read(object, kAudioProcessPropertyPID, default: pid_t(0)), pid > 0, pid != own,
                  let identity = identity(of: pid) else { return nil }
            alive.insert(pid)
            let running = AudioHAL.read(object, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) ?? 0
            return Process(objectID: object, identity: identity, isRunningOutput: running != 0)
        }
        cache = cache.filter { alive.contains($0.key) }
        return result
    }

    private func identity(of pid: pid_t) -> Identity? {
        if let cached = cache[pid] { return cached }
        guard let path = Self.path(of: pid) else { return nil }
        var bundlePath = AudioAppIdentity.outermostAppBundlePath(path)
        // Safari の WebKit プロセスなどは .app の外にあるため、責任元のアプリをたどる。
        if bundlePath == nil, let responsible = Self.responsiblePID?(pid), responsible > 0, responsible != pid {
            bundlePath = Self.path(of: responsible).flatMap(AudioAppIdentity.outermostAppBundlePath)
            if bundlePath == Bundle.main.bundlePath { bundlePath = nil }
        }
        let identity: Identity
        if let bundlePath {
            let name = FileManager.default.displayName(atPath: bundlePath)
            identity = Identity(id: Bundle(path: bundlePath)?.bundleIdentifier ?? bundlePath,
                                name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
                                bundlePath: bundlePath)
        } else {
            identity = Identity(id: path, name: (path as NSString).lastPathComponent, bundlePath: nil)
        }
        cache[pid] = identity
        return identity
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
