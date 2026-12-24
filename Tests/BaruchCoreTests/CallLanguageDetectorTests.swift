import Testing
@testable import BaruchCore

/// The numbers are typical of what Apple's engines give for real recordings.
struct CallLanguageDetectorTests {
    private typealias Evidence = CallLanguageDetector.Evidence
    private let nothing = Evidence()

    @Test func recognizesEitherLanguageFromTheFirstClip() {
        var english = CallLanguageDetector(), hebrew = CallLanguageDetector()
        #expect(english.decide(english: .init(words: 9, confidence: 0.95), other: .init(words: 4, confidence: 0.05)) == .english)
        #expect(hebrew.decide(english: .init(words: 2, confidence: 0.1), other: .init(words: 8, confidence: 0.6)) == .hebrew)
    }

    @Test func waitsWhenUnclear() {
        var detector = CallLanguageDetector()
        #expect(detector.decide(english: .init(words: 3, confidence: 0.4), other: .init(words: 2, confidence: 0.35)) == nil)
        #expect(detector.decide(english: nothing, other: nothing) == nil)
        #expect(detector.current == nil)
    }

    @Test func otherSideOnlySettlesUnclearClips() {
        var detector = CallLanguageDetector()
        #expect(detector.decide(english: .init(words: 1, confidence: 0.4), other: .init(words: 1, confidence: 0.3), hint: .hebrew) == .hebrew)
        #expect(detector.current == nil)
        #expect(detector.decide(english: .init(words: 5, confidence: 0.9), other: nothing, hint: .hebrew) == .english)
    }

    @Test func englishTermsDoNotEndHebrew() {
        var detector = hebrewCall()
        #expect(detector.decide(english: .init(words: 2, confidence: 0.95), other: .init(words: 2, confidence: 0.2)) == .hebrew)
        #expect(detector.decide(english: .init(words: 8, confidence: 0.6), other: .init(words: 10, confidence: 0.4)) == .hebrew)
        #expect(detector.current == .hebrew)
    }

    @Test func switchesOnAClearSentence() {
        var detector = hebrewCall()
        #expect(detector.decide(english: .init(words: 6, confidence: 0.95), other: .init(words: 4, confidence: 0.05)) == .english)
        #expect(detector.decide(english: .init(words: 1, confidence: 0.05), other: .init(words: 6, confidence: 0.6)) == .hebrew)
        #expect(detector.current == .hebrew)
    }

    @Test func switchesToHebrewTheEnglishEngineCannotFollow() {
        var detector = CallLanguageDetector()
        _ = detector.decide(english: .init(words: 6, confidence: 0.95), other: nothing)
        #expect(detector.decide(english: nothing, other: .init(words: 25, confidence: 0.41)) == .hebrew)
        #expect(detector.current == .hebrew)
    }

    @Test func aHebrewWordDoesNotEndEnglish() {
        var detector = CallLanguageDetector()
        _ = detector.decide(english: .init(words: 6, confidence: 0.95), other: nothing)
        #expect(detector.decide(english: .init(words: 1, confidence: 0.1), other: .init(words: 1, confidence: 0.9)) == .hebrew)
        #expect(detector.current == .english)
        #expect(detector.decide(english: nothing, other: nothing) == .english)
    }

    @Test func unclearMixIsHebrew() {
        #expect(CallLanguageDetector().guess(english: .init(words: 10, confidence: 0.7), other: .init(words: 10, confidence: 0.4)) == .hebrew)
        #expect(CallLanguageDetector().guess(english: .init(words: 1, confidence: 0.9), other: .init(words: 1, confidence: 0.85)) == .english)
    }

    @Test func punctuationAloneIsNotEvidence() {
        let heard = Heard(pieces: [.init(text: ",", confidence: 0.9), .init(text: " .", confidence: 0.9)], isFinal: true)
        #expect(Evidence(heard) == nothing)
    }

    @Test func tellsHindiFromEnglish() {
        var hindi = CallLanguageDetector(other: .hindi), english = CallLanguageDetector(other: .hindi)
        #expect(hindi.decide(english: .init(words: 2, confidence: 0.1), other: .init(words: 8, confidence: 0.6)) == .hindi)
        #expect(hindi.current == .hindi)
        #expect(english.decide(english: .init(words: 9, confidence: 0.95), other: .init(words: 4, confidence: 0.05)) == .english)
    }

    @Test func englishTermsDoNotEndHindi() {
        var detector = CallLanguageDetector(other: .hindi)
        _ = detector.decide(english: nothing, other: .init(words: 6, confidence: 0.7))
        // "Deadline Friday है" is Hinglish, not a switch to English.
        #expect(detector.decide(english: .init(words: 2, confidence: 0.95), other: .init(words: 2, confidence: 0.2)) == .hindi)
        #expect(detector.current == .hindi)
        #expect(detector.guess(english: .init(words: 10, confidence: 0.7), other: .init(words: 10, confidence: 0.4)) == .hindi)
    }

    private func hebrewCall() -> CallLanguageDetector {
        var detector = CallLanguageDetector()
        _ = detector.decide(english: nothing, other: .init(words: 6, confidence: 0.7))
        return detector
    }
}
