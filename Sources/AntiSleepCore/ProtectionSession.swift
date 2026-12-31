import Foundation

public protocol PowerBackend: AnyObject {
    func acquireIdleAssertion() -> Bool
    func releaseIdleAssertion() -> Bool
    func conflictingAppIsRunning() -> Bool
    func readSleepDisabled() -> Bool?
    func armRecovery(restoring original: Bool) -> Bool
    func disarmRecovery() -> Bool
    func setSleepDisabled(_ disabled: Bool) -> Bool
    func lidIsClosed() -> Bool?
    func turnDisplaysOff() -> Bool
}

public struct ProtectionStatus: Equatable, Sendable {
    public let idleProtected: Bool
    public let lidProtected: Bool
    public let detail: String

    public init(idleProtected: Bool, lidProtected: Bool, detail: String) {
        self.idleProtected = idleProtected
        self.lidProtected = lidProtected
        self.detail = detail
    }
}

public final class ProtectionSession {
    private let backend: PowerBackend
    private var original: Bool?
    private var recoveryArmed = false
    private var changedSetting = false
    private var displaysOffForCurrentClosure = false

    public init(backend: PowerBackend) { self.backend = backend }

    public func reconcile() -> ProtectionStatus {
        let idle = backend.acquireIdleAssertion()
        guard !backend.conflictingAppIsRunning() else {
            return status(idle, false, "旧版Capsomniaが起動中のためふた閉じ保護が競合します。")
        }
        guard let actual = backend.readSleepDisabled() else {
            return status(idle, false, "スリープ設定を確認できません（無操作スリープ防止のみ動作中）。")
        }
        if original == nil { original = actual }
        recoveryArmed = backend.armRecovery(restoring: original!)
        guard recoveryArmed else {
            return status(idle, false, "無操作スリープを防止中（ふた閉じ保護を使うにはヘルパー設定が必要です）。")
        }
        if !actual {
            changedSetting = true
            guard backend.setSleepDisabled(true) else {
                return status(idle, false, "ふた閉じ保護の適用に失敗しました。ヘルパー設定を確認してください。")
            }
            guard backend.readSleepDisabled() == true else {
                return status(idle, false, "ふた閉じ保護が解除されています。再試行しています。")
            }
        }
        guard idle else {
            return status(false, true, "無操作スリープ防止の登録に失敗しました。再試行しています。")
        }
        guard let closed = backend.lidIsClosed() else {
            return status(true, true, "本体を保護中（無操作・ふた閉じスリープ防止）。")
        }
        if closed {
            if !displaysOffForCurrentClosure {
                displaysOffForCurrentClosure = backend.turnDisplaysOff()
            }
        } else {
            displaysOffForCurrentClosure = false
        }
        return status(true, true, "無操作・ふた閉じスリープを防止中（画面消灯は許可）。")
    }

    public func stop() -> Bool {
        var sleepRestored = true
        if changedSetting, let original {
            if backend.readSleepDisabled() != original {
                _ = backend.setSleepDisabled(original)
                sleepRestored = (backend.readSleepDisabled() == original)
            }
            if sleepRestored {
                changedSetting = false
            }
        }
        // Always release the idle assertion even if SleepDisabled restoration failed.
        let releasedIdle = backend.releaseIdleAssertion()
        // Keep the recovery monitor armed if SleepDisabled could not be restored yet so a crash still restores `original`.
        guard sleepRestored else { return false }
        let disarmed = backend.disarmRecovery()
        return releasedIdle && disarmed
    }

    private func status(_ idle: Bool, _ lid: Bool, _ detail: String) -> ProtectionStatus {
        ProtectionStatus(idleProtected: idle, lidProtected: lid, detail: detail)
    }
}

public enum SleepSettingParser {
    public static func parse(_ text: String) -> Bool? {
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count == 2, fields[0] == "SleepDisabled" {
                if fields[1] == "1" { return true }
                if fields[1] == "0" { return false }
            }
        }
        return nil
    }
}
