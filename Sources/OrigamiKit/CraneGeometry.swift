import CoreGraphics
import Foundation
import simd

/// The crane's crease pattern. It only folds flat from a square, so the paper beyond the
/// largest centred square is first tucked behind it, as you would with a real sheet, and
/// then travels with whichever panels it lies against.
///
/// Points are relative to the window's centre, y up.
struct CraneGeometry {

    struct Hinge {
        let parent: Int
        /// The crease it turns about, as indices into `points`, and when it folds.
        let from: Int
        let to: Int
        let start: Double
        let end: Double
        /// Degrees, in the design's y-down space.
        let angle: Double
        /// The four wing panels open out again at the end.
        let isWing: Bool
    }

    struct Panel {
        /// Indices into `points`.
        let corners: [Int]
        /// When the crease along each edge appears; nil for the page's own edges.
        let lines: [Double?]
        let hinge: Hinge?
        /// Which paper layer it is in after each of `steps`: keeps stacked panels apart.
        let layers: [Double]
    }

    /// The design's folds: corner to corner, wings up, in half, neck, head.
    static let steps: [(start: Double, end: Double)] = [
        (0.4, 0.7), (0.73, 1.03), (0.97, 1.29), (1.32, 1.6), (1.62, 1.83),
    ]

    /// A strip of paper to be tucked behind one edge of the square. Only squarish windows
    /// become cranes, so it never reaches the middle.
    struct Tuck {
        /// Which way the edge faces.
        let outward: SIMD2<Double>
        /// From the centre to the square's edge.
        let edge: Double
        let width: Double

        /// Turns the strip by a share of its fold.
        func transform(progress: Double) -> simd_double4x4 {
            let axis = simd_cross(SIMD3(outward, 0), SIMD3(0, 0, -1))
            return .turn(progress * .pi, axis, about: SIMD3(outward * edge, 0))
        }
    }

    /// One piece of paper: a panel of the square, or part of a strip that lies behind one.
    struct Piece {
        let outline: [SIMD2<Double>]
        let panel: Int
        let tuck: Tuck?
    }

    let side: Double
    let tucks: [Tuck]
    let pieces: [Piece]

    init(windowSize: CGSize) {
        let side = min(windowSize.width, windowSize.height)
        self.side = side
        let isTall = windowSize.height > windowSize.width
        let excess = (max(windowSize.width, windowSize.height) - side) / 2
        let outward = isTall ? SIMD2<Double>(0, 1) : SIMD2<Double>(1, 0)
        tucks = excess <= 0 ? [] : [outward, -outward].map {
            Tuck(outward: $0, edge: side / 2, width: excess)
        }

        let square = Self.panels.map { panel in
            Self.anticlockwise(panel.corners.map { Self.point($0, side: side) })
        }
        pieces = square.enumerated().map { Piece(outline: $1, panel: $0, tuck: nil) }
            + tucks.flatMap { tuck in
                // Unfold the part of each panel with paper behind it, to find that paper.
                let unfold = tuck.transform(progress: 1).inverse
                return square.enumerated().compactMap { panel, outline -> Piece? in
                    let covered = Self.clip(outline, along: tuck.outward, beyond: tuck.edge - tuck.width)
                    guard covered.count > 2 else { return nil }
                    let paper = covered.map { corner in
                        let p = unfold * SIMD4(corner.x, corner.y, 0, 1)
                        return SIMD2(p.x, p.y)
                    }
                    return Piece(outline: Self.anticlockwise(paper), panel: panel, tuck: tuck)
                }
            }
    }

    static func point(_ index: Int, side: Double) -> SIMD2<Double> {
        let p = points[index] / designSide - 0.5
        return SIMD2(p.x, -p.y) * side
    }

    static func area(_ outline: [SIMD2<Double>]) -> Double {
        zip(outline, outline.dropFirst() + outline.prefix(1))
            .map { ($0.x * $1.y - $1.x * $0.y) / 2 }.reduce(0, +)
    }

    private static func anticlockwise(_ outline: [SIMD2<Double>]) -> [SIMD2<Double>] {
        area(outline) < 0 ? outline.reversed() : outline
    }

    /// Keeps the part of a convex outline at least `limit` along a direction.
    private static func clip(
        _ outline: [SIMD2<Double>], along direction: SIMD2<Double>, beyond limit: Double
    ) -> [SIMD2<Double>] {
        var kept: [SIMD2<Double>] = []
        for (a, b) in zip(outline, outline.dropFirst() + outline.prefix(1)) {
            let from = simd_dot(a, direction) - limit
            let to = simd_dot(b, direction) - limit
            if from >= 0 { kept.append(a) }
            if (from > 0 && to < 0) || (from < 0 && to > 0) { kept.append(a + (b - a) * from / (from - to)) }
        }
        return area(kept) > 1e-6 ? kept : []
    }
}
