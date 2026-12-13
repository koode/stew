import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security
import StewCore

/// This Mac's key for sudo approvals: a Secure Enclave P-256 key that signs only after a
/// Touch ID or password match, every time.
///
/// The key is a permanent item in the data protection keychain, in stew's own access group
/// (`PXD36584ME.nl.koode.stew`). The keychain hands the key only to code signed by that team
/// with that group in its entitlements, which a provisioning profile has to allow. Another
/// program running as the user cannot sign with it, even behind a panel of its own: it gets
/// no key to ask the Secure Enclave with. A build from source has no profile, so it cannot
/// make or use the key, and cannot approve sudo.
enum SudoKey {
    static let keyring = SudoKeyring(store: KeychainSudoKeyStore())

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

    /// Whether this Stew.app may keep the key: its signature carries stew's keychain access
    /// group and application identifier, which only a provisioning profile for stew's App
    /// ID allows. Read from the running code's own entitlements, so the check makes no
    /// keychain item.
    static var keychainAvailable: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String] ?? []
        let application = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String
        return groups.contains(KeychainSudoKeyStore.accessGroup) && application == KeychainSudoKeyStore.accessGroup
    }

    /// What `stew sudo enable` and Settings say when this build cannot keep the key.
    static var unavailableNote: String { SudoStatus.cannotApproveNote }

    static var exists: Bool { keychainAvailable && keyring.exists }

    /// The public key in X9.63 form, without asking the user: reading the public half needs
    /// no match.
    static func publicKey() throws -> Data {
        guard keychainAvailable else { throw KeyError(unavailableNote) }
        guard let key = try keyring.publicKey() else { throw KeyError("no sudo key yet; run `stew sudo enable`") }
        return key
    }

    /// A new key, every time `enable` runs. It waits under the pending tag until the root
    /// steps succeed. Making it asks nothing; only signing does.
    static func createPending() throws -> Data {
        guard SecureEnclave.isAvailable else { throw KeyError("this Mac has no Secure Enclave") }
        guard keychainAvailable else { throw KeyError(unavailableNote) }
        return try keyring.createPending()
    }

    /// The pending key becomes the key; the earlier key is deleted.
    static func commitPending() throws {
        try keyring.commitPending()
    }

    static func discardPending() {
        keyring.discardPending()
    }

    /// Earlier builds kept the key's wrapped form in a file any program running as the user
    /// could read. The file goes, and that key is never used again: `stew sudo status` then
    /// asks for `stew sudo enable` once more.
    static func removeLegacyFiles() {
        if SudoKeyring<KeychainSudoKeyStore>.removeLegacyFiles(in: Paths.supportDirectory) {
            Log.write("sudo: removed the old sudo key file; run `stew sudo enable` again")
        }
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
        context.interactionNotAllowed = true
        return try keyring.sign(bytes, authorization: context)
    }

    struct KeyError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

/// The sudo keys in the data protection keychain: Secure Enclave P-256 keys in stew's access
/// group, named by an application tag and told apart by their application label, which the
/// keychain sets to the SHA-1 of the public key.
struct KeychainSudoKeyStore: SudoKeyStore {
    typealias Authorization = LAContext

    static let accessGroup = "PXD36584ME.nl.koode.stew"

    private func baseQuery(tag: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecAttrApplicationTag as String: Data(tag.utf8),
            kSecAttrAccessGroup as String: Self.accessGroup,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private func query(tag: String, publicKey: Data) -> [String: Any] {
        var query = baseQuery(tag: tag)
        query[kSecAttrApplicationLabel as String] = Data(Insecure.SHA1.hash(data: publicKey))
        return query
    }

    private static func failure(_ action: String, _ status: OSStatus) -> SudoKey.KeyError {
        if status == errSecMissingEntitlement { return SudoKey.KeyError(SudoKey.unavailableNote) }
        let message = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "error"
        return SudoKey.KeyError("could not \(action): \(message) (\(status))")
    }

    private static func x963(of key: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let publicKey = SecKeyCopyPublicKey(key), let data = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw SudoKey.KeyError("could not read the sudo key's public key: \(error.map { "\($0.takeRetainedValue())" } ?? "unknown")")
        }
        return data
    }

    func create(tag: String) throws -> Data {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccessGroup as String: Self.accessGroup,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: Data(tag.utf8),
                kSecAttrLabel as String: "stew sudo key",
                kSecAttrAccessControl as String: try SudoKey.accessControl(),
            ] as [String: Any],
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let cause = error?.takeRetainedValue()
            if let cause, CFErrorGetCode(cause) == Int(errSecMissingEntitlement) { throw SudoKey.KeyError(SudoKey.unavailableNote) }
            throw SudoKey.KeyError("could not make the sudo key in the Secure Enclave: \(cause.map { "\($0)" } ?? "unknown")")
        }
        return try Self.x963(of: key)
    }

    func publicKeys(tag: String) throws -> [Data] {
        var query = baseQuery(tag: tag)
        query[kSecReturnRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw Self.failure("read the sudo key", status) }
        let keys = (result as? [SecKey]) ?? []
        return try keys.map(Self.x963(of:))
    }

    func retag(publicKey: Data, from: String, to: String) throws {
        let status = SecItemUpdate(query(tag: from, publicKey: publicKey) as CFDictionary, [kSecAttrApplicationTag as String: Data(to.utf8)] as CFDictionary)
        guard status == errSecSuccess else { throw Self.failure("keep the new sudo key", status) }
    }

    func delete(publicKey: Data, tag: String) throws {
        let status = SecItemDelete(query(tag: tag, publicKey: publicKey) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failure("delete the earlier sudo key", status) }
    }

    /// The key comes out of the keychain bound to the context the user authenticated in, so
    /// the Secure Enclave signs with that match and shows no second prompt.
    func sign(_ bytes: Data, publicKey: Data, tag: String, authorization context: LAContext) throws -> Data {
        var query = query(tag: tag, publicKey: publicKey)
        query[kSecReturnRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let found = result, CFGetTypeID(found) == SecKeyGetTypeID() else {
            throw Self.failure("find the sudo key", status == errSecSuccess ? errSecItemNotFound : status)
        }
        let key = found as! SecKey
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, bytes as CFData, &error) as Data? else {
            throw SudoKey.KeyError("could not sign: \(error.map { "\($0.takeRetainedValue())" } ?? "unknown")")
        }
        return signature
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
