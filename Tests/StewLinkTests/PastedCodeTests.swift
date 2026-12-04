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

    @Test func textWithoutACodeIsLeftForTheParserToRefuse() {
        #expect(PairingCode.pasted(" hello ") == "hello")
        #expect(throws: PairingCode.InvalidCode.self) { try PairingCode(text: PairingCode.pasted("hello")) }
    }
}
