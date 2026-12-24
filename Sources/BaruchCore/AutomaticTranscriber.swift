import AVFoundation
import Foundation

/// Works out the language of each clip, so nothing has to be shown in the wrong language first. The call is English or
/// one other language, Hebrew or Hindi. Apple's engines for both hear every clip; the one that understood it gives the
/// text, or Whisper does for the other language if its model is installed.
/// Unless the call is in the other language, a live English engine also shows words as they are spoken.
final class AutomaticTranscriber: Transcriber {
    private struct Attempt: Sendable {
        let clip: SpeechClip
        let speech: Double
        var engineFailed = false
        var english = Heard(pieces: [], isFinal: true)
        var other = Heard(pieces: [], isFinal: true)
        func heardNothing(in language: CallLanguage) -> Bool {
            let evidence = CallLanguageDetector.Evidence(language == .english ? english : other)
            return evidence.words == 0 || evidence.confidence < 0.3
        }
        func guess(_ detector: CallLanguageDetector) -> CallLanguage {
            detector.guess(english: .init(english), other: .init(other))
        }
    }

    /// Unclear openings are held back this long, in seconds of audio, before taking the better guess.
    private static let patience = 10.0

    private let feed = ClipFeed()
    private let preview: LivePreview
    private let worker: Task<Void, any Error>

    /// `other` is the language told from English: Hebrew or Hindi.
    static func start(
        other: CallLanguage, whisper: LazyWhisper?, detected: DetectedLanguage, onUpdate: @escaping @Sendable (TranscriptUpdate) -> Void
    ) async throws -> AutomaticTranscriber {
        // Downloads Apple's models now if they're missing, rather than in the middle of the call.
        for language in [CallLanguage.english, other] { _ = try await recognize([], as: language) }
        let new = AutomaticTranscriber(other: other, whisper: whisper, detected: detected, onUpdate: onUpdate)
        await new.preview.begin()
        return new
    }

    private init(
        other: CallLanguage, whisper: LazyWhisper?, detected: DetectedLanguage, onUpdate: @escaping @Sendable (TranscriptUpdate) -> Void
    ) {
        preview = LivePreview(onUpdate: onUpdate)
        worker = Task { [feed, preview] in
            SpeechCheck.warmUp()
            var detector = CallLanguageDetector(other: other)
            func switched(_ language: CallLanguage) -> CallLanguage { language == .english ? other : .english }
            var undecided: [Attempt] = []
            var gaps = RecognitionGaps()

            func settle(_ attempt: Attempt, as guess: CallLanguage, whisperText: Task<String, any Error>? = nil) async {
                // Don't lose words to a wrong guess: if that engine heard nothing, take the other's.
                let language = attempt.heardNothing(in: guess) && !attempt.heardNothing(in: switched(guess)) ? switched(guess) : guess
                var engineFailed = attempt.engineFailed
                var text = language == .english ? attempt.english.text : attempt.other.text
                if language == other, let whisper {
                    do {
                        text = if let whisperText, language == guess { try await whisperText.value } else {
                            try await whisper.server().transcribe(attempt.clip.samples, speech: attempt.speech)
                        }
                    } catch is CancellationError {} catch {
                        engineFailed = true  // Apple's text is better than none.
                        gaps.whisperFailed = true
                    }
                }
                gaps.record(engineFailed: engineFailed, text: text)
                preview.settle(through: attempt.clip.end, with: .init(
                    text: text.trimmingCharacters(in: .whitespacesAndNewlines), isFinal: true,
                    began: attempt.clip.began, ended: attempt.clip.ended, language: language))
            }

            func settleUndecided(as language: CallLanguage?) async {
                for held in undecided { await settle(held, as: language ?? held.guess(detector)) }
                undecided = []
            }

            for await clip in feed.clips {
                let start = ContinuousClock.now
                defer { feed.done(clip, since: start) }
                if clip.isLull { await settleUndecided(as: detected.value); continue }
                guard let speech = SpeechCheck.speech(in: clip) else { preview.settle(through: clip.end, with: nil); continue }
                // In a call in the other language, Whisper starts right away instead of waiting for the language check.
                let early = detector.current == other ? whisper.map { whisper in
                    Task { try await whisper.server().transcribe(clip.samples, speech: speech) }
                } : nil
                async let english = Self.recognize(clip.samples, as: .english)
                async let otherHeard = Self.recognize(clip.samples, as: other)
                // Without an answer from Apple, the clip counts as the language spoken so far.
                var attempt = Attempt(clip: clip, speech: speech)
                do { attempt.english = try await english } catch { attempt.engineFailed = true }
                do { attempt.other = try await otherHeard } catch { attempt.engineFailed = true }

                let before = detector.current
                let language = detector.decide(
                    english: .init(attempt.english), other: .init(attempt.other), hint: detected.value)
                if let now = detector.current, now != before {
                    detected.report(now)
                    if now == .english { await preview.begin() } else { preview.stop() }
                }
                if language != other { early?.cancel() }
                guard let language else {
                    undecided.append(attempt)
                    if clip.end - undecided[0].clip.start > Self.patience { await settleUndecided(as: nil) }
                    continue
                }
                await settleUndecided(as: language)
                await settle(attempt, as: language, whisperText: early)
            }
            await settleUndecided(as: detected.value)
            preview.stop()
            if let error = gaps.error { throw error }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) throws {
        try feed.add(buffer)
        try preview.feed(buffer)
    }

    var backlog: Backlog { feed.backlog }

    func finish() async throws {
        feed.finish()
        try await worker.value
    }

    private static func recognize(_ samples: [Float], as language: CallLanguage) async throws -> Heard {
        let heard = Collector()
        let engine = try await AppleTranscriber.start(language: language, mode: .details) { heard.add($0) }
        // The engine never finishes if it gets no audio at all, and can miss a word that ends with the clip.
        try engine.feed(.mono16k(samples + [Float](repeating: 0, count: ClipCutter.rate / 2)))
        try await engine.finish()
        return heard.all
    }
}

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var heard = Heard(pieces: [], isFinal: true)
    func add(_ new: Heard) { lock.withLock { if new.isFinal { heard.pieces += new.pieces } } }
    var all: Heard { lock.withLock { heard } }
}

extension AVAudioPCMBuffer {
    static func mono16k(_ samples: [Float]) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(ClipCutter.rate), channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(samples.count, 1)))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { if let from = $0.baseAddress { buffer.floatChannelData![0].update(from: from, count: samples.count) } }
        return buffer
    }
}

/// A failed language probe is harmless when another engine supplied the words.
struct RecognitionGaps {
    private var lostWords = false
    /// Apple's engine filled in for Whisper, with many more wrong words.
    var whisperFailed = false

    var error: TranscriberError? {
        if lostWords { return TranscriberError(String(localized: "Some words may be missing because speech recognition failed for part of the call.")) }
        if whisperFailed { return TranscriberError(String(localized: "The Whisper model failed for part of the call, so that part was written by Apple's engine and has more mistakes.")) }
        return nil
    }

    mutating func record(engineFailed: Bool, text: String) {
        guard engineFailed, !text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        lostWords = true
    }
}
