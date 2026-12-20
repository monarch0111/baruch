import Foundation

public enum ScreenEvent: Sendable {
    case state(ScreenState)
    case frame(ScreenFrame)
}

/// Watches one window or display and reports the frames worth keeping.
public actor ScreenWatcher {
    public struct Settings: Sendable {
        /// Time between checks.
        public var interval: TimeInterval = 2.5
        /// Time between checks while something is moving.
        public var settleInterval: TimeInterval = 0.6
        public var detector = ChangeDetector.Settings()
        /// Long edge of the kept JPEG, in pixels.
        public var longEdge = 1280
        /// Longest wait for a frame's text before keeping it without.
        public var textTimeout: TimeInterval = 5
        public init() {}
    }

    /// State changes and kept frames, for a single reader. Ends after `stop()`.
    public nonisolated let events: AsyncStream<ScreenEvent>
    public private(set) var state = ScreenState.stopped

    private let settings: Settings
    private let source: any ScreenSource
    private let selector: FrameSelector
    private let output: AsyncStream<ScreenEvent>.Continuation
    private var target: ScreenTarget?
    private var tab: MeetingTab?
    private var switches = 0
    private var loop: Task<Void, Never>?
    private var pause: Task<Void, Never>?

    public init(settings: Settings = Settings(), source: any ScreenSource = LiveScreenSource()) {
        self.settings = settings
        self.source = source
        selector = FrameSelector(settings: settings.detector, longEdge: settings.longEdge,
                                 textTimeout: settings.textTimeout)
        (events, output) = AsyncStream.makeStream()
    }

    deinit { output.finish() }

    /// Starts watching, or switches to another target mid-call.
    /// For a browser meeting, choose it while the meeting's tab is in front.
    public func watch(_ target: ScreenTarget, as role: ScreenRole) {
        self.target = target
        tab = role == .meeting && target.isBrowser ? MeetingTab(title: target.title) : nil
        switches += 1
        pause?.cancel()
        if loop == nil { loop = Task { await run() } }
    }

    /// Stops for good and ends `events`.
    public func stop() async {
        let running = loop
        target = nil
        running?.cancel()
        pause?.cancel()
        await running?.value
        loop = nil
        report(.stopped)
        output.finish()
    }

    private func run() async {
        var current = 0
        while !Task.isCancelled, let target {
            if current != switches {
                current = switches
                await selector.reset()
            }
            let soon = await check(target, turn: current)
            guard !Task.isCancelled else { return }
            if current != switches { continue }
            let wait = soon ? settings.settleInterval : settings.interval
            let pause = Task { _ = try? await Task.sleep(for: .seconds(wait)) }
            self.pause = pause
            await pause.value
        }
    }

    /// Returns whether to check again soon. Results for a target that was switched away from are dropped.
    private func check(_ target: ScreenTarget, turn: Int) async -> Bool {
        let look = await source.look(at: target)
        guard turn == switches, !Task.isCancelled else { return false }
        switch look {
        case .none(let reason):
            report(reason)
            return false
        case .picture(let image, let title):
            if let tab, !tab.isInFront(title) {
                report(.otherTabInFront)
                return false
            }
            report(.watching)
            let outcome = await selector.process(image, title: title, at: ProcessInfo.processInfo.systemUptime)
            guard turn == switches, !Task.isCancelled else { return false }
            switch outcome {
            case .unchanged: return false
            case .settling: return true
            case .kept(let frame):
                output.yield(.frame(frame))
                return false
            }
        }
    }

    private func report(_ new: ScreenState) {
        guard new != state else { return }
        state = new
        output.yield(.state(new))
    }
}
