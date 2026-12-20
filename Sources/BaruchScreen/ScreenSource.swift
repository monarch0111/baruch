import CoreGraphics
import Foundation
import ScreenCaptureKit

public enum ScreenState: Sendable, Equatable {
    case stopped
    case watching
    /// The browser shows a tab other than the meeting's, so frames are skipped.
    case otherTabInFront
    /// The window is minimised, hidden or on another Space, so frames are skipped.
    case notVisible
    /// The window or display is gone. Choose another target.
    case closed
    case needsPermission
    /// A capture failed. It is tried again at the next check.
    case failed(String)
}

/// One look at the target: a picture, or the reason there isn't one.
public enum ScreenLook: Sendable {
    case picture(CGImage, title: String)
    case none(ScreenState)
}

public protocol ScreenSource: Sendable {
    func look(at target: ScreenTarget) async -> ScreenLook
}

/// Takes single pictures with ScreenCaptureKit, only when asked.
public actor LiveScreenSource: ScreenSource {
    private let maxEdge: Int
    private var filter: SCContentFilter?
    private var filterKey: FilterKey?

    private struct FilterKey: Equatable {
        let kind: ScreenTarget.Kind
        let size: CGSize
    }

    /// `maxEdge` limits the captured picture; smaller is cheaper but harder to read.
    public init(maxEdge: Int = 1920) { self.maxEdge = maxEdge }

    public func look(at target: ScreenTarget) async -> ScreenLook {
        guard ScreenTarget.hasPermission else { return .none(.needsPermission) }
        switch target.kind {
        case .window(let id):
            guard let window = WindowInfo.find(id) else { return .none(.closed) }
            guard window.pid != getpid() else { return .none(.failed("Baruch's own windows can't be watched.")) }
            guard window.isOnScreen else { return .none(.notVisible) }
            return await capture(target, size: window.frame.size) { window.title }
        case .display(let id):
            guard CGDisplayIsActive(id) != 0 else { return .none(.closed) }
            return await capture(target, size: CGDisplayBounds(id).size) {
                WindowInfo.front(on: CGDisplayBounds(id))?.title ?? target.title
            }
        }
    }

    private func capture(_ target: ScreenTarget, size: CGSize, title: () -> String) async -> ScreenLook {
        do {
            let key = FilterKey(kind: target.kind, size: size)
            if filter == nil || filterKey != key {
                filter = nil
                guard let made = try await makeFilter(target) else { return .none(.closed) }
                filter = made.filter
                // Without our own app in the list its windows can't be left out yet, so look again next time.
                filterKey = made.isComplete ? key : nil
            }
            guard let filter else { return .none(.closed) }
            let native = CGSize(width: filter.contentRect.width * Double(filter.pointPixelScale),
                                height: filter.contentRect.height * Double(filter.pointPixelScale))
            guard native.width >= 1, native.height >= 1 else { return .none(.notVisible) }
            let scale = min(1, Double(maxEdge) / max(native.width, native.height))
            let config = SCStreamConfiguration()
            config.width = max(1, Int(native.width * scale))
            config.height = max(1, Int(native.height * scale))
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            // Read afterwards, so that a tab switched during the capture isn't taken for the meeting.
            return .picture(image, title: title())
        } catch {
            filter = nil
            return .none(.failed(error.localizedDescription))
        }
    }

    private func makeFilter(_ target: ScreenTarget) async throws -> (filter: SCContentFilter, isComplete: Bool)? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        switch target.kind {
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { return nil }
            return (SCContentFilter(desktopIndependentWindow: window), true)
        case .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) else { return nil }
            let ours = content.applications.filter { $0.processID == getpid() }
            return (SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: []), !ours.isEmpty)
        }
    }
}

/// The window server's cheap view of a window: no picture, no prompt.
struct WindowInfo {
    let pid: pid_t
    let title: String
    let frame: CGRect
    let layer: Int
    let isOnScreen: Bool

    init?(_ info: [String: Any]) {
        guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        self.pid = pid
        self.frame = frame
        title = info[kCGWindowName as String] as? String ?? ""
        layer = info[kCGWindowLayer as String] as? Int ?? 0
        isOnScreen = info[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    static func find(_ id: CGWindowID) -> WindowInfo? {
        // Asking for one window by number leaves out minimised and hidden ones, so search the whole list.
        let all = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
        return all?.first { $0[kCGWindowNumber as String] as? CGWindowID == id }.flatMap(WindowInfo.init)
    }

    /// The frontmost ordinary window on a display that isn't ours.
    static func front(on bounds: CGRect) -> WindowInfo? {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (all as? [[String: Any]])?.lazy.compactMap(WindowInfo.init).first {
            $0.layer == 0 && $0.pid != getpid() && !$0.title.isEmpty
                && bounds.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
    }
}
