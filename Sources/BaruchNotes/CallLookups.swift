import Foundation
import Observation

/// Looks things up beside a call, in the user's accounts or on the web, and never holds up the answers.
///
/// A line that may call for it goes to a small model without tools, which picks where to look and writes the query. Only
/// the query goes to a second run, which may read but not change anything. One lookup at a time.
@MainActor @Observable
public final class CallLookups {
    /// By themselves, in one call. The user can always ask for more.
    public static let maximum = 12

    /// What the decision is made from.
    struct Conversation {
        var language: NotesLanguage
        var background, userName: String
        var participants: [String]
        /// The last minutes.
        var recent: [TranscriptLine]
        var microphoneOnly: Bool
    }

    /// What happens behind the lookups, for the demo and debugging. It changes nothing.
    public enum Trace: Sendable {
        case cue(String)
        case decided(LookupKind?, query: String, seconds: Double)
        /// Already looked up, or over the limit.
        case dropped(query: String)
        case ended(Lookup, seconds: Double, toolsUsed: [String], deniedTools: [String])
    }
    @ObservationIgnored public var trace: (@MainActor (Trace) -> Void)?

    /// What to show, newest last: everything found, and what the user asked for whatever came of it.
    public private(set) var shown: [Lookup] = []
    /// The user's own request is on its way.
    public var isLooking: Bool { shown.last?.state == .looking }
    /// Where this assistant can look at all.
    public var possible: Set<LookupKind> { assistant.lookups }
    /// Where it may look. Always within what the assistant can do; empty turns lookups off.
    public var allowed: Set<LookupKind> {
        get { choice }
        set {
            let old = choice
            choice = newValue.intersection(assistant.lookups)
            if !choice.isSuperset(of: old) { cancelRun() }
        }
    }
    private var choice: Set<LookupKind>

    /// How long one may take in all, with the decision.
    @ObservationIgnored var limit = Duration.seconds(25)
    /// A question often goes on in the next line.
    @ObservationIgnored var settling = Duration.seconds(1)
    @ObservationIgnored var conversation: () -> Conversation? = { nil }
    @ObservationIgnored var onUsage: (ClaudeUsage) -> Void = { _ in }

    @ObservationIgnored private let assistant: any Assistant
    @ObservationIgnored private var run: (id: UUID, task: Task<Void, Never>)?
    /// When a line that came during a lookup was heard. Only the latest counts.
    @ObservationIgnored private var waiting: Date?
    @ObservationIgnored private var done: [Lookup] = []
    @ObservationIgnored private(set) var automaticCount = 0
    @ObservationIgnored private var isOver = false

    init(assistant: any Assistant, allowed: Set<LookupKind>) {
        self.assistant = assistant
        choice = allowed.intersection(assistant.lookups)
    }

    /// For each finished line, whoever said it.
    func heard(_ line: TranscriptLine, language: NotesLanguage, userName: String) {
        guard !isOver, !allowed.isEmpty, automaticCount < Self.maximum,
              LookupCue.isIn(line.text, language: language, userName: userName) else { return }
        trace?(.cue(line.text))
        waiting = Date()
        startWaiting()
    }

    /// Looks up whatever was just said and shows what came of it. It takes the place of one that runs by itself.
    public func lookUpNow() {
        guard !isOver, !allowed.isEmpty, !isLooking else { return }
        cancelRun()
        waiting = nil
        start(isRequested: true)
    }

    /// Ends everything, for good. What was found stays.
    public func stop() {
        isOver = true
        cancelRun()
    }

    private func cancelRun() {
        run?.task.cancel()
        run = nil
        shown.removeAll { $0.state == .looking }
    }

    private func startWaiting() {
        guard run == nil, !isOver, let heard = waiting else { return }
        waiting = nil
        // The talk has moved on.
        if Date().timeIntervalSince(heard) < 20 { start(isRequested: false) }
    }

    private func start(isRequested: Bool) {
        let id = UUID(), lookup = Lookup(isRequested: isRequested)
        if isRequested { shown.append(lookup) }
        let task = Task {
            if !isRequested { try? await Task.sleep(for: settling) }
            guard !Task.isCancelled else { return }
            await perform(lookup)
            guard run?.id == id else { return }
            run = nil
            startWaiting()
        }
        run = (id, task)
    }

    private func perform(_ start: Lookup) async {
        var lookup = start
        let began = ContinuousClock.now, end = began + limit
        func seconds() -> Double { (ContinuousClock.now - began).seconds }
        do {
            guard let conversation = conversation() else { return }
            let decision = try await decide(from: conversation, isRequested: lookup.isRequested, before: end)
            try Task.checkCancellation()
            // It can only pick from what is allowed; this makes sure.
            let kind = decision.kind.flatMap { allowed.contains($0) ? $0 : nil }
            trace?(.decided(kind, query: decision.query, seconds: seconds()))
            guard let kind else {
                lookup.state = .nothing
                return show(lookup)
            }
            (lookup.kind, lookup.query) = (kind, decision.query)
            if let earlier = done.last(where: { $0.kind == kind && Lookup.isSame($0.query, lookup.query) }) {
                // Asked for again, a fact comes back at once, and what wasn't found is worth another try.
                if !lookup.isRequested { trace?(.dropped(query: lookup.query)); return }
                if earlier.state == .found {
                    shown.removeAll { $0.id == earlier.id }
                    (lookup.facts, lookup.state) = (earlier.facts, .found)
                    return show(lookup)
                }
            }
            if !lookup.isRequested {
                guard automaticCount < Self.maximum else { return }
                automaticCount += 1
            }
            let reply = try await fetch(kind, decision.query, in: conversation, before: end)
            try Task.checkCancellation()
            onUsage(reply.usage)
            lookup.facts = Lookup.facts(in: reply.text)
            lookup.state = lookup.facts.isEmpty ? .nothing : .found
            trace?(.ended(lookup, seconds: seconds(), toolsUsed: reply.toolsUsed, deniedTools: reply.deniedTools))
        } catch {
            guard !Task.isCancelled else { return }
            lookup.state = .failed(error as? ClaudeError ?? .failed(error.localizedDescription))
            trace?(.ended(lookup, seconds: seconds(), toolsUsed: [], deniedTools: []))
        }
        // Also one that failed: trying it again each time the topic comes back would use up the limit.
        if lookup.kind != nil { done.append(lookup) }
        show(lookup)
    }

    /// One that nobody asked for shows only if it found something.
    private func show(_ lookup: Lookup) {
        if let index = shown.firstIndex(where: { $0.id == lookup.id }) { shown[index] = lookup }
        else if lookup.state == .found { shown.append(lookup) }
    }

    private func decide(from conversation: Conversation, isRequested: Bool, before end: ContinuousClock.Instant) async throws -> LookupDecision {
        let kinds = LookupKind.allCases.filter(allowed.contains)
        let reply = try await assistant.run(AssistantRequest(
            instructions: Prompts.lookupInstructions(kinds, microphoneOnly: conversation.microphoneOnly),
            // What was found stays out: words from the user's email must not end up in a web search.
            prompt: Prompts.lookupPrompt(conversation, earlier: done.map(\.query), isRequested: isRequested),
            timeout: min(.seconds(10), try left(until: end)), isSmall: true))
        onUsage(reply.usage)
        // Asked for in words: Claude Code's own way to return JSON took a second turn, 7.7 seconds in place of 1.6.
        guard let json = HostAssistant.json(in: reply.text), let decision = try? JSONDecoder().decode(LookupDecision.self, from: json) else {
            throw ClaudeError.wrongFormat
        }
        return decision
    }

    private func fetch(_ kind: LookupKind, _ query: String, in conversation: Conversation, before end: ContinuousClock.Instant) async throws -> AssistantReply {
        switch kind {
        case .accounts:
            // Listed anew each time. A tool that appeared since the last time could be allowed by the user's own settings.
            let tools = try await assistant.lookUpTools(timeout: min(.seconds(10), try left(until: end)))
            try Task.checkCancellation()
            return try await assistant.run(AssistantRequest(
                instructions: Prompts.accountsInstructions(conversation.language),
                prompt: Prompts.accountsPrompt(query, now: Date(), userName: conversation.userName, participants: conversation.participants),
                timeout: try left(until: end), tools: .accounts(tools)))
        case .web:
            return try await assistant.run(AssistantRequest(
                instructions: Prompts.webInstructions(conversation.language), prompt: Prompts.webPrompt(query),
                timeout: try left(until: end), tools: .web))
        }
    }

    private func left(until end: ContinuousClock.Instant) throws -> Duration {
        let left = end - ContinuousClock.now
        guard left > .zero else { throw ClaudeError.timedOut }
        return left
    }
}
