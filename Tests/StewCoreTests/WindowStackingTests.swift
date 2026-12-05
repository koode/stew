import Testing
@testable import StewCore

struct WindowStackingTests {
    @Test func aStewWindowBehindOtherAppsGoesBackBehindTheOneInFrontOfIt() {
        let pairs = WindowStacking.windowsInFront(of: [30], frontToBack: [10, 20, 30, 40])
        #expect(pairs.map(\.window) == [30])
        #expect(pairs.map(\.behind) == [20])
    }

    @Test func aFrontmostWindowAndAWindowNotOnScreenStayWhereTheyAre() {
        #expect(WindowStacking.windowsInFront(of: [10, 99], frontToBack: [10, 20, 30]).isEmpty)
    }

    @Test func stackedStewWindowsKeepTheirOrderFrontToBack() {
        let pairs = WindowStacking.windowsInFront(of: [40, 30], frontToBack: [10, 20, 30, 40])
        #expect(pairs.map(\.window) == [30, 40])
        #expect(pairs.map(\.behind) == [20, 30])
    }
}
