import BaruchNotes
import Foundation

/// One call as it is kept on this Mac: words only, never sound.
///
/// These types are separate from the ones in BaruchNotes on purpose, so changing those never makes old files unreadable.
/// Anything added here later has to be optional for the same reason.
public struct SavedCall: Codable, Equatable, Identifiable, Sendable {
    public struct Line: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var isMe: Bool
        public var time: Date
        public var text: String
        /// Who on the other side said it, when Baruch could tell. Missing in calls saved before it could.
        public var name: String?
    }

    public struct Item: Codable, Equatable, Sendable {
        public var task: String
        public var owner: String?
        public var due: String?
    }

    /// The latest notes from during the call.
    public struct Notes: Codable, Equatable, Sendable {
        public var summary = ""
        public var decisions: [String] = []
        public var followUps: [String] = []
    }

    /// Written from the whole transcript after the call.
    public struct Final: Codable, Equatable, Sendable {
        public var summary: String
        public var decisions: [String]
        public var actionItems: [Item]
        /// Words that were misheard. The transcript keeps what was heard; these are applied when it's shown.
        public var corrections: [Fix]?
    }

    public struct Fix: Codable, Equatable, Sendable { public var heard, meant: String }

    public var id: UUID
    public var title: String
    public var appName: String
    public var began: Date
    public var duration: TimeInterval
    public var isHebrew: Bool
    /// Missing in calls saved when there were only two, which `isHebrew` tells apart.
    public var language: NotesLanguage?
    public var userName = ""
    public var participants: [String] = []
    public var background = ""
    public var transcript: [Line] = []
    public var notes = Notes()
    /// Nil until the final notes are written, which can also happen long after the call.
    public var final: Final?
    /// Only the microphone was heard. Then `isMe` is true only for lines in the user's own voice, and every other line has a
    /// name. Missing in calls that recorded an app.
    public var microphoneOnly: Bool?
}

// MARK: From and to BaruchNotes

extension SavedCall.Notes {
    init(_ notes: LiveNotes) { self.init(summary: notes.summary, decisions: notes.decisions, followUps: notes.followUps) }
}

extension SavedCall.Final {
    init(_ summary: CallSummary) {
        self.init(summary: summary.summary, decisions: summary.decisions,
                  actionItems: summary.actionItems.map { .init(task: $0.task, owner: $0.owner, due: $0.due) },
                  corrections: summary.corrections?.map { .init(heard: $0.heard, meant: $0.meant) })
    }
}

extension SavedCall {
    /// What a call is called until its notes name it.
    var firstTitle: String { Self.title(app: appName, participants: participants, microphoneOnly: microphoneOnly == true) }

    static func title(app: String, participants: [String], microphoneOnly: Bool = false) -> String {
        if microphoneOnly {
            return participants.isEmpty ? String(localized: "Conversation") : String(localized: "Conversation with \(participants.formatted())")
        }
        return participants.isEmpty ? String(localized: "\(app) call") : String(localized: "Call with \(participants.formatted())")
    }

    /// The transcript as it is shown, which is also how a host should keep it: misheard words put right, and one side's lines joined until it pauses.
    public var readable: [Line] {
        let fixes = (final?.corrections ?? []).map { Correction(heard: $0.heard, meant: $0.meant) }
        var result: [Line] = [], lastTime = Date.distantPast
        for var line in transcript {
            line.text = fixes.reduce(line.text) { $1.applied(to: $0) }
            if let last = result.last, last.isMe == line.isMe, last.name == line.name, line.time.timeIntervalSince(lastTime) < 12, last.text.count < 350 {
                result[result.count - 1].text += " " + line.text
            } else { result.append(line) }
            lastTime = line.time
        }
        return result
    }

    var notesConfiguration: CallNotes.Configuration {
        .init(language: language ?? (isHebrew ? .hebrew : .english), background: background, userName: userName, participants: participants,
              microphoneOnly: microphoneOnly == true)
    }

    var linesForNotes: [TranscriptLine] {
        transcript.map { TranscriptLine(id: $0.id, speaker: $0.isMe ? .me : .them, time: $0.time, text: $0.text, name: $0.name) }
    }

    // MARK: Search

    /// Nil if the call doesn't contain `query`. Otherwise the text it was found in, or "" when that is the title.
    func match(_ query: String) -> String? {
        func has(_ text: String) -> Bool { text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        if has(title) { return "" }
        let summary = final?.summary ?? notes.summary
        let decisions = final?.decisions ?? notes.decisions
        let tasks = final?.actionItems.map { [$0.task, $0.owner, $0.due].compactMap { $0 }.joined(separator: " · ") } ?? []
        return ([appName, participants.joined(separator: ", ")] + [summary] + decisions + tasks + readable.map(\.text) + [background])
            .first(where: has).map { Self.excerpt($0, around: query) }
    }

    /// Long text starts shortly before the match, so a two-line snippet shows it.
    private static func excerpt(_ text: String, around query: String) -> String {
        guard let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]),
              text.distance(from: text.startIndex, to: range.lowerBound) > 40 else { return text }
        let near = text.index(range.lowerBound, offsetBy: -30)
        let start = text[near..<range.lowerBound].firstIndex(where: \.isWhitespace).map(text.index(after:)) ?? near
        return "…" + text[start...]
    }

    // MARK: Markdown

    /// Everything about the call as one document, in the language of the call.
    public var markdown: String {
        let locale = Locale(identifier: isHebrew ? "he_IL" : "en_US")
        func said(_ english: String, _ hebrew: String) -> String { isHebrew ? hebrew : english }
        func list(_ items: [String], none: String) -> String { items.isEmpty ? none : items.map { "- \($0)" }.joined(separator: "\n") }

        let minutes = Duration.seconds(max(60, duration)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
        var parts = [
            "# \(title)",
            [began.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(locale)), minutes, appName].joined(separator: " · "),
        ]
        if !participants.isEmpty { parts.append("\(said("With", "עם")): \(participants.joined(separator: ", "))") }
        if let final {
            parts += [said("## Summary", "## סיכום"), final.summary.isEmpty ? said("Not enough was said.", "לא נאמר מספיק.") : final.summary]
            parts += [said("## Decisions", "## החלטות"), list(final.decisions, none: said("No decisions.", "לא התקבלו החלטות."))]
            let tasks = final.actionItems.map { item in
                let details = [item.owner, item.due].compactMap { $0 }.joined(separator: ", ")
                return "[ ] \(item.task)" + (details.isEmpty ? "" : " (\(details))")
            }
            parts += [said("## Action items", "## משימות"), list(tasks, none: said("No action items.", "אין משימות."))]
        } else if !notes.summary.isEmpty {
            parts += [said("## Summary from during the call", "## סיכום מתוך השיחה"), notes.summary]
            if !notes.decisions.isEmpty { parts += [said("## Decisions", "## החלטות"), list(notes.decisions, none: "")] }
        }
        parts.append(said("## Transcript", "## תמלול"))
        parts += readable.map { line in
            let speaker = line.isMe ? line.name.map { "\($0) (\(said("in the room", "בחדר")))" } ?? said("Me", "אני")
                : line.name ?? said("Them", "הם")
            return "**\(speaker)** (\(line.time.formatted(.dateTime.hour().minute().second().locale(locale)))): \(line.text)"
        }
        // Nothing said on a call may become a link, an image or HTML in the file.
        return parts.joined(separator: "\n\n")
            .replacingOccurrences(of: "](", with: "] (")
            .replacingOccurrences(of: "<", with: "&lt;") + "\n"
    }

    // MARK: Sharing

    /// The notes without the transcript: what someone else would want to get.
    private var sections: [(title: String?, lines: [String])] {
        func said(_ english: String, _ hebrew: String) -> String { isHebrew ? hebrew : english }
        let locale = Locale(identifier: isHebrew ? "he_IL" : "en_US")
        let summary = (final?.summary ?? notes.summary).split(whereSeparator: \.isNewline).map(String.init)
        let tasks = (final?.actionItems ?? []).map { item in
            // "Me" means nothing to whoever gets it.
            let isMine = ["Me", "אני"].contains(item.owner ?? "") && !userName.isEmpty
            let details = [isMine ? userName : item.owner, item.due].compactMap { $0 }.joined(separator: ", ")
            return "- \(item.task)" + (details.isEmpty ? "" : " (\(details))")
        }
        return [
            (nil, [began.formatted(.dateTime.day().month(.wide).year().locale(locale))]),
            (nil, summary),
            (said("Action items", "משימות"), tasks),
            (said("Decisions", "החלטות"), (final?.decisions ?? notes.decisions).map { "- \($0)" }),
        ].filter { !$0.1.isEmpty }
    }

    var plainText: String {
        ([title] + sections.map { ($0.title.map { [$0] } ?? []).joined() + ($0.title == nil ? "" : "\n") + $0.lines.joined(separator: "\n") })
            .joined(separator: "\n\n").replacingOccurrences(of: "\n- ", with: "\n• ") + "\n"
    }

    /// The same with headings and lists, for pasting into an email or document.
    var html: String {
        func safe(_ text: some StringProtocol) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let body = sections.map { section in
            var html = section.title.map { "<h3>\(safe($0))</h3>" } ?? "", isList = false
            for line in section.lines {
                let isPoint = line.hasPrefix("- ")
                if isPoint != isList { html += isPoint ? "<ul>" : "</ul>" }
                isList = isPoint
                html += isPoint ? "<li>\(safe(line.dropFirst(2)))</li>" : "<p>\(safe(line))</p>"
            }
            return html + (isList ? "</ul>" : "")
        }.joined()
        return "<meta charset=\"utf-8\"><div dir=\"\(isHebrew ? "rtl" : "ltr")\"><h2>\(safe(title))</h2>\(body)</div>"
    }

    /// Opens a new message in whatever app the Mac uses for email. Nil if it can't be written as a link.
    var email: URL? {
        // Everything but letters and digits is escaped, so nothing said on a call can add a recipient.
        let allowed = CharacterSet(charactersIn: "a"..."z").union(.init(charactersIn: "A"..."Z")).union(.init(charactersIn: "0"..."9"))
        func escaped(_ text: String) -> String? { text.addingPercentEncoding(withAllowedCharacters: allowed) }
        guard let subject = escaped(title), let body = escaped(plainText.replacingOccurrences(of: "\n", with: "\r\n")) else { return nil }
        return URL(string: "mailto:?subject=\(subject)&body=\(body)")
    }

    /// A name for the exported file.
    var fileName: String {
        let safe = title.map { $0 == "/" || $0 == ":" || $0.isNewline ? "-" : $0 }
        return "\(String(safe).prefix(80)) \(began.formatted(.iso8601.year().month().day())).md"
    }
}
