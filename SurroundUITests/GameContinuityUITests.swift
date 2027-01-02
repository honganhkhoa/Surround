//
//  GameContinuityUITests.swift
//  SurroundUITests
//
//  Keep game state alive while the same route adapts between compact/regular layouts.
//  These tests run in the composer phase because some transitions own focus.
//

import XCTest
import UIKit

final class GameContinuityUITests: SurroundJourneyUITestCase {
    private typealias ID = SurroundUITestContract.AccessibilityID

    override func setUpWithError() throws {
        try super.setUpWithError()
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("These layout transitions exercise the iOS game layouts.")
        #endif
    }

    private func launchContinuityScene(
        _ scene: SurroundUITestContract.CompatibilityScene,
        additionalLaunchArguments: [String] = []
    ) -> XCUIApplication {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            scene.rawValue,
            GameLayoutUITestContract.launchArgument,
        ] + additionalLaunchArguments)
        element(GameLayoutUITestContract.current, in: app)
        XCTAssertEqual(
            element(GameLayoutUITestContract.current, in: app).label,
            "regular"
        )
        element(ID.gameBoard, in: app)
        return app
    }

    private func launchNativeGame(additionalLaunchArguments: [String] = []) -> XCUIApplication {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.activeGameBoard.rawValue,
        ] + additionalLaunchArguments)
        element(ID.gameBoard, in: app)
        return app
    }

    func testEstimateLeadSurvivesChatAndClearsBackToTurn() throws {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.activeGameBoard.rawValue,
            SurroundUITestContract.gameDetailClockStateLaunchArgument, "estimate-white",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ], orientation: .portrait)
        element(ID.gameBoard, in: app)
        setGameChatVisible(false, in: app)
        let blackClock = element("game.clock.black", in: app, matching: .button)
        let whiteClock = element("game.clock.white", in: app, matching: .button)
        let fullClockHeight = whiteClock.frame.height
        let blackValue = try XCTUnwrap(blackClock.value as? String)
        let whiteValue = try XCTUnwrap(whiteClock.value as? String)
        XCTAssertTrue(whiteValue.contains("estimate: ahead by 3.5"))
        XCTAssertTrue(whiteValue.contains("06:15"), "The estimate must preserve the clock's countdown")
        XCTAssertTrue(blackValue.contains("04:32"))
        XCTAssertTrue(blackValue.contains("running"), "The other clock still identifies the turn")
        XCTAssertFalse(blackValue.contains("move"), "The estimate replaces the ordinary turn badge")
        XCTAssertTrue(app.buttons["game.estimate.clear"].exists(within: 10),
                      "The Estimate chip stands in the main action's place")
        keepScreenshot("Estimate lead on full clock", in: app)

        openGameChat(in: app)
        let titleClock = app.navigationBars.buttons.matching(identifier: "game.clock.white").firstMatch
        XCTAssertTrue(titleClock.exists(within: 10),
                      "Portrait Chat must retain the leading clock in the title slot")
        XCTAssertTrue(pollUntil(timeout: 10) {
            (titleClock.value as? String)?.contains("estimate: ahead by 3.5") == true
                && titleClock.frame.height < fullClockHeight
        }, "The folded clock must retain the estimate without replacing the countdown")
        XCTAssertTrue((titleClock.value as? String)?.contains("06:15") == true)
        keepScreenshot("Estimate lead in Chat title clock", in: app)

        let clear = app.buttons["game.estimate.clear"].firstMatch
        XCTAssertEqual(clear.label, "Estimate, Clear estimates")
        XCTAssertTrue(waitUntilHittable(clear, timeout: 10))
        clear.tap()
        XCTAssertTrue(pollUntil(timeout: 10) { !clear.exists })
        setGameChatVisible(false, in: app)
        let restoredBlack = element("game.clock.black", in: app, matching: .button)
        let restoredWhite = element("game.clock.white", in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 10) {
            let value = restoredBlack.value as? String ?? ""
            return value.contains("move") && value.contains("running")
                && !value.contains("estimate:")
        }, "Clearing estimates must restore the ordinary turn status immediately")
        XCTAssertFalse((restoredWhite.value as? String ?? "").contains("estimate:"))
        // Just after Chat closes the clock still reads a frame from the
        // transition (199 points against 96 on an 11-inch iPad with iPadOS
        // 18.6), so its footprint is compared once it has come to rest.
        XCTAssertTrue(pollUntil(timeout: 10) { abs(restoredWhite.frame.height - fullClockHeight) <= 1 },
                      "The estimate must not change the clock card's footprint: \(restoredWhite.frame.height) against \(fullClockHeight)")
        keepScreenshot("Cleared estimate restores clock turn badge", in: app)
    }

    /// The normal More menu keeps an offered undo reachable even when the
    /// compact clock layout omits its status label. No game action is selected.
    func testMoreMenuExposesOfferedUndoWithoutChangingGame() throws {
        // Teardown runs in reverse order, so launchApp's block terminates
        // the app first. With rotation first on iPadOS 18, the next test's
        // keystrokes sometimes went to a process that had already exited.
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.emptyMessagesLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.activeGameBoard.rawValue,
            SurroundUITestContract.gameDetailDesignArtboardLaunchArgument, "79",
            SurroundUITestContract.gameDetailClockStateLaunchArgument, "undo-offered",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ], orientation: .landscapeLeft)

        func preserve(_ name: String) {
            keepScreenshot(name, in: app)
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = name + " hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        let board = element(ID.gameBoard, in: app)
        let initialBoard = try XCTUnwrap(board.value as? String)
        let whiteClock = element("game.clock.white", in: app, matching: .button)
        let initialClock = try XCTUnwrap(whiteClock.value as? String)
        let more = element(ID.gameActionsMenu, in: app, matching: .button)
        XCTAssertTrue(waitUntilHittable(more, timeout: 10))
        more.tap()
        func action(_ title: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "(elementType == %lu OR elementType == %lu) AND label == %@",
                XCUIElement.ElementType.button.rawValue,
                XCUIElement.ElementType.menuItem.rawValue, title
            )).firstMatch
        }
        let accept = action("Accept undo")
        let reject = action("Reject undo")
        guard pollUntil(timeout: 10, condition: {
            accept.exists && accept.isHittable && reject.exists && reject.isHittable
        }) else {
            preserve("More menu offered undo actions missing")
            XCTFail("The normal More menu must expose both Accept undo and Reject undo for an offered request.")
            return
        }
        XCTAssertFalse(action("Cancel undo").exists,
                       "The recipient must not see the requester's withdrawal action.")
        XCTAssertFalse(action("Request undo").exists,
                       "A pending request must not offer a second undo request.")
        preserve("More menu offered undo actions")
        let backdrop = app.otherElements["PopoverDismissRegion"].firstMatch
        if backdrop.exists && backdrop.isHittable {
            backdrop.tap()
        } else {
            let window = app.windows.firstMatch.frame
            let x = accept.frame.midX < window.midX ? window.width - 24 : 24
            let y = accept.frame.midY < window.midY ? window.height - 80 : 80
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: y)).tap()
        }
        guard pollUntil(timeout: 10, condition: { !accept.exists && !reject.exists }) else {
            preserve("More menu offered undo did not dismiss")
            XCTFail("An independent outside interaction must dismiss the undo menu.")
            return
        }
        XCTAssertEqual(board.value as? String, initialBoard)
        XCTAssertEqual(whiteClock.value as? String, initialClock,
                       "Opening and dismissing More must leave the request pending.")
        XCTAssertTrue(waitUntilHittable(more, timeout: 10))
        preserve("More menu offered undo dismissed without game action")
    }

    func testNativePhoneLandscapeLargestTextKeepsBoardAndActionsResponsive() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("This regression needs a native compact phone window, without the layout harness.")
        }
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.activeGameBoard.rawValue,
            "-UIPreferredContentSizeCategoryName",
            UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
            SurroundUITestContract.appearanceLaunchArgument, "dark",
        ], orientation: .portrait)
        defer { XCUIDevice.shared.orientation = .portrait }
        let board = app.descendants(matching: .any).matching(identifier: ID.gameBoard).firstMatch
        XCTAssertTrue(board.exists(within: 10))
        let initialBoard = try XCTUnwrap(board.value as? String)
        XCUIDevice.shared.orientation = .landscapeLeft
        let actions = app.buttons.matching(identifier: ID.gameActionsMenu).firstMatch
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let window = app.windows.firstMatch.frame
            return window.width > window.height && board.exists && actions.exists
                && board.frame.width >= 140 && board.frame.height >= 140
                && abs(board.frame.width - board.frame.height) <= 1
                && window.insetBy(dx: -1, dy: -1).contains(board.frame)
                && window.insetBy(dx: -1, dy: -1).contains(actions.frame)
                && actions.isHittable && !board.frame.intersects(actions.frame)
        }, object: nil)
        guard waitWithWaiter(for: [visible], timeout: 10) == .completed else {
            keepScreenshot("Largest-text native landscape board failure", in: app)
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Largest-text native landscape board hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            XCTFail("Largest-text native phone landscape must show a usable board and More control.")
            return
        }
        XCTAssertEqual(board.value as? String, initialBoard)
        print("[NativeBoardLandscapeRegression] beforeZen window=\(app.windows.firstMatch.frame) board=\(board.frame) actions=\(actions.frame)")
        keepScreenshot("Largest-text native landscape board and actions", in: app)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Largest-text native landscape positive geometry"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        // An actual mode transition proves the expected image is responsive.
        activateZenControl(ID.gameZenEnter, in: app)
        element(ID.gameZenExit, in: app)
        XCTAssertEqual(element(ID.gameBoard, in: app).value as? String, initialBoard)
        tap(ID.gameZenExit, in: app, matching: .button)
        XCTAssertTrue(waitUntilHittable(actions, timeout: 10))
        XCTAssertEqual(element(ID.gameBoard, in: app).value as? String, initialBoard)
        print("[NativeBoardLandscapeRegression] afterZen window=\(app.windows.firstMatch.frame) board=\(board.frame) actions=\(actions.frame)")
        keepScreenshot("Largest-text native landscape after Zen round trip", in: app)
    }

    private func visibleGameBack(in app: XCUIApplication) -> XCUIElement? {
        visibleBack(NSPredicate(
            format: "identifier IN %@ OR (identifier != %@ AND (label == %@ OR label == %@))",
            ["BackButton", ID.gameBack], ID.gameActiveGamesButton, "Active games", "Back"
        ), in: app, description: "the game's Back")
    }

    private func primaryHomeGameEntry(in app: XCUIApplication) -> XCUIElement {
        let home = app.scrollViews.matching(identifier: ID.screenHome).firstMatch
        XCTAssertTrue(home.exists(within: 10))
        let entry = home.descendants(matching: .any).matching(
            identifier: ID.homeGamePlayerInfo(SurroundUITestContract.screenshotPrimaryGameID)
        ).firstMatch
        func viewport() -> CGRect {
            // Home's scroll AX frame includes the sidebar and native chrome.
            // Its wrappers expose the actual clipped content column.
            let frame = app.descendants(matching: .any).matching(identifier: ID.screenHome)
                .allElementsBoundByIndex.map(\.frame)
                .filter { !$0.isEmpty && $0.intersects(app.frame) }
                .reduce(app.frame) { $0.intersection($1) }
            // The phone's scroll frame extends behind both bars. Drag
            // within the middle of the screen, clear of the floating tabs.
            let inset = UIDevice.current.userInterfaceIdiom == .phone ? frame.height / 4 : 8
            return frame.insetBy(dx: 8, dy: inset)
        }
        for _ in 0..<4 {
            let visible = viewport()
            XCTAssertFalse(visible.isEmpty, "Home must expose a visible content viewport.")
            guard !visible.isEmpty else { return entry }
            if entry.exists && entry.isHittable && visible.contains(entry.frame) { break }
            let frame = entry.exists ? entry.frame : nil
            let delta = frame.map { $0.midY - visible.midY } ?? visible.height
            let distance = min(abs(delta), visible.height * 0.6)
            let startY = delta >= 0 ? visible.maxY : visible.minY
            let origin = home.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(
                dx: visible.midX - home.frame.minX, dy: startY - home.frame.minY
            ))
            let end = origin.withOffset(CGVector(
                dx: visible.midX - home.frame.minX,
                dy: startY + (delta >= 0 ? -distance : distance) - home.frame.minY
            ))
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: .default, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(entry.exists(within: 10),
                      "The exact primary fixture player details must appear after bounded Home scrolling.")
        XCTAssertTrue(waitUntilHittable(entry, timeout: 10))
        XCTAssertTrue(viewport().contains(entry.frame),
                      "The primary fixture player details must be visible inside Home's content viewport.")
        return entry
    }

    private func changeLayout(
        toCompact compact: Bool,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        tap(
            compact ? GameLayoutUITestContract.compact
                : GameLayoutUITestContract.regular,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        assertProperty(
            "label", equals: compact ? "compact" : "regular",
            of: element(GameLayoutUITestContract.current, in: app),
            file: file, line: line
        )
        if app.buttons[ID.gameZenExit].exists {
            XCTAssertFalse(gameAnalyzeControl(in: app).exists,
                           "Zen keeps the native mode controls hidden while adapting.")
            return
        }
        // Native overflow can remove the toolbar toggle from accessibility.
        // The game content remains the stable owner through the size change.
        XCTAssertTrue(
            pollUntil(timeout: 10) {
                app.descendants(matching: .any).matching(identifier: ID.gameBoard).firstMatch.exists
                    || app.scrollViews[ID.gameChatLog].exists
            },
            "Expected the retained game content after the requested layout change.",
            file: file, line: line
        )
    }

    private func assertProperty(
        _ property: String,
        equals value: String,
        of element: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let matches = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "%K == %@", property, value),
            object: element
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [matches], timeout: 10), .completed,
            "Expected \(property) to remain \(value.debugDescription).",
            file: file, line: line
        )
    }

    private func boardValue(in app: XCUIApplication) throws -> String {
        try XCTUnwrap(element(ID.gameBoard, in: app).value as? String)
    }

    private func typeDraft(_ text: String, in app: XCUIApplication) {
        openGameChat(in: app)
        let input = element(ID.gameChatInput, in: app, matching: .textField)
        if !chatInputHasKeyboardFocus(in: app) {
            tap(input, description: "chat composer", in: app)
        }
        input.typeText(text)
        assertProperty("value", equals: text, of: input)
    }

    private func selectPersonalChannel(in app: XCUIApplication) {
        openGameChat(in: app)
        tap(ID.gameChatChannelPicker, in: app)
        tap(
            requiredMenuButton(
                ID.gameChatChannelPersonal, title: "Personal", in: app
            ),
            description: "Personal chat channel", in: app
        )
    }

    /// After an iPad turns from landscape, a docked keyboard comes and goes in
    /// another tab and the window is resized, SwiftUI can give the hosts of a
    /// navigation stack a stale keyboard region during a push (iPadOS 26.5
    /// and 27.0; not 26.1). Game Detail ignores the keyboard region, so it was
    /// laid out past the bottom of its window, its bottom actions below it.
    /// Its host now tracks no keyboard region (GameDetailWindowGeometryReader).
    func testGameDetailFitsAResizedWindowAfterAKeyboardInAnotherTab() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Needs an iPad window, which resizes.")
        }
        guard #available(iOS 26.0, *) else {
            throw XCTSkip("Needs iPadOS 26, whose app windows resize.")
        }
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
        ], orientation: .landscapeLeft)
        // iPadOS keeps a window's size across launches: give it back, and
        // turn the device back.
        addTeardownBlock { [weak self] in
            XCUIDevice.shared.orientation = .portrait
            if app.state != .runningForeground { app.launch() }
            self?.restoreFullSizeWindow(in: app)
        }
        element(ID.screenHome, in: app)

        XCUIDevice.shared.orientation = .portrait
        var previous: CGRect?
        XCTAssertTrue(pollUntil(timeout: 10) {
            let window = self.windowFrame(in: app)
            defer { previous = window }
            return window.height > window.width && window == previous
        }, "The window turns to portrait: \(windowFrame(in: app))")
        // iPadOS also keeps the size a window was resized to, and a turn to
        // portrait gives it back, even after a double tap filled the window:
        // here a size kept from an earlier resize, and after this case, the
        // one it resizes to, in a later case's turn. So start from the full
        // window, and before the fill above, grow the window back with its
        // grabber, which replaces that size (teardown blocks run last added
        // first).
        restoreFullSizeWindow(in: app)
        let fullWindow = windowFrame(in: app)
        addTeardownBlock { [weak self] in
            guard let self, app.state == .runningForeground,
                  self.windowFrame(in: app).width < fullWindow.width - 1 else { return }
            _ = self.resizeWindow(to: fullWindow.size, in: app)
        }

        // A docked software keyboard: taller than a hardware keyboard's bar,
        // along the window's bottom edge. One snapshot reads it: asked for
        // its frame after it was found, a keyboard that left in between
        // recorded a failure (hosted iPadOS 26.5, November 28). The window
        // is upright and full here, so the snapshot's frame is the screen's.
        func keyboardIsDocked() -> Bool {
            guard let frame = listedSnapshot(of: app.keyboards.firstMatch)?.frame else { return false }
            let window = windowFrame(in: app)
            return frame.height > 100 && frame.width >= window.width * 0.6
                && abs(window.maxY - frame.maxY) <= 100
        }
        selectMainNavigation(ID.navigationMessages, in: app)
        let search = element("messages.playerSearchField", in: app, matching: .textField)
        tap(search, description: "Messages' player search", in: app)
        search.typeText(" ")
        guard pollUntil(timeout: 10, condition: keyboardIsDocked) else {
            throw XCTSkip("Needs a docked software keyboard; detach the simulator's hardware keyboard.")
        }
        tap("messages.cancelPlayerSearch", in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 10) { !keyboardIsDocked() }, "Cancel takes the keyboard away")
        selectMainNavigation(ID.navigationHome, in: app)
        element(ID.screenHome, in: app)

        let window = resizeWindow(to: CGSize(width: 375, height: 548), in: app)
        XCTAssertEqual(window.width, 375, accuracy: 1, "The window reaches its minimum width")
        let lead = activityLead(nowRow: "game-\(SurroundUITestContract.fixtureGameID)", in: app)
        tap(lead, description: "Open the live game", in: app)
        element(ID.gameDetail(SurroundUITestContract.fixtureGameID), in: app)

        // Game Detail's frame in its window's own space, once it has held for
        // a second.
        func contentFrame(_ diagnostic: String) -> CGRect? {
            guard let start = diagnostic.range(of: ";global=(")?.upperBound,
                  let end = diagnostic[start...].firstIndex(of: ")") else { return nil }
            let values = diagnostic[start..<end].split(separator: ",")
                .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return values.count == 4 ? CGRect(x: values[0], y: values[1], width: values[2], height: values[3]) : nil
        }
        let geometry = element("game.layout.geometry", in: app)
        var diagnostic = "", content: CGRect?, heldSince = Date()
        XCTAssertTrue(pollUntil(timeout: 10) {
            let current = geometry.value as? String ?? ""
            if current != diagnostic { diagnostic = current; heldSince = Date() }
            content = contentFrame(diagnostic)
            return content != nil && Date().timeIntervalSince(heldSince) >= 1
        }, "Expected Game Detail's layout geometry to settle; got \(diagnostic)")
        keepScreenshot("Game Detail in the resized window", in: app)
        if let content {
            XCTAssertLessThanOrEqual(content.maxY, windowFrame(in: app).height + 1,
                                     "Game Detail must lie inside its window: \(diagnostic)")
        }
    }

    func testBackToHomeAndReopeningOwnGameKeepsChannelDrafts() throws {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
        ], orientation: .portrait)
        let gameID = SurroundUITestContract.liveBannerCorrespondenceGameIDs[0]
        let mainDraft = "5backHomeMainDraft"
        let personalDraft = "6backHomePersonalDraft"

        func input() -> XCUIElement {
            element(ID.gameChatInput, in: app, matching: .textField)
        }

        func openOwnGameFromHome() {
            let home = element(ID.screenHome, in: app, matching: .scrollView)
            let entries = home.buttons.matching(identifier: ID.homeGame(gameID))
            for attempt in 0...4 {
                let viewport = app.descendants(matching: .any)
                    .matching(identifier: ID.screenHome).allElementsBoundByIndex.map(\.frame)
                    .filter { !$0.isEmpty && $0.intersects(app.frame) }
                    .reduce(app.frame) { $0.intersection($1) }.insetBy(dx: 8, dy: 8)
                XCTAssertFalse(viewport.isEmpty || viewport.isNull)
                let entry = entries.firstMatch
                if entry.exists,
                   viewport.contains(CGPoint(x: entry.frame.midX, y: entry.frame.midY)),
                   entry.isHittable {
                    tap(entry, description: "Reopen the exact own correspondence game", in: app)
                    element(ID.gameDetail(gameID), in: app)
                    return
                }
                guard attempt < 4 else { break }
                let delta = entry.exists ? entry.frame.midY - viewport.midY : viewport.height
                let distance = min(abs(delta), viewport.height * 0.6)
                let startY = delta >= 0 ? viewport.maxY : viewport.minY
                let origin = home.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(
                    dx: viewport.midX - home.frame.minX, dy: startY - home.frame.minY
                ))
                let end = origin.withOffset(CGVector(
                    dx: viewport.midX - home.frame.minX,
                    dy: startY + (delta >= 0 ? -distance : distance) - home.frame.minY
                ))
                start.press(forDuration: 0.05, thenDragTo: end,
                            withVelocity: .default, thenHoldForDuration: 0.1)
            }
            XCTFail("Expected the exact own-game card after bounded Home scrolling.")
        }

        func returnHome() {
            dismissSoftwareKeyboardIfNeeded(in: app)
            var back: XCUIElement?
            XCTAssertTrue(pollUntil(timeout: 10) {
                let native = app.buttons.matching(identifier: "BackButton")
                    .allElementsBoundByIndex.filter { $0.isHittable }
                if native.count == 1 {
                    back = native[0]
                    return true
                }
                guard native.isEmpty else { return false }
                let owned = app.buttons.matching(identifier: ID.gameBack)
                    .allElementsBoundByIndex.filter { $0.isHittable }
                if owned.count == 1 {
                    back = owned[0]
                    return true
                }
                guard owned.isEmpty else { return false }
                let titled = app.navigationBars.buttons.matching(NSPredicate(
                    format: "identifier != %@ AND (label == %@ OR label == %@)",
                    ID.gameActiveGamesButton, "Active games", "Back"
                )).allElementsBoundByIndex.filter { $0.isHittable }
                back = titled.count == 1 ? titled[0] : nil
                return back != nil
            }, "Expected the current game's unique Back control.")
            guard let back else { return }
            tap(back, description: "Pop Game Detail back to Home", in: app)
            element(ID.screenHome, in: app, matching: .scrollView)
            XCTAssertTrue(pollUntil(timeout: 10) {
                !app.descendants(matching: .any)
                    .matching(identifier: ID.gameDetail(gameID)).firstMatch.exists
            }, "Back must remove Game Detail, not merely dismiss its keyboard or popover.")
        }

        @discardableResult
        func requireDraft(_ expected: String, phase: String) -> Bool {
            let field = input()
            let retained = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", expected), object: field
            )
            guard waitWithFinalCheck(for: [retained], timeout: 10) == .completed else {
                keepScreenshot("Back-reopen draft failure – " + phase, in: app)
                let hierarchy = XCTAttachment(string: app.debugDescription)
                hierarchy.name = "Back-reopen draft failure – " + phase
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
                XCTFail("Back to Home and reopening must retain the exact \(phase) draft.")
                return false
            }
            return true
        }

        func selectMainChannel() {
            tap(ID.gameChatChannelPicker, in: app)
            tap(requiredMenuButton(ID.gameChatChannelMain, title: "Chat", in: app),
                description: "Main chat channel", in: app)
        }

        openOwnGameFromHome()
        typeDraft(mainDraft, in: app)
        selectPersonalChannel(in: app)
        let emptyPersonal = input()
        XCTAssertTrue((emptyPersonal.value as? String ?? "").isEmpty
                      || emptyPersonal.value as? String == emptyPersonal.placeholderValue)
        typeDraft(personalDraft, in: app)
        keepScreenshot("Distinct main and Personal drafts before Back", in: app)

        returnHome()
        openOwnGameFromHome()
        openGameChat(in: app)
        XCTAssertFalse(chatInputHasKeyboardFocus(in: app))
        XCTAssertEqual(element(ID.gameChatChannelPicker, in: app).value as? String, "Chat",
                       "Reopening starts on main Chat without exposing the Personal draft.")
        guard requireDraft(mainDraft, phase: "main after first reopen") else { return }
        selectPersonalChannel(in: app)
        guard requireDraft(personalDraft, phase: "Personal after first reopen") else { return }

        let personalInput = input()
        tap(personalInput, description: "Edit the restored Personal draft", in: app)
        // A tap can select the existing word. Collapse that selection through
        // the supported keyboard event before inserting an independent edit.
        personalInput.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        XCTAssertEqual(personalInput.value as? String, personalDraft)
        personalInput.typeText(".")
        XCTAssertTrue(pollUntil(timeout: 10) {
            guard let text = personalInput.value as? String else { return false }
            return text.count == personalDraft.count + 1
                && text.filter { $0 != "." } == personalDraft
        }, "The restored composer must accept an independent edit without losing its draft.")
        let editedPersonal = try XCTUnwrap(personalInput.value as? String)

        returnHome()
        openOwnGameFromHome()
        openGameChat(in: app)
        guard requireDraft(mainDraft, phase: "unchanged main after second reopen") else { return }
        selectPersonalChannel(in: app)
        guard requireDraft(editedPersonal, phase: "edited Personal after second reopen") else { return }
        selectMainChannel()
        guard requireDraft(mainDraft, phase: "main after independent channel selection") else { return }
        keepScreenshot("Back-reopen retained independent channel drafts and edit", in: app)
    }

    func testOwnGameSwitchingKeepsIndependentChatDrafts() throws {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
        ], orientation: .portrait)
        let gameIDs = SurroundUITestContract.liveBannerCorrespondenceGameIDs
        let firstID = gameIDs[0]
        let secondID = gameIDs[1]
        let popover = app.descendants(matching: .any)
            .matching(identifier: ID.gameActiveGamesPopover).firstMatch
        let firstDraft = "1firstGameDraft"
        let secondDraft = "2secondGameDraft"
        let firstNote = "3firstGamePersonal"
        let secondNote = "4secondGamePersonal"

        func input() -> XCUIElement {
            element(ID.gameChatInput, in: app, matching: .textField)
        }

        func assertDraft(_ text: String) {
            assertProperty("value", equals: text, of: input())
        }

        func assertEmptyDraft() {
            let field = input()
            let value = field.value as? String ?? ""
            XCTAssertTrue(value.isEmpty || value == field.placeholderValue,
                          "Another game or channel must not inherit an unsent draft.")
        }

        func openFirstOwnGame() {
            let home = element(ID.screenHome, in: app, matching: .scrollView)
            let entry = home.buttons.matching(identifier: ID.homeGame(firstID)).firstMatch
            for attempt in 0...4 {
                let viewport = app.descendants(matching: .any)
                    .matching(identifier: ID.screenHome).allElementsBoundByIndex.map(\.frame)
                    .filter { !$0.isEmpty && $0.intersects(app.frame) }
                    .reduce(app.frame) { $0.intersection($1) }.insetBy(dx: 8, dy: 8)
                XCTAssertFalse(viewport.isEmpty || viewport.isNull,
                               "Home must expose a visible content viewport.")
                if entry.exists,
                   viewport.contains(CGPoint(x: entry.frame.midX, y: entry.frame.midY)),
                   entry.isHittable {
                    tap(entry, description: "Open first own correspondence game", in: app)
                    element(ID.gameDetail(firstID), in: app)
                    return
                }
                guard attempt < 4 else { break }
                let delta = entry.exists ? entry.frame.midY - viewport.midY : viewport.height
                let distance = min(abs(delta), viewport.height * 0.6)
                let startY = delta >= 0 ? viewport.maxY : viewport.minY
                let origin = home.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(
                    dx: viewport.midX - home.frame.minX, dy: startY - home.frame.minY
                ))
                let end = origin.withOffset(CGVector(
                    dx: viewport.midX - home.frame.minX,
                    dy: startY + (delta >= 0 ? -distance : distance) - home.frame.minY
                ))
                start.press(forDuration: 0.05, thenDragTo: end,
                            withVelocity: .default, thenHoldForDuration: 0.1)
            }
            XCTFail("Expected the exact first own-game card after scoped Home scrolling.")
        }

        func switchTo(_ gameID: Int) {
            dismissSoftwareKeyboardIfNeeded(in: app)
            // The control is the chip for the live game on your move; a
            // touch and hold opens its popover, whose picker switches here.
            openGameControlPopover(in: app)
            XCTAssertTrue(popover.exists(within: 10))
            let entry = popover.buttons.matching(identifier: ID.gameActiveGamesEntry(gameID)).firstMatch
            XCTAssertTrue(entry.exists(within: 10))
            tap(entry, description: "Switch to own game \(gameID)", in: app)
            element(ID.gameDetail(gameID), in: app)
            XCTAssertTrue(pollUntil(timeout: 10) { !popover.exists },
                          "The chosen game must replace the popover.")
            openGameChat(in: app)
            XCTAssertFalse(chatInputHasKeyboardFocus(in: app),
                           "Returning to a game must not reopen its keyboard.")
            XCTAssertEqual(element(ID.gameChatChannelPicker, in: app).value as? String, "Chat",
                           "Game switching must retain the main-channel privacy policy.")
        }

        func selectMainChannel() {
            tap(ID.gameChatChannelPicker, in: app)
            tap(requiredMenuButton(ID.gameChatChannelMain, title: "Chat", in: app),
                description: "Main chat channel", in: app)
        }

        openFirstOwnGame()
        typeDraft(firstDraft, in: app)
        switchTo(secondID)
        assertEmptyDraft()
        typeDraft(secondDraft, in: app)
        switchTo(firstID)
        keepScreenshot("Own-game draft after first A-B-A return", in: app)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Own-game draft after first A-B-A return"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        // This must fail against the original product, which resets ChatSessionState.
        assertDraft(firstDraft)
        switchTo(secondID)
        assertDraft(secondDraft)

        switchTo(firstID)
        selectPersonalChannel(in: app)
        assertEmptyDraft()
        typeDraft(firstNote, in: app)
        switchTo(secondID)
        assertDraft(secondDraft)
        selectPersonalChannel(in: app)
        assertEmptyDraft()
        typeDraft(secondNote, in: app)
        switchTo(firstID)
        assertDraft(firstDraft)
        selectPersonalChannel(in: app)
        assertDraft(firstNote)
        switchTo(secondID)
        assertDraft(secondDraft)
        selectPersonalChannel(in: app)
        assertDraft(secondNote)

        switchTo(firstID)
        assertDraft(firstDraft)
        let field = input()
        tap(field, description: "Continue the restored first-game draft", in: app)
        field.typeText(".")
        // Tapping can position the caret inside the text; independently verify
        // that one new character was inserted without losing the original draft.
        XCTAssertTrue(pollUntil(timeout: 10) {
            guard let value = field.value as? String else { return false }
            return value.count == firstDraft.count + 1
                && value.replacingOccurrences(of: ".", with: "") == firstDraft
        })
        let editedDraft = try XCTUnwrap(field.value as? String)
        dismissSoftwareKeyboardIfNeeded(in: app)
        selectPersonalChannel(in: app)
        assertDraft(firstNote)
        selectMainChannel()
        assertDraft(editedDraft)
        keepScreenshot("Independent own-game and channel drafts retained", in: app)
    }

    func testChatVariationPreviewKeepsAnExitAcrossLayouts() throws {
        let app = launchContinuityScene(.activeGameBoard)
        let liveBoard = try boardValue(in: app)
        tapChatItem(
            ID.gameChatLine("app-store-chat-variation"),
            in: app, matching: .button
        )
        let previewBoard = try boardValue(in: app)
        XCTAssertEqual(previewBoard, "variation:91:ii-hh-hi-cq")
        element("game.chat.preview.return", in: app, matching: .button)

        changeLayout(toCompact: true, in: app)
        assertProperty(
            "value", equals: previewBoard, of: element(ID.gameBoard, in: app)
        )
        tap("game.chat.preview.return", in: app, matching: .button)
        assertProperty(
            "value", equals: liveBoard, of: element(ID.gameBoard, in: app)
        )
        XCTAssertFalse(app.buttons["game.chat.preview.return"].exists)

        changeLayout(toCompact: false, in: app)
        assertProperty(
            "value", equals: liveBoard, of: element(ID.gameBoard, in: app)
        )
    }

    func testCompactChatChangesPreserveTheRegularChatPreference() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad,
                      "This journey needs room for the regular game layout.")
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
            GameLayoutUITestContract.launchArgument,
        ])
        let gameID = SurroundUITestContract.screenshotPrimaryGameID

        func openGame() {
            let entry = primaryHomeGameEntry(in: app)
            tap(entry, description: "Open the fixture game", in: app)
            element(ID.gameDetail(gameID), in: app)
            element(ID.gameBoard, in: app)
        }

        func reopenInRegularLayout() {
            // Compact Chat can focus the composer. End input before leaving
            // so the navigation control remains accessible on a small layout.
            if chatInputHasKeyboardFocus(in: app) {
                dismissSoftwareKeyboardIfNeeded(in: app)
            }
            // The in-game control's base form shares the label iOS 18 gives Back.
            let backs = app.buttons.matching(NSPredicate(
                format: "identifier == %@ OR (identifier != %@ AND (label == %@ OR label == %@))",
                "BackButton", ID.gameActiveGamesButton, "Active games", "Back"
            ))
            var back: XCUIElement?
            let visibleBack = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                back = backs.allElementsBoundByIndex.first(where: { $0.isHittable })
                return back != nil
            }, object: nil)
            XCTAssertEqual(waitWithFinalCheck(for: [visibleBack], timeout: 10), .completed,
                           "Expected the game's visible Back control.")
            guard let back else { return }
            tap(back, description: "Return to Home", in: app)
            element(ID.screenHome, in: app)
            tap(GameLayoutUITestContract.regular, in: app, matching: .button)
            assertProperty("label", equals: "regular",
                           of: element(GameLayoutUITestContract.current, in: app))
            openGame()
        }

        openGame()
        openGameChat(in: app)
        changeLayout(toCompact: true, in: app)
        setGameChatVisible(false, in: app)
        reopenInRegularLayout()
        element(ID.gameChatLog, in: app)
        XCTAssertTrue(gameToolbarToggleIsOn(gameChatControl(in: app)),
                      "Closing Chat in compact layout must preserve the saved regular open state.")

        setGameChatVisible(false, in: app)
        changeLayout(toCompact: true, in: app)
        openGameChat(in: app)
        reopenInRegularLayout()
        XCTAssertFalse(app.scrollViews[ID.gameChatLog].exists,
                       "Opening Chat in compact layout must preserve the saved regular closed state.")
        XCTAssertFalse(gameToolbarToggleIsOn(gameChatControl(in: app)))
    }

    func testMovePreviewKeepsAnExitAcrossLayouts() throws {
        let app = launchContinuityScene(.activeGameBoard)
        let liveBoard = try boardValue(in: app)
        tapChatItem(ID.gameChatMove(91), in: app, matching: .button)
        let previewBoard = try boardValue(in: app)
        XCTAssertNotEqual(previewBoard, liveBoard)

        changeLayout(toCompact: true, in: app)
        assertProperty(
            "value", equals: previewBoard, of: element(ID.gameBoard, in: app)
        )
        changeLayout(toCompact: false, in: app)
        tap("game.chat.preview.return", in: app, matching: .button)
        assertProperty(
            "value", equals: liveBoard, of: element(ID.gameBoard, in: app)
        )
    }

    func testInitialAnalyzeStateStartsAtCurrentPositionWithoutFixtureReseeding() throws {
        let liveApp = launchNativeGame()
        let currentBoard = try boardValue(in: liveApp)
        liveApp.terminate()

        // The scene initializes GameDetailInteraction(panel: .analyze), but
        // never assigns SingleGameView's selected position or toggles its mode.
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.initialGameAnalysis.rawValue,
        ])
        element(ID.gameAnalyzeControlBar, in: app)
        assertProperty("value", equals: currentBoard, of: element(ID.gameBoard, in: app))
        let previous = element(ID.gameAnalyzePrevious, in: app, matching: .button)
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: previous
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [enabled], timeout: 10), .completed,
            "Initial Analyze must select the current position before any user interaction."
        )

        tap(previous, description: "Explore the previous move", in: app)
        XCTAssertNotEqual(try boardValue(in: app), currentBoard)
        tap(ID.gameAnalyzeNext, in: app, matching: .button)
        assertProperty("value", equals: currentBoard, of: element(ID.gameBoard, in: app))
    }

    func testAnalyzeOffAndOnPreservesPositionAndToolInBothLayouts() throws {
        for compact in [false, true] {
            let app = compact ? launchContinuityScene(.activeGameBoard) : launchNativeGame()
            let liveBoard = try boardValue(in: app)
            if compact { changeLayout(toCompact: true, in: app) }
            func setAnalyzing(_ analyzing: Bool) {
                setGameAnalyzing(analyzing, in: app)
            }
            setAnalyzing(true)
            tap(ID.gameAnalyzePrevious, in: app, matching: .button)
            let exploredBoard = try boardValue(in: app)
            XCTAssertNotEqual(exploredBoard, liveBoard)
            tap(ID.gameAnalyzeMarkerMenu, in: app)
            tap(analyzeMenuItem(ID.gameAnalyzeMarkerTool("letters"), catalystTitle: "Letters", in: app),
                description: "Letters marker tool", in: app)

            let selectedTool = try XCTUnwrap(element(ID.gameAnalyzeMarkerMenu, in: app).value as? String)
            setAnalyzing(false)
            assertProperty("value", equals: liveBoard, of: element(ID.gameBoard, in: app))
            setAnalyzing(true)
            assertProperty("value", equals: exploredBoard, of: element(ID.gameBoard, in: app))
            assertProperty("value", equals: selectedTool, of: element(ID.gameAnalyzeMarkerMenu, in: app))
            setAnalyzing(false)
            app.terminate()
        }
    }

    /// Analyze's own estimate: More › Estimate score estimates the selected
    /// position, its chip takes the editing tools' place, the estimate
    /// follows the arrows, and the game itself never carries it.
    func testAnalyzeEstimateFollowsTheSelectionAndEndsWithAnalyze() throws {
        let app = launchNativeGame(additionalLaunchArguments: ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"])
        let liveBoard = try boardValue(in: app)
        setGameAnalyzing(true, in: app)
        element(ID.gameAnalyzeMarkerMenu, in: app)

        func estimate() -> XCUIElement {
            tap(ID.gameAnalyzeActionsMenu, in: app)
            tap(analyzeMenuItem("game.analyze.estimate", catalystTitle: "Estimate score", in: app),
                description: "Estimate the selected position", in: app)
            return element("game.analyze.estimate.clear", in: app, matching: .button)
        }
        func showsLead(_ chip: XCUIElement) -> Bool {
            let value = chip.value as? String ?? ""
            return value.contains(" by ") || value == "Even"
        }
        let markerMenu = app.descendants(matching: .any).matching(identifier: ID.gameAnalyzeMarkerMenu).firstMatch

        let chip = estimate()
        XCTAssertEqual(chip.label, "Estimate, Clear estimates")
        XCTAssertTrue(pollUntil(timeout: 60) { showsLead(chip) }, "The chip carries the lead once it has come")
        XCTAssertFalse(markerMenu.exists, "The editing tools give way to the chip")
        assertProperty("value", equals: liveBoard, of: element(ID.gameBoard, in: app))
        keepScreenshot("Analyze estimate – latest position", in: app)

        tap(ID.gameAnalyzePrevious, in: app, matching: .button)
        XCTAssertNotEqual(try boardValue(in: app), liveBoard)
        XCTAssertTrue(chip.exists, "The estimate follows the selected position")
        XCTAssertTrue(pollUntil(timeout: 60) { showsLead(chip) })
        keepScreenshot("Analyze estimate – previous position", in: app)

        tap(chip, description: "Clear the Analyze estimate", in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !chip.exists })
        XCTAssertTrue(markerMenu.exists(within: 10), "Clearing the estimate returns the editing tools")

        // An estimate made in Analyze ends with it, and the game's own
        // position, which the clocks and the main action read, never had it.
        let again = estimate()
        XCTAssertTrue(pollUntil(timeout: 60) { showsLead(again) })
        setGameAnalyzing(false, in: app)
        assertProperty("value", equals: liveBoard, of: element(ID.gameBoard, in: app))
        XCTAssertFalse(app.buttons["game.estimate.clear"].exists,
                       "An Analyze estimate must not reach the game's position")
        for clock in ["game.clock.black", "game.clock.white"] {
            let value = element(clock, in: app, matching: .button).value as? String ?? ""
            XCTAssertFalse(value.contains("estimate:"), "\(clock): \(value)")
        }
        setGameAnalyzing(true, in: app)
        element(ID.gameAnalyzeMarkerMenu, in: app)
        XCTAssertFalse(app.buttons["game.analyze.estimate.clear"].exists,
                       "Reopening Analyze starts without the earlier estimate")
    }

    /// Taps candidate points until one takes a stone in Analyze, and returns
    /// it with the board it played.
    private func playAnalysisStone(on board: XCUIElement, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) throws -> (CGVector, String) {
        let before = try boardValue(in: app)
        var played: (CGVector, String)?
        for candidate in [CGVector(dx: 0.5, dy: 0.5), CGVector(dx: 0.24, dy: 0.5), CGVector(dx: 0.5, dy: 0.24),
                          CGVector(dx: 0.76, dy: 0.76), CGVector(dx: 0.08, dy: 0.5), CGVector(dx: 0.92, dy: 0.08)] {
            board.coordinate(withNormalizedOffset: candidate).tap()
            if pollUntil(timeout: 3, condition: { (try? self.boardValue(in: app)) != before }) {
                played = (candidate, try boardValue(in: app))
                break
            }
        }
        return try XCTUnwrap(played, "Analyze took no stone at any candidate point", file: file, line: line)
    }

    /// Zen keeps Analyze open beneath it and lets the game be estimated.
    /// Coming back from Zen, Analyze takes the board again: the estimate ends,
    /// the clocks lose its badge, and the board takes stones. It used to keep
    /// the estimate and take none.
    func testAnEstimateMadeInZenEndsWhenAnalyzeComesBack() throws {
        let app = launchNativeGame(additionalLaunchArguments: ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"])
        let liveBoard = try boardValue(in: app)
        setGameAnalyzing(true, in: app)
        element(ID.gameAnalyzeMarkerMenu, in: app)
        let board = element(ID.gameBoard, in: app)
        let (point, playedBoard) = try playAnalysisStone(on: board, in: app)
        tap(ID.gameAnalyzePrevious, in: app, matching: .button)
        assertProperty("value", equals: liveBoard, of: element(ID.gameBoard, in: app))

        activateZenControl(ID.gameZenEnter, in: app)
        element(ID.gameZenExit, in: app)
        tap(ID.gameActionsMenu, in: app, matching: .button)
        tap(app.buttons["Estimate score"].firstMatch, description: "Estimate the game in Zen", in: app)
        XCTAssertTrue(app.buttons["game.estimate.clear"].firstMatch.exists(within: 60),
                      "Zen shows the Estimate chip")
        tap(ID.gameZenExit, in: app, matching: .button)
        element(ID.gameAnalyzeControlBar, in: app)
        element(ID.gameAnalyzeMarkerMenu, in: app)
        for clock in ["game.clock.black", "game.clock.white"] {
            let value = element(clock, in: app, matching: .button)
            XCTAssertTrue(pollUntil(timeout: 10) { !((value.value as? String) ?? "").contains("estimate:") },
                          "\(clock): \(value.value ?? "")")
        }
        board.coordinate(withNormalizedOffset: point).tap()
        XCTAssertTrue(pollUntil(timeout: 5) { (try? self.boardValue(in: app)) == playedBoard },
                      "Analyze takes a stone after the Zen round trip")
        keepScreenshot("Analyze after an estimate in Zen", in: app)
        setGameAnalyzing(false, in: app)
        XCTAssertFalse(app.buttons["game.estimate.clear"].firstMatch.exists(within: 2),
                       "The estimate made in Zen ended with it")
    }

    /// An estimate on the game's position that this window did not ask for,
    /// as from another window on the same game, stays with the game: Analyze
    /// neither draws it nor waits on it, and leaving Analyze finds it there.
    func testAnalyzeLeavesAnEstimateItDidNotAskFor() throws {
        let app = launchNativeGame(additionalLaunchArguments: [
            SurroundUITestContract.gameDetailClockStateLaunchArgument, "estimate-white",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ])
        XCTAssertTrue(app.buttons["game.estimate.clear"].firstMatch.exists(within: 10))
        setGameAnalyzing(true, in: app)
        element(ID.gameAnalyzeMarkerMenu, in: app)
        XCTAssertFalse(app.buttons["game.analyze.estimate.clear"].exists, "Analyze has no estimate of its own")
        _ = try playAnalysisStone(on: element(ID.gameBoard, in: app), in: app)
        keepScreenshot("Analyze over an estimate it did not ask for", in: app)
        setGameAnalyzing(false, in: app)
        XCTAssertTrue(app.buttons["game.estimate.clear"].firstMatch.exists(within: 10),
                      "The game's estimate is still there")
    }

    func testFocusedChatProfileRoundTripKeepsDraftWithoutRestoringKeyboard() {
        let app = launchNativeGame()
        let draft = "Keep this draft while viewing the player"
        typeDraft(draft, in: app)
        let avatar = element(ID.profileBannerAvatarEntry(SurroundUITestContract.profileFixtureOpponentID),
                             in: app, matching: .button)
        let profile = app.descendants(matching: .any).matching(identifier: ID.profileLoaded).firstMatch
        tap(avatar, description: "Opponent avatar", in: app)
        if !profile.exists(within: 5) {
            // With the on-screen keyboard up, a first tap outside chat only
            // ends editing; it must not also act on what it lands on.
            XCTAssertFalse(chatInputHasKeyboardFocus(in: app))
            tap(avatar, description: "Opponent avatar", in: app)
        }
        element(ID.profileLoaded, in: app)
        navigateBackFromPlayerProfile(in: app)

        let input = element(ID.gameChatInput, in: app, matching: .textField)
        assertProperty("value", equals: draft, of: input)
        XCTAssertFalse(chatInputHasKeyboardFocus(in: app))
        tap(input, description: "Resume the retained draft", in: app)
        input.typeText(".")
        // A deliberate tap places the caret at the tapped point, which need
        // not be the end of the retained text. Verify editing preserves it.
        let edited = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = input.value as? String else { return false }
            return value.count == draft.count + 1
                && value.replacingOccurrences(of: ".", with: "") == draft
        }, object: nil)
        XCTAssertEqual(waitWithFinalCheck(for: [edited], timeout: 10), .completed)
    }

    func testFocusedChatTabRoundTripKeepsDraftWithoutRestoringKeyboard() {
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let gameID = SurroundUITestContract.screenshotPrimaryGameID
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ], orientation: phone ? .portrait : .landscapeLeft)
        func openGame() {
            let entry = phone
                ? elementAfterScrolling(ID.homeGame(gameID), in: app)
                : primaryHomeGameEntry(in: app)
            tap(entry, description: "Open the fixture game", in: app)
            element(ID.gameBoard, in: app)
        }

        openGame()
        let draft = "Keep this draft while checking Public Games"
        typeDraft(draft, in: app)
        if phone {
            // Game Detail hides the phone's tab bar. Go back while the
            // field is focused, then reopen the game after switching tabs.
            guard let back = visibleGameBack(in: app) else { return }
            tap(back, description: "Back to Home with a focused draft", in: app)
            element(ID.screenHome, in: app)
        }
        selectMainNavigation(ID.navigationPublicGames, in: app)
        element(ID.screenPublicGames, in: app)
        selectMainNavigation(ID.navigationHome, in: app)
        if phone {
            openGame()
            openGameChat(in: app)
        }
        assertProperty("value", equals: draft,
                       of: element(ID.gameChatInput, in: app, matching: .textField))
        XCTAssertFalse(chatInputHasKeyboardFocus(in: app))
    }

    func testOrdinaryChatZenRoundTripKeepsDraftWithoutRestoringKeyboard() {
        let app = launchNativeGame()
        let draft = "Keep this draft while concentrating on the board"
        typeDraft(draft, in: app)
        // Dismissing the keyboard is deliberate; entering and leaving Zen
        // must preserve the draft without restoring keyboard focus.
        dismissSoftwareKeyboardIfNeeded(in: app)
        activateZenControl(ID.gameZenEnter, in: app)
        element(ID.gameZenExit, in: app)
        tap(ID.gameZenExit, in: app, matching: .button)
        assertProperty("value", equals: draft,
                       of: element(ID.gameChatInput, in: app, matching: .textField))
        XCTAssertFalse(chatInputHasKeyboardFocus(in: app))
    }

    func testChatPreviewFitsLargestDynamicTypeInBothRegularLayouts() throws {
        let app = launchNativeGame(additionalLaunchArguments: [
            "-UIPreferredContentSizeCategoryName",
            UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
        ])
        let liveBoard = try boardValue(in: app)
        tapChatItem(ID.gameChatLine("app-store-chat-variation"), in: app, matching: .button)
        assertProperty("value", equals: "variation:91:ii-hh-hi-cq", of: element(ID.gameBoard, in: app))
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let board = element(ID.gameBoard, in: app)
            let returnButton = element("game.chat.preview.return", in: app, matching: .button)
            let fits = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let window = app.windows.firstMatch.frame.insetBy(dx: -1, dy: -1)
                return board.frame.width > 100 && board.frame.height > 100
                    && abs(board.frame.width - board.frame.height) <= 1
                    && window.contains(board.frame) && window.contains(returnButton.frame)
                    && !returnButton.frame.insetBy(dx: 1, dy: 1).intersects(board.frame)
            }, object: nil)
            let result = waitWithFinalCheck(for: [fits], timeout: 10)
            keepScreenshot("Chat preview – largest Dynamic Type – \(orientation.rawValue)", in: app)
            XCTAssertEqual(result, .completed,
                           "The full board and the chip in the main action's place must fit without overlapping at the largest text size. Window: \(app.windows.firstMatch.frame); board: \(board.frame); chip: \(returnButton.frame).")
            XCTAssertTrue(returnButton.isHittable)
        }
        tap("game.chat.preview.return", in: app, matching: .button)
        assertProperty("value", equals: liveBoard, of: element(ID.gameBoard, in: app))
    }

    func testOrdinaryChatDraftAndChannelSurviveLayouts() {
        let app = launchContinuityScene(.gameChat)
        selectPersonalChannel(in: app)
        let channel = element(ID.gameChatChannelPicker, in: app)
        let channelValue = channel.value as? String
        XCTAssertNotNil(channelValue)
        let draft = "A thought to finish after folding"
        typeDraft(draft, in: app)

        // First transition happens while the composer owns keyboard focus.
        changeLayout(toCompact: true, in: app)
        assertProperty(
            "value", equals: draft,
            of: element(ID.gameChatInput, in: app, matching: .textField)
        )
        XCTAssertEqual(channel.value as? String, channelValue)
        dismissSoftwareKeyboardIfNeeded(in: app)

        // A deliberately dismissed keyboard should stay dismissed when the
        // replacement composer appears; its draft remains independently alive.
        changeLayout(toCompact: false, in: app)
        assertProperty(
            "value", equals: draft,
            of: element(ID.gameChatInput, in: app, matching: .textField)
        )
        XCTAssertFalse(chatInputHasKeyboardFocus(in: app))
        changeLayout(toCompact: true, in: app)
        assertProperty(
            "value", equals: draft,
            of: element(ID.gameChatInput, in: app, matching: .textField)
        )
        XCTAssertFalse(chatInputHasKeyboardFocus(in: app))
        XCTAssertEqual(channel.value as? String, channelValue)
    }

    func testPanelSwitchesRetainWorkWithoutRestoringHiddenPanelsAcrossLayouts() throws {
        let app = launchContinuityScene(.gameAnalysis)
        let initialBoard = try boardValue(in: app)
        let draft = "Keep this thought while exploring the next move"
        typeDraft(draft, in: app)
        dismissSoftwareKeyboardIfNeeded(in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: ID.gameAnalyzeControlBar).firstMatch.exists)
        setGameAnalyzing(true, in: app)
        XCTAssertFalse(app.textFields[ID.gameChatInput].exists)
        tap(ID.gameAnalyzeNext, in: app, matching: .button)
        let exploredBoard = try boardValue(in: app)
        XCTAssertNotEqual(exploredBoard, initialBoard)
        for compact in [true, false] {
            changeLayout(toCompact: compact, in: app)
            assertProperty("value", equals: exploredBoard, of: element(ID.gameBoard, in: app))
            XCTAssertFalse(app.textFields[ID.gameChatInput].exists,
                           "Resizing preserves Analyze as the only open panel")
        }
        openGameChat(in: app)
        assertProperty("value", equals: draft, of: element(ID.gameChatInput, in: app, matching: .textField))
        setGameChatVisible(false, in: app)
        let liveBoard = try boardValue(in: app)
        changeLayout(toCompact: true, in: app)
        activateZenControl(ID.gameZenEnter, in: app)
        element(ID.gameZenExit, in: app)
        changeLayout(toCompact: false, in: app)
        assertProperty("value", equals: liveBoard, of: element(ID.gameBoard, in: app))
        tap(ID.gameZenExit, in: app, matching: .button)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: ID.gameAnalyzeControlBar).firstMatch.exists,
                       "Exiting Zen preserves Play rather than restoring a hidden panel")
        XCTAssertFalse(app.textFields[ID.gameChatInput].exists)
        setGameAnalyzing(true, in: app)
        assertProperty("value", equals: exploredBoard, of: element(ID.gameBoard, in: app))
        openGameChat(in: app)
        assertProperty("value", equals: draft, of: element(ID.gameChatInput, in: app, matching: .textField))
    }

    func testAnalysisAndExplicitChatRetainWorkAcrossNativeRotation() throws {
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom != .pad,
            "This journey exercises the two regular iPad arrangements."
        )
        let app = launchNativeGame()
        XCTAssertFalse(gameToolbarToggleIsOn(gameAnalyzeControl(in: app)))
        XCTAssertFalse(gameToolbarToggleIsOn(gameChatControl(in: app)))
        XCTAssertFalse(app.textFields[ID.gameChatInput].exists,
                       "Chat starts closed until the user requests it.")
        setGameAnalyzing(true, in: app)
        tap(ID.gameAnalyzePrevious, in: app, matching: .button)
        tap(ID.gameAnalyzeMarkerMenu, in: app)
        tap(analyzeMenuItem(ID.gameAnalyzeMarkerTool("letters"), catalystTitle: "Letters", in: app),
            description: "Letters marker tool", in: app)
        element(ID.gameBoard, in: app)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let markedBoard = try boardValue(in: app)
        XCTAssertTrue(markedBoard.contains("|marks:A="))
        let markerTool = try XCTUnwrap(element(ID.gameAnalyzeMarkerMenu, in: app).value as? String)

        XCUIDevice.shared.orientation = .portrait
        let portrait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.height > app.frame.width
        }, object: nil)
        XCTAssertEqual(waitWithFinalCheck(for: [portrait], timeout: 10), .completed)
        assertProperty("value", equals: markedBoard, of: element(ID.gameBoard, in: app))
        assertProperty("value", equals: markerTool, of: element(ID.gameAnalyzeMarkerMenu, in: app))
        XCTAssertFalse(app.textFields[ID.gameChatInput].exists)

        let draft = "Keep this marked position while rotating"
        typeDraft(draft, in: app)
        dismissSoftwareKeyboardIfNeeded(in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: ID.gameAnalyzeControlBar).firstMatch.exists,
                       "Chat replaces Analyze while preserving its work")
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)
        XCTAssertEqual(waitWithFinalCheck(for: [landscape], timeout: 10), .completed)
        assertProperty("value", equals: draft, of: element(ID.gameChatInput, in: app, matching: .textField))
        XCTAssertFalse(chatInputHasKeyboardFocus(in: app))
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: ID.gameAnalyzeControlBar).firstMatch.exists)
        setGameAnalyzing(true, in: app)
        assertProperty("value", equals: markedBoard, of: element(ID.gameBoard, in: app))
        assertProperty("value", equals: markerTool, of: element(ID.gameAnalyzeMarkerMenu, in: app))
        XCTAssertFalse(app.textFields[ID.gameChatInput].exists)
        openGameChat(in: app)
        assertProperty("value", equals: draft, of: element(ID.gameChatInput, in: app, matching: .textField))
    }

    func testPhoneAnalysisAndChatRetainWorkAcrossNativeRotation() throws {
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom != .phone,
            "This journey exercises the phone's compact portrait arrangement."
        )
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
        ], orientation: .portrait)
        tap(ID.gameAnalyzeMarkerMenu, in: app)
        tap(analyzeMenuItem(ID.gameAnalyzeMarkerTool("letters"), catalystTitle: "Letters", in: app),
            description: "Letters marker tool", in: app)
        element(ID.gameBoard, in: app)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let markedBoard = try boardValue(in: app)
        XCTAssertTrue(markedBoard.contains("|marks:A="))
        let markerTool = try XCTUnwrap(element(ID.gameAnalyzeMarkerMenu, in: app).value as? String)

        let draft = "Keep this phone draft while rotating"
        typeDraft(draft, in: app)
        dismissSoftwareKeyboardIfNeeded(in: app)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(pollUntil(timeout: 10) { app.frame.width > app.frame.height })
        assertProperty("value", equals: draft,
                       of: element(ID.gameChatInput, in: app, matching: .textField))
        XCTAssertFalse(chatInputHasKeyboardFocus(in: app))
        setGameChatVisible(false, in: app)
        setGameAnalyzing(true, in: app)
        assertProperty("value", equals: markedBoard, of: element(ID.gameBoard, in: app))
        assertProperty("value", equals: markerTool, of: element(ID.gameAnalyzeMarkerMenu, in: app))

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(pollUntil(timeout: 10) { app.frame.height > app.frame.width })
        assertProperty("value", equals: markedBoard, of: element(ID.gameBoard, in: app))
        openGameChat(in: app)
        assertProperty("value", equals: draft,
                       of: element(ID.gameChatInput, in: app, matching: .textField))
        keepScreenshot("Phone analysis and chat retained through rotation", in: app)
    }

    #if !targetEnvironment(macCatalyst)
    /// Chat's rows used to be lazy, so their heights were estimates. As an
    /// iPhone turned, an estimate could move the list and the move change the
    /// estimate. The reader lost their place, Chat came back empty, or the
    /// app hung.
    func testALongChatKeepsItsPlaceAcrossNativeRotation() throws {
        try XCTSkipIf(isDuo, "XCUIDevice turns neither the Duo nor its window.")
        let app = launchLongChat()
        turn(app, keeping: "the latest message") { $0.last == SurroundUITestContract.longChatLineCount }

        for _ in 1...2 {
            // A busy host can lose a swipe: UIKit keeps a touch from the app
            // until SpringBoard has ruled it is none of its gestures, and
            // SpringBoard may get to it only once the finger has lifted.
            var swiped: LongChat?
            for _ in 1...3 where swiped?.linesOnScreen.contains(SurroundUITestContract.longChatLineCount) ?? true {
                element(ID.gameChatLog, in: app, matching: .scrollView).swipeDown()
                swiped = settledLongChat(in: app)
            }
            let chat = try XCTUnwrap(swiped)
            XCTAssertFalse(chat.linesOnScreen.contains(SurroundUITestContract.longChatLineCount))
            let place = try XCTUnwrap(chat.readersLine)
            turn(app, keeping: "message \(place)") { $0.contains(place) }
        }
        goBackToTheEndOfTheLongChat(in: app)
    }

    /// Chat opens with the latest messages only. Earlier ones join above as
    /// the reader gets near them. They must not move the reader, who would
    /// come near the next ones and so run on to the start of the chat.
    func testEarlierMessagesOfALongChatJoinAsTheReaderGoesBack() throws {
        let app = launchLongChat()
        let chatLog = element(ID.gameChatLog, in: app, matching: .scrollView)
        var chat = settledLongChat(in: app)
        let opened = chat.rows.count
        for _ in 1...5 where chat.rows.count == opened {
            let place = try XCTUnwrap(chat.linesOnScreen.first)
            chatLog.swipeDown(velocity: .fast)
            chat = settledLongChat(in: app)
            XCTAssertGreaterThan(try XCTUnwrap(chat.linesOnScreen.first), place - 100, "One swipe went back too far.")
        }
        XCTAssertGreaterThan(chat.rows.count, opened, "Earlier messages join.")

        // The messages follow the finger, also when others join above. The
        // swipes can bring in several batches, and then it takes more drags
        // to get near the first message again.
        let laidOut = chat.rows.count
        for drag in 1...15 where drag <= 5 || chat.rows.count == laidOut {
            let place = try XCTUnwrap(chat.linesOnScreen.first), before = try XCTUnwrap(chat.rows[place])
            let distance = chat.list.height / 2
            let start = chatLog.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            // The finger rests before it moves. On a busy host the app or
            // SpringBoard can get to a touch late, and the list then follows
            // the finger only from where it has got to by then. Half a second
            // would select text.
            start.press(forDuration: 0.4, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
            chat = settledLongChat(in: app)
            // The drag starts to move the list some 10 points on.
            XCTAssertEqual(try XCTUnwrap(chat.rows[place]).minY - before.minY, distance - 10, accuracy: 25)
        }
        XCTAssertGreaterThan(chat.rows.count, laidOut, "No messages joined while the finger moved the list.")

        for _ in 1...20 where (chat.linesOnScreen.first ?? 0) > SurroundUITestContract.longChatEarlierLine {
            chatLog.swipeDown(velocity: .fast)
            chat = settledLongChat(in: app)
            let lines = chat.linesOnScreen
            XCTAssertEqual(lines, lines.first.map { Array($0..<$0 + lines.count) })
        }
        let place = try XCTUnwrap(chat.readersLine)
        XCTAssertLessThanOrEqual(place, SurroundUITestContract.longChatEarlierLine + 1)

        // Chat comes back where the reader left it.
        setGameChatVisible(false, in: app)
        openGameChat(in: app)
        XCTAssertTrue(settledLongChatLines(in: app).contains(place))

        goBackToTheEndOfTheLongChat(in: app)
    }

    /// The game with the long chat, upright, its chat open at the latest message.
    private func launchLongChat() -> XCUIApplication {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.activeGameBoard.rawValue,
            SurroundUITestContract.longChatLaunchArgument,
        ], orientation: .portrait)
        openGameChat(in: app)
        XCTAssertEqual(settledLongChatLines(in: app).last, SurroundUITestContract.longChatLineCount,
                       "Chat opens at its latest message.")
        return app
    }

    private func goBackToTheEndOfTheLongChat(in app: XCUIApplication,
                                             file: StaticString = #filePath, line: UInt = #line) {
        var lines: [Int] = []
        for _ in 1...20 where lines.last != SurroundUITestContract.longChatLineCount {
            element(ID.gameChatLog, in: app, matching: .scrollView).swipeUp(velocity: .fast)
            lines = settledLongChatLines(in: app, file: file, line: line)
        }
        XCTAssertEqual(lines.last, SurroundUITestContract.longChatLineCount, file: file, line: line)
    }

    /// Turns the device on its side and upright again, twice. Each time the
    /// list must settle with lines on screen that meet the condition.
    private func turn(_ app: XCUIApplication, keeping place: String, untilLines areRight: ([Int]) -> Bool,
                      file: StaticString = #filePath, line: UInt = #line) {
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            turnWindow(to: orientation, in: app, file: file, line: line)
            var lines: [Int] = []
            XCTAssertTrue(pollUntil(timeout: 20) {
                let previous = lines
                lines = longChat(in: app).linesOnScreen
                return areRight(lines) && lines == previous
            }, "Chat lost \(place) in orientation \(orientation.rawValue): \(lines)", file: file, line: line)
        }
    }

    /// The long chat as laid out: its list, and its lines by number, those
    /// above and below the visible part too.
    private struct LongChat: Equatable {
        var list = CGRect.zero
        var rows: [Int: CGRect] = [:]

        /// Those whose middle is on screen, from the top.
        var linesOnScreen: [Int] {
            rows.filter { list.minY < $0.value.midY && $0.value.midY < list.maxY }
                .sorted { $0.value.midY < $1.value.midY }.map(\.key)
        }

        /// The first that is there in full. Chat may take it or the one
        /// before it, cut in half, for the line the reader is at.
        var readersLine: Int? { linesOnScreen.first { rows[$0]!.minY >= list.minY } }
    }

    private func settledLongChatLines(in app: XCUIApplication,
                                      file: StaticString = #filePath, line: UInt = #line) -> [Int] {
        settledLongChat(in: app, file: file, line: line).linesOnScreen
    }

    /// The long chat, once two reads agree.
    private func settledLongChat(in app: XCUIApplication,
                                 file: StaticString = #filePath, line: UInt = #line) -> LongChat {
        var chat = LongChat()
        XCTAssertTrue(pollUntil(timeout: 20) {
            let previous = chat
            chat = longChat(in: app)
            return !chat.rows.isEmpty && chat == previous
        }, "Chat's list did not come to rest.", file: file, line: line)
        return chat
    }

    private func longChat(in app: XCUIApplication) -> LongChat {
        guard let chatLog = listedSnapshot(of: app.scrollViews[ID.gameChatLog].firstMatch) else { return LongChat() }
        let numbers = Dictionary(uniqueKeysWithValues: (1...SurroundUITestContract.longChatLineCount).map {
            (ID.gameChatLine(SurroundUITestContract.longChatLineID($0)), $0)
        })
        var chat = LongChat(list: chatLog.frame)
        func collect(_ element: XCUIElementSnapshot) {
            if let number = numbers[element.identifier] { chat.rows[number] = element.frame }
            element.children.forEach(collect)
        }
        collect(chatLog)
        return chat
    }
    #endif

    func testSharingKeepsDraftAndAnalysisSessionAcrossLayouts() throws {
        let app = launchContinuityScene(.gameAnalysis)
        // The narrow analysis pane intentionally drops adjacent-branch buttons.
        // Either destination gives this journey a non-live position to mark.
        let nextBranch = app.buttons[ID.gameAnalyzeNextBranch]
        tap(nextBranch.exists ? ID.gameAnalyzeNextBranch : ID.gameAnalyzePrevious,
            in: app, matching: .button)
        tap(ID.gameAnalyzeMarkerMenu, in: app)
        tap(
            analyzeMenuItem(
                ID.gameAnalyzeMarkerTool("letters"),
                catalystTitle: "Letters", in: app
            ),
            description: "Letters marker tool", in: app
        )
        element(ID.gameBoard, in: app)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .tap()
        let sourceBoard = try boardValue(in: app)
        XCTAssertTrue(sourceBoard.contains("|marks:A="))
        let sourceTool = try XCTUnwrap(
            element(ID.gameAnalyzeMarkerMenu, in: app).value as? String
        )
        tap(ID.gameAnalyzeActionsMenu, in: app)
        tap(
            analyzeMenuItem(
                ID.gameAnalyzeShare,
                catalystTitle: "Share variation in chat", in: app
            ),
            description: "Share variation in chat", in: app
        )
        selectPersonalChannel(in: app)
        let draftName = "Marked branch after folding"
        typeDraft(draftName, in: app)
        let frozenPreview = try XCTUnwrap(
            element(ID.gameVariationSharePreview, in: app).value as? String
        )
        let channelValue = try XCTUnwrap(
            element(ID.gameChatChannelPicker, in: app).value as? String
        )
        dismissSoftwareKeyboardIfNeeded(in: app)

        for compact in [true, false, true] {
            changeLayout(toCompact: compact, in: app)
            assertProperty(
                "value", equals: frozenPreview,
                of: element(ID.gameVariationSharePreview, in: app)
            )
            assertProperty(
                "value", equals: draftName,
                of: element(ID.gameChatInput, in: app, matching: .textField)
            )
            assertProperty(
                "value", equals: channelValue,
                of: element(ID.gameChatChannelPicker, in: app)
            )
            XCTAssertTrue(element(ID.gameVariationShareCancel, in: app).isHittable)
            XCTAssertTrue(element(ID.gameChatSend, in: app).isHittable)
        }

        tap(ID.gameVariationShareCancel, in: app, matching: .button)
        setGameAnalyzing(true, in: app)
        assertProperty(
            "value", equals: sourceBoard, of: element(ID.gameBoard, in: app)
        )
        assertProperty(
            "value", equals: sourceTool,
            of: element(ID.gameAnalyzeMarkerMenu, in: app)
        )
        changeLayout(toCompact: false, in: app)
        assertProperty(
            "value", equals: sourceBoard, of: element(ID.gameBoard, in: app)
        )
    }

    func testForwardRemembersSelectedBranchAcrossLayouts() throws {
        let app = launchContinuityScene(.gameAnalysis)
        tap(ID.gameAnalyzeNextBranch, in: app, matching: .button)
        tap(ID.gameAnalyzePrevious, in: app, matching: .button)
        let preferredChild = try boardValue(in: app)
        XCTAssertTrue(preferredChild.contains("bn-bm-bo-cf"))
        tap(ID.gameAnalyzePrevious, in: app, matching: .button)
        let fork = try boardValue(in: app)
        XCTAssertNotEqual(fork, preferredChild)

        changeLayout(toCompact: true, in: app)
        assertProperty("value", equals: fork, of: element(ID.gameBoard, in: app))
        tap(ID.gameAnalyzeNext, in: app, matching: .button)
        assertProperty(
            "value", equals: preferredChild, of: element(ID.gameBoard, in: app)
        )

        tap(ID.gameAnalyzePrevious, in: app, matching: .button)
        changeLayout(toCompact: false, in: app)
        tap(ID.gameAnalyzeNext, in: app, matching: .button)
        assertProperty(
            "value", equals: preferredChild, of: element(ID.gameBoard, in: app)
        )
    }

    /// A link opens a game in one tab while another tab shows it. The two
    /// pages share the game's chat, and the one that is left can say goodbye
    /// last, as on iOS 18.6 and 26.5. That once ended the chat of the page on
    /// screen: the field there showed what was typed but kept none of it, a
    /// tap outside left the keyboard up, and Send did nothing. The first page
    /// stays open in its tab, and has the chat again once you are back there.
    func testALinkToTheSameGameInAnotherTabKeepsItsChat() {
        let gameID = SurroundUITestContract.liveBannerCorrespondenceGameIDs[0]
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
        ])
        element(ID.screenHome, in: app)
        XCUIDevice.shared.system.open(URL(string: "surround://publicGames/\(gameID)")!)
        element(ID.gameDetail(gameID), in: app)
        typeDraft("1", in: app)

        // The first page is left before Home's is pushed, and both have the
        // same identifiers. In the regular layout, as on an iPad or a large
        // phone on its side, Home's opens with its chat, as the first one's
        // was open, and a tap on Chat would close it. In the compact layout
        // it opens without.
        let isRegularLayout = app.descendants(matching: .any)
            .matching(identifier: ID.gameAnalyzeToggle).firstMatch.exists
        XCUIDevice.shared.system.open(URL(string: "surround://home/\(gameID)")!)
        if isRegularLayout {
            XCTAssertTrue(pollUntil(timeout: 10) { !chatInputHasKeyboardFocus(in: app) },
                          "The first page's keyboard goes as the link is followed.")
        } else {
            XCTAssertTrue(pollUntil(timeout: 10) { !app.scrollViews[ID.gameChatLog].exists },
                          "The first page's chat goes as the link is followed.")
            openGameChat(in: app)
        }
        let input = element(ID.gameChatInput, in: app, matching: .textField)
        assertProperty("value", equals: "1", of: input)
        tap(input, description: "Go on with the draft on Home's page", in: app)
        input.typeText("2")
        assertProperty("value", equals: "12", of: input)
        dismissSoftwareKeyboardIfNeeded(in: app)
        tap(ID.gameChatSend, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 10) {
            let text = input.value as? String ?? ""
            return text.isEmpty || text == input.placeholderValue
        }, "Send takes the draft.")

        // Only from Home's page does Back lead to Home.
        guard let back = visibleGameBack(in: app) else { return }
        tap(back, description: "Back to Home", in: app)
        element(ID.screenHome, in: app)

        selectMainNavigation(ID.navigationPublicGames, in: app)
        element(ID.gameDetail(gameID), in: app)
        typeDraft("3", in: app)
        keepScreenshot("The first page's chat again", in: app)
    }

    #if !targetEnvironment(macCatalyst)
    /// Each name in sight opens its player's profile. A name is 13 points
    /// high. iOS weighs all that lies under the finger, and iOS 18 gave a
    /// tap in the very middle of a name to nobody where free space is above it.
    func testNamesInALongChatOpenTheirProfiles() {
        let app = launchLongChat()
        let chatLog = element(ID.gameChatLog, in: app, matching: .scrollView)
        let names = chatLog.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", ID.profileChatEntry("")))
        let list = chatLog.frame
        let inSight = names.allElementsBoundByIndex.filter { list.contains($0.frame) && $0.isHittable }.map(\.identifier)
        XCTAssertFalse(inSight.isEmpty, "The long chat names its players.")
        for name in inSight {
            tap(names.matching(identifier: name).firstMatch, description: "The name over a message", in: app)
            let profile = element(ID.screenPlayerProfile, in: app)
            let named = NSPredicate(format: "identifier == %@ OR label == %@", "BackButton", "Back")
            guard let back = visibleBack(named, in: app, description: "Back from the profile") else { return }
            tap(back, description: "Back to the chat", in: app)
            XCTAssertTrue(pollUntil(timeout: 10) { !profile.exists && chatLog.exists }, "Back leads to the chat again")
        }
    }

    func testHomeNameAndConditionalMovesHaveSeparateTargetsInLandscape() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Landscape phone row")
        let gameID = SurroundUITestContract.screenshotPrimaryGameID
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ], orientation: .landscapeLeft)
        let name = primaryHomeGameEntry(in: app)
        let plan = element(ID.homeConditionalButton(gameID), in: app, matching: .button)
        XCTAssertLessThanOrEqual(name.frame.maxY, plan.frame.minY)
        tap(name, description: "Opponent above the conditional moves button", in: app)
        element(ID.gameDetail(gameID), in: app)
        element(ID.gameBoard, in: app)
        keepScreenshot("Landscape Home – the name opened the game", in: app)

        guard let back = visibleGameBack(in: app) else { return }
        tap(back, description: "Return to the game row", in: app)
        _ = primaryHomeGameEntry(in: app)
        tap(plan, description: "Conditional moves below the opponent", in: app)
        element(ID.homeConditionalPopover(gameID), in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: ID.gameDetail(gameID)).firstMatch.exists)
        keepScreenshot("Landscape Home – the button opened the plan", in: app)
    }
    #endif
}
