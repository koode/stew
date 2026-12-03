import Foundation

/// What the menu bar popover lists besides the panel's own requests: the open needs
/// items, and the missed requests that still wait for an answer. The full history is
/// in History.
public struct MenuBarPopoverContent: Equatable, Sendable {
    public var needs: [NeedsItem]
    /// Missed requests, newest first: those that can still be answered late, and those
    /// the user has not seen yet.
    public var missed: [HistoryEntry]
    /// The missed requests that can still be answered late.
    public var answerable: Set<UUID>

    /// The most missed requests the popover lists; History has the rest.
    public static let missedShown = 4

    /// `inPanel` are missed requests the panel shows again to answer late: they are
    /// listed with the panel's requests, not twice.
    public init(state: MenuBarState, entries: [HistoryEntry], mailbox: LateMailbox, unseen: Set<UUID> = [], inPanel: Set<UUID> = [], now: Date = Date()) {
        needs = state.openNeeds
        let open = entries.filter { $0.answerableLater && $0.late == nil && !inPanel.contains($0.id) }
        answerable = Set(open.filter { mailbox.waiting($0.id, now: now) != nil }.map(\.id))
        missed = open.filter { [answerable] entry in answerable.contains(entry.id) || unseen.contains(entry.id) }
            .sorted { $0.ended > $1.ended }
    }

    /// The missed requests the popover lists.
    public var shownMissed: [HistoryEntry] { Array(missed.prefix(Self.missedShown)) }

    /// How many more missed requests History has.
    public var moreMissed: Int { max(0, missed.count - Self.missedShown) }
}
