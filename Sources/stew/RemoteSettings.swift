import SwiftUI
import StewCore
import StewLink

/// The Remote page's own state that `stew snapshot` sets: a device just paired, digits
/// typed, a pairing open.
struct RemotePaneSample {
    var justPaired: String?
    var digits = ""
    var mismatch = false
    var flow: RemotePairingFlow?
    var macMode: MacPairingMode = .showCode
    var codeText = ""
    var joining: MacJoining?
}

/// The pairing the Remote page has open, after Pair device.
enum RemotePairingFlow: Equatable { case choosing, iPhone, mac }

/// Another Mac pairs either way: this Mac shows a code, or takes the other Mac's.
enum MacPairingMode: Hashable { case showCode, enterCode }

/// A join of another Mac's code that the Remote page started.
struct MacJoining: Equatable {
    let pairingId: String
    let digits: String
    let macName: String
}

/// Each kind of device's symbol and tile, the same in the list and in Pair device.
enum RemoteDeviceLook {
    static let iPhoneSymbol = "iphone"
    static let iPhoneTile = TileColor.blue
    static let macSymbol = "laptopcomputer"
    static let macTile = TileColor.violet
}

/// Settings ▸ Remote: pair iPhones and other Macs, see and unpair them, and choose when
/// requests go to an iPhone.
struct RemoteSettingsTab: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var link: PhoneLink
    @ObservedObject var peers: PeerRelay
    @ObservedObject var account: AccountModel
    @ObservedObject private var invite = PairingInvite.shared
    /// Update now, while a relay needs a newer stew: the updater checks and installs.
    var onUpdate: () -> Void = {}
    @State private var unpairing: RemoteDevice?
    /// What the pairing that just finished did, for the success message.
    @State private var paired: String?
    @State private var flow: RemotePairingFlow?
    @State private var macMode: MacPairingMode
    /// This Mac's pairing behind the code on screen. Kept after the code goes, so the
    /// steps after another Mac joined it still show.
    @State private var hosting: String?
    @State private var codeText: String
    @State private var joining: MacJoining?
    /// Why entering another Mac's code did not work, under the field.
    @State private var joinError: String?
    /// A Mac pairing that ended halfway, for the device list.
    @State private var macError: String?

    private static let modes: [(String, PhonePushMode)] = [("When I'm away", .away), ("Always", .always), ("Never", .never)]
    private static let viewingCaps: [(String, Double)] = [("5 minutes", 300), ("15 minutes", 900), ("30 minutes", 1800), ("1 hour", 3600)]
    private static let awayAfters: [(String, Double)] = [("30 seconds", 30), ("1 minute", 60), ("2 minutes", 120), ("5 minutes", 300), ("10 minutes", 600), ("15 minutes", 900)]
    private static let waits: [(String, Double)] = [("Instantly", 0), ("3 seconds", 3), ("5 seconds", 5), ("10 seconds", 10), ("30 seconds", 30), ("1 minute", 60), ("2 minutes", 120)]
    private static let emptyHint = "Pair an iPhone to answer requests while you are away, or another Mac so a request from either Mac shows on both."
    static let bothWays = "a request from either Mac shows on both."

    /// An offered relay by its host: "relay.stewcli.com".
    private static func relayName(_ relay: String) -> String {
        URL(string: relay)?.host ?? relay
    }

    private let sample: RemotePaneSample

    init(
        model: SettingsModel, link: PhoneLink, peers: PeerRelay = .shared, account: AccountModel = .shared, sample: RemotePaneSample = RemotePaneSample(),
        onUpdate: @escaping () -> Void = {}
    ) {
        self.model = model
        self.link = link
        self.peers = peers
        self.account = account
        self.onUpdate = onUpdate
        self.sample = sample
        _paired = State(initialValue: sample.justPaired.map { "Paired with \($0). Requests can now go to it." })
        _flow = State(initialValue: sample.flow)
        _macMode = State(initialValue: sample.macMode)
        _codeText = State(initialValue: sample.codeText)
        _joining = State(initialValue: sample.joining)
        _hosting = State(initialValue: link.pairingCode?.pairingId ?? link.confirming?.pairingId)
    }

    /// What the pairing area shows, if anything.
    private enum Stage {
        case choosing
        case iPhoneCode(PairingCode)
        case iPhoneConfirm(MacPairing)
        case macHost(MacPairingSteps.HostPhase)
        case macJoin
    }

    /// A device that joined the code on screen comes first, whichever pairing showed the
    /// code: the same code pairs an iPhone or a Mac.
    private var stage: Stage? {
        if let confirming = link.confirming {
            return confirming.isMac == true ? .macHost(.confirming) : .iPhoneConfirm(confirming)
        }
        if let hostedMac, case .paired = peers.hostState(hostedMac.pairingId) {
            return .macHost(.paired)
        }
        if let code = link.pairingCode {
            return flow == .mac && macMode == .showCode ? .macHost(.waiting) : .iPhoneCode(code)
        }
        switch flow {
        case .choosing: return .choosing
        case .mac: return macMode == .showCode ? .macHost(.waiting) : .macJoin
        case .iPhone, nil: return nil
        }
    }

    /// The other Mac that took this Mac's code, once it did.
    private var hostedMac: MacPairing? {
        guard let hosting else { return nil }
        return link.pairings.first { $0.pairingId == hosting && $0.isMac == true }
    }

    private var hostProgress: PeerRelay.HostState? { hosting.map { peers.hostState($0) } }
    private var joinProgress: PeerRelay.JoinState? { joining.flatMap { peers.joinState($0.pairingId) } }

    private var joinPhase: MacPairingSteps.JoinPhase {
        guard joining != nil else { return .entering }
        switch joinProgress {
        case .registering: return .registering
        case .approved: return .approved
        default: return .joined
        }
    }

    private var gate: PhonePlanGate {
        PhonePlanGate.decide(relayRequiresPlan: link.relayRequiresPlan[model.config.phone.relay], account: account.account)
    }

    var body: some View {
        // A Mac halfway through the pairing on screen shows there, not in the list yet.
        let pairing = Set([hosting, joining?.pairingId].compactMap { $0 })
        let devices = peers.devices.filter { device in
            !pairing.contains(device.ownPairingId ?? "") && !pairing.contains(device.joinedPairingId ?? "")
        }
        let stage = stage
        WindowPage(title: SettingsTab.remote.title) {
            FormButton("Pair device…", role: .primary) {
                paired = nil
                macError = nil
                joinError = nil
                flow = .choosing
            }
            .disabled(stage != nil || gate != .open)
        } content: {
            FormStack {
                if let stage { pairingGroup(stage) }
                if stage == nil || !devices.isEmpty { devicesGroup(devices) }
                sendingGroup
                connectionGroup
            }
        }
        .onAppear { link.checkRelayPlan(relay: model.config.phone.relay) }
        .onChange(of: model.config.phone.relay) { link.checkRelayPlan(relay: model.config.phone.relay) }
        .onChange(of: link.pairingCode?.pairingId) { _, pairingId in
            if let pairingId { hosting = pairingId }
        }
        .onChange(of: link.confirming?.pairingId) { _, pairingId in
            if let pairingId { hosting = pairingId }
        }
        .onChange(of: link.pairingError) { _, error in
            // The error shows over the device list, as the pairing it ended is gone.
            if error != nil, flow == .iPhone || (flow == .mac && macMode == .showCode) { flow = nil }
        }
        .onChange(of: macMode) { _, mode in switchMacMode(mode) }
        .onChange(of: invite.code, initial: true) { _, code in takeInvite(code) }
        .onChange(of: hostProgress) { old, new in hostChanged(from: old, to: new) }
        .onChange(of: joinProgress) { _, new in joinChanged(to: new) }
        .confirmationDialog(
            "Unpair \(unpairing?.name ?? "this device")?",
            isPresented: Binding(get: { unpairing != nil }, set: { if !$0 { unpairing = nil } }),
            presenting: unpairing
        ) { device in
            Button("Unpair", role: .destructive) { peers.unpair(device) }
        } message: { device in
            switch device.kind {
            case .iPhone: Text("Requests stop going to this iPhone, and it removes this Mac.")
            case .mac: Text("Requests stop going between the two Macs, and \(device.name) removes this Mac.")
            }
        }
    }

    @ViewBuilder
    private func pairingGroup(_ stage: Stage) -> some View {
        switch stage {
        case .choosing:
            FormGroup(title: "Pair a device") {
                FormCell(vertical: 14) {
                    PairDeviceChooser(onPick: pick) { flow = nil }
                }
            }
        case .iPhoneCode(let code):
            FormGroup(title: "Pair an iPhone") {
                FormCell(vertical: 14) {
                    PairingCodeView(code: code, expires: link.pairingCodeExpires) { cancelHost() }
                }
            }
        case .iPhoneConfirm(let confirming):
            FormGroup(title: "Pair an iPhone") {
                FormCell(vertical: 14) {
                    ConfirmPairing(pairing: confirming, link: link, digits: sample.digits, mismatch: sample.mismatch) { name in
                        finish("Paired with \(name). Requests can now go to it.")
                    }
                }
            }
        case .macHost(let phase):
            FormGroup(title: "Pair another Mac") {
                FormCell(vertical: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        if phase == .waiting { modePicker }
                        MacHostPairing(
                            phase: phase, code: link.pairingCode, expires: link.pairingCodeExpires, confirming: link.confirming,
                            peerName: link.confirming?.phoneName ?? hostedMac?.phoneName, link: link,
                            digits: sample.digits, mismatch: sample.mismatch, onCancel: cancelHost
                        )
                    }
                }
            }
        case .macJoin:
            FormGroup(title: "Pair another Mac") {
                FormCell(vertical: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        if joining == nil { modePicker }
                        MacJoinPairing(
                            phase: joinPhase, codeText: $codeText, joining: joining, error: joinError,
                            onJoin: join, onCancel: cancelJoin
                        )
                    }
                }
            }
        }
    }

    private var modePicker: some View {
        SegmentedPicker(label: "Pairing", choices: [("Show a code", MacPairingMode.showCode), ("Enter a code", .enterCode)], selection: $macMode)
    }

    private func devicesGroup(_ devices: [RemoteDevice]) -> some View {
        FormGroup(title: "Paired devices") {
            if let minimum = link.relayNeedsVersion {
                FormCell { Notice(.error, RelayNeedsVersionNotice.text(minimum), action: (RelayNeedsVersionNotice.button, onUpdate)) }
            }
            if let paired {
                FormCell { Notice(.success, paired) }
            }
            if let error = link.pairingError {
                FormCell {
                    if link.pairingPlan != nil {
                        Notice(.error, error, action: ("Open Account", { model.tab = .account }))
                    } else {
                        Notice(.error, error)
                    }
                }
            }
            if let macError {
                FormCell { Notice(.error, macError) }
            }
            if devices.isEmpty, let message = gate.message {
                FormCell {
                    EmptyState(symbol: SettingsTab.remote.sidebarSymbol, title: PhonePlanGate.title, message: message) {
                        subscribeButton
                    }
                }
            } else if devices.isEmpty {
                FormCell {
                    EmptyState(symbol: SettingsTab.remote.sidebarSymbol, title: "No devices paired yet", message: Self.emptyHint)
                }
            } else {
                ForEach(devices) { device in
                    FormCell { row(device) }
                }
                if gate != .open {
                    FormRow(label: PhonePlanGate.title, hint: gate.message) { subscribeButton }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ device: RemoteDevice) -> some View {
        if device.kind == .iPhone, let pairingId = device.ownPairingId, let pairing = link.paired.first(where: { $0.pairingId == pairingId }) {
            PairedPhoneRow(
                pairing: pairing, status: link.statuses[pairingId],
                onTest: { link.sendTest(to: pairingId) },
                onUnpair: { unpairing = device },
                onPlan: { model.tab = .account }
            )
        } else {
            PairedMacRow(
                device: device, status: PairedMacRow.status(own: device.ownPairingId.flatMap { link.statuses[$0] }, joined: device.joinedPairingId.flatMap { peers.statuses[$0] }),
                onUnpair: { unpairing = device }
            )
        }
    }

    private var sendingGroup: some View {
        FormGroup(title: "Sending to iPhone", footer: "A paired Mac shows every request at once, whatever these say.") {
            FormRow(label: "Send requests", hint: "Someone at the Mac answers in the panel, so When I'm away sends only while nobody is.") {
                Picker("Send requests", selection: Binding(
                    get: { model.config.phone.mode },
                    set: { value in model.update { $0.phone.push = value.rawValue } }
                )) {
                    ForEach(Self.modes, id: \.1) { Text($0.0).tag($0.1) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if model.config.phone.mode == .away {
                FormRow(label: "Away after", hint: "You count as away after this long without keyboard or mouse input, or at once when the screen locks.") {
                    picker("Away after", Binding(
                        get: { model.config.phone.idleAfter },
                        set: { value in model.update { $0.phone.idleAfter = value } }
                    ), Self.awayAfters)
                }
            }
            FormRow(label: "Wait before sending", hint: "A request goes to your iPhone only after it has been open this long. The time to answer still applies there.") {
                picker("Wait before sending", Binding(
                    get: { model.config.phone.after },
                    set: { value in model.update { $0.phone.after = value } }
                ), Self.waits)
            }
            FormRow(label: "Longest pause while open on iPhone", hint: "While a request is open in the stew app, its clock pauses, up to this long. It runs again 30 seconds after you leave the request.") {
                picker("Longest pause while open on iPhone", Binding(
                    get: { model.config.phone.viewingCap },
                    set: { value in model.update { $0.phone.viewingCap = value } }
                ), Self.viewingCaps)
            }
        }
    }

    private var connectionGroup: some View {
        FormGroup(title: "Connection") {
            FormRow(label: "Relay", hint: "For new pairings; a paired device keeps its relay. relay-next gets new relay versions first. The relay cannot read requests or answers.") {
                let relay = model.config.phone.relay
                let offered = PhoneConfig.offeredRelay(relay)
                Picker("Relay", selection: Binding(
                    get: { offered ?? relay },
                    set: { value in model.update { $0.phone.relay = value } }
                )) {
                    ForEach(PhoneConfig.offeredRelays, id: \.self) { Text(Self.relayName($0)).tag($0) }
                    if offered == nil {
                        Text("\(relay) (set in config.json)").tag(relay)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    /// Settings ▸ Account has the sign-in and the plans.
    private var subscribeButton: some View {
        FormButton(PhonePlanGate.subscribe, role: .primary) { model.tab = .account }
    }

    private func picker(_ label: String, _ selection: Binding<Double>, _ choices: [(String, Double)]) -> some View {
        Picker(label, selection: selection) {
            ForEach(choices, id: \.1) { Text($0.0).tag($0.1) }
        }
        .labelsHidden()
        .fixedSize()
    }

    private func pick(_ choice: RemotePairingFlow) {
        flow = choice
        if choice == .mac { macMode = .showCode }
        link.startPairing()
    }

    private func switchMacMode(_ mode: MacPairingMode) {
        guard flow == .mac else { return }
        joinError = nil
        switch mode {
        case .enterCode:
            link.cancelPairing()
            hosting = nil
        case .showCode:
            link.startPairing()
        }
    }

    /// Cancel, or Reject while the digits are due: the code goes, and a device that
    /// joined it is unpaired.
    private func cancelHost() {
        if let hosting, link.pairings.contains(where: { $0.pairingId == hosting && $0.state != .waiting }) {
            link.unpair(hosting)
        }
        link.cancelPairing()
        hosting = nil
        flow = nil
    }

    /// A pairing link opened stew: Enter a code, with the link's code filled in. The
    /// person still presses Pair. A pairing already past its code keeps going, and
    /// without a plan the page shows why Remote is off.
    private func takeInvite(_ code: String?) {
        guard let code else { return }
        invite.code = nil
        guard gate == .open, joining == nil, link.confirming == nil, hostedMac == nil else { return }
        paired = nil
        macError = nil
        joinError = nil
        // A code this Mac shows, that nobody took yet, gives way to the one to enter.
        if link.pairingCode != nil {
            link.cancelPairing()
            hosting = nil
        }
        flow = .mac
        macMode = .enterCode
        codeText = code
    }

    private func join() {
        let text = PairingCode.pasted(codeText)
        guard !text.isEmpty else { return }
        joinError = nil
        switch peers.join(text) {
        case .success(let joined):
            let macName = (try? PairingCode(text: text))?.macName ?? "the other Mac"
            joining = MacJoining(pairingId: joined.pairingId, digits: joined.digits, macName: macName)
        case .failure(let refusal):
            joinError = MacPairingSteps.sentence(refusal.message)
        }
    }

    private func cancelJoin() {
        if let joining { peers.leave(joining.pairingId) }
        joining = nil
        joinError = nil
        codeText = ""
        flow = nil
    }

    private func finish(_ message: String) {
        paired = message
        hosting = nil
        joining = nil
        codeText = ""
        flow = nil
    }

    /// This Mac's code was taken by another Mac: done once that Mac allowed this one,
    /// and an error when it declined after the digits matched.
    private func hostChanged(from old: PeerRelay.HostState?, to new: PeerRelay.HostState?) {
        switch new {
        case .linked(let name):
            guard hostedMac != nil else { return }
            finish("Paired with \(name) both ways: \(Self.bothWays)")
        case .gone:
            if case .paired(let name) = old {
                macError = "The pairing with \(name) ended before it was done. It was declined there or canceled."
            }
            hosting = nil
            if flow == .mac && macMode == .showCode && link.pairingCode == nil { flow = nil }
        default:
            break
        }
    }

    private func joinChanged(to new: PeerRelay.JoinState?) {
        guard let joining else { return }
        switch new {
        case .linked:
            finish("Paired with \(joining.macName) both ways: \(Self.bothWays)")
        case .failed(let message):
            joinError = MacPairingSteps.sentence(message)
            self.joining = nil
        case nil:
            joinError = "The pairing with \(joining.macName) ended before it was done. It was declined here or canceled there."
            self.joining = nil
        default:
            break
        }
    }
}

/// Pair device's choice: an iPhone or another Mac, side by side.
struct PairDeviceChooser: View {
    let onPick: (RemotePairingFlow) -> Void
    let onCancel: () -> Void

    var body: some View {
        PairingLayout {
            HStack(alignment: .top, spacing: 12) {
                PairChoiceCard(
                    symbol: RemoteDeviceLook.iPhoneSymbol, tile: RemoteDeviceLook.iPhoneTile, title: "iPhone",
                    line: "Answer requests in the stew app while you are away."
                ) { onPick(.iPhone) }
                PairChoiceCard(
                    symbol: RemoteDeviceLook.macSymbol, tile: RemoteDeviceLook.macTile, title: "Another Mac",
                    line: "A request from either Mac shows on both."
                ) { onPick(.mac) }
            }
        } footer: {
            Spacer()
            FormButton("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
        }
    }
}

/// One choice of Pair device: the kind's tile, its name and what pairing it does.
struct PairChoiceCard: View {
    let symbol: String
    let tile: TileColor
    let title: String
    let line: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                KindTile(symbol: symbol, color: tile, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(TypeScale.headline).foregroundStyle(Palette.text)
                    Text(line)
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.tertiary)
                    .padding(.top, 2)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(hovering ? Palette.hover : Palette.field))
            .overlay(shape.strokeBorder(Palette.strongHairline, lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A paired Mac in the device list. The same columns as an iPhone's row, so the pills
/// and buttons line up; a Mac has no Send test.
struct PairedMacRow: View {
    let device: RemoteDevice
    let status: RelayConnection.Status?
    let onUnpair: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                KindTile(symbol: RemoteDeviceLook.macSymbol, color: RemoteDeviceLook.macTile, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(TypeScale.bodyMedium)
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Paired \(DateText.moment(device.pairedAt))")
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                if device.reach == .bothWays {
                    RelayStatusPill(status: status)
                } else {
                    StatusPill(text: "One way", tone: .orange)
                }
                // Holds the place of an iPhone's Send test.
                FormButton("Send test") {}.hidden().accessibilityHidden(true)
                FormButton("Unpair", role: .destructive, action: onUnpair)
            }
            if let note {
                Hint(note).padding(.leading, 38)
            }
        }
    }

    private var note: String? {
        switch device.reach {
        case .bothWays: RelayStatusPill.note(status)
        case .theirsHere: "Requests from \(device.name) show here, but this Mac's requests do not go there yet. If it stays this way, unpair and pair again."
        case .oursThere: "This Mac's requests show on \(device.name), but its requests do not come here yet. If it stays this way, unpair and pair again."
        }
    }

    /// A Mac paired both ways has a relay link per direction: the row shows the one that
    /// is not up, if either.
    static func status(own: RelayConnection.Status?, joined: RelayConnection.Status?) -> RelayConnection.Status? {
        guard let own else { return joined }
        guard let joined else { return own }
        if case .connected = own { return joined }
        return own
    }
}
