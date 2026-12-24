import Foundation

/// A few facts for the call, looked up just before it in the user's own calendar, email, chat and files, read-only.
public struct Briefing: Sendable {
    public var language: NotesLanguage
    public var background: String
    public var userName: String
    public var participants: [String]
    /// The app the call is in, such as Zoom.
    public var meetingApp: String
    /// The meeting's name, if known.
    public var meetingTitle: String
    /// For the whole briefing, including finding the tools.
    public var timeLimit: Duration

    public init(language: NotesLanguage, background: String = "", userName: String = "", participants: [String] = [],
                meetingApp: String = "", meetingTitle: String = "", timeLimit: Duration = .seconds(60)) {
        self.language = language
        self.background = background
        self.userName = userName
        self.participants = participants
        self.meetingApp = meetingApp
        self.meetingTitle = meetingTitle
        self.timeLimit = timeLimit
    }

    public struct Result: Sendable {
        /// Bullets, each with its source. Nil if nothing useful was found.
        public var text: String?
        /// The tools Claude called, in order.
        public var toolsUsed: [String]
        /// Tools Claude tried that were refused.
        public var deniedTools: [String]
        /// The MCP tools it was allowed to use.
        public var allowedTools: [String]
        public var usage: ClaudeUsage
    }

    /// Never sends or changes anything. Throws if `claude` fails or takes longer than the time limit.
    public func write(using assistant: any Assistant, now: Date = Date()) async throws -> Result {
        guard assistant.canLookUp else { throw ClaudeError.failed(String(localized: "Briefings require Claude Code.")) }
        let started = ContinuousClock.now
        // No list, no briefing: tools that change things could then only be refused by pattern, and a rule in the user's
        // own settings might allow one that no pattern matches.
        let lookUp = try await assistant.lookUpTools(timeout: timeLimit / 3)
        try Task.checkCancellation()
        let left = timeLimit - (ContinuousClock.now - started)
        let reply = try await assistant.run(AssistantRequest(
            instructions: Prompts.briefingInstructions(language),
            prompt: Prompts.briefingPrompt(now: now, userName: userName, participants: participants, meetingApp: meetingApp,
                                           meetingTitle: meetingTitle, background: background),
            timeout: max(left, .seconds(20)), tools: .accounts(lookUp)))
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(text: text.isEmpty || text.contains(Prompts.nothingFound) ? nil : text, toolsUsed: reply.toolsUsed,
                      deniedTools: reply.deniedTools, allowedTools: lookUp.mcpTools, usage: reply.usage)
    }

    /// The background with the briefing after it, marked as looked up.
    public static func merge(_ briefing: String, into background: String) -> String {
        let briefing = briefing.trimmingCharacters(in: .whitespacesAndNewlines)
        let background = background.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !briefing.isEmpty else { return background }
        let block = "Briefing looked up before the call:\n" + briefing
        return background.isEmpty ? block : background + "\n\n" + block
    }
}
