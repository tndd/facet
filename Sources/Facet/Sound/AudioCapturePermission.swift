import Foundation

/// 「システムオーディオ録音」の許可。
///
/// 許可がないままタップすると、元の音が消えて無音になる。状態を調べる公開 API がないため、
/// TCC の非公開関数を使い、確認できない場合はタップしない。
enum AudioCapturePermission {
    enum Status { case authorized, denied, undetermined, unavailable }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let framework = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let framework, let pointer = dlsym(framework, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    static var status: Status {
        guard #available(macOS 14.2, *), let preflight = symbol("TCCAccessPreflight", as: Preflight.self) else {
            return .unavailable
        }
        switch preflight(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .undetermined
        }
    }

    @MainActor
    static func request(completion: @escaping @MainActor () -> Void) {
        guard let request = symbol("TCCAccessRequest", as: Request.self) else { return completion() }
        request(service, nil) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { completion() } }
        }
    }
}
