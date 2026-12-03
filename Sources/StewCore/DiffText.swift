import Foundation

/// A piece of a command or code block: plain text, or a diff the panel draws as one.
public enum CodeSegment: Equatable, Sendable {
    /// Lines that are not a diff. A slice of the whole text, so positions found in the
    /// whole text (a token, the risky part) still point into it.
    case text(Substring)
    case diff([PatchLine])
}

/// Finds the diffs in a command or code block: a Codex patch (`*** Begin Patch`), or a
/// unified diff as `git diff` and `diff -u` write it, also inside a heredoc. Both read
/// into the same lines, so they look the same in the panel.
public enum DiffText {
    /// The text in order, its diffs split out; one `.text` when it holds no diff.
    public static func segments(_ text: String) -> [CodeSegment] {
        let lines = lineRanges(text)
        var segments: [CodeSegment] = []
        var textStart: Int?
        var index = 0
        func flushText(until end: Int) {
            guard let start = textStart else { return }
            segments.append(.text(text[lines[start].lowerBound..<lines[end - 1].upperBound]))
            textStart = nil
        }
        while index < lines.count {
            let reader = DiffReader(text: text, lines: lines)
            if let (diff, next) = reader.codexPatch(at: index) ?? reader.unifiedDiff(at: index) {
                flushText(until: index)
                segments.append(.diff(diff))
                index = next
            } else {
                textStart = textStart ?? index
                index += 1
            }
        }
        flushText(until: lines.count)
        return segments.isEmpty ? [.text(text[...])] : segments
    }

    /// The range of each line, without its newline.
    static func lineRanges(_ text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start = text.startIndex
        while let newline = text[start...].firstIndex(of: "\n") {
            ranges.append(start..<newline)
            start = text.index(after: newline)
        }
        ranges.append(start..<text.endIndex)
        return ranges
    }
}

private struct DiffReader {
    let text: String
    let lines: [Range<String.Index>]

    func line(_ index: Int) -> Substring? {
        lines.indices.contains(index) ? text[lines[index]] : nil
    }

    /// `*** Begin Patch` to `*** End Patch`, or to the end when the patch has no end line.
    func codexPatch(at start: Int) -> ([PatchLine], Int)? {
        guard line(start)?.trimmingCharacters(in: .whitespaces) == "*** Begin Patch" else { return nil }
        var end = start + 1
        while let current = line(end), current.trimmingCharacters(in: .whitespaces) != "*** End Patch" { end += 1 }
        end = min(end + 1, lines.count)
        let patch = (start..<end).compactMap { line($0) }.joined(separator: "\n")
        return PatchLine.parse(patch).map { ($0, end) }
    }

    /// File headers and hunks, for as long as they follow each other. A hunk ends after
    /// the number of lines its `@@` header gives, so a heredoc's closing line or a
    /// command after the diff stays text.
    func unifiedDiff(at start: Int) -> ([PatchLine], Int)? {
        var parsed: [PatchLine] = []
        var index = start
        while let current = line(index) {
            if current.hasPrefix("diff --git ") {
                index = gitFileHeader(at: index, into: &parsed)
            } else if current.hasPrefix("--- "), line(index + 1)?.hasPrefix("+++ ") == true,
                      line(index + 2).flatMap(Self.hunkHeader) != nil {
                parsed.append(Self.file(old: current.dropFirst(4), new: line(index + 1)!.dropFirst(4), verb: nil))
                index += 2
            } else if Self.hunkHeader(current) != nil {
                index = hunk(at: index, into: &parsed)
            } else {
                break
            }
        }
        return index > start ? (parsed, index) : nil
    }

    /// `diff --git a/x b/x` and the header lines after it, as one file heading, or two
    /// for a rename, the way a Codex patch names a moved file.
    private func gitFileHeader(at start: Int, into parsed: inout [PatchLine]) -> Int {
        let names = line(start)!.dropFirst("diff --git ".count)
        let split = names.range(of: " b/", options: .backwards)
        var oldPath = split.map { Self.path(names[..<$0.lowerBound]) } ?? Self.path(names)
        var newPath = split.map { String(names[$0.upperBound...]) } ?? oldPath
        var verb = "Update"
        var renamedFrom: String?
        var renamedTo: String?
        var index = start + 1
        let skipped = ["index ", "old mode", "new mode", "similarity index", "dissimilarity index", "copy from", "copy to", "Binary files", "GIT binary patch"]
        while let current = line(index) {
            if current.hasPrefix("new file mode") {
                verb = "Add"
            } else if current.hasPrefix("deleted file mode") {
                verb = "Delete"
            } else if current.hasPrefix("rename from ") {
                renamedFrom = String(current.dropFirst("rename from ".count))
            } else if current.hasPrefix("rename to ") {
                renamedTo = String(current.dropFirst("rename to ".count))
            } else if current.hasPrefix("--- ") {
                let name = current.dropFirst(4)
                if name == "/dev/null" { verb = "Add" } else { oldPath = Self.path(name) }
            } else if current.hasPrefix("+++ ") {
                let name = current.dropFirst(4)
                if name == "/dev/null" { verb = "Delete" } else { newPath = Self.path(name) }
            } else if !skipped.contains(where: { current.hasPrefix($0) }) {
                break
            }
            index += 1
        }
        if let renamedFrom, let renamedTo {
            parsed.append(.file(verb: "Update", path: renamedFrom))
            parsed.append(.file(verb: "Move to", path: renamedTo))
        } else {
            parsed.append(.file(verb: verb, path: verb == "Delete" ? oldPath : newPath))
        }
        return index
    }

    /// One hunk: its header's section name, then exactly the lines its counts give.
    private func hunk(at start: Int, into parsed: inout [PatchLine]) -> Int {
        let header = Self.hunkHeader(line(start)!)!
        if !header.section.isEmpty { parsed.append(.hunk(header.section)) }
        var removedLeft = header.oldCount
        var addedLeft = header.newCount
        var index = start + 1
        while removedLeft > 0 || addedLeft > 0, let current = line(index) {
            if current.hasPrefix("\\") {
                // "\ No newline at end of file"
            } else if current.hasPrefix("-") && removedLeft > 0 {
                parsed.append(.removed(String(current.dropFirst())))
                removedLeft -= 1
            } else if current.hasPrefix("+") && addedLeft > 0 {
                parsed.append(.added(String(current.dropFirst())))
                addedLeft -= 1
            } else if (current.hasPrefix(" ") || current.isEmpty) && removedLeft > 0 && addedLeft > 0 {
                parsed.append(.context(String(current.dropFirst())))
                removedLeft -= 1
                addedLeft -= 1
            } else {
                break
            }
            index += 1
        }
        if line(index)?.hasPrefix("\\") == true { index += 1 }
        return index
    }

    private static func file(old: Substring, new: Substring, verb: String?) -> PatchLine {
        if new == "/dev/null" || new.hasPrefix("/dev/null\t") { return .file(verb: "Delete", path: path(old)) }
        if old == "/dev/null" || old.hasPrefix("/dev/null\t") { return .file(verb: "Add", path: path(new)) }
        return .file(verb: verb ?? "Update", path: path(new))
    }

    /// A header's file name without git's `a/` or `b/` and without the timestamp
    /// `diff -u` puts after a tab.
    private static func path(_ name: Substring) -> String {
        var name = name.prefix { $0 != "\t" }
        if name.hasPrefix("a/") || name.hasPrefix("b/") { name = name.dropFirst(2) }
        return String(name)
    }

    /// `@@ -12,6 +12,7 @@ func name()`: the line counts, one when left out, and the
    /// section name after the second `@@`.
    static func hunkHeader(_ line: Substring) -> (oldCount: Int, newCount: Int, section: String)? {
        guard let match = line.wholeMatch(of: /@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@(.*)/) else { return nil }
        return (
            match.output.1.flatMap { Int($0) } ?? 1,
            match.output.2.flatMap { Int($0) } ?? 1,
            match.output.3.trimmingCharacters(in: .whitespaces)
        )
    }
}
