import AppKit
import CoreGraphics
import QuartzCore

/// A panel that refuses focus and refuses to move, so the swap doesn't shift focus
/// or let the window be dragged.
private final class NonFocusingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Draws a captured window image into its own bounds with Core Graphics. Kept in a
/// non-flipped view, the system `CGContext.draw(_:in:)` renders images right-side-up.
private final class SnapshotView: NSView {
    var cgImage: CGImage?

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let cgImage else { return }
        context.draw(cgImage, in: bounds)
    }
}

/// Lays a captured window back over the screen, in the same place, at the same
/// size, so that replacing the real window with its picture is invisible.
@MainActor
public final class SnapshotOverlay {

    public let panel: NSPanel
    private let snapshotView: SnapshotView
    /// A faint wash used only for debugging
    public let tintView: NSView

    /// The size, in points, at which the snapshot is currently drawn.
    public var snapshotSize: CGSize { snapshotView.frame.size }

    public var isVisible: Bool { panel.isVisible }

    /// Hides the slide back to the desktop when a full-screen window closes: the same picture,
    /// on black, over the whole display.
    private lazy var fullScreenCover = Self.makeFullScreenCover()

    /// Wash the snapshot red when shown, so the swap is visible while developing.
    public var debugTint = false

    /// Drives whichever ending is playing. Cancelled by the next `show`, so an old
    /// ending can never take down a new snapshot.
    private var endingTimer: Timer?

    private static let fadeDuration: TimeInterval = 0.35

    public init() {
        panel = NonFocusingPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        // Transparent and borderless, so the captured window's rounded corners stay
        // rounded instead of being filled in and squared off.
        panel.isOpaque = false
        panel.backgroundColor = .clear

        // The capture has no shadow, so AppKit draws one; the panel's exact size and
        // shape make the system shadow match the window's without hand-tuning.
        panel.hasShadow = true

        // Above all ordinary app windows. `.popUpMenu` sits over app content and is
        // composited the normal, scaled way (unlike `.screenSaver`).
        panel.level = .popUpMenu

        // Present on whichever Space the window was on, and alongside full-screen
        // apps rather than being banished to its own desktop.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        // Receive mouse events and do nothing with them. Click-through would hand a
        // drag to the real titlebar still sitting underneath during the hand-off.
        panel.ignoresMouseEvents = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false

        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        // The snapshot, drawn into its own bounds with Core Graphics.
        snapshotView = SnapshotView(frame: .zero)

        // Debug wash, layered over the snapshot.
        tintView = NSView(frame: .zero)
        tintView.wantsLayer = true
        tintView.layer?.backgroundColor = CGColor(red: 1, green: 0, blue: 0, alpha: 0.18)
        tintView.isHidden = true

        let hostView = NSView(frame: .zero)
        hostView.addSubview(snapshotView)
        hostView.addSubview(tintView)
        panel.contentView = hostView
    }

    /// Positions the panel over the window and shows it immediately.
    /// `mainDisplayHeight` is injected (not read from AppKit) so placement is testable.
    public func show(
        _ snapshot: WindowSnapshot,
        mainDisplayHeight: CGFloat,
        tinted: Bool = false,
        fullScreen: Bool = false,
        screens: [ScreenGeometry] = SystemScreens.current()
    ) {
        cancelEnding()

        // Placed from the window's own bounds (Core Graphics coordinates), flipped
        // into AppKit's bottom-left space.
        let frame = Geometry.appKitFrame(
            fromCGWindowBounds: snapshot.windowBounds,
            mainDisplayHeight: mainDisplayHeight
        )
        let bounds = CGRect(origin: .zero, size: frame.size)

        panel.alphaValue = 1
        panel.setFrame(frame, display: false)
        panel.contentView?.frame = bounds
        snapshotView.frame = bounds
        tintView.frame = bounds

        snapshotView.cgImage = snapshot.image
        snapshotView.needsDisplay = true

        tintView.isHidden = !tinted

        // Show without activating Origami Close, which would move focus.
        panel.orderFrontRegardless()

        // Recompute the shadow against the snapshot's alpha, so it follows the
        // window's rounded corners rather than a bare rectangle.
        panel.invalidateShadow()

        if fullScreen, let screen = Geometry.screen(for: frame, screens: screens) {
            let (cover, picture) = fullScreenCover
            cover.setFrame(screen.frame, display: false)
            picture.frame = frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            picture.cgImage = snapshot.image
            picture.needsDisplay = true
            cover.orderFrontRegardless()
            Spaces.shared.holdStill(cover)
            isFullScreenCovered = true
        } else {
            hideFullScreenCover()
        }
    }

    private var isFullScreenCovered = false

    private func hideFullScreenCover() {
        guard isFullScreenCovered else { return }
        fullScreenCover.panel.orderOut(nil)
        isFullScreenCovered = false
    }

    private static func makeFullScreenCover() -> (panel: NSPanel, picture: SnapshotView) {
        let panel = NonFocusingPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        // Black, like the strip beside the camera above a full-screen window.
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let picture = SnapshotView(frame: .zero)
        let host = NSView(frame: .zero)
        host.addSubview(picture)
        panel.contentView = host
        return (panel, picture)
    }

    /// Folds the snapshot up and takes it off the screen. The paper moves outside the
    /// window's bounds, so this plays in its own panel covering the window's display.
    /// - Parameter duration: stretches or squeezes the whole animation; nil is normal speed.
    public func foldAway(
        duration: TimeInterval? = nil,
        screens: [ScreenGeometry] = SystemScreens.current(),
        completion: @escaping @Sendable () -> Void = {}
    ) {
        cancelEnding()
        let frame = panel.frame
        guard
            let image = snapshotView.cgImage,
            let screen = Geometry.screen(for: frame, screens: screens)
        else {
            dismiss()
            completion()
            return
        }

        guard let scene = ClosingScenes.scene(
            image: image,
            windowFrame: frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY),
            canvasSize: screen.frame.size
        ) else {
            fadeOut(duration: Self.fadeDuration, completion: completion)
            return
        }
        let foldPanel = Self.makeFoldPanel(frame: screen.frame, scene: scene)
        let speed = scene.duration / max(0.01, duration ?? scene.duration)
        foldPanel.orderFrontRegardless()
        // It plays over whatever the user does next, even swiping to another Space.
        Spaces.shared.holdStill(foldPanel)
        scene.play(speed: speed, on: NSScreen.screens.first { $0.frame == screen.frame })
        CATransaction.flush()

        // The fold starts out identical to the snapshot, so remove the snapshot only
        // once the fold has had time to appear above it.
        endingTimer = Timer.scheduledTimer(withTimeInterval: scene.hold / speed, repeats: false) { _ in
            MainActor.assumeIsolated { self.dismiss() }
        }
        // Not cancelled by `show`: this panel is separate, so it can finish on its own.
        Timer.scheduledTimer(withTimeInterval: scene.duration / speed, repeats: false) { _ in
            MainActor.assumeIsolated {
                foldPanel.orderOut(nil)
                completion()
            }
        }
    }

    private static func makeFoldPanel(frame: CGRect, scene: any ClosingScene) -> NSPanel {
        let panel = NonFocusingPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        // The app is gone and this covers the display, so let clicks through.
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let host = NSView(frame: CGRect(origin: .zero, size: frame.size))
        host.wantsLayer = true
        host.layer?.addSublayer(scene.layer)
        panel.contentView = host
        return panel
    }

    /// Fades the overlay out without folding, for when Reduce Motion is on or there is no
    /// usable GPU. Uses a run-loop timer because an accessory app's window animator
    /// never fires.
    public func fadeOut(duration: TimeInterval, completion: @escaping @Sendable () -> Void) {
        cancelEnding()
        hideFullScreenCover()

        let start = Date()
        endingTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { _ in
            MainActor.assumeIsolated {
                let progress = min(1, Date().timeIntervalSince(start) / duration)
                self.panel.alphaValue = 1 - progress

                guard progress >= 1 else { return }
                self.dismiss()
                completion()
            }
        }
    }

    private func cancelEnding() {
        endingTimer?.invalidate()
        endingTimer = nil
    }

    public func dismiss() {
        cancelEnding()
        hideFullScreenCover()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }
}

extension SnapshotOverlay: OverlayPresenting {
    public func show(_ snapshot: WindowSnapshot, mainDisplayHeight: CGFloat, fullScreen: Bool) {
        show(
            snapshot, mainDisplayHeight: mainDisplayHeight, tinted: debugTint, fullScreen: fullScreen
        )
    }

    public func foldAway() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            fadeOut(duration: Self.fadeDuration) {}
        } else {
            foldAway(duration: nil)
        }
    }
}
