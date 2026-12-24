import CoreGraphics
import Foundation

public typealias MacID = UUID

public struct Display: Codable, Equatable, Sendable {
    /// In the Mac's global coordinates: points, origin at the top left of its primary display, y down.
    public var frame: CGRect
    /// Physical size as reported by the display. Zero when unknown.
    public var millimeters: CGSize

    public init(frame: CGRect, millimeters: CGSize = .zero) {
        self.frame = frame
        self.millimeters = millimeters
    }
}

/// All displays of one Mac.
public struct Desktop: Codable, Equatable, Sendable {
    public var displays: [Display]

    public init(displays: [Display]) {
        self.displays = displays
    }

    public var isEmpty: Bool { displays.isEmpty }
    public var frames: [CGRect] { displays.map(\.frame) }

    /// Physical size of one point. One value for the whole Mac, so its displays keep
    /// the arrangement chosen in System Settings.
    public var millimetersPerPoint: CGFloat {
        let known = displays.filter { $0.millimeters.width > 0 && $0.frame.width > 0 }
        guard !known.isEmpty else { return 0.25 }
        let scale = known.map(\.millimeters.width).reduce(0, +) / known.map(\.frame.width).reduce(0, +)
        return min(max(scale, 0.1), 1)
    }

    public var center: CGPoint {
        let primary = frames.first { $0.origin == .zero } ?? frames.first ?? .zero
        return CGPoint(x: primary.midX, y: primary.midY)
    }

    public func contains(_ point: CGPoint) -> Bool {
        frames.contains { $0.contains(point) }
    }

    /// Moves a pointer the way the window server does: free between touching displays,
    /// stopped at the outer edges.
    public func move(_ point: CGPoint, by delta: CGVector) -> CGPoint {
        let target = CGPoint(x: point.x + delta.dx, y: point.y + delta.dy)
        if contains(target) { return target }
        guard let current = frame(nearest: point) else { return point }
        return target.clamped(to: current)
    }

    func frame(nearest point: CGPoint) -> CGRect? {
        func distance(_ rect: CGRect) -> CGFloat {
            let inside = point.clamped(to: rect)
            return hypot(inside.x - point.x, inside.y - point.y)
        }
        return frames.first { $0.contains(point) } ?? frames.min { distance($0) < distance($1) }
    }
}

extension CGPoint {
    /// The nearest pointer position on a display. The far edges belong to the next display over.
    func clamped(to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(x, rect.minX), rect.maxX - 1), y: min(max(y, rect.minY), rect.maxY - 1))
    }
}
