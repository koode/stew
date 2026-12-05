import AppKit
import SwiftUI
import StewCore

/// Renders Settings ▸ Account in each state, for `stew snapshot`. It never touches the
/// keychain or the network.
enum AccountSnapshot {
    private struct Scenario {
        let name: String
        var signIn = SignInFlow()
        var code = ""
        var account: Account?
        var paymentWait: PaymentWait?
        var voucher = ""
        var heardFrom = HeardFromQuestion()
        var paymentOutcome: AccountModel.PaymentOutcome?
        var problem: String?
    }

    static func render(to directory: String, write: (AnyView, Bool, String) -> Void) {
        let now = Date()
        let day: TimeInterval = 86_400
        let email = "abby@example.com"
        let offers = [
            AccountOffer(interval: .month, amount: 500, currency: "usd", label: "$5 / month", url: URL(string: "https://buy.stripe.com/sample-monthly")!),
            AccountOffer(interval: .year, amount: 5000, currency: "usd", label: "$50 / year", url: URL(string: "https://buy.stripe.com/sample-yearly")!),
        ]
        // While an App Store subscription runs out, the offers start the web plan when it ends.
        let deferredOffers = [
            AccountOffer(interval: .month, amount: 500, currency: "usd", label: "$5 / month", url: URL(string: "https://account.stewcli.com/checkout/start?account=acc_sample&interval=month&signature=sample")!),
            AccountOffer(interval: .year, amount: 5000, currency: "usd", label: "$50 / year", url: URL(string: "https://account.stewcli.com/checkout/start?account=acc_sample&interval=year&signature=sample")!),
        ]
        func account(
            _ plan: AccountPlan, entitled: Bool, offers: [AccountOffer] = offers, appStore: AccountAppStoreSubscription? = nil,
            nextPlan: AccountNextPlan? = nil, email: String = email
        ) -> Account {
            Account(
                id: "acc_sample", email: email, plan: plan, entitled: entitled, offers: offers, lease: entitled ? "sample.lease" : nil,
                appStore: appStore, canSubscribeInApp: appStore == nil && !entitled, nextPlan: nextPlan
            )
        }
        let appStoreEnd = now.addingTimeInterval(23 * day)
        let start = SignInStart(signInId: "sample", pollToken: "sample", expiresAt: now.addingTimeInterval(540))
        var waiting = SignInFlow(email: email)
        _ = waiting.send()
        waiting.sent(.success(start))
        var wrongCode = waiting
        _ = wrongCode.checkCode("418207")
        _ = wrongCode.codeChecked(start, .failure(.wrongCode(attemptsLeft: 3)))
        var codesLocked = waiting
        _ = codesLocked.checkCode("418207")
        _ = codesLocked.codeChecked(start, .failure(.codesLocked))
        let trial = account(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(9 * day - 3600)), entitled: true)
        var newTrial = trial
        newTrial.heardFrom = .unanswered
        let scenarios = [
            Scenario(name: "signed-out"),
            Scenario(name: "waiting-for-code", signIn: waiting),
            Scenario(name: "wrong-code", signIn: wrongCode, code: "418207"),
            Scenario(name: "codes-locked", signIn: codesLocked, code: "418207"),
            Scenario(name: "trial", account: trial),
            Scenario(name: "heard-from", account: newTrial),
            Scenario(name: "heard-from-other", account: newTrial, heardFrom: HeardFromQuestion(source: .other, detail: "A newsletter")),
            Scenario(name: "voucher", account: trial, voucher: "LAUNCH20"),
            Scenario(name: "waiting-for-payment", account: trial, paymentWait: PaymentWait(startedAt: now)),
            Scenario(name: "active-monthly", account: account(
                AccountPlan(status: .active, currentPeriodEnd: now.addingTimeInterval(23 * day), interval: .month), entitled: true, offers: []
            )),
            Scenario(name: "cancel-at-period-end", account: account(
                AccountPlan(status: .active, currentPeriodEnd: now.addingTimeInterval(23 * day), cancelAtPeriodEnd: true, interval: .year), entitled: true
            )),
            Scenario(name: "payment-problem", account: account(
                AccountPlan(status: .pastDue, currentPeriodEnd: now.addingTimeInterval(4 * day), interval: .month), entitled: true
            )),
            Scenario(name: "gift", account: account(
                AccountPlan(status: .gift, trialEndsAt: now.addingTimeInterval(-40 * day), giftEndsAt: now.addingTimeInterval(60 * day)), entitled: true
            )),
            Scenario(name: "app-store-renewing", account: account(
                AccountPlan(status: .active, currentPeriodEnd: appStoreEnd, interval: .month, source: .appStore), entitled: true, offers: [],
                appStore: AccountAppStoreSubscription(productId: "nl.koode.stew.pro.monthly", renews: true, expiresAt: appStoreEnd)
            )),
            Scenario(name: "app-store-not-renewing", account: account(
                AccountPlan(status: .active, currentPeriodEnd: appStoreEnd, cancelAtPeriodEnd: true, interval: .year, source: .appStore), entitled: true,
                offers: deferredOffers, appStore: AccountAppStoreSubscription(productId: "nl.koode.stew.pro.yearly", renews: false, expiresAt: appStoreEnd)
            )),
            Scenario(name: "app-store-then-web", account: account(
                AccountPlan(status: .active, currentPeriodEnd: appStoreEnd, cancelAtPeriodEnd: true, interval: .year, source: .appStore), entitled: true,
                offers: [], appStore: AccountAppStoreSubscription(productId: "nl.koode.stew.pro.yearly", renews: false, expiresAt: appStoreEnd),
                nextPlan: AccountNextPlan(source: .stripe, interval: .month, startsAt: appStoreEnd)
            )),
            Scenario(name: "expired", account: account(
                AccountPlan(status: .expired, trialEndsAt: now.addingTimeInterval(-3 * day)), entitled: false
            )),
            Scenario(name: "trial-last-day", account: account(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(20 * 3600)), entitled: true)),
            Scenario(name: "canceled", account: account(
                AccountPlan(status: .canceled, currentPeriodEnd: now.addingTimeInterval(6 * day), interval: .month), entitled: true
            )),
            // A subscriber who canceled, offered the server's one-time discount.
            Scenario(name: "canceled-win-back", account: account(
                AccountPlan(status: .canceled, currentPeriodEnd: now.addingTimeInterval(-2 * day), interval: .month), entitled: false,
                offers: offers.map { offer in
                    var discounted = offer
                    discounted.discount = AccountOfferDiscount(label: "20% off for 6 months", percentOff: 20, months: 6)
                    return discounted
                }
            )),
            Scenario(name: "paid", account: account(
                AccountPlan(status: .active, currentPeriodEnd: now.addingTimeInterval(365 * day), interval: .year), entitled: true, offers: []
            ), paymentOutcome: .paid),
            Scenario(name: "payment-gave-up", account: trial, paymentOutcome: .gaveUp),
            Scenario(name: "offline", account: trial, problem: "Could not reach account.stewcli.com. Check your connection."),
            // A long address, and prices in four digits.
            Scenario(name: "long-strings", account: account(
                AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(13 * day)), entitled: true,
                offers: [
                    AccountOffer(interval: .month, amount: 12_900, currency: "usd", label: "$129 / month", url: URL(string: "https://buy.stripe.com/sample-monthly")!),
                    AccountOffer(interval: .year, amount: 123_400, currency: "usd", label: "$1,234 / year", url: URL(string: "https://buy.stripe.com/sample-yearly")!),
                ],
                email: "abigail.vanderlinden-hartmann@a-very-long-company-domain.example.com"
            )),
            // Offers from a server that sends no amounts: the labels stand in.
            Scenario(name: "offers-without-amounts", account: account(
                AccountPlan(status: .expired, trialEndsAt: now.addingTimeInterval(-3 * day)), entitled: false,
                offers: [
                    AccountOffer(interval: .month, label: "$5 / month", url: URL(string: "https://buy.stripe.com/sample-monthly")!),
                    AccountOffer(interval: .year, label: "$50 / year", url: URL(string: "https://buy.stripe.com/sample-yearly")!),
                ]
            )),
        ]
        let model = AccountModel.shared
        for scenario in scenarios {
            model.showSample(
                signIn: scenario.signIn, code: scenario.code, account: scenario.account, problem: scenario.problem, paymentWait: scenario.paymentWait,
                paymentOutcome: scenario.paymentOutcome, voucher: scenario.voucher, heardFrom: scenario.heardFrom
            )
            for dark in [false, true] {
                let settings = SettingsModel()
                settings.load()
                settings.tab = .account
                let path = "\(directory)/settings-account-\(scenario.name)-\(dark ? "dark" : "light").png"
                let view = SettingsView(model: settings, approvals: ApprovalsModel(), history: HistoryModel(), updater: Updater(log: { _ in }), account: model)
                write(AnyView(view.frame(width: Snapshot.settingsSize.width, height: Snapshot.settingsSize.height)), dark, path)
                print(path)
            }
        }
    }
}
