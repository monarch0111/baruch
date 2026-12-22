import AVFoundation

/// Turns buffers of any format into one format, as one unbroken stream. Not thread-safe.
final class SoundConverter {
    private let target: AVAudioFormat
    /// Kept between buffers: it holds the last samples until it has heard what follows them.
    private var converter: AVAudioConverter?

    init(to target: AVAudioFormat) { self.target = target }

    func convert(_ buffer: AVAudioPCMBuffer) throws -> [AVAudioPCMBuffer] {
        guard buffer.frameLength > 0 else { return [] }
        // Another microphone took over: let out what the old one's converter still holds.
        let last = converter?.inputFormat == buffer.format ? [] : try flush()
        if converter == nil { converter = AVAudioConverter(from: buffer.format, to: target) }
        guard let converter else { throw TranscriberError(String(localized: "Unsupported audio format.")) }
        return try last + pull(converter, buffer)
    }

    /// The samples still held back. The next buffer starts a new stream.
    func flush() throws -> [AVAudioPCMBuffer] {
        guard let converter else { return [] }
        self.converter = nil
        return try pull(converter, nil)
    }

    /// Gives the converter the buffer, or the end of the stream, and takes everything it has ready.
    private func pull(_ converter: AVAudioConverter, _ buffer: AVAudioPCMBuffer?) throws -> [AVAudioPCMBuffer] {
        let ratio = target.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer?.frameLength ?? 0) * ratio) + 64
        nonisolated(unsafe) var pending = buffer
        let isEnd = buffer == nil
        var all: [AVAudioPCMBuffer] = []
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
                throw TranscriberError(String(localized: "Unsupported audio format."))
            }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, status in
                defer { pending = nil }
                status.pointee = isEnd ? .endOfStream : pending == nil ? .noDataNow : .haveData
                return pending
            }
            if let error { throw error }
            if output.frameLength > 0 { all.append(output) }
            guard status == .haveData, output.frameLength > 0 else { return all }
        }
    }
}
