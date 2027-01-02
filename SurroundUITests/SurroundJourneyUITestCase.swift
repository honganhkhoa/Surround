//
//  SurroundJourneyUITestCase.swift
//  SurroundUITests
//
//  Launch, element-resolution, and navigation helpers shared by the offline
//  journey suites. The screenshot suites keep their own private versions of
//  several of these names, so they live below `SurroundUITestCase`.
//

import XCTest
import UIKit
#if targetEnvironment(simulator)
import notify
#endif

class SurroundJourneyUITestCase: SurroundUITestCase {
    enum ScrollRevealAxis {
        case horizontal
        case vertical
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Where `waitsLookFirst` holds, the journey suites evaluate a wait's
    /// condition directly before its waiter starts. A waiter evaluates a
    /// predicate expectation about a second after the wait begins and never
    /// sooner, and most of these waits are for something that already holds
    /// (see `exists(within:)`). A condition that holds at once returns after
    /// `settle`'s pause; any other wait goes on as before. The activity
    /// names the wait in the log either way.
    override func waitWithFinalCheck(
        for expectations: [XCTNSPredicateExpectation],
        timeout: TimeInterval
    ) -> XCTWaiter.Result {
        guard Self.waitsLookFirst else { return super.waitWithFinalCheck(for: expectations, timeout: timeout) }
        let conditions = expectations.map(\.expectationDescription).joined(separator: ", ")
        return XCTContext.runActivity(named: "Waiting \(timeout)s: \(conditions)") { _ in
            if expectations.allSatisfy({ passesDirectCheck($0) }) {
                Self.settle(arrived: false)
                return .completed
            }
            return super.waitWithFinalCheck(for: expectations, timeout: timeout)
        }
    }

    #if targetEnvironment(simulator)
    /// Xcode 26 can detach the simulated keyboard after sending a
    /// shortcut. A new app process then has no shortcuts registered with
    /// the system. Restore the attachment before UIKit starts up again.
    private func prepareShortcutKeyboard() {
        guard ProcessInfo.processInfo.environment["SURROUND_UI_IPAD_SHORTCUT_KEYBOARD"] == "1",
              UIDevice.current.userInterfaceIdiom == .pad else { return }

        let name = "GSEventHardwareKeyboardAttached"
        var token: Int32 = 0
        guard notify_register_check(name, &token) == NOTIFY_STATUS_OK else {
            print("Unable to check the iPad simulator keyboard before launch.")
            return
        }
        defer { notify_cancel(token) }
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK else {
            print("Unable to read the iPad simulator keyboard before launch.")
            return
        }
        guard state & 0xff == 0 else { return }
        // Preserve the other flags. The shell runner puts back the
        // original value on exit, including after an interrupted test.
        let attached = state | 1
        guard notify_set_state(token, attached) == NOTIFY_STATUS_OK, notify_post(name) == NOTIFY_STATUS_OK else {
            print("Unable to reattach the iPad simulator keyboard from \(state).")
            return
        }
        print("Restored the iPad simulator keyboard from \(state) to \(attached) before launch.")
    }
    #endif

    var animationDiagnosticsEnabled: Bool {
        ProcessInfo.processInfo.environment[
            "SURROUND_UI_ANIMATION_DIAGNOSTICS"
        ] == "1"
    }

    func traceAnimationTest(_ event: String) {
        guard animationDiagnosticsEnabled else { return }
        let message =
            "[SurroundAnimationTest] \(event) uptime=\(ProcessInfo.processInfo.systemUptime)\n"
        FileHandle.standardOutput.write(Data(message.utf8))
    }

    /// English unless a manual fit run sets SURROUND_UI_LANGUAGE (Xcode
    /// forwards TEST_RUNNER_SURROUND_UI_LANGUAGE), for example `de` or `ja`.
    var languageLaunchArguments: [String] {
        languageLaunchArguments(for: ProcessInfo.processInfo.environment["SURROUND_UI_LANGUAGE"] ?? "en")
    }

    /// The app's language and its region's locale, for example `fr` with fr_FR.
    func languageLaunchArguments(for language: String) -> [String] {
        let locales = ["en": "en_US", "de": "de_DE", "es": "es_ES", "fr": "fr_FR", "id": "id_ID",
                       "ja": "ja_JP", "ko": "ko_KR", "ms": "ms_MY", "pt-BR": "pt_BR", "pt-PT": "pt_PT",
                       "th": "th_TH", "vi": "vi_VN", "zh-Hans": "zh_CN", "zh-Hant": "zh_TW"]
        return ["-AppleLanguages", "(\(language))",
                "-AppleLocale", locales[language] ?? language.replacingOccurrences(of: "-", with: "_")]
    }

    /// - Parameter language: A journey's own language, such as `fr`, in place
    ///   of English or SURROUND_UI_LANGUAGE's.
    /// - Parameter restoreIPadWindow: Set to false when checking the initial
    ///   layout without any user input after launch.
    func launchApp(
        additionalLaunchArguments: [String] = [],
        launchEnvironment: [String: String] = [:],
        orientation: UIDeviceOrientation = .landscapeLeft,
        language: String? = nil,
        restoreIPadWindow: Bool = true
    ) -> XCUIApplication {
        #if !targetEnvironment(macCatalyst)
        XCUIDevice.shared.orientation = orientation
        #endif

        let app = XCUIApplication()
        app.launchEnvironment = launchEnvironment
        app.launchArguments = (language.map { languageLaunchArguments(for: $0) } ?? languageLaunchArguments) + [
            SurroundUITestContract.launchArgument,
        ] + additionalLaunchArguments
        #if DEBUG
        #if targetEnvironment(macCatalyst)
        app.launchArguments.append(SurroundUITestContract.boardTextProbeLaunchArgument)
        #endif
        app.launchArguments += SurroundUITestContract.noticesHostProbeArguments(ProcessInfo.processInfo.environment)
        // XCTest can wait longer than the entire 30 s outage during
        // launch. Keep Reconnecting visible until the journey advances it.
        app.launchArguments.append(SurroundUITestContract.connectionOutageHeldLaunchArgument)
        #endif
        if animationDiagnosticsEnabled {
            #if SURROUND_ANIMATION_DIAGNOSTICS
            app.launchArguments.append(
                SurroundUITestContract.animationDiagnosticsLaunchArgument
            )
            traceAnimationTest("launch tracing=enabled")
            #else
            // An ordinary Debug app stops at launch when it is asked for a
            // trace, so a test that continues after this failure launches
            // without the argument.
            XCTFail("SURROUND_UI_ANIMATION_DIAGNOSTICS=1 needs test products built with the SURROUND_ANIMATION_DIAGNOSTICS compilation condition (TESTING.md).")
            #endif
        }
        registerAppTermination(app)
        #if targetEnvironment(simulator)
        prepareShortcutKeyboard()
        #endif
        app.launch()
        #if targetEnvironment(macCatalyst)
        app.activate()
        #else
        // A window resized by an earlier journey can reopen narrow in
        // either orientation, even when that journey ended full screen.
        if restoreIPadWindow, UIDevice.current.userInterfaceIdiom == .pad, #available(iOS 26.0, *) {
            restoreFullSizeWindow(in: app)
        }
        #endif
        return app
    }

    #if DEBUG
    /// Advance the fixture's 30 s outage only after checking Reconnecting.
    /// A retry starts its own held wait.
    func passUnreachableDelay(in app: XCUIApplication) {
        #if targetEnvironment(macCatalyst)
        app.typeKey("u", modifierFlags: [.control, .option, .command])
        #else
        post(.passUnreachableDelay)
        #endif
    }

    /// Posts a Debug superchat command (TESTING.md) through the Darwin notify
    /// center. The runner shares the simulator's notify server, so every
    /// offline window's service in the app hears it.
    func post(_ command: SurroundUITestContract.SuperchatCommand) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(command.rawValue as CFString), nil, nil, true
        )
    }

    /// Posts a Debug connection command the same way: every offline
    /// window's socket goes down, as a lost connection takes it, or comes
    /// back; an outage's 30 s, which a journey's launch holds, pass at once
    /// (pass them once the outage shows); or what a launch argument holds
    /// back, a game or a player search, comes.
    func post(_ command: SurroundUITestContract.ConnectionCommand) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(command.rawValue as CFString), nil, nil, true
        )
    }
    #endif

    /// Whether a tab of the tab bar takes a touch.
    func tabBarShows(in app: XCUIApplication) -> Bool {
        app.tabBars.buttons.allElementsBoundByIndex.contains { $0.isHittable }
    }

    @discardableResult
    func element(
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
        let appeared = element.exists(within: 10)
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

    // iPadOS 27 no longer forwards SwiftUI accessibility identifiers to the
    // buttons inside a presented Menu. They keep only their label, which can
    // append a subtitle ("Title, subtitle") or a count ("Title (2)"). Match
    // the identifier, or else an unidentified button or menu item with that
    // title, so identifiable controls outside the menu never match by label.
    func menuButton(
        _ accessibilityIdentifier: String,
        title: String,
        in app: XCUIApplication
    ) -> XCUIElement {
        #if targetEnvironment(macCatalyst)
        // A Catalyst context menu belongs to a window. Its items can
        // expose only the native title, also used by the main menu bar.
        app.windows.menuItems.matching(NSPredicate(
            format: "identifier == %@ OR title == %@ OR label == %@",
            accessibilityIdentifier, title, title
        )).firstMatch
        #else
        app.descendants(matching: .any).matching(
            NSPredicate(
                format: "(elementType == %lu OR elementType == %lu) AND (identifier == %@ OR (identifier == '' AND (label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@)))",
                XCUIElement.ElementType.button.rawValue,
                XCUIElement.ElementType.menuItem.rawValue,
                accessibilityIdentifier,
                title,
                title + ", ",
                title + " ("
            )
        ).firstMatch
        #endif
    }

    @discardableResult
    func requiredMenuButton(
        _ accessibilityIdentifier: String,
        title: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let menuItem = menuButton(accessibilityIdentifier, title: title, in: app)
        let appeared = menuItem.exists(within: 10)
        if !appeared {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name =
                "Accessibility hierarchy – missing menu item \(accessibilityIdentifier)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertTrue(
            appeared,
            "Expected menu item \(accessibilityIdentifier) titled \(title)",
            file: file,
            line: line
        )
        return menuItem
    }

    func unresolvedAnalyzeMenuItem(
        _ accessibilityIdentifier: String,
        catalystTitle: String,
        in app: XCUIApplication
    ) -> XCUIElement {
        #if targetEnvironment(macCatalyst)
        let menuItems = app.descendants(matching: .menuItem)
        let exactTitleItem = menuItems
            .matching(identifier: catalystTitle)
            .firstMatch
        if exactTitleItem.exists {
            return exactTitleItem
        }

        return menuItems.matching(
            NSPredicate(
                format: "identifier == %@ OR label == %@ OR title == %@ OR value == %@ OR identifier BEGINSWITH %@ OR label BEGINSWITH %@ OR title BEGINSWITH %@ OR value BEGINSWITH %@",
                catalystTitle,
                catalystTitle,
                catalystTitle,
                catalystTitle,
                catalystTitle,
                catalystTitle,
                catalystTitle,
                catalystTitle
            )
        ).firstMatch
        #else
        return menuButton(accessibilityIdentifier, title: catalystTitle, in: app)
        #endif
    }

    @discardableResult
    func analyzeMenuItem(
        _ accessibilityIdentifier: String,
        catalystTitle: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let menuItem = unresolvedAnalyzeMenuItem(
            accessibilityIdentifier,
            catalystTitle: catalystTitle,
            in: app
        )
        let appeared = menuItem.exists(within: 10)
        if !appeared {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name =
                "Accessibility hierarchy – missing menu item \(catalystTitle)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertTrue(
            appeared,
            "Expected menu item titled \(catalystTitle)",
            file: file,
            line: line
        )
        return menuItem
    }

    func tap(
        _ identifier: String,
        in app: XCUIApplication,
        matching elementType: XCUIElement.ElementType = .any,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        #if targetEnvironment(macCatalyst)
        let id = SurroundUITestContract.AccessibilityID.self
        if identifier == id.homeNewGame || identifier == id.homePreferredSettings {
            let title = identifier == id.homeNewGame ? "New Game" : "Preferred Settings"
            click(macHomeControl(title, identifier: identifier, in: app), name: title, file: file, line: line)
            return
        }
        if identifier == id.gameAnalyzeToggle {
            click(gameAnalyzeControl(in: app), name: "Analysis", file: file, line: line)
            return
        }
        if identifier == id.gameAnalyzeActionsMenu || identifier == id.gameAnalyzeMarkerMenu {
            // Catalyst exposes both controls as pop-up buttons. Hit the
            // centre and verify the menu that opens.
            let menu = element(identifier, in: app, file: file, line: line)
            click(menu, name: identifier, file: file, line: line)
            return
        }
        #endif
        let element = element(
            identifier,
            in: app,
            matching: elementType,
            file: file,
            line: line
        )
        tap(
            element,
            description: identifier,
            in: app,
            file: file,
            line: line
        )
    }

    func tap(
        _ element: XCUIElement,
        description: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        // One stalled snapshot on a hosted runner can take most of a
        // 10-second window, so allow the longer settle time.
        let isHittable = waitUntilHittable(element, timeout: stateSettleTimeout)
        if !isHittable {
            let hierarchy = XCTAttachment(
                string: """
                Element:
                \(element.debugDescription)

                Application hierarchy:
                \(app.debugDescription)
                """
            )
            hierarchy.name =
                "Accessibility hierarchy – not hittable \(description)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertEqual(
            isHittable,
            true,
            "Expected \(description) to be hittable",
            file: file,
            line: line
        )
        activate(element)
    }

    func activate(_ element: XCUIElement) {
        #if targetEnvironment(macCatalyst)
        element.click()
        #else
        element.tap()
        #endif
    }

    /// The Back a person sees, a button matching `predicate`: the first
    /// hittable one in a navigation bar inside `scope`, else anywhere in it,
    /// as on the Duo, whose rail, and a sheet's own, hold Back outside a
    /// navigation bar. Nil, and a failure, when none shows within ten
    /// seconds.
    func visibleBack(_ predicate: NSPredicate, in scope: XCUIElement, description: String,
                     file: StaticString = #filePath, line: UInt = #line) -> XCUIElement? {
        let candidates = [scope.navigationBars.buttons.matching(predicate), scope.buttons.matching(predicate)]
        var back: XCUIElement?
        let found = pollUntil(timeout: 10) {
            back = candidates.lazy.compactMap { $0.allElementsBoundByIndex.first { $0.isHittable } }.first
            return back != nil
        }
        XCTAssertTrue(found, "Expected \(description)", file: file, line: line)
        return back
    }

    func waitUntilHittable(
        _ element: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let hittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: element
        )
        return waitWithFinalCheck(for: [hittable], timeout: timeout) == .completed
    }

    /// One read of an element that can go at any moment, such as a keyboard
    /// as it leaves, a bar as it hides or a status line as its words change:
    /// nil when it isn't listed, or goes before the read. Reading a property
    /// of an element XCTest no longer finds records a failure, where a
    /// snapshot throws; `exists` comes first because it answers at once for
    /// an element that isn't there, which a snapshot retries for seconds.
    /// A snapshot's frames are in the coordinates of the element's own
    /// window: the screen's while the app's window fills the screen, but not
    /// in an iPad window resized away from the screen's origin, and not for
    /// the keyboard, whose window stays upright as a phone turns. Compare
    /// positions there with `frame`.
    func listedSnapshot(of element: XCUIElement) -> XCUIElementSnapshot? {
        guard element.exists else { return nil }
        return try? element.snapshot()
    }

    /// Whether a docked software keyboard shows, from one snapshot of it:
    /// more than 100 pt across its shorter side, which the shortcuts bar a
    /// connected hardware keyboard leaves isn't. A keyboard that leaves as it
    /// is read, after Cancel, reads as none. A snapshot gives the keyboard's
    /// frame in its own window's coordinates, turned with a phone in
    /// landscape, so only its size is read.
    func showsDockedKeyboard(in app: XCUIApplication) -> Bool {
        guard let size = listedSnapshot(of: app.keyboards.firstMatch)?.frame.size else { return false }
        return min(size.width, size.height) > 100
    }

    /// The docked software keyboard's frame: taller than 100 pt, across most
    /// of the window, along its bottom edge. XCTest reports the key grid,
    /// without the home indicator's and dictation's strip on modern phones.
    /// Nil for none, and for the shortcuts bar alone that a connected
    /// hardware keyboard leaves. Read while the keyboard rises or stays,
    /// once a snapshot has found it docked.
    func dockedKeyboardFrame(in app: XCUIApplication) -> CGRect? {
        guard showsDockedKeyboard(in: app) else { return nil }
        let frame = app.keyboards.firstMatch.frame
        let window = windowFrame(in: app)
        guard frame.height > 100, frame.minX >= window.minX - 1, frame.maxX <= window.maxX + 1,
              frame.width >= window.width * 0.6, window.maxY - frame.maxY >= -1,
              window.maxY - frame.maxY <= 100 else { return nil }
        return frame
    }

    @discardableResult
    func revealChatItem(
        _ identifier: String,
        in app: XCUIApplication,
        matching elementType: XCUIElement.ElementType = .any,
        interactionPoint: CGVector = CGVector(dx: 0.5, dy: 0.5),
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        openGameChat(in: app, file: file, line: line)
        let chatLog = element(
            SurroundUITestContract.AccessibilityID.gameChatLog,
            in: app,
            matching: .scrollView,
            file: file,
            line: line
        )
        let target = app.descendants(matching: elementType)
            .matching(identifier: identifier)
            .firstMatch

        for attempt in 0...8 {
            var targetExists = target.exists
            var targetFrame = targetExists ? target.frame : .null
            var chatLogFrame = visibleChatLogViewport(chatLog.frame, in: app)
            print("[ChatReveal] \(identifier) attempt=\(attempt) target=\(targetFrame) viewport=\(chatLogFrame)")
            if hasTappableInteractionPoint(
                interactionPoint,
                targetFrame,
                in: chatLogFrame
            ) {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                targetExists = target.exists
                targetFrame = targetExists ? target.frame : .null
                chatLogFrame = visibleChatLogViewport(chatLog.frame, in: app)
                if hasTappableInteractionPoint(
                    interactionPoint,
                    targetFrame,
                    in: chatLogFrame
                ) {
                    #if targetEnvironment(macCatalyst)
                    // As for click(_:name:), use the visible screen point.
                    return target
                    #else
                    if targetFrame.height > chatLogFrame.height
                        || target.isHittable {
                        return target
                    }
                    #endif
                }
            }

            guard attempt < 8 else { break }

            let dragTargetFrame = targetExists
                ? validInteractionFrame(
                    targetFrame,
                    interactionPoint: interactionPoint
                ) : nil
            // Materialize older lazy rows first, then control short corrections
            // in the composer's small viewport without overshooting the target.
            guard dragScrollView(
                chatLog,
                axis: .vertical,
                targetFrame: dragTargetFrame,
                containerFrame: chatLogFrame,
                interactionPoint: interactionPoint,
                dragStartPoint: CGPoint(
                    x: chatLogFrame.midX,
                    y: chatLogFrame.midY
                ),
                dragVelocity: dragTargetFrame == nil
                    ? .slow : XCUIGestureVelocity(rawValue: 60),
                dragHoldDuration: 0.2
            ) else { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }

        keepInteractionHierarchy(
            target,
            container: chatLog,
            in: app,
            reason: "unable to reveal chat item \(identifier)"
        )
        XCTFail(
            "Expected chat item \(identifier) to become visible and hittable",
            file: file,
            line: line
        )
        return target
    }

    func tapChatItem(
        _ identifier: String,
        in app: XCUIApplication,
        matching elementType: XCUIElement.ElementType = .any,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let interactionPoint = CGVector(dx: 0.5, dy: 0.5)
        let target = revealChatItem(
            identifier,
            in: app,
            matching: elementType,
            interactionPoint: interactionPoint,
            file: file,
            line: line
        )
        activate(target, at: interactionPoint)
    }

    func hasTappableInteractionPoint(
        _ interactionPoint: CGVector,
        _ elementFrame: CGRect,
        in containerFrame: CGRect
    ) -> Bool {
        guard let elementFrame = validInteractionFrame(
            elementFrame,
            interactionPoint: interactionPoint
        ), !containerFrame.isEmpty else {
            return false
        }

        let screenPoint = CGPoint(
            x: elementFrame.minX + elementFrame.width * interactionPoint.dx,
            y: elementFrame.minY + elementFrame.height * interactionPoint.dy
        )
        return containerFrame.insetBy(dx: 4, dy: 4).contains(screenPoint)
    }

    func validInteractionFrame(
        _ frame: CGRect,
        interactionPoint: CGVector
    ) -> CGRect? {
        guard !frame.isEmpty,
              !frame.isNull,
              frame.minX.isFinite,
              frame.minY.isFinite,
              frame.width.isFinite,
              frame.height.isFinite else {
            return nil
        }

        let x = frame.minX + frame.width * interactionPoint.dx
        let y = frame.minY + frame.height * interactionPoint.dy
        return x.isFinite && y.isFinite ? frame : nil
    }

    func dragScrollView(
        _ scrollView: XCUIElement,
        axis: ScrollRevealAxis,
        targetFrame: CGRect?,
        containerFrame: CGRect,
        interactionPoint: CGVector,
        dragStartPoint: CGPoint? = nil,
        dragVelocity: XCUIGestureVelocity? = nil,
        dragHoldDuration: TimeInterval = 0
    ) -> Bool {
        guard !containerFrame.isEmpty else { return false }

        let viewportLength: CGFloat
        let targetCoordinate: CGFloat?
        let viewportCenter: CGFloat
        switch axis {
        case .horizontal:
            viewportLength = containerFrame.width
            targetCoordinate = targetFrame.map {
                $0.minX + $0.width * interactionPoint.dx
            }
            viewportCenter = containerFrame.midX
        case .vertical:
            viewportLength = containerFrame.height
            targetCoordinate = targetFrame.map {
                $0.minY + $0.height * interactionPoint.dy
            }
            viewportCenter = containerFrame.midY
        }

        guard viewportLength.isFinite, viewportLength > 0 else {
            return false
        }

        let maximumDelta = viewportLength * 0.3
        let requestedDelta = targetCoordinate.map { viewportCenter - $0 }
            ?? maximumDelta
        guard requestedDelta.isFinite else { return false }
        let clampedDelta = min(
            maximumDelta,
            max(-maximumDelta, requestedDelta)
        )
        let minimumEffectiveDelta = min(CGFloat(12), maximumDelta)
        guard abs(clampedDelta) >= minimumEffectiveDelta else {
            return false
        }
        let dragDelta = clampedDelta

        let start: XCUICoordinate
        if let dragStartPoint {
            let scrollFrame = scrollView.frame
            start = scrollView.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(
                    dx: dragStartPoint.x - scrollFrame.minX,
                    dy: dragStartPoint.y - scrollFrame.minY
                ))
        } else {
            start = scrollView.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
            )
        }
        let offset: CGVector
        switch axis {
        case .horizontal:
            offset = CGVector(dx: dragDelta, dy: 0)
        case .vertical:
            offset = CGVector(dx: 0, dy: dragDelta)
        }
        #if targetEnvironment(macCatalyst)
        // A Mac swipe requires a hit point for the scroll view itself.
        // Scroll at the measured point inside the visible pane instead.
        start.scroll(byDeltaX: offset.dx, deltaY: offset.dy)
        #else
        if let dragVelocity {
            start.press(
                forDuration: 0.05,
                thenDragTo: start.withOffset(offset),
                withVelocity: dragVelocity,
                thenHoldForDuration: dragHoldDuration
            )
        } else {
            start.press(
                forDuration: 0.05,
                thenDragTo: start.withOffset(offset)
            )
        }
        #endif
        return true
    }

    func activate(
        _ element: XCUIElement,
        at interactionPoint: CGVector
    ) {
        let coordinate = element.coordinate(
            withNormalizedOffset: interactionPoint
        )
        #if targetEnvironment(macCatalyst)
        coordinate.click()
        #else
        coordinate.tap()
        #endif
    }

    func keepInteractionHierarchy(
        _ element: XCUIElement,
        container: XCUIElement,
        in app: XCUIApplication,
        reason: String
    ) {
        let hierarchy = XCTAttachment(
            string: """
            Element:
            \(element.debugDescription)

            Container:
            \(container.debugDescription)

            Application hierarchy:
            \(app.debugDescription)
            """
        )
        hierarchy.name = "Accessibility hierarchy – \(reason)"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    // Deadlines, not sleeps: each wait returns as soon as its condition holds.
    // On hosted runners a single accessibility query can hang for about nine
    // seconds before XCTest retries it, which used up the old 5- and 10-second
    // windows while the app had already reached the expected state.
    let stateSettleTimeout: TimeInterval = 30

    func waitForValue(
        _ value: String,
        in textField: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let completeValue = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", value),
            object: textField
        )
        return waitWithFinalCheck(for: [completeValue], timeout: timeout) == .completed
    }

    func assertSelected(
        _ identifier: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let selectedElement = element(
            identifier,
            in: app,
            file: file,
            line: line
        )
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == true"),
            object: selectedElement
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [selected], timeout: stateSettleTimeout),
            .completed,
            "Expected element with identifier \(identifier) to be selected",
            file: file,
            line: line
        )
    }

    func assertNotSelected(
        _ identifier: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let selectedElement = element(
            identifier,
            in: app,
            file: file,
            line: line
        )
        let notSelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == false"),
            object: selectedElement
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [notSelected], timeout: stateSettleTimeout),
            .completed,
            "Expected element with identifier \(identifier) not to be selected",
            file: file,
            line: line
        )
    }

    func scrollIntoTappableArea(
        _ element: XCUIElement,
        in app: XCUIApplication
    ) {
        if element.identifier.hasPrefix("quickMatch.") {
            let scroll = app.scrollViews[SurroundUITestContract.AccessibilityID.quickMatchScroll]
            if scroll.exists {
                for _ in 0..<10 {
                    let safeFrame = scroll.frame.insetBy(dx: 0, dy: 8)
                    if element.isHittable && safeFrame.contains(element.frame) { return }
                    if element.frame.minY < safeFrame.minY {
                        scroll.swipeDown()
                    } else {
                        scroll.swipeUp()
                    }
                }
                return
            }
        }
        for _ in 0..<4 {
            #if targetEnvironment(macCatalyst)
            guard !element.isHittable else {
                return
            }
            app.swipeUp()
            #else
            let frame = element.frame
            // Only a target near the top can sit under a bar, and only one
            // in the bottom half under the bottom chrome, so others skip the
            // snapshots. A tap lands at the target's center; under a bar or
            // the keyboard, it reaches that. With no bottom chrome measured,
            // the target keeps 100 pt clear of the window's bottom edge.
            let safeTop = frame.midY < app.frame.minY + 240
                ? topChromeBottom(over: frame, in: app) : app.frame.minY
            let safeBottom = (frame.maxY > app.frame.midY ? bottomChromeTop(over: frame, in: app) : nil)
                ?? app.frame.maxY - 100
            let overlapsTopEdge = frame.minY < app.frame.minY || frame.midY < safeTop
            let overlapsBottomChrome = frame.maxY > safeBottom

            guard !element.isHittable
                    || overlapsTopEdge
                    || overlapsBottomChrome else {
                return
            }

            if overlapsTopEdge {
                // XCTest can report a partially clipped LazyVGrid button as
                // hittable, then dispatch its coordinate tap through another
                // row. Move the entire target back inside the viewport.
                // Drag in the target's own column: on a wide iPad, Settings'
                // centred scroll view ends short of 75% of the window. A
                // target wholly above the viewport gets a half-window drag.
                // Holding before lifting leaves no momentum, so the target
                // stops where the next pass measures it.
                let column = (frame.midX - app.frame.minX) / app.frame.width
                let dx = min(0.95, max(0.05, column))
                let distance: CGFloat = frame.maxY < safeTop ? 0.5 : 0.15
                let dragStartsAt = app.coordinate(
                    withNormalizedOffset: CGVector(dx: dx, dy: 0.35)
                )
                let dragEndsAt = app.coordinate(
                    withNormalizedOffset: CGVector(dx: dx, dy: 0.35 + distance)
                )
                dragStartsAt.press(forDuration: 0.05, thenDragTo: dragEndsAt,
                                   withVelocity: .default, thenHoldForDuration: 0.1)
            } else {
                app.swipeUp()
            }
            #endif
        }
    }

    /// The bottom edge of the navigation and top tab bars over a target's
    /// column. XCTest reports a row that scrolled under them as hittable,
    /// but its tap reaches the bar. A control that belongs to a bar is
    /// measured from the window instead.
    private func topChromeBottom(over target: CGRect, in app: XCUIApplication) -> CGFloat {
        let window = app.frame
        // One snapshot instead of a query per bar; window chrome keeps its
        // live frame in a landscape snapshot.
        var bars = [CGRect]()
        var barMembers = [CGRect]()
        var pending = [(node: XCUIElementSnapshot, inBar: Bool)]()
        if let root = try? app.snapshot() { pending.append((root, false)) }
        while let (node, inBar) = pending.popLast() {
            let isBar = node.elementType == .navigationBar || node.elementType == .tabBar
            if isBar { bars.append(node.frame) }
            if inBar || isBar { barMembers.append(node.frame) }
            pending.append(contentsOf: node.children.map { (node: $0, inBar: inBar || isBar) })
        }
        let isBarMember = barMembers.contains {
            abs($0.minX - target.minX) < 1 && abs($0.minY - target.minY) < 1
                && abs($0.width - target.width) < 1 && abs($0.height - target.height) < 1
        }
        guard !isBarMember else { return window.minY }
        let topBars = bars.filter {
            !$0.isEmpty && $0.midY < window.midY
                && $0.minX < target.maxX && target.minX < $0.maxX
        }
        return max(window.minY, topBars.map(\.maxY).max() ?? window.minY)
    }

    /// The top edge of the bottom chrome over a target's column: a tab bar
    /// in the window's bottom half, the Activity bar and a docked keyboard,
    /// whichever reaches highest. XCTest reports a row that scrolled under
    /// them as hittable, but a tap or a drag there reaches the chrome. At
    /// accessibility text sizes XCTest reports the bar taller than it draws,
    /// which only shortens the viewport. A control that belongs to the
    /// chrome has none over it, so it gets the window's bottom edge.
    /// - Returns: Nil when the snapshot fails or finds no bottom chrome over
    ///   the column: callers then keep a fixed margin from the window's
    ///   bottom edge, as their last fallback.
    func bottomChromeTop(over target: CGRect, in app: XCUIApplication) -> CGFloat? {
        // One snapshot instead of a query per kind of chrome.
        guard let root = try? app.snapshot() else { return nil }
        // In a resized iPad window a snapshot gives the window's own frames,
        // at the screen's origin, where queries give the screen's: the
        // target goes into the snapshot's space and the answer comes back.
        let snapshotWindow = root.children.first { $0.elementType == .window }?.frame ?? root.frame
        let window = windowFrame(in: app)
        guard !window.isNull, !snapshotWindow.isNull else { return bottomChromeTop(over: target, in: root) }
        let dx = window.minX - snapshotWindow.minX, dy = window.minY - snapshotWindow.minY
        return bottomChromeTop(over: target.offsetBy(dx: -dx, dy: -dy), in: root).map { $0 + dy }
    }

    /// `bottomChromeTop(over:in:)` from a snapshot of the application the
    /// caller already holds.
    func bottomChromeTop(over target: CGRect, in root: XCUIElementSnapshot) -> CGFloat? {
        let window = root.children.first { $0.elementType == .window }?.frame ?? root.frame
        var chrome = [CGRect]()
        var chromeMembers = [CGRect]()
        var pending = [(node: XCUIElementSnapshot, inChrome: Bool)]()
        pending.append((root, false))
        while let (node, inChrome) = pending.popLast() {
            let isChrome = node.elementType == .tabBar || node.elementType == .keyboard
                || Self.bottomBarIdentifiers.contains(node.identifier)
            if isChrome { chrome.append(node.frame) }
            if inChrome || isChrome { chromeMembers.append(node.frame) }
            pending.append(contentsOf: node.children.map { (node: $0, inChrome: inChrome || isChrome) })
        }
        let isChromeMember = chromeMembers.contains {
            abs($0.minX - target.minX) < 1 && abs($0.minY - target.minY) < 1
                && abs($0.width - target.width) < 1 && abs($0.height - target.height) < 1
        }
        guard !isChromeMember else { return window.maxY }
        // A tab bar counts only at the bottom: iPad floats its tab bar at
        // the top, and a rail beside the content, such as the Duo's, runs
        // the window's height.
        let bottomChrome = chrome.filter {
            !$0.isEmpty && $0.intersects(window) && $0.midY > window.midY
                && $0.minX < target.maxX && target.minX < $0.maxX
        }
        return bottomChrome.map(\.minY).min()
    }

    /// The bottom bars journeys measure by identifier: the Activity bar.
    private static let bottomBarIdentifiers: Set<String> = [SurroundUITestContract.AccessibilityID.activityBar]

    // MARK: Activity on root screens

    /// What leads Activity on a root screen, where a person taps it: the
    /// Activity bar's lead, or the Now section's row for `nowRow` on an iPad
    /// with its sidebar shown, where no floating bar shows. `nowRow` is an
    /// item's id, such as `game-26268404`, or `waiting` for "N waiting".
    /// Waits for whichever can be tapped.
    func activityLead(nowRow: String, in app: XCUIApplication,
                      file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let id = SurroundUITestContract.AccessibilityID.self
        let lead = app.buttons.matching(identifier: id.activityBarLead).firstMatch
        let row = app.descendants(matching: .any).matching(identifier: id.activityNowRow(nowRow)).firstMatch
        var shown: XCUIElement?
        let found = pollUntil(timeout: 10) {
            shown = [lead, row].first { $0.exists && $0.isHittable }
            return shown != nil
        }
        XCTAssertTrue(found, "Expected the Activity bar's lead, or the Now section's \(nowRow) row",
                      file: file, line: line)
        return shown ?? lead
    }

    /// The count an Activity element's label starts with, as in "3 waiting
    /// for you: …" or "2 more waiting for you: …". Nil while the element
    /// isn't there, or its label has none.
    func activityCount(of element: XCUIElement) -> Int? {
        listedSnapshot(of: element).flatMap { Self.leadingCount($0.label) }
    }

    /// What +N counts on a root screen: the Activity bar's +N, or the Now
    /// section's All activity, whose value says it, on an iPad with its
    /// sidebar shown. Nil while neither shows a count.
    func activityPlusN(in app: XCUIApplication) -> Int? {
        let id = SurroundUITestContract.AccessibilityID.self
        let all = app.descendants(matching: .any).matching(identifier: id.activityNowAll).firstMatch
        if all.exists, all.isHittable, let value = (try? all.snapshot())?.value as? String {
            return Self.leadingCount(value)
        }
        return activityCount(of: app.buttons.matching(identifier: id.activityBarMore).firstMatch)
    }

    private static func leadingCount(_ text: String) -> Int? {
        Int(text.prefix { $0.isNumber })
    }

    #if DEBUG
    /// What the Activity bar's host applied, as its hidden Debug element
    /// says it: the kind, the lead's item id, the host and the form, such as
    /// "live game-26268404 uiKitAccessory expanded". Nil while the window
    /// draws no bar, as in a game, where UIKit's accessory holds none.
    func activityBarAppliedState(in app: XCUIApplication) -> String? {
        let state = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.activityBarState).firstMatch
        return listedSnapshot(of: state)?.value as? String
    }
    #endif

    /// The window's connection status, in the words a root screen says it.
    enum RootStatusWords: Equatable {
        case connecting, reconnecting, unreachable, connected

        /// The line's text, or a status element's VoiceOver label, which
        /// says "Reconnecting to OGS" where the line says "Reconnecting…".
        init?(_ text: String) {
            switch text {
            case "Connecting…": self = .connecting
            case "Reconnecting…", "Reconnecting to OGS": self = .reconnecting
            case "Can’t reach OGS": self = .unreachable
            case "Connected": self = .connected
            default: return nil
            }
        }
    }

    /// Where a root screen says the window's connection status on this host.
    enum RootStatusCarrier: Equatable {
        /// iPhones and the Duo from iOS 26: the line under the root's title,
        /// with the bar's Can’t reach OGS and its Retry.
        case titleLine
        /// The custom bar before iOS 26 and the iPad's floating bar, which
        /// say every status kind, and a game's lead, which says it as its
        /// second line.
        case floatingBar
        /// The Now section's first row: an iPad with its sidebar shown, and
        /// the Mac.
        case nowRow
    }

    /// The app's Activity hosts compiled in, as `ActivityHostSDK.hasHostAPIs`
    /// says: built with the iOS 26.2 SDK or later, which this runner shares
    /// with the app. Without them every window acts as on iOS 18.
    var appHasActivityHosts: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 7.2.5)
        return true
        #else
        return false
        #endif
    }

    /// Where this window says its status on a root screen now: on an iPad
    /// it follows the sidebar.
    func rootStatusCarrier(in app: XCUIApplication) -> RootStatusCarrier {
        #if targetEnvironment(macCatalyst)
        return .nowRow
        #else
        if UIDevice.current.userInterfaceIdiom == .pad {
            return iPadSidebarIsShown(in: app) ? .nowRow : .floatingBar
        }
        if #available(iOS 26.0, *), appHasActivityHosts { return .titleLine }
        return .floatingBar
        #endif
    }

    /// What a root screen's status carriers say, from one snapshot.
    struct RootStatusReading: Equatable {
        /// The line under a root's title, which is the navigation bar's
        /// static text with the window's words.
        var line: RootStatusWords?
        /// `root.connectionStatus`: the bar's status kind or the Now
        /// section's status row.
        var element: RootStatusWords?
        /// `root.connectionStatus.retry` is listed.
        var offersRetry = false

        /// What the window says, wherever it says it.
        var words: RootStatusWords? { element ?? line }
    }

    func rootStatusReading(in app: XCUIApplication) -> RootStatusReading {
        let id = SurroundUITestContract.AccessibilityID.self
        var reading = RootStatusReading()
        guard let root = try? app.snapshot() else { return reading }
        var pending = [(node: XCUIElementSnapshot, inBar: Bool)]()
        pending.append((root, false))
        while let (node, inBar) = pending.popLast() {
            let isBar = node.elementType == .navigationBar
            if inBar, node.elementType == .staticText, reading.line == nil {
                reading.line = RootStatusWords(node.label)
            }
            if node.identifier == id.rootConnectionStatus, reading.element == nil {
                reading.element = RootStatusWords(node.label)
            }
            if node.identifier == id.rootConnectionStatusRetry { reading.offersRetry = true }
            pending.append(contentsOf: node.children.map { (node: $0, inBar: inBar || isBar) })
        }
        return reading
    }

    #if !targetEnvironment(macCatalyst)
    /// Whether an iPad's sidebar shows: its Settings row, which no top tab
    /// bar holds, can be tapped.
    func iPadSidebarIsShown(in app: XCUIApplication) -> Bool {
        let settings = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.navigationSettings).firstMatch
        return settings.exists && settings.isHittable
    }

    /// Shows or hides an iPad's sidebar with its toggle, as a person does,
    /// so a journey sees the Now section (shown) or the floating bar
    /// (hidden). UIKit shows it at launch in a full-size landscape window
    /// and hides it in portrait.
    func showIPadSidebar(_ shown: Bool, in app: XCUIApplication,
                         file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<2 where iPadSidebarIsShown(in: app) != shown {
            guard let toggle = settledSidebarToggle(in: app) else { break }
            activate(toggle)
            if pollUntil(timeout: 5, condition: { iPadSidebarIsShown(in: app) == shown }) { break }
        }
        XCTAssertEqual(iPadSidebarIsShown(in: app), shown,
                       "Expected the iPad's sidebar \(shown ? "shown" : "hidden")", file: file, line: line)
    }

    /// The sidebar's toggle once a push or a pop has finished. Just after
    /// one, no toggle is hittable yet, or two are listed, the leaving
    /// screen's and the arriving one's, and a toggle taken by its index goes
    /// stale when the first leaves: a tap on it then fails (iPadOS 18.6 and
    /// 27.2, November 2026). So the toggle is taken when as many are listed
    /// on three looks in a row, which outlasts the transition.
    private func settledSidebarToggle(in app: XCUIApplication) -> XCUIElement? {
        var counts = [Int]()
        var toggle: XCUIElement?
        _ = pollUntil(timeout: 5) {
            let listed = sidebarToggles(in: app).allElementsBoundByIndex
            counts.append(listed.count)
            guard counts.suffix(3).count == 3, Set(counts.suffix(3)).count == 1 else { return false }
            toggle = listed.first { $0.isHittable }
            return toggle != nil
        }
        return toggle
    }

    /// Turns the device and waits until the window has turned and settled.
    func turnWindow(to orientation: UIDeviceOrientation, in app: XCUIApplication,
                    file: StaticString = #filePath, line: UInt = #line) {
        XCUIDevice.shared.orientation = orientation
        var previous: CGRect?
        XCTAssertTrue(pollUntil(timeout: 10) {
            let window = windowFrame(in: app)
            defer { previous = window }
            return (window.width > window.height) == orientation.isLandscape && window == previous
        }, "Expected the window to turn and settle: \(windowFrame(in: app))", file: file, line: line)
    }

    /// The scene as the app reports it, launched with
    /// `sceneActivationLaunchArgument`: which session it is, whether it is
    /// active, and how often it went to the background.
    func sceneProbe(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "test.sceneActivation").firstMatch
    }

    func sceneProbeValue(_ probe: XCUIElement) throws -> [String: Any] {
        let json = Data((probe.value as? String ?? "").utf8)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any],
                             "The scene probe must report JSON.")
    }

    struct OriginalScene {
        let id: String
        let openSessions: [String]
    }

    /// Read this on Home before presenting a demo or editing a variation.
    /// The same iPad can run with or without multiple windows.
    func sessionToPreserve(in app: XCUIApplication) throws -> OriginalScene? {
        let scene = try sceneProbeValue(element("test.sceneActivation", in: app))
        guard try XCTUnwrap(scene["supportsMultipleScenes"] as? Bool) else { return nil }
        return OriginalScene(id: try XCTUnwrap(scene["sessionID"] as? String),
                             openSessions: try XCTUnwrap(scene["sessionIDs"] as? [String]))
    }

    /// The probe can appear before it publishes its first snapshot.
    /// A missed sample during polling should leave time for another.
    private func sceneSample(_ probe: XCUIElement) -> [String: Any]? {
        guard let text = listedSnapshot(of: probe)?.value as? String else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private func newActiveSession(beside source: OriginalScene,
                                  in app: XCUIApplication) -> (id: String, probe: XCUIElement)? {
        let probes = app.descendants(matching: .any).matching(identifier: "test.sceneActivation")
        for probe in probes.allElementsBoundByIndex {
            guard let scene = sceneSample(probe), scene["isActive"] as? Bool == true,
                  let id = scene["sessionID"] as? String, id != source.id,
                  !source.openSessions.contains(id),
                  (scene["sessionIDs"] as? [String])?.contains(source.id) == true else { continue }
            return (id, probe)
        }
        return nil
    }

    /// The same open sessions list can appear in several windows. Match only the window's own ID.
    func sceneProbe(for session: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND value CONTAINS %@", "test.sceneActivation",
            "\"sessionID\":\"\(session)\""
        )).firstMatch
    }

    /// Attaching the scene can take longer than loading the game,
    /// especially on hosted iPadOS 18. Check each step separately.
    @discardableResult
    func waitForNewScene(beside source: OriginalScene, in app: XCUIApplication, focusGameWindow: Bool = false,
                         file: StaticString = #filePath, line: UInt = #line) throws -> String {
        var active: (id: String, probe: XCUIElement)?
        _ = pollUntil(timeout: 30) {
            active = newActiveSession(beside: source, in: app)
            return active != nil
        }
        let (session, probe) = try XCTUnwrap(active, "The new window becomes active", file: file, line: line)
        // With continueAfterFailure off the test can stop before Command-W.
        // Retire only this new scene, before the registered app termination.
        addTeardownBlock { [weak self] in
            guard let self, (self.testRun?.totalFailureCount ?? 0) > 0, app.state == .runningForeground,
                  let remaining = self.newActiveSession(beside: source, in: app),
                  remaining.id == session else { return }
            if focusGameWindow && remaining.probe.isHittable { remaining.probe.tap() }
            app.typeKey("w", modifierFlags: [.command])
            _ = self.pollUntil(timeout: 10) { !self.sceneProbe(for: session, in: app).exists }
        }
        // A dedicated game needs keyboard focus for the first arrow.
        // A linked game on a Home stack has Back in the same corner.
        if focusGameWindow {
            tap(probe, description: "Focus the new window", in: app, file: file, line: line)
        }
        return session
    }

    /// A single window clears the presentation before pushing the game. On
    /// iPad a link can open beside a demo or study. Both windows can expose
    /// the same controls, so exercise the one that received the link.
    func checkLinkedGame(_ game: Int, over presentation: XCUIElement, preserving source: OriginalScene?,
                         in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line,
                         check: (XCUIElement) -> Void) throws {
        let destination = try source.map { try waitForNewScene(beside: $0, in: app, file: file, line: line) }
        let detail = SurroundUITestContract.AccessibilityID.gameDetail(game)
        let receiver = app.windows.containing(.any, identifier: detail).firstMatch
        XCTAssertTrue(receiver.exists(within: 10), "The linked game opens", file: file, line: line)
        if let source {
            let probe = receiver.descendants(matching: .any).matching(identifier: "test.sceneActivation").firstMatch
            XCTAssertTrue(probe.exists(within: 5), file: file, line: line)
            let scene = try sceneProbeValue(probe)
            XCTAssertEqual(try XCTUnwrap(scene["sessionID"] as? String), destination, file: file, line: line)
            XCTAssertTrue(try XCTUnwrap(scene["sessionIDs"] as? [String]).contains(source.id), file: file, line: line)
        } else {
            XCTAssertTrue(pollUntil(timeout: 10) { !presentation.exists },
                          "The link clears the presentation", file: file, line: line)
        }
        check(receiver)
        guard source != nil else { return }
        // Leave the original window for the next launch. Otherwise iPadOS
        // 18 can reopen the two scenes side by side in the next test.
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 10) { !receiver.exists && presentation.exists },
                      "The original work remains after closing the linked game", file: file, line: line)
        keepScreenshot("Original window after closing the linked game", in: app)
    }

    /// Sends the app to the Home Screen and back after `seconds`, proven by
    /// its own scene probe: one more background entry and an active scene
    /// again. On iOS 18, RunningBoard can keep reporting the app as
    /// foreground after the Home Screen is up, so XCUIApplication.state only
    /// paces the soft waits, and a stall there skips the test.
    @discardableResult
    func returnThroughHomeScreen(_ app: XCUIApplication, probe: XCUIElement, step: String,
                                 after seconds: TimeInterval = 0) throws -> [String: Any] {
        let entries = try XCTUnwrap(sceneProbeValue(probe)["backgroundEntries"] as? Int,
                                    "The scene probe must count background entries.")
        XCUIDevice.shared.press(.home)
        var observedBackground = app.wait(for: .runningBackground, timeout: 4)
        if !observedBackground {
            keepScreenshot("\(step): Home pressed, XCUIApplication.state \(app.state.rawValue)", in: app)
            // Some Duo runtimes do not deliver the injected Home button.
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
            observedBackground = app.wait(for: .runningBackground, timeout: 6)
        }
        Thread.sleep(forTimeInterval: seconds)
        app.activate()
        var returned = [String: Any]()
        let reactivated = pollUntil(timeout: 20) {
            guard let value = sceneSample(probe) else { return false }
            returned = value
            return value["backgroundEntries"] as? Int == entries + 1 && value["isActive"] as? Bool == true
        }
        if !reactivated, !observedBackground, returned["backgroundEntries"] as? Int == entries + 1 {
            if #unavailable(iOS 26) {
                keepScreenshot("\(step): no reactivation after an unobserved background", in: app)
                throw XCTSkip("\(step): the scene entered the background, but XCTest never saw the app leave the"
                    + " foreground and it did not become active again. This is the iOS 18 RunningBoard stall,"
                    + " not a scene defect. Last probe: \(returned).")
            }
        }
        XCTAssertTrue(reactivated, "\(step): the scene must enter the background once and become active again."
            + " XCUIApplication.state \(app.state.rawValue), background observed: \(observedBackground),"
            + " last probe: \(returned).")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10),
                      "\(step): XCUIApplication.state \(app.state.rawValue) after the scene became active.")
        return returned
    }
    #endif

    /// The iPhone Duo: it lists its outer and its inner screen in every
    /// pose, where an iPhone 18 Pro, in the same iOS 27 container, lists
    /// one. Device Hub sets its pose and rotation, and `XCUIDevice`'s
    /// orientation turns neither it nor the app's window. The Mac is never
    /// one, so a journey that also runs there can ask.
    var isDuo: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        UIDevice.current.userInterfaceIdiom == .phone && XCUIScreen.screens.count > 1
        #endif
    }

    /// The Duo's open screen, wide or tall (951 × 669 or 669 × 951 pt), is a
    /// phone at regular width: Settings is in its sidebar, and Home has no
    /// avatar menu. Device Hub sets the pose, so the window tells, once Home
    /// shows.
    func skipOnTheDuosOpenScreen(
        _ app: XCUIApplication,
        _ reason: String = "Settings opens from the sidebar on the Duo's open screen, which has no avatar menu."
    ) throws {
        #if !targetEnvironment(macCatalyst)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        let window = windowFrame(in: app)
        try XCTSkipIf(isDuo && min(window.width, window.height) >= 600, reason)
        #endif
    }

    #if targetEnvironment(macCatalyst)
    // MARK: The Mac's journeys

    /// A launch whose window content has `size`, at Home or `screen`.
    func launchMac(_ arguments: [String], size: CGSize,
                   screen: String? = SurroundUITestContract.AccessibilityID.screenHome,
                   language: String? = nil, requireLaunchSize: Bool = false,
                   file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        let app = launchApp(additionalLaunchArguments: arguments + [
            SurroundUITestContract.catalystWindowSizeLaunchArgument, "\(Int(size.width))x\(Int(size.height))",
        ], language: language)
        // Catalyst can restore the last window's frame after accepting the
        // fixture size. Use the same corner drag and size check as a live
        // resize, only for a single window with a known, explicit target.
        let ready = pollUntil(timeout: 15) { self.contentSize(in: app, isAbout: size) }
        if !ready, !requireLaunchSize, let current = contentSize(in: app),
           !arguments.contains(SurroundUITestContract.catalystDefaultWindowSizeLaunchArgument),
           app.windows.matching(identifier: "SceneWindow").count == 1 {
            let growLeft = size.width > current.width && mainWindow(app).frame.maxX > size.width + 8
            resizeMacWindow(toContent: size, in: app, fromLeft: growLeft, file: file, line: line)
        } else {
            XCTAssertTrue(ready, "The window's content is \(size): \(String(describing: contentSize(in: app)))",
                          file: file, line: line)
        }
        if let screen { element(screen, in: app, file: file, line: line) }
        return app
    }

    /// The window's content size, as the app's window geometry element says
    /// it ("900x600|…").
    func contentSize(in app: XCUIApplication) -> CGSize? {
        let probe = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.catalystWindowGeometry).firstMatch
        guard probe.exists, let value = probe.value as? String else { return nil }
        let size = value.split(separator: "|").first?.split(separator: "x").compactMap { Double($0) } ?? []
        return size.count == 2 ? CGSize(width: size[0], height: size[1]) : nil
    }

    /// Drag a bottom corner to resize the window. Grow toward the left
    /// when the restored window is already near the display's right edge.
    func resizeMacWindow(toContent size: CGSize, in app: XCUIApplication,
                         fromLeft: Bool = false,
                         file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<4 {
            guard let current = contentSize(in: app), !contentSize(in: app, isAbout: size) else { break }
            let delta = CGVector(dx: (size.width - current.width) * (fromLeft ? -1 : 1),
                                 dy: size.height - current.height)
            let corner = mainWindow(app).coordinate(withNormalizedOffset: CGVector(dx: fromLeft ? 0 : 1, dy: 1))
                .withOffset(CGVector(dx: fromLeft ? 2 : -2, dy: -2))
            // A quick release can leave the last few points unapplied.
            // Keep the mouse down at the target until the window catches up.
            corner.click(forDuration: 0.6, thenDragTo: corner.withOffset(delta),
                         withVelocity: .slow, thenHoldForDuration: 0.2)
            _ = pollUntil(timeout: 3) { self.contentSize(in: app, isAbout: size) }
        }
        XCTAssertTrue(contentSize(in: app, isAbout: size),
                      "A live resize brings the window's content to \(size): \(String(describing: contentSize(in: app)))",
                      file: file, line: line)
    }

    /// The window's content is `size` to within 6 points either way: a live
    /// resize stops a few points short, as it gave 1198 × 759 and 1196 × 758
    /// for 1200 × 760, and a corrective drag that small doesn't take.
    func contentSize(in app: XCUIApplication, isAbout size: CGSize) -> Bool {
        guard let measured = contentSize(in: app) else { return false }
        return abs(measured.width - size.width) <= 6 && abs(measured.height - size.height) <= 6
    }

    /// Native toolbar items can keep the label alone. Restrict the lookup
    /// to this window's toolbar so a Home card or a menu item cannot match.
    func macHomeControl(_ title: String, identifier: String, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let item = macToolbarItem(title, identifier: identifier, in: mainWindow(app))
        if !item.exists(within: 5) {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Home – missing \(title)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            XCTFail("Expected \(title) in the Home toolbar.", file: file, line: line)
        }
        return item
    }

    @discardableResult
    func openMacSettings(in app: XCUIApplication) -> XCUIElement {
        app.typeKey(",", modifierFlags: [.command])
        element(SurroundUITestContract.AccessibilityID.screenSettings, in: app)
        let window = app.windows.matching(NSPredicate(format: "title == %@", "Settings")).firstMatch
        XCTAssertTrue(window.exists(within: 10), "Settings opens in a titled window.")
        return window
    }

    func selectMacSettingsTab(_ title: String, in app: XCUIApplication) {
        let tab = app.buttons["settings.mac.tab.\(title.lowercased())"].firstMatch
        if !tab.exists(within: 5) {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Settings – missing \(title) tab"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        click(tab, name: title)
        element("settings.mac.\(title.lowercased())", in: app)
    }

    /// The app's own window, not a popover's: the scene's, or the largest.
    func mainWindow(_ app: XCUIApplication) -> XCUIElement {
        let scene = app.windows.matching(identifier: "SceneWindow").firstMatch
        if scene.exists { return scene }
        let windows = app.windows.allElementsBoundByIndex.filter(\.exists)
        return windows.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            ?? app.windows.firstMatch
    }

    /// For a visible element, use the same point for clicks and hovers.
    /// Acting on the element directly can make XCTest try to scroll an
    /// already visible row via a container with no accessibility hit point.
    func center(of element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    func click(_ element: XCUIElement, name: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.exists(within: 10), "Expected \(name)", file: file, line: line)
        center(of: element).click()
    }

    /// The toolbar's Back: by its identifier, or by its label, never the
    /// in-game control.
    func goBack(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let backs = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR (identifier != %@ AND (label == %@ OR (label == %@ AND elementType == %lu)) AND elementType IN %@)",
            "BackButton", SurroundUITestContract.AccessibilityID.gameActiveGamesButton, "Back", "Home",
            XCUIElement.ElementType.toolbarButton.rawValue,
            [XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.toolbarButton.rawValue]
        ))
        var back: XCUIElement?
        let found = pollUntil(timeout: 10) {
            back = backs.allElementsBoundByIndex.first { !(self.listedSnapshot(of: $0)?.frame.isEmpty ?? true) }
            return back != nil
        }
        if !found {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Accessibility hierarchy – no Back"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertTrue(found, "Expected the game's Back", file: file, line: line)
        if let back { click(back, name: "Back", file: file, line: line) }
    }

    /// Selects a root from the sidebar by its identifier, with a click at its
    /// centre: XCTest calls the Mac's sidebar entries unhittable.
    func selectSidebarEntry(_ identifier: String, in app: XCUIApplication,
                            file: StaticString = #filePath, line: UInt = #line) {
        click(app.descendants(matching: .any).matching(identifier: identifier).firstMatch, name: identifier,
              file: file, line: line)
    }

    /// The main window, and any window beside it, such as a popover's: on
    /// the Mac a screen's screenshot takes in everything else on it.
    func keepWindowScreenshots(_ name: String, in app: XCUIApplication) {
        let main = mainWindow(app)
        guard main.exists else { return }
        let attachment = XCTAttachment(screenshot: main.screenshot(), quality: .original)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        for (index, other) in app.windows.allElementsBoundByIndex.enumerated()
        where other.exists && other.frame != main.frame && !other.frame.isEmpty {
            let extra = XCTAttachment(screenshot: other.screenshot(), quality: .original)
            extra.name = "\(name) (window \(index))"
            extra.lifetime = .keepAlways
            add(extra)
        }
    }
    #endif

    /// Where a search of Home's list drags for a row that isn't in the tree
    /// yet: where the search expects it, above or below, and after three
    /// drags that found nothing, the other way. Once a bar shortens Home's
    /// viewport, a row can sit just past the edge the search left behind.
    struct HomeRowSearch {
        private(set) var liesAbove: Bool
        private var missingDrags = 0

        init(liesAbove: Bool) {
            self.liesAbove = liesAbove
        }

        /// Counts one more drag for the missing row.
        /// - Returns: Whether that drag looks above.
        mutating func dragForMissingRow() -> Bool {
            missingDrags += 1
            if missingDrags == 4 { liesAbove.toggle() }
            return liesAbove
        }
    }

    @discardableResult
    func elementAfterScrolling(
        _ identifier: String,
        in app: XCUIApplication,
        matching elementType: XCUIElement.ElementType = .any,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let candidate = app.descendants(matching: elementType)
            .matching(identifier: identifier)
            .firstMatch
        for _ in 0..<8 where !candidate.exists {
            let quickMatchScroll = app.scrollViews[
                SurroundUITestContract.AccessibilityID.quickMatchScroll
            ]
            if identifier.hasPrefix("quickMatch.") && quickMatchScroll.exists {
                quickMatchScroll.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        return element(
            identifier,
            in: app,
            matching: elementType,
            file: file,
            line: line
        )
    }

    /// Reveals a control in one scroll viewport without moving an adjacent pane.
    func elementAfterScrolling(
        _ identifier: String,
        in app: XCUIApplication,
        within scrollView: XCUIElement,
        matching elementType: XCUIElement.ElementType = .any,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let candidate = scrollView.descendants(matching: elementType)
            .matching(identifier: identifier).firstMatch
        for _ in 0..<8 {
            if candidate.exists && candidate.isHittable { return candidate }
            if candidate.exists && candidate.frame.maxY < scrollView.frame.minY {
                scrollView.swipeDown()
            } else {
                scrollView.swipeUp()
            }
        }
        XCTAssertTrue(candidate.exists(within: 10),
                      "Expected \(identifier) inside its scroll viewport", file: file, line: line)
        XCTAssertTrue(waitUntilHittable(candidate, timeout: stateSettleTimeout),
                      "Expected \(identifier) to be usable after bounded scrolling", file: file, line: line)
        return candidate
    }

    /// Resizes the real iPad window with its native grabber, as the
    /// narrow-window artboard audit does: never an injected viewport.
    func resizeWindow(to size: CGSize, in app: XCUIApplication) -> CGRect {
        let window = app.windows.firstMatch
        let grabber = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
            .withOffset(CGVector(dx: -3, dy: -3))
        grabber.press(forDuration: 0.8, thenDragTo: window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: size.width, dy: size.height)))
        Thread.sleep(forTimeInterval: 1.5)
        // Floating windows resize about their center: halve each correction.
        func delta(_ difference: CGFloat) -> CGFloat {
            abs(difference) > 1 ? difference / 2 + (difference > 0 ? 8 : -8) : 0
        }
        for _ in 0..<6 {
            let current = window.frame
            guard abs(current.width - size.width) > 1 || abs(current.height - size.height) > 1 else { break }
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -3, dy: -3))
            corner.press(forDuration: 0.8, thenDragTo: corner.withOffset(
                CGVector(dx: delta(size.width - current.width), dy: delta(size.height - current.height))))
            Thread.sleep(forTimeInterval: 0.8)
        }
        return window.frame
    }

    /// What the iPad journey's teardown gives back: the app as it was last
    /// launched, and whether its window is resized. Teardown blocks are
    /// sendable, so the journey hands them this box rather than variables it
    /// changes after adding the block.
    final class WindowToGiveBack: @unchecked Sendable {
        var app: XCUIApplication
        var isResized = false

        init(_ app: XCUIApplication) { self.app = app }
    }

    /// A failed journey may have stopped the app while it was narrow.
    /// Leave completed iterations alone, including apps they already quit.
    func growWindowBackIfNeeded(_ window: WindowToGiveBack, to full: CGRect) {
        guard window.isResized else { return }
        if window.app.state != .runningForeground { window.app.launch() }
        growWindowBack(to: full, in: window.app)
        window.isResized = false
    }

    /// Gives a window that a journey resized its full size back, with the
    /// window's grabber, then fills it. iPadOS keeps the size a window was
    /// last resized to and gives it back on a later turn to portrait, even
    /// after a double tap filled the window: only a resize to the full size
    /// replaces it. So a window that is full already, after a fill, is
    /// narrowed first.
    /// - Parameter full: The window's full frame, in the orientation it was
    ///   resized in.
    func growWindowBack(to full: CGRect, in app: XCUIApplication) {
        guard !full.isNull, !full.isEmpty else { return restoreFullSizeWindow(in: app) }
        if windowFrame(in: app).width >= full.width - 1 {
            _ = resizeWindow(to: CGSize(width: (full.width * 0.6).rounded(), height: full.height), in: app)
        }
        _ = resizeWindow(to: full.size, in: app)
        restoreFullSizeWindow(in: app)
    }

    /// The app's window where the screen has it, the space every element's
    /// frame is in. In a resized iPad window the application's frame keeps
    /// the window's size at the screen's origin, so checks that something is
    /// on screen measure this.
    func windowFrame(in app: XCUIApplication) -> CGRect {
        let window = app.windows.firstMatch
        let frame = window.exists ? window.frame : .null
        return frame.isNull || frame.isEmpty ? app.frame : frame
    }

    /// Restore a floating iPad window with a double tap on its top edge.
    func restoreFullSizeWindow(in app: XCUIApplication) {
        let window = app.windows.firstMatch
        func isFull() -> Bool {
            let frame = window.frame
            return frame.minX <= 4 && frame.minY <= 40 && min(frame.width, frame.height) >= 700
        }
        if window.exists && isFull() { return }
        // At launch the first window may still be appearing. Wait for a
        // stable frame before aiming at its edge. A floating window can
        // be taller than wide even when the iPad is in landscape.
        var previous: CGRect?
        guard pollUntil(timeout: 10, condition: {
            guard window.exists else { return false }
            let frame = window.frame
            defer { previous = frame }
            return !frame.isEmpty && frame == previous
        }) else {
            return XCTFail("Expected a stable iPad window before restoring its size")
        }
        for x in [0.75, 0.25] where !isFull() {
            window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0))
                .withOffset(CGVector(dx: 0, dy: 6)).doubleTap()
            _ = pollUntil(timeout: 5) { isFull() }
        }
        // iPadOS 27 ignores the double tap in a small window: open the
        // window's controls at its top left, then take the green full-screen
        // one beside them.
        if !isFull() {
            let origin = window.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: 42, dy: 31)).tap()
            Thread.sleep(forTimeInterval: 1)
            origin.withOffset(CGVector(dx: 92, dy: 31)).tap()
            _ = pollUntil(timeout: 5) { isFull() }
        }
        XCTAssertTrue(isFull(), "Expected the full-size iPad window; got \(window.frame)")
    }

    /// Opens Game Detail's in-game control's popover as a person does: a
    /// touch and hold on the bar's custom item, a click on the Mac's native
    /// item, or the item in the bar's More menu. On the Duo's rail the
    /// native item takes no hold, and the hold's release acts as its tap. A
    /// missed hold is retried once and recorded unless the journey checks
    /// that the first hold works. One that switched games is no missed hold:
    /// it fails the journey.
    @discardableResult
    func openGameControlPopover(in app: XCUIApplication, window: XCUIElement? = nil,
                                popover expectedPopover: XCUIElement? = nil,
                                retryMissedHold: Bool = true,
                                file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let id = SurroundUITestContract.AccessibilityID.self
        let popover = expectedPopover ?? app.descendants(matching: .any)
            .matching(identifier: id.gameActiveGamesPopover).firstMatch
        let root = window ?? app
        let control = root.buttons.matching(identifier: id.gameActiveGamesButton).firstMatch
        let overflow = root.buttons.matching(NSPredicate(
            format: "identifier IN %@ OR label == %@",
            ["OverflowBarButtonItem", "BottomOverflowBarButtonItem", "More"], "More"
        )).firstMatch
        // One read decides which it is. About half a second after the control
        // first shows in a game that was just pushed, the bar is without its
        // items for a tenth of a second (iPhone, iOS 27.0), and a second
        // read that fell there sent this to an overflow that isn't there.
        var controlIsThere = false
        XCTAssertTrue(pollUntil(timeout: 10) {
            controlIsThere = control.exists
            return controlIsThere || overflow.isHittable
        }, "Expected the in-game control or its toolbar overflow", file: file, line: line)
        if controlIsThere {
            #if targetEnvironment(macCatalyst)
            control.click()
            #else
            XCTAssertTrue(pollUntil(timeout: 10) {
                control.exists && !control.frame.isEmpty && (window?.frame ?? windowFrame(in: app)).contains(control.frame)
            }, "Expected the in-game control on screen", file: file, line: line)
            let game = root.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", id.gameDetailPrefix)).firstMatch
            let shown = retryMissedHold ? game.identifier : ""
            holdGameControl(control)
            if retryMissedHold {
                // A successful lookup already confirms the hold. A fresh
                // accessibility query can time out on the same open picker.
                if popover.exists(within: 5) { return popover }
                XCTAssertEqual(game.identifier, shown, "A hold never switches games", file: file, line: line)
                let retry = XCTAttachment(string: "The first hold opened no popover; held again.\n"
                                          + control.debugDescription)
                retry.name = "Game control hold retried"
                retry.lifetime = .keepAlways
                add(retry)
                holdGameControl(control)
            }
            #endif
        } else {
            tap(overflow, description: "the game toolbar's overflow", in: app, file: file, line: line)
            let item = app.descendants(matching: .any).matching(NSPredicate(
                format: "(elementType == %lu OR elementType == %lu) AND (identifier == %@ OR (identifier == '' AND "
                    + "(label BEGINSWITH %@ OR label BEGINSWITH %@ OR label CONTAINS %@)))",
                XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.menuItem.rawValue,
                id.gameActiveGamesButton, "Active games", "Activity", "your move"
            )).firstMatch
            XCTAssertTrue(item.exists(within: 10), "Expected the control in the overflow menu",
                          file: file, line: line)
            tap(item, description: "the control in the overflow menu", in: app, file: file, line: line)
        }
        XCTAssertTrue(popover.exists(within: 10),
                      "The control's popover must open within ten seconds", file: file, line: line)
        return popover
    }

    /// A one-second press on the control's centre. iOS 27 can leave the
    /// hidden tab bar's accessibility frame over a bottom-bar item, so the
    /// press goes to the item's freshly resolved frame instead of waiting
    /// for it to be hittable.
    func holdGameControl(_ control: XCUIElement) {
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.0)
    }

    /// Closes a popover the way a person does: with a tap outside it.
    func dismissPopover(in app: XCUIApplication, inWindowContaining identifier: String? = nil,
                        file: StaticString = #filePath, line: UInt = #line) {
        let host = identifier.map { app.windows.containing(.any, identifier: $0).firstMatch }
        let root = host ?? app
        let popover = root.popovers.firstMatch
        guard popover.exists else { return }
        let dismissRegion = root.otherElements["PopoverDismissRegion"].firstMatch
        if dismissRegion.exists && dismissRegion.isHittable {
            dismissRegion.tap()
        } else {
            // The window corner farthest from the popover. At the bottom, a
            // tap on the bottom chrome would reach it, so the tap goes above
            // the chrome over that corner, or 80 pt up where none is measured.
            let target = host ?? app.windows.firstMatch
            let window = target.frame
            let frame = popover.frame
            let x = frame.midX < window.midX ? window.maxX - 24 : window.minX + 24
            let corner = CGRect(x: x - 1, y: window.midY, width: 2, height: window.height / 2)
            let y = frame.midY < window.midY
                ? (bottomChromeTop(over: corner, in: app).map { max(window.midY, $0 - 24) } ?? window.maxY - 80)
                : window.minY + 80
            target.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x - window.minX, dy: y - window.minY)).tap()
        }
        XCTAssertTrue(pollUntil(timeout: 5) { !popover.exists },
                      "A tap outside closes the popover", file: file, line: line)
    }

    /// Chat arrives at its final size (v145): the conversation lays out at one
    /// width while it appears instead of growing out of an empty slot, so its
    /// lines never rewrap mid-animation. The app records every size it lays
    /// out at in a UI-test-only probe.
    func assertChatPanelLaidOutAtOneWidth(_ context: String, in app: XCUIApplication,
                                          file: StaticString = #filePath, line: UInt = #line) {
        let probe = app.descendants(matching: .any).matching(identifier: "game.chat.layoutSizes").firstMatch
        guard probe.exists(within: 5) else {
            XCTFail("Missing the chat layout probe", file: file, line: line)
            return
        }
        let value = probe.value as? String ?? ""
        let sizes = value.split(separator: ";").map(String.init)
        let widths = Set(sizes.compactMap { $0.split(separator: "x").first })
        let evidence = XCTAttachment(string: "\(context): \(value)")
        evidence.name = "chat-layout-sizes-\(context)"
        evidence.lifetime = .keepAlways
        add(evidence)
        print("[ChatLayoutSizes] \(context) \(value)")
        XCTAssertFalse(sizes.isEmpty, "The conversation reported no layout", file: file, line: line)
        XCTAssertEqual(widths.count, 1,
                       "The conversation laid out at more than one width while appearing: \(value)",
                       file: file, line: line)
    }

    /// Opens and closes chat while the host records the screen; the runner
    /// starts and stops `simctl io recordVideo` on these markers.
    func recordChatToggle(_ name: String, in app: XCUIApplication,
                          open: () -> Void, close: () -> Void) {
        FileHandle.standardOutput.write(Data("[RecordStart] \(name)\n".utf8))
        Thread.sleep(forTimeInterval: 2)
        open()
        Thread.sleep(forTimeInterval: 1.5)
        assertChatPanelLaidOutAtOneWidth(name, in: app)
        keepScreenshot(name + "-open", in: app)
        close()
        Thread.sleep(forTimeInterval: 1.5)
        FileHandle.standardOutput.write(Data("[RecordStop] \(name)\n".utf8))
        Thread.sleep(forTimeInterval: 1)
    }

    func keepScreenshot(_ name: String, in app: XCUIApplication) {
        #if targetEnvironment(macCatalyst)
        keepWindowScreenshots(name, in: app)
        #else
        let attachment = XCTAttachment(
            screenshot: XCUIScreen.main.screenshot(),
            quality: .original
        )
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        #endif
    }

    func popoverDismissalPoint(
        in app: XCUIApplication,
        navigationTitle: String
    ) -> XCUICoordinate {
        #if targetEnvironment(macCatalyst)
        return app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.98))
        #else
        let title = app.navigationBars.staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH %@", navigationTitle))
            .firstMatch
        let bar = app.navigationBars.matching(identifier: navigationTitle).firstMatch
        XCTAssertTrue(pollUntil(timeout: 10) { title.exists || bar.exists },
                      "Expected the owning page's navigation bar.")
        var frame = title.exists && title.isHittable ? title.frame : .null
        if frame.isNull {
            // iPad shows its top tab bar in place of the inline title while
            // the sidebar is hidden. Use the widest empty stretch of the bar.
            let barFrame = bar.frame
            let occupied = (bar.buttons.allElementsBoundByIndex
                + app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'navigation.'"))
                    .allElementsBoundByIndex)
                .map(\.frame).filter { $0.intersects(barFrame) }.sorted { $0.minX < $1.minX }
            var start = barFrame.minX
            for item in occupied + [CGRect(x: barFrame.maxX, y: barFrame.minY, width: 0, height: 0)] {
                if item.minX - start > (frame.isNull ? 0 : frame.width) {
                    frame = CGRect(x: start, y: barFrame.minY, width: item.minX - start, height: barFrame.height)
                }
                start = max(start, item.maxX)
            }
        }
        XCTAssertTrue(app.frame.contains(frame))
        XCTAssertGreaterThan(frame.width, 0)
        XCTAssertGreaterThan(frame.height, 0)
        // Capture coordinates while the title is exposed. Resolving its query
        // after the menu opens can fail because the menu obscures accessibility.
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
            dx: frame.midX - app.frame.minX,
            dy: frame.midY - app.frame.minY
        ))
        #endif
    }

    /// Taps a Zen control, through the native toolbar overflow when a
    /// narrow navigation bar moves it there.
    func activateZenControl(
        _ identifier: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        #if targetEnvironment(macCatalyst)
        element(
            identifier,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        app.typeKey("z", modifierFlags: [.control, .option])
        #else
        let control = app.buttons.matching(identifier: identifier).firstMatch
        // A toolbar's items come a moment after its screen, so one look just
        // after a game opens can find no Zen button on a bar that is about to
        // show it (iPadOS 18.6 and 27.2, November 2026). Give it two seconds
        // before taking the overflow's way.
        if identifier == SurroundUITestContract.AccessibilityID.gameZenEnter,
           !control.exists(within: 2) {
            // Narrow navigation bars move this action into the native overflow.
            tap(
                app.navigationBars.buttons["More"].firstMatch,
                description: "game toolbar overflow",
                in: app,
                file: file,
                line: line
            )
            let menuItem = requiredMenuButton(
                identifier,
                title: "Zen mode",
                in: app,
                file: file,
                line: line
            )
            XCTAssertTrue(
                menuItem.isEnabled,
                "Expected the overflowed Zen action to be enabled",
                file: file,
                line: line
            )
            tap(
                menuItem,
                description: identifier,
                in: app,
                file: file,
                line: line
            )
            return
        }
        tap(
            identifier,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        #endif
    }

    /// The control that shows the native navigation sidebar. iPadOS names it
    /// by release ("Toggle sidebar", "Show Sidebar", "Hide Sidebar"), and
    /// from iPadOS 26 identifies it as "ToggleSideBar" in every language; a
    /// game hides the tab bar and keeps it in the navigation bar, and Duo's
    /// wide poses draw the game's own button in its place.
    func nativeSidebarToggle(in app: XCUIApplication) -> XCUIElement? {
        sidebarToggles(in: app).allElementsBoundByIndex.first { $0.isHittable }
    }

    private func sidebarToggles(in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(
            format: "identifier IN %@ OR label CONTAINS[c] %@",
            ["ToggleSidebar", "ToggleSideBar", SurroundUITestContract.AccessibilityID.gameSidebarToggle], "sidebar"
        ))
    }

    func selectMainNavigation(_ identifier: String, in app: XCUIApplication) {
        let entries = app.descendants(matching: .any).matching(identifier: identifier)
        let tabTitles = [
            SurroundUITestContract.AccessibilityID.navigationHome: "Home",
            SurroundUITestContract.AccessibilityID.navigationPublicGames: "Public games",
            SurroundUITestContract.AccessibilityID.navigationMessages: "Messages",
            SurroundUITestContract.AccessibilityID.navigationProfile: "Profile",
            SurroundUITestContract.AccessibilityID.navigationSettings: "Settings",
            SurroundUITestContract.AccessibilityID.navigationAbout: "About",
            SurroundUITestContract.AccessibilityID.navigationBrowser: "Web version",
        ]
        var entry: XCUIElement?
        func visibleEntry() -> Bool {
            entry = entries.allElementsBoundByIndex.first(where: { $0.isHittable })
            // At launch UIKit can expose the compact tabs by title before
            // SwiftUI forwards their identifiers. Restrict title resolution
            // to actual tab-bar buttons so page content cannot match.
            if entry == nil, let title = tabTitles[identifier] {
                entry = app.tabBars.buttons.matching(NSPredicate(format: "label == %@", title))
                    .allElementsBoundByIndex.first(where: { $0.isHittable })
            }
            return entry != nil
        }
        func waitForEntry() -> Bool {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in visibleEntry() }, object: nil)
            return waitWithFinalCheck(for: [ready], timeout: 10) == .completed
        }
        // A tab bar that minimized on scroll lists no other tab: expand it.
        if !visibleEntry() {
            expandMinimizedTabBar(in: app)
        }
        if !waitForEntry(), let sidebar = nativeSidebarToggle(in: app) {
            tap(sidebar, description: "Show navigation sidebar", in: app)
            _ = waitForEntry()
        }
        XCTAssertNotNil(entry, "Expected a visible main navigation entry: \(identifier)")
        guard let entry else { return }
        #if targetEnvironment(macCatalyst)
        tap(entry, description: identifier, in: app)
        #else
        // In October 2026 CI an iPadOS 26 tab tap was delivered without
        // selecting its tab. Tapping a selected tab again pops its stack, so
        // retry only once another entry is seen to stay selected. Tabs that
        // expose no selection, like the iPadOS 18 top tab bar, never retry.
        let previous = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN %@ AND identifier != %@ AND selected == true",
            Array(tabTitles.keys), identifier
        )).firstMatch
        let hadPrevious = previous.exists
        tap(entry, description: identifier, in: app)
        guard hadPrevious else { return }
        // On iPad, Profile and Settings open a sheet and keep the selected
        // tab; the sheet hides the sidebar, so the entry stops being hittable.
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !previous.exists || !entry.isHittable || entry.isSelected
        }, object: nil)
        guard waitWithFinalCheck(for: [settled], timeout: 10) != .completed,
              previous.exists, entry.isHittable, !entry.isSelected else { return }
        XCTContext.runActivity(named: "Retry selecting \(identifier); another entry stayed selected") { _ in
            activate(entry)
        }
        #endif
    }

    /// Expands a tab bar that minimized on scroll. Minimized, it shows the
    /// selected tab alone, as one collapsed button, and XCTest lists no
    /// other tab's button, so a tab can't be tapped. A tap on that button
    /// expands it; so does a scroll back up, tried if the tap didn't.
    /// - Returns: Whether the tab bar was minimized.
    @discardableResult
    func expandMinimizedTabBar(in app: XCUIApplication) -> Bool {
        let tabBar = app.tabBars.firstMatch
        // Only a bottom tab bar minimizes: iPad floats its tab bar at the top.
        guard tabBar.exists, tabBar.frame.midY > windowFrame(in: app).midY else { return false }
        let buttons = tabBar.buttons.allElementsBoundByIndex
        // Every tab bar here has three tabs at least, signed out too.
        guard buttons.count == 1, let collapsed = buttons.first, collapsed.isHittable else { return false }
        XCTContext.runActivity(named: "Expand the minimized tab bar") { _ in
            activate(collapsed)
            guard !pollUntil(timeout: 5, condition: { tabBar.buttons.count > 1 }) else { return }
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)),
                       withVelocity: .slow, thenHoldForDuration: 0.1)
            XCTAssertTrue(pollUntil(timeout: 5, condition: { tabBar.buttons.count > 1 }),
                          "A minimized tab bar expands for a tab tap")
        }
        return true
    }

    /// Turns a switch row to `value` by tapping its trailing control.
    /// SwiftUI includes the wide label in a switch's accessibility frame, so
    /// the row's center can be empty label space.
    func setSwitch(_ toggle: XCUIElement, to value: String, description: String) {
        let oldValue = toggle.value as? String
        guard oldValue != value else { return }
        activate(toggle, at: CGVector(dx: 0.95, dy: 0.5))
        // In October 2026 CI several switches ignored a tap that XCTest
        // delivered onto them, and the same taps work locally. Give the
        // first tap the 10 seconds it always had, so a late one is not
        // undone, then tap the knob once more only if the switch still
        // shows its old value, logged so CI shows how often that happens.
        guard !waitForValue(value, in: toggle, timeout: 10), let oldValue,
              toggle.value as? String == oldValue else { return }
        XCTContext.runActivity(named: "Retry the \(description) tap; the first left it unchanged") { _ in
            let knob = toggle.switches.firstMatch
            if knob.isHittable {
                activate(knob)
            } else {
                activate(toggle, at: CGVector(dx: 0.95, dy: 0.5))
            }
        }
    }

    func openOwnProfileFromMainNavigation(in app: XCUIApplication) {
        let account = app.buttons[SurroundUITestContract.AccessibilityID.accountMenu].firstMatch
        let profile = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.navigationProfile).firstMatch
        let navigationReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            account.exists || profile.exists || app.tabBars.buttons["Profile"].exists
                || app.buttons["Toggle sidebar"].exists
        }, object: nil)
        XCTAssertEqual(waitWithFinalCheck(for: [navigationReady], timeout: stateSettleTimeout), .completed,
                       "Expected the account menu or Profile navigation to appear.")
        if account.exists {
            tap(SurroundUITestContract.AccessibilityID.accountMenu, in: app, matching: .button)
            tap(requiredMenuButton(SurroundUITestContract.AccessibilityID.accountMenuProfile,
                                   title: "Profile", in: app), description: "Open own Profile", in: app)
        } else {
            selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationProfile, in: app)
        }
        element(SurroundUITestContract.AccessibilityID.screenPlayerProfile, in: app)
        element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
    }

    func dismissPopover(
        in app: XCUIApplication,
        at point: XCUICoordinate,
        containing presentedElement: XCUIElement,
        restoring identifiers: [String]
    ) {
        XCTAssertTrue(presentedElement.exists, "Expected the popover or menu before dismissal.")
        #if targetEnvironment(macCatalyst)
        point.click()
        #else
        point.tap()
        #endif
        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: presentedElement
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [dismissed], timeout: stateSettleTimeout), .completed,
            "Expected the popover or menu to dismiss."
        )
        // Menu disappearance alone would also pass after an accidental tap on
        // Home in the sidebar. Verify that the owning page remains displayed.
        for identifier in identifiers {
            element(identifier, in: app)
        }
    }

    func navigateBackFromPlayerProfile(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let profileScreen = element(SurroundUITestContract.AccessibilityID.screenPlayerProfile, in: app,
                                    file: file, line: line)
        let loadedHeader = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.profileLoaded).firstMatch
        let header = loadedHeader.exists ? loadedHeader
            : element(SurroundUITestContract.AccessibilityID.profileIdentity, in: app, file: file, line: line)
        let navigationBar: XCUIElement
        if header.staticTexts["You"].exists {
            navigationBar = app.navigationBars["Profile"].firstMatch
        } else {
            // Match the title to the identity already rendered by this
            // profile. Its rank can be appended to the identity label. By
            // the title, not by the bar's place: an iPad's sidebar has a bar
            // of its own, which can come in between two looks.
            let identity = header.staticTexts.firstMatch.label
            let username = identity.range(of: " [").map { String(identity[..<$0.lowerBound]) } ?? identity
            navigationBar = app.navigationBars[username].firstMatch
        }
        XCTAssertTrue(navigationBar.exists(within: 10), "The profile's name must title its navigation bar.",
                      file: file, line: line)
        XCTAssertFalse(app.navigationBars.buttons["Close"].exists,
                       "Profiles must use stack navigation, without a modal Close action.",
                       file: file, line: line)
        XCTAssertFalse(navigationBar.buttons["Close"].exists, file: file, line: line)

        // UIKit exposes BackButton on recent systems; older releases use
        // the preceding page's title for the first navigation-bar button.
        if app.descendants(matching: .any).matching(identifier: "navigation.container.duo").firstMatch.exists {
            // Duo places native Back outside the navigation bar. Resolve the
            // window owning this profile and container before selecting it.
            var owningWindowCount = 0
            var visibleBackCount = 0
            var visibleBack: XCUIElement?
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                visibleBack = nil
                visibleBackCount = 0
                let windows = app.windows.allElementsBoundByIndex.filter { window in
                    guard window.exists, window.frame.width > 1, window.frame.height > 1 else { return false }
                    let ownsDuo = window.identifier == "navigation.container.duo"
                        || window.descendants(matching: .any)
                            .matching(identifier: "navigation.container.duo").firstMatch.exists
                    let ownsProfile = window.descendants(matching: .any)
                        .matching(identifier: SurroundUITestContract.AccessibilityID.screenPlayerProfile).firstMatch.exists
                    return ownsDuo && ownsProfile
                }
                owningWindowCount = windows.count
                guard windows.count == 1, let window = windows.first else { return false }
                let buttons = window.buttons.matching(identifier: "BackButton")
                    .allElementsBoundByIndex.filter { $0.isHittable }
                visibleBackCount = buttons.count
                guard buttons.count == 1, let button = buttons.first else { return false }
                visibleBack = button
                return true
            }, object: nil)
            let readiness = waitWithFinalCheck(for: [ready], timeout: stateSettleTimeout)
            if readiness != .completed {
                let hierarchy = XCTAttachment(string: """
                    Profile-owning Duo windows: \(owningWindowCount)
                    Hittable native Back buttons: \(visibleBackCount)

                    Application hierarchy:
                    \(app.debugDescription)
                    """)
                hierarchy.name = "Accessibility hierarchy – ambiguous Duo profile Back"
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
            }
            XCTAssertEqual(readiness, .completed,
                           "Expected one profile-owning Duo window with one hittable native Back action.",
                           file: file, line: line)
            guard readiness == .completed, let back = visibleBack else { return }
            // Readiness above replaces tap's hittability wait.
            activate(back)
        } else {
            let identifiedBack = navigationBar.buttons.matching(identifier: "BackButton").firstMatch
            let back = identifiedBack.exists ? identifiedBack : navigationBar.buttons.firstMatch
            tap(back, description: "Back from profile", in: app, file: file, line: line)
        }
        let returned = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            // A conversation can have the same username title. The profile
            // content, rather than the title, must leave the visible stack.
            object: profileScreen
        )
        XCTAssertEqual(waitWithFinalCheck(for: [returned], timeout: stateSettleTimeout), .completed,
                       "Back must pop the profile and reveal its originating page.",
                       file: file, line: line)
    }

    // Home pins its section headers over the grid, so a row that scrolling
    // left near the top can sit almost entirely under a header. A long press
    // then reaches the row's thin visible edge and opens the game instead of
    // the context menu. Center the row before pressing, and if the press
    // still opens its destination, return and press again.
    //
    // Press above the row's middle, not at it. On iPadOS 18 SwiftUI offers no
    // context menu along a hairline at the exact vertical middle of a Home
    // tile, and XCUITest presses an element's middle, so whether the press
    // landed on that line depended on the scroll position. Hold long enough
    // for a slow runner to show the menu before the touch lifts.
    @discardableResult
    func openProfileContextMenu(
        for row: XCUIElement,
        expecting accessibilityIdentifier: String,
        title: String = "View Profile",
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let menuItem = menuButton(accessibilityIdentifier, title: title, in: app)
        let pressDurations: [TimeInterval] = [2.5, 2.5, 2.5]
        for (attempt, pressDuration) in pressDurations.enumerated() {
            scrollIntoTappableArea(row, in: app)
            XCTAssertTrue(row.isHittable, "The row must be visible before opening its context menu.",
                          file: file, line: line)
            #if targetEnvironment(macCatalyst)
            row.rightClick()
            #else
            centerInScrollContainer(row, in: app)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(forDuration: pressDuration)
            #endif
            if attempt == pressDurations.count - 1 || menuItem.exists(within: 10) { break }
            guard !(row.exists && row.isHittable) else { continue }
            // A Back tap can be ignored while the pushed screen settles.
            for _ in 0..<2 {
                guard let back = backButtonOfPushedScreen(in: app) else { break }
                tap(back, description: "Return from the row's destination", in: app, file: file, line: line)
                if row.exists(within: 10) { break }
            }
            XCTAssertTrue(row.exists, "The row must reappear after leaving its destination.", file: file, line: line)
        }
        return requiredMenuButton(accessibilityIdentifier, title: title, in: app, file: file, line: line)
    }

    // Moves the row into the middle of the innermost scroll view, list, or
    // table that contains it, clear of pinned headers and bottom bars. Rows
    // at either end of their content stay where scrolling leaves them.
    private func centerInScrollContainer(_ row: XCUIElement, in app: XCUIApplication) {
        let containsRow = NSPredicate(format: "identifier == %@", row.identifier)
        let containers = [app.scrollViews, app.collectionViews, app.tables]
            .flatMap { $0.containing(containsRow).allElementsBoundByIndex }
            .filter { !$0.frame.isEmpty }
        guard let container = containers.min(by: {
            $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
        }) else { return }
        let center = CGVector(dx: 0.5, dy: 0.5)
        for _ in 0..<4 {
            let viewport = container.frame.intersection(app.frame)
            let rowFrame = row.frame
            let middle = viewport.insetBy(dx: 0, dy: viewport.height * 0.3)
            if middle.contains(CGPoint(x: middle.midX, y: rowFrame.midY)) { return }
            guard dragScrollView(
                container,
                axis: .vertical,
                targetFrame: validInteractionFrame(rowFrame, interactionPoint: center),
                containerFrame: viewport,
                interactionPoint: center
            ), row.frame != rowFrame else { return }
        }
    }

    // UIKit identifies the back control on recent systems. Older releases
    // leave it as the unidentified first button of the titled bar.
    func backButtonOfPushedScreen(in app: XCUIApplication) -> XCUIElement? {
        let identifiedBack = app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch
        if identifiedBack.exists {
            return identifiedBack
        }
        return app.navigationBars.allElementsBoundByIndex
            .last { !$0.identifier.isEmpty }?
            .buttons.firstMatch
    }

    func assertLoadedProfile(
        named username: String,
        isOwnProfile: Bool = false,
        in app: XCUIApplication
    ) {
        let header = element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        let identity = header.descendants(matching: .staticText).matching(
            NSPredicate(format: "label == %@ OR label BEGINSWITH %@", username, username + " [")
        ).firstMatch
        XCTAssertTrue(identity.exists(within: 10),
                      "The selected player's identity must appear in the loaded profile.")
        let title = isOwnProfile ? "Profile" : username
        #if targetEnvironment(macCatalyst)
        // Settings keeps its own window title. Catalyst exposes the sheet
        // title as a heading above the profile, without a navigation bar.
        let owner = app.windows.containing(.any, identifier: SurroundUITestContract.AccessibilityID.profileLoaded)
            .firstMatch
        let sheetTitle = owner.sheets.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR title == %@ OR value == %@", title, title, title))
            .firstMatch
        XCTAssertTrue(pollUntil(timeout: 10) {
            guard owner.exists else { return false }
            if owner.title == title || owner.navigationBars[title].firstMatch.exists { return true }
            return sheetTitle.exists && !sheetTitle.frame.isEmpty && sheetTitle.frame.maxY <= header.frame.minY
        }, "Expected the profile title \(title) in the window or its sheet.")
        #else
        XCTAssertTrue(app.navigationBars[title].exists(within: 10),
                      "Own profiles use Profile; other profiles use the player's username as their title.")
        #endif
    }
}
