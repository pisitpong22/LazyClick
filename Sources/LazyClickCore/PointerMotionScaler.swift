import CoreGraphics

/// Software sensitivity, relative to the user's current macOS tracking speed (not sensor DPI).
public enum PointerSpeed {
    public static let range = 0.1...10.0
    public static func normalized(_ value: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : 1
    }
}

/// Transforms an already identified mouse event in place. No posting, warping, or global preferences.
public struct PointerMotionScaler {
    public var multiplier: Double = 1 {
        didSet { remainder = .zero }
    }
    public var displayBounds: [CGRect] = []
    private var remainder = CGPoint.zero

    public init() {}

    public mutating func apply(to event: CGEvent) {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let gain = PointerSpeed.normalized(multiplier)
        guard gain != 1, types.contains(event.type), !CGEventPoster.isSynthetic(event) else { return }
        let subtype = event.getIntegerValueField(.mouseEventSubtype)
        // A verified Magic Mouse can send subtype 3. Only the documented tablet forms are excluded.
        guard subtype != CGEventMouseSubtype.tabletPoint.rawValue,
              subtype != CGEventMouseSubtype.tabletProximity.rawValue else { return }
        let dx = event.getDoubleValueField(.mouseEventDeltaX)
        let dy = event.getDoubleValueField(.mouseEventDeltaY)
        guard dx.isFinite, dy.isFinite, event.location.x.isFinite, event.location.y.isFinite else { return }
        let x = dx * gain + remainder.x
        let y = dy * gain + remainder.y
        let scaled = CGPoint(x: x.rounded(), y: y.rounded())
        remainder = CGPoint(x: x - scaled.x, y: y - scaled.y)
        let target = CGPoint(x: event.location.x + scaled.x - dx, y: event.location.y + scaled.y - dy)
        event.location = constrained(target)
        event.setDoubleValueField(.mouseEventDeltaX, value: scaled.x)
        event.setDoubleValueField(.mouseEventDeltaY, value: scaled.y)
    }

    private func constrained(_ point: CGPoint) -> CGPoint {
        guard !displayBounds.isEmpty, !displayBounds.contains(where: { $0.contains(point) }) else { return point }
        // Clamp to an actual display, rather than the union rectangle (which can contain gaps).
        return displayBounds.map { bounds in
            CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX - 1),
                    y: min(max(point.y, bounds.minY), bounds.maxY - 1))
        }.min { a, b in
            hypot(a.x - point.x, a.y - point.y) < hypot(b.x - point.x, b.y - point.y)
        } ?? point
    }
}
