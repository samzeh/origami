import CoreGraphics
import Foundation
import simd

/// A value over time. Each key's easing runs to the next key; the end values hold.
struct Track {
    enum Easing {
        case linear
        case cubic(Double, Double, Double, Double)

        /// The design's two curves.
        static let fold = Easing.cubic(0.65, 0, 0.35, 1)
        static let settle = Easing.cubic(0.22, 1, 0.36, 1)

        func callAsFunction(_ x: Double) -> Double {
            guard case .cubic(let x1, let y1, let x2, let y2) = self else { return x }
            func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
                let u = 1 - t
                return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
            }
            // x only ever rises with t, so bisection always finds it.
            var low = 0.0
            var high = 1.0
            for _ in 0..<30 {
                let middle = (low + high) / 2
                if bezier(middle, x1, x2) < x { low = middle } else { high = middle }
            }
            return bezier((low + high) / 2, y1, y2)
        }
    }

    let keys: [(time: Double, value: Double, easing: Easing)]

    init(_ keys: [(Double, Double, Easing)]) {
        self.keys = keys.map { (time: $0.0, value: $0.1, easing: $0.2) }
    }

    func value(at time: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if time <= first.time { return first.value }
        if time >= last.time { return last.value }
        let next = keys.firstIndex { $0.time > time }!
        let a = keys[next - 1]
        let b = keys[next]
        return a.value + (b.value - a.value) * a.easing((time - a.time) / (b.time - a.time))
    }
}

/// Where everything is at a given moment. Pure maths, so it can be tested without a GPU.
/// Angles, timing, easing and shading come from the Figma design (node 26:4), whose page
/// is upright; here it lies on its side, nose to the right. A tall window starts upright,
/// nose at the top, and turns on its side as it folds. The design shrinks the page
/// first and ends looking down on the plane; here the paper stays the window's own size
/// and the plane is seen almost from the side, nose towards the viewer. The flight,
/// different every time, is ours: see `FlightPath`.
struct PlaneTimeline: FoldingPaper {

    /// When the last fold and the camera come to rest.
    static let folded = 2.4
    /// A little before that, while they are easing to a stop, so the plane never hangs still.
    static let flightStart = 2.2
    var duration: Double { Self.flightStart + flight.duration }

    /// The design spends its first 0.45s shrinking the page. With no shrink that is only
    /// the shadow appearing, so it is played in this long instead.
    static let opening = 0.2
    private static let designOpening = 0.45
    /// How long the whole thing takes to watch.
    var playingTime: Double { duration - Self.designOpening + Self.opening }

    /// The moment on this timeline to show, given the time since playing began.
    static func time(afterPlaying elapsed: Double) -> Double {
        elapsed < opening
            ? elapsed / opening * designOpening : elapsed - opening + designOpening
    }

    func time(afterPlaying elapsed: Double) -> Double { Self.time(afterPlaying: elapsed) }

    let outlines: [[CGPoint]]
    let creaseLines: [[CreaseLine]]
    /// Paper coordinates are relative to the nose: in the middle of the right edge, or of
    /// the top edge for a tall window.
    let origin: SIMD2<Double>
    let shadowStyle = ShadowStyle(shift: SIMD2(6.98, -15.13), blur: 12.8)
    var reach: Double { sheetSize.width }

    /// The window as if lying on its side, so its width is always the plane's length.
    let sheetSize: CGSize
    /// How far a tall window is turned from the plane's own direction as it starts.
    private let startTurn: Double
    /// Lying down takes more room than standing up, so near the side of the screen the plane
    /// moves in this far as it turns.
    private let shiftIn: Double
    let flight: FlightPath

    private static let designLength = 838.0
    /// How far the viewer is from the page, in page lengths.
    private static let eyeLengths = 1.3889
    /// The middle of the finished plane, from its nose, in design units.
    private static let pivot = SIMD3(-360.806, 6.844, 0)

    /// Design units to points.
    var unit: Double { sheetSize.width / Self.designLength }
    var eyeDistance: Double { sheetSize.width * Self.eyeLengths }

    /// - Parameter seed: picks the flight; the same one always flies the same way.
    init(
        windowFrame: CGRect, canvasSize: CGSize, seed: UInt64 = .random(in: .min ... .max)
    ) {
        let isTall = windowFrame.height > windowFrame.width
        let length = max(windowFrame.width, windowFrame.height)
        sheetSize = CGSize(width: length, height: min(windowFrame.width, windowFrame.height))
        origin = isTall ? SIMD2(0.5, 0) : SIMD2(1, 0.5)
        startTurn = isTall ? .pi / 2 : 0
        let room = length / 2 ... max(length / 2, canvasSize.width - length / 2)
        shiftIn = isTall
            ? min(max(windowFrame.midX, room.lowerBound), room.upperBound) - windowFrame.midX : 0

        /// From the plane's direction to the window's.
        func onPaper(_ point: CGPoint) -> CGPoint {
            isTall ? CGPoint(x: -point.y, y: point.x) : point
        }
        let geometry = PlaneGeometry(windowSize: sheetSize)
        outlines = PlaneGeometry.panels.map { geometry.outline(of: $0).map(onPaper) }
        creaseLines = PlaneGeometry.panels.map { panel in
            [panel.from, panel.to].map {
                let end = onPaper(geometry.end(ofCrease: $0))
                return CreaseLine(point: .zero, direction: simd_normalize(SIMD2(Double(end.x), Double(end.y))))
            }
        }
        flight = FlightPath(
            setting: FlightPath.Setting(
                window: windowFrame, canvas: canvasSize, eyeDistance: length * Self.eyeLengths,
                length: length, box: Self.box(sheetSize),
                start: Self.middle(ofPlaneFor: length),
                offset: SIMD2(Self.slideX.value(at: Self.folded), Self.slideY.value(at: Self.folded))
                    * length / Self.designLength + SIMD2(shiftIn, 0),
                cameraTilt: Self.tilt.value(at: Self.folded),
                attitude: FlightPath.Attitude(
                    yaw: Self.yaw.value(at: Self.folded), pitch: Self.pitch.value(at: Self.folded), roll: 0
                )
            ),
            seed: seed
        )
    }

    /// Round the finished plane, from its middle, nose along x and wings raised towards y.
    private static func box(_ window: CGSize) -> [SIMD3<Double>] {
        let length = window.width
        let wing = window.height / 2
        return [-0.58 * length, 0.44 * length].flatMap { x in
            [-0.02 * length, wing].flatMap { y in [-wing, wing].map { SIMD3(x, y, $0) } }
        }
    }

    /// Relative to the window's centre. The camera, and the flight, turn it about here.
    private static func middle(ofPlaneFor length: Double) -> SIMD3<Double> {
        SIMD3(length / 2, 0, 0) + pivot * length / designLength
    }

    func stage(at time: Double) -> PaperStage {
        PaperStage(
            offset: SIMD2(Self.slideX.value(at: time), Self.slideY.value(at: time)) * unit
                + SIMD2(shiftIn * Self.turned.value(at: time), 0),
            shadow: Self.shadow.value(at: time)
        )
    }

    func panels(at time: Double) -> [PaperPanel] {
        // The camera is still settling as the flight begins, so add the flight's turns to it.
        let flown = flight.pose(at: time - Self.flightStart)
        let takeOff = flight.pose(at: 0)
        let attitude = FlightPath.Attitude(
            yaw: Self.yaw.value(at: time) + flown.attitude.yaw - takeOff.attitude.yaw,
            pitch: Self.pitch.value(at: time) + flown.attitude.pitch - takeOff.attitude.pitch,
            roll: flown.attitude.roll
        )
        // A tall window's paper points up; the plane's own coordinates point right.
        let toPlane = simd_double4x4.turn(-startTurn, SIMD3(0, 0, 1))
        let standing = startTurn * (1 - Self.turned.value(at: time))
        let sheet = simd_double4x4.turn(standing, SIMD3(0, 0, 1)) * .move(flown.position)
            * simd_double4x4(FlightPath.rotation(cameraTilt: Self.tilt.value(at: time), attitude))
            * .move(-Self.pivot * unit)

        // Each panel is carried by its parent, so work outwards from the fixed one.
        let all = PlaneGeometry.panels
        let fixed = PlaneGeometry.fixedPanel
        var mounts = [simd_double4x4](repeating: sheet, count: all.count)
        for index in Array((0..<fixed).reversed()) + Array((fixed + 1)..<all.count) {
            guard let parent = all[index].parent, let fold = all[index].fold else { continue }
            let axis = (all[index].crease - 90) * .pi / 180
            let angle = Track([
                (fold.start, 0, .fold), (fold.start + fold.duration, fold.angle, .linear),
            ]).value(at: time)
            // Negated: the design's y axis points down, ours up.
            mounts[index] = mounts[parent]
                * .turn(-angle * .pi / 180, SIMD3(cos(axis), sin(axis), 0))
        }

        return all.indices.map { index in
            let layer = Track(all[index].layers.map { ($0.time, $0.layer, .fold) }).value(at: time)
            let lift = layer * PlaneGeometry.layerGap * sheetSize.width
            let shading = PlaneShading.panels[index]
            return PaperPanel(
                transform: mounts[index] * .move(SIMD3(0, 0, lift)) * toPlane,
                frontShade: Track(shading.front.map { ($0.time, $0.opacity, .linear) }).value(at: time),
                backShade: Track(shading.back.map { ($0.time, $0.opacity, .linear) }).value(at: time),
                creases: SIMD4(Self.crease(index, at: time), Self.crease(index + 1, at: time), 0, 0)
            )
        }
    }

    private static func crease(_ index: Int, at time: Double) -> Double {
        guard index > 0, index < PlaneGeometry.creases.count - 1 else { return 0 }
        let start = PlaneGeometry.creaseTime(index)
        return Track([(start, 0, .linear), (start + 0.18, 0.36, .linear)]).value(at: time)
    }

    private static let shadow = Track([(0, 0, .settle), (0.45, 0.42, .linear)])
    /// How much of a tall window's quarter turn is done. It spans all the folding, and is over
    /// before the flight begins.
    private static let turned = Track([(0.45, 0, .fold), (flightStart, 1, .linear)])
    private static let slideX = Track([(1.8, 0, .fold), (folded, 23, .linear)])
    private static let slideY = Track([(1.8, 0, .fold), (folded, 55.3, .linear)])
    /// The camera looks down on the plane slightly, with its nose towards the viewer and up.
    private static let tilt = Track([(1.75, 0, .fold), (folded, 0.25, .linear)])
    private static let yaw = Track([(1.75, 0, .fold), (folded, -0.3, .linear)])
    private static let pitch = Track([(1.8, 0, .fold), (folded, 0.15, .linear)])
}
