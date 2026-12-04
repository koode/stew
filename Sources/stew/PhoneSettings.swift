import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import StewCore
import StewLink

/// A paired iPhone in Settings ▸ Remote's device list.
struct PairedPhoneRow: View {
    let pairing: MacPairing
    let status: RelayConnection.Status?
    /// Sends a test notification; false when it could not go.
    let onTest: () -> Bool
    let onUnpair: () -> Void
    /// Opens Settings ▸ Account, where the plan is.
    let onPlan: () -> Void
    /// Set for a few seconds after Send test, so the button says what happened.
    @State private var testSent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                KindTile(symbol: RemoteDeviceLook.iPhoneSymbol, color: RemoteDeviceLook.iPhoneTile, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pairing.phoneName ?? "iPhone")
                        .font(TypeScale.bodyMedium)
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Paired \(DateText.moment(pairing.pairedAt ?? pairing.createdAt))")
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                RelayStatusPill(status: status)
                if neededPlan != nil {
                    FormButton("Open Account", action: onPlan)
                } else {
                    FormButton(testSent ? "Sent" : "Send test") {
                        guard onTest() else { return }
                        testSent = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { testSent = false }
                    }
                    .disabled(!isConnected || testSent)
                }
                FormButton("Unpair", role: .destructive, action: onUnpair)
            }
            if let note = RelayStatusPill.note(status) {
                Hint(note).padding(.leading, 38)
            }
        }
    }

    private var isConnected: Bool {
        if case .connected = status { return true }
        return false
    }

    private var neededPlan: RelayPlanRequired? {
        if case .stopped(.planRequired(let plan)) = status { return plan }
        return nil
    }
}

/// What stew says while a relay needs a newer stew (`RelayVersionGate`), in the menu bar
/// popover and in Settings ▸ Remote.
enum RelayNeedsVersionNotice {
    static let button = "Update now"

    static func text(_ minimumVersion: String) -> String {
        "This version of stew is too old for the relay. Update to \(minimumVersion) or later."
    }
}

/// The relay link of a paired device as a status pill, and what to do about a link that
/// is not up, for under the row.
struct RelayStatusPill: View {
    let status: RelayConnection.Status?

    var body: some View {
        switch status {
        case .connected: StatusPill(text: "Connected", tone: .green)
        case .failed: StatusPill(text: "Relay unreachable", tone: .orange)
        case .refused: StatusPill(text: "Relay refused this Mac", tone: .orange)
        case .stopped(.unsupportedProtocol), .tooOld: StatusPill(text: "Update stew", tone: .orange)
        case .stopped(.planRequired): StatusPill(text: "Plan needed", tone: .orange)
        case .stopped: StatusPill(text: "Pairing gone", tone: .orange)
        case .connecting, nil: StatusPill(text: "Connecting…", tone: nil)
        }
    }

    static func note(_ status: RelayConnection.Status?) -> String? {
        switch status {
        case .failed: "stew keeps retrying."
        case .refused: "Check that this Mac's clock is right. stew keeps retrying."
        case .stopped(.unsupportedProtocol), .tooOld: "The relay needs a newer stew."
        case .stopped(.planRequired(let plan)): "\(plan.message) stew connects again once your plan reaches the relay."
        case .stopped: "The relay no longer knows this pairing. Unpair, then pair again."
        case .connected, .connecting, nil: nil
        }
    }
}

/// The numbered steps of pairing, beside a square tile for an iPhone: the QR code while
/// the Mac waits for a phone, the phone once one has scanned it. Pairing another Mac has
/// no tile: its steps take the whole width.
struct PairingLayout<Tile: View, Steps: View, Footer: View>: View {
    @ViewBuilder var tile: Tile
    @ViewBuilder var steps: Steps
    @ViewBuilder var footer: Footer

    static var tileSize: CGFloat { 196 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 22) {
                if Tile.self != EmptyView.self {
                    tile.frame(width: Self.tileSize, height: Self.tileSize)
                }
                VStack(alignment: .leading, spacing: 16) { steps }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Hairline()
            HStack(spacing: 8) { footer }
        }
        .padding(.vertical, 8)
    }
}

/// One numbered step. Done steps show a plain checkmark in place of the number.
struct PairingStep<Content: View>: View {
    typealias Progress = PairingStepProgress

    let number: Int
    let progress: Progress
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            badge
                .frame(width: 20, height: 20)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
            VStack(alignment: .leading, spacing: 7) {
                Text(title)
                    .font(progress == .active ? TypeScale.headline : TypeScale.body)
                    .foregroundStyle(progress == .upcoming ? Palette.secondary : Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch progress {
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.paprika)
        case .active:
            Text("\(number)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.onPaprika)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Palette.paprika))
        case .upcoming:
            Text("\(number)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.secondary)
                .frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(Palette.secondary.opacity(0.5)))
        }
    }
}

extension PairingLayout where Tile == EmptyView {
    init(@ViewBuilder steps: () -> Steps, @ViewBuilder footer: () -> Footer) {
        self.init(tile: { EmptyView() }, steps: steps, footer: footer)
    }
}

extension PairingStep where Content == EmptyView {
    init(number: Int, progress: Progress, title: String) {
        self.init(number: number, progress: progress, title: title, content: { EmptyView() })
    }
}

/// The QR code, and the same code as text to copy, while the Mac waits for a phone.
struct PairingCodeView: View {
    let code: PairingCode
    let expires: Date?
    let onCancel: () -> Void
    @State private var copied = false

    var body: some View {
        PairingLayout {
            if let image = Self.qrImage(code.text) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Palette.codeCard)
                            .shadow(color: Palette.codeCardShadow, radius: 2, y: 1)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.codeCardEdge))
                    .accessibilityLabel("Pairing QR code")
            }
        } steps: {
            PairingStep(number: 1, progress: .active, title: "Open stew on your iPhone and tap Pair a Mac.")
            PairingStep(number: 2, progress: .active, title: "Point the camera at this code.") {
                VStack(alignment: .leading, spacing: 4) {
                    FormButton("Copy code") {
                        PairingClipboard.copy(code.text)
                        copied = true
                    }
                    Hint(copied
                        ? "Copied for 1 minute. Paste it in the stew app on your iPhone."
                        : "No camera at hand? Copy it; Universal Clipboard brings it to your iPhone.")
                }
            }
            PairingStep(number: 3, progress: .upcoming, title: "Type the six digits your iPhone shows.")
        } footer: {
            if let expires {
                PairingCountdown(expires: expires)
            }
            Spacer()
            FormButton("Cancel", action: onCancel)
        }
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}

/// A pairing code on the clipboard: marked concealed and transient, so clipboard managers
/// skip it, and cleared after a minute, as the code holds the pairing secret.
enum PairingClipboard {
    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.writeObjects([item])
        let written = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            if pasteboard.changeCount == written { pasteboard.clearContents() }
        }
    }
}

/// "Code expires in 9:41", ticking each second. The digits are monospaced, so the text
/// keeps its width while it counts down.
struct PairingCountdown: View {
    let expires: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, expires.timeIntervalSince(context.date))
            let whole = Int(left.rounded(.up))
            HStack(spacing: 5) {
                Image(systemName: "timer")
                Text("Code expires in \(whole / 60):\(String(format: "%02d", whole % 60))")
                    .monospacedDigit()
            }
            .font(.system(size: 12))
            .foregroundStyle(left < 60 ? Tone.orange.color : Palette.secondary)
        }
    }
}

/// A phone has registered with the code. The user types the digits the phone shows; the
/// Mac never shows them itself, so they can only come from the phone. Until then the
/// phone's answers are ignored.
struct ConfirmPairing: View {
    let pairing: MacPairing
    @ObservedObject var link: PhoneLink
    let onPaired: (String) -> Void
    @State private var digits: String
    @State private var mismatch: Bool

    init(pairing: MacPairing, link: PhoneLink, digits: String = "", mismatch: Bool = false, onPaired: @escaping (String) -> Void) {
        self.pairing = pairing
        self.link = link
        self.onPaired = onPaired
        _digits = State(initialValue: digits)
        _mismatch = State(initialValue: mismatch)
    }

    private var phoneName: String { pairing.phoneName ?? "An iPhone" }

    var body: some View {
        PairingLayout {
            VStack(spacing: 10) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(Palette.paprika)
                Text(phoneName)
                    .font(TypeScale.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text("wants to pair")
                    .font(TypeScale.caption)
                    .foregroundStyle(Palette.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.paprika.opacity(0.10)))
        } steps: {
            PairingStep(number: 1, progress: .done, title: "Open stew on your iPhone and tap Pair a Mac.")
            PairingStep(number: 2, progress: .done, title: "\(phoneName) scanned the code.")
            PairingStep(number: 3, progress: .active, title: "Type the six digits \(phoneName) shows.") {
                DigitsField(digits: $digits, mismatch: mismatch, onSubmit: confirm)
                    .onChange(of: digits) { mismatch = false }
                if mismatch {
                    Notice(.error, "These digits do not match. Check your iPhone again, or reject if it shows none.")
                } else {
                    Hint("If your iPhone shows no digits, reject: someone else may have used the code.")
                }
            }
        } footer: {
            Spacer()
            FormButton("Reject", role: .destructive) { link.unpair(pairing.pairingId) }
            FormButton("Confirm", role: .primary, action: confirm)
                .keyboardShortcut(.defaultAction)
                .disabled(digits.count != 6)
        }
    }

    private func confirm() {
        guard digits.count == 6 else { return }
        if link.confirm(pairing.pairingId, digits: digits) {
            onPaired(phoneName)
        } else {
            mismatch = true
        }
    }
}

/// Six boxes for the digits, three and three like the iPhone shows them. A plain text
/// field under the boxes takes the typing and pasting; it keeps only digits.
struct DigitsField: View {
    @Binding var digits: String
    let mismatch: Bool
    let onSubmit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<6, id: \.self) { index in
                box(index)
                if index == 2 {
                    Text("–").font(.system(size: 15)).foregroundStyle(Palette.secondary).frame(width: 10)
                }
            }
        }
        .background {
            TextField("Six digits", text: Binding(
                get: { digits },
                set: { value in digits = String(value.filter(\.isASCII).filter(\.isNumber).prefix(6)) }
            ))
            .textFieldStyle(.plain)
            .focused($focused)
            .focusEffectDisabled()
            .onSubmit(onSubmit)
            .opacity(0.02)
            .accessibilityLabel("Six digits from the iPhone")
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear { focused = true }
    }

    private func box(_ index: Int) -> some View {
        let characters = Array(digits)
        let current = focused && index == min(characters.count, 5)
        let stroke: Color = mismatch ? Tone.orange.color : current ? Palette.paprika : Palette.strongHairline
        return DigitBox(digit: index < characters.count ? characters[index] : nil, stroke: stroke, emphasized: current || mismatch)
    }
}

/// One digit of the six, in the box both the field and the shown digits use.
struct DigitBox: View {
    let digit: Character?
    var stroke: Color = Palette.strongHairline
    var emphasized = false

    var body: some View {
        Text(digit.map(String.init) ?? " ")
            .font(.system(size: 20, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .frame(width: 32, height: 40)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.field))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(stroke, lineWidth: emphasized ? 2 : 1))
    }
}

/// The six digits this Mac shows for another Mac to type, three and three like the
/// field that takes them.
struct DigitsDisplay: View {
    let digits: String

    var body: some View {
        let characters = Array(digits.filter(\.isNumber))
        HStack(spacing: 6) {
            ForEach(0..<6, id: \.self) { index in
                DigitBox(digit: index < characters.count ? characters[index] : nil)
                if index == 2 {
                    Text("–").font(.system(size: 15)).foregroundStyle(Palette.secondary).frame(width: 10)
                }
            }
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Six digits: \(digits)")
    }
}
