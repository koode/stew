import Foundation

/// When each phone may get a request that has images, and which images it gets. The Mac
/// uploads a request's images to each phone's relay before the request goes to that phone,
/// since the request lists the blob ids. Each phone waits only for its own uploads: a phone
/// whose relay keeps no images gets the request at once, and one whose uploads fail or take
/// longer than `longestWait` gets it without them. Images a phone does not get count in its
/// request's `imagesOnMac`.
public struct ImageDelivery: Equatable, Sendable {
    /// The longest a phone waits for its uploads before the request goes without them.
    public static let longestWait: TimeInterval = 30

    /// The most images kept on the relay for requests that timed out and can still be
    /// answered late. The relay takes 30 images per pairing, and refuses new ones past
    /// that; this leaves most of them to requests that are still open.
    public static let mostLateImages = 12

    /// The timed-out requests whose images go to stay within `mostLateImages`: the ones
    /// that timed out longest ago.
    public static func lateToEnd(_ late: [(requestId: String, imageCount: Int, timedOut: Date)]) -> [String] {
        var kept = 0
        var full = false
        return late.sorted { $0.timedOut > $1.timedOut }.compactMap { entry in
            if !full, kept + entry.imageCount <= mostLateImages {
                kept += entry.imageCount
                return nil
            }
            full = true
            return entry.requestId
        }
    }

    /// How many images the request has on the Mac.
    public let imageCount: Int
    public let startedAt: Date
    /// Phones that may not have the request yet.
    public private(set) var waiting: Set<String>
    /// What each phone that may have the request gets: the images that reached its relay.
    public private(set) var shares: [String: [LinkImage]] = [:]
    /// Phones whose uploads are still on the way.
    public private(set) var uploading: Set<String> = []
    /// Phones whose relay may hold blobs of the request: any upload that started.
    public private(set) var uploadedTo: Set<String> = []
    /// The request ended; its blobs go once no upload is on the way.
    public private(set) var ended = false

    public init(imageCount: Int, pairingIds: Set<String>, startedAt: Date) {
        self.imageCount = imageCount
        self.waiting = pairingIds
        self.startedAt = startedAt
    }

    /// Phones that may have the request now.
    public var ready: Set<String> { Set(shares.keys) }

    /// The phone gets the request without images: its relay keeps none, it has no link,
    /// or none of the images could be sealed for it.
    public mutating func skip(_ pairingId: String) {
        settle(pairingId, images: [])
    }

    /// Uploads to this phone's relay started.
    public mutating func uploadsStarted(_ pairingId: String) {
        uploading.insert(pairingId)
        uploadedTo.insert(pairingId)
    }

    /// Every upload to this phone's relay ended, with the images the relay took. A phone
    /// that already got the request after `longestWait` keeps what it got.
    public mutating func uploadsFinished(_ pairingId: String, images: [LinkImage]) {
        uploading.remove(pairingId)
        settle(pairingId, images: images.sorted { $0.index < $1.index })
    }

    /// Phones still waiting once `longestWait` passed get the request without images.
    /// Returns them.
    @discardableResult
    public mutating func expireWaits(now: Date) -> Set<String> {
        guard now.timeIntervalSince(startedAt) >= Self.longestWait else { return [] }
        let late = waiting
        for pairingId in late { settle(pairingId, images: []) }
        return late
    }

    /// The request ended. Returns whether its blobs can go now; otherwise they go when the
    /// last upload ends (`blobsCanGo`).
    public mutating func end() -> Bool {
        ended = true
        return blobsCanGo
    }

    /// The request ended and no upload is on the way.
    public var blobsCanGo: Bool { ended && uploading.isEmpty }

    /// The request as one phone gets it: the images its relay took, and how many stayed
    /// on the Mac.
    public func request(_ request: LinkRequest, for pairingId: String) -> LinkRequest {
        Self.request(request, images: shares[pairingId], imageCount: imageCount)
    }

    /// The request with `images`, or with none when nil; the others count as on the Mac.
    public static func request(_ request: LinkRequest, images: [LinkImage]?, imageCount: Int) -> LinkRequest {
        var copy = request
        let sent = images ?? []
        copy.images = sent.isEmpty ? nil : sent
        copy.imagesOnMac = imageCount > sent.count ? imageCount - sent.count : nil
        return copy
    }

    private mutating func settle(_ pairingId: String, images: [LinkImage]) {
        guard waiting.remove(pairingId) != nil else { return }
        shares[pairingId] = images
    }
}
