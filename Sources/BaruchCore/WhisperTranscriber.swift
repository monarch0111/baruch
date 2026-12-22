import AVFoundation
import Foundation

/// Transcribes clips with Whisper, in order.
final class WhisperTranscriber: Transcriber {
    private let feed = ClipFeed()
    private let worker: Task<Void, any Error>

    init(server: WhisperServer, language: CallLanguage, onUpdate: @escaping @Sendable (TranscriptUpdate) -> Void) {
        worker = Task { [feed] in
            SpeechCheck.warmUp()
            var failure: (any Error)?
            for await clip in feed.clips {
                let start = ContinuousClock.now
                defer { feed.done(clip, since: start) }
                guard let speech = SpeechCheck.speech(in: clip) else { continue }
                do {
                    let text = try await server.transcribe(clip.samples, speech: speech)
                    if !text.isEmpty {
                        onUpdate(.init(text: text, isFinal: true, began: clip.began, ended: clip.ended, language: language))
                    }
                } catch { failure = error }  // One bad clip should not end the transcript.
            }
            if let failure { throw failure }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) throws { try feed.add(buffer) }

    var backlog: Backlog { feed.backlog }

    func finish() async throws {
        feed.finish()
        try await worker.value
    }
}
