import AppKit
import StewCore

/// A request image at full size, in a window of its own. Like the panel it never takes
/// keyboard focus, so the person keeps typing where they were; its close button and the
/// open-image shortcut close it.
final class ImageViewer {
    static let shared = ImageViewer()

    private var panel: ImageViewerPanel?
    /// The image it shows, and the panel request it came from; nil for History.
    private var shown: (path: String, owner: UUID?)?

    /// Shows `image`, or closes the window when it already shows it.
    func toggle(_ image: RequestImage, title: String, owner: UUID?) {
        if let panel, panel.isVisible, shown?.path == image.path {
            panel.orderOut(nil)
            shown = nil
            return
        }
        show(image, title: title, owner: owner)
    }

    /// The panel moved on from request `itemID` (nil: it hid): an image opened from an
    /// earlier request closes with it.
    func panelShows(_ itemID: UUID?) {
        guard let shown, let owner = shown.owner, owner != itemID else { return }
        panel?.orderOut(nil)
        self.shown = nil
    }

    private func show(_ image: RequestImage, title: String, owner: UUID?) {
        guard RequestImageLoader.isAvailable(image.path), let picture = NSImage(contentsOfFile: image.path) else {
            NSSound.beep()
            return
        }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let scale = screen?.backingScaleFactor ?? 2
        // Pixels at the screen's scale, so a screenshot shows at the size it was taken,
        // shrunk to fit the screen with room around it.
        let natural = CGSize(width: max(1, Double(image.width) / scale), height: max(1, Double(image.height) / scale))
        let room = CGSize(width: visible.width * 0.85, height: visible.height * 0.85)
        let fitted = natural.width <= room.width && natural.height <= room.height
            ? natural
            : ImageLayout.fit(width: image.width, height: image.height, in: room)
        let content = CGSize(width: max(Self.smallest.width, fitted.width.rounded()), height: max(Self.smallest.height, fitted.height.rounded()))
        let viewer = panel ?? makePanel()
        let imageView = NSImageView(image: picture)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.animates = true
        viewer.contentView = imageView
        viewer.title = title
        viewer.setContentSize(content)
        viewer.contentAspectRatio = fitted
        let frame = viewer.frame
        viewer.setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2))
        viewer.orderFrontRegardless()
        panel = viewer
        shown = (image.path, owner)
    }

    /// Room for the title bar's buttons and title around a very small image.
    private static let smallest = CGSize(width: 240, height: 120)

    private func makePanel() -> ImageViewerPanel {
        let viewer = ImageViewerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        // Above the panel it was opened from, on every Space, like the panel itself.
        viewer.level = .statusBar
        viewer.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        viewer.hidesOnDeactivate = false
        viewer.isReleasedWhenClosed = false
        viewer.isMovableByWindowBackground = true
        return viewer
    }
}

/// Never key and never main: clicks move, resize and close it without taking focus.
final class ImageViewerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
