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

    /// The Duo's cover screen on its side (678 × 466 pt) puts the demo's
    /// panel beside the board: its themes are a grid that scrolls down, with
    /// Unlock below them, where the tray under the board has a row that
    /// scrolls sideways. So does the open screen held wide, for a journey that
    /// runs there. Call it once Home shows, as `skipOnTheDuosOpenScreen` waits
    /// for it.
    private func skipOnTheDuosCoverScreenOnItsSide(_ app: XCUIApplication) throws {
        let window = windowFrame(in: app)
        try XCTSkipIf(isDuo && window.width > window.height,
                      "The Duo held wide shows the demo's themes in a panel beside the board, not in the tray's row.")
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
        for _ in 0..<10 {
            if waitUntilHittable(element, timeout: 1) { break }
            app.swipeUp()
        }
        return element
    }

    /// Drags the screen until the element's middle is inside the window,
    /// clear of the bars and of Activity's bar. It reads frames and drags by
    /// coordinate: on the Duo's open screen a swipe on the app scrolls nothing.
    private func draggedIntoView(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        let window = app.windows.firstMatch
        for _ in 0..<12 {
            let frame = element.frame, bounds = window.frame
            if frame.midY >= bounds.minY + 120, frame.midY <= bounds.maxY - 110 { break }
            let isBelow = frame.midY > bounds.midY
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: isBelow ? 0.7 : 0.3))
                .press(forDuration: 0.05,
                       thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: isBelow ? 0.3 : 0.7)))
        }
        return element
    }

    private func demoTheme(_ theme: String, in app: XCUIApplication) -> XCUIElement {
        element(ID.demoTheme(theme), in: app, matching: .button)
    }

    private func caption(in app: XCUIApplication) -> XCUIElement {
        element(ID.demoCaption, in: app)
    }

    /// A clock left observing the game before Clear can still say it is
    /// running. Read the card twice while the same side is to move.
    private func assertClockTicks(_ identifier: String, in app: XCUIApplication,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let clock = element(identifier, in: app, file: file, line: line)
        var first: String?
        XCTAssertTrue(pollUntil(timeout: 5) {
            guard let value = clock.value as? String, value.contains("To move"), value.contains("running") else {
                return false
            }
            if let first { return value != first }
            first = value
            return false
        }, "Expected \(identifier) to show the turn and count down after Clear.", file: file, line: line)
    }

    /// A theme's tile in the tray, with its row dragged until it shows.
    private func revealedDemoTheme(_ theme: String, in app: XCUIApplication) -> XCUIElement {
        revealedInTrayRow(demoTheme(theme, in: app), in: app)
    }

    /// Drags a horizontal row in the tray or theme picker until the tile is inside the
    /// window, or inside the popover that holds the row. It reads frames:
    /// asking an element off the side of a row whether it can be tapped fails
    /// the test.
    private func revealedInTrayRow(_ element: XCUIElement, popover: XCUIElement? = nil,
                                   in app: XCUIApplication) -> XCUIElement {
        let area = popover ?? app.windows.firstMatch
        for _ in 0..<12 {
            let frame = element.frame, bounds = area.frame
            if frame.minX >= bounds.minX + 8, frame.maxX <= bounds.maxX - 8 { break }
            let row = (frame.midY - bounds.minY) / bounds.height
            let towardStart = frame.midX < bounds.midX
            area.coordinate(withNormalizedOffset: CGVector(dx: towardStart ? 0.3 : 0.7, dy: row))
                .press(forDuration: 0.05,
                       thenDragTo: area.coordinate(withNormalizedOffset: CGVector(dx: towardStart ? 0.7 : 0.3, dy: row)))
        }
        return element
    }

    /// Settings' Try it out opens the demo game on the gameplay settings. A
    /// stone waits for Submit, is played, taken back, and the board cleared;
    /// a setting's card changes the real setting.
    func testSettingsOpensTheDemoGameOnItsGameplaySettings() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(orientation: .portrait)
        try skipOnTheDuosOpenScreen(app)
        openSettings(in: app)
        tap(scrolledTo(element(ID.settingsTryDemo, in: app, matching: .button), in: app),
            description: "Try it out", in: app)
        element(ID.screenDemoGame, in: app)
        let gameplay = app.segmentedControls[ID.demoTabs].buttons["Gameplay"]
        XCTAssertTrue(gameplay.exists(within: 5), "The tray has its tabs.")
        XCTAssertTrue(gameplay.isSelected, "From Settings the tray opens on Gameplay.")
        // The note fits only in the full tray, which needs, inside the
        // bars, the board's width (the window's less 16 pt) and 300 pt
        // more (DemoGameLayout). A phone's bars take at most an iPhone
        // 17's 154 pt (DemoGameTests), so a window this tall has the full
        // tray. A shorter one, as an iPhone SE's or the Duo's cover
        // screen, may have the short tray, whose cards go without it.
        let window = windowFrame(in: app)
        if window.height - 154 >= min(window.width, 700) - 16 + 300 {
            XCTAssertTrue(app.staticTexts["These are your real settings. The demo plays as a live game."].exists(within: 5),
                          "The full tray has its note under the cards.")
        }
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
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String) == "move 0, black to play" }, "Clear empties the board.")
        XCTAssertTrue(pollUntil(timeout: 5) { !undo.isEnabled }, "An empty board has nothing to take back.")
        assertClockTicks("game.clock.black", in: app)

        // Turning Auto-submit on plays a stone that was waiting: Submit is
        // gone with the setting on, so nothing may be left stranded.
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        element(ID.demoSubmit, in: app, matching: .button)
        let autoSubmit = revealedInTrayRow(element(ID.demoSetting("autoSubmit"), in: app), in: app)
        tap(autoSubmit, description: "Auto-submit moves on", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String) == "move 1, white to play" },
                      "The waiting stone is played when Auto-submit is turned on.")
        XCTAssertTrue(pollUntil(timeout: 5) { !app.buttons[ID.demoSubmit].exists })
        assertClockTicks("game.clock.white", in: app)
        let black = element("game.clock.black", in: app)
        XCTAssertFalse((black.value as? String)?.contains("To move") == true)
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

    private enum LockedThemeSource {
        case settings, homeAppearance, homeAllThemes
    }

    private func openLockedThemeDemo(from source: LockedThemeSource, in app: XCUIApplication) {
        switch source {
        case .settings:
            openSettings(in: app)
        case .homeAppearance, .homeAllThemes:
            // Not only in the navigation bar: the closed Duo has it in its rail.
            tap(element(ID.homeAppearance, in: app, matching: .button), description: "Open Appearance", in: app)
            element(ID.homeDisplayMode, in: app, matching: .segmentedControl)
            XCTAssertTrue(app.popovers.firstMatch.exists, "Appearance opens as a popover.")
        }

        let tile = ID.themeOption("frostPine")
        if source == .homeAllThemes {
            tap(element(ID.themeAllThemes, in: app, matching: .button), description: "Open All themes", in: app)
            let themes = element(ID.screenAllThemes, in: app)
            element(ID.themeSheetDone, in: app, matching: .button)
            // The popover underneath has a tile with the same identifier.
            let frost = themes.descendants(matching: .button).matching(identifier: tile).firstMatch
            XCTAssertTrue(frost.exists(within: 10), "All themes lists Frost & Pine.")
            tap(draggedIntoView(frost, in: app), description: "Open Frost & Pine from All themes", in: app)
        } else {
            let frost = element(tile, in: app, matching: .button)
            let popover = source == .homeAppearance ? app.popovers.firstMatch : nil
            tap(revealedInTrayRow(frost, popover: popover, in: app), description: "Open Frost & Pine from the strip", in: app)
        }
        element(ID.screenThemePage, in: app)
        if source == .settings {
            XCTAssertFalse(app.buttons[ID.themeSheetDone].exists, "The strip uses the Settings stack.")
        } else if source == .homeAppearance {
            element(ID.themeSheetDone, in: app, matching: .button)
        }
        tap(scrolledTo(element(ID.themeTryDemo, in: app, matching: .button), in: app),
            description: "Try it in a demo game", in: app)
        element(ID.screenDemoGame, in: app)
    }

    /// What Home's Appearance opened stays while the app is away: the page
    /// that Unlock opened in the demo, the demo, the locked theme's page
    /// under it, and the popover. While the popover had its button's
    /// environment, the demo was back at its board after the return, on every
    /// system (`windowPopover`).
    func testWhatHomesAppearanceOpensStaysWhileTheAppIsAway() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it leaves the app through the Home Screen.")
        #else
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.themeAccessLaunchArgument, "free",
            SurroundUITestContract.sceneActivationLaunchArgument,
        ], orientation: .portrait)
        element(ID.screenHome, in: app)
        try skipOnTheDuosCoverScreenOnItsSide(app)
        openLockedThemeDemo(from: .homeAppearance, in: app)
        tap(ID.demoUnlock, in: app, matching: .button)
        let closeDemo = app.buttons[ID.demoClose]
        XCTAssertTrue(pollUntil(timeout: 10) { !closeDemo.exists }, "Unlock opens the theme's page in the demo.")

        try returnThroughHomeScreen(app, probe: sceneProbe(in: app), step: "Unlock's page over Home's Appearance", after: 3)
        XCTAssertFalse(closeDemo.exists, "The page that Unlock opened is still there.")
        keepScreenshot("Unlock's page over Home's Appearance after the app was away", in: app)
        // iOS 18 names Back after the demo.
        let back = visibleBack(NSPredicate(
            format: "identifier == %@ OR label == %@ OR label == %@", "BackButton", "Demo game", "Back"
        ), in: app, description: "the page's Back")
        guard let back else { return }
        tap(back, description: "Back to the demo", in: app)
        XCTAssertEqual(caption(in: app).label, "Trying Frost & Pine. Your theme stays Classic until you unlock it.")
        tap(ID.demoClose, in: app, matching: .button)
        tap(ID.themeSheetDone, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 5) { !app.buttons[ID.themeSheetDone].exists })
        element(ID.homeDisplayMode, in: app, matching: .segmentedControl)
        #endif
    }

    /// The strip used to add a sheet above Settings. A link back into
    /// the app from the demo then left a visible game that took no touches.
    func testGameTakesTouchesAfterLinkOverLockedThemeDemo() throws {
        try checkGameLinkOverDemo(from: .settings)
    }

    func testGameTakesTouchesAfterLinkOverHomeAppearanceDemo() throws {
        try checkGameLinkOverDemo(from: .homeAppearance)
    }

    func testGameTakesTouchesAfterLinkOverHomeAllThemesDemo() throws {
        try checkGameLinkOverDemo(from: .homeAllThemes)
    }

    private func checkGameLinkOverDemo(from source: LockedThemeSource) throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("These routes use the compact iPhone layout.")
        #else
        try skipUnlessCompactPhone()
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.themeAccessLaunchArgument, "free",
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
        ], orientation: .portrait)
        try skipOnTheDuosOpenScreen(app)
        try skipOnTheDuosCoverScreenOnItsSide(app)
        openLockedThemeDemo(from: source, in: app)

        let linked = SurroundUITestContract.liveBannerCorrespondenceGameIDs[0]
        // A link from another app also brings this window back on screen.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        XCUIDevice.shared.system.open(URL(string: "surround://home/\(linked)")!)

        // Foregrounding, closing the demo and pushing the game share one
        // deadline. A game behind a lingering cover cannot take a hold.
        let game = app.descendants(matching: .any).matching(identifier: ID.gameDetail(linked)).firstMatch
        let demo = app.descendants(matching: .any).matching(identifier: ID.screenDemoGame).firstMatch
        guard pollUntil(timeout: stateSettleTimeout, condition: {
            app.state == .runningForeground && game.exists && !demo.exists
        }) else {
            keepHierarchy(of: app, name: "link to \(ID.gameDetail(linked)) from \(source)")
            XCTFail("Expected game \(linked) in the foreground with the demo from \(source) dismissed.")
            return
        }

        // Exercise the actual toolbar by holding it at its coordinates.
        for opening in 1...2 {
            let popover = openGameControlPopover(in: app, retryMissedHold: false)
            XCTAssertFalse(pollUntil(timeout: 3) { !popover.exists },
                           "Opening \(opening) after \(source) must stay open until dismissed.")
            dismissPopover(in: app)
            XCTAssertTrue(pollUntil(timeout: 10) { !popover.exists })
        }
        let back = visibleBack(NSPredicate(
            format: "identifier == %@ OR (identifier != %@ AND (label == %@ OR label == %@))",
            "BackButton", ID.gameActiveGamesButton, "Active games", "Back"
        ), in: app, description: "Back from the linked game")
        back?.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        element(ID.screenHome, in: app)
        XCTAssertFalse(app.buttons[ID.demoClose].exists)
        #endif
    }

    /// A locked theme's page opens the demo wearing it. It is only tried:
    /// the person's theme stays, Unlock leads back to the theme's page, and
    /// a theme they can use becomes theirs at once.
    func testALockedThemeIsTriedWithoutBecomingTheTheme() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(additionalLaunchArguments: [SurroundUITestContract.themeAccessLaunchArgument, "free"],
                            orientation: .portrait)
        try skipOnTheDuosOpenScreen(app)
        try skipOnTheDuosCoverScreenOnItsSide(app)
        openLockedThemeDemo(from: .settings, in: app)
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
        // iOS 18 names Back after the demo. Where the toolbar is a rail (the
        // closed Duo), Back is on the rail and the page's bar keeps only its
        // title.
        let back = visibleBack(NSPredicate(
            format: "identifier == %@ OR label == %@ OR label == %@", "BackButton", "Demo game", "Back"
        ), in: app, description: "the page's Back")
        guard let back else { return }
        tap(back, description: "Back to the demo", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) {
            self.caption(in: app).label == "Trying Felt Meadow. Your theme stays Raked Garden until you unlock it."
        }, "Coming back, the demo still wears what was being tried.")

        tap(ID.demoClose, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 5) { !app.descendants(matching: .any)[ID.screenDemoGame].exists })
        guard let settings = visibleBack(NSPredicate(
            format: "identifier == %@ OR label == %@ OR label == %@", "BackButton", "Settings", "Back"
        ), in: app, description: "the theme page’s Back") else { return }
        tap(settings, description: "Back to Settings", in: app)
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

    /// Flowing Ink is free and keeps four looks behind one tile. While the
    /// demo wears it, the bar shows the game's own look button: each tap is
    /// the next look, saved as it is in a game, and another theme takes the
    /// button away. The demo is opened by its launch argument here.
    func testFlowingInksLookButtonGoesThroughItsLooks() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.themeAccessLaunchArgument, "free",
            SurroundUITestContract.demoGameLaunchArgument,
        ], orientation: .portrait)
        element(ID.screenDemoGame, in: app)
        XCTAssertEqual(caption(in: app).label, "Classic is your theme.", "The argument opens the demo on Theme.")
        XCTAssertFalse(app.buttons[ID.demoLook].exists, "Classic has no looks to go through.")

        tap(revealedDemoTheme("flowingInk", in: app), description: "Choose Flowing Ink", in: app)
        let look = element(ID.demoLook, in: app, matching: .button)
        XCTAssertEqual(look.value as? String, "Monochrome with background")
        XCTAssertEqual(caption(in: app).label, "Flowing Ink is your theme.")
        keepScreenshot("Demo game – Flowing Ink", in: app)

        for expected in ["Color with background", "Color without background",
                         "Monochrome without background", "Monochrome with background"] {
            tap(look, description: "Next look", in: app)
            XCTAssertTrue(pollUntil(timeout: 5) { look.value as? String == expected },
                          "The look button goes on to \(expected): \(String(describing: look.value))")
            XCTAssertEqual(demoTheme("flowingInk", in: app).value as? String, "Your theme, Showing now",
                           "Each look is saved: Flowing Ink stays the person's theme.")
        }
        tap(look, description: "Next look", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { look.value as? String == "Color with background" })
        keepScreenshot("Demo game – Flowing Ink in color", in: app)

        tap(revealedDemoTheme("standard", in: app), description: "Choose Classic", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { !app.buttons[ID.demoLook].exists },
                      "Another theme takes the look button away.")
        // From another theme the tile enters at the first look, as in the pickers.
        tap(revealedDemoTheme("flowingInk", in: app), description: "Choose Flowing Ink again", in: app)
        XCTAssertEqual(element(ID.demoLook, in: app, matching: .button).value as? String, "Monochrome with background")
    }

    /// A theme's page left open under About does not keep Settings from
    /// opening the demo, and still opens its own. On iPad, Settings is a
    /// sheet over that tab. On the Duo's open screen it is another tab and
    /// the page stays mounted in its own: there the journey runs in the pose
    /// the operator set (`TEST_RUNNER_SURROUND_DUO_POSE=open-wide`).
    func testSettingsOpensTheDemoWhileAThemesPageIsLeftOpenInAbout() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The journey reaches Settings and scrolls as iPad and the Duo do.")
        #else
        let onIPad = UIDevice.current.userInterfaceIdiom == .pad
        if !onIPad, ProcessInfo.processInfo.environment["SURROUND_DUO_POSE"] != DuoPose.openWide.rawValue {
            throw XCTSkip("Needs About beside Settings: an iPad, or a Duo set to open-wide (TEST_RUNNER_SURROUND_DUO_POSE).")
        }
        let app = launchApp(additionalLaunchArguments: [SurroundUITestContract.themeAccessLaunchArgument, "free"],
                            orientation: .landscapeLeft)
        selectMainNavigation(ID.navigationAbout, in: app)
        element(ID.screenAbout, in: app)
        tap(draggedIntoView(element(ID.aboutBecomeSupporter, in: app, matching: .button), in: app),
            description: "Become a Supporter", in: app)
        element(ID.screenSupporter, in: app)
        tap(draggedIntoView(element(ID.supporterAllThemes, in: app, matching: .button), in: app),
            description: "Open All themes", in: app)
        let felt = element(ID.screenAllThemes, in: app).descendants(matching: .button)
            .matching(identifier: ID.themeOption("feltMeadow")).firstMatch
        tap(draggedIntoView(felt, in: app), description: "Open Felt Meadow's page", in: app)
        element(ID.screenThemePage, in: app)

        selectMainNavigation(ID.navigationSettings, in: app)
        element(ID.screenSettings, in: app)
        tap(draggedIntoView(element(ID.settingsTryDemo, in: app, matching: .button), in: app),
            description: "Try it out", in: app)
        element(ID.screenDemoGame, in: app)
        XCTAssertTrue(app.staticTexts["These are your real settings. The demo plays as a live game."].exists(within: 5),
                      "It is Settings' demo: it opens on Gameplay.")
        tap(app.buttons["Theme"].firstMatch, description: "Show themes", in: app)
        XCTAssertEqual(caption(in: app).label, "Classic is your theme.",
                       "It wears their theme, not the theme of the page left open.")
        keepScreenshot("Demo game – from Settings, a theme's page open in About", in: app)
        tap(ID.demoClose, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 5) { !app.descendants(matching: .any)[ID.screenDemoGame].exists })
        element(ID.screenSettings, in: app)

        // Back on the page, its own demo opens, wearing its theme.
        if onIPad {
            tap(app.buttons["account.sheet.done"].firstMatch, description: "Close Settings", in: app)
        } else {
            // Settings was dragged to its Gameplay group, and on the Duo's
            // open screen the bar that holds the sidebar's button went with it.
            let window = app.windows.firstMatch
            for _ in 0..<4 {
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                    .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
            }
            selectMainNavigation(ID.navigationAbout, in: app)
        }
        element(ID.screenThemePage, in: app)
        tap(draggedIntoView(element(ID.themeTryDemo, in: app, matching: .button), in: app),
            description: "Try it in a demo game", in: app)
        element(ID.screenDemoGame, in: app)
        XCTAssertEqual(caption(in: app).label, "Trying Felt Meadow. Your theme stays Classic until you unlock it.")
        tap(ID.demoClose, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 5) { !app.descendants(matching: .any)[ID.screenDemoGame].exists })
        element(ID.screenThemePage, in: app)
        #endif
    }

    // MARK: The Duo

    /// The Duo's poses, by the names its other journeys take
    /// (`SURROUND_DUO_POSE`, TESTING.md).
    private enum DuoPose: String {
        case closedPortrait = "closed-portrait", closedLandscape = "closed-landscape"
        case bookWide = "book-wide", bookTall = "book-tall", openWide = "open-wide", openTall = "open-tall"

        var orientation: UIDeviceOrientation {
            switch self {
            case .closedLandscape, .bookWide, .openWide: .landscapeLeft
            case .closedPortrait, .bookTall, .openTall: .portrait
            }
        }

        /// The toolbar is a rail beside the content in these poses.
        var hasRail: Bool { self != .bookTall && self != .openTall }
    }

    /// Opt-in: the demo game in the pose the operator set on the Duo before
    /// the run (`TEST_RUNNER_SURROUND_DUO_POSE`). Where the toolbar is a
    /// rail, Undo and Clear sit in it. The cover screen keeps the board
    /// large over a short tray; the wide poses put the panel beside the
    /// board; Book keeps its fold free.
    func testTheDemoGameFitsTheDuosPose() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Duo's poses need its Simulator.")
        #else
        guard let requested = ProcessInfo.processInfo.environment["SURROUND_DUO_POSE"],
              let pose = DuoPose(rawValue: requested) else {
            throw XCTSkip("Set TEST_RUNNER_SURROUND_DUO_POSE to the pose set on the Duo.")
        }
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.themeAccessLaunchArgument, "free",
            SurroundUITestContract.demoGameLaunchArgument,
        ], orientation: pose.orientation)
        element(ID.screenDemoGame, in: app)
        let window = windowFrame(in: app)
        let board = element(ID.demoBoard, in: app)
        let tray = element(ID.demoTray, in: app)
        let undo = element(ID.demoUndo, in: app, matching: .button)
        let facts = XCTAttachment(string: "pose \(pose.rawValue)\nwindow \(window)\nboard \(board.frame)\ntray \(tray.frame)\nundo \(undo.frame)")
        facts.name = "Duo \(pose.rawValue) – demo game frames"
        facts.lifetime = .keepAlways
        add(facts)

        if pose.hasRail {
            XCTAssertGreaterThanOrEqual(undo.frame.minX, board.frame.maxX,
                                        "Undo sits in the rail, beside the board.")
            XCTAssertFalse(app.navigationBars.staticTexts["Demo game"].exists, "The rail leaves no room for a title.")
        } else {
            XCTAssertGreaterThanOrEqual(undo.frame.minY, board.frame.maxY, "Undo sits under the board.")
        }
        switch pose {
        case .closedPortrait:
            XCTAssertGreaterThanOrEqual(tray.frame.minY, board.frame.maxY, "The tray sits under the board.")
            XCTAssertLessThan(tray.frame.height, 190, "The cover screen is short, so the tray is too.")
            XCTAssertGreaterThan(board.frame.width, window.width - 120, "The board keeps the width beside the rail.")
        case .closedLandscape, .openWide:
            XCTAssertLessThanOrEqual(tray.frame.maxX, board.frame.minX + 1, "The panel sits beside the board.")
        case .bookWide:
            XCTAssertLessThanOrEqual(tray.frame.maxX, window.midX, "The panel stays on the leading screen.")
            XCTAssertGreaterThanOrEqual(board.frame.minX, window.midX, "The board stays on the trailing screen.")
        case .bookTall:
            XCTAssertLessThanOrEqual(board.frame.maxY, window.midY, "The board stays above the fold.")
            XCTAssertGreaterThanOrEqual(tray.frame.minY, window.midY, "The panel stays below the fold.")
        case .openTall:
            XCTAssertGreaterThanOrEqual(tray.frame.minY, board.frame.maxY, "The tray sits under the board.")
            XCTAssertGreaterThan(board.frame.width, 500, "The board takes what the height leaves it.")
        }
        keepScreenshot("Duo \(pose.rawValue) – demo game", in: app)

        // A locked theme can be tried and unlocked from every pose. In a
        // short panel its tile is further down the grid.
        let felt = demoTheme("feltMeadow", in: app)
        for _ in 0..<6 where felt.frame.maxY > min(tray.frame.maxY, window.maxY) - 4 {
            tray.swipeUp()
        }
        tap(revealedInTrayRow(felt, in: app), description: "Try Felt Meadow", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) {
            self.caption(in: app).label == "Trying Felt Meadow. Your theme stays Classic until you unlock it."
        })
        XCTAssertTrue(element(ID.demoUnlock, in: app, matching: .button).exists)
        keepScreenshot("Duo \(pose.rawValue) – demo game, trying Felt Meadow", in: app)
        #endif
    }

    /// Opt-in: the demo stays open, with its board and its tab, while the
    /// operator changes the Duo's pose under it
    /// (`TEST_RUNNER_SURROUND_DUO_POSES=<how many changes>`). The demo
    /// belongs to the window, not to the screen that opened it, which can be
    /// built anew as the Duo switches screens or turns. The run prints
    /// `DEMO_DUO waiting for pose change <n>` when it is ready for each.
    func testTheDemoGameStaysOpenWhileTheDuoChangesPose() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Duo's poses need its Simulator.")
        #else
        guard let changes = ProcessInfo.processInfo.environment["SURROUND_DUO_POSES"].flatMap(Int.init), changes > 0 else {
            throw XCTSkip("Set TEST_RUNNER_SURROUND_DUO_POSES to the number of pose changes the operator will make.")
        }
        // Through Settings, as a person opens it. It starts on the cover
        // screen, upright, where Settings opens from the account menu.
        let app = launchApp(additionalLaunchArguments: [SurroundUITestContract.themeAccessLaunchArgument, "free"],
                            orientation: .portrait)
        openSettings(in: app)
        tap(scrolledTo(element(ID.settingsTryDemo, in: app, matching: .button), in: app),
            description: "Try it out", in: app)
        element(ID.screenDemoGame, in: app)
        let board = element(ID.demoBoard, in: app)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tap(element(ID.demoSubmit, in: app, matching: .button), description: "Submit", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == "move 11, white to play" })
        tap(app.buttons["Theme"].firstMatch, description: "Show themes", in: app)
        XCTAssertEqual(caption(in: app).label, "Classic is your theme.")

        for change in 1...changes {
            let before = windowFrame(in: app).size
            print("DEMO_DUO waiting for pose change \(change), window \(before)")
            XCTAssertTrue(pollUntil(timeout: 180) { self.windowFrame(in: app).size != before },
                          "The operator changes the Duo's pose (change \(change)).")
            XCTAssertTrue(pollUntil(timeout: 20) {
                app.descendants(matching: .any)[ID.demoBoard].firstMatch.exists
            }, "The demo is still open after pose change \(change).")
            XCTAssertTrue(pollUntil(timeout: 10) {
                self.element(ID.demoBoard, in: app).value as? String == "move 11, white to play"
            }, "The board keeps its stones after pose change \(change).")
            XCTAssertEqual(caption(in: app).label, "Classic is your theme.", "The demo stays on its Theme tab.")
            keepScreenshot("Duo – demo game after pose change \(change)", in: app)
        }
        // Back still leaves the demo.
        let close = app.buttons[ID.demoClose].firstMatch
        tap(close, description: "Close the demo", in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !app.descendants(matching: .any)[ID.demoBoard].firstMatch.exists })
        #endif
    }
}
