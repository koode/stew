import SwiftUI

/// The pot from the app icon as a shape on a 32-unit canvas: three wisps of steam, the
/// lid, the body and two handles.
struct PotGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (column, top) in [(CGFloat(11), CGFloat(6.5)), (16, 4.5), (21, 6.5)] {
            var wisp = Path()
            let bottom: CGFloat = 12.5
            let third = (bottom - top) / 3
            wisp.move(to: CGPoint(x: column, y: top))
            wisp.addCurve(
                to: CGPoint(x: column, y: bottom),
                control1: CGPoint(x: column - 1.8, y: top + third),
                control2: CGPoint(x: column + 1.8, y: top + 2 * third)
            )
            path.addPath(wisp.strokedPath(StrokeStyle(lineWidth: 2, lineCap: .round)))
        }
        path.addRoundedRect(in: CGRect(x: 4, y: 15, width: 24, height: 4), cornerSize: CGSize(width: 2, height: 2))
        path.addPath(PotBody.path(CGRect(x: 6, y: 18, width: 20, height: 10), radius: 6))
        path.addRoundedRect(in: CGRect(x: 2, y: 20, width: 4.5, height: 4), cornerSize: CGSize(width: 1.5, height: 1.5))
        path.addRoundedRect(in: CGRect(x: 25.5, y: 20, width: 4.5, height: 4), cornerSize: CGSize(width: 1.5, height: 1.5))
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

/// stew's mark: the cream pot on a paprika tile, as in the app icon. Grey while stew is
/// paused, like the menu bar icon.
struct StewMark: View {
    var size: CGFloat = 20
    var paused = false

    var body: some View {
        let color = paused ? TileColor.graphite : TileColor.paprika
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        shape
            .fill(LinearGradient(colors: [Color(nsColor: color.top.nsColor), Color(nsColor: color.bottom.nsColor)], startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.35), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
            .overlay(
                PotGlyph()
                    .fill(Color(nsColor: StatusIcon.cream), style: FillStyle(eoFill: false))
                    .padding(size * 0.14)
            )
            .frame(width: size, height: size)
            .shadow(color: Color(nsColor: color.bottom.nsColor).opacity(0.28), radius: 1.5, y: 1)
            .accessibilityLabel("stew")
    }
}
