import AppKit
import CoreGraphics
import Foundation
import StewCore
import StewLink

/// Sends open requests to paired iPhones and applies their answers. It watches the
/// coordinator once a second instead of hooking into every change, so the panel code
/// stays as it is: the coordinator only reports responses and passes on unknown controls.
final class PhoneLink: ObservableObject {
    static let shared = PhoneLink()

    @Published private(set) var pairings: [MacPairing] = [] {
        // "Nobody at this Mac" shows in the menu only while a Mac is paired.
        didSet { coordinator?.menuBarChanged() }
    }
    @Published private(set) var statuses: [String: RelayConnection.Status] = [:]
    /// The code on screen while a pairing waits for a phone.
    @Published private(set) var pairingCode: PairingCode?
    @Published private(set) var pairingError: String?
    /// Set when the relay refused the claim for want of a plan; `pairingError` then holds
    /// the relay's message.
    @Published private(set) var pairingPlan: RelayPlanRequired?
    /// What each relay address said in GET /v2/info about needing a plan to pair. Missing
    /// until it answered (`PhonePlanGate` then stays open).
    @Published private(set) var relayRequiresPlan: [String: Bool] = [:]
    /// The version to update to while a relay needs a newer stew (`RelayVersionGate`).
    @Published private(set) var relayNeedsVersion: String?
    private var gateObserver: NSObjectProtocol?
    /// Set by `showSample`: `stew snapshot` never touches the network.
    private var showingSample = false

    private struct Pushed {
        var pairingIds: Set<String>
        var sent: LinkRequest
    }

    private var store: PhoneStore?
    private weak var coordinator: Coordinator?
    private var connections: [String: RelayConnection] = [:]
    private var replayGuards: [String: ReplayGuard] = [:]
    private var pushed: [UUID: Pushed] = [:]
    /// Requests with images, by link request id: which phones may have them yet.
    private var imageDeliveries: [String: ImageDelivery] = [:]
    /// The longest a blob may stay on the relay, whatever the request's deadline.
    static let longestBlobLife: TimeInterval = 24 * 3600
    /// Needs items sent to phones, by needs id, with the pairings they went to.
    private var pushedNeeds: [String: Set<String>] = [:]
    /// Which pairing marked a needs item done.
    private var needsDoneBy: [String: String] = [:]
    /// Which pairing answered a request, so its "resolved" carries the right outcome.
    private var answeredBy: [UUID: String] = [:]
    /// Outcomes of recent requests, so a late answer gets a reason and not just "no".
    private var recentlyResolved: [String: (outcome: LinkOutcome, pairingId: String?, at: Date, agent: CodingAgent, agentAsksOnTimeout: Bool)] = [:]
    /// Test notifications sent from Settings, by request id, with the phone each went to.
    private var testRequests: [String: String] = [:]
    /// Requests that timed out on phones, by request id: which phones had them, and
    /// whether auto mode never allows them, so a phone can answer them late but not
    /// approve what only the Mac may. Memory only: after a restart only the Mac answers late.
    private var lateAnswerable: [String: (pairingIds: Set<String>, hardDeny: Bool, confirmation: PhoneConfirmation?, at: Date, defaultRules: Bool)] = [:]
    /// The phone whose late answer `applyLate` is storing, so `lateClosed` tells that phone
    /// it answered.
    private var lateAnsweringPairing: String?
    private var timer: Timer?
    /// The panel items asking for another Mac's six digits, by pairing: they go once the
    /// digits are typed in Settings instead, or the pairing ends.
    private var digitsAsks: [String: Item] = [:]
    /// STEW_MAC_NAME names the headless test daemon, so a test can run two "Macs" on one.
    let macName: String = {
        if Paths.headless, let name = ProcessInfo.processInfo.environment["STEW_MAC_NAME"], !name.isEmpty { return name }
        return Host.current().localizedName ?? "Mac"
    }()
    /// The keys and pairings, for `PeerRelay`, which uses the same identity.
    var linkStore: PhoneStore? { store }
    /// The account's lease, from its last refresh; nil when signed out or without a plan.
    private(set) var lease: String?
    /// The lease each pairing's relay last took, so the same one does not go twice.
    private var sentLeases: [String: String] = [:]
    /// The lease each pairing was sent again after its relay stopped it for want of a plan.
    private var leaseRetries: [String: String] = [:]

    static let recentLifetime: TimeInterval = 3600
    /// The longest a request waits on the relay when it has no time limit.
    static let unlimitedLifetime: TimeInterval = 24 * 3600
    /// A deadline that moved less than this is not worth a push.
    static let deadlineTolerance: TimeInterval = 3
    /// A pairing code stops working after this. It is a secret on screen and possibly on
    /// the clipboard, so it should not outlive the moment the user meant to pair.
    static let codeLifetime: TimeInterval = 600
    private var lastRefusalLog: [String: Date] = [:]

    var paired: [MacPairing] { pairings.filter { $0.state == .paired } }

    /// Whether the relay refused this Mac for want of a plan: a pairing it stopped, or the
    /// pairing on screen it would not take.
    var waitsForPlan: Bool {
        pairingPlan != nil || statuses.values.contains { status in
            if case .stopped(.planRequired) = status { return true }
            return false
        }
    }
    var confirming: MacPairing? { pairings.first { $0.state == .confirming } }

    /// When the code on screen stops working, for the countdown next to it.
    var pairingCodeExpires: Date? {
        guard let code = pairingCode,
              let waiting = pairings.first(where: { $0.pairingId == code.pairingId && $0.state == .waiting }) else { return nil }
        return waiting.createdAt.addingTimeInterval(Self.codeLifetime)
    }

    func start(coordinator: Coordinator) {
        self.coordinator = coordinator
        let store = PhoneStore()
        self.store = store
        pairings = store.pairings
        // A waiting code is no longer on screen after a restart, so nobody should use it.
        // A pairing made for another Mac waits on: its code went to that Mac, not a screen.
        for pairing in pairings where pairing.state == .waiting && pairing.expectedPeer == nil {
            store.remove(pairing.pairingId)
        }
        pairings = store.pairings
        gateObserver = NotificationCenter.default.addObserver(forName: RelayVersions.gateChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.relayNeedsVersion = RelayVersions.shared.gate.minimumVersion
            self.coordinator?.relayNeedsVersion = self.relayNeedsVersion
        }
        for pairing in pairings { connect(pairing) }
        coordinator.onRespond = { [weak self] item, response in self?.responded(item, response) }
        coordinator.answeringPhone = { [weak self] item in
            guard let self, let pairingId = self.answeredBy[item.id] else { return nil }
            return self.phoneName(pairingId)
        }
        coordinator.onControl = { [weak self] control in self?.control(control) }
        coordinator.onNeedsFinished = { [weak self] record, outcome in self?.needsFinished(record, outcome) }
        coordinator.onLateClosed = { [weak self] entryID, status in self?.lateClosed(entryID, status) }
        coordinator.connectedPeerMacs = { [weak self] in
            guard let self else { return [] }
            return Set(self.paired.filter { $0.isMac == true && self.statuses[$0.pairingId] == .connected }.map(\.pairingId))
        }
        coordinator.pairedMacCount = { [weak self] in self?.paired.filter { $0.isMac == true }.count ?? 0 }
        PeerRelay.shared.start(coordinator: coordinator)
        for pairing in pairings where pairing.state == .confirming && pairing.isMac == true { askForDigits(pairing) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// Sample state for `stew snapshot`, which never starts the link.
    func showSample(
        pairings: [MacPairing], statuses: [String: RelayConnection.Status], code: PairingCode?, error: String? = nil, plan: RelayPlanRequired? = nil,
        relayRequiresPlan: [String: Bool] = [:], relayNeedsVersion: String? = nil, store: PhoneStore
    ) {
        self.store = store
        self.pairings = pairings
        self.statuses = statuses
        pairingCode = code
        pairingError = plan?.message ?? error
        pairingPlan = plan
        self.relayRequiresPlan = relayRequiresPlan
        self.relayNeedsVersion = relayNeedsVersion
        showingSample = true
    }

    /// Asks the relay new pairings use whether it needs a plan, for Settings ▸ Remote. A
    /// relay that cannot be reached keeps what it said last.
    func checkRelayPlan(relay: String) {
        guard !showingSample else { return }
        RelayVersions.shared.resolve(relay: relay, purpose: .planGate) { [weak self] probe in
            guard let self else { return }
            switch probe {
            case .v2(let info): self.relayRequiresPlan[relay] = info.requiresPlan
            case .v1, .unsupported: self.relayRequiresPlan[relay] = false
            case .unknown: break
            }
        }
    }

    func verificationCode(for pairing: MacPairing) -> String? {
        guard let store, let phoneKeys = pairing.phoneKeys else { return nil }
        return pairing.pairingCode(macKeys: store.identity.publicKeys).verificationCode(phoneSigning: phoneKeys.signing)
    }

    private func connect(_ pairing: MacPairing) {
        guard let store, connections[pairing.pairingId] == nil else { return }
        let connection = RelayConnection(pairingId: pairing.pairingId, relay: pairing.relay, identity: store.identity)
        connection.onFrame = { [weak self] frame in self?.received(frame, pairingId: pairing.pairingId) ?? .handled }
        connection.onStatus = { [weak self] status in self?.statuses[pairing.pairingId] = status }
        connection.onStop = { [weak self] reason in self?.relayStopped(pairing.pairingId, reason: reason) }
        connections[pairing.pairingId] = connection
        connection.connect()
    }

    private func disconnect(_ pairingId: String) {
        connections.removeValue(forKey: pairingId)?.stop()
        statuses[pairingId] = nil
        replayGuards[pairingId] = nil
    }

    private func save(_ pairing: MacPairing) {
        store?.upsert(pairing)
        pairings = store?.pairings ?? []
    }

    private func forget(_ pairingId: String) {
        // Both directions with another Mac end together.
        if let linked = pairings.first(where: { $0.pairingId == pairingId })?.linkedJoin {
            PeerRelay.shared.leave(linked, cascade: false)
        }
        for joined in PeerRelay.shared.joined where joined.linkedPairing == pairingId {
            PeerRelay.shared.leave(joined.pairingId, cascade: false)
        }
        sentLeases[pairingId] = nil
        leaseRetries[pairingId] = nil
        dropDigitsAsk(pairingId)
        store?.remove(pairingId)
        pairings = store?.pairings ?? []
        disconnect(pairingId)
        for (itemID, entry) in pushed where entry.pairingIds.contains(pairingId) {
            pushed[itemID]?.pairingIds.remove(pairingId)
        }
    }

    /// Shows a QR code for a new phone. Every call makes a new secret and drops any code
    /// still waiting, so a secret is never on screen twice.
    func startPairing() {
        guard let store, let coordinator else { return }
        cancelPairing()
        pairingError = nil
        pairingPlan = nil
        let relay = coordinator.config.phone.relay
        let code = PairingCode.generate(relay: relay, macName: macName, macKeys: store.identity.publicKeys)
        let pairing = MacPairing(pairingId: code.pairingId, relay: relay, macName: macName, secret: code.secret, state: .waiting, createdAt: Date())
        claim(code, pairing) { [weak self] error, plan in
            guard let self else { return }
            if let error {
                self.pairingError = error
                self.pairingPlan = plan
                return
            }
            self.pairingCode = code
        }
    }

    /// The pairing for this Mac's own requests, made after it joined another Mac's: only
    /// that Mac, by its keys, may take it. Calls back with its code, or nil.
    func startReversePairing(expectedPeer: LinkPublicKeys, linkedJoin: String, completion: @escaping (PairingCode?) -> Void) {
        guard let store, let coordinator else { return completion(nil) }
        if let existing = pairings.first(where: { $0.linkedJoin == linkedJoin && $0.state == .waiting }) {
            return completion(existing.pairingCode(macKeys: store.identity.publicKeys))
        }
        let relay = coordinator.config.phone.relay
        let code = PairingCode.generate(relay: relay, macName: macName, macKeys: store.identity.publicKeys)
        var pairing = MacPairing(pairingId: code.pairingId, relay: relay, macName: macName, secret: code.secret, state: .waiting, createdAt: Date())
        pairing.expectedPeer = expectedPeer
        pairing.linkedJoin = linkedJoin
        claim(code, pairing) { error, _ in
            if let error { Log.write("peer: \(error)") }
            completion(error == nil ? code : nil)
        }
    }

    /// Claims the pairing id at the relay, then saves and connects the pairing. Calls back
    /// with nil, or why it failed and the plan the relay asks for.
    private func claim(_ code: PairingCode, _ pairing: MacPairing, completion: @escaping (String?, RelayPlanRequired?) -> Void) {
        guard let store else { return completion("stew's link is not ready", nil) }
        let relay = pairing.relay
        let identity = store.identity
        let connection = RelayConnection(pairingId: code.pairingId, relay: relay, identity: identity)
        // The connection asks the relay for its protocol first, so a code never names a relay
        // this Mac cannot use.
        let lease = self.lease
        var claimedLease: String?
        if lease != nil { connection.infoPurpose = .lease }
        connection.post("claim", signed: true, body: { version in
            switch version {
            case .v2:
                claimedLease = LeaseForwarding.claimLease(lease, relayAcceptsLeases: connection.info?.acceptsLeases == true)
                return try? LinkJSON.encode(RelayClaimV2(code: code, identity: identity, lease: claimedLease))
            case .v1:
                return (try? RelayClaim(code: code, identity: identity)).flatMap { try? LinkJSON.encode($0) }
            }
        }) { [weak self] result in
            connection.stop()
            guard let self else { return }
            if result.ok, let claimedLease { self.sentLeases[code.pairingId] = claimedLease }
            guard result.ok else {
                if let plan = result.planRequired {
                    Log.write("phone: the relay at \(relay) needs a plan to pair: \(plan.message) (\(plan.upgradeURL.absoluteString))")
                    return completion(plan.message, plan)
                }
                switch result.status {
                case 0: completion("Cannot reach the relay at \(relay).", nil)
                case 426: completion("The relay at \(relay) needs a newer stew. Update stew, then pair again.", nil)
                default: completion("The relay at \(relay) refused the pairing (\(result.errorCode ?? String(result.status))).", nil)
                }
                return
            }
            self.save(pairing)
            self.connect(pairing)
            completion(nil, nil)
        }
    }

    /// Takes the lease from an account refresh and sends it to every pairing's relay that
    /// takes leases. A refusal or an unreachable relay is logged and nothing else: the
    /// link keeps running as it was. A pairing the relay stopped for want of a plan
    /// connects again once its relay has the lease.
    func forwardLease(_ lease: String?) {
        self.lease = lease
        guard let lease else { return }
        for pairing in pairings {
            // Asks the relay again when what it said before had no leases: it may take
            // them now, and the cached answer would otherwise hold until a restart.
            sendLease(lease, to: pairing, purpose: .lease)
        }
    }

    private func sendLease(_ lease: String, to pairing: MacPairing, purpose: RelayInfoRefresh.Purpose) {
        guard let store else { return }
        let pairingId = pairing.pairingId
        RelayVersions.shared.resolve(relay: pairing.relay, purpose: purpose) { [weak self] probe in
            guard let self, self.pairings.contains(where: { $0.pairingId == pairingId }) else { return }
            let accepts: Bool
            if case .v2(let info) = probe { accepts = info.acceptsLeases } else { accepts = false }
            guard LeaseForwarding.decide(lease: lease, relayAcceptsLeases: accepts, lastSent: self.sentLeases[pairingId]) == .send,
                  let body = try? LinkJSON.encode(RelayLease(lease: lease)) else { return }
            // A connection of its own: the pairing's link may be stopped, and nothing
            // this call does may change it.
            let connection = RelayConnection(pairingId: pairingId, relay: pairing.relay, identity: store.identity)
            connection.call("PUT", "lease", signed: true, body: { _ in body }) { [weak self] result in
                connection.stop()
                guard let self else { return }
                guard result.ok else {
                    Log.write("phone: the relay did not take the lease for pairing \(pairingId): \(result.status) \(result.errorCode ?? "")")
                    return
                }
                self.sentLeases[pairingId] = lease
                if case .stopped(.planRequired) = self.statuses[pairingId], let current = self.pairings.first(where: { $0.pairingId == pairingId }) {
                    self.disconnect(pairingId)
                    self.connect(current)
                }
            }
        }
    }

    func cancelPairing() {
        pairingCode = nil
        for pairing in pairings where pairing.state == .waiting && pairing.expectedPeer == nil { forget(pairing.pairingId) }
    }

    /// The user types the digits the phone shows. Clicking a button would also confirm a
    /// phone that never showed digits, such as when another device used the code first.
    @discardableResult
    func confirm(_ pairingId: String, digits: String) -> Bool {
        guard var pairing = pairings.first(where: { $0.pairingId == pairingId }), pairing.state == .confirming,
              let expected = verificationCode(for: pairing),
              digits.filter(\.isNumber) == expected.filter(\.isNumber) else { return false }
        pairing.state = .paired
        pairing.pairedAt = Date()
        save(pairing)
        if pairingCode?.pairingId == pairingId { pairingCode = nil }
        dropDigitsAsk(pairingId)
        return true
    }

    /// Ends a pairing on both sides: the phone hears about it through the relay.
    func unpair(_ pairingId: String) {
        guard let pairing = pairings.first(where: { $0.pairingId == pairingId }) else { return }
        if pairingCode?.pairingId == pairingId { pairingCode = nil }
        let connection = connections[pairingId]
        if let store, let channel = try? pairing.channel(identity: store.identity),
           let envelope = try? channel.seal(LinkUnpair(reason: "Unpaired on \(macName)."), kind: .unpair, requestId: "pairing", expiresAt: Date().addingTimeInterval(7 * 24 * 3600 - 60)) {
            // Keep the connection alive until the relay has the message.
            connections.removeValue(forKey: pairingId)
            connection?.send(envelope) { _ in connection?.stop() }
        }
        forget(pairingId)
    }

    /// The relay ended the link for good, by its close code.
    private func relayStopped(_ pairingId: String, reason: RelayStop) {
        switch reason {
        case .unpaired:
            forget(pairingId)
        case .claimExpired:
            if pairingCode?.pairingId == pairingId {
                pairingCode = nil
                pairingError = "The pairing code expired. Show a new one."
            }
            forget(pairingId)
        case .unknownPairing, .unsupportedProtocol:
            // Kept, with the reason in its status, so the user decides: pair again or update.
            Log.write("phone: the relay stopped pairing \(pairingId): \(reason)")
        case .planRequired(let plan):
            // Kept, with the plan in its status: the link connects again once the relay
            // takes a lease for it.
            Log.write("phone: the relay needs a plan for pairing \(pairingId): \(plan.message) (\(plan.upgradeURL.absoluteString))")
            // The lease may have reached the relay just before this refusal, or the relay
            // may take leases only now: send it once more, asking the relay afresh what it
            // takes. Once per lease, so a relay that keeps refusing gets no loop.
            guard LeaseForwarding.retryAfterPlanStop(lease: lease, lastRetried: leaseRetries[pairingId]), let lease,
                  let pairing = pairings.first(where: { $0.pairingId == pairingId }) else { return }
            leaseRetries[pairingId] = lease
            sentLeases[pairingId] = nil
            sendLease(lease, to: pairing, purpose: .planStop)
        }
    }

    /// Handles one frame. The connection acks it afterwards, whatever happened here, and
    /// stops once that ack is out when this returns `finished`.
    private func received(_ frame: RelayFrame, pairingId: String) -> RelayConnection.FrameHandling {
        guard let store, var pairing = pairings.first(where: { $0.pairingId == pairingId }) else { return .handled }
        var replay = replayGuards[pairingId] ?? ReplayGuard()
        defer { replayGuards[pairingId] = replay }
        do {
            switch frame.type {
            case .hello:
                guard pairing.state == .waiting, let phoneKeys = try frame.phoneKeys?.validated() else { return .handled }
                let channel = try LinkChannel(pairingId: pairingId, side: .mac, identity: store.identity, peer: phoneKeys, pairingSecret: pairing.secret)
                let hello = try channel.open(frame.envelope, as: LinkHello.self, replay: &replay)
                guard frame.envelope.kind == .hello, hello.phoneKeys == phoneKeys else {
                    Log.write("phone: hello keys do not match the relay's copy; ignored")
                    return .handled
                }
                pairing.phoneName = String(hello.phoneName.prefix(60))
                pairing.phoneKeys = phoneKeys
                pairing.isMac = hello.isMac == true ? true : nil
                if let expected = pairing.expectedPeer {
                    // This Mac's pairing for its own requests, handed to a Mac the user
                    // already paired: only that Mac's keys may take it, and then no digits.
                    guard phoneKeys == expected, hello.isMac == true else {
                        Log.write("peer: a device other than the paired Mac used this Mac's code; ignored")
                        return .handled
                    }
                    pairing.state = .paired
                    pairing.pairedAt = Date()
                    save(pairing)
                    Log.write("peer: \(pairing.phoneName ?? "the other Mac") joined; requests go both ways")
                    return .handled
                }
                pairing.state = .confirming
                save(pairing)
                if pairing.isMac == true { askForDigits(pairing) }
            case .envelope:
                guard let channel = try pairing.channel(identity: store.identity) else { return .handled }
                switch frame.envelope.kind {
                case .answer:
                    // Answers count only from a phone the user confirmed on this Mac.
                    guard pairing.state == .paired else { return .handled }
                    let answer = try channel.open(frame.envelope, as: LinkAnswer.self, replay: &replay)
                    guard answer.requestId == frame.envelope.requestId else { return .handled }
                    let result = apply(answer, from: pairingId)
                    // The phone shows the reason too; the log keeps it for when it did not.
                    if !result.accepted {
                        Log.write("phone: refused the answer to \(answer.requestId): \(result.message)")
                    }
                    reply(result, to: frame.envelope, channel: channel)
                case .unpair:
                    _ = try channel.open(frame.envelope, as: LinkUnpair.self, replay: &replay)
                    if pairingCode?.pairingId == pairingId { pairingCode = nil }
                    // The connection keeps its socket until the relay has the ack, then stops.
                    connections.removeValue(forKey: pairingId)
                    forget(pairingId)
                    return .finished
                default:
                    return .handled
                }
            }
        } catch {
            // At most one line a minute per pairing, so a misbehaving relay cannot fill the log.
            if Date().timeIntervalSince(lastRefusalLog[pairingId] ?? .distantPast) > 60 {
                lastRefusalLog[pairingId] = Date()
                Log.write("phone: refused a message for pairing \(pairingId): \(error)")
            }
        }
        return .handled
    }

    private func reply(_ result: LinkResult, to answer: LinkEnvelope, channel: LinkChannel) {
        guard let envelope = try? channel.seal(result, kind: .result, requestId: answer.requestId, expiresAt: Date().addingTimeInterval(120), replyTo: answer.messageId) else { return }
        connections[channel.pairingId]?.send(envelope)
    }

    /// The Mac's state decides, whatever the phone believed when it answered.
    private func apply(_ answer: LinkAnswer, from pairingId: String) -> LinkResult {
        let requestId = answer.requestId
        func refuse(_ message: String) -> LinkResult { LinkResult(requestId: requestId, accepted: false, message: message) }
        let needsPrefix = LinkPresentation.needsRequestId("")
        if requestId.hasPrefix(needsPrefix) {
            return applyNeeds(answer, needsID: String(requestId.dropFirst(needsPrefix.count)), from: pairingId)
        }
        if let test = applyTest(answer, from: pairingId) { return test }
        if requestId == LinkPeer.requestId { return applyPeerLink(answer, from: pairingId) }
        guard let coordinator,
              let item = coordinator.items.first(where: { $0.id.uuidString == requestId }),
              pushed[item.id]?.pairingIds.contains(pairingId) == true else {
            if [.viewing, .left, .atFront, .leftFront].contains(answer.choice) {
                // Ignored for a request that already ended; the phone shows its outcome.
                let recent = recentlyResolved[requestId]
                return refuse(LinkRefusal.closed(recent?.outcome, macName: macName, agent: recent?.agent ?? .claudeCode, agentAsksOnTimeout: recent?.agentAsksOnTimeout ?? false))
            }
            if let late = applyLate(answer, from: pairingId) { return late }
            if let recent = recentlyResolved[requestId] {
                return refuse(recent.pairingId == pairingId ? LinkRefusal.alreadyAnswered : LinkRefusal.closed(recent.outcome, macName: macName, agent: recent.agent, agentAsksOnTimeout: recent.agentAsksOnTimeout))
            }
            return refuse(LinkRefusal.closed(nil, macName: macName))
        }
        if answer.choice == .viewing || answer.choice == .left {
            return applyViewing(answer, item: item, coordinator: coordinator, from: pairingId)
        }
        if answer.choice == .atFront || answer.choice == .leftFront {
            // A paired Mac says where its copy is, for the clock while nobody is here.
            coordinator.peerFront(item, pairingId: pairingId, atFront: answer.choice == .atFront)
            return LinkResult(requestId: requestId, accepted: true, message: "")
        }
        if let deadline = item.deadline, deadline <= Date() {
            // The time ran out a moment ago and the timer has not fired yet: time the
            // request out now, so the answer can still go as a late answer.
            coordinator.expire(item)
            return applyLate(answer, from: pairingId) ?? refuse(LinkRefusal.tooLate(macName: macName, deadline: deadline, agent: item.request.session.codingAgent, agentAsksOnTimeout: item.request.agentAsksOnTimeout))
        }
        if Date().timeIntervalSince(answer.answeredAt) > LinkRefusal.answerLifetime {
            return refuse(LinkRefusal.tooSlow)
        }
        let note = answer.note.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        switch (answer.choice, item.request.prompt) {
        case (.approve, .permission):
            guard !item.isHardDeny else {
                return refuse(LinkRefusal.macOnly(defaultRules: item.blocked == nil && item.risk.assessment?.usesDefaultRules == true))
            }
            if case .checking = item.risk { return refuse(LinkRefusal.riskChecking(defaultRules: item.checkUsesDefaultRules)) }
            // A stale or forged notification action, or an app from before severity,
            // cannot skip the extra confirmation a high or critical request asks for.
            guard SeverityRules.acceptsPhoneApproval(confirmation: confirmation(for: item), confirmed: answer.confirmed) else {
                return refuse(LinkRefusal.needsConfirmation)
            }
            answeredBy[item.id] = pairingId
            coordinator.respond(item, StewResponse(status: .approved, note: note, risk: item.risk.assessment))
            return LinkResult(requestId: requestId, accepted: true, message: "Approved on \(macName).")
        case (.deny, .permission):
            answeredBy[item.id] = pairingId
            coordinator.respond(item, StewResponse(status: .denied, note: note, risk: item.risk.assessment))
            return LinkResult(requestId: requestId, accepted: true, message: "Denied on \(macName).")
        case (.moreTime, .permission), (.moreTime, .question), (.moreTime, .input), (.enterSoon, .input):
            if case .enterSoon = answer.choice, item.input?.secret != true { return refuse("This answer does not fit this request.") }
            guard item.timeLimit != nil else { return refuse(LinkRefusal.noTimeLimit) }
            // A clock that started counts, also one that waits off the front: while nobody
            // is here it may run for a paired Mac's panel.
            guard item.deadline != nil || item.pausedRemaining != nil else {
                return refuse(LinkRefusal.clockNotStarted)
            }
            let isEnterSoon = answer.choice == .enterSoon
            coordinator.extendTime(by: isEnterSoon ? InputRequest.enterSoonSeconds : nil, of: item)
            let deadline = item.deadline ?? item.pausedRemaining.map { Date().addingTimeInterval($0) }
            return LinkResult(requestId: requestId, accepted: true, message: isEnterSoon ? "5 more minutes on \(macName)." : "More time on \(macName).", deadline: deadline)
        case (.text(let text), .input(let input)):
            // The Mac's own check decides: a reply that does not fit the pattern, or any
            // reply to a secret, is refused and the request stays open.
            if let refusal = LinkRefusal.inputRefusal(text, for: input) { return refuse(refusal) }
            guard case .valid(let answerText) = input.check(text) else { return refuse(LinkRefusal.emptyAnswer) }
            answeredBy[item.id] = pairingId
            coordinator.respond(item, StewResponse(status: .answered, text: answerText))
            return LinkResult(requestId: requestId, accepted: true, message: "Answered on \(macName).")
        case (.secret(let text), .input(let input)):
            // Exactly the panel's path for a secret: the same check, and the history and
            // the log never hold it. The refusal says what was expected, never what came.
            if let refusal = LinkRefusal.secretRefusal(text, for: input) { return refuse(refusal) }
            guard case .valid(let secret) = input.check(text) else { return refuse(LinkRefusal.emptyAnswer) }
            answeredBy[item.id] = pairingId
            coordinator.respond(item, StewResponse(status: .answered, text: secret))
            return LinkResult(requestId: requestId, accepted: true, message: "Entered on \(macName).")
        case (.enterLater, .input):
            answeredBy[item.id] = pairingId
            guard coordinator.enterLater(item) else {
                answeredBy[item.id] = nil
                return refuse("This request cannot wait for later.")
            }
            return LinkResult(requestId: requestId, accepted: true, message: "Waiting for you to enter it on \(macName).")
        case (.done, .notify):
            // OK on the phone: the user saw it, so the panel lets it go, as its own close
            // does. A notice's action (open History, install an update) belongs to this
            // Mac, so it does not run from the phone.
            answeredBy[item.id] = pairingId
            coordinator.respond(item, StewResponse(status: .acknowledged))
            return LinkResult(requestId: requestId, accepted: true, message: "Cleared on \(macName).")
        case (.answers(let answers), .question(let set)):
            guard let flow = QuestionFlow(set: set, linkAnswers: answers) else {
                return refuse("Answer every question, with one choice where only one is allowed.")
            }
            answeredBy[item.id] = pairingId
            let annotations = flow.annotations()
            coordinator.respond(item, StewResponse(status: .answered, answers: flow.answers(), annotations: annotations.isEmpty ? nil : annotations))
            return LinkResult(requestId: requestId, accepted: true, message: "Answered on \(macName).")
        default:
            return refuse("This answer does not fit this request.")
        }
    }

    /// A needs item takes Done, or one of its other answers by label, from a phone. "Not
    /// now" never leaves the phone.
    /// A paired phone by the name the history shows.
    private func phoneName(_ pairingId: String) -> String {
        paired.first { $0.pairingId == pairingId }?.phoneName ?? "iPhone"
    }

    private func applyNeeds(_ answer: LinkAnswer, needsID: String, from pairingId: String) -> LinkResult {
        let requestId = answer.requestId
        func refuse(_ message: String) -> LinkResult { LinkResult(requestId: requestId, accepted: false, message: message) }
        guard let coordinator, coordinator.needsStore.item(needsID) != nil, pushedNeeds[needsID]?.contains(pairingId) == true else {
            if let recent = recentlyResolved[requestId] {
                return refuse(recent.pairingId == pairingId ? LinkRefusal.alreadyAnswered : LinkRefusal.closed(recent.outcome, macName: macName, agent: recent.agent, agentAsksOnTimeout: recent.agentAsksOnTimeout))
            }
            return refuse(LinkRefusal.closed(nil, macName: macName))
        }
        if Date().timeIntervalSince(answer.answeredAt) > LinkRefusal.answerLifetime {
            return refuse(LinkRefusal.tooSlow)
        }
        let note = answer.note.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        switch answer.choice {
        case .done:
            needsDoneBy[needsID] = pairingId
            coordinator.answerNeeds(id: needsID, answerIndex: nil, note: note, answeredOn: phoneName(pairingId))
            return LinkResult(requestId: requestId, accepted: true, message: "Marked done on \(macName).")
        case .needsAnswer(let label):
            guard let record = coordinator.needsStore.item(needsID), let index = record.needs.answers.firstIndex(of: label) else {
                return refuse(LinkRefusal.unknownAnswer)
            }
            needsDoneBy[needsID] = pairingId
            guard coordinator.answerNeeds(id: needsID, answerIndex: index, note: note, answeredOn: phoneName(pairingId)) else {
                needsDoneBy[needsID] = nil
                return refuse(LinkRefusal.unknownAnswer)
            }
            return LinkResult(requestId: requestId, accepted: true, message: "Answered \u{201C}\(label)\u{201D} on \(macName).")
        case .decline:
            // Decline is on a paired Mac's panel only; the phone offers none.
            guard paired.first(where: { $0.pairingId == pairingId })?.isMac == true else { return refuse("This answer does not fit this request.") }
            needsDoneBy[needsID] = pairingId
            guard coordinator.declineNeeds(id: needsID, note: note, answeredOn: phoneName(pairingId)) else {
                needsDoneBy[needsID] = nil
                return refuse(LinkRefusal.closed(nil, macName: macName))
            }
            return LinkResult(requestId: requestId, accepted: true, message: "Declined on \(macName).")
        default:
            return refuse("This answer does not fit this request.")
        }
    }

    private func needsFinished(_ record: NeedsItem, _ outcome: HistoryEntry.Outcome) {
        let doneBy = needsDoneBy.removeValue(forKey: record.id)
        guard let pairingIds = pushedNeeds.removeValue(forKey: record.id) else { return }
        let linkOutcome: LinkOutcome
        switch outcome {
        case .done: linkOutcome = .done
        case .answered: linkOutcome = .answered
        case .resolvedByClaude: linkOutcome = .resolvedByClaude
        case .answeredInSession: linkOutcome = .answeredInSession
        case .movedOn: linkOutcome = .movedOn
        default: linkOutcome = .dismissed
        }
        resolve(LinkPresentation.needsRequestId(record.id), pairingIds: pairingIds, outcome: linkOutcome, answering: doneBy, agent: record.session.codingAgent)
    }

    private func responded(_ item: Item, _ response: StewResponse) {
        let answering = answeredBy.removeValue(forKey: item.id)
        guard let entry = pushed.removeValue(forKey: item.id) else { return }
        let outcome: LinkOutcome
        if answering != nil {
            outcome = LinkOutcome(phoneStatus: response.status)
        } else {
            switch response.status {
            case .timeout: outcome = .timedOut
            case .dismissed: outcome = .dismissed
            case .later: outcome = .later
            default: outcome = .answeredOnMac
            }
        }
        // A secret the user chose to enter later can come from the app too, like one
        // that timed out.
        // A request whose agent asks in its own prompt on a timeout takes no late answer.
        if (outcome == .timedOut && entry.sent.agentAsksOnTimeout != true) || (outcome == .later && entry.sent.secretInApp == true) {
            lateAnswerable[item.id.uuidString] = (
                entry.pairingIds, item.isHardDeny, entry.sent.confirmation, Date(), LinkPresentation.checkUsedDefaultRules(entry.sent)
            )
        }
        resolve(
            item.id.uuidString, pairingIds: entry.pairingIds, outcome: outcome, answering: answering,
            agent: item.request.session.codingAgent, agentAsksOnTimeout: item.request.agentAsksOnTimeout
        )
    }

    /// An answer from the phone to a request that timed out: it goes to the Claude session
    /// as a late answer, exactly like one from History's preview. Nil when the request is not
    /// one the phone may answer late, so the usual refusal applies.
    private func applyLate(_ answer: LinkAnswer, from pairingId: String) -> LinkResult? {
        let requestId = answer.requestId
        func refuse(_ message: String) -> LinkResult { LinkResult(requestId: requestId, accepted: false, message: message) }
        guard let coordinator, let sent = lateAnswerable[requestId], sent.pairingIds.contains(pairingId),
              let entryID = UUID(uuidString: requestId) else { return nil }
        guard let request = coordinator.lateRequest(entryID: entryID) else {
            // Answered late on the Mac already, or too old to answer.
            if LateAnswerFile.read().answer(entryID) != nil { return refuse(LinkRefusal.closed(.answeredOnMac, macName: macName)) }
            return nil
        }
        if Date().timeIntervalSince(answer.answeredAt) > LinkRefusal.answerLifetime {
            return refuse(LinkRefusal.tooSlow)
        }
        let note = answer.note.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let response: StewResponse
        switch (answer.choice, request.prompt) {
        case (.approve, .permission):
            guard !sent.hardDeny else { return refuse(LinkRefusal.macOnly(defaultRules: sent.defaultRules)) }
            guard SeverityRules.acceptsPhoneApproval(confirmation: sent.confirmation, confirmed: answer.confirmed) else {
                return refuse(LinkRefusal.needsConfirmation)
            }
            response = StewResponse(status: .approved, note: note)
        case (.deny, .permission):
            response = StewResponse(status: .denied, note: note)
        case (.answers(let answers), .question(let set)):
            guard let flow = QuestionFlow(set: set, linkAnswers: answers) else {
                return refuse("Answer every question, with one choice where only one is allowed.")
            }
            let annotations = flow.annotations()
            response = StewResponse(status: .answered, answers: flow.answers(), annotations: annotations.isEmpty ? nil : annotations)
        case (.text(let text), .input(let input)):
            // A secret is refused here too: it comes as `.secret`, never as a reply.
            if let refusal = LinkRefusal.inputRefusal(text, for: input) { return refuse(refusal) }
            guard case .valid(let answerText) = input.check(text) else { return refuse(LinkRefusal.emptyAnswer) }
            response = StewResponse(status: .answered, text: answerText)
        case (.secret(let text), .input(let input)):
            // Stored like a secret entered late on the Mac: a placeholder in the file, the
            // value in the daemon's memory until the session's next hook fetches it.
            if let refusal = LinkRefusal.secretRefusal(text, for: input) { return refuse(refusal) }
            guard case .valid(let secret) = input.check(text) else { return refuse(LinkRefusal.emptyAnswer) }
            response = StewResponse(status: .answered, text: secret)
        default:
            return refuse(LinkRefusal.closed(.timedOut, macName: macName, agent: request.session.codingAgent))
        }
        lateAnsweringPairing = pairingId
        defer { lateAnsweringPairing = nil }
        guard coordinator.answerLate(entryID: entryID, with: response, answeredOn: phoneName(pairingId)) else {
            return refuse(LinkRefusal.closed(nil, macName: macName))
        }
        lateAnswerable[requestId] = nil
        recentlyResolved[requestId] = (.answered, pairingId, Date(), request.session.codingAgent, false)
        return LinkResult(requestId: requestId, accepted: true, message: LinkRefusal.lateAnswerSent + ".", late: true)
    }

    /// Sends a test notification to one paired phone, whatever "Send requests" says. It is
    /// a notice from stew, so the phone shows it like any other and an answer to it is
    /// accepted; it never reaches the panel or the history. False while the relay is not
    /// connected, since the notification would not go anywhere.
    @discardableResult
    func sendTest(to pairingId: String) -> Bool {
        guard case .connected = statuses[pairingId] else { return false }
        let requestId = UUID().uuidString
        let notice = NotifyRequest(title: "Test notification", body: "Notifications from \(macName) reach this iPhone.", level: .success)
        let test = LinkRequest(
            requestId: requestId, macName: macName,
            request: StewRequest(session: SessionInfo(name: "stew"), prompt: .notify(notice), wait: false),
            receivedAt: Date(), deadline: nil, queued: false, extendBy: nil, hardDeny: false, risk: nil
        )
        testRequests[requestId] = pairingId
        send(test, kind: .request, expiresAt: Date().addingTimeInterval(Self.testLifetime), to: [pairingId])
        Log.write("phone: test notification sent")
        return true
    }

    /// How long the relay keeps a test notification for the phone.
    static let testLifetime: TimeInterval = 10 * 60

    /// An answer to a test notification: accepted, and the notification is cleared.
    private func applyTest(_ answer: LinkAnswer, from pairingId: String) -> LinkResult? {
        guard testRequests[answer.requestId] == pairingId else { return nil }
        if answer.choice == .viewing || answer.choice == .left {
            return LinkResult(requestId: answer.requestId, accepted: true, message: "")
        }
        testRequests[answer.requestId] = nil
        resolve(answer.requestId, pairingIds: [pairingId], outcome: .answered, answering: pairingId)
        return LinkResult(requestId: answer.requestId, accepted: true, message: "Notifications work.")
    }

    /// A timed-out request the phones may answer late stopped waiting: answered late
    /// here, in History or on a phone, or dismissed from the missed requests. Every phone
    /// that had it hears so, or it keeps offering an answer the Mac then refuses.
    private func lateClosed(_ entryID: UUID, _ status: StewStatus) {
        let requestId = entryID.uuidString
        guard let sent = lateAnswerable.removeValue(forKey: requestId) else { return }
        let answering = lateAnsweringPairing
        let outcome: LinkOutcome
        switch status {
        case .dismissed: outcome = .dismissed
        default: outcome = answering == nil ? .answeredOnMac : LinkOutcome(phoneStatus: status)
        }
        resolve(requestId, pairingIds: sent.pairingIds, outcome: outcome, answering: answering, late: true)
    }

    /// `agent` is the agent that asked, for the refusals that name it. `late`: the request
    /// had timed out, and this ends its late answer.
    private func resolve(
        _ requestId: String, pairingIds: Set<String>, outcome: LinkOutcome, answering: String?,
        agent: CodingAgent = .claudeCode, agentAsksOnTimeout: Bool = false, late: Bool = false
    ) {
        recentlyResolved[requestId] = (outcome, answering, Date(), agent, agentAsksOnTimeout)
        // One that can still be answered late keeps its images: the user needs them for it.
        if lateAnswerable[requestId] == nil { endImages(requestId) } else { limitLateImages() }
        guard let store else { return }
        // Each phone's notification says which phone answered, and "this iPhone" on that one.
        let answeredOn = answering.flatMap { answeringId in paired.first { $0.pairingId == answeringId }?.phoneName ?? "iPhone" }
        for pairing in paired where pairingIds.contains(pairing.pairingId) {
            let resolved = LinkResolved(
                requestId: requestId,
                outcome: outcome,
                answeredOn: answeredOn,
                answeredHere: answering == nil ? nil : answering == pairing.pairingId,
                late: late ? true : nil
            )
            guard let channel = try? pairing.channel(identity: store.identity),
                  let envelope = try? channel.seal(resolved, kind: .resolved, requestId: requestId, expiresAt: Date().addingTimeInterval(Self.recentLifetime)) else { continue }
            connections[pairing.pairingId]?.send(envelope)
        }
    }

    /// "Viewing" pauses the request's clock while it is open on the phone; "left" lets it
    /// run again after the grace period. The new deadline reaches every phone through the
    /// usual update, as after More time.
    private func applyViewing(_ answer: LinkAnswer, item: Item, coordinator: Coordinator, from pairingId: String) -> LinkResult {
        let requestId = answer.requestId
        guard item.timeLimit != nil else { return LinkResult(requestId: requestId, accepted: false, message: LinkRefusal.noTimeLimit) }
        if let deadline = item.deadline, deadline <= Date() {
            return LinkResult(requestId: requestId, accepted: false, message: LinkRefusal.tooLate(macName: macName, deadline: deadline, agent: item.request.session.codingAgent, agentAsksOnTimeout: item.request.agentAsksOnTimeout))
        }
        if Date().timeIntervalSince(answer.answeredAt) > LinkRefusal.answerLifetime {
            return LinkResult(requestId: requestId, accepted: false, message: LinkRefusal.tooSlow)
        }
        let phoneName = paired.first { $0.pairingId == pairingId }?.phoneName ?? answer.phoneName
        if answer.choice == .viewing {
            guard coordinator.startViewing(item, phoneName: phoneName, pairingId: pairingId) else {
                return LinkResult(requestId: requestId, accepted: false, message: LinkRefusal.viewingCapReached)
            }
            let ends = item.viewing?.endsAt(cap: coordinator.config.phone.viewingCap, grace: Coordinator.viewingGrace)
            return LinkResult(requestId: requestId, accepted: true, message: LinkPresentation.viewingPaused, deadline: ends)
        }
        coordinator.stopViewing(item, pairingId: pairingId)
        let deadline = item.deadline ?? item.pausedRemaining.map { Date().addingTimeInterval($0) }
        return LinkResult(requestId: requestId, accepted: true, message: "", deadline: deadline)
    }

    /// A Mac that joined with this Mac's code shows six digits; the user types them on this
    /// Mac's panel, as they do for an iPhone in Settings. Only typing them pairs: a
    /// process on this Mac cannot answer its own panel.
    private func dropDigitsAsk(_ pairingId: String) {
        guard let item = digitsAsks.removeValue(forKey: pairingId) else { return }
        coordinator?.dropOwn(item)
    }

    private func askForDigits(_ pairing: MacPairing) {
        guard let coordinator else { return }
        let name = pairing.phoneName ?? "the other Mac"
        let pairingId = pairing.pairingId
        let request = StewRequest(
            session: SessionInfo(name: "stew"),
            prompt: .input(InputRequest(
                question: "Type the six digits \(name) shows",
                why: "\(name) joined this Mac's pairing code. Once paired, either Mac can answer the other's requests.",
                placeholder: "123 456", pattern: "[0-9]{3} ?[0-9]{3}", format: "6 digits"
            )),
            timeout: Self.codeLifetime
        )
        digitsAsks[pairingId] = coordinator.showOwn(request) { [weak self] response in
            self?.digitsAsks[pairingId] = nil
            guard let self, self.pairings.contains(where: { $0.pairingId == pairingId && $0.state == .confirming }) else { return }
            guard response.status == .answered, let digits = response.text else {
                self.unpair(pairingId)
                return
            }
            if self.confirm(pairingId, digits: digits) {
                Log.write("peer: paired with \(name)")
            } else if let current = self.pairings.first(where: { $0.pairingId == pairingId }) {
                self.coordinator?.showNotice(NotifyRequest(title: "Those digits do not match \(name)'s", body: "Check them on \(name) and type them again.", level: .warning))
                self.askForDigits(current)
            }
        }
    }

    /// A paired Mac hands over the code of the pairing it made for its own requests, so
    /// requests go both ways. Taken only from a Mac the user confirmed here.
    private func applyPeerLink(_ answer: LinkAnswer, from pairingId: String) -> LinkResult {
        func refuse(_ message: String) -> LinkResult { LinkResult(requestId: answer.requestId, accepted: false, message: message) }
        guard case .peerLink(let text) = answer.choice,
              let pairing = pairings.first(where: { $0.pairingId == pairingId }), pairing.state == .paired, pairing.isMac == true else {
            return refuse("Waiting for the digits on \(macName).")
        }
        if let existing = PeerRelay.shared.joined.first(where: { $0.linkedPairing == pairingId }) {
            _ = existing
            return LinkResult(requestId: answer.requestId, accepted: true, message: "Paired both ways.")
        }
        switch PeerRelay.shared.join(text, handedOver: true, linkedPairing: pairingId) {
        case .success:
            var updated = pairing
            if let code = try? PairingCode(text: text) { updated.linkedJoin = code.pairingId }
            save(updated)
            return LinkResult(requestId: answer.requestId, accepted: true, message: "Paired both ways.")
        case .failure(let refusal):
            return refuse(refusal.message)
        }
    }

    /// The request as the phone should see it now.
    private func linkRequest(for item: Item, previous: LinkRequest?) -> LinkRequest {
        var deadline = item.deadline
        if deadline == nil, let remaining = item.pausedRemaining {
            // Paused while someone types on the Mac: keep what the phone already shows.
            deadline = previous?.deadline ?? Date().addingTimeInterval(remaining)
        }
        let queued = item.timeLimit != nil && item.deadline == nil && item.pausedRemaining == nil
        return LinkRequest(
            requestId: item.id.uuidString,
            macName: macName,
            // A blocked call's explanation comes after the request; the phone shows it as
            // the panel does.
            request: Self.withoutCallKey(item.requestWithExplanation),
            receivedAt: item.received,
            deadline: deadline,
            queued: queued,
            extendBy: item.timeLimit == nil ? nil : coordinator?.config.extendBy,
            hardDeny: item.isHardDeny,
            risk: item.risk.assessment,
            confirmation: confirmation(for: item),
            viewingOn: coordinator.flatMap { $0.isViewing(item) ? item.viewing?.phoneName : nil },
            secretInApp: item.input?.secret == true ? true : nil,
            explaining: item.explaining ? true : nil,
            agentAsksOnTimeout: item.request.origin?.agentAsksOnTimeout == true ? true : nil,
            pausedRemaining: item.deadline == nil ? item.pausedRemaining : nil,
            // Phones ignore it; a paired Mac then reports where its copy is.
            countsPeerFront: item.timeLimit != nil ? true : nil
        )
    }

    /// The extra step the phone must ask for before it approves, from the risk check's
    /// severity and the setting in force now.
    private func confirmation(for item: Item) -> PhoneConfirmation? {
        guard let coordinator else { return nil }
        return SeverityRules.phoneConfirmation(item.risk.assessment?.severity, config: coordinator.config.classifier)
    }

    /// The call key is the raw tool input of a blocked call, which only the Mac needs and
    /// which can hold a secret. The images' paths are the Mac's own files: the phone gets
    /// the images as `LinkRequest.images` instead.
    static func withoutCallKey(_ request: StewRequest) -> StewRequest {
        var stripped = request
        stripped.origin?.callKey = nil
        stripped.images = nil
        return stripped
    }

    private static func needsUpdate(_ old: LinkRequest, _ new: LinkRequest) -> Bool {
        if old.queued != new.queued || old.hardDeny != new.hardDeny || old.risk != new.risk || old.confirmation != new.confirmation || old.viewingOn != new.viewingOn { return true }
        if old.request != new.request || old.explaining != new.explaining { return true }
        switch (old.pausedRemaining, new.pausedRemaining) {
        case (nil, nil): break
        case (let before?, let after?): if abs(before - after) > deadlineTolerance { return true }
        default: return true
        }
        switch (old.deadline, new.deadline) {
        case (nil, nil): return false
        case (let before?, let after?): return abs(before.timeIntervalSince(after)) > deadlineTolerance
        default: return true
        }
    }

    /// How long the relay keeps a request: a little past its deadline, so a late answer
    /// still reaches the Mac and gets a clear refusal.
    private func expiry(for request: LinkRequest, item: Item) -> Date {
        let now = Date()
        let latest = request.deadline ?? item.latestDeadline ?? now.addingTimeInterval(Self.unlimitedLifetime)
        return min(max(latest, now).addingTimeInterval(60), now.addingTimeInterval(6 * 24 * 3600))
    }

    private func send(_ request: LinkRequest, kind: LinkKind, item: Item, to pairingIds: Set<String>) {
        send(request, kind: kind, expiresAt: expiry(for: request, item: item), to: pairingIds, imageCount: item.request.images?.count ?? 0)
    }

    /// Each phone gets its own copy: the blob ids of its images differ.
    private func send(_ request: LinkRequest, kind: LinkKind, expiresAt: Date, to pairingIds: Set<String>, imageCount: Int = 0) {
        guard let store else { return }
        let delivery = imageDeliveries[request.requestId]
        for pairing in paired where pairingIds.contains(pairing.pairingId) {
            let copy = delivery?.request(request, for: pairing.pairingId) ?? ImageDelivery.request(request, images: nil, imageCount: imageCount)
            guard let channel = try? pairing.channel(identity: store.identity),
                  let envelope = try? channel.seal(copy, kind: kind, requestId: request.requestId, expiresAt: expiresAt) else { continue }
            connections[pairing.pairingId]?.send(envelope)
        }
    }

    /// The phones that may have a request now: every one for a request without images,
    /// otherwise each once its own uploads ended or `ImageDelivery.longestWait` passed. The
    /// first call starts the uploads.
    private func phonesReady(requestId: String, images: [RequestImage]?, expiresAt: Date, to pairingIds: Set<String>) -> Set<String> {
        guard let images, !images.isEmpty else { return pairingIds }
        if imageDeliveries[requestId] == nil {
            imageDeliveries[requestId] = ImageDelivery(imageCount: images.count, pairingIds: pairingIds, startedAt: Date())
            uploadImages(requestId: requestId, images: images, expiresAt: expiresAt, to: pairingIds)
        }
        imageDeliveries[requestId]?.expireWaits(now: Date())
        return imageDeliveries[requestId]?.ready.intersection(pairingIds) ?? []
    }

    private func changeDelivery(_ requestId: String, _ change: (inout ImageDelivery) -> Void) {
        guard var delivery = imageDeliveries[requestId] else { return }
        change(&delivery)
        if delivery.blobsCanGo {
            imageDeliveries[requestId] = nil
            deleteBlobs(of: requestId, from: delivery.uploadedTo)
        } else {
            imageDeliveries[requestId] = delivery
        }
    }

    /// Asks each pairing's relay whether it keeps images. A phone whose relay does not, or
    /// that has no link, may have the request at once, with `imagesOnMac`. For the others
    /// the Mac makes the phone's copy of each image once (off the main queue), then seals
    /// and uploads it to each relay.
    private func uploadImages(requestId: String, images: [RequestImage], expiresAt: Date, to pairingIds: Set<String>) {
        var relayInfo: [String: RelayInfo] = [:]
        let probes = DispatchGroup()
        for pairingId in pairingIds {
            guard let connection = connections[pairingId] else {
                changeDelivery(requestId) { $0.skip(pairingId) }
                continue
            }
            probes.enter()
            RelayVersions.shared.resolve(relay: connection.relay, purpose: .blobs) { [weak self] probe in
                if case .v2(let info) = probe, info.acceptsBlobs {
                    relayInfo[pairingId] = info
                } else {
                    self?.changeDelivery(requestId) { $0.skip(pairingId) }
                }
                probes.leave()
            }
        }
        probes.notify(queue: .main) { [weak self] in
            guard let self, let maxBytes = relayInfo.values.map(RelayBlobs.maxImageBytes).min() else { return }
            let imageStore = self.coordinator?.imageStore
            DispatchQueue.global(qos: .userInitiated).async {
                let encoded = images.map { image -> LinkImageEncoder.Encoded? in
                    // Only the daemon's own copies, never a path a request named itself.
                    guard imageStore?.contains(image.path) == true else { return nil }
                    return try? LinkImageEncoder.encode(contentsOf: URL(fileURLWithPath: image.path), maxBytes: maxBytes)
                }
                DispatchQueue.main.async {
                    self.upload(encoded, of: images, requestId: requestId, expiresAt: expiresAt, relayInfo: relayInfo)
                }
            }
        }
    }

    /// Seals and uploads the images to each phone's relay. Each phone's share is settled
    /// when its own uploads ended, whatever they answered.
    private func upload(
        _ encoded: [LinkImageEncoder.Encoded?], of images: [RequestImage], requestId: String, expiresAt: Date, relayInfo: [String: RelayInfo]
    ) {
        let blobExpiry = Int(min(expiresAt, Date().addingTimeInterval(Self.longestBlobLife)).timeIntervalSince1970.rounded(.up))
        for (pairingId, info) in relayInfo {
            guard let store, let pairing = paired.first(where: { $0.pairingId == pairingId }), let connection = connections[pairingId],
                  let channel = try? pairing.channel(identity: store.identity) else {
                changeDelivery(requestId) { $0.skip(pairingId) }
                continue
            }
            let perRequest = info.maxBlobsPerRequest ?? RelayBlobs.defaultMaxPerRequest
            var bodies: [(index: Int, image: RequestImage, encoded: LinkImageEncoder.Encoded, ciphertext: Data, body: Data)] = []
            for (index, image) in images.enumerated().prefix(perRequest) {
                guard let encoded = encoded[index], let ciphertext = try? channel.sealBlob(encoded.data, requestId: requestId, index: index),
                      let body = try? LinkJSON.encode(RelayBlobUpload(requestId: requestId, expiresAt: blobExpiry, ciphertext: ciphertext)) else { continue }
                bodies.append((index, image, encoded, ciphertext, body))
            }
            guard !bodies.isEmpty else {
                changeDelivery(requestId) { $0.skip(pairingId) }
                continue
            }
            changeDelivery(requestId) { $0.uploadsStarted(pairingId) }
            var uploaded: [LinkImage] = []
            let uploads = DispatchGroup()
            for upload in bodies {
                uploads.enter()
                connection.call("POST", RelayBlobs.uploadAction, signed: true, timeout: 60, body: { _ in upload.body }) { result in
                    defer { uploads.leave() }
                    guard result.ok, let created = try? LinkJSON.decode(RelayBlobCreated.self, from: result.body) else {
                        Log.write("phone: relay refused an image for \(requestId): \(result.status) \(result.errorCode ?? "")")
                        return
                    }
                    uploaded.append(LinkImage(
                        index: upload.index, blobId: created.blobId, byteSize: upload.ciphertext.count, sha256: LinkImage.digest(upload.ciphertext),
                        width: upload.encoded.width, height: upload.encoded.height, format: upload.encoded.format,
                        question: upload.image.question, option: upload.image.option, expiresAt: created.expiresAt
                    ))
                }
            }
            uploads.notify(queue: .main) { [weak self] in
                self?.changeDelivery(requestId) { $0.uploadsFinished(pairingId, images: uploaded) }
            }
        }
    }

    /// The request ended: its blobs leave the relay now rather than at their expiry, or
    /// once the uploads still on the way ended.
    private func endImages(_ requestId: String) {
        changeDelivery(requestId) { _ = $0.end() }
    }

    /// Deletes the images of the oldest timed-out requests once too many wait for a late
    /// answer; the devices then say the images are on this Mac.
    private func limitLateImages() {
        let late = lateAnswerable.compactMap { requestId, entry in
            imageDeliveries[requestId].map { (requestId: requestId, imageCount: $0.imageCount, timedOut: entry.at) }
        }
        for requestId in ImageDelivery.lateToEnd(late) { endImages(requestId) }
    }

    /// How long the relay keeps a request's images: as long as the request, or for one
    /// that can be answered late, as long as that and the relay allow.
    private func imageExpiry(for request: LinkRequest, item: Item) -> Date {
        let expiresAt = expiry(for: request, item: item)
        guard LinkPresentation.canAnswerLate(request) else { return expiresAt }
        return max(expiresAt, Date().addingTimeInterval(Self.longestBlobLife))
    }

    private func deleteBlobs(of requestId: String, from pairingIds: Set<String>) {
        for pairingId in pairingIds {
            connections[pairingId]?.call("DELETE", RelayBlobs.deleteAction(requestId: requestId), signed: true, body: { _ in Data() }) { result in
                if !result.ok { Log.write("phone: relay kept the images of \(requestId): \(result.status) \(result.errorCode ?? "")") }
            }
        }
    }

    private func tick() {
        guard let coordinator else { return }
        let now = Date()
        RelayVersions.shared.recheckIfDue(now: now)
        if let code = pairingCode, let waiting = pairings.first(where: { $0.pairingId == code.pairingId && $0.state == .waiting }),
           now.timeIntervalSince(waiting.createdAt) > Self.codeLifetime {
            cancelPairing()
            pairingError = "The pairing code expired after 10 minutes. Pair again for a new one."
        }
        recentlyResolved = recentlyResolved.filter { now.timeIntervalSince($0.value.at) < Self.recentLifetime }
        lateAnswerable = lateAnswerable.filter { now.timeIntervalSince($0.value.at) < LateMailbox.lifetime }
        let liveIDs = Set(coordinator.items.map(\.id))
        for (itemID, entry) in pushed where !liveIDs.contains(itemID) {
            // The caller went away (Ctrl-C, a hook timeout) without an answer.
            pushed[itemID] = nil
            resolve(itemID.uuidString, pairingIds: entry.pairingIds, outcome: .dismissed, answering: nil, agent: entry.sent.request.session.codingAgent)
        }
        // A paired Mac shows every request at once, as the user may sit at either Mac. A
        // phone gets one only under its push rules.
        let macTargets = Set(paired.filter { $0.isMac == true }.map(\.pairingId))
        let phoneTargets = Set(paired.filter { $0.isMac != true }.map(\.pairingId))
        guard !macTargets.isEmpty || !phoneTargets.isEmpty else { return }
        // A request's images go to every pairing's relay up front, so a phone that gets the
        // request later under its push rules finds them there.
        let allTargets = macTargets.union(phoneTargets)
        var presence: MacPresence?
        for item in coordinator.items where !item.isNeeds {
            // The phone should see the risk verdict, and a hard deny must never be offered
            // as approvable, so a request waits while its check runs.
            if case .checking = item.risk { continue }
            var wanted = item.source == .caller && item.lateEntryID == nil ? macTargets : []
            if !phoneTargets.isEmpty {
                let current = presence ?? Self.samplePresence()
                presence = current
                if PushPolicy.shouldPush(
                    source: item.source, config: coordinator.config.phone, openFor: now.timeIntervalSince(item.received), presence: current,
                    engagedOnMac: item.engaged
                ) { wanted.formUnion(phoneTargets) }
            }
            if var entry = pushed[item.id] {
                let fresh = linkRequest(for: item, previous: entry.sent)
                let joining = phonesReady(
                    requestId: fresh.requestId, images: item.request.images, expiresAt: imageExpiry(for: fresh, item: item), to: allTargets
                ).intersection(wanted).subtracting(entry.pairingIds)
                let changed = Self.needsUpdate(entry.sent, fresh)
                guard changed || !joining.isEmpty else { continue }
                if changed { send(fresh, kind: .update, item: item, to: entry.pairingIds) }
                send(fresh, kind: .request, item: item, to: joining)
                entry.sent = fresh
                entry.pairingIds.formUnion(joining)
                pushed[item.id] = entry
                continue
            }
            guard !wanted.isEmpty else { continue }
            let request = linkRequest(for: item, previous: nil)
            let ready = phonesReady(
                requestId: request.requestId, images: item.request.images, expiresAt: imageExpiry(for: request, item: item), to: allTargets
            ).intersection(wanted)
            guard !ready.isEmpty else { continue }
            send(request, kind: .request, item: item, to: ready)
            pushed[item.id] = Pushed(pairingIds: ready, sent: request)
        }
        pushNeeds(coordinator: coordinator, macTargets: macTargets, phoneTargets: phoneTargets, now: now)
        // A request that ended before it went out still has its uploads to end.
        let liveRequestIds = Set(coordinator.items.map(\.id.uuidString) + coordinator.needsStore.items.map { LinkPresentation.needsRequestId($0.id) })
        for requestId in imageDeliveries.keys where !liveRequestIds.contains(requestId) && lateAnswerable[requestId] == nil {
            endImages(requestId)
        }
    }

    /// Needs items go to paired Macs at once, as requests do, and to phones under the same
    /// policy as requests. One the user parked with "Not now" on the Mac stays parked:
    /// they have seen it and chose to wait. A needs item has no deadline, so the relay
    /// keeps it close to its longest.
    private func pushNeeds(coordinator: Coordinator, macTargets: Set<String>, phoneTargets: Set<String>, now: Date) {
        let open = coordinator.needsStore.items
        let openIDs = Set(open.map(\.id))
        for (needsID, pairingIds) in pushedNeeds where !openIDs.contains(needsID) {
            // Replaced by a newer automatic item from the same session without an ending.
            pushedNeeds[needsID] = nil
            resolve(LinkPresentation.needsRequestId(needsID), pairingIds: pairingIds, outcome: .movedOn, answering: nil)
        }
        let allTargets = macTargets.union(phoneTargets)
        for record in open where !record.parked {
            var wanted = macTargets
            if PushPolicy.shouldPushNeeds(config: coordinator.config.phone, openFor: now.timeIntervalSince(record.created)) {
                wanted.formUnion(phoneTargets)
            }
            let sentTo = pushedNeeds[record.id] ?? []
            guard !wanted.subtracting(sentTo).isEmpty else { continue }
            let request = LinkRequest(
                requestId: LinkPresentation.needsRequestId(record.id),
                macName: macName,
                request: Self.withoutCallKey(record.request),
                receivedAt: record.created,
                deadline: nil,
                queued: false,
                extendBy: nil,
                hardDeny: false,
                risk: nil
            )
            let expiresAt = now.addingTimeInterval(6 * 24 * 3600)
            // The images go to every pairing's relay up front, as a request's do, so a
            // phone that gets the item later under its push rules finds them there.
            let ready = phonesReady(requestId: request.requestId, images: record.images, expiresAt: expiresAt, to: allTargets)
                .intersection(wanted).subtracting(sentTo)
            guard !ready.isEmpty else { continue }
            send(request, kind: .request, expiresAt: expiresAt, to: ready, imageCount: record.images?.count ?? 0)
            pushedNeeds[record.id, default: []].formUnion(ready)
        }
    }

    /// The Mac's presence. The headless test daemon can set STEW_PHONE_PRESENCE instead.
    static func samplePresence() -> MacPresence {
        if Paths.headless, let forced = ProcessInfo.processInfo.environment["STEW_PHONE_PRESENCE"] {
            return forced == "away" ? MacPresence(idleSeconds: .infinity, screenLocked: true) : MacPresence(idleSeconds: 0, screenLocked: false)
        }
        return MacPresence.sampled()
    }

    /// Pairing from the socket exists only in the headless test daemon. On the real daemon
    /// a phone pairs through the settings window alone, so no local process can pair a
    /// phone of its own and approve its own requests.
    private func control(_ control: String) -> String? {
        let words = control.split(separator: " ").map(String.init)
        if let reply = PeerRelay.shared.control(words) { return reply }
        guard Paths.headless, words.first == "phone", words.count >= 2 else { return nil }
        switch words[1] {
        case "pair":
            startPairing()
            return "started"
        case "code":
            return pairingCode?.text ?? pairingError ?? "waiting"
        case "verification":
            return confirming.flatMap(verificationCode(for:)) ?? "none"
        case "confirm":
            guard let pairing = confirming else { return "nothing to confirm" }
            return confirm(pairing.pairingId, digits: words.dropFirst(2).joined()) ? "confirmed" : "wrong digits"
        case "unpair":
            for pairing in pairings { unpair(pairing.pairingId) }
            return "unpaired"
        case "state":
            let connected = statuses.values.filter { $0 == .connected }.count
            return "pairings=\(pairings.count) paired=\(paired.count) confirming=\(confirming == nil ? 0 : 1) connected=\(connected) pushed=\(pushed.count) needs=\(pushedNeeds.count)"
        default:
            return "unknown phone control"
        }
    }
}

extension MacPresence {
    /// Idle time from the last keyboard, mouse or trackpad event, and the lock state of
    /// the login session. Reading the idle time needs no Accessibility permission.
    static func sampled() -> MacPresence {
        let anyInput = CGEventType(rawValue: ~0) ?? .null
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
        return MacPresence(idleSeconds: idle, screenLocked: locked)
    }
}
