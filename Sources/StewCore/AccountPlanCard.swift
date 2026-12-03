import Foundation

/// The plan card at the top of Settings ▸ Account, and the plan in the sidebar's
/// account row: the plan's state as a pill, one line about it, and on the right the
/// figure that matters now (the days a trial has left, or the billing interval) with
/// its date under it.
public struct AccountPlanCard: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        /// A trial: neither good nor a problem.
        case info
        case good
        case attention
        case neutral
    }

    /// The plan's name: the summary's, such as "stew Pro (gift)" or "Trial", without the
    /// interval when the figure shows it, and plain "stew Pro" when the pill names the
    /// kind, as for a running trial or gift.
    public var title: String
    /// The pill beside the plan's name: "Trial", "Active", "Not renewing".
    public var status: String
    public var tone: Tone
    /// The line under the name.
    public var line: String
    /// The large figure on the right: "9 days left", "Yearly". Nil when nothing is due.
    public var figure: String?
    /// Under the figure: "Ends Dec 12 at 20:41", "Renews Dec 3, 2027".
    public var caption: String?
    /// The figure turns to the attention tone when a trial or gift is nearly over.
    public var figureUrgent = false
    /// The plan in the sidebar's account row: "Trial, 9 days left", "stew Pro".
    public var sidebar: String

    /// The days left at which a trial or a gift counts as nearly over.
    public static let urgentDays = 3

    public init(
        plan: AccountPlan, appStore: AccountAppStoreSubscription? = nil, nextPlan: AccountNextPlan? = nil, now: Date,
        dateText: (Date) -> String
    ) {
        let summary = AccountPlanSummary(plan: plan, appStore: appStore, nextPlan: nextPlan, now: now, dateText: dateText)
        let fromAppStore = plan.source == .appStore
        let interval = Self.intervalName(plan.interval)
        // The gift line the summary adds beside a trial or a paid plan.
        let giftLine = summary.hint.split(separator: "\n").dropFirst().first.map(String.init)
        func withGift(_ text: String) -> String { giftLine.map { "\(text) \($0)" } ?? text }

        title = summary.name
        status = summary.status
        tone = Self.tone(summary.tone)
        line = summary.hint.replacingOccurrences(of: "\n", with: " ")
        figure = interval
        caption = nil
        sidebar = summary.status

        switch plan.status {
        case .trial:
            if let end = plan.trialEndsAt, end > now {
                let days = AccountPlanSummary.daysLeft(until: end, now: now)
                title = "stew Pro"
                status = "Trial"
                tone = .info
                line = withGift("Subscribe before it ends to keep the iPhone relay. Everything else in stew is free.")
                figure = Self.daysText(days)
                caption = "Ends \(dateText(end))"
                figureUrgent = days <= Self.urgentDays
                sidebar = "Trial, \(Self.daysText(days))"
            } else {
                figure = nil
            }
        case .active where plan.cancelAtPeriodEnd && fromAppStore:
            caption = plan.currentPeriodEnd.map { "Ends \(dateText($0))" }
            if let nextPlan {
                let kind = Self.intervalName(nextPlan.interval)?.lowercased()
                line = "Bought in the App Store. Your \(kind.map { "\($0) " } ?? "")web plan starts when it ends."
            } else {
                line = "Bought in the App Store. \(AccountPlanSummary.manageOnPhone)"
            }
        case .active where plan.cancelAtPeriodEnd:
            caption = plan.currentPeriodEnd.map { "Ends \(dateText($0))" }
            line = withGift("Subscribe again to keep the iPhone relay after that.")
        case .active:
            caption = plan.currentPeriodEnd.map { "Renews \(dateText($0))" }
            line = fromAppStore
                ? "Bought in the App Store. \(AccountPlanSummary.manageOnPhone)"
                : withGift("The iPhone relay is on. Everything else in stew is free.")
            sidebar = "stew Pro"
        case .pastDue:
            caption = nil
        case .canceled:
            if let end = plan.currentPeriodEnd, end > now {
                caption = "Ends \(dateText(end))"
                line = "Subscribe again to keep the iPhone relay after that."
            } else {
                figure = nil
            }
        case .expired:
            figure = nil
        case .gift:
            if summary.status == "Active" {
                title = "stew Pro"
                status = "Gift"
                line = "stew Pro is a gift to you, so the iPhone relay is on. Everything else in stew is free."
                sidebar = "stew Pro"
                if let end = plan.giftEndsAt {
                    let days = AccountPlanSummary.daysLeft(until: end, now: now)
                    figure = Self.daysText(days)
                    caption = "Ends \(dateText(end))"
                    figureUrgent = days <= Self.urgentDays
                } else {
                    figure = nil
                }
            } else {
                figure = nil
            }
        case .other:
            figure = nil
        }
        if let interval, figure == interval {
            title = title.replacingOccurrences(of: ", \(interval.lowercased())", with: "")
        }
    }

    /// "1 day left", "9 days left".
    static func daysText(_ days: Int) -> String {
        "\(days) \(days == 1 ? "day" : "days") left"
    }

    /// "Monthly", "Yearly", or nil when the interval is not known.
    static func intervalName(_ interval: AccountBillingInterval?) -> String? {
        switch interval {
        case .month: "Monthly"
        case .year: "Yearly"
        case .other, nil: nil
        }
    }

    private static func tone(_ tone: AccountPlanSummary.Tone) -> Tone {
        switch tone {
        case .good: .good
        case .attention: .attention
        case .neutral: .neutral
        }
    }
}
