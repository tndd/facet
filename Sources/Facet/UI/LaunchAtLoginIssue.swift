import ServiceManagement

struct LaunchAtLoginIssue: Equatable {
    let enabling: Bool
    let needsApproval: Bool
    let message: String

    /// 要求どおりの状態になっていれば nil。
    init?(enabling: Bool, status: SMAppService.Status, error: Error?) {
        let done = enabling ? status == .enabled : status != .enabled && status != .requiresApproval
        if done { return nil }
        self.enabling = enabling
        needsApproval = status == .requiresApproval
        if needsApproval {
            message = "システム設定の「ログイン項目」で Facet を許可してください。"
        } else {
            let reason = error?.localizedDescription ?? "登録状態が切り替わりませんでした。"
            message = "\(enabling ? "登録" : "解除")できませんでした: \(reason)"
        }
    }

    func isResolved(by status: SMAppService.Status) -> Bool {
        enabling ? status == .enabled : status != .enabled && status != .requiresApproval
    }
}
