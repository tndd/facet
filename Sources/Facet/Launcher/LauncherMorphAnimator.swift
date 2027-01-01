import AppKit
import QuartzCore

/// ランチャーの大きさを、現在の値から目標の値まで滑らかに変える。
@MainActor
final class LauncherMorphAnimator {
    private var timer: Timer?

    var isRunning: Bool { timer != nil }

    deinit {
        timer?.invalidate()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// - Parameter shouldContinue: false を返すと、`onFinish` を呼ばずに止める。
    func start(
        from start: NSSize,
        to end: NSSize,
        duration: CFTimeInterval,
        refreshRate: Int,
        shouldContinue: @escaping @MainActor () -> Bool,
        onFrame: @escaping @MainActor (NSSize) -> Void,
        onFinish: @escaping @MainActor () -> Void
    ) {
        stop()
        // Seed the exact current dimensions before the first tick
        onFrame(Self.size(from: start, to: end, progress: 0))

        let startTime = CACurrentMediaTime()
        let interval = 1.0 / Double(max(60, min(120, refreshRate)))
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                guard shouldContinue() else {
                    self.stop()
                    return
                }
                let progress = min(1.0, max(0.0, (CACurrentMediaTime() - startTime) / duration))
                onFrame(Self.size(from: start, to: end, progress: progress))
                if progress >= 1.0 {
                    self.stop()
                    onFinish()
                }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    nonisolated static func size(from start: NSSize, to end: NSSize, progress: Double) -> NSSize {
        // Smooth quartic ease-out: glides gently into the target size
        let eased = 1.0 - pow(1.0 - progress, 4.0)
        // Even pixel rounding keeps horizontal center perfectly symmetric with zero 0.5pt jitter
        return NSSize(
            width: round((start.width + (end.width - start.width) * eased) / 2.0) * 2.0,
            height: round(start.height + (end.height - start.height) * eased)
        )
    }
}
