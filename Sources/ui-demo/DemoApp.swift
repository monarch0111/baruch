import BaruchUI
import SwiftUI

struct DemoApp: App {
    @State private var selection: String? = Screens.all[0].name
    @State private var player = CallPlayer()

    init() { NSApplication.shared.setActivationPolicy(.regular) }

    var body: some Scene {
        Window("Baruch UI demo", id: "demo") {
            NavigationSplitView {
                List(Screens.all, selection: $selection) { Text($0.name) }
                Button("Play a call in the side panel") { player.play() }.padding()
            } detail: {
                if let screen = Screens.all.first(where: { $0.name == selection }) {
                    screen.view.frame(width: screen.size?.width, height: screen.size?.height).id(screen.name)
                }
            }
        }
        .defaultSize(width: 1100, height: 820)
        MenuBarExtra {
            MenuBarView(call: player.call, detectedApp: nil, recent: Samples.history, panelVisible: true,
                        actions: .init(start: { player.play() }, stop: { player.stop() }, togglePanel: { player.togglePanel() }, openMain: {},
                                       quit: { NSApp.terminate(nil) }, open: { _ in }, pause: { player.pause() }, resume: { player.resume() }))
        } label: {
            MenuBarIcon(status: player.call?.status)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Plays the sample call: transcript lines, a streamed answer, then notes.
@MainActor @Observable final class CallPlayer {
    var call: LiveCall?
    var levels = AudioLevels()
    @ObservationIgnored private var panel: SidePanel?
    @ObservationIgnored private var script: Task<Void, any Error>?

    func play() {
        stop()
        var fresh = Samples.live(answers: [], notes: LiveNotes())
        fresh.transcript = []
        fresh.detectedLanguage = nil
        fresh.clock = CallClock(runningSince: Date())
        call = fresh
        if panel == nil { panel = SidePanel(PlayerView(player: self)) }
        panel?.show()
        script = Task {
            for line in Samples.transcriptEnglish {
                try await say(line)
                if call?.transcript.count == 2 { call?.detectedLanguage = .english }
                if line.text.contains("Tom thinks") { call?.notes = LiveNotes(followUps: Array(Samples.notes.followUps.prefix(1)), summary: "Reviewing beta results for the new checkout.") }
            }
            try await answer(Samples.question, Samples.answer)
            call?.notes = Samples.notes
            try await say(TranscriptLine(side: .them, time: Date(), text: "Is anything blocking the mobile release?"))
            try await answer(Samples.earlierAnswer.question, Samples.earlierAnswer.text)
            levels = AudioLevels()
        }
    }

    func pause() {
        guard let clock = call?.clock else { return }
        call?.clock = CallClock(accumulated: clock.elapsed())
        call?.status = .paused
    }

    func resume() {
        call?.clock.runningSince = Date()
        call?.status = .listening
    }

    func stop() {
        script?.cancel()
        panel?.hide()
        call = nil
    }

    func togglePanel() { panel?.isVisible == true ? panel?.hide() : panel?.show() }

    private func tick(_ milliseconds: Int) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
        while call?.status == .paused { try await Task.sleep(for: .milliseconds(100)) }
    }

    private func replaceLast<T>(_ list: WritableKeyPath<LiveCall, [T]>, with item: T) {
        guard var copy = call, !copy[keyPath: list].isEmpty else { return }
        copy[keyPath: list][copy[keyPath: list].count - 1] = item
        call = copy
    }

    private func say(_ line: TranscriptLine) async throws {
        var partial = TranscriptLine(side: line.side, time: Date(), text: "", isFinal: false)
        call?.transcript.append(partial)
        for word in line.text.split(separator: " ") {
            partial.text += partial.text.isEmpty ? String(word) : " \(word)"
            replaceLast(\.transcript, with: partial)
            let level = Float.random(in: 0.01...0.2)
            levels = line.side == .me ? AudioLevels(me: level) : AudioLevels(them: level)
            try await tick(130)
        }
        partial.isFinal = true
        replaceLast(\.transcript, with: partial)
    }

    private func answer(_ question: String?, _ text: String) async throws {
        var answer = SuggestedAnswer(question: question)
        call?.answers.append(answer)
        try await tick(1200)
        answer.state = .streaming
        for word in text.split(separator: " ") {
            answer.text += answer.text.isEmpty ? String(word) : " \(word)"
            replaceLast(\.answers, with: answer)
            try await tick(90)
        }
        answer.state = .done
        replaceLast(\.answers, with: answer)
        try await tick(2500)
    }
}

private struct PlayerView: View {
    let player: CallPlayer

    var body: some View {
        if let call = player.call {
            LivePanelView(call, levels: { player.levels }, actions: LiveCallActions(
                stop: { player.stop() }, answerNow: {}, updateNotes: {}, answerAutomatically: { player.call?.answersAutomatically = $0 },
                copy: { _ in }, fix: { _ in }, hide: { player.togglePanel() }, pause: { player.pause() }, resume: { player.resume() },
                share: { player.call?.sharingID = $0 }, setLanguage: { player.call?.language = $0 }))
        }
    }
}
