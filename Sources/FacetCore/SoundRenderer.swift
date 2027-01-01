import Foundation
import os

// MARK: - 信号処理

public struct BiquadCoefficients: Equatable, Sendable {
    public var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

    public init() {}

    /// RBJ Audio EQ Cookbook のピーキングフィルタ。
    public static func peaking(frequency: Double, gainDB: Double, sampleRate: Double, q: Double = 1.414) -> BiquadCoefficients {
        var result = BiquadCoefficients()
        // ナイキスト周波数に近い帯域は安定しないため素通しにする。
        guard gainDB != 0, sampleRate > 0, frequency < sampleRate * 0.45 else { return result }
        let a = pow(10, gainDB / 40)
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha / a
        result.b0 = Float((1 + alpha * a) / a0)
        result.b1 = Float(-2 * cos(w) / a0)
        result.b2 = Float((1 - alpha * a) / a0)
        result.a1 = Float(-2 * cos(w) / a0)
        result.a2 = Float((1 - alpha / a) / a0)
        return result
    }

    public func magnitudeDB(frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        func power(_ c0: Double, _ c1: Double, _ c2: Double) -> Double {
            let re = c0 + c1 * cos(w) + c2 * cos(2 * w)
            let im = c1 * sin(w) + c2 * sin(2 * w)
            return re * re + im * im
        }
        return 10 * log10(power(Double(b0), Double(b1), Double(b2)) / power(1, Double(a1), Double(a2)))
    }
}

/// ステレオの音量とイコライザ。`render` は音声スレッドから呼ぶため、割り当ても待機もしない。
public final class SoundRenderer: @unchecked Sendable {
    private let sampleRate: Double
    private let lock = OSAllocatedUnfairLock()
    private let pendingBands: UnsafeMutablePointer<BiquadCoefficients>
    private let activeBands: UnsafeMutablePointer<BiquadCoefficients>
    private let state: UnsafeMutablePointer<Float>
    private var pendingVolume: Float = 1
    private var pendingBoosted = false
    private var activeVolume: Float = 1
    private var activeBoosted = false
    private var currentVolume: Float = 1
    private var started = false

    private static let channels = 2
    private static let stateCount = channels * Equalizer.bandCount * 2

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        pendingBands = .allocate(capacity: Equalizer.bandCount)
        activeBands = .allocate(capacity: Equalizer.bandCount)
        pendingBands.initialize(repeating: BiquadCoefficients(), count: Equalizer.bandCount)
        activeBands.initialize(repeating: BiquadCoefficients(), count: Equalizer.bandCount)
        state = .allocate(capacity: Self.stateCount)
        state.initialize(repeating: 0, count: Self.stateCount)
    }

    deinit {
        pendingBands.deallocate()
        activeBands.deallocate()
        state.deallocate()
    }

    public func set(_ parameters: TapParameters) {
        let gains = Equalizer.sanitize(parameters.gains)
        lock.lock()
        defer { lock.unlock() }
        for (index, frequency) in Equalizer.frequencies.enumerated() {
            pendingBands[index] = .peaking(frequency: frequency, gainDB: gains[index], sampleRate: sampleRate)
        }
        pendingVolume = Float(parameters.volume)
        pendingBoosted = parameters.volume > 1 || gains.contains { $0 > 0 }
    }

    /// `left`/`right` をその場で加工する。
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        if lock.lockIfAvailable() {
            activeBands.update(from: pendingBands, count: Equalizer.bandCount)
            activeVolume = pendingVolume
            activeBoosted = pendingBoosted
            lock.unlock()
        }
        if !started {
            currentVolume = activeVolume
            started = true
        }
        let startVolume = currentVolume
        // 音量の急変はノイズになるため、1回分のバッファでなだらかに移す。
        let step = (activeVolume - startVolume) / Float(frames)
        for channel in 0..<Self.channels {
            let samples = channel == 0 ? left : right
            for band in 0..<Equalizer.bandCount {
                let c = activeBands[band]
                let offset = (channel * Equalizer.bandCount + band) * 2
                var z1 = state[offset], z2 = state[offset + 1]
                for i in 0..<frames {
                    let x = samples[i]
                    let y = c.b0 * x + z1
                    z1 = c.b1 * x - c.a1 * y + z2
                    z2 = c.b2 * x - c.a2 * y
                    samples[i] = y
                }
                state[offset] = z1.isFinite ? z1 : 0
                state[offset + 1] = z2.isFinite ? z2 : 0
            }
            var volume = startVolume
            for i in 0..<frames {
                volume += step
                let value = samples[i] * volume
                samples[i] = activeBoosted ? Self.softLimit(value) : value
            }
        }
        currentVolume = activeVolume
    }

    /// 持ち上げた信号が割れないよう、上限の手前からなだらかに抑える。
    public static func softLimit(_ value: Float) -> Float {
        let threshold: Float = 0.9
        let magnitude = abs(value)
        guard magnitude > threshold else { return value }
        let limited = threshold + (1 - threshold) * tanhf((magnitude - threshold) / (1 - threshold))
        return value < 0 ? -limited : limited
    }
}
