import AppKit
import Testing
@testable import BaruchUI

@MainActor @Suite(.serialized)
struct WindowPlaceTests {
    private let window: NSWindow, full = NSRect(x: 80, y: 80, width: 900, height: 600)

    init() {
        _ = NSApplication.shared
        for old in NSApp.windows { old.identifier = nil }
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.setFrame(full, display: false)
        WindowPlace.defaults = UserDefaults(suiteName: "WindowPlaceTests")!
        WindowPlace.defaults.removePersistentDomain(forName: "WindowPlaceTests")
        WindowPlace.staysWithCalls = true
        WindowPlace.screens = { NSScreen.screens.map(\.visibleFrame) }
    }

    @Test func aStripAboveTheRestForTheCallAndAsBeforeAfterIt() {
        WindowPlace.callBegan()
        #expect(window.frame.width == 360 && window.level == .floating && window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        #expect(!window.isVisible)  // It was closed: a call doesn't open it.
        let right = window.frame.minX
        window.setFrameOrigin(NSScreen.main!.visibleFrame.origin)  // Dragged to the left.
        WindowPlace.callEnded()
        #expect(window.frame == full && window.level == .normal && window.collectionBehavior == .fullScreenPrimary)
        WindowPlace.callBegan()
        #expect(window.frame.minX < right)
        WindowPlace.restore()
        #expect(window.frame == full && window.level == .floating)
        window.setFrame(full.offsetBy(dx: 40, dy: 0), display: false)
        WindowPlace.callEnded()
        #expect(window.frame == full.offsetBy(dx: 40, dy: 0))  // Wide by the user's choice: left there.
        window.orderOut(nil)
    }

    @Test func thePinIsRemembered() {
        WindowPlace.callBegan()
        WindowPlace.float.isPinned = false
        #expect(window.level == .normal)
        WindowPlace.callEnded()
        WindowPlace.callBegan()
        #expect(window.level == .normal && window.frame.width == 360)
        WindowPlace.float.isPinned = true
        #expect(window.level == .floating)
        WindowPlace.callEnded()
    }

    @Test func aHostThatDidNotAskKeepsAnOrdinaryWindow() {
        WindowPlace.staysWithCalls = false
        WindowPlace.callBegan()
        #expect(window.frame == full && window.level == .normal && !WindowPlace.float.isOnCall)
    }

    @Test func aScreenThatIsGoneIsNotGoneBackTo() {
        let desk = NSRect(x: 0, y: 0, width: 1440, height: 870), second = NSRect(x: 1440, y: 0, width: 1920, height: 1050)
        WindowPlace.screens = { [desk, second] }
        window.setFrame(NSRect(x: 1700, y: 100, width: 900, height: 600), display: false)
        WindowPlace.callBegan()
        #expect(window.frame.maxX == second.maxX)
        WindowPlace.screens = { [desk] }
        WindowPlace.screensChanged()
        #expect(window.frame == NSRect(x: 1080, y: 0, width: 360, height: 870))
        WindowPlace.restore()
        #expect(desk.contains(window.frame) && window.frame.width == 1120)
        WindowPlace.send(to: .left)
        WindowPlace.callEnded()
        #expect(desk.contains(window.frame) && window.frame.width == 1120)
    }
}
