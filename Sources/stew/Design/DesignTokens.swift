import AppKit
import SwiftUI
import StewCore

// The design layer's tokens: colors by role, the type scale, spacing and radii. The
// panel, Settings, History, the menu bar popover and setup all draw with these. The
// color values live in StewCore (PanelColors, Tone, SyntaxColor, RiskBannerLook.Tint),
// where ContrastTests checks them; this file turns them into SwiftUI colors that follow
// the appearance.

extension RGB {
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

extension Color {
    /// A color that follows the appearance: `light` in light mode, `dark` in dark mode.
    static func appearance(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

extension Shade {
    var color: Color { .appearance(light: light.nsColor, dark: dark.nsColor) }
}

extension Overlay {
    /// The overlay's ink at its opacity, to lay over the surface under it.
    var color: Color {
        .appearance(light: lightInk.nsColor.withAlphaComponent(lightAlpha), dark: darkInk.nsColor.withAlphaComponent(darkAlpha))
    }
}

/// The colors by role. Use these, not system colors, so every screen shares one set of
/// checked values.
enum Palette {
    /// Titles, values, commands.
    static let text = PanelColors.text.color
    /// Labels, explanations, meta lines. Stronger than the system's secondary label,
    /// which is below 4.5 on a light grey window.
    static let secondary = Color.appearance(
        light: NSColor(white: 0, alpha: Ink.secondaryLightAlpha),
        dark: NSColor(white: 1, alpha: Ink.secondaryDarkAlpha)
    )
    /// Placeholders and disabled controls only, never text to read.
    static let tertiary = Color.appearance(light: NSColor(white: 0, alpha: 0.36), dark: NSColor(white: 1, alpha: 0.4))
    static let hairline = Color.appearance(light: NSColor(white: 0, alpha: 0.085), dark: NSColor(white: 1, alpha: 0.09))
    static let strongHairline = Color.appearance(light: NSColor(white: 0, alpha: 0.13), dark: NSColor(white: 1, alpha: 0.14))

    /// The panel's body.
    static let panel = PanelColors.body.color
    /// The panel's header and status bar, over the body.
    static let bar = PanelColors.bar.color
    /// The code box, over the body, and its header, over the code box.
    static let well = PanelColors.well.color
    static let wellBar = PanelColors.wellBar.color
    /// A bordered button and its edge.
    static let control = PanelColors.control.color
    static let controlStroke = Color.appearance(light: NSColor(white: 0, alpha: 0.14), dark: NSColor(white: 1, alpha: 0.08))
    /// A text field.
    static let field = PanelColors.field.color
    /// A grouped list.
    static let group = PanelColors.group.color
    /// A hovered row, a key cap, a neutral capsule.
    static let hover = PanelColors.hover.color

    /// The brand's paprika, from the app icon and stewcli.com: the default action, the
    /// selected row, the countdown, switches. Never a status.
    static let paprika = Shade(light: Surface.paprikaLight, dark: Surface.paprikaDark).color
    /// Paprika for text and links, checked for contrast.
    static let paprikaText = Tone.paprika.color
    /// Text and marks on a paprika fill, such as a step number in its disc.
    static let onPaprika = Color.white
    /// The default action's fill, which white text reads on.
    static let action = PanelColors.action.color
    static let actionPressed = PanelColors.actionPressed.color
    /// A QR code's card: white in both appearances, since cameras read dark modules on a
    /// light ground, with a faint edge and shadow to lift it off the window.
    static let codeCard = Color.white
    static let codeCardEdge = Color.black.opacity(0.08)
    static let codeCardShadow = Color.black.opacity(0.10)
    /// The selected answer or row.
    static let selection = Color.appearance(
        light: Surface.paprikaLight.nsColor.withAlphaComponent(PanelColors.selectionLightAlpha),
        dark: Surface.paprikaDark.nsColor.withAlphaComponent(PanelColors.selectionDarkAlpha)
    )

    /// A code box's syntax color.
    static func syntax(_ color: SyntaxColor) -> Color { color.shade.color }

    /// A status tone's capsule or surface tint, under text in that tone.
    static func toneFill(_ tone: Tone) -> Color {
        .appearance(light: tone.light.nsColor.withAlphaComponent(Tone.fillAlpha), dark: tone.dark.nsColor.withAlphaComponent(Tone.fillAlpha))
    }
}

extension Tone {
    /// The tone's text color, darker in light mode and lighter in dark mode. Checked
    /// for contrast in ContrastTests.
    var color: Color { Shade(light: light, dark: dark).color }
}

extension RiskBannerLook.Tint {
    /// Text in the tint: the severity word, the risk mark's edge. Neutral is the
    /// secondary ink.
    var ink: Color { tone?.color ?? Palette.secondary }
    /// The bright hue for meters, tiles and marks, never for text.
    var accentColor: Color { accent.color }
    /// The risk header's wash and the tinted Approve, over the panel.
    var washColor: Color {
        .appearance(
            light: accent.light.nsColor.withAlphaComponent(Self.washLightAlpha),
            dark: accent.dark.nsColor.withAlphaComponent(Self.washDarkAlpha)
        )
    }
    /// The risky part's mark in a command.
    var markColor: Color {
        .appearance(
            light: accent.light.nsColor.withAlphaComponent(Surface.riskMarkAlpha),
            dark: accent.dark.nsColor.withAlphaComponent(Surface.riskMarkAlpha)
        )
    }
}

extension Severity {
    /// The tint of a severity: low green, medium amber, high orange, critical red.
    var tint: RiskBannerLook.Tint { RiskBannerLook.tint(self) }

    /// The severity's place on the four-step meter, from 1 to 4.
    var level: Int { (Severity.allCases.firstIndex(of: self) ?? 0) + 1 }
}

/// The type scale: macOS sizes, SF Pro for text and SF Mono for anything the agent runs.
/// Every number that changes (a countdown, a count) adds `.monospacedDigit()`.
enum TypeScale {
    /// The request: "Force-push the rebased main branch".
    static let title = Font.system(size: 15, weight: .semibold)
    /// Session names, group titles.
    static let headline = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 13)
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    /// Inspector values, explanations.
    static let callout = Font.system(size: 12)
    static let caption = Font.system(size: 11)
    static let captionMedium = Font.system(size: 11, weight: .medium)
    /// The kind of request, inspector labels.
    static let label = Font.system(size: 11, weight: .semibold)
    static let mono = Font.system(size: 12, design: .monospaced)
    static let monoSmall = Font.system(size: 11, design: .monospaced)
    /// The large severity word of the risk header.
    static let riskWord = Font.system(size: 30, weight: .bold)
    /// The large countdown beside it.
    static let clock = Font.system(size: 30, weight: .semibold).monospacedDigit()
}

/// Spacing on a 4 pt grid.
enum Spacing {
    /// The panel's side insets.
    static let inset: CGFloat = 16
    /// Between the blocks of a panel's content.
    static let block: CGFloat = 12
    /// Between inspector rows.
    static let row: CGFloat = 7
    static let headerHeight: CGFloat = 50
    static let statusBarHeight: CGFloat = 30
    static let buttonHeight: CGFloat = 28
    /// The inspector's label column, so every value starts at the same x.
    static let labelColumn: CGFloat = 86
}

/// Corner radii.
enum Radius {
    static let panel: CGFloat = 16
    static let group: CGFloat = 9
    static let box: CGFloat = 8
    static let button: CGFloat = 7
    static let chip: CGFloat = 6
    static let keycap: CGFloat = 4
}
