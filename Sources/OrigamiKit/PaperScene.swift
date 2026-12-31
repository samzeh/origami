import AppKit
import QuartzCore

/// Folds a window's picture into a paper plane or crane, then flies it off the screen.
@MainActor
final class PaperScene: ClosingScene {

    var layer: CALayer { metalLayer }
    /// The first Metal frame can take a moment to appear.
    let hold: TimeInterval = 0.08
    var duration: TimeInterval { hold + paper.playingTime }

    private let metalLayer = CAMetalLayer()
    private let renderer: PaperRenderer
    private let paper: any FoldingPaper
    private var ticker: Ticker?
    private var started: CFTimeInterval = 0
    private var speed = 1.0

    /// Nil when there is no usable GPU.
    init?(image: CGImage, paper: any FoldingPaper, windowFrame: CGRect, canvasSize: CGSize) {
        // The capture is at the display's own density, so match it.
        let scale = max(1, (CGFloat(image.width) / max(1, windowFrame.width)).rounded())
        guard
            let gpu = PaperRenderer.gpu,
            let renderer = PaperRenderer(
                image: image, paper: paper, windowFrame: windowFrame, canvasSize: canvasSize,
                pixelScale: scale
            )
        else { return nil }
        self.renderer = renderer
        self.paper = paper
        metalLayer.device = gpu.device
        metalLayer.pixelFormat = PaperRenderer.pixelFormat
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.isOpaque = false
        metalLayer.contentsScale = scale
        metalLayer.frame = CGRect(origin: .zero, size: canvasSize)
        metalLayer.drawableSize = CGSize(
            width: (canvasSize.width * scale).rounded(), height: (canvasSize.height * scale).rounded()
        )
    }

    func play(speed: Double, on screen: NSScreen?) {
        self.speed = speed
        started = CACurrentMediaTime()
        draw()
        // Deliberately strong: nothing else holds the scene once it is playing, and without
        // it the paper freezes on its first frame. `draw` lets go when the flight ends.
        ticker = Ticker(screen: screen) { self.draw() }
    }

    private func draw() {
        let elapsed = (CACurrentMediaTime() - started) * speed
        if elapsed > duration {
            ticker?.stop()
            ticker = nil
        }
        guard
            let drawable = metalLayer.nextDrawable(),
            let commands = renderer.encode(
                at: paper.time(afterPlaying: elapsed - hold), into: drawable.texture)
        else { return }
        commands.present(drawable)
        commands.commit()
    }
}

/// Calls back once per screen refresh until stopped.
@MainActor
private final class Ticker: NSObject {
    private var link: CADisplayLink?
    private let tick: @MainActor () -> Void

    init(screen: NSScreen?, tick: @escaping @MainActor () -> Void) {
        self.tick = tick
        super.init()
        link = (screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(fire))
        link?.add(to: .main, forMode: .common)
    }

    /// The link keeps its target alive, so this must be called to let go of it.
    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func fire() { tick() }
}
