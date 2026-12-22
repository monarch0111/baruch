import AVFoundation
import CoreAudio
import OSLog
import Synchronization

private let log = Logger.kit("microphone")

/// Records the microphone alone, without ScreenCaptureKit, so macOS doesn't ask to record the screen. Follows the Mac's
/// input device when a headset comes or goes. Unlike `CallCapture`'s recordings, it ends with the app by itself.
final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let onAudio: @Sendable (AVAudioPCMBuffer) -> Void
    /// Whether the Mac has no microphone left. The recording goes on when there is one again.
    private let onMissing: @Sendable (Bool) -> Void
    /// Starting and stopping a session can take a second, and sound must not wait for it.
    private let control = DispatchQueue(label: "baruch.microphone")
    private let sound = DispatchQueue(label: "baruch.microphone.sound")
    private let lastSound = Mutex<Date?>(nil)
    // Only used on `control`.
    private var session: AVCaptureSession?
    private var watch = MicrophoneWatch()
    private var timer: (any DispatchSourceTimer)?

    init(onAudio: @escaping @Sendable (AVAudioPCMBuffer) -> Void, onMissing: @escaping @Sendable (Bool) -> Void) {
        (self.onAudio, self.onMissing) = (onAudio, onMissing)
    }

    /// Returns once sound comes in.
    func start() async throws {
        guard control.sync(execute: { look() }) else { throw SessionError(String(localized: "No microphone found.")) }
        // Sound arrives even when nobody speaks, so none at all means it didn't start.
        let deadline = ContinuousClock.now + .seconds(8)
        while lastSound.withLock({ $0 == nil }) {
            guard ContinuousClock.now < deadline else { throw SessionError(String(localized: "The microphone didn't start.")) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func stop() async {
        await withCheckedContinuation { done in
            control.async { [self] in
                timer?.cancel()
                timer = nil
                close()
                sound.sync {}  // Nothing arrives after this returns.
                done.resume()
            }
        }
    }

    /// Opens the Mac's input device, and looks every second whether that is still the right one. False without any.
    private func look() -> Bool {
        if timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: control)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in _ = self?.look() }
            timer.resume()
            self.timer = timer
        }
        switch watch.next(device: Self.inputDevice, lastSound: lastSound.withLock { $0 }) {
        case .goOn: break
        case .open(let device, let wasMissing):
            close()
            do { session = try open(device) } catch {
                log.error("The microphone didn't open: \(error.localizedDescription, privacy: .public)")
            }
            if wasMissing { onMissing(false) }
        case .missing:
            close()
            onMissing(true)
        }
        return watch.device != nil
    }

    private func open(_ id: String) throws -> AVCaptureSession {
        guard let device = AVCaptureDevice(uniqueID: id) else { throw SessionError(String(localized: "No microphone found.")) }
        let session = AVCaptureSession(), input = try AVCaptureDeviceInput(device: device), output = AVCaptureAudioDataOutput()
        // One format whatever the device, so nothing after this notices a change.
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        output.setSampleBufferDelegate(self, queue: sound)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw SessionError(String(localized: "The microphone didn't start.")) }
        session.addInput(input)
        session.addOutput(output)
        session.startRunning()
        log.notice("Listening to \(device.localizedName, privacy: .public)")
        return session
    }

    private func close() {
        session?.stopRunning()
        session = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = AVAudioPCMBuffer(sample) else { return }
        lastSound.withLock { $0 = Date() }
        onAudio(buffer)
    }

    /// The input device picked in System Settings, which macOS changes by itself when a headset comes or goes.
    private static var inputDevice: String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var id: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &id) == noErr else { return nil }
        return id?.takeRetainedValue() as String?
    }
}

/// Decides when the microphone has to be opened again: another device took over, or its sound dried up, as after the Mac slept.
struct MicrophoneWatch {
    enum Step: Equatable { case goOn, open(String, wasMissing: Bool), missing }
    /// How long a device may give nothing. A Bluetooth headset takes a few seconds to start.
    static let patience: TimeInterval = 5

    /// The one that is open. Nil when there is none.
    private(set) var device: String?
    private var opened: Date?
    private var isMissing = false

    /// `device` is the Mac's input device now, and `lastSound` when sound last came in from any.
    mutating func next(device new: String?, lastSound: Date?, now: Date = Date()) -> Step {
        guard let new else {
            defer { (device, isMissing) = (nil, true) }
            return isMissing ? .goOn : .missing
        }
        let quietSince = max(opened ?? .distantPast, lastSound ?? .distantPast)
        guard new != device || now.timeIntervalSince(quietSince) >= Self.patience else { return .goOn }
        defer { (device, opened, isMissing) = (new, now, false) }
        return .open(new, wasMissing: isMissing)
    }
}
