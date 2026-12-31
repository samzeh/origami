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
    /// Whether it has a full-screen Space to itself. Once it closes, macOS slides back to the
    /// desktop.
    func isFullScreen(_ window: WindowInfo) -> Bool
    /// Goes up each time the display finishes sliding to another Space.
    var spaceChanges: Int { get }
}

/// What the coordinator needs from the overlay, so the state machine can be tested
/// without a window server.
@MainActor
public protocol OverlayPresenting: AnyObject {
    /// - Parameter fullScreen: keep it still, over the whole display, while the Spaces slide.
    func show(_ snapshot: WindowSnapshot, mainDisplayHeight: CGFloat, fullScreen: Bool)
    /// Plays the ending, then takes the overlay down.
    func foldAway()
    func dismiss()
}

/// Runs the swap: cover the window, ask the app to quit, then animate only once the
/// app has really gone. Every failure path still quits the app.
///
/// An app may ask something first ("Do you want to save?"). Then the cover comes straight
/// off, and the app is followed in the background, so it still folds if the answer lets it go.
@MainActor
public final class QuitCoordinator {

    public enum Outcome: Equatable, Sendable {
        /// App died, or closed its window and is finishing up unseen; the snapshot folded away.
        case quit
        /// App put up a window of its own, most likely a question; snapshot removed.
        case asked
        /// App is still running and showed nothing new; snapshot removed.
        case aborted
        /// Capture failed, so the app was quit with no snapshot at all.
        case quitWithoutAnimation
        /// A quit was already in flight, or this app is still waiting for an answer.
        case ignored
    }

    public struct Timing: Sendable {
        /// How long to wait for the app to exit before giving the window back.
        public var termination = Duration.milliseconds(1500)
        /// How long its window must have been closed to fold without waiting for the app to exit.
        /// Some, like Messages, take many seconds to finish up afterwards.
        public var closed = Duration.milliseconds(100)
        /// How long after a question goes away the app may take to exit. Longer than that and
        /// the answer was Cancel.
        public var answer = Duration.seconds(5)
        /// How long before its app exits a window may close and still fold.
        public var closing = Duration.milliseconds(800)
        /// How long after its app exits a full-screen window waits for the desktop to slide in.
        public var sliding = Duration.seconds(1)
        /// Stop following after this, however long the question stays open.
        public var longestFollow = Duration.seconds(600)
        public var poll = Duration.milliseconds(16)
        public var idlePoll = Duration.milliseconds(250)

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
        let isFullScreen: Bool
    }

    private struct Follow {
        let task: Task<Void, Never>
        let request: Request
    }
    private var follows: [pid_t: Follow] = [:]
    /// Called when a followed app exits (true) or is given up on (false).
    public var onFollowEnded: ((pid_t, Bool) -> Void)?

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
        if let follow = follows[pid] {
            // Its question is still on screen: do not cover that up again. The app still gets
            // to hear about it, as it would without us.
            if isAsking(follow.request) {
                _ = terminator.terminate(pid: pid)
                return .ignored
            }
            follow.task.cancel()
            follows[pid] = nil
        }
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
            known: Set(probe.visibleWindows(ofPID: pid).map(\.id)).union([window.id]),
            isFullScreen: probe.isFullScreen(window)
        )
        let spaceChanges = probe.spaceChanges

        // Cover the window before it can disappear, then ask the app to quit.
        overlay.show(
            snapshot, mainDisplayHeight: mainDisplayHeight, fullScreen: request.isFullScreen
        )
        _ = terminator.terminate(pid: pid)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timing.termination)
        var closedAt: ContinuousClock.Instant?
        while probe.isRunning(pid: pid) {
            let asking = isAsking(request)
            closedAt = probe.windowExists(window.id) ? nil : closedAt ?? clock.now
            if !asking, let closedAt, clock.now >= closedAt.advanced(by: timing.closed) { break }
            if asking || (closedAt == nil && clock.now >= deadline) {
                // Take the snapshot straight down, so the real window and whatever it is
                // asking are visible.
                overlay.dismiss()
                follow(request, snapshot: snapshot)
                return asking ? .asked : .aborted
            }
            try? await Task.sleep(for: timing.poll)
        }

        if request.isFullScreen { await desktopInView(since: spaceChanges) }
        overlay.foldAway()
        return .quit
    }

    /// Waits for the display to finish sliding from a full-screen window that has closed, so
    /// that it folds over the desktop.
    private func desktopInView(since changes: Int) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timing.sliding)
        while probe.spaceChanges == changes, clock.now < deadline {
            try? await Task.sleep(for: timing.poll)
        }
    }

    // MARK: - After a question

    /// Whether it has a window that was not there when it was asked to quit.
    private func isAsking(_ request: Request) -> Bool {
        hasQuestion(probe.visibleWindows(ofPID: request.window.ownerPID), request)
    }

    private func hasQuestion(_ windows: [WindowInfo], _ request: Request) -> Bool {
        // As a full-screen window closes, macOS puts others in its place for a moment. A
        // question comes while it is still there.
        if request.isFullScreen, !windows.contains(where: { $0.id == request.window.id }) { return false }
        return windows.contains { !request.known.contains($0.id) && !probe.fillsADisplay($0) }
    }

    private func follow(_ request: Request, snapshot: WindowSnapshot) {
        let pid = request.window.ownerPID
        let task = Task { [weak self] in
            guard let folded = await self?.watch(request, snapshot: snapshot) else { return }
            self?.follows[pid] = nil
            self?.onFollowEnded?(pid, folded)
        }
        follows[pid] = Follow(task: task, request: request)
    }

    /// Waits for the app to exit after all, and folds its window if it does. Returns nil if a
    /// newer quit took over.
    private func watch(_ request: Request, snapshot: WindowSnapshot) async -> Bool? {
        let window = request.window
        let pid = window.ownerPID
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: timing.longestFollow)
        // When the question was last on screen, and when the window itself was.
        var lastBusy = clock.now
        var lastSeen: ContinuousClock.Instant?
        // It may be moved while the question is up.
        var origin = snapshot.windowBounds.origin
        // A toolbar above the window is in the picture too.
        let above = window.bounds.minY - snapshot.windowBounds.minY
        // As of when the window was last on screen.
        var spaceChanges = probe.spaceChanges

        /// Once the window has closed, its picture stands in for it until the app exits.
        var isCovered = false
        func cover() {
            overlay.show(
                WindowSnapshot(
                    image: snapshot.image,
                    windowBounds: CGRect(origin: origin, size: snapshot.windowBounds.size),
                    scale: snapshot.scale, metrics: snapshot.metrics
                ),
                mainDisplayHeight: mainDisplayHeight, fullScreen: request.isFullScreen
            )
            isCovered = true
        }

        while !Task.isCancelled {
            // Another quit has taken the overlay, picture and all.
            if isCovered, isRunning { return false }
            let now = clock.now
            // Whether it was in view until just now.
            let isRecent = lastSeen.map { now < $0.advanced(by: timing.closing) } ?? false

            guard probe.isRunning(pid: pid) else {
                guard isRecent || isCovered, !isRunning else { return false }
                if !isCovered { cover() }
                if request.isFullScreen {
                    await desktopInView(since: spaceChanges)
                    // Another quit may have taken the overlay meanwhile.
                    if isRunning || Task.isCancelled { return false }
                }
                overlay.foldAway()
                return true
            }
            if isCovered, !isRecent {
                // It closed its window but is not exiting.
                overlay.dismiss()
                return false
            }

            let windows = probe.visibleWindows(ofPID: pid)
            let isFrontmost = probe.isFrontmost(pid: pid)
            if let seen = windows.first(where: { $0.id == window.id }) {
                // The blank window means full screen is sliding away, taking this one with it.
                if !windows.contains(where: { !request.known.contains($0.id) && probe.fillsADisplay($0) }) {
                    origin = CGPoint(x: seen.bounds.minX, y: seen.bounds.minY - above)
                }
                lastSeen = now
                spaceChanges = probe.spaceChanges
            } else if isRecent, !isCovered, !isRunning, !probe.windowExists(window.id) {
                cover()
            } else if !isFrontmost, !isCovered {
                // Left behind on another Space: a picture of it does not belong on this one.
                lastSeen = nil
            }
            // With another app in front, the question may just be waiting on another Space.
            if !isFrontmost || hasQuestion(windows, request) { lastBusy = now }

            if now >= end || now >= lastBusy.advanced(by: timing.answer) { return false }
            try? await Task.sleep(for: isFrontmost ? timing.poll : timing.idlePoll)
        }
        if isCovered, !isRunning { overlay.dismiss() }
        return nil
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

    public func isFullScreen(_ window: WindowInfo) -> Bool {
        guard Spaces.shared.isFullScreen else { return false }
        // Two apps can share a full-screen Space, side by side.
        return SystemScreens.current().contains {
            $0.frame.minX == window.bounds.minX && $0.frame.width == window.bounds.width
        }
    }

    public var spaceChanges: Int { Spaces.shared.changes }

    private static func isOnADisplay(_ bounds: CGRect) -> Bool {
        var count: UInt32 = 0
        // If the displays cannot be read, trust the window list.
        guard CGGetDisplaysWithRect(bounds, 0, nil, &count) == .success else { return true }
        return count > 0
    }
}
