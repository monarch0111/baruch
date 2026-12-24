import AVFoundation
import Foundation
import Speech
import Synchronization

/// What Apple's engine heard, in pieces of about a word.
struct Heard: Sendable {
    struct Piece: Sendable, Equatable {
        let text: String
        /// Seconds since the engine started listening, if asked for.
        var start: Double?
        /// From 0 to 1. Close to 0 when the speech is in another language.
        var confidence: Double?
    }

    var pieces: [Piece]
    var isFinal: Bool
    var text: String { pieces.map(\.text).joined() }
}

/// Apple's on-device engine. Use one instance per side of the call.
final class AppleTranscriber: Transcriber, @unchecked Sendable {
    /// `live` reports words as they are spoken. `details` waits for final words and adds confidence.
    /// `preview` is both, with times.
    enum Mode { case live, details, preview }

    private let analyzer: SpeechAnalyzer
    private let converter: SoundConverter
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let results: Task<Void, any Error>
    private let lock = NSLock()
    private var ended = false

    static func start(
        language: CallLanguage, onUpdate: @escaping @Sendable (TranscriptUpdate) -> Void
    ) async throws -> AppleTranscriber {
        try await start(language: language, mode: .live) {
            onUpdate(.init(text: $0.text, isFinal: $0.isFinal, began: nil, language: language))
        }
    }

    /// Downloads Apple's language model on first use.
    static func start(
        language: CallLanguage, mode: Mode, onHeard: @escaping @Sendable (Heard) -> Void
    ) async throws -> AppleTranscriber {
        guard let engine = await Self.kind(for: language) else {
            throw TranscriberError(String(localized: "Apple's speech recognition on this Mac has no \(language.label)."))
        }
        switch engine {
        case .dictation:
            let preset: DictationTranscriber.Preset = mode == .details ? .longDictation : .progressiveLongDictation
            let module = DictationTranscriber(
                locale: language.locale, contentHints: preset.contentHints,
                transcriptionOptions: preset.transcriptionOptions, reportingOptions: preset.reportingOptions,
                attributeOptions: preset.attributeOptions.union(mode == .live ? [] : [.audioTimeRange, .transcriptionConfidence]))
            return try await make(module: module) {
                for try await r in module.results { onHeard(heard(r.text, isFinal: r.isFinal)) }
            }
        case .speech:
            let preset: SpeechTranscriber.Preset = mode == .details ? .transcription : .progressiveTranscription
            let module = SpeechTranscriber(
                locale: language.locale, transcriptionOptions: preset.transcriptionOptions,
                reportingOptions: preset.reportingOptions,
                attributeOptions: preset.attributeOptions.union(mode == .live ? [] : [.audioTimeRange, .transcriptionConfidence]))
            return try await make(module: module) {
                for try await r in module.results { onHeard(heard(r.text, isFinal: r.isFinal)) }
            }
        }
    }

    /// Which of Apple's engines hears a language.
    enum Kind { case speech, dictation }

    private static let kinds = Mutex<[CallLanguage: Kind?]>([:])

    /// Whether Apple's engines on this Mac can hear a language, downloading its model if needed.
    static func supports(_ language: CallLanguage) async -> Bool { await kind(for: language) != nil }

    /// SpeechTranscriber is the newer engine but has no Hebrew or Russian; DictationTranscriber does. Hindi is taken
    /// from whichever one says it has it, the newer first.
    static func kind(for language: CallLanguage) async -> Kind? {
        if let known = kinds.withLock({ $0[language] }) { return known }
        let found: Kind?
        switch language {
        case .hebrew, .russian: found = .dictation
        case .hindi:
            let code = language.locale.language.languageCode
            if await SpeechTranscriber.supportedLocales.contains(where: { $0.language.languageCode == code }) {
                found = .speech
            } else if await DictationTranscriber.supportedLocales.contains(where: { $0.language.languageCode == code }) {
                found = .dictation
            } else {
                found = nil
            }
        default: found = .speech
        }
        kinds.withLock { $0[language] = found }
        return found
    }

    private static func heard(_ text: AttributedString, isFinal: Bool) -> Heard {
        Heard(pieces: text.runs.map {
            .init(text: String(text[$0.range].characters), start: $0.audioTimeRange?.start.seconds,
                  confidence: $0.transcriptionConfidence)
        }, isFinal: isFinal)
    }

    private static func make(
        module: any SpeechModule,
        consume: @escaping @Sendable () async throws -> Void
    ) async throws -> AppleTranscriber {
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw TranscriberError(String(localized: "Apple's speech recognition is not available on this Mac."))
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let results = Task { try await consume() }
        try await analyzer.start(inputSequence: stream)
        return AppleTranscriber(analyzer: analyzer, converter: SoundConverter(to: format), input: continuation, results: results)
    }

    private init(
        analyzer: SpeechAnalyzer, converter: SoundConverter,
        input: AsyncStream<AnalyzerInput>.Continuation, results: Task<Void, any Error>
    ) {
        self.analyzer = analyzer
        self.converter = converter
        self.input = input
        self.results = results
    }

    func feed(_ buffer: AVAudioPCMBuffer) throws {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return }
        for part in try converter.convert(buffer) { input.yield(AnalyzerInput(buffer: part)) }
    }

    func finish() async throws {
        try endInput()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        try await results.value
    }

    private func endInput() throws {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return }
        ended = true
        defer { input.finish() }
        for part in try converter.flush() { input.yield(AnalyzerInput(buffer: part)) }
    }
}
