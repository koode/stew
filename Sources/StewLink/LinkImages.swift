import CryptoKit
import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

/// One image of a request as the phone gets it: a blob on the relay, encrypted with the
/// pairing's key (`LinkChannel.sealBlob`), and what the phone needs to fetch and check it.
/// The request envelope carries these, so the relay learns only that a request has blobs
/// and how large they are.
public struct LinkImage: Codable, Equatable, Sendable {
    /// The image's position among the request's images on the Mac. It is part of the
    /// blob's associated data, so the relay cannot swap two images of one request.
    public var index: Int
    /// The relay's id for the blob, from POST /blobs.
    public var blobId: String
    /// Size of the ciphertext, in bytes.
    public var byteSize: Int
    /// Lowercase hex SHA-256 of the ciphertext. The phone checks it before it decrypts.
    public var sha256: String
    /// Pixel size of the image the blob holds (not of the Mac's original).
    public var width: Int
    public var height: Int
    /// "jpeg" or "png".
    public var format: String
    /// For an image on a question's option: the index of the question and of the option.
    public var question: Int?
    public var option: Int?
    /// When the relay deletes the blob (Unix seconds), as POST /blobs answered. A request
    /// can stay open on the phone longer than a blob lives, such as a needs item; after
    /// this the phone says the image is on the Mac. Nil from an older Mac.
    public var expiresAt: Int?

    public init(
        index: Int, blobId: String, byteSize: Int, sha256: String, width: Int, height: Int, format: String,
        question: Int? = nil, option: Int? = nil, expiresAt: Int? = nil
    ) {
        self.index = index
        self.blobId = blobId
        self.byteSize = byteSize
        self.sha256 = sha256
        self.width = width
        self.height = height
        self.format = format
        self.question = question
        self.option = option
        self.expiresAt = expiresAt
    }

    /// Whether the relay no longer keeps the blob at `now`.
    public func hasExpired(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return Double(expiresAt) <= now.timeIntervalSince1970
    }

    public var isOnOption: Bool { question != nil && option != nil }

    /// The file name extension for the decrypted image, such as for a notification attachment.
    public var fileExtension: String { format == LinkImageEncoder.pngFormat ? "png" : "jpg" }

    /// Lowercase hex SHA-256 of a ciphertext, in the form `sha256` holds.
    public static func digest(_ ciphertext: Data) -> String {
        SHA256.hash(data: ciphertext).map { String(format: "%02x", $0) }.joined()
    }
}

extension LinkRequest {
    /// The images of the request as a whole, in order: the ones the phone shows above the
    /// answers.
    public var requestImages: [LinkImage] {
        (images ?? []).filter { !$0.isOnOption }
    }

    /// The image on one option of a question.
    public func image(question: Int, option: Int) -> LinkImage? {
        images?.first { $0.question == question && $0.option == option }
    }

    /// The request as the phone shows it at `now`: an image whose blob the relay no longer
    /// keeps counts as on the Mac, so the phone says where it is instead of failing to get it.
    public func withExpiredImagesOnMac(at now: Date) -> LinkRequest {
        guard let images, images.contains(where: { $0.hasExpired(at: now) }) else { return self }
        var copy = self
        let live = images.filter { !$0.hasExpired(at: now) }
        copy.images = live.isEmpty ? nil : live
        copy.imagesOnMac = (imagesOnMac ?? 0) + images.count - live.count
        return copy
    }

    /// The sentence the phone shows for images that stayed on the Mac, or nil when none did.
    public var imagesOnMacNote: String? {
        Self.imagesOnMacNote(imagesOnMac ?? 0, macName: macName)
    }

    public static func imagesOnMacNote(_ count: Int, macName: String) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "1 image is on \(macName)." : "\(count) images are on \(macName)."
    }
}

/// Makes the phone's copy of a request image: at most `longestSide` pixels on the long
/// side, the file's orientation applied, its metadata (camera, location) left out, as a
/// JPEG, or as a PNG when that is smaller, as it often is for a screenshot. Transparent
/// parts become white in a JPEG.
public enum LinkImageEncoder {
    public static let longestSide = 1600
    public static let jpegQuality = 0.8
    public static let jpegFormat = "jpeg"
    public static let pngFormat = "png"

    public struct Encoded: Equatable, Sendable {
        public var data: Data
        public var width: Int
        public var height: Int
        public var format: String
    }

    public struct EncodingError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    /// Smaller sizes and qualities, tried in turn while the image is larger than `maxBytes`.
    static let steps: [(longestSide: Int, quality: Double)] = [
        (longestSide, jpegQuality), (longestSide, 0.6), (1200, 0.6), (800, 0.5),
    ]

    #if canImport(ImageIO)
    public static func encode(contentsOf url: URL, maxBytes: Int) throws -> Encoded {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { throw EncodingError(description: "cannot read the image") }
        return try encode(source, maxBytes: maxBytes)
    }

    public static func encode(_ data: Data, maxBytes: Int) throws -> Encoded {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { throw EncodingError(description: "cannot read the image") }
        return try encode(source, maxBytes: maxBytes)
    }

    private static func encode(_ source: CGImageSource, maxBytes: Int) throws -> Encoded {
        let mayBePNG = ["public.png", "com.compuserve.gif"].contains(CGImageSourceGetType(source) as String? ?? "")
        for step in steps {
            guard let image = downscaled(source, longestSide: step.longestSide) else { throw EncodingError(description: "cannot decode the image") }
            var candidates: [Encoded] = []
            if let jpeg = jpegData(image, quality: step.quality) {
                candidates.append(Encoded(data: jpeg, width: image.width, height: image.height, format: jpegFormat))
            }
            if mayBePNG, let png = pngData(image) {
                candidates.append(Encoded(data: png, width: image.width, height: image.height, format: pngFormat))
            }
            if let smallest = candidates.min(by: { $0.data.count < $1.data.count }), smallest.data.count <= maxBytes {
                return smallest
            }
        }
        throw EncodingError(description: "the image stays larger than \(maxBytes) bytes")
    }

    /// The first frame, turned upright, no larger than `longestSide`. Never enlarged.
    static func downscaled(_ source: CGImageSource, longestSide: Int) -> CGImage? {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(longestSide, max(width, height)),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A JPEG of the image on white, in sRGB, without metadata.
    static func jpegData(_ image: CGImage, quality: Double) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let flattened = context.makeImage() else { return nil }
        return encoded(flattened, type: "public.jpeg", properties: [kCGImageDestinationLossyCompressionQuality: quality])
    }

    static func pngData(_ image: CGImage) -> Data? {
        encoded(image, type: "public.png", properties: [:])
    }

    private static func encoded(_ image: CGImage, type: String, properties: [CFString: Any]) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
    #endif
}
