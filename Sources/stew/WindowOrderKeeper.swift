import AppKit
import StewCore

extension Notification.Name {
    /// Posted with the window when Settings or Setup is shown on request: that window then
    /// belongs in front, and `WindowOrderKeeper` leaves it there.
    static let stewWindowShown = Notification.Name("nl.koode.stew.windowShown")
}

/// Activating stew brings every stew window to the front. The panel's reply field and a
/// click in the menu bar popover activate stew only to get the keyboard, so a Settings window
/// that sat behind other apps' windows would end up in front of them. `keep()` notes, just
/// before stew activates, the window in front of each of stew's other windows; each goes back
/// behind it once stew is active and again on `restore()`. A window shown on request in the
/// meantime stays where it is.
final class WindowOrderKeeper {
    private var stacking: [(window: NSWindow, behind: Int)] = []
    private var observers: [NSObjectProtocol] = []
    /// Settings or Setup was shown on request since `keep()`.
    private(set) var windowShown = false

    deinit { stopObserving() }

    /// Notes the order of stew's normal windows, other than `excluded`, and puts them back
    /// once stew is active.
    func keep(except excluded: NSWindow?) {
        stopObserving()
        windowShown = false
        stacking = Self.ownWindowsBehindOthers(except: excluded)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.putBack()
        })
        observers.append(center.addObserver(forName: .stewWindowShown, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            windowShown = true
            stacking.removeAll { $0.window === note.object as? NSWindow }
        })
    }

    /// Puts the windows back behind the windows that were in front of them, and stops.
    func restore() {
        putBack()
        forget()
    }

    /// Stops without moving any window.
    func forget() {
        stopObserving()
        stacking = []
    }

    private func putBack() {
        let onScreen = Set(Self.windowNumbersFrontToBack())
        for (window, behind) in stacking where window.isVisible && onScreen.contains(behind) {
            window.order(.below, relativeTo: behind)
        }
    }

    private func stopObserving() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    /// Stew's visible normal windows other than `excluded`, each with the window in front of it.
    private static func ownWindowsBehindOthers(except excluded: NSWindow?) -> [(window: NSWindow, behind: Int)] {
        let own = NSApp.windows.filter { $0 !== excluded && $0.isVisible && $0.level == .normal }
        let pairs = WindowStacking.windowsInFront(of: own.map(\.windowNumber), frontToBack: windowNumbersFrontToBack())
        return pairs.compactMap { pair in
            own.first { $0.windowNumber == pair.window }.map { (window: $0, behind: pair.behind) }
        }
    }

    /// The normal windows on screen, frontmost first. Window numbers and layers need no
    /// screen recording permission.
    private static func windowNumbersFrontToBack() -> [Int] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { window in
            guard (window[kCGWindowLayer as String] as? Int) == 0 else { return nil }
            return window[kCGWindowNumber as String] as? Int
        }
    }
}
