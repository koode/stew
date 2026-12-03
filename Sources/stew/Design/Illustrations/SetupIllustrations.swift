import AppKit
import SwiftUI
import StewCore

/// A fixed color for the illustrations, the same in light and dark.
private func fixed(_ hex: UInt32, _ alpha: Double = 1) -> Color {
    Color(nsColor: RGB(hex: hex).nsColor.withAlphaComponent(alpha))
}

/// A color for the illustrations that is darker in dark mode.
private func dynamic(_ light: UInt32, _ dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
    .appearance(light: RGB(hex: light).nsColor.withAlphaComponent(lightAlpha), dark: RGB(hex: dark).nsColor.withAlphaComponent(darkAlpha))
}

/// The drawing on the left of the setup window for each step, on the paprika backdrop.
/// Drawn on a 300 × 460 canvas and centered in the space it gets.
struct SetupIllustration: View {
    let step: SetupStep
    /// The sample request of the Try it step, drawn with the panel's own views.
    var sample: Coordinator?

    static let canvas = CGSize(width: 300, height: 460)

    var body: some View {
        // Drawings only, except Try it's sample panel, which VoiceOver reads as one.
        ZStack {
            HeroBackdrop().accessibilityHidden(true)
            Group {
                switch step {
                case .welcome: WelcomeIllustration().accessibilityHidden(true)
                case .agents: AgentsIllustration().accessibilityHidden(true)
                case .tryIt: TryItIllustration(sample: sample)
                case .phone: PhoneIllustration().accessibilityHidden(true)
                case .done: DoneIllustration().accessibilityHidden(true)
                }
            }
            .frame(width: Self.canvas.width, height: Self.canvas.height)
        }
    }
}

/// The warm paprika backdrop: a gradient with a soft glow and a few grains of spice.
struct HeroBackdrop: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LinearGradient(colors: [dynamic(0xF4805A, 0xC4502A), dynamic(0xD9461C, 0x82270F)], startPoint: .top, endPoint: .bottom)
                RadialGradient(
                    colors: [dynamic(0xFFC59E, 0xFF9A66, lightAlpha: 0.55, darkAlpha: 0.35), .clear],
                    center: UnitPoint(x: 0.5, y: 0.62), startRadius: 4, endRadius: 200
                )
                // Placed by hand, as fractions of the backdrop.
                ForEach(Array(Self.grains.enumerated()), id: \.offset) { _, grain in
                    Circle()
                        .fill(Color.white.opacity(grain.opacity))
                        .frame(width: grain.size, height: grain.size)
                        .position(x: grain.x * geometry.size.width, y: grain.y * geometry.size.height)
                }
            }
        }
    }

    private static let grains: [(x: CGFloat, y: CGFloat, opacity: Double, size: CGFloat)] = [
        (0.11, 0.1, 0.18, 4), (0.87, 0.08, 0.14, 3), (0.19, 0.42, 0.12, 3), (0.83, 0.36, 0.16, 5),
        (0.1, 0.66, 0.1, 3), (0.9, 0.6, 0.12, 4), (0.5, 0.06, 0.1, 3), (0.7, 0.19, 0.1, 2.5),
        (0.31, 0.24, 0.12, 2.5), (0.94, 0.82, 0.1, 3), (0.07, 0.86, 0.12, 4),
    ]
}

/// The stew pot drawn large: a cream body with shading, the paprika band, a rim,
/// handles, and a soft shadow under it.
struct PotIllustration: View {
    var width: CGFloat = 150

    var body: some View {
        let unit = width / 150
        ZStack {
            Ellipse()
                .fill(RadialGradient(colors: [Color.black.opacity(0.28), Color.black.opacity(0)], center: .center, startRadius: 0, endRadius: 80 * unit))
                .frame(width: 170 * unit, height: 22 * unit)
                .offset(y: 54 * unit)
            HStack(spacing: 112 * unit) {
                Capsule().fill(fixed(0xF3DFCB)).frame(width: 22 * unit, height: 14 * unit)
                Capsule().fill(fixed(0xE9CDB3)).frame(width: 22 * unit, height: 14 * unit)
            }
            .offset(y: -6 * unit)
            PotBody(radius: 34 * unit)
                .fill(LinearGradient(colors: [fixed(0xFFF8EF), fixed(0xF4E2CF)], startPoint: .leading, endPoint: .trailing))
                .overlay(PotBody(radius: 34 * unit).fill(LinearGradient(colors: [.clear, fixed(0xC9876A, 0.25)], startPoint: .top, endPoint: .bottom)))
                .frame(width: 118 * unit, height: 82 * unit)
                .offset(y: 12 * unit)
            Capsule()
                .fill(Color.white.opacity(0.7))
                .frame(width: 6 * unit, height: 36 * unit)
                .offset(x: -42 * unit, y: 10 * unit)
            Rectangle()
                .fill(LinearGradient(colors: [fixed(0xE4572E, 0.9), fixed(0xC8441F, 0.9)], startPoint: .top, endPoint: .bottom))
                .frame(width: 118 * unit, height: 8 * unit)
                .offset(y: 4 * unit)
            Capsule()
                .fill(LinearGradient(colors: [fixed(0xFFFBF5), fixed(0xEFD9C3)], startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().strokeBorder(fixed(0xC9876A, 0.35), lineWidth: 0.75))
                .frame(width: 138 * unit, height: 16 * unit)
                .offset(y: -28 * unit)
        }
        .frame(width: 160 * unit, height: 120 * unit)
    }
}

/// Steam rising in three soft S-curves.
struct Steam: View {
    var height: CGFloat = 90
    var width: CGFloat = 110

    var body: some View {
        Canvas { context, size in
            for (index, column) in [0.3, 0.5, 0.7].enumerated() {
                var wisp = Path()
                let originX = size.width * column
                let top = size.height * (index == 1 ? 0.0 : 0.16)
                let bottom = size.height
                let span = (bottom - top) / 2
                let sway: CGFloat = 10
                wisp.move(to: CGPoint(x: originX, y: bottom))
                wisp.addCurve(to: CGPoint(x: originX, y: bottom - span), control1: CGPoint(x: originX - sway, y: bottom - span * 0.35), control2: CGPoint(x: originX + sway, y: bottom - span * 0.65))
                wisp.addCurve(to: CGPoint(x: originX, y: top), control1: CGPoint(x: originX - sway, y: bottom - span * 1.35), control2: CGPoint(x: originX + sway, y: bottom - span * 1.65))
                context.stroke(
                    wisp,
                    with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(0.75)]), startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom)),
                    style: StrokeStyle(lineWidth: 5, lineCap: .round)
                )
            }
        }
        .frame(width: width, height: height)
    }
}

/// A tiny panel: the kind's tile and two lines of text.
struct MiniPanel: View {
    let symbol: String
    let tile: TileColor
    var lineWidths: [CGFloat] = [64, 42]

    var body: some View {
        HStack(spacing: 8) {
            KindTile(symbol: symbol, color: tile, size: 22)
            MiniLines(widths: lineWidths)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(fixed(0xFFFCF8)))
        .shadow(color: fixed(0x5A1C08, 0.3), radius: 8, y: 5)
    }
}

/// Two lines of text as bars: a darker title over a lighter detail.
private struct MiniLines: View {
    let widths: [CGFloat]
    var ink: UInt32 = 0x2B2420

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Capsule().fill(fixed(ink, 0.75)).frame(width: widths[0], height: 5)
            Capsule().fill(fixed(ink, 0.28)).frame(width: widths[1], height: 4)
        }
    }
}

/// A dotted line from one point to another, bowed by a control point: the link between
/// stew and where its requests go.
private struct DottedLink: View {
    let from: CGPoint
    let to: CGPoint
    let control: CGPoint

    var body: some View {
        Path { path in
            path.move(to: from)
            path.addQuadCurve(to: to, control: control)
        }
        .stroke(Color.white.opacity(0.75), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.1, 6]))
    }
}

/// stew's mark large, with a light ring so it stands out on the backdrop.
private struct HeroMark: View {
    var size: CGFloat = 46

    var body: some View {
        StewMark(size: size)
            .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).strokeBorder(Color.white.opacity(0.5), lineWidth: 1.5))
            .shadow(color: fixed(0x5A1C08, 0.35), radius: 10, y: 6)
    }
}

/// Welcome: the pot simmering, with requests rising out of the steam.
private struct WelcomeIllustration: View {
    var body: some View {
        VStack(spacing: -34) {
            ZStack(alignment: .bottom) {
                Steam(height: 170)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                MiniPanel(symbol: "hand.raised.fill", tile: .paprika, lineWidths: [62, 40])
                    .rotationEffect(.degrees(-7))
                    .offset(x: -48, y: -150)
                MiniPanel(symbol: "questionmark.bubble.fill", tile: .violet, lineWidths: [54, 36])
                    .rotationEffect(.degrees(6))
                    .offset(x: 52, y: -104)
                MiniPanel(symbol: RequestKind.needs.symbol, tile: RequestKind.needs.tile, lineWidths: [48, 30])
                    .rotationEffect(.degrees(-3))
                    .scaleEffect(0.9)
                    .offset(x: -34, y: -52)
            }
            .frame(height: 210)
            .zIndex(1)
            PotIllustration(width: 150)
        }
        .offset(y: 24)
    }
}

/// A terminal window with an agent at work.
private struct TerminalIllustration: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { hex in
                    Circle().fill(fixed(hex)).frame(width: 7, height: 7)
                }
            }
            .padding(10)
            VStack(alignment: .leading, spacing: 7) {
                TerminalLine(prompt: true, widths: [(70, 0xF4E9E1)])
                TerminalLine(widths: [(40, 0x8C8480), (64, 0x8C8480)])
                TerminalLine(widths: [(28, 0x7FD39A), (80, 0xC9C1BB)])
                TerminalLine(widths: [(52, 0x8C8480)])
                TerminalLine(prompt: true, widths: [(44, 0xF4E9E1)], cursor: true)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
        }
        .frame(width: 210, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(fixed(0x241F1D)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .shadow(color: fixed(0x5A1C08, 0.4), radius: 14, y: 8)
    }
}

private struct TerminalLine: View {
    var prompt = false
    let widths: [(CGFloat, UInt32)]
    var cursor = false

    var body: some View {
        HStack(spacing: 5) {
            if prompt {
                Text(">").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(fixed(0xF26A42))
            }
            ForEach(Array(widths.enumerated()), id: \.offset) { _, segment in
                Capsule().fill(fixed(segment.1)).frame(width: segment.0, height: 5)
            }
            if cursor {
                Rectangle().fill(fixed(0xF4E9E1)).frame(width: 6, height: 10)
            }
        }
        .frame(height: 10)
    }
}

/// Agents: a terminal with an agent at work, a request leaving it, and a dotted line
/// down to stew.
private struct AgentsIllustration: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            DottedLink(from: CGPoint(x: 190, y: 250), to: CGPoint(x: 150, y: 344), control: CGPoint(x: 176, y: 318))
            TerminalIllustration()
                .offset(x: 30, y: 70)
            MiniPanel(symbol: "hand.raised.fill", tile: .paprika, lineWidths: [70, 44])
                .rotationEffect(.degrees(4))
                .offset(x: 118, y: 186)
            HeroMark()
                .offset(x: 127, y: 352)
        }
        .frame(width: SetupIllustration.canvas.width, height: SetupIllustration.canvas.height, alignment: .topLeading)
    }
}

/// A key cap drawn large, raised, with a lit top edge.
private struct HeroKey: View {
    let symbol: String
    var width: CGFloat = 52

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack {
            // The key's side, a few points below its top.
            shape.fill(fixed(0xD8C3AF)).offset(y: 4)
            shape
                .fill(LinearGradient(colors: [fixed(0xFFFCF8), fixed(0xF1E4D6)], startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(Color.white.opacity(0.8), lineWidth: 0.75))
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(fixed(0x5B4A40))
        }
        .frame(width: width, height: 48)
        .shadow(color: fixed(0x5A1C08, 0.35), radius: 8, y: 6)
    }
}

/// Try it: the sample request in the panel, drawn with the panel's own views, and the
/// two keys that approve it.
private struct TryItIllustration: View {
    var sample: Coordinator?

    var body: some View {
        VStack(spacing: 30) {
            if let sample, let item = sample.current {
                let width = RootView.width(for: item)
                let scale: CGFloat = 0.5
                ItemCard(item: item, coordinator: sample, interactive: false)
                    .frame(width: width, alignment: .leading)
                    .environment(\.panelTextWidth, width - 2 * Spacing.inset)
                    .modifier(PanelBackground(glass: false))
                    .fixedSize()
                    .allowsHitTesting(false)
                    .scaleEffect(scale)
                    .frame(width: width * scale, height: 132)
                    .shadow(color: fixed(0x5A1C08, 0.35), radius: 14, y: 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("A sample of the panel")
            }
            HStack(spacing: 12) {
                HeroKey(symbol: "command")
                HeroKey(symbol: "return", width: 72)
            }
            .accessibilityHidden(true)
        }
        .offset(y: 6)
    }
}

/// iPhone: a phone with a request and its two buttons, linked to stew by a dotted line.
private struct PhoneIllustration: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            DottedLink(from: CGPoint(x: 92, y: 340), to: CGPoint(x: 150, y: 286), control: CGPoint(x: 100, y: 290))
            phone
                .offset(x: 112, y: 64)
            HeroMark()
                .offset(x: 46, y: 344)
        }
        .frame(width: SetupIllustration.canvas.width, height: SetupIllustration.canvas.height, alignment: .topLeading)
    }

    private var phone: some View {
        let body = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let screen = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return ZStack(alignment: .top) {
            body.fill(fixed(0x241F1D))
            screen
                .fill(LinearGradient(colors: [fixed(0xFFF8F1), fixed(0xF6E9DD)], startPoint: .top, endPoint: .bottom))
                .padding(6)
            Capsule().fill(fixed(0x241F1D)).frame(width: 40, height: 11).padding(.top, 12)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    KindTile(symbol: "hand.raised.fill", color: .paprika, size: 22)
                    MiniLines(widths: [58, 36])
                }
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(fixed(0x2B2420, 0.18)).frame(width: 96, height: 4)
                    Capsule().fill(fixed(0x2B2420, 0.18)).frame(width: 80, height: 4)
                    Capsule().fill(fixed(0x2B2420, 0.18)).frame(width: 88, height: 4)
                }
                Spacer(minLength: 0)
                VStack(spacing: 6) {
                    Capsule().fill(LinearGradient(colors: [fixed(0xF5784A), fixed(0xDB4A22)], startPoint: .top, endPoint: .bottom)).frame(height: 22)
                    Capsule().fill(fixed(0x2B2420, 0.1)).frame(height: 22)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 40)
            .padding(.bottom, 22)
        }
        .frame(width: 128, height: 248)
        .shadow(color: fixed(0x5A1C08, 0.4), radius: 14, y: 8)
    }
}

/// Done: the menu bar with stew's icon, and the list it opens.
private struct DoneIllustration: View {
    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            menuBar
            popover
                .padding(.trailing, 22)
        }
        .frame(width: 252)
        .offset(y: -14)
    }

    private var menuBar: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            ZStack(alignment: .topTrailing) {
                StewMark(size: 18)
                    .padding(5)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.65)))
                Text("2")
                    .font(.system(size: 9, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .frame(minWidth: 14, minHeight: 14)
                    .background(Circle().fill(fixed(0xDB4A22)))
                    .offset(x: 5, y: -4)
            }
            ForEach([18, 22, 34] as [CGFloat], id: \.self) { width in
                Capsule().fill(fixed(0x2B2420, 0.4)).frame(width: width, height: 6)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fixed(0xFFF8F1, 0.85)))
        .shadow(color: fixed(0x5A1C08, 0.25), radius: 8, y: 4)
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                StewMark(size: 16)
                Capsule().fill(fixed(0x2B2420, 0.75)).frame(width: 34, height: 5)
            }
            Rectangle().fill(fixed(0x2B2420, 0.1)).frame(height: 1)
            row(symbol: "hand.raised.fill", tile: .paprika, widths: [82, 52], clock: true)
            row(symbol: "questionmark.bubble.fill", tile: .violet, widths: [70, 40], clock: false)
            row(symbol: RequestKind.needs.symbol, tile: RequestKind.needs.tile, widths: [76, 34], clock: false)
        }
        .padding(14)
        .frame(width: 196, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(fixed(0xFFFCF8)))
        .shadow(color: fixed(0x5A1C08, 0.35), radius: 14, y: 8)
    }

    private func row(symbol: String, tile: TileColor, widths: [CGFloat], clock: Bool) -> some View {
        HStack(spacing: 8) {
            KindTile(symbol: symbol, color: tile, size: 22)
            MiniLines(widths: widths)
            Spacer(minLength: 0)
            if clock {
                Circle()
                    .trim(from: 0, to: 0.7)
                    .stroke(fixed(0xE4572E), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 12, height: 12)
            }
        }
    }
}
