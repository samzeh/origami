import AppKit

/// What macOS does not offer publicly about Spaces, looked up in its SkyLight framework while
/// running. If a future version drops any of it, full-screen windows still fold, only less neatly.
@MainActor
final class Spaces {
    static let shared = Spaces()

    /// Goes up as the display finishes moving from one Space to another.
    private(set) var changes = 0

    private typealias Connection = Int32
    private let connection: Connection
    private let activeSpace: (@convention(c) (Connection) -> UInt64)?
    private let spaceType: (@convention(c) (Connection, UInt64) -> Int32)?
    private let addWindows: (@convention(c) (Connection, UInt64, CFArray, Int32) -> Int32)?
    /// A Space above all the others, which stays where it is as they slide past. Nil if it
    /// cannot be made.
    private let still: UInt64?

    private init() {
        let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        func find<T>(_ name: String, as type: T.Type) -> T? {
            guard let library, let symbol = dlsym(library, name) else { return nil }
            return unsafeBitCast(symbol, to: type)
        }
        connection = find("SLSMainConnectionID", as: (@convention(c) () -> Connection).self)?() ?? 0
        activeSpace = find("SLSGetActiveSpace", as: (@convention(c) (Connection) -> UInt64).self)
        spaceType = find("SLSSpaceGetType", as: (@convention(c) (Connection, UInt64) -> Int32).self)
        addWindows = find(
            "SLSSpaceAddWindowsAndRemoveFromSpaces",
            as: (@convention(c) (Connection, UInt64, CFArray, Int32) -> Int32).self
        )
        if let create = find(
            "SLSSpaceCreate", as: (@convention(c) (Connection, Int32, CFDictionary?) -> UInt64).self
        ), let setLevel = find(
            "SLSSpaceSetAbsoluteLevel", as: (@convention(c) (Connection, UInt64, Int32) -> Int32).self
        ), let show = find(
            "SLSShowSpaces", as: (@convention(c) (Connection, CFArray) -> Int32).self
        ), connection != 0, addWindows != nil {
            let space = create(connection, 1, nil)
            // High enough to stay in front of an app while it is going full screen.
            _ = setLevel(connection, space, 100)
            _ = show(connection, [NSNumber(value: space)] as CFArray)
            still = space == 0 ? nil : space
        } else {
            still = nil
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Spaces.shared.changes += 1 }
        }
    }

    /// Whether the Space in view belongs to a full-screen app.
    var isFullScreen: Bool {
        guard let activeSpace, let spaceType, connection != 0 else { return false }
        return spaceType(connection, activeSpace(connection)) == 4
    }

    /// Keeps a window still on screen while the Spaces change behind it. It must be showing.
    func holdStill(_ window: NSWindow) {
        guard let still, let addWindows else { return }
        // 7: take it off every other kind of Space.
        _ = addWindows(connection, still, [NSNumber(value: window.windowNumber)] as CFArray, 7)
    }
}
