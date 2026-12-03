import CoreGraphics
import Foundation
import ImageIO
import Testing
import StewCore
@testable import StewLink

/// An image in memory. `noisy` fills it with random pixels, which compress badly, as a
/// photo does; `stripes` draws thin lines, as text in a screenshot is; otherwise it is two
/// flat colours. `transparent` leaves it fully transparent.
private func imageData(width: Int, height: Int, type: String = "public.png", noisy: Bool = false, stripes: Bool = false, transparent: Bool = false, properties: [CFString: Any] = [:]) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if noisy {
        let pixels = context.data!.bindMemory(to: UInt32.self, capacity: width * height)
        var state: UInt32 = 2_463_534_242
        for offset in 0..<(width * height) {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            pixels[offset] = state | 0xFF00_0000
        }
    } else if stripes {
        // One-pixel lines, like text: a JPEG blurs and bloats them, a PNG packs them.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for row in stride(from: 0, to: height, by: 2) { context.fill(CGRect(x: 0, y: row, width: width, height: 1)) }
    } else if !transparent {
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 3))
    }
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output as CFMutableData, type as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
    CGImageDestinationFinalize(destination)
    return output as Data
}

private func decoded(_ data: Data) -> (image: CGImage, type: String, properties: [CFString: Any]) {
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    return (CGImageSourceCreateImageAtIndex(source, 0, nil)!, CGImageSourceGetType(source)! as String, properties)
}

private let roomy = 2 * 1024 * 1024

@Suite struct LinkImageEncoderTests {
    @Test func shrinksALargePhotoToTheLongestSideAsJPEG() throws {
        let encoded = try LinkImageEncoder.encode(imageData(width: 3200, height: 1800, type: "public.jpeg", noisy: true), maxBytes: 8 * 1024 * 1024)
        #expect(encoded.width == 1600)
        #expect(encoded.height == 900)
        #expect(encoded.format == "jpeg")
        #expect(decoded(encoded.data).type == "public.jpeg")
    }

    @Test func neverEnlargesASmallImage() throws {
        let encoded = try LinkImageEncoder.encode(imageData(width: 300, height: 200, type: "public.jpeg"), maxBytes: roomy)
        #expect(encoded.width == 300 && encoded.height == 200)
    }

    @Test func keepsAScreenshotAsPNGWhenThatIsSmaller() throws {
        let screenshot = imageData(width: 1400, height: 900, stripes: true)
        let encoded = try LinkImageEncoder.encode(screenshot, maxBytes: roomy)
        #expect(encoded.format == "png")
        #expect(decoded(encoded.data).type == "public.png")
        // A JPEG source never becomes a PNG.
        #expect(try LinkImageEncoder.encode(imageData(width: 1400, height: 900, type: "public.jpeg", stripes: true), maxBytes: roomy).format == "jpeg")
    }

    @Test func turnsTheImageUprightAndDropsItsMetadata() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 52.37, kCGImagePropertyGPSLongitude: 4.89]
        let photo = imageData(width: 400, height: 300, type: "public.jpeg", noisy: true, properties: [kCGImagePropertyOrientation: 6, kCGImagePropertyGPSDictionary: gps])
        #expect(decoded(photo).properties[kCGImagePropertyGPSDictionary] != nil)
        let encoded = try LinkImageEncoder.encode(photo, maxBytes: roomy)
        #expect(encoded.width == 300 && encoded.height == 400)
        let result = decoded(encoded.data)
        #expect(result.properties[kCGImagePropertyGPSDictionary] == nil)
        #expect((result.properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        #expect(result.image.width == 300)
    }

    @Test func putsTransparentPartsOnWhiteInAJPEG() throws {
        let image = try #require(LinkImageEncoder.downscaled(CGImageSourceCreateWithData(imageData(width: 8, height: 8, transparent: true) as CFData, nil)!, longestSide: 1600))
        let jpeg = try #require(LinkImageEncoder.jpegData(image, quality: 0.8))
        let pixel = decoded(jpeg).image
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(bytes[0] > 240 && bytes[1] > 240 && bytes[2] > 240)
    }

    @Test func stepsDownUntilTheImageFitsAndGivesUpBelowTheSmallest() throws {
        let photo = imageData(width: 2400, height: 2400, type: "public.jpeg", noisy: true)
        let fitted = try LinkImageEncoder.encode(photo, maxBytes: 400 * 1024)
        #expect(fitted.data.count <= 400 * 1024)
        #expect(fitted.width < 1600)
        #expect(throws: LinkImageEncoder.EncodingError.self) { try LinkImageEncoder.encode(photo, maxBytes: 1024) }
        #expect(throws: LinkImageEncoder.EncodingError.self) { try LinkImageEncoder.encode(Data("not an image".utf8), maxBytes: roomy) }
    }
}

@Suite struct LinkBlobTests {
    private func image(for ciphertext: Data, index: Int = 0) -> LinkImage {
        LinkImage(index: index, blobId: "blob1", byteSize: ciphertext.count, sha256: LinkImage.digest(ciphertext), width: 10, height: 10, format: "png")
    }

    @Test func thePhoneOpensWhatTheMacSealed() throws {
        let sides = try PairedSides()
        let plaintext = Data("pretend this is a png".utf8)
        let ciphertext = try sides.mac.sealBlob(plaintext, requestId: "request1", index: 1)
        #expect(ciphertext.count == plaintext.count + RelayBlobs.sealOverhead)
        #expect(ciphertext.range(of: plaintext) == nil)
        #expect(try sides.phone.openBlob(ciphertext, image: image(for: ciphertext, index: 1), requestId: "request1") == plaintext)
    }

    @Test func aBlobCannotMoveToAnotherRequestPositionOrPairing() throws {
        let sides = try PairedSides()
        let ciphertext = try sides.mac.sealBlob(Data("secret screenshot".utf8), requestId: "request1", index: 0)
        #expect(throws: LinkError.cannotDecrypt) { try sides.phone.openBlob(ciphertext, image: image(for: ciphertext), requestId: "request2") }
        #expect(throws: LinkError.cannotDecrypt) { try sides.phone.openBlob(ciphertext, image: image(for: ciphertext, index: 1), requestId: "request1") }
        let other = try PairedSides()
        #expect(throws: LinkError.cannotDecrypt) { try other.phone.openBlob(ciphertext, image: image(for: ciphertext), requestId: "request1") }
    }

    @Test func sizeAndDigestAreCheckedBeforeDecrypting() throws {
        let sides = try PairedSides()
        let ciphertext = try sides.mac.sealBlob(Data("screenshot".utf8), requestId: "request1", index: 0)
        var tampered = ciphertext
        tampered[tampered.count - 1] ^= 0x01
        #expect(throws: LinkError.malformed) { try sides.phone.openBlob(tampered, image: image(for: ciphertext), requestId: "request1") }
        #expect(throws: LinkError.malformed) { try sides.phone.openBlob(ciphertext + Data([0]), image: image(for: ciphertext), requestId: "request1") }
        #expect(throws: LinkError.malformed) { try sides.mac.sealBlob(Data(), requestId: "bad id", index: 0) }
    }
}

@Suite struct LinkImageWireTests {
    @Test func aRequestCarriesItsImagesAndOlderRequestsHaveNone() throws {
        let images = [
            LinkImage(index: 0, blobId: "a", byteSize: 100, sha256: "00", width: 10, height: 20, format: "jpeg"),
            LinkImage(index: 2, blobId: "b", byteSize: 200, sha256: "11", width: 30, height: 40, format: "png", question: 0, option: 1),
        ]
        let request = LinkRequest(
            requestId: "request1", macName: "Studio", request: StewRequest(session: SessionInfo(name: "app"), prompt: .notify(NotifyRequest(title: "Look"))),
            receivedAt: Date(timeIntervalSince1970: 1_800_000_000), deadline: nil, queued: false, extendBy: nil, hardDeny: false, risk: nil,
            images: images, imagesOnMac: 1
        )
        let decoded = try LinkJSON.decode(LinkRequest.self, from: LinkJSON.encode(request))
        #expect(decoded == request)
        #expect(decoded.requestImages == [images[0]])
        #expect(decoded.image(question: 0, option: 1) == images[1])
        #expect(decoded.imagesOnMacNote == "1 image is on Studio.")
        #expect(images[1].fileExtension == "png" && images[0].fileExtension == "jpg")

        var older = request
        older.images = nil
        older.imagesOnMac = nil
        let text = String(decoding: try LinkJSON.encode(older), as: UTF8.self)
        #expect(!text.contains("images"))
        #expect(try LinkJSON.decode(LinkRequest.self, from: Data(text.utf8)).imagesOnMacNote == nil)
    }

    @Test func relayInfoSaysWhetherItKeepsImages() throws {
        let info = try JSONDecoder().decode(RelayInfo.self, from: Data(#"{"protocols":[2],"blobs":true,"maxBlobBytes":1048576,"maxBlobsPerRequest":2,"maxBlobLifetimeSeconds":86400}"#.utf8))
        #expect(info.acceptsBlobs)
        #expect(RelayBlobs.maxImageBytes(info) == 1_048_576 - 28)
        #expect(info.maxBlobsPerRequest == 2)
        let older = try JSONDecoder().decode(RelayInfo.self, from: Data(#"{"protocols":[2]}"#.utf8))
        #expect(!older.acceptsBlobs)
        #expect(RelayBlobs.maxImageBytes(RelayInfo(protocols: [2], blobs: true)) == 2 * 1024 * 1024 - 28)
    }

    @Test func aRelayWithoutBlobsIsAskedAgainOnlyForImages() {
        let without = RelayProbe.v2(RelayInfo(protocols: [2]))
        let with = RelayProbe.v2(RelayInfo(protocols: [2], blobs: true))
        #expect(!RelayInfoRefresh.shouldAsk(cached: without, age: 3600, purpose: .use))
        #expect(!RelayInfoRefresh.shouldAsk(cached: without, age: 60, purpose: .blobs))
        #expect(RelayInfoRefresh.shouldAsk(cached: without, age: 600, purpose: .blobs))
        #expect(!RelayInfoRefresh.shouldAsk(cached: with, age: 3600, purpose: .blobs))
    }

    @Test func uploadAndPathsHaveTheProtocolsShape() throws {
        let upload = RelayBlobUpload(requestId: "request1", expiresAt: 1_800_000_000, ciphertext: Data([1, 2, 3]))
        #expect(String(decoding: try LinkJSON.encode(upload), as: UTF8.self) == #"{"ciphertext":"AQID","expiresAt":1800000000,"requestId":"request1"}"#)
        #expect(RelayVersion.v2.pairingPath("pair1", RelayBlobs.uploadAction) == "/v2/pairings/pair1/blobs")
        #expect(RelayVersion.v2.pairingPath("pair1", RelayBlobs.downloadAction("blob1")) == "/v2/pairings/pair1/blobs/blob1")
        #expect(RelayVersion.v2.pairingPath("pair1", RelayBlobs.deleteAction(requestId: "request1")) == "/v2/pairings/pair1/requests/request1/blobs")
        let created = try JSONDecoder().decode(RelayBlobCreated.self, from: Data(#"{"blobId":"x","byteSize":3,"expiresAt":5}"#.utf8))
        #expect(created == RelayBlobCreated(blobId: "x", byteSize: 3, expiresAt: 5))
    }
}
