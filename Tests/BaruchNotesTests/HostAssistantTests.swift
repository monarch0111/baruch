import Foundation
import Synchronization
import Testing
@testable import BaruchNotes

struct HostAssistantTests {
    private let request = AssistantRequest(instructions: "fixed", prompt: "words")
    private var schemaRequest: AssistantRequest { AssistantRequest(instructions: "fixed", prompt: "words", jsonSchema: #"{"type":"object"}"#) }

    private func says(_ pieces: String...) -> HostAssistant {
        HostAssistant { _ in AsyncThrowingStream { for piece in pieces { $0.yield(piece) }; $0.finish() } }
    }

    @Test func givesEachPieceThenTheWholeReply() async throws {
        var pieces: [String] = [], whole: AssistantReply?
        for try await part in says("About ", "340.").stream(request) {
            switch part {
            case .text(let text): pieces.append(text)
            case .reply(let reply): whole = reply
            }
        }
        #expect(pieces == ["About ", "340."])
        #expect(whole?.text == "About 340." && whole?.json == nil && whole?.usage.calls == 1)
    }

    @Test(arguments: [
        #"{"a":"x"}"#,
        "```json\n{\"a\":\"x\"}\n```",
        #"Here you go {really}: {"a":"x"} Hope that helps {}."#,
        #"An open { brace, then {"a":"x"}"#,
    ])
    func findsTheJSONInTheText(_ text: String) async throws {
        let json = try #require(try await says(text).run(schemaRequest).json)
        #expect(try JSONDecoder().decode([String: String].self, from: json) == ["a": "x"])
    }

    @Test func bracesAndQuotesInsideStringsAreText() throws {
        let object = #"{"summary":"He said \"use } and {\" שלום","more":{"b":[1,{"c":2}]}}"#
        #expect(HostAssistant.json(in: "Sure!\n\(object)\nDone.") == Data(object.utf8))
    }

    @Test(arguments: ["", "No JSON here.", #"{"a":"cut off"#, "[1,2]", "{not: json}"])
    func noObjectIsAnError(_ text: String) async {
        await #expect(throws: ClaudeError.wrongFormat) { try await says(text).run(schemaRequest) }
    }

    @Test func theHostsOwnErrorGetsThrough() async {
        let assistant = HostAssistant { _ in throw ClaudeError.usageLimit(resetsAt: nil) }
        await #expect(throws: ClaudeError.usageLimit(resetsAt: nil)) { try await assistant.run(request) }
    }

    @Test func timesOutEvenIfTheHostIgnoresCancelling() async {
        let assistant = HostAssistant { _ in
            await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + 5) { done.resume() } }
            return AsyncThrowingStream { $0.finish() }
        }
        var request = request
        request.timeout = .milliseconds(100)
        let started = ContinuousClock.now
        await #expect(throws: ClaudeError.timedOut) { try await assistant.run(request) }
        #expect(ContinuousClock.now - started < .seconds(4))
    }

    @MainActor @Test func cancellingReachesTheHost() async {
        let state = Mutex((asked: false, cancelled: false))
        let assistant = HostAssistant { _ in
            AsyncThrowingStream { continuation in
                continuation.onTermination = { _ in state.withLock { $0.cancelled = true } }
                state.withLock { $0.asked = true }
            }
        }
        let request = request
        let run = Task { try await assistant.run(request) }
        #expect(await eventually { state.withLock { $0.asked } })
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(await eventually { state.withLock { $0.cancelled } })
    }

    @Test func neverLooksThingsUp() async {
        let asked = Mutex(false)
        let assistant = HostAssistant { _ in
            asked.withLock { $0 = true }
            return AsyncThrowingStream { $0.finish() }
        }
        await #expect(throws: ClaudeError.self) { try await Briefing(language: .english).write(using: assistant) }
        #expect(!asked.withLock { $0 })
    }

    @Test func saysWhetherAnAIIsSetUp() async throws {
        let missing = HostAssistant(readiness: { .notSetUp }) { _ in AsyncThrowingStream { $0.finish() } }
        #expect(try await !missing.account().isLoggedIn)
        #expect(try await says().account().isLoggedIn)
        #expect(!ClaudeError.notLoggedIn.message(for: nil).contains("Claude"))
        let small = HostAssistant(readiness: { .unavailable("Too small.") }) { _ in AsyncThrowingStream { $0.finish() } }
        await #expect(throws: ClaudeError.unavailable("Too small.")) { try await small.account() }
    }

    @MainActor @Test func lateBackgroundReachesTheNextAnswer() async throws {
        let prompts = Mutex<[String]>([])
        let assistant = HostAssistant { request in
            prompts.withLock { $0.append(request.prompt) }
            return AsyncThrowingStream { $0.yield("Say this."); $0.finish() }
        }
        let call = CallNotes(assistant: assistant, configuration: .init(language: .english, background: "We sell boats"))
        call.addBackground(" \n")
        call.addBackground("Rafi leads sales")
        #expect(call.background == "We sell boats\n\nRafi leads sales")
        call.answerNow("Who leads sales?")
        #expect(await eventually { call.answers.first?.state == .done })
        #expect(prompts.withLock { $0.first?.contains("Rafi leads sales") } == true)
        call.cancel()
    }
}
