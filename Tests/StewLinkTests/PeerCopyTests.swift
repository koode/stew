import Foundation
import Testing
import StewCore
@testable import StewLink

private let session = SessionInfo(name: "api")

private func permission() -> StewRequest {
    StewRequest(session: session, prompt: .permission(PermissionRequest(action: "Deploy", reason: "asked")))
}

@Test func panelAnswersToAPermissionGoBackAsThePhonesWould() {
    #expect(PeerCopy.choice(for: StewResponse(status: .approved), to: permission(), flow: nil) == .approve)
    #expect(PeerCopy.choice(for: StewResponse(status: .denied, note: "no"), to: permission(), flow: nil) == .deny)
    // Esc or a time-out here is no answer: the request stays open on the Mac that asked.
    #expect(PeerCopy.choice(for: StewResponse(status: .dismissed), to: permission(), flow: nil) == nil)
    #expect(PeerCopy.choice(for: StewResponse(status: .timeout), to: permission(), flow: nil) == nil)
}

@Test func typedAnswersKeepTheirKind() {
    let plain = StewRequest(session: session, prompt: .input(InputRequest(question: "Domain?")))
    let secret = StewRequest(session: session, prompt: .input(InputRequest(question: "Token?", secret: true)))
    #expect(PeerCopy.choice(for: StewResponse(status: .answered, text: "example.com"), to: plain, flow: nil) == .text("example.com"))
    #expect(PeerCopy.choice(for: StewResponse(status: .answered, text: "s3cret"), to: secret, flow: nil) == .secret("s3cret"))
    #expect(PeerCopy.choice(for: StewResponse(status: .later), to: secret, flow: nil) == .enterLater)
}

@Test func questionAnswersComeFromThePanelsSelections() throws {
    let set = QuestionSet(questions: [
        Question(question: "Which?", header: "Pick", options: [QuestionOption(label: "A", description: ""), QuestionOption(label: "B", description: "")]),
        Question(question: "And?", header: "More", options: [QuestionOption(label: "C", description: ""), QuestionOption(label: "D", description: "")], multiSelect: true),
    ])
    var flow = QuestionFlow(questions: set.questions)
    _ = flow.choose(1)
    flow.go(to: 1)
    _ = flow.choose(0)
    _ = flow.choose(1)
    let request = StewRequest(session: session, prompt: .question(set))
    let choice = try #require(PeerCopy.choice(for: StewResponse(status: .answered), to: request, flow: flow))
    #expect(choice == .answers([LinkQuestionAnswer(selected: [1]), LinkQuestionAnswer(selected: [0, 1])]))
    // The Mac that asked rebuilds the same answers from them.
    guard case .answers(let answers) = choice else { return }
    #expect(QuestionFlow(set: set, linkAnswers: answers)?.selections == flow.selections)
}

@Test func needsItemsShowOnThePairedMacToo() {
    #expect(PeerCopy.shows(StewRequest(session: session, prompt: .needs(NeedsRequest(title: "Sign in")), wait: false)))
    #expect(PeerCopy.shows(permission()))
}

@Test func needsAnswersGoBackAsThePhonesDoPlusDecline() {
    let needs = StewRequest(session: session, prompt: .needs(NeedsRequest(title: "Sign in", doneLabel: "Signed in", answers: ["Can't sign in"])), wait: false)
    // Done goes as `done` also with a label of its own, so an older Mac still takes it.
    #expect(PeerCopy.choice(for: StewResponse(status: .done, answer: "Signed in"), to: needs, flow: nil) == .done)
    #expect(PeerCopy.choice(for: StewResponse(status: .answered, answer: "Can't sign in"), to: needs, flow: nil) == .needsAnswer("Can't sign in"))
    #expect(PeerCopy.choice(for: StewResponse(status: .answered), to: needs, flow: nil) == nil)
    #expect(PeerCopy.choice(for: StewResponse(status: .dismissed, note: "not today"), to: needs, flow: nil) == .decline)
}

private func link(_ request: StewRequest, deadline: Date?, queued: Bool = false, extendBy: Double? = 60, pausedRemaining: Double? = nil) -> LinkRequest {
    LinkRequest(
        requestId: "r", macName: "Studio", request: request, receivedAt: Date(timeIntervalSince1970: 1000), deadline: deadline,
        queued: queued, extendBy: extendBy, hardDeny: false, risk: nil, pausedRemaining: pausedRemaining
    )
}

@Test func theCopysClockShowsTheAskingMacs() {
    let deadline = Date(timeIntervalSince1970: 2000)
    #expect(PeerCopy.clock(of: link(permission(), deadline: deadline)) == PeerCopy.Clock(deadline: deadline, pausedRemaining: nil))
    // Paused there: the deadline it keeps for phones is not the copy's.
    #expect(PeerCopy.clock(of: link(permission(), deadline: deadline, pausedRemaining: 42)) == PeerCopy.Clock(deadline: nil, pausedRemaining: 42))
    // Waiting for its turn there, or no time limit: no clock.
    #expect(PeerCopy.clock(of: link(permission(), deadline: nil, queued: true)) == PeerCopy.Clock(deadline: nil, pausedRemaining: nil))
    #expect(PeerCopy.clock(of: link(permission(), deadline: nil, extendBy: nil)) == PeerCopy.Clock(deadline: nil, pausedRemaining: nil))
}

@Test func theCopyGoesAtTheLatestAfterTheAskingMacsHardLimit() {
    var request = permission()
    #expect(PeerCopy.latestEnd(of: link(request, deadline: nil)) == nil)
    request.maxWait = 600
    #expect(PeerCopy.latestEnd(of: link(request, deadline: nil)) == Date(timeIntervalSince1970: 1000 + 600 + PeerCopy.endGrace))
}

@Test func aMacRegistersWithoutAPushToken() throws {
    let identity = LinkIdentity()
    let hello = LinkEnvelope(pairingId: "p", kind: .hello, sender: .phone, requestId: "pairing", messageId: "m", expiresAt: 0)
    let registration = RelayRegistration(registrationToken: "t", deviceToken: nil, environment: nil, phoneKeys: identity.publicKeys, hello: hello)
    let json = try #require(try JSONSerialization.jsonObject(with: LinkJSON.encode(registration)) as? [String: Any])
    #expect(json["deviceToken"] == nil)
    #expect(json["environment"] == nil)
}

@Test func theHelloSaysWhenTheDeviceIsAMac() throws {
    let keys = LinkIdentity().publicKeys
    let mac = try LinkJSON.decode(LinkHello.self, from: LinkJSON.encode(LinkHello(phoneName: "Studio", phoneKeys: keys, isMac: true)))
    #expect(mac.isMac == true)
    // The iPhone app sends no such field.
    let phone = try JSONSerialization.jsonObject(with: LinkJSON.encode(LinkHello(phoneName: "iPhone", phoneKeys: keys))) as? [String: Any]
    #expect(phone?["isMac"] == nil)
}

@Test func theHandedOverCodeTravelsAsAChoice() throws {
    let choice = LinkChoice.peerLink("stew://pair?code=abc")
    #expect(try LinkJSON.decode(LinkChoice.self, from: LinkJSON.encode(choice)) == choice)
    #expect(LinkPeer.requestId == "peer-link")
}

private let assessment = RiskAssessment(verdict: .softDeny, risk: .high, rule: "Git Destructive", summary: "Force-pushes.", defaultRules: true)

private func link(_ request: StewRequest, risk: RiskAssessment? = nil, explaining: Bool? = nil) -> LinkRequest {
    LinkRequest(
        requestId: "r1", macName: "Studio", request: request, receivedAt: Date(), deadline: nil, queued: false,
        extendBy: nil, hardDeny: false, risk: risk, explaining: explaining
    )
}

private func blocked(explanation: RiskAssessment? = nil) -> StewRequest {
    var permission = PermissionRequest(action: "Push", reason: "asked")
    permission.blocked = BlockedCall(
        toolName: "Bash", category: "Destructive", reason: "[Destructive]", hardDeny: false, projectRoot: "/tmp", suggestions: [], explanation: explanation
    )
    return StewRequest(session: session, prompt: .permission(permission))
}

@Test func theCopyShowsTheRatingTheOtherMacSent() {
    #expect(PeerCopy.risk(of: link(permission(), risk: assessment)) == .checked(assessment))
    #expect(PeerCopy.risk(of: link(permission())) == .none)
}

@Test func aBlockedCallWaitsForTheOtherMacsExplanation() {
    let running = PeerCopy.risk(of: link(blocked(), explaining: true))
    #expect(running == .blocked(blocked().permissionBlocked!, explaining: true))
    // The update carries the explanation inside the blocked call; nothing runs any more.
    let done = PeerCopy.risk(of: link(blocked(explanation: assessment)))
    guard case .blocked(let call, let explaining) = done else {
        Issue.record("expected a blocked call, got \(done)")
        return
    }
    #expect(call.explanation == assessment)
    #expect(!explaining)
}

@Test func anExplanationThatArrivedEndsTheWait() {
    // An older Mac may still say it explains while the explanation is already there.
    let risk = PeerCopy.risk(of: link(blocked(explanation: assessment), explaining: true))
    #expect(risk == .blocked(blocked(explanation: assessment).permissionBlocked!, explaining: false))
}

private extension StewRequest {
    var permissionBlocked: BlockedCall? {
        if case .permission(let permission) = prompt { return permission.blocked }
        return nil
    }
}

@Test(arguments: [Severity.high, .critical])
func anApprovalAfterTheRatingIsTaken(severity: Severity) {
    let config = StewConfig.ClassifierConfig()
    let asked = SeverityRules.phoneConfirmation(severity, config: config)
    #expect(asked != nil)
    #expect(SeverityRules.acceptsPhoneApproval(confirmation: asked, confirmed: PeerCopy.confirmed(.approve, shown: asked)))
    // Approved before the rating reached this Mac: the user never saw it.
    #expect(!SeverityRules.acceptsPhoneApproval(confirmation: asked, confirmed: PeerCopy.confirmed(.approve, shown: nil)))
}

@Test func onlyAnApprovalSaysItWasConfirmed() {
    #expect(PeerCopy.confirmed(.deny, shown: .confirm) == nil)
    #expect(PeerCopy.confirmed(.approve, shown: nil) == nil)
}

@Test func aPairedMacsCriticalRequestNeedsTheStrongerShortcut() {
    #expect(SeverityRules.needsStrongApprove(peerConfirmation: .hold))
    #expect(!SeverityRules.needsStrongApprove(peerConfirmation: .confirm))
    #expect(!SeverityRules.needsStrongApprove(peerConfirmation: nil))
}

@Test func aLateAnswerFromHistoryReachesTheMacThatAskedAsGiven() throws {
    let set = QuestionSet(questions: [
        Question(question: "Which?", header: "Pick", options: [QuestionOption(label: "A", description: ""), QuestionOption(label: "A or B", description: "")]),
        Question(question: "And?", header: "More", options: [QuestionOption(label: "C", description: ""), QuestionOption(label: "D", description: "")], multiSelect: true),
    ])
    var flow = QuestionFlow(questions: set.questions)
    _ = flow.choose(1)
    flow.go(to: 1)
    _ = flow.choose(0)
    _ = flow.choose(1)
    let request = StewRequest(session: session, prompt: .question(set))
    // History's preview hands over only the response, not its flow.
    let response = StewResponse(status: .answered, answers: flow.answers())
    let choice = try #require(PeerCopy.lateChoice(for: response, to: request))
    #expect(choice == .answers([LinkQuestionAnswer(selected: [1]), LinkQuestionAnswer(selected: [0, 1])]))
    guard case .answers(let answers) = choice else { return }
    #expect(QuestionFlow(set: set, linkAnswers: answers)?.answers() == response.answers)
}

@Test func aLateApprovalOrTypedAnswerGoesAsTheLiveOneWould() {
    #expect(PeerCopy.lateChoice(for: StewResponse(status: .approved), to: permission()) == .approve)
    #expect(PeerCopy.lateChoice(for: StewResponse(status: .denied, note: "no"), to: permission()) == .deny)
    let plain = StewRequest(session: session, prompt: .input(InputRequest(question: "Domain?")))
    #expect(PeerCopy.lateChoice(for: StewResponse(status: .answered, text: "example.com"), to: plain) == .text("example.com"))
    // Closing the late panel is no answer.
    #expect(PeerCopy.lateChoice(for: StewResponse(status: .dismissed), to: permission()) == nil)
}

@Test func howAPairedMacsTimedOutRequestEndedAfterAll() {
    #expect(PeerCopy.lateOutcome(.approved) == .approved)
    #expect(PeerCopy.lateOutcome(.denied) == .denied)
    #expect(PeerCopy.lateOutcome(.answered) == .answered)
    // Answered on that Mac itself: it does not say how.
    #expect(PeerCopy.lateOutcome(.answeredOnMac) == .answered)
    // Dismissed from the missed requests there: no late answer.
    #expect(PeerCopy.lateOutcome(.dismissed) == nil)
}
