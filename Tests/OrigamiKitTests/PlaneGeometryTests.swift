import CoreGraphics
import Testing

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

    @Test("every panel has creases and layers, and one panel stays put")
    func tablesLineUp() {
        #expect(PlaneGeometry.creases.count == 17)
        #expect(PlaneGeometry.creases == PlaneGeometry.creases.sorted())
        #expect(PlaneGeometry.panels.count == 16)
        #expect(PlaneGeometry.panels.filter { $0.fold == nil }.count == 1)
    }
}
