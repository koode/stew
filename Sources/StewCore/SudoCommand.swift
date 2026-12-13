import Foundation

/// A sudo command line, split into sudo's own options and what it runs, for the panel. The
/// panel shows the command without sudo's options, and the options on a row of their own, so
/// nothing in argv is hidden. A command line the parser does not read the way sudo would is
/// `.unparsed`: the panel then shows the whole argv as typed, with a warning.
public struct SudoInvocation: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// Runs `command` as the target user.
        case command([String])
        /// `-s` or `-i`: the target user's shell, running `command` when there is one.
        case shell(login: Bool, command: [String])
        /// `-e` or `sudoedit`: edits these files as the target user.
        case edit([String])
        /// `-l`: lists what the user may run, or checks `command`.
        case list([String])
        /// `-v`: only confirms the user may use sudo.
        case validate
        /// `-K`, `-k`, `-h`, `-V`: sudo runs nothing as root.
        case other
        /// Options the parser does not read the way sudo would, with the reason.
        case unparsed(String)
    }

    /// What `-E` or `--preserve-env` keeps from the caller's environment.
    public enum PreservedEnvironment: Equatable, Sendable {
        /// `-E`, `--preserve-env`: all of it.
        case all
        /// `--preserve-env=A,B`: these variables.
        case names([String])
    }

    public var mode: Mode
    /// `-u USER`; nil runs as root.
    public var user: String?
    /// `-g GROUP`.
    public var group: String?
    /// sudo's own options, as typed, in order, with their values.
    public var options: [String]
    /// `NAME=value` words among the options: sudo sets them for the command.
    public var environment: [String]
    public var preservedEnvironment: PreservedEnvironment?
    /// `-D FOLDER`: the command runs in FOLDER.
    public var folder: String?
    /// `-R FOLDER`: the command runs with FOLDER as its root.
    public var chroot: String?
    /// The argv index of the command's first word; nil when there is no command.
    public var commandIndex: Int?
    /// sudo's whole argv, from its first word.
    public var argv: [String]

    public init(
        mode: Mode, user: String? = nil, group: String? = nil, options: [String] = [], environment: [String] = [],
        preservedEnvironment: PreservedEnvironment? = nil, folder: String? = nil, chroot: String? = nil, commandIndex: Int? = nil,
        argv: [String] = []
    ) {
        self.mode = mode
        self.user = user
        self.group = group
        self.options = options
        self.environment = environment
        self.preservedEnvironment = preservedEnvironment
        self.folder = folder
        self.chroot = chroot
        self.commandIndex = commandIndex
        self.argv = argv
    }

    enum ArgumentKind { case none, required, optional }

    /// sudo 1.9.17's short options (src/parse_args.c), and the fewer it takes as sudoedit.
    static let shortOptions = "Aa:BbC:c:D:Eeg:Hh::iKklNnPp:R:r:SsT:t:U:u:Vv"
    static let editShortOptions = "Aa:BC:c:D:g:h::KkNnp:R:r:ST:t:u:V"

    /// sudo's long options in its order, and the option each stands for. "host" stands for
    /// itself: `-h` alone is help. As sudoedit, sudo takes only those from "askpass" on.
    static let longOptions: [(name: String, kind: ArgumentKind, option: String)] = [
        ("background", .none, "b"), ("preserve-env", .optional, "E"), ("edit", .none, "e"), ("set-home", .none, "H"),
        ("login", .none, "i"), ("remove-timestamp", .none, "K"), ("list", .none, "l"), ("preserve-groups", .none, "P"),
        ("shell", .none, "s"), ("other-user", .required, "U"), ("validate", .none, "v"),
        ("askpass", .none, "A"), ("auth-type", .required, "a"), ("bell", .none, "B"), ("close-from", .required, "C"),
        ("login-class", .required, "c"), ("chdir", .required, "D"), ("group", .required, "g"), ("help", .none, "h"),
        ("host", .required, "host"), ("reset-timestamp", .none, "k"), ("no-update", .none, "N"),
        ("non-interactive", .none, "n"), ("prompt", .required, "p"), ("chroot", .required, "R"), ("role", .required, "r"),
        ("stdin", .none, "S"), ("command-timeout", .required, "T"), ("type", .required, "t"), ("user", .required, "u"),
        ("version", .none, "V"),
    ]
    static let editLongFirst = 11

    struct ParseError: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    /// Reads sudo's argv, from its first word, the way sudo 1.9.17 does with macOS's
    /// getopt_long: options until the first word that is neither an option nor a NAME=value
    /// word, or until "--"; long options by exact name or unique prefix; then sudo's own checks
    /// of which options go together. Anything sudo would refuse, or this parser does not
    /// model, is `.unparsed`.
    public static func parse(_ argv: [String]) -> SudoInvocation {
        guard !argv.isEmpty else { return SudoInvocation(mode: .unparsed("no arguments"), argv: argv) }
        do {
            return try parseStrictly(argv)
        } catch let error as ParseError {
            return SudoInvocation(mode: .unparsed(error.reason), argv: argv)
        } catch {
            return SudoInvocation(mode: .unparsed("\(error)"), argv: argv)
        }
    }

    private enum SudoMode { case edit, help, kill, list, validate, version, run, invalidate, check }

    private static func parseStrictly(_ argv: [String]) throws -> SudoInvocation {
        let program = (argv[0] as NSString).lastPathComponent
        let asEdit = program == "sudoedit"
        let shorts = asEdit ? editShortOptions : shortOptions
        let longs = Array(longOptions.dropFirst(asEdit ? editLongFirst : 0))
        var mode: SudoMode? = asEdit ? .edit : nil
        var flags = Set<String>()
        var values: [String: String] = [:]
        var options: [String] = []
        var environment: [String] = []
        var preserved: PreservedEnvironment?
        var longList = false
        var index = 1

        func isAssignment(_ word: String) -> Bool {
            guard let first = word.first, first != "/", first != "=" else { return false }
            return word.contains("=")
        }
        func setOnce(_ key: String, _ value: String, allowEmpty: Bool = false) throws {
            if !allowEmpty && value.isEmpty { throw ParseError("-\(key) needs a value") }
            if values[key] != nil { throw ParseError("-\(key) given twice") }
            values[key] = value
        }
        func setMode(_ next: SudoMode, allowSame: Bool = true) throws {
            if let mode, !(allowSame && mode == next) { throw ParseError("options that sudo does not take together") }
            mode = next
        }

        func apply(_ option: String, value: String?, word: String) throws {
            switch option {
            case "A", "B", "S", "b", "H", "P", "n": flags.insert(option)
            case "a", "c", "r", "t": throw ParseError("-\(option) is not supported by sudo on macOS")
            case "C":
                guard let value, let number = Int(value), number >= 3 else { throw ParseError("-C needs a number of 3 or more") }
                try setOnce("C", String(number))
            case "D", "R", "g", "u": try setOnce(option, value ?? "")
            case "p", "T": try setOnce(option, value ?? "", allowEmpty: true)
            case "U":
                guard let value, !value.isEmpty, values["U"] == nil else { throw ParseError("-U given twice or empty") }
                values["U"] = value
            case "E":
                if let value {
                    let names = value.split(separator: ",").map(String.init)
                    if names.contains(where: { $0.contains("=") }) { throw ParseError("--preserve-env names a variable with =") }
                    if case .names(let earlier) = preserved { preserved = .names(earlier + names) }
                    else if preserved == nil { preserved = .names(names) }
                } else {
                    flags.insert("E")
                    preserved = .all
                }
            case "e":
                try setMode(.edit)
            case "h":
                if let value {
                    try setOnce("host", value)
                } else if word == "-h", index < argv.count, !argv[index].hasPrefix("-"), !isAssignment(argv[index]) {
                    // "-h HOST": a word after "-h" alone names a host.
                    try setOnce("host", argv[index])
                    options.append(argv[index])
                    index += 1
                } else {
                    if let mode, mode != .help, !asEdit { throw ParseError("-h with another mode") }
                    mode = .help
                }
            case "host": try setOnce("host", value ?? "")
            case "i": flags.insert("i")
            case "s": flags.insert("s")
            case "K":
                try setMode(.kill)
                fallthrough
            case "k":
                if values["N"] != nil { throw ParseError("-k with -N") }
                values["k"] = "true"
            case "l":
                if let mode {
                    guard mode == .list else { throw ParseError("-l with another mode") }
                    longList = true
                }
                mode = .list
            case "N":
                if values["k"] != nil { throw ParseError("-N with -k") }
                values["N"] = "false"
            case "v": try setMode(.validate)
            case "V":
                if let mode, mode != .version, !asEdit { throw ParseError("-V with another mode") }
                mode = .version
            default: throw ParseError("unknown option \(option)")
            }
        }

        while index < argv.count {
            let word = argv[index]
            if !word.hasPrefix("-") || word == "-" {
                let afterEnd = index > 1 && argv[index - 1] == "--"
                if !afterEnd && isAssignment(word) {
                    environment.append(word)
                    index += 1
                    continue
                }
                break
            }
            if word == "--" {
                options.append(word)
                index += 1
                break
            }
            options.append(word)
            index += 1
            if word.hasPrefix("--") {
                let body = word.dropFirst(2)
                let equals = body.firstIndex(of: "=")
                let name = String(equals.map { body[..<$0] } ?? body)
                let attached = equals.map { String(body[body.index(after: $0)...]) }
                let match: (name: String, kind: ArgumentKind, option: String)
                if let exact = longs.first(where: { $0.name == name }) {
                    match = exact
                } else {
                    let prefixed = longs.filter { $0.name.hasPrefix(name) }
                    guard prefixed.count == 1, let only = prefixed.first else {
                        throw ParseError(prefixed.isEmpty ? "unknown option --\(name)" : "--\(name) is ambiguous")
                    }
                    match = only
                }
                var value: String?
                switch match.kind {
                case .none:
                    if attached != nil { throw ParseError("--\(match.name) takes no value") }
                case .required:
                    if let attached {
                        value = attached
                    } else {
                        guard index < argv.count else { throw ParseError("--\(match.name) needs a value") }
                        value = argv[index]
                        options.append(argv[index])
                        index += 1
                    }
                case .optional:
                    value = attached
                }
                try apply(match.option, value: value, word: word)
                continue
            }
            var letters = Substring(word.dropFirst())
            while let letter = letters.first {
                letters = letters.dropFirst()
                if letter == "-" || letter == ":" { throw ParseError("unknown option -\(letter)") }
                guard let position = shorts.firstIndex(of: letter) else { throw ParseError("unknown option -\(letter)") }
                let after = shorts[shorts.index(after: position)...]
                let kind: ArgumentKind = after.hasPrefix("::") ? .optional : after.hasPrefix(":") ? .required : .none
                var value: String?
                switch kind {
                case .none: break
                case .required:
                    if !letters.isEmpty {
                        value = String(letters)
                    } else {
                        guard index < argv.count else { throw ParseError("-\(letter) needs a value") }
                        value = argv[index]
                        options.append(argv[index])
                        index += 1
                    }
                    letters = ""
                case .optional:
                    value = letters.isEmpty ? nil : String(letters)
                    letters = ""
                }
                try apply(String(letter), value: value, word: word)
            }
        }

        let command = Array(argv[index...])
        var sudoMode = mode ?? .run
        if mode == nil, values["k"] != nil, command.isEmpty, !flags.contains("s"), !flags.contains("i") {
            sudoMode = .invalidate
        }
        if !command.isEmpty, sudoMode == .list { sudoMode = .check }
        if flags.contains("i") {
            if flags.contains("s") { throw ParseError("-i with -s") }
            if flags.contains("E") { throw ParseError("-i with -E") }
        }
        // The mode flags sudo allows in each mode.
        let modeFlags: Set<String> = ["b", "E", "H", "i", "n", "P", "s"]
        let allowed: Set<String>
        switch sudoMode {
        case .edit: allowed = ["n"]
        case .list, .check, .validate: allowed = ["n"]
        case .help, .kill, .version, .invalidate: allowed = []
        case .run: allowed = modeFlags
        }
        if !flags.intersection(modeFlags).isSubset(of: allowed) { throw ParseError("an option sudo does not take in this mode") }
        if sudoMode == .edit, flags.contains("E") || !environment.isEmpty || preserved != nil {
            throw ParseError("environment options with an edit")
        }
        if values["u"] != nil || values["g"] != nil, ![.edit, .run, .check, .validate].contains(sudoMode) {
            throw ParseError("-u or -g in a mode without a command")
        }
        if values["U"] != nil, sudoMode != .list, sudoMode != .check { throw ParseError("-U without -l") }
        if flags.contains("S"), flags.contains("A") { throw ParseError("-A with -S") }
        if command.isEmpty && sudoMode == .edit { throw ParseError("an edit without files") }
        if !command.isEmpty, ![.run, .edit, .check].contains(sudoMode) { throw ParseError("a command in a mode that runs none") }
        _ = longList

        let resultMode: Mode
        switch sudoMode {
        case .run:
            if flags.contains("s") || flags.contains("i") || command.isEmpty {
                resultMode = .shell(login: flags.contains("i"), command: command)
            } else {
                resultMode = .command(command)
            }
        case .edit: resultMode = .edit(command)
        case .list, .check: resultMode = .list(command)
        case .validate: resultMode = .validate
        case .help, .kill, .version, .invalidate: resultMode = .other
        }
        return SudoInvocation(
            mode: resultMode, user: values["u"], group: values["g"], options: options, environment: environment,
            preservedEnvironment: preserved, folder: values["D"], chroot: values["R"],
            commandIndex: command.isEmpty ? nil : index, argv: argv
        )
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
        case .unparsed: "Run sudo with options stew cannot read"
        }
    }

    /// What runs, shell-quoted, without sudo's options. A shell without a command reads as
    /// the shell itself, so the panel never shows an empty command. `program` is the absolute
    /// path the module resolved for the command's first word: shown in its place, since that
    /// is the file sudo runs. An unparsed command line shows whole, as typed.
    public func displayCommand(program: String = "") -> String {
        switch mode {
        case .command(let command):
            guard !program.isEmpty, !command.isEmpty else { return ShellQuote.join(command) }
            return ShellQuote.join([program] + command.dropFirst())
        case .shell(let login, let command): return command.isEmpty ? (login ? "login shell (sudo -i)" : "shell (sudo -s)") : ShellQuote.join(command)
        case .edit(let files): return "edit " + ShellQuote.join(files)
        case .list(let command): return command.isEmpty ? "sudo -l" : ShellQuote.join(command)
        case .validate: return "sudo -v"
        case .other: return "sudo " + ShellQuote.join(options)
        case .unparsed: return ShellQuote.join(argv)
        }
    }

    public var displayCommand: String { displayCommand() }

    /// The command for the risk check: sudo's whole argv as typed, so the check sees that it
    /// runs as root and every option, including the ones the parser did not read.
    public func riskCommand(argv: [String]) -> String {
        ShellQuote.join(["sudo"] + argv.dropFirst())
    }

    /// The command opens an interactive shell as the target user.
    public var opensShell: Bool {
        if case .shell(_, let command) = mode { return command.isEmpty }
        return false
    }

    public var isUnparsed: Bool {
        if case .unparsed = mode { return true }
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
                        escaped += scalar.value <= 0x7F ? String(format: "\\x%02x", scalar.value) : String(format: "\\u%04x", scalar.value)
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
    /// controls, zero-width characters and other format characters, and spaces other than
    /// the plain one, which look like it but are part of the word.
    public static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: true
        case .spaceSeparator: scalar != " "
        default: false
        }
    }

    /// `text` with every run of `minimum` or more spaces shown as one marker that says how
    /// many there were. Spaces can push the rest of a command past the end of the box or
    /// below its scroll limit, where no one reads it; the marker keeps it in view. Only the
    /// display changes: the signed bytes stay as they are.
    public static func collapsingSpaces(_ text: String, minimum: Int = 4) -> String {
        var result = ""
        var run = 0
        func flush() {
            if run >= minimum { result += " \u{2039}\(run) spaces\u{203A} " } else { result += String(repeating: " ", count: run) }
            run = 0
        }
        for character in text {
            if character == " " {
                run += 1
            } else {
                flush()
                result.append(character)
            }
        }
        flush()
        return result
    }
}

extension SudoChallenge {
    /// The command line, read as sudo reads it. The module reads the options too, as root,
    /// and names the command's first word: when the two readings differ, neither is trusted
    /// and the panel shows the whole argv.
    public var invocation: SudoInvocation {
        let parsed = SudoInvocation.parse(arguments)
        guard !parsed.isUnparsed, parsed.commandIndex != commandIndex else { return parsed }
        return SudoInvocation(mode: .unparsed("stew and the PAM module read the options differently"), argv: arguments)
    }

    /// The command as the panel shows it: what sudo runs, with the program's absolute path,
    /// and long runs of spaces collapsed to a marker.
    public var panelCommand: String {
        ShellQuote.collapsingSpaces(invocation.displayCommand(program: commandPath))
    }

    /// What changes what runs, beyond the command words: each a line the panel shows as a
    /// warning.
    public var warnings: [String] {
        let invocation = invocation
        var lines: [String] = []
        if case .unparsed(let reason) = invocation.mode {
            lines.append("stew cannot read these options the way sudo does (\(reason)). The command shows whole, as typed.")
            return lines
        }
        switch invocation.preservedEnvironment {
        case .all?: lines.append("-E keeps your whole environment. Variables such as PYTHONPATH or NODE_OPTIONS can change what the command does.")
        case .names(let names)?:
            lines.append(names.isEmpty
                ? "--preserve-env= keeps no variables."
                : "Keeps these variables from your environment: \(names.joined(separator: ", ")).")
        case nil: break
        }
        if !invocation.environment.isEmpty {
            lines.append("Sets for the command: \(ShellQuote.collapsingSpaces(ShellQuote.join(invocation.environment))).")
        }
        if case .shell(let login, let command) = invocation.mode {
            if login {
                lines.append("-i starts \(invocation.target)'s login shell" + (command.isEmpty ? "." : ", which runs the command."))
            } else {
                let shellName = shell.isEmpty ? "your shell" : ShellQuote.quote(shell)
                lines.append("-s starts \(shellName) as \(invocation.target)" + (command.isEmpty ? ": a root shell that runs whatever is typed in it." : ", which runs the command.") + " It comes from SHELL in the caller's environment.")
            }
        }
        if case .edit = invocation.mode {
            // sudoedit copies the files, opens the copies in the editor as the user, then
            // writes them back as root: the editor runs as the user, but it decides what the
            // files end up holding.
            let editorName = editor.isEmpty ? "sudo's default editor" : ShellQuote.collapsingSpaces(editor)
            lines.append("sudoedit opens the files in \(editorName), which comes from SUDO_EDITOR, VISUAL or EDITOR in the caller's environment. It runs as you, not as \(invocation.target), and what it saves is written back as \(invocation.target).")
        }
        if let folder = invocation.folder { lines.append("-D runs the command in \(ShellQuote.quote(folder)).") }
        if let chroot = invocation.chroot { lines.append("-R runs the command with \(ShellQuote.quote(chroot)) as its root folder.") }
        if case .command = invocation.mode, commandPath.isEmpty, invocation.folder == nil, invocation.chroot == nil {
            lines.append("sudo's search path (\(securePath.isEmpty ? "secure_path" : securePath)) has no such program, so sudo will not run it.")
        }
        return lines
    }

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
