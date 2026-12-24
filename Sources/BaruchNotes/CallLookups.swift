import Foundation
import Observation

/// Looks things up beside a call, in the user's files for it, their accounts or on the web, and never holds up the answers.
///
/// A line that may call for it goes to a small model without tools, which picks where to look and writes the query. Only
/// the query goes to a second run, which may read but not change anything. One such lookup at a time.
///
/// Beside that it follows what the call is about. Every half minute or so a small model gets what was said since, with its own summary
/// of what came before. When it finds that something from before the call would help, a side agent looks for it in the user's
/// accounts, files and past calls and on the web, without anyone asking, and comes back with a few facts. Of this call it gets the
/// topic and who is on it, never what was said, and with that the notes of the last calls.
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
        /// How many of the last lines to look something up for. The ones before only tell what they are about.
        var newCount = 0
        var earlier: ArraySlice<TranscriptLine> { recent.dropLast(newCount) }
        var justSaid: ArraySlice<TranscriptLine> { recent.suffix(newCount) }
    }

    /// What the user gave for this call. They are used whatever `allowed` says: they were added to be used.
    @ObservationIgnored var files = CallFiles() {
        didSet {
            guard !isLettingGo else { return }
            let gone = Set(oldValue.files.map(\.id)).subtracting(files.files.map(\.id))
            if !gone.isEmpty {
                if run?.kind == .files || kinds.isEmpty { cancelRun() }
                // Not only from now on: a file added by mistake should leave nothing behind.
                func left(_ lookups: [Lookup]) -> [Lookup] {
                    lookups.compactMap { lookup in
                        guard lookup.kind == .files, lookup.state == .found else { return lookup }
                        var lookup = lookup
                        lookup.facts.removeAll { $0.file.map(gone.contains) ?? false }
                        return lookup.facts.isEmpty ? nil : lookup
                    }
                }
                (shown, done) = (left(shown), left(done))
            }
            // What wasn't found may be in the new one.
            done.removeAll { $0.kind == .files && $0.state != .found }
        }
    }
    @ObservationIgnored private var isLettingGo = false

    /// Once the call is over: their text goes, and what was found in them stays.
    func letGoOfFiles() {
        stop()
        isLettingGo = true
        files = CallFiles()
    }

    /// Where the next lookup may go.
    private var kinds: [LookupKind] { LookupKind.allCases.filter { $0 == .files ? !files.isEmpty : allowed.contains($0) } }

    /// What happens behind the lookups, for the demo and debugging. It changes nothing.
    public enum Trace: Sendable {
        case cue(String)
        case decided(LookupKind?, query: String, seconds: Double)
        /// Already looked up, or over the limit.
        case dropped(query: String)
        /// What to look for about the call as a whole, or nil if there is nothing, or not yet.
        case matter(String?, web: String, wantsCV: Bool, summary: String, seconds: Double)
        case ended(Lookup, seconds: Double, AssistantReply?)
    }
    @ObservationIgnored public var trace: (@MainActor (Trace) -> Void)?

    /// What to show, newest last: everything found, and what the user asked for whatever came of it.
    public private(set) var shown: [Lookup] = []
    /// The user's own request is on its way.
    public var isLooking: Bool { shown.contains { $0.state == .looking } }
    /// Where this assistant can look at all, besides the files.
    public var possible: Set<LookupKind> { assistant.lookups }
    /// Where it may look besides the files. Always within what the assistant can do; empty turns those lookups off.
    public var allowed: Set<LookupKind> {
        get { choice }
        set {
            let old = choice
            choice = newValue.intersection(assistant.lookups)
            guard !choice.isSuperset(of: old) else { return }
            // One that is still choosing goes on, and can only choose what is left.
            if let run, !(run.kind.map(kinds.contains) ?? !kinds.isEmpty) { cancelRun() }
            if !choice.contains(.accounts) {
                callOffMatter()
            } else if !choice.contains(.web), var topic = currentMatter, !topic.web.isEmpty {
                callOffMatter()
                failedMatters.removeAll { $0 == topic }
                topic.web = ""
                if let index = matters.lastIndex(where: { Lookup.isSame($0.query, topic.query) }) { matters[index].web = "" }
                currentMatter = topic
                follow { [weak self] in await self?.lookInto(topic, isRetry: false) }
            }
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
    @ObservationIgnored private var run: (id: UUID, task: Task<Void, Never>, kind: LookupKind?)?
    /// Talk about a file isn't always a question, so it counts as a reason to look, but not on every line.
    @ObservationIgnored private var lastTouch: Date?
    @ObservationIgnored var touchInterval: TimeInterval = 20
    /// When a line that came during a lookup was heard. Only the latest counts.
    @ObservationIgnored private var waiting: Date?
    /// The first line that called for a lookup since the last decision.
    @ObservationIgnored private var cued: TranscriptLine.ID?
    /// The last line there was when something was found. What was said until then has been dealt with. What came to nothing or
    /// was called off hasn't: the user may never have seen that it was tried, and ask for just that.
    @ObservationIgnored private var dealtWith: TranscriptLine.ID?
    @ObservationIgnored private var done: [Lookup] = []
    @ObservationIgnored private(set) var automaticCount = 0
    @ObservationIgnored private var isOver = false

    /// How much new talk it takes to ask again what the call is about, and how long at least.
    @ObservationIgnored var matterWords = 30
    @ObservationIgnored var matterInterval: TimeInterval = 30
    /// It answers no question, so it may take its time to read.
    @ObservationIgnored var matterLimit = Duration.seconds(75)
    @ObservationIgnored var earlierCalls: @MainActor () -> [EarlierCall] = { [] }
    @ObservationIgnored private var matterRun: (id: UUID, task: Task<Void, Never>)?
    /// Said since the last check that worked, and what that one made of everything before.
    @ObservationIgnored private var unread: [TranscriptLine] = []
    @ObservationIgnored private var callSoFar = ""
    /// About eight minutes of talk, for when checks failed or waited for a long lookup.
    private static let unreadLength = 6_000
    @ObservationIgnored private var lastMatterCheck: Date?
    /// Looked into already. Not in `done`: a question about one of them is still worth its own lookup.
    @ObservationIgnored private var matters: [MatterDecision.Topic] = []
    /// Those that went wrong or were called off. Each gets one more try, at a later check that has nothing new.
    @ObservationIgnored private var failedMatters: [MatterDecision.Topic] = []
    /// The one being looked into.
    @ObservationIgnored private var currentMatter: MatterDecision.Topic?

    init(assistant: any Assistant, allowed: Set<LookupKind>) {
        self.assistant = assistant
        choice = allowed.intersection(assistant.lookups)
    }

    /// For each finished line, whoever said it. One that comes late calls for no lookup of its own, but still tells what the call is about.
    func heard(_ line: TranscriptLine, language: NotesLanguage, userName: String, isLate: Bool = false) {
        followMatter(after: line)
        guard !isLate, !isOver, !kinds.isEmpty, automaticCount < Self.maximum else { return }
        if !LookupCue.isIn(line.text, language: language, userName: userName) {
            guard lastTouch.map({ Date().timeIntervalSince($0) >= touchInterval }) ?? true, files.isTouched(by: line.text) else { return }
            lastTouch = Date()
        }
        trace?(.cue(line.text))
        waiting = Date()
        cued = cued ?? line.id
        startWaiting()
    }

    /// Looks up whatever was just said and shows what came of it. It takes the place of one that runs by itself.
    public func lookUpNow() {
        guard !isOver, !kinds.isEmpty, !isLooking else { return }
        cancelRun()
        (waiting, cued) = (nil, nil)
        start(isRequested: true)
    }

    /// Ends everything, for good. What was found stays.
    public func stop() {
        isOver = true
        cancelRun()
        callOffMatter()
    }

    /// For tests: as if these had been looked up and found, for the talk so far.
    func remember(_ lookups: [(kind: LookupKind, query: String)]) {
        if !lookups.isEmpty { dealtWith = conversation()?.recent.last?.id }
        done += lookups.map { found in
            var lookup = Lookup(isRequested: false)
            (lookup.kind, lookup.query, lookup.state) = (found.kind, found.query, .found)
            return lookup
        }
    }
    var isBusy: Bool { run != nil }
    /// For tests.
    var isFollowing: Bool { matterRun != nil }

    private func cancelRun() {
        run?.task.cancel()
        run = nil
        shown.removeAll { $0.state == .looking }
    }

    private func startWaiting() {
        guard run == nil, !isOver, let heard = waiting else { return }
        waiting = nil
        // The talk has moved on.
        if Date().timeIntervalSince(heard) < 20 { start(isRequested: false) } else { cued = nil }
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
        run = (id, task, nil)
    }

    // MARK: What the call is about

    private func callOffMatter() {
        matterRun?.task.cancel()
        matterRun = nil
        if let currentMatter { failedMatters.append(currentMatter) }
        currentMatter = nil
    }

    private func follow(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        matterRun = (id, Task {
            await work()
            guard matterRun?.id == id else { return }
            (matterRun, currentMatter) = (nil, nil)
        })
    }

    private func followMatter(after line: TranscriptLine) {
        guard !isOver, allowed.contains(.accounts) else { return unread = [] }
        unread.append(line)
        var length = unread.reduce(0) { $0 + $1.text.count }
        while length > Self.unreadLength, unread.count > 1 { length -= unread.removeFirst().text.count }
        guard matterRun == nil, lastMatterCheck.map({ Date().timeIntervalSince($0) >= matterInterval }) ?? true,
              unread.reduce(0, { $0 + $1.wordCount }) >= matterWords else { return }
        lastMatterCheck = Date()
        follow { [weak self] in await self?.checkMatter() }
    }

    /// Asks what the call is about, and looks into it if that is new.
    private func checkMatter() async {
        let began = ContinuousClock.now
        guard let conversation = conversation(), let last = unread.last?.id else { return }
        let decision: MatterDecision
        do {
            let reply = try await assistant.run(AssistantRequest(
                instructions: Prompts.matterInstructions(searchesWeb: allowed.contains(.web), microphoneOnly: conversation.microphoneOnly),
                prompt: Prompts.matterPrompt(conversation, soFar: callSoFar, new: unread, earlier: matters.map(\.remembered)), timeout: .seconds(25), isSmall: true, isAboutCall: true))
            onUsage(reply.usage)
            try Task.checkCancellation()
            guard let json = HostAssistant.json(in: reply.text) else { return }
            decision = try JSONDecoder().decode(MatterDecision.self, from: json)
        } catch { return }  // The same lines come again with the next check.
        callSoFar = decision.summary
        if let index = unread.firstIndex(where: { $0.id == last }) { unread.removeFirst(index + 1) }
        // It may have been turned off since the question was sent.
        func allowedPart(_ topic: MatterDecision.Topic?) -> MatterDecision.Topic? {
            var topic = topic
            if !allowed.contains(.web) { topic?.web = "" }
            return topic
        }
        var topic = allowedPart(decision.topic)?.unseen(after: matters)
        let isRetry = topic == nil && !failedMatters.isEmpty
        var failed: MatterDecision.Topic?
        if let index = isRetry ? 0 : failedMatters.firstIndex(where: { Lookup.isSame($0.query, topic?.query ?? "") }) { failed = failedMatters.remove(at: index) }
        if let failed {
            // More is wanted of one that went wrong: one run brings both.
            var whole = topic ?? failed
            if whole.web.isEmpty { whole.web = failed.web }
            whole.wantsCV = whole.wantsCV || failed.wantsCV
            topic = allowedPart(whole)
        }
        trace?(.matter(topic?.query, web: topic?.web ?? "", wantsCV: topic?.wantsCV ?? false, summary: decision.summary, seconds: (ContinuousClock.now - began).seconds))
        guard let topic else { return }
        if let index = matters.lastIndex(where: { Lookup.isSame($0.query, topic.query) }) {
            // Without the web this time, it may still be searched for when that is on again.
            if !topic.web.isEmpty || failed?.web.isEmpty == false { matters[index].web = topic.web }
            matters[index].wantsCV = matters[index].wantsCV || topic.wantsCV
        } else {
            matters.append(topic)
        }
        await lookInto(topic, isRetry: isRetry, since: began)
    }

    /// Nobody asked for it, so whatever goes wrong stays unseen.
    private func lookInto(_ topic: MatterDecision.Topic, isRetry: Bool, since began: ContinuousClock.Instant = .now) async {
        let end = began + matterLimit
        func seconds() -> Double { (ContinuousClock.now - began).seconds }
        guard !Task.isCancelled, let conversation = conversation() else { return }
        currentMatter = topic
        var lookup = Lookup(isRequested: false)
        (lookup.kind, lookup.query, lookup.isAboutCall) = (.accounts, topic.query, true)
        do {
            // Listed anew each time, as for the other lookups. On a busy Mac that alone can take ten seconds.
            let tools = try await assistant.lookUpTools(timeout: min(.seconds(25), try left(until: end)))
            try Task.checkCancellation()
            let earlier = Array(earlierCalls().prefix(EarlierCall.most))
            // Hours of talk, so not on the main thread.
            let transcripts = await Task.detached { EarlierCallFiles(earlier) }.value
            defer { transcripts.remove() }
            try Task.checkCancellation()
            let found = try await assistant.run(AssistantRequest(
                instructions: Prompts.sideAgentInstructions(conversation.language, searchesWeb: !topic.web.isEmpty),
                prompt: Prompts.sideAgentPrompt(topic, now: Date(), userName: conversation.userName, participants: conversation.participants,
                                                pastCalls: zip(earlier, transcripts.paths).map { $0.described(at: $1) },
                                                // What is in the user's files stays out of the accounts and the web.
                                                shown: shown.filter { $0.kind != .files }.flatMap(\.facts).suffix(12).map(\.text)),
                timeout: try left(until: end), tools: .sideAgent(tools, searchesWeb: !topic.web.isEmpty)))
            onUsage(found.usage)
            try Task.checkCancellation()
            if let index = matters.lastIndex(where: { Lookup.isSame($0.query, topic.query) }) {
                let who = MatterDecision.who(in: found.text)
                if !who.isEmpty { matters[index].who = who }
            }
            // A question may have brought some of it up in the meantime.
            let known = shown.flatMap(\.facts)
            lookup.facts = Lookup.facts(in: found.text, most: 4).filter { fact in !known.contains { fact.isCovered(by: $0) } }
            lookup.state = lookup.facts.isEmpty ? .nothing : .found
            trace?(.ended(lookup, seconds: seconds(), found))
            show(lookup)
        } catch {
            guard !Task.isCancelled else { return }
            if !isRetry { failedMatters.append(topic) }
            lookup.state = .failed(error as? ClaudeError ?? .failed(error.localizedDescription))
            trace?(.ended(lookup, seconds: seconds(), nil))
        }
    }

    // MARK: One lookup

    private func perform(_ start: Lookup) async {
        var lookup = start
        let began = ContinuousClock.now, end = began + limit
        func seconds() -> Double { (ContinuousClock.now - began).seconds }
        do {
            guard var conversation = conversation() else { return }
            conversation.newCount = newCount(in: conversation.recent, isRequested: lookup.isRequested)
            cued = nil
            let decision = try await decide(from: conversation, isRequested: lookup.isRequested, before: end)
            try Task.checkCancellation()
            // It can only pick from what is allowed; this makes sure.
            let kind = decision.kind.flatMap { kinds.contains($0) ? $0 : nil }
            trace?(.decided(kind, query: decision.query, seconds: seconds()))
            guard let kind else {
                lookup.state = .nothing
                return show(lookup)
            }
            (lookup.kind, lookup.query) = (kind, decision.query)
            if let earlier = done.last(where: { $0.kind == kind && Lookup.isSame($0.query, lookup.query) }) {
                if earlier.state == .found { dealtWith = conversation.recent.last?.id }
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
            run?.kind = kind
            let excerpts = kind == .files ? files.excerpts(for: decision.query, length: CallFiles.lookupLength, fills: true) : []
            let reply = try await fetch(kind, decision.query, excerpts, in: conversation, before: end)
            onUsage(reply.usage)
            try Task.checkCancellation()
            lookup.facts = kind == .files ? Lookup.facts(in: reply.text, from: excerpts) : Lookup.facts(in: reply.text)
            lookup.state = lookup.facts.isEmpty ? .nothing : .found
            if lookup.state == .found { dealtWith = conversation.recent.last?.id }
            trace?(.ended(lookup, seconds: seconds(), reply))
        } catch {
            guard !Task.isCancelled else { return }
            lookup.state = .failed(error as? ClaudeError ?? .failed(error.localizedDescription))
            trace?(.ended(lookup, seconds: seconds(), nil))
        }
        // Also one that failed: trying it again each time the topic comes back would use up the limit.
        if lookup.kind != nil { done.append(lookup) }
        show(lookup)
    }

    /// One that nobody asked for shows only if it found something.
    private func show(_ lookup: Lookup) {
        // What answers a question belongs on its own card, so it leaves the one about the call.
        if lookup.state == .found, !lookup.isAboutCall {
            shown = shown.compactMap { card in
                guard card.isAboutCall else { return card }
                var card = card
                card.facts.removeAll { fact in lookup.facts.contains { fact.isCovered(by: $0) } }
                return card.facts.isEmpty ? nil : card
            }
        }
        if let index = shown.firstIndex(where: { $0.id == lookup.id }) { shown[index] = lookup }
        // The last one is on screen, and what the user is waiting for stays there.
        else if lookup.state == .found { shown.insert(lookup, at: shown.firstIndex { $0.state == .looking } ?? shown.endIndex) }
    }

    /// From the line that called for a lookup, or the last few when the user asks, but never what led to an earlier lookup.
    /// Told apart here, because a small model asked about "the end" of the talk takes the last question along with the new one.
    private func newCount(in lines: [TranscriptLine], isRequested: Bool) -> Int {
        func count(from id: TranscriptLine.ID?) -> Int? { lines.lastIndex { $0.id == id }.map { lines.count - $0 } }
        let said = isRequested ? 3 : min(count(from: cued) ?? 3, 6)
        // Nothing new since: the user asks about the same lines again.
        guard let new = count(from: dealtWith).map({ $0 - 1 }), new > 0 else { return min(said, lines.count) }
        return min(said, new, lines.count)
    }

    private func decide(from conversation: Conversation, isRequested: Bool, before end: ContinuousClock.Instant) async throws -> LookupDecision {
        let kinds = kinds
        let reply = try await assistant.run(AssistantRequest(
            instructions: Prompts.lookupInstructions(kinds, microphoneOnly: conversation.microphoneOnly),
            // What was found and what is in the files stay out: words from either must not end up in a web search.
            prompt: Prompts.lookupPrompt(conversation, files: files.overview(talk: conversation.justSaid.map(\.text)),
                                         // Asked for again, it should come back, not be left out.
                                         earlier: isRequested ? [] : done.map(\.query), isRequested: isRequested),
            timeout: min(.seconds(10), try left(until: end)), isSmall: true))
        onUsage(reply.usage)
        // Asked for in words: Claude Code's own way to return JSON took a second turn, 7.7 seconds in place of 1.6.
        guard let json = HostAssistant.json(in: reply.text), let decision = try? JSONDecoder().decode(LookupDecision.self, from: json) else {
            throw ClaudeError.wrongFormat
        }
        return decision
    }

    private func fetch(_ kind: LookupKind, _ query: String, _ excerpts: [CallFiles.Excerpt], in conversation: Conversation,
                       before end: ContinuousClock.Instant) async throws -> AssistantReply {
        switch kind {
        case .files:
            return try await assistant.run(AssistantRequest(
                instructions: Prompts.filesInstructions(conversation.language), prompt: Prompts.filesPrompt(query, excerpts),
                timeout: try left(until: end)))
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
