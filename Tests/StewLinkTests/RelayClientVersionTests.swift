import Foundation
import Testing
@testable import StewLink

struct RelayClientVersionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let mac = RelayClientID(platform: .mac, version: "0.3.2")

    private func version(_ text: String) throws -> ClientVersion {
        try #require(ClientVersion(text))
    }

    @Test func versionsCompareNumberByNumber() throws {
        #expect(try version("0.3.2") < version("0.4.0"))
        #expect(try version("0.10.0") > version("0.9.9"))
        #expect(try version("1.0") > version("0.99.99"))
        #expect(try version("2") < version("10"))
        #expect(try version("1.2.3.1") > version("1.2.3"))
    }

    @Test func missingNumbersCountAsZero() throws {
        #expect(try version("1.2") == version("1.2.0"))
        #expect(try version("1") == version("1.0.0.0"))
        #expect(try !(version("1.2") < version("1.2.0")))
        #expect(try Set([version("1.2"), version("1.2.0")]).count == 1)
    }

    @Test func versionsParseOnlyDottedNumbers() throws {
        #expect(try version(" 0.4.0\n").numbers == [0, 4, 0])
        #expect(try version("7").numbers == [7])
        #expect(try version("0.4.0-beta.2").numbers == [0, 4, 0])
        #expect(try version("1.1.0+42").description == "1.1.0")
        for text in ["", " ", "1..2", ".1", "1.", "a.b", "1.2a", "-1.0", "v1.2", "1.٣"] {
            #expect(ClientVersion(text) == nil, "\(text)")
        }
    }

    @Test func theHeaderNamesThePlatformAndTheVersion() {
        #expect(RelayClientID.header == "stew-client")
        #expect(RelayClientID(platform: .mac, version: "0.4.0").headerValue == "mac/0.4.0")
        #expect(RelayClientID(platform: .iphone, version: " 1.1.0 ").headerValue == "iphone/1.1.0")
    }

    @Test func infoDecodesWithAndWithoutMinimumVersions() throws {
        let old = try JSONDecoder().decode(RelayInfo.self, from: Data(#"{"protocols":[1,2]}"#.utf8))
        #expect(old.minimumVersions == nil)
        let both = try JSONDecoder().decode(RelayInfo.self, from: Data(#"{"protocols":[2],"minimumVersions":{"mac":"0.4.0","iphone":"1.1.0"}}"#.utf8))
        #expect(both.minimumVersions == RelayMinimumVersions(mac: "0.4.0", iphone: "1.1.0"))
        let macOnly = try JSONDecoder().decode(RelayInfo.self, from: Data(#"{"protocols":[2],"minimumVersions":{"mac":"0.4.0"}}"#.utf8))
        #expect(macOnly.minimumVersions?[.mac] == "0.4.0")
        #expect(macOnly.minimumVersions?[.iphone] == nil)
        let empty = try JSONDecoder().decode(RelayInfo.self, from: Data(#"{"protocols":[2],"minimumVersions":{}}"#.utf8))
        #expect(empty.minimumVersions == RelayMinimumVersions())
        if case .v2(let info) = RelayProbe.decide(status: 200, body: Data(#"{"protocols":[2],"minimumVersions":{"iphone":"1.1.0"}}"#.utf8)) {
            #expect(info.minimumVersions?.iphone == "1.1.0")
        } else {
            Issue.record("expected v2")
        }
    }

    @Test func aMinimumIsUnmetOnlyAboveTheRunningVersionOfItsPlatform() {
        #expect(mac.unmetMinimum(RelayMinimumVersions(mac: "0.4.0")) == "0.4.0")
        #expect(mac.unmetMinimum(RelayMinimumVersions(mac: "0.3.2")) == nil)
        #expect(mac.unmetMinimum(RelayMinimumVersions(mac: "0.3")) == nil)
        #expect(mac.unmetMinimum(RelayMinimumVersions(iphone: "9.0.0")) == nil)
        #expect(mac.unmetMinimum(nil) == nil)
        #expect(mac.unmetMinimum(RelayMinimumVersions(mac: "soon")) == nil)
        #expect(RelayClientID(platform: .mac, version: "dev").unmetMinimum(RelayMinimumVersions(mac: "0.4.0")) == nil)
        #expect(RelayClientID(platform: .iphone, version: "1.0").unmetMinimum(RelayMinimumVersions(mac: "0.1.0", iphone: "1.1.0")) == "1.1.0")
    }

    @Test func clientTooOldIsReadByCodeNotByStatus() throws {
        let body = Data(#"{"error":"client_too_old","platform":"mac","minimumVersion":"0.4.0"}"#.utf8)
        let refusal = try #require(RelayClientTooOld.read(body))
        #expect(refusal == RelayClientTooOld(platform: "mac", minimumVersion: "0.4.0"))
        #expect(RelayAnswerRefusal.read(status: 426, body: body) == .clientTooOld(refusal))
        // 426 is also unsupported_protocol, which is not this.
        let unsupported = Data(#"{"error":"unsupported_protocol"}"#.utf8)
        #expect(RelayClientTooOld.read(unsupported) == nil)
        #expect(RelayAnswerRefusal.read(status: 426, body: unsupported) == .other(code: "unsupported_protocol"))
        #expect(RelayClientTooOld.read(Data()) == nil)
        #expect(RelayClientTooOld.read(Data("<html>426</html>".utf8)) == nil)
        // Without a version there is nothing to tell the user to update to.
        #expect(RelayClientTooOld.read(Data(#"{"error":"client_too_old"}"#.utf8)) == nil)
        #expect(RelayAnswerRefusal.read(status: 426, body: Data(#"{"error":"client_too_old"}"#.utf8)) == .other(code: "client_too_old"))
    }

    @Test func aStandInRefusalReadsBackTheSame() throws {
        let refusal = RelayClientTooOld(platform: "iphone", minimumVersion: "1.1.0")
        #expect(RelayClientTooOld.read(refusal.body) == refusal)
        #expect(RelayErrorCode.read(refusal.body) == "client_too_old")
    }

    @Test func theGateFollowsFreshInfo() {
        var gate = RelayVersionGate(client: mac)
        let relay = "https://relay.stewcli.com"
        gate.learned(RelayInfo(protocols: [2], minimumVersions: RelayMinimumVersions(mac: "0.4.0")), relay: relay, now: now)
        #expect(gate.minimumVersion(relay: relay) == "0.4.0")
        #expect(gate.minimumVersion == "0.4.0")
        #expect(!gate.shouldRecheck(relay: relay, now: now.addingTimeInterval(RelayVersionGate.recheckAfter - 1)))
        #expect(gate.shouldRecheck(relay: relay, now: now.addingTimeInterval(RelayVersionGate.recheckAfter)))
        // The relay lowered its minimum, or dropped it.
        gate.learned(RelayInfo(protocols: [2], minimumVersions: RelayMinimumVersions(iphone: "1.1.0")), relay: relay, now: now)
        #expect(gate.minimumVersion(relay: relay) == nil)
        #expect(gate.minimumVersion == nil)
        #expect(!gate.shouldRecheck(relay: relay, now: now.addingTimeInterval(RelayVersionGate.recheckAfter)))
    }

    @Test func aRefusalBlocksUntilInfoNoLongerAsks() {
        var gate = RelayVersionGate(client: mac)
        let relay = "https://relay.stewcli.com"
        gate.refused(RelayClientTooOld(platform: "mac", minimumVersion: "0.5.0"), relay: relay, now: now)
        #expect(gate.minimumVersion(relay: relay) == "0.5.0")
        gate.learned(RelayInfo(protocols: [2]), relay: relay, now: now.addingTimeInterval(600))
        #expect(gate.blocked.isEmpty)
    }

    @Test func theNoticeNamesTheHighestMinimum() {
        var gate = RelayVersionGate(client: mac)
        gate.refused(RelayClientTooOld(platform: "mac", minimumVersion: "0.10.0"), relay: "https://one", now: now)
        gate.refused(RelayClientTooOld(platform: "mac", minimumVersion: "0.9.1"), relay: "https://two", now: now)
        #expect(gate.minimumVersion == "0.10.0")
        #expect(gate.minimumVersion(relay: "https://two") == "0.9.1")
    }

    @Test func aClientVersionRecheckAlwaysAsks() {
        let info = RelayProbe.v2(RelayInfo(protocols: [2]))
        #expect(RelayInfoRefresh.shouldAsk(cached: info, age: 0, purpose: .clientVersion))
        #expect(!RelayInfoRefresh.shouldAsk(cached: info, age: 0, purpose: .use))
    }
}
