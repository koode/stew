import AppKit
import SwiftUI
import StewCore

extension SetupStep {
    /// The step's name, for the step dots.
    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .agents: "Agents"
        case .tryIt: "Try it"
        case .phone: "iPhone"
        case .done: "Done"
        }
    }
}

/// The setup window's state: the step on screen, what each agent has of stew, and how
/// the sample request ended.
final class SetupModel: ObservableObject {
    @Published var step: SetupStep = .welcome
    @Published private(set) var agents: [AgentSetup] = []
    /// `[features] hooks = false` in Codex's config.toml: Codex runs no hooks at all.
    @Published private(set) var codexHooksDisabled = false
    @Published private(set) var sampleOutcome: HistoryEntry.Outcome?
    @Published private(set) var error: String?
    /// Shows the sample request in the panel; the closure gets its answer.
    var onShowSample: ((StewRequest, @escaping (StewResponse) -> Void) -> Void)?
    var onOpenSettings: ((SettingsTab) -> Void)?
    /// Done on the last step: closes the window.
    var onDone: (() -> Void)?
    /// Set for `stew snapshot`: reloading keeps the sample agents.
    private var isSample = false

    func load() {
        guard !isSample else { return }
        agents = CodingAgent.allCases.map(Setup.agentSetup)
        codexHooksDisabled = CodexConfig.hooksDisabled(toml: (try? String(contentsOfFile: Hooks.codexConfigPath, encoding: .utf8)) ?? "")
    }

    /// Shows these states without reading the agents' files, for `stew snapshot`.
    func showSample(step: SetupStep, agents: [AgentSetup] = [], codexHooksDisabled: Bool = false, sampleOutcome: HistoryEntry.Outcome? = nil) {
        isSample = true
        self.step = step
        self.agents = agents
        self.codexHooksDisabled = codexHooksDisabled
        self.sampleOutcome = sampleOutcome
    }

    func agent(_ agent: CodingAgent) -> AgentSetup? {
        agents.first { $0.agent == agent }
    }

    func install(_ agent: CodingAgent) {
        do {
            try Setup.installAgent(agent)
            error = nil
        } catch {
            self.error = "Could not install for \(agent.productName): \(error)"
        }
        load()
    }

    func showSampleRequest() {
        let request = SetupGuide.sampleRequest(agent: SetupGuide.sampleAgent(agents))
        onShowSample?(request) { [weak self] response in
            self?.sampleOutcome = HistoryEntry.outcome(of: response)
        }
    }

    /// Timing out is not trying it: the user never answered.
    var sampleAnswered: Bool { sampleOutcome.map { $0 != .timedOut } ?? false }

    func isDone(_ step: SetupStep, phonePaired: Bool) -> Bool {
        SetupGuide.isDone(step, agents: agents, sampleAnswered: sampleAnswered, phonePaired: phonePaired)
    }
}

/// The setup window: a normal window, so it takes the keyboard only when the user opens
/// it. When stew opens it by itself at start, it comes up without taking the keyboard
/// from the app in front, as the panel does.
final class SetupWindowController: NSObject, NSWindowDelegate {
    private let setup = SetupModel()
    private let settings = SettingsModel()
    private var window: NSWindow?

    init(onSaved: @escaping () -> Void, onShowSample: @escaping (StewRequest, @escaping (StewResponse) -> Void) -> Void, onOpenSettings: @escaping (SettingsTab) -> Void) {
        super.init()
        settings.onSaved = onSaved
        setup.onShowSample = onShowSample
        setup.onOpenSettings = onOpenSettings
        setup.onDone = { [weak self] in self?.window?.close() }
    }

    /// The size the window opens at.
    static let size = CGSize(width: 780, height: 620)

    /// `activate` is true for the user's own action (the menu, Settings, opening
    /// Stew.app). False at start: the window shows behind the app the user works in.
    func show(activate: Bool) {
        settings.load()
        setup.load()
        let opening = window?.isVisible != true
        if opening { setup.step = .welcome }
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: Self.size),
                styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Set up stew"
            // The illustration runs up under the traffic lights; the title stays for the
            // Window menu and VoiceOver, not drawn.
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: SetupView(setup: setup, settings: settings))
            window.center()
            self.window = window
        }
        // As Settings: a closed window opens on the display the person clicked on.
        if opening { window?.moveToPointerDisplay() }
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            // macOS can turn the activation down; the window still comes in front.
            window?.orderFrontRegardless()
        } else {
            window?.orderFrontRegardless()
        }
        NotificationCenter.default.post(name: .stewWindowShown, object: window)
    }

    /// Closing the window, also before the last step, means the user has seen it, so it
    /// no longer opens by itself.
    func windowWillClose(_ notification: Notification) {
        // Settings may have changed the file since this window loaded it.
        settings.load()
        guard !settings.config.setup.completed else { return }
        settings.update { $0.setup.completed = true }
    }

    /// The agents may change while the window is open, such as Codex installed meanwhile.
    func windowDidBecomeKey(_ notification: Notification) {
        setup.load()
    }
}


/// The setup window's content: the step's illustration on the left, the step on the
/// right, and a footer with the step dots and the way on.
struct SetupView: View {
    @ObservedObject var setup: SetupModel
    @ObservedObject var settings: SettingsModel
    /// Observed, so the iPhone step follows its sign-in as it goes.
    @ObservedObject var account: AccountModel = .shared
    var link: PhoneLink = .shared
    /// Signed in and paired, for `stew snapshot`.
    var phoneSample: (signedIn: Bool, subscribed: Bool, paired: Bool)?
    @StateObject private var sample = SetupPanelSample()

    static let illustrationWidth: CGFloat = 300

    var body: some View {
        HStack(spacing: 0) {
            SetupIllustration(step: setup.step, sample: sample.coordinator)
                .frame(width: Self.illustrationWidth)
                .frame(maxHeight: .infinity)
                .clipped()
            VStack(spacing: 0) {
                ScrollView {
                    pane
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 36)
                        .padding(.top, 48)
                        .padding(.bottom, 20)
                }
                .scrollBounceBehavior(.basedOnSize)
                if let error = setup.error ?? settings.error {
                    Notice(.error, error)
                        .padding(.horizontal, 36)
                        .padding(.bottom, 14)
                }
                Hairline()
                footer
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.panel)
        }
        .ignoresSafeArea()
        .tint(Palette.paprika)
        .frame(minWidth: 720, minHeight: 540)
    }

    private var phoneState: (signedIn: Bool, subscribed: Bool, paired: Bool) {
        phoneSample ?? (account.signedIn, account.account?.plan.isSubscribed == true, !link.paired.isEmpty)
    }

    @ViewBuilder
    private var pane: some View {
        switch setup.step {
        case .welcome: SetupWelcome(settings: settings, account: account)
        case .agents: SetupAgents(setup: setup)
        case .tryIt: SetupTryIt(setup: setup, settings: settings)
        case .phone: SetupPhone(setup: setup, account: account, signedIn: phoneState.signedIn, subscribed: phoneState.subscribed, paired: phoneState.paired)
        case .done: SetupDone(settings: settings)
        }
    }

    /// The step dots, then Set up later on the first step, Back, and the way on: Skip
    /// while a step's work is not done, Continue once it is, Done on the last step.
    private var footer: some View {
        HStack(spacing: 8) {
            StepDots(current: setup.step) { step in
                step == setup.step ? .current : (setup.isDone(step, phonePaired: phoneState.paired) || (step == .welcome) ? .done : .ahead)
            } select: { step in
                setup.step = step
            }
            Spacer(minLength: 12)
            if setup.step == .welcome {
                Button("Set up later") { setup.onDone?() }
                    .buttonStyle(QuietButtonStyle())
                    .help("Closes this window. Set up stew… in the menu bar icon's menu opens it again.")
            }
            if let previous = setup.step.previous {
                ActionButton(title: "Back", shortcut: Shortcut(modifiers: .command, key: .character("["))) { setup.step = previous }
                    .keyboardShortcut("[", modifiers: .command)
            }
            if let next = setup.step.next {
                let button = ActionButton(title: skips ? "Skip" : "Continue", shortcut: signInTakesReturn ? nil : Shortcut(modifiers: [], key: .special(.return)), role: .primary) { setup.step = next }
                if signInTakesReturn {
                    button
                } else {
                    button.keyboardShortcut(.defaultAction)
                }
            } else {
                ActionButton(title: "Done", shortcut: Shortcut(modifiers: [], key: .special(.return)), role: .primary) { setup.onDone?() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 60)
    }

    /// The iPhone step's sign-in form has Return while it has something to send.
    private var signInTakesReturn: Bool {
        setup.step == .phone && SetupPhone.signInTakesReturn(account: account, signedIn: phoneState.signedIn)
    }

    /// A step with work to do that is not done yet.
    private var skips: Bool {
        switch setup.step {
        case .welcome, .done: false
        case .agents, .tryIt, .phone: !setup.isDone(setup.step, phonePaired: phoneState.paired)
        }
    }
}

/// The sample request of the Try it step, drawn with the panel's own views in the
/// illustration: a request to look at, not to answer. It has no keys or clock.
final class SetupPanelSample: ObservableObject {
    let coordinator = Coordinator()

    init() {
        let item = Item(request: SetupGuide.sampleRequest(agent: .claudeCode), connection: nil)
        coordinator.showPreview(item, mode: .late(ended: ""))
        // The panel's own header, with its close key, rather than History's.
        coordinator.historyPreview = nil
    }
}

/// Where the user is in setup: a dot per step, the current one long and in paprika. A
/// click on a dot goes to its step.
private struct StepDots: View {
    enum State { case current, done, ahead }

    let current: SetupStep
    let state: (SetupStep) -> State
    let select: (SetupStep) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SetupStep.allCases, id: \.self) { step in
                let state = state(step)
                Button { select(step) } label: {
                    Capsule()
                        .fill(state == .current ? Palette.paprika : Palette.strongHairline)
                        .frame(width: state == .current ? 20 : 7, height: 7)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(step.title)
                .accessibilityLabel("Step \((SetupStep.allCases.firstIndex(of: step) ?? 0) + 1), \(step.title)")
                // A done step's dot looks like the others: VoiceOver still says it.
                .accessibilityValue(state == .done ? "Done" : "")
                .accessibilityAddTraits(state == .current ? .isSelected : [])
            }
        }
    }
}

/// A text-only button for a way out, such as Set up later: no surface until pressed.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 10)
            .frame(height: Spacing.buttonHeight)
            .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous).fill(configuration.isPressed ? Palette.hover : .clear))
            .contentShape(Rectangle())
            .fixedSize()
    }
}
