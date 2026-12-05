import CoreGraphics

/// The height of the preview box under a question's answers. The box fits the tallest of
/// the answers' previews, whichever answer it shows: pointing at an answer changes the
/// preview but does not measure the panel again, so a box that grew for a taller preview
/// would squeeze the answers above it.
public enum PreviewBoxHeight {
    /// The height of a preview line: tight, so box-drawing characters touch.
    public static let lineHeight: CGFloat = 14
    /// The box for an answer without a preview, which shows the answer's label and
    /// description instead, and the least any box gets.
    public static let minimum: CGFloat = 96
    /// The most a box gets; more lines scroll.
    public static let maximum: CGFloat = 240
    /// The most in a panel taller than the screen, which caps its long sections.
    public static let maximumHeightLimited: CGFloat = 120
    /// Above and below the lines.
    static let padding: CGFloat = 20

    /// `previews` holds each answer's preview, nil for an answer without one.
    public static func height(previews: [String?], heightLimited: Bool) -> CGFloat {
        let tallest = previews.compactMap { $0 }.map { preview in
            CGFloat(preview.split(separator: "\n", omittingEmptySubsequences: false).count) * lineHeight + padding
        }.max() ?? minimum
        return min(max(tallest, minimum), heightLimited ? maximumHeightLimited : maximum)
    }
}
