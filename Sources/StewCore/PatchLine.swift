import Foundation

/// One line of a Codex patch (`*** Begin Patch` … `*** End Patch`), as the command
/// box shows it.
public enum PatchLine: Equatable, Sendable {
    case file(verb: String, path: String)
    case hunk(String)
    case removed(String)
    case added(String)
    case context(String)

    public var marker: String {
        switch self {
        case .removed: "-"
        case .added: "+"
        default: " "
        }
    }

    /// The patch's lines, or nil when the text is not a Codex patch.
    public static func parse(_ text: String) -> [PatchLine]? {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "*** Begin Patch" else { return nil }
        var parsed: [PatchLine] = []
        for line in lines {
            if line.hasPrefix("*** Begin Patch") || line.hasPrefix("*** End Patch") { continue }
            if line.hasPrefix("*** "), let colon = line.firstIndex(of: ":") {
                let verb = line[line.index(line.startIndex, offsetBy: 4)..<colon]
                    .replacingOccurrences(of: " File", with: "")
                let path = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                parsed.append(.file(verb: verb, path: path))
            } else if line.hasPrefix("@@") {
                let rest = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { parsed.append(.hunk(rest)) }
            } else if line.hasPrefix("-") {
                parsed.append(.removed(String(line.dropFirst())))
            } else if line.hasPrefix("+") {
                parsed.append(.added(String(line.dropFirst())))
            } else {
                parsed.append(.context(line.hasPrefix(" ") ? String(line.dropFirst()) : line))
            }
        }
        while parsed.last == .context("") { parsed.removeLast() }
        return parsed
    }
}
