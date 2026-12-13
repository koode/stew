import Foundation

/// How one LocalAuthentication evaluation ended.
public enum SudoAuthResult: Equatable, Sendable {
    case matched
    /// The user closed the prompt.
    case userCancelled
    /// stew ended it, such as when the password dialog took over or the request left.
    case appCancelled
    /// The system ended it, such as when another window took the keyboard.
    case systemCancelled
    case lockedOut
    case notAvailable
    /// No match, or another error.
    case failed
}

/// What the host of the machine does next.
public enum SudoAuthEffect: Equatable, Sendable {
    /// Make a fresh context for `attempt`, show it in the embedded Touch ID view and evaluate
    /// it once the view is in a window.
    case evaluateTouchID(attempt: Int)
    /// Evaluate a fresh context with the password allowed, in the system dialog.
    case evaluatePassword(attempt: Int)
    /// End the running evaluation of `attempt` and invalidate its context.
    case cancel(attempt: Int)
    /// The user matched in `attempt`: sign the challenge with that context, then invalidate it.
    case sign(attempt: Int)
}

/// The states of approving one sudo request, as pure logic: the panel feeds it events and runs
/// the effects. Every attempt has a number, and results of an older attempt are ignored, so a
/// late answer of a cancelled evaluation never signs. Nothing is ever reused: each attempt is a
/// new context, and each match signs once.
public struct SudoAuthMachine: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Touch ID cannot be used; only the password button works.
        case touchIDUnavailable
        /// The Touch ID box waits for a click.
        case ready
        /// The embedded view waits for a finger.
        case scanning
        /// The system dialog asks for Touch ID or the password.
        case password
        /// A match: the challenge is being signed.
        case signing
        /// Signed and sent; the request leaves the panel.
        case done
    }

    public private(set) var phase: Phase = .ready
    public private(set) var attempt = 0
    /// Why the last attempt did not approve, for the line under the Touch ID box.
    public private(set) var message: String?
    /// How many attempts failed, so the panel can shake once per failure.
    public private(set) var failures = 0

    public init(touchIDAvailable: Bool) {
        phase = touchIDAvailable ? .ready : .touchIDUnavailable
        if !touchIDAvailable { message = "Touch ID is not available. Use your password." }
    }

    /// A click on the Touch ID box.
    public mutating func startTouchID() -> [SudoAuthEffect] {
        guard phase == .ready else { return [] }
        attempt += 1
        phase = .scanning
        message = nil
        return [.evaluateTouchID(attempt: attempt)]
    }

    /// "Use password": a running Touch ID evaluation ends first, so the two never race.
    public mutating func startPassword() -> [SudoAuthEffect] {
        guard [.ready, .scanning, .touchIDUnavailable].contains(phase) else { return [] }
        var effects: [SudoAuthEffect] = phase == .scanning ? [.cancel(attempt: attempt)] : []
        attempt += 1
        phase = .password
        message = nil
        effects.append(.evaluatePassword(attempt: attempt))
        return effects
    }

    public mutating func evaluationFinished(_ result: SudoAuthResult, attempt finished: Int, touchIDAvailable: Bool = true) -> [SudoAuthEffect] {
        guard finished == attempt, phase == .scanning || phase == .password else { return [] }
        let wasPassword = phase == .password
        let idle: Phase = touchIDAvailable ? .ready : .touchIDUnavailable
        switch result {
        case .matched:
            phase = .signing
            return [.sign(attempt: attempt)]
        case .appCancelled:
            phase = idle
        case .userCancelled, .systemCancelled:
            phase = idle
            if !wasPassword, result == .systemCancelled { message = "Touch ID stopped. Click to try again." }
        case .failed:
            phase = idle
            failures += 1
            message = wasPassword ? "Not approved. Try again." : "No match. Click to try again, or use your password."
        case .lockedOut:
            phase = .touchIDUnavailable
            failures += 1
            message = "Touch ID is locked. Use your password."
        case .notAvailable:
            phase = .touchIDUnavailable
            message = "Touch ID is not available. Use your password."
        }
        return []
    }

    /// The host signed (or could not sign) with the matched context of `attempt`.
    public mutating func signingFinished(succeeded: Bool, attempt finished: Int, touchIDAvailable: Bool = true) {
        guard finished == attempt, phase == .signing else { return }
        if succeeded {
            phase = .done
        } else {
            phase = touchIDAvailable ? .ready : .touchIDUnavailable
            failures += 1
            message = "stew could not sign the approval. Try again, or deny."
        }
    }

    /// The request left the panel: whatever runs ends.
    public mutating func disappear() -> [SudoAuthEffect] {
        guard phase == .scanning || phase == .password else { return [] }
        phase = .ready
        return [.cancel(attempt: attempt)]
    }
}
