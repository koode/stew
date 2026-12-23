import Foundation
import StewCore
import StewLink

/// This Mac in the phone's part of another Mac's pairing: that Mac's requests show on this
/// Mac's panel, and the answers go back through the relay, end to end encrypted, as a
/// phone's do.
///
/// Pairing two Macs makes two relay pairings, one per direction. Mac A shows a code
/// (`stew pair code`); Mac B joins it (`stew pair CODE`) and shows six digits, which the
/// user types on A's panel, as for an iPhone. B's panel asks whether A may answer B's
/// requests too. Once the user allows it, B makes a pairing of its own and hands its code
/// to A through the first one; A joins it, and B takes it at once because it comes from
/// A's keys. Neither step can happen from the command line alone: a pairing lets the
/// other Mac approve requests, so a process on either Mac must not be able to pair a
/// device of its own.
final class PeerRelay: ObservableObject {
    static let shared = PeerRelay()

    enum JoinState: Equatable {
        case registering, joined, approved, linked
        case failed(String)

        var text: String {
            switch self {
            case .registering: "registering"
            case .joined: "joined"
            case .approved: "approved"
            case .linked: "linked"
            case .failed(let message): "error: \(message)"
            }
        }
    }

    private weak var coordinator: Coordinator?
    private var connections: [String: RelayConnection] = [:]
    private var replayGuards: [String: ReplayGuard] = [:]
    /// Where this Mac's own pairing with another Mac is, for `stew pair code` and
    /// Settings ▸ Remote to follow.
    enum HostState: Equatable {
        case waiting
        case confirming(String)
        case paired(String)
        /// Both ways: the other Mac took this Mac's pairing, and this Mac joined its own.
        case linked(String)
        case gone

        var text: String {
            switch self {
            case .waiting: "waiting"
            case .confirming(let name): "confirming \(name)"
            case .paired(let name): "paired \(name)"
            case .linked(let name): "linked \(name)"
            case .gone: "gone"
            }
        }
    }

    /// Joins this process started, for `stew pair CODE` and Settings ▸ Remote to follow.
    /// Published, as every change to the joined pairings comes with a change here.
    @Published private var joinStates: [String: JoinState] = [:]
    /// The relay link of each joined pairing, for Settings ▸ Remote.
    @Published private(set) var statuses: [String: RelayConnection.Status] = [:]
    /// The panel items asking to allow another Mac, by joined pairing: they go when the
    /// pairing ends before the user answered.
    private var approveAsks: [String: Item] = [:]
    private var handoverTimers: [String: Timer] = [:]
    /// How long the reverse pairing's code keeps being handed over while the other Mac
    /// waits for the user to type the digits.
    static let handoverLifetime: TimeInterval = 600

    private var phone: PhoneLink { PhoneLink.shared }
    private var store: PhoneStore? { phone.linkStore }
    var joined: [JoinedPairing] { store?.joined ?? [] }

    func start(coordinator: Coordinator) {
        self.coordinator = coordinator
        coordinator.onPeerEngaged = { [weak self] item in self?.sendViewing(item) }
        coordinator.onPeerFront = { [weak self] item, atFront in self?.sendFront(item, atFront: atFront) }
        coordinator.onPeerExtend = { [weak self] item, choice in self?.sendMoreTime(item, choice) }
        coordinator.onPeerLateAnswer = { [weak self] entryID, late, response, completion in
            self?.answerLate(entryID, late, response, completion: completion) ?? completion(nil)
        }
        for pairing in joined {
            connect(pairing)
            // A join the user had not answered yet asks again; one approved but not handed
            // over yet tries again.
            if !pairing.approved { askToApprove(pairing) } else if pairing.linkedPairing == nil { handOver(pairing) }
        }
    }


    /// Joins another Mac's pairing with its code. Returns the six digits to type on that
    /// Mac, or why it cannot join. The relay call runs on; `joinState` follows it.
    func join(_ text: String, handedOver: Bool = false, linkedPairing: String? = nil) -> Result<(pairingId: String, digits: String), JoinRefusal> {
        guard let store else { return .failure(JoinRefusal("stew's link is not ready")) }
        let code: PairingCode
        do {
            code = try PairingCode(text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return .failure(JoinRefusal("that is not a stew pairing code"))
        }
        let identity = store.identity
        guard code.macKeys != identity.publicKeys else { return .failure(JoinRefusal("that code is this Mac's own")) }
        guard !joined.contains(where: { $0.pairingId == code.pairingId }) else { return .failure(JoinRefusal("this Mac already joined that code")) }
        let digits = code.verificationCode(phoneSigning: identity.publicKeys.signing)
        let pairing = JoinedPairing(code: code, approved: handedOver, handedOver: handedOver, linkedPairing: linkedPairing, joinedAt: Date())
        joinStates[code.pairingId] = .registering
        do {
            let channel = try pairing.channel(identity: identity)
            let hello = try channel.seal(
                LinkHello(phoneName: phone.macName, phoneKeys: identity.publicKeys, isMac: true),
                kind: .hello, requestId: "pairing", expiresAt: Date().addingTimeInterval(3600)
            )
            let registration = RelayRegistration(
                registrationToken: code.registrationToken, deviceToken: nil, environment: nil, phoneKeys: identity.publicKeys, hello: hello
            )
            let body = try LinkJSON.encode(registration)
            let connection = makeConnection(code)
            connection.post("device", signed: false, body: { _ in body }) { [weak self] result in
                connection.stop()
                guard let self else { return }
                guard result.ok else {
                    let reason = result.status == 0 ? "cannot reach the relay at \(code.relay)" : "the relay refused (\(result.errorCode ?? String(result.status)))"
                    self.joinStates[code.pairingId] = .failed(reason)
                    Log.write("peer: joining \(code.macName) failed: \(reason)")
                    return
                }
                store.upsertJoined(pairing)
                self.joinStates[code.pairingId] = handedOver ? .linked : .joined
                self.connect(pairing)
                if handedOver {
                    Log.write("peer: joined the pairing \(code.macName) made for its own requests")
                } else {
                    self.askToApprove(pairing)
                }
            }
        } catch {
            joinStates[code.pairingId] = nil
            return .failure(JoinRefusal("\(error)"))
        }
        return .success((code.pairingId, digits))
    }

    struct JoinRefusal: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    func joinState(_ pairingId: String) -> JoinState? {
        if let pairing = joined.first(where: { $0.pairingId == pairingId }) {
            // Both ways only once the other Mac has joined this Mac's pairing too.
            let ownPaired = phone.pairings.contains { $0.pairingId == pairing.linkedPairing && $0.state == .paired }
            if pairing.handedOver || ownPaired { return .linked }
            return pairing.approved ? .approved : .joined
        }
        return joinStates[pairingId]
    }

    /// The user decides on this Mac's panel whether the other Mac may answer this Mac's
    /// requests. Denying leaves the pairing.
    private func askToApprove(_ pairing: JoinedPairing) {
        guard let coordinator, let store else { return }
        let digits = pairing.code.verificationCode(phoneSigning: store.identity.publicKeys.signing)
        let request = StewRequest(
            session: SessionInfo(name: "stew"),
            prompt: .permission(PermissionRequest(
                action: "Pair with \(pairing.macName), both ways",
                reason: "\(pairing.macName)'s requests then show here, and this Mac's requests show there; either Mac can answer them. To finish, type \(digits) on \(pairing.macName)'s panel."
            )),
            timeout: PhoneLink.codeLifetime
        )
        let pairingId = pairing.pairingId
        approveAsks[pairingId] = coordinator.showOwn(request) { [weak self] response in
            self?.approveAsks[pairingId] = nil
            guard let self else { return }
            if response.status == .approved {
                self.approve(pairingId)
            } else {
                Log.write("peer: the user did not pair with \(pairing.macName) (\(response.status.rawValue))")
                self.leave(pairingId)
            }
        }
    }

    private func approve(_ pairingId: String) {
        guard let store, var pairing = joined.first(where: { $0.pairingId == pairingId }) else { return }
        pairing.approved = true
        store.upsertJoined(pairing)
        joinStates[pairingId] = .approved
        handOver(pairing)
    }

    /// Makes this Mac's pairing for its own requests and hands its code to the other Mac
    /// through the pairing just joined. That Mac takes it only once the user typed the
    /// digits there, so this tries again every few seconds until it does.
    private func handOver(_ pairing: JoinedPairing) {
        let pairingId = pairing.pairingId
        phone.startReversePairing(expectedPeer: pairing.code.macKeys, linkedJoin: pairingId) { [weak self] code in
            guard let self, let code else {
                self?.joinStates[pairingId] = .failed("could not make the pairing for this Mac's own requests")
                return
            }
            let started = Date()
            self.sendPeerLink(code, over: pairingId)
            self.handoverTimers[pairingId]?.invalidate()
            self.handoverTimers[pairingId] = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
                guard let self, let current = self.joined.first(where: { $0.pairingId == pairingId }), current.linkedPairing == nil,
                      Date().timeIntervalSince(started) < Self.handoverLifetime else {
                    timer.invalidate()
                    self?.handoverTimers[pairingId] = nil
                    return
                }
                self.sendPeerLink(code, over: pairingId)
            }
        }
    }

    private func sendPeerLink(_ code: PairingCode, over pairingId: String) {
        let answer = LinkAnswer(requestId: LinkPeer.requestId, choice: .peerLink(code.text), phoneName: phone.macName)
        send(answer, over: pairingId) { [weak self] result in
            guard let self, let result, result.accepted, let store,
                  var pairing = self.joined.first(where: { $0.pairingId == pairingId }) else { return }
            pairing.linkedPairing = code.pairingId
            store.upsertJoined(pairing)
            self.joinStates[pairingId] = .linked
            self.handoverTimers.removeValue(forKey: pairingId)?.invalidate()
            Log.write("peer: \(pairing.macName) took this Mac's pairing; requests go both ways")
        }
    }


    private func makeConnection(_ code: PairingCode) -> RelayConnection {
        let connection = RelayConnection(pairingId: code.pairingId, relay: code.relay, identity: store!.identity)
        connection.side = .phone
        return connection
    }

    private func connect(_ pairing: JoinedPairing) {
        guard store != nil, connections[pairing.pairingId] == nil else { return }
        let connection = makeConnection(pairing.code)
        let pairingId = pairing.pairingId
        connection.onFrame = { [weak self] frame in self?.received(frame, pairingId: pairingId) ?? .handled }
        connection.onStatus = { [weak self] status in self?.statuses[pairingId] = status }
        connection.onStop = { [weak self] reason in
            if case .unpaired = reason { self?.forget(pairingId, cascade: true) }
        }
        connections[pairingId] = connection
        connection.connect()
    }

    private func received(_ frame: RelayFrame, pairingId: String) -> RelayConnection.FrameHandling {
        guard let store, let coordinator, let pairing = joined.first(where: { $0.pairingId == pairingId }),
              frame.type == .envelope, let channel = try? pairing.channel(identity: store.identity) else { return .handled }
        var replay = replayGuards[pairingId] ?? ReplayGuard()
        defer { replayGuards[pairingId] = replay }
        do {
            switch frame.envelope.kind {
            case .request:
                let request = try channel.open(frame.envelope, as: LinkRequest.self, replay: &replay)
                guard request.requestId == frame.envelope.requestId, PeerCopy.shows(request.request) else { return .handled }
                let images = PeerCopy.images(of: request, folder: coordinator.imageStore.newFolder())
                let copy = coordinator.showPeerCopy(
                    request.request, images: images.map(\.image), imagesNotShown: PeerCopy.imagesNotShown(of: request, shown: images.count),
                    risk: PeerCopy.risk(of: request), confirmation: request.confirmation, clock: PeerCopy.clock(of: request),
                    countsFront: request.countsPeerFront == true, latestEnd: PeerCopy.latestEnd(of: request), from: pairing.macName, linkID: request.requestId
                ) { [weak self] item, response in
                    self?.answer(item, response, over: pairingId)
                }
                // The copy shows at once; each image takes its place when it is here.
                if let copy { for image in images { download(image, for: copy, channel: channel, over: pairingId) } }
            case .update:
                // The other Mac's risk check ended after it sent the request.
                let update = try channel.open(frame.envelope, as: LinkRequest.self, replay: &replay)
                guard update.requestId == frame.envelope.requestId else { return .handled }
                coordinator.updatePeerCopy(
                    linkID: update.requestId, risk: PeerCopy.risk(of: update), confirmation: update.confirmation, clock: PeerCopy.clock(of: update),
                    countsFront: update.countsPeerFront == true
                )
            case .resolved:
                // A copy that timed out there is recorded here as missed. One that cannot be
                // read still goes, as before, without a record.
                let resolved = try? channel.open(frame.envelope, as: LinkResolved.self, replay: &replay)
                if let resolved, resolved.requestId == frame.envelope.requestId, resolved.late == true {
                    lateClosed(resolved, from: pairing.macName)
                    return .handled
                }
                let missed = resolved.map { $0.requestId == frame.envelope.requestId && $0.outcome.isMissed && $0.late != true } ?? false
                coordinator.endPeerCopy(linkID: frame.envelope.requestId, missed: missed)
            case .unpair:
                _ = try channel.open(frame.envelope, as: LinkUnpair.self, replay: &replay)
                forget(pairingId, cascade: true)
                return .finished
            default:
                break
            }
        } catch {
            Log.write("peer: refused a message from \(pairing.macName): \(error)")
        }
        return .handled
    }

    /// Downloads one of a copy's images from the relay and decrypts it, as the iPhone does.
    /// A relay that cannot be reached is asked again a few times.
    private func download(_ incoming: PeerCopy.IncomingImage, for item: Item, channel: LinkChannel, over pairingId: String, attempt: Int = 1) {
        let path = incoming.image.path
        guard let requestId = item.peerLinkID, let connection = connections[pairingId] else {
            coordinator?.peerImageArrived(item, path: path, contents: nil)
            return
        }
        connection.call("GET", RelayBlobs.downloadAction(incoming.link.blobId), signed: true, timeout: 30, body: { _ in Data() }) { [weak self] result in
            guard let self else { return }
            if result.ok {
                let contents = try? channel.openBlob(result.body, image: incoming.link, requestId: requestId)
                if contents == nil { Log.write("peer: an image of \(requestId) from \(item.peer ?? "the other Mac") does not decrypt") }
                coordinator?.peerImageArrived(item, path: path, contents: contents)
                return
            }
            let status = result.noRelayReply ? 0 : result.status
            if let wait = PeerCopy.imageRetryDelay(attempt: attempt, status: status) {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    self?.download(incoming, for: item, channel: channel, over: pairingId, attempt: attempt + 1)
                }
                return
            }
            Log.write("peer: no image of \(requestId) from the relay: \(result.status) \(result.errorCode ?? "")")
            coordinator?.peerImageArrived(item, path: path, contents: nil)
        }
    }

    /// An answer given on this Mac's panel goes back as the phone's answer would.
    private func answer(_ item: Item, _ response: StewResponse, over pairingId: String) {
        guard let linkID = item.peerLinkID,
              let choice = PeerCopy.choice(for: response, to: item.request, flow: item.flow) else { return }
        let peerName = item.peer ?? "the other Mac"
        let answer = LinkAnswer(
            requestId: linkID, choice: choice, note: response.note, phoneName: phone.macName,
            confirmed: PeerCopy.confirmed(choice, shown: item.peerConfirmation)
        )
        send(answer, over: pairingId) { [weak self] result in
            guard let result, !result.accepted else { return }
            self?.coordinator?.showNotice(NotifyRequest(title: "\(peerName) did not take the answer", body: result.message, level: .warning))
        }
    }

    /// A late answer given here to a request that timed out on the other Mac goes back as
    /// the phone's late answer would. The completion gets nil when the answer is not one
    /// that Mac takes, or did not reach it.
    private func answerLate(_ entryID: UUID, _ late: Coordinator.PeerLate, _ response: StewResponse, completion: @escaping (LinkResult?) -> Void) {
        guard let pairingId = joined.first(where: { $0.macName == late.peer })?.pairingId,
              let choice = PeerCopy.lateChoice(for: response, to: late.request) else {
            completion(nil)
            return
        }
        let answer = LinkAnswer(
            requestId: entryID.uuidString, choice: choice, note: response.note, phoneName: phone.macName,
            confirmed: PeerCopy.confirmed(choice, shown: late.confirmation)
        )
        send(answer, over: pairingId, completion: completion)
    }

    /// The other Mac's timed-out request stopped waiting for a late answer. An answer
    /// from this Mac is recorded when that Mac accepts it, so only one from elsewhere, or
    /// a dismissal there, is recorded here.
    private func lateClosed(_ resolved: LinkResolved, from peer: String) {
        guard let entryID = UUID(uuidString: resolved.requestId), resolved.answeredHere != true else { return }
        coordinator?.peerLateClosed(
            entryID: entryID, outcome: PeerCopy.lateOutcome(resolved.outcome), answeredOn: resolved.answeredOn, peer: peer
        )
    }

    /// The user started answering here: the other Mac pauses its clock, as for a phone
    /// that has the request open.
    private func sendViewing(_ item: Item) {
        sendNews(.viewing, about: item)
    }

    /// The copy reached or left the front of this panel: the other Mac counts its time
    /// here while nobody is at it.
    private func sendFront(_ item: Item, atFront: Bool) {
        sendNews(atFront ? .atFront : .leftFront, about: item)
    }

    /// More time, or "Give me 5 min", on the copy: the other Mac's clock decides, and its
    /// next update brings the new deadline. A refusal, such as for a request still waiting
    /// for its turn there, only goes to the log.
    private func sendMoreTime(_ item: Item, _ choice: LinkChoice) {
        sendNews(choice, about: item) { result in
            if let result, !result.accepted { Log.write("peer: more time refused: \(result.message)") }
        }
    }

    /// A message about a copy that is not its answer, to the Mac it came from.
    private func sendNews(_ choice: LinkChoice, about item: Item, completion: @escaping (LinkResult?) -> Void = { _ in }) {
        guard let linkID = item.peerLinkID,
              let pairingId = joined.first(where: { $0.macName == item.peer })?.pairingId else { return }
        send(LinkAnswer(requestId: linkID, choice: choice, phoneName: phone.macName), over: pairingId, completion: completion)
    }

    private func send(_ answer: LinkAnswer, over pairingId: String, completion: @escaping (LinkResult?) -> Void) {
        guard let store, let pairing = joined.first(where: { $0.pairingId == pairingId }),
              let channel = try? pairing.channel(identity: store.identity),
              let envelope = try? channel.seal(answer, kind: .answer, requestId: answer.requestId, expiresAt: Date().addingTimeInterval(120)) else {
            completion(nil)
            return
        }
        let connection = connections[pairingId] ?? makeConnection(pairing.code)
        connection.send(envelope) { result in
            guard result.ok, let reply = try? LinkJSON.decode(RelayAnswerReply.self, from: result.body),
                  reply.result.replyTo == envelope.messageId else {
                completion(nil)
                return
            }
            var replay = ReplayGuard()
            completion(try? channel.open(reply.result, as: LinkResult.self, replay: &replay))
        }
    }


    /// Leaves a joined pairing: the other Mac hears about it through the relay. `cascade`
    /// also ends this Mac's own pairing with that Mac, so both directions go together.
    func leave(_ pairingId: String, cascade: Bool = true) {
        guard let store, let pairing = joined.first(where: { $0.pairingId == pairingId }) else { return }
        if let channel = try? pairing.channel(identity: store.identity),
           let envelope = try? channel.seal(LinkUnpair(reason: "Unpaired on \(phone.macName)."), kind: .unpair, requestId: "pairing", expiresAt: Date().addingTimeInterval(3600)) {
            let connection = connections.removeValue(forKey: pairingId) ?? makeConnection(pairing.code)
            connection.send(envelope) { _ in connection.stop() }
        }
        forget(pairingId, cascade: cascade)
    }

    /// Forgets a joined pairing without telling the relay, after the other Mac ended it.
    func forget(_ pairingId: String, cascade: Bool) {
        guard let store, let pairing = joined.first(where: { $0.pairingId == pairingId }) else { return }
        store.removeJoined(pairingId)
        connections.removeValue(forKey: pairingId)?.stop()
        statuses[pairingId] = nil
        replayGuards[pairingId] = nil
        joinStates[pairingId] = nil
        if let ask = approveAsks.removeValue(forKey: pairingId) { coordinator?.dropOwn(ask) }
        handoverTimers.removeValue(forKey: pairingId)?.invalidate()
        coordinator?.dropPeerCopies(from: pairing.macName)
        if cascade {
            for own in phone.pairings where own.linkedJoin == pairingId || own.pairingId == pairing.linkedPairing {
                phone.unpair(own.pairingId)
            }
        }
    }


    /// One line per paired Mac: its name, which directions work, and whether the relay
    /// link is up.
    func describe() -> [String] {
        var lines: [String] = []
        var seen = Set<String>()
        for pairing in joined {
            let own = phone.pairings.first { $0.linkedJoin == pairing.pairingId || $0.pairingId == pairing.linkedPairing }
            let both = own?.state == .paired
            let link = connections[pairing.pairingId]?.status == .connected ? "connected" : "not connected"
            lines.append("\(pairing.macName)\t\(both ? "both ways" : "its requests show here")\t\(link)")
            seen.insert(pairing.macName)
        }
        for own in phone.paired where own.isMac == true && !seen.contains(own.phoneName ?? "") {
            lines.append("\(own.phoneName ?? "Mac")\tthis Mac's requests show there\t-")
        }
        return lines
    }

    /// Every paired iPhone and Mac, a Mac once whichever directions it is paired in.
    var devices: [RemoteDevice] {
        let own = phone.paired.map { pairing in
            RemoteDevices.Own(
                pairingId: pairing.pairingId, name: pairing.phoneName, isMac: pairing.isMac == true,
                pairedAt: pairing.pairedAt ?? pairing.createdAt, linkedJoin: pairing.linkedJoin
            )
        }
        let joins = joined.map { pairing in
            RemoteDevices.Joined(pairingId: pairing.pairingId, macName: pairing.macName, joinedAt: pairing.joinedAt, linkedPairing: pairing.linkedPairing)
        }
        return RemoteDevices.list(own: own, joined: joins)
    }

    /// Ends the pairing with a device in every direction it has.
    func unpair(_ device: RemoteDevice) {
        if let joinedPairingId = device.joinedPairingId { leave(joinedPairingId) }
        if let ownPairingId = device.ownPairingId, phone.pairings.contains(where: { $0.pairingId == ownPairingId }) {
            phone.unpair(ownPairingId)
        }
    }

    func hostState(_ pairingId: String) -> HostState {
        guard let own = phone.pairings.first(where: { $0.pairingId == pairingId }) else { return .gone }
        let name = own.phoneName ?? "Mac"
        let linked = joined.contains { $0.pairingId == own.linkedJoin || $0.linkedPairing == own.pairingId }
        switch own.state {
        case .paired: return linked ? .linked(name) : .paired(name)
        case .confirming: return .confirming(name)
        case .waiting: return .waiting
        }
    }

    /// Sample state for `stew snapshot`, which never starts the relay. The joined
    /// pairings come from PhoneLink's sample store.
    func showSample(joinStates: [String: JoinState], statuses: [String: RelayConnection.Status]) {
        self.joinStates = joinStates
        self.statuses = statuses
    }

    /// Ends the pairing with a Mac by name, in both directions.
    func unpair(name: String) -> Bool {
        let wanted = name.lowercased()
        var found = false
        for pairing in joined where pairing.macName.lowercased() == wanted {
            leave(pairing.pairingId)
            found = true
        }
        for own in phone.pairings where own.isMac == true && own.phoneName?.lowercased() == wanted {
            phone.unpair(own.pairingId)
            found = true
        }
        return found
    }


    /// `peer …` controls from `stew pair`, `stew peers` and `stew unpair`. They start a
    /// pairing or report on it; the steps that let another Mac answer requests happen
    /// only on the panels.
    func control(_ words: [String]) -> String? {
        guard words.first == "peer", words.count >= 2 else { return nil }
        let argument = words.dropFirst(2).joined(separator: " ")
        switch words[1] {
        case "code":
            phone.startPairing()
            return "started"
        case "code-state":
            if let code = phone.pairingCode { return "code \(code.pairingId) \(code.text)" }
            return phone.pairingError.map { "error: \($0)" } ?? "waiting"
        case "host-state":
            return hostState(argument).text
        case "join":
            switch join(argument) {
            case .success(let joined): return "joined \(joined.pairingId) \(joined.digits)"
            case .failure(let refusal): return "error: \(refusal.message)"
            }
        case "join-state":
            return joinState(argument)?.text ?? "gone"
        case "list":
            // One line on the socket: the client reads a single line.
            return (try? String(decoding: JSONEncoder().encode(describe()), as: UTF8.self)) ?? "[]"
        case "unpair":
            return unpair(name: argument) ? "unpaired" : "no paired Mac is called \(argument)"
        default:
            return "unknown peer control"
        }
    }
}
