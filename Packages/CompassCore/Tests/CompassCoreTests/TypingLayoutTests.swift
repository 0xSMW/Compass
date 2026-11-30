import XCTest
@testable import CompassCore

/// The numbers are the spec's frame: 390×844 (keyboard top 508, lifted action 436–492) and iPhone SE
/// 375×667 (keyboard top 407, action 335–391). Title lines are 40, live 32, body 24.
final class TypingLayoutTests: XCTestCase {
    /// Underline: 16 gap + 1.5 line.
    private let underline = 17.5
    /// B5's chip under the field: 16 + 44.
    private let chip = 60.0

    func testB5KeepsTheBoardsTwoLinesOnBothPhones() {
        // 844: title field at 224 with the chip under it: three lines fit above 436.
        let big = TypingLayout.visibleLines(1...6, fieldTop: 224, lineHeight: 40, below: underline + chip, actionTop: 436)
        XCTAssertEqual(big, 1...3)
        // SE: the chip moves beside the action; two lines (the board's step) still fit above 335.
        let se = TypingLayout.visibleLines(1...6, fieldTop: 224, lineHeight: 40, below: underline, actionTop: 335)
        XCTAssertEqual(se, 1...2)
    }

    func testATypedReflectionStopsAboveSave() {
        // D3 typing: question (one title line) then the live-style field at 280.
        XCTAssertEqual(TypingLayout.visibleLines(1...6, fieldTop: 280, lineHeight: 32, below: underline, actionTop: 436), 1...4)
        // SE: one line is all there is room for; the rest scrolls.
        XCTAssertEqual(TypingLayout.visibleLines(1...6, fieldTop: 280, lineHeight: 32, below: underline, actionTop: 335), 1...1)
    }

    func testATwoLineQuestionOnAnSEStillLeavesTheFieldALine() {
        // D3 typing on SE with the question on two title lines: the field would start at 320, under the
        // action at 335. The question and field scroll as one column ending 8 above the action, and the
        // field gets the lines that fit below the question: one, at Large and at AX5 (52pt title, 40pt live).
        XCTAssertEqual(TypingLayout.visibleLines(1...6, fieldTop: 224 + 80 + 16, lineHeight: 32, below: underline, actionTop: 335), 1...1)
        XCTAssertEqual(TypingLayout.visibleLines(1...6, fieldTop: 224 + 104 + 16, lineHeight: 40, below: underline, actionTop: 335), 1...1)
        // The column (224 to 327) holds that line: underline and gap included, it ends on the column's bottom.
        let column = 335 - TypingLayout.leastGap - 224
        XCTAssertGreaterThanOrEqual(column, 40 + underline)
    }

    func testNeverFewerThanOneLineAndNeverMoreThanTheField() {
        XCTAssertEqual(TypingLayout.visibleLines(1...6, fieldTop: 400, lineHeight: 40, below: underline, actionTop: 335), 1...1)
        XCTAssertEqual(TypingLayout.visibleLines(1...6, fieldTop: 0, lineHeight: 40, below: 0, actionTop: 2000), 1...6)
        XCTAssertEqual(TypingLayout.visibleLines(1...1, fieldTop: 0, lineHeight: 40, below: 0, actionTop: 2000), 1...1)
    }

    func testTheLowerBoundGivesWayToTheRoom() {
        // A4k (3...6 title lines from 128): six on 844, four on SE (the board's three still show).
        XCTAssertEqual(TypingLayout.visibleLines(3...6, fieldTop: 128, lineHeight: 40, below: underline, actionTop: 436), 3...6)
        XCTAssertEqual(TypingLayout.visibleLines(3...6, fieldTop: 128, lineHeight: 40, below: underline, actionTop: 335), 3...4)
        XCTAssertEqual(TypingLayout.visibleLines(3...6, fieldTop: 260, lineHeight: 40, below: underline, actionTop: 335), 1...1)
    }

    func testFractionalLayoutDoesNotLoseALine() {
        // Exactly two lines of room, reported a hair short.
        let room = 2 * 40 + underline + TypingLayout.leastGap
        XCTAssertEqual(TypingLayout.visibleLines(1...6, fieldTop: 100.2, lineHeight: 40, below: underline, actionTop: 100 + room), 1...2)
    }

    func testSheetsRideOnTheKeyboard() {
        // 844: keyboard 336 tall, the sheet's 52 margin tucks behind it: Cancel 460–508, Save 400–456.
        XCTAssertEqual(TypingLayout.sheetLift(containerBottom: 844, keyboardTop: 508, margin: 52), 284)
        // SE: 260-tall keyboard.
        XCTAssertEqual(TypingLayout.sheetLift(containerBottom: 667, keyboardTop: 407, margin: 52), 208)
        // Down, or not reaching the sheet.
        XCTAssertEqual(TypingLayout.sheetLift(containerBottom: 844, keyboardTop: nil, margin: 52), 0)
        XCTAssertEqual(TypingLayout.sheetLift(containerBottom: 844, keyboardTop: 844, margin: 52), 0)
        XCTAssertEqual(TypingLayout.sheetLift(containerBottom: 844, keyboardTop: 810, margin: 52), 0)
    }

    func testALiftedSheetStillFitsTheEditNoteSheetOnAnSE() {
        let lift = TypingLayout.sheetLift(containerBottom: 667, keyboardTop: 407, margin: 52)
        let maxHeight = TypingLayout.sheetMaxHeight(containerHeight: 667, safeTop: 56, lift: lift)
        XCTAssertGreaterThanOrEqual(maxHeight, 392)
        XCTAssertEqual(TypingLayout.sheetMaxHeight(containerHeight: 300, safeTop: 56, lift: 400), 0)
    }

    func testOnlyALoneNewlineIsReturn() {
        XCTAssertTrue(TextEntryRules.isReturn("\n"))
        XCTAssertFalse(TextEntryRules.isReturn("Call Sam\nabout Friday"))
        XCTAssertFalse(TextEntryRules.isReturn("\n\n"))
        XCTAssertFalse(TextEntryRules.isReturn("a"))
        XCTAssertFalse(TextEntryRules.isReturn(""))
    }

    func testPastedLinesBecomeOneLine() {
        XCTAssertEqual(TextEntryRules.flattened("Call Sam\nabout Friday"), "Call Sam about Friday")
        XCTAssertEqual(TextEntryRules.flattened("a\r\nb\rc\u{2028}d"), "a b c d")
        XCTAssertEqual(TextEntryRules.flattened("no breaks"), "no breaks")
    }
}
