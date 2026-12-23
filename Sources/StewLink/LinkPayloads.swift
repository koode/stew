import Foundation
import StewCore

/// Phone to Mac while pairing. Its keys must equal the ones the relay passed on in the
/// clear, or the Mac refuses the pairing.
public struct LinkHello: Codable, Equatable, Sendable {
    public var phoneName: String
    public var phoneKeys: LinkPublicKeys
    /// True when the device is another Mac running stew, not an iPhone. That Mac shows
    /// this Mac's requests on its panel at once, and pairs back so requests go both ways.
    /// Nil from the iPhone app.
    public var isMac: Bool?

    public init(phoneName: String, phoneKeys: LinkPublicKeys, isMac: Bool? = nil) {
        self.phoneName = phoneName
        self.phoneKeys = phoneKeys
        self.isMac = isMac
    }
}

/// Mac to phone: everything the Mac panel shows for one request.
public struct LinkRequest: Codable, Equatable, Sendable {
    public var requestId: String
    public var macName: String
    public var request: StewRequest
    public var receivedAt: Date
    /// When the time to answer runs out. Nil while the request waits behind another one
    /// on the Mac (its clock has not started), and for requests without a limit.
    public var deadline: Date?
    /// True while the request waits behind another one on the Mac.
    public var queued: Bool
    /// Seconds one "More time" adds. Nil when the request has no time limit.
    public var extendBy: Double?
    /// Auto mode never allows this call: it can be approved on the Mac only.
    public var hardDeny: Bool
    public var risk: RiskAssessment?
    /// The extra step the phone asks for before it approves, from the risk check's
    /// severity and the Mac's setting. Nil: none. An older phone ignores it, and the Mac
    /// then refuses its approval.
    public var confirmation: PhoneConfirmation?
    /// The name of the phone the request is open on, while its clock is paused for that.
    /// Nil from a Mac that does not pause for viewing.
    public var viewingOn: String?
    /// True for a secret input from a Mac that takes the secret typed in the app
    /// (`LinkChoice.secret`). Nil from an older Mac, so the app offers no field for it.
    public var secretInApp: Bool?
    /// True while the Mac's own risk check of a call auto mode blocked still runs; the
    /// explanation follows in an update, inside `PermissionRequest.blocked`. Nil from an
    /// older Mac, and once the check ended.
    public var explaining: Bool?
    /// True when the agent asks in its own prompt once the time runs out, as Codex does
    /// for an approval: the user answers there, so the phone offers no late answer. Nil
    /// from an older Mac, and for every other request.
    public var agentAsksOnTimeout: Bool?
    /// The request's images that reached the relay for this phone, encrypted. Nil from an
    /// older Mac, and for a request without images.
    public var images: [LinkImage]?
    /// How many of the request's images stayed on the Mac: the relay keeps no images, or
    /// an image could not be sent. Nil when none did.
    public var imagesOnMac: Int?
    /// Seconds left while the Mac's clock is paused, such as while the user types a note
    /// there; `deadline` then keeps what it was. Nil while the clock runs or has not
    /// started, and from an older Mac. A paired Mac shows its copy's clock from it.
    public var pausedRemaining: Double?
    /// True from a Mac that, while nobody is at it, counts the request's time while the
    /// copy is at the front of a paired Mac's panel: that Mac then reports when the copy
    /// reaches or leaves its front (`LinkChoice.atFront`, `.leftFront`). Nil from an older
    /// Mac, which would refuse the reports, and in what goes to phones.
    public var countsPeerFront: Bool?

    public init(
        requestId: String,
        macName: String,
        request: StewRequest,
        receivedAt: Date,
        deadline: Date?,
        queued: Bool,
        extendBy: Double?,
        hardDeny: Bool,
        risk: RiskAssessment?,
        confirmation: PhoneConfirmation? = nil,
        viewingOn: String? = nil,
        secretInApp: Bool? = nil,
        explaining: Bool? = nil,
        agentAsksOnTimeout: Bool? = nil,
        images: [LinkImage]? = nil,
        imagesOnMac: Int? = nil,
        pausedRemaining: Double? = nil,
        countsPeerFront: Bool? = nil
    ) {
        self.requestId = requestId
        self.macName = macName
        self.request = request
        self.receivedAt = receivedAt
        self.deadline = deadline
        self.queued = queued
        self.extendBy = extendBy
        self.hardDeny = hardDeny
        self.risk = risk
        self.confirmation = confirmation
        self.viewingOn = viewingOn
        self.secretInApp = secretInApp
        self.explaining = explaining
        self.agentAsksOnTimeout = agentAsksOnTimeout
        self.images = images
        self.imagesOnMac = imagesOnMac
        self.pausedRemaining = pausedRemaining
        self.countsPeerFront = countsPeerFront
    }
}

/// One question's answer, by option index, so the Mac rebuilds it with the same
/// QuestionFlow rules as its own panel.
public struct LinkQuestionAnswer: Codable, Equatable, Sendable {
    public var selected: [Int]
    public var other: String?

    public init(selected: [Int], other: String? = nil) {
        self.selected = selected
        self.other = other
    }
}

public enum LinkChoice: Codable, Equatable, Sendable {
    case approve
    case deny
    case moreTime
    /// One entry per question, in order.
    case answers([LinkQuestionAnswer])
    /// A needs item is done. "Not now" sends nothing: on the Mac it changes nothing.
    /// For a notification: the user saw it (OK), and the Mac panel lets it go. A Mac from
    /// before this refuses it as an answer that does not fit; the phone then clears the
    /// notification on its own.
    case done
    /// One of a needs item's other answers, by its label. The Mac refuses a label the
    /// item does not offer. Done stays `done`, also with a label of its own, so a phone
    /// that does not know the labels can still answer it.
    case needsAnswer(String)
    /// The typed answer to an input that is not secret. The Mac checks it against the
    /// pattern again and refuses one that does not match.
    case text(String)
    /// A secret input: "Give me 5 min" adds `InputRequest.enterSoonSeconds` to its clock.
    case enterSoon
    /// A secret input: "I'll enter it later" ends Claude's wait with "later".
    case enterLater
    /// The value of a secret input, typed in the app's masked field, never in a
    /// notification. Only for a request with `secretInApp`: an older Mac cannot read it.
    /// The Mac checks it against the pattern again and keeps it like a secret typed in
    /// its own panel: never in a file, a late one in memory only.
    case secret(String)
    /// The request is on screen in the app: the Mac pauses its clock. Not an answer.
    case viewing
    /// The request left the screen in the app: the clock runs again after a short grace
    /// period. Not an answer.
    case left
    /// From a paired Mac, with request id `LinkPeer.requestId`: the pairing code of the
    /// pairing it made for its own requests, so this Mac joins it and requests go both
    /// ways. Not an answer.
    case peerLink(String)
    /// From a paired Mac: its copy of the request reached the front of its panel. Sent only
    /// for a request with `countsPeerFront`, as an older Mac cannot read it. Not an answer.
    case atFront
    /// From a paired Mac: its copy is no longer at the front of its panel, or arrived
    /// behind another item. Not an answer.
    case leftFront
    /// From a paired Mac: the user declined a needs item there. Only a Mac that sent the
    /// needs item to a paired Mac takes it; the phone offers no decline.
    case decline
}

/// Pairing two Macs: each takes the phone's part in the other's pairing.
public enum LinkPeer {
    /// The request id of the answer that hands over the reverse pairing's code.
    public static let requestId = "peer-link"
}

extension QuestionFlow {
    /// The panel's answers in the form a phone sends them, so a paired Mac can answer a
    /// question shown on its own panel.
    public var linkAnswers: [LinkQuestionAnswer] {
        selections.enumerated().map { index, selected in
            let other = otherText[index].flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            return LinkQuestionAnswer(selected: selected.sorted(), other: other)
        }
    }
}

/// Phone to Mac.
public struct LinkAnswer: Codable, Equatable, Sendable {
    public var requestId: String
    public var choice: LinkChoice
    /// A note for Claude, sent with approve or deny.
    public var note: String?
    public var phoneName: String
    public var answeredAt: Date
    /// True when the user went through the extra confirmation the request asked for.
    /// The Mac refuses an approval of such a request without it.
    public var confirmed: Bool?

    public init(requestId: String, choice: LinkChoice, note: String? = nil, phoneName: String, answeredAt: Date = Date(), confirmed: Bool? = nil) {
        self.requestId = requestId
        self.choice = choice
        self.note = note
        self.phoneName = phoneName
        self.answeredAt = answeredAt
        self.confirmed = confirmed
    }
}

/// Mac to phone, in reply to an answer.
public struct LinkResult: Codable, Equatable, Sendable {
    public var requestId: String
    public var accepted: Bool
    /// One sentence for the phone to show, such as why an answer came too late.
    public var message: String
    /// The new deadline after "More time".
    public var deadline: Date?
    /// True when the request had timed out and the answer went to Claude as a late
    /// answer. Nil from a Mac that does not take late answers from the phone.
    public var late: Bool?

    public init(requestId: String, accepted: Bool, message: String, deadline: Date? = nil, late: Bool? = nil) {
        self.requestId = requestId
        self.accepted = accepted
        self.message = message
        self.deadline = deadline
        self.late = late
    }
}

/// How a request ended, with the labels both the phone and the Mac's history use.
public enum LinkOutcome: String, Codable, Sendable, CaseIterable {
    case approved, denied, answered, timedOut, dismissed, answeredOnMac
    /// How a needs item ended, with the labels of the Mac's History tab.
    case done, resolvedByClaude, answeredInSession, movedOn
    /// A secret input the user will enter on the Mac later.
    case later

    /// The label for a Claude Code request, the agent of requests that do not say.
    public var label: String { label(for: .claudeCode) }

    public func label(for agent: CodingAgent) -> String {
        switch self {
        case .approved: "Approved"
        case .denied: "Denied"
        case .answered: "Answered"
        case .timedOut: "Timed out"
        case .dismissed: "Dismissed"
        case .answeredOnMac: "Answered on Mac"
        case .done: "Done"
        case .resolvedByClaude: "Resolved by \(agent.name)"
        case .answeredInSession: "Answered in session"
        case .movedOn: "Moved on"
        case .later: "Enter later"
        }
    }

    /// Expired before anyone answered.
    public var isMissed: Bool { self == .timedOut }

    /// The outcome for an answer given on a phone. The Mac's own answers are
    /// `answeredOnMac`, whatever they were.
    public init(phoneStatus status: StewStatus) {
        switch status {
        case .approved: self = .approved
        case .denied: self = .denied
        case .answered, .acknowledged: self = .answered
        case .timeout: self = .timedOut
        case .dismissed, .shown, .error: self = .dismissed
        case .done: self = .done
        case .resolved: self = .resolvedByClaude
        case .later: self = .later
        }
    }
}

/// Mac to phone: the request is closed. First answer wins; the phone removes its
/// notification.
public struct LinkResolved: Codable, Equatable, Sendable {
    public var requestId: String
    public var outcome: LinkOutcome
    public var resolvedAt: Date
    /// The name of the phone that answered, as the Mac knows it. Nil when the Mac
    /// answered, the request ended without an answer, or the Mac is older.
    public var answeredOn: String?
    /// True in the copy for the phone that answered, so it says "this iPhone".
    public var answeredHere: Bool?
    /// True when a request that timed out got its late answer, or was dismissed from the
    /// missed requests: `outcome` is then the late outcome, and the phone stops offering
    /// a late answer. Nil from a Mac that sends nothing after a timeout.
    public var late: Bool?

    public init(
        requestId: String, outcome: LinkOutcome, resolvedAt: Date = Date(), answeredOn: String? = nil,
        answeredHere: Bool? = nil, late: Bool? = nil
    ) {
        self.requestId = requestId
        self.outcome = outcome
        self.resolvedAt = resolvedAt
        self.answeredOn = answeredOn
        self.answeredHere = answeredHere
        self.late = late
    }
}

extension QuestionFlow {
    /// Rebuilds a phone's answers with the panel's own rules, so a phone answer reaches
    /// Claude in exactly the form a panel answer would. Nil when a question is left
    /// unanswered, an option is out of range, or a single-select question has several.
    public init?(set: QuestionSet, linkAnswers: [LinkQuestionAnswer]) {
        guard linkAnswers.count == set.questions.count else { return nil }
        var flow = QuestionFlow(questions: set.questions)
        for (questionIndex, answer) in linkAnswers.enumerated() {
            let question = set.questions[questionIndex]
            let selected = Array(Set(answer.selected)).sorted()
            guard selected.allSatisfy(question.options.indices.contains), question.multiSelect || selected.count <= 1 else { return nil }
            for optionIndex in selected {
                flow.go(to: questionIndex)
                _ = flow.choose(optionIndex)
            }
            if let other = answer.other, !other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flow.go(to: questionIndex)
                _ = flow.answerOther(other)
            }
        }
        guard flow.isComplete else { return nil }
        self = flow
    }
}

/// Either side, to end a pairing.
public struct LinkUnpair: Codable, Equatable, Sendable {
    public var reason: String

    public init(reason: String) {
        self.reason = reason
    }
}

/// A paired Mac's request on this Mac's panel: which ones show, and how an answer given on
/// the panel goes back.
public enum PeerCopy {
    /// Every request the other Mac sends, needs items too. The Mac that has a needs item
    /// keeps it open across restarts and clears it when the session moves on; the copy
    /// here only passes Done, an answer or Decline back, and goes when that Mac ends it.
    /// A Mac from before this refused needs items, and that Mac sends it none.
    public static func shows(_ request: StewRequest) -> Bool {
        true
    }

    /// The phone's answer for what the user did on the panel. Nil when it is no answer the
    /// other Mac takes, such as Esc on a permission request: the request stays open there.
    public static func choice(for response: StewResponse, to request: StewRequest, flow: QuestionFlow?) -> LinkChoice? {
        switch (response.status, request.prompt) {
        case (.approved, .permission): return .approve
        case (.denied, .permission): return .deny
        case (.answered, .question): return flow.map { .answers($0.linkAnswers) }
        case (.answered, .input(let input)):
            guard let text = response.text else { return nil }
            return input.secret ? .secret(text) : .text(text)
        case (.later, .input): return .enterLater
        case (.acknowledged, .notify), (.dismissed, .notify): return .done
        // A needs item's Done goes as `done` also with a label of its own, as the phone
        // sends it; one of its other answers goes by its label.
        case (.done, .needs): return .done
        case (.answered, .needs): return response.answer.map { .needsAnswer($0) }
        case (.dismissed, .needs): return .decline
        default: return nil
        }
    }

    /// One image of the copy: the blob to download, and the image as this Mac's panel
    /// shows it, at the path in `folder` the download goes to.
    public struct IncomingImage: Equatable, Sendable {
        public let link: LinkImage
        public let image: RequestImage
    }

    /// The images the copy shows, from what the other Mac uploaded. One whose blob is too
    /// large or has no size is left out. The paths are this Mac's alone: a path the other
    /// Mac sends is never used.
    public static func images(of link: LinkRequest, folder: String) -> [IncomingImage] {
        (link.images ?? []).filter { image in
            image.width > 0 && image.height > 0 && image.index >= 0
                && image.byteSize > 0 && image.byteSize <= RelayBlobs.defaultMaxBytes && LinkEnvelope.isValidIdentifier(image.blobId)
        }.prefix(RequestImages.maxCount).enumerated().map { position, image in
            let path = (folder as NSString).appendingPathComponent("\(position).\(image.fileExtension)")
            return IncomingImage(
                link: image, image: RequestImage(path: path, width: image.width, height: image.height, question: image.question, option: image.option)
            )
        }
    }

    /// How many of the request's images the copy cannot show: they stayed on the other
    /// Mac, or `images` left them out.
    public static func imagesNotShown(of link: LinkRequest, shown: Int) -> Int {
        max(0, (link.imagesOnMac ?? 0) + (link.images?.count ?? 0) - shown)
    }

    /// The seconds to wait before download attempt `attempt` (the first retry is 1), or nil
    /// when another one is no use: the relay says the image is gone, or it was tried enough.
    public static func imageRetryDelay(attempt: Int, status: Int) -> TimeInterval? {
        guard status == 0 || status == 429 || status >= 500 else { return nil }
        return switch attempt {
        case 1: 2
        case 2: 6
        case 3: 15
        default: nil
        }
    }

    /// The copy's clock, from what the other Mac sent: that Mac's clock decides, and the
    /// copy only shows it. Running with `deadline`, paused with `pausedRemaining` left, or
    /// neither while the request waits for its turn there or has no time limit.
    public struct Clock: Equatable, Sendable {
        public var deadline: Date?
        public var pausedRemaining: Double?

        public init(deadline: Date?, pausedRemaining: Double?) {
            self.deadline = deadline
            self.pausedRemaining = pausedRemaining
        }
    }

    public static func clock(of link: LinkRequest) -> Clock {
        if let remaining = link.pausedRemaining { return Clock(deadline: nil, pausedRemaining: remaining) }
        if link.queued || link.extendBy == nil { return Clock(deadline: nil, pausedRemaining: nil) }
        return Clock(deadline: link.deadline, pausedRemaining: nil)
    }

    /// How much longer than the other Mac's hard limit the copy waits for word that the
    /// request ended there before it lets it go: the end may reach this Mac late, or not
    /// at all when that Mac stopped. The other Mac ended it by then in any case.
    public static let endGrace: TimeInterval = 120

    /// When the copy goes at the latest: the other Mac's hard limit, from when it received
    /// the request, plus `endGrace`. Nil for a request without a hard limit, which stays
    /// until the other Mac ends it.
    public static func latestEnd(of link: LinkRequest) -> Date? {
        link.request.maxWait.map { link.receivedAt.addingTimeInterval($0 + endGrace) }
    }

    /// What an approval from this panel says about the extra confirmation the other Mac asks
    /// for. A paired Mac follows the rules of the Mac that asked, not the phone's: its
    /// panel shows the severity, and critical needs the stronger approve shortcut. `shown`
    /// is the confirmation the copy had when the user answered; nil before the rating
    /// arrived, so the other Mac refuses an approval given without seeing it.
    public static func confirmed(_ choice: LinkChoice, shown: PhoneConfirmation?) -> Bool? {
        guard choice == .approve, shown != nil else { return nil }
        return true
    }

    /// The phone's answer for a late answer given here to the other Mac's timed-out
    /// request. History's preview hands over only the response, so a question's choices
    /// are rebuilt from its answers.
    public static func lateChoice(for response: StewResponse, to request: StewRequest) -> LinkChoice? {
        var flow: QuestionFlow?
        if case .question(let set) = request.prompt {
            flow = QuestionFlow.restoring(questions: set.questions, answers: response.answers ?? [:])
        }
        return choice(for: response, to: request, flow: flow)
    }

    /// How a request that timed out on the other Mac ended after all, for this Mac's
    /// History. Nil when it was dismissed there and got no late answer.
    public static func lateOutcome(_ outcome: LinkOutcome) -> HistoryEntry.Outcome? {
        switch outcome {
        case .approved: .approved
        case .denied: .denied
        case .dismissed: nil
        case .answered, .answeredOnMac, .timedOut, .done, .resolvedByClaude, .answeredInSession, .movedOn, .later: .answered
        }
    }

    /// What the other Mac knows of a request's risk, for the copy shown here. The other
    /// Mac runs the check; this Mac shows its result, in the first message and in updates.
    public enum Risk: Equatable, Sendable {
        /// Auto mode blocked the call. The explanation is inside once the other Mac has it.
        case blocked(BlockedCall, explaining: Bool)
        /// The other Mac's risk check rated the call.
        case checked(RiskAssessment)
        /// No rating yet, or the check is off on the other Mac.
        case none
    }

    public static func risk(of link: LinkRequest) -> Risk {
        if case .permission(let permission) = link.request.prompt, let blocked = permission.blocked {
            return .blocked(blocked, explaining: link.explaining == true && blocked.explanation == nil)
        }
        if let assessment = link.risk { return .checked(assessment) }
        return .none
    }
}
