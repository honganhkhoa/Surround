//
//  AppStoreScreenshotTests.swift
//  SurroundUITests
//
//  Deterministic, localized captures matching the current App Store listing.
//

import XCTest
import UIKit

final class AppStoreScreenshotTests: SurroundUITestCase {
    private var capturedSceneNames = [String]()
    private var appStoreWidgetProofToken = ""

    private let screenshotVariationChatLineID =
        "app-store-chat-variation"

    private let expectedPhoneSceneNames = [
        "01-game-board",
        "02-active-games",
        "03-game-chat",
        "04-quick-match",
        "05-game-analysis",
        "06-themes",
        "08-public-games",
        "09-conditional-moves",
        "10-home-screen-widget",
        "11-messages",
    ]

    private let expectedPadSceneNames = [
        "01-game-board",
        "02-active-games",
        "03-game-analysis",
        "04-themes",
        "05-conditional-moves",
        "06-public-games",
        "07-quick-match",
        "09-preferred-settings",
        "10-home-screen-widget",
        "11-messages",
    ]

    override func setUpWithError() throws {
        continueAfterFailure = false
        capturedSceneNames = []
        appStoreWidgetProofToken = UUID().uuidString
    }

    // Diagnostic only: observes the existing widget page and never lays out,
    // isolates, or exports a marketing screenshot. Native-display ownership
    // cannot be inferred from an accessibility element's frame or ancestry.
    func testDuoWidgetQualification() throws {
        guard ProcessInfo.processInfo.environment["SURROUND_DUO_WIDGET_QUALIFICATION"] == "1" else {
            throw XCTSkip("Opt in to the focused Duo widget diagnostic.")
        }
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This diagnostic requires the explicitly selected Duo Simulator.")
        #else
        let app = XCUIApplication()
        app.launchArguments = [
            SurroundUITestContract.launchArgument,
            SurroundUITestContract.screenshotLaunchArgument,
            SurroundUITestContract.appStoreScreenshotWidgetProofTokenLaunchArgument,
            appStoreWidgetProofToken,
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ]
        registerAppTermination(app)
        app.launch()
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        // On Duo, a global Home press can leave the SDK screenshot on the
        // inactive app display. Establish app termination separately, then let
        // the host inspect the freshly enumerated physical outer display.
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(springboard.wait(for: .runningForeground, timeout: 10))
        let allWidgetMarkers = springboard.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "surround.appstore.widget.")
        )
        func allIdentifiers() -> [String] { allWidgetMarkers.allElementsBoundByIndex.map(\.identifier).sorted() }
        let prefix = "surround.appstore.widget.ready.medium.games-3.displaying-2.rendering-fullColor.token-"
            + appStoreWidgetProofToken + ".locale-"
        let matches = springboard.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", prefix)
        )
        func identifiers() -> [String] { matches.allElementsBoundByIndex.map(\.identifier).sorted() }
        func attach(_ phase: String, _ values: [String]) throws {
            let payload: [String: Any] = [
                "phase": phase, "observedAt": ISO8601DateFormatter().string(from: Date()),
                "fixtureRunToken": appStoreWidgetProofToken, "expectedLocale": "en_US",
                "readyIdentifiers": values,
                "allWidgetIdentifiers": allIdentifiers(),
                "staleReadyIdentifiers": allIdentifiers().filter {
                    $0.hasPrefix("surround.appstore.widget.ready.") && !$0.contains(".token-" + appStoreWidgetProofToken + ".")
                },
                "unreadyIdentifiers": allIdentifiers().filter { $0.hasPrefix("surround.appstore.widget.unready.") },
                "appNotRunning": app.state == .notRunning,
                "homeTransition": "terminate-and-wait-notRunning",
                "sameRenderDisplayBindingEstablished": false,
                "historicalSelectedScreenshotsQualified": false,
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.name = "duo-widget-qualification-" + phase
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        try attach("home-transition", [])
        print("SURROUND_DUO_WIDGET_HOME_TRANSITION_COMPLETED " + appStoreWidgetProofToken)
        fflush(stdout)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 8))
        let observed = matches.firstMatch.waitForExistence(timeout: 30)
        let before = identifiers()
        try attach("before", before)
        keepSpringBoardDiagnostics(springboard, name: "Duo widget qualification hierarchy")
        XCTAssertTrue(observed, "No current-run widget ready marker was observed; native display binding remains unresolved.")
        let unique = Set(before)
        XCTAssertEqual(unique.count, 1, "Expected one unambiguous ready identifier; duplicate AX nodes are retained in evidence.")
        let identifier = try XCTUnwrap(unique.first)
        let suffix = String(identifier.dropFirst(prefix.count))
        let marker = try XCTUnwrap(suffix.range(of: ".expires-", options: .backwards))
        XCTAssertEqual(String(suffix[..<marker.lowerBound]), "en_US")
        let expiry = try XCTUnwrap(TimeInterval(suffix[marker.upperBound...]))
        XCTAssertGreaterThan(expiry, Date().timeIntervalSince1970 + 5 * 60 * 60)
        print("SURROUND_DUO_WIDGET_BOUNDARY_READY " + appStoreWidgetProofToken)
        fflush(stdout)
        // The host may retain a separate native-display PNG during this hold.
        // That does not establish an AX-element-to-physical-display join.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 20))
        let after = identifiers()
        try attach("after", after)
        XCTAssertEqual(Set(after), unique, "Current-run widget readiness changed across the diagnostic boundary.")
        #endif
    }

    func testQuickMatchMarketingPilot() throws {
        guard ProcessInfo.processInfo.environment[
            "SURROUND_QUICK_MATCH_MARKETING_PILOT"
        ] == "1" else {
            throw XCTSkip("Select and opt in to the standalone Quick Match marketing pilot.")
        }
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Quick Match marketing capture requires an iOS Simulator.")
        #else
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let app = launchApp()
        tap(SurroundUITestContract.AccessibilityID.homeNewGame, in: app)
        element(SurroundUITestContract.AccessibilityID.screenNewGame, in: app)
        selectSegment(
            at: 0,
            in: SurroundUITestContract.AccessibilityID.newGameOptionPicker,
            app: app
        )
        configureScreenshotQuickMatch(in: app)
        capture(isPhone ? "04-quick-match" : "07-quick-match", in: app)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Quick Match marketing pilot hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        #endif
    }

    func testThemeMarketingPilot() throws {
        guard ProcessInfo.processInfo.environment[
            "SURROUND_THEME_MARKETING_PILOT"
        ] == "1" else {
            throw XCTSkip("Select and opt in to the standalone theme marketing pilot.")
        }
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Theme marketing capture requires an iOS Simulator.")
        #else
        captureThemeScreenshot()
        XCTAssertEqual(capturedSceneNames, [
            UIDevice.current.userInterfaceIdiom == .phone ? "06-themes" : "04-themes"
        ])
        #endif
    }

    private func configureScreenshotQuickMatch(in app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .phone {
            configureCompactScreenshotQuickMatch(in: app)
            return
        }
        let board19 = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(19),
            in: app
        )
        board19.tap()
        let live = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeed("live"),
            in: app
        )
        live.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        tap(SurroundUITestContract.AccessibilityID.quickMatchAdvanced, in: app)
        selectSegment(
            at: 1,
            in: SurroundUITestContract.AccessibilityID.quickMatchClockSystem,
            app: app
        )
        let board9 = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(9),
            in: app
        )
        XCTAssertTrue(board9.isSelected && board19.isSelected)
        for speed in ["rapid", "live"] {
            let toggle = element(
                SurroundUITestContract.AccessibilityID.quickMatchSpeed(speed),
                in: app
            )
            XCTAssertTrue(waitUntil(timeout: 5) { toggle.value as? String == "1" })
        }
        let strictHandicap = element(
            SurroundUITestContract.AccessibilityID.quickMatchStrictHandicap,
            in: app
        )
        XCTAssertTrue(strictHandicap.isHittable)
    }

    private func configureCompactScreenshotQuickMatch(in app: XCUIApplication, requiresVisibleLive: Bool = true) {
        tap(SurroundUITestContract.AccessibilityID.quickMatchBoardSize(19), in: app)
        revealScreenshotQuickMatchControl(
            SurroundUITestContract.AccessibilityID.quickMatchAdvanced,
            matching: .button,
            in: app
        ).tap()
        revealScreenshotQuickMatchControl(
            SurroundUITestContract.AccessibilityID.quickMatchClockSystem,
            matching: .segmentedControl,
            in: app
        )
        selectSegment(
            at: 1,
            in: SurroundUITestContract.AccessibilityID.quickMatchClockSystem,
            app: app
        )
        revealScreenshotQuickMatchControl(
            SurroundUITestContract.AccessibilityID.quickMatchAdvanced,
            matching: .button,
            in: app
        ).tap()
        let live = revealScreenshotQuickMatchControl(
            SurroundUITestContract.AccessibilityID.quickMatchSpeed("live"),
            matching: .switch,
            in: app
        )
        live.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(waitUntil(timeout: 5) { live.value as? String == "1" })

        // Reveal the board sizes, the topmost card, rather than swiping down
        // until the content stops moving. iOS 27 hands a swipe down on a
        // scroll view that is already at its top to the screen's interactive
        // dismiss gesture, which closes Quick Match and leaves Home behind.
        let board9 = revealScreenshotQuickMatchControl(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(9),
            matching: .any,
            in: app
        )
        XCTAssertTrue(board9.isHittable && board9.isSelected)
        XCTAssertTrue(element(SurroundUITestContract.AccessibilityID.quickMatchBoardSize(19), in: app).isSelected)
        if requiresVisibleLive {
            XCTAssertTrue(live.isHittable)
        }
    }

    @discardableResult
    private func revealScreenshotQuickMatchControl(
        _ identifier: String,
        matching type: XCUIElement.ElementType,
        in app: XCUIApplication
    ) -> XCUIElement {
        let control = app.descendants(matching: type).matching(identifier: identifier).firstMatch
        let scroll = app.scrollViews[SurroundUITestContract.AccessibilityID.quickMatchScroll]
        for _ in 0..<8 {
            let visibleFrame = scroll.frame.insetBy(dx: 0, dy: 8)
            if control.exists && control.isHittable && visibleFrame.contains(control.frame) {
                return control
            }
            if control.exists && control.frame.minY < visibleFrame.minY {
                scroll.swipeDown()
            } else {
                scroll.swipeUp()
            }
        }
        XCTAssertTrue(control.exists && control.isHittable, "Expected Quick Match control \(identifier) to be visible.")
        return control
    }

    func testAppStoreScreenshots() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip(
            "App Store screenshot capture requires an iOS Simulator because it drives SpringBoard and the Home Screen widget."
        )
        #else
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone

        let gameApp = launchApp()
        openFixtureGame(in: gameApp)
        if !isPhone {
            selectPersonalChatAndWaitForVariation(in: gameApp)
        }
        capture("01-game-board", in: gameApp)

        if isPhone {
            selectSegment(
                at: 2,
                in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker,
                app: gameApp
            )
            dismissCompactChatInputAndWaitForLayout(in: gameApp)
            selectPersonalChatAndWaitForVariation(in: gameApp)
            hideCompactChatBoardAndWaitForVariation(in: gameApp)
            capture("03-game-chat", in: gameApp)

            selectSegment(
                at: 0,
                in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker,
                app: gameApp
            )
            selectScreenshotConditionalVariation(in: gameApp)
            openScreenshotAnalysisActionsMenu(in: gameApp)
            capture("05-game-analysis", in: gameApp)
            dismissPopover(
                containing: SurroundUITestContract.AccessibilityID
                    .gameAnalyzeShare,
                in: gameApp
            )

            selectSegment(
                at: 1,
                in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker,
                app: gameApp
            )
        } else {
            tap(
                SurroundUITestContract.AccessibilityID.gameAnalyzeToggle,
                in: gameApp
            )
            selectScreenshotConditionalVariation(in: gameApp)
            openScreenshotAnalysisActionsMenu(in: gameApp)
            capture("03-game-analysis", in: gameApp)
            dismissPopover(
                containing: SurroundUITestContract.AccessibilityID
                    .gameAnalyzeShare,
                in: gameApp
            )
            tap(
                SurroundUITestContract.AccessibilityID.gameAnalyzeToggle,
                in: gameApp
            )
        }

        gameApp.terminate()

        captureThemeScreenshot()

        let conditionalMovesApp = launchApp()
        openFixtureGame(in: conditionalMovesApp)
        openScreenshotConditionalMovesPlan(in: conditionalMovesApp)
        capture(
            isPhone ? "09-conditional-moves" : "05-conditional-moves",
            in: conditionalMovesApp
        )
        conditionalMovesApp.terminate()

        let homeApp = launchApp()
        waitForHomeGames(in: homeApp)
        capture("02-active-games", in: homeApp)
        homeApp.terminate()

        if !isPhone {
            let preferredSettingsApp = launchApp()
            // The star opens a menu of saved setups; its last item is the editor.
            tap(
                SurroundUITestContract.AccessibilityID.homePreferredSettings,
                in: preferredSettingsApp
            )
            // iPadOS 27's native menu drops this action's SwiftUI identifier.
            // Its observed slider image still identifies the same editor action
            // in every locale, without depending on translated menu text.
            let identifiedEditor = preferredSettingsApp.descendants(matching: .any)
                .matching(identifier: SurroundUITestContract.AccessibilityID.homePreferredSettingsEdit)
                .firstMatch
            let nativeMenuEditor = preferredSettingsApp.buttons
                .containing(.image, identifier: "slider.horizontal.3").firstMatch
            let editorAction = waitForFirstHittable(
                [identifiedEditor, nativeMenuEditor], timeout: 10
            )
            XCTAssertNotNil(editorAction, "Expected the Preferred Settings editor menu action.")
            editorAction?.tap()
            element(
                SurroundUITestContract.AccessibilityID.screenPreferredSettings,
                in: preferredSettingsApp
            )
            for settingIndex in 0..<2 {
                element(
                    SurroundUITestContract.AccessibilityID.preferredSetting(
                        settingIndex
                    ),
                    in: preferredSettingsApp
                )
            }
            capture("09-preferred-settings", in: preferredSettingsApp)
            preferredSettingsApp.terminate()
        }

        let newGameApp = launchApp()
        tap(
            SurroundUITestContract.AccessibilityID.homeNewGame,
            in: newGameApp
        )
        element(
            SurroundUITestContract.AccessibilityID.screenNewGame,
            in: newGameApp
        )
        element(
            SurroundUITestContract.AccessibilityID.screenOpenChallenges,
            in: newGameApp
        )
        selectSegment(
            at: 0,
            in: SurroundUITestContract.AccessibilityID.newGameOptionPicker,
            app: newGameApp
        )
        element(SurroundUITestContract.AccessibilityID.quickMatchRecap, in: newGameApp)
        configureScreenshotQuickMatch(in: newGameApp)
        capture(isPhone ? "04-quick-match" : "07-quick-match", in: newGameApp)
        newGameApp.terminate()

        let publicGamesApp = launchApp()
        openPublicGames(in: publicGamesApp)
        element(
            SurroundUITestContract.AccessibilityID.screenPublicGames,
            in: publicGamesApp
        )
        element(
            SurroundUITestContract.AccessibilityID.publicGame(
                SurroundUITestContract.screenshotPublicGameID
            ),
            in: publicGamesApp
        )
        capture(isPhone ? "08-public-games" : "06-public-games", in: publicGamesApp)
        publicGamesApp.terminate()

        captureHomeScreenWidget()
        captureMessagesScreenshot()

        XCTAssertEqual(
            capturedSceneNames.sorted(),
            isPhone ? expectedPhoneSceneNames : expectedPadSceneNames,
            "The screenshot journey must capture exactly ten ordered App Store scenes."
        )
        #endif
    }

    // MARK: - iPhone Duo App Store journey
    //
    // Run by .github/ci-tools/capture-duo-app-store-screenshots.sh. Its host
    // sets each pose in Device Hub and takes the native display PNG with
    // `simctl io screenshot`, because XCTest's inner-display raster is a row
    // and a column short. Empty files in the handshake directory pace the two:
    // the test writes `<slot>.pose-<Closed|Open>` and waits for
    // `<slot>.pose-ok`, then writes `<slot>.ready` and waits for
    // `<slot>.captured`. Slot names are the framed lineup's source names.

    private var duoHandshakeDirectory: URL? {
        ProcessInfo.processInfo.environment["SURROUND_DUO_HANDSHAKE_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
    }
    private let duoWidgetSlot = "09-home-screen-widget"

    private func duoWait(for file: String, timeout: TimeInterval = 600) {
        let url = duoHandshakeDirectory!.appendingPathComponent(file)
        XCTAssertTrue(waitUntil(timeout: timeout) {
            FileManager.default.fileExists(atPath: url.path)
        }, "The host did not answer with \(file).")
    }

    private func duoSignal(_ file: String) {
        let url = duoHandshakeDirectory!.appendingPathComponent(file)
        FileManager.default.createFile(atPath: url.path, contents: Data())
    }

    private func duoRequestPose(_ slot: String, _ pose: String) {
        duoSignal("\(slot).pose-\(pose)")
        duoWait(for: "\(slot).pose-ok")
    }

    private func duoHandOff(_ slot: String) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.5))
        duoSignal("\(slot).ready")
        duoWait(for: "\(slot).captured")
    }

    private var duoLanguageArguments: [String] {
        let env = ProcessInfo.processInfo.environment
        return ["-AppleLanguages", "(\(env["SURROUND_DUO_LANGUAGE"] ?? "en"))",
                "-AppleLocale", env["SURROUND_DUO_APPLE_LOCALE"] ?? "en_US"]
    }

    private func duoLaunch(theme: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            SurroundUITestContract.launchArgument,
            SurroundUITestContract.screenshotLaunchArgument,
            SurroundUITestContract.appStoreScreenshotWidgetProofTokenLaunchArgument,
            appStoreWidgetProofToken,
        ] + duoLanguageArguments
        if let theme {
            app.launchArguments += [
                SurroundUITestContract.themeLaunchArgument, theme,
                SurroundUITestContract.appearanceLaunchArgument,
                SurroundUITestContract.Appearance.light.rawValue,
            ]
        }
        registerAppTermination(app)
        app.launch()
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        return app
    }

    private func duoOpenPublicGames(in app: XCUIApplication) {
        let sidebarItem = app.descendants(matching: .any).matching(
            identifier: SurroundUITestContract.AccessibilityID.navigationPublicGames
        ).firstMatch
        if !(sidebarItem.waitForExistence(timeout: 3) && sidebarItem.isHittable),
           app.tabBars.count == 0 {
            // Open Duo: the sidebar is collapsed behind its top-leading toggle.
            let window = app.windows.firstMatch.frame
            let toggle = app.buttons.allElementsBoundByIndex.first {
                $0.isHittable && $0.frame.midX < window.minX + 120
                    && $0.frame.maxY < window.minY + 140 && $0.frame.width < 80
            }
            XCTAssertNotNil(toggle, "Expected the Duo sidebar toggle.")
            toggle?.tap()
            XCTAssertTrue(waitUntil(timeout: 10) { sidebarItem.exists && sidebarItem.isHittable },
                          "Expected the sidebar's Public Games item.")
        }
        if sidebarItem.exists && sidebarItem.isHittable {
            sidebarItem.tap()
        } else {
            let tab = app.tabBars.buttons.element(boundBy: 1)
            XCTAssertTrue(tab.waitForExistence(timeout: 10), "Expected the Public Games tab.")
            tab.tap()
        }
    }

    // The Open Duo tree runs vertically; reveal the saved branch on both axes
    // and judge by frames, since Duo tree nodes can report no activation point.
    private func duoSelectConditionalVariation(in app: XCUIApplication) {
        let identifier = SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
            baseMoveNumber: SurroundUITestContract.screenshotConditionalMoveRootMoveNumber,
            movePath: SurroundUITestContract.screenshotConditionalMovePaths[0]
        )
        let position = element(identifier, in: app, matching: .button)
        let tree = element(SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll,
                           in: app, matching: .scrollView)
        for _ in 0..<12 {
            let viewport = tree.frame.insetBy(dx: 8, dy: 8)
            let frame = position.frame
            if viewport.contains(frame) { break }
            var dx: CGFloat = 0, dy: CGFloat = 0
            if frame.maxX > viewport.maxX { dx = -(frame.maxX - viewport.maxX + 12) }
            else if frame.minX < viewport.minX { dx = viewport.minX - frame.minX + 12 }
            if frame.maxY > viewport.maxY { dy = -(frame.maxY - viewport.maxY + 24) }
            else if frame.minY < viewport.minY { dy = viewport.minY - frame.minY + 24 }
            dx = max(-tree.frame.width * 0.3, min(tree.frame.width * 0.3, dx))
            dy = max(-tree.frame.height * 0.3, min(tree.frame.height * 0.3, dy))
            let start = tree.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        }
        XCTAssertTrue(waitUntil(timeout: 5) {
            tree.frame.insetBy(dx: 8, dy: 8).contains(position.frame)
        }, "Expected the saved conditional variation inside the Duo analysis tree.")
        position.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(waitUntil(timeout: 10) { position.isSelected },
                      "Expected the saved conditional variation to be selected.")
    }

    func testDuoAppStoreScenes() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Duo capture journey requires the Duo simulator.")
        #else
        guard duoHandshakeDirectory != nil else {
            throw XCTSkip("Set SURROUND_DUO_HANDSHAKE_DIR to run the Duo capture journey.")
        }
        let selected = ProcessInfo.processInfo.environment["SURROUND_DUO_SLOTS"]
            .flatMap { $0.isEmpty ? nil : Set($0.split(separator: ",").map(String.init)) }
        func wanted(_ slot: String) -> Bool { selected?.contains(slot) ?? true }

        // Closed, outer display.
        if wanted("01-board-with-context") {
            duoRequestPose("01-board-with-context", "Closed")
            let app = duoLaunch()
            openFixtureGame(in: app)
            element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
            duoHandOff("01-board-with-context")
            app.terminate()
        }
        if wanted("04-quick-match") {
            duoRequestPose("04-quick-match", "Closed")
            let app = duoLaunch()
            tap(SurroundUITestContract.AccessibilityID.homeNewGame, in: app)
            element(SurroundUITestContract.AccessibilityID.screenNewGame, in: app)
            selectSegment(at: 0, in: SurroundUITestContract.AccessibilityID.newGameOptionPicker, app: app)
            element(SurroundUITestContract.AccessibilityID.quickMatchRecap, in: app)
            // The outer display is shorter: Live sits below the fold once the
            // board sizes are scrolled into view, as on the 3.0 card.
            configureCompactScreenshotQuickMatch(in: app, requiresVisibleLive: false)
            duoHandOff("04-quick-match")
            app.terminate()
        }
        if wanted("05-active-games") {
            duoRequestPose("05-active-games", "Closed")
            let app = duoLaunch()
            waitForHomeGames(in: app)
            duoHandOff("05-active-games")
            app.terminate()
        }

        // Open, inner display.
        if wanted("10-themes") {
            duoRequestPose("10-themes", "Open")
            let app = duoLaunch(theme: "christmasKeepsakes")
            openFixtureGame(in: app)
            setGameAnalyzing(false, in: app)
            setGameChatVisible(false, in: app)
            duoHandOff("10-themes")
            app.terminate()
        }
        if wanted("02-same-game") {
            duoRequestPose("02-same-game", "Open")
            let app = duoLaunch()
            openFixtureGame(in: app)
            setGameAnalyzing(false, in: app)
            setGameChatVisible(true, in: app)
            element(SurroundUITestContract.AccessibilityID.gameChatLog, in: app, matching: .scrollView)
            duoHandOff("02-same-game")
            app.terminate()
        }
        if wanted("03-analysis") {
            duoRequestPose("03-analysis", "Open")
            let app = duoLaunch()
            openFixtureGame(in: app)
            setGameChatVisible(false, in: app)
            setGameAnalyzing(true, in: app)
            duoSelectConditionalVariation(in: app)
            openScreenshotAnalysisActionsMenu(in: app)
            duoHandOff("03-analysis")
            app.terminate()
        }
        if wanted("06-public-grid") {
            duoRequestPose("06-public-grid", "Open")
            let app = duoLaunch()
            duoOpenPublicGames(in: app)
            element(SurroundUITestContract.AccessibilityID.screenPublicGames, in: app)
            element(SurroundUITestContract.AccessibilityID.publicGame(
                SurroundUITestContract.screenshotPublicGameID), in: app)
            duoHandOff("06-public-grid")
            app.terminate()
        }
        if wanted("08-conditional-moves") {
            duoRequestPose("08-conditional-moves", "Open")
            let app = duoLaunch()
            openFixtureGame(in: app)
            setGameAnalyzing(false, in: app)
            setGameChatVisible(false, in: app)
            openScreenshotConditionalMovesPlan(in: app)
            duoHandOff("08-conditional-moves")
            app.terminate()
        }

        // Closed again for the Home Screen widget. Its fixture comes from the
        // launches above; the Messages launch below would replace it.
        if wanted(duoWidgetSlot) {
            duoRequestPose(duoWidgetSlot, "Closed")
            let app = duoLaunch()
            waitForHomeGames(in: app)
            app.terminate()
            // The widget page was laid out by hand through SpringBoard and is
            // the last page shown, so Home returns to it.
            #if !targetEnvironment(macCatalyst)
            XCUIDevice.shared.press(.home)
            #endif
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 2))
            // The widget page is the last of two: a left swipe reaches it
            // from either page.
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.6))
            start.press(forDuration: 0.05,
                        thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.6)))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 3))
            duoHandOff(duoWidgetSlot)
        }

        // Open again for Messages.
        if wanted("07-messages") {
            duoRequestPose("07-messages", "Open")
            let app = XCUIApplication()
            app.launchArguments = [
                SurroundUITestContract.launchArgument,
                SurroundUITestContract.compatibilityScreenshotLaunchArgument,
                SurroundUITestContract.compatibilitySceneLaunchArgument,
                SurroundUITestContract.CompatibilityScene.messagesInbox.rawValue,
                SurroundUITestContract.messagesMarketingLaunchArgument,
            ] + duoLanguageArguments
            registerAppTermination(app)
            app.launch()
            element(SurroundUITestContract.AccessibilityID.screenMessages, in: app)
            let composer = app.textFields[SurroundUITestContract.AccessibilityID.privateMessageComposer]
            if !composer.waitForExistence(timeout: 3) {
                tap(SurroundUITestContract.AccessibilityID.privateMessageRow(851_001), in: app)
            }
            element(SurroundUITestContract.AccessibilityID.privateMessageComposer, in: app, matching: .textField)
            for text in [
                "gg that was close", "yeah I thought you had me after that ko",
                "same haha", "one more?", "sure let’s swap colors",
            ] {
                XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 10),
                              "Expected the approved English conversation.")
            }
            duoHandOff("07-messages")
            app.terminate()
        }
        #endif
    }

    private func captureThemeScreenshot() {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        // Use a separate launch so the featured theme cannot change the
        // remaining screenshot scenes or their widget fixture preferences.
        let app = launchApp(theme: "christmasKeepsakes", landscape: true)
        openFixtureGame(in: app)
        setGameAnalyzing(false, in: app)
        setGameChatVisible(false, in: app)
        if isPhone {
            tap(SurroundUITestContract.AccessibilityID.gameZenEnter,
                in: app, matching: .button)
            element(SurroundUITestContract.AccessibilityID.gameZenExit,
                    in: app, matching: .button)
        } else {
            setSidebarCollapsed(true, in: app)
            element(SurroundUITestContract.AccessibilityID.gameZenEnter,
                    in: app, matching: .button)
            XCTAssertFalse(app.buttons[SurroundUITestContract.AccessibilityID.gameZenExit].exists,
                           "The iPad theme scene uses the default game mode.")
        }
        XCTAssertFalse(app.scrollViews[SurroundUITestContract.AccessibilityID.gameChatLog].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar).firstMatch.exists)
        XCTAssertTrue(waitUntil(timeout: 10) {
            let window = app.windows.firstMatch.frame
            return window.width > window.height && self.gameBoardIsShown(in: app)
        }, "The theme scene must settle in landscape with its board visible.")
        capture(isPhone ? "06-themes" : "04-themes", in: app)
        app.terminate()
    }

    private func captureMessagesScreenshot() {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        #if !targetEnvironment(macCatalyst)
        XCUIDevice.shared.orientation = isPhone ? .portrait : .landscapeRight
        #endif
        // Reuse the existing opt-in marketing fixture and real Messages route.
        // Run after the widget so this compatibility launch cannot replace the
        // shared App Store widget proof used by the SpringBoard capture.
        let app = XCUIApplication()
        app.launchArguments = [
            SurroundUITestContract.launchArgument,
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.messagesInbox.rawValue,
            SurroundUITestContract.messagesMarketingLaunchArgument,
        ]
        registerAppTermination(app)
        app.launch()
        element(SurroundUITestContract.AccessibilityID.screenMessages, in: app)
        if isPhone {
            tap(SurroundUITestContract.AccessibilityID.privateMessageRow(851_001), in: app)
        } else {
            setSidebarCollapsed(false, in: app)
        }
        element(SurroundUITestContract.AccessibilityID.privateMessageComposer,
                in: app, matching: .textField)
        for text in [
            "gg that was close", "yeah I thought you had me after that ko",
            "same haha", "one more?", "sure let’s swap colors",
        ] {
            XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 10),
                          "The Messages screenshot must retain the approved English conversation.")
        }
        XCTAssertFalse(app.keyboards.firstMatch.exists,
                       "The Messages screenshot shows the native composer without a keyboard.")
        capture("11-messages", in: app)
        app.terminate()
    }

    private func launchApp(theme: String? = nil, landscape: Bool = false) -> XCUIApplication {
        #if !targetEnvironment(macCatalyst)
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone && !landscape
            ? .portrait
            // XCUIScreen stores iPad landscape captures on a portrait pixel
            // canvas and describes the display orientation in image metadata.
            // The capture runner bakes that metadata into landscape pixels.
            : .landscapeRight
        #endif

        let app = XCUIApplication()
        app.launchArguments = [
            SurroundUITestContract.launchArgument,
            SurroundUITestContract.screenshotLaunchArgument,
            SurroundUITestContract
                .appStoreScreenshotWidgetProofTokenLaunchArgument,
            appStoreWidgetProofToken,
        ]
        #if DEBUG
        app.launchArguments += SurroundUITestContract.noticesHostProbeArguments(ProcessInfo.processInfo.environment)
        #endif
        if let theme {
            app.launchArguments += [
                SurroundUITestContract.themeLaunchArgument, theme,
                SurroundUITestContract.appearanceLaunchArgument,
                SurroundUITestContract.Appearance.light.rawValue,
            ]
        }
        registerAppTermination(app)
        app.launch()
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        if UIDevice.current.userInterfaceIdiom == .pad {
            setSidebarCollapsed(false, in: app)
            XCTAssertTrue(
                sidebarSettingsTab(in: app).isHittable,
                "Expected every iPad app journey to start with the sidebar visible."
            )
        }
        return app
    }

    private func selectPersonalChatAndWaitForVariation(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        openGameChat(in: app, file: file, line: line)
        tap(
            SurroundUITestContract.AccessibilityID.gameChatChannelPicker,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameChatChannelPersonal,
            in: app,
            matching: .button,
            file: file,
            line: line
        )

        // Reopen the localized menu long enough to prove that Personal owns
        // the selected trait, then dismiss it before screenshot composition.
        tap(
            SurroundUITestContract.AccessibilityID.gameChatChannelPicker,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        let personal = element(
            SurroundUITestContract.AccessibilityID.gameChatChannelPersonal,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        let personalSelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == true"),
            object: personal
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [personalSelected], timeout: 10),
            .completed,
            "Expected Personal to be the selected chat channel.",
            file: file,
            line: line
        )
        dismissPopover(
            containing: SurroundUITestContract.AccessibilityID
                .gameChatChannelPersonal,
            in: app,
            file: file,
            line: line
        )

        waitForScreenshotVariation(in: app, file: file, line: line)
    }

    private func hideCompactChatBoardAndWaitForVariation(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        element(
            SurroundUITestContract.AccessibilityID.gameBoard,
            in: app,
            file: file,
            line: line
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameChatBoardHide,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        XCTAssertTrue(
            pollUntil(timeout: 10) { !gameBoardIsShown(in: app) },
            "Expected the iPhone Chat screenshot to hide the main board.",
            file: file,
            line: line
        )
        element(
            SurroundUITestContract.AccessibilityID.gameChatBoardShow,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        waitForScreenshotVariation(in: app, file: file, line: line)
    }

    private func waitForScreenshotVariation(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let variationLine = element(
            SurroundUITestContract.AccessibilityID.gameChatLine(
                screenshotVariationChatLineID
            ),
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        let chatLog = element(
            SurroundUITestContract.AccessibilityID.gameChatLog,
            in: app,
            matching: .scrollView,
            file: file,
            line: line
        )
        for _ in 0..<6 where !variationLine.isHittable {
            chatLog.swipeUp(velocity: .slow)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        }
        XCTAssertTrue(
            waitUntil(timeout: 10) {
                variationLine.isHittable
                    && variationLine.frame.width > 8
                    && variationLine.frame.height > 8
                    && variationLine.frame.intersects(app.frame)
            },
            "Expected the shared Personal variation preview to be visible.",
            file: file,
            line: line
        )
    }

    private func selectScreenshotConditionalVariation(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let identifier =
            SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
                baseMoveNumber:
                    SurroundUITestContract
                        .screenshotConditionalMoveRootMoveNumber,
                movePath:
                    SurroundUITestContract.screenshotConditionalMovePaths[0]
            )
        let position = element(identifier, in: app, matching: .button, file: file, line: line)
        let tree = element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll,
            in: app, matching: .scrollView, file: file, line: line
        )
        // The current move can be visible while this saved branch ends just
        // beyond the compact tree's right edge. Reveal the actual button with
        // a short measured horizontal drag before asking XCTest to tap it.
        for _ in 0..<6 {
            let viewport = tree.frame.insetBy(dx: 8, dy: 8)
            let frame = position.frame
            if viewport.contains(frame) && position.isHittable { break }
            let horizontalOverflow: CGFloat
            if frame.maxX > viewport.maxX {
                horizontalOverflow = -(frame.maxX - viewport.maxX + 12)
            } else if frame.minX < viewport.minX {
                horizontalOverflow = viewport.minX - frame.minX + 12
            } else {
                break
            }
            let distance = min(abs(horizontalOverflow), tree.frame.width * 0.3)
            let direction: CGFloat = horizontalOverflow < 0 ? -1 : 1
            let start = tree.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = start.withOffset(CGVector(dx: direction * distance, dy: 0))
            start.press(forDuration: 0.05, thenDragTo: end)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))
        }
        XCTAssertTrue(waitUntil(timeout: 5) {
            tree.frame.insetBy(dx: 8, dy: 8).contains(position.frame) && position.isHittable
        }, "Expected the saved conditional variation fully inside its analysis tree.",
           file: file, line: line)
        tap(identifier, in: app, file: file, line: line)

        let selectedPosition = element(
            identifier,
            in: app,
            file: file,
            line: line
        )
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == true"),
            object: selectedPosition
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [selected], timeout: 10),
            .completed,
            "Expected the saved conditional variation to be selected",
            file: file,
            line: line
        )
    }

    private func openScreenshotAnalysisActionsMenu(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        let share = element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        let add = element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeAddConditional,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        let remove = element(
            SurroundUITestContract.AccessibilityID
                .gameAnalyzeRemoveConditional,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        XCTAssertTrue(
            share.isEnabled,
            "Expected Share variation in chat to be enabled.",
            file: file,
            line: line
        )
        XCTAssertFalse(
            add.isEnabled,
            "Expected Add to conditional moves to be disabled for a saved branch.",
            file: file,
            line: line
        )
        XCTAssertTrue(
            remove.isEnabled,
            "Expected Remove from conditional moves to be enabled.",
            file: file,
            line: line
        )
    }

    private func openScreenshotConditionalMovesPlan(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(
            SurroundUITestContract.screenshotConditionalMoveBranchIDs.count,
            2,
            "The App Store conditional plan must expose exactly two branches.",
            file: file,
            line: line
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameConditionalButton,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        element(
            SurroundUITestContract.AccessibilityID.gameConditionalPopover,
            in: app,
            file: file,
            line: line
        )
        element(
            SurroundUITestContract.AccessibilityID
                .gameConditionalPopoverTitle,
            in: app,
            file: file,
            line: line
        )

        for branchID in SurroundUITestContract
            .screenshotConditionalMoveBranchIDs {
            let variation = element(
                SurroundUITestContract.AccessibilityID
                    .gameConditionalVariation(branchID),
                in: app,
                matching: .button,
                file: file,
                line: line
            )
            XCTAssertTrue(
                waitUntil(timeout: 10) {
                    variation.isHittable
                        && variation.frame.width > 8
                        && variation.frame.height > 8
                        && variation.frame.intersects(app.frame)
                },
                "Expected conditional variation \(branchID) to render in the popover.",
                file: file,
                line: line
            )
        }
    }

    private func dismissPopover(
        containing identifier: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let presentedElement = app.descendants(matching: .any)
            .matching(identifier: identifier)
            .firstMatch
        XCTAssertTrue(
            presentedElement.exists,
            "Expected the presented menu or popover to contain \(identifier).",
            file: file,
            line: line
        )
        app.coordinate(
            withNormalizedOffset: CGVector(dx: 0.02, dy: 0.12)
        ).tap()
        XCTAssertTrue(
            waitUntil(timeout: 10) { !presentedElement.exists },
            "Expected the open menu or popover to dismiss.",
            file: file,
            line: line
        )
    }

    private func openFixtureGame(in app: XCUIApplication) {
        tap(
            SurroundUITestContract.AccessibilityID.homeGame(
                SurroundUITestContract.screenshotPrimaryGameID
            ),
            in: app
        )
        element(
            SurroundUITestContract.AccessibilityID.gameDetail(
                SurroundUITestContract.screenshotPrimaryGameID
            ),
            in: app
        )
        element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
    }

    private func openPublicGames(in app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .phone {
            // SwiftUI's Tab identifier is not consistently forwarded to the
            // underlying iPhone UITabBarButton after repeated relaunches.
            // Public Games is the second fixed tab in the screenshot fixture.
            let publicGamesTab = app.tabBars.buttons.element(boundBy: 1)
            XCTAssertTrue(
                publicGamesTab.waitForExistence(timeout: 10),
                "Expected the Public Games tab."
            )
            publicGamesTab.tap()
        } else {
            tap(
                SurroundUITestContract.AccessibilityID.navigationPublicGames,
                in: app
            )
        }
    }

    private func setSidebarCollapsed(
        _ collapsed: Bool,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let sidebarProbe = sidebarSettingsTab(in: app)
        let shouldToggle = collapsed
            ? sidebarProbe.isHittable
            : !sidebarProbe.isHittable
        guard shouldToggle else {
            return
        }

        let appWindow = app.windows.firstMatch
        XCTAssertTrue(
            appWindow.waitForExistence(timeout: 10),
            "Expected an application window before changing the sidebar.",
            file: file,
            line: line
        )
        let windowFrame = appWindow.frame
        let navigationIdentifiers = Set([
            SurroundUITestContract.AccessibilityID.navigationHome,
            SurroundUITestContract.AccessibilityID.navigationPublicGames,
            SurroundUITestContract.AccessibilityID.navigationSettings,
            SurroundUITestContract.AccessibilityID.navigationAbout,
            SurroundUITestContract.AccessibilityID.navigationBrowser,
        ])
        var sidebarToggle: XCUIElement?
        let foundSidebarToggle = waitUntil(timeout: 10) {
            sidebarToggle = app.buttons.allElementsBoundByIndex
                .filter {
                    let frame = $0.frame
                    return $0.exists
                        && $0.isHittable
                        && !navigationIdentifiers.contains($0.identifier)
                        && frame.width > 1
                        && frame.height > 1
                        && frame.width < 80
                        && frame.height < 80
                        && frame.midX > windowFrame.minX + 100
                        && frame.midX < windowFrame.midX
                        && frame.maxY < windowFrame.minY + 100
                }
                .min { $0.frame.midX < $1.frame.midX }
            return sidebarToggle != nil
        }

        guard foundSidebarToggle, let sidebarToggle else {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Accessibility hierarchy – sidebar toggle missing"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            XCTFail(
                "Expected the iPad sidebar toggle in the top-leading toolbar.",
                file: file,
                line: line
            )
            return
        }

        sidebarToggle.tap()
        XCTAssertTrue(
            waitUntil(timeout: 10) {
                collapsed
                    ? !sidebarProbe.isHittable
                    : sidebarProbe.exists && sidebarProbe.isHittable
            },
            collapsed
                ? "Expected the iPad sidebar to collapse."
                : "Expected the iPad sidebar to expand.",
            file: file,
            line: line
        )
    }

    private func sidebarSettingsTab(in app: XCUIApplication) -> XCUIElement {
        app
            .descendants(matching: .any)
            .matching(
                identifier:
                    SurroundUITestContract.AccessibilityID.navigationSettings
            )
            .firstMatch
    }

    private func waitForHomeGames(in app: XCUIApplication) {
        for gameID in SurroundUITestContract.screenshotFixtureGameIDs {
            element(
                SurroundUITestContract.AccessibilityID.homeGame(gameID),
                in: app
            )
        }

        let finalHistoryID = SurroundUITestContract.screenshotHistoryGameIDs.last!
        let finalHistoryGame = app
            .descendants(matching: .any)
            .matching(
                identifier: SurroundUITestContract.AccessibilityID.homeHistoryGame(
                    finalHistoryID
                )
            )
            .firstMatch
        for _ in 0..<12 where !finalHistoryGame.isHittable {
            app.swipeUp(velocity: .slow)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        }
        XCTAssertTrue(
            finalHistoryGame.isHittable,
            "Expected all screenshot history rows to be reachable."
        )

        // Prove the complete lazy history grid was populated, then return to
        // the top so 02-active-games keeps the active sections and the first
        // history rows in the curated composition. New game stays in the
        // toolbar, so the first Your move game marks the top instead.
        let topAnchor = app
            .descendants(matching: .any)
            .matching(
                identifier: SurroundUITestContract.AccessibilityID.homeGame(
                    SurroundUITestContract.screenshotNextGameID
                )
            )
            .firstMatch
        for _ in 0..<12 where !topAnchor.isHittable {
            app.swipeDown(velocity: .slow)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        }
        XCTAssertTrue(topAnchor.isHittable, "Expected to return to the top of the home screen.")
        // iOS 27 can report the anchor as hittable while the last swipe is
        // still settling beneath the navigation bar. Finish returning to the
        // scroll boundary before capturing the first active game's full row.
        for _ in 0..<2 {
            app.swipeDown(velocity: .slow)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        }
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let appWindow = app.windows.firstMatch
        XCTAssertTrue(
            appWindow.waitForExistence(timeout: 10),
            "Expected an application window before capturing \(name)."
        )
        if UIDevice.current.userInterfaceIdiom == .phone && name != "06-themes" {
            XCTAssertGreaterThan(
                appWindow.frame.height,
                appWindow.frame.width,
                "The iPhone app content must be portrait for \(name)."
            )
        } else {
            XCTAssertGreaterThan(
                appWindow.frame.width,
                appWindow.frame.height,
                "The app content must be landscape for \(name)."
            )
        }

        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.75))

        let springboard = XCUIApplication(
            bundleIdentifier: "com.apple.springboard"
        )
        guard waitForSystemNotificationBannersToClear(
            in: springboard,
            beforeCapturing: name
        ) else {
            return
        }

        let screenshot = XCUIScreen.main.screenshot()
        guard assertNoSystemNotificationBanner(
            in: springboard,
            whileCapturing: name
        ) else {
            return
        }
        let attachment = XCTAttachment(screenshot: screenshot, quality: .original)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        capturedSceneNames.append(name)
    }

    @discardableResult
    private func waitForSystemNotificationBannersToClear(
        in springboard: XCUIApplication,
        beforeCapturing sceneName: String
    ) -> Bool {
        let banner = systemNotificationBanner(in: springboard)
        let deadline = Date(timeIntervalSinceNow: 15)
        var clearSince: Date?

        while Date() < deadline {
            if banner.exists {
                clearSince = nil
            } else if let clearSince {
                if Date().timeIntervalSince(clearSince) >= 1 {
                    return true
                }
            } else {
                clearSince = Date()
            }

            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }

        keepSpringBoardDiagnostics(
            springboard,
            name: "System notification blocked \(sceneName)"
        )
        XCTFail(
            "Expected unrelated system notification banners to clear before capturing \(sceneName)."
        )
        return false
    }

    private func assertNoSystemNotificationBanner(
        in springboard: XCUIApplication,
        whileCapturing sceneName: String
    ) -> Bool {
        guard !systemNotificationBanner(in: springboard).exists else {
            keepSpringBoardDiagnostics(
                springboard,
                name: "System notification appeared during \(sceneName)"
            )
            XCTFail(
                "An unrelated system notification appeared while capturing \(sceneName); the screenshot was rejected."
            )
            return false
        }
        return true
    }

    private func systemNotificationBanner(
        in springboard: XCUIApplication
    ) -> XCUIElement {
        springboard
            .descendants(matching: .any)
            .matching(identifier: "NotificationShortLookView")
            .firstMatch
    }

    private func captureHomeScreenWidget() {
        let sceneName = "10-home-screen-widget"
        #if !targetEnvironment(macCatalyst)
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone
            ? .portrait
            : .landscapeRight
        #endif
        #if !targetEnvironment(macCatalyst)
        XCUIDevice.shared.press(.home)
        #endif

        let springboard = XCUIApplication(
            bundleIdentifier: "com.apple.springboard"
        )
        XCTAssertTrue(
            springboard.wait(for: .runningForeground, timeout: 10),
            "Expected SpringBoard before capturing \(sceneName)."
        )
        for _ in 0..<3 where homeScreenPage(in: springboard) == nil {
            #if !targetEnvironment(macCatalyst)
            XCUIDevice.shared.press(.home)
            #endif
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.75))
        }

        let expectedLandscape = UIDevice.current.userInterfaceIdiom != .phone
        XCTAssertTrue(
            waitUntil(timeout: 10) {
                let frame = springboard.windows.firstMatch.frame
                return expectedLandscape
                    ? frame.width > frame.height
                    : frame.height > frame.width
            },
            "Expected SpringBoard to settle into the screenshot orientation."
        )

        let homeScreenIcons = springboard
            .otherElements["Home screen icons"]
            .firstMatch
        guard homeScreenIcons.waitForExistence(timeout: 10) else {
            keepSpringBoardDiagnostics(
                springboard,
                name: "Home Screen icon grid missing"
            )
            XCTFail("Expected the Home Screen icon grid.")
            return
        }

        guard navigateToSurroundHomeScreenPage(
            in: springboard,
            homeScreenIcons: homeScreenIcons
        ) else {
            keepSpringBoardDiagnostics(
                springboard,
                name: "Surround Home Screen page missing"
            )
            XCTFail("Expected to find the Surround app on a Home Screen page.")
            return
        }

        guard isolateSurroundHomeScreenPage(
            in: springboard,
            homeScreenIcons: homeScreenIcons
        ) else {
            keepSpringBoardDiagnostics(
                springboard,
                name: "Surround Home Screen page was not isolated"
            )
            XCTFail("Expected a Home Screen page containing only Surround.")
            return
        }

        if !isScreenshotWidgetVisible(in: springboard) {
            addScreenshotWidget(
                to: springboard,
                homeScreenIcons: homeScreenIcons
            )
        }
        finishEditingHomeScreen(in: springboard)

        let widgetAppeared = waitUntil(timeout: 20) {
            self.isScreenshotWidgetVisible(in: springboard)
        }
        if !widgetAppeared {
            keepSpringBoardDiagnostics(
                springboard,
                name: "Widget missing after placement"
            )
        }
        guard widgetAppeared else {
            XCTFail("Expected the Surround widget to render its screenshot fixture.")
            return
        }
        assertFreshAppStoreWidgetFixture(in: springboard)

        let unwantedContent = visibleHomeScreenContent(
            in: springboard,
            homeScreenIcons: homeScreenIcons
        )
        .filter { $0.identifier != "Surround" }
        if !unwantedContent.isEmpty {
            keepSpringBoardDiagnostics(
                springboard,
                name: "Unexpected content on Surround Home Screen page"
            )
        }
        XCTAssertTrue(
            unwantedContent.isEmpty,
            "Expected no other apps or widgets on the Surround Home Screen page."
        )

        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.5))

        guard waitForSystemNotificationBannersToClear(
            in: springboard,
            beforeCapturing: sceneName
        ) else {
            return
        }

        let screenshot = XCUIScreen.main.screenshot()
        guard assertNoSystemNotificationBanner(
            in: springboard,
            whileCapturing: sceneName
        ) else {
            return
        }
        let attachment = XCTAttachment(
            screenshot: screenshot,
            quality: .original
        )
        attachment.name = sceneName
        attachment.lifetime = .keepAlways
        add(attachment)
        capturedSceneNames.append(sceneName)
    }

    private func assertFreshAppStoreWidgetFixture(
        in springboard: XCUIApplication
    ) {
        let identifierPrefix = [
            "surround.appstore.widget.ready",
            "medium",
            "games-\(SurroundUITestContract.appStoreScreenshotWidgetGameCount)",
            "displaying-2",
            "rendering-fullColor",
            "token-\(appStoreWidgetProofToken)",
            "locale-",
        ].joined(separator: ".")
        let readyContent = springboard
            .descendants(matching: .any)
            .matching(
                NSPredicate(
                    format: "identifier BEGINSWITH %@",
                    identifierPrefix
                )
            )
            .firstMatch

        guard readyContent.waitForExistence(timeout: 30) else {
            let unreadyContent = springboard
                .descendants(matching: .any)
                .matching(
                    NSPredicate(
                        format: "identifier BEGINSWITH %@",
                        "surround.appstore.widget.unready.medium."
                    )
                )
                .firstMatch
            keepSpringBoardDiagnostics(
                springboard,
                name: "App Store widget fixture was not ready"
            )
            let unreadyDetail = unreadyContent.exists
                ? " Widget reported '\(unreadyContent.identifier)'."
                : ""
            XCTFail(
                "Expected fresh, localized App Store screenshot content in "
                    + "the medium widget."
                    + unreadyDetail
            )
            return
        }

        let identifierSuffix = String(
            readyContent.identifier.dropFirst(identifierPrefix.count)
        )
        guard let expiryMarker = identifierSuffix.range(
            of: ".expires-",
            options: .backwards
        ) else {
            XCTFail("The App Store widget readiness identifier had no expiry.")
            return
        }
        let localeIdentifier = String(
            identifierSuffix[..<expiryMarker.lowerBound]
        )
        let expiryText = String(
            identifierSuffix[expiryMarker.upperBound...]
        )
        guard !localeIdentifier.isEmpty,
              let expiry = TimeInterval(expiryText) else {
            XCTFail(
                "The App Store widget readiness identifier had invalid locale or expiry metadata."
            )
            return
        }
        XCTAssertGreaterThan(
            Date(timeIntervalSince1970: expiry),
            Date().addingTimeInterval(5 * 60 * 60),
            "The App Store widget fixture must come from this capture run, not a stale timeline."
        )
    }

    private func isScreenshotWidgetVisible(
        in springboard: XCUIApplication
    ) -> Bool {
        springboard
            .icons
            .matching(identifier: "Surround")
            .allElementsBoundByIndex
            .contains {
                isVisibleOnScreen($0, in: springboard)
                    && ($0.frame.width >= 160 || $0.frame.height >= 160)
            }
    }

    private struct HomeScreenPage: Equatable {
        let current: Int
        let total: Int
    }

    private func navigateToSurroundHomeScreenPage(
        in springboard: XCUIApplication,
        homeScreenIcons: XCUIElement
    ) -> Bool {
        guard let initialPage = homeScreenPage(in: springboard) else {
            return false
        }
        if initialPage.current != 1,
           !navigate(
               from: initialPage,
               to: 1,
               in: springboard
           ) {
            return false
        }

        for _ in 0..<12 {
            if visibleSurroundAppIcon(
                in: springboard,
                homeScreenIcons: homeScreenIcons
            ) != nil {
                return true
            }

            guard let page = homeScreenPage(in: springboard),
                  page.current < page.total else {
                return false
            }
            guard navigate(
                from: page,
                to: page.current + 1,
                in: springboard
            ) else {
                return false
            }
        }
        return false
    }

    private func isolateSurroundHomeScreenPage(
        in springboard: XCUIApplication,
        homeScreenIcons: XCUIElement
    ) -> Bool {
        guard homeScreenPage(in: springboard) != nil else {
            return false
        }
        if UIDevice.current.userInterfaceIdiom == .phone {
            let visibleContent = visibleHomeScreenContent(
                in: springboard,
                homeScreenIcons: homeScreenIcons
            )
            return !visibleContent.isEmpty
                && visibleContent.allSatisfy { $0.identifier == "Surround" }
                && visibleSurroundAppIcon(
                    in: springboard,
                    homeScreenIcons: homeScreenIcons
                ) != nil
        }
        return isolateSurroundHomeScreenPageOnPad(
            in: springboard,
            homeScreenIcons: homeScreenIcons
        )
    }

    private func isolateSurroundHomeScreenPageOnPad(
        in springboard: XCUIApplication,
        homeScreenIcons: XCUIElement
    ) -> Bool {
        let unwantedIcons = visibleHomeScreenIcons(
            in: springboard,
            homeScreenIcons: homeScreenIcons
        )
        .filter { $0.identifier != "Surround" }
        if unwantedIcons.isEmpty {
            return visibleSurroundAppIcon(
                in: springboard,
                homeScreenIcons: homeScreenIcons
            ) != nil
        }

        guard enterHomeScreenEditMode(
            in: springboard,
            homeScreenIcons: homeScreenIcons
        ) else {
            return false
        }

        for _ in 0..<12 {
            guard let startingPage = homeScreenPage(in: springboard),
                  let surroundIcon = visibleSurroundAppIcon(
                      in: springboard,
                      homeScreenIcons: homeScreenIcons
                  ),
                  isHomeScreenEditing(in: springboard) else {
                return false
            }

            let window = springboard.windows.firstMatch
            let windowFrame = window.frame
            let iconCenterY = surroundIcon.frame.midY
            let destinationY = min(
                max(
                    iconCenterY,
                    windowFrame.minY + (windowFrame.height * 0.22)
                ),
                windowFrame.minY + (windowFrame.height * 0.68)
            )
            let normalizedY = (destinationY - windowFrame.minY)
                / windowFrame.height
            let source = surroundIcon.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)
            )
            let rightEdge = window.coordinate(
                withNormalizedOffset: CGVector(dx: 0.98, dy: normalizedY)
            )
            source.press(
                forDuration: 0.12,
                thenDragTo: rightEdge,
                withVelocity: .slow,
                thenHoldForDuration: 0.7
            )

            guard waitUntil(timeout: 8, condition: {
                guard let updatedPage = self.homeScreenPage(
                    in: springboard
                ) else {
                    return false
                }
                return updatedPage.current != startingPage.current
                    && self.visibleSurroundAppIcon(
                        in: springboard,
                        homeScreenIcons: homeScreenIcons
                    ) != nil
            }) else {
                return false
            }

            let visibleIcons = visibleHomeScreenIcons(
                in: springboard,
                homeScreenIcons: homeScreenIcons
            )
            if visibleIcons.count == 1,
               visibleIcons.first?.identifier == "Surround" {
                return true
            }
        }
        return false
    }

    private func enterHomeScreenEditMode(
        in springboard: XCUIApplication,
        homeScreenIcons: XCUIElement
    ) -> Bool {
        if isHomeScreenEditing(in: springboard) {
            return true
        }
        if UIDevice.current.userInterfaceIdiom != .phone {
            homeScreenIcons.coordinate(
                withNormalizedOffset: CGVector(dx: 0.72, dy: 0.72)
            )
            .press(forDuration: 1.5)
            return waitUntil(timeout: 5) {
                self.isHomeScreenEditing(in: springboard)
            }
        }

        guard let surroundIcon = visibleSurroundAppIcon(
            in: springboard,
            homeScreenIcons: homeScreenIcons
        ) else {
            return false
        }

        surroundIcon.press(forDuration: 0.8)
        guard let editHomeScreen = waitForFirstHittable(
            [
                springboard.buttons["Edit Home Screen"],
                springboard.menuItems["Edit Home Screen"],
            ],
            timeout: 5
        ) else {
            return false
        }
        editHomeScreen.tap()
        return waitUntil(timeout: 5) {
            self.isHomeScreenEditing(in: springboard)
        }
    }

    private func isHomeScreenEditing(
        in springboard: XCUIApplication
    ) -> Bool {
        let doneButton = springboard.buttons["Done"]
        return doneButton.exists && doneButton.isHittable
    }

    private func addScreenshotWidget(
        to springboard: XCUIApplication,
        homeScreenIcons: XCUIElement
    ) {
        if !isHomeScreenEditing(in: springboard) {
            guard enterHomeScreenEditMode(
                in: springboard,
                homeScreenIcons: homeScreenIcons
            ) else {
                keepSpringBoardDiagnostics(
                    springboard,
                    name: "Edit Home Screen action missing"
                )
                XCTFail("Expected the Edit Home Screen action.")
                return
            }
        }

        guard openWidgetGallery(
            in: springboard
        ) else {
            return
        }

        guard let searchField = waitForFirstHittable(
            [
                springboard.searchFields["Search Widgets"],
                springboard.searchFields
                    .matching(
                        NSPredicate(
                            format: "placeholderValue CONTAINS[c] %@",
                            "Widgets"
                        )
                    )
                    .firstMatch,
            ],
            timeout: 10
        ) else {
            keepSpringBoardDiagnostics(
                springboard,
                name: "Widget search missing"
            )
            XCTFail("Expected the widget gallery search field.")
            return
        }
        searchField.tap()
        searchField.typeText("Surround")

        guard let surroundResult = waitForFirstHittable(
            [
                springboard.cells["Surround"],
                springboard.buttons["Surround"],
                springboard.staticTexts["Surround"],
            ],
            timeout: 10
        ) else {
            keepSpringBoardDiagnostics(
                springboard,
                name: "Surround widget result missing"
            )
            XCTFail("Expected Surround in the widget gallery.")
            return
        }
        surroundResult.tap()

        guard let addSelectedWidget = waitForFirstHittable(
            [
                springboard.buttons
                    .matching(
                        NSPredicate(
                            format: "label CONTAINS[c] %@",
                            "Add Widget"
                        )
                    )
                    .firstMatch,
            ],
            timeout: 10
        ) else {
            keepSpringBoardDiagnostics(
                springboard,
                name: "Widget size picker missing"
            )
            XCTFail("Expected the widget size picker.")
            return
        }

        springboard.swipeLeft()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.75))
        addSelectedWidget.tap()
    }

    private func openWidgetGallery(
        in springboard: XCUIApplication
    ) -> Bool {
        guard let addWidget = findAddWidgetAction(in: springboard) else {
            keepSpringBoardDiagnostics(
                springboard,
                name: "Add Widget action missing"
            )
            XCTFail("Expected the Add Widget action.")
            return false
        }

        let tapStarted = Date()
        addWidget.tap()
        let tapDuration = Date().timeIntervalSince(tapStarted)
        if tapDuration >= 30 {
            let stall = XCTAttachment(
                string: "Add Widget tap took \(tapDuration) seconds."
            )
            stall.name = "Widget gallery SpringBoard stall"
            stall.lifetime = .keepAlways
            add(stall)
            XCTFail(
                "The iPadOS SpringBoard widget gallery did not become quiescent."
            )
            return false
        }
        return true
    }

    private func findAddWidgetAction(
        in springboard: XCUIApplication
    ) -> XCUIElement? {
        var addWidget = waitForFirstHittable(
            [
                springboard.buttons
                    .matching(
                        NSPredicate(
                            format: "label CONTAINS[c] %@",
                            "Add Widget"
                        )
                    )
                    .firstMatch,
                springboard.buttons["Add Widget"],
                springboard.buttons["Add"],
            ],
            timeout: 3
        )
        if addWidget == nil,
           let edit = waitForFirstHittable(
               [springboard.buttons["Edit"]],
               timeout: 3
           ) {
            edit.tap()
            addWidget = waitForFirstHittable(
                [
                    springboard.buttons
                        .matching(
                            NSPredicate(
                                format: "label CONTAINS[c] %@",
                                "Add Widget"
                            )
                        )
                        .firstMatch,
                    springboard.buttons["Add Widget"],
                    springboard.menuItems["Add Widget"],
                ],
                timeout: 5
            )
        }
        return addWidget
    }

    private func visibleHomeScreenContent(
        in springboard: XCUIApplication,
        homeScreenIcons: XCUIElement
    ) -> [XCUIElement] {
        let screenFrame = springboard.windows.firstMatch.frame
        let homeScreenBottom = screenFrame.minY
            + (screenFrame.height * 0.84)
        return homeScreenIcons.icons.allElementsBoundByIndex.filter {
            isVisibleOnScreen($0, in: springboard)
                && $0.frame.midY < homeScreenBottom
        }
    }

    private func visibleHomeScreenIcons(
        in springboard: XCUIApplication,
        homeScreenIcons: XCUIElement
    ) -> [XCUIElement] {
        visibleHomeScreenContent(
            in: springboard,
            homeScreenIcons: homeScreenIcons
        )
        .filter {
            $0.frame.width < 160
                && $0.frame.height < 160
        }
    }

    private func visibleSurroundAppIcon(
        in springboard: XCUIApplication,
        homeScreenIcons: XCUIElement
    ) -> XCUIElement? {
        homeScreenIcons
            .icons
            .matching(identifier: "Surround")
            .allElementsBoundByIndex
            .first {
                isVisibleOnScreen($0, in: springboard)
                    && $0.frame.width < 160
                    && $0.frame.height < 160
            }
    }

    private func isVisibleOnScreen(
        _ element: XCUIElement,
        in springboard: XCUIApplication
    ) -> Bool {
        guard element.exists else {
            return false
        }
        let frame = element.frame
        let screenFrame = springboard.windows.firstMatch.frame
        return frame.width > 1
            && frame.height > 1
            && frame.intersects(screenFrame)
    }

    private func homeScreenPage(
        in springboard: XCUIApplication
    ) -> HomeScreenPage? {
        let indicator = springboard
            .pageIndicators["Page control"]
            .firstMatch
        guard indicator.exists else {
            return nil
        }
        let numbers = String(describing: indicator.value ?? "")
            .components(
                separatedBy: CharacterSet.decimalDigits.inverted
            )
            .compactMap(Int.init)
        guard numbers.count >= 2 else {
            return nil
        }
        guard numbers[0] <= numbers[1] else {
            return nil
        }
        return HomeScreenPage(
            current: numbers[0],
            total: numbers[1]
        )
    }

    private func navigate(
        from startingPage: HomeScreenPage?,
        to target: Int,
        in springboard: XCUIApplication
    ) -> Bool {
        guard var page = startingPage ?? homeScreenPage(in: springboard),
              target >= 1,
              target <= page.total else {
            return false
        }

        while page.current != target {
            let previousPage = page
            if page.current < target {
                springboard.swipeLeft()
            } else {
                springboard.swipeRight()
            }
            guard waitUntil(timeout: 5, condition: {
                guard let updatedPage = self.homeScreenPage(
                    in: springboard
                ) else {
                    return false
                }
                return updatedPage.current != previousPage.current
            }), let updatedPage = homeScreenPage(in: springboard) else {
                return false
            }
            page = updatedPage
        }
        return true
    }

    private func finishEditingHomeScreen(
        in springboard: XCUIApplication
    ) {
        let doneButton = springboard.buttons["Done"]
        let wasEditing = isHomeScreenEditing(in: springboard)
            || doneButton.waitForExistence(timeout: 2)
        guard wasEditing else {
            return
        }
        if let done = waitForFirstHittable(
            [doneButton],
            timeout: 5
        ) {
            done.tap()
            if !waitUntil(timeout: 5, condition: {
                !doneButton.exists
            }) {
                #if !targetEnvironment(macCatalyst)
                XCUIDevice.shared.press(.home)
                #endif
                _ = waitUntil(timeout: 5) {
                    !doneButton.exists
                }
            }
        } else {
            #if !targetEnvironment(macCatalyst)
            XCUIDevice.shared.press(.home)
            #endif
            _ = waitUntil(timeout: 5) {
                !doneButton.exists
            }
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
    }

    private func waitForFirstHittable(
        _ elements: [XCUIElement],
        timeout: TimeInterval
    ) -> XCUIElement? {
        var result: XCUIElement?
        _ = waitUntil(timeout: timeout) {
            result = elements.first(where: { $0.exists && $0.isHittable })
            return result != nil
        }
        return result
    }

    private func waitUntil(
        timeout: TimeInterval,
        condition: () -> Bool
    ) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        repeat {
            if condition() {
                return true
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        } while Date() < deadline
        return condition()
    }

    private func keepSpringBoardDiagnostics(
        _ springboard: XCUIApplication,
        name: String
    ) {
        let hierarchy = XCTAttachment(string: springboard.debugDescription)
        hierarchy.name = "SpringBoard hierarchy – \(name)"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)

        let screenshot = XCTAttachment(
            screenshot: XCUIScreen.main.screenshot(),
            quality: .original
        )
        screenshot.name = "SpringBoard screenshot – \(name)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @discardableResult
    private func element(
        _ identifier: String,
        in app: XCUIApplication,
        matching elementType: XCUIElement.ElementType = .any,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let element = app
            .descendants(matching: elementType)
            .matching(identifier: identifier)
            .firstMatch
        let appeared = element.waitForExistence(timeout: 10)
        if !appeared {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Accessibility hierarchy – missing \(identifier)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertTrue(
            appeared,
            "Expected element with identifier \(identifier)",
            file: file,
            line: line
        )
        return element
    }

    private func tap(
        _ identifier: String,
        in app: XCUIApplication,
        matching elementType: XCUIElement.ElementType = .any,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let element = element(
            identifier,
            in: app,
            matching: elementType,
            file: file,
            line: line
        )
        let hittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: element
        )
        let result = waitWithFinalCheck(for: [hittable], timeout: 10)
        XCTAssertEqual(
            result,
            .completed,
            "Expected element with identifier \(identifier) to be hittable",
            file: file,
            line: line
        )
        element.tap()
    }
}
