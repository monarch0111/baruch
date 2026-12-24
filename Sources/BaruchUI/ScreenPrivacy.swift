import AppKit
import SwiftUI

/// Keeps the app's own windows out of screen sharing, recordings and screenshots, so what is suggested or looked up during a
/// call isn't seen by the people on it. The user can turn it off.
///
/// It is for an app whose windows are all Baruch's. A host never starts it, and then no window is touched.
@MainActor @Observable public final class ScreenPrivacy {
    public static let shared = ScreenPrivacy()

    private static let key = "showsInScreenSharing"
    /// Off unless the user turned it on.
    public var isShown: Bool {
        get { access(keyPath: \.isShown); return WindowPlace.defaults.bool(forKey: Self.key) }
        set { withMutation(keyPath: \.isShown) { WindowPlace.defaults.set(newValue, forKey: Self.key) }; apply() }
    }

    @ObservationIgnored private var watch: (any NSObjectProtocol)?

    /// From now on, for every window of this app: also dialogs, menus and tips, which can hold words from the call.
    public func start() {
        guard watch == nil else { return }
        watch = NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { ScreenPrivacy.shared.apply() }
        }
        apply()
    }

    private func apply() {
        guard watch != nil, let app = NSApp else { return }
        let wanted: NSWindow.SharingType = isShown ? .readOnly : .none
        for window in app.windows where window.sharingType != wanted { window.sharingType = wanted }
    }

    func stop() {
        watch.map(NotificationCenter.default.removeObserver)
        watch = nil
    }
}

/// The choice in the Window menu.
public struct ScreenPrivacyCommands: Commands {
    @Bindable private var privacy = ScreenPrivacy.shared
    public init() {}

    public var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Toggle("Show in Screen Sharing and Screenshots", isOn: $privacy.isShown)
        }
    }
}
