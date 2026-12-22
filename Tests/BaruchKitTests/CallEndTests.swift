import Foundation
import Testing
@testable import BaruchKit

struct CallEndTests {
    private let start = Date(timeIntervalSince1970: 1000)

    /// Looks every two seconds, as the app does.
    private func run(_ end: inout CallEnd, from: Int, to: Int, microphone: Bool, sound: (Int) -> Int?) {
        for second in stride(from: from, through: to, by: 2) {
            end.update(usesMicrophone: microphone, lastSound: sound(second).map { start.addingTimeInterval(Double($0)) },
                       now: start.addingTimeInterval(Double(second)))
        }
    }

    @Test func endsOnceTheMicrophoneIsFreeAndItIsQuiet() {
        var end = CallEnd()
        run(&end, from: 0, to: 60, microphone: true) { $0 }
        #expect(end.endsAt == nil)
        run(&end, from: 62, to: 68, microphone: false) { _ in 60 }
        #expect(end.endsAt == nil)
        run(&end, from: 70, to: 72, microphone: false) { _ in 60 }
        #expect(end.endsAt == start.addingTimeInterval(80))
    }

    @Test func mutedWhileOthersTalkIsStillACall() {
        var end = CallEnd()
        run(&end, from: 0, to: 10, microphone: true) { $0 }
        run(&end, from: 12, to: 120, microphone: false) { $0 }
        #expect(end.endsAt == nil)
    }

    @Test func soundOrTheMicrophoneCallsItOff() {
        var end = CallEnd()
        run(&end, from: 0, to: 10, microphone: true) { $0 }
        run(&end, from: 12, to: 24, microphone: false) { _ in 10 }
        #expect(end.endsAt != nil)
        run(&end, from: 26, to: 26, microphone: false) { _ in 25 }
        #expect(end.endsAt == nil)
        run(&end, from: 28, to: 40, microphone: false) { _ in 25 }
        #expect(end.endsAt != nil)
        run(&end, from: 42, to: 42, microphone: true) { _ in 25 }
        #expect(end.endsAt == nil)
    }

    @Test func staysOnWhenToldToOrWhenItNeverHadTheMicrophone() {
        var end = CallEnd()
        run(&end, from: 0, to: 200, microphone: false) { _ in nil }
        #expect(end.endsAt == nil)
        run(&end, from: 202, to: 204, microphone: true) { $0 }
        run(&end, from: 206, to: 220, microphone: false) { _ in 204 }
        end.keepListening()
        run(&end, from: 222, to: 400, microphone: false) { _ in 204 }
        #expect(end.endsAt == nil)
    }
}
