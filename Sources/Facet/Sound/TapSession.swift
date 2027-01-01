import CoreAudio
import FacetCore
import Foundation

/// 1つのタップと、それを出力先へ流す非公開の集約デバイス。
@available(macOS 14.2, *)
final class TapSession {
    struct Failure: Error {
        let step: String
        let status: OSStatus
    }

    let target: TapSpec.Target
    let outputUID: String
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var renderer: SoundRenderer?
    private var sampleRate: Double = 0
    private var formatListener: AudioPropertyListener?

    /// イコライザの係数は開始時のサンプルレートで決まる。装置側で変わったら作り直す。
    var isStale: Bool {
        guard let current = AudioHAL.read(deviceID, kAudioDevicePropertyNominalSampleRate, default: Float64(0)),
              current > 0 else { return false }
        return current != sampleRate
    }

    @MainActor
    init(spec: TapSpec, onFormatChange: @escaping @MainActor () -> Void) throws {
        target = spec.target
        outputUID = spec.outputUID

        let description: CATapDescription
        switch spec.target {
        case .processes(let ids): description = CATapDescription(stereoMixdownOfProcesses: ids)
        case .allExcept(let ids): description = CATapDescription(stereoGlobalTapButExcludeProcesses: ids)
        }
        description.uuid = UUID()
        description.name = "Facet"
        description.isPrivate = true
        // 読み取りをやめれば元の音に戻るため、異常終了しても無音のまま残らない。
        description.muteBehavior = .mutedWhenTapped

        try check(AudioHardwareCreateProcessTap(description, &tapID), "タップの作成")

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Facet Tap",
            kAudioAggregateDeviceUIDKey: AudioHAL.tapUIDPrefix + description.uuid.uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: spec.outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: spec.outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        do {
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID), "出力の準備")
            let rate = AudioHAL.read(deviceID, kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0
            sampleRate = rate > 0 ? rate : 48_000
            let renderer = SoundRenderer(sampleRate: sampleRate)
            renderer.set(spec.parameters)
            self.renderer = renderer
            let io = TapIO(renderer: renderer)
            try check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil) { _, input, _, output, _ in
                io.process(input: input, output: output)
            }, "処理の登録")
            try check(AudioDeviceStart(deviceID, procID), "再生の開始")
            formatListener = AudioPropertyListener(deviceID, kAudioDevicePropertyNominalSampleRate, onChange: onFormatChange)
        } catch {
            stop()
            throw error
        }
    }

    deinit { stop() }

    func update(_ parameters: TapParameters) { renderer?.set(parameters) }

    func stop() {
        formatListener = nil
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
            self.procID = nil
        }
        if deviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(deviceID)
            deviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else {
            stop()
            throw Failure(step: step, status: status)
        }
    }
}

/// 音声スレッドでの読み書き。作業領域は最初に確保する。
private final class TapIO: @unchecked Sendable {
    private static let capacity = 16_384
    private let renderer: SoundRenderer
    private let left = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    private let right = UnsafeMutablePointer<Float>.allocate(capacity: capacity)

    init(renderer: SoundRenderer) {
        self.renderer = renderer
        left.initialize(repeating: 0, count: Self.capacity)
        right.initialize(repeating: 0, count: Self.capacity)
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    private typealias Channel = (data: UnsafeMutablePointer<Float>, stride: Int, frames: Int)

    private func channel(_ buffer: AudioBuffer, _ index: Int) -> Channel? {
        let channels = Int(buffer.mNumberChannels)
        guard channels > index, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return nil }
        return (data + index, channels, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels))
    }

    func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        for buffer in outputs {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        // 出力装置にマイクがある場合は入力が複数になる。タップのストリームは末尾に並ぶ。
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard inputs.count > 0 else { return }
        let last = inputs[inputs.count - 1]
        let sourceLeft: Channel?, sourceRight: Channel?
        if last.mNumberChannels >= 2 {
            sourceLeft = channel(last, 0)
            sourceRight = channel(last, 1)
        } else {
            sourceRight = channel(last, 0)
            sourceLeft = inputs.count >= 2 ? channel(inputs[inputs.count - 2], 0) : sourceRight
        }
        guard let sourceLeft, let sourceRight else { return }
        let frames = min(sourceLeft.frames, sourceRight.frames, Self.capacity)
        for i in 0..<frames {
            left[i] = sourceLeft.data[i * sourceLeft.stride]
            right[i] = sourceRight.data[i * sourceRight.stride]
        }
        renderer.render(left: left, right: right, frames: frames)

        // 出力の先頭2チャンネルへ書く。モノラル装置には左右の平均を流す。
        var first: Channel?, second: Channel?
        for buffer in outputs {
            for index in 0..<Int(buffer.mNumberChannels) {
                if first == nil { first = channel(buffer, index) }
                else if second == nil { second = channel(buffer, index) }
            }
        }
        guard let first else { return }
        if let second {
            for i in 0..<min(frames, first.frames, second.frames) {
                first.data[i * first.stride] = left[i]
                second.data[i * second.stride] = right[i]
            }
        } else {
            for i in 0..<min(frames, first.frames) {
                first.data[i * first.stride] = (left[i] + right[i]) / 2
            }
        }
    }
}
