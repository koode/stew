import Foundation
import Testing
@testable import StewCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86_400
private let checkout = URL(string: "https://buy.stripe.com/sample")!

private func offer(_ interval: AccountBillingInterval, _ amount: Int?, _ currency: String? = "usd") -> AccountOffer {
    AccountOffer(interval: interval, amount: amount, currency: currency, label: "label", url: checkout)
}

private func card(_ plan: AccountPlan, appStore: AccountAppStoreSubscription? = nil, nextPlan: AccountNextPlan? = nil) -> AccountPlanCard {
    AccountPlanCard(plan: plan, appStore: appStore, nextPlan: nextPlan, now: now, dateText: { "D\(Int($0.timeIntervalSince(now) / day))" })
}

@Suite struct OfferPricingTests {
    @Test func formatsWholeAmountsWithoutCents() {
        #expect(OfferPricing.price(minorUnits: 500, currency: "usd") == "$5")
        #expect(OfferPricing.price(minorUnits: 417, currency: "usd") == "$4.17")
        #expect(OfferPricing.price(minorUnits: 123_400, currency: "usd") == "$1,234")
        #expect(OfferPricing.price(minorUnits: 5000, currency: "eur") == "€50")
        // A currency without cents counts whole units.
        #expect(OfferPricing.price(minorUnits: 800, currency: "jpy") == "¥800")
    }

    @Test func theYearlySavingComesFromTheAmounts() {
        let saving = OfferPricing.yearlySaving(in: [offer(.month, 500), offer(.year, 5000)])
        #expect(saving == OfferPricing.Saving(amount: 1000, currency: "usd", wholeMonths: 2))
        #expect(saving?.text == "2 months free")
        #expect(OfferPricing.yearlySaving(in: [offer(.month, 500), offer(.year, 5500)])?.text == "1 month free")
        // Not a whole number of months: the amount instead.
        #expect(OfferPricing.yearlySaving(in: [offer(.month, 600), offer(.year, 6500)])?.text == "Save $7 a year")
        #expect(OfferPricing.yearlySaving(in: [offer(.month, 12_900), offer(.year, 123_400)])?.text == "Save $314 a year")
    }

    @Test func noSavingWhereTheNumbersDoNotShowOne() {
        #expect(OfferPricing.yearlySaving(in: [offer(.month, 500), offer(.year, 6000)]) == nil)
        #expect(OfferPricing.yearlySaving(in: [offer(.month, 500), offer(.year, 7000)]) == nil)
        #expect(OfferPricing.yearlySaving(in: [offer(.month, nil), offer(.year, 5000)]) == nil)
        #expect(OfferPricing.yearlySaving(in: [offer(.month, 500), offer(.year, 5000, "eur")]) == nil)
        #expect(OfferPricing.yearlySaving(in: [offer(.year, 5000)]) == nil)
    }

    @Test func aPercentageDiscountLowersThePriceForItsMonths() {
        func discounted(_ interval: AccountBillingInterval, _ amount: Int?, percentOff: Int?, months: Int? = 6) -> AccountOffer {
            var plan = offer(interval, amount)
            plan.discount = AccountOfferDiscount(label: "20% off for 6 months", percentOff: percentOff, months: months)
            return plan
        }
        #expect(OfferPricing.discountedPrice(of: discounted(.month, 500, percentOff: 20)) == "$4")
        #expect(OfferPricing.discountedPrice(of: discounted(.year, 5000, percentOff: 20)) == "$40")
        #expect(OfferPricing.discountedPrice(of: discounted(.month, 499, percentOff: 15)) == "$4.24")
        #expect(OfferPricing.detail(discounted(.month, 500, percentOff: 20)) == "$4 a month for 6 months, then $5.")
        #expect(OfferPricing.detail(discounted(.year, 5000, percentOff: 20)) == "$40 for the first year, then $50 a year.")
        // Without a percentage or an amount the card keeps the plain price and line.
        #expect(OfferPricing.discountedPrice(of: discounted(.month, 500, percentOff: nil)) == nil)
        #expect(OfferPricing.discountedPrice(of: discounted(.month, nil, percentOff: 20)) == nil)
        #expect(OfferPricing.detail(discounted(.month, 500, percentOff: nil)) == "Billed each month. Cancel any time.")
        #expect(OfferPricing.discountedPrice(of: offer(.month, 500)) == nil)
    }

    @Test func aYearIsSpreadOverTwelveMonths() {
        #expect(OfferPricing.perMonth(offer(.year, 5000)) == "$4.17")
        #expect(OfferPricing.perMonth(offer(.month, 500)) == nil)
        #expect(OfferPricing.detail(offer(.year, 5000)) == "Billed once a year, $4.17 a month.")
        #expect(OfferPricing.detail(offer(.year, nil)) == "Billed once a year.")
        #expect(OfferPricing.price(of: offer(.month, nil)) == nil)
        #expect(OfferPricing.period(of: offer(.month, 500)) == "/ month")
    }
}

@Suite struct AccountPlanCardTests {
    @Test func aTrialShowsItsDaysLeftAndEnd() {
        let trial = card(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(9 * day - 3600)))
        #expect(trial.status == "Trial")
        #expect(trial.tone == .info)
        #expect(trial.figure == "9 days left")
        #expect(trial.caption == "Ends D8")
        #expect(!trial.figureUrgent)
        #expect(trial.sidebar == "Trial, 9 days left")
        #expect(trial.title == "stew Pro")
        let lastDay = card(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(3600)))
        #expect(lastDay.figure == "1 day left")
        #expect(lastDay.figureUrgent)
    }

    @Test func anEndedTrialIsExpired() {
        let ended = card(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(-day)))
        #expect(ended.status == "Expired")
        #expect(ended.tone == .attention)
        #expect(ended.figure == nil)
        #expect(ended.sidebar == "Expired")
        #expect(ended.title == "Trial")
    }

    @Test func anActivePlanShowsItsIntervalAndRenewal() {
        let active = card(AccountPlan(status: .active, currentPeriodEnd: now.addingTimeInterval(23 * day), interval: .year))
        #expect(active.status == "Active")
        #expect(active.tone == .good)
        #expect(active.figure == "Yearly")
        #expect(active.caption == "Renews D23")
        #expect(active.sidebar == "stew Pro")
        // The figure says Yearly: the name leaves it out.
        #expect(active.title == "stew Pro")
        let ending = card(AccountPlan(status: .active, currentPeriodEnd: now.addingTimeInterval(23 * day), cancelAtPeriodEnd: true, interval: .month))
        #expect(ending.status == "Not renewing")
        #expect(ending.caption == "Ends D23")
        #expect(ending.sidebar == "Not renewing")
    }

    @Test func anAppStorePlanSaysWhereToManageIt() {
        let end = now.addingTimeInterval(23 * day)
        let appStore = card(
            AccountPlan(status: .active, currentPeriodEnd: end, interval: .month, source: .appStore),
            appStore: AccountAppStoreSubscription(productId: "monthly", renews: true, expiresAt: end)
        )
        #expect(appStore.figure == "Monthly")
        #expect(appStore.title == "stew Pro (App Store)")
        #expect(appStore.line.contains(AccountPlanSummary.manageOnPhone))
        let thenWeb = card(
            AccountPlan(status: .active, currentPeriodEnd: end, cancelAtPeriodEnd: true, interval: .year, source: .appStore),
            appStore: AccountAppStoreSubscription(productId: "yearly", renews: false, expiresAt: end),
            nextPlan: AccountNextPlan(source: .stripe, interval: .month, startsAt: end)
        )
        #expect(thenWeb.tone == .neutral)
        #expect(thenWeb.line == "Bought in the App Store. Your monthly web plan starts when it ends.")
    }

    @Test func aGiftCountsDownToItsEnd() {
        let gift = card(AccountPlan(status: .gift, giftEndsAt: now.addingTimeInterval(60 * day)))
        #expect(gift.status == "Gift")
        #expect(gift.figure == "60 days left")
        #expect(gift.caption == "Ends D60")
        #expect(gift.sidebar == "stew Pro")
        #expect(gift.title == "stew Pro")
        let endedGift = card(AccountPlan(status: .gift, giftEndsAt: now.addingTimeInterval(-day)))
        #expect(endedGift.status == "Expired")
        #expect(endedGift.title == "stew Pro (gift)")
    }

    @Test func anEndedPlanKeepsItsIntervalInTheName() {
        let ended = card(AccountPlan(status: .canceled, currentPeriodEnd: now.addingTimeInterval(-day), interval: .month))
        #expect(ended.status == "Expired")
        #expect(ended.figure == nil)
        #expect(ended.title == "stew Pro, monthly")
    }

    @Test func aPaymentProblemKeepsTheSummaryLine() {
        let pastDue = card(AccountPlan(status: .pastDue, currentPeriodEnd: now.addingTimeInterval(4 * day), interval: .month))
        #expect(pastDue.status == "Payment problem")
        #expect(pastDue.tone == .attention)
        #expect(pastDue.line.hasPrefix("The last payment did not go through."))
        #expect(pastDue.sidebar == "Payment problem")
    }
}

@Suite struct HistoryTableTests {
    private func entry(_ summary: String, session: String = "release", endedHoursAgo hours: Double, command: String? = nil) -> HistoryEntry {
        HistoryEntry(
            received: now.addingTimeInterval(-hours * 3600 - 5), ended: now.addingTimeInterval(-hours * 3600),
            session: session, cwd: "/work/web-app", kind: "permission", summary: summary, command: command, detail: nil, outcome: .approved
        )
    }

    @Test func searchMatchesEveryWordAnywhere() {
        let entries = [
            entry("Push the v2.4.0 tag", endedHoursAgo: 1, command: "git push origin v2.4.0"),
            entry("Delete the build folder", session: "mobile-app", endedHoursAgo: 2),
        ]
        #expect(History.matching(entries, query: "").count == 2)
        #expect(History.matching(entries, query: "  ").count == 2)
        #expect(History.matching(entries, query: "PUSH origin").map(\.summary) == ["Push the v2.4.0 tag"])
        #expect(History.matching(entries, query: "mobile build").map(\.summary) == ["Delete the build folder"])
        #expect(History.matching(entries, query: "web-app").count == 2)
        #expect(History.matching(entries, query: "push mobile").isEmpty)
    }

    @Test func entriesGroupByTheDayTheyEnded() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // 2027-01-15 08:00 UTC.
        let morning = calendar.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 8))!
        func ended(_ hoursAgo: Double) -> HistoryEntry {
            var made = entry("x", endedHoursAgo: 0)
            made.ended = morning.addingTimeInterval(-hoursAgo * 3600)
            return made
        }
        let days = History.days([ended(1), ended(5), ended(10), ended(40), ended(24 * 30)], now: morning, calendar: calendar)
        #expect(days.map(\.title) == ["Today", "Yesterday", "Jan 13", "Dec 16, 2026"])
        #expect(days.map(\.entries.count) == [2, 1, 1, 1])
    }
}
