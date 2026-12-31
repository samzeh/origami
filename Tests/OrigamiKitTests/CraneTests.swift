import CoreGraphics
import Testing
import simd

@testable import OrigamiKit

@Suite("Crane")
struct CraneTests {

    /// The squarish windows that become cranes: square, barely off square, and the widest
    /// and tallest, large and small.
    static let sizes = [
        CGSize(width: 619, height: 619), CGSize(width: 780, height: 600), CGSize(width: 600, height: 601),
        CGSize(width: 700, height: 905), CGSize(width: 230, height: 298), CGSize(width: 260, height: 200),
    ]
    static let canvas = CGSize(width: 1512, height: 982)

    private func timeline(_ size: CGSize, x: Double = 400, seed: UInt64 = 1) -> CraneTimeline {
        CraneTimeline(
            windowFrame: CGRect(origin: CGPoint(x: x, y: 40), size: size), canvasSize: Self.canvas, seed: seed
        )
    }

    private func place(_ point: CGPoint, _ panel: PaperPanel) -> SIMD3<Double> {
        let p = panel.transform * SIMD4<Double>(Double(point.x), Double(point.y), 0, 1)
        return SIMD3(p.x, p.y, p.z)
    }

    /// Degrees between each wing panel and the body.
    private func wings(_ timeline: CraneTimeline, at time: Double) -> [Double] {
        let panels = timeline.panels(at: time)
        return zip(CraneGeometry.panels, panels).filter { $0.0.hinge?.isWing == true }.map {
            acos(min(1, abs(simd_dot($0.1.transform.columns.2, panels[0].transform.columns.2)))) * 180 / .pi
        }
    }

    @Test("the pieces cover the whole window, with no gaps or overlaps", arguments: sizes)
    func piecesTileTheWindow(size: CGSize) {
        let pieces = CraneGeometry(windowSize: size).pieces
        #expect(abs(pieces.map { CraneGeometry.area($0.outline) }.reduce(0, +) - size.width * size.height) < 1)
        for piece in pieces {
            #expect(CraneGeometry.area(piece.outline) > 0)
            for corner in piece.outline {
                #expect(abs(corner.x) <= size.width / 2 + 0.01 && abs(corner.y) <= size.height / 2 + 0.01)
            }
        }
    }

    @Test("every table has an entry for each panel, and one panel stays put")
    func tablesLineUp() {
        #expect(CraneGeometry.panels.count == 24)
        #expect(CraneGeometry.shading.count == 24)
        #expect(CraneGeometry.panels.filter { $0.hinge == nil }.count == 1)
        for panel in CraneGeometry.panels {
            #expect(panel.lines.count == panel.corners.count)
            #expect(panel.layers.count == CraneGeometry.steps.count)
            guard let hinge = panel.hinge else { continue }
            // It turns about an edge it really shares with its parent.
            for end in [hinge.from, hinge.to] {
                #expect(panel.corners.contains(end))
                #expect(CraneGeometry.panels[hinge.parent].corners.contains(end))
            }
        }
    }

    @Test("starts flat, exactly where the window was", arguments: sizes)
    func startsInPlace(size: CGSize) {
        let timeline = timeline(size)
        #expect(timeline.stage(at: 0).offset == .zero)
        for (outline, panel) in zip(timeline.outlines, timeline.panels(at: 0)) {
            for corner in outline {
                #expect(simd_length(place(corner, panel) - SIMD3(corner.x, corner.y, 0)) < 1e-6)
            }
        }
    }

    @Test("the paper left over is tucked flat behind the square before the first fold", arguments: sizes)
    func tucksIntoASquare(size: CGSize) {
        let timeline = timeline(size)
        let half = timeline.geometry.side / 2
        for (index, panel) in timeline.panels(at: timeline.tuckTime).enumerated() {
            for corner in timeline.outlines[index] {
                let p = place(corner, panel)
                #expect(abs(p.x) < half + 0.01 && abs(p.y) < half + 0.01 && abs(p.z) < 0.5)
                if timeline.geometry.pieces[index].tuck != nil { #expect(p.z < 0) }
            }
        }
    }

    @Test("the paper never shrinks", arguments: sizes)
    func neverShrinks(size: CGSize) {
        let timeline = timeline(size)
        for time in stride(from: 0, through: timeline.duration, by: 0.1) {
            for (outline, panel) in zip(timeline.outlines, timeline.panels(at: time)) {
                let length = simd_length(SIMD2(outline[0].x - outline[1].x, outline[0].y - outline[1].y))
                #expect(abs(simd_length(place(outline[0], panel) - place(outline[1], panel)) - length) < 1e-6)
            }
        }
    }

    @Test("once folded, every panel but the wings lies flat in a layer of its own")
    func foldsFlat() {
        let timeline = timeline(CGSize(width: 600, height: 600))
        let panels = timeline.panels(at: timeline.duration)
        let body = panels[0].transform.inverse
        var depths: [Double] = []
        for (panel, pose) in zip(CraneGeometry.panels, panels) where panel.hinge?.isWing != true {
            let local = body * pose.transform
            #expect(abs(abs(local.columns.2.z) - 1) < 1e-9)
            depths.append(local.columns.3.z)
        }
        depths.sort()
        for (a, b) in zip(depths, depths.dropFirst()) { #expect(b - a > 0.1 * 600 / 2500) }
    }

    @Test("the wings flap together in flight, but never while folding", arguments: sizes)
    func wingsFlapOnlyInFlight(size: CGSize) {
        for seed in 0..<20 as Range<UInt64> {
            let timeline = timeline(size, seed: seed)
            #expect(CraneTimeline.flap(at: 0) == 0)
            // Folding only ever opens them, once, up to where the design leaves them.
            let start = timeline.tuckTime + 1.66 - CraneTimeline.firstFold
            var last = 0.0
            for time in stride(from: start, through: timeline.flightStart, by: 0.01) {
                let angle = wings(timeline, at: time)[0]
                #expect(angle >= last - 0.001 && angle <= CraneTimeline.wingsOpen + 0.001)
                last = angle
            }

            var angles: [Double] = []
            for time in stride(from: timeline.flightStart, through: timeline.duration, by: 1.0 / 60) {
                let all = wings(timeline, at: time)
                for angle in all { #expect(abs(angle - all[0]) < 0.001) }
                #expect(abs(all[0] - (angles.last ?? last)) < 16, "jumps at \(time)")
                angles.append(all[0])
            }
            #expect(angles.max()! > 85 && angles.min()! < 31, "seed \(seed)")
            // Still beating as it leaves the screen.
            let end = angles.suffix(12)
            #expect(end.max()! - end.min()! > 15, "seed \(seed)")
        }
    }

    @Test("every random flight ends off the screen and never hits the viewer", arguments: sizes)
    func flightsAreSafe(size: CGSize) {
        for x in [0, 1512 - size.width] {
            for seed in 0..<100 as Range<UInt64> {
                let timeline = timeline(size, x: x, seed: seed)
                #expect(timeline.flight.duration <= FlightPath.longest)
                let centre = SIMD2<Double>(x + size.width / 2, 40 + size.height / 2)
                    + timeline.stage(at: timeline.duration).offset
                func corners(at time: Double) -> [SIMD3<Double>] {
                    zip(timeline.outlines, timeline.panels(at: time)).flatMap { outline, panel in
                        outline.map { place($0, panel) }
                    }
                }
                let end = corners(at: timeline.duration).map {
                    centre + SIMD2($0.x, $0.y) / (1 - $0.z / timeline.eyeDistance)
                }
                #expect(
                    end.allSatisfy { $0.x > Self.canvas.width } || end.allSatisfy { $0.x < 0 }
                        || end.allSatisfy { $0.y > Self.canvas.height } || end.allSatisfy { $0.y < 0 },
                    "seed \(seed) is still on screen"
                )
                for part in 0...10 {
                    let time = timeline.flightStart + timeline.flight.duration * Double(part) / 10
                    let nearest = corners(at: time).map(\.z).max() ?? 0
                    #expect(nearest < min(timeline.reach, timeline.eyeDistance * 0.5), "seed \(seed)")
                }
            }
        }
    }

    @Test("its flights differ, and none turns fast enough to look like a glitch", arguments: sizes)
    func turnsSlowly(size: CGSize) {
        var ends = Set<Double>()
        for seed in 0..<100 as Range<UInt64> {
            let flight = timeline(size, x: 300, seed: seed).flight
            ends.insert(flight.pose(at: flight.duration).attitude.pitch)
            let turned = stride(from: 0, through: flight.duration, by: 1.0 / 60).map {
                FlightPath.rotation(cameraTilt: 0.262, flight.pose(at: $0).attitude)
            }
            for (later, earlier) in zip(turned.dropFirst(), turned) {
                let change = earlier.inverse * later
                let angle = 2 * atan2(simd_length(change.imag), abs(change.real))
                #expect(angle * 60 <= FlightPath.fastestTurn * 1.02, "seed \(seed)")
            }
        }
        #expect(ends.count > 50)
    }

    @Test("it is already moving when the wings would have finished opening")
    func leavesWithoutPausing() {
        for seed in 0..<50 as Range<UInt64> {
            let flight = timeline(CGSize(width: 600, height: 600), seed: seed).flight
            let opened = CraneTimeline.folded - CraneTimeline.designFlightStart
            let step = flight.pose(at: opened + 1.0 / 60).position - flight.pose(at: opened).position
            #expect(simd_length(step) > 2, "seed \(seed)")
        }
    }
}
