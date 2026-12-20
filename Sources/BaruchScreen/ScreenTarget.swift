import AppKit
import CoreGraphics
import ScreenCaptureKit

/// Why a target is being watched.
public enum ScreenRole: Sendable {
    /// The meeting's own window, while others share. In a browser, other tabs are skipped.
    case meeting
    /// What the user is sharing. Every tab counts.
    case shared
}

public struct ScreenTarget: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case window(CGWindowID)
        case display(CGDirectDisplayID)
    }
    public let kind: Kind
    /// The window's title, or the display's name.
    public let title: String
    public let appName: String
    public let appID: String
    public var id: Kind { kind }

    public init(kind: Kind, title: String, appName: String = "", appID: String = "") {
        self.kind = kind
        self.title = title
        self.appName = appName
        self.appID = appID
    }

    public var isBrowser: Bool {
        let id = appID.lowercased()
        return ["com.google.chrome", "com.apple.safari", "org.mozilla.", "com.microsoft.edgemac", "com.brave.browser",
                "company.thebrowser.", "com.vivaldi.", "com.operasoftware.", "org.chromium."].contains { id.hasPrefix($0) }
    }

    /// Whether Screen Recording is allowed. Never prompts.
    public static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Windows and displays that can be watched, without Baruch's own windows.
    /// Throws `ScreenError.needsPermission` instead of prompting.
    public static func available() async throws -> [ScreenTarget] {
        guard hasPermission else { throw ScreenError.needsPermission }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let windows = content.windows.compactMap { window -> ScreenTarget? in
            guard let app = window.owningApplication, app.processID != getpid(), window.windowLayer == 0,
                  window.frame.width >= 200, window.frame.height >= 150,
                  let title = window.title, !title.isEmpty else { return nil }
            return ScreenTarget(
                kind: .window(window.windowID), title: title, appName: app.applicationName, appID: app.bundleIdentifier)
        }
        let names = await MainActor.run {
            Dictionary(NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, String)? in
                let key = NSDeviceDescriptionKey("NSScreenNumber")
                return (screen.deviceDescription[key] as? CGDirectDisplayID).map { ($0, screen.localizedName) }
            }, uniquingKeysWith: { first, _ in first })
        }
        return windows + content.displays.map {
            ScreenTarget(kind: .display($0.displayID), title: names[$0.displayID] ?? "Display \($0.displayID)")
        }
    }
}

public enum ScreenError: Error, Sendable { case needsPermission }
