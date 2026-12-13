import Foundation

/// Where this Mac's sudo keys live, as the keyring needs them. The real store is the data
/// protection keychain, with Secure Enclave keys in stew's own access group; tests use
/// software keys in memory.
///
/// Keys are named by a tag and told apart by their public key (X9.63, 65 bytes): two keys
/// may share a tag for a moment while a new one is committed.
public protocol SudoKeyStore {
    /// What a signature needs besides the key: the authenticated LAContext for the
    /// keychain, nothing for a software key.
    associatedtype Authorization

    /// Makes a new key under `tag` and returns its public key. Making it asks nothing.
    func create(tag: String) throws -> Data
    /// The public keys of every key under `tag`. Reading them asks nothing.
    func publicKeys(tag: String) throws -> [Data]
    /// Moves the key with `publicKey` from the tag `from` to the tag `to`.
    func retag(publicKey: Data, from: String, to: String) throws
    /// Deletes the key with `publicKey` under `tag`; no error when it is not there.
    func delete(publicKey: Data, tag: String) throws
    /// An ECDSA P-256 signature over SHA-256 of `bytes`, DER encoded, with the key with
    /// `publicKey` under `tag`.
    func sign(_ bytes: Data, publicKey: Data, tag: String, authorization: Authorization) throws -> Data
}

/// This Mac's sudo key: one key under `tag`, and while `stew sudo enable` runs, a new one
/// under `pendingTag` that becomes the key only once the root steps have trusted it.
public struct SudoKeyring<Store: SudoKeyStore> {
    public static var tag: String { "nl.koode.stew.sudo-key" }
    public static var pendingTag: String { tag + ".pending" }

    public let store: Store

    public init(store: Store) {
        self.store = store
    }

    /// The key's public key, or nil when there is none. More than one key under the tag is
    /// a commit that did not finish: none of them counts, and enable makes a new one.
    public func publicKey() throws -> Data? {
        let keys = try store.publicKeys(tag: Self.tag)
        return keys.count == 1 ? keys[0] : nil
    }

    public var exists: Bool { (try? publicKey()) != nil }

    /// A new key, every time enable runs, so a key from an earlier run is never trusted
    /// again. Any earlier pending key goes first.
    public func createPending() throws -> Data {
        discardPending()
        return try store.create(tag: Self.pendingTag)
    }

    /// The pending key becomes the key, and the earlier key is deleted. The old key goes
    /// first, so the tag never holds two keys once this returns.
    public func commitPending() throws {
        let pending = try store.publicKeys(tag: Self.pendingTag)
        guard pending.count == 1, let newKey = pending.first else { throw KeyringError("no new sudo key to keep; run `stew sudo enable` again") }
        for old in try store.publicKeys(tag: Self.tag) where old != newKey {
            try store.delete(publicKey: old, tag: Self.tag)
        }
        try store.retag(publicKey: newKey, from: Self.pendingTag, to: Self.tag)
    }

    public func discardPending() {
        for key in (try? store.publicKeys(tag: Self.pendingTag)) ?? [] {
            try? store.delete(publicKey: key, tag: Self.pendingTag)
        }
    }

    /// Signs with the key, when there is exactly one.
    public func sign(_ bytes: Data, authorization: Store.Authorization) throws -> Data {
        guard let key = try publicKey() else { throw KeyringError("no sudo key; run `stew sudo enable`") }
        return try store.sign(bytes, publicKey: key, tag: Self.tag, authorization: authorization)
    }

    /// The file names earlier builds kept the key's wrapped form in, in stew's Application
    /// Support folder. Any program running as the user could read them and sign with the key
    /// behind its own panel, so they are deleted and the key is never used again.
    public static var legacyFileNames: [String] { ["sudo-key", "sudo-key.new"] }

    /// Deletes the legacy key files in `folder`. True when there was one.
    @discardableResult
    public static func removeLegacyFiles(in folder: String, fileManager: FileManager = .default) -> Bool {
        var removed = false
        for name in legacyFileNames {
            let path = folder + "/" + name
            var isFolder: ObjCBool = false
            let present = fileManager.fileExists(atPath: path, isDirectory: &isFolder) || (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil
            guard present else { continue }
            if (try? fileManager.removeItem(atPath: path)) != nil { removed = true }
        }
        return removed
    }

    public struct KeyringError: Error, CustomStringConvertible {
        public let description: String
        public init(_ description: String) { self.description = description }
    }
}
