import AppKit
import AVFoundation
import BaruchCore
import BaruchNotes
import BaruchUI
import CoreGraphics
import Observation
import UniformTypeIdentifiers

/// What a host may want to hear about. All called on the main thread.
public struct CallEvents {
    public var began: @MainActor (_ call: UUID) -> Void = { _ in }
    /// The user's own lines come some 3 seconds late, when it is sure they aren't the other side heard from the speakers.
    public var lineFinished: @MainActor (_ call: UUID, BaruchUI.TranscriptLine) -> Void = { _, _ in }
    /// Before the final notes. Nothing is saved of a call in which nobody spoke.
    public var ended: @MainActor (_ call: UUID) -> Void = { _ in }
    /// The final notes are saved. They can also come days later, when the user asks again after a failure.
    public var notesReady: @MainActor (SavedCall) -> Void = { _ in }
    /// They couldn't be written, and why. After `ended`, a saved call gets this or `notesReady`.
    public var notesFailed: @MainActor (_ call: UUID, _ why: String) -> Void = { _, _ in }
}

/// What the windows show: the call in progress, the saved ones, and everything set up before a call.
@MainActor @Observable
public final class AppModel {
    public let session: CallSession
    let library: CallLibrary
    /// Past calls that the host keeps in its own way, in place of the library's.
    public let hostCalls: HostCalls?
    /// What the host wants to hear about.
    @ObservationIgnored public var events = CallEvents()
    /// A test run of the app: nothing is asked, listed or loaded by itself.
    package var isUnattended = false

    /// What the form before a call shows. Fill it in to prepare a call that the user starts.
    public var setup: CallSetup {
        didSet {
            remember()
            if setup.looksThingsUp != oldValue.looksThingsUp {
                defaults.set(setup.looksThingsUp, forKey: CallSession.lookupsKey)
                session.looksThingsUp = setup.looksThingsUp
            }
            if setup.searchesWeb != oldValue.searchesWeb {
                defaults.set(setup.searchesWeb, forKey: CallSession.webKey)
                session.searchesWeb = setup.searchesWeb
            }
            if setup.provider != oldValue.provider {
                defaults.set(setup.provider.rawValue, forKey: "provider")
                account = .checking
                Task { await checkAccount() }
            }
        }
    }
    /// The call on screen: a saved one, the one in progress, or nil for a new one. Nil too while several are selected.
    public var selection: UUID? {
        get { selected.count == 1 ? selected.first : nil }
        set { selected = newValue.map { [$0] } ?? [] }
    }
    var selected: Set<UUID> = [] {
        didSet { if selected != oldValue { deleteProblem = nil } }
    }
    /// Why what is selected is still there after the user deleted it.
    private(set) var deleteProblem: String?
    var search = "" {
        didSet { if search != oldValue, !query(search).isEmpty { hostCalls?.actions.search(query(search)) } }
    }
    /// The calls the user is asked about, and the title of the first.
    var deleting: (ids: Set<UUID>, title: String)?
    var showsHebrewSetup = false
    var showsHindiSetup = false

    /// What the user gave for the next call, or for the one going on.
    let shelf = FileShelf()

    private(set) var account = BaruchUI.ClaudeAccount.checking
    private(set) var permissionProblems: [Problem] = []
    private(set) var hebrew = HebrewSetup(.hebrew)
    private(set) var hindi = HebrewSetup(.hindi)
    /// The app that seems to have the call, kept up to date by `watchApps`.
    private(set) var automaticApp: AutomaticApp?
    /// The user pressed Start before there was a call.
    public private(set) var isWaiting = false
    /// Apps that use sound but can't be recorded, so the list isn't read again for them every time.
    @ObservationIgnored private var unlisted: Set<String> = []
    /// Why the last call left nothing behind.
    private var notice: String?
    @ObservationIgnored private var downloads: [CallLanguage: Task<Void, Never>] = [:]

    private enum Key {
        /// Set once the user started without the permission to record apps, so opening the window doesn't ask for it again.
        static let goesWithoutApps = "goesWithoutApps"
        static let app = "meetingApp", language = "language", userName = "userName", setupDone = "setupDone"
    }
    private var defaults: UserDefaults { HostSettings.defaults }

    /// `store` nil keeps calls in memory only. `assistant` is the host's own AI, which `Brand.assistantName` names. It is asked
    /// unless the user chose another. With `hostCalls` past calls are the host's, and `store` should be nil.
    public convenience init(store: (any CallStore)?, assistant: HostAssistant? = nil, hostCalls: HostCalls? = nil) {
        let library = CallLibrary(store: store) {
            if let command = ClaudeCLI.Provider(rawValue: Self.picked.rawValue) { return try await ClaudeCLI.find(provider: command) }
            guard let assistant else { throw ClaudeError.notInstalled }
            return assistant
        }
        self.init(session: CallSession(library: library), library: library, hostCalls: hostCalls)
    }

    init(session: CallSession, library: CallLibrary, hostCalls: HostCalls? = nil) {
        (self.session, self.library, self.hostCalls) = (session, library, hostCalls)
        let defaults = HostSettings.defaults
        WindowPlace.defaults = defaults
        setup = CallSetup(language: defaults.string(forKey: Key.language).flatMap(LanguageSetting.init).flatMap { HostSettings.languages.contains($0) ? $0 : nil } ?? HostSettings.languages.first ?? .automatic,
                          userName: defaults.string(forKey: Key.userName) ?? NSFullUserName())
        setup.provider = Self.picked
        (setup.looksThingsUp, setup.searchesWeb) = (session.looksThingsUp, session.searchesWeb)
        shelf.onChange = { [weak session] in session?.files = $0 }
        session.onBegin = { [weak self] in self?.callBegan() }
        session.onLine = { [weak self] line in
            guard let self, let id = self.session.callID else { return }
            events.lineFinished(id, self.session.shown(line))
        }
        session.onEnd = { [weak self] in self?.callEnded() }
        library.onNotes = { [weak self] in self?.events.notesReady($0) }
        library.onFailure = { [weak self] id, error in
            guard let self else { return }
            events.notesFailed(id, error.message(for: command))
        }
    }

    /// Who writes the notes: the user's choice, or else the first one offered.
    nonisolated private static var picked: AssistantProvider {
        let defaults = HostSettings.defaults
        return .picked(stored: defaults.string(forKey: "provider"), useCodex: defaults.bool(forKey: "useCodex"))
    }

    /// The command in use. Nil is the host's assistant.
    private var command: ClaudeCLI.Provider? { .init(rawValue: setup.provider.rawValue) }

    /// Empty for the host's assistant, which looks nothing up.
    private var lookupPlaces: LookupPlaces { .init(command?.lookups ?? []) }

    private func remember() {
        defaults.set(setup.language.rawValue, forKey: Key.language)
        defaults.set(setup.userName, forKey: Key.userName)
    }

    func open() async {
        showsHebrewSetup = HostSettings.offersHebrewAtFirst && !defaults.bool(forKey: Key.setupDone)
        await library.load()
    }

    // MARK: Before a call

    /// When a new call comes on screen.
    func openSetup() async { await refresh(mayAsk: !defaults.bool(forKey: Key.goesWithoutApps)) }

    /// Looks again at everything that can change outside the app. Without permission, listing the apps makes macOS ask for it,
    /// so `mayAsk` is false when nobody clicked anything; closing that question would otherwise bring it right back.
    func refresh(mayAsk: Bool = true) async {
        hebrew.hasWhisper = WhisperModel.hasWhisper
        hindi.hasWhisper = WhisperModel.hasWhisper
        if hindi.download == .notStarted, WhisperModel.hindi.isDownloaded { hindi.download = .done }
        if mayAsk || CGPreflightScreenCaptureAccess() { await session.refreshApps() }
        permissionProblems = []
        if !CGPreflightScreenCaptureAccess() { permissionProblems.append(.screenRecordingPermission) }
        if [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) { permissionProblems.append(.microphonePermission) }
        await checkAccount()
    }

    /// Runs while the choice of app is on screen.
    package func watchApps() async {
        while !Task.isCancelled {
            if session.state == .idle { await findApp() }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func findApp() async {
        let uses = await MeetingAppFinder.current()
        let missing = Set(uses.keys).subtracting(session.apps.map(\.bundleIdentifier))
        if !missing.isSubset(of: unlisted), CGPreflightScreenCaptureAccess() {  // Opened after the list was made.
            await session.refreshApps()
            unlisted = missing.subtracting(session.apps.map(\.bundleIdentifier))
        }
        let found = MeetingAppFinder.pick(from: uses, running: session.apps.map(\.bundleIdentifier), last: defaults.string(forKey: Key.app))
        if found != automaticApp { automaticApp = found }
    }

    /// For the menu bar: only an app that has the microphone is likely to be on a call.
    package var appOnCall: MeetingApp? {
        guard let automaticApp, automaticApp.reason == .microphone else { return nil }
        return preCall.apps.first { $0.id == automaticApp.id }
    }

    /// The login is only ever shown on screen.
    private func checkAccount() async {
        let provider = setup.provider
        let result: BaruchUI.ClaudeAccount
        do {
            let found = try await library.findAssistant().account()
            result = found.isLoggedIn
                ? .signedIn(name: found.email ?? found.organization ?? String(localized: "Logged in"), detail: found.plan?.capitalized) : .notLoggedIn
        } catch ClaudeError.notInstalled {
            result = .notInstalled
        } catch ClaudeError.unavailable(let reason) {
            result = .unavailable(reason)
        } catch {
            result = .notLoggedIn
        }
        if provider == setup.provider { account = result }
    }

    var preCall: PreCall {
        var problems = permissionProblems
        if account == .notInstalled { problems.append(Problem(.notInstalled, from: command)) }
        if account == .notLoggedIn { problems.append(Problem(.notLoggedIn, from: command)) }
        if case .unavailable(let reason) = account { problems.append(.transcriptOnly(reason)) }
        // With the permission missing, the list fails too and the banner above already says why.
        if !permissionProblems.contains(.screenRecordingPermission), let error = session.appListError { problems.append(.other(error)) }
        if session.callID == nil, let error = session.error { problems.append(.other(error)) }
        if let notice { problems.append(.other(notice)) }
        if let problem = library.problem { problems.append(.other(problem)) }
        var form = PreCall(apps: session.apps.map { app in
            MeetingApp(id: app.bundleIdentifier, name: app.applicationName,
                       icon: NSRunningApplication(processIdentifier: app.processID)?.icon)
        }, automaticApp: automaticApp, account: account, problems: problems, hebrewModelReady: hebrew.hasWhisper && hebrew.download == .done, languages: HostSettings.languages, isStarting: session.state == .preparing, isWaiting: isWaiting)
        form.hindiModelReady = hindi.hasWhisper && hindi.download == .done
        form.lookupPlaces = lookupPlaces
        if !isLive { (form.files, form.typedFiles) = (shelf.shown, shelf.typed) }  // Then they are those of the call.
        return form
    }

    /// Whether anything goes on that would be lost if the host let go of this now: a call or the wait for one, notes being
    /// written, or a Whisper model on its way.
    public var isBusy: Bool {
        var isDownloading = false
        for setup in [hebrew, hindi] { if case .running = setup.download { isDownloading = true } }
        return session.state != .idle || isWaiting || !library.writing.isEmpty || isDownloading
    }

    /// Starts a call as if the user filled in the form and pressed Start. What is nil stays as the user has it; an `app`
    /// (bundle ID) of nil is the one that seems to be on a call, and waits for one if there is none. Returns once the call
    /// runs, failed (`session.error`) or was given up. Does nothing during a call. With `microphoneOnly` it hears the
    /// microphone and no app, for people in a room or a user who refused the permission to record apps, and doesn't wait.
    public func start(app: String? = nil, microphoneOnly: Bool = false, language: LanguageSetting? = nil, participants: [String] = [], background: String = "",
                      userName: String? = nil) async {
        guard session.state == .idle else { return }
        fill(app: app, microphoneOnly: microphoneOnly, language: language, participants: participants, background: background, userName: userName)
        if !isWaiting { await pressStart() }  // Otherwise the wait goes on with this setup.
    }

    func fill(app: String?, microphoneOnly: Bool = false, language: LanguageSetting?, participants: [String], background: String, userName: String?) {
        var setup = setup
        setup.appID = app
        setup.microphoneOnly = microphoneOnly
        if let language { setup.language = language }
        if let userName { setup.userName = userName }
        // "Levi, Dana" is one person.
        setup.participants = participants.map { Self.names(in: $0).joined(separator: " ") }.joined(separator: ", ")
        setup.background = background
        self.setup = setup
    }

    /// Ends the call, or the wait for one. Returns when the final notes are written or failed. A call that is still getting
    /// ready is given up without a trace, which can take a few seconds.
    public func stop() async {
        isWaiting = false
        await session.stop()
    }

    /// What the host filled in by itself, to tell it from what the user typed.
    @ObservationIgnored private var suggested = (participants: "", background: "")

    /// Fills in who is on the call and what it is about, for the user to start. It takes the place of the last suggestion;
    /// what the user typed or changed stays. Empty takes the last suggestion away.
    public func suggest(participants: [String], background: String) {
        guard session.state == .idle else { return }
        // "Levi, Dana" is one person.
        let names = participants.map { Self.names(in: $0).joined(separator: " ") }.joined(separator: ", ")
        if [suggested.participants, ""].contains(setup.participants) { setup.participants = names }
        if [suggested.background, ""].contains(setup.background) { setup.background = background }
        suggested = (names, background)
    }

    /// More background that took longer to find, for the form or for the call that began from it.
    public func suggest(moreBackground text: String) {
        guard session.state == .idle else { return session.addBackground(text) }
        let isUntouched = setup.background == suggested.background
        setup.background = CallNotes.join(setup.background, text)
        if isUntouched { suggested.background = setup.background }
    }

    package func pressStart() async {
        guard session.state == .idle else { return }
        if isWaiting {  // The same button cancels.
            isWaiting = false
            return
        }
        let appID = setup.appID ?? automaticApp?.id
        guard setup.microphoneOnly || appID != nil else { return await startWithCall() }
        notice = nil
        shelf.check(setup.background)
        session.appID = appID
        session.usesOnlyMicrophone = setup.microphoneOnly
        session.languageChoice = LanguageChoice(rawValue: setup.language.rawValue) ?? .automatic
        session.userName = setup.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        session.participants = Self.names(in: setup.participants)
        session.background = setup.background.trimmingCharacters(in: .whitespacesAndNewlines)
        await session.start()
        guard session.state == .listening, let id = session.callID else { return await refresh(mayAsk: !setup.microphoneOnly) }
        selection = id
        if let reason = session.microphoneOnly { if reason == .noPermission { defaults.set(true, forKey: Key.goesWithoutApps) } }
        else { defaults.set(appID, forKey: Key.app) }
        // The next call is about something else, maybe in another app.
        setup.appID = nil
        setup.microphoneOnly = false
        setup.participants = ""
        setup.background = ""
    }

    /// The way on without the permission to record apps.
    func startMicrophoneOnly() async {
        isWaiting = false
        setup.microphoneOnly = true
        await pressStart()
    }

    /// Waits for an app to be on a call, then starts. Goes on when the window is closed.
    private func startWithCall() async {
        isWaiting = true
        var heard: AutomaticApp?
        while isWaiting, session.state == .idle {
            await findApp()
            // A single sound may be a notification, so that has to last until the next look.
            let isCall = setup.appID != nil || setup.microphoneOnly || automaticApp?.reason == .microphone || automaticApp != nil && automaticApp == heard
            if isWaiting, isCall {
                isWaiting = false
                return await pressStart()
            }
            heard = automaticApp
            try? await Task.sleep(for: .seconds(2))
        }
        isWaiting = false
    }

    static func names(in text: String) -> [String] {
        text.split { ",;،".contains($0) || $0.isNewline }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: During a call

    var isLive: Bool { session.callID != nil && (session.state == .listening || session.state == .stopping) }

    private var status: CallStatus {
        switch session.state {
        case .preparing: .preparing
        case .listening: .listening
        case .idle, .stopping: .finishing
        }
    }

    private var title: String { library.call(session.callID)?.title ?? (session.participants.isEmpty ? session.appName
        : SavedCall.title(app: session.appName, participants: session.participants, microphoneOnly: session.microphoneOnly != nil)) }
    private var clock: CallClock { CallClock(runningSince: session.began) }

    package var ongoing: OngoingCall? {
        guard isLive, let id = session.callID else { return nil }
        return OngoingCall(id: id, title: title, status: status, clock: clock)
    }

    package var liveCall: LiveCall? {
        guard isLive else { return nil }
        var problems: [Problem] = []
        if session.silenceWarning != nil { problems.append(.noSound(session.appName)) }
        if session.isMicrophoneMissing { problems.append(.noMicrophone) }
        if let error = session.error { problems.append(.other(error)) }
        if let error = session.notesError { problems.append(Problem(error, from: command)) }
        if let problem = library.problem { problems.append(.other(problem)) }
        let notes = session.notes
        var call = LiveCall(
            title: title, language: LanguageSetting(rawValue: session.languageChoice.rawValue) ?? .automatic,
            detectedLanguage: SpokenLanguage(rawValue: session.language.rawValue), status: status, clock: clock,
            answers: notes?.answers.map { SuggestedAnswer($0, from: command) } ?? [], currentAnswerID: notes?.currentAnswerID, answersAutomatically: session.answersAutomatically,
            notes: notes.map { .init(followUps: $0.notes.followUps, summary: $0.notes.summary, decisions: $0.notes.decisions) } ?? .init(),
            notesUpdatedAt: session.notesUpdatedAt, isUpdatingNotes: notes?.isUpdatingNotes ?? false, hasClaude: notes != nil,
            transcript: session.transcript,
            problems: problems, microphoneOnly: session.microphoneOnly, knowsUserVoice: session.knowsUserVoice, endsAt: session.endsAt,
            catchingUp: CatchingUp(sound: session.backlog.sound, timeLeft: session.backlog.timeLeft, isOver: session.state == .stopping))
        call.lookups = notes?.lookups.shown.map { LookedUp($0, from: command) } ?? []
        // Of the assistant this call began with, whatever is picked for the next.
        call.lookupPlaces = notes.map { LookupPlaces($0.lookups.possible) } ?? .init()
        call.files = shelf.shown
        (call.looksThingsUp, call.searchesWeb) = (session.looksThingsUp, session.searchesWeb)
        return call
    }

    var levels: AudioLevels { AudioLevels(me: session.level[.me] ?? 0, them: session.level[.them] ?? 0) }

    var liveActions: LiveCallActions {
        var actions = LiveCallActions(
            stop: { [self] in Task { await stop() } },
            answerNow: { [self] in session.notes?.answerNow() },
            updateNotes: { [self] in Task { await session.notes?.updateNotes() } },
            answerAutomatically: { [self] in session.answersAutomatically = $0 },
            copy: { Self.copy($0) },
            fix: { [self] in fix($0) },
            keepListening: { [self] in session.keepListening() })
        actions.lookUp = { [self] in session.notes?.lookups.lookUpNow() }
        actions.setLooksThingsUp = { [self] in setup.looksThingsUp = $0 }
        actions.files = fileActions
        actions.setSearchesWeb = { [self] in setup.searchesWeb = $0 }
        return actions
    }

    private func callBegan() {
        if let id = session.callID { events.began(id) }
        WindowPlace.callBegan()
    }

    /// Files for the next call, or the one going on, as if the user had picked them. They are read on this Mac and gone when
    /// that call ends. What the user chose in the host's own windows can come in here.
    public func addFiles(_ files: [URL]) { shelf.add(files) }

    var fileActions: FileActions { FileActions(add: { [self] in shelf.add($0) }, remove: { [self] in shelf.remove($0) }) }

    /// Only for what the user writes in the field: a path in it stands for the file.
    func typeBackground(_ text: String) {
        shelf.userTyped(text, over: setup.background, isDuringCall: isLive)
        setup.background = text
    }

    private func callEnded() {
        shelf.clear(notes: setup.background)
        WindowPlace.callEnded()
        if let id = session.callID { events.ended(id) }
        guard library.call(session.callID) == nil else { return }
        notice = [session.error, String(localized: "Nothing was said, so there is nothing to keep from this call.")].compactMap { $0 }.joined(separator: " ")
        if selection == session.callID { selection = nil }
    }

    // MARK: Saved calls

    /// Every saved call that matches the search, newest first, without the one in progress.
    var pastCalls: [PastCall] { pastCalls(matching: search) }

    private func query(_ search: String) -> String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    package func pastCalls(matching search: String) -> [PastCall] {
        let query = query(search)
        let liveID = isLive ? session.callID : nil
        if let hostCalls { return hostCalls.pastCalls(matching: query).filter { $0.id != liveID } }
        return library.calls.compactMap { call in
            guard call.id != liveID, let found = query.isEmpty ? "" : call.match(query) else { return nil }
            return PastCall(id: call.id, title: call.title, appName: call.appName, date: call.began, duration: call.duration,
                            snippet: found.isEmpty ? nil : found,
                            status: library.writing.contains(call.id) ? String(localized: "Writing the notes…") : call.final == nil ? String(localized: "Final notes not written") : nil)
        }
    }

    /// The host's calls, whenever they changed. A selected one that is gone gives its place to the next.
    public func show(_ calls: [HostCall]) {
        guard let hostCalls, calls != hostCalls.list else { return }
        let before = pastCalls.map(\.id), ids = Set(calls.map(\.id))
        let gone = Set(hostCalls.list.map(\.id)).subtracting(ids)
        hostCalls.list = calls
        hostCalls.contents = hostCalls.contents.filter { ids.contains($0.key) }
        letGo(of: gone, from: before)
    }

    /// Of what was selected, the rest stays so. With nothing left the next call in the list as it was takes the place, or the
    /// one before it, or else a new call.
    private func letGo(of gone: Set<UUID>, from list: [UUID]) {
        let gone = gone.subtracting([ongoing?.id].compactMap { $0 }), deleted = selected.intersection(gone)
        guard !deleted.isEmpty else { return }
        let left = selected.subtracting(gone), place = list.firstIndex(where: deleted.contains) ?? 0
        let next = list[place...].first { !gone.contains($0) } ?? list[..<place].last { !gone.contains($0) }
        selected = left.isEmpty ? Set([next].compactMap { $0 }) : left
    }

    func report(_ id: UUID) -> CallReport? {
        var report = savedReport(id)
        if let deleteProblem, id == selection { report?.problem = .other(deleteProblem) }
        return report
    }

    private func savedReport(_ id: UUID) -> CallReport? {
        // A call that just ended is the library's until the host has it.
        if var report = hostCalls?.report(id) {
            if id == session.callID, let error = session.error { report.problem = .other(error) }
            return report
        }
        guard let call = library.call(id) else { return nil }
        let state: CallReport.State = if library.writing.contains(id) { .writing }
            else if call.final != nil { .ready }
            else if let failure = library.failures[id] { .failed(Problem(failure, from: command)) }
            else { .notWritten }
        var report = CallReport(
            id: id, title: call.title, appName: call.appName, date: call.began, duration: call.duration, state: state,
            problem: id == session.callID ? session.error.map(Problem.other) : nil,
            summary: call.final?.summary ?? call.notes.summary, decisions: call.final?.decisions ?? call.notes.decisions,
            actionItems: (call.final?.actionItems ?? []).enumerated().map { index, item in
                // The same id every time, or the rows would be rebuilt on each change.
                BaruchUI.ActionItem(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(index >> 8 & 255), UInt8(index & 255))),
                                    task: item.task, owner: item.owner, due: item.due)
            },
            transcript: call.readable.map { .init(id: $0.id, side: $0.isMe ? .me : .them, time: $0.time, text: $0.text, speaker: $0.name) })
        report.lookups = (call.lookups ?? []).map { lookup in
            .init(id: lookup.id, query: lookup.query, place: lookup.isAboutCall == true ? .call : lookup.isFile == true ? .files : lookup.isWeb ? .web : .accounts, facts: lookup.facts.map { .init(text: $0.text, source: $0.source) })
        }
        report.files = call.files ?? []
        return report
    }

    func reportActions(_ id: UUID) -> CallReportActions {
        if let hostCalls, hostCalls.call(id) != nil { return hostActions(id, of: hostCalls) }
        return CallReportActions(
            copy: { [self] in library.call(id).map(Self.copy) },
            email: { [self] in if let url = library.call(id)?.email { NSWorkspace.shared.open(url) } },
            shared: { [self] in library.call(id)?.plainText ?? "" },
            exportMarkdown: { [self] in export(id) },
            retry: { [self] in Task { await library.writeNotes(for: id) } },
            delete: { [self] in askToDelete([id]) },
            rename: { [self] in library.rename(id, to: $0) },
            fix: { [self] in fix($0) })
    }

    private func hostActions(_ id: UUID, of calls: HostCalls) -> CallReportActions {
        var actions = CallReportActions(
            copy: {}, email: { calls.notes(id).flatMap { SavedCall.email(calls.report(id)?.title ?? "", $0.plain) }.map { _ = NSWorkspace.shared.open($0) } },
            shared: { calls.notes(id)?.plain ?? "" },
            exportMarkdown: { if let call = calls.call(id), let text = calls.markdown(id) { Self.export(text, as: SavedCall.fileName(calls.title(call), call.date)) } },
            retry: { calls.actions.writeNotes(id) },
            delete: { [self] in askToDelete([id]) }, rename: nil, fix: { [self] in fix($0) })
        actions.copyTab = { tab in
            switch tab {
            case .notes: if let notes = calls.notes(id) { Self.copy(notes.plain, html: notes.html) }
            case .transcript: Self.copy(calls.transcript(id))
            case .ask: Self.copy(calls.answers(id))
            }
        }
        actions.ask = { calls.actions.ask(id, $0) }
        actions.translate = { calls.actions.translate(id) }
        actions.regenerate = { calls.actions.writeNotes(id) }
        actions.showInFinder = { calls.actions.showInFinder(id) }
        actions.openFolder = { calls.actions.openFolder() }
        return actions
    }

    /// Never the call in progress.
    func askToDelete(_ ids: Set<UUID>) {
        func title(_ id: UUID) -> String? { hostCalls?.call(id)?.title ?? library.call(id)?.title }
        let ids = ids.filter { $0 != ongoing?.id && title($0) != nil }
        if let first = ids.first, let title = title(first) { deleting = (ids, title) }
    }

    /// What deleting so many calls does, for the question.
    func consequence(of count: Int) -> String {
        let trash = count > 1 ? String(localized: "Their transcripts and notes go to the Trash. To get them back, choose Put Back there.")
            : String(localized: "Its transcript and notes go to the Trash. To get them back, choose Put Back there.")
        guard let note = hostCalls?.deleteNote else { return trash }
        return trash + "\n\n" + (count > 1 ? note.several : note.one)
    }

    func delete(_ ids: Set<UUID>) {
        let before = pastCalls.map(\.id)
        // Also of a host's: a call that just ended is still here, its notes on their way.
        let (kept, why) = library.delete(ids)
        if let hostCalls {
            letGo(of: ids.filter { hostCalls.call($0) == nil }, from: before)  // The host won't say that these are gone.
            return hostCalls.actions.delete(before.filter(ids.contains) + ids.subtracting(before))
        }
        letGo(of: ids.subtracting(kept), from: before)
        if let why { couldNotDelete(kept, of: ids.count, why: why) }
    }

    /// Some of the `count` calls the user deleted are still there. They are selected, and the window says why.
    public func couldNotDelete(_ kept: Set<UUID>, of count: Int, why: String) {
        selected = kept
        deleteProblem = count == 1 ? String(localized: "The call couldn't be deleted: \(why)")
            : String(localized: "Not deleted: \(kept.count) of \(count) calls. \(why)")
    }

    private func export(_ id: UUID) {
        if let call = library.call(id) { Self.export(call.markdown, as: call.fileName) }
    }

    private static func export(_ text: String, as name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { NSAlert(error: error).runModal() }
        }
    }

    /// With formatting for apps that take it, such as Gmail and Docs, and plain for the rest.
    private static func copy(_ call: SavedCall) { copy(call.plainText, html: call.html) }

    private static func copy(_ text: String, html: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(html, forType: .html)
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Problems and setup

    func fix(_ problem: Problem) {
        switch problem {
        case .screenRecordingPermission: openPrivacySettings("Privacy_ScreenCapture")
        case .microphonePermission: openPrivacySettings("Privacy_Microphone")
        default:
            session.retryNotes()
            Task { await checkAccount() }
        }
    }

    private func openPrivacySettings(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") { NSWorkspace.shared.open(url) }
    }

    var hebrewActions: HebrewSetupView.Actions { modelActions(.hebrew) }
    var hindiActions: HebrewSetupView.Actions { modelActions(.hindi) }

    private func modelSetup(_ language: CallLanguage) -> HebrewSetup { language == .hindi ? hindi : hebrew }

    private func changeSetup(_ language: CallLanguage, _ change: (inout HebrewSetup) -> Void) {
        if language == .hindi { change(&hindi) } else { change(&hebrew) }
    }

    private func modelActions(_ language: CallLanguage) -> HebrewSetupView.Actions {
        .init(download: { [self] in downloadModel(language) },
              cancelDownload: { [self] in
                  downloads[language]?.cancel()
                  changeSetup(language) { $0.download = .notStarted }
              },
              checkWhisper: { [self] in
                  changeSetup(language) { setup in
                      setup.hasWhisper = WhisperModel.hasWhisper
                      // A model the user put in place by hand.
                      if WhisperModel.for(language)?.isDownloaded == true { setup.download = .done }
                  }
              },
              close: { [self] in
                  if language == .hindi {
                      showsHindiSetup = false
                  } else {
                      defaults.set(true, forKey: Key.setupDone)
                      showsHebrewSetup = false
                  }
              })
    }

    /// Belongs to the app, not the sheet, so it carries on when the sheet closes.
    private func downloadModel(_ language: CallLanguage) {
        guard let model = WhisperModel.for(language) else { return }
        changeSetup(language) { $0.download = .running(0) }
        downloads[language] = Task {
            do {
                try await model.download { progress in
                    Task { @MainActor in
                        if case .running = self.modelSetup(language).download { self.changeSetup(language) { $0.download = .running(progress) } }
                    }
                }
                changeSetup(language) { $0.download = .done }
                await model.warmUp()
            } catch { if !Task.isCancelled { changeSetup(language) { $0.download = .failed(error.localizedDescription) } } }
        }
    }
}

extension Problem {
    /// The banners for a command say how to install or log in to it. The host's assistant has none of that.
    init(_ error: ClaudeError, from command: ClaudeCLI.Provider?) {
        self = switch error {
        case .notInstalled: .claudeNotInstalled
        case .notLoggedIn: .claudeNotLoggedIn
        case .usageLimit(let resets): .usageLimit(resets: resets)
        case .unavailable(let reason): .transcriptOnly(reason)
        default: .other(error.localizedDescription)
        }
    }
}

extension LookupPlaces {
    init(_ kinds: Set<LookupKind>) { self.init(accounts: kinds.contains(.accounts), web: kinds.contains(.web)) }
}

extension LookedUp {
    init(_ lookup: Lookup, from command: ClaudeCLI.Provider?) {
        let state: State = switch lookup.state {
        case .looking: .looking
        case .found: .found
        case .nothing: .nothing
        // Its own time limit is short, so this says little about the connection.
        case .failed(.timedOut): .failed(String(localized: "That took too long."))
        case .failed(let error): .failed(error.message(for: command))
        }
        self.init(id: lookup.id, query: lookup.query, place: lookup.isAboutCall ? .call : lookup.kind == .web ? .web : lookup.kind == .files ? .files : .accounts, state: state,
                  facts: lookup.facts.map { .init(text: $0.text, source: $0.source) })
    }
}

extension SuggestedAnswer {
    init(_ answer: Answer, from command: ClaudeCLI.Provider?) {
        let state: State = switch answer.state {
        case .writing: ["", "-"].contains(answer.text) ? .thinking : .streaming
        case .done: .done
        case .failed(let error): .failed(error.message(for: command))
        }
        self.init(id: answer.id, question: answer.question, text: answer.text, state: state,
                  hints: answer.hints.map { Hint($0.text, isCovered: $0.isCovered) }, isSpent: answer.repliedAt != nil)
    }
}

extension HebrewSetup {
    /// As the model of this language is on this Mac now.
    init(_ language: CallLanguage) {
        let model = WhisperModel.for(language) ?? .hebrew
        self.init(hasWhisper: WhisperModel.hasWhisper, download: model.isDownloaded ? .done : .notStarted,
                  language: language == .hindi ? .hindi : .hebrew, canDownload: model.canDownload,
                  modelPath: model.fileURL.path, gigabytes: model.gigabytes)
    }
}
