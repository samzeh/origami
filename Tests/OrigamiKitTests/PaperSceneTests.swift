import AppKit
import Testing

@testable import OrigamiKit

@Suite("Paper scene", .serialized)
@MainActor
struct PaperSceneTests {

    /// Waits up to six seconds for a condition to hold.
    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test("keeps itself alive while playing, then lets go", arguments: [
        CGSize(width: 200, height: 100), CGSize(width: 100, height: 100), CGSize(width: 80, height: 190),
    ])
    func livesUntilFinished(size: CGSize) async throws {
        // No GPU, no scene: the app fades the window out instead.
        guard PaperRenderer.gpu != nil else { return }
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        weak var playing: PaperScene?
        do {
            let scene = try #require(ClosingScenes.scene(
                image: image, windowFrame: CGRect(origin: CGPoint(x: 50, y: 50), size: size),
                canvasSize: CGSize(width: 400, height: 300)
            ) as? PaperScene)
            scene.play(speed: 2, on: NSScreen.main)
            playing = scene
        }
        // Straight away: on a busy machine even a short wait can outlast the scene.
        #expect(playing != nil)
        #expect(try await eventually { playing == nil })
    }
}
