import AppKit
import SwiftUI
import StewCore

/// The menu bar popover for `stew snapshot`, drawn offscreen like the menu: requests in
/// the panel with their clocks, open needs items and missed requests, in each state of
/// the pause and of an update, empty, and too many to fit.
enum PopoverSnapshot {
    private struct Scenario {
        let name: String
        var state = MenuBarState()
        /// Requests in the panel, front first.
        var panel: [Item] = []
        var entries: [HistoryEntry] = []
        var unseen: Set<UUID> = []
        /// Changes the requests once the panel shows them, as showing starts their clocks.
        var shown: ([Item]) -> Void = { _ in }
    }

    static func render(to directory: String, write: (AnyView, Bool, String) -> Void) {
        let sample = HistorySample.make()
        let needs = [
            NeedsItem(id: "3f9a1c2e", created: Date(), session: SessionInfo(name: "release", cwd: "~/code/web-app"), needs: NeedsRequest(title: "Log in to npm so I can publish 2.4.0")),
            NeedsItem(id: "7b2d4e9f", created: Date(), session: SessionInfo(name: "mobile-app", cwd: "~/code/mobile-app"), needs: NeedsRequest(title: "Approve the build in App Store Connect")),
        ]
        // The unseen missed request from yesterday can no longer be answered: it gets View.
        let unseen = sample.unseen.union([HistorySample.ids[.blockedMissed]!])
        let paused = MenuBarState(missedCount: 2, pause: .until(Date().addingTimeInterval(42 * 60)))
        let scenarios = [
            Scenario(name: "menubar-popover", state: MenuBarState(openNeeds: Array(needs.prefix(1)), missedCount: 2), panel: waitingItems(), entries: sample.entries, unseen: sample.unseen),
            Scenario(name: "menubar-popover-waiting", panel: waitingItems()),
            Scenario(name: "menubar-popover-clock-paused", panel: waitingItems(), shown: { items in pause(items[0]) }),
            Scenario(name: "menubar-popover-viewing", panel: waitingItems(), shown: { items in
                items[0].viewing = ViewingPause(phoneName: "Abby's iPhone", pairingId: "pair", started: Date())
            }),
            Scenario(name: "menubar-popover-missed", state: MenuBarState(openNeeds: needs, missedCount: 3), entries: sample.entries, unseen: unseen),
            Scenario(name: "menubar-popover-paused", state: paused, entries: sample.entries, unseen: sample.unseen),
            Scenario(name: "menubar-popover-pausing", state: MenuBarState(pause: .startsAt(Date().addingTimeInterval(45)))),
            Scenario(name: "menubar-popover-until-back", state: MenuBarState(pause: .untilBack), entries: sample.entries),
            Scenario(name: "menubar-popover-update", state: MenuBarState(update: .ready("0.2.0"))),
            Scenario(name: "menubar-popover-too-old", state: MenuBarState(relayNeedsVersion: "0.4.0"), panel: waitingItems()),
            Scenario(name: "menubar-popover-too-old-update", state: MenuBarState(update: .available("0.4.0"), relayNeedsVersion: "0.4.0"), panel: waitingItems()),
            Scenario(name: "menubar-popover-update-available", state: MenuBarState(openNeeds: Array(needs.prefix(1)), update: .available("0.2.0")), entries: sample.entries),
            Scenario(name: "menubar-popover-update-homebrew", state: MenuBarState(update: .homebrew("0.2.0"))),
            Scenario(name: "menubar-popover-update-manual", state: MenuBarState(update: .manual("0.2.0"))),
            Scenario(name: "menubar-popover-empty"),
            Scenario(name: "menubar-popover-many", state: MenuBarState(openNeeds: needs, missedCount: 7), panel: manyItems(), entries: manyMissed(), unseen: []),
        ]
        for scenario in scenarios {
            for dark in [false, true] {
                let coordinator = Coordinator()
                for item in scenario.panel { coordinator.show(item) }
                scenario.shown(scenario.panel)
                let model = MenuBarPopoverModel()
                model.showSample(state: scenario.state, entries: scenario.entries, mailbox: mailbox(for: scenario.entries, sample: sample.mailbox), unseen: scenario.unseen, coordinator: coordinator)
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                let view = MenuBarPopoverView(model: model)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Palette.strongHairline, lineWidth: 0.5))
                let path = "\(directory)/\(scenario.name)-\(dark ? "dark" : "light").png"
                write(AnyView(view), dark, path)
                print(path)
            }
        }
    }

    /// The sample mailbox, or for made-up missed requests one in which each still waits.
    private static func mailbox(for entries: [HistoryEntry], sample: LateMailbox) -> LateMailbox {
        guard entries.contains(where: { entry in sample.waiting.contains { $0.entryID == entry.id } }) || entries.isEmpty else {
            var mailbox = LateMailbox()
            for entry in entries {
                if let request = entry.request { mailbox.addWaiting(request, entryID: entry.id, now: entry.ended) }
            }
            return mailbox
        }
        return sample
    }

    private static let webApp = SessionInfo(name: "refactor auth middleware", id: "5b0e3c71-2f4d-4c1a-9e0b-7d6f1a2b3c4d", cwd: "~/code/web-app")
    private static let mobileApp = SessionInfo(name: "mobile-app", id: "9c1d2e77-8a6b-4f3e-b2d1-0c9e8f7a6b5d", cwd: "~/code/mobile-app")

    /// A permission request at the front of the panel with 42 of its 60 seconds left,
    /// and a question waiting behind it.
    private static func waitingItems() -> [Item] {
        let front = Item(request: StewRequest(session: webApp, prompt: .permission(PermissionRequest(
            action: "Delete two merged remote branches and the old v2.0 tag",
            command: "git push origin --delete feature/login release/2.1 && git tag -d v2.0",
            reason: "Both branches are merged into main."
        ))), connection: nil)
        running(front, remaining: 42, of: 60)
        let question = Item(request: StewRequest(session: mobileApp, prompt: .question(QuestionSet(questions: [
            Question(question: "Which database should the sync service use?", header: "Database", options: [
                QuestionOption(label: "Postgres", description: "Relational"),
                QuestionOption(label: "SQLite", description: "Embedded"),
            ]),
        ]))), connection: nil)
        return [front, question]
    }

    /// The clock paused with 42 seconds left, as while a note is typed.
    private static func pause(_ item: Item) {
        item.deadline = nil
        item.pausedRemaining = 42
    }

    /// More requests than fit, with long titles and session names, and the front one in
    /// its last seconds.
    private static func manyItems() -> [Item] {
        let longSession = SessionInfo(name: "migrate the billing service from the legacy invoices table to the new ledger", id: "1", cwd: "~/code/billing")
        let front = Item(request: StewRequest(session: longSession, prompt: .permission(PermissionRequest(
            action: "Drop the legacy invoices table after copying every row into the new ledger table and checking the totals match",
            command: "psql -c 'DROP TABLE invoices_legacy'",
            reason: "The ledger has every row now."
        ))), connection: nil)
        running(front, remaining: 9, of: 60)
        let secret = Item(request: StewRequest(session: webApp, prompt: .input(InputRequest(question: "Paste the Stripe test key", secret: true))), connection: nil)
        let typed = Item(request: StewRequest(session: mobileApp, prompt: .input(InputRequest(question: "What should the new bundle identifier be?"))), connection: nil)
        let blocked = Item(request: StewRequest(session: webApp, prompt: .permission(PermissionRequest(
            action: "Force-push the rebased main branch", command: "git push --force origin main", reason: "The rebase rewrote main.",
            blocked: BlockedCall(toolName: "Bash", category: "Destructive or Unwanted Actions", reason: "", hardDeny: false, projectRoot: "/Users/abby/code/web-app", suggestions: [])
        ))), connection: nil)
        let behind = waitingItems()
        // Only the front request's clock runs.
        behind.forEach { $0.deadline = nil }
        return [front, blocked, secret, typed] + behind
    }

    private static func manyMissed() -> [HistoryEntry] {
        let titles = [
            "Run the full end-to-end suite against the staging database before the release branch is cut",
            "Install zod 4 for the api package", "Which port should the preview server use?",
            "Delete the build folder", "Push the v2.5.0 tag", "Rotate the staging API key", "Rename the payments module",
        ]
        return titles.enumerated().map { index, title in
            let request = StewRequest(session: index == 0 ? SessionInfo(name: "release candidate checks for the spring launch", id: "2") : webApp, prompt: .permission(PermissionRequest(action: title, reason: "")))
            return HistoryEntry.record(
                request, received: Date().addingTimeInterval(Double(-index * 600 - 120)), response: StewResponse(status: .timeout),
                ended: Date().addingTimeInterval(Double(-index * 600 - 60))
            )
        }
    }

    private static func running(_ item: Item, remaining: TimeInterval, of total: TimeInterval) {
        item.timeLimit = total
        item.grantedSeconds = total
        item.deadline = Date().addingTimeInterval(remaining)
    }
}

/// Sample history for `stew snapshot`: one of each kind of request and ending, built
/// the way the daemon records them.
enum HistorySample {
    struct Sample {
        let entries: [HistoryEntry]
        let mailbox: LateMailbox
        let unseen: Set<UUID>
    }

    /// Named entries, so each can be shown selected.
    enum Pick: String, CaseIterable {
        case blockedLate = "blocked-late"
        case secretLater = "secret-later"
        case question
        case secretEntered = "secret-entered"
        case approved
        case needs
        case lateApproved = "late-approved"
        case blockedMissed = "blocked-missed"
    }

    static let ids: [Pick: UUID] = Dictionary(uniqueKeysWithValues: Pick.allCases.map { ($0, UUID()) })

    private static let webApp = SessionInfo(name: "refactor auth middleware", id: "5b0e3c71-2f4d-4c1a-9e0b-7d6f1a2b3c4d", cwd: "~/code/web-app")
    private static let mobileApp = SessionInfo(name: "mobile-app", id: "9c1d2e77-8a6b-4f3e-b2d1-0c9e8f7a6b5d", cwd: "~/code/mobile-app")
    private static let release = SessionInfo(name: "release", id: "1e2d3c4b-5a69-4788-9a0b-c1d2e3f4a5b6", cwd: "~/code/web-app")

    /// An answered question whose request had images; with `gone`, their files are no
    /// longer kept.
    static func withImages(gone: Bool, now: Date = Date()) -> HistoryEntry {
        let images = gone
            ? [SnapshotImages.missing(), SnapshotImages.missing(width: 1000, height: 1000)]
            : [SnapshotImages.image(.checkout), SnapshotImages.image(.dashboard)]
        let request = StewRequest(session: webApp, prompt: .question(QuestionSet(questions: [
            Question(question: "Which checkout page should ship?", header: "Checkout", options: [
                QuestionOption(label: "The new one", description: "One page, totals on the right"),
                QuestionOption(label: "The current one", description: "Three steps"),
            ]),
        ])), images: images)
        return HistoryEntry.record(
            request, received: now.addingTimeInterval(-4 * 60), response: StewResponse(status: .answered, answers: ["Which checkout page should ship?": "The new one"]),
            ended: now.addingTimeInterval(-3 * 60), answeredOn: "Studio"
        )
    }

    static func make(now: Date = Date()) -> Sample {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func record(_ pick: Pick?, _ request: StewRequest, asked: Double, ended: Double, _ response: StewResponse?, on device: String? = "Studio") -> HistoryEntry {
            HistoryEntry.record(request, received: ago(asked), response: response, ended: ago(ended), id: pick.flatMap { ids[$0] } ?? UUID(), answeredOn: device)
        }
        let blockedPush = BlockedCall(
            toolName: "Bash", category: "Destructive or Unwanted Actions", reason: "[Destructive or Unwanted Actions]",
            hardDeny: false, projectRoot: "/Users/abby/code/web-app", suggestions: CommandText.ruleSuggestions(for: "git push --force origin main")
        )
        let forcePush = StewRequest(session: webApp, prompt: .permission(PermissionRequest(
            action: "Force-push the rebased main branch",
            command: "git push --force origin main",
            reason: "The rebase rewrote three commits on main, so a normal push is rejected. Force-pushing replaces the remote history with the rebased one.",
            blocked: blockedPush
        )))
        let timeoutNote = "The user did not respond in time."
        let otp = StewRequest(session: release, prompt: .input(InputRequest(
            question: "What is the npm one-time password?", why: "npm publish asks for it, and it changes every 30 seconds.",
            placeholder: "6 digits", pattern: "^[0-9]{6}$", format: "6 digits", secret: true
        )))
        let database = StewRequest(session: mobileApp, prompt: .question(QuestionSet(questions: [
            Question(question: "Which database should the sync service use?", header: "Database", options: [
                QuestionOption(label: "Postgres", description: "Relational, already runs the main API"),
                QuestionOption(label: "SQLite", description: "Embedded, one file per device"),
                QuestionOption(label: "DynamoDB", description: "Managed key-value store"),
            ]),
        ])))
        let token = StewRequest(session: release, prompt: .input(InputRequest(
            question: "Paste the App Store Connect API key ID", why: "The upload step signs its requests with it.", secret: true
        )))
        let migrate = StewRequest(session: webApp, prompt: .permission(PermissionRequest(
            action: "Run the database migrations", command: "pnpm db:migrate", reason: "The new session table needs them."
        )))
        let npmLogin = NeedsItem(
            id: "3f9a1c2e", created: ago(200), session: release,
            needs: NeedsRequest(
                title: "Log in to npm so I can publish 2.4.0", why: "The publish step failed with E401.",
                steps: ["Run the command below in a terminal", "Finish the login in the browser"],
                commands: [NeedsCommand(command: "npm login")],
                links: [NeedsLink(label: "npm access tokens", url: "https://www.npmjs.com/settings/tokens")]
            )
        )
        let cleanBuild = StewRequest(session: mobileApp, prompt: .permission(PermissionRequest(
            action: "Delete the build folder", command: "rm -rf build", reason: "A stale build breaks the preview."
        )))
        let tagRelease = StewRequest(session: release, prompt: .permission(PermissionRequest(
            action: "Push the v2.4.0 tag", command: "git push origin v2.4.0", reason: "The release workflow starts from the tag."
        )))
        let blockedDelete = BlockedCall(
            toolName: "Bash", category: "Destructive or Unwanted Actions", reason: "[Destructive or Unwanted Actions]",
            hardDeny: false, projectRoot: "/Users/abby/code/web-app", suggestions: CommandText.ruleSuggestions(for: "git push origin --delete release/2.1")
        )
        let deleteBranch = StewRequest(session: webApp, prompt: .permission(PermissionRequest(
            action: "Delete the release/2.1 branch on origin",
            command: "git push origin --delete release/2.1",
            reason: "The 2.1 line is no longer supported and the branch clutters the list.",
            blocked: blockedDelete
        )))
        let simulator = StewRequest(session: mobileApp, prompt: .notify(NotifyRequest(title: "Simulator tests passed", body: "312 tests in 41 s.", level: .success)), wait: false)

        var lateApproved = record(.lateApproved, tagRelease, asked: 52, ended: 50, StewResponse(status: .timeout, note: timeoutNote))
        lateApproved.recordLate(
            StewResponse(status: .approved), message: "The user approved your request to push the v2.4.0 tag after it timed out.",
            at: ago(31), on: "Sam's iPhone"
        )
        let entries = [
            record(.blockedLate, forcePush, asked: 14, ended: 9, StewResponse(
                status: .timeout, note: timeoutNote,
                risk: RiskAssessment(verdict: .softDeny, risk: .high, rule: nil, summary: "Replaces main on origin.", severity: .high, reversibility: "Rewrites history others have pulled; they must reset to recover.")
            )),
            record(.secretLater, otp, asked: 30, ended: 29, StewResponse(status: .later, note: StewResponse.laterNote)),
            record(.question, database, asked: 35, ended: 34, StewResponse(status: .answered, answers: ["Which database should the sync service use?": "Postgres"])),
            record(.secretEntered, token, asked: 41, ended: 40, StewResponse(status: .answered, text: "not kept"), on: "Sam's iPhone"),
            lateApproved,
            record(.approved, migrate, asked: 75, ended: 73, StewResponse(
                status: .approved,
                risk: RiskAssessment(verdict: .allow, risk: .medium, rule: nil, summary: "Changes the schema.", severity: .medium, reversibility: "Can be undone with the down migration.")
            )),
            record(nil, cleanBuild, asked: 130, ended: 129, StewResponse(
                status: .denied, note: "Use make clean instead.",
                risk: RiskAssessment(verdict: .allow, risk: .low, rule: nil, summary: "Deletes build output.", severity: .low, reversibility: "The next build recreates the folder.")
            )),
            HistoryEntry.record(npmLogin, outcome: .done, note: nil, ended: ago(180), id: ids[.needs]!, answeredOn: "Studio"),
            record(nil, simulator, asked: 320, ended: 319, StewResponse(status: .dismissed)),
            record(.blockedMissed, deleteBranch, asked: 26 * 60 + 2, ended: 26 * 60, StewResponse(status: .timeout, note: timeoutNote)),
        ]
        var mailbox = LateMailbox()
        mailbox.addWaiting(forcePush, entryID: ids[.blockedLate]!, now: ago(9))
        mailbox.addWaiting(otp, entryID: ids[.secretLater]!, now: ago(29))
        return Sample(entries: entries, mailbox: mailbox, unseen: [ids[.blockedLate]!, ids[.secretLater]!])
    }
}
