import Foundation

/// An agent that sends the same notification again, such as one in a loop or a hook
/// that fires on every turn, shows it once. A repeat that arrives while the first still
/// waits in the panel joins it and only raises its count. A repeat that arrives soon
/// after the user closed the first is dropped, so closing it is not undone at once.
/// Only notifications that nobody waits on count: a caller that waits gets its own
/// panel and its own answer.
public enum NotifyRepeats {
    /// How long after the user closes a notification the same one stays quiet.
    public static let quietAfterClose: TimeInterval = 60

    /// What makes two notifications the same: the session they come from and all they
    /// show.
    public struct Key: Hashable, Sendable {
        public let sessionName: String
        let sessionID: String?
        let notify: NotifyRequest
    }

    /// The key of a notification that nobody waits on; nil for every other request.
    public static func key(_ request: StewRequest) -> Key? {
        guard case .notify(let notify) = request.prompt, !request.wait else { return nil }
        return Key(sessionName: request.session.name, sessionID: request.session.id, notify: notify)
    }

    /// Whether a notification with `key` comes too soon after the user closed the same
    /// one.
    public static func isQuiet(_ key: Key, closed: [Key: Date], now: Date) -> Bool {
        guard let closedAt = closed[key] else { return false }
        return now.timeIntervalSince(closedAt) < quietAfterClose
    }

    /// The closed notifications that still keep a repeat quiet.
    public static func pruned(_ closed: [Key: Date], now: Date) -> [Key: Date] {
        closed.filter { now.timeIntervalSince($0.value) < quietAfterClose }
    }

    /// "Notification, sent 3 times": the kind in the panel header, with the count once
    /// a notification came more than once.
    public static func kindTitle(_ title: String, count: Int) -> String {
        count > 1 ? "\(title), sent \(count) times" : title
    }
}
