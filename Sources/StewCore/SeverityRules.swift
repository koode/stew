import Foundation

/// What a severity level changes about a permission request. Low and medium change
/// nothing; the risk check being off or failing means no severity, so nothing either.
public enum SeverityRules {
    /// Values of `ClassifierConfig.phoneConfirmation`.
    public enum PhoneScope {
        public static let highAndCritical = "highAndCritical"
        public static let critical = "critical"
        public static let off = "off"
    }

    /// Critical needs the stronger approve shortcut (⇧⌘↩ by default), like a hard deny.
    public static func needsStrongApprove(_ severity: Severity?, config: StewConfig.ClassifierConfig) -> Bool {
        severity == .critical && config.criticalNeedsStrongApprove
    }

    /// The same for a paired Mac's request. The Mac that asked takes a held button from a
    /// phone for it, so this panel asks for the stronger shortcut whatever its own setting.
    public static func needsStrongApprove(peerConfirmation: PhoneConfirmation?) -> Bool {
        peerConfirmation == .hold
    }

    /// Seconds added to the time to answer: high and critical get time to read first.
    public static func extraTime(_ severity: Severity?, config: StewConfig.ClassifierConfig) -> Double {
        guard let severity, severity >= .high else { return 0 }
        return max(0, config.highExtraTime)
    }

    /// High and critical take the warning look in the panel.
    public static func warns(_ severity: Severity?) -> Bool {
        guard let severity else { return false }
        return severity >= .high
    }

    /// The step the iPhone asks for before it approves: a sheet for high, a held button
    /// for critical. Nil when the level or the setting asks for none.
    public static func phoneConfirmation(_ severity: Severity?, config: StewConfig.ClassifierConfig) -> PhoneConfirmation? {
        guard let severity, severity >= .high else { return nil }
        switch config.phoneConfirmation {
        case PhoneScope.off:
            return nil
        case PhoneScope.critical:
            return severity == .critical ? .hold : nil
        default:
            return severity == .critical ? .hold : .confirm
        }
    }

    /// Whether the Mac takes an approval from the phone: one for a request that needs an
    /// extra confirmation must say the phone asked for it. A phone app from before
    /// severity never says so, so it cannot approve such a request.
    public static func acceptsPhoneApproval(confirmation: PhoneConfirmation?, confirmed: Bool?) -> Bool {
        confirmation == nil || confirmed == true
    }
}

/// The color and mark of the risk banner above a permission request. The severity sets
/// the color: low green, medium amber, high orange, critical red. A hard deny is always
/// red. The verdict sets the mark, so a blocked call keeps its warning sign at any level.
public struct RiskBannerLook: Equatable, Sendable {
    public enum Tint: Equatable, Sendable {
        case neutral, green, amber, orange, red
    }

    public enum Mark: Equatable, Sendable {
        /// The check still runs.
        case spinner
        case check
        case warning
        case stop
    }

    public var tint: Tint
    public var mark: Mark

    public init(tint: Tint, mark: Mark) {
        self.tint = tint
        self.mark = mark
    }

    public static func tint(_ severity: Severity) -> Tint {
        switch severity {
        case .low: .green
        case .medium: .amber
        case .high: .orange
        case .critical: .red
        }
    }

    /// A call the risk check judged. A result from before severity takes the verdict's
    /// color: green when auto mode would allow it, orange when it would block it.
    public static func checked(_ assessment: RiskAssessment, hardDeny: Bool = false) -> RiskBannerLook {
        if hardDeny || assessment.verdict == .hardDeny || assessment.severity == .critical {
            return RiskBannerLook(tint: .red, mark: .stop)
        }
        let warns = assessment.verdict == .softDeny || SeverityRules.warns(assessment.severity)
        let tint = assessment.severity.map(tint) ?? (assessment.verdict == .softDeny ? .orange : .green)
        return RiskBannerLook(tint: tint, mark: warns ? .warning : .check)
    }

    /// A call Claude Code's auto mode blocked. While stew's own check of it runs, the
    /// level is not known yet: a spinner, in neutral unless the block is a hard deny.
    /// Without an explanation and without a running check, it stays orange. `recorded`
    /// is the severity History kept for an ended call whose stored request lacks the
    /// explanation, which came after it; it counts as the explanation's.
    public static func blocked(explanation: RiskAssessment?, hardDeny: Bool, explaining: Bool, recorded: Severity? = nil) -> RiskBannerLook {
        let severity = explanation?.severity ?? recorded
        let red = hardDeny || severity == .critical
        if explanation == nil, explaining {
            return RiskBannerLook(tint: red ? .red : .neutral, mark: .spinner)
        }
        if red { return RiskBannerLook(tint: .red, mark: .stop) }
        return RiskBannerLook(tint: severity.map(tint) ?? .orange, mark: .warning)
    }
}
