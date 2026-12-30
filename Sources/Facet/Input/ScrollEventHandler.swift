import CoreGraphics
import Foundation
import FacetCore

/// Translates `CGEvent` scrollWheel payloads through `ScrollProcessor`
/// (LinearMouse-style By Lines / By Pixels / Multiplier + Horizontal Space switching).
final class ScrollEventHandler {
    private let processor = ScrollProcessor()

    func handle(
        event: CGEvent,
        config: ScrollConfig,
        now: () -> TimeInterval,
        targetIsGecko: Bool,
        onSpaceTrigger: (CuratedAction) -> Void
    ) -> Unmanaged<CGEvent>? {
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        // Fast path: trackpad/Magic Mouse gesture scrolls pass through untouched with zero extra field reads.
        if scrollPhase != 0 || momentumPhase != 0 {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        // Preserve native Cmd/Ctrl + wheel zoom interactions untouched.
        if !flags.intersection([.maskCommand, .maskControl]).isEmpty {
            return Unmanaged.passUnretained(event)
        }
        // Shift + vertical wheel is translated by macOS into horizontal scroll; never hijack it for Space switching.
        let allowSpaceSwitch = flags.intersection([.maskShift, .maskAlternate, .maskCommand, .maskControl]).isEmpty

        let intY = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
        let fixedY = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let pointY = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let deltaY = intY != 0 ? intY : (fixedY != 0 ? fixedY : pointY)

        let intX = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
        let fixedX = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let pointX = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
        let deltaX = intX != 0 ? intX : (fixedX != 0 ? fixedX : pointX)

        let result = processor.process(
            isContinuousTrackpad: false,
            deltaY: deltaY,
            deltaX: deltaX,
            now: now(),
            config: config,
            targetIsGecko: targetIsGecko,
            allowHorizontalSpaceSwitch: allowSpaceSwitch
        )

        switch result.trigger {
        case .switchSpaceLeft:  onSpaceTrigger(.switchSpaceLeft)
        case .switchSpaceRight: onSpaceTrigger(.switchSpaceRight)
        case .none:             break
        }

        if result.consumeEvent { return nil }

        applyTransformedDeltas(
            result,
            rawInt: (intY, intX),
            rawFixed: (fixedY, fixedX),
            rawPoint: (pointY, pointX),
            config: config,
            to: event
        )
        return Unmanaged.passUnretained(event)
    }

    private func applyTransformedDeltas(
        _ result: ProcessedScroll,
        rawInt: (Double, Double),
        rawFixed: (Double, Double),
        rawPoint: (Double, Double),
        config: ScrollConfig,
        to event: CGEvent
    ) {
        switch result.unitMode {
        case .byLines:
            let linesY = Int64(result.verticalDelta.rounded())
            let linesX = Int64(result.horizontalDelta.rounded())
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: linesY)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: linesX)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: result.verticalDelta * 10.0)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: result.horizontalDelta * 10.0)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: result.verticalDelta)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: result.horizontalDelta)

        case .byPixels:
            let pxY = result.verticalDelta
            let pxX = result.horizontalDelta
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64((pxY / 10.0).rounded()))
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64((pxX / 10.0).rounded()))
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: pxY)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: pxX)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: pxY / 10.0)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: pxX / 10.0)

        case .multiplier:
            // Scale each delta representation independently so sub-line high-res pixel wheels never jump 10x.
            let speed = max(0.2, min(6.0, config.mouseScrollSpeed))
            let factorY = (config.reverseMouseVertical ? -1.0 : 1.0) * speed
            let factorX = (config.reverseMouseHorizontal ? -1.0 : 1.0) * speed
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64((rawInt.0 * factorY).rounded()))
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64((rawInt.1 * factorX).rounded()))
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: rawFixed.0 * factorY)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: rawFixed.1 * factorX)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: rawPoint.0 * factorY)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: rawPoint.1 * factorX)
        }
    }
}
