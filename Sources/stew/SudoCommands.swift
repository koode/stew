import CryptoKit
import Darwin
import Foundation
import StewCore

/// `stew sudo status|enable|disable`. The steps are worked out first, as the user, printed,
/// then run as one `sudo /bin/sh -c`, so the user authenticates once and sees every
/// privileged change before it happens.
enum SudoCommands {
    static func run(_ arguments: Arguments) throws {
        switch arguments.positional.first {
        case "status", nil:
            print(status().lines.joined(separator: "\n"))
        case "enable":
            try enable(dryRun: arguments.flags.contains("dry-run"))
        case "disable":
            try disable(dryRun: arguments.flags.contains("dry-run"))
        case let other?:
            throw UsageError("unknown sudo command \(other); use status, enable or disable")
        }
    }

    static let paths = SudoPaths()

    static var user: String {
        if let account = getpwuid(getuid()), let name = account.pointee.pw_name { return String(cString: name) }
        return NSUserName()
    }

    /// pam_stew.so in the Stew.app this stew runs from.
    static var bundledModule: String? {
        guard let app = SudoCodeIdentity.appPath else { return nil }
        let module = app + "/Contents/Resources/pam/pam_stew.so"
        return FileManager.default.fileExists(atPath: module) ? module : nil
    }

    static func status() -> SudoStatus {
        SudoKey.removeLegacyFiles()
        let fileManager = FileManager.default
        let installed = fileManager.contents(atPath: paths.module)
        let bundled = bundledModule.flatMap(fileManager.contents(atPath:))
        let current: Bool? = installed.flatMap { installed in bundled.map { SHA256.hash(data: $0) == SHA256.hash(data: installed) } }
        let pamLocal = (try? String(contentsOfFile: paths.pamLocal, encoding: .utf8)) ?? ""
        let publicKey = try? SudoKey.publicKey()
        let trust = readTrustFile(user: user)
        let trusted = trust?.devices.contains { $0.kind == .thisMac && $0.allowed && $0.publicKey == publicKey?.base64EncodedString() } ?? false
        let keychainAvailable = SudoKey.keychainAvailable
        let app = SudoCodeIdentity.appPath
        var peerCurrent: Bool?
        if let trust, let app, let module = bundledModule, let identity = try? SudoCodeIdentity.identity(app: app, module: module) {
            peerCurrent = identity.peerRequirement == trust.peerRequirement
        }
        return SudoStatus(
            moduleInstalled: installed != nil, moduleCurrent: current, pamLineInstalled: SudoPAMConfig.isEnabled(pamLocal),
            trusted: trusted, sudoersInstalled: fileManager.fileExists(atPath: paths.sudoers), keyExists: SudoKey.exists,
            peerCurrent: peerCurrent, canApprove: keychainAvailable,
            keyLost: publicKey == nil && trust?.devices.contains { $0.kind == .thisMac } == true,
            fingerprint: publicKey.map { SudoKeyFingerprint.of(x963: $0) }
        )
    }

    static func readTrustFile(user: String) -> SudoTrustFile? {
        guard let data = FileManager.default.contents(atPath: paths.trustFile(user: user)) else { return nil }
        return try? JSONDecoder().decode(SudoTrustFile.self, from: data)
    }

    static func currentState(user: String) -> SudoInstallPlan.State {
        let fileManager = FileManager.default
        let pamLocal = try? String(contentsOfFile: paths.pamLocal, encoding: .utf8)
        let mode = (try? fileManager.attributesOfItem(atPath: paths.pamLocal))?[.posixPermissions] as? Int
        let others = ((try? fileManager.contentsOfDirectory(atPath: paths.trustDirectory)) ?? [])
            .filter { $0 != user && SudoTrustFile.isValidUser($0) }
        return SudoInstallPlan.State(pamLocal: pamLocal, pamLocalMode: mode, otherUsers: others, trustFile: readTrustFile(user: user))
    }

    static var stamp: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return formatter.string(from: Date())
    }

    static func enable(dryRun: Bool) throws {
        try refuseRoot()
        SudoKey.removeLegacyFiles()
        let user = user
        guard let app = SudoCodeIdentity.appPath, let bundled = bundledModule else {
            throw UsageError("run the stew inside Stew.app: sudo approval trusts that app's signature")
        }
        // The key lives in stew's keychain access group, which only a release's signature
        // carries. Without it the key would sit where any program running as the user can
        // sign with it, so this build does not make one.
        guard SudoKey.keychainAvailable else { throw UsageError(SudoKey.unavailableNote) }
        // A release installs only the module its own signed bundle carries.
        let moduleSource = bundled
        guard let moduleData = FileManager.default.contents(atPath: moduleSource) else { throw UsageError("cannot read \(moduleSource)") }
        let identity: SudoCodeIdentity.Identity
        do {
            identity = try SudoCodeIdentity.identity(app: app, module: moduleSource)
            try SudoCodeIdentity.checkModule(moduleSource, requirement: identity.moduleRequirement)
        } catch {
            throw UsageError("\(error)")
        }

        let device: SudoTrustFile.Device
        if dryRun {
            print("- Make a new sudo key for this Mac in the Secure Enclave, kept in stew's keychain access group, as you")
            device = SudoTrustFile.Device(id: "new-key", name: Coordinator.macName, kind: .thisMac, publicKey: "the new key's public key")
        } else {
            let publicKey = try SudoKey.createPending()
            device = SudoKey.device(publicKey: publicKey)
            print("Made a new sudo key for this Mac in the Secure Enclave. Its fingerprint: \(SudoKeyFingerprint.of(x963: publicKey))")
            print("Settings > Agents shows the same fingerprint while sudo approval is on.")
        }
        var committed = false
        defer { if !committed { SudoKey.discardPending() } }
        let plan = try SudoInstallPlan.enable(
            user: user, device: device, peerRequirement: identity.peerRequirement,
            module: SudoInstallPlan.Module(source: moduleSource, sha256: SudoInstallPlan.sha256(moduleData), requirement: identity.moduleRequirement),
            state: currentState(user: user), paths: paths, stamp: stamp
        )
        try checkSudoers(plan)
        try execute(plan, dryRun: dryRun, intro: "stew sudo enable runs these steps as root:")
        guard !dryRun else { return }
        try SudoKey.commitPending()
        committed = true
        print(status().lines.joined(separator: "\n"))
        print("")
        print("sudo now asks stew first. Approve each command in the stew panel with Touch ID or your password.")
        print("If stew is not running, sudo asks as before. `stew sudo disable` takes this out again.")
    }

    static func disable(dryRun: Bool) throws {
        try refuseRoot()
        let plan = try SudoInstallPlan.disable(user: user, state: currentState(user: user), paths: paths, stamp: stamp)
        try checkSudoers(plan)
        try execute(plan, dryRun: dryRun, intro: "stew sudo disable runs these steps as root:")
        guard !dryRun else { return }
        print(status().lines.joined(separator: "\n"))
        print("")
        print("sudo no longer asks stew. This Mac's sudo key stays in the keychain; `stew sudo enable` makes a new one.")
    }

    private static func refuseRoot() throws {
        guard getuid() != 0 else { throw UsageError("run `stew sudo` as yourself, not with sudo: it asks for sudo itself") }
    }

    /// The sudoers file is checked as the user too, before sudo is asked for anything. The
    /// root steps check their own copy again.
    private static func checkSudoers(_ plan: SudoInstallPlan) throws {
        guard let sudoers = plan.files["sudoers"] else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stew-sudoers-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try sudoers.write(to: URL(fileURLWithPath: folder + "/sudoers"))
        if Client.run("/usr/sbin/visudo", ["-cf", folder + "/sudoers"]) != 0 {
            throw UsageError("visudo does not accept the sudoers file stew wrote; nothing was changed")
        }
    }

    private static func execute(_ plan: SudoInstallPlan, dryRun: Bool, intro: String) throws {
        print(intro)
        print(plan.printed)
        if dryRun {
            print("")
            print("Dry run: nothing was changed.")
            return
        }
        print("")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["/bin/sh", "-c", plan.script()]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UsageError("a step failed (exit \(process.terminationStatus)); run `stew sudo status` to see what is in place")
        }
    }
}
