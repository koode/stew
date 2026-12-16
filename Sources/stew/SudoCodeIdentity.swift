import Foundation
import Security
import StewCore

/// The code requirements `stew sudo enable` writes down: the one the stew on the other end of
/// the socket must meet before pam_stew.so sends it a challenge, and the one the module copy
/// must meet before the root steps install it.
///
/// Both pin Apple's anchor, the identifier and stew's team, so every later release meets
/// them and nothing signed by another team does. The peer check is the second layer, not the
/// first: a program running as the user can bind the socket, keep the listening socket in a
/// child, and exec the real signed stew in place in the parent, so the peer the module looks
/// up is the real stew while the child answers. What stops a foreign signer is the keychain:
/// only code signed by stew's team with stew's access group gets the sudo key. A build from
/// source has no such signature and cannot approve sudo at all.
enum SudoCodeIdentity {
    struct Identity: Equatable {
        var peerRequirement: String
        var moduleRequirement: String
    }

    struct IdentityError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static let appIdentifier = "nl.koode.stew"
    static let moduleIdentifier = "nl.koode.stew.pam"
    /// stew's Apple Developer team: the subject OU of its Developer ID certificate.
    static let teamIdentifier = "PXD36584ME"

    /// A requirement for code with `identifier`, signed by stew's team with a certificate
    /// that chains to Apple.
    static func requirement(identifier: String) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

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

    /// The requirements for the app at `app` and the module at `module`. Refuses an app the
    /// module would refuse to talk to: an invalid signature, no hardened runtime, an unsafe
    /// entitlement, a build from source, or a signature by another team.
    static func identity(app: String, module: String) throws -> Identity {
        if isSourceBuild(app: app) { throw IdentityError(SudoKey.unavailableNote) }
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
        let peerRequirement = requirement(identifier: appIdentifier)
        do {
            try check(appCode, requirement: peerRequirement)
        } catch {
            throw IdentityError("\(app) is not a Stew.app signed by stew's team (\(teamIdentifier)), so sudo approval cannot trust it")
        }
        return Identity(peerRequirement: peerRequirement, moduleRequirement: requirement(identifier: moduleIdentifier))
    }

    private static func check(_ code: SecStaticCode, requirement: String) throws {
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess, let parsed else {
            throw IdentityError("the requirement \(requirement) does not parse")
        }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), parsed)
        guard status == errSecSuccess else { throw IdentityError("the code does not meet \(requirement) (\(status))") }
    }

    /// Checks `module` against `requirement` now, as the user, so a wrong module fails before
    /// sudo is asked for anything. The root steps check the copy they install again.
    static func checkModule(_ module: String, requirement: String) throws {
        do {
            try check(try staticCode(module), requirement: requirement)
        } catch {
            throw IdentityError("\(module) is not the module stew's team signed: \(error)")
        }
    }
}
