//
//  ProfileUITests.swift
//  SurroundUITests
//
//  Offline profile and friendship journeys. CI runs this class in its own job
//  so that neither half of the journey suite outgrows its step limit.
//

import XCTest
import UIKit

final class ProfileUITests: SurroundJourneyUITestCase {
    private func revealCustomGameControl(
        _ identifier: String,
        in app: XCUIApplication,
        matching type: XCUIElement.ElementType = .any
    ) -> XCUIElement {
        let control = element(identifier, in: app, matching: type)
        let scroll = app.scrollViews.containing(.textField, identifier: SurroundUITestContract.AccessibilityID.customGameName).firstMatch
        XCTAssertTrue(scroll.exists(within: 10))
        let center = CGVector(dx: 0.5, dy: 0.5)
        for _ in 0..<12 {
            let safeFrame = scroll.frame.intersection(app.frame).insetBy(dx: 0, dy: 12)
            if control.isHittable && safeFrame.contains(control.frame) { return control }
            // A full swipe on an 11-inch iPad overshoots the control and is
            // still scrolling when the next frame is read, so the search can
            // swing past it until it runs out. Move toward it in bounded steps.
            guard dragScrollView(
                scroll,
                axis: .vertical,
                targetFrame: validInteractionFrame(control.frame, interactionPoint: center),
                containerFrame: safeFrame,
                interactionPoint: center
            ) else { break }
        }
        XCTAssertTrue(control.isHittable, "Expected form control \(identifier) to be visible.")
        return control
    }

    private func launchProfileContent(
        scene: SurroundUITestContract.CompatibilityScene = .home,
        additionalLaunchArguments: [String] = []
    ) -> XCUIApplication {
        launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            scene.rawValue,
            SurroundUITestContract.profileContentLaunchArgument,
        ] + additionalLaunchArguments, orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft)
    }

    private func openProfileContentFromHome(in app: XCUIApplication) {
        let gameID = SurroundUITestContract.screenshotPrimaryGameID
        let row = elementAfterScrolling(SurroundUITestContract.AccessibilityID.homeGame(gameID), in: app)
        tap(openProfileContextMenu(
            for: row,
            expecting: SurroundUITestContract.AccessibilityID.profileGameMenuEntry(gameID, SurroundUITestContract.profileFixtureOpponentID),
            in: app
        ), description: "Open CopperKoi's profile", in: app)
        assertLoadedProfile(named: "CopperKoi", in: app)
    }

    @discardableResult
    private func revealProfileControl(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let profileID = SurroundUITestContract.AccessibilityID.screenPlayerProfile
        #if targetEnvironment(macCatalyst)
        // The Settings sheet can expose the profile and its rows without
        // the enclosing ScrollView. Keep both the lookup and any wheel
        // events in the window that owns the loaded profile.
        let window = app.windows.containing(.any, identifier: SurroundUITestContract.AccessibilityID.profileLoaded)
            .firstMatch
        XCTAssertTrue(window.exists(within: 5))
        let control = window.descendants(matching: .any).matching(identifier: identifier).firstMatch
        let area = window.scrollViews[profileID].firstMatch
        let scroll = area.exists ? area : window
        #else
        let control = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        let scroll = app.scrollViews[profileID].firstMatch
        XCTAssertTrue(scroll.exists(within: 10))
        #endif
        let interactionPoint = CGVector(dx: 0.5, dy: 0.5)
        for _ in 0..<14 {
            #if targetEnvironment(macCatalyst)
            let safeFrame = scroll.frame.intersection(window.frame).insetBy(dx: 0, dy: 12)
            #else
            var safeFrame = scroll.frame.intersection(app.frame).insetBy(dx: 0, dy: 12)
            // The scroll view extends behind system chrome. A large history
            // card can exceed the visible reading area even when it is shorter
            // than the full-screen accessibility frame.
            let bars = app.navigationBars.allElementsBoundByIndex.map(\.frame)
                .filter { !$0.isEmpty && $0.intersects(safeFrame) }
            if let top = bars.map(\.maxY).max(), top > safeFrame.minY {
                safeFrame = CGRect(x: safeFrame.minX, y: top + 12,
                                   width: safeFrame.width,
                                   height: max(0, safeFrame.maxY - top - 12))
            }
            #endif
            guard control.exists else {
                // A lazy grid does not expose the target's position until
                // its row approaches the viewport.
                #if targetEnvironment(macCatalyst)
                center(of: scroll).scroll(byDeltaX: 0, deltaY: -safeFrame.height * 0.5)
                #else
                scroll.swipeUp()
                #endif
                continue
            }
            let targetFrame = control.frame
            let midpoint = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
            let visibleEnough = safeFrame.contains(targetFrame)
                || (targetFrame.height > safeFrame.height && safeFrame.contains(midpoint))
            #if targetEnvironment(macCatalyst)
            if visibleEnough { return control }
            #else
            if visibleEnough && control.isHittable { return control }
            #endif
            // Full swipes can repeatedly overshoot a large Dynamic Type
            // headline. Move toward its measured center in bounded steps.
            guard dragScrollView(
                scroll,
                axis: .vertical,
                targetFrame: validInteractionFrame(targetFrame, interactionPoint: interactionPoint),
                containerFrame: safeFrame,
                interactionPoint: interactionPoint,
                dragVelocity: XCUIGestureVelocity(rawValue: 60),
                dragHoldDuration: 0.2
            ) else { break }
        }
        keepInteractionHierarchy(control, container: scroll, in: app,
                                 reason: "unable to reveal profile control \(identifier)")
        XCTFail("Expected visible profile control \(identifier).")
        return control
    }

    private func backToProfile(from navigationTitle: String, destinationID: String, in app: XCUIApplication) {
        // Regular-width layouts also expose the sidebar's navigation bar.
        // Scope Back to the destination we actually opened.
        let destination = element(destinationID, in: app)
        let navigationBar = app.navigationBars[navigationTitle].firstMatch
        XCTAssertTrue(navigationBar.exists(within: 10))
        let identifiedBack = navigationBar.buttons.matching(identifier: "BackButton").firstMatch
        let back = identifiedBack.exists ? identifiedBack : navigationBar.buttons.firstMatch
        tap(back, description: "Return to profile", in: app)
        element(SurroundUITestContract.AccessibilityID.screenPlayerProfile, in: app)
        element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        XCTAssertFalse(destination.exists, "Back must leave the \(navigationTitle) destination, even when the profile shares its title.")
    }

    func testProfileActiveGamesPreviewAndNavigationReuse() {
        let app = launchProfileContent()
        openProfileContentFromHome(in: app)
        keepScreenshot("Profile – identity and ratings", in: app)
        let activeIDs = SurroundUITestContract.profileFixtureActiveGameIDs
        for gameID in activeIDs.prefix(3) {
            revealProfileControl(SurroundUITestContract.AccessibilityID.profileActiveGame(gameID), in: app)
        }
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.profileActiveGame(activeIDs[3])).firstMatch.exists,
            "The profile preview must stop after three active games.")
        keepScreenshot("Profile – active games preview", in: app)
        let seeAll = revealProfileControl(SurroundUITestContract.AccessibilityID.profileAllActiveGames, in: app)
        tap(seeAll, description: "See all profile active games", in: app)
        element(SurroundUITestContract.AccessibilityID.screenProfileActiveGames, in: app)
        elementAfterScrolling(SurroundUITestContract.AccessibilityID.profileActiveGame(activeIDs[3]), in: app)
        let firstGame = element(SurroundUITestContract.AccessibilityID.profileActiveGame(activeIDs[0]), in: app)
        scrollIntoTappableArea(firstGame, in: app)
        tap(firstGame, description: "Open a profile's active game", in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(activeIDs[0]), in: app)
        tap(SurroundUITestContract.AccessibilityID.profileBannerAvatarEntry(
            SurroundUITestContract.profileFixtureOpponentID), in: app, matching: .button)
        assertLoadedProfile(named: "CopperKoi", in: app)
        // Reuse the earlier profile. Its Back must reach Home directly,
        // rather than stacking a second profile over the game and list.
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
    }

    private func launchFriendship(
        scene: SurroundUITestContract.CompatibilityScene = .opponentPicker,
        failsOnce: Bool = false,
        additionalLaunchArguments: [String] = []
    ) -> XCUIApplication {
        var arguments = [SurroundUITestContract.friendshipLaunchArgument]
        if failsOnce {
            arguments.append(SurroundUITestContract.friendshipFailsOnceLaunchArgument)
        }
        return launchProfileContent(scene: scene, additionalLaunchArguments: arguments + additionalLaunchArguments)
    }

    private func setFriendshipPickerSearch(_ query: String, in app: XCUIApplication) {
        element(SurroundUITestContract.AccessibilityID.screenOpponentPicker, in: app)
        let search = element(SurroundUITestContract.AccessibilityID.opponentSearch, in: app)
        tap(search, description: "Search friendship profiles", in: app)
        let oldValue = search.value as? String ?? ""
        let oldText = oldValue == search.placeholderValue ? "" : oldValue
        let end = search.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        #if targetEnvironment(macCatalyst)
        end.click()
        #else
        end.tap()
        #endif
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldText.count) + query + "\n")
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let value = search.value as? String ?? ""
            return value == query || (query.isEmpty && value == search.placeholderValue)
        }, object: nil)
        XCTAssertEqual(waitWithFinalCheck(for: [changed], timeout: stateSettleTimeout), .completed,
                       "The picker should retain the requested search text.")
    }

    private func openFriendshipProfileFromPicker(_ playerID: Int, username: String, in app: XCUIApplication) {
        setFriendshipPickerSearch(username, in: app)
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID), in: app, matching: .button)
        assertLoadedProfile(named: username, in: app)
    }

    @discardableResult
    private func assertFriendshipState(_ state: String, in app: XCUIApplication) -> XCUIElement {
        let action = revealProfileControl(SurroundUITestContract.AccessibilityID.profileFriendshipAction, in: app)
        let labels = ["none": "Add friend", "requestSent": "Request sent", "friends": "Friends"]
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", labels[state] ?? state), object: action
        )
        XCTAssertEqual(waitWithFinalCheck(for: [changed], timeout: stateSettleTimeout), .completed,
                      "Expected the profile's friendship state to become \(state).")
        return action
    }

    private func tapFriendshipDialogAction(_ identifier: String, title: String, in app: XCUIApplication) {
        let action = requiredMenuButton(identifier, title: title, in: app)
        if !action.isHittable {
            // At accessibility text sizes UIKit gives a confirmation sheet's
            // actions their own scroll view, separate from the title/message.
            // Reveal the action inside that native sheet, never in the profile
            // scroll view underneath its popover.
            let actionsScroll = app.sheets.scrollViews.containing(NSPredicate(
                format: "elementType == %lu AND (identifier == %@ OR label == %@)",
                XCUIElement.ElementType.button.rawValue, identifier, title
            )).firstMatch
            for _ in 0..<4 where !action.isHittable {
                guard actionsScroll.exists else { break }
                actionsScroll.swipeUp()
            }
            if action.isHittable {
                keepScreenshot("Friendship confirmation – revealed \(title)", in: app)
            }
        }
        tap(action, description: title, in: app)
    }

    private func openRemoveFriendConfirmation(in app: XCUIApplication) {
        tap(assertFriendshipState("friends", in: app), description: "Open friendship actions", in: app)
        tapFriendshipDialogAction(SurroundUITestContract.AccessibilityID.profileRemoveFriend,
                                  title: "Remove friend", in: app)
        requiredMenuButton(SurroundUITestContract.AccessibilityID.friendshipRemoveConfirm,
                           title: "Remove friend", in: app)
    }

    private func cancelFriendshipConfirmation(
        in app: XCUIApplication,
        at dismissalPoint: XCUICoordinate,
        containing confirmation: XCUIElement,
        restoring identifier: String
    ) {
        let popover = app.popovers.firstMatch
        if popover.exists {
            // iOS 27 can use a popover on iPhone as well as iPad. Its frame
            // may cover the previously visible navigation title, so choose
            // an observed point outside the actual presented popover.
            let bounds = app.frame.insetBy(dx: 20, dy: 20)
            let presentedFrame = popover.frame
            let candidates = [
                CGPoint(x: bounds.midX, y: presentedFrame.maxY + 20),
                CGPoint(x: presentedFrame.maxX + 20, y: bounds.midY),
                CGPoint(x: presentedFrame.minX - 20, y: bounds.midY),
                CGPoint(x: bounds.midX, y: presentedFrame.minY - 20),
            ]
            guard let outside = candidates.first(where: { bounds.contains($0) && !presentedFrame.contains($0) }) else {
                XCTFail("Expected space outside the confirmation popover to cancel it.")
                return
            }
            let point = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: outside.x - app.frame.minX, dy: outside.y - app.frame.minY
            ))
            dismissPopover(in: app, at: point, containing: confirmation, restoring: [identifier])
            return
        }
        #if !targetEnvironment(macCatalyst)
        if UIDevice.current.userInterfaceIdiom == .phone {
            let cancel = app.buttons.matching(NSPredicate(format: "label == %@", "Cancel"))
                .allElementsBoundByIndex.first(where: \.isHittable)
            XCTAssertNotNil(cancel, "The phone confirmation sheet must offer Cancel.")
            guard let cancel else { return }
            tap(cancel, description: "Cancel the friendship confirmation", in: app)
            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: confirmation
            )
            XCTAssertEqual(waitWithFinalCheck(for: [dismissed], timeout: stateSettleTimeout), .completed)
            element(identifier, in: app)
            return
        }
        #endif
        // Regular-width confirmation dialogs omit Cancel. Dismiss their
        // popover outside its bounds, without activating a control beneath it.
        dismissPopover(in: app, at: dismissalPoint, containing: confirmation, restoring: [identifier])
    }

    private func assertFriendRequestRemoved(_ playerID: Int, in app: XCUIApplication, timeout: TimeInterval = 10) {
        let request = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.profileFriendRequest).firstMatch
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: request)
        XCTAssertEqual(waitWithFinalCheck(for: [removed], timeout: timeout), .completed,
                       "A completed request must leave the sender profile's incoming-request banner.")
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.friendRequestAccept(playerID)].exists)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.friendRequestReject(playerID)].exists)
    }

    private func retryFriendshipError(in app: XCUIApplication) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.exists(within: 10), "A failed friendship action must explain the error.")
        tap(alert.buttons["Retry"].firstMatch, description: "Retry the failed friendship action", in: app)
    }
    func testIPadAccountSheetsShareEntryPointsAndPreserveSelectedTab() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This prototype uses iPad account sheets.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad,
                      "This prototype preserves the existing phone account navigation.")
        let app = launchProfileContent(additionalLaunchArguments: [
            SurroundUITestContract.messagesContentLaunchArgument,
        ])
        let id = SurroundUITestContract.AccessibilityID.self
        let peerID = 765_826
        let draft = "Unsent draft while trying iPad account sheets"

        func assertAccountTabsAbsent() {
            for (identifier, title) in [(id.navigationProfile, "Profile"), (id.navigationSettings, "Settings")] {
                XCTAssertFalse(app.tabBars.buttons[title].exists,
                               "Account actions must not add a \(title) top tab.")
                XCTAssertFalse(app.tabBars.descendants(matching: .any)
                    .matching(identifier: identifier).firstMatch.exists)
            }
        }

        func dismissAccountSheet(returningTo destinationID: String) {
            let done = element("account.sheet.done", in: app, matching: .button)
            tap(done, description: "Dismiss the account sheet", in: app)
            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: done
            )
            XCTAssertEqual(waitWithFinalCheck(for: [dismissed], timeout: stateSettleTimeout), .completed,
                           "Done must dismiss the account sheet.")
            element(destinationID, in: app)
            // A screen's identifier also marks containers inside it, and the
            // first match need not be in front: on iPadOS 18, Home's first
            // match is a container its scroll view covers.
            let destinations = app.descendants(matching: .any).matching(identifier: destinationID)
            let revealed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                destinations.allElementsBoundByIndex.contains { $0.isHittable }
            }, object: nil)
            XCTAssertEqual(waitWithFinalCheck(for: [revealed], timeout: stateSettleTimeout), .completed,
                           "Done must reveal the previously selected primary tab.")
            assertAccountTabsAbsent()
        }

        func visibleSidebarRow(_ identifier: String) -> XCUIElement? {
            let cells = app.cells.matching(identifier: identifier).allElementsBoundByIndex
            return cells.first(where: { $0.isHittable })
                ?? app.descendants(matching: .any).matching(identifier: identifier)
                    .allElementsBoundByIndex.first(where: { $0.elementType != .staticText && $0.isHittable })
        }

        // The order check only needs each original row to exist. On an
        // 11-inch iPad in landscape, the docked software keyboard from the
        // draft covers the sidebar's last rows, so accept a row cell that the
        // on-screen keyboard overlaps; a row that is missing, or not hittable
        // while clear of the keyboard, still fails.
        func sidebarRow(_ identifier: String) -> XCUIElement? {
            if let row = visibleSidebarRow(identifier) { return row }
            let keyboard = app.keyboards.firstMatch
            guard softwareKeyboardIsVisible(keyboard, in: app) else { return nil }
            let keyboardFrame = keyboard.frame.intersection(app.frame)
            return app.cells.matching(identifier: identifier).allElementsBoundByIndex.first {
                !$0.frame.isEmpty && $0.frame.intersects(keyboardFrame)
            }
        }

        func openSidebarAccountSheet(_ identifier: String, title: String) {
            if visibleSidebarRow(identifier) == nil, let sidebar = nativeSidebarToggle(in: app) {
                tap(sidebar, description: "Show the native navigation sidebar", in: app)
            }
            var entry: XCUIElement?
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                entry = visibleSidebarRow(identifier)
                return entry != nil
            }, object: nil)
            XCTAssertEqual(waitWithFinalCheck(for: [ready], timeout: stateSettleTimeout), .completed,
                           "The native \(title) sidebar row must remain available.")
            guard let entry,
                  let messages = sidebarRow(id.navigationMessages),
                  let profile = sidebarRow(id.navigationProfile),
                  let settings = sidebarRow(id.navigationSettings),
                  let about = sidebarRow(id.navigationAbout),
                  let web = sidebarRow(id.navigationBrowser) else {
                return XCTFail("Expected the original native sidebar rows.")
            }
            let surround = app.staticTexts["Surround"].firstMatch
            XCTAssertTrue(surround.exists && surround.isHittable)
            XCTAssertLessThan(messages.frame.midY, profile.frame.midY)
            XCTAssertLessThan(profile.frame.midY, surround.frame.midY)
            XCTAssertLessThan(settings.frame.midY, about.frame.midY)
            XCTAssertTrue(about.label.contains("About & Support"),
                          "The sidebar must retain the full About & Support label.")
            XCTAssertLessThan(about.frame.midY, web.frame.midY)
            tap(entry, description: "Open native sidebar \(title)", in: app)
        }

        func assertConversationDraftRetained() {
            let composers = app.textFields.matching(identifier: id.privateMessageComposer)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let active = composers.allElementsBoundByIndex.filter { $0.isHittable }
                return active.count == 1 && active[0].placeholderValue == "Message hakhoa"
                    && active[0].value as? String == draft
            }, object: nil)
            XCTAssertEqual(waitWithFinalCheck(for: [ready], timeout: stateSettleTimeout), .completed,
                           "The selected Messages peer and its unsent draft must survive the sheet.")
            let selectedPeer = element(id.profileMessageToolbarEntry(peerID), in: app)
            XCTAssertTrue(selectedPeer.isHittable && selectedPeer.label.contains("hakhoa"))
        }

        assertAccountTabsAbsent()
        selectMainNavigation(id.navigationMessages, in: app)
        element(id.screenMessages, in: app)
        let inbox = element("messages.inboxScroll", in: app, matching: .scrollView)
        tap(elementAfterScrolling(id.privateMessageRow(peerID), in: app, within: inbox, matching: .button),
            description: "Select hakhoa's offline conversation", in: app)
        let composer = element(id.privateMessageComposer, in: app, matching: .textField)
        XCTAssertEqual(composer.placeholderValue, "Message hakhoa")
        tap(composer, description: "Write a draft before opening account sheets", in: app)
        composer.typeText(String(draft.prefix(1)))
        XCTAssertTrue(waitForValue(String(draft.prefix(1)), in: composer, timeout: stateSettleTimeout))
        composer.typeText(String(draft.dropFirst()))
        XCTAssertTrue(waitForValue(draft, in: composer, timeout: stateSettleTimeout))

        for visit in 1...2 {
            openSidebarAccountSheet(id.navigationProfile, title: "Profile")
            assertLoadedProfile(named: "JuniperStone", isOwnProfile: true, in: app)
            element("account.sheet.done", in: app, matching: .button)
            keepScreenshot("iPad prototype – sidebar Profile over Messages visit \(visit)", in: app)
            dismissAccountSheet(returningTo: id.screenMessages)
            assertConversationDraftRetained()
        }

        openSidebarAccountSheet(id.navigationSettings, title: "Settings")
        element(id.screenSettings, in: app)
        tap(id.profileSettingsEntry, in: app)
        assertLoadedProfile(named: "JuniperStone", isOwnProfile: true, in: app)
        navigateBackFromPlayerProfile(in: app)
        element(id.screenSettings, in: app)
        keepScreenshot("iPad prototype – Settings after nested Profile Back", in: app)
        dismissAccountSheet(returningTo: id.screenMessages)
        assertConversationDraftRetained()

        tap(id.profileMessageToolbarEntry(peerID), in: app, matching: .button)
        assertLoadedProfile(named: "hakhoa", in: app)
        openSidebarAccountSheet(id.navigationSettings, title: "Settings")
        element(id.screenSettings, in: app)
        dismissAccountSheet(returningTo: id.screenPlayerProfile)
        assertLoadedProfile(named: "hakhoa", in: app)
        navigateBackFromPlayerProfile(in: app)
        element(id.screenMessages, in: app)
        assertConversationDraftRetained()
        keepScreenshot("iPad prototype – Messages stack and draft after modal visits", in: app)

        selectMainNavigation(id.navigationPublicGames, in: app)
        element(id.screenPublicGames, in: app)
        selectMainNavigation(id.navigationMessages, in: app)
        element(id.screenMessages, in: app)
        assertConversationDraftRetained()

        selectMainNavigation(id.navigationHome, in: app)
        element(id.screenHome, in: app)
        let account = app.buttons[id.accountMenu].firstMatch
        if !account.exists || !account.isHittable {
            let hideSidebar = app.buttons["Hide Sidebar"].firstMatch
            let toggleSidebar = app.buttons["Toggle sidebar"].firstMatch
            tap(hideSidebar.exists ? hideSidebar : toggleSidebar,
                description: "Show the top tab bar and avatar menu", in: app)
        }
        for (identifier, title) in [(id.navigationHome, "Home"),
                                    (id.navigationPublicGames, "Public games"),
                                    (id.navigationMessages, "Messages")] {
            let primary = app.buttons[identifier].firstMatch
            XCTAssertTrue(primary.exists(within: 10),
                          "The top bar must retain an independent \(title) control.")
            XCTAssertTrue(primary.isHittable,
                          "The \(title) control must be visible without opening a group menu.")
        }
        let about = app.buttons[id.navigationAbout].firstMatch
        XCTAssertTrue(about.exists(within: 10) && about.isHittable)
        XCTAssertEqual(about.label, "About")
        tap(about, description: "Open the localized About top tab", in: app)
        element(id.screenAbout, in: app)
        selectMainNavigation(id.navigationHome, in: app)
        element(id.screenHome, in: app)
        keepScreenshot("iPad prototype – independent primary top controls", in: app)
        tap(id.accountMenu, in: app, matching: .button)
        tap(requiredMenuButton(id.accountMenuProfile, title: "Profile", in: app),
            description: "Open avatar Profile sheet", in: app)
        assertLoadedProfile(named: "JuniperStone", isOwnProfile: true, in: app)
        let history = revealProfileControl(id.profileAllHistory, in: app)
        tap(history, description: "Open history inside the Profile sheet", in: app)
        element(id.screenProfileGameHistory, in: app)
        keepScreenshot("iPad prototype – Profile sheet nested game history", in: app)
        backToProfile(from: "Game history", destinationID: id.screenProfileGameHistory, in: app)
        element("account.sheet.done", in: app, matching: .button)
        dismissAccountSheet(returningTo: id.screenHome)

        tap(id.accountMenu, in: app, matching: .button)
        tap(requiredMenuButton(id.accountMenuSettings, title: "Settings", in: app),
            description: "Open avatar Settings sheet", in: app)
        element(id.screenSettings, in: app)
        keepScreenshot("iPad prototype – avatar Settings sheet", in: app)
        dismissAccountSheet(returningTo: id.screenHome)
        #endif
    }

    func testCompactAccountMenuPushesOwnProfileAndOpensSettings() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone,
                      "The avatar account menu uses the compact iPhone layout.")
        let app = launchProfileContent(additionalLaunchArguments: [
            SurroundUITestContract.friendshipLaunchArgument,
        ])
        let account = element(SurroundUITestContract.AccessibilityID.accountMenu, in: app, matching: .button)
        let originalTabCount = app.tabBars.buttons.count
        XCTAssertTrue((account.value as? String ?? "").contains("JuniperStone"),
                      "The avatar menu must announce the current user.")
        tap(account, description: "Open account menu", in: app)
        XCTAssertFalse(menuButton("account.friend-requests", title: "Friend requests", in: app).exists,
                       "The account menu must not offer the removed Friend requests shortcut.")
        requiredMenuButton(SurroundUITestContract.AccessibilityID.accountMenuSettings,
                           title: "Settings", in: app)
        requiredMenuButton(SurroundUITestContract.AccessibilityID.accountMenuLogout,
                           title: "Log out", in: app)
        tap(requiredMenuButton(SurroundUITestContract.AccessibilityID.accountMenuProfile,
                               title: "Profile", in: app), description: "Open own Profile", in: app)
        assertLoadedProfile(named: "JuniperStone", isOwnProfile: true, in: app)
        XCTAssertFalse(app.tabBars.buttons["Profile"].exists,
                       "Opening the own profile must not add a temporary Profile tab.")
        XCTAssertFalse(app.tabBars.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.navigationProfile).firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "profile.friend-requests").firstMatch.exists,
                       "The own profile must not contain the removed incoming-request list.")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "friend-request.profile.")).firstMatch.exists)
        keepScreenshot("Own profile – pushed from the account menu", in: app)
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        XCTAssertEqual(app.tabBars.buttons.count, originalTabCount,
                       "Returning from Profile must preserve the original main navigation tabs.")
        tap(SurroundUITestContract.AccessibilityID.accountMenu, in: app, matching: .button)
        tap(requiredMenuButton(SurroundUITestContract.AccessibilityID.accountMenuSettings,
                               title: "Settings", in: app), description: "Open Settings", in: app)
        let settingsScreen = element(SurroundUITestContract.AccessibilityID.screenSettings, in: app)
        let settingsBar = app.navigationBars["Settings"].firstMatch
        let settingsDone = settingsBar.buttons["Done"].firstMatch
        XCTAssertTrue(settingsDone.exists(within: 10))
        let homeScreen = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.screenHome).firstMatch
        let doneFrameBeforeTap = settingsDone.frame
        func recordSettingsDismissalState(_ phase: String) {
            let state = XCTAttachment(string: """
                Phase: \(phase)
                Settings exists: \(settingsScreen.exists)
                Settings Done exists: \(settingsDone.exists)
                Home exists: \(homeScreen.exists)
                Tap target: Settings navigation bar's Done button
                Done frame before tap: \(doneFrameBeforeTap)
                Done frame center: \(CGPoint(x: doneFrameBeforeTap.midX, y: doneFrameBeforeTap.midY))
                """)
            state.name = "Settings dismissal state – \(phase)"
            state.lifetime = .keepAlways
            add(state)
        }
        recordSettingsDismissalState("before Done")
        tap(settingsDone, description: "Dismiss Settings to return to Home", in: app)
        let settingsDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: settingsScreen
        )
        let dismissalResult = waitWithFinalCheck(for: [settingsDismissed], timeout: stateSettleTimeout)
        recordSettingsDismissalState("after Done wait: \(dismissalResult)")
        if dismissalResult != .completed {
            keepScreenshot("Settings dismissal failed after Done", in: app)
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Accessibility hierarchy – Settings dismissal failed after Done"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertEqual(dismissalResult, .completed, "Done must dismiss Settings and return to Home.")
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        tap(SurroundUITestContract.AccessibilityID.accountMenu, in: app, matching: .button)
        tap(requiredMenuButton(SurroundUITestContract.AccessibilityID.accountMenuLogout,
                               title: "Log out", in: app), description: "Log out from the account menu", in: app)
        let signIn = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Sign in to your OGS account")).firstMatch
        XCTAssertTrue(signIn.exists(within: 10), "Logging out should show the Welcome sign-in action.")
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.navigationMessages).firstMatch.exists,
            "Messages navigation must disappear after logging out.")
        XCTAssertFalse(app.tabBars.buttons["Messages"].exists)
    }

    func testFriendRequestAcceptSynchronizesProfileAndOpponentPicker() {
        let app = launchFriendship()
        let playerID = SurroundUITestContract.friendshipFixtureRequestPlayerIDs[0]
        let username = SurroundUITestContract.friendshipFixtureRequestUsernames[0]
        openFriendshipProfileFromPicker(playerID, username: username, in: app)
        element(SurroundUITestContract.AccessibilityID.profileFriendRequest, in: app)
        tap(SurroundUITestContract.AccessibilityID.friendRequestAccept(playerID), in: app, matching: .button)
        assertFriendshipState("friends", in: app)
        assertFriendRequestRemoved(playerID, in: app)
        keepScreenshot("Friendship – accepted from the sender profile", in: app)
        navigateBackFromPlayerProfile(in: app)

        // Clear the search to prove membership in the picker's friends list,
        // rather than merely finding the same user in cached search results.
        setFriendshipPickerSearch("", in: app)
        let newFriend = elementAfterScrolling(SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID),
                                             in: app, matching: .button)
        scrollIntoTappableArea(newFriend, in: app)
        tap(newFriend, description: "Open the accepted friend from the friends list", in: app)
        assertLoadedProfile(named: username, in: app)
        assertFriendshipState("friends", in: app)
        assertFriendRequestRemoved(playerID, in: app)
    }

    func testFriendRequestRejectionCanCancelNotifyOrStayQuiet() {
        let app = launchFriendship()
        let playerIDs = SurroundUITestContract.friendshipFixtureRequestPlayerIDs
        let usernames = SurroundUITestContract.friendshipFixtureRequestUsernames
        for (index, playerID) in playerIDs.prefix(2).enumerated() {
            openFriendshipProfileFromPicker(playerID, username: usernames[index], in: app)
            let reject = revealProfileControl(SurroundUITestContract.AccessibilityID.friendRequestReject(playerID), in: app)
            let dismissalPoint = popoverDismissalPoint(in: app, navigationTitle: usernames[index])
            tap(reject, description: "Review rejection choices", in: app)
            let confirmation = requiredMenuButton(SurroundUITestContract.AccessibilityID.friendshipRejectNotify,
                                                  title: "Reject and Let Them Know", in: app)
            requiredMenuButton(SurroundUITestContract.AccessibilityID.friendshipRejectQuietly,
                               title: "Reject Quietly", in: app)
            if index == 0 {
                cancelFriendshipConfirmation(in: app, at: dismissalPoint, containing: confirmation,
                                             restoring: SurroundUITestContract.AccessibilityID.screenPlayerProfile)
                XCTAssertTrue(reject.exists, "Cancelling must leave the request available.")
                tap(reject, description: "Reopen rejection choices", in: app)
            }
            tapFriendshipDialogAction(index == 0
                ? SurroundUITestContract.AccessibilityID.friendshipRejectQuietly
                : SurroundUITestContract.AccessibilityID.friendshipRejectNotify,
                title: index == 0 ? "Reject Quietly" : "Reject and Let Them Know", in: app)
            assertFriendshipState("none", in: app)
            assertFriendRequestRemoved(playerID, in: app)
            navigateBackFromPlayerProfile(in: app)
        }
        openFriendshipProfileFromPicker(playerIDs[2], username: usernames[2], in: app)
        element(SurroundUITestContract.AccessibilityID.profileFriendRequest, in: app)
        element(SurroundUITestContract.AccessibilityID.friendRequestAccept(playerIDs[2]), in: app)
        keepScreenshot("Friendship – the unanswered sender still offers its request", in: app)
    }

    func testRemovingFriendUpdatesPickerAndSendingRequestPersistsAcrossNavigation() {
        let app = launchFriendship(scene: .opponentPicker)
        let playerID = SurroundUITestContract.profileFixturePickerFriendID
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID), in: app, matching: .button)
        assertLoadedProfile(named: "BambooPath", in: app)
        let dismissalPoint = popoverDismissalPoint(in: app, navigationTitle: "BambooPath")
        openRemoveFriendConfirmation(in: app)
        let confirmation = requiredMenuButton(SurroundUITestContract.AccessibilityID.friendshipRemoveConfirm,
                                              title: "Remove friend", in: app)
        cancelFriendshipConfirmation(in: app, at: dismissalPoint, containing: confirmation,
                                     restoring: SurroundUITestContract.AccessibilityID.screenPlayerProfile)
        assertFriendshipState("friends", in: app)
        openRemoveFriendConfirmation(in: app)
        tapFriendshipDialogAction(SurroundUITestContract.AccessibilityID.friendshipRemoveConfirm,
                                  title: "Remove friend", in: app)
        assertFriendshipState("none", in: app)
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.screenOpponentPicker, in: app)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID)].exists,
                       "The removed friend must disappear from the picker's friends list.")

        let search = element(SurroundUITestContract.AccessibilityID.opponentSearch, in: app)
        tap(search, description: "Find the former friend", in: app)
        search.typeText("Bamboo\n")
        XCTAssertTrue(waitForValue("Bamboo", in: search, timeout: stateSettleTimeout))
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID), in: app, matching: .button)
        assertLoadedProfile(named: "BambooPath", in: app)
        tap(assertFriendshipState("none", in: app), description: "Send a friend request", in: app)
        XCTAssertFalse(assertFriendshipState("requestSent", in: app).isEnabled,
                       "A sent request must not allow duplicate submissions.")
        navigateBackFromPlayerProfile(in: app)
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID), in: app, matching: .button)
        XCTAssertFalse(assertFriendshipState("requestSent", in: app).isEnabled,
                       "Returning to the profile must retain the pending request.")
        keepScreenshot("Friendship – request sent", in: app)
    }

    func testFriendshipAcceptAndSendFailuresCanRetryWithoutLosingState() {
        let app = launchFriendship(failsOnce: true)
        let playerID = SurroundUITestContract.friendshipFixtureRequestPlayerIDs[0]
        openFriendshipProfileFromPicker(playerID,
                                       username: SurroundUITestContract.friendshipFixtureRequestUsernames[0], in: app)
        let accept = revealProfileControl(SurroundUITestContract.AccessibilityID.friendRequestAccept(playerID), in: app)
        tap(accept, description: "Accept with a simulated connection failure", in: app)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.exists(within: 10))
        tap(alert.buttons["Cancel"].firstMatch, description: "Dismiss the failed acceptance", in: app)
        XCTAssertTrue(accept.exists, "A failed acceptance must preserve its request.")
        XCTAssertTrue(accept.isEnabled, "A failed action must unlock its controls.")
        tap(accept, description: "Accept the retained request", in: app)
        assertFriendshipState("friends", in: app)
        assertFriendRequestRemoved(playerID, in: app)
        navigateBackFromPlayerProfile(in: app)

        openFriendshipProfileFromPicker(SurroundUITestContract.profileFixtureOpponentID,
                                       username: "CopperKoi", in: app)
        tap(assertFriendshipState("none", in: app), description: "Send with a simulated connection failure", in: app)
        retryFriendshipError(in: app)
        XCTAssertFalse(assertFriendshipState("requestSent", in: app).isEnabled)
    }

    func testRemovingFriendFailureCanRetry() {
        let app = launchFriendship(scene: .opponentPicker, failsOnce: true)
        let playerID = SurroundUITestContract.profileFixturePickerFriendID
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID), in: app, matching: .button)
        openRemoveFriendConfirmation(in: app)
        tapFriendshipDialogAction(SurroundUITestContract.AccessibilityID.friendshipRemoveConfirm,
                                  title: "Remove friend", in: app)
        retryFriendshipError(in: app)
        assertFriendshipState("none", in: app)
        navigateBackFromPlayerProfile(in: app)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID)].exists)
    }

    private func launchPendingFriendshipAcceptance() -> XCUIApplication {
        let app = launchFriendship(failsOnce: true, additionalLaunchArguments: [
            SurroundUITestContract.friendshipGatedResponseLaunchArgument,
        ])
        let playerID = SurroundUITestContract.friendshipFixtureRequestPlayerIDs[0]
        let username = SurroundUITestContract.friendshipFixtureRequestUsernames[0]
        openFriendshipProfileFromPicker(playerID, username: username, in: app)
        tap(SurroundUITestContract.AccessibilityID.friendRequestAccept(playerID), in: app, matching: .button)
        element(SurroundUITestContract.AccessibilityID.friendRequestBusy(playerID), in: app)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.friendRequestAccept(playerID)].exists,
                       "Pending acceptance must prevent another submission.")
        let release = element(SurroundUITestContract.AccessibilityID.friendshipReleaseResponse,
                              in: app, matching: .button)
        XCTAssertTrue(waitForValue("held", in: release, timeout: stateSettleTimeout),
                      "The fixture must hold the response before navigating away.")
        XCTAssertTrue(release.isEnabled)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        return app
    }

    private func releaseHeldFriendshipResponse(in app: XCUIApplication) -> XCUIElement {
        let release = element(SurroundUITestContract.AccessibilityID.friendshipReleaseResponse,
                              in: app, matching: .button)
        XCTAssertTrue(waitForValue("held", in: release, timeout: stateSettleTimeout),
                      "The response must remain pending until the destination is visible.")
        tap(release, description: "Deliver the held friendship failure", in: app)
        return release
    }

    func testFriendshipFailureArrivingOnPickerSurvivesProfileReentry() {
        let app = launchPendingFriendshipAcceptance()
        let playerID = SurroundUITestContract.friendshipFixtureRequestPlayerIDs[0]
        let username = SurroundUITestContract.friendshipFixtureRequestUsernames[0]
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.screenOpponentPicker, in: app)
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.screenPlayerProfile).firstMatch.exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let release = releaseHeldFriendshipResponse(in: app)
        XCTAssertTrue(waitForValue("delivered", in: release, timeout: stateSettleTimeout),
                      "The failure must finish on the picker before reopening the sender profile.")
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.screenPlayerProfile).firstMatch.exists)
        XCTAssertFalse(app.alerts.firstMatch.exists,
                       "The closed sender profile must not present an alert over the picker.")
        keepScreenshot("Friendship – failure delivered while the sender profile is closed", in: app)
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID), in: app, matching: .button)
        retryFriendshipError(in: app)
        assertLoadedProfile(named: username, in: app)
        assertFriendshipState("friends", in: app)
        assertFriendRequestRemoved(playerID, in: app)
    }

    func testFriendshipFailureArrivingOnReopenedProfileCanRetry() {
        let app = launchPendingFriendshipAcceptance()
        let playerID = SurroundUITestContract.friendshipFixtureRequestPlayerIDs[0]
        let username = SurroundUITestContract.friendshipFixtureRequestUsernames[0]
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.screenOpponentPicker, in: app)
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID), in: app, matching: .button)
        assertLoadedProfile(named: username, in: app)
        element(SurroundUITestContract.AccessibilityID.friendRequestBusy(playerID), in: app)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.friendRequestAccept(playerID)].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists,
                       "The reopened profile must be visible before the held failure arrives.")
        keepScreenshot("Friendship – reopened sender profile before response delivery", in: app)
        _ = releaseHeldFriendshipResponse(in: app)
        retryFriendshipError(in: app)
        assertFriendshipState("friends", in: app)
        assertFriendRequestRemoved(playerID, in: app)
    }

    func testFriendRequestRemainsUsableInDarkModeAtLargestDynamicType() {
        let app = launchFriendship(additionalLaunchArguments: [
            SurroundUITestContract.appearanceLaunchArgument, "dark",
            "-UIPreferredContentSizeCategoryName",
            UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
        ])
        let playerID = SurroundUITestContract.friendshipFixtureRequestPlayerIDs[0]
        openFriendshipProfileFromPicker(playerID,
                                       username: SurroundUITestContract.friendshipFixtureRequestUsernames[0], in: app)
        let identity = element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        XCTAssertTrue(waitForValue("dark", in: identity, timeout: stateSettleTimeout))
        for identifier in [
            SurroundUITestContract.AccessibilityID.friendRequestReject(playerID),
            SurroundUITestContract.AccessibilityID.friendRequestAccept(playerID),
            SurroundUITestContract.AccessibilityID.profileSelectOpponent,
            SurroundUITestContract.AccessibilityID.profileMessage,
        ] {
            XCTAssertTrue(revealProfileControl(identifier, in: app).isHittable,
                          "Each incoming-request and profile action must remain reachable at the largest text size.")
        }
        keepScreenshot("Friendship – incoming request in dark and largest Dynamic Type", in: app)
        let reject = revealProfileControl(SurroundUITestContract.AccessibilityID.friendRequestReject(playerID), in: app)
        tap(reject, description: "Reject an incoming request at the largest text size", in: app)
        tapFriendshipDialogAction(SurroundUITestContract.AccessibilityID.friendshipRejectQuietly,
                                  title: "Reject Quietly", in: app)
        XCTAssertTrue(assertFriendshipState("none", in: app).isHittable)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.friendRequestAccept(playerID)].exists)
        keepScreenshot("Friendship – Add friend after rejection at the largest text size", in: app)
    }

    func testProfileHistoryAndHeadToHeadUseCorrectPerspective() {
        let app = launchProfileContent()
        openProfileContentFromHome(in: app)
        let summary = revealProfileControl(SurroundUITestContract.AccessibilityID.profileHeadToHeadSummary, in: app)
        let summaryText = summary.label + " " + (summary.value as? String ?? "")
        for total in ["14", "9", "1"] {
            XCTAssertTrue(summaryText.contains(total), "Head-to-head must display server totals, independently of its five recent results.")
        }
        let historyIDs = SurroundUITestContract.profileFixtureHistoryGameIDs
        for (gameID, result) in zip(historyIDs, ["Win", "Loss", "Draw", "Win", "Loss"]) {
            let recent = element(SurroundUITestContract.AccessibilityID.profileHeadToHeadRecent(gameID), in: app)
            XCTAssertTrue((recent.label + " " + (recent.value as? String ?? "")).contains(result),
                          "Recent results must use the signed-in viewer's perspective.")
        }
        keepScreenshot("Profile – viewer-relative head-to-head", in: app)
        #if targetEnvironment(macCatalyst)
        let previewCount = 8
        #else
        let previewCount = UIDevice.current.userInterfaceIdiom == .phone ? 2 : 4
        #endif
        _ = revealProfileControl(SurroundUITestContract.AccessibilityID.profileHistoryGame(historyIDs[0]), in: app)
        for gameID in historyIDs.prefix(previewCount) {
            element(SurroundUITestContract.AccessibilityID.profileHistoryGame(gameID), in: app)
        }
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.profileHistoryGame(historyIDs[previewCount])).firstMatch.exists,
            "The profile history preview must stop at \(previewCount) games.")
        let history = revealProfileControl(SurroundUITestContract.AccessibilityID.profileAllHistory, in: app)
        tap(history, description: "See the player's complete game history", in: app)
        element(SurroundUITestContract.AccessibilityID.screenProfileGameHistory, in: app)
        let generalFirst = element(SurroundUITestContract.AccessibilityID.profileHistoryGame(historyIDs[0]), in: app)
        XCTAssertTrue(generalFirst.label.contains("Lost"), "General history must use CopperKoi's result, not the viewer's win.")
        XCTAssertTrue(generalFirst.label.contains("You"), "The signed-in player must use the You identity in another player's history.")
        XCTAssertFalse(generalFirst.label.contains("JuniperStone"), "The self-opponent row should not replace You with the signed-in username.")
        elementAfterScrolling(SurroundUITestContract.AccessibilityID.profileHistoryGame(historyIDs.last!), in: app)
        backToProfile(from: "Game history", destinationID: SurroundUITestContract.AccessibilityID.screenProfileGameHistory, in: app)
        let headToHeadHistory = revealProfileControl(SurroundUITestContract.AccessibilityID.profileHeadToHeadHistory, in: app)
        XCTAssertTrue(headToHeadHistory.label.contains("See all games"))
        XCTAssertFalse(headToHeadHistory.label.contains("24"),
                       "The filtered history link must not imply its feed has the server record's total number of games.")
        tap(headToHeadHistory, description: "Open history against this player", in: app)
        element(SurroundUITestContract.AccessibilityID.screenProfileGameHistory, in: app)
        let filteredFirst = element(SurroundUITestContract.AccessibilityID.profileHistoryGame(historyIDs[0]), in: app)
        XCTAssertTrue(filteredFirst.label.contains("Won"), "Head-to-head history must agree with the viewer's record.")
        XCTAssertTrue(filteredFirst.label.contains("CopperKoi"))
        elementAfterScrolling(SurroundUITestContract.AccessibilityID.profileHistoryGame(historyIDs.last!), in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.profileHistoryGame(historyIDs[5])).firstMatch.exists,
            "The filtered history must exclude CopperKoi's game against a different player.")
    }

    func testHistoryKeepsResultsWhenOneBoardPreviewIsUnavailable() {
        let app = launchProfileContent(additionalLaunchArguments: [
            SurroundUITestContract.historyPreviewUnavailableLaunchArgument,
        ])
        openProfileContentFromHome(in: app)
        let ids = SurroundUITestContract.profileFixtureHistoryGameIDs
        let firstID = SurroundUITestContract.AccessibilityID.profileHistoryGame(ids[0])
        let secondID = SurroundUITestContract.AccessibilityID.profileHistoryGame(ids[1])
        let first = revealProfileControl(firstID, in: app)
        #if targetEnvironment(macCatalyst)
        // The Mac table never requests a replay. All metadata, including
        // Rapid and the player's stone, comes from the surviving listing.
        XCTAssertTrue(first.label.contains("Rapid"))
        XCTAssertTrue(first.label.contains("Black"))
        XCTAssertFalse(first.label.contains("Loading board"))
        XCTAssertFalse(first.label.contains("Board unavailable"))
        #else
        let previewFailed = NSPredicate(format: "label CONTAINS %@", "Board unavailable")
        XCTAssertEqual(waitWithFinalCheck(for: [XCTNSPredicateExpectation(predicate: previewFailed, object: first)],
                                          timeout: stateSettleTimeout), .completed)
        XCTAssertTrue(first.label.contains("Board unavailable"),
                      "The row must distinguish a missing replay from an empty final board.")
        #endif
        XCTAssertTrue(first.label.contains("Lost"))
        XCTAssertTrue(first.label.contains("by resignation"))
        let second = revealProfileControl(secondID, in: app)
        XCTAssertTrue(second.label.contains("Won"))
        XCTAssertFalse(second.label.contains("Board unavailable"))
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.gameHistoryError).firstMatch.exists,
            "One replay failure must not mark the successful history listing as failed.")
        keepScreenshot("Profile history – one unavailable board retains valid results", in: app)

        tap(revealProfileControl(SurroundUITestContract.AccessibilityID.profileHeadToHeadHistory, in: app),
            description: "Open head-to-head history with one unavailable replay", in: app)
        let filtered = element(firstID, in: app)
        XCTAssertTrue(filtered.label.contains("Won"), "The listing keeps the viewer's head-to-head perspective.")
        XCTAssertTrue(filtered.label.contains("CopperKoi"))
        #if targetEnvironment(macCatalyst)
        XCTAssertTrue(filtered.label.contains("Rapid"))
        XCTAssertTrue(filtered.label.contains("White"))
        #else
        XCTAssertTrue(filtered.label.contains("Board unavailable"))
        #endif
        elementAfterScrolling(SurroundUITestContract.AccessibilityID.profileHistoryGame(ids.last!), in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.gameHistoryError).firstMatch.exists)
        keepScreenshot("Head-to-head history – remaining pages survive a preview failure", in: app)

        backToProfile(from: "Game history", destinationID: SurroundUITestContract.AccessibilityID.screenProfileGameHistory, in: app)
        tap(revealProfileControl(SurroundUITestContract.AccessibilityID.profileAllHistory, in: app),
            description: "Reopen general history after preview demand was cancelled", in: app)
        let reopened = element(firstID, in: app)
        XCTAssertTrue(reopened.label.contains("Lost"))
        #if targetEnvironment(macCatalyst)
        XCTAssertTrue(reopened.label.contains("Rapid"))
        XCTAssertTrue(reopened.label.contains("Black"))
        #else
        XCTAssertTrue(reopened.label.contains("Board unavailable"))
        #endif
        elementAfterScrolling(SurroundUITestContract.AccessibilityID.profileHistoryGame(ids.last!), in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.gameHistoryError).firstMatch.exists)
    }

    func testShortProfileHistoryDoesNotOfferRedundantSeeAll() {
        let app = launchProfileContent(additionalLaunchArguments: [
            SurroundUITestContract.profileShortHistoryLaunchArgument,
        ])
        openProfileContentFromHome(in: app)
        let historyIDs = SurroundUITestContract.profileFixtureHistoryGameIDs
        for gameID in historyIDs.prefix(2) {
            _ = revealProfileControl(SurroundUITestContract.AccessibilityID.profileHistoryGame(gameID), in: app)
        }
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.profileHistoryGame(historyIDs[2])).firstMatch.exists)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileAllHistory].exists,
                       "When every finished game is already in the preview, neither phone nor wide layouts should offer See all games.")
        keepScreenshot("Profile history – complete two-game preview", in: app)
    }

    func testProfileRatingsCategoriesAndPreferencePersistence() {
        let app = launchProfileContent()
        openProfileContentFromHome(in: app)
        for category in ["overall", "19x19", "13x13", "9x9", "blitz", "live", "correspondence"] {
            let identifier = SurroundUITestContract.AccessibilityID.profileRatingCategory(category)
            element(identifier, in: app)
            XCTAssertFalse(app.buttons[identifier].exists, "Rating categories are display-only cells.")
        }
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "profile.rating-headline").firstMatch.exists,
                       "The category table must not repeat a large selected-category headline.")
        let nine = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("9x9"), in: app)
        XCTAssertTrue((nine.value as? String ?? "").contains("Provisional"), "A category at deviation 160 is provisional even with a stable overall rating.")
        XCTAssertTrue((nine.value as? String ?? "").contains("Likely range"))
        XCTAssertFalse((nine.value as? String ?? "").contains("±"))
        let overall = element(SurroundUITestContract.AccessibilityID.profileRatingCategory("overall"), in: app)
        XCTAssertFalse((overall.value as? String ?? "").contains("Provisional"))
        let key = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingKey, in: app)
        XCTAssertEqual(key.label, "? means provisional — the range shows the likely rank.")
        keepScreenshot("Profile ratings – seven display-only rank categories", in: app)

        _ = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingMode, in: app)
        selectSegment(at: 1, in: SurroundUITestContract.AccessibilityID.profileRatingMode, app: app)
        XCTAssertTrue((nine.value as? String ?? "").contains("1650"))
        XCTAssertTrue((nine.value as? String ?? "").contains("±160"))
        XCTAssertTrue((nine.value as? String ?? "").contains("Provisional"),
                      "The numeric provisional state must be explicit to VoiceOver independently of gray text.")
        XCTAssertTrue((overall.value as? String ?? "").contains("1875"), "The switch updates every category.")
        let correspondence = element(SurroundUITestContract.AccessibilityID.profileRatingCategory("correspondence"), in: app)
        XCTAssertTrue((correspondence.value as? String ?? "").contains("1950"))
        XCTAssertTrue(key.label.contains("Gray ratings are provisional"))
        let thirteen = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("13x13"), in: app)
        XCTAssertEqual(thirteen.value as? String, "No rated games")
        keepScreenshot("Profile ratings – all numeric categories and missing 13×13", in: app)

        navigateBackFromPlayerProfile(in: app)
        openProfileContentFromHome(in: app)
        let mode = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingMode, in: app)
        XCTAssertTrue(mode.buttons.element(boundBy: 1).isSelected, "The Rank/Rating preference must survive reopening a profile.")
        XCTAssertTrue((element(SurroundUITestContract.AccessibilityID.profileRatingCategory("overall"), in: app).value as? String ?? "").contains("1875"))
        XCTAssertTrue((element(SurroundUITestContract.AccessibilityID.profileRatingCategory("9x9"), in: app).value as? String ?? "").contains("1650"))
    }

    private func openProfileFromSettings(in app: XCUIApplication) {
        #if targetEnvironment(macCatalyst)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        openMacSettings(in: app)
        selectMacSettingsTab("Account", in: app)
        click(element(SurroundUITestContract.AccessibilityID.profileSettingsEntry, in: app), name: "Profile")
        #else
        tap(SurroundUITestContract.AccessibilityID.profileSettingsEntry, in: app)
        #endif
    }

    private func returnToSettings(in app: XCUIApplication) {
        #if targetEnvironment(macCatalyst)
        let done = element("settings.mac.done", in: app)
        click(done, name: "Done")
        XCTAssertTrue(pollUntil(timeout: 10) { !done.exists })
        #else
        navigateBackFromPlayerProfile(in: app)
        #endif
    }

    func testOwnProfileOmitsOpponentSectionsAndHonorsHiddenRatings() {
        let app = launchProfileContent(scene: .settings)
        openProfileFromSettings(in: app)
        assertLoadedProfile(named: "JuniperStone", isOwnProfile: true, in: app)
        element(SurroundUITestContract.AccessibilityID.profileRatings, in: app)
        let key = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingKey, in: app)
        XCTAssertEqual(key.label, "? means provisional — the range shows the likely rank.",
                       "The provisional legend must also read naturally on the signed-in player's own Profile.")
        keepScreenshot("Own profile – supporter identity and section margins", in: app)
        for identifier in [SurroundUITestContract.AccessibilityID.profileActiveGames,
                           SurroundUITestContract.AccessibilityID.profileHeadToHead] {
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier: identifier).firstMatch.exists)
        }
        _ = revealProfileControl(SurroundUITestContract.AccessibilityID.profileAllHistory, in: app)
        keepScreenshot("Own profile – ratings and game history", in: app)
        returnToSettings(in: app)
        #if targetEnvironment(macCatalyst)
        selectMacSettingsTab("Appearance", in: app)
        let hideRatings = element("settings.mac.hideRatings", in: app)
        let settings = app.windows.matching(NSPredicate(format: "title == %@", "Settings")).firstMatch
        for _ in 0..<4 where !settings.frame.contains(hideRatings.frame) {
            settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                .scroll(byDeltaX: 0, deltaY: -200)
        }
        XCTAssertTrue(settings.frame.contains(hideRatings.frame))
        hideRatings.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -25, dy: 0)).click()
        selectMacSettingsTab("Account", in: app)
        click(element(SurroundUITestContract.AccessibilityID.profileSettingsEntry, in: app), name: "Profile")
        #else
        let settings = element(SurroundUITestContract.AccessibilityID.screenSettings,
                               in: app, matching: .scrollView)
        let hideRatings = settings.switches["Hide ranks and ratings"].firstMatch
        XCTAssertTrue(hideRatings.exists(within: 10))
        // Settings' visible part: below its bar, above the bottom chrome, or
        // 100 pt up from the window's bottom where none is measured.
        func settingsViewport() -> CGRect {
            let window = app.windows.firstMatch.frame
            let scroll = settings.frame.intersection(window)
            let barBottom = app.navigationBars.allElementsBoundByIndex
                .filter { $0.exists && $0.frame.intersects(scroll) }
                .map { $0.frame.maxY }.max() ?? scroll.minY
            let top = max(scroll.minY, barBottom) + 8
            let bottom = min(scroll.maxY, bottomChromeTop(over: scroll, in: app) ?? window.maxY - 100)
            return CGRect(x: scroll.minX + 8, y: top, width: scroll.width - 16,
                          height: max(0, bottom - top))
        }
        for _ in 0..<4 {
            let viewport = settingsViewport()
            XCTAssertFalse(viewport.isEmpty, "Settings must expose a visible content viewport.")
            guard !viewport.isEmpty else { return }
            let frame = hideRatings.frame
            if viewport.contains(frame) && hideRatings.isHittable { break }
            // Settings is a centered 600pt pane on iPad. App-wide swipes
            // can miss it and leave this real control below the display.
            let delta = frame.midY - viewport.midY
            let distance = min(abs(delta), viewport.height * 0.6)
            let startY = delta >= 0 ? viewport.maxY : viewport.minY
            let origin = settings.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(
                dx: viewport.midX - settings.frame.minX, dy: startY - settings.frame.minY
            ))
            let end = origin.withOffset(CGVector(
                dx: viewport.midX - settings.frame.minX,
                dy: startY + (delta >= 0 ? -distance : distance) - settings.frame.minY
            ))
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: .default, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(settingsViewport().contains(hideRatings.frame),
                      "The hide-ratings control must be visible before changing it.")
        XCTAssertTrue(waitUntilHittable(hideRatings, timeout: 10))
        setSwitch(hideRatings, to: "1", description: "Hide ranks and ratings")
        XCTAssertTrue(waitForValue("1", in: hideRatings, timeout: stateSettleTimeout))
        let profileEntry = element(SurroundUITestContract.AccessibilityID.profileSettingsEntry, in: app)
        scrollIntoTappableArea(profileEntry, in: app)
        tap(profileEntry, description: "Reopen own profile with ratings hidden", in: app)
        #endif
        assertLoadedProfile(named: "JuniperStone", isOwnProfile: true, in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.profileRatings).firstMatch.exists,
            "Hide ranks and ratings must remove the entire rating section.")
        element(SurroundUITestContract.AccessibilityID.profileEdit, in: app)
        element(SurroundUITestContract.AccessibilityID.profileGameHistory, in: app)
    }

    func testProfileRatingsRemainUsableInDarkModeAtLargestDynamicType() {
        let app = launchProfileContent(scene: .settings, additionalLaunchArguments: [
            SurroundUITestContract.appearanceLaunchArgument, "dark",
            "-UIPreferredContentSizeCategoryName",
            UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
        ])
        openProfileFromSettings(in: app)
        let identity = element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        XCTAssertTrue(app.navigationBars["Profile"].exists(within: 10), "The own-profile title remains Profile.")
        XCTAssertTrue(waitForValue("dark", in: identity, timeout: stateSettleTimeout))
        keepScreenshot("Own profile – supporter identity in dark and largest Dynamic Type", in: app)
        let provisional = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("9x9"), in: app)
        XCTAssertTrue((provisional.value as? String ?? "").contains("Provisional"))
        XCTAssertTrue((provisional.value as? String ?? "").contains("Likely range"))
        XCTAssertFalse((provisional.value as? String ?? "").contains("±"))
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileRatingCategory("9x9")].exists)
        let thirteen = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("13x13"), in: app)
        XCTAssertGreaterThan(thirteen.frame.minY, provisional.frame.minY,
                             "Accessibility sizes show one category per row.")
        XCTAssertEqual(thirteen.value as? String, "No rated games")
        keepScreenshot("Profile ratings – dark and largest Dynamic Type rank rows", in: app)

        _ = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingMode, in: app)
        selectSegment(at: 1, in: SurroundUITestContract.AccessibilityID.profileRatingMode, app: app)
        let numericProvisional = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("9x9"), in: app)
        XCTAssertTrue((numericProvisional.value as? String ?? "").contains("1650"))
        XCTAssertTrue((numericProvisional.value as? String ?? "").contains("Provisional"))
        let missing = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("13x13"), in: app)
        XCTAssertEqual(missing.value as? String, "No rated games")
        let correspondence = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("correspondence"), in: app)
        XCTAssertTrue((correspondence.value as? String ?? "").contains("1950"))
        XCTAssertEqual(correspondence.label, "Correspondence", "Category names must retain their full label.")
        _ = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingKey, in: app)
        keepScreenshot("Profile ratings – dark and largest Dynamic Type numeric rows", in: app)
        _ = revealProfileControl(SurroundUITestContract.AccessibilityID.profileHistoryGame(
            SurroundUITestContract.screenshotHistoryGameIDs[0]), in: app)
        keepScreenshot("Profile history – dark and largest Dynamic Type", in: app)
    }

    func testEmptyProfileSectionsAndIndependentCategoryRating() {
        let app = launchProfileContent(scene: .opponentPicker)
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(
            SurroundUITestContract.profileFixturePickerFriendID), in: app, matching: .button)
        assertLoadedProfile(named: "BambooPath", in: app)
        for message in ["No active games", "No games together yet", "No finished games yet"] {
            XCTAssertTrue(app.staticTexts[message].firstMatch.exists(within: 10),
                          "An empty section must have a clear explanation: \(message).")
        }
        let overall = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("overall"), in: app)
        XCTAssertTrue((overall.value as? String ?? "").contains("Provisional"))
        let live = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("live"), in: app)
        XCTAssertFalse((live.value as? String ?? "").contains("Provisional"),
                       "A stable category must remain stable when the overall rating is provisional.")
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileRatingCategory("live")].exists)
        XCTAssertTrue((live.value as? String ?? "").contains("±"))
        keepScreenshot("Profile – stable category despite provisional overall", in: app)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileAllHistory].exists,
                       "An empty preview should not offer a redundant See all games action.")
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.screenOpponentPicker, in: app)
        assertNotSelected(SurroundUITestContract.AccessibilityID.opponentSelection(
            SurroundUITestContract.profileFixturePickerFriendID), in: app)
    }

    func testProfileSectionFailuresPreserveIdentityRatingsAndActions() {
        let app = launchProfileContent(scene: .activeGameBoard, additionalLaunchArguments: [
            SurroundUITestContract.profileSectionsUnavailableLaunchArgument,
        ])
        tap(SurroundUITestContract.AccessibilityID.profileBannerAvatarEntry(
            SurroundUITestContract.profileFixtureOpponentID), in: app, matching: .button)
        assertLoadedProfile(named: "CopperKoi", in: app)
        element(SurroundUITestContract.AccessibilityID.profileChallenge, in: app)
        element(SurroundUITestContract.AccessibilityID.profileMessage, in: app)
        element(SurroundUITestContract.AccessibilityID.profileRatings, in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.profileError).firstMatch.exists,
            "An unavailable section must not replace the loaded profile with a whole-page error.")
        for message in ["Couldn’t load active games", "Couldn’t load head-to-head record", "Couldn’t load game history"] {
            XCTAssertTrue(app.staticTexts[message].firstMatch.exists(within: 10),
                          "Missing section data must report its own error: \(message).")
        }
        let nine = revealProfileControl(SurroundUITestContract.AccessibilityID.profileRatingCategory("9x9"), in: app)
        let categoryValue = nine.value as? String
        XCTAssertTrue((categoryValue ?? "").contains("Provisional"))
        for retryID in [SurroundUITestContract.AccessibilityID.profileHeadToHeadRetry,
                        SurroundUITestContract.AccessibilityID.profileActiveGamesRetry,
                        SurroundUITestContract.AccessibilityID.gameHistoryRetry] {
            let retry = revealProfileControl(retryID, in: app)
            tap(retry, description: "Retry the failed profile section", in: app)
            element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
                SurroundUITestContract.AccessibilityID.profileLoading).firstMatch.exists,
                "A section retry must retain the loaded profile instead of restarting its page load.")
            XCTAssertEqual(nine.value as? String, categoryValue,
                           "A section retry must preserve the category's displayed rating.")
            element(SurroundUITestContract.AccessibilityID.profileChallenge, in: app)
            element(SurroundUITestContract.AccessibilityID.profileMessage, in: app)
        }
        element(SurroundUITestContract.AccessibilityID.gameHistoryError, in: app)
        keepScreenshot("Profile – independent section errors retain useful content", in: app)
        _ = revealProfileControl(SurroundUITestContract.AccessibilityID.profileMessage, in: app)
        tap(SurroundUITestContract.AccessibilityID.profileMessage, in: app)
        element(SurroundUITestContract.AccessibilityID.profileConversation, in: app)
        backToProfile(from: "CopperKoi", destinationID: SurroundUITestContract.AccessibilityID.profileConversation, in: app)
        assertLoadedProfile(named: "CopperKoi", in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.profileConversation).firstMatch.exists,
            "Returning from Message must reveal the retained profile, not an unrelated history screen.")
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(
            SurroundUITestContract.screenshotPrimaryGameID), in: app)
    }

    #if targetEnvironment(macCatalyst)
    private func launchMacProfileHome() -> XCUIApplication {
        typealias Contract = SurroundUITestContract
        return launchMac([
            Contract.compatibilityScreenshotLaunchArgument,
            Contract.compatibilitySceneLaunchArgument, Contract.CompatibilityScene.home.rawValue,
            Contract.profileContentLaunchArgument,
        ], size: CGSize(width: 1200, height: 760))
    }

    func testMacSettingsHistoryKeepsTheOriginalGameAndReusesItsOwnWindow() throws {
        typealias Contract = SurroundUITestContract
        let ids = Contract.AccessibilityID.self
        let app = launchMacProfileHome()
        let primary = Contract.screenshotPrimaryGameID
        let finished = try XCTUnwrap(Contract.screenshotHistoryGameIDs.first)
        XCTAssertNotEqual(primary, finished)
        click(element(ids.homeGame(primary), in: app), name: "Open a live board")
        element(ids.gameDetail(primary), in: app)
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let original = scenes.containing(.any, identifier: ids.gameDetail(primary))
        let history = scenes.containing(.any, identifier: ids.gameDetail(finished))

        for _ in 0..<2 {
            openMacSettings(in: app)
            selectMacSettingsTab("Account", in: app)
            click(element(ids.profileSettingsEntry, in: app), name: "Profile")
            assertLoadedProfile(named: "JuniperStone", isOwnProfile: true, in: app)
            let row = revealProfileControl(ids.profileHistoryGame(finished), in: app)
            click(row, name: "Open the finished game from Settings")
            XCTAssertTrue(pollUntil(timeout: 12) { original.count == 1 && history.count == 1 })
            XCTAssertTrue(pollUntil(timeout: 6) { !app.buttons["settings.mac.done"].firstMatch.exists })
        }
        keepWindowScreenshots("Settings history and the original board", in: app)
        // The window count alone would also pass if the second pick just
        // dismissed the profile. Close must go to the reused history board.
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { history.count == 0 && original.count == 1 },
                      "The second history pick should bring its game to the front.")
    }

    func testMacBackAndProfileGamePicksStayWithTheirGameWindow() throws {
        typealias Contract = SurroundUITestContract
        let ids = Contract.AccessibilityID.self
        let app = launchMacProfileHome()
        let game = Contract.screenshotPrimaryGameID
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let home = scenes.containing(.any, identifier: ids.screenHome)
        let board = scenes.containing(.any, identifier: ids.gameDetail(game))
        let profile = scenes.containing(.any, identifier: ids.profileLoaded)
        let row = element(ids.homeGame(game), in: app)
        center(of: row).rightClick()
        requiredMenuButton(ids.gameMenuWindow(game), title: "Open in New Window", in: app).click()
        XCTAssertTrue(pollUntil(timeout: 12) { scenes.count == 2 && home.count == 1 && board.count == 1 })
        let avatar = app.buttons[ids.profileBannerAvatarEntry(Contract.profileFixtureOpponentID)].firstMatch
        click(avatar, name: "Open CopperKoi’s profile")
        assertLoadedProfile(named: "CopperKoi", in: app)
        app.typeKey("[", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) {
            scenes.count == 2 && home.count == 1 && profile.count == 0 && board.count == 1
        })
        click(avatar, name: "Reopen CopperKoi’s profile after Back")
        assertLoadedProfile(named: "CopperKoi", in: app)
        app.typeKey("o", modifierFlags: [.command])
        let link = app.textFields["game.link.input"].firstMatch
        XCTAssertTrue(link.exists(within: 5))
        link.typeText("https://online-go.com/game/\(game)")
        let reveal = app.buttons["game.link.open"].firstMatch
        XCTAssertTrue(pollUntil(timeout: 5) { reveal.exists && reveal.isEnabled })
        reveal.click()
        XCTAssertTrue(pollUntil(timeout: 8) {
            scenes.count == 2 && home.count == 1 && profile.count == 0 && board.count == 1
        })
        click(avatar, name: "Reopen CopperKoi’s profile after opening a link")
        assertLoadedProfile(named: "CopperKoi", in: app)
        let related = try XCTUnwrap(Contract.profileFixtureActiveGameIDs.first)
        let other = scenes.containing(.any, identifier: ids.gameDetail(related))
        let active = revealProfileControl(ids.profileActiveGame(related), in: app)
        click(active, name: "Open another game from a dedicated window")
        XCTAssertTrue(pollUntil(timeout: 12) {
            scenes.count == 3 && home.count == 1 && profile.count == 1 && other.count == 1
        })
        keepWindowScreenshots("A related game leaves Home and the player profile in place", in: app)
    }
    #endif

    func testGameRowOpenActionsKeepHomeAsTheOrigin() throws {
        #if !targetEnvironment(macCatalyst)
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Mac and iPad row actions")
        #endif
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchProfileContent()
        let gameID = Contract.screenshotPrimaryGameID
        let row = elementAfterScrolling(id.homeGame(gameID), in: app)
        let open = openProfileContextMenu(for: row, expecting: id.gameMenuOpen(gameID),
                                          title: "Open game", in: app)
        XCTAssertTrue(menuButton(id.gameMenuBrowser(gameID), title: "Open in browser", in: app).exists)
        XCTAssertTrue(menuButton(id.profileGameMenuEntry(gameID, Contract.profileFixtureOpponentID),
                                 title: "View Profile", in: app).exists)
        tap(open, description: "Open this game from its context menu", in: app)
        element(id.gameDetail(gameID), in: app)
        #if targetEnvironment(macCatalyst)
        goBack(in: app)
        #else
        let back = try XCTUnwrap(backButtonOfPushedScreen(in: app))
        tap(back, description: "Return to Home", in: app)
        #endif
        element(id.screenHome, in: app)
        XCTAssertTrue(row.exists(within: 5))
    }

    func testHomeGameMenusOpenOpponentProfilesWithoutOpeningGames() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ])
        let games = [
            (SurroundUITestContract.screenshotPrimaryGameID,
             SurroundUITestContract.AccessibilityID.homeGame(SurroundUITestContract.screenshotPrimaryGameID),
             SurroundUITestContract.profileFixtureOpponentID, "CopperKoi"),
            (SurroundUITestContract.screenshotHistoryGameIDs[0],
             SurroundUITestContract.AccessibilityID.homeHistoryGame(SurroundUITestContract.screenshotHistoryGameIDs[0]),
             851_001, "CedarWave"),
        ]
        for (gameID, rowID, playerID, username) in games {
            let row = elementAfterScrolling(rowID, in: app)
            let profileAction = openProfileContextMenu(
                for: row,
                expecting: SurroundUITestContract.AccessibilityID.profileGameMenuEntry(gameID, playerID),
                in: app
            )
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
                SurroundUITestContract.AccessibilityID.profileGameMenuEntry(
                    gameID, SurroundUITestContract.profileFixtureOwnerID
                )
            ).firstMatch.exists, "Game menus should offer the opponent, excluding the viewer.")
            tap(profileAction, description: "View \(username)'s profile", in: app)
            assertLoadedProfile(named: username, in: app)
            navigateBackFromPlayerProfile(in: app)
            element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
            XCTAssertTrue(row.exists)
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
                SurroundUITestContract.AccessibilityID.gameDetail(gameID)
            ).firstMatch.exists, "Opening the context-menu profile must not also open the game.")
        }
    }

    func testGameHistoryMenuOpensOpponentProfile() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameHistory.rawValue,
        ])
        let gameID = SurroundUITestContract.screenshotHistoryGameIDs[0]
        let row = element(SurroundUITestContract.AccessibilityID.homeHistoryGame(gameID), in: app)
        tap(openProfileContextMenu(
            for: row,
            expecting: SurroundUITestContract.AccessibilityID.profileGameMenuEntry(gameID, 851_001),
            in: app
        ), description: "View the historical opponent's profile", in: app)
        assertLoadedProfile(named: "CedarWave", in: app)
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.screenGameHistory, in: app)
        XCTAssertTrue(row.exists)
        // A normal row tap must keep its existing game-navigation behavior.
        tap(row, description: "Open the historical game", in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(gameID), in: app)
    }

    func testPublicGameMenuOffersBothPlayers() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.publicGames.rawValue,
        ])
        let gameID = SurroundUITestContract.screenshotPublicGameID
        let row = element(SurroundUITestContract.AccessibilityID.publicGame(gameID), in: app)
        for (playerID, username) in [(901_001, "MapleLeaf"), (901_002, "SilverPine")] {
            openProfileContextMenu(
                for: row,
                expecting: SurroundUITestContract.AccessibilityID.profileGameMenuEntry(gameID, 901_001),
                in: app
            )
            // The shared title is intentionally identical. Resolve by player
            // ID so this proves that each item selects its own participant.
            let black = element(SurroundUITestContract.AccessibilityID.profileGameMenuEntry(gameID, 901_001), in: app)
            let white = element(SurroundUITestContract.AccessibilityID.profileGameMenuEntry(gameID, 901_002), in: app)
            XCTAssertTrue(black.exists && white.exists)
            if playerID == 901_001 {
                keepScreenshot("Public game – profile actions for both players", in: app)
            }
            tap(element(
                SurroundUITestContract.AccessibilityID.profileGameMenuEntry(gameID, playerID), in: app
            ), description: "View \(username)'s profile", in: app)
            assertLoadedProfile(named: username, in: app)
            navigateBackFromPlayerProfile(in: app)
            element(SurroundUITestContract.AccessibilityID.screenPublicGames, in: app)
            XCTAssertTrue(row.exists)
        }
        tap(row, description: "Open the public game normally", in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(gameID), in: app)
    }

    /// Catalyst exposes a sheet heading and Back button, while the
    /// mobile profile pushes a navigation bar above the challenge list.
    private func returnFromChallengeProfile(_ username: String, in app: XCUIApplication) {
        #if targetEnvironment(macCatalyst)
        let header = element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        XCTAssertTrue(header.staticTexts.matching(NSPredicate(
            format: "label == %@ OR label BEGINSWITH %@", username, username + " ["
        )).firstMatch.exists(within: 10))
        let back = element("BackButton", in: app, matching: .button)
        let titles = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ OR title == %@", username, username
        ))
        let titleRow = back.frame
        XCTAssertTrue(titles.allElementsBoundByIndex.contains {
            !$0.frame.isEmpty && (titleRow.minY...titleRow.maxY).contains($0.frame.midY)
        }, "The sheet title should identify the player next to Back.")
        tap(back, description: "Return to Open Challenges", in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !header.exists })
        #else
        assertLoadedProfile(named: username, in: app)
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.screenOpenChallenges, in: app)
        #endif
    }

    private func revealOpenChallenge(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        #if targetEnvironment(macCatalyst)
        // The Mac list exposes the cards directly, including pop-up
        // buttons, without a named scroll view around them.
        let control = element(identifier, in: app)
        scrollIntoTappableArea(control, in: app)
        #else
        let list = app.scrollViews[SurroundUITestContract.AccessibilityID.screenOpenChallenges].firstMatch
        XCTAssertTrue(list.exists(within: 10))
        let control = list.buttons[identifier].firstMatch
        XCTAssertTrue(control.exists(within: 10))
        if app.frame.height < 420 {
            // Keep the search banner and pickers in the scrollable content.
            // Pinning all three left only 180 pt for the list on iPhone.
            XCTAssertGreaterThan(list.frame.height, app.frame.height * 0.65)
        }
        let center = CGVector(dx: 0.5, dy: 0.5)
        for _ in 0..<10 {
            // The modal covers Home's tab bar. Drag the actual list, not
            // the middle of the app or the team's horizontal avatar strip.
            let safe = list.frame.intersection(app.frame).insetBy(dx: 0, dy: 16)
            if control.isHittable && safe.contains(control.frame) { return control }
            guard dragScrollView(
                list, axis: .vertical, targetFrame: control.frame,
                containerFrame: safe, interactionPoint: center,
                dragStartPoint: CGPoint(x: safe.midX, y: safe.midY),
                dragVelocity: .default, dragHoldDuration: 0.15
            ) else { break }
        }
        #endif
        XCTAssertTrue(control.isHittable, "Expected \(identifier) in the challenge list.")
        return control
    }

    private func assertOpenChallengeAction(_ name: String, host: String, in app: XCUIApplication) {
        // Check the exact challenge from the profile. Another row may also
        // have an Accept or Join button. Never press either during this test.
        let action = app.buttons.matching(NSPredicate(
            format: "(label == %@ OR title == %@) AND value BEGINSWITH %@",
            name, name, host
        )).firstMatch
        XCTAssertTrue(action.exists(within: 5), "\(name) should identify \(host) after navigation.")
        let summary = action.value as? String ?? ""
        XCTAssertTrue(summary.contains("19×19"), summary)
        XCTAssertTrue(summary.contains("Simple"), summary)
    }

    func testChallengeIdentityOpensProfileWithoutAccepting() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.openChallenges.rawValue,
        ])
        let entryID = SurroundUITestContract.AccessibilityID.profileChallengeEntry(91_001, 801_001)
        let entry = revealOpenChallenge(entryID, in: app)
        keepScreenshot("Challenge card – compact profile target", in: app)
        tap(entry, description: "View the challenger", in: app)
        returnFromChallengeProfile("BambooPath", in: app)
        element(entryID, in: app, matching: .button)
        assertOpenChallengeAction("Accept", host: "BambooPath", in: app)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    #if targetEnvironment(macCatalyst)
    func testMacRengoPlayerNameOpensProfileWithoutTeamActions() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.rengoOpenChallenges.rawValue,
        ])
        let playerID = 802_019
        let challengeID = 92_019
        let entry = SurroundUITestContract.AccessibilityID.profileRengoEntry(challengeID, playerID)
        let menu = SurroundUITestContract.AccessibilityID.profileRengoMenu(challengeID, playerID)
        let player = revealOpenChallenge(entry, in: app)
        XCTAssertTrue(player.label.hasPrefix("AutumnCircle"))
        XCTAssertEqual(player.value as? String, "Black")
        XCTAssertGreaterThan(player.frame.width, 60, "The player button needs room for its name.")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: menu).firstMatch.exists)
        assertOpenChallengeAction("Join", host: "AutumnCircle", in: app)
        keepScreenshot("Rengo – player names and team counts", in: app)
        tap(player, description: "View AutumnCircle without joining", in: app)
        returnFromChallengeProfile("AutumnCircle", in: app)
        XCTAssertTrue(revealOpenChallenge(entry, in: app).isEnabled)
        assertOpenChallengeAction("Join", host: "AutumnCircle", in: app)
    }
    #else
    func testRengoPlayerMenuOpensProfileForNonOrganizer() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.rengoOpenChallenges.rawValue,
        ])
        let prefix = SurroundUITestContract.AccessibilityID.profileRengoMenuPrefix
        let avatars = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        XCTAssertTrue(avatars.firstMatch.exists(within: 10))
        // The fixture's twenty challenges are grouped and sorted by clock.
        // Exercise the first visible participant, without hunting a specific
        // card across the entire challenge list.
        let menuID = (avatars.allElementsBoundByIndex.first(where: { $0.isHittable })
            ?? avatars.firstMatch).identifier
        let avatar = revealOpenChallenge(menuID, in: app)
        keepScreenshot("Rengo – team member in the challenge list", in: app)
        let identifiers = menuID.dropFirst(prefix.count).split(separator: ".")
        guard identifiers.count == 2,
              let challengeID = Int(identifiers[0]),
              let playerID = Int(identifiers[1]) else {
            XCTFail("Expected a Rengo menu identifying its challenge and player: \(menuID)")
            return
        }
        let playerLabel = avatar.label
        let username = playerLabel.range(of: " [", options: .backwards)
            .map { String(playerLabel[..<$0.lowerBound]) } ?? playerLabel
        assertOpenChallengeAction("Join", host: username, in: app)
        tap(avatar, description: "Open the Rengo player's menu", in: app)
        let profileAction = requiredMenuButton(
            SurroundUITestContract.AccessibilityID.profileRengoEntry(challengeID, playerID),
            title: "View Profile", in: app
        )
        let ids = SurroundUITestContract.AccessibilityID.self
        for (id, title) in [(ids.rengoMoveToBlack, "Move to Black team"),
                            (ids.rengoMoveToWhite, "Move to White team"),
                            (ids.rengoUnassign, "Unassign")] {
            XCTAssertFalse(app.buttons[title].exists || app.menuItems[title].exists)
            XCTAssertFalse(menuButton(id, title: title, in: app).exists, "A visitor should not see \(title).")
        }
        tap(profileAction, description: "View the Rengo player's profile", in: app)
        returnFromChallengeProfile(username, in: app)
        element(menuID, in: app)
    }
    #endif

    func testOwnProfileFromSettingsOffersAccountActions() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.settings.rawValue,
        ])
        openProfileFromSettings(in: app)
        assertLoadedProfile(named: "JuniperStone", isOwnProfile: true, in: app)
        element(SurroundUITestContract.AccessibilityID.profileEdit, in: app)
        #if targetEnvironment(macCatalyst)
        // Catalyst bridges ShareLink to a native toolbar button by title.
        let share = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR title == 'Share profile' OR label == 'Share profile'",
            SurroundUITestContract.AccessibilityID.profileShare
        )).firstMatch
        XCTAssertTrue(share.exists(within: 10))
        #else
        element(SurroundUITestContract.AccessibilityID.profileShare, in: app)
        #endif
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileChallenge].exists)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileMessage].exists)

        keepScreenshot("Own profile – loaded from Settings", in: app)
        returnToSettings(in: app)
        element(SurroundUITestContract.AccessibilityID.screenSettings, in: app)
    }

    func testOwnProfileFromMainNavigationUsesLightAppearance() {
        assertOwnProfileAppearance(.light)
    }

    func testOwnProfileFromMainNavigationUsesDarkAppearance() {
        assertOwnProfileAppearance(.dark)
    }

    private func assertOwnProfileAppearance(_ appearance: SurroundUITestContract.Appearance) {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.appearanceLaunchArgument,
            appearance.rawValue,
        ])
        let usesAccountMenu = app.buttons[SurroundUITestContract.AccessibilityID.accountMenu].exists(within: 2)
        openOwnProfileFromMainNavigation(in: app)
        let header = element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        XCTAssertTrue(waitForValue(appearance.rawValue, in: header, timeout: stateSettleTimeout),
                      "The profile must resolve the requested appearance, independent of the test host.")
        keepScreenshot("Own profile – \(appearance.rawValue) appearance", in: app)
        #if !targetEnvironment(macCatalyst)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let done = element("account.sheet.done", in: app, matching: .button)
            tap(done, description: "Dismiss the own Profile appearance sheet", in: app)
            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: done
            )
            XCTAssertEqual(waitWithFinalCheck(for: [dismissed], timeout: stateSettleTimeout), .completed)
            element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
            return
        }
        #endif
        if usesAccountMenu {
            navigateBackFromPlayerProfile(in: app)
        } else {
            selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationHome, in: app)
        }
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
    }

    func testGameAnalysisSurvivesTabSwitchesWithAndWithoutProfile() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .phone,
                      "This journey exercises the regular-width analysis controls and tabs.")
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ])
        let game = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.homeGame(
                SurroundUITestContract.screenshotPrimaryGameID), in: app)
        scrollIntoTappableArea(game, in: app)
        tap(game, description: "Open game for analysis", in: app)
        tap(SurroundUITestContract.AccessibilityID.gameAnalyzeToggle, in: app)
        tap(SurroundUITestContract.AccessibilityID.gameAnalyzePrevious, in: app)
        let board = element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        let markerMenu = element(SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerMenu, in: app)
        tap(markerMenu, description: "Choose analysis tool", in: app)
        tap(analyzeMenuItem(SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerTool("letters"),
                            catalystTitle: "Letters", in: app), description: "Letters", in: app)
        let markerPoint = board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        #if targetEnvironment(macCatalyst)
        markerPoint.click()
        #else
        markerPoint.tap()
        #endif
        let markedBoard = board.value as? String
        XCTAssertTrue(markedBoard?.contains("|marks:A=") == true)

        func selectTab(_ identifier: String) {
            let tabs = app.descendants(matching: .any).matching(identifier: identifier)
            if !tabs.allElementsBoundByIndex.contains(where: { $0.isHittable }),
               let sidebar = nativeSidebarToggle(in: app) {
                tap(sidebar, description: "Show navigation sidebar", in: app)
            }
            var visibleTab: XCUIElement?
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                visibleTab = tabs.allElementsBoundByIndex.first(where: { $0.isHittable })
                return visibleTab != nil
            }, object: nil)
            guard waitWithFinalCheck(for: [ready], timeout: stateSettleTimeout) == .completed,
                  let tab = visibleTab else {
                return XCTFail("Expected a visible tab: \(identifier)")
            }
            tap(tab, description: identifier, in: app)
        }

        for profileIsOpen in [false, true] {
            if profileIsOpen {
                tap(SurroundUITestContract.AccessibilityID.profileBannerAvatarEntry(
                    SurroundUITestContract.profileFixtureOpponentID), in: app, matching: .button)
                element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
            }
            selectTab(SurroundUITestContract.AccessibilityID.navigationPublicGames)
            element(SurroundUITestContract.AccessibilityID.screenPublicGames, in: app)
            selectTab(SurroundUITestContract.AccessibilityID.navigationHome)
            if profileIsOpen {
                element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
                navigateBackFromPlayerProfile(in: app)
            }
            element(SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar, in: app)
            XCTAssertEqual(board.value as? String, markedBoard,
                           "Switching tabs must preserve the retained game's position and markers.")
            XCTAssertEqual(markerMenu.value as? String, "Letters, Next label: B")
        }
    }

    func testProfileActionsPreserveGameAnalysisAndMarkers() throws {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
        ])
        try XCTSkipIf(
            app.segmentedControls[SurroundUITestContract.AccessibilityID.gameDisplayModePicker].exists,
            "Compact Analyze has no player banner; the standard navigation title is not a profile action."
        )
        let board = element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        let initialBoardValue = board.value as? String
        tap(SurroundUITestContract.AccessibilityID.gameAnalyzeNext, in: app)
        XCTAssertNotEqual(board.value as? String, initialBoardValue,
                          "Use a different position so a fixture reset cannot mimic preservation.")
        let markerMenu = element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerMenu,
            in: app
        )
        tap(markerMenu, description: "Analysis marker menu", in: app)
        let letters = analyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerTool("letters"),
            catalystTitle: "Letters",
            in: app
        )
        tap(letters, description: "Letters marker tool", in: app)
        let markerPoint = board.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
        )
        #if targetEnvironment(macCatalyst)
        markerPoint.click()
        #else
        markerPoint.tap()
        #endif
        let markedBoardValue = board.value as? String
        XCTAssertTrue(markedBoardValue?.contains("|marks:A=") == true)

        let opponentID = SurroundUITestContract.profileFixtureOpponentID
        let profileEntryID = SurroundUITestContract.AccessibilityID
            .profileBannerAvatarEntry(opponentID)
        tap(
            profileEntryID,
            in: app,
            matching: .button
        )
        element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        keepScreenshot("Other profile – opened from analysis", in: app)

        tap(SurroundUITestContract.AccessibilityID.profileChallenge, in: app)
        element(SurroundUITestContract.AccessibilityID.screenCustomGame, in: app)
        XCTAssertTrue(app.staticTexts["CopperKoi"].exists,
                      "Challenge should preselect the profile's player.")
        backToProfile(from: "Challenge", destinationID: SurroundUITestContract.AccessibilityID.screenCustomGame, in: app)

        tap(SurroundUITestContract.AccessibilityID.profileMessage, in: app)
        element(SurroundUITestContract.AccessibilityID.profileConversation, in: app)
        XCTAssertTrue(app.navigationBars["CopperKoi"].exists,
                      "Message should open the profile's conversation.")
        backToProfile(from: "CopperKoi", destinationID: SurroundUITestContract.AccessibilityID.profileConversation, in: app)
        navigateBackFromPlayerProfile(in: app)

        element(SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar, in: app)
        XCTAssertEqual(board.value as? String, markedBoardValue,
                       "Profile navigation must preserve the analysis position and markups.")
        XCTAssertEqual(markerMenu.value as? String, "Letters, Next label: B",
                       "The selected analysis tool must survive the profile round trip.")
    }

    func testChatSenderProfilePreservesSelectedChatPreview() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameChat.rawValue,
        ])
        dismissSoftwareKeyboardIfNeeded(in: app)
        let selectedLine = SurroundUITestContract.AccessibilityID.gameChatLine(
            "app-store-chat-1"
        )
        let otherLine = SurroundUITestContract.AccessibilityID.gameChatLine(
            "app-store-chat-2"
        )
        #if !targetEnvironment(macCatalyst)
        if UIDevice.current.userInterfaceIdiom == .phone {
            // After dismissing the keyboard, the short compact chat viewport
            // can retain an unmaterialized first lazy row even at scroll 0%.
            // Expand chat with its normal control before selecting that row.
            tap(SurroundUITestContract.AccessibilityID.gameChatBoardHide, in: app)
        }
        #endif
        tapChatItem(selectedLine, in: app, matching: .button)
        assertSelected(selectedLine, in: app)
        let selectedBubble = element(selectedLine, in: app, matching: .button)
        XCTAssertTrue(selectedBubble.label.contains("JuniperStone"),
                      "A message must announce its sender independently of the profile button.")
        XCTAssertTrue(selectedBubble.label.contains("Good luck — have a great game!"))
        #if !targetEnvironment(macCatalyst)
        if UIDevice.current.userInterfaceIdiom == .phone {
            tap(SurroundUITestContract.AccessibilityID.gameChatBoardShow, in: app)
        }
        #endif
        let board = element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        let previewValue = board.value as? String
        XCTAssertNotNil(previewValue)

        tapChatItem(
            SurroundUITestContract.AccessibilityID.profileChatEntry("app-store-chat-2"),
            in: app,
            matching: .button
        )
        element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        navigateBackFromPlayerProfile(in: app)

        assertSelected(selectedLine, in: app)
        assertNotSelected(otherLine, in: app)
        XCTAssertEqual(board.value as? String, previewValue,
                       "Opening a sender profile must keep the selected chat preview.")
    }

    func testPickerProfilePreservesSearchWithoutSelectingOpponent() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.opponentPicker.rawValue,
        ])
        let search = element(SurroundUITestContract.AccessibilityID.opponentSearch, in: app)
        tap(search, description: "Search opponents", in: app)
        search.typeText("Bamboo\n")
        XCTAssertTrue(waitForValue("Bamboo", in: search, timeout: stateSettleTimeout))
        let playerID = SurroundUITestContract.profileFixturePickerFriendID
        let selectionID = SurroundUITestContract.AccessibilityID.opponentSelection(playerID)
        assertNotSelected(selectionID, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID),
            in: app,
            matching: .button
        )
        element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        element(SurroundUITestContract.AccessibilityID.profileSelectOpponent, in: app, matching: .button)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileChallenge].exists)
        navigateBackFromPlayerProfile(in: app)

        element(SurroundUITestContract.AccessibilityID.screenOpponentPicker, in: app)
        XCTAssertEqual(search.value as? String, "Bamboo")
        assertNotSelected(selectionID, in: app)
        tap(selectionID, in: app, matching: .button)
        assertSelected(selectionID, in: app)
    }

    private let editedChallengeName = "Profile draft retained"

    /// Opens a custom challenge and edits its name, speed and opponent mode,
    /// so a later opponent choice can be shown to keep the rest of the draft.
    private func launchEditedChallengeDraft() -> XCUIApplication {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.customGame.rawValue,
        ], orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft)
        let name = revealCustomGameControl(SurroundUITestContract.AccessibilityID.customGameName, in: app, matching: .textField)
        let oldName = name.value as? String ?? ""
        // Acquire focus and place the caret in one interaction. A second tap
        // can land on the keyboard while its presentation moves the field.
        XCTAssertTrue(waitUntilHittable(name, timeout: stateSettleTimeout),
                      "The challenge game name must be hittable before acquiring focus.")
        activate(name, at: CGVector(dx: 0.95, dy: 0.5))
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldName.count) + editedChallengeName + "\n")
        XCTAssertTrue(waitForValue(editedChallengeName, in: name, timeout: stateSettleTimeout))

        _ = revealCustomGameControl(SurroundUITestContract.AccessibilityID.customGameSpeed, in: app, matching: .segmentedControl)
        selectSegment(at: 1, in: SurroundUITestContract.AccessibilityID.customGameSpeed, app: app)
        _ = revealCustomGameControl(SurroundUITestContract.AccessibilityID.customGameOpponentMode, in: app, matching: .segmentedControl)
        selectSegment(at: 1, in: SurroundUITestContract.AccessibilityID.customGameOpponentMode, app: app)
        return app
    }

    private func searchDraftOpponents(_ query: String, in app: XCUIApplication) {
        let opponent = revealCustomGameControl(SurroundUITestContract.AccessibilityID.customGameOpponent, in: app, matching: .button)
        tap(opponent, description: "Choose draft opponent", in: app)
        element(SurroundUITestContract.AccessibilityID.screenOpponentPicker, in: app)
        let search = element(SurroundUITestContract.AccessibilityID.opponentSearch, in: app)
        tap(search, description: "Search draft opponents", in: app)
        search.typeText(query + "\n")
        XCTAssertTrue(waitForValue(query, in: search, timeout: stateSettleTimeout))
    }

    private func chooseDraftOpponentThroughProfile(query: String, playerID: Int, in app: XCUIApplication) {
        searchDraftOpponents(query, in: app)
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(playerID), in: app, matching: .button)
        element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileChallenge].exists)
        tap(SurroundUITestContract.AccessibilityID.profileSelectOpponent, in: app, matching: .button)
    }

    private func assertEditedChallengeDraft(
        opponent username: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        element(SurroundUITestContract.AccessibilityID.screenCustomGame, in: app, file: file, line: line)
        // One query for both screens: on a stalled runner each unscoped
        // snapshot can take tens of seconds.
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", [
            SurroundUITestContract.AccessibilityID.screenPlayerProfile,
            SurroundUITestContract.AccessibilityID.screenOpponentPicker,
        ])).firstMatch.exists, "Choosing an opponent must return to the challenge form.", file: file, line: line)
        let selectedOpponent = revealCustomGameControl(SurroundUITestContract.AccessibilityID.customGameOpponent, in: app, matching: .button)
        XCTAssertTrue(selectedOpponent.label.contains(username),
                      "The existing draft should use the newly selected opponent.", file: file, line: line)
        let preservedName = revealCustomGameControl(SurroundUITestContract.AccessibilityID.customGameName, in: app, matching: .textField)
        XCTAssertEqual(preservedName.value as? String, editedChallengeName, file: file, line: line)
        let speed = revealCustomGameControl(SurroundUITestContract.AccessibilityID.customGameSpeed, in: app, matching: .segmentedControl)
        XCTAssertTrue(speed.buttons.element(boundBy: 1).isSelected,
                      "Choosing an opponent must retain the draft's correspondence setting.", file: file, line: line)
    }

    func testPickerChoicesReplaceOpponentWithoutReplacingEditedChallenge() {
        let app = launchEditedChallengeDraft()
        chooseDraftOpponentThroughProfile(query: "Bamboo", playerID: 801_001, in: app)
        assertEditedChallengeDraft(opponent: "BambooPath", in: app)

        // Selecting from the profile pops it and the picker together. The
        // form must still push a fresh, usable picker afterwards, where a
        // choice from another profile replaces the first.
        chooseDraftOpponentThroughProfile(query: "Misty", playerID: 801_002, in: app)
        assertEditedChallengeDraft(opponent: "MistyMountain", in: app)

        // A choice from a row replaces it too.
        searchDraftOpponents("Bamboo", in: app)
        tap(SurroundUITestContract.AccessibilityID.opponentSelection(801_001), in: app, matching: .button)
        assertEditedChallengeDraft(opponent: "BambooPath", in: app)
    }

    func testSavedSettingsProfileBackPreservesPickerWithoutSubmittingChallenge() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.preferredSettings.rawValue,
        ])
        // SwiftUI applies the card's identifier to its child buttons.
        let chooseOpponent = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@",
            SurroundUITestContract.AccessibilityID.preferredSetting(0), "Select your opponent "
        )).firstMatch
        tap(chooseOpponent, description: "Choose saved-setting opponent", in: app)
        let search = element(SurroundUITestContract.AccessibilityID.opponentSearch, in: app)
        tap(search, description: "Search saved-setting opponents", in: app)
        search.typeText("Bamboo\n")
        XCTAssertTrue(waitForValue("Bamboo", in: search, timeout: stateSettleTimeout))
        tap(SurroundUITestContract.AccessibilityID.profilePickerEntry(801_001), in: app, matching: .button)
        element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        element(SurroundUITestContract.AccessibilityID.profileChallengeWithSettings, in: app, matching: .button)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileSelectOpponent].exists)
        XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.profileChallenge].exists)
        navigateBackFromPlayerProfile(in: app)

        element(SurroundUITestContract.AccessibilityID.screenOpponentPicker, in: app)
        XCTAssertEqual(search.value as? String, "Bamboo")
        assertNotSelected(SurroundUITestContract.AccessibilityID.opponentSelection(801001), in: app)
        let back = app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "BackButton", "Preferred Settings"
        )).firstMatch
        tap(back, description: "Cancel saved-setting opponent selection", in: app)
        element(SurroundUITestContract.AccessibilityID.screenPreferredSettings, in: app)
        XCTAssertTrue(chooseOpponent.isEnabled)
    }

    func testUnavailableProfileCanRetryAndNavigateBack() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.settings.rawValue,
            SurroundUITestContract.unavailableProfileLaunchArgument,
        ])
        openProfileFromSettings(in: app)
        element(SurroundUITestContract.AccessibilityID.profileError, in: app)
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.profileLoaded)
            .firstMatch.exists)
        tap(SurroundUITestContract.AccessibilityID.profileRetry, in: app)
        element(SurroundUITestContract.AccessibilityID.profileError, in: app)
        keepScreenshot("Profile – unavailable with retry", in: app)
        returnToSettings(in: app)
        element(SurroundUITestContract.AccessibilityID.screenSettings, in: app)
    }

    func testGameplayBoardCoordinatesUpdatesAfterOneTapAndReopen() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This regression uses the native iOS Settings sheet.")
        #else
        let id = SurroundUITestContract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.appearanceLaunchArgument, "light",
            "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue,
        ], orientation: .portrait)
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertLessThanOrEqual(app.frame.width, 500,
                "Run a Duo in Closed portrait; this compact Settings regression must not silently test an inner pose.")
            XCTAssertGreaterThan(app.frame.height, app.frame.width,
                "The one-tap regression requires portrait before any preference input.")
            guard app.frame.width <= 500, app.frame.height > app.frame.width else { return }
        }
        // On iPadOS 26 a delayed simulated tap can reach the switch as two
        // events only milliseconds apart, without triggering a value change.
        // Hold the same point briefly and still send only one input per direction.
        #if targetEnvironment(simulator)
        let pressDuration: TimeInterval? = UIDevice.current.userInterfaceIdiom == .pad
            && ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26 ? 0.2 : nil
        #else
        let pressDuration: TimeInterval? = nil
        #endif
        let gesture = pressDuration.map { "press for \($0) seconds" } ?? "tap"
        var dispatchCounts = ["ON": 0, "OFF": 0]
        var feedbackMismatches: [String] = []

        @discardableResult
        func captureState(_ name: String, toggle: XCUIElement) -> String? {
            let capturedValue = toggle.value as? String
            keepScreenshot("Gameplay coordinates – \(name)", in: app)
            let evidence = XCTAttachment(string: """
                Time: \(Date())
                Phase: \(name)
                Switch value: \(String(describing: capturedValue))
                Switch frame: \(toggle.frame)
                Window: \(app.windows.firstMatch.frame)
                Switch hittable: \(toggle.isHittable)
                One-tap dispatch intents: \(dispatchCounts)
                Application hierarchy:
                \(app.debugDescription)
                """)
            evidence.name = "Gameplay coordinates state – \(name)"
            evidence.lifetime = .keepAlways
            add(evidence)
            return capturedValue
        }

        func openSettings() -> XCUIElement {
            element(id.screenHome, in: app)
            if UIDevice.current.userInterfaceIdiom == .phone {
                tap(id.accountMenu, in: app, matching: .button)
                tap(requiredMenuButton(id.accountMenuSettings, title: "Settings", in: app),
                    description: "Open normal account Settings", in: app)
            } else {
                selectMainNavigation(id.navigationSettings, in: app)
            }
            return element(id.screenSettings, in: app, matching: .scrollView)
        }

        func revealCoordinates(in settings: XCUIElement) -> XCUIElement? {
            let toggle = settings.switches["Board coordinates"].firstMatch
            guard toggle.exists(within: 10) else {
                keepScreenshot("Gameplay coordinates – missing control", in: app)
                XCTFail("Normal Settings must contain Board coordinates.")
                return nil
            }
            for _ in 0..<6 {
                // Below the bar, above the bottom chrome, or 80 pt up from
                // the window's bottom where none is measured.
                let window = app.windows.firstMatch.frame
                let pane = settings.frame.intersection(window)
                let barBottom = app.navigationBars.allElementsBoundByIndex
                    .filter { $0.exists && $0.frame.intersects(pane) }
                    .map { $0.frame.maxY }.max() ?? max(pane.minY, window.minY + 80)
                let top = max(pane.minY, barBottom) + 8
                let bottom = min(pane.maxY, bottomChromeTop(over: pane, in: app) ?? window.maxY - 80)
                let viewport = CGRect(x: pane.minX + 8, y: top,
                    width: max(0, pane.width - 16), height: max(0, bottom - top))
                let frame = toggle.frame
                if viewport.contains(frame), toggle.isHittable { return toggle }
                let column = min(viewport.maxX - 12, max(viewport.minX + 12, frame.midX))
                guard dragScrollView(settings, axis: .vertical,
                    targetFrame: validInteractionFrame(frame, interactionPoint: CGVector(dx: 0.95, dy: 0.5)),
                    containerFrame: viewport, interactionPoint: CGVector(dx: 0.95, dy: 0.5),
                    dragStartPoint: CGPoint(x: column, y: viewport.midY),
                    dragVelocity: .default, dragHoldDuration: 0.1) else { break }
            }
            captureState("control not fully exposed before input", toggle: toggle)
            XCTFail("The whole exact switch must be visible inside Settings before a single knob tap.")
            return nil
        }

        func dispatchOneKnobTap(_ direction: String, from oldValue: String,
                                expecting newValue: String, toggle: XCUIElement) -> Bool {
            captureState("before one \(direction) \(gesture)", toggle: toggle)
            guard dispatchCounts[direction] == 0, toggle.value as? String == oldValue,
                  toggle.isHittable else {
                XCTFail("One-tap precondition failed; do not retry or touch an uncertain preference.")
                return false
            }
            let frame = toggle.frame
            let intent = XCTAttachment(string: """
                Direction: \(direction)
                Expected previous value: \(oldValue)
                Exactly one coordinate \(gesture), no automatic retry
                Row frame: \(frame)
                Trailing knob point: \(CGPoint(x: frame.minX + frame.width * 0.95, y: frame.midY))
                """)
            intent.name = "Single Board coordinates \(direction) dispatch intent"
            intent.lifetime = .keepAlways
            add(intent)
            XCTContext.runActivity(named: "Dispatch exactly one Board coordinates \(direction) knob \(gesture)") { _ in
                dispatchCounts[direction] = 1
                let point = CGVector(dx: 0.95, dy: 0.5)
                if let pressDuration {
                    toggle.coordinate(withNormalizedOffset: point).press(forDuration: pressDuration)
                } else {
                    activate(toggle, at: point)
                }
            }
            // Read-only evidence comes before any scroll, theme/demo change,
            // Done, reopen or second preference action can refresh this view.
            let immediateValue = captureState("immediately after one \(direction) \(gesture)", toggle: toggle)
            let observationStart = ProcessInfo.processInfo.systemUptime
            let observationDeadline = observationStart + 5
            var samples: [String] = []
            var fullWindowSampleCount = 0
            var sawExpectedValue = false
            var revertedAfterExpected = false
            var unreadableValue = false
            var finalValue: String?
            func recordValue(_ value: String?, phase: String, start: TimeInterval, end: TimeInterval) {
                samples.append("phase=\(phase), start=\(start), end=\(end), value=\(String(describing: value))")
                if sawExpectedValue && value != newValue { revertedAfterExpected = true }
                if value == newValue { sawExpectedValue = true }
                if value != oldValue && value != newValue { unreadableValue = true }
                finalValue = value
            }
            recordValue(immediateValue, phase: "immediate capture before full window", start: 0, end: 0)
            while true {
                let readStart = ProcessInfo.processInfo.systemUptime - observationStart
                let value = toggle.value as? String
                let readEnd = ProcessInfo.processInfo.systemUptime - observationStart
                recordValue(value, phase: "full-window sample", start: readStart, end: readEnd)
                fullWindowSampleCount += 1
                let remaining = observationDeadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 { break }
                RunLoop.current.run(until: Date().addingTimeInterval(min(0.25, remaining)))
            }
            let endCaptureStart = ProcessInfo.processInfo.systemUptime - observationStart
            let endValue = captureState("same view after full five-second \(direction) window", toggle: toggle)
            recordValue(endValue, phase: "final capture", start: endCaptureStart,
                        end: ProcessInfo.processInfo.systemUptime - observationStart)
            let trace = XCTAttachment(string: samples.joined(separator: "\n"))
            trace.name = "Full five-second same-view Board coordinates \(direction) sample trace"
            trace.lifetime = .keepAlways
            add(trace)
            if !sawExpectedValue || finalValue != newValue || revertedAfterExpected || unreadableValue || fullWindowSampleCount < 2 {
                // Keep every observed reversion red, even if the final sample
                // or diagnostic reopening later agrees with persisted state.
                feedbackMismatches.append("\(direction): same-view five-second trace failed; saw expected=\(sawExpectedValue), final=\(String(describing: finalValue)), reverted=\(revertedAfterExpected), unreadable=\(unreadableValue), samples=\(samples.count). Inspect PNG versus AX.")
            }
            return true
        }

        func closeSettings() -> Bool {
            let done = app.buttons.matching(NSPredicate(
                format: "identifier == %@ OR label == %@", "account.sheet.done", "Done"
            )).allElementsBoundByIndex.filter { $0.isHittable }
            guard done.count == 1 else {
                keepScreenshot("Gameplay coordinates – missing unique Settings Done", in: app)
                XCTFail("The normal Settings sheet must expose one exact Done control.")
                return false
            }
            tap(done[0], description: "Close Settings without another preference touch", in: app)
            let screen = app.scrollViews[id.screenSettings].firstMatch
            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: screen)
            guard XCTWaiter.wait(for: [dismissed], timeout: 10) == .completed else {
                keepScreenshot("Gameplay coordinates – Done did not reveal Home", in: app)
                XCTFail("Done must dismiss Settings; do not continue input against an unknown screen.")
                return false
            }
            element(id.screenHome, in: app)
            return true
        }

        var settings = openSettings()
        guard let initial = revealCoordinates(in: settings),
              dispatchOneKnobTap("ON", from: "0", expecting: "1", toggle: initial),
              closeSettings() else { return }
        settings = openSettings()
        guard let reopenedOn = revealCoordinates(in: settings) else { return }
        captureState("ordinary reopen after one ON tap", toggle: reopenedOn)
        guard reopenedOn.value as? String == "1" else {
            XCTFail("A single ON tap must persist. No OFF cleanup is safe while the persisted outcome is uncertain.")
            return
        }
        guard dispatchOneKnobTap("OFF", from: "1", expecting: "0", toggle: reopenedOn),
              closeSettings() else { return }
        settings = openSettings()
        guard let restored = revealCoordinates(in: settings) else { return }
        captureState("ordinary reopen after one OFF restoration", toggle: restored)
        guard restored.value as? String == "0" else {
            XCTFail("Exactly one OFF tap must restore the isolated preference; no recovery tap is allowed.")
            return
        }
        guard closeSettings() else { return }
        XCTAssertEqual(dispatchCounts, ["ON": 1, "OFF": 1], "The regression permits only its two recorded knob dispatches.")
        XCTAssertTrue(feedbackMismatches.isEmpty, feedbackMismatches.joined(separator: "\n"))
        #endif
    }
}
