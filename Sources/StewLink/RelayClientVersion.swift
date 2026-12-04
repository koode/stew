import Foundation

/// Which kind of stew calls the relay: the first part of the `stew-client` header, and the
/// key in /v2/info's `minimumVersions`.
public enum ClientPlatform: String, Codable, Sendable, CaseIterable {
    case mac, iphone
}

/// A client version as the relay compares it: dotted numbers, compared one by one, with a
/// missing number counting as 0, so "1.2" equals "1.2.0". A pre-release or build suffix
/// after "-" or "+" is not part of the comparison.
public struct ClientVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var numbers: [Int]

    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let core = trimmed.prefix { character in character != "-" && character != "+" }
        guard !core.isEmpty else { return nil }
        var numbers: [Int] = []
        for part in core.split(separator: ".", omittingEmptySubsequences: false) {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber), let number = Int(part) else { return nil }
            numbers.append(number)
        }
        self.numbers = numbers
    }

    public var description: String {
        numbers.map(String.init).joined(separator: ".")
    }

    public static func == (lhs: ClientVersion, rhs: ClientVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }

    public func hash(into hasher: inout Hasher) {
        var significant = numbers
        while significant.last == 0 { significant.removeLast() }
        hasher.combine(significant)
    }

    public static func < (lhs: ClientVersion, rhs: ClientVersion) -> Bool {
        for index in 0..<max(lhs.numbers.count, rhs.numbers.count) {
            let left = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let right = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}

/// /v2/info's `minimumVersions`: the oldest version of each kind of client the relay still
/// serves. A missing key sets no minimum for that platform.
public struct RelayMinimumVersions: Codable, Equatable, Sendable {
    public var mac: String?
    public var iphone: String?

    public init(mac: String? = nil, iphone: String? = nil) {
        self.mac = mac
        self.iphone = iphone
    }

    public subscript(platform: ClientPlatform) -> String? {
        switch platform {
        case .mac: mac
        case .iphone: iphone
        }
    }
}

/// The client that calls the relay. It goes as `stew-client: mac/0.4.0` on every relay call
/// and on the socket upgrade, so the relay can refuse a build older than its minimum.
public struct RelayClientID: Equatable, Sendable {
    public static let header = "stew-client"

    public var platform: ClientPlatform
    /// CFBundleShortVersionString of the running app.
    public var version: String

    public init(platform: ClientPlatform, version: String) {
        self.platform = platform
        self.version = version.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var headerValue: String { "\(platform.rawValue)/\(version)" }

    /// The minimum the relay names for this platform while this version is below it; nil
    /// when the version meets it, the relay names none, or either version is unreadable.
    /// An unreadable version is left to the relay, which refuses with `client_too_old`.
    public func unmetMinimum(_ minimums: RelayMinimumVersions?) -> String? {
        guard let text = minimums?[platform], let minimum = ClientVersion(text), let running = ClientVersion(version) else { return nil }
        return running < minimum ? text : nil
    }
}

/// A 426 `client_too_old`: this client is older than the relay's minimum for its platform.
/// 426 is also `unsupported_protocol`, so a client reads the code, never the status alone.
/// The client sends nothing more to that relay until its /v2/info no longer asks for more.
public struct RelayClientTooOld: Equatable, Sendable {
    public var platform: String?
    public var minimumVersion: String

    public init(platform: String?, minimumVersion: String) {
        self.platform = platform
        self.minimumVersion = minimumVersion
    }

    private struct Body: Decodable {
        let error: String
        let platform: String?
        let minimumVersion: String?
    }

    /// The refusal in a relay error body, or nil when its code is not `client_too_old` or
    /// it names no minimum version.
    public static func read(_ body: Data) -> RelayClientTooOld? {
        guard let decoded = try? JSONDecoder().decode(Body.self, from: body), decoded.error == RelayErrorCode.clientTooOld,
              let minimum = decoded.minimumVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !minimum.isEmpty else { return nil }
        return RelayClientTooOld(platform: decoded.platform, minimumVersion: minimum)
    }

    /// The body a relay sends with the refusal, for a client that stands in for the relay
    /// once it knows the answer, so callers see one form of it.
    public var body: Data {
        var object = ["error": RelayErrorCode.clientTooOld, "minimumVersion": minimumVersion]
        if let platform { object["platform"] = platform }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }
}

/// The relays this client is too old for. A relay goes in when its /v2/info names a
/// minimum above this version, or when a call got `client_too_old`; it comes out when a
/// fresh /v2/info no longer does. While a relay is in, the client sends it nothing but
/// GET /v2/info, at most every `recheckAfter`. Only a fresh /v2/info counts: a cached one
/// may predate the minimum. A restart on a newer version starts with no relay in.
public struct RelayVersionGate: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        public var minimumVersion: String
        /// When the relay last said so; the next /v2/info is due `recheckAfter` later.
        public var since: Date
    }

    /// How long a client too old for a relay waits before asking its /v2/info again. The
    /// relay's minimum may be lowered meanwhile.
    public static let recheckAfter: TimeInterval = 600

    public let client: RelayClientID
    public private(set) var blocked: [String: Block] = [:]

    public init(client: RelayClientID) {
        self.client = client
    }

    /// A fresh /v2/info from `relay`.
    public mutating func learned(_ info: RelayInfo, relay: String, now: Date) {
        if let minimum = client.unmetMinimum(info.minimumVersions) {
            blocked[relay] = Block(minimumVersion: minimum, since: now)
        } else {
            blocked[relay] = nil
        }
    }

    /// A call to `relay` got `client_too_old`.
    public mutating func refused(_ refusal: RelayClientTooOld, relay: String, now: Date) {
        blocked[relay] = Block(minimumVersion: refusal.minimumVersion, since: now)
    }

    /// The version `relay` needs while this client is too old for it.
    public func minimumVersion(relay: String) -> String? {
        blocked[relay]?.minimumVersion
    }

    /// Whether to ask a relay this client is too old for for its /v2/info again.
    public func shouldRecheck(relay: String, now: Date) -> Bool {
        guard let block = blocked[relay] else { return false }
        return now.timeIntervalSince(block.since) >= Self.recheckAfter
    }

    /// The version to update to for every relay this client is too old for: the highest
    /// of their minimums. Nil while none is.
    public var minimumVersion: String? {
        blocked.values.map(\.minimumVersion).max { lower, higher in
            switch (ClientVersion(lower), ClientVersion(higher)) {
            case let (lowerVersion?, higherVersion?): lowerVersion < higherVersion
            case (nil, _?): true
            default: false
            }
        }
    }
}
