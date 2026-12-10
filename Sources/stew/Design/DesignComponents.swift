import AppKit
import SwiftUI
import StewCore

/// A tile's gradient: lighter at the top, like the system's icon tiles.
struct TileColor: Equatable {
    let top: RGB
    let bottom: RGB

    init(top: UInt32, bottom: UInt32) {
        self.top = RGB(hex: top)
        self.bottom = RGB(hex: bottom)
    }

    static let paprika = TileColor(top: 0xF5784A, bottom: 0xDB4A22)
    static let violet = TileColor(top: 0xA88BFF, bottom: 0x7650E6)
    static let blue = TileColor(top: 0x55A8FF, bottom: 0x1C73DE)
    static let teal = TileColor(top: 0x3CCBCB, bottom: 0x0E959B)
    static let green = TileColor(top: 0x55D17F, bottom: 0x1FA04F)
    static let graphite = TileColor(top: 0x9A9AA0, bottom: 0x67676D)
    static let amber = TileColor(top: 0xFFCB3D, bottom: 0xE39D00)
    static let orange = TileColor(top: 0xFFA23F, bottom: 0xE8700A)
    static let red = TileColor(top: 0xFF6258, bottom: 0xD92B22)

    /// The tile of a risk tint: a blocked call takes the color of its level.
    static func risk(_ tint: RiskBannerLook.Tint) -> TileColor {
        switch tint {
        case .neutral: .graphite
        case .green: .green
        case .amber: .amber
        case .orange: .orange
        case .red: .red
        }
    }
}

/// A request kind's symbol in white on a gradient tile, with a light top edge and a
/// soft shadow in its own color. 26 pt in the panel header, 16 to 20 in lists.
struct KindTile: View {
    let symbol: String
    let color: TileColor
    var size: CGFloat = 26

    /// The share of the side a tile rounds its corners by. StewMark's flat tile uses it
    /// too, so the stew tile and the kind tiles next to it have the same corners.
    static let cornerShare: CGFloat = 0.27

    /// The soft drop shadow under a tile, in its own darker colour.
    static func shadowColor(_ bottom: Color) -> Color { bottom.opacity(0.28) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * Self.cornerShare, style: .continuous)
        let bottom = Color(nsColor: color.bottom.nsColor)
        shape
            .fill(LinearGradient(colors: [Color(nsColor: color.top.nsColor), bottom], startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.35), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.18), radius: 0.5, y: 0.5)
            )
            .frame(width: size, height: size)
            .shadow(color: Self.shadowColor(bottom), radius: 1.5, y: 1)
            .accessibilityHidden(true)
    }
}

/// A key combination as a small key cap: the one form of a shortcut everywhere.
struct Keycap: View {
    let shortcut: Shortcut
    /// On a filled default action: white on a lighter cap.
    var onAccent = false

    var body: some View {
        ShortcutLabel(shortcut: shortcut)
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .tracking(0.4)
            .foregroundStyle(onAccent ? Color.white.opacity(0.92) : Palette.secondary)
            .padding(.horizontal, 4)
            .frame(minWidth: 22, minHeight: 16)
            .background(
                RoundedRectangle(cornerRadius: Radius.keycap, style: .continuous)
                    .fill(onAccent ? Color.white.opacity(0.2) : Palette.hover)
            )
            .fixedSize()
    }
}

/// The one form of a status: tone text on a capsule tinted with the same tone, or
/// secondary text on a neutral capsule without one.
struct StatusPill: View {
    let text: String
    let tone: Tone?

    var body: some View {
        Text(text)
            .font(TypeScale.captionMedium)
            .foregroundStyle(tone?.color ?? Palette.secondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tone.map(Palette.toneFill) ?? Palette.hover))
            .fixedSize()
    }
}

/// The one form of a severity: the status pill with the level's name in its tint.
struct SeverityPill: View {
    let severity: Severity

    var body: some View {
        StatusPill(text: severity.label, tone: severity.tint.tone)
    }
}

/// The one form of a count: a number capsule after its label ("Waiting 3").
struct CountBadge: View {
    let count: Int
    var tone: Tone?

    var body: some View {
        Text("\(count)")
            .font(.system(size: 10.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(tone?.color ?? Palette.secondary)
            .padding(.horizontal, 5.5)
            .frame(minWidth: 18, minHeight: 16)
            .background(Capsule().fill(tone.map(Palette.toneFill) ?? Palette.hover))
            .fixedSize()
    }
}

/// The one form of "not seen yet": a paprika dot. In a list it sits in a gutter before
/// the row's tile, `gutter` wide, so tiles line up whether a row has one or not.
struct UnseenDot: View {
    var unseen = true

    static let size: CGFloat = 7
    /// The dot and the gap after it, up to the tile.
    static let gutter: CGFloat = 11

    var body: some View {
        Circle()
            .fill(unseen ? Palette.paprika : Color.clear)
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(!unseen)
            .accessibilityLabel("Not seen yet")
    }

    /// The dot at the start of its gutter.
    var inGutter: some View {
        frame(width: Self.gutter, alignment: .leading)
    }
}

/// How a push button looks: the default action filled, the rest bordered, and the
/// default action on a high-risk request tinted, so the warning stays the loudest thing.
struct PanelButtonStyle: ButtonStyle {
    enum Role: Equatable {
        case primary, secondary
        /// The default action when the risk is high or critical.
        case caution(RiskBannerLook.Tint)
    }

    var role: Role = .secondary
    var height: CGFloat = Spacing.buttonHeight
    var fontSize: CGFloat = 13

    func makeBody(configuration: Configuration) -> some View {
        PanelButtonBody(configuration: configuration, role: role, height: height, fontSize: fontSize)
    }
}

private struct PanelButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ButtonStyleConfiguration
    let role: PanelButtonStyle.Role
    let height: CGFloat
    let fontSize: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.button, style: .continuous)
        configuration.label
            .font(.system(size: fontSize, weight: role == .secondary ? .medium : .semibold))
            .foregroundStyle(foreground)
            .padding(.leading, 11)
            .padding(.trailing, 6)
            .frame(height: height)
            .background(background(shape))
            .overlay(stroke(shape))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(shape)
            .fixedSize()
    }

    private var foreground: Color {
        switch role {
        case .primary: .white
        case .secondary: Palette.text
        case .caution(let tint): tint.ink
        }
    }

    @ViewBuilder private func background(_ shape: RoundedRectangle) -> some View {
        switch role {
        case .primary:
            shape.fill(configuration.isPressed
                ? AnyShapeStyle(Palette.actionPressed)
                : AnyShapeStyle(LinearGradient(colors: [Palette.action, Palette.actionPressed], startPoint: .top, endPoint: .bottom)))
                .shadow(color: Palette.action.opacity(0.3), radius: 2, y: 1)
        case .secondary:
            shape.fill(configuration.isPressed ? Palette.hover : Palette.control)
                .shadow(color: .black.opacity(0.05), radius: 0.5, y: 0.5)
        case .caution(let tint):
            shape.fill(tint.washColor)
                .overlay(shape.fill(configuration.isPressed ? Palette.hover : .clear))
        }
    }

    @ViewBuilder private func stroke(_ shape: RoundedRectangle) -> some View {
        switch role {
        case .primary: shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        case .secondary: shape.strokeBorder(Palette.controlStroke, lineWidth: 0.5)
        case .caution(let tint): shape.strokeBorder(tint.ink.opacity(0.4), lineWidth: 0.5)
        }
    }
}

/// An action: its name and its key cap, always both.
struct ActionButton: View {
    let title: String
    /// The key shown after the title; nil while another control takes that key.
    let shortcut: Shortcut?
    var role: PanelButtonStyle.Role = .secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title).lineLimit(1)
                if let shortcut { Keycap(shortcut: shortcut, onAccent: role == .primary) }
            }
        }
        .buttonStyle(PanelButtonStyle(role: role))
    }
}

/// A small plain button for bars and code box headers: a label and an optional key cap
/// or symbol, in the secondary ink, highlighted on press.
struct BarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(TypeScale.captionMedium)
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous).fill(configuration.isPressed ? Palette.hover : .clear))
            .contentShape(Rectangle())
            .fixedSize()
    }
}

/// A label and a value in the inspector grid. The label column has one width, so every
/// value starts at the same x.
struct InspectorRow<Value: View>: View {
    let label: String
    var labelWidth: CGFloat = Spacing.labelColumn
    @ViewBuilder let value: () -> Value

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(TypeScale.captionMedium)
                .foregroundStyle(Palette.secondary)
                .frame(width: labelWidth, alignment: .leading)
            value()
                .font(TypeScale.callout)
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A hairline divider.
struct Hairline: View {
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(Palette.hairline)
            .frame(width: vertical ? 0.5 : nil, height: vertical ? nil : 0.5)
    }
}

/// A grouped list: rows on one rounded surface, a hairline between them.
struct GroupedList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.group, style: .continuous)
        VStack(spacing: 0) { content }
            .background(shape.fill(Palette.group))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.5))
    }
}

/// The one form of a hint: smaller, muted text under the thing it explains.
struct Hint: View {
    let text: Text

    init(_ text: String) { self.text = Text(text) }
    init(_ text: Text) { self.text = text }

    var body: some View {
        text
            .font(TypeScale.caption)
            .foregroundStyle(Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The one form of a message about something that happened: an error, or a success.
/// The whole surface is tinted; there is no stripe on the side.
struct Notice: View {
    enum Tone {
        case error, success

        var tone: StewCore.Tone { self == .error ? .orange : .green }
        var symbol: String { self == .error ? "exclamationmark.triangle.fill" : "checkmark" }
    }

    let tone: Tone
    let text: String
    /// A button after the text: its label and what it does.
    let action: (label: String, perform: () -> Void)?

    init(_ tone: Tone, _ text: String, action: (label: String, perform: () -> Void)? = nil) {
        self.tone = tone
        self.text = text
        self.action = action
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: tone.symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tone.tone.color)
            Text(text)
                .font(TypeScale.callout)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            if let action {
                Button(action.label, action: action.perform)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous).fill(Palette.toneFill(tone.tone)))
    }
}

/// Four bars with the levels' names under them, filled up to the severity in its tint:
/// the level reads from the word, the bars and the name, so color is never alone.
struct SeverityMeter: View {
    /// Nil while the level is not known: every bar empty, no name stands out.
    let severity: Severity?
    let tint: RiskBannerLook.Tint

    var body: some View {
        let current = severity?.level ?? 0
        Grid(horizontalSpacing: 3, verticalSpacing: 5) {
            GridRow {
                ForEach(Severity.allCases, id: \.self) { step in
                    Capsule()
                        .fill(step.level <= current ? tint.accentColor : Palette.strongHairline)
                        .frame(height: 5)
                }
            }
            GridRow {
                ForEach(Severity.allCases, id: \.self) { step in
                    Text(Self.name(step))
                        .font(.system(size: 10, weight: step.level == current ? .bold : .medium).smallCaps())
                        .tracking(0.3)
                        .foregroundStyle(step.level == current ? tint.ink : Palette.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(severity?.label ?? "Risk not known yet")
    }

    static func name(_ severity: Severity) -> String {
        switch severity {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .critical: "Critical"
        }
    }
}

/// A thin ring that drains with the time left. The countdown's color is paprika, and
/// orange in the last seconds.
struct CountdownRing: View {
    let fraction: Double
    var urgent = false

    var body: some View {
        ZStack {
            Circle().stroke(Palette.strongHairline, lineWidth: 1.75)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(urgent ? Tone.orange.color : Palette.paprika, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 11, height: 11)
        .accessibilityHidden(true)
    }
}

/// The panel's status bar: the clock or a wait note on the left, then where the
/// request comes from, the folder shortened from the middle so its last folders show.
struct StatusBar<Leading: View>: View {
    let folder: String?
    let agent: String?
    @ViewBuilder let leading: Leading

    var body: some View {
        HStack(spacing: 10) {
            leading
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if let folder {
                    Text(folder)
                        .font(.system(size: 10.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder)
                }
                if folder != nil, agent != nil {
                    Circle().fill(Palette.tertiary).frame(width: 2.5, height: 2.5)
                }
                if let agent {
                    Text(agent)
                        .font(TypeScale.caption)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(Palette.secondary)
            .layoutPriority(-1)
        }
        .padding(.horizontal, 14)
        .frame(height: Spacing.statusBarHeight)
        .frame(maxWidth: .infinity)
        .background(Palette.bar)
    }
}

/// The large risk header of a blocked or risky call: the severity as a large word, the
/// four-step meter under it, and on the right whatever the panel puts there (the
/// countdown), on a wash of the level's tint.
struct RiskHeader<Trailing: View>: View {
    let word: String
    let severity: Severity?
    let tint: RiskBannerLook.Tint
    /// The check still runs: a spinner beside the word.
    var busy = false
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 10) {
                    Text(word)
                        .font(TypeScale.riskWord)
                        .foregroundStyle(tint.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if busy { ProgressView().controlSize(.small) }
                }
                // The meter shows a level, or holds its place while the check that
                // finds one still runs. Without a level and without a check there is
                // nothing to measure, so the word stands alone.
                if severity != nil || busy {
                    SeverityMeter(severity: severity, tint: tint)
                        .frame(width: 236)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, Spacing.inset)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(tint.washColor)
        .overlay(alignment: .bottom) { Rectangle().fill(tint.accentColor.opacity(0.3)).frame(height: 0.5) }
    }
}

/// A text field's surface: the field color, a hairline edge, paprika while it has focus.
struct FieldSurface: ViewModifier {
    var focused = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.box, style: .continuous)
        content
            .background(shape.fill(Palette.field))
            .overlay(shape.strokeBorder(focused ? Palette.paprika.opacity(0.7) : Palette.controlStroke, lineWidth: focused ? 1 : 0.5))
    }
}

/// The width a line of text takes, for a column that hugs its text up to a limit and
/// shortens longer text.
enum TextMeasure {
    static func width(_ text: String, _ font: NSFont, upTo limit: CGFloat) -> CGFloat {
        min((text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1, limit)
    }
}

/// One answer of several, as a capsule: a click picks it. Paprika while it is the
/// picked one.
struct ChoiceChipStyle: ButtonStyle {
    var selected = false
    /// Smaller, where the page has little room.
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? TypeScale.captionMedium : TypeScale.callout)
            .foregroundStyle(selected ? Palette.paprikaText : Palette.text)
            .padding(.horizontal, compact ? 9 : 11)
            .frame(height: compact ? 22 : 26)
            .background(Capsule().fill(selected || configuration.isPressed ? Palette.toneFill(.paprika) : Palette.hover))
            .overlay(Capsule().strokeBorder(selected ? Palette.paprika.opacity(0.5) : .clear, lineWidth: 1))
            .contentShape(Capsule())
            .fixedSize()
    }
}
