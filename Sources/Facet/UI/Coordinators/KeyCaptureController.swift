import AppKit

/// キー割当のキーレコーダー。Staging はイベントタップを持たないためローカル監視を使う。
@MainActor
final class KeyCaptureController {
    private let inputEngine: InputEngine
    private let isStaging: Bool
    private var localMonitor: Any?

    init(inputEngine: InputEngine, isStaging: Bool) {
        self.inputEngine = inputEngine
        self.isStaging = isStaging
    }

    func start(onCapture: @escaping @MainActor (UInt16) -> Void) {
        cancel()
        guard isStaging else {
            inputEngine.beginKeyCapture { code in onCapture(code) }
            return
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let code = event.keyCode
            MainActor.assumeIsolated {
                onCapture(code)
                self.cancel()
            }
            return nil
        }
    }

    func cancel() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        inputEngine.cancelKeyCapture()
    }
}
