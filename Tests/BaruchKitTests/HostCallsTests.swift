import BaruchNotes
import BaruchUI
import Foundation
import Testing
@testable import BaruchKit

/// Past calls that a host keeps in its own files.
@MainActor
struct HostCallsTests {
    private let calls = HostCalls(), model: AppModel
    private let ids = [UUID(), UUID(), UUID()]

    init() {
        let library = CallLibrary(store: nil) { throw ClaudeError.notInstalled }
        model = AppModel(session: CallSession(library: library), library: library, hostCalls: calls)
        model.show(list(["Launch", "תקציב", "Hiring"]))
    }

    private func list(_ titles: [String]) -> [HostCall] {
        zip(ids, titles).map { HostCall(id: $0, title: $1, date: Date(timeIntervalSince1970: 1000), notes: $1 == "Hiring" ? .missing : .written) }
    }

    @Test func theTextIsAskedForWhenACallIsOpened() {
        #expect(model.pastCalls.map(\.title) == ["Launch", "תקציב", "Hiring"])
        #expect(model.pastCalls.map { $0.status == nil } == [true, true, false])
        #expect(model.report(ids[0])?.state == .loading)
        calls.contents[ids[0]] = content("## Topics\n- **Budget**: Thursday")
        #expect(model.report(ids[0])?.markdown == "## Topics\n- **Budget**: Thursday" && model.report(ids[0])?.state == .ready)
        #expect(model.report(UUID()) == nil)
    }

    private func content(_ notes: String, _ language: NotesLanguage = .english) -> HostCallContent {
        var content = HostCallContent()
        (content.notes, content.language, content.state) = (notes, language, .ready)
        let time = Date(timeIntervalSince1970: 1000)
        content.transcript = [.init(side: .me, time: time, text: "Hi"), .init(side: .them, time: time, text: "Shalom", speaker: "")]
        return content
    }

    @Test func aSearchCoversTitlesHereAndTheRestAtTheHost() {
        var asked: [String] = []
        calls.actions.search = { asked.append($0) }
        model.search = " hir "
        #expect(asked == ["hir"] && model.pastCalls.map(\.title) == ["Hiring"])
        calls.found = ("hir", [ids[0]: "we should hire Dana"])
        #expect(model.pastCalls.map(\.snippet) == ["we should hire Dana", nil])
        model.search = "hire"  // Another question: the last answer doesn't count.
        #expect(model.pastCalls.isEmpty)
        model.search = ""
        #expect(asked.count == 2 && model.pastCalls.count == 3)
    }

    @Test func aDeletedCallGivesItsPlaceToTheNext() {
        var deleted: [UUID] = []
        calls.actions.delete = { deleted += $0 }
        model.selection = ids[1]
        model.askToDelete([ids[1]])
        #expect(model.deleting?.title == "תקציב")
        model.delete([ids[1]])
        #expect(deleted == [ids[1]] && model.selection == ids[1])  // The host does it, and says so with a new list.
        model.show([calls.list[0], calls.list[2]])
        #expect(model.selection == ids[2])
        model.show([])
        #expect(model.selection == nil && calls.contents.isEmpty)
    }

    @Test func severalAreOneRequestAndThoseThatStaySaySo() {
        var asked: [[UUID]] = []
        calls.actions.delete = { asked.append($0) }
        model.selected = Set(ids)
        model.delete(Set(ids))
        #expect(asked == [ids])  // In the order of the list.
        model.show([calls.list[1]])
        #expect(model.selection == ids[1])
        model.couldNotDelete([ids[1]], of: 3, why: "No permission.")
        #expect(model.report(ids[1])?.problem == .other("Not deleted: 1 of 3 calls. No permission."))
    }

    @Test func theQuestionSaysWhatElseTheHostDoes() {
        let one = model.consequence(of: 1), several = model.consequence(of: 2)
        #expect(one.contains("Trash") && several.contains("Trash") && one != several && !one.contains("\n"))
        calls.deleteNote = (one: "It goes there too.", several: "They go there too.")
        #expect(model.consequence(of: 1) == one + "\n\nIt goes there too." && model.consequence(of: 2) == several + "\n\nThey go there too.")
        calls.deleteNote = nil
        #expect(model.consequence(of: 1) == one)
    }

    @Test func aCallWhoseNotesAreBeingWrittenCanBeDeletedButNotTheOneGoingOn() async {
        model.show([HostCall(id: ids[0], title: "Now", date: Date(), notes: .writing)])
        model.askToDelete([ids[0]])
        #expect(model.deleting?.ids == [ids[0]])
        model.deleting = nil
        model.session.takesNotes = false
        model.session.beginCall()
        model.askToDelete([model.session.callID!])
        #expect(model.deleting == nil)
        model.askToDelete([model.session.callID!, ids[0]])
        #expect(model.deleting?.ids == [ids[0]])
        await model.stop()
    }

    @Test func whatLeavesHasNoMarksAndNoLinks() throws {
        calls.contents[ids[0]] = content("## Themen\n- **Budget** <b> [hier](https://x.test)\n\n1. Los", .german)
        let notes = try #require(calls.notes(ids[0]))
        #expect(notes.plain.contains("Themen\n• Budget <b> hier (https://x.test)\n1. Los"))
        #expect(notes.html.contains("<h3>Themen</h3><ul><li><b>Budget</b> &lt;b&gt; hier (https://x.test)</li></ul><ol><li value=\"1\">Los</li></ol>"))
        let file = try #require(calls.markdown(ids[0]))
        #expect(file.contains("## Transkript") && file.contains("**Ich** (") && file.contains(") Shalom") && !file.contains("]("))
        #expect(calls.transcript(ids[0]) == "\(calls.contents[ids[0]]!.transcript[0].label): Hi\nShalom")
    }

    @Test func markdownIsReadBlockByBlock() {
        let notes = NotesMarkdown("**Topics:**\n\n* a\n  - [ ] b\n---\n| A | B |\n|---|:-:|\n| 1 | 2 |\n```\n# no\n```\nend")
        #expect(notes.plainText == "Topics:\n• a\n  • b\nA · B\n1 · 2\n\n# no\n\nend")
    }

    @Test func everyLanguageHasTheWordsForAFile() {
        #expect(CallWords.table.count == 12 && CallWords.table.values.allSatisfy { $0.count == 12 && !$0.contains("") })
        var call = SavedCall(id: UUID(), title: "Appel", appName: "Zoom", began: Date(), duration: 60, isHebrew: false)
        #expect(call.markdown.contains("## Transcript"))
        call.language = .french
        #expect(call.markdown.contains("## Transcription"))
    }

    @Test func aSuggestionGivesWayToTheNextButTypedWordsStay() {
        model.suggest(participants: ["Levi, Dana"], background: "Launch")
        model.suggest(moreBackground: "Dana waits for the numbers.")
        #expect(model.setup.participants == "Levi Dana" && model.setup.background.contains("Launch") && model.setup.background.contains("numbers"))
        model.suggest(participants: ["Omer"], background: "Budget")
        #expect(model.setup.participants == "Omer" && model.setup.background == "Budget")
        model.setup.background = "Budget, and the hiring plan"
        model.suggest(participants: ["Tom"], background: "Standup")
        #expect(model.setup.participants == "Tom" && model.setup.background == "Budget, and the hiring plan")
        model.suggest(participants: [], background: "")
        #expect(model.setup.participants == "" && model.setup.background == "Budget, and the hiring plan")
    }
}
