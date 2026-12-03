import AppKit
import SwiftUI
import StewCore
import StewLink

struct RootView: View {
    @ObservedObject var coordinator: Coordinator
    /// False in snapshots, where there is no live panel to focus.
    var interactive: Bool
    /// Set when the content is taller than the screen: the panel takes this height and scrolls.
    var heightLimit: CGFloat? = nil

    var body: some View {
        Group {
            if let heightLimit {
                // Panels with long sections cap them first (see `panelHeightLimited`),
                // so this scrolls only what still does not fit, and hugs what does.
                CappedHeight(limit: heightLimit) {
                    ScrollView { content }
                        .scrollIndicators(.visible)
                }
            } else {
                content
            }
        }
        .frame(width: width)
        .environment(\.panelTextWidth, width - 32)
        .environment(\.panelHeightLimited, heightLimit != nil)
        .modifier(PanelBackground(glass: coordinator.panelLook == PanelLook.glass && PanelBackground.glassAvailable))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let item = coordinator.current {
                ItemCard(item: item, coordinator: coordinator, interactive: interactive)
                    .padding(16)
                    // The pointer resting on the card pauses its clock; see `HoverPause`.
                    .onHover { inside in if interactive { coordinator.hoverCard(inside) } }
            }
            if coordinator.items.count > 1 {
                Divider()
                WaitingList(items: Array(coordinator.items.dropFirst()), dismissAll: coordinator.keymap[.dismissAll]) {
                    coordinator.perform(.dismissAll)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            if let warning = coordinator.configError.map(Text.init(verbatim:)) ?? hotkeyWarning {
                Divider()
                Label { warning } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(.system(size: 11))
                    .foregroundStyle(Tone.orange.color)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
    }

    private var hotkeyWarning: Text? {
        coordinator.hotkeyFailures.isEmpty ? nil : Text("Taken by another app: \(coordinator.hotkeyFailures.text). Click instead, or remap in config.json.")
    }

    private var width: CGFloat { Self.width(for: coordinator.current) }

    /// The panel's width for `item`: wider for a blocked call's grants and for options
    /// with previews.
    static func width(for item: Item?) -> CGFloat {
        if item?.blocked != nil { return 560 }
        guard case .question = item?.request.prompt,
              let flow = item?.flow,
              flow.current.options.contains(where: { $0.preview != nil }) else { return 520 }
        return 720
    }
}

/// Solid by default. Glass uses the regular (not clear) Liquid Glass variant with a tint
/// of the window color, so the title, command and buttons keep their contrast over busy
/// windows in light and dark. Older macOS has no Liquid Glass and stays solid.
struct PanelBackground: ViewModifier {
    let glass: Bool

    static var glassAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// How much of the window color covers the glass: enough for text, little enough
    /// that the glass still shows.
    static let glassTint = 0.7

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if glass, #available(macOS 26, *) {
            // The glass is a layer behind the content rather than an effect on it, so the
            // text, chips and buttons keep their own colors instead of turning vibrant.
            content
                .background { Color.clear.glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(Self.glassTint)), in: shape) }
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.14)))
        } else {
            content
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.14)))
        }
    }
}

struct ItemCard: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator
    var interactive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Header(item: item, coordinator: coordinator)
            switch item.request.prompt {
            case .permission(let permission):
                PermissionBody(permission: permission, item: item, coordinator: coordinator, interactive: interactive)
            case .notify(let notify):
                NotifyBody(notify: notify, coordinator: coordinator)
            case .question:
                QuestionBody(item: item, coordinator: coordinator, interactive: interactive)
            case .needs(let needs):
                NeedsBody(needs: needs, item: item, agent: item.request.session.codingAgent, coordinator: coordinator, interactive: interactive)
            case .input(let input):
                InputBody(input: input, item: item, coordinator: coordinator, interactive: interactive)
            }
        }
    }
}

private struct KindStyle {
    let title: String
    let symbol: String
    let tint: Color

    init(_ prompt: Prompt) {
        switch prompt {
        case .permission:
            self.init(title: "Permission request", symbol: "hand.raised.fill", tint: Tone.orange.color)
        case .question:
            self.init(title: "Question", symbol: "questionmark.bubble.fill", tint: .purple)
        case .needs:
            self.init(title: "Needs you", symbol: NeedsStyle.symbol, tint: NeedsStyle.tint)
        case .input(let input):
            self.init(title: input.secret ? "Secret" : "Input", symbol: input.secret ? "key.fill" : "character.cursor.ibeam", tint: .purple)
        case .notify(let notify):
            switch notify.level {
            case .info: self.init(title: "Notification", symbol: "bell.fill", tint: Tone.blue.color)
            case .success: self.init(title: "Done", symbol: "checkmark", tint: Tone.green.color)
            case .warning: self.init(title: "Warning", symbol: "exclamationmark.triangle.fill", tint: Tone.orange.color)
            case .error: self.init(title: "Error", symbol: "xmark.octagon.fill", tint: Tone.red.color)
            }
        }
    }

    init(title: String, symbol: String, tint: Color) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
    }
}

struct Header: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator

    var body: some View {
        let style = KindStyle(item.request.prompt)
        let session = item.request.session
        // The name shares the top row with the controls; the subtitle gets its own
        // row, as wide as the panel allows, so a long path keeps most of its length.
        // The symbol centers on the two lines of text, not on the taller row the
        // controls make, so it sits level with the title and subtitle on every kind.
        HStack(alignment: .headerText, spacing: 10) {
            Image(systemName: style.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(style.tint)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(style.tint.opacity(0.15)))
                .alignmentGuide(.headerText) { $0[VerticalAlignment.center] }
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .center, spacing: 8) {
                    Text(session.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(session.displayName)
                    Spacer(minLength: 8)
                    controls
                }
                // The controls can make this row taller than the title, which centers in
                // it; the guide is the middle between the title's top and the subtitle's
                // bottom, one point of spacing below the row.
                .alignmentGuide(.headerText) { row in
                    let titleTop = (row.height - Self.titleLine) / 2
                    let subtitleBottom = row.height + 1 + Self.subtitleLine
                    return (titleTop + subtitleBottom) / 2
                }
                // The kind stays whole; only the path shrinks, from the middle, so its
                // last folders stay visible. The session id is in the tooltip.
                HStack(spacing: 0) {
                    Text(item.lateEntryID == nil || coordinator.historyPreview != nil ? style.title : "\(style.title), timed out").fixedSize()
                    if let cwd = session.cwd {
                        Text(" · ").fixedSize()
                        Text(cwd).lineLimit(1).truncationMode(.middle)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Ink.secondary)
                .help([session.cwd, session.id.map { "Session \($0)" }].compactMap { $0 }.joined(separator: "\n"))
            }
        }
    }

    private static let titleLine = lineHeight(NSFont.systemFont(ofSize: 13, weight: .semibold))
    private static let subtitleLine = lineHeight(NSFont.systemFont(ofSize: 11))

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        font.ascender - font.descender + font.leading
    }

    @ViewBuilder private var controls: some View {
        switch coordinator.historyPreview {
        case .late(let ended):
            Text(ended)
                .fixedSize()
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Ink.secondary)
        case .ended:
            EmptyView()
        case nil:
            panelControls
        }
    }

    @ViewBuilder private var panelControls: some View {
        if coordinator.items.count > 1 {
            Text("1 of \(coordinator.items.count)")
                .fixedSize()
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Ink.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .help("Older requests show first; the rest wait below")
        }
        if item.timeLimit != nil {
            TimeLimit(item: item, coordinator: coordinator)
        }
        Button { coordinator.perform(.dismiss) } label: {
            HStack(spacing: 5) {
                Keycap(shortcut: coordinator.keymap[.dismiss])
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(Ink.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .help(item.closedEntry != nil ? "Close" : item.isNeeds ? "Not now: it stays open in the menu bar" : "Dismiss without answering")
    }
}

extension VerticalAlignment {
    /// The panel header's text lines, which its kind symbol centers on.
    private enum HeaderText: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[VerticalAlignment.center] }
    }

    static let headerText = VerticalAlignment(HeaderText.self)
}

/// Time left to answer, and the "more time" button. Paused while typing a note, and
/// stopped once the user started answering the request: it then waits for them, up to
/// the caller's hard limit when it has one ("Waits up to 29:40").
struct TimeLimit: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator

    /// What happens when the clock runs out, for the clock's tooltip.
    static func runsOutText(_ request: StewRequest) -> String {
        let agent = request.session.codingAgent
        return request.agentAsksOnTimeout
            ? "When this runs out, \(agent.name) asks in its own prompt instead"
            : "When this runs out, \(agent.name) is told you did not respond in time"
    }

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if item.engaged && item.deadline == nil {
                    Text("No time limit").foregroundStyle(Ink.secondary)
                } else if coordinator.isViewing(item), let pause = item.viewing {
                    HStack(spacing: 3) {
                        Image(systemName: LinkPresentation.viewingSymbol)
                        Text(LinkPresentation.viewingOn(pause.phoneName))
                    }
                    .foregroundStyle(Ink.secondary)
                } else if let deadline = item.deadline {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = deadline.timeIntervalSince(context.date)
                        Self.reserved(item.engaged ? "Waits up to " : "") {
                            Text(item.engaged ? "Waits up to \(Self.format(remaining))" : Self.format(remaining))
                                .foregroundStyle(remaining <= 30 ? Tone.orange.color : Ink.secondary)
                        }
                    }
                } else if let remaining = item.pausedRemaining {
                    Self.reserved("Paused ") {
                        Text("Paused \(Self.format(remaining))").foregroundStyle(Ink.secondary)
                    }
                }
            }
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .fixedSize()
            .help(helpText)
            if !item.engaged {
                Button { coordinator.perform(.extend) } label: {
                    HStack(spacing: 4) {
                        Text(Self.extendLabel(coordinator.config.extendBy)).font(.system(size: 11, weight: .medium))
                        Keycap(shortcut: coordinator.keymap[.extend])
                    }
                    .foregroundStyle(Ink.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .help("More time")
            }
        }
    }

    private var helpText: String {
        guard item.engaged else { return Self.runsOutText(item.request) }
        guard item.deadline != nil else { return "You started answering, so this waits for you" }
        return "You started answering, so this waits for you, up to the longest the caller can wait"
    }

    /// The clock in the width of its widest value, its digits at the trailing edge, so
    /// going from 10:00 to 9:59 moves neither the counter beside it nor the title.
    static func reserved<Clock: View>(_ prefix: String, @ViewBuilder clock: () -> Clock) -> some View {
        ZStack(alignment: .trailing) {
            Text(prefix + "00:00").hidden()
            clock()
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    static func extendLabel(_ seconds: Double) -> String {
        seconds >= 60 ? "+\(Int(seconds / 60)) min" : "+\(Int(seconds)) s"
    }
}

struct Keycap: View {
    let shortcut: Shortcut
    var onTint = false

    var body: some View {
        ShortcutLabel(shortcut: shortcut)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .monospacedDigit()
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(onTint ? Color.white.opacity(0.22) : Color.primary.opacity(0.08)))
            .fixedSize()
    }
}

struct ActionButton: View {
    let title: String
    let shortcut: Shortcut
    var prominent = false
    var tint: Color = .accentColor
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 13, weight: prominent ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
                Keycap(shortcut: shortcut, onTint: prominent)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(prominent ? tint : Color.primary.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(Ink.secondary)
    }
}

struct CommandBox: View {
    let command: String
    /// The part the risk check found risky, marked where it sits in the command.
    var highlight: String? = nil
    /// The risk banner's color, so the mark matches it.
    var highlightTint: Color = Tone.orange.color
    /// Colors the command as shell. Off for code and for another tool's input.
    var shell = true
    /// Off inside a section that scrolls as a whole, so a long command does not scroll
    /// inside the scrolling section.
    var scrolls = true
    @State private var revealed = false
    @Environment(\.panelTextWidth) private var textWidth

    var body: some View {
        let hasSecrets = CommandText.hasSecrets(command)
        let shown = hasSecrets && !revealed ? CommandText.masked(command) : command
        VStack(alignment: .trailing, spacing: 4) {
            box(shown)
            if hasSecrets {
                Button(revealed ? "Hide secrets" : "Show secrets") { revealed.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.secondary)
            }
        }
    }

    /// The command as one text, or split around the diffs in it: a Codex patch or a
    /// unified diff shows as a diff, the rest as text.
    private func box(_ command: String) -> some View {
        let content = CodeLines(segments: DiffText.segments(command), styled: styled(command), wraps: true)
            .padding(.vertical, 8)
        return Group {
            // Monospaced glyphs are 0.6 of the font size; the box has 10 pt padding each side.
            if scrolls && LongText.estimatedLines(command, perLine: Int((textWidth - 20) / 7.2)) > 12 {
                // Diff rows and blank lines that take no row can leave less than the
                // estimate: the box then hugs its content rather than leaving a gap.
                CappedHeight(limit: 220) { ScrollView { content } }
            } else {
                content.fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(Surface.commandBoxAlpha)))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The command with its shell syntax colored, and every place the risky part
    /// appears marked under those colors. With secrets hidden the risky part may not
    /// match; then nothing is marked.
    private func styled(_ command: String) -> AttributedString {
        var attributed = AttributedString(command)
        if shell {
            for token in ShellSyntax.tokens(in: command) {
                guard let range = Range(token.range, in: attributed) else { continue }
                switch token.kind {
                case .command:
                    attributed[range].font = .system(size: 12, weight: .semibold, design: .monospaced)
                case .operator, .comment:
                    attributed[range].foregroundColor = Ink.secondary
                default:
                    if let tone = token.kind.tone { attributed[range].foregroundColor = tone.color }
                }
            }
        }
        guard let highlight, !highlight.isEmpty else { return attributed }
        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
              let range = attributed[searchStart...].range(of: highlight) {
            attributed[range].backgroundColor = highlightTint.opacity(Surface.riskMarkAlpha)
            searchStart = range.upperBound
        }
        return attributed
    }
}

/// Its content's height, up to `limit`: taller content scrolls in that height.
struct CappedHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let natural = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? natural.width, height: min(natural.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// A section that grows with its content. In a panel taller than the screen it grows
/// up to `limit`, then scrolls in that height, as LongText does, so a long list keeps
/// the panel's buttons on screen.
struct CappedScroll<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder var content: Content
    /// The content is taller than `limit`: it moves aside for the scroller.
    @State private var scrolls = false
    @Environment(\.panelHeightLimited) private var heightLimited

    var body: some View {
        if heightLimited {
            capped
        } else {
            content
        }
    }

    private var capped: some View {
        CappedHeight(limit: limit) {
            ScrollView {
                content
                    .padding(.trailing, scrolls ? 12 : 0)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                    })
            }
            .scrollIndicators(.visible)
        }
        .onPreferenceChange(ContentHeightKey.self) { height in scrolls = height > limit }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A command or code block's lines: text, and diffs drawn as a diff, one row per line,
/// removed lines tinted red, added lines green, and each file as a heading in place of
/// the patch's own markers. Rows reach the box's edges; the box adds the vertical
/// padding.
struct CodeLines: View {
    let segments: [CodeSegment]
    /// The whole text with its colors, which each text segment takes its slice of.
    let styled: AttributedString
    /// Long lines wrap in the command box; a question's preview keeps them whole.
    let wraps: Bool
    var size: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shownSegments.enumerated()), id: \.offset) { index, segment in
                switch segment {
                case .text(let text):
                    Text(slice(text))
                        .font(.system(size: size, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: !wraps, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                case .diff(let lines):
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { lineIndex, line in
                            row(line, first: index == 0 && lineIndex == 0)
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }

    /// Blank lines between a diff and the text around it take no row.
    private var shownSegments: [CodeSegment] {
        let kept = segments.filter { segment in
            guard case .text(let text) = segment else { return true }
            return !text.allSatisfy(\.isWhitespace)
        }
        return kept.isEmpty ? segments : kept
    }

    private func slice(_ text: Substring) -> AttributedString {
        guard let range = Range(text.startIndex..<text.endIndex, in: styled) else { return AttributedString(text) }
        return AttributedString(styled[range])
    }

    @ViewBuilder private func row(_ line: PatchLine, first: Bool) -> some View {
        switch line {
        case .file(let verb, let path):
            HStack(spacing: 6) {
                Text(verb).foregroundStyle(Ink.secondary)
                Text(path).fontWeight(.semibold)
            }
            .font(.system(size: size - 1))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, first ? 0 : 8)
            .padding(.bottom, 3)
        case .hunk(let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(" ").frame(width: 8, alignment: .leading)
                Text(text).fixedSize(horizontal: !wraps, vertical: true)
            }
            .font(.system(size: size, design: .monospaced))
            .foregroundStyle(Ink.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 1)
        case .removed(let text), .added(let text), .context(let text):
            let tone: Color? = switch line {
            case .removed: Tone.red.color
            case .added: Tone.green.color
            default: nil
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(line.marker)
                    .foregroundStyle(tone ?? Ink.secondary)
                    .frame(width: 8, alignment: .leading)
                Text(text)
                    .fixedSize(horizontal: !wraps, vertical: true)
            }
            .font(.system(size: size, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 1)
            .background(tone.map { $0.opacity(0.14) } ?? .clear)
        }
    }
}

struct RiskBanner: View {
    let state: RiskState
    /// stew's own check of a blocked call is still running.
    var explaining = false
    /// The command the risky part comes from.
    var command: String? = nil
    /// The agent that retries an approved blocked call.
    var agent: CodingAgent = .claudeCode
    /// The running check uses stew's default rules, so the banner must not name the
    /// user's auto mode rules.
    var checkUsesDefaultRules = false

    var body: some View {
        switch state {
        case .off:
            EmptyView()
        case .checking:
            banner(tint: Ink.secondary, symbol: nil, title: RiskWording.checking(defaultRules: checkUsesDefaultRules), detail: nil)
        case .failed(let reason):
            banner(tint: Ink.secondary, symbol: "questionmark.diamond", title: "Risk check unavailable", detail: reason)
        case .blocked(let blocked):
            let look = RiskBannerLook.blocked(explanation: blocked.explanation, hardDeny: blocked.hardDeny, explaining: explaining)
            let retry = blocked.hardDeny
                ? "This rule blocks even when you ask. Approving lets \(agent.name) retry this exact call once."
                : "Approving lets \(agent.name) retry this exact call once."
            let title = "Auto mode blocked this"
            if let explanation = blocked.explanation {
                banner(
                    look: look, title: title, category: blocked.category, detail: explanation.summary, severity: explanation.severity,
                    reversibility: explanation.reversibilityLine, riskyPart: RiskCheck.partToPoint(explanation.riskyPart, in: command), footnote: retry
                )
            } else {
                banner(look: look, title: title, category: blocked.category, detail: retry, footnote: explaining ? "Checking what in this call is risky…" : nil)
            }
        case .done(let assessment):
            let look = RiskBannerLook.checked(assessment)
            let base = RiskWording.verdict(assessment.verdict, defaultRules: assessment.usesDefaultRules)
            banner(look: look, title: base, category: assessment.ruleName, detail: assessment.summary, severity: assessment.severity, reversibility: assessment.reversibilityLine, riskyPart: RiskCheck.partToPoint(assessment.riskyPart, in: command))
        }
    }

    private func banner(look: RiskBannerLook, title: String, category: String? = nil, detail: String?, severity: Severity? = nil, reversibility: String? = nil, riskyPart: String? = nil, footnote: String? = nil) -> some View {
        banner(tint: look.tint.color, symbol: look.mark.symbol, title: title, category: category, detail: detail, severity: severity, reversibility: reversibility, riskyPart: riskyPart, footnote: footnote)
    }

    /// The verdict and the severity share the top row, the severity at the banner's
    /// trailing edge; the rule or category that decided it gets its own line, so a long
    /// name never wraps beside the severity.
    private func banner(tint: Color, symbol: String?, title: String, category: String? = nil, detail: String?, severity: Severity? = nil, reversibility: String? = nil, riskyPart: String? = nil, footnote: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .foregroundStyle(tint)
            .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                    if let severity { SeverityPill(severity: severity) }
                }
                if let category, !category.isEmpty {
                    Text(category)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(2)
                        .padding(.bottom, 2)
                }
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(5)
                }
                if let riskyPart {
                    Text(riskyPart)
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(tint.opacity(0.18)))
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(3)
                        .padding(.vertical, 2)
                }
                if let reversibility {
                    Text(reversibility)
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(2)
                }
                if let footnote {
                    Text(footnote)
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.12)))
    }
}

struct ReplyEditor: View {
    @ObservedObject var coordinator: Coordinator
    let placeholder: String
    let hint: Text
    var interactive: Bool
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $coordinator.draft)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .onKeyPress(.escape) {
                        coordinator.setTextMode(false)
                        return .handled
                    }
                if coordinator.draft.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 64)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor.opacity(0.6)))
            hint
                .font(.system(size: 11))
                .foregroundStyle(Ink.secondary)
        }
        .onAppear { if interactive { focused = true } }
    }
}

struct PermissionBody: View {
    let permission: PermissionRequest
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator
    var interactive: Bool

    var body: some View {
        let keymap = coordinator.keymap
        let agent = item.request.session.codingAgent
        let strongApprove = coordinator.needsStrongApprove(item)
        let approveShortcut = strongApprove ? keymap[.approve].adding(keymap.hardDenyExtra) : keymap[.approve]
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel(text: "\(agent.name) wants to")
                Text(permission.action)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(permission.action)
            }
            RiskBanner(
                state: item.risk, explaining: item.explaining, command: permission.command, agent: agent,
                checkUsesDefaultRules: item.checkUsesDefaultRules
            )
            if let command = permission.command, !command.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(text: permission.commandLabel)
                    CommandBox(
                        command: command, highlight: RiskCheck.partToPoint(item.risk.riskyPart, in: command),
                        highlightTint: item.risk.look(explaining: item.explaining)?.tint.color ?? Tone.orange.color,
                        shell: permission.commandIsShell
                    )
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel(text: item.blocked == nil ? "Why" : "\(agent.name)'s last message")
                LongText(text: permission.reason, maxLines: 6)
            }
            if coordinator.textMode {
                ReplyEditor(
                    coordinator: coordinator,
                    placeholder: "Note for \(agent.name), sent with your answer",
                    hint: Text("\(approveShortcut.text) approves with this note. Esc leaves the field, then \(keymap[.deny].text) denies with it."),
                    interactive: interactive
                )
            }
            if coordinator.grantMode, let blocked = item.blocked {
                GrantPicker(blocked: blocked, coordinator: coordinator)
            } else if coordinator.showsButtons {
            HStack(spacing: 8) {
                ActionButton(title: "Deny", shortcut: keymap[.deny]) { coordinator.perform(.deny) }
                ActionButton(title: "Note", shortcut: keymap[.other]) { coordinator.perform(.other) }
                if let blocked = item.blocked, !blocked.grantScopes.isEmpty {
                    ActionButton(title: "Allow more…", shortcut: keymap[.grant]) { coordinator.perform(.grant) }
                }
                Spacer()
                ActionButton(
                    title: strongApprove ? "Approve anyway" : "Approve",
                    shortcut: approveShortcut,
                    prominent: true,
                    tint: strongApprove ? Tone.red.color : .accentColor
                ) { coordinator.perform(.approve) }
            }
            }
        }
    }
}

/// "Allow more…": pick what to allow without asking, then for an hour or for good.
struct GrantPicker: View {
    let blocked: BlockedCall
    @ObservedObject var coordinator: Coordinator

    var body: some View {
        let keymap = coordinator.keymap
        let scopes = blocked.grantScopes
        let selected = scopes.indices.contains(coordinator.grantSelection) ? scopes[coordinator.grantSelection] : scopes.first
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    SectionLabel(text: "Allow without asking")
                    Text("In \(URL(fileURLWithPath: blocked.projectRoot).lastPathComponent). This call runs too.")
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.secondary)
                }
                Spacer()
                Button("Manage approvals…") { coordinator.openApprovals() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.secondary)
            }
            VStack(spacing: 6) {
                ForEach(Array(scopes.enumerated()), id: \.offset) { index, scope in
                    ScopeRow(scope: scope, shortcut: keymap.options[index], selected: index == coordinator.grantSelection) {
                        coordinator.choose(option: index)
                    }
                }
            }
            if let selected {
                Text(alwaysHint(selected))
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                ActionButton(title: "Back", shortcut: keymap[.grant]) { coordinator.perform(.grant) }
                Spacer()
                ActionButton(title: "Always", shortcut: keymap[.approve].adding(keymap.hardDenyExtra)) { coordinator.perform(.grantAlways) }
                ActionButton(title: "For 1 hour", shortcut: keymap[.approve], prominent: true) { coordinator.perform(.approve) }
            }
        }
    }

    private func alwaysHint(_ scope: GrantChoice.Scope) -> String {
        switch scope.kind {
        case .exact, .pattern:
            return "Always adds the selected rule to this project's .claude/settings.local.json. An hour keeps it in stew."
        case .category:
            return "Kept in stew for this project. Revoke it under Manage approvals."
        }
    }
}

struct ScopeRow: View {
    let scope: GrantChoice.Scope
    let shortcut: Shortcut
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Keycap(shortcut: shortcut)
                    .frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    switch scope.kind {
                    case .exact, .pattern:
                        Text(scope.value)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(scope.kind == .exact ? "This command" : "Commands that start like this")
                            .font(.system(size: 12))
                            .foregroundStyle(Ink.secondary)
                    case .category:
                        Text(scope.value).font(.system(size: 13, weight: .medium))
                        Text("Anything auto mode blocks as this, any tool")
                            .font(.system(size: 12))
                            .foregroundStyle(Ink.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct NotifyBody: View {
    let notify: NotifyRequest
    @ObservedObject var coordinator: Coordinator

    private var approveTitle: String {
        switch notify.action {
        case .openHistory: "Open history"
        case .installUpdate: "Install now"
        case nil: "OK"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(notify.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(notify.title)
                if let body = notify.body, !body.isEmpty {
                    LongText(text: body, secondary: true, maxLines: 10)
                }
            }
            HStack(spacing: 8) {
                if let link = notify.link, let url = URL(string: link.url) {
                    Link(link.title, destination: url)
                        .font(.system(size: 13, weight: .medium))
                        .help(link.url)
                }
                Spacer()
                if coordinator.showsButtons {
                    if notify.action == .installUpdate {
                        ActionButton(title: "Later", shortcut: coordinator.keymap[.dismiss]) {
                            coordinator.perform(.dismiss)
                        }
                    }
                    ActionButton(title: approveTitle, shortcut: coordinator.keymap[.approve], prominent: true) {
                        coordinator.perform(.approve)
                    }
                }
            }
        }
    }
}

struct QuestionBody: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator
    var interactive: Bool

    var body: some View {
        if let flow = item.flow {
            let question = flow.current
            let keymap = coordinator.keymap
            let hasPreview = question.options.contains { $0.preview != nil }
            VStack(alignment: .leading, spacing: 12) {
                if flow.questions.count > 1 {
                    QuestionTabs(flow: flow) { coordinator.goToQuestion($0) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    LongText(text: question.question, size: 15, weight: .semibold, maxLines: 5)
                    if question.multiSelect, coordinator.showsButtons {
                        Text("Choose any, then \(keymap[.submit].text) to confirm.")
                            .font(.system(size: 11))
                            .foregroundStyle(Ink.secondary)
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 6) {
                        ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                            OptionRow(
                                option: option,
                                shortcut: keymap.options[index],
                                selected: flow.selections[flow.index].contains(index),
                                multiSelect: question.multiSelect
                            ) {
                                coordinator.choose(option: index)
                            }
                            .onHover { inside in
                                if inside { item.hoveredOption = index } else if item.hoveredOption == index { item.hoveredOption = nil }
                            }
                        }
                        if coordinator.showsButtons || !(flow.otherText[flow.index] ?? "").isEmpty {
                            OtherRow(shortcut: keymap[.other], text: flow.otherText[flow.index], active: coordinator.textMode) {
                                coordinator.perform(.other)
                            }
                        }
                    }
                    .frame(width: hasPreview ? 300 : nil)
                    if hasPreview {
                        PreviewBox(content: previewContent(flow))
                    }
                }
                if coordinator.textMode {
                    ReplyEditor(
                        coordinator: coordinator,
                        placeholder: "Type your answer",
                        hint: Text("\(keymap[.submit].text) sends. Esc leaves the field."),
                        interactive: interactive
                    )
                }
                if let notice = item.questionNotice {
                    Notice(.error, notice)
                }
                if flow.questions.count > 1 || question.multiSelect || coordinator.textMode {
                    HStack(spacing: 8) {
                        if flow.questions.count > 1 {
                            ActionButton(title: "Back", shortcut: keymap[.previous]) { coordinator.perform(.previous) }
                            ActionButton(title: "Next", shortcut: keymap[.next]) { coordinator.perform(.next) }
                        }
                        Spacer()
                        if (question.multiSelect || coordinator.textMode) && coordinator.showsButtons {
                            ActionButton(title: flow.isLast ? "Submit" : "Confirm", shortcut: keymap[.submit], prominent: true) {
                                coordinator.perform(.submit)
                            }
                        }
                    }
                }
            }
        }
    }

    private func previewContent(_ flow: QuestionFlow) -> PreviewBox.Content {
        let options = flow.current.options
        let index = item.hoveredOption ?? flow.selections[flow.index].sorted().first ?? options.firstIndex { $0.preview != nil } ?? 0
        guard options.indices.contains(index) else { return .preview("") }
        let option = options[index]
        if let preview = option.preview { return .preview(preview) }
        return .option(label: option.label, description: option.description)
    }
}

struct QuestionTabs: View {
    let flow: QuestionFlow
    let select: (Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(flow.questions.enumerated()), id: \.offset) { index, question in
                Button { select(index) } label: {
                    HStack(spacing: 4) {
                        if flow.isAnswered(index) {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                        }
                        Text(question.header.isEmpty ? "Q\(index + 1)" : question.header)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 100)
                            .help(question.header)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(index == flow.index ? Color.white : Color.primary)
                    .background(Capsule().fill(index == flow.index ? Color.accentColor : Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct OptionRow: View {
    let option: QuestionOption
    let shortcut: Shortcut
    let selected: Bool
    let multiSelect: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Keycap(shortcut: shortcut)
                    .frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(option.label)
                    if !option.description.isEmpty {
                        Text(option.description)
                            .font(.system(size: 12))
                            .foregroundStyle(Ink.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(option.description)
                    }
                }
                Spacer(minLength: 0)
                if multiSelect {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? Color.accentColor : Ink.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct OtherRow: View {
    let shortcut: Shortcut
    let text: String?
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Keycap(shortcut: shortcut)
                    .frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Other…").font(.system(size: 13, weight: .medium))
                    if let text, !text.isEmpty {
                        Text(text).font(.system(size: 12)).foregroundStyle(Ink.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active || !(text ?? "").isEmpty ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Previews are mockups: lines never wrap, and the box scrolls both ways when they
/// are wider or longer than it.
struct PreviewBox: View {
    /// What the box shows: an option's preview, monospaced and unwrapped, or for an
    /// option without one, its label and whole description, which its card cuts short.
    enum Content: Equatable {
        case preview(String)
        case option(label: String, description: String)
    }

    let content: Content

    var body: some View {
        // At least as large as the box, so short text sits at the top left; longer text
        // makes it larger and scrolls from its first character. With maxWidth: .infinity
        // instead, a line wider than the box was centered in it, cutting off both ends.
        GeometryReader { viewport in
            ScrollView(axes) {
                text(minWidth: viewport.size.width)
                    .frame(minWidth: viewport.size.width, minHeight: viewport.size.height, alignment: .topLeading)
            }
            .scrollIndicators(.visible)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
    }

    private var axes: Axis.Set {
        if case .preview = content { return [.vertical, .horizontal] }
        return .vertical
    }

    /// A preview with a diff in it draws the diff as the command box does, its rows as
    /// wide as the widest line and at least as wide as the box.
    @ViewBuilder
    private func text(minWidth: CGFloat) -> some View {
        switch content {
        case .preview(let preview):
            let segments = DiffText.segments(preview)
            if segments.contains(where: { if case .diff = $0 { true } else { false } }) {
                CodeLines(segments: segments, styled: AttributedString(preview), wraps: false, size: 11.5)
                    .padding(.vertical, 8)
                    .frame(minWidth: minWidth, alignment: .leading)
                    .fixedSize()
            } else {
                Text(preview)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(10)
            }
        case .option(let label, let description):
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: 12, weight: .semibold))
                if !description.isEmpty {
                    Text(description).font(.system(size: 12)).foregroundStyle(Ink.secondary)
                }
                Text("No preview for this option.").font(.system(size: 11)).foregroundStyle(Ink.secondary).padding(.top, 4)
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(10)
        }
    }

    private var height: CGFloat {
        guard case .preview(let preview) = content else { return 120 }
        let lines = preview.split(separator: "\n", omittingEmptySubsequences: false).count
        return min(max(CGFloat(lines) * 15 + 20, 120), 280)
    }
}

private struct PanelTextWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 488
}

private struct PanelHeightLimitedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The panel at its natural height would be taller than the screen: sections that
    /// can grow long cap their height and scroll, so the buttons stay on screen.
    var panelHeightLimited: Bool {
        get { self[PanelHeightLimitedKey.self] }
        set { self[PanelHeightLimitedKey.self] = newValue }
    }

    /// Width available to text in the panel, used to estimate line counts.
    var panelTextWidth: CGFloat {
        get { self[PanelTextWidthKey.self] }
        set { self[PanelTextWidthKey.self] = newValue }
    }
}

/// Body text that grows up to `maxLines`, then scrolls in a box of that height.
struct LongText: View {
    let text: String
    var size: CGFloat = 13
    var weight: Font.Weight = .regular
    var secondary = false
    var maxLines = 6
    @Environment(\.panelTextWidth) private var textWidth

    /// Average glyph width relative to the font size, for the system font.
    private var charactersPerLine: Int {
        Int(textWidth / (size * (weight == .regular ? 0.5 : 0.54)))
    }

    var body: some View {
        let label = Text(text)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(secondary ? Ink.secondary : Color.primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        if Self.estimatedLines(text, perLine: charactersPerLine) > maxLines {
            ScrollView { label.padding(.trailing, 12).padding(.bottom, 10) }
                .scrollIndicators(.visible)
                .frame(height: (CGFloat(maxLines) * size * 1.3).rounded())
                // The fade at the bottom shows there is more to scroll.
                .mask(VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 16)
                })
        } else {
            label.fixedSize(horizontal: false, vertical: true)
        }
    }

    static func estimatedLines(_ text: String, perLine: Int) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { total, line in total + max(1, Int((Double(line.count) / Double(perLine)).rounded(.up))) }
    }
}

struct WaitingList: View {
    let items: [Item]
    let dismissAll: Shortcut
    let dismissAllAction: () -> Void

    init(items: [Item], dismissAll: Shortcut, action: @escaping () -> Void) {
        self.items = items
        self.dismissAll = dismissAll
        dismissAllAction = action
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                SectionLabel(text: "\(items.count) more waiting")
                Spacer()
                Button(action: dismissAllAction) {
                    HStack(spacing: 5) {
                        Text("Dismiss all").font(.system(size: 11))
                        Keycap(shortcut: dismissAll)
                    }
                    .foregroundStyle(Ink.secondary)
                }
                .buttonStyle(.plain)
            }
            ForEach(items.prefix(3)) { item in
                let style = KindStyle(item.request.prompt)
                HStack(spacing: 6) {
                    Image(systemName: style.symbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(style.tint)
                        .frame(width: 14)
                    Text(item.request.session.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    Text(summary(item.request.prompt))
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            if items.count > 3 {
                Text("and \(items.count - 3) more")
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.secondary)
            }
        }
    }

    private func summary(_ prompt: Prompt) -> String {
        switch prompt {
        case .permission(let permission): permission.action
        case .notify(let notify): notify.title
        case .question(let set): set.questions.first?.question ?? ""
        case .needs(let needs): needs.title
        case .input(let input): input.question
        }
    }
}
