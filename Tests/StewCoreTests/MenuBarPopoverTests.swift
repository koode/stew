import Foundation
import Testing
@testable import StewCore

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func entry(_ outcome: HistoryEntry.Outcome, minutes: Double) -> HistoryEntry {
    HistoryEntry(
        received: start, ended: start.addingTimeInterval(minutes * 60), session: "s", cwd: nil, kind: "permission",
        summary: "\(outcome.rawValue) \(Int(minutes))", command: nil, detail: nil, outcome: outcome
    )
}

private func waiting(_ entries: [HistoryEntry]) -> LateMailbox {
    let request = StewRequest(session: SessionInfo(name: "s", id: "session-1"), prompt: .permission(PermissionRequest(action: "Push", reason: "Release")))
    return LateMailbox(waiting: entries.map { LateRequest(entryID: $0.id, request: request, missed: $0.ended) })
}

@Suite struct MenuBarPopoverContentTests {
    private let needs = [NeedsItem(id: "n1", created: start, session: SessionInfo(name: "s"), needs: NeedsRequest(title: "Log in"))]
    private let timedOut = entry(.timedOut, minutes: 2)
    private let later = entry(.later, minutes: 3)
    private let finished = [entry(.approved, minutes: 1), entry(.denied, minutes: 4)]
    private var now: Date { start.addingTimeInterval(10 * 60) }

    @Test func listsNeedsAndTheMissedRequestsThatCanStillBeAnswered() {
        let content = MenuBarPopoverContent(
            state: MenuBarState(openNeeds: needs), entries: finished + [timedOut, later], mailbox: waiting([timedOut, later]), now: now
        )
        #expect(content.needs.map(\.id) == ["n1"])
        #expect(content.missed.map(\.summary) == ["later 3", "timedOut 2"])
    }

    @Test func leavesOutMissedRequestsAnsweredLate() {
        var answered = timedOut
        answered.late = LateOutcome(answered: now, outcome: .approved, message: "Approved")
        let content = MenuBarPopoverContent(state: MenuBarState(), entries: [answered, later], mailbox: waiting([answered, later]), now: now)
        #expect(content.missed.map(\.id) == [later.id])
    }

    @Test func leavesAMissedRequestThatCanNoLongerBeAnsweredToHistory() {
        let content = MenuBarPopoverContent(
            state: MenuBarState(), entries: [timedOut, later], mailbox: waiting([timedOut, later]), now: start.addingTimeInterval(LateMailbox.lifetime + 3600)
        )
        #expect(content.missed.isEmpty)
        #expect(content.missedInHistory == 2)
        #expect(content.moreMissed == 2)
    }

    @Test func linksToTheRestOfHistorysMissedFilter() {
        var answered = entry(.timedOut, minutes: 5)
        answered.late = LateOutcome(answered: now, outcome: .approved, message: "Approved")
        let missed = (1...6).map { entry(.timedOut, minutes: Double($0) + 10) }
        let entries = finished + [timedOut, later, answered] + missed
        // Only two can still be answered: the popover lists those, and the link to History
        // counts the rest of History's Missed filter.
        let content = MenuBarPopoverContent(state: MenuBarState(), entries: entries, mailbox: waiting(Array(missed.prefix(2))), now: now)
        let filter = History.filtered(entries, missedOnly: true)
        #expect(Set(content.missed.map(\.id)) == Set(missed.prefix(2).map(\.id)))
        #expect(content.missedInHistory == filter.count)
        #expect(filter.count == 8)
        #expect(content.shownMissed.count + content.moreMissed == filter.count)
    }

    @Test func marksOnlyTheMissedRequestsItLists() {
        let missed = (1...6).map { entry(.timedOut, minutes: Double($0)) }
        let content = MenuBarPopoverContent(state: MenuBarState(), entries: missed, mailbox: waiting(missed), now: now)
        #expect(content.shownMissedIDs == Set(missed.suffix(4).map(\.id)))
        var state = DaemonState(historySeenAt: start.addingTimeInterval(-60))
        #expect(state.unseenMissedIDs(missed).count == 6)
        let newlySeen = state.missedSeen(content.shownMissedIDs, in: missed)
        #expect(newlySeen == content.shownMissedIDs)
        // The two older ones the popover left for History stay unseen.
        #expect(state.unseenMissedIDs(missed) == Set(missed.prefix(2).map(\.id)))
        // Listing them again finds nothing new.
        #expect(state.missedSeen(content.shownMissedIDs, in: missed).isEmpty)
    }

    @Test func leavesOutAMissedRequestThePanelShowsAgain() {
        let content = MenuBarPopoverContent(
            state: MenuBarState(), entries: [timedOut, later], mailbox: waiting([timedOut, later]), inPanel: [timedOut.id], now: now
        )
        #expect(content.missed.map(\.id) == [later.id])
    }

    @Test func showsTheNewestMissedAndCountsTheRest() {
        let missed = (1...6).map { entry(.timedOut, minutes: Double($0)) }
        let content = MenuBarPopoverContent(state: MenuBarState(), entries: missed, mailbox: waiting(missed), now: now)
        #expect(content.shownMissed.map(\.summary) == ["timedOut 6", "timedOut 5", "timedOut 4", "timedOut 3"])
        #expect(content.moreMissed == 2)
    }
}
