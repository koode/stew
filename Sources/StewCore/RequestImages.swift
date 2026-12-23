import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// An image attached to a request, such as a screenshot of a UI state, an error on screen
/// or the options of a design choice. The agent names a file; the daemon keeps its own
/// copy for as long as the request is in History, and the panel and the phone show it.
public struct RequestImage: Codable, Equatable, Sendable {
    /// The image file. From the command line: the agent's file, as an absolute path. In the
    /// daemon and everything it hands on: the daemon's own copy (`RequestImageStore`).
    public var path: String
    /// Pixel size, with the file's orientation applied.
    public var width: Int
    public var height: Int
    /// For an image on a question's option: the index of the question and of the option.
    /// Both nil for an image of the request as a whole.
    public var question: Int?
    public var option: Int?

    public init(path: String, width: Int, height: Int, question: Int? = nil, option: Int? = nil) {
        self.path = path
        self.width = width
        self.height = height
        self.question = question
        self.option = option
    }

    /// True for an image that belongs to one option of a question.
    public var isOnOption: Bool { question != nil && option != nil }
}

extension StewRequest {
    /// The images of the request as a whole, in the order the agent gave them. The panel
    /// shows these above the answers.
    public var requestImages: [RequestImage] {
        (images ?? []).filter { !$0.isOnOption }
    }

    /// The image on one option of a question, if the agent attached one.
    public func image(question: Int, option: Int) -> RequestImage? {
        images?.first { $0.question == question && $0.option == option }
    }
}

public enum RequestImages {
    /// At most this many images per request, options included.
    public static let maxCount = 3
    /// The largest file the command line takes. The phone gets a smaller copy.
    public static let maxFileBytes = 30 * 1024 * 1024
    /// Uniform type identifiers of the formats stew takes: PNG, JPEG, HEIC, GIF and WebP.
    public static let acceptedTypes: Set<String> = [
        "public.png", "public.jpeg", "public.heic", "public.heif", "com.compuserve.gif", "org.webmproject.webp",
    ]

    public struct ValidationError: Error, Equatable, CustomStringConvertible {
        public let description: String

        public init(_ description: String) {
            self.description = description
        }
    }

    /// Checks one file and returns its pixel size: it must exist, be a regular file of at
    /// most `maxFileBytes`, and be a PNG, JPEG, HEIC, GIF or WebP image that ImageIO reads.
    public static func inspect(path: String) throws -> (width: Int, height: Int) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw ValidationError("image not found: \(path)")
        }
        guard !isDirectory.boolValue else { throw ValidationError("image is a folder, not a file: \(path)") }
        guard FileManager.default.isReadableFile(atPath: path) else { throw ValidationError("cannot read image: \(path)") }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        guard size > 0 else { throw ValidationError("image is empty: \(path)") }
        guard size <= maxFileBytes else {
            throw ValidationError("image is larger than \(maxFileBytes / 1024 / 1024) MB: \(path)")
        }
        #if canImport(ImageIO)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options),
              let type = CGImageSourceGetType(source) as String?, acceptedTypes.contains(type) else {
            throw ValidationError("not a PNG, JPEG, HEIC, GIF or WebP image: \(path)")
        }
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              pixelWidth > 0, pixelHeight > 0 else {
            throw ValidationError("cannot read the image data: \(path)")
        }
        // Orientations 5 to 8 turn the image a quarter, so width and height swap.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (pixelHeight, pixelWidth) : (pixelWidth, pixelHeight)
        #else
        throw ValidationError("images need ImageIO, which this system does not have")
        #endif
    }

    /// The absolute form of a path the agent typed, relative to its working directory.
    public static func absolutePath(_ path: String, workingDirectory: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : (workingDirectory as NSString).appendingPathComponent(expanded)
        return (absolute as NSString).standardizingPath
    }

    /// The images of one request from the command line: the `--image` paths, then the
    /// `image` of each question option in order. Each file is checked with `inspect`; the
    /// options lose their `image`, since the request carries it as a `RequestImage`.
    public static func collect(
        paths: [String],
        questions: QuestionSet? = nil,
        workingDirectory: String,
        inspect: (String) throws -> (width: Int, height: Int) = RequestImages.inspect(path:)
    ) throws -> (images: [RequestImage], questions: QuestionSet?) {
        var images: [RequestImage] = []
        for path in paths {
            let absolute = absolutePath(path, workingDirectory: workingDirectory)
            let size = try inspect(absolute)
            images.append(RequestImage(path: absolute, width: size.width, height: size.height))
        }
        var stripped = questions
        if var set = questions {
            for questionIndex in set.questions.indices {
                for optionIndex in set.questions[questionIndex].options.indices {
                    guard let path = set.questions[questionIndex].options[optionIndex].image else { continue }
                    set.questions[questionIndex].options[optionIndex].image = nil
                    let absolute = absolutePath(path, workingDirectory: workingDirectory)
                    let size = try inspect(absolute)
                    images.append(RequestImage(path: absolute, width: size.width, height: size.height, question: questionIndex, option: optionIndex))
                }
            }
            stripped = set
        }
        guard images.count <= maxCount else {
            throw ValidationError("at most \(maxCount) images per request, options included; got \(images.count)")
        }
        return (images, stripped)
    }

    /// Checks the images a request arrives with: how many, and that an option's image
    /// points at a question and option that exist.
    public static func validate(_ images: [RequestImage], prompt: Prompt) throws {
        guard images.count <= maxCount else {
            throw ValidationError("at most \(maxCount) images per request, options included; got \(images.count)")
        }
        for image in images {
            guard image.width > 0, image.height > 0 else { throw ValidationError("an image has no size") }
            guard image.question != nil || image.option != nil else { continue }
            guard case .question(let set) = prompt, let questionIndex = image.question, let optionIndex = image.option,
                  set.questions.indices.contains(questionIndex), set.questions[questionIndex].options.indices.contains(optionIndex) else {
                throw ValidationError("an image names an option the request does not have")
            }
        }
        if case .question(let set) = prompt, set.questions.contains(where: { $0.options.contains { $0.image != nil } }) {
            throw ValidationError("an option's image must reach stew as one of the request's images")
        }
    }
}

/// The daemon's copies of request images: one folder per request under `directory`, so a
/// request keeps its images after the agent deletes its files, and History shows them as
/// long as it keeps the entry. Folders are 0700 and files 0600: a screenshot can hold
/// anything that was on screen.
public struct RequestImageStore: Sendable {
    public let directory: String

    /// A folder that History no longer refers to goes once it is this old, so a request
    /// that is still on its way to the panel never loses its images.
    public static let sweepGrace: TimeInterval = 600

    public init(directory: String) {
        self.directory = directory
    }

    /// Copies each image into a new folder of its own and returns the images with the
    /// copies' paths. Each copy is a new regular file holding the bytes of the file the path
    /// resolves to, never a link to the agent's file, and the agent's file is left as it is.
    /// The copy is checked again, since the daemon cannot trust that the command line did.
    /// Nothing is kept when one fails.
    public func adopt(_ images: [RequestImage], inspect: (String) throws -> (width: Int, height: Int) = RequestImages.inspect(path:)) throws -> [RequestImage] {
        guard !images.isEmpty else { return [] }
        let fileManager = FileManager.default
        let folder = (directory as NSString).appendingPathComponent(UUID().uuidString.lowercased())
        var adopted: [RequestImage] = []
        do {
            try fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fileManager.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for (index, image) in images.enumerated() {
                let source = URL(fileURLWithPath: image.path).resolvingSymlinksInPath().path
                let contents = try Self.regularFileContents(atPath: source, named: image.path)
                let fileExtension = (source as NSString).pathExtension.lowercased()
                let name = fileExtension.isEmpty ? "\(index)" : "\(index).\(fileExtension)"
                let copy = (folder as NSString).appendingPathComponent(name)
                try Self.writePrivateFile(contents, toPath: copy)
                let size: (width: Int, height: Int)
                do {
                    size = try inspect(copy)
                } catch let validation as RequestImages.ValidationError {
                    throw RequestImages.ValidationError(validation.description.replacingOccurrences(of: copy, with: image.path))
                }
                var stored = image
                stored.path = copy
                stored.width = size.width
                stored.height = size.height
                adopted.append(stored)
            }
        } catch {
            try? fileManager.removeItem(atPath: folder)
            if let validation = error as? RequestImages.ValidationError { throw validation }
            throw RequestImages.ValidationError("cannot keep a copy of an image: \(error.localizedDescription)")
        }
        return adopted
    }

    /// The bytes of a regular file of at most `RequestImages.maxFileBytes`. The path is
    /// opened without following a link, so a link swapped in after the path was resolved
    /// is refused rather than followed.
    static func regularFileContents(atPath path: String, named name: String) throws -> Data {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { throw RequestImages.ValidationError("image not found: \(name)") }
            if errno == ELOOP { throw RequestImages.ValidationError("image is not a regular file: \(name)") }
            throw RequestImages.ValidationError("cannot read image: \(name)")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw RequestImages.ValidationError("cannot read image: \(name)") }
        guard status.st_mode & S_IFMT == S_IFREG else {
            if status.st_mode & S_IFMT == S_IFDIR { throw RequestImages.ValidationError("image is a folder, not a file: \(name)") }
            throw RequestImages.ValidationError("image is not a regular file: \(name)")
        }
        guard status.st_size <= RequestImages.maxFileBytes else {
            throw RequestImages.ValidationError("image is larger than \(RequestImages.maxFileBytes / 1024 / 1024) MB: \(name)")
        }
        let contents = try handle.read(upToCount: RequestImages.maxFileBytes + 1) ?? Data()
        guard contents.count <= RequestImages.maxFileBytes else {
            throw RequestImages.ValidationError("image is larger than \(RequestImages.maxFileBytes / 1024 / 1024) MB: \(name)")
        }
        return contents
    }

    /// Writes a new file that only this user can read; fails when anything is at `path`.
    static func writePrivateFile(_ contents: Data, toPath path: String) throws {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path]) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: contents)
        // The mode `open` takes passes through the umask; this makes it 0600 whatever the umask.
        guard fchmod(descriptor, 0o600) == 0 else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: path]) }
    }

    /// The path of a new folder for one request's images. Nothing is made until `keep`.
    public func newFolder() -> String {
        (directory as NSString).appendingPathComponent(UUID().uuidString.lowercased())
    }

    /// Keeps the bytes of an image that came from a paired Mac at `path`, in a folder from
    /// `newFolder`. The file is checked as `adopt` checks one, and is at `path` only once it
    /// is whole, so the panel never reads half an image.
    public func keep(_ contents: Data, at path: String, inspect: (String) throws -> (width: Int, height: Int) = RequestImages.inspect(path:)) throws {
        guard contains(path) else { throw RequestImages.ValidationError("not a place for a stored image: \(path)") }
        guard contents.count <= RequestImages.maxFileBytes else {
            throw RequestImages.ValidationError("image is larger than \(RequestImages.maxFileBytes / 1024 / 1024) MB: \(path)")
        }
        let fileManager = FileManager.default
        let folder = (path as NSString).deletingLastPathComponent
        try fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let partial = path + ".part"
        try? fileManager.removeItem(atPath: partial)
        do {
            try Self.writePrivateFile(contents, toPath: partial)
            _ = try inspect(partial)
            try fileManager.moveItem(atPath: partial, toPath: path)
        } catch {
            try? fileManager.removeItem(atPath: partial)
            throw error
        }
    }

    /// Removes the folders `images` lie in, for a request nothing refers to anymore.
    public func remove(_ images: [RequestImage]) {
        let root = (directory as NSString).standardizingPath
        for folder in Set(images.map { (($0.path as NSString).standardizingPath as NSString).deletingLastPathComponent })
        where (folder as NSString).deletingLastPathComponent == root {
            try? FileManager.default.removeItem(atPath: folder)
        }
    }

    /// Removes every folder that none of `referenced` lies in, once it is older than
    /// `grace`. Returns how many went.
    @discardableResult
    public func sweep(keeping referenced: [RequestImage], now: Date = Date(), grace: TimeInterval = RequestImageStore.sweepGrace) -> Int {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory) else { return 0 }
        let root = (directory as NSString).standardizingPath
        let kept = Set(referenced.map { (($0.path as NSString).deletingLastPathComponent as NSString).standardizingPath })
        var removed = 0
        for name in names where !name.hasPrefix(".") {
            let folder = (root as NSString).appendingPathComponent(name)
            guard !kept.contains(folder) else { continue }
            let modified = (try? fileManager.attributesOfItem(atPath: folder)[.modificationDate] as? Date) ?? .distantPast
            guard now.timeIntervalSince(modified) >= grace else { continue }
            if (try? fileManager.removeItem(atPath: folder)) != nil { removed += 1 }
        }
        return removed
    }

    /// Whether a path is one of this store's copies, so a request can never make the
    /// daemon show or send a file of its choosing as a stored image.
    public func contains(_ path: String) -> Bool {
        let root = (directory as NSString).standardizingPath + "/"
        return (path as NSString).standardizingPath.hasPrefix(root)
    }
}
