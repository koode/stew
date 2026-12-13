import Foundation

/// A sudo command line, split into sudo's own options and what it runs, for the panel. The
/// panel shows the command without sudo's options, and the options on a row of their own, so
/// nothing in argv is hidden.
public struct SudoInvocation: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// Runs `command` as the target user.
        case command([String])
        /// `-s`: the target user's shell, running `command` when there is one.
        case shell(login: Bool, command: [String])
        /// `-e` or `sudoedit`: edits these files as the target user.
        case edit([String])
        /// `-l`: lists what the user may run, or checks `command`.
        case list([String])
        /// `-v`: only confirms the user may use sudo.
        case validate
        /// `-K`, `-h`, `-V`, or nothing to run: sudo runs nothing as root.
        case other
    }

    public var mode: Mode
    /// `-u USER`; nil runs as root.
    public var user: String?
    /// `-g GROUP`.
    public var group: String?
    /// sudo's own options, as typed, in order.
    public var options: [String]

    public init(mode: Mode, user: String? = nil, group: String? = nil, options: [String] = []) {
        self.mode = mode
        self.user = user
        self.group = group
        self.options = options
    }

    /// Short options that take a value, attached ("-uroot") or as the next word.
    static let shortWithValue: Set<Character> = ["a", "C", "c", "D", "g", "p", "R", "r", "T", "t", "U", "u"]
    /// Long options that take a value, after "=" or as the next word.
    static let longWithValue: Set<String> = [
        "auth-type", "close-from", "login-class", "chdir", "group", "prompt", "chroot", "role", "type", "command-timeout",
        "other-user", "user",
    ]
    /// Long options and the short option they stand for.
    static let longToShort: [String: Character] = [
        "askpass": "A", "auth-type": "a", "background": "b", "bell": "B", "close-from": "C", "login-class": "c", "chdir": "D",
        "preserve-env": "E", "edit": "e", "group": "g", "set-home": "H", "help": "h", "host": "h", "login": "i",
        "remove-timestamp": "K", "reset-timestamp": "k", "list": "l", "no-update": "N", "non-interactive": "n",
        "preserve-groups": "P", "prompt": "p", "chroot": "R", "role": "r", "stdin": "S", "shell": "s", "type": "t",
        "command-timeout": "T", "other-user": "U", "user": "u", "version": "V", "validate": "v",
    ]

    /// Reads sudo's argv, from its first word, the way sudo's own option parser does: options
    /// until the first word that is not one, or until "--".
    public static func parse(_ argv: [String]) -> SudoInvocation {
        guard let first = argv.first else { return SudoInvocation(mode: .other) }
        var flags: [Character] = []
        var user: String?
        var group: String?
        var options: [String] = []
        var index = 1
        func take(_ short: Character, _ value: String) {
            if short == "u" { user = value }
            if short == "g" { group = value }
        }
        while index < argv.count {
            let word = argv[index]
            if word == "--" {
                options.append(word)
                index += 1
                break
            }
            if word.hasPrefix("--"), word.count > 2 {
                let body = word.dropFirst(2)
                let name = body.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
                guard let short = longToShort[name] else { break }
                options.append(word)
                if longWithValue.contains(name) {
                    if let equals = body.firstIndex(of: "=") {
                        take(short, String(body[body.index(after: equals)...]))
                    } else if index + 1 < argv.count {
                        index += 1
                        options.append(argv[index])
                        take(short, argv[index])
                    }
                }
                // --host takes its value only after "=", so --help and --host=x both land here.
                if !(name == "host" && body.contains("=")) { flags.append(short) }
                index += 1
                continue
            }
            guard word.hasPrefix("-"), word.count > 1 else { break }
            options.append(word)
            var letters = Substring(word.dropFirst())
            while let letter = letters.first {
                letters = letters.dropFirst()
                if shortWithValue.contains(letter) {
                    if !letters.isEmpty {
                        take(letter, String(letters))
                    } else if index + 1 < argv.count {
                        index += 1
                        options.append(argv[index])
                        take(letter, argv[index])
                    }
                    break
                }
                if letter == "h" {
                    // -h alone is help; "-hHOST" names a host and runs the command.
                    if letters.isEmpty { flags.append("h") }
                    break
                }
                flags.append(letter)
            }
            index += 1
        }
        let command = Array(argv[index...])
        let program = (first as NSString).lastPathComponent
        let mode: Mode
        if program == "sudoedit" || flags.contains("e") {
            mode = .edit(command)
        } else if flags.contains("l") {
            mode = .list(command)
        } else if flags.contains("v") {
            mode = .validate
        } else if flags.contains("s") || flags.contains("i") {
            mode = .shell(login: flags.contains("i"), command: command)
        } else if flags.contains("h") || flags.contains("V") || flags.contains("K") || command.isEmpty {
            mode = .other
        } else {
            mode = .command(command)
        }
        return SudoInvocation(mode: mode, user: user, group: group, options: options)
    }

    /// Who the command runs as, as the panel names it.
    public var target: String {
        user.map { $0.hasPrefix("#") ? "user \($0)" : $0 } ?? "root"
    }

    /// The panel's title: what approving does.
    public var title: String {
        switch mode {
        case .command: "Run a command as \(target)"
        case .shell(let login, let command):
            if command.isEmpty { login ? "Open a login shell as \(target)" : "Open a shell as \(target)" }
            else { "Run a command in a shell as \(target)" }
        case .edit: "Edit files as \(target)"
        case .list: "List what you may run with sudo"
        case .validate: "Confirm sudo access"
        case .other: "Use sudo"
        }
    }

    /// What runs, shell-quoted, without sudo's options. A shell without a command reads as
    /// the shell itself, so the panel never shows an empty command.
    public var displayCommand: String {
        switch mode {
        case .command(let command): ShellQuote.join(command)
        case .shell(let login, let command): command.isEmpty ? (login ? "login shell (sudo -i)" : "shell (sudo -s)") : ShellQuote.join(command)
        case .edit(let files): "edit " + ShellQuote.join(files)
        case .list(let command): command.isEmpty ? "sudo -l" : ShellQuote.join(command)
        case .validate: "sudo -v"
        case .other: "sudo " + ShellQuote.join(options)
        }
    }

    /// The command for the risk check, with sudo and its options, so the check sees that it
    /// runs as root.
    public func riskCommand(argv: [String]) -> String {
        ShellQuote.join(["sudo"] + argv.dropFirst())
    }

    /// The command opens an interactive shell as the target user.
    public var opensShell: Bool {
        if case .shell(_, let command) = mode { return command.isEmpty }
        return false
    }
}

/// Shell quoting for display. Words that need no quotes stay bare, others get single quotes,
/// and a word with a control or invisible character gets ANSI-C quoting (`$'...'`) with that
/// character escaped, so a hidden character in a command always shows.
public enum ShellQuote {
    static let bare = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./=:,+@%^")

    public static func join(_ words: [String]) -> String {
        words.map(quote).joined(separator: " ")
    }

    public static func quote(_ word: String) -> String {
        if word.isEmpty { return "''" }
        if word.unicodeScalars.contains(where: isHidden) {
            var escaped = "$'"
            for scalar in word.unicodeScalars {
                switch scalar {
                case "\n": escaped += "\\n"
                case "\t": escaped += "\\t"
                case "\r": escaped += "\\r"
                case "\\": escaped += "\\\\"
                case "'": escaped += "\\'"
                default:
                    if isHidden(scalar) {
                        escaped += scalar.value <= 0xFF ? String(format: "\\x%02x", scalar.value) : String(format: "\\u%04x", scalar.value)
                    } else {
                        escaped.unicodeScalars.append(scalar)
                    }
                }
            }
            return escaped + "'"
        }
        if word.allSatisfy(bare.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Control characters, and characters that change how the text around them shows: bidi
    /// controls, zero-width characters and other format characters.
    public static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: true
        default: false
        }
    }
}

extension SudoChallenge {
    /// The command line, read as sudo reads it.
    public var invocation: SudoInvocation { SudoInvocation.parse(arguments) }

    /// The processes above sudo, nearest first, as one line: "zsh (812) ‹ claude (790)".
    public var parentLine: String {
        parents.map { "\($0.name) (\($0.pid))" }.joined(separator: " \u{2039} ")
    }

    /// The coding agent among the processes above sudo, nearest first, when there is one.
    public var agent: CodingAgent? {
        for parent in parents {
            let name = parent.name.lowercased()
            if name == "claude" || name.hasPrefix("claude-") { return .claudeCode }
            if name == "codex" || name.hasPrefix("codex-") { return .codex }
        }
        return nil
    }

    /// Who asked, for the panel's heading: the agent above sudo, else the terminal.
    public var sessionName: String {
        if let agent { return agent.productName }
        if !tty.isEmpty { return (tty as NSString).lastPathComponent }
        return parents.first?.name ?? "sudo"
    }

    /// The request as a permission request: what the risk check reads and History keeps.
    public var asPermission: PermissionRequest {
        let invocation = invocation
        var reason = ["sudo, run by \(user) on \(host)."]
        if !tty.isEmpty { reason.append("Terminal: \(tty).") }
        if !parents.isEmpty { reason.append("Started by: \(parentLine).") }
        return PermissionRequest(action: invocation.title, command: invocation.riskCommand(argv: arguments), reason: reason.joined(separator: " "))
    }
}
