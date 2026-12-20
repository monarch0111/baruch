import AppKit
import SwiftUI

/// Makes the main window a narrow strip at one edge of the screen, next to the meeting, and back.
/// It stays an ordinary window: others can cover it, and it can be moved, resized and minimized.
@MainActor public enum WindowPlace {
    public enum Edge: String, Sendable { case left, right }

    /// Narrower than this, the list of calls folds into a menu.
    nonisolated static let narrow: CGFloat = 640
    private static let stripWidth: CGFloat = 360
    private static var fullFrame: NSRect?

    private static var window: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true } }

    public static func send(to edge: Edge) {
        guard let window, let screen = (window.screen ?? .main)?.visibleFrame else { return }
        guard !window.styleMask.contains(.fullScreen) else { return leaveFullScreen(window) { send(to: edge) } }
        if window.frame.width >= narrow { fullFrame = window.frame }
        let x = edge == .left ? screen.minX : screen.maxX - stripWidth
        move(window, to: NSRect(x: x, y: screen.minY, width: stripWidth, height: screen.height))
    }

    /// Back to the size it had before, or the usual one.
    public static func restore() {
        guard let window, let screen = (window.screen ?? .main)?.visibleFrame else { return }
        let size = NSSize(width: min(1120, screen.width), height: min(760, screen.height))
        move(window, to: fullFrame ?? NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height))
    }

    private static func move(_ window: NSWindow, to frame: NSRect) {
        window.setFrame(frame, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        window.makeKeyAndOrderFront(nil)
    }

    private static func leaveFullScreen(_ window: NSWindow, then action: @escaping @MainActor () -> Void) {
        Task {
            let left = NotificationCenter.default.notifications(named: NSWindow.didExitFullScreenNotification, object: window).map { _ in }
            window.toggleFullScreen(nil)
            for await _ in left { break }
            action()
        }
    }
}

/// The same choices in the Window menu.
public struct WindowPlaceCommands: Commands {
    public init() {}

    public var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Button("Send to Left Side") { WindowPlace.send(to: .left) }.keyboardShortcut(.leftArrow, modifiers: [.control, .command])
            Button("Send to Right Side") { WindowPlace.send(to: .right) }.keyboardShortcut(.rightArrow, modifiers: [.control, .command])
            Button("Back to Full Size") { WindowPlace.restore() }.keyboardShortcut(.upArrow, modifiers: [.control, .command])
        }
    }
}
