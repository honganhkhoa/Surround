//
//  DemoGameUITests.swift
//  SurroundUITests
//
//  The demo game: a local game opened from Settings to feel the gameplay
//  settings, or from a theme's page to see the theme on a board.
//

import XCTest
import UIKit

final class DemoGameUITests: SurroundJourneyUITestCase {
    private typealias ID = SurroundUITestContract.AccessibilityID

    private func skipUnlessCompactPhone() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Settings opens from the sidebar on Mac.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone,
                      "Settings opens from the avatar menu on the compact iPhone layout.")
        #endif
    }

    private func skipUnlessIPad() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The iPad journey measures the panel beside the board on iPad.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "The panel beside the board needs the iPad's width.")
        #endif
    }

    private func openSettings(in app: XCUIApplication) {
        tap(ID.accountMenu, in: app, matching: .button)
        tap(requiredMenuButton(ID.accountMenuSettings, title: "Settings", in: app),
            description: "Open Settings", in: app)
        element(ID.screenSettings, in: app)
    }

    /// Scrolls the screen up until the element can be tapped.
    private func scrolledTo(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        for _ in 0..<10 where !element.isHittable {
            app.swipeUp()
        }
        return element
    }

    private func demoTheme(_ theme: String, in app: XCUIApplication) -> XCUIElement {
        element(ID.demoTheme(theme), in: app, matching: .button)
    }

    private func caption(in app: XCUIApplication) -> XCUIElement {
        element(ID.demoCaption, in: app)
    }

    /// A theme's tile in the tray, with its row dragged until it shows.
    private func revealedDemoTheme(_ theme: String, in app: XCUIApplication) -> XCUIElement {
        revealedInTrayRow(demoTheme(theme, in: app), in: app)
    }

    /// Drags a row of the tray sideways until the element is inside the
    /// window. It reads frames: asking an element off the side of a row
    /// whether it can be tapped fails the test.
    private func revealedInTrayRow(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        let window = app.windows.firstMatch
        for _ in 0..<12 {
            let frame = element.frame, bounds = window.frame
            if frame.minX >= bounds.minX + 8, frame.maxX <= bounds.maxX - 8 { break }
            let row = (frame.midY - bounds.minY) / bounds.height
            let towardStart = frame.midX < bounds.midX
            window.coordinate(withNormalizedOffset: CGVector(dx: towardStart ? 0.3 : 0.7, dy: row))
                .press(forDuration: 0.05,
                       thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: towardStart ? 0.7 : 0.3, dy: row)))
        }
        return element
    }

    /// Settings' Try it out opens the demo game on the gameplay settings. A
    /// stone waits for Submit, is played, taken back, and the board cleared;
    /// a setting's card changes the real setting.
    func testSettingsOpensTheDemoGameOnItsGameplaySettings() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(orientation: .portrait)
        openSettings(in: app)
        tap(scrolledTo(element(ID.settingsTryDemo, in: app, matching: .button), in: app),
            description: "Try it out", in: app)
        element(ID.screenDemoGame, in: app)
        XCTAssertTrue(app.staticTexts["These are your real settings. The demo plays as a live game."].exists(within: 5),
                      "From Settings the tray opens on Gameplay.")
        XCTAssertTrue(app.staticTexts["Tap and drag to place a stone. Drag outside of the board to cancel."].exists)
        XCTAssertFalse(app.buttons[ID.demoUnlock].exists, "Their own theme needs no Unlock.")

        let board = element(ID.demoBoard, in: app)
        let opening = board.value as? String
        XCTAssertEqual(opening, "move 10, black to play")
        // The center point is empty after the ten opening moves.
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let submit = element(ID.demoSubmit, in: app, matching: .button)
        XCTAssertEqual(board.value as? String, opening, "A stone waiting for Submit is not on the board yet.")
        keepScreenshot("Demo game – a stone waits for Submit", in: app)
        tap(submit, description: "Submit", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String) != opening }, "Submit plays the stone.")
        XCTAssertTrue(pollUntil(timeout: 5) { !app.buttons[ID.demoSubmit].exists })

        let undo = element(ID.demoUndo, in: app, matching: .button)
        tap(undo, description: "Undo", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String) == opening }, "Undo takes the move back.")
        tap(ID.demoClear, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String) != opening }, "Clear empties the board.")
        XCTAssertTrue(pollUntil(timeout: 5) { !undo.isEnabled }, "An empty board has nothing to take back.")

        // Turning Auto-submit on plays a stone that was waiting: Submit is
        // gone with the setting on, so nothing may be left stranded.
        let empty = board.value as? String
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        element(ID.demoSubmit, in: app, matching: .button)
        let autoSubmit = revealedInTrayRow(element(ID.demoSetting("autoSubmit"), in: app), in: app)
        tap(autoSubmit, description: "Auto-submit moves on", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String) != empty },
                      "The waiting stone is played when Auto-submit is turned on.")
        XCTAssertTrue(pollUntil(timeout: 5) { !app.buttons[ID.demoSubmit].exists })
        tap(autoSubmit, description: "Auto-submit moves off", in: app)

        // The cards are the real settings.
        let coordinates = revealedInTrayRow(element(ID.demoSetting("coordinates"), in: app), in: app)
        let before = coordinates.value as? String
        tap(coordinates, description: "Board coordinates", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { (coordinates.value as? String) != before })
        tap(coordinates, description: "Board coordinates back", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { (coordinates.value as? String) == before })
        keepScreenshot("Demo game – Gameplay", in: app)

        tap(ID.demoClose, in: app, matching: .button)
        element(ID.screenSettings, in: app)
    }

    /// A locked theme's page opens the demo wearing it. It is only tried:
    /// the person's theme stays, Unlock leads back to the theme's page, and
    /// a theme they can use becomes theirs at once.
    func testALockedThemeIsTriedWithoutBecomingTheTheme() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(additionalLaunchArguments: [SurroundUITestContract.themeAccessLaunchArgument, "free"],
                            orientation: .portrait)
        openSettings(in: app)
        let frost = element(ID.themeOption("frostPine"), in: app, matching: .button)
        for _ in 0..<8 where !frost.isHittable {
            let window = app.windows.firstMatch
            let row = (frost.frame.midY - window.frame.minY) / window.frame.height
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: row))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: row)))
        }
        tap(frost, description: "Open Frost & Pine's page", in: app)
        element(ID.screenThemePage, in: app)
        tap(element(ID.themeTryDemo, in: app, matching: .button), description: "Try it in a demo game", in: app)

        element(ID.screenDemoGame, in: app)
        XCTAssertEqual(caption(in: app).label, "Trying Frost & Pine. Your theme stays Classic until you unlock it.")
        XCTAssertEqual(demoTheme("frostPine", in: app).value as? String, "Locked, Showing now")
        XCTAssertEqual(demoTheme("standard", in: app).value as? String, "Your theme")
        XCTAssertTrue(element(ID.demoUnlock, in: app, matching: .button).exists)
        keepScreenshot("Demo game – trying Frost & Pine", in: app)

        // A theme they can use becomes theirs at once, as in every picker.
        tap(revealedDemoTheme("rakedGarden", in: app), description: "Choose Raked Garden", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { self.caption(in: app).label == "Raked Garden is your theme." })
        XCTAssertFalse(app.buttons[ID.demoUnlock].exists)
        XCTAssertEqual(demoTheme("rakedGarden", in: app).value as? String, "Your theme, Showing now")

        // Another locked theme is tried over it, and Unlock opens its page.
        tap(revealedDemoTheme("feltMeadow", in: app), description: "Try Felt Meadow", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) {
            self.caption(in: app).label == "Trying Felt Meadow. Your theme stays Raked Garden until you unlock it."
        })
        keepScreenshot("Demo game – trying Felt Meadow", in: app)
        tap(ID.demoUnlock, in: app, matching: .button)
        // The page is pushed inside the demo. Frost & Pine's page, which
        // opened the demo, is still under it, so its own link is the one left.
        let pageBar = app.navigationBars["Felt Meadow"]
        XCTAssertTrue(pageBar.exists(within: 10), "Unlock opens the tried theme's page.")
        XCTAssertTrue(app.buttons["Buy only Felt Meadow · $2.99"].exists(within: 5))
        XCTAssertEqual(app.buttons.matching(identifier: ID.themeTryDemo).count, 1,
                       "Opened from the demo, the page does not lead back into it.")
        keepScreenshot("Demo game – the tried theme's page", in: app)
        tap(pageBar.buttons.firstMatch, description: "Back to the demo", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) {
            self.caption(in: app).label == "Trying Felt Meadow. Your theme stays Raked Garden until you unlock it."
        }, "Coming back, the demo still wears what was being tried.")

        tap(ID.demoClose, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 5) { !app.descendants(matching: .any)[ID.screenDemoGame].exists })
        tap(ID.themeSheetDone, in: app, matching: .button)
        let raked = element(ID.themeOption("rakedGarden"), in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 5) { raked.isSelected }, "Raked Garden is the theme; no locked theme was saved.")
    }

    /// On iPad in landscape the tray is a panel beside the board, where a
    /// game keeps its chat, with every theme at once and the ways to unlock
    /// the one being tried.
    func testTheDemoGamePutsItsPanelBesideTheBoardOnIPad() throws {
        try skipUnlessIPad()
        let app = launchApp(additionalLaunchArguments: [SurroundUITestContract.themeAccessLaunchArgument, "free"],
                            orientation: .landscapeLeft)
        selectMainNavigation(ID.navigationSettings, in: app)
        element(ID.screenSettings, in: app)
        tap(scrolledTo(element(ID.settingsTryDemo, in: app, matching: .button), in: app),
            description: "Try it out", in: app)
        element(ID.screenDemoGame, in: app)

        let board = element(ID.demoBoard, in: app)
        let panel = element(ID.demoTray, in: app)
        XCTAssertLessThanOrEqual(panel.frame.maxX, board.frame.minX + 1, "The panel sits beside the board.")
        XCTAssertGreaterThan(board.frame.width, 500, "The board uses the height of the window.")
        keepScreenshot("iPad – Demo game, Gameplay", in: app)

        tap(app.buttons["Theme"].firstMatch, description: "Show themes", in: app)
        let felt = demoTheme("feltMeadow", in: app)
        XCTAssertTrue(felt.isHittable, "Every theme is in the panel at once.")
        tap(felt, description: "Try Felt Meadow", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) {
            self.caption(in: app).label == "Trying Felt Meadow. Your theme stays Classic until you unlock it."
        })
        XCTAssertTrue(element(ID.themeBecomeSupporter, in: app, matching: .button).exists)
        XCTAssertTrue(element(ID.demoUnlock, in: app, matching: .button).exists)
        keepScreenshot("iPad – Demo game, trying Felt Meadow", in: app)
    }
}
