import BaruchNotes
import struct BaruchUI.NotesMarkdown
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

    /// Something Baruch found during the call. Nobody said it.
    public struct Lookup: Codable, Equatable, Sendable {
        public struct Fact: Codable, Equatable, Sendable { public var text, source: String }
        public var id: UUID
        public var time: Date
        public var query: String
        /// On the web, or else in the user's own accounts.
        public var isWeb: Bool
        public var facts: [Fact]
        /// In the files the user gave. Then `isWeb` is false.
        public var isFile: Bool?
        /// About the call as a whole, from several places, of which each fact's source tells. Then `isWeb` is false.
        public var isAboutCall: Bool?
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
    /// What was looked up during the call and found. Missing when there was nothing, and in calls saved before there were lookups.
    public var lookups: [Lookup]?
    /// The names of the files the user gave for the call. Nothing else of them is kept.
    public var files: [String]?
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

extension SavedCall.Lookup {
    /// Nil unless it found something.
    init?(_ lookup: BaruchNotes.Lookup) {
        guard lookup.state == .found else { return nil }
        self.init(id: lookup.id, time: lookup.askedAt, query: lookup.query, isWeb: lookup.kind == .web,
                  facts: lookup.facts.map { .init(text: $0.text, source: $0.source) }, isFile: lookup.kind == .files ? true : nil,
                  isAboutCall: lookup.isAboutCall ? true : nil)
    }
}

extension EarlierCall {
    /// Nil without notes, which also leaves out a call that was over before anything was said.
    package init?(_ call: SavedCall) {
        let summary = call.final?.summary ?? call.notes.summary
        guard !summary.isEmpty else { return nil }
        var people = call.participants
        for name in call.transcript.compactMap(\.name) where !people.contains(name) { people.append(name) }
        self.init(title: call.title, began: call.began, people: people, summary: summary, decisions: call.final?.decisions ?? call.notes.decisions,
                  openItems: call.final?.actionItems.map { [$0.owner.map { "\($0):" }, $0.task, $0.due.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ") } ?? call.notes.followUps,
                  transcript: { call.readable.map { "\($0.isMe ? "Me" : $0.name ?? "Them"): \($0.text)" }.joined(separator: "\n") })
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
        let found = (lookups ?? []).flatMap { [$0.query] + $0.facts.map(\.text) }
        return ([appName, participants.joined(separator: ", ")] + [summary] + decisions + tasks + readable.map(\.text) + found + (files ?? []) + [background])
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
        let locale = spoken.locale, words = CallWords(spoken)
        func list(_ items: [String], none: String) -> String { items.isEmpty ? none : items.map { "- \($0)" }.joined(separator: "\n") }

        let minutes = Duration.seconds(max(60, duration)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
        var parts = [
            "# \(title)",
            [began.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(locale)), minutes, appName].joined(separator: " · "),
        ]
        if !participants.isEmpty { parts.append("\(words.with): \(participants.joined(separator: ", "))") }
        if let final {
            parts += ["## \(words.summary)", final.summary.isEmpty ? words.notEnough : final.summary]
            parts += ["## \(words.decisions)", list(final.decisions, none: words.noDecisions)]
            let tasks = final.actionItems.map { item in
                let details = [item.owner, item.due].compactMap { $0 }.joined(separator: ", ")
                return "[ ] \(item.task)" + (details.isEmpty ? "" : " (\(details))")
            }
            parts += ["## \(words.actionItems)", list(tasks, none: words.noActionItems)]
        } else if !notes.summary.isEmpty {
            parts += ["## \(words.liveSummary)", notes.summary]
            if !notes.decisions.isEmpty { parts += ["## \(words.decisions)", list(notes.decisions, none: "")] }
        }
        if let files, !files.isEmpty { parts += ["## \(words.files)", list(files, none: "")] }
        if let lookups, !lookups.isEmpty {
            parts.append("## \(words.lookedUp)")
            parts += lookups.map { lookup in
                "**\(lookup.query)**\n\n" + lookup.facts.map { "- \($0.text) (\($0.source))" }.joined(separator: "\n")
            }
        }
        parts.append("## \(words.transcript)")
        parts += readable.map { line in
            let speaker = line.isMe ? line.name.map { "\($0) (\(words.inTheRoom))" } ?? words.me
                : line.name ?? words.them
            return "**\(speaker)** (\(line.time.formatted(.dateTime.hour().minute().second().locale(locale)))): \(line.text)"
        }
        return Self.withoutLinks(parts.joined(separator: "\n\n"))
    }

    /// What the call was in, which older files don't say.
    private var spoken: NotesLanguage { language ?? (isHebrew ? .hebrew : .english) }

    /// Nothing said on a call may become a link, an image or HTML in the file.
    static func withoutLinks(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: "](", with: "] (").replacingOccurrences(of: "<", with: "&lt;") + "\n"
    }

    // MARK: Sharing

    /// The notes without the transcript: what someone else would want to get.
    private var sections: [(title: String?, lines: [String])] {
        let words = CallWords(spoken)
        let summary = (final?.summary ?? notes.summary).split(whereSeparator: \.isNewline).map(String.init)
        let tasks = (final?.actionItems ?? []).map { item in
            // "Me" means nothing to whoever gets it.
            let isMine = ["Me", "אני", "मैं"].contains(item.owner ?? "") && !userName.isEmpty
            let details = [isMine ? userName : item.owner, item.due].compactMap { $0 }.joined(separator: ", ")
            return "- \(item.task)" + (details.isEmpty ? "" : " (\(details))")
        }
        return [
            (nil, [began.formatted(.dateTime.day().month(.wide).year().locale(spoken.locale))]),
            (nil, summary),
            (words.actionItems, tasks),
            (words.decisions, (final?.decisions ?? notes.decisions).map { "- \($0)" }),
        ].filter { !$0.1.isEmpty }
    }

    var plainText: String {
        ([title] + sections.map { ($0.title.map { [$0] } ?? []).joined() + ($0.title == nil ? "" : "\n") + $0.lines.joined(separator: "\n") })
            .joined(separator: "\n\n").replacingOccurrences(of: "\n- ", with: "\n• ") + "\n"
    }

    /// The same with headings and lists, for pasting into an email or document.
    var html: String {
        let safe = { (text: String) in NotesMarkdown.safe(text) }
        let body = sections.map { section in
            var html = section.title.map { "<h3>\(safe($0))</h3>" } ?? "", isList = false
            for line in section.lines {
                let isPoint = line.hasPrefix("- ")
                if isPoint != isList { html += isPoint ? "<ul>" : "</ul>" }
                isList = isPoint
                html += isPoint ? "<li>\(safe(String(line.dropFirst(2))))</li>" : "<p>\(safe(line))</p>"
            }
            return html + (isList ? "</ul>" : "")
        }.joined()
        return "<meta charset=\"utf-8\"><div dir=\"\(isHebrew ? "rtl" : "ltr")\"><h2>\(safe(title))</h2>\(body)</div>"
    }

    /// Opens a new message in whatever app the Mac uses for email. Nil if it can't be written as a link.
    var email: URL? { Self.email(title, plainText) }

    static func email(_ title: String, _ text: String) -> URL? {
        // Everything but letters and digits is escaped, so nothing said on a call can add a recipient.
        let allowed = CharacterSet(charactersIn: "a"..."z").union(.init(charactersIn: "A"..."Z")).union(.init(charactersIn: "0"..."9"))
        func escaped(_ text: String) -> String? { text.addingPercentEncoding(withAllowedCharacters: allowed) }
        guard let subject = escaped(title), let body = escaped(text.replacingOccurrences(of: "\n", with: "\r\n")) else { return nil }
        return URL(string: "mailto:?subject=\(subject)&body=\(body)")
    }

    /// A name for the exported file.
    var fileName: String { Self.fileName(title, began) }

    static func fileName(_ title: String, _ date: Date) -> String {
        let safe = title.map { $0 == "/" || $0 == ":" || $0.isNewline ? "-" : $0 }
        return "\(String(safe).prefix(80)) \(date.formatted(.iso8601.year().month().day())).md"
    }
}
