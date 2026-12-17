import Foundation
import Testing
@testable import StewLink

@Suite struct LateResolvedTests {
    @Test func aLateResolvedKeepsItsFlag() throws {
        let resolved = LinkResolved(requestId: "request1", outcome: .answeredOnMac, late: true)
        let decoded = try JSONDecoder().decode(LinkResolved.self, from: JSONEncoder().encode(resolved))
        #expect(decoded.late == true)
        #expect(decoded.outcome == .answeredOnMac)
    }

    @Test func aResolvedFromAnOlderMacIsNotLate() throws {
        let older = #"{"requestId":"request1","outcome":"timedOut","resolvedAt":0}"#
        let decoded = try JSONDecoder().decode(LinkResolved.self, from: Data(older.utf8))
        #expect(decoded.late == nil)
    }

    @Test func anOrdinaryResolvedLeavesTheFlagOut() throws {
        let json = try JSONEncoder().encode(LinkResolved(requestId: "request1", outcome: .timedOut))
        #expect(!String(decoding: json, as: UTF8.self).contains("late"))
    }
}
