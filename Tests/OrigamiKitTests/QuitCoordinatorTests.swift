import CoreGraphics
import Foundation
import Testing

@testable import OrigamiKit

// Shared ordered log, so tests can assert that the overlay goes up BEFORE the app
// is told to quit — the ordering the whole illusion depends on.
private final class Recorder: @unchecked Sendable {
    private(set) var events: [String] = []
    func record(_ event: String) { events.append(event) }
}

private struct FakeCapturer: WindowCapturing, @unchecked Sendable {
    let recorder: Recorder
    let failure: (any Error)?

    func capture(_ window: WindowInfo) async throws -> WindowSnapshot {
        recorder.record("capture")
        if let failure { throw failure }
        let context = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return WindowSnapshot(
            image: context.makeImage()!,
            windowBounds: window.bounds,
            scale: 2,
            metrics: CaptureMetrics(enumerateWindows: .zero, buildFilter: .zero, captureImage: .zero)
        )
    }
}

private struct FakeTerminator: AppTerminating, @unchecked Sendable {
    let recorder: Recorder
    func terminate(pid: pid_t) -> Bool {
        recorder.record("terminate")
        return true
    }
}

/// Plays out a script, one step per look at whether the app is running. The last step stays.
@MainActor
private final class FakeProbe: AppProbing {
    struct Step {
        var running = true
        var frontmost = true
        /// Window ids on screen; 1 is the window being quit.
        var windows: [CGWindowID] = [1]
        var origin = CGPoint.zero
        /// Whether the window has been closed, rather than just being out of view.
        var closed = false
        var spaceChanges = 0
    }

    var steps: [Step]
    /// Before the app is asked to quit, only its window is there.
    private(set) var step = Step()
    let fullScreen: Bool

    init(_ steps: [Step], fullScreen: Bool) {
        self.steps = steps
        self.fullScreen = fullScreen
    }

    func isRunning(pid: pid_t) -> Bool {
        guard pid == 42 else { return false }
        if !steps.isEmpty { step = steps.count > 1 ? steps.removeFirst() : steps[0] }
        return step.running
    }
    func isFrontmost(pid: pid_t) -> Bool { step.frontmost }
    func windowExists(_ id: CGWindowID) -> Bool { !step.closed }
    /// Window 99 stands for the blank one macOS shows as a full-screen window closes.
    func fillsADisplay(_ window: WindowInfo) -> Bool { window.id == 99 }
    func isFullScreen(_ window: WindowInfo) -> Bool { fullScreen }
    /// Moves on to the next step once the window has closed or the app has exited, as nothing
    /// else asks by then.
    var spaceChanges: Int {
        if !step.running || step.closed { step = steps.count > 1 ? steps.removeFirst() : steps[0] }
        return step.spaceChanges
    }
    func visibleWindows(ofPID pid: pid_t) -> [WindowInfo] {
        guard pid == 42 else { return [] }
        return step.windows.map {
            WindowInfo(
                id: $0, ownerPID: pid, layer: 0,
                bounds: CGRect(origin: step.origin, size: CGSize(width: 400, height: 300)),
                alpha: 1, title: nil
            )
        }
    }
}

@MainActor
private final class FakeOverlay: OverlayPresenting {
    let recorder: Recorder
    private(set) var shownAt: [CGRect] = []
    init(recorder: Recorder) { self.recorder = recorder }
    private(set) var wasFullScreen = false
    func show(_ snapshot: WindowSnapshot, mainDisplayHeight: CGFloat, fullScreen: Bool) {
        wasFullScreen = fullScreen
        shownAt.append(snapshot.windowBounds)
        recorder.record("show")
    }
    var probe: FakeProbe?
    /// How often the Space had changed by the time it folded.
    private(set) var spaceChangesAtFold: Int?
    func foldAway() {
        spaceChangesAtFold = probe?.step.spaceChanges
        recorder.record("foldAway")
    }
    func dismiss() { recorder.record("dismiss") }
}

private struct CaptureFailed: Error {}

private func makeWindow(pid: pid_t = 42) -> WindowInfo {
    WindowInfo(
        id: 1, ownerPID: pid, layer: 0,
        bounds: CGRect(x: 0, y: 0, width: 400, height: 300), alpha: 1, title: "Doc"
    )
}

@MainActor
private func makeCoordinator(
    recorder: Recorder,
    captureFails: Bool = false,
    processDies: Bool = true,
    script: [FakeProbe.Step]? = nil,
    fullScreen: Bool = false
) -> (QuitCoordinator, FakeOverlay) {
    let overlay = FakeOverlay(recorder: recorder)
    let probe = FakeProbe(script ?? [.init(running: !processDies)], fullScreen: fullScreen)
    overlay.probe = probe
    var timing = QuitCoordinator.Timing()
    timing.sliding = .milliseconds(200)
    timing.closed = .milliseconds(20)
    timing.termination = .milliseconds(60)
    timing.answer = .milliseconds(800)
    timing.closing = .milliseconds(300)
    timing.poll = .milliseconds(2)
    timing.idlePoll = .milliseconds(2)
    let coordinator = QuitCoordinator(
        capturer: FakeCapturer(recorder: recorder, failure: captureFails ? CaptureFailed() : nil),
        terminator: FakeTerminator(recorder: recorder),
        probe: probe,
        overlay: overlay,
        mainDisplayHeight: 1000,
        timing: timing
    )
    return (coordinator, overlay)
}

@Suite("Quit coordinator", .serialized)
@MainActor
struct QuitCoordinatorTests {

    @Test("covers the window before telling the app to quit")
    func coversWindowBeforeQuitting() async {
        // If terminate ran first the window would vanish before the snapshot was up,
        // and the user would see it disappear.
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(recorder: recorder)

        _ = await coordinator.handleQuit(of: makeWindow())

        let show = recorder.events.firstIndex(of: "show")
        let terminate = recorder.events.firstIndex(of: "terminate")
        #expect(show != nil && terminate != nil)
        #expect(show! < terminate!)
    }

    @Test("folds the overlay away once the app has actually died")
    func foldsAwayWhenAppDies() async {
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(recorder: recorder, processDies: true)

        let outcome = await coordinator.handleQuit(of: makeWindow())

        #expect(outcome == .quit)
        #expect(recorder.events.contains("foldAway"))
        #expect(recorder.events.contains("dismiss") == false)
    }

    @Test("folds a full-screen window once the desktop is in view, whatever else flashes up")
    func foldsFullScreen() async {
        let recorder = Recorder()
        let gone = FakeProbe.Step(running: false, windows: [], closed: true)
        var arrived = gone
        arrived.spaceChanges = 1
        // The blank window, then one that is not even its size.
        let (coordinator, overlay) = makeCoordinator(recorder: recorder, script: [
            .init(), .init(windows: [99], closed: true), .init(windows: [99, 3], closed: true),
            gone, gone, gone, arrived,
        ], fullScreen: true)

        let outcome = await coordinator.handleQuit(of: makeWindow())

        #expect(outcome == .quit)
        #expect(overlay.wasFullScreen)
        #expect(overlay.spaceChangesAtFold == 1)
        #expect(recorder.events.contains("foldAway"))
        #expect(recorder.events.contains("dismiss") == false)
    }

    @Test("folds a full-screen window in place, though it slides away as it closes")
    func foldsFullScreenAfterAnswering() async {
        let recorder = Recorder()
        let (coordinator, overlay) = makeCoordinator(recorder: recorder, script: [
            .init(windows: [1, 2]), .init(), .init(windows: [99, 1], origin: CGPoint(x: 1099, y: 0)),
            .init(running: false, windows: [], closed: true),
            .init(running: false, windows: [], closed: true, spaceChanges: 1),
        ], fullScreen: true)

        let folded = await withCheckedContinuation { done in
            coordinator.onFollowEnded = { _, folded in done.resume(returning: folded) }
            Task { _ = await coordinator.handleQuit(of: makeWindow()) }
        }

        #expect(folded)
        #expect(overlay.wasFullScreen)
        #expect(overlay.spaceChangesAtFold == 1)
        #expect(overlay.shownAt.last?.origin == .zero)
    }

    @Test("folds once the window has closed, though the app takes its time to exit")
    func foldsBeforeSlowExit() async {
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(recorder: recorder, script: [
            .init(), .init(windows: [], closed: true),
        ])

        let outcome = await coordinator.handleQuit(of: makeWindow())

        #expect(outcome == .quit)
        #expect(recorder.events == ["capture", "show", "terminate", "foldAway"])
    }

    @Test("a window that is only hidden does not fold while its app is running")
    func hiddenWindowDoesNotFold() async {
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(recorder: recorder, script: [
            .init(), .init(windows: []),
        ])

        #expect(await coordinator.handleQuit(of: makeWindow()) == .aborted)
        #expect(recorder.events.contains("foldAway") == false)
    }

    @Test("dismisses the overlay when the app refuses to quit")
    func dismissesWhenAppSurvives() async {
        // A save dialog keeps the app alive. The snapshot must come straight down so
        // the real window and its sheet are visible again.
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(recorder: recorder, processDies: false)

        let outcome = await coordinator.handleQuit(of: makeWindow())

        #expect(outcome == .aborted)
        #expect(recorder.events.contains("dismiss"))
        #expect(recorder.events.contains("foldAway") == false)
    }

    @Test("still quits the app when the capture fails")
    func quitsAnywayWhenCaptureFails() async {
        // Cmd+Q must never become worse than it was: no snapshot, but the app
        // still quits.
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(recorder: recorder, captureFails: true)

        let outcome = await coordinator.handleQuit(of: makeWindow())

        #expect(outcome == .quitWithoutAnimation)
        #expect(recorder.events.contains("terminate"))
        #expect(recorder.events.contains("show") == false)
    }

    @Test("ignores a second quit while one is already in flight")
    func ignoresReentrantQuit() async {
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(recorder: recorder)

        async let first = coordinator.handleQuit(of: makeWindow())
        async let second = coordinator.handleQuit(of: makeWindow())
        let outcomes = await [first, second]

        #expect(outcomes.contains(.ignored))
        #expect(recorder.events.filter { $0 == "terminate" }.count == 1)
    }

    // MARK: - Apps that ask something first

    /// Quits, then waits for the follow-up to end. Returns whether it folded.
    private func quitAndFollow(
        _ script: [FakeProbe.Step]
    ) async -> (outcome: QuitCoordinator.Outcome, folded: Bool?, events: [String], shownAt: [CGRect]) {
        let recorder = Recorder()
        let (coordinator, overlay) = makeCoordinator(recorder: recorder, script: script)
        var folded: Bool?
        coordinator.onFollowEnded = { folded = $1 }
        let outcome = await coordinator.handleQuit(of: makeWindow())
        for _ in 0..<2000 where folded == nil { try? await Task.sleep(for: .milliseconds(5)) }
        return (outcome, folded, recorder.events, overlay.shownAt)
    }

    @Test("a question is uncovered at once, and the window folds when the answer lets it quit")
    func foldsAfterAnswer() async {
        let asking = FakeProbe.Step(windows: [2, 1], origin: CGPoint(x: 30, y: 40))
        let result = await quitAndFollow(
            [.init(), .init()] + Array(repeating: asking, count: 40)
                // Answered: its windows close, then it exits.
                + [.init(windows: [], closed: true), .init(windows: [], closed: true), .init(running: false, windows: [], closed: true)]
        )
        #expect(result.outcome == .asked)
        #expect(result.folded == true)
        #expect(result.events == ["capture", "show", "terminate", "dismiss", "show", "foldAway"])
        // Where the window was by then, not where it started.
        #expect(result.shownAt.last == CGRect(x: 30, y: 40, width: 400, height: 300))
    }

    @Test("an app that exits without closing its window first still folds")
    func foldsWhenExitIsSudden() async {
        let result = await quitAndFollow(
            Array(repeating: .init(windows: [2, 1]), count: 5) + [.init(running: false, windows: [])]
        )
        #expect(result.folded == true)
        #expect(result.events.suffix(2) == ["show", "foldAway"])
    }

    @Test("cancelling leaves the window alone")
    func cancelLeavesWindowAlone() async {
        let result = await quitAndFollow(Array(repeating: .init(windows: [2, 1]), count: 5) + [.init()])
        #expect(result.outcome == .asked)
        #expect(result.folded == false)
        #expect(result.events == ["capture", "show", "terminate", "dismiss"])
    }

    @Test("an app that asks inside its own window still folds if it quits soon after")
    func foldsAfterSlowQuit() async {
        let result = await quitAndFollow(
            Array(repeating: .init(), count: 60) + [.init(running: false, windows: [])]
        )
        #expect(result.outcome == .aborted)
        #expect(result.folded == true)
    }

    @Test("changing Space while it asks does not put a picture on the other one")
    func changingSpaceShowsNothing() async {
        let result = await quitAndFollow(
            Array(repeating: .init(windows: [2, 1]), count: 5)
                + Array(repeating: .init(frontmost: false, windows: []), count: 60)
                + [.init(running: false, frontmost: false, windows: [])]
        )
        #expect(result.folded == false)
        #expect(result.events == ["capture", "show", "terminate", "dismiss"])
    }

    @Test("a window that closes while its app stays open is not covered for long")
    func closedWindowIsNotCoveredForLong() async {
        let result = await quitAndFollow(
            Array(repeating: .init(windows: [2, 1]), count: 5) + [.init(windows: [], closed: true)]
        )
        #expect(result.folded == false)
        #expect(result.events == ["capture", "show", "terminate", "dismiss", "show", "dismiss"])
    }

    @Test("a hidden window is not covered")
    func hiddenWindowIsNotCovered() async {
        let result = await quitAndFollow(
            Array(repeating: .init(windows: [2, 1]), count: 5) + [.init(windows: [])]
        )
        #expect(result.folded == false)
        #expect(result.events == ["capture", "show", "terminate", "dismiss"])
    }

    @Test("Cmd+Q again does not cover the question, and other apps can still quit")
    func questionDoesNotBlockOthers() async {
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(recorder: recorder, script: [.init(windows: [2, 1])])
        #expect(await coordinator.handleQuit(of: makeWindow()) == .asked)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await coordinator.handleQuit(of: makeWindow()) == .ignored)
        // The app hears about it all the same.
        #expect(recorder.events.suffix(2) == ["dismiss", "terminate"])
        #expect(await coordinator.handleQuit(of: makeWindow(pid: 7)) == .quit)
        #expect(recorder.events.last == "foldAway")
    }
}
