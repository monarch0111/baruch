import BaruchNotes
import Foundation

/// One call as it is kept on this Mac: words only, never sound.
///
/// These types are separate from the ones in BaruchNotes on purpose, so changing those never makes old files unreadable.
/// Anything added here later has to be optional for the same reason.
struct SavedCall: Codable, Equatable, Identifiable, Sendable {
    struct Line: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        var isMe: Bool
        var time: Date
        var text: String
    }

    struct Item: Codable, Equatable, Sendable {
        var task: String
        var owner: String?
        var due: String?
    }

    /// The latest notes from during the call.
    struct Notes: Codable, Equatable, Sendable {
        var summary = ""
        var decisions: [String] = []
        var followUps: [String] = []
    }

    /// Written from the whole transcript after the call.
    struct Final: Codable, Equatable, Sendable {
        var summary: String
        var decisions: [String]
        var actionItems: [Item]
    }

    var id: UUID
    var title: String
    var appName: String
    var began: Date
    var duration: TimeInterval
    var isHebrew: Bool
    var userName = ""
    var participants: [String] = []
    var background = ""
    var transcript: [Line] = []
    var notes = Notes()
    /// Nil until the final notes are written, which can also happen long after the call.
    var final: Final?
}

// MARK: From and to BaruchNotes

extension SavedCall.Notes {
    init(_ notes: LiveNotes) { self.init(summary: notes.summary, decisions: notes.decisions, followUps: notes.followUps) }
}

extension SavedCall.Final {
    init(_ summary: CallSummary) {
        self.init(summary: summary.summary, decisions: summary.decisions,
                  actionItems: summary.actionItems.map { .init(task: $0.task, owner: $0.owner, due: $0.due) })
    }
}

extension SavedCall {
    var notesConfiguration: CallNotes.Configuration {
        .init(language: isHebrew ? .hebrew : .english, background: background, userName: userName, participants: participants)
    }

    var linesForNotes: [TranscriptLine] {
        transcript.map { TranscriptLine(id: $0.id, speaker: $0.isMe ? .me : .them, time: $0.time, text: $0.text) }
    }

    // MARK: Search

    /// Nil if the call doesn't contain `query`. Otherwise the text it was found in, or "" when that is the title.
    func match(_ query: String) -> String? {
        func has(_ text: String) -> Bool { text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        if has(title) { return "" }
        let summary = final?.summary ?? notes.summary
        let decisions = final?.decisions ?? notes.decisions
        let tasks = final?.actionItems.map { [$0.task, $0.owner, $0.due].compactMap { $0 }.joined(separator: " · ") } ?? []
        return ([appName, participants.joined(separator: ", ")] + [summary] + decisions + tasks + transcript.map(\.text) + [background])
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

    var markdown: String {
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
        parts += transcript.map { line in
            let speaker = line.isMe ? said("Me", "אני") : said("Them", "הם")
            return "**\(speaker)** (\(line.time.formatted(.dateTime.hour().minute().second().locale(locale)))): \(line.text)"
        }
        // Nothing said on a call may become a link, an image or HTML in the file.
        return parts.joined(separator: "\n\n")
            .replacingOccurrences(of: "](", with: "] (")
            .replacingOccurrences(of: "<", with: "&lt;") + "\n"
    }

    /// A name for the exported file.
    var fileName: String {
        let safe = title.map { $0 == "/" || $0 == ":" || $0.isNewline ? "-" : $0 }
        return "\(String(safe).prefix(80)) \(began.formatted(.iso8601.year().month().day())).md"
    }
}
