import AudioToolbox
import CoreAudio
import Foundation

struct AudioOutputDevice: Identifiable, Equatable {
    let uid: String
    let name: String
    var id: String { uid }
}

/// Core Audio のプロパティ読み書き。
enum AudioHAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let tapUIDPrefix = "dev.tndd.Facet.tap."

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default value: T) -> T? {
        var property = address(selector, scope: scope)
        var result = value
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &result) {
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0)
        }
        return status == noErr ? result : nil
    }

    static func write<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope, value: T) {
        var property = address(selector, scope: scope)
        var value = value
        _ = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(object, &property, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
    }

    static func isSettable(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope) -> Bool {
        var property = address(selector, scope: scope)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(object, &property),
              AudioObjectIsPropertySettable(object, &property, &settable) == noErr else { return false }
        return settable.boolValue
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &result) {
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0)
        }
        guard status == noErr else { return nil }
        return result?.takeRetainedValue() as String?
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var property = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size) == noErr, size > 0 else { return [] }
        var result = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &result) == noErr else { return [] }
        return Array(result.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func processObject(pid: pid_t) -> AudioObjectID? {
        var property = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var result = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &property, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &result)
        return status == noErr && result != kAudioObjectUnknown ? result : nil
    }

    static var defaultOutputDevice: AudioObjectID? {
        let device = read(system, kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(kAudioObjectUnknown))
        return device == kAudioObjectUnknown ? nil : device
    }

    static func uid(of device: AudioObjectID) -> String? { string(device, kAudioDevicePropertyDeviceUID) }

    /// 複数の装置を束ねた装置の中身。普通の装置なら空。
    static func subDeviceUIDs(of device: AudioObjectID) -> Set<String> {
        var property = address(kAudioAggregateDevicePropertyFullSubDeviceList)
        guard AudioObjectHasProperty(device, &property) else { return [] }
        var result: Unmanaged<CFArray>?
        var size = UInt32(MemoryLayout<Unmanaged<CFArray>?>.size)
        let status = withUnsafeMutablePointer(to: &result) {
            AudioObjectGetPropertyData(device, &property, 0, nil, &size, $0)
        }
        guard status == noErr, let list = result?.takeRetainedValue() as? [String] else { return [] }
        return Set(list)
    }

    /// 利用者が出力先に選べる装置。このアプリが作る非公開の集約デバイスは除く。
    static func outputDevices() -> [AudioOutputDevice] {
        objects(system, kAudioHardwarePropertyDevices).compactMap { device in
            var streams = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &size) == noErr, size > 0,
                  let uid = uid(of: device), !uid.hasPrefix(tapUIDPrefix),
                  let name = string(device, kAudioObjectPropertyName) else { return nil }
            return AudioOutputDevice(uid: uid, name: name)
        }
    }
}

/// プロパティの変更通知。解放すると監視をやめる。
///
/// ブロック版の API は、Swift のクロージャが呼び出しごとに別のブロックへ変換されて解除が効かない
/// （解除は成功を返すのに通知が届き続ける）ため、関数ポインタ版を使う。
/// 通知は別スレッドから届くので、解除と行き違っても安全なよう、オブジェクトではなく番号を渡す。
@MainActor
final class AudioPropertyListener {
    private static var handlers: [Int: @MainActor () -> Void] = [:]
    private static var nextToken = 1

    private nonisolated static let callback: AudioObjectPropertyListenerProc = { _, _, _, context in
        let token = Int(bitPattern: context)
        DispatchQueue.main.async {
            MainActor.assumeIsolated { AudioPropertyListener.handlers[token]?() }
        }
        return noErr
    }

    private let object: AudioObjectID
    private let property: AudioObjectPropertyAddress
    private let token: Int

    init(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
         onChange: @escaping @MainActor () -> Void) {
        self.object = object
        token = Self.nextToken
        Self.nextToken += 1
        Self.handlers[token] = onChange
        var property = AudioHAL.address(selector, scope: scope)
        self.property = property
        AudioObjectAddPropertyListener(object, &property, Self.callback, UnsafeMutableRawPointer(bitPattern: token))
    }

    deinit {
        var property = property
        AudioObjectRemovePropertyListener(object, &property, Self.callback, UnsafeMutableRawPointer(bitPattern: token))
        let token = token
        DispatchQueue.main.async {
            MainActor.assumeIsolated { _ = AudioPropertyListener.handlers.removeValue(forKey: token) }
        }
    }
}
