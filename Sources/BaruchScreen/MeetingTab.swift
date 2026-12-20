import Foundation

/// Tells from a browser window's title whether the meeting's tab is the one in front.
public struct MeetingTab: Sendable {
    private let expected: String

    /// `title` is the window's title when it was chosen, with the meeting's tab in front.
    public init(title: String) { expected = Self.clean(title) }

    public func isInFront(_ title: String) -> Bool {
        let title = Self.clean(title)
        guard !title.isEmpty else { return false }
        if title == expected { return true }
        if let code = Self.meetCode(title), let wanted = Self.meetCode(expected) { return code == wanted }
        guard let service = Self.service(title) else { return false }
        return Self.service(expected).map { $0 == service } ?? true
    }

    private static func service(_ title: String) -> String? {
        if title.hasPrefix("meet - ") || title.hasPrefix("meet – ") || title.hasPrefix("meet: ")
            || title == "google meet" || meetCode(title) != nil { return "meet" }
        if title.contains("microsoft teams") { return "teams" }
        if title.contains("zoom meeting") || title.contains("zoom webinar") || title.hasSuffix(" - zoom") { return "zoom" }
        if title.contains("huddle") && title.contains("slack") { return "slack" }
        if title.contains("webex") { return "webex" }
        return nil
    }

    private static func meetCode(_ title: String) -> String? {
        title.firstMatch(of: #/\b[a-z]{3}-[a-z]{4}-[a-z]{3}\b/#).map { String($0.output) }
    }

    /// Removes unread counts, the browser's name and its recording or sound notes.
    static func clean(_ title: String) -> String {
        var text = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        text.replace(#/^\(\d+\+?\)\s*/#, with: "")
        text.replace(
            #/\s[-–—]\s(google chrome|chromium|microsoft\sedge|brave|arc|vivaldi|opera|mozilla firefox|firefox|safari)\b.*$/#,
            with: "")
        text.replace(
            #/\s[-–—]\s(audio playing|audio muted|camera or microphone recording|camera recording|microphone recording|tab content shared|high memory usage\b.*)$/#,
            with: "")
        return text
    }
}
