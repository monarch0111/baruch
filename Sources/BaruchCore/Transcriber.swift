import AVFoundation
import Foundation

public enum CallLanguage: String, CaseIterable, Identifiable, Sendable {
    case english, hebrew, german, french, spanish, russian, portuguese, japanese, korean, chinese, simplifiedChinese, italian, hindi
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .english: String(localized: "English")
        case .hebrew: String(localized: "Hebrew")
        case .hindi: String(localized: "Hindi")
        default: Locale.current.localizedString(forIdentifier: locale.language.minimalIdentifier) ?? rawValue
        }
    }

    var locale: Locale {
        let identifier = switch self {
        case .english: "en_US"
        case .hebrew: "he_IL"
        case .german: "de_DE"
        case .french: "fr_FR"
        case .spanish: "es_ES"
        case .russian: "ru_RU"
        case .portuguese: "pt_BR"
        case .japanese: "ja_JP"
        case .korean: "ko_KR"
        case .chinese: "zh_TW"
        case .simplifiedChinese: "zh_CN"
        case .italian: "it_IT"
        case .hindi: "hi_IN"
        }
        return Locale(identifier: identifier)
    }
}

/// What the user picks before a call.
public enum LanguageChoice: String, CaseIterable, Identifiable, Sendable {
    /// `automatic` tells English from Hebrew, `automaticHindi` English from Hindi.
    case automatic, english, hebrew, german, french, spanish, russian, portuguese, japanese, korean, chinese, simplifiedChinese, italian, hindi
    case automaticHindi
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .automaticHindi: String(localized: "Automatic (English, Hindi)")
        default: fixed?.label ?? rawValue
        }
    }
    /// Nil when the app should work out the language itself.
    public var fixed: CallLanguage? { CallLanguage(rawValue: rawValue) }
    /// The language an automatic call tells from English. Nil for a fixed one.
    public var automaticOther: CallLanguage? {
        switch self {
        case .automatic: .hebrew
        case .automaticHindi: .hindi
        default: nil
        }
    }
    /// The language whose Whisper model this call may use.
    var whisperLanguage: CallLanguage? { automaticOther ?? fixed }
}

public struct TranscriptUpdate: Sendable {
    public let text: String
    /// False while the engine may still revise the text.
    public let isFinal: Bool
    /// When the speech began, if the engine knows it.
    public let began: Date?
    /// When the speech ended, if the engine knows it. The text can come much later.
    public let ended: Date?
    public let language: CallLanguage

    public init(text: String, isFinal: Bool, began: Date?, ended: Date? = nil, language: CallLanguage) {
        (self.text, self.isFinal, self.began, self.ended, self.language) = (text, isFinal, began, ended, language)
    }
}

/// Turns one side of a call into text on this Mac.
public protocol Transcriber: Sendable {
    func feed(_ buffer: AVAudioPCMBuffer) throws
    /// Flushes remaining audio and waits for the last results.
    func finish() async throws
    /// What was heard and isn't text yet.
    var backlog: Backlog { get }
}

extension Transcriber {
    /// Apple's engine keeps up by itself.
    public var backlog: Backlog { Backlog() }
}

/// Speech that waits to become text, because this Mac can't keep up right now.
public struct Backlog: Equatable, Sendable {
    /// Seconds of sound.
    public var sound = 0.0
    /// About how many seconds it will take, going by the last few clips.
    public var timeLeft = 0.0
    public init(sound: Double = 0, timeLeft: Double = 0) { (self.sound, self.timeLeft) = (sound, timeLeft) }
}

public struct TranscriberError: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Picks the engines for a call: Apple's by default, or Whisper for Hebrew or Hindi when the user has installed its model.
public final class TranscriptionEngine: Sendable {
    private let choice: LanguageChoice
    private let whisper: LazyWhisper?
    private let model: WhisperModel?
    private let detected: DetectedLanguage
    private let modelName: String?

    /// `onLanguage` is called when an automatic call's language becomes known, and again if it changes.
    public init(
        choice: LanguageChoice, onLanguage: @escaping @Sendable (CallLanguage) -> Void = { _ in }
    ) async throws {
        self.choice = choice
        detected = DetectedLanguage(onChange: onLanguage)
        modelName = nil
        model = choice.whisperLanguage.flatMap { WhisperModel.for($0) }.flatMap { $0.isReady ? $0 : nil }
        whisper = model.map { LazyWhisper(language: $0.code, model: $0.fileURL) }
        let language = choice.fixed ?? .english
        // Not every Mac may have Hindi in Apple's engines. Telling it from English needs them; Whisper alone can write it.
        if choice.whisperLanguage == .hindi, !(await AppleTranscriber.supports(.hindi)) {
            if choice.fixed == nil {
                throw TranscriberError(String(localized: "Speech recognition on this Mac has no Hindi, so Baruch can't tell it from English. Choose Hindi instead."))
            }
            if whisper == nil {
                throw TranscriberError(String(localized: "This Mac can't transcribe Hindi without the Hindi model. Click \"Improve Hindi…\" before the call."))
            }
        }
        // An automatic call may never need Whisper, so it only takes the memory once someone speaks the other language.
        guard choice.fixed != nil, language != .english, let whisper else { return }
        _ = try await withTaskCancellationHandler { try await whisper.server() } onCancel: { whisper.stop() }
    }

    public convenience init(language: CallLanguage) async throws {
        try await self.init(choice: LanguageChoice(rawValue: language.rawValue) ?? .automatic)
    }

    /// For measuring other Whisper models.
    package init(language: CallLanguage, whisperModel: URL) async throws {
        choice = LanguageChoice(rawValue: language.rawValue) ?? .english
        detected = DetectedLanguage { _ in }
        modelName = whisperModel.lastPathComponent
        model = nil
        whisper = LazyWhisper(language: language.locale.language.languageCode?.identifier ?? "en", model: whisperModel)
        _ = try await whisper?.server()
    }

    public var name: String {
        if let modelName { return modelName }
        guard let model else { return "Apple" }
        return choice.fixed == nil ? "Apple and Whisper (\(model.maker))" : "Whisper (\(model.maker))"
    }

    public func makeTranscriber(
        onUpdate: @escaping @Sendable (TranscriptUpdate) -> Void
    ) async throws -> any Transcriber {
        guard let language = choice.fixed else {
            return try await AutomaticTranscriber.start(
                other: choice.automaticOther ?? .hebrew, whisper: whisper, detected: detected, onUpdate: onUpdate)
        }
        if let whisper {
            return WhisperTranscriber(server: try await whisper.server(), language: language, onUpdate: onUpdate)
        }
        return try await AppleTranscriber.start(language: language, onUpdate: onUpdate)
    }

    public func stop() { whisper?.stop() }
}

/// The last language heard from either side of an automatic call.
final class DetectedLanguage: @unchecked Sendable {
    private let lock = NSLock()
    private var current: CallLanguage?
    private let onChange: @Sendable (CallLanguage) -> Void

    init(onChange: @escaping @Sendable (CallLanguage) -> Void) { self.onChange = onChange }

    var value: CallLanguage? { lock.withLock { current } }

    func report(_ language: CallLanguage) {
        let changed = lock.withLock { () -> Bool in
            defer { current = language }
            return current != language
        }
        if changed { onChange(language) }
    }
}
