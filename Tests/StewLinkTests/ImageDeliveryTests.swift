import Foundation
import Testing
import StewCore
@testable import StewLink

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func linkImage(_ index: Int, expiresAt: Int? = nil) -> LinkImage {
    LinkImage(index: index, blobId: "blob\(index)", byteSize: 100, sha256: "00", width: 10, height: 20, format: "jpeg", expiresAt: expiresAt)
}

private func sampleRequest(images: [LinkImage]? = nil, imagesOnMac: Int? = nil) -> LinkRequest {
    LinkRequest(
        requestId: "request1", macName: "Studio", request: StewRequest(session: SessionInfo(name: "app"), prompt: .notify(NotifyRequest(title: "Look"))),
        receivedAt: start, deadline: nil, queued: false, extendBy: nil, hardDeny: false, risk: nil, images: images, imagesOnMac: imagesOnMac
    )
}

@Suite struct ImageDeliveryTests {
    @Test func timedOutRequestsKeepTheirImagesUpToALimitNewestFirst() {
        func late(_ id: String, _ count: Int, _ minute: Double) -> (requestId: String, imageCount: Int, timedOut: Date) {
            (id, count, start.addingTimeInterval(minute * 60))
        }
        #expect(ImageDelivery.lateToEnd([]).isEmpty)
        let four = [late("a", 3, 0), late("b", 3, 1), late("c", 3, 2), late("d", 3, 3)]
        #expect(ImageDelivery.lateToEnd(four).isEmpty)
        #expect(ImageDelivery.lateToEnd(four + [late("e", 1, 4)]) == ["a"])
        // Everything older than the first that does not fit goes, also when it is smaller.
        #expect(ImageDelivery.lateToEnd([late("small", 1, -1)] + four + [late("e", 1, 4)]) == ["a", "small"])
    }

    @Test func noPhoneHasTheRequestBeforeItsShareIsSettled() {
        let delivery = ImageDelivery(imageCount: 2, pairingIds: ["phoneA", "phoneB"], startedAt: start)
        #expect(delivery.ready.isEmpty)
        #expect(delivery.waiting == ["phoneA", "phoneB"])
    }

    @Test func aPhoneWithoutBlobsGetsTheRequestAtOnceWithItsImagesOnTheMac() {
        var delivery = ImageDelivery(imageCount: 2, pairingIds: ["phoneA", "phoneB"], startedAt: start)
        delivery.skip("phoneA")
        delivery.uploadsStarted("phoneB")
        #expect(delivery.ready == ["phoneA"])
        let copy = delivery.request(sampleRequest(), for: "phoneA")
        #expect(copy.images == nil)
        #expect(copy.imagesOnMac == 2)
        #expect(delivery.uploadedTo == ["phoneB"])
    }

    @Test func eachPhoneWaitsOnlyForItsOwnUploads() {
        var delivery = ImageDelivery(imageCount: 2, pairingIds: ["phoneA", "phoneB"], startedAt: start)
        delivery.uploadsStarted("phoneA")
        delivery.uploadsStarted("phoneB")
        delivery.uploadsFinished("phoneA", images: [linkImage(1), linkImage(0)])
        #expect(delivery.ready == ["phoneA"])
        let copy = delivery.request(sampleRequest(), for: "phoneA")
        #expect(copy.images?.map(\.index) == [0, 1])
        #expect(copy.imagesOnMac == nil)
    }

    @Test func aFailedUploadCountsTheImageOnTheMac() {
        var delivery = ImageDelivery(imageCount: 3, pairingIds: ["phoneA"], startedAt: start)
        delivery.uploadsStarted("phoneA")
        delivery.uploadsFinished("phoneA", images: [linkImage(0)])
        let copy = delivery.request(sampleRequest(), for: "phoneA")
        #expect(copy.images?.count == 1)
        #expect(copy.imagesOnMac == 2)
    }

    @Test func aPhoneStillWaitingAfterTheLongestWaitGetsTheRequestWithoutImages() {
        var delivery = ImageDelivery(imageCount: 1, pairingIds: ["phoneA", "phoneB"], startedAt: start)
        delivery.uploadsStarted("phoneA")
        delivery.uploadsStarted("phoneB")
        delivery.uploadsFinished("phoneB", images: [linkImage(0)])
        let early = delivery.expireWaits(now: start.addingTimeInterval(ImageDelivery.longestWait - 1))
        #expect(early.isEmpty)
        let late = delivery.expireWaits(now: start.addingTimeInterval(ImageDelivery.longestWait))
        #expect(late == ["phoneA"])
        #expect(delivery.ready == ["phoneA", "phoneB"])
        #expect(delivery.request(sampleRequest(), for: "phoneA").imagesOnMac == 1)

        // The upload that ends after the request went keeps the phone's share as it was.
        delivery.uploadsFinished("phoneA", images: [linkImage(0)])
        #expect(delivery.request(sampleRequest(), for: "phoneA").images == nil)
        #expect(delivery.uploading.isEmpty)
    }

    @Test func blobsGoWhenTheRequestEndedAndNoUploadIsOnTheWay() {
        var delivery = ImageDelivery(imageCount: 1, pairingIds: ["phoneA"], startedAt: start)
        delivery.uploadsStarted("phoneA")
        let goneAtEnd = delivery.end()
        #expect(!goneAtEnd)
        #expect(!delivery.blobsCanGo)
        delivery.uploadsFinished("phoneA", images: [])
        #expect(delivery.blobsCanGo)
        #expect(delivery.uploadedTo == ["phoneA"])

        var quiet = ImageDelivery(imageCount: 1, pairingIds: ["phoneA"], startedAt: start)
        quiet.skip("phoneA")
        let quietGoneAtEnd = quiet.end()
        #expect(quietGoneAtEnd)
        #expect(quiet.uploadedTo.isEmpty)
    }

    @Test func aRequestWithoutADeliveryCountsAllItsImagesOnTheMac() {
        #expect(ImageDelivery.request(sampleRequest(), images: nil, imageCount: 2).imagesOnMac == 2)
        let plain = ImageDelivery.request(sampleRequest(), images: nil, imageCount: 0)
        #expect(plain == sampleRequest())
    }
}

@Suite struct ExpiredImageTests {
    @Test func anImageTheRelayNoLongerKeepsCountsAsOnTheMac() {
        let expiry = Int(start.timeIntervalSince1970) + 3600
        let request = sampleRequest(images: [linkImage(0, expiresAt: expiry), linkImage(1, expiresAt: expiry + 60), linkImage(2)], imagesOnMac: 1)

        #expect(request.withExpiredImagesOnMac(at: start) == request)
        let later = request.withExpiredImagesOnMac(at: Date(timeIntervalSince1970: Double(expiry)))
        #expect(later.images?.map(\.index) == [1, 2])
        #expect(later.imagesOnMac == 2)
        #expect(later.imagesOnMacNote == "2 images are on Studio.")

        let muchLater = request.withExpiredImagesOnMac(at: Date(timeIntervalSince1970: Double(expiry + 3600)))
        #expect(muchLater.images?.map(\.index) == [2])
        #expect(muchLater.imagesOnMac == 3)
    }

    @Test func theExpiryTravelsWithTheImageAndOlderMacsSendNone() throws {
        let image = linkImage(0, expiresAt: 1_800_003_600)
        #expect(try LinkJSON.decode(LinkImage.self, from: LinkJSON.encode(image)) == image)
        let older = try LinkJSON.decode(
            LinkImage.self,
            from: Data(#"{"index":0,"blobId":"b","byteSize":1,"sha256":"00","width":1,"height":1,"format":"png"}"#.utf8)
        )
        #expect(older.expiresAt == nil)
        #expect(!older.hasExpired(at: .distantFuture))
    }
}
