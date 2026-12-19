import AppKit
import SwiftUI
import StewCore

/// Settings ▸ History: every finished request in a table grouped by day, with the All
/// and Missed filter and a search, and the selected request in an inspector beside it.
/// A request that timed out can still be answered from the inspector.
struct HistoryView: View {
    @ObservedObject var model: HistoryModel
    @State private var confirmingClear = false

    var body: some View {
        WindowPage(title: SettingsTab.history.title, subtitle: "Last \(model.keepDays) days", scrolls: false) {
            toolbar
        } content: {
            GeometryReader { geometry in
                // The inspector shows the request at the panel's width; the table takes
                // what is left, and gives the inspector room first in a narrow window.
                let inspector = min(HistoryInspector.width, max(geometry.size.width * 0.55, 0))
                HStack(spacing: 0) {
                    HistoryTable(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Hairline(vertical: true)
                    HistoryInspector(model: model)
                        .frame(width: inspector)
                        .frame(maxHeight: .infinity)
                }
            }
            .overlay(alignment: .top) { Hairline() }
        }
        .onAppear {
            model.reload()
            model.startKeys()
        }
        .onDisappear { model.stopKeys() }
        .onReceive(Timer.publish(every: 10, on: .main, in: .common).autoconnect()) { _ in model.reload() }
        .onChange(of: model.entries.isEmpty) { _, empty in if empty { confirmingClear = false } }
    }

    /// The filter, the search and Clear. Clear asks in the title bar itself.
    @ViewBuilder
    private var toolbar: some View {
        if confirmingClear {
            HStack(spacing: 8) {
                Text(History.clearQuestion(count: model.entries.count))
                    .font(TypeScale.callout)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                FormButton("Cancel") { confirmingClear = false }
                    .keyboardShortcut(.cancelAction)
                FormButton("Clear", role: .destructive) {
                    confirmingClear = false
                    model.clear()
                }
            }
        } else {
            HStack(spacing: 8) {
                SegmentedPicker(
                    label: "Show",
                    choices: [("All", false), ("Missed", true)],
                    selection: $model.missedOnly,
                    counts: [true: model.missedCount],
                    countTone: .orange
                )
                SearchField(text: $model.query)
                ToolbarIconButton(symbol: "trash", label: "Clear history") { confirmingClear = true }
                    .disabled(model.entries.isEmpty)
            }
        }
    }
}

/// The table's fixed columns. The request takes the rest of the width.
enum HistoryColumns {
    static let kind: CGFloat = 20
    static let time: CGFloat = 62
    /// The outcome column hugs its longest pill, within these limits.
    static let outcomeRange: ClosedRange<CGFloat> = 72...150
    static let spacing: CGFloat = 10

    /// The width of the outcome column for the pills `entries` show.
    static func outcome(for entries: [HistoryEntry]) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let widest = entries.map { TextMeasure.width($0.outcomeLabel, font, upTo: outcomeRange.upperBound) }.max() ?? 0
        // The pill's padding on both sides.
        return min(max(widest + 14, outcomeRange.lowerBound), outcomeRange.upperBound)
    }
}

/// The requests under day headings, newest first. A click or up and down selects one;
/// plain keys only move the selection, they never answer anything.
struct HistoryTable: View {
    @ObservedObject var model: HistoryModel
    @FocusState private var focused: Bool

    var body: some View {
        let visible = model.visible
        let outcomeWidth = HistoryColumns.outcome(for: visible)
        VStack(spacing: 0) {
            header(outcomeWidth: outcomeWidth)
                .padding(.horizontal, 8)
            Hairline()
            if visible.isEmpty {
                empty
            } else {
                rows(visible, outcomeWidth: outcomeWidth)
            }
        }
    }

    private func header(outcomeWidth: CGFloat) -> some View {
        HStack(spacing: HistoryColumns.spacing) {
            Color.clear.frame(width: UnseenDot.gutter + HistoryColumns.kind, height: 1)
            TableHeading("Request").frame(maxWidth: .infinity, alignment: .leading)
            TableHeading("Outcome").frame(width: outcomeWidth, alignment: .leading)
            TableHeading("Time").frame(width: HistoryColumns.time, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
    }

    private func rows(_ visible: [HistoryEntry], outcomeWidth: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(History.days(visible, now: Date()), id: \.title) { day in
                        Text(day.title)
                            .font(TypeScale.label)
                            .foregroundStyle(Palette.secondary)
                            .padding(.horizontal, 8)
                            .padding(.top, 10)
                            .padding(.bottom, 3)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(day.entries) { entry in
                            HistoryTableRow(entry: entry, unseen: model.unseen.contains(entry.id), outcomeWidth: outcomeWidth)
                                .background(TableRowBackground(selected: entry.id == model.selection, focused: focused))
                                .id(entry.id)
                                .onTapGesture {
                                    focused = true
                                    model.selection = entry.id
                                }
                                .accessibilityAddTraits(entry.id == model.selection ? [.isButton, .isSelected] : .isButton)
                                .contextMenu {
                                    if entry.stillMissed {
                                        Button("Dismiss") { model.dismissMissed(entry.id) }
                                    }
                                }
                                .accessibilityActions {
                                    if entry.stillMissed {
                                        Button("Dismiss") { model.dismissMissed(entry.id) }
                                    }
                                }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .background(AreaReader { area in model.listArea = area })
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            // Delete dismisses the selected missed request, as it deletes a message in Mail.
            .onDeleteCommand {
                if let selection = model.selection { model.dismissMissed(selection) }
            }
            .onMoveCommand { direction in
                switch direction {
                case .up: model.moveSelection(by: -1)
                case .down: model.moveSelection(by: 1)
                default: break
                }
            }
            .onChange(of: model.selection) { _, selection in
                guard let selection else { return }
                withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(selection) }
            }
            .onAppear {
                // Opened on a request further down, such as one asked for by id.
                if let selection = model.selection { proxy.scrollTo(selection) }
            }
            .onChange(of: focused) { _, isFocused in
                if isFocused { model.keysInPreview = false }
            }
            .onChange(of: model.previewClicks) {
                // A click in the inspector takes the keyboard from the table, so its
                // selection dims, as in Mail.
                focused = false
            }
        }
    }

    @ViewBuilder
    private var empty: some View {
        Group {
            if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "No matches", message: "No request, session or folder contains \u{201C}\(model.query)\u{201D}.") {
                    FormButton("Clear search") { model.query = "" }
                }
            } else if model.missedOnly {
                EmptyState(
                    symbol: "clock.badge.exclamationmark",
                    title: "No missed requests",
                    message: "Requests that run out of time while nobody answers, and secrets you chose to enter later, show here."
                )
            } else {
                EmptyState(
                    symbol: "clock",
                    title: "No requests yet",
                    message: "Permission requests, questions and notifications show here once they finish."
                )
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A row of the History table: the unseen dot, the kind, the request over its session,
/// the outcome and the time, each in its own column.
struct HistoryTableRow: View {
    let entry: HistoryEntry
    var unseen = false
    let outcomeWidth: CGFloat

    var body: some View {
        let kind = RequestKind(entry)
        HStack(spacing: HistoryColumns.spacing) {
            HStack(spacing: 0) {
                UnseenDot(unseen: unseen).inGutter
                KindTile(symbol: kind.symbol, color: kind.tile, size: HistoryColumns.kind)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(InlineMarkdown.plain(entry.summary))
                    .font(unseen ? TypeScale.headline : TypeScale.bodyMedium)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(entry.session)
                    .font(TypeScale.caption)
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help([InlineMarkdown.plain(entry.summary), entry.session, entry.cwd].compactMap { $0 }.joined(separator: "\n"))
            OutcomePill(entry: entry)
                .frame(width: outcomeWidth, alignment: .leading)
            Text(PauseState.timeOfDay(entry.ended))
                .font(TypeScale.callout)
                .monospacedDigit()
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
                .frame(width: HistoryColumns.time, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The selected request: who asked and how it ended, the request as the panel drew it
/// (with the panel's buttons while it can still be answered late), and what History
/// knows beyond the panel.
struct HistoryInspector: View {
    @ObservedObject var model: HistoryModel

    static let inset: CGFloat = 20
    /// The panel's width and the inspector's insets.
    static let width: CGFloat = RootView.width(for: nil) + 2 * inset

    var body: some View {
        if let entry = model.selected, let preview = model.preview, preview.entryID == entry.id {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(entry)
                    HistoryRequestCard(coordinator: preview.coordinator, entry: entry)
                    if case .late = preview.mode {
                        Hint(lateHint(entry))
                    }
                    if let message = model.message {
                        Notice(message.tone, message.text)
                    }
                    Hairline()
                    HistoryFacts(entry: entry, model: model)
                }
                .padding(Self.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(preview.signature)
            .background(AreaReader { area in model.previewArea = area })
        } else {
            EmptyState(
                symbol: "sidebar.right",
                title: "No request selected",
                message: "Select a request to see it as the panel showed it. One that timed out can still be answered from here."
            )
            .padding(.horizontal, 16)
            .opacity(model.visible.isEmpty ? 0 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ entry: HistoryEntry) -> some View {
        let kind = RequestKind(entry)
        return HStack(alignment: .top, spacing: 12) {
            KindTile(symbol: kind.symbol, color: kind.tile, size: 32)
            VStack(alignment: .leading, spacing: 5) {
                Text(InlineCode.attributed(entry.summary, size: 15))
                    .font(TypeScale.title)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 7) {
                    OutcomePill(entry: entry)
                    Text(kind.title)
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if entry.stillMissed {
                FormButton("Dismiss") { model.dismissMissed(entry.id) }
                    .help("Stop offering it for an answer and take it out of Missed. All keeps it. Right-click a row or press Delete to do the same.")
            }
        }
    }

    private func lateHint(_ entry: HistoryEntry) -> String {
        let keys = model.keysInPreview ? "" : " Click the request to use the panel's keys."
        let agent = entry.agent.name
        if entry.outcome == .later {
            return "\(agent) gets the secret at its next step. stew keeps it in memory only until then.\(keys)"
        }
        return entry.secret == true
            ? "It timed out, so \(agent) gets your answer at its next step. stew keeps the secret in memory only until then.\(keys)"
            : "It timed out, so \(agent) gets your answer at its next step.\(keys)"
    }
}

/// The request in the inspector: the panel's own views on the panel's surface, without
/// the header, title, outcome and status bar the inspector shows around it.
private struct HistoryRequestCard: View {
    @ObservedObject var coordinator: Coordinator
    let entry: HistoryEntry

    var body: some View {
        Group {
            if let item = coordinator.current {
                ItemCard(item: item, coordinator: coordinator, interactive: true, endedEntry: entry)
            } else {
                // Answered a moment ago: the history reloads with the late outcome.
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(Spacing.inset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.panelInInspector, true)
        .environment(\.panelTextWidth, RootView.width(for: nil) - 2 * Spacing.inset)
        .modifier(PanelBackground(glass: false))
    }
}

/// What History knows beyond the panel, as label and value rows: when it was asked and
/// ended, where from, the risk, the answers, what the agent was told, a late answer and
/// its delivery. A missed blocked call can be allowed next time.
struct HistoryFacts: View {
    let entry: HistoryEntry
    @ObservedObject var model: HistoryModel

    /// Values start at the same x as the label and value rows in the card above.
    private static let labelWidth: CGFloat = Spacing.labelColumn + Spacing.inset

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: Spacing.row) {
                row("Asked", DateText.moment(entry.received))
                row(entry.missed ? "Timed out" : "Ended", DateText.moment(entry.ended))
                if let dismissed = entry.dismissedMissed {
                    row("Dismissed", DateText.moment(dismissed))
                }
                if let folder = entry.cwd {
                    InspectorRow(label: "Folder", labelWidth: Self.labelWidth) {
                        Text(SessionResolver.abbreviate(folder, home: Paths.home))
                            .font(TypeScale.monoSmall)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(folder)
                            .textSelection(.enabled)
                    }
                }
                row("Session", entry.session)
                row("Agent", entry.agent.productName)
                if let severity = entry.severity {
                    row("Risk", [severity.label, entry.reversibility].compactMap { $0 }.joined(separator: ". "))
                }
                if let answers = entry.answers, !answers.isEmpty {
                    row("Answers", HistoryDetails.answerText(answers))
                }
                if let text = entry.text {
                    row("Answer", text)
                } else if entry.secret == true, entry.outcome == .answered {
                    row("Answer", HistoryDetails.secretEntered)
                }
                if let grant = entry.grant {
                    row("Allowed", HistoryDetails.grantText(grant))
                }
                // The agent hears about a needs item only when it waited for it, so the
                // row shows the user's note instead.
                if entry.kind == "needs" {
                    if let answer = entry.answer, !answer.isEmpty { row("Answer", answer) }
                    if let note = entry.note, !note.isEmpty { row("Note", note) }
                } else {
                    row("\(entry.agent.name) was told", HistoryDetails.toldAgent(entry))
                }
                if let late = entry.late {
                    row("Answered late", DateText.moment(late.answered))
                    if let answers = late.answers, !answers.isEmpty {
                        row("Answers", HistoryDetails.answerText(answers))
                    }
                    if let text = late.text {
                        row("Answer", text)
                    } else if entry.secret == true, late.outcome == .answered {
                        row("Answer", HistoryDetails.secretEntered)
                    }
                    if let grant = late.grant {
                        row("Allowed", HistoryDetails.grantText(grant))
                    }
                    // Empty for a late answer given on another device to a paired Mac's
                    // request: only that Mac has it.
                    if !late.message.isEmpty { row("\(entry.agent.name) is told", late.message) }
                    if let delivery = model.deliveryText(entry) {
                        row("Delivery", delivery)
                    }
                }
            }
            if entry.missed, let blocked = entry.blocked, !blocked.grantScopes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Menu("Allow next time") {
                        ForEach(blocked.grantScopes, id: \.self) { scope in
                            Section(HistoryDetails.scopeTitle(scope)) {
                                Button("For 1 hour") { model.allow(scope, .hour, for: blocked) }
                                Button("Always") { model.allow(scope, .always, for: blocked) }
                            }
                        }
                    }
                    .fixedSize()
                    Hint("In \(URL(fileURLWithPath: blocked.projectRoot).lastPathComponent), without asking.")
                }
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        InspectorRow(label: label, labelWidth: Self.labelWidth) {
            Text(value)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}
