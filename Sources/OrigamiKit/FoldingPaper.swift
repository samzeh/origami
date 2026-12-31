import CoreGraphics
import simd

/// A sheet folding into something, at any moment. Pure maths, so it can be tested without
/// a GPU; `PaperRenderer` draws it.
protocol FoldingPaper {
    /// The flat pieces the window is cut into, anticlockwise with y up, in points. Convex.
    var outlines: [[CGPoint]] { get }
    /// The crease lines crossing or bordering each piece: up to four.
    var creaseLines: [[CreaseLine]] { get }
    /// Where paper coordinates start in the window's picture, as a fraction from its top left.
    var origin: SIMD2<Double> { get }
    /// Design units to points.
    var unit: Double { get }
    /// How far the viewer is from the page.
    var eyeDistance: Double { get }
    /// The furthest anything gets from the page towards the viewer.
    var reach: Double { get }
    var shadowStyle: ShadowStyle { get }

    /// How long the whole thing takes to watch.
    var playingTime: Double { get }
    /// The moment on the paper's own timeline to show, given the time since playing began.
    func time(afterPlaying elapsed: Double) -> Double
    func stage(at time: Double) -> PaperStage
    /// One for each outline.
    func panels(at time: Double) -> [PaperPanel]
}

struct CreaseLine {
    let point: SIMD2<Double>
    let direction: SIMD2<Double>
}

/// In design units.
struct ShadowStyle {
    let shift: SIMD2<Double>
    let blur: Double
}

struct PaperPanel {
    /// Paper coordinates to stage coordinates, where the origin is the window's centre, y
    /// is up and z points at the viewer.
    let transform: simd_double4x4
    let frontShade: Double
    let backShade: Double
    /// Opacity of the piece's crease lines, in order.
    let creases: SIMD4<Double>
}

struct PaperStage {
    /// Applied on screen, after perspective.
    let offset: SIMD2<Double>
    let shadow: Double
}

extension simd_double4x4 {
    static func move(_ by: SIMD3<Double>) -> simd_double4x4 {
        var matrix = matrix_identity_double4x4
        matrix.columns.3 = SIMD4(by, 1)
        return matrix
    }

    static func turn(_ angle: Double, _ axis: SIMD3<Double>) -> simd_double4x4 {
        simd_double4x4(simd_quatd(angle: angle, axis: axis))
    }

    /// A turn about a line that need not pass through the origin.
    static func turn(_ angle: Double, _ axis: SIMD3<Double>, about point: SIMD3<Double>) -> simd_double4x4 {
        move(point) * turn(angle, axis) * move(-point)
    }
}
