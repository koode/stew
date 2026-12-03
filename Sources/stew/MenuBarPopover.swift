import AppKit
import Combine
import SwiftUI
import StewCore
import StewLink

/// What the menu bar popover shows, and what its buttons do: the requests in the panel,
/// the open needs items, the missed requests that still wait for an answer, the pause
/// and a waiting update. The full history is in History.
final class MenuBarPopoverModel: ObservableObject {
    @Published var state = MenuBarState()
    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var mailbox = LateMailbox()
    /// Missed requests that ended after the user last looked: they keep a dot while the
    /// popover is open.
    @Published private(set) var unseen: Set<UUID> = []
    /// The requests in the floating panel, front first.
    @Published private(set) var panelItems: [Item] = []
    /// The panel's coordinator, for the clocks of its requests.
    private(set) var coordinator: Coordinator?
    private var itemsWatch: AnyCancellable?
    /// Sample entries for `stew snapshot`: reloading leaves them alone.
    private var isSample = false

    var onOpenNeeds: (String) -> Void = { _ in }
    var onSettings: () -> Void = {}
    /// Opens History; true shows only the missed requests.
    var onHistory: (Bool) -> Void = { _ in }
    var onPause: (PauseChoice) -> Void = { _ in }
    var onResume: () -> Void = {}
    var onUpdate: () -> Void = {}
    /// Shows a missed request in the panel, to answer it late. False when it can no
    /// longer be answered.
    var onAnswerLate: (UUID) -> Bool = { _ in false }
    /// Opens History on one missed request.
    var onShowInHistory: (UUID) -> Void = { _ in }
    /// Marks the missed requests seen and returns when they were seen before.
    var onSeen: () -> Date? = { nil }

    /// Follows the requests in `coordinator`'s panel.
    func watch(_ coordinator: Coordinator) {
        self.coordinator = coordinator
        itemsWatch = coordinator.$items.sink { [weak self] items in self?.panelItems = items }
    }

    var content: MenuBarPopoverContent {
        MenuBarPopoverContent(state: state, entries: entries, mailbox: mailbox, unseen: unseen, inPanel: Set(panelItems.compactMap(\.lateEntryID)))
    }

    /// The panel's requests that wait for an answer, front first. Notifications and
    /// needs items are left out: needs items are listed from `state`, also when parked.
    var waiting: [Item] {
        panelItems.filter { item in
            if case .notify = item.request.prompt { return false }
            return !item.isNeeds && item.closedEntry == nil
        }
    }

    /// The popover opens: fresh history, and the missed requests in it count as seen.
    /// Those that were new keep a dot until it closes.
    func opened() {
        reload()
        guard !isSample else { return }
        unseen = History.unseenMissedIDs(entries, seenAt: onSeen())
    }

    func reload() {
        guard !isSample else { return }
        entries = HistoryStore.readFile()
        mailbox = LateAnswerFile.read()
        unseen = unseen.filter { id in entries.contains { $0.id == id && $0.late == nil } }
    }

    func showSample(state: MenuBarState, entries: [HistoryEntry], mailbox: LateMailbox = LateMailbox(), unseen: Set<UUID> = [], coordinator: Coordinator? = nil) {
        isSample = true
        self.state = state
        self.entries = entries
        self.mailbox = mailbox
        self.unseen = unseen
        if let coordinator { watch(coordinator) }
    }

    /// Answer on a missed request: the panel shows it, or History when it is too late.
    func answer(_ entryID: UUID) {
        if !onAnswerLate(entryID) { onShowInHistory(entryID) }
    }
}

/// Left-click on the menu bar item: one compact list of what waits on the user. The
/// requests in the panel with their clocks, the open needs items, and the missed
/// requests with Answer; the pause in the header, History and Settings in the footer.
/// Right-click opens the menu.
struct MenuBarPopoverView: View {
    @ObservedObject var model: MenuBarPopoverModel
    /// Closes the popover before a button opens a window or the panel.
    var dismiss: () -> Void = {}

    static let width: CGFloat = 380
    /// Past this, the list scrolls.
    static let maxListHeight: CGFloat = 440

    fileprivate enum Metrics {
        static let headerHeight: CGFloat = 50
        static let footerHeight: CGFloat = 40
        static let listPadding: CGFloat = 6
        static let sectionHeight: CGFloat = 28
        static let rowHeight: CGFloat = 44
        static let sectionGap: CGFloat = 6
        static let moreHeight: CGFloat = 28
        static let emptyHeight: CGFloat = 136
        /// The column for a clock or a button, so every title ends at the same x.
        static let trailingColumn: CGFloat = 68
        /// From a row's edge to its tile, and to the end of its trailing column.
        static let rowInset: CGFloat = 14
        /// Room for the unseen dot before the tile, inside `rowInset`.
        static let dotGutter: CGFloat = 11
        static let tile: CGFloat = 26
    }

    var body: some View {
        let content = model.content
        let waiting = model.waiting
        VStack(spacing: 0) {
            header
            Hairline()
            list(content: content, waiting: waiting)
            Hairline()
            footer
        }
        .frame(width: Self.width)
        // Opaque, so the desktop behind the popover never shows through and the text
        // keeps the contrast it was checked for.
        .background(Palette.panel)
        .tint(Palette.paprika)
        .onReceive(Timer.publish(every: 10, on: .main, in: .common).autoconnect()) { _ in model.reload() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            StewMark(size: 22, paused: model.state.pause?.isPaused ?? false)
            VStack(alignment: .leading, spacing: 0) {
                Text("stew").font(TypeScale.headline).foregroundStyle(Palette.text)
                if let pause = model.state.pause {
                    // "Pausing in 0:45…" counts down each second.
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(pause.title(now: context.date, timeText: Coordinator.clockText))
                            .font(TypeScale.caption)
                            .monospacedDigit()
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            pauseControl
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(height: Metrics.headerHeight)
        .background(Palette.bar)
    }

    @ViewBuilder private var pauseControl: some View {
        if let pause = model.state.pause {
            Button { model.onResume() } label: {
                HeaderControl(symbol: pause.isPaused ? "play.fill" : nil, title: pause.isPaused ? "Resume" : "Cancel pause")
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
        } else {
            // The same choices as the menu's Pause stew submenu.
            Menu {
                ForEach(model.state.pauseChoices, id: \.self) { choice in
                    Button(choice.title(now: Date(), calendar: .current, timeText: Coordinator.clockText)) {
                        model.onPause(choice)
                    }
                }
            } label: {
                HeaderControl(symbol: "pause.fill", title: "Pause", menu: true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .focusEffectDisabled()
            .fixedSize()
            .help("Pause stew while you are away")
        }
    }

    @ViewBuilder
    private func list(content: MenuBarPopoverContent, waiting: [Item]) -> some View {
        let height = Self.listHeight(content: content, waiting: waiting.count, update: model.state.update != nil)
        let rows = VStack(alignment: .leading, spacing: 0) {
            if let update = model.state.update {
                UpdateRow(update: update) {
                    dismiss()
                    model.onUpdate()
                }
                .padding(.bottom, Metrics.sectionGap)
            }
            let waitingCount = waiting.count + content.needs.count
            if waitingCount > 0 {
                SectionHeader(title: "Waiting", count: waitingCount)
                if let coordinator = model.coordinator {
                    ForEach(waiting) { item in
                        PanelItemRow(item: item, coordinator: coordinator, front: item.id == model.panelItems.first?.id)
                    }
                }
                ForEach(content.needs, id: \.id) { needs in
                    NeedsRow(item: needs) {
                        dismiss()
                        model.onOpenNeeds(needs.id)
                    }
                }
            }
            if !content.missed.isEmpty {
                SectionHeader(title: "Missed", count: content.missed.count, tone: .orange)
                    .padding(.top, waitingCount > 0 ? Metrics.sectionGap : 0)
                ForEach(content.shownMissed) { entry in
                    MissedRow(entry: entry, unseen: model.unseen.contains(entry.id), answerable: content.answerable.contains(entry.id)) {
                        dismiss()
                        if content.answerable.contains(entry.id) {
                            model.answer(entry.id)
                        } else {
                            model.onShowInHistory(entry.id)
                        }
                    }
                }
                if content.moreMissed > 0 {
                    Button {
                        dismiss()
                        model.onHistory(true)
                    } label: {
                        Text("\(content.moreMissed) more in History")
                            .font(TypeScale.captionMedium)
                            .foregroundStyle(Palette.paprikaText)
                            .padding(.leading, Metrics.rowInset + Metrics.tile + 10)
                            .frame(maxWidth: .infinity, minHeight: Metrics.moreHeight, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
            }
            if waitingCount == 0 && content.missed.isEmpty {
                EmptyList()
                    .frame(maxWidth: .infinity)
                    .frame(height: Metrics.emptyHeight)
            }
        }
        .padding(.horizontal, Metrics.listPadding)
        .padding(.vertical, Metrics.listPadding)
        if height > Self.maxListHeight {
            ScrollView { rows }.frame(height: Self.maxListHeight)
        } else {
            rows.frame(height: height, alignment: .top)
        }
    }

    /// The list's natural height: rows and section headers have fixed heights, so the
    /// popover can size itself before it draws.
    private static func listHeight(content: MenuBarPopoverContent, waiting: Int, update: Bool) -> CGFloat {
        var height = 2 * Metrics.listPadding
        if update { height += Metrics.rowHeight + Metrics.sectionGap }
        let waitingCount = waiting + content.needs.count
        if waitingCount > 0 { height += Metrics.sectionHeight + CGFloat(waitingCount) * Metrics.rowHeight }
        if !content.missed.isEmpty {
            if waitingCount > 0 { height += Metrics.sectionGap }
            height += Metrics.sectionHeight + CGFloat(content.shownMissed.count) * Metrics.rowHeight
            if content.moreMissed > 0 { height += Metrics.moreHeight }
        }
        if waitingCount == 0 && content.missed.isEmpty { height += Metrics.emptyHeight }
        return height
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button {
                dismiss()
                model.onHistory(false)
            } label: {
                FooterLabel(symbol: "clock", title: "History")
            }
            .buttonStyle(FooterButtonStyle())
            .focusEffectDisabled()
            Spacer()
            Button {
                dismiss()
                model.onSettings()
            } label: {
                FooterLabel(symbol: "gearshape", title: "Settings…", shortcut: Shortcut(modifiers: .command, key: .character(",")))
            }
            .buttonStyle(FooterButtonStyle())
            .keyboardShortcut(",", modifiers: .command)
            .focusEffectDisabled()
        }
        .padding(.horizontal, 8)
        .frame(height: Metrics.footerHeight)
        .background(Palette.bar)
    }
}

/// A section's name and its count: "Waiting 3".
private struct SectionHeader: View {
    let title: String
    let count: Int
    var tone: Tone?

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(TypeScale.label).foregroundStyle(Palette.secondary)
            CountBadge(count: count, tone: tone)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MenuBarPopoverView.Metrics.rowInset)
        .frame(height: MenuBarPopoverView.Metrics.sectionHeight)
    }
}

/// One line of the list: a kind tile, a title over a detail line, and a fixed column at
/// the trailing edge for a clock or a button. Highlighted under the pointer when it does
/// something on a click.
private struct PopoverRow<Trailing: View>: View {
    let kind: RequestKind
    let title: String
    /// The detail line, such as the session, cut at its end when it does not fit.
    let detail: String
    /// Kept whole before the detail, such as when a missed request timed out.
    var detailLead: String?
    var help: String?
    var unseen = false
    var hoverable = false
    @ViewBuilder let trailing: () -> Trailing
    @State private var hovered = false

    var body: some View {
        let metrics = MenuBarPopoverView.Metrics.self
        HStack(spacing: 0) {
            // The unseen dot sits in a gutter every row has, so the tiles line up.
            Circle()
                .fill(unseen ? Palette.paprika : Color.clear)
                .frame(width: 7, height: 7)
                .frame(width: metrics.dotGutter)
                .accessibilityHidden(!unseen)
                .accessibilityLabel("Not seen yet")
            KindTile(symbol: kind.symbol, color: kind.tile, size: metrics.tile)
                .padding(.trailing, 10)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(unseen ? .system(size: 13, weight: .semibold) : TypeScale.bodyMedium)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 0) {
                    if let detailLead {
                        Text(detailLead + " · ").fixedSize()
                    }
                    Text(detail).lineLimit(1).truncationMode(.tail)
                }
                .font(TypeScale.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(help ?? title)
            trailing()
                .frame(width: metrics.trailingColumn, alignment: .trailing)
        }
        .padding(.leading, metrics.rowInset - metrics.dotGutter)
        .padding(.trailing, metrics.rowInset)
        .frame(height: metrics.rowHeight)
        .background(RoundedRectangle(cornerRadius: Radius.box, style: .continuous).fill(hoverable && hovered ? Palette.hover : Color.clear))
        .contentShape(Rectangle())
        .onHover { inside in hovered = inside }
    }
}

/// A request in the panel, with its clock while it runs. The panel answers it; the row
/// only shows it.
private struct PanelItemRow: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator
    /// The request the panel shows now; the rest wait behind it.
    let front: Bool

    var body: some View {
        let kind = RequestKind(item.request.prompt, risk: RiskDisplay.header(for: item))
        let session = item.request.session
        PopoverRow(
            kind: kind, title: Self.title(item.request.prompt), detail: session.displayName,
            help: front ? "In the panel now: answer it there" : "Waits behind the request in the panel"
        ) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                PopoverClock(state: ClockState(item: item, coordinator: coordinator, now: context.date))
            }
        }
    }

    static func title(_ prompt: Prompt) -> String {
        switch prompt {
        case .permission(let permission): permission.action
        case .notify(let notify): notify.title
        case .question(let set): set.questions.first?.question ?? ""
        case .needs(let needs): needs.title
        case .input(let input): CommandText.masked(input.question)
        }
    }
}

/// The clock of a request in the list: the panel's ring and time left, with the time in
/// the width of its widest value so the ring never moves. Nothing while it waits behind
/// another request.
private struct PopoverClock: View {
    let state: ClockState

    var body: some View {
        switch state {
        case .running(let remaining, let fraction):
            HStack(spacing: 6) {
                CountdownRing(fraction: fraction, urgent: state.urgent)
                TimeLimit.reserved("") {
                    Text(TimeLimit.format(remaining)).foregroundStyle(state.urgent ? Tone.orange.color : Palette.secondary)
                }
            }
            .font(TypeScale.captionMedium)
            .monospacedDigit()
            .fixedSize()
        case .paused(let remaining, let fraction):
            HStack(spacing: 6) {
                CountdownRing(fraction: fraction)
                TimeLimit.reserved("") {
                    Text(TimeLimit.format(remaining)).foregroundStyle(Palette.secondary)
                }
            }
            .font(TypeScale.captionMedium)
            .monospacedDigit()
            .fixedSize()
            .help("Paused")
        case .viewing:
            Image(systemName: LinkPresentation.viewingSymbol)
                .font(TypeScale.captionMedium)
                .foregroundStyle(Palette.secondary)
                .help("Open on your iPhone")
        case .waitsUpTo, .noLimit, .none:
            EmptyView()
        }
    }
}

/// An open needs item: a click shows it in the panel, also when it was put aside.
private struct NeedsRow: View {
    let item: NeedsItem
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            PopoverRow(
                kind: RequestKind(.needs(item.needs)), title: item.needs.title, detail: item.session.name,
                help: item.session.cwd.map { "\(item.needs.title)\n\($0)" }, hoverable: true
            ) {
                EmptyView()
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

/// A missed request: Answer shows it in the panel to answer late. One that can no
/// longer be answered opens in History.
private struct MissedRow: View {
    let entry: HistoryEntry
    let unseen: Bool
    let answerable: Bool
    let action: () -> Void

    var body: some View {
        PopoverRow(
            kind: Self.kind(entry), title: entry.summary, detail: entry.session,
            detailLead: "\(entry.outcomeLabel) \(HistoryEntry.timeText(entry.ended))",
            help: entry.cwd.map { "\(entry.summary)\n\($0)" }, unseen: unseen
        ) {
            Button(action: action) {
                // The style leaves room for a key cap; without one the label is centered.
                Text(answerable ? "Answer" : "View").padding(.trailing, 5)
            }
            .buttonStyle(PanelButtonStyle(role: .secondary, height: 24, fontSize: 12))
            .focusEffectDisabled()
            .help(answerable ? "Show it in the panel to answer it now" : "It can no longer be answered: see it in History")
        }
    }

    /// The tile of the request as the panel showed it; a blocked call takes the color
    /// of its risk.
    static func kind(_ entry: HistoryEntry) -> RequestKind {
        if let prompt = entry.request?.prompt {
            if case .permission(let permission) = prompt, permission.blocked != nil {
                return RequestKind(title: "Auto mode blocked this", symbol: "exclamationmark.shield.fill", tile: .risk(entry.severity?.tint ?? .orange))
            }
            return RequestKind(prompt)
        }
        switch entry.kind {
        case "question": return RequestKind(title: "Question", symbol: "questionmark.bubble.fill", tile: .violet)
        case "input": return RequestKind(title: "Input", symbol: entry.secret == true ? "key.fill" : "character.cursor.ibeam", tile: .blue)
        default: return RequestKind(title: "Permission request", symbol: "hand.raised.fill", tile: .paprika)
        }
    }
}

/// A new version of stew: what it is, and the one button that gets it.
private struct UpdateRow: View {
    let update: MenuBarState.Update
    let action: () -> Void

    var body: some View {
        let text = Self.text(update)
        HStack(spacing: 10) {
            KindTile(symbol: "arrow.down", color: .blue, size: MenuBarPopoverView.Metrics.tile)
            VStack(alignment: .leading, spacing: 1) {
                Text(text.title).font(TypeScale.bodyMedium).foregroundStyle(Palette.text).lineLimit(1)
                Text(text.detail).font(TypeScale.caption).foregroundStyle(Palette.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: action) {
                Text(text.button).padding(.trailing, 5)
            }
            .buttonStyle(PanelButtonStyle(role: .secondary, height: 24, fontSize: 12))
            .focusEffectDisabled()
            .help(text.help)
        }
        .padding(.horizontal, MenuBarPopoverView.Metrics.rowInset)
        .frame(height: MenuBarPopoverView.Metrics.rowHeight)
        .background(RoundedRectangle(cornerRadius: Radius.box, style: .continuous).fill(Palette.toneFill(.blue)))
    }

    static func text(_ update: MenuBarState.Update) -> (title: String, detail: String, button: String, help: String) {
        switch update {
        case .ready(let version):
            ("stew \(version) is ready", "Restart stew to update", "Restart", "Restarts stew on the new version")
        case .available(let version):
            ("stew \(version) is available", "Install it now", "Install", "Downloads and installs it, then restarts stew")
        case .homebrew(let version):
            ("stew \(version) is available", "Update it with Homebrew", "Copy command", "Copies \(UpdateNotice.homebrewCommand)")
        case .manual(let version):
            ("stew \(version) is available", "Settings says how to update", "Settings", "Opens Settings")
        }
    }
}

private struct EmptyList: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(Palette.tertiary)
                .padding(.bottom, 2)
            Text("Nothing waits for you")
                .font(TypeScale.headline)
                .foregroundStyle(Palette.text)
            Hint("Requests from Claude Code and Codex show here until you answer them.")
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
    }
}

/// A control in the header: a symbol and a label on a quiet chip, with a chevron when
/// it opens a menu. No focus ring: the first control would otherwise get one as soon as
/// the popover takes the keyboard.
private struct HeaderControl: View {
    var symbol: String?
    let title: String
    var menu = false

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            }
            Text(title).font(.system(size: 12, weight: .medium))
            if menu {
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
        }
        .foregroundStyle(Palette.text)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous).fill(Palette.hover))
        .contentShape(Rectangle())
    }
}

/// A footer action: a symbol, its name and its key cap when it has one.
private struct FooterLabel: View {
    let symbol: String
    let title: String
    var shortcut: Shortcut?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.secondary)
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.text)
            if let shortcut { Keycap(shortcut: shortcut) }
        }
    }
}

private struct FooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FooterButtonBody(configuration: configuration)
    }
}

private struct FooterButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovered = false

    var body: some View {
        configuration.label
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .fill(configuration.isPressed || hovered ? Palette.hover : Color.clear)
            )
            .contentShape(Rectangle())
            .onHover { inside in hovered = inside }
            .fixedSize()
    }
}

/// Shows the popover under the menu bar item. Opening it does not activate stew: the
/// user's app keeps the keyboard, and the floating panel keeps its rule of never taking
/// it. A click in the popover gives it the keyboard, for ⌘, and the menus; closing it
/// hands the keyboard back. A click anywhere else closes it.
final class MenuBarPopoverController: NSObject, NSPopoverDelegate {
    let model = MenuBarPopoverModel()
    private let popover = NSPopover()
    private var outsideClicks: Any?
    private var insideClicks: Any?
    /// The app that had the keyboard before a click in the popover took it.
    private var previousApp: NSRunningApplication?
    /// Told after the popover closed.
    var onClose: () -> Void = {}

    override init() {
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let host = NSHostingController(rootView: MenuBarPopoverView(model: model) { [weak self] in self?.close() })
        // The popover follows the list's height as requests come and go.
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
    }

    var isShown: Bool { popover.isShown }

    private var window: NSWindow? { popover.contentViewController?.view.window }

    func toggle(from button: NSStatusBarButton) {
        if popover.isShown {
            close()
        } else {
            show(from: button)
        }
    }

    func show(from button: NSStatusBarButton) {
        model.opened()
        guard !popover.isShown else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // A transient popover of an app that is not active does not see clicks in other
        // apps; a global monitor does, without any permission for mouse clicks.
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.close()
        }
        insideClicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.takeKeyboard(for: event)
            return event
        }
    }

    /// A click in the popover makes it the key window, so its keys reach it.
    private func takeKeyboard(for event: NSEvent) {
        guard let window, event.window === window, !window.isKeyWindow else { return }
        if !NSApp.isActive {
            previousApp = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKey()
        // Becoming key would focus the first control (Pause) and draw its focus ring;
        // the click itself still focuses whatever it lands on.
        window.makeFirstResponder(nil)
    }

    func close() {
        if popover.isShown { popover.performClose(nil) }
        stopWatching()
    }

    func popoverDidClose(_ notification: Notification) {
        stopWatching()
        handBackKeyboard()
        onClose()
    }

    /// The app that had the keyboard before a click in the popover gets it back,
    /// unless a stew window, such as Settings, opened meanwhile.
    private func handBackKeyboard() {
        guard let previousApp else { return }
        self.previousApp = nil
        DispatchQueue.main.async {
            guard NSApp.isActive, !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
            previousApp.activate()
        }
    }

    private func stopWatching() {
        for monitor in [outsideClicks, insideClicks].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        outsideClicks = nil
        insideClicks = nil
    }
}
