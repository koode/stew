import Foundation

/// What the menu bar popover lists besides the panel's own requests: the open needs
/// items, and the missed requests not answered since. The full history is in History.
public struct MenuBarPopoverContent: Equatable, Sendable {
    public var needs: [NeedsItem]
    /// Missed requests, newest first: the same set as History's Missed filter (see
    /// `HistoryEntry.stillMissed`), less those the panel shows again.
    public var missed: [HistoryEntry]
    /// The missed requests that can still be answered late.
    public var answerable: Set<UUID>

    /// The most missed requests the popover lists; History has the rest.
    public static let missedShown = 4

    /// `inPanel` are missed requests the panel shows again to answer late: they are
    /// listed with the panel's requests, not twice.
    public init(state: MenuBarState, entries: [HistoryEntry], mailbox: LateMailbox, inPanel: Set<UUID> = [], now: Date = Date()) {
        needs = state.openNeeds
        missed = History.filtered(entries, missedOnly: true).filter { !inPanel.contains($0.id) }
        answerable = Set(missed.filter { mailbox.waiting($0.id, now: now) != nil }.map(\.id))
    }

    /// The missed requests the popover lists.
    public var shownMissed: [HistoryEntry] { Array(missed.prefix(Self.missedShown)) }

    /// The ids of `shownMissed`: opening the popover marks these seen, and only these.
    public var shownMissedIDs: Set<UUID> { Set(shownMissed.map(\.id)) }

    /// How many more missed requests History has.
    public var moreMissed: Int { max(0, missed.count - Self.missedShown) }
}
