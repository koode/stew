import Foundation

/// One colored piece of a shell command, as the panel's command box shows it.
public struct ShellToken: Equatable, Sendable {
    public enum Kind: Equatable, Sendable, CaseIterable {
        /// The program a pipeline stage runs: `git`, `./build.sh`.
        case command
        /// An option: `-rf`, `--force`, the `--out` of `--out=dir`.
        case flag
        /// A quoted string, its quotes included.
        case string
        /// `$HOME`, `${name}`, `$1`, and the name in `NAME=value`.
        case variable
        /// Pipes, `&&`, `;`, redirections, `$(` and `)`, and words such as `if` and `do`.
        case `operator`
        /// A word with a slash in it or starting with `~`: `src/app.ts`, `~/.ssh`.
        case path
        /// From `#` to the end of the line.
        case comment

        /// The tone the panel colors this kind in. Checked for contrast on the command
        /// box in ContrastTests. Nil for the kinds the panel sets apart without a hue:
        /// the program in bold, operators and comments in the secondary ink, so the
        /// colors stay few.
        public var tone: Tone? {
            switch self {
            case .command, .operator, .comment: nil
            case .flag: .teal
            case .string: .green
            case .variable: .paprika
            case .path: .blue
            }
        }
    }

    public var kind: Kind
    public var range: Range<String.Index>

    public init(kind: Kind, range: Range<String.Index>) {
        self.kind = kind
        self.range = range
    }
}

/// A light reading of shell syntax for coloring, not for running: it never fails, and
/// text it does not understand stays uncolored. Heredoc bodies stay uncolored too, as
/// they are a file's text rather than shell.
public enum ShellSyntax {
    public static func tokens(in command: String) -> [ShellToken] {
        var scanner = ShellScanner(text: command)
        scanner.run()
        return scanner.tokens
    }

    /// Words after which the next word is still the program that runs: `sudo rm`,
    /// `xargs grep`, `if test`.
    static let commandPrefixes: Set<String> = ["sudo", "doas", "env", "time", "nohup", "exec", "command", "builtin", "nice", "xargs"]

    /// Reserved words, colored as operators. The first set is followed by a command,
    /// the second by something else (`for name in`, `case word in`).
    static let keywordsBeforeCommand: Set<String> = ["if", "then", "else", "elif", "do", "while", "until", "!", "{"]
    static let keywords: Set<String> = ["fi", "done", "for", "in", "case", "esac", "select", "function", "}"]

    /// The operators, longest first so `&&` wins over `&`.
    static let operators = ["<<<", "&>>", "&&", "||", ";;", "|&", "&>", ">>", ">&", "<&", "<>", ">|", "<<", "|", "&", ";", "(", ")", "<", ">"]

    /// Operators after which a new command starts.
    static let commandSeparators: Set<String> = ["&&", "||", ";;", "|&", "|", "&", ";", "("]

    static let wordBreaks: Set<Character> = [" ", "\t", "\n", "|", "&", ";", "(", ")", "<", ">", "`"]
}

private struct ShellScanner {
    let text: String
    var index: String.Index
    var tokens: [ShellToken] = []
    /// The next word is the program a command runs.
    var commandPosition = true
    /// Heredocs opened on the current line: their bodies start on the next line.
    var heredocs: [(delimiter: String, stripsTabs: Bool)] = []
    /// After `for name` or `case word`, the `in` that follows is a reserved word.
    var awaitsIn = false

    init(text: String) {
        self.text = text
        index = text.startIndex
    }

    mutating func run() {
        while index < text.endIndex {
            let character = text[index]
            switch character {
            case "\n":
                advance()
                skipHeredocBodies()
                commandPosition = true
            case " ", "\t", "\r":
                advance()
            case "\\" where peek(1) == "\n":
                // A line continuation: the command goes on.
                advance(2)
            case "#":
                comment()
            case "`":
                emit(.operator, from: index, to: text.index(after: index))
                advance()
                commandPosition = true
            case "|", "&", ";", "(", ")", "<", ">":
                operatorToken(from: index)
            default:
                if character.isNumber, let redirect = redirectAfterDigits() {
                    operatorToken(from: redirect)
                } else {
                    word()
                }
            }
        }
    }

    private mutating func comment() {
        let start = index
        while index < text.endIndex, text[index] != "\n" { advance() }
        emit(.comment, from: start, to: index)
    }

    /// `2>` and `2>&1`: digits right before a redirection belong to it.
    private func redirectAfterDigits() -> String.Index? {
        var probe = index
        while probe < text.endIndex, text[probe].isNumber { probe = text.index(after: probe) }
        guard probe < text.endIndex, text[probe] == ">" || text[probe] == "<" else { return nil }
        return probe
    }

    /// An operator that starts at `operatorStart`; the digits of a redirection such as
    /// `2>` sit between `index` and it.
    private mutating func operatorToken(from operatorStart: String.Index) {
        let start = index
        let rest = text[operatorStart...]
        let symbol = ShellSyntax.operators.first { rest.hasPrefix($0) } ?? String(text[operatorStart])
        index = text.index(operatorStart, offsetBy: symbol.count)
        // `>&1`, `<&-`: the descriptor is part of the redirection.
        if symbol == ">&" || symbol == "<&" {
            while index < text.endIndex, text[index].isNumber || text[index] == "-" { advance() }
        }
        emit(.operator, from: start, to: index)
        if symbol == "<<" {
            heredoc(stripsTabs: text[index...].hasPrefix("-"))
            return
        }
        if ShellSyntax.commandSeparators.contains(symbol) {
            commandPosition = true
        } else if symbol == ")" {
            commandPosition = false
        }
    }

    /// `<<EOF`, `<<'EOF'`, `<<-EOF`: notes the delimiter, so the body that starts on the
    /// next line stays uncolored.
    private mutating func heredoc(stripsTabs: Bool) {
        if stripsTabs { advance() }
        while index < text.endIndex, text[index] == " " || text[index] == "\t" { advance() }
        var delimiter = ""
        while index < text.endIndex, !ShellSyntax.wordBreaks.contains(text[index]) {
            let character = text[index]
            if character != "'" && character != "\"" && character != "\\" { delimiter.append(character) }
            advance()
        }
        if !delimiter.isEmpty { heredocs.append((delimiter, stripsTabs)) }
    }

    private mutating func skipHeredocBodies() {
        for heredoc in heredocs {
            while index < text.endIndex {
                let lineEnd = text[index...].firstIndex(of: "\n") ?? text.endIndex
                var line = text[index..<lineEnd]
                if heredoc.stripsTabs { line = line.drop { $0 == "\t" } }
                index = lineEnd < text.endIndex ? text.index(after: lineEnd) : lineEnd
                if line == heredoc.delimiter { break }
            }
        }
        heredocs = []
    }

    /// A word: a program, an option, a path or an argument, with any quoted strings and
    /// variables in it.
    private mutating func word() {
        let start = index
        if text[start...].hasPrefix("$(") {
            advance(text[start...].hasPrefix("$((") ? 3 : 2)
            emit(.operator, from: start, to: index)
            commandPosition = true
            return
        }
        // The word's leading part, before its first quote or variable: what decides
        // whether it is a program, an option or a path.
        var leadEnd: String.Index?
        var pieces: [ShellToken] = []
        while index < text.endIndex, !ShellSyntax.wordBreaks.contains(text[index]) {
            let character = text[index]
            switch character {
            case "\\":
                advance(2)
            case "'", "\"":
                leadEnd = leadEnd ?? index
                pieces.append(ShellToken(kind: .string, range: quoted()))
            case "$":
                if peek(1) == "(" {
                    // `--out=$(pwd)`: the substitution starts a word of its own.
                    leadEnd = leadEnd ?? index
                    finishWord(start: start, leadEnd: leadEnd, pieces: pieces)
                    return
                }
                leadEnd = leadEnd ?? index
                if let variable = variable() { pieces.append(variable) }
            default:
                advance()
            }
        }
        finishWord(start: start, leadEnd: leadEnd ?? index, pieces: pieces)
    }

    private mutating func finishWord(start: String.Index, leadEnd: String.Index?, pieces: [ShellToken]) {
        let leadEnd = leadEnd ?? index
        let lead = text[start..<leadEnd]
        if commandPosition {
            if let equals = lead.firstIndex(of: "="), Self.isName(lead[..<equals]) {
                // `NAME=value cmd`: an assignment, and the program still follows.
                emit(.variable, from: start, to: equals)
            } else if lead.hasPrefix("-") {
                emit(.flag, from: start, to: lead.firstIndex(of: "=") ?? leadEnd)
            } else if ShellSyntax.keywordsBeforeCommand.contains(String(lead)) && leadEnd == index {
                emit(.operator, from: start, to: leadEnd)
            } else if ShellSyntax.keywords.contains(String(lead)) && leadEnd == index {
                emit(.operator, from: start, to: leadEnd)
                commandPosition = false
                awaitsIn = ["for", "case", "select"].contains(lead)
            } else if !lead.isEmpty {
                emit(.command, from: start, to: leadEnd)
                commandPosition = ShellSyntax.commandPrefixes.contains(String(lead))
            } else {
                commandPosition = false
            }
        } else if awaitsIn && lead == "in" && leadEnd == index {
            emit(.operator, from: start, to: leadEnd)
            awaitsIn = false
        } else if lead.hasPrefix("-") && lead.count > 1 {
            emit(.flag, from: start, to: lead.firstIndex(of: "=") ?? leadEnd)
        } else if Self.isPath(lead) {
            emit(.path, from: start, to: leadEnd)
        }
        tokens.append(contentsOf: pieces)
    }

    /// A quoted string from the quote at `index` to its closing quote, or to the end.
    private mutating func quoted() -> Range<String.Index> {
        let start = index
        let quote = text[index]
        advance()
        while index < text.endIndex, text[index] != quote {
            if quote == "\"" && text[index] == "\\" { advance() }
            advance()
        }
        advance()
        return start..<index
    }

    /// `$name`, `${name}`, `$1`, `$?`, or `$'…'`, which is a string.
    private mutating func variable() -> ShellToken? {
        let start = index
        advance()
        guard index < text.endIndex else { return nil }
        let character = text[index]
        if character == "'" {
            let string = quoted()
            return ShellToken(kind: .string, range: start..<string.upperBound)
        }
        if character == "{" {
            while index < text.endIndex, text[index] != "}" { advance() }
            advance()
        } else if character.isLetter || character == "_" {
            while index < text.endIndex, text[index].isLetter || text[index].isNumber || text[index] == "_" { advance() }
        } else if character.isNumber || "?@#$!*-".contains(character) {
            advance()
        } else {
            return nil
        }
        return ShellToken(kind: .variable, range: start..<index)
    }

    private static func isName(_ text: Substring) -> Bool {
        guard let first = text.first, first.isLetter || first == "_" else { return false }
        return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func isPath(_ word: Substring) -> Bool {
        guard !word.contains("://") else { return false }
        return word.hasPrefix("~") || word.contains("/")
    }

    private func peek(_ offset: Int) -> Character? {
        guard let position = text.index(index, offsetBy: offset, limitedBy: text.endIndex), position < text.endIndex else { return nil }
        return text[position]
    }

    private mutating func advance(_ count: Int = 1) {
        index = text.index(index, offsetBy: count, limitedBy: text.endIndex) ?? text.endIndex
    }

    private mutating func emit(_ kind: ShellToken.Kind, from start: String.Index, to end: String.Index) {
        guard start < end else { return }
        tokens.append(ShellToken(kind: kind, range: start..<end))
    }
}
