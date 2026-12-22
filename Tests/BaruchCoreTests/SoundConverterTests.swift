import AVFoundation
import Foundation
import Testing
@testable import BaruchCore

struct SoundConverterTests {
    private static let int16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private static let float = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    /// About as odd as buffers get, down to a single sample.
    private static let sizes = [1, 997, 4801, 37, 1024, 480, 3]

    private static func tone(_ time: Double) -> Double { 0.5 * sin(time * 2 * .pi * 440) }

    /// `frames` of the tone, from sample `at` on.
    private static func buffer(_ format: AVAudioFormat, frames: Int, at: Int) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames + 1))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            let value = tone(Double(at + i) / format.sampleRate)
            if let data = buffer.floatChannelData { data[0][i] = Float(value) } else { buffer.int16ChannelData![0][i] = Int16(value * 32_767) }
        }
        return buffer
    }

    private static func values(_ parts: [AVAudioPCMBuffer]) -> [Double] {
        parts.flatMap { part in
            (0..<Int(part.frameLength)).map { i in
                part.floatChannelData.map { Double($0[0][i]) } ?? Double(part.int16ChannelData![0][i]) / 32_767
            }
        }
    }

    /// Feeds `seconds` of the tone in odd-sized buffers, going on from `start`.
    private static func feed(_ converter: SoundConverter, _ format: AVAudioFormat, seconds: Double, from start: Double = 0) throws -> [Double] {
        let end = Int(((start + seconds) * format.sampleRate).rounded())
        var at = Int((start * format.sampleRate).rounded()), turn = 0
        var out: [Double] = []
        while at < end {
            let frames = min(sizes[turn % sizes.count], end - at)
            out += values(try converter.convert(buffer(format, frames: frames, at: at)))
            at += frames
            turn += 1
        }
        return out
    }

    /// The furthest any sample is from the true tone. A click, a gap or a lost sample at a buffer's edge shows here.
    private static func worst(_ samples: ArraySlice<Double>) -> Double {
        samples.indices.map { abs(samples[$0] - tone(Double($0) / 16_000)) }.max() ?? 1
    }

    @Test(arguments: [48_000.0, 44_100, 24_000, 16_000], [AVAudioCommonFormat.pcmFormatFloat32, .pcmFormatInt16])
    func oddBuffersMakeOneUnbrokenTone(rate: Double, kind: AVAudioCommonFormat) throws {
        let format = AVAudioFormat(commonFormat: kind, sampleRate: rate, channels: 1, interleaved: false)!
        for target in [Self.int16, Self.float] {
            let converter = SoundConverter(to: target)
            var out = try Self.feed(converter, format, seconds: 2)
            let held = Self.values(try converter.flush())
            #expect(held.count < 100)
            #expect(rate == 16_000 || !held.isEmpty)
            out += held
            #expect(abs(out.count - 32_000) <= 1)
            // The first and last few samples lean on the silence around the tone.
            #expect(Self.worst(out[50..<31_950]) < 0.002)
        }
    }

    /// The pieces are the same as if the sound had come in one buffer.
    @Test func bufferSizesDoNotMatter() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let pieces = SoundConverter(to: Self.int16), whole = SoundConverter(to: Self.int16)
        let one = try Self.feed(pieces, format, seconds: 1) + Self.values(pieces.flush())
        let other = try Self.values(whole.convert(Self.buffer(format, frames: 44_100, at: 0)) + whole.flush())
        #expect(one == other)
    }

    /// A headset is plugged in: the old microphone's last samples come out before the new one's first.
    @Test func formatChangesMidway() throws {
        let formats = [
            AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!,
            AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!,
            AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!,
        ]
        let converter = SoundConverter(to: Self.int16)
        var out: [Double] = []
        for (i, format) in formats.enumerated() { out += try Self.feed(converter, format, seconds: 1, from: Double(i)) }
        out += Self.values(try converter.flush())
        #expect(abs(out.count - 48_000) <= 2)
        for second in 0..<3 {
            #expect(Self.worst(out[(second * 16_000 + 50)..<((second + 1) * 16_000 - 50)]) < 0.01)
        }
        // At the seam the new stream starts from silence, but nothing louder than the tone comes out.
        #expect(out.map(abs).max()! < 0.6)
    }

    @Test func flushGivesTheEndOnceAndStartsAnew() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let converter = SoundConverter(to: Self.int16)
        #expect(try converter.flush().isEmpty)
        for _ in 0..<2 {
            let out = try Self.feed(converter, format, seconds: 0.5) + Self.values(converter.flush())
            #expect(out.count == 8_000)
            #expect(Self.worst(out[50..<7_950]) < 0.002)
            #expect(try converter.flush().isEmpty)
        }
    }

    /// An empty buffer must not count as the end of the sound.
    @Test func emptyBuffersAreSkipped() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let converter = SoundConverter(to: Self.int16)
        var out = try Self.feed(converter, format, seconds: 0.5)
        #expect(try converter.convert(Self.buffer(format, frames: 0, at: 0)).isEmpty)
        out += try Self.feed(converter, format, seconds: 0.5, from: 0.5) + Self.values(converter.flush())
        #expect(out.count == 16_000)
        #expect(Self.worst(out[50..<15_950]) < 0.002)
    }
}
