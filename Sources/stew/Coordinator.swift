import AppKit
import Foundation
import StewCore
import StewLink

/// Why stew's risk check gave a blocked call no rating: the panel then says "Unknown risk".
enum Unrated: Equatable {
    case off
    case failed(String)
}

enum RiskState: Equatable {
    case off
    case checking
    case done(RiskAssessment)
    case failed(String)
    /// Claude Code's auto mode already blocked the call; this is its real verdict.
    case blocked(BlockedCall)

    var assessment: RiskAssessment? {
        if case .done(let assessment) = self { return assessment }
        return nil
    }

    /// The part of the command the risk check found risky, for a checked or a blocked call.
    var riskyPart: String? {
        switch self {
        case .done(let assessment): assessment.riskyPart
        case .blocked(let blocked): blocked.explanation?.riskyPart
        case .off, .checking, .failed: nil
        }
    }
}

/// One request on screen or waiting for its turn.
final class Item: ObservableObject, Identifiable {
    let id = UUID()
    let request: StewRequest
    var connection: Connection?
    let received = Date()
    /// Seconds the user gets once the item is at the front of the panel. Nil: no limit.
    var timeLimit: Double?
    /// The limit plus every extension, for the note Claude gets on timeout.
    var grantedSeconds: Double = 0
    /// Running clock. Nil while waiting behind another request or while paused. While it
    /// waits, `timer` fires at the caller's hard limit instead.
    @Published var deadline: Date?
    /// stew's own risk check of a blocked call is still running.
    @Published var explaining = false
    /// Why a blocked call has no rating from stew's risk check, once it is known.
    @Published var unrated: Unrated?
    /// The running check uses stew's default rules, not Claude Code's auto mode rules.
    @Published var checkUsesDefaultRules = false
    /// Time left, kept while the clock is paused for typing a note or picking a grant.
    @Published var pausedRemaining: TimeInterval?
    /// Ends the item: its clock or hard limit, or the end of a cleared needs item's hold.
    var timer: DispatchWorkItem?
    /// How long it has been at the front of the panel.
    var screenTime = ScreenTime()
    /// A needs item its session cleared while it was on screen: how it ended. It stays,
    /// closed, until it has shown long enough to read; see `NeedsHold`.
    @Published var closedEntry: HistoryEntry?
    /// How many times this notification came while it waited; see `NotifyRepeats`.
    @Published var repeats = 1
    /// Open on a paired phone: the clock pauses while the user reads it there.
    @Published var viewing: ViewingPause?
    /// Fires when the viewing pause ends, to resume the clock or time out at the cap.
    var viewingTimer: DispatchWorkItem?

    /// The caller's hard ceiling, such as Claude Code's hook timeout.
    var latestDeadline: Date? { request.maxWait.map { received.addingTimeInterval($0) } }

    func capped(_ date: Date) -> Date {
        latestDeadline.map { min(date, $0) } ?? date
    }
    @Published var flow: QuestionFlow?
    /// Why Submit did not send the answers: the question that still needs one. Cleared by
    /// the next choice or move.
    @Published var questionNotice: String?
    @Published var risk: RiskState = .off
    /// `.stew` for stew's own notice, such as the return summary or a new version: kept
    /// out of the history and off the phone.
    var source: ItemSource = .caller
    /// For a copy from a paired Mac (`source == .peer`): that Mac's name.
    var peer: String?
    /// For a copy from a paired Mac: that Mac's id of the request.
    var peerLinkID: String?
    /// For a copy from a paired Mac: the extra confirmation that Mac asks for, once its
    /// risk check rated the request.
    var peerConfirmation: PhoneConfirmation?
    /// For a copy from a paired Mac: that Mac wants to hear when the copy reaches or leaves
    /// the front of this panel, to count its time here while nobody is at it.
    var peerCountsFront = false
    /// For a copy from a paired Mac: what that Mac last heard about it being at the front
    /// here. Nil before the first report.
    var reportedFront: Bool?
    /// For a copy from a paired Mac: when it goes at the latest without word from that
    /// Mac; see `PeerCopy.latestEnd`.
    var peerLatestEnd: Date?
    /// For a copy from a paired Mac: how its images do that are not on this Mac.
    @Published var remoteImages: RemoteImages?
    /// For a copy from a paired Mac: History has it now, so its images stay.
    var keepsImages = false
    /// On the Mac that asked: where each paired Mac last said its copy is, by pairing,
    /// true at the front of its panel. See `Unmanned.clockCounts`.
    var peerFront: [String: Bool] = [:]
    /// Option under the mouse, so its preview shows.
    @Published var hoveredOption: Int?
    /// For a needs item: its id in needs.json.
    var needsID: String?
    /// For the setup window's sample request: told the answer, as no caller waits for it.
    var onAnswer: ((StewResponse) -> Void)?
    /// A request that timed out, shown again from the history: the answer goes to the
    /// session as a late answer instead of to a waiting caller.
    var lateEntryID: UUID?

    /// What the user typed into an input, starting with its default.
    @Published var inputText = ""
    /// The user started answering this request on the Mac: typed an answer, a note or a
    /// value, moved between or picked its options, or answered one of its questions.
    /// From then on its clock is stopped (only the caller's hard limit, `maxWait`, still
    /// applies), it keeps the front of the panel, and it is never sent to a phone:
    /// someone is at the Mac, answering it.
    @Published var engaged = false

    var isNeeds: Bool {
        if case .needs = request.prompt { return true }
        return false
    }

    var input: InputRequest? {
        if case .input(let input) = request.prompt { return input }
        return nil
    }

    init(request: StewRequest, connection: Connection?) {
        self.request = request
        self.connection = connection
        if case .question(let set) = request.prompt {
            flow = QuestionFlow(questions: set.questions)
        }
        if case .input(let input) = request.prompt {
            inputText = input.defaultText ?? ""
        }
    }

    var isHardDeny: Bool {
        if case .blocked(let blocked) = risk { return blocked.hardDeny }
        return risk.assessment?.verdict == .hardDeny
    }

    var blocked: BlockedCall? {
        if case .permission(let permission) = request.prompt { return permission.blocked }
        return nil
    }

    /// The request with the explanation of a blocked call, which comes after the request.
    var requestWithExplanation: StewRequest {
        guard case .blocked(let blocked) = risk, blocked.explanation != nil,
              case .permission(var permission) = request.prompt else { return request }
        var copy = request
        permission.blocked = blocked
        copy.prompt = .permission(permission)
        return copy
    }
}

/// What a hotkey or click does on the current panel.
enum PanelAction: Equatable {
    case action(HotkeyAction)
    case option(Int)
    /// In grant mode: keep the chosen scope for good instead of an hour.
    case grantAlways
}

/// History's preview of a finished request, drawn with the panel's views.
enum HistoryPreviewMode: Equatable {
    /// Timed out, or a secret set aside for later, and still answerable: the panel's
    /// buttons answer it late. No clock; the header says when it ended, such as
    /// "Timed out Nov 14 at 11:22".
    case late(ended: String)
    /// Ended for good: the panel's content without its buttons.
    case ended

    /// Closing, more time and "later" belong to a waiting caller; a preview has none.
    /// An ended request only pages through its questions and opens its images.
    func allows(_ action: HotkeyAction) -> Bool {
        switch self {
        case .late: ![.dismiss, .dismissAll, .extend, .enterLater, .enterSoon].contains(action)
        case .ended: [.next, .previous, .openImage].contains(action)
        }
    }
}

final class Coordinator: ObservableObject {
    @Published private(set) var items: [Item] = []
    @Published private(set) var textMode = false
    /// The "Allow more…" view of a blocked call, with the scope picked in it.
    @Published private(set) var grantMode = false
    @Published private(set) var grantSelection = 0
    @Published var draft = "" {
        didSet {
            if !draft.isEmpty, draft != oldValue, let current { engage(current) }
        }
    }
    @Published private(set) var keymap: Keymap
    @Published private(set) var configError: String?
    @Published private(set) var hotkeyFailures: [Shortcut] = []
    private(set) var config: StewConfig
    /// Snapshots: the panel look to render, whatever the config file says.
    var lookOverride: String?
    var panelLook: String { lookOverride ?? config.panelLook }
    /// Told about every answer before its item leaves, so paired phones learn the outcome.
    var onRespond: ((Item, StewResponse) -> Void)?
    /// The paired phone answering this item right now, by name, so the history says
    /// where it was answered. Nil: the user answered on the Mac.
    var answeringPhone: ((Item) -> String?)?
    /// The Mac as the history names it when the user answered here.
    static let macName = Host.current().localizedName ?? "Mac"
    /// Set on History's preview of a request: what it may do, and where its answers go.
    var historyPreview: HistoryPreviewMode?
    /// True while History's preview has the keyboard: the panel's keys then answer the
    /// preview, so the floating panel lets go of them, and a key never answers a request
    /// the user is not looking at.
    var panelKeysSuspended = false {
        didSet { if panelKeysSuspended != oldValue { onChange?() } }
    }
    /// The previews that have the keyboard, such as History's.
    private var previewKeyOwners: Set<String> = []

    /// A preview, named by `owner`, takes the panel's keys or lets go of them. The
    /// floating panel gets them back once no preview has them.
    func previewKeys(taken: Bool, by owner: String) {
        if taken { previewKeyOwners.insert(owner) } else { previewKeyOwners.remove(owner) }
        panelKeysSuspended = !previewKeyOwners.isEmpty
    }
    /// False in History's preview of an ended request: its buttons give way to the outcome.
    var showsButtons: Bool { historyPreview != .ended }
    /// History's preview: a late answer goes to the daemon's coordinator, which stores it
    /// and keeps a secret in memory. Returns false when it is too late.
    var onPreviewAnswer: ((UUID, StewResponse) -> Bool)?
    /// Gets controls this class does not know; a non-nil reply answers the caller.
    var onControl: ((String) -> String?)?
    /// The user started answering a paired Mac's request here, so that Mac pauses its clock.
    var onPeerEngaged: ((Item) -> Void)?
    /// A paired Mac's request reached the front of this panel (true) or left it, for that
    /// Mac to count its time here while nobody is at it.
    var onPeerFront: ((Item, Bool) -> Void)?
    /// More time (`.moreTime`) or "Give me 5 min" (`.enterSoon`) on a paired Mac's
    /// request: that Mac's clock decides, so it goes there.
    var onPeerExtend: ((Item, LinkChoice) -> Void)?
    /// The pairings of paired Macs whose relay link is up now.
    var connectedPeerMacs: () -> Set<String> = { [] }
    /// How many Macs are paired, for "Nobody at this Mac" in the menu and `stew away`.
    var pairedMacCount: () -> Int = { 0 }
    /// True while nobody is at this Mac; see `Unmanned`. Sampled every few seconds.
    private(set) var unmanned = false
    private var presenceCheck: Timer?
    /// The headless test daemon's stand-in for a paired Mac that reports its front.
    private var testPeerConnected = false
    /// Told when a needs item ends for good, with how it ended, so paired phones learn it.
    var onNeedsFinished: ((NeedsItem, HistoryEntry.Outcome) -> Void)?
    private var configModified: Date?
    var onChange: (() -> Void)?
    var onStop: (() -> Void)?
    var onOpenSettings: ((SettingsTab) -> Void)?
    /// Opens the setup window, brought to the front and given the keyboard.
    var onOpenSetup: (() -> Void)?
    /// Shows confetti where the panel is. Called just before an approved request leaves it.
    var onCelebrate: (() -> Void)?
    /// How many approvals asked for confetti, for the end-to-end tests.
    private(set) var celebrations = 0
    /// Called after every change while no request is open, so a waiting update can install.
    var onIdle: (() -> Void)?
    /// Where finished requests are recorded. Nil when rendering snapshots.
    var history: HistoryStore?
    /// Where the daemon keeps its copies of request images.
    var imageStore = RequestImageStore(directory: Paths.images)
    /// Shows a request's images in Quick Look, from the one at `index`; the owner is the
    /// panel's request, nil from History.
    var onOpenImages: (_ pages: [ImageViewer.Page], _ index: Int, _ owner: UUID?, _ takesKeyboard: Bool) -> Void = {
        ImageViewer.shared.toggle($0, at: $1, owner: $2, takesKeyboard: $3)
    }
    /// Opens History on its requests; true shows only missed requests. The
    /// id selects that request.
    var onOpenHistory: ((Bool, UUID?) -> Void)?
    /// Called after a late answer is stored or a missed request dismissed, so History and
    /// the popover show it.
    var onLateAnswer: (() -> Void)?
    /// A timed-out request stopped waiting for a late answer: answered late (the status of
    /// the answer, and the phone it came from, if any) or dismissed from the missed
    /// requests. The phones that still offer it learn this way.
    var onLateClosed: ((_ entryID: UUID, _ status: StewStatus) -> Void)?
    /// `stew update`: check and install now, then reply with the outcome.
    var onUpdate: ((@escaping (UpdateOutcome) -> Void) -> Void)?
    /// Open needs items. In memory only until the daemon gives it needs.json.
    var needsStore = NeedsStore(path: nil)
    /// Called whenever what the menu bar shows may have changed.
    var onMenuBarChange: ((MenuBarState) -> Void)?
    /// The pause, when History was last opened, and the update notices. In memory only
    /// until the daemon gives it daemon-state.json.
    var stateStore = DaemonStateStore(path: nil)
    /// The pause, for the settings window.
    let pauseModel = PauseModel()
    /// The update entry of the menu, kept current by the daemon from the updater.
    var updateEntry: MenuBarState.Update? {
        didSet { if updateEntry != oldValue { menuBarChanged() } }
    }
    /// "Install now" on an update notice, and the update entry of the menu.
    var onInstallUpdate: (() -> Void)?
    /// The version a relay needs while this stew is too old for it, kept current by
    /// `PhoneLink`.
    var relayNeedsVersion: String? {
        didSet { if relayNeedsVersion != oldValue { menuBarChanged() } }
    }
    /// Missed requests the user has not seen in History yet.
    private(set) var missedCount = 0
    private var pauseCheck: Timer?
    /// The pause as the menu bar and settings window last showed it.
    private var shownPause: PauseDisplay?
    /// When a pause last ended because the user came back, so the away watcher does not
    /// report the same return again.
    private var lastReturn: Date?
    /// When the user closed each recent notification, so a repeat right after stays
    /// quiet; see `NotifyRepeats`.
    private var closedNotices: [NotifyRepeats.Key: Date] = [:]
    /// The last simulated keyboard or mouse input and screen lock, in the headless test
    /// daemon.
    private var testLastInput: Date?
    private var testScreenLocked = false
    /// Callers of `stew needs --wait`, by item id. The item can leave the panel ("Not
    /// now") while its caller still waits.
    private var needsWaiters: [String: NeedsWaiter] = [:]

    private struct NeedsWaiter {
        let connection: Connection
        let timer: DispatchWorkItem?
    }

    var current: Item? { items.first }

    /// Nothing the user must answer now. Open needs items can wait days, so they never
    /// hold back an update; the restart keeps them in needs.json.
    var isIdle: Bool { items.allSatisfy(\.isNeeds) && !textMode }

    init(config: StewConfig = StewConfig()) {
        self.config = config
        keymap = (try? Keymap(config: config)) ?? (try! Keymap(config: StewConfig()))
        reloadConfigIfChanged()
    }

    /// Re-read on each new request, so edits to config.json apply without a restart.
    func reloadConfigIfChanged() {
        let attributes = try? FileManager.default.attributesOfItem(atPath: Paths.config)
        let modified = attributes?[.modificationDate] as? Date
        guard modified != configModified else { return }
        configModified = modified
        let (loaded, error) = loadConfig()
        config = loaded
        configError = error
        keymap = (try? Keymap(config: loaded)) ?? (try! Keymap(config: StewConfig()))
    }

    func receive(line: Data, from connection: Connection) {
        if let control = try? Wire.decode(ControlMessage.self, line: line) {
            handle(control: control.control, connection: connection)
            return
        }
        do {
            var request = try Wire.decode(StewRequest.self, line: line)
            if case .question(let set) = request.prompt { try set.validate() }
            if case .needs(let needs) = request.prompt { try needs.validate() }
            if case .input(let input) = request.prompt { try input.validate() }
            // Only the daemon names the Mac a request came from.
            request.session.host = nil
            if let images = request.images {
                try RequestImages.validate(images, prompt: request.prompt)
                // The daemon's own copies: the agent may delete its files once it asked.
                request.images = images.isEmpty ? nil : try imageStore.adopt(images)
            }
            enqueue(request, connection: connection)
        } catch {
            connection.send((try? Wire.encode(StewResponse(status: .error, error: "bad request: \(error)"))) ?? Data())
        }
    }

    /// A link stew was opened with: a pairing code goes to Settings ▸ Remote, filled in.
    func openLink(_ link: String) {
        guard let code = InviteLinks.code(in: link) else {
            Log.write("ignored a link that holds no pairing code")
            return
        }
        PairingInvite.shared.code = code
        onOpenSettings?(.remote)
    }

    private func handle(control: String, connection: Connection) {
        switch control {
        case "stop":
            connection.send(Data("stopping\n".utf8))
            dismissAllForShutdown()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.onStop?() }
        case "status":
            connection.send(Data("\(items.count) pending\n".utf8))
        case "approvals", "settings":
            connection.send(Data("opened\n".utf8))
            onOpenSettings?(control == "approvals" ? .approvals : .general)
        case "launch":
            // Stew.app was opened: the setup window until the user went through it, else
            // Settings. A headless daemon only says which.
            reloadConfigIfChanged()
            let setupDue = SetupGuide.isDue(completed: config.setup.completed, hooks: CodingAgent.allCases.map(Hooks.hookState(for:)))
            connection.send(Data((setupDue ? "opened setup\n" : "opened settings\n").utf8))
            if setupDue { onOpenSetup?() } else { onOpenSettings?(.general) }
        case _ where control.hasPrefix("open-link "):
            connection.send(Data("opened\n".utf8))
            openLink(String(control.dropFirst("open-link ".count)))
        case "history", "history missed":
            connection.send(Data("opened\n".utf8))
            openHistory(missedOnly: control == "history missed")
        case "resume":
            let starting = chosenPause?.isPending(now: Date()) ?? false
            let reply = resume() ? (starting ? "pause canceled" : "stew resumed") : "stew is not paused"
            connection.send(Data((reply + "\n").utf8))
        case _ where control.hasPrefix("pause "):
            guard let choice = PauseChoice(controlArgument: String(control.dropFirst("pause ".count))) else {
                connection.send(Data("error: pause takes a whole number of minutes from 1 to \(PauseState.maximumMinutes), until HH:MM, or back\n".utf8))
                return
            }
            pause(choice)
            connection.send(Data((pauseDescription + "\n").utf8))
        case "update":
            guard let onUpdate else {
                connection.send((try? Wire.encode(UpdateOutcome(status: .checkFailed, message: "this daemon cannot update"))) ?? Data())
                return
            }
            onUpdate { outcome in connection.send((try? Wire.encode(outcome)) ?? Data()) }
        case _ where control.hasPrefix("needs "):
            connection.send(handleNeeds(control: String(control.dropFirst("needs ".count))))
        case "away", _ where control.hasPrefix("away "):
            connection.send(Data((handleAway(String(control.dropFirst("away".count)).trimmingCharacters(in: .whitespaces)) + "\n").utf8))
        case _ where control.hasPrefix("late secret "):
            connection.send(handOverSecret(entryID: String(control.dropFirst("late secret ".count))))
        default:
            if let reply = onControl?(control) {
                connection.send(Data((reply + "\n").utf8))
                return
            }
            if Paths.headless, let reply = handleTestControl(control) {
                connection.send(Data((reply + "\n").utf8))
                return
            }
            connection.send(Data("unknown control \(control)\n".utf8))
        }
    }

    /// A paired Mac's request, shown here until the user answers it on either Mac.
    /// `onAnswer` sends the answer back through the relay. That Mac records it, sends it
    /// to the phone and writes grants, so this copy has no risk check, no history and no
    /// phone push. While paused, it is not shown; that Mac keeps waiting.
    ///
    /// The copy never times out by itself: that Mac's clock decides, and the copy goes when
    /// that Mac ends the request (answered anywhere, timed out, the caller gone). Its clock
    /// only shows `clock`, what that Mac last sent. A copy that timed out there is recorded
    /// here as missed (`endPeerCopy`), so the user finds it in History.
    @discardableResult
    func showPeerCopy(
        _ request: StewRequest, images: [RequestImage] = [], imagesNotShown: Int = 0, risk: PeerCopy.Risk, confirmation: PhoneConfirmation?,
        clock: PeerCopy.Clock, countsFront: Bool, latestEnd: Date?, from peer: String, linkID: String, onAnswer: @escaping (Item, StewResponse) -> Void
    ) -> Item? {
        reloadConfigIfChanged()
        guard activePause == nil, !items.contains(where: { $0.peerLinkID == linkID }) else { return nil }
        var shown = request
        shown.session.host = peer
        shown.images = images.isEmpty ? nil : images
        let item = Item(request: shown, connection: nil)
        if !images.isEmpty || imagesNotShown > 0 {
            item.remoteImages = RemoteImages(peer: peer, loading: Set(images.map(\.path)), notSent: imagesNotShown)
        }
        item.source = .peer
        item.peer = peer
        item.peerLinkID = linkID
        item.onAnswer = { [weak item] response in
            guard let item else { return }
            onAnswer(item, response)
        }
        item.timeLimit = shown.timeLimit(defaultTimeout: config.responseTimeout)
        item.grantedSeconds = item.timeLimit ?? 0
        item.peerCountsFront = countsFront
        item.peerLatestEnd = latestEnd
        Self.apply(risk, confirmation: confirmation, to: item)
        Self.apply(clock, to: item)
        let wasEmpty = items.isEmpty
        items.append(item)
        arrangeQueue()
        if wasEmpty {
            ArrivalSound.play(config.sound)
        }
        changed()
        return item
    }

    /// The paired Mac sent news of its request, such as the risk check's result or a new
    /// deadline.
    func updatePeerCopy(linkID: String, risk: PeerCopy.Risk, confirmation: PhoneConfirmation?, clock: PeerCopy.Clock, countsFront: Bool) {
        guard let item = items.first(where: { $0.peerLinkID == linkID }) else { return }
        Self.apply(risk, confirmation: confirmation, to: item)
        Self.apply(clock, to: item)
        if countsFront != item.peerCountsFront {
            item.peerCountsFront = countsFront
            item.reportedFront = nil
        }
        changed()
    }

    /// The download of one of a copy's images ended. With `contents`, the image shows from
    /// this Mac's store; without, its place says it is on the other Mac. Nothing is stored
    /// for a copy that is gone, unless History has it.
    func peerImageArrived(_ item: Item, path: String, contents: Data?) {
        if let contents, item.keepsImages || items.contains(where: { $0 === item }) {
            do {
                try imageStore.keep(contents, at: path)
            } catch {
                Log.write("peer: cannot keep an image from \(item.peer ?? "the other Mac"): \(error)")
            }
        }
        item.remoteImages?.loading.remove(path)
        changed()
    }

    /// The copy shows the other Mac's clock. Once the user started answering here, that
    /// Mac waits for them (it hears so through `onPeerEngaged`), and so does the copy.
    private static func apply(_ clock: PeerCopy.Clock, to item: Item) {
        guard !item.engaged else {
            item.deadline = nil
            item.pausedRemaining = nil
            return
        }
        item.deadline = clock.deadline
        item.pausedRemaining = clock.pausedRemaining
    }

    /// The other Mac runs the risk check; its copy here shows that result.
    private static func apply(_ risk: PeerCopy.Risk, confirmation: PhoneConfirmation?, to item: Item) {
        item.peerConfirmation = confirmation
        switch risk {
        case .blocked(let blocked, let explaining):
            item.risk = .blocked(blocked)
            item.explaining = explaining
        case .checked(let assessment):
            item.risk = .done(assessment)
        case .none:
            break
        }
    }

    /// The paired Mac's request ended there: its copy goes without an answer. One that
    /// timed out there (`missed`) is recorded here as missed too, as this Mac's own
    /// timeouts are, since the user may have been at this Mac and not seen it. That Mac
    /// keeps the request's own record; a late answer given here goes to it.
    func endPeerCopy(linkID: String, missed: Bool) {
        guard let item = items.first(where: { $0.peerLinkID == linkID }) else { return }
        if missed { recordPeerMissed(item) }
        item.onAnswer = nil
        remove(item)
    }

    /// A paired Mac's request that timed out there, which that Mac still takes a late
    /// answer for. Memory only, like that Mac's own offer to its paired devices: after a
    /// restart of either Mac, the request is answerable only on the Mac that asked.
    struct PeerLate {
        let request: StewRequest
        /// The paired Mac's name, as `Item.peer`.
        let peer: String
        /// The confirmation the copy showed, sent back with an approval.
        let confirmation: PhoneConfirmation?
        let missed: Date
    }

    /// Timed-out requests of paired Macs that can be answered late here, by history entry.
    private var peerLate: [UUID: PeerLate] = [:]
    /// Sends a late answer to the paired Mac that asked. The completion gets that Mac's
    /// reply, or nil when the answer did not reach it.
    var onPeerLateAnswer: ((UUID, PeerLate, StewResponse, @escaping (LinkResult?) -> Void) -> Void)?

    /// A paired Mac's timed-out request that can still be answered late here.
    func peerLateRequest(entryID: UUID, now: Date = Date()) -> LateRequest? {
        guard let late = peerLate[entryID], now.timeIntervalSince(late.missed) < LateMailbox.lifetime else { return nil }
        return LateRequest(entryID: entryID, request: late.request, missed: late.missed)
    }

    /// Every paired Mac's timed-out request that can still be answered late here.
    func peerLateWaiting(now: Date = Date()) -> [LateRequest] {
        peerLate.keys.compactMap { peerLateRequest(entryID: $0, now: now) }
    }

    /// A History entry for a paired Mac's request that timed out there, under the id that
    /// Mac gave it, which is also the id that Mac takes a late answer under.
    private func recordPeerMissed(_ item: Item) {
        guard let history, !item.isNeeds else { return }
        let peer = item.peer ?? "the other Mac"
        // No note: the entry's note is what the agent was told, and that Mac told it.
        let response = StewResponse(status: .timeout)
        let entry = HistoryEntry.record(
            item.requestWithExplanation, received: item.received, response: response, ended: Date(),
            id: item.peerLinkID.flatMap(UUID.init(uuidString:)) ?? item.id
        )
        history.append(entry)
        item.keepsImages = true
        // That Mac offers its paired devices a late answer under the same rule as its
        // History does, and takes it under the request's id.
        peerLate = peerLate.filter { entry.ended.timeIntervalSince($0.value.missed) < LateMailbox.lifetime }
        if item.peerLinkID != nil, LateMailbox.canAnswerLate(item.request) {
            peerLate[entry.id] = PeerLate(request: item.requestWithExplanation, peer: peer, confirmation: item.peerConfirmation, missed: entry.ended)
        }
        Log.write("peer: a request from \(peer) timed out there; recorded as missed")
        refreshMissed()
    }

    /// The pairing with that Mac ended: its copies go, and nothing sends it a late answer.
    func dropPeerCopies(from peer: String) {
        for item in items where item.source == .peer && item.peer == peer {
            item.onAnswer = nil
            remove(item)
        }
        peerLate = peerLate.filter { $0.value.peer != peer }
    }

    /// Sends a late answer given here to the paired Mac that asked. True when it went;
    /// that Mac's reply then records it in History, or shows why it refused it. While
    /// the answer is on its way, the request is not offered again.
    private func sendPeerLate(_ entryID: UUID, _ response: StewResponse, answeredOn device: String?) -> Bool {
        guard [.approved, .denied, .answered].contains(response.status), let onPeerLateAnswer,
              let late = peerLate.removeValue(forKey: entryID) else { return false }
        let answeredOn = device ?? Self.macName
        onPeerLateAnswer(entryID, late, response) { [weak self] result in
            DispatchQueue.main.async { self?.peerLateReplied(entryID, late, response, result, answeredOn: answeredOn) }
        }
        onLateAnswer?()
        return true
    }

    private func peerLateReplied(_ entryID: UUID, _ late: PeerLate, _ response: StewResponse, _ result: LinkResult?, answeredOn: String) {
        guard let result else {
            peerLate[entryID] = late
            onLateAnswer?()
            showNotice(NotifyRequest(
                title: "\(late.peer) did not get the answer",
                body: "\(late.peer) could not be reached. Try again from History.", level: .warning
            ))
            return
        }
        guard result.accepted else {
            // A refusal stands: answered there already, too old, or an answer that Mac
            // never takes from a paired device. The entry stays under Missed.
            onLateAnswer?()
            showNotice(NotifyRequest(title: "\(late.peer) did not take the answer", body: result.message, level: .warning))
            return
        }
        // That Mac gets no grant from a paired device, so History shows none.
        var stored = response
        stored.grant = nil
        var isSecret = false
        if case .input(let input) = late.request.prompt { isSecret = input.secret }
        if isSecret { stored.text = nil }
        let message = LateWording.message(for: late.request, response: stored) ?? ""
        history?.update(entryID) { $0.recordLate(stored, message: message, at: Date(), on: answeredOn, heldBy: late.peer) }
        onLateAnswer?()
        refreshMissed()
    }

    /// The paired Mac says a timed-out request stopped waiting for a late answer:
    /// answered late on a device other than this Mac, or dismissed there. History keeps
    /// how it ended, without the answer, which only that Mac has.
    func peerLateClosed(entryID: UUID, outcome: HistoryEntry.Outcome?, answeredOn device: String?, peer: String) {
        peerLate[entryID] = nil
        history?.update(entryID) { entry in
            guard entry.late == nil, entry.dismissedMissed == nil else { return }
            if let outcome {
                entry.late = LateOutcome(answered: Date(), outcome: outcome, message: "", answeredOn: device ?? peer, heldBy: peer)
            } else {
                entry.dismissedMissed = Date()
            }
        }
        onLateAnswer?()
        refreshMissed()
    }

    /// A panel item of stew's own, such as a step of pairing another Mac: kept out of the
    /// history and off the phone, and `onAnswer` gets the answer.
    @discardableResult
    func showOwn(_ request: StewRequest, onAnswer: @escaping (StewResponse) -> Void) -> Item {
        reloadConfigIfChanged()
        let item = Item(request: request, connection: nil)
        item.source = .stew
        item.onAnswer = onAnswer
        item.timeLimit = request.timeLimit(defaultTimeout: config.responseTimeout)
        items.append(item)
        arrangeQueue()
        ArrivalSound.play(config.sound)
        changed()
        return item
    }

    /// One of stew's own items that no longer needs an answer, such as the digits of a
    /// pairing the user confirmed in Settings: it goes without calling `onAnswer`.
    func dropOwn(_ item: Item) {
        guard item.source == .stew, items.contains(where: { $0.id == item.id }) else { return }
        item.onAnswer = nil
        remove(item)
    }

    func enqueue(_ request: StewRequest, connection: Connection?, lateEntryID: UUID? = nil) {
        reloadConfigIfChanged()
        // A late answer is the user's own doing, so it shows also while paused.
        if let pause = activePause, PauseState.timesOut(request.prompt), lateEntryID == nil {
            timeOutWhilePaused(request, connection: connection, pause: pause)
            return
        }
        if case .needs(let needs) = request.prompt {
            addNeeds(needs, request: request, connection: connection)
            return
        }
        if lateEntryID == nil, let key = NotifyRepeats.key(request), absorbRepeat(key, connection: connection) { return }
        let item = Item(request: request, connection: connection)
        item.lateEntryID = lateEntryID
        if case .notify = request.prompt, !request.wait {
            // The caller only wants it shown; the panel keeps it until dismissed.
            connection?.send((try? Wire.encode(StewResponse(status: .shown))) ?? Data())
            item.connection = nil
        }
        item.timeLimit = request.timeLimit(defaultTimeout: config.responseTimeout)
        if case .permission(let permission) = request.prompt, let blocked = permission.blocked {
            item.risk = .blocked(blocked)
            if config.classifier.enabled { explain(blocked, permission, of: item) } else { item.unrated = .off }
        } else if case .permission(let permission) = request.prompt, config.classifier.enabled {
            item.risk = .checking
            item.checkUsesDefaultRules = RiskChecker.expectsDefaultRules(session: request.session, config: config.classifier)
            RiskChecker(config: config.classifier).check(permission, session: request.session, rulesKnown: { [weak self, weak item] defaultRules in
                guard let item, item.checkUsesDefaultRules != defaultRules else { return }
                item.checkUsesDefaultRules = defaultRules
                self?.changed()
            }) { [weak self, weak item] result in
                guard let item else { return }
                switch result {
                case .success(let assessment):
                    item.risk = .done(assessment)
                    self?.addSeverityTime(item, assessment)
                case .failure(let error): item.risk = .failed("\(error)")
                }
                self?.changed()
            }
        }
        let wasEmpty = items.isEmpty
        items.append(item)
        arrangeQueue()
        if wasEmpty {
            ArrivalSound.play(config.sound)
        }
        changed()
    }

    /// A notification the user already has: it joins the one still in the panel, or
    /// it is dropped when the user closed the same one a moment ago. The caller hears
    /// it was shown either way. False when it is new.
    private func absorbRepeat(_ key: NotifyRepeats.Key, connection: Connection?) -> Bool {
        let now = Date()
        closedNotices = NotifyRepeats.pruned(closedNotices, now: now)
        let waiting = items.first { $0.lateEntryID == nil && NotifyRepeats.key($0.request) == key }
        guard waiting != nil || NotifyRepeats.isQuiet(key, closed: closedNotices, now: now) else { return false }
        connection?.send((try? Wire.encode(StewResponse(status: .shown))) ?? Data())
        if let waiting {
            waiting.repeats += 1
            changed()
        } else {
            Log.write("notification from \(key.sessionName) repeated soon after it was closed: not shown")
        }
        return true
    }

    /// Auto mode tells only the category of a call it blocked. stew's own risk check says
    /// what in the call is risky; the panel shows it under the category when it comes.
    /// It only informs: the approval rules for blocked calls stay as they are.
    private func explain(_ blocked: BlockedCall, _ permission: PermissionRequest, of item: Item) {
        item.explaining = true
        RiskChecker(config: config.classifier).check(permission, session: item.request.session) { [weak self, weak item] result in
            guard let item else { return }
            item.explaining = false
            switch result {
            case .success(let assessment):
                var explained = blocked
                explained.explanation = assessment
                item.risk = .blocked(explained)
            case .failure(let error):
                item.unrated = .failed("\(error)")
                Log.append("risk check of a blocked call: \(error)")
            }
            self?.changed()
        }
    }

    /// stew's own items wait behind requests, and needs items behind everything else;
    /// see `PanelQueue`.
    private func arrangeQueue() {
        items = PanelQueue.ordered(items, frontPinned: frontPinned, rank: Self.rank)
    }

    private static func rank(_ item: Item) -> PanelQueue.Rank {
        if item.isNeeds { return .needs }
        return item.source == .stew ? .stew : .request
    }

    /// The front item keeps its place: the user types a note on it or started answering
    /// it, or it is a cleared needs item held on screen (see `NeedsHold`).
    private var frontPinned: Bool {
        textMode || current?.engaged == true || current?.closedEntry != nil
    }

    /// Commands for needs items: "resolve ID" (Claude saw it done) and "answered
    /// SESSION" (the user wrote to that session, from the prompt hook).
    private func handleNeeds(control: String) -> Data {
        let parts = control.split(separator: " ", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        let response: StewResponse
        switch parts.first {
        case "resolve":
            if finishNeeds(id: argument, outcome: .resolvedByClaude, status: .resolved, note: nil) {
                response = StewResponse(status: .resolved, id: argument)
            } else {
                response = StewResponse(status: .error, id: argument, error: "no open needs item with id \(argument)")
            }
        case "answered", "moved-on":
            // "moved-on": a later turn of the session ended without a `needs input:` line,
            // so it no longer waits on what the automatic item asked for.
            let outcome: HistoryEntry.Outcome = parts.first == "answered" ? .answeredInSession : .movedOn
            let answered = NeedsBook.answeredBy(sessionID: argument, in: needsStore.items)
            for record in answered {
                finishNeeds(id: record.id, outcome: outcome, status: .resolved, note: nil)
            }
            response = StewResponse(status: .resolved, note: "\(answered.count) resolved")
        default:
            response = StewResponse(status: .error, error: "unknown needs command \(control)")
        }
        return (try? Wire.encode(response)) ?? Data()
    }

    /// A new needs item: kept in needs.json, shown when nothing else is waiting. Without
    /// --wait the caller gets its id at once; with it, the caller waits for Done or
    /// Decline, or until its own --timeout.
    private func addNeeds(_ needs: NeedsRequest, request: StewRequest, connection: Connection?) {
        if needs.automatic, NeedsBook.hasOpenCLIItem(sessionID: request.session.id, in: needsStore.items) {
            let response = StewResponse(status: .dismissed, note: "The session already has an open item from stew needs")
            connection?.send((try? Wire.encode(response)) ?? Data())
            return
        }
        let record = NeedsItem(id: NeedsBook.newID(existing: needsStore.items), created: Date(), session: request.session, needs: needs, images: request.images)
        for replaced in needsStore.add(record) {
            // A session's newer automatic need supersedes its older one; the old one
            // never ended, so it goes without a history entry.
            if let panelItem = items.first(where: { $0.needsID == replaced.id }) { remove(panelItem) }
            answerWaiter(replaced.id, StewResponse(status: .resolved, note: "Replaced by a newer need from this session", id: replaced.id))
        }
        if request.wait, let connection {
            var timer: DispatchWorkItem?
            if let limit = request.timeout, limit > 0 {
                let id = record.id
                let work = DispatchWorkItem { [weak self] in
                    let minutes = max(1, Int((limit / 60).rounded()))
                    let span = limit < 60 ? "\(Int(limit)) s" : "\(minutes) min"
                    let note = "The user has not done this within \(span). It stays open in stew: continue with work that does not need it, and run `stew needs resolve \(id)` once you can see it is done."
                    self?.answerWaiter(id, StewResponse(status: .timeout, note: note, id: id))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: work)
                timer = work
            }
            needsWaiters[record.id] = NeedsWaiter(connection: connection, timer: timer)
        } else {
            connection?.send((try? Wire.encode(StewResponse(status: .shown, id: record.id))) ?? Data())
        }
        queueNeeds(record)
        needsChanged()
    }

    /// Puts an open needs item in the panel queue, behind everything else. While stew is
    /// paused it waits in the menu bar, unless the user opens it there (`evenWhilePaused`).
    private func queueNeeds(_ record: NeedsItem, evenWhilePaused: Bool = false) {
        guard !items.contains(where: { $0.needsID == record.id }) else { return }
        guard evenWhilePaused || activePause == nil else { return }
        let item = Item(request: record.request, connection: nil)
        item.needsID = record.id
        let wasEmpty = items.isEmpty
        items.append(item)
        arrangeQueue()
        if wasEmpty { ArrivalSound.play(config.sound) }
        changed()
    }

    /// The daemon started: open items come back, except the ones parked with "Not now",
    /// which wait in the menu bar.
    func restoreNeeds() {
        for record in needsStore.items where !record.parked {
            queueNeeds(record)
        }
        needsChanged()
    }

    /// The menu bar: show this item, also when it is parked. It goes to the front of the
    /// needs items, still behind requests that need an answer now.
    func openNeeds(id: String) {
        guard let record = needsStore.item(id) else { return }
        if record.parked {
            needsStore.update(id) { $0.parked = false }
        }
        if let existing = items.first(where: { $0.needsID == id }), current?.id != existing.id {
            items.removeAll { $0.id == existing.id }
            // A pinned front item stays first, even when it is a needs item itself.
            let searchFrom = frontPinned && !items.isEmpty ? 1 : 0
            let firstNeeds = items[searchFrom...].firstIndex(where: \.isNeeds) ?? items.count
            items.insert(existing, at: firstNeeds)
            changed()
        } else {
            queueNeeds(record, evenWhilePaused: true)
        }
        needsChanged()
    }

    /// Ends a needs item for good: history entry, answer for a waiting caller, gone from
    /// the panel and needs.json. `answer` is the label of the answer the user picked.
    @discardableResult
    private func finishNeeds(
        id: String, outcome: HistoryEntry.Outcome, status: StewStatus, note: String?, answer: String? = nil, answeredOn device: String? = nil
    ) -> Bool {
        guard let record = needsStore.remove(id) else { return false }
        // Claude resolving it, or the session moving on, is no answer from a device.
        let byUser = [.done, .answered, .dismissed].contains(outcome)
        let entry = HistoryEntry.record(
            record, outcome: outcome, note: note, answer: answer, ended: Date(), answeredOn: byUser ? device ?? Self.macName : nil
        )
        history?.append(entry)
        onNeedsFinished?(record, outcome)
        answerWaiter(id, StewResponse(status: status, note: note, id: id, answer: answer))
        if let panelItem = items.first(where: { $0.needsID == id }) {
            if byUser { remove(panelItem) } else { removeCleared(panelItem, entry: entry) }
        } else {
            changed()
        }
        needsChanged()
        return true
    }

    /// Done (`answerIndex` nil) or one of the item's other answers, from the panel or a
    /// paired phone. False when the item is gone or has no answer at `answerIndex`.
    @discardableResult
    func answerNeeds(id: String, answerIndex: Int?, note: String?, answeredOn device: String? = nil) -> Bool {
        guard let record = needsStore.item(id) else { return false }
        let label = record.needs.answerLabel(at: answerIndex)
        guard let answerIndex else {
            return finishNeeds(id: id, outcome: .done, status: .done, note: note, answer: label, answeredOn: device)
        }
        guard label != nil, record.needs.answers.indices.contains(answerIndex) else { return false }
        return finishNeeds(id: id, outcome: .answered, status: .answered, note: note, answer: label, answeredOn: device)
    }

    /// Decline on a needs item, from a paired Mac. False when the item is gone.
    @discardableResult
    func declineNeeds(id: String, note: String?, answeredOn device: String) -> Bool {
        finishNeeds(id: id, outcome: .dismissed, status: .dismissed, note: note, answeredOn: device)
    }

    /// The session cleared a needs item: it leaves the panel at once, or, when it is on
    /// screen, shows closed for the rest of `NeedsHold.minimumVisible` first. Its answer
    /// can no longer go anywhere, so an open note field closes.
    private func removeCleared(_ item: Item, entry: HistoryEntry) {
        trackScreenTime()
        guard let until = NeedsHold.until(item.screenTime, now: Date()) else {
            remove(item)
            return
        }
        item.closedEntry = entry
        draft = ""
        setTextMode(false)
        let work = DispatchWorkItem { [weak self, weak item] in
            guard let self, let item else { return }
            self.remove(item)
        }
        item.timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, until.timeIntervalSinceNow), execute: work)
        changed()
    }

    /// "Not now": out of the panel, still open in the menu bar. A waiting caller keeps waiting.
    /// A paired Mac's needs item only leaves this panel: that Mac keeps it open, and "Not
    /// now" sends nothing, as on the phone.
    private func park(_ item: Item) {
        if item.source == .peer {
            item.onAnswer = nil
            remove(item)
            return
        }
        guard let id = item.needsID else { return }
        needsStore.update(id) { $0.parked = true }
        remove(item)
        needsChanged()
    }

    private func answerWaiter(_ id: String, _ response: StewResponse) {
        guard let waiter = needsWaiters.removeValue(forKey: id) else { return }
        waiter.timer?.cancel()
        waiter.connection.send((try? Wire.encode(response)) ?? Data())
    }

    private func needsChanged() {
        menuBarChanged()
    }

    /// Simulated input for end-to-end tests: "press approve", "choose 2", "type text", "state".
    private func handleTestControl(_ control: String) -> String? {
        let parts = control.split(separator: " ", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        switch parts.first {
        case "press":
            if argument == "always" {
                grantAlways()
            } else {
                guard let action = HotkeyAction(rawValue: argument) else { return "unknown action" }
                perform(action)
            }
        case "choose":
            guard let number = Int(argument) else { return "bad option" }
            choose(option: number - 1)
        case "type":
            if let item = current, item.input != nil {
                item.inputText = argument
                engage(item)
                changed()
            } else {
                draft = argument
            }
        case "returned":
            // Simulates the user coming back after `argument` seconds away.
            idleUserReturned(awaySince: Date().addingTimeInterval(-(Double(argument) ?? 0)))
        case "announce":
            // The update check found `argument`, which a test daemon never checks for.
            announceAvailable(argument, route: .inPlace)
        case "open":
            // A click on a needs item in the menu bar.
            openNeeds(id: argument)
        case "late":
            // A missed request shown in the panel again, to answer it late there.
            guard let entryID = UUID(uuidString: argument), answerLate(entryID: entryID) else { return "not waiting" }
        case "dismiss-late":
            // Dismiss on a missed request in History: nothing offers it for a late answer.
            guard let entryID = UUID(uuidString: argument) else { return "not waiting" }
            dismissLate(entryID: entryID)
        case "menu":
            // What the menu bar item shows, which a headless daemon does not create.
            reloadConfigIfChanged()
            return menuBarState.describe(timeText: DateText.ahead)
        case "title":
            // The notification on screen: its title, and its link when it has one.
            guard case .notify(let notify) = current?.request.prompt else { return "-" }
            return [notify.title, notify.link.map { "\($0.title) \($0.url)" }].compactMap { $0 }.joined(separator: " | ")
        case "pausefor":
            // A pause of a few seconds, to see it end by itself.
            guard let seconds = Double(argument), seconds > 0 else { return "bad seconds" }
            pause(seconds: seconds)
        case "hover":
            // The pointer on the front card ("on") or off it ("off").
            guard ["on", "off"].contains(argument) else { return "bad hover" }
            hoverCard(argument == "on")
        case "peerfront":
            // A paired Mac says its copy of the request on screen is at the front of its
            // panel ("front") or not ("behind"), or its link goes down ("gone").
            guard let item = current, ["front", "behind", "gone"].contains(argument) else { return "bad peerfront" }
            testPeerConnected = argument != "gone"
            if argument != "gone" { peerFront(item, pairingId: Self.testPeerPairing, atFront: argument == "front") } else { changed() }
        case "view":
            // A paired phone opens the request on screen and never says it left.
            guard let item = current else { return "nothing on screen" }
            startViewing(item, phoneName: "Test phone", pairingId: "test")
        case "input":
            // Keyboard or mouse input from the user, which a test daemon never has.
            testLastInput = Date()
            checkPause()
            refreshUnmanned()
        case "screen":
            // "screen locked" or "screen unlocked", as the system announces it.
            guard ["locked", "unlocked"].contains(argument) else { return "bad screen state" }
            testScreenLocked = argument == "locked"
            screenLockChanged(locked: testScreenLocked)
            refreshUnmanned()
        case "state":
            break
        default:
            return nil
        }
        let risk: String
        switch current?.risk {
        case .checking: risk = "checking"
        case .done(let assessment): risk = assessment.verdict.rawValue
        case .failed(let reason): risk = "failed: \(reason)"
        case .blocked(let blocked): risk = "blocked:\(blocked.hardDeny ? "hard" : "soft")"
        case .off, nil: risk = "off"
        }
        let severity = current?.risk.assessment?.severity?.rawValue ?? "-"
        let viewingState = current.flatMap { item in isViewing(item) ? item.viewing?.phoneName : nil } ?? "-"
        let bindings = activeBindings().map { "\($0.0)" }.joined(separator: " ")
        var clockState = "none"
        if let deadline = current?.deadline { clockState = "running:\(Int(deadline.timeIntervalSinceNow.rounded()))" }
        if let remaining = current?.pausedRemaining { clockState = "paused:\(Int(remaining.rounded()))" }
        let needsState = "needs=\(needsStore.items.count) parked=\(needsStore.items.filter(\.parked).count) front=\(current?.needsID ?? "-") closed=\(current?.closedEntry?.outcome.rawValue ?? "-")"
        var inputState = "-"
        if let item = current, let input = item.input {
            switch input.check(item.inputText) {
            case .empty: inputState = "empty"
            case .mismatch: inputState = "mismatch"
            case .valid: inputState = "valid"
            }
        }
        let images = current?.request.images ?? []
        let imagesState = "\(images.filter { imageStore.isAvailable($0.path) }.count)/\(images.count)"
        let order = items.map { item in
            switch Self.rank(item) {
            case .request: "r"
            case .stew: "s"
            case .needs: "n"
            }
        }.joined()
        return "items=\(items.count) kind=\(current?.request.prompt.kind ?? "none") question=\(current?.flow?.index ?? -1) text=\(textMode) input=\(inputState) grant=\(grantMode):\(grantSelection) clock=\(clockState) risk=\(risk) severity=\(severity) viewing=\(viewingState) host=\(current?.request.session.host ?? "-") confetti=\(celebrations) \(needsState) keys=\(bindings) notice=\(current?.questionNotice ?? "-") order=\(order.isEmpty ? "-" : order) unmanned=\(unmanned) images=\(imagesState)"
    }

    /// The setup window's sample request: shown like a request from an agent, but without
    /// a risk check, kept out of the history and off the phone, and `onAnswer` gets the
    /// answer instead of a caller. While one is open, another click does nothing.
    func showSample(_ request: StewRequest, onAnswer: @escaping (StewResponse) -> Void) {
        guard !items.contains(where: { $0.onAnswer != nil }) else { return }
        let item = Item(request: request, connection: nil)
        item.source = .stew
        item.onAnswer = onAnswer
        item.timeLimit = request.timeLimit(defaultTimeout: config.responseTimeout)
        let wasEmpty = items.isEmpty
        items.append(item)
        arrangeQueue()
        if wasEmpty { ArrivalSound.play(config.sound) }
        changed()
    }

    /// Puts a prepared item on screen without a caller or risk check (snapshots).
    func show(_ item: Item) {
        item.timeLimit = item.timeLimit ?? item.request.timeLimit(defaultTimeout: config.responseTimeout)
        items.append(item)
        changed()
    }

    /// History's preview: the one item, with no clock.
    func showPreview(_ item: Item, mode: HistoryPreviewMode) {
        historyPreview = mode
        item.timeLimit = nil
        items = [item]
        changed()
    }

    func connectionClosed(_ connectionID: UUID) {
        if let (id, waiter) = needsWaiters.first(where: { $0.value.connection.id == connectionID }) {
            // The caller stopped waiting; the item itself stays open.
            waiter.timer?.cancel()
            needsWaiters[id] = nil
            return
        }
        guard let item = items.first(where: { $0.connection?.id == connectionID }) else { return }
        item.connection = nil
        record(item, nil)
        remove(item)
    }

    func respond(_ item: Item, _ answer: StewResponse) {
        guard items.contains(where: { $0.id == item.id }) else { return }
        var response = answer
        // An input's answer names it by the id of its history entry, so a "later" status
        // and the late answer that follows belong together.
        if item.input != nil { response.id = item.id.uuidString.lowercased() }
        if config.celebrates(response, to: item.request.prompt) {
            // Before the item goes, so the panel is still where the user looked.
            celebrations += 1
            onCelebrate?()
        }
        if let entryID = item.lateEntryID, let onPreviewAnswer {
            if !onPreviewAnswer(entryID, response) { Log.write("late answer: \(entryID) is no longer waiting") }
        } else if let entryID = item.lateEntryID {
            storeLateAnswer(item.request, response, entryID: entryID)
        } else {
            record(item, response)
        }
        if item.lateEntryID == nil, let key = NotifyRepeats.key(item.request) { closedNotices[key] = Date() }
        item.connection?.send((try? Wire.encode(response)) ?? Data())
        item.connection = nil
        item.onAnswer?(response)
        onRespond?(item, response)
        remove(item)
    }

    private func remove(_ item: Item) {
        item.timer?.cancel()
        let wasCurrent = current?.id == item.id
        items.removeAll { $0.id == item.id }
        // The Mac that asked keeps the images; a copy that History here does not have
        // leaves none behind.
        if item.source == .peer, !item.keepsImages, let images = item.request.images { imageStore.remove(images) }
        if wasCurrent {
            textMode = false
            grantMode = false
            grantSelection = 0
            draft = ""
        }
        changed()
    }

    func dismissAllForShutdown() {
        // Needs items stay open in needs.json and come back with the next daemon.
        for (id, waiter) in needsWaiters {
            waiter.timer?.cancel()
            let response = StewResponse(status: .error, id: id, error: "stew stopped before the user answered; the item stays open and shows again when stew starts")
            waiter.connection.send((try? Wire.encode(response)) ?? Data())
        }
        needsWaiters = [:]
        // A late answer in progress has no caller; its request stays answerable.
        for item in items where !item.isNeeds && item.lateEntryID == nil && item.source != .peer {
            let response = StewResponse(status: .dismissed, note: "stew daemon stopped")
            record(item, response, byUser: false)
            item.connection?.send((try? Wire.encode(response)) ?? Data())
        }
        items = []
        history?.flush()
    }

    /// No response means the caller went away before an answer. A request of a known
    /// session that timed out stays answerable from the history for a day.
    private func record(_ item: Item, _ response: StewResponse?, byUser: Bool = true) {
        // Needs items record their own ending in finishNeeds.
        guard let history, item.source == .caller, !item.isNeeds else { return }
        let device = byUser ? answeringPhone?(item) ?? Self.macName : nil
        let entry = HistoryEntry.record(
            item.requestWithExplanation, received: item.received, response: response, ended: Date(), id: item.id, answeredOn: device
        )
        history.append(entry)
        let answerableLater = (response?.status == .timeout && LateMailbox.canAnswerLate(item.request))
            || (response?.status == .later && item.request.offersEnterLater)
        if answerableLater {
            LateAnswerFile.update { $0.addWaiting(item.requestWithExplanation, entryID: entry.id, now: entry.ended) }
        }
        if entry.answerableLater { refreshMissed() }
    }

    /// Secrets entered late, by history entry, until a hook fetches them. Memory only:
    /// a secret is never written to a file, so a restart before delivery loses it.
    private var heldSecrets: [UUID: String] = [:]

    /// "late secret ID" from a hook: the secret of a late answer the hook has just
    /// marked delivered, once. Afterwards the daemon no longer has it.
    private func handOverSecret(entryID text: String) -> Data {
        let response: StewResponse
        if let entryID = UUID(uuidString: text.trimmingCharacters(in: .whitespaces)),
           LateAnswerFile.read().answer(entryID)?.delivered != nil,
           let secret = heldSecrets.removeValue(forKey: entryID) {
            response = StewResponse(status: .answered, text: secret)
        } else {
            response = StewResponse(status: .error, error: "no secret held for \(text)")
        }
        return (try? Wire.encode(response)) ?? Data()
    }

    /// Shows a timed-out request in the panel again, without a time limit, to answer it
    /// late there. False when it can no longer be answered (answered already, or more
    /// than a day old). Shown once: a second call brings the same item forward.
    @discardableResult
    func answerLate(entryID: UUID) -> Bool {
        if items.contains(where: { $0.lateEntryID == entryID }) { return true }
        guard let waiting = LateAnswerFile.read().waiting(entryID, now: Date()) ?? peerLateRequest(entryID: entryID) else { return false }
        var request = waiting.request
        request.timeout = 0
        request.maxWait = nil
        enqueue(request, connection: nil, lateEntryID: entryID)
        return true
    }

    /// The user chose not to answer a missed request: nothing offers it for a late answer
    /// any more, and an answer from the iPhone is refused as closed. History keeps it
    /// under All, out of the Missed filter, the popover and the menu bar count.
    func dismissLate(entryID: UUID) {
        LateAnswerFile.update { $0.dismiss(entryID) }
        peerLate[entryID] = nil
        history?.update(entryID) { $0.dismissedMissed = Date() }
        onLateAnswer?()
        onLateClosed?(entryID, .dismissed)
        refreshMissed()
    }

    /// The request of a timed-out history entry that can still be answered late.
    func lateRequest(entryID: UUID) -> StewRequest? {
        LateAnswerFile.read().waiting(entryID, now: Date())?.request
    }

    /// A late answer given somewhere else than the panel, such as in History's preview or
    /// on the iPhone: stored exactly like a late answer in the panel. When the panel has
    /// the request, it closes with it. False when it can no longer be answered.
    func answerLate(entryID: UUID, with response: StewResponse, answeredOn device: String) -> Bool {
        if let item = items.first(where: { $0.lateEntryID == entryID }) {
            let toPeer = peerLate[entryID] != nil
            lateDevice = device
            defer { lateDevice = nil }
            respond(item, response)
            return toPeer ? peerLate[entryID] == nil : LateAnswerFile.read().answer(entryID) != nil
        }
        if peerLate[entryID] != nil { return sendPeerLate(entryID, response, answeredOn: device) }
        guard let waiting = LateAnswerFile.read().waiting(entryID, now: Date()) else { return false }
        return storeLateAnswer(waiting.request, response, entryID: entryID, answeredOn: device)
    }

    /// Where the late answer being stored was given, when not in the panel.
    private var lateDevice: String?

    /// The user answered a timed-out request: store the answer for the session's next
    /// hook call, the one-shot retry grant for an approved blocked call, and the late
    /// outcome on the history entry. Closing the panel is no answer: the request stays
    /// answerable. False when nothing was stored.
    @discardableResult
    private func storeLateAnswer(_ request: StewRequest, _ response: StewResponse, entryID: UUID, answeredOn device: String? = nil) -> Bool {
        if peerLate[entryID] != nil { return sendPeerLate(entryID, response, answeredOn: device ?? lateDevice) }
        guard [.approved, .denied, .answered].contains(response.status) else { return false }
        let now = Date()
        // A secret stays out of late-answers.json and the history: the file gets a
        // placeholder, and the daemon keeps the secret until a hook fetches it.
        var isSecret = false
        if case .input(let input) = request.prompt { isSecret = input.secret }
        let secret = isSecret ? response.text : nil
        var stored = response
        if secret != nil { stored.text = nil }
        guard let late = LateAnswerFile.update(now: now, { $0.answer(entryID, with: stored, now: now) }) else {
            Log.write("late answer: \(entryID) is no longer waiting")
            return false
        }
        if let secret { heldSecrets[entryID] = secret }
        var blockedCall: BlockedCall?
        if case .permission(let permission) = request.prompt { blockedCall = permission.blocked }
        if response.status == .approved, let blocked = blockedCall, let origin = request.origin,
           let toolName = origin.toolName, let callKey = origin.callKey {
            do {
                try GrantFile.update { grants in
                    GrantBook.approveLate(grants: &grants, toolName: toolName, callKey: callKey, sessionID: late.sessionID, now: now)
                    if let choice = response.grant {
                        try Hooks.apply(choice, toolName: toolName, projectRoot: blocked.projectRoot, grants: &grants)
                    }
                }
            } catch {
                Log.write("late answer: could not store the grant: \(error)")
            }
        }
        let answeredOn = device ?? lateDevice ?? Self.macName
        history?.update(entryID) { $0.recordLate(stored, message: late.message, at: now, on: answeredOn) }
        onLateAnswer?()
        onLateClosed?(entryID, response.status)
        refreshMissed()
        return true
    }

    /// The away watcher saw the user come back after two idle minutes. A return that
    /// already ended a pause until they are back was summed up then.
    func idleUserReturned(awaySince: Date) {
        if let lastReturn, lastReturn >= awaySince { return }
        userReturned(awaySince: awaySince)
    }

    /// The user is back after being away since `awaySince`. One notice for every
    /// request that timed out meanwhile; nothing when there is none. Parked needs items
    /// come back into the panel, each one only once.
    func userReturned(awaySince: Date) {
        // While paused the user is away by their own say; Resume shows the summary.
        guard let history, activePause == nil else { return }
        let entries = history.read()
        let missed = History.missed(entries, since: awaySince)
        let later = History.enterLater(entries, since: awaySince)
        for record in needsStore.items where record.parked && !record.reminded {
            needsStore.update(record.id) { item in
                item.parked = false
                item.reminded = true
            }
            queueNeeds(record)
            needsChanged()
        }
        guard let notice = ReturnSummary.notice(missedCount: missed.count, laterCount: later.count) else { return }
        showNotice(notice)
    }

    /// stew's own notice, such as the return summary or a new version: shown like a
    /// notification, kept out of the history and never sent to a phone.
    func showNotice(_ notice: NotifyRequest) {
        let item = Item(request: StewRequest(session: SessionInfo(name: "stew"), prompt: .notify(notice), wait: false), connection: nil)
        item.source = .stew
        items.append(item)
        arrangeQueue()
        changed()
    }

    /// A version found and not installed: one notice per version.
    func announceAvailable(_ version: String, route: UpdateRoute) {
        guard let notice = UpdateNotice.available(version, route: route, state: stateStore.state) else { return }
        stateStore.update { state in
            state.announcedVersions = Array((state.announcedVersions + [version]).suffix(20))
        }
        showNotice(notice)
    }

    /// The daemon started: the pause comes back unless it ran out meanwhile, missed
    /// requests are counted, and a first start counts everything before it as seen.
    func restoreState() {
        if stateStore.state.historySeenAt == nil {
            stateStore.update { $0.historySeenAt = Date() }
        }
        if stateStore.state.pause != nil, chosenPause == nil {
            stateStore.update { $0.pause = nil }
        }
        schedulePauseCheck()
        pauseChanged()
        refreshMissed()
        startPresenceChecks()
    }

    /// The pause in effect now, if any.
    var activePause: PauseState? {
        guard let pause = chosenPause, pause.isActive(now: Date()) else { return nil }
        return pause
    }

    /// The pause in effect, or Until I'm back in the minute before it begins.
    var chosenPause: PauseState? {
        guard let pause = stateStore.state.pause, !pause.hasEnded(now: Date()) else { return nil }
        return pause
    }

    /// Pauses stew as `choice` says. Pausing again replaces how it ends, and keeps when
    /// the pause began for the summary on Resume.
    func pause(_ choice: PauseChoice) {
        let pause = choice.pause(
            now: Date(), calendar: .current, current: chosenPause, screenLocked: samplePresence().screenLocked, armingDelay: Self.pauseArmingDelay
        )
        stateStore.update { $0.pause = pause }
        if let until = pause.until {
            Log.write("paused until \(DateText.ahead(until))")
        } else {
            Log.write("paused until the user is back, from \(DateText.ahead(pause.since))")
        }
        schedulePauseCheck()
        pauseChanged()
    }

    /// Pauses stew for `seconds` from now, for the end-to-end tests of a pause that ends
    /// by itself.
    func pause(seconds: Double) {
        let now = Date()
        stateStore.update { $0.pause = PauseState(since: activePause?.since ?? now, until: now.addingTimeInterval(seconds)) }
        Log.write("paused until \(DateText.ahead(now.addingTimeInterval(seconds)))")
        schedulePauseCheck()
        pauseChanged()
    }

    /// Ends the pause by the user's hand, or because they came back: needs items that
    /// waited come into the panel, with the summary of what timed out meanwhile. In the
    /// minute before Until I'm back begins, it only cancels it. False when stew was not
    /// paused.
    @discardableResult
    func resume() -> Bool {
        guard let pause = chosenPause else { return false }
        guard pause.isActive(now: Date()) else {
            pauseCheck?.invalidate()
            pauseCheck = nil
            stateStore.update { $0.pause = nil }
            Log.write("pause canceled")
            pauseChanged()
            return true
        }
        endPause()
        userReturned(awaySince: History.wholeSecond(pause.since))
        return true
    }

    /// Needs items that waited during the pause come into the panel. When the pause runs
    /// out by itself the user may still be away, so the summary waits for their return.
    private func endPause() {
        pauseCheck?.invalidate()
        pauseCheck = nil
        stateStore.update { $0.pause = nil }
        Log.write("pause ended")
        for record in needsStore.items where !record.parked {
            queueNeeds(record)
        }
        pauseChanged()
    }

    /// Checks the wall clock at the end of the pause, and at least every 30 seconds, so
    /// a Mac that slept through the end still resumes on time. An armed pause until the
    /// user is back samples the idle time every few seconds instead.
    private func schedulePauseCheck() {
        pauseCheck?.invalidate()
        pauseCheck = nil
        guard let pause = chosenPause else { return }
        let now = Date()
        let wait: TimeInterval
        switch pause.ending {
        case .afterMinutes, .atTime:
            wait = min(max(0, (pause.until ?? now).timeIntervalSince(now)), 30)
        case .whenBack:
            if let armsAt = pause.armsAt, armsAt > now {
                wait = min(armsAt.timeIntervalSince(now), 30)
            } else {
                wait = Self.returnSampleInterval
            }
        }
        pauseCheck = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            self?.checkPause()
        }
    }

    /// Ends a pause that ran out, resumes one until the user is back once they are, and
    /// shows a pause that began.
    private func checkPause() {
        guard let pause = stateStore.state.pause else { return }
        let now = Date()
        if pause.hasEnded(now: now) {
            endPause()
            return
        }
        let presence = samplePresence()
        if pause.userIsBack(now: now, idleSeconds: presence.idleSeconds, screenLocked: presence.screenLocked) {
            Log.write("the user is back: resuming")
            resume()
            lastReturn = Date()
            return
        }
        if pause.display(now: now) != shownPause { pauseChanged() }
        schedulePauseCheck()
    }

    /// The screen locked or unlocked. Locking says the user is leaving, so Until I'm
    /// back begins at once; unlocking after that says they are back.
    func screenLockChanged(locked: Bool) {
        guard let pause = chosenPause else { return }
        let now = Date()
        if locked {
            let begun = pause.lockingScreen(at: now)
            guard begun != pause else { return }
            stateStore.update { $0.pause = begun }
            Log.write("screen locked: the pause until the user is back begins now")
            schedulePauseCheck()
            pauseChanged()
        } else if pause.endsOnUnlock(at: now) {
            Log.write("screen unlocked: resuming")
            resume()
            lastReturn = Date()
        }
    }

    /// Idle time and screen lock. The headless test daemon has no user, so the `input`
    /// and `screen` test controls stand in for one.
    private func samplePresence() -> MacPresence {
        guard Paths.headless else { return MacPresence.sampled() }
        return MacPresence(idleSeconds: testLastInput.map { Date().timeIntervalSince($0) } ?? .infinity, screenLocked: testScreenLocked)
    }

    /// Samples whether anybody is at this Mac every few seconds, as idle time grows without
    /// any event to say so.
    private func startPresenceChecks() {
        presenceCheck?.invalidate()
        presenceCheck = Timer.scheduledTimer(withTimeInterval: Self.presenceInterval, repeats: true) { [weak self] _ in
            self?.refreshUnmanned()
        }
        refreshUnmanned()
    }

    private static let presenceInterval: TimeInterval = 2

    /// Whether nobody is at this Mac now, as `Unmanned.isUnmanned` decides. A change moves
    /// the clocks of requests that paired Macs report on.
    func refreshUnmanned() {
        let now = Unmanned.isUnmanned(setting: stateStore.state.unmanned, presence: samplePresence(), idleAfter: config.phone.idleAfter)
        guard now != unmanned else { return }
        unmanned = now
        if !connectedPeers.isEmpty {
            Log.write(now ? "nobody at this Mac: request time counts at the front of a paired Mac's panel" : "someone is at this Mac again")
        }
        changed()
    }

    /// "Nobody at this Mac", from the menu or `stew away`: on, off, or nil for automatic.
    func setUnmanned(_ setting: UnmannedSetting?) {
        stateStore.update { $0.unmanned = setting }
        Log.write("nobody at this Mac: \(Unmanned.argument(setting))")
        refreshUnmanned()
        menuBarChanged()
    }

    /// `stew away [on|off|auto]`: sets the switch when given one, then says where it stands.
    private func handleAway(_ argument: String) -> String {
        if !argument.isEmpty {
            guard let setting = Unmanned.parse(argument) else { return "error: stew away takes on, off or auto" }
            setUnmanned(setting)
        } else {
            refreshUnmanned()
        }
        return Unmanned.status(setting: stateStore.state.unmanned, unmanned: unmanned, pairedMacs: pairedMacCount())
    }

    /// How often an armed pause until the user is back looks for input.
    private static let returnSampleInterval: TimeInterval = 2

    /// The headless test daemon can shorten the minute before Until I'm back begins
    /// with STEW_PAUSE_ARMING.
    static var pauseArmingDelay: TimeInterval {
        guard Paths.headless, let text = ProcessInfo.processInfo.environment["STEW_PAUSE_ARMING"], let seconds = Double(text) else {
            return PauseState.armingDelay
        }
        return seconds
    }

    private func pauseChanged() {
        shownPause = chosenPause?.display(now: Date())
        pauseModel.display = shownPause
        menuBarChanged()
    }

    /// The reply to `stew pause`.
    var pauseDescription: String {
        let effect = "Permission requests, questions and inputs time out at once; notifications and needs items still arrive."
        let now = Date()
        switch chosenPause?.display(now: now) {
        case nil:
            return "stew is not paused"
        case .until(let date):
            return "stew is paused until \(DateText.ahead(date)). \(effect)"
        case .untilBack:
            return "stew is paused until there is keyboard or mouse input again, or the screen is unlocked. \(effect)"
        case .startsAt(let date):
            return "stew pauses in \(PauseDisplay.countdown(to: date, now: now)), then stays paused until there is keyboard or mouse input again, or the screen is unlocked. \(effect)"
        }
    }


    /// A request that needs an answer now, while paused: it times out at once and Claude
    /// is told the user is away. It goes to the history like any timeout, so the user
    /// can still answer it late.
    private func timeOutWhilePaused(_ request: StewRequest, connection: Connection?, pause: PauseState) {
        let item = Item(request: request, connection: connection)
        let resumes = pause.resumesText(now: Date(), timeText: DateText.ahead)
        let response = StewResponse(status: .timeout, note: request.pausedNote(resumes: resumes))
        record(item, response)
        connection?.send((try? Wire.encode(response)) ?? Data())
        Log.write("paused: a \(request.prompt.kind) from \(request.session.name) timed out at once")
    }

    var menuBarState: MenuBarState {
        MenuBarState(
            openNeeds: needsStore.items,
            missedCount: missedCount,
            pause: chosenPause?.display(now: Date()),
            update: updateEntry,
            relayNeedsVersion: relayNeedsVersion,
            showsAlways: config.menuBar,
            morningHour: config.pauseMorningHour,
            monochromeIcon: config.menuBarIcon == MenuBarIconStyle.monochrome,
            unmanned: pairedMacCount() > 0 ? MenuBarState.UnmannedMenu(setting: stateStore.state.unmanned, idleAfter: config.phone.idleAfter) : nil
        )
    }

    func menuBarChanged() {
        onMenuBarChange?(menuBarState)
    }

    /// Recounts the missed requests the user has not seen yet.
    func refreshMissed() {
        guard let history else { return }
        let count = stateStore.state.unseenMissedIDs(history.read()).count
        guard count != missedCount else { return }
        missedCount = count
        menuBarChanged()
    }

    /// Opens History, which counts as seeing the missed requests in it.
    func openHistory(missedOnly: Bool, select entryID: UUID? = nil) {
        onOpenHistory?(missedOnly, entryID)
        historySeen()
    }

    /// The user cleared the history: every entry goes, and with it the requests that
    /// could still be answered late. Answers given but not yet delivered still reach Claude.
    func clearHistory() {
        history?.clear()
        LateAnswerFile.update { $0.forgetHistory() }
        Log.write("history: cleared by the user")
        refreshMissed()
        sweepImages()
    }

    /// Removes the image copies of requests that are neither open nor in History. Runs off
    /// the main queue; History's own queue orders it after a prune or a clear.
    func sweepImages() {
        let open = items.flatMap { $0.request.images ?? [] } + needsStore.items.flatMap { $0.images ?? [] }
        let store = imageStore
        let history = history
        DispatchQueue.global(qos: .utility).async {
            let kept = open + (history?.read() ?? []).flatMap { $0.request?.images ?? [] }
            let removed = store.sweep(keeping: kept)
            if removed > 0 { Log.write("images: removed \(removed) folders no request refers to") }
        }
    }

    /// The History pane showed: missed requests so far count as seen. Returns those that
    /// were not seen before.
    @discardableResult
    func historySeen() -> Set<UUID> {
        let entries = history?.read() ?? []
        var unseen: Set<UUID> = []
        stateStore.update { state in unseen = state.historySeen(entries, at: Date()) }
        refreshMissed()
        return unseen
    }

    /// The popover listed the missed requests `listed`: they count as seen, the ones it
    /// left out do not. Returns the listed ones that were not seen before.
    func missedSeen(_ listed: Set<UUID>) -> Set<UUID> {
        let entries = history?.read() ?? []
        var unseen: Set<UUID> = []
        stateStore.update { state in unseen = state.missedSeen(listed, in: entries) }
        refreshMissed()
        return unseen
    }

    private func changed() {
        trackScreenTime()
        syncTimer()
        reportPeerFront()
        onChange?()
        if isIdle { onIdle?() }
    }

    /// The pointer on the front request's card; see `HoverPause`.
    private var cardHover = HoverPause()
    /// Re-checks the clock when a resting pointer starts to count as a pause.
    private var hoverCheck: DispatchWorkItem?

    /// The pointer came onto the front request's card, or left it. Leaving resumes the
    /// clock at once; coming on pauses it only after `HoverPause.delay`, and for at most
    /// `HoverPause.cap` in all. Hovering is no answer: the request is not engaged and
    /// still goes to a phone.
    func hoverCard(_ inside: Bool) {
        guard historyPreview == nil else { return }
        let now = Date()
        if inside, let item = current {
            cardHover.entered(at: now, requestID: item.id)
        } else {
            cardHover.exited(at: now)
        }
        scheduleHoverCheck(now: now)
        changed()
    }

    /// Re-checks the clock when a resting pointer starts to pause it, and again when the
    /// request has used up its hover cap.
    private func scheduleHoverCheck(now: Date) {
        hoverCheck?.cancel()
        hoverCheck = nil
        guard let next = cardHover.nextChange(after: now, cap: Self.hoverCap) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.changed()
            self.scheduleHoverCheck(now: Date())
        }
        hoverCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + next.timeIntervalSince(now), execute: work)
    }

    /// The headless test daemon can shorten the hover cap with STEW_HOVER_CAP.
    static let hoverCap: TimeInterval = {
        guard Paths.headless, let text = ProcessInfo.processInfo.environment["STEW_HOVER_CAP"], let seconds = Double(text) else { return HoverPause.cap }
        return seconds
    }()

    /// The front item is on screen; the others wait unseen.
    private func trackScreenTime() {
        let now = Date()
        for item in items {
            if item === current { item.screenTime.shown(at: now) } else { item.screenTime.hidden(at: now) }
        }
    }

    /// The user started answering the request on screen (see `Item.engaged`): its clock
    /// stops and it stays off the phone. Called on every such input; only the first acts.
    func engage(_ item: Item) {
        guard !item.engaged, !item.isNeeds, item === current, historyPreview == nil else { return }
        item.engaged = true
        if item.source == .peer {
            // The other Mac waits for the user now, so the copy's clock shows no time left.
            item.deadline = nil
            item.pausedRemaining = nil
            onPeerEngaged?(item)
        }
        // The clock is stopped for good, so the phone's viewing cap no longer ends it.
        item.viewingTimer?.cancel()
        item.viewingTimer = nil
        Log.write("request \(item.id.uuidString.prefix(8)): answering on the Mac, clock stopped")
        changed()
    }

    /// The clock runs only for the request on screen, and pauses while the user types
    /// a note or picks a grant, so taking care over an answer never times it out. Once
    /// the user started answering it, it stops for good, up to the caller's hard limit.
    /// Requests behind it wait with no clock of their own; theirs starts fresh when they
    /// reach the front, cut short by their own hard limit when less of it is left. One
    /// that leaves the front with its clock running, such as an item of stew's own that
    /// a request goes ahead of, keeps the time it has left for when it is back.
    ///
    /// While nobody is at this Mac, a request whose copy a paired Mac reports on counts
    /// time at the front of that Mac's panel instead; see `Unmanned.clockCounts`. A paired
    /// Mac's copy here never times out by itself: that Mac's clock decides.
    private func syncTimer() {
        let now = Date()
        let connected = connectedPeers
        for item in items {
            if item.source == .peer {
                schedulePeerEnd(item)
                continue
            }
            guard let limit = item.timeLimit else {
                scheduleHardLimit(item)
                continue
            }
            let atFront = item === current
            let counts = Unmanned.clockCounts(atOwnFront: atFront, unmanned: unmanned, peerFront: item.peerFront, connected: connected)
            if item.engaged {
                item.pausedRemaining = nil
                item.deadline = item.latestDeadline
            } else if counts {
                if item.deadline == nil && item.pausedRemaining == nil {
                    item.grantedSeconds = limit
                    item.deadline = item.capped(now.addingTimeInterval(limit))
                }
                let pausedHere = atFront && (textMode || grantMode || cardHover.isPausing(item.id, at: now, cap: Self.hoverCap))
                let shouldPause = pausedHere || isViewing(item)
                if shouldPause, let deadline = item.deadline {
                    item.pausedRemaining = RequestClock.remaining(until: deadline, at: now)
                    item.deadline = nil
                } else if !shouldPause, let remaining = item.pausedRemaining {
                    item.pausedRemaining = nil
                    item.deadline = RequestClock.resumed(remaining: remaining, at: now, hardLimit: item.latestDeadline)
                }
            } else if let deadline = item.deadline {
                item.pausedRemaining = RequestClock.remaining(until: deadline, at: now)
                item.deadline = nil
            }
            item.timer?.cancel()
            item.timer = nil
            guard let deadline = item.deadline else {
                scheduleHardLimit(item)
                continue
            }
            let timer = DispatchWorkItem { [weak self, weak item] in
                guard let self, let item else { return }
                self.expire(item)
            }
            item.timer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: timer)
        }
    }

    /// The paired Macs whose reports count: those with a relay link up now, and the
    /// headless test daemon's stand-in.
    private var connectedPeers: Set<String> {
        var connected = connectedPeerMacs()
        if testPeerConnected { connected.insert(Self.testPeerPairing) }
        return connected
    }

    private static let testPeerPairing = "test-peer"

    /// A paired Mac's copy goes at the latest a while after that Mac's hard limit, in case
    /// word of the end never comes, such as when that Mac stopped. Not as missed: how it
    /// ended is unknown.
    private func schedulePeerEnd(_ item: Item) {
        guard item.timer == nil, let end = item.peerLatestEnd else { return }
        let timer = DispatchWorkItem { [weak self, weak item] in
            guard let self, let item, self.items.contains(where: { $0 === item }) else { return }
            Log.write("peer: no word from \(item.peer ?? "the other Mac") on how its request ended; its copy goes")
            item.onAnswer = nil
            self.remove(item)
        }
        item.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, end.timeIntervalSinceNow), execute: timer)
    }

    /// Tells paired Macs when their copy reaches or leaves the front of this panel, for
    /// those that count it (see `Item.peerCountsFront`). Only changes go out.
    private func reportPeerFront() {
        for item in items where item.source == .peer && item.peerCountsFront {
            let atFront = item === current
            guard item.reportedFront != atFront else { continue }
            item.reportedFront = atFront
            onPeerFront?(item, atFront)
        }
    }

    /// A paired Mac reports whether its copy of `item` is at the front of its panel.
    func peerFront(_ item: Item, pairingId: String, atFront: Bool) {
        guard items.contains(where: { $0 === item }), item.peerFront[pairingId] != atFront else { return }
        item.peerFront[pairingId] = atFront
        changed()
    }

    /// A request with no running clock still ends at the caller's hard limit, such as one
    /// waiting behind a request the user is answering: it times out with a note that says
    /// why, rather than Claude Code cutting its hook off without one.
    private func scheduleHardLimit(_ item: Item) {
        guard item.timer == nil, item.deadline == nil, let latest = item.latestDeadline else { return }
        let timer = DispatchWorkItem { [weak self, weak item] in
            guard let self, let item else { return }
            self.expire(item)
        }
        item.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, latest.timeIntervalSinceNow), execute: timer)
    }

    /// Times the request out now. Also used when a phone answer arrives the moment the
    /// time ran out, before the timer fired, so it can go as a late answer.
    func expire(_ item: Item, reason: String? = nil) {
        let atHardLimit = item.latestDeadline.map { $0.timeIntervalSinceNow <= 1 } ?? false
        let behindAnswer = item !== current && (current?.engaged == true || current?.closedEntry != nil)
        let timeout = item.request.expiryNote(
            atHardLimit: atHardLimit, behindAnswer: behindAnswer,
            grantedSeconds: item.grantedSeconds, elapsed: Date().timeIntervalSince(item.received)
        )
        let note = [timeout, reason].compactMap { $0 }.joined(separator: " ")
        respond(item, StewResponse(status: .timeout, note: note, risk: item.risk.assessment))
    }

    /// True while a phone has the request open and the pause has not run out.
    func isViewing(_ item: Item) -> Bool {
        item.viewing?.isActive(at: Date(), cap: config.phone.viewingCap, grace: Self.viewingGrace) == true
    }

    /// The headless test daemon can shorten the grace period with STEW_VIEWING_GRACE.
    static let viewingGrace: TimeInterval = {
        guard Paths.headless, let text = ProcessInfo.processInfo.environment["STEW_VIEWING_GRACE"], let seconds = Double(text) else { return ViewingPause.grace }
        return seconds
    }()

    /// A paired phone opened the request: its clock pauses, the same as while typing a
    /// note, until the phone leaves it or the cap runs out. False when it does not pause,
    /// such as past the cap.
    @discardableResult
    func startViewing(_ item: Item, phoneName: String, pairingId: String) -> Bool {
        let now = Date()
        if var pause = item.viewing {
            pause.viewed(at: now, phoneName: phoneName, pairingId: pairingId, cap: config.phone.viewingCap)
            item.viewing = pause
        } else {
            item.viewing = ViewingPause(phoneName: phoneName, pairingId: pairingId, started: now)
        }
        scheduleViewingEnd(item)
        changed()
        return isViewing(item)
    }

    /// The phone left the request: the clock runs again after the grace period.
    func stopViewing(_ item: Item, pairingId: String) {
        guard var pause = item.viewing else { return }
        pause.left(at: Date(), pairingId: pairingId)
        item.viewing = pause
        scheduleViewingEnd(item)
        changed()
    }

    private func scheduleViewingEnd(_ item: Item) {
        item.viewingTimer?.cancel()
        guard let pause = item.viewing else { return }
        let cap = config.phone.viewingCap
        let work = DispatchWorkItem { [weak self, weak item] in
            guard let self, let item, let pause = item.viewing, self.items.contains(where: { $0 === item }) else { return }
            if pause.reachedCap(at: Date(), cap: cap), !item.engaged {
                // Open on the phone all along without an answer: time out, and say why.
                // One the user started answering on the Mac waits for them instead.
                self.expire(item, reason: ViewingPause.capNote(phoneName: pause.phoneName, cap: cap))
            } else {
                // The pause stays on record, so a later open still counts against the
                // cap from the first one.
                self.changed()
            }
        }
        item.viewingTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, pause.endsAt(cap: cap, grace: Self.viewingGrace).timeIntervalSinceNow), execute: work)
    }

    /// High and critical actions get extra time to read before the clock runs out. The
    /// check finishes after the request arrived, so the time goes on the clock if it
    /// runs, or on the limit while the request still waits its turn.
    private func addSeverityTime(_ item: Item, _ assessment: RiskAssessment) {
        let extra = SeverityRules.extraTime(assessment.severity, config: config.classifier)
        guard extra > 0, let limit = item.timeLimit else { return }
        if let remaining = item.pausedRemaining {
            item.grantedSeconds += extra
            item.pausedRemaining = remaining + extra
        } else if let deadline = item.deadline {
            item.grantedSeconds += extra
            item.deadline = item.capped(deadline.addingTimeInterval(extra))
        } else {
            item.timeLimit = limit + extra
        }
    }

    /// Approving needs the stronger shortcut (⇧⌘↩ by default): auto mode never allows
    /// the call, or the risk check says it is critical.
    func needsStrongApprove(_ item: Item) -> Bool {
        item.isHardDeny || SeverityRules.needsStrongApprove(item.risk.assessment?.severity, config: config.classifier)
            || SeverityRules.needsStrongApprove(peerConfirmation: item.peerConfirmation)
    }

    /// "More time": adds `extendBy`, or `seconds` when given, to the clock, running or paused,
    /// of `target` or else the request on screen. A paired Mac's copy asks that Mac, whose
    /// clock decides; the new deadline comes back with its next update.
    func extendTime(by seconds: Double? = nil, of target: Item? = nil) {
        guard let item = target ?? current, item.timeLimit != nil else { return }
        if item.source == .peer {
            onPeerExtend?(item, .moreTime)
            return
        }
        let added = seconds ?? config.extendBy
        item.grantedSeconds += added
        if let remaining = item.pausedRemaining {
            item.pausedRemaining = remaining + added
        } else if let deadline = item.deadline {
            item.deadline = item.capped(deadline.addingTimeInterval(added))
        }
        changed()
    }

    /// Ends the wait of a secret input: the user enters it later, from the history, and
    /// it reaches Claude as a late answer. False when the request does not offer it.
    @discardableResult
    func enterLater(_ item: Item) -> Bool {
        guard item.request.offersEnterLater, item.lateEntryID == nil else { return false }
        respond(item, StewResponse(status: .later, note: StewResponse.laterNote))
        return true
    }

    /// ⌘↩ on an input: sends what is typed when it fits the pattern, else nothing.
    private func submitInput(_ item: Item, _ input: InputRequest) {
        guard case .valid(let text) = input.check(item.inputText) else { return }
        respond(item, StewResponse(status: .answered, text: text))
    }

    func setHotkeyFailures(_ failures: [Shortcut]) {
        if failures != hotkeyFailures { hotkeyFailures = failures }
    }

    func perform(_ action: HotkeyAction) {
        if let historyPreview, !historyPreview.allows(action) { return }
        if action == .dismissAll {
            // Needs items are things to do, not questions: dismissing everything parks
            // them, the same as "Not now", instead of declining them.
            for item in items {
                if item.isNeeds { park(item) } else { respond(item, StewResponse(status: .dismissed, risk: item.risk.assessment)) }
            }
            return
        }
        guard let item = current else { return }
        if action == .openImage {
            // The shortcut works while the person types in another app: it leaves the
            // keyboard there.
            if let image = imageToOpen(item) { openImage(image, of: item, takesKeyboard: false) }
            return
        }
        if item.closedEntry != nil {
            // The session already handled it: closing it is all that is left to do.
            if action == .dismiss { remove(item) }
            return
        }
        let note = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (item.request.prompt, action) {
        case (_, .extend):
            extendTime()
        case (.needs, .dismiss):
            park(item)
        case (.needs(let needs), .approve) where item.source == .peer:
            // The Mac that has the item ends it; the copy passes the answer on.
            respond(item, StewResponse(status: .done, note: note.isEmpty ? nil : note, answer: needs.answerLabel(at: nil)))
        case (.needs, .deny) where item.source == .peer:
            respond(item, StewResponse(status: .dismissed, note: note.isEmpty ? nil : note))
        case (.needs, .approve):
            if let id = item.needsID { answerNeeds(id: id, answerIndex: nil, note: note.isEmpty ? nil : note) }
        case (.needs, .deny):
            if let id = item.needsID { finishNeeds(id: id, outcome: .dismissed, status: .dismissed, note: note.isEmpty ? nil : note) }
        case (.needs, .other):
            setTextMode(!textMode)
        case (_, .dismiss):
            respond(item, StewResponse(status: .dismissed, note: note.isEmpty ? nil : note, risk: item.risk.assessment))
        case (.permission, .approve):
            let grant = grantMode ? grantChoice(for: item, duration: .hour) : nil
            respond(item, StewResponse(status: .approved, note: note.isEmpty ? nil : note, risk: item.risk.assessment, grant: grant))
        case (.permission, .grant):
            guard let blocked = item.blocked, !blocked.grantScopes.isEmpty else { return }
            grantMode.toggle()
            grantSelection = 0
            if grantMode { textMode = false }
            changed()
        case (.permission, .deny):
            respond(item, StewResponse(status: .denied, note: note.isEmpty ? nil : note, risk: item.risk.assessment))
        case (.permission, .other), (.question, .other), (.input, .other):
            setTextMode(!textMode)
        case (.input(let input), .submit):
            submitInput(item, input)
        case (.input(let input), .enterSoon):
            guard input.secret else { return }
            if item.source == .peer {
                onPeerExtend?(item, .enterSoon)
            } else {
                extendTime(by: InputRequest.enterSoonSeconds)
            }
        case (.input, .enterLater):
            enterLater(item)
        case (.notify(let notify), .approve):
            respond(item, StewResponse(status: .acknowledged))
            switch notify.action {
            case .openHistory: openHistory(missedOnly: true)
            case .installUpdate: onInstallUpdate?()
            case nil: break
            }
        case (.question, .submit):
            guard var flow = item.flow else { return }
            let typedQuestion = flow.index
            let outcome = textMode ? flow.answerOther(draft) : flow.submitCurrent()
            item.flow = flow
            // The field stays open only while the typed question itself still has no answer.
            if textMode, outcome != .stay, outcome != .missing(typedQuestion) {
                draft = ""
                setTextMode(false)
            }
            finishIfComplete(item, outcome)
        case (.question, .next):
            item.flow?.next()
            item.questionNotice = nil
            changed()
        case (.question, .previous):
            item.flow?.previous()
            item.questionNotice = nil
            changed()
        default:
            break
        }
        if action.engages { engage(item) }
    }

    func grantAlways() {
        guard grantMode, let item = current, let grant = grantChoice(for: item, duration: .always) else { return }
        let note = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        respond(item, StewResponse(status: .approved, note: note.isEmpty ? nil : note, grant: grant))
    }

    private func grantChoice(for item: Item, duration: GrantChoice.Duration) -> GrantChoice? {
        guard let scopes = item.blocked?.grantScopes, scopes.indices.contains(grantSelection) else { return nil }
        return GrantChoice(scope: scopes[grantSelection], duration: duration)
    }

    func perform(_ panelAction: PanelAction) {
        switch panelAction {
        case .action(let action): perform(action)
        case .option(let index): choose(option: index)
        case .grantAlways: grantAlways()
        }
    }

    func openApprovals() {
        onOpenSettings?(.approvals)
    }

    /// The settings window saved a change: pick it up and re-register the keys.
    func configChanged() {
        reloadConfigIfChanged()
        changed()
        menuBarChanged()
    }

    func choose(option index: Int) {
        if historyPreview == .ended || current?.closedEntry != nil { return }
        if let item = current, item.isNeeds {
            let note = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if item.source == .peer, case .needs(let needs) = item.request.prompt {
                if needs.answers.indices.contains(index) {
                    respond(item, StewResponse(status: .answered, note: note.isEmpty ? nil : note, answer: needs.answers[index]))
                }
                return
            }
            if let id = item.needsID { answerNeeds(id: id, answerIndex: index, note: note.isEmpty ? nil : note) }
            return
        }
        if grantMode {
            guard let scopes = current?.blocked?.grantScopes, scopes.indices.contains(index) else { return }
            grantSelection = index
            changed()
            if let current { engage(current) }
            return
        }
        guard let item = current, var flow = item.flow else { return }
        let outcome = flow.choose(index)
        item.flow = flow
        if textMode, !flow.current.multiSelect { setTextMode(false) }
        finishIfComplete(item, outcome)
        // A choice that sent the answers ended the request; any other one starts answering it.
        engage(item)
    }

    /// The answer a question shows the preview or image of: the hovered one, else the
    /// chosen one, else the first with a preview or an image.
    func highlightedOption(_ item: Item) -> Int {
        guard let flow = item.flow else { return 0 }
        let options = flow.current.options
        let hasImages = item.request.hasOptionImages(question: flow.index)
        return item.hoveredOption ?? flow.selections[flow.index].sorted().first ?? options.indices.first { index in
            options[index].preview != nil || (hasImages && item.request.image(question: flow.index, option: index) != nil)
        } ?? 0
    }

    /// The image the open-image shortcut shows for `item`, if it has one.
    func imageToOpen(_ item: Item) -> RequestImage? {
        item.request.imageToOpen(
            question: item.flow?.index, highlightedOption: item.flow == nil ? nil : highlightedOption(item),
            isAvailable: RequestImageLoader.isAvailable
        )
    }

    /// The open-image shortcut while it works on the panel, for its key cap; nil while it
    /// does not, such as while the note field has the keyboard.
    var openImageShortcut: Shortcut? {
        activeBindings().first { $0.1 == .action(.openImage) }?.0
    }

    /// Shows `image` in Quick Look, with the request's other images a step away, or closes
    /// Quick Look when it already shows that image.
    func openImage(_ image: RequestImage, of item: Item, takesKeyboard: Bool = true) {
        let kept = item.request.imagesInOrder.filter { RequestImageLoader.isAvailable($0.path) }
        guard let index = kept.firstIndex(of: image) else { return }
        let pages = kept.map { ImageViewer.Page(path: $0.path, title: imageTitle($0, of: item)) }
        onOpenImages(pages, index, historyPreview == nil ? item.id : nil, takesKeyboard)
    }

    private func imageTitle(_ image: RequestImage, of item: Item) -> String {
        if let question = image.question, let option = image.option, let flow = item.flow,
           flow.questions.indices.contains(question), flow.questions[question].options.indices.contains(option) {
            return "Image for \u{201C}\(flow.questions[question].options[option].label)\u{201D}"
        }
        let images = item.request.requestImages
        guard images.count > 1, let index = images.firstIndex(of: image) else { return "Image" }
        return "Image \(index + 1) of \(images.count)"
    }

    func goToQuestion(_ index: Int) {
        current?.flow?.go(to: index)
        current?.questionNotice = nil
        changed()
        if let current { engage(current) }
    }

    /// Sends the answers once every question has one. Otherwise the panel shows what is
    /// missing, so Submit and ⌘↩ never do nothing.
    private func finishIfComplete(_ item: Item, _ outcome: QuestionFlow.Outcome) {
        guard let flow = item.flow else { return }
        if case .missing(let questionIndex) = outcome {
            item.questionNotice = flow.missingMessage(questionIndex)
        } else {
            item.questionNotice = nil
        }
        if outcome == .complete {
            let annotations = flow.annotations()
            respond(item, StewResponse(status: .answered, answers: flow.answers(), annotations: annotations.isEmpty ? nil : annotations))
        } else {
            changed()
        }
    }

    func setTextMode(_ enabled: Bool) {
        guard textMode != enabled, !(enabled && historyPreview == .ended) else { return }
        textMode = enabled
        // A request that arrived while the user typed on a needs item goes ahead of it now.
        if !enabled { arrangeQueue() }
        changed()
    }

    /// The shortcuts that make sense for what is on screen now. While a field has the
    /// keyboard, only the keys that send it stay: every other key goes to the field, so
    /// editing keys such as ⌘C or ⌃A never answer the request. Esc leaves the field and
    /// brings the other keys back.
    func activeBindings() -> [(Shortcut, PanelAction)] {
        var bindings = panelBindings()
        if textMode { bindings = bindings.filter { Self.sendsTypedText($0.1) } }
        guard let historyPreview else { return bindings }
        return bindings.filter { _, panelAction in
            switch panelAction {
            case .action(let action): historyPreview.allows(action)
            case .option, .grantAlways: historyPreview != .ended
            }
        }
    }

    /// Approve (also past a hard deny) and submit: ⌘↩ and ⇧⌘↩ by default.
    private static func sendsTypedText(_ panelAction: PanelAction) -> Bool {
        switch panelAction {
        case .action(let action): action == .approve || action == .submit
        case .grantAlways: true
        case .option: false
        }
    }

    private func panelBindings() -> [(Shortcut, PanelAction)] {
        guard let item = current else { return [] }
        var bindings: [(Shortcut, PanelAction)] = [(keymap[.dismiss], .action(.dismiss))]
        if items.count > 1 { bindings.append((keymap[.dismissAll], .action(.dismissAll))) }
        if imageToOpen(item) != nil { bindings.append((keymap[.openImage], .action(.openImage))) }
        switch item.request.prompt {
        case .permission:
            if item.timeLimit != nil, !item.engaged { bindings.append((keymap[.extend], .action(.extend))) }
            if grantMode, let scopes = item.blocked?.grantScopes {
                for index in scopes.indices {
                    bindings.append((keymap.options[index], .option(index)))
                }
                bindings += [
                    (keymap[.approve], .action(.approve)),
                    (keymap[.approve].adding(keymap.hardDenyExtra), .grantAlways),
                    (keymap[.grant], .action(.grant)),
                ]
                break
            }
            let approve = needsStrongApprove(item) ? keymap[.approve].adding(keymap.hardDenyExtra) : keymap[.approve]
            bindings += [(approve, .action(.approve)), (keymap[.deny], .action(.deny)), (keymap[.other], .action(.other))]
            if let blocked = item.blocked, !blocked.grantScopes.isEmpty {
                bindings.append((keymap[.grant], .action(.grant)))
            }
        case .notify:
            bindings.append((keymap[.approve], .action(.approve)))
        case .needs(let needs):
            guard item.closedEntry == nil else { break }
            for index in needs.answers.indices.prefix(NeedsRequest.maxAnswers) {
                bindings.append((keymap.options[index], .option(index)))
            }
            bindings += [(keymap[.approve], .action(.approve)), (keymap[.deny], .action(.deny)), (keymap[.other], .action(.other))]
        case .question:
            guard let flow = item.flow else { break }
            for index in flow.current.options.indices {
                bindings.append((keymap.options[index], .option(index)))
            }
            bindings += [(keymap[.other], .action(.other)), (keymap[.submit], .action(.submit))]
            if item.timeLimit != nil, !item.engaged { bindings.append((keymap[.extend], .action(.extend))) }
            if flow.questions.count > 1 {
                bindings += [(keymap[.next], .action(.next)), (keymap[.previous], .action(.previous))]
            }
        case .input(let input):
            bindings += [(keymap[.other], .action(.other)), (keymap[.submit], .action(.submit))]
            if item.timeLimit != nil {
                bindings.append((keymap[.extend], .action(.extend)))
                if input.secret { bindings.append((keymap[.enterSoon], .action(.enterSoon))) }
            }
            if item.request.offersEnterLater, item.lateEntryID == nil {
                bindings.append((keymap[.enterLater], .action(.enterLater)))
            }
        }
        return bindings
    }

    /// Changes only when the set of live shortcuts changes, so typing in the reply
    /// field does not re-register hotkeys on every keystroke.
    var bindingSignature: String {
        activeBindings().map { "\($0.0)" }.joined(separator: " ")
    }
}
