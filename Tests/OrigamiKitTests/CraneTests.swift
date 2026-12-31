import CoreGraphics
import Testing

@testable import OrigamiKit

@Suite("Crane")
struct CraneTests {

    /// The squarish windows that become cranes: square, barely off square, and the widest
    /// and tallest, large and small.
    static let sizes = [
        CGSize(width: 619, height: 619), CGSize(width: 780, height: 600), CGSize(width: 600, height: 601),
        CGSize(width: 700, height: 905), CGSize(width: 230, height: 298), CGSize(width: 260, height: 200),
    ]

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
}
