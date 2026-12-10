import AppKit
import SwiftUI
import StewCore

/// A setup step's headline in New York, and the line under it.
private struct StepHeading: View {
    let title: String
    let intro: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(BrandFont.heading(size: 30))
                .tracking(BrandFont.headingTracking(size: 30))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(intro)
                .font(.system(size: 14))
                .foregroundStyle(Palette.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A point made with a tile: what it is, then a line or two about it.
private struct FeatureRow<Icon: View, Detail: View>: View {
    let title: String
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            icon()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(TypeScale.headline).foregroundStyle(Palette.text)
                detail()
                    .font(TypeScale.body)
                    .foregroundStyle(Palette.secondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A push button of the setup steps: its label, with a symbol before it when given.
/// Without a key cap, the label is centered in the panel button's padding.
private struct StepButton: View {
    let title: String
    var symbol: String?
    var role: PanelButtonStyle.Role = .secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title)
            }
            .padding(.trailing, 5)
        }
        .buttonStyle(PanelButtonStyle(role: role))
    }
}

/// Where the panel shows, in words: "top right".
private func positionText(_ position: String) -> String {
    switch position {
    case "top-center": "top center"
    case "top-left": "top left"
    case "bottom-right": "bottom right"
    case "bottom-center": "bottom center"
    case "bottom-left": "bottom left"
    default: "top right"
    }
}

struct SetupWelcome: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var account: AccountModel

    var body: some View {
        let keys = settings.keymap
        VStack(alignment: .leading, spacing: 26) {
            StepHeading(
                title: "Welcome to stew",
                intro: "When Claude Code or Codex needs you, stew shows it in a small panel at the \(positionText(settings.config.position)) of the screen. You answer with a key, from any app."
            )
            VStack(alignment: .leading, spacing: 16) {
                FeatureRow(title: "Answer with a key") {
                    KindTile(symbol: SettingsTab.keys.sidebarSymbol, color: SettingsTab.keys.tile, size: 34)
                } detail: {
                    Text("\(keys[.approve].description) approves and \(keys[.deny].description) denies. The panel never takes the keyboard from what you are typing.")
                }
                FeatureRow(title: "A second look at risky calls") {
                    KindTile(symbol: "exclamationmark.shield.fill", color: .orange, size: 34)
                } detail: {
                    Text("An optional risk check rates each command from low to critical.")
                }
                FeatureRow(title: "Your iPhone too") {
                    KindTile(symbol: "iphone", color: .blue, size: 34)
                } detail: {
                    Text("With stew Pro, requests reach your iPhone while you are away from the Mac.")
                }
            }
            SetupHeardFrom(account: account)
        }
    }
}

/// "Where did you hear about stew?" on the first step, while the answer is fresh: a
/// click on a source answers it. Shown once per Mac, signed in or not; see
/// `HeardFromSetup`.
private struct SetupHeardFrom: View {
    @ObservedObject var account: AccountModel
    /// Decided when the step first shows, so the question stays while it is answered.
    @State private var asks: Bool
    @State private var question = HeardFromQuestion()
    @State private var answered = false

    init(account: AccountModel) {
        self.account = account
        _asks = State(initialValue: account.setupAsksHeardFrom)
        // Settings ▸ Account's question as typed so far, empty unless used there.
        _question = State(initialValue: account.heardFrom)
    }

    var body: some View {
        if asks {
            VStack(alignment: .leading, spacing: 10) {
                Hairline()
                VStack(alignment: .leading, spacing: 3) {
                    Text("Where did you hear about stew?").font(TypeScale.headline).foregroundStyle(Palette.text)
                    Text(HeardFromWording.whyShort)
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(account.signedIn ? "" : HeardFromWording.whereItGoes)
                }
                if answered {
                    Label(HeardFromWording.thanks, systemImage: "checkmark")
                        .font(TypeScale.callout)
                        .foregroundStyle(Palette.secondary)
                        .frame(height: 22)
                } else {
                    HeardFromChips(question: $question, compact: true) {
                        guard let reply = question.reply else { return }
                        account.answerHeardFromInSetup(reply)
                        answered = true
                    }
                }
            }
            .onAppear { account.heardFromShownInSetup() }
        }
    }
}

extension TileColor {
    /// Claude Code's tile in setup: a warm brown, apart from the request kinds.
    static let cocoa = TileColor(top: 0xB98466, bottom: 0x7E4F35)
}

struct SetupAgents: View {
    @ObservedObject var setup: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            StepHeading(
                title: "Connect your agents",
                intro: "stew adds a skill and hooks to each agent, so it asks you through stew. A backup of each settings file is written first."
            )
            VStack(spacing: 12) {
                ForEach(CodingAgent.allCases, id: \.self) { agent in
                    if let state = setup.agent(agent) {
                        AgentCard(state: state, codexHooksDisabled: setup.codexHooksDisabled) {
                            setup.install(agent)
                        } checkAgain: {
                            setup.load()
                        }
                    }
                }
            }
        }
    }
}

/// One agent: its tile, name and settings file, its state, what of stew it has, and
/// the button that sets it up when there is something to do.
private struct AgentCard: View {
    let state: AgentSetup
    let codexHooksDisabled: Bool
    let install: () -> Void
    let checkAgain: () -> Void

    private static let partsInset: CGFloat = 12 + 32 + 12

    var body: some View {
        let agent = state.agent
        GroupedList {
            HStack(spacing: 12) {
                KindTile(symbol: "terminal.fill", color: agent == .claudeCode ? .cocoa : .graphite, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.productName).font(TypeScale.headline).foregroundStyle(Palette.text)
                    Text(SessionResolver.abbreviate(Hooks.hookFilePath(for: agent), home: Paths.home))
                        .font(TypeScale.monoSmall)
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                statusPill
            }
            .padding(12)
            Hairline().padding(.leading, Self.partsInset)
            Group {
                switch state.presence {
                case .configured: configured
                case .commandOnly, .missing: notFound
                }
            }
            .padding(.leading, Self.partsInset)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            if state.needsTrust {
                Notice(.error, "Codex runs these hooks only after you trust them. Open Codex, type /hooks, and trust the stew entries.")
                    .padding([.horizontal, .bottom], 12)
            }
            if agent == .codex, state.hooks != .none, codexHooksDisabled {
                Notice(.error, "Hooks are off in \(SessionResolver.abbreviate(Hooks.codexConfigPath, home: Paths.home)) ([features] hooks = false), so Codex runs none of them.")
                    .padding([.horizontal, .bottom], 12)
            }
        }
    }

    private var statusPill: some View {
        switch state.status {
        case .notFound:
            // An agent with its command but no folder is there, only not run yet.
            StatusPill(text: state.presence == .commandOnly ? "Not installed" : "Not found", tone: nil)
        case .notInstalled:
            StatusPill(text: "Not installed", tone: nil)
        case .partlyInstalled:
            StatusPill(text: "Partly installed", tone: .orange)
        case .needsUpdate:
            StatusPill(text: "Needs an update", tone: .orange)
        case .installed:
            StatusPill(text: "Installed", tone: .green)
        }
    }

    /// The skill and the hooks, each with whether it is in place, then Install when
    /// something is missing.
    private var configured: some View {
        let agent = state.agent
        return VStack(alignment: .leading, spacing: 7) {
            part("Skill", "Lets \(agent.name) ask you through stew", installed: state.skillInstalled ? .yes : .no)
            part(
                "Hooks", agent == .claudeCode ? "Ask you when auto mode blocks a call" : "Ask you before Codex asks for approval",
                installed: state.hooks == .complete ? .yes : state.hooks == .partial ? .older : .no
            )
            if state.canInstall {
                HStack(alignment: .center, spacing: 10) {
                    Hint(installHint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    StepButton(title: state.status == .needsUpdate ? "Update" : "Install", role: .primary, action: install)
                }
                .padding(.top, 4)
            }
        }
    }

    private var installHint: String {
        var parts = ["Changes \(SessionResolver.abbreviate(Hooks.hookFilePath(for: state.agent), home: Paths.home))."]
        if let minimum = state.agent.minimumVersion {
            parts.append("Needs \(state.agent.productName) \(minimum) or later.")
        }
        return parts.joined(separator: " ")
    }

    private enum Installed { case yes, older, no }

    private func part(_ name: String, _ purpose: String, installed: Installed) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                switch installed {
                case .yes: Image(systemName: "checkmark").foregroundStyle(Tone.green.color)
                case .older: Image(systemName: "exclamationmark").foregroundStyle(Tone.orange.color)
                case .no: Image(systemName: "minus").foregroundStyle(Palette.tertiary)
                }
            }
            .font(.system(size: 10, weight: .bold))
            .frame(width: 12)
            .accessibilityLabel(installed == .yes ? "Installed" : installed == .older ? "From an older stew" : "Not installed")
            Text(name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.text)
                .frame(width: 40, alignment: .leading)
            Text(installed == .older ? "\(purpose). From an older stew: update to add what is missing." : purpose)
                .font(TypeScale.callout)
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// No folder for the agent yet: what to do, and Check again.
    private var notFound: some View {
        let location = Setup.skillLocation(for: state.agent)
        let command = state.agent == .claudeCode ? "claude" : "codex"
        let text = state.presence == .commandOnly
            ? "Found the \(command) command, but no \(location.displayFolder) folder yet. Open \(state.agent.productName) once, then check again."
            : "No \(location.displayFolder) folder or \(command) command found. Install \(state.agent.productName), then check again."
        return HStack(alignment: .center, spacing: 10) {
            Text(text)
                .font(TypeScale.callout)
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            StepButton(title: "Check again", symbol: "arrow.clockwise", action: checkAgain)
        }
    }
}

struct SetupTryIt: View {
    @ObservedObject var setup: SetupModel
    @ObservedObject var settings: SettingsModel

    /// The panel's answering keys, by the names Settings ▸ Keys gives them.
    private static let keys: [(HotkeyAction, String)] = [
        (.approve, "Approve or OK"),
        (.deny, "Deny"),
        (.other, "Note or Other…"),
        (.extend, "More time"),
        (.dismiss, "Dismiss"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            StepHeading(title: "Try it", intro: "See a request in the panel and answer it with a key.")
            VStack(alignment: .leading, spacing: 6) {
                GroupedList {
                    HStack(spacing: 12) {
                        KindTile(symbol: "hand.raised.fill", color: .paprika, size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Sample request").font(TypeScale.headline).foregroundStyle(Palette.text)
                            if let outcome = setup.sampleOutcome {
                                StatusPill(text: outcome.label(for: SetupGuide.sampleAgent(setup.agents)), tone: outcome.tone)
                            }
                        }
                        Spacer(minLength: 8)
                        StepButton(title: "Show sample", role: .primary) { setup.showSampleRequest() }
                    }
                    .padding(12)
                }
                Hint("Shows a sample permission request at the \(positionText(settings.config.position)) of the screen. Nothing runs, and no agent gets your answer.")
                    .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Keys").font(TypeScale.label).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
                GroupedList {
                    ForEach(Array(Self.keys.enumerated()), id: \.offset) { index, key in
                        if index > 0 { Hairline().padding(.leading, 12) }
                        keyRow(key.1) { Keycap(shortcut: settings.keymap[key.0]) }
                    }
                    Hairline().padding(.leading, 12)
                    keyRow("Options") {
                        HStack(spacing: 4) {
                            ForEach(Array(settings.keymap.options.enumerated()), id: \.offset) { _, shortcut in Keycap(shortcut: shortcut) }
                        }
                    }
                }
                Hint("They work from any app while a panel shows, and do nothing otherwise. Change them in Settings\u{00A0}▸ Keys.")
                    .padding(.horizontal, 4)
            }
        }
    }

    private func keyRow<Keys: View>(_ name: String, @ViewBuilder keys: () -> Keys) -> some View {
        HStack {
            Text(name).font(TypeScale.body).foregroundStyle(Palette.text)
            Spacer(minLength: 8)
            keys()
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
    }
}

struct SetupPhone: View {
    @ObservedObject var setup: SetupModel
    @ObservedObject var account: AccountModel
    let signedIn: Bool
    /// A subscriber needs no offer of stew Pro here.
    let subscribed: Bool
    let paired: Bool

    /// The trial the server gives a new account. The iPhone app's sign-in names the same
    /// length.
    static let freeTrialDays = 14

    /// The sign-in form takes Return from the footer's Skip once there is something to
    /// send or a code to wait for, so Return in the email field never skips the step.
    static func signInTakesReturn(account: AccountModel, signedIn: Bool) -> Bool {
        guard !signedIn else { return false }
        return account.signIn.pending != nil || account.signIn.phase == .sending || !account.signIn.trimmedEmail.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            StepHeading(
                title: "Answer from your iPhone",
                intro: subscribed
                    ? "Requests reach your iPhone while you are away from the Mac."
                    : "Requests reach your iPhone while you are away from the Mac. The iPhone app is free for \(Self.freeTrialDays) days, no card needed, then part of stew Pro. Everything else in stew is free."
            )
            GroupedList {
                if signedIn {
                    row(
                        symbol: "person.fill", tile: .graphite, name: "Account",
                        status: StatusPill(text: "Signed in", tone: .green),
                        button: "Open Account", hint: nil
                    ) { setup.onOpenSettings?(.account) }
                } else {
                    signInRow
                }
                Hairline().padding(.leading, 56)
                row(
                    symbol: "iphone", tile: .blue, name: "iPhone",
                    status: StatusPill(text: paired ? "Paired" : "Not paired", tone: paired ? .green : nil),
                    button: "Open Remote", hint: "Pair it in Settings\u{00A0}▸ Remote with Pair device."
                ) { setup.onOpenSettings?(.remote) }
            }
        }
    }

    private var problem: String? {
        account.signIn.problem?.message(host: account.host)
    }

    private var takesReturn: Bool {
        Self.signInTakesReturn(account: account, signedIn: signedIn)
    }

    /// Signing in right here, as in Settings\u{00A0}▸ Account: an address, then the code
    /// or the link from the email.
    private var signInRow: some View {
        HStack(alignment: .top, spacing: 12) {
            KindTile(symbol: "person.fill", color: .graphite, size: 32)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Account").font(TypeScale.headline).foregroundStyle(Palette.text)
                    StatusPill(text: "Not signed in", tone: nil)
                }
                .frame(minHeight: 28)
                if account.signIn.pending != nil {
                    codeForm
                } else {
                    emailForm
                }
                if let problem {
                    Notice(.error, problem)
                }
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var emailForm: some View {
        let sending = account.signIn.phase == .sending
        HStack(spacing: 8) {
            TextField("Email", text: $account.signIn.email, prompt: Text(verbatim: "you@example.com"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .textContentType(.emailAddress)
                .disabled(sending)
            returnButton(sending ? "Sending…" : "Send sign-in email") { account.sendEmail() }
                .disabled(!account.signIn.canSend)
        }
        Hint("The first sign-in creates your account and starts the free trial. stew emails you a code and a link, no password.")
    }

    @ViewBuilder
    private var codeForm: some View {
        let checking = account.signIn.isCheckingCode
        let wrongCode: Bool = {
            if case .wrongCode = account.signIn.problem { return true }
            return false
        }()
        HStack(spacing: 8) {
            Text("Sent to \(account.signIn.sentTo ?? account.signIn.trimmedEmail)")
                .font(TypeScale.body)
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            StepButton(title: "Use another email") { account.useAnotherEmail() }
        }
        HStack(spacing: 8) {
            DigitsField(digits: $account.code, mismatch: wrongCode, onSubmit: account.submitCode)
                .onChange(of: account.code) { account.codeEdited() }
                .disabled(checking || account.signIn.codesLocked)
            Spacer(minLength: 8)
            returnButton("Sign in") { account.submitCode() }
                .disabled(account.code.count != 6 || checking || account.signIn.codesLocked)
        }
        Hint("Click the link in the email, or type the 6-digit code from it here.")
        AccountProgress(text: checking ? "Checking the code…" : "Waiting for you to click the link…")
    }

    /// The form's own button, which takes Return while the form does.
    @ViewBuilder
    private func returnButton(_ title: String, action: @escaping () -> Void) -> some View {
        let button = ActionButton(title: title, shortcut: takesReturn ? Shortcut(modifiers: [], key: .special(.return)) : nil, role: .primary, action: action)
        if takesReturn {
            button.keyboardShortcut(.defaultAction)
        } else {
            button
        }
    }

    private func row(symbol: String, tile: TileColor, name: String, status: StatusPill, button: String, hint: String?, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            KindTile(symbol: symbol, color: tile, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(name).font(TypeScale.headline).foregroundStyle(Palette.text)
                    status
                    Spacer(minLength: 8)
                    StepButton(title: button, action: action)
                }
                if let hint { Hint(hint) }
            }
        }
        .padding(12)
    }
}

struct SetupDone: View {
    @ObservedObject var settings: SettingsModel

    private static let help = URL(string: "https://stewcli.com/help")!

    var body: some View {
        let iconShown = settings.config.menuBar
        VStack(alignment: .leading, spacing: 26) {
            StepHeading(title: "stew is ready", intro: "stew runs in the background and shows the panel when an agent asks.")
            VStack(alignment: .leading, spacing: 16) {
                FeatureRow(title: iconShown ? "The menu bar icon" : "The menu bar icon is hidden") {
                    StewMark(size: 34, flat: true)
                } detail: {
                    Text(iconShown
                        ? "Click it for what waits for you. Right-click it for History, Settings and Pause."
                        : "It shows only while something needs you. Turn it on with Show in menu bar in Settings\u{00A0}▸ General.")
                }
                FeatureRow(title: "Settings") {
                    KindTile(symbol: "gearshape.fill", color: .graphite, size: 34)
                } detail: {
                    Text(iconShown
                        ? "Click the icon, then Settings. Opening Stew.app again, or running stew settings, also opens it."
                        : "Open Stew.app again, or run stew settings.")
                }
                FeatureRow(title: "This setup") {
                    KindTile(symbol: "list.bullet", color: .teal, size: 34)
                } detail: {
                    Text(iconShown ? "Right-click the icon, then Set up stew, or use Settings\u{00A0}▸ General." : "Settings\u{00A0}▸ General ▸ Set up stew.")
                }
                FeatureRow(title: "Help") {
                    KindTile(symbol: "questionmark", color: .blue, size: 34)
                } detail: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Guides and answers to common questions.")
                        Link("stewcli.com/help", destination: Self.help)
                            .foregroundStyle(Palette.paprikaText)
                    }
                }
            }
        }
    }
}
