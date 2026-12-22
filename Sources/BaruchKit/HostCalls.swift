import BaruchNotes
import BaruchUI
import Foundation
import Observation

/// A finished call that the host keeps, as the list shows it.
public struct HostCall: Identifiable, Equatable, Sendable {
    public enum Notes: Sendable { case written, writing, missing }
    /// For a call recorded here, the one its events had.
    public var id: UUID
    public var title: String
    /// Shown beside the date, such as the app or the device. Can be empty.
    public var source: String
    public var date: Date
    public var notes: Notes

    public init(id: UUID, title: String, source: String = "", date: Date, notes: Notes = .written) {
        (self.id, self.title, self.source, self.date, self.notes) = (id, title, source, date, notes)
    }
}

/// What a finished call opens to.
public struct HostCallContent: Equatable, Sendable {
    /// In place of the list's, for example a translated one.
    public var title: String?
    /// Markdown, without the title. Empty when there are none.
    public var notes = ""
    /// What the notes are written in, for the words around them in a file or an email.
    public var language = NotesLanguage.english
    /// A line whose `speaker` is "" is shown without a name.
    public var transcript: [BaruchUI.TranscriptLine] = []
    public var state = CallReport.State.loading
    public var progress: String?
    public var translation: CallReport.Translation?
    public var questions: [CallQuestion] = []

    public init() {}
}

/// Past calls that stay with the host, in its own files: it sends the list, a call's content when that is opened, and does what
/// the user asks. Give it to `AppModel` in place of a `CallStore`.
@MainActor @Observable
public final class HostCalls {
    /// What the user asks of the host. It answers with `AppModel.show(_:)`, `contents` and `found`.
    public struct Actions {
        public var open: @MainActor (UUID) -> Void = { _ in }
        /// Titles are searched here; the host looks through the rest.
        public var search: @MainActor (String) -> Void = { _ in }
        public var ask: @MainActor (UUID, _ question: String) -> Void = { _, _ in }
        public var translate: @MainActor (UUID) -> Void = { _ in }
        public var writeNotes: @MainActor (UUID) -> Void = { _ in }
        public var showInFinder: @MainActor (UUID) -> Void = { _ in }
        public var openFolder: @MainActor () -> Void = {}
        /// To the Trash: that is what the user was told. One whose notes are being written too: they must not come back with
        /// them. The host answers with `AppModel.show(_:)`, and `AppModel.couldNotDelete(_:of:why:)` if some are still there.
        public var delete: @MainActor ([UUID]) -> Void = { _ in }
        public init() {}
    }

    @ObservationIgnored public var actions = Actions()
    /// Newest first. Set by `AppModel.show(_:)`.
    public internal(set) var list: [HostCall] = []
    /// Of the calls that were opened.
    public var contents: [UUID: HostCallContent] = [:]
    /// The calls whose text has the words searched for, and where.
    public var found: (query: String, excerpts: [UUID: String]) = ("", [:])

    /// What else deleting does here, as a sentence for one call and one for several, such as that they go from other devices too.
    /// It ends the question asked before. Nil adds nothing.
    public var deleteNote: (one: String, several: String)?

    public init() {}

    func call(_ id: UUID?) -> HostCall? { list.first { $0.id == id } }

    func pastCalls(matching query: String) -> [PastCall] {
        list.compactMap { call in
            var excerpt: String?
            if !query.isEmpty, call.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
                guard found.query == query, let words = found.excerpts[call.id] else { return nil }
                excerpt = words
            }
            let status: String? = switch call.notes {
            case .written: nil
            case .writing: String(localized: "Writing the notes…")
            case .missing: String(localized: "Final notes not written")
            }
            return PastCall(id: call.id, title: call.title, appName: call.source, date: call.date, duration: nil, snippet: excerpt, status: status)
        }
    }

    func title(_ call: HostCall) -> String { contents[call.id]?.title ?? call.title }

    func report(_ id: UUID) -> CallReport? {
        guard let call = call(id) else { return nil }
        let content = contents[id] ?? HostCallContent()
        var report = CallReport(id: id, title: title(call), appName: call.source, date: call.date, duration: nil, state: content.state,
                                transcript: content.transcript)
        report.markdown = content.notes
        (report.progress, report.translation, report.questions) = (content.progress, content.translation, content.questions)
        return report
    }

    // MARK: Out of here

    func notes(_ id: UUID) -> (plain: String, html: String)? {
        guard let call = call(id), let content = contents[id] else { return nil }
        let notes = NotesMarkdown(content.notes), day = call.date.formatted(.dateTime.day().month(.wide).year().locale(content.language.locale))
        return ([title(call), day, notes.plainText].joined(separator: "\n\n") + "\n",
                "<meta charset=\"utf-8\"><div dir=\"\(content.language == .hebrew ? "rtl" : "ltr")\"><h2>\(NotesMarkdown.safe(title(call)))</h2><p>\(NotesMarkdown.safe(day))</p>\(notes.html)</div>")
    }

    func transcript(_ id: UUID) -> String {
        (contents[id]?.transcript ?? []).map { $0.label.isEmpty ? $0.text : "\($0.label): \($0.text)" }.joined(separator: "\n")
    }

    func answers(_ id: UUID) -> String {
        (contents[id]?.questions ?? []).filter { $0.state == .done }.map { "\($0.question)\n\(NotesMarkdown($0.answer).plainText)" }.joined(separator: "\n\n")
    }

    /// Everything about the call as one document, as `SavedCall.markdown`.
    func markdown(_ id: UUID) -> String? {
        guard let call = call(id), let content = contents[id] else { return nil }
        let words = CallWords(content.language)
        let when = call.date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(content.language.locale))
        var parts = ["# \(title(call))", [when, call.source].filter { !$0.isEmpty }.joined(separator: " · ")]
        if !content.notes.isEmpty { parts.append(content.notes) }
        parts.append("## \(words.transcript)")
        parts += content.transcript.map { line in
            let name = line.speaker.map { line.side == .me ? "\($0) (\(words.inTheRoom))" : $0 } ?? (line.side == .me ? words.me : words.them)
            let time = line.time.formatted(.dateTime.hour().minute().locale(content.language.locale))
            return name.isEmpty ? "(\(time)) \(line.text)" : "**\(name)** (\(time)): \(line.text)"
        }
        return SavedCall.withoutLinks(parts.joined(separator: "\n\n"))
    }
}
