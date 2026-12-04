import SwiftUI
import StewCore
import StewLink

/// This Mac shows a code for another Mac, the way `stew pair code` does: the other Mac
/// enters it, this Mac takes the six digits that Mac shows, and that Mac's panel then
/// allows this one, so requests go both ways.
struct MacHostPairing: View {
    let phase: MacPairingSteps.HostPhase
    let code: PairingCode?
    let expires: Date?
    /// The other Mac that joined, while its digits are due.
    let confirming: MacPairing?
    /// The other Mac's name, once it joined.
    let peerName: String?
    @ObservedObject var link: PhoneLink
    let onCancel: () -> Void
    @State private var digits: String
    @State private var mismatch: Bool

    init(
        phase: MacPairingSteps.HostPhase, code: PairingCode?, expires: Date?, confirming: MacPairing?, peerName: String?,
        link: PhoneLink, digits: String = "", mismatch: Bool = false, onCancel: @escaping () -> Void
    ) {
        self.phase = phase
        self.code = code
        self.expires = expires
        self.confirming = confirming
        self.peerName = peerName
        self.link = link
        self.onCancel = onCancel
        _digits = State(initialValue: digits)
        _mismatch = State(initialValue: mismatch)
    }

    private var peer: String { peerName ?? "the other Mac" }

    var body: some View {
        let progress = MacPairingSteps.host(phase)
        PairingLayout {
            PairingStep(number: 1, progress: progress[0], title: "Open stew Settings ▸ Remote on the other Mac, then Pair device ▸ Another Mac ▸ Enter a code.")
            PairingStep(number: 2, progress: progress[1], title: phase == .waiting ? "Paste this code there." : "\(peerName ?? "The other Mac") entered the code.") {
                if phase == .waiting { codeBoxes }
            }
            PairingStep(number: 3, progress: progress[2], title: "Type the six digits \(peer) shows.") {
                if phase == .confirming {
                    DigitsField(digits: $digits, mismatch: mismatch, onSubmit: confirm)
                        .onChange(of: digits) { mismatch = false }
                    if mismatch {
                        Notice(.error, "These digits do not match. Check \(peer) again, or reject if it shows none.")
                    } else {
                        Hint("If \(peer) shows no digits, reject: someone else may have used the code.")
                    }
                }
            }
            PairingStep(number: 4, progress: progress[3], title: "On \(peer), allow this Mac in the stew panel.") {
                if phase == .paired {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Hint("Waiting for \(peer) to allow requests both ways.")
                    }
                }
            }
        } footer: {
            switch phase {
            case .waiting:
                if let expires { PairingCountdown(expires: expires) }
                Spacer()
                FormButton("Cancel", action: onCancel)
            case .confirming:
                Spacer()
                FormButton("Reject", role: .destructive, action: onCancel)
                FormButton("Confirm", role: .primary, action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(digits.count != 6)
            case .paired:
                Spacer()
                FormButton("Cancel", action: onCancel)
            }
        }
    }

    @ViewBuilder
    private var codeBoxes: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let code {
                CommandBox(command: code.text, label: "Pairing code", shell: false, scrolls: false, concealed: true, shareLink: code.inviteLink)
                CommandBox(command: "stew pair '\(code.text)'", label: "Or in Terminal on the other Mac", scrolls: false, concealed: true, oneLine: true)
                Hint("The code works once. Share sends a link that opens stew on the other Mac. A copied code leaves the clipboard after a minute; Universal Clipboard brings it to the other Mac.")
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Hint("Making a code…")
                }
            }
        }
    }

    private func confirm() {
        guard digits.count == 6, let confirming else { return }
        if !link.confirm(confirming.pairingId, digits: digits) { mismatch = true }
    }
}

/// This Mac enters another Mac's code, the way `stew pair CODE` does: it shows six digits
/// to type on that Mac, and this Mac's panel asks to allow that Mac.
struct MacJoinPairing: View {
    let phase: MacPairingSteps.JoinPhase
    @Binding var codeText: String
    let joining: MacJoining?
    /// Why the code did not work, under the field.
    let error: String?
    let onJoin: () -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    private var peer: String { joining?.macName ?? "the other Mac" }

    var body: some View {
        let progress = MacPairingSteps.join(phase)
        PairingLayout {
            PairingStep(number: 1, progress: progress[0], title: joining == nil ? "Paste the code the other Mac shows." : "Entered the code from \(peer).") {
                if joining == nil {
                    TextField("Pairing code", text: $codeText, prompt: Text(verbatim: "stew://pair?code=…"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .onSubmit(onJoin)
                        .onAppear { focused = true }
                    if let error {
                        Notice(.error, error)
                    } else {
                        Hint(Text(InlineCode.attributed("On the other Mac, open stew Settings ▸ Remote, then Pair device ▸ Another Mac ▸ Show a code. Or run `stew pair code` there.")))
                    }
                }
            }
            PairingStep(number: 2, progress: progress[1], title: joining == nil ? "Type the six digits shown here on the other Mac." : "On \(peer), type these six digits.") {
                if let joining {
                    DigitsDisplay(digits: joining.digits)
                    Hint(phase == .registering ? "Reaching the relay…" : "\(peer) asks for them in Settings and in its panel.")
                }
            }
            PairingStep(number: 3, progress: progress[2], title: "Allow \(peer) in the stew panel on this Mac.") {
                switch phase {
                case .joined: Hint("The panel asks whether \(peer) may answer this Mac's requests too.")
                case .approved: Hint("Allowed. Waiting for the digits on \(peer).")
                case .entering, .registering: EmptyView()
                }
            }
        } footer: {
            Spacer()
            FormButton("Cancel", action: onCancel)
            if joining == nil {
                FormButton("Pair", role: .primary, action: onJoin)
                    .keyboardShortcut(.defaultAction)
                    .disabled(codeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
