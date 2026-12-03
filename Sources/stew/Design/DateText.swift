import Foundation
import StewCore

/// The form of a date on screen, one per context:
/// - a moment, such as when a request ended, a pairing was made or a plan renews:
///   `moment`, "Dec 2 at 21:42";
/// - a time in a list grouped by day: the time of day alone, `PauseState.timeOfDay`,
///   under `History.days`' "Today", "Yesterday" or "Nov 28";
/// - a time ahead, such as the end of a pause: `Coordinator.clockText`, "21:42" today,
///   "08:00 tomorrow", else a moment.
enum DateText {
    static func moment(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
