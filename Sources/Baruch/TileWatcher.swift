import BaruchScreen
import Foundation

/// Reads who is talking off the meeting window: Meet and Zoom outline the speaker's tile and write their name in it.
///
/// While the other side is talking, about once a second it takes one picture of the meeting app's biggest window
/// (in memory only) and reads the name in the outlined tile, if there is exactly one. Lines then ask which name was
/// seen during their time. In a browser, only a tab that looks like a meeting counts, so a video's captions or a
/// document's text are never taken for names.
actor TileWatcher {
    struct Reading { let time: Date; let name: String }

    private let appID: String
    private let ignoring: Set<String>
    private let source = LiveScreenSource(maxEdge: 1600)
    private let reader = TextReader()
    private var readings: [Reading] = []
    private var target: ScreenTarget?
    private var lastLookForTarget = Date.distantPast

    init(appID: String, userName: String) {
        self.appID = appID
        ignoring = userName.isEmpty ? [] : [userName]
    }

    /// Looks once, now. The caller paces it.
    func look() async {
        guard let target = await meetingWindow() else { return }
        // Tests play recorded meetings in a browser tab that isn't one: -test-tiles-any-tab YES.
        let anyTab = UserDefaults.standard.bool(forKey: "test-tiles-any-tab")
        // No picture of a tab that isn't a meeting. Its title is checked again after, since it may have changed since.
        if target.isBrowser, !anyTab, !Self.isMeetingTab(target.title) {
            self.target = nil
            return
        }
        guard case .picture(let image, let title) = await source.look(at: target) else {
            self.target = nil  // Closed or hidden: find it again next time.
            return
        }
        if Date().timeIntervalSince(lastLookForTarget) > 30 { self.target = nil }  // The meeting may have moved window.
        if target.isBrowser, !anyTab, !Self.isMeetingTab(title) {
            self.target = nil
            return
        }
        guard let name = await ActiveSpeaker.name(in: image, reader: reader, ignoring: ignoring) else { return }
        readings.append(Reading(time: Date(), name: name))
        if readings.count > 2_000 { readings.removeFirst(500) }
    }

    /// Names seen between two times, most seen first, with how often.
    func names(from: Date, to: Date) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for reading in readings where reading.time >= from && reading.time <= to { counts[reading.name, default: 0] += 1 }
        return counts.map { ($0.key, $0.value) }.sorted { $0.count > $1.count }
    }

    var isEmpty: Bool { readings.isEmpty }

    static func isMeetingTab(_ title: String) -> Bool {
        let title = title.lowercased()
        return ["meet.google", "google meet", "meet -", "meet –", "zoom", "teams", "webex", "whereby", "jitsi"].contains { title.contains($0) }
    }

    /// The meeting's window among the app's: one titled like a meeting, else the one playing sound (browsers add 🔊
    /// to its title), else the frontmost.
    static func pick(_ targets: [ScreenTarget]) -> ScreenTarget? {
        let windows = targets.filter { if case .window = $0.kind { true } else { false } }
        return windows.first { isMeetingTab($0.title) } ?? windows.first { $0.title.contains("🔊") } ?? windows.first
    }

    private func meetingWindow() async -> ScreenTarget? {
        if let target { return target }
        guard Date().timeIntervalSince(lastLookForTarget) > 10 else { return nil }
        lastLookForTarget = Date()
        guard let all = try? await ScreenTarget.available() else { return nil }
        target = Self.pick(all.filter { $0.appID == appID })
        return target
    }
}
