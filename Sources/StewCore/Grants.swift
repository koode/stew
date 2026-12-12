import Foundation

/// A tool call that Claude Code's auto mode blocked, as shown in the panel.
public struct BlockedCall: Codable, Equatable, Sendable {
    public var toolName: String
    /// Rule category from the denial, such as "Destructive or Unwanted Actions".
    public var category: String?
    /// The raw denial reason.
    public var reason: String
    /// The category is a hard deny rule: no grants beyond a single approval.
    public var hardDeny: Bool
    /// Absolute project folder (git root, else the session folder) that grants apply to.
    public var projectRoot: String
    /// Allow-rule candidates for a Bash command, secrets already wildcarded.
    public var suggestions: [RuleSuggestion]
    /// stew's own risk check of the call: auto mode tells only the category, so this says
    /// what in the call is risky. Nil while it runs, when it failed, or when it is off.
    public var explanation: RiskAssessment?

    public init(toolName: String, category: String?, reason: String, hardDeny: Bool, projectRoot: String, suggestions: [RuleSuggestion], explanation: RiskAssessment? = nil) {
        self.toolName = toolName
        self.category = category
        self.reason = reason
        self.hardDeny = hardDeny
        self.projectRoot = projectRoot
        self.suggestions = suggestions
        self.explanation = explanation
    }

    /// The call as History keeps it: secrets in the explanation replaced by ••••, like
    /// the command.
    public var forHistory: BlockedCall {
        var copy = self
        copy.explanation?.summary = CommandText.masked(explanation?.summary ?? "")
        copy.explanation?.riskyPart = explanation?.riskyPart.map { CommandText.masked($0) }
        return copy
    }

    /// Scopes the user can grant, in panel order: rule suggestions, then the category.
    public var grantScopes: [GrantChoice.Scope] {
        guard !hardDeny else { return [] }
        var scopes = suggestions.map { GrantChoice.Scope(kind: $0.kind == .exact ? .exact : .pattern, value: $0.pattern) }
        if let category {
            scopes.append(GrantChoice.Scope(kind: .category, value: category))
        }
        return Array(scopes.prefix(4))
    }

    /// "[Destructive or Unwanted Actions]" → "Destructive or Unwanted Actions".
    public static func category(fromReason reason: String) -> String? {
        let trimmed = reason.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { return nil }
        let name = trimmed[trimmed.index(after: trimmed.startIndex)..<close].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Denials Claude Code will not let the model retry, so asking would be pointless.
    public static func isRetryable(reason: String) -> Bool {
        let lowered = reason.lowercased()
        return !(lowered.hasPrefix("auto mode could not evaluate") || lowered.hasPrefix("classifier unavailable"))
    }

    /// Rule names from the `hard_deny` list of `claude auto-mode config`.
    public static func hardDenyNames(policyJSON: Data) -> Set<String> {
        guard let object = try? JSONSerialization.jsonObject(with: policyJSON) as? [String: Any],
              let rules = object["hard_deny"] as? [String] else { return [] }
        return Set(rules.compactMap { rule in
            guard let colon = rule.firstIndex(of: ":") else { return nil }
            let name = rule[..<colon].split(separator: "[").first.map(String.init) ?? ""
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty || trimmed.count > 60 ? nil : trimmed
        })
    }
}

/// What the user chose beyond a single approval.
public struct GrantChoice: Codable, Equatable, Sendable {
    public struct Scope: Codable, Equatable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case exact, pattern, category }
        public var kind: Kind
        /// Rule pattern for exact and pattern, category name for category.
        public var value: String

        public init(kind: Kind, value: String) {
            self.kind = kind
            self.value = value
        }
    }

    public enum Duration: String, Codable, Sendable { case hour, always }

    public var scope: Scope
    public var duration: Duration

    public init(scope: Scope, duration: Duration) {
        self.scope = scope
        self.duration = duration
    }

    /// Command rules kept forever belong in Claude Code's own allow list, which it
    /// enforces itself. Everything else lives in stew's grant store.
    public var writesClaudeRule: Bool { duration == .always && scope.kind != .category }
}

/// A stored permission. `once` and `denyNote` are consumed by the retry they answer.
public struct Grant: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Lets one identical retry through.
        case once
        /// Blocks the retry and hands the user's note to Claude as the reason.
        case denyNote
        /// Bash commands matching a pattern, in one project, until expiry.
        case pattern
        /// Calls auto mode blocks under one category, in one project.
        case category
        /// A rule stew wrote into a Claude Code settings file; listed so it can be revoked.
        case claudeRule
    }

    public var id: UUID
    public var kind: Kind
    public var toolName: String
    /// Exact call key, pattern, category name or rule content.
    public var value: String
    public var sessionID: String?
    /// The subagent that made the call; nil for the main agent.
    public var agentID: String?
    /// For once: Claude has not sent the retry yet. The first different call to the same
    /// tool, from the same agent, is denied with the approved input, once.
    public var awaitsRetry: Bool?
    public var projectRoot: String?
    public var note: String?
    /// For claudeRule: the settings file holding the rule.
    public var settingsPath: String?
    public var created: Date
    public var expires: Date?

    public init(
        id: UUID = UUID(),
        kind: Kind,
        toolName: String,
        value: String,
        sessionID: String? = nil,
        agentID: String? = nil,
        awaitsRetry: Bool? = nil,
        projectRoot: String? = nil,
        note: String? = nil,
        settingsPath: String? = nil,
        created: Date = Date(),
        expires: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.toolName = toolName
        self.value = value
        self.sessionID = sessionID
        self.agentID = agentID
        self.awaitsRetry = awaitsRetry
        self.projectRoot = projectRoot
        self.note = note
        self.settingsPath = settingsPath
        self.created = created
        self.expires = expires
    }

    public func isLive(at now: Date) -> Bool {
        expires.map { $0 > now } ?? true
    }

    /// Shown in the approvals window.
    public var isStanding: Bool { kind == .pattern || kind == .category || kind == .claudeRule }
}

/// Decisions over the grant list. Pure: callers load and save the list.
public enum GrantBook {
    /// One-shot approvals live briefly: long enough for Claude to retry.
    public static let onceLifetime: TimeInterval = 15 * 60

    public enum PreToolDecision: Equatable, Sendable {
        case allow
        case deny(note: String)
        /// Deny a changed retry and give Claude the input the user approved.
        case redirect(toolName: String, approvedInput: String)
    }

    /// PreToolUse: an approved retry, a denial note, a standing pattern grant, or a
    /// redirect to the approved input. Claude Code tells Claude only that it may retry,
    /// so Claude often sends a changed call, which auto mode then blocks again. The first
    /// different call to the same tool after an approval is denied with the approved
    /// input, so Claude can send the call the user approved.
    public static func preToolUse(
        grants: inout [Grant],
        call: HookCall,
        projectRoot: () -> String,
        now: Date = Date()
    ) -> PreToolDecision? {
        grants.removeAll { !$0.isLive(at: now) }
        if let index = grants.firstIndex(where: {
            ($0.kind == .once || $0.kind == .denyNote) && $0.toolName == call.toolName && $0.value == call.key && $0.sessionID == call.sessionID
        }) {
            let grant = grants.remove(at: index)
            return grant.kind == .once ? .allow : .deny(note: grant.note ?? "Denied by the user.")
        }
        if call.toolName == "Bash", let command = call.command, !CommandText.isCompound(command),
           grants.contains(where: { $0.kind == .pattern }) {
            let root = projectRoot()
            let matched = grants.contains {
                $0.kind == .pattern && $0.projectRoot == root && CommandText.matches(pattern: $0.value, command: command)
            }
            if matched { return .allow }
        }
        if let index = grants.firstIndex(where: {
            $0.kind == .once && $0.awaitsRetry == true && $0.toolName == call.toolName && $0.sessionID == call.sessionID && $0.agentID == call.agentID
        }) {
            grants[index].awaitsRetry = nil
            return .redirect(toolName: call.toolName, approvedInput: grants[index].value)
        }
        return nil
    }

    /// PermissionDenied: a live category grant for this project and tool.
    public static func categoryGrant(grants: [Grant], toolName: String, category: String?, projectRoot: String, now: Date = Date()) -> Grant? {
        guard let category else { return nil }
        return grants.first {
            $0.kind == .category && $0.isLive(at: now) && $0.value == category && $0.projectRoot == projectRoot
        }
    }

    /// An approval given while Claude waits: it lets the identical retry through and
    /// redirects the first changed one.
    public static func once(for call: HookCall, now: Date = Date()) -> Grant {
        Grant(
            kind: .once, toolName: call.toolName, value: call.key, sessionID: call.sessionID, agentID: call.agentID,
            awaitsRetry: true, created: now, expires: now.addingTimeInterval(onceLifetime)
        )
    }

    /// A late approval of a blocked call: one identical retry may pass. It lives as long
    /// as the late answer that tells Claude to retry, and replaces any earlier one-shot
    /// grant or denial note for the same call, such as the "did not respond in time" note.
    public static func approveLate(grants: inout [Grant], toolName: String, callKey: String, sessionID: String, now: Date = Date()) {
        grants.removeAll {
            ($0.kind == .once || $0.kind == .denyNote) && $0.toolName == toolName && $0.value == callKey && $0.sessionID == sessionID
        }
        grants.append(Grant(kind: .once, toolName: toolName, value: callKey, sessionID: sessionID, created: now, expires: now.addingTimeInterval(LateMailbox.lifetime)))
    }

    public static func denyNote(for call: HookCall, note: String, now: Date = Date()) -> Grant {
        Grant(kind: .denyNote, toolName: call.toolName, value: call.key, sessionID: call.sessionID, note: note, created: now, expires: now.addingTimeInterval(onceLifetime))
    }

    /// The standing grant for a choice kept in stew's store (not a Claude rule).
    public static func standing(_ choice: GrantChoice, toolName: String, projectRoot: String, now: Date = Date()) -> Grant? {
        guard !choice.writesClaudeRule else { return nil }
        let expires = choice.duration == .hour ? now.addingTimeInterval(3600) : nil
        let kind: Grant.Kind = choice.scope.kind == .category ? .category : .pattern
        return Grant(kind: kind, toolName: kind == .category ? "*" : toolName, value: choice.scope.value, projectRoot: projectRoot, created: now, expires: expires)
    }
}

/// One tool call as a hook sees it.
public struct HookCall: Equatable, Sendable {
    public var event: String
    public var sessionID: String?
    /// The subagent the hook fired in; nil for the main agent.
    public var agentID: String?
    public var cwd: String
    public var transcriptPath: String?
    public var toolName: String
    /// Canonical JSON of the tool input: identical calls have identical keys.
    public var key: String
    public var command: String?
    public var description: String?
    /// Short text for the panel when the tool is not Bash: a path, a URL or the input.
    public var summary: String
    public var reason: String?
    /// Claude Code's permission mode, such as "auto"; nil when the agent does not say.
    public var permissionMode: String?

    public struct ParseError: Error, CustomStringConvertible {
        public let description: String
    }

    public static func parse(_ data: Data) throws -> HookCall {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError(description: "hook input is not a JSON object")
        }
        guard let toolName = object["tool_name"] as? String else {
            throw ParseError(description: "hook input has no tool_name")
        }
        let input = object["tool_input"] as? [String: Any] ?? [:]
        let keyData = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        let key = String(decoding: keyData, as: UTF8.self)
        let command = input["command"] as? String
        let summary: String
        if let command {
            summary = command
        } else if let path = (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String {
            summary = path
        } else if let url = input["url"] as? String {
            summary = url
        } else if let code = input["code"] as? String {
            summary = code
        } else {
            summary = key
        }
        return HookCall(
            event: object["hook_event_name"] as? String ?? "",
            sessionID: object["session_id"] as? String,
            agentID: (object["agent_id"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            cwd: object["cwd"] as? String ?? FileManager.default.currentDirectoryPath,
            transcriptPath: object["transcript_path"] as? String,
            toolName: toolName,
            key: key,
            command: command,
            description: input["description"] as? String,
            summary: summary,
            reason: object["reason"] as? String,
            permissionMode: object["permission_mode"] as? String
        )
    }

    public init(event: String, sessionID: String?, agentID: String? = nil, cwd: String, transcriptPath: String? = nil, toolName: String, key: String, command: String?, description: String?, summary: String, reason: String?, permissionMode: String? = nil) {
        self.event = event
        self.sessionID = sessionID
        self.agentID = agentID
        self.cwd = cwd
        self.transcriptPath = transcriptPath
        self.toolName = toolName
        self.key = key
        self.command = command
        self.description = description
        self.summary = summary
        self.reason = reason
        self.permissionMode = permissionMode
    }

    /// The tool Claude Code's Code Mode runs Claude's JavaScript with; its input is `code`.
    public static let codeModeTool = "REPL"

    /// What the panel says a blocked call wants to do.
    public var blockedAction: String {
        if let description { return description }
        return toolName == Self.codeModeTool ? "Run code" : "Use the \(toolName) tool"
    }

    /// The text the panel shows and the risk check reads: the command, the code, or the
    /// tool with its path, URL or input.
    public var blockedCommand: String? {
        switch toolName {
        case "Bash": command
        case Self.codeModeTool: summary
        default: "\(toolName): \(summary)"
        }
    }
}

/// Whether a Claude Code AskUserQuestion call should be answered in stew.
public enum QuestionRouting {
    public static let unattended = "unattended"
    public static let always = "always"
    public static let never = "never"

    /// Claude Code sets CLAUDE_CODE_SESSION_ATTENDED to 1 when someone is at the terminal
    /// and 0 for background and remote sessions. Without the variable, the terminal keeps
    /// the question.
    public static func shouldRoute(mode: String, attended: String?) -> Bool {
        switch mode {
        case always: return true
        case unattended: return attended == "0"
        default: return false
        }
    }

    /// A question that stays in the terminal (an attended session, or a hook that could
    /// not reach stew) reaches Claude Code's PermissionRequest hook too. stew then shows it
    /// next to the terminal's own prompt, and the first answer counts, unless the user
    /// keeps every question in the terminal.
    public static func showsBesideTerminal(mode: String) -> Bool {
        mode == unattended || mode == always
    }
}

/// JSON a hook prints on stdout.
public enum HookOutput {
    /// Answers AskUserQuestion from PreToolUse: the original input with an `answers`
    /// object added.
    public static func answeringQuestions(inputJSON: String, answers: [String: String]) -> String? {
        guard let input = answeredInput(inputJSON: inputJSON, answers: answers) else { return nil }
        return encode(["hookSpecificOutput": [
            "hookEventName": "PreToolUse",
            "permissionDecision": "allow",
            "updatedInput": input,
        ]])
    }

    /// Answers AskUserQuestion from Claude Code's PermissionRequest hook, the same way.
    /// Claude Code only: Codex fails closed on `updatedInput`.
    public static func permissionRequestAnsweringQuestions(inputJSON: String, answers: [String: String]) -> String? {
        guard let input = answeredInput(inputJSON: inputJSON, answers: answers) else { return nil }
        return encode(["hookSpecificOutput": [
            "hookEventName": "PermissionRequest",
            "decision": ["behavior": "allow", "updatedInput": input],
        ]])
    }

    private static func answeredInput(inputJSON: String, answers: [String: String]) -> [String: Any]? {
        guard var input = try? JSONSerialization.jsonObject(with: Data(inputJSON.utf8)) as? [String: Any] else { return nil }
        input["answers"] = answers
        return input
    }

    private static func encode(_ output: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Refuses a tool call with a reason Claude reads, such as "the user did not answer".
    public static func deny(reason: String) -> String {
        let output: [String: Any] = ["hookSpecificOutput": [
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        ]]
        let data = (try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    public static func retry() -> String {
        #"{"hookSpecificOutput":{"hookEventName":"PermissionDenied","retry":true}}"#
    }

    public static func preToolUse(_ decision: GrantBook.PreToolDecision) -> String {
        preToolUse(decision, additionalContext: nil) ?? ""
    }

    /// PreToolUse with a grant decision, late answers for Claude's context, or both.
    /// Nil when there is neither, so the hook prints nothing.
    public static func preToolUse(_ decision: GrantBook.PreToolDecision?, additionalContext: String?) -> String? {
        var specific: [String: Any] = ["hookEventName": "PreToolUse"]
        switch decision {
        case .allow:
            specific["permissionDecision"] = "allow"
            specific["permissionDecisionReason"] = "Approved by the user in stew"
        case .deny(let note):
            specific["permissionDecision"] = "deny"
            specific["permissionDecisionReason"] = "The user denied this in stew: \(note)"
        case .redirect(let toolName, let approvedInput):
            specific["permissionDecision"] = "deny"
            specific["permissionDecisionReason"] = RetryRule.redirect(toolName: toolName, approvedInput: approvedInput)
        case nil:
            break
        }
        if let additionalContext { specific["additionalContext"] = additionalContext }
        guard specific.count > 1 else { return nil }
        return encode(["hookSpecificOutput": specific])
    }

    /// SessionStart or SubagentStart: the retry rule goes into Claude's context.
    public static func startContext(event: String) -> String {
        encode(["hookSpecificOutput": ["hookEventName": event, "additionalContext": RetryRule.text]])
    }

    /// UserPromptSubmit: late answers go into the context of the user's new message.
    public static func promptContext(_ additionalContext: String) -> String {
        encode(["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": additionalContext]])
    }

    /// Stop: keeps Claude going with the late answers as the reason. Only for a session
    /// that has answers waiting; with none the hook prints nothing and Claude stops.
    public static func blockStop(reason: String) -> String {
        encode(["decision": "block", "reason": reason])
    }

    private static func encode(_ output: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// Edits Claude Code settings JSON, keeping every key it does not own.
public enum ClaudeSettings {
    public struct EditError: Error, CustomStringConvertible {
        public let description: String
    }

    static func object(from data: Data?) throws -> [String: Any] {
        guard let data, !data.isEmpty else { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EditError(description: "settings file is not a JSON object")
        }
        return object
    }

    static func data(from object: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }

    public static func addingAllowRule(_ rule: String, to data: Data?) throws -> Data {
        var object = try object(from: data)
        var permissions = object["permissions"] as? [String: Any] ?? [:]
        var allow = permissions["allow"] as? [String] ?? []
        if !allow.contains(rule) { allow.append(rule) }
        permissions["allow"] = allow
        object["permissions"] = permissions
        return try self.data(from: object)
    }

    public static func removingAllowRule(_ rule: String, from data: Data?) throws -> Data {
        var object = try object(from: data)
        guard var permissions = object["permissions"] as? [String: Any],
              var allow = permissions["allow"] as? [String] else { return try self.data(from: object) }
        allow.removeAll { $0 == rule }
        permissions["allow"] = allow
        object["permissions"] = permissions
        return try self.data(from: object)
    }

    public static func installingHooks(executable: String, deniedTimeout: Int, into data: Data?) throws -> Data {
        try HookFile.installing(CodingAgent.claudeCode.stewHooks(waitTimeout: deniedTimeout), executable: executable, into: data)
    }

    /// Nil when the file holds none of stew's hooks: the file must then stay untouched,
    /// byte for byte, instead of being re-serialized.
    public static func removingHooks(executable: String, from data: Data?) throws -> Data? {
        try HookFile.removing(events: hookEvents, executable: executable, from: data)
    }

    /// Every event stew hooks into, from the hook list, so uninstall finds every hook.
    static var hookEvents: [String] {
        Array(Set(CodingAgent.claudeCode.stewHooks(waitTimeout: CodingAgent.hookWaitTimeout).map(\.event))).sorted()
    }

    public typealias HookState = HookInstallState

    public static func hookState(executable: String, in data: Data?) -> HookState {
        // The timeout is not part of the command, so any value finds the same hooks.
        HookFile.state(of: CodingAgent.claudeCode.stewHooks(waitTimeout: 0), executable: executable, in: data)
    }

    public static func hasHooks(executable: String, in data: Data?) -> Bool {
        hookState(executable: executable, in: data) == .complete
    }
}

/// What Claude needs to know to use an approval from stew. After an auto mode denial,
/// Claude Code tells Claude only that it may retry, so stew says up front what that
/// means: the user answered in stew, and only the identical call goes through.
public enum RetryRule {
    public static let retryMessage = "The PermissionDenied hook indicated you may retry this tool call"

    public static let text = """
        stew answers auto mode denials. When auto mode denies a tool call and the next message says "\(retryMessage)", the user answered that call in stew. Send the identical call again at once: the same tool and the same input, with every field (command, description, timeout) unchanged. Do not shorten it, split it or replace it with a safer method. If the user approved it, stew lets it through once. If the user declined it, stew denies it with the user's note. stew denies the first changed call to the same tool and gives you the approved input.
        """

    public static func redirect(toolName: String, approvedInput: String) -> String {
        "The user approved your previous \(toolName) call in stew, but this call is different, and only the identical call goes through. Send the approved call again with exactly this input, every field unchanged: \(approvedInput). If you no longer need it, send this call again: it then goes through the normal checks."
    }
}
