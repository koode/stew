import Foundation

/// How request images fit a panel: thumbnails in one row of one height. Each box keeps a
/// minimum width and height, so a very tall or very wide image still shows as a box that
/// is easy to see and click; the image keeps its aspect ratio inside it.
public enum ImageLayout {
    public struct Limits: Equatable, Sendable {
        /// The width the whole row may take.
        public var availableWidth: Double
        /// The tallest a box gets, so the panel stays compact.
        public var maxHeight: Double
        public var spacing: Double
        public var minWidth: Double
        public var minHeight: Double

        public init(availableWidth: Double, maxHeight: Double, spacing: Double = 8, minWidth: Double = 64, minHeight: Double = 56) {
            self.availableWidth = availableWidth
            self.maxHeight = maxHeight
            self.spacing = spacing
            self.minWidth = minWidth
            self.minHeight = minHeight
        }
    }

    /// The boxes of a row of images with these pixel sizes, left to right, in points. The
    /// row has one height, as tall as lets every image show whole side by side, up to
    /// `maxHeight`, so each box has its image's aspect ratio. A very tall image keeps
    /// `minWidth` and a very wide one `minHeight`; when that makes the row too wide, the
    /// wider boxes give up the room, and their images show smaller inside them.
    public static func row(_ sizes: [(width: Int, height: Int)], limits: Limits) -> [CGSize] {
        guard !sizes.isEmpty else { return [] }
        let room = limits.availableWidth - limits.spacing * Double(sizes.count - 1)
        let aspects = sizes.map { max(aspect($0), limits.minWidth / limits.maxHeight) }
        let height = min(limits.maxHeight, max(limits.minHeight, room / aspects.reduce(0, +))).rounded(.down)
        var widths = aspects.map { max(limits.minWidth, $0 * height) }
        let overflow = widths.reduce(0, +) - room
        let spare = widths.map { $0 - limits.minWidth }.reduce(0, +)
        if overflow > 0, spare > 0 {
            widths = widths.map { $0 - overflow * ($0 - limits.minWidth) / spare }
        }
        return widths.map { CGSize(width: $0.rounded(.down), height: height) }
    }

    /// The size an image of this pixel size takes inside `box`: as large as fits, with its
    /// aspect ratio kept.
    public static func fit(width: Int, height: Int, in box: CGSize) -> CGSize {
        let imageAspect = aspect((width, height))
        guard box.width > 0, box.height > 0 else { return .zero }
        if box.width / box.height > imageAspect {
            return CGSize(width: box.height * imageAspect, height: box.height)
        }
        return CGSize(width: box.width, height: box.width / imageAspect)
    }

    /// Width over height; 1 for a size that has no area, so a broken size still lays out.
    static func aspect(_ size: (width: Int, height: Int)) -> Double {
        guard size.width > 0, size.height > 0 else { return 1 }
        return Double(size.width) / Double(size.height)
    }
}

/// What a request's images show as, once their files may be gone: History keeps an entry
/// longer than a file can last, and a file can be removed by hand.
public enum KeptImages: Equatable, Sendable {
    /// The request has no images.
    case none
    /// At least one file is still there: the images show, missing ones as placeholders.
    case kept
    /// Not one file is left: one plain line says so in place of the images.
    case gone

    public static func of(_ images: [RequestImage], isAvailable: (String) -> Bool) -> KeptImages {
        guard !images.isEmpty else { return .none }
        return images.contains { isAvailable($0.path) } ? .kept : .gone
    }
}

extension RequestImageStore {
    /// Whether the panel can show the file at `path`: one of this store's copies, and a
    /// regular file that is still there and readable. Anything else shows as a placeholder.
    public func isAvailable(_ path: String) -> Bool {
        guard contains(path) else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else { return false }
        return FileManager.default.isReadableFile(atPath: path)
    }
}

extension StewRequest {
    /// The image the open-image shortcut shows: the first image of the request as a whole;
    /// on a question without one, the image of the highlighted option, else the first
    /// option on that question that has one. Only an image whose file `isAvailable`.
    public func imageToOpen(question: Int?, highlightedOption: Int?, isAvailable: (String) -> Bool = { _ in true }) -> RequestImage? {
        if let first = requestImages.first(where: { isAvailable($0.path) }) { return first }
        guard let question, let images else { return nil }
        if let highlightedOption, let image = image(question: question, option: highlightedOption), isAvailable(image.path) { return image }
        return images.filter { $0.question == question && isAvailable($0.path) }.min { ($0.option ?? 0) < ($1.option ?? 0) }
    }

    /// Every image of the request, in the order Quick Look steps through them: those of the
    /// request as a whole, then the options' in the order the questions list them.
    public var imagesInOrder: [RequestImage] {
        requestImages + (images ?? []).filter(\.isOnOption).sorted {
            ($0.question ?? 0, $0.option ?? 0) < ($1.question ?? 0, $1.option ?? 0)
        }
    }

    /// Whether the question at `index` has an image on any of its options.
    public func hasOptionImages(question index: Int) -> Bool {
        images?.contains { $0.question == index && $0.option != nil } ?? false
    }
}
