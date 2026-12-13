import AppKit
import Combine
import SwiftUI
import StewCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, keys, agents, approvals, history
    var id: String { rawValue }
    case remote, account
}

/// Reads and writes ~/.config/stew/config.json. Every change is checked and saved at once.
final class SettingsModel: ObservableObject {
    @Published private(set) var config = StewConfig()
    @Published private(set) var keymap = try! Keymap(config: StewConfig())
    @Published private(set) var error: String?
    @Published private(set) var hookState: HookInstallState = .none
    @Published private(set) var codexHookState: HookInstallState = .none
    /// `[features] hooks = false` in Codex's config.toml: Codex runs no hooks at all.
    @Published private(set) var codexHooksDisabled = false
    @Published var tab: SettingsTab = .general
    /// Whether sudo asks stew, read from the system's files.
    @Published private(set) var sudoStatus = SudoStatus(
        moduleInstalled: false, moduleCurrent: nil, pamLineInstalled: false, trusted: false, sudoersInstalled: false, keyExists: false
    )
    /// Missed requests the user has not seen yet, as the menu bar badge counts them: the
    /// sidebar's History row gets a dot.
    @Published var unseenMissed = false
    var onSaved: (() -> Void)?
    /// Set up stew… in General: opens the setup window.
    var onOpenSetup: (() -> Void)?
    /// Update now, while a relay needs a newer stew: what the menu's update entry does for
    /// this install.
    var onUpdate: (() -> Void)?

    func load() {
        let (loaded, loadError) = loadConfig()
        config = loaded
        keymap = (try? Keymap(config: loaded)) ?? keymap
        error = loadError
        hookState = Hooks.hookState(for: .claudeCode)
        codexHookState = Hooks.hookState(for: .codex)
        codexHooksDisabled = CodexConfig.hooksDisabled(toml: (try? String(contentsOfFile: Hooks.codexConfigPath, encoding: .utf8)) ?? "")
        sudoStatus = SudoCommands.status()
    }

    /// Shows this sudo state without reading the system's files, for `stew snapshot`.
    func showSudoSample(_ status: SudoStatus) {
        sudoStatus = status
    }

    /// Shows these hook states without reading the agents' files, for `stew snapshot`.
    func showHookSample(claude: HookInstallState, codex: HookInstallState, codexHooksDisabled: Bool = false) {
        hookState = claude
        codexHookState = codex
        self.codexHooksDisabled = codexHooksDisabled
    }

    /// Applies a change to the file as it is now, refusing it when the keys would clash.
    func update(_ change: (inout StewConfig) -> Void) {
        do {
            let (updated, updatedKeymap, data) = try StewConfig.updatingFile(
                FileManager.default.contents(atPath: Paths.config), loaded: config, change: change
            )
            let folder = (Paths.config as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: Paths.config), options: .atomic)
            config = updated
            keymap = updatedKeymap
            error = nil
            onSaved?()
        } catch {
            self.error = "\(error)"
        }
    }

    /// Changes the config without saving it, for `stew snapshot`.
    func showSample(_ change: (inout StewConfig) -> Void) {
        change(&config)
    }

    func setShortcut(_ shortcut: Shortcut, for action: HotkeyAction) {
        update { $0.keys[action.rawValue] = shortcut.spec }
    }

    func setOptionShortcut(_ shortcut: Shortcut, at index: Int) {
        update { config in
            var keys = config.optionKeys
            while keys.count < 4 { keys.append(String(keys.count + 1)) }
            keys[index] = shortcut.spec
            config.optionKeys = keys
        }
    }

    func resetKeys() {
        let defaults = StewConfig()
        update { config in
            config.chord = defaults.chord
            config.keys = defaults.keys
            config.optionKeys = defaults.optionKeys
            config.hardDenyExtra = defaults.hardDenyExtra
        }
    }

    func setHooks(installed: Bool, agent: CodingAgent = .claudeCode) {
        do {
            if installed { try Hooks.install(agent: agent) } else { try Hooks.uninstall(agent: agent) }
            error = nil
        } catch {
            self.error = "\(error)"
        }
        load()
    }
}

final class SettingsWindowController {
    private let model = SettingsModel()
    private let approvals = ApprovalsModel()
    private let history = HistoryModel()
    private let updater: Updater
    private let pause: PauseModel
    private var window: NSWindow?
    private var tabTitle: AnyCancellable?
    private var historyTab: AnyCancellable?
    /// True while `show` sets the tab, so the tab bar's handler leaves it alone.
    private var changingTab = false
    /// How History widened the window, to undo when another tab opens. Nil when it did not.
    private var historyWidening: HistoryWidening?
    /// Called each time the History pane shows, which counts as seeing missed requests.
    /// Returns those not seen before, so they keep a dot.
    var onHistoryShown: (() -> Set<UUID>)?

    init(updater: Updater, pause: PauseModel, onSaved: @escaping () -> Void) {
        self.updater = updater
        self.pause = pause
        model.onSaved = onSaved
    }

    var onOpenSetup: (() -> Void)? {
        get { model.onOpenSetup }
        set { model.onOpenSetup = newValue }
    }

    var onUpdate: (() -> Void)? {
        get { model.onUpdate }
        set { model.onUpdate = newValue }
    }

    /// A drag snapped the panel to `position` on `display`: the same as picking both here.
    func placePanel(position: String, display: String?) {
        model.load()
        model.update {
            $0.position = position
            $0.display = display
        }
    }

    /// "Hide menu bar icon" in the menu: the same as turning off Show in menu bar.
    func setShowInMenuBar(_ shown: Bool) {
        model.load()
        model.update { $0.menuBar = shown }
    }

    /// History's preview takes the panel's keys, or lets go of them.
    var onPreviewKeys: ((Bool) -> Void)? {
        get { history.onPreviewKeys }
        set { history.onPreviewKeys = newValue }
    }

    /// Clear History: removes every request from the history.
    var onClearHistory: (() -> Void)? {
        get { history.onClear }
        set { history.onClear = newValue }
    }

    /// A late answer from History's preview. False when it is too late.
    var onLateAnswer: ((UUID, StewResponse) -> Bool)? {
        get { history.onLateAnswer }
        set { history.onLateAnswer = newValue }
    }

    /// Dismiss on a missed request in History.
    var onDismissMissed: ((UUID) -> Void)? {
        get { history.onDismissMissed }
        set { history.onDismissMissed = newValue }
    }

    func reloadHistory() {
        history.reload()
    }

    /// Whether missed requests wait unseen, for the dot on the sidebar's History row.
    func showUnseenMissed(_ unseen: Bool) {
        if model.unseenMissed != unseen { model.unseenMissed = unseen }
    }

    /// History, on only the missed requests when `missedOnly`, with `entryID` selected
    /// when given: for `stew history`, the menu, the notice about missed requests and
    /// the popover.
    func showHistory(missedOnly: Bool, select entryID: UUID? = nil) {
        history.missedOnly = missedOnly
        show(.history)
        if let entryID { history.select(entryID) }
    }

    func show(_ tab: SettingsTab) {
        model.load()
        approvals.reload()
        history.reload()
        // The tab is set here rather than through the tab bar: History's opening is
        // handled once, below.
        changingTab = true
        model.tab = tab
        changingTab = false
        let opening = window?.isVisible != true
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: Self.openingSize),
                styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            // The content reaches up under a transparent title bar: the source list holds
            // the window's buttons and each page draws its own title, as in System Settings.
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.titleVisibility = .hidden
            // An empty unified toolbar makes the title bar as tall as a page's title row, so
            // the window's buttons sit inside the source list's corner, as in System
            // Settings, instead of on its edge.
            window.toolbar = NSToolbar(identifier: "settings")
            window.toolbarStyle = .unified
            window.contentMinSize = Self.minimumSize
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(model: model, approvals: approvals, history: history, updater: updater, pause: pause))
            window.center()
            self.window = window
            // Like other Settings windows, the title names the pane that is showing.
            tabTitle = model.$tab.sink { [weak window] tab in window?.title = tab.title }
            historyTab = model.$tab.sink { [weak self] tab in
                guard let self, !self.changingTab, self.window?.isVisible == true else { return }
                // `$tab` sends before the tab is stored, and the animated resize runs the
                // run loop: SwiftUI would draw the old tab then and miss the change. The
                // pane changes first, the window's width after.
                DispatchQueue.main.async { [weak self] in
                    if tab == .history {
                        self?.historyShown()
                    } else {
                        self?.historyLeft()
                    }
                }
            }
        }
        // A closed window opens on the display the person clicked on, not on the one it
        // was closed on, which can be a display they are not looking at.
        if opening { window?.moveToPointerDisplay() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        // A click in the panel does not make stew the active app, and macOS can turn the
        // activation down: the window still comes in front of the other apps' windows.
        window?.orderFrontRegardless()
        NotificationCenter.default.post(name: .stewWindowShown, object: window)
        if tab == .history {
            historyShown()
        } else {
            historyLeft()
        }
    }

    /// The size the window opens at, and the smallest it gets.
    static let openingSize = CGSize(width: 840, height: 660)
    static let minimumSize = CGSize(width: 760, height: 520)

    /// History needs room beside the source list for its table and the inspector, which
    /// shows the request at the panel's width.
    static let historyWidth: CGFloat = 1240

    /// History opened: the newest request in its filter is selected, and the missed
    /// requests count as seen.
    private func historyShown() {
        history.open(missedOnly: history.missedOnly)
        history.markUnseen(onHistoryShown?() ?? [])
        guard let window, window.frame.width < Self.historyWidth, let screen = window.screen else { return }
        var frame = window.frame
        let before = frame.width
        let grow = Self.historyWidth - frame.width
        frame.size.width = Self.historyWidth
        frame.origin.x = max(screen.visibleFrame.minX, frame.origin.x - grow / 2)
        window.setFrame(frame.intersection(screen.visibleFrame), display: true, animate: window.isVisible)
        historyWidening = HistoryWidening(before: Double(before), after: Double(window.frame.width))
    }

    /// Another tab opened after History: the window goes back to the width it had before
    /// History widened it, around the same center, unless it was resized in between.
    private func historyLeft() {
        guard let widening = historyWidening, let window else { return }
        historyWidening = nil
        guard let width = widening.restoredWidth(currentWidth: Double(window.frame.width)) else { return }
        var frame = window.frame
        let shrink = frame.width - CGFloat(width)
        frame.size.width = CGFloat(width)
        frame.origin.x += shrink / 2
        window.setFrame(frame, display: true, animate: window.isVisible)
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var approvals: ApprovalsModel
    @ObservedObject var history: HistoryModel
    let updater: Updater
    var pause = PauseModel()
    var link: PhoneLink = .shared
    @ObservedObject var account: AccountModel = .shared
    /// Starting state of the Remote pane, for `stew snapshot`.
    var remoteSample = RemotePaneSample()

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model, approvals: approvals, history: history, account: account)
                .frame(width: WindowMetrics.sidebarWidth)
                .frame(maxHeight: .infinity)
                .modifier(SidebarSurface())
                .padding(WindowMetrics.sidebarInset)
            VStack(spacing: 0) {
                pane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let error = model.error {
                    Notice(.error, error)
                        .padding(.horizontal, WindowMetrics.contentInset)
                        .padding(.bottom, 14)
                }
            }
        }
        .background(Palette.windowContent)
        .tint(Palette.paprika)
        .frame(minWidth: SettingsWindowController.minimumSize.width, minHeight: SettingsWindowController.minimumSize.height)
        // The source list reaches up under the title bar, where the window's buttons sit.
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var pane: some View {
        switch model.tab {
        case .general: GeneralSettings(model: model, updater: updater, pause: pause)
        case .keys: KeySettings(model: model)
        case .agents: AgentsSettingsTab(model: model)
        case .remote: RemoteSettingsTab(model: model, link: link, account: account, sample: remoteSample)
        case .account: AccountSettingsTab(account: account)
        case .approvals: ApprovalsView(model: approvals)
        case .history: HistoryView(model: history)
        }
    }
}

extension SettingsTab {
    var title: String {
        switch self {
        case .general: "General"
        case .keys: "Keys"
        case .agents: "Agents"
        case .remote: "Remote"
        case .account: "Account"
        case .approvals: "Approvals"
        case .history: "History"
        }
    }

    /// The source list's symbol and tile color.
    var sidebarSymbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .keys: "command"
        case .agents: "terminal.fill"
        case .remote: "laptopcomputer.and.iphone"
        case .account: "person.fill"
        case .approvals: "checkmark.shield.fill"
        case .history: "clock.fill"
        }
    }

    var tile: TileColor {
        switch self {
        case .general: .graphite
        case .keys: .slate
        case .agents: .paprika
        case .remote: .blue
        case .account: .paprika
        case .approvals: .green
        case .history: .indigo
        }
    }
}

/// The window's source list: the settings, then Activity with Approvals and History and
/// their counts, and the account at the foot.
struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var approvals: ApprovalsModel
    @ObservedObject var history: HistoryModel
    @ObservedObject var account: AccountModel

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            WindowDragArea().frame(height: WindowMetrics.trafficLightsHeight)
            ForEach([SettingsTab.general, .keys, .agents, .remote]) { tab in
                row(tab)
            }
            SidebarHeading(title: "Activity")
            row(.approvals, count: approvals.grants.count)
            // A dot while missed requests wait unseen, from the count the menu bar badge
            // shows. The number of missed requests is on History's Missed filter; a
            // second number here would count something else under the same name.
            row(.history, unseen: model.unseenMissed)
            Spacer(minLength: 8)
            if let offer = ProOffer(
                signedIn: account.signedIn, plan: account.account?.plan, offers: account.offers,
                waitingForPayment: account.paymentWait != nil, now: Date()
            ) {
                SidebarProCard(offer: offer) { model.tab = .account }
                    .padding(.bottom, 8)
            }
            Hairline()
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            accountRow
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ tab: SettingsTab, count: Int? = nil, unseen: Bool = false) -> some View {
        SidebarRow(title: tab.title, symbol: tab.sidebarSymbol, color: tab.tile, selected: model.tab == tab, count: count, unseen: unseen) {
            model.tab = tab
        }
    }

    @ViewBuilder
    private var accountRow: some View {
        let selected = model.tab == .account
        let open = { model.tab = .account }
        if account.signedIn, let details = account.account {
            let card = AccountPlanCard(plan: details.plan, appStore: details.appStore, nextPlan: details.nextPlan, now: Date(), dateText: DateText.ahead)
            SidebarAccountRow(title: details.email, selected: selected, action: open) {
                Avatar(initial: Avatar.initial(of: details.email))
            } detail: {
                StatusPill(text: card.sidebar, tone: card.tone.pillTone)
            }
        } else if account.signedIn {
            SidebarAccountRow(title: "Account", selected: selected, action: open) {
                KindTile(symbol: "person.fill", color: .graphite, size: 28)
            } detail: {
                Text("Loading…").font(TypeScale.caption).foregroundStyle(Palette.secondary)
            }
        } else {
            SidebarAccountRow(title: "Sign in", selected: selected, action: open) {
                KindTile(symbol: "person.fill", color: .graphite, size: 28)
            } detail: {
                Text("For the iPhone relay").font(TypeScale.caption).foregroundStyle(Palette.secondary).lineLimit(1)
            }
        }
    }
}

extension AccountPlanCard.Tone {
    /// The pill's tone: a trial blue, a live plan green, a problem orange.
    var pillTone: Tone? {
        switch self {
        case .info: .blue
        case .good: .green
        case .attention: .orange
        case .neutral: nil
        }
    }
}

struct GeneralSettings: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var updater: Updater
    @ObservedObject var pause: PauseModel

    private static let limits: [(String, Double)] = [("No limit", 0), ("30 seconds", 30), ("1 minute", 60), ("2 minutes", 120), ("5 minutes", 300), ("10 minutes", 600)]
    private static let extensions: [(String, Double)] = [("30 seconds", 30), ("1 minute", 60), ("2 minutes", 120), ("5 minutes", 300)]
    private static let delays: [(String, Double)] = [("Off", 0), ("0.25 seconds", 0.25), ("0.5 seconds", 0.5), ("1 second", 1)]
    /// The spots on the miniature display, top row then bottom row, left to right.
    private static let positions: [[(title: String, value: String)]] = [
        [("Top left", "top-left"), ("Top center", "top-center"), ("Top right", "top-right")],
        [("Bottom left", "bottom-left"), ("Bottom center", "bottom-center"), ("Bottom right", "bottom-right")],
    ]

    /// The connected displays by name, and the saved one when it is not connected now.
    private var displays: [(String, String)] {
        let connected = NSScreen.screens.compactMap { screen in screen.displayUUID.map { (screen.localizedName, $0) } }
        guard let saved = model.config.display, !connected.contains(where: { $0.1 == saved }) else { return connected }
        return connected + [("A display that is not connected", saved)]
    }
    /// 05:00 to 12:00, and an hour set in config.json outside them.
    private static func morningHours(including chosen: Int) -> [Int] {
        Array(Set(Array(5...12) + [chosen])).sorted()
    }

    /// An hour as the clock shows it, in the form of the end of a pause: "08:00".
    private static func hourText(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return PauseState.timeOfDay(date)
    }

    private static let sounds = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    var body: some View {
        WindowPage(title: SettingsTab.general.title) {
            FormStack {
                FormGroup(title: "Pause") {
                    FormRow(label: "Pause stew", hint: "Requests, questions and inputs time out at once, and the agent is told you are away. Notifications and needs items still arrive. Until I'm back ends at your first input after a minute, or when you unlock the screen.") {
                        pauseControl
                    }
                    FormRow(label: "Pause until morning", hint: "Pause stew ▸ Until \(Self.hourText(model.config.pauseMorningHour)) ends at this hour: today while it is still ahead, else tomorrow.") {
                        Picker("Pause until morning", selection: binding(\.pauseMorningHour)) {
                            ForEach(Self.morningHours(including: model.config.pauseMorningHour), id: \.self) { hour in Text(Self.hourText(hour)).tag(hour) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                FormGroup(title: "Timing") {
                    FormRow(label: "Time to answer", hint: "For permission requests and questions. Then the agent is told you did not respond, and you can still answer from History.") {
                        picker("Time to answer", binding(\.responseTimeout), Self.limits)
                    }
                    FormRow(label: "More time", hint: "Added each time you press More time. The clock also pauses while you type a note.") {
                        picker("More time", binding(\.extendBy), Self.extensions)
                    }
                    FormRow(label: "Ignore keys at first", hint: "Keys do nothing this long after a panel appears, so a shortcut meant for another app cannot answer it.") {
                        picker("Ignore keys at first", binding(\.armDelay), Self.delays)
                    }
                }
                FormGroup(title: "Panel") {
                    FormRow(label: "Position", hint: "Or drag the panel: it snaps to the nearest spot, on the display where you let it go.") {
                        PositionPicker(spots: Self.positions, selection: binding(\.position))
                    }
                    FormRow(label: "Display", hint: "Dragging the panel to a display picks it here. While that display is not connected, the panel opens where the pointer is.") {
                        Picker("Display", selection: Binding(
                            get: { model.config.display ?? "" },
                            set: { value in model.update { $0.display = value.isEmpty ? nil : value } }
                        )) {
                            Text("Where the pointer is").tag("")
                            ForEach(displays, id: \.1) { Text($0.0).tag($0.1) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    FormRow(label: "Look", hint: PanelBackground.glassAvailable
                        ? "Glass lets the windows behind the panel show through, tinted so the text stays readable."
                        : "Glass needs macOS 26 or later. The panel stays solid.") {
                        SegmentedPicker(label: "Look", choices: [("Solid", PanelLook.solid), ("Glass", PanelLook.glass)], selection: binding(\.panelLook))
                            .disabled(!PanelBackground.glassAvailable)
                    }
                }
                FormGroup(title: "Sound") {
                    FormRow(label: "Arrival sound", hint: "Plays when a panel appears.") {
                        Picker("Arrival sound", selection: Binding(
                            get: { model.config.sound ?? "" },
                            set: { value in model.update { $0.sound = value } }
                        )) {
                            Text("None").tag("")
                            ForEach(Self.sounds, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    FormRow(label: "Confetti", hint: "A short burst when you approve a request.") {
                        toggle("Confetti", binding(\.confetti))
                    }
                }
                FormGroup(title: "Menu bar") {
                    FormRow(label: "Show in menu bar", hint: "When off, the icon still appears while something needs you. Opening Stew.app brings you here.") {
                        toggle("Show in menu bar", binding(\.menuBar))
                    }
                    FormRow(label: "Icon", hint: "Monochrome takes the menu bar's color, like the system icons.") {
                        Picker("Icon", selection: binding(\.menuBarIcon)) {
                            Text("Color").tag(MenuBarIconStyle.color)
                            Text("Monochrome").tag(MenuBarIconStyle.monochrome)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                FormGroup(title: "Updates") {
                    FormRow(label: "Install updates automatically", hint: updater.isReleaseBuild ? updater.installNote ?? (model.config.autoUpdate ? "stew checks once a day and installs a new version when no request is open." : "stew checks once a day and tells you when a new version is available.") : Updater.sourceBuildNote) {
                        toggle("Install updates automatically", binding(\.autoUpdate))
                            .disabled(!updater.isReleaseBuild)
                    }
                    FormRow(label: "Version") {
                        HStack(spacing: 8) {
                            if let available = updater.availableVersion, updater.isReleaseBuild {
                                StatusPill(text: "\(available) available", tone: .blue)
                            }
                            Text(AppVersion.running.description)
                                .font(TypeScale.body)
                                .monospacedDigit()
                                .foregroundStyle(Palette.secondary)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                    FormRow(label: "Check for updates", hint: updateHint) {
                        HStack(spacing: 8) {
                            FormButton(updater.busy ? "Checking…" : "Check now") { updater.run(install: false) { _ in } }
                                .disabled(updater.busy)
                            // Check now only reports; installing takes its own click.
                            if updater.availableVersion != nil, updater.isReleaseBuild, updater.installNote == nil {
                                FormButton("Install now", role: .primary) { updater.run(install: true) { _ in } }
                                    .disabled(updater.busy)
                            }
                        }
                    }
                }
                FormGroup(title: "Setup") {
                    FormRow(label: "Set up stew", hint: "Install the skill and hooks for your agents, try a sample request, and see what the iPhone app adds.") {
                        FormButton("Set up stew…") { model.onOpenSetup?() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var pauseControl: some View {
        HStack(spacing: 8) {
            if let display = pause.display {
                // Each second, for the countdown before Until I'm back begins.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    StatusPill(text: display.title(now: context.date, timeText: DateText.ahead), tone: .orange)
                }
                FormButton(display.isPaused ? "Resume" : "Cancel pause", role: .primary) { pause.onResume() }
            } else {
                TimelineView(.everyMinute) { context in
                    Menu("Pause") {
                        ForEach(PauseChoice.menu(morningHour: model.config.pauseMorningHour), id: \.self) { choice in
                            Button(choice.title(now: context.date, calendar: .current, timeText: DateText.ahead)) { pause.onPause(choice) }
                        }
                    }
                    .fixedSize()
                    .accessibilityLabel("Pause stew")
                }
            }
        }
    }

    /// When stew last looked for an update, and what it found.
    private var updateHint: String {
        guard let lastCheck = updater.state.lastCheck else { return "Never checked for updates." }
        let result = updater.state.lastResult.map { " \($0)" } ?? ""
        return "Last checked \(DateText.moment(lastCheck)).\(result)"
    }

    private func picker(_ label: String, _ selection: Binding<Double>, _ choices: [(String, Double)]) -> some View {
        Picker(label, selection: selection) {
            ForEach(choices, id: \.1) { Text($0.0).tag($0.1) }
        }
        .labelsHidden()
        .fixedSize()
    }

    private func toggle(_ label: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(label, isOn: isOn)
            .toggleStyle(.switch)
            .labelsHidden()
    }

    private func binding<Value: Hashable>(_ keyPath: WritableKeyPath<StewConfig, Value>) -> Binding<Value> {
        Binding(get: { model.config[keyPath: keyPath] }, set: { value in model.update { $0[keyPath: keyPath] = value } })
    }
}

struct KeySettings: View {
    @ObservedObject var model: SettingsModel

    private static let answering: [(HotkeyAction, String)] = [
        (.approve, "Approve or OK"),
        (.deny, "Deny"),
        (.other, "Note or Other…"),
        (.grant, "Allow more…"),
        (.extend, "More time"),
        (.submit, "Confirm or send"),
        (.enterSoon, "Give me 5 min"),
        (.enterLater, "I'll enter it later"),
    ]

    private static let moving: [(HotkeyAction, String)] = [
        (.previous, "Previous question"),
        (.next, "Next question"),
        (.dismiss, "Dismiss"),
        (.dismissAll, "Dismiss all"),
        (.openImage, "Open image"),
    ]

    var body: some View {
        WindowPage(title: SettingsTab.keys.title) {
            FormButton("Reset to defaults") { model.resetKeys() }
        } content: {
            FormStack {
                FormGroup(title: "Answer", footer: "Click a key, then press the new combination. It needs Control, Option or Command, so plain typing never answers a panel. Esc cancels.") {
                    ForEach(Self.answering, id: \.0) { action, name in recorder(name, action) }
                }
                FormGroup(title: "Move, dismiss and view") {
                    ForEach(Self.moving, id: \.0) { action, name in recorder(name, action) }
                }
                FormGroup(title: "Options") {
                    ForEach(0..<4, id: \.self) { index in
                        FormRow(label: "Option \(index + 1)") {
                            KeyRecorder(shortcut: model.keymap.options[index]) { model.setOptionShortcut($0, at: index) }
                        }
                    }
                }
                FormGroup(title: "Hard deny") {
                    FormRow(label: "Extra key past a hard deny", hint: "Approving a call that is never allowed, by auto mode or by the check, needs this key as well as Approve.") {
                        Picker("Extra key past a hard deny", selection: Binding(
                            get: { model.config.hardDenyExtra },
                            set: { value in model.update { $0.hardDenyExtra = value } }
                        )) {
                            Text("Shift").tag("shift")
                            Text("Option").tag("option")
                            Text("Control").tag("ctrl")
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
        }
    }

    private func recorder(_ name: String, _ action: HotkeyAction) -> some View {
        FormRow(label: name) {
            KeyRecorder(shortcut: model.keymap[action]) { model.setShortcut($0, for: action) }
        }
    }
}

/// Click, then press a combination. Captures with a local key monitor, so it works
/// only while the settings window has focus.
struct KeyRecorder: View {
    let shortcut: Shortcut
    let onChange: (Shortcut) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            (recording ? Text("Press keys…") : shortcut.text)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit()
                .tracking(recording ? 0 : 0.4)
                .foregroundStyle(recording ? Palette.paprikaText : Palette.text)
                .frame(minWidth: 96)
                .padding(.trailing, 5)
        }
        .buttonStyle(PanelButtonStyle(role: .secondary, height: 26, fontSize: 12))
        .overlay(RoundedRectangle(cornerRadius: Radius.button, style: .continuous).strokeBorder(Palette.paprika.opacity(recording ? 0.8 : 0), lineWidth: 1))
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53, flags.intersection([.command, .control, .option]).isEmpty {
                stop()
                return nil
            }
            if let recorded = Self.shortcut(from: event) {
                onChange(recorded)
            } else {
                NSSound.beep()
            }
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    static func shortcut(from event: NSEvent) -> Shortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        guard !modifiers.intersection([.control, .option, .command]).isEmpty else { return nil }
        let specials: [UInt16: Key.Special] = [
            36: .return, 76: .return, 53: .escape, 48: .tab, 49: .space, 51: .delete,
            123: .left, 124: .right, 125: .down, 126: .up,
        ]
        if let special = specials[event.keyCode] {
            return Shortcut(modifiers: modifiers, key: .special(special))
        }
        guard let character = event.charactersIgnoringModifiers?.lowercased().first, !character.isWhitespace else { return nil }
        return Shortcut(modifiers: modifiers, key: .character(character))
    }
}

struct AgentsSettingsTab: View {
    @ObservedObject var model: SettingsModel

    private static let extraTimes: [(String, Double)] = [("Off", 0), ("30 seconds", 30), ("1 minute", 60), ("2 minutes", 120)]

    private var strongApproveText: String {
        guard let keymap = try? Keymap(config: model.config) else { return "⇧⌘↩" }
        return keymap[.approve].adding(keymap.hardDenyExtra).description
    }

    private func classifierBinding<Value: Hashable>(_ keyPath: WritableKeyPath<StewConfig.ClassifierConfig, Value>) -> Binding<Value> {
        Binding(get: { model.config.classifier[keyPath: keyPath] }, set: { value in model.update { $0.classifier[keyPath: keyPath] = value } })
    }

    /// The installed state of one agent's hooks, with the button that changes it.
    @ViewBuilder
    private func hookControls(_ agent: CodingAgent, state: HookInstallState) -> some View {
        HStack(spacing: 8) {
            switch state {
            case .complete:
                StatusPill(text: "Installed", tone: .green)
                FormButton("Uninstall") { model.setHooks(installed: false, agent: agent) }
            case .partial:
                StatusPill(text: "Needs an update", tone: .orange)
                FormButton("Update", role: .primary) { model.setHooks(installed: true, agent: agent) }
            case .none:
                StatusPill(text: "Not installed", tone: nil)
                FormButton("Install", role: .primary) { model.setHooks(installed: true, agent: agent) }
            }
        }
    }

    private func routingPicker(_ label: String, _ selection: Binding<String>, last: String) -> some View {
        Picker(label, selection: selection) {
            Text("In stew for unattended sessions").tag(QuestionRouting.unattended)
            Text("Always in stew").tag(QuestionRouting.always)
            Text(last).tag(QuestionRouting.never)
        }
        .labelsHidden()
        .fixedSize()
    }

    var body: some View {
        let checkOn = model.config.classifier.enabled
        WindowPage(title: SettingsTab.agents.title) {
            FormStack {
                FormGroup(title: CodingAgent.claudeCode.productName) {
                    FormRow(label: "Hooks", hint: "Blocked calls, terminal prompts, questions and needs come to stew; an approved blocked call is retried once. Changes ~/.claude/settings.json, after a backup.") {
                        hookControls(.claudeCode, state: model.hookState)
                    }
                    FormRow(label: "Questions", hint: "Where AskUserQuestion questions appear. Unattended means background and remote sessions ask only in stew; a session you type in asks in the terminal and in stew, and the first answer counts.") {
                        routingPicker("Questions", Binding(
                            get: { model.config.routeQuestions },
                            set: { value in model.update { $0.routeQuestions = value } }
                        ), last: "Always in the terminal")
                    }
                }
                FormGroup(title: CodingAgent.codex.productName) {
                    FormRow(label: "Hooks", hint: "stew asks before Codex does; if you do not answer in time, Codex asks in the terminal. Changes \(SessionResolver.abbreviate(Hooks.codexHooksPath, home: Paths.home)), after a backup.") {
                        hookControls(.codex, state: model.codexHookState)
                    }
                    if model.codexHookState != .none {
                        FormCell { Notice(.error, "Codex skips new or changed hooks until you trust them. Open /hooks in Codex and trust the stew hooks.") }
                    }
                    if model.codexHooksDisabled {
                        FormCell { Notice(.error, "Hooks are off in \(SessionResolver.abbreviate(Hooks.codexConfigPath, home: Paths.home)) ([features] hooks = false), so Codex runs none of them.") }
                    }
                }
                FormGroup(title: "Needs you") {
                    FormRow(label: "Needs you from agents", hint: "An agent's \"needs input:\" line shows with its steps and commands, until you write to that session. Codex does not say whether you are watching, so its items show only with Always in stew.") {
                        routingPicker("Needs you from agents", Binding(
                            get: { model.config.autoNeeds },
                            set: { value in model.update { $0.autoNeeds = value } }
                        ), last: "Never")
                    }
                }
                SudoSettingsGroup(status: model.sudoStatus)
                FormGroup(title: "Risk check") {
                    FormRow(label: "Risk check", hint: "Checks stew permit calls and Codex approvals against your Claude Code auto mode rules, or stew's own without Claude Code. Runs on your Claude or ChatGPT plan, never on API billing.") {
                        Toggle("Risk check", isOn: Binding(
                            get: { model.config.classifier.enabled },
                            set: { value in model.update { $0.classifier.enabled = value } }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                    }
                    FormRow(label: "Check with", hint: "The asking agent checks Claude Code's requests with Claude and Codex's with Codex, and uses the other one when it is missing or not logged in.") {
                        Picker("Check with", selection: classifierBinding(\.backend)) {
                            Text("The asking agent (Recommended)").tag(RiskCheckBackend.agent.rawValue)
                            Text(CodingAgent.claudeCode.productName).tag(RiskCheckBackend.claude.rawValue)
                            Text(CodingAgent.codex.productName).tag(RiskCheckBackend.codex.rawValue)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .disabled(!checkOn)
                    FormRow(label: "Claude model", hint: "Haiku takes about 5 seconds per check; larger models are slower and use more of your plan. Codex checks with \(model.config.classifier.codexModel), set by classifier.codexModel in config.json.") {
                        Picker("Claude model", selection: Binding(
                            get: { model.config.classifier.model },
                            set: { value in model.update { $0.classifier.model = value } }
                        )) {
                            Text("Haiku").tag("haiku")
                            Text("Sonnet").tag("sonnet")
                            Text("Opus").tag("opus")
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .disabled(!checkOn)
                    FormRow(label: "Stronger approve for critical", hint: "The check rates each action low, medium, high or critical risk. Critical ones take \(strongApproveText) to approve, like calls that are never allowed.") {
                        Toggle("Stronger approve for critical", isOn: classifierBinding(\.criticalNeedsStrongApprove))
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                    .disabled(!checkOn)
                    FormRow(label: "Extra time for high risk", hint: "Added to the time to answer for high and critical risk actions, so there is time to read them.") {
                        Picker("Extra time for high risk", selection: classifierBinding(\.highExtraTime)) {
                            ForEach(Self.extraTimes, id: \.1) { Text($0.0).tag($0.1) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .disabled(!checkOn)
                    FormRow(label: "Extra confirmation on iPhone", hint: "Approve first shows the action, the command and whether it can be undone. For critical, hold it down.") {
                        Picker("Extra confirmation on iPhone", selection: classifierBinding(\.phoneConfirmation)) {
                            Text("High and critical").tag(SeverityRules.PhoneScope.highAndCritical)
                            Text("Critical only").tag(SeverityRules.PhoneScope.critical)
                            Text("Off").tag(SeverityRules.PhoneScope.off)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .disabled(!checkOn)
                }
            }
        }
    }
}

extension NSWindow {
    /// Moves the window to the display under the pointer, unless it is already there
    /// (`WindowPlacement`).
    func moveToPointerDisplay() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) else { return }
        setFrame(WindowPlacement.frame(frame, opening: screen.visibleFrame), display: false)
    }
}

/// sudo approval: whether sudo asks stew, and the command that turns it on or off. Settings
/// does not change it itself: the command needs sudo, and prints each step first. A build
/// without stew's keychain access group cannot approve sudo, so it shows why and no command.
struct SudoSettingsGroup: View {
    let status: SudoStatus

    var body: some View {
        FormGroup(title: "sudo") {
            FormRow(
                label: "Approve sudo in stew",
                hint: status.canApprove
                    ? "sudo shows the command here, and you approve it with Touch ID or your password. Each command asks again. Agents can run sudo without a terminal."
                    : SudoStatus.cannotApproveNote
            ) {
                if !status.canApprove {
                    StatusPill(text: "Not in this build", tone: nil)
                } else {
                    switch status.summary {
                    case .on: StatusPill(text: "On", tone: .green)
                    case .outdated: StatusPill(text: "Needs an update", tone: .orange)
                    case .partly: StatusPill(text: "Partly set up", tone: .orange)
                    case .off: StatusPill(text: "Off", tone: nil)
                    }
                }
            }
            if status.canApprove, status.summary != .off, let fingerprint = status.fingerprint {
                FormRow(
                    label: "Key fingerprint",
                    hint: "The same as stew sudo enable printed when it made this Mac's sudo key."
                ) {
                    Text(verbatim: fingerprint)
                        .font(TypeScale.mono)
                        .foregroundStyle(Palette.text)
                        .textSelection(.enabled)
                }
            }
            if status.canApprove {
                FormRow(label: status.summary == .on ? "Turn off" : "Turn on", hint: hint) {
                    HStack(spacing: 6) {
                        Text(verbatim: command)
                            .font(TypeScale.mono)
                            .foregroundStyle(Palette.text)
                            .textSelection(.enabled)
                        CopyButton(text: command)
                    }
                }
            }
        }
    }

    private var command: String { status.summary == .on ? "stew sudo disable" : "stew sudo enable" }

    private var hint: String {
        if status.summary == .on { return "Run it in Terminal. It takes out what stew sudo enable added, after asking for sudo once." }
        let again = status.keyLost ? " stew now keeps the sudo key in the keychain, so run it once more after this update." : ""
        return "Run it in Terminal. It prints each step, then asks for sudo once to install them." + again
    }
}
