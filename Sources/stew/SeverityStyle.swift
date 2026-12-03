import AppKit
import SwiftUI
import StewCore

extension Severity {
    /// Low is neutral, medium amber, high orange, critical red.
    var tone: Color {
        switch self {
        case .low: Ink.secondary
        case .medium: Tone.amber.color
        case .high: Tone.orange.color
        case .critical: Tone.red.color
        }
    }
}

/// The one form of a severity: the status capsule with the level's name and tone, in
/// the panel and in the history alike.
struct SeverityPill: View {
    let severity: Severity

    var body: some View {
        StatusPill(text: severity.label, tone: severity.tone)
    }
}

extension RiskBannerLook.Tint {
    var color: Color {
        switch self {
        case .neutral: Ink.secondary
        case .green: Tone.green.color
        case .amber: Tone.amber.color
        case .orange: Tone.orange.color
        case .red: Tone.red.color
        }
    }
}

extension RiskBannerLook.Mark {
    /// The banner's symbol, or nil for the spinner.
    var symbol: String? {
        switch self {
        case .spinner: nil
        case .check: "checkmark"
        case .warning: "exclamationmark.triangle.fill"
        case .stop: "xmark.octagon.fill"
        }
    }
}

extension RiskState {
    /// The risk banner's look for a checked or a blocked call; nil for the others.
    func look(explaining: Bool) -> RiskBannerLook? {
        switch self {
        case .done(let assessment): RiskBannerLook.checked(assessment)
        case .blocked(let blocked): RiskBannerLook.blocked(explanation: blocked.explanation, hardDeny: blocked.hardDeny, explaining: explaining)
        case .off, .checking, .failed: nil
        }
    }
}
