import AppKit
import BaruchCore
import BaruchKit
import BaruchUI

/// Unattended run for tests:
/// Baruch -test-app <bundle id> -test-language hebrew -test-mic me.wav -test-start-file start.txt -test-seconds 30 -test-output out.txt
/// -test-app microphone hears -test-mic and no app, as with "Microphone only".
/// -test-restart YES makes a short first call. -test-cancel <ms> first starts a call and gives it up that long after.
/// -test-exit quit|term|kill ends Baruch while its recording is starting, -test-exit-delay <ms> after that began.
/// -test-name, -test-participants "A, B" and -test-background are what the user would fill in before the call.
/// -test-my-voice <file> is the user's stored voice, to test telling people in the room apart (see MyVoice).
/// -test-side left|right sends the window to that side of the screen.
/// -test-stay-open YES leaves Baruch open at the end, to look at the result.
/// Once Baruch is listening it writes a time to the start file. Both sides of the fake call start talking then.
@MainActor
enum AutomatedRun {
    static var side: WindowPlace.Edge? { UserDefaults.standard.string(forKey: "test-side").flatMap(WindowPlace.Edge.init) }
    /// -test-tiles-any-tab YES reads names off recorded meetings played in any browser tab.
    static var readsAnyTab: Bool { UserDefaults.standard.bool(forKey: "test-tiles-any-tab") }
    static var isRequested: Bool { UserDefaults.standard.string(forKey: "test-app") != nil }

    static func runIfRequested(_ session: CallSession) async {
        let options = UserDefaults.standard  // Reads "-key value" launch arguments.
        guard let app = options.string(forKey: "test-app"), let output = options.string(forKey: "test-output"),
              let microphone = options.string(forKey: "test-mic") else { return }
        session.appID = app
        session.usesOnlyMicrophone = app == "microphone"
        session.language = CallLanguage(rawValue: options.string(forKey: "test-language") ?? "") ?? .english
        session.usesMicrophone = false
        session.myVoiceFile = options.string(forKey: "test-my-voice").map { URL(fileURLWithPath: $0) }
        session.takesNotes = options.bool(forKey: "test-notes")
        session.userName = options.string(forKey: "test-name") ?? ""
        session.participants = (options.string(forKey: "test-participants") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        session.background = options.string(forKey: "test-background") ?? ""
        if let way = options.string(forKey: "test-exit") { exitWhileStarting(way, delay: options.integer(forKey: "test-exit-delay")) }
        var warnings: [String] = []
        if options.object(forKey: "test-cancel") != nil {
            async let start: Void = session.start()
            try? await Task.sleep(for: .milliseconds(options.integer(forKey: "test-cancel")))
            await session.stop()
            await start
            if Recordings.isActive || session.state != .idle { warnings.append("The cancelled call left something running.") }
        }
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
            while session.state == .listening && Date() < end {
                if let warning = session.silenceWarning, warnings.last != warning { warnings.append(warning) }
                await pause()
            }
            await session.stop()
            while session.state != .idle { await pause() }  // The call may already be ending by itself.
            while session.isWritingFinalNotes { await pause() }
            await pause()
        }
        let notes = session.finalNotes.map { "\n\n" + $0.markdown(title: "Final notes", date: Date(), language: session.language == .hebrew ? .hebrew : .english) } ?? ""
        let problem = session.notesProblem.map { "\nNOTES PROBLEM: \($0)" } ?? ""
        let result = session.plainText + warnings.map { "\nWARNING: \($0)" }.joined() + notes + problem + (session.error.map { "\nERROR: \($0)" } ?? "") + "\n"
        try? result.write(toFile: output, atomically: true, encoding: .utf8)
        if !options.bool(forKey: "test-stay-open") { NSApplication.shared.terminate(nil) }
    }

    private static func exitWhileStarting(_ way: String, delay: Int) {
        Thread.detachNewThread {  // Not a task, so nothing else can hold it up.
            while !Recordings.isActive { usleep(500) }
            usleep(UInt32(delay) * 1_000)
            switch way {
            case "quit": CleanExit.onMain { NSApplication.shared.terminate(nil) }
            case "term": kill(getpid(), SIGTERM)
            default: kill(getpid(), SIGKILL)
            }
        }
    }

    private static func pause() async { try? await Task.sleep(for: .milliseconds(200)) }
}
