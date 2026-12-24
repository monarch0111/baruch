@testable import BaruchCore
import BaruchNotes
import BaruchUI
import Foundation
import Testing
@testable import BaruchKit

/// Runs calls without recording any sound: lines are put in by hand, and a script stands in for `claude`.
@MainActor
final class CallSessionTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "baruch-tests-\(UUID().uuidString)")
    private var callsFolder: URL { folder.appending(path: "Calls") }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Live notes, the streamed answer and the final notes all come from the one script.
    private static let script = """
        #!/bin/sh
        if [ "$1" = auth ]; then echo '{"loggedIn":true,"email":"dana@example.com"}'; exit; fi
        cat > /dev/null
        cat <<'END'
        {"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"About 340 people."}}}
        {"type":"result","is_error":false,"result":"About 340 people.","structured_output":{"summary":"Beta went well.","decisions":["Ship it"],"followUps":["Who signs off?"],"actionItems":[{"task":"Send the plan"}]}}
        END
        """

    private func make() throws -> (session: CallSession, library: CallLibrary) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "claude")
        try Self.script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let library = CallLibrary(store: FolderStore(folder: callsFolder), findAssistant: { ClaudeCLI(executable: file, environment: ["HOME": "/nowhere"]) })
        return (CallSession(library: library), library)
    }

    private func onDisk() async -> [SavedCall] {
        let library = CallLibrary(store: FolderStore(folder: callsFolder)) { throw ClaudeError.notInstalled }
        await library.load()
        return library.calls
    }

    private func say(_ text: String, _ speaker: Speaker, final: Bool = true, in session: CallSession) {
        session.apply(TranscriptUpdate(text: text, isFinal: final, began: Date(), language: .english), from: speaker)
    }

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<100 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test func anEarlierCallHasItsNotesAndWhoWasThere() throws {
        var call = SavedCall(id: UUID(), title: "Daily", appName: "Zoom", began: .now, duration: 60, isHebrew: false, participants: ["Omar"])
        call.transcript = [.init(id: UUID(), isMe: false, time: .now, text: "Done.", name: "Dana"), .init(id: UUID(), isMe: true, time: .now, text: "Great.")]
        #expect(EarlierCall(call) == nil)  // Nothing is known of it yet.
        call.notes = .init(summary: "So far", decisions: [], followUps: ["Who signs?"])
        #expect(EarlierCall(call)?.openItems == ["Who signs?"])
        call.final = .init(summary: "All done", decisions: ["Ship it"], actionItems: [.init(task: "Send it", owner: "Dana", due: "Friday")])
        let earlier = try #require(EarlierCall(call))
        #expect(earlier.summary == "All done" && earlier.people == ["Omar", "Dana"] && earlier.decisions == ["Ship it"])
        #expect(earlier.openItems == ["Dana: Send it (Friday)"] && earlier.transcript?() == "Dana: Done.\nMe: Great.")
    }

    @Test func theCallInProgressIsNeverAmongTheEarlierOnes() async throws {
        let (session, library) = try make()
        var old = SavedCall(id: UUID(), title: "Daily", appName: "Zoom", began: Date(timeIntervalSinceNow: -86_400), duration: 60, isHebrew: false)
        old.notes.summary = "Old notes"
        library.save(old)
        session.beginCall()
        #expect(await eventually { session.notes != nil })
        let notes = try #require(session.notes)
        say("We start on Monday.", .them, in: session)
        await notes.updateNotes()
        session.save()
        #expect(library.call(session.callID)?.notes.summary == "Beta went well.")  // It has notes, so only its id keeps it out.
        #expect(notes.earlierCalls.map(\.summary) == ["Old notes"])
        library.delete([old.id])
        #expect(notes.earlierCalls.isEmpty)
        await session.stop()
    }

    @Test func aCallIsOnDiskWhileItIsStillRunning() async throws {
        let (session, _) = try make()
        session.takesNotes = false
        session.beginCall()
        say("We start on Monday.", .them, in: session)
        #expect(await eventually { await self.onDisk().first?.transcript.map(\.text) == ["We start on Monday."] })
        #expect(session.state == .listening)
        await session.stop()
    }

    @Test func theOtherSideHeardThroughTheMicrophoneIsDropped() async throws {
        let (session, _) = try make()
        session.takesNotes = false
        session.beginCall()
        // The microphone's copy can come first or second.
        say("Good question. Assume the users are spread across the globe.", .me, in: session)
        say("Good question. Assume the users are spread across the globe.", .them, in: session)
        say("What kinds of notifications are we talking about?", .them, in: session)
        say("What kinds of notifications are we talking about?", .me, in: session)
        say("Mostly emails about payments, I think.", .me, in: session)
        say("Yes.", .me, in: session)
        #expect(session.lines.map(\.speaker) == [.them, .them, .me, .me])
        #expect(session.lines.last?.text == "Yes.")
        await session.stop()
    }

    @Test func finishedLinesGoWhereTheirSpeechBegan() async throws {
        let (session, _) = try make()
        session.takesNotes = false
        session.beginCall()
        let now = Date()
        func update(_ text: String, final: Bool, from: Double = 0, to: Double = 0) -> TranscriptUpdate {
            .init(text: text, isFinal: final, began: final ? now.addingTimeInterval(from) : nil,
                  ended: final ? now.addingTimeInterval(to) : nil, language: .english)
        }
        // Shown live first, but it began after the user's sentence, whose text came later.
        session.apply(update("Perfect, then I", final: false), from: .them)
        session.apply(update("Perfect, then I will do it.", final: true, from: 9, to: 12), from: .them)
        session.apply(update("I will add an alert.", final: true, from: 1, to: 8), from: .me)
        #expect(session.lines.map(\.text) == ["I will add an alert.", "Perfect, then I will do it."])
        await session.stop()
    }

    @Test func shortRepliesAreNeverEchoes() {
        #expect(!CallSession.repeats("Yes, okay.", "Yes, okay."))
        #expect(CallSession.repeats("And how often does a typical user get one? So are we sending SMS",
                                    "And how often does a typical user get one?") == false)
    }

    @Test func quittingKeepsEvenTheUnfinishedSentence() async throws {
        let (session, _) = try make()
        session.takesNotes = false
        session.beginCall()
        say("Monday works.", .me, in: session)
        say("And then we", .them, final: false, in: session)
        session.save()  // What the app does as it quits.
        #expect(await onDisk().first?.transcript.map(\.text) == ["Monday works.", "And then we"])
        await session.stop()
    }

    @Test func aSilentCallLeavesNothing() async throws {
        let (session, library) = try make()
        session.beginCall()
        await session.stop()
        #expect(library.calls.isEmpty)
        #expect(await onDisk().isEmpty)
    }

    @Test func notesAndAnswersReachTheScreenAndTheFile() async throws {
        let (session, library) = try make()
        let model = AppModel(session: session, library: library)
        session.participants = ["Maya"]
        session.beginCall()
        let id = try #require(session.callID)
        model.selection = id
        #expect(await eventually { session.notes != nil })
        say("So how many people were in the beta?", .them, in: session)
        #expect(await eventually { model.liveCall?.answers.last?.state == .done })
        #expect(model.liveCall?.answers.last?.text == "About 340 people.")
        #expect(model.liveCall?.answers.last?.question == "So how many people were in the beta?")

        await session.notes?.updateNotes()
        #expect(model.liveCall?.notes.summary == "Beta went well.")
        #expect(model.liveCall?.notes.followUps == ["Who signs off?"])
        #expect(await eventually { model.liveCall?.notesUpdatedAt != nil })
        #expect(await eventually { await self.onDisk().first?.notes.summary == "Beta went well." })

        // Old calls stay open to browse, and the running one isn't listed among them.
        #expect(model.ongoing?.id == id && model.pastCalls.isEmpty)
        model.selection = nil
        #expect(session.state == .listening)

        await session.stop()
        #expect(session.finalNotes?.actionItems.map(\.task) == ["Send the plan"])
        #expect(model.ongoing == nil && model.liveCall == nil)
        #expect(model.pastCalls.map(\.title) == ["Call with Maya"])
        #expect(model.report(id)?.state == .ready)
        #expect(await onDisk().first?.final?.decisions == ["Ship it"])
    }

    @Test func aNewCallDoesNotLoseTheNotesOfTheLast() async throws {
        let (session, library) = try make()
        session.beginCall()
        let first = try #require(session.callID)
        #expect(await eventually { session.notes != nil })
        say("Short call.", .me, in: session)
        async let ending: Void = session.stop()
        #expect(await eventually { session.state == .idle })
        session.takesNotes = false
        session.beginCall()
        await ending
        #expect(library.call(first)?.final?.summary == "Beta went well.")
        #expect(session.callID != first)
        await session.stop()
    }

    @Test func withOnlyTheMicrophoneNothingIsCreditedToTheUserUnheard() async throws {
        let (session, library) = try make()
        let model = AppModel(session: session, library: library)
        session.takesNotes = false
        session.microphoneOnly = .noPermission
        session.beginCall()
        say("I will send the plan on Monday.", .me, in: session)
        #expect(session.transcript.map(\.side) == [.them] && session.transcript.first?.speaker == TranscriptLine.someone)
        #expect(model.liveCall?.microphoneOnly == .noPermission && model.liveCall?.knowsUserVoice == false)
        #expect(session.silenceWarning == nil && session.endsAt == nil)
        await session.stop()
        #expect(session.microphoneOnly == .noPermission)  // A host can still see it afterwards.

        let saved = try #require(await onDisk().first)
        #expect(saved.microphoneOnly == true && saved.title == "Conversation" && saved.firstTitle == saved.title)
        #expect(saved.transcript.map(\.isMe) == [false] && saved.markdown.contains("**\(TranscriptLine.someone)**"))
        #expect(saved.linesForNotes.map(\.label) == ["Them (\(TranscriptLine.someone))"] && saved.notesConfiguration.microphoneOnly)
    }

    @Test func callsSavedBeforeMicrophoneOnlyStillLoad() throws {
        let call = SavedCall(id: UUID(), title: "Zoom call", appName: "Zoom", began: Date(timeIntervalSince1970: 1), duration: 60, isHebrew: false)
        let data = try JSONEncoder().encode(call)
        #expect(!String(decoding: data, as: UTF8.self).contains("microphoneOnly"))
        let loaded = try JSONDecoder().decode(SavedCall.self, from: data)
        #expect(loaded == call && loaded.firstTitle == "Zoom call" && !loaded.notesConfiguration.microphoneOnly)
    }

    @Test func aCallThatIsGettingReadyCanBeGivenUp() async throws {
        let (session, library) = try make()
        let model = AppModel(session: session, library: library)
        session.usesMicrophone = false
        session.tellsVoicesApart = false
        session.takesNotes = false
        var began = false
        model.events.began = { _ in began = true }
        let start = Task { await model.start(microphoneOnly: true, language: .english) }
        #expect(await eventually { session.state == .preparing })
        await model.stop()
        #expect(session.state == .idle && session.error == nil && session.callID == nil && !began)
        await start.value
        #expect(session.state == .idle && !Recordings.isActive && library.calls.isEmpty)
        #expect(model.setup.microphoneOnly)  // What was filled in is still there.
    }
}
