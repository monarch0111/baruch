import Foundation
import Testing
@testable import BaruchKit

struct MicrophoneWatchTests {
    private let start = Date(timeIntervalSince1970: 0)
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    @Test func followsAHeadsetThatComesAndGoes() {
        var watch = MicrophoneWatch()
        #expect(watch.next(device: "built-in", lastSound: nil, now: at(0)) == .open("built-in", wasMissing: false))
        #expect(watch.next(device: "built-in", lastSound: at(1), now: at(1)) == .goOn)
        #expect(watch.next(device: "headset", lastSound: at(2), now: at(2)) == .open("headset", wasMissing: false))
        #expect(watch.next(device: "headset", lastSound: at(2), now: at(6)) == .goOn)  // Bluetooth is slow to start.
        #expect(watch.next(device: "built-in", lastSound: at(7), now: at(7.5)) == .open("built-in", wasMissing: false))
    }

    @Test func goesOnWhenThereIsAMicrophoneAgain() {
        var watch = MicrophoneWatch()
        _ = watch.next(device: "headset", lastSound: nil, now: at(0))
        #expect(watch.next(device: nil, lastSound: at(1), now: at(1)) == .missing)
        #expect(watch.next(device: nil, lastSound: at(1), now: at(2)) == .goOn)  // Said once.
        #expect(watch.device == nil)
        #expect(watch.next(device: "headset", lastSound: at(1), now: at(60)) == .open("headset", wasMissing: true))
        #expect(watch.next(device: "headset", lastSound: at(61), now: at(61)) == .goOn)
    }

    @Test func opensAgainWhenTheSoundDriesUp() {
        var watch = MicrophoneWatch()
        _ = watch.next(device: "built-in", lastSound: nil, now: at(0))
        #expect(watch.next(device: "built-in", lastSound: at(10), now: at(14)) == .goOn)
        #expect(watch.next(device: "built-in", lastSound: at(10), now: at(15)) == .open("built-in", wasMissing: false))
        #expect(watch.next(device: "built-in", lastSound: at(10), now: at(16)) == .goOn)  // It gets its time again.
    }
}
