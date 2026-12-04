import Foundation

/// What a double-click on a window's title bar does: the choice in System Settings >
/// Desktop & Dock, "Double-click a window's title bar to", stored as the global default
/// `AppleActionOnDoubleClick`. Parts of a window that move it like a title bar answer a
/// double-click the same way.
public enum TitleBarDoubleClick: Equatable, Sendable {
    case zoom
    case minimize
    case nothing

    /// The action for the stored value. A Mac where the setting was never changed has no
    /// value, and zooms.
    public init(defaultsValue: String?) {
        switch defaultsValue {
        case "Minimize": self = .minimize
        case "None": self = .nothing
        default: self = .zoom
        }
    }
}
