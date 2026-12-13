import CryptoKit
import Foundation
import LocalAuthentication
import Security
import StewCore

/// This Mac's key for sudo approvals: a Secure Enclave P-256 key that signs only after a
/// Touch ID or password match, every time.
///
/// stew has no keychain access group, so the key's wrapped form lives in a file in stew's
/// Application Support folder. The Secure Enclave holds the key itself: the file is useless on
/// another Mac, and on this one every signature still needs a fresh match. Another program
/// running as the user can read the file, and could ask for a signature, but the system then
/// asks the user for Touch ID or the password for that signature too.
enum SudoKey {
    static var path: String { Paths.supportDirectory + "/sudo-key" }

    /// The key's access: usable only for signing, after the device owner authenticated.
    static func accessControl() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &error
        ) else {
            throw KeyError("could not make the key's access control: \(error.map { "\($0.takeRetainedValue())" } ?? "unknown")")
        }
        return access
    }

    static var exists: Bool { FileManager.default.fileExists(atPath: path) }

    /// The public key in X9.63 form, without asking the user: reading the public half needs
    /// no match.
    static func publicKey() throws -> Data {
        guard let blob = FileManager.default.contents(atPath: path) else { throw KeyError("no sudo key yet; run `stew sudo enable`") }
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).publicKey.x963Representation
    }

    /// The key, made the first time. Making it asks nothing; only signing does.
    static func loadOrCreate() throws -> Data {
        if exists { return try publicKey() }
        guard SecureEnclave.isAvailable else { throw KeyError("this Mac has no Secure Enclave") }
        let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false, accessControl: try accessControl())
        let url = URL(fileURLWithPath: path)
        try key.dataRepresentation.write(to: url, options: [.atomic, .withoutOverwriting])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        return key.publicKey.x963Representation
    }

    static var deviceID: String? {
        (try? publicKey()).map { SudoDeviceID.forPublicKey(x963: $0) }
    }

    /// This Mac's entry in the trust file.
    static func device() throws -> SudoTrustFile.Device {
        let publicKey = try loadOrCreate()
        return SudoTrustFile.Device(
            id: SudoDeviceID.forPublicKey(x963: publicKey), name: Coordinator.macName, kind: .thisMac,
            publicKey: publicKey.base64EncodedString()
        )
    }

    /// Signs `bytes` with the context the user just authenticated in. The context may not
    /// prompt again: a signature that would need its own prompt fails instead. The caller
    /// invalidates the context afterwards.
    static func sign(_ bytes: Data, context: LAContext) throws -> Data {
        guard let blob = FileManager.default.contents(atPath: path) else { throw KeyError("no sudo key; run `stew sudo enable`") }
        context.interactionNotAllowed = true
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
        return try key.signature(for: bytes).derRepresentation
    }

    struct KeyError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

/// Signs a sudo challenge for the panel. The daemon uses the Secure Enclave key; the headless
/// test daemon a software key from STEW_SUDO_TEST_KEY, which no trust file outside a test
/// lists.
enum SudoSigner {
    /// The headless daemon's stand-in key, raw P-256 private key bytes in base64.
    static var testKey: P256.Signing.PrivateKey? {
        guard Paths.headless, let text = ProcessInfo.processInfo.environment["STEW_SUDO_TEST_KEY"],
              let raw = Data(base64Encoded: text) else { return nil }
        return try? P256.Signing.PrivateKey(rawRepresentation: raw)
    }

    /// Whether this daemon can sign at all: it has a key.
    static var canSign: Bool {
        Paths.headless ? testKey != nil : SudoKey.exists
    }

    static func approval(for challenge: SudoChallenge, bytes: Data, context: LAContext?) throws -> SudoApproval {
        if Paths.headless {
            guard let key = testKey else { throw SudoKey.KeyError("no test key") }
            let deviceID = SudoDeviceID.forPublicKey(x963: key.publicKey.x963Representation)
            return try SudoSignature.approval(for: challenge, bytes: bytes, deviceID: deviceID) { try key.signature(for: $0).derRepresentation }
        }
        guard let context else { throw SudoKey.KeyError("no authenticated context") }
        guard let deviceID = SudoKey.deviceID else { throw SudoKey.KeyError("no sudo key; run `stew sudo enable`") }
        return try SudoSignature.approval(for: challenge, bytes: bytes, deviceID: deviceID) { try SudoKey.sign($0, context: context) }
    }
}
