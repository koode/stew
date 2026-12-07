import Foundation

/// The Markdown an agent writes inside its text: links, bold, italic and code. Block
/// syntax (headings, lists, quotes, tables) stays as typed, so an agent cannot restyle
/// the panel, and an image shows as its alt text.
///
/// A link opens only over http or https. Any other scheme shows as plain text, since a
/// custom scheme can start another app. When a link's text does not name its host, the
/// host follows it ("ENG-394 (tracker.example.com)"), so the text cannot hide where the link
/// goes. The Mac and the iPhone both render agent text through this.
public enum InlineMarkdown {
    public struct Run: Equatable, Sendable {
        public var text: String
        public var bold = false
        public var italic = false
        public var code = false
        /// Where a click goes; only ever http or https.
        public var link: URL?
        /// The host shown after a link whose text does not name it.
        public var isHost = false

        public init(text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, link: URL? = nil, isHost: Bool = false) {
            self.text = text
            self.bold = bold
            self.italic = italic
            self.code = code
            self.link = link
            self.isHost = isHost
        }
    }

    private static let options = AttributedString.MarkdownParsingOptions(
        allowsExtendedAttributes: false,
        interpretedSyntax: .inlineOnlyPreservingWhitespace,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    /// The text as styled runs. Text that does not parse comes back as one plain run.
    public static func runs(_ text: String) -> [Run] {
        guard !text.isEmpty else { return [] }
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return [Run(text: text)] }
        var output: [Run] = []
        // The runs of one link, held until it ends, to decide whether its host shows.
        var linkRuns: [Run] = []
        func endLink() {
            guard let url = linkRuns.first?.link else { return }
            output.append(contentsOf: linkRuns)
            let linkText = linkRuns.map(\.text).joined()
            if let host = displayHost(url), !linkText.lowercased().contains(host) {
                output.append(Run(text: " (\(host))", link: url, isHost: true))
            }
            linkRuns = []
        }
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            let piece = Run(
                text: String(parsed[run.range].characters),
                bold: intent.contains(.stronglyEmphasized),
                italic: intent.contains(.emphasized),
                code: intent.contains(.code),
                link: run.link.flatMap(webURL)
            )
            if let link = piece.link {
                if linkRuns.first?.link != link { endLink() }
                linkRuns.append(piece)
            } else {
                endLink()
                output.append(piece)
            }
        }
        endLink()
        return merged(output)
    }

    /// The text as it reads, without the Markdown: for tooltips, lists and notifications.
    public static func plain(_ text: String) -> String {
        runs(text).map(\.text).joined()
    }

    /// The URL, when it is http or https with a host.
    static func webURL(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// "tracker.example.com" for https://www.tracker.example.com/acme: lowercased, without "www.".
    static func displayHost(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Neighbouring runs with the same style joined, so a renderer gets as few as it can.
    private static func merged(_ runs: [Run]) -> [Run] {
        var output: [Run] = []
        for run in runs where !run.text.isEmpty {
            if var last = output.last, last.bold == run.bold, last.italic == run.italic, last.code == run.code, last.link == run.link, last.isHost == run.isHost {
                last.text += run.text
                output[output.count - 1] = last
            } else {
                output.append(run)
            }
        }
        return output
    }
}
