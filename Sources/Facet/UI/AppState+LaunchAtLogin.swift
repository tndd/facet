import Foundation
import ServiceManagement

/// ログイン時起動の登録と解除。
extension AppState {
    func setLaunchAtLogin(_ enabled: Bool) {
        var failure: Error?
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            failure = error
            NSLog("ログイン時起動の%@に失敗: %@", enabled ? "登録" : "解除", String(describing: error))
        }
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        launchAtLoginIssue = LaunchAtLoginIssue(enabling: enabled, status: status, error: failure)
    }

    /// システム設定側で許可・無効化された場合に表示を合わせる。
    func refreshLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        if launchAtLoginIssue?.isResolved(by: status) == true { launchAtLoginIssue = nil }
    }
}
