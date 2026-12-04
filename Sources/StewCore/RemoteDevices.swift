import Foundation

/// A device paired with this Mac, as Settings ▸ Remote lists it: an iPhone, or another
/// Mac once, whichever directions it is paired in.
///
/// Another Mac pairs through two relay pairings, one per direction: this Mac's own
/// pairing, which the other Mac took (this Mac's requests show there), and the other
/// Mac's pairing, which this Mac joined (its requests show here). Both make one row.
public struct RemoteDevice: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable { case iPhone, mac }

    /// Which requests reach where. An iPhone only ever answers this Mac's requests.
    public enum Reach: Equatable, Sendable {
        case bothWays
        /// The other Mac's requests show here; this Mac's do not go there yet.
        case theirsHere
        /// This Mac's requests show there; the other Mac's do not come here.
        case oursThere
    }

    public var kind: Kind
    public var name: String
    public var pairedAt: Date
    /// This Mac's pairing that the device took.
    public var ownPairingId: String?
    /// The other Mac's pairing that this Mac joined.
    public var joinedPairingId: String?

    public init(kind: Kind, name: String, pairedAt: Date, ownPairingId: String?, joinedPairingId: String?) {
        self.kind = kind
        self.name = name
        self.pairedAt = pairedAt
        self.ownPairingId = ownPairingId
        self.joinedPairingId = joinedPairingId
    }

    public var id: String { joinedPairingId ?? ownPairingId ?? name }

    public var reach: Reach {
        if kind == .iPhone { return .oursThere }
        switch (ownPairingId, joinedPairingId) {
        case (.some, .some): return .bothWays
        case (nil, .some): return .theirsHere
        default: return .oursThere
        }
    }
}

public enum RemoteDevices {
    /// One of this Mac's own pairings that a device took.
    public struct Own: Equatable, Sendable {
        public var pairingId: String
        public var name: String?
        public var isMac: Bool
        public var pairedAt: Date
        /// The other Mac's pairing this one goes with.
        public var linkedJoin: String?

        public init(pairingId: String, name: String?, isMac: Bool, pairedAt: Date, linkedJoin: String?) {
            self.pairingId = pairingId
            self.name = name
            self.isMac = isMac
            self.pairedAt = pairedAt
            self.linkedJoin = linkedJoin
        }
    }

    /// Another Mac's pairing that this Mac joined.
    public struct Joined: Equatable, Sendable {
        public var pairingId: String
        public var macName: String
        public var joinedAt: Date
        /// This Mac's own pairing that the other Mac took in return.
        public var linkedPairing: String?

        public init(pairingId: String, macName: String, joinedAt: Date, linkedPairing: String?) {
            self.pairingId = pairingId
            self.macName = macName
            self.joinedAt = joinedAt
            self.linkedPairing = linkedPairing
        }
    }

    /// One row per iPhone and per Mac, oldest pairing first. A Mac's two pairings go
    /// together by the ids each keeps of the other.
    public static func list(own: [Own], joined: [Joined]) -> [RemoteDevice] {
        var devices: [RemoteDevice] = []
        var matched = Set<String>()
        for join in joined {
            let partner = own.first { pairing in
                pairing.isMac && !matched.contains(pairing.pairingId)
                    && (pairing.linkedJoin == join.pairingId || join.linkedPairing == pairing.pairingId)
            }
            if let partner { matched.insert(partner.pairingId) }
            devices.append(RemoteDevice(
                kind: .mac, name: join.macName, pairedAt: min(join.joinedAt, partner?.pairedAt ?? join.joinedAt),
                ownPairingId: partner?.pairingId, joinedPairingId: join.pairingId
            ))
        }
        for pairing in own where !matched.contains(pairing.pairingId) {
            devices.append(RemoteDevice(
                kind: pairing.isMac ? .mac : .iPhone, name: pairing.name ?? (pairing.isMac ? "Mac" : "iPhone"),
                pairedAt: pairing.pairedAt, ownPairingId: pairing.pairingId, joinedPairingId: nil
            ))
        }
        return devices.enumerated()
            .sorted { ($0.element.pairedAt, $0.offset) < ($1.element.pairedAt, $1.offset) }
            .map(\.element)
    }
}

/// How far a numbered step of pairing is, in Settings ▸ Remote.
public enum PairingStepProgress: Equatable, Sendable { case done, active, upcoming }

/// The numbered steps of pairing another Mac in Settings ▸ Remote, and how far each is.
public enum MacPairingSteps {
    public typealias Progress = PairingStepProgress

    /// This Mac shows a code. Steps: open Enter a code on the other Mac, paste the code
    /// there, type the six digits it shows here, allow this Mac on its panel.
    public enum HostPhase: Equatable, Sendable {
        case waiting
        /// The other Mac joined; its six digits go in here.
        case confirming
        /// The digits matched; the other Mac's panel asks to allow this Mac.
        case paired
    }

    public static func host(_ phase: HostPhase) -> [Progress] {
        switch phase {
        case .waiting: [.active, .active, .upcoming, .upcoming]
        case .confirming: [.done, .done, .active, .upcoming]
        case .paired: [.done, .done, .done, .active]
        }
    }

    /// This Mac enters the other Mac's code. Steps: enter the code, type the six digits
    /// on the other Mac, allow the other Mac on this Mac's panel. The digits stay to type
    /// until both directions work: only then does this Mac learn the other one took them.
    public enum JoinPhase: Equatable, Sendable {
        case entering
        /// The relay has not taken the join yet.
        case registering
        case joined
        /// Allowed on this Mac's panel.
        case approved
    }

    public static func join(_ phase: JoinPhase) -> [Progress] {
        switch phase {
        case .entering: [.active, .upcoming, .upcoming]
        case .registering: [.done, .active, .upcoming]
        case .joined: [.done, .active, .active]
        case .approved: [.done, .active, .done]
        }
    }

    /// A refusal as the command line words it ("that is not a stew pairing code") as a
    /// sentence for the window.
    public static func sentence(_ message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return trimmed }
        let capitalized = first.uppercased() + trimmed.dropFirst()
        let ended = capitalized.last.map { ".!?".contains($0) } ?? false
        return ended ? capitalized : capitalized + "."
    }
}
