import CryptoKit
import Darwin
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

    /// The key's access: usable only for signing, after a match of a finger enrolled now, or
    /// the Mac's password. Nothing else: `.userPresence` would also take an Apple Watch, and
    /// `.biometryCurrentSet` stops a finger enrolled later from signing.
    static func accessControl() throws -> SecAccessControl {
        try makeAccessControl([.privateKeyUsage, .biometryCurrentSet, .or, .devicePasscode])
    }

    /// What the password button evaluates: the password alone.
    static func passwordOnlyAccessControl() throws -> SecAccessControl {
        try makeAccessControl([.privateKeyUsage, .devicePasscode])
    }

    private static func makeAccessControl(_ flags: SecAccessControlCreateFlags) throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &error) else {
            throw KeyError("could not make the key's access control: \(error.map { "\($0.takeRetainedValue())" } ?? "unknown")")
        }
        return access
    }

    /// The key `stew sudo enable` just made, until the root steps have trusted it.
    static var pendingPath: String { path + ".new" }

    static var exists: Bool { FileManager.default.fileExists(atPath: path) }

    /// The public key in X9.63 form, without asking the user: reading the public half needs
    /// no match.
    static func publicKey(at keyPath: String = path) throws -> Data {
        guard let blob = FileManager.default.contents(atPath: keyPath) else { throw KeyError("no sudo key yet; run `stew sudo enable`") }
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).publicKey.x963Representation
    }

    /// A new key, every time `enable` runs: a blob that was in the folder before may not be
    /// one stew made, so it is never trusted again. It waits at `pendingPath` until the root
    /// steps succeed. Making it asks nothing; only signing does.
    static func createPending() throws -> Data {
        guard SecureEnclave.isAvailable else { throw KeyError("this Mac has no Secure Enclave") }
        let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false, accessControl: try accessControl())
        try? FileManager.default.removeItem(atPath: pendingPath)
        let descriptor = open(pendingPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw KeyError("could not write \(pendingPath)") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: key.dataRepresentation)
        try handle.synchronize()
        return key.publicKey.x963Representation
    }

    /// The pending key becomes the key.
    static func commitPending() throws {
        guard rename(pendingPath, path) == 0 else { throw KeyError("could not move the new key into \(path)") }
    }

    static func discardPending() {
        try? FileManager.default.removeItem(atPath: pendingPath)
    }

    static var deviceID: String? {
        (try? publicKey()).map { SudoDeviceID.forPublicKey(x963: $0) }
    }

    /// The trust file entry for a public key.
    static func device(publicKey: Data) -> SudoTrustFile.Device {
        SudoTrustFile.Device(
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
