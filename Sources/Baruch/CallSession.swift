import AVFoundation
import ScreenCaptureKit
import BaruchCore
import BaruchNotes
import AppKit
import Observation

struct Line: Identifiable {
    let id = UUID()
    let speaker: Speaker
    let time: Date
    var text: String
    var isFinal: Bool

    var forNotes: TranscriptLine { TranscriptLine(id: id, speaker: speaker == .me ? .me : .them, time: time, text: text) }
}

@MainActor @Observable
final class CallSession {
    enum State: Equatable { case idle, preparing, listening, stopping }

    private(set) var state = State.idle
    private(set) var apps: [SCRunningApplication] = []
    private(set) var lines: [Line] = []
    private(set) var level: [Speaker: Float] = [:]
    var error: String?
    /// Why the list of apps couldn't be read.
    private(set) var appListError: String?
    /// Set while the meeting app has been silent since the call began, which usually means it's muted there.
    private(set) var silenceWarning: String?
    private var heardThem = false
    private var lastSound: Date?
    private var callEnd = CallEnd()
    /// When listening will stop, because the call seems to be over.
    var endsAt: Date? { callEnd.endsAt }
    func keepListening() { callEnd.keepListening() }
    /// What the user picked.
    var languageChoice = LanguageChoice.automatic
    /// What is spoken. Set by `start()` and, in an automatic call, whenever the language changes.
    var language = CallLanguage.english { didSet { notes?.language = language == .hebrew ? .hebrew : .english } }
    var appID: String?

    /// Told to Claude along with the call. Set before `start()`.
    var userName = ""
    var participants: [String] = []
    var background = ""

    private let library: CallLibrary
    /// The current or last call. Nil before the first one and after a start that failed.
    private(set) var callID: SavedCall.ID?
    private(set) var began: Date?
    private(set) var appName = ""
    /// Called when listening ends, whether the user stopped it or it ended by itself.
    @ObservationIgnored var onEnd: () -> Void = {}
    private var saving: Task<Void, Never>?

    /// Live notes from Claude. Nil until Claude is ready.
    private(set) var notes: CallNotes?
    /// Written from the whole transcript once the call is over.
    private(set) var finalNotes: CallSummary?
    var isWritingFinalNotes: Bool { callID.map(library.writing.contains) ?? false }
    private(set) var notesUpdatedAt: Date?
    /// Claude couldn't be started for this call.
    private(set) var setupError: ClaudeError?
    /// Why there are no notes. The transcript carries on without them.
    var notesError: ClaudeError? { callID.flatMap { library.failures[$0] } ?? setupError ?? notes?.notesError }
    var notesProblem: String? { notesError?.localizedDescription }
    /// Off in most tests, because every summary uses the Claude plan.
    var takesNotes = true
    /// Whether questions from the other side get a suggested answer. Can be changed during the call.
    var answersAutomatically = true { didSet { notes?.answersAutomatically = answersAutomatically } }
    private var notesSetup: Task<Void, Never>?
    /// Whether Claude looks up a briefing in the user's calendar, email and files when the call starts, read-only.
    /// On unless the user turned it off.
    var writesBriefing = UserDefaults.standard.object(forKey: CallSession.briefingKey) as? Bool ?? true
    static let briefingKey = "briefsBeforeCall"
    /// What was looked up for this call. It is added to what Claude knows once it is ready; answers don't wait for it.
    private(set) var briefing: String?
    private var briefingRun: Task<Void, Never>?
    /// The user's lines that wait to be checked for echoes.
    private var heldBack: Set<Line.ID> = []

    /// Off in tests, which play a file as "me" instead.
    var usesMicrophone = true
    private var microphonePlayback: Task<Void, any Error>?

    private var quitWatch: Task<Void, Never>?
    private var capture: CallCapture?
    private var transcribers: [Speaker: any Transcriber] = [:]
    private var engine: TranscriptionEngine?
    /// Speech that isn't text yet. It exists only in memory, so quitting now would lose it.
    private(set) var backlog = Backlog()

    init(library: CallLibrary) { self.library = library }

    private static let needsRecordingPermission = "Baruch needs Screen & System Audio Recording permission. Turn it on in System Settings > Privacy & Security, then reopen the app."

    func refreshApps() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            let windowed = Set(content.windows.compactMap { $0.owningApplication?.bundleIdentifier })
            let regular = Set(NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier))
            let mine = Bundle.main.bundleIdentifier
            var seen = Set<String>()  // An app can be running twice; both copies are recorded.
            apps = content.applications
                .filter { windowed.contains($0.bundleIdentifier) && regular.contains($0.bundleIdentifier) && $0.bundleIdentifier != mine }
                .filter { seen.insert($0.bundleIdentifier).inserted }
                .sorted { $0.applicationName.localizedCompare($1.applicationName) == .orderedAscending }
            appListError = nil
        } catch {
            appListError = "\(Self.needsRecordingPermission) (\(error.localizedDescription))"
        }
    }

    func start() async {
        guard state == .idle, let appID else { return }
        state = .preparing
        error = nil
        lines = []
        heldBack = []
        notes = nil
        briefing = nil
        finalNotes = nil
        setupError = nil
        notesUpdatedAt = nil
        callID = nil
        began = nil
        heardThem = false
        lastSound = nil
        callEnd = CallEnd()
        appName = NSRunningApplication.runningApplications(withBundleIdentifier: appID).first?.localizedName ?? "Meeting"
        do {
            guard CGPreflightScreenCaptureAccess() else { throw SessionError(Self.needsRecordingPermission) }
            let hasMicrophone = usesMicrophone ? await AVCaptureDevice.requestAccess(for: .audio) : true
            guard hasMicrophone else {
                throw SessionError("Baruch needs Microphone permission. Turn it on in System Settings > Privacy & Security.")
            }
            language = languageChoice.fixed ?? .english
            let engine = try await TranscriptionEngine(choice: languageChoice) { [weak self] spoken in
                Task { @MainActor in self?.language = spoken }
            }
            self.engine = engine
            for speaker in [Speaker.me, .them] {
                transcribers[speaker] = try await engine.makeTranscriber { [weak self] update in
                    Task { @MainActor in self?.apply(update, from: speaker) }
                }
            }
            let sinks = transcribers
            let capture = CallCapture(
                onAudio: { [weak self] speaker, buffer in
                    let level = Self.rms(buffer)
                    do { try sinks[speaker]?.feed(buffer) } catch {
                        let message = error.localizedDescription
                        Task { @MainActor in self?.error = "Transcription problem: \(message)" }
                    }
                    Task { @MainActor in
                        self?.level[speaker] = level
                        if speaker == .them, level > 0.0005 {
                            self?.lastSound = Date()
                            self?.heardSound()
                        }
                    }
                },
                onStop: { [weak self] error in
                    let message = error.localizedDescription
                    Task { @MainActor in
                        self?.error = "Recording stopped: \(message)"
                        await self?.stop()
                    }
                })
            self.capture = capture
            let recorded = try await capture.start(appID: appID, useMicrophone: usesMicrophone)
            if !recorded.appName.isEmpty { appName = recorded.appName }
            beginCall()
            watchForEnd(of: recorded.processes)
        } catch {
            await tearDown()
            self.error = error.localizedDescription
            state = .idle
        }
    }

    /// Everything that follows once sound is coming in. Tests call it directly, to run a call without recording.
    func beginCall() {
        callID = UUID()
        began = Date()
        state = .listening
        keepSaving()
        if takesNotes { startNotes() }
    }

    func stop() async {
        guard state == .listening else { return }
        state = .stopping
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Writing down the rest of a call")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        await tearDown()
        // The last words reach `lines` just after the engines finish.
        try? await Task.sleep(for: .milliseconds(300))
        notesSetup?.cancel()
        notesSetup = nil
        briefingRun?.cancel()
        briefingRun = nil
        heldBack.forEach(release)  // The final notes need the last words.
        saving?.cancel()
        saving = nil
        save()
        state = .idle
        onEnd()
        await writeFinalNotes()
    }

    /// Can be called again after a failure. The result is saved with the call even if another one starts meanwhile.
    func writeFinalNotes() async {
        guard takesNotes, finalNotes == nil, let id = callID else { return }
        let summary = await library.writeNotes(for: id, using: notes)
        if callID == id, let summary { finalNotes = summary }
    }

    /// For when Claude wasn't installed or logged in at the start of the call and now is.
    func retryNotes() {
        guard state == .listening, notes == nil, setupError != nil else { return }
        setupError = nil
        startNotes()
    }

    // MARK: Saving

    /// Every two seconds, so a crash loses almost nothing.
    private func keepSaving() {
        saving = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.save()
                self?.checkBacklog()
            }
        }
    }

    private func checkBacklog() {
        let sides = transcribers.values.map(\.backlog)
        // Both sides take turns, and each one's clip times include waiting for the other.
        let new = Backlog(sound: sides.map(\.sound).max() ?? 0, timeLeft: sides.map(\.timeLeft).max() ?? 0)
        if new != backlog { backlog = new }
    }

    /// Writes the call to disk if there is anything new. Nothing is kept of a call in which nobody spoke.
    func save() {
        guard state != .idle, let callID, let began, !lines.isEmpty else { return }
        let old = library.call(callID)
        var call = old ?? SavedCall(
            id: callID, title: SavedCall.title(app: appName, participants: participants), appName: appName, began: began,
            duration: 0, isHebrew: language == .hebrew, userName: userName, participants: participants, background: background)
        call.isHebrew = language == .hebrew
        call.transcript = lines.map { .init(id: $0.id, isMe: $0.speaker == .me, time: $0.time, text: $0.text) }
        if let notes { call.notes = .init(notes.notes) }
        guard call != old || state == .stopping else { return }
        call.duration = Date().timeIntervalSince(began)
        library.save(call)
    }

    /// Finds Claude in the background, so a slow or missing Claude never delays the transcript.
    private func startNotes() {
        let language: NotesLanguage = language == .hebrew ? .hebrew : .english
        notesSetup = Task { [weak self] in
            do {
                guard let cli = try await self?.library.findClaude() else { return }
                guard try await cli.account().isLoggedIn else { throw ClaudeError.notLoggedIn }
                guard let self, !Task.isCancelled else { return }
                let call = CallNotes(cli: cli, configuration: .init(
                    language: language, background: background, userName: userName, participants: participants,
                    interval: .seconds(60), answersAutomatically: answersAutomatically, keepsClaudeReady: true,
                    answersWithin: 60))
                watchNotes(of: call)
                for line in lines where line.isFinal { call.add(line.forNotes) }
                notes = call
                call.start()
                if writesBriefing, cli.provider == .claude { startBriefing(using: cli, for: call, language: language) }
                // The first summary shouldn't take the whole interval.
                try await Task.sleep(for: .seconds(45))
                await call.updateNotes()
            } catch {
                if !Task.isCancelled { self?.setupError = error as? ClaudeError ?? .failed(error.localizedDescription) }
            }
        }
    }

    /// Runs beside the notes and answers, which work without it.
    private func startBriefing(using cli: ClaudeCLI, for call: CallNotes, language: NotesLanguage) {
        let briefing = Briefing(language: language, background: background, userName: userName, participants: participants,
                                meetingApp: appName)
        briefingRun?.cancel()
        briefingRun = Task { [weak self] in
            // A briefing that fails or finds nothing just isn't there.
            guard let text = try? await briefing.write(using: cli).text, !Task.isCancelled,
                  let self, self.notes === call else { return }
            self.briefing = text
            call.addBriefing(text)
        }
    }

    /// Notes when the summary last changed.
    private func watchNotes(of call: CallNotes) {
        withObservationTracking { _ = call.notes } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.notes === call else { return }
                self.notesUpdatedAt = Date()
                self.watchNotes(of: call)
            }
        }
    }

    var plainText: String {
        lines.map { "[\($0.time.formatted(date: .omitted, time: .standard))] \($0.speaker.rawValue): \($0.text)" }
            .joined(separator: "\n")
    }

    /// ScreenCaptureKit keeps sending silence after the app quits, so end the call here.
    /// Asks about the processes themselves: just after launch, `NSRunningApplication` can leave out apps that are running.
    private func watchForEnd(of processes: [pid_t]) {
        let began = ContinuousClock.now
        var seconds = 0
        quitWatch = Task { [weak self] in
            while processes.contains(where: { kill($0, 0) == 0 || errno == EPERM }) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if ContinuousClock.now - began > .seconds(8) { self?.warnIfSilent() }
                // Every other second is enough, and looking takes some 30 ms in the background.
                seconds += 1
                if let self, seconds.isMultiple(of: 2), await self.isOver() { return await self.endCall() }
            }
            guard let self, state == .listening else { return }
            quitWatch = nil
            error = "The meeting app quit, so Baruch stopped listening."
            await stop()
        }
    }

    /// Whether the user left the call and had time to say that it goes on.
    private func isOver() async -> Bool {
        guard let appID else { return false }
        let use = await MeetingAppFinder.current()[appID]
        callEnd.update(usesMicrophone: use?.microphone == true, lastSound: lastSound)
        return callEnd.endsAt.map { Date() >= $0 } ?? false
    }

    private func endCall() async {
        quitWatch = nil  // This runs inside it, and stopping would cancel it.
        await stop()
    }

    private func heardSound() {
        guard !heardThem else { return }  // This runs for every bit of sound.
        heardThem = true
        silenceWarning = nil
    }

    private func warnIfSilent() {
        guard !heardThem, silenceWarning == nil, state == .listening else { return }
        silenceWarning = "No sound from \(appName) yet. If someone is talking, check that the call or its browser tab isn't muted."
    }

    private func tearDown() async {
        silenceWarning = nil
        quitWatch?.cancel()
        quitWatch = nil
        microphonePlayback?.cancel()
        microphonePlayback = nil
        await capture?.stop()
        capture = nil
        for transcriber in transcribers.values {
            // Apple's engine never finishes if it got no audio at all, for example when the recording failed to start.
            if let silence = Self.silence { try? transcriber.feed(silence) }
            do { try await transcriber.finish() } catch { self.error = error.localizedDescription }
        }
        transcribers = [:]
        backlog = Backlog()
        engine?.stop()
        engine = nil
        level = [:]
    }

    func apply(_ update: TranscriptUpdate, from speaker: Speaker) {
        var text = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Silence can come back as a lone "." from Apple's engine.
        if !text.contains(where: { $0.isLetter || $0.isNumber }) { text = "" }
        if let i = lines.lastIndex(where: { $0.speaker == speaker && !$0.isFinal }) {
            if text.isEmpty { lines.remove(at: i) } else {
                lines[i].text = text
                lines[i].isFinal = update.isFinal
                if update.isFinal { share(lines[i]) }
            }
        } else if !text.isEmpty {
            let line = Line(speaker: speaker, time: update.began ?? Date(), text: text, isFinal: update.isFinal)
            let index = lines.lastIndex { $0.time <= line.time }.map { $0 + 1 } ?? 0
            lines.insert(line, at: index)
            if line.isFinal { share(line) }
        }
        if update.isFinal, speaker == .them { dropEchoes(of: text) }
    }

    /// Gives a finished line to Claude. The microphone can hear the other side from the speakers, a moment before or after
    /// their own recording does, so the user's lines wait a little: an echo must not look like the user answering.
    private func share(_ line: Line) {
        guard line.speaker == .me else { return notes?.add(line.forNotes) ?? () }
        guard !isEcho(line) else { return lines.removeAll { $0.id == line.id } }
        heldBack.insert(line.id)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.release(line.id)
        }
    }

    private func release(_ id: Line.ID) {
        guard heldBack.remove(id) != nil, let line = lines.first(where: { $0.id == id }) else { return }
        if isEcho(line) { lines.removeAll { $0.id == id } } else { notes?.add(line.forNotes) }
    }

    private func isEcho(_ line: Line) -> Bool {
        lines.contains { $0.speaker == .them && abs($0.time.timeIntervalSince(line.time)) < 15 && Self.repeats(line.text, $0.text) }
    }

    /// Removes the user's lines that turned out to be the other side heard from the speakers.
    private func dropEchoes(of text: String) {
        let now = Date()
        lines.removeAll { $0.speaker == .me && now.timeIntervalSince($0.time) < 30 && Self.repeats($0.text, text) }
    }

    /// Whether most of a line's words are in the other. Short lines such as "yes" are never treated as echoes.
    nonisolated static func repeats(_ line: String, _ other: String) -> Bool {
        func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let mine = words(line), theirs = Set(words(other))
        guard mine.count >= 4 else { return false }
        return Double(mine.filter(theirs.contains).count) / Double(mine.count) >= 0.8
    }

    /// Test mode: feeds a file in real time.
    func play(_ url: URL, as speaker: Speaker, at begin: Date) {
        guard let transcriber = transcribers[speaker] else { return }
        microphonePlayback = Task.detached {
            let file = try AVAudioFile(forReading: url)
            let rate = file.processingFormat.sampleRate
            while file.framePosition < file.length {
                let due = begin.addingTimeInterval(Double(file.framePosition) / rate).timeIntervalSinceNow
                if due > 0 { try await Task.sleep(for: .seconds(due)) }
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate / 10)) else { return }
                try file.read(into: buffer)
                try transcriber.feed(buffer)
            }
        }
    }

    nonisolated private static var silence: AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800) else { return nil }
        buffer.frameLength = 4_800  // New buffers are zeroed.
        return buffer
    }

    nonisolated private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        let samples = buffer.firstChannel
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }
}

extension AVAudioPCMBuffer {
    /// The first channel as numbers from -1 to 1. Microphones often deliver whole numbers instead.
    var firstChannel: [Float] {
        let count = Int(frameLength)
        if let data = floatChannelData?[0] { return (0..<count).map { data[$0 * stride] } }
        if let data = int16ChannelData?[0] { return (0..<count).map { Float(data[$0 * stride]) / 32768 } }
        if let data = int32ChannelData?[0] { return (0..<count).map { Float(data[$0 * stride]) / 2_147_483_648 } }
        return []
    }
}

struct SessionError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
