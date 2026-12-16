import CryptoKit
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

    public static let currentVersion = 2
    /// The module refuses a larger file.
    public static let maxSize = 16_384
    public static let maxDevices = 16

    public var version: Int
    /// Whether a device other than this Mac may approve. Off: only `this-mac` counts.
    public var allowRemote: Bool
    /// The code requirement the process on the other end of stew's socket must meet before
    /// the module sends it a challenge: Apple's anchor, stew's identifier and stew's team.
    public var peerRequirement: String
    public var devices: [Device]

    public init(version: Int = SudoTrustFile.currentVersion, allowRemote: Bool = false, peerRequirement: String = "", devices: [Device]) {
        self.version = version
        self.allowRemote = allowRemote
        self.peerRequirement = peerRequirement
        self.devices = devices
    }

    /// The module takes a requirement of 1 to 1024 printable ASCII characters.
    public static func isValidRequirement(_ requirement: String) -> Bool {
        (1...1024).contains(requirement.utf8.count) && requirement.utf8.allSatisfy { (0x20...0x7E).contains($0) }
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
    /// "zz-" so it sorts last: sudo reads the folder in order, and a later Defaults line of
    /// the same kind wins.
    public var sudoers: String { under("/etc/sudoers.d/zz-stew") }
    /// Where earlier builds put it.
    public var legacySudoers: String { under("/etc/sudoers.d/stew") }
    public var pamDirectory: String { under("/etc/pam.d") }
    /// Where the root script makes its root-owned work folder.
    public var workParent: String { under("/private/var/tmp") }

    /// The folders the root script checks before it installs anything: each has to belong to
    /// root, with no write access for group or others, or a user process could swap what is
    /// in them.
    public var guardedFolders: [String] {
        [under("/usr/local"), under("/usr/local/lib"), moduleDirectory, stewDirectory, trustDirectory, sudoersDirectory, pamDirectory]
    }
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

/// The sudoers file that makes sudo ask for every command, for the users who use stew, and
/// look commands up in one fixed path, the one the module resolves them with.
public enum SudoersFile {
    /// The same as STEW_SECURE_PATH in pam/include/stew_sudo.h. Without /opt/homebrew/bin:
    /// a folder the user can write is no place for programs sudo runs as root.
    public static let securePath = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin"
    public static let header = "# Written by `stew sudo enable`: sudo asks stew again for every command, and looks commands up in a fixed path."

    /// Two lines per user, or nil when no user is left and the file goes.
    public static func content(users: [String]) -> String? {
        let valid = Array(Set(users.filter(SudoTrustFile.isValidUser))).sorted()
        guard !valid.isEmpty else { return nil }
        return header + "\n" + valid.map { "Defaults:\($0) timestamp_timeout=0\nDefaults:\($0) secure_path=\"\(securePath)\"\n" }.joined()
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

    /// A word that starts with this is a path in the script's root-owned work folder, which
    /// exists only once the script runs.
    public static let workPrefix = "$work/"

    public var shellLine: String {
        command.map { word in
            word.hasPrefix(Self.workPrefix) ? "\"$work\"/" + ShellQuote.quote(String(word.dropFirst(Self.workPrefix.count))) : ShellQuote.quote(word)
        }.joined(separator: " ") + (mayFail ? " 2>/dev/null || true" : "")
    }
}

/// The steps of `stew sudo enable` and `disable`, worked out before anything runs, so they can
/// be printed first and run as one `sudo /bin/sh -c`. Nothing the steps install comes from a
/// folder the user can write: the script makes a root-owned work folder, writes the text files
/// into it from the script itself, copies the module in and checks the copy's SHA-256 and
/// code signature, and installs only from there.
public struct SudoInstallPlan: Equatable, Sendable {
    public var steps: [SudoInstallStep]
    /// What the script writes into its work folder before the steps: file name to content.
    public var files: [String: Data]
    /// The folders the script checks, or makes, first.
    public var folders: [String]
    /// The root-owned folder the work folder goes in.
    public var workParent: String
    /// The owner the folders must have: root, or the test user in tests.
    public var ownerUID: UInt32
    /// Makes a missing folder. Off for disable, which only checks the ones that are there.
    public var makesFolders = true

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

    /// The module `enable` installs: where to copy it from, and what the copy must be.
    public struct Module: Equatable, Sendable {
        public var source: String
        /// SHA-256 of the file, lowercase hex.
        public var sha256: String
        /// The code requirement its signature must meet: Apple's anchor, the module's
        /// identifier and stew's team.
        public var requirement: String

        public init(source: String, sha256: String, requirement: String) {
            self.source = source
            self.sha256 = sha256
            self.requirement = requirement
        }
    }

    /// `ownerUID` 0 installs as root:wheel and requires root-owned folders. Tests that run the
    /// script as themselves against a temporary root pass their own uid.
    public static func enable(
        user: String, device: SudoTrustFile.Device, peerRequirement: String, module: Module, state: State, paths: SudoPaths,
        stamp: String, ownerUID: UInt32 = 0
    ) throws -> SudoInstallPlan {
        guard SudoTrustFile.isValidUser(user) else { throw PlanError("user name \(user) cannot be used in sudoers") }
        guard SudoTrustFile.isValidRequirement(peerRequirement), SudoTrustFile.isValidRequirement(module.requirement) else {
            throw PlanError("the code requirement is not one the module takes")
        }
        guard module.sha256.count == 64, module.sha256.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw PlanError("bad module hash") }
        let owner = ownerUID == 0 ? ["-o", "root", "-g", "wheel"] : []
        var trust = (state.trustFile ?? SudoTrustFile(devices: [])).replacingThisMac(with: device)
        trust.version = SudoTrustFile.currentVersion
        trust.peerRequirement = peerRequirement
        var files: [String: Data] = [
            "trust.json": try trust.encoded(),
            "sudoers": Data((SudoersFile.content(users: state.otherUsers + [user]) ?? "").utf8),
        ]
        var steps = [
            SudoInstallStep("Copy the PAM module into the work folder and check it", ["/bin/sh", "-c", checkRegular, "check", module.source, String(maxModuleSize)]),
            SudoInstallStep("", ["/bin/sh", "-c", boundedCopy, "copy", module.source, "$work/pam_stew.so", String(maxModuleSize)]),
            SudoInstallStep("", ["/bin/sh", "-c", checkRegular, "check", "$work/pam_stew.so", String(maxModuleSize)]),
            SudoInstallStep("", ["/bin/sh", "-c", checkHash, "check", "$work/pam_stew.so", module.sha256]),
            SudoInstallStep("", ["/usr/bin/codesign", "--verify", "--strict", "-R", "=" + module.requirement, "$work/pam_stew.so"]),
            SudoInstallStep("Install the PAM module at \(paths.module)", ["/usr/bin/install"] + owner + ["-m", "0444", "$work/pam_stew.so", paths.module]),
            SudoInstallStep(
                "Trust this Mac's stew key and the signed stew for \(user) in \(paths.trustFile(user: user))",
                ["/usr/bin/install"] + owner + ["-m", "0644", "$work/trust.json", paths.trustFile(user: user)]
            ),
            SudoInstallStep("Check the sudoers file with visudo", ["/usr/sbin/visudo", "-cf", "$work/sudoers"]),
            SudoInstallStep(
                "Ask again for every sudo command, and look commands up in \(SudoersFile.securePath): \(paths.sudoers)",
                ["/usr/bin/install"] + owner + ["-m", "0440", "$work/sudoers", paths.sudoers]
            ),
            SudoInstallStep("Remove \(paths.legacySudoers), from an earlier stew, if stew wrote it", ["/bin/sh", "-c", removeLegacy, "remove", paths.legacySudoers]),
        ]
        if !(state.pamLocal.map(SudoPAMConfig.isEnabled) ?? false) {
            files["sudo_local"] = Data(SudoPAMConfig.adding(to: state.pamLocal).utf8)
            if state.pamLocal != nil {
                steps.append(SudoInstallStep("Back up \(paths.pamLocal)", ["/bin/cp", "-p", paths.pamLocal, paths.pamLocal + ".stew-backup-" + stamp]))
            }
            steps.append(SudoInstallStep(
                "Put stew first in \(paths.pamLocal)",
                ["/usr/bin/install"] + owner + ["-m", mode(state.pamLocalMode), "$work/sudo_local", paths.pamLocal]
            ))
        }
        return SudoInstallPlan(steps: steps, files: files, folders: paths.guardedFolders, workParent: paths.workParent, ownerUID: ownerUID)
    }

    /// Takes out what `enable` put in for `user`. The module, the PAM line and the folders go
    /// only once no other user has a trust file.
    public static func disable(user: String, state: State, paths: SudoPaths, stamp: String, ownerUID: UInt32 = 0) throws -> SudoInstallPlan {
        guard SudoTrustFile.isValidUser(user) else { throw PlanError("user name \(user) cannot be used in sudoers") }
        let owner = ownerUID == 0 ? ["-o", "root", "-g", "wheel"] : []
        let lastUser = state.otherUsers.isEmpty
        var files: [String: Data] = [:]
        var steps: [SudoInstallStep] = []
        if lastUser, let content = state.pamLocal, SudoPAMConfig.isEnabled(content) {
            files["sudo_local"] = Data(SudoPAMConfig.removing(from: content).utf8)
            steps.append(SudoInstallStep("Back up \(paths.pamLocal)", ["/bin/cp", "-p", paths.pamLocal, paths.pamLocal + ".stew-backup-" + stamp]))
            steps.append(SudoInstallStep(
                "Take stew out of \(paths.pamLocal)",
                ["/usr/bin/install"] + owner + ["-m", mode(state.pamLocalMode), "$work/sudo_local", paths.pamLocal]
            ))
        }
        if let remaining = SudoersFile.content(users: state.otherUsers) {
            files["sudoers"] = Data(remaining.utf8)
            steps.append(SudoInstallStep("Check the sudoers file with visudo", ["/usr/sbin/visudo", "-cf", "$work/sudoers"]))
            steps.append(SudoInstallStep(
                "Stop asking for every command as \(user) in \(paths.sudoers)",
                ["/usr/bin/install"] + owner + ["-m", "0440", "$work/sudoers", paths.sudoers]
            ))
        } else {
            steps.append(SudoInstallStep("Remove \(paths.sudoers)", ["/bin/rm", "-f", paths.sudoers]))
        }
        steps.append(SudoInstallStep("Remove \(paths.legacySudoers), from an earlier stew, if stew wrote it", ["/bin/sh", "-c", removeLegacy, "remove", paths.legacySudoers]))
        steps.append(SudoInstallStep("Remove the trust file \(paths.trustFile(user: user))", ["/bin/rm", "-f", paths.trustFile(user: user)]))
        if lastUser {
            steps.append(SudoInstallStep("Remove the PAM module \(paths.module)", ["/bin/rm", "-f", paths.module]))
            steps.append(SudoInstallStep("Remove \(paths.trustDirectory) and \(paths.stewDirectory) if empty", ["/bin/rmdir", paths.trustDirectory], mayFail: true))
            steps.append(SudoInstallStep("", ["/bin/rmdir", paths.stewDirectory], mayFail: true))
        }
        return SudoInstallPlan(
            steps: steps, files: files, folders: paths.guardedFolders, workParent: paths.workParent, ownerUID: ownerUID, makesFolders: false
        )
    }

    /// The largest module the root steps copy. The real one is a few hundred kilobytes.
    public static let maxModuleSize = 4 * 1024 * 1024

    /// `check FILE MAX`: stops the script unless FILE is a regular file, not a symbolic link,
    /// of at most MAX bytes. A FIFO or a device in its place would make the copy read
    /// without end.
    static let checkRegular = #"if [ -L "$1" ] || [ ! -f "$1" ]; then echo "stew: $1 is not a regular file" >&2; exit 1; fi; [ "$(/usr/bin/stat -f %z "$1")" -le "$2" ] || { echo "stew: $1 is larger than $2 bytes" >&2; exit 1; }"#

    /// `copy FROM TO MAX`: copies at most MAX + 1 bytes, so a file swapped in after the check
    /// cannot fill the disk, and the check of the copy then refuses one that was too large.
    static let boundedCopy = #"/usr/bin/head -c "$(( $3 + 1 ))" "$1" > "$2""#

    /// `check FILE SHA256`: stops the script unless the file's SHA-256 is SHA256.
    static let checkHash = #"[ "$(/usr/bin/shasum -a 256 "$1" | /usr/bin/cut -c1-64)" = "$2" ] || { echo "stew: $1 is not the file stew checked" >&2; exit 1; }"#

    /// `remove FILE`: removes the sudoers file an earlier stew wrote, and nothing someone else
    /// put under that name.
    static let removeLegacy = #"[ ! -e "$1" ] || ! /usr/bin/grep -q '^# Written by `stew sudo enable`' "$1" || /bin/rm -f "$1""#

    /// The whole root script for `/bin/sh -c`. It stops at the first step that fails, and
    /// always removes its work folder.
    public func script(delimiter: String = "STEW_FILE_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")) -> String {
        var lines = [
            "set -eu",
            "umask 022",
            "owner=\(ownerUID)",
            // A folder that is not there is made root:wheel 0755. One that is there must be a
            // real folder of the owner, with no write access for group or others.
            #"guard() { if [ -L "$1" ]; then echo "stew: $1 is a symbolic link" >&2; exit 1; fi; if [ ! -e "$1" ]; then "#
                + (makesFolders ? #"/bin/mkdir -m 0755 "$1"; "# + (ownerUID == 0 ? #"/usr/sbin/chown root:wheel "$1"; "# : "") : "return 0; ")
                + "fi; "
                + #"[ -d "$1" ] || { echo "stew: $1 is not a folder" >&2; exit 1; }; [ "$(/usr/bin/stat -f %u "$1")" = "$owner" ] || { echo "stew: $1 does not belong to root" >&2; exit 1; }; [ $(( 0$(/usr/bin/stat -f %Lp "$1") & 022 )) -eq 0 ] || { echo "stew: others can write $1" >&2; exit 1; }; }"#,
        ]
        for folder in folders { lines.append("guard " + ShellQuote.quote(folder)) }
        lines.append(#"work="$(/usr/bin/mktemp -d "#  + ShellQuote.quote(workParent + "/stew-sudo.XXXXXXXX") + #")""#)
        lines.append(#"trap '/bin/rm -rf "$work"' EXIT"#)
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            var content = String(decoding: data, as: UTF8.self)
            if !content.hasSuffix("\n") { content += "\n" }
            lines.append("/bin/cat > \"$work\"/\(ShellQuote.quote(name)) <<'\(delimiter)'")
            lines.append(content + delimiter)
            lines.append(SudoInstallStep("", ["/bin/sh", "-c", Self.checkHash, "check", "$work/" + name, Self.sha256(Data(content.utf8))]).shellLine)
        }
        lines += steps.map(\.shellLine)
        return lines.joined(separator: "\n") + "\n"
    }

    /// The steps as `stew sudo enable` prints them: the folders it checks, one line per
    /// described step with its commands under it, then the files it writes, in full.
    public var printed: String {
        var lines = ["- Check that \(folders.joined(separator: ", ")) belong to root and only root can write them"
                     + (makesFolders ? "; make missing ones root:wheel 0755" : ""),
                     "- Make a root-owned work folder in \(workParent), and remove it at the end"]
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            lines.append("- Write \(name) there (\(data.count) bytes, shown below) and check its SHA-256")
        }
        for step in steps {
            if !step.description.isEmpty { lines.append("- \(step.description)") }
            lines.append("    \(step.shellLine)")
        }
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            lines.append("")
            lines.append("\(name):")
            lines += String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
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
    /// The trust file's peer requirement is the one this Stew.app meets; nil when there is
    /// none to compare.
    public var peerCurrent: Bool?
    /// This Stew.app may keep the sudo key: its signature carries stew's keychain access
    /// group. A build from source does not, and cannot approve sudo.
    public var canApprove: Bool
    /// The trust file lists a key for this Mac, but stew has none: an earlier build kept it
    /// in a file, which is gone now.
    public var keyLost: Bool
    /// The short fingerprint of this Mac's sudo key, when there is one.
    public var fingerprint: String?

    public init(
        moduleInstalled: Bool, moduleCurrent: Bool?, pamLineInstalled: Bool, trusted: Bool, sudoersInstalled: Bool, keyExists: Bool,
        peerCurrent: Bool? = nil, canApprove: Bool = true, keyLost: Bool = false, fingerprint: String? = nil
    ) {
        self.moduleInstalled = moduleInstalled
        self.moduleCurrent = moduleCurrent
        self.pamLineInstalled = pamLineInstalled
        self.trusted = trusted
        self.sudoersInstalled = sudoersInstalled
        self.keyExists = keyExists
        self.peerCurrent = peerCurrent
        self.canApprove = canApprove
        self.keyLost = keyLost
        self.fingerprint = fingerprint
    }

    /// On only with every part in place, the per-command asking included: without the
    /// sudoers file one approval would let later sudo commands run unasked.
    public var enabled: Bool { moduleInstalled && pamLineInstalled && trusted && keyExists && sudoersInstalled }

    public enum Summary: Equatable, Sendable {
        case off, on, partly, outdated
    }

    public var summary: Summary {
        if enabled { return moduleCurrent == false || peerCurrent == false ? .outdated : .on }
        if !moduleInstalled && !pamLineInstalled && !sudoersInstalled { return .off }
        return .partly
    }

    /// For a build without stew's keychain access group, such as one built from source.
    public static let cannotApproveNote = "This Stew.app cannot approve sudo: only a release is signed with stew's keychain access group, which keeps the sudo key away from other programs. Install a release to approve sudo in stew."

    /// After an upgrade from a build that kept the key in a file.
    public static let keyLostNote = "stew now keeps the sudo key in the keychain, where only Stew.app can use it, and deleted the old key file. Run `stew sudo enable` again."

    public var lines: [String] {
        func mark(_ done: Bool) -> String { done ? "yes" : "no" }
        var lines = [
            "PAM module (\(SudoPaths.modulePath)): \(mark(moduleInstalled))" + (moduleCurrent == false ? ", older than this Stew.app" : ""),
            "First in /etc/pam.d/sudo_local: \(mark(pamLineInstalled))",
            "This Mac's key trusted: \(mark(trusted && keyExists))" + (fingerprint.map { " (key \($0))" } ?? ""),
            "This Stew.app trusted: " + (peerCurrent.map(mark) ?? "unknown"),
            "Asks for every command (/etc/sudoers.d/zz-stew): \(mark(sudoersInstalled))",
        ]
        switch summary {
        case .on: lines.insert("sudo approval: on", at: 0)
        case .off: lines.insert(canApprove ? "sudo approval: off. Run `stew sudo enable` to turn it on." : "sudo approval: off.", at: 0)
        case .partly: lines.insert("sudo approval: partly set up. Run `stew sudo enable` again, or `stew sudo disable`.", at: 0)
        case .outdated: lines.insert("sudo approval: on, for an older module or another Stew.app. Run `stew sudo enable` to update it.", at: 0)
        }
        if !canApprove { lines.append(Self.cannotApproveNote) }
        if keyLost && canApprove { lines.append(Self.keyLostNote) }
        return lines
    }
}

/// The short form of a sudo key, to compare what `stew sudo enable` printed with Settings.
public enum SudoKeyFingerprint {
    /// The first 8 bytes of the SHA-256 of the X9.63 public key, as 4 groups of 4 hex digits.
    public static func of(x963 publicKey: Data) -> String {
        let hex = SHA256.hash(data: publicKey).prefix(8).map { String(format: "%02x", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return String(hex[start..<hex.index(start, offsetBy: 4)])
        }.joined(separator: " ")
    }
}
