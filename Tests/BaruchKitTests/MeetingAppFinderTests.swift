import BaruchUI
import Testing
@testable import BaruchKit

struct MeetingAppFinderTests {
    private let running = ["com.apple.Notes", "com.google.Chrome", "com.spotify.client", "com.dictation.app", "us.zoom.xos"]

    private func pick(_ uses: [String: MeetingAppFinder.Use], last: String? = nil) -> AutomaticApp? {
        MeetingAppFinder.pick(from: uses, running: running, last: last)
    }

    @Test func theAppWithTheMicrophoneWins() {
        let uses = ["us.zoom.xos": MeetingAppFinder.Use(microphone: true, sound: true), "com.google.Chrome": .init(sound: true)]
        #expect(pick(uses, last: "com.google.Chrome") == AutomaticApp(id: "us.zoom.xos", reason: .microphone))
    }

    @Test func musicAndDictationDontWinFromACall() {
        #expect(pick(["com.spotify.client": .init(sound: true), "us.zoom.xos": .init(sound: true)], last: "com.spotify.client")?.id == "us.zoom.xos")
        #expect(pick(["com.dictation.app": .init(microphone: true), "us.zoom.xos": .init(microphone: true)])?.id == "us.zoom.xos")
    }

    @Test func soundAloneOnlyCountsForCallApps() {
        let music = ["com.spotify.client": MeetingAppFinder.Use(sound: true)]
        #expect(pick(music) == nil)
        #expect(pick(music, last: "com.google.Chrome") == AutomaticApp(id: "com.google.Chrome", reason: .lastTime))
        #expect(pick(["com.google.Chrome": .init(sound: true)]) == AutomaticApp(id: "com.google.Chrome", reason: .sound))
    }

    @Test func fallsBackToTheLastAppWhileItRuns() {
        #expect(pick([:], last: "com.google.Chrome") == AutomaticApp(id: "com.google.Chrome", reason: .lastTime))
        #expect(pick([:], last: "com.closed.app") == nil)
        #expect(pick([:]) == nil)
        #expect(pick(["com.closed.app": .init(microphone: true)]) == nil)
    }
}
