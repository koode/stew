import AppKit
import SwiftUI
import StewCore

/// A code box: a header naming what the code is, with Copy (and Show secrets when the
/// code has any), then the code in SF Mono. Shell gets syntax colors and a `$` prompt
/// with a hanging indent; a Codex patch or a unified diff shows as a diff.
struct CommandBox: View {
    let command: String
    /// The header's name: "Command", "Code", "Patch", a needs command's own label.
    var label: String = "Command"
    /// The part the risk check found risky, marked where it sits in the command.
    var highlight: String? = nil
    /// The risk's tint, so the mark matches the risk header.
    var highlightTint: RiskBannerLook.Tint = .orange
    /// Colors the command as shell. Off for code and for another tool's input.
    var shell = true
    /// Off inside a section that scrolls as a whole, so a long command does not scroll
    /// inside the scrolling section.
    var scrolls = true
    /// For a code that is a secret as a whole, such as a pairing code, shown to be
    /// copied: it shows as it is, and Copy keeps it off clipboard managers and clears it
    /// after a minute.
    var concealed = false
    /// One line, shortened in the middle: for a command whose whole text is in another
    /// box above it, and that is there to be copied.
    var oneLine = false
    /// A link to the code, for a Share button next to Copy: AirDrop, Messages, Mail.
    var shareLink: URL? = nil
    /// Hides probable secrets behind Show secrets. Off for a sudo command, which shows in
    /// full because the approval is for exactly that text.
    var masksSecrets = true
    @State private var revealed = false
    @Environment(\.panelTextWidth) private var textWidth
    @Environment(\.panelHeightLimited) private var heightLimited

    var body: some View {
        let hasSecrets = masksSecrets && !concealed && CommandText.hasSecrets(command)
        let shown = hasSecrets && !revealed ? CommandText.masked(command) : command
        let segments = DiffText.segments(shown)
        let shape = RoundedRectangle(cornerRadius: Radius.box, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            header(segments: segments, hasSecrets: hasSecrets)
            Hairline()
            code(shown, segments: segments)
        }
        .background(shape.fill(Palette.well))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.5))
    }

    /// A box whose code is all diff is a patch, whatever the caller named it.
    private static func isPatch(_ segments: [CodeSegment]) -> Bool {
        let kept = segments.filter { segment in
            if case .text(let text) = segment { return !text.allSatisfy(\.isWhitespace) }
            return true
        }
        return !kept.isEmpty && kept.allSatisfy { if case .diff = $0 { true } else { false } }
    }

    private func header(segments: [CodeSegment], hasSecrets: Bool) -> some View {
        let patch = Self.isPatch(segments)
        return HStack(spacing: 6) {
            Image(systemName: patch ? "plusminus" : shell ? "terminal" : "curlybraces")
                .font(.system(size: 9.5, weight: .semibold))
            Text(patch ? "Patch" : label)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 8)
            if hasSecrets {
                Button(revealed ? "Hide secrets" : "Show secrets") { revealed.toggle() }
                    .buttonStyle(BarButtonStyle())
            }
            if let shareLink { ShareButton(link: shareLink) }
            CopyButton(text: command, concealed: concealed)
        }
        .foregroundStyle(Palette.secondary)
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 24)
        .background(Palette.wellBar)
    }

    private func code(_ command: String, segments: [CodeSegment]) -> some View {
        let hasDiff = segments.contains { if case .diff = $0 { true } else { false } }
        let content = HStack(alignment: .firstTextBaseline, spacing: 0) {
            if shell && !hasDiff {
                Text(verbatim: "$")
                    .font(TypeScale.mono)
                    .foregroundStyle(Palette.tertiary)
                    .padding(.leading, 10)
                    .accessibilityHidden(true)
            }
            if oneLine {
                Text(styled(command))
                    .font(TypeScale.mono)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 2)
            } else {
                CodeLines(segments: segments, styled: styled(command), wraps: true)
            }
        }
        .padding(.vertical, 8)
        return Group {
            // Monospaced glyphs are 0.6 of the font size; the box has 10 pt padding each side.
            if scrolls && LongText.estimatedLines(command, perLine: Int((textWidth - 32) / 7.2)) > 12 {
                // Diff rows and blank lines that take no row can leave less than the
                // estimate: the box then hugs its content rather than leaving a gap.
                CappedHeight(limit: heightLimited ? 130 : 220) { ScrollView { content } }
            } else {
                content.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The command with its shell syntax colored, and every place the risky part
    /// appears marked under those colors. With secrets hidden the risky part may not
    /// match; then nothing is marked.
    private func styled(_ command: String) -> AttributedString {
        var attributed = AttributedString(command)
        attributed.foregroundColor = Palette.text
        if shell {
            for token in ShellSyntax.tokens(in: command) {
                guard let range = Range(token.range, in: attributed) else { continue }
                if let syntax = token.kind.syntax {
                    attributed[range].foregroundColor = Palette.syntax(syntax)
                } else {
                    attributed[range].font = .system(size: 12, weight: .semibold, design: .monospaced)
                }
            }
        }
        guard let highlight, !highlight.isEmpty else { return attributed }
        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
              let range = attributed[searchStart...].range(of: highlight) {
            attributed[range].backgroundColor = highlightTint.markColor
            attributed[range].underlineStyle = Text.LineStyle(pattern: .solid, color: highlightTint.ink)
            searchStart = range.upperBound
        }
        return attributed
    }
}

/// Copy in a code box's header: copies the command as given, then says Copied for a
/// moment.
struct CopyButton: View {
    let text: String
    var concealed = false
    @State private var copied = false

    var body: some View {
        Button {
            if concealed { PairingClipboard.copy(text) } else { Self.copy(text) }
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(copied ? "Copied" : "Copy")
            }
            .foregroundStyle(copied ? Tone.green.color : Palette.paprikaText)
        }
        .buttonStyle(BarButtonStyle())
        .help(copied ? "Copied" : "Copy the command")
    }

    /// A command with a secret is marked concealed, so clipboard managers that honor
    /// the convention do not keep it.
    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if CommandText.hasSecrets(text) {
            pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        }
    }
}

/// Sends a link with the share sheet, in the style of Copy.
struct ShareButton: View {
    let link: URL

    var body: some View {
        ShareLink(item: link) {
            HStack(spacing: 3) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("Share")
            }
            .foregroundStyle(Palette.paprikaText)
        }
        .buttonStyle(BarButtonStyle())
        .help("Send a link to the other device, with AirDrop or Messages")
    }
}

/// A command or code block's lines: text, and diffs drawn as a diff, one row per line,
/// removed lines tinted red, added lines green, and each file as a heading in place of
/// the patch's own markers. Rows reach the box's edges; the box adds the vertical
/// padding.
struct CodeLines: View {
    let segments: [CodeSegment]
    /// The whole text with its colors, which each text segment takes its slice of.
    let styled: AttributedString
    /// Long lines wrap in the command box; a question's preview keeps them whole.
    let wraps: Bool
    var size: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shownSegments.enumerated()), id: \.offset) { index, segment in
                switch segment {
                case .text(let text):
                    Text(slice(text))
                        .font(.system(size: size, design: .monospaced))
                        .foregroundStyle(Palette.text)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: !wraps, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                case .diff(let lines):
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { lineIndex, line in
                            row(line, first: index == 0 && lineIndex == 0)
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }

    /// Blank lines between a diff and the text around it take no row.
    private var shownSegments: [CodeSegment] {
        let kept = segments.filter { segment in
            guard case .text(let text) = segment else { return true }
            return !text.allSatisfy(\.isWhitespace)
        }
        return kept.isEmpty ? segments : kept
    }

    private func slice(_ text: Substring) -> AttributedString {
        guard let range = Range(text.startIndex..<text.endIndex, in: styled) else { return AttributedString(text) }
        return AttributedString(styled[range])
    }

    @ViewBuilder private func row(_ line: PatchLine, first: Bool) -> some View {
        switch line {
        case .file(let verb, let path):
            HStack(spacing: 6) {
                Text(verb).foregroundStyle(Palette.secondary)
                Text(path).fontWeight(.semibold).foregroundStyle(Palette.text)
            }
            .font(.system(size: size - 1))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, first ? 0 : 8)
            .padding(.bottom, 3)
        case .hunk(let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(" ").frame(width: 8, alignment: .leading)
                Text(text).fixedSize(horizontal: !wraps, vertical: true)
            }
            .font(.system(size: size, design: .monospaced))
            .foregroundStyle(Palette.syntax(.comment))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 1)
        case .removed(let text), .added(let text), .context(let text):
            let tone: Tone? = switch line {
            case .removed: .red
            case .added: .green
            default: nil
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(line.marker)
                    .foregroundStyle(tone?.color ?? Palette.secondary)
                    .frame(width: 8, alignment: .leading)
                Text(text)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: !wraps, vertical: true)
            }
            .font(.system(size: size, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 1)
            .background(tone.map(Palette.toneFill) ?? .clear)
        }
    }
}

/// Agent text with its inline Markdown (`InlineMarkdown`): bold, italic, links in the
/// link color with their host after them when the text hides it, and `code` in SF Mono
/// on a small chip. `size` is the text's font size, which the code chip follows.
/// `links: false` keeps a link's look and host but not its click, for text inside a
/// button, whose click wins.
enum InlineCode {
    static func attributed(_ text: String, size: CGFloat = 13, links: Bool = true) -> AttributedString {
        var output = AttributedString()
        for run in InlineMarkdown.runs(text) {
            if run.code {
                // Narrow no-break spaces pad the chip, so a line never breaks between them
                // and the code.
                var code = AttributedString("\u{202F}\(run.text)\u{202F}")
                code.font = .system(size: size - 1.5, design: .monospaced)
                code.foregroundColor = Palette.text
                code.backgroundColor = Palette.hover
                if links, let url = run.link { code.link = url }
                output.append(code)
                continue
            }
            var piece = AttributedString(run.text)
            var intent: InlinePresentationIntent = []
            if run.bold { intent.insert(.stronglyEmphasized) }
            if run.italic { intent.insert(.emphasized) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            if let url = run.link {
                piece.foregroundColor = run.isHost ? Palette.secondary : Palette.paprikaText
                if links { piece.link = url }
            }
            output.append(piece)
        }
        return output
    }
}
