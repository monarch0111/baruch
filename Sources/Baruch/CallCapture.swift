import AVFoundation
import OSLog
import ScreenCaptureKit

enum Speaker: String, Sendable { case me = "Me", them = "Them" }

private let log = Logger(subsystem: "local.baruch.app", category: "capture")

/// Records one app's sound and the microphone as two separate streams.
final class CallCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let onAudio: @Sendable (Speaker, AVAudioPCMBuffer) -> Void
    private let onStop: @Sendable (any Error) -> Void
    private let queue = DispatchQueue(label: "baruch.audio")
    private var stream: SCStream?
    /// What arrived so far, for the log. Only used on `queue`.
    private var received: [Speaker: (buffers: Int, loud: Int)] = [:]

    init(onAudio: @escaping @Sendable (Speaker, AVAudioPCMBuffer) -> Void,
         onStop: @escaping @Sendable (any Error) -> Void) {
        self.onAudio = onAudio
        self.onStop = onStop
    }

    func start(appID: String, useMicrophone: Bool = true) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let apps = content.applications.filter { $0.bundleIdentifier == appID }
        guard !apps.isEmpty else { throw SessionError("The meeting app is no longer running.") }
        guard let display = content.displays.first else { throw SessionError("No display found.") }

        log.info("Recording \(appID, privacy: .public), processes \(apps.map { "\($0.processID)" }.joined(separator: " "), privacy: .public)")

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.captureMicrophone = useMicrophone
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        // Only audio is used in this step, so keep the video side as small as possible.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
        for attempt in 1... {
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            if useMicrophone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            do {
                try await stream.startCapture()
                self.stream = stream
                return
            } catch let error as SCStreamError where error.code == .failedToStartAudioCapture && attempt < 4 {
                // macOS now and then refuses for a moment, for example right after another recording ended.
                log.error("Audio capture didn't start, attempt \(attempt)")
                try? await stream.stopCapture()
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
        queue.sync {
            for (speaker, count) in received {
                log.notice("\(speaker.rawValue, privacy: .public): \(count.buffers) buffers, \(count.loud) with sound")
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type != .screen, let buffer = Self.pcmBuffer(from: sample) else { return }
        let speaker = type == .microphone ? Speaker.me : .them
        received[speaker, default: (0, 0)].buffers += 1
        if let data = buffer.floatChannelData?[0], (0..<Int(buffer.frameLength)).contains(where: { abs(data[$0 * buffer.stride]) > 0.0005 }) {
            received[speaker, default: (0, 0)].loud += 1
        }
        onAudio(speaker, buffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { onStop(error) }

    private static func pcmBuffer(from sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard sample.isValid, sample.numSamples > 0, let description = sample.formatDescription,
              let format = AVAudioFormat(formatDescription: description) else { return nil }
        let frames = AVAudioFrameCount(sample.numSamples)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
