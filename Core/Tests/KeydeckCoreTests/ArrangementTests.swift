import CoreGraphics
import Foundation
import Testing
@testable import KeydeckCore

let mainID = MacID(), leftID = MacID(), rightID = MacID()

func desktop(_ frames: CGRect..., scale: CGFloat = 0.25) -> Desktop {
    Desktop(displays: frames.map {
        Display(frame: $0, millimeters: CGSize(width: $0.width * scale, height: $0.height * scale))
    })
}

/// A 1920-wide primary display with a wider one above it, overhanging on both sides.
let stacked = desktop(CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: -759, y: -1440, width: 3440, height: 1440))
/// Denser than `stacked`, so equal heights in points are not equal in millimetres.
let laptop = desktop(CGRect(x: 0, y: 0, width: 1500, height: 1000), scale: 0.2)

@Suite struct ArrangementTests {
    func arrangement(rightOrigin: CGPoint) -> Arrangement {
        var result = Arrangement()
        result.set(mainID, desktop: stacked, origin: .zero)
        result.set(rightID, desktop: laptop, origin: rightOrigin)
        return result
    }

    @Test func crossesAtTheSamePhysicalHeightAndBack() throws {
        // Laptop touches the lower display: 480 mm to the right, its top 35 mm below.
        let layout = arrangement(rightOrigin: CGPoint(x: 480, y: 35))
        let there = try #require(layout.crossing(from: mainID, at: CGPoint(x: 1919.9, y: 540),
                                                 delta: CGVector(dx: 5, dy: 0), reachable: [mainID, rightID]))
        #expect(there.mac == rightID && there.point == CGPoint(x: 1, y: 500))
        let back = try #require(layout.crossing(from: rightID, at: there.point,
                                                delta: CGVector(dx: -5, dy: 0), reachable: [mainID, rightID]))
        #expect(back.mac == mainID && back.point == CGPoint(x: 1918, y: 540))
    }

    @Test func crossesAGapBesideAnOverhangingDisplay() throws {
        // Touches the wide upper display but sits at the height of the lower one, 190 mm further right.
        let layout = arrangement(rightOrigin: CGPoint(x: 670.25, y: 0))
        let hit = try #require(layout.crossing(from: mainID, at: CGPoint(x: 1919.9, y: 400),
                                               delta: CGVector(dx: 5, dy: 0), reachable: [mainID, rightID]))
        #expect(hit.mac == rightID)
    }

    @Test func stopsWhereNoScreenIsAcross() {
        let layout = arrangement(rightOrigin: CGPoint(x: 480, y: 150))
        let right = CGVector(dx: 5, dy: 0)
        #expect(layout.crossing(from: mainID, at: CGPoint(x: 1919.9, y: 100), delta: right, reachable: [mainID, rightID]) == nil)
        #expect(layout.crossing(from: mainID, at: CGPoint(x: 1919.9, y: 900), delta: right, reachable: [mainID, rightID]) != nil)
        #expect(layout.crossing(from: mainID, at: CGPoint(x: 0, y: 900), delta: CGVector(dx: -5, dy: 0), reachable: [mainID, rightID]) == nil)
        #expect(layout.crossing(from: mainID, at: CGPoint(x: 1000, y: 900), delta: right, reachable: [mainID, rightID]) == nil)
    }

    @Test func ownDisplayBetweenBlocksTheWay() {
        // Placed above the upper display. Going up from the lower one stays on this Mac.
        let layout = arrangement(rightOrigin: CGPoint(x: 0, y: -560))
        #expect(layout.crossing(from: mainID, at: CGPoint(x: 900, y: 0), delta: CGVector(dx: 0, dy: -5), reachable: [mainID, rightID]) == nil)
        #expect(layout.crossing(from: mainID, at: CGPoint(x: 900, y: -1440), delta: CGVector(dx: 0, dy: -5), reachable: [mainID, rightID])?.mac == rightID)
    }

    @Test func looksPastDisconnectedMacs() {
        var layout = arrangement(rightOrigin: CGPoint(x: 480, y: 35))
        layout.set(leftID, desktop: laptop, origin: CGPoint(x: 780, y: 35))
        let from = CGPoint(x: 1919.9, y: 540), right = CGVector(dx: 5, dy: 0)
        #expect(layout.crossing(from: mainID, at: from, delta: right, reachable: [mainID, rightID, leftID])?.mac == rightID)
        #expect(layout.crossing(from: mainID, at: from, delta: right, reachable: [mainID, leftID])?.mac == leftID)
        #expect(layout.crossing(from: mainID, at: from, delta: right, reachable: [mainID])?.mac == nil)
    }

    @Test func snapsToAlignedEdges() {
        let layout = arrangement(rightOrigin: .zero)
        #expect(layout.snappedOrigin(for: rightID, near: CGPoint(x: 488, y: 5)) == CGPoint(x: 480, y: 0),
                "dropped into the corner below the overhang, it touches both displays")
        #expect(layout.snappedOrigin(for: rightID, near: CGPoint(x: -330, y: 60)) == CGPoint(x: -300, y: 70))
    }

    @Test func newMacsNeverLandOnTopOfOthers() {
        var layout = Arrangement()
        layout.place(mainID, desktop: stacked)
        layout.place(rightID, desktop: laptop)
        layout.place(leftID, desktop: laptop)
        for side in Arrangement.Side.allCases {
            layout.place(leftID, on: side)
            #expect(!overlaps(layout))
        }
    }

    /// Any drop position gives a layout without overlaps, where the Mac can be reached.
    @Test func anyDropPositionIsUsable() {
        var generator = SplitMix(seed: 7)
        for _ in 0..<2000 {
            var layout = Arrangement()
            layout.place(mainID, desktop: stacked)
            layout.place(rightID, desktop: laptop)
            layout.place(leftID, desktop: desktop(CGRect(x: 0, y: 0, width: 1000, height: 1800),
                                                  CGRect(x: -800, y: 300, width: 800, height: 600), scale: 0.3))
            let drop = CGPoint(x: .random(in: -1500...1500, using: &generator), y: .random(in: -1500...1500, using: &generator))
            layout.place(leftID, desktop: layout[leftID]!.desktop, near: drop)
            #expect(!overlaps(layout), "overlap when dropped at \(drop)")
            #expect(touches(layout, leftID), "detached when dropped at \(drop)")
        }
    }

    func overlaps(_ layout: Arrangement) -> Bool {
        let macs = Array(layout.macs.values)
        return macs.indices.contains { i in
            macs.indices.dropFirst(i + 1).contains { j in
                macs[i].rects.contains { a in macs[j].rects.contains { $0.insetBy(dx: 0.6, dy: 0.6).intersects(a) } }
            }
        }
    }

    func touches(_ layout: Arrangement, _ id: MacID) -> Bool {
        layout[id]!.rects.contains { own in
            layout.macs.filter { $0.key != id }.values.flatMap(\.rects).contains { $0.insetBy(dx: -0.1, dy: -0.1).intersects(own) }
        }
    }
}

struct SplitMix: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed &+= 0x9E3779B97F4A7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
