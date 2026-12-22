import Foundation

/// Notices that a call is over from what the meeting app does: it let go of the microphone and has gone quiet.
/// Muting yourself isn't enough, because the others can still be heard. An app that was never seen using the
/// microphone gives no sign, so its call goes on until the user stops it.
struct CallEnd {
    /// How long both signs must last before the user is told, and how long they then have to say no.
    static let quiet: TimeInterval = 8, notice: TimeInterval = 10

    private var hadMicrophone = false
    private var quietSince: Date?
    /// When listening will stop. Nil while the call goes on.
    private(set) var endsAt: Date?
    private var isRefused = false

    /// `lastSound` is when the other side was last heard.
    mutating func update(usesMicrophone: Bool, lastSound: Date?, now: Date = Date()) {
        if usesMicrophone {
            // Also after "Keep listening": the next call in the same app ends by itself again.
            (hadMicrophone, quietSince, endsAt, isRefused) = (true, nil, nil, false)
            return
        }
        guard hadMicrophone, !isRefused else { return }
        if let lastSound, let since = quietSince, lastSound > since { (quietSince, endsAt) = (nil, nil) }
        let since = quietSince ?? now
        quietSince = since
        if endsAt == nil, now.timeIntervalSince(since) >= Self.quiet { endsAt = now.addingTimeInterval(Self.notice) }
    }

    mutating func keepListening() { (isRefused, endsAt, quietSince) = (true, nil, nil) }
}
