import CryptoKit
import Foundation
import Testing
@testable import StewCore

/// Software P-256 keys in memory, standing in for the Secure Enclave keys in the keychain.
final class SoftwareKeyStore: SudoKeyStore {
    typealias Authorization = Void

    var keys: [(tag: String, key: P256.Signing.PrivateKey)] = []
    /// Makes the next retag fail, as a keychain error would.
    var failRetag = false

    func create(tag: String) throws -> Data {
        let key = P256.Signing.PrivateKey()
        keys.append((tag, key))
        return key.publicKey.x963Representation
    }

    func publicKeys(tag: String) throws -> [Data] {
        keys.filter { $0.tag == tag }.map { $0.key.publicKey.x963Representation }
    }

    func retag(publicKey: Data, from: String, to: String) throws {
        if failRetag { throw SudoKeyring<SoftwareKeyStore>.KeyringError("retag failed") }
        guard let index = keys.firstIndex(where: { $0.tag == from && $0.key.publicKey.x963Representation == publicKey }) else {
            throw SudoKeyring<SoftwareKeyStore>.KeyringError("no such key")
        }
        keys[index].tag = to
    }

    func delete(publicKey: Data, tag: String) throws {
        keys.removeAll { $0.tag == tag && $0.key.publicKey.x963Representation == publicKey }
    }

    func sign(_ bytes: Data, publicKey: Data, tag: String, authorization: Void) throws -> Data {
        guard let entry = keys.first(where: { $0.tag == tag && $0.key.publicKey.x963Representation == publicKey }) else {
            throw SudoKeyring<SoftwareKeyStore>.KeyringError("no such key")
        }
        return try entry.key.signature(for: bytes).derRepresentation
    }
}

@Suite struct SudoKeyringTests {
    typealias Keyring = SudoKeyring<SoftwareKeyStore>

    @Test func aPendingKeyIsNotTheKeyUntilCommitted() throws {
        let store = SoftwareKeyStore()
        let keyring = Keyring(store: store)
        #expect(try keyring.publicKey() == nil)
        let pending = try keyring.createPending()
        // Until the root steps trust it, signing has no key.
        #expect(try keyring.publicKey() == nil)
        #expect(throws: (any Error).self) { try keyring.sign(Data("x".utf8), authorization: ()) }
        try keyring.commitPending()
        #expect(try keyring.publicKey() == pending)
        #expect(try store.publicKeys(tag: Keyring.pendingTag).isEmpty)
    }

    @Test func commitDeletesTheEarlierKey() throws {
        let store = SoftwareKeyStore()
        let keyring = Keyring(store: store)
        let first = try keyring.createPending()
        try keyring.commitPending()
        let second = try keyring.createPending()
        // Enable again: the old key still signs until the new one is committed.
        #expect(try keyring.publicKey() == first)
        try keyring.commitPending()
        #expect(try keyring.publicKey() == second)
        #expect(store.keys.count == 1)
    }

    @Test func discardLeavesTheKeyAsItWas() throws {
        let store = SoftwareKeyStore()
        let keyring = Keyring(store: store)
        let kept = try keyring.createPending()
        try keyring.commitPending()
        _ = try keyring.createPending()
        keyring.discardPending()
        #expect(try keyring.publicKey() == kept)
        #expect(store.keys.count == 1)
        // A new pending key replaces an earlier one that was never committed.
        _ = try keyring.createPending()
        _ = try keyring.createPending()
        #expect(try store.publicKeys(tag: Keyring.pendingTag).count == 1)
        #expect(throws: (any Error).self) { try Keyring(store: SoftwareKeyStore()).commitPending() }
    }

    @Test func aFailedCommitLeavesNoKeyToSignWith() throws {
        let store = SoftwareKeyStore()
        let keyring = Keyring(store: store)
        _ = try keyring.createPending()
        try keyring.commitPending()
        _ = try keyring.createPending()
        store.failRetag = true
        #expect(throws: (any Error).self) { try keyring.commitPending() }
        // The old key is gone and the new one still pending: nothing signs until enable runs again.
        #expect(try keyring.publicKey() == nil)
    }

    @Test func twoKeysUnderTheTagCountAsNone() throws {
        let store = SoftwareKeyStore()
        _ = try store.create(tag: Keyring.tag)
        _ = try store.create(tag: Keyring.tag)
        #expect(try Keyring(store: store).publicKey() == nil)
    }

    @Test func signsWithTheCommittedKey() throws {
        let keyring = Keyring(store: SoftwareKeyStore())
        _ = try keyring.createPending()
        try keyring.commitPending()
        let bytes = Data("STEWSUDO challenge".utf8)
        let signature = try keyring.sign(bytes, authorization: ())
        let publicKey = try P256.Signing.PublicKey(x963Representation: try #require(try keyring.publicKey()))
        #expect(publicKey.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: signature), for: bytes))
    }

    @Test func removesTheLegacyKeyFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stew-keyring-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        #expect(!Keyring.removeLegacyFiles(in: folder))
        try Data("blob".utf8).write(to: URL(fileURLWithPath: folder + "/sudo-key"))
        try FileManager.default.createSymbolicLink(atPath: folder + "/sudo-key.new", withDestinationPath: folder + "/missing")
        try Data("keep".utf8).write(to: URL(fileURLWithPath: folder + "/config.toml"))
        #expect(Keyring.removeLegacyFiles(in: folder))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder) == ["config.toml"])
    }
}
