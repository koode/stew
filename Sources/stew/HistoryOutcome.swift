import SwiftUI
import StewCore

/// One form for every outcome: a tinted capsule, the same size in every row. A late
/// answer shows as its own outcome, such as "Approved late", in that outcome's tone.
struct OutcomePill: View {
    let entry: HistoryEntry

    var body: some View {
        StatusPill(text: entry.outcomeLabel, tone: entry.shownOutcome.tone)
    }
}

extension HistoryEntry {
    /// The outcome History shows: a late answer wins over the timeout.
    var shownOutcome: Outcome { late?.outcome ?? outcome }
}

extension HistoryEntry.Outcome {
    /// The outcome's tone, or nil for a neutral one.
    var tone: Tone? {
        switch self {
        case .approved, .done: .green
        case .denied: .red
        case .answered, .acknowledged, .resolvedByClaude, .answeredInSession: .blue
        case .timedOut, .later: .orange
        case .movedOn, .dismissed, .callerGone: nil
        }
    }

    var symbol: String {
        switch self {
        case .approved, .done, .answered, .acknowledged, .resolvedByClaude, .answeredInSession: "checkmark"
        case .denied: "xmark"
        case .timedOut, .later: "clock"
        case .dismissed, .callerGone, .movedOn: "minus"
        }
    }
}
