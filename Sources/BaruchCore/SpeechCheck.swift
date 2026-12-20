import AVFoundation
import SoundAnalysis

/// Asks macOS's built-in sound classifier whether a clip holds speech. Whisper invents text for noise and silence,
/// so those clips must not reach it.
enum SpeechCheck {
    /// Below this a clip is treated as noise. Speech usually scores above 0.9, noise below 0.2.
    static let enough = 0.5

    /// How sure macOS is that the clip holds speech, or nil if it doesn't seem to.
    static func speech(in clip: SpeechClip) -> Double? {
        guard !clip.isLull else { return nil }
        // If the check itself fails, keep the words.
        let confidence = (try? confidence(clip.samples)) ?? 1
        return confidence >= enough ? confidence : nil
    }

    /// Loads the classifier, so the first clip doesn't wait for it.
    static func warmUp() { _ = try? confidence([]) }

    /// From 0 to 1, the highest over any half second or so of the clip. 16 kHz mono samples.
    static func confidence(_ samples: [Float]) throws -> Double {
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 0.975, preferredTimescale: 16_000)
        request.overlapFactor = 0.5
        // The classifier says nothing about audio shorter than its window.
        let padded = samples + [Float](repeating: 0, count: max(0, 16_000 - samples.count))
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(padded.count))!
        buffer.frameLength = buffer.frameCapacity
        padded.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: padded.count) }

        let observer = Observer()
        let analyzer = SNAudioStreamAnalyzer(format: format)
        try analyzer.add(request, withObserver: observer)
        analyzer.analyze(buffer, atAudioFramePosition: 0)
        analyzer.completeAnalysis()
        if let error = observer.error { throw error }
        return observer.highest
    }

    private final class Observer: NSObject, SNResultsObserving {
        var highest = 0.0
        var error: (any Error)?
        func request(_ request: any SNRequest, didProduce result: any SNResult) {
            let speech = (result as? SNClassificationResult)?.classification(forIdentifier: "speech")
            highest = max(highest, speech?.confidence ?? 0)
        }
        func request(_ request: any SNRequest, didFailWithError error: any Error) { self.error = error }
    }
}
