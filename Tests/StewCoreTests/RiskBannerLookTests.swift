import Testing
@testable import StewCore

@Suite struct RiskBannerLookTests {
    private func explanation(_ severity: Severity?) -> RiskAssessment {
        RiskAssessment(verdict: .softDeny, risk: .high, rule: nil, summary: "Runs a query in production.", severity: severity)
    }

    @Test func aBlockedCallTakesTheColorOfItsSeverity() {
        let tints = Severity.allCases.map { RiskBannerLook.blocked(explanation: explanation($0), hardDeny: false, explaining: false).tint }
        #expect(tints == [.green, .amber, .orange, .red])
        #expect(RiskBannerLook.blocked(explanation: explanation(.low), hardDeny: false, explaining: false).mark == .warning)
        #expect(RiskBannerLook.blocked(explanation: explanation(.critical), hardDeny: false, explaining: false).mark == .stop)
    }

    @Test func anEndedBlockedCallTakesTheSeverityHistoryKept() {
        let tints = Severity.allCases.map { RiskBannerLook.blocked(explanation: nil, hardDeny: false, explaining: false, recorded: $0).tint }
        #expect(tints == [.green, .amber, .orange, .red])
        #expect(RiskBannerLook.blocked(explanation: nil, hardDeny: false, explaining: false, recorded: .high).mark == .warning)
        #expect(RiskBannerLook.blocked(explanation: nil, hardDeny: false, explaining: false, recorded: .critical).mark == .stop)
        // The explanation, when the request has one, wins over what History kept.
        #expect(RiskBannerLook.blocked(explanation: explanation(.low), hardDeny: false, explaining: false, recorded: .critical).tint == .green)
    }

    @Test func aBlockedCallShowsASpinnerWhileItsCheckRuns() {
        #expect(RiskBannerLook.blocked(explanation: nil, hardDeny: false, explaining: true) == RiskBannerLook(tint: .neutral, mark: .spinner))
        // A hard deny is red before the check knows more.
        #expect(RiskBannerLook.blocked(explanation: nil, hardDeny: true, explaining: true) == RiskBannerLook(tint: .red, mark: .spinner))
        // No check, or a check that ended without an explanation.
        #expect(RiskBannerLook.blocked(explanation: nil, hardDeny: false, explaining: false) == RiskBannerLook(tint: .orange, mark: .warning))
        #expect(RiskBannerLook.blocked(explanation: nil, hardDeny: true, explaining: false) == RiskBannerLook(tint: .red, mark: .stop))
    }

    @Test func aHardDenyIsRedAtAnySeverity() {
        #expect(RiskBannerLook.blocked(explanation: explanation(.low), hardDeny: true, explaining: false).tint == .red)
        let hard = RiskAssessment(verdict: .hardDeny, risk: .high, rule: nil, summary: "Uploads a key.", severity: .low)
        #expect(RiskBannerLook.checked(hard) == RiskBannerLook(tint: .red, mark: .stop))
        let allow = RiskAssessment(verdict: .allow, risk: .low, rule: nil, summary: "Reads a file.", severity: .low)
        #expect(RiskBannerLook.checked(allow, hardDeny: true).tint == .red)
    }

    @Test func aCheckedCallTakesTheColorOfItsSeverityAndTheMarkOfItsVerdict() {
        func look(_ verdict: RiskAssessment.Verdict, _ severity: Severity?) -> RiskBannerLook {
            RiskBannerLook.checked(RiskAssessment(verdict: verdict, risk: .low, rule: nil, summary: "", severity: severity))
        }
        #expect(look(.allow, .low) == RiskBannerLook(tint: .green, mark: .check))
        #expect(look(.allow, .medium) == RiskBannerLook(tint: .amber, mark: .check))
        #expect(look(.allow, .high) == RiskBannerLook(tint: .orange, mark: .warning))
        #expect(look(.allow, .critical) == RiskBannerLook(tint: .red, mark: .stop))
        #expect(look(.softDeny, .low) == RiskBannerLook(tint: .green, mark: .warning))
        // Results from before severity keep the verdict's color.
        #expect(look(.allow, nil) == RiskBannerLook(tint: .green, mark: .check))
        #expect(look(.softDeny, nil) == RiskBannerLook(tint: .orange, mark: .warning))
    }
}
