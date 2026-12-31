import CoreGraphics
import Foundation

/// One on-screen window, as the window server describes it.
public struct WindowInfo: Equatable, Sendable {
    public let id: CGWindowID
    public let ownerPID: pid_t
    /// 0 is the normal window layer. Menus, tooltips and panels sit above it.
    public let layer: Int
    /// Core Graphics coordinates: origin at the top-left of the main display.
    public let bounds: CGRect
    public let alpha: CGFloat
    /// Only populated once Screen Recording permission has been granted.
    public let title: String?
    /// In full screen, macOS moves a window's toolbar into a window of its own along the top.
    public var toolbar: Toolbar?

    public struct Toolbar: Equatable, Sendable {
        public let id: CGWindowID
        public let bounds: CGRect
    }

    /// The toolbar, if it is above the window rather than over it. One that is over it is
    /// attached to it, and so is already in its picture.
    public var separateToolbar: Toolbar? {
        toolbar.flatMap { bounds.contains($0.bounds) ? nil : $0 }
    }

    /// The window as the user sees it, toolbar and all.
    public var fullBounds: CGRect { toolbar.map { bounds.union($0.bounds) } ?? bounds }

    public init(
        id: CGWindowID,
        ownerPID: pid_t,
        layer: Int,
        bounds: CGRect,
        alpha: CGFloat,
        title: String?
    ) {
        self.id = id
        self.ownerPID = ownerPID
        self.layer = layer
        self.bounds = bounds
        self.alpha = alpha
        self.title = title
    }
}

/// Source of the on-screen window list. A protocol so the filtering rules can be
/// tested without a window server.
public protocol WindowListing: Sendable {
    /// On-screen windows, ordered front to back.
    func onScreenWindows() throws -> [WindowInfo]
}

/// Picks out the window a user means when they quit an app: the frontmost entry in
/// the window-server list that survives filtering out menus, tooltips and helpers.
public struct WindowLocator {

    /// Windows smaller than this in either dimension are treated as helpers rather
    /// than something the user could be looking at.
    public static let minimumWindowSize = CGSize(width: 40, height: 40)
    /// Taller than any toolbar.
    private static let tallestToolbar: CGFloat = 160

    private let listing: any WindowListing

    public init(listing: any WindowListing) {
        self.listing = listing
    }

    public func frontmostWindow(ofPID pid: pid_t) throws -> WindowInfo? {
        let windows = try listing.onScreenWindows().filter { candidate in
            candidate.ownerPID == pid
                && candidate.layer == 0
                && candidate.alpha > 0
                && candidate.bounds.width >= Self.minimumWindowSize.width
                && candidate.bounds.height >= Self.minimumWindowSize.height
        }
        guard let front = windows.first else { return nil }
        // The toolbar is in front, so look behind it for the window it belongs to.
        var window = windows.first { Self.isToolbar(front, of: $0) } ?? front
        window.toolbar = windows.first { Self.isToolbar($0, of: window) }
            .map { WindowInfo.Toolbar(id: $0.id, bounds: $0.bounds) }
        return window
    }

    /// Whether one window is a strip exactly along the top of the other, over it or just above.
    private static func isToolbar(_ strip: WindowInfo, of window: WindowInfo) -> Bool {
        let (strip, window) = (strip.bounds, window.bounds)
        return strip.height <= tallestToolbar && window.height > strip.height
            && strip.minX == window.minX && strip.width == window.width
            && strip.minY <= window.minY && window.minY <= strip.maxY
    }
}
