import XCTest
import CompassCore

/// Keyboard and long-text states no board draws (`-variant`, `ScreenVariant` in the app), shot on the
/// iPhone 16e (`renders/ios/extra/<ID>-<variant>.png`, `ScreenshotTests.testZ_TypingExtras`) and on the
/// iPhone SE (`renders/ios-se/<ID>-<variant>.png`, `SmallScreenKeyboardTests`). Each shot also checks
/// what the state is for: the field, its action and Cancel above the keyboard; nothing overlapping.
@MainActor
enum TypingExtras {
    enum Check {
        /// A sheet riding on the keyboard: its text field, `actions` and Cancel all above the keys.
        case sheetAboveKeyboard(actions: [String])
        /// A lifted action: the field (and B5's chip) stay above it, the action above the keys.
        case fieldAboveAction(action: String)
        /// Today's note field riding on the keys, below the nav.
        case todayField
        /// The subject line stops above the question at 224.
        case subjectAboveFocal(prefix: String)
        /// A control that must be on screen and hittable.
        case control(label: String)
        /// A field under a question (D3 typed): at least one full line shown, its underline at least 8
        /// above the lifted action.
        case lineAboveAction(action: String)
    }

    struct Shot {
        let id: ScreenID
        let variant: String
        let check: Check
        /// Size-dependent: also shot on the iPhone SE.
        var small: Bool = true
        /// At AX5 (`-ax5`, `-ax5` added to the name).
        var ax5: Bool = false
        var name: String { "\(id.rawValue)-\(variant)" + (ax5 ? "-ax5" : "") }
    }

    static let shots: [Shot] = [
        Shot(id: .c3, variant: "edit-note", check: .sheetAboveKeyboard(actions: ["Save"])),
        Shot(id: .c3, variant: "add-words", check: .sheetAboveKeyboard(actions: ["Save"])),
        Shot(id: .g1, variant: "add-part", check: .sheetAboveKeyboard(actions: ["Save"])),
        Shot(id: .g1, variant: "edit-part", check: .sheetAboveKeyboard(actions: ["Save"])),
        Shot(id: .b5, variant: "long-text", check: .fieldAboveAction(action: "Add step")),
        Shot(id: .c10, variant: "long-text", check: .todayField),
        Shot(id: .c10, variant: "change-step", check: .todayField),
        Shot(id: .b3, variant: "long-text", check: .subjectAboveFocal(prefix: "Patient with the team")),
        // D3 typed: at Large the question is one line; at AX5 it takes two on any phone, and on the SE the
        // question and field scroll as one column so the field keeps a line above Save.
        Shot(id: .d3, variant: "typing", check: .lineAboveAction(action: "Save")),
        Shot(id: .d3, variant: "typing", check: .lineAboveAction(action: "Save"), ax5: true),
        // G2's last step is a day moved by a long reflection: titled as on E2, not drawn whole (also on the SE).
        Shot(id: .g2, variant: "long-reflection", check: .control(label: "Set the next goal")),
        Shot(id: .g2, variant: "long-reflection", check: .control(label: "Set the next goal"), ax5: true),
        Shot(id: .b8, variant: "long-text", check: .control(label: "Speak your intention"), small: false),
        Shot(id: .i2, variant: "note-under-notice", check: .control(label: "Sam is free Friday after 7"), small: false),
        Shot(id: .c3, variant: "delete-note", check: .control(label: "Delete note"), small: false),
        Shot(id: .g1, variant: "remove-part", check: .control(label: "Remove part"), small: false),
    ]

    /// Launch, wait for the screen, save `<name>.png` under `directory`, then check the state.
    static func run(_ shot: Shot, in test: XCTestCase, directory: URL, fileName: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-screen", shot.id.rawValue, "-uitest", "-variant", shot.variant] + (shot.ax5 ? ["-ax5"] : [])
        app.launch()
        let marker = app.descendants(matching: .any)["screen-\(shot.id.rawValue)"]
        if !marker.waitForExistence(timeout: 10) {
            XCTFail("\(shot.name): accessibility marker screen-\(shot.id.rawValue) not found")
        }
        Thread.sleep(forTimeInterval: 0.8)
        SystemBanners.dismiss()
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = fileName
        attachment.lifetime = .keepAlways
        test.add(attachment)
        let url = directory.appendingPathComponent("\(fileName).png")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try image.pngRepresentation.write(to: url)
        } catch {
            XCTFail("\(fileName): could not write \(url.path): \(error)")
        }
        check(shot, app: app)
        app.terminate()
    }

    private static func check(_ shot: Shot, app: XCUIApplication) {
        let window = app.windows.firstMatch.frame
        // Same estimate as ScreenMetrics.estimatedKeyboardHeight (Home-button phones: 260).
        let keyboardTop = window.maxY - (window.height < 700 ? 260 : 336)
        let name = shot.name
        let field = (app.textViews.allElementsBoundByIndex + app.textFields.allElementsBoundByIndex)
            .first { $0.exists && $0.frame.height > 0 }

        switch shot.check {
        case .sheetAboveKeyboard(let actions):
            guard let field else { XCTFail("\(name): no text field"); return }
            XCTAssertLessThanOrEqual(field.frame.maxY, keyboardTop + 0.5, "\(name): field under the keyboard (\(field.frame))")
            for label in actions + ["Cancel"] {
                let button = app.buttons[label]
                guard button.waitForExistence(timeout: 3) else { XCTFail("\(name): no “\(label)”"); continue }
                XCTAssertLessThanOrEqual(button.frame.maxY, keyboardTop + 0.5, "\(name): “\(label)” under the keyboard (\(button.frame))")
                XCTAssertGreaterThanOrEqual(button.frame.minY, window.minY, "\(name): “\(label)” off the top (\(button.frame))")
                XCTAssertFalse(button.frame.intersects(field.frame), "\(name): “\(label)” \(button.frame) overlaps the field \(field.frame)")
            }
        case .fieldAboveAction(let label):
            guard let field else { XCTFail("\(name): no text field"); return }
            let action = app.buttons[label]
            guard action.waitForExistence(timeout: 3) else { XCTFail("\(name): no “\(label)”"); return }
            XCTAssertLessThanOrEqual(action.frame.maxY, keyboardTop + 0.5, "\(name): action under the keyboard (\(action.frame))")
            XCTAssertLessThanOrEqual(field.frame.maxY, action.frame.minY + 0.5, "\(name): field \(field.frame) runs under the action \(action.frame)")
            let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Counts toward'")).firstMatch
            if chip.exists {
                XCTAssertFalse(chip.frame.intersects(field.frame), "\(name): chip \(chip.frame) overlaps the field \(field.frame)")
                XCTAssertFalse(chip.frame.intersects(action.frame), "\(name): chip \(chip.frame) covered by the action \(action.frame)")
            }
        case .lineAboveAction(let label):
            guard let field else { XCTFail("\(name): no text field"); return }
            let action = app.buttons[label]
            guard action.waitForExistence(timeout: 3) else { XCTFail("\(name): no “\(label)”"); return }
            XCTAssertLessThanOrEqual(action.frame.maxY, keyboardTop + 0.5, "\(name): action under the keyboard (\(action.frame))")
            // One live line is 32pt (40 at AX5); the underline is 16 + 1.5 under the text, then 8 to the action.
            XCTAssertGreaterThanOrEqual(field.frame.height, 31, "\(name): field shows less than a line (\(field.frame))")
            XCTAssertLessThanOrEqual(field.frame.maxY + 17.5 + 8, action.frame.minY + 1,
                                     "\(name): field \(field.frame) too close to the action \(action.frame)")
            XCTAssertGreaterThanOrEqual(field.frame.minY, window.minY + 104, "\(name): field over the nav (\(field.frame))")
        case .todayField:
            guard let field else { XCTFail("\(name): no text field"); return }
            XCTAssertLessThanOrEqual(field.frame.maxY, keyboardTop + 0.5, "\(name): field under the keyboard (\(field.frame))")
            XCTAssertGreaterThanOrEqual(field.frame.minY, window.minY + 104, "\(name): field over the nav (\(field.frame))")
            // Grown past one line: the long words wrap instead of being cut with "…".
            XCTAssertGreaterThan(field.frame.height, 30, "\(name): field stayed one line (\(field.frame))")
        case .subjectAboveFocal(let prefix):
            let subject = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", prefix)).firstMatch
            guard subject.waitForExistence(timeout: 3) else { XCTFail("\(name): no subject starting “\(prefix)”"); return }
            XCTAssertLessThanOrEqual(subject.frame.maxY, window.minY + 224, "\(name): subject runs into the question (\(subject.frame))")
        case .control(let label):
            let control = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
            guard control.waitForExistence(timeout: 3) else { XCTFail("\(name): no “\(label)”"); return }
            // A short phone scrolls Today's notes row with the header (TodayLayout): scroll it into view.
            var tries = 0
            while !control.isHittable, tries < 3 {
                tries += 1
                let scroll = app.scrollViews.firstMatch
                if scroll.exists { scroll.swipeUp() } else { app.swipeUp() }
                Thread.sleep(forTimeInterval: 0.8)
            }
            XCTAssertTrue(window.contains(control.frame), "\(name): “\(label)” runs off the screen (\(control.frame))")
            XCTAssertTrue(control.isHittable, "\(name): “\(label)” isn't hittable (\(control.frame))")
        }
    }
}
