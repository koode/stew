import Testing
@testable import StewCore

@Suite struct HistoryWideningTests {
    private let widening = HistoryWidening(before: 760, after: 1040)

    @Test func goesBackToTheEarlierWidth() {
        #expect(widening.restoredWidth(currentWidth: 1040) == 760)
    }

    @Test func toleratesSubPointRounding() {
        #expect(widening.restoredWidth(currentWidth: 1040.4) == 760)
    }

    @Test func keepsAWidthThePersonChose() {
        #expect(widening.restoredWidth(currentWidth: 1200) == nil)
        #expect(widening.restoredWidth(currentWidth: 900) == nil)
    }

    @Test func usesTheWidthTheScreenAllowed() {
        let narrowScreen = HistoryWidening(before: 760, after: 980)
        #expect(narrowScreen.restoredWidth(currentWidth: 980) == 760)
    }
}
