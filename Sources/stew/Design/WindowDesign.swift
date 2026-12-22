import AppKit
import SwiftUI
import StewCore

// The design layer for windows: Settings and History. A source list on the left, an
// opaque content area with a title bar, grouped forms, tables and the plan's cards.
// The panel never uses these, so they change nothing about how it looks.

extension Palette {
    /// The window's content area.
    static let windowContent = WindowColors.content.color
    /// The source list beside it.
    static let sidebar = WindowColors.sidebar.color
    /// A group of form rows, a card or a table on the content area.
    static let formGroup = WindowColors.group.color
    /// The selected row of the source list.
    static let sidebarSelection = WindowColors.sidebarSelection.color
}

extension TileColor {
    static let slate = TileColor(top: 0x8C9AB3, bottom: 0x5A6780)
    static let indigo = TileColor(top: 0x8E8CFF, bottom: 0x5B57E0)
}

/// Sizes of the window's parts.
enum WindowMetrics {
    static let sidebarWidth: CGFloat = 212
    /// The source list floats this far inside the window's edge.
    static let sidebarInset: CGFloat = 8
    /// Room above the source list's rows for the window's close, minimize and zoom buttons:
    /// the rows start under the title bar, which is as tall as a page's title row.
    static let trafficLightsHeight: CGFloat = titleBarHeight - sidebarInset
    static let titleBarHeight: CGFloat = 52
    /// The content's left and right insets.
    static let contentInset: CGFloat = 20
    /// The widest a form gets: in a wider window the form, with its page title, stays this
    /// wide and centered instead of stretching the rows.
    static let formWidth: CGFloat = 680
    /// Between the groups of a form.
    static let groupSpacing: CGFloat = 20
}

/// A row of the source list: its tile and name, and a count when there is one, or the
/// unseen dot when the page holds something not seen yet.
struct SidebarRow: View {
    let title: String
    let symbol: String
    let color: TileColor
    let selected: Bool
    var count: Int?
    var unseen = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                KindTile(symbol: symbol, color: color, size: 20)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if unseen {
                    UnseenDot().padding(.trailing, 5)
                } else if let count, count > 0 {
                    CountBadge(count: count)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous).fill(selected ? Palette.sidebarSelection : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .padding(.horizontal, 8)
        .accessibilityLabel(unseen ? "\(title), not seen yet" : count.map { $0 > 0 ? "\(title), \($0)" : title } ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A group label in the source list.
struct SidebarHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(TypeScale.label)
            .foregroundStyle(Palette.secondary)
            .padding(.leading, 16)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A person's initial on a paprika disc.
struct Avatar: View {
    let initial: String
    var size: CGFloat = 28

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(nsColor: TileColor.paprika.top.nsColor), Color(nsColor: TileColor.paprika.bottom.nsColor)], startPoint: .top, endPoint: .bottom))
            .overlay(Text(initial).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// The first letter of an email address, upper case.
    static func initial(of email: String) -> String {
        email.first.map { String($0).uppercased() } ?? "?"
    }
}

/// The account at the foot of the source list, under a hairline: who is signed in and
/// the plan, or a way to sign in. Opens Account. Like the other rows, it fills only
/// when selected.
struct SidebarAccountRow<Leading: View, Detail: View>: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let detail: Detail

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                leading
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    detail
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous).fill(selected ? Palette.sidebarSelection : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(title)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// stew Pro offered above the account row: the plan in a paprika tint with the stew
/// mark, a line on what it gives, and Subscribe, which opens Account.
struct SidebarProCard: View {
    let offer: ProOffer
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                StewMark(size: 18, flat: true)
                Text("stew Pro")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.text)
            }
            Text(offer.line)
                .font(TypeScale.caption)
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: action) {
                // The style leaves room for a key cap; without one the label is centered.
                Text(offer.button).padding(.trailing, 5)
            }
            .buttonStyle(PanelButtonStyle(role: .primary, height: 24, fontSize: 12))
            .focusEffectDisabled()
            .help("Opens Settings\u{00A0}▸ Account: pick monthly or yearly, and add a voucher code")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.group, style: .continuous).fill(Palette.toneFill(.paprika)))
        .padding(.horizontal, 8)
    }
}

/// The source list's surface: it floats inside the window's edge, as in macOS 26.
struct SidebarSurface: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .background(shape.fill(Palette.sidebar))
            .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.06), radius: 4, y: 1)
    }
}

/// An area that moves the window like a title bar. Page title rows reach below the
/// window's own title bar, and SwiftUI content does not move a window by itself. Put it
/// behind a row: buttons in the row still take their own clicks.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            guard event.clickCount == 2 else {
                window.performDrag(with: event)
                return
            }
            switch TitleBarDoubleClick(defaultsValue: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")) {
            case .zoom: window.performZoom(nil)
            case .minimize: window.performMiniaturize(nil)
            case .nothing: break
            }
        }
    }
}

/// A page of the window: its title bar (title, a line under it, controls on the right)
/// above its content. A form page scrolls; a page like History fills the area instead.
struct WindowPage<Toolbar: View, Content: View>: View {
    let title: String
    var subtitle: String?
    var scrolls = true
    @ViewBuilder let toolbar: Toolbar
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(TypeScale.caption)
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                toolbar
            }
            // A form page's title lines up with its form; the title bar still spans the
            // window, so it drags the window from anywhere.
            .frame(maxWidth: scrolls ? WindowMetrics.formWidth : .infinity)
            .padding(.leading, WindowMetrics.contentInset)
            .padding(.trailing, scrolls ? WindowMetrics.contentInset : 16)
            .frame(maxWidth: .infinity)
            .frame(height: WindowMetrics.titleBarHeight)
            .background(WindowDragArea())
            // On macOS 26 and later a scroll view in the content also covers the title row
            // above it: under the row, it takes no clicks meant for the row's controls.
            .zIndex(1)
            if scrolls {
                ScrollView {
                    content
                        .frame(maxWidth: WindowMetrics.formWidth, alignment: .topLeading)
                        .padding(.horizontal, WindowMetrics.contentInset)
                        .padding(.top, 4)
                        .padding(.bottom, 24)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

extension WindowPage where Toolbar == EmptyView {
    init(title: String, subtitle: String? = nil, scrolls: Bool = true, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, scrolls: scrolls, toolbar: { EmptyView() }, content: content)
    }
}

/// A form's groups, one under the other.
struct FormStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: WindowMetrics.groupSpacing) { content }
    }
}

/// A titled group of rows on a rounded surface, with a hairline between the rows and an
/// optional hint under the group.
struct FormGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(TypeScale.headline)
                    .foregroundStyle(Palette.text)
                    .padding(.leading, 2)
                    .accessibilityAddTraits(.isHeader)
            }
            _VariadicView.Tree(DividedRows()) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(Palette.formGroup))
                .clipShape(shape)
                .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.025), radius: 1, y: 0.5)
            if let footer {
                Hint(footer).padding(.horizontal, 2)
            }
        }
    }
}

/// Stacks a group's rows with an inset hairline between each two.
private struct DividedRows: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(children) { child in
                child
                if child.id != children.last?.id {
                    Hairline().padding(.leading, 12)
                }
            }
        }
    }
}

/// A form row: the setting's name, its control on the right, and the hint under both
/// in smaller muted text. The name is only the name.
struct FormRow<Control: View>: View {
    let label: String
    var hint: String?
    @ViewBuilder let control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 12) {
                Text(label)
                    .font(TypeScale.body)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                control
            }
            if let hint {
                Hint(hint).padding(.trailing, 24)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row of a group that holds anything: a notice, an empty state, a list item.
struct FormCell<Content: View>: View {
    var vertical: CGFloat = 10
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A push button in a form: a bordered button, the filled default action, or a
/// destructive one with red text. `external` adds the arrow of a page that opens in the
/// browser.
struct FormButton: View {
    enum Role { case secondary, primary, destructive }

    let title: String
    var role: Role = .secondary
    var external = false
    let action: () -> Void

    init(_ title: String, role: Role = .secondary, external: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.external = external
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                if external {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .accessibilityLabel("Opens in your browser")
                }
            }
            .foregroundStyle(role == .destructive ? Tone.red.color : role == .primary ? Color.white : Palette.text)
            .padding(.trailing, 5)
        }
        .buttonStyle(PanelButtonStyle(role: role == .primary ? .primary : .secondary, height: 26, fontSize: 12.5))
    }
}

/// A segmented control: the choices side by side, the chosen one raised, an optional
/// count after a choice's name.
struct SegmentedPicker<Value: Hashable>: View {
    let label: String
    let choices: [(title: String, value: Value)]
    @Binding var selection: Value
    var counts: [Value: Int] = [:]
    var countTone: Tone?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.value) { choice in
                let selected = choice.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selection = choice.value }
                } label: {
                    HStack(spacing: 5) {
                        Text(choice.title)
                        if let count = counts[choice.value], count > 0 { CountBadge(count: count, tone: countTone) }
                    }
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Palette.text : Palette.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(selected ? Palette.control : Color.clear)
                            .shadow(color: .black.opacity(selected ? 0.1 : 0), radius: 1, y: 0.5)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous).fill(Palette.hover))
        .fixedSize()
        .accessibilityRepresentation {
            Picker(label, selection: $selection) {
                ForEach(choices, id: \.value) { choice in
                    Text(counts[choice.value].map { $0 > 0 ? "\(choice.title), \($0)" : choice.title } ?? choice.title).tag(choice.value)
                }
            }
            .pickerStyle(.segmented)
        }
    }
}

/// The one form of an empty list: a symbol, a short title, a sentence, and the action
/// that fills it when there is one.
struct EmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Palette.tertiary)
                .frame(height: 34)
            Text(title).font(TypeScale.headline).foregroundStyle(Palette.text)
            Text(message)
                .font(TypeScale.caption)
                .foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .fixedSize(horizontal: false, vertical: true)
            actions.padding(.top, 6)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
    }
}

extension EmptyState where Actions == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message, actions: { EmptyView() })
    }
}

/// A search field: a magnifier, the text, and a clear button while there is text.
struct SearchField: View {
    @Binding var text: String
    var prompt = "Search"
    var width: CGFloat = 180

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(TypeScale.callout)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.tertiary)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .frame(width: width, height: 26)
        .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous).fill(Palette.hover))
    }
}

/// A small square button with a symbol, for a title bar.
struct ToolbarIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Palette.secondary)
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous).fill(Palette.hover))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A miniature display with the spots the panel can open at, three at the top and three
/// at the bottom. A click on one picks it.
struct PositionPicker: View {
    /// The spots by row, top then bottom, each from left to right: their names and values.
    let spots: [[(title: String, value: String)]]
    @Binding var selection: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(
                colors: [Color.appearance(light: NSColor(srgbRed: 0.79, green: 0.84, blue: 0.93, alpha: 1), dark: NSColor(srgbRed: 0.17, green: 0.21, blue: 0.31, alpha: 1)),
                         Color.appearance(light: NSColor(srgbRed: 0.93, green: 0.83, blue: 0.77, alpha: 1), dark: NSColor(srgbRed: 0.23, green: 0.16, blue: 0.19, alpha: 1))],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            VStack(spacing: 0) {
                Rectangle().fill(Color.white.opacity(0.35)).frame(height: 5)
                Spacer()
            }
            VStack {
                ForEach(spots.indices, id: \.self) { row in
                    if row > 0 { Spacer(minLength: 0) }
                    HStack {
                        ForEach(spots[row].indices, id: \.self) { column in
                            if column > 0 { Spacer(minLength: 0) }
                            spot(spots[row][column])
                        }
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
        .frame(width: 136, height: 84)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.controlStroke, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Position")
    }

    private func spot(_ spot: (title: String, value: String)) -> some View {
        let selected = spot.value == selection
        let shape = RoundedRectangle(cornerRadius: 2.5, style: .continuous)
        return Button { selection = spot.value } label: {
            shape
                .fill(selected ? Palette.paprika : Color.white.opacity(0.6))
                .overlay(shape.strokeBorder(selected ? Color.white.opacity(0.5) : Color.black.opacity(0.1), lineWidth: 0.5))
                .frame(width: 32, height: 19)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(spot.title)
        .accessibilityLabel(spot.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A radio button: an empty ring, or a filled paprika disc with a white dot.
struct RadioMark: View {
    let selected: Bool

    var body: some View {
        ZStack {
            if selected {
                Circle().fill(Palette.paprika)
                Circle().fill(Color.white).frame(width: 6, height: 6)
            } else {
                Circle().fill(Palette.field)
                Circle().strokeBorder(Palette.tertiary, lineWidth: 1)
            }
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }
}

/// A card that leads a page: a large tile, a name with a status pill, a line about it,
/// and a figure on the right with a caption under it.
struct HeroCard<Trailing: View>: View {
    let symbol: String
    let color: TileColor
    let title: String
    let status: String?
    let statusTone: Tone?
    let line: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(alignment: .center, spacing: 14) {
            KindTile(symbol: symbol, color: color, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Palette.text)
                    if let status { StatusPill(text: status, tone: statusTone) }
                }
                Text(line)
                    .font(TypeScale.callout)
                    .foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(16)
        .background(shape.fill(Palette.formGroup))
        .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.03), radius: 2, y: 1)
    }
}

/// A choice shown as a card: a radio button and a name, a badge on the right, and what
/// the choice holds under them. The chosen card has a paprika edge and a light tint.
struct ChoiceCard<Content: View>: View {
    let name: String
    var badge: String?
    var badgeTone: Tone? = .green
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    RadioMark(selected: selected)
                    Text(name).font(TypeScale.headline).foregroundStyle(Palette.text)
                    Spacer(minLength: 4)
                    if let badge { StatusPill(text: badge, tone: badgeTone) }
                }
                // As tall with a badge as without, so the cards' prices line up.
                .frame(height: 20)
                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(Palette.formGroup))
            .background(shape.fill(selected ? Palette.selection.opacity(0.5) : Color.clear))
            .overlay(shape.strokeBorder(selected ? Palette.paprika : Palette.hairline, lineWidth: selected ? 1.5 : 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The column titles of a table, in the label style.
struct TableHeading: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(TypeScale.label)
            .foregroundStyle(Palette.secondary)
            .lineLimit(1)
    }
}

/// The background of a table row: paprika while selected and the table has the
/// keyboard, a neutral tint while selected without it.
struct TableRowBackground: View {
    let selected: Bool
    let focused: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: Radius.button, style: .continuous)
            .fill(selected ? (focused ? Palette.selection : Palette.hover) : Color.clear)
    }
}
