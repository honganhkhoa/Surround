import XCTest
import UIKit

/// Native Duo overlap checks. Start the simulator in Open pose before running.
final class DuoSidebarUITests: SurroundJourneyUITestCase {
    private var expectsOpenSidebar: Bool {
        ProcessInfo.processInfo.environment["SURROUND_EXPECT_DUO_SIDEBAR"] == "1"
    }

    func testGroupsSelectContentAndOverlayKeepsGridGeometry() throws {
        #if targetEnvironment(macCatalyst)
        if expectsOpenSidebar {
            XCTFail("An explicitly requested Duo Open run requires an iOS 27 phone.")
            return
        }
        throw XCTSkip("This journey exercises the iPhone Duo sidebar.")
        #else
        guard #available(iOS 27.0, *), UIDevice.current.userInterfaceIdiom == .phone else {
            if expectsOpenSidebar {
                XCTFail("An explicitly requested Duo Open run requires an iOS 27 phone.")
                return
            }
            throw XCTSkip("The owned sidebar requires an iOS 27 phone.")
        }
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.publicGames.rawValue,
        ])
        element("navigation.container.duo", in: app)
        let toggle = app.buttons["Toggle sidebar"].firstMatch
        guard toggle.waitForExistence(timeout: 10) else {
            if expectsOpenSidebar {
                XCTFail("Expected the owned sidebar toggle on an explicitly requested Duo Open run.")
                return
            }
            throw XCTSkip("Run this journey with the Duo in Open pose.")
        }
        element(SurroundUITestContract.AccessibilityID.screenPublicGames, in: app)
        let game = element(
            SurroundUITestContract.AccessibilityID.publicGame(
                SurroundUITestContract.screenshotPublicGameID
            ), in: app, matching: .button
        )
        let closedFrame = game.frame
        tap(toggle, description: "Reveal the overlay sidebar", in: app)
        let settings = element(SurroundUITestContract.AccessibilityID.navigationSettings, in: app)
        let sidebarReady = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"), object: settings
        )
        XCTAssertEqual(waitWithFinalCheck(for: [sidebarReady], timeout: 10), .completed)
        let editButtons = app.buttons.matching(NSPredicate(
            format: "label IN %@", ["Edit", "Edit Sidebar", "Edit sidebar"]
        ))
        XCTAssertFalse(editButtons.allElementsBoundByIndex.contains(where: { $0.isHittable }),
                       "Sidebar destination order is owned by the app and must not offer Edit.")
        XCTAssertTrue(app.staticTexts["Surround"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["OGS"].firstMatch.exists)
        let openFrame = game.frame
        XCTAssertEqual(openFrame.minX, closedFrame.minX, accuracy: 1)
        XCTAssertEqual(openFrame.minY, closedFrame.minY, accuracy: 1)
        XCTAssertEqual(openFrame.width, closedFrame.width, accuracy: 1)
        XCTAssertEqual(openFrame.height, closedFrame.height, accuracy: 1)
        keepScreenshot("Duo grouped sidebar over stationary public grid", in: app)

        tap(settings, description: "Select the grouped Settings destination", in: app)
        element(SurroundUITestContract.AccessibilityID.screenSettings, in: app)
        let sidebarClosed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !settings.isHittable }, object: nil
        )
        XCTAssertEqual(waitWithFinalCheck(for: [sidebarClosed], timeout: 10), .completed,
                       "Selecting a destination must close the overlay sidebar.")
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationAbout, in: app)
        element(SurroundUITestContract.AccessibilityID.screenAbout, in: app)
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationBrowser, in: app)
        element(SurroundUITestContract.AccessibilityID.screenBrowser, in: app)
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationPublicGames, in: app)
        element(SurroundUITestContract.AccessibilityID.screenPublicGames, in: app)
        XCTAssertEqual(game.frame.width, closedFrame.width, accuracy: 1)
        #endif
    }

    /// Choosing the sidebar's Home while Home is selected makes UIKit pop
    /// Home's stack by itself. The game that pop closed must open again.
    func testHomeGameReopensAfterSidebarHomePopsIt() throws {
        #if targetEnvironment(macCatalyst)
        if expectsOpenSidebar {
            XCTFail("An explicitly requested Duo Open run requires an iOS 27 phone.")
            return
        }
        throw XCTSkip("This journey exercises the iPhone Duo sidebar.")
        #else
        guard #available(iOS 27.0, *), UIDevice.current.userInterfaceIdiom == .phone else {
            if expectsOpenSidebar {
                XCTFail("An explicitly requested Duo Open run requires an iOS 27 phone.")
                return
            }
            throw XCTSkip("The owned sidebar requires an iOS 27 phone.")
        }
        let app = launchApp(orientation: .portrait)
        element("navigation.container.duo", in: app)
        let gameID = SurroundUITestContract.fixtureGameID
        let card = SurroundUITestContract.AccessibilityID.homeGamePlayerInfo(gameID)
        let game = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameDetail(gameID)).firstMatch
        tap(card, in: app)
        XCTAssertTrue(game.exists(within: 10), "Home's fixture game must open from its card.")
        let toggle = app.buttons[SurroundUITestContract.AccessibilityID.gameSidebarToggle].firstMatch
        guard toggle.exists(within: expectsOpenSidebar ? 10 : 2) else {
            if expectsOpenSidebar {
                XCTFail("Expected the game's own sidebar toggle on an explicitly requested Duo Open run.")
                return
            }
            throw XCTSkip("Run this journey with the Duo in Open pose.")
        }

        tap(toggle, description: "Reveal the sidebar over the game", in: app)
        // Home is the selected destination: only a hittable entry is the
        // sidebar's own row.
        let homeEntries = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.navigationHome)
        var home: XCUIElement?
        let homeListed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            home = homeEntries.allElementsBoundByIndex.first(where: { $0.isHittable })
            return home != nil
        }, object: nil)
        XCTAssertEqual(waitWithFinalCheck(for: [homeListed], timeout: 10), .completed,
                       "The sidebar must list Home over the game.")
        guard let home else { return }
        tap(home, description: "Choose Home, the selected destination", in: app)

        let returnedHome = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !game.exists && !home.isHittable }, object: nil
        )
        XCTAssertEqual(waitWithFinalCheck(for: [returnedHome], timeout: 10), .completed,
                       "Choosing the selected Home must close the sidebar and the game.")
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)

        tap(card, in: app)
        XCTAssertTrue(game.exists(within: 10),
                      "The game must open again after the sidebar's Home returned to Home's first screen.")
        element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        keepScreenshot("Duo game reopened after the sidebar's Home", in: app)
        #endif
    }
}
