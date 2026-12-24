import Foundation
import Testing
@testable import StewCore

@Suite struct ImageLayoutRowTests {
    private let limits = ImageLayout.Limits(availableWidth: 488, maxHeight: 120, spacing: 8, minWidth: 64, minHeight: 56)

    @Test func oneLandscapeImageTakesTheMaxHeightAndKeepsItsAspect() {
        let boxes = ImageLayout.row([(1600, 1000)], limits: limits)
        #expect(boxes == [CGSize(width: 192, height: 120)])
    }

    @Test func aVeryWideImageIsCappedToTheRowAndKeepsTheMinimumHeight() {
        let boxes = ImageLayout.row([(4000, 200)], limits: limits)
        #expect(boxes == [CGSize(width: 488, height: 56)])
        // Inside its box the image keeps its own aspect ratio.
        let image = ImageLayout.fit(width: 4000, height: 200, in: boxes[0])
        #expect(image.width == 488)
        #expect(abs(image.height - 24.4) < 0.01)
    }

    @Test func aVeryTallImageKeepsTheMinimumWidth() {
        let boxes = ImageLayout.row([(200, 4000)], limits: limits)
        #expect(boxes == [CGSize(width: 64, height: 120)])
        let image = ImageLayout.fit(width: 200, height: 4000, in: boxes[0])
        #expect(image.height == 120)
        #expect(abs(image.width - 6) < 0.01)
    }

    @Test func threeImagesShareTheWidthAtOneHeight() {
        let boxes = ImageLayout.row([(1600, 1000), (1000, 1000), (4000, 200)], limits: limits)
        #expect(boxes.count == 3)
        #expect(Set(boxes.map(\.height)).count == 1)
        let total = boxes.map(\.width).reduce(0, +) + 2 * limits.spacing
        #expect(total <= limits.availableWidth)
        // The very wide one gives up the room; none gets narrower than the minimum.
        #expect(boxes.allSatisfy { $0.width >= limits.minWidth })
        #expect(boxes[2].width > boxes[0].width)
    }

    @Test func imagesThatFitSideBySideKeepTheirOwnAspect() {
        let boxes = ImageLayout.row([(1600, 1000), (1600, 1000), (1000, 1000)], limits: limits)
        // 472 points of room over aspects 1.6 + 1.6 + 1 is 112 points tall.
        #expect(boxes == [CGSize(width: 179, height: 112), CGSize(width: 179, height: 112), CGSize(width: 112, height: 112)])
    }

    @Test func aRowOfWideImagesIsNoTallerThanItsTallestImage() {
        let boxes = ImageLayout.row([(3000, 1000), (3000, 1000)], limits: limits)
        // A share of 240 points holds a 3:1 image 80 points tall.
        #expect(boxes == [CGSize(width: 240, height: 80), CGSize(width: 240, height: 80)])
    }

    @Test func aSizeWithoutAreaStillLaysOut() {
        let boxes = ImageLayout.row([(0, 0)], limits: limits)
        #expect(boxes == [CGSize(width: 120, height: 120)])
        #expect(ImageLayout.row([], limits: limits).isEmpty)
    }
}

@Suite struct KeptImagesTests {
    private let images = [
        RequestImage(path: "/store/a/0.png", width: 10, height: 10),
        RequestImage(path: "/store/a/1.png", width: 10, height: 10),
    ]

    @Test func noImagesIsNone() {
        #expect(KeptImages.of([], isAvailable: { _ in true }) == .none)
    }

    @Test func oneFileLeftKeepsTheImages() {
        #expect(KeptImages.of(images, isAvailable: { $0.hasSuffix("1.png") }) == .kept)
    }

    @Test func noFileLeftIsGone() {
        #expect(KeptImages.of(images, isAvailable: { _ in false }) == .gone)
    }
}

@Suite struct RequestImageAvailabilityTests {
    @Test func onlyAStoredRegularFileIsAvailable() throws {
        let root = NSTemporaryDirectory() + "stew-images-available-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = RequestImageStore(directory: root + "/images")
        try FileManager.default.createDirectory(atPath: root + "/images/one", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: root + "/outside", withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: URL(fileURLWithPath: root + "/images/one/0.png"))
        try Data([1, 2, 3]).write(to: URL(fileURLWithPath: root + "/outside/0.png"))
        #expect(store.isAvailable(root + "/images/one/0.png"))
        // Gone, a folder, or a file outside the store: never shown.
        #expect(!store.isAvailable(root + "/images/one/1.png"))
        #expect(!store.isAvailable(root + "/images/one"))
        #expect(!store.isAvailable(root + "/outside/0.png"))
        #expect(!store.isAvailable(root + "/images/../outside/0.png"))
    }
}

@Suite struct ImageToOpenTests {
    private let session = SessionInfo(name: "web-app", id: "id", cwd: "/tmp")
    private let question = QuestionSet(questions: [
        Question(question: "Which one?", header: "Pick", options: [
            QuestionOption(label: "A", description: ""),
            QuestionOption(label: "B", description: ""),
            QuestionOption(label: "C", description: ""),
        ]),
    ])

    @Test func theRequestsOwnImageComesFirst() {
        let request = StewRequest(session: session, prompt: .question(question), images: [
            RequestImage(path: "/option.png", width: 1, height: 1, question: 0, option: 1),
            RequestImage(path: "/whole.png", width: 1, height: 1),
        ])
        #expect(request.imageToOpen(question: 0, highlightedOption: 1)?.path == "/whole.png")
    }

    @Test func otherwiseTheHighlightedOptionsImage() {
        let request = StewRequest(session: session, prompt: .question(question), images: [
            RequestImage(path: "/b.png", width: 1, height: 1, question: 0, option: 1),
            RequestImage(path: "/c.png", width: 1, height: 1, question: 0, option: 2),
        ])
        #expect(request.imageToOpen(question: 0, highlightedOption: 2)?.path == "/c.png")
        // A highlighted option without an image: the first option that has one.
        #expect(request.imageToOpen(question: 0, highlightedOption: 0)?.path == "/b.png")
        #expect(request.hasOptionImages(question: 0))
        #expect(!request.hasOptionImages(question: 1))
    }

    @Test func aMissingFileIsPassedOver() {
        let request = StewRequest(session: session, prompt: .question(question), images: [
            RequestImage(path: "/gone.png", width: 1, height: 1),
            RequestImage(path: "/kept.png", width: 1, height: 1),
            RequestImage(path: "/option-gone.png", width: 1, height: 1, question: 0, option: 0),
        ])
        let isAvailable: (String) -> Bool = { !$0.contains("gone") }
        #expect(request.imageToOpen(question: 0, highlightedOption: 0, isAvailable: isAvailable)?.path == "/kept.png")
        let optionOnly = StewRequest(session: session, prompt: .question(question), images: [
            RequestImage(path: "/option-gone.png", width: 1, height: 1, question: 0, option: 0),
        ])
        #expect(optionOnly.imageToOpen(question: 0, highlightedOption: 0, isAvailable: isAvailable) == nil)
    }

    @Test func quickLookStepsThroughTheRequestsImagesThenTheOptions() {
        let request = StewRequest(session: session, prompt: .question(question), images: [
            RequestImage(path: "/c.png", width: 1, height: 1, question: 0, option: 2),
            RequestImage(path: "/whole.png", width: 1, height: 1),
            RequestImage(path: "/a.png", width: 1, height: 1, question: 0, option: 0),
        ])
        #expect(request.imagesInOrder.map(\.path) == ["/whole.png", "/a.png", "/c.png"])
        #expect(StewRequest(session: session, prompt: .question(question)).imagesInOrder.isEmpty)
    }

    @Test func noImagesOpensNothing() {
        let request = StewRequest(session: session, prompt: .question(question))
        #expect(request.imageToOpen(question: 0, highlightedOption: 0) == nil)
    }
}
