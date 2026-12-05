import Foundation

/// Prices for the plan choice, computed from the offers' amounts. The saving of the
/// yearly plan comes from the monthly and yearly amounts the server sends, so it is
/// never stated where the numbers do not show it.
public enum OfferPricing {
    /// A price in the currency's major unit, US English: "$5", "$4.17", "$1,234",
    /// "€50". Whole amounts go without cents.
    public static func price(minorUnits: Int, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = currency.uppercased()
        let digits = formatter.maximumFractionDigits
        let divisor = pow(10, Double(digits))
        let value = Double(minorUnits) / divisor
        if minorUnits % Int(divisor) == 0 {
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = 0
        }
        return formatter.string(from: NSNumber(value: value)) ?? "\(value) \(currency.uppercased())"
    }

    /// The offer's price alone, or nil when the server sent no amount.
    public static func price(of offer: AccountOffer) -> String? {
        guard let amount = offer.amount, let currency = offer.currency, !currency.isEmpty else { return nil }
        return price(minorUnits: amount, currency: currency)
    }

    /// The amount with the offer's percentage discount taken off, rounded to the nearest
    /// minor unit as Stripe does. Nil without an amount or a percentage.
    public static func discountedAmount(_ offer: AccountOffer) -> Int? {
        guard let amount = offer.amount, let percentOff = offer.discount?.percentOff, (1...100).contains(percentOff) else { return nil }
        return Int((Double(amount) * Double(100 - percentOff) / 100).rounded())
    }

    /// The price with the discount taken off ("$4"), or nil when the offer has no
    /// percentage discount or no amount: the card then shows the plain price.
    public static func discountedPrice(of offer: AccountOffer) -> String? {
        guard let discounted = discountedAmount(offer), let currency = offer.currency, !currency.isEmpty else { return nil }
        return price(minorUnits: discounted, currency: currency)
    }

    /// "/ month", "/ year", or nil for another interval.
    public static func period(of offer: AccountOffer) -> String? {
        switch offer.interval {
        case .month: "/ month"
        case .year: "/ year"
        case .other: nil
        }
    }

    /// What the yearly plan saves over twelve monthly payments in the same currency.
    public struct Saving: Equatable, Sendable {
        /// In the currency's minor unit.
        public var amount: Int
        public var currency: String
        /// Whole months the saving pays for, when it is an exact number of them.
        public var wholeMonths: Int?

        /// "2 months free", or "Save $7 a year" when the saving is not a whole number of
        /// months.
        public var text: String {
            if let wholeMonths {
                return wholeMonths == 1 ? "1 month free" : "\(wholeMonths) months free"
            }
            return "Save \(OfferPricing.price(minorUnits: amount, currency: currency)) a year"
        }
    }

    /// The yearly offer's saving, or nil when the offers do not show one: an amount or
    /// a currency is missing, the currencies differ, or a year costs as much or more.
    public static func yearlySaving(in offers: [AccountOffer]) -> Saving? {
        guard let monthly = offers.first(where: { $0.interval == .month }),
              let yearly = offers.first(where: { $0.interval == .year }),
              let monthlyAmount = monthly.amount, let yearlyAmount = yearly.amount, monthlyAmount > 0,
              let currency = monthly.currency, currency.lowercased() == yearly.currency?.lowercased() else { return nil }
        let saving = monthlyAmount * 12 - yearlyAmount
        guard saving > 0 else { return nil }
        return Saving(amount: saving, currency: currency, wholeMonths: saving % monthlyAmount == 0 ? saving / monthlyAmount : nil)
    }

    /// A yearly price spread over twelve months, rounded to the nearest minor unit:
    /// "$4.17". Nil for an offer that is not yearly or has no amount.
    public static func perMonth(_ offer: AccountOffer) -> String? {
        guard offer.interval == .year, let amount = offer.amount, let currency = offer.currency, !currency.isEmpty else { return nil }
        let monthly = Int((Double(amount) / 12).rounded())
        return price(minorUnits: monthly, currency: currency)
    }

    /// The line under a plan's price. With a discount: how long the lower price lasts
    /// and what follows. A discount of some months covers the first yearly payment
    /// whole, since that payment falls inside them.
    public static func detail(_ offer: AccountOffer) -> String {
        if let discounted = discountedPrice(of: offer), let full = price(of: offer), let months = offer.discount?.months, months > 0 {
            switch offer.interval {
            case .month: return "\(discounted) a month for \(months == 1 ? "1 month" : "\(months) months"), then \(full)."
            case .year: return "\(discounted) for the first year, then \(full) a year."
            case .other: return "\(discounted) for \(months == 1 ? "1 month" : "\(months) months"), then \(full)."
            }
        }
        switch offer.interval {
        case .month: return "Billed each month. Cancel any time."
        case .year: return perMonth(offer).map { "Billed once a year, \($0) a month." } ?? "Billed once a year."
        case .other: return "Cancel any time."
        }
    }

    /// The plan's name on its card: "Monthly", "Yearly", or the server's label.
    public static func name(_ offer: AccountOffer) -> String {
        switch offer.interval {
        case .month: "Monthly"
        case .year: "Yearly"
        case .other: offer.label
        }
    }
}
