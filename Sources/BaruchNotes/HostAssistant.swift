import Foundation

/// The AI of the app that shows Baruch, reached through a closure the app gives.
public struct HostAssistant: Assistant {
    public typealias Answer = @Sendable (AssistantRequest) async throws -> AsyncThrowingStream<String, any Error>
    public enum Readiness: Sendable {
        case ready
        /// No AI is set up at all.
        case notSetUp
        /// There is one, but it can't help during a call. Why, as a sentence for the user.
        case unavailable(String)
    }
    private let readiness: @Sendable () async -> Readiness
    private let answer: Answer

    /// `answer` gives the reply piece by piece, each piece only what is new. With a `jsonSchema` it should ask its model for
    /// JSON that follows the schema; words or a code fence around it are fine. Throw a `ClaudeError` to say what is wrong.
    /// The prompt holds what others said on the call, so the model must get no tools with it. Without a `readiness` of
    /// `ready` there is only the transcript, and the screens say why.
    public init(readiness: @escaping @Sendable () async -> Readiness = { .ready }, answer: @escaping Answer) {
        (self.readiness, self.answer) = (readiness, answer)
    }

    public func account() async throws -> ClaudeAccount {
        let readiness = await readiness()
        if case .unavailable(let reason) = readiness { throw ClaudeError.unavailable(reason) }
        var isLoggedIn = false
        if case .ready = readiness { isLoggedIn = true }
        return ClaudeAccount(isLoggedIn: isLoggedIn, email: nil, organization: nil, plan: nil)
    }

    public func stream(_ request: AssistantRequest) -> AsyncThrowingStream<AssistantPart, any Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    var text = ""
                    for try await piece in try await answer(request) {
                        text += piece
                        if request.jsonSchema == nil { continuation.yield(.text(piece)) }
                    }
                    try Task.checkCancellation()
                    let json = request.jsonSchema == nil ? nil : Self.json(in: text)
                    if request.jsonSchema != nil, json == nil { throw ClaudeError.wrongFormat }
                    continuation.yield(.reply(AssistantReply(text: text, json: json, usage: ClaudeUsage(calls: 1))))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            // Ends the stream itself, so a host that doesn't stop when it is cancelled can't hold up the call.
            let limit = Task {
                try await Task.sleep(for: request.timeout)
                continuation.finish(throwing: ClaudeError.timedOut)
            }
            continuation.onTermination = { _ in
                work.cancel()
                limit.cancel()
            }
        }
    }

    public func prepare(_ request: AssistantRequest) {}
    public func stopWaiting() {}

    public var canLookUp: Bool { false }
    public func lookUpTools(timeout: Duration) async throws -> ClaudeCLI.LookUp { throw ClaudeError.failed("it can't look things up.") }

    /// The longest JSON object in the text, whatever is written around it.
    static func json(in text: String) -> Data? {
        let bytes = Array(text.utf8)
        var best: Data?
        var start = 0
        while let open = bytes[start...].firstIndex(of: UInt8(ascii: "{")) {
            start = open + 1
            guard let end = end(of: open, in: bytes) else { continue }
            let object = Data(bytes[open...end])
            guard (try? JSONSerialization.jsonObject(with: object)) is [String: Any] else { continue }
            if object.count > best?.count ?? 0 { best = object }
            start = end + 1
        }
        return best
    }

    /// Where the brace at `open` is closed, leaving out braces inside strings.
    private static func end(of open: Int, in bytes: [UInt8]) -> Int? {
        var depth = 0, isInString = false, isEscaped = false
        for i in open..<bytes.count {
            if isEscaped { isEscaped = false; continue }
            switch bytes[i] {
            case UInt8(ascii: "\\") where isInString: isEscaped = true
            case UInt8(ascii: "\""): isInString.toggle()
            case UInt8(ascii: "{") where !isInString: depth += 1
            case UInt8(ascii: "}") where !isInString:
                depth -= 1
                if depth == 0 { return i }
            default: break
            }
        }
        return nil
    }
}
