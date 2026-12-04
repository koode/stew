import Foundation

/// What the menu bar popover lists besides the panel's own requests: the open needs
/// items, and the missed requests that can still be answered. The full history, with the
/// missed requests that can no longer be answered, is in History.
public struct MenuBarPopoverContent: Equatable, Sendable {
    public var needs: [NeedsItem]
    /// Missed requests that can still be answered late, newest first, less those the panel
    /// shows again.
    public var missed: [HistoryEntry]
    /// How many requests History's Missed filter lists, less those the panel shows again:
    /// the answerable ones above and those that can no longer be answered.
    public var missedInHistory: Int

    /// The most missed requests the popover lists; History has the rest.
    public static let missedShown = 4

    /// `inPanel` are missed requests the panel shows again to answer late: they are
    /// listed with the panel's requests, not twice.
    public init(state: MenuBarState, entries: [HistoryEntry], mailbox: LateMailbox, inPanel: Set<UUID> = [], now: Date = Date()) {
        needs = state.openNeeds
        let allMissed = History.filtered(entries, missedOnly: true).filter { !inPanel.contains($0.id) }
        missed = allMissed.filter { mailbox.waiting($0.id, now: now) != nil }
        missedInHistory = allMissed.count
    }

    /// The missed requests the popover lists.
    public var shownMissed: [HistoryEntry] { Array(missed.prefix(Self.missedShown)) }

    /// The ids of `shownMissed`: opening the popover marks these seen, and only these.
    public var shownMissedIDs: Set<UUID> { Set(shownMissed.map(\.id)) }

    /// How many more missed requests History has than the popover lists.
    public var moreMissed: Int { max(0, missedInHistory - shownMissed.count) }
}
