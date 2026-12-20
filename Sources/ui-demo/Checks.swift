import AppKit
import BaruchUI
import SwiftUI

/// Scrolls the live panel and changes the call underneath it, checking that what is being read stays put.
@MainActor enum Checks {
    @Observable final class Box {
        var call: LiveCall
        init(_ call: LiveCall) { self.call = call }
    }

    private struct Host: View {
        let box: Box
        let tab: LivePanelView.Tab
        var body: some View { LivePanelView(box.call, levels: { AudioLevels() }, tab: tab, actions: Screens.liveActions) }
    }

    static func run() async throws {
        var failures = 0
        func expect(_ name: String, _ passed: Bool) {
            print("\(passed ? "ok  " : "FAIL") \(name)")
            if !passed { failures += 1 }
        }

        let transcript = try await Panel(tab: .transcript) { call in
            for i in 0..<20 { call.transcript.append(line("Earlier line \(i), so there is something to scroll.")) }
        }
        expect("transcript opens at the newest line", transcript.gap < 4)
        transcript.box.call.transcript.append(line("A new line while following."))
        try await settle()
        expect("transcript follows new lines", transcript.gap < 4)
        try await transcript.scroll(to: 40)
        let before = transcript.offset
        for i in 0..<3 { transcript.box.call.transcript.append(line("Line \(i) that arrives while reading back.")) }
        try await settle()
        expect("transcript holds still when scrolled up (\(before) to \(transcript.offset))", abs(transcript.offset - before) < 1 && transcript.gap > 4)

        let notes = try await Panel(tab: .notes) { $0.notes.summary = Array(repeating: $0.notes.summary, count: 4).joined(separator: " ") }
        try await notes.scroll(to: 60)
        let read = try notes.pixels(top: 200, height: 240)
        notes.box.call.notes = LiveNotes(followUps: ["Changed?"], summary: "Completely different.", decisions: [])
        try await settle()
        expect("notes hold still when scrolled (offset \(notes.offset))", try notes.pixels(top: 200, height: 240) == read)

        let answer = try await Panel(tab: .notes)
        answer.box.call.answers = [SuggestedAnswer(question: Samples.question)]
        try await settle()
        let above = try answer.pixels(top: 100, height: 370)
        var growing = answer.box.call.answers[0]
        for length in [10, 80, 400] {
            growing.state = .streaming
            growing.text = String((Samples.answer + " " + Samples.answer + " " + Samples.answer).prefix(length))
            answer.box.call.answers = [growing]
            try await settle()
            expect("nothing above a \(length)-letter answer moves", try answer.pixels(top: 100, height: 370) == above)
        }
        let firstLine = try answer.pixels(top: 560, height: 26)
        growing.text += " More words arriving at the end."
        answer.box.call.answers = [growing]
        try await settle()
        expect("the start of a long answer stays in place", try answer.pixels(top: 560, height: 26) == firstLine)
        if failures > 0 { exit(1) }
    }

    struct ScrollFailed: Error { let wanted, got: CGFloat }

    private static func line(_ text: String) -> TranscriptLine { TranscriptLine(side: .them, time: Date(), text: text) }
    private static func settle() async throws { try await Task.sleep(for: .milliseconds(500)) }

    @MainActor private final class Panel {
        let box = Box(Samples.live())
        let window: NSWindow
        let host: NSView

        init(tab: LivePanelView.Tab, change: (inout LiveCall) -> Void = { _ in }) async throws {
            change(&box.call)
            box.call.clock = CallClock(accumulated: 60)
            host = NSHostingView(rootView: Host(box: box, tab: tab).transaction { $0.disablesAnimations = true })
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 760), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setContentSize(NSSize(width: 400, height: 760))
            host.layoutSubtreeIfNeeded()
            try await settle()
        }

        /// The upper scroll view, not the one inside the answer.
        private var scrollView: NSScrollView {
            func find(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(find) }
            return find(host).max { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }!
        }

        var offset: CGFloat { scrollView.contentView.bounds.minY }
        var gap: CGFloat { scrollView.documentView!.frame.height - scrollView.contentView.bounds.maxY }

        func scroll(to y: CGFloat) async throws {
            // Wheel events, so SwiftUI sees the user scrolling. A lazy list can revise its height on the way, so correct a few times.
            for _ in 0..<8 where abs(offset - y) >= 1 {
                guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(offset - y), wheel2: 0, wheel3: 0).flatMap(NSEvent.init)
                else { throw CocoaError(.featureUnsupported) }
                scrollView.scrollWheel(with: wheel)
                try await settle()
            }
            // Otherwise a scroll that never happened would look like a panel that moved.
            guard abs(offset - y) < 1 else { throw ScrollFailed(wanted: y, got: offset) }
        }

        /// Rows of the panel, measured from the top.
        func pixels(top: CGFloat, height: CGFloat) throws -> Data {
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsHigh) / host.bounds.height
            return Data(bytes: bitmap.bitmapData! + Int(top * scale) * bitmap.bytesPerRow, count: Int(height * scale) * bitmap.bytesPerRow)
        }
    }
}
