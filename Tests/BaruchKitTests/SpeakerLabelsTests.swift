import BaruchNotes
import Foundation
import Testing
@testable import BaruchKit

struct SpeakerLabelsTests {
    typealias Key = SpeakerLabels.Key

    private func line(_ side: SpeakerLabels.Side, _ voice: Int?, _ seen: [String: Int] = [:]) -> SpeakerLabels.LineFacts {
        .init(id: UUID(), side: side, voice: voice, seen: seen)
    }
    private func voice(_ id: Int, _ direction: [Float], _ seconds: Double) -> SpeakerLabels.VoiceFacts {
        .init(id: id, direction: direction, seconds: seconds)
    }
    private func shown(_ labels: SpeakerLabels) -> [String?] {
        let names = labels.names
        return labels.lines.map { names[$0.id] }
    }

    @Test func someoneElseInTheRoomIsNotTheUser() {
        var labels = SpeakerLabels(lines: [line(.me, 1), line(.me, 2), line(.me, nil), line(.me, 2)],
                                   mine: [voice(1, [1, 0, 0], 40), voice(2, [0, 1, 0], 20)])
        // Not before the user's voice is known.
        #expect(shown(labels) == [nil, nil, nil, nil])
        labels.myVoice = [1, 0, 0]
        #expect(shown(labels) == [nil, "Speaker 2", nil, "Speaker 2"])
        #expect(labels.unnamed == [Key(side: .me, voice: 2)])
        labels.spoken = [Key(side: .me, voice: 2): "Dana", Key(side: .me, voice: 1): "Rafi"]
        #expect(shown(labels) == [nil, "Dana", nil, "Dana"])
        #expect(labels.unnamed.isEmpty)
    }

    @Test func storedVoiceFindsTheUserWhoTalksLess() {
        let labels = SpeakerLabels(lines: [line(.me, 1), line(.me, 2)],
                                   mine: [voice(1, [1, 0, 0], 90), voice(2, [0, 1, 0], 10)], myVoice: [0, 1, 0])
        #expect(shown(labels) == ["Speaker 2", nil])
    }

    @Test func doubtfulMicrophoneVoicesStayMe() {
        let user = voice(1, [1, 0, 0], 40)
        // Too short, too much like the user, and the other side heard from the speakers.
        for (other, them) in [(voice(2, [0, 1, 0], 15), []), (voice(2, [0.7, 0.71, 0], 30), []),
                              (voice(2, [0, 1, 0], 30), [voice(1, [0, 0.9, 0.4], 30)])] as [(SpeakerLabels.VoiceFacts, [SpeakerLabels.VoiceFacts])] {
            let labels = SpeakerLabels(lines: [line(.me, 1), line(.me, 2)], them: them, mine: [user, other], myVoice: [1, 0, 0])
            #expect(shown(labels) == [nil, nil])
        }
    }

    @Test func roomTileIsSharedByItsVoices() {
        let labels = SpeakerLabels(lines: [line(.them, 1, ["Board Room": 3]), line(.them, 2, ["Board Room": 4]), line(.them, 3, ["Ray Miller": 3])],
                                   spoken: [Key(side: .them, voice: 2): "Dana"])
        // "Board" alone could be a surname, "Room" isn't.
        #expect(shown(labels) == ["Speaker 2 · Board Room", "Dana · Board Room", "Ray Miller"])
        #expect(labels.allNumbers.count == 3)
    }

    @Test func oneTileWithTwoPeopleIsARoom() {
        let lines = [line(.them, 1, ["Acme TLV": 3]), line(.them, 2, ["Acme TLV": 3])]
        // Unlike voices.
        #expect(shown(.init(lines: lines, them: [voice(1, [1, 0], 20), voice(2, [0, 1], 20)])) == ["Speaker 2 · Acme TLV", "Speaker 3 · Acme TLV"])
        // Different names said aloud.
        #expect(shown(.init(lines: lines, spoken: [Key(side: .them, voice: 1): "Dana", Key(side: .them, voice: 2): "Rafi"]))
                == ["Dana · Acme TLV", "Rafi · Acme TLV"])
        // One person whose voice was split in two keeps the name.
        #expect(shown(.init(lines: lines, them: [voice(1, [1, 0], 20), voice(2, [0.7, 0.71], 20)])) == ["Acme TLV", "Acme TLV"])
    }

    @Test func screenBeatsWhatWasSaid() {
        let labels = SpeakerLabels(lines: [line(.them, 1, ["Ray Miller": 3]), line(.them, 1), line(.them, 1, ["Susan": 1]), line(.them, 2)],
                                   spoken: [Key(side: .them, voice: 1): "Roy", Key(side: .them, voice: 2): "Dana"])
        // Voice 1 saw Ray three times in four, which isn't clear, so only its own line has his name.
        #expect(shown(labels) == ["Ray Miller", "Roy", nil, "Dana"])
    }

    @Test func numbersStayWithTheirVoice() {
        var labels = SpeakerLabels(lines: [line(.them, 1), line(.them, 2), line(.them, 3)])
        #expect(shown(labels) == ["Speaker 2", "Speaker 3", "Speaker 4"])
        labels.numbers = labels.allNumbers
        labels.spoken = [Key(side: .them, voice: 1): "Dana"]
        #expect(shown(labels) == ["Dana", "Speaker 3", "Speaker 4"])
        labels.lines.insert(line(.them, 9), at: 0)  // Its text came late.
        #expect(shown(labels) == ["Speaker 5", "Dana", "Speaker 3", "Speaker 4"])
    }

    @Test func linesGetTheVoiceThatFillsTheirTime() {
        let start = Date()
        func span(_ from: Double, _ to: Double, _ voice: Int) -> VoiceTracker.Span {
            .init(began: start.addingTimeInterval(from), ended: start.addingTimeInterval(to), voice: voice)
        }
        func voice(_ from: Double, _ to: Double, exact: Bool) -> Int? {
            VoiceTracker.voice(in: [span(0, 2.8, 1), span(4, 14, 2)], from: start.addingTimeInterval(from),
                               to: start.addingTimeInterval(to), exact: exact) { $0 }
        }
        // The text came 12 s late, but the times are of the speech.
        #expect(voice(0, 2.8, exact: true) == 1)
        // A short "okay" between two people is nobody's.
        #expect(voice(2.9, 3.5, exact: true) == nil)
        #expect(voice(3.6, 4.2, exact: true) == nil)
        #expect(voice(5, 12, exact: false) == 2)
        #expect(voice(0, 7, exact: false) == nil)
        // Only the end of the line before is known yet.
        #expect(VoiceTracker.voice(in: [span(0, 2.8, 1)], from: start.addingTimeInterval(2.2), to: start.addingTimeInterval(6.5),
                                   exact: false) { $0 } == nil)
    }

    @Test func oneUnnamedVoiceStaysThem() {
        #expect(shown(.init(lines: [line(.them, 1), line(.them, 1)])) == [nil, nil])
        #expect(shown(.init(lines: [line(.them, 1), line(.them, 2)])) == ["Speaker 2", "Speaker 3"])
    }

    @Test func learnsTheUsersVoice() throws {
        #expect(MyVoice.learned(from: [voice(1, [1, 0], 50), voice(2, [0, 1], 40)], known: nil) == nil)
        #expect(MyVoice.learned(from: [voice(1, [1, 0], 20)], known: nil) == nil)
        let first = try #require(MyVoice.learned(from: [voice(1, [1, 0], 90), voice(2, [0, 1], 5)], known: nil))
        #expect(first == MyVoice(voice: [1, 0], calls: 1))
        // Someone else's voice changes nothing.
        #expect(MyVoice.learned(from: [voice(1, [0, 1], 200)], known: first) == first)
        let second = try #require(MyVoice.learned(from: [voice(1, [0, 1], 200), voice(2, [0.9, 0.4], 40)], known: first))
        #expect(second.calls == 2 && second.voice[0] > second.voice[1])

        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID())/my-voice.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try first.save(to: file)
        #expect(MyVoice.load(from: file) == first)
    }

    @Test func meetingTabs() {
        for title in ["Meet – Weekly sync - Google Chrome", "Meet - abc-defg-hij", "Zoom Meeting"] { #expect(TileWatcher.isMeetingTab(title)) }
        #expect(!TileWatcher.isMeetingTab("Inbox (3)"))
    }

    @Test func soundTimeline() {
        let sound = SoundTimeline(), now = Date()
        sound.mark(2, endingAt: now)
        #expect(sound.share(from: now.addingTimeInterval(-2), to: now) > 0.9)
        #expect(sound.share(from: now.addingTimeInterval(-8), to: now) < 0.35)
        #expect(sound.share(from: now.addingTimeInterval(1), to: now.addingTimeInterval(3)) == 0)
    }

    @Test func asksOnlyWhenANameMayBeSaid() {
        #expect(SpokenNames.mayName(["Thanks, that was useful"], participants: []))
        #expect(SpokenNames.mayName(["what does dana think"], participants: ["Dana Levi"]))
        #expect(SpokenNames.mayName(["and then Rafi will do it"], participants: []))
        #expect(SpokenNames.mayName(["קוראים לי דנה"], participants: []))
        #expect(!SpokenNames.mayName(["We shipped it. Then we waited."], participants: ["Dana"]))
    }

    @MainActor @Test func labelsForClaude() {
        func label(_ side: SpeakerLabels.Side, _ voice: Int?, room: Bool = false) -> SpokenNames.Labeled {
            .init(key: voice.map { Key(side: side, voice: $0) }, isInRoom: room, time: Date(), text: "", side: side)
        }
        #expect(label(.me, 1).line.speaker == "Me" && label(.me, 1).key == nil)
        #expect(label(.me, 2, room: true).line.speaker == "Room voice 2")
        #expect(label(.them, 2).line.speaker == "Voice 2")
        #expect(label(.them, nil).key == nil)
        #expect(TranscriptLine(speaker: .me, time: Date(), text: "", name: "Dana").label == "In the room (Dana)")
    }

    @Test func withOnlyTheMicrophoneNobodyIsMeByDefault() {
        let someone = TranscriptLine.someone
        // The user's voice isn't known: one voice may be anybody, two get numbers.
        var labels = SpeakerLabels(lines: [line(.me, 1), line(.me, nil)], mine: [voice(1, [1, 0, 0], 90)], microphoneOnly: true)
        #expect(shown(labels) == [someone, someone])
        labels.lines.append(line(.me, 2))
        #expect(shown(labels) == ["Speaker 2", someone, "Speaker 3"])
        #expect(labels.roomVoices.isEmpty)  // Either may be the user.
        labels.spoken = [Key(side: .me, voice: 2): "Dana"]
        #expect(shown(labels) == ["Speaker 2", someone, "Dana"])
    }

    @Test func withOnlyTheMicrophoneTheStoredVoiceIsMe() {
        let someone = TranscriptLine.someone
        var labels = SpeakerLabels(lines: [line(.me, 1), line(.me, 2), line(.me, 3), line(.me, nil)],
                                   mine: [voice(1, [1, 0, 0], 40), voice(2, [0, 1, 0], 30), voice(3, [0, 0, 1], 5)],
                                   myVoice: [1, 0, 0], microphoneOnly: true)
        #expect(shown(labels) == [nil, "Speaker 2", "Speaker 3", someone])
        #expect(labels.roomVoices == [2])  // Voice 3 is too short to be sure it isn't the user.

        // Someone else is known not to be the user before the user has said a word.
        labels = SpeakerLabels(lines: [line(.me, 2)], mine: [voice(2, [0, 1, 0], 30)], myVoice: [1, 0, 0], microphoneOnly: true)
        #expect(shown(labels) == ["Speaker 2"] && labels.roomVoices == [2])

        // Not alike enough to be sure, so neither the user nor someone else.
        labels.mine = [voice(2, [0.55, 0.835, 0], 40)]
        #expect(shown(labels) == [someone] && labels.roomVoices.isEmpty)
    }
}
