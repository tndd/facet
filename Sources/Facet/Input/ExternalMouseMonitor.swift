import Foundation
import IOKit
import IOKit.hid

/// 外付けマウスの有無を IOKit の接続・切断通知だけで追う（ポーリングなし、追加の権限も不要）。
/// 本体内蔵のトラックパッドもマウスとして見えるため、`Built-In` の機器は数えない。
final class ExternalMouseMonitor {
    private(set) var isConnected = false
    var onChange: ((Bool) -> Void)?

    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var mice: Set<UInt64> = []

    deinit { stop() }

    /// 監視を始める。通知を受け取れない環境では、機能を失わないよう接続中として扱う。
    func start() {
        guard port == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            isConnected = true
            return
        }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let added = observe(kIOFirstMatchNotification, port: port, context: context) { context, iterator in
            guard let context else { return }
            Unmanaged<ExternalMouseMonitor>.fromOpaque(context).takeUnretainedValue().drain(iterator, connected: true)
        }
        let removed = observe(kIOTerminatedNotification, port: port, context: context) { context, iterator in
            guard let context else { return }
            Unmanaged<ExternalMouseMonitor>.fromOpaque(context).takeUnretainedValue().drain(iterator, connected: false)
        }
        guard let added, let removed else {
            stop()
            isConnected = true
            return
        }
        // 最初に読み切ることで、接続済みの機器を数えると同時に以後の通知が有効になる。
        drain(removed, connected: false)
        drain(added, connected: true)
    }

    func stop() {
        iterators.forEach { IOObjectRelease($0) }
        iterators.removeAll()
        if let port { IONotificationPortDestroy(port) }
        port = nil
        mice.removeAll()
        isConnected = false
    }

    private func observe(_ type: String, port: IONotificationPortRef, context: UnsafeMutableRawPointer,
                         callback: @escaping IOServiceMatchingCallback) -> io_iterator_t? {
        guard let matching = IOServiceMatching(kIOHIDDeviceKey) as NSMutableDictionary? else { return nil }
        // 複数の用途を持つ受信機なども拾えるよう、主用途ではなく用途の一覧と照合する。
        matching[kIOHIDDeviceUsagePageKey] = kHIDPage_GenericDesktop
        matching[kIOHIDDeviceUsageKey] = kHIDUsage_GD_Mouse
        var iterator: io_iterator_t = 0
        guard IOServiceAddMatchingNotification(port, type, matching, callback, context, &iterator) == KERN_SUCCESS else {
            return nil
        }
        iterators.append(iterator)
        return iterator
    }

    private func drain(_ iterator: io_iterator_t, connected: Bool) {
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(device, &id) == KERN_SUCCESS else { continue }
            if !connected {
                mice.remove(id)
            } else if !Self.isBuiltIn(device) {
                mice.insert(id)
            }
        }
        guard isConnected != !mice.isEmpty else { return }
        isConnected = !mice.isEmpty
        onChange?(isConnected)
    }

    private static func isBuiltIn(_ device: io_object_t) -> Bool {
        let value = IORegistryEntryCreateCFProperty(device, kIOHIDBuiltInKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? NSNumber)?.boolValue ?? false
    }
}
