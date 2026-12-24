import Foundation

/// An earlier call of the user's, for one that continues it. Whoever keeps the calls gives them in `CallNotes.Configuration`.
public struct EarlierCall: Sendable {
    public var title: String
    public var began: Date
    public var people: [String]
    public var summary: String
    public var decisions, openItems: [String]
    /// Everything that was said. Only asked for when a call has a history to look up.
    public var transcript: (@Sendable () -> String)?

    public init(title: String, began: Date, people: [String] = [], summary: String, decisions: [String] = [], openItems: [String] = [],
                transcript: (@Sendable () -> String)? = nil) {
        (self.title, self.began, self.people, self.summary) = (title, began, people, summary)
        (self.decisions, self.openItems, self.transcript) = (decisions, openItems, transcript)
    }

    /// How many go along, the latest ones.
    public static let most = 20
    private static let length = 1_200

    /// The notes as the side agent gets them, cut to a length that leaves room for the others.
    func described(at path: String?) -> String {
        func list(_ name: String, _ items: [String]) -> String? { items.isEmpty ? nil : "\(name): " + items.joined(separator: "; ") }
        let time = began.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false))
        func line(_ text: String?, _ length: Int) -> String? { text.map { String($0.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(length)) } }
        // The summary gets what the rest leaves, so that a long one doesn't cut off what was decided.
        let with = line(list("With", people), 200), decided = line(list("Decided", decisions), 400), open = line(list("Open", openItems), 300)
        let left = Self.length - [with, decided, open].reduce(0) { $0 + ($1?.count ?? 0) }
        return ["## \(time), \(title)", with, line("Summary: " + summary, left), decided, open, path.map { "Transcript: \($0)" }].compactMap { $0 }.joined(separator: "\n")
    }
}

/// The transcripts of past calls, one text file each, for as long as one run may want to read them.
struct EarlierCallFiles {
    static let parent = FileManager.default.temporaryDirectory.appending(path: "BaruchEarlierCalls", directoryHint: .isDirectory)
    private let folder: URL
    private(set) var paths: [String?] = []

    init(_ calls: [EarlierCall]) {
        let manager = FileManager.default
        Self.leavesNothingAtExit
        // Named so that `CopilotHome.sweep` can tell whose it is.
        folder = Self.parent.appending(path: "\(CopilotHome.owner)-\(UUID().uuidString)", directoryHint: .isDirectory)
        let isMade = (try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil
        paths = calls.enumerated().map { index, call in
            guard isMade, let transcript = call.transcript?(), !transcript.isEmpty else { return nil }
            let file = folder.appending(path: "\(index + 1).txt")
            // Without its transcript the notes still help.
            guard manager.createFile(atPath: file.path, contents: Data(transcript.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
            return file.path
        }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    // MARK: Files left behind

    /// Those of Baruchs that crashed. The ones of another that is running stay.
    private static let swept: Void = CopilotHome.sweep(parent)
    static func sweepOnce() { swept }

    /// Quitting in the middle of a run, in whatever app Baruch is part of.
    private static let leavesNothingAtExit: Void = { atexit { EarlierCallFiles.removeOwn() } }()

    static func removeOwn() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? [] where name.hasPrefix(CopilotHome.owner + "-") {
            try? FileManager.default.removeItem(at: parent.appending(path: name))
        }
    }
}
