import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import StewCore

/// A folder of its own per test, removed by the caller.
private func temporaryFolder() throws -> String {
    let path = NSTemporaryDirectory() + "stew-images-test-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

/// Writes a plain image of the given size and type ("public.png", "public.jpeg"), with an
/// EXIF orientation when one is given.
@discardableResult
func writeTestImage(_ path: String, width: Int, height: Int, type: String = "public.png", orientation: Int? = nil) throws -> String {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type as CFString, 1, nil)!
    var properties: [CFString: Any] = [:]
    if let orientation { properties[kCGImagePropertyOrientation] = orientation }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return path
}

@Suite struct RequestImageInspectTests {
    @Test func readsThePixelSizeOfAnAcceptedImage() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let png = try writeTestImage(folder + "/shot.png", width: 40, height: 30)
        let jpeg = try writeTestImage(folder + "/photo.jpg", width: 20, height: 10, type: "public.jpeg")
        let pngSize = try RequestImages.inspect(path: png)
        let jpegSize = try RequestImages.inspect(path: jpeg)
        #expect(pngSize.width == 40 && pngSize.height == 30)
        #expect(jpegSize.width == 20 && jpegSize.height == 10)
    }

    @Test func swapsWidthAndHeightForAQuarterTurn() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let turned = try writeTestImage(folder + "/turned.jpg", width: 40, height: 30, type: "public.jpeg", orientation: 6)
        let size = try RequestImages.inspect(path: turned)
        #expect(size.width == 30 && size.height == 40)
    }

    @Test func refusesWhatIsNotAnAcceptedImage() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let text = folder + "/notes.png"
        try Data("not an image".utf8).write(to: URL(fileURLWithPath: text))
        let tiff = try writeTestImage(folder + "/scan.tiff", width: 4, height: 4, type: "public.tiff")
        let empty = folder + "/empty.png"
        FileManager.default.createFile(atPath: empty, contents: Data())

        #expect(throws: RequestImages.ValidationError.self) { try RequestImages.inspect(path: folder + "/missing.png") }
        #expect(throws: RequestImages.ValidationError.self) { try RequestImages.inspect(path: folder) }
        #expect(throws: RequestImages.ValidationError.self) { try RequestImages.inspect(path: text) }
        #expect(throws: RequestImages.ValidationError.self) { try RequestImages.inspect(path: tiff) }
        #expect(throws: RequestImages.ValidationError.self) { try RequestImages.inspect(path: empty) }
        do {
            _ = try RequestImages.inspect(path: text)
        } catch let error as RequestImages.ValidationError {
            #expect(error.description == "not a PNG, JPEG, HEIC, GIF or WebP image: \(text)")
        }
    }
}

@Suite struct RequestImageCollectTests {
    private func question(_ text: String, images: [String?]) -> Question {
        Question(
            question: text, header: "H",
            options: images.enumerated().map { index, image in QuestionOption(label: "Option \(index)", description: "", image: image) }
        )
    }

    @Test func resolvesPathsAgainstTheWorkingDirectoryAndMovesOptionImagesIntoTheRequest() throws {
        let sizes = ["/work/a.png": (10, 20), "/work/shots/left.png": (30, 40), "/tmp/right.png": (50, 60)]
        let set = QuestionSet(questions: [question("Which layout?", images: ["shots/left.png", "/tmp/right.png"])])
        let collected = try RequestImages.collect(paths: ["./a.png"], questions: set, workingDirectory: "/work") { path in
            guard let size = sizes[path] else { throw RequestImages.ValidationError("image not found: \(path)") }
            return size
        }
        #expect(collected.images == [
            RequestImage(path: "/work/a.png", width: 10, height: 20),
            RequestImage(path: "/work/shots/left.png", width: 30, height: 40, question: 0, option: 0),
            RequestImage(path: "/tmp/right.png", width: 50, height: 60, question: 0, option: 1),
        ])
        #expect(collected.questions?.questions[0].options.allSatisfy { $0.image == nil } == true)
    }

    @Test func refusesMoreThanThreeImagesCountingOptions() throws {
        let set = QuestionSet(questions: [question("Which?", images: ["/b.png", "/c.png"])])
        #expect(throws: RequestImages.ValidationError("at most 3 images per request, options included; got 4")) {
            _ = try RequestImages.collect(paths: ["/a.png", "/d.png"], questions: set, workingDirectory: "/") { _ in (1, 1) }
        }
    }

    @Test func passesOnTheFirstFileError() {
        #expect(throws: RequestImages.ValidationError("image not found: /x/gone.png")) {
            _ = try RequestImages.collect(paths: ["gone.png"], workingDirectory: "/x") { path in throw RequestImages.ValidationError("image not found: \(path)") }
        }
    }

    @Test func validateChecksCountAndOptionReferences() throws {
        let set = QuestionSet(questions: [question("Which?", images: [nil, nil])])
        let onOption = RequestImage(path: "/a.png", width: 1, height: 1, question: 0, option: 1)
        try RequestImages.validate([onOption], prompt: .question(set))
        #expect(throws: RequestImages.ValidationError.self) {
            try RequestImages.validate([RequestImage(path: "/a.png", width: 1, height: 1, question: 0, option: 2)], prompt: .question(set))
        }
        #expect(throws: RequestImages.ValidationError.self) {
            try RequestImages.validate([onOption], prompt: .notify(NotifyRequest(title: "Done")))
        }
        let four = Array(repeating: RequestImage(path: "/a.png", width: 1, height: 1), count: 4)
        #expect(throws: RequestImages.ValidationError.self) { try RequestImages.validate(four, prompt: .notify(NotifyRequest(title: "Done"))) }
        let leftInOption = QuestionSet(questions: [question("Which?", images: ["/a.png", nil])])
        #expect(throws: RequestImages.ValidationError.self) { try RequestImages.validate([], prompt: .question(leftInOption)) }
    }
}

@Suite struct RequestImageModelTests {
    private let session = SessionInfo(name: "app", id: "aaaa-1111")

    @Test func aRequestKeepsItsImagesThroughJSON() throws {
        let images = [
            RequestImage(path: "/s/0.png", width: 10, height: 20),
            RequestImage(path: "/s/1.png", width: 30, height: 40, question: 0, option: 1),
        ]
        let request = StewRequest(session: session, prompt: .notify(NotifyRequest(title: "Look")), images: images)
        let decoded = try Wire.decode(StewRequest.self, line: try Wire.encode(request).dropLast())
        #expect(decoded.images == images)
        #expect(decoded.requestImages == [images[0]])
        #expect(decoded.image(question: 0, option: 1) == images[1])
        #expect(decoded.image(question: 0, option: 0) == nil)
    }

    @Test func aRequestFromBeforeImagesHasNone() throws {
        let line = Data(#"{"kind":"notify","session":{"name":"app"},"wait":false,"notify":{"title":"Hi","level":"info"}}"#.utf8)
        let decoded = try Wire.decode(StewRequest.self, line: line)
        #expect(decoded.images == nil)
        #expect(decoded.requestImages.isEmpty)
        #expect(!String(decoding: try Wire.encode(decoded), as: UTF8.self).contains("images"))
    }

    @Test func historyAndNeedsKeepTheImages() throws {
        let images = [RequestImage(path: "/s/0.png", width: 10, height: 20)]
        let request = StewRequest(session: session, prompt: .notify(NotifyRequest(title: "Look")), images: images)
        #expect(request.forHistory.images == images)
        let record = NeedsItem(id: "abc", created: Date(), session: session, needs: NeedsRequest(title: "Plug it in"), images: images)
        #expect(record.request.images == images)
        #expect(HistoryEntry.record(record, outcome: .done, note: nil, ended: Date()).request?.images == images)
        let older = try JSONDecoder().decode(NeedsItem.self, from: Data(#"{"id":"abc","created":0,"session":{"name":"app"},"needs":{"title":"Plug it in"},"parked":false,"reminded":false}"#.utf8))
        #expect(older.images == nil)
    }
}

@Suite struct RequestImageStoreTests {
    @Test func adoptCopiesEachImageIntoAPrivateFolder() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let source = try writeTestImage(folder + "/shot.png", width: 12, height: 8)
        let store = RequestImageStore(directory: folder + "/store")
        let adopted = try store.adopt([RequestImage(path: source, width: 1, height: 1, question: 0, option: 1)])

        #expect(adopted.count == 1)
        #expect(adopted[0].path != source)
        #expect(store.contains(adopted[0].path))
        #expect(!store.contains(source))
        #expect(adopted[0].width == 12 && adopted[0].height == 8)
        #expect(adopted[0].question == 0 && adopted[0].option == 1)
        #expect(FileManager.default.contents(atPath: adopted[0].path) == FileManager.default.contents(atPath: source))
        let fileMode = try FileManager.default.attributesOfItem(atPath: adopted[0].path)[.posixPermissions] as? Int
        let folderMode = try FileManager.default.attributesOfItem(atPath: (adopted[0].path as NSString).deletingLastPathComponent)[.posixPermissions] as? Int
        #expect(fileMode == 0o600)
        #expect(folderMode == 0o700)
        try FileManager.default.removeItem(atPath: source)
        #expect(FileManager.default.fileExists(atPath: adopted[0].path))
    }

    @Test func adoptCopiesTheBytesALinkPointsAtAndLeavesTheAgentsFileAlone() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let source = try writeTestImage(folder + "/shot.png", width: 6, height: 4)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source)
        try FileManager.default.createSymbolicLink(atPath: folder + "/absolute.png", withDestinationPath: source)
        try FileManager.default.createSymbolicLink(atPath: folder + "/relative.png", withDestinationPath: "shot.png")
        let store = RequestImageStore(directory: folder + "/store")
        let adopted = try store.adopt([
            RequestImage(path: folder + "/absolute.png", width: 1, height: 1),
            RequestImage(path: folder + "/relative.png", width: 1, height: 1),
        ])

        for image in adopted {
            let attributes = try FileManager.default.attributesOfItem(atPath: image.path)
            #expect(attributes[.type] as? FileAttributeType == .typeRegular)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: image.path)) == nil)
            #expect(FileManager.default.contents(atPath: image.path) == FileManager.default.contents(atPath: source))
            #expect(image.width == 6 && image.height == 4)
        }
        #expect(try FileManager.default.attributesOfItem(atPath: source)[.posixPermissions] as? Int == 0o644)
        try FileManager.default.removeItem(atPath: source)
        #expect(adopted.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func adoptRefusesAFolderAndAFolderBehindALink() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try FileManager.default.createDirectory(atPath: folder + "/shots.png", withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(atPath: folder + "/link.png", withDestinationPath: "shots.png")
        let store = RequestImageStore(directory: folder + "/store")
        for path in [folder + "/shots.png", folder + "/link.png"] {
            #expect(throws: RequestImages.ValidationError("image is a folder, not a file: \(path)")) {
                _ = try store.adopt([RequestImage(path: path, width: 2, height: 2)], inspect: { _ in (2, 2) })
            }
        }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: folder + "/store")) == [])
    }

    @Test func adoptNamesTheAgentsPathWhenTheCopyIsNoImage() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let path = folder + "/notes.png"
        try Data("not an image".utf8).write(to: URL(fileURLWithPath: path))
        let store = RequestImageStore(directory: folder + "/store")
        #expect(throws: RequestImages.ValidationError("not a PNG, JPEG, HEIC, GIF or WebP image: \(path)")) {
            _ = try store.adopt([RequestImage(path: path, width: 2, height: 2)])
        }
    }

    @Test func adoptLeavesNothingBehindWhenOneImageFails() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let good = try writeTestImage(folder + "/good.png", width: 2, height: 2)
        let store = RequestImageStore(directory: folder + "/store")
        #expect(throws: RequestImages.ValidationError.self) {
            _ = try store.adopt([RequestImage(path: good, width: 2, height: 2), RequestImage(path: folder + "/gone.png", width: 2, height: 2)])
        }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: folder + "/store")) == [])
    }

    @Test func keepStoresAnImageThatArrivedPrivatelyAndWhole() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let contents = try Data(contentsOf: URL(fileURLWithPath: writeTestImage(folder + "/shot.png", width: 12, height: 8)))
        let store = RequestImageStore(directory: folder + "/store")
        let path = store.newFolder() + "/0.png"
        #expect(!store.isAvailable(path))
        try store.keep(contents, at: path)
        #expect(store.isAvailable(path))
        #expect(FileManager.default.contents(atPath: path) == contents)
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        let imageFolder = (path as NSString).deletingLastPathComponent
        #expect(try FileManager.default.attributesOfItem(atPath: imageFolder)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: imageFolder) == ["0.png"])
    }

    @Test func keepRefusesWhatIsNoImageAndAnyPlaceOutsideTheStore() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let contents = try Data(contentsOf: URL(fileURLWithPath: writeTestImage(folder + "/shot.png", width: 2, height: 2)))
        let store = RequestImageStore(directory: folder + "/store")
        let path = store.newFolder() + "/0.png"
        #expect(throws: (any Error).self) { try store.keep(Data("no image".utf8), at: path) }
        #expect(!FileManager.default.fileExists(atPath: path) && !FileManager.default.fileExists(atPath: path + ".part"))
        #expect(throws: RequestImages.ValidationError.self) { try store.keep(contents, at: folder + "/0.png") }
        #expect(throws: RequestImages.ValidationError.self) { try store.keep(contents, at: folder + "/store/../0.png") }
    }

    @Test func removeTakesOnlyTheRequestsOwnFolder() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let source = try writeTestImage(folder + "/shot.png", width: 2, height: 2)
        let store = RequestImageStore(directory: folder + "/store")
        let image = RequestImage(path: source, width: 2, height: 2)
        let removed = try store.adopt([image, image])
        let other = try store.adopt([image])
        store.remove(removed + [image, RequestImage(path: folder + "/store/0.png", width: 2, height: 2)])
        #expect(!FileManager.default.fileExists(atPath: (removed[0].path as NSString).deletingLastPathComponent))
        #expect(store.isAvailable(other[0].path))
        #expect(FileManager.default.fileExists(atPath: source))
    }

    @Test func sweepRemovesOnlyOldFoldersNothingRefersTo() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let source = try writeTestImage(folder + "/shot.png", width: 2, height: 2)
        let store = RequestImageStore(directory: folder + "/store")
        let kept = try store.adopt([RequestImage(path: source, width: 2, height: 2)])
        let dropped = try store.adopt([RequestImage(path: source, width: 2, height: 2)])
        let young = try store.adopt([RequestImage(path: source, width: 2, height: 2)])

        let later = Date().addingTimeInterval(RequestImageStore.sweepGrace + 60)
        let youngFolder = (young[0].path as NSString).deletingLastPathComponent
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: youngFolder)
        #expect(store.sweep(keeping: kept, now: later) == 1)
        #expect(FileManager.default.fileExists(atPath: kept[0].path))
        #expect(!FileManager.default.fileExists(atPath: dropped[0].path))
        #expect(FileManager.default.fileExists(atPath: young[0].path))
    }
}
