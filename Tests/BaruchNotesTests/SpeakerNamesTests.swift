import Foundation
import Testing
@testable import BaruchNotes

struct SpeakerNamesTests {
    private let call: [LabeledLine] = [
        ("Me", "Hi all, thanks for joining."),                       // 0
        ("Speaker A", "Hi, I'm Dana, I run the design team."),        // 1
        ("Me", "Great. Rafy, can you start with the numbers?"),       // 2
        ("Speaker B", "Sure, revenue is up eight percent."),          // 3
        ("Me", "Thanks Rafi. And the costs?"),                        // 4
        ("Speaker B", "Flat, mostly."),                               // 5
        ("Speaker C", "Can I add something about hiring?"),           // 6
        ("Me", "Omri, what do you think?"),                           // 7
        ("Speaker A", "I'd wait a quarter."),                         // 8
    ].enumerated().map { index, line in
        LabeledLine(speaker: line.0, time: Date(timeIntervalSince1970: Double(index * 5)), text: line.1)
    }

    private let participants = ["Dana Levi", "Rafi Cohen", "Omri"]

    private func reply(_ speakers: String) -> String {
        FakeClaude.result(json: #"{"speakers":[\#(speakers.split(whereSeparator: \.isNewline).joined())]}"#)
    }

    private func names(_ speakers: String, userName: String = "Noa", participants: [String]? = nil) async throws
        -> ([SpeakerName], FakeClaude) {
        let fake = try FakeClaude(reply(speakers))
        let found = try await SpeakerNamer(assistant: fake.cli).names(for: call, participants: participants ?? self.participants,
                                                                 userName: userName)
        return (found.names, fake)
    }

    @Test func namesVoicesFromIntroductionsAndBeingAddressedTwice() async throws {
        let (found, fake) = try await names("""
            {"label":"Speaker A","name":"Dana Levi","evidence":[{"kind":"introduced","line":1,"said":"Dana"}]},
            {"label":"Speaker B","name":"Rafi Cohen","evidence":[{"kind":"called_next","line":2,"said":"Rafy"},
             {"kind":"named_after","line":4,"said":"Rafi"}]}
            """)
        #expect(found.map(\.label) == ["Speaker A", "Speaker B"])
        #expect(found.map(\.name) == ["Dana Levi", "Rafi Cohen"])
        #expect(found[1].evidence.map(\.kind) == [.calledNext, .namedAfter])

        let shown = SpeakerNamer.displayNames(for: call, names: found)
        #expect(shown == ["Me": "Me", "Speaker A": "Dana Levi", "Speaker B": "Rafi Cohen", "Speaker C": "Speaker 2"])

        // What was said goes through stdin, never on the command line.
        let input = fake.saved("input"), arguments = fake.saved("arguments")
        #expect(input.contains("[1] Speaker A: Hi, I'm Dana") && input.contains("Rafi Cohen") && input.contains("Noa"))
        #expect(!arguments.contains("Dana Levi") && !arguments.contains("Rafi Cohen") && !arguments.contains("Noa") && !arguments.contains("revenue"))
        #expect(arguments.contains("--json-schema"))
    }

    @Test func beingAddressedOnceIsNotEnough() async throws {
        let (found, _) = try await names("""
            {"label":"Speaker B","name":"Rafi Cohen","evidence":[{"kind":"called_next","line":2,"said":"Rafy"}]}
            """)
        #expect(found.isEmpty)
    }

    @Test func dropsEvidenceThatIsNotInTheTranscript() async throws {
        let (found, _) = try await names("""
            {"label":"Speaker C","name":"Omri","evidence":[{"kind":"introduced","line":6,"said":"Omri"}]},
            {"label":"Speaker A","name":"Dana Levi","evidence":[{"kind":"introduced","line":40,"said":"Dana"}]}
            """)
        #expect(found.isEmpty)
    }

    @Test func dropsANameWhenSomeoneElseAnswered() async throws {
        // "Omri, what do you think?" is answered by Speaker A, so it says nothing about Speaker C.
        let (found, _) = try await names("""
            {"label":"Speaker C","name":"Omri","evidence":[{"kind":"called_next","line":7,"said":"Omri"},
             {"kind":"introduced","line":3,"said":"Omri"}]}
            """)
        #expect(found.isEmpty)
    }

    @Test func neverGivesAVoiceTheUsersName() async throws {
        let (found, _) = try await names("""
            {"label":"Speaker A","name":"Dana","evidence":[{"kind":"introduced","line":1,"said":"Dana"}]}
            """, userName: "Dana", participants: ["Rafi Cohen"])
        #expect(found.isEmpty)
        let (unlisted, _) = try await names("""
            {"label":"Speaker A","name":"Dana","evidence":[{"kind":"introduced","line":1,"said":"Dana"}]}
            """, userName: "Dana Katz", participants: ["Rafi Cohen"])
        #expect(unlisted.isEmpty)
    }

    @Test func mixedEvidenceLeavesAVoiceUnnamed() async throws {
        let (found, _) = try await names("""
            {"label":"Speaker A","name":"Dana Levi","evidence":[{"kind":"introduced","line":1,"said":"Dana"}]},
            {"label":"Speaker A","name":"Omri","evidence":[{"kind":"called_next","line":7,"said":"Omri"}]}
            """)
        #expect(found.isEmpty)
    }

    @Test func oneNameOnTwoVoicesNeedsBothToSayIt() async throws {
        let (found, _) = try await names("""
            {"label":"Speaker A","name":"Rafi Cohen","evidence":[{"kind":"called_next","line":7,"said":"Omri"},
             {"kind":"named_after","line":4,"said":"Rafi"}]},
            {"label":"Speaker B","name":"Rafi Cohen","evidence":[{"kind":"called_next","line":2,"said":"Rafy"},
             {"kind":"named_after","line":4,"said":"Rafi"}]}
            """)
        // Speaker A's evidence doesn't hold up, so only B keeps the name.
        #expect(found.map(\.label) == ["Speaker B"])
    }

    @Test func aNameNotListedNeedsAnIntroduction() async throws {
        let (introduced, _) = try await names("""
            {"label":"Speaker A","name":"Dana","evidence":[{"kind":"introduced","line":1,"said":"Dana"}]}
            """)
        // Dana resembles the listed Dana Levi, so the list's spelling wins.
        #expect(introduced.map(\.name) == ["Dana Levi"])

        let fake = try FakeClaude(reply("""
            {"label":"Speaker A","name":"Dana","evidence":[{"kind":"introduced","line":1,"said":"Dana"}]},
            {"label":"Speaker B","name":"Rafi","evidence":[{"kind":"called_next","line":2,"said":"Rafy"},
             {"kind":"named_after","line":4,"said":"Rafi"}]}
            """))
        let found = try await SpeakerNamer(assistant: fake.cli).names(for: call, participants: [])
        #expect(found.names.map(\.name) == ["Dana"])
    }

    @Test func aWrongAnswerIsAnError() async throws {
        let fake = try FakeClaude(FakeClaude.result(json: #"{"speakers":"none"}"#))
        await #expect(throws: ClaudeError.self) {
            _ = try await SpeakerNamer(assistant: fake.cli).names(for: call, participants: participants)
        }
    }

    @Test func onlyTheUserSpokeSoNothingIsAsked() async throws {
        let fake = try FakeClaude(reply(""))
        let found = try await SpeakerNamer(assistant: fake.cli).names(for: [call[0]], participants: participants)
        #expect(found.names.isEmpty)
        #expect(fake.runs == 0)
    }

    @Test func spellingsCloseEnoughToTheName() {
        #expect(SpeakerNamer.matches("Rafy", "Rafi Cohen"))
        #expect(SpeakerNamer.matches("Alima", "Alima Bucciantini"))
        #expect(!SpeakerNamer.matches("Dan", "Dana Levi"))
        #expect(!SpeakerNamer.matches("Omri", "Dana Levi"))
        #expect(SpeakerNamer.matches("דנה", "Dana Levi")) // other scripts can't be compared here
    }
}
