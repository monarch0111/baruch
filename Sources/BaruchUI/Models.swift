import AppKit
import Foundation

// Plain values the app fills in. Nothing here knows about audio, the CLI or storage.

public enum Side: Sendable { case me, them }

public enum SpokenLanguage: String, CaseIterable, Identifiable, Sendable {
    case english, hebrew, hindi
    public var id: Self { self }
    public var label: String {
        switch self {
        case .english: String(localized: "English")
        case .hebrew: String(localized: "Hebrew")
        case .hindi: String(localized: "Hindi")
        }
    }
}

public enum LanguageSetting: String, CaseIterable, Identifiable, Sendable {
    /// `automatic` tells English from Hebrew, `automaticHindi` English from Hindi.
    case automatic, english, hebrew, german, french, spanish, russian, portuguese, japanese, korean, chinese, simplifiedChinese, italian, hindi
    case automaticHindi
    /// What Baruch itself offers. A host may offer others (`HostSettings.languages`).
    public static let own: [LanguageSetting] = [.automatic, .english, .hebrew, .automaticHindi, .hindi]
    public var id: Self { self }
    public var label: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .automaticHindi: String(localized: "Automatic (English, Hindi)")
        case .english: String(localized: "English")
        case .hebrew: String(localized: "Hebrew")
        case .hindi: String(localized: "Hindi")
        case .german: Self.name("de")
        case .french: Self.name("fr")
        case .spanish: Self.name("es")
        case .russian: Self.name("ru")
        case .portuguese: Self.name("pt")
        case .japanese: Self.name("ja")
        case .korean: Self.name("ko")
        case .chinese: Self.name("zh-Hant")
        case .simplifiedChinese: Self.name("zh-Hans")
        case .italian: Self.name("it")
        }
    }

    /// Whether Baruch works out the language itself.
    public var isAutomatic: Bool { self == .automatic || self == .automaticHindi }

    /// The language whose Whisper model would improve this choice, if it has one.
    public var modelLanguage: SpokenLanguage? {
        switch self {
        case .hebrew: .hebrew
        case .hindi, .automaticHindi: .hindi
        default: nil
        }
    }

    /// In the interface's language, as macOS says it.
    private static func name(_ code: String) -> String {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let name = locale.localizedString(forIdentifier: code) ?? code
        return name.prefix(1).capitalized(with: locale) + name.dropFirst()
    }
}

public struct TranscriptLine: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var side: Side
    public var time: Date
    public var text: String
    /// False while the words may still change.
    public var isFinal: Bool
    /// What the line was transcribed as, if known. Only helps place short lines such as "OK"; the text decides the rest.
    public var language: SpokenLanguage?
    /// Who said it, when Baruch could tell: a name, or "Speaker 2". On the user's side only for someone else in the room.
    public var speaker: String?

    public init(id: UUID = UUID(), side: Side, time: Date, text: String, isFinal: Bool = true, language: SpokenLanguage? = nil,
                speaker: String? = nil) {
        (self.id, self.side, self.time, self.text, self.isFinal, self.language) = (id, side, time, text, isFinal, language)
        self.speaker = speaker
    }

    /// What the line is shown under.
    public var label: String {
        guard let speaker else { return side.label }
        return side == .me ? String(localized: "\(speaker) (in the room)") : speaker
    }
}

// MARK: Problems

public enum Problem: Hashable, Sendable {
    case microphonePermission
    case screenRecordingPermission
    case claudeNotInstalled
    case claudeNotLoggedIn
    /// Transcription carries on; notes and answers wait.
    case usageLimit(resets: Date?)
    /// The AI doesn't help during calls, so there is only a transcript until the call ends. Why, as a sentence.
    case transcriptOnly(String)
    /// The meeting app has been silent since the call began, which usually means it's muted there.
    case noSound(String)
    /// In a call that hears nothing else.
    case noMicrophone
    case other(String)
}

public enum ClaudeAccount: Equatable, Sendable {
    case checking
    /// `name` is whatever identifies the login, usually an email; `detail` the plan or organization.
    case signedIn(name: String, detail: String?)
    case notInstalled
    case notLoggedIn
    /// Set up, but no help during a call. Why, as a sentence.
    case unavailable(String)
}

/// Why a call hears only the microphone.
public enum MicrophoneOnly: Sendable {
    /// The user picked it, for people in one room.
    case chosen
    /// macOS doesn't let the app record other apps' sound, so there was nothing else to pick.
    case noPermission
}

// MARK: Before a call

public struct MeetingApp: Identifiable, Equatable {
    public struct Window: Identifiable, Equatable, Sendable {
        public var id: String
        public var title: String
        public init(id: String, title: String) { (self.id, self.title) = (id, title) }
    }

    public var id: String
    public var name: String
    public var icon: NSImage?
    public var windows: [Window]

    public init(id: String, name: String, icon: NSImage? = nil, windows: [Window] = []) {
        (self.id, self.name, self.icon, self.windows) = (id, name, icon, windows)
    }
}

/// The app Baruch picks when the user doesn't.
public struct AutomaticApp: Equatable, Sendable {
    public enum Reason: Sendable { case microphone, sound, lastTime }
    public var id: MeetingApp.ID
    public var reason: Reason
    public init(id: String, reason: Reason) { (self.id, self.reason) = (id, reason) }
}

public enum AssistantProvider: String, CaseIterable, Identifiable, Sendable {
    /// The host's own, only offered when `Brand.current.assistantName` is set.
    case host
    case claude, codex, agy, copilot
    public var id: Self { self }
    public var label: String {
        switch self {
        case .host: Brand.current.assistantName ?? Brand.current.name
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        case .agy: "Antigravity CLI"
        case .copilot: "GitHub Copilot CLI"
        }
    }

    /// What the user can pick from. The first is the default.
    public static var available: [AssistantProvider] { Brand.current.assistantName == nil ? [.claude, .codex, .agy, .copilot] : allCases }

    /// The stored choice, if it is still offered. `useCodex` is how it was stored before there were three.
    public static func picked(stored: String?, useCodex: Bool) -> AssistantProvider {
        let choice = stored.flatMap(AssistantProvider.init) ?? (useCodex ? .codex : nil)
        return choice.flatMap { available.contains($0) ? $0 : nil } ?? available[0]
    }
}

/// What the user picks before a call.
public struct CallSetup: Equatable, Sendable {
    public var provider = AssistantProvider.available[0]
    /// Nil leaves it to Baruch.
    public var appID: MeetingApp.ID?
    /// Hears the microphone and no app, whatever `appID` is. Baruch never picks this by itself.
    public var microphoneOnly: Bool
    /// Nil follows the app's front window.
    public var windowID: MeetingApp.Window.ID?
    public var language: LanguageSetting
    /// Helps tell questions for the user from questions for someone else.
    public var userName: String
    /// As typed: names separated by commas.
    public var participants: String
    public var background: String
    /// Whether Baruch may look things up during the call, and also on the web. The user can change both during it.
    public var looksThingsUp = true, searchesWeb = true

    public init(appID: String? = nil, microphoneOnly: Bool = false, windowID: String? = nil, language: LanguageSetting = .english, userName: String = "",
                participants: String = "", background: String = "") {
        (self.appID, self.microphoneOnly, self.windowID, self.language) = (appID, microphoneOnly, windowID, language)
        (self.userName, self.participants, self.background) = (userName, participants, background)
    }
}

public struct PreCall: Equatable {
    public var apps: [MeetingApp]
    /// Used unless the user picks another app.
    public var automaticApp: AutomaticApp?
    public var account: ClaudeAccount
    public var problems: [Problem]
    public var hebrewModelReady: Bool
    public var hindiModelReady = true
    /// Whether Baruch can work out the language itself. The choice is hidden until it can.
    public var languages: [LanguageSetting]
    public var isStarting: Bool
    /// The user pressed Start before there was a call, so Baruch starts when one begins.
    public var isWaiting: Bool
    /// What the picked assistant can look up during a call. Empty hides the choice.
    public var lookupPlaces = LookupPlaces()
    public var files: [AttachedFile] = []
    /// What became of the paths in the background notes.
    public var typedFiles: [TypedFile] = []

    public init(apps: [MeetingApp] = [], automaticApp: AutomaticApp? = nil, account: ClaudeAccount = .checking,
                problems: [Problem] = [], hebrewModelReady: Bool = true, languages: [LanguageSetting] = [.english, .hebrew], isStarting: Bool = false, isWaiting: Bool = false) {
        self.apps = apps
        self.automaticApp = automaticApp
        self.account = account
        self.problems = problems
        self.hebrewModelReady = hebrewModelReady
        self.languages = languages
        self.isStarting = isStarting
        self.isWaiting = isWaiting
    }
}

// MARK: During a call

public enum CallStatus: Sendable { case preparing, listening, paused, finishing }

/// Elapsed time that the views tick themselves.
public struct CallClock: Equatable, Sendable {
    public var accumulated: TimeInterval
    /// Nil while paused.
    public var runningSince: Date?

    public init(accumulated: TimeInterval = 0, runningSince: Date? = nil) {
        (self.accumulated, self.runningSince) = (accumulated, runningSince)
    }

    public func elapsed(at now: Date = Date()) -> TimeInterval {
        accumulated + (runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }
}

public struct SuggestedAnswer: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case thinking, streaming, done
        /// Claude had nothing to base an answer on; `text` says what is missing.
        case notSure
        case failed(String)
    }

    public var id: UUID
    /// Nil when the user asked for an answer without a detected question.
    public var question: String?
    public var text: String
    public var state: State
    /// For a big question, points to raise in order. They replace `text`.
    public var hints: [Hint]
    /// The user has already replied, so the answer can step back.
    public var isSpent: Bool

    public struct Hint: Equatable, Sendable {
        public var text: String
        public var isCovered: Bool
        public init(_ text: String, isCovered: Bool = false) { (self.text, self.isCovered) = (text, isCovered) }
    }

    public init(id: UUID = UUID(), question: String?, text: String = "", state: State = .thinking, hints: [Hint] = [], isSpent: Bool = false) {
        (self.id, self.question, self.text, self.state, self.hints, self.isSpent) = (id, question, text, state, hints, isSpent)
    }
}

public struct LiveNotes: Equatable, Sendable {
    /// The panel shows the first three.
    public var followUps: [String]
    public var summary: String
    public var decisions: [String]

    public init(followUps: [String] = [], summary: String = "", decisions: [String] = []) {
        (self.followUps, self.summary, self.decisions) = (followUps, summary, decisions)
    }

    var isEmpty: Bool { followUps.isEmpty && summary.isEmpty && decisions.isEmpty }
}

/// A window or display the user may be presenting.
public struct ShareSource: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case window, display }
    public var id: String
    public var name: String
    public var kind: Kind
    public init(id: String, name: String, kind: Kind) { (self.id, self.name, self.kind) = (id, name, kind) }
}

/// The transcript is behind the talk. Rounded, so the screen doesn't change every second.
public struct CatchingUp: Equatable, Sendable {
    public let title: String
    public let detail: String

    /// Nil when it isn't worth mentioning. Both times in seconds.
    public init?(sound: Double, timeLeft: Double, isOver: Bool) {
        if isOver {
            guard timeLeft > 5 else { return nil }
            title = String(localized: "Writing down the rest of the call")
            let name = Brand.current.name
            detail = if let minutes = Self.minutes(timeLeft) { String(localized: "About \(minutes) min left. Keep \(name) open.") }
                else { String(localized: "Less than a minute left. Keep \(name) open.") }
        } else {
            guard sound > 45 else { return nil }
            title = String(localized: "This Mac can't keep up")
            detail = if let minutes = Self.minutes(sound) { String(localized: "The text is about \(minutes) min behind. Nothing is lost.") }
                else { String(localized: "The text is less than a minute behind. Nothing is lost.") }
        }
    }

    public static func duration(_ seconds: Double) -> String {
        minutes(seconds).map { String(localized: "about \($0) min") } ?? String(localized: "less than a minute")
    }

    /// Nil under a minute.
    private static func minutes(_ seconds: Double) -> Int? { seconds < 60 ? nil : Int((seconds / 60).rounded()) }
}

/// Something found for the user during a call, or being looked for. Nobody on the call said it.
public struct LookedUp: Identifiable, Equatable, Sendable {
    public struct Fact: Equatable, Sendable {
        /// Where it was read, in words. Never a link: it may come from a stranger's message or page.
        public var text, source: String
        public init(text: String, source: String) { (self.text, self.source) = (text, source) }
    }
    public enum State: Equatable, Sendable { case looking, found, nothing, failed(String) }
    /// `call` is what Baruch found by itself about the call as a whole, in more than one place.
    public enum Place: Sendable { case accounts, web, files, call }

    public var id: UUID
    /// Empty until it is known what to look for.
    public var query: String
    public var place: Place
    public var state: State
    public var facts: [Fact]

    public init(id: UUID = UUID(), query: String = "", place: Place = .accounts, state: State = .found, facts: [Fact] = []) {
        (self.id, self.query, self.place, self.state, self.facts) = (id, query, place, state, facts)
    }
}

/// A file the user gave for a call.
public struct AttachedFile: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case reading
        /// `note` says what is missing from it, if anything.
        case ready(note: String?)
        case failed(String)
    }
    public let id: UUID
    public var name: String
    public var state: State

    public init(id: UUID = UUID(), name: String, state: State = .ready(note: nil)) { (self.id, self.name, self.state) = (id, name, state) }
}

/// A path the user wrote in the notes before a call, once it was looked at.
public struct TypedFile: Equatable, Sendable {
    public var name: String
    /// Nil if the file was added.
    public var problem: String?
    public init(name: String, problem: String? = nil) { (self.name, self.problem) = (name, problem) }
}

/// Where the assistant can look things up during a call.
public struct LookupPlaces: Equatable, Sendable {
    public var accounts, web: Bool
    public init(accounts: Bool = false, web: Bool = false) { (self.accounts, self.web) = (accounts, web) }
    public var isEmpty: Bool { !accounts && !web }
}

public struct LiveCall: Equatable, Sendable {
    public var title: String
    public var language: LanguageSetting
    /// What is being spoken now; nil while working it out. May change during the call. Ignored unless `language` is automatic.
    public var detectedLanguage: SpokenLanguage?
    public var status: CallStatus
    public var clock: CallClock
    /// Oldest first.
    public var answers: [SuggestedAnswer]
    /// The one to show. Nil shows the last.
    public var currentAnswerID: SuggestedAnswer.ID?
    public var answersAutomatically: Bool
    public var notes: LiveNotes
    public var notesUpdatedAt: Date?
    public var isUpdatingNotes: Bool
    /// False while Claude isn't ready, so nothing offers to ask it.
    public var hasClaude: Bool
    public var transcript: [TranscriptLine]
    public var shareSources: [ShareSource]
    public var sharingID: ShareSource.ID?
    public var problems: [Problem]
    /// Set when only the microphone is heard. The lines of anyone but the user are `them` then.
    public var microphoneOnly: MicrophoneOnly?
    /// Whether the user can be told from others by voice. Only matters with `microphoneOnly`.
    public var knowsUserVoice: Bool
    /// The call seems to be over, and listening stops then.
    public var endsAt: Date?
    public var catchingUp: CatchingUp?
    /// Oldest first.
    public var lookups: [LookedUp] = []
    /// Empty hides everything about lookups.
    public var lookupPlaces = LookupPlaces()
    public var looksThingsUp = true, searchesWeb = true
    /// What the user gave for this call. They are used also when lookups are off.
    public var files: [AttachedFile] = []

    /// Whether a lookup has anywhere to go.
    var canLookUp: Bool { files.contains { if case .ready = $0.state { true } else { false } } || looksThingsUp && (lookupPlaces.accounts || lookupPlaces.web && searchesWeb) }

    public init(title: String, language: LanguageSetting = .automatic, detectedLanguage: SpokenLanguage? = nil, status: CallStatus = .listening, clock: CallClock = CallClock(),
                answers: [SuggestedAnswer] = [], currentAnswerID: SuggestedAnswer.ID? = nil, answersAutomatically: Bool = true, notes: LiveNotes = LiveNotes(), notesUpdatedAt: Date? = nil,
                isUpdatingNotes: Bool = false, hasClaude: Bool = true, transcript: [TranscriptLine] = [],
                shareSources: [ShareSource] = [], sharingID: String? = nil, problems: [Problem] = [], microphoneOnly: MicrophoneOnly? = nil, knowsUserVoice: Bool = true,
                endsAt: Date? = nil, catchingUp: CatchingUp? = nil) {
        (self.microphoneOnly, self.knowsUserVoice) = (microphoneOnly, knowsUserVoice)
        self.catchingUp = catchingUp
        self.endsAt = endsAt
        self.title = title
        self.language = language
        self.detectedLanguage = detectedLanguage
        self.status = status
        self.clock = clock
        self.answers = answers
        self.currentAnswerID = currentAnswerID
        self.answersAutomatically = answersAutomatically
        self.notes = notes
        self.notesUpdatedAt = notesUpdatedAt
        self.isUpdatingNotes = isUpdatingNotes
        self.hasClaude = hasClaude
        self.transcript = transcript
        self.shareSources = shareSources
        self.sharingID = sharingID
        self.problems = problems
    }
}

/// Loudness per side, 0...1. Kept out of `LiveCall` because it changes many times a second.
public struct AudioLevels: Equatable, Sendable {
    public var me: Float
    public var them: Float
    public init(me: Float = 0, them: Float = 0) { (self.me, self.them) = (me, them) }
}

// MARK: After a call

public struct ActionItem: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var task: String
    /// Only when someone said it on the call.
    public var owner: String?
    public var due: String?

    public init(id: UUID = UUID(), task: String, owner: String? = nil, due: String? = nil) {
        (self.id, self.task, self.owner, self.due) = (id, task, owner, due)
    }
}

/// A question the user asked about a finished call, where the host answers them.
public struct CallQuestion: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case writing, done, failed(String) }
    public var id: Int
    public var question: String
    /// Markdown, and while it is written, the words so far.
    public var answer: String
    public var state: State

    public init(id: Int, question: String, answer: String = "", state: State = .writing) {
        (self.id, self.question, self.answer, self.state) = (id, question, answer, state)
    }
}

public struct CallReport: Identifiable, Equatable, Sendable {
    /// The notes in another language, where the host translates them. While `isShown`, the report has the translated ones.
    public struct Translation: Equatable, Sendable {
        /// Such as "en".
        public var languageCode: String
        public var isShown, isWriting: Bool
        public var failure: String?

        public init(languageCode: String, isShown: Bool = false, isWriting: Bool = false, failure: String? = nil) {
            (self.languageCode, self.isShown, self.isWriting, self.failure) = (languageCode, isShown, isWriting, failure)
        }
    }

    public enum State: Equatable, Sendable {
        case writing, ready, failed(Problem)
        /// Known from the list only; the rest is on its way.
        case loading
        /// The call ended without final notes, for example because the app quit.
        case notWritten
    }

    public var id: UUID
    public var title: String
    public var appName: String
    public var date: Date
    /// Nil when it isn't known, as `appName` can be empty.
    public var duration: TimeInterval?
    public var state: State
    /// What went wrong while recording, such as the meeting app quitting.
    public var problem: Problem?
    /// Until `state` is ready, the last notes from during the call. The same goes for `decisions`.
    public var summary: String
    public var decisions: [String]
    public var actionItems: [ActionItem]
    public var transcript: [TranscriptLine]
    /// Notes that a host keeps as Markdown, shown in place of `summary`, `decisions` and `actionItems`.
    public var markdown: String?
    /// How far the writing is, in place of the usual words.
    public var progress: String?
    public var translation: Translation?
    public var questions: [CallQuestion] = []
    /// What was found during the call.
    public var lookups: [LookedUp] = []
    /// The names of the files the user gave.
    public var files: [String] = []

    public init(id: UUID = UUID(), title: String, appName: String, date: Date, duration: TimeInterval?,
                state: State = .ready, problem: Problem? = nil, summary: String = "", decisions: [String] = [], actionItems: [ActionItem] = [], transcript: [TranscriptLine] = []) {
        self.id = id
        self.title = title
        self.appName = appName
        self.date = date
        self.duration = duration
        self.state = state
        self.problem = problem
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
        self.transcript = transcript
    }
}

// MARK: History

public struct PastCall: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var appName: String
    public var date: Date
    public var duration: TimeInterval?
    /// Where the search text was found, if it wasn't the title.
    public var snippet: String?
    /// What the list says about its notes, if they aren't finished.
    public var status: String?

    public init(id: UUID = UUID(), title: String, appName: String, date: Date, duration: TimeInterval?, snippet: String? = nil, status: String? = nil) {
        (self.id, self.title, self.appName, self.date, self.duration) = (id, title, appName, date, duration)
        (self.snippet, self.status) = (snippet, status)
    }
}

/// The call being recorded, pinned at the top of the list.
public struct OngoingCall: Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var status: CallStatus
    public var clock: CallClock
    public init(id: UUID, title: String, status: CallStatus, clock: CallClock) {
        (self.id, self.title, self.status, self.clock) = (id, title, status, clock)
    }
}

// MARK: Setup

/// Setting up the Whisper model for one language: Hebrew (ivrit.ai) or Hindi.
public struct HebrewSetup: Equatable, Sendable {
    public enum Download: Equatable, Sendable {
        case notStarted
        /// 0...1
        case running(Double)
        case failed(String)
        case done
    }

    public var language: SpokenLanguage
    public var hasWhisper: Bool
    public var download: Download
    /// False while Baruch has no model of this language to download: the user puts one at `modelPath`.
    public var canDownload: Bool
    public var modelPath: String
    public var gigabytes: Double

    public init(hasWhisper: Bool, download: Download = .notStarted, language: SpokenLanguage = .hebrew, canDownload: Bool = true,
                modelPath: String = "", gigabytes: Double = 1.6) {
        (self.hasWhisper, self.download, self.language) = (hasWhisper, download, language)
        (self.canDownload, self.modelPath, self.gigabytes) = (canDownload, modelPath, gigabytes)
    }
}
