import CoreText
import Foundation
import SwiftUI

/// Bricolage Grotesque, the heading font of stewcli.com, for the headings that carry
/// stew's brand, such as the setup window's. Stew.app ships it in Resources/Fonts
/// (SIL Open Font License, OFL.txt beside it). Outside the app bundle, as in a `swift
/// build` run, it is not registered and the headings fall back to the system font.
enum BrandFont {
    static let family = "Bricolage Grotesque"

    /// Registers the font for this process. Call once, before the first view draws.
    static func register() {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Fonts/BricolageGrotesque.ttf"),
              FileManager.default.fileExists(atPath: url.path) else { return }
        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            Log.append("brand font: cannot register \(url.path): \(error?.takeRetainedValue().localizedDescription ?? "unknown error")")
        }
    }

    /// A heading as stewcli.com sets one: extra bold (800).
    static func heading(size: CGFloat) -> Font {
        .custom(family, size: size).weight(.heavy)
    }

    /// The website's letter spacing for headings, -0.025em.
    static func headingTracking(size: CGFloat) -> CGFloat { -0.025 * size }
}
