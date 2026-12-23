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
        now: TimeInterval,
        targetIsGecko: Bool,
        onSpaceTrigger: (CuratedAction) -> Void
    ) -> Unmanaged<CGEvent>? {
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        // Trackpad/Magic Mouse gesture scrolls carry non-zero scrollPhase or momentumPhase;
        // external mice carry phase == 0 & momentum == 0.
        let isTrackpad = (scrollPhase != 0 || momentumPhase != 0)

        let intY = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
        let fixedY = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let pointY = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let deltaY = intY != 0 ? intY : (fixedY != 0 ? fixedY : pointY)

        let intX = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
        let fixedX = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let pointX = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
        let deltaX = intX != 0 ? intX : (fixedX != 0 ? fixedX : pointX)

        let result = processor.process(
            isContinuousTrackpad: isTrackpad,
            deltaY: deltaY,
            deltaX: deltaX,
            now: now,
            config: config,
            targetIsGecko: targetIsGecko
        )

        switch result.trigger {
        case .switchSpaceLeft:  onSpaceTrigger(.switchSpaceLeft)
        case .switchSpaceRight: onSpaceTrigger(.switchSpaceRight)
        case .none:             break
        }

        if result.consumeEvent { return nil }

        if !isTrackpad {
            applyTransformedDeltas(result, to: event)
        }
        return Unmanaged.passUnretained(event)
    }

    private func applyTransformedDeltas(_ result: ProcessedScroll, to event: CGEvent) {
        switch result.unitMode {
        case .byLines:
            let linesY = Int64(result.verticalDelta.rounded())
            let linesX = Int64(result.horizontalDelta.rounded())
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: linesY)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: linesX)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(linesY) * 10.0)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(linesX) * 10.0)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(linesY))
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(linesX))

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
            let scaledY = Int64(result.verticalDelta.rounded())
            let scaledX = Int64(result.horizontalDelta.rounded())
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: scaledY)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: scaledX)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: result.verticalDelta * 10.0)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: result.horizontalDelta * 10.0)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: result.verticalDelta)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: result.horizontalDelta)
        }
    }
}
