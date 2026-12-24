import AppKit
import Quartz
import StewCore

/// Request images in Quick Look, where they can be zoomed, stepped through and opened in
/// Preview. A click on an image gives Quick Look the keyboard, so Space and Escape close it,
/// and closing it gives the keyboard back to the app that had it. The open-image shortcut
/// works while the person types elsewhere, so it opens Quick Look without the keyboard.
final class ImageViewer: NSObject {
    static let shared = ImageViewer()

    /// One image of a request, with the title Quick Look shows for it.
    final class Page: NSObject, QLPreviewItem {
        let path: String
        let title: String

        init(path: String, title: String) {
            self.path = path
            self.title = title
        }

        var previewItemURL: URL? { URL(fileURLWithPath: path) }
        var previewItemTitle: String? { title }
    }

    private var pages: [Page] = []
    /// The panel request the images came from; nil for History.
    private var owner: UUID?
    /// The app that had the keyboard before Quick Look; nil when that was stew itself.
    private var previousApp: NSRunningApplication?
    /// Keeps Settings and Setup behind other apps' windows while Quick Look activates stew.
    private let windowOrder = WindowOrderKeeper()
    private var observers: [NSObjectProtocol] = []
    /// Quick Look is on its way out: it fades, and a second close during that keeps it open.
    private var closing = false

    /// The open Quick Look panel, or nil: asking for the shared panel would create it.
    private var openPanel: QLPreviewPanel? {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible, !pages.isEmpty else { return nil }
        return panel
    }

    /// Shows `pages` from the one at `index`, or closes Quick Look when it shows that one.
    func toggle(_ pages: [Page], at index: Int, owner: UUID?, takesKeyboard: Bool) {
        guard pages.indices.contains(index), RequestImageLoader.isAvailable(pages[index].path) else {
            NSSound.beep()
            return
        }
        if let openPanel, (openPanel.currentPreviewItem as? Page)?.path == pages[index].path {
            close(openPanel)
            return
        }
        show(pages, at: index, owner: owner, takesKeyboard: takesKeyboard)
    }

    /// The panel moved on from request `itemID` (nil: it hid): images opened from an earlier
    /// request close with it.
    func panelShows(_ itemID: UUID?) {
        guard let owner, owner != itemID, let openPanel else { return }
        close(openPanel)
    }

    private func close(_ panel: QLPreviewPanel) {
        guard !closing else { return }
        closing = true
        panel.orderOut(nil)
    }

    /// The app to give the keyboard back to, for a reply field that takes it from Quick Look.
    func handOverPreviousApp() -> NSRunningApplication? {
        defer { previousApp = nil }
        return previousApp
    }

    private func show(_ pages: [Page], at index: Int, owner: UUID?, takesKeyboard: Bool) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if openPanel == nil { opens(panel) }
        closing = false
        self.pages = pages
        self.owner = owner
        control(panel)
        if takesKeyboard {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        // Quick Look sets its own level, and looks for a new controller, as it comes to the
        // front: what depends on either follows that.
        control(panel)
        panel.reloadData()
        panel.currentPreviewItemIndex = index
        // Above the panel it was opened from, also when that comes to the front again, and
        // on every Space like it.
        panel.level = NSWindow.Level(NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if takesKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }

    /// Whether Quick Look shows, or is about to show, a request's images.
    var hasPages: Bool { !pages.isEmpty }

    func control(_ panel: QLPreviewPanel) {
        if panel.dataSource !== self { panel.dataSource = self }
        if panel.delegate !== self { panel.delegate = self }
    }

    private func opens(_ panel: QLPreviewPanel) {
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        // Also without the keyboard: a later click in Quick Look activates stew too.
        if !NSApp.isActive { windowOrder.keep(except: panel) }
        let center = NotificationCenter.default
        // Quick Look closes itself with Space, Escape and its close button.
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            observers.append(center.addObserver(forName: name, object: panel, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.closeIfHidden() }
            })
        }
        // A click on Settings or History while Quick Look is open: the person moved there, so
        // closing Quick Look leaves the keyboard with it.
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let window = note.object as? NSWindow, !(window is QLPreviewPanel), !(window is StewPanel),
                  openPanel != nil else { return }
            previousApp = nil
            windowOrder.forget()
        })
    }

    private func closeIfHidden() {
        guard openPanel == nil, !observers.isEmpty else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        closing = false
        pages = []
        owner = nil
        if NSApp.isActive { previousApp?.activate() }
        previousApp = nil
        windowOrder.restore()
    }
}

/// Quick Look asks the app who controls its panel each time the key window changes, and
/// empties the panel when nobody does.
extension NSApplication {
    override open func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { ImageViewer.shared.hasPages }
    override open func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { ImageViewer.shared.control(panel) }
    override open func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
}

extension ImageViewer: QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { pages.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        pages.indices.contains(index) ? pages[index] : nil
    }
}

extension ImageViewer: QLPreviewPanelDelegate {
    /// The arrow keys Quick Look leaves to the app step through the images.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
        let step: Int
        switch event.specialKey {
        case .rightArrow, .downArrow: step = 1
        case .leftArrow, .upArrow: step = -1
        default: return false
        }
        let next = panel.currentPreviewItemIndex + step
        if pages.indices.contains(next) { panel.currentPreviewItemIndex = next }
        return true
    }
}
