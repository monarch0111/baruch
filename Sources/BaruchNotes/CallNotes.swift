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
        public var answersAutomatically: Bool

        public init(language: NotesLanguage, background: String = "", userName: String = "",
                    participants: [String] = [], interval: Duration = .seconds(120), answersAutomatically: Bool = true) {
            self.language = language
            self.background = background
            self.userName = userName
            self.participants = participants
            self.interval = interval
            self.answersAutomatically = answersAutomatically
        }
    }

    public private(set) var notes = LiveNotes()
    public private(set) var isUpdatingNotes = false
    /// Why the last notes update failed. Cleared by the next one that works, which also covers the missed text.
    public private(set) var notesError: ClaudeError?
    /// Newest last.
    public private(set) var answers: [Answer] = []
    public private(set) var usage = ClaudeUsage()
    /// Time between notes updates. Can be changed during the call.
    public var interval: Duration { didSet { if timer != nil { startTimer() } } }
    public var answersAutomatically: Bool

    private let cli: ClaudeCLI
    private let configuration: Configuration
    private var lines: [TranscriptLine] = []
    private var linesInNotes: Set<UUID> = []
    private var slide: Slide?
    private var slideIsInNotes = true
    private var slideTexts: [String] = []
    private var timer: Task<Void, Never>?
    private var notesRun: Task<Void, Never>?
    private var answerRuns: [UUID: Task<Void, Never>] = [:]
    /// The detected question being worked on that has no visible text yet, so it can still be restarted.
    private var restartable: Answer?
    private var isOver = false

    public init(cli: ClaudeCLI, configuration: Configuration) {
        self.cli = cli
        self.configuration = configuration
        interval = configuration.interval
        answersAutomatically = configuration.answersAutomatically
    }

    /// Starts the notes timer.
    public func start() {
        guard !isOver else { return }
        startTimer()
    }

    /// Adds a finished line. Lines may arrive slightly out of order.
    public func add(_ line: TranscriptLine) {
        guard !isOver, !line.text.isEmpty else { return }
        let index = lines.lastIndex { $0.time <= line.time }.map { $0 + 1 } ?? 0
        lines.insert(line, at: index)

        guard line.speaker == .them, answersAutomatically else { return }
        if let earlier = restartable, let question = earlier.question {
            // They're still talking and nothing is on screen yet, so start again with the whole question.
            discard(earlier.id)
            answer("\(question) \(line.text)", detected: true)
        } else if QuestionDetector.mightBeQuestion(line.text, language: configuration.language) {
            answer(line.text, detected: true)
        }
    }

    /// Call when the shared screen changes, and with nil when sharing ends.
    public func show(_ slide: Slide?) {
        guard !isOver, slide != self.slide else { return }
        self.slide = slide
        slideIsInNotes = slide == nil
        if let text = slide?.text, !text.isEmpty, !slideTexts.contains(text) { slideTexts.append(text) }
    }

    /// Answers right away: the given question, or whatever is open in the conversation.
    public func answerNow(_ question: String? = nil) {
        guard !isOver else { return }
        answer(question, detected: false)
    }

    /// Updates the notes without waiting for the timer. Does nothing if nobody spoke or an update is running.
    public func updateNotes() async {
        guard !isOver, notesRun == nil else { return }
        let new = lines.filter { !linesInNotes.contains($0.id) }
        guard let first = new.first, let start = lines.firstIndex(of: first) else { return }
        // A few lines already covered, so "yes, let's do that" makes sense.
        let context = lines[..<start].suffix(4)
        let slide = slideIsInNotes ? nil : self.slide
        let request = ClaudeCLI.Request(
            instructions: Prompts.notesInstructions(configuration.language),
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
        var summary = try await decode(CallSummary.self, from: ClaudeCLI.Request(
            instructions: Prompts.summaryInstructions(configuration.language),
            prompt: Prompts.summaryPrompt(background: configuration.background, userName: configuration.userName,
                                          participants: configuration.participants, transcript: lines, slides: slideTexts),
            jsonSchema: Prompts.summarySchema, effort: .high, timeout: .seconds(240)))
        summary.decisions = summary.decisions.cleaned()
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

    private func answer(_ question: String?, detected: Bool) {
        var entry = Answer(question: question)
        let id = entry.id
        if detected {
            // Stays out of `answers` until Claude agrees that it's a question, so false alarms never show.
            restartable = entry
        } else {
            answers.append(entry)
        }
        let request = ClaudeCLI.Request(
            instructions: Prompts.answerInstructions(configuration.language),
            prompt: Prompts.answerPrompt(background: configuration.background, notes: notes, recent: recentLines(),
                                         slide: slide, question: question, userName: configuration.userName,
                                         participants: configuration.participants,
                                         detected: detected),
            jpeg: slide?.jpeg, timeout: .seconds(40))
        answerRuns[id] = Task {
            let started = ContinuousClock.now
            @MainActor func show() {
                if let index = answers.firstIndex(where: { $0.id == id }) { answers[index] = entry } else { answers.append(entry) }
                if restartable?.id == id { restartable = nil }
            }
            do {
                var reply: ClaudeCLI.Reply?
                for try await part in cli.stream(request) {
                    switch part {
                    case .text(let text):
                        entry.text += text
                        if detected && (Prompts.skip.hasPrefix(entry.text) || entry.text.hasPrefix(Prompts.skip)) { continue }
                        if entry.firstWordAfter == nil { entry.firstWordAfter = (ContinuousClock.now - started).seconds }
                        show()
                    case .reply(let whole): reply = whole
                    }
                }
                try Task.checkCancellation()
                if let reply { usage += reply.usage }
                let text = (reply?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty || detected && text.hasPrefix(Prompts.skip) {
                    answers.removeAll { $0.id == id }
                } else {
                    entry.text = text
                    entry.state = .done
                    entry.finishedAfter = (ContinuousClock.now - started).seconds
                    show()
                }
            } catch {
                if !Task.isCancelled {
                    entry.state = .failed(ClaudeError(error))
                    show()
                }
            }
            answerRuns[id] = nil
            if restartable?.id == id { restartable = nil }
        }
    }

    /// Stops an unfinished answer and removes it.
    private func discard(_ id: UUID) {
        answerRuns.removeValue(forKey: id)?.cancel()
        answers.removeAll { $0.id == id }
        if restartable?.id == id { restartable = nil }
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

    private func decode<T: Decodable>(_ type: T.Type, from request: ClaudeCLI.Request) async throws -> T {
        let reply = try await cli.run(request)
        usage += reply.usage
        guard let json = reply.json, let value = try? JSONDecoder().decode(type, from: json) else {
            throw ClaudeError.failed("its answer had the wrong format.")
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
