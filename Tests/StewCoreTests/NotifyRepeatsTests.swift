import Foundation
import Testing
@testable import StewCore

@Suite struct NotifyRepeatsTests {
    let session = SessionInfo(name: "web-app: build", id: "s1")
    let notify = NotifyRequest(title: "Build failed", body: "3 tests failed.", level: .error)

    func request(_ notify: NotifyRequest, session: SessionInfo? = nil, wait: Bool = false) -> StewRequest {
        StewRequest(session: session ?? self.session, prompt: .notify(notify), wait: wait)
    }

    @Test func theSameNotificationFromTheSameSessionHasTheSameKey() {
        #expect(NotifyRepeats.key(request(notify)) == NotifyRepeats.key(request(notify)))
    }

    @Test func anotherTextOrSessionIsAnotherNotification() {
        var other = notify
        other.body = "4 tests failed."
        #expect(NotifyRepeats.key(request(notify)) != NotifyRepeats.key(request(other)))
        let otherSession = SessionInfo(name: "web-app: build", id: "s2")
        #expect(NotifyRepeats.key(request(notify)) != NotifyRepeats.key(request(notify, session: otherSession)))
    }

    @Test func onlyNotificationsNobodyWaitsOnCount() {
        #expect(NotifyRepeats.key(request(notify, wait: true)) == nil)
        let question = StewRequest(session: session, prompt: .question(QuestionSet(questions: [])))
        #expect(NotifyRepeats.key(question) == nil)
    }

    @Test func aRepeatStaysQuietForAMinuteAfterClose() throws {
        let key = try #require(NotifyRepeats.key(request(notify)))
        let closedAt = Date(timeIntervalSince1970: 1_000)
        let closed = [key: closedAt]
        #expect(NotifyRepeats.isQuiet(key, closed: closed, now: closedAt.addingTimeInterval(59)))
        #expect(!NotifyRepeats.isQuiet(key, closed: closed, now: closedAt.addingTimeInterval(60)))
        #expect(!NotifyRepeats.isQuiet(key, closed: [:], now: closedAt))
        #expect(NotifyRepeats.pruned(closed, now: closedAt.addingTimeInterval(60)).isEmpty)
        #expect(NotifyRepeats.pruned(closed, now: closedAt.addingTimeInterval(30)) == closed)
    }

    @Test func theHeaderCountsRepeats() {
        #expect(NotifyRepeats.kindTitle("Notification", count: 1) == "Notification")
        #expect(NotifyRepeats.kindTitle("Error", count: 3) == "Error, sent 3 times")
    }
}
