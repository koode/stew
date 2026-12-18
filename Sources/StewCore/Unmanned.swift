import Foundation

/// What the user said about being at this Mac. Nil in `DaemonState` means automatic: the
/// Mac counts as unmanned while its screen is locked or nobody touched it for a while.
public enum UnmannedSetting: String, Codable, Sendable, CaseIterable {
    /// "Nobody at this Mac": the user left it, whatever the idle time says.
    case on
    /// Someone is at this Mac, also while they only read and touch nothing.
    case off
}

/// A Mac nobody is at. Its requests also show on a paired Mac, where the user may be, so
/// their time limit counts the time at the front of that Mac's panel instead of this one's:
/// a request that sits on an empty desk does not run out unseen, and one waiting behind
/// something on this panel does not wait forever while the user looks at the other Mac.
public enum Unmanned {
    /// True when nobody is at this Mac. Automatic detection follows the phone's "away"
    /// rule (`PushPolicy`): the screen is locked, or there was no keyboard or mouse input
    /// for `idleAfter` seconds (Settings ▸ Remote, 2 minutes by default). One rule for both,
    /// so a request goes to the iPhone and starts counting on the other Mac at the same
    /// moment. The user's own setting wins until they set it back to automatic.
    public static func isUnmanned(setting: UnmannedSetting?, presence: MacPresence, idleAfter: Double) -> Bool {
        switch setting {
        case .on: true
        case .off: false
        case nil: presence.screenLocked || presence.idleSeconds >= idleAfter
        }
    }

    /// Whether a request's clock counts now. Normally only at the front of this Mac's
    /// panel. While this Mac is unmanned, paired Macs that report where their copy is
    /// decide instead: it counts while it is at the front of any of them. `peerFront` holds
    /// the last report of each paired Mac, by pairing; only the ones whose link is up
    /// (`connected`) count, so a Mac that went away cannot hold the clock. With no report
    /// from a connected Mac, such as from a Mac on an older stew, this Mac's front counts.
    public static func clockCounts(atOwnFront: Bool, unmanned: Bool, peerFront: [String: Bool], connected: Set<String>) -> Bool {
        guard unmanned else { return atOwnFront }
        let live = peerFront.filter { connected.contains($0.key) }
        guard !live.isEmpty else { return atOwnFront }
        return live.values.contains(true)
    }

    /// The argument of `stew away`: "on", "off" or "auto". Nil when it is none of them.
    /// `.some(nil)` is automatic.
    public static func parse(_ argument: String) -> UnmannedSetting?? {
        switch argument.lowercased() {
        case "on": .some(.on)
        case "off": .some(.off)
        case "auto": .some(nil)
        default: nil
        }
    }

    /// The control argument for `setting`, the inverse of `parse`.
    public static func argument(_ setting: UnmannedSetting?) -> String {
        setting?.rawValue ?? "auto"
    }

    /// The reply of `stew away`: the setting, whether this Mac counts as unmanned now, and
    /// what that changes.
    public static func status(setting: UnmannedSetting?, unmanned: Bool, pairedMacs: Int) -> String {
        let state: String
        switch setting {
        case .on: state = "Nobody at this Mac: on, until you turn it off with stew away auto."
        case .off: state = "Nobody at this Mac: off, until you set it back with stew away auto. stew counts someone as here, also while the Mac is idle or locked."
        case nil:
            state = unmanned
                ? "Nobody at this Mac: automatic, and nobody is here now (the screen is locked, or there was no input for a while)."
                : "Nobody at this Mac: automatic, and someone is here now."
        }
        guard unmanned else { return state }
        if pairedMacs == 0 { return state + " No Mac is paired, so this changes nothing." }
        return state + " A request's time counts while it is at the front of a paired Mac's panel."
    }
}
