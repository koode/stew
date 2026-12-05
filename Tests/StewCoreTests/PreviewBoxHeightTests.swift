import Testing
@testable import StewCore

struct PreviewBoxHeightTests {
    @Test func theBoxFitsTheTallestPreviewWhicheverAnswerItShows() {
        let tenLines = Array(repeating: "// line", count: 10).joined(separator: "\n")
        let height = PreviewBoxHeight.height(previews: [tenLines, nil], heightLimited: false)
        #expect(height == 10 * PreviewBoxHeight.lineHeight + 20)
    }

    @Test func shortPreviewsAndAnswersWithoutOneGetTheLeastHeight() {
        #expect(PreviewBoxHeight.height(previews: ["one line", nil], heightLimited: false) == PreviewBoxHeight.minimum)
        #expect(PreviewBoxHeight.height(previews: [nil], heightLimited: false) == PreviewBoxHeight.minimum)
    }

    @Test func longPreviewsStopAtTheMostAndScroll() {
        let long = Array(repeating: "x", count: 100).joined(separator: "\n")
        #expect(PreviewBoxHeight.height(previews: [long], heightLimited: false) == PreviewBoxHeight.maximum)
        #expect(PreviewBoxHeight.height(previews: [long], heightLimited: true) == PreviewBoxHeight.maximumHeightLimited)
    }
}
