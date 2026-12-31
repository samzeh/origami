import AppKit
import OrigamiKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    /// Apps whose quitting we never touch. Finder's Cmd+Q does not quit it anyway, and
    /// intercepting our own would make the app impossible to quit.
    private static let excludedBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.loginwindow",
    ]

    private let overlay = SnapshotOverlay()
    private let locator = WindowLocator(listing: CoreGraphicsWindowListing())
    private var statusItem: NSStatusItem?
    private let dockMenu = DockMenu()
    private var tap: HotkeyTap?
    private var coordinator: QuitCoordinator?
    private var isEnabled = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator = QuitCoordinator(
            capturer: ScreenCaptureKitCapturer(),
            terminator: RunningApplicationTerminator(),
            probe: SystemAppProbe(),
            overlay: overlay,
            mainDisplayHeight: SystemScreens.mainDisplayHeight()
        )
        ClosingScenes.prepare()
        setUpMenuBar()
        requestScreenRecordingIfNeeded()
        startTap()
    }

    /// Capture needs Screen Recording, which is a different grant from Accessibility.
    /// Without it the snapshot fails and the app just quits with no animation.
    private func requestScreenRecordingIfNeeded() {
        guard !CGPreflightScreenCaptureAccess() else { return }
        // It only takes effect once the app has been restarted.
        CGRequestScreenCaptureAccess()
    }

    func applicationWillTerminate(_ notification: Notification) {
        tap?.stop()
    }

    // MARK: - Menu bar

    private func setUpMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = menuBarIcon()
        item.menu = buildMenu()
        statusItem = item
    }

    /// The app's own icon, in color. It has a clear margin, so this draws it about 18 points wide.
    private func menuBarIcon() -> NSImage? {
        let icon = NSImage(named: NSImage.applicationIconName)?.copy() as? NSImage
        icon?.size = NSSize(width: 22, height: 22)
        icon?.accessibilityDescription = "Origami"
        return icon
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        let toggle = NSMenuItem(
            title: "Fold windows on ⌘Q", action: #selector(toggleEnabled), keyEquivalent: ""
        )
        toggle.target = self
        toggle.state = isEnabled ? .on : .off
        menu.addItem(toggle)

        menu.addItem(.separator())

        if !HotkeyTap.isTrusted {
            let grant = NSMenuItem(
                title: "Grant Accessibility access…",
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            grant.target = self
            menu.addItem(grant)
            menu.addItem(.separator())
        }

        let status = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit Origami", action: #selector(quit), keyEquivalent: "q"
        )
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    private func statusLine() -> String {
        if !HotkeyTap.isTrusted { return "Needs Accessibility access" }
        if !CGPreflightScreenCaptureAccess() { return "Needs Screen Recording access" }
        return tap?.isRunning == true ? "Watching for ⌘Q" : "Not watching"
    }

    private func refreshMenu() {
        statusItem?.menu = buildMenu()
    }

    @objc private func toggleEnabled() {
        isEnabled.toggle()
        refreshMenu()
    }

    @objc private func openAccessibilitySettings() {
        HotkeyTap.promptForTrust()
        let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        if let url { NSWorkspace.shared.open(url) }
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - The tap

    private func startTap() {
        let tap = HotkeyTap(
            decide: { [weak self] in self?.windowToFold() },
            handler: { [weak self] window in self?.beginQuit(of: window) },
            click: { [weak self] point in self?.quitFromDock(at: point) ?? false }
        )
        do {
            try tap.start()
            self.tap = tap
        } catch {
            // Without the tap we simply never intercept; Cmd+Q behaves normally.
        }
        refreshMenu()
    }

    /// The cheap synchronous check that runs inside the tap callback. Returning nil
    /// lets the keystroke through untouched.
    private func windowToFold() -> WindowInfo? {
        guard isEnabled, let app = FrontmostApplication.current() else { return nil }
        return windowToFold(of: app)
    }

    private func windowToFold(of app: FrontmostApplication.Identity) -> WindowInfo? {
        isExcluded(app) ? nil : try? locator.frontmostWindow(ofPID: app.pid)
    }

    /// If the mouse is choosing Quit in an app's Dock menu, folds that app's window instead.
    /// An app with no window in view is left to quit as usual.
    private func quitFromDock(at point: CGPoint) -> Bool {
        guard isEnabled, let item = dockMenu.quitItem(at: point), let window = windowToFold(of: item.app)
        else { return false }
        // Not from here: the Dock is still waiting to hear about this click.
        Task {
            dockMenu.close(item)
            beginQuit(of: window)
        }
        return true
    }

    private func isExcluded(_ app: FrontmostApplication.Identity) -> Bool {
        if app.pid == ProcessInfo.processInfo.processIdentifier { return true }
        guard let bundleID = app.bundleIdentifier else { return false }
        return Self.excludedBundleIDs.contains(bundleID)
    }

    private func beginQuit(of window: WindowInfo) {
        guard let coordinator else { return }
        coordinator.mainDisplayHeight = SystemScreens.mainDisplayHeight()
        Task { _ = await coordinator.handleQuit(of: window) }
    }
}
