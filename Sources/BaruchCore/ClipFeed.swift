import AVFoundation
import Foundation

/// Audio between two pauses, at an even loudness.
public struct SpeechClip: Sendable {
    /// 16 kHz mono.
    public let samples: [Float]
    /// Seconds from the start of the audio.
    public let start: Double
    public let began: Date
    /// No audio: eight seconds have passed since the last clip without another.
    public var ended: Date { began.addingTimeInterval(end - start) }
    public var isLull: Bool { samples.isEmpty }
    public var end: Double { start + Double(samples.count) / Double(ClipCutter.rate) }
}

/// Turns recorded buffers into a stream of clips. Clips stay in memory only.
public final class ClipFeed: @unchecked Sendable {
    public let clips: AsyncStream<SpeechClip>

    private let output: AsyncStream<SpeechClip>.Continuation
    private let target = AVAudioFormat(standardFormatWithSampleRate: Double(ClipCutter.rate), channels: 1)!
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var cutter = ClipCutter()
    private static let lull = ClipCutter.rate * 8
    private var received = 0
    private var lastClipEnd: Int?
    private var ended = false
    private var waiting = 0
    private var waitingSound = 0.0
    private var secondsPerClip = 1.0

    public init() { (clips, output) = AsyncStream.makeStream(of: SpeechClip.self) }

    public func add(_ buffer: AVAudioPCMBuffer) throws {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return }
        let samples = try resample(buffer)
        received += samples.count
        cutter.add(samples).forEach(send)
        if let end = lastClipEnd, received - end > Self.lull {
            if !cutter.hasSpeech { send(.init(samples: [], start: end)) }
            lastClipEnd = nil
        }
    }

    var backlog: Backlog {
        lock.withLock { Backlog(sound: waitingSound, timeLeft: Double(waiting) * secondsPerClip) }
    }

    /// The reader calls this after each clip, with when it began working on it.
    public func done(_ clip: SpeechClip, since start: ContinuousClock.Instant) {
        guard !clip.isLull else { return }
        let took = (ContinuousClock.now - start) / .seconds(1)
        lock.withLock {
            waiting -= 1
            waitingSound = waiting == 0 ? 0 : waitingSound - (clip.end - clip.start)
            secondsPerClip += (took - secondsPerClip) * 0.15
        }
    }

    public func finish() {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return }
        ended = true
        if let clip = cutter.finish() { send(clip) }
        output.finish()
    }

    private func send(_ clip: ClipCutter.Clip) {
        lastClipEnd = clip.start + clip.samples.count
        let rate = Double(ClipCutter.rate)
        waiting += 1
        waitingSound += Double(clip.samples.count) / rate
        let age = Double(received - clip.start) / rate
        output.yield(SpeechClip(samples: Self.evened(clip.samples), start: Double(clip.start) / rate,
                                began: Date().addingTimeInterval(-age)))
    }

    /// Brings quiet and loud recordings to the same level.
    private static func evened(_ samples: [Float]) -> [Float] {
        let peak = samples.reduce(0) { max($0, abs($1)) }
        return peak > 0 ? samples.map { $0 * 0.9 / peak } : samples
    }

    private func resample(_ buffer: AVAudioPCMBuffer) throws -> [Float] {
        if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: target) }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw TranscriberError("Unsupported audio format.")
        }
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            defer { pending = nil }
            status.pointee = pending == nil ? .noDataNow : .haveData
            return pending
        }
        if let error { throw error }
        guard let data = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
    }
}
