import FacetCore
import Foundation

/// 設定の変更をまとめて保存する。続けて変わる間は待ち、最後の値だけを書く。
@MainActor
final class ConfigAutosaver {
    private let defaults: UserDefaults
    private var latest: AppConfig?
    private var work: DispatchWorkItem?

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func schedule(_ config: AppConfig) {
        latest = config
        work?.cancel()
        let next = DispatchWorkItem { [weak self] in self?.flush() }
        work = next
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: next)
    }

    /// 待っている変更があれば、すぐに保存する。
    func flush() {
        work?.cancel()
        work = nil
        guard let config = latest else { return }
        latest = nil
        ConfigStore.save(config, to: defaults)
    }
}
