import CoreGraphics

/// One Mac's displays at a position in the shared physical layout, measured in millimetres.
public struct Placement: Equatable, Sendable {
    public var desktop: Desktop
    /// Where the top left of the Mac's primary display sits.
    public var origin: CGPoint

    public init(desktop: Desktop, origin: CGPoint) {
        self.desktop = desktop
        self.origin = origin
    }

    /// The displays in the shared layout.
    public var rects: [CGRect] { desktop.frames.map(toLayout) }

    func toLayout(_ point: CGPoint) -> CGPoint {
        let scale = desktop.millimetersPerPoint
        return CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale)
    }

    func toLayout(_ rect: CGRect) -> CGRect {
        let scale = desktop.millimetersPerPoint
        return CGRect(origin: toLayout(rect.origin), size: CGSize(width: rect.width * scale, height: rect.height * scale))
    }

    func toPoints(_ point: CGPoint) -> CGPoint {
        let scale = desktop.millimetersPerPoint
        return CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }
}

/// Where every Mac's screens physically are, and where the pointer goes when it leaves one.
public struct Arrangement: Equatable, Sendable {
    public enum Side: CaseIterable, Sendable { case left, right, above, below }

    public private(set) var macs: [MacID: Placement] = [:]

    public init() {}

    public subscript(id: MacID) -> Placement? { macs[id] }

    public mutating func remove(_ id: MacID) { macs[id] = nil }

    /// Puts a Mac at an exact position, without checking for overlaps.
    public mutating func set(_ id: MacID, desktop: Desktop, origin: CGPoint) {
        macs[id] = Placement(desktop: desktop, origin: origin)
    }

    /// Adds a Mac to the right of all others, or keeps a known one as close as possible to where it was.
    public mutating func place(_ id: MacID, desktop: Desktop, near origin: CGPoint? = nil) {
        let wanted = origin ?? macs[id]?.origin
        macs[id] = Placement(desktop: desktop, origin: wanted ?? .zero)
        let final = wanted.map { snappedOrigin(for: id, near: $0) } ?? outsideOrigin(for: id, side: .right)
        macs[id]?.origin = final
    }

    public mutating func place(_ id: MacID, on side: Side) {
        let origin = outsideOrigin(for: id, side: side)
        macs[id]?.origin = origin
    }

    /// The closest position to `proposed` where this Mac touches another without overlapping any.
    public func snappedOrigin(for id: MacID, near proposed: CGPoint) -> CGPoint {
        guard var moving = macs[id] else { return proposed }
        moving.origin = .zero
        let own = moving.rects
        let others = otherRects(than: id)
        guard !others.isEmpty else { return proposed }

        var best: (origin: CGPoint, distance: CGFloat)?
        for other in others {
            for rect in own {
                // Positions flush against any other display, so a Mac dropped into a corner touches both sides.
                let flushY = others.flatMap { [$0.maxY - rect.minY, $0.minY - rect.maxY] }
                let flushX = others.flatMap { [$0.maxX - rect.minX, $0.minX - rect.maxX] }
                let y = Self.slide(proposed.y, other: other.minY...other.maxY, own: rect.minY...rect.maxY, flush: flushY)
                let x = Self.slide(proposed.x, other: other.minX...other.maxX, own: rect.minX...rect.maxX, flush: flushX)
                for candidate in [CGPoint(x: other.maxX - rect.minX, y: y), CGPoint(x: other.minX - rect.maxX, y: y),
                                  CGPoint(x: x, y: other.maxY - rect.minY), CGPoint(x: x, y: other.minY - rect.maxY)] {
                    let distance = hypot(candidate.x - proposed.x, candidate.y - proposed.y)
                    if distance < best?.distance ?? .infinity, !Self.overlap(own, at: candidate, others) {
                        best = (candidate, distance)
                    }
                }
            }
        }
        return best?.origin ?? outsideOrigin(for: id, side: .right)
    }

    /// The Mac the pointer reaches by leaving `id`, and where on it, or nil if it stops at the edge.
    /// Looks straight across from the exit point, so the pointer keeps its physical height.
    public func crossing(from id: MacID, at point: CGPoint, delta: CGVector,
                         reachable: Set<MacID>) -> (mac: MacID, point: CGPoint)? {
        guard let from = macs[id], let frame = from.desktop.frame(nearest: point) else { return nil }
        let target = CGPoint(x: point.x + delta.dx, y: point.y + delta.dy)
        guard !from.desktop.contains(target) else { return nil }

        let overshoot: [(Side, CGFloat)] = [
            (.left, frame.minX - target.x), (.right, target.x - frame.maxX + 0.001),
            (.above, frame.minY - target.y), (.below, target.y - frame.maxY + 0.001),
        ]
        let exits = overshoot.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)
        let start = from.toLayout(point.clamped(to: frame))
        let leaving = from.toLayout(frame)
        return exits.lazy.compactMap { side in
            hit(from: start, leaving: leaving, of: id, toward: side, reachable: reachable)
        }.first
    }

    private func hit(from start: CGPoint, leaving: CGRect, of id: MacID, toward side: Side,
                     reachable: Set<MacID>) -> (mac: MacID, point: CGPoint)? {
        var nearest: (mac: MacID, frame: CGRect, gap: CGFloat)?
        for (mac, placement) in macs where mac == id || reachable.contains(mac) {
            for (frame, rect) in zip(placement.desktop.frames, placement.rects) where !(mac == id && rect == leaving) {
                let inLine = side == .left || side == .right
                    ? (rect.minY...rect.maxY).contains(start.y) : (rect.minX...rect.maxX).contains(start.x)
                let gap = switch side {
                case .left: leaving.minX - rect.maxX
                case .right: rect.minX - leaving.maxX
                case .above: leaving.minY - rect.maxY
                case .below: rect.minY - leaving.maxY
                }
                guard inLine, gap > -1 else { continue }
                // At the same distance the Mac's own display wins: the system already handles that move.
                if nearest == nil || gap < nearest!.gap - 0.01 || (mac == id && gap < nearest!.gap + 0.01) {
                    nearest = (mac, frame, gap)
                }
            }
        }
        guard let nearest, nearest.mac != id, let placement = macs[nearest.mac] else { return nil }
        var point = placement.toPoints(start).clamped(to: nearest.frame)
        switch side {
        case .left: point.x = nearest.frame.maxX - 2
        case .right: point.x = nearest.frame.minX + 1
        case .above: point.y = nearest.frame.maxY - 2
        case .below: point.y = nearest.frame.minY + 1
        }
        return (nearest.mac, point)
    }

    private func otherRects(than id: MacID) -> [CGRect] {
        macs.filter { $0.key != id }.values.flatMap(\.rects)
    }

    private func outsideOrigin(for id: MacID, side: Side) -> CGPoint {
        guard var moving = macs[id] else { return .zero }
        moving.origin = .zero
        let own = moving.rects.reduce(CGRect.null) { $0.union($1) }
        let others = otherRects(than: id).reduce(CGRect.null) { $0.union($1) }
        guard !others.isNull, !own.isNull else { return .zero }
        return switch side {
        case .left: CGPoint(x: others.minX - own.maxX, y: others.midY - own.midY)
        case .right: CGPoint(x: others.maxX - own.minX, y: others.midY - own.midY)
        case .above: CGPoint(x: others.midX - own.midX, y: others.minY - own.maxY)
        case .below: CGPoint(x: others.midX - own.midX, y: others.maxY - own.minY)
        }
    }

    /// Keeps at least a quarter of the shorter edge in contact, and lines edges or centres up when close.
    private static func slide(_ proposed: CGFloat, other: ClosedRange<CGFloat>, own: ClosedRange<CGFloat>,
                              flush: [CGFloat]) -> CGFloat {
        let contact = min(other.upperBound - other.lowerBound, own.upperBound - own.lowerBound) / 4
        let lowest = other.lowerBound - own.upperBound + contact
        let highest = other.upperBound - own.lowerBound - contact
        let slid = min(max(proposed, lowest), highest)
        let aligned = [other.lowerBound - own.lowerBound, other.upperBound - own.upperBound,
                       (other.lowerBound + other.upperBound - own.lowerBound - own.upperBound) / 2]
            + flush.filter { (lowest...highest).contains($0) }
        return aligned.filter { abs($0 - slid) < 12 }.min { abs($0 - slid) < abs($1 - slid) } ?? slid
    }

    private static func overlap(_ own: [CGRect], at origin: CGPoint, _ others: [CGRect]) -> Bool {
        own.contains { rect in
            let moved = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0.5, dy: 0.5)
            return others.contains { $0.intersects(moved) }
        }
    }
}
