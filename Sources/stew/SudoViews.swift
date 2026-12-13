import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import StewCore
import SwiftUI

/// Runs the Touch ID or password match for one sudo request and signs with it. Each attempt
/// gets a fresh `LAContext` that allows no reuse of an earlier match; a match signs once, and
/// its context is invalidated right after.
///
/// Touch ID runs in Apple's embedded view inside the panel. Its evaluation starts only once that
/// view is in the panel's window, so macOS shows it there and no system dialog. The password
/// runs in the system dialog, which takes the keyboard: the user asked for it.
final class SudoAuthPrompt: ObservableObject {
    @Published private(set) var machine: SudoAuthMachine
    /// The context the embedded view shows, while Touch ID waits for a finger.
    @Published private(set) var context: LAContext?
    /// Signs the challenge with the matched context; false when it could not.
    var onSign: ((LAContext) -> Bool)?
    /// The Touch ID box was clicked.
    var onTouchIDStarted: (() -> Void)?
    private var contextAttempt = 0
    private var evaluatedAttempt = 0
    private let touchIDAvailable: Bool

    static let reason = "approve a sudo command"

    init(touchIDAvailable: Bool) {
        self.touchIDAvailable = touchIDAvailable
        machine = SudoAuthMachine(touchIDAvailable: touchIDAvailable)
    }

    /// Whether this Mac can match a finger now.
    static var touchIDAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    var phase: SudoAuthMachine.Phase { machine.phase }

    func startTouchID() { run(machine.startTouchID()) }

    func startPassword() { run(machine.startPassword()) }

    func disappear() { run(machine.disappear()) }

    /// The embedded view shows `shown` in a window: start the evaluation it belongs to.
    func viewReady(_ shown: LAContext) {
        guard shown === context, machine.phase == .scanning, evaluatedAttempt != contextAttempt else { return }
        evaluatedAttempt = contextAttempt
        evaluate(shown, policy: .deviceOwnerAuthenticationWithBiometrics, attempt: contextAttempt)
    }

    private func evaluate(_ context: LAContext, policy: LAPolicy, attempt: Int) {
        context.evaluatePolicy(policy, localizedReason: Self.reason) { [weak self] matched, error in
            let result = matched ? SudoAuthResult.matched : Self.result(for: error)
            DispatchQueue.main.async {
                guard let self else { return }
                self.run(self.machine.evaluationFinished(result, attempt: attempt, touchIDAvailable: self.touchIDAvailable))
            }
        }
    }

    /// The Mac's password, and nothing else: `.deviceOwnerAuthentication` would also take an
    /// Apple Watch, which the sudo key does not allow. Evaluating an access control that
    /// asks only for the password gives the context the credential the key's
    /// "biometry or password" access control takes.
    private func evaluatePassword(_ context: LAContext, attempt: Int) {
        guard let access = try? SudoKey.passwordOnlyAccessControl() else {
            run(machine.evaluationFinished(.failed, attempt: attempt, touchIDAvailable: touchIDAvailable))
            return
        }
        context.evaluateAccessControl(access, operation: .useKeySign, localizedReason: Self.reason) { [weak self] matched, error in
            let result = matched ? SudoAuthResult.matched : Self.result(for: error)
            DispatchQueue.main.async {
                guard let self else { return }
                self.run(self.machine.evaluationFinished(result, attempt: attempt, touchIDAvailable: self.touchIDAvailable))
            }
        }
    }

    private func run(_ effects: [SudoAuthEffect]) {
        for effect in effects {
            switch effect {
            case .evaluateTouchID(let attempt):
                context?.invalidate()
                context = Self.freshContext()
                contextAttempt = attempt
                onTouchIDStarted?()
            case .evaluatePassword(let attempt):
                context?.invalidate()
                let passwordContext = Self.freshContext()
                context = nil
                passwordContextHeld = passwordContext
                contextAttempt = attempt
                evaluatePassword(passwordContext, attempt: attempt)
            case .cancel(let attempt):
                guard attempt == contextAttempt else { continue }
                context?.invalidate()
                context = nil
                passwordContextHeld?.invalidate()
                passwordContextHeld = nil
            case .sign(let attempt):
                guard attempt == contextAttempt, let matched = context ?? passwordContextHeld else { continue }
                let signed = onSign?(matched) ?? false
                // The match was for this one signature.
                matched.invalidate()
                context = nil
                passwordContextHeld = nil
                machine.signingFinished(succeeded: signed, attempt: attempt, touchIDAvailable: touchIDAvailable)
            }
        }
        objectWillChange.send()
    }

    /// The password dialog's context, which no view shows.
    private var passwordContextHeld: LAContext?

    static func freshContext() -> LAContext {
        let context = LAContext()
        // Every sudo command needs its own match: no earlier unlock or Touch ID counts.
        context.touchIDAuthenticationAllowableReuseDuration = 0
        return context
    }

    static func result(for error: Error?) -> SudoAuthResult {
        guard let error = error as? LAError else { return .failed }
        switch error.code {
        case .userCancel, .userFallback: return .userCancelled
        case .appCancel: return .appCancelled
        case .systemCancel: return .systemCancelled
        case .biometryLockout: return .lockedOut
        case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet: return .notAvailable
        default: return .failed
        }
    }
}

/// The rows of a sudo request under its command: sudo's own options, who runs it, where and
/// from what.
struct SudoRows: View {
    let challenge: SudoChallenge

    var body: some View {
        let invocation = challenge.invocation
        if !invocation.options.isEmpty || !invocation.environment.isEmpty {
            InspectorRow(label: "sudo options") {
                Text(verbatim: ShellQuote.collapsingSpaces(ShellQuote.join(invocation.options + invocation.environment)))
                    .font(TypeScale.mono).fixedSize(horizontal: false, vertical: true).lineLimit(3)
            }
        }
        if !invocation.isUnparsed {
            InspectorRow(label: "Runs as") { Text(verbatim: invocation.target + (invocation.group.map { ", group \($0)" } ?? "")) }
        }
        InspectorRow(label: "Asked by") {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: challenge.parents.isEmpty ? challenge.user : "\(challenge.user), from \(challenge.parentLine)")
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(3)
                // Any program can give itself any name, so these say who asked only if
                // nothing on this Mac is pretending.
                if !challenge.parents.isEmpty {
                    Text("Process names, as each process named itself. Not verified.")
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        InspectorRow(label: "Terminal") {
            Text(verbatim: challenge.tty.isEmpty ? "None: no one types a password here" : challenge.tty)
                .foregroundStyle(challenge.tty.isEmpty ? Palette.secondary : Palette.text)
        }
    }
}

/// What changes what a sudo command runs beyond its words: -E, NAME=value, -s and its shell,
/// -D, a program sudo will not find, options stew cannot read. Each shows as a warning line
/// under the command.
struct SudoWarnings: View {
    let lines: [String]

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Label { Text(verbatim: line) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                        .font(TypeScale.caption)
                        .foregroundStyle(Tone.orange.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Approving a sudo request: the Touch ID box, the password button and Deny. No key approves
/// it; only a match does.
struct SudoControls: View {
    @ObservedObject var item: Item
    @ObservedObject var prompt: SudoAuthPrompt
    @ObservedObject var coordinator: Coordinator
    var interactive: Bool

    var body: some View {
        let keymap = coordinator.keymap
        let busy = prompt.phase == .signing || prompt.phase == .password
        VStack(alignment: .leading, spacing: 8) {
            if prompt.phase != .touchIDUnavailable {
                SudoTouchIDBox(prompt: prompt, drawsEmbeddedView: interactive)
                    .disabled(busy)
            }
            if let message = prompt.machine.message {
                Text(message)
                    .font(TypeScale.caption)
                    .foregroundStyle(Tone.orange.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                ActionButton(title: "Deny", shortcut: keymap[.deny]) { coordinator.perform(.deny) }
                Spacer(minLength: 8)
                ActionButton(
                    title: prompt.phase == .password ? "Waiting for password…" : "Use password",
                    shortcut: nil,
                    role: prompt.phase == .touchIDUnavailable ? .primary : .secondary
                ) { prompt.startPassword() }
                .disabled(busy)
            }
            Hint("stew asks again for every sudo command.")
        }
        .onDisappear { prompt.disappear() }
    }
}

/// The Touch ID box: stew's fingerprint until it is clicked, then Apple's embedded view,
/// which waits for the finger.
struct SudoTouchIDBox: View {
    @ObservedObject var prompt: SudoAuthPrompt
    /// Off in snapshots, which have no real window for Apple's view.
    var drawsEmbeddedView: Bool
    @State private var hovering = false

    var body: some View {
        let scanning = prompt.phase == .scanning
        let shape = RoundedRectangle(cornerRadius: Radius.box, style: .continuous)
        Button { prompt.startTouchID() } label: {
            HStack(spacing: 12) {
                ZStack {
                    if drawsEmbeddedView, scanning, let context = prompt.context {
                        EmbeddedTouchIDView(authenticationContext: context) { shown in prompt.viewReady(shown) }
                    } else {
                        Image(systemName: "touchid")
                            .font(.system(size: 26, weight: .regular))
                            .foregroundStyle(scanning ? Palette.paprikaText : Palette.text)
                    }
                }
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Approve with Touch ID")
                        .font(TypeScale.headline)
                        .foregroundStyle(Palette.text)
                    Text(status)
                        .font(TypeScale.callout)
                        .foregroundStyle(Palette.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(shape.fill(hovering && !scanning ? Palette.hover : Palette.field))
            .overlay(shape.strokeBorder(scanning ? Palette.paprika : Palette.controlStroke, lineWidth: scanning ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in hovering = inside }
        .accessibilityLabel("Approve with Touch ID")
        .accessibilityValue(status)
    }

    private var status: String {
        switch prompt.phase {
        case .ready, .touchIDUnavailable: "Click, then touch the sensor."
        case .scanning: "Touch the sensor."
        case .password: "Waiting for your password."
        case .signing, .done: "Approving…"
        }
    }
}

/// Apple's embedded Touch ID view for one context.
private struct EmbeddedTouchIDView: NSViewRepresentable {
    let authenticationContext: LAContext
    let onReady: (LAContext) -> Void

    func makeNSView(context _context: Context) -> EmbeddedTouchIDHost {
        EmbeddedTouchIDHost()
    }

    func updateNSView(_ host: EmbeddedTouchIDHost, context _context: Context) {
        host.onReady = onReady
        host.show(authenticationContext)
    }
}

/// Holds the `LAAuthenticationView` of the current context and says when it is in a window:
/// an evaluation started before that would show the system dialog instead.
private final class EmbeddedTouchIDHost: NSView {
    var onReady: ((LAContext) -> Void)?
    private var shown: LAContext?
    private var announced: LAContext?

    func show(_ context: LAContext) {
        if context !== shown {
            subviews.forEach { view in view.removeFromSuperview() }
            let view = LAAuthenticationView(context: context, controlSize: .regular)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setAccessibilityElement(false)
            addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: centerXAnchor),
                view.centerYAnchor.constraint(equalTo: centerYAnchor),
                view.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
                view.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor),
            ])
            shown = context
        }
        announceIfReady()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        announceIfReady()
    }

    private func announceIfReady() {
        guard window != nil, let shown, shown !== announced else { return }
        announced = shown
        // After this layout pass, so the view is on screen when the evaluation starts.
        DispatchQueue.main.async { [weak self] in self?.onReady?(shown) }
    }
}
