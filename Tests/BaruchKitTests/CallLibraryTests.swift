import BaruchNotes
import Foundation
import Testing
@testable import BaruchKit

/// Every test has its own temporary folder. Nothing here touches the user's saved calls or the real `claude`.
@MainActor
final class CallLibraryTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "baruch-tests-\(UUID().uuidString)")
    private var callsFolder: URL { folder.appending(path: "Calls") }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// In place of the user's Trash.
    private var trash: URL { folder.appending(path: "Trash") }
    private var store: FolderStore {
        FolderStore(folder: callsFolder) { [trash] in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: $0, to: trash.appending(path: $0.lastPathComponent))
        }
    }

    private func library(claude script: String? = nil) throws -> CallLibrary {
        guard let script else { return CallLibrary(store: store, findAssistant: { throw ClaudeError.notInstalled }) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "claude")
        try "#!/bin/sh\ncat > '\(folder.path)/input'\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return CallLibrary(store: store, findAssistant: { ClaudeCLI(executable: file, environment: ["HOME": "/nowhere"]) })
    }

    private static let reply = """
        cat <<'END'
        {"type":"result","is_error":false,"result":"","structured_output":{"summary":"All agreed.","decisions":["Ship it"],"actionItems":[{"task":"Send the plan","owner":"Maya","due":"Friday"}]}}
        END
        """

    private func call(_ title: String = "Checkout review", at seconds: Double = 1000, hebrew: Bool = false, _ words: [String] = ["Is the beta done?", "Yes, with 340 users."]) -> SavedCall {
        SavedCall(id: UUID(), title: title, appName: "Zoom", began: Date(timeIntervalSince1970: seconds), duration: 600, isHebrew: hebrew,
                  userName: "Dana", participants: ["Maya", "Tom"], background: "About the checkout",
                  transcript: words.enumerated().map { .init(id: UUID(), isMe: $0 % 2 == 1, time: Date(timeIntervalSince1970: seconds + Double($0)), text: $1) },
                  notes: .init(summary: "Talking about the beta.", decisions: ["Keep going"], followUps: ["Who signs off?"]))
    }

    private func files() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: callsFolder.path)) ?? [] }

    @Test func savedCallsComeBackNewestFirst() async throws {
        let old = call("Old", at: 1000), new = call("חדש", at: 2000, hebrew: true, ["מה שלומך?", "מצוין."])
        let first = try library()
        first.save(new)
        first.save(old)
        #expect(first.calls == [new, old])

        let second = try library()
        await second.load()
        #expect(second.calls == [new, old])
        #expect(second.problem == nil)
    }

    @Test func savingAgainReplacesTheSameFile() async throws {
        var call = call()
        let first = try library()
        first.save(call)
        call.transcript.append(.init(id: UUID(), isMe: true, time: Date(), text: "One more thing."))
        first.save(call)
        #expect(files().count == 1)

        let second = try library()
        await second.load()
        #expect(second.calls == [call])
    }

    @Test func onlyTheUserCanReadTheFiles() throws {
        let call = call()
        try library().save(call)
        func permissions(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        #expect(try permissions(callsFolder) == 0o700)
        #expect(try permissions(callsFolder.appending(path: "\(call.id.uuidString).json")) == 0o600)
    }

    @Test func damagedAndForeignFilesAreLeftAlone() async throws {
        let good = call()
        try library().save(good)
        try "{ not a call".write(to: callsFolder.appending(path: "broken.json"), atomically: true, encoding: .utf8)
        try "notes".write(to: callsFolder.appending(path: "readme.txt"), atomically: true, encoding: .utf8)

        let library = try library()
        await library.load()
        #expect(library.calls == [good])
        #expect(library.problem?.contains("1 saved call couldn't be read") == true)
        library.delete([good.id])
        #expect(Set(files()) == ["broken.json", "readme.txt"])
    }

    @Test func deletingRemovesOnlyThatCall() async throws {
        let keep = call("Keep", at: 1), drop = call("Drop", at: 2)
        let first = try library()
        first.save(keep)
        first.save(drop)
        first.delete([drop.id])
        #expect(first.calls == [keep])

        let second = try library()
        await second.load()
        #expect(second.calls == [keep])
        // Put back from the Trash, it is a call again.
        let name = "\(drop.id.uuidString).json"
        try FileManager.default.moveItem(at: trash.appending(path: name), to: callsFolder.appending(path: name))
        await second.load()
        #expect(second.calls == [drop, keep])
    }

    @Test func severalAreDeletedAtOnceAndTheNextIsSelected() throws {
        let library = try library(), model = AppModel(session: CallSession(library: library), library: library)
        let calls = (1...5).map { call("Call \($0)", at: Double($0)) }.reversed() as [SavedCall]  // Newest first, as listed.
        calls.forEach(library.save)
        model.selected = [calls[1].id, calls[2].id]
        #expect(model.selection == nil)
        model.askToDelete(model.selected)
        #expect(model.deleting?.ids == model.selected)
        model.delete(model.selected)
        #expect(library.calls == [calls[0], calls[3], calls[4]] && files().count == 3 && model.selection == calls[3].id)
        model.delete([calls[0].id])  // Not the one on screen, which stays.
        #expect(model.selection == calls[3].id)
        model.selection = calls[4].id
        model.delete([calls[4].id])  // The last in the list: the one before it.
        #expect(model.selection == calls[3].id)
        model.delete([calls[3].id])
        #expect(model.selected.isEmpty && library.calls.isEmpty && model.deleteProblem == nil)
    }

    @Test func theOthersGoWhenOneCannot() throws {
        let stuck = call("Stuck", at: 2), fine = call("Fine", at: 1)
        struct Locked: LocalizedError { var errorDescription: String? { "It is locked." } }
        let store = FolderStore(folder: callsFolder) {
            if $0.lastPathComponent.contains(stuck.id.uuidString) { throw Locked() }
            try FileManager.default.removeItem(at: $0)
        }
        let library = CallLibrary(store: store) { throw ClaudeError.notInstalled }
        let model = AppModel(session: CallSession(library: library), library: library)
        library.save(stuck)
        library.save(fine)
        model.selected = [stuck.id, fine.id]
        model.delete(model.selected)
        #expect(library.calls == [stuck] && model.selection == stuck.id)
        #expect(model.deleteProblem == "Not deleted: 1 of 2 calls. It is locked.")
        #expect(model.report(stuck.id)?.problem == .other("Not deleted: 1 of 2 calls. It is locked."))
        model.delete([stuck.id])
        #expect(model.deleteProblem == "The call couldn't be deleted: It is locked.")
        model.selection = nil
        #expect(model.deleteProblem == nil)
    }

    @Test func deletingStopsTheWritingOfNotes() async throws {
        let library = try library(claude: "sleep 30\n\(Self.reply)"), call = call()
        var failed = false
        library.onFailure = { _, _ in failed = true }
        library.save(call)
        let began = Date()
        async let summary = library.writeNotes(for: call.id)
        while !FileManager.default.fileExists(atPath: folder.appending(path: "input").path) { try await Task.sleep(for: .milliseconds(20)) }
        library.delete([call.id])
        #expect(await summary == nil)
        #expect(Date().timeIntervalSince(began) < 20 && library.writing.isEmpty && library.calls.isEmpty && !failed && files().isEmpty)
    }

    @Test func failedSaveIsReportedAndKeptInMemory() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "in the way".write(to: callsFolder, atomically: true, encoding: .utf8)
        let library = try library(), call = call()
        library.save(call)
        #expect(library.problem?.contains("couldn't be saved") == true)
        #expect(library.calls == [call])
    }

    @Test func withoutAFolderNothingIsWritten() async {
        let library = CallLibrary(store: nil) { throw ClaudeError.notInstalled }
        library.save(call())
        await library.load()
        #expect(library.calls.count == 1)
        #expect(files().isEmpty)
    }

    // MARK: Final notes

    @Test func writesNotesLaterForAnInterruptedCall() async throws {
        let call = call()
        try library().save(call)

        let library = try library(claude: Self.reply)
        await library.load()
        let summary = await library.writeNotes(for: call.id)
        #expect(summary?.summary == "All agreed.")
        #expect(library.writing.isEmpty)
        let input = try String(contentsOf: folder.appending(path: "input"), encoding: .utf8)
        for words in ["340 users", "Maya", "Dana", "About the checkout"] { #expect(input.contains(words)) }

        let again = try self.library()
        await again.load()
        #expect(again.calls.first?.final == .init(summary: "All agreed.", decisions: ["Ship it"],
                                                 actionItems: [.init(task: "Send the plan", owner: "Maya", due: "Friday")]))
        #expect(again.calls.first?.transcript == call.transcript)
    }

    @Test func failedNotesKeepTheCallAndCanBeRetried() async throws {
        let library = try library(), call = call()
        library.save(call)
        #expect(await library.writeNotes(for: call.id) == nil)
        #expect(library.failures[call.id] == .notInstalled)
        #expect(library.calls == [call])

        let working = try self.library(claude: Self.reply)
        await working.load()
        await working.writeNotes(for: call.id)
        #expect(working.failures.isEmpty && working.calls.first?.final != nil)
    }

    @Test func renamingOrDeletingWhileNotesAreWritten() async throws {
        let library = try library(claude: "sleep 0.5\n\(Self.reply)")
        let renamed = call("Before", at: 1), deleted = call("Gone", at: 2)
        library.save(renamed)
        library.save(deleted)
        async let first = library.writeNotes(for: renamed.id)
        async let second = library.writeNotes(for: deleted.id)
        while library.writing.count < 2 { await Task.yield() }
        library.rename(renamed.id, to: "After")
        library.delete([deleted.id])
        _ = await (first, second)
        #expect(library.calls.map(\.title) == ["After"])
        #expect(library.calls.first?.final != nil)
        #expect(files().count == 1)
    }

    // MARK: Search and Markdown

    @Test func searchLooksEverywhere() {
        var call = call()
        #expect(call.match("CHECKOUT") == "")
        #expect(call.match("340") == "Yes, with 340 users.")
        #expect(call.match("maya") == "Maya, Tom")
        #expect(call.match("keep going") == "Keep going")
        #expect(call.match("invoice") == nil)
        call.final = .init(summary: "Done", decisions: [], actionItems: [.init(task: "Send the invoice", owner: "Tom", due: nil)])
        #expect(call.match("invoice") == "Send the invoice · Tom")
        call.transcript = [.init(id: UUID(), isMe: false, time: Date(), text: String(repeating: "word ", count: 50) + "needle at the end")]
        let snippet = call.match("needle")
        #expect(snippet?.hasPrefix("…") == true && (snippet?.count ?? 100) < 60)
    }

    @Test func markdownHasEverythingAndNoLiveMarkup() {
        var call = call("Review", ["See [this](http://example.com) <img src=x>"])
        #expect(call.markdown.contains("## Summary from during the call\n\nTalking about the beta."))
        call.final = .init(summary: "All agreed.", decisions: ["Ship it"], actionItems: [.init(task: "Send the plan", owner: "Maya", due: "Friday")])
        let text = call.markdown
        for part in ["# Review", "With: Maya, Tom", "All agreed.", "- Ship it", "- [ ] Send the plan (Maya, Friday)", "**Them**"] { #expect(text.contains(part), "\(part)") }
        #expect(!text.contains("](http") && !text.contains("<img"))
        #expect(!text.contains("during the call"))
    }

    @Test func whatWasLookedUpIsKeptApartAndNeverSent() throws {
        var call = call("Review")
        call.final = .init(summary: "All agreed.", decisions: [], actionItems: [])
        #expect(!call.markdown.contains("Looked up"))
        call.lookups = [.init(id: UUID(), time: Date(timeIntervalSince1970: 1000), query: "price with Dana", isWeb: false,
                              facts: [.init(text: "42 dollars [here](http://example.com)", source: "Mail: Renewal")])]
        #expect(call.markdown.contains("## Looked up during the call (not said on it)\n\n**price with Dana**\n\n- 42 dollars [here] (http://example.com) (Mail: Renewal)\n\n## Transcript"))
        #expect(call.match("42 dollars") != nil)
        for text in [call.plainText, call.html, call.email?.absoluteString.removingPercentEncoding ?? "42"] { #expect(!text.contains("42")) }
        #expect(!call.linesForNotes.contains { $0.text.contains("42") } && !call.notesConfiguration.background.contains("42"))
        #expect(try JSONDecoder().decode(SavedCall.self, from: JSONEncoder().encode(call)) == call)
    }

    @Test func callsSavedBeforeLookupsStillOpen() throws {
        let old = #"{"id":"6F1D1E0E-0000-4000-8000-000000000001","title":"Old","appName":"Zoom","began":0,"duration":60,"isHebrew":false,"userName":"","participants":[],"background":"","transcript":[],"notes":{"summary":"","decisions":[],"followUps":[]}}"#
        let call = try JSONDecoder().decode(SavedCall.self, from: Data(old.utf8))
        #expect(call.title == "Old" && call.lookups == nil)
        #expect(try !String(decoding: JSONEncoder().encode(call), as: UTF8.self).contains("lookups"))
    }

    @Test func sharedNotesAreReadableAndSafe() throws {
        var call = call("Review & plans", ["A secret aside"])
        call.userName = "Dana"
        call.final = .init(summary: "They met.\n- Beta <b>went</b> well", decisions: ["Ship it"],
                           actionItems: [.init(task: "Send the plan", owner: "Me", due: "Friday"), .init(task: "Test", owner: "Maya", due: nil)])
        #expect(call.plainText.contains("They met.\n• Beta"))
        #expect(call.plainText.contains("Action items\n• Send the plan (Dana, Friday)\n• Test (Maya)"))
        #expect(call.html.contains("<li>Beta &lt;b&gt;went&lt;/b&gt; well</li></ul>") && call.html.contains("Review &amp; plans"))
        #expect(!call.plainText.contains("secret") && !call.html.contains("secret"))  // The transcript stays here.

        call.title = "x&bcc=someone@example.com ?שלום"
        let email = try #require(call.email?.absoluteString)
        #expect(email.hasPrefix("mailto:?subject=") && email.filter { $0 == "&" }.count == 1 && !email.contains("@"))
        #expect(email.removingPercentEncoding?.contains("שלום") == true)
    }

    @Test func misheardWordsAreRightOnScreenAndKeptInTheFile() {
        var call = call("Review", ["the walls are load batting", "Combatting it. Hermit fees"])
        call.final = .init(summary: "", decisions: [], actionItems: [], corrections: [.init(heard: "batting", meant: "bearing"), .init(heard: "hermit", meant: "permit")])
        let shown = call.readable.map(\.text).joined(separator: " ")
        #expect(shown == "the walls are load bearing Combatting it. Permit fees")
        #expect(call.transcript[0].text == "the walls are load batting")
        #expect(call.markdown.contains("load bearing"))
    }

    @Test func notesNameACallOnlyIfTheUserDidNot() async throws {
        let script = """
            #!/bin/sh
            cat > /dev/null
            echo '{"type":"result","is_error":false,"result":"","structured_output":{"title":"Kickoff with Maya","summary":"S","decisions":[],"actionItems":[],"corrections":[]}}'
            """
        let library = try library(claude: script)
        var plain = call("x", ["Hello"]), named = call("My own name", ["Hello"])
        plain.title = SavedCall.title(app: plain.appName, participants: plain.participants)
        named.id = UUID()
        for call in [plain, named] {
            library.save(call)
            await library.writeNotes(for: call.id)
        }
        #expect(library.call(plain.id)?.title == "Kickoff with Maya")
        #expect(library.call(named.id)?.title == "My own name")
    }

    @Test func hebrewMarkdownUsesHebrewHeadings() {
        let text = call(hebrew: true, ["שלום"]).markdown
        #expect(text.contains("## תמלול") && text.contains("**הם**") && !text.contains("Transcript"))
    }

    @Test func exportedFileNameIsSafe() {
        let name = call("Q1/Q2: plans").fileName
        #expect(!name.contains("/") && !name.contains(":") && name.hasSuffix(".md"))
    }

    @Test func participantsAreSplitIntoNames() {
        #expect(AppModel.names(in: " Maya, Tom;\nדנה לוי ,, ") == ["Maya", "Tom", "דנה לוי"])
    }
}
