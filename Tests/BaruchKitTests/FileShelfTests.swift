import BaruchNotes
import BaruchUI
import Foundation
import Synchronization
import Testing
@testable import BaruchKit

struct TypedPathsTests {
    private let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "typed-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home.appending(path: "My Docs"), withIntermediateDirectories: true)
        for name in ["offer.pdf", "My Docs/Renewal offer (2).pdf", "הצעת מחיר.docx", "a.txt"] { try Data("x".utf8).write(to: home.appending(path: name)) }
    }

    private func find(_ text: String) -> [String] {
        defer { try? FileManager.default.removeItem(at: home) }
        return TypedPaths.find(in: text.replacing("HOME", with: home.path), home: home.path).map { ($0.exists ? "" : "missing ") + $0.url.path.replacing(home.path, with: "") }
    }

    @Test(arguments: [
        ("HOME/offer.pdf", ["/offer.pdf"]), ("~/offer.pdf", ["/offer.pdf"]), ("See ~/offer.pdf, please.", ["/offer.pdf"]), ("(~/offer.pdf)", ["/offer.pdf"]),
        ("file://HOME/offer.pdf", ["/offer.pdf"]), ("file://HOME/My%20Docs/Renewal%20offer%20(2).pdf", ["/My Docs/Renewal offer (2).pdf"]),
        ("\"~/My Docs/Renewal offer (2).pdf\"", ["/My Docs/Renewal offer (2).pdf"]), ("'HOME/My Docs/Renewal offer (2).pdf' is it", ["/My Docs/Renewal offer (2).pdf"]),
        ("“~/offer.pdf”", ["/offer.pdf"]),
        ("~/My Docs/Renewal offer (2).pdf has the prices", ["/My Docs/Renewal offer (2).pdf"]), (#"~/My\ Docs/Renewal\ offer\ \(2\).pdf"#, ["/My Docs/Renewal offer (2).pdf"]),
        ("המחיר ב-~/offer.pdf וגם ב~/a.txt", ["/offer.pdf", "/a.txt"]), ("x-~/offer.pdf x~/offer.pdf", []), ("Tom / Dana will bring agenda.md", []),
        ("המחיר ב ~/הצעת מחיר.docx כרגיל", ["/הצעת מחיר.docx"]), ("\u{200F}~/הצעת מחיר.docx\u{200F}", ["/הצעת מחיר.docx"]),
        ("~/offer.pdf ~/a.txt and\n~/הצעת מחיר.docx", ["/offer.pdf", "/a.txt", "/הצעת מחיר.docx"]),
        ("~/gone.pdf and more", ["missing /gone.pdf"]), ("\"~/My Docs/gone too.docx\"", ["missing /My Docs/gone too.docx"]), ("~/My Docs", ["/My Docs"]),
        ("~/off", []), ("~/", []), ("/", []), ("and/or 24/7, 40 km/h, 5 / 6", []), ("/tmp is full", []), ("https://example.com/offer.pdf", []), ("//comment.txt", []), ("/help me", []), ("don't /x 'y", []),
    ] as [(String, [String])]) func findsPathsInNotes(text: String, expected: [String]) { #expect(find(text) == expected) }
}

@MainActor
struct FileShelfTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "shelf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "Notice is sixty days.".write(to: folder.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try "A seat is 42 dollars.".write(to: folder.appending(path: "b b.txt"), atomically: true, encoding: .utf8)
    }

    private var a: String { folder.path + "/a.txt" }
    private var b: String { folder.path + "/b b.txt" }

    private func make(assistant: HostAssistant? = nil) -> AppModel {
        let library = CallLibrary(store: nil) { if let assistant { assistant } else { throw ClaudeError.notInstalled } }
        let model = AppModel(session: CallSession(library: library), library: library)
        model.shelf.pause = .milliseconds(100)
        return model
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(350)) }

    @Test func aPathInTheNotesAddsTheFileOnceTypingPauses() async {
        let model = make()
        for end in ["/a", "/a.tx", "/a.txt"] { model.typeBackground("Look at \(folder.path)\(end)") }
        #expect(model.preCall.files.isEmpty)  // Not while typing.
        #expect(await eventually { model.session.files.map(\.name) == ["a.txt"] })
        #expect(model.preCall.files.map(\.name) == ["a.txt"] && model.preCall.typedFiles == [TypedFile(name: "a.txt")])
        model.typeBackground("Look at \(a) and \"\(b)\"")
        #expect(await eventually { model.session.files.map(\.name) == ["a.txt", "b b.txt"] })
        model.addFiles([URL(filePath: a)])  // There already.
        #expect(model.preCall.files.count == 2)
    }

    @Test func problemsAreToldNextToTheNotesAndStopNothing() async {
        let model = make()
        model.typeBackground("\(folder.path)/gone.pdf\n\(folder.path)")
        #expect(await eventually { model.preCall.typedFiles.count == 2 })
        #expect(model.preCall.files.isEmpty && model.preCall.typedFiles.allSatisfy { $0.problem != nil } && model.preCall.problems.allSatisfy { $0 != .other("") })
        #expect(model.preCall.typedFiles[1].problem?.contains("folder") == true)
        model.typeBackground("Never mind")
        #expect(await eventually { model.preCall.typedFiles.isEmpty })
    }

    @Test func aRemovedFileStaysAwayWhileItsPathIsThere() async {
        let model = make()
        model.typeBackground(a)
        #expect(await eventually { model.session.files.count == 1 })
        model.shelf.remove(model.preCall.files[0].id)
        #expect(model.session.files.isEmpty && model.preCall.files.isEmpty && model.preCall.typedFiles.isEmpty)
        model.typeBackground(a + " and more words")
        model.shelf.check(model.setup.background)  // As at the start.
        await settle()
        #expect(model.preCall.files.isEmpty)
        model.typeBackground("")
        await settle()
        model.typeBackground(a)  // Written again.
        #expect(await eventually { model.session.files.count == 1 })
    }

    @Test func textFromTheHostOpensNothing() async {
        let model = make()
        model.suggest(participants: [], background: "Agenda: \(a)")
        model.shelf.check(model.setup.background)
        await settle()
        #expect(model.preCall.files.isEmpty)
        model.typeBackground("Agenda: \(a)\nand \(b)")  // The user adds to it.
        #expect(await eventually { model.session.files.map(\.name) == ["b b.txt"] })
        model.suggest(moreBackground: "Also \(folder.path)/gone.txt")
        model.shelf.check(model.setup.background)
        await settle()
        #expect(model.session.files.map(\.name) == ["b b.txt"] && model.preCall.typedFiles.map(\.name) == ["b b.txt"])
    }

    @Test func whatIsWrittenDuringACallIsForTheNext() async throws {
        let model = make(assistant: HostAssistant { _ in AsyncThrowingStream { $0.yield(#"{"title":"T","summary":"S","decisions":[],"followUps":[],"actionItems":[],"corrections":[]}"#); $0.finish() } })
        model.typeBackground(a)
        #expect(await eventually { model.session.files.count == 1 })
        model.shelf.check(model.setup.background)  // As at the start, which empties the form.
        model.setup.background = ""
        model.session.beginCall()
        #expect(await eventually { model.session.notes?.files.count == 1 })
        #expect(model.preCall.files.isEmpty && model.preCall.typedFiles.isEmpty && model.liveCall?.files.count == 1)
        model.typeBackground("See \(b)")
        await settle()
        #expect(model.session.files.map(\.name) == ["a.txt"] && model.session.notes?.files.count == 1)
        await model.stop()
        #expect(model.session.notes?.files.isEmpty != false)
        #expect(await eventually { model.session.files.map(\.name) == ["b b.txt"] })
        #expect(model.preCall.typedFiles.map(\.name) == ["b b.txt"])
    }

    @Test func onlySoManyFilesFit() async throws {
        let model = make()
        let urls = try (0...CallFile.maximumCount).map { number in
            let url = folder.appending(path: "n\(number).txt")
            try "words".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        model.addFiles(urls)
        #expect(await eventually { model.session.files.count == CallFile.maximumCount })
        guard case .failed = model.preCall.files.last?.state else { Issue.record("The last one should say why."); return }
    }

    @Test func filesServeOneCallAndOnlyTheirNamesAreKept() async throws {
        let prompts = Mutex<[String]>([])
        let model = make(assistant: HostAssistant { request in
            prompts.withLock { $0.append(request.prompt) }
            let text = request.instructions.contains("decide whether looking something up") ? #"{"kind":"files","query":"notice period"}"#
                : request.prompt.contains("<query>") ? "- It is 60 days [1]"
                : request.jsonSchema == nil ? "Let me see." : #"{"title":"T","summary":"S","decisions":[],"followUps":[],"actionItems":[],"corrections":[]}"#
            return AsyncThrowingStream { $0.yield(text); $0.finish() }
        }), session = model.session
        model.addFiles([URL(filePath: a)])
        #expect(await eventually { session.files.count == 1 })
        session.beginCall()
        let id = try #require(session.callID)
        #expect(await eventually { session.notes != nil })
        // Words with a path, from the call or the host, open nothing.
        session.addBackground(b)
        session.apply(.init(text: "What does \(b) say about the notice period?", isFinal: true, began: Date(), language: .english), from: .them)
        #expect(await eventually { model.liveCall?.lookups.last?.state == .found })
        #expect(model.liveCall?.lookups.last?.place == .files && model.liveCall?.lookups.last?.facts.first?.source == "a.txt")
        model.addFiles([URL(filePath: b)])  // During the call.
        #expect(await eventually { session.notes?.files.count == 2 })
        #expect(model.liveCall?.files.map(\.name) == ["a.txt", "b b.txt"])
        await model.stop()

        let saved = try #require(model.library.call(id))
        #expect(saved.files == ["a.txt", "b b.txt"] && saved.lookups?.first?.isFile == true && saved.lookups?.first?.isWeb == false)
        #expect(try !String(decoding: JSONEncoder().encode(saved), as: UTF8.self).contains("sixty days"))
        #expect(saved.markdown.contains("## Files for the call\n\n- a.txt\n- b b.txt") && !saved.plainText.contains("a.txt"))
        #expect(model.report(id)?.files == ["a.txt", "b b.txt"] && model.report(id)?.lookups.first?.place == .files)
        #expect(model.preCall.files.isEmpty && session.files.isEmpty)  // Not for the next one.
        let old = #"{"id":"6F1D1E0E-0000-4000-8000-000000000001","query":"q","time":0,"isWeb":true,"facts":[]}"#
        let read = try JSONDecoder().decode(SavedCall.Lookup.self, from: Data(old.utf8))
        #expect(read.isFile == nil && read.isAboutCall == nil)
    }

    @Test func whatWasFoundAboutTheCallSaysSoAfterwards() throws {
        let model = make()
        var call = SavedCall(id: UUID(), title: "Plans", appName: "Zoom", began: Date(timeIntervalSince1970: 1000), duration: 60, isHebrew: false)
        let facts = [SavedCall.Lookup.Fact(text: "They build houses", source: "example.com")]
        call.lookups = [.init(id: UUID(), time: call.began, query: "Joe", isWeb: false, facts: facts, isAboutCall: true),
                        .init(id: UUID(), time: call.began, query: "price", isWeb: false, facts: facts)]
        model.library.save(call)
        #expect(model.report(call.id)?.lookups.map(\.place) == [.call, .accounts])
        // A Baruch from before reads it too: it knows these fields and skips the new one.
        struct Before: Decodable { var id: UUID, time: Date, query: String, isWeb: Bool, facts: [SavedCall.Lookup.Fact], isFile: Bool? }
        #expect(try JSONDecoder().decode([Before].self, from: JSONEncoder().encode(call.lookups)).map(\.isWeb) == [false, false])
    }
}
