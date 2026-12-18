import Foundation
import Testing
import StewCore
@testable import StewLink

/// A paired Mac on 0.3.5 and the iPhone app read the same payloads as this build. These
/// stand-ins hold only what 0.3.5 knew, decoded with the same synthesized Codable.
private enum ChoiceIn035: Codable, Equatable {
    case approve, deny, moreTime
    case answers([LinkQuestionAnswer])
    case done
    case needsAnswer(String)
    case text(String)
    case enterSoon, enterLater
    case secret(String)
    case viewing, left
    case peerLink(String)
}

private struct AnswerIn035: Codable {
    var requestId: String
    var choice: ChoiceIn035
    var phoneName: String
}

private struct RequestIn035: Codable {
    var requestId: String
    var macName: String
    var request: StewRequest
    var receivedAt: Date
    var deadline: Date?
    var queued: Bool
    var extendBy: Double?
    var hardDeny: Bool
    var viewingOn: String?
}

private func permission() -> StewRequest {
    StewRequest(session: SessionInfo(name: "api"), prompt: .permission(PermissionRequest(action: "Deploy", reason: "asked")))
}

@Test func anOlderMacAndThePhoneReadARequestWithTheNewFields() throws {
    let deadline = Date(timeIntervalSince1970: 2000)
    let request = LinkRequest(
        requestId: "r", macName: "Studio", request: permission(), receivedAt: Date(timeIntervalSince1970: 1000), deadline: deadline,
        queued: false, extendBy: 60, hardDeny: false, risk: nil, pausedRemaining: 30, countsPeerFront: true
    )
    let old = try LinkJSON.decode(RequestIn035.self, from: LinkJSON.encode(request))
    #expect(old.requestId == "r")
    #expect(old.deadline == deadline)
    #expect(old.queued == false)
}

@Test func aRequestFromAnOlderMacHasNoneOfTheNewFields() throws {
    let old = RequestIn035(
        requestId: "r", macName: "Studio", request: permission(), receivedAt: Date(timeIntervalSince1970: 1000), deadline: nil,
        queued: true, extendBy: 60, hardDeny: false, viewingOn: nil
    )
    let decoded = try LinkJSON.decode(LinkRequest.self, from: LinkJSON.encode(old))
    #expect(decoded.pausedRemaining == nil)
    // No front reports to a Mac that cannot read them.
    #expect(decoded.countsPeerFront == nil)
    #expect(PeerCopy.clock(of: decoded) == PeerCopy.Clock(deadline: nil, pausedRemaining: nil))
}

@Test func theNewChoicesRoundTrip() throws {
    for choice in [LinkChoice.atFront, .leftFront, .decline] {
        let answer = LinkAnswer(requestId: "r", choice: choice, phoneName: "MacBook")
        #expect(try LinkJSON.decode(LinkAnswer.self, from: LinkJSON.encode(answer)).choice == choice)
    }
}

@Test func anOlderMacCannotReadTheNewChoicesSoTheyGoOnlyWhenAsked() throws {
    // 0.3.5 refuses such an answer as unreadable: the copy sends front reports only for a
    // request with `countsPeerFront`, and declines only for needs items, which 0.3.5
    // never sends to a paired Mac.
    for choice in [LinkChoice.atFront, .leftFront, .decline] {
        let data = try LinkJSON.encode(LinkAnswer(requestId: "r", choice: choice, phoneName: "MacBook"))
        #expect(throws: (any Error).self) { try LinkJSON.decode(AnswerIn035.self, from: data) }
    }
    // What 0.3.5 knew still reads the same both ways.
    for choice in [LinkChoice.viewing, .moreTime, .done, .needsAnswer("Can't sign in")] {
        let data = try LinkJSON.encode(LinkAnswer(requestId: "r", choice: choice, phoneName: "MacBook"))
        #expect(throws: Never.self) { try LinkJSON.decode(AnswerIn035.self, from: data) }
    }
}

@Test func aResolvedTimeoutFromAnOlderMacCountsAsMissed() throws {
    // The copy follows the asking Mac's end; 0.3.5 already says how it ended.
    let json = Data(#"{"requestId":"r","outcome":"timedOut","resolvedAt":0}"#.utf8)
    let resolved = try LinkJSON.decode(LinkResolved.self, from: json)
    #expect(resolved.outcome.isMissed)
    #expect(resolved.late == nil)
}
