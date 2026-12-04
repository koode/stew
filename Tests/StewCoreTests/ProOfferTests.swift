import Foundation
import Testing
@testable import StewCore

struct ProOfferTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    @Test func aCanceledOrEndedPlanIsOfferedToSubscribeAgain() throws {
        for plan in [AccountPlan(status: .canceled), AccountPlan(status: .expired), AccountPlan(status: .active, cancelAtPeriodEnd: true)] {
            let offer = try #require(ProOffer(signedIn: true, plan: plan, offers: 2, waitingForPayment: false, now: now))
            #expect(offer.button == "Subscribe again")
            #expect(offer.line.contains("voucher code"))
        }
    }

    @Test func aRunningTrialIsToldItEnds() throws {
        let trial = AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(9 * day))
        let offer = try #require(ProOffer(signedIn: true, plan: trial, offers: 2, waitingForPayment: false, now: now))
        #expect(offer.line.contains("after your trial"))
    }

    @Test func anEndedTrialGetsThePlainOffer() throws {
        let ended = AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(-day))
        let offer = try #require(ProOffer(signedIn: true, plan: ended, offers: 2, waitingForPayment: false, now: now))
        #expect(offer.line == "Answer your agents from your iPhone.")
        #expect(offer.button == "Subscribe")
    }

    @Test func nothingWhenThereIsNoCheckoutToOffer() {
        #expect(ProOffer(signedIn: true, plan: AccountPlan(status: .active), offers: 0, waitingForPayment: false, now: now) == nil)
    }

    @Test func nothingWhileACheckoutWaitsForItsPayment() {
        #expect(ProOffer(signedIn: true, plan: AccountPlan(status: .canceled), offers: 2, waitingForPayment: true, now: now) == nil)
    }

    @Test func nothingWhileTheAccountLoadsOrWhenSignedOut() {
        #expect(ProOffer(signedIn: true, plan: nil, offers: 2, waitingForPayment: false, now: now) == nil)
        #expect(ProOffer(signedIn: false, plan: nil, offers: 0, waitingForPayment: false, now: now) == nil)
    }
}
