import AppKit
import AVFoundation
import BaruchCore
import BaruchNotes
import BaruchUI
import CoreGraphics
import Observation
import UniformTypeIdentifiers

/// What the windows show: the call in progress, the saved ones, and everything set up before a call.
@MainActor @Observable
final class AppModel {
    let session: CallSession
    let library: CallLibrary

    var setup: CallSetup {
        didSet {
            remember()
            if setup.provider != oldValue.provider {
                defaults.set(setup.provider.rawValue, forKey: "provider")
                account = .checking
                Task { await checkAccount() }
            }
        }
    }
    /// The call on screen: a saved one, the one in progress, or nil for a new one.
    var selection: UUID?
    var search = ""
    var deleting: SavedCall?
    var showsHebrewSetup = false

    private(set) var account = BaruchUI.ClaudeAccount.checking
    private(set) var permissionProblems: [Problem] = []
    private(set) var hebrew = HebrewSetup(hasWhisper: HebrewModel.hasWhisper, download: HebrewModel.isDownloaded ? .done : .notStarted)
    /// The app that seems to have the call, kept up to date by `watchApps`.
    private(set) var automaticApp: AutomaticApp?
    /// The user pressed Start before there was a call.
    private(set) var isWaiting = false
    /// Apps that use sound but can't be recorded, so the list isn't read again for them every time.
    @ObservationIgnored private var unlisted: Set<String> = []
    /// Why the last call left nothing behind.
    private var notice: String?
    @ObservationIgnored private var download: Task<Void, Never>?

    private enum Key {
        static let app = "meetingApp", language = "language", userName = "userName", setupDone = "setupDone"
    }
    private var defaults: UserDefaults { .standard }

    init(session: CallSession, library: CallLibrary) {
        (self.session, self.library) = (session, library)
        let defaults = UserDefaults.standard
        setup = CallSetup(language: defaults.string(forKey: Key.language).flatMap(LanguageSetting.init) ?? .automatic,
                          userName: defaults.string(forKey: Key.userName) ?? NSFullUserName())
        setup.provider = defaults.string(forKey: "provider").flatMap(AssistantProvider.init)
            ?? (defaults.bool(forKey: "useCodex") ? .codex : .claude)
        session.onEnd = { [weak self] in self?.callEnded() }
    }

    private func remember() {
        defaults.set(setup.language.rawValue, forKey: Key.language)
        defaults.set(setup.userName, forKey: Key.userName)
    }

    func open() async {
        showsHebrewSetup = !defaults.bool(forKey: Key.setupDone)
        await library.load()
    }

    // MARK: Before a call

    /// Looks again at everything that can change outside the app. Without permission, listing the apps makes macOS ask for it,
    /// so `mayAsk` is false when nobody clicked anything; closing that question would otherwise bring it right back.
    func refresh(mayAsk: Bool = true) async {
        hebrew.hasWhisper = HebrewModel.hasWhisper
        if mayAsk || CGPreflightScreenCaptureAccess() { await session.refreshApps() }
        permissionProblems = []
        if !CGPreflightScreenCaptureAccess() { permissionProblems.append(.screenRecordingPermission) }
        if [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) { permissionProblems.append(.microphonePermission) }
        await checkAccount()
    }

    /// Runs while the choice of app is on screen.
    func watchApps() async {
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
    var appOnCall: MeetingApp? {
        guard let automaticApp, automaticApp.reason == .microphone else { return nil }
        return preCall.apps.first { $0.id == automaticApp.id }
    }

    /// The login is only ever shown on screen.
    private func checkAccount() async {
        let provider = setup.provider
        let result: BaruchUI.ClaudeAccount
        do {
            let found = try await library.findClaude().account()
            result = found.isLoggedIn
                ? .signedIn(name: found.email ?? found.organization ?? "Logged in", detail: found.plan?.capitalized) : .notLoggedIn
        } catch ClaudeError.notInstalled {
            result = .notInstalled
        } catch {
            result = .notLoggedIn
        }
        if provider == setup.provider { account = result }
    }

    var preCall: PreCall {
        var problems = permissionProblems
        if account == .notInstalled { problems.append(.claudeNotInstalled) }
        if account == .notLoggedIn { problems.append(.claudeNotLoggedIn) }
        // With the permission missing, the list fails too and the banner above already says why.
        if !permissionProblems.contains(.screenRecordingPermission), let error = session.appListError { problems.append(.other(error)) }
        if session.callID == nil, let error = session.error { problems.append(.other(error)) }
        if let notice { problems.append(.other(notice)) }
        if let problem = library.problem { problems.append(.other(problem)) }
        return PreCall(apps: session.apps.map { app in
            MeetingApp(id: app.bundleIdentifier, name: app.applicationName,
                       icon: NSRunningApplication(processIdentifier: app.processID)?.icon)
        }, automaticApp: automaticApp, account: account, problems: problems, hebrewModelReady: hebrew.hasWhisper && hebrew.download == .done, offersAutomaticLanguage: true, isStarting: session.state == .preparing, isWaiting: isWaiting)
    }

    func start() async {
        guard session.state == .idle else { return }
        if isWaiting {  // The same button cancels.
            isWaiting = false
            return
        }
        guard let appID = setup.appID ?? automaticApp?.id else { return await startWithCall() }
        notice = nil
        session.appID = appID
        session.languageChoice = LanguageChoice(rawValue: setup.language.rawValue) ?? .automatic
        session.userName = setup.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        session.participants = Self.names(in: setup.participants)
        session.background = setup.background.trimmingCharacters(in: .whitespacesAndNewlines)
        await session.start()
        guard session.state == .listening, let id = session.callID else { return await refresh() }
        selection = id
        defaults.set(appID, forKey: Key.app)
        // The next call is about something else, maybe in another app.
        setup.appID = nil
        setup.participants = ""
        setup.background = ""
    }

    /// Waits for an app to be on a call, then starts. Goes on when the window is closed.
    private func startWithCall() async {
        isWaiting = true
        var heard: AutomaticApp?
        while isWaiting, session.state == .idle {
            await findApp()
            // A single sound may be a notification, so that has to last until the next look.
            let isCall = setup.appID != nil || automaticApp?.reason == .microphone || automaticApp != nil && automaticApp == heard
            if isWaiting, isCall {
                isWaiting = false
                return await start()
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

    private var title: String { library.call(session.callID)?.title ?? (session.participants.isEmpty ? session.appName : "Call with \(session.participants.formatted())") }
    private var clock: CallClock { CallClock(runningSince: session.began) }

    var ongoing: OngoingCall? {
        guard isLive, let id = session.callID else { return nil }
        return OngoingCall(id: id, title: title, status: status, clock: clock)
    }

    var liveCall: LiveCall? {
        guard isLive else { return nil }
        var problems: [Problem] = []
        if session.silenceWarning != nil { problems.append(.noSound(session.appName)) }
        if let error = session.error { problems.append(.other(error)) }
        if let error = session.notesError { problems.append(Problem(error)) }
        if let problem = library.problem { problems.append(.other(problem)) }
        let notes = session.notes
        return LiveCall(
            title: title, language: LanguageSetting(rawValue: session.languageChoice.rawValue) ?? .automatic,
            detectedLanguage: session.language == .hebrew ? .hebrew : .english, status: status, clock: clock,
            answers: notes?.answers.map { SuggestedAnswer($0, provider: .init(rawValue: setup.provider.rawValue) ?? .claude) } ?? [], currentAnswerID: notes?.currentAnswerID, answersAutomatically: session.answersAutomatically,
            notes: notes.map { .init(followUps: $0.notes.followUps, summary: $0.notes.summary, decisions: $0.notes.decisions) } ?? .init(),
            notesUpdatedAt: session.notesUpdatedAt, isUpdatingNotes: notes?.isUpdatingNotes ?? false, hasClaude: notes != nil,
            transcript: { let names = session.speakerNames
                return session.lines.map { .init(id: $0.id, side: $0.speaker == .me ? .me : .them, time: $0.time, text: $0.text,
                                                 isFinal: $0.isFinal, speaker: names[$0.id]) } }(),
            problems: problems, endsAt: session.endsAt,
            catchingUp: CatchingUp(sound: session.backlog.sound, timeLeft: session.backlog.timeLeft, isOver: session.state == .stopping))
    }

    var levels: AudioLevels { AudioLevels(me: session.level[.me] ?? 0, them: session.level[.them] ?? 0) }

    var liveActions: LiveCallActions {
        LiveCallActions(
            stop: { [self] in Task { await session.stop() } },
            answerNow: { [self] in session.notes?.answerNow() },
            updateNotes: { [self] in Task { await session.notes?.updateNotes() } },
            answerAutomatically: { [self] in session.answersAutomatically = $0 },
            copy: { Self.copy($0) },
            fix: { [self] in fix($0) },
            keepListening: { [self] in session.keepListening() })
    }

    private func callEnded() {
        guard library.call(session.callID) == nil else { return }
        notice = [session.error, "Nothing was said, so there is nothing to keep from this call."].compactMap { $0 }.joined(separator: " ")
        if selection == session.callID { selection = nil }
    }

    // MARK: Saved calls

    /// Every saved call that matches the search, newest first, without the one in progress.
    var pastCalls: [PastCall] { pastCalls(matching: search) }

    func pastCalls(matching search: String) -> [PastCall] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveID = isLive ? session.callID : nil
        return library.calls.compactMap { call in
            guard call.id != liveID, let found = query.isEmpty ? "" : call.match(query) else { return nil }
            return PastCall(id: call.id, title: call.title, appName: call.appName, date: call.began, duration: call.duration,
                            snippet: found.isEmpty ? nil : found,
                            status: library.writing.contains(call.id) ? "Writing the notes…" : call.final == nil ? "Final notes not written" : nil)
        }
    }

    func report(_ id: UUID) -> CallReport? {
        guard let call = library.call(id) else { return nil }
        let state: CallReport.State = if library.writing.contains(id) { .writing }
            else if call.final != nil { .ready }
            else if let failure = library.failures[id] { .failed(Problem(failure)) }
            else { .notWritten }
        return CallReport(
            id: id, title: call.title, appName: call.appName, date: call.began, duration: call.duration, state: state,
            problem: id == session.callID ? session.error.map(Problem.other) : nil,
            summary: call.final?.summary ?? call.notes.summary, decisions: call.final?.decisions ?? call.notes.decisions,
            actionItems: (call.final?.actionItems ?? []).enumerated().map { index, item in
                // The same id every time, or the rows would be rebuilt on each change.
                BaruchUI.ActionItem(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(index >> 8 & 255), UInt8(index & 255))),
                                    task: item.task, owner: item.owner, due: item.due)
            },
            transcript: call.readable.map { .init(id: $0.id, side: $0.isMe ? .me : .them, time: $0.time, text: $0.text, speaker: $0.name) })
    }

    func reportActions(_ id: UUID) -> CallReportActions {
        CallReportActions(
            copy: { [self] in library.call(id).map(Self.copy) },
            email: { [self] in if let url = library.call(id)?.email { NSWorkspace.shared.open(url) } },
            shared: { [self] in library.call(id)?.plainText ?? "" },
            exportMarkdown: { [self] in export(id) },
            retry: { [self] in Task { await library.writeNotes(for: id) } },
            delete: { [self] in deleting = library.call(id) },
            rename: { [self] in library.rename(id, to: $0) },
            fix: { [self] in fix($0) })
    }

    func delete(_ call: SavedCall) {
        library.delete(call.id)
        if selection == call.id, library.call(call.id) == nil { selection = nil }
    }

    private func export(_ id: UUID) {
        guard let call = library.call(id) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = call.fileName
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try call.markdown.write(to: url, atomically: true, encoding: .utf8) } catch { NSAlert(error: error).runModal() }
        }
    }

    /// With formatting for apps that take it, such as Gmail and Docs, and plain for the rest.
    private static func copy(_ call: SavedCall) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(call.html, forType: .html)
        NSPasteboard.general.setString(call.plainText, forType: .string)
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

    var hebrewActions: HebrewSetupView.Actions {
        .init(download: { [self] in downloadHebrew() },
              cancelDownload: { [self] in
                  download?.cancel()
                  hebrew.download = .notStarted
              },
              checkWhisper: { [self] in hebrew.hasWhisper = HebrewModel.hasWhisper },
              close: { [self] in
                  defaults.set(true, forKey: Key.setupDone)
                  showsHebrewSetup = false
              })
    }

    /// Belongs to the app, not the sheet, so it carries on when the sheet closes.
    private func downloadHebrew() {
        hebrew.download = .running(0)
        download = Task {
            do {
                try await HebrewModel.download { progress in
                    Task { @MainActor in if case .running = self.hebrew.download { self.hebrew.download = .running(progress) } }
                }
                hebrew.download = .done
            } catch { if !Task.isCancelled { hebrew.download = .failed(error.localizedDescription) } }
        }
    }
}

extension Problem {
    init(_ error: ClaudeError) {
        self = switch error {
        case .notInstalled: .claudeNotInstalled
        case .notLoggedIn: .claudeNotLoggedIn
        case .usageLimit(let resets): .usageLimit(resets: resets)
        default: .other(error.localizedDescription)
        }
    }
}

extension SuggestedAnswer {
    init(_ answer: Answer, provider: ClaudeCLI.Provider) {
        let state: State = switch answer.state {
        case .writing: ["", "-"].contains(answer.text) ? .thinking : .streaming
        case .done: .done
        case .failed(let error): .failed(error.message(for: provider))
        }
        self.init(id: answer.id, question: answer.question, text: answer.text, state: state,
                  hints: answer.hints.map { Hint($0.text, isCovered: $0.isCovered) }, isSpent: answer.repliedAt != nil)
    }
}
