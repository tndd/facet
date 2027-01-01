import ApplicationServices
import Foundation

/// 必要な間だけ有効にするイベントタップ1つ分。作成・有効化・後片付けをまとめて受け持つ。
final class EventTapSlot {
    private let lock = NSLock()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var enabled = false

    var isInstalled: Bool {
        lock.withLock { port.map { CFMachPortIsValid($0) } ?? false }
    }

    /// 無効の状態で作る。HID 側に作れない環境では、セッション側で受け取る。
    @discardableResult
    func install(events: [CGEventType], options: CGEventTapOptions,
                 context: UnsafeMutableRawPointer, callback: @escaping CGEventTapCallBack) -> Bool {
        remove()
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        func create(_ location: CGEventTapLocation) -> CFMachPort? {
            CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: options,
                              eventsOfInterest: mask, callback: callback, userInfo: context)
        }
        guard let created = create(.cghidEventTap) ?? create(.cgSessionEventTap) else { return false }
        CGEvent.tapEnable(tap: created, enable: false)
        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        lock.withLock {
            port = created
            source = runLoopSource
            enabled = false
        }
        if let runLoopSource { CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        return true
    }

    /// 変化がなければ何もしない。`force` は、OS 側で止められている可能性があるときに使う。
    func setEnabled(_ enable: Bool, force: Bool = false) {
        lock.lock()
        guard let port, CFMachPortIsValid(port), force || enabled != enable else {
            lock.unlock()
            return
        }
        enabled = enable
        lock.unlock()
        CGEvent.tapEnable(tap: port, enable: enable)
    }

    /// 応答の遅れなどで OS に止められたとき、有効にしておくべきタップだけを戻す。
    func recoverIfDisabled() {
        let target = lock.withLock { enabled ? port : nil }
        if let target { CGEvent.tapEnable(tap: target, enable: true) }
    }

    func remove() {
        let (oldPort, oldSource) = lock.withLock {
            defer { port = nil; source = nil; enabled = false }
            return (port, source)
        }
        if let oldPort {
            CGEvent.tapEnable(tap: oldPort, enable: false)
            CFMachPortInvalidate(oldPort)
        }
        if let oldSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), oldSource, .commonModes) }
    }
}
