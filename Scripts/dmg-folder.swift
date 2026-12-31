// Makes the Applications alias for the .dmg: see-through, as the folder people see is part of the
// background, and named with a space so that no name shows over it.
//   swift Scripts/dmg-folder.swift <folder to put it in>
import AppKit

let alias = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(" ")
let applications = URL(fileURLWithPath: "/Applications")
let bookmark = try applications.bookmarkData(
    options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil
)
try URL.writeBookmarkData(bookmark, to: alias)

// Set the icon on a spare file and copy it over. Setting it on the alias itself could follow it
// and change the real Applications folder.
let spare = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try Data().write(to: spare)
defer { try? FileManager.default.removeItem(at: spare) }
let clear = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { bounds in
    // Not quite invisible, so that Finder still counts it as something to drop on.
    NSColor(white: 1, alpha: 0.01).setFill()
    bounds.fill()
    return true
}
guard NSWorkspace.shared.setIcon(clear, forFile: spare.path) else { fatalError("Could not set the icon") }

func attribute(_ name: String, of file: URL) -> [UInt8] {
    let size = getxattr(file.path, name, nil, 0, 0, 0)
    guard size > 0 else { return [] }
    var bytes = [UInt8](repeating: 0, count: size)
    getxattr(file.path, name, &bytes, size, 0, 0)
    return bytes
}
let icon = attribute("com.apple.ResourceFork", of: spare)
var info = attribute("com.apple.FinderInfo", of: alias)
if info.count != 32 { info = Array("alisMACS".utf8) + [0x80] + [UInt8](repeating: 0, count: 23) }
info[8] |= 0x04  // It has its own icon.
guard !icon.isEmpty,
    setxattr(alias.path, "com.apple.ResourceFork", icon, icon.count, 0, 0) == 0,
    setxattr(alias.path, "com.apple.FinderInfo", info, info.count, 0, 0) == 0
else { fatalError("Could not give the alias its icon") }
