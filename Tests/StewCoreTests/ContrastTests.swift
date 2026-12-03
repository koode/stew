import Foundation
import Testing
@testable import StewCore

struct ContrastTests {
    @Test func theRatioMatchesWCAG() {
        #expect(abs(RGB.contrast(.black, .white) - 21) < 0.01)
        #expect(abs(RGB.contrast(RGB(hex: 0x777777), .white) - 4.48) < 0.01)
    }

    private let lightSurfaces = Surface.all(dark: false)
    private let darkSurfaces = Surface.all(dark: true)

    @Test func everyToneReadsOnItsCapsuleInBothAppearances() {
        for tone in Tone.allCases {
            for (text, surfaces) in [(tone.light, lightSurfaces), (tone.dark, darkSurfaces)] {
                for surface in surfaces {
                    let capsule = text.over(surface, alpha: Tone.fillAlpha)
                    let ratio = RGB.contrast(text, capsule)
                    #expect(ratio >= 4.5, Comment(rawValue: "\(tone) on \(capsule): \(ratio)"))
                }
            }
        }
    }

    @Test func secondaryTextReadsOnEverySurface() {
        for surface in lightSurfaces {
            let text = RGB.black.over(surface, alpha: Ink.secondaryLightAlpha)
            #expect(RGB.contrast(text, surface) >= 4.5)
            // A neutral capsule: the secondary color itself at the fill opacity.
            #expect(RGB.contrast(text, text.over(surface, alpha: Tone.fillAlpha)) >= 4.5)
        }
        for surface in darkSurfaces {
            let text = RGB.white.over(surface, alpha: Ink.secondaryDarkAlpha)
            #expect(RGB.contrast(text, surface) >= 4.5)
            #expect(RGB.contrast(text, text.over(surface, alpha: Tone.fillAlpha)) >= 4.5)
        }
    }

    /// The system colors stew used before: most are below 4.5 on their own capsule.
    @Test func theSystemBlueFailedOnWhite() {
        let systemBlue = RGB(hex: 0x0088FF)
        #expect(RGB.contrast(systemBlue, systemBlue.over(.white, alpha: Tone.fillAlpha)) < 4.5)
    }
}

struct CommandColorTests {
    @Test func everySyntaxColorReadsInTheCodeBox() {
        for color in SyntaxColor.allCases {
            for dark in [false, true] {
                let box = PanelColors.codeSurface(dark: dark)
                let ratio = RGB.contrast(color.shade.value(dark: dark), box)
                #expect(ratio >= 4.5, Comment(rawValue: "\(color) on \(box): \(ratio)"))
            }
        }
    }

    @Test func thePrimaryInkReadsInTheCodeBox() {
        for dark in [false, true] {
            #expect(RGB.contrast(PanelColors.text.value(dark: dark), PanelColors.codeSurface(dark: dark)) >= 7)
        }
    }

    /// The risky part's mark goes under the colors: each still reads on it, in every
    /// tint the risk header uses.
    @Test func everySyntaxColorReadsOnTheRiskMark() {
        let tints: [RiskBannerLook.Tint] = [.green, .amber, .orange, .red, .neutral]
        for color in SyntaxColor.allCases {
            for tint in tints {
                for dark in [false, true] {
                    let marked = tint.accent.value(dark: dark).over(PanelColors.codeSurface(dark: dark), alpha: Surface.riskMarkAlpha)
                    let ratio = RGB.contrast(color.shade.value(dark: dark), marked)
                    #expect(ratio >= 3, Comment(rawValue: "\(color) on a \(tint) mark: \(ratio)"))
                    #expect(RGB.contrast(PanelColors.text.value(dark: dark), marked) >= 4.5)
                }
            }
        }
    }
}

struct PanelColorTests {
    private func secondary(on surface: RGB, dark: Bool) -> RGB {
        dark ? RGB.white.over(surface, alpha: Ink.secondaryDarkAlpha) : RGB.black.over(surface, alpha: Ink.secondaryLightAlpha)
    }

    @Test func primaryAndSecondaryTextReadOnEveryPanelSurface() {
        for dark in [false, true] {
            for surface in PanelColors.surfaces(dark: dark) {
                let primary = RGB.contrast(PanelColors.text.value(dark: dark), surface)
                #expect(primary >= 7, Comment(rawValue: "primary on \(surface): \(primary)"))
                let muted = RGB.contrast(secondary(on: surface, dark: dark), surface)
                #expect(muted >= 4.5, Comment(rawValue: "secondary on \(surface): \(muted)"))
            }
        }
    }

    /// Status text: a pill's tone on its tinted capsule, on every panel surface.
    @Test func everyToneReadsOnItsCapsuleInThePanel() {
        for tone in Tone.allCases {
            for dark in [false, true] {
                let text = dark ? tone.dark : tone.light
                for surface in PanelColors.surfaces(dark: dark) {
                    let capsule = text.over(surface, alpha: Tone.fillAlpha)
                    let ratio = RGB.contrast(text, capsule)
                    #expect(ratio >= 4.5, Comment(rawValue: "\(tone) on \(capsule): \(ratio)"))
                }
            }
        }
    }

    /// The risk header and the risk surfaces: the severity word, the text and the muted
    /// text all read on the wash of their own tint.
    @Test func textReadsOnEveryRiskWash() {
        let tints: [RiskBannerLook.Tint] = [.neutral, .green, .amber, .orange, .red]
        for tint in tints {
            for dark in [false, true] {
                let wash = tint.wash(dark: dark)
                let word = tint.tone.map { dark ? $0.dark : $0.light } ?? secondary(on: wash, dark: dark)
                #expect(RGB.contrast(word, wash) >= 4.5, Comment(rawValue: "\(tint) word on its wash"))
                #expect(RGB.contrast(PanelColors.text.value(dark: dark), wash) >= 7)
                #expect(RGB.contrast(secondary(on: wash, dark: dark), wash) >= 4.5)
                // The tinted Approve button: its label in the tone on the wash's capsule.
                if let tone = tint.tone {
                    let text = dark ? tone.dark : tone.light
                    let button = tint.accent.value(dark: dark).over(PanelColors.body.value(dark: dark), alpha: dark ? RiskBannerLook.Tint.washDarkAlpha : RiskBannerLook.Tint.washLightAlpha)
                    #expect(RGB.contrast(text, button) >= 4.5, Comment(rawValue: "\(tint) button"))
                }
            }
        }
    }

    /// White on the filled default action, in both appearances. The fill is a deeper
    /// paprika than the brand's, which white reads on only as large text.
    @Test func whiteReadsOnTheDefaultAction() {
        for dark in [false, true] {
            for fill in [PanelColors.action.value(dark: dark), PanelColors.actionPressed.value(dark: dark)] {
                #expect(RGB.contrast(.white, fill) >= 4.5, Comment(rawValue: "white on \(fill)"))
            }
        }
    }
}

struct WindowColorTests {
    @Test func textAndPillsReadOnEveryWindowSurface() {
        for dark in [false, true] {
            for surface in WindowColors.surfaces(dark: dark) {
                let primary = RGB.contrast(PanelColors.text.value(dark: dark), surface)
                #expect(primary >= 7, Comment(rawValue: "primary on \(surface): \(primary)"))
                let secondary = dark ? RGB.white.over(surface, alpha: Ink.secondaryDarkAlpha) : RGB.black.over(surface, alpha: Ink.secondaryLightAlpha)
                #expect(RGB.contrast(secondary, surface) >= 4.5, Comment(rawValue: "secondary on \(surface)"))
                #expect(RGB.contrast(secondary, secondary.over(surface, alpha: Tone.fillAlpha)) >= 4.5)
                for tone in Tone.allCases {
                    let text = dark ? tone.dark : tone.light
                    let ratio = RGB.contrast(text, text.over(surface, alpha: Tone.fillAlpha))
                    #expect(ratio >= 4.5, Comment(rawValue: "\(tone) on \(surface): \(ratio)"))
                }
            }
        }
    }
}
