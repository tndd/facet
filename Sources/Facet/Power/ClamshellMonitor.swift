import Foundation
import IOKit.pwr_mgt

/// Event-driven clamshell (lid open/close) observer using `IOPMrootDomain` IORegistry notifications.
/// Eliminates high-frequency polling when Anti-Sleep protection is enabled.
@MainActor
final class ClamshellMonitor {
    private final class Registration {
        var notifyPort: IONotificationPortRef?
        var notification: io_object_t = 0

        func invalidate() {
            if notification != 0 {
                IOObjectRelease(notification)
                notification = 0
            }
            if let port = notifyPort {
                IONotificationPortDestroy(port)
                notifyPort = nil
            }
        }

        deinit {
            invalidate()
        }
    }

    private var registration: Registration?
    private var lastClosed: Bool?
    private var onChange: ((Bool) -> Void)?

    func start(onChange: @escaping (Bool) -> Void) {
        stop()
        self.onChange = onChange
        self.lastClosed = SystemPower.readRootDomainBool("AppleClamshellState")

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        let reg = Registration()
        reg.notifyPort = port
        registration = reg
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceInterestCallback = { refcon, service, _, _ in
            guard let refcon else { return }
            MainActor.assumeIsolated {
                let monitor = Unmanaged<ClamshellMonitor>.fromOpaque(refcon).takeUnretainedValue()
                let closed = IORegistryEntryCreateCFProperty(
                    service,
                    "AppleClamshellState" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue() as? Bool
                guard let closed, closed != monitor.lastClosed else { return }
                monitor.lastClosed = closed
                monitor.onChange?(closed)
            }
        }
        let kr = IOServiceAddInterestNotification(port, service, kIOGeneralInterest, callback, refcon, &reg.notification)
        if kr != KERN_SUCCESS {
            stop()
        }
    }

    func stop() {
        registration?.invalidate()
        registration = nil
        onChange = nil
        lastClosed = nil
    }
}
