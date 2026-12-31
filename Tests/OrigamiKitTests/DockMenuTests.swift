import CoreGraphics
import Testing

@testable import OrigamiKit

@Suite("Dock menu")
struct DockMenuTests {

    @Test("knows the Dock's word for Quit in the user's language")
    @MainActor
    func quitTitles() {
        #expect(DockMenu.quitTitle(languages: ["en-US"]) == "Quit")
        #expect(DockMenu.quitTitle(languages: ["fr-CA", "en-CA"]) == "Quitter")
    }

    @Test("a click is taken whole, so its release reaches nothing")
    func takenClick() {
        var pick = MenuPick()
        pick.press(at: CGPoint(x: 10, y: 10))
        pick.take()
        #expect(pick.release(at: CGPoint(x: 200, y: 10)) == .swallow)
        #expect(pick.release(at: CGPoint(x: 200, y: 10)) == .ignore)
    }

    @Test("letting go over an item only chooses it after dragging there")
    func dragging() {
        var pick = MenuPick()
        pick.press(at: CGPoint(x: 10, y: 10))
        #expect(pick.release(at: CGPoint(x: 12, y: 11)) == .ignore)

        pick.press(at: CGPoint(x: 10, y: 10))
        #expect(pick.release(at: CGPoint(x: 10, y: 80)) == .choose)
    }

    @Test("a click that was left alone does not affect the next one")
    func untakenClick() {
        var pick = MenuPick()
        pick.press(at: .zero)
        pick.take()
        pick.press(at: .zero)
        #expect(pick.release(at: .zero) == .ignore)
    }
}
