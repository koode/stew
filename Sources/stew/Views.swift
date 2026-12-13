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
        .environment(\.panelTextWidth, width - 2 * Spacing.inset)
        .environment(\.panelHeightLimited, heightLimit != nil)
        .modifier(PanelBackground(glass: coordinator.panelLook == PanelLook.glass && PanelBackground.glassAvailable))
        .modifier(AlwaysActive())
        .tint(Palette.paprika)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let item = coordinator.current {
                ItemCard(item: item, coordinator: coordinator, interactive: interactive)
                    // The pointer resting on the card pauses its clock; see `HoverPause`.
                    .onHover { inside in if interactive { coordinator.hoverCard(inside) } }
            }
            if coordinator.items.count > 1 {
                Hairline()
                WaitingList(items: Array(coordinator.items.dropFirst()), dismissAll: coordinator.keymap[.dismissAll]) {
                    coordinator.perform(.dismissAll)
                }
                .padding(.horizontal, Spacing.inset)
                .padding(.vertical, 10)
            }
            if let warning = coordinator.configError.map(Text.init(verbatim:)) ?? hotkeyWarning {
                Hairline()
                Label { warning } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(TypeScale.caption)
                    .foregroundStyle(Tone.orange.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Spacing.inset)
                    .padding(.vertical, 8)
            }
        }
    }

    private var hotkeyWarning: Text? {
        coordinator.hotkeyFailures.isEmpty ? nil : Text("Taken by another app: \(coordinator.hotkeyFailures.text). Click instead, or remap in config.json.")
    }

    private var width: CGFloat { Self.width(for: coordinator.current) }

    /// The panel's width for `item`: wider for a blocked call's grants and for options
    /// with previews or images. A preview sits under the answers, so it needs room for a
    /// line of code, not a second column.
    static func width(for item: Item?) -> CGFloat {
        if item?.blocked != nil { return 560 }
        guard let item, case .question = item.request.prompt, let flow = item.flow,
              flow.current.options.contains(where: { $0.preview != nil }) || item.request.hasOptionImages(question: flow.index) else { return 520 }
        return 560
    }
}

/// The panel takes the keyboard only while the person types in it, so being the key
/// window says nothing about whether they use it. It has no unfocused look: its controls
/// always draw as in the front window.
struct AlwaysActive: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.environment(\.appearsActive, true)
        } else {
            content.environment(\.controlActiveState, .key)
        }
    }
}

/// Solid by default. Glass uses the regular (not clear) Liquid Glass variant with a tint
/// of the panel color, so the title, command and buttons keep their contrast over busy
/// windows in light and dark. Older macOS has no Liquid Glass and stays solid.
struct PanelBackground: ViewModifier {
    let glass: Bool

    static var glassAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// How much of the panel color covers the glass: enough for text, little enough
    /// that the glass still shows.
    static let glassTint = 0.7

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        if glass, #available(macOS 26, *) {
            // The glass is a layer behind the content rather than an effect on it, so the
            // text, chips and buttons keep their own colors instead of turning vibrant.
            content
                .background { Color.clear.glassEffect(.regular.tint(Palette.panel.opacity(Self.glassTint)), in: shape) }
                .clipShape(shape)
                .overlay(shape.strokeBorder(Palette.strongHairline, lineWidth: 0.5))
        } else {
            content
                .background(Palette.panel)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Palette.strongHairline, lineWidth: 0.5))
        }
    }
}

/// One request in the panel: a header with who asks, the large risk header for a
/// blocked or risky call, the request with its actions, and a status bar with the clock
/// and where it comes from.
struct ItemCard: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator
    var interactive: Bool
    /// In History, an ended request shows how it ended where its buttons were.
    var endedEntry: HistoryEntry? = nil
    @Environment(\.panelInInspector) private var inInspector

    var body: some View {
        let risk = RiskDisplay.header(for: item, recorded: endedEntry?.severity)
        VStack(alignment: .leading, spacing: 0) {
            if !inInspector {
                PanelHeader(item: item, coordinator: coordinator, risk: risk)
                Hairline()
            }
            if let risk {
                RiskHeader(word: risk.word, severity: risk.severity, tint: risk.look.tint, busy: risk.look.mark == .spinner) {
                    if coordinator.historyPreview == nil, item.timeLimit != nil {
                        LargeClock(item: item, coordinator: coordinator, tint: risk.look.tint)
                    }
                }
            }
            VStack(alignment: .leading, spacing: Spacing.block) {
                kindBody(risk: risk)
                if let endedEntry, !coordinator.showsButtons, !inInspector {
                    OutcomeBanner(entry: endedEntry)
                }
            }
            .padding(.horizontal, Spacing.inset)
            .padding(.top, 14)
            .padding(.bottom, 14)
            // stew's own notices have no folder, no agent and no clock: nothing for a
            // status bar to say.
            if !inInspector, item.source != .stew || item.request.session.cwd != nil || item.timeLimit != nil {
                statusBar(risk: risk)
            }
        }
    }

    private func statusBar(risk: RiskDisplay?) -> some View {
        VStack(spacing: 0) {
            Hairline()
            // stew's own requests come from no agent, so they name none; a sudo request names
            // one only when an agent runs above sudo.
            StatusBar(folder: item.request.session.cwd, agent: statusAgent) {
                if coordinator.historyPreview == nil {
                    if item.timeLimit != nil, risk == nil {
                        CompactClock(item: item, coordinator: coordinator)
                    } else if item.isNeeds, item.closedEntry == nil {
                        Text("Waits until you answer")
                            .font(TypeScale.caption)
                            .foregroundStyle(Palette.secondary)
                    }
                }
            }
        }
    }

    private var statusAgent: String? {
        if item.source == .stew { return nil }
        if item.isSudo { return item.request.session.agent?.productName }
        return item.request.session.codingAgent.productName
    }

    @ViewBuilder private func kindBody(risk: RiskDisplay?) -> some View {
        switch item.request.prompt {
        case .permission(let permission):
            PermissionBody(permission: permission, item: item, coordinator: coordinator, interactive: interactive, risk: risk)
        case .notify(let notify):
            NotifyBody(notify: notify, item: item, coordinator: coordinator)
        case .question:
            QuestionBody(item: item, coordinator: coordinator, interactive: interactive)
        case .needs(let needs):
            NeedsBody(needs: needs, item: item, agent: item.request.session.codingAgent, coordinator: coordinator, interactive: interactive)
        case .input(let input):
            InputBody(input: input, item: item, coordinator: coordinator, interactive: interactive)
        case .sudo:
            if let (challenge, _) = item.sudoChallenge {
                PermissionBody(
                    permission: challenge.asPermission, item: item, coordinator: coordinator, interactive: interactive, risk: risk, sudo: challenge
                )
            }
        }
    }
}

/// What a request is: its name in the header, its symbol and its tile's color.
struct RequestKind {
    let title: String
    let symbol: String
    let tile: TileColor

    init(_ prompt: Prompt, risk: RiskDisplay? = nil) {
        switch prompt {
        case .permission(let permission):
            if permission.blocked != nil {
                self.init(title: "Auto mode blocked this", symbol: "exclamationmark.shield.fill", tile: .risk(risk?.look.tint ?? .orange))
            } else {
                self.init(title: "Permission request", symbol: "hand.raised.fill", tile: .paprika)
            }
        case .question:
            self.init(title: "Question", symbol: "questionmark.bubble.fill", tile: .violet)
        case .needs:
            self = .needs
        case .input(let input):
            self.init(title: input.secret ? "Secret" : "Input", symbol: input.secret ? "key.fill" : "character.cursor.ibeam", tile: .blue)
        case .sudo:
            self.init(title: "sudo request", symbol: "lock.fill", tile: risk.map { .risk($0.look.tint) } ?? .paprika)
        case .notify(let notify):
            switch notify.level {
            case .info: self.init(title: "Notification", symbol: "bell.fill", tile: .graphite)
            case .success: self.init(title: "Done", symbol: "checkmark", tile: .green)
            case .warning: self.init(title: "Warning", symbol: "exclamationmark.triangle.fill", tile: .orange)
            case .error: self.init(title: "Error", symbol: "xmark.octagon.fill", tile: .red)
            }
        }
    }

    init(title: String, symbol: String, tile: TileColor) {
        self.title = title
        self.symbol = symbol
        self.tile = tile
    }

    /// A finished request's kind, as the panel showed it: a blocked call takes the color
    /// of its risk. History and the popover's missed requests use it.
    init(_ entry: HistoryEntry) {
        let kind = RequestKind(entry.previewRequest.prompt)
        if entry.blocked != nil, let severity = entry.severity {
            self.init(title: kind.title, symbol: kind.symbol, tile: .risk(severity.tint))
        } else {
            self = kind
        }
    }

    /// Something only the person can do, in the panel, the popover and setup.
    static let needs = RequestKind(title: "Needs you", symbol: "hand.tap.fill", tile: .teal)
}

/// The panel's header: the kind's tile, the kind and the session, then the queue
/// counter and the close key.
struct PanelHeader: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator
    var risk: RiskDisplay?

    var body: some View {
        let kind = RequestKind(item.request.prompt, risk: risk)
        let session = item.request.session
        HStack(spacing: 10) {
            KindTile(symbol: kind.symbol, color: kind.tile)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.lateEntryID == nil || coordinator.historyPreview != nil ? NotifyRepeats.kindTitle(kind.title, count: item.repeats) : "\(kind.title), timed out")
                    .font(TypeScale.label)
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                Text(session.displayName)
                    .font(TypeScale.headline)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help([session.displayName, session.cwd, session.id.map { "Session \($0)" }].compactMap { $0 }.joined(separator: "\n"))
            Spacer(minLength: 12)
            controls
        }
        .padding(.horizontal, 14)
        .frame(height: Spacing.headerHeight)
        .background(Palette.bar)
    }

    @ViewBuilder private var controls: some View {
        switch coordinator.historyPreview {
        case .late(let ended):
            Text(ended)
                .fixedSize()
                .font(TypeScale.captionMedium)
                .monospacedDigit()
                .foregroundStyle(Palette.secondary)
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
                .font(TypeScale.captionMedium)
                .monospacedDigit()
                .foregroundStyle(Palette.secondary)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous).fill(Palette.hover))
                .help("Older requests show first; the rest wait below")
        }
        Button { coordinator.perform(.dismiss) } label: {
            HStack(spacing: 5) {
                Keycap(shortcut: coordinator.keymap[.dismiss])
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(Palette.secondary)
            .padding(.leading, 4)
            .padding(.trailing, 7)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous).fill(Palette.hover))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.closedEntry != nil ? "Close" : item.isNeeds ? "Not now: it stays open in the menu bar" : "Dismiss without answering")
    }
}

/// The clock's state at one moment: running, paused while a note is typed, waiting for
/// the user once they started answering, or shown on their iPhone.
enum ClockState {
    case running(remaining: TimeInterval, fraction: Double)
    case paused(remaining: TimeInterval, fraction: Double)
    case waitsUpTo(remaining: TimeInterval)
    case noLimit
    case viewing(phone: String)
    case none

    @MainActor
    init(item: Item, coordinator: Coordinator, now: Date) {
        // Every second the clock was given: its limit and each More time.
        let total = max(1, item.grantedSeconds > 0 ? item.grantedSeconds : item.timeLimit ?? 60)
        if item.engaged && item.deadline == nil {
            self = .noLimit
        } else if coordinator.isViewing(item), let pause = item.viewing {
            self = .viewing(phone: pause.phoneName)
        } else if let deadline = item.deadline {
            let remaining = deadline.timeIntervalSince(now)
            self = item.engaged ? .waitsUpTo(remaining: remaining) : .running(remaining: remaining, fraction: remaining / total)
        } else if let remaining = item.pausedRemaining {
            self = .paused(remaining: remaining, fraction: remaining / total)
        } else {
            self = .none
        }
    }

    /// The last seconds, when the clock turns orange.
    var urgent: Bool {
        if case .running(let remaining, _) = self { return remaining <= TimeLimit.urgentSeconds }
        return false
    }
}

/// Helpers for the clock in the status bar and in the risk header.
enum TimeLimit {
    /// The clock turns orange for the last this many seconds.
    static let urgentSeconds: TimeInterval = 30

    /// What happens when the clock runs out, for the clock's tooltip.
    static func runsOutText(_ request: StewRequest) -> String {
        if case .sudo = request.prompt { return "When this runs out, sudo asks the way it did before stew" }
        let agent = request.session.codingAgent
        return request.agentAsksOnTimeout
            ? "When this runs out, \(agent.name) asks in its own prompt instead"
            : "When this runs out, \(agent.name) is told you did not respond in time"
    }

    @MainActor
    static func helpText(_ item: Item) -> String {
        guard item.engaged else { return runsOutText(item.request) }
        guard item.deadline != nil else { return "You started answering, so this waits for you" }
        return "You started answering, so this waits for you, up to the longest the caller can wait"
    }

    static func format(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    static func extendLabel(_ seconds: Double) -> String {
        seconds >= 60 ? "+\(Int(seconds / 60)) min" : "+\(Int(seconds)) s"
    }

    /// The clock's text in the width of its widest value, from its leading edge, so the
    /// time stays beside the ring and going from 10:00 to 9:59 moves nothing beside it.
    static func reserved<Clock: View>(_ prefix: String, @ViewBuilder clock: () -> Clock) -> some View {
        ZStack(alignment: .leading) {
            Text(prefix + "00:00").hidden()
            clock()
        }
    }
}

/// The clock in the status bar: a ring that drains, the time left in tabular digits,
/// and More time with its key.
struct CompactClock: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let state = ClockState(item: item, coordinator: coordinator, now: context.date)
                label(state)
                    .font(TypeScale.captionMedium)
                    .monospacedDigit()
                    .fixedSize()
            }
            .help(TimeLimit.helpText(item))
            if !item.engaged {
                MoreTimeButton(coordinator: coordinator)
            }
        }
    }

    @ViewBuilder private func label(_ state: ClockState) -> some View {
        switch state {
        case .running(let remaining, let fraction):
            ClockReadout(remaining: remaining, fraction: fraction, urgent: state.urgent, paused: false)
        case .paused(let remaining, let fraction):
            ClockReadout(remaining: remaining, fraction: fraction, urgent: false, paused: true)
        case .waitsUpTo(let remaining):
            TimeLimit.reserved("Waits up to ") {
                Text("Waits up to \(TimeLimit.format(remaining))").foregroundStyle(Palette.secondary)
            }
        case .noLimit:
            Text("No time limit").foregroundStyle(Palette.secondary)
        case .viewing(let phone):
            HStack(spacing: 4) {
                Image(systemName: LinkPresentation.viewingSymbol)
                Text(LinkPresentation.viewingOn(phone))
            }
            .foregroundStyle(Palette.secondary)
        case .none:
            EmptyView()
        }
    }
}

/// Ring, time and a pause mark after the time: the clock in the status bar and in the
/// menu bar popover's list.
struct ClockReadout: View {
    let remaining: TimeInterval
    let fraction: Double
    let urgent: Bool
    let paused: Bool

    var body: some View {
        HStack(spacing: 6) {
            CountdownRing(fraction: fraction, urgent: urgent)
            TimeLimit.reserved("") {
                Text(TimeLimit.format(remaining)).foregroundStyle(urgent ? Tone.orange.color : Palette.secondary)
            }
            PauseMark(paused: paused)
        }
    }
}

/// The mark after a paused clock's time. Its place is kept while the clock runs, so
/// pausing and resuming never moves the time or what is beside it.
struct PauseMark: View {
    let paused: Bool
    var size: CGFloat = 9

    var body: some View {
        Image(systemName: "pause.fill")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(Palette.secondary)
            .opacity(paused ? 1 : 0)
            .accessibilityHidden(!paused)
            .accessibilityLabel("Paused")
    }
}

/// More time and its key: the one form in the status bar and in the risk header.
struct MoreTimeButton: View {
    @ObservedObject var coordinator: Coordinator
    /// In the risk header: a capsule tinted with the level.
    var tint: RiskBannerLook.Tint? = nil

    var body: some View {
        Button { coordinator.perform(.extend) } label: {
            HStack(spacing: 5) {
                Text("More time")
                Keycap(shortcut: coordinator.keymap[.extend])
            }
        }
        .buttonStyle(MoreTimeStyle(tint: tint))
        .help("Adds \(TimeLimit.extendLabel(coordinator.config.extendBy).dropFirst())")
    }
}

private struct MoreTimeStyle: ButtonStyle {
    let tint: RiskBannerLook.Tint?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(TypeScale.captionMedium)
            .foregroundStyle(tint?.ink ?? Palette.text)
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .fill(tint.map { $0.washColor } ?? (configuration.isPressed ? Palette.hover : Color.clear))
            )
            .overlay(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous).fill(configuration.isPressed ? Palette.hover : .clear))
            .contentShape(Rectangle())
            .fixedSize()
    }
}

/// The clock in the risk header: the time left large with the pause mark after it, More
/// time under it. States other than a running or paused clock show as their line of text.
struct LargeClock: View {
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator
    let tint: RiskBannerLook.Tint

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let state = ClockState(item: item, coordinator: coordinator, now: context.date)
                ZStack(alignment: .trailing) {
                    Text("00:00").font(TypeScale.clock).hidden()
                    switch state {
                    case .running(let remaining, _):
                        large(remaining, color: state.urgent ? Tone.orange.color : Palette.text, paused: false)
                    case .paused(let remaining, _):
                        large(remaining, color: Palette.secondary, paused: true)
                    default:
                        CompactClockText(state: state)
                    }
                }
                .padding(.top, -4)
                .help(TimeLimit.helpText(item))
            }
            if !item.engaged {
                MoreTimeButton(coordinator: coordinator, tint: tint)
            }
        }
        .fixedSize()
    }

    /// The time in the width of 00:00, its digits at the trailing edge beside the pause
    /// mark, so neither moves as the time counts down.
    private func large(_ remaining: TimeInterval, color: Color, paused: Bool) -> some View {
        HStack(spacing: 6) {
            ZStack(alignment: .trailing) {
                Text("00:00").hidden()
                Text(TimeLimit.format(remaining)).foregroundStyle(color)
            }
            .font(TypeScale.clock)
            PauseMark(paused: paused, size: Self.pauseMarkSize)
        }
    }

    /// The pause mark beside the large time, in the same proportion as the status bar's.
    static let pauseMarkSize: CGFloat = 16
}

/// The clock's line of text where there is no time to count down.
private struct CompactClockText: View {
    let state: ClockState

    var body: some View {
        Group {
            switch state {
            case .waitsUpTo(let remaining): Text("Waits up to \(TimeLimit.format(remaining))")
            case .noLimit: Text("No time limit")
            case .viewing(let phone):
                HStack(spacing: 4) {
                    Image(systemName: LinkPresentation.viewingSymbol)
                    Text(LinkPresentation.viewingOn(phone))
                }
            default: EmptyView()
            }
        }
        .font(TypeScale.captionMedium)
        .monospacedDigit()
        .foregroundStyle(Palette.secondary)
    }
}

/// How the panel shows the risk of a call: for a blocked call or a check that warns,
/// the large risk header; for the rest, a Risk check row.
struct RiskDisplay {
    let look: RiskBannerLook
    /// The large word: the severity's name, or what is known without one.
    let word: String
    let severity: Severity?

    /// The large risk header's content, or nil when the call gets the row instead.
    /// `recorded` is the severity History kept for an ended call, which a stored
    /// request can lack when its explanation came after it.
    @MainActor
    static func header(for item: Item, recorded: Severity? = nil) -> RiskDisplay? {
        switch item.risk {
        case .blocked(let blocked):
            let look = RiskBannerLook.blocked(explanation: blocked.explanation, hardDeny: blocked.hardDeny, explaining: item.explaining, recorded: recorded)
            let severity = blocked.explanation?.severity ?? recorded
            let word = severity?.label ?? (look.mark == .spinner ? "Checking" : "Unknown risk")
            return RiskDisplay(look: look, word: word, severity: severity)
        case .done(let assessment):
            let look = RiskBannerLook.checked(assessment, hardDeny: item.isHardDeny)
            guard look.mark == .warning || look.mark == .stop else { return nil }
            let word = assessment.severity?.label ?? (assessment.verdict == .hardDeny ? "Never allowed" : "Would block")
            return RiskDisplay(look: look, word: word, severity: assessment.severity)
        case .off, .checking, .failed:
            return nil
        }
    }
}

extension RiskBannerLook.Mark {
    /// The mark's symbol, or nil for the spinner.
    var symbol: String? {
        switch self {
        case .spinner: nil
        case .check: "checkmark"
        case .warning: "exclamationmark.triangle.fill"
        case .stop: "xmark.octagon.fill"
        }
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
        // A scroll view has no baseline of its own: the first line's, so the label of
        // an inspector row lines up with it. The rows it holds start with 12 pt text.
        .alignmentGuide(.firstTextBaseline) { _ in NSFont.systemFont(ofSize: 12).ascender.rounded() + 1 }
        .onPreferenceChange(ContentHeightKey.self) { height in scrolls = height > limit }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Inspector rows in the panel: the label column, then values as wide as what is left,
/// which long text estimates its lines from.
struct PanelRows<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.panelTextWidth) private var textWidth

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.row) { content }
            .environment(\.panelTextWidth, textWidth - Spacing.labelColumn - 10)
    }
}

/// The note to the agent, or the answer typed for Other.
struct ReplyEditor: View {
    @ObservedObject var coordinator: Coordinator
    let placeholder: String
    let hint: Text
    var interactive: Bool
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $coordinator.draft)
                    .font(TypeScale.body)
                    .foregroundStyle(Palette.text)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .onKeyPress(.escape) {
                        coordinator.setTextMode(false)
                        return .handled
                    }
                if coordinator.draft.isEmpty {
                    Text(placeholder)
                        .font(TypeScale.body)
                        .foregroundStyle(Palette.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 64)
            .padding(6)
            .modifier(FieldSurface(focused: true))
            Hint(hint)
        }
        .onAppear { if interactive { focused = true } }
    }
}

struct PermissionBody: View {
    let permission: PermissionRequest
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator
    var interactive: Bool
    var risk: RiskDisplay?
    /// A sudo request: shown with what sudo runs, and approved only with Touch ID or the
    /// password.
    var sudo: SudoChallenge? = nil
    @Environment(\.panelInInspector) private var inInspector

    var body: some View {
        let keymap = coordinator.keymap
        let agent = item.request.session.codingAgent
        let strongApprove = coordinator.needsStrongApprove(item)
        let approveShortcut = strongApprove ? keymap[.approve].adding(keymap.hardDenyExtra) : keymap[.approve]
        VStack(alignment: .leading, spacing: Spacing.block) {
            if !inInspector {
                Text(InlineCode.attributed(permission.action, size: 15))
                    .font(TypeScale.title)
                    .foregroundStyle(Palette.text)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(InlineMarkdown.plain(permission.action))
            }
            ItemImages(item: item, coordinator: coordinator)
            if risk != nil, let summary = assessment?.summary, !summary.isEmpty {
                LongText(text: summary, maxLines: 5)
            }
            if let sudo {
                let invocation = sudo.invocation
                let command = sudo.panelCommand
                // Never masked: what sudo runs shows in full, secrets included, since the
                // approval signs exactly that.
                CommandBox(
                    command: command, label: invocation.opensShell ? "Root shell" : invocation.isUnparsed ? "Whole command line" : "Command",
                    highlight: RiskCheck.partToPoint(item.risk.riskyPart, in: command),
                    highlightTint: highlightTint,
                    shell: !invocation.opensShell,
                    masksSecrets: false
                )
                SudoWarnings(lines: sudo.warnings)
            } else if let command = permission.command, !command.isEmpty {
                CommandBox(
                    command: command, label: permission.commandLabel,
                    highlight: RiskCheck.partToPoint(item.risk.riskyPart, in: command),
                    highlightTint: highlightTint,
                    shell: permission.commandIsShell
                )
            }
            PanelRows { rows(agent: agent) }
            if coordinator.textMode {
                ReplyEditor(
                    coordinator: coordinator,
                    placeholder: "Note for \(agent.name), sent with your answer",
                    hint: Text("\(approveShortcut.text) approves with this note. Esc leaves the field, then \(keymap[.deny].text) denies with it."),
                    interactive: interactive
                )
            }
            if sudo != nil {
                if coordinator.showsButtons, let prompt = item.sudoPrompt {
                    SudoControls(item: item, prompt: prompt, coordinator: coordinator, interactive: interactive)
                }
            } else if coordinator.grantMode, let blocked = item.blocked {
                GrantPicker(blocked: blocked, coordinator: coordinator)
            } else if coordinator.showsButtons {
                HStack(spacing: 8) {
                    ActionButton(title: "Deny", shortcut: keymap[.deny]) { coordinator.perform(.deny) }
                    ActionButton(title: "Note", shortcut: keymap[.other]) { coordinator.perform(.other) }
                    if let blocked = item.blocked, !blocked.grantScopes.isEmpty {
                        ActionButton(title: "Allow more…", shortcut: keymap[.grant]) { coordinator.perform(.grant) }
                    }
                    Spacer(minLength: 8)
                    ActionButton(
                        title: strongApprove ? "Approve anyway" : "Approve",
                        shortcut: approveShortcut,
                        role: approveRole(strong: strongApprove)
                    ) { coordinator.perform(.approve) }
                }
            }
        }
    }

    /// The risk check's result, or the explanation of a blocked call.
    private var assessment: RiskAssessment? {
        switch item.risk {
        case .done(let assessment): assessment
        case .blocked(let blocked): blocked.explanation
        case .off, .checking, .failed: nil
        }
    }

    private var highlightTint: RiskBannerLook.Tint {
        if let risk { return risk.look.tint }
        if case .done(let assessment) = item.risk { return RiskBannerLook.checked(assessment).tint }
        return .orange
    }

    /// Approve is the loudest button unless the risk is high or critical: then it is
    /// tinted, so the warning stays the loudest thing on the panel.
    private func approveRole(strong: Bool) -> PanelButtonStyle.Role {
        if let tint = risk?.look.tint, tint == .orange || tint == .red { return .caution(tint) }
        return strong ? .caution(.red) : .primary
    }

    @ViewBuilder private func rows(agent: CodingAgent) -> some View {
        if let sudo {
            SudoRows(challenge: sudo)
            if risk != nil { riskRows(agent: agent, why: false) } else { riskCheckRow }
        } else if risk != nil {
            riskRows(agent: agent)
        } else {
            InspectorRow(label: "Why") { LongText(text: permission.reason, size: 12, maxLines: 6) }
            riskCheckRow
        }
    }

    /// A blocked or risky call: what decided it, how reversible it is, the agent's
    /// reason, and what approving does.
    @ViewBuilder private func riskRows(agent: CodingAgent, why: Bool = true) -> some View {
        switch item.risk {
        case .blocked(let blocked):
            if let category = blocked.category, !category.isEmpty {
                InspectorRow(label: "Rule") { Text(category).fixedSize(horizontal: false, vertical: true).lineLimit(3) }
            }
            if blocked.explanation == nil, item.explaining {
                InspectorRow(label: "Risk check") {
                    Text("Checking what in this call is risky…").foregroundStyle(Palette.secondary)
                }
            } else if blocked.explanation == nil, let unrated = item.unrated {
                InspectorRow(label: "Risk check") {
                    switch unrated {
                    case .off:
                        Text("Off. Turn it on in Settings\u{00A0}▸ Agents to rate the risk of blocked calls.")
                            .foregroundStyle(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    case .failed(let reason):
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Unavailable")
                            Text(reason).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true).lineLimit(3)
                        }
                    }
                }
            }
            if let reversibility = blocked.explanation?.reversibilityLine {
                InspectorRow(label: "Reversibility") { Text(reversibility).fixedSize(horizontal: false, vertical: true).lineLimit(3) }
            }
            InspectorRow(label: "Last message") { LongText(text: permission.reason, size: 12, secondary: true, maxLines: 6) }
            InspectorRow(label: "If approved") {
                Text(blocked.hardDeny
                    ? "This rule blocks even when you ask. \(agent.name) retries this exact call once."
                    : "\(agent.name) retries this exact call once.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .done(let assessment):
            InspectorRow(label: "Risk check") {
                Text(RiskWording.verdict(assessment.verdict, defaultRules: assessment.usesDefaultRules))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let rule = assessment.ruleName {
                InspectorRow(label: "Rule") { Text(rule).fixedSize(horizontal: false, vertical: true).lineLimit(3) }
            }
            if let reversibility = assessment.reversibilityLine {
                InspectorRow(label: "Reversibility") { Text(reversibility).fixedSize(horizontal: false, vertical: true).lineLimit(3) }
            }
            if why {
                InspectorRow(label: "Why") { LongText(text: permission.reason, size: 12, maxLines: 6) }
            }
        case .off, .checking, .failed:
            EmptyView()
        }
    }

    /// The risk check of a call that does not warn: its level and verdict, what it found
    /// and how reversible it is; or that it runs, or could not run.
    @ViewBuilder private var riskCheckRow: some View {
        switch item.risk {
        case .off, .blocked:
            EmptyView()
        case .checking:
            InspectorRow(label: "Risk check") {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ProgressView().controlSize(.mini).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                    Text(RiskWording.checking(defaultRules: item.checkUsesDefaultRules)).foregroundStyle(Palette.secondary)
                }
            }
        case .failed(let reason):
            InspectorRow(label: "Risk check") {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Unavailable")
                    Text(reason).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true).lineLimit(3)
                }
            }
        case .done(let assessment):
            InspectorRow(label: "Risk check") {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if let severity = assessment.severity {
                            SeverityPill(severity: severity)
                        } else if let symbol = RiskBannerLook.checked(assessment).mark.symbol {
                            Image(systemName: symbol)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(RiskBannerLook.checked(assessment).tint.ink)
                        }
                        Text(RiskWording.verdict(assessment.verdict, defaultRules: assessment.usesDefaultRules))
                            .foregroundStyle(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let rule = assessment.ruleName {
                        Text(rule).foregroundStyle(Palette.secondary).lineLimit(2)
                    }
                    if !assessment.summary.isEmpty {
                        Text(assessment.summary).fixedSize(horizontal: false, vertical: true).lineLimit(5)
                    }
                    if let reversibility = assessment.reversibilityLine {
                        Text(reversibility).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true).lineLimit(3)
                    }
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
            Hairline()
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow without asking").font(TypeScale.headline).foregroundStyle(Palette.text)
                    Text("In \(URL(fileURLWithPath: blocked.projectRoot).lastPathComponent). This call runs too.")
                        .font(TypeScale.callout)
                        .foregroundStyle(Palette.secondary)
                }
                Spacer()
                Button("Manage approvals…") { coordinator.openApprovals() }
                    .buttonStyle(BarButtonStyle())
            }
            // On a short screen the scopes scroll, so Back, Always and For 1 hour stay on it.
            CappedScroll(limit: Self.scopesHeight) {
                GroupedList {
                    ForEach(Array(scopes.enumerated()), id: \.offset) { index, scope in
                        if index > 0 { Hairline().padding(.leading, OptionRow.textInset) }
                        ScopeRow(scope: scope, shortcut: keymap.options[index], selected: index == coordinator.grantSelection) {
                            coordinator.choose(option: index)
                        }
                    }
                }
            }
            if let selected {
                Hint(alwaysHint(selected))
            }
            HStack(spacing: 8) {
                ActionButton(title: "Back", shortcut: keymap[.grant]) { coordinator.perform(.grant) }
                Spacer(minLength: 8)
                ActionButton(title: "Always", shortcut: keymap[.approve].adding(keymap.hardDenyExtra)) { coordinator.perform(.grantAlways) }
                ActionButton(title: "For 1 hour", shortcut: keymap[.approve], role: .primary) { coordinator.perform(.approve) }
            }
        }
    }

    /// The scopes' height in a panel taller than the screen: about two and a half rows,
    /// so the cut row shows there is more.
    static let scopesHeight: CGFloat = 150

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
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Keycap(shortcut: shortcut)
                    .frame(width: OptionRow.keyColumn, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    switch scope.kind {
                    case .exact, .pattern:
                        Text(scope.value)
                            .font(TypeScale.mono)
                            .foregroundStyle(Palette.text)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(scope.kind == .exact ? "This command" : "Commands that start like this")
                            .font(TypeScale.caption)
                            .foregroundStyle(Palette.secondary)
                    case .category:
                        Text(scope.value).font(TypeScale.bodyMedium).foregroundStyle(Palette.text)
                        Text("Anything auto mode blocks as this, any tool")
                            .font(TypeScale.caption)
                            .foregroundStyle(Palette.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Palette.selection : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct NotifyBody: View {
    let notify: NotifyRequest
    @ObservedObject var item: Item
    @ObservedObject var coordinator: Coordinator
    @Environment(\.panelInInspector) private var inInspector

    private var approveTitle: String {
        switch notify.action {
        case .openHistory: "Open history"
        case .installUpdate: "Install now"
        case nil: "OK"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.block) {
            VStack(alignment: .leading, spacing: 5) {
                if !inInspector {
                    Text(InlineCode.attributed(notify.title, size: 15))
                        .font(TypeScale.title)
                        .foregroundStyle(Palette.text)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(InlineMarkdown.plain(notify.title))
                }
                if let body = notify.body, !body.isEmpty {
                    LongText(text: body, secondary: true, maxLines: 10)
                }
            }
            ItemImages(item: item, coordinator: coordinator)
            HStack(spacing: 8) {
                if let link = notify.link, let url = URL(string: link.url) {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Text(link.title)
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                        }
                    }
                    .font(TypeScale.bodyMedium)
                    .foregroundStyle(Palette.paprikaText)
                    .help(link.url)
                }
                Spacer(minLength: 8)
                if coordinator.showsButtons {
                    if notify.action == .installUpdate {
                        ActionButton(title: "Later", shortcut: coordinator.keymap[.dismiss]) {
                            coordinator.perform(.dismiss)
                        }
                    }
                    ActionButton(title: approveTitle, shortcut: coordinator.keymap[.approve], role: .primary) {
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
    @Environment(\.panelInInspector) private var inInspector

    var body: some View {
        if let flow = item.flow {
            let question = flow.current
            let keymap = coordinator.keymap
            let hasPreview = question.options.contains { $0.preview != nil }
            let hasImages = item.request.hasOptionImages(question: flow.index)
            let highlighted = coordinator.highlightedOption(item)
            VStack(alignment: .leading, spacing: Spacing.block) {
                if flow.questions.count > 1 {
                    QuestionTabs(flow: flow) { coordinator.goToQuestion($0) }
                }
                // The inspector's title already is the only question.
                if !(inInspector && flow.questions.count == 1) {
                    LongText(text: question.question, size: 15, weight: .semibold, maxLines: 5)
                }
                ItemImages(item: item, coordinator: coordinator)
                VStack(alignment: .leading, spacing: 5) {
                    GroupedList {
                        CappedScroll(limit: Self.optionsHeight) {
                            options(flow, highlighted: highlighted, hasPreview: hasPreview || hasImages)
                        }
                    }
                    if question.multiSelect, coordinator.showsButtons {
                        Hint(Text("Choose any, then \(keymap[.submit].text) to submit."))
                    }
                }
                if hasPreview {
                    PreviewBox(content: previewContent(flow, index: highlighted), previews: question.options.map(\.preview))
                }
                if hasImages, question.options.indices.contains(highlighted) {
                    let image = item.request.image(question: flow.index, option: highlighted)
                    // The key cap shows where the shortcut opens this image: when the
                    // request has no image of its own, which it would open first.
                    let opensThis = image != nil && coordinator.imageToOpen(item) == image
                    OptionImageBox(
                        label: question.options[highlighted].label, image: image,
                        shortcut: opensThis ? coordinator.openImageShortcut : nil
                    ) { image in
                        coordinator.openImage(image, of: item)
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
                    let submits = (question.multiSelect || coordinator.textMode) && coordinator.showsButtons
                    HStack(spacing: 8) {
                        if flow.questions.count > 1 {
                            ActionButton(title: "Back", shortcut: keymap[.previous]) { coordinator.perform(.previous) }
                                .disabled(flow.index == 0)
                        }
                        Spacer(minLength: 8)
                        if flow.questions.count > 1 {
                            ActionButton(title: "Next", shortcut: keymap[.next], role: submits ? .secondary : .primary) { coordinator.perform(.next) }
                                .disabled(flow.isLast)
                        }
                        if submits {
                            ActionButton(title: flow.isLast ? "Submit" : "Confirm", shortcut: keymap[.submit], role: .primary) {
                                coordinator.perform(.submit)
                            }
                        }
                    }
                }
            }
        }
    }

    /// The tallest the answers grow before they scroll, in a panel taller than the screen.
    static let optionsHeight: CGFloat = 250

    @ViewBuilder private func options(_ flow: QuestionFlow, highlighted: Int, hasPreview: Bool) -> some View {
        let question = flow.current
        let keymap = coordinator.keymap
        VStack(spacing: 0) {
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                if index > 0 { Hairline().padding(.leading, OptionRow.textInset) }
                OptionRow(
                    option: option,
                    shortcut: keymap.options[index],
                    selected: flow.selections[flow.index].contains(index),
                    multiSelect: question.multiSelect,
                    showsPreview: hasPreview && index == highlighted,
                    image: item.request.image(question: flow.index, option: index),
                    openImage: { image in coordinator.openImage(image, of: item) }
                ) {
                    coordinator.choose(option: index)
                }
                .onHover { inside in
                    if inside { item.hoveredOption = index } else if item.hoveredOption == index { item.hoveredOption = nil }
                }
        }
        if coordinator.showsButtons || !(flow.otherText[flow.index] ?? "").isEmpty {
            Hairline().padding(.leading, OptionRow.textInset)
            OtherRow(shortcut: keymap[.other], text: flow.otherText[flow.index], active: coordinator.textMode) {
                coordinator.perform(.other)
            }
        }
        }
    }

    private func previewContent(_ flow: QuestionFlow, index: Int) -> PreviewBox.Content {
        let options = flow.current.options
        guard options.indices.contains(index) else { return .preview(label: "", text: "") }
        let option = options[index]
        if let preview = option.preview { return .preview(label: option.label, text: preview) }
        return .option(label: option.label, description: option.description)
    }
}

/// One tab per question of a set, as a segmented control; answered ones get a check.
struct QuestionTabs: View {
    let flow: QuestionFlow
    let select: (Int) -> Void
    @Environment(\.panelTextWidth) private var textWidth

    /// The widest a tab's title gets: 110, less when the tabs would not fit side by side.
    private var titleLimit: CGFloat {
        let count = CGFloat(max(1, flow.questions.count))
        return min(110, (textWidth - 4 - 2 * (count - 1)) / count - 20 - (flow.questions.indices.contains { flow.isAnswered($0) } ? 13 : 0))
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(flow.questions.enumerated()), id: \.offset) { index, question in
                let current = index == flow.index
                Button { select(index) } label: {
                    HStack(spacing: 4) {
                        if flow.isAnswered(index) {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                        }
                        let title = question.header.isEmpty ? "Q\(index + 1)" : question.header
                        Text(title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: TextMeasure.width(title, NSFont.systemFont(ofSize: 11, weight: .medium), upTo: titleLimit))
                            .help(question.header)
                    }
                    .font(TypeScale.captionMedium)
                    .foregroundStyle(current ? Palette.text : Palette.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(current ? Palette.control : Color.clear)
                            .shadow(color: .black.opacity(current ? 0.08 : 0), radius: 1, y: 0.5)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous).fill(Palette.hover))
    }
}

/// An answer in a grouped list: its key, label and description, and at its trailing
/// edge a small thumbnail of its image, which opens the image rather than choosing.
struct OptionRow: View {
    let option: QuestionOption
    let shortcut: Shortcut
    let selected: Bool
    let multiSelect: Bool
    /// The preview under the list shows this answer.
    var showsPreview = false
    var image: RequestImage? = nil
    var openImage: (RequestImage) -> Void = { _ in }
    let action: () -> Void

    /// The key cap column and where the text starts, for the hairlines between rows.
    static let keyColumn: CGFloat = 32
    static let textInset: CGFloat = 10 + keyColumn + 10

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: action) {
                HStack(alignment: .center, spacing: 10) {
                    Keycap(shortcut: shortcut)
                        .frame(width: Self.keyColumn, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        // Label and description show in full. The panel never becomes the
                        // key window, so a tooltip with the rest of a cut line never shows;
                        // a panel taller than the screen scrolls instead. Growing a row on
                        // hover would move the row under the pointer when the panel is
                        // anchored at the bottom and grows upward.
                        Text(InlineCode.attributed(option.label, size: 13, links: false))
                            .font(TypeScale.bodyMedium)
                            .foregroundStyle(Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if !option.description.isEmpty {
                            Text(InlineCode.attributed(option.description, size: 11, links: false))
                                .font(TypeScale.caption)
                                .foregroundStyle(Palette.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    if option.preview != nil {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(showsPreview ? Palette.paprikaText : Palette.secondary)
                            .help("Has a preview")
                    }
                }
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let image {
                OptionThumbnail(image: image) { openImage(image) }
            }
            if multiSelect {
                Button(action: action) {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? Palette.paprika : Palette.secondary)
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Palette.selection : showsPreview ? Palette.hover : Color.clear)
    }
}

struct OtherRow: View {
    let shortcut: Shortcut
    let text: String?
    let active: Bool
    let action: () -> Void

    var body: some View {
        let typed = !(text ?? "").isEmpty
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                Keycap(shortcut: shortcut)
                    .frame(width: OptionRow.keyColumn, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Other…").font(TypeScale.bodyMedium).foregroundStyle(Palette.text)
                    Text(typed ? text ?? "" : "Type your own answer")
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(active || typed ? Palette.selection : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The highlighted answer's preview, in a code box under the answers. Previews are
/// mockups: lines never wrap, and the box scrolls both ways when they are wider or
/// longer than it.
struct PreviewBox: View {
    /// What the box shows: an option's preview, monospaced and unwrapped, or for an
    /// option without one, its label and whole description, which its row cuts short.
    enum Content: Equatable {
        case preview(label: String, text: String)
        case option(label: String, description: String)
    }

    let content: Content
    /// Every answer's preview, nil for an answer without one: the box fits the tallest.
    let previews: [String?]
    @Environment(\.panelHeightLimited) private var heightLimited

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.box, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.split.2x1").font(.system(size: 9.5, weight: .semibold))
                Text("Preview").font(.system(size: 10.5, weight: .semibold))
                Text(label).font(.system(size: 10.5)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Palette.wellBar)
            Hairline()
            // At least as large as the box, so short text sits at the top left; longer text
            // makes it larger and scrolls from its first character.
            GeometryReader { viewport in
                ScrollView(axes) {
                    text(minWidth: viewport.size.width)
                        .frame(minWidth: viewport.size.width, minHeight: viewport.size.height, alignment: .topLeading)
                }
                .scrollIndicators(.visible)
            }
            .frame(height: PreviewBoxHeight.height(previews: previews, heightLimited: heightLimited))
        }
        .frame(maxWidth: .infinity)
        .background(shape.fill(Palette.well))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.5))
    }

    private var label: String {
        switch content {
        case .preview(let label, _), .option(let label, _): label
        }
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
        case .preview(_, let preview):
            let segments = DiffText.segments(preview)
            if segments.contains(where: { if case .diff = $0 { true } else { false } }) {
                CodeLines(segments: segments, styled: AttributedString(preview), wraps: false, size: 11.5)
                    .padding(.vertical, 8)
                    .frame(minWidth: minWidth, alignment: .leading)
                    .fixedSize()
            } else {
                // One line per row at a tight line height, so box-drawing lines join up.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(preview.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : String(line))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Palette.text)
                            .fixedSize()
                            .frame(height: Self.lineHeight, alignment: .leading)
                    }
                }
                .textSelection(.enabled)
                .padding(10)
            }
        case .option(let label, let description):
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                if !description.isEmpty {
                    Text(description).font(TypeScale.callout).foregroundStyle(Palette.secondary)
                }
                Text("No preview for this answer.").font(TypeScale.caption).foregroundStyle(Palette.secondary).padding(.top, 4)
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(10)
        }
    }

    static let lineHeight = PreviewBoxHeight.lineHeight
}

private struct PanelTextWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 488
}

private struct PanelHeightLimitedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PanelInInspectorKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The panel at its natural height would be taller than the screen: sections that
    /// can grow long cap their height and scroll, so the buttons stay on screen.
    var panelHeightLimited: Bool {
        get { self[PanelHeightLimitedKey.self] }
        set { self[PanelHeightLimitedKey.self] = newValue }
    }

    /// The request is drawn in History's inspector, which shows who asked, the title,
    /// the outcome and where it came from itself: the card leaves out its header, its
    /// title, its outcome line and its status bar.
    var panelInInspector: Bool {
        get { self[PanelInInspectorKey.self] }
        set { self[PanelInInspectorKey.self] = newValue }
    }

    /// Width available to text in the panel, used to estimate line counts.
    var panelTextWidth: CGFloat {
        get { self[PanelTextWidthKey.self] }
        set { self[PanelTextWidthKey.self] = newValue }
    }
}

/// Body text that grows up to `maxLines`, then scrolls in a box of that height. Text in
/// backticks shows as code.
struct LongText: View {
    let text: String
    var size: CGFloat = 13
    var weight: Font.Weight = .regular
    var secondary = false
    var maxLines = 6
    @Environment(\.panelTextWidth) private var textWidth
    @Environment(\.panelHeightLimited) private var heightLimited

    /// In a panel taller than the screen, long text gives up room first.
    private var lines: Int { heightLimited ? min(maxLines, 3) : maxLines }

    /// Average glyph width relative to the font size, for the system font.
    private var charactersPerLine: Int {
        Int(textWidth / (size * (weight == .regular ? 0.5 : 0.54)))
    }

    var body: some View {
        let label = Text(InlineCode.attributed(text, size: size))
            .font(.system(size: size, weight: weight))
            .foregroundStyle(secondary ? Palette.secondary : Palette.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        if Self.estimatedLines(InlineMarkdown.plain(text), perLine: charactersPerLine) > lines {
            ScrollView { label.padding(.trailing, 12).padding(.bottom, 10) }
                .scrollIndicators(.visible)
                .frame(height: (CGFloat(lines) * size * 1.3).rounded())
                // A scroll view has no baseline of its own: its first line's, so a label
                // beside it lines up.
                .alignmentGuide(.firstTextBaseline) { _ in NSFont.systemFont(ofSize: size).ascender.rounded() }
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
            .reduce(0) { total, line in total + max(1, Int((Double(line.count) / Double(max(1, perLine))).rounded(.up))) }
    }
}

/// The requests behind the one shown: a count, the first few, and Dismiss all.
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("More waiting").font(TypeScale.label).foregroundStyle(Palette.secondary)
                CountBadge(count: items.count)
                Spacer()
                Button(action: dismissAllAction) {
                    HStack(spacing: 5) {
                        Text("Dismiss all")
                        Keycap(shortcut: dismissAll)
                    }
                }
                .buttonStyle(BarButtonStyle())
                .padding(.trailing, -6)
            }
            ForEach(items.prefix(3)) { item in
                let kind = RequestKind(item.request.prompt, risk: RiskDisplay.header(for: item))
                HStack(spacing: 7) {
                    KindTile(symbol: kind.symbol, color: kind.tile, size: 16)
                    Text(item.request.session.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: TextMeasure.width(item.request.session.displayName, NSFont.systemFont(ofSize: 11, weight: .semibold), upTo: 170), alignment: .leading)
                    Text(summary(item.request.prompt))
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if items.count > 3 {
                Text("and \(items.count - 3) more")
                    .font(TypeScale.caption)
                    .foregroundStyle(Palette.secondary)
                    .padding(.leading, 23)
            }
        }
    }

    private func summary(_ prompt: Prompt) -> String {
        InlineMarkdown.plain(rawSummary(prompt))
    }

    private func rawSummary(_ prompt: Prompt) -> String {
        switch prompt {
        case .permission(let permission): permission.action
        case .notify(let notify): notify.title
        case .question(let set): set.questions.first?.question ?? ""
        case .needs(let needs): needs.title
        case .input(let input): input.question
        case .sudo(let sudo): sudo.parsed?.invocation.title ?? "sudo"
        }
    }
}
