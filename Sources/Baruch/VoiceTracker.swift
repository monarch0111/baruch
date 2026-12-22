import AVFoundation
import BaruchCore
import BaruchVoices
import Foundation
import os

/// Tells speakers apart by voice, on this Mac, while the call goes on: one tracker for the other side, and one for the
/// microphone, which can hear people in the room with the user.
///
/// It gets one side's audio beside the transcriber, cuts it into clips at pauses, describes each clip's voice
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

    /// Clips to leave out, such as the microphone hearing the other side from the speakers. Given when the clip began
    /// and ended.
    init(skipping skip: (@Sendable (Date, Date) -> Bool)? = nil) {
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
                if let skip, skip(clip.began, clip.began.addingTimeInterval(clip.end - clip.start)) { continue }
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
    /// Nil when no clip long enough to tell was heard then, or it isn't clear whose it was. With `exact` times the voice
    /// must fill half of them, so a short "okay" isn't given to whoever spoke next to it. Otherwise the times are wide:
    /// one voice must have most of what was heard, and enough of the time that it isn't just the end of the line before,
    /// while this line's own clip is still to come.
    func voice(from: Date, to: Date, exact: Bool = false) -> Int? {
        lock.withLock { Self.voice(in: spans, from: from, to: to, exact: exact) { groups.current($0) } }
    }

    static func voice(in spans: [Span], from: Date, to: Date, exact: Bool, current: (Int) -> Int) -> Int? {
        var heard: [Int: Double] = [:]
        for span in spans.reversed() {
            if span.ended < from.addingTimeInterval(-60) { break }
            let overlap = min(span.ended, to).timeIntervalSince(max(span.began, from))
            if overlap > 0 { heard[current(span.voice), default: 0] += overlap }
        }
        guard let most = heard.max(by: { $0.value < $1.value }) else { return nil }
        let time = to.timeIntervalSince(from)
        let enough = exact ? 0.5 * time : max(0.3 * time, 0.67 * heard.values.reduce(0, +))
        return most.value >= enough ? most.key : nil
    }

    /// Voices merged since a line got its voice: old -> current.
    func current(_ voice: Int) -> Int { lock.withLock { groups.current(voice) } }

    /// The voices heard so far, after merges.
    var heard: [VoiceGroups.Voice] { lock.withLock { groups.voices } }
}

/// When one side was making sound, in tenths of a second, for the last few minutes.
final class SoundTimeline: @unchecked Sendable {
    private let lock = NSLock()
    private var loud: Set<Int> = []
    private var newest = 0

    func mark(_ seconds: Double, endingAt end: Date = Date()) {
        let last = Self.tenth(end), first = Self.tenth(end.addingTimeInterval(-seconds))
        lock.withLock {
            for tenth in first...max(first, last) { loud.insert(tenth) }
            if last > newest + 600 {
                newest = last
                loud = loud.filter { $0 > last - 3000 }  // Five minutes is plenty to compare clips with.
            }
        }
    }

    /// How much of the time between two moments was loud, from 0 to 1.
    func share(from: Date, to: Date) -> Double {
        let first = Self.tenth(from), last = Self.tenth(to)
        guard last > first else { return 0 }
        let count = lock.withLock { (first..<last).filter(loud.contains).count }
        return Double(count) / Double(last - first)
    }

    private static func tenth(_ date: Date) -> Int { Int((date.timeIntervalSinceReferenceDate * 10).rounded(.down)) }
}
