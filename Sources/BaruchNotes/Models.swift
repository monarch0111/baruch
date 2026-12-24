import Foundation

public enum NotesLanguage: String, Sendable, Codable {
    case english, hebrew, german, french, spanish, russian, portuguese, japanese, korean, chinese, simplifiedChinese, italian, hindi

    /// As the prompts say it.
    var name: String {
        switch self {
        case .portuguese: "Brazilian Portuguese"
        case .chinese: "Traditional Chinese"
        case .simplifiedChinese: "Simplified Chinese"
        default: rawValue.capitalized
        }
    }
}

/// One finished line of the transcript.
public struct TranscriptLine: Identifiable, Equatable, Sendable, Codable {
    public enum Speaker: String, Sendable, Codable { case me = "Me", them = "Them" }

    public let id: UUID
    /// Can change during a call with only a microphone, once the voice is recognized.
    public internal(set) var speaker: Speaker
    public let time: Date
    public let text: String
    /// Who said it, when Baruch could tell: on the other side, a name, or "Speaker 2" for a voice with no name yet. On
    /// the user's side only for someone else in the room with the user.
    public var name: String?

    public init(id: UUID = UUID(), speaker: Speaker, time: Date, text: String, name: String? = nil) {
        self.id = id
        self.speaker = speaker
        self.time = time
        self.text = text
        self.name = name
    }

    /// The name of a line heard by the microphone alone when its voice isn't known. It may be the user's.
    public static var someone: String { String(localized: "Someone") }

    /// "Me", "Them", "Them (Dana)", or "In the room (Dana)" for someone with the user.
    public var label: String {
        guard let name else { return speaker.rawValue }
        return speaker == .me ? "In the room (\(name))" : "\(speaker.rawValue) (\(name))"
    }

    /// About how many words it has. Japanese and Chinese have no spaces between them, and take about two characters a word.
    var wordCount: Int {
        let dense = text.unicodeScalars.count { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
        return text.split(whereSeparator: \.isWhitespace).count + dense / 2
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
    /// When the other side spoke again after the user replied at any length. The answer has served its purpose then, so it can step back.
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

/// A word or two that speech recognition got wrong.
public struct Correction: Equatable, Sendable, Codable {
    public var heard: String
    public var meant: String
    public init(heard: String, meant: String) { (self.heard, self.meant) = (heard, meant) }

    public func applied(to text: String) -> String {
        var text = text, from = text.startIndex
        while let range = Self.range(of: heard, in: text, from: from) {
            // A capital at the start of a sentence stays one.
            let isCapital = text[range.lowerBound].isUppercase && heard.first?.isLowercase == true
            let new = isCapital ? meant.prefix(1).uppercased() + meant.dropFirst() : meant
            let start = text.distance(from: text.startIndex, to: range.lowerBound)
            text.replaceSubrange(range, with: new)
            from = text.index(text.startIndex, offsetBy: start + new.count)
        }
        return text
    }

    /// Whole words only, so "bat" isn't found in "battery".
    static func range(of words: String, in text: String, from: String.Index? = nil) -> Range<String.Index>? {
        guard !words.isEmpty else { return nil }
        var start = from ?? text.startIndex
        while let range = text.range(of: words, options: .caseInsensitive, range: start..<text.endIndex) {
            let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : " "
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : " "
            if !before.isLetter, !before.isNumber, !after.isLetter, !after.isNumber { return range }
            start = range.upperBound
        }
        return nil
    }
}

public struct CallSummary: Equatable, Sendable, Codable {
    /// What to call this call in a list. Nil when nothing in it says.
    public var title: String?
    public var corrections: [Correction]?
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
                let speaker = line.name.map { line.speaker == .me ? "\($0) (\(hebrew ? "בחדר" : "in the room"))" : $0 }
                    ?? (hebrew ? (line.speaker == .me ? "אני" : "הם") : line.speaker.rawValue)
                return "**\(speaker)** (\(line.time.formatted(.dateTime.hour().minute().second().locale(locale)))): \(line.text)"
            }.joined(separator: "\n\n"))
        }
        // Nothing said or shown on a call may become a link, an image or HTML in the file.
        return parts.joined(separator: "\n\n")
            .replacingOccurrences(of: "](", with: "] (")
            .replacingOccurrences(of: "<", with: "&lt;") + "\n"
    }
}
