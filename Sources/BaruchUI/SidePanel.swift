import AppKit
import SwiftUI

/// Window for `LivePanelView`: a full-height strip at the right edge of the screen until the user moves it. Floats over the meeting on every space, and never takes focus from it when clicked.
@MainActor public final class SidePanel {
    private let panel: NSPanel
    public var isVisible: Bool { panel.isVisible }

    public init(_ content: some View) {
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 740),
                         styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        panel.title = "Baruch"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: content.ignoresSafeArea())
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrame(NSRect(x: screen.maxX - 360 - 8, y: screen.minY + 8, width: 360, height: screen.height - 16), display: false)
        }
        panel.setFrameAutosaveName("SideStrip")
    }

    public func show() { panel.orderFrontRegardless() }
    public func hide() { panel.orderOut(nil) }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}
