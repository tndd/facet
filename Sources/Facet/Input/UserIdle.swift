import CoreGraphics

/// 60秒以上、キーボードやマウスの操作がない状態。定期処理の間隔を延ばす判断に使う。
enum UserIdle {
    static var isIdle: Bool {
        // kCGAnyInputEventType (~0 / UInt32.max) tracks elapsed time since any keyboard/mouse/tablet input;
        // `.null` (0) is never updated by user input and stays permanently idle.
        let anyInput = CGEventType(rawValue: UInt32.max) ?? .null
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) >= 60.0
    }
}
