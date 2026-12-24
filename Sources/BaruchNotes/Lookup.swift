import Foundation

/// Where a lookup for something said during a call goes. One such run never has both: words read in the user's email could
/// leave in a web search. Only the one for what the call is about has (`AssistantRequest.Tools.sideAgent`).
public enum LookupKind: String, Sendable, CaseIterable, Codable {
    /// The files the user gave for this call. Any assistant can do it, because their text comes with the request and there
    /// are no tools.
    case files
    /// The user's own calendar, email, chat and files, read-only.
    case accounts
    case web
}

/// Something looked up during a call. Nobody on the call said it.
public struct Lookup: Identifiable, Equatable, Sendable {
    public struct Fact: Equatable, Sendable {
        public var text: String
        /// Where it was read, such as "Gmail: Renewal" or "swift.org".
        public var source: String
        /// The file it is from, so that it goes when the user takes the file away.
        var file: UUID?
        public init(text: String, source: String) { (self.text, self.source) = (text, source) }

        /// Whether the other says the same, read in the same place: the same words in the same order. One other word can turn a
        /// fact around, in any language, and the same fact twice does less harm than one that is missing.
        func isCovered(by other: Fact) -> Bool {
            func words(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
            let months: Set = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec", "re", "fwd"]
            func place(_ source: String) -> Set<String> { Set(words(source)).filter { !$0.contains(where: \.isNumber) && !months.contains($0) } }
            let here = place(source), there = place(other.source), mine = words(text)
            guard !here.isEmpty, !there.isEmpty, here.isSubset(of: there) || there.isSubset(of: here) else { return false }
            return !mine.isEmpty && mine == words(other.text)
        }
    }
    public enum State: Equatable, Sendable { case looking, found, nothing, failed(ClaudeError) }

    public let id = UUID()
    /// Nil until it is decided, and when there was nothing to look up.
    public internal(set) var kind: LookupKind?
    public internal(set) var query = ""
    /// At most three, or four about what the call is about, each with its source.
    public internal(set) var facts: [Fact] = []
    public internal(set) var state = State.looking
    /// The user asked for it, so the result shows whatever it is.
    public let isRequested: Bool
    /// About the call as a whole, from the accounts, files, past calls and the web together. Then `kind` is `.accounts`.
    public internal(set) var isAboutCall = false
    public let askedAt = Date()

    /// The lines of a reply that state a fact and say where it is from. Anything else a model adds is dropped.
    /// The source may have brackets of its own, as in "Gmail: [EXT] Renewal".
    static func facts(in reply: String, most: Int = 3) -> [Fact] {
        guard !reply.contains(Prompts.nothingFound) else { return [] }
        return Array(reply.split(whereSeparator: \.isNewline).compactMap { line -> Fact? in
            guard let match = try? /\s*[-•*]\s+(.+?)\s*\[((?:[^\[\]]|\[[^\[\]]*\])+)\]\.?\s*/.wholeMatch(in: line) else { return nil }
            return Fact(text: String(match.1.prefix(300)), source: String(match.2.prefix(100)))
        }.prefix(most))
    }

    /// The same for files, where the source is the number of an excerpt. What it points to is filled in here, so a file can't
    /// make up where something is from.
    static func facts(in reply: String, from excerpts: [CallFiles.Excerpt]) -> [Fact] {
        facts(in: reply).compactMap { fact in
            let numbers = fact.source.matches(of: /\d+/).compactMap { Int($0.output) }
            guard let number = numbers.first(where: { excerpts.indices.contains($0 - 1) }) else { return nil }
            var found = Fact(text: fact.text, source: excerpts[number - 1].source)
            found.file = excerpts[number - 1].file
            return found
        }
    }

    /// Whether two queries ask for the same thing: the same words but for small ones. One other word can make it another
    /// question, such as "agreed with Rafi" for "agreed with Dana", and then the old fact would be a wrong answer.
    static func isSame(_ a: String, _ b: String) -> Bool {
        func words(_ text: String) -> Set<String> { Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let small: Set = ["the", "a", "an", "of", "for", "in", "on", "at", "is", "are", "was", "were", "what", "של", "את", "מה"]
        let a = words(a).subtracting(small), b = words(b).subtracting(small)
        return !a.isEmpty && a == b
    }
}

/// What a small model without tools picks from the conversation.
struct LookupDecision: Decodable, Equatable {
    let kind: LookupKind?
    let query: String

    private enum Key: CodingKey { case kind, query }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        let kind = LookupKind(rawValue: try values.decode(String.self, forKey: .kind))
        query = Self.line(try values.decode(String.self, forKey: .query))
        self.kind = query.isEmpty || kind == .web && Self.isPrivate(query) ? nil : kind
    }

    static func line(_ text: String) -> String { String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200)) }

    /// A search never needs an address, a link or a long number, and those are what a planted instruction would send out.
    /// Dates and years are fine: "rate decision 2026-12-16".
    static func isPrivate(_ query: String) -> Bool {
        query.contains(/\S@\S|https?:|www\./) || query.matches(of: /\d[\d \-]{6,}\d/).contains {
            $0.output.wholeMatch(of: /(?:(?:19|20)\d\d(?:-\d\d?-\d\d?)?|\d\d?-\d\d?-(?:19|20)\d\d)(?:[ \-]+(?:(?:19|20)\d\d(?:-\d\d?-\d\d?)?|\d\d?-\d\d?-(?:19|20)\d\d))?/) == nil
        }
    }
}

/// What a small model without tools makes of the talk since the last time, about the call as a whole.
struct MatterDecision: Decodable, Equatable {
    /// The call so far, for its next turn: it never sees the same lines twice.
    let summary: String
    /// Nil if nothing from before would help, or not yet.
    let topic: Topic?

    /// All that the side agent gets to know of the call.
    struct Topic: Equatable, Sendable {
        /// The history to look for.
        var query: String
        /// The user has to present themselves.
        var wantsCV = false
        /// The other side by its public name, for a web search. Empty for none.
        var web = ""
        /// Who the other side is, once the accounts told. Only for the next checks.
        var who = ""
        /// For the next checks, which must not ask for it again.
        var remembered: String {
            let more = [who.isEmpty ? nil : "it is with: \(who)", web.isEmpty ? nil : "looked up on the web: \(web)"].compactMap { $0 }
            return more.isEmpty ? query : "\(query) (\(more.joined(separator: "; ")))"
        }

        /// What of this is still to be looked up, or nil. The web or the CV may turn out to be wanted only after the rest was found.
        func unseen(after earlier: [Topic]) -> Topic? {
            let same = earlier.last { Lookup.isSame($0.query, query) }
            let needsWeb = !web.isEmpty && same?.web.isEmpty != false && !earlier.contains { Lookup.isSame($0.web, web) }
            let needsCV = wantsCV && !earlier.contains(where: \.wantsCV)
            guard !query.isEmpty && same == nil || needsWeb || needsCV else { return nil }
            var topic = self
            if !needsWeb { topic.web = "" }
            // Once a call: it would only bring the same again.
            topic.wantsCV = needsCV
            if query.isEmpty { topic.query = needsWeb ? web : earlier.last?.query ?? "" }
            return topic.query.isEmpty ? nil : topic
        }
    }

    /// Who the other side is, from the side agent's reply. Others may have written what it read, so it is kept short.
    static func who(in reply: String) -> String {
        guard let line = reply.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(Prompts.who) }) else { return "" }
        let name = LookupDecision.line(String(line.dropFirst(Prompts.who.count)))
        return LookupDecision.isPrivate(name) ? "" : String(name.prefix(80))
    }

    static let summaryLength = 700
    private enum Key: CodingKey { case summary, query, cv, web }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        summary = String(try values.decode(String.self, forKey: .summary).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(Self.summaryLength))
        let web = LookupDecision.line(try values.decodeIfPresent(String.self, forKey: .web) ?? "")
        let topic = Topic(query: LookupDecision.line(try values.decode(String.self, forKey: .query)),
                          wantsCV: (try? values.decode(Bool.self, forKey: .cv)) ?? false, web: LookupDecision.isPrivate(web) ? "" : web)
        self.topic = topic.query.isEmpty && topic.web.isEmpty && !topic.wantsCV ? nil : topic
    }
}

/// Decides from the words alone whether a line may call for a lookup: a question, or someone who will check or find
/// something. It costs nothing. Like `QuestionDetector` it leans towards yes, because a model decides next.
public enum LookupCue {
    public static func isIn(_ text: String, language: NotesLanguage, userName: String = "") -> Bool {
        if QuestionDetector.mightBeQuestion(text, language: language, userName: userName) || text.contains(ticket) { return true }
        let text = text.lowercased().replacingOccurrences(of: "’", with: "'")
        return text.contains(english) || language == .hebrew && text.contains(hebrew) || language == .hindi && text.contains(hindi)
    }

    /// Such as BAR-123.
    nonisolated(unsafe) private static let ticket = /\b[A-Z]{2,}-\d+\b/.wordBoundaryKind(.simple)

    nonisolated(unsafe) private static let english: Regex<AnyRegexOutput> = {
        let someone = "(?:let me|lemme|let's|i'll|i will|i'm (?:going to|gonna)|i can|i could|i should|i need to|i have to|i'd have to|we'll|we can|we should|we need to|someone should)"
        let paper = "(?:doc|document|deck|ticket|spreadsheet|sheet|contract|proposal|invoice|thread|email|slides|report|pr|pull request)"
        return try! Regex("""
        \\b\(someone) (?:\\w+ ){0,2}(?:check|look|find|search|dig|pull|see|verify|confirm|google|track)\\b\
        |\\b(?:i'm|i am|we're) (?:just |still )?(?:looking for|looking at|trying to find|trying to remember|checking|searching)\\b\
        |\\b(?:can't|cannot|don't|do not) (?:quite |really )?(?:remember|recall|find)\\b|\\b(?:don't|do not) (?:know|have) (?:what|when|who|which|where|how|the)\\b\
        |\\bnot sure (?:what|when|who|which|where|if|how)\\b|\\bwhere(?:'s| is) (?:that|the|my|our)\\b\
        |\\blook(?:ing)? (?:that|it|this|them) up\\b|\\b(?:the|that|our|your|a) (?:\\w+ )?\(paper) (?:about|on|from|with|for|we|you|i|that)\\b
        """).wordBoundaryKind(.simple)
    }()

    nonisolated(unsafe) private static let hebrew = /\bו?ש?(אבדוק|נבדוק|תבדוק|בודק|בודקת|לבדוק|אחפש|נחפש|מחפש|מחפשת|לחפש|אמצא|למצוא|אסתכל|נסתכל)\b|\bלא (זוכר|זוכרת|זוכרים|מוצא|מוצאת|מוצאים|בטוח|בטוחה|בטוחים)\b|\bאיפה ה/
        .wordBoundaryKind(.simple)

    /// "मैं चेक करता हूँ", "देख लूँगा", "पता करते हैं", "याद नहीं".
    nonisolated(unsafe) private static let hindi = /\b(चेक|पता|देख|ढूंढ|ढूँढ|खोज) ?(कर|करता|करती|करते|करूंगा|करूँगा|करूंगी|करूँगी|करेंगे|लेता|लेती|लेते|लूंगा|लूँगा|लूंगी|लूँगी|लेंगे|लो|लें)\b|\b(देखता|देखती|देखते|ढूंढता|ढूंढती|ढूँढता|ढूँढती) (हूं|हूँ|हैं)\b|\b(याद|पता) नहीं\b|\b(कहाँ|कहां) (है|हैं)\b/
        .wordBoundaryKind(.simple)
}
