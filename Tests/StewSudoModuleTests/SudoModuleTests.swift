import CryptoKit
import Foundation
import StewCore
import StewSudoModule
import Testing

/// The C side of sudo approval, as pam_stew.so runs it: challenge, reply, trust file, signature.
/// Challenges and signatures come from the Swift side, so both halves are checked against
/// each other.

private let nonceBytes = Data((0..<32).map { UInt8($0) })

private func challengeBytes(arguments: [String] = ["sudo", "rm", "-rf", "/tmp/build"]) throws -> Data {
    var out = [UInt8](repeating: 0, count: Int(STEW_CHALLENGE_MAX))
    var length = 0
    let argv = arguments.map { strdup($0) }
    defer { argv.forEach { free($0) } }
    let parentName = strdup("zsh")!
    defer { free(parentName) }
    let result: Int32 = nonceBytes.withUnsafeBytes { nonce in
        "abby".withCString { user in "studio".withCString { host in "sudo".withCString { service in
            "/dev/ttys003".withCString { tty in "/Users/abby/code".withCString { cwd in
                argv.map { UnsafePointer($0) }.withUnsafeBufferPointer { argvPointer in
                    var parents = [stew_parent(pid: 812, name: UnsafePointer(parentName))]
                    return parents.withUnsafeMutableBufferPointer { parentPointer in
                        var input = stew_challenge_input(
                            nonce: nonce.bindMemory(to: UInt8.self).baseAddress, issued_at: 1_800_000_000, user: user, host: host,
                            service: service, tty: tty, cwd: cwd, argv: argvPointer.baseAddress, argc: argv.count,
                            parents: UnsafePointer(parentPointer.baseAddress), parent_count: 1
                        )
                        return stew_build_challenge(&input, &out, out.count, &length)
                    }
                }
            } }
        } } }
    }
    try #require(result == 0)
    return Data(out.prefix(length))
}

private struct Device {
    let key = P256.Signing.PrivateKey()
    var id: String { SudoDeviceID.forPublicKey(x963: key.publicKey.x963Representation) }

    func entry(kind: String = "this-mac", allowed: Bool = true) -> String {
        """
        {"allowed" : \(allowed), "id" : "\(id)", "kind" : "\(kind)", "name" : "Abby\\u2019s Mac", "publicKey" : "\(key.publicKey.x963Representation.base64EncodedString())"}
        """
    }

    func reply(for bytes: Data, nonce: Data = nonceBytes) throws -> String {
        let signature = try key.signature(for: bytes).derRepresentation
        let hex = nonce.map { String(format: "%02x", $0) }.joined()
        return "stew-sudo-reply 1 approved \(id) \(hex) \(signature.base64EncodedString())\n"
    }
}

private func trust(_ json: String) -> stew_trust? {
    var parsed = stew_trust()
    let result = json.withCString { stew_parse_trust($0, strlen($0), &parsed) }
    return result == 0 ? parsed : nil
}

private func trustFile(_ devices: [String], allowRemote: Bool = false) -> String {
    "{\n  \"allowRemote\" : \(allowRemote),\n  \"devices\" : [\n    \(devices.joined(separator: ",\n    "))\n  ],\n  \"version\" : 1\n}\n"
}

private func reply(_ line: String) -> stew_reply {
    var parsed = stew_reply()
    _ = line.withCString { stew_parse_reply($0, strlen($0), &parsed) }
    return parsed
}

private func check(_ trustFile: stew_trust, _ line: String, bytes: Data) -> Bool {
    var parsedTrust = trustFile
    var parsedReply = reply(line)
    return bytes.withUnsafeBytes { challenge in
        nonceBytes.withUnsafeBytes { nonce in
            stew_check_approval(
                &parsedTrust, &parsedReply, nonce.bindMemory(to: UInt8.self).baseAddress,
                challenge.bindMemory(to: UInt8.self).baseAddress, bytes.count
            ) == 0
        }
    }
}

@Suite struct SudoModuleChallengeTests {
    @Test func swiftReadsTheChallengeTheModuleBuilds() throws {
        let bytes = try challengeBytes()
        let challenge = try SudoChallenge.parse(bytes)
        #expect(challenge.nonce == nonceBytes)
        #expect(challenge.issuedAt == 1_800_000_000)
        #expect(challenge.user == "abby")
        #expect(challenge.tty == "/dev/ttys003")
        #expect(challenge.arguments == ["sudo", "rm", "-rf", "/tmp/build"])
        #expect(challenge.parents == [SudoChallenge.Parent(pid: 812, name: "zsh")])
        // The Swift encoder writes the same bytes, so the format has one definition in effect.
        #expect(challenge.encoded() == bytes)
    }

    @Test func refusesArgumentsThatAreNotUTF8() {
        let invalid: [UInt8] = [0xC3, 0x28]
        #expect(invalid.withUnsafeBufferPointer { stew_utf8_valid($0.baseAddress, $0.count) } == 0)
        let overlong: [UInt8] = [0xE0, 0x80, 0xAF]
        #expect(overlong.withUnsafeBufferPointer { stew_utf8_valid($0.baseAddress, $0.count) } == 0)
        let surrogate: [UInt8] = [0xED, 0xA0, 0x80]
        #expect(surrogate.withUnsafeBufferPointer { stew_utf8_valid($0.baseAddress, $0.count) } == 0)
        let fine = Array("héllo ✓".utf8)
        #expect(fine.withUnsafeBufferPointer { stew_utf8_valid($0.baseAddress, $0.count) } == 1)
    }

    @Test func readsArgvFromProcargs() {
        var buffer: [UInt8] = []
        var count: Int32 = 3
        withUnsafeBytes(of: &count) { buffer += $0 }
        buffer += Array("/usr/bin/sudo".utf8) + [0, 0, 0, 0]
        for word in ["sudo", "ls", "-la"] { buffer += Array(word.utf8) + [0] }
        buffer += Array("PATH=/usr/bin".utf8) + [0]
        var argv = [UnsafePointer<CChar>?](repeating: nil, count: 8)
        var argc = 0
        let result = buffer.withUnsafeBufferPointer { stew_parse_procargs($0.baseAddress, $0.count, &argv, argv.count, &argc) }
        #expect(result == 0)
        #expect(argc == 3)
        #expect(argv.prefix(argc).map { String(cString: $0!) } == ["sudo", "ls", "-la"])
        // A buffer cut inside an argument, or more arguments than allowed, is refused.
        let cut = Array(buffer.prefix(buffer.count - 20))
        #expect(cut.withUnsafeBufferPointer { stew_parse_procargs($0.baseAddress, $0.count, &argv, argv.count, &argc) } == -1)
        #expect(buffer.withUnsafeBufferPointer { stew_parse_procargs($0.baseAddress, $0.count, &argv, 2, &argc) } == -1)
    }

    @Test func refusesUsersThatCouldReachAnotherPath() {
        for good in ["abby", "sam.o", "olivia_2", "a-b"] { #expect(stew_valid_user(good) == 1) }
        for bad in ["", ".", "..", "../root", "a/b", "-x", "abby\n", String(repeating: "a", count: 65)] { #expect(stew_valid_user(bad) == 0) }
    }

    @Test func requestLineIsJSONTheDaemonReads() throws {
        let bytes = try challengeBytes()
        var out = [CChar](repeating: 0, count: 4096)
        let length = bytes.withUnsafeBytes { stew_request_line($0.bindMemory(to: UInt8.self).baseAddress, bytes.count, 170, &out, out.count) }
        #expect(length > 0)
        let line = Data(out.prefix(length).map { UInt8(bitPattern: $0) })
        #expect(line.last == 0x0A)
        let request = try Wire.decode(StewRequest.self, line: line.dropLast())
        guard case .sudo(let sudo) = request.prompt else { Issue.record("not a sudo request"); return }
        #expect(sudo.challenge == bytes)
        #expect(request.maxWait == 170)
    }
}

@Suite struct SudoModuleApprovalTests {
    @Test func acceptsAValidSignature() throws {
        let device = Device()
        let bytes = try challengeBytes()
        let parsed = try #require(trust(trustFile([device.entry()])))
        #expect(check(parsed, try device.reply(for: bytes), bytes: bytes))
    }

    @Test func acceptsTheApprovalTheDaemonSends() throws {
        let device = Device()
        let bytes = try challengeBytes()
        let challenge = try SudoChallenge.parse(bytes)
        let approval = try SudoSignature.approval(for: challenge, bytes: bytes, deviceID: device.id) { try device.key.signature(for: $0).derRepresentation }
        let line = String(decoding: SudoReply.line(for: StewResponse(status: .approved, sudo: approval)), as: UTF8.self)
        let parsed = try #require(trust(trustFile([device.entry()])))
        #expect(check(parsed, line, bytes: bytes))
        #expect(SudoSignature.verify(approval, bytes: bytes, publicKey: device.key.publicKey.x963Representation))
    }

    @Test func rejectsAWrongNonce() throws {
        let device = Device()
        let bytes = try challengeBytes()
        let parsed = try #require(trust(trustFile([device.entry()])))
        let otherNonce = Data(repeating: 7, count: 32)
        #expect(!check(parsed, try device.reply(for: bytes, nonce: otherNonce), bytes: bytes))
    }

    @Test func rejectsASignatureOverOtherBytes() throws {
        let device = Device()
        let bytes = try challengeBytes()
        let other = try challengeBytes(arguments: ["sudo", "ls"])
        let parsed = try #require(trust(trustFile([device.entry()])))
        #expect(!check(parsed, try device.reply(for: other), bytes: bytes))
    }

    @Test func rejectsTheWrongKey() throws {
        let listed = Device()
        let signer = Device()
        let bytes = try challengeBytes()
        let parsed = try #require(trust(trustFile([listed.entry()])))
        // Signed by a key that is not in the file, under the listed device's id.
        let line = try signer.reply(for: bytes).replacingOccurrences(of: signer.id, with: listed.id)
        #expect(!check(parsed, line, bytes: bytes))
        // Signed by a key not in the file, under its own id.
        #expect(!check(parsed, try signer.reply(for: bytes), bytes: bytes))
    }

    @Test func rejectsADisallowedDevice() throws {
        let device = Device()
        let bytes = try challengeBytes()
        let parsed = try #require(trust(trustFile([device.entry(allowed: false)])))
        #expect(!check(parsed, try device.reply(for: bytes), bytes: bytes))
    }

    @Test func remoteDevicesNeedAllowRemote() throws {
        let phone = Device()
        let bytes = try challengeBytes()
        for kind in ["mac", "iphone"] {
            let closed = try #require(trust(trustFile([phone.entry(kind: kind)], allowRemote: false)))
            #expect(!check(closed, try phone.reply(for: bytes), bytes: bytes))
            let open = try #require(trust(trustFile([phone.entry(kind: kind)], allowRemote: true)))
            #expect(check(open, try phone.reply(for: bytes), bytes: bytes))
        }
    }

    @Test func repliesWithoutApprovalNeverPass() throws {
        let device = Device()
        let bytes = try challengeBytes()
        let parsed = try #require(trust(trustFile([device.entry()])))
        for line in ["stew-sudo-reply 1 denied\n", "stew-sudo-reply 1 dismissed\n", "stew-sudo-reply 1 timeout", "{\"status\":\"approved\"}\n"] {
            #expect(!check(parsed, line, bytes: bytes))
        }
        #expect(reply("stew-sudo-reply 1 denied\n").kind == STEW_REPLY_DENIED)
        #expect(reply("stew-sudo-reply 1 dismissed").kind == STEW_REPLY_DISMISSED)
        #expect(reply("stew-sudo-reply 1 timeout\n").kind == STEW_REPLY_TIMEOUT)
    }

    @Test func rejectsMalformedReplies() throws {
        let device = Device()
        let bytes = try challengeBytes()
        let good = try device.reply(for: bytes)
        #expect(reply(good).kind == STEW_REPLY_APPROVED)
        let words = good.dropLast().split(separator: " ").map(String.init)
        let malformed = [
            "",
            "stew-sudo-reply 2 denied",
            "stew-sudo-reply 1 denied extra",
            "stew-sudo-reply 1 Denied",
            "stew-sudo-reply 1 approved",
            String(good.prefix(good.count / 2)),
            words.dropLast().joined(separator: " "),
            (words + ["extra"]).joined(separator: " "),
            words.joined(separator: "  "),
            good.replacingOccurrences(of: words[4], with: words[4].uppercased()),
            good.replacingOccurrences(of: words[4], with: String(words[4].dropLast())),
            good.replacingOccurrences(of: words[3], with: "bad/id"),
            good.replacingOccurrences(of: words[5], with: "!!!!" + words[5].dropFirst(4)),
            good.replacingOccurrences(of: words[5], with: String(repeating: "QUFB", count: 40)),
            String(repeating: "x", count: Int(STEW_REPLY_MAX) + 10),
        ]
        for line in malformed {
            #expect(reply(line).kind == STEW_REPLY_MALFORMED, "\(line)")
        }
        // A NUL inside the line, which a C string would hide.
        let withNul = Array("stew-sudo-reply 1 denied\0x".utf8).map { CChar(bitPattern: $0) }
        var parsed = stew_reply()
        #expect(stew_parse_reply(withNul, withNul.count, &parsed) == STEW_REPLY_MALFORMED)
    }
}

@Suite struct SudoModuleTrustFileTests {
    @Test func readsTheFileStewWrites() throws {
        let device = Device()
        let file = SudoTrustFile(devices: [
            SudoTrustFile.Device(id: device.id, name: "Abby’s Mac \"Studio\"", kind: .thisMac, publicKey: device.key.publicKey.x963Representation.base64EncodedString()),
        ])
        let json = String(decoding: try file.encoded(), as: UTF8.self)
        let parsed = try #require(trust(json))
        #expect(parsed.device_count == 1)
        #expect(parsed.allow_remote == 0)
        #expect(stew_find_device([parsed], device.id) != nil)
    }

    @Test func rejectsMalformedFiles() throws {
        let device = Device()
        let entry = device.entry()
        let valid = trustFile([entry])
        #expect(trust(valid) != nil)
        let malformed = [
            "",
            "{}",
            "[]",
            valid + "x",
            String(valid.dropLast(3)),
            valid.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2"),
            valid.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : \"1\""),
            valid.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 1, \"version\" : 1"),
            valid.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 1, \"extra\" : true"),
            valid.replacingOccurrences(of: "\"allowRemote\" : false", with: "\"allowRemote\" : 0"),
            valid.replacingOccurrences(of: "\"kind\" : \"this-mac\"", with: "\"kind\" : \"watch\""),
            valid.replacingOccurrences(of: "\"allowed\" : true", with: "\"allowed\" : null"),
            valid.replacingOccurrences(of: "\"allowed\" : true, ", with: ""),
            valid.replacingOccurrences(of: device.key.publicKey.x963Representation.base64EncodedString(), with: "AAAA"),
            valid.replacingOccurrences(of: device.key.publicKey.x963Representation.base64EncodedString(), with: device.key.publicKey.compressedRepresentation.base64EncodedString()),
            valid.replacingOccurrences(of: "\"id\" : \"\(device.id)\"", with: "\"id\" : \"../x\""),
            valid.replacingOccurrences(of: "Abby", with: "Ab\u{1}by"),
            valid.replacingOccurrences(of: "Abby", with: "Ab\\ud800by"),
            valid.replacingOccurrences(of: "Abby", with: "Ab\\qby"),
            valid.replacingOccurrences(of: "Abby", with: String(repeating: "A", count: 300)),
            trustFile([entry, entry]),
            trustFile(Array(repeating: entry, count: Int(STEW_MAX_DEVICES) + 1)),
            valid + String(repeating: " ", count: Int(STEW_TRUST_MAX)),
        ]
        for json in malformed {
            #expect(trust(json) == nil, "\(json.prefix(200))")
        }
    }

    @Test func checksOwnerAndModeOfFileAndFolders() {
        func status(mode: Int, uid: uid_t = 0, size: off_t = 300) -> stat {
            var status = stat()
            status.st_mode = mode_t(mode)
            status.st_uid = uid
            status.st_size = size
            return status
        }
        var file = status(mode: Int(S_IFREG) | 0o644)
        #expect(stew_check_trust_file_stat(&file) == 0)
        for bad in [
            status(mode: Int(S_IFREG) | 0o644, uid: 501),
            status(mode: Int(S_IFREG) | 0o664),
            status(mode: Int(S_IFREG) | 0o646),
            status(mode: Int(S_IFLNK) | 0o644),
            status(mode: Int(S_IFDIR) | 0o755),
            status(mode: Int(S_IFREG) | 0o644, size: 0),
            status(mode: Int(S_IFREG) | 0o644, size: off_t(STEW_TRUST_MAX) + 1),
        ] {
            var copy = bad
            #expect(stew_check_trust_file_stat(&copy) == -1)
        }
        var folder = status(mode: Int(S_IFDIR) | 0o755)
        #expect(stew_check_trust_dir_stat(&folder) == 0)
        for bad in [status(mode: Int(S_IFDIR) | 0o775), status(mode: Int(S_IFDIR) | 0o757), status(mode: Int(S_IFDIR) | 0o755, uid: 501), status(mode: Int(S_IFREG) | 0o755)] {
            var copy = bad
            #expect(stew_check_trust_dir_stat(&copy) == -1)
        }
    }

    @Test func base64IsStrict() {
        var out = [UInt8](repeating: 0, count: 16)
        func decode(_ text: String) -> Int { text.withCString { stew_base64_decode($0, strlen($0), &out, out.count) } }
        #expect(decode("AQID") == 3)
        #expect(decode("AQI=") == 2)
        #expect(decode("AQ==") == 1)
        for bad in ["AQI", "AQ=D", "A===", "AQJ=", "AR==", "AQ\nD", "AQ-_"] { #expect(decode(bad) == -1, "\(bad)") }
        #expect(decode(String(repeating: "AAAA", count: 8)) == -1)
    }
}
