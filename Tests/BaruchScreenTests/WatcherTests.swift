import Foundation
import os
import Testing
@testable import BaruchScreen

/// A stand-in screen whose picture the test sets.
private final class FakeSource: ScreenSource {
    private let current: OSAllocatedUnfairLock<[ScreenTarget.Kind: ScreenLook]>
    init(_ looks: [ScreenTarget.Kind: ScreenLook]) { current = .init(initialState: looks) }
    func set(_ kind: ScreenTarget.Kind, _ look: ScreenLook) { current.withLock { $0[kind] = look } }
    func look(at target: ScreenTarget) async -> ScreenLook { current.withLock { $0[target.kind] ?? .none(.closed) } }
}

private func picture(_ text: String, title: String) -> ScreenLook {
    .picture(Scene(title: text, bullets: ["Some words here"]).image(), title: title)
}

private func watcher(_ source: FakeSource) -> ScreenWatcher {
    var settings = ScreenWatcher.Settings()
    settings.interval = 0.05
    settings.settleInterval = 0.02
    settings.textTimeout = 900 // the first read after a build loads Vision's models
    return ScreenWatcher(settings: settings, source: source)
}

@Suite(.timeLimit(.minutes(15))) struct WatcherTests {
    private let window = ScreenTarget(kind: .window(1), title: "Meet - abc-defg-hij", appName: "Google Chrome",
                                      appID: "com.google.Chrome")

    @Test func reportsStatesAndSkipsOtherTabs() async {
        let source = FakeSource([.window(1): picture("First slide", title: window.title)])
        let watcher = watcher(source)
        await watcher.watch(window, as: .meeting)
        var log: [String] = []
        for await event in watcher.events {
            switch event {
            case .state(let state):
                log.append("\(state)")
                switch state {
                case .otherTabInFront: source.set(.window(1), .none(.notVisible))
                case .notVisible: source.set(.window(1), picture("Second slide", title: window.title))
                case .closed: await watcher.stop()
                default: break
                }
            case .frame(let frame):
                log.append(frame.text.components(separatedBy: "\n")[0])
                source.set(.window(1), frame.text.contains("First")
                    ? picture("Private mail", title: "Inbox (3) - Gmail") : .none(.closed))
            }
        }
        #expect(log == ["watching", "First slide", "otherTabInFront", "notVisible", "watching", "Second slide",
                        "closed", "stopped"])
    }

    @Test func switchesTargetMidCall() async {
        let source = FakeSource([.window(1): picture("Their slide", title: window.title),
                                 .display(7): picture("My screen", title: "Keynote")])
        let watcher = watcher(source)
        await watcher.watch(window, as: .meeting)
        var titles: [String] = []
        for await case .frame(let frame) in watcher.events {
            titles.append(frame.windowTitle)
            if titles.count == 1 {
                await watcher.watch(ScreenTarget(kind: .display(7), title: "Built-in"), as: .shared)
            } else {
                await watcher.stop()
            }
        }
        #expect(titles == [window.title, "Keynote"])
    }

    @Test func sharedBrowserWindowKeepsEveryTab() async {
        let source = FakeSource([.window(1): picture("Demo page", title: "My product")])
        let watcher = watcher(source)
        await watcher.watch(window, as: .shared)
        for await case .frame(let frame) in watcher.events {
            #expect(frame.windowTitle == "My product")
            await watcher.stop()
        }
    }
}

@Suite struct MeetingTabTests {
    @Test(arguments: [
        ("Meet - abc-defg-hij", "Meet - abc-defg-hij - Google Chrome", true),
        ("Meet - abc-defg-hij - Camera or microphone recording - Google Chrome - Work", "Meet - abc-defg-hij", true),
        ("Meet – Weekly sync", "Meet – Weekly sync", true),
        ("Meet - abc-defg-hij", "Meet - xyz-defg-hij", false),
        ("Meet - abc-defg-hij", "Inbox (3) - Gmail", false),
        ("Meet - abc-defg-hij", "", false),
        ("Meeting | Microsoft Teams", "(2) Chat | Microsoft Teams", true),
        ("Meeting | Microsoft Teams", "Meet - abc-defg-hij", false),
        ("Custom rooms", "Custom rooms", true),
        ("Custom rooms", "News", false),
    ]) func title(chosen: String, now: String, inFront: Bool) {
        #expect(MeetingTab(title: chosen).isInFront(now) == inFront)
    }

    @Test func recognisesBrowsers() {
        #expect(ScreenTarget(kind: .window(1), title: "", appID: "com.apple.Safari").isBrowser)
        #expect(!ScreenTarget(kind: .window(1), title: "", appID: "us.zoom.xos").isBrowser)
    }
}
