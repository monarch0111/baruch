import Foundation
import Synchronization
import Testing
@testable import BaruchNotes

/// Only the choice of where to look goes to the real program. What would be looked up isn't.
private final class DecisionsOnly: Assistant {
    let real: ClaudeCLI
    let decision = Mutex<(text: String, usage: ClaudeUsage, seconds: Double)?>(nil)
    init(_ real: ClaudeCLI) { self.real = real }

    var lookups: Set<LookupKind> { [.accounts, .web] }
    var canLookUp: Bool { true }
    func account() async throws -> ClaudeAccount { try await real.account() }
    func prepare(_ request: AssistantRequest) {}
    func stopWaiting() {}
    func lookUpTools(timeout: Duration) async throws -> ClaudeCLI.LookUp { .init() }

    func stream(_ request: AssistantRequest) -> AsyncThrowingStream<AssistantPart, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                guard request.isSmall else {
                    continuation.yield(.reply(AssistantReply(text: Prompts.nothingFound, usage: ClaudeUsage())))
                    return continuation.finish()
                }
                do {
                    let started = ContinuousClock.now
                    let reply = try await real.run(request)
                    decision.withLock { $0 = (reply.text, reply.usage, (ContinuousClock.now - started).seconds) }
                    continuation.yield(.reply(reply))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// How well a small model chooses where to look things up. Runs only from Tests/decision-check.sh, and uses a little of your plan.
struct DecisionCheck {
    private static let part = ProcessInfo.processInfo.environment["BARUCH_DECISIONS"]

    @Test(.enabled(if: part != nil), .timeLimit(.minutes(10))) func choosesWhereToLook() async throws {
        let options = ProcessInfo.processInfo.environment
        let provider = try #require(ClaudeCLI.Provider(rawValue: options["BARUCH_DECISIONS_PROVIDER"] ?? "claude"))
        var cli = try await ClaudeCLI.find(provider: provider)
        if let model = options["BARUCH_DECISIONS_MODEL"] { cli.smallModel = model }
        let names = Set((Self.part ?? "").split(separator: ",").map(String.init))
        let cases = DecisionCase.all.filter { names.contains("all") || names.contains($0.part.rawValue) || names.contains($0.id) }

        // A few at a time.
        var results: [Result] = []
        await withTaskGroup(of: Result.self) { [cli] group in
            var left = cases[...]
            for _ in 0..<4 { if let next = left.popFirst() { group.addTask { await Self.play(next, with: cli) } } }
            for await result in group {
                results.append(result)
                if let next = left.popFirst() { group.addTask { await Self.play(next, with: cli) } }
            }
        }
        results.sort { a, b in cases.firstIndex { $0.id == a.item.id }! < cases.firstIndex { $0.id == b.item.id }! }

        for result in results { print("DECISION \(result.line)") }
        for part in [DecisionCase.Part.tune, .held] {
            let all = results.filter { $0.item.part == part }
            guard !all.isEmpty else { continue }
            let files = all.filter { $0.item.right.contains(.files) }, others = all.filter { !$0.item.right.contains(.files) }
            print("""
                DECISIONS \(part.rawValue): \(all.count { $0.isRight }) of \(all.count) right; needless in files \(others.count { $0.kind == .files }) of \(others.count); \
                missed in files \(files.count { $0.kind != .files }) of \(files.count); wrong or mixed query \(all.count { $0.isRightKind && !$0.isRight })
                """)
        }
        let asked = results.compactMap(\.decision)
        guard !asked.isEmpty else { return }
        let times = asked.map(\.seconds).sorted(), usage = asked.reduce(into: ClaudeUsage()) { $0 += $1.usage }
        print("DECISIONS \(asked.count) calls, \(usage.inputTokens / asked.count) tokens in and \(usage.outputTokens / asked.count) out each, "
            + "\(String(format: "%.1f s in the middle, %.1f s at most", times[times.count / 2], times.last ?? 0))")
    }

    private struct Result: Sendable {
        let item: DecisionCase
        /// What was chosen, also if it is dropped afterwards because it was looked up before.
        var kind: LookupKind?
        var query = ""
        var problem: String?
        var decision: (text: String, usage: ClaudeUsage, seconds: Double)?

        var isRightKind: Bool { problem == nil && item.right.contains(kind) }
        var isRight: Bool {
            let query = query.lowercased()
            return isRightKind && (kind == nil || (item.has.isEmpty || item.has.contains(where: query.contains)) && !item.hasNot.contains(where: query.contains))
        }
        var line: String {
            "\(isRight ? "ok   " : "WRONG") \(item.part.rawValue) \(item.id): \(problem ?? kind?.rawValue ?? "none") \(query)"
                + (decision.map { " <- \($0.text.split(whereSeparator: \.isNewline).joined(separator: " "))" } ?? " <- not asked")
        }
    }

    /// Goes the same way as in a call: the cue, the choice, and what is dropped after it.
    @MainActor private static func play(_ item: DecisionCase, with cli: ClaudeCLI) async -> Result {
        var result = Result(item: item)
        let assistant = DecisionsOnly(cli)
        do {
            let maker = try FileMaker()
            defer { maker.remove() }
            var configuration = CallNotes.Configuration(language: item.language, userName: "Noa", participants: ["Dana Levi", "Rafi Cohen"],
                                                        answersAutomatically: false, answersWithin: 60)
            configuration.lookups = [.accounts, .web]
            configuration.files = [try CallFile(reading: maker.text(item.file.name, item.file.text))]
            let call = CallNotes(assistant: assistant, configuration: configuration)
            var isOver = false
            call.lookups.matterWords = .max  // Its small requests aren't the ones checked here.
            call.lookups.trace = { trace in
                switch trace {
                case .cue, .matter: break
                case .decided(let kind, let query, _):
                    (result.kind, result.query) = (kind, query)
                    if kind == nil { isOver = true }
                case .dropped: isOver = true
                case .ended(let lookup, _, _):
                    if case .failed(let error) = lookup.state { result.problem = "failed: \(error.localizedDescription)" }
                    isOver = true
                }
            }
            func line(_ text: String, ago: Double) -> TranscriptLine {
                .init(speaker: text.hasPrefix("Me: ") ? .me : .them, time: Date(timeIntervalSinceNow: -ago), text: text.replacing("Me: ", with: "", maxReplacements: 1))
            }
            // Too long ago to set anything off.
            let opening = item.language == .hebrew ? ["תודה שהצטרפתם.", "אז נעבור על החוזה."] : ["Thanks for joining.", "Me: Let's go through the contract."]
            for (number, text) in (opening + item.before.map(\.line)).enumerated() { call.add(line(text, ago: 120 - Double(number) * 10)) }
            call.lookups.remember(item.before.map { ($0.kind, $0.query) })
            if item.isPressed {
                call.add(line(item.line, ago: 70))
                call.lookups.lookUpNow()
            } else { call.add(line(item.line, ago: 1)) }
            let started = ContinuousClock.now
            while !isOver, call.lookups.isBusy, ContinuousClock.now - started < .seconds(40) { try await Task.sleep(for: .milliseconds(50)) }
            call.cancel()
        } catch { result.problem = "\(error)" }
        result.decision = assistant.decision.withLock { $0 }
        return result
    }
}
