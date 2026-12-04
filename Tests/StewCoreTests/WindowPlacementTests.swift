import CoreGraphics
import Testing
@testable import StewCore

@Suite struct WindowPlacementTests {
    private let studioDisplay = CGRect(x: 0, y: 0, width: 2560, height: 1415)
    private let farDisplay = CGRect(x: 5440, y: -155, width: 2304, height: 1296)

    @Test func keepsItsPlaceOnTheDisplayInUse() {
        let moved = CGRect(x: 100, y: 200, width: 840, height: 660)
        #expect(WindowPlacement.frame(moved, opening: studioDisplay) == moved)
    }

    @Test func comesToTheDisplayInUseFromAnother() {
        let leftOnFarDisplay = CGRect(x: 6030, y: 50, width: 1240, height: 660)
        let placed = WindowPlacement.frame(leftOnFarDisplay, opening: studioDisplay)
        #expect(placed == CGRect(x: 660, y: 377.5, width: 1240, height: 660))
    }

    @Test func aWindowHalfOverTheEdgeBelongsToTheDisplayWithItsCenter() {
        let mostlyOnFarDisplay = CGRect(x: 5000, y: 100, width: 1240, height: 660)
        #expect(WindowPlacement.frame(mostlyOnFarDisplay, opening: farDisplay) == mostlyOnFarDisplay)
        #expect(WindowPlacement.frame(mostlyOnFarDisplay, opening: studioDisplay).minX == 660)
    }

    @Test func neverOpensLargerThanTheDisplay() {
        let wide = CGRect(x: 6000, y: 0, width: 3000, height: 1600)
        let placed = WindowPlacement.frame(wide, opening: studioDisplay)
        #expect(placed == studioDisplay)
    }
}
