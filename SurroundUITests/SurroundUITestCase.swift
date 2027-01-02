//
//  SurroundUITestCase.swift
//  SurroundUITests
//
//  Shared interaction helpers for deterministic UI and screenshot tests.
//

import XCTest
import UIKit

class SurroundUITestCase: XCTestCase {
    #if targetEnvironment(macCatalyst)
    /// The controls belong to the window toolbar, including after resizing.
    func macToolbarItems(in window: XCUIElement) -> XCUIElementQuery {
        window.toolbars.descendants(matching: .any)
    }

    /// Catalyst can retain the SwiftUI label alone on a toolbar item.
    func macToolbarItem(_ title: String, identifier: String, in window: XCUIElement) -> XCUIElement {
        macToolbarItems(in: window).matching(NSPredicate(
            format: "identifier == %@ OR title BEGINSWITH[c] %@ OR label BEGINSWITH[c] %@",
            identifier, title, title
        )).firstMatch
    }

    func macNewGameClose(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == 'Close' OR title == 'Close'",
            SurroundUITestContract.AccessibilityID.newGameClose
        )).firstMatch
    }
    #endif

    func registerAppTermination(_ app: XCUIApplication) {
        addTeardownBlock {
            app.terminate()
        }
    }

    func selectSegment(
        at index: Int,
        in identifier: String,
        app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        // Older capture journeys describe the three game tasks as segment
        // indices. Route those calls through the native toolbar controls while
        // keeping unrelated segmented controls (ratings, matchmaking) intact.
        if identifier == SurroundUITestContract.AccessibilityID.gameDisplayModePicker {
            switch index {
            case 0:
                setGameAnalyzing(true, in: app, file: file, line: line)
            case 1:
                setGameAnalyzing(false, in: app, file: file, line: line)
                setGameChatVisible(false, in: app, file: file, line: line)
            case 2:
                openGameChat(in: app, file: file, line: line)
            default:
                XCTFail("Unknown game display mode \(index)", file: file, line: line)
            }
            return
        }
        let controls = app
            .descendants(matching: .segmentedControl)
            .matching(identifier: identifier)
        XCTAssertTrue(
            controls.firstMatch.waitForExistence(timeout: 10),
            "Expected a segmented control named \(identifier)",
            file: file,
            line: line
        )

        var hittableSegment: XCUIElement?
        for controlIndex in 0..<controls.count {
            let candidate = controls
                .element(boundBy: controlIndex)
                .buttons
                .element(boundBy: index)
            if candidate.exists && candidate.isHittable {
                hittableSegment = candidate
                break
            }
        }

        guard let hittableSegment else {
            XCTFail(
                "Expected segment \(index) in \(identifier) to be hittable",
                file: file,
                line: line
            )
            return
        }
        hittableSegment.tap()
    }

    /// Verify the destination before tapping an intersection. The Analysis
    /// controls can appear while the board is still sliding into place.
    /// A press that spans a change of grid frame is deliberately cancelled.
    func waitForBoardToSettle(_ board: XCUIElement,
                              file: StaticString = #filePath, line: UInt = #line) {
        var previousFrame: CGRect?
        var stableFrames = 0
        XCTAssertTrue(pollUntil(timeout: 10) {
            let frame = board.frame
            guard frame.width > 1 && frame.height > 1 else {
                stableFrames = 0
                return false
            }
            stableFrames = frame == previousFrame ? stableFrames + 1 : 1
            previousFrame = frame
            return stableFrames >= 3
        }, "The board must settle before selecting an intersection.", file: file, line: line)
    }

    func gameAnalyzeControl(in app: XCUIApplication, window: XCUIElement? = nil) -> XCUIElement {
        #if targetEnvironment(macCatalyst)
        macToolbarItems(in: app).matching(NSPredicate(
            format: "identifier == %@ OR title IN %@ OR label IN %@",
            SurroundUITestContract.AccessibilityID.gameAnalyzeToggle, ["Analysis", "Playback"], ["Analysis", "Playback"]
        )).firstMatch
        #else
        (window ?? app).descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR identifier == %@",
            SurroundUITestContract.AccessibilityID.gameAnalyzeToggle,
            SurroundUITestContract.AccessibilityID.gameDisplayModePicker + ".analyze"
        )).firstMatch
        #endif
    }

    func gameChatControl(in app: XCUIApplication) -> XCUIElement {
        #if targetEnvironment(macCatalyst)
        macToolbarItem("Chat", identifier: SurroundUITestContract.AccessibilityID.gameDisplayModePicker + ".chat", in: app)
        #else
        app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.gameDisplayModePicker + ".chat"
        ).firstMatch
        #endif
    }

    func gameToolbarToggleIsOn(_ control: XCUIElement) -> Bool {
        guard control.exists else { return false }
        #if targetEnvironment(macCatalyst)
        // Hosted buttons expose selection separately from the unread count.
        return control.isSelected
        #else
        return control.isSelected || (control.value as? String) == "1"
        #endif
    }

    func setGameAnalyzing(
        _ analyzing: Bool,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        setGameToolbarToggle(
            gameAnalyzeControl(in: app), named: "analyze", selected: analyzing,
            labels: ["Analyze mode", "Playback mode"],
            isPresented: {
                app.descendants(matching: .any).matching(identifier:
                    SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar).firstMatch.exists
            },
            in: app, file: file, line: line
        )
    }

    func openGameChat(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        setGameChatVisible(true, in: app, file: file, line: line)
    }

    func setGameChatVisible(
        _ visible: Bool,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        setGameToolbarToggle(
            gameChatControl(in: app), named: "chat", selected: visible,
            labels: ["Chat"],
            isPresented: {
                app.descendants(matching: .any).matching(identifier:
                    SurroundUITestContract.AccessibilityID.gameChatLog).firstMatch.exists
            },
            in: app, file: file, line: line
        )
    }

    /// The line each call of `setGameToolbarToggle` writes to the console,
    /// passing or failing, so that CI logs time every toggle. When the
    /// keyboard preflight failed in December 2026, Chat showed 31 to 48 s
    /// after its tap returned, long past the 10 s poll, and nothing said how
    /// long the toggles that passed had taken. For example:
    ///
    ///     [GameToolbarToggleTiming] toggle=chat want=on result=seen during=- via=toolbar check=0.214 reach=1.022 tap=1.533 poll=0.262 looks=1 site=SurroundUITests.swift:3637 uptime=1274.244
    ///
    /// `result` is `already` (the destination was already as wanted, so no
    /// tap), `seen`, `unseen` (the poll ended first), `noToggle` (neither
    /// the toggle nor an overflow became reachable), `noAction` (the toggle
    /// or its menu action never became hittable), or `issue`: another
    /// failure was recorded during the call, such as XCTest's own in a tap
    /// or a query, and `during` names the part it came in. The parts follow
    /// one another, in seconds of `ProcessInfo.systemUptime`, a monotonic
    /// clock: `check`, the first look at the destination; `reach`, until the
    /// tap began, with the overflow's own tap (`via=overflow`); `tap`, the
    /// tap call, a click on the Mac; `poll`, from the tap's return to the
    /// look that saw the wanted state, or to the poll's last look, and
    /// `looks`, how many looks it took. A part that a failure cut short runs
    /// to the line; a field that does not apply reads `-`. `site` is the
    /// call's file and line, and `uptime` its start on the same clock: the
    /// host's uptime, which a simulator shares, so a simulator log entry's
    /// `machTimestamp` can be set beside it. Writing the line changes no
    /// wait, tap or outcome.
    private struct ToggleTiming {
        let toggle: String
        let selected: Bool
        let site: String
        let started = ProcessInfo.processInfo.systemUptime
        var via: String?
        var checked: TimeInterval?
        var tapStarted: TimeInterval?
        var tapEnded: TimeInterval?
        var polled: TimeInterval?
        var looks = 0

        init(toggle: String, selected: Bool, file: StaticString, line: UInt) {
            self.toggle = toggle
            self.selected = selected
            site = ("\(file)" as NSString).lastPathComponent + ":\(line)"
        }

        static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

        func line(result: String) -> String {
            let now = Self.now
            func seconds(from start: TimeInterval?, to end: TimeInterval?) -> String {
                guard let start else { return "-" }
                return String(format: "%.3f", (end ?? now) - start)
            }
            let during: String
            if result != "issue" {
                during = "-"
            } else if checked == nil {
                during = "check"
            } else if tapStarted == nil {
                during = "reach"
            } else if tapEnded == nil {
                during = "tap"
            } else {
                during = "poll"
            }
            let fields: [String] = [
                "[GameToolbarToggleTiming]",
                "toggle=\(toggle)",
                "want=\(selected ? "on" : "off")",
                "result=\(result)",
                "during=\(during)",
                "via=\(via ?? "-")",
                "check=\(seconds(from: started, to: checked))",
                "reach=\(result == "already" ? "-" : seconds(from: checked, to: tapStarted))",
                "tap=\(seconds(from: tapStarted, to: tapEnded))",
                "poll=\(seconds(from: tapEnded, to: polled))",
                "looks=\(tapEnded == nil ? "-" : String(looks))",
                "site=\(site)",
                "uptime=\(String(format: "%.3f", started))",
            ]
            return fields.joined(separator: " ")
        }
    }

    /// The toggle call under way, until its line is written.
    private var toggleTiming: ToggleTiming?

    /// Writes the line of the toggle call under way, once. One write to
    /// standard output, as the own-game journey's checkpoints do, so the line
    /// arrives whole and between its test's start and end.
    private func writeToggleTiming(result: String) {
        guard let timing = toggleTiming else { return }
        toggleTiming = nil
        try? FileHandle.standardOutput.write(contentsOf: Data((timing.line(result: result) + "\n").utf8))
    }

    private func setGameToolbarToggle(
        _ control: XCUIElement,
        named toggle: String,
        selected: Bool,
        labels: [String],
        isPresented: () -> Bool,
        in app: XCUIApplication,
        file: StaticString,
        line: UInt
    ) {
        toggleTiming = ToggleTiming(toggle: toggle, selected: selected, file: file, line: line)
        let alreadyPresented = isPresented() == selected
        toggleTiming?.checked = ToggleTiming.now
        if alreadyPresented {
            writeToggleTiming(result: "already")
            return
        }
        #if targetEnvironment(macCatalyst)
        let target = control
        // Catalyst reports toolbar items as unhittable even when their
        // screen coordinates work. Verify the destination after the click.
        guard pollUntil(timeout: 5, condition: { target.exists && !target.frame.isEmpty }) else {
            writeToggleTiming(result: "noToggle")
            keepHierarchy(of: app, name: "Missing game mode")
            XCTFail("Missing game toolbar control", file: file, line: line)
            return
        }
        toggleTiming?.via = "toolbar"
        toggleTiming?.tapStarted = ToggleTiming.now
        target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        #else
        var target = control
        let overflows = app.buttons.matching(NSPredicate(
            format: "identifier IN %@ OR label == %@",
            ["OverflowBarButtonItem", "BottomOverflowBarButtonItem", "More"], "More"
        ))
        var overflow: XCUIElement?
        // The toggle can briefly read as not hittable while no overflow shows
        // either, although it is on screen a moment later (iPadOS 26.5,
        // October 2026). Wait for one of them; a collapsed toolbar shows its
        // overflow at once.
        let reachable = pollUntil(timeout: 5) {
            if target.exists && target.isHittable { return true }
            overflow = overflows.allElementsBoundByIndex.first { $0.isHittable }
            return overflow != nil
        }
        toggleTiming?.via = overflow != nil ? "overflow" : reachable ? "toolbar" : nil
        if let overflow {
            overflow.tap()
            if !target.exists || !target.isHittable {
                let menuActions = app.buttons.matching(NSPredicate(format: "label IN %@", labels))
                target = menuActions.allElementsBoundByIndex.first { $0.isHittable }
                    ?? menuActions.firstMatch
            }
        } else if !reachable {
            writeToggleTiming(result: "noToggle")
            keepHierarchy(of: app, name: "missing game toolbar overflow")
            XCTFail("Expected the game mode or native toolbar overflow", file: file, line: line)
            return
        }
        let actionReachable = pollUntil(timeout: 5) { target.exists && target.isHittable }
        if !actionReachable {
            writeToggleTiming(result: "noAction")
            keepHierarchy(of: app, name: "Missing native game mode action")
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Missing native game mode action"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        XCTAssertTrue(actionReachable,
                      "Expected the native game mode action", file: file, line: line)
        toggleTiming?.tapStarted = ToggleTiming.now
        target.tap()
        #endif
        toggleTiming?.tapEnded = ToggleTiming.now
        // Native overflow can remove or replace its toggle node after tapping.
        // The destination is the stable indication of the selected panel.
        let changed = pollUntil(timeout: 10) {
            toggleTiming?.looks += 1
            return isPresented() == selected
        }
        toggleTiming?.polled = ToggleTiming.now
        writeToggleTiming(result: changed ? "seen" : "unseen")
        if !changed {
            print("[GameToolbarToggle] expected=\(selected) control=\(target.debugDescription)\n\(app.debugDescription)")
            keepHierarchy(of: app, name: "game toolbar toggle did not change")
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Game toolbar toggle did not change"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        XCTAssertTrue(
            changed,
            "Expected the game toolbar toggle to become \(selected ? "on" : "off")",
            file: file, line: line
        )
    }

    /// Whether the main board is on screen. Game Detail keeps a hidden board
    /// mounted in a layout slot shrunk to nothing, so the board can remain in
    /// the accessibility tree with an empty frame.
    func gameBoardIsShown(in app: XCUIApplication) -> Bool {
        app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameBoard)
            .allElementsBoundByIndex.contains { board in
                let frame = board.frame
                return !frame.isEmpty && !frame.isInfinite && frame.intersects(app.frame)
            }
    }

    func dismissCompactChatInputAndWaitForLayout(
        in app: XCUIApplication,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let chatLog = requiredElement(
            SurroundUITestContract.AccessibilityID.gameChatLog,
            in: app,
            matching: .scrollView,
            timeout: timeout,
            file: file,
            line: line
        )
        let input = requiredElement(
            SurroundUITestContract.AccessibilityID.gameChatInput,
            in: app,
            matching: .textField,
            timeout: timeout,
            file: file,
            line: line
        )
        let chatIsReady = pollUntil(timeout: timeout) {
            input.isHittable
                && chatLog.isHittable
                && chatLog.frame.width > 8
                && chatLog.frame.height > 8
        }
        if !chatIsReady {
            keepHierarchy(
                of: app,
                name: "compact chat not ready"
            )
        }
        XCTAssertTrue(
            chatIsReady,
            "Expected the compact chat composer and log before dismissing focus.",
            file: file,
            line: line
        )

        // Opening chat never focuses the composer (v145); the keyboard
        // appears only when the field is tapped. A retained focus from earlier
        // typing is still dismissed through the log's background.
        if chatInputHasKeyboardFocus(in: app) {
            guard tapChatLogBackground(
                chatLog, in: app, file: file, line: line
            ) else { return }
        }

        XCTAssertTrue(
            pollUntil(timeout: timeout) {
                !chatInputHasKeyboardFocus(in: app)
                    && !softwareKeyboardIsVisible(app.keyboards.firstMatch, in: app)
            },
            "Expected the compact chat keyboard to disappear before capture.",
            file: file,
            line: line
        )

        let board = app.descendants(matching: .any)
            .matching(
                identifier: SurroundUITestContract.AccessibilityID.gameBoard
            )
            .firstMatch
        var previousFrame: CGRect?
        var stableFrameCount = 0
        XCTAssertTrue(
            pollUntil(timeout: timeout) {
                guard board.exists else {
                    previousFrame = nil
                    stableFrameCount = 0
                    return false
                }

                let currentFrame = board.frame
                guard currentFrame.width > 1,
                      currentFrame.height > 1,
                      currentFrame.intersects(app.frame) else {
                    previousFrame = currentFrame
                    stableFrameCount = 0
                    return false
                }

                if let previousFrame,
                   abs(previousFrame.minX - currentFrame.minX) <= 0.5,
                   abs(previousFrame.minY - currentFrame.minY) <= 0.5,
                   abs(previousFrame.width - currentFrame.width) <= 0.5,
                   abs(previousFrame.height - currentFrame.height) <= 0.5 {
                    stableFrameCount += 1
                } else {
                    stableFrameCount = 1
                }
                previousFrame = currentFrame
                return stableFrameCount >= 3
            },
            "Expected the compact game board layout to stabilize before capture.",
            file: file,
            line: line
        )
        assertNoSelectedChatItem(
            in: chatLog,
            timeout: min(timeout, 3),
            file: file,
            line: line
        )
    }

    func dismissSoftwareKeyboardIfNeeded(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        #if !targetEnvironment(macCatalyst)
        let inputWasFocusedOrKeyboardVisible = pollUntil(timeout: 2) {
            chatInputHasKeyboardFocus(in: app)
                || softwareKeyboardIsVisible(
                    app.keyboards.firstMatch,
                    in: app
                )
        }
        guard inputWasFocusedOrKeyboardVisible else {
            return
        }

        let chatLog = requiredElement(
            SurroundUITestContract.AccessibilityID.gameChatLog,
            in: app,
            matching: .scrollView,
            timeout: 10,
            file: file,
            line: line
        )
        let viewport = visibleChatLogViewport(chatLog.frame, in: app)
        // The sharing composer and keyboard can leave a sliver of transcript
        // (11-inch landscape), where rows cover the background. Tap outside
        // chat instead; the first such tap only ends editing.
        let usedChatBackground = viewport.width > 8 && viewport.height >= 44
            && chatLog.isHittable
        if usedChatBackground {
            guard tapChatLogBackground(
                chatLog, in: app, file: file, line: line
            ) else { return }
        } else {
            let board = app.descendants(matching: .any).matching(
                identifier: SurroundUITestContract.AccessibilityID.gameBoard
            ).firstMatch
            let frame = board.exists ? board.frame : .null
            let point = CGPoint(x: frame.minX + frame.width * 0.1,
                                y: frame.minY + frame.height * 0.1)
            let keyboard = app.keyboards.firstMatch
            let hasUncoveredBoard = board.exists && board.isHittable
                && app.frame.contains(point)
                && (!keyboard.exists || !keyboard.frame.contains(point))
            // Compact layouts put the clocks in the header; regular layouts
            // keep them beside or above the board. A hidden layout slot can
            // leave a squeezed copy at the content's corner; take the largest.
            let clock = app.buttons.matching(identifier: "game.clock.black")
                .allElementsBoundByIndex.filter {
                    $0.isHittable && app.frame.contains($0.frame)
                        && (!keyboard.exists || !keyboard.frame.intersects($0.frame))
                }
                .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            if !hasUncoveredBoard, let clock, softwareKeyboardIsVisible(keyboard, in: app) {
                // Sharing can hide the main board and leave no history
                // gutter. A clock is the remaining intended first-tap
                // keyboard dismissal target.
                clock.tap()
                XCTAssertFalse(app.staticTexts["Time control"].exists,
                               "The first clock tap dismisses focus without opening details",
                               file: file, line: line)
            } else {
                // Preserve the board-tap/no-move acceptance in wide layouts.
                guard tapBoardToDismissChatKeyboard(
                    in: app, file: file, line: line
                ) else { return }
            }
        }
        let dismissed = pollUntil(timeout: 10) {
            !chatInputHasKeyboardFocus(in: app)
                && !softwareKeyboardIsVisible(app.keyboards.firstMatch, in: app)
        }
        if !dismissed {
            keepHierarchy(of: app, name: "chat composer focus not dismissed")
        }
        XCTAssertTrue(
            dismissed,
            "Expected the chat composer to lose focus and its keyboard to be dismissed",
            file: file,
            line: line
        )
        if usedChatBackground {
            assertNoSelectedChatItem(
                in: chatLog,
                timeout: 3,
                file: file,
                line: line
            )
        }
        #endif
    }

    private func tapBoardToDismissChatKeyboard(
        in app: XCUIApplication,
        file: StaticString,
        line: UInt
    ) -> Bool {
        let board = app.descendants(matching: .any).matching(
            identifier: SurroundUITestContract.AccessibilityID.gameBoard
        ).firstMatch
        guard board.exists, board.isHittable else {
            keepHierarchy(of: app, name: "no uncovered board for keyboard dismissal")
            XCTFail("Expected a chat gutter or uncovered board to dismiss the keyboard",
                    file: file, line: line)
            return false
        }
        let frame = board.frame
        let point = CGPoint(x: frame.minX + frame.width * 0.1,
                            y: frame.minY + frame.height * 0.1)
        let keyboard = app.keyboards.firstMatch
        guard app.frame.contains(point),
              !keyboard.exists || !keyboard.frame.contains(point) else {
            XCTFail("Expected the board dismissal tap to be above the keyboard",
                    file: file, line: line)
            return false
        }
        let boardValue = board.value as? String
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)).tap()
        let dismissed = pollUntil(timeout: 10) { !self.chatInputHasKeyboardFocus(in: app) }
        XCTAssertTrue(dismissed, "The first board tap must dismiss chat focus",
                      file: file, line: line)
        XCTAssertEqual(board.value as? String, boardValue,
                       "The keyboard dismissal tap must not change the Go position or marks",
                       file: file, line: line)
        return dismissed
    }

    // The chat background clears FocusState and dismisses the keyboard in one
    // app gesture. Tapping the system Hide keyboard control first introduces
    // another transition that can leave XCTest waiting for keyboard animations.
    private func tapChatLogBackground(
        _ chatLog: XCUIElement,
        in app: XCUIApplication,
        file: StaticString,
        line: UInt
    ) -> Bool {
        let frame = chatLog.frame
        let viewport = visibleChatLogViewport(frame, in: app)
        let gutterX = chatLogGutterX(frame, in: app)
        guard viewport.width > 8,
              viewport.height > 8,
              viewport.minX <= gutterX, gutterX <= viewport.maxX,
              chatLog.isHittable else {
            keepHierarchy(of: app, name: "chat background has no usable viewport")
            XCTFail(
                "Expected a visible, hittable chat gutter before dismissing focus; "
                    + "frame: \(frame), visible viewport: \(viewport)",
                file: file,
                line: line
            )
            return false
        }

        // Use the validated rectangle, without resolving the log's origin again
        // after a keyboard or layout transition has changed its dimensions.
        let appFrame = app.frame
        let point = chatBackgroundPoint(
            in: chatLog, viewport: viewport, appFrame: appFrame, gutterX: gutterX
        )
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: point.x - appFrame.minX, dy: point.y - appFrame.minY))
            .tap()
        return true
    }

    // On a full-width log, both gutters can be inside the system gesture
    // area. On iPadOS 26.5 a tap 12 pt from the trailing edge timed out
    // there. Prefer the blank space beside a visible message in that case.
    private func chatBackgroundPoint(
        in chatLog: XCUIElement, viewport: CGRect, appFrame: CGRect, gutterX: CGFloat
    ) -> CGPoint {
        let gutter = CGPoint(x: gutterX, y: viewport.midY)
        let interior = appFrame.insetBy(dx: chatScreenEdgeInset, dy: 0)
        guard !interior.contains(gutter) else { return gutter }

        let prefix = SurroundUITestContract.AccessibilityID.gameChatLine("")
        let messages = chatLog.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        for message in messages.allElementsBoundByIndex.reversed() {
            let line = message.frame.intersection(viewport)
            guard !line.isEmpty, line.height >= 44 else { continue }
            // A 44 pt square fits even beside a variation on a 402 pt phone.
            let left = line.minX - viewport.minX
            let right = viewport.maxX - line.maxX
            guard max(left, right) >= 44 else { continue }
            let x = left > right ? viewport.minX + left / 2 : viewport.maxX - right / 2
            let point = CGPoint(x: x, y: line.midY)
            if interior.contains(point) { return point }
        }
        return gutter
    }

    private var chatScreenEdgeInset: CGFloat { 24 }

    // The log's 10-point horizontal padding leaves a background gutter on both
    // sides. iPadOS 27 ignores taps in a strip along the screen's leading edge
    // that is wider than that gutter, so a log that starts at the edge (the
    // compact layout) uses its trailing gutter as the fallback.
    private func chatLogGutterX(
        _ frame: CGRect,
        in app: XCUIApplication
    ) -> CGFloat {
        if frame.minX - app.frame.minX < chatScreenEdgeInset {
            return frame.maxX - 4
        }
        return frame.minX + 4
    }

    func visibleChatLogViewport(
        _ frame: CGRect,
        in app: XCUIApplication
    ) -> CGRect {
        #if targetEnvironment(macCatalyst)
        // XCUIApplication.frame can be empty on the Mac. The panel is
        // already laid out below the toolbar and above its composer.
        let window = app.windows.matching(identifier: "SceneWindow").firstMatch
        return frame.intersection(window.exists ? window.frame : app.windows.firstMatch.frame)
        #else
        let viewport = frame.intersection(app.frame)
        guard !viewport.isNull, !viewport.isEmpty else { return .zero }

        var top = viewport.minY
        var bottom = viewport.maxY
        let navigationBar = app.navigationBars.firstMatch
        if navigationBar.exists {
            let navigationFrame = navigationBar.frame
            if navigationFrame.intersects(viewport) {
                top = max(top, navigationFrame.maxY)
            }
        }
        let preview = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID
                .gameVariationSharePreview)
            .firstMatch
        let input = app.textFields
            .matching(identifier: SurroundUITestContract.AccessibilityID
                .gameChatInput)
            .firstMatch
        for composerElement in [preview, input] where composerElement.exists {
            bottom = min(bottom, composerElement.frame.minY)
        }
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let keyboardFrame = keyboard.frame
            let gutterX = chatLogGutterX(frame, in: app)
            if !keyboardFrame.isEmpty,
               keyboardFrame.intersects(viewport),
               keyboardFrame.minX <= gutterX, gutterX <= keyboardFrame.maxX {
                bottom = min(bottom, keyboardFrame.minY)
            }
        }
        return CGRect(
            x: viewport.minX, y: top, width: viewport.width,
            height: max(0, bottom - top)
        )
        #endif
    }

    func chatInputHasKeyboardFocus(in app: XCUIApplication) -> Bool {
        #if targetEnvironment(macCatalyst)
        // The debug description includes the surrounding window's focused
        // group. Query the composer itself.
        return app.textFields.matching(NSPredicate(
            format: "identifier == %@ AND hasKeyboardFocus == true",
            SurroundUITestContract.AccessibilityID.gameChatInput
        )).firstMatch.exists
        #else
        let input = app.textFields
            .matching(
                identifier:
                    SurroundUITestContract.AccessibilityID.gameChatInput
            )
            .firstMatch
        return input.exists
            && input.debugDescription.contains("Keyboard Focused")
        #endif
    }

    func softwareKeyboardIsVisible(
        _ keyboard: XCUIElement,
        in app: XCUIApplication
    ) -> Bool {
        guard keyboard.exists else {
            return false
        }
        let frame = keyboard.frame
        let visibleFrame = frame.intersection(app.frame)
        return !frame.isNull
            && visibleFrame.width > 1
            && visibleFrame.height > 1
    }

    private func assertNoSelectedChatItem(
        in chatLog: XCUIElement,
        timeout: TimeInterval,
        file: StaticString,
        line: UInt
    ) {
        let selectedItems = chatLog
            .descendants(matching: .any)
            .matching(NSPredicate(format: "selected == true"))
        // Settling is a duration, not a poll count. Each poll costs one
        // accessibility query plus a fixed run-loop spin, so requiring a fixed
        // number of consecutive clear polls inside a wall-clock deadline makes
        // the outcome depend on how fast the snapshot happens to be: when
        // queries slow down, the count cannot be reached before the deadline
        // and the assertion fails even though nothing is selected. Requiring
        // the selection to stay clear for `settleDuration` still rejects a
        // transient clear during the dismissal animation, but costs the same
        // wall-clock time whatever a query costs.
        let settleDuration: TimeInterval = 0.75
        var clearedAt: Date?
        XCTAssertTrue(
            pollUntil(timeout: timeout + settleDuration) {
                guard !selectedItems.firstMatch.exists else {
                    clearedAt = nil
                    return false
                }
                let firstClear = clearedAt ?? Date()
                clearedAt = firstClear
                return Date().timeIntervalSince(firstClear) >= settleDuration
            },
            "Expected no selected chat line or move after tapping the chat log background.",
            file: file,
            line: line
        )
    }

    private func requiredElement(
        _ identifier: String,
        in app: XCUIApplication,
        matching elementType: XCUIElement.ElementType,
        timeout: TimeInterval,
        file: StaticString,
        line: UInt
    ) -> XCUIElement {
        let element = app
            .descendants(matching: elementType)
            .matching(identifier: identifier)
            .firstMatch
        let appeared = element.waitForExistence(timeout: timeout)
        if !appeared {
            keepHierarchy(of: app, name: "missing \(identifier)")
        }
        XCTAssertTrue(
            appeared,
            "Expected element with identifier \(identifier)",
            file: file,
            line: line
        )
        return element
    }

    func keepHierarchy(
        of app: XCUIApplication,
        name: String
    ) {
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Accessibility hierarchy – \(name)"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    /// `XCTWaiter.wait` plus one direct evaluation when it times out. A
    /// predicate expectation evaluates only while time remains, so on hosted
    /// runners a single accessibility query that stalled for 29 s used up a
    /// 30 s wait although the app had reached the expected state (October
    /// 2026). The final evaluation has no deadline of its own.
    func waitWithFinalCheck(
        for expectations: [XCTNSPredicateExpectation],
        timeout: TimeInterval
    ) -> XCTWaiter.Result {
        let result = waitWithWaiter(for: expectations, timeout: timeout)
        guard result == .timedOut,
              expectations.allSatisfy({ passesDirectCheck($0) })
        else { return result }
        XCTContext.runActivity(named: "A \(Int(timeout)) s wait timed out, but its condition held on a final check") { _ in }
        return .completed
    }

    /// XCTest's waiter on `expectations`, with no look before it and no
    /// check after it. Each evaluation of a predicate is one `look`: the
    /// waiter gets each expectation again with its predicate inside one,
    /// under the same description and for the same object, so an element is
    /// still read in the waiter's safe mode.
    func waitWithWaiter(
        for expectations: [XCTNSPredicateExpectation],
        timeout: TimeInterval
    ) -> XCTWaiter.Result {
        Self.whileWaiting {
            XCTWaiter.wait(for: expectations.map { expectation in
                let predicate = expectation.predicate
                let looking = XCTNSPredicateExpectation(predicate: NSPredicate { object, bindings in
                    Self.look { predicate.evaluate(with: object, substitutionVariables: bindings) }
                }, object: expectation.object)
                looking.expectationDescription = expectation.expectationDescription
                return looking
            }, timeout: timeout)
        }
    }

    /// Evaluates an expectation's predicate once, outside its waiter. The
    /// waiter reads an element's attributes in a safe mode where a missing
    /// element simply does not match; read directly, the same attributes
    /// record a test failure. Anything this check cannot read the waiter's
    /// way does not pass, so the waiter decides.
    func passesDirectCheck(_ expectation: XCTNSPredicateExpectation) -> Bool {
        Self.look {
            let predicate = expectation.predicate
            guard let element = expectation.object as? XCUIElement else {
                return predicate.evaluate(with: expectation.object)
            }
            // Here a block predicate reads its elements outside safe mode.
            if predicate.predicateFormat.hasPrefix("BLOCKPREDICATE") {
                return element.exists && predicate.evaluate(with: element)
            }
            let attributes = DirectCheckAttributes(element)
            return predicate.evaluate(with: attributes) && !attributes.isUnreadable
        }
    }

    func pollUntil(
        timeout: TimeInterval,
        condition: () -> Bool
    ) -> Bool {
        Self.poll(timeout: timeout, until: condition)
    }

    /// Whether the journey suites' waits look before they wait: everywhere
    /// but on the Mac, where the journeys were not run at this pace.
    /// `SURROUND_UI_WAITS` (`TEST_RUNNER_SURROUND_UI_WAITS` for xcodebuild)
    /// overrides this for one run: `xctest` gives XCTest's own waits, to tell
    /// whether a failure comes from the pace, and `look-first` gives the Mac
    /// the new ones.
    static let waitsLookFirst: Bool = {
        switch ProcessInfo.processInfo.environment["SURROUND_UI_WAITS"] {
        case "xctest": return false
        case "look-first": return true
        default: break
        }
        #if targetEnvironment(macCatalyst)
        return false
        #else
        return true
        #endif
    }()

    /// How long a wait that holds at its first look still takes. The
    /// journeys were written against waits that took a second, and lean on a
    /// pause between their steps in more places than can be listed: XCTest
    /// reports the app idle while a bar, a sheet, a popover or the sidebar
    /// is still changing. With no pause, a popover's position was read as
    /// the popover arrived (iPadOS 26.5), a sheet's Done was tapped as the
    /// sheet rose and did nothing, and a Back button was tapped as the next
    /// screen replaced it (iPadOS 18.6). With a quarter second every iPad
    /// journey passed on iPadOS 26.5 and 18.6 (November 2026).
    static let waitSettle: TimeInterval = 0.25

    /// The pause after a wait that held: `waitSettle`, or half a second for
    /// an element seen arriving, which can still be moving into place or not
    /// take a tap yet. On iPadOS 27.2 a tap a fifth of a second after a
    /// profile's About row appeared did nothing.
    static func settle(arrived: Bool) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: arrived ? 2 * waitSettle : waitSettle))
    }

    /// Evaluates `condition` at once, then every quarter second until the
    /// timeout, and once more after it.
    static func poll(
        timeout: TimeInterval,
        until condition: () -> Bool
    ) -> Bool {
        whileWaiting {
            let deadline = Date(timeIntervalSinceNow: timeout)
            repeat {
                if look(condition) {
                    return true
                }
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
            } while Date() < deadline
            return look(condition)
        }
    }

    /// How many of the suite's waits are running, one inside another.
    private static var waitsRunning = 0
    /// XCTest's failures that `record(_:)` left out of the running waits.
    private static var unknownHittability: [String] = []

    /// Runs one of the suite's waits. When XCTest cannot work out a point to
    /// hit on an element, its `isHittable` does two things: it answers no,
    /// and it records a failure of its own, "Failed to determine hittability
    /// of …: Activation point invalid and no suggested hit points based on
    /// element frame", which ends a journey. That happens to an element in
    /// the accessibility tree that is not placed yet. On a hosted iPadOS
    /// 26.5 runner a game's Back button was read while the navigation bar
    /// was still drawing its buttons in, three seconds after the tap that
    /// opened the game, and stood at its place a second later (December
    /// 2026); XCTest's own waiter had recorded the same failure for a
    /// toolbar button on iPadOS 18.6 twice the month before. While a wait
    /// runs, `record(_:)` leaves that one failure out, and the look it came
    /// in decides nothing (`look`), so the wait looks again. The log names
    /// each such read when the wait ends. A hittability read outside a wait
    /// keeps XCTest's failure.
    ///
    /// XCTest's own `XCTExpectFailure` does not fit: with
    /// `continueAfterFailure` off, a failure it matches still ends the test
    /// where it is, and the test counts as an expected failure, so the rest
    /// of the journey goes unrun without a failed test.
    private static func whileWaiting<Result>(_ wait: () -> Result) -> Result {
        waitsRunning += 1
        defer {
            waitsRunning -= 1
            if waitsRunning == 0, !unknownHittability.isEmpty {
                var reads: [(failure: String, count: Int)] = []
                for failure in unknownHittability {
                    if let index = reads.firstIndex(where: { $0.failure == failure }) {
                        reads[index].count += 1
                    } else {
                        reads.append((failure, 1))
                    }
                }
                unknownHittability = []
                for read in reads {
                    let looks = read.count == 1 ? "once; that look" : "\(read.count) times; those looks"
                    XCTContext.runActivity(
                        named: "A wait left out XCTest's failure \(looks) decided nothing: \(read.failure)"
                    ) { _ in }
                }
            }
        }
        return wait()
    }

    /// One look of a wait: whether `condition` holds, as far as XCTest could
    /// tell. XCTest's "no" for an element whose hittability it could not
    /// work out (see `whileWaiting`) is no answer, whichever way the
    /// condition reads it: taken as one, it would at once satisfy a wait
    /// for an element to stop being hittable, such as the wait for a sheet
    /// to cover the Activity bar, although the next read finds the element
    /// hittable. So a look with such a read does not hold, and the wait
    /// looks again, or ends unmet if that was its last look.
    private static func look(_ condition: () -> Bool) -> Bool {
        whileWaiting {
            let unknown = unknownHittability.count
            let holds = condition()
            return holds && unknownHittability.count == unknown
        }
    }

    /// See `whileWaiting`. Every other issue is recorded as it came.
    override func record(_ issue: XCTIssue) {
        let failure = issue.compactDescription
        if Thread.isMainThread, Self.waitsRunning > 0,
           failure.hasPrefix("Failed to determine hittability of "),
           failure.contains("Activation point invalid and no suggested hit points") {
            Self.unknownHittability.append(failure)
            return
        }
        // A failure during a toggle call, XCTest's own in a tap or a query
        // among them, comes after the call's line: XCTest ends the test where
        // the failure is recorded, past every `defer`.
        if Thread.isMainThread {
            writeToggleTiming(result: "issue")
        }
        super.record(issue)
    }

    /// Each test starts with no wait running. A failure that ends a test
    /// inside a wait leaves `whileWaiting` open: XCTest stops the test with
    /// an exception, which passes Swift's `defer`, and the next test runs
    /// in the same process.
    override func invokeTest() {
        Self.waitsRunning = 0
        Self.unknownHittability = []
        super.invokeTest()
    }
}

extension XCUIElement {
    /// Whether the element exists now or comes to within `timeout`:
    /// `waitForExistence(timeout:)` without most of its first second. XCTest
    /// looks for the element about a second after that call and never
    /// sooner, and nearly every wait in the journey suites is for an element
    /// that is already there. On hosted runners that second, here and in
    /// predicate waits, was a quarter of the UI tests' time (November 2026).
    /// Where `waitsLookFirst` holds, this looks at once and then as
    /// `pollUntil` does, and an element it finds gets `settle`'s pause;
    /// elsewhere it is XCTest's wait. The journey suites wait with it; the
    /// capture suites call XCTest's wait themselves.
    func exists(within timeout: TimeInterval) -> Bool {
        guard SurroundUITestCase.waitsLookFirst else { return waitForExistence(timeout: timeout) }
        return XCTContext.runActivity(named: "Waiting \(timeout)s for \(self) to exist") { _ in
            var looks = 0
            let found = SurroundUITestCase.poll(timeout: timeout) {
                looks += 1
                return self.exists
            }
            if found {
                SurroundUITestCase.settle(arrived: looks > 1)
            }
            return found
        }
    }
}

/// An element's attributes for a direct check, each read only when the
/// predicate asks for it. A missing element reads as absent, like the
/// waiter's safe mode. For an existing one, hittability comes from the
/// element as the waiter reads it, and everything else from a snapshot,
/// which throws rather than recording a failure; if that or a key fails,
/// the check is unreadable.
private final class DirectCheckAttributes: NSObject {
    private let element: XCUIElement
    @objc let exists: Bool
    private(set) var isUnreadable = false
    private lazy var snapshot: (any XCUIElementSnapshot)? = {
        guard exists else { return nil }
        do {
            return try element.snapshot()
        } catch {
            isUnreadable = true
            return nil
        }
    }()

    init(_ element: XCUIElement) {
        self.element = element
        exists = element.exists
        super.init()
    }

    @objc var isHittable: Bool { exists && element.isHittable }
    @objc var isSelected: Bool { snapshot?.isSelected ?? false }
    @objc var isEnabled: Bool { snapshot?.isEnabled ?? false }
    @objc var value: Any? { snapshot?.value }
    @objc var label: String? { snapshot?.label }
    @objc var identifier: String? { snapshot?.identifier }
    @objc var placeholderValue: String? { snapshot?.placeholderValue }

    override func value(forUndefinedKey key: String) -> Any? {
        isUnreadable = true
        return nil
    }
}
