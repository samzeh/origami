import AppKit
import QuartzCore

/// An animation that takes a window's picture off the screen.
@MainActor
public protocol ClosingScene {
    /// Covers the whole canvas; add this to a host layer.
    var layer: CALayer { get }
    /// Time at rest before anything moves, while the scene's panel takes over from the
    /// snapshot's.
    var hold: TimeInterval { get }
    /// From start to nothing left on screen, including the hold.
    var duration: TimeInterval { get }
    /// Starts it, at a multiple of normal speed.
    func play(speed: Double, on screen: NSScreen?)
}

public enum ClosingScenes {
    /// Windows this much longer one way than the other become a plane; squarer ones a crane.
    public static let planeAspect: CGFloat = 1.3

    public static func becomesPlane(_ size: CGSize) -> Bool {
        min(size.width, size.height) > 0
            && max(size.width, size.height) / min(size.width, size.height) > planeAspect
    }

    /// Compiles the shaders ahead of time, so the first quit does not wait.
    @MainActor
    public static func prepare() { _ = PaperRenderer.gpu }

    /// Nothing when there is no usable GPU to draw it with.
    ///
    /// - Parameter windowFrame: where the window sits in the canvas, origin bottom-left.
    @MainActor
    public static func scene(
        image: CGImage, windowFrame: CGRect, canvasSize: CGSize
    ) -> (any ClosingScene)? {
        let paper: any FoldingPaper = becomesPlane(windowFrame.size)
            ? PlaneTimeline(windowFrame: windowFrame, canvasSize: canvasSize)
            : CraneTimeline(windowFrame: windowFrame, canvasSize: canvasSize)
        return PaperScene(
            image: image, paper: paper, windowFrame: windowFrame, canvasSize: canvasSize
        )
    }
}
