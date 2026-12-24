@testable import BaruchCore
import BaruchNotes
import BaruchUI
import Foundation
import Synchronization
import Testing
@testable import BaruchKit

/// What another app relies on: its own store, its own AI, and what it hears about a call. Nothing is recorded.
@MainActor
struct HostTests {
    private final class FakeStore: CallStore {
        struct Broken: LocalizedError { var errorDescription: String? { "the store is locked" } }
        let saved: Mutex<[UUID: SavedCall]>
        let isBroken = Mutex(false)
        let problem: String?

        init(_ calls: [SavedCall] = [], problem: String? = nil) {
            saved = Mutex(Dictionary(uniqueKeysWithValues: calls.map { ($0.id, $0) }))
            self.problem = problem
        }

        func load() async -> (calls: [SavedCall], problem: String?) { (saved.withLock { Array($0.values) }, problem) }
        func save(_ call: SavedCall) throws {
            if isBroken.withLock({ $0 }) { throw Broken() }
            saved.withLock { $0[call.id] = call }
        }
        func delete(_ id: UUID) throws {
            if isBroken.withLock({ $0 }) { throw Broken() }
            saved.withLock { $0[id] = nil }
        }
    }

    nonisolated private static let summary = #"{"title":"Beta","summary":"Beta went well.","decisions":["Ship it"],"followUps":[],"actionItems":[],"corrections":[]}"#

    private func call(_ title: String, at seconds: Double) -> SavedCall {
        SavedCall(id: UUID(), title: title, appName: "Zoom", began: Date(timeIntervalSince1970: seconds), duration: 60, isHebrew: false)
    }

    private func make(_ store: FakeStore, assistant: HostAssistant) -> AppModel {
        let library = CallLibrary(store: store) { assistant }
        return AppModel(session: CallSession(library: library), library: library)
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func say(_ text: String, _ speaker: Speaker, in session: CallSession) {
        session.apply(TranscriptUpdate(text: text, isFinal: true, began: Date(), language: .english), from: speaker)
    }

    @Test func aStoreGivesKeepsAndDeletesCalls() async {
        let old = call("Old", at: 1), new = call("New", at: 2)
        let store = FakeStore([old, new], problem: "One call is locked.")
        let library = CallLibrary(store: store) { throw ClaudeError.notInstalled }
        await library.load()
        #expect(library.calls == [new, old] && library.problem == "One call is locked.")
        library.rename(old.id, to: "Renamed")
        library.delete([new.id])
        #expect(store.saved.withLock { $0.values.map(\.title) } == ["Renamed"])
        #expect(library.problem == nil)
    }

    @Test func aStoreThatFailsLosesNothingInMemory() async {
        let kept = call("Kept", at: 1), store = FakeStore([kept]), library = CallLibrary(store: store) { throw ClaudeError.notInstalled }
        await library.load()
        store.isBroken.withLock { $0 = true }
        #expect(library.delete([kept.id]) == (kept: [kept.id], why: "the store is locked"))
        #expect(library.calls == [kept])
        let new = call("New", at: 2)
        library.save(new)
        #expect(library.calls == [new, kept] && library.problem?.contains("the store is locked") == true)
    }

    @Test func aCallWithTheHostsAIAndLateBackground() async throws {
        let prompts = Mutex<[String]>([])
        let assistant = HostAssistant { request in
            prompts.withLock { $0.append(request.prompt) }
            return AsyncThrowingStream {
                $0.yield(request.jsonSchema == nil ? "About 340 people." : "```json\n\(Self.summary)\n```")
                $0.finish()
            }
        }
        let store = FakeStore(), model = make(store, assistant: assistant), session = model.session
        var heard: [String] = []
        model.events.began = { _ in heard.append("began") }
        model.events.lineFinished = { _, line in heard.append("\(line.side == .me ? "Me" : "Them"): \(line.text)") }
        model.events.ended = { _ in heard.append("ended") }
        model.events.notesReady = { heard.append("notes: \($0.final?.summary ?? "")") }

        session.addBackground("Too early")
        #expect(session.background.isEmpty)
        session.background = "We sell boats"
        session.beginCall()
        let id = try #require(session.callID)
        session.addBackground("Rafi leads sales")  // Before the assistant is ready.
        #expect(await eventually { session.notes != nil })
        session.addBackground("The beta had 340 people")
        say("So how many people were in the beta?", .them, in: session)
        #expect(await eventually { model.liveCall?.answers.last?.state == .done })
        #expect(prompts.withLock { $0.last?.contains("Rafi leads sales\n\nThe beta had 340 people") } == true)
        #expect(session.briefing == nil)

        say("About 340 people joined it.", .me, in: session)
        #expect(session.transcript.map(\.text) == ["So how many people were in the beta?", "About 340 people joined it."])
        await model.stop()
        #expect(heard == ["began", "Them: So how many people were in the beta?", "Me: About 340 people joined it.", "ended", "notes: Beta went well."])
        let saved = store.saved.withLock { $0[id] }
        #expect(saved?.background == "We sell boats\n\nRafi leads sales\n\nThe beta had 340 people")
        #expect(saved?.final?.decisions == ["Ship it"])
    }

    /// Questions and notes in a language Baruch itself doesn't offer, and what a host hears when the notes can't be written.
    @Test func aCallInGermanWhoseNotesFail() async throws {
        let asked = Mutex<[String]>([])
        let assistant = HostAssistant { request in
            asked.withLock { $0.append(request.instructions) }
            return AsyncThrowingStream {
                if request.jsonSchema == nil { $0.yield("Etwa 340."); $0.finish() } else { $0.finish(throwing: ClaudeError.failed("Kein Netz.")) }
            }
        }
        let store = FakeStore(), model = make(store, assistant: assistant), session = model.session
        var heard: [String] = []
        model.events.ended = { _ in heard.append("ended") }
        model.events.notesFailed = { heard.append("\($1) \($0 == session.callID)") }
        session.languageChoice = .german
        session.language = .german
        session.beginCall()
        #expect(await eventually { session.notes != nil })
        say("Wie viele Leute waren in der Beta?", .them, in: session)
        #expect(await eventually { model.liveCall?.answers.last?.state == .done })
        #expect(model.isBusy)
        await model.stop()
        #expect(heard.first == "ended" && heard.count == 2 && heard.last?.contains("Kein Netz.") == true && heard.last?.hasSuffix("true") == true)
        #expect(!model.isBusy)
        #expect(asked.withLock { !$0.isEmpty && $0.allSatisfy { $0.contains("Write in German") } })
        #expect(store.saved.withLock { $0.values.first?.language } == .german)
    }

    /// An assistant of the app's own, seen from outside `BaruchNotes`: only what is public.
    private final class Looker: Assistant {
        let prompts = Mutex<[String]>([])
        var lookups: Set<LookupKind> { [.web] }
        var canLookUp: Bool { false }
        func account() async throws -> BaruchNotes.ClaudeAccount { try await HostAssistant { _ in AsyncThrowingStream { $0.finish() } }.account() }
        func prepare(_ request: AssistantRequest) {}
        func stopWaiting() {}
        func lookUpTools(timeout: Duration) async throws -> ClaudeCLI.LookUp { throw ClaudeError.notInstalled }
        func stream(_ request: AssistantRequest) -> AsyncThrowingStream<AssistantPart, any Error> {
            prompts.withLock { $0.append(request.prompt) }
            let text = request.prompt.hasPrefix("<query>") ? "- Swift 6.4 [swift.org]"
                : request.instructions.contains("decide whether looking something up") ? #"{"kind":"web","query":"latest Swift release"}"#
                : request.jsonSchema == nil ? "Let me see." : HostTests.summary
            return HostAssistant { _ in AsyncThrowingStream { $0.yield(text); $0.finish() } }.stream(request)
        }
    }

    @Test func whatIsLookedUpIsShownAndSavedButNotInTheNotes() async throws {
        let assistant = Looker(), store = FakeStore(), library = CallLibrary(store: store) { assistant }
        let session = CallSession(library: library), model = AppModel(session: session, library: library)
        (session.looksThingsUp, session.searchesWeb) = (true, true)
        session.beginCall()
        let id = try #require(session.callID)
        #expect(await eventually { session.notes != nil })
        #expect(model.liveCall?.lookupPlaces == .init(web: true))
        say("What is the latest Swift release?", .them, in: session)
        #expect(await eventually { model.liveCall?.lookups.last?.state == .found })
        #expect(model.liveCall?.lookups.last?.facts == [.init(text: "Swift 6.4", source: "swift.org")])

        session.searchesWeb = false  // Nowhere left to look.
        model.liveActions.lookUp?()
        #expect(session.notes?.lookups.isLooking == false)
        session.searchesWeb = true

        await model.stop()
        let saved = try #require(store.saved.withLock { $0[id] })
        #expect(saved.lookups?.map(\.query) == ["latest Swift release"] && saved.lookups?.first?.isWeb == true)
        #expect(saved.final != nil && model.report(id)?.lookups.first?.facts.first?.source == "swift.org")
        #expect(assistant.prompts.withLock { $0.last?.contains("6.4") } == false)
        session.notes?.lookups.lookUpNow()
        #expect(session.notes?.lookups.isLooking == false)  // Over with the call.
    }

    @Test func aHostsAssistantOffersNoLookups() async {
        let model = make(FakeStore(), assistant: HostAssistant { _ in AsyncThrowingStream { $0.finish() } })
        model.session.beginCall()
        #expect(await eventually { model.session.notes != nil })
        #expect(model.liveCall?.lookupPlaces.isEmpty == true)
        await model.stop()
    }

    @Test func anEchoIsNeverReported() async {
        let model = make(FakeStore(), assistant: HostAssistant { _ in AsyncThrowingStream { $0.finish() } })
        var heard: [String] = []
        model.events.lineFinished = { heard.append($1.side == .me ? "Me" : "Them") }
        model.session.takesNotes = false
        model.session.beginCall()
        say("What kinds of notifications are we talking about?", .me, in: model.session)
        say("What kinds of notifications are we talking about?", .them, in: model.session)
        await model.stop()
        #expect(heard == ["Them"])
    }

    @Test func aPreparedCallKeepsWhatTheHostLeavesOut() {
        let model = make(FakeStore(), assistant: HostAssistant { _ in AsyncThrowingStream { $0.finish() } })
        let before = model.setup
        model.fill(app: "us.zoom.xos", language: nil, participants: ["Levi, Dana", "Rafi"], background: "Budget", userName: nil)
        #expect(model.setup.appID == "us.zoom.xos" && model.setup.background == "Budget")
        #expect(model.setup.language == before.language && model.setup.userName == before.userName)
        #expect(AppModel.names(in: model.setup.participants) == ["Levi Dana", "Rafi"])
    }
}
