import AppKit
import BaruchCore

/// Unattended run for tests:
/// Baruch -test-app <bundle id> -test-language hebrew -test-mic me.wav -test-start-file start.txt -test-seconds 30 -test-output out.txt
/// Once Baruch is listening it writes a time to the start file. Both sides of the fake call start talking then.
@MainActor
enum AutomatedRun {
    static var isRequested: Bool { UserDefaults.standard.string(forKey: "test-app") != nil }

    static func runIfRequested(_ session: CallSession) async {
        let options = UserDefaults.standard  // Reads "-key value" launch arguments.
        guard let app = options.string(forKey: "test-app"), let output = options.string(forKey: "test-output"),
              let microphone = options.string(forKey: "test-mic") else { return }
        session.appID = app
        session.language = CallLanguage(rawValue: options.string(forKey: "test-language") ?? "") ?? .english
        session.usesMicrophone = false
        if options.bool(forKey: "test-restart") {  // A short first call, to prove a second one works.
            await session.start()
            try? await Task.sleep(for: .seconds(3))
            await session.stop()
        }
        await session.start()
        if session.state == .listening {
            let begin = Date().addingTimeInterval(2)
            session.play(URL(fileURLWithPath: microphone), as: .me, at: begin)
            if let file = options.string(forKey: "test-start-file") {
                try? "\(begin.timeIntervalSince1970)".write(toFile: file, atomically: true, encoding: .utf8)
            }
            let end = begin.addingTimeInterval(max(options.double(forKey: "test-seconds"), 3))
            while session.state == .listening && Date() < end { await pause() }
            await session.stop()
            while session.state != .idle { await pause() }  // The call may already be ending by itself.
            await pause()
        }
        let result = session.plainText + (session.error.map { "\nERROR: \($0)" } ?? "") + "\n"
        try? result.write(toFile: output, atomically: true, encoding: .utf8)
        NSApplication.shared.terminate(nil)
    }

    private static func pause() async { try? await Task.sleep(for: .milliseconds(200)) }
}
