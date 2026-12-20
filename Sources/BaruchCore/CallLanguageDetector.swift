import Foundation

/// Decides which language a clip is in from how well each of Apple's engines understood it. An engine given the wrong
/// language either hears nothing or is very unsure of every word, so the two are easy to tell apart.
struct CallLanguageDetector {
    struct Evidence: Equatable {
        var words = 0
        /// Average over the words, from 0 to 1.
        var confidence = 0.0

        init(words: Int = 0, confidence: Double = 0) { (self.words, self.confidence) = (words, confidence) }

        init(_ heard: Heard) {
            // A lone comma is how the English engine writes speech it didn't understand, so it counts against it.
            var weight = 0.0
            for piece in heard.pieces {
                guard let sure = piece.confidence else { continue }
                let letters = piece.text.count { $0.isLetter || $0.isNumber }
                words += piece.text.split(separator: " ").count { $0.contains { $0.isLetter || $0.isNumber } }
                confidence += sure * Double(max(letters, 1))
                weight += Double(max(letters, 1))
            }
            confidence = words > 0 ? confidence / weight : 0
        }
    }

    /// The language this side has been speaking.
    private(set) var current: CallLanguage?

    /// The likelier language of an unclear clip. The English engine is rarely this unsure of real English, while Hebrew
    /// full of English terms often confuses both.
    static func guess(english: Evidence, hebrew: Evidence) -> CallLanguage {
        english.confidence > max(hebrew.confidence, 0.75) ? .english : .hebrew
    }

    /// The language of a clip, or nil while it's too early to tell. `hint` is the other side's language.
    mutating func decide(english: Evidence, hebrew: Evidence, hint: CallLanguage? = nil) -> CallLanguage? {
        let better: CallLanguage = english.confidence > hebrew.confidence ? .english : .hebrew
        let (winner, loser) = better == .english ? (english, hebrew) : (hebrew, english)
        let lead = winner.confidence - loser.confidence

        guard let current else {
            // Apple's Hebrew engine is less sure of itself, so a whole phrase of Hebrew needs less of a lead.
            let clear = better == .english ? lead >= 0.35 && winner.confidence >= 0.6 : lead >= (winner.words >= 5 ? 0.2 : 0.35)
            guard clear else { return hint }
            // "Yes" and "יש" sound alike, so one word is enough to show but not to settle the call.
            if winner.words >= 2 { self.current = better }
            return better
        }
        guard better != current else { return current }
        if better == .english, lead >= 0.4, winner.confidence >= 0.6, winner.words >= 3 {
            self.current = .english
            return .english
        }
        // Apple's Hebrew engine is often unsure even of clear Hebrew, but the English engine is far more lost on it.
        if better == .hebrew, winner.words >= 5 && lead >= 0.2 || winner.words >= 3 && lead >= 0.4 && winner.confidence >= 0.5 {
            self.current = .hebrew
            return .hebrew
        }
        // Hebrew speech is full of English names and terms, so a word or two of English stays part of the Hebrew.
        // The reverse is rare: what the English engine can't make out at all is Hebrew, though not yet a switch.
        if better == .hebrew, loser.confidence < 0.3, lead >= 0.4 || winner.words >= 3 { return .hebrew }
        return current
    }
}
