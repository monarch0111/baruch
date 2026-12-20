import Testing
@testable import BaruchCore

struct WhisperTextTests {
    @Test func dropsThanksThatNobodySaid() {
        #expect(WhisperServer.isMadeUp("תודה רבה."))
        #expect(WhisperServer.isMadeUp(" תודה רבה!"))
        #expect(WhisperServer.isMadeUp("Thank you."))
        #expect(!WhisperServer.isMadeUp("תודה רבה, נדבר מחר בעשר."))
        #expect(!WhisperServer.isMadeUp("כן."))
    }
}

struct WhisperLoopTests {
    @Test func cutsAWordSaidOverAndOver() {
        #expect(WhisperServer.withoutLoops("לה לה לה לה לה לה וכאילו עושה לך") == "לה לה וכאילו עושה לך")
        #expect(WhisperServer.withoutLoops("very very good") == "very very good")
    }
}
