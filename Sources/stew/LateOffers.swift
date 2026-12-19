import Foundation
import StewCore

/// The requests History and the popover offer for a late answer: this Mac's own, from
/// late-answers.json, and a paired Mac's that timed out there, which the daemon keeps in
/// memory and answers through that Mac.
enum LateOffers {
    /// The paired Macs' requests; set by the daemon.
    static var peerWaiting: () -> [LateRequest] = { [] }

    static func read() -> LateMailbox {
        var mailbox = LateAnswerFile.read()
        let own = Set(mailbox.waiting.map(\.entryID))
        mailbox.waiting += peerWaiting().filter { !own.contains($0.entryID) }
        return mailbox
    }
}
