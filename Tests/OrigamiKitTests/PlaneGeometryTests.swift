import AppKit
import CoreGraphics
import Testing
import simd

@testable import OrigamiKit

private func area(_ points: [CGPoint]) -> CGFloat {
    var sum: CGFloat = 0
    for (a, b) in zip(points, points.dropFirst() + [points[0]]) { sum += a.x * b.y - b.x * a.y }
    return abs(sum) / 2
}

@Suite("Plane geometry")
struct PlaneGeometryTests {

    @Test("the panels cover the whole window, with no gaps", arguments: [
        CGSize(width: 838, height: 616), CGSize(width: 1465, height: 960),
        CGSize(width: 2400, height: 500),
    ])
    func panelsTileTheWindow(size: CGSize) {
        let geometry = PlaneGeometry(windowSize: size)
        let total = PlaneGeometry.panels.map { area(geometry.outline(of: $0)) }.reduce(0, +)
        #expect(abs(total - size.width * size.height) < 1)
    }

    @Test("creases meet the page's edge where the Figma design puts them")
    func matchesDesign() {
        // The design's page is upright, 616 x 838, so its x runs along our height.
        let geometry = PlaneGeometry(windowSize: CGSize(width: 838, height: 616))
        #expect(abs(geometry.end(ofCrease: 45).x + 308) < 0.5)
        #expect(abs(geometry.end(ofCrease: 67.5).x + 743.6) < 0.5)
        #expect(abs(geometry.end(ofCrease: 22.5).x + 127.6) < 0.5)
        #expect(abs(geometry.end(ofCrease: 90 - PlaneGeometry.bodyAngle).y - 51.3) < 0.5)
    }

    @Test("every panel has creases, layers and shading, and one panel stays put")
    func tablesLineUp() {
        #expect(PlaneGeometry.creases.count == 17)
        #expect(PlaneGeometry.creases == PlaneGeometry.creases.sorted())
        #expect(PlaneShading.panels.count == PlaneGeometry.panels.count)
        #expect(PlaneGeometry.panels.filter { $0.fold == nil }.count == 1)
    }

    @Test("wide and tall windows become planes; squarish ones do not")
    func onlyLongWindows() {
        #expect(ClosingScenes.becomesPlane(CGSize(width: 1465, height: 960)))
        #expect(ClosingScenes.becomesPlane(CGSize(width: 230, height: 408)))
        #expect(!ClosingScenes.becomesPlane(CGSize(width: 800, height: 1000)))
        #expect(!ClosingScenes.becomesPlane(CGSize(width: 0, height: 100)))
        #expect(!ClosingScenes.becomesPlane(CGSize(width: 1000, height: 1000)))
    }

    @Test("the page starts flat, exactly where the window was")
    func startsInPlace() {
        let window = CGRect(x: 100, y: 80, width: 1000, height: 600)
        let timeline = PlaneTimeline(windowFrame: window, canvasSize: CGSize(width: 1440, height: 900))
        #expect(timeline.stage(at: 0).offset == .zero)
        for panel in timeline.panels(at: 0) {
            let nose = panel.transform * SIMD4(0, 0, 0, 1)
            let back = panel.transform * SIMD4(-1000, 300, 0, 1)
            #expect(abs(nose.x - 500) < 1e-6 && abs(nose.y) < 1e-6 && abs(nose.z) < 1e-6)
            #expect(abs(back.x + 500) < 1e-6 && abs(back.y - 300) < 1e-6 && abs(back.z) < 1e-6)
        }
    }

    @Test("a tall window starts in place, then lies down as it folds")
    func tallWindowsTurn() {
        let window = CGRect(x: 0, y: 290, width: 230, height: 408)
        let timeline = PlaneTimeline(
            windowFrame: window, canvasSize: CGSize(width: 1512, height: 982), seed: 1
        )
        #expect(abs(timeline.outlines.map(area).reduce(0, +) - 230 * 408) < 1)
        #expect(timeline.stage(at: 0).offset == .zero)
        let start = corners(timeline, window, at: 0).points
        #expect(start.allSatisfy { window.insetBy(dx: -1e-6, dy: -1e-6).contains($0) })
        for corner in [
            CGPoint(x: 0, y: 290), CGPoint(x: 230, y: 290), CGPoint(x: 0, y: 698), CGPoint(x: 230, y: 698),
        ] {
            #expect(start.contains { hypot($0.x - corner.x, $0.y - corner.y) < 1e-6 })
        }

        /// The way the nose points, along the panel that never folds.
        func nose(_ time: Double) -> SIMD3<Double> {
            let fixed = timeline.panels(at: time)[PlaneGeometry.fixedPanel].transform
            let way = fixed * SIMD4(0, 1, 0, 0)
            return SIMD3(way.x, way.y, way.z)
        }
        #expect(simd_length(nose(0) - SIMD3(0, 1, 0)) < 1e-9)
        let headings = stride(from: 0, through: 1.75, by: 0.05).map { atan2(nose($0).y, nose($0).x) }
        for (later, earlier) in zip(headings.dropFirst(), headings) { #expect(later <= earlier + 1e-9) }
        #expect(headings.last! > 0 && headings.last! < 0.5)

        // By take-off it matches a wide window's plane, and is clear of the screen's edge.
        let wide = PlaneTimeline(
            windowFrame: CGRect(x: 300, y: 290, width: 408, height: 230),
            canvasSize: CGSize(width: 1512, height: 982), seed: 1
        ).panels(at: PlaneTimeline.flightStart)[PlaneGeometry.fixedPanel].transform * SIMD4(1, 0, 0, 0)
        #expect(simd_length(nose(PlaneTimeline.flightStart) - SIMD3(wide.x, wide.y, wide.z)) < 1e-9)
        #expect(corners(timeline, window, at: PlaneTimeline.flightStart).points.allSatisfy { $0.x > -20 })
    }

    @Test("the paper stays the window's size until it is folded in half")
    func neverShrinks() {
        let timeline = PlaneTimeline(
            windowFrame: CGRect(x: 100, y: 80, width: 1000, height: 600),
            canvasSize: CGSize(width: 1440, height: 900)
        )
        for time in stride(from: 0, through: 1.7, by: 0.05) {
            #expect(timeline.stage(at: time).offset == .zero)
            // The panel that never folds still reaches from the nose to the tail edge.
            let fixed = timeline.panels(at: time)[PlaneGeometry.fixedPanel].transform
            let nose = fixed * SIMD4(0, 0, 0, 1)
            let tail = fixed * SIMD4(-1000, 0, 0, 1)
            #expect(abs(nose.x - 500) < 1e-6 && abs(tail.x + 500) < 1e-6 && abs(nose.z) < 1)
        }
    }

    @Test("the opening plays quickly, then time runs normally")
    func shortOpening() {
        #expect(PlaneTimeline.time(afterPlaying: 0) == 0)
        #expect(abs(PlaneTimeline.time(afterPlaying: PlaneTimeline.opening) - 0.45) < 1e-9)
        let (window, canvas) = Self.places[0]
        let timeline = PlaneTimeline(windowFrame: window, canvasSize: canvas)
        #expect(abs(PlaneTimeline.time(afterPlaying: timeline.playingTime) - timeline.duration) < 1e-9)
    }

    /// Window and screen pairs covering small, large, left, right and full-screen windows.
    static let places: [(window: CGRect, canvas: CGSize)] = [
        (CGRect(x: 306, y: 127, width: 674, height: 408), CGSize(width: 1512, height: 982)),
        (CGRect(x: 0, y: 300, width: 500, height: 320), CGSize(width: 1512, height: 982)),
        (CGRect(x: 1000, y: 20, width: 500, height: 320), CGSize(width: 1512, height: 982)),
        (CGRect(x: 20, y: 20, width: 1300, height: 800), CGSize(width: 1440, height: 900)),
        (CGRect(x: 0, y: 0, width: 1512, height: 944), CGSize(width: 1512, height: 982)),
        (CGRect(x: 900, y: 500, width: 300, height: 200), CGSize(width: 2560, height: 1440)),
        // Tall: Calculator, both sides of the screen, and full height.
        (CGRect(x: 250, y: 290, width: 230, height: 408), CGSize(width: 1512, height: 982)),
        (CGRect(x: 0, y: 100, width: 230, height: 408), CGSize(width: 1512, height: 982)),
        (CGRect(x: 1282, y: 500, width: 230, height: 408), CGSize(width: 1512, height: 982)),
        (CGRect(x: 1000, y: 0, width: 500, height: 944), CGSize(width: 1512, height: 982)),
    ]

    /// Every corner of the plane on screen, and how near the viewer the nearest one is.
    private func corners(
        _ timeline: PlaneTimeline, _ window: CGRect, at time: Double
    ) -> (points: [CGPoint], nearest: Double) {
        let offset = timeline.stage(at: time).offset
        var nearest = -Double.infinity
        let points = zip(timeline.outlines, timeline.panels(at: time)).flatMap { outline, pose in
            outline.map { corner -> CGPoint in
                let p = pose.transform * SIMD4<Double>(Double(corner.x), Double(corner.y), 0, 1)
                nearest = max(nearest, p.z / timeline.sheetSize.width)
                let w = 1 - p.z / timeline.eyeDistance
                return CGPoint(
                    x: window.midX + offset.x + p.x / w, y: window.midY + offset.y + p.y / w
                )
            }
        }
        return (points, nearest)
    }

    @Test("every random flight ends off the screen, and never hits the viewer", arguments: places)
    func flightsAreSafe(window: CGRect, canvas: CGSize) {
        for seed in 0..<400 as Range<UInt64> {
            let timeline = PlaneTimeline(windowFrame: window, canvasSize: canvas, seed: seed)
            #expect(timeline.flight.duration <= FlightPath.longest)
            let end = corners(timeline, window, at: timeline.duration).points
            #expect(
                end.allSatisfy { $0.x > canvas.width } || end.allSatisfy { $0.x < 0 }
                    || end.allSatisfy { $0.y > canvas.height } || end.allSatisfy { $0.y < 0 },
                "seed \(seed) is still on screen"
            )
            for part in 0...20 {
                let time = PlaneTimeline.flightStart + timeline.flight.duration * Double(part) / 20
                #expect(corners(timeline, window, at: time).nearest < 0.95, "seed \(seed)")
            }
        }
    }

    @Test("the plane is already moving when the last fold ends, and only speeds up")
    func leavesWithoutPausing() {
        let (window, canvas) = Self.places[0]
        for seed in 0..<50 as Range<UInt64> {
            let flight = PlaneTimeline(windowFrame: window, canvasSize: canvas, seed: seed).flight
            let frames = stride(from: 0, through: flight.duration, by: 1.0 / 60)
                .map { flight.pose(at: $0).position }
            let steps = zip(frames.dropFirst(), frames).map { simd_length($0 - $1) }
            #expect(steps[Int((PlaneTimeline.folded - PlaneTimeline.flightStart) * 60)] > 2)
            for (later, earlier) in zip(steps.dropFirst(), steps) { #expect(later > earlier * 0.98) }
        }
    }

    @Test("a window hanging off any edge of the screen still gets a flight", arguments: [
        CGRect(x: 1500, y: 300, width: 560, height: 372), CGRect(x: 1460, y: 300, width: 600, height: 600),
        CGRect(x: 300, y: 975, width: 560, height: 372), CGRect(x: 300, y: -360, width: 560, height: 372),
        CGRect(x: -540, y: 300, width: 560, height: 372), CGRect(x: 5200, y: 380, width: 560, height: 372),
        CGRect(x: 5200, y: 380, width: 600, height: 600),
    ])
    func offscreenWindows(window: CGRect) {
        let canvas = CGSize(width: 1512, height: 982)
        for seed in 0..<40 as Range<UInt64> {
            let paper: any FoldingPaper = ClosingScenes.becomesPlane(window.size)
                ? PlaneTimeline(windowFrame: window, canvasSize: canvas, seed: seed)
                : CraneTimeline(windowFrame: window, canvasSize: canvas, seed: seed)
            for part in 0...20 {
                let panels = paper.panels(at: paper.time(afterPlaying: paper.playingTime * Double(part) / 20))
                #expect(panels.allSatisfy { $0.transform.determinant.isFinite })
            }
        }
    }

    @Test("each flight bends only one way, and turns round at most once", arguments: places)
    func turnsOnce(window: CGRect, canvas: CGSize) {
        for seed in 0..<100 as Range<UInt64> {
            let flight = PlaneTimeline(windowFrame: window, canvasSize: canvas, seed: seed).flight
            let poses = (0...100).map { flight.pose(at: flight.duration * Double($0) / 100).attitude }
            for angle in [\FlightPath.Attitude.yaw, \.pitch] {
                let steps = zip(poses.dropFirst(), poses).map { $0[keyPath: angle] - $1[keyPath: angle] }
                #expect(steps.allSatisfy { $0 > -1e-9 } || steps.allSatisfy { $0 < 1e-9 })
            }
            #expect(abs(poses.last!.yaw - poses[0].yaw) < 4)
            #expect(poses.allSatisfy { abs($0.roll) <= 0.75 })
        }
    }

    @Test("nothing ever turns fast enough to look like a glitch", arguments: places)
    func turnsSlowly(window: CGRect, canvas: CGSize) {
        for seed in 0..<200 as Range<UInt64> {
            let flight = PlaneTimeline(windowFrame: window, canvasSize: canvas, seed: seed).flight
            let turned = stride(from: 0, through: flight.duration, by: 1.0 / 60).map {
                FlightPath.rotation(cameraTilt: 0.25, flight.pose(at: $0).attitude)
            }
            for (later, earlier) in zip(turned.dropFirst(), turned) {
                let change = earlier.inverse * later
                let angle = 2 * atan2(simd_length(change.imag), abs(change.real))
                #expect(angle * 60 <= FlightPath.fastestTurn * 1.02, "seed \(seed)")
            }
        }
    }

    @Test("flights go off either way, climbing or sinking", arguments: places)
    func fliesEveryWay(window: CGRect, canvas: CGSize) {
        var left = 0, right = 0, up = 0, down = 0
        for seed in 0..<100 as Range<UInt64> {
            let flight = PlaneTimeline(windowFrame: window, canvasSize: canvas, seed: seed).flight
            let end = flight.pose(at: flight.duration).attitude
            if cos(end.yaw) > 0 { right += 1 } else { left += 1 }
            if end.pitch > 0 { up += 1 } else { down += 1 }
        }
        // A tiny window on a huge screen has too far to go to turn round in the time.
        let hasTime = canvas.width < 6 * max(window.width, window.height)
        #expect(left >= 20 || !hasTime, "\(left) of 100")
        #expect(min(right, up, down) >= 20, "right \(right), up \(up), down \(down)")
    }

    @Test("a seed repeats its flight; different seeds differ")
    func flightsVary() {
        let (window, canvas) = Self.places[0]
        func halfway(_ seed: UInt64) -> SIMD3<Double> {
            let flight = PlaneTimeline(windowFrame: window, canvasSize: canvas, seed: seed).flight
            return flight.pose(at: flight.duration / 2).position
        }
        #expect(halfway(1) == halfway(1))
        #expect(Set((0..<50 as Range<UInt64>).map { halfway($0).x }).count == 50)
    }

    @Test("folded flaps lie flat against the wing or body they are folded onto", arguments: [1.4, 1.8, 2.0, 2.2, 2.7])
    func flapsStayFlat(time: Double) {
        let timeline = PlaneTimeline(
            windowFrame: CGRect(x: 0, y: 0, width: 1000, height: 600),
            canvasSize: CGSize(width: 1440, height: 900)
        )
        let panels = timeline.panels(at: time).map(\.transform.columns.2)
        // Body and wing panels on each side, by index.
        for stack in [[7, 4, 3, 0], [6, 5, 2, 1], [8, 11, 12, 15], [9, 10, 13, 14]] {
            for index in stack.dropFirst() {
                #expect(abs(abs(simd_dot(panels[stack[0]], panels[index])) - 1) < 1e-9)
            }
        }
    }
}
