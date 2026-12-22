import AppKit
import AVFoundation
import BaruchUI
import OSLog
import ScreenCaptureKit
import Synchronization

enum Speaker: String, Sendable { case me = "Me", them = "Them" }

private let log = Logger(subsystem: "local.baruch.app", category: "capture")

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
    /// So `stop` waits for the start to finish first, and Baruch stops every recording before it quits (`CleanExit`).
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
        guard !apps.isEmpty else { throw SessionError("The meeting app is no longer running.") }
        guard let display = content.displays.first else { throw SessionError("No display found.") }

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
        guard type != .screen, let buffer = Self.pcmBuffer(from: sample) else { return }
        let speaker = type == .microphone ? Speaker.me : .them
        received[speaker, default: (0, 0)].buffers += 1
        if buffer.firstChannel.contains(where: { abs($0) > 0.0005 }) {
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

/// Saves the call and ends recordings before Baruch quits, also when it's asked to by a signal (`kill`, Ctrl-C or a closed terminal).
final class CleanExit: NSObject, NSApplicationDelegate {
    private var signals: [any DispatchSourceSignal] = []
    private var isWaiting = false
    /// Saves the call.
    @MainActor static var willQuit: () -> Void = {}
    /// Seconds until everything heard is written down. Quitting before loses the rest.
    @MainActor static var timeLeft: () -> Double = { 0 }
    @MainActor private static var mustQuit = false

    /// Closing the window must not end a call. Baruch stays in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { Self.willQuit() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signals = [SIGTERM, SIGINT, SIGHUP].map(Self.quit(on:))
    }

    /// Not on the main actor: its closures run on other threads, and Swift ends the app when a main-actor one does.
    nonisolated private static func quit(on number: Int32) -> any DispatchSourceSignal {
        signal(number) { _ in }  // Not SIG_IGN, which child processes would inherit.
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { onMain { mustQuit = true; NSApplication.shared.terminate(nil) } }
        source.resume()
        return source
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !Self.mustQuit, !isWaiting, Self.timeLeft() > 5, !confirmsLoss() { return .terminateCancel }
        Self.willQuit()  // First, in case stopping takes too long and macOS ends Baruch.
        guard CallCapture.isActive else { return .terminateNow }
        guard !isWaiting else { return .terminateLater }
        isWaiting = true
        Task.detached {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await CallCapture.stopAllForQuit() }
                group.addTask { try? await Task.sleep(for: .seconds(20)) }  // macOS was once seen taking 13 seconds.
                await group.next()
                Self.onMain { NSApplication.shared.reply(toApplicationShouldTerminate: true) }
                group.cancelAll()
            }
        }
        return .terminateLater
    }

    @MainActor private func confirmsLoss() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Baruch is still writing down your call"
        alert.informativeText = "It needs \(CatchingUp.duration(Self.timeLeft())) more. If you quit now, the rest of the call is lost, because the sound is never saved."
        alert.addButton(withTitle: "Keep Baruch Open")
        alert.addButton(withTitle: "Quit and Lose the Rest").hasDestructiveAction = true
        NSApplication.shared.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// The main queue stands still when `terminate` was called from it, so this goes through the run loop.
    nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.common, .modalPanel]) { MainActor.assumeIsolated(work) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
