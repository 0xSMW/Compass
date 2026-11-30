import XCTest
@testable import CompassCore

final class TodayLayoutTests: XCTestCase {
    func testTheBoardsPhonesKeepTheBoardsFrame() {
        XCTAssertFalse(TodayLayout.isCompact(screenHeight: 844))
        XCTAssertFalse(TodayLayout.isCompact(screenHeight: 812))
        XCTAssertEqual(TodayLayout.bottomShift(screenHeight: 844, safeBottom: 34), 0)
        XCTAssertEqual(TodayLayout.bottomShift(screenHeight: 932, safeBottom: 34), 0)
    }

    func testAnSEMovesTheDockIntoTheUnusedMargin() {
        XCTAssertTrue(TodayLayout.isCompact(screenHeight: 667))
        let shift: Double = TodayLayout.bottomShift(screenHeight: 667, safeBottom: 0)
        XCTAssertEqual(shift, 84)
        // Dock 680–744 on the design frame, measured from the bottom: 587–651 on 667, 16 above the edge.
        let dockBottom: Double = 667 - (844 - (744 + shift))
        XCTAssertEqual(dockBottom, 651)
        // Card bottom 656 → 563; the header region from 104 now has room for a three-line goal,
        // the intention and a note row above a one-line card.
        let cardBottom: Double = 667 - (844 - (656 + shift))
        let cardTop: Double = cardBottom - 176
        let goalBlock: Double = 24 + 120 + 16 + 24 + 24
        let room: Double = cardTop - 24 - 104
        XCTAssertGreaterThanOrEqual(room, goalBlock + 44)
    }
}
