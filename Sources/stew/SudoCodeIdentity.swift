import Foundation
import Security
import StewCore

/// The code requirements `stew sudo enable` writes down: the one the stew on the other end of
/// the socket must meet before pam_stew.so sends it a challenge, and the one the module copy
/// must meet before the root steps install it.
///
/// A Developer ID build is named by its designated requirement (its identifier, Apple's
/// anchor and its team), so every later release of the same app meets it. A build from source
/// is ad hoc signed or signed with a development certificate, which names no team the module
/// could check, so it is named by its cdhash: only that exact build meets it, and each rebuild
/// needs `stew sudo enable` again.
enum SudoCodeIdentity {
    struct Identity: Equatable {
        var peerRequirement: String
        var moduleRequirement: String
        var sourceBuild: Bool
    }

    struct IdentityError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static let appIdentifier = "nl.koode.stew"
    static let moduleIdentifier = "nl.koode.stew.pam"

    /// The same list pam/stew_sudo_peer.c refuses: each lets another program debug stew or
    /// load code into it, which would get past a check of stew's signature.
    static let unsafeEntitlements = [
        "com.apple.security.get-task-allow",
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.cs.allow-dyld-environment-variables",
        "com.apple.security.cs.allow-unsigned-executable-memory",
        "com.apple.security.cs.disable-executable-page-protection",
    ]

    /// The Stew.app this stew runs from, or nil when it runs outside one.
    static var appPath: String? {
        let executable = URL(fileURLWithPath: Paths.executable)
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents", app.pathExtension == "app" else { return nil }
        return app.path
    }

    static func isSourceBuild(app: String) -> Bool {
        Bundle(path: app)?.object(forInfoDictionaryKey: "StewSourceBuild") as? Bool == true
    }

    static func staticCode(_ path: String) throws -> SecStaticCode {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code)
        guard status == errSecSuccess, let code else { throw IdentityError("cannot read the code signature of \(path) (\(status))") }
        return code
    }

    static func signingInformation(_ code: SecStaticCode) throws -> [String: Any] {
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        guard SecCodeCopySigningInformation(code, flags, &information) == errSecSuccess,
              let dictionary = information as? [String: Any] else { throw IdentityError("cannot read the signing information") }
        return dictionary
    }

    /// Every slice's cdhash, joined with "or": codesign --verify checks a universal file's
    /// slices one by one, and the running process is one of them.
    static func cdhashRequirement(_ path: String) throws -> String {
        var hashes: [String] = []
        for architecture in ["arm64", "arm64e", "x86_64"] {
            var code: SecStaticCode?
            let attributes = [kSecCodeAttributeArchitecture as String: architecture] as CFDictionary
            guard SecStaticCodeCreateWithPathAndAttributes(URL(fileURLWithPath: path) as CFURL, [], attributes, &code) == errSecSuccess,
                  let code, let unique = try? signingInformation(code)[kSecCodeInfoUnique as String] as? Data, !unique.isEmpty else { continue }
            let hash = "cdhash H\"" + unique.map { String(format: "%02x", $0) }.joined() + "\""
            if !hashes.contains(hash) { hashes.append(hash) }
        }
        guard !hashes.isEmpty else { throw IdentityError("\(path) has no cdhash; is it signed?") }
        return hashes.joined(separator: " or ")
    }

    /// The requirements for the app at `app` and the module at `module`. Refuses an app the
    /// module would refuse to talk to: an invalid signature, no hardened runtime, an unsafe
    /// entitlement, or a release signature that is not a Developer ID one.
    static func identity(app: String, module: String) throws -> Identity {
        let appCode = try staticCode(app)
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(appCode, strict, nil) == errSecSuccess else {
            throw IdentityError("\(app) has no valid code signature")
        }
        let information = try signingInformation(appCode)
        guard information[kSecCodeInfoIdentifier as String] as? String == appIdentifier else {
            throw IdentityError("\(app) is not signed as \(appIdentifier)")
        }
        let flags = (information[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        guard flags & SecCodeSignatureFlags.runtime.rawValue != 0 else {
            throw IdentityError("\(app) is not signed with the hardened runtime, so another program could load its code into it. Reinstall it (./install.sh signs with the hardened runtime).")
        }
        let entitlements = information[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        if let unsafe = unsafeEntitlements.first(where: { (entitlements[$0] as? Bool) ?? (entitlements[$0] != nil) }) {
            throw IdentityError("\(app) has the entitlement \(unsafe), which lets another program into it")
        }
        if isSourceBuild(app: app) {
            return Identity(peerRequirement: try cdhashRequirement(app), moduleRequirement: try cdhashRequirement(module), sourceBuild: true)
        }
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopyDesignatedRequirement(appCode, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let designated = text as String? else {
            throw IdentityError("cannot read the designated requirement of \(app)")
        }
        // A Developer ID build names its identifier first, then Apple's anchor and the team.
        let prefix = "identifier \"\(appIdentifier)\" and "
        guard designated.hasPrefix(prefix), designated.contains("anchor apple generic"), designated.contains("certificate leaf[subject.OU]") else {
            throw IdentityError("\(app) is not signed with a Developer ID (its requirement is \(designated))")
        }
        let moduleRequirement = "identifier \"\(moduleIdentifier)\" and " + designated.dropFirst(prefix.count)
        return Identity(peerRequirement: designated, moduleRequirement: moduleRequirement, sourceBuild: false)
    }

    /// Checks `module` against `requirement` now, as the user, so a wrong module fails before
    /// sudo is asked for anything. The root steps check the copy they install again.
    static func checkModule(_ module: String, requirement: String) throws {
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess, let parsed else {
            throw IdentityError("the module requirement does not parse")
        }
        let status = SecStaticCodeCheckValidity(try staticCode(module), SecCSFlags(rawValue: kSecCSStrictValidate), parsed)
        guard status == errSecSuccess else { throw IdentityError("\(module) does not meet \(requirement) (\(status))") }
    }
}
