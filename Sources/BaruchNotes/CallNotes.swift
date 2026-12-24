import Foundation
import Observation

/// Notes and answers for one call. Feed it finished transcript lines; show its properties.
@MainActor @Observable
public final class CallNotes {
    public struct Configuration: Sendable {
        public var language: NotesLanguage
        /// Anything the user wants Claude to know before the call.
        public var background: String
        /// Helps tell questions for the user from questions for someone else on the call.
        public var userName: String
        /// Names of the other people on the call, if known. Helps with spelling and with who does what.
        public var participants: [String]
        public var interval: Duration
        /// The least time between updates of the hints for a big question.
        public var hintInterval = Duration.seconds(7)
        public var answersAutomatically: Bool
        /// Keeps a `claude` started for the next answer, for a live call where half a second matters.
        public var keepsClaudeReady: Bool
        /// Questions asked longer ago get no answer, because the talk has moved on. Nil answers them all.
        public var answersWithin: TimeInterval?
        /// Only the microphone is heard: everyone but the user is "Them", with a name, which is `TranscriptLine.someone` for
        /// a voice that may be the user's.
        public var microphoneOnly: Bool
        /// Where Baruch may look things up beside the call, as far as the assistant can.
        public var lookups: Set<LookupKind> = []
        /// What the user gave for this call. Can be changed during it.
        public var files: [CallFile] = []
        /// Earlier calls, newest first, for a call that continues one. The first `EarlierCall.most` are used, and only with `.accounts`.
        /// Asked for each time, so one that is deleted during the call is gone.
        public var earlierCalls: @MainActor @Sendable () -> [EarlierCall] = { [] }

        public init(language: NotesLanguage, background: String = "", userName: String = "",
                    participants: [String] = [], interval: Duration = .seconds(120), answersAutomatically: Bool = true, keepsClaudeReady: Bool = false,
                    answersWithin: TimeInterval? = nil, microphoneOnly: Bool = false) {
            self.microphoneOnly = microphoneOnly
            self.answersWithin = answersWithin
            self.language = language
            self.background = background
            self.userName = userName
            self.participants = participants
            self.interval = interval
            self.answersAutomatically = answersAutomatically
            self.keepsClaudeReady = keepsClaudeReady
        }
    }

    public private(set) var notes = LiveNotes()
    public private(set) var isUpdatingNotes = false
    /// Why the last notes update failed. Cleared by the next one that works, which also covers the missed text.
    public private(set) var notesError: ClaudeError?
    /// Newest last.
    public private(set) var answers: [Answer] = []
    /// The answer that helps now: the newest, or the hints for a big question once a side question is dealt with.
    public private(set) var currentAnswerID: Answer.ID?
    public private(set) var usage = ClaudeUsage()
    /// Time between notes updates. Can be changed during the call.
    public var interval: Duration { didSet { if timer != nil { startTimer() } } }
    public var answersAutomatically: Bool

    /// What happens behind the answers, for benchmarks and debugging. It changes nothing.
    public enum Trace: Sendable {
        /// Claude was asked for an answer. A detected question asked again (because it went on) keeps its id.
        case asked(Answer.ID, question: String?, detected: Bool)
        /// Claude decided a detected question needs no answer, so nothing shows.
        case skipped(Answer.ID, question: String?)
    }
    public var trace: (@MainActor (Trace) -> Void)?
    /// What is looked up beside the call. Answers use what was found; the notes don't, because nobody said it.
    public let lookups: CallLookups

    /// For tests.
    package var earlierCalls: [EarlierCall] { configuration.earlierCalls() }

    private let assistant: any Assistant
    private var configuration: Configuration
    /// Follows the language spoken, which can change during the call.
    public var language: NotesLanguage {
        get { configuration.language }
        set { configuration.language = newValue }
    }
    private var lines: [TranscriptLine] = []

    /// Says who said which lines, as Baruch works it out during the call.
    public func name(_ names: [UUID: String]) {
        for i in lines.indices {
            let name = names[lines[i].id]
            if lines[i].name != name { lines[i].name = name }
            if configuration.microphoneOnly { lines[i].speaker = name == nil ? .me : .them }
        }
    }
    private var linesInNotes: Set<UUID> = []
    private var slide: Slide?
    private var slideIsInNotes = true
    private var slideTexts: [String] = []
    private var timer: Task<Void, Never>?
    private var notesRun: Task<Void, Never>?
    private var answerRuns: [UUID: Task<Void, Never>] = [:]
    /// The last question the detector found, until the user speaks and its answer is out.
    private var latest: Detected?
    private var followed: Followed?
    /// Answers the user has started replying to, and when.
    private var beingAnswered: [Answer.ID: Date] = [:]
    private var followRun: Task<Void, Never>?
    private var isOver = false

    public init(assistant: any Assistant, configuration: Configuration) {
        self.assistant = assistant
        self.configuration = configuration
        interval = configuration.interval
        answersAutomatically = configuration.answersAutomatically
        lookups = CallLookups(assistant: assistant, allowed: configuration.lookups)
        lookups.files = CallFiles(files: configuration.files)
        lookups.earlierCalls = configuration.earlierCalls
        lookups.conversation = { [weak self] in
            guard let self else { return nil }
            var start = lines.endIndex, characters = 0
            while start > 0, characters < 4_000 {
                start -= 1
                characters += lines[start].text.count
            }
            return .init(language: self.configuration.language, background: self.configuration.background, userName: self.configuration.userName,
                         participants: self.configuration.participants, recent: Array(lines[start...]), microphoneOnly: self.configuration.microphoneOnly)
        }
        lookups.onUsage = { [weak self] in self?.usage += $0 }
    }

    /// Starts the notes timer.
    public func start() {
        guard !isOver else { return }
        startTimer()
        getReady()
    }

    private func getReady() {
        guard configuration.keepsClaudeReady, !isOver else { return }
        if answersAutomatically { assistant.prepare(.init(instructions: Prompts.answerInstructions(configuration.language, microphoneOnly: configuration.microphoneOnly), prompt: "")) }
        if followed != nil { assistant.prepare(.init(instructions: Prompts.hintsInstructions(configuration.language, microphoneOnly: configuration.microphoneOnly), prompt: "")) }
    }

    /// Adds a finished line. Lines may arrive slightly out of order. A line that may be the user's own gets no answer by
    /// itself, and doesn't count as a reply either.
    public func add(_ line: TranscriptLine, mayBeUser: Bool = false) {
        guard !isOver, !line.text.isEmpty else { return }
        let index = lines.lastIndex { $0.time <= line.time }.map { $0 + 1 } ?? 0
        lines.insert(line, at: index)

        if line.speaker == .me {
            // Someone else in the room isn't the user replying.
            if line.name == nil { heardMe(line) }
        } else if !mayBeUser {
            stepBack(after: line)
            if answersAutomatically { heardThem(line) }
        }
        if followed != nil {
            followed?.newWords += line.text.split(separator: " ").count
            followTalk()
        }
        lookups.heard(line, language: configuration.language, userName: configuration.userName, isLate: isLate(line))
    }

    /// The talk has moved on since.
    private func isLate(_ line: TranscriptLine) -> Bool {
        configuration.answersWithin.map { Date().timeIntervalSince(line.time) > $0 } ?? false
    }

    /// Files that answers and lookups may use, from now on. One that is taken away takes with it what was found in it.
    public var files: [CallFile] {
        get { lookups.files.files }
        set { if newValue != files { lookups.files = CallFiles(files: newValue) } }
    }

    /// Once the call is over: the text of the files goes, and what was found in them stays.
    public func letGoOfFiles() { lookups.letGoOfFiles() }

    /// What the files say about a question, found here so that the answer needn't wait. Little enough not to slow it down.
    private func fileText(for question: String?) -> [CallFiles.Excerpt] {
        guard !lookups.files.isEmpty else { return [] }
        let talk = question ?? lines.suffix(4).map(\.text).joined(separator: " ")
        return lookups.files.excerpts(for: talk, length: CallFiles.answerLength, fills: false)
    }

    /// What was found, for the answers.
    private var found: [Lookup.Fact] { Array(lookups.shown.flatMap(\.facts).suffix(12)) }

    /// Call when the shared screen changes, and with nil when sharing ends.
    public func show(_ slide: Slide?) {
        guard !isOver, slide != self.slide else { return }
        self.slide = slide
        slideIsInNotes = slide == nil
        if let text = slide?.text, !text.isEmpty, !slideTexts.contains(text) { slideTexts.append(text) }
    }

    /// Adds what was looked up before the call to the background, for the answers and notes from now on.
    public func addBriefing(_ briefing: String) {
        configuration.background = Briefing.merge(briefing, into: configuration.background)
    }

    /// Adds more background once the call goes on, for the answers and notes from now on.
    public func addBackground(_ text: String) {
        configuration.background = Self.join(configuration.background, text)
    }

    /// Two pieces of background as one, without gaps for an empty one.
    public static func join(_ background: String, _ more: String) -> String {
        [background, more].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// What Claude is told before the call: what the user wrote, and the briefing once it is added.
    public var background: String { configuration.background }

    /// Answers right away: the given question, or whatever is open in the conversation.
    public func answerNow(_ question: String? = nil) {
        guard !isOver else { return }
        // Otherwise the same question could get two answers.
        if question == nil, let latest, latest.isHidden { discard(latest.answer.id) }
        let entry = Answer(question: question)
        answers.append(entry)
        currentAnswerID = entry.id
        answer(entry, detected: false)
    }

    /// Updates the notes without waiting for the timer. Does nothing if nobody spoke or an update is running.
    public func updateNotes() async {
        guard !isOver, notesRun == nil else { return }
        let new = lines.filter { !linesInNotes.contains($0.id) }
        guard let first = new.first, let start = lines.firstIndex(of: first) else { return }
        // A few lines already covered, so "yes, let's do that" makes sense.
        let context = lines[..<start].suffix(4)
        let slide = slideIsInNotes ? nil : self.slide
        let request = AssistantRequest(
            instructions: Prompts.notesInstructions(configuration.language, microphoneOnly: configuration.microphoneOnly),
            prompt: Prompts.notesPrompt(background: configuration.background, userName: configuration.userName,
                                        participants: configuration.participants, previous: notes,
                                        context: Array(context), new: new, slide: slide),
            jpeg: slide?.jpeg, jsonSchema: Prompts.notesSchema)

        isUpdatingNotes = true
        let run = Task {
            do {
                var updated = try await decode(LiveNotes.self, from: request)
                guard !Task.isCancelled else { return }
                updated.decisions = updated.decisions.cleaned()
                updated.followUps = Array(updated.followUps.cleaned().prefix(3))
                notes = updated
                linesInNotes.formUnion(new.map(\.id))
                if slide == self.slide { slideIsInNotes = true }
                notesError = nil
            } catch {
                if !Task.isCancelled { notesError = ClaudeError(error) }
            }
        }
        notesRun = run
        await run.value
        notesRun = nil
        isUpdatingNotes = false
    }

    /// Ends live work and writes the final notes. If it throws, call it again to retry.
    public func finish() async throws -> CallSummary {
        cancel()
        guard !lines.isEmpty else { return CallSummary() }
        var summary = try await decode(CallSummary.self, from: AssistantRequest(
            instructions: Prompts.summaryInstructions(configuration.language, microphoneOnly: configuration.microphoneOnly),
            prompt: Prompts.summaryPrompt(background: configuration.background, userName: configuration.userName,
                                          participants: configuration.participants, transcript: lines, slides: slideTexts),
            jsonSchema: Prompts.summarySchema, effort: .high, timeout: .seconds(240)))
        summary.title = summary.title?.cleaned()
        summary.decisions = summary.decisions.cleaned()
        // Only what is really in the transcript, and never a whole sentence: this repairs words, it doesn't rewrite.
        summary.corrections = summary.corrections?.filter { fix in
            !fix.meant.isEmpty && fix.heard != fix.meant && fix.heard.split(separator: " ").count <= 4
                && lines.contains { Correction.range(of: fix.heard, in: $0.text) != nil }
        }
        summary.actionItems = summary.actionItems.compactMap { item in
            guard let task = item.task.cleaned() else { return nil }
            return ActionItem(task: task, owner: item.owner?.cleaned(), due: item.due?.cleaned())
        }
        return summary
    }

    /// Stops all live work without writing final notes.
    public func cancel() {
        isOver = true
        timer?.cancel()
        timer = nil
        notesRun?.cancel()
        for id in answerRuns.keys { discard(id) }
        stopFollowing()
        lookups.stop()
        assistant.stopWaiting()
    }

    // MARK: Private

    private func startTimer() {
        timer?.cancel()
        let interval = interval
        timer = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self else { return }
                // In its own task, so restarting the timer doesn't cancel an update.
                await Task { await self.updateNotes() }.value
            }
        }
    }

    /// A question found by the detector. Its answer stays out of `answers` until Claude agrees that it needs one,
    /// so false alarms never show.
    private struct Detected {
        var answer: Answer
        /// All its lines, including words around the question.
        var heard: String
        var lastLine: TranscriptLine
        let began = ContinuousClock.now
        /// Claude is working on it and nothing is on screen yet.
        var isHidden = true
        var wasSkipped = false
        var meSpoke = false

        /// Whether the line starts so soon that it belongs to the same stretch of talk. Lines only carry their start
        /// time, so this allows for saying the previous one at a slow two words a second.
        func runsInto(_ line: TranscriptLine) -> Bool {
            let length = Double(lastLine.text.split(separator: " ").count) / 2
            return line.time.timeIntervalSince(lastLine.time) < length + 2
        }

        var isMidSentence: Bool { !".?!".contains(heard.last ?? ".") }
    }

    private func heardThem(_ line: TranscriptLine) {
        if isLate(line) { return }
        let question = QuestionDetector.question(in: line.text, language: configuration.language, userName: configuration.userName)
        if var latest, !latest.meSpoke, latest.runsInto(line), ContinuousClock.now - latest.began < .seconds(15),
           latest.wasSkipped ? question == nil && latest.isMidSentence : question != nil || latest.isMidSentence {
            // The question goes on, so answer all of it. An answer already on screen stays until the new one is whole.
            latest.heard += " " + line.text
            latest.lastLine = line
            latest.answer.question = QuestionDetector.question(in: latest.heard, language: configuration.language,
                                                               userName: configuration.userName) ?? latest.heard
            latest.answer.askedAt = Date()
            run(latest)
        } else if let question {
            // An earlier question that is still hidden keeps running: it may be for the user, and this one for someone else.
            run(Detected(answer: Answer(question: question), heard: line.text, lastLine: line))
        } else if let latest, latest.isHidden, ContinuousClock.now - latest.began < .seconds(3) {
            // Someone else on the call may have just answered it. The limit keeps steady talk from delaying it forever.
            run(latest)
        }
    }

    private func heardMe(_ line: TranscriptLine) {
        // Shorter lines are mostly "hmm" and "good question".
        if line.text.split(separator: " ").count > 3 {
            for answer in answers where answer.repliedAt == nil && beingAnswered[answer.id] == nil {
                beingAnswered[answer.id] = Date()
            }
        }
        guard var latest else { return }
        latest.meSpoke = true
        self.latest = latest
        // The user may have answered already, so let Claude look again.
        if latest.isHidden { run(latest) }
    }

    /// Once the user has replied and the other side talks again, the answer has served its purpose. While the user is
    /// still replying they are reading it, so it must not fold then. Hints still being followed stay too.
    private func stepBack(after line: TranscriptLine) {
        guard line.text.split(separator: " ").count > 3, !beingAnswered.isEmpty else { return }
        for index in answers.indices where answers[index].repliedAt == nil && beingAnswered[answers[index].id] != nil
            && answers[index].id != followed?.id {
            answers[index].repliedAt = Date()
        }
    }

    /// Asks Claude about a detected question, replacing any earlier try.
    private func run(_ detected: Detected) {
        var detected = detected
        detected.isHidden = true
        detected.wasSkipped = false
        latest = detected
        answerRuns.removeValue(forKey: detected.answer.id)?.cancel()
        if followed?.id == detected.answer.id { stopFollowing() }
        answer(detected.answer, detected: true)
    }

    private func answer(_ start: Answer, detected: Bool) {
        var entry = start
        let id = entry.id
        let request = AssistantRequest(
            instructions: Prompts.answerInstructions(configuration.language, microphoneOnly: configuration.microphoneOnly),
            prompt: Prompts.answerPrompt(background: configuration.background, notes: notes, recent: recentLines(),
                                         slide: slide, question: entry.question, userName: configuration.userName,
                                         participants: configuration.participants,
                                         detected: detected, found: found, files: fileText(for: entry.question)),
            jpeg: slide?.jpeg, timeout: .seconds(40))
        trace?(.asked(id, question: entry.question, detected: detected))
        // Words the user may be reading aloud must not vanish and grow back.
        let replaces = detected && answers.contains { $0.id == id }
        answerRuns[id] = Task {
            func sinceAsked() -> Double { Date().timeIntervalSince(entry.askedAt) }
            @MainActor func show() {
                if let index = answers.firstIndex(where: { $0.id == id }) {
                    entry.repliedAt = answers[index].repliedAt
                    answers[index] = entry
                } else {
                    answers.append(entry)
                    currentAnswerID = id
                }
                if latest?.answer.id == id { latest?.isHidden = false }
            }
            do {
                var reply: AssistantReply?
                for try await part in assistant.stream(request) {
                    // A newer try has the same id, so a cancelled one must not touch anything.
                    try Task.checkCancellation()
                    getReady()
                    switch part {
                    case .text(let text):
                        entry.text += text
                        if detected && (Prompts.skip.hasPrefix(entry.text) || entry.text.contains(Prompts.skip)) { continue }
                        // A lone first letter or bullet would sit there if a longer question restarts the answer.
                        if detected && entry.text.split(whereSeparator: \.isWhitespace)
                            .filter({ $0.contains { $0.isLetter || $0.isNumber } }).count < 2 { continue }
                        if entry.firstWordAfter == nil { entry.firstWordAfter = sinceAsked() }
                        if !replaces { show() }
                    case .reply(let whole): reply = whole
                    }
                }
                try Task.checkCancellation()
                if let reply { usage += reply.usage }
                let text = (reply?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // Claude sometimes explains itself before the skip.
                if text.isEmpty || detected && text.contains(Prompts.skip) {
                    // A finished answer to the first part of the question is still worth keeping.
                    remove { $0.id == id && $0.state != .done }
                    trace?(.skipped(id, question: entry.question))
                    if latest?.answer.id == id { latest?.wasSkipped = true }
                } else {
                    entry.text = text
                    entry.state = .done
                    entry.finishedAfter = sinceAsked()
                    show()
                    if !entry.hints.isEmpty { follow(id) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if !answers.contains(where: { $0.id == id && $0.state == .done }) {
                    entry.state = .failed(ClaudeError(error))
                    show()
                }
            }
            answerRuns[id] = nil
            if latest?.answer.id == id { latest?.isHidden = false }
        }
    }

    /// Stops an unfinished answer and removes it.
    private func discard(_ id: UUID) {
        answerRuns.removeValue(forKey: id)?.cancel()
        remove { $0.id == id && $0.state == .writing }
        if latest?.answer.id == id { latest = nil }
    }

    private func remove(where matches: (Answer) -> Bool) {
        answers.removeAll(where: matches)
        if !answers.contains(where: { $0.id == currentAnswerID }) { currentAnswerID = followed?.id ?? answers.last?.id }
    }

    // MARK: Hints that follow the talk

    /// The hints on screen for a big question, kept up to date while people talk about it.
    private struct Followed {
        let id: Answer.ID
        /// Said since the hints were last written.
        var newWords = 0
        var updated = ContinuousClock.now
        var failures = 0
    }

    private func follow(_ id: Answer.ID) {
        stopFollowing()
        guard !isOver else { return }
        followed = Followed(id: id)
        getReady()
    }

    private func stopFollowing() {
        followed = nil
        followRun?.cancel()
        followRun = nil
    }

    /// Updates the hints once enough was said, one update at a time.
    private func followTalk() {
        guard let followed, followed.newWords >= 6, followRun == nil else { return }
        followRun = Task {
            do {
                try await Task.sleep(until: followed.updated + configuration.hintInterval, clock: .continuous)
                try await updateHints(followed.id)
            } catch {
                guard !Task.isCancelled else { return }
                // The hints on screen still help, so this fails quietly, and gives up if it keeps failing.
                self.followed?.failures += 1
                self.followed?.updated = .now
                if let failures = self.followed?.failures, failures >= 3 { self.followed = nil }
            }
            guard !Task.isCancelled else { return }
            followRun = nil
            followTalk()
        }
    }

    private func updateHints(_ id: Answer.ID) async throws {
        guard let answer = answers.first(where: { $0.id == id }) else { return stopFollowing() }
        followed?.newWords = 0
        let asked = Date()
        let reply = try await assistant.run(AssistantRequest(
            instructions: Prompts.hintsInstructions(configuration.language, microphoneOnly: configuration.microphoneOnly),
            prompt: Prompts.hintsPrompt(background: configuration.background, notes: notes, recent: recentLines(), slide: slide,
                                        question: answer.question, userName: configuration.userName,
                                        participants: configuration.participants, hints: answer.text, found: found, files: fileText(for: answer.question)),
            jpeg: slide?.jpeg, timeout: .seconds(40)))
        try Task.checkCancellation()
        usage += reply.usage
        getReady()
        followed?.updated = .now
        followed?.failures = 0
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(Prompts.done) { return followed = nil }
        guard !Hint.parse(text).isEmpty, let index = answers.firstIndex(where: { $0.id == id }) else { return }
        answers[index].text = text
        // Back from a side question, once the user had replied to it and gone on talking.
        if let current = answers.first(where: { $0.id == currentAnswerID }), let replied = current.repliedAt ?? beingAnswered[current.id], replied < asked {
            currentAnswerID = id
        }
    }

    /// Everything the notes don't cover yet, and at least the last 12,000 characters, around 12 minutes of talk.
    private func recentLines() -> [TranscriptLine] {
        var characters = 0
        var start = lines.endIndex
        while start > 0, characters < 12_000 || !linesInNotes.contains(lines[start - 1].id) {
            start -= 1
            characters += lines[start].text.count
        }
        return Array(lines[start...])
    }

    private func decode<T: Decodable>(_ type: T.Type, from request: AssistantRequest) async throws -> T {
        let reply = try await assistant.run(request)
        usage += reply.usage
        guard let json = reply.json, let value = try? JSONDecoder().decode(type, from: json) else {
            throw ClaudeError.wrongFormat
        }
        return value
    }
}

private extension ClaudeError {
    init(_ error: any Error) { self = error as? ClaudeError ?? .failed(error.localizedDescription) }
}

private extension String {
    /// One line without stray spaces, or nil if nothing is left.
    func cleaned() -> String? {
        let text = split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}

private extension [String] {
    func cleaned() -> [String] { compactMap { $0.cleaned() } }
}
