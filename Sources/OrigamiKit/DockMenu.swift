import AppKit
import ApplicationServices

/// Finds the Quit item in an app's Dock menu, through Accessibility.
@MainActor
public final class DockMenu {

    /// Quit, under the mouse, in the menu of a running app.
    public struct QuitItem {
        public let app: FrontmostApplication.Identity
        fileprivate let menu: AXUIElement
    }

    /// What the Dock calls Quit, in the user's language.
    private let quitTitle: String
    private let screen = AXUIElementCreateSystemWide()

    public init() {
        quitTitle = Self.quitTitle(languages: Locale.preferredLanguages) ?? "Quit"
        // Something stuck must not hold up the mouse.
        AXUIElementSetMessagingTimeout(screen, 0.1)
    }

    /// Nil unless the mouse is over it. This runs on every click, so anywhere but a Dock menu
    /// it only looks at the window list.
    public func quitItem(at point: CGPoint) -> QuitItem? {
        // Holding Option turns it into Force Quit, which is left alone.
        guard
            !CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate),
            Self.isDockMenu(at: point)
        else { return nil }

        var hit: AXUIElement?
        guard
            AXUIElementCopyElementAtPosition(screen, Float(point.x), Float(point.y), &hit) == .success,
            let item = hit,
            Self.value(kAXRoleAttribute, of: item) as? String == kAXMenuItemRole,
            Self.value(kAXTitleAttribute, of: item) as? String == quitTitle,
            let menu = Self.parent(of: item),
            // Straight from the app's icon, so not an item that an app added to a submenu.
            let icon = Self.parent(of: menu),
            let url = Self.value(kAXURLAttribute, of: icon) as? URL
        else { return nil }

        // With two copies of an app open, there is no telling which one this is.
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path
        }
        guard apps.count == 1, let app = apps.first else { return nil }
        return QuitItem(
            app: .init(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier), menu: menu
        )
    }

    /// Whether one of the Dock's menus is open here. A helper process shows those.
    private static func isDockMenu(at point: CGPoint) -> Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        return (windows ?? []).lazy.compactMap(WindowInfo.init(coreGraphicsDescription:)).contains {
            $0.layer == CGWindowLevelForKey(.popUpMenuWindow) && $0.bounds.contains(point)
                && NSRunningApplication(processIdentifier: $0.ownerPID)?
                    .bundleIdentifier?.hasPrefix("com.apple.dock") == true
        }
    }

    /// Closes the menu without choosing anything.
    public func close(_ item: QuitItem) {
        guard AXUIElementPerformAction(item.menu, kAXCancelAction as CFString) != .success else { return }
        let escape = CGKeyCode(53)
        for isDown in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: escape, keyDown: isDown)?
                .post(tap: .cghidEventTap)
        }
    }

    static func quitTitle(languages: [String]) -> String? {
        guard let dock = Bundle(path: "/System/Library/CoreServices/Dock.app") else { return nil }
        let language = Bundle.preferredLocalizations(from: dock.localizations, forPreferences: languages).first
        guard
            let url = dock.url(
                forResource: "DockMenus", withExtension: "strings", subdirectory: nil, localization: language
            ),
            let titles = NSDictionary(contentsOf: url)
        else { return nil }
        return titles["QUIT"] as? String
    }

    private static func value(_ attribute: String, of element: AXUIElement) -> AnyObject? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    private static func parent(of element: AXUIElement) -> AXUIElement? {
        guard let parent = value(kAXParentAttribute, of: element),
            CFGetTypeID(parent) == AXUIElementGetTypeID()
        else { return nil }
        return (parent as! AXUIElement)
    }
}

/// Tells which mouse events choose a menu item: pressing on it, or letting go over it after
/// holding the menu open and dragging there.
struct MenuPick {

    enum Response: Equatable {
        case ignore
        /// This would choose whatever is under the mouse.
        case choose
        /// The end of a click whose start was taken.
        case swallow
    }

    private var pressedAt: CGPoint?
    private var isTaken = false
    /// Less than this is a click that opened the menu, not a drag onto an item.
    private static let dragDistance = 6.0

    mutating func press(at point: CGPoint) {
        pressedAt = point
        isTaken = false
    }

    mutating func release(at point: CGPoint) -> Response {
        defer {
            pressedAt = nil
            isTaken = false
        }
        if isTaken { return .swallow }
        guard let pressedAt else { return .ignore }
        return hypot(point.x - pressedAt.x, point.y - pressedAt.y) >= Self.dragDistance ? .choose : .ignore
    }

    /// The press was used, so its release must not reach anything either.
    mutating func take() { isTaken = true }
}
