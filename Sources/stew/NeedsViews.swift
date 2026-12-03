import AppKit
import SwiftUI
import StewCore

/// One look for needs items, in the panel header and the menu bar.
enum NeedsStyle {
    static let symbol = "hand.tap.fill"
    static let tint = Tone.teal.color
}

/// What the agent needs the user to do: the steps, commands to copy, links to open, the
/// other answers the agent offered, and Done; the header's close key is Not now. No time
/// limit, so no clock. Once its session cleared it, how it ended takes the buttons'
/// place, as in History.
struct NeedsBody: View {
    let needs: NeedsRequest
    @ObservedObject var item: Item
    var agent: CodingAgent = .claudeCode
    @ObservedObject var coordinator: Coordinator
    var interactive: Bool
    @Environment(\.panelInInspector) private var inInspector

    var body: some View {
        let keymap = coordinator.keymap
        VStack(alignment: .leading, spacing: Spacing.block) {
            if !inInspector {
                Text(needs.title)
                    .font(TypeScale.title)
                    .foregroundStyle(Palette.text)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(needs.title)
            }
            if (needs.why ?? "").isEmpty == false || !needs.steps.isEmpty {
                PanelRows {
                    if let why = needs.why, !why.isEmpty {
                        InspectorRow(label: "Why") { LongText(text: why, size: 12, maxLines: 6) }
                    }
                    if !needs.steps.isEmpty {
                        InspectorRow(label: "Steps") {
                            CappedScroll(limit: Self.stepsHeight) { StepList(steps: needs.steps) }
                        }
                    }
                }
            }
            if !needs.commands.isEmpty {
                CappedScroll(limit: Self.commandsHeight) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(needs.commands.enumerated()), id: \.offset) { _, command in
                            NeedsCommandRow(command: command)
                        }
                    }
                }
            }
            if !needs.links.isEmpty || !needs.answers.isEmpty {
                PanelRows {
                    if !needs.links.isEmpty {
                        InspectorRow(label: needs.links.count == 1 ? "Link" : "Links") {
                            CappedScroll(limit: Self.linksHeight) {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(needs.links.enumerated()), id: \.offset) { _, link in
                                        LinkRow(link: link).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                        }
                    }
                    if !needs.answers.isEmpty {
                        InspectorRow(label: needs.answers.count == 1 ? "Other answer" : "Other answers") {
                            GroupedList {
                                ForEach(Array(needs.answers.prefix(NeedsRequest.maxAnswers).enumerated()), id: \.offset) { index, answer in
                                    if index > 0 { Hairline().padding(.leading, OptionRow.textInset) }
                                    OptionRow(
                                        option: QuestionOption(label: answer, description: ""),
                                        shortcut: keymap.options[index],
                                        selected: false,
                                        multiSelect: false
                                    ) {
                                        coordinator.choose(option: index)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if coordinator.textMode {
                ReplyEditor(
                    coordinator: coordinator,
                    placeholder: "Note for \(agent.name), sent with your answer",
                    hint: noteHint(keymap),
                    interactive: interactive
                )
            }
            // A long Done label gets a row of its own, still at the bottom right.
            if let closedEntry = item.closedEntry {
                OutcomeBanner(entry: closedEntry)
            } else if coordinator.showsButtons {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        secondaryButtons(keymap)
                        doneButton(keymap)
                    }
                    VStack(alignment: .trailing, spacing: 8) {
                        HStack(spacing: 8) { secondaryButtons(keymap) }
                        doneButton(keymap)
                    }
                }
            }
        }
    }

    /// The tallest the steps, commands and links grow before they scroll when the panel
    /// would not fit the screen, so a needs item with many of each still fits a small
    /// laptop screen with its buttons.
    static let stepsHeight: CGFloat = 124
    static let commandsHeight: CGFloat = 150
    static let linksHeight: CGFloat = 92

    @ViewBuilder
    private func secondaryButtons(_ keymap: Keymap) -> some View {
        ActionButton(title: "Decline", shortcut: keymap[.deny]) { coordinator.perform(.deny) }
        ActionButton(title: "Note", shortcut: keymap[.other]) { coordinator.perform(.other) }
        Spacer(minLength: 8)
    }

    private func doneButton(_ keymap: Keymap) -> some View {
        ActionButton(title: needs.doneTitle, shortcut: keymap[.approve], role: .primary) { coordinator.perform(.approve) }
            .help(needs.doneTitle)
    }

    /// Which keys send the note: Done's while typing, each other answer's and Decline's
    /// once Esc leaves the field.
    private func noteHint(_ keymap: Keymap) -> Text {
        let approve = keymap[.approve].text
        let deny = keymap[.deny].text
        guard needs.hasCustomAnswers else {
            return Text("\(approve) marks it done with this note. Esc leaves the field, then \(deny) declines with it.")
        }
        guard let lastIndex = needs.answers.indices.last else {
            return Text("\(approve) answers \u{201C}\(needs.doneTitle)\u{201D} with this note. Esc leaves the field, then \(deny) declines with it.")
        }
        let answerKeys = lastIndex == 0
            ? keymap.options[0].text
            : Text("\(keymap.options[0].text) to \(keymap.options[lastIndex].text)")
        return Text("\(approve) answers \u{201C}\(needs.doneTitle)\u{201D} with this note. Esc leaves the field, then \(answerKeys) give the other answers and \(deny) declines, with the note.")
    }
}

/// Numbered steps, each number on a filled disc, so the text of every step starts at
/// the same x.
struct StepList: View {
    let steps: [String]

    var body: some View {
        let discWidth: CGFloat = steps.count >= 10 ? 20 : 16
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1)")
                        .font(.system(size: 10, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.secondary)
                        .frame(width: discWidth, height: 16)
                        .background(Capsule().fill(Palette.hover))
                    Text(step)
                        .font(TypeScale.callout)
                        .foregroundStyle(Palette.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// A command to run, in a code box named after its label, with Copy in its header.
struct NeedsCommandRow: View {
    let command: NeedsCommand
    @Environment(\.panelHeightLimited) private var heightLimited

    var body: some View {
        // In a panel taller than the screen the commands section scrolls as a whole, so
        // a long command does not scroll inside it.
        CommandBox(command: command.command, label: command.label.flatMap { $0.isEmpty ? nil : $0 } ?? "Terminal", scrolls: !heightLimited)
    }
}

/// A link that opens in the default browser.
struct LinkRow: View {
    let link: NeedsLink

    var body: some View {
        Button {
            guard NeedsRequest.isWebURL(link.url), let url = URL(string: link.url) else { return }
            NSWorkspace.shared.open(url)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(link.displayText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(TypeScale.callout)
            .foregroundStyle(Palette.paprikaText)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(link.url)
    }
}
