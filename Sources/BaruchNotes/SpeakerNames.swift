import Foundation

/// A transcript line whose speaker is known only by a label: "Me" for the user, or a voice such as "Speaker A".
/// All lines with the same label come from the same person.
public struct LabeledLine: Equatable, Sendable, Codable {
    public var speaker: String
    public var time: Date
    public var text: String

    public init(speaker: String, time: Date, text: String) {
        self.speaker = speaker
        self.time = time
        self.text = text
    }
}

/// The name found for one voice, and the lines that show it.
public struct SpeakerName: Equatable, Sendable, Codable {
    public struct Evidence: Equatable, Sendable, Codable {
        public enum Kind: String, Sendable, Codable {
            /// The voice gave its own name.
            case introduced
            /// Someone said the name to address a person, and this voice answered.
            case calledNext = "called_next"
            /// Someone replied to this voice by name, as in "thanks, Dana".
            case namedAfter = "named_after"
        }

        public var kind: Kind
        /// Index of the line where the name is said.
        public var line: Int
        /// The name as written in that line.
        public var said: String
    }

    public var label: String
    public var name: String
    public var evidence: [Evidence]
}

/// Works out who each voice is from what was said: self-introductions, and people addressing each other by name.
/// Leaves a voice unnamed unless the evidence is clear, because a wrong name is worse than none.
public struct SpeakerNamer: Sendable {
    public static let me = "Me"

    private let assistant: any Assistant

    public init(assistant: any Assistant) { self.assistant = assistant }

    /// Names the labels it can. `participants` are the other people expected on the call; a name not among them
    /// is used only when that voice introduced itself.
    public func names(for lines: [LabeledLine], participants: [String], userName: String = "",
                      language: NotesLanguage = .english) async throws -> (names: [SpeakerName], usage: ClaudeUsage) {
        let proposed = try await propose(for: lines, participants: participants, userName: userName, language: language)
        return (Self.check(proposed.names, lines: lines, participants: participants, userName: userName), proposed.usage)
    }

    /// What Claude proposes, before `check`.
    public func propose(for lines: [LabeledLine], participants: [String], userName: String = "",
                        language: NotesLanguage = .english) async throws -> (names: [SpeakerName], usage: ClaudeUsage) {
        guard lines.contains(where: { $0.speaker != Self.me }) else { return ([], ClaudeUsage()) }
        let reply = try await assistant.run(AssistantRequest(
            instructions: Prompts.speakerInstructions(language),
            prompt: Prompts.speakerPrompt(userName: userName, participants: participants, lines: lines),
            jsonSchema: Prompts.speakerSchema, effort: .medium, timeout: .seconds(300)))
        guard let json = reply.json, let answer = try? JSONDecoder().decode(Answer.self, from: json) else {
            throw ClaudeError.wrongFormat
        }
        return (answer.speakers, reply.usage)
    }

    struct Answer: Decodable { var speakers: [SpeakerName] }

    /// Keeps only names the transcript backs up: each piece of evidence must be in the line it points to, in the
    /// right place in the talk, and a voice needs its own introduction or `mentionsNeeded` lines that name it.
    public static func check(_ proposed: [SpeakerName], lines: [LabeledLine], participants: [String], userName: String,
                             mentionsNeeded: Int = 2) -> [SpeakerName] {
        let labels = Set(lines.map(\.speaker)).subtracting([me])
        var found: [SpeakerName] = []
        for label in labels {
            let claims = proposed.filter { $0.label == label }
            // Two different names for one voice means the evidence is mixed.
            guard let claim = claims.first, Set(claims.map { fold($0.name) }).count == 1 else { continue }
            let evidence = claims.flatMap(\.evidence).filter { holds($0, for: label, in: lines) }
            guard let name = resolve(claim.name, said: evidence.map(\.said), introduced: evidence.contains { $0.kind == .introduced },
                                     participants: participants),
                  fold(name) != fold(userName) else { continue }
            let kept = evidence.filter { matches($0.said, name) }
            // A name the list doesn't have, said like the user's, is more likely the user being named.
            let isListed = participants.contains { fold($0) == fold(name) }
            if !isListed, !fold(userName).isEmpty, kept.contains(where: { matches($0.said, userName, otherScripts: false) }) { continue }
            let strong = kept.contains { $0.kind == .introduced } || Set(kept.map(\.line)).count >= mentionsNeeded
            if strong { found.append(SpeakerName(label: label, name: name, evidence: kept.sorted { $0.line < $1.line })) }
        }
        // One name on several voices is a mistake unless each of them gave it themselves.
        let byName = Dictionary(grouping: found) { fold($0.name) }
        found = found.filter { name in
            let shared = byName[fold(name.name)] ?? []
            return shared.count == 1 || name.evidence.contains { $0.kind == .introduced }
        }
        return found.sorted { firstLine(of: $0.label, in: lines) < firstLine(of: $1.label, in: lines) }
    }

    /// The evidence is real: the name is written in that line, and the line sits where its kind says.
    static func holds(_ evidence: SpeakerName.Evidence, for label: String, in lines: [LabeledLine]) -> Bool {
        guard lines.indices.contains(evidence.line), !fold(evidence.said).isEmpty,
              containsWords(lines[evidence.line].text, evidence.said) else { return false }
        let speaker = lines[evidence.line].speaker
        switch evidence.kind {
        case .introduced:
            return speaker == label
        case .calledNext:
            // The first other voice after the line, within a few lines, is this one.
            guard speaker != label else { return false }
            let next = lines[(evidence.line + 1)...].prefix(3).first { $0.speaker != speaker }
            return next?.speaker == label
        case .namedAfter:
            guard speaker != label else { return false }
            let previous = lines[..<evidence.line].suffix(3).last { $0.speaker != speaker }
            return previous?.speaker == label
        }
    }

    /// The participant the name stands for, or the name itself when the voice introduced itself with a name not listed.
    static func resolve(_ name: String, said: [String], introduced: Bool, participants: [String]) -> String? {
        if let listed = participants.first(where: { fold($0) == fold(name) }) { return listed }
        // Speech recognition may have spelled it its own way: one participant whose name it resembles.
        let similar = participants.filter { participant in said.contains { matches($0, participant) } }
        if similar.count == 1 { return similar[0] }
        let cleaned = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard similar.isEmpty, introduced, !cleaned.isEmpty, cleaned.count <= 40 else { return nil }
        return cleaned
    }

    /// The spoken form could be this name: a word of it in close spelling. Names in other scripts can't be compared,
    /// so they pass.
    static func matches(_ said: String, _ name: String, otherScripts: Bool = true) -> Bool {
        let saidWords = words(said), nameWords = words(name)
        guard saidWords.allSatisfy(isLatin), nameWords.allSatisfy(isLatin) else {
            return otherScripts || saidWords.contains { nameWords.contains($0) }
        }
        return saidWords.contains { spoken in
            nameWords.contains { word in
                spoken == word || (min(spoken.count, word.count) >= 4 && distance(spoken, word) <= max(1, word.count / 4))
            }
        }
    }

    // MARK: Text

    /// Words in lower case without accents, for comparing names.
    public static func fold(_ text: String) -> String {
        words(text).joined(separator: " ")
    }

    public static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }

    private static func containsWords(_ text: String, _ part: String) -> Bool {
        let haystack = words(text), needle = words(part)
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        return (0...(haystack.count - needle.count)).contains { Array(haystack[$0..<($0 + needle.count)]) == needle }
    }

    private static func isLatin(_ word: String) -> Bool {
        word.unicodeScalars.allSatisfy { $0.isASCII || ("\u{00C0}"..."\u{024F}").contains($0) }
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let above = row[j]
                row[j] = min(above + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return row[b.count]
    }

    private static func firstLine(of label: String, in lines: [LabeledLine]) -> Int {
        lines.firstIndex { $0.speaker == label } ?? .max
    }

    // MARK: Showing

    /// What to show for each voice: its name, or "Speaker 2", "Speaker 3"… in the order they first spoke ("Me" is 1).
    public static func displayNames(for lines: [LabeledLine], names: [SpeakerName]) -> [String: String] {
        var shown: [String: String] = [me: me]
        var next = 2
        for line in lines where shown[line.speaker] == nil {
            if let name = names.first(where: { $0.label == line.speaker })?.name {
                shown[line.speaker] = name
            } else {
                shown[line.speaker] = "Speaker \(next)"
                next += 1
            }
        }
        return shown
    }
}
