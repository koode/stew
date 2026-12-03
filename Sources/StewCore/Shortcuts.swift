import Foundation

public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let control = Modifiers(rawValue: 1 << 0)
    public static let option = Modifiers(rawValue: 1 << 1)
    public static let shift = Modifiers(rawValue: 1 << 2)
    public static let command = Modifiers(rawValue: 1 << 3)

    /// macOS menu order: ⌃⌥⇧⌘.
    public var symbols: String {
        var text = ""
        if contains(.control) { text += "⌃" }
        if contains(.option) { text += "⌥" }
        if contains(.shift) { text += "⇧" }
        if contains(.command) { text += "⌘" }
        return text
    }

    static func parse(token: String) -> Modifiers? {
        switch token.lowercased() {
        case "ctrl", "control", "⌃": .control
        case "opt", "option", "alt", "⌥": .option
        case "shift", "⇧": .shift
        case "cmd", "command", "⌘": .command
        default: nil
        }
    }
}

public enum Key: Hashable, Sendable {
    case character(Character)
    case special(Special)

    public enum Special: String, Hashable, Sendable, CaseIterable {
        case `return`, escape, tab, space, delete, left, right, up, down
    }

    static func parse(_ token: String) -> Key? {
        let lowered = token.lowercased()
        switch lowered {
        case "return", "enter", "↩": return .special(.return)
        case "escape", "esc", "⎋": return .special(.escape)
        case "tab", "⇥": return .special(.tab)
        case "space": return .special(.space)
        case "delete", "backspace", "⌫": return .special(.delete)
        case "left", "←": return .special(.left)
        case "right", "→": return .special(.right)
        case "up", "↑": return .special(.up)
        case "down", "↓": return .special(.down)
        default:
            guard lowered.count == 1, let character = lowered.first else { return nil }
            return .character(character)
        }
    }

    public var symbol: String {
        switch self {
        case .character(let character): String(character).uppercased()
        case .special(let special):
            switch special {
            case .return: "↩"
            case .escape: "⎋"
            case .tab: "⇥"
            case .space: "Space"
            case .delete: "⌫"
            case .left: "←"
            case .right: "→"
            case .up: "↑"
            case .down: "↓"
            }
        }
    }
}

public struct Shortcut: Hashable, Sendable, CustomStringConvertible {
    public var modifiers: Modifiers
    public var key: Key

    public init(modifiers: Modifiers, key: Key) {
        self.modifiers = modifiers
        self.key = key
    }

    public var description: String { modifiers.symbols + key.symbol }

    /// One piece of a shortcut as macOS menus draw it: an SF Symbol for modifiers and
    /// special keys, text for letters, digits and punctuation.
    public enum Glyph: Equatable, Sendable {
        case symbol(String)
        case text(String)
    }

    /// The pieces in menu order (⌃⌥⇧⌘, then the key). Text glyphs such as ↩ sit higher
    /// than the modifier symbols, so every special key is a symbol too.
    public var glyphs: [Glyph] {
        var glyphs: [Glyph] = []
        if modifiers.contains(.control) { glyphs.append(.symbol("control")) }
        if modifiers.contains(.option) { glyphs.append(.symbol("option")) }
        if modifiers.contains(.shift) { glyphs.append(.symbol("shift")) }
        if modifiers.contains(.command) { glyphs.append(.symbol("command")) }
        switch key {
        case .character(let character):
            glyphs.append(.text(String(character).uppercased()))
        case .special(let special):
            let name = switch special {
            case .return: "return"
            case .escape: "escape"
            case .tab: "arrow.right.to.line"
            case .space: "space"
            case .delete: "delete.left"
            case .left: "arrow.left"
            case .right: "arrow.right"
            case .up: "arrow.up"
            case .down: "arrow.down"
            }
            glyphs.append(.symbol(name))
        }
        return glyphs
    }

    /// Config text for this shortcut, such as "cmd+shift+." or "ctrl+option+return".
    public var spec: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("option") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        switch key {
        case .character(let character): parts.append(String(character))
        case .special(let special): parts.append(special.rawValue)
        }
        return parts.joined(separator: "+")
    }

    public func adding(_ extra: Modifiers) -> Shortcut {
        Shortcut(modifiers: modifiers.union(extra), key: key)
    }

    public struct ParseError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    /// Parses "ctrl+option" style modifier lists.
    public static func parseModifiers(_ text: String) throws -> Modifiers {
        var result: Modifiers = []
        for token in text.split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) where !token.isEmpty {
            guard let modifier = Modifiers.parse(token: token) else {
                throw ParseError(description: "unknown modifier \"\(token)\"")
            }
            result.insert(modifier)
        }
        return result
    }

    /// A bare key ("y") joins the chord. A full spec ("ctrl+shift+y") stands alone.
    public static func parse(_ text: String, chord: Modifiers) throws -> Shortcut {
        let tokens = text.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // "+" itself as a key arrives as two empty tokens.
        guard let keyToken = tokens.last, !keyToken.isEmpty else {
            throw ParseError(description: "missing key in \"\(text)\"")
        }
        guard let key = Key.parse(keyToken) else {
            throw ParseError(description: "unknown key \"\(keyToken)\" in \"\(text)\"")
        }
        if tokens.count == 1 {
            guard !chord.isEmpty else {
                throw ParseError(description: "\"\(text)\" has no modifier; plain keys would fire while typing")
            }
            return Shortcut(modifiers: chord, key: key)
        }
        let modifiers = try parseModifiers(tokens.dropLast().joined(separator: "+"))
        guard !modifiers.isEmpty, modifiers != .shift else {
            throw ParseError(description: "\"\(text)\" needs control, option or command; plain keys would fire while typing")
        }
        return Shortcut(modifiers: modifiers, key: key)
    }
}

public enum HotkeyAction: String, CaseIterable, Codable, Sendable {
    case approve, deny, dismiss, dismissAll, other, submit, next, previous, grant, extend
    /// A secret input: "Give me 5 min" and "I'll enter it later".
    case enterSoon, enterLater
    /// Opens a request's first image full size. Never answers the request.
    case openImage
}

extension HotkeyAction {
    /// Pressing it on the request in front means the user is answering it there, so its
    /// clock stops for good. Asking for more time is no answer. The note field and
    /// "Allow more…" only pause the clock while they are open: typing or picking in them
    /// counts. Approve, Deny and the like end the request, which leaves no clock to stop.
    public var engages: Bool {
        switch self {
        case .next, .previous, .submit: true
        case .approve, .deny, .dismiss, .dismissAll, .other, .grant, .extend, .enterSoon, .enterLater, .openImage: false
        }
    }
}

/// User config at ~/.config/stew/config.json. Every field is optional.
public struct StewConfig: Codable, Equatable, Sendable {
    public var chord: String
    public var keys: [String: String]
    public var optionKeys: [String]
    /// Extra modifier needed to approve a command the check says auto mode would hard deny.
    public var hardDenyExtra: String
    /// Seconds after a panel appears during which its hotkeys do nothing, so a shortcut
    /// pressed for another app just as the panel shows cannot answer it.
    public var armDelay: Double
    /// Seconds the user has to answer a permission request or question before it
    /// answers itself with "timeout" and a note for Claude. 0 turns the limit off.
    public var responseTimeout: Double
    /// Seconds one "more time" press adds.
    public var extendBy: Double
    /// Where Claude Code's AskUserQuestion goes: "unattended" (background and remote
    /// sessions), "always" or "never". Needs the hooks.
    public var routeQuestions: String
    /// When the Stop hook turns a `needs input:` line in Claude's last message into a
    /// needs item: "unattended" (background and remote sessions), "always" or "never".
    public var autoNeeds: String
    public var sound: String?
    /// A `PanelPlacement.positions` value.
    public var position: String
    /// The display the panel opens on, by its display UUID, after the user dragged the panel
    /// there. Nil, or a display that is not connected: the display with the pointer.
    public var display: String?
    /// The panel's background: a `PanelLook` value. Glass needs macOS 26 or later.
    public var panelLook: String
    /// A short burst of confetti where the panel was, after approving a permission request.
    public var confetti: Bool
    /// Check for a new version at start and once a day, and install it when no request is open.
    public var autoUpdate: Bool
    /// Days of request history to keep.
    public var historyDays: Int
    /// The stew item in the menu bar. Off, it still shows while a needs item is open.
    public var menuBar: Bool
    /// The look of the menu bar icon: a `MenuBarIconStyle` value.
    public var menuBarIcon: String
    /// The hour, 0 to 23 local time, that Pause stew ▸ Until 08:00 ends at, today while it is still ahead, else tomorrow.
    public var pauseMorningHour: Int
    public var classifier: ClassifierConfig
    /// When open requests go to paired iPhones.
    public var phone: PhoneConfig
    /// Where the stew account lives.
    public var account: AccountConfig
    /// Whether the user went through the setup window.
    public var setup: SetupConfig

    public struct ClassifierConfig: Codable, Equatable, Sendable {
        public var enabled: Bool
        public var model: String
        public var claudePath: String?
        public var timeoutSeconds: Double
        /// How many of the user's recent messages to show the check, for intent.
        public var recentUserMessages: Int
        /// A critical action needs the stronger approve shortcut, as a hard deny does.
        public var criticalNeedsStrongApprove: Bool
        /// Seconds added to the time to answer for a high or critical action. 0 adds none.
        public var highExtraTime: Double
        /// Which levels need an extra confirmation before the iPhone approves them:
        /// a `SeverityRules.PhoneScope` value.
        public var phoneConfirmation: String
        /// Which tool checks a request: a `RiskCheckBackend` value, `agent` by default.
        public var backend: String
        /// The model `codex exec` checks with.
        public var codexModel: String
        public var codexPath: String?

        public init(
            enabled: Bool = true, model: String = "haiku", claudePath: String? = nil, timeoutSeconds: Double = 60, recentUserMessages: Int = 6,
            criticalNeedsStrongApprove: Bool = true, highExtraTime: Double = 60, phoneConfirmation: String = SeverityRules.PhoneScope.highAndCritical,
            backend: String = RiskCheckBackend.agent.rawValue, codexModel: String = RiskCheck.defaultCodexModel, codexPath: String? = nil
        ) {
            self.enabled = enabled
            self.model = model
            self.claudePath = claudePath
            self.timeoutSeconds = timeoutSeconds
            self.recentUserMessages = recentUserMessages
            self.criticalNeedsStrongApprove = criticalNeedsStrongApprove
            self.highExtraTime = highExtraTime
            self.phoneConfirmation = phoneConfirmation
            self.backend = backend
            self.codexModel = codexModel
            self.codexPath = codexPath
        }

        public init(from decoder: Decoder) throws {
            let defaults = ClassifierConfig()
            let container = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
            model = try container.decodeIfPresent(String.self, forKey: .model) ?? defaults.model
            claudePath = try container.decodeIfPresent(String.self, forKey: .claudePath)
            timeoutSeconds = try container.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? defaults.timeoutSeconds
            recentUserMessages = try container.decodeIfPresent(Int.self, forKey: .recentUserMessages) ?? defaults.recentUserMessages
            criticalNeedsStrongApprove = try container.decodeIfPresent(Bool.self, forKey: .criticalNeedsStrongApprove) ?? defaults.criticalNeedsStrongApprove
            highExtraTime = try container.decodeIfPresent(Double.self, forKey: .highExtraTime) ?? defaults.highExtraTime
            phoneConfirmation = try container.decodeIfPresent(String.self, forKey: .phoneConfirmation) ?? defaults.phoneConfirmation
            backend = try container.decodeIfPresent(String.self, forKey: .backend) ?? defaults.backend
            codexModel = try container.decodeIfPresent(String.self, forKey: .codexModel) ?? defaults.codexModel
            codexPath = try container.decodeIfPresent(String.self, forKey: .codexPath)
        }
    }

    /// Command chord. Deny is ⌘D (the macOS "Don't Save" key) rather than ⌘⌫, which deletes
    /// a line while typing. Dismiss is ⌘. (the macOS cancel key) rather than ⌘W, which closes
    /// terminal tabs. Question paging is ⌘] / ⌘[ rather than ⌘← / ⌘→, which move the cursor.
    /// Open image is ⌘Y, Finder's Quick Look key.
    public static let defaultKeys: [String: String] = [
        HotkeyAction.approve.rawValue: "return",
        HotkeyAction.deny.rawValue: "d",
        HotkeyAction.dismiss.rawValue: ".",
        HotkeyAction.dismissAll.rawValue: "cmd+shift+.",
        HotkeyAction.other.rawValue: "o",
        HotkeyAction.submit.rawValue: "return",
        HotkeyAction.next.rawValue: "]",
        HotkeyAction.previous.rawValue: "[",
        HotkeyAction.grant.rawValue: "g",
        HotkeyAction.extend.rawValue: "e",
        HotkeyAction.enterSoon.rawValue: "5",
        HotkeyAction.enterLater.rawValue: "l",
        HotkeyAction.openImage.rawValue: "y",
    ]

    public init() {
        chord = "cmd"
        keys = Self.defaultKeys
        optionKeys = ["1", "2", "3", "4"]
        hardDenyExtra = "shift"
        armDelay = 0.5
        responseTimeout = 60
        extendBy = 120
        routeQuestions = QuestionRouting.unattended
        autoNeeds = QuestionRouting.unattended
        sound = "Glass"
        position = "top-right"
        panelLook = PanelLook.solid
        confetti = false
        autoUpdate = true
        historyDays = History.defaultKeepDays
        menuBar = true
        menuBarIcon = MenuBarIconStyle.color
        pauseMorningHour = PauseChoice.defaultMorningHour
        classifier = ClassifierConfig()
        phone = PhoneConfig()
        account = AccountConfig()
        setup = SetupConfig()
    }

    public init(from decoder: Decoder) throws {
        let defaults = StewConfig()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chord = try container.decodeIfPresent(String.self, forKey: .chord) ?? defaults.chord
        let overrides = try container.decodeIfPresent([String: String].self, forKey: .keys) ?? [:]
        keys = defaults.keys.merging(overrides) { _, override in override }
        optionKeys = try container.decodeIfPresent([String].self, forKey: .optionKeys) ?? defaults.optionKeys
        hardDenyExtra = try container.decodeIfPresent(String.self, forKey: .hardDenyExtra) ?? defaults.hardDenyExtra
        armDelay = try container.decodeIfPresent(Double.self, forKey: .armDelay) ?? defaults.armDelay
        responseTimeout = try container.decodeIfPresent(Double.self, forKey: .responseTimeout) ?? defaults.responseTimeout
        extendBy = try container.decodeIfPresent(Double.self, forKey: .extendBy) ?? defaults.extendBy
        routeQuestions = try container.decodeIfPresent(String.self, forKey: .routeQuestions) ?? defaults.routeQuestions
        autoNeeds = try container.decodeIfPresent(String.self, forKey: .autoNeeds) ?? defaults.autoNeeds
        sound = try container.decodeIfPresent(String.self, forKey: .sound) ?? defaults.sound
        position = try container.decodeIfPresent(String.self, forKey: .position) ?? defaults.position
        display = try container.decodeIfPresent(String.self, forKey: .display)
        panelLook = try container.decodeIfPresent(String.self, forKey: .panelLook) ?? defaults.panelLook
        confetti = try container.decodeIfPresent(Bool.self, forKey: .confetti) ?? defaults.confetti
        autoUpdate = try container.decodeIfPresent(Bool.self, forKey: .autoUpdate) ?? defaults.autoUpdate
        historyDays = try container.decodeIfPresent(Int.self, forKey: .historyDays) ?? defaults.historyDays
        menuBar = try container.decodeIfPresent(Bool.self, forKey: .menuBar) ?? defaults.menuBar
        let iconStyle = try container.decodeIfPresent(String.self, forKey: .menuBarIcon) ?? defaults.menuBarIcon
        menuBarIcon = MenuBarIconStyle.all.contains(iconStyle) ? iconStyle : defaults.menuBarIcon
        let morningHour = try container.decodeIfPresent(Int.self, forKey: .pauseMorningHour) ?? defaults.pauseMorningHour
        pauseMorningHour = (0...23).contains(morningHour) ? morningHour : defaults.pauseMorningHour
        classifier = try container.decodeIfPresent(ClassifierConfig.self, forKey: .classifier) ?? defaults.classifier
        phone = try container.decodeIfPresent(PhoneConfig.self, forKey: .phone) ?? defaults.phone
        account = try container.decodeIfPresent(AccountConfig.self, forKey: .account) ?? defaults.account
        setup = try container.decodeIfPresent(SetupConfig.self, forKey: .setup) ?? defaults.setup
    }
}

/// Values of `StewConfig.menuBarIcon`.
public enum MenuBarIconStyle {
    /// The app icon: the cream pot on a paprika tile.
    public static let color = "color"
    /// The pot alone as a template image, which macOS tints like its own icons.
    public static let monochrome = "monochrome"
    public static let all = [color, monochrome]
}

/// Values of `StewConfig.panelLook`.
public enum PanelLook {
    public static let solid = "solid"
    /// macOS's Liquid Glass, tinted so text stays readable over busy windows.
    public static let glass = "glass"
}

/// The parsed, conflict-checked shortcuts.
public struct Keymap: Equatable, Sendable {
    public var actions: [HotkeyAction: Shortcut]
    public var options: [Shortcut]
    public var hardDenyExtra: Modifiers

    public subscript(action: HotkeyAction) -> Shortcut { actions[action]! }

    public init(config: StewConfig) throws {
        let chord = try Shortcut.parseModifiers(config.chord)
        var actions: [HotkeyAction: Shortcut] = [:]
        for action in HotkeyAction.allCases {
            let text = config.keys[action.rawValue] ?? StewConfig.defaultKeys[action.rawValue]!
            actions[action] = try Shortcut.parse(text, chord: chord)
        }
        let options = try config.optionKeys.prefix(4).map { try Shortcut.parse($0, chord: chord) }
        guard options.count == 4 else {
            throw Shortcut.ParseError(description: "optionKeys needs 4 keys, got \(options.count)")
        }
        hardDenyExtra = try Shortcut.parseModifiers(config.hardDenyExtra)

        // Two actions on one shortcut would make a panel ambiguous. Only shortcuts live on
        // the same kind of panel can collide: approve and submit may share a key.
        let optionNames = options.enumerated().map { ("option \($0.offset + 1)", $0.element) }
        func named(_ group: [HotkeyAction]) -> [(String, Shortcut)] {
            group.map { ($0.rawValue, actions[$0]!) }
        }
        // Any request can have images, so opening one is on every kind of panel.
        let common: [HotkeyAction] = [.dismiss, .dismissAll, .openImage]
        let approveExtra = ("approve past a hard deny, or always", actions[.approve]!.adding(hardDenyExtra))
        let groups = [
            named(common + [.approve, .deny, .other, .grant, .extend]) + [approveExtra],
            named(common + [.approve, .grant, .extend]) + [approveExtra] + optionNames,
            named(common + [.approve]),
            named(common + [.other, .submit, .next, .previous, .extend]) + optionNames,
            named(common + [.other, .submit, .extend, .enterSoon, .enterLater]),
        ]
        for group in groups {
            var seen: [Shortcut: String] = [:]
            for (name, shortcut) in group {
                if let earlier = seen[shortcut], earlier != name {
                    throw Shortcut.ParseError(description: "\(shortcut) is bound to both \(earlier) and \(name)")
                }
                seen[shortcut] = name
            }
        }
        self.actions = actions
        self.options = options
    }
}

extension StewConfig {
    /// A change from a settings window, applied to config.json as it is on disk now
    /// rather than to the copy the window loaded, so one window's write never reverts a
    /// key another window, the daemon or an editor changed meanwhile. A file that is
    /// missing or does not decode starts from `loaded`. Throws when the keys would clash.
    public static func updatingFile(
        _ file: Data?, loaded: StewConfig, change: (inout StewConfig) -> Void
    ) throws -> (config: StewConfig, keymap: Keymap, data: Data) {
        var updated = file.flatMap { try? JSONDecoder().decode(StewConfig.self, from: $0) } ?? loaded
        change(&updated)
        let keymap = try Keymap(config: updated)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (updated, keymap, try encoder.encode(updated))
    }
}

extension StewConfig {
    /// Confetti follows an approved permission request, also one approved together with
    /// an "Allow more…" choice. Answers to questions and notifications get none.
    public func celebrates(_ response: StewResponse, to prompt: Prompt) -> Bool {
        guard confetti, response.status == .approved else { return false }
        if case .permission = prompt { return true }
        return false
    }
}
