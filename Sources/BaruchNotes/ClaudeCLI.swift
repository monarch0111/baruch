import Foundation
import Synchronization

public enum ClaudeError: LocalizedError, Equatable, Sendable {
    case notInstalled
    case notLoggedIn
    case usageLimit(resetsAt: Date?)
    case timedOut
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled:
            "The claude command wasn't found. Install Claude Code from claude.com/claude-code, then try again."
        case .notLoggedIn:
            "Claude isn't logged in. Run \"claude auth login\" in Terminal, then try again."
        case .usageLimit(let reset?):
            "Your Claude usage limit is reached. It resets \(reset.formatted(.relative(presentation: .named)))."
        case .usageLimit(nil):
            "Your Claude usage limit is reached."
        case .timedOut:
            "Claude took too long to reply. Check your internet connection."
        case .failed(let message):
            "Claude couldn't reply: \(message)"
        }
    }
}

/// The login that calls will use. Show it, but don't log it.
public struct ClaudeAccount: Equatable, Sendable {
    public let isLoggedIn: Bool
    public let email: String?
    public let organization: String?
    public let plan: String?
}

public struct ClaudeUsage: Equatable, Sendable, Codable {
    public var calls = 0
    public var inputTokens = 0
    public var outputTokens = 0
    /// What the tokens would cost at API list prices. A Claude plan isn't billed this way.
    public var listPriceUSD = 0.0

    public static func += (a: inout Self, b: Self) {
        a.calls += b.calls
        a.inputTokens += b.inputTokens
        a.outputTokens += b.outputTokens
        a.listPriceUSD += b.listPriceUSD
    }
}

/// Runs the installed `claude` command with its tools, settings and session saving turned off.
public struct ClaudeCLI: Sendable {
    public enum Effort: String, Sendable { case low, medium, high }

    struct Request: Sendable {
        /// Goes on the command line, where other programs can see it. Never put anything from the call or the user here.
        var instructions: String
        /// Goes through stdin.
        var prompt: String
        var jpeg: Data?
        var jsonSchema: String?
        var effort = Effort.low
        var timeout = Duration.seconds(60)
    }

    struct Reply: Sendable {
        var text: String
        var json: Data?
        var usage: ClaudeUsage
    }

    public var model: String
    private let executable: URL
    private let environment: [String: String]
    private let standby = Standby()

    /// Finds the command, including when the app was opened from Finder and has almost no PATH.
    public static func find(model: String = "claude-opus-5-5") async throws -> ClaudeCLI {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var found = search(folders(environment: environment, home: home))
        if found == nil { found = await askLoginShell(environment: environment) }
        guard let found else { throw ClaudeError.notInstalled }
        return ClaudeCLI(executable: found, model: model, environment: environment)
    }

    public init(executable: URL, model: String = "claude-opus-5-5",
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.executable = executable
        self.model = model
        self.environment = Self.cleanEnvironment(environment, executable: executable)
    }

    public func account() async throws -> ClaudeAccount {
        struct Status: Decodable {
            var loggedIn: Bool
            var email, orgName, subscriptionType: String?
        }
        var output = ""
        for try await item in try launch(["auth", "status"], timeout: .seconds(15)) {
            if case .line(let line) = item { output += line + "\n" }
        }
        try Task.checkCancellation()
        guard let status = try? JSONDecoder().decode(Status.self, from: Data(output.utf8)) else {
            throw ClaudeError.failed("its login status couldn't be read. Try updating Claude Code.")
        }
        return ClaudeAccount(isLoggedIn: status.loggedIn, email: status.email,
                             organization: status.orgName, plan: status.subscriptionType)
    }

    enum Part: Sendable { case text(String), reply(Reply) }

    func run(_ request: Request) async throws -> Reply {
        for try await part in stream(request) {
            if case .reply(let reply) = part { return reply }
        }
        throw CancellationError()
    }

    /// Sends one request and gives each piece of text as it arrives, then the whole reply.
    func stream(_ request: Request) -> AsyncThrowingStream<Part, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await send(request) { continuation.yield($0) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Starts a `claude` that waits for a request with these instructions. It answers about half a second sooner,
    /// because it has already started. Nothing is sent until then. Does nothing if one is waiting.
    func prepare(_ request: Request) {
        let arguments = arguments(for: request)
        standby.fill(arguments) { try? start(arguments) }
    }

    /// Stops the ones that still wait.
    func stopWaiting() { standby.empty() }

    private func arguments(for request: Request) -> [String] {
        var arguments = [
            "-p", "--model", model, "--effort", request.effort.rawValue,
            "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--disable-slash-commands",
            "--no-session-persistence", "--system-prompt", request.instructions,
            "--input-format", "stream-json", "--output-format", "stream-json",
            "--verbose", "--include-partial-messages",
        ]
        if let schema = request.jsonSchema { arguments += ["--json-schema", schema] }
        return arguments
    }

    private func send(_ request: Request, onPart: (Part) -> Void) async throws {
        let arguments = arguments(for: request)
        var result: StreamLine?
        var resultLine = Data()
        var limitResets: Date?
        var limitReached = false
        for try await item in try launch(arguments, input: try Self.message(request), timeout: request.timeout) {
            switch item {
            case .line(let line):
                guard let event = try? JSONDecoder().decode(StreamLine.self, from: Data(line.utf8)) else { continue }
                switch event.type {
                case "stream_event":
                    if let text = event.event?.delta?.text { onPart(.text(text)) }
                case "rate_limit_event":
                    limitReached = event.rate_limit_info?.status == "rejected"
                    limitResets = event.rate_limit_info?.resetsAt.map(Date.init(timeIntervalSince1970:))
                case "result":
                    result = event
                    resultLine = Data(line.utf8)
                default: break
                }
            case .exit(let code, let errorText):
                guard let result else {
                    let detail = errorText.trimmingCharacters(in: .whitespacesAndNewlines)
                    throw ClaudeError.failed(detail.isEmpty ? "it stopped without an answer (code \(code))." : String(detail.prefix(300)))
                }
                if result.is_error == true {
                    throw Self.error(from: result, limitReached: limitReached, resetsAt: limitResets)
                }
                let json = Self.structuredOutput(in: resultLine)
                if request.jsonSchema != nil && json == nil { throw ClaudeError.failed("its answer had the wrong format.") }
                onPart(.reply(Reply(text: result.result ?? "", json: json, usage: result.totals)))
            }
        }
        try Task.checkCancellation()
    }

    // MARK: Starting the command

    private func start(_ arguments: [String]) throws -> ChildProcess.Waiting {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw ClaudeError.notInstalled }
        let directory = FileManager.default.temporaryDirectory.appending(path: "BaruchClaude", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do { return try ChildProcess.start(executable, arguments, environment: environment, directory: directory) }
        catch { throw ClaudeError.failed(error.localizedDescription) }
    }

    /// The commands that have started and wait for a request, by their arguments.
    private final class Standby: Sendable {
        private let waiting = Mutex<[[String]: ChildProcess.Waiting]>([:])

        func fill(_ arguments: [String], start: () -> ChildProcess.Waiting?) {
            waiting.withLock { if $0[arguments]?.isRunning != true { $0[arguments] = start() } }
        }

        /// Nil if there is none, or it has stopped by itself.
        func take(_ arguments: [String]) -> ChildProcess.Waiting? {
            waiting.withLock { $0.removeValue(forKey: arguments) }.flatMap { $0.isRunning ? $0 : nil }
        }

        func empty() {
            waiting.withLock {
                $0.values.forEach { $0.cancel() }
                $0 = [:]
            }
        }

        deinit { empty() }
    }

    private func launch(_ arguments: [String], input: Data = Data(), timeout: Duration) throws
        -> AsyncThrowingStream<ChildProcess.Output, any Error> {
        let program = try standby.take(arguments) ?? start(arguments)
        program.send(input, timeout: timeout)
        let output = program.output
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await item in output { continuation.yield(item) }
                    continuation.finish()
                } catch is ChildProcess.TimedOut {
                    continuation.finish(throwing: ClaudeError.timedOut)
                } catch {
                    continuation.finish(throwing: ClaudeError.failed(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Keeps only what the command needs. Dropping the rest removes Claude Code session variables when Baruch is
    /// started from inside Claude Code, and API keys, which would bill someone instead of using the login.
    static func cleanEnvironment(_ environment: [String: String], executable: URL) -> [String: String] {
        let keep: Set = [
            "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "CLAUDE_CONFIG_DIR",
            "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
            "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE", "SSL_CERT_DIR",
        ]
        var clean = environment.filter { keep.contains($0.key) }
        // Every call is different, so a saved prompt is never reused, and saving it doubles the input cost.
        clean["DISABLE_PROMPT_CACHING"] = "1"
        let home = environment["HOME"] ?? NSHomeDirectory()
        clean["PATH"] = ([executable.deletingLastPathComponent().path] + folders(environment: environment, home: home)
            + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).uniqued().joined(separator: ":")
        return clean
    }

    static func folders(environment: [String: String], home: String) -> [String] {
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        return (path + ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
                        "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin"]).uniqued()
    }

    static func search(_ folders: [String]) -> URL? {
        folders.map { URL(filePath: $0).appending(path: "claude") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Covers installs that only the user's shell setup knows about, such as nvm.
    static func askLoginShell(environment: [String: String]) async -> URL? {
        let shell = environment["SHELL"] ?? "/bin/zsh"
        var answer: String?
        do {
            for try await item in ChildProcess.run(
                URL(filePath: shell), ["-lic", "command -v claude"], environment: environment,
                directory: FileManager.default.temporaryDirectory, timeout: .seconds(5)) {
                if case .line(let line) = item, line.hasPrefix("/") { answer = line }
            }
        } catch { return nil }
        guard let answer, FileManager.default.isExecutableFile(atPath: answer) else { return nil }
        return URL(filePath: answer)
    }

    // MARK: Messages

    private static func message(_ request: Request) throws -> Data {
        var content: [[String: Any]] = []
        if let jpeg = request.jpeg {
            content.append(["type": "image", "source": [
                "type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString(),
            ]])
        }
        content.append(["type": "text", "text": request.prompt])
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        return try JSONSerialization.data(withJSONObject: message) + Data("\n".utf8)
    }

    private static func error(from result: StreamLine, limitReached: Bool, resetsAt: Date?) -> ClaudeError {
        let text = result.result ?? ""
        func mentions(_ phrases: String...) -> Bool { phrases.contains { text.localizedCaseInsensitiveContains($0) } }
        if result.api_error == "no_credential" || result.api_error_status == 401 || mentions("/login", "claude auth login") {
            return .notLoggedIn
        }
        if limitReached || mentions("hit your limit", "usage limit", "session limit", "weekly limit", "spend limit",
                                    "usage credits") {
            return .usageLimit(resetsAt: limitReached ? resetsAt : nil)
        }
        return .failed(text.isEmpty ? "unknown problem." : String(text.prefix(300)))
    }

    private static func structuredOutput(in line: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let output = object["structured_output"] as? [String: Any] else { return nil }
        return try? JSONSerialization.data(withJSONObject: output)
    }
}

/// One line of `--output-format stream-json`, with only the fields used here.
private struct StreamLine: Decodable {
    struct Event: Decodable { var delta: Delta? }
    struct Delta: Decodable { var text: String? }
    struct RateLimit: Decodable { var status: String?; var resetsAt: Double? }
    struct Usage: Decodable {
        var input_tokens, cache_creation_input_tokens, cache_read_input_tokens, output_tokens: Int?
    }

    var type: String
    var event: Event?
    var rate_limit_info: RateLimit?
    var is_error: Bool?
    var result: String?
    var api_error: String?
    var api_error_status: Int?
    var usage: Usage?
    var total_cost_usd: Double?

    var totals: ClaudeUsage {
        ClaudeUsage(
            calls: 1,
            inputTokens: (usage?.input_tokens ?? 0) + (usage?.cache_creation_input_tokens ?? 0)
                + (usage?.cache_read_input_tokens ?? 0),
            outputTokens: usage?.output_tokens ?? 0,
            listPriceUSD: total_cost_usd ?? 0)
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
