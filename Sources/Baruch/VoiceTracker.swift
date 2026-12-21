import AVFoundation
import BaruchCore
import BaruchVoices
import Foundation
import os

/// Tells the other side's speakers apart by voice, on this Mac, while the call goes on.
///
/// It gets the meeting app's audio beside the transcriber, cuts it into clips at pauses, describes each clip's voice
/// with a small model and sorts the clips into voices (`VoiceGroups`). Lines then ask which voice spoke during their
/// time. Audio stays in memory only. Without the model (not downloaded yet, no network) lines just have no voice.
final class VoiceTracker: @unchecked Sendable {
    struct Span { let began: Date; let ended: Date; let voice: Int }

    private let feed = ClipFeed()
    private let lock = NSLock()
    private var spans: [Span] = []
    private var groups = VoiceGroups()
    private var work: Task<Void, Never>?
    private let log = Logger(subsystem: "local.baruch.app", category: "voices")

    /// Set from the loading task; read under `lock`.
    private var model: (any VoiceModel)?
    private var isDone = false

    init() {
        let feed = feed
        // The first call downloads the model. Clips heard meanwhile are skipped, not kept waiting in memory.
        let loading = Task.detached(priority: .utility) { [weak self] in
            do {
                let model = try await VoiceModels.load()
                self?.lock.withLock { self?.model = model }
            } catch {
                Logger(subsystem: "local.baruch.app", category: "voices").error("No voice model: \(error.localizedDescription, privacy: .public)")
            }
        }
        work = Task.detached(priority: .utility) { [weak self] in
            for await clip in feed.clips {
                let started = ContinuousClock.now
                defer { feed.done(clip, since: started) }
                guard !clip.isLull, let model = self?.lock.withLock({ self?.model }) else { continue }
                guard let embedding = try? await model.embedding(of: clip.samples), !embedding.isEmpty else { continue }
                self?.add(clip, embedding)
            }
            loading.cancel()
            self?.lock.withLock { self?.isDone = true }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) { try? feed.add(buffer) }

    func finish() {
        feed.finish()
    }

    /// Waits for clips already heard, so the last lines get their voices, but no more than a few seconds.
    func finished(within limit: Duration = .seconds(3)) async {
        let end = ContinuousClock.now + limit
        while ContinuousClock.now < end, !lock.withLock({ isDone }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func add(_ clip: SpeechClip, _ embedding: [Float]) {
        let seconds = clip.end - clip.start
        lock.withLock {
            guard let voice = groups.add(embedding, seconds: seconds) else { return }
            spans.append(Span(began: clip.began, ended: clip.began.addingTimeInterval(seconds), voice: voice))
        }
    }

    /// The voice heard most between `from` and `to`, as it is now called (voices found to be one person are merged).
    /// Nil when no clip long enough to tell was heard then.
    func voice(from: Date, to: Date) -> Int? {
        lock.withLock {
            var heard: [Int: Double] = [:]
            for span in spans.reversed() {
                if span.ended < from.addingTimeInterval(-60) { break }
                let overlap = min(span.ended, to).timeIntervalSince(max(span.began, from))
                if overlap > 0 { heard[groups.current(span.voice), default: 0] += overlap }
            }
            return heard.max { $0.value < $1.value }?.key
        }
    }

    /// Voices merged since a line got its voice: old -> current.
    func current(_ voice: Int) -> Int { lock.withLock { groups.current(voice) } }
}
