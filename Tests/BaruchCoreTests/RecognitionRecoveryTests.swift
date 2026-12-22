import Foundation
import Testing
@testable import BaruchCore

struct RecognitionRecoveryTests {
    @Test func recoveredSpeechDoesNotFailTheCall() {
        var gaps = RecognitionGaps()
        gaps.record(engineFailed: true, text: "שלום")
        gaps.record(engineFailed: true, text: "Hello")
        gaps.record(engineFailed: false, text: "")
        #expect(gaps.error == nil)
    }

    @Test func saysWhenTheHebrewModelFailed() {
        var gaps = RecognitionGaps()
        gaps.whisperFailed = true
        gaps.record(engineFailed: true, text: "שלום")
        #expect(gaps.error?.localizedDescription.contains("more mistakes") == true)
    }

    @Test func laterSuccessDoesNotHideLostSpeech() {
        var gaps = RecognitionGaps()
        gaps.record(engineFailed: true, text: " . ")
        gaps.record(engineFailed: false, text: "later words")
        #expect(gaps.error?.localizedDescription.contains("may be missing") == true)
    }
}
