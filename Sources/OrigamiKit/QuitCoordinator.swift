import AppKit
import CoreGraphics
import Foundation

/// Asks an application to quit, the same way Cmd+Q does.
public protocol AppTerminating: Sendable {
    func terminate(pid: pid_t) -> Bool
}

/// What can be seen of another app from outside, at this instant.
@MainActor
public protocol AppProbing {
    func isRunning(pid: pid_t) -> Bool
    func isFrontmost(pid: pid_t) -> Bool
    /// Its windows on the current Space, big enough to be something the user could read.
    func visibleWindows(ofPID pid: pid_t) -> [WindowInfo]
    /// False once a window is closed for good; true if it is only hidden or on another Space.
    func windowExists(_ id: CGWindowID) -> Bool
    /// Whether it is as big as a whole display, menu bar included.
    func fillsADisplay(_ window: WindowInfo) -> Bool
}

/// What the coordinator needs from the overlay, so the state machine can be tested
/// without a window server.
@MainActor
public protocol OverlayPresenting: AnyObject {
    func show(_ snapshot: WindowSnapshot, mainDisplayHeight: CGFloat)
    /// Plays the ending, then takes the overlay down.
    func foldAway()
    func dismiss()
}

/// Runs the swap: cover the window, ask the app to quit, then animate only once the
/// app has really gone. Every failure path still quits the app.
///
/// An app may ask something first ("Do you want to save?"). Then the cover comes straight off.
@MainActor
public final class QuitCoordinator {

    public enum Outcome: Equatable, Sendable {
        /// App died; the snapshot folded away.
        case quit
        /// App put up a window of its own, most likely a question; snapshot removed.
        case asked
        /// App is still running and showed nothing new; snapshot removed.
        case aborted
        /// Capture failed, so the app was quit with no snapshot at all.
        case quitWithoutAnimation
        /// A quit was already in flight.
        case ignored
    }

    public struct Timing: Sendable {
        /// How long to wait for the app to exit before giving the window back.
        public var termination = Duration.milliseconds(1500)
        public var poll = Duration.milliseconds(16)

        public init() {}
    }

    private let capturer: any WindowCapturing
    private let terminator: any AppTerminating
    private let probe: any AppProbing
    private let overlay: any OverlayPresenting
    private let timing: Timing
    private var isRunning = false

    /// An app that has been asked to quit.
    private struct Request {
        let window: WindowInfo
        /// All the windows it had at the time.
        let known: Set<CGWindowID>
    }

    /// Re-read before each quit, so attaching or rearranging displays is picked up.
    public var mainDisplayHeight: CGFloat

    public init(
        capturer: any WindowCapturing,
        terminator: any AppTerminating,
        probe: any AppProbing,
        overlay: any OverlayPresenting,
        mainDisplayHeight: CGFloat,
        timing: Timing = Timing()
    ) {
        self.capturer = capturer
        self.terminator = terminator
        self.probe = probe
        self.overlay = overlay
        self.mainDisplayHeight = mainDisplayHeight
        self.timing = timing
    }

    public func handleQuit(of window: WindowInfo) async -> Outcome {
        guard !isRunning else { return .ignored }
        let pid = window.ownerPID
        isRunning = true
        defer { isRunning = false }

        // Capture first. If this fails there is no snapshot to show, but the user
        // still pressed Cmd+Q, so the app must quit regardless.
        let snapshot: WindowSnapshot
        do {
            snapshot = try await capturer.capture(window)
        } catch {
            _ = terminator.terminate(pid: pid)
            return .quitWithoutAnimation
        }

        let request = Request(
            window: window,
            known: Set(probe.visibleWindows(ofPID: pid).map(\.id)).union([window.id])
        )

        // Cover the window before it can disappear, then ask the app to quit.
        overlay.show(snapshot, mainDisplayHeight: mainDisplayHeight)
        _ = terminator.terminate(pid: pid)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timing.termination)
        while probe.isRunning(pid: pid) {
            let asking = isAsking(request)
            if asking || clock.now >= deadline {
                // Take the snapshot straight down, so the real window and whatever it is
                // asking are visible.
                overlay.dismiss()
                return asking ? .asked : .aborted
            }
            try? await Task.sleep(for: timing.poll)
        }

        overlay.foldAway()
        return .quit
    }

    /// Whether it has a window that was not there when it was asked to quit.
    private func isAsking(_ request: Request) -> Bool {
        // As a full-screen window closes, macOS puts a blank one in its place for a moment.
        probe.visibleWindows(ofPID: request.window.ownerPID).contains {
            !request.known.contains($0.id) && !probe.fillsADisplay($0)
        }
    }
}

/// Terminates via `NSRunningApplication`, which posts the same quit Apple event
/// Cmd+Q does, so apps get their normal save prompts.
public struct RunningApplicationTerminator: AppTerminating {
    public init() {}

    public func terminate(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return app.terminate()
    }
}

/// Asks the workspace and the window server.
public struct SystemAppProbe: AppProbing {
    private let listing: any WindowListing

    public init(listing: any WindowListing = CoreGraphicsWindowListing()) {
        self.listing = listing
    }

    public func isRunning(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return !app.isTerminated
    }

    public func isFrontmost(pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    public func visibleWindows(ofPID pid: pid_t) -> [WindowInfo] {
        let windows = (try? listing.onScreenWindows()) ?? []
        return windows.filter {
            // Changing Space slides windows far off every display while still listing them.
            $0.ownerPID == pid && $0.alpha > 0 && Self.isOnADisplay($0.bounds)
                && $0.bounds.width >= WindowLocator.minimumWindowSize.width
                && $0.bounds.height >= WindowLocator.minimumWindowSize.height
        }
    }

    public func windowExists(_ id: CGWindowID) -> Bool {
        let found = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
        return found?.isEmpty == false
    }

    public func fillsADisplay(_ window: WindowInfo) -> Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &displays, &count) == .success else { return false }
        // By size alone: it may be sliding away.
        return displays.prefix(Int(count)).map { CGDisplayBounds($0).size }.contains {
            window.bounds.width >= $0.width && window.bounds.height >= $0.height
        }
    }

    private static func isOnADisplay(_ bounds: CGRect) -> Bool {
        var count: UInt32 = 0
        // If the displays cannot be read, trust the window list.
        guard CGGetDisplaysWithRect(bounds, 0, nil, &count) == .success else { return true }
        return count > 0
    }
}
