import AppKit
import ImageIO
import SwiftUI
import StewCore
import StewLink

/// Reads request images for the panel and History: only the daemon's own copies, as
/// thumbnails no larger than they show, with the file's orientation applied.
enum RequestImageLoader {
    /// The store whose copies may show. Snapshots point it at their sample images.
    static var store = RequestImageStore(directory: Paths.images)
    private static let cache = NSCache<NSString, NSImage>()

    static func isAvailable(_ path: String) -> Bool {
        store.isAvailable(path)
    }

    /// The image at most `maxPixels` on its longest side, or nil when the file is missing,
    /// outside the store or unreadable.
    static func thumbnail(_ path: String, maxPixels: Int) -> NSImage? {
        guard isAvailable(path) else { return nil }
        let key = "\(path)#\(maxPixels)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixels),
              ] as CFDictionary) else { return nil }
        let thumbnail = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        cache.setObject(thumbnail, forKey: key)
        return thumbnail
    }
}

/// How the images of a paired Mac's request do that are not on this Mac.
struct RemoteImages: Equatable {
    /// The Mac that has them.
    var peer: String
    /// Images on their way here, by the path each goes to.
    var loading: Set<String>
    /// How many images that Mac did not send.
    var notSent = 0
}

private struct RemoteImagesKey: EnvironmentKey {
    static let defaultValue: RemoteImages? = nil
}

extension EnvironmentValues {
    /// Set for a request from a paired Mac: an image that is not here is then on its way,
    /// or on that Mac.
    var remoteImages: RemoteImages? {
        get { self[RemoteImagesKey.self] }
        set { self[RemoteImagesKey.self] = newValue }
    }
}

/// The images of a request as a whole, under its title: a label, Open with its key cap,
/// and the thumbnails in one row. A click opens one in Quick Look. In History, a request
/// whose files are all gone says so in one line instead.
struct RequestImageStrip: View {
    let images: [RequestImage]
    /// The open-image shortcut, shown on Open; nil where it does not work.
    let shortcut: Shortcut?
    let open: (RequestImage) -> Void
    @Environment(\.panelTextWidth) private var textWidth
    @Environment(\.panelHeightLimited) private var heightLimited
    @Environment(\.panelInInspector) private var inInspector

    /// The tallest a thumbnail gets: one image shows larger than a row of them, and both
    /// give up room in a panel taller than the screen.
    private var maxHeight: Double {
        images.count == 1 ? (heightLimited ? 120 : 180) : (heightLimited ? 84 : 120)
    }

    var body: some View {
        switch KeptImages.of(images, isAvailable: RequestImageLoader.isAvailable) {
        case .none:
            EmptyView()
        case .gone where inInspector:
            Text("The images of this request are no longer kept.")
                .font(TypeScale.callout)
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .kept, .gone:
            let boxes = ImageLayout.row(
                images.map { ($0.width, $0.height) },
                limits: ImageLayout.Limits(availableWidth: textWidth, maxHeight: maxHeight)
            )
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text(images.count == 1 ? "Image" : "Images")
                        .font(TypeScale.captionMedium)
                        .foregroundStyle(Palette.secondary)
                    Spacer(minLength: 8)
                    if let shortcut, let first = images.first(where: { RequestImageLoader.isAvailable($0.path) }) {
                        // The button's own inset hangs outside, so its key cap ends where
                        // the thumbnails and the code box do.
                        OpenImageButton(shortcut: shortcut) { open(first) }
                            .padding(.trailing, -6)
                    }
                }
                // As tall with Open as without, so the images start at one place.
                .frame(minHeight: 22)
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                        ImageThumbnail(image: image, size: boxes[index]) { open(image) }
                    }
                }
            }
        }
    }
}

/// Open, with the open-image key cap, in the secondary ink of a bar button.
struct OpenImageButton: View {
    let shortcut: Shortcut
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("Open")
                Keycap(shortcut: shortcut)
            }
        }
        .buttonStyle(BarButtonStyle())
        .help("Open in Quick Look")
    }
}

/// One image in a box of `size`, rounded like the code box with a hairline edge; the
/// image keeps its aspect ratio on the well's color. A missing or unreadable file shows
/// a neutral placeholder that says so.
struct ImageThumbnail: View {
    let image: RequestImage
    let size: CGSize
    var radius: CGFloat = Radius.box
    let open: () -> Void
    @Environment(\.displayScale) private var displayScale
    @Environment(\.remoteImages) private var remoteImages

    private var isLoading: Bool { remoteImages?.loading.contains(image.path) == true }

    private var missingText: String {
        guard let remoteImages else { return MissingImage.text }
        return isLoading ? "The image is on its way from \(remoteImages.peer)." : "This image is on \(remoteImages.peer)."
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let picture = RequestImageLoader.thumbnail(image.path, maxPixels: Int((max(size.width, size.height) * displayScale).rounded(.up)))
        Button(action: open) {
            ZStack {
                shape.fill(Palette.well)
                if let picture {
                    let fitted = ImageLayout.fit(width: image.width, height: image.height, in: size)
                    Image(nsImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width, height: fitted.height)
                } else if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    MissingImage(text: missingText, compact: size.height < 48)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(picture == nil)
        .help(picture == nil ? missingText : "Open in Quick Look")
        .accessibilityLabel(picture == nil ? missingText : "Image, \(image.width) by \(image.height) pixels")
    }
}

/// In place of an image whose file is gone or cannot be read.
struct MissingImage: View {
    var text = Self.text
    /// Too small for text: the symbol alone, with the text as its tooltip.
    var compact = false

    static let text = "This image is no longer kept."

    var body: some View {
        if compact {
            Image(systemName: "photo")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.tertiary)
                .accessibilityLabel(text)
        } else {
            VStack(spacing: 4) {
                Image(systemName: "photo")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.tertiary)
                Text(text)
                    .font(TypeScale.caption)
                    .foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
        }
    }
}

/// The highlighted answer's image, larger, in a box like the preview's under the answers.
/// An answer without an image says so, as the preview does.
struct OptionImageBox: View {
    let label: String
    let image: RequestImage?
    /// The open-image shortcut when it opens this image; nil hides its key cap.
    let shortcut: Shortcut?
    let open: (RequestImage) -> Void
    @Environment(\.panelTextWidth) private var textWidth
    @Environment(\.panelHeightLimited) private var heightLimited

    private var height: CGFloat { heightLimited ? 110 : 170 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.box, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "photo").font(.system(size: 9.5, weight: .semibold))
                Text("Image").font(.system(size: 10.5, weight: .semibold))
                Text(label).font(.system(size: 10.5)).lineLimit(1)
                Spacer(minLength: 8)
                if let shortcut, let image, RequestImageLoader.isAvailable(image.path) {
                    OpenImageButton(shortcut: shortcut) { open(image) }
                }
            }
            .foregroundStyle(Palette.secondary)
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .frame(height: 24)
            .background(Palette.wellBar)
            Hairline()
            Group {
                if let image {
                    content(image)
                } else {
                    Text("No image for this answer.")
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: height)
        }
        .frame(maxWidth: .infinity)
        .background(shape.fill(Palette.well))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.5))
    }

    @ViewBuilder private func content(_ image: RequestImage) -> some View {
        // The image fills the box's height less a margin, its aspect kept, within the
        // box's width; a very wide or tall one keeps a box large enough to click.
        let box = ImageLayout.row(
            [(image.width, image.height)],
            limits: ImageLayout.Limits(availableWidth: textWidth - 20, maxHeight: height - 20)
        )[0]
        ImageThumbnail(image: image, size: box) { open(image) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// An answer's image at the trailing edge of its row: small, with its own click that opens
/// it in Quick Look rather than choosing the answer.
struct OptionThumbnail: View {
    let image: RequestImage
    let open: () -> Void

    static let size = CGSize(width: 40, height: 28)

    var body: some View {
        ImageThumbnail(image: image, size: Self.size, radius: Radius.chip, open: open)
    }
}

/// A panel request's own images, with the panel's open-image shortcut.
struct ItemImages: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator

    var body: some View {
        let images = item.request.requestImages
        if !images.isEmpty {
            RequestImageStrip(images: images, shortcut: coordinator.openImageShortcut) { image in
                coordinator.openImage(image, of: item)
            }
            .environment(\.remoteImages, item.remoteImages)
        }
        // Images that Mac did not send: the count, as on the iPhone.
        if let remote = item.remoteImages, let note = LinkRequest.imagesOnMacNote(remote.notSent, macName: remote.peer) {
            Text(note)
                .font(TypeScale.callout)
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
