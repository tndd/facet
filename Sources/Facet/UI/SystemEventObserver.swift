import AppKit
import FacetCore

/// macOS の通知（画面とスリープ、アプリの起動と終了、ディスプレイ構成、アクセシビリティの許可）を受け取る。
@MainActor
final class SystemEventObserver {
    private var registrations: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    func observePower(_ handler: @escaping @MainActor (ServicePolicy.Event) -> Void) {
        let events: [(Notification.Name, ServicePolicy.Event)] = [
            (NSWorkspace.screensDidSleepNotification, .screenOff),
            (NSWorkspace.screensDidWakeNotification, .screenOn),
            (NSWorkspace.willSleepNotification, .sleeping),
            (NSWorkspace.didWakeNotification, .awake)
        ]
        for (name, event) in events {
            observe(name, in: NSWorkspace.shared.notificationCenter) { handler(event) }
        }
    }

    func observeAppLaunchAndQuit(_ handler: @escaping @MainActor () -> Void) {
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observe(name, in: NSWorkspace.shared.notificationCenter, handler)
        }
    }

    func observeScreenChange(_ handler: @escaping @MainActor () -> Void) {
        observe(NSApplication.didChangeScreenParametersNotification, in: .default, handler)
    }

    /// 許可の取り消しはポーリングしていないため、TCC の変更通知で確認し直す。反映は通知より少し遅れる。
    func observeAccessibilityChange(_ handler: @escaping @MainActor () -> Void) {
        observe(Notification.Name("com.apple.accessibility.api"), in: DistributedNotificationCenter.default()) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { handler() }
            }
        }
    }

    func stop() {
        for registration in registrations {
            registration.center.removeObserver(registration.token)
        }
        registrations.removeAll()
    }

    private func observe(_ name: Notification.Name, in center: NotificationCenter, _ handler: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
        registrations.append((center, token))
    }
}
