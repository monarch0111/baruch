import Foundation

public enum NotesLanguage: String, Sendable, Codable {
    case english, hebrew
}

/// One finished line of the transcript.
public struct TranscriptLine: Identifiable, Equatable, Sendable, Codable {
    public enum Speaker: String, Sendable, Codable { case me = "Me", them = "Them" }

    public let id: UUID
    public let speaker: Speaker
    public let time: Date
    public let text: String

    public init(id: UUID = UUID(), speaker: Speaker, time: Date, text: String) {
        self.id = id
        self.speaker = speaker
        self.time = time
        self.text = text
    }

    /// Reads a transcript saved as "[19:50:12] Them: text" lines, skipping anything else.
    public static func parse(_ transcript: String, on day: Date = Date()) -> [TranscriptLine] {
        let pattern = /^\[(\d{1,2}):(\d{2}):(\d{2})\s*(AM|PM)?\] (Me|Them): (.+)$/
        var previous = Date.distantPast
        return transcript.split(whereSeparator: \.isNewline).compactMap { row in
            guard let match = try? pattern.wholeMatch(in: row),
                  var hour = Int(match.1), let minute = Int(match.2), let second = Int(match.3),
                  let speaker = Speaker(rawValue: String(match.5)) else { return nil }
            if let half = match.4 { hour = hour % 12 + (half == "PM" ? 12 : 0) }
            guard var time = Calendar.current.date(bySettingHour: hour, minute: minute, second: second, of: day)
            else { return nil }
            if time < previous.addingTimeInterval(-12 * 3600) { time.addTimeInterval(24 * 3600) } // past midnight
            previous = time
            return TranscriptLine(speaker: speaker, time: time, text: String(match.6))
        }
    }
}

/// What is on the shared screen.
public struct Slide: Equatable, Sendable {
    /// Shrink it first: about 1500 pixels on the long side is plenty.
    public var jpeg: Data?
    /// Text read from the slide on this Mac.
    public var text: String

    public init(jpeg: Data? = nil, text: String = "") {
        self.jpeg = jpeg
        self.text = text
    }
}

public struct LiveNotes: Equatable, Sendable, Codable {
    public var summary = ""
    public var decisions: [String] = []
    public var followUps: [String] = []

    public init() {}
}

public struct Answer: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case writing, done, failed(ClaudeError) }

    public let id = UUID()
    /// What the other side asked, or nil when the user asked for help without a detected question.
    public internal(set) var question: String?
    public internal(set) var text = ""
    public internal(set) var state = State.writing
    /// When the last line of the question arrived.
    public internal(set) var askedAt = Date()
    /// When the user next spoke at any length. The answer has probably served its purpose then, so it can step back.
    public internal(set) var repliedAt: Date?
    /// Seconds from `askedAt` until the first word, and until the whole answer.
    public internal(set) var firstWordAfter: Double?
    public internal(set) var finishedAfter: Double?

    /// For a big open question, points to raise instead of words to say. Empty for a short answer.
    public var hints: [Hint] { Hint.parse(text) }
}

/// One point to raise while talking through a big question.
public struct Hint: Equatable, Sendable {
    public var text: String
    /// The user has made this point.
    public var isCovered: Bool

    /// Lines starting with "- " are still to come and "+ " are covered. Anything else is a short answer, not hints.
    static func parse(_ text: String) -> [Hint] {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first, first.hasPrefix("- ") || first.hasPrefix("+ ") else { return [] }
        return lines.compactMap { line in
            guard line.hasPrefix("- ") || line.hasPrefix("+ ") else { return nil }
            return Hint(text: String(line.dropFirst(2)), isCovered: line.hasPrefix("+"))
        }
    }
}

public struct ActionItem: Equatable, Sendable, Codable {
    public var task: String
    /// Nil when nobody was named.
    public var owner: String?
    /// In the words used on the call, such as "Thursday". Nil when no date was said.
    public var due: String?
}

public struct CallSummary: Equatable, Sendable, Codable {
    public var summary = ""
    public var decisions: [String] = []
    public var actionItems: [ActionItem] = []

    public init() {}

    public func markdown(title: String, date: Date, language: NotesLanguage, transcript: [TranscriptLine] = []) -> String {
        let hebrew = language == .hebrew
        func list(_ items: [String], emptyText: String) -> String {
            items.isEmpty ? emptyText : items.joined(separator: "\n")
        }
        let locale = Locale(identifier: hebrew ? "he_IL" : "en_US")
        let tasks = actionItems.map { item in
            let details = [item.owner, item.due].compactMap { $0 }.joined(separator: ", ")
            return "- [ ] \(item.task)" + (details.isEmpty ? "" : " (\(details))")
        }
        var parts = [
            "# \(title)",
            date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(locale)),
            hebrew ? "## סיכום" : "## Summary",
            summary.isEmpty ? (hebrew ? "לא נאמר דבר." : "Nothing was said.") : summary,
            hebrew ? "## החלטות" : "## Decisions",
            list(decisions.map { "- \($0)" }, emptyText: hebrew ? "לא התקבלו החלטות." : "No decisions."),
            hebrew ? "## משימות" : "## Action items",
            list(tasks, emptyText: hebrew ? "אין משימות." : "No action items."),
        ]
        if !transcript.isEmpty {
            parts.append(hebrew ? "## תמלול" : "## Transcript")
            parts.append(transcript.map { line in
                let speaker = hebrew ? (line.speaker == .me ? "אני" : "הם") : line.speaker.rawValue
                return "**\(speaker)** (\(line.time.formatted(.dateTime.hour().minute().second().locale(locale)))): \(line.text)"
            }.joined(separator: "\n\n"))
        }
        // Nothing said or shown on a call may become a link, an image or HTML in the file.
        return parts.joined(separator: "\n\n")
            .replacingOccurrences(of: "](", with: "] (")
            .replacingOccurrences(of: "<", with: "&lt;") + "\n"
    }
}
