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
    var language = CallLanguage.english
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

    /// Off in tests, which play a file as "me" instead.
    var usesMicrophone = true
    private var microphonePlayback: Task<Void, any Error>?

    private var quitWatch: Task<Void, Never>?
    private var capture: CallCapture?
    private var transcribers: [Speaker: any Transcriber] = [:]
    private var engine: TranscriptionEngine?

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
        notes = nil
        finalNotes = nil
        setupError = nil
        notesUpdatedAt = nil
        callID = nil
        began = nil
        heardThem = false
        appName = NSRunningApplication.runningApplications(withBundleIdentifier: appID).first?.localizedName ?? "Meeting"
        do {
            guard CGPreflightScreenCaptureAccess() else { throw SessionError(Self.needsRecordingPermission) }
            let hasMicrophone = usesMicrophone ? await AVCaptureDevice.requestAccess(for: .audio) : true
            guard hasMicrophone else {
                throw SessionError("Baruch needs Microphone permission. Turn it on in System Settings > Privacy & Security.")
            }
            let engine = try await TranscriptionEngine(language: language)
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
                        if speaker == .them, level > 0.0005 { self?.heardSound() }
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
            watchForQuit(of: recorded.processes)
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
        await tearDown()
        // The last words reach `lines` just after the engines finish.
        try? await Task.sleep(for: .milliseconds(300))
        notesSetup?.cancel()
        notesSetup = nil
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
            }
        }
    }

    /// Writes the call to disk if there is anything new. Nothing is kept of a call in which nobody spoke.
    func save() {
        guard state != .idle, let callID, let began, !lines.isEmpty else { return }
        let old = library.call(callID)
        var call = old ?? SavedCall(
            id: callID, title: participants.isEmpty ? "\(appName) call" : "Call with \(participants.formatted())", appName: appName, began: began,
            duration: 0, isHebrew: language == .hebrew, userName: userName, participants: participants, background: background)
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
                    answersAutomatically: answersAutomatically))
                watchNotes(of: call)
                for line in lines where line.isFinal { call.add(line.forNotes) }
                notes = call
                call.start()
                // The first summary shouldn't take the whole interval.
                try await Task.sleep(for: .seconds(45))
                await call.updateNotes()
            } catch {
                if !Task.isCancelled { self?.setupError = error as? ClaudeError ?? .failed(error.localizedDescription) }
            }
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
    private func watchForQuit(of processes: [pid_t]) {
        let began = ContinuousClock.now
        quitWatch = Task { [weak self] in
            while processes.contains(where: { kill($0, 0) == 0 || errno == EPERM }) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if ContinuousClock.now - began > .seconds(8) { self?.warnIfSilent() }
            }
            guard let self, state == .listening else { return }
            quitWatch = nil
            error = "The meeting app quit, so Baruch stopped listening."
            await stop()
        }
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
                if update.isFinal { notes?.add(lines[i].forNotes) }
            }
        } else if !text.isEmpty {
            let line = Line(speaker: speaker, time: update.began ?? Date(), text: text, isFinal: update.isFinal)
            let index = lines.lastIndex { $0.time <= line.time }.map { $0 + 1 } ?? 0
            lines.insert(line, at: index)
            if line.isFinal { notes?.add(line.forNotes) }
        }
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
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { let v = data[i * buffer.stride]; sum += v * v }
        return (sum / Float(n)).squareRoot()
    }
}

struct SessionError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
