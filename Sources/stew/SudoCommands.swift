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
            try enable(dryRun: arguments.flags.contains("dry-run"), module: arguments.options["module"])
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
        let executable = URL(fileURLWithPath: Paths.executable)
        let resources = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/pam/pam_stew.so")
        return FileManager.default.fileExists(atPath: resources.path) ? resources.path : nil
    }

    static func status() -> SudoStatus {
        let fileManager = FileManager.default
        let installed = fileManager.contents(atPath: paths.module)
        let bundled = bundledModule.flatMap(fileManager.contents(atPath:))
        let current: Bool? = installed.flatMap { installed in bundled.map { SHA256.hash(data: $0) == SHA256.hash(data: installed) } }
        let pamLocal = (try? String(contentsOfFile: paths.pamLocal, encoding: .utf8)) ?? ""
        let publicKey = (try? SudoKey.publicKey())?.base64EncodedString()
        let trusted = readTrustFile(user: user)?.devices.contains { $0.kind == .thisMac && $0.allowed && $0.publicKey == publicKey } ?? false
        return SudoStatus(
            moduleInstalled: installed != nil, moduleCurrent: current, pamLineInstalled: SudoPAMConfig.isEnabled(pamLocal),
            trusted: trusted, sudoersInstalled: fileManager.fileExists(atPath: paths.sudoers), keyExists: SudoKey.exists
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

    static func enable(dryRun: Bool, module: String?) throws {
        try refuseRoot()
        let user = user
        guard let moduleSource = module ?? bundledModule else {
            throw UsageError("this stew is not in a Stew.app with pam_stew.so; pass --module PATH (scripts/build-pam.sh builds one)")
        }
        guard FileManager.default.isReadableFile(atPath: moduleSource) else { throw UsageError("cannot read \(moduleSource)") }
        let device: SudoTrustFile.Device
        if SudoKey.exists || !dryRun {
            if !SudoKey.exists { print("Creating this Mac's sudo key in the Secure Enclave (\(SudoKey.path)).") }
            device = try SudoKey.device()
        } else {
            print("- Create this Mac's sudo key in the Secure Enclave (\(SudoKey.path)), as you")
            device = SudoTrustFile.Device(id: "new-key", name: Coordinator.macName, kind: .thisMac, publicKey: "the new key's public key")
        }
        let staging = try makeStaging()
        defer { try? FileManager.default.removeItem(atPath: staging) }
        let plan = try SudoInstallPlan.enable(
            user: user, device: device, state: currentState(user: user), paths: paths, staging: staging,
            moduleSource: staging + "/pam_stew.so", stamp: stamp
        )
        try stage(plan, in: staging, module: moduleSource)
        try execute(plan, staging: staging, dryRun: dryRun, intro: "stew sudo enable runs these steps as root:")
        guard !dryRun else { return }
        print("")
        print("sudo now asks stew first. Approve each command in the stew panel with Touch ID or your password.")
        print("If stew is not running, sudo asks as before. `stew sudo disable` takes this out again.")
    }

    static func disable(dryRun: Bool) throws {
        try refuseRoot()
        let staging = try makeStaging()
        defer { try? FileManager.default.removeItem(atPath: staging) }
        let plan = try SudoInstallPlan.disable(user: user, state: currentState(user: user), paths: paths, staging: staging, stamp: stamp)
        try stage(plan, in: staging, module: nil)
        try execute(plan, staging: staging, dryRun: dryRun, intro: "stew sudo disable runs these steps as root:")
        guard !dryRun else { return }
        print("")
        print("sudo no longer asks stew. This Mac's sudo key stays in \(SudoKey.path) for a later `stew sudo enable`.")
    }

    private static func refuseRoot() throws {
        guard getuid() != 0 else { throw UsageError("run `stew sudo` as yourself, not with sudo: it asks for sudo itself") }
    }

    /// A folder only the user can read, for the files the root steps install.
    private static func makeStaging() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("stew-sudo-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return path
    }

    private static func stage(_ plan: SudoInstallPlan, in staging: String, module: String?) throws {
        for (name, data) in plan.stagedFiles {
            try data.write(to: URL(fileURLWithPath: staging + "/" + name))
        }
        if let module {
            try FileManager.default.copyItem(atPath: module, toPath: staging + "/pam_stew.so")
        }
        // The sudoers file is checked as the user too, before sudo is asked for anything.
        if plan.stagedFiles["sudoers"] != nil, Client.run("/usr/sbin/visudo", ["-cf", staging + "/sudoers"]) != 0 {
            throw UsageError("visudo does not accept the sudoers file stew wrote; nothing was changed")
        }
    }

    private static func execute(_ plan: SudoInstallPlan, staging: String, dryRun: Bool, intro: String) throws {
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
        process.arguments = ["/bin/sh", "-c", plan.script]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UsageError("a step failed (exit \(process.terminationStatus)); run `stew sudo status` to see what is in place")
        }
        print(status().lines.joined(separator: "\n"))
    }
}
