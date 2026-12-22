import BaruchNotes
import Foundation
import os

/// Names voices from what is said during the call ("thanks, Dana", "Rafi here"), by asking Claude now and then.
///
/// Each time covers the recent lines only. `SpeakerNamer` checks every answer against the words, and a voice keeps the
/// name most of the answers gave it.
@MainActor
final class SpokenNames {
    typealias Key = SpeakerLabels.Key

    /// How often each voice was given each name.
    private var tally: [Key: [String: Int]] = [:]
    private var run: Task<Void, Never>?
    private var lastRun: ContinuousClock.Instant?
    /// The last line covered.
    private var covered: Date?

    /// Between asks. Doubles while asking brings nothing new, since every ask uses the Claude plan.
    private var interval = SpokenNames.shortest
    static let shortest = Duration.seconds(90), longest = Duration.seconds(360)
    static let mostLines = 150

    /// The name each voice was given, when one was given more often than all others together.
    var names: [Key: String] {
        tally.compactMapValues { counts in
            let total = counts.values.reduce(0, +)
            return counts.max { $0.value < $1.value }.flatMap { 2 * $0.value > total ? $0.key : nil }
        }
    }

    /// Follows voices that turned out to be one person.
    func follow(_ current: (Key) -> Key) {
        guard tally.keys.contains(where: { current($0) != $0 }) else { return }
        var moved: [Key: [String: Int]] = [:]
        for (key, counts) in tally { moved[current(key), default: [:]].merge(counts, uniquingKeysWith: +) }
        tally = moved
    }

    /// Asks in the background when it could help: some voice has no name, and the new lines may say one.
    func update(_ lines: [Labeled], unnamed: Set<Key>, participants: [String], userName: String,
                language: NotesLanguage, using assistant: any Assistant) {
        guard run == nil, !unnamed.isEmpty, lastRun.map({ .now - $0 >= interval }) ?? true else { return }
        let new = lines.filter { covered == nil || $0.line.time > covered! }
        guard new.count >= 4, Self.mayName(new.map(\.line.text), participants: participants) else { return }
        run = Task { [weak self] in
            await self?.ask(lines, participants: participants, userName: userName, language: language, using: assistant)
            self?.run = nil
        }
    }

    /// One last look, once the call is over. Waits for the answer.
    func finish(_ lines: [Labeled], unnamed: Set<Key>, participants: [String], userName: String,
                language: NotesLanguage, using assistant: any Assistant) async {
        await run?.value
        let new = lines.filter { covered == nil || $0.line.time > covered! }
        guard !unnamed.isEmpty, Self.mayName(new.map(\.line.text), participants: participants) else { return }
        await ask(lines, participants: participants, userName: userName, language: language, using: assistant)
    }

    func cancel() { run?.cancel() }

    private func ask(_ lines: [Labeled], participants: [String], userName: String, language: NotesLanguage,
                     using assistant: any Assistant) async {
        lastRun = .now
        let recent = Array(lines.suffix(Self.mostLines))
        do {
            let found = try await SpeakerNamer(assistant: assistant).names(for: recent.map(\.line), participants: participants,
                                                               userName: userName, language: language).names
            covered = recent.last?.line.time ?? covered
            let keys = Dictionary(recent.compactMap { line in line.key.map { (line.line.speaker, $0) } }, uniquingKeysWith: { a, _ in a })
            let before = names
            for name in found { if let key = keys[name.label] { tally[key, default: [:]][name.name, default: 0] += 1 } }
            interval = names == before ? min(interval * 2, Self.longest) : Self.shortest
        } catch {
            Logger.kit("voices").error("No names from the talk: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A line as Claude sees it, and the voice its label stands for. Lines whose voice is unknown have no key.
    struct Labeled {
        var line: LabeledLine
        var key: Key?

        init(key: Key?, isInRoom: Bool, time: Date, text: String, side: SpeakerLabels.Side) {
            let label = switch (side, key) {
            case (.me, let key?) where isInRoom: "Room voice \(key.voice)"
            case (.me, _): SpeakerNamer.me
            case (.them, let key?): "Voice \(key.voice)"
            case (.them, nil): "Unknown voice"
            }
            line = LabeledLine(speaker: label, time: time, text: text)
            self.key = side == .me && !isInRoom ? nil : key
        }
    }

    /// Whether the words could name someone: a participant's name, a phrase people introduce or address each other with,
    /// or, in English, a capital letter inside a sentence.
    nonisolated static func mayName(_ texts: [String], participants: [String]) -> Bool {
        let names = Set(participants.flatMap(SpeakerNamer.words).filter { $0.count > 2 })
        let cues = ["my name", "this is ", "i'm ", "i am ", " here", "thanks", "thank you", "hey ", "hi ",
                    "שמי", "קוראים לי", "אני ", "כאן ", "תודה", "היי"]
        return texts.contains { text in
            let lower = text.lowercased()
            if cues.contains(where: lower.contains) || !names.isDisjoint(with: SpeakerNamer.words(text)) { return true }
            let words = text.split(separator: " ")
            return zip(words, words.dropFirst()).contains { before, word in
                word.first?.isUppercase == true && word.count > 2 && word != "I" && !".?!…".contains(before.last ?? " ")
            }
        }
    }
}
