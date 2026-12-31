import CoreGraphics
import Foundation
import simd

/// Where every piece of the crane is at a given moment. Angles, timing, easing and shading
/// come from the Figma design (node 26:1738), which shrinks the page first; here the paper
/// stays the window's own size. The tuck that makes the window square and the flight
/// (`FlightPath`) are ours.
struct CraneTimeline: FoldingPaper {

    /// In design time: the first fold, and when the wings have opened.
    static let firstFold = 0.4
    static let folded = 2.1
    /// As the head is finished, while the wings are still opening, so it never hangs still.
    static let designFlightStart = 1.85

    let geometry: CraneGeometry
    let flight: FlightPath
    /// Nothing to tuck behind a square window.
    let tuckTime: Double
    var flightStart: Double { tuckTime + Self.designFlightStart - Self.firstFold }
    var duration: Double { flightStart + flight.duration }

    let outlines: [[CGPoint]]
    let creaseLines: [[CreaseLine]]
    let origin = SIMD2(0.5, 0.5)
    let shadowStyle = ShadowStyle(shift: SIMD2(0, -17.88), blur: 13.07)
    let reach: Double
    var unit: Double { geometry.side / CraneGeometry.designSide }
    var eyeDistance: Double { geometry.side * Self.eyeSides }

    var playingTime: Double { duration }
    func time(afterPlaying elapsed: Double) -> Double { elapsed }

    /// How far the viewer is from the page, in sides of the square.
    private static let eyeSides = 2.2222
    /// Paper thickness, as a fraction of the side.
    private static let layerGap = 1.0 / 2500
    /// The middle of the finished crane, from the page's, in design units.
    private static let pivot = SIMD3(78.407, -142.37, 0)

    /// - Parameter seed: picks the flight; the same one always flies the same way.
    init(
        windowFrame: CGRect, canvasSize: CGSize, seed: UInt64 = .random(in: .min ... .max)
    ) {
        let geometry = CraneGeometry(windowSize: windowFrame.size)
        self.geometry = geometry
        tuckTime = geometry.tucks.isEmpty ? 0 : 0.4
        reach = max(windowFrame.width, windowFrame.height)
        outlines = geometry.pieces.map { $0.outline.map { CGPoint(x: $0.x, y: $0.y) } }
        creaseLines = geometry.pieces.map { piece in
            guard piece.tuck == nil else { return [] }
            let corners = CraneGeometry.panels[piece.panel].corners.map {
                CraneGeometry.point($0, side: geometry.side)
            }
            return corners.indices.map { index in
                let next = corners[(index + 1) % corners.count]
                return CreaseLine(point: corners[index], direction: simd_normalize(next - corners[index]))
            }
        }

        // A box round the finished crane, before the camera and the flight turn it, with
        // room for its wings anywhere in their beat.
        let unit = geometry.side / CraneGeometry.designSide
        let level = Self.levelling(at: Self.folded, unit: unit)
        let poses = [Self.wingsHighest, Self.wingsOpen, Self.wingsLowest].flatMap { opening in
            zip(CraneGeometry.panels, Self.mounts(
                at: Self.folded, side: geometry.side, flap: opening - Self.wingsOpen, on: level
            ))
        }
        let corners = poses.flatMap { panel, mount in
            panel.corners.map { index -> SIMD3<Double> in
                let corner = CraneGeometry.point(index, side: geometry.side)
                let p = mount * SIMD4(corner.x, corner.y, 0, 1)
                return SIMD3(p.x, p.y, p.z)
            }
        }
        let low = corners.reduce(corners[0], simd_min)
        let high = corners.reduce(corners[0], simd_max)
        flight = FlightPath(
            setting: FlightPath.Setting(
                window: windowFrame, canvas: canvasSize, eyeDistance: geometry.side * Self.eyeSides,
                length: geometry.side,
                box: [low.x, high.x].flatMap { x in
                    [low.y, high.y].flatMap { y in [low.z, high.z].map { SIMD3(x, y, $0) } }
                },
                start: Self.pivot * unit,
                offset: SIMD2(Self.slideX.value(at: Self.folded), Self.slideY.value(at: Self.folded)) * unit,
                cameraTilt: Self.tilt.value(at: Self.folded),
                attitude: FlightPath.Attitude(yaw: Self.yaw.value(at: Self.folded), pitch: 0, roll: 0)
            ),
            seed: seed
        )
    }

    /// The design's time for a moment on this timeline.
    private func designTime(_ time: Double) -> Double { time - tuckTime + Self.firstFold }

    func stage(at time: Double) -> PaperStage {
        let design = designTime(time)
        return PaperStage(
            offset: SIMD2(Self.slideX.value(at: design), Self.slideY.value(at: design)) * unit,
            shadow: Self.shadow.value(at: time)
        )
    }

    func panels(at time: Double) -> [PaperPanel] {
        let design = designTime(time)
        // The camera is still settling as the flight begins, so add the flight's turns to it.
        let flown = flight.pose(at: time - flightStart)
        let takeOff = flight.pose(at: 0).attitude
        let attitude = FlightPath.Attitude(
            yaw: Self.yaw.value(at: design) + flown.attitude.yaw - takeOff.yaw,
            pitch: flown.attitude.pitch - takeOff.pitch,
            roll: flown.attitude.roll
        )
        let sheet = simd_double4x4.move(flown.position)
            * simd_double4x4(FlightPath.rotation(cameraTilt: Self.tilt.value(at: design), attitude))
            * Self.levelling(at: design, unit: unit)
        let mounts = Self.mounts(
            at: design, side: geometry.side, flap: Self.flap(at: time - flightStart), on: sheet
        )
        let square = zip(CraneGeometry.panels, mounts)
            .enumerated().map { index, pair in
                let (panel, mount) = pair
                let shading = CraneGeometry.shading[index]
                var lines = SIMD4<Double>.zero
                for (edge, start) in panel.lines.enumerated() {
                    guard let start else { continue }
                    lines[edge] = Track([(start, 0, .linear), (start + 0.18, 0.45, .linear)]).value(at: design)
                }
                return PaperPanel(
                    transform: mount, frontShade: Self.shade(shading.front, at: design),
                    backShade: Self.shade(shading.back, at: design), creases: lines
                )
            }

        let tucked = tuckTime > 0 ? Track([(0, 0, .fold), (tuckTime, 1, .linear)]).value(at: time) : 1
        return geometry.pieces.map { piece in
            let panel = square[piece.panel]
            guard let tuck = piece.tuck else { return panel }
            // Close behind its panel: folded panels come within an eighth of a layer. It is
            // face down, so its picture is lit like its panel's back.
            let behind = -0.05 * Self.layerGap * geometry.side
            return PaperPanel(
                transform: panel.transform * .move(SIMD3(0, 0, behind * tucked))
                    * tuck.transform(progress: tucked),
                frontShade: panel.backShade * tucked, backShade: panel.frontShade,
                creases: .zero
            )
        }
    }

    /// How much further open the wings are than at rest, in degrees, a given time into the
    /// flight. The beat starts from rest and builds up, so there is no jump.
    static func flap(at time: Double) -> Double {
        guard time > 0 else { return 0 }
        let beats = beatsPerSecond * (time < 0.25 ? time * time / 0.5 : time - 0.125)
        let middle = (wingsHighest + wingsLowest) / 2
        let swing = (wingsLowest - wingsHighest) / 2
        // Begin at the point of the beat where the wings already are, on the way down.
        let start = acos((middle - wingsOpen) / swing)
        return middle - swing * cos(start + beats * 2 * .pi) - wingsOpen
    }

    /// Places each panel of the square, given the sheet's own position.
    private static func mounts(
        at design: Double, side: Double, flap: Double, on sheet: simd_double4x4
    ) -> [simd_double4x4] {
        let all = CraneGeometry.panels
        var mounts = [simd_double4x4?](repeating: nil, count: all.count)
        // Each panel is carried by its parent.
        func mount(_ index: Int) -> simd_double4x4 {
            if let done = mounts[index] { return done }
            guard let hinge = all[index].hinge else {
                mounts[index] = sheet
                return sheet
            }
            var keys: [(Double, Double, Track.Easing)] = [
                (hinge.start, 0, .fold), (hinge.end, hinge.angle, .linear),
            ]
            if hinge.isWing {
                keys += [(1.66, hinge.angle, .settle), (folded, hinge.angle * (180 - wingsOpen) / 180, .linear)]
            }
            let from = CraneGeometry.point(hinge.from, side: side)
            let to = CraneGeometry.point(hinge.to, side: side)
            // Negated: the design's y axis points down, ours up.
            var degrees = Track(keys).value(at: design)
            if hinge.isWing { degrees -= flap * (hinge.angle < 0 ? -1 : 1) }
            let angle = -degrees * .pi / 180
            let placed = mount(hinge.parent)
                * .turn(angle, simd_normalize(SIMD3(to - from, 0)), about: SIMD3(from, 0))
            mounts[index] = placed
            return placed
        }
        let steps = CraneGeometry.steps.map { Track([($0.start, 0, .fold), ($0.end, 1, .linear)]).value(at: design) }
        return all.indices.map { index in
            var layer = 0.0
            var last = 0.0
            for (next, done) in zip(all[index].layers, steps) {
                layer += (next - last) * done
                last = next
            }
            return mount(index) * .move(SIMD3(0, 0, layer * layerGap * side))
        }
    }

    /// Turns the crane level, nose to the right, about its middle.
    private static func levelling(at design: Double, unit: Double) -> simd_double4x4 {
        .turn(level.value(at: design), SIMD3(0, 0, 1)) * .move(-pivot * unit)
    }

    private static func shade(_ keys: [Double], at time: Double) -> Double {
        let shade = Track(stride(from: 0, to: keys.count, by: 2).map { (keys[$0], keys[$0 + 1], .linear) })
        return min(darkest, shade.value(at: time))
    }

    /// The design goes to 0.72 on sides it never shows. Turning in flight shows them, so
    /// they stop at the plane's darkest.
    private static let darkest = 0.36

    /// Degrees between each wing and the body: 0 is folded up flat against it. The design
    /// opens them this far; the beat in flight is ours.
    static let wingsOpen = 30.0
    static let wingsHighest = 20.0
    static let wingsLowest = 90.0
    private static let beatsPerSecond = 3.0

    private static let shadow = Track([(0, 0, .settle), (0.3, 0.3, .linear)])
    /// The design's slide, without its shrink.
    private static let slideX = Track([(1.03, 0, .fold), (1.6, 37.7, .linear)])
    private static let slideY = Track([(1.03, 0, .fold), (1.6, 114.5, .linear)])
    private static let level = Track([(0.97, 0, .fold), (1.6, 0.314, .linear)])
    private static let tilt = Track([(1.66, 0, .settle), (folded, 0.262, .linear)])
    private static let yaw = Track([(1.66, 0, .settle), (folded, -0.628, .linear)])
}
