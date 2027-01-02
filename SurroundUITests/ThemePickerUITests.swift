//
//  ThemePickerUITests.swift
//  SurroundUITests
//
//  The theme pickers in Settings, a game's Options sheet and Home's
//  Appearance popover on the compact iPhone layout, plus the popover's tile
//  geometry on iPad.
//

import XCTest
import UIKit

final class ThemePickerUITests: SurroundJourneyUITestCase {
    private typealias ID = SurroundUITestContract.AccessibilityID

    private func skipUnlessCompactPhone() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Settings opens from the sidebar on Mac.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone,
                      "Settings opens from the avatar menu on the compact iPhone layout.")
        #endif
    }

    private func openSettings(in app: XCUIApplication) {
        tap(ID.accountMenu, in: app, matching: .button)
        tap(requiredMenuButton(ID.accountMenuSettings, title: "Settings", in: app),
            description: "Open Settings", in: app)
        element(ID.screenSettings, in: app)
    }

    private func themeOption(_ theme: String, in app: XCUIApplication) -> XCUIElement {
        revealed(elementAfterScrolling(ID.themeOption(theme), in: app, matching: .button), in: app)
    }

    private func scopeControl(in app: XCUIApplication) -> XCUIElement {
        revealed(elementAfterScrolling(ID.themeScope, in: app, matching: .segmentedControl), in: app)
    }

    /// Scrolls until the element can be tapped. Settings lays out all its
    /// groups at once, so on a small phone they exist below the fold. It
    /// swipes down only toward an element above the view, so it never
    /// dismisses the sheet. A theme's tile can also sit off the side of its
    /// row, which scrolls sideways: the row is dragged toward the tile.
    private func revealed(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        let window = app.windows.firstMatch
        for _ in 0..<14 {
            let bounds = window.frame
            let frame = element.frame
            // On iOS 18, asking for an offscreen tile's activation point
            // can fail the test before the row has a chance to scroll.
            if bounds.contains(CGPoint(x: frame.midX, y: frame.midY)), element.isHittable { break }
            if frame.maxY > bounds.maxY - 40 {
                app.swipeUp()
            } else if frame.minY < bounds.minY + 100 {
                app.swipeDown()
            } else {
                let row = (frame.midY - bounds.minY) / bounds.height
                let isAhead = frame.midX > bounds.midX
                let start = window.coordinate(withNormalizedOffset: CGVector(dx: isAhead ? 0.7 : 0.3, dy: row))
                let end = window.coordinate(withNormalizedOffset: CGVector(dx: isAhead ? 0.3 : 0.7, dy: row))
                start.press(forDuration: 0.05, thenDragTo: end)
            }
        }
        return element
    }

    private func assertSelected(_ option: XCUIElement, _ selected: Bool,
                                file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isSelected == %@", NSNumber(value: selected)), object: option
        )
        XCTAssertEqual(waitWithFinalCheck(for: [expectation], timeout: 5), .completed,
                       "\(option.identifier) should\(selected ? "" : " not") be selected", file: file, line: line)
    }

    /// The themes a Debug build offers: the ones that ship, then the
    /// unreleased ones. A row puts the locked ones last.
    private let debugThemes = ["standard", "surroundStudio", "rakedGarden", "nebulaPearl", "flowingInk", "frostPine", "feltMeadow", "christmasKeepsakes", "nightGarden", "paperBlossoms", "sakuraStream", "whittledWoodland", "reefLight", "koiPond", "goldenCrumb"]

    /// Every tile's preview keeps its full size in the row, whatever height
    /// the picker's host can give: a host shorter than its options scrolls
    /// them rather than squeezing some tiles more than others. The expected
    /// side comes from the tiles' pitch (6 pt spacing, 4 pt padding each
    /// side), so a squeeze that hits every tile equally fails too.
    private func assertPreviewTilesKeepTheirColumnWidth(in host: XCUIElement, context: String,
                                                        file: StaticString = #filePath, line: UInt = #line) {
        let previews = debugThemes.map {
            host.descendants(matching: .any).matching(identifier: ID.themePreview($0)).firstMatch
        }
        for (theme, preview) in zip(debugThemes, previews) {
            XCTAssertTrue(preview.exists(within: 10), "\(context): \(theme)'s preview is listed",
                          file: file, line: line)
        }
        let frames = previews.map(\.frame)
        let evidence = XCTAttachment(string: zip(debugThemes, frames).map { "\($0): \($1)" }.joined(separator: "\n"))
        evidence.name = "Theme preview frames – \(context)"
        evidence.lifetime = .keepAlways
        add(evidence)
        guard frames.count > 1, abs(frames[1].minY - frames[0].minY) < 1 else {
            XCTFail("\(context): the first two previews should share a row", file: file, line: line)
            return
        }
        let expected = frames[1].midX - frames[0].midX - 6 - 8
        XCTAssertGreaterThanOrEqual(expected, 44, "\(context): tiles stay usable", file: file, line: line)
        for (theme, frame) in zip(debugThemes, frames) {
            XCTAssertEqual(frame.width, frame.height, accuracy: 1, "\(context): \(theme)'s preview is square",
                           file: file, line: line)
            XCTAssertEqual(frame.width, expected, accuracy: 1,
                           "\(context): \(theme)'s preview fills its tile", file: file, line: line)
        }
    }

    // MARK: Themes that are sold

    /// Starts the offline run with paid themes sold, in one of the states
    /// `--surround-ui-theme-access` names.
    private func launchSelling(_ access: String, _ more: [String] = []) -> XCUIApplication {
        launchApp(additionalLaunchArguments: [SurroundUITestContract.themeAccessLaunchArgument, access] + more,
                  orientation: .portrait)
    }

    private func lockedOption(_ theme: String, in app: XCUIApplication) -> XCUIElement {
        element(ID.themeOption(theme), in: app, matching: .button)
    }

    private func goBack(in app: XCUIApplication) {
        // The system's Back: identified on recent systems, labelled on older ones.
        let back = app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "BackButton", "Back"
        )).firstMatch
        tap(back.exists ? back : app.navigationBars.buttons.firstMatch, description: "Go back", in: app)
    }

    /// A locked theme comes after the ones the person can use, carries a
    /// lock, and opens its own page instead of being applied.
    func testALockedThemeOpensItsPageFromTheRow() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("free")
        openSettings(in: app)
        assertSelected(themeOption("standard", in: app), true)

        let frost = lockedOption("frostPine", in: app)
        XCTAssertEqual(frost.value as? String, "Locked")
        XCTAssertGreaterThan(frost.frame.minX, lockedOption("goldenCrumb", in: app).frame.minX,
                             "Locked themes come after every theme the person can use.")
        tap(revealed(frost, in: app), description: "Open Frost & Pine's page", in: app)
        element(ID.screenThemePage, in: app)
        XCTAssertTrue(app.staticTexts["A frosted board on fresh snow, with pine branches and icy stones."].exists(within: 5))
        XCTAssertEqual(element(ID.themeBuy, in: app, matching: .button).label, "Buy only Frost & Pine · $2.99")
        XCTAssertTrue(app.staticTexts["From $0.49 a month"].exists, "The Supporter offer names the lowest tier.")
        XCTAssertTrue(element(ID.themeBecomeSupporter, in: app, matching: .button).exists)
        XCTAssertTrue(app.staticTexts["One-time purchase. It stays yours without a subscription."].exists)
        keepScreenshot("A locked theme's page – Frost & Pine", in: app)

        // Supporter opens on the Settings stack above the theme page.
        tap(ID.themeBecomeSupporter, in: app, matching: .button)
        element(ID.screenSupporter, in: app)
        XCTAssertFalse(app.buttons[ID.supporterAllThemes].exists,
                       "Reached from a theme, Support Surround does not point back to the themes.")
        goBack(in: app)
        element(ID.screenThemePage, in: app)

        goBack(in: app)
        assertSelected(themeOption("standard", in: app), true)
        keepScreenshot("Settings – the row with locked themes", in: app)
    }

    /// When the App Store could not be reached, a theme's page names no
    /// price: the buy button waits, and the page says why and offers to try
    /// again.
    func testAThemesPageSaysWhenPricesCouldNotBeLoaded() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("free", [SurroundUITestContract.storeUnreachableLaunchArgument])
        openSettings(in: app)

        let frost = lockedOption("frostPine", in: app)
        XCTAssertEqual(frost.value as? String, "Locked")
        tap(revealed(frost, in: app), description: "Open Frost & Pine's page", in: app)
        element(ID.screenThemePage, in: app)
        let buy = element(ID.themeBuy, in: app, matching: .button)
        XCTAssertEqual(buy.label, "Buy only Frost & Pine")
        XCTAssertFalse(buy.isEnabled, "Nothing can be bought before its price is known.")
        XCTAssertTrue(app.staticTexts["Prices could not be loaded from the App Store."].exists(within: 5))
        XCTAssertTrue(app.buttons["Try again"].exists)
        XCTAssertFalse(app.staticTexts["From $0.49 a month"].exists, "The Supporter offer names no price either.")
        XCTAssertTrue(element(ID.themeBecomeSupporter, in: app, matching: .button).exists)
        keepScreenshot("A locked theme's page – prices not loaded", in: app)
    }

    /// All themes: the person's themes, the offer, then the ones for sale with
    /// their price. Opening it ends the count of new themes on its link.
    func testAllThemesListsYourThemesThenTheOnesForSale() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("free", [SurroundUITestContract.newThemesLaunchArgument])
        openSettings(in: app)
        let link = revealed(element(ID.themeAllThemes, in: app, matching: .button), in: app)
        XCTAssertTrue(link.label.contains("4 new"), "An install already in use counts the four new themes: \(link.label)")
        keepScreenshot("Settings – four new themes", in: app)
        tap(link, description: "Open All themes", in: app)
        element(ID.screenAllThemes, in: app)
        XCTAssertTrue(app.staticTexts["Your themes"].exists(within: 5))
        XCTAssertTrue(app.staticTexts["More themes"].exists)
        XCTAssertTrue(app.staticTexts["Every theme with Supporter"].exists)

        let felt = lockedOption("feltMeadow", in: app)
        XCTAssertEqual(felt.value as? String, "Locked, $2.99")
        XCTAssertGreaterThan(felt.frame.minY, app.staticTexts["More themes"].frame.minY)
        XCTAssertLessThan(lockedOption("flowingInk", in: app).frame.minY, app.staticTexts["More themes"].frame.minY,
                          "Flowing Ink is free, so it is one of the person's themes.")
        keepScreenshot("All themes – not a Supporter", in: app)

        tap(revealed(felt, in: app), description: "Open Felt Meadow's page", in: app)
        element(ID.screenThemePage, in: app)
        XCTAssertEqual(element(ID.themeBuy, in: app, matching: .button).label, "Buy only Felt Meadow · $2.99")
        goBack(in: app)
        element(ID.screenAllThemes, in: app)
        goBack(in: app)
        element(ID.screenSettings, in: app)
        let seen = revealed(element(ID.themeAllThemes, in: app, matching: .button), in: app)
        XCTAssertFalse(seen.label.contains("new"), "Opening All themes ends the count: \(seen.label)")
    }

    /// A Supporter has every theme: no lock, no offer, nothing for sale.
    func testASupporterHasEveryTheme() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("supporter")
        openSettings(in: app)
        let frost = themeOption("frostPine", in: app)
        XCTAssertNotEqual(frost.value as? String, "Locked")
        tap(frost, description: "Choose Frost & Pine", in: app)
        assertSelected(frost, true)

        tap(revealed(element(ID.themeAllThemes, in: app, matching: .button), in: app),
            description: "Open All themes", in: app)
        element(ID.screenAllThemes, in: app)
        XCTAssertTrue(app.staticTexts["All themes come with your Supporter tier. Thank you!"].exists(within: 5))
        XCTAssertFalse(app.staticTexts["More themes"].exists)
        XCTAssertFalse(app.buttons[ID.themeBecomeSupporter].exists)
        keepScreenshot("All themes – Supporter", in: app)
    }

    /// A theme bought once is one of the person's themes, marked Purchased;
    /// the others stay for sale.
    func testABoughtThemeIsOneOfYourThemes() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("owns:feltMeadow")
        openSettings(in: app)
        let felt = lockedOption("feltMeadow", in: app)
        XCTAssertNotEqual(felt.value as? String, "Locked")
        XCTAssertLessThan(felt.frame.minX, lockedOption("frostPine", in: app).frame.minX)

        tap(revealed(element(ID.themeAllThemes, in: app, matching: .button), in: app),
            description: "Open All themes", in: app)
        element(ID.screenAllThemes, in: app)
        XCTAssertEqual(lockedOption("feltMeadow", in: app).value as? String, "Purchased")
        XCTAssertEqual(lockedOption("frostPine", in: app).value as? String, "Locked, $2.99")
        XCTAssertLessThan(lockedOption("feltMeadow", in: app).frame.minY, app.staticTexts["More themes"].frame.minY)
        keepScreenshot("All themes – bought Felt Meadow", in: app)
    }

    /// The page of a theme the person can use says how they have it. Bought,
    /// it is theirs. With a Supporter tier only, it comes with the tier: it
    /// locks again when the tier ends, so no screen calls it theirs. An
    /// offline run buys nothing, so `--surround-ui-theme-page` opens the page.
    func testAThemesPageSaysWhetherItWasBoughtOrComesWithATier() throws {
        try skipUnlessCompactPhone()
        let page = [SurroundUITestContract.themePageLaunchArgument, "feltMeadow"]
        func shows(_ label: String, in app: XCUIApplication) -> Bool {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch.exists
        }

        var app = launchSelling("owns:feltMeadow", page)
        element(ID.screenThemePage, in: app)
        XCTAssertEqual(element(ID.themeHolding, in: app).label, "Felt Meadow is yours")
        XCTAssertTrue(shows("Purchased", in: app))
        XCTAssertTrue(shows("Every other theme with Supporter", in: app))
        XCTAssertFalse(app.buttons[ID.themeBuy].exists)
        keepScreenshot("A theme's page – bought", in: app)
        app.terminate()

        app = launchSelling("supporter", page)
        element(ID.screenThemePage, in: app)
        XCTAssertEqual(element(ID.themeHolding, in: app).label, "Felt Meadow comes with your Supporter tier")
        XCTAssertFalse(shows("Purchased", in: app))
        XCTAssertFalse(shows("Every other theme with Supporter", in: app))
        XCTAssertFalse(app.buttons[ID.themeBuy].exists)
        keepScreenshot("A theme's page – with a Supporter tier", in: app)

        // The demo the page opens wears the theme and offers it as their own.
        tap(element(ID.themeTryDemo, in: app, matching: .button), description: "Try it in a demo game", in: app)
        element(ID.screenDemoGame, in: app)
        XCTAssertEqual(element(ID.demoCaption, in: app).label,
                       "Felt Meadow is yours to use. Tap it to make it your theme in place of Classic.")
        keepScreenshot("Demo game – a theme that comes with a tier", in: app)
    }

    /// After a tier ended while one of its themes was in use: Home says why
    /// once, and the picker keeps a line while the theme stays locked.
    func testHomeSaysOnceWhyAThemeLockedAgain() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("lapsed:frostPine")
        element(ID.themeLapseCard, in: app)
        XCTAssertTrue(app.staticTexts["Your Supporter tier ended"].exists)
        XCTAssertTrue(app.staticTexts["Frost & Pine is locked again, so Surround is back on Classic."].exists)
        keepScreenshot("Home – a Supporter tier ended", in: app)

        openHomeAppearance(in: app)
        XCTAssertTrue(app.staticTexts["Frost & Pine needs a Supporter tier again."].exists(within: 5))
        XCTAssertTrue(app.buttons["See tiers"].exists)
        assertSelected(element(ID.themeOption("standard"), in: app, matching: .button), true)
        keepScreenshot("Home – Appearance after a tier ended", in: app)
        dismissPopover(in: app)

        tap(app.buttons["Dismiss"].firstMatch, description: "Dismiss the card", in: app)
        let card = app.descendants(matching: .any).matching(identifier: ID.themeLapseCard).firstMatch
        XCTAssertTrue(pollUntil(timeout: 5) { !card.exists }, "The card goes once it is dismissed.")
        openHomeAppearance(in: app)
        XCTAssertTrue(app.staticTexts["Frost & Pine needs a Supporter tier again."].exists(within: 5),
                      "The picker keeps its line while the theme stays locked.")
    }

    /// The window holds which of Home's sheets is open (`HomeSheets`). Home's
    /// card opens the tiers. With nothing saved, the star opens Preferred
    /// Settings on the form for a new setting.
    func testHomesCardAndStarOpenTheirSheets() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This checks the iPhone and iPad layouts.")
        #else
        let app = launchSelling("lapsed:frostPine")
        element(ID.themeLapseCard, in: app)
        tap(app.buttons["See Supporter tiers"].firstMatch, description: "See the Supporter tiers", in: app)
        let tiers = element(ID.screenSupporter, in: app)
        // The Duo has it outside the bar.
        visibleBack(NSPredicate(format: "label == %@", "Close"), in: app, description: "Close over the tiers")?.tap()
        XCTAssertTrue(pollUntil(timeout: 5) { !tiers.exists }, "Close closes the tiers.")

        tap(ID.homePreferredSettings, in: app)
        tap(requiredMenuButton(ID.homePreferredSettingsAdd, title: "Add a preferred setting…", in: app),
            description: "Add a first preferred setting", in: app)
        XCTAssertTrue(app.navigationBars["New preferred setting"].firstMatch.exists(within: 10),
                      "Preferred Settings opens on the form for a new setting.")
        #endif
    }

    /// Where purchases are turned off, nothing is offered for sale: no tiers
    /// on Home's card or the picker's line, no offer and no price in All
    /// themes, no buy button on a theme's page. Restore Purchases stays,
    /// because restoring is not a purchase.
    func testWherePurchasesAreNotAllowedOnlyRestoreIsOffered() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("lapsed:frostPine", [SurroundUITestContract.purchasesNotAllowedLaunchArgument])
        element(ID.themeLapseCard, in: app)
        XCTAssertTrue(app.staticTexts["Your Supporter tier ended"].exists)
        XCTAssertTrue(app.buttons["Dismiss"].exists)
        XCTAssertFalse(app.buttons["See Supporter tiers"].exists, "The card offers no tiers that cannot be bought.")

        openHomeAppearance(in: app)
        XCTAssertTrue(app.staticTexts["Frost & Pine needs a Supporter tier again."].exists(within: 5))
        XCTAssertFalse(app.buttons["See tiers"].exists, "Nor does the picker's line.")

        tap(element(ID.themeAllThemes, in: app, matching: .button), description: "Open All themes", in: app)
        // The sheet covers the popover, whose row holds the same themes:
        // every lookup stays inside All themes.
        let allThemes = element(ID.screenAllThemes, in: app)
        XCTAssertTrue(app.staticTexts["More themes"].exists(within: 5))
        XCTAssertFalse(app.staticTexts["Every theme with Supporter"].exists)
        XCTAssertFalse(app.buttons[ID.themeBecomeSupporter].exists)
        let felt = allThemes.descendants(matching: .button).matching(identifier: ID.themeOption("feltMeadow")).firstMatch
        XCTAssertEqual(felt.value as? String, "Locked", "A theme that cannot be bought shows no price.")
        XCTAssertTrue(revealed(element(ID.themeRestore, in: app, matching: .button), in: app).isHittable,
                      "Restore Purchases stays in All themes.")
        keepScreenshot("All themes – purchases not allowed", in: app)

        tap(revealed(felt, in: app), description: "Open Felt Meadow's page", in: app)
        element(ID.screenThemePage, in: app)
        // Too long for a query by label: match its distinctive parts.
        let note = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@ AND label ENDSWITH %@",
            "Purchases are not allowed on this device, so Felt Meadow cannot be bought here.",
            "You can still try it in a demo game.", "restore your purchases."
        )).firstMatch
        XCTAssertTrue(note.exists(within: 5))
        XCTAssertFalse(app.buttons[ID.themeBuy].exists)
        XCTAssertFalse(app.buttons[ID.themeBecomeSupporter].exists)
        XCTAssertTrue(app.buttons[ID.themeTryDemo].exists, "The demo game stays where nothing can be bought.")
        XCTAssertTrue(revealed(element(ID.themeRestore, in: app, matching: .button), in: app).isHittable,
                      "Restore Purchases stays on a locked theme's page.")
        keepScreenshot("A locked theme's page – purchases not allowed", in: app)
    }

    /// Home has no stack under its popover, so All themes opens as a sheet.
    func testHomeOpensAllThemesAsASheet() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("free")
        openHomeAppearance(in: app)
        tap(element(ID.themeAllThemes, in: app, matching: .button), description: "Open All themes", in: app)
        element(ID.screenAllThemes, in: app)
        XCTAssertTrue(app.staticTexts["More themes"].exists(within: 5))
        keepScreenshot("All themes – from Home", in: app)
        tap(ID.themeSheetDone, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 5) { !app.staticTexts["More themes"].exists })
    }

    /// On iPad, where Settings is a sheet, the row's tiles are larger, All
    /// themes is pushed inside the sheet four across, and a locked theme's
    /// page is pushed after it.
    func testSettingsAndAllThemesOnIPad() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This checks the iPad layout.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "This checks the iPad layout.")
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.themeAccessLaunchArgument, "free", SurroundUITestContract.newThemesLaunchArgument,
        ], orientation: .landscapeLeft)
        tap(ID.navigationSettings, in: app)
        element(ID.screenSettings, in: app)
        assertPreviewTilesKeepTheirColumnWidth(in: app, context: "iPad Settings")
        let preview = app.descendants(matching: .any).matching(identifier: ID.themePreview("standard")).firstMatch
        XCTAssertEqual(preview.frame.width, 76, accuracy: 1, "Tiles are 84 pt on iPad, with 4 pt around the preview.")
        keepScreenshot("iPad Settings – the row of themes", in: app)

        tap(revealed(element(ID.themeAllThemes, in: app, matching: .button), in: app),
            description: "Open All themes", in: app)
        element(ID.screenAllThemes, in: app)
        // A free user's themes in a Debug build: the fourth ends the first row.
        let first = lockedOption("standard", in: app).frame
        XCTAssertEqual(lockedOption("nebulaPearl", in: app).frame.minY, first.minY, accuracy: 1,
                       "All themes is four across in Settings' sheet on iPad.")
        XCTAssertGreaterThan(lockedOption("nightGarden", in: app).frame.minY, first.maxY - 1)
        keepScreenshot("iPad – All themes", in: app)

        tap(revealed(lockedOption("christmasKeepsakes", in: app), in: app),
            description: "Open Christmas Keepsakes' page", in: app)
        element(ID.screenThemePage, in: app)
        XCTAssertEqual(element(ID.themeBuy, in: app, matching: .button).label,
                       "Buy only Christmas Keepsakes · $2.99")
        keepScreenshot("iPad – a locked theme's page", in: app)
        #endif
    }

    /// A theme with a scene draws its own large title in the room the
    /// system's takes, so Settings stays where it is as such a theme comes
    /// and goes, at a large text size too. Nothing pulls the page down here,
    /// which would put it right: Surround Studio's tile is in view at both
    /// sizes, so nothing has to be scrolled to reach it.
    func testSettingsKeepsItsPlaceAsAThemeComesAndGoes() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This checks the navigation bar of an iPhone and an iPad.")
        #else
        guard #available(iOS 26.0, *) else { throw XCTSkip("A theme's own large title requires iOS 26.") }
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        var moved = [String]()
        for size in [UIContentSizeCategory.large, .accessibilityMedium] {
            let app = launchApp(additionalLaunchArguments: [
                SurroundUITestContract.themeAccessLaunchArgument, "free",
                "-UIPreferredContentSizeCategoryName", size.rawValue,
            ], orientation: isPad ? .landscapeLeft : .portrait)
            if isPad {
                tap(ID.navigationSettings, in: app)
                element(ID.screenSettings, in: app)
            } else {
                openSettings(in: app)
            }
            // Not themeOption, which may scroll to the tile: once a page is
            // scrolled, it stays where it is with any title.
            let classic = element(ID.themeOption("standard"), in: app, matching: .button)
            let bar = app.navigationBars["Settings"].firstMatch
            XCTAssertTrue(bar.exists(within: 5))
            /// The top of the tiles and the bar's height, once both have stood
            /// still for a second.
            func place() -> [CGFloat] {
                var last = [classic.frame.minY, bar.frame.height], since = Date.now
                XCTAssertTrue(pollUntil(timeout: 10) {
                    let look = [classic.frame.minY, bar.frame.height]
                    if look != last { (last, since) = (look, .now) }
                    return since.timeIntervalSinceNow <= -1
                }, "Settings should stand still.")
                return last
            }
            let places = [place()] + ["surroundStudio", "standard"].map { theme in
                let option = themeOption(theme, in: app)
                tap(option, description: "Choose \(theme)", in: app)
                assertSelected(option, true)
                defer { keepScreenshot("Settings' place – \(size.rawValue), \(theme)", in: app) }
                return place()
            }
            let stays = places.allSatisfy { now in zip(now, places[0]).allSatisfy { abs($0 - $1) < 1 } }
            if !stays { moved.append("\(size.rawValue): \(places)") }
        }
        XCTAssertEqual(moved, [], "The tiles' top and the bar's height in Classic, Surround Studio and Classic again")
        #endif
    }

    /// The bar's More button, where it folds trailing items away:
    /// OverflowBarButtonItem on iPadOS 26, TopOverflowBarButtonItem on
    /// iPadOS 27, labelled More everywhere.
    private func moreButton(in app: XCUIApplication) -> XCUIElement {
        app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier ENDSWITH 'OverflowBarButtonItem' OR label == 'More'"
        )).firstMatch
    }

    /// Opens Home's Appearance popover from its bar button and returns it.
    @discardableResult
    private func openHomeAppearance(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        element(ID.screenHome, in: app, file: file, line: line)
        let appearance = app.navigationBars.buttons.matching(identifier: ID.homeAppearance).firstMatch
        XCTAssertTrue(appearance.exists(within: 10), "The bar shows Appearance", file: file, line: line)
        XCTAssertFalse(moreButton(in: app).exists, "The bar has no More menu", file: file, line: line)
        // iPadOS 27 stops reporting the button as one while its popover is
        // open, so measure it first.
        let button = appearance.frame
        tap(appearance, description: "Open Appearance", in: app, file: file, line: line)
        element(ID.homeDisplayMode, in: app, matching: .segmentedControl, file: file, line: line)
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.exists, "Appearance opens as a popover", file: file, line: line)
        assertAppearancePopover(popover.frame, hangsFrom: button, file: file, line: line)
        return popover
    }

    /// The popover hangs from the button: across from it, starting at it or
    /// just below it, never below the large title. iOS 26 and later grow it
    /// from the button, over it and a little above (iPadOS 27), without an
    /// arrow; earlier systems point an arrow at it. A fold into More, which
    /// would open it at the top left, is caught by `openHomeAppearance`'s bar
    /// checks: on a compact phone the popover spans the button from there too.
    private func assertAppearancePopover(_ popover: CGRect, hangsFrom button: CGRect,
                                         file: StaticString = #filePath, line: UInt = #line) {
        let placement = XCTAttachment(string: "Button: \(button)\nPopover: \(popover)")
        placement.name = "Appearance popover placement"
        placement.lifetime = .keepAlways
        add(placement)
        XCTAssertTrue(popover.minX <= button.midX && button.midX <= popover.maxX,
                      "The popover sits across from Appearance", file: file, line: line)
        XCTAssertTrue(((button.minY - 20)...(button.maxY + 12)).contains(popover.minY),
                      "The popover hangs from Appearance (top \(popover.minY), button \(button))",
                      file: file, line: line)
    }

    /// Closes Appearance, visits the fixture game and comes Back, then opens
    /// Appearance again: leaving Home must not change where it opens from.
    @discardableResult
    private func reopenHomeAppearanceAfterAGame(in app: XCUIApplication,
                                                file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        dismissPopover(in: app, file: file, line: line)
        let game = element(ID.homeGame(SurroundUITestContract.fixtureGameID), in: app, matching: .button,
                           file: file, line: line)
        tap(game, description: "Open the fixture game", in: app, file: file, line: line)
        element(ID.gameBoard, in: app, file: file, line: line)
        // The system's Back: identified on recent systems, labelled on older ones.
        let back = app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "BackButton", "Back"
        )).firstMatch
        tap(back.exists ? back : app.navigationBars.buttons.firstMatch,
            description: "Return to Home", in: app, file: file, line: line)
        return openHomeAppearance(in: app, file: file, line: line)
    }

    func testSettingsChoosesTheThemeAndWhereItApplies() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(orientation: .portrait)
        openSettings(in: app)

        let classic = themeOption("standard", in: app)
        assertSelected(classic, true)
        XCTAssertFalse(scopeControl(in: app).isEnabled,
                       "Classic looks the same everywhere, so where it applies waits for another theme.")
        // A run that names no theme access is free: the paid themes are locked.
        for paid in ["frostPine", "feltMeadow", "christmasKeepsakes"] {
            XCTAssertEqual(lockedOption(paid, in: app).value as? String, "Locked", "\(paid) is sold.")
        }
        let ink = lockedOption("flowingInk", in: app)
        XCTAssertTrue(ink.exists, "Flowing Ink has one picker tile for its four modes.")
        XCTAssertNotEqual(ink.value as? String, "Locked", "Flowing Ink is free.")
        #if DEBUG
        XCTAssertTrue(themeOption("nightGarden", in: app).exists, "Debug builds offer the unreleased themes.")
        XCTAssertTrue(themeOption("paperBlossoms", in: app).exists, "Debug builds offer Paper Blossoms.")
        XCTAssertTrue(themeOption("sakuraStream", in: app).exists, "Debug builds offer Sakura Stream.")
        XCTAssertTrue(themeOption("whittledWoodland", in: app).exists, "Debug builds offer Whittled Woodland.")
        XCTAssertTrue(themeOption("reefLight", in: app).exists, "Debug builds offer Reef Light.")
        XCTAssertTrue(themeOption("koiPond", in: app).exists, "Debug builds offer Koi Pond.")
        XCTAssertTrue(themeOption("goldenCrumb", in: app).exists, "Debug builds offer Golden Crumb.")
        #endif

        // Settings has one picker; its screen identifier spans several elements.
        assertPreviewTilesKeepTheirColumnWidth(in: app, context: "Settings")

        let garden = themeOption("rakedGarden", in: app)
        tap(garden, description: "Choose Raked Garden", in: app)
        assertSelected(garden, true)
        assertSelected(classic, false)

        let scope = scopeControl(in: app)
        XCTAssertTrue(scope.isEnabled)
        XCTAssertTrue(scope.buttons["Whole app"].isSelected, "Whole app is the default.")
        XCTAssertTrue(app.staticTexts["Screens that support themes use it. Not every screen does yet."].exists)
        keepScreenshot("Settings – Raked Garden on the whole app", in: app)

        tap(scope.buttons["Games only"], description: "Keep the theme to games", in: app)
        XCTAssertTrue(scope.buttons["Games only"].isSelected)
        XCTAssertTrue(app.staticTexts["Only games use it. Other screens stay Classic."].exists(within: 5))
        keepScreenshot("Settings – Raked Garden in games only", in: app)

        let nebula = themeOption("nebulaPearl", in: app)
        tap(nebula, description: "Choose Nebula & Pearl", in: app)
        assertSelected(nebula, true)
        XCTAssertEqual(nebula.value as? String, "Always dark")
        XCTAssertTrue(app.staticTexts["Nebula & Pearl is always dark, even in Light Mode."].exists(within: 5))
        // On the whole app it turns every screen dark, and says so.
        tap(scopeControl(in: app).buttons["Whole app"], description: "Use the theme on the whole app", in: app)
        XCTAssertTrue(app.staticTexts["Nebula & Pearl is always dark, so the whole app is too."].exists(within: 5))
    }

    func testGameOptionsOffersTheThemes() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(orientation: .portrait)
        let gameID = SurroundUITestContract.fixtureGameID
        tap(ID.homeGamePlayerInfo(gameID), in: app)
        element(ID.gameBoard, in: app)
        tap(ID.gameOptions, in: app)
        element(ID.screenGameOptions, in: app)

        let studio = element(ID.themeOption("surroundStudio"), in: app, matching: .button)
        tap(studio, description: "Choose Surround Studio for games", in: app)
        assertSelected(studio, true)
        assertPreviewTilesKeepTheirColumnWidth(in: app, context: "Game Options")
        XCTAssertFalse(app.segmentedControls[ID.themeScope].exists,
                       "Where the theme applies stays a Settings choice.")
        keepScreenshot("Game Options – Surround Studio chosen", in: app)
        #if DEBUG
        let woodland = themeOption("whittledWoodland", in: app)
        tap(woodland, description: "Choose Whittled Woodland for this game", in: app)
        assertSelected(woodland, true)

        let reef = themeOption("reefLight", in: app)
        tap(reef, description: "Choose Reef Light for this game", in: app)
        assertSelected(reef, true)
        assertSelected(woodland, false)

        let pond = themeOption("koiPond", in: app)
        tap(pond, description: "Choose Koi Pond for this game", in: app)
        assertSelected(pond, true)
        assertSelected(reef, false)

        let crumb = themeOption("goldenCrumb", in: app)
        tap(crumb, description: "Choose Golden Crumb for this game", in: app)
        assertSelected(crumb, true)
        assertSelected(pond, false)
        #endif
    }

    func testFlowingInkToolbarCyclesAndRetainsTheSelectedVariant() throws {
        try skipUnlessCompactPhone()
        let originalOrientation = XCUIDevice.shared.orientation
        defer { XCUIDevice.shared.orientation = originalOrientation }
        let app = launchApp(orientation: .portrait)
        let gameID = SurroundUITestContract.fixtureGameID
        tap(ID.homeGamePlayerInfo(gameID), in: app)
        let board = element(ID.gameBoard, in: app)
        let position = try XCTUnwrap(board.value as? String)
        let cycleID = "game.flowingInkCycle"
        XCTAssertFalse(app.buttons[cycleID].exists,
                       "Classic does not show the Flowing Ink control or its toolbar group")
        tap(ID.gameOptions, in: app, matching: .button)
        element(ID.screenGameOptions, in: app)
        tap(themeOption("flowingInk", in: app), description: "Choose Flowing Ink", in: app)
        tap(app.buttons["Done"].firstMatch, description: "Close game settings", in: app)
        let cycle = element(cycleID, in: app, matching: .button)
        let options = element(ID.gameOptions, in: app, matching: .button)
        XCTAssertEqual(cycle.value as? String, "Monochrome with background")
        XCTAssertLessThan(cycle.frame.maxX, options.frame.minX,
                          "Flowing Ink precedes the existing trailing toolbar controls")
        keepScreenshot("Flowing Ink – Monochrome with background", in: app)

        let recordsTransitions = ProcessInfo.processInfo.environment["SURROUND_FLOWING_INK_TRANSITION_RECORDING"] == "1"
        if recordsTransitions {
            FileHandle.standardOutput.write(Data("[RecordStart] flowing-ink-cycle\n".utf8))
            Thread.sleep(forTimeInterval: 2)
        }
        let modes = ["Color with background", "Color without background", "Monochrome without background",
                     "Monochrome with background", "Color with background", "Color without background",
                     "Monochrome without background"]
        for (index, mode) in modes.enumerated() {
            tap(cycleID, in: app, matching: .button)
            let selected = pollUntil(timeout: 5) { app.buttons[cycleID].value as? String == mode }
            if !selected {
                keepScreenshot("Flowing Ink – unexpected mode after tap \(index + 1)", in: app)
                let hierarchy = XCTAttachment(string: app.debugDescription)
                hierarchy.name = "Flowing Ink – unexpected mode hierarchy"
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
                print("Flowing Ink actual value: \(String(describing: app.buttons[cycleID].value))")
            }
            XCTAssertTrue(selected,
                          "Tap \(index + 1) selects \(mode)")
            XCTAssertEqual(board.value as? String, position, "Changing theme keeps the game position")
            if index < 3 { keepScreenshot("Flowing Ink – \(mode)", in: app) }
            if recordsTransitions && index == 3 {
                FileHandle.standardOutput.write(Data("[RecordStop] flowing-ink-cycle\n".utf8))
                Thread.sleep(forTimeInterval: 1)
            }
        }

        tap(ID.gameOptions, in: app, matching: .button)
        element(ID.screenGameOptions, in: app)
        let family = themeOption("flowingInk", in: app)
        assertSelected(family, true)
        XCTAssertFalse(app.buttons[ID.themeOption("flowingInkJade")].exists)
        XCTAssertFalse(app.buttons[ID.themeOption("flowingInkJadePlain")].exists)
        XCTAssertFalse(app.buttons[ID.themeOption("flowingInkPlain")].exists)
        tap(family, description: "Keep the selected Flowing Ink mode", in: app)
        tap(app.buttons["Done"].firstMatch, description: "Close game settings", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) {
            app.buttons[cycleID].value as? String == "Monochrome without background"
        }, "Selecting the family tile preserves its current mode")

        func assertHeaderFits(_ panel: String) {
            let themeButton = element(cycleID, in: app, matching: .button)
            XCTAssertTrue(waitUntilHittable(themeButton, timeout: 10), "\(panel): the theme control is reachable")
            XCTAssertTrue(waitUntilHittable(element(ID.gameOptions, in: app, matching: .button), timeout: 10))
            XCTAssertFalse(moreButton(in: app).exists, "\(panel): compact game controls stay visible")
            for color in ["black", "white"] {
                let clock = app.buttons["game.clock.\(color)"].firstMatch
                if clock.exists {
                    XCTAssertFalse(clock.frame.intersects(themeButton.frame),
                                   "\(panel): the clock must fit before the new theme group")
                }
            }
        }
        openGameChat(in: app)
        dismissSoftwareKeyboardIfNeeded(in: app)
        assertHeaderFits("Chat")
        setGameAnalyzing(true, in: app)
        assertHeaderFits("Analyze")
        setGameAnalyzing(false, in: app)

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(pollUntil(timeout: 10) { app.frame.width > app.frame.height })
        XCTAssertTrue(waitUntilHittable(element(cycleID, in: app, matching: .button), timeout: 10))
        XCTAssertEqual(app.buttons[cycleID].value as? String, "Monochrome without background")
        XCTAssertEqual(board.value as? String, position)
        tap(cycleID, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 5) {
            app.buttons[cycleID].value as? String == "Monochrome with background"
        })
        keepScreenshot("Flowing Ink – landscape, monochrome with background", in: app)

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(pollUntil(timeout: 10) { app.frame.height > app.frame.width })
        let back = app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "BackButton", "Back"
        )).firstMatch
        tap(back.exists ? back : app.navigationBars.buttons.firstMatch,
            description: "Return to Home", in: app)
        element(ID.screenHome, in: app)
        tap(ID.homeGamePlayerInfo(gameID), in: app)
        XCTAssertEqual(element(cycleID, in: app, matching: .button).value as? String,
                       "Monochrome with background", "A new Game Detail view restores the selected mode")
        XCTAssertEqual(element(ID.gameBoard, in: app).value as? String, position)

        tap(ID.gameOptions, in: app, matching: .button)
        element(ID.screenGameOptions, in: app)
        tap(themeOption("standard", in: app), description: "Switch back to Classic", in: app)
        tap(app.buttons["Done"].firstMatch, description: "Close game settings", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { !app.buttons[cycleID].exists },
                      "Switching away removes the Flowing Ink control and its toolbar group")
        keepScreenshot("Classic – no Flowing Ink toolbar group", in: app)
        tap(ID.gameOptions, in: app, matching: .button)
        element(ID.screenGameOptions, in: app)
        tap(themeOption("flowingInk", in: app), description: "Restore Flowing Ink", in: app)
        tap(app.buttons["Done"].firstMatch, description: "Close game settings", in: app)
        let restoredCycle = element(cycleID, in: app, matching: .button)
        XCTAssertEqual(restoredCycle.value as? String, "Monochrome with background")
        XCTAssertLessThan(restoredCycle.frame.maxX, app.buttons[ID.gameOptions].frame.minX)
        XCTAssertEqual(element(ID.gameBoard, in: app).value as? String, position)
    }

    /// Plain modes keep the theme on the whole app; only the landscape is
    /// removed. Capture the real routes and their player names/cards in both
    /// appearances. Review the native captures for the card surface itself,
    /// which accessibility does not describe; theme units guard its scene semantics.
    func testFlowingInkPlainModesKeepTheWholeAppTheme() throws {
        try skipUnlessCompactPhone()
        for appearance in ["light", "dark"] {
            for (theme, mode) in [
                ("flowingInkPlain", "Monochrome without background"),
                ("flowingInkJadePlain", "Color without background"),
            ] {
                let context = "Flowing Ink – \(theme), \(appearance)"
                let app = launchApp(additionalLaunchArguments: [
                    SurroundUITestContract.homeFinishedOnlyLaunchArgument,
                    SurroundUITestContract.themeLaunchArgument, theme,
                    SurroundUITestContract.appearanceLaunchArgument, appearance,
                ], orientation: .portrait)
                let historyID = ID.homeHistoryGame(SurroundUITestContract.homeFinishedOnlyHistoryGameID)
                let home = element(ID.screenHome, in: app, matching: .scrollView)
                let homeRow = elementAfterScrolling(historyID, in: app, within: home)
                XCTAssertTrue(homeRow.isHittable, "\(context): Home shows the finished-game card")
                keepScreenshot("\(context) – Home", in: app)

                let viewAll = elementAfterScrolling(ID.homeHistoryViewAll, in: app, within: home, matching: .button)
                tap(viewAll, description: "Open the full game history", in: app)
                let history = element(ID.screenGameHistory, in: app, matching: .scrollView)
                let historyRow = elementAfterScrolling(historyID, in: app, within: history)
                XCTAssertTrue(historyRow.isHittable, "\(context): History shows the same finished game")
                keepScreenshot("\(context) – History", in: app)
                let back = app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch
                tap(back.exists ? back : app.navigationBars.buttons.firstMatch,
                    description: "Return from History to Home", in: app)
                element(ID.screenHome, in: app, matching: .scrollView)

                selectMainNavigation(ID.navigationPublicGames, in: app)
                element(ID.screenPublicGames, in: app, matching: .scrollView)
                let publicGame = app.buttons.matching(NSPredicate(
                    format: "identifier BEGINSWITH %@", "publicGames.game."
                )).firstMatch
                XCTAssertTrue(publicGame.exists(within: 10), "\(context): Public games lists the fixture")
                XCTAssertTrue(waitUntilHittable(publicGame, timeout: 10))
                keepScreenshot("\(context) – Public games", in: app)

                selectMainNavigation(ID.navigationHome, in: app)
                element(ID.screenHome, in: app, matching: .scrollView)
                openSettings(in: app)
                keepScreenshot("\(context) – Settings panels", in: app)
                let family = themeOption("flowingInk", in: app)
                assertSelected(family, true)
                let scope = scopeControl(in: app)
                XCTAssertTrue(scope.isEnabled, "\(context): a plain mode still supports theme scope")
                XCTAssertTrue(scope.buttons["Whole app"].isSelected, "\(context): the theme still applies to the whole app")
                keepScreenshot("\(context) – Settings selection", in: app)

                tap(themeOption("flowingInk", in: app), description: "Keep the selected plain mode", in: app)
                tap(app.navigationBars["Settings"].buttons["Done"].firstMatch,
                    description: "Close Settings", in: app)
                selectMainNavigation(ID.navigationPublicGames, in: app)
                element(ID.screenPublicGames, in: app, matching: .scrollView)
                tap(publicGame, description: "Open a public game with the retained plain mode", in: app)
                element(ID.gameBoard, in: app)
                XCTAssertEqual(element("game.flowingInkCycle", in: app, matching: .button).value as? String,
                               mode, "\(context): visiting app screens and the family picker preserves the exact mode")
                app.terminate()
            }
        }
    }

    func testHomeAppearanceChoosesLayoutAndTheme() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(orientation: .portrait)
        let board = element(ID.homeGame(SurroundUITestContract.fixtureGameID), in: app, matching: .button)
        XCTAssertEqual(board.frame.width, 120, accuracy: 1, "Compact rows are the phone default.")

        let popover = openHomeAppearance(in: app)
        let mode = element(ID.homeDisplayMode, in: app, matching: .segmentedControl)
        tap(mode.buttons["Large"], description: "Show Large games", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { board.frame.width >= 266 },
                      "Large tiles keep Home's boards at 266 pt or more.")

        assertPreviewTilesKeepTheirColumnWidth(in: popover, context: "iPhone portrait popover")
        let studio = element(ID.themeOption("surroundStudio"), in: app, matching: .button)
        tap(studio, description: "Choose Surround Studio from Home", in: app)
        assertSelected(studio, true)
        XCTAssertFalse(app.staticTexts["Only games use the theme. Change this in Settings."].exists,
                       "With Whole app, Home restyles and needs no note.")
        keepScreenshot("Home – Appearance popover with Surround Studio", in: app)
        reopenHomeAppearanceAfterAGame(in: app)
        dismissPopover(in: app)

        openSettings(in: app)
        assertSelected(themeOption("surroundStudio", in: app), true)
    }

    func testHomeAppearanceExplainsGamesOnly() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(additionalLaunchArguments: [SurroundUITestContract.themeGamesOnlyLaunchArgument],
                            orientation: .portrait)
        openHomeAppearance(in: app)
        let garden = element(ID.themeOption("rakedGarden"), in: app, matching: .button)
        tap(garden, description: "Choose Raked Garden from Home", in: app)
        assertSelected(garden, true)
        XCTAssertTrue(app.staticTexts["Only games use the theme. Change this in Settings."].exists(within: 5),
                      "With Games only, Home keeps Classic and says why.")
        keepScreenshot("Home – Appearance popover on Games only", in: app)
    }

    /// A short popover, here capped at 200 pt, gives the options less height
    /// than they need. They scroll, and the tiles keep their size. The row of
    /// themes is one tile high, so only a very short popover is too short.
    func testHomeAppearanceKeepsTileSizeInShortPopover() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This checks the iPhone popover.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "This checks the iPhone popover.")
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.themeGamesOnlyLaunchArgument,
            SurroundUITestContract.appearancePopoverHeightLaunchArgument, "200",
        ], orientation: .portrait)
        let popover = openHomeAppearance(in: app)
        // The hook took effect: the popover is short.
        XCTAssertLessThanOrEqual(popover.frame.height, 220, "The hook caps the popover near 200 pt")
        assertPreviewTilesKeepTheirColumnWidth(in: popover, context: "iPhone popover capped at 200 pt")
        keepScreenshot("iPhone Home – Appearance popover capped at 200 pt", in: app)
        #endif
    }

    /// Right to left, the bar puts Appearance on the left, and it opens its
    /// popover there.
    func testHomeAppearancePointsAtItsButtonRightToLeft() throws {
        try skipUnlessCompactPhone()
        let app = launchApp(additionalLaunchArguments: [
            "-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES",
        ], orientation: .portrait)
        let appearance = element(ID.homeAppearance, in: app, matching: .button)
        XCTAssertLessThan(appearance.frame.midX, app.windows.firstMatch.frame.midX,
                          "Right to left, Appearance sits on the left of the bar")
        openHomeAppearance(in: app)
        keepScreenshot("iPhone Home – Appearance popover, right to left", in: app)
    }

    /// At an accessibility text size the picker drops to two wider columns,
    /// and its tiles still fill them.
    func testHomeAppearanceKeepsTileSizeAtLargeTextOnIPhone() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This checks the iPhone popover.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "This checks the iPhone popover.")
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.themeGamesOnlyLaunchArgument,
            "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraLarge.rawValue,
        ], orientation: .portrait)
        let popover = openHomeAppearance(in: app)
        assertPreviewTilesKeepTheirColumnWidth(in: popover, context: "iPhone popover, accessibility text")
        keepScreenshot("iPhone Home – Appearance popover, accessibility text", in: app)
        #endif
    }

    /// The iPad popover in both orientations, and at larger text sizes with
    /// fewer columns. Every opening checks that the popover hangs from its
    /// button.
    func testHomeAppearanceTilesKeepTheirSizeOnIPad() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This checks the iPad popover; Mac shares its layout but not its window.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "This checks the iPad popover.")
        let cases: [(String, UIDeviceOrientation, [String])] = [
            ("landscape, xxxLarge text", .landscapeLeft,
             ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.extraExtraExtraLarge.rawValue]),
            ("landscape, accessibility text", .landscapeLeft,
             ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraLarge.rawValue]),
            ("landscape", .landscapeLeft, []),
            ("portrait", .portrait, []),
        ]
        for (name, orientation, arguments) in cases {
            let app = launchApp(additionalLaunchArguments: [SurroundUITestContract.themeGamesOnlyLaunchArgument] + arguments,
                                orientation: orientation)
            element(ID.screenHome, in: app)
            let popover = openHomeAppearance(in: app)
            assertPreviewTilesKeepTheirColumnWidth(in: popover, context: "iPad \(name) popover")
            keepScreenshot("iPad Home – Appearance popover, \(name)", in: app)
            if name == "landscape" {
                reopenHomeAppearanceAfterAGame(in: app)
            }
            app.terminate()
        }

        // Turning while the app runs keeps the button, and its popover, in
        // place.
        let app = launchApp(additionalLaunchArguments: [SurroundUITestContract.themeGamesOnlyLaunchArgument],
                            orientation: .landscapeLeft)
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        element(ID.screenHome, in: app)
        openHomeAppearance(in: app)
        dismissPopover(in: app)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(pollUntil(timeout: 10) { app.frame.height > app.frame.width }, "Home turns to portrait")
        openHomeAppearance(in: app)
        let compact = element(ID.homeDisplayMode, in: app, matching: .segmentedControl).buttons["Compact"]
        tap(compact, description: "Show Compact games", in: app)
        assertSelected(compact, true)
        keepScreenshot("iPad Home – Appearance popover, landscape then portrait", in: app)
        dismissPopover(in: app)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(pollUntil(timeout: 10) { app.frame.width > app.frame.height }, "Home turns back to landscape")
        let popover = openHomeAppearance(in: app)
        assertSelected(element(ID.homeDisplayMode, in: app, matching: .segmentedControl).buttons["Compact"], true)
        keepScreenshot("iPad Home – Appearance popover, back to landscape", in: app)

        // Turned while open, it stays with the button. iPadOS 27 hides the
        // button while its popover is open, so measure it after closing.
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(pollUntil(timeout: 10) { app.frame.height > app.frame.width }, "Home turns to portrait")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(popover.exists, "The popover stays open through the turn")
        let turned = popover.frame
        keepScreenshot("iPad Home – Appearance popover, turned to portrait while open", in: app)
        dismissPopover(in: app)
        let button = app.navigationBars.buttons.matching(identifier: ID.homeAppearance).firstMatch
        XCTAssertTrue(button.exists(within: 5), "The bar still shows Appearance after the turn")
        assertAppearancePopover(turned, hangsFrom: button.frame)
        #endif
    }

    /// Home's bar holds only the account menu and Appearance, so it never
    /// folds Appearance into a More menu and Appearance can open its popover
    /// from the button itself. Checked at the largest text size, right to
    /// left, scrolled (the inline title then shares the bar), and on iPad in
    /// both orientations and in the system's narrowest window.
    func testHomeBarNeverFoldsAppearance() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac bar does not fold items into a More menu this way.")
        #else
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let largest = ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        let rightToLeft = ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"]
        var cases: [(String, UIDeviceOrientation, [String])] = [
            ("portrait", .portrait, []),
            ("portrait, largest text", .portrait, largest),
            ("portrait, largest text, right to left", .portrait, largest + rightToLeft),
        ]
        if isPad {
            cases += [
                ("landscape", .landscapeLeft, []),
                ("landscape, largest text", .landscapeLeft, largest),
            ]
        }
        for (name, orientation, arguments) in cases {
            let app = launchApp(additionalLaunchArguments: arguments, orientation: orientation)
            element(ID.screenHome, in: app)
            assertBarShowsAppearance(in: app, context: name)
            app.terminate()
        }
        // iPadOS 26 resizes app windows; earlier systems keep them full size.
        if isPad, #available(iOS 26.0, *) {
            for (name, arguments) in [("narrowest window", [String]()), ("narrowest window, largest text", largest)] {
                let app = launchApp(additionalLaunchArguments: arguments, orientation: .portrait)
                element(ID.screenHome, in: app)
                // A double tap fills the screen but leaves the narrow size
                // saved for a later launch. Grow back even on an early exit.
                let fullWindow = windowFrame(in: app)
                let giveBack = WindowToGiveBack(app)
                addTeardownBlock { [weak self] in
                    self?.growWindowBackIfNeeded(giveBack, to: fullWindow)
                }
                giveBack.isResized = true
                let window = resizeWindow(to: CGSize(width: 375, height: 548), in: app)
                XCTAssertEqual(window.width, 375, accuracy: 1, "The native window reaches its minimum width")
                assertBarShowsAppearance(in: app, context: name)
                growWindowBack(to: fullWindow, in: app)
                giveBack.isResized = false
                app.terminate()
            }
        }
        #endif
    }

    /// Appearance is a button laid out in the bar, and the bar has no More
    /// menu, at the top of Home and, where Home has more than fits, scrolled
    /// down.
    private func assertBarShowsAppearance(in app: XCUIApplication, context: String,
                                          file: StaticString = #filePath, line: UInt = #line) {
        // An open iPad sidebar has its own navigation bar, listed first.
        let bar = app.navigationBars.containing(.button, identifier: ID.homeAppearance).firstMatch
        let appearance = bar.buttons.matching(identifier: ID.homeAppearance).firstMatch
        for position in ["top", "scrolled"] {
            if position == "scrolled", !scrollHomeDown(in: app, file: file, line: line) {
                // Home fits: its large title never gives way to the inline one.
                continue
            }
            XCTAssertTrue(appearance.exists(within: 10), "\(context), \(position): the bar shows Appearance",
                          file: file, line: line)
            let frame = appearance.frame
            XCTAssertTrue(!frame.isEmpty && bar.frame.contains(CGPoint(x: frame.midX, y: frame.midY)),
                          "\(context), \(position): Appearance is laid out in the bar (\(frame) in \(bar.frame))",
                          file: file, line: line)
            XCTAssertFalse(moreButton(in: app).exists,
                           "\(context), \(position): the bar has no More menu", file: file, line: line)
            keepScreenshot("Home bar – \(context), \(position)", in: app)
        }
    }

    /// Scrolls Home down by dragging inside its content, clear of the bottom
    /// chrome (a bottom tab bar, the Activity bar or a docked keyboard) and
    /// of the window's bottom edge, where a drag goes to the Home Screen.
    /// Returns whether Home moved; when it all fits there is nothing to scroll.
    private func scrollHomeDown(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let window = app.windows.firstMatch
        let frame = window.frame
        let home = app.scrollViews.matching(identifier: ID.screenHome).firstMatch.frame
        // With no bottom chrome measured, 60 pt up from the window's bottom.
        let chromeTop = bottomChromeTop(over: home, in: app) ?? frame.maxY - 60
        let top = home.minY + 12
        let bottom = min(home.maxY, chromeTop) - 12
        guard bottom - top > 40 else { return false }
        let newGame = app.descendants(matching: .any).matching(identifier: ID.homeNewGame).firstMatch
        let before = newGame.frame.minY
        // Offsets from the window's origin: a floating window is not at the screen's.
        let origin = window.coordinate(withNormalizedOffset: .zero)
        let x = home.midX - frame.minX
        origin.withOffset(CGVector(dx: x, dy: bottom - frame.minY))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: top - frame.minY)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(app.state, .runningForeground, "Scrolling Home keeps Surround in front", file: file, line: line)
        return newGame.frame.minY < before - 1
    }
}
