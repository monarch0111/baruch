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
