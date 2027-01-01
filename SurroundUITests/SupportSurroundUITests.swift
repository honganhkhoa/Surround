//
//  SupportSurroundUITests.swift
//  SurroundUITests
//
//  About & Support and Support Surround: the offer and the tiers, what a
//  Supporter sees, and what is left out while prices are not loaded or where
//  purchases are turned off.
//

import XCTest
import UIKit

final class SupportSurroundUITests: SurroundJourneyUITestCase {
    private typealias ID = SurroundUITestContract.AccessibilityID

    private func skipUnlessCompactPhone() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Settings has its own window on Mac.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone,
                      "About opens from Settings on the compact iPhone layout.")
        #endif
    }

    private func skipUnlessIPad() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The iPad journey measures the columns beside the iPad's sidebar.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "The two columns need the iPad's width.")
        #endif
    }

    /// Starts the offline run with paid themes sold, in one of the states
    /// `--surround-ui-theme-access` names.
    private func launchSelling(_ access: String, _ more: [String] = [],
                               orientation: UIDeviceOrientation = .portrait) -> XCUIApplication {
        launchApp(additionalLaunchArguments: [SurroundUITestContract.themeAccessLaunchArgument, access] + more,
                  orientation: orientation)
    }

    /// Settings › About & Support on the compact iPhone layout.
    @discardableResult
    private func openAbout(in app: XCUIApplication) -> XCUIElement {
        tap(ID.accountMenu, in: app, matching: .button)
        tap(requiredMenuButton(ID.accountMenuSettings, title: "Settings", in: app),
            description: "Open Settings", in: app)
        element(ID.screenSettings, in: app)
        tap(app.buttons["About & Support"].firstMatch, description: "Open About & Support", in: app)
        return element(ID.screenAbout, in: app)
    }

    private func labeled(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func labelContaining(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Scrolls the screen up until the element can be tapped.
    private func scrolledTo(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        for _ in 0..<8 {
            if waitUntilHittable(element, timeout: 1) { break }
            app.swipeUp()
        }
        return element
    }

    private let previewPrices = ["$0.49", "$1.99", "$4.99", "$9.99"]

    /// About puts the offer right under Surround, above the links and OGS,
    /// and its button leads to the tiers. Each tier is one button with its
    /// price, and someone who wants one theme is shown the way to All themes.
    func testAboutOffersSupportAndLeadsToTheTiers() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("free")
        openAbout(in: app)

        let card = element(ID.aboutSupport, in: app)
        XCTAssertTrue(app.staticTexts["Support Surround"].exists)
        XCTAssertTrue(app.staticTexts["Supporters get every theme and push notifications for correspondence games."].exists)
        XCTAssertTrue(app.staticTexts["From $0.49 a month"].exists, "The offer names the lowest tier.")
        let review = element(ID.aboutWriteReview, in: app)
        let supportOGS = labeled("Support OGS", in: app)
        XCTAssertLessThan(card.frame.minY, review.frame.minY, "The offer comes before the links.")
        XCTAssertLessThan(review.frame.minY, supportOGS.frame.minY, "OGS comes last.")
        keepScreenshot("About – not a Supporter", in: app)

        tap(scrolledTo(element(ID.aboutBecomeSupporter, in: app, matching: .button), in: app),
            description: "Become a Supporter", in: app)
        element(ID.screenSupporter, in: app)
        XCTAssertTrue(app.staticTexts["Every tier includes"].exists(within: 5))
        XCTAssertTrue(app.staticTexts["Every theme"].exists)
        XCTAssertTrue(app.staticTexts["Including the ones that are otherwise bought one at a time."].exists)
        XCTAssertTrue(app.staticTexts["Push notifications for correspondence games"].exists)
        XCTAssertTrue(app.staticTexts["Choose a tier"].exists)
        for (index, price) in previewPrices.enumerated() {
            let number = String(index + 1)
            let tier = element(ID.supporterTier(number), in: app, matching: .button)
            XCTAssertEqual(tier.label, "Supporter Tier \(number), \(price) a month")
            XCTAssertTrue(tier.isEnabled)
        }
        XCTAssertTrue(element(ID.supporterRestore, in: app, matching: .button).exists)
        keepScreenshot("Support Surround – not a Supporter", in: app)

        tap(scrolledTo(element(ID.supporterAllThemes, in: app, matching: .button), in: app),
            description: "Open All themes", in: app)
        element(ID.screenAllThemes, in: app)
        XCTAssertTrue(app.staticTexts["More themes"].exists(within: 5))
    }

    /// A Supporter is thanked with their tier on About, and Support Surround
    /// marks that tier, offers the others as a change, and links to the App
    /// Store's page for the subscription.
    func testASupporterSeesTheirTierAndTheWayToManageIt() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("supporter")
        openAbout(in: app)

        element(ID.aboutSupport, in: app)
        XCTAssertTrue(labelContaining("Thank you for being a Supporter!", in: app).exists)
        XCTAssertTrue(labelContaining("Supporter Tier 2 · $1.99 a month", in: app).exists)
        XCTAssertFalse(app.buttons[ID.aboutBecomeSupporter].exists, "A Supporter is not asked to become one.")
        keepScreenshot("About – Supporter", in: app)

        tap(scrolledTo(element(ID.aboutYourSupport, in: app, matching: .button), in: app),
            description: "Your support", in: app)
        element(ID.screenSupporter, in: app)
        XCTAssertTrue(app.staticTexts["Your tier includes"].exists(within: 5))
        XCTAssertTrue(app.staticTexts["All of them are unlocked."].exists)
        XCTAssertTrue(app.staticTexts["Change tier"].exists)
        let own = element(ID.supporterTier("2"), in: app)
        XCTAssertEqual(own.label, "Supporter Tier 2, your tier, $1.99 a month")
        XCTAssertFalse(app.buttons[ID.supporterTier("2")].exists, "Their own tier is not a button to buy it again.")
        let other = element(ID.supporterTier("3"), in: app, matching: .button)
        XCTAssertEqual(other.label, "Supporter Tier 3, $4.99 a month")
        XCTAssertTrue(other.isEnabled)
        XCTAssertFalse(app.buttons[ID.supporterAllThemes].exists, "A Supporter has every theme already.")
        XCTAssertTrue(scrolledTo(element(ID.supporterManage, in: app), in: app).isHittable)
        keepScreenshot("Support Surround – Supporter", in: app)
    }

    /// A tier asked for with Ask to Buy says it waits for approval, and
    /// holds nothing: every tier, that one included, can still be chosen.
    /// The App Store never reports a refusal, so a lock would never end.
    func testATierWaitingForApprovalLeavesEveryTierOpen() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("free", [SurroundUITestContract.tierWaitingForApprovalLaunchArgument, "2"])
        openAbout(in: app)
        tap(scrolledTo(element(ID.aboutBecomeSupporter, in: app, matching: .button), in: app),
            description: "Become a Supporter", in: app)
        element(ID.screenSupporter, in: app)
        XCTAssertTrue(app.staticTexts["Choose a tier"].exists(within: 5))
        let waiting = element(ID.supporterTier("2"), in: app, matching: .button)
        XCTAssertEqual(waiting.label, "Supporter Tier 2, $1.99 a month, waiting for approval")
        for number in ["1", "2", "3", "4"] {
            XCTAssertTrue(element(ID.supporterTier(number), in: app, matching: .button).isEnabled,
                          "Tier \(number) can still be chosen.")
        }
        XCTAssertTrue(element(ID.supporterRestore, in: app, matching: .button).exists,
                      "Restore is offered, not a spinner.")
        _ = scrolledTo(waiting, in: app)
        keepScreenshot("Support Surround – a tier waits for approval", in: app)
    }

    /// When the App Store could not be reached there are no prices: About's
    /// offer names none, and on Support Surround one line and Try again
    /// stand in place of the tiers. What a tier includes is still listed.
    func testWithoutPricesTheTiersGiveWayToTryAgain() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("free", [SurroundUITestContract.storeUnreachableLaunchArgument])
        openAbout(in: app)

        element(ID.aboutSupport, in: app)
        XCTAssertTrue(app.staticTexts["Supporters get every theme and push notifications for correspondence games."].exists)
        XCTAssertFalse(labelContaining("a month", in: app).exists, "With no prices loaded the offer names none.")

        tap(scrolledTo(element(ID.aboutBecomeSupporter, in: app, matching: .button), in: app),
            description: "Become a Supporter", in: app)
        element(ID.screenSupporter, in: app)
        XCTAssertTrue(app.staticTexts["Every theme"].exists(within: 5))
        XCTAssertTrue(app.staticTexts["Push notifications for correspondence games"].exists)
        let tryAgain = scrolledTo(element(ID.supporterTryAgain, in: app, matching: .button), in: app)
        XCTAssertTrue(tryAgain.isHittable)
        XCTAssertTrue(app.staticTexts["The tiers could not be loaded from the App Store."].exists)
        XCTAssertFalse(app.buttons[ID.supporterTier("1")].exists)
        keepScreenshot("Support Surround – tiers not loaded", in: app)
    }

    /// Where purchases are turned off, About offers nothing to buy and keeps
    /// Restore Purchases: a tier bought elsewhere can still be restored.
    func testWherePurchasesAreNotAllowedAboutOffersOnlyRestore() throws {
        try skipUnlessCompactPhone()
        let app = launchSelling("free", [SurroundUITestContract.purchasesNotAllowedLaunchArgument])
        openAbout(in: app)

        element(ID.aboutSupport, in: app)
        XCTAssertTrue(app.staticTexts["Purchases are not allowed on this device."].exists)
        XCTAssertFalse(app.buttons[ID.aboutBecomeSupporter].exists)
        XCTAssertTrue(scrolledTo(element(ID.themeRestore, in: app, matching: .button), in: app).isHittable)
        keepScreenshot("About – purchases not allowed", in: app)
    }

    /// The compatibility capture's Supporter scene opens Support Surround
    /// with the preview's prices.
    func testTheCompatibilitySceneOpensSupportSurround() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.supporter.rawValue,
        ], orientation: .portrait)
        element(ID.screenSupporter, in: app)
        XCTAssertEqual(element(ID.supporterTier("1"), in: app, matching: .button).label,
                       "Supporter Tier 1, $0.49 a month")
        XCTAssertTrue(app.staticTexts["Every tier includes"].exists)
    }

    /// Beside the iPad's sidebar both screens use two columns: Surround and
    /// the links beside the offer and OGS, and what a tier includes beside
    /// the tiers.
    func testAboutAndSupportUseTwoColumnsOnIPad() throws {
        try skipUnlessIPad()
        let app = launchSelling("free", orientation: .landscapeLeft)
        selectMainNavigation(ID.navigationAbout, in: app)
        element(ID.screenAbout, in: app)

        let card = element(ID.aboutSupport, in: app)
        let review = element(ID.aboutWriteReview, in: app)
        XCTAssertGreaterThanOrEqual(card.frame.minX, review.frame.maxX,
                                    "The offer sits in the second column, beside the links.")
        XCTAssertLessThan(card.frame.minY, review.frame.minY, "The offer starts at the top of its column.")
        keepScreenshot("iPad – About", in: app)

        tap(element(ID.aboutBecomeSupporter, in: app, matching: .button), description: "Become a Supporter", in: app)
        element(ID.screenSupporter, in: app)
        let includes = app.staticTexts["Every tier includes"]
        XCTAssertTrue(includes.exists(within: 5))
        let firstTier = element(ID.supporterTier("1"), in: app, matching: .button)
        XCTAssertGreaterThan(firstTier.frame.minX, includes.frame.minX + 200,
                             "The tiers sit in the second column, beside what they include.")
        keepScreenshot("iPad – Support Surround", in: app)
        app.typeKey("[", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) {
            !includes.exists && app.buttons[ID.aboutBecomeSupporter].firstMatch.isHittable
        }, "Back returns from Support to About in the selected tab")
    }

    /// Settings, a sheet over Home, opens Support Surround as a second sheet.
    /// All themes, opened in that one, is still there after the app was away.
    /// While Home's list held its own sheets, SwiftUI made the second one's
    /// content anew each time the app left or came back, or light and dark
    /// switched, on iPhones with iOS 18, 26 and 27 (`HomeSheets`). Leaving is
    /// what shows it on GitHub too: a new simulator ignores a request for dark
    /// until it has been restarted.
    func testASheetOverSettingsKeepsItsPageWhileTheAppIsAway() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Settings opens from the sidebar on Mac.")
        #else
        try skipUnlessCompactPhone()
        let app = launchSelling("free", [SurroundUITestContract.sceneActivationLaunchArgument])
        try skipOnTheDuosOpenScreen(app)
        tap(ID.accountMenu, in: app, matching: .button)
        tap(requiredMenuButton(ID.accountMenuSettings, title: "Settings", in: app),
            description: "Open Settings", in: app)
        element(ID.screenSettings, in: app)
        let learnMore = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "Learn more...")).firstMatch
        XCTAssertTrue(learnMore.exists(within: 10))
        tap(scrolledTo(learnMore, in: app), description: "Learn more about notifications", in: app)
        element(ID.screenSupporter, in: app)
        tap(scrolledTo(element(ID.supporterAllThemes, in: app, matching: .button), in: app),
            description: "Open All themes", in: app)
        let allThemes = element(ID.screenAllThemes, in: app)

        try returnThroughHomeScreen(app, probe: sceneProbe(in: app), step: "All themes over Settings", after: 3)
        XCTAssertTrue(allThemes.exists(within: 10), "The page opened in the second sheet is still there")
        keepScreenshot("All themes over Settings after the app was away", in: app)
        #endif
    }
}
