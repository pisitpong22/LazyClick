import CoreGraphics
import XCTest
@testable import LazyClickCore

final class PointerMotionScalerTests: XCTestCase {
    private func event(_ type: CGEventType = .mouseMoved, dx: Double = 4, dy: Double = -2,
                       at point: CGPoint = CGPoint(x: 100, y: 100)) -> CGEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
        event.setDoubleValueField(.mouseEventDeltaX, value: dx)
        event.setDoubleValueField(.mouseEventDeltaY, value: dy)
        return event
    }

    func testInvalidAndOutOfRangePreferencesAreSafe() {
        XCTAssertEqual(PointerSpeed.normalized(.nan), 1)
        XCTAssertEqual(PointerSpeed.normalized(.infinity), 1)
        XCTAssertEqual(PointerSpeed.normalized(-2), 0.1)
        XCTAssertEqual(PointerSpeed.normalized(1000), 10)
        XCTAssertEqual(PointerSpeed.normalized(1.75), 1.75)
    }

    func testDefaultDoesNotChangeAnEvent() {
        var scaler = PointerMotionScaler()
        let input = event()
        scaler.apply(to: input)
        XCTAssertEqual(input.location, CGPoint(x: 100, y: 100))
        XCTAssertEqual(input.getDoubleValueField(.mouseEventDeltaX), 4)
        XCTAssertEqual(input.getDoubleValueField(.mouseEventDeltaY), -2)
    }

    func testMovementAndAllPhysicalDragButtonsScaleTogether() {
        var scaler = PointerMotionScaler()
        scaler.multiplier = 2.5
        for type in [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged] {
            let input = event(type)
            input.setIntegerValueField(.mouseEventClickState, value: 2)
            scaler.apply(to: input)
            XCTAssertEqual(input.type, type)
            XCTAssertEqual(input.location, CGPoint(x: 106, y: 97))
            XCTAssertEqual(input.getDoubleValueField(.mouseEventDeltaX), 10)
            XCTAssertEqual(input.getDoubleValueField(.mouseEventDeltaY), -5)
            XCTAssertEqual(input.getIntegerValueField(.mouseEventClickState), 2)
        }
    }

    func testFractionalAndSlowMotionDoNotLoseSmallMovements() {
        for gain in [0.1, 0.75, 1.75, 2.33] {
            var scaler = PointerMotionScaler()
            scaler.multiplier = gain
            var total = CGPoint.zero
            for _ in 0..<100 {
                let input = event(dx: 1, dy: -1)
                scaler.apply(to: input)
                total.x += input.getDoubleValueField(.mouseEventDeltaX)
                total.y += input.getDoubleValueField(.mouseEventDeltaY)
            }
            XCTAssertEqual(total.x, gain * 100, accuracy: 0.001)
            XCTAssertEqual(total.y, -gain * 100, accuracy: 0.001)
        }
    }

    func testScalesMultitouchMouseSubtypeObservedOnMacOS27() {
        var scaler = PointerMotionScaler()
        scaler.multiplier = 10
        let input = event(dx: 4, dy: -2)
        input.setIntegerValueField(.mouseEventSubtype, value: 3)
        scaler.apply(to: input)
        XCTAssertEqual(input.location, CGPoint(x: 136, y: 82))
        XCTAssertEqual(input.getDoubleValueField(.mouseEventDeltaX), 40)
        XCTAssertEqual(input.getIntegerValueField(.mouseEventSubtype), 3)
    }

    func testChangingGainClearsFractionalRemainder() {
        var scaler = PointerMotionScaler()
        scaler.multiplier = 1.5
        scaler.apply(to: event(dx: 1, dy: 0))
        scaler.multiplier = 1.75
        let input = event(dx: 1, dy: 0)
        scaler.apply(to: input)
        XCTAssertEqual(input.getDoubleValueField(.mouseEventDeltaX), 2)
    }

    func testSyntheticDragIsNeverScaledTwice() {
        var scaler = PointerMotionScaler()
        scaler.multiplier = 3
        let input = event(.leftMouseDragged)
        input.setIntegerValueField(.eventSourceUserData, value: CGEventPoster.marker)
        scaler.apply(to: input)
        XCTAssertEqual(input.location, CGPoint(x: 100, y: 100))
        XCTAssertEqual(input.getDoubleValueField(.mouseEventDeltaX), 4)
    }

    func testClicksScrollingAndTabletMotionPassThrough() {
        var scaler = PointerMotionScaler()
        scaler.multiplier = 3
        for type in [CGEventType.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .scrollWheel, .keyDown] {
            let input = event()
            input.type = type
            // Quartz exposes mouse-delta fields as zero after retyping to a keyboard/scroll event.
            let originalDelta = input.getDoubleValueField(.mouseEventDeltaX)
            scaler.apply(to: input)
            XCTAssertEqual(input.location, CGPoint(x: 100, y: 100))
            XCTAssertEqual(input.getDoubleValueField(.mouseEventDeltaX), originalDelta)
        }
        let tablet = event()
        tablet.setIntegerValueField(.mouseEventSubtype, value: 1)
        scaler.apply(to: tablet)
        XCTAssertEqual(tablet.location, CGPoint(x: 100, y: 100))
    }

    func testDisplayEdgesGapsAndNegativeCoordinates() {
        var scaler = PointerMotionScaler()
        scaler.multiplier = 3
        scaler.displayBounds = [CGRect(x: -200, y: 0, width: 200, height: 200),
                                CGRect(x: 100, y: 0, width: 200, height: 200)]
        let gap = event(dx: 20, dy: 0, at: CGPoint(x: -10, y: 100))
        scaler.apply(to: gap)
        XCTAssertEqual(gap.location, CGPoint(x: -1, y: 100))
        let edge = event(dx: 20, dy: 0, at: CGPoint(x: 290, y: 100))
        scaler.apply(to: edge)
        XCTAssertEqual(edge.location, CGPoint(x: 299, y: 100))
        let left = event(dx: -10, dy: 0, at: CGPoint(x: -100, y: 100))
        scaler.apply(to: left)
        XCTAssertEqual(left.location, CGPoint(x: -120, y: 100))
    }

    func testExternalCursorRepositionDoesNotPullBackToOldLocation() {
        var scaler = PointerMotionScaler()
        scaler.multiplier = 2
        scaler.apply(to: event(at: CGPoint(x: 100, y: 100)))
        let input = event(at: CGPoint(x: 1000, y: -500))
        scaler.apply(to: input)
        XCTAssertEqual(input.location, CGPoint(x: 1004, y: -502))
    }
}
