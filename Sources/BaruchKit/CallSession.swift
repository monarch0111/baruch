import AVFoundation
import ScreenCaptureKit
import BaruchCore
import BaruchNotes
import BaruchUI
import AppKit
import Observation

struct Line: Identifiable {
    let id = UUID()
    let speaker: Speaker
    private(set) var time: Date
    var text: String
    var isFinal: Bool
    /// When the words stopped changing.
    var finishedAt: Date?
    /// When the speech began and ended, when the engine told. The text can come much later.
    var spokenDuring: ClosedRange<Date>?

    /// Live words get the time they were first shown, which can be off by a sentence. The finished line has the real one.
    mutating func finish(spokenDuring spoken: ClosedRange<Date>?) {
        finishedAt = Date()
        spokenDuring = spoken
        if let spoken { time = spoken.lowerBound }
    }
    /// Which of the voices on its side said it, when there was enough sound to tell.
    var voice: Int?
}

/// One call at a time, from the first sound to the final notes. `AppModel` starts and stops it.
@MainActor @Observable
public final class CallSession {
    public enum State: Equatable { case idle, preparing, listening, stopping }

    public private(set) var state = State.idle
    private(set) var apps: [SCRunningApplication] = []
    private(set) var lines: [Line] = []
    private(set) var level: [Speaker: Float] = [:]
    /// What went wrong: the start failed, or the recording stopped.
    public internal(set) var error: String?
    /// Why the list of apps couldn't be read.
    private(set) var appListError: String?
    /// Set while the meeting app has been silent since the call began, which usually means it's muted there.
    package private(set) var silenceWarning: String?
    private var heardThem = false
    private var lastSound: Date?
    private var callEnd = CallEnd()
    /// When listening will stop, because the call seems to be over.
    var endsAt: Date? { callEnd.endsAt }
    func keepListening() { callEnd.keepListening() }
    /// What the user picked.
    var languageChoice = LanguageChoice.automatic
    /// What is spoken. Set by `start()` and, in an automatic call, whenever the language changes.
    package var language = CallLanguage.english { didSet { notes?.language = notesLanguage } }
    private var notesLanguage: NotesLanguage { NotesLanguage(rawValue: language.rawValue) ?? .english }
    package var appID: String?
    /// Hears the microphone alone, whatever `appID` is. Set before `start()`.
    package var usesOnlyMicrophone = false
    /// Set when this call, or the last one, hears only the microphone, and says why. Nil when it records an app.
    public internal(set) var microphoneOnly: MicrophoneOnly?
    /// Whether the user can be told from others by voice, so with only the microphone their questions can be left alone.
    var knowsUserVoice: Bool { myVoice != nil }
    /// The Mac has no microphone right now, in a call that hears nothing else.
    private(set) var isMicrophoneMissing = false

    /// Told to Claude along with the call. Set before `start()`.
    package var userName = ""
    package var participants: [String] = []
    package var background = ""

    private let library: CallLibrary
    /// The current or last call. Nil before the first one and after a start that failed.
    public private(set) var callID: SavedCall.ID?
    private(set) var began: Date?
    private(set) var appName = ""
    /// Called once a call runs.
    @ObservationIgnored var onBegin: () -> Void = {}
    /// Called for each finished line, once it is sure not to be an echo.
    @ObservationIgnored var onLine: (Line) -> Void = { _ in }
    /// Called when listening ends, whether the user stopped it or it ended by itself.
    @ObservationIgnored var onEnd: () -> Void = {}
    private var saving: Task<Void, Never>?

    /// Live notes from Claude. Nil until Claude is ready.
    private(set) var notes: CallNotes?
    /// Written from the whole transcript once the call is over.
    package private(set) var finalNotes: CallSummary?
    package var isWritingFinalNotes: Bool { callID.map(library.writing.contains) ?? false }
    private(set) var notesUpdatedAt: Date?
    /// Claude couldn't be started for this call.
    private(set) var setupError: ClaudeError?
    /// Why there are no notes. The transcript carries on without them.
    var notesError: ClaudeError? { callID.flatMap { library.failures[$0] } ?? setupError ?? notes?.notesError }
    package var notesProblem: String? { notesError?.localizedDescription }
    /// Off in most tests, because every summary uses the Claude plan.
    package var takesNotes = true
    /// Whether questions from the other side get a suggested answer. Can be changed during the call.
    public var answersAutomatically = true { didSet { notes?.answersAutomatically = answersAutomatically } }
    private var notesSetup: Task<Void, Never>?
    /// Whether Claude looks up a briefing in the user's calendar, email and files when the call starts, read-only.
    /// On unless the user turned it off. Set before the call; a host that gives its own background turns it off.
    public var writesBriefing = HostSettings.defaults.object(forKey: CallSession.briefingKey) as? Bool ?? true
    static let briefingKey = "briefsBeforeCall"
    /// Whether things are looked up during the call, read-only, by an assistant that can; and whether also on the web. Both
    /// can change during the call. `AppModel.setup` has the same choices for the user.
    public var looksThingsUp = HostSettings.defaults.object(forKey: CallSession.lookupsKey) as? Bool ?? true { didSet { notes?.lookups.allowed = lookupKinds } }
    public var searchesWeb = HostSettings.defaults.object(forKey: CallSession.webKey) as? Bool ?? true { didSet { notes?.lookups.allowed = lookupKinds } }
    /// What the user gave for the call.
    package var files: [CallFile] = [] { didSet { if state != .idle { notes?.files = files } } }
    static let lookupsKey = "looksThingsUp", webKey = "searchesWeb"
    private var lookupKinds: Set<LookupKind> { !looksThingsUp ? [] : searchesWeb ? [.accounts, .web] : [.accounts] }
    /// What was looked up for this call. It is added to what Claude knows once it is ready; answers don't wait for it.
    private(set) var briefing: String?
    private var briefingRun: Task<Void, Never>?
    /// The user's lines that wait to be checked for echoes.
    private var heldBack: Set<Line.ID> = []

    /// Off in tests, which play a file as "me" instead.
    package var usesMicrophone = true
    private var microphonePlayback: Task<Void, any Error>?

    private var quitWatch: Task<Void, Never>?
    private var capture: CallCapture?
    private var microphone: MicrophoneCapture?
    /// A call that is getting ready: the work, which can be cancelled, and all of it with the tidying up after a failure.
    private var starting: (work: Task<Void, any Error>, whole: Task<Void, Never>)?
    private var transcribers: [Speaker: any Transcriber] = [:]
    private var engine: TranscriptionEngine?
    /// Tells the other side's speakers apart. Nil when turned off.
    private var voices: VoiceTracker?
    /// Whether the other side's lines are sorted by voice. On unless the user turned it off.
    var tellsVoicesApart = HostSettings.defaults.object(forKey: CallSession.voicesKey) as? Bool ?? true
    static let voicesKey = "tellsVoicesApart"
    /// Reads the speaker's name off Meet and Zoom tiles.
    private var tiles: TileWatcher?
    private var tileLooks: Task<Void, Never>?
    /// Names read off the meeting window during each of the other side's lines, with how often each was seen.
    private var seenNames: [Line.ID: [String: Int]] = [:]
    private var sharedNames: [Line.ID: String] = [:]
    /// Tells people in the room with the user from the user, on the microphone.
    private var myVoices: VoiceTracker?
    /// The voices of both sides as last looked at. They outlive the trackers, for the names in the finished call.
    private var heardVoices: [SpeakerLabels.Side: [SpeakerLabels.VoiceFacts]] = [:]
    /// The number each voice is shown with. They never change during a call: notes already say "Speaker 3 will…".
    private var voiceNumbers: [SpeakerLabels.Key: Int] = [:]
    private var myVoice: MyVoice?
    /// Where the user's voice is kept. Tests use their own, or none.
    package var myVoiceFile: URL? = HostSettings.myVoiceFile
    /// For tests. See `TileWatcher`.
    package var readsAnyTab = false
    /// Names said aloud.
    private var spoken = SpokenNames()
    private var spokenNames: [SpeakerLabels.Key: String] = [:]
    /// Set once Claude is ready.
    private var assistant: any Assistant?
    /// Speech that isn't text yet. It exists only in memory, so quitting now would lose it.
    package private(set) var backlog = Backlog()
    /// About how many seconds until everything heard is written down. Ask before quitting.
    public var secondsBehind: Double { backlog.timeLeft }

    init(library: CallLibrary) { self.library = library }

    private static var needsRecordingPermission: String {
        String(localized: "\(permissionName) needs Screen & System Audio Recording permission. Turn it on in System Settings > Privacy & Security, then reopen the app.")
    }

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

    package func start() async {
        guard state == .idle, usesOnlyMicrophone || appID != nil else { return }
        state = .preparing
        error = nil
        lines = []
        heldBack = []
        notes = nil
        briefing = nil
        finalNotes = nil
        seenNames = [:]
        sharedNames = [:]
        heardVoices = [:]
        spoken.cancel()
        spoken = SpokenNames()
        spokenNames = [:]
        voiceNumbers = [:]
        speakerNames = [:]
        assistant = nil
        setupError = nil
        notesUpdatedAt = nil
        callID = nil
        began = nil
        heardThem = false
        lastSound = nil
        callEnd = CallEnd()
        isMicrophoneMissing = false
        microphoneOnly = usesOnlyMicrophone ? CGPreflightScreenCaptureAccess() ? .chosen : .noPermission : nil
        let work = Task { try await prepare() }
        let whole = Task {
            do { try await work.value } catch {
                await tearDown()
                self.error = work.isCancelled ? nil : error.localizedDescription
                state = .idle
            }
            starting = nil
        }
        starting = (work, whole)
        await whole.value
    }

    /// Everything up to the first sound. A step that can't be interrupted is finished first when the call is cancelled.
    private func prepare() async throws {
        if microphoneOnly != nil {
            appName = String(localized: "Microphone only")
        } else if let appID {
            appName = NSRunningApplication.runningApplications(withBundleIdentifier: appID).first?.localizedName ?? String(localized: "Meeting")
            guard CGPreflightScreenCaptureAccess() else { throw SessionError(Self.needsRecordingPermission) }
        }
        if HostSettings.microphoneFile != nil { usesMicrophone = false }
        let hasMicrophone = usesMicrophone ? await AVCaptureDevice.requestAccess(for: .audio) : true
        guard hasMicrophone else {
            throw SessionError(String(localized: "\(permissionName) needs Microphone permission. Turn it on in System Settings > Privacy & Security."))
        }
        try Task.checkCancellation()
        language = languageChoice.fixed ?? .english
        let engine = try await TranscriptionEngine(choice: languageChoice) { [weak self] spoken in
            Task { @MainActor in self?.language = spoken }
        }
        self.engine = engine
        for speaker in microphoneOnly == nil ? [Speaker.me, .them] : [.me] {
            try Task.checkCancellation()
            transcribers[speaker] = try await engine.makeTranscriber { [weak self] update in
                Task { @MainActor in self?.apply(update, from: speaker) }
            }
        }
        try Task.checkCancellation()
        let sinks = transcribers
        let voices = tellsVoicesApart && microphoneOnly == nil ? VoiceTracker() : nil
        self.voices = voices
        // From the speakers, the microphone hears the other side too. Clips it heard while they were loud are left out.
        let theirSound = SoundTimeline()
        let myVoices = tellsVoicesApart ? VoiceTracker { theirSound.share(from: $0, to: $1) > 0.5 } : nil
        self.myVoices = myVoices
        myVoice = tellsVoicesApart ? myVoiceFile.flatMap { MyVoice.load(from: $0) } : nil
        let onAudio: @Sendable (Speaker, AVAudioPCMBuffer) -> Void = { [weak self] speaker, buffer in
            let level = Self.rms(buffer)
            if speaker == .them {
                voices?.feed(buffer)
                if level > 0.002 { theirSound.mark(Double(buffer.frameLength) / buffer.format.sampleRate) }
            } else {
                myVoices?.feed(buffer)
            }
            do { try sinks[speaker]?.feed(buffer) } catch {
                let message = error.localizedDescription
                Task { @MainActor in self?.error = String(localized: "Transcription problem: \(message)") }
            }
            Task { @MainActor in
                self?.level[speaker] = level
                if speaker == .them, level > 0.0005 {
                    self?.lastSound = Date()
                    self?.heardSound()
                }
            }
        }
        if microphoneOnly != nil {
            if usesMicrophone {
                let microphone = MicrophoneCapture(onAudio: { onAudio(.me, $0) }, onMissing: { [weak self] isMissing in
                    Task { @MainActor in self?.isMicrophoneMissing = isMissing }
                })
                self.microphone = microphone
                try await microphone.start()
                try Task.checkCancellation()
            }
            return beginCall()
        }
        guard let appID else { return }
        let capture = CallCapture(onAudio: onAudio, onStop: { [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor in
                guard let self, self.state == .listening else { return }  // Before that, starting fails by itself.
                self.error = String(localized: "Recording stopped: \(message)")
                await self.stop()
            }
        })
        self.capture = capture
        let recorded = try await capture.start(appID: appID, useMicrophone: usesMicrophone)
        try Task.checkCancellation()
        if !recorded.appName.isEmpty { appName = recorded.appName }
        beginCall()
        watchForEnd(of: recorded.processes)
        if tellsVoicesApart { watchTiles(of: appID) }
    }

    /// Everything that follows once sound is coming in. Tests call it directly, to run a call without recording.
    func beginCall() {
        callID = UUID()
        began = Date()
        state = .listening
        keepSaving()
        if takesNotes { startNotes() }
        onBegin()
        if let file = HostSettings.microphoneFile { play(file, as: .me, at: Date()) }
    }

    /// Ends the call, or gives up one that is still getting ready. That one leaves nothing behind, and `state` is `idle` when
    /// this returns. macOS has to finish starting a recording before it can end it, so it can take a few seconds.
    package func stop() async {
        if state == .preparing, let starting {
            starting.work.cancel()
            await capture?.stop()
            return await starting.whole.value
        }
        guard state == .listening else { return }
        state = .stopping
        notes?.lookups.stop()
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
        notes?.letGoOfFiles()
        state = .idle
        onEnd()
        // The final notes should know who said what, or someone else's promise becomes the user's.
        await writeFinalNotes { [weak self] in await self?.finishNames() }
    }

    /// Can be called again after a failure. The result is saved with the call even if another one starts meanwhile.
    func writeFinalNotes(after prepare: () async -> Void = {}) async {
        guard takesNotes, finalNotes == nil, let id = callID else { return }
        let summary = await library.writeNotes(for: id, using: notes, after: prepare)
        if callID == id, let summary { finalNotes = summary }
    }

    /// For when Claude wasn't installed or logged in at the start of the call and now is.
    func retryNotes() {
        guard state == .listening, notes == nil, setupError != nil else { return }
        setupError = nil
        startNotes()
    }

    // MARK: For the host

    /// Every line so far, in the order they were said. Who said a line can become known, or change, later in the call.
    public var transcript: [BaruchUI.TranscriptLine] { lines.map(shown) }

    func shown(_ line: Line) -> BaruchUI.TranscriptLine {
        .init(id: line.id, side: side(of: line) == .me ? .me : .them, time: line.time, text: line.text, isFinal: line.isFinal,
              speaker: speakerNames[line.id])
    }

    /// Whose line it is. With only the microphone, that is told by voice: lines without a name are the user's.
    private func side(of line: Line) -> Speaker {
        microphoneOnly == nil ? line.speaker : speakerNames[line.id] == nil ? .me : .them
    }

    /// Background that wasn't ready when the call began. Answers and notes use it from now on, and it is saved with the
    /// call. Does nothing without a call: before one, it goes in `AppModel.setup`.
    public func addBackground(_ text: String) {
        guard state != .idle else { return }
        background = CallNotes.join(background, text)
        notes?.addBackground(text)
    }

    // MARK: Saving

    /// Every two seconds, so a crash loses almost nothing.
    private func keepSaving() {
        saving = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.nameVoices()
                await self?.readTileNames()
                self?.listenForNames()
                self?.updateNames()
                self?.shareNames()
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
    public func save() {
        guard state != .idle, let callID, let began, !lines.isEmpty else { return }
        let old = library.call(callID)
        var call = old ?? SavedCall(
            id: callID, title: SavedCall.title(app: appName, participants: participants, microphoneOnly: microphoneOnly != nil), appName: appName, began: began,
            duration: 0, isHebrew: language == .hebrew, userName: userName, participants: participants, background: background,
            microphoneOnly: microphoneOnly == nil ? nil : true)
        call.isHebrew = language == .hebrew
        call.language = notesLanguage
        call.background = background
        let names = speakerNames
        call.transcript = lines.map { .init(id: $0.id, isMe: side(of: $0) == .me, time: $0.time, text: $0.text, name: names[$0.id]) }
        if let notes {
            call.notes = .init(notes.notes)
            let found = notes.lookups.shown.compactMap(SavedCall.Lookup.init)
            call.lookups = found.isEmpty ? nil : found
        }
        call.files = files.isEmpty ? nil : files.map(\.name)
        guard call != old || state == .stopping else { return }
        call.duration = Date().timeIntervalSince(began)
        library.save(call)
    }

    /// Finds Claude in the background, so a slow or missing Claude never delays the transcript.
    private func startNotes() {
        let language = notesLanguage
        notesSetup = Task { [weak self] in
            do {
                guard let assistant = try await self?.library.findAssistant() else { return }
                guard try await assistant.account().isLoggedIn else { throw ClaudeError.notLoggedIn }
                guard let self, !Task.isCancelled else { return }
                var configuration = CallNotes.Configuration(
                    language: language, background: background, userName: userName, participants: participants,
                    interval: .seconds(60), answersAutomatically: answersAutomatically, keepsClaudeReady: true,
                    answersWithin: 60, microphoneOnly: microphoneOnly != nil)
                configuration.lookups = lookupKinds
                configuration.files = files
                configuration.earlierCalls = { [library, callID] in
                    Array(library.calls.lazy.filter { $0.id != callID }.compactMap(EarlierCall.init).prefix(EarlierCall.most))
                }
                let call = CallNotes(assistant: assistant, configuration: configuration)
                // Stopped while this was getting ready: the last words are still to come, and nothing is looked up for them.
                if state != .listening { call.lookups.stop() }
                self.assistant = assistant
                watchNotes(of: call)
                notes = call
                for line in lines where line.isFinal && !heldBack.contains(line.id) { note(line) }
                call.start()
                if writesBriefing, assistant.canLookUp { startBriefing(using: assistant, for: call, language: language) }
                // The first summary shouldn't take the whole interval.
                try await Task.sleep(for: .seconds(45))
                await call.updateNotes()
            } catch {
                if !Task.isCancelled { self?.setupError = error as? ClaudeError ?? .failed(error.localizedDescription) }
            }
        }
    }

    /// Runs beside the notes and answers, which work without it.
    private func startBriefing(using assistant: any Assistant, for call: CallNotes, language: NotesLanguage) {
        let briefing = Briefing(language: language, background: background, userName: userName, participants: participants,
                                meetingApp: appName)
        briefingRun?.cancel()
        briefingRun = Task { [weak self] in
            // A briefing that fails or finds nothing just isn't there.
            guard let text = try? await briefing.write(using: assistant).text, !Task.isCancelled,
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

    package var plainText: String {
        let shown = speakerNames
        return lines.map { line in
            let who = shown[line.id].map { side(of: line) == .me ? "\($0) (in the room)" : $0 } ?? side(of: line).rawValue
            return "[\(line.time.formatted(date: .omitted, time: .standard))] \(who): \(line.text)"
        }
            .joined(separator: "\n")
    }

    // MARK: Voices

    /// Gives recent lines the voice heard while they were said, and follows merged voices.
    func nameVoices() {
        let now = Date()
        for i in lines.indices where lines[i].isFinal {
            guard let tracker = lines[i].speaker == .me ? myVoices : voices else { continue }
            if let voice = lines[i].voice {
                let current = tracker.current(voice)
                if current != voice { lines[i].voice = current }
            } else if let finished = lines[i].finishedAt, now.timeIntervalSince(finished) < 60 {
                if let spoken = lines[i].spokenDuring {
                    lines[i].voice = tracker.voice(from: spoken.lowerBound, to: spoken.upperBound, exact: true)
                } else {
                    // Apple's engine gives no times: the line was first seen about a second after speech began.
                    lines[i].voice = tracker.voice(from: lines[i].time.addingTimeInterval(-1.5), to: finished)
                }
            }
        }
        if let voices { heardVoices[.them] = voices.heard.map(SpeakerLabels.VoiceFacts.init) }
        if let myVoices { heardVoices[.me] = myVoices.heard.map(SpeakerLabels.VoiceFacts.init) }
        let (them, me) = (voices, myVoices)
        spoken.follow { key in
            .init(side: key.side, voice: (key.side == .me ? me : them)?.current(key.voice) ?? key.voice)
        }
        spokenNames = spoken.names
    }

    private func watchTiles(of appID: String?) {
        guard let appID else { return }
        let tiles = TileWatcher(appID: appID, userName: userName, anyTab: readsAnyTab)
        self.tiles = tiles
        tileLooks = Task { [weak self] in
            while !Task.isCancelled {
                // Only while the other side is talking: that is when a tile is outlined.
                if let heard = self?.lastSound, Date().timeIntervalSince(heard) < 1.5 { await tiles.look() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Keeps, for the other side's recent lines, the names the meeting window showed while they were said.
    private func readTileNames() async {
        guard let tiles, await !tiles.isEmpty else { return }
        let now = Date()
        for line in lines where line.speaker == .them && line.isFinal {
            guard let finished = line.finishedAt, now.timeIntervalSince(finished) < 30 else { continue }
            let seen = await tiles.names(from: line.spokenDuring?.lowerBound ?? line.time.addingTimeInterval(-1), to: line.spokenDuring?.upperBound ?? finished)
            if !seen.isEmpty { seenNames[line.id] = Dictionary(seen.map { ($0.name, $0.count) }, uniquingKeysWith: +) }
        }
    }

    /// Everything known about who is speaking. See `SpeakerLabels` for the rules.
    private var labels: SpeakerLabels {
        SpeakerLabels(
            lines: lines.map { .init(id: $0.id, side: $0.speaker == .me ? .me : .them, voice: $0.voice, seen: seenNames[$0.id] ?? [:]) },
            them: heardVoices[.them] ?? [], mine: heardVoices[.me] ?? [], myVoice: myVoice?.voice, spoken: spokenNames, numbers: voiceNumbers,
            microphoneOnly: microphoneOnly != nil)
    }

    /// Who said each line, for lines that aren't plain "Me" or "Them". Worked out every two seconds, not on every redraw.
    private(set) var speakerNames: [Line.ID: String] = [:]

    private func updateNames() {
        let labels = labels
        voiceNumbers = labels.allNumbers
        let new = labels.names
        if new != speakerNames { speakerNames = new }
    }

    /// The finished lines with a label per voice, for finding names in what was said.
    private func labeledLines(room: Set<Int>) -> [SpokenNames.Labeled] {
        lines.filter(\.isFinal).map { line in
            let side: SpeakerLabels.Side = side(of: line) == .me ? .me : .them
            return .init(key: line.voice.map { .init(side: line.speaker == .me ? .me : .them, voice: $0) },
                         isInRoom: side == .me && line.voice.map(room.contains) == true,
                         time: line.time, text: line.text, side: side)
        }
    }

    private func listenForNames() {
        guard tellsVoicesApart, let assistant, state == .listening else { return }
        let labels = labels
        spoken.update(labeledLines(room: labels.roomVoices), unnamed: labels.unnamed, participants: participants, userName: userName,
                      language: notesLanguage, using: assistant)
        spokenNames = spoken.names
    }

    /// A last look for names once the call is over, before the final notes. Gives up soon, so they aren't held up.
    private func finishNames() async {
        guard tellsVoicesApart, let assistant, let id = callID else { return spoken.cancel() }
        let spoken = spoken, labels = labels
        let lines = labeledLines(room: labels.roomVoices)
        let work = Task {
            await spoken.finish(lines, unnamed: labels.unnamed, participants: participants,
                                userName: userName, language: notesLanguage, using: assistant)
        }
        let limit = Task {
            try await Task.sleep(for: .seconds(20))
            work.cancel()
            spoken.cancel()
        }
        await work.value
        limit.cancel()
        // Another call may have started meanwhile; it has its own names.
        guard callID == id else { return }
        spokenNames = spoken.names
        updateNames()
        shareNames()
        guard var call = library.call(id) else { return }
        for i in call.transcript.indices {
            call.transcript[i].name = speakerNames[call.transcript[i].id]
            if microphoneOnly != nil { call.transcript[i].isMe = call.transcript[i].name == nil }
        }
        library.save(call)
    }

    /// Tells Claude who said what, so notes and answers can say who asked or will do something.
    private func shareNames() {
        let names = speakerNames
        if names != sharedNames {
            notes?.name(names)
            sharedNames = names
        }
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
            error = String(localized: "The meeting app quit, so \(productName) stopped listening.")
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
        silenceWarning = String(localized: "No sound from \(appName) yet. If someone is talking, check that the call or its browser tab isn't muted.")
    }

    private func tearDown() async {
        silenceWarning = nil
        tileLooks?.cancel()
        tileLooks = nil
        quitWatch?.cancel()
        quitWatch = nil
        microphonePlayback?.cancel()
        microphonePlayback = nil
        await capture?.stop()
        capture = nil
        await microphone?.stop()
        microphone = nil
        for transcriber in transcribers.values {
            // Apple's engine never finishes if it got no audio at all, for example when the recording failed to start.
            if let silence = Self.silence { try? transcriber.feed(silence) }
            do { try await transcriber.finish() } catch { self.error = error.localizedDescription }
        }
        transcribers = [:]
        voices?.finish()
        myVoices?.finish()
        await voices?.finished()
        await myVoices?.finished()
        nameVoices()
        voices = nil
        myVoices = nil
        await readTileNames()
        tiles = nil
        updateNames()
        // Tests play a file as the user, which must not be learned as their voice.
        // Nor is a voice learned from the microphone alone, where the one heard most may be anyone. What is known gets better.
        if usesMicrophone, tellsVoicesApart, microphoneOnly == nil || myVoice != nil, let myVoiceFile, let mine = heardVoices[.me],
           let learned = MyVoice.learned(from: mine, known: myVoice), learned != myVoice {
            try? learned.save(to: myVoiceFile)
        }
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
                if update.isFinal {
                    var line = lines.remove(at: i)
                    line.finish(spokenDuring: update.spokenDuring)
                    insert(line)
                    share(line)
                }
            }
        } else if !text.isEmpty {
            let line = Line(speaker: speaker, time: update.began ?? Date(), text: text, isFinal: update.isFinal,
                            finishedAt: update.isFinal ? Date() : nil, spokenDuring: update.spokenDuring)
            insert(line)
            if line.isFinal { share(line) }
        }
        if update.isFinal, speaker == .them { dropEchoes(of: text) }
    }

    /// Puts a line after those that began before it.
    private func insert(_ line: Line) {
        lines.insert(line, at: lines.lastIndex { $0.time <= line.time }.map { $0 + 1 } ?? 0)
        if microphoneOnly != nil, speakerNames[line.id] == nil { speakerNames[line.id] = TranscriptLine.someone }  // Until its voice is known.
    }

    /// Hands on a finished line. The microphone can hear the other side from the speakers, a moment before or after
    /// their own recording does, so the user's lines wait a little: an echo must not look like the user answering.
    private func share(_ line: Line) {
        guard line.speaker == .me else { return handOn(line) }
        guard !isEcho(line) else { return lines.removeAll { $0.id == line.id } }
        heldBack.insert(line.id)
        Task { [weak self] in
            let end = ContinuousClock.now + .seconds(3)
            // With only the microphone there are no echoes, and the line waits for its voice instead.
            while ContinuousClock.now < end, self?.isVoiceKnown(line.id) != true { try? await Task.sleep(for: .milliseconds(300)) }
            self?.release(line.id)
        }
    }

    private func isVoiceKnown(_ id: Line.ID) -> Bool {
        guard microphoneOnly != nil else { return false }
        nameVoices()
        guard lines.first(where: { $0.id == id })?.voice != nil else { return false }
        updateNames()
        return true
    }

    private func release(_ id: Line.ID) {
        guard heldBack.remove(id) != nil, let line = lines.first(where: { $0.id == id }) else { return }
        if isEcho(line) { lines.removeAll { $0.id == id } } else { handOn(line) }
    }

    /// To Claude and the host.
    private func handOn(_ line: Line) {
        note(line)
        onLine(line)
    }

    private func note(_ line: Line) {
        let side = side(of: line)
        // Nobody needs an answer to their own question, so with only the microphone it takes a voice that isn't the user's.
        let mayBeUser = microphoneOnly != nil && side == .them && !(line.voice.map(labels.roomVoices.contains) ?? false)
        notes?.add(.init(id: line.id, speaker: side == .me ? .me : .them, time: line.time, text: line.text, name: speakerNames[line.id]),
                   mayBeUser: mayBeUser)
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
    package func play(_ url: URL, as speaker: Speaker, at begin: Date) {
        guard let transcriber = transcribers[speaker] else { return }
        let tracker = speaker == .me ? myVoices : voices
        microphonePlayback = Task.detached {
            let file = try AVAudioFile(forReading: url)
            let rate = file.processingFormat.sampleRate
            while file.framePosition < file.length {
                let due = begin.addingTimeInterval(Double(file.framePosition) / rate).timeIntervalSinceNow
                if due > 0 { try await Task.sleep(for: .seconds(due)) }
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate / 10)) else { return }
                try file.read(into: buffer)
                tracker?.feed(buffer)
                try transcriber.feed(buffer)
            }
            // A microphone doesn't end: the last sentence is over once it is quiet.
            while HostSettings.microphoneFile != nil, let silence = Self.silence {
                try await Task.sleep(for: .milliseconds(100))
                try transcriber.feed(silence)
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

private extension TranscriptUpdate {
    var spokenDuring: ClosedRange<Date>? {
        guard isFinal, let began, let ended, began < ended else { return nil }
        return began...ended
    }
}
