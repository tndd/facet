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

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var property = address(selector)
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
final class AudioPropertyListener {
    private let object: AudioObjectID
    private var property: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
         onChange: @escaping @MainActor () -> Void) {
        self.object = object
        self.property = AudioHAL.address(selector, scope: scope)
        self.block = { _, _ in MainActor.assumeIsolated { onChange() } }
        AudioObjectAddPropertyListenerBlock(object, &property, .main, block)
    }

    deinit {
        AudioObjectRemovePropertyListenerBlock(object, &property, .main, block)
    }
}
