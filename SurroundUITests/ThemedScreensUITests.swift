//
//  ThemedScreensUITests.swift
//  SurroundUITests
//
//  Screens beyond Home and Settings that wear the theme on the whole app
//  (Public games and Game history), and the whole app turning dark under a
//  dark-only theme, including screens that do not wear themes yet.
//

import XCTest
import UIKit
import Vision

final class ThemedScreensUITests: SurroundJourneyUITestCase {
    private typealias ID = SurroundUITestContract.AccessibilityID

    /// A custom expanded title must not leave a second inline title visible,
    /// and its native inline replacement must survive collapse and expansion.
    func testThemedTitleCollapsesAndExpandsWithoutDuplicates() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This journey checks the compact iPhone navigation bar.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone)
        guard #available(iOS 26.0, *) else { throw XCTSkip("Custom large titles require iOS 26.") }
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument, "settings",
            SurroundUITestContract.themeLaunchArgument, "nightGarden",
        ], orientation: .portrait)
        element(ID.screenSettings, in: app)
        let bar = app.navigationBars["Settings"].firstMatch
        XCTAssertTrue(bar.exists(within: 10))
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.exists(within: 10))
        func waitForCondition(_ condition: @escaping () -> Bool) -> Bool {
            let expectation = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in condition() }, object: nil
            )
            return waitWithFinalCheck(for: [expectation], timeout: 5) == .completed
        }
        func assertSingleTitle(_ stage: String) throws {
            keepScreenshot("Themed title – \(stage)", in: app)
            // Native title labels are not consistently reported as hittable.
            // Count the words actually painted inside the navigation bar.
            let image = try XCTUnwrap(app.screenshot().image.cgImage)
            let window = app.windows.firstMatch.frame
            let frame = bar.frame.intersection(window)
            let scaleX = CGFloat(image.width) / window.width
            let scaleY = CGFloat(image.height) / window.height
            let pixels = CGRect(x: (frame.minX - window.minX) * scaleX,
                                y: (frame.minY - window.minY) * scaleY,
                                width: frame.width * scaleX, height: frame.height * scaleY).integral
            let titleImage = try XCTUnwrap(image.cropping(to: pixels))
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: titleImage, options: [:]).perform([request])
            let titles = (request.results ?? []).filter {
                $0.topCandidates(1).first?.string.caseInsensitiveCompare("Settings") == .orderedSame
            }
            XCTAssertEqual(titles.count, 1, "\(stage): exactly one rendered navigation title")
        }

        XCTAssertGreaterThanOrEqual(bar.frame.height, 80)
        let expandedHeight = bar.frame.height
        try assertSingleTitle("expanded")
        for _ in 0..<3 {
            scroll.swipeUp()
            if bar.frame.height <= 60 { break }
        }
        XCTAssertTrue(waitForCondition { bar.frame.height <= 60 })
        try assertSingleTitle("collapsed")
        for _ in 0..<6 {
            scroll.swipeDown()
            if bar.frame.height >= expandedHeight - 2 { break }
        }
        XCTAssertTrue(waitForCondition { bar.frame.height >= expandedHeight - 2 })
        try assertSingleTitle("expanded again")
        #endif
    }

    /// Public games and Game history wear the theme on the whole app: its
    /// scene behind the list and each game on a card, as on Home. In Light
    /// Mode, Nebula & Pearl's midnight scene shows the theme is there, and
    /// Classic keeps its plain light pages; the captures are for review.
    func testPublicGamesAndHistoryWearTheTheme() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Covered on iPhone and iPad; Mac shares the iPad layout.")
        #else
        let device = XCUIDevice.shared
        let original = device.appearance
        addTeardownBlock { device.appearance = original }
        device.appearance = .light

        for theme in ["rakedGarden", "nebulaPearl", "standard"] {
            let app = launchApp(additionalLaunchArguments: [
                SurroundUITestContract.homeFinishedOnlyLaunchArgument,
                SurroundUITestContract.themeLaunchArgument, theme,
            ], orientation: .portrait)
            element(ID.screenHome, in: app)
            if UIDevice.current.userInterfaceIdiom == .pad { restoreFullSizeWindow(in: app) }

            let viewAll = elementAfterScrolling(ID.homeHistoryViewAll, in: app, matching: .button)
            tap(viewAll, description: "Open the full game history", in: app)
            element(ID.screenGameHistory, in: app)
            element(ID.homeHistoryGame(SurroundUITestContract.homeFinishedOnlyHistoryGameID), in: app)
            keepScreenshot("Game history – \(theme)", in: app)
            assertPage(element(ID.screenGameHistory, in: app, matching: .scrollView), wears: theme)

            selectMainNavigation(ID.navigationPublicGames, in: app)
            element(ID.screenPublicGames, in: app)
            let game = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "publicGames.game.")).firstMatch
            XCTAssertTrue(game.exists(within: 10), "\(theme): Public games lists the fixture game")
            keepScreenshot("Public games – \(theme)", in: app)
            assertPage(element(ID.screenPublicGames, in: app, matching: .scrollView), wears: theme)
            app.terminate()
        }
        #endif
    }

    /// Game history, whose title is the scene's, pushed from a scrolled Home.
    /// Where the bars are vertical, on the closed Duo, a custom large title
    /// beside a collapsed bar never settled: the app hung in the push's
    /// layout, so every step after the tap would time out here. There the
    /// system draws the title (`SurroundTheme.drawsSceneLargeTitle`). Other
    /// phones run the same journey with the scene's own title, from iOS 26.
    func testGameHistoryOpensFromAScrolledHomeAndGoesBack() throws {
        let app = try launchSceneTitleJourney()
        // Home's history link is below its games, so reaching it scrolls
        // Home, and its bar collapses.
        let newGame = element(ID.homeNewGame, in: app, matching: .button)
        let control = ownProfileControl(in: app)
        let viewAll = elementAfterScrolling(ID.homeHistoryViewAll, in: app, matching: .button)
        scrollIntoTappableArea(viewAll, in: app)
        collapseBarOfScrolledScreen(in: app)
        if control != .sidebarToggle {
            // The open Duo's Home fits the link without scrolling this far.
            XCTAssertFalse(newGame.isHittable, "Home must be scrolled past its top for its bar to collapse.")
        }
        tap(viewAll, description: "Open the full game history from a scrolled Home", in: app)
        let history = element(ID.screenGameHistory, in: app)
        element(ID.homeHistoryGame(SurroundUITestContract.screenshotHistoryGameIDs[0]), in: app)
        keepScreenshot("Scene title – game history pushed from a scrolled Home", in: app)
        goBack(from: history, to: ID.screenHome, in: app)
    }

    /// See all games in the own Profile, where the hang was first seen, and
    /// then Back to Home from a scrolled Profile, which hung the same way:
    /// Home's title is the scene's too.
    func testGameHistoryOpensFromAScrolledProfileAndGoesBack() throws {
        let app = try launchSceneTitleJourney()
        // Phones push the own Profile from the avatar menu. The open Duo
        // reaches it from the sidebar (`DuoProfileSidebarUITests`), and only
        // there does this journey skip: on any other phone a missing avatar
        // menu is a fault, which a skip would hide.
        switch ownProfileControl(in: app) {
        case .sidebarToggle?:
            throw XCTSkip("This journey pushes the own Profile from the avatar menu; the open Duo lists Profile in its sidebar.")
        case .avatarMenu?:
            break
        case nil:
            return XCTFail("Home must show the avatar menu, or the sidebar's toggle on the open Duo.")
        }
        tap(app.buttons[ID.accountMenu].firstMatch, description: "Open the account menu", in: app)
        tap(requiredMenuButton(ID.accountMenuProfile, title: "Profile", in: app),
            description: "Open the own Profile", in: app)
        let header = element(ID.profileLoaded, in: app)
        let profile = element(ID.screenPlayerProfile, in: app, matching: .scrollView)
        let seeAll = elementAfterScrolling(ID.profileAllHistory, in: app, within: profile, matching: .button)
        collapseBarOfScrolledScreen(in: app)
        XCTAssertFalse(header.isHittable, "Profile must be scrolled past its top for its bar to collapse.")
        tap(seeAll, description: "See all games from a scrolled Profile", in: app)
        let history = element(ID.screenProfileGameHistory, in: app)
        keepScreenshot("Scene title – game history pushed from a scrolled Profile", in: app)
        goBack(from: history, to: ID.screenPlayerProfile, in: app)

        // Back shows Profile's bar again; collapse it before returning to
        // Home.
        collapseBarOfScrolledScreen(in: app)
        goBack(from: profile, to: ID.screenHome, in: app)
        keepScreenshot("Scene title – Home after Back from a scrolled Profile", in: app)
    }

    /// Home with the profile fixtures and a theme that shows scene art, on
    /// a phone with iOS 26 or later.
    private func launchSceneTitleJourney() throws -> XCUIApplication {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac's title bars don't collapse.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone,
                      "The hang needs a phone's collapsing bars; the Duo's vertical bars showed it.")
        // Earlier systems give these screens an inline title only
        // (`ThemeSceneNavigationTitle`), and name Back after the screen
        // it returns to.
        guard #available(iOS 26.0, *) else { throw XCTSkip("Scene large titles require iOS 26.") }
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument, "home",
            SurroundUITestContract.profileContentLaunchArgument,
            SurroundUITestContract.themeLaunchArgument, "rakedGarden",
        ], orientation: .portrait)
        element(ID.screenHome, in: app)
        return app
        #endif
    }

    /// The control in Home's bar that leads to the own Profile.
    private enum OwnProfileControl {
        /// The avatar menu: every phone but the open Duo.
        case avatarMenu
        /// The sidebar's toggle: the open Duo, whose sidebar lists Profile.
        case sidebarToggle
    }

    /// Looks for the avatar menu and the sidebar's toggle together and
    /// answers as soon as either can be tapped, so neither layout sits out
    /// a timeout for the control it lacks. `nil` when neither shows.
    private func ownProfileControl(in app: XCUIApplication) -> OwnProfileControl? {
        let account = app.buttons[ID.accountMenu].firstMatch
        var control: OwnProfileControl?
        _ = pollUntil(timeout: 10) {
            if nativeSidebarToggle(in: app) != nil {
                control = .sidebarToggle
            } else if account.exists, account.isHittable {
                control = .avatarMenu
            }
            return control != nil
        }
        return control
    }

    /// Leaves a scrolled screen where it is with its bar collapsed: pulls
    /// the content down a little and pushes it back up, slowly and holding
    /// before lifting. A fling that reaches the content's end bounces back,
    /// which shows the bar again, and a push from a shown bar never hung.
    private func collapseBarOfScrolledScreen(in app: XCUIApplication) {
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.6))
        upper.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.2)
        lower.press(forDuration: 0.05, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    /// Taps the visible Back and waits for the screen under it. The Duo can
    /// keep an unusable copy in its navigation bar while the usable Back is
    /// in the vertical bar, so the first hittable one is the screen's.
    private func goBack(from screen: XCUIElement, to destinationID: String, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) {
        let candidates = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "BackButton", "Back"
        ))
        var back: XCUIElement?
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            back = candidates.allElementsBoundByIndex.first(where: { $0.isHittable })
            return back != nil
        }, object: nil)
        XCTAssertEqual(waitWithFinalCheck(for: [visible], timeout: 10), .completed,
                       "A pushed screen must keep a usable Back.", file: file, line: line)
        guard let back else { return }
        tap(back, description: "Back to \(destinationID)", in: app, file: file, line: line)
        element(destinationID, in: app, file: file, line: line)
        let left = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: screen)
        XCTAssertEqual(waitWithFinalCheck(for: [left], timeout: 10), .completed,
                       "Back must leave the pushed screen.", file: file, line: line)
    }

    #if DEBUG
    func testSakuraStreamWholeAppScreensShowCanopies() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Covered on iPhone and iPad; Mac shares the iPad layout.")
        #else
        let device = XCUIDevice.shared
        let original = device.appearance
        addTeardownBlock { device.appearance = original }
        device.appearance = .light

        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.homeFinishedOnlyLaunchArgument,
            SurroundUITestContract.themeLaunchArgument, "sakuraStream",
        ], orientation: .portrait)
        element(ID.screenHome, in: app)
        if UIDevice.current.userInterfaceIdiom == .pad { restoreFullSizeWindow(in: app) }
        keepScreenshot("Home – sakuraStream", in: app)

        let viewAll = elementAfterScrolling(ID.homeHistoryViewAll, in: app, matching: .button)
        tap(viewAll, description: "Open the full game history", in: app)
        element(ID.screenGameHistory, in: app)
        element(ID.homeHistoryGame(SurroundUITestContract.homeFinishedOnlyHistoryGameID), in: app)
        keepScreenshot("Game history – sakuraStream", in: app)

        selectMainNavigation(ID.navigationPublicGames, in: app)
        element(ID.screenPublicGames, in: app)
        let game = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "publicGames.game.")).firstMatch
        XCTAssertTrue(game.exists(within: 10), "sakuraStream: Public games lists the fixture game")
        keepScreenshot("Public games – sakuraStream", in: app)
        app.terminate()

        let settingsApp = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument, "settings",
            SurroundUITestContract.themeLaunchArgument, "sakuraStream",
        ], orientation: .portrait)
        element(ID.screenSettings, in: settingsApp)
        keepScreenshot("Settings – sakuraStream", in: settingsApp)
        settingsApp.terminate()
        #endif
    }
    #endif

    /// A dark-only theme on the whole app turns every screen dark, here
    /// Messages, which does not wear themes yet. With Games only, Messages
    /// keeps the system's Light Mode.
    func testDarkOnlyThemeDarkensTheWholeApp() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac follows the same window appearance; this checks the Simulator.")
        #else
        let device = XCUIDevice.shared
        let original = device.appearance
        addTeardownBlock { device.appearance = original }
        device.appearance = .light

        for (scope, arguments, expectsDark) in [
            ("Whole app", [String](), true),
            ("Games only", [SurroundUITestContract.themeGamesOnlyLaunchArgument], false),
        ] {
            let app = launchApp(additionalLaunchArguments: arguments + [
                SurroundUITestContract.themeLaunchArgument, "nebulaPearl",
            ], orientation: .portrait)
            element(ID.screenHome, in: app)
            if UIDevice.current.userInterfaceIdiom == .pad { restoreFullSizeWindow(in: app) }
            selectMainNavigation(ID.navigationMessages, in: app)
            let messages = element(ID.screenMessages, in: app)
            Thread.sleep(forTimeInterval: 1)
            keepScreenshot("Messages – Nebula & Pearl, \(scope)", in: app)
            guard let brightness = meanBrightness(of: messages) else {
                XCTFail("\(scope): Messages could be measured")
                return
            }
            if expectsDark {
                XCTAssertLessThan(brightness, 0.35, "\(scope): Messages turns dark with Nebula & Pearl (\(brightness))")
            } else {
                XCTAssertGreaterThan(brightness, 0.6, "\(scope): Messages keeps Light Mode (\(brightness))")
            }
            app.terminate()
        }
        #endif
    }

    /// In Light Mode, Nebula & Pearl's page is its midnight scene and
    /// Classic's is plain and light. (Raked Garden's light sand is left to
    /// the captures.)
    private func assertPage(_ page: XCUIElement, wears theme: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard theme != "rakedGarden" else { return }
        guard let brightness = meanBrightness(of: page) else {
            XCTFail("\(theme): the page could be measured", file: file, line: line)
            return
        }
        if theme == "nebulaPearl" {
            XCTAssertLessThan(brightness, 0.35, "Nebula & Pearl's scene fills the page (\(brightness))", file: file, line: line)
        } else {
            XCTAssertGreaterThan(brightness, 0.6, "Classic keeps the plain light page (\(brightness))", file: file, line: line)
        }
    }

    /// The mean luminance of the middle of an element's rendering, from 0
    /// (black) to 1 (white), ignoring its edges.
    private func meanBrightness(of element: XCUIElement) -> Double? {
        guard let image = element.screenshot().image.cgImage,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let size = 64
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: size, height: size,
                                          bitsPerComponent: 8, bytesPerRow: size * 4,
                                          space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                            | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn else { return nil }
        var sum = 0.0
        var count = 0
        for y in 10..<54 {
            for x in 6..<58 {
                let index = (y * size + x) * 4
                sum += (0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1])
                        + 0.0722 * Double(pixels[index + 2])) / 255
                count += 1
            }
        }
        return sum / Double(count)
    }
}
