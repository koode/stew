import CryptoKit
import Foundation
import Testing
@testable import StewCore

private func challenge(_ arguments: [String], tty: String = "/dev/ttys003", parents: [SudoChallenge.Parent] = [.init(pid: 812, name: "zsh")]) -> SudoChallenge {
    SudoChallenge(
        nonce: Data(repeating: 9, count: 32), issuedAt: 1_800_000_000, user: "abby", host: "studio", service: "sudo",
        tty: tty, cwd: "/Users/abby/code", arguments: arguments, parents: parents
    )
}

@Suite struct SudoInvocationTests {
    @Test func stripsSudosOwnOptions() {
        let invocation = SudoInvocation.parse(["sudo", "-E", "-u", "postgres", "psql", "-c", "select 1"])
        #expect(invocation.mode == .command(["psql", "-c", "select 1"]))
        #expect(invocation.user == "postgres")
        #expect(invocation.options == ["-E", "-u", "postgres"])
        #expect(invocation.displayCommand == "psql -c 'select 1'")
        #expect(invocation.title == "Run a command as postgres")
    }

    @Test func readsAttachedAndLongValues() {
        #expect(SudoInvocation.parse(["sudo", "-uroot", "ls"]).user == "root")
        #expect(SudoInvocation.parse(["sudo", "--user=sam", "ls"]).user == "sam")
        #expect(SudoInvocation.parse(["sudo", "--user", "sam", "ls"]).mode == .command(["ls"]))
        #expect(SudoInvocation.parse(["sudo", "-nu", "sam", "ls"]).user == "sam")
        #expect(SudoInvocation.parse(["sudo", "-D", "/tmp", "ls"]).mode == .command(["ls"]))
        #expect(SudoInvocation.parse(["sudo", "--chdir=/tmp", "ls"]).options == ["--chdir=/tmp"])
    }

    @Test func endsOptionsAtTheCommandOrDoubleDash() {
        #expect(SudoInvocation.parse(["sudo", "rm", "-rf", "/x"]).mode == .command(["rm", "-rf", "/x"]))
        #expect(SudoInvocation.parse(["sudo", "--", "-weird"]).mode == .command(["-weird"]))
        #expect(SudoInvocation.parse(["/usr/bin/sudo", "ls"]).mode == .command(["ls"]))
    }

    @Test func showsShellsAsShells() {
        let shell = SudoInvocation.parse(["sudo", "-s"])
        #expect(shell.mode == .shell(login: false, command: []))
        #expect(shell.opensShell)
        #expect(shell.title == "Open a shell as root")
        #expect(shell.displayCommand == "shell (sudo -s)")
        let login = SudoInvocation.parse(["sudo", "-i"])
        #expect(login.title == "Open a login shell as root")
        #expect(login.displayCommand == "login shell (sudo -i)")
        let withCommand = SudoInvocation.parse(["sudo", "-s", "echo", "hi"])
        #expect(!withCommand.opensShell)
        #expect(withCommand.title == "Run a command in a shell as root")
        #expect(SudoInvocation.parse(["sudo", "-iu", "sam"]).title == "Open a login shell as sam")
    }

    @Test func namesTheOtherModes() {
        #expect(SudoInvocation.parse(["sudo", "-v"]).mode == .validate)
        #expect(SudoInvocation.parse(["sudo", "-l"]).mode == .list([]))
        #expect(SudoInvocation.parse(["sudo", "-e", "/etc/hosts"]).mode == .edit(["/etc/hosts"]))
        #expect(SudoInvocation.parse(["sudoedit", "/etc/hosts"]).mode == .edit(["/etc/hosts"]))
        #expect(SudoInvocation.parse(["sudo", "-k", "ls"]).mode == .command(["ls"]))
        #expect(SudoInvocation.parse(["sudo", "-K"]).mode == .other)
        #expect(SudoInvocation.parse(["sudo", "-h"]).mode == .other)
        #expect(SudoInvocation.parse(["sudo", "-hbuild-host", "ls"]).mode == .command(["ls"]))
    }

    @Test func quotingShowsHiddenCharacters() {
        #expect(ShellQuote.quote("plain/path-1.txt") == "plain/path-1.txt")
        #expect(ShellQuote.quote("two words") == "'two words'")
        #expect(ShellQuote.quote("it's") == "'it'\\''s'")
        #expect(ShellQuote.quote("") == "''")
        #expect(ShellQuote.quote("a\nb") == "$'a\\nb'")
        #expect(ShellQuote.quote("\u{1b}[2J") == "$'\\x1b[2J'")
        // A right-to-left override would show "txt.exe" reversed.
        #expect(ShellQuote.quote("evil\u{202E}txt.exe") == "$'evil\\u202etxt.exe'")
        #expect(ShellQuote.quote("zero\u{200B}width") == "$'zero\\u200bwidth'")
    }

    @Test func riskCommandKeepsSudo() {
        let request = challenge(["/usr/bin/sudo", "-u", "sam", "rm", "-rf", "/var/db"]).asPermission
        #expect(request.command == "sudo -u sam rm -rf /var/db")
        #expect(request.action == "Run a command as sam")
    }

    @Test func namesTheAgentAboveSudo() {
        let fromClaude = challenge(["sudo", "ls"], tty: "", parents: [.init(pid: 9, name: "zsh"), .init(pid: 8, name: "claude")])
        #expect(fromClaude.agent == .claudeCode)
        #expect(fromClaude.sessionName == "Claude Code")
        #expect(fromClaude.parentLine == "zsh (9) \u{2039} claude (8)")
        let fromTerminal = challenge(["sudo", "ls"])
        #expect(fromTerminal.agent == nil)
        #expect(fromTerminal.sessionName == "ttys003")
    }
}

@Suite struct SudoChallengeTests {
    @Test func roundTrips() throws {
        let original = challenge(["sudo", "ls", "-la", "héllo"])
        #expect(try SudoChallenge.parse(original.encoded()) == original)
    }

    @Test func refusesTruncatedOversizedAndMalformed() throws {
        let bytes = challenge(["sudo", "ls"]).encoded()
        for length in [0, 8, 9, 10, bytes.count - 1] {
            #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(bytes.prefix(length)) }
        }
        var wrongMagic = bytes
        wrongMagic[0] = 0x58
        #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(wrongMagic) }
        var wrongVersion = bytes
        wrongVersion[8] = 2
        #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(wrongVersion) }
        var trailing = bytes
        trailing.append(0xFF)
        #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(trailing) }
        // No arguments at all.
        var noArguments = challenge(["x"])
        noArguments.arguments = []
        #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(noArguments.encoded()) }
        // A nonce of the wrong size.
        var shortNonce = challenge(["sudo"])
        shortNonce.nonce = Data(repeating: 1, count: 16)
        #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(shortNonce.encoded()) }
        // A field longer than the challenge, and one past the field limit.
        var tooLong = bytes
        tooLong.replaceSubrange(10..<14, with: [0x00, 0x00, 0x01, 0x00])
        #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(tooLong) }
        let huge = challenge(["sudo", String(repeating: "a", count: SudoChallenge.maxFieldLength + 1)])
        #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(huge.encoded()) }
        let oversized = challenge(["sudo"] + Array(repeating: String(repeating: "a", count: 30_000), count: 3))
        #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(oversized.encoded()) }
        // Invalid UTF-8 in an argument.
        var invalid = bytes
        let argument = Data("ls".utf8)
        let range = try #require(invalid.range(of: argument, options: .backwards))
        invalid.replaceSubrange(range, with: [0xC3, 0x28])
        #expect(throws: SudoChallenge.FormatError.self) { try SudoChallenge.parse(invalid) }
    }

    @Test func requestCodesTheChallengeAsIs() throws {
        let bytes = challenge(["sudo", "ls"]).encoded()
        let request = StewRequest(session: SessionInfo(name: "sudo"), prompt: .sudo(SudoRequest(challenge: bytes)), maxWait: 170)
        let line = try Wire.encode(request)
        #expect(String(decoding: line, as: UTF8.self).contains("\"kind\":\"sudo\""))
        let decoded = try Wire.decode(StewRequest.self, line: line.dropLast())
        #expect(decoded == request)
        #expect(decoded.prompt.kind == "sudo")
        #expect(decoded.timeLimit(defaultTimeout: 60) == 60)
        guard case .sudo(let sudo) = decoded.prompt else { Issue.record("not sudo"); return }
        #expect(sudo.parsed?.arguments == ["sudo", "ls"])
    }

    @Test func signsAndVerifiesWithASoftwareKey() throws {
        let key = P256.Signing.PrivateKey()
        let other = P256.Signing.PrivateKey()
        let parsed = challenge(["sudo", "ls"])
        let bytes = parsed.encoded()
        let deviceID = SudoDeviceID.forPublicKey(x963: key.publicKey.x963Representation)
        #expect(SudoDeviceID.isValid(deviceID))
        #expect(deviceID.count == 32)
        let approval = try SudoSignature.approval(for: parsed, bytes: bytes, deviceID: deviceID) { try key.signature(for: $0).derRepresentation }
        #expect(approval.nonce == String(repeating: "09", count: 32))
        #expect(SudoSignature.verify(approval, bytes: bytes, publicKey: key.publicKey.x963Representation))
        #expect(!SudoSignature.verify(approval, bytes: bytes, publicKey: other.publicKey.x963Representation))
        var otherNonce = approval
        otherNonce.nonce = String(repeating: "00", count: 32)
        #expect(!SudoSignature.verify(otherNonce, bytes: bytes, publicKey: key.publicKey.x963Representation))
        #expect(!SudoSignature.verify(approval, bytes: challenge(["sudo", "rm"]).encoded(), publicKey: key.publicKey.x963Representation))
    }

    @Test func replyLines() {
        let approval = SudoApproval(deviceID: "abc-1", nonce: String(repeating: "0a", count: 32), signature: Data([1, 2, 3]))
        #expect(String(decoding: SudoReply.line(for: StewResponse(status: .approved, sudo: approval)), as: UTF8.self)
            == "stew-sudo-reply 1 approved abc-1 \(approval.nonce) AQID\n")
        #expect(String(decoding: SudoReply.line(for: StewResponse(status: .denied)), as: UTF8.self) == "stew-sudo-reply 1 denied\n")
        #expect(String(decoding: SudoReply.line(for: StewResponse(status: .timeout)), as: UTF8.self) == "stew-sudo-reply 1 timeout\n")
        #expect(String(decoding: SudoReply.line(for: StewResponse(status: .dismissed)), as: UTF8.self) == "stew-sudo-reply 1 dismissed\n")
        // An approval without a signature never reads as approved.
        #expect(String(decoding: SudoReply.line(for: StewResponse(status: .approved)), as: UTF8.self) == "stew-sudo-reply 1 dismissed\n")
    }

    @Test func neverAnsweredLateAndTimesOutWhilePaused() {
        let request = StewRequest(session: SessionInfo(name: "sudo", id: "s1"), prompt: .sudo(SudoRequest(challenge: challenge(["sudo"]).encoded())))
        #expect(!LateMailbox.canAnswerLate(request))
        #expect(PauseState.timesOut(request.prompt))
    }

    @Test func historyKeepsTheMaskedCommandNotTheChallenge() throws {
        let request = StewRequest(
            session: SessionInfo(name: "ttys003"),
            prompt: .sudo(SudoRequest(challenge: challenge(["sudo", "mysql", "--password=hunter2-very-secret"]).encoded()))
        )
        let entry = HistoryEntry.record(request, received: Date(), response: StewResponse(status: .denied), ended: Date())
        #expect(entry.kind == "sudo")
        #expect(entry.summary == "Run a command as root")
        #expect(entry.command?.contains("hunter2") == false)
        guard case .permission(let kept) = try #require(entry.request).prompt else { Issue.record("not kept as a permission"); return }
        #expect(kept.command?.contains("hunter2") == false)
    }
}

@Suite struct SudoAuthMachineTests {
    @Test func touchIDMatchSignsOnce() {
        var machine = SudoAuthMachine(touchIDAvailable: true)
        #expect(machine.startTouchID() == [.evaluateTouchID(attempt: 1)])
        #expect(machine.startTouchID() == [])
        #expect(machine.evaluationFinished(.matched, attempt: 1) == [.sign(attempt: 1)])
        #expect(machine.phase == .signing)
        // A second result for the same attempt signs nothing.
        #expect(machine.evaluationFinished(.matched, attempt: 1) == [])
        machine.signingFinished(succeeded: true, attempt: 1)
        #expect(machine.phase == .done)
    }

    @Test func passwordCancelsTouchIDFirst() {
        var machine = SudoAuthMachine(touchIDAvailable: true)
        _ = machine.startTouchID()
        #expect(machine.startPassword() == [.cancel(attempt: 1), .evaluatePassword(attempt: 2)])
        // The cancelled Touch ID evaluation answering late does not count.
        #expect(machine.evaluationFinished(.matched, attempt: 1) == [])
        #expect(machine.evaluationFinished(.matched, attempt: 2) == [.sign(attempt: 2)])
    }

    @Test func failuresGoBackToReady() {
        var machine = SudoAuthMachine(touchIDAvailable: true)
        _ = machine.startTouchID()
        _ = machine.evaluationFinished(.failed, attempt: 1)
        #expect(machine.phase == .ready)
        #expect(machine.failures == 1)
        #expect(machine.message != nil)
        _ = machine.startTouchID()
        _ = machine.evaluationFinished(.lockedOut, attempt: 2)
        #expect(machine.phase == .touchIDUnavailable)
        #expect(machine.startTouchID() == [])
        #expect(machine.startPassword() == [.evaluatePassword(attempt: 3)])
        _ = machine.evaluationFinished(.matched, attempt: 3, touchIDAvailable: false)
        machine.signingFinished(succeeded: false, attempt: 3, touchIDAvailable: false)
        #expect(machine.phase == .touchIDUnavailable)
    }

    @Test func leavingCancels() {
        var machine = SudoAuthMachine(touchIDAvailable: true)
        _ = machine.startTouchID()
        #expect(machine.disappear() == [.cancel(attempt: 1)])
        #expect(machine.evaluationFinished(.matched, attempt: 1) == [])
    }
}

@Suite struct SudoSetupTests {
    static let template = """
    # sudo_local: local config file which survives system update and is included for sudo
    # uncomment following line to enable Touch ID for sudo
    auth       sufficient     /usr/local/lib/pam/pam_rssh.so cue
    auth       sufficient     pam_tid.so

    """

    @Test func addsTheLineFirstAndRemovesOnlyIt() {
        let added = SudoPAMConfig.adding(to: Self.template)
        let lines = added.split(separator: "\n").map(String.init)
        #expect(lines[0].hasPrefix("# sudo_local"))
        #expect(lines[2] == SudoPAMConfig.line)
        #expect(lines[3].contains("pam_rssh.so"))
        #expect(lines[4].contains("pam_tid.so"))
        #expect(SudoPAMConfig.isEnabled(added))
        #expect(SudoPAMConfig.adding(to: added) == added)
        #expect(SudoPAMConfig.removing(from: added) == Self.template)
        #expect(SudoPAMConfig.adding(to: nil) == SudoPAMConfig.line + "\n")
        // The commented template line stays commented, and stew's line goes after it.
        let commented = "# sudo_local\n#auth       sufficient     pam_tid.so\n"
        #expect(SudoPAMConfig.adding(to: commented) == commented + SudoPAMConfig.line + "\n")
    }

    @Test func sudoersHasOneLinePerUser() {
        #expect(SudoersFile.content(users: []) == nil)
        let content = SudoersFile.content(users: ["sam", "abby", "abby", "bad user"])
        #expect(content?.contains("Defaults:abby timestamp_timeout=0\nDefaults:sam timestamp_timeout=0\n") == true)
        #expect(content?.contains("bad user") == false)
    }

    @Test func trustFileReplacesOnlyThisMac() throws {
        let old = SudoTrustFile.Device(id: "old", name: "Old", kind: .thisMac, publicKey: "x")
        let phone = SudoTrustFile.Device(id: "phone", name: "Phone", kind: .iphone, publicKey: "y", allowed: false)
        let new = SudoTrustFile.Device(id: "new", name: "Studio", kind: .thisMac, publicKey: "z")
        let file = SudoTrustFile(devices: [old, phone]).replacingThisMac(with: new)
        #expect(file.devices == [new, phone])
        let json = String(decoding: try file.encoded(), as: UTF8.self)
        #expect(json.contains("\"kind\" : \"this-mac\""))
        #expect(json.contains("\"allowRemote\" : false"))
    }

    /// Runs the steps as this user against a temporary root, the way `stew sudo enable` runs
    /// them as root against "/".
    private func run(_ plan: SudoInstallPlan, staging: String) throws -> Int32 {
        for (name, data) in plan.stagedFiles { try data.write(to: URL(fileURLWithPath: staging + "/" + name)) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", plan.script]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func enableAndDisableAgainstATemporaryRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("stew-sudo-root-\(UUID().uuidString)").path
        let staging = root + "-staging"
        defer {
            try? FileManager.default.removeItem(atPath: root)
            try? FileManager.default.removeItem(atPath: staging)
        }
        let paths = SudoPaths(root: root)
        try FileManager.default.createDirectory(atPath: root + "/etc/pam.d", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: staging, withIntermediateDirectories: true)
        try Self.template.write(toFile: paths.pamLocal, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths.pamLocal)
        let module = staging + "/pam_stew.so"
        try Data("module".utf8).write(to: URL(fileURLWithPath: module))
        let device = SudoTrustFile.Device(id: "abc", name: "Studio", kind: .thisMac, publicKey: "key")

        let enable = try SudoInstallPlan.enable(
            user: "abby", device: device, state: .init(pamLocal: Self.template, pamLocalMode: 0o644), paths: paths, staging: staging,
            moduleSource: module, stamp: "20261213T100000", owned: false
        )
        #expect(enable.script.contains("/usr/sbin/visudo -cf"))
        #expect(enable.printed.contains("- Put stew first in \(paths.pamLocal)"))
        #expect(try run(enable, staging: staging) == 0)
        let fileManager = FileManager.default
        #expect(fileManager.contents(atPath: paths.module) == Data("module".utf8))
        #expect((try fileManager.attributesOfItem(atPath: paths.module)[.posixPermissions] as? Int) == 0o444)
        #expect((try fileManager.attributesOfItem(atPath: paths.sudoers)[.posixPermissions] as? Int) == 0o440)
        #expect((try fileManager.attributesOfItem(atPath: paths.pamLocal)[.posixPermissions] as? Int) == 0o644)
        #expect(try String(contentsOfFile: paths.sudoers, encoding: .utf8).contains("Defaults:abby timestamp_timeout=0"))
        let installed = try String(contentsOfFile: paths.pamLocal, encoding: .utf8)
        #expect(installed == SudoPAMConfig.adding(to: Self.template))
        #expect(try String(contentsOfFile: paths.pamLocal + ".stew-backup-20261213T100000", encoding: .utf8) == Self.template)
        let trust = try JSONDecoder().decode(SudoTrustFile.self, from: try #require(fileManager.contents(atPath: paths.trustFile(user: "abby"))))
        #expect(trust.devices == [device])

        let disable = try SudoInstallPlan.disable(
            user: "abby", state: .init(pamLocal: installed, pamLocalMode: 0o644, trustFile: trust), paths: paths, staging: staging,
            stamp: "20261213T110000", owned: false
        )
        #expect(try run(disable, staging: staging) == 0)
        #expect(try String(contentsOfFile: paths.pamLocal, encoding: .utf8) == Self.template)
        for gone in [paths.module, paths.sudoers, paths.trustFile(user: "abby"), paths.trustDirectory, paths.stewDirectory] {
            #expect(!fileManager.fileExists(atPath: gone), "\(gone)")
        }
        // Only the folder stew made for the module stays: it may hold other modules.
        #expect(fileManager.fileExists(atPath: paths.moduleDirectory))
    }

    @Test func disableKeepsWhatOtherUsersNeed() throws {
        let paths = SudoPaths(root: "/tmp/root")
        let content = SudoPAMConfig.adding(to: Self.template)
        let plan = try SudoInstallPlan.disable(user: "abby", state: .init(pamLocal: content, otherUsers: ["sam"]), paths: paths, staging: "/tmp/s", stamp: "1")
        let script = plan.script
        #expect(!script.contains(paths.module))
        #expect(!script.contains("sudo_local"))
        #expect(script.contains("/bin/rm -f /tmp/root/etc/stew/sudo-devices/abby"))
        #expect(String(decoding: try #require(plan.stagedFiles["sudoers"]), as: UTF8.self).contains("Defaults:sam"))
        #expect(throws: SudoInstallPlan.PlanError.self) {
            try SudoInstallPlan.disable(user: "bad user", state: .init(), paths: paths, staging: "/tmp/s", stamp: "1")
        }
    }

    @Test func pathsUnderRoot() {
        #expect(SudoPaths().module == "/usr/local/lib/pam/pam_stew.so")
        #expect(SudoPaths().trustFile(user: "abby") == "/etc/stew/sudo-devices/abby")
        #expect(SudoPaths(root: "/tmp/x/").pamLocal == "/tmp/x/etc/pam.d/sudo_local")
    }

    @Test func statusSummary() {
        let on = SudoStatus(moduleInstalled: true, moduleCurrent: true, pamLineInstalled: true, trusted: true, sudoersInstalled: true, keyExists: true)
        #expect(on.summary == .on)
        #expect(SudoStatus(moduleInstalled: false, moduleCurrent: nil, pamLineInstalled: false, trusted: false, sudoersInstalled: false, keyExists: true).summary == .off)
        #expect(SudoStatus(moduleInstalled: true, moduleCurrent: false, pamLineInstalled: true, trusted: true, sudoersInstalled: true, keyExists: true).summary == .outdated)
        #expect(SudoStatus(moduleInstalled: true, moduleCurrent: true, pamLineInstalled: false, trusted: true, sudoersInstalled: true, keyExists: true).summary == .partly)
    }
}
