import Foundation
import Testing
@testable import StewLink

struct PastedCodeTests {
    private let code = PairingCode.generate(relay: "https://relay.example.com", macName: "Studio", macKeys: LinkIdentity().publicKeys).text

    @Test func theCodeAloneComesBackTrimmed() {
        #expect(PairingCode.pasted("  \(code)\n") == code)
    }

    @Test func theTerminalCommandGivesItsCode() throws {
        #expect(PairingCode.pasted("stew pair '\(code)'") == code)
        #expect(PairingCode.pasted("$ stew pair \"\(code)\"") == code)
        #expect(try PairingCode(text: PairingCode.pasted("stew pair \(code)")).macName == "Studio")
    }

    @Test func theInviteLinkGivesTheStewCode() throws {
        let pairing = try PairingCode(text: code)
        let link = pairing.inviteLink.absoluteString
        #expect(link.hasPrefix("https://stewcli.com/app/invite#"))
        #expect(PairingCode.pasted(link) == code)
        #expect(PairingCode.pasted("Pair with my Mac: \(link)\n") == code)
        #expect(try PairingCode(text: link) == pairing)
    }

    @Test func theCodeIsInTheFragmentSoItNeverReachesTheServer() throws {
        let link = try PairingCode(text: code).inviteLink
        #expect(link.query == nil)
        #expect(link.fragment?.isEmpty == false)
    }

    @Test func textWithoutACodeIsLeftForTheParserToRefuse() {
        #expect(PairingCode.pasted(" hello ") == "hello")
        #expect(throws: PairingCode.InvalidCode.self) { try PairingCode(text: PairingCode.pasted("hello")) }
    }
}
