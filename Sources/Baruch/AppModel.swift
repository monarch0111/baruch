import AppKit
import AVFoundation
import BaruchCore
import BaruchNotes
import BaruchUI
import CoreGraphics
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// What the windows show: the call in progress, the saved ones, and everything set up before a call.
@MainActor @Observable
final class AppModel {
    let session: CallSession
    let library: CallLibrary

    var setup: CallSetup { didSet { remember() } }
    /// The call on screen: a saved one, the one in progress, or nil for a new one.
    var selection: UUID?
    var search = ""
    var deleting: SavedCall?
    var showsHebrewSetup = false

    private(set) var account = BaruchUI.ClaudeAccount.checking
    private(set) var permissionProblems: [Problem] = []
    private(set) var hebrew = HebrewSetup(hasWhisper: HebrewModel.hasWhisper, download: HebrewModel.isDownloaded ? .done : .notStarted)
    /// Why the last call left nothing behind.
    private var notice: String?
    private(set) var panelVisible = false
    private var panelOnTop = UserDefaults.standard.bool(forKey: Key.panelOnTop) {
        didSet {
            defaults.set(panelOnTop, forKey: Key.panelOnTop)
            panel?.staysOnTop = panelOnTop
        }
    }
    @ObservationIgnored private var panel: SidePanel?
    /// Set by the main window, since only a view can open it.
    @ObservationIgnored var openMainWindow: () -> Void = {}
    @ObservationIgnored private var download: Task<Void, Never>?

    private enum Key {
        static let app = "meetingApp", language = "language", userName = "userName", setupDone = "setupDone", panelOnTop = "panelOnTop"
    }
    private var defaults: UserDefaults { .standard }

    init(session: CallSession, library: CallLibrary) {
        (self.session, self.library) = (session, library)
        let defaults = UserDefaults.standard
        setup = CallSetup(appID: defaults.string(forKey: Key.app), language: defaults.string(forKey: Key.language) == "hebrew" ? .hebrew : .english,
                          userName: defaults.string(forKey: Key.userName) ?? NSFullUserName())
        session.onEnd = { [weak self] in self?.callEnded() }
    }

    private func remember() {
        defaults.set(setup.appID, forKey: Key.app)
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

    /// The login is only ever shown on screen.
    private func checkAccount() async {
        do {
            let found = try await ClaudeCLI.find().account()
            account = found.isLoggedIn
                ? .signedIn(name: found.email ?? found.organization ?? "Logged in", detail: found.plan?.capitalized) : .notLoggedIn
        } catch ClaudeError.notInstalled {
            account = .notInstalled
        } catch {
            account = .signedIn(name: "Couldn't check the login", detail: nil)
        }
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
        }, account: account, problems: problems, hebrewModelReady: hebrew.hasWhisper && hebrew.download == .done, isStarting: session.state == .preparing)
    }

    func start() async {
        guard session.state == .idle, let appID = setup.appID else { return }
        notice = nil
        session.appID = appID
        session.language = setup.language == .hebrew ? .hebrew : .english
        session.userName = setup.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        session.participants = Self.names(in: setup.participants)
        session.background = setup.background.trimmingCharacters(in: .whitespacesAndNewlines)
        await session.start()
        guard session.state == .listening, let id = session.callID else { return await refresh() }
        selection = id
        // The next call is about something else.
        setup.participants = ""
        setup.background = ""
        stepAside()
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
            title: title, language: session.language == .hebrew ? .hebrew : .english, status: status, clock: clock,
            answers: notes?.answers.map(SuggestedAnswer.init) ?? [], answersAutomatically: session.answersAutomatically,
            notes: notes.map { .init(followUps: $0.notes.followUps, summary: $0.notes.summary, decisions: $0.notes.decisions) } ?? .init(),
            notesUpdatedAt: session.notesUpdatedAt, isUpdatingNotes: notes?.isUpdatingNotes ?? false, hasClaude: notes != nil,
            transcript: session.lines.map { .init(id: $0.id, side: $0.speaker == .me ? .me : .them, time: $0.time, text: $0.text, isFinal: $0.isFinal) },
            problems: problems)
    }

    var levels: AudioLevels { AudioLevels(me: session.level[.me] ?? 0, them: session.level[.them] ?? 0) }

    func liveActions(inPanel: Bool) -> LiveCallActions {
        let hide: @MainActor () -> Void = { [self] in hidePanel() }
        let float: @MainActor () -> Void = { [self] in stepAside() }
        let openMain: @MainActor () -> Void = { [self] in
            selection = session.callID
            hidePanel()
            openMainWindow()
            NSApp.activate()
        }
        return LiveCallActions(
            stop: { [self] in
                Task {
                    if inPanel { NSApp.activate() }
                    await session.stop()
                }
            },
            answerNow: { [self] in session.notes?.answerNow() },
            updateNotes: { [self] in Task { await session.notes?.updateNotes() } },
            answerAutomatically: { [self] in session.answersAutomatically = $0 },
            copy: { Self.copy($0) },
            fix: { [self] in fix($0) },
            hide: inPanel ? hide : nil,
            float: inPanel ? nil : float,
            openMain: inPanel ? openMain : nil,
            staysOnTop: inPanel ? Binding { [self] in panelOnTop } set: { [self] in panelOnTop = $0 } : nil)
    }

    /// Leaves the screen to the meeting: the main window goes away and the side panel takes over.
    func stepAside() {
        showPanel()
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.orderOut(nil)
    }

    func showPanel() {
        if panel == nil { panel = SidePanel(LiveContent(model: self, inPanel: true)) }
        panel?.staysOnTop = panelOnTop
        panel?.show()
        panelVisible = true
    }

    private func hidePanel() {
        panel?.hide()
        panelVisible = false
    }

    private func callEnded() {
        if panelVisible {
            hidePanel()
            selection = session.callID
            openMainWindow()
        }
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
            transcript: call.transcript.map { .init(id: $0.id, side: $0.isMe ? .me : .them, time: $0.time, text: $0.text) })
    }

    func reportActions(_ id: UUID) -> CallReportActions {
        CallReportActions(
            copyMarkdown: { [self] in library.call(id).map { Self.copy($0.markdown) } },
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
    init(_ answer: Answer) {
        let state: State = switch answer.state {
        case .writing: answer.text.isEmpty ? .thinking : .streaming
        case .done: .done
        case .failed(let error): .failed(error.localizedDescription)
        }
        self.init(id: answer.id, question: answer.question, text: answer.text, state: state)
    }
}
