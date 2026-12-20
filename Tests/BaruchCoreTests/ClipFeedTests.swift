import AVFoundation
import Foundation
import Testing
@testable import BaruchCore

struct ClipFeedTests {
    /// Three bursts of sound with pauses between them.
    @Test func countsWhatStillHasToBecomeText() async throws {
        let feed = ClipFeed()
        #expect(feed.backlog == Backlog())
        for _ in 0..<3 {
            try feed.add(.mono16k((0..<32_000).map { 0.3 * sin(Float($0) * 0.3) }))
            try feed.add(.mono16k([Float](repeating: 0, count: 24_000)))
        }
        feed.finish()
        #expect(feed.backlog.sound > 5)
        #expect(feed.backlog.timeLeft > 0)

        var sound = feed.backlog.sound
        for await clip in feed.clips {
            feed.done(clip, since: .now - .seconds(2))
            if !clip.isLull { #expect(feed.backlog.sound < sound) }
            sound = feed.backlog.sound
        }
        #expect(feed.backlog == Backlog())
    }
}
