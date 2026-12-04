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

    /// A heading as stewcli.com sets one: extra bold (800), at the optical size of its
    /// point size, as a browser picks it. CoreText would otherwise use the font's default
    /// optical size, 96 pt, whose letters sit too close at heading sizes.
    static func heading(size: CGFloat) -> Font {
        let variations: [NSNumber: NSNumber] = [
            NSNumber(value: axis("wght")): 800,
            NSNumber(value: axis("opsz")): NSNumber(value: Double(size)),
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: family,
            kCTFontVariationAttribute: variations,
        ] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        // Without the bundled font, CoreText falls back to another family: use the system
        // font's heaviest weight instead.
        guard CTFontCopyFamilyName(font) as String == family else { return .system(size: size, weight: .heavy) }
        return Font(font)
    }

    /// A variation axis's four-letter tag as the number CoreText keys it by.
    private static func axis(_ tag: String) -> UInt32 {
        tag.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    /// The website's letter spacing for headings, -0.025em.
    static func headingTracking(size: CGFloat) -> CGFloat { -0.025 * size }
}
