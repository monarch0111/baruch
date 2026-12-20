import AVFoundation
import Foundation

/// Shows English words while they are being spoken, until the finished clip replaces them.
final class LivePreview: @unchecked Sendable {
    private let onUpdate: @Sendable (TranscriptUpdate) -> Void
    private let lock = NSLock()
    private var engine: AppleTranscriber?
    private var fed = 0.0             // seconds of audio so far
    private var engineBegan = 0.0     // where the current engine started listening
    private var settled = 0.0         // audio up to here already has its final text
    private var finished: [Heard.Piece] = []
    private var showing = false

    init(onUpdate: @escaping @Sendable (TranscriptUpdate) -> Void) { self.onUpdate = onUpdate }

    func feed(_ buffer: AVAudioPCMBuffer) throws {
        let engine = lock.withLock {
            if self.engine != nil, engineBegan < 0 { engineBegan = fed }
            fed += Double(buffer.frameLength) / buffer.format.sampleRate
            return self.engine
        }
        try engine?.feed(buffer)
    }

    /// The preview is only a nicety, so a failure here leaves the transcript as it is.
    func begin() async {
        guard lock.withLock({ engine == nil }) else { return }
        let new = try? await AppleTranscriber.start(language: .english, mode: .preview) { [weak self] in self?.show($0) }
        lock.withLock { engine = new; engineBegan = -1; finished = [] }
    }

    func stop() {
        guard let old = lock.withLock({ () -> AppleTranscriber? in defer { engine = nil }; return engine }) else { return }
        Task {
            // An engine that never got audio would never finish.
            try? old.feed(.mono16k([Float](repeating: 0, count: 1600)))
            try? await old.finish()
        }
    }

    /// Replaces the preview of the audio up to `end` with its final text, or removes it.
    func settle(through end: Double, with update: TranscriptUpdate?) {
        lock.withLock {
            settled = max(settled, end)
            finished.removeAll { $0.start.map { $0 + engineBegan < settled } ?? true }
            if let update, !update.text.isEmpty { onUpdate(update) } else if showing { onUpdate(Self.nothing) }
            showing = false
        }
    }

    private func show(_ heard: Heard) {
        lock.withLock {
            guard engine != nil else { return }
            let new = heard.pieces.filter { $0.start.map { $0 + engineBegan >= settled - 0.1 } ?? false }
            let pieces = finished + new
            if heard.isFinal { finished = pieces }
            // Another language comes out as words the engine doubts. Leave those to the finished clip.
            let evidence = CallLanguageDetector.Evidence(Heard(pieces: pieces, isFinal: false))
            guard evidence.words >= 2, evidence.confidence >= 0.7 else { return }
            let text = pieces.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return }
            onUpdate(.init(text: text, isFinal: false, began: nil, language: .english))
            showing = true
        }
    }

    private static let nothing = TranscriptUpdate(text: "", isFinal: false, began: nil, language: .english)
}
