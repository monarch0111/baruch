import AppKit
import SwiftUI

/// Makes the main window a narrow strip at one edge of the screen, next to the meeting, and back.
/// It stays an ordinary window: others can cover it, and it can be moved, resized and minimized. Unless a host turns on
/// `staysWithCalls`: then it is that strip, above every other window, for as long as a call lasts.
@MainActor public enum WindowPlace {
    public enum Edge: String, Sendable { case left, right }

    /// Narrower than this, the list of calls folds into a menu.
    nonisolated static let narrow: CGFloat = 640
    private static let stripWidth: CGFloat = 360
    private static var fullFrame: NSRect?

    /// For a host with no Dock icon, whose window would be lost under the meeting's.
    public static var staysWithCalls = false
    /// Where the choices below are remembered.
    public static var defaults = UserDefaults.standard
    static let float = CallFloat()
    /// The side for the next call's strip: where the user last had it.
    private static var side: Edge {
        get { defaults.string(forKey: "callSide").flatMap(Edge.init) ?? .right }
        set { defaults.set(newValue.rawValue, forKey: "callSide") }
    }
    private static var frameBefore: NSRect?

    /// The strip, above other apps' windows and over a full-screen call. The app in front keeps the keyboard, and a window that
    /// the user closed or minimized stays so.
    public static func callBegan() {
        guard staysWithCalls, let window else { return }
        guard !window.styleMask.contains(.fullScreen) else { return leaveFullScreen(window) { callBegan() } }
        float.isOnCall = true
        frameBefore = window.frame
        if window.frame.width >= narrow { move(window, to: strip(side, on: window), inFront: false) }
        if window.isVisible, !window.isMiniaturized { window.orderFrontRegardless() }
    }

    /// Back as it was before the call, an ordinary window again.
    public static func callEnded() {
        guard float.isOnCall else { return }
        float.isOnCall = false
        guard let window, let before = frameBefore else { return }
        frameBefore = nil
        guard window.frame.width < narrow else { return }  // The user made it wide again: it stays.
        if let screen = window.screen?.visibleFrame { side = window.frame.midX < screen.midX ? .left : .right }  // Dragged there, perhaps.
        if before.width >= narrow { move(window, to: before, inFront: false) }
    }

    /// Whatever put the window in front asks here for the level it belongs on.
    public static func settle() {
        guard let window else { return }
        let floats = float.isOnCall && float.isPinned
        window.level = floats ? .floating : .normal
        window.collectionBehavior = floats ? [.canJoinAllSpaces, .fullScreenAuxiliary] : .fullScreenPrimary
    }

    private static var window: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true } }

    public static func send(to edge: Edge) {
        guard let window else { return }
        guard !window.styleMask.contains(.fullScreen) else { return leaveFullScreen(window) { send(to: edge) } }
        if window.frame.width >= narrow { fullFrame = window.frame }
        side = edge
        move(window, to: strip(edge, on: window))
    }

    private static func strip(_ edge: Edge, on window: NSWindow) -> NSRect {
        let screen = (window.screen ?? .main)?.visibleFrame ?? window.frame
        return NSRect(x: edge == .left ? screen.minX : screen.maxX - stripWidth, y: screen.minY, width: stripWidth, height: screen.height)
    }

    /// Back to the size it had before, or the usual one.
    public static func restore() {
        guard let window, let screen = (window.screen ?? .main)?.visibleFrame else { return }
        let size = NSSize(width: min(1120, screen.width), height: min(760, screen.height))
        move(window, to: fullFrame ?? frameBefore.flatMap { $0.width >= narrow ? $0 : nil } ?? NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height))
    }

    private static func move(_ window: NSWindow, to frame: NSRect, inFront: Bool = true) {
        window.setFrame(frame, display: true, animate: window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if inFront { window.makeKeyAndOrderFront(nil) }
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

/// Whether the window floats above the others during a call: the pin in its toolbar.
@MainActor @Observable final class CallFloat {
    var isOnCall = false { didSet { WindowPlace.settle() } }
    var isPinned: Bool {
        get { access(keyPath: \.isPinned); return WindowPlace.defaults.object(forKey: "callFloats") as? Bool ?? true }
        set { withMutation(keyPath: \.isPinned) { WindowPlace.defaults.set(newValue, forKey: "callFloats") }; WindowPlace.settle() }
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
