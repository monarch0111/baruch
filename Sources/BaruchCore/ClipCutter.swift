import Foundation

/// Cuts a stream of 16 kHz mono audio into clips at pauses.
///
/// Recordings differ a thousandfold in loudness, so nothing here is a fixed speech level: each 20 ms frame is
/// compared with the quietest and loudest audio of the last few seconds. It errs on the side of keeping audio;
/// `SpeechCheck` drops the clips that turn out to hold no speech.
struct ClipCutter {
    struct Clip {
        let samples: [Float]
        /// Position of the first sample, counted from the start of the stream.
        let start: Int
    }

    static let rate = 16_000
    private static let frame = rate / 50               // 20 ms
    private static let longest = rate * 15 / frame
    private static let searchBack = rate * 4 / frame   // where to look for a cut when nobody pauses
    private static let leadIn = rate * 4 / 10 / frame  // audio kept before speech starts
    private static let second = rate / frame
    private static let history = 10                    // seconds of loudness to compare with
    private static let silence: Float = 0.000_03       // -90 dBFS, close to what 16-bit audio can hold

    /// Not scanned yet, or part of the clip being built. `levels` has one entry per scanned frame.
    private var samples: [Float] = []
    private var levels: [Float] = []
    private var start = 0
    private var quiet = 0
    private(set) var hasSpeech = false

    private var filter = HighPass()
    private var recent: [Float] = []
    private var seconds: [(low: Float, high: Float)] = []
    private var current: (low: Float, high: Float) = (.infinity, 0)
    private var counted = 0

    mutating func add(_ new: [Float]) -> [Clip] {
        samples += new
        var clips: [Clip] = []
        while (levels.count + 1) * Self.frame <= samples.count {
            if let clip = scanFrame() { clips.append(clip) }
        }
        return clips
    }

    /// The clip still being built, if it has any speech.
    mutating func finish() -> Clip? {
        defer { drop(samples.count); levels = []; hasSpeech = false }
        return hasSpeech ? Clip(samples: samples, start: start) : nil
    }

    private mutating func scanFrame() -> Clip? {
        let level = nextLevel()
        levels.append(level)
        if level > threshold { hasSpeech = true; quiet = 0 } else { quiet += 1 }

        guard hasSpeech else {
            let extra = levels.count - Self.leadIn
            if extra > 0 { drop(extra * Self.frame); levels.removeFirst(extra) }
            return nil
        }
        if quiet >= pause { return cut(levels.count) }
        if levels.count >= Self.longest { return cut(quietestFrame()) }
        return nil
    }

    /// Frames of quiet that end a clip. Whisper does better with whole sentences, so a short clip waits longer;
    /// a long one settles for a brief pause rather than a cut inside a word.
    private var pause: Int {
        switch levels.count / Self.second {
        case ..<4: 40   // 0.8 s
        case ..<10: 25
        default: 15
        }
    }

    /// Above this is speech. It sits between the background and the loudest recent sound, nearer the background.
    private var threshold: Float {
        // Until a second has passed there is nothing to compare with, so anything audible counts.
        guard !seconds.isEmpty else { return Self.silence * 2 }
        let low = max(Self.silence, seconds.reduce(current.low) { min($0, $1.low) })
        let high = max(low, seconds.reduce(current.high) { max($0, $1.high) })
        return low * max(1.5, powf(high / low, 0.35))
    }

    /// Loudness of the next frame, averaged with the two before it and without low rumble and hum.
    private mutating func nextLevel() -> Float {
        let first = levels.count * Self.frame
        var sum: Float = 0
        for i in first..<first + Self.frame { let s = filter.next(samples[i]); sum += s * s }
        recent.append(sum / Float(Self.frame))
        if recent.count > 3 { recent.removeFirst() }
        let level = (recent.reduce(0, +) / Float(recent.count)).squareRoot()

        current = (min(current.low, level), max(current.high, level))
        counted += 1
        if counted == Self.second {
            seconds.append(current)
            if seconds.count > Self.history { seconds.removeFirst() }
            current = (.infinity, 0)
            counted = 0
        }
        return level
    }

    private func quietestFrame() -> Int {
        (levels.count - Self.searchBack..<levels.count).min { levels[$0] < levels[$1] } ?? levels.count
    }

    private mutating func cut(_ frames: Int) -> Clip {
        let end = frames * Self.frame
        let clip = Clip(samples: Array(samples[..<end]), start: start)
        let rest = Array(levels[frames...])
        drop(end)
        levels = rest
        // What is left after a forced cut is the middle of someone talking.
        hasSpeech = !rest.isEmpty
        quiet = 0
        return clip
    }

    private mutating func drop(_ count: Int) {
        samples.removeFirst(count)
        start += count
    }
}

/// Second-order Butterworth high-pass filter at 200 Hz for 16 kHz audio.
private struct HighPass {
    private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
    mutating func next(_ x: Float) -> Float {
        let y = 0.945_976 * (x - 2 * x1 + x2) + 1.889_033 * y1 - 0.894_874 * y2
        (x2, x1, y2, y1) = (x1, x, y1, y)
        return y
    }
}
