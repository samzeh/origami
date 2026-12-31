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
        /// Window ids on screen; 1 is the window being quit.
        var windows: [CGWindowID] = [1]
    }

    var steps: [Step]
    /// Before the app is asked to quit, only its window is there.
    private(set) var step = Step()

    init(_ steps: [Step]) { self.steps = steps }

    func isRunning(pid: pid_t) -> Bool {
        step = steps.count > 1 ? steps.removeFirst() : steps[0]
        return step.running
    }
    func isFrontmost(pid: pid_t) -> Bool { true }
    func windowExists(_ id: CGWindowID) -> Bool { true }
    /// Window 99 stands for the blank one macOS shows as a full-screen window closes.
    func fillsADisplay(_ window: WindowInfo) -> Bool { window.id == 99 }
    func visibleWindows(ofPID pid: pid_t) -> [WindowInfo] {
        step.windows.map {
            WindowInfo(
                id: $0, ownerPID: pid, layer: 0,
                bounds: CGRect(x: 0, y: 0, width: 400, height: 300), alpha: 1, title: nil
            )
        }
    }
}

@MainActor
private final class FakeOverlay: OverlayPresenting {
    let recorder: Recorder
    init(recorder: Recorder) { self.recorder = recorder }
    func show(_ snapshot: WindowSnapshot, mainDisplayHeight: CGFloat) { recorder.record("show") }
    func foldAway() { recorder.record("foldAway") }
    func dismiss() { recorder.record("dismiss") }
}

private struct CaptureFailed: Error {}

private func makeWindow() -> WindowInfo {
    WindowInfo(
        id: 1, ownerPID: 42, layer: 0,
        bounds: CGRect(x: 0, y: 0, width: 400, height: 300), alpha: 1, title: "Doc"
    )
}

@MainActor
private func makeCoordinator(
    recorder: Recorder,
    captureFails: Bool = false,
    processDies: Bool = true,
    script: [FakeProbe.Step]? = nil
) -> (QuitCoordinator, FakeOverlay) {
    let overlay = FakeOverlay(recorder: recorder)
    var timing = QuitCoordinator.Timing()
    timing.termination = .milliseconds(60)
    timing.poll = .milliseconds(2)
    let coordinator = QuitCoordinator(
        capturer: FakeCapturer(recorder: recorder, failure: captureFails ? CaptureFailed() : nil),
        terminator: FakeTerminator(recorder: recorder),
        probe: FakeProbe(script ?? [.init(running: !processDies)]),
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

    @Test("a question is uncovered at once")
    func uncoversQuestion() async {
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(
            recorder: recorder, script: [.init(), .init(windows: [2, 1])]
        )

        #expect(await coordinator.handleQuit(of: makeWindow()) == .asked)
        #expect(recorder.events == ["capture", "show", "terminate", "dismiss"])
    }

    @Test("the blank window as full screen closes is not a question")
    func blankWindowIsNotAQuestion() async {
        let recorder = Recorder()
        let (coordinator, _) = makeCoordinator(
            recorder: recorder, script: [.init(), .init(windows: [99]), .init(running: false, windows: [])]
        )

        #expect(await coordinator.handleQuit(of: makeWindow()) == .quit)
        #expect(recorder.events.last == "foldAway")
    }
}
