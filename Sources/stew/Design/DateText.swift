import Foundation
import StewCore

/// The form of a date on screen, one per context:
/// - a moment past, such as when a request ended or a pairing was made: `moment`,
///   "Dec 2 at 21:42";
/// - a time in a list grouped by day: the time of day alone, `PauseState.timeOfDay`,
///   under `History.days`' "Today", "Yesterday" or "Nov 28";
/// - a time ahead, such as the end of a pause, an approval or a plan: `ahead`, "21:42"
///   today, "08:00 tomorrow", else a moment.
enum DateText {
    static func moment(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func ahead(_ date: Date) -> String {
        PauseState.endText(
            date, now: Date(), calendar: .current,
            time: { time in PauseState.timeOfDay(time) },
            dateAndTime: moment
        )
    }
}
