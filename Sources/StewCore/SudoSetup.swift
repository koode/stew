import Foundation

/// The root-owned list of devices whose stew key may approve sudo for one user, in
/// `/etc/stew/sudo-devices/USER`. `pam_stew.so` reads it with its own strict parser
/// (`pam/stew_sudo.c`), so it holds only these fields.
public struct SudoTrustFile: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The Mac sudo runs on.
        case thisMac = "this-mac"
        /// Another Mac, which approves only with `allowRemote`.
        case mac
        case iphone
    }

    public struct Device: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var kind: Kind
        /// The P-256 public key, X9.63 (65 bytes), base64.
        public var publicKey: String
        public var allowed: Bool

        public init(id: String, name: String, kind: Kind, publicKey: String, allowed: Bool = true) {
            self.id = id
            self.name = name
            self.kind = kind
            self.publicKey = publicKey
            self.allowed = allowed
        }
    }

    public static let currentVersion = 1
    /// The module refuses a larger file.
    public static let maxSize = 16_384
    public static let maxDevices = 16

    public var version: Int
    /// Whether a device other than this Mac may approve. Off: only `this-mac` counts.
    public var allowRemote: Bool
    public var devices: [Device]

    public init(version: Int = SudoTrustFile.currentVersion, allowRemote: Bool = false, devices: [Device]) {
        self.version = version
        self.allowRemote = allowRemote
        self.devices = devices
    }

    /// The file with this Mac's device in place of any earlier `this-mac` entry; other
    /// devices stay as they were.
    public func replacingThisMac(with device: Device) -> SudoTrustFile {
        var copy = self
        copy.devices.removeAll { $0.kind == .thisMac || $0.id == device.id }
        copy.devices.insert(device, at: 0)
        return copy
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    /// A user name the module, the trust file's path and the sudoers line all take as is.
    public static func isValidUser(_ user: String) -> Bool {
        guard (1...64).contains(user.utf8.count), user != ".", user != "..", !user.hasPrefix("-") else { return false }
        return user.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x2D || byte == 0x2E || byte == 0x5F
        }
    }
}

/// Where sudo approval lives, under `root` ("/" for real; tests pass a temporary folder).
public struct SudoPaths: Equatable, Sendable {
    /// The path in `sudo_local`, which sudo reads: always the real one.
    public static let modulePath = "/usr/local/lib/pam/pam_stew.so"

    public var root: String

    public init(root: String = "/") {
        self.root = root
    }

    private func under(_ path: String) -> String {
        root == "/" ? path : (root.hasSuffix("/") ? String(root.dropLast()) : root) + path
    }

    public var moduleDirectory: String { under("/usr/local/lib/pam") }
    public var module: String { under(Self.modulePath) }
    public var pamLocal: String { under("/etc/pam.d/sudo_local") }
    public var stewDirectory: String { under("/etc/stew") }
    public var trustDirectory: String { under("/etc/stew/sudo-devices") }
    public func trustFile(user: String) -> String { trustDirectory + "/" + user }
    public var sudoersDirectory: String { under("/etc/sudoers.d") }
    public var sudoers: String { under("/etc/sudoers.d/stew") }
}

/// The line stew puts first in `/etc/pam.d/sudo_local`, and how it goes in and out.
public enum SudoPAMConfig {
    public static let line = "auth       sufficient     \(SudoPaths.modulePath)"

    /// True when a line of `content` loads stew's module.
    public static func isEnabled(_ content: String) -> Bool {
        content.split(separator: "\n", omittingEmptySubsequences: false).contains { isStewLine($0) }
    }

    static func isStewLine(_ line: Substring) -> Bool {
        let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        return words.count >= 3 && words[0] == "auth" && words[2] == SudoPaths.modulePath
    }

    /// `content` with stew's line before its first rule, so stew runs before every other
    /// module. The comments at the top, and every other line, stay as they are. Nil `content`
    /// is a missing file.
    public static func adding(to content: String?) -> String {
        guard let content, !content.isEmpty else { return line + "\n" }
        if isEnabled(content) { return content }
        var lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let trailingNewline = lines.last == ""
        if trailingNewline { lines.removeLast() }
        let firstRule = lines.firstIndex { rule in
            let trimmed = rule.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && !trimmed.hasPrefix("#")
        } ?? lines.count
        lines.insert(line, at: firstRule)
        return lines.joined(separator: "\n") + "\n"
    }

    /// `content` without the line `adding` put in. Nothing else changes.
    public static func removing(from content: String) -> String {
        content.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !isStewLine($0) }
            .joined(separator: "\n")
    }
}

/// The sudoers file that makes sudo ask for every command, for the users who use stew.
public enum SudoersFile {
    /// One line per user, or nil when no user is left and the file goes.
    public static func content(users: [String]) -> String? {
        let valid = Array(Set(users.filter(SudoTrustFile.isValidUser))).sorted()
        guard !valid.isEmpty else { return nil }
        let header = "# Written by `stew sudo enable`: sudo asks stew again for every command.\n"
        return header + valid.map { "Defaults:\($0) timestamp_timeout=0\n" }.joined()
    }
}

/// One privileged step of `stew sudo enable` or `disable`: what it does, in words, and the
/// command that does it.
public struct SudoInstallStep: Equatable, Sendable {
    public var description: String
    public var command: [String]
    /// The step may fail without stopping the rest, such as removing a folder that is not empty.
    public var mayFail: Bool

    public init(_ description: String, _ command: [String], mayFail: Bool = false) {
        self.description = description
        self.command = command
        self.mayFail = mayFail
    }

    public var shellLine: String {
        ShellQuote.join(command) + (mayFail ? " 2>/dev/null || true" : "")
    }
}

/// The steps of `stew sudo enable` and `disable`, worked out before anything runs, so they can
/// be printed first and run as one `sudo /bin/sh -c`. Files the steps install are written to
/// `staging` beforehand, as the user.
public struct SudoInstallPlan: Equatable, Sendable {
    public var steps: [SudoInstallStep]
    /// What goes in `staging` before the steps run: file name to content.
    public var stagedFiles: [String: Data]

    /// The current state, read without privileges.
    public struct State: Equatable, Sendable {
        /// `sudo_local`'s content, nil when it does not exist.
        public var pamLocal: String?
        /// Its permission bits, kept when it is rewritten.
        public var pamLocalMode: Int?
        /// The users with a trust file, besides the current one.
        public var otherUsers: [String]
        /// The current user's trust file, when it exists and reads.
        public var trustFile: SudoTrustFile?

        public init(pamLocal: String? = nil, pamLocalMode: Int? = nil, otherUsers: [String] = [], trustFile: SudoTrustFile? = nil) {
            self.pamLocal = pamLocal
            self.pamLocalMode = pamLocalMode
            self.otherUsers = otherUsers
            self.trustFile = trustFile
        }
    }

    /// `owned`: set root:wheel on what is installed. Tests that run the steps as themselves
    /// against a temporary root turn it off.
    public static func enable(
        user: String, device: SudoTrustFile.Device, state: State, paths: SudoPaths, staging: String, moduleSource: String,
        stamp: String, owned: Bool = true
    ) throws -> SudoInstallPlan {
        guard SudoTrustFile.isValidUser(user) else { throw PlanError("user name \(user) cannot be used in sudoers") }
        let owner = owned ? ["-o", "root", "-g", "wheel"] : []
        let trust = (state.trustFile ?? SudoTrustFile(devices: [])).replacingThisMac(with: device)
        var files: [String: Data] = [
            "trust.json": try trust.encoded(),
            "sudoers": Data((SudoersFile.content(users: state.otherUsers + [user]) ?? "").utf8),
        ]
        var steps = [
            SudoInstallStep("Install the PAM module at \(paths.module)", ["/usr/bin/install", "-d"] + owner + ["-m", "0755", paths.moduleDirectory]),
            SudoInstallStep("", ["/usr/bin/install"] + owner + ["-m", "0444", moduleSource, paths.module]),
            SudoInstallStep(
                "Trust this Mac's stew key for \(user) in \(paths.trustFile(user: user))",
                ["/usr/bin/install", "-d"] + owner + ["-m", "0755", paths.stewDirectory, paths.trustDirectory]
            ),
            SudoInstallStep("", ["/usr/bin/install"] + owner + ["-m", "0644", staging + "/trust.json", paths.trustFile(user: user)]),
            SudoInstallStep("Check the sudoers file with visudo", ["/usr/sbin/visudo", "-cf", staging + "/sudoers"]),
            SudoInstallStep(
                "Ask again for every sudo command: \(paths.sudoers) (timestamp_timeout=0)",
                ["/usr/bin/install", "-d"] + owner + ["-m", "0755", paths.sudoersDirectory]
            ),
            SudoInstallStep("", ["/usr/bin/install"] + owner + ["-m", "0440", staging + "/sudoers", paths.sudoers]),
        ]
        if !(state.pamLocal.map(SudoPAMConfig.isEnabled) ?? false) {
            files["sudo_local"] = Data(SudoPAMConfig.adding(to: state.pamLocal).utf8)
            if state.pamLocal != nil {
                steps.append(SudoInstallStep("Back up \(paths.pamLocal)", ["/bin/cp", "-p", paths.pamLocal, paths.pamLocal + ".stew-backup-" + stamp]))
            }
            steps.append(SudoInstallStep(
                "Put stew first in \(paths.pamLocal)",
                ["/usr/bin/install"] + owner + ["-m", mode(state.pamLocalMode), staging + "/sudo_local", paths.pamLocal]
            ))
        }
        return SudoInstallPlan(steps: steps, stagedFiles: files)
    }

    /// Takes out what `enable` put in for `user`. The module, the PAM line and the folders go
    /// only once no other user has a trust file.
    public static func disable(user: String, state: State, paths: SudoPaths, staging: String, stamp: String, owned: Bool = true) throws -> SudoInstallPlan {
        guard SudoTrustFile.isValidUser(user) else { throw PlanError("user name \(user) cannot be used in sudoers") }
        let owner = owned ? ["-o", "root", "-g", "wheel"] : []
        let lastUser = state.otherUsers.isEmpty
        var files: [String: Data] = [:]
        var steps: [SudoInstallStep] = []
        if lastUser, let content = state.pamLocal, SudoPAMConfig.isEnabled(content) {
            files["sudo_local"] = Data(SudoPAMConfig.removing(from: content).utf8)
            steps.append(SudoInstallStep("Back up \(paths.pamLocal)", ["/bin/cp", "-p", paths.pamLocal, paths.pamLocal + ".stew-backup-" + stamp]))
            steps.append(SudoInstallStep(
                "Take stew out of \(paths.pamLocal)",
                ["/usr/bin/install"] + owner + ["-m", mode(state.pamLocalMode), staging + "/sudo_local", paths.pamLocal]
            ))
        }
        if let remaining = SudoersFile.content(users: state.otherUsers) {
            files["sudoers"] = Data(remaining.utf8)
            steps.append(SudoInstallStep("Check the sudoers file with visudo", ["/usr/sbin/visudo", "-cf", staging + "/sudoers"]))
            steps.append(SudoInstallStep(
                "Stop asking for every command as \(user) in \(paths.sudoers)",
                ["/usr/bin/install"] + owner + ["-m", "0440", staging + "/sudoers", paths.sudoers]
            ))
        } else {
            steps.append(SudoInstallStep("Remove \(paths.sudoers)", ["/bin/rm", "-f", paths.sudoers]))
        }
        steps.append(SudoInstallStep("Remove the trust file \(paths.trustFile(user: user))", ["/bin/rm", "-f", paths.trustFile(user: user)]))
        if lastUser {
            steps.append(SudoInstallStep("Remove the PAM module \(paths.module)", ["/bin/rm", "-f", paths.module]))
            steps.append(SudoInstallStep("Remove \(paths.trustDirectory) and \(paths.stewDirectory) if empty", ["/bin/rmdir", paths.trustDirectory], mayFail: true))
            steps.append(SudoInstallStep("", ["/bin/rmdir", paths.stewDirectory], mayFail: true))
        }
        return SudoInstallPlan(steps: steps, stagedFiles: files)
    }

    /// The steps as one script for `/bin/sh -c`: it stops at the first step that fails.
    public var script: String {
        (["set -e"] + steps.map(\.shellLine)).joined(separator: "\n") + "\n"
    }

    /// The steps as `stew sudo enable` prints them: one line per described step, with its
    /// commands under it.
    public var printed: String {
        var lines: [String] = []
        for step in steps {
            if !step.description.isEmpty { lines.append("- \(step.description)") }
            lines.append("    \(step.shellLine)")
        }
        return lines.joined(separator: "\n")
    }

    private static func mode(_ bits: Int?) -> String {
        String(format: "%04o", (bits ?? 0o444) & 0o7777)
    }

    public struct PlanError: Error, Equatable, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }
}

/// What `stew sudo status` and Settings report.
public struct SudoStatus: Equatable, Sendable {
    public var moduleInstalled: Bool
    /// The installed module is the one in this Stew.app; nil when either is missing.
    public var moduleCurrent: Bool?
    public var pamLineInstalled: Bool
    /// The trust file lists this Mac's current key.
    public var trusted: Bool
    public var sudoersInstalled: Bool
    public var keyExists: Bool

    public init(moduleInstalled: Bool, moduleCurrent: Bool?, pamLineInstalled: Bool, trusted: Bool, sudoersInstalled: Bool, keyExists: Bool) {
        self.moduleInstalled = moduleInstalled
        self.moduleCurrent = moduleCurrent
        self.pamLineInstalled = pamLineInstalled
        self.trusted = trusted
        self.sudoersInstalled = sudoersInstalled
        self.keyExists = keyExists
    }

    public var enabled: Bool { moduleInstalled && pamLineInstalled && trusted && keyExists }

    public enum Summary: Equatable, Sendable {
        case off, on, partly, outdated
    }

    public var summary: Summary {
        if enabled { return moduleCurrent == false ? .outdated : .on }
        if !moduleInstalled && !pamLineInstalled && !sudoersInstalled { return .off }
        return .partly
    }

    public var lines: [String] {
        func mark(_ done: Bool) -> String { done ? "yes" : "no" }
        var lines = [
            "PAM module (\(SudoPaths.modulePath)): \(mark(moduleInstalled))" + (moduleCurrent == false ? ", older than this Stew.app" : ""),
            "First in /etc/pam.d/sudo_local: \(mark(pamLineInstalled))",
            "This Mac's key trusted: \(mark(trusted && keyExists))",
            "Asks for every command (/etc/sudoers.d/stew): \(mark(sudoersInstalled))",
        ]
        switch summary {
        case .on: lines.insert("sudo approval: on", at: 0)
        case .off: lines.insert("sudo approval: off. Run `stew sudo enable` to turn it on.", at: 0)
        case .partly: lines.insert("sudo approval: partly set up. Run `stew sudo enable` again, or `stew sudo disable`.", at: 0)
        case .outdated: lines.insert("sudo approval: on, with an older module. Run `stew sudo enable` to update it.", at: 0)
        }
        return lines
    }
}
