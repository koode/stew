import Foundation

/// A color in light mode and in dark mode.
public struct Shade: Equatable, Sendable {
    public var light: RGB
    public var dark: RGB

    public init(light: RGB, dark: RGB) {
        self.light = light
        self.dark = dark
    }

    public init(light: UInt32, dark: UInt32) {
        self.init(light: RGB(hex: light), dark: RGB(hex: dark))
    }

    public func value(dark isDark: Bool) -> RGB { isDark ? dark : light }
}

/// An ink laid over a surface at an opacity, different per appearance: how the panel
/// draws its bars, code boxes and controls, so they also work on glass. Contrast is
/// checked on the color it makes over the panel.
public struct Overlay: Equatable, Sendable {
    public var lightInk: RGB
    public var lightAlpha: Double
    public var darkInk: RGB
    public var darkAlpha: Double

    public init(lightInk: RGB = .black, lightAlpha: Double, darkInk: RGB = .white, darkAlpha: Double) {
        self.lightInk = lightInk
        self.lightAlpha = lightAlpha
        self.darkInk = darkInk
        self.darkAlpha = darkAlpha
    }

    /// The overlay painted on `base`.
    public func over(_ base: RGB, dark isDark: Bool) -> RGB {
        isDark ? darkInk.over(base, alpha: darkAlpha) : lightInk.over(base, alpha: lightAlpha)
    }
}

/// The colors of the floating panel by role. The body is opaque; the other surfaces
/// are overlays on it. ContrastTests checks every text color on every surface here.
public enum PanelColors {
    /// The panel's body, behind everything else.
    public static let body = Shade(light: 0xF8F7F5, dark: 0x201F1E)
    /// Primary text: titles, values, commands.
    public static let text = Shade(light: 0x1C1B1A, dark: 0xF2F1EF)
    /// The default action's fill, white text on it. The top of its gradient; the bottom
    /// is `actionPressed`, also the color while pressed.
    public static let action = Shade(light: 0xCC4820, dark: 0xCC4820)
    public static let actionPressed = Shade(light: 0xBC3F1A, dark: 0xBC3F1A)
    /// The header and the status bar, a step apart from the body.
    public static let bar = Overlay(lightAlpha: 0.03, darkAlpha: 0.04)
    /// The code box: commands, patches and previews.
    public static let well = Overlay(lightAlpha: 0.045, darkInk: .black, darkAlpha: 0.3)
    /// The code box's header, on the code box.
    public static let wellBar = Overlay(lightAlpha: 0.035, darkAlpha: 0.035)
    /// A bordered button that is not the default action.
    public static let control = Overlay(lightInk: .white, lightAlpha: 0.95, darkAlpha: 0.11)
    /// A text field.
    public static let field = Overlay(lightInk: .white, lightAlpha: 1, darkInk: .black, darkAlpha: 0.25)
    /// A grouped list, such as a question's answers.
    public static let group = Overlay(lightInk: .white, lightAlpha: 0.7, darkAlpha: 0.045)
    /// A hovered row, a key cap, a neutral capsule.
    public static let hover = Overlay(lightAlpha: 0.055, darkAlpha: 0.08)
    /// The selected answer: paprika at this opacity.
    public static let selectionLightAlpha = 0.13
    public static let selectionDarkAlpha = 0.22

    /// Every surface text sits on in the panel: the body, the bars, the code box and its
    /// header, a button, a field, a grouped list, a hovered row and a selected one.
    public static func surfaces(dark isDark: Bool) -> [RGB] {
        let panel = body.value(dark: isDark)
        let box = well.over(panel, dark: isDark)
        let paprika = isDark ? Surface.paprikaDark : Surface.paprikaLight
        return [
            panel,
            bar.over(panel, dark: isDark),
            box,
            wellBar.over(box, dark: isDark),
            control.over(panel, dark: isDark),
            field.over(panel, dark: isDark),
            group.over(panel, dark: isDark),
            hover.over(panel, dark: isDark),
            paprika.over(panel, alpha: isDark ? selectionDarkAlpha : selectionLightAlpha),
        ]
    }

    /// The code box in each appearance, which code text sits on. Its header holds only
    /// labels in the secondary ink.
    public static func codeSurface(dark isDark: Bool) -> RGB {
        well.over(body.value(dark: isDark), dark: isDark)
    }
}

/// The colors shell syntax takes in a code box: few hues, each checked against the
/// code box and under the risky part's mark in ContrastTests.
public enum SyntaxColor: CaseIterable, Sendable {
    case flag, string, variable, `operator`, path, comment

    public var shade: Shade {
        switch self {
        case .flag: Shade(light: 0x7B2DB5, dark: 0xD7AEFF)
        case .string: Shade(light: 0x1C6B2E, dark: 0x93DE8C)
        case .variable: Shade(light: 0x7A4E00, dark: 0xF2C66B)
        case .operator: Shade(light: 0xA8361A, dark: 0xFF9C7E)
        case .path: Shade(light: 0x006370, dark: 0x74D8E4)
        // Muted, as text the shell skips; opaque, as an attributed string's color drops
        // the opacity the secondary ink relies on.
        case .comment: Shade(light: 0x5E5C57, dark: 0xA8A6A1)
        }
    }
}

extension ShellToken.Kind {
    /// The color the code box sets this kind in. Nil for the program, which stays in
    /// the primary ink and turns bold.
    public var syntax: SyntaxColor? {
        switch self {
        case .command: nil
        case .flag: .flag
        case .string: .string
        case .variable: .variable
        case .operator: .operator
        case .path: .path
        case .comment: .comment
        }
    }
}

extension RiskBannerLook.Tint {
    /// The tone of text in this tint: the severity word, the pill. Nil for neutral,
    /// which uses the secondary ink.
    public var tone: Tone? {
        switch self {
        case .neutral: nil
        case .green: .green
        case .amber: .amber
        case .orange: .orange
        case .red: .red
        }
    }

    /// The tint's bright hue, for the severity meter's bars, the request tile and the
    /// washes. Not for text.
    public var accent: Shade {
        switch self {
        case .neutral: Shade(light: 0x8E8C88, dark: 0x8E8C88)
        case .green: Shade(light: 0x1FA04F, dark: 0x55D17F)
        case .amber: Shade(light: 0xE6A100, dark: 0xFFCB3D)
        case .orange: Shade(light: 0xF07A12, dark: 0xFFA23F)
        case .red: Shade(light: 0xE0352B, dark: 0xFF6258)
        }
    }

    /// The risk header's wash and the risk surfaces: the bright hue at this opacity over
    /// the panel. A tint of the dark text shade would turn brown in light mode.
    public static let washLightAlpha = 0.15
    public static let washDarkAlpha = 0.17

    /// The wash over the panel's body.
    public func wash(dark isDark: Bool) -> RGB {
        accent.value(dark: isDark).over(PanelColors.body.value(dark: isDark), alpha: isDark ? Self.washDarkAlpha : Self.washLightAlpha)
    }
}

/// The Settings window's surfaces: an opaque content area, the source list beside it,
/// and the grouped forms on the content. Warm like the panel, so the two read as one
/// product.
public enum WindowColors {
    public static let content = Shade(light: 0xFCFBFA, dark: 0x1D1C1B)
    public static let sidebar = Shade(light: 0xF0EEEB, dark: 0x292826)
    public static let group = Shade(light: 0xFFFFFF, dark: 0x272624)
    /// The selected row in the source list, over the sidebar.
    public static let sidebarSelection = Overlay(lightAlpha: 0.075, darkAlpha: 0.1)

    /// Every surface text sits on in the window, for the contrast tests: the content,
    /// a group on it, the sidebar and its selected row, and a selected table row.
    public static func surfaces(dark isDark: Bool) -> [RGB] {
        let paprika = isDark ? Surface.paprikaDark : Surface.paprikaLight
        let selection = isDark ? PanelColors.selectionDarkAlpha : PanelColors.selectionLightAlpha
        let contentShade = content.value(dark: isDark)
        let sidebarShade = sidebar.value(dark: isDark)
        return [
            contentShade,
            group.value(dark: isDark),
            sidebarShade,
            sidebarSelection.over(sidebarShade, dark: isDark),
            paprika.over(contentShade, alpha: selection),
            PanelColors.hover.over(contentShade, dark: isDark),
        ]
    }
}
