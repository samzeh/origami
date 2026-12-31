import CoreGraphics
import Foundation

/// The plane's crease pattern: 16 panels between creases that all fan out from the
/// nose. Taken from the Figma design, but built from angles so it fits any wide window.
///
/// The nose is the middle of the window's right edge. Points are relative to it, y up.
/// Crease angles are the design's: 0 runs up the right edge, 90 is the keel (straight
/// back along the window's middle), 180 runs down the right edge.
struct PlaneGeometry {

    struct Fold {
        /// Seconds from the start of the design's timeline.
        let start: Double
        let duration: Double
        /// Degrees, about the crease pointing towards the nose.
        let angle: Double
    }

    struct Panel {
        /// The wedge this panel fills, in crease angles.
        let from: Double
        let to: Double
        /// The panel it is hinged to; nil for the fixed one.
        let parent: Int?
        /// The crease it turns about, and how.
        let crease: Double
        let fold: Fold?
        /// Which paper layer it ends up in at each step: keeps stacked panels apart.
        let layers: [(time: Double, layer: Double)]
    }

    /// Half the angle of the body left below the wings.
    static let bodyAngle = 3.503
    /// The gap between stacked layers, as a fraction of the window's length. Far smaller
    /// than the design's 1/720, which left a visible slit along the wings.
    static let layerGap = 1.0 / 6000

    /// Creases in order. The wing line, reflected through each earlier fold, lands at
    /// four places per side, which is why the odd angles come in symmetric pairs.
    static let creases: [Double] = {
        let half = [bodyAngle, 22.5, 45 - bodyAngle, 45, 45 + bodyAngle, 67.5, 90 - bodyAngle]
        return [0] + half + [90] + half.reversed().map { 180 - $0 } + [180]
    }()

    static let fixedPanel = 7

    static let panels: [Panel] = (0..<16).map { index in
        let isUpper = index <= fixedPanel
        let crease = isUpper ? creases[index + 1] : creases[index]
        return Panel(
            from: creases[index],
            to: creases[index + 1],
            parent: index == fixedPanel ? nil : (isUpper ? index + 1 : index - 1),
            crease: crease,
            fold: folds[index],
            layers: layers[index]
        )
    }

    private static func corner(_ angle: Double) -> Fold { Fold(start: 0.45, duration: 0.4, angle: angle) }
    private static func side(_ angle: Double) -> Fold { Fold(start: 0.9, duration: 0.4, angle: angle) }
    private static func wing(_ angle: Double) -> Fold { Fold(start: 1.85, duration: 0.5, angle: angle) }

    /// The design opens the wings nearly flat, at 84 degrees. Stopping short of that leaves
    /// them raised in a V.
    private static let wingAngle = 65.0

    /// The design turns the six inner wing creases the other way, which swings those flaps
    /// up through the wings. These signs keep each flap flat against the panel it is
    /// folded onto: out with the wing, then back in beside the body.
    private static let folds: [Fold?] = [
        wing(-wingAngle), side(-180), wing(wingAngle), corner(180), wing(-wingAngle), side(180), wing(wingAngle),
        nil,
        Fold(start: 1.35, duration: 0.45, angle: 180),
        wing(-wingAngle), side(-180), wing(wingAngle), corner(-180), wing(-wingAngle), side(180), wing(wingAngle),
    ]

    /// Both panels either side of a wing crease lie in the same layer.
    private static let layers: [[(time: Double, layer: Double)]] = {
        let upper: [[(time: Double, layer: Double)]] = [
            [(0.9, 0), (1.3, -2)],
            [(0.9, 0), (1.3, 1)],
            [(0.45, 0), (0.85, 1), (0.9, 1), (1.3, 0)],
            [(0.45, 0), (0.85, 1), (0.9, 1), (1.3, 3)],
        ]
        // The lower half also moves when the plane is folded in two.
        let folded: [Double] = [5, -6, 7, -4]
        let lower = zip(upper, folded).map { track, last in
            track + [(time: 1.35, layer: track.last!.layer), (time: 1.8, layer: last)]
        }
        return upper.flatMap { [$0, $0] } + lower.reversed().flatMap { [$0, $0] }
    }()

    let length: CGFloat
    let halfHeight: CGFloat

    init(windowSize: CGSize) {
        length = windowSize.width
        halfHeight = windowSize.height / 2
    }

    /// Where a crease leaves the window.
    func end(ofCrease angle: Double) -> CGPoint {
        let radians = (angle + 90) * .pi / 180
        let direction = CGPoint(x: min(0, cos(radians)), y: sin(radians))
        let toBack = direction.x < -1e-9 ? length / -direction.x : .infinity
        let toSide = abs(direction.y) > 1e-9 ? halfHeight / abs(direction.y) : .infinity
        let distance = min(toBack, toSide)
        return CGPoint(x: direction.x * distance, y: direction.y * distance)
    }

    /// The panel's outline, starting at the nose.
    func outline(of panel: Panel) -> [CGPoint] {
        let cornerAngle = 90 - atan2(halfHeight, length) * 180 / .pi
        var points = [CGPoint.zero, end(ofCrease: panel.from)]
        if panel.from < cornerAngle, cornerAngle < panel.to {
            points.append(CGPoint(x: -length, y: halfHeight))
        }
        if panel.from < 180 - cornerAngle, 180 - cornerAngle < panel.to {
            points.append(CGPoint(x: -length, y: -halfHeight))
        }
        points.append(end(ofCrease: panel.to))
        return points
    }

    /// When a crease's line shows: just as the paper starts folding along it.
    static func creaseTime(_ index: Int) -> Double {
        switch index {
        case 4, 12: 0.45
        case 2, 6, 10, 14: 0.9
        case 8: 1.35
        default: 1.85
        }
    }
}
