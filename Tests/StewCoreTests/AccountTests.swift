import Foundation
import Testing
@testable import StewCore

/// Answers each request with the next queued response, and keeps the requests.
private final class StubTransport: AccountTransport, @unchecked Sendable {
    enum Reply {
        case http(Int, String, headers: [String: String] = [:])
        case failure
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private var recorded: [URLRequest] = []

    init(_ replies: [Reply]) {
        self.replies = replies
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let reply: Reply = lock.withLock {
            recorded.append(request)
            return replies.isEmpty ? .failure : replies.removeFirst()
        }
        switch reply {
        case .failure:
            throw URLError(.notConnectedToInternet)
        case .http(let status, let body, let headers):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (Data(body.utf8), response)
        }
    }
}

private let server = URL(string: "https://account.stewcli.com")!

private func client(_ replies: [StubTransport.Reply]) -> (AccountClient, StubTransport) {
    let transport = StubTransport(replies)
    return (AccountClient(server: server, transport: transport, userAgent: "stew/9.9.9"), transport)
}

private func bodyObject(_ request: URLRequest) -> [String: String]? {
    request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
}

private let accountJSON = """
{"id":"acc_01HZY","email":"abby@example.com",
 "plan":{"status":"trial","trialEndsAt":"2026-12-01T10:00:00Z","currentPeriodEnd":null,"cancelAtPeriodEnd":false,"interval":null},
 "entitled":true,
 "offers":[
  {"interval":"month","amount":500,"currency":"usd","label":"Monthly","url":"https://buy.stripe.com/test_month?client_reference_id=acc_01HZY"},
  {"interval":"year","amount":5000,"currency":"usd","label":"Yearly","url":"https://buy.stripe.com/test_year"}
 ],
 "lease":"eyJ2IjoxfQ.c2ln"}
"""

private func sampleAccount(status: AccountPlanStatus = .trial, cancelAtPeriodEnd: Bool = false) -> Account {
    Account(id: "acc_1", email: "abby@example.com", plan: AccountPlan(status: status, cancelAtPeriodEnd: cancelAtPeriodEnd), entitled: true)
}

private let start = SignInStart(signInId: "sgn_1", pollToken: "poll", expiresAt: Date(timeIntervalSince1970: 2_000_000_000))

@Suite struct AccountConfigTests {
    @Test func defaultsToTheHostedService() throws {
        let config = try JSONDecoder().decode(StewConfig.self, from: Data("{}".utf8))
        #expect(config.account.server == "https://account.stewcli.com")
        #expect(config.account.serverURL == URL(string: "https://account.stewcli.com"))
    }

    @Test func takesALocalServerAndTrimsTheSlash() throws {
        let config = try JSONDecoder().decode(StewConfig.self, from: Data(#"{"account":{"server":"http://localhost:4000/"}}"#.utf8))
        #expect(config.account.serverURL == URL(string: "http://localhost:4000"))
    }

    @Test func refusesWhatIsNotAnHTTPURL() {
        #expect(AccountConfig(server: "account.stewcli.com").serverURL == nil)
        #expect(AccountConfig(server: "ftp://account.stewcli.com").serverURL == nil)
    }

    @Test func roundTripsThroughTheConfigFile() throws {
        var config = StewConfig()
        config.account.server = "http://127.0.0.1:4100"
        let decoded = try JSONDecoder().decode(StewConfig.self, from: try JSONEncoder().encode(config))
        #expect(decoded.account.server == "http://127.0.0.1:4100")
    }
}

@Suite struct AccountModelDecodingTests {
    @Test func decodesTheContractExample() throws {
        let account = try AccountClient.decodeAccount(Data(accountJSON.utf8))
        #expect(account.id == "acc_01HZY")
        #expect(account.plan.status == .trial)
        #expect(account.plan.trialEndsAt == Date(timeIntervalSince1970: 1_796_119_200))
        #expect(account.plan.currentPeriodEnd == nil)
        #expect(account.plan.interval == nil)
        #expect(account.entitled)
        #expect(account.offers.map(\.label) == ["Monthly", "Yearly"])
        #expect(account.offers.first?.interval == .month)
        #expect(account.lease == "eyJ2IjoxfQ.c2ln")
    }

    @Test func keepsAnUnknownStatusAndInterval() throws {
        let json = #"{"id":"a","email":"e@x.io","plan":{"status":"paused","interval":"week","cancelAtPeriodEnd":false},"entitled":false,"offers":[],"lease":null}"#
        let account = try AccountClient.decodeAccount(Data(json.utf8))
        #expect(account.plan.status == .other("paused"))
        #expect(account.plan.interval == .other("week"))
        #expect(account.lease == nil)
    }

    @Test func readsAGift() throws {
        let json = #"{"id":"a","email":"e@x.io","plan":{"status":"gift","giftEndsAt":"2026-12-01T10:00:00Z"},"entitled":true,"offers":[{"interval":"year","label":"Yearly","url":"https://buy.stripe.com/y"}]}"#
        let account = try AccountClient.decodeAccount(Data(json.utf8))
        #expect(account.plan.status == .gift)
        #expect(account.plan.giftEndsAt == Date(timeIntervalSince1970: 1_796_119_200))
        #expect(account.openableOffers(server: server).map(\.label) == ["Yearly"])
        let withoutGift = try AccountClient.decodeAccount(Data(accountJSON.utf8))
        #expect(withoutGift.plan.giftEndsAt == nil)
        let nullGift = #"{"id":"a","email":"e@x.io","plan":{"status":"active","giftEndsAt":null},"entitled":true}"#
        #expect(try AccountClient.decodeAccount(Data(nullGift.utf8)).plan.giftEndsAt == nil)
    }

    @Test func readsEveryKnownStatus() {
        let names = ["trial": AccountPlanStatus.trial, "active": .active, "past_due": .pastDue, "canceled": .canceled, "expired": .expired, "gift": .gift]
        for (name, status) in names {
            #expect(AccountPlanStatus(rawValue: name) == status)
            #expect(status.rawValue == name)
        }
    }

    @Test func leavesOutAnOfferThatDoesNotDecode() throws {
        let json = #"{"id":"a","email":"e@x.io","plan":{"status":"expired"},"entitled":false,"offers":[{"interval":"month","label":"Monthly"},{"interval":"year","label":"Yearly","url":"https://buy.stripe.com/y"}]}"#
        let account = try AccountClient.decodeAccount(Data(json.utf8))
        #expect(account.offers.map(\.label) == ["Yearly"])
        #expect(account.plan.cancelAtPeriodEnd == false)
    }

    @Test func readsAnAppStoreSubscription() throws {
        let json = """
        {"id":"a","email":"e@x.io",
         "plan":{"status":"active","source":"app_store","currentPeriodEnd":"2026-12-01T10:00:00Z","cancelAtPeriodEnd":false,"interval":"month"},
         "entitled":true,"offers":[],"appAccountToken":"6f1c2d3e-0000-4000-8000-000000000000","canSubscribeInApp":false,
         "appStore":{"productId":"nl.koode.stew.pro.monthly","renews":true,"expiresAt":"2026-12-01T10:00:00Z","sandbox":true}}
        """
        let account = try AccountClient.decodeAccount(Data(json.utf8))
        #expect(account.plan.source == .appStore)
        #expect(account.billedByAppStore)
        #expect(account.appStoreRenews)
        #expect(account.appStore == AccountAppStoreSubscription(
            productId: "nl.koode.stew.pro.monthly", renews: true, expiresAt: Date(timeIntervalSince1970: 1_796_119_200), sandbox: true
        ))
        #expect(account.canSubscribeInApp == false)
        #expect(account.appAccountToken == "6f1c2d3e-0000-4000-8000-000000000000")
        let again = try AccountClient.decodeAccount(try JSONEncoder.iso8601.encode(account))
        #expect(again == account)
    }

    @Test func aServerWithoutTheAppStoreFieldsLeavesThemOut() throws {
        let account = try AccountClient.decodeAccount(Data(accountJSON.utf8))
        #expect(account.plan.source == nil)
        #expect(account.appStore == nil)
        #expect(account.canSubscribeInApp == nil)
        #expect(account.appAccountToken == nil)
        #expect(!account.billedByAppStore)
        #expect(!account.appStoreRenews)
    }

    @Test func readsEverySourceAndKeepsAnUnknownOne() throws {
        let names = ["app_store": AccountPlanSource.appStore, "stripe": .stripe, "gift": .gift, "trial": .trial]
        for (name, source) in names {
            #expect(AccountPlanSource(rawValue: name) == source)
            #expect(source.rawValue == name)
        }
        let json = #"{"id":"a","email":"e@x.io","plan":{"status":"active","source":"play_store"},"entitled":true,"appStore":null,"canSubscribeInApp":null}"#
        let account = try AccountClient.decodeAccount(Data(json.utf8))
        #expect(account.plan.source == .other("play_store"))
        #expect(account.appStore == nil)
        #expect(account.canSubscribeInApp == nil)
    }

    @Test func anAppStorePartThatDoesNotDecodeLeavesTheRest() throws {
        let json = #"{"id":"a","email":"e@x.io","plan":{"status":"trial"},"entitled":true,"appStore":{"expiresAt":"not a time"},"canSubscribeInApp":"yes","appAccountToken":""}"#
        let account = try AccountClient.decodeAccount(Data(json.utf8))
        #expect(account.plan.status == .trial)
        #expect(account.appStore == nil)
        #expect(account.canSubscribeInApp == nil)
        #expect(account.appAccountToken == nil)
        let sparse = #"{"id":"a","email":"e@x.io","plan":{"status":"expired"},"entitled":false,"appStore":{"renews":false}}"#
        #expect(try AccountClient.decodeAccount(Data(sparse.utf8)).appStore == AccountAppStoreSubscription(renews: false))
    }

    @Test func readsTheWebPlanLinedUpBehindTheAppStore() throws {
        let json = """
        {"id":"a","email":"e@x.io","plan":{"status":"active","source":"app_store","cancelAtPeriodEnd":true},"entitled":true,"offers":[],
         "nextPlan":{"source":"stripe","interval":"month","startsAt":"2026-12-01T10:00:00Z"}}
        """
        let account = try AccountClient.decodeAccount(Data(json.utf8))
        #expect(account.nextPlan == AccountNextPlan(source: .stripe, interval: .month, startsAt: Date(timeIntervalSince1970: 1_796_119_200)))
        #expect(try AccountClient.decodeAccount(try JSONEncoder.iso8601.encode(account)) == account)
        // Null, missing, or one that does not decode: none.
        for nextPlan in [#","nextPlan":null"#, "", #","nextPlan":{"startsAt":"soon"}"#] {
            let other = #"{"id":"a","email":"e@x.io","plan":{"status":"trial"},"entitled":true"# + nextPlan + "}"
            let decoded = try AccountClient.decodeAccount(Data(other.utf8))
            #expect(decoded.nextPlan == nil)
            #expect(decoded.plan.status == .trial)
        }
        let unknown = #"{"id":"a","email":"e@x.io","plan":{"status":"active"},"entitled":true,"nextPlan":{"source":"paddle","interval":"week"}}"#
        #expect(try AccountClient.decodeAccount(Data(unknown.utf8)).nextPlan == AccountNextPlan(source: .other("paddle"), interval: .other("week")))
    }

    @Test func readsTimesWithFractionalSeconds() throws {
        let json = #"{"id":"a","email":"e@x.io","plan":{"status":"active","currentPeriodEnd":"2026-12-01T10:00:00.250Z","interval":"year"},"entitled":true}"#
        let account = try AccountClient.decodeAccount(Data(json.utf8))
        #expect(account.plan.currentPeriodEnd == Date(timeIntervalSince1970: 1_796_119_200.25))
        #expect(account.offers.isEmpty)
    }
}

@Suite struct AccountOfferTests {
    @Test func opensStripeAndStewPagesOverHTTPS() {
        #expect(AccountOffer.mayOpen(URL(string: "https://buy.stripe.com/abc")!, server: server))
        #expect(AccountOffer.mayOpen(URL(string: "https://billing.stripe.com/p/session/x")!, server: server))
        #expect(AccountOffer.mayOpen(URL(string: "https://stewcli.com/pricing")!, server: server))
    }

    @Test func refusesOtherPages() {
        #expect(!AccountOffer.mayOpen(URL(string: "http://buy.stripe.com/abc")!, server: server))
        #expect(!AccountOffer.mayOpen(URL(string: "https://stripe.com.example.org/abc")!, server: server))
        #expect(!AccountOffer.mayOpen(URL(string: "https://user:pw@buy.stripe.com/abc")!, server: server))
        #expect(!AccountOffer.mayOpen(URL(string: "https://buy.stripe.com:8443/abc")!, server: server))
        #expect(!AccountOffer.mayOpen(URL(string: "file:///etc/passwd")!, server: server))
    }

    @Test func opensPagesOfALocalServer() {
        let local = URL(string: "http://localhost:4000")!
        #expect(AccountOffer.mayOpen(URL(string: "http://localhost:4000/checkout/done")!, server: local))
        #expect(!AccountOffer.mayOpen(URL(string: "http://localhost:4001/checkout/done")!, server: local))
        #expect(!AccountOffer.mayOpen(URL(string: "http://localhost:4000/x")!, server: server))
    }

    @Test func addsTheVoucherCodeToTheCheckout() {
        let offer = AccountOffer(interval: .month, label: "Monthly", url: URL(string: "https://buy.stripe.com/test_month?client_reference_id=acc_1&prefilled_email=abby%40example.com")!)
        #expect(offer.checkoutURL(voucher: " Launch20 ").absoluteString
            == "https://buy.stripe.com/test_month?client_reference_id=acc_1&prefilled_email=abby%40example.com&prefilled_promo_code=Launch20")
        #expect(AccountOffer.mayOpen(offer.checkoutURL(voucher: "Launch20"), server: server))
    }

    @Test func encodesTheVoucherCode() {
        let offer = AccountOffer(interval: .year, label: "Yearly", url: URL(string: "https://buy.stripe.com/y")!)
        #expect(offer.checkoutURL(voucher: "A+B&C=D é").absoluteString == "https://buy.stripe.com/y?prefilled_promo_code=A%2BB%26C%3DD%20%C3%A9")
    }

    @Test func anEmptyVoucherLeavesTheCheckoutAsItIs() {
        let offer = AccountOffer(interval: .year, label: "Yearly", url: URL(string: "https://buy.stripe.com/y?client_reference_id=acc_1")!)
        #expect(offer.checkoutURL(voucher: "") == offer.url)
        #expect(offer.checkoutURL(voucher: "   ") == offer.url)
    }

    @Test func aVoucherReplacesOneAlreadyInTheURL() {
        let offer = AccountOffer(interval: .year, label: "Yearly", url: URL(string: "https://buy.stripe.com/y?prefilled_promo_code=OLD&x=1")!)
        #expect(offer.checkoutURL(voucher: "NEW").absoluteString == "https://buy.stripe.com/y?x=1&prefilled_promo_code=NEW")
    }

    @Test func showsNoOffersWhileAPaymentFailed() throws {
        var account = try AccountClient.decodeAccount(Data(accountJSON.utf8))
        #expect(account.openableOffers(server: server).count == 2)
        account.plan.status = .pastDue
        #expect(account.openableOffers(server: server).isEmpty)
    }

    @Test func dropsOffersItMayNotOpenOrThatHaveNoLabel() {
        var account = sampleAccount(status: .expired)
        account.offers = [
            AccountOffer(interval: .month, label: "Monthly", url: URL(string: "https://evil.example.com/pay")!),
            AccountOffer(interval: .year, label: "  ", url: URL(string: "https://buy.stripe.com/y")!),
            AccountOffer(interval: .year, label: "Yearly", url: URL(string: "https://buy.stripe.com/y")!),
        ]
        #expect(account.openableOffers(server: server).map(\.label) == ["Yearly"])
    }
}

@Suite struct AccountClientTests {
    @Test func startsASignIn() async throws {
        let (client, transport) = client([
            .http(200, #"{"signInId":"sgn_1","pollToken":"p","expiresAt":"2026-12-01T10:10:00Z"}"#, headers: ["Date": "Tue, 01 Dec 2026 10:00:00 GMT"]),
        ])
        let started = try await client.startSignIn(email: "abby@example.com", deviceName: "Abby's MacBook Pro")
        #expect(started.signInId == "sgn_1")
        #expect(started.pollToken == "p")
        #expect(started.serverDate == Date(timeIntervalSince1970: 1_796_119_200))
        #expect(started.lifetime == 600)
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://account.stewcli.com/v1/sign-in")
        #expect(request.value(forHTTPHeaderField: "user-agent") == "stew/9.9.9")
        #expect(request.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "authorization") == nil)
        #expect(bodyObject(request) == ["email": "abby@example.com", "deviceName": "Abby's MacBook Pro"])
    }

    @Test func startsASignInWithoutADateHeader() async throws {
        let (client, _) = client([.http(200, #"{"signInId":"sgn_1","pollToken":"p","expiresAt":"2026-12-01T10:10:00Z"}"#)])
        let started = try await client.startSignIn(email: "abby@example.com", deviceName: "Studio")
        #expect(started.serverDate == nil)
        #expect(started.lifetime == nil)
    }

    @Test func pollsPendingThenApproved() async throws {
        let (client, transport) = client([
            .http(200, #"{"status":"pending"}"#),
            .http(200, #"{"status":"approved","sessionToken":"tok","account":\#(accountJSON)}"#),
        ])
        #expect(try await client.pollSignIn(start) == .pending)
        guard case .approved(let signedIn) = try await client.pollSignIn(start) else {
            Issue.record("expected approved")
            return
        }
        #expect(signedIn.sessionToken == "tok")
        #expect(signedIn.account.email == "abby@example.com")
        #expect(transport.requests.first?.url?.path == "/v1/sign-in/poll")
        #expect(bodyObject(transport.requests[0]) == ["signInId": "sgn_1", "pollToken": "poll"])
    }

    @Test func refusesAnApprovalWithoutToken() async {
        let (client, _) = client([.http(200, #"{"status":"approved"}"#), .http(200, #"{"status":"maybe"}"#)])
        await #expect(throws: AccountError.badResponse) { try await client.pollSignIn(start) }
        await #expect(throws: AccountError.badResponse) { try await client.pollSignIn(start) }
    }

    @Test func sendsTheCode() async throws {
        let (client, transport) = client([.http(200, #"{"sessionToken":"tok","account":\#(accountJSON)}"#)])
        let signedIn = try await client.submitCode(start, code: "123456")
        #expect(signedIn.sessionToken == "tok")
        #expect(transport.requests.first?.url?.path == "/v1/sign-in/code")
        #expect(bodyObject(transport.requests[0]) == ["signInId": "sgn_1", "pollToken": "poll", "code": "123456"])
    }

    @Test func authenticatedCallsCarryTheToken() async throws {
        let (client, transport) = client([
            .http(200, accountJSON),
            .http(200, #"{"url":"https://billing.stripe.com/p/session/abc"}"#),
            .http(204, ""),
            .http(204, ""),
        ])
        _ = try await client.account(token: "tok")
        #expect(try await client.billingPortal(token: "tok") == URL(string: "https://billing.stripe.com/p/session/abc"))
        try await client.signOut(token: "tok")
        try await client.deleteAccount(token: "tok")
        let calls = transport.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }
        #expect(calls == ["GET /v1/account", "POST /v1/account/billing-portal", "POST /v1/sign-out", "DELETE /v1/account"])
        #expect(transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "authorization") == "Bearer tok" })
        #expect(transport.requests[0].httpBody == nil)
    }

    @Test func keepsAPathInTheServerAddress() throws {
        let client = AccountClient(server: URL(string: "http://localhost:4000/stew")!, transport: StubTransport([]), userAgent: "stew/1")
        let request = try client.request("GET", "/v1/account", token: nil, body: nil)
        #expect(request.url?.absoluteString == "http://localhost:4000/stew/v1/account")
    }

    @Test func mapsRefusalsByCode() async {
        let cases: [(StubTransport.Reply, AccountError)] = [
            (.http(400, #"{"error":"invalid_email","message":"x"}"#), .invalidEmail),
            (.http(429, #"{"error":"rate_limited","retryAfter":120}"#), .rateLimited(retryAfter: 120)),
            (.http(429, #"{"error":"rate_limited"}"#, headers: ["Retry-After": "30"]), .rateLimited(retryAfter: 30)),
            (.http(410, #"{"error":"expired"}"#), .expired),
            (.http(400, #"{"error":"wrong_code","attemptsLeft":2}"#), .wrongCode(attemptsLeft: 2)),
            (.http(400, #"{"error":"codes_locked"}"#), .codesLocked),
            (.http(401, #"{"error":"signed_out"}"#), .signedOut),
            (.http(409, #"{"error":"no_customer"}"#), .noCustomer),
            (.http(502, "<html>Bad gateway</html>"), .unavailable(status: 502)),
            (.http(401, ""), .signedOut),
            (.http(418, #"{"error":"teapot","message":"Short and stout."}"#), .server(status: 418, code: "teapot", message: "Short and stout.")),
            (.http(200, "not json"), .badResponse),
            (.failure, .offline),
        ]
        for (reply, expected) in cases {
            let (client, _) = client([reply])
            await #expect(throws: expected) { _ = try await client.account(token: "tok") }
        }
    }
}

@Suite struct AccountErrorMessageTests {
    @Test func saysHowLongToWait() {
        #expect(AccountError.waitText(1) == "1 second")
        #expect(AccountError.waitText(45) == "45 seconds")
        #expect(AccountError.waitText(60) == "1 minute")
        #expect(AccountError.waitText(61) == "2 minutes")
        #expect(AccountError.rateLimited(retryAfter: 720).message(host: "h") == "Too many sign-in emails. Try again in 12 minutes.")
        #expect(AccountError.rateLimited(retryAfter: nil).message(host: "h") == "Too many sign-in emails. Try again later.")
    }

    @Test func countsTriesLeft() {
        #expect(AccountError.wrongCode(attemptsLeft: 3).message(host: "h") == "That code is not right. 3 tries left.")
        #expect(AccountError.wrongCode(attemptsLeft: 1).message(host: "h") == "That code is not right. 1 try left.")
        #expect(AccountError.wrongCode(attemptsLeft: nil).message(host: "h") == "That code is not right.")
    }

    @Test func namesTheServerWhenOffline() {
        #expect(AccountError.offline.message(host: "account.stewcli.com").hasPrefix("Cannot reach account.stewcli.com."))
        #expect(AccountError.server(status: 500, code: "boom", message: nil).message(host: "h") == "h refused this (boom).")
    }
}

@Suite struct SignInFlowTests {
    private func waitingFlow() -> SignInFlow {
        var flow = SignInFlow(email: " abby@example.com ")
        #expect(flow.send() == "abby@example.com")
        flow.sent(.success(start))
        return flow
    }

    @Test func checksTheAddressBeforeSending() {
        for bad in ["", "abby", "abby@", "@example.com", "abby@example", "ab by@example.com", "a@b@c.com", "abby@.com"] {
            var flow = SignInFlow(email: bad)
            #expect(!flow.canSend, "\(bad)")
            #expect(flow.send() == nil)
        }
        #expect(SignInFlow.looksLikeEmail("abby+stew@mail.example.co.uk"))
    }

    @Test func waitsAndPollsOnceTheEmailWent() {
        let flow = waitingFlow()
        #expect(flow.phase == .waiting(start))
        #expect(flow.shouldPoll)
        #expect(flow.sentTo == "abby@example.com")
        #expect(SignInFlow.pollInterval == 2)
    }

    @Test func showsWhySendingFailed() {
        var flow = SignInFlow(email: "abby@example.com")
        _ = flow.send()
        #expect(flow.phase == .sending)
        #expect(!flow.canSend)
        flow.sent(.failure(.rateLimited(retryAfter: 60)))
        #expect(flow.phase == .enterEmail)
        #expect(flow.problem == .rateLimited(retryAfter: 60))
        #expect(!flow.shouldPoll)
    }

    @Test func signsInWhenTheLinkIsApproved() {
        var flow = waitingFlow()
        #expect(flow.polled(start, .success(.pending)) == nil)
        let session = SignedIn(sessionToken: "tok", account: sampleAccount())
        #expect(flow.polled(start, .success(.approved(session))) == session)
        #expect(!flow.shouldPoll)
    }

    @Test func ignoresAPollForASignInItLeft() {
        var flow = waitingFlow()
        flow.useAnotherEmail()
        let session = SignedIn(sessionToken: "tok", account: sampleAccount())
        #expect(flow.polled(start, .success(.approved(session))) == nil)
        #expect(flow.phase == .enterEmail)
    }

    @Test func keepsPollingWhileOffline() {
        var flow = waitingFlow()
        #expect(flow.polled(start, .failure(.offline)) == nil)
        #expect(flow.shouldPoll)
        #expect(flow.problem == .offline)
        _ = flow.polled(start, .success(.pending))
        #expect(flow.problem == nil)
    }

    @Test func endsWhenTheSignInExpires() {
        var flow = waitingFlow()
        _ = flow.polled(start, .failure(.expired))
        #expect(flow.phase == .enterEmail)
        #expect(flow.problem == .expired)
        #expect(flow.email == " abby@example.com ")
    }

    @Test func endsWhenTheTimeTheServerGaveRunsOut() {
        // The server answered at 12:00:00 with an expiry at 12:10:00; this Mac's clock
        // runs an hour ahead.
        let serverNow = Date(timeIntervalSince1970: 1_800_000_000)
        let timed = SignInStart(signInId: "sgn_2", pollToken: "poll", expiresAt: serverNow.addingTimeInterval(600), serverDate: serverNow)
        let macNow = serverNow.addingTimeInterval(3600)
        var flow = SignInFlow(email: "abby@example.com")
        _ = flow.send()
        flow.sent(.success(timed), now: macNow)
        flow.tick(now: macNow.addingTimeInterval(599))
        #expect(flow.shouldPoll)
        flow.tick(now: macNow.addingTimeInterval(600))
        #expect(!flow.shouldPoll)
        #expect(flow.problem == .expired)
    }

    @Test func withoutTheServersDateOnlyItsRefusalEndsTheSignIn() {
        var flow = waitingFlow()
        #expect(flow.localDeadline == nil)
        flow.tick(now: start.expiresAt.addingTimeInterval(3600))
        #expect(flow.shouldPoll)
    }

    @Test func takesOnlySixDigits() {
        var flow = waitingFlow()
        #expect(flow.checkCode("12345") == nil)
        #expect(flow.checkCode("12345a") == nil)
        #expect(flow.checkCode("１２３４５６") == nil)
        #expect(flow.checkCode("123456") == start)
        #expect(flow.isCheckingCode)
        #expect(flow.shouldPoll)
        #expect(flow.checkCode("123456") == nil)
    }

    @Test func aWrongCodeStaysUntilTheCodeChanges() {
        var flow = waitingFlow()
        _ = flow.checkCode("123456")
        #expect(flow.codeChecked(start, .failure(.wrongCode(attemptsLeft: 4))) == nil)
        #expect(flow.phase == .waiting(start))
        #expect(flow.problem == .wrongCode(attemptsLeft: 4))
        flow.codeChanged(to: "123456")
        #expect(flow.problem == .wrongCode(attemptsLeft: 4))
        _ = flow.polled(start, .failure(.offline))
        #expect(flow.problem == .wrongCode(attemptsLeft: 4))
        flow.codeChanged(to: "12345")
        #expect(flow.problem == nil)
    }

    @Test func lockedCodesKeepWaitingForTheLink() {
        var flow = waitingFlow()
        _ = flow.checkCode("123456")
        #expect(flow.codeChecked(start, .failure(.codesLocked)) == nil)
        #expect(flow.phase == .waiting(start))
        #expect(flow.shouldPoll)
        #expect(flow.codesLocked)
        #expect(flow.problem?.message(host: "h") == "Too many wrong codes for this address today. Use the link in the email instead.")
        #expect(flow.checkCode("654321") == nil)
        flow.codeChanged(to: "654321")
        _ = flow.polled(start, .failure(.offline))
        #expect(flow.codesLocked)
        let session = SignedIn(sessionToken: "tok", account: sampleAccount())
        #expect(flow.polled(start, .success(.approved(session))) == session)
    }

    @Test func tooManyWrongCodesEndTheSignIn() {
        var flow = waitingFlow()
        _ = flow.checkCode("123456")
        _ = flow.codeChecked(start, .failure(.expired))
        #expect(flow.phase == .enterEmail)
        #expect(flow.problem == .expired)
    }

    @Test func aRightCodeSignsIn() {
        var flow = waitingFlow()
        _ = flow.checkCode("123456")
        let session = SignedIn(sessionToken: "tok", account: sampleAccount())
        #expect(flow.codeChecked(start, .success(session)) == session)
        #expect(!flow.shouldPoll)
    }
}

@Suite struct PaymentWaitTests {
    private let started = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func endsWhenThePlanRenews() {
        let wait = PaymentWait(startedAt: started)
        #expect(wait.step(account: sampleAccount(status: .trial), now: started.addingTimeInterval(5)) == .keepWaiting)
        #expect(wait.step(account: sampleAccount(status: .active, cancelAtPeriodEnd: true), now: started.addingTimeInterval(10)) == .keepWaiting)
        #expect(wait.step(account: sampleAccount(status: .active), now: started.addingTimeInterval(15)) == .paid)
    }

    @Test func givesUpAfterTenMinutes() {
        let wait = PaymentWait(startedAt: started)
        #expect(PaymentWait.pollInterval == 5)
        #expect(wait.step(account: nil, now: started.addingTimeInterval(599)) == .keepWaiting)
        #expect(wait.step(account: sampleAccount(status: .pastDue), now: started.addingTimeInterval(600)) == .gaveUp)
        #expect(wait.step(account: sampleAccount(status: .active), now: started.addingTimeInterval(900)) == .paid)
    }

    @Test func aWebPlanLinedUpBehindTheAppStoreCountsAsPaid() {
        let wait = PaymentWait(startedAt: started)
        let offer = AccountOffer(interval: .month, label: "$5 / month", url: URL(string: "https://account.stewcli.com/checkout/start?account=a")!)
        var account = sampleAccount(status: .active, cancelAtPeriodEnd: true)
        account.plan.source = .appStore
        account.offers = [offer]
        #expect(wait.step(account: account, now: started.addingTimeInterval(5)) == .keepWaiting)
        // No offers alone is not a payment: only the lined-up plan says so.
        account.offers = []
        #expect(wait.step(account: account, now: started.addingTimeInterval(10)) == .keepWaiting)
        account.nextPlan = AccountNextPlan(source: .stripe, interval: .month, startsAt: started.addingTimeInterval(20 * 86_400))
        #expect(wait.step(account: account, now: started.addingTimeInterval(15)) == .paid)
    }
}

@Suite struct AccountRefreshTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

    @Test func refreshesOnceADay() {
        #expect(AccountRefresh.isDue(lastRefresh: nil, lastAttempt: nil, now: now))
        #expect(!AccountRefresh.isDue(lastRefresh: ago(23 * 3600), lastAttempt: ago(23 * 3600), now: now))
        #expect(AccountRefresh.isDue(lastRefresh: ago(24 * 3600), lastAttempt: ago(24 * 3600), now: now))
    }

    @Test func triesAgainHourlyAfterAFailure() {
        #expect(!AccountRefresh.isDue(lastRefresh: nil, lastAttempt: ago(59 * 60), now: now))
        #expect(AccountRefresh.isDue(lastRefresh: nil, lastAttempt: ago(3600), now: now))
        #expect(!AccountRefresh.isDue(lastRefresh: ago(25 * 3600), lastAttempt: ago(10 * 60), now: now))
    }

    @Test func refreshesEveryFewMinutesWhileAPairingWaitsForAPlan() {
        #expect(AccountRefresh.waitingForPlanInterval == 5 * 60)
        #expect(!AccountRefresh.isDue(lastRefresh: ago(4 * 60), lastAttempt: ago(4 * 60), now: now, waitingForPlan: true))
        #expect(AccountRefresh.isDue(lastRefresh: ago(5 * 60), lastAttempt: ago(5 * 60), now: now, waitingForPlan: true))
        // A failed refresh is tried again just as often.
        #expect(AccountRefresh.isDue(lastRefresh: ago(3600), lastAttempt: ago(5 * 60), now: now, waitingForPlan: true))
        #expect(AccountRefresh.isDue(lastRefresh: nil, lastAttempt: nil, now: now, waitingForPlan: true))
    }

    @Test func backToOnceADayOnceEntitled() {
        #expect(!AccountRefresh.isDue(lastRefresh: ago(5 * 60), lastAttempt: ago(5 * 60), now: now, waitingForPlan: true, entitled: true))
        #expect(!AccountRefresh.isDue(lastRefresh: ago(23 * 3600), lastAttempt: ago(23 * 3600), now: now, waitingForPlan: true, entitled: true))
        #expect(AccountRefresh.isDue(lastRefresh: ago(24 * 3600), lastAttempt: ago(24 * 3600), now: now, waitingForPlan: true, entitled: true))
        #expect(!AccountRefresh.isDue(lastRefresh: ago(5 * 60), lastAttempt: ago(5 * 60), now: now, waitingForPlan: false))
    }

    @Test func openingThePaneAsksAtMostOnceAMinute() {
        #expect(AccountRefresh.isDueOnOpen(lastAttempt: nil, now: now))
        #expect(!AccountRefresh.isDueOnOpen(lastAttempt: ago(59), now: now))
        #expect(AccountRefresh.isDueOnOpen(lastAttempt: ago(60), now: now))
    }
}

@Suite struct AccountDeletionTests {
    @Test func cancelsAnySubscriptionStewBills() {
        let message = AccountDeletion.message(for: sampleAccount(status: .active))
        #expect(message.hasPrefix("Any subscription is canceled now"))
        #expect(AccountDeletion.message(for: nil) == message)
    }

    @Test func saysARenewingAppStoreSubscriptionIsCanceledOnTheIPhone() {
        var account = sampleAccount(status: .active)
        account.plan.source = .appStore
        let message = AccountDeletion.message(for: account)
        #expect(!message.contains("Any subscription is canceled"))
        #expect(message.contains("Apple keeps billing it until you cancel it on your iPhone in Settings ▸ Apple Account ▸ Subscriptions."))
        // The App Store part decides when the server sends it.
        account.appStore = AccountAppStoreSubscription(renews: false)
        #expect(AccountDeletion.message(for: account).hasPrefix("Any subscription is canceled now"))
        account.plan.source = nil
        account.appStore = AccountAppStoreSubscription(renews: true)
        #expect(AccountDeletion.message(for: account).contains("Apple keeps billing it"))
    }

    @Test func anAppStoreSubscriptionThatDoesNotRenewNeedsNothing() {
        var account = sampleAccount(status: .active, cancelAtPeriodEnd: true)
        account.plan.source = .appStore
        #expect(AccountDeletion.message(for: account).hasPrefix("Any subscription is canceled now"))
    }
}

@Suite struct AccountSessionGenerationTests {
    @Test func aCallFromAnEndedSessionNoLongerCounts() {
        var generation = AccountSessionGeneration()
        let refreshStarted = generation.current
        #expect(generation.isCurrent(refreshStarted))
        generation.advance()
        #expect(!generation.isCurrent(refreshStarted))
        let afterSignIn = generation.current
        generation.advance()
        #expect(!generation.isCurrent(afterSignIn))
        #expect(generation.isCurrent(generation.current))
    }
}

@Suite struct LeaseForwardingTests {
    @Test func sendsANewLeaseToARelayThatTakesLeases() {
        #expect(LeaseForwarding.decide(lease: "a.b", relayAcceptsLeases: true, lastSent: nil) == .send)
        #expect(LeaseForwarding.decide(lease: "c.d", relayAcceptsLeases: true, lastSent: "a.b") == .send)
    }

    @Test func sendsNothingElse() {
        #expect(LeaseForwarding.decide(lease: nil, relayAcceptsLeases: true, lastSent: nil) == .noLease)
        #expect(LeaseForwarding.decide(lease: "", relayAcceptsLeases: true, lastSent: nil) == .noLease)
        #expect(LeaseForwarding.decide(lease: "a.b", relayAcceptsLeases: false, lastSent: nil) == .relayWithoutLeases)
        #expect(LeaseForwarding.decide(lease: "a.b", relayAcceptsLeases: true, lastSent: "a.b") == .alreadySent)
    }

    @Test func retriesOncePerLeaseAfterAPlanStop() {
        #expect(LeaseForwarding.retryAfterPlanStop(lease: "a.b", lastRetried: nil))
        #expect(!LeaseForwarding.retryAfterPlanStop(lease: "a.b", lastRetried: "a.b"))
        #expect(LeaseForwarding.retryAfterPlanStop(lease: "c.d", lastRetried: "a.b"))
        #expect(!LeaseForwarding.retryAfterPlanStop(lease: nil, lastRetried: nil))
        #expect(!LeaseForwarding.retryAfterPlanStop(lease: "", lastRetried: nil))
    }

    @Test func putsTheLeaseInAClaimOnlyForARelayThatTakesLeases() {
        #expect(LeaseForwarding.claimLease("a.b", relayAcceptsLeases: true) == "a.b")
        #expect(LeaseForwarding.claimLease("a.b", relayAcceptsLeases: false) == nil)
        #expect(LeaseForwarding.claimLease(nil, relayAcceptsLeases: true) == nil)
    }
}

@Suite struct AccountPlanSummaryTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func summary(_ plan: AccountPlan) -> AccountPlanSummary {
        AccountPlanSummary(plan: plan, now: now, dateText: { "D\(Int($0.timeIntervalSince(self.now) / 86_400))" })
    }

    @Test func countsTrialDaysUp() {
        #expect(AccountPlanSummary.daysLeft(until: now.addingTimeInterval(30 * 3600), now: now) == 2)
        #expect(AccountPlanSummary.daysLeft(until: now.addingTimeInterval(86_400), now: now) == 1)
        #expect(AccountPlanSummary.daysLeft(until: now.addingTimeInterval(-10), now: now) == 0)
    }

    @Test func trial() {
        let plan = summary(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(9 * 86_400)))
        #expect(plan.name == "Trial")
        #expect(plan.status == "9 days left")
        #expect(plan.tone == .good)
        #expect(plan.hint == "The trial ends D9. Subscribe to keep the iPhone relay after that.")
        #expect(!plan.hasBilling)
        let lastDay = summary(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(3600)))
        #expect(lastDay.status == "1 day left")
        #expect(lastDay.tone == .attention)
        #expect(summary(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(-60))).status == "Expired")
    }

    @Test func activeMonthlyAndYearly() {
        let monthly = summary(AccountPlan(status: .active, currentPeriodEnd: now.addingTimeInterval(20 * 86_400), interval: .month))
        #expect(monthly.name == "stew Pro, monthly")
        #expect(monthly.status == "Active")
        #expect(monthly.tone == .good)
        #expect(monthly.hint == "Renews D20.")
        #expect(monthly.hasBilling)
        #expect(summary(AccountPlan(status: .active, interval: .year)).name == "stew Pro, yearly")
    }

    @Test func cancelAtPeriodEnd() {
        let plan = summary(AccountPlan(status: .active, currentPeriodEnd: now.addingTimeInterval(20 * 86_400), cancelAtPeriodEnd: true, interval: .year))
        #expect(plan.status == "Not renewing")
        #expect(plan.tone == .attention)
        #expect(plan.hint.hasPrefix("Ends D20."))
    }

    @Test func paymentProblem() {
        let plan = summary(AccountPlan(status: .pastDue, interval: .month))
        #expect(plan.status == "Payment problem")
        #expect(plan.tone == .attention)
        #expect(plan.hasBilling)
    }

    @Test func canceledAndExpired() {
        #expect(summary(AccountPlan(status: .canceled, currentPeriodEnd: now.addingTimeInterval(86_400), interval: .month)).status == "Canceled")
        #expect(summary(AccountPlan(status: .canceled, currentPeriodEnd: now.addingTimeInterval(-86_400), interval: .month)).status == "Expired")
        let expiredTrial = summary(AccountPlan(status: .expired))
        #expect(expiredTrial.name == "Trial")
        #expect(expiredTrial.status == "Expired")
        #expect(!expiredTrial.hasBilling)
        #expect(summary(AccountPlan(status: .expired, interval: .year)).hasBilling)
    }

    @Test func giftOnly() {
        let plan = summary(AccountPlan(status: .gift, giftEndsAt: now.addingTimeInterval(60 * 86_400)))
        #expect(plan.name == "stew Pro (gift)")
        #expect(plan.status == "Active")
        #expect(plan.tone == .good)
        #expect(plan.hint == "Gift ends D60.")
        #expect(plan.subscribeHint == "Subscribe to keep stew Pro after the gift ends.")
        #expect(!plan.hasBilling)
        #expect(summary(AccountPlan(status: .gift)).hint == "The gift has no end date.")
    }

    @Test func giftBesideAPaidPlanShowsThePaidPlan() {
        let longerGift = summary(AccountPlan(
            status: .active, currentPeriodEnd: now.addingTimeInterval(20 * 86_400), interval: .month, giftEndsAt: now.addingTimeInterval(90 * 86_400)
        ))
        #expect(longerGift.name == "stew Pro, monthly")
        #expect(longerGift.status == "Active")
        #expect(longerGift.hint == "Renews D20.\nGift until D90.")
        #expect(longerGift.subscribeHint == "Checkout opens in your browser.")
        let shorterGift = summary(AccountPlan(
            status: .active, currentPeriodEnd: now.addingTimeInterval(20 * 86_400), interval: .month, giftEndsAt: now.addingTimeInterval(10 * 86_400)
        ))
        #expect(shorterGift.hint == "Renews D20.")
    }

    @Test func aGiftBesideATrialShowsOnlyWhenItOutlastsIt() {
        let shorterGift = summary(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(9 * 86_400), giftEndsAt: now.addingTimeInterval(5 * 86_400)))
        #expect(shorterGift.hint == "The trial ends D9. Subscribe to keep the iPhone relay after that.")
        let longerGift = summary(AccountPlan(status: .trial, trialEndsAt: now.addingTimeInterval(9 * 86_400), giftEndsAt: now.addingTimeInterval(30 * 86_400)))
        #expect(longerGift.hint == "The trial ends D9. Subscribe to keep the iPhone relay after that.\nGift until D30.")
    }

    @Test func anEndedGiftShowsAsTheGiftWithItsEnd() {
        let ended = summary(AccountPlan(status: .gift, trialEndsAt: now.addingTimeInterval(-30 * 86_400), giftEndsAt: now.addingTimeInterval(-86_400)))
        #expect(ended.name == "stew Pro (gift)")
        #expect(ended.status == "Expired")
        #expect(ended.tone == .attention)
        #expect(ended.hint == "Ended D-1. Subscribe to use the iPhone relay again.")
        #expect(ended.subscribeHint == "Checkout opens in your browser.")
        let reportedExpired = summary(AccountPlan(status: .expired, trialEndsAt: now.addingTimeInterval(-30 * 86_400), giftEndsAt: now.addingTimeInterval(-86_400)))
        #expect(reportedExpired.name == "stew Pro (gift)")
        #expect(reportedExpired.hint == "Ended D-1. Subscribe to use the iPhone relay again.")
    }

    @Test func aGiftThatEndedBeforeTheLastPlanLeavesThatPlan() {
        let trialAfterGift = summary(AccountPlan(status: .expired, trialEndsAt: now.addingTimeInterval(-86_400), giftEndsAt: now.addingTimeInterval(-10 * 86_400)))
        #expect(trialAfterGift.name == "Trial")
        #expect(trialAfterGift.hint == "Subscribe to use the iPhone relay again.")
        let paidAfterGift = summary(AccountPlan(
            status: .expired, currentPeriodEnd: now.addingTimeInterval(-86_400), interval: .month, giftEndsAt: now.addingTimeInterval(-10 * 86_400)
        ))
        #expect(paidAfterGift.name == "stew Pro, monthly")
    }

    @Test func anEndedGiftBesideAPaidPlanAddsNothing() {
        let paidAfterGift = summary(AccountPlan(
            status: .active, currentPeriodEnd: now.addingTimeInterval(20 * 86_400), interval: .year, giftEndsAt: now.addingTimeInterval(-86_400)
        ))
        #expect(paidAfterGift.hint == "Renews D20.")
    }

    @Test func aRenewingAppStoreSubscription() {
        let monthly = summary(AccountPlan(status: .active, currentPeriodEnd: now.addingTimeInterval(20 * 86_400), interval: .month, source: .appStore))
        #expect(monthly.name == "stew Pro, monthly (App Store)")
        #expect(monthly.status == "Active")
        #expect(monthly.tone == .good)
        #expect(monthly.hint == "Renews D20. Manage it on your iPhone: Settings ▸ Apple Account ▸ Subscriptions.")
        #expect(!monthly.hasBilling)
        #expect(monthly.webPlan?.text == "Costs less than the App Store")
        #expect(monthly.webPlan?.hint == "To switch, cancel the App Store subscription on your iPhone, then subscribe here. The web plan starts when the App Store period ends.")
        #expect(summary(AccountPlan(status: .active, interval: .year, source: .appStore)).name == "stew Pro, yearly (App Store)")
        #expect(summary(AccountPlan(status: .active, source: .appStore)).name == "stew Pro (App Store)")
    }

    @Test func anAppStoreSubscriptionThatDoesNotRenew() {
        let plan = summary(AccountPlan(
            status: .active, currentPeriodEnd: now.addingTimeInterval(20 * 86_400), cancelAtPeriodEnd: true, interval: .year, source: .appStore
        ))
        #expect(plan.name == "stew Pro, yearly (App Store)")
        #expect(plan.status == "Not renewing")
        #expect(plan.tone == .attention)
        #expect(plan.hint == "Ends D20. Manage it on your iPhone: Settings ▸ Apple Account ▸ Subscriptions.")
        #expect(!plan.hasBilling)
        #expect(plan.webPlan == nil)
        #expect(plan.subscribeHint.hasPrefix("Starts when your App Store subscription ends D20."))
        #expect(!plan.asksForVoucher)
        #expect(plan.paidNotice == "Subscribed. The web plan starts when your App Store subscription ends D20.")
    }

    @Test func aWebPlanLinedUpBehindTheAppStoreShowsWhenItStarts() {
        let end = now.addingTimeInterval(20 * 86_400)
        let appStorePlan = AccountPlan(status: .active, currentPeriodEnd: end, cancelAtPeriodEnd: true, interval: .year, source: .appStore)
        let plan = AccountPlanSummary(
            plan: appStorePlan, nextPlan: AccountNextPlan(source: .stripe, interval: .month, startsAt: end), now: now,
            dateText: { "D\(Int($0.timeIntervalSince(self.now) / 86_400))" }
        )
        #expect(plan.name == "stew Pro, yearly (App Store)")
        #expect(plan.status == "Not renewing")
        #expect(plan.tone == .neutral)
        #expect(plan.hint == "Ends D20. Manage it on your iPhone: Settings ▸ Apple Account ▸ Subscriptions.")
        #expect(plan.webPlan?.text == "stew Pro, monthly")
        #expect(plan.webPlan?.hint == "Starts D20, when your App Store subscription ends.")
        #expect(!plan.hasBilling)
        // Without its own start, the App Store period's end; without an interval, plain stew Pro.
        let sparse = AccountPlanSummary(plan: appStorePlan, nextPlan: AccountNextPlan(), now: now, dateText: { "D\(Int($0.timeIntervalSince(self.now) / 86_400))" })
        #expect(sparse.webPlan?.text == "stew Pro")
        #expect(sparse.webPlan?.hint == "Starts D20, when your App Store subscription ends.")
        // Without a lined-up plan, the subscription that does not renew still asks for attention.
        #expect(summary(appStorePlan).tone == .attention)
        #expect(summary(appStorePlan).webPlan == nil)
    }

    @Test func aStripePlanKeepsItsForms() {
        let plan = summary(AccountPlan(status: .active, currentPeriodEnd: now.addingTimeInterval(20 * 86_400), interval: .month, source: .stripe))
        #expect(plan.name == "stew Pro, monthly")
        #expect(plan.hint == "Renews D20.")
        #expect(plan.hasBilling)
        #expect(plan.webPlan == nil)
        #expect(plan.asksForVoucher)
        #expect(plan.subscribeHint == "Checkout opens in your browser.")
        #expect(plan.paidNotice == "Payment received. Your plan is active.")
    }

    @Test func anAppStorePaymentProblemPointsToTheIPhone() {
        let plan = summary(AccountPlan(status: .pastDue, interval: .month, source: .appStore))
        #expect(plan.status == "Payment problem")
        #expect(plan.hint.contains("on your iPhone"))
        #expect(!plan.hint.contains("Manage billing"))
        #expect(!plan.hasBilling)
    }

    @Test func anEndedAppStoreSubscriptionShowsWithItsEnd() {
        let ended = AccountAppStoreSubscription(renews: false, expiresAt: now.addingTimeInterval(-2 * 86_400))
        let plan = AccountPlanSummary(
            plan: AccountPlan(status: .expired, trialEndsAt: now.addingTimeInterval(-40 * 86_400)), appStore: ended, now: now,
            dateText: { "D\(Int($0.timeIntervalSince(self.now) / 86_400))" }
        )
        #expect(plan.name == "stew Pro (App Store)")
        #expect(plan.status == "Expired")
        #expect(plan.hint == "Ended D-2. Subscribe to use the iPhone relay again.")
        // A later trial or paid period is what ended then.
        let beforeTrial = AccountPlanSummary(
            plan: AccountPlan(status: .expired, trialEndsAt: now.addingTimeInterval(-86_400)), appStore: ended, now: now, dateText: { _ in "" }
        )
        #expect(beforeTrial.name == "Trial")
    }

    @Test func anUnknownStatusShowsItsName() {
        let plan = summary(AccountPlan(status: .other("on_hold")))
        #expect(plan.status == "On Hold")
        #expect(plan.tone == .neutral)
    }
}

@Suite struct AccountTokenStoreTests {
    @Test func memoryStore() throws {
        let store = MemoryAccountTokenStore()
        #expect(store.read() == nil)
        try store.save("tok")
        #expect(store.read() == "tok")
        store.delete()
        #expect(store.read() == nil)
    }

    @Test func fileStoreKeepsTheTokenPrivate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stew-account-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("account-session").path
        let store = FileAccountTokenStore(path: path)
        #expect(store.read() == nil)
        try store.save("tok")
        #expect(FileAccountTokenStore(path: path).read() == "tok")
        let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        store.delete()
        #expect(store.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func keychainStoreUsesTheAccountService() {
        // Only the name: tests never touch the real keychain.
        #expect(KeychainAccountTokenStore.service == "nl.koode.stew.account")
    }
}

@Suite struct HeardFromTests {
    private func accountJSON(heardFrom: String?) -> String {
        let field = heardFrom.map { #","heardFrom":\#($0)"# } ?? ""
        return #"{"id":"acc_1","email":"abby@example.com","plan":{"status":"trial"},"entitled":true\#(field)}"#
    }

    private func decoded(heardFrom: String?) throws -> Account {
        try AccountClient.decodeAccount(Data(accountJSON(heardFrom: heardFrom).utf8))
    }

    private func sample(_ heardFrom: AccountHeardFrom, id: String = "acc_1") -> Account {
        Account(id: id, email: "abby@example.com", plan: AccountPlan(status: .trial), entitled: true, heardFrom: heardFrom)
    }

    @Test func theSourcesAreTheContractsKeysInItsOrder() {
        #expect(HeardFromSource.allCases.map(\.rawValue) == [
            "hacker_news", "reddit", "x", "bluesky", "discord", "awesome_claude_code", "product_hunt", "github", "claude_plugin_directory", "youtube", "friend", "search", "other",
        ])
        #expect(Set(HeardFromSource.allCases.map(\.label)).count == HeardFromSource.allCases.count)
    }

    @Test func readsWhetherTheServerAsks() throws {
        #expect(try decoded(heardFrom: nil).heardFrom == .notOffered)
        #expect(try decoded(heardFrom: "null").heardFrom == .unanswered)
        let answered = try decoded(heardFrom: #"{"source":"reddit","detail":null,"skipped":false,"answeredAt":"2026-12-01T10:00:00Z"}"#)
        #expect(answered.heardFrom == .answered(HeardFromAnswer(source: "reddit", answeredAt: Date(timeIntervalSince1970: 1_796_119_200))))
        let skipped = try decoded(heardFrom: #"{"source":null,"detail":null,"skipped":true,"answeredAt":"2026-12-01T10:00:00Z"}"#)
        guard case .answered(let skip) = skipped.heardFrom else { Issue.record("not answered"); return }
        #expect(skip.skipped)
        // An answer in a shape this build does not know still counts as answered.
        guard case .answered = try decoded(heardFrom: #"{"source":7,"answeredAt":"soon"}"#).heardFrom else { Issue.record("not answered"); return }
        guard case .answered = try decoded(heardFrom: #""reddit""#).heardFrom else { Issue.record("not answered"); return }
    }

    @Test func roundTripsTheAccount() throws {
        for state in [AccountHeardFrom.notOffered, .unanswered, .answered(HeardFromAnswer(source: "x", detail: "a post"))] {
            let account = sample(state)
            let data = try JSONEncoder().encode(account)
            #expect(try JSONDecoder().decode(Account.self, from: data) == account)
        }
    }

    @Test func sendsTheAnswerOrTheSkipWithTheSession() async throws {
        let answered = accountJSON(heardFrom: #"{"source":"other","detail":"A newsletter","skipped":false,"answeredAt":"2026-12-01T10:00:00Z"}"#)
        let (client, transport) = client([.http(200, answered), .http(200, answered), .http(200, answered)])
        let account = try await client.answerHeardFrom(.answer(.other, detail: "A newsletter"), token: "tok")
        guard case .answered(let answer) = account.heardFrom else { Issue.record("not answered"); return }
        #expect(answer.detail == "A newsletter")
        _ = try await client.answerHeardFrom(.answer(.hackerNews, detail: nil), token: "tok")
        _ = try await client.answerHeardFrom(.skip, token: "tok")
        let requests = transport.requests
        #expect(requests.allSatisfy { $0.httpMethod == "POST" && $0.url?.path == "/v1/account/heard-from" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "authorization") == "Bearer tok" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "content-type") == "application/json" })
        let bodies = requests.compactMap { $0.httpBody.map { String(decoding: $0, as: UTF8.self) } }
        #expect(bodies == [#"{"detail":"A newsletter","source":"other"}"#, #"{"source":"hacker_news"}"#, #"{"skipped":true}"#])
    }

    @Test func theOtherCallsStillSendStringBodies() throws {
        let client = AccountClient(server: server, transport: StubTransport([]), userAgent: "stew/1")
        let request = try client.request("POST", "/v1/sign-in", token: nil, body: ["email": "abby@example.com", "deviceName": "Mac"])
        #expect(bodyObject(request) == ["email": "abby@example.com", "deviceName": "Mac"])
    }

    @Test func onlyOtherCarriesItsTextTrimmedAndLimited() {
        #expect(HeardFromQuestion().reply == nil)
        #expect(!HeardFromQuestion().canSend)
        #expect(HeardFromQuestion(source: .reddit, detail: "ignored").reply == .answer(.reddit, detail: nil))
        #expect(HeardFromQuestion(source: .other, detail: "  A newsletter \n").reply == .answer(.other, detail: "A newsletter"))
        #expect(HeardFromQuestion(source: .other, detail: "   ").reply == .answer(.other, detail: nil))
        let long = String(repeating: "é", count: 250)
        #expect(HeardFromQuestion(source: .other, detail: long).reply == .answer(.other, detail: String(repeating: "é", count: 200)))
        #expect(HeardFromQuestion.limited(long).count == HeardFromQuestion.longestDetail)
        #expect(HeardFromQuestion(source: .other).showsDetail)
        #expect(!HeardFromQuestion(source: .friend).showsDetail)
    }

    @Test func showsOnlyWhileTheServerAsksAndThisMacDidNotAnswer() {
        #expect(HeardFromQuestion.shows(account: sample(.unanswered), doneFor: []))
        #expect(HeardFromQuestion.shows(account: sample(.unanswered), doneFor: ["acc_other"]))
        #expect(!HeardFromQuestion.shows(account: sample(.unanswered), doneFor: ["acc_1"]))
        #expect(!HeardFromQuestion.shows(account: sample(.notOffered), doneFor: []))
        #expect(!HeardFromQuestion.shows(account: sample(.answered(HeardFromAnswer(skipped: true))), doneFor: []))
        #expect(!HeardFromQuestion.shows(account: nil, doneFor: []))
    }

    @Test func setupAsksOnceSignedOutOrWhileTheAccountHasNoAnswer() {
        #expect(HeardFromSetup.asks(nil, signedIn: false, account: nil, doneFor: []))
        #expect(HeardFromSetup.asks(nil, signedIn: true, account: sample(.unanswered), doneFor: []))
        #expect(!HeardFromSetup.asks(nil, signedIn: true, account: sample(.unanswered), doneFor: ["acc_1"]))
        #expect(!HeardFromSetup.asks(nil, signedIn: true, account: sample(.answered(HeardFromAnswer(skipped: true))), doneFor: []))
        #expect(!HeardFromSetup.asks(HeardFromSetup(), signedIn: false, account: nil, doneFor: []))
    }

    @Test func setupsReplyGoesWithAnAccountThatHasNoAnswer() {
        let picked = HeardFromSetup(reply: .answer(.reddit, detail: nil))
        #expect(HeardFromSetup.replyToSend(picked, account: sample(.unanswered), doneFor: []) == .answer(.reddit, detail: nil))
        #expect(HeardFromSetup.replyToSend(picked, account: sample(.unanswered), doneFor: ["acc_1"]) == nil)
        #expect(HeardFromSetup.replyToSend(picked, account: sample(.answered(HeardFromAnswer(skipped: true))), doneFor: []) == nil)
        #expect(HeardFromSetup.replyToSend(HeardFromSetup(), account: sample(.unanswered), doneFor: []) == nil)
        #expect(HeardFromSetup.replyToSend(nil, account: sample(.unanswered), doneFor: []) == nil)
    }

    @Test func theDaemonStateKeepsWhatSetupAskedAndReadsOldFilesWithout() throws {
        let state = DaemonState(heardFromInSetup: HeardFromSetup(reply: .answer(.friend, detail: nil)))
        let decoded = try JSONDecoder().decode(DaemonState.self, from: JSONEncoder().encode(state))
        #expect(decoded.heardFromInSetup == HeardFromSetup(reply: .answer(.friend, detail: nil)))
        #expect(try JSONDecoder().decode(DaemonState.self, from: Data("{}".utf8)).heardFromInSetup == nil)
    }

    @Test func aRefusalDropsTheReplyAndOnlyABriefOutageKeepsIt() async {
        let cases: [(StubTransport.Reply, HeardFromQuestion.Outcome)] = [
            (.http(404, #"{"error":"not_found"}"#), .dropped),
            (.http(404, "<html>Not Found</html>"), .dropped),
            (.http(409, #"{"error":"already_answered"}"#), .dropped),
            (.http(400, #"{"error":"invalid_heard_from"}"#), .dropped),
            (.http(200, "not json"), .dropped),
            (.http(401, #"{"error":"signed_out"}"#), .signedOut),
            (.http(502, "<html>Bad gateway</html>"), .retryLater),
            (.http(429, #"{"error":"rate_limited","retryAfter":5}"#), .retryLater),
            (.failure, .retryLater),
        ]
        for (reply, expected) in cases {
            let (client, _) = client([reply])
            let result: Result<Account, AccountError>
            do {
                result = .success(try await client.answerHeardFrom(.skip, token: "tok"))
            } catch let error as AccountError {
                result = .failure(error)
            } catch {
                Issue.record("unexpected \(error)")
                continue
            }
            #expect(HeardFromQuestion.outcome(result) == expected)
        }
        let stored = sample(.answered(HeardFromAnswer(skipped: true)))
        #expect(HeardFromQuestion.outcome(.success(stored)) == .stored(stored))
    }

    @Test func resendsAKeptReplyOnlyWhileTheServerHasNoAnswer() {
        let pending = HeardFromPending(accountId: "acc_1", reply: .answer(.youtube, detail: nil))
        #expect(HeardFromQuestion.shouldResend(pending, account: sample(.unanswered)))
        #expect(!HeardFromQuestion.shouldResend(pending, account: sample(.answered(HeardFromAnswer(source: "youtube")))))
        #expect(!HeardFromQuestion.shouldResend(pending, account: sample(.notOffered)))
        #expect(!HeardFromQuestion.shouldResend(pending, account: sample(.unanswered, id: "acc_2")))
        #expect(!HeardFromQuestion.shouldResend(nil, account: sample(.unanswered)))
    }

    @Test func theDaemonStateKeepsWhatWasAnswered() throws {
        let pending = HeardFromPending(accountId: "acc_1", reply: .answer(.other, detail: "A podcast"))
        let state = DaemonState(heardFromDone: ["acc_1"], heardFromPending: pending)
        #expect(DaemonState.decode(try state.encoded()) == state)
        let skipped = DaemonState(heardFromDone: ["acc_2"], heardFromPending: HeardFromPending(accountId: "acc_2", reply: .skip))
        #expect(DaemonState.decode(try skipped.encoded()) == skipped)
        let older = DaemonState.decode(Data(#"{"announcedVersions":["0.2.0"]}"#.utf8))
        #expect(older.heardFromDone == [])
        #expect(older.heardFromPending == nil)
        #expect(older.announcedVersions == ["0.2.0"])
    }
}

private extension JSONEncoder {
    /// Writes times the way the account server does.
    static let iso8601: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

@Suite struct AccountPlanSubscribedTests {
    @Test func aRunningPaidSubscriptionCounts() {
        #expect(AccountPlan(status: .active).isSubscribed)
        #expect(AccountPlan(status: .active, cancelAtPeriodEnd: true).isSubscribed)
        #expect(AccountPlan(status: .pastDue).isSubscribed)
    }

    @Test func trialsGiftsAndEndedPlansDoNotCount() {
        for status in [AccountPlanStatus.trial, .gift, .canceled, .expired, .other("paused")] {
            #expect(!AccountPlan(status: status).isSubscribed)
        }
    }
}
