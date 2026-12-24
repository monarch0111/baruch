import Foundation

/// Whoever writes the notes and answers: a command on this Mac (`ClaudeCLI`), or the AI of the app that shows Baruch (`HostAssistant`).
public protocol Assistant: Sendable {
    /// The login that requests will use. Throws when there is nothing to ask at all.
    func account() async throws -> ClaudeAccount
    /// Sends one request and gives each piece of text as it arrives, then the whole reply. Ending the stream cancels the request.
    func stream(_ request: AssistantRequest) -> AsyncThrowingStream<AssistantPart, any Error>
    /// Gets ready for a request with these instructions, if that makes it answer sooner. Nothing is sent.
    func prepare(_ request: AssistantRequest)
    /// Lets go of what `prepare` started.
    func stopWaiting()
    /// What it can look up during a call. A kind belongs here only once a test with the real program showed that its run can
    /// use nothing else: see `AssistantRequest.Tools`.
    var lookups: Set<LookupKind> { get }
    /// Whether it can read the user's own calendar, email and files, which the briefing needs.
    var canLookUp: Bool { get }
    /// The tools it may use for that, all of them read-only.
    func lookUpTools(timeout: Duration) async throws -> ClaudeCLI.LookUp
}

extension Assistant {
    public var lookups: Set<LookupKind> { [] }

    public func run(_ request: AssistantRequest) async throws -> AssistantReply {
        for try await part in stream(request) {
            if case .reply(let reply) = part { return reply }
        }
        throw CancellationError()
    }
}

public struct AssistantRequest: Sendable {
    public enum Effort: String, Sendable { case low, medium, high }

    /// Fixed text. It goes on the command line, where other programs can see it. Never put anything from the call or the user here.
    public var instructions: String
    /// Everything from the call. A command gets it through stdin.
    public var prompt: String
    public var jpeg: Data?
    /// When set, the reply must be a JSON object that follows it.
    public var jsonSchema: String?
    public var effort = Effort.low
    public var timeout = Duration.seconds(60)
    /// A quick choice that a small, fast model makes just as well, where the assistant has one.
    var isSmall = false
    /// Tells what a call is about. Harder than the other quick choices, so it may have a model of its own.
    var isAboutCall = false
    /// The tools of this run only. An assistant that can't keep a run to exactly these must refuse it.
    enum Tools: Sendable {
        case none
        /// The user's own connectors and files, read-only, and nothing that reaches the web.
        case accounts(ClaudeCLI.LookUp)
        /// Web search, and nothing else: no opening of pages, no connectors, files or commands.
        case web
        /// The accounts and files as above, with web search beside them if `searchesWeb`. Only for what a call is about: see
        /// `Prompts.sideAgentInstructions` for what keeps the user's own things out of a search.
        case sideAgent(ClaudeCLI.LookUp, searchesWeb: Bool)
    }
    var tools = Tools.none
}

public enum AssistantPart: Sendable { case text(String), reply(AssistantReply) }

public struct AssistantReply: Sendable {
    public var text: String
    /// Only when the request had a schema.
    public var json: Data?
    public var usage: ClaudeUsage
    /// Every tool Claude called, in order.
    package var toolsUsed: [String] = []
    /// Tools Claude tried that were refused.
    package var deniedTools: [String] = []
    /// What left for the search service, word for word.
    package var webQueries: [String] = []
}
