import SwiftUI

/// Always on screen during a call. Shape and wording change with the state, not only colour.
struct ListeningIndicator: View {
    let status: CallStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 7) {
            Group {
                switch status {
                case .listening:
                    Circle().fill(Theme.recording).frame(width: 9, height: 9)
                        .background {
                            Circle().fill(Theme.recording.opacity(0.35))
                                // Only these two repeat. Animating the whole view would also repeat its move into place.
                                .animation(reduceMotion ? nil : .easeOut(duration: 1.6).repeatForever(autoreverses: false)) {
                                    $0.scaleEffect(pulsing ? 2.1 : 1).opacity(pulsing ? 0 : 1)
                                }
                        }
                        .onAppear { pulsing = !reduceMotion }
                        .onDisappear { pulsing = false }
                case .paused:
                    Image(systemName: "pause.fill").font(.system(size: 11)).foregroundStyle(Theme.amberText)
                case .preparing, .finishing:
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 14, height: 14)
            Text(status.label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(status == .paused ? Theme.amberText : Theme.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.label)
    }
}

struct ElapsedTime: View {
    let clock: CallClock

    var body: some View {
        TimelineView(.periodic(from: clock.runningSince ?? .now, by: 1)) { context in
            let elapsed = clock.elapsed(at: context.date)
            Text(clockText(elapsed))
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(Theme.muted)
                .accessibilityLabel("Elapsed time, \(Duration.seconds(elapsed).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)))")
        }
    }
}

/// Shows that sound is arriving from each side, so a muted mic or a wrong app is noticed early.
struct LevelMeter: View {
    let side: Side
    let label: String
    let level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted)
            HStack(spacing: 2) {
                ForEach(0..<4) { i in
                    Capsule()
                        .fill(isLit(i) ? (side == .me ? Theme.accent : Theme.text) : Theme.border)
                        .frame(width: 3, height: CGFloat(5 + i * 2))
                }
            }
            .frame(height: 11, alignment: .bottom)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(side == .me ? "Your microphone" : "Meeting sound")
        .accessibilityValue(isLit(0) ? "Sound" : "Quiet")
    }

    /// Speech sits around 0.01 to 0.2 RMS, so the steps are logarithmic.
    private func isLit(_ bar: Int) -> Bool { level > [0.005, 0.02, 0.06, 0.15][bar] }
}
