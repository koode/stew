import AppKit
import Foundation
import StewCore

/// The stew account in the daemon: signing in, the plan, checkout and billing, and the
/// lease that goes on to the iPhone relay. Only the relay needs a plan, so nothing else in
/// stew waits on this. Main queue only.
final class AccountModel: ObservableObject {
    static let shared = AccountModel()

    /// What happened to the last wait for a checkout.
    enum PaymentOutcome: Equatable {
        case paid, gaveUp
    }

    /// The call a button started, so that button says it is busy.
    enum Busy: Equatable {
        case billing, signOut, delete
    }

    @Published var signIn = SignInFlow()
    /// The digits typed in the code field.
    @Published var code = ""
    /// A voucher code for the checkout, as typed.
    @Published var voucher = ""
    @Published private(set) var signedIn = false
    @Published private(set) var account: Account?
    /// Why the last refresh or action failed, while signed in.
    @Published private(set) var problem: String?
    @Published private(set) var paymentWait: PaymentWait?
    @Published private(set) var paymentOutcome: PaymentOutcome?
    @Published private(set) var busy: Busy?
    /// Set when the server said the session is gone, for a notice on the sign-in form.
    @Published private(set) var signedOutNotice: String?
    /// "Where did you hear about stew?" as the user is answering it.
    @Published var heardFrom = HeardFromQuestion()
    /// Accounts the question was sent or skipped for on this Mac: it never shows again.
    @Published private(set) var heardFromDone: [String] = []
    /// The question as the setup window asked it on this Mac; see `HeardFromSetup`.
    @Published private(set) var heardFromInSetup: HeardFromSetup?

    /// Called with the lease after every refresh, nil when there is none.
    var onLease: ((String?) -> Void)?
    var transport: AccountTransport = URLSessionAccountTransport()
    var deviceName = Host.current().localizedName ?? "Mac"
    /// Nil until `start`, so `stew snapshot` and Settings without a daemon never read the
    /// keychain.
    private var store: AccountTokenStore?
    /// daemon-state.json, which keeps `heardFromDone` and a reply still to send. Nil in
    /// snapshots, which keep them in memory.
    private var stateStore: DaemonStateStore?
    private var sendingHeardFrom = false
    private var lastRefresh: Date?
    /// When the last refresh went out, whatever came of it.
    private var lastAttempt: Date?
    /// Whether the relay stopped a pairing for want of a plan: the account is then asked
    /// for every few minutes.
    private var waitingForPlan: () -> Bool = { false }
    /// The session generation a refresh in flight started in, if any.
    private var refreshingIn: Int?
    private var generation = AccountSessionGeneration()
    private var polling = false
    private var pollTimer: Timer?
    private var paymentTimer: Timer?
    private var dailyTimer: Timer?

    /// Reads the session, refreshes the account, and checks every minute whether a refresh
    /// is due (`AccountRefresh`): once a day, or every few minutes while a pairing waits for
    /// a plan.
    func start(
        store: AccountTokenStore, state: DaemonStateStore, waitingForPlan: @escaping () -> Bool, onLease: @escaping (String?) -> Void
    ) {
        self.store = store
        self.onLease = onLease
        self.waitingForPlan = waitingForPlan
        stateStore = state
        heardFromDone = state.state.heardFromDone
        heardFromInSetup = state.state.heardFromInSetup
        signedIn = store.read() != nil
        refresh()
        dailyTimer = Timer.scheduledTimer(withTimeInterval: AccountRefresh.checkInterval, repeats: true) { [weak self] _ in
            guard let self, AccountRefresh.isDue(
                lastRefresh: self.lastRefresh, lastAttempt: self.lastAttempt, now: Date(),
                waitingForPlan: self.waitingForPlan(), entitled: self.account?.entitled == true
            ) else { return }
            self.refresh()
        }
    }

    /// The Account pane opened: asks again unless it just did, so a change made on the
    /// iPhone shows.
    func paneOpened() {
        guard store != nil, AccountRefresh.isDueOnOpen(lastAttempt: lastAttempt, now: Date()) else { return }
        refresh()
    }

    /// Sample state for `stew snapshot`, which never starts the model.
    func showSample(
        signIn: SignInFlow = SignInFlow(), code: String = "", account: Account? = nil, problem: String? = nil,
        paymentWait: PaymentWait? = nil, paymentOutcome: PaymentOutcome? = nil, voucher: String = "",
        heardFrom: HeardFromQuestion = HeardFromQuestion()
    ) {
        self.signIn = signIn
        self.code = code
        self.voucher = voucher
        self.account = account
        signedIn = account != nil
        self.problem = problem
        self.paymentWait = paymentWait
        self.paymentOutcome = paymentOutcome
        busy = nil
        signedOutNotice = nil
        self.heardFrom = heardFrom
        heardFromDone = []
    }

    private var config: StewConfig { loadConfig().0 }

    /// The client for account.server in config.json, or nil with a problem shown when it
    /// is not a URL.
    private func client() -> AccountClient? {
        guard let server = config.account.serverURL else {
            let message = "account.server in config.json is not an http or https URL."
            if signedIn { problem = message } else { signIn.reportProblem(.server(status: 0, code: nil, message: message)) }
            return nil
        }
        return AccountClient(server: server, transport: transport, userAgent: "stew/\(AppVersion.running.version)")
    }

    var host: String { config.account.serverURL?.host ?? AccountConfig.defaultServer }

    /// Runs one call off the main queue and hands its result back on it.
    private func run<Value>(_ work: @escaping () async throws -> Value, then: @escaping (Result<Value, AccountError>) -> Void) {
        Task {
            let result: Result<Value, AccountError>
            do {
                result = .success(try await work())
            } catch let error as AccountError {
                result = .failure(error)
            } catch {
                result = .failure(.offline)
            }
            DispatchQueue.main.async { then(result) }
        }
    }

    func sendEmail() {
        guard let client = client(), let email = signIn.send() else { return }
        signedOutNotice = nil
        let deviceName = deviceName
        run({ try await client.startSignIn(email: email, deviceName: deviceName) }) { [weak self] result in
            guard let self else { return }
            self.signIn.sent(result)
            if self.signIn.shouldPoll {
                self.code = ""
                self.startPolling()
            }
        }
    }

    func useAnotherEmail() {
        signIn.useAnotherEmail()
        code = ""
        stopPolling()
    }

    func submitCode() {
        guard let client = client(), let start = signIn.checkCode(code) else { return }
        let code = code
        run({ try await client.submitCode(start, code: code) }) { [weak self] result in
            guard let self else { return }
            if let signedIn = self.signIn.codeChecked(start, result) {
                self.finishSignIn(signedIn)
            } else if !self.signIn.shouldPoll {
                self.stopPolling()
            }
        }
    }

    /// A new digit clears the note that the last code was wrong.
    func codeEdited() {
        signIn.codeChanged(to: code)
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: SignInFlow.pollInterval, repeats: true) { [weak self] _ in self?.poll() }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func poll() {
        signIn.tick(now: Date())
        guard let start = signIn.pending else {
            stopPolling()
            return
        }
        // One poll at a time: a slow server must not pile them up.
        guard !polling, let client = client() else { return }
        polling = true
        run({ try await client.pollSignIn(start) }) { [weak self] result in
            guard let self else { return }
            self.polling = false
            if let signedIn = self.signIn.polled(start, result) {
                self.finishSignIn(signedIn)
            } else if !self.signIn.shouldPoll {
                self.stopPolling()
            }
        }
    }

    private func finishSignIn(_ session: SignedIn) {
        generation.advance()
        stopPolling()
        code = ""
        do {
            try store?.save(session.sessionToken)
        } catch {
            Log.write("account: cannot keep the session: \(error)")
            problem = "Signed in, but stew cannot keep the session in the keychain, so you will need to sign in again after a restart."
        }
        signedIn = true
        signedOutNotice = nil
        apply(session.account)
        Log.write("account: signed in")
    }

    /// Asks for the account again. The lease in it goes on to the relay.
    func refresh() {
        let started = generation.current
        guard refreshingIn != started, let token = store?.read(), let client = client() else { return }
        refreshingIn = started
        lastAttempt = Date()
        run({ try await client.account(token: token) }) { [weak self] result in
            guard let self else { return }
            if self.refreshingIn == started { self.refreshingIn = nil }
            // Signed out, deleted or signed in again meanwhile: this answer is for a
            // session that is gone.
            guard self.generation.isCurrent(started) else { return }
            switch result {
            case .success(let account):
                self.problem = nil
                self.apply(account)
                self.resendHeardFrom(for: account)
                self.sendSetupHeardFrom(for: account)
            case .failure(.signedOut):
                self.endSession(notice: AccountError.signedOut.message(host: self.host))
            case .failure(let error):
                self.problem = error.message(host: self.host)
                Log.write("account: refresh failed: \(error)")
                self.paymentStep()
            }
        }
    }

    private func apply(_ account: Account) {
        self.account = account
        signedIn = true
        lastRefresh = Date()
        onLease?(account.entitled ? account.lease : nil)
        paymentStep()
    }

    /// Whether Settings ▸ Account asks where the user heard about stew: only on a Mac
    /// whose setup window did not ask.
    var showsHeardFrom: Bool {
        signedIn && heardFromInSetup == nil && HeardFromQuestion.shows(account: account, doneFor: heardFromDone)
    }

    /// Whether the setup window asks where the user heard about stew.
    var setupAsksHeardFrom: Bool {
        HeardFromSetup.asks(heardFromInSetup, signedIn: signedIn, account: account, doneFor: heardFromDone)
    }

    /// The setup window showed the question: Settings ▸ Account no longer asks it.
    func heardFromShownInSetup() {
        guard heardFromInSetup == nil else { return }
        keepSetupHeardFrom(HeardFromSetup())
    }

    /// The user picked a source in the setup window. Signed in, it goes to the account
    /// at once; else it waits on this Mac for the first sign-in.
    func answerHeardFromInSetup(_ reply: HeardFromReply) {
        keepSetupHeardFrom(HeardFromSetup(reply: reply))
        if signedIn, let account { sendSetupHeardFrom(for: account) }
    }

    private func keepSetupHeardFrom(_ setup: HeardFromSetup) {
        heardFromInSetup = setup
        stateStore?.update { state in state.heardFromInSetup = setup }
    }

    /// Sends the setup window's reply for an account that has no answer yet, as if given
    /// on Settings ▸ Account, and keeps only that setup asked.
    private func sendSetupHeardFrom(for account: Account) {
        guard let reply = HeardFromSetup.replyToSend(heardFromInSetup, account: account, doneFor: heardFromDone) else { return }
        keepSetupHeardFrom(HeardFromSetup())
        answerHeardFrom(reply)
    }

    func sendHeardFrom() {
        guard let reply = heardFrom.reply else { return }
        answerHeardFrom(reply)
    }

    func skipHeardFrom() {
        answerHeardFrom(.skip)
    }

    /// Hides the question for this account for good, then sends the reply. A reply that
    /// cannot get through now is kept and sent once more at a later refresh; nothing shows
    /// for it either way.
    private func answerHeardFrom(_ reply: HeardFromReply) {
        guard let account, !heardFromDone.contains(account.id) else { return }
        let pending = HeardFromPending(accountId: account.id, reply: reply)
        heardFromDone.append(account.id)
        heardFrom = HeardFromQuestion()
        stateStore?.update { state in
            if !state.heardFromDone.contains(pending.accountId) { state.heardFromDone.append(pending.accountId) }
            state.heardFromPending = pending
        }
        deliverHeardFrom(pending)
    }

    /// A reply kept from an earlier try goes out while the server still has no answer for
    /// the account; once it has one, the kept reply is dropped.
    private func resendHeardFrom(for account: Account) {
        guard let pending = stateStore?.state.heardFromPending, pending.accountId == account.id else { return }
        if HeardFromQuestion.shouldResend(pending, account: account) {
            deliverHeardFrom(pending)
        } else {
            forgetHeardFrom(pending)
        }
    }

    private func deliverHeardFrom(_ pending: HeardFromPending) {
        guard !sendingHeardFrom, let token = store?.read(), let client = client() else { return }
        sendingHeardFrom = true
        let started = generation.current
        run({ try await client.answerHeardFrom(pending.reply, token: token) }) { [weak self] result in
            guard let self else { return }
            self.sendingHeardFrom = false
            let outcome = HeardFromQuestion.outcome(result)
            switch outcome {
            case .stored(let account):
                self.forgetHeardFrom(pending)
                if self.generation.isCurrent(started), self.account?.id == account.id { self.account = account }
            case .retryLater:
                Log.write("account: where you heard about stew not sent yet: \(result)")
            case .dropped, .signedOut:
                Log.write("account: where you heard about stew not stored: \(result)")
                self.forgetHeardFrom(pending)
            }
        }
    }

    private func forgetHeardFrom(_ pending: HeardFromPending) {
        stateStore?.update { state in
            if state.heardFromPending == pending { state.heardFromPending = nil }
        }
    }

    /// The offers the pane shows: those the Mac may open.
    var offers: [AccountOffer] {
        account?.openableOffers(server: config.account.serverURL) ?? []
    }

    /// Opens the checkout in the browser, with the voucher code when there is one, and
    /// waits for the payment.
    func subscribe(_ offer: AccountOffer) {
        let checkout = offer.checkoutURL(voucher: voucher)
        guard AccountOffer.mayOpen(checkout, server: config.account.serverURL) else { return }
        NSWorkspace.shared.open(checkout)
        paymentWait = PaymentWait(startedAt: Date())
        paymentOutcome = nil
        paymentTimer?.invalidate()
        paymentTimer = Timer.scheduledTimer(withTimeInterval: PaymentWait.pollInterval, repeats: true) { [weak self] _ in self?.refresh() }
    }

    /// Ends the wait for a payment, however it ended. The voucher code goes too: it
    /// belonged to that checkout, and must not ride along with the next one.
    func stopWaitingForPayment() {
        paymentTimer?.invalidate()
        paymentTimer = nil
        paymentWait = nil
        voucher = ""
    }

    private func paymentStep() {
        guard let wait = paymentWait else { return }
        switch wait.step(account: account, now: Date()) {
        case .keepWaiting:
            return
        case .paid:
            paymentOutcome = .paid
        case .gaveUp:
            paymentOutcome = .gaveUp
        }
        stopWaitingForPayment()
    }

    func manageBilling() {
        guard let token = store?.read(), busy == nil, let client = client() else { return }
        busy = .billing
        let server = client.server
        let started = generation.current
        run({ try await client.billingPortal(token: token) }) { [weak self] result in
            guard let self else { return }
            self.busy = nil
            guard self.generation.isCurrent(started) else { return }
            switch result {
            case .success(let url) where AccountOffer.mayOpen(url, server: server):
                self.problem = nil
                NSWorkspace.shared.open(url)
            case .success(let url):
                self.problem = "\(self.host) sent a billing page stew does not open: \(url.host ?? url.absoluteString)."
            case .failure(.signedOut):
                self.endSession(notice: AccountError.signedOut.message(host: self.host))
            case .failure(let error):
                self.problem = error.message(host: self.host)
            }
        }
    }

    /// Signs out here even when the server cannot be reached: the token leaves the
    /// keychain either way, so this Mac cannot use it again.
    func signOut() {
        guard busy == nil else { return }
        guard let token = store?.read(), let client = client() else {
            endSession(notice: nil)
            return
        }
        busy = .signOut
        run({ try await client.signOut(token: token) }) { [weak self] result in
            guard let self else { return }
            self.busy = nil
            if case .failure(let error) = result, error != .signedOut {
                Log.write("account: the server did not take the sign-out: \(error)")
            }
            self.endSession(notice: nil)
        }
    }

    /// Deletes the account on the server; the session ends only once that worked.
    func deleteAccount() {
        guard let token = store?.read(), busy == nil, let client = client() else { return }
        busy = .delete
        run({ try await client.deleteAccount(token: token) }) { [weak self] result in
            guard let self else { return }
            self.busy = nil
            switch result {
            case .success, .failure(.signedOut):
                Log.write("account: deleted")
                self.endSession(notice: nil)
            case .failure(let error):
                self.problem = error.message(host: self.host)
            }
        }
    }

    private func endSession(notice: String?) {
        generation.advance()
        store?.delete()
        stopWaitingForPayment()
        paymentOutcome = nil
        signedIn = false
        account = nil
        problem = nil
        lastRefresh = nil
        signIn = SignInFlow()
        code = ""
        signedOutNotice = notice
        voucher = ""
        heardFrom = HeardFromQuestion()
        // Pairings keep the lease their relay already has until it runs out; new
        // pairings go without one.
        onLease?(nil)
    }
}
