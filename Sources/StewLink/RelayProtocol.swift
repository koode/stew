import CryptoKit
import Foundation

/// Relay protocol versions. The envelope's own `v` versions the end-to-end format and does
/// not change with these. v2 is current; v1 is what relays and builds from before v2 speak.
public enum RelayVersion: Int, Codable, Sendable, Comparable {
    case v1 = 1, v2 = 2

    public static func < (lhs: RelayVersion, rhs: RelayVersion) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The path of a pairing call, such as /v2/pairings/{id}/socket.
    public func pairingPath(_ pairingId: String, _ action: String) -> String {
        "/v\(rawValue)/pairings/\(pairingId)/\(action)"
    }
}

public enum RelayProtocol {
    /// Every v2 response carries this header with the version.
    public static let versionHeader = "stew-protocol"
    /// A repeated envelope's response carries this header with the value "1".
    public static let duplicateHeader = "stew-duplicate"
    /// The WebSocket subprotocol a v2 socket offers.
    public static let subprotocol = "stew.relay.2"
    public static let infoPath = "/v2/info"
}

/// What GET /v2/info returns: the versions a relay serves, and its limits and timers.
public struct RelayInfo: Codable, Equatable, Sendable {
    public var protocols: [Int]
    public var maxBodyBytes: Int?
    public var maxClientFrameBytes: Int?
    public var heartbeatSeconds: Double?
    public var pongTimeoutSeconds: Double?
    public var idleCloseSeconds: Double?
    public var answerTimeoutSeconds: Double?
    /// True when the relay takes account leases: PUT /v2/pairings/{id}/lease, and a
    /// `lease` in the claim.
    public var leases: Bool?
    /// True when the relay refuses a Mac without a running lease (402 `plan_required`), so
    /// pairing an iPhone needs stew Pro.
    public var plans: Bool?
    /// True when the relay keeps request images: POST and GET /v2/pairings/{id}/blobs, and
    /// DELETE /v2/pairings/{id}/requests/{requestId}/blobs.
    public var blobs: Bool?
    /// The largest blob the relay takes, in bytes of ciphertext.
    public var maxBlobBytes: Int?
    /// How many blobs one request may have.
    public var maxBlobsPerRequest: Int?
    /// The longest the relay keeps a blob, whatever its `expiresAt` asks for.
    public var maxBlobLifetimeSeconds: Int?
    /// The oldest client of each platform the relay serves; see `RelayVersionGate`. Missing
    /// from relays that set no minimum.
    public var minimumVersions: RelayMinimumVersions?

    public init(
        protocols: [Int], heartbeatSeconds: Double? = nil, pongTimeoutSeconds: Double? = nil, leases: Bool? = nil, plans: Bool? = nil,
        blobs: Bool? = nil, maxBlobBytes: Int? = nil, maxBlobsPerRequest: Int? = nil, maxBlobLifetimeSeconds: Int? = nil,
        minimumVersions: RelayMinimumVersions? = nil
    ) {
        self.protocols = protocols
        self.heartbeatSeconds = heartbeatSeconds
        self.pongTimeoutSeconds = pongTimeoutSeconds
        self.leases = leases
        self.plans = plans
        self.blobs = blobs
        self.maxBlobBytes = maxBlobBytes
        self.maxBlobsPerRequest = maxBlobsPerRequest
        self.maxBlobLifetimeSeconds = maxBlobLifetimeSeconds
        self.minimumVersions = minimumVersions
    }

    public var acceptsLeases: Bool { leases == true }
    public var requiresPlan: Bool { plans == true }
    public var acceptsBlobs: Bool { blobs == true }
}

/// The relay's store for request images. Each blob is one image, sealed by the Mac with the
/// pairing's key (`LinkChannel.sealBlob`), so the relay never sees the image; only the
/// pairing's phone can read it, and it goes when the request ends.
public enum RelayBlobs {
    /// POST: the Mac uploads one blob (`RelayBlobUpload`), and gets `RelayBlobCreated`.
    public static let uploadAction = "blobs"
    /// What a relay that says `blobs` but no limits takes.
    public static let defaultMaxBytes = 2 * 1024 * 1024
    public static let defaultMaxPerRequest = 3
    /// The ChaCha20-Poly1305 nonce and tag around the image.
    public static let sealOverhead = 28

    /// GET, by the phone: the raw ciphertext.
    public static func downloadAction(_ blobId: String) -> String { "blobs/\(blobId)" }

    /// DELETE, by the Mac: every blob of the request, once it ended.
    public static func deleteAction(requestId: String) -> String { "requests/\(requestId)/blobs" }

    /// The largest image, before sealing, that fits the relay's limit.
    public static func maxImageBytes(_ info: RelayInfo) -> Int {
        (info.maxBlobBytes ?? defaultMaxBytes) - sealOverhead
    }
}

/// Body of POST /v2/pairings/{id}/blobs. `expiresAt` (Unix seconds) is when the relay may
/// drop the blob, at the latest: the request's deadline with a margin. The relay keeps it
/// no longer than its own `maxBlobLifetimeSeconds`.
public struct RelayBlobUpload: Codable, Equatable, Sendable {
    public var requestId: String
    public var expiresAt: Int
    public var ciphertext: Data

    public init(requestId: String, expiresAt: Int, ciphertext: Data) {
        self.requestId = requestId
        self.expiresAt = expiresAt
        self.ciphertext = ciphertext
    }
}

/// The relay's answer to an upload: the blob's id, its size and when it goes.
public struct RelayBlobCreated: Codable, Equatable, Sendable {
    public var blobId: String
    public var byteSize: Int
    public var expiresAt: Int

    public init(blobId: String, byteSize: Int, expiresAt: Int) {
        self.blobId = blobId
        self.byteSize = byteSize
        self.expiresAt = expiresAt
    }
}

/// What a client learns from asking a relay for GET /v2/info.
public enum RelayProbe: Equatable, Sendable {
    /// The relay speaks v2.
    case v2(RelayInfo)
    /// No /v2/info: the relay predates v2, so the client speaks v1 with it.
    case v1
    /// The relay answers, but serves no version this client speaks: stew needs an update.
    case unsupported
    /// Unreachable, or an error that says nothing about the version: ask again later.
    case unknown

    /// Decides from the response to GET /v2/info. Status 0 means no response.
    public static func decide(status: Int, body: Data) -> RelayProbe {
        switch status {
        case 200:
            guard let info = try? JSONDecoder().decode(RelayInfo.self, from: body) else { return .unknown }
            return info.protocols.contains(RelayVersion.v2.rawValue) ? .v2(info) : .unsupported
        case 404: return .v1
        case 426: return .unsupported
        default: return .unknown
        }
    }

    public var version: RelayVersion? {
        switch self {
        case .v2: .v2
        case .v1: .v1
        case .unsupported, .unknown: nil
        }
    }
}

/// When a client asks a relay for GET /v2/info again instead of using what it learned.
/// A v2 answer is otherwise kept for the life of the process, so nothing on the network
/// can talk the client back down to v1.
public enum RelayInfoRefresh {
    /// A relay without v2 may have been upgraded since.
    public static let recheckWithoutV2After: TimeInterval = 600
    /// The soonest a v2 relay that did not take leases is asked again for a lease: it may
    /// have been updated since, and a lease that never reaches it leaves a paid Mac
    /// refused until a restart.
    public static let recheckForLeasesAfter: TimeInterval = 60
    /// How long Settings ▸ Remote trusts what a relay said about needing a plan. Plans can be
    /// switched on at the relay while stew runs.
    public static let recheckPlanGateAfter: TimeInterval = 600
    /// The soonest a v2 relay that kept no images is asked again, before a request with
    /// images: it may have been updated since.
    public static let recheckForBlobsAfter: TimeInterval = 600

    public enum Purpose: Equatable, Sendable {
        /// Any call: the protocol version is what matters.
        case use
        /// A lease is ready to send.
        case lease
        /// The relay just stopped a link for want of a plan: what it supports may have changed.
        case planStop
        /// Settings ▸ Remote decides whether pairing needs stew Pro.
        case planGate
        /// A request with images is about to go to the phone.
        case blobs
        /// Whether the relay still asks for a newer client: it did before (asked again as
        /// `RelayVersionGate.shouldRecheck` says), or it refused a socket upgrade with 426,
        /// whose body a WebSocket client cannot read.
        case clientVersion
    }

    public static func shouldAsk(cached: RelayProbe?, age: TimeInterval, purpose: Purpose) -> Bool {
        switch cached {
        case nil, .unknown?:
            return true
        case .v1?, .unsupported?:
            return age >= recheckWithoutV2After
        case .v2(let info)?:
            switch purpose {
            case .use: return false
            case .lease: return !info.acceptsLeases && age >= recheckForLeasesAfter
            case .planStop: return true
            case .planGate: return age >= recheckPlanGateAfter
            case .blobs: return !info.acceptsBlobs && age >= recheckForBlobsAfter
            case .clientVersion: return true
            }
        }
    }
}

/// The relay's HTTP errors are JSON, `{"error": "<code>"}`. A client acts on the code, not
/// on the status: a proxy in front of the relay may put a page of its own in place of the
/// relay's response. Cloudflare does so for an origin's 502 and 504, so v2 uses neither,
/// and a 5xx without a code is a proxy's page, not the relay's answer.
public enum RelayErrorCode {
    /// The Mac has no socket to the relay; nothing was recorded.
    public static let macOffline = "mac_offline"
    /// The Mac did not return a result to an answer within `answerTimeoutSeconds`.
    public static let macTimeout = "mac_timeout"
    public static let rateLimited = "rate_limited"
    /// The pairing has no plan for what was asked; see `RelayPlanRequired`.
    public static let planRequired = "plan_required"
    /// 426: this client is older than the relay's minimum; see `RelayClientTooOld`.
    public static let clientTooOld = "client_too_old"

    private struct Body: Decodable {
        let error: String
    }

    /// The code in a relay error body, or nil when the body is not one.
    public static func read(_ body: Data) -> String? {
        try? JSONDecoder().decode(Body.self, from: body).error
    }

    /// Whether no answer from the relay itself came back: no response at all (status 0), or
    /// a 5xx without an error code, which a proxy in front of the relay sent. The request may
    /// or may not have reached the relay, as with a dropped connection.
    public static func noRelayReply(status: Int, body: Data) -> Bool {
        status == 0 || ((500..<600).contains(status) && read(body) == nil)
    }
}

/// A `plan_required` refusal: the pairing has no plan for what was asked. A client shows
/// `message` with an action that opens `upgradeURL`, keeps the pairing, and does not retry
/// by itself, since only the user can change the plan. It is never read as offline.
public struct RelayPlanRequired: Equatable, Sendable {
    /// The status of the refusal. Over HTTP clients go by the error code; only a refused
    /// socket upgrade, whose body a WebSocket client cannot read, goes by this status.
    public static let status = 402
    /// Opened in place of an upgrade URL that is missing or not allowed.
    public static let fallbackURL = URL(string: "https://stewcli.com/")!
    /// Shown when the relay sent no message, as on a refused socket upgrade.
    public static let fallbackMessage = "This needs a stew plan."
    /// The only host, with its subdomains, an upgrade URL may point at.
    public static let allowedHost = "stewcli.com"

    public var message: String
    public var upgradeURL: URL

    public init(message: String?, upgradeURL: String?) {
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.message = trimmed.isEmpty ? Self.fallbackMessage : trimmed
        self.upgradeURL = Self.allowedURL(upgradeURL) ?? Self.fallbackURL
    }

    /// The refusal of a socket upgrade with status 402, which carries no readable body.
    public static let socketRefusal = RelayPlanRequired(message: nil, upgradeURL: nil)

    private struct Body: Decodable {
        let error: String
        let message: String?
        let upgradeUrl: String?
    }

    /// The refusal in a relay error body, or nil when its code is not `plan_required`.
    public static func read(_ body: Data) -> RelayPlanRequired? {
        guard let decoded = try? JSONDecoder().decode(Body.self, from: body), decoded.error == RelayErrorCode.planRequired else { return nil }
        return RelayPlanRequired(message: decoded.message, upgradeURL: decoded.upgradeUrl)
    }

    /// The URL when it is https on stewcli.com or one of its subdomains, without a user or
    /// password and on the default port; nil otherwise. Anything else could send the user
    /// to a page the relay's operator chose, so it is never opened.
    public static func allowedURL(_ text: String?) -> URL? {
        guard let text, let components = URLComponents(string: text),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443,
              let host = components.host?.lowercased(),
              host == allowedHost || host.hasSuffix("." + allowedHost) else { return nil }
        return components.url
    }
}

/// What a phone's answer got back when it was not the Mac's result, read by error code.
public enum RelayAnswerRefusal: Equatable, Sendable {
    /// `mac_offline`: nothing was recorded, so the very same answer may go again.
    case macOffline
    /// `mac_timeout`: the answer is queued for the Mac, which did not return a result in
    /// time. On v2 the very same envelope sent again waits again, and gets a late result.
    case macTimeout
    /// `rate_limited`: wait the seconds of Retry-After.
    case rateLimited
    /// `plan_required`: show the message and the upgrade action; do not send it again.
    case planRequired(RelayPlanRequired)
    /// `client_too_old`: this app needs an update; send nothing more to the relay.
    case clientTooOld(RelayClientTooOld)
    /// No answer from the relay itself (see `RelayErrorCode.noRelayReply`): treat it like a
    /// dropped connection.
    case noRelayReply
    /// Any other refusal, with the relay's code.
    case other(code: String?)

    public static func read(status: Int, body: Data) -> RelayAnswerRefusal {
        switch RelayErrorCode.read(body) {
        // 503 from current relays; 504 from v1 and from v2 relays before mac_timeout moved to 503.
        case RelayErrorCode.macTimeout: return .macTimeout
        case RelayErrorCode.macOffline: return .macOffline
        case RelayErrorCode.rateLimited: return .rateLimited
        case RelayErrorCode.planRequired: return .planRequired(RelayPlanRequired.read(body) ?? RelayPlanRequired(message: nil, upgradeURL: nil))
        case RelayErrorCode.clientTooOld:
            guard let refusal = RelayClientTooOld.read(body) else { return .other(code: RelayErrorCode.clientTooOld) }
            return .clientTooOld(refusal)
        case let code?: return .other(code: code)
        case nil:
            // Cloudflare's page in place of the 504 mac_timeout of a v2 relay from before the
            // move to 503. Drop this once such relays have been gone for a TestFlight cycle.
            if status == 504 { return .macTimeout }
            return RelayErrorCode.noRelayReply(status: status, body: body) ? .noRelayReply : .other(code: nil)
        }
    }
}

extension RelayAuth {
    /// The scheme of the v2 `authorization` header.
    public static let scheme = "Stew-Ed25519"

    /// What a v2 auth header signs: the lines below joined with "\n", no newline at the end.
    public static func headerMessage(method: String, path: String, side: LinkSide, timestamp: Int, nonce: String, bodyHash: String) -> Data {
        Data(["stew-relay/2", method.uppercased(), path, side.rawValue, String(timestamp), nonce, bodyHash].joined(separator: "\n").utf8)
    }

    /// Lowercase hex SHA-256 of the exact body bytes; of no bytes for a GET.
    public static func bodyHash(_ body: Data?) -> String {
        Data(SHA256.hash(data: body ?? Data())).hexEncoded
    }

    /// `Stew-Ed25519 side=…, ts=…, nonce=…, sig=…` for one v2 call. Make a new one for every
    /// call, retries included: the relay accepts each nonce once.
    public static func header(
        method: String,
        path: String,
        side: LinkSide,
        body: Data?,
        identity: LinkIdentity,
        now: Date = Date(),
        nonce: Data = LinkRandom.bytes(16)
    ) throws -> String {
        let timestamp = Int(now.timeIntervalSince1970)
        let nonceText = nonce.base64URLEncoded
        let message = headerMessage(method: method, path: path, side: side, timestamp: timestamp, nonce: nonceText, bodyHash: bodyHash(body))
        let signature = try identity.sign(message)
        return "\(scheme) side=\(side.rawValue), ts=\(timestamp), nonce=\(nonceText), sig=\(signature.base64URLEncoded)"
    }
}

/// Body of the Mac's v2 claim. The auth header, signed by `macSigningKey`, proves the Mac
/// holds the key. `lease`, sent only to a relay that takes leases, gives the pairing the
/// account's plan from the start.
public struct RelayClaimV2: Codable, Equatable, Sendable {
    public var macSigningKey: Data
    public var registrationTokenHash: String
    public var lease: String?

    public init(code: PairingCode, identity: LinkIdentity, lease: String? = nil) {
        macSigningKey = identity.publicKeys.signing
        registrationTokenHash = code.registrationTokenHash
        self.lease = lease
    }
}

/// Body of PUT /v2/pairings/{id}/lease.
public struct RelayLease: Codable, Equatable, Sendable {
    public var lease: String

    public init(lease: String) {
        self.lease = lease
    }
}

/// Body of a v2 push token change; the auth header carries the phone's signature.
public struct RelayDeviceChange: Codable, Equatable, Sendable {
    public var deviceToken: String
    public var environment: String

    public init(deviceToken: String, environment: String) {
        self.deviceToken = deviceToken
        self.environment = environment
    }
}

/// The relay's first frame on a v2 socket.
public struct RelayReady: Codable, Equatable, Sendable {
    public var pairingId: String
    public var `protocol`: Int
    public var ackedSeq: Int
    public var heartbeatSeconds: Double?
}

/// A text frame from the relay on the Mac's socket.
public enum RelayIncoming: Equatable, Sendable {
    case pong
    case ready(RelayReady)
    case frame(RelayFrame)

    private struct Kind: Decodable {
        var t: String?
    }

    public static func decode(_ data: Data) throws -> RelayIncoming {
        if data == Data("pong".utf8) { return .pong }
        if try LinkJSON.decode(Kind.self, from: data).t == "ready" {
            return .ready(try LinkJSON.decode(RelayReady.self, from: data))
        }
        return .frame(try LinkJSON.decode(RelayFrame.self, from: data))
    }
}

/// What the Mac sends on its socket to say frames were handled.
public enum RelayAck {
    /// v2: everything up to `seq` is handled.
    public static func cumulative(pairingId: String, seq: Int) -> String {
        "{\"t\":\"ack\",\"pairingId\":\(jsonString(pairingId)),\"seq\":\(seq)}"
    }

    /// v1: one queued frame, by its envelope's message id.
    public static func message(_ messageId: String) -> String {
        "{\"messageId\":\(jsonString(messageId)),\"type\":\"ack\"}"
    }

    private static func jsonString(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}

/// Frames to handle once per run: the relay resends what was not acked when the socket
/// reconnects, and the Mac acks those again without handling them twice.
public struct RelaySequence: Equatable, Sendable {
    public private(set) var handled = 0

    public init() {}

    /// Whether a frame is new. Frames without a seq (v1) are always new.
    public mutating func isNew(_ seq: Int?) -> Bool {
        guard let seq else { return true }
        guard seq > handled else { return false }
        handled = seq
        return true
    }
}

/// The client half of the heartbeat: a `ping` every `interval`, and a socket that has not
/// answered one within `pongTimeout` counts as dead.
public struct RelayHeartbeat: Equatable, Sendable {
    public static let interval: TimeInterval = 25
    public static let pongTimeout: TimeInterval = 10

    public private(set) var awaitingPongSince: Date?

    public init() {}

    public mutating func pingSent(at date: Date) {
        if awaitingPongSince == nil { awaitingPongSince = date }
    }

    public mutating func pongReceived() {
        awaitingPongSince = nil
    }

    public func isOverdue(now: Date, pongTimeout: TimeInterval = RelayHeartbeat.pongTimeout) -> Bool {
        guard let awaitingPongSince else { return false }
        return now.timeIntervalSince(awaitingPongSince) >= pongTimeout
    }
}

/// Why a client stops reconnecting for good.
public enum RelayStop: Equatable, Sendable {
    /// 4010: the pairing ended; forget it.
    case unpaired
    /// 4011: nobody used the code before the relay dropped the claim.
    case claimExpired
    /// 4004 or HTTP 404: the relay does not know this pairing.
    case unknownPairing
    /// 4026 or HTTP 426: the relay needs a newer stew.
    case unsupportedProtocol
    /// HTTP 402 on the upgrade, 4002 on an open socket whose lease ran out, or
    /// `plan_required` on a post: the pairing needs a plan. The pairing is kept, and the
    /// link waits for the user.
    case planRequired(RelayPlanRequired)
}

/// What a client does after its socket closed or the upgrade was refused, per the close
/// code table in the relay's wire protocol.
public enum RelayReconnect: Equatable, Sendable {
    /// Wait the current backoff, then double it.
    case backoff
    /// 1001: the relay restarts; come back in 0.5 to 3 seconds without growing the backoff.
    case soon
    /// 4008: the relay closed an idle socket; reconnect at once.
    case now
    /// Wait exactly this long: 60 s after 4000, the relay's seconds after 4029 or 429.
    case after(TimeInterval)
    /// 4001 or HTTP 401: back off, and after three in a row say the relay refused this Mac.
    case authFailed
    case stop(RelayStop)

    public static let replacedWait: TimeInterval = 60
    /// Used for a 429 or 4029 that names no wait: the relay's address limit window.
    public static let defaultRateLimitWait: TimeInterval = 10

    public static func afterClose(code: Int, reason: String?) -> RelayReconnect {
        switch code {
        case 1001: .soon
        case 4000: .after(replacedWait)
        case 4001: .authFailed
        case 4002: .stop(.planRequired(.socketRefusal))
        case 4004: .stop(.unknownPairing)
        case 4008: .now
        case 4010: .stop(.unpaired)
        case 4011: .stop(.claimExpired)
        case 4026: .stop(.unsupportedProtocol)
        case 4029: .after(reason.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) } ?? defaultRateLimitWait)
        default: .backoff
        }
    }

    /// A refusal before the upgrade, by HTTP status.
    public static func afterRefusal(status: Int, retryAfter: String?) -> RelayReconnect {
        switch status {
        case 401: .authFailed
        case RelayPlanRequired.status: .stop(.planRequired(.socketRefusal))
        case 404: .stop(.unknownPairing)
        case 426: .stop(.unsupportedProtocol)
        case 429: .after(retryAfter.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) } ?? defaultRateLimitWait)
        default: .backoff
        }
    }
}
