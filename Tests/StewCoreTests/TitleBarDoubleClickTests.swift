import Testing
@testable import StewCore

@Suite struct TitleBarDoubleClickTests {
    @Test func unsetZooms() {
        #expect(TitleBarDoubleClick(defaultsValue: nil) == .zoom)
    }

    @Test func storedChoices() {
        #expect(TitleBarDoubleClick(defaultsValue: "Maximize") == .zoom)
        #expect(TitleBarDoubleClick(defaultsValue: "Fill") == .zoom)
        #expect(TitleBarDoubleClick(defaultsValue: "Minimize") == .minimize)
        #expect(TitleBarDoubleClick(defaultsValue: "None") == .nothing)
    }
}
