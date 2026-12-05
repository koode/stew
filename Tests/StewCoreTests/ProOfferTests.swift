import Foundation
import Testing
@testable import StewCore

struct ProOfferTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60
    private let plain = [AccountOffer(interval: .month, label: "$5 / month", url: URL(string: "https://buy.stripe.com/m")!), AccountOffer(interval: .year, label: "$50 / year", url: URL(string: "https://buy.stripe.com/y")!)]
    private var discounted: [AccountOffer] {
        plain.map { offer in
            var changed = offer
            changed.discount = AccountOfferDiscount(label: "20% off for 6 months", percentOff: 20, months: 6)
            return changed
        }
    }

    @Test func aCanceledOrEndedPlanIsOfferedToSubscribeAgain() throws {
        for plan in [AccountPlan(status: .canceled), AccountPlan(status: .expired), AccountPlan(status: .active, cancelAtPeriodEnd: true)] {
            let offer = try #require(ProOffer(signedIn: true, plan: plan, offers: plain, waitingForPayment: false, now: now))
            #expect(offer.button == "Subscribe again")
            #expect(offer.line == "Subscribe again to keep the iPhone relay.")
            let winBack = try #require(ProOffer(signedIn: true, plan: plan, offers: discounted, waitingForPayment: false, now: now))
            #expect(winBack.line == "Subscribe again with 20% off for 6 months.")
        }
    }

    @Test func aDiscountedCheckoutTakesNoVoucherAndDecodesFromTheServer() throws {
        #expect(discounted[0].checkoutURL(voucher: "LAUNCH20") == discounted[0].url)
        #expect(plain[0].checkoutURL(voucher: "LAUNCH20").absoluteString.hasSuffix("prefilled_promo_code=LAUNCH20"))
        let json = #"{"interval":"month","label":"$5 / month","url":"https://account.stewcli.com/checkout/start?x=1","discount":{"label":"20% off for 6 months","percentOff":20,"months":6}}"#
        let decoded = try JSONDecoder().decode(AccountOffer.self, from: Data(json.utf8))
        #expect(decoded.discount == AccountOfferDiscount(label: "20% off for 6 months", percentOff: 20, months: 6))
        let withoutDiscount = try JSONDecoder().decode(AccountOffer.self, from: Data(#"{"interval":"month","label":"$5 / month","url":"https://buy.stripe.com/m"}"#.utf8))
        #expect(withoutDiscount.discount == nil)
    }

    @Test func aRunningTrialIsToldItEnds() throws {
        let trial = AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(9 * day))
        let offer = try #require(ProOffer(signedIn: true, plan: trial, offers: plain, waitingForPayment: false, now: now))
        #expect(offer.line.contains("after your trial"))
    }

    @Test func anEndedTrialGetsThePlainOffer() throws {
        let ended = AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(-day))
        let offer = try #require(ProOffer(signedIn: true, plan: ended, offers: plain, waitingForPayment: false, now: now))
        #expect(offer.line == "Answer your agents from your iPhone.")
        #expect(offer.button == "Subscribe")
    }

    @Test func nothingWhenThereIsNoCheckoutToOffer() {
        #expect(ProOffer(signedIn: true, plan: AccountPlan(status: .active), offers: [], waitingForPayment: false, now: now) == nil)
    }

    @Test func nothingWhileACheckoutWaitsForItsPayment() {
        #expect(ProOffer(signedIn: true, plan: AccountPlan(status: .canceled), offers: plain, waitingForPayment: true, now: now) == nil)
    }

    @Test func nothingWhileTheAccountLoadsOrWhenSignedOut() {
        #expect(ProOffer(signedIn: true, plan: nil, offers: plain, waitingForPayment: false, now: now) == nil)
        #expect(ProOffer(signedIn: false, plan: nil, offers: [], waitingForPayment: false, now: now) == nil)
    }
}
