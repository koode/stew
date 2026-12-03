import Foundation

/// The settings window widens for History's list and preview. When another tab opens, it
/// goes back to its earlier width, unless it was resized while History showed.
public struct HistoryWidening: Equatable, Sendable {
    /// The width before History widened the window.
    public let before: Double
    /// The width History left it at. A small screen can make it narrower than asked.
    public let after: Double

    public init(before: Double, after: Double) {
        self.before = before
        self.after = after
    }

    /// The width to go back to, or nil when the window was resized since History widened
    /// it: the width it has now is then one the person chose.
    public func restoredWidth(currentWidth: Double) -> Double? {
        abs(currentWidth - after) < 1 ? before : nil
    }
}
