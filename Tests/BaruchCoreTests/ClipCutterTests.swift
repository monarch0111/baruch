import Testing
@testable import BaruchCore

/// Sounds stand in for speech here: bursts of a buzzy tone, with syllable-like dips, over background noise.
struct ClipCutterTests {
    private static let rate = ClipCutter.rate

    @Test("Splits at a pause whatever the loudness", arguments: [Float(0.5), 0.05, 0.002, 0.000_5])
    func splitsAtPauses(loudness: Float) {
        let clips = cut(voice(2, loudness) + noise(1, loudness / 100) + voice(3, loudness) + noise(1, loudness / 100))
        #expect(clips.count == 2)
        #expect(covers(clips, from: 0, to: 2))
        #expect(covers(clips, from: 3, to: 6))
    }

    @Test func splitsAtPausesOverLoudBackground() {
        let background = noise(12, 0.02)
        let speech = noise(3, 0) + voice(3, 0.08) + noise(1.5, 0) + voice(3, 0.08) + noise(1.5, 0)
        let clips = cut(zip(speech, background).map { $0 + $1 }).filter { $0.start > Self.rate }
        #expect(clips.count == 2)
        #expect(covers(clips, from: 3, to: 6))
        #expect(covers(clips, from: 7.5, to: 10.5))
    }

    @Test func keepsQuietSpeakerAfterLoudOne() {
        let clips = cut(voice(3, 0.4) + noise(1, 0.000_5) + voice(3, 0.02) + noise(1, 0.000_5))
        #expect(clips.count == 2)
        #expect(covers(clips, from: 4, to: 7))
    }

    @Test func digitalSilenceGivesNoClips() {
        #expect(cut([Float](repeating: 0, count: 30 * Self.rate)).isEmpty)
    }

    @Test("Steady noise settles instead of producing clips forever", arguments: [Float(0.000_5), 0.005, 0.05])
    func steadyNoiseSettles(loudness: Float) {
        // The first second has nothing to compare with, so one clip may come out for SpeechCheck to reject.
        #expect(cut(noise(60, loudness)).allSatisfy { $0.start < Self.rate })
    }

    @Test func nonstopSpeechIsCutWithoutLosingAudio() {
        let audio = voice(50, 0.1)
        let clips = cut(audio)
        #expect(clips.count >= 4)
        #expect(clips.allSatisfy { $0.samples.count <= 15 * Self.rate })
        #expect(clips.flatMap(\.samples) == audio)
    }

    @Test func finishReturnsUnfinishedSpeechOnce() {
        var cutter = ClipCutter()
        #expect(cutter.add(voice(1, 0.1)).isEmpty)
        #expect(cutter.finish()?.samples.count == Self.rate)
        #expect(cutter.finish() == nil)
    }

    @Test func chunkSizeDoesNotMatter() {
        let audio = voice(2, 0.1) + noise(1, 0.001) + voice(2, 0.1) + noise(1, 0.001)
        #expect(cut(audio, chunk: 1600).map(\.samples) == cut(audio, chunk: 77).map(\.samples))
    }

    private func cut(_ audio: [Float], chunk: Int = 1600) -> [ClipCutter.Clip] {
        var cutter = ClipCutter()
        var clips: [ClipCutter.Clip] = []
        for i in stride(from: 0, to: audio.count, by: chunk) { clips += cutter.add(Array(audio[i..<min(i + chunk, audio.count)])) }
        if let last = cutter.finish() { clips.append(last) }
        return clips
    }

    private func covers(_ clips: [ClipCutter.Clip], from: Double, to: Double) -> Bool {
        clips.contains {
            Double($0.start) / Double(Self.rate) <= from + 0.1
                && Double($0.start + $0.samples.count) / Double(Self.rate) >= to - 0.1
        }
    }

    private func voice(_ seconds: Double, _ loudness: Float) -> [Float] {
        (0..<Int(seconds * Double(Self.rate))).map {
            // A 400 Hz sawtooth that dips to a tenth four times a second.
            let saw = Float($0 % 40) / 20 - 1
            return saw * loudness * ($0 % 4000 < 3200 ? 1 : 0.1)
        }
    }

    private func noise(_ seconds: Double, _ loudness: Float) -> [Float] {
        var state: UInt32 = 1
        return (0..<Int(seconds * Double(Self.rate))).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return (Float(state >> 8) / Float(1 << 23) - 1) * 1.7 * loudness
        }
    }
}
