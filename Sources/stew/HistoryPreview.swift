import AppKit
import SwiftUI
import StewCore

/// The selected request in History, drawn with the panel's own views by a coordinator
/// of its own. One that can still be answered late keeps the panel's buttons; its
/// answers go to the daemon's coordinator as a late answer. An ended one shows how it
/// ended instead.
final class HistoryPreview {
    let entryID: UUID
    let mode: HistoryPreviewMode
    let coordinator: Coordinator
    /// Changes when the entry gets a late answer or stops being answerable, so the
    /// preview is built again.
    let signature: String

    init(entry: HistoryEntry, waiting: LateRequest?, onAnswer: @escaping (UUID, StewResponse) -> Bool) {
        entryID = entry.id
        coordinator = Coordinator()
        signature = Self.signature(entry, live: waiting != nil)
        let item: Item
        if let waiting {
            var request = waiting.request
            request.timeout = 0
            request.maxWait = nil
            mode = .late(ended: "\(entry.outcome.label(for: entry.agent)) \(DateText.moment(entry.ended))")
            item = Item(request: request, connection: nil)
            item.lateEntryID = entry.id
            coordinator.onPreviewAnswer = onAnswer
        } else {
            mode = .ended
            item = Item(request: entry.previewRequest, connection: nil)
            Self.restoreAnswer(of: entry, on: item)
        }
        if let blocked = item.blocked { item.risk = .blocked(blocked) }
        coordinator.showPreview(item, mode: mode)
    }

    static func signature(_ entry: HistoryEntry, live: Bool) -> String {
        "\(entry.id) \(live) \(entry.late?.answered.timeIntervalSince1970 ?? 0)"
    }

    /// The answer as the panel showed it when it was sent: the chosen options, the typed
    /// text, or dots for a secret, which stew never keeps.
    private static func restoreAnswer(of entry: HistoryEntry, on item: Item) {
        switch item.request.prompt {
        case .question(let set):
            item.flow = QuestionFlow.restoring(questions: set.questions, answers: entry.givenAnswers ?? [:])
        case .input(let input):
            if input.secret {
                item.inputText = entry.secretEntered ? secretStandIn : ""
            } else {
                item.inputText = entry.late?.text ?? entry.text ?? ""
            }
        case .permission, .notify, .needs, .sudo:
            break
        }
    }

    /// Any text: the field shows a secret as a fixed row of dots.
    private static let secretStandIn = "secret"

    /// The panel's shortcut for `event`, when the preview shows one, performed.
    func perform(_ event: NSEvent, layout: [Character: UInt16]) -> Bool {
        let modifiers = Self.modifiers(event.modifierFlags)
        for (shortcut, action) in coordinator.activeBindings()
        where shortcut.modifiers == modifiers && KeyCodes.code(for: shortcut.key, layout: layout) == event.keyCode {
            coordinator.perform(action)
            return true
        }
        return false
    }

    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> Modifiers {
        var modifiers: Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }
}

/// How an ended request ended, where the panel had its buttons.
struct OutcomeBanner: View {
    let entry: HistoryEntry

    var body: some View {
        let outcome = entry.shownOutcome
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: outcome.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(outcome.tone?.color ?? Palette.secondary)
                .frame(width: 14)
            Text(entry.outcomeLine(timeText: DateText.moment))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.text)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Radius.box, style: .continuous).fill(outcome.tone.map(Palette.toneFill) ?? Palette.hover))
    }
}

/// What History knows beyond the panel, as text for the inspector's rows.
enum HistoryDetails {
    /// Shown for a secret instead of its value, which stew never stores.
    static let secretEntered = "A secret was entered. stew does not keep it."

    static func answerText(_ answers: [String: String]) -> String {
        answers.sorted { $0.key < $1.key }.map { "\($0.key) → \($0.value)" }.joined(separator: "\n")
    }

    static func grantText(_ grant: GrantChoice) -> String {
        "\(grant.scope.value), \(grant.duration == .always ? "always" : "for 1 hour")"
    }

    /// The status the agent got, with the note that came with it.
    static func toldAgent(_ entry: HistoryEntry) -> String {
        if entry.outcome == .timedOut, entry.request?.agentAsksOnTimeout == true {
            return "Nothing: \(entry.agent.name) asked in its own prompt instead."
        }
        if let note = entry.note, !note.isEmpty {
            return "\(entry.outcome.label(for: entry.agent)): \(note)"
        }
        switch entry.outcome {
        case .callerGone: return "Nothing: the caller had stopped waiting."
        case .answered where entry.kind == "input": return entry.secret == true ? "The secret." : "The answer above."
        case .answered: return "The answers above."
        default: return "\(entry.outcome.label(for: entry.agent))."
        }
    }

    static func scopeTitle(_ scope: GrantChoice.Scope) -> String {
        switch scope.kind {
        case .exact: "This command: \(scope.value)"
        case .pattern: "Commands that start like this: \(scope.value)"
        case .category: "Anything auto mode blocks as \(scope.value)"
        }
    }
}

/// An AppKit view behind an area of SwiftUI, handed to `found`, so a click or a key can
/// be checked against the area and the window it is in.
struct AreaReader: NSViewRepresentable {
    let found: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { found(view) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { found(view) }
    }
}
