import AVFoundation
import ScreenCaptureKit
import BaruchCore
import AppKit
import Observation

struct Line: Identifiable {
    let id = UUID()
    let speaker: Speaker
    let time: Date
    var text: String
    var isFinal: Bool
}

@MainActor @Observable
final class CallSession {
    enum State: Equatable { case idle, preparing, listening, stopping }

    private(set) var state = State.idle
    private(set) var apps: [SCRunningApplication] = []
    private(set) var lines: [Line] = []
    private(set) var level: [Speaker: Float] = [:]
    var error: String?
    var language = CallLanguage.english
    var appID: String?

    /// Off in tests, which play a file as "me" instead.
    var usesMicrophone = true
    private var microphonePlayback: Task<Void, any Error>?

    private var quitWatch: Task<Void, Never>?
    private var capture: CallCapture?
    private var transcribers: [Speaker: any Transcriber] = [:]
    private var engine: TranscriptionEngine?

    private static let needsRecordingPermission = "Baruch needs Screen & System Audio Recording permission. Turn it on in System Settings > Privacy & Security, then reopen the app."

    func refreshApps() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            let windowed = Set(content.windows.compactMap { $0.owningApplication?.bundleIdentifier })
            let regular = Set(NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier))
            let mine = Bundle.main.bundleIdentifier
            var seen = Set<String>()  // An app can be running twice; both copies are recorded.
            apps = content.applications
                .filter { windowed.contains($0.bundleIdentifier) && regular.contains($0.bundleIdentifier) && $0.bundleIdentifier != mine }
                .filter { seen.insert($0.bundleIdentifier).inserted }
                .sorted { $0.applicationName.localizedCompare($1.applicationName) == .orderedAscending }
            if !apps.contains(where: { $0.bundleIdentifier == appID }) { appID = nil }
            error = nil
        } catch {
            self.error = "\(Self.needsRecordingPermission) (\(error.localizedDescription))"
        }
    }

    func start() async {
        guard state == .idle, let appID else { return }
        state = .preparing
        error = nil
        lines = []
        do {
            guard CGPreflightScreenCaptureAccess() else { throw SessionError(Self.needsRecordingPermission) }
            let hasMicrophone = usesMicrophone ? await AVCaptureDevice.requestAccess(for: .audio) : true
            guard hasMicrophone else {
                throw SessionError("Baruch needs Microphone permission. Turn it on in System Settings > Privacy & Security.")
            }
            let engine = try await TranscriptionEngine(language: language)
            self.engine = engine
            for speaker in [Speaker.me, .them] {
                transcribers[speaker] = try await engine.makeTranscriber { [weak self] update in
                    Task { @MainActor in self?.apply(update, from: speaker) }
                }
            }
            let sinks = transcribers
            let capture = CallCapture(
                onAudio: { [weak self] speaker, buffer in
                    let level = Self.rms(buffer)
                    do { try sinks[speaker]?.feed(buffer) } catch {
                        let message = error.localizedDescription
                        Task { @MainActor in self?.error = "Transcription problem: \(message)" }
                    }
                    Task { @MainActor in self?.level[speaker] = level }
                },
                onStop: { [weak self] error in
                    let message = error.localizedDescription
                    Task { @MainActor in
                        self?.error = "Recording stopped: \(message)"
                        await self?.stop()
                    }
                })
            self.capture = capture
            try await capture.start(appID: appID, useMicrophone: usesMicrophone)
            state = .listening
            watchForQuit(of: appID)
        } catch {
            await tearDown()
            self.error = error.localizedDescription
            state = .idle
        }
    }

    func stop() async {
        guard state == .listening else { return }
        state = .stopping
        await tearDown()
        state = .idle
    }

    var plainText: String {
        lines.map { "[\($0.time.formatted(date: .omitted, time: .standard))] \($0.speaker.rawValue): \($0.text)" }
            .joined(separator: "\n")
    }

    /// ScreenCaptureKit keeps sending silence after the app quits, so end the call here.
    private func watchForQuit(of appID: String) {
        quitWatch = Task { [weak self] in
            while !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard let self, state == .listening else { return }
            quitWatch = nil
            error = "The meeting app quit, so Baruch stopped listening."
            await stop()
        }
    }

    private func tearDown() async {
        quitWatch?.cancel()
        quitWatch = nil
        microphonePlayback?.cancel()
        microphonePlayback = nil
        await capture?.stop()
        capture = nil
        for transcriber in transcribers.values {
            // Apple's engine never finishes if it got no audio at all, for example when the recording failed to start.
            if let silence = Self.silence { try? transcriber.feed(silence) }
            do { try await transcriber.finish() } catch { self.error = error.localizedDescription }
        }
        transcribers = [:]
        engine?.stop()
        engine = nil
        level = [:]
    }

    private func apply(_ update: TranscriptUpdate, from speaker: Speaker) {
        var text = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Silence can come back as a lone "." from Apple's engine.
        if !text.contains(where: { $0.isLetter || $0.isNumber }) { text = "" }
        if let i = lines.lastIndex(where: { $0.speaker == speaker && !$0.isFinal }) {
            if text.isEmpty { lines.remove(at: i) } else {
                lines[i].text = text
                lines[i].isFinal = update.isFinal
            }
        } else if !text.isEmpty {
            let line = Line(speaker: speaker, time: update.began ?? Date(), text: text, isFinal: update.isFinal)
            let index = lines.lastIndex { $0.time <= line.time }.map { $0 + 1 } ?? 0
            lines.insert(line, at: index)
        }
    }

    /// Test mode: feeds a file in real time.
    func play(_ url: URL, as speaker: Speaker, at begin: Date) {
        guard let transcriber = transcribers[speaker] else { return }
        microphonePlayback = Task.detached {
            let file = try AVAudioFile(forReading: url)
            let rate = file.processingFormat.sampleRate
            while file.framePosition < file.length {
                let due = begin.addingTimeInterval(Double(file.framePosition) / rate).timeIntervalSinceNow
                if due > 0 { try await Task.sleep(for: .seconds(due)) }
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate / 10)) else { return }
                try file.read(into: buffer)
                try transcriber.feed(buffer)
            }
        }
    }

    nonisolated private static var silence: AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800) else { return nil }
        buffer.frameLength = 4_800  // New buffers are zeroed.
        return buffer
    }

    nonisolated private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { let v = data[i * buffer.stride]; sum += v * v }
        return (sum / Float(n)).squareRoot()
    }
}

struct SessionError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
