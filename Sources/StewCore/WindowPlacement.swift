import CoreGraphics
import Foundation

/// Where a stew window opens: on the display the person works on, which is the one under
/// the pointer, since they just clicked there (the panel, the popover, the menu). On that
/// display a window keeps the place it had, so a window the person moved stays where they
/// put it.
public enum WindowPlacement {
    /// The frame for a window at `frame` that opens on the display whose usable area is
    /// `visible`, in screen coordinates. Unchanged when the window's center is already on
    /// that display; otherwise centered on it, and no larger than it.
    public static func frame(_ frame: CGRect, opening visible: CGRect) -> CGRect {
        if visible.contains(CGPoint(x: frame.midX, y: frame.midY)) { return frame }
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        return CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
    }
}
