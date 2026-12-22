import AVFoundation
import OSLog
import ScreenCaptureKit
import Synchronization

package enum Speaker: String, Sendable { case me = "Me", them = "Them" }

private let log = Logger.kit("capture")

/// Records one app's sound and the microphone as two separate streams.
final class CallCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let onAudio: @Sendable (Speaker, AVAudioPCMBuffer) -> Void
    private let onStop: @Sendable (any Error) -> Void
    private let queue = DispatchQueue(label: "baruch.audio")
    /// What arrived so far, for the log. Only used on `queue`.
    private var received: [Speaker: (buffers: Int, loud: Int)] = [:]

    /// Set once the recording runs. Only read after `starting` has finished.
    private var stream: SCStream?

    /// macOS keeps recording for an app that ended while its recording was still starting.
    /// So `stop` waits for the start to finish first, and Baruch stops every recording before it quits (`Recordings`).
    private struct Recording {
        let capture: CallCapture
        let starting: Task<Void, any Error>
        var stopping: Task<Void, Never>?
    }
    private static let recordings = Mutex((quitting: false, all: [ObjectIdentifier: Recording]()))
    private var id: ObjectIdentifier { ObjectIdentifier(self) }

    init(onAudio: @escaping @Sendable (Speaker, AVAudioPCMBuffer) -> Void,
         onStop: @escaping @Sendable (any Error) -> Void) {
        self.onAudio = onAudio
        self.onStop = onStop
    }

    /// Gives the app's name and the processes being recorded.
    func start(appID: String, useMicrophone: Bool = true) async throws -> (appName: String, processes: [pid_t]) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let apps = content.applications.filter { $0.bundleIdentifier == appID }
        guard !apps.isEmpty else { throw SessionError(String(localized: "The meeting app is no longer running.")) }
        guard let display = content.displays.first else { throw SessionError(String(localized: "No display found.")) }

        log.info("Recording \(appID, privacy: .public), processes \(apps.map { "\($0.processID)" }.joined(separator: " "), privacy: .public)")

        nonisolated(unsafe) let config = SCStreamConfiguration()  // Only `open` uses it and the filter from here on.
        config.captureMicrophone = useMicrophone
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        // Only audio is used in this step, so keep the video side as small as possible.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        try Task.checkCancellation()  // From here on it runs until `stop`.
        nonisolated(unsafe) let filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
        let starting = try Self.recordings.withLock { recordings in
            guard !recordings.quitting else { throw CancellationError() }
            let task = Task { try await open(filter, config) }
            recordings.all[id] = Recording(capture: self, starting: task)
            return task
        }
        try await starting.value
        return (apps[0].applicationName, apps.map(\.processID))
    }

    // Meeting audio needs no video output, even when the meeting app is presenting a display.
    static func outputs(useMicrophone: Bool) -> [SCStreamOutputType] {
        useMicrophone ? [.audio, .microphone] : [.audio]
    }

    private func open(_ filter: SCContentFilter, _ config: SCStreamConfiguration) async throws {
        for attempt in 1... {
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            for output in Self.outputs(useMicrophone: config.captureMicrophone) {
                try stream.addStreamOutput(self, type: output, sampleHandlerQueue: queue)
            }
            do {
                // App audio is switched on afterwards. If it fails inside startCapture, macOS forgets the recording
                // without ending it. Once the stream runs, it can be stopped, and it ends with Baruch.
                config.capturesAudio = false
                try await stream.startCapture()
                config.capturesAudio = true
                try await stream.updateConfiguration(config)
                try await waitForAudio()
                self.stream = stream
                return
            } catch {
                try? await stream.stopCapture()
                guard (error as? SCStreamError)?.code == .failedToStartAudioCapture, attempt < 4, !isStopping else { throw error }
                // macOS now and then refuses for a moment.
                log.error("Audio capture didn't start, attempt \(attempt)")
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Audio arrives even when the app is silent, so none at all means it didn't start.
    private func waitForAudio() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while queue.sync(execute: { received[.them] == nil }) {
            guard ContinuousClock.now < deadline, !isStopping else { throw SCStreamError(.failedToStartAudioCapture) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private var isStopping: Bool { Self.recordings.withLock { $0.quitting || $0.all[id]?.stopping != nil } }

    func stop() async {
        let task = Self.recordings.withLock { recordings -> Task<Void, Never>? in
            guard let recording = recordings.all[id] else { return nil }
            if let stopping = recording.stopping { return stopping }
            let task = Task {
                try? await recording.starting.value
                try? await stream?.stopCapture()
                stream = nil
                logReceived()
                Self.recordings.withLock { $0.all[id] = nil }
            }
            recordings.all[id]?.stopping = task
            return task
        }
        await task?.value
    }

    /// Whether any recording is starting, running or stopping.
    static var isActive: Bool { recordings.withLock { !$0.all.isEmpty } }

    /// Stops everything, including a recording that is still starting, and refuses new ones.
    static func stopAllForQuit() async {
        let captures = recordings.withLock { recordings in
            recordings.quitting = true
            return recordings.all.values.map(\.capture)
        }
        for capture in captures { await capture.stop() }
    }

    private func logReceived() {
        queue.sync {
            for (speaker, count) in received {
                log.notice("\(speaker.rawValue, privacy: .public): \(count.buffers) buffers, \(count.loud) with sound")
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type != .screen, let buffer = AVAudioPCMBuffer(sample) else { return }
        let speaker = type == .microphone ? Speaker.me : .them
        received[speaker, default: (0, 0)].buffers += 1
        if buffer.firstChannel.contains(where: { abs($0) > 0.0005 }) {
            received[speaker, default: (0, 0)].loud += 1
        }
        onAudio(speaker, buffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { onStop(error) }
}

extension AVAudioPCMBuffer {
    convenience init?(_ sample: CMSampleBuffer) {
        guard sample.isValid, sample.numSamples > 0, let description = sample.formatDescription else { return nil }
        let frames = AVAudioFrameCount(sample.numSamples)
        self.init(pcmFormat: AVAudioFormat(cmAudioFormatDescription: description), frameCapacity: frames)
        frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: mutableAudioBufferList)
        guard status == noErr else { return nil }
    }
}

/// Every recording of another app's sound, for when this one quits. Can be asked from any thread. A call with only the
/// microphone isn't among them, since it ends with the app by itself.
public enum Recordings {
    /// Whether any is starting, running or stopping. macOS keeps recording for an app that quits while one is starting.
    public static var isActive: Bool { CallCapture.isActive }
    /// Stops everything, also what is still starting, and refuses new recordings from then on. macOS was once seen taking
    /// 13 seconds. Save the call first (`CallSession.save()`).
    public static func stopAllForQuit() async { await CallCapture.stopAllForQuit() }
}
