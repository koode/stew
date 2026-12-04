import SwiftUI

/// The pot from the app icon on its 32-unit grid (y grows downward): three wisps of
/// steam, the lid, the body and two handles. The same drawing as `drawPot` in
/// scripts/make-icon.swift, which makes the icon: change both together.
struct PotGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (column, top) in [(CGFloat(11), CGFloat(4.5)), (16, 3.5), (21, 4.5)] {
            var wisp = Path()
            wisp.move(to: CGPoint(x: column, y: top))
            wisp.addCurve(
                to: CGPoint(x: column, y: top + 4.2),
                control1: CGPoint(x: column - 1.2, y: top + 1.4),
                control2: CGPoint(x: column + 1.2, y: top + 2.6)
            )
            path.addPath(wisp.strokedPath(StrokeStyle(lineWidth: 1.8, lineCap: .round)))
        }
        path.addRoundedRect(in: CGRect(x: 3, y: 12, width: 26, height: 3.4), cornerSize: CGSize(width: 1.7, height: 1.7))
        // The body starts under the lid's rim, so no seam shows between them.
        var body = Path()
        body.move(to: CGPoint(x: 5.5, y: 14.6))
        body.addLine(to: CGPoint(x: 26.5, y: 14.6))
        body.addArc(tangent1End: CGPoint(x: 26.5, y: 28), tangent2End: CGPoint(x: 5.5, y: 28), radius: 6.5)
        body.addArc(tangent1End: CGPoint(x: 5.5, y: 28), tangent2End: CGPoint(x: 5.5, y: 14.6), radius: 6.5)
        body.closeSubpath()
        path.addPath(body)
        for handleX in [CGFloat(1), 27] {
            path.addRoundedRect(in: CGRect(x: handleX, y: 17, width: 4, height: 2.6), cornerSize: CGSize(width: 1.3, height: 1.3))
        }
        let scale = min(rect.width, rect.height) / 32
        let offsetX = rect.minX + (rect.width - 32 * scale) / 2
        let offsetY = rect.minY + (rect.height - 32 * scale) / 2
        return path.applying(CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: offsetX, y: offsetY)))
    }
}

/// A pot's body: square under the lid, rounded at the bottom.
struct PotBody: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path { Self.path(rect, radius: radius) }

    static func path(_ frame: CGRect, radius: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: frame.minX, y: frame.minY))
        path.addLine(to: CGPoint(x: frame.maxX, y: frame.minY))
        path.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: frame.maxX - radius, y: frame.maxY), control: CGPoint(x: frame.maxX, y: frame.maxY))
        path.addLine(to: CGPoint(x: frame.minX + radius, y: frame.maxY))
        path.addQuadCurve(to: CGPoint(x: frame.minX, y: frame.maxY - radius), control: CGPoint(x: frame.minX, y: frame.maxY))
        path.closeSubpath()
        return path
    }
}

/// stew's mark: the app icon itself, a paprika tile with a dark edge and a hard shadow
/// down and to the right, and the cream pot. Drawn with the geometry of `drawMacIcon` in
/// scripts/make-icon.swift, on its 830-unit square (the 800-unit tile plus the 30-unit
/// shadow). `flat` draws the tile without the dark edge and hard shadow, rounded and
/// shaded like a `KindTile` so it sits in a row of them, with the pot at 620 of 1024
/// units as on the iPhone icon (`drawPhoneIcon`).
/// Grey while stew is paused, like the menu bar icon.
struct StewMark: View {
    var size: CGFloat = 20
    var paused = false
    var flat = false

    private static let paprika = Color(.sRGB, red: 0xE4 / 255, green: 0x57 / 255, blue: 0x2E / 255)
    private static let edge = Color(.sRGB, red: 0x2A / 255, green: 0x1A / 255, blue: 0x12 / 255)

    var body: some View {
        Group {
            if flat { flatTile } else { iconTile }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .saturation(paused ? 0 : 1)
        .accessibilityElement()
        .accessibilityLabel("stew")
    }

    private var flatTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * KindTile.cornerShare, style: .continuous)
                .fill(Self.paprika)
                .shadow(color: KindTile.shadowColor(Self.paprika), radius: 1.5, y: 1)
            PotGlyph()
                .fill(Color(nsColor: StatusIcon.cream))
                .frame(width: size * 620 / 1024, height: size * 620 / 1024)
        }
    }

    private var iconTile: some View {
        let unit = size / 830
        let tile = RoundedRectangle(cornerRadius: 180 * unit, style: .circular)
        return ZStack(alignment: .topLeading) {
            tile.fill(Self.edge)
                .frame(width: 800 * unit, height: 800 * unit)
                .offset(x: 30 * unit, y: 30 * unit)
            tile.fill(Self.edge)
                .frame(width: 800 * unit, height: 800 * unit)
            RoundedRectangle(cornerRadius: 154 * unit, style: .circular)
                .fill(Self.paprika)
                .frame(width: 748 * unit, height: 748 * unit)
                .offset(x: 26 * unit, y: 26 * unit)
            PotGlyph()
                .fill(Color(nsColor: StatusIcon.cream))
                .frame(width: 540 * unit, height: 540 * unit)
                .offset(x: 130 * unit, y: 130 * unit)
        }
    }
}
