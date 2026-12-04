import Foundation

/// The stew Pro card above the account row in the Settings sidebar: shown while the
/// user does not pay for stew Pro and could, the same rule as the Subscribe section in
/// Settings ▸ Account. Its button opens Account.
public struct ProOffer: Equatable, Sendable {
    /// The line under "stew Pro".
    public var line: String
    /// "Subscribe", or "Subscribe again" for a plan that was canceled or ended.
    public var button = "Subscribe"

    /// Nil when there is nothing to offer: stew Pro is on and renews, the server lists
    /// no checkout for the account, a checkout waits for its payment, or the account is
    /// still loading. Also nil when signed out: the account row then asks to sign in,
    /// and the first sign-in starts the trial.
    public init?(signedIn: Bool, plan: AccountPlan?, offers: Int, waitingForPayment: Bool, now: Date) {
        guard signedIn, !waitingForPayment else { return nil }
        guard let plan, offers > 0 else { return nil }
        switch plan.status {
        case .trial where (plan.trialEndsAt ?? .distantPast) > now:
            line = "Subscribe to keep the iPhone relay after your trial."
        case .canceled, .expired, .active where plan.cancelAtPeriodEnd:
            line = "Subscribe again to keep the iPhone relay. A voucher code goes in at checkout."
            button = "Subscribe again"
        default:
            line = "Answer your agents from your iPhone."
        }
    }
}
