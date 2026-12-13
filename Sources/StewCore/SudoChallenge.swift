import CryptoKit
import Foundation

/// What `pam_stew.so` asks stew to sign for one sudo command. The module builds these bytes,
/// stew shows what they say, and the signature covers exactly these bytes, so what the panel
/// shows is what the module checks.
///
/// The layout matches `pam/stew_sudo.c`: the magic, a version byte, then fields as a tag byte,
/// a 4-byte big-endian length and the value, in a fixed order. Arguments and parent processes
/// repeat their tag; every other field comes exactly once.
public struct SudoChallenge: Equatable, Sendable {
    public static let magic = Data("STEWSUDO".utf8)
    public static let version: UInt8 = 3
    public static let nonceLength = 32
    /// The module never builds more; anything larger is not one of its challenges.
    public static let maxSize = 65_536
    public static let maxArguments = 1024
    public static let maxParents = 16
    public static let maxFieldLength = 32_768

    public enum Tag: UInt8, Sendable {
        case nonce = 1, issuedAt, user, host, service, tty, cwd, argument, parent, securePath, commandIndex, commandPath, shell, editor
    }

    /// The module found no command word in argv.
    public static let noCommand = UInt32.max

    /// One process above sudo, nearest first. For display only: the module reads it, it
    /// proves nothing.
    public struct Parent: Equatable, Sendable {
        public var pid: Int32
        public var name: String

        public init(pid: Int32, name: String) {
            self.pid = pid
            self.name = name
        }
    }

    public var nonce: Data
    /// Seconds since 1970, from the module's clock.
    public var issuedAt: UInt64
    public var user: String
    public var host: String
    /// The PAM service, "sudo" for sudo.
    public var service: String
    /// The terminal sudo runs in, empty without one (an agent's shell).
    public var tty: String
    public var cwd: String
    /// The search path sudo looks the command up in: the one stew's sudoers file sets.
    public var securePath: String
    /// The argv index of the command's first word, as the module read argv; nil when it found
    /// none or could not read the options.
    public var commandIndex: Int?
    /// The absolute path sudo runs, as the module resolved it as root; empty when it did not
    /// resolve one (a shell, an edit, a program not on the search path).
    public var commandPath: String
    /// The shell `sudo -s` starts: SHELL from sudo's environment, else the user's login shell.
    /// Empty without `-s`.
    public var shell: String
    /// The editor sudoedit (or `sudo -e`) opens the files in: the first of SUDO_EDITOR, VISUAL
    /// and EDITOR in sudo's environment that is set and not empty. Empty when none is, or
    /// when sudo does not edit.
    public var editor: String
    /// sudo's own argv, from its first word.
    public var arguments: [String]
    public var parents: [Parent]

    public init(
        nonce: Data, issuedAt: UInt64, user: String, host: String, service: String, tty: String, cwd: String,
        securePath: String = "", commandIndex: Int? = nil, commandPath: String = "", shell: String = "", editor: String = "",
        arguments: [String], parents: [Parent]
    ) {
        self.nonce = nonce
        self.issuedAt = issuedAt
        self.user = user
        self.host = host
        self.service = service
        self.tty = tty
        self.cwd = cwd
        self.securePath = securePath
        self.commandIndex = commandIndex
        self.commandPath = commandPath
        self.shell = shell
        self.editor = editor
        self.arguments = arguments
        self.parents = parents
    }

    public struct FormatError: Error, Equatable, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    public var issuedDate: Date { Date(timeIntervalSince1970: TimeInterval(issuedAt)) }

    /// The bytes the module builds for this challenge. Tests and the end-to-end client use it;
    /// the daemon only ever signs bytes it received.
    public func encoded() -> Data {
        var data = Self.magic
        data.append(Self.version)
        func field(_ tag: Tag, _ value: Data) {
            data.append(tag.rawValue)
            var length = UInt32(value.count).bigEndian
            data.append(Data(bytes: &length, count: 4))
            data.append(value)
        }
        field(.nonce, nonce)
        var issued = issuedAt.bigEndian
        field(.issuedAt, Data(bytes: &issued, count: 8))
        field(.user, Data(user.utf8))
        field(.host, Data(host.utf8))
        field(.service, Data(service.utf8))
        field(.tty, Data(tty.utf8))
        field(.cwd, Data(cwd.utf8))
        field(.securePath, Data(securePath.utf8))
        var index = (commandIndex.map { UInt32($0) } ?? Self.noCommand).bigEndian
        field(.commandIndex, Data(bytes: &index, count: 4))
        field(.commandPath, Data(commandPath.utf8))
        field(.shell, Data(shell.utf8))
        field(.editor, Data(editor.utf8))
        for argument in arguments { field(.argument, Data(argument.utf8)) }
        for parent in parents { field(.parent, Data("\(parent.pid) \(parent.name)".utf8)) }
        return data
    }

    /// Reads a challenge, strictly: every field in its place and within its limits, every
    /// text valid UTF-8 without NUL. Anything else is refused, so stew never signs bytes it
    /// could not show in full.
    public static func parse(_ bytes: Data) throws -> SudoChallenge {
        let data = Data(bytes)
        guard data.count <= maxSize else { throw FormatError("challenge larger than \(maxSize) bytes") }
        guard data.count > magic.count, data.prefix(magic.count) == magic else { throw FormatError("not a stew sudo challenge") }
        var offset = magic.count
        guard data[data.startIndex + offset] == version else { throw FormatError("unknown challenge version") }
        offset += 1
        var fields: [(Tag, Data)] = []
        while offset < data.count {
            guard data.count - offset >= 5 else { throw FormatError("truncated field header") }
            let rawTag = data[data.startIndex + offset]
            guard let tag = Tag(rawValue: rawTag) else { throw FormatError("unknown field \(rawTag)") }
            let length = data[(data.startIndex + offset + 1)..<(data.startIndex + offset + 5)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            offset += 5
            guard length <= maxFieldLength, Int(length) <= data.count - offset else { throw FormatError("field \(rawTag) runs past the end") }
            fields.append((tag, data[(data.startIndex + offset)..<(data.startIndex + offset + Int(length))]))
            offset += Int(length)
        }
        let single: [Tag] = [.nonce, .issuedAt, .user, .host, .service, .tty, .cwd, .securePath, .commandIndex, .commandPath, .shell, .editor]
        guard fields.count > single.count, zip(fields, single).allSatisfy({ $0.0.0 == $0.1 }) else {
            throw FormatError("fields out of order")
        }
        let repeated = fields.dropFirst(single.count)
        let arguments = repeated.prefix { $0.0 == .argument }
        let parents = repeated.dropFirst(arguments.count)
        guard !arguments.isEmpty, arguments.count <= maxArguments else { throw FormatError("expected 1 to \(maxArguments) arguments") }
        guard parents.count <= maxParents, parents.allSatisfy({ $0.0 == .parent }) else { throw FormatError("fields out of order") }
        let nonce = Data(fields[0].1)
        guard nonce.count == nonceLength else { throw FormatError("nonce is not \(nonceLength) bytes") }
        let issuedBytes = fields[1].1
        guard issuedBytes.count == 8 else { throw FormatError("issued-at is not 8 bytes") }
        let issuedAt = issuedBytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        func text(_ value: Data, _ name: String) throws -> String {
            guard !value.contains(0), let string = String(data: value, encoding: .utf8) else { throw FormatError("\(name) is not valid UTF-8") }
            return string
        }
        let user = try text(fields[2].1, "user")
        guard !user.isEmpty else { throw FormatError("user is empty") }
        let indexBytes = fields[8].1
        guard indexBytes.count == 4 else { throw FormatError("command index is not 4 bytes") }
        let rawIndex = indexBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let commandIndex: Int? = rawIndex == noCommand ? nil : Int(rawIndex)
        if let commandIndex, commandIndex >= arguments.count { throw FormatError("command index past the arguments") }
        let parsedParents = try parents.map { _, value -> Parent in
            let line = try text(value, "parent")
            guard let space = line.firstIndex(of: " "), let pid = Int32(line[..<space]), pid > 0 else { throw FormatError("parent is not \"PID NAME\"") }
            return Parent(pid: pid, name: String(line[line.index(after: space)...]))
        }
        return SudoChallenge(
            nonce: nonce, issuedAt: issuedAt, user: user,
            host: try text(fields[3].1, "host"), service: try text(fields[4].1, "service"),
            tty: try text(fields[5].1, "tty"), cwd: try text(fields[6].1, "cwd"),
            securePath: try text(fields[7].1, "secure path"), commandIndex: commandIndex,
            commandPath: try text(fields[9].1, "command path"), shell: try text(fields[10].1, "shell"),
            editor: try text(fields[11].1, "editor"),
            arguments: try arguments.map { try text($0.1, "argument") }, parents: parsedParents
        )
    }

    public var nonceHex: String { nonce.map { String(format: "%02x", $0) }.joined() }
}

/// The `sudo` part of a request: the module's challenge, as it sent it.
public struct SudoRequest: Codable, Equatable, Sendable {
    /// The exact bytes stew signs on approval.
    public var challenge: Data

    public init(challenge: Data) {
        self.challenge = challenge
    }

    /// The challenge as stew shows it, or nil when it is not one stew can show in full.
    public var parsed: SudoChallenge? { try? SudoChallenge.parse(challenge) }

    public func validate() throws {
        _ = try SudoChallenge.parse(challenge)
    }
}

/// What stew sends back with an approved sudo request: the signature over the challenge, by
/// the key of the device the user approved on.
public struct SudoApproval: Codable, Equatable, Sendable {
    /// The device's id in the trust file.
    public var deviceID: String
    /// The challenge's nonce in hex, which the module compares with its own.
    public var nonce: String
    /// The ECDSA P-256 signature over SHA-256 of the challenge, DER encoded.
    public var signature: Data

    public init(deviceID: String, nonce: String, signature: Data) {
        self.deviceID = deviceID
        self.nonce = nonce
        self.signature = signature
    }
}

/// The one line the daemon writes back to the module. A fixed grammar instead of JSON, so the
/// module's parser stays a few lines of C:
///
///     stew-sudo-reply 1 approved DEVICE-ID NONCE-HEX SIGNATURE-BASE64
///     stew-sudo-reply 1 denied
///     stew-sudo-reply 1 dismissed
///     stew-sudo-reply 1 timeout
public enum SudoReply {
    public static let prefix = "stew-sudo-reply 1"
    /// The module reads at most this many bytes of a reply.
    public static let maxLength = 1024

    public static func line(for response: StewResponse) -> Data {
        let word: String
        switch response.status {
        case .approved:
            guard let approval = response.sudo, SudoDeviceID.isValid(approval.deviceID) else {
                // An approval without a signature cannot pass the module; say what it is.
                return Data("\(prefix) dismissed\n".utf8)
            }
            return Data("\(prefix) approved \(approval.deviceID) \(approval.nonce) \(approval.signature.base64EncodedString())\n".utf8)
        case .denied: word = "denied"
        case .timeout: word = "timeout"
        default: word = "dismissed"
        }
        return Data("\(prefix) \(word)\n".utf8)
    }
}

public enum SudoDeviceID {
    /// Letters, digits and dashes, 1 to 64 of them: what the module accepts.
    public static func isValid(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x2D
        }
    }

    /// A device's id from its public key: the first 16 bytes of its SHA-256, in hex. The same
    /// key always gets the same id, and nothing else needs to be stored with it.
    public static func forPublicKey(x963 publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Signing and checking an approval. The daemon signs with its Secure Enclave key; tests and
/// the end-to-end client use a software P-256 key in its place.
public enum SudoSignature {
    /// The approval for `challenge`, signed by `sign`, which returns a DER ECDSA signature over
    /// SHA-256 of the bytes it gets.
    public static func approval(for challenge: SudoChallenge, bytes: Data, deviceID: String, sign: (Data) throws -> Data) rethrows -> SudoApproval {
        SudoApproval(deviceID: deviceID, nonce: challenge.nonceHex, signature: try sign(bytes))
    }

    /// The check the module makes, in Swift, for tests.
    public static func verify(_ approval: SudoApproval, bytes: Data, publicKey x963: Data) -> Bool {
        guard let challenge = try? SudoChallenge.parse(bytes), challenge.nonceHex == approval.nonce,
              let key = try? P256.Signing.PublicKey(x963Representation: x963),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: approval.signature) else { return false }
        return key.isValidSignature(signature, for: bytes)
    }
}
