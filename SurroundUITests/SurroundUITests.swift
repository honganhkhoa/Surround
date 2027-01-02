//
//  SurroundUITests.swift
//  SurroundUITests
//
//  Created by Anh Khoa Hong on 6/30/20.
//

import XCTest
import UIKit

final class SurroundUITests: SurroundJourneyUITestCase {
    private struct VariationSharingDraft {
        let app: XCUIApplication
        let selectedAnalysisPosition: String
        let parentAnalysisPosition: String
        let sharingTitle: XCUIElement
        let sharingPreview: XCUIElement
        let frozenPreviewValue: String?
        let variationName: String
        let mainBoard: XCUIElement
        let sharedSourceBoardValue: String?
    }

    private enum TextInputFocusMode {
        case acquireWithRetry
        case requireExistingFocus
    }

    private func tapAnalyzeMenuItem(
        _ accessibilityIdentifier: String,
        catalystTitle: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var menuItem = analyzeMenuItem(
            accessibilityIdentifier,
            catalystTitle: catalystTitle,
            in: app,
            file: file,
            line: line
        )
        if !waitUntilHittable(menuItem, timeout: 3) {
            let actionsMenu = app.descendants(matching: .any)
                .matching(
                    identifier:
                        SurroundUITestContract.AccessibilityID
                            .gameAnalyzeActionsMenu
                )
                .firstMatch
            #if targetEnvironment(macCatalyst)
            app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
            if waitUntilHittable(actionsMenu, timeout: 2) {
                activate(actionsMenu)
            }
            #else
            if waitUntilHittable(actionsMenu, timeout: 2) {
                activate(actionsMenu)
                let refreshedItem = unresolvedAnalyzeMenuItem(
                    accessibilityIdentifier,
                    catalystTitle: catalystTitle,
                    in: app
                )
                if !waitUntilHittable(refreshedItem, timeout: 2),
                   waitUntilHittable(actionsMenu, timeout: 2) {
                    activate(actionsMenu)
                }
            }
            #endif
            menuItem = unresolvedAnalyzeMenuItem(
                accessibilityIdentifier,
                catalystTitle: catalystTitle,
                in: app
            )
        }
        if accessibilityIdentifier ==
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare {
            traceAnimationTest("ARM share")
        }
        tap(
            menuItem,
            description: catalystTitle,
            in: app,
            file: file,
            line: line
        )
    }

    private func dismissAnalyzeActionsMenu(
        containing menuItem: XCUIElement,
        in app: XCUIApplication,
        restoring identifiers: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(menuItem.exists, file: file, line: line)
        #if targetEnvironment(macCatalyst)
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        #else
        let dismissButton = app.buttons["Dismiss context menu"].firstMatch
        if dismissButton.exists && dismissButton.isHittable {
            tap(dismissButton, description: "Dismiss Analyze menu", in: app,
                file: file, line: line)
        } else {
            // This runtime exposes the native menu as a collection view, with
            // no dismissal button. Derive an uncovered backdrop point from its
            // observed frame: a fixed point on the board can hit Share instead.
            let menu = app.collectionViews.containing(.button, identifier: menuItem.identifier).firstMatch
            guard menu.exists(within: 3) else {
                keepTextInputHierarchy(menuItem, in: app, reason: "missing Analyze menu surface")
                XCTFail("Expected the native collection containing the Analyze menu item", file: file, line: line)
                return
            }
            // In Split View the application frame can begin at zero even
            // when the menu belongs to the window on the right.
            let host = app.windows.containing(.button, identifier: menuItem.identifier).firstMatch
            let window = host.frame
            let covered = menu.frame.intersection(window)
                .insetBy(dx: -8, dy: -8).intersection(window)
            let clearRegions = [
                CGRect(x: window.minX, y: window.minY, width: window.width,
                       height: max(0, covered.minY - window.minY)),
                CGRect(x: covered.maxX, y: window.minY,
                       width: max(0, window.maxX - covered.maxX), height: window.height),
                CGRect(x: window.minX, y: covered.maxY, width: window.width,
                       height: max(0, window.maxY - covered.maxY)),
                CGRect(x: window.minX, y: window.minY,
                       width: max(0, covered.minX - window.minX), height: window.height),
            ]
            guard !covered.isNull, !covered.isEmpty,
                  let region = clearRegions.filter({ $0.width >= 20 && $0.height >= 20 })
                    .max(by: { $0.width * $0.height < $1.width * $1.height }) else {
                keepTextInputHierarchy(menuItem, in: app, reason: "no Analyze menu dismissal region")
                XCTFail("Expected visible backdrop outside the native Analyze menu", file: file, line: line)
                return
            }
            host.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: region.midX - window.minX,
                                     dy: region.midY - window.minY)).tap()
        }
        #endif
        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: menuItem
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [dismissed], timeout: stateSettleTimeout),
            .completed,
            "Expected the Analyze menu to dismiss without selecting an action.",
            file: file,
            line: line
        )
        for identifier in identifiers {
            element(identifier, in: app, file: file, line: line)
        }
    }

    private func assertAnalyzeMenuSubtitle(
        _ subtitle: String,
        for menuItem: XCUIElement,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        #if targetEnvironment(macCatalyst)
        // AppKit exposes a menu item's subtitle as part of its title.
        if menuItem.title.contains(subtitle) { return }
        #endif
        let combinedMenuItemText = [
            menuItem.identifier,
            menuItem.label,
            String(describing: menuItem.value),
        ].joined(separator: " ")
        if combinedMenuItemText.contains(subtitle) {
            return
        }

        let subtitlePredicate = NSPredicate(
            format: "label CONTAINS %@ OR title CONTAINS %@ OR identifier CONTAINS %@ OR value CONTAINS %@",
            subtitle,
            subtitle,
            subtitle,
            subtitle
        )
        let subtitleElement = menuItem.descendants(matching: .any)
            .matching(subtitlePredicate)
            .firstMatch
        let appeared = subtitleElement.exists(within: 10)
        if !appeared {
            let hierarchy = XCTAttachment(
                string: """
                Menu item:
                \(menuItem.debugDescription)

                Application hierarchy:
                \(app.debugDescription)
                """
            )
            hierarchy.name =
                "Accessibility hierarchy – missing menu subtitle \(subtitle)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertTrue(
            appeared,
            "Expected menu subtitle \(subtitle)",
            file: file,
            line: line
        )
    }

    private func tapAnalyzeDeleteConfirmation(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        #if targetEnvironment(macCatalyst)
        let confirmationButton = app.sheets
            .buttons
            .matching(NSPredicate(format: "title == %@ OR identifier == %@", "Delete branch", "Delete branch"))
            .firstMatch
        let appeared = confirmationButton.exists(within: 10)
        if !appeared {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name =
                "Accessibility hierarchy – missing Delete branch confirmation"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertTrue(
            appeared,
            "Expected the Delete branch confirmation button",
            file: file,
            line: line
        )
        click(confirmationButton, name: "Delete branch confirmation", file: file, line: line)
        #else
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeConfirmDelete,
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        #endif
    }

    private func tapChatChannel(
        _ accessibilityIdentifier: String,
        catalystTitle: String,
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
            analyzeMenuItem(
                accessibilityIdentifier,
                catalystTitle: catalystTitle,
                in: app,
                file: file,
                line: line
            ),
            description: catalystTitle,
            in: app,
            file: file,
            line: line
        )
    }

    private func analysisViewportFrame(
        _ analysisTree: XCUIElement,
        in app: XCUIApplication
    ) -> CGRect? {
        let interactionPoint = CGVector(dx: 0.5, dy: 0.5)
        let ancestorScrollViews = app.scrollViews.containing(
            .scrollView,
            identifier: SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll
        ).allElementsBoundByIndex
        #if targetEnvironment(macCatalyst)
        // Catalyst reports screen coordinates for the tree, but no frame
        // for the application. Clip to the actual game window.
        let windowFrame = mainWindow(app).frame
        #else
        let windowFrame = app.frame
        #endif
        let frames = [windowFrame, analysisTree.frame]
            + ancestorScrollViews.map { $0.frame }
        var viewport = CGRect.infinite
        for frame in frames {
            guard let frame = validInteractionFrame(
                frame,
                interactionPoint: interactionPoint
            ) else { return nil }
            viewport = viewport.intersection(frame)
        }
        return validInteractionFrame(viewport, interactionPoint: interactionPoint)
    }

    private func analysisPositionIsFullyVisible(
        _ frame: CGRect,
        in viewport: CGRect?
    ) -> Bool {
        guard let frame = validInteractionFrame(
            frame,
            interactionPoint: CGVector(dx: 0.5, dy: 0.5)
        ), let viewport else { return false }
        return viewport.insetBy(dx: 4, dy: 4).contains(frame)
    }

    private func revealAnalysisPosition(
        _ identifier: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement? {
        let target = app.buttons
            .matching(identifier: identifier)
            .firstMatch
        let analysisTree = element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll,
            in: app,
            matching: .scrollView,
            file: file,
            line: line
        )

        for attempt in 0...10 {
            var targetExists = target.exists
            var targetFrame = targetExists ? target.frame : .null
            var viewport = analysisViewportFrame(analysisTree, in: app)
            if analysisPositionIsFullyVisible(targetFrame, in: viewport) {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                targetExists = target.exists
                targetFrame = targetExists ? target.frame : .null
                viewport = analysisViewportFrame(analysisTree, in: app)
                if analysisPositionIsFullyVisible(targetFrame, in: viewport) {
                    return target
                }
            }

            guard attempt < 10, let viewport else { break }

            let interactionPoint = CGVector(dx: 0.5, dy: 0.5)
            // A tree scrolls along moves and across branches. Choose the
            // clipped dimension of this node, not just the tree's main axis.
            let scrollAxis: ScrollRevealAxis
            if targetExists {
                scrollAxis = targetFrame.minY < viewport.minY + 4
                    || targetFrame.maxY > viewport.maxY - 4 ? .vertical : .horizontal
            } else {
                scrollAxis = viewport.height > viewport.width ? .vertical : .horizontal
            }
            guard dragScrollView(
                analysisTree,
                axis: scrollAxis,
                targetFrame: targetExists
                    ? validInteractionFrame(
                        targetFrame,
                        interactionPoint: interactionPoint
                    ) : nil,
                containerFrame: viewport,
                interactionPoint: interactionPoint,
                dragStartPoint: CGPoint(x: viewport.midX, y: viewport.midY)
            ) else { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }

        keepInteractionHierarchy(
            target,
            container: analysisTree,
            in: app,
            reason: "unable to reveal analysis position \(identifier)"
        )
        keepScreenshot("Unable to fully reveal analysis position \(identifier)", in: app)
        XCTFail(
            "Expected analysis position \(identifier) to become fully visible",
            file: file,
            line: line
        )
        return nil
    }

    private func tapAnalysisPosition(
        _ identifier: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var lastTarget: XCUIElement?
        for attempt in 0..<2 {
            // XCTest can throw while computing a hit point for a node at the
            // clipped tree edge. Reveal its complete frame and activate its
            // center, then require the same real, stable selection as before.
            guard let target = revealAnalysisPosition(
                identifier,
                in: app,
                file: file,
                line: line
            ) else { return }
            lastTarget = target
            XCTContext.runActivity(
                named: "Select fully visible analysis position \(identifier), attempt \(attempt + 1)"
            ) { _ in
                activate(target, at: CGVector(dx: 0.5, dy: 0.5))
            }
            if waitForStableSelection(of: target, timeout: 5) {
                return
            }
        }

        let target = lastTarget ?? app.buttons
            .matching(identifier: identifier)
            .firstMatch
        let analysisTree = app.scrollViews
            .matching(
                identifier:
                    SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll
            )
            .firstMatch
        keepInteractionHierarchy(
            target,
            container: analysisTree,
            in: app,
            reason: "analysis selection did not settle for \(identifier)"
        )
        keepScreenshot("Analysis selection did not settle for \(identifier)", in: app)
        XCTFail(
            "Expected analysis position \(identifier) to remain selected",
            file: file,
            line: line
        )
    }

    private func waitForStableSelection(
        of element: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == true"),
            object: element
        )
        guard waitWithFinalCheck(for: [selected], timeout: timeout) == .completed else {
            return false
        }

        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        return element.exists && element.isSelected
    }

    private func enterText(
        _ text: String,
        into textField: XCUIElement,
        in app: XCUIApplication,
        focusMode: TextInputFocusMode = .acquireWithRetry,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var currentTextField = focusChatInput(
            textField,
            in: app,
            mode: focusMode,
            file: file,
            line: line
        )
        currentTextField.typeText(text)

        var observedValue: String?
        var observedDescription = "not read"
        var observationDuration: TimeInterval = 0
        func observeCurrentValue() -> Bool {
            let started = ProcessInfo.processInfo.systemUptime
            let rawValue = currentTextField.value
            observationDuration = ProcessInfo.processInfo.systemUptime - started
            observedValue = rawValue as? String
            observedDescription = observedValue?.debugDescription
                ?? "nil or non-string: \(String(describing: rawValue))"
            return observedValue == text
        }

        var completed = waitForValue(text, in: currentTextField, timeout: 2)
        if !completed {
            // A slow accessibility lookup can outlast the predicate deadline
            // even when it returns the exact value. A stale empty or partial
            // value can also precede delivery of the original typing request.
            // Observe that request without submitting duplicate input.
            currentTextField = resolvedChatInput(in: app)
            completed = observeCurrentValue()
            if !completed {
                completed = waitForValue(text, in: currentTextField, timeout: 5)
                if !completed {
                    currentTextField = resolvedChatInput(in: app)
                    completed = observeCurrentValue()
                }
            }
        }
        if !completed {
            keepTextInputHierarchy(
                currentTextField,
                in: app,
                reason: "incomplete chat composer input"
            )
        }
        XCTAssertTrue(
            completed,
            "Expected the chat composer value to become \(text.debugDescription); observed value: \(observedDescription), read duration: \(observationDuration)s",
            file: file,
            line: line
        )
    }

    private func focusChatInput(
        _ textField: XCUIElement,
        in app: XCUIApplication,
        mode: TextInputFocusMode,
        file: StaticString,
        line: UInt
    ) -> XCUIElement {
        #if targetEnvironment(macCatalyst)
        if mode == .acquireWithRetry {
            tap(
                textField,
                description:
                    SurroundUITestContract.AccessibilityID.gameChatInput,
                in: app,
                file: file,
                line: line
            )
        }
        return textField
        #else
        switch mode {
        case .requireExistingFocus:
            if waitForChatInputFocus(in: app, timeout: 10) {
                return resolvedChatInput(in: app)
            }
        case .acquireWithRetry:
            if chatInputHasKeyboardFocus(in: app) {
                return resolvedChatInput(in: app)
            }
            for _ in 0..<2 {
                let currentTextField = resolvedChatInput(in: app)
                focusChatInputAtTrailingEdgeIfNeeded(
                    currentTextField,
                    in: app,
                    file: file,
                    line: line
                )
                if waitForChatInputFocus(in: app, timeout: 3) {
                    return resolvedChatInput(in: app)
                }
            }
        }

        keepTextInputHierarchy(
            textField,
            in: app,
            reason: "chat composer not focused"
        )
        XCTFail(
            "Expected the chat composer to accept keyboard input",
            file: file,
            line: line
        )
        return textField
        #endif
    }

    private func focusChatInputAtTrailingEdgeIfNeeded(
        _ textField: XCUIElement,
        in app: XCUIApplication,
        file: StaticString,
        line: UInt
    ) {
        let existingValue = textField.value as? String ?? ""
        guard !existingValue.isEmpty else {
            tap(
                textField,
                description:
                    SurroundUITestContract.AccessibilityID.gameChatInput,
                in: app,
                file: file,
                line: line
            )
            return
        }

        let isHittable = waitUntilHittable(textField, timeout: 10)
        if !isHittable {
            keepTextInputHierarchy(
                textField,
                in: app,
                reason: "nonempty chat composer not hittable for refocus"
            )
        }
        XCTAssertTrue(
            isHittable,
            "Expected the chat composer to be hittable for refocus",
            file: file,
            line: line
        )
        guard isHittable else {
            return
        }

        // Refocus at the trailing edge to keep the insertion point after any
        // existing text.
        activate(textField, at: CGVector(dx: 0.98, dy: 0.5))
    }

    private func resolvedChatInput(in app: XCUIApplication) -> XCUIElement {
        app.textFields
            .matching(
                identifier:
                    SurroundUITestContract.AccessibilityID.gameChatInput
            )
            .firstMatch
    }

    private func waitForChatInputFocus(
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> Bool {
        pollUntil(timeout: timeout) { chatInputHasKeyboardFocus(in: app) }
    }

    private func focusSharedVariationInput(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let textField = element(
            SurroundUITestContract.AccessibilityID.gameChatInput,
            in: app,
            matching: .textField,
            file: file,
            line: line
        )
        return focusChatInput(
            textField,
            in: app,
            mode: .requireExistingFocus,
            file: file,
            line: line
        )
    }

    private func beginVariationSharingDraft(
        named variationName: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> VariationSharingDraft {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
        ], orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft)
        let selectedAnalysisPosition =
            SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
                baseMoveNumber:
                    SurroundUITestContract.screenshotAnalysisBaseMoveNumber,
                movePath:
                    SurroundUITestContract.screenshotAnalysisSelectedMovePath
            )
        let parentAnalysisPosition =
            SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
                baseMoveNumber:
                    SurroundUITestContract.screenshotAnalysisBaseMoveNumber,
                movePath: Array(
                    SurroundUITestContract.screenshotAnalysisSelectedMovePath
                        .dropLast()
                )
            )

        tapAnalysisPosition(
            selectedAnalysisPosition,
            in: app,
            file: file,
            line: line
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app,
            file: file,
            line: line
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
            catalystTitle: "Share variation in chat",
            in: app,
            file: file,
            line: line
        )
        let variationNameInput = focusSharedVariationInput(
            in: app,
            file: file,
            line: line
        )
        let sharingTitle = element(
            SurroundUITestContract.AccessibilityID.gameVariationShareStatus,
            in: app,
            file: file,
            line: line
        )
        XCTAssertEqual(
            sharingTitle.label,
            "Sharing variation",
            file: file,
            line: line
        )
        let sharingPreview = element(
            SurroundUITestContract.AccessibilityID.gameVariationSharePreview,
            in: app,
            file: file,
            line: line
        )
        XCTAssertEqual(
            sharingPreview.frame.width,
            120,
            accuracy: 4,
            file: file,
            line: line
        )
        XCTAssertEqual(
            sharingPreview.frame.height,
            120,
            accuracy: 4,
            file: file,
            line: line
        )
        let frozenPreviewValue = sharingPreview.value as? String
        XCTAssertNotNil(frozenPreviewValue, file: file, line: line)
        enterText(
            variationName,
            into: variationNameInput,
            in: app,
            focusMode: .requireExistingFocus,
            file: file,
            line: line
        )
        dismissSoftwareKeyboardIfNeeded(in: app)
        let mainBoard = element(
            SurroundUITestContract.AccessibilityID.gameBoard,
            in: app,
            file: file,
            line: line
        )
        let sharedSourceBoardValue = mainBoard.value as? String
        XCTAssertNotNil(sharedSourceBoardValue, file: file, line: line)

        return VariationSharingDraft(
            app: app,
            selectedAnalysisPosition: selectedAnalysisPosition,
            parentAnalysisPosition: parentAnalysisPosition,
            sharingTitle: sharingTitle,
            sharingPreview: sharingPreview,
            frozenPreviewValue: frozenPreviewValue,
            variationName: variationName,
            mainBoard: mainBoard,
            sharedSourceBoardValue: sharedSourceBoardValue
        )
    }

    private func assertVariationSharingDraftIsIntact(
        _ draft: VariationSharingDraft,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(
            draft.sharingTitle.exists,
            "Expected Variation sharing to remain active.",
            file: file,
            line: line
        )
        XCTAssertEqual(
            draft.sharingPreview.value as? String,
            draft.frozenPreviewValue,
            "Expected the composer preview to remain frozen.",
            file: file,
            line: line
        )
        XCTAssertEqual(
            element(
                SurroundUITestContract.AccessibilityID.gameChatInput,
                in: draft.app,
                matching: .textField,
                file: file,
                line: line
            ).value as? String,
            draft.variationName,
            "Expected the draft variation name to be preserved.",
            file: file,
            line: line
        )
    }

    private func assertQuickMatchToggle(
        _ identifier: String,
        isOn: Bool,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let toggle: XCUIElement
        #if targetEnvironment(macCatalyst)
        toggle = element(identifier, in: app, file: file, line: line)
        #else
        if identifier == SurroundUITestContract.AccessibilityID
            .quickMatchStrictHandicap {
            guard let revealedSwitch = revealQuickMatchSwitch(
                identifier,
                in: app,
                file: file,
                line: line
            ) else { return }
            toggle = revealedSwitch
        } else {
            toggle = element(identifier, in: app, file: file, line: line)
        }
        #endif
        XCTAssertTrue(
            waitForValue(isOn ? "1" : "0", in: toggle, timeout: stateSettleTimeout),
            "Expected \(identifier) to be \(isOn ? "on" : "off")",
            file: file,
            line: line
        )
    }

    private func revealQuickMatchSwitch(
        _ identifier: String,
        in app: XCUIApplication,
        file: StaticString,
        line: UInt
    ) -> XCUIElement? {
        let target = element(identifier, in: app, file: file, line: line)
        let scroll = element(
            SurroundUITestContract.AccessibilityID.quickMatchScroll,
            in: app,
            matching: .scrollView,
            file: file,
            line: line
        )
        let center = CGVector(dx: 0.5, dy: 0.5)
        for attempt in 0...10 {
            guard let scrollFrame = validInteractionFrame(
                scroll.frame,
                interactionPoint: center
            ), let appFrame = validInteractionFrame(
                app.frame,
                interactionPoint: center
            ) else { break }
            guard let viewport = validInteractionFrame(
                scrollFrame.intersection(appFrame),
                interactionPoint: center
            ), viewport.width > 8, viewport.height > 16,
               target.exists,
               let targetFrame = validInteractionFrame(
                target.frame,
                interactionPoint: center
               ) else { break }
            if viewport.insetBy(dx: 0, dy: 8).contains(targetFrame) {
                // Inspect the native value without requiring a disabled switch
                // to accept interaction or changing the restored criteria.
                return element(
                    identifier,
                    in: app,
                    matching: .switch,
                    file: file,
                    line: line
                )
            }
            guard attempt < 10 else { break }
            guard dragScrollView(
                scroll,
                axis: .vertical,
                targetFrame: targetFrame,
                containerFrame: viewport,
                interactionPoint: center,
                dragStartPoint: CGPoint(x: viewport.midX, y: viewport.midY)
            ) else { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        keepInteractionHierarchy(
            target,
            container: scroll,
            in: app,
            reason: "unable to reveal Quick Match switch \(identifier)"
        )
        XCTFail(
            "Expected Quick Match switch \(identifier) inside its visible viewport",
            file: file,
            line: line
        )
        return nil
    }

    private func openQuickMatchAdvanced(in app: XCUIApplication) {
        let advanced = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.quickMatchAdvanced,
            in: app,
            matching: .button
        )
        scrollIntoTappableArea(advanced, in: app)
        let clockSystem = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.quickMatchClockSystem)
            .firstMatch
        // A quick tab round-trip can preserve the disclosure state. Only tap
        // when its content is absent, so this helper never closes Advanced.
        if !clockSystem.exists {
            tap(advanced, description: "Quick Match advanced settings", in: app)
        }
        XCTAssertTrue(
            clockSystem.exists(within: 10),
            "Expected Quick Match advanced settings to be expanded."
        )
    }

    private func selectQuickMatchCorrespondence(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement? {
        let correspondence = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTab("correspondence"),
            in: app,
            matching: .button,
            file: file,
            line: line
        )
        scrollIntoTappableArea(correspondence, in: app)
        let realtime = app.buttons.matching(identifier:
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTab("live")
        ).firstMatch
        let gameCount = app.steppers.matching(identifier:
            SurroundUITestContract.AccessibilityID.quickMatchGameCount
        ).firstMatch

        func observeSelection() -> (
            correspondenceSelected: Bool, realtimeSelected: Bool,
            gameCountExists: Bool, enabled: Bool, hittable: Bool, frame: CGRect
        ) {
            let exists = correspondence.exists
            return (
                exists && correspondence.isSelected,
                realtime.exists && realtime.isSelected,
                gameCount.exists,
                exists && correspondence.isEnabled,
                exists && correspondence.isHittable,
                exists ? correspondence.frame : .zero
            )
        }

        // This is setup for the pending-submission journey. Keep the separate
        // correspondence journey's single-tap selection assertions unchanged.
        for attempt in 1...2 {
            // Re-observe after any diagnostic capture, which can itself take
            // time. Never retry based only on the earlier failed wait.
            let before = observeSelection()
            if before.correspondenceSelected && before.gameCountExists {
                return gameCount
            }
            guard !before.correspondenceSelected && before.realtimeSelected
                    && before.enabled && before.hittable else {
                let hierarchy = XCTAttachment(string: """
                    Captured selection before attempt \(attempt): \(before)
                    Application hierarchy:
                    \(app.debugDescription)
                    """)
                hierarchy.name = "Quick Match – correspondence selection unavailable"
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
                keepScreenshot("Quick Match – correspondence selection unavailable", in: app)
                XCTFail("Cannot select Correspondence from observed state: \(before)", file: file, line: line)
                return nil
            }

            activate(correspondence)
            let ready = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    correspondence.isSelected && gameCount.exists
                },
                object: nil
            )
            _ = waitWithFinalCheck(for: [ready], timeout: 10)
            // An accessibility query can outlast the waiter's deadline even
            // when the transition succeeded. Accept the fresh exact state.
            let after = observeSelection()
            if after.correspondenceSelected && after.gameCountExists {
                return gameCount
            }

            let hierarchy = XCTAttachment(string: """
                Captured selection after attempt \(attempt): \(after)
                Application hierarchy:
                \(app.debugDescription)
                """)
            hierarchy.name = "Quick Match – correspondence selection attempt \(attempt)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            keepScreenshot("Quick Match – correspondence selection attempt \(attempt)", in: app)

            // Selecting a segment is idempotent. Retry only a confirmed missed
            // selection; a selected tab without its Stepper must still fail.
            guard attempt == 1, !after.correspondenceSelected,
                  after.realtimeSelected, after.enabled, after.hittable else {
                XCTFail("Expected selected Correspondence and its game-count Stepper; observed: \(after)", file: file, line: line)
                return nil
            }
        }
        return nil
    }

    private func keepTextInputHierarchy(
        _ textField: XCUIElement,
        in app: XCUIApplication,
        reason: String
    ) {
        let hierarchy = XCTAttachment(
            string: """
            Element:
            \(textField.debugDescription)

            Application hierarchy:
            \(app.debugDescription)
            """
        )
        hierarchy.name = "Accessibility hierarchy – \(reason)"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    func testPrivateMessageProfileEntriesPreserveConversationDraft() {
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.messagesInbox.rawValue,
        ], orientation: phone ? .portrait : .landscapeLeft)
        let peerID = 765_826
        let rowID = SurroundUITestContract.AccessibilityID.privateMessageRow(peerID)
        let toolbarID = SurroundUITestContract.AccessibilityID.profileMessageToolbarEntry(peerID)
        let row = element(rowID, in: app)
        tap(openProfileContextMenu(
            for: row,
            expecting: SurroundUITestContract.AccessibilityID.profileMessageMenuEntry(peerID),
            in: app
        ), description: "View the message-list peer's profile", in: app)
        assertLoadedProfile(named: "hakhoa", in: app)

        tap(SurroundUITestContract.AccessibilityID.profileMessage, in: app)
        element(SurroundUITestContract.AccessibilityID.profileConversation, in: app)
        tap(toolbarID, in: app, matching: .button)
        assertLoadedProfile(named: "hakhoa", in: app)
        // The toolbar must return to the existing profile, whose Back still
        // reaches the inbox, rather than growing profile/conversation loops.
        navigateBackFromPlayerProfile(in: app)
        element(SurroundUITestContract.AccessibilityID.screenMessages, in: app)

        tap(rowID, in: app)
        let composer = element(SurroundUITestContract.AccessibilityID.privateMessageComposer, in: app, matching: .textField)
        let draft = "Keep this private message draft"
        tap(composer, description: "Private-message composer", in: app)
        composer.typeText(draft)
        XCTAssertTrue(waitForValue(draft, in: composer, timeout: 10))
        keepScreenshot("Private message – unsent draft and profile toolbar", in: app)
        tap(toolbarID, in: app, matching: .button)
        assertLoadedProfile(named: "hakhoa", in: app)
        navigateBackFromPlayerProfile(in: app)
        XCTAssertTrue(waitForValue(draft, in: composer, timeout: 10),
                      "Back from the toolbar profile must retain the unsent draft.")

        tap(toolbarID, in: app, matching: .button)
        assertLoadedProfile(named: "hakhoa", in: app)
        tap(SurroundUITestContract.AccessibilityID.profileMessage, in: app)
        XCTAssertTrue(waitForValue(draft, in: composer, timeout: 10),
                      "Message must reuse the existing conversation and its unsent draft.")
        let navigationBar = app.navigationBars["hakhoa"].firstMatch
        let identifiedBack = navigationBar.buttons.matching(identifier: "BackButton").firstMatch
        let back = identifiedBack.exists ? identifiedBack : navigationBar.buttons.firstMatch
        tap(back, description: "Return from Profile's conversation to the peer Profile", in: app)
        assertLoadedProfile(named: "hakhoa", in: app)
        navigateBackFromPlayerProfile(in: app)
        let retainedComposer = element(SurroundUITestContract.AccessibilityID.privateMessageComposer,
                                       in: app, matching: .textField)
        XCTAssertTrue(waitUntilHittable(retainedComposer, timeout: 10),
                      "Profile Back must restore the retained Messages conversation.")
        XCTAssertTrue(waitForValue(draft, in: retainedComposer, timeout: 10),
                      "Both Back actions must preserve the exact original unsent draft.")
        XCTAssertTrue(element(toolbarID, in: app, matching: .button).label.contains("hakhoa"),
                      "The restored Messages conversation must still belong to the original peer.")
        keepScreenshot("Private message – Profile Back restores peer and exact draft", in: app)

        // An iPad keeps the inbox beside the conversation. On the phone,
        // one more Back must reach that inbox, without another profile.
        if phone {
            guard let inbox = visibleBack(
                NSPredicate(format: "identifier == %@ OR label IN %@", "BackButton", ["Back", "Messages"]),
                in: app, description: "Back to Messages"
            ) else { return }
            tap(inbox, description: "Return from the retained conversation to Messages", in: app)
        }
        element(SurroundUITestContract.AccessibilityID.screenMessages, in: app)
        element(rowID, in: app)
    }

    func testMessagesNavigationIsHiddenWhenSignedOut() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.welcome.rawValue,
        ], orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        let signIn = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Sign in to your OGS account")).firstMatch
        XCTAssertTrue(signIn.exists(within: 10))

        // Exercise the main navigation so a collapsed sidebar cannot hide an
        // incorrectly exposed account destination from this assertion.
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationPublicGames, in: app)
        element(SurroundUITestContract.AccessibilityID.screenPublicGames, in: app)
        let sidebar = app.buttons["Toggle sidebar"].firstMatch
        let home = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.navigationHome).firstMatch
        if !home.isHittable && sidebar.exists && sidebar.isHittable {
            tap(sidebar, description: "Show signed-out navigation", in: app)
        }
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.navigationMessages).firstMatch.exists)
        XCTAssertFalse(app.tabBars.buttons["Messages"].exists)
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationHome, in: app)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
    }

    #if !targetEnvironment(macCatalyst)
    func testAdvancedTimePreservesPeriodsAndShowsTheEstimatedBoardSpeed() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            Contract.compatibilityScreenshotLaunchArgument, Contract.compatibilitySceneLaunchArgument,
            Contract.CompatibilityScene.advancedTime.rawValue,
        ], orientation: .portrait, language: "en")

        let periods = element(id.timePeriods, in: app, matching: .stepper)
        let before = periods.value as? String
        tap(periods.buttons[id.timePeriods + "-Increment"], description: "Add a period", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { periods.value as? String != before })
        guard let changed = periods.value as? String else {
            return XCTFail("The period count should be readable.")
        }
        let japanese = app.buttons["Japanese Byo-Yomi"].firstMatch
        let fischer = app.buttons["Fischer"].firstMatch
        tap(japanese, description: "Select the same edited clock", in: app)
        XCTAssertTrue(japanese.isSelected)
        XCTAssertEqual(periods.value as? String, changed)
        tap(fischer, description: "Compare the live Fischer clock", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { !periods.exists })
        tap(japanese, description: "Return to the edited clock", in: app)
        XCTAssertTrue(waitForValue(changed, in: periods, timeout: 5))
        keepScreenshot("Advanced time – periods retained after changing systems", in: app)

        let blitz = app.switches["Blitz"].firstMatch
        setSwitch(blitz, to: "1", description: "Use Blitz")
        XCTAssertTrue(waitForValue("1", in: blitz, timeout: 5))
        tap(fischer, description: "Compare the default Blitz Fischer clock", in: app)
        let estimate = element(id.customGameEstimatedSpeed, in: app)
        XCTAssertTrue(estimate.label.localizedCaseInsensitiveContains("live"), estimate.label)
        keepScreenshot("Advanced time – expected speed on this board", in: app)
        tap(japanese, description: "Choose a clock within the Blitz range", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { !estimate.exists })
    }

    func testCustomGameKeepsColorAndKomiWhenReturningFromAdvancedRules() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            Contract.compatibilityScreenshotLaunchArgument, Contract.compatibilitySceneLaunchArgument,
            Contract.CompatibilityScene.customGame.rawValue,
        ], orientation: .portrait, language: "en")
        element(id.screenCustomGame, in: app)

        func toggle(_ identifier: String, to value: String) {
            let control = element(identifier, in: app, matching: .switch)
            scrollIntoTappableArea(control, in: app)
            setSwitch(control, to: value, description: identifier)
            XCTAssertTrue(waitForValue(value, in: control, timeout: 5))
        }
        func openRules() {
            let rules = app.buttons["Advanced rules settings"].firstMatch
            XCTAssertTrue(rules.exists(within: 10))
            scrollIntoTappableArea(rules, in: app)
            tap(rules, description: "Open Advanced Rules", in: app)
            XCTAssertTrue(app.navigationBars["Advanced rules settings"].exists(within: 10))
        }
        func back() {
            let bar = app.navigationBars["Advanced rules settings"].firstMatch
            let button = bar.buttons.matching(identifier: "BackButton").firstMatch
            tap(button.exists ? button : bar.buttons.firstMatch, description: "Return to the form", in: app)
            element(id.screenCustomGame, in: app)
        }

        toggle(id.customGameRanked, to: "0")
        toggle(id.customGameAutoColor, to: "0")
        let colors = element(id.customGameColor, in: app, matching: .segmentedControl)
        scrollIntoTappableArea(colors, in: app)
        tap(colors.buttons["Random"], description: "Choose a random color", in: app)
        XCTAssertTrue(colors.buttons["Random"].isSelected)
        tap(colors.buttons["White"], description: "Choose White", in: app)

        openRules()
        toggle(id.rulesStandardKomi, to: "0")
        let komi = element(id.rulesKomi, in: app, matching: .stepper)
        let before = komi.value as? String
        tap(komi.buttons[id.rulesKomi + "-Increment"], description: "Add half a point", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { komi.value as? String != before })
        let adjusted = komi.value as? String
        XCTAssertNotNil(adjusted)
        back()
        XCTAssertTrue(colors.buttons["White"].isSelected)
        openRules()
        XCTAssertTrue(waitForValue("0", in: element(id.rulesStandardKomi, in: app, matching: .switch), timeout: 5))
        XCTAssertEqual(element(id.rulesKomi, in: app, matching: .stepper).value as? String, adjusted)
        keepScreenshot("Custom komi after reopening Advanced Rules", in: app)
        toggle(id.rulesStandardKomi, to: "1")
        XCTAssertFalse(komi.exists)
        back()
    }
    #endif

    #if !targetEnvironment(macCatalyst)
    func testPreferredSettingRemovalAsksFirstAndKeepsUnconfirmedSettings() {
        let id = SurroundUITestContract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.preferredSettings.rawValue,
        ], orientation: .portrait)
        element(id.screenPreferredSettings, in: app)
        let trash = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", id.preferredSetting(0), "Remove preferred setting"
        )).firstMatch
        let confirmation = app.alerts["Remove this preferred setting?"].firstMatch
        func askToRemove() {
            XCTAssertTrue(trash.exists(within: 5))
            scrollIntoTappableArea(trash, in: app)
            tap(trash, description: "Request removal of the first setup", in: app)
            XCTAssertTrue(confirmation.exists(within: 5))
            XCTAssertTrue(confirmation.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "Live 9×9")
            ).firstMatch.exists)
        }
        askToRemove()
        tap(confirmation.buttons["Cancel"], description: "Keep this setting", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { !confirmation.exists && trash.isHittable })
        askToRemove()
        keepScreenshot("Preferred Settings – confirm removal of one setup", in: app)
        // This fixture has no authenticated storage socket. A rejected write
        // leaves the list intact and the action available for another try.
        tap(confirmation.buttons["Remove"], description: "Confirm removal in the offline fixture", in: app)
        let problem = app.alerts["Couldn’t update preferred settings"].firstMatch
        XCTAssertTrue(problem.exists(within: 5))
        tap(problem.buttons["OK"], description: "Acknowledge failure", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { trash.isEnabled && trash.isHittable })
        XCTAssertTrue(app.buttons.matching(identifier: id.preferredSetting(1)).firstMatch.exists)
    }
    #endif

    func testPreferredSettingEditorRetainsRulesAcrossNavigation() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.preferredSettings.rawValue,
        ], orientation: .portrait)
        element(SurroundUITestContract.AccessibilityID.screenPreferredSettings, in: app)
        let edit = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@",
            SurroundUITestContract.AccessibilityID.preferredSetting(0), "Edit preferred setting"
        )).firstMatch
        XCTAssertTrue(edit.exists(within: 10))
        scrollIntoTappableArea(edit, in: app)
        tap(edit, description: "Edit the first preferred setting", in: app)
        XCTAssertTrue(app.navigationBars["Edit preferred setting"].exists(within: 10))
        let editor = element(SurroundUITestContract.AccessibilityID.screenCustomGame, in: app, matching: .scrollView)
        #if !targetEnvironment(macCatalyst)
        if editor.frame.width >= 720 {
            let id = SurroundUITestContract.AccessibilityID.self
            let board = element(id.customGameBoardSize, in: app, matching: .segmentedControl)
            let speed = element(id.customGameSpeed, in: app, matching: .segmentedControl)
            let first = board.frame
            let second = speed.frame
            XCTAssertFalse(first.isEmpty || second.isEmpty)
            XCTAssertLessThan(first.maxX, second.minX)
            XCTAssertTrue(first.minY < second.maxY && second.minY < first.maxY,
                          "The board and time controls should share a row in a wide editor.")
            keepScreenshot("Preferred setting – board and clock together", in: app)
        }
        #endif

        let advancedRules = app.buttons["Advanced rules settings"].firstMatch
        XCTAssertTrue(advancedRules.exists(within: 10))
        scrollIntoTappableArea(advancedRules, in: app)
        tap(advancedRules, description: "Open advanced rules from the setting editor", in: app)
        XCTAssertTrue(app.navigationBars["Advanced rules settings"].exists(within: 10))
        // The preferred-setting fixture starts with Japanese rules. AGA also
        // changes the editor from its two-option picker to the rule-name link.
        tap(app.buttons["AGA"].firstMatch, description: "Choose AGA rules", in: app)

        func navigateBack(from title: String) {
            let bar = app.navigationBars[title].firstMatch
            XCTAssertTrue(bar.exists(within: 10))
            let identifiedBack = bar.buttons.matching(identifier: "BackButton").firstMatch
            tap(identifiedBack.exists ? identifiedBack : bar.buttons.firstMatch,
                description: "Back from \(title)", in: app)
        }

        navigateBack(from: "Advanced rules settings")
        XCTAssertTrue(app.navigationBars["Edit preferred setting"].exists(within: 10))
        let retainedRule = editor.buttons.matching(NSPredicate(
            format: "label == %@ OR label BEGINSWITH %@", "AGA", "AGA "
        )).firstMatch
        XCTAssertTrue(retainedRule.exists(within: 10),
                      "Returning from Advanced rules must preserve the existing editor draft's rule.")
        keepScreenshot("Preferred setting – edited rule retained after Back", in: app)

        #if !targetEnvironment(macCatalyst)
        let save = app.navigationBars["Edit preferred setting"].buttons["Save"].firstMatch
        tap(save, description: "Try a save with no authenticated storage socket", in: app)
        let problem = app.alerts["Couldn’t update preferred settings"].firstMatch
        XCTAssertTrue(problem.exists(within: 5))
        keepScreenshot("Preferred setting – offline save keeps the draft", in: app)
        tap(problem.buttons["OK"], description: "Dismiss the offline warning", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { save.exists && save.isEnabled && save.isHittable })
        XCTAssertTrue(retainedRule.exists, "The unsaved changes should still be in the editor.")
        #endif

        navigateBack(from: "Edit preferred setting")
        element(SurroundUITestContract.AccessibilityID.screenPreferredSettings, in: app)
        XCTAssertTrue(edit.exists(within: 10))
        let add = app.navigationBars.buttons.matching(NSPredicate(
            format: "label == %@ OR label == %@ OR identifier == %@", "Add", "plus", "plus"
        )).firstMatch
        tap(add, description: "Add a new preferred setting", in: app)
        XCTAssertTrue(app.navigationBars["New preferred setting"].exists(within: 10))
        element(SurroundUITestContract.AccessibilityID.screenCustomGame, in: app)
        navigateBack(from: "New preferred setting")
        element(SurroundUITestContract.AccessibilityID.screenPreferredSettings, in: app)
        XCTAssertTrue(edit.exists(within: 10),
                      "Cancelling creation must return to the original preferred-settings list.")
    }

    func testMessagesNavigationRemainsAvailableWithoutThreads() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
            SurroundUITestContract.emptyMessagesLaunchArgument,
        ], orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft)
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationMessages, in: app)
        element(SurroundUITestContract.AccessibilityID.screenMessages, in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "messages.row."
        )).firstMatch.exists, "This regression must exercise an inbox with no message threads.")
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationHome, in: app)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationMessages, in: app)
        element(SurroundUITestContract.AccessibilityID.screenMessages, in: app)
    }

    /// Landscape iPad keeps the sidebar beside every screen except a game:
    /// a selection must not fold it into the top tab bar.
    func testIPadLandscapeSidebarStaysOpenAfterSelection() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac sidebar is always shown.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "The iPad tab sidebar only.")
        let id = SurroundUITestContract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ])
        element(id.screenHome, in: app)
        func row(_ identifier: String) -> XCUIElement {
            app.cells.matching(identifier: identifier).firstMatch
        }
        XCTAssertTrue(waitUntilHittable(row(id.navigationSettings), timeout: 10),
                      "Landscape opens with the sidebar shown")
        for (entry, screen) in [(id.navigationPublicGames, id.screenPublicGames),
                                (id.navigationMessages, id.screenMessages),
                                (id.navigationAbout, id.screenAbout),
                                (id.navigationHome, id.screenHome)] {
            tap(row(entry), description: entry, in: app)
            element(screen, in: app)
            // A closing sidebar starts at once; allow it to finish.
            Thread.sleep(forTimeInterval: 1)
            XCTAssertTrue(row(id.navigationSettings).isHittable, "Selecting \(entry) keeps the sidebar open")
        }
        #endif
    }

    /// A game hides the sidebar and the tab bar; leaving it restores the
    /// person's choice between the sidebar and the top tab bar.
    func testIPadLandscapeSidebarChoiceSurvivesGames() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac sidebar is always shown.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "The iPad tab sidebar only.")
        let id = SurroundUITestContract.AccessibilityID.self
        let gameID = SurroundUITestContract.fixtureGameID
        // Upright at first: the sidebar's place beside the list is then new to
        // the app when the iPad turns.
        let app = launchApp(orientation: .portrait)
        element(id.screenHome, in: app)
        let settingsRow = app.cells.matching(identifier: id.navigationSettings).firstMatch
        func visitGame(tapsOnBack: Int = 1) {
            tap(id.homeGamePlayerInfo(gameID), in: app)
            element(id.gameBoard, in: app)
            // iOS 18 exposes the destination title; newer UIKit uses BackButton.
            // The in-game control's base form shares that label.
            let back = app.navigationBars.buttons.matching(NSPredicate(
                format: "identifier == %@ OR (identifier != %@ AND label == %@)",
                "BackButton", id.gameActiveGamesButton, "Active games"
            )).firstMatch
            if tapsOnBack == 1 {
                tap(back, description: "Back to active games", in: app)
            } else {
                XCTAssertTrue(waitUntilHittable(back, timeout: stateSettleTimeout), "Expected Back to be hittable")
                back.tap(withNumberOfTaps: tapsOnBack, numberOfTouches: 1)
            }
            XCTAssertTrue(app.navigationBars["Active games"].exists(within: 10))
            // Let the sidebar finish any change before checking it.
            Thread.sleep(forTimeInterval: 1)
        }
        func turn(to orientation: UIDeviceOrientation) {
            // As the iPad turns, iPadOS can give a window the narrow size back
            // that an earlier journey left it with (see `growWindowBack`). So
            // the window settles first and fills the screen, and only then are
            // its proportions checked. Its size tells that it has turned: for
            // a moment the window from before can stand on the turned screen.
            let before = windowFrame(in: app).size
            var last: CGRect?
            XCUIDevice.shared.orientation = orientation
            _ = pollUntil(timeout: 10) {
                let window = windowFrame(in: app)
                defer { last = window }
                return window.size != before && window == last
            }
            restoreFullSizeWindow(in: app)
            turnWindow(to: orientation, in: app)
            // Let the sidebar finish its change.
            Thread.sleep(forTimeInterval: 1)
        }
        // The sidebar can come a moment after the list: look for three seconds.
        func sidebarStaysClosed() -> Bool { !pollUntil(timeout: 3) { iPadSidebarIsShown(in: app) } }
        func rotateToPortraitAndBack() {
            turn(to: .portrait)
            // Upright the sidebar could only lie over Home. The first Back
            // after a turn with the sidebar open once brought it there.
            visitGame()
            XCTAssertTrue(sidebarStaysClosed(), "Upright, leaving a game doesn't bring the sidebar over Home")
            turn(to: .landscapeLeft)
        }
        turn(to: .landscapeLeft)
        XCTAssertTrue(waitUntilHittable(settingsRow, timeout: 10), "Sideways the sidebar shows beside the list")
        visitGame()
        XCTAssertTrue(waitUntilHittable(settingsRow, timeout: 10), "Leaving a game brings the sidebar back")
        if #unavailable(iOS 26) {
            // The open sidebar's own button stands where Back was, so a later
            // tap can close the sidebar that is just coming back. The app
            // undoes that, and doesn't keep it as the person's choice. Without
            // the undoing, two taps on that button cancel each other out, so
            // this tries even and odd numbers of taps. A pass can't tell a
            // closing that was undone from taps that missed the button.
            for taps in [6, 7, 8] {
                visitGame(tapsOnBack: taps)
                XCTAssertTrue(waitUntilHittable(settingsRow, timeout: 10), "\(taps) quick taps on Back keep the sidebar open")
            }
        }
        rotateToPortraitAndBack()
        XCTAssertTrue(waitUntilHittable(settingsRow, timeout: 10), "Rotating back to landscape brings the sidebar back")

        guard let hide = nativeSidebarToggle(in: app) else { return XCTFail("Expected the sidebar's own toggle") }
        tap(hide, description: "Fold the sidebar into the top tab bar", in: app)
        let folded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == false"), object: settingsRow)
        XCTAssertEqual(waitWithFinalCheck(for: [folded], timeout: 10), .completed)
        visitGame()
        XCTAssertTrue(sidebarStaysClosed(), "Leaving a game keeps the top tab bar the person chose")
        rotateToPortraitAndBack()
        XCTAssertTrue(sidebarStaysClosed(), "Rotating back to landscape keeps the top tab bar the person chose")
        #endif
    }

    // On the iPad simulator, XCTest can report a successful typeKey for
    // Return or Escape without delivering it. Submit through the text
    // input system there. Keep real key events on Mac and physical iPad.
    private func pressReturn(in field: XCUIElement, app: XCUIApplication) {
        #if targetEnvironment(simulator)
        field.typeText("\n")
        #else
        app.typeKey(.return, modifierFlags: [])
        #endif
    }

    private func clearPendingStone(in app: XCUIApplication) {
        #if targetEnvironment(simulator)
        tap(SurroundUITestContract.AccessibilityID.gameActionsMenu, in: app)
        let clear = requiredMenuButton("game.pending.clear", title: "Clear pending stone", in: app)
        tap(clear, description: "Clear the pending stone", in: app)
        #else
        app.typeKey(.escape, modifierFlags: [])
        #endif
    }

    private func stageAndClearCoordinate(in app: XCUIApplication, on board: XCUIElement) throws {
        let original = try XCTUnwrap(board.value as? String)
        let field = app.textFields["game.coordinate.field"].firstMatch
        let submit = app.buttons["Submit move"].firstMatch
        app.typeKey("l", modifierFlags: [.command])
        XCTAssertTrue(field.exists(within: 5))
        field.typeText("a19")
        pressReturn(in: field, app: app)
        XCTAssertTrue(pollUntil(timeout: 8) {
            !field.exists && submit.exists && (board.value as? String)?.contains("pending stone at A19") == true
        })
        // Opening the dialog again must not replace the pending stone.
        app.typeKey("l", modifierFlags: [.command])
        XCTAssertFalse(field.exists)
        XCTAssertTrue(submit.isEnabled)
        clearPendingStone(in: app)
        XCTAssertTrue(pollUntil(timeout: 8) { !submit.exists && board.value as? String == original })
    }

    func testKeyboardMarksAndClearsTheLastStoneInAnalysis() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let arguments = [Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument]
        let game = id.homeGame(Contract.fixtureGameID)
        #if targetEnvironment(macCatalyst)
        let app = launchMac(arguments, size: CGSize(width: 1080, height: 700), language: "en")
        click(element(game, in: app), name: "Live board")
        #else
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Hardware keyboard on iPad or Mac")
        let app = launchApp(additionalLaunchArguments: arguments, language: "en")
        tap(game, in: app)
        #endif
        let board = element(id.gameBoard, in: app)
        let live = try XCTUnwrap(board.value as? String)
        XCTAssertTrue(live.contains("last move at J13"))
        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        tap(id.gameAnalyzeMarkerMenu, in: app)
        activate(analyzeMenuItem(id.gameAnalyzeMarkerTool("letters"), catalystTitle: "Letters", in: app))
        tap(id.gameAnalyzeActionsMenu, in: app)
        tapAnalyzeMenuItem("game.analyze.coordinate", catalystTitle: "Enter Coordinate…", in: app)

        let field = app.textFields["game.coordinate.field"].firstMatch
        let apply = app.buttons["game.coordinate.select"].firstMatch
        func edit(_ expected: String) {
            XCTAssertTrue(field.exists(within: 5))
            field.typeText("j13")
            XCTAssertTrue(pollUntil(timeout: 5) { apply.isEnabled })
            let status = element("game.coordinate.status", in: app)
            XCTAssertTrue(pollUntil(timeout: 5) {
                [status.label, status.title, status.value as? String ?? ""].contains { $0.contains(expected) }
            })
            pressReturn(in: field, app: app)
            XCTAssertTrue(pollUntil(timeout: 5) { !field.exists })
        }
        edit("Label A at J13")
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String)?.contains("Marked points (1)") == true })
        app.typeKey("l", modifierFlags: [.command])
        edit("Remove Label A at J13")
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live })
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertFalse(app.buttons["Submit move"].firstMatch.exists)
        XCTAssertEqual(board.value as? String, live)
    }

    func testKeyboardExtendsAnAnalysisBranchWithoutStagingALiveStone() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let arguments = [Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument]
        let game = id.homeGame(Contract.fixtureGameID)
        #if targetEnvironment(macCatalyst)
        let app = launchMac(arguments, size: CGSize(width: 1080, height: 700), language: "en")
        click(element(game, in: app), name: "Live board")
        #else
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Hardware keyboard on iPad or Mac")
        let app = launchApp(additionalLaunchArguments: arguments, language: "en")
        tap(game, in: app)
        #endif
        let board = element(id.gameBoard, in: app)
        let live = try XCTUnwrap(board.value as? String)
        let submit = app.buttons["Submit move"].firstMatch
        let field = app.textFields["game.coordinate.field"].firstMatch
        let choose = app.buttons["game.coordinate.select"].firstMatch
        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        app.typeKey("l", modifierFlags: [.command])
        XCTAssertTrue(field.exists(within: 5))
        XCTAssertTrue(choose.exists(within: 5))
        XCTAssertTrue([choose.label, choose.title].contains("Add to Analysis"))
        field.typeText("a19")
        XCTAssertTrue(pollUntil(timeout: 5) { choose.isEnabled })
        pressReturn(in: field, app: app)
        XCTAssertTrue(pollUntil(timeout: 8) {
            !field.exists && (board.value as? String)?.contains("last move at A19") == true
        })
        XCTAssertFalse(submit.exists)
        let branch = try XCTUnwrap(board.value as? String)
        XCTAssertNotEqual(branch, live)
        app.typeKey("l", modifierFlags: [.command])
        XCTAssertTrue(field.exists(within: 5))
        field.typeText("A19")
        XCTAssertFalse(choose.isEnabled, "The sheet must read the local stone.")
        pressReturn(in: field, app: app)
        XCTAssertTrue(field.exists)
        #if targetEnvironment(macCatalyst)
        keepWindowScreenshots("Occupied point in a local analysis branch", in: app)
        app.typeKey(.escape, modifierFlags: [])
        #else
        keepScreenshot("Occupied point in a local analysis branch", in: app)
        tap("game.coordinate.cancel", in: app)
        #endif
        XCTAssertTrue(pollUntil(timeout: 5) { !field.exists && board.value as? String == branch })
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live },
                      "Previous Move after Cancel should return to \(live), saw \(String(describing: board.value))")
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == branch })
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live && !submit.exists })
        try stageAndClearCoordinate(in: app, on: board)
    }

    func testScoringCoordinatesReviewEveryPointAndOnlySendAnExplicitEdit() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let arguments = [Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument,
                         Contract.scoringReviewLaunchArgument]
        let game = id.homeGame(Contract.homeStatesStoneRemovalGameID)
        #if targetEnvironment(macCatalyst)
        let app = launchMac(arguments, size: CGSize(width: 980, height: 660), language: "en")
        click(element(game, in: app), name: "Scoring game")
        #else
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Window commands on iPad and Mac")
        let app = launchApp(additionalLaunchArguments: arguments, language: "en")
        tap(game, in: app)
        #endif
        let board = element(id.gameBoard, in: app)
        let original = try XCTUnwrap(board.value as? String)
        XCTAssertTrue(original.contains("scoring"))
        let field = app.textFields["game.coordinate.field"].firstMatch
        let review = app.buttons["game.scoring.review"].firstMatch
        let send = app.buttons["game.scoring.send"].firstMatch
        func open() {
            app.typeKey("l", modifierFlags: [.command])
            XCTAssertTrue(field.exists(within: 5))
            XCTAssertTrue(review.exists)
            XCTAssertFalse(review.isEnabled)
            XCTAssertFalse(send.exists)
        }
        func read(_ key: String) -> String {
            let text = element(key, in: app)
            return [text.label, text.value as? String ?? "", text.title].joined(separator: " ")
        }
        func preview(_ name: String) {
            field.typeText(name)
            XCTAssertTrue(pollUntil(timeout: 5) { review.isEnabled })
            XCTAssertFalse(send.exists)
            pressReturn(in: field, app: app)
            XCTAssertTrue(send.exists(within: 5))
            XCTAssertFalse(field.exists)
        }

        open()
        field.typeText("I2")
        XCTAssertFalse(review.isEnabled)
        app.typeKey("a", modifierFlags: [.command])
        preview("e2")
        XCTAssertTrue(read("game.scoring.summary").contains("Mark as alive"))
        XCTAssertTrue(read("game.scoring.points").contains("E2, F2"))
        #if targetEnvironment(macCatalyst)
        keepWindowScreenshots("Review two dead stones", in: app)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(send.exists, "A second Return must leave the review open")
        click(element("game.scoring.back", in: app), name: "Edit selection")
        #else
        keepScreenshot("Review two dead stones", in: app)
        tap("game.scoring.back", in: app)
        #endif
        XCTAssertTrue(field.exists(within: 5))
        app.typeKey("a", modifierFlags: [.command])
        preview("A1")
        XCTAssertTrue(read("game.scoring.summary").contains("Clear neutral marks"))
        XCTAssertTrue(read("game.scoring.points").contains("A1"))
        #if targetEnvironment(simulator)
        tap("game.scoring.cancel", in: app)
        #else
        app.typeKey(.escape, modifierFlags: [])
        #endif
        XCTAssertTrue(pollUntil(timeout: 5) { !send.exists })
        XCTAssertEqual(board.value as? String, original)

        // A local socket echoes only an explicit edit. It must change E2
        // and F2 together, without clearing the separate mark at A1.
        open()
        preview("E2")
        XCTAssertTrue(read("game.scoring.summary").contains("Mark as alive"))
        #if targetEnvironment(simulator)
        tap("game.scoring.send", in: app)
        #else
        app.typeKey(.return, modifierFlags: [.command])
        #endif
        XCTAssertTrue(pollUntil(timeout: 5) { !send.exists })
        open()
        preview("F2")
        XCTAssertTrue(read("game.scoring.summary").contains("Mark as dead"))
        XCTAssertTrue(read("game.scoring.points").contains("E2"))
        #if targetEnvironment(macCatalyst)
        click(element("game.scoring.back", in: app), name: "Check remaining mark")
        #else
        tap("game.scoring.back", in: app)
        #endif
        XCTAssertTrue(field.exists(within: 5))
        app.typeKey("a", modifierFlags: [.command])
        preview("A1")
        XCTAssertTrue(read("game.scoring.summary").contains("Clear neutral marks"))
        #if targetEnvironment(macCatalyst)
        app.typeKey(.escape, modifierFlags: [])
        #else
        tap("game.scoring.cancel", in: app)
        #endif
        XCTAssertTrue(pollUntil(timeout: 5) { !send.exists })
    }

    func testDemoKeyboardPreviewsOnlyLegalStonesAndAwaitsSubmit() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let arguments = [Contract.demoGameLaunchArgument, "frostPine", Contract.themeAccessLaunchArgument, "free",
                         Contract.boardReadingLaunchArgument]
        #if targetEnvironment(macCatalyst)
        let app = launchMac(arguments, size: CGSize(width: 980, height: 660), screen: id.screenDemoGame, language: "en")
        #else
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Window commands on iPad and Mac")
        let app = launchApp(additionalLaunchArguments: arguments, language: "en")
        element(id.screenDemoGame, in: app)
        #endif
        let board = element(id.demoBoard, in: app)
        let opening = try XCTUnwrap(board.value as? String)
        XCTAssertTrue(opening.contains("move 10"))
        let field = app.textFields["game.coordinate.field"].firstMatch
        let select = app.buttons["game.coordinate.select"].firstMatch
        let submit = app.buttons[id.demoSubmit].firstMatch
        #if targetEnvironment(macCatalyst)
        // These are the fixture's isolated preferences. The same clicks
        // must still play automatically once the typed stone is cleared.
        let gameFrame = mainWindow(app).frame
        let tabs = element(id.demoTabs, in: app)
        tabs.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).click()
        click(element(id.demoSetting("autoSubmit"), in: app), name: "Automatically submit clicks")
        XCTAssertTrue(pollUntil(timeout: 5) { !submit.exists })
        #endif
        func stageA19() {
            XCTAssertTrue(field.exists(within: 5))
            #if targetEnvironment(macCatalyst)
            // Check every presentation. A later fitted sheet could put
            // the field and actions below the original game window.
            XCTAssertTrue(select.exists(within: 5))
            XCTAssertTrue(gameFrame.contains(field.frame) && gameFrame.contains(select.frame),
                          "Expected \(field.frame) and \(select.frame) inside \(gameFrame)")
            #endif
            field.typeText("D4") // White already occupies the point in the demo.
            XCTAssertTrue(select.exists(within: 5))
            XCTAssertFalse(select.isEnabled)
            pressReturn(in: field, app: app)
            XCTAssertTrue(field.exists)
            XCTAssertFalse(select.isEnabled)
            app.typeKey("a", modifierFlags: [.command])
            field.typeText("A19")
            XCTAssertTrue(pollUntil(timeout: 5) { select.isEnabled })
            pressReturn(in: field, app: app)
            XCTAssertTrue(pollUntil(timeout: 8) {
                !field.exists && submit.exists && submit.isEnabled &&
                    (board.value as? String)?.contains("move 10, pending stone at A19") == true
            })
        }
        app.typeKey("l", modifierFlags: [.command])
        stageA19()
        keepScreenshot("The demo awaits Submit for a typed coordinate", in: app)
        #if targetEnvironment(macCatalyst)
        XCTAssertTrue(element("demo.pending", in: app).label.contains("A19"))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !submit.exists && board.value as? String == opening })
        // Exercise the two buttons as well as Command-L and Escape.
        click(element("demo.coordinate", in: app), name: "Enter Coordinate")
        stageA19()
        click(element("demo.clearPending", in: app), name: "Clear pending stone")
        XCTAssertTrue(pollUntil(timeout: 5) { !submit.exists && board.value as? String == opening })
        app.typeKey("l", modifierFlags: [.command])
        stageA19()
        #endif
        #if targetEnvironment(simulator)
        // The pending stone owns the board until Submit or Undo.
        app.typeKey("l", modifierFlags: [.command])
        XCTAssertFalse(field.exists(within: 1))
        // XCTest drops the named Return key on iPad simulators. A
        // newline delivers the same key, including its modifiers.
        app.typeKey("\n", modifierFlags: [])
        XCTAssertTrue(submit.exists && submit.isEnabled)
        XCTAssertTrue((board.value as? String)?.contains("move 10, pending stone at A19") == true)
        app.typeKey("\n", modifierFlags: [.command])
        #else
        app.typeKey(.return, modifierFlags: [.command])
        #endif
        XCTAssertTrue(pollUntil(timeout: 8) {
            (board.value as? String)?.contains("move 11, last move at A19") == true
        })
        #if targetEnvironment(simulator)
        // The shortcut changes back to Enter Coordinate after Submit.
        app.typeKey("l", modifierFlags: [.command])
        XCTAssertTrue(field.exists(within: 5))
        field.typeText("A18")
        pressReturn(in: field, app: app)
        XCTAssertTrue(pollUntil(timeout: 8) {
            !field.exists && (board.value as? String)?.contains("move 11, pending stone at A18") == true
        })
        // Changing the preview by touch must keep the board still from
        // touch down through release, or the gesture will be cancelled.
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(pollUntil(timeout: 5) {
            (board.value as? String)?.contains("move 11, pending stone at K10") == true
        })
        tap(submit, description: "Play K10", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) {
            !submit.exists && (board.value as? String)?.contains("move 12, last move at K10") == true
        })
        #elseif targetEnvironment(macCatalyst)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(pollUntil(timeout: 8) {
            !submit.exists && (board.value as? String)?.contains("move 12, last move at K10") == true
        })
        #endif
    }

    func testOpeningALinkRevealsThePendingStoneOnAnotherTab() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let arguments = [Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument]
        let game = Contract.fixtureGameID
        #if targetEnvironment(macCatalyst)
        let app = launchMac(arguments, size: CGSize(width: 1100, height: 740), language: "en")
        click(element(id.homeGame(game), in: app), name: "Live board")
        #else
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Window commands on iPad and Mac")
        let app = launchApp(additionalLaunchArguments: arguments, language: "en")
        tap(id.homeGame(game), in: app)
        #endif
        let board = element(id.gameBoard, in: app)
        let point = board.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.025))
        #if targetEnvironment(macCatalyst)
        point.click()
        #else
        point.tap()
        #endif
        let submit = app.buttons["Submit move"].firstMatch
        XCTAssertTrue(pollUntil(timeout: 8) {
            submit.exists && (board.value as? String)?.contains("pending stone at A19") == true
        })
        let staged = try XCTUnwrap(board.value as? String)
        app.typeKey("2", modifierFlags: [.command])
        element(id.screenPublicGames, in: app)
        app.typeKey("o", modifierFlags: [.command])
        let field = app.textFields["game.link.input"].firstMatch
        XCTAssertTrue(field.exists(within: 5))
        field.typeText("https://online-go.com/game/\(game)")
        pressReturn(in: field, app: app)
        XCTAssertTrue(pollUntil(timeout: 8) {
            !field.exists && board.exists && board.value as? String == staged && submit.isHittable
        })
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(app.windows.matching(identifier: "SceneWindow").count, 1)
        #endif
        keepScreenshot("Game link returns to the original pending stone", in: app)
    }

    #if !targetEnvironment(macCatalyst)
    func testIPadAnalysisKeysFollowTheBoardAndLeaveTheChatCaretAlone() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument,
        ], language: "en")
        tap(id.homeGame(Contract.fixtureGameID), in: app)
        try checkAnalysisArrows(in: app)
    }

    private func checkAnalysisArrows(in app: XCUIApplication,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let id = SurroundUITestContract.AccessibilityID.self
        let board = element(id.gameBoard, in: app)
        let live = try XCTUnwrap(board.value as? String, file: file, line: line)
        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        func shows(_ fragment: String) {
            XCTAssertTrue(pollUntil(timeout: 5) {
                (board.value as? String)?.contains(fragment) == true
            }, "Expected “\(fragment)” in \(String(describing: board.value))", file: file, line: line)
        }

        app.typeKey(.leftArrow, modifierFlags: [])
        shows("move 184,")
        app.typeKey(.leftArrow, modifierFlags: [.command])
        shows("move 0")
        app.typeKey(.rightArrow, modifierFlags: [])
        shows("move 1,")
        app.typeKey(.rightArrow, modifierFlags: [.command])
        shows(live)

        app.typeKey("l", modifierFlags: [.command, .option])
        let input = app.textFields[id.gameChatInput].firstMatch
        XCTAssertTrue(input.exists(within: 5), file: file, line: line)
        // Chat replaces Analysis on iPad. The two can stay open together on Mac.
        let bar = app.descendants(matching: .any).matching(identifier: id.gameAnalyzeControlBar).firstMatch
        XCTAssertFalse(bar.exists, file: file, line: line)
        app.typeText("ab")
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeText("c")
        XCTAssertTrue(pollUntil(timeout: 5) { input.value as? String == "acb" }, file: file, line: line)
        XCTAssertEqual(board.value as? String, live, file: file, line: line)
        app.typeKey("c", modifierFlags: [.command, .option])
        XCTAssertTrue(pollUntil(timeout: 5) { !input.exists }, file: file, line: line)
        XCTAssertFalse(bar.exists, file: file, line: line)
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertEqual(board.value as? String, live, file: file, line: line)

        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertTrue(bar.exists(within: 5), file: file, line: line)
        app.typeKey(.leftArrow, modifierFlags: [])
        shows("move 184,")
        app.typeKey("a", modifierFlags: [.command, .option])
        shows(live)
    }

    func testIPadKeyboardStagesAndClearsACoordinate() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument,
        ], language: "en")
        tap(id.homeGame(Contract.fixtureGameID), in: app)
        try stageAndClearCoordinate(in: app, on: element(id.gameBoard, in: app))
    }

    func testIPadKeyboardOpensAGameLinkAndReturnsToTheSameBoard() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [Contract.homeStatesLaunchArgument])
        element(id.screenHome, in: app)
        app.typeKey("o", modifierFlags: [.command])
        let field = app.textFields["game.link.input"].firstMatch
        XCTAssertTrue(field.exists(within: 5))
        let button = app.buttons["game.link.open"].firstMatch
        XCTAssertFalse(button.isEnabled)
        field.typeText("https://online-go.com/game/\(Contract.fixtureGameID)")
        XCTAssertTrue(pollUntil(timeout: 5) { button.isEnabled })
        tap(button, description: "Open a validated game from the keyboard", in: app)
        element(id.gameDetail(Contract.fixtureGameID), in: app)
        let board = element(id.gameBoard, in: app)
        let original = try XCTUnwrap(board.value as? String)
        app.typeKey("2", modifierFlags: [.command])
        element(id.screenPublicGames, in: app)
        app.typeKey("1", modifierFlags: [.command])
        element(id.gameDetail(Contract.fixtureGameID), in: app)
        XCTAssertEqual(board.value as? String, original)
        keepScreenshot("iPad keyboard returns to the game", in: app)
        app.typeKey("[", modifierFlags: [.command])
        element(id.screenHome, in: app)
    }

    func testIPadNewWindowRestoresTheHostedGameAndItsAnalysisPanel() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            Contract.homeStatesLaunchArgument, Contract.replayMainWindowLaunchArgument,
            Contract.sceneActivationLaunchArgument,
        ], language: "en")
        let source = try XCTUnwrap(sessionToPreserve(in: app))
        tap(id.homeGame(Contract.fixtureGameID), in: app)
        element(id.gameBoard, in: app)
        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        let games = app.windows.containing(.any, identifier: id.gameDetail(Contract.fixtureGameID))
        let studies = games.containing(.any, identifier: id.gameAnalyzeControlBar)
        let before = studies.count
        XCTAssertGreaterThan(before, 0)
        app.typeKey("n", modifierFlags: [.command, .shift])
        let restored = try waitForNewScene(beside: source, in: app)
        XCTAssertTrue(pollUntil(timeout: 12) { games.count > before }, "New Window restores the selected game.")
        XCTAssertTrue(pollUntil(timeout: 6) { studies.count > before }, "Its hosted tab restores Analysis too.")
        keepScreenshot("iPad restored game with Analysis", in: app)
        if #unavailable(iOS 26.0) {
            tap(sceneProbe(for: restored, in: app), description: "Focus the restored study", in: app)
        }
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 10) { studies.count == before }, "The original study stays open")
        let survivor = studies.firstMatch.descendants(matching: .any).matching(identifier: "test.sceneActivation").firstMatch
        XCTAssertEqual(try sceneProbeValue(survivor)["sessionID"] as? String, source.id)
    }

    func testIPadGameShortcutsEnterAndLeaveZenInTheSelectedTab() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [Contract.homeStatesLaunchArgument])
        tap(id.homeGame(Contract.fixtureGameID), in: app)
        let board = element(id.gameBoard, in: app)
        let live = try XCTUnwrap(board.value as? String)
        // Exercise the Game command, independent of the Debug toolbar shortcut.
        app.typeKey("z", modifierFlags: [.control, .command])
        let exit = element(id.gameZenExit, in: app)
        keepScreenshot("iPad Zen from the Game menu", in: app)
        #if targetEnvironment(simulator)
        app.typeKey("z", modifierFlags: [.control, .command])
        #else
        app.typeKey(.escape, modifierFlags: [])
        #endif
        XCTAssertTrue(pollUntil(timeout: 8) { !exit.exists && board.value as? String == live })
        element(id.gameZenEnter, in: app)
    }

    func testIPadTurnShortcutsProtectAPendingStoneAcrossTabs() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument,
        ], language: "en")
        tap(id.homeGame(Contract.fixtureGameID), in: app)
        let board = element(id.gameBoard, in: app)
        let live = try XCTUnwrap(board.value as? String)
        let submit = app.buttons["Submit move"].firstMatch
        // The top left point is empty in the live fixture.
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.025)).tap()
        XCTAssertTrue(pollUntil(timeout: 8) {
            submit.exists && (board.value as? String)?.contains("pending stone at A19") == true
        })
        app.typeKey("2", modifierFlags: [.command])
        element(id.screenPublicGames, in: app)
        // Previous would replace the board on Home with another game.
        app.typeKey(.tab, modifierFlags: [.control, .shift])
        app.typeKey("1", modifierFlags: [.command])
        element(id.gameDetail(Contract.fixtureGameID), in: app)
        XCTAssertTrue(pollUntil(timeout: 8) {
            submit.exists && submit.isEnabled && (board.value as? String)?.contains("pending stone at A19") == true
        })
        keepScreenshot("iPad returns to the pending stone", in: app)
        clearPendingStone(in: app)
        XCTAssertTrue(pollUntil(timeout: 8) { !submit.exists && board.value as? String == live })
        #if targetEnvironment(simulator)
        // Like Escape, XCTest's special Tab can leave this board unchanged
        // even though direct Control-Tab works. Use the first waiting game
        // in Activity after clearing, with the same destination assertion.
        tap(id.gameActiveGamesButton, in: app)
        tap(id.activityRow("correspondence-games"), in: app)
        #else
        app.typeKey(.tab, modifierFlags: [.control])
        #endif
        element(id.gameDetail(Contract.homeStatesLowTimeGameID), in: app)
    }

    func testIPadDraggingAGameOpensTheSource() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad game drag")
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        // Drag across one row. A vertical gesture can scroll Home
        // instead, even when both boards are fully on screen.
        let app = launchApp(additionalLaunchArguments: [Contract.homeStatesLaunchArgument], orientation: .portrait)
        let source = element(id.homeGame(Contract.homeStatesLowTimeGameID), in: app)
        let target = element(id.homeGame(Contract.homeStatesStoneRemovalGameID), in: app)
        for board in [source, target] {
            let frame = board.frame
            XCTAssertTrue(board.isHittable && app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)),
                          "The drag must start and end on screen. Board \(frame) in \(app.frame)")
        }
        let center = CGVector(dx: 0.5, dy: 0.5)
        // With delayed touch delivery, moving after 0.45 s can cancel
        // the press before the link lifts. Give it time to lift, then
        // let the context menu close before releasing over the target.
        source.coordinate(withNormalizedOffset: center).press(
            forDuration: 1.5, thenDragTo: target.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 1.5)
        element(id.gameDetail(Contract.homeStatesLowTimeGameID), in: app)
        element(id.gameBoard, in: app)
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: id.gameDetail(Contract.homeStatesStoneRemovalGameID)).firstMatch.exists)
        keepScreenshot("iPad game link drag destination", in: app)
    }

    func testIPadGameRowOffersShareAndOpensADedicatedGame() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad window actions")
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument,
            Contract.sceneActivationLaunchArgument,
        ], language: "en")
        let source = try XCTUnwrap(sessionToPreserve(in: app))
        let game = Contract.fixtureGameID
        let row = element(id.homeGame(game), in: app)
        let open = openProfileContextMenu(for: row, expecting: id.gameMenuWindow(game),
                                          title: "Open in New Window", in: app)
        XCTAssertTrue(menuButton("game.menu.copyLink", title: "Copy Game Link", in: app).exists)
        XCTAssertTrue(menuButton("game.menu.share", title: "Share…", in: app).exists)
        keepScreenshot("iPad game row menu", in: app)
        tap(open, description: "Open a dedicated game", in: app)
        let gameSession = try waitForNewScene(beside: source, in: app, focusGameWindow: true)
        element(id.gameDetail(game), in: app)
        let board = element(id.gameBoard, in: app)
        let original = try XCTUnwrap(board.value as? String)
        keepScreenshot("iPad dedicated game window", in: app)
        try checkAnalysisArrows(in: app)
        app.typeKey(.tab, modifierFlags: [.control])
        XCTAssertEqual(board.value as? String, original)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: id.gameDetail(game)).firstMatch.exists)

        // Leave only the game window on iPadOS 18. Restoring a Split
        // View pair can relaunch the app without XCTest's arguments.
        if #unavailable(iOS 26.0) {
            let main = sceneProbe(for: source.id, in: app)
            let dedicated = sceneProbe(for: gameSession, in: app)
            if main.exists && main.isHittable {
                tap(main, description: "Focus the original Home window", in: app)
                app.typeKey("w", modifierFlags: [.command])
                XCTAssertTrue(pollUntil(timeout: 10) { !main.exists && dedicated.exists })
            }
        }
        // A new fixture must still get its own Home when the game was last.
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 4)
        app.terminate()
        let fresh = launchApp(additionalLaunchArguments: [
            Contract.homeStatesLaunchArgument, Contract.sceneActivationLaunchArgument,
        ])
        element("test.sceneActivation", in: fresh)
        element(id.screenHome, in: fresh)
        element(id.homeGame(game), in: fresh)
    }
    #endif

    #if targetEnvironment(macCatalyst)
    private func macCommand(_ menu: String, _ title: String, in app: XCUIApplication,
                            file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let item = app.menuBars.menuBarItems[menu].firstMatch
        XCTAssertTrue(item.exists(within: 5), "Expected \(menu)", file: file, line: line)
        item.click()
        let command = item.menuItems[title].firstMatch
        XCTAssertTrue(command.exists(within: 5), "Expected \(menu) > \(title)", file: file, line: line)
        return command
    }

    private func assertChatKeepsArrowKeys(
        _ input: XCUIElement, board: XCUIElement, position: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(input.exists(within: 5), file: file, line: line)
        // A spelling suggestion for a partial word can consume the first
        // arrow. Digits let us check the insertion point with autocorrect on.
        app.typeText("12")
        XCTAssertTrue(pollUntil(timeout: 5) { input.value as? String == "12" }, file: file, line: line)
        app.typeKey("l", modifierFlags: [.command])
        XCTAssertFalse(app.textFields["game.coordinate.field"].firstMatch.exists, file: file, line: line)
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeText("3")
        let insertedAtCaret = pollUntil(timeout: 5) { input.value as? String == "132" }
        XCTAssertEqual(board.value as? String, position, "Chat editing owns the arrow keys.", file: file, line: line)
        XCTAssertTrue(insertedAtCaret, "Expected 132 after moving left in chat, got \(String(describing: input.value))",
                      file: file, line: line)
    }

    func testMacMovesAnalysisOnlyWhenNoPendingStoneOrDraftWouldBeLost() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let home = id.homeGame(Contract.fixtureGameID)
        click(element(home, in: app), name: "Live game")
        let board = element(id.gameBoard, in: app)
        let live = try XCTUnwrap(board.value as? String)
        let move = "Move Game to New Window"
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.025)).click()
        XCTAssertTrue(app.buttons["Submit move"].firstMatch.exists(within: 5))
        XCTAssertFalse(macCommand("Window", move, in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["Pass"].firstMatch.exists(within: 5))
        app.typeKey("l", modifierFlags: [.command, .option])
        XCTAssertTrue(app.textFields[id.gameChatInput].firstMatch.exists(within: 5))
        app.typeText("Keep this")
        XCTAssertFalse(macCommand("Window", move, in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("a", modifierFlags: [.command])
        app.typeKey(.delete, modifierFlags: [])
        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        // A panel change need not dismiss a text field. Closing Chat
        // explicitly returns the arrows to the board.
        setGameChatVisible(false, in: app)
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String != live })
        let previous = try XCTUnwrap(board.value as? String)
        let action = macCommand("Window", move, in: app)
        XCTAssertTrue(action.isEnabled)
        action.click()
        let detached = scenes.containing(.any, identifier: id.gameBoard).firstMatch
        let source = scenes.containing(.any, identifier: home).firstMatch
        let moved = detached.descendants(matching: .any).matching(identifier: id.gameBoard).firstMatch
        XCTAssertTrue(pollUntil(timeout: 12) {
            scenes.count == 2 && source.exists && moved.exists && moved.value as? String == previous
        })
        let items = detached.descendants(matching: .any)
        XCTAssertTrue(items.matching(identifier: id.gameAnalyzeControlBar).firstMatch.exists)
        XCTAssertFalse(items.matching(identifier: id.gameSidebarToggle).firstMatch.exists)
        XCTAssertFalse(items.matching(identifier: id.gameNext).firstMatch.exists)
        XCTAssertFalse(items.matching(identifier: "game.mac.nextTurn").firstMatch.exists)
        XCTAssertFalse(macCommand("Go", "Next Game That Needs You", in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { moved.value as? String == live })
        keepWindowScreenshots("Moved game and the original list", in: app)
        app.typeKey("l", modifierFlags: [.command, .option])
        let input = detached.textFields[id.gameChatInput].firstMatch
        assertChatKeepsArrowKeys(input, board: moved, position: live, in: app)
        app.typeKey("a", modifierFlags: [.command])
        app.typeKey(.delete, modifierFlags: [])
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 1 && source.exists && !moved.exists })
    }

    func testMacNarrowGameWindowPreservesTheBoardAndLeavesHomeAlone() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let home = id.homeGame(Contract.fixtureGameID)
        let source = scenes.containing(.any, identifier: home).firstMatch
        let original = source.frame.size
        click(element(home, in: app), name: "Live game")
        element(id.gameChatLog, in: app)
        macCommand("Window", "Move Game to New Window", in: app).click()
        let game = scenes.containing(.any, identifier: id.gameBoard).firstMatch
        let controls = game.descendants(matching: .any)
        let board = controls.matching(identifier: id.gameBoard).firstMatch
        let chat = controls.matching(identifier: id.gameChatLog).firstMatch
        let tree = controls.matching(identifier: id.gameAnalyzeControlBar).firstMatch
        let moved = pollUntil(timeout: 12) { scenes.count == 2 && source.exists && board.exists && chat.exists }
        guard moved else {
            return XCTFail("The original list and the game with Chat should be in different windows.")
        }
        let live = try XCTUnwrap(board.value as? String)
        let toolbar = macToolbarItems(in: game)
        let clocks = ["game.clock.black", "game.clock.white"].map { toolbar.matching(identifier: $0).firstMatch }
        let analysis = toolbar.matching(identifier: id.gameAnalyzeToggle).firstMatch
        let options = macToolbarItem("Options", identifier: id.gameOptions, in: game)

        func check(_ width: CGFloat, line: UInt = #line) {
            // Only main windows carry the launch-size probe. Grab the
            // dedicated window's own corner and measure its native frame.
            for _ in 0..<3 where abs(game.frame.width - width) > 6 {
                let delta = CGVector(dx: width - game.frame.width, dy: 0)
                let corner = game.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                    .withOffset(CGVector(dx: -2, dy: -2))
                corner.click(forDuration: 0.6, thenDragTo: corner.withOffset(delta))
                _ = pollUntil(timeout: 3) { abs(game.frame.width - width) <= 6 }
            }
            let ready = pollUntil(timeout: 6) {
                abs(game.frame.width - width) <= 6 && chat.exists && board.exists
                    && (clocks + [analysis, options]).allSatisfy {
                        $0.exists && !$0.frame.isEmpty && game.frame.contains($0.frame)
                    }
            }
            keepWindowScreenshots("Game window at \(Int(width)) pt", in: app)
            guard ready else {
                keepHierarchy(of: app, name: "Game window toolbar")
                return XCTFail("The clocks and actions should be reachable at \(width) pt.", line: line)
            }
            XCTAssertLessThanOrEqual(clocks[1].frame.maxX, analysis.frame.minX, line: line)
            XCTAssertLessThanOrEqual(board.frame.maxX, chat.frame.minX, line: line)
            XCTAssertEqual(board.value as? String, live, line: line)
            XCTAssertEqual(source.frame.size, original, line: line)
        }
        check(820)
        check(760)
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertTrue(pollUntil(timeout: 8) {
            game.frame.width >= 961 && tree.exists && chat.exists && board.exists
        })
        XCTAssertEqual(source.frame.size, original)
        keepWindowScreenshots("Window grows to make room for both panels", in: app)
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertTrue(pollUntil(timeout: 5) { !tree.exists })
        check(760)
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 1 && source.exists })
    }

    func testMacMovesTheLiveDemoWithItsTrialAndUnsubmittedStone() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.demoGameLaunchArgument, "frostPine",
            Contract.themeAccessLaunchArgument, "free",
        ], size: CGSize(width: 1200, height: 760), screen: id.screenDemoGame)
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let board = element(id.demoBoard, in: app)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let submit = element(id.demoSubmit, in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { submit.isEnabled })
        let move = "Move Game to New Window"
        app.typeKey("2", modifierFlags: [.command])
        element(id.screenPublicGames, in: app)
        XCTAssertFalse(macCommand("Window", move, in: app).isEnabled, "The demo is on another tab.")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("1", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 5) { submit.exists && submit.isEnabled })
        let action = macCommand("Window", move, in: app)
        XCTAssertTrue(action.isEnabled)
        action.click()
        let source = scenes.containing(.any, identifier: id.screenHome).firstMatch
        let demo = scenes.containing(.any, identifier: id.demoBoard).firstMatch
        XCTAssertTrue(pollUntil(timeout: 12) {
            scenes.count == 2 && source.exists && demo.exists && submit.exists && submit.isEnabled
        })
        XCTAssertFalse(macCommand("Window", move, in: app).isEnabled, "A dedicated demo cannot move again.")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element(id.demoCaption, in: app).label.contains("Your theme stays Classic"))
        XCTAssertEqual(board.value as? String, "move 10, black to play")
        click(submit, name: "Play the waiting stone in the local demo")
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == "move 11, white to play" })
        // Moving the window can open the green button's Move & Resize menu.
        // Hovering away leaves an open menu able to consume Command-W.
        center(of: board).hover()
        app.typeKey(.escape, modifierFlags: [])
        keepWindowScreenshots("Demo in a dedicated window", in: app)
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 1 && source.exists && !demo.exists })
    }

    func testMacOpenGameLinkValidatesTheHostBeforeNavigating() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        let idNumber = Contract.fixtureGameID
        app.typeKey("o", modifierFlags: [.command])
        let field = app.textFields["game.link.input"].firstMatch
        let open = app.buttons["game.link.open"].firstMatch
        XCTAssertTrue(field.exists(within: 5))
        XCTAssertFalse(open.isEnabled)
        field.typeText("https://beta.online-go.com/game/\(idNumber)")
        element("game.link.invalid", in: app)
        XCTAssertFalse(open.isEnabled)
        app.typeKey("a", modifierFlags: [.command])
        field.typeText("https://online-go.com/game/\(idNumber)")
        XCTAssertTrue(pollUntil(timeout: 5) { open.isEnabled })
        click(open, name: "Open the local test game")
        element(id.gameDetail(idNumber), in: app)
        let scenes = app.windows.matching(identifier: "SceneWindow")
        keepWindowScreenshots("After opening a game link in Home", in: app)
        XCTAssertEqual(scenes.count, 1, "The link should use this empty Home tab")
        XCTAssertTrue(scenes.containing(.any, identifier: id.gameDetail(idNumber)).firstMatch.exists)
        XCTAssertTrue(macCommand("File", "Copy Game Link", in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        let actions = element(id.gameActionsMenu, in: app)
        click(actions, name: "More")
        XCTAssertTrue(app.menuItems["Copy Game Link"].firstMatch.exists(within: 5))
        XCTAssertTrue(app.menuItems["Share…"].firstMatch.exists)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testMacToolbarShowsTheNextTurnWithoutTakingClockSpace() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        let live = id.gameDetail(Contract.fixtureGameID)
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Live game")
        element(live, in: app)
        let turn = element("game.mac.nextTurn", in: app)
        let tools = gameAnalyzeControl(in: app)
        let full = try XCTUnwrap(turn.value as? String)
        XCTAssertFalse(full.isEmpty)
        XCTAssertGreaterThanOrEqual(turn.frame.width, 170)
        XCTAssertLessThanOrEqual(turn.frame.maxX, tools.frame.minX)
        keepWindowScreenshots("Next turn with opponent and time", in: app)

        // Exercise the wide, clock-only and icon-only buttons on the
        // ordinary Home stack, where the game can actually change.
        func visitNextAndReturn() {
            click(turn, name: "Next game that needs you")
            element(id.gameDetail(Contract.homeStatesLowTimeGameID), in: app)
            app.typeKey(.tab, modifierFlags: [.shift, .control])
            element(live, in: app)
        }
        visitNextAndReturn()

        // At 1,038 pt the clock fits beside the shorter panel labels.
        // Adding the panel symbols too early used to displace the clock.
        for (width, buttonWidth) in [(1100, 105), (1038, 105), (900, 36)] {
            // Switching games can close Chat. With no side panel even
            // a narrow window can fit both clocks beside the board.
            if width == 900 { openGameChat(in: app) }
            resizeMacWindow(toContent: CGSize(width: width, height: 600), in: app)
            XCTAssertTrue(pollUntil(timeout: 5) { abs(turn.frame.width - CGFloat(buttonWidth)) <= 3 })
            XCTAssertLessThanOrEqual(turn.frame.maxX, tools.frame.minX)
            if width == 900 {
                let white = macToolbarItems(in: mainWindow(app)).matching(identifier: "game.clock.white").firstMatch
                XCTAssertTrue(white.exists(within: 5))
                let activity = macToolbarItem("Active games", identifier: id.gameActiveGamesButton, in: mainWindow(app))
                XCTAssertTrue(activity.exists(within: 5))
                XCTAssertLessThanOrEqual(white.frame.maxX, activity.frame.minX)
                XCTAssertLessThanOrEqual(activity.frame.maxX, turn.frame.minX)
                XCTAssertEqual(white.frame.midY, turn.frame.midY, accuracy: 6)
            }
            keepWindowScreenshots("Next turn at \(width)", in: app)
            if width == 1038 || width == 900 { visitNextAndReturn() }
        }
    }

    func testMacWindowShortcutsPreserveTheSelectedTabsAndCycleThroughTurns() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1160, height: 740))
        let live = id.gameDetail(Contract.fixtureGameID)
        let correspondence = id.gameDetail(Contract.homeStatesLowTimeGameID)
        let home = element(id.homeNewGame, in: app)
        app.typeKey(.tab, modifierFlags: [.control])
        element(live, in: app)
        app.typeKey(.tab, modifierFlags: [.control])
        element(correspondence, in: app)
        app.typeKey(.tab, modifierFlags: [.shift, .control])
        element(live, in: app)
        app.typeKey("2", modifierFlags: [.command])
        element(id.screenPublicGames, in: app)
        app.typeKey("n", modifierFlags: [.command])
        element(id.quickMatchFind, in: app)
        app.typeKey(.escape, modifierFlags: [])
        element(id.screenPublicGames, in: app)
        app.typeKey("1", modifierFlags: [.command])
        element(live, in: app)
        app.typeKey("[", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 5) { home.exists && home.isHittable })
    }

    func testMacBoardReadingDescribesThePendingStoneAndReturnsToTheLivePoint() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument],
                            size: CGSize(width: 980, height: 660), language: "en")
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Live board")
        let board = element(id.gameBoard, in: app)
        let original = try XCTUnwrap(board.value as? String)
        let rows = element(id.gameBoard + ".rows", in: app)
        // Catalyst's AXSlider can appear as Other in XCTest. Check the
        // separate row control over the board through both reading modes.
        let rowType = rows.elementType
        XCTAssertTrue(rowType == .slider || rowType == .other, "Unexpected row control \(rowType)")
        XCTAssertFalse(rows.frame.isEmpty)
        XCTAssertEqual(rows.frame, board.frame)
        XCTAssertEqual(rows.label, "Go board")
        XCTAssertEqual(original, "19 by 19, move 185, last move at J13")
        try stageAndClearCoordinate(in: app, on: board)
        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) {
            rows.label == "Board preview" && board.value as? String != original
        })
    }

    func testMacCoordinateEntryCanOnlyStageALegalStone() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 980, height: 660))
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Play")
        let board = element(id.gameBoard, in: app)
        let live = try XCTUnwrap(board.value as? String)
        let menu = app.menuBars.menuBarItems["Game"].firstMatch
        let enter = menu.menuItems["Enter Coordinate…"].firstMatch
        let field = app.textFields["game.coordinate.field"].firstMatch
        let choose = app.buttons["game.coordinate.select"].firstMatch
        let submit = app.buttons["Submit move"].firstMatch
        XCTAssertTrue(menu.exists(within: 5))
        menu.click()
        XCTAssertTrue(enter.isEnabled)
        enter.click()
        XCTAssertTrue(field.exists(within: 5))
        field.typeText("I19")
        XCTAssertTrue(choose.exists(within: 5))
        XCTAssertFalse(choose.isEnabled)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.exists)
        app.typeKey("a", modifierFlags: [.command])
        app.typeText("a19")
        XCTAssertTrue(pollUntil(timeout: 5) { choose.isEnabled })
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !field.exists && submit.exists })
        XCTAssertEqual(board.value as? String, live)
        menu.click()
        XCTAssertFalse(enter.isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !submit.exists })
        XCTAssertEqual(board.value as? String, live)
    }

    /// The pointer itself is absent from XCUIScreenshot. Read the actual
    /// board under it so the check fails for an invisible ghost stone too.
    private func cornerSample(of board: XCUIElement) -> (pixels: [UInt8], center: CGVector)? {
        guard let image = board.screenshot().image.cgImage else { return nil }
        // This 19×19 fixture has no coordinates. Goban fits whole pixels
        // per cell and centers the grid. On a 492 px board that leaves
        // 17 px outside the grid, split between the two edges.
        let edge = min(image.width, image.height) / 19
        let cell = CGRect(x: (image.width - 19 * edge) / 2, y: (image.height - 19 * edge) / 2,
                          width: edge, height: edge)
        guard edge >= 8, let sample = image.cropping(to: cell) else { return nil }
        let center = CGVector(dx: cell.midX / CGFloat(image.width), dy: cell.midY / CGFloat(image.height))
        var pixels = [UInt8](repeating: 0, count: 16 * 16)
        let drew = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 16, height: 16,
                                          bitsPerComponent: 8, bytesPerRow: 16,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return true
        }
        return drew ? (pixels, center) : nil
    }

    func testMacHoverShowsAndClearsTheGhostAtTheSamePointAfterResize() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Live board")
        let board = element(id.gameBoard, in: app)
        let live = try XCTUnwrap(board.value as? String)
        let pass = app.buttons["Pass"].firstMatch
        XCTAssertTrue(pass.exists(within: 5))
        for width in [1180, 980] {
            if width == 980 { resizeMacWindow(toContent: CGSize(width: 980, height: 620), in: app) }
            pass.hover()
            let empty = try XCTUnwrap(cornerSample(of: board))
            func changed() -> Int? {
                guard let sample = cornerSample(of: board) else { return nil }
                return zip(empty.pixels, sample.pixels).filter { abs(Int($0) - Int($1)) >= 12 }.count
            }
            let corner = board.coordinate(withNormalizedOffset: empty.center)
            corner.hover()
            XCTAssertTrue(pollUntil(timeout: 5) { (changed() ?? 0) >= 64 },
                          "A19 should show a ghost stone at \(width) pt")
            XCTAssertTrue(pass.isEnabled)
            XCTAssertEqual(board.value as? String, live)
            keepWindowScreenshots("A19 pointer preview at \(width) pt", in: app)
            pass.hover()
            XCTAssertTrue(pollUntil(timeout: 5) { (changed() ?? 256) < 12 },
                          "Leaving the board should restore the empty point")
            XCTAssertFalse(app.buttons["Submit move"].firstMatch.exists)
            XCTAssertEqual(board.value as? String, live)
        }
    }

    func testMacOfflineRelaunchStartsWithOneWindowAtTheNewSize() {
        let arguments = [SurroundUITestContract.homeStatesLaunchArgument]
        let app = launchMac(arguments, size: CGSize(width: 1180, height: 760), requireLaunchSize: true)
        app.typeKey("n", modifierFlags: [.shift, .command])
        let scenes = app.windows.matching(identifier: "SceneWindow")
        XCTAssertTrue(pollUntil(timeout: 12) { scenes.count == 2 })
        app.terminate()

        // The next fixture must start clean even when Catalyst restores
        // both main windows and their previous frames.
        let size = CGSize(width: 1160, height: 740)
        let fresh = launchMac(arguments, size: size, requireLaunchSize: true)
        XCTAssertEqual(fresh.windows.matching(identifier: "SceneWindow").count, 1)
        XCTAssertEqual(contentSize(in: fresh), size)
    }

    func testMacNewWindowStartsAtHomeAndLeavesTheOtherGameAlone() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let live = scenes.containing(.any, identifier: id.gameDetail(Contract.fixtureGameID))
        let other = scenes.containing(.any, identifier: id.gameDetail(Contract.homeStatesLowTimeGameID))
        app.typeKey(.tab, modifierFlags: [.control])
        XCTAssertTrue(live.firstMatch.exists(within: 5))
        let board = element(id.gameBoard, in: app)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.025)).click()
        let submit = live.firstMatch.buttons["Submit move"].firstMatch
        let next = macToolbarItems(in: live.firstMatch).matching(identifier: "game.mac.nextTurn").firstMatch
        XCTAssertTrue(pollUntil(timeout: 5) { submit.exists && next.exists && !next.isEnabled })
        app.typeKey("n", modifierFlags: [.shift, .command])
        XCTAssertTrue(pollUntil(timeout: 12) {
            scenes.count == 2 && live.count == 1 &&
                scenes.containing(.any, identifier: id.homeGame(Contract.fixtureGameID)).firstMatch.exists
        })
        app.typeKey(.tab, modifierFlags: [.control])
        XCTAssertTrue(pollUntil(timeout: 5) { live.count == 2 })
        app.typeKey(.tab, modifierFlags: [.control])
        XCTAssertTrue(pollUntil(timeout: 5) { other.count == 1 && live.count == 1 })
        // The new window can cycle, even through a copy of the same
        // game. The original still owns its staged stone and toolbar.
        XCTAssertTrue(submit.exists && next.exists && !next.isEnabled)
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 1 && live.count == 1 && other.count == 0 })
        XCTAssertTrue(submit.exists && next.exists && !next.isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !submit.exists && next.isEnabled })
    }

    func testMacReplayingTheMainBookmarkRestoresPanelsButKeepsChatDraftsPrivate() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument, Contract.replayMainWindowLaunchArgument],
                            size: CGSize(width: 1180, height: 760))
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let games = scenes.containing(.any, identifier: id.gameDetail(Contract.fixtureGameID))
        let studies = scenes.containing(.any, identifier: id.gameAnalyzeControlBar)
        let inputs = app.textFields.matching(identifier: id.gameChatInput)
        let draft = "Only in the first window"
        let original = inputs.matching(NSPredicate(format: "value == %@", draft))
        app.typeKey(.tab, modifierFlags: [.control])
        XCTAssertTrue(games.firstMatch.exists(within: 5))
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertTrue(studies.firstMatch.exists(within: 5))
        app.typeKey("l", modifierFlags: [.command, .option])
        XCTAssertTrue(inputs.firstMatch.exists(within: 5))
        app.typeText(draft)
        XCTAssertTrue(original.firstMatch.exists(within: 5))

        // Reopen the encoded destination through the normal restoration
        // reader. Drafts belong to the original window and stay there.
        app.typeKey("n", modifierFlags: [.shift, .command])
        XCTAssertTrue(pollUntil(timeout: 12) {
            scenes.count == 2 && games.count == 2 && studies.count == 2 && inputs.count == 2
        })
        XCTAssertEqual(original.count, 1)
        keepWindowScreenshots("Restored panels with an empty composer", in: app)
        app.typeKey("2", modifierFlags: [.command])
        element(id.screenPublicGames, in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { games.count == 1 && original.count == 1 })
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 1 && studies.count == 1 && original.count == 1 })
    }

    func testMacDroppingAGameOpensTheSourceAndFileCanKeepACopy() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let source = element(id.homeGame(Contract.fixtureGameID), in: app, matching: .button)
        let target = element(id.homeGame(Contract.homeStatesLowTimeGameID), in: app, matching: .button)
        let center = CGVector(dx: 0.5, dy: 0.5)
        source.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.3, thenDragTo: target.coordinate(withNormalizedOffset: center)
        )
        let copies = scenes.containing(.any, identifier: id.gameDetail(Contract.fixtureGameID))
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 1 && copies.count == 1 })
        XCTAssertFalse(scenes.containing(.any, identifier: id.gameDetail(Contract.homeStatesLowTimeGameID))
            .firstMatch.exists)
        let action = macCommand("File", "Open Game in New Window", in: app)
        XCTAssertTrue(action.isEnabled)
        action.click()
        XCTAssertTrue(pollUntil(timeout: 12) { scenes.count == 2 && copies.count == 2 })
        XCTAssertFalse(macCommand("File", "Open Game in New Window", in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 1 && copies.count == 1 })
        app.typeKey("[", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 5) { source.exists && target.exists && copies.count == 0 })
    }

    func testMacGameLinksFocusAnExistingStudyAndReleaseClosedWindows() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let first = Contract.fixtureGameID
        let second = Contract.homeStatesLowTimeGameID
        let row = element(id.homeGame(first), in: app, matching: .button)
        let home = scenes.containing(.any, identifier: id.homeGame(first)).firstMatch
        let live = scenes.containing(.any, identifier: id.gameDetail(first)).firstMatch
        let slower = scenes.containing(.any, identifier: id.gameDetail(second)).firstMatch
        func openLink(_ number: Int, line: UInt = #line) {
            app.typeKey("o", modifierFlags: [.command])
            let field = app.textFields["game.link.input"].firstMatch
            XCTAssertTrue(field.exists(within: 5), line: line)
            field.typeText("https://online-go.com/game/\(number)")
            click(app.buttons["game.link.open"].firstMatch, name: "Follow link to \(number)", line: line)
            XCTAssertTrue(pollUntil(timeout: 5) { !field.exists }, line: line)
        }

        // Catalyst can report the underlying ScrollView as the row’s
        // hit target. Use its visible center, just as the drag test does.
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
        // The native context menu can replace the SwiftUI identifier and
        // expose the command as a title, with no accessibility label.
        let open = app.menuItems.matching(NSPredicate(
            format: "identifier == %@ OR title == %@", id.gameMenuWindow(first), "Open in New Window"
        )).firstMatch
        XCTAssertTrue(open.exists(within: 10))
        open.click()
        XCTAssertTrue(pollUntil(timeout: 12) { scenes.count == 2 && home.exists && live.exists })
        app.typeKey("a", modifierFlags: [.command, .option])
        let study = live.descendants(matching: .any).matching(identifier: id.gameAnalyzeControlBar).firstMatch
        XCTAssertTrue(study.exists(within: 5))
        openLink(second)
        XCTAssertTrue(pollUntil(timeout: 12) { scenes.count == 3 && home.exists && study.exists && slower.exists })
        XCTAssertFalse(macCommand("Go", "Next Game That Needs You", in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        keepWindowScreenshots("Two live game windows and Home", in: app)

        // An action after following the link must reach the original
        // study. A count of three by itself would also pass a no-op.
        openLink(first)
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertTrue(pollUntil(timeout: 5) { scenes.count == 3 && live.exists && !study.exists })
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 2 && home.exists && slower.exists && !live.exists })
        openLink(first)
        XCTAssertTrue(pollUntil(timeout: 12) { scenes.count == 3 && home.exists && live.exists && slower.exists })
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 2 && slower.exists && !live.exists })
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 1 && home.exists })
    }

    func testMacGameKeysRespectThePendingStoneAndChatFocus() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Play")
        let board = element(id.gameBoard, in: app)
        let live = try XCTUnwrap(board.value as? String)
        let pass = app.buttons["Pass"].firstMatch
        let submit = app.buttons["Submit move"].firstMatch
        XCTAssertTrue(pass.exists(within: 5))
        let menu = app.menuBars.menuBarItems["Game"].firstMatch
        XCTAssertTrue(menu.exists(within: 5))
        menu.click()
        XCTAssertTrue(menu.menuItems["Pass…"].firstMatch.isEnabled)
        XCTAssertFalse(menu.menuItems["Submit Move"].firstMatch.isEnabled)
        menu.menuItems["Pass…"].firstMatch.click()
        // The Mac presents this alert as a sheet with a destructive Pass
        // button. Scope both actions to it so the board's Pass cannot match.
        let confirmation = app.sheets.containing(NSPredicate(
            format: "elementType == %lu AND title == %@", XCUIElement.ElementType.button.rawValue, "Dismiss"
        )).firstMatch
        XCTAssertTrue(confirmation.exists(within: 5))
        XCTAssertTrue(confirmation.buttons.matching(NSPredicate(format: "title == %@", "Pass")).firstMatch.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !confirmation.exists })

        // A19 is empty. Neither hovering nor a second click may submit.
        let a19 = board.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.025))
        a19.hover()
        XCTAssertEqual(board.value as? String, live)
        XCTAssertTrue(pass.isEnabled)
        a19.click()
        XCTAssertTrue(submit.exists(within: 5))
        a19.click()
        XCTAssertTrue(submit.isEnabled)
        XCTAssertEqual(board.value as? String, live)
        let next = element("game.mac.nextTurn", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { !next.isEnabled })
        XCTAssertFalse(macCommand("Go", "Next Game That Needs You", in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.tab, modifierFlags: [.control, .shift])
        XCTAssertTrue(submit.isEnabled)
        XCTAssertEqual(board.value as? String, live)
        app.typeKey("2", modifierFlags: [.command])
        element(id.screenPublicGames, in: app)
        XCTAssertFalse(macCommand("Go", "Previous Game That Needs You", in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.tab, modifierFlags: [.control, .shift])
        XCTAssertTrue(element(id.screenPublicGames, in: app).exists)
        app.typeKey("1", modifierFlags: [.command])
        element(id.gameDetail(Contract.fixtureGameID), in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { submit.exists && submit.isEnabled && !next.isEnabled })
        XCTAssertEqual(board.value as? String, live)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pass.exists(within: 5))
        XCTAssertTrue(pollUntil(timeout: 5) { next.isEnabled })
        XCTAssertEqual(board.value as? String, live)

        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String != live })
        let previous = try XCTUnwrap(board.value as? String)
        app.typeKey("l", modifierFlags: [.command, .option])
        let input = app.textFields[id.gameChatInput].firstMatch
        assertChatKeepsArrowKeys(input, board: board, position: previous, in: app)
        app.typeKey("c", modifierFlags: [.command, .option])
        XCTAssertTrue(pollUntil(timeout: 5) { !input.exists })
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live })
    }

    func testMacGamePanelsAndClocks() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.homeStatesLaunchArgument,
            Contract.themeLaunchArgument, "nebulaPearl",
        ], size: CGSize(width: 900, height: 600))
        let window = mainWindow(app)
        let live = element(id.homeGame(Contract.fixtureGameID), in: app, matching: .button)
        click(live, name: "Open the live game")
        element(id.gameDetail(Contract.fixtureGameID), in: app)
        let board = element(id.gameBoard, in: app)
        let chat = element(id.gameChatLog, in: app)
        let tree = window.descendants(matching: .any).matching(identifier: id.gameAnalyzeTreeScroll).firstMatch
        let clockIDs = ["game.clock.black", "game.clock.white"]
        let toolbar = macToolbarItems(in: window)
        let toolbarClocks = clockIDs.map { toolbar.matching(identifier: $0).firstMatch }
        let clocks = clockIDs.map { window.descendants(matching: .any).matching(identifier: $0).firstMatch }

        func checkLayout(_ name: String, analysis: Bool, inToolbar: Bool, line: UInt = #line) {
            let settled = pollUntil(timeout: 10) {
                guard tree.exists == analysis, chat.exists, board.exists,
                      clocks.allSatisfy({ $0.exists && !$0.frame.isEmpty }),
                      toolbarClocks.allSatisfy({ $0.exists == inToolbar }) else { return false }
                return !chat.frame.isEmpty && (!analysis || !tree.frame.isEmpty)
            }
            keepWindowScreenshots("Game – \(name)", in: app)
            if !settled { keepHierarchy(of: app, name: name) }
            XCTAssertTrue(settled, "Expected both clocks \(inToolbar ? "in the toolbar" : "beside the board") and the requested panels at \(name)", line: line)
            XCTAssertFalse(toolbar.matching(identifier: "game.mac.moveNumber").firstMatch.exists, line: line)
            if !inToolbar {
                let moveCount = NSPredicate(format: "label MATCHES %@ OR title MATCHES %@",
                                            ".*Move [0-9]+$", ".*Move [0-9]+$")
                XCTAssertFalse(toolbar.matching(moveCount).firstMatch.exists, line: line)
            }
            let frame = board.frame
            XCTAssertGreaterThanOrEqual(frame.width, 399, line: line)
            XCTAssertEqual(frame.height, frame.width, accuracy: 1, line: line)
            XCTAssertGreaterThanOrEqual(chat.frame.minX, frame.maxX - 1, line: line)
            if analysis {
                XCTAssertLessThanOrEqual(tree.frame.maxX, frame.minX + 1, line: line)
                XCTAssertEqual(tree.frame.maxY, chat.frame.maxY, accuracy: 1,
                               "The single-line composer and Analysis footer should align.", line: line)
            }
            for clock in clocks {
                XCTAssertTrue(window.frame.contains(clock.frame), line: line)
                if inToolbar {
                    XCTAssertLessThan(clock.frame.maxY, frame.minY, line: line)
                } else {
                    XCTAssertLessThanOrEqual(clock.frame.maxX, frame.minX + 1, line: line)
                }
            }
        }

        func toggleAnalysis() {
            click(gameAnalyzeControl(in: app), name: "Analysis")
        }
        checkLayout("Chat at 900 × 600", analysis: false, inToolbar: true)
        XCTAssertEqual(contentSize(in: app), CGSize(width: 900, height: 600))
        toggleAnalysis()
        let minimum = CGSize(width: 962, height: 600)
        XCTAssertTrue(pollUntil(timeout: 10) { self.contentSize(in: app) == minimum },
                      "Opening Analysis beside Chat must grow the window to \(minimum). Got \(String(describing: contentSize(in: app)))")
        checkLayout("Both panels at the minimum", analysis: true, inToolbar: true)
        XCTAssertEqual(board.frame.width, 400, accuracy: 1)
        for control in [id.gameAnalyzeActionsMenu, id.gameAnalyzeMarkerMenu, id.gameAnalyzeBackToFork,
                        id.gameAnalyzePrevious, id.gameAnalyzeNext] {
            let frame = element(control, in: app).frame
            XCTAssertGreaterThanOrEqual(frame.minX, window.frame.minX, control)
            XCTAssertLessThanOrEqual(frame.maxX, window.frame.minX + 250, control)
        }

        resizeMacWindow(toContent: CGSize(width: 1200, height: 760), in: app)
        checkLayout("Both panels at the default size", analysis: true, inToolbar: true)
        let fullBoard = board.frame.width
        XCTAssertGreaterThan(fullBoard, 600)
        toggleAnalysis()
        checkLayout("Chat at the default size", analysis: false, inToolbar: false)
        XCTAssertEqual(board.frame.width, fullBoard, accuracy: 1)
        toggleAnalysis()
        XCTAssertTrue(pollUntil(timeout: 10) { tree.exists && toolbarClocks.allSatisfy(\.exists) })

        let wide = CGSize(width: 1440, height: 760)
        resizeMacWindow(toContent: wide, in: app, fromLeft: window.frame.maxX > wide.width + 8)
        checkLayout("Both panels in a wide window", analysis: true, inToolbar: false)
        XCTAssertEqual(board.frame.width, fullBoard, accuracy: 6, "Moving the clocks must not shrink the board.")

        // The sidebar returns on demand without replacing either game panel.
        let sidebar = macToolbarItem("Toggle sidebar", identifier: id.gameSidebarToggle, in: window)
        let leadingEdge = tree.frame.minX
        click(sidebar, name: "Show the sidebar")
        XCTAssertTrue(pollUntil(timeout: 8) { tree.frame.minX > leadingEdge + 100 && chat.exists })
        click(sidebar, name: "Hide the sidebar")
        XCTAssertTrue(pollUntil(timeout: 8) { abs(tree.frame.minX - leadingEdge) < 2 })
        setGameChatVisible(false, in: app)
        XCTAssertTrue(tree.exists, "Closing Chat keeps Analysis open.")
        resizeMacWindow(toContent: CGSize(width: 900, height: 600), in: app)
        XCTAssertGreaterThanOrEqual(board.frame.width, 400)
        // A corner drag can stop a few points short of 600 pt. Opening Chat
        // should change only the width and leave that actual height alone.
        let draggedHeight = contentSize(in: app)?.height
        let previousWindow = window.frame
        XCTAssertTrue(toolbarClocks.allSatisfy(\.exists), "The title bar keeps its clocks after a live resize.")
        openGameChat(in: app)
        let grew = pollUntil(timeout: 10) {
            guard let size = self.contentSize(in: app) else { return false }
            return size.width == minimum.width && size.height == draggedHeight && tree.exists
                && toolbarClocks.allSatisfy(\.exists)
        }
        if !grew {
            keepWindowScreenshots("Game – Reopened Chat", in: app)
            keepHierarchy(of: app, name: "Game – Reopened Chat")
        }
        XCTAssertTrue(grew, "Expected width \(minimum.width) and retained height \(String(describing: draggedHeight)), got \(String(describing: contentSize(in: app))). Window \(previousWindow) became \(window.frame).")
        XCTAssertEqual(board.frame.width, 400, accuracy: 1)
        click(toolbarClocks[0], name: "Open clock details from the toolbar")
        element("game.details", in: app)
        app.typeKey(.escape, modifierFlags: [])
        goBack(in: app)
        element(id.screenHome, in: app)
        resizeMacWindow(toContent: CGSize(width: 900, height: 600), in: app)
        XCTAssertTrue(macToolbarItem("Themes", identifier: id.homeThemes, in: window).exists(within: 5),
                      "Home gets its own title bar controls back after leaving the game.")
    }

    /// The Window menu also offers Left and Bottom, and both panel
    /// pickers offer Left. Only match a segment in the requested picker.
    private func macPanelChoice(_ title: String, picker: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: picker)
            .descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR title == %@", title, title)).firstMatch
    }

    func testMacGameLayoutWaitsForConfirmationsAndOtherSheets() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Play")
        element(id.gameBoard, in: app)

        func checkLayout(available: Bool, during: String) {
            let reset = macCommand("View", "Reset Game Layout", in: app)
            XCTAssertEqual(reset.isEnabled, available, during)
            app.typeKey(.escape, modifierFlags: [])
        }
        checkLayout(available: true, during: "Before a confirmation")
        macCommand("Game", "Pass…", in: app).click()
        let pass = app.sheets.containing(NSPredicate(
            format: "elementType == %lu AND title == %@", XCUIElement.ElementType.button.rawValue, "Dismiss"
        )).firstMatch
        XCTAssertTrue(pass.exists(within: 5))
        checkLayout(available: false, during: "Pass confirmation")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !pass.exists })

        macCommand("Help", "Keyboard Shortcuts", in: app).click()
        let guide = element("help.shortcuts", in: app)
        checkLayout(available: false, during: "Keyboard Shortcuts")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !guide.exists })

        app.typeKey("o", modifierFlags: [.command])
        let field = element("game.link.input", in: app)
        checkLayout(available: false, during: "Open Game Link")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !field.exists })
        checkLayout(available: true, during: "After dismissal")
    }

    func testMacGameLayoutWaitsForCoordinateEntryToClose() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1200, height: 760))
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Open a game")
        element(id.gameBoard, in: app)
        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        macCommand("Game", "Enter Coordinate…", in: app).click()
        let field = element("game.coordinate.field", in: app)
        let reset = macCommand("View", "Reset Game Layout", in: app)
        XCTAssertFalse(reset.isEnabled, "A layout command must not close Analysis under the coordinate sheet.")
        let view = app.menuBars.menuBarItems["View"]
        for title in ["Analysis Along the Bottom", "Swap Chat and Analysis"] {
            XCTAssertFalse(view.menuItems[title].firstMatch.isEnabled, title)
        }
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !field.exists })
        XCTAssertTrue(macCommand("View", "Reset Game Layout", in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testMacSameSpeedGameSwitchRestoresTheSecondBoardWithAnalysis() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let games = Contract.liveBannerCorrespondenceGameIDs
        let app = launchMac([Contract.liveGameBannerNavigationLaunchArgument, Contract.replayMainWindowLaunchArgument],
                            size: CGSize(width: 1180, height: 760))
        click(macHomeRowButton(id.homeGame(games[0]), in: app), name: "First correspondence game")
        element(id.gameDetail(games[0]), in: app)
        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        click(macToolbarItem("OrbitFox, your move", identifier: id.gameActiveGamesButton, in: mainWindow(app)),
              name: "Active games")
        let popover = element(id.gameActiveGamesPopover, in: app)
        let next = popover.descendants(matching: .button).matching(identifier: id.gameActiveGamesEntry(games[1])).firstMatch
        click(next, name: "Second correspondence game")
        element(id.gameDetail(games[1]), in: app)
        element(id.gameAnalyzeControlBar, in: app)
        app.typeKey("n", modifierFlags: [.shift, .command])
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let boards = scenes.containing(.any, identifier: id.gameDetail(games[1]))
        let studies = boards.containing(.any, identifier: id.gameAnalyzeControlBar)
        XCTAssertTrue(pollUntil(timeout: 12) { boards.count == 2 }, "Both windows should show the second game.")
        XCTAssertTrue(pollUntil(timeout: 5) { studies.count == 2 }, "An unchanged panel choice follows the game.")
    }

    func testMacSettingsCoverTracksTheOfflineWindow() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.activityStateLaunchArgument, Contract.ActivityFixtureState.challengeReceived.rawValue,
                             Contract.activityConnectionLaunchArgument, Contract.ActivityFixtureConnection.offline.rawValue],
                            size: CGSize(width: 1180, height: 760))
        let settings = openMacSettings(in: app)
        let home = app.windows.matching(identifier: "SceneWindow").containing(.any, identifier: id.screenHome)
        macCommand("Window", "Home", in: app).click()
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { home.count == 0 && settings.exists })
        macCommand("Superchat (Debug)", "Start", in: app).click()
        element(id.superchatCover, in: app)
        let reply = element(id.superchatCoverReply, in: app, matching: .textField)
        XCTAssertTrue(pollUntil(timeout: 10) {
            !reply.isEnabled && reply.value as? String == "Reconnecting…"
        }, "The reply in Settings should read Reconnecting… and be disabled.")
        keepWindowScreenshots("Settings under the offline cover", in: app)
    }

    func testMacSettingsDemoLeavesAnOpenNewGameFormIntact() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let settings = openMacSettings(in: app)
        selectMacSettingsTab("Gameplay", in: app)
        macCommand("Window", "Home", in: app).click()
        click(macHomeControl("New Game", identifier: id.homeNewGame, in: app), name: "New Game")
        let quick = element(id.quickMatchRecap, in: app)
        macCommand("Window", "Settings", in: app).click()
        let before = scenes.count
        click(element(id.settingsTryDemo, in: app), name: "Try It in a Demo Game")
        let demo = scenes.containing(.any, identifier: id.demoBoard)
        XCTAssertTrue(pollUntil(timeout: 10) {
            scenes.count == before + 1 && demo.count == 1 && quick.exists && settings.exists
        },
                      "Start the demo separately without replacing or covering the open form.")
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == before && demo.count == 0 && quick.exists })
    }

    func testMacTrialFromOptionsClosesTheSheetBeforeShowingTheDemo() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument, Contract.themeAccessLaunchArgument, "free"],
                            size: CGSize(width: 1200, height: 760))
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Play")
        element(id.gameBoard, in: app)
        click(macToolbarItem("Options", identifier: id.gameOptions, in: mainWindow(app)), name: "Game Options")
        element(id.screenGameOptions, in: app)
        click(element(id.themeAllThemes, in: app, matching: .button), name: "All themes")
        openMacTrialPage(in: app, browser: element(id.screenAllThemes, in: app))
        click(element(id.themeTryDemo, in: app), name: "Try Frost & Pine")
        let page = app.descendants(matching: .any).matching(identifier: id.screenThemePage).firstMatch
        XCTAssertTrue(pollUntil(timeout: 6) { !page.exists }, "Options cannot cover the trial board.")
        element(id.demoBoard, in: app)
        XCTAssertTrue(element(id.demoCaption, in: app).label.contains("Frost & Pine"))
        closeMacDemo(in: app)
        element(id.gameDetail(Contract.fixtureGameID), in: app)
    }

    func testMacTrialFromDetachedGameOpensItsOwnDemoWindow() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument, Contract.themeAccessLaunchArgument, "free"],
                            size: CGSize(width: 1180, height: 760))
        let scenes = app.windows.matching(identifier: "SceneWindow")
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Play")
        element(id.gameBoard, in: app)
        macCommand("Window", "Move Game to New Window", in: app).click()
        let games = scenes.containing(.any, identifier: id.gameDetail(Contract.fixtureGameID))
        XCTAssertTrue(pollUntil(timeout: 12) {
            scenes.count == 2 && games.count == 1 && scenes.containing(.any, identifier: id.screenHome).count == 1
        })
        macCommand("Surround", "Themes…", in: app).click()
        openMacTrialPage(in: app, browser: element(id.screenAllThemes, in: app))
        click(element(id.themeTryDemo, in: app), name: "Try Frost & Pine")
        let demos = scenes.containing(.any, identifier: id.demoBoard)
        XCTAssertTrue(pollUntil(timeout: 12) { demos.count == 1 && scenes.count == 3 && games.count == 1 })
        XCTAssertTrue(element(id.demoCaption, in: app).label.contains("Frost & Pine"))
        keepWindowScreenshots("A trial in its own window beside the game", in: app)
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { scenes.count == 2 && demos.count == 0 && games.count == 1 })
    }

    func testMacThemesFromADemoDoesNotOfferANestedTrial() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.themeAccessLaunchArgument, "free", Contract.demoGameLaunchArgument, "standard"],
                            size: CGSize(width: 1180, height: 760), screen: id.screenDemoGame)
        macCommand("Surround", "Themes…", in: app).click()
        openMacTrialPage(in: app, browser: element(id.screenAllThemes, in: app))
        element(id.themeBuy, in: app)
        XCTAssertFalse(app.buttons[id.themeTryDemo].exists, "A demo cannot present a second demo.")
        click(element(id.themeSheetDone, in: app), name: "Done")
        element(id.demoBoard, in: app)
    }

    func testMacGameLayoutMovesPanelsAndRemembersPositions() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1200, height: 760))
        let window = mainWindow(app)
        let view = app.menuBars.menuBarItems["View"].firstMatch
        let live = element(id.homeGame(Contract.fixtureGameID), in: app, matching: .button)
        func viewCommand(_ name: String, enabled: Bool = true, line: UInt = #line) {
            view.click()
            let item = view.menuItems[name].firstMatch
            XCTAssertTrue(item.exists(within: 5), name, line: line)
            XCTAssertEqual(item.isEnabled, enabled, name, line: line)
            if enabled { item.click() }
            else { app.typeKey(.escape, modifierFlags: []) }
        }
        viewCommand("Reset Game Layout", enabled: false)
        click(live, name: "Play")
        let board = element(id.gameBoard, in: app)
        let chat = element(id.gameChatLog, in: app)
        let tree = window.descendants(matching: .any).matching(identifier: id.gameAnalyzeTreeScroll).firstMatch
        viewCommand("Swap Chat and Analysis", enabled: false)
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertTrue(tree.exists(within: 5))
        viewCommand("Swap Chat and Analysis")
        XCTAssertTrue(pollUntil(timeout: 8) {
            chat.frame.maxX <= board.frame.minX && board.frame.maxX <= tree.frame.minX
        })
        keepWindowScreenshots("Game – Chat on the left", in: app)
        let layout = macToolbarItem("Game Layout", identifier: "game.layout", in: window)
        click(layout, name: "Choose panel positions")
        let bottom = macPanelChoice("Bottom", picker: "game.layout.analysis", in: app)
        click(bottom, name: "Put Analysis below the board")
        keepWindowScreenshots("Game – Panel choices", in: app)
        // Catalyst hides the board's accessibility subtree while the
        // popover is frontmost. Its frames return after dismissal.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 8) {
            tree.exists && chat.exists && board.exists &&
                tree.frame.minY >= board.frame.maxY && chat.frame.maxX <= board.frame.minX
        })
        let clock = element("game.clock.black", in: app)
        XCTAssertGreaterThanOrEqual(clock.frame.minX, board.frame.maxX)
        XCTAssertEqual(board.frame.width, 488, accuracy: 2)
        keepWindowScreenshots("Game – Analysis below", in: app)
        resizeMacWindow(toContent: CGSize(width: 900, height: 600), in: app)
        XCTAssertGreaterThanOrEqual(board.frame.width, 399)
        XCTAssertTrue(chat.exists && tree.exists)
        XCTAssertLessThanOrEqual(board.frame.maxY, tree.frame.minY)
        keepWindowScreenshots("Game – Analysis below at the minimum", in: app)
        goBack(in: app)
        element(id.screenHome, in: app)
        click(live, name: "Reopen game")
        XCTAssertTrue(pollUntil(timeout: 8) {
            chat.exists && board.exists && chat.frame.maxX <= board.frame.minX && !tree.exists
        }, "The next game remembers where Chat is. Analysis waits for a request.")
        setGameAnalyzing(true, in: app)
        XCTAssertGreaterThanOrEqual(tree.frame.minY, board.frame.maxY)
        viewCommand("Reset Game Layout")
        XCTAssertTrue(pollUntil(timeout: 8) { !tree.exists && board.frame.maxX <= chat.frame.minX })
    }

    func testMacDraggingPanelTitlesKeepsTheBoardAndOtherPanelOpen() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument],
                            size: CGSize(width: 1200, height: 760))
        let window = mainWindow(app)
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Play")
        let board = element(id.gameBoard, in: app)
        let chat = element(id.gameChatLog, in: app)
        let live = try XCTUnwrap(board.value as? String)
        func move(_ title: String, to destination: XCUICoordinate) {
            let heading = element("game.panel.\(title)", in: app)
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "game.panel.\(title)").count, 1)
            heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .click(forDuration: 0.2, thenDragTo: destination)
        }
        let left = window.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.4))
        let bottom = window.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.95))
        XCTAssertGreaterThanOrEqual(chat.frame.minX, board.frame.maxX)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.025)).click()
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String)?.contains("pending stone at A19") == true })
        let pending = board.value as? String
        move("chat", to: board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertGreaterThanOrEqual(chat.frame.minX, board.frame.maxX)
        XCTAssertEqual(board.value as? String, pending)
        move("chat", to: left)
        XCTAssertTrue(pollUntil(timeout: 8) { chat.frame.maxX <= board.frame.minX })
        XCTAssertEqual(board.value as? String, pending)
        keepWindowScreenshots("Chat moved with A19 still awaiting submission", in: app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live })

        app.typeKey("a", modifierFlags: [.command, .option])
        let tree = element(id.gameAnalyzeTreeScroll, in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { tree.frame.minX >= board.frame.maxX })
        let position = board.value as? String
        move("analysis", to: bottom)
        XCTAssertTrue(pollUntil(timeout: 8) {
            tree.exists && chat.exists && tree.frame.minY >= board.frame.maxY && chat.frame.maxX <= board.frame.minX
        })
        move("analysis", to: left)
        XCTAssertTrue(pollUntil(timeout: 8) {
            tree.exists && chat.exists && tree.frame.maxX <= board.frame.minX && chat.frame.minX >= board.frame.maxX
        })
        XCTAssertEqual(board.value as? String, position)
        keepWindowScreenshots("Analysis moved from the bottom to the left", in: app)
    }

    func testMacChatUpdatesKeepAStagedStoneAndAPinnedVariation() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument,
            Contract.incomingGameChatLaunchArgument,
        ], size: CGSize(width: 1180, height: 760), language: "en")
        click(element(id.homeGame(Contract.fixtureGameID), in: app), name: "Play")
        let board = element(id.gameBoard, in: app)
        openGameChat(in: app)
        app.typeKey("g", modifierFlags: [.control, .option, .command])
        let variationID = id.gameChatLine("incoming-0")
        let message = revealChatItem(variationID, in: app, matching: .button)
        board.hover()
        let live = try XCTUnwrap(board.value as? String)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.025)).click()
        let submit = app.buttons["Submit move"].firstMatch
        XCTAssertTrue(pollUntil(timeout: 5) {
            submit.exists && (board.value as? String)?.contains("pending stone at A19") == true
        })
        let pending = try XCTUnwrap(board.value as? String)
        center(of: message).hover()
        // Wait past the pointer dwell. Escape must still belong to the stone.
        XCTAssertFalse(pollUntil(timeout: 1) { board.value as? String != pending || !submit.exists })
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live && !submit.exists })

        board.hover()
        center(of: message).hover()
        XCTAssertTrue(pollUntil(timeout: 5) { board.label == "Board preview" })
        click(message, name: "Pin the incoming variation")
        assertSelected(variationID, in: app)
        board.hover()
        let pinned = try XCTUnwrap(board.value as? String)
        XCTAssertNotEqual(pinned, live)
        app.typeKey("g", modifierFlags: [.control, .option, .command])
        element(id.gameChatLine("incoming-1"), in: app)
        assertSelected(variationID, in: app)
        XCTAssertEqual(board.value as? String, pinned)
        keepWindowScreenshots("Game chat received another line while pinned", in: app)
        click(message, name: "Return to the live game")
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live })
    }

    /// The pointer can still be over a chat line from the last window.
    /// Check the fixture’s live position before recording any previews.
    private func liveChatPosition(on board: XCUIElement, line: UInt = #line) -> String {
        board.hover()
        let live = "position:101:cq"
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live }, line: line)
        return live
    }

    func testMacChatPointerReturnsToThePinnedPreview() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.compatibilityScreenshotLaunchArgument,
            Contract.compatibilitySceneLaunchArgument, Contract.CompatibilityScene.gameChat.rawValue,
        ], size: CGSize(width: 1200, height: 760), screen: id.gameBoard)
        let board = element(id.gameBoard, in: app)
        let live = liveChatPosition(on: board)
        let variationID = id.gameChatLine("app-store-chat-variation")
        let message = revealChatItem(variationID, in: app, matching: .button)
        center(of: message).hover()
        XCTAssertTrue(pollUntil(timeout: 5) {
            (board.value as? String)?.hasPrefix("variation:91:ii-hh-hi-cq") == true
        })
        assertNotSelected(variationID, in: app)
        board.hover()
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live })
        click(message, name: "Pin this variation")
        assertSelected(variationID, in: app)
        let pinned = try XCTUnwrap(board.value as? String)
        let move = revealChatItem(id.gameChatMove(91), in: app, matching: .button)
        center(of: move).hover()
        XCTAssertTrue(pollUntil(timeout: 5) {
            (board.value as? String)?.hasPrefix("position:91:") == true
        })
        board.hover()
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == pinned })
        assertSelected(variationID, in: app)
        click(message, name: "Unpin this variation")
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == live })
    }

    func testMacChatVariationOpensInAnalysisOnlyOnRequest() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.compatibilityScreenshotLaunchArgument,
            Contract.compatibilitySceneLaunchArgument, Contract.CompatibilityScene.gameChat.rawValue,
        ], size: CGSize(width: 1200, height: 760), screen: id.gameBoard)
        let board = element(id.gameBoard, in: app)
        let original = liveChatPosition(on: board)
        let messageID = id.gameChatLine("app-store-chat-variation")
        let message = revealChatItem(messageID, in: app, matching: .button)
        let controls = app.descendants(matching: .any).matching(identifier: id.gameAnalyzeControlBar).firstMatch
        click(message, name: "Preview the variation")
        assertSelected(messageID, in: app)
        XCTAssertFalse(controls.exists)
        let preview = board.value as? String
        XCTAssertTrue(preview?.hasPrefix("variation:91:ii-hh-hi-cq") == true)
        center(of: message).rightClick()
        let open = app.menuItems["Open in Analysis"].firstMatch
        XCTAssertTrue(open.exists(within: 5))
        open.click()
        XCTAssertTrue(controls.exists(within: 5))
        assertNotSelected(messageID, in: app)
        XCTAssertEqual(board.value as? String, preview)
        let tip = id.gameAnalysisPosition(baseMoveNumber: 91, movePath: ["ii", "hh", "hi", "cq"])
        assertSelected(tip, in: app)
        keepWindowScreenshots("Game – Shared variation in Analysis", in: app)
        setGameAnalyzing(false, in: app)
        XCTAssertEqual(board.value as? String, original)
        XCTAssertTrue(message.exists)
    }

    func testMacViewMenuNamesPlaybackWhenAnalysisIsDisabled() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        // The static Analysis screenshot has no window command target.
        // Open the same game from Home with its actual menu commands.
        let app = launchMac([
            Contract.compatibilityScreenshotLaunchArgument,
            Contract.compatibilitySceneLaunchArgument, Contract.CompatibilityScene.home.rawValue,
            Contract.analysisDisabledLaunchArgument,
        ], size: CGSize(width: 1200, height: 760))
        click(element(id.homeGame(Contract.screenshotPrimaryGameID), in: app), name: "Open the game without Analysis")
        element(id.gameBoard, in: app)
        macCommand("View", "Playback", in: app).click()
        let bar = element(id.gameAnalyzeControlBar, in: app)
        let bottom = macCommand("View", "Playback Along the Bottom", in: app)
        let items = app.menuBars.menuBarItems["View"].firstMatch.menuItems
        XCTAssertTrue(items["Playback"].firstMatch.isEnabled)
        XCTAssertTrue(items["Swap Chat and Playback"].firstMatch.exists)
        XCTAssertFalse(items["Swap Chat and Analysis"].firstMatch.exists)
        XCTAssertFalse(items["Analysis Along the Bottom"].firstMatch.exists)
        XCTAssertTrue(bottom.isEnabled)
        bottom.click()
        let board = element(id.gameBoard, in: app)
        XCTAssertTrue(pollUntil(timeout: 8) { bar.frame.minY >= board.frame.maxY })
        app.typeKey("l", modifierFlags: [.command])
        XCTAssertFalse(app.textFields["game.coordinate.field"].firstMatch.exists)
        XCTAssertFalse(macCommand("Game", "Enter Coordinate…", in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        keepWindowScreenshots("Playback below a game with Analysis disabled", in: app)
    }

    func testMacPublicGamesLaunchesWithIncreasedContrast() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.compatibilityScreenshotLaunchArgument,
            Contract.compatibilitySceneLaunchArgument, Contract.CompatibilityScene.publicGames.rawValue,
            Contract.catalystAccessibilityLaunchArgument,
            Contract.appearanceLaunchArgument, "dark",
        ], size: CGSize(width: 900, height: 600), screen: id.screenPublicGames)
        let geometry = element(id.catalystWindowGeometry, in: app)
        let refresh = macToolbarItem("Refresh public games", identifier: "publicGames.refresh", in: mainWindow(app))
        XCTAssertTrue(pollUntil(timeout: 5) {
            (geometry.value as? String)?.hasSuffix("|high-contrast-ax3") == true &&
                refresh.exists && refresh.frame.width >= 32
        })
        XCTAssertFalse(refresh.isEnabled, "The offline feed cannot refresh over the network.")
        keepWindowScreenshots("Public Games at increased contrast", in: app)
    }

    func testMacDirectGameLaunchKeepsEachToolbarButton() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.compatibilityScreenshotLaunchArgument,
            Contract.compatibilitySceneLaunchArgument, Contract.CompatibilityScene.gameAnalysis.rawValue,
            Contract.themeLaunchArgument, "flowingInk",
        ], size: CGSize(width: 1200, height: 760), screen: id.gameBoard)
        let window = mainWindow(app)
        // The avatar placeholder once became a native menu containing
        // only its initial. Check the first frame without resizing first.
        let next = macToolbarItems(in: window).matching(identifier: "game.mac.nextTurn").firstMatch
        let conditional = macToolbarItem("Conditional moves", identifier: id.gameConditionalButton, in: window)
        let analysis = gameAnalyzeControl(in: app)
        let chat = gameChatControl(in: app)
        let controls = [next, conditional, analysis, chat]
        // Catalyst can report no hit point for the embedded next-turn
        // button. Check its layout and destination here. This screenshot
        // scene pins the current game, so the Home journey tests switching.
        let ready = pollUntil(timeout: 10) {
            let bounds = window.frame
            return controls.allSatisfy {
                $0.exists && $0.isEnabled && $0.frame.width >= 32 && bounds.contains($0.frame)
            }
        }
        keepWindowScreenshots("Direct launch with the next turn and conditional moves", in: app)
        guard ready else {
            keepHierarchy(of: app, name: "Game toolbar on launch")
            return XCTFail("Expected separate next turn, conditional moves, Analysis and Chat buttons.")
        }
        for (left, right) in zip(controls, controls.dropFirst()) {
            XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX)
            XCTAssertEqual(left.frame.midY, right.frame.midY, accuracy: 3)
        }
        XCTAssertTrue(analysis.isSelected)
        click(chat, name: "Open Chat beside Analysis")
        element(id.gameChatLog, in: app)
        XCTAssertTrue(analysis.isSelected)
        click(analysis, name: "Close Analysis without closing Chat")
        XCTAssertTrue(pollUntil(timeout: 5) { !analysis.isSelected && chat.isSelected })
        click(conditional, name: "Show the conditional moves plan")
        let plan = element(id.gameConditionalPopover, in: app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !plan.exists })
        XCTAssertTrue((next.value as? String)?.hasPrefix("IndigoCrane, ") == true)
    }

    func testMacChatKeepsTheUnreadCountWhenOnlyItsIconFits() throws {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.compatibilityScreenshotLaunchArgument,
            Contract.compatibilitySceneLaunchArgument, Contract.CompatibilityScene.gameAnalysis.rawValue,
            Contract.themeLaunchArgument, "flowingInk",
        ], size: CGSize(width: 1200, height: 760), screen: id.gameBoard)
        let chat = gameChatControl(in: app)
        XCTAssertTrue(chat.exists(within: 5))
        let count = try XCTUnwrap(chat.value as? String)
        XCTAssertGreaterThan(Int(count) ?? 0, 0)
        let fullWidth = chat.frame.width
        resizeMacWindow(toContent: CGSize(width: 900, height: 600), in: app)
        XCTAssertTrue(pollUntil(timeout: 8) {
            chat.frame.width < fullWidth && chat.frame.width >= 32 && chat.value as? String == count
        })
        keepWindowScreenshots("Unread chat in the smallest toolbar slot", in: app)
        click(chat, name: "Read game chat")
        element(id.gameChatLog, in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { chat.isSelected && (chat.value as? String ?? "").isEmpty })
    }

    /// The app itself has no hit point on Mac. Scroll inside Home's window,
    /// then click the visible board or its Conditional moves button.
    private func macHomeRowButton(_ identifier: String, in app: XCUIApplication,
                                  file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let window = mainWindow(app)
        let button = app.buttons.matching(identifier: identifier).firstMatch
        for _ in 0..<5 {
            if button.exists && !button.frame.isEmpty && window.frame.contains(button.frame) { return button }
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6))
                .scroll(byDeltaX: 0, deltaY: -200)
        }
        XCTAssertTrue(button.exists && !button.frame.isEmpty && window.frame.contains(button.frame),
                      "Expected the Home button inside its window", file: file, line: line)
        return button
    }

    func testMacGameModeButtons() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let gameID = Contract.conditionalMovesFixtureGameID
        // A live game and Flowing Ink each add an item beside the three modes.
        let app = launchMac([
            Contract.liveGameBannerNavigationLaunchArgument,
            Contract.liveGameBannerConditionalMovesLaunchArgument,
            Contract.themeLaunchArgument, "flowingInk",
        ], size: CGSize(width: 900, height: 600))
        let window = mainWindow(app)
        let game = macHomeRowButton(id.homeGame(gameID), in: app)
        click(game, name: "Open the game with conditional moves")
        element(id.gameDetail(gameID), in: app)
        let chat = element(id.gameChatLog, in: app)
        let toolbar = macToolbarItems(in: window)
        let conditional = macToolbarItem("Conditional moves", identifier: id.gameConditionalButton, in: window)
        let modes = [conditional, gameAnalyzeControl(in: app), gameChatControl(in: app)]
        let clocks = ["game.clock.black", "game.clock.white"].map { toolbar.matching(identifier: $0).firstMatch }

        func checkToolbar(width: CGFloat, analysis: Bool, line: UInt = #line) {
            let ready = pollUntil(timeout: 10) {
                self.contentSize(in: app)?.width == width && chat.exists
                    && (modes + clocks).allSatisfy { $0.exists && !$0.frame.isEmpty && window.frame.contains($0.frame) }
            }
            keepWindowScreenshots("Game – Conditional moves at \(Int(width)) pt", in: app)
            if !ready { keepHierarchy(of: app, name: "Game mode buttons") }
            XCTAssertTrue(ready, "Expected three modes and both clocks in the toolbar with Chat open.", line: line)
            guard ready else { return }
            XCTAssertTrue(gameChatControl(in: app).isSelected, line: line)
            XCTAssertEqual(gameAnalyzeControl(in: app).isSelected, analysis, line: line)
            XCTAssertTrue((clocks[0].value as? String)?.hasPrefix("Their move") == true, line: line)
            XCTAssertGreaterThanOrEqual(clocks[1].frame.minX - clocks[0].frame.maxX, 7, line: line)
            XCTAssertLessThanOrEqual(clocks[1].frame.maxX, conditional.frame.minX, line: line)
            let frames = modes.map(\.frame).sorted { $0.minX < $1.minX }
            for frame in frames {
                XCTAssertGreaterThanOrEqual(min(frame.width, frame.height), 32, "\(frame)", line: line)
            }
            for (left, right) in zip(frames, frames.dropFirst()) {
                XCTAssertGreaterThanOrEqual(right.minX - left.maxX, 5, "\(left) beside \(right)", line: line)
            }
        }
        checkToolbar(width: 900, analysis: false)
        click(conditional, name: "Conditional moves")
        element(id.gameConditionalPopover, in: app)
        element(id.gameConditionalPopoverTitle, in: app)
        let branch = id.gameConditionalVariation(Contract.conditionalMovesFixtureBranchIDs[1])
        click(element(branch, in: app, matching: .button), name: "Analyze the second conditional variation")
        element(id.gameAnalyzeControlBar, in: app)
        func position(_ path: [String]) -> String {
            id.gameAnalysisPosition(baseMoveNumber: Contract.conditionalMovesFixtureRootMoveNumber,
                                    movePath: path)
        }
        let selected = Contract.conditionalMovesFixturePaths[1]
        assertSelected(position(selected), in: app)
        checkToolbar(width: 962, analysis: true)
        let tip = element(position(selected), in: app)
        let parent = element(position(Array(selected.dropLast())), in: app)
        let siblingID = position(Contract.conditionalMovesFixturePaths[2])
        let sibling = element(siblingID, in: app)
        XCTAssertEqual(tip.frame.midY - parent.frame.midY, 28, accuracy: 1)
        XCTAssertEqual(abs(sibling.frame.midX - tip.frame.midX), 28, accuracy: 1)
        click(sibling, name: "Select the neighboring conditional line")
        assertSelected(siblingID, in: app)
        assertNotSelected(position(selected), in: app)
    }

    /// A restored frame can replace the requested size. If necessary, resize
    /// the actual window before measuring its controls or opening a sheet.
    private func minimumMacFixture(_ arguments: [String], screen: String, language: String? = nil,
                                   file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        let app = launchApp(additionalLaunchArguments: arguments + [
            SurroundUITestContract.catalystWindowSizeLaunchArgument, "900x600",
        ], language: language)
        element(screen, in: app, file: file, line: line)
        let minimum = CGSize(width: 900, height: 600)
        let atMinimum = pollUntil(timeout: 5) { self.contentSize(in: app, isAbout: minimum) }
        if !atMinimum {
            resizeMacWindow(toContent: minimum, in: app, file: file, line: line)
        }
        return app
    }

    func testMacPausedToolbarClocks() {
        typealias Contract = SurroundUITestContract
        let app = minimumMacFixture([
            Contract.compatibilityScreenshotLaunchArgument,
            Contract.compatibilitySceneLaunchArgument, Contract.CompatibilityScene.activeGameBoard.rawValue,
            Contract.gameDetailDesignArtboardLaunchArgument, "79",
            Contract.gameDetailClockStateLaunchArgument, "paused",
        ], screen: Contract.AccessibilityID.gameBoard)
        let toolbar = macToolbarItems(in: mainWindow(app))
        let clocks = ["game.clock.black", "game.clock.white"].map { toolbar.matching(identifier: $0).firstMatch }
        XCTAssertTrue(pollUntil(timeout: 10) { clocks.allSatisfy { $0.exists && !$0.frame.isEmpty } })
        keepWindowScreenshots("Game – Paused correspondence clocks", in: app)
        let values = clocks.compactMap { $0.value as? String }
        XCTAssertEqual(values.filter { $0.hasPrefix("Their move") }.count, 1)
        XCTAssertEqual(values.filter { $0.contains("Weekend") }.count, 2,
                       "Each player’s clock still announces the shared pause reason.")
    }

    func testMacHomeLayoutAndThemes() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.homeStatesLaunchArgument,
            Contract.appearanceLaunchArgument, "dark",
            Contract.newThemesLaunchArgument,
            Contract.themeAccessLaunchArgument, "free",
        ], size: CGSize(width: 1200, height: 760))
        let window = mainWindow(app)
        XCTAssertTrue(pollUntil(timeout: 10) { window.title == "Home" })
        // Five correspondence turns, including scoring, plus the live game.
        let heading = macToolbarItems(in: window).matching(NSPredicate(
            format: "label CONTAINS %@ OR title CONTAINS %@", "6 games on your move", "6 games on your move"
        )).firstMatch
        XCTAssertTrue(heading.exists(within: 5))
        XCTAssertFalse(window.descendants(matching: .any).matching(identifier: id.homeAppearance).firstMatch.exists)
        let live = element(id.homeGame(Contract.fixtureGameID), in: app, matching: .button)
        let boards = [Contract.homeStatesLowTimeGameID, Contract.homeStatesPausedGameID,
                      Contract.homeStatesStoneRemovalGameID, Contract.homeStatesUnknownClockGameID,
                      Contract.homeStatesUnknownClockScoringGameID].map {
            element(id.homeGame($0), in: app, matching: .button)
        }
        func firstRowCount() -> Int {
            let frames = boards.map(\.frame)
            let top = frames.map(\.minY).min() ?? 0
            return frames.filter { abs($0.minY - top) < 2 }.count
        }
        func checkRowBoard(_ board: XCUIElement, line: UInt = #line) {
            let frame = board.frame
            XCTAssertEqual(frame.width, 120, accuracy: 1, line: line)
            XCTAssertEqual(frame.height, 120, accuracy: 1, line: line)
        }
        func checkListAlignment(line: UInt = #line) {
            let liveName = element(id.homeGamePlayerInfo(Contract.fixtureGameID), in: app)
            let rowName = element(id.homeGamePlayerInfo(Contract.homeStatesLowTimeGameID), in: app)
            XCTAssertEqual(live.frame.minX, boards[0].frame.minX, accuracy: 1, line: line)
            XCTAssertEqual(liveName.frame.minX, rowName.frame.minX, accuracy: 1, line: line)
            XCTAssertEqual(rowName.frame.minX - boards[0].frame.maxX, 12, accuracy: 1, line: line)
        }
        checkRowBoard(live)
        let columns = firstRowCount()
        XCTAssertGreaterThan(columns, 1)
        let themes = macHomeControl("Themes", identifier: id.homeThemes, in: app)
        func resizeToMinimum(line: UInt = #line) {
            // Drag past the minimum so a single drag reaches the exact
            // size even if the pointer stops a few points short.
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -2, dy: -2))
            corner.click(forDuration: 0.6, thenDragTo: corner.withOffset(CGVector(dx: -350, dy: -210)))
            XCTAssertTrue(pollUntil(timeout: 5) {
                self.contentSize(in: app) == CGSize(width: 900, height: 600)
            }, "One live resize should reach the minimum content size.", line: line)
        }
        let titleBarY = themes.frame.midY - window.frame.minY
        func checkTitleBar(line: UInt = #line) {
            XCTAssertTrue(heading.exists(within: 5), line: line)
            XCTAssertTrue(themes.exists(within: 5), line: line)
            XCTAssertEqual(themes.frame.midY - window.frame.minY, titleBarY, accuracy: 1, line: line)
        }
        func hasNews() -> Bool {
            let description = [themes.title, themes.label, String(describing: themes.value ?? "")]
            return description.contains { $0.contains("4") }
                || macToolbarItems(in: window).matching(identifier: id.themeNewCount).firstMatch.exists
        }
        keepWindowScreenshots("Home – Boards in Dark Mode at 1200 × 760", in: app)
        XCTAssertTrue(hasNews(), "Themes counts the four new themes before the first visit.")
        click(themes, name: "Themes")
        let sheet = element(id.screenAllThemes, in: app)
        let first = element(id.themeOption("standard"), in: app).frame
        let fifth = element(id.themeOption("flowingInk"), in: app).frame
        let tiles = sheet.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", id.themeOption("")))
        let frames = tiles.allElementsBoundByIndex.map(\.frame).filter { !$0.isEmpty }
        XCTAssertEqual(fifth.minY, first.minY, accuracy: 1, "All five free themes fit across the Mac sheet.")
        XCTAssertEqual(frames.filter { abs($0.minY - first.minY) < 1 }.count, 5)
        XCTAssertTrue(frames.contains { abs($0.minX - first.minX) < 1 && $0.minY >= first.maxY - 1 },
                      "The next row starts beneath the first tile.")
        keepWindowScreenshots("Home – All Themes", in: app)
        click(element(id.themeSheetDone, in: app), name: "Done")
        XCTAssertTrue(pollUntil(timeout: 10) { !sheet.exists && themes.exists && !hasNews() },
                      "Opening All Themes clears the badge.")

        func choose(_ title: String) {
            click(macHomeControl(title, identifier: title, in: app), name: title)
        }
        choose("List")
        XCTAssertTrue(pollUntil(timeout: 10) { abs(boards[0].frame.width - 120) < 1 })
        checkRowBoard(boards[0])
        checkRowBoard(live)
        checkListAlignment()
        checkTitleBar()
        keepWindowScreenshots("Home – List in Dark Mode at 1200 × 760", in: app)
        // Popping a game can leave an empty toolbar even though Home has
        // returned and the window still has its correct title.
        click(live, name: "Open the live game")
        element(id.gameDetail(Contract.fixtureGameID), in: app)
        goBack(in: app)
        checkTitleBar()
        resizeToMinimum()
        checkRowBoard(boards[0])
        checkRowBoard(live)
        checkListAlignment()
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.64)).hover()
        checkTitleBar()
        keepWindowScreenshots("Home – List at 900 × 600 after a live resize", in: app)
        for (title, identifier) in [("Themes", id.homeThemes), ("New Game", id.homeNewGame),
                                    ("Preferred Settings", id.homePreferredSettings)] {
            let item = macHomeControl(title, identifier: identifier, in: app)
            XCTAssertFalse(item.frame.isEmpty)
            XCTAssertTrue(window.frame.contains(item.frame), "\(title) is inside the narrow window.")
        }
        choose("Boards")
        XCTAssertTrue(pollUntil(timeout: 10) { boards[0].frame.width >= 266 })
        XCTAssertLessThan(firstRowCount(), columns, "The grid wraps as the window narrows.")
        for board in boards {
            XCTAssertGreaterThanOrEqual(board.frame.width, 266)
            XCTAssertEqual(board.frame.width, boards[0].frame.width, accuracy: 1,
                           "A partial last row keeps the full row’s column width.")
            XCTAssertEqual(board.frame.width, board.frame.height, accuracy: 1)
            XCTAssertLessThanOrEqual(board.frame.maxX, window.frame.maxX)
        }
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.64)).hover()
        checkTitleBar()
        keepWindowScreenshots("Home – Boards at 900 × 600 after a live resize", in: app)
        choose("List")
        XCTAssertTrue(pollUntil(timeout: 10) { abs(boards[0].frame.width - 120) < 1 })
        checkTitleBar()
        resizeMacWindow(toContent: CGSize(width: 1100, height: 710), in: app)
        checkTitleBar()
        resizeToMinimum()
        checkTitleBar()
    }

    func testMacNewGameFitsTranslatedGameAndSpeedChoices() {
        let id = SurroundUITestContract.AccessibilityID.self
        let arguments = [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.quickMatch.rawValue,
            SurroundUITestContract.quickMatchFromHomeLaunchArgument,
        ]
        let labels = [("de", "Offene Herausforderungen"), ("pt-BR", "Por correspondência"),
                      ("vi", "Thời gian thực"), ("th", "เรียลไทม์")]
        for (language, title) in labels {
            // Opening a sheet before Catalyst finishes restoring the window
            // can block resizing and leave the sheet at the previous width.
            let app = minimumMacFixture(arguments, screen: id.screenHome, language: language)
            app.typeKey("n", modifierFlags: [.command])
            element(id.quickMatchRecap, in: app)
            let choice = app.descendants(matching: .any)
                .matching(NSPredicate(format: "title == %@ OR label == %@", title, title)).firstMatch
            let font = UIFont.systemFont(ofSize: 13, weight: .medium)
            let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
            keepWindowScreenshots("New Game – \(language)", in: app)
            XCTAssertTrue(pollUntil(timeout: 5) {
                choice.exists && choice.frame.width >= textWidth
            }, "The \(language) translation should fit without truncating \(title).")
            let rapid = element(id.quickMatchClockValues("rapid"), in: app)
            let oneBoardHeight = rapid.frame.height
            let find = element(id.quickMatchFind, in: app)
            click(element(id.quickMatchBoardSize(13), in: app), name: "Include 13 by 13")
            click(element(id.quickMatchBoardSize(19), in: app), name: "Include 19 by 19")
            let live = element(id.quickMatchClockValues("live"), in: app)
            XCTAssertTrue(pollUntil(timeout: 5) {
                rapid.label.contains("19×19") && rapid.label.contains("13×13") &&
                    rapid.frame.height <= oneBoardHeight + 1 && live.frame.maxY < find.frame.minY
            }, "All three \(language) clock columns must fit without breaking system names across lines.")
            // The last line sits inside the scroll view. The persistent
            // footer starts 16 points above its 24-point default button.
            let waiting = element(id.quickMatchWaitingLegend, in: app)
            let popular = element(id.quickMatchPopularLegend, in: app)
            XCTAssertTrue(pollUntil(timeout: 5) {
                max(waiting.frame.maxY, popular.frame.maxY) <= find.frame.midY - 28
            }, "The \(language) legend should fit above the footer before scrolling.")
            keepWindowScreenshots("Three clock columns – \(language)", in: app)
            click(macNewGameClose(in: app), name: "Close New Game")
            XCTAssertTrue(pollUntil(timeout: 5) { !find.exists })
            app.terminate()
        }
    }

    func testMacPanelDirectionsAndChatUseFrenchLabels() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1200, height: 760),
                            language: "fr")
        let window = mainWindow(app)
        click(element(id.homeGame(Contract.fixtureGameID), in: app, matching: .button), name: "Open a game")
        let board = element(id.gameBoard, in: app)
        let chat = element(id.gameChatLog, in: app)
        let toggle = macToolbarItem("Discussion", identifier: id.gameDisplayModePicker + ".chat", in: window)
        XCTAssertTrue(pollUntil(timeout: 5) { toggle.exists && toggle.frame.width > 80 },
                      "The French Chat label should have room beside its symbol.")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: id.gameChatInput).count, 1)
        let send = app.buttons.matching(identifier: id.gameChatSend)
            .matching(NSPredicate(format: "label == 'Envoyer un message' OR title == 'Envoyer un message'"))
        XCTAssertTrue(send.firstMatch.exists(within: 5), "The Send button should name the action.")
        let layout = macToolbarItem("Disposition de la partie", identifier: "game.layout", in: window)
        click(layout, name: "Choose panel positions")
        // "Left" as a game status translates as "Quitté", a different word.
        let left = macPanelChoice("Gauche", picker: "game.layout.chat", in: app)
        keepWindowScreenshots("Game layout – French", in: app)
        click(left, name: "Place the chat to the left of the board")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 8) {
            chat.exists && board.exists && chat.frame.maxX <= board.frame.minX
        })
    }

    func testMacNewGameUsesNativeSelectionsAndKeepsSearchActionsSeparate() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([], size: CGSize(width: 900, height: 600))
        tap(id.homeNewGame, in: app)
        let recap = element(id.quickMatchRecap, in: app)
        let find = element(id.quickMatchFind, in: app, matching: .button)
        let close = macNewGameClose(in: app)
        let nine = element(id.quickMatchBoardSize(9), in: app)
        let rapid = element(id.quickMatchSpeed("rapid"), in: app)
        XCTAssertEqual(close.frame.midY, find.frame.midY, accuracy: 3)
        XCTAssertLessThan(close.frame.midX, find.frame.midX)
        XCTAssertGreaterThan(find.frame.minY, rapid.frame.maxY)
        XCTAssertTrue(find.isEnabled)
        click(nine, name: "Deselect the only board size")
        XCTAssertTrue(pollUntil(timeout: 5) { !find.isEnabled })
        click(nine, name: "Select 9 by 9")
        click(rapid, name: "Deselect the only speed")
        XCTAssertTrue(pollUntil(timeout: 5) { !find.isEnabled })
        click(rapid, name: "Select Rapid")
        XCTAssertTrue(pollUntil(timeout: 5) { find.isEnabled && recap.label.contains("Rapid") })
        let thirteen = element(id.quickMatchBoardSize(13), in: app)
        let nineteen = element(id.quickMatchBoardSize(19), in: app)
        click(thirteen, name: "Also play 13 by 13")
        click(nineteen, name: "Compare all three board sizes")
        let clocks = element(id.quickMatchClockValues("rapid"), in: app)
        XCTAssertTrue(pollUntil(timeout: 5) {
            ["9×9", "13×13", "19×19", "Fischer", "Byo-Yomi"].allSatisfy { clocks.label.contains($0) }
        })
        XCTAssertLessThan(rapid.frame.maxX, clocks.frame.minX)
        XCTAssertLessThan(clocks.frame.maxY, find.frame.minY)
        keepWindowScreenshots("New Game at minimum window size", in: app)
        click(nineteen, name: "Remove 19 by 19")
        click(thirteen, name: "Return to 9 by 9")

        app.typeKey(.return, modifierFlags: [])
        let searching = element(id.quickMatchSearching, in: app)
        element(id.quickMatchCancel, in: app, matching: .button)
        XCTAssertFalse(rapid.isEnabled)
        XCTAssertFalse(nine.isEnabled)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(searching.exists, "Return must not withdraw the search.")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: stateSettleTimeout) { !recap.exists })
        element(id.screenHome, in: app)
    }

    func testMacHomeNewGameAndPreferredSettings() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let arguments = [
            Contract.compatibilityScreenshotLaunchArgument,
            Contract.compatibilitySceneLaunchArgument, Contract.CompatibilityScene.home.rawValue,
        ]
        func openAndCloseNewGame(in app: XCUIApplication, screenshot: String) {
            element(id.homeGame(Contract.screenshotNextGameID), in: app)
            let window = mainWindow(app)
            // Keep a board's hover tooltip out of the screenshot after relaunch.
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.64)).hover()
            let newGame = macHomeControl("New Game", identifier: id.homeNewGame, in: app)
            XCTAssertTrue(window.frame.contains(newGame.frame))
            keepWindowScreenshots(screenshot, in: app)

            // Catalyst can report a hosted toolbar button as unhittable.
            // Click the control and verify the composer itself at both widths.
            click(newGame, name: "New Game")
            let quickMatch = element(id.quickMatchRecap, in: app)
            click(macNewGameClose(in: app), name: "Close New Game")
            XCTAssertTrue(pollUntil(timeout: 10) { !quickMatch.exists })
        }

        // Restoring a narrow frame while the wider Home appeared could
        // leave three empty toolbar slots above a fully populated board list.
        let narrow = launchMac(arguments, size: CGSize(width: 900, height: 600))
        openAndCloseNewGame(in: narrow, screenshot: "Home – Before relaunch at 900 × 600")
        narrow.terminate()

        let app = launchMac(arguments, size: CGSize(width: 1200, height: 760))
        openAndCloseNewGame(in: app, screenshot: "Home – Correspondence and history")
        tap(id.homePreferredSettings, in: app)
        let edit = macPreferredSettingMenuItem(id.homePreferredSettingsEdit, title: "Edit Preferred Settings", in: app)
        edit.click()
        let done = element(id.preferredSettingsDone, in: app, matching: .button)
        func opponentButton(_ index: Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(
                format: "identifier == %@ AND (label BEGINSWITH %@ OR title BEGINSWITH %@)",
                id.preferredSetting(index), "Select your opponent", "Select your opponent"
            )).firstMatch
        }
        let first = opponentButton(0)
        let second = opponentButton(1)
        XCTAssertTrue(pollUntil(timeout: stateSettleTimeout) {
            first.exists && second.exists && first.isHittable && second.isHittable
        }, "Both saved setups should be usable before scrolling.")
        XCTAssertLessThan(first.frame.maxX, second.frame.minX)
        XCTAssertEqual(first.frame.midY, second.frame.midY, accuracy: 1)
        XCTAssertTrue((first.value as? String)?.contains("Live 9×9") == true)
        XCTAssertTrue((second.value as? String)?.contains("Correspondence 19×19") == true)
        XCTAssertLessThan(max(first.frame.maxY, second.frame.maxY), done.frame.minY)
        keepWindowScreenshots("Preferred Settings – actions above the footer", in: app)
    }

    private func macPreferredSettingMenuItem(_ identifier: String, title: String, in app: XCUIApplication,
                                            file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let item = app.menuItems.matching(NSPredicate(
            format: "identifier == %@ OR title BEGINSWITH %@ OR label BEGINSWITH %@ OR value BEGINSWITH %@",
            identifier, title, title, title
        )).firstMatch
        if !item.exists(within: 5) {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Preferred Settings – missing \(title)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            XCTFail("Expected \(title) in Preferred Settings.", file: file, line: line)
        }
        return item
    }

    private func closeMacDemo(in app: XCUIApplication) {
        goBack(in: app)
    }

    func testMacDemoTravelsWithItsBoardAndReturnsToHome() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.themeAccessLaunchArgument, "free",
            Contract.demoGameLaunchArgument, "frostPine",
        ], size: CGSize(width: 1200, height: 760), screen: id.screenDemoGame)
        let window = mainWindow(app)
        let board = element(id.demoBoard, in: app)
        let picker = element(id.demoTray, in: app)
        let caption = element(id.demoCaption, in: app)
        let submit = element(id.demoSubmit, in: app)
        let clock = element("game.clock.black", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) {
            clock.frame.maxX <= board.frame.minX && board.frame.maxX <= picker.frame.minX
        })
        XCTAssertTrue(caption.label.contains("Your theme stays Classic"))
        XCTAssertEqual(board.value as? String, "move 10, black to play")
        XCTAssertFalse(submit.isEnabled)
        keepWindowScreenshots("Demo – Trial theme", in: app)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(pollUntil(timeout: 5) { submit.isEnabled })
        resizeMacWindow(toContent: CGSize(width: 900, height: 600), in: app)
        element("game.mac.toolbarClocks", in: app)
        XCTAssertGreaterThanOrEqual(board.frame.width, 399)
        XCTAssertLessThanOrEqual(board.frame.maxX, picker.frame.minX)
        XCTAssertTrue(submit.isEnabled)
        keepWindowScreenshots("Demo – A pending stone at minimum size", in: app)
        click(submit, name: "Submit")
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == "move 11, white to play" })
        click(macToolbarItem("Undo", identifier: id.demoUndo, in: window), name: "Undo")
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == "move 10, black to play" })
        click(macToolbarItem("Clear the board", identifier: id.demoClear, in: window), name: "Clear local board")
        XCTAssertTrue(pollUntil(timeout: 5) { board.value as? String == "move 0, black to play" })
        closeMacDemo(in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { !board.exists })
        element(id.screenHome, in: app)
    }

    // Catalyst includes the label in the switch's frame. Click the trailing control.
    private func clickMacSettingsSwitch(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -25, dy: 0)).click()
    }

    func testMacNotificationChoicesSurviveTurningNotificationsOffAndBackOn() {
        typealias Contract = SurroundUITestContract
        let app = launchApp(additionalLaunchArguments: [Contract.themeAccessLaunchArgument, "supporter"])
        element(Contract.AccessibilityID.screenHome, in: app)
        let settings = openMacSettings(in: app)
        selectMacSettingsTab("Notifications", in: app)
        let master = element("settings.mac.notifications.enabled", in: app)
        let turn = element("settings.mac.notifications.turn", in: app)

        func checkNotifications(enabled: Bool, myTurn: Bool, line: UInt = #line) {
            XCTAssertTrue(pollUntil(timeout: 5) {
                master.isEnabled && String(describing: master.value ?? "") == (enabled ? "1" : "0")
                    && turn.isEnabled == enabled && String(describing: turn.value ?? "") == (myTurn ? "1" : "0")
            }, "Expected notifications enabled = \(enabled), My turn = \(myTurn)", line: line)
        }

        checkNotifications(enabled: false, myTurn: true)
        clickMacSettingsSwitch(master)
        checkNotifications(enabled: true, myTurn: true)
        clickMacSettingsSwitch(turn)
        checkNotifications(enabled: true, myTurn: false)
        clickMacSettingsSwitch(master)
        checkNotifications(enabled: false, myTurn: false)
        selectMacSettingsTab("Gameplay", in: app)
        selectMacSettingsTab("Notifications", in: app)
        checkNotifications(enabled: false, myTurn: false)
        clickMacSettingsSwitch(master)
        checkNotifications(enabled: true, myTurn: false)
        let proof = XCTAttachment(screenshot: settings.screenshot(), quality: .original)
        proof.name = "Mac Settings – My turn stays off"
        proof.lifetime = .keepAlways
        add(proof)
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 5) { !settings.exists })
    }

    func testMacDeniedNotificationPermissionLeavesTheSwitchOff() {
        typealias Contract = SurroundUITestContract
        let app = launchApp(additionalLaunchArguments: [
            Contract.themeAccessLaunchArgument, "supporter", Contract.denyMacNotifications,
        ])
        element(Contract.AccessibilityID.screenHome, in: app)
        let settings = openMacSettings(in: app)
        selectMacSettingsTab("Notifications", in: app)
        let master = element("settings.mac.notifications.enabled", in: app)
        let turn = element("settings.mac.notifications.turn", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { master.isEnabled })
        XCTAssertFalse(turn.isEnabled)
        clickMacSettingsSwitch(master)
        element("settings.mac.notifications.denied", in: app)
        element("settings.mac.notifications.system", in: app)
        XCTAssertFalse(master.isEnabled)
        XCTAssertEqual(String(describing: master.value ?? ""), "0")
        XCTAssertFalse(turn.isEnabled)
        let proof = XCTAttachment(screenshot: settings.screenshot(), quality: .original)
        proof.name = "Mac Settings – Notifications denied"
        proof.lifetime = .keepAlways
        add(proof)
        selectMacSettingsTab("Gameplay", in: app)
        selectMacSettingsTab("Notifications", in: app)
        element("settings.mac.notifications.denied", in: app)
        XCTAssertEqual(String(describing: master.value ?? ""), "0")
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 5) { !settings.exists })
    }

    func testMacSettingsCanOpenADemoAfterTheLastMainWindowCloses() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        // Catalyst also lists an unnamed window containing the same
        // accessibility elements. Count only actual scene windows.
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let home = scenes.containing(.any, identifier: id.screenHome)
        XCTAssertTrue(pollUntil(timeout: 10) { home.count == 1 && home.firstMatch.title == "Home" })
        let settings = openMacSettings(in: app)
        selectMacSettingsTab("Gameplay", in: app)
        macCommand("Window", "Home", in: app).click()
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 8) { home.count == 0 && settings.exists })

        click(element(id.settingsTryDemo, in: app), name: "Try It in a Demo Game")
        let demo = scenes.containing(.any, identifier: id.demoBoard)
        XCTAssertTrue(pollUntil(timeout: 12) { demo.count == 1 && settings.exists })
        XCTAssertFalse(settings.descendants(matching: .any).matching(identifier: id.demoBoard).firstMatch.exists)
        let board = element(id.demoBoard, in: app)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let submit = element(id.demoSubmit, in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { submit.isEnabled })
        let next = "Next Game That Needs You"
        XCTAssertFalse(macCommand("Go", next, in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("2", modifierFlags: [.command])
        element(id.screenPublicGames, in: app)
        XCTAssertFalse(macCommand("Go", "Previous Game That Needs You", in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("1", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 5) { submit.exists && submit.isEnabled })
        closeMacDemo(in: app)
        XCTAssertTrue(pollUntil(timeout: 8) { home.count == 1 && demo.count == 0 && settings.exists })
        XCTAssertTrue(macCommand("Go", next, in: app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testMacReopeningSettingsReturnsTheDemoToTheRequestingWindow() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.homeStatesLaunchArgument], size: CGSize(width: 1180, height: 760))
        let scenes = app.windows.matching(identifier: "SceneWindow")
        let first = scenes.containing(.any, identifier: id.gameDetail(Contract.fixtureGameID))
        app.typeKey(.tab, modifierFlags: [.control])
        XCTAssertTrue(first.firstMatch.exists(within: 5))
        openMacSettings(in: app)
        selectMacSettingsTab("Gameplay", in: app)

        app.typeKey("n", modifierFlags: [.shift, .command])
        element(id.homeGame(Contract.fixtureGameID), in: app)
        openMacSettings(in: app)
        XCTAssertEqual(app.windows.matching(NSPredicate(format: "title == %@", "Settings")).count, 1)
        click(element(id.settingsTryDemo, in: app), name: "Try It in a Demo Game")
        element(id.screenDemoGame, in: app)
        let demo = scenes.containing(.any, identifier: id.demoBoard)
        XCTAssertTrue(pollUntil(timeout: 8) { demo.count == 1 && first.count == 1 },
                      "The demo must open alongside the original game.")
        closeMacDemo(in: app)
        app.typeKey("2", modifierFlags: [.command])
        element(id.screenPublicGames, in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { first.count == 1 },
                      "The first window must still be on its original game.")
    }

    func testMacSettingsWindow() {
        let id = SurroundUITestContract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.themeAccessLaunchArgument, "free",
        ])
        element(id.screenHome, in: app)
        let settings = openMacSettings(in: app)
        element("settings.mac.general", in: app)
        func capture(_ tab: String) {
            let image = XCTAttachment(screenshot: settings.screenshot(), quality: .original)
            image.name = "Mac Settings – \(tab)"
            image.lifetime = .keepAlways
            add(image)
        }
        selectMacSettingsTab("Appearance", in: app)
        // Another ⌘, should return to the existing pane, without creating a
        // second Settings scene or resetting the selected tab to General.
        openMacSettings(in: app)
        element("settings.mac.appearance", in: app)
        XCTAssertEqual(app.windows.matching(NSPredicate(format: "title == %@", "Settings")).count, 1)
        capture("Appearance")
        click(element(id.themeAllThemes, in: app), name: "All Themes")
        let themes = element(id.screenAllThemes, in: app)
        click(element(id.themeSheetDone, in: app), name: "Done")
        XCTAssertTrue(pollUntil(timeout: 10) { !themes.exists })
        element("settings.mac.appearance", in: app)
        selectMacSettingsTab("Notifications", in: app)
        selectMacSettingsTab("Account", in: app)
        selectMacSettingsTab("Gameplay", in: app)
        capture("Gameplay")
        let coordinates = element("settings.mac.coordinates", in: app)
        func isOn(_ control: XCUIElement) -> Bool {
            guard let value = control.value else { return false }
            return String(describing: value) == "1"
        }
        clickMacSettingsSwitch(coordinates)
        XCTAssertTrue(pollUntil(timeout: 5) { isOn(coordinates) },
                      "The switch must update before leaving Gameplay.")
        click(element(id.settingsTryDemo, in: app), name: "Try It in a Demo Game")
        element(id.screenDemoGame, in: app)
        let board = element(id.demoBoard, in: app)
        XCTAssertTrue(isOn(element(id.demoSetting("coordinates"), in: app)))
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: id.demoSetting("haptics")).firstMatch.exists)
        XCTAssertFalse(settings.descendants(matching: .any).matching(identifier: id.demoBoard).firstMatch.exists,
                       "Settings hands the demo to the main window.")
        closeMacDemo(in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !board.exists })
        element(id.screenHome, in: app)
    }

    func testMacLiveClockPrecedesTheLapsedThemeAndItsPurchaseOptions() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([
            Contract.homeStatesLaunchArgument,
            Contract.themeAccessLaunchArgument, "lapsed:frostPine",
        ], size: CGSize(width: 1040, height: 700))
        let live = element(id.homeGame(Contract.fixtureGameID), in: app, matching: .button)
        let notice = element(id.themeLapseCard, in: app)
        XCTAssertLessThanOrEqual(live.frame.maxY, notice.frame.minY)
        keepWindowScreenshots("Home – the live clock above the expired tier", in: app)
        click(element(id.themeLapseDetails, in: app), name: "View Frost & Pine")
        element(id.screenThemePage, in: app)
        element(id.themeBuy, in: app)
        element(id.themeTryDemo, in: app)
        click(element(id.themeSheetDone, in: app), name: "Done")
        XCTAssertTrue(pollUntil(timeout: 5) { !notice.exists && live.exists })
    }

    func testMacOwnedThemeShowsTheActualSavedChoice() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            Contract.themeAccessLaunchArgument, "owns:frostPine",
            Contract.themeLaunchArgument, "rakedGarden",
            Contract.themePageLaunchArgument, "frostPine",
            Contract.catalystWindowSizeLaunchArgument, "1180x760",
        ])
        element(id.screenThemePage, in: app)
        let holding = element(id.themeHolding, in: app)
        let saved = element(id.themeSavedSelection, in: app)
        XCTAssertTrue(holding.label.contains("Frost & Pine"))
        XCTAssertTrue(saved.label.contains("Raked Garden") || (saved.value as? String) == "Raked Garden")
        XCTAssertFalse(app.buttons[id.themeBuy].exists)
        keepWindowScreenshots("Owned theme – the saved game theme can differ", in: app)
    }

    func testMacStoreMenuKeepsOneFooterAcrossPages() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([Contract.themeAccessLaunchArgument, "free"],
                            size: CGSize(width: 1200, height: 760))
        let surround = app.menuBars.menuBarItems["Surround"].firstMatch
        surround.click()
        XCTAssertTrue(surround.menuItems["Restore Purchases"].firstMatch.exists(within: 5))
        let support = surround.menuItems["Support Surround…"].firstMatch
        XCTAssertTrue(support.isEnabled)
        support.click()
        let page = element(id.screenSupporter, in: app)
        let done = element(id.themeSheetDone, in: app)
        let restore = element(id.themeRestore, in: app)
        let manage = element(id.supporterManage, in: app)
        XCTAssertEqual(restore.frame.midY, done.frame.midY, accuracy: 2)
        XCTAssertEqual(manage.frame.midY, done.frame.midY, accuracy: 2)
        let buttonPosition = done.frame
        for tier in 1...4 { element(id.supporterTier(String(tier)), in: app) }
        keepWindowScreenshots("Support – Included benefits and tiers", in: app)
        click(element(id.supporterAllThemes, in: app), name: "Single themes")
        element(id.screenAllThemes, in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { !manage.exists })
        XCTAssertEqual(done.frame.minY, buttonPosition.minY, accuracy: 1)
        XCTAssertEqual(restore.frame.midY, done.frame.midY, accuracy: 2)
        keepWindowScreenshots("Support – Themes one level in", in: app)
        click(done, name: "Done")
        XCTAssertTrue(pollUntil(timeout: 5) { !done.exists && !page.exists })
        surround.click()
        let themes = surround.menuItems["Themes…"].firstMatch
        XCTAssertTrue(themes.exists(within: 5))
        themes.click()
        element(id.screenAllThemes, in: app)
        click(element(id.themeBecomeSupporter, in: app), name: "See tiers")
        XCTAssertTrue(manage.exists(within: 5))
        XCTAssertFalse(app.buttons[id.supporterAllThemes].exists)
        click(done, name: "Done")
        XCTAssertTrue(pollUntil(timeout: 5) { !done.exists })
    }

    func testMacHomeThemeTrialReturnsToHome() {
        let id = SurroundUITestContract.AccessibilityID.self
        // Start at minimum size too. Catalyst lays the toolbar out before
        // restoring window geometry, which can lose custom toolbar items.
        let app = launchMac([SurroundUITestContract.themeAccessLaunchArgument, "free"],
                            size: CGSize(width: 900, height: 600))
        let themes = macHomeControl("Themes", identifier: id.homeThemes, in: app)
        click(themes, name: "Themes")
        let browser = element(id.screenAllThemes, in: app)
        // Click the previews themselves. A tile can remain visible to
        // accessibility while ignoring pointer clicks on its artwork.
        let studio = element(id.themeOption("surroundStudio"), in: app)
        let classic = element(id.themeOption("standard"), in: app)
        click(studio, name: "Surround Studio")
        XCTAssertTrue(pollUntil(timeout: 5) { studio.isSelected })
        click(classic, name: "Classic")
        XCTAssertTrue(pollUntil(timeout: 5) { classic.isSelected })
        tryFrostAndPineDemo(in: app, browser: browser)
        XCTAssertFalse(browser.exists, "Dismissing the trial must leave the theme browser closed.")
        XCTAssertTrue(pollUntil(timeout: 10) { self.mainWindow(app).title == "Home" })
        // Opening a fresh sheet proves Home is usable and the browser starts
        // on its root with the original theme still selected.
        click(themes, name: "Reopen Themes")
        XCTAssertTrue(browser.exists(within: 10))
        XCTAssertTrue(element(id.themeOption("standard"), in: app).isSelected)
        click(element(id.themeSheetDone, in: app), name: "Done")
        XCTAssertTrue(pollUntil(timeout: 10) { !browser.exists })
    }

    func testMacSettingsThemeTrialAndReopen() {
        let id = SurroundUITestContract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.themeAccessLaunchArgument, "free",
        ])
        element(id.screenHome, in: app)
        let settings = openMacSettings(in: app)
        selectMacSettingsTab("Appearance", in: app)
        tryFrostAndPineDemo(in: app)

        // Bring Settings back from behind the main window. Close the scene
        // and request a fresh one as soon as the old window disappears.
        openMacSettings(in: app)
        element("settings.mac.appearance", in: app)
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 10) { !settings.exists })
        openMacSettings(in: app)
        XCTAssertEqual(app.windows.matching(NSPredicate(format: "title == %@", "Settings")).count, 1)
        selectMacSettingsTab("Appearance", in: app)
        XCTAssertTrue(element(id.themeOption("standard"), in: app).isSelected)
        XCTAssertEqual(element(id.themeOption("frostPine"), in: app).value as? String, "Locked")
    }

    @discardableResult
    private func openMacTrialPage(in app: XCUIApplication, browser: XCUIElement?) -> XCUIElement {
        let id = SurroundUITestContract.AccessibilityID.self
        let frost: XCUIElement
        if let browser {
            // Options also has a preview with the same identifier under the browser.
            frost = browser.descendants(matching: .button).matching(identifier: id.themeOption("frostPine")).firstMatch
            XCTAssertTrue(frost.exists(within: 6))
            // Debug-only themes may fill several rows above More themes.
            for _ in 0..<6 where !browser.frame.contains(frost.frame) || frost.frame.isEmpty {
                browser.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                    .scroll(byDeltaX: 0, deltaY: -200)
            }
            XCTAssertTrue(browser.frame.contains(frost.frame))
        } else {
            frost = element(id.themeOption("frostPine"), in: app)
        }
        // All Themes includes the offline product price. The smaller
        // Settings grid gives just the entitlement.
        XCTAssertEqual(frost.value as? String, browser == nil ? "Locked" : "Locked, $2.99")
        click(frost, name: "Frost & Pine")
        return element(id.screenThemePage, in: app)
    }

    private func tryFrostAndPineDemo(in app: XCUIApplication, browser: XCUIElement? = nil) {
        let id = SurroundUITestContract.AccessibilityID.self
        let page = openMacTrialPage(in: app, browser: browser)
        element(id.themeSheetDone, in: app)
        click(element(id.themeTryDemo, in: app), name: "Try Frost & Pine")
        let demo = element(id.screenDemoGame, in: app)
        XCTAssertFalse(page.exists, "The theme sheet closes before handing off the demo.")
        XCTAssertEqual(element(id.demoCaption, in: app).label,
                       "Trying Frost & Pine. Your theme stays Classic until you unlock it.")
        XCTAssertEqual(element(id.demoTheme("frostPine"), in: app).value as? String, "Locked, Showing now")
        closeMacDemo(in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !demo.exists })
        element(id.screenHome, in: app)
    }

    private func checkMacMenus(in app: XCUIApplication) {
        let surround = app.menuBars.menuBarItems["Surround"].firstMatch
        XCTAssertTrue(surround.exists(within: 10))
        surround.click()
        XCTAssertTrue(surround.menuItems["About Surround"].firstMatch.exists(within: 5))
        XCTAssertTrue(surround.menuItems["Settings…"].firstMatch.exists)
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])

        // Catalyst populates tab actions when each menu opens.
        for (menuName, removed) in [
            ("File", ["Duplicate", "Move…", "Rename…", "Export As…"]),
            ("View", ["Show Tab Bar", "Show All Tabs"]),
        ] {
            let menu = app.menuBars.menuBarItems[menuName].firstMatch
            XCTAssertTrue(menu.exists(within: 5))
            menu.click()
            XCTAssertTrue(menu.menuItems.firstMatch.exists(within: 5))
            for name in removed {
                XCTAssertFalse(menu.menuItems[name].firstMatch.exists, "\(menuName) still has \(name).")
            }
            app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        }

        let help = app.menuBars.menuBarItems["Help"].firstMatch
        XCTAssertTrue(help.exists(within: 10))
        help.click()
        for name in ["Surround Help", "Keyboard Shortcuts", "Demo Game", "Contact Support", "Thanks To", "Terms of Use",
                     "Privacy Policy", "Write a Review…", "Support OGS…"] {
            XCTAssertTrue(help.menuItems[name].firstMatch.exists, "Help should offer \(name).")
        }
        // Exercise a local destination without invoking any external links.
        help.menuItems["Thanks To"].firstMatch.click()
        let thanks = element("help.thanks", in: app)
        click(app.buttons["Done"].firstMatch, name: "Done")
        XCTAssertTrue(pollUntil(timeout: 10) { !thanks.exists })
        macCommand("Help", "Keyboard Shortcuts", in: app).click()
        let guide = element("help.shortcuts", in: app)
        element("help.shortcuts.coordinate", in: app)
        element("help.shortcuts.submit", in: app)
        element("help.shortcuts.scoring.review", in: app)
        element("help.shortcuts.scoring.send", in: app)
        keepWindowScreenshots("Keyboard Shortcuts", in: app)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { !guide.exists })
    }
    #endif

    func testTopLevelNavigation() throws {
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom == .phone,
            "Top-level navigation requires the regular-width iPad or Mac layout."
        )

        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ])

        func visit(_ identifier: String) {
            #if targetEnvironment(macCatalyst)
            selectSidebarEntry(identifier, in: app)
            #else
            if identifier == SurroundUITestContract.AccessibilityID.navigationBrowser
                || identifier == SurroundUITestContract.AccessibilityID.navigationProfile {
                selectMainNavigation(identifier, in: app)
            } else {
                tap(identifier, in: app)
            }
            #endif
        }

        #if !targetEnvironment(macCatalyst)
        let usesIPadAccountSheets = UIDevice.current.userInterfaceIdiom == .pad
        func dismissAccountSheetReturningToMessages() {
            let done = element("account.sheet.done", in: app, matching: .button)
            tap(done, description: "Dismiss the account sheet to return to Messages", in: app)
            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: done
            )
            XCTAssertEqual(waitWithFinalCheck(for: [dismissed], timeout: stateSettleTimeout), .completed)
            let messages = element(SurroundUITestContract.AccessibilityID.screenMessages, in: app)
            XCTAssertTrue(waitUntilHittable(messages, timeout: 10),
                          "Dismissing the account sheet must retain the selected Messages destination.")
        }
        #endif

        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)

        visit(SurroundUITestContract.AccessibilityID.navigationPublicGames)
        element(SurroundUITestContract.AccessibilityID.screenPublicGames, in: app)

        visit(SurroundUITestContract.AccessibilityID.navigationMessages)
        element(SurroundUITestContract.AccessibilityID.screenMessages, in: app)

        visit(SurroundUITestContract.AccessibilityID.navigationProfile)
        assertLoadedProfile(named: "JuniperStone", isOwnProfile: true, in: app)
        #if targetEnvironment(macCatalyst)
        for removed in [SurroundUITestContract.AccessibilityID.navigationSettings,
                        SurroundUITestContract.AccessibilityID.navigationAbout] {
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier: removed).firstMatch.exists)
        }
        checkMacMenus(in: app)
        element(SurroundUITestContract.AccessibilityID.profileLoaded, in: app)
        #else
        if usesIPadAccountSheets { dismissAccountSheetReturningToMessages() }
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationSettings, in: app)
        element(SurroundUITestContract.AccessibilityID.screenSettings, in: app)
        if usesIPadAccountSheets { dismissAccountSheetReturningToMessages() }

        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationAbout, in: app)
        let about = element(SurroundUITestContract.AccessibilityID.screenAbout, in: app)
        let reviewLink = element(
            SurroundUITestContract.AccessibilityID.aboutWriteReview,
            in: app
        )
        for _ in 0..<4 where !reviewLink.isHittable {
            about.swipeUp()
        }
        XCTAssertEqual(reviewLink.label, "Write a Review")
        tap(reviewLink, description: "Write a Review", in: app)
        // The offline root discards URL actions; this must remain in the app.
        XCTAssertTrue(about.exists)
        #endif

        visit(SurroundUITestContract.AccessibilityID.navigationBrowser)
        element(SurroundUITestContract.AccessibilityID.screenBrowser, in: app)

        visit(SurroundUITestContract.AccessibilityID.navigationHome)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
    }

    func testQuickMatchLiveSearchLocksTheFormAndCanBeCancelled() {
        let app = launchApp()

        tap(
            SurroundUITestContract.AccessibilityID.homeNewGame,
            in: app,
            matching: .button
        )
        element(
            SurroundUITestContract.AccessibilityID.quickMatchRecap,
            in: app
        )
        let boardSize = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(9),
            in: app
        )
        let rapid = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeed("rapid"),
            in: app
        )
        keepScreenshot("Quick Match – default selections", in: app)

        tap(
            SurroundUITestContract.AccessibilityID.quickMatchFind,
            in: app,
            matching: .button
        )
        let searchingStatus = element(
            SurroundUITestContract.AccessibilityID.quickMatchSearching,
            in: app
        )
        XCTAssertEqual(
            searchingStatus.label,
            "Searching for a game…",
            "The search identifier must use the visible localized status text."
        )
        XCTAssertFalse(
            boardSize.isEnabled,
            "A live search must lock the editable match criteria."
        )
        XCTAssertFalse(rapid.isEnabled)
        XCTAssertFalse(element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTabs,
            in: app,
            matching: .segmentedControl
        ).isEnabled)

        tap(
            SurroundUITestContract.AccessibilityID.quickMatchCancel,
            in: app,
            matching: .button
        )
        let findAgain = element(
            SurroundUITestContract.AccessibilityID.quickMatchFind,
            in: app,
            matching: .button
        )
        XCTAssertTrue(waitUntilHittable(findAgain, timeout: 5))
        XCTAssertTrue(boardSize.isEnabled)
        XCTAssertTrue(rapid.isEnabled)
    }

    func testQuickMatchMultiselectionAndAdvancedPreferences() {
        let app = launchApp(orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft)
        tap(
            SurroundUITestContract.AccessibilityID.homeNewGame,
            in: app,
            matching: .button
        )

        let board9 = SurroundUITestContract.AccessibilityID
            .quickMatchBoardSize(9)
        let board13 = SurroundUITestContract.AccessibilityID
            .quickMatchBoardSize(13)
        assertSelected(board9, in: app)
        tap(board13, in: app)
        assertSelected(board9, in: app)
        assertSelected(board13, in: app)
        let recap = element(
            SurroundUITestContract.AccessibilityID.quickMatchRecap,
            in: app
        )
        XCTAssertTrue(recap.label.contains("9 by 9"))
        XCTAssertTrue(recap.label.contains("13 by 13"))

        let waitingLegend = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Players waiting")).firstMatch
        let popularLegend = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Popular lately")).firstMatch
        XCTAssertFalse(waitingLegend.exists)
        XCTAssertFalse(popularLegend.exists)

        let rapid = SurroundUITestContract.AccessibilityID
            .quickMatchSpeed("rapid")
        let live = SurroundUITestContract.AccessibilityID
            .quickMatchSpeed("live")
        assertQuickMatchToggle(rapid, isOn: true, in: app)
        let liveToggle = element(live, in: app)
        scrollIntoTappableArea(liveToggle, in: app)
        setSwitch(liveToggle, to: "1", description: "Live speed")
        assertQuickMatchToggle(rapid, isOn: true, in: app)
        assertQuickMatchToggle(live, isOn: true, in: app)
        let rapidToggle = element(rapid, in: app)
        scrollIntoTappableArea(rapidToggle, in: app)
        setSwitch(rapidToggle, to: "0", description: "Rapid speed")
        assertQuickMatchToggle(rapid, isOn: false, in: app)
        assertQuickMatchToggle(live, isOn: true, in: app)

        openQuickMatchAdvanced(in: app)
        let eitherClock = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.quickMatchClockPreference("flexible"),
            in: app,
            matching: .button
        )
        XCTAssertEqual(eitherClock.label, "Either clock")
        let byoYomi = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID
                .quickMatchClockPreference("byoyomi"),
            in: app,
            matching: .button
        )
        scrollIntoTappableArea(byoYomi, in: app)
        activate(byoYomi)
        XCTAssertTrue(byoYomi.isSelected)
        XCTAssertTrue(recap.label.contains("Byo-Yomi"))
        XCTAssertFalse(recap.label.contains("Fischer"))
        let rapidClocks = element(
            SurroundUITestContract.AccessibilityID.quickMatchClockValues("rapid"),
            in: app
        )
        XCTAssertTrue(rapidClocks.label.contains("9×9"))
        XCTAssertTrue(rapidClocks.label.contains("13×13"))
        XCTAssertTrue(rapidClocks.label.contains("Byo-Yomi"))
        XCTAssertFalse(rapidClocks.label.contains("Fischer"))

        let correspondenceTab = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTab("correspondence"),
            in: app,
            matching: .button
        )
        scrollIntoTappableArea(correspondenceTab, in: app)
        activate(correspondenceTab)
        XCTAssertTrue(correspondenceTab.isSelected)
        XCTAssertFalse(app.switches.matching(identifier: live).firstMatch.exists)
        XCTAssertTrue(recap.label.contains("Correspondence"))
        XCTAssertTrue(recap.label.contains("Fischer"))
        XCTAssertTrue(popularLegend.exists(within: 5))
        XCTAssertFalse(waitingLegend.exists)

        let options = app.segmentedControls[
            SurroundUITestContract.AccessibilityID.newGameOptionPicker
        ]
        let custom = options.buttons["Custom"]
        let quickMatch = options.buttons["Quick match"]
        let quickMatchScroll = app.scrollViews[SurroundUITestContract.AccessibilityID.quickMatchScroll]
        activate(custom)
        let customSelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == true"),
            object: custom
        )
        XCTAssertEqual(waitWithFinalCheck(for: [customSelected], timeout: 10), .completed)
        element(SurroundUITestContract.AccessibilityID.screenCustomGame, in: app)
        let quickMatchHidden = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: quickMatchScroll
        )
        XCTAssertEqual(waitWithFinalCheck(for: [quickMatchHidden], timeout: 10), .completed)
        activate(quickMatch)
        let quickMatchSelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == true"),
            object: quickMatch
        )
        XCTAssertEqual(waitWithFinalCheck(for: [quickMatchSelected], timeout: 10), .completed)
        XCTAssertTrue(quickMatchScroll.exists(within: 10))

        let liveTab = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTab("live"),
            in: app,
            matching: .button
        )
        scrollIntoTappableArea(liveTab, in: app)
        activate(liveTab)
        XCTAssertTrue(liveTab.isSelected)
        XCTAssertFalse(waitingLegend.exists)
        XCTAssertFalse(popularLegend.exists)
        assertQuickMatchToggle(rapid, isOn: false, in: app)
        assertQuickMatchToggle(live, isOn: true, in: app)
        XCTAssertTrue(recap.label.contains("9 by 9"))
        XCTAssertTrue(recap.label.contains("13 by 13"))
        XCTAssertTrue(recap.label.contains("Byo-Yomi"))
        XCTAssertFalse(recap.label.contains("Fischer"))

        // Calling twice must leave Advanced open, including after a tab round-trip.
        openQuickMatchAdvanced(in: app)
        openQuickMatchAdvanced(in: app)

        let allowHandicap = SurroundUITestContract.AccessibilityID
            .quickMatchAllowHandicap
        let strictHandicap = SurroundUITestContract.AccessibilityID
            .quickMatchStrictHandicap
        assertQuickMatchToggle(allowHandicap, isOn: true, in: app)
        let strict = elementAfterScrolling(strictHandicap, in: app)
        XCTAssertEqual(strict.label, "Require handicap")
        scrollIntoTappableArea(strict, in: app)
        activate(strict)
        assertQuickMatchToggle(strictHandicap, isOn: true, in: app)
        XCTAssertTrue(recap.label.contains("Handicap required"))

        let allow = element(allowHandicap, in: app)
        scrollIntoTappableArea(allow, in: app)
        activate(allow)
        assertQuickMatchToggle(allowHandicap, isOn: false, in: app)
        XCTAssertTrue(recap.label.contains("No handicap"))
        XCTAssertFalse(strict.isEnabled)
        keepScreenshot("Quick Match – multiselection and Advanced", in: app)
    }

    func testRestoredLiveAutomatchLocksQuickMatchForm() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ])

        let homeSearchingBanner = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Searching for")
        ).firstMatch
        XCTAssertTrue(homeSearchingBanner.exists(within: 10))
        XCTAssertTrue(homeSearchingBanner.isHittable)
        keepScreenshot("Home – restored search progress", in: app)

        tap(
            SurroundUITestContract.AccessibilityID.homeNewGame,
            in: app,
            matching: .button
        )
        element(
            SurroundUITestContract.AccessibilityID.quickMatchSearching,
            in: app
        )
        let recap = element(
            SurroundUITestContract.AccessibilityID.quickMatchRecap,
            in: app
        )
        XCTAssertTrue(
            recap.label.contains("13 by 13"),
            "A restored search must describe its server-owned board size."
        )
        XCTAssertFalse(
            recap.label.contains("9 by 9"),
            "A restored search must not describe the saved editor draft."
        )
        XCTAssertTrue(recap.label.contains("Fischer"))
        XCTAssertTrue(recap.label.contains("Handicap required"))
        let cancel = element(
            SurroundUITestContract.AccessibilityID.quickMatchCancel,
            in: app,
            matching: .button
        )
        XCTAssertTrue(waitUntilHittable(cancel, timeout: 5))

        let boardSize = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(9),
            in: app
        )
        let activeBoardSize = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(13),
            in: app
        )
        XCTAssertFalse(
            boardSize.isEnabled,
            "A restored live search must lock the editable match criteria."
        )
        XCTAssertFalse(boardSize.isSelected)
        XCTAssertTrue(
            activeBoardSize.isSelected,
            "The disabled form must select the board size from the active entry."
        )

        let rapid = SurroundUITestContract.AccessibilityID
            .quickMatchSpeed("rapid")
        assertQuickMatchToggle(rapid, isOn: true, in: app)
        XCTAssertFalse(element(rapid, in: app).isEnabled)
        XCTAssertFalse(element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTabs,
            in: app,
            matching: .segmentedControl
        ).isEnabled)
        assertQuickMatchToggle(
            SurroundUITestContract.AccessibilityID.quickMatchSpeed("live"),
            isOn: false,
            in: app
        )

        openQuickMatchAdvanced(in: app)
        let clock = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID
                .quickMatchClockPreference("fischer"),
            in: app,
            matching: .button
        )
        XCTAssertTrue(clock.isSelected)
        XCTAssertFalse(element(
            SurroundUITestContract.AccessibilityID.quickMatchClockSystem,
            in: app,
            matching: .segmentedControl
        ).isEnabled)
        assertQuickMatchToggle(
            SurroundUITestContract.AccessibilityID.quickMatchAllowHandicap,
            isOn: true,
            in: app
        )
        assertQuickMatchToggle(
            SurroundUITestContract.AccessibilityID.quickMatchStrictHandicap,
            isOn: true,
            in: app
        )
        XCTAssertFalse(
            element(
                SurroundUITestContract.AccessibilityID.quickMatchStrictHandicap,
                in: app
            ).isEnabled
        )

        let find = app.buttons.matching(
            identifier: SurroundUITestContract.AccessibilityID.quickMatchFind
        ).firstMatch
        XCTAssertFalse(
            find.exists,
            "A restored live search must replace Find with its searching state."
        )
        keepScreenshot("Quick Match – restored live search", in: app)
    }

    func testQuickMatchCorrespondenceAllowsAnotherSearch() {
        let app = launchApp()

        tap(
            SurroundUITestContract.AccessibilityID.homeNewGame,
            in: app,
            matching: .button
        )
        element(
            SurroundUITestContract.AccessibilityID.quickMatchRecap,
            in: app
        )

        #if !targetEnvironment(macCatalyst)
        if UIDevice.current.userInterfaceIdiom == .phone {
            let id = SurroundUITestContract.AccessibilityID.self
            let viewport = element(id.quickMatchScroll, in: app, matching: .scrollView)
            if viewport.frame.width >= 760 {
                let board = element(id.quickMatchBoardSize(13), in: app)
                let speed = element(id.quickMatchSpeedTab("correspondence"), in: app, matching: .button)
                XCTAssertTrue(board.isHittable && speed.isHittable,
                              "On a wide landscape phone, board size and game speed should both be reachable before scrolling.")
                keepScreenshot("Quick Match – landscape board and speed choices", in: app)
            }
        }
        #endif

        tap(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(13),
            in: app
        )
        let correspondenceID = SurroundUITestContract.AccessibilityID
            .quickMatchSpeedTab("correspondence")
        let correspondence = elementAfterScrolling(correspondenceID, in: app)
        scrollIntoTappableArea(correspondence, in: app)
        tap(
            correspondence,
            description: "Correspondence speed",
            in: app
        )
        XCTAssertTrue(correspondence.isSelected)
        XCTAssertFalse(
            app.switches.matching(identifier:
                SurroundUITestContract.AccessibilityID.quickMatchSpeed("rapid")
            ).firstMatch.exists
        )
        assertSelected(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(9),
            in: app
        )
        assertSelected(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(13),
            in: app
        )

        let gameCount = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.quickMatchGameCount,
            in: app,
            matching: .stepper
        )
        scrollIntoTappableArea(gameCount, in: app)
        XCTAssertTrue(waitForValue("1", in: gameCount, timeout: 5))
        let increment = gameCount.buttons[
            SurroundUITestContract.AccessibilityID.quickMatchGameCount + "-Increment"
        ]
        tap(increment, description: "Increase correspondence game count", in: app)
        XCTAssertTrue(waitForValue("2", in: gameCount, timeout: 5))

        let find = element(
            SurroundUITestContract.AccessibilityID.quickMatchFind,
            in: app,
            matching: .button
        )
        XCTAssertEqual(find.label, "Find 2 games")

        tap(find, description: "Find two correspondence games", in: app)
        let banner = element(
            SurroundUITestContract.AccessibilityID.quickMatchWaitingBanner,
            in: app
        )
        let firstBatch = XCTNSPredicateExpectation(
            predicate: NSPredicate(
                format: "label CONTAINS %@",
                "Searching for 2 games"
            ),
            object: banner
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [firstBatch], timeout: 5),
            .completed,
            "Each requested correspondence game must create a separate search."
        )
        let findAnother = element(
            SurroundUITestContract.AccessibilityID.quickMatchFind,
            in: app,
            matching: .button
        )
        XCTAssertTrue(
            waitUntilHittable(findAnother, timeout: 5),
            "Correspondence must leave another batch available."
        )
        XCTAssertEqual(findAnother.label, "Find 2 more games")
        keepScreenshot("Quick Match – correspondence tab", in: app)

        openQuickMatchAdvanced(in: app)
        let clock = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.quickMatchClockSystem,
            in: app
        )
        XCTAssertTrue(
            [clock.label, clock.value as? String ?? ""]
                .joined(separator: " ").contains("Fischer")
        )
        XCTAssertFalse(
            app.segmentedControls.matching(
                identifier: SurroundUITestContract.AccessibilityID
                    .quickMatchClockSystem
            ).firstMatch.exists,
            "Correspondence must describe its fixed Fischer clock without an editable clock picker."
        )
        XCTAssertTrue(gameCount.isEnabled)
        XCTAssertTrue(correspondence.isEnabled)
        activate(findAnother)

        let bothBatches = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "Searching for 4 games"),
            object: banner
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [bothBatches], timeout: 5),
            .completed,
            "Repeating a batch must add searches without replacing the first batch."
        )
        XCTAssertEqual(findAnother.label, "Find 2 more games")
        // The offline runtime keeps these searches optimistic rather than
        // inserting server entries, so Activity lists no search of the
        // user's own. The journey's live game keeps the list from being empty.
        tap(banner, description: "Show Activity without stored searches", in: app)
        element(SurroundUITestContract.AccessibilityID.activityList, in: app)
        element(
            SurroundUITestContract.AccessibilityID.activityRow("game-\(SurroundUITestContract.fixtureGameID)"),
            in: app
        )
        XCTAssertFalse(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "activity.row.waiting-"))
                .firstMatch.exists,
            "Optimistic searches have no stored requests to list."
        )
        keepScreenshot("Activity – no stored searches", in: app)
    }

    func testQuickMatchShowsPendingCorrespondenceSubmission() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.holdQuickMatchAcknowledgementsLaunchArgument,
        ])
        tap(SurroundUITestContract.AccessibilityID.homeNewGame, in: app, matching: .button)
        guard let gameCount = selectQuickMatchCorrespondence(in: app) else { return }
        scrollIntoTappableArea(gameCount, in: app)
        tap(
            gameCount.buttons[SurroundUITestContract.AccessibilityID.quickMatchGameCount + "-Increment"],
            description: "Request two correspondence games",
            in: app
        )
        let find = element(SurroundUITestContract.AccessibilityID.quickMatchFind, in: app, matching: .button)
        tap(find, description: "Start correspondence searches", in: app)
        let starting = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Starting searches…"),
            object: find
        )
        XCTAssertEqual(waitWithFinalCheck(for: [starting], timeout: 5), .completed)
        XCTAssertFalse(find.isEnabled, "Awaiting acknowledgement must prevent duplicate submissions.")
        XCTAssertFalse(gameCount.isEnabled)
        XCTAssertTrue(element(SurroundUITestContract.AccessibilityID.quickMatchWaitingBanner, in: app)
            .label.contains("Searching for 2 games"))
        keepScreenshot("Quick Match – starting correspondence searches", in: app)
    }

    func testQuickMatchShowsMatchingOpenCustomGamesInline() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.quickMatch.rawValue,
        ])

        XCTAssertTrue(app.segmentedControls[SurroundUITestContract.AccessibilityID.newGameOptionPicker]
            .buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Open (")).firstMatch.exists)

        element(
            SurroundUITestContract.AccessibilityID.quickMatchRecap,
            in: app
        )

        let boardSize = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(19),
            in: app
        )
        scrollIntoTappableArea(boardSize, in: app)
        activate(boardSize)
        tap(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(9),
            in: app
        )

        let correspondence = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTab("correspondence"),
            in: app
        )
        scrollIntoTappableArea(correspondence, in: app)
        activate(correspondence)

        let summary = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID
                .quickMatchMatchingChallenges,
            in: app,
            matching: .button
        )
        XCTAssertTrue(
            summary.label.contains("10 open custom games"),
            "Only non-rengo custom games matching the selected size and speed should be suggested."
        )
        elementAfterScrolling(
            SurroundUITestContract.AccessibilityID
                .quickMatchOpenChallenge(91_001),
            in: app
        )
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(
                    identifier: SurroundUITestContract.AccessibilityID
                        .quickMatchRecap
                )
                .firstMatch
                .exists,
            "Matching custom games should appear inline without leaving Quick Match."
        )
    }

    func testWaitingQuickMatchRequestsShowNeutralClockSummaries() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.waitingGames.rawValue,
        ])

        let exact = pushedQuickMatchCard("f0050bcf-f5fc-46c8-9ed6-01dfd898e0d0", in: app)
        XCTAssertTrue(exact.staticTexts["Fischer"].exists)
        XCTAssertFalse(exact.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "+")
        ).firstMatch.exists, "Clock values belong in the speed picker, not request cards.")
        returnToActivityList(in: app)

        let flexible = pushedQuickMatchCard("f0050bcf-f5fc-46c8-9ed6-01dfd898e0d1", in: app)
        XCTAssertTrue(flexible.staticTexts["Fischer or Byo-Yomi"].exists)
        XCTAssertFalse(flexible.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "+", "preferred")
        ).firstMatch.exists)
        returnToActivityList(in: app)

        let mixed = pushedQuickMatchCard("f0050bcf-f5fc-46c8-9ed6-01dfd898e0d2", in: app)
        XCTAssertTrue(mixed.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Blitz", "Fischer")
        ).firstMatch.exists)
        XCTAssertTrue(mixed.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Rapid", "Byo-Yomi")
        ).firstMatch.exists)
        XCTAssertTrue(mixed.staticTexts["No handicap"].exists)
        keepScreenshot("Activity – Quick Match card, neutral clock summaries", in: app)
    }

    /// Pushes a Quick Match search's card from its row in Activity's list.
    private func pushedQuickMatchCard(_ uuid: String, in app: XCUIApplication) -> XCUIElement {
        let row = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.activityRow("waiting-quick-match-\(uuid)"),
            in: app
        )
        scrollIntoTappableArea(row, in: app)
        tap(row, description: "Open the search's card", in: app)
        return element(SurroundUITestContract.AccessibilityID.waitingGamesAutomatchEntry(uuid), in: app)
    }

    /// Back from a card Activity's list pushed, until the list is on top.
    private func returnToActivityList(in app: XCUIApplication) {
        let back = app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@ OR label == %@", "BackButton", "Activity", "Back"
        )).firstMatch
        tap(back, description: "Back to Activity", in: app)
        let popped = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: back)
        XCTAssertEqual(waitWithFinalCheck(for: [popped], timeout: 10), .completed,
                       "Back must return to Activity's list.")
        element(SurroundUITestContract.AccessibilityID.activityList, in: app)
    }

    func testQuickMatchActivityIsExposedWithoutRelyingOnColor() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.quickMatch.rawValue,
        ])

        let waitingBoard = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(9),
            in: app
        )
        XCTAssertTrue(
            waitingBoard.label.contains("Players waiting")
        )
        XCTAssertFalse((waitingBoard.value as? String ?? "").contains("Players waiting"))

        let popularBoard = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(13),
            in: app
        )
        XCTAssertTrue(
            popularBoard.label.contains("Popular lately")
        )
        XCTAssertFalse((popularBoard.value as? String ?? "").contains("Popular lately"))
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Players waiting")).firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Popular lately")).firstMatch.exists)

        let waitingSpeed = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeed("rapid"),
            in: app
        )
        XCTAssertTrue(waitingSpeed.label.contains("Players waiting"))
        assertQuickMatchToggle(
            SurroundUITestContract.AccessibilityID.quickMatchSpeed("rapid"),
            isOn: true,
            in: app
        )

        let popularSpeed = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeed("live"),
            in: app
        )
        XCTAssertTrue(popularSpeed.label.contains("Popular lately"))
        assertQuickMatchToggle(
            SurroundUITestContract.AccessibilityID.quickMatchSpeed("live"),
            isOn: false,
            in: app
        )

        for speed in ["blitz", "rapid", "live"] {
            let clocks = element(
                SurroundUITestContract.AccessibilityID.quickMatchClockValues(speed),
                in: app
            )
            XCTAssertTrue(clocks.label.contains("Fischer"))
            XCTAssertTrue(clocks.label.contains("Byo-Yomi"))
            XCTAssertTrue(clocks.label.contains("+"), "Every speed must expose actual clock values, even when off.")
        }
        keepScreenshot("Quick Match – clock values under all speeds", in: app)
    }

    func testFixtureGameOpens() {
        let app = launchApp()
        let gameID = SurroundUITestContract.fixtureGameID

        element(
            SurroundUITestContract.AccessibilityID.homeGame(gameID),
            in: app,
            matching: .button
        )
        tap(
            SurroundUITestContract.AccessibilityID.homeGamePlayerInfo(gameID),
            in: app
        )
        element(SurroundUITestContract.AccessibilityID.gameDetail(gameID), in: app)
        element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        element(SurroundUITestContract.AccessibilityID.gameOptions, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.gameActionsMenu,
            in: app
        )
        requiredMenuButton(
            SurroundUITestContract.AccessibilityID.gameResign,
            title: "Resign",
            in: app
        )
    }

    private func openFixtureGameFromHome(in app: XCUIApplication) {
        let gameID = SurroundUITestContract.fixtureGameID
        #if targetEnvironment(macCatalyst)
        let game = element(SurroundUITestContract.AccessibilityID.homeGame(gameID), in: app, matching: .button)
        click(game, name: "Open game")
        #else
        tap(SurroundUITestContract.AccessibilityID.homeGamePlayerInfo(gameID), in: app)
        #endif
        element(SurroundUITestContract.AccessibilityID.gameDetail(gameID), in: app)
        element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
    }

    private func returnHomeFromFixtureGame(in app: XCUIApplication) {
        if chatInputHasKeyboardFocus(in: app) {
            dismissSoftwareKeyboardIfNeeded(in: app)
        }
        #if targetEnvironment(macCatalyst)
        goBack(in: app)
        #else
        // The in-game control's base form shares the label iOS 18 gives Back.
        let backs = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR (identifier != %@ AND (label == %@ OR label == %@))",
            "BackButton", SurroundUITestContract.AccessibilityID.gameActiveGamesButton, "Active games", "Back"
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
        #endif
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        element(SurroundUITestContract.AccessibilityID.homeGamePlayerInfo(
            SurroundUITestContract.fixtureGameID
        ), in: app)
    }

    func testRegularGameChatVisibilitySurvivesReopeningGameDetail() throws {
        #if !targetEnvironment(macCatalyst)
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad,
                      "This journey exercises the regular game layout.")
        #endif
        let app = launchApp()
        let chat = app.scrollViews[SurroundUITestContract.AccessibilityID.gameChatLog]
        openFixtureGameFromHome(in: app)
        #if targetEnvironment(macCatalyst)
        XCTAssertTrue(chat.exists(within: 10), "Chat starts open on the Mac.")
        #else
        XCTAssertFalse(chat.exists, "Chat starts closed without a saved choice.")
        openGameChat(in: app)
        #endif
        element(SurroundUITestContract.AccessibilityID.gameChatLog, in: app)
        returnHomeFromFixtureGame(in: app)
        openFixtureGameFromHome(in: app)
        element(SurroundUITestContract.AccessibilityID.gameChatLog, in: app)
        XCTAssertTrue(gameToolbarToggleIsOn(gameChatControl(in: app)),
                      "Reopening Game Detail restores the open Chat panel.")
        XCTAssertFalse(chatInputHasKeyboardFocus(in: app),
                       "Restoring Chat must not automatically focus its composer.")

        setGameChatVisible(false, in: app)
        returnHomeFromFixtureGame(in: app)
        openFixtureGameFromHome(in: app)
        XCTAssertFalse(chat.exists, "Reopening Game Detail also remembers closing Chat.")
        XCTAssertFalse(gameToolbarToggleIsOn(gameChatControl(in: app)))
    }

    func testRegularIPadToolbarPlacesActiveGamesBeforeAnalyzeAndZen() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This toolbar order applies to native iPad.")
        #else
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom != .pad,
            "This toolbar order applies to native iPad."
        )
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
        ], orientation: .landscapeLeft)
        let gameID = SurroundUITestContract.liveBannerCorrespondenceGameIDs[0]
        let firstGame = elementAfterScrolling(SurroundUITestContract.AccessibilityID.homeGame(gameID), in: app)
        scrollIntoTappableArea(firstGame, in: app)
        tap(firstGame, description: "Open the first correspondence game", in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(gameID), in: app)

        XCTAssertGreaterThan(
            app.frame.width, app.frame.height,
            "This test requires a wide native iPad window."
        )
        XCTAssertFalse(
            app.toolbars.buttons
                .matching(identifier: SurroundUITestContract.AccessibilityID.gameActiveGamesButton)
                .firstMatch.exists,
            "iPad must not retain the bottom Active Games item."
        )
        let analyzeButton = app.navigationBars.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameAnalyzeToggle)
            .firstMatch
        let activeGamesButton = app.navigationBars.buttons
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameActiveGamesButton)
            .firstMatch
        let zenButton = app.navigationBars.buttons
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameZenEnter)
            .firstMatch
        for button in [analyzeButton, activeGamesButton, zenButton] {
            XCTAssertTrue(button.exists(within: 10), "Expected a direct toolbar control: \(button)")
            XCTAssertTrue(waitUntilHittable(button, timeout: 10), "Expected a hittable toolbar control: \(button)")
        }
        let order = XCTAttachment(string: """
            Analyze: \(analyzeButton.frame)
            Active Games: \(activeGamesButton.frame)
            Zen: \(zenButton.frame)
            """)
        order.name = "Required regular iPad toolbar order"
        order.lifetime = .keepAlways
        add(order)
        keepScreenshot("Wide iPad toolbar order", in: app)
        XCTAssertLessThan(
            activeGamesButton.frame.midX, analyzeButton.frame.midX,
            "Active Games must precede Analyze in the regular iPad toolbar."
        )
        XCTAssertLessThan(
            analyzeButton.frame.midX, zenButton.frame.midX,
            "Analyze must precede Zen in the regular iPad toolbar."
        )
        #endif
    }

    /// Compact portrait keeps Active games as the bottom bar's leading item,
    /// before the spacer and the modes (the toolbar split, notices item 4).
    func testCompactBottomBarKeepsActiveGamesBeforeTheModes() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac keeps Active games in the top toolbar.")
        #else
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom != .phone,
            "This bottom-bar order applies to a portrait iPhone."
        )
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
        ], orientation: .portrait)
        let gameID = SurroundUITestContract.liveBannerCorrespondenceGameIDs[0]
        let firstGame = elementAfterScrolling(SurroundUITestContract.AccessibilityID.homeGame(gameID), in: app)
        scrollIntoTappableArea(firstGame, in: app)
        tap(firstGame, description: "Open the first correspondence game", in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(gameID), in: app)

        let activeGames = element(SurroundUITestContract.AccessibilityID.gameActiveGamesButton, in: app, matching: .button)
        let analyze = element(SurroundUITestContract.AccessibilityID.gameDisplayModePicker + ".analyze", in: app)
        XCTAssertGreaterThan(activeGames.frame.minY, app.frame.midY, "Active games sits in the bottom bar")
        XCTAssertEqual(activeGames.frame.midY, analyze.frame.midY, accuracy: 4, "beside the modes")
        XCTAssertLessThan(activeGames.frame.maxX, analyze.frame.minX, "and leads them")
        keepScreenshot("Compact bottom bar order", in: app)
        #endif
    }

    func testActiveGamesPopoverSwitchesGameAndDismisses() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
        ], orientation: .portrait)
        let gameIDs = SurroundUITestContract.liveBannerCorrespondenceGameIDs
        #if targetEnvironment(macCatalyst)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        let firstGame = macHomeRowButton(SurroundUITestContract.AccessibilityID.homeGame(gameIDs[0]), in: app)
        click(firstGame, name: "Open the first correspondence game")
        #else
        let firstGame = elementAfterScrolling(SurroundUITestContract.AccessibilityID.homeGame(gameIDs[0]), in: app)
        scrollIntoTappableArea(firstGame, in: app)
        tap(firstGame, description: "Open the first correspondence game", in: app)
        #endif
        element(SurroundUITestContract.AccessibilityID.gameDetail(gameIDs[0]), in: app)
        let carousel = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameActiveGamesCarousel).firstMatch
        XCTAssertFalse(carousel.exists, "Game thumbnails must not occupy the game screen by default.")

        func openActiveGames() {
            let identifier = SurroundUITestContract.AccessibilityID.gameActiveGamesButton
            #if targetEnvironment(macCatalyst)
            // Catalyst can expose the native item by its live game's label alone.
            let control = macToolbarItem("OrbitFox, your move", identifier: identifier, in: mainWindow(app))
            click(control, name: "Active games")
            #else
            if UIDevice.current.userInterfaceIdiom == .pad {
                XCTAssertFalse(
                    app.toolbars.buttons.matching(identifier: identifier)
                        .firstMatch.exists,
                    "iPad must not retain the bottom Active Games item."
                )
                let topButton = app.navigationBars.buttons
                    .matching(identifier: identifier).firstMatch
                let analyzeButton = app.navigationBars.descendants(matching: .any)
                    .matching(identifier: SurroundUITestContract.AccessibilityID.gameAnalyzeToggle)
                    .firstMatch
                let zenButton = app.navigationBars.buttons
                    .matching(identifier: SurroundUITestContract.AccessibilityID.gameZenEnter)
                    .firstMatch
                if topButton.exists && analyzeButton.isHittable && topButton.isHittable && zenButton.isHittable {
                    let order = XCTAttachment(string: """
                        Analyze: \(analyzeButton.frame)
                        Active Games: \(topButton.frame)
                        Zen: \(zenButton.frame)
                        """)
                    order.name = "Regular iPad toolbar order checked"
                    order.lifetime = .keepAlways
                    add(order)
                    XCTAssertLessThan(
                        topButton.frame.midX, analyzeButton.frame.midX,
                        "Active Games must precede Analyze in the regular iPad toolbar."
                    )
                    XCTAssertLessThan(
                        analyzeButton.frame.midX, zenButton.frame.midX,
                        "Analyze must precede Zen in the regular iPad toolbar."
                    )
                }
            }
            // On touch screens a tap switches games and a hold opens the list.
            openGameControlPopover(in: app)
            #endif
        }

        openActiveGames()
        let popover = element(SurroundUITestContract.AccessibilityID.gameActiveGamesPopover, in: app)
        element(SurroundUITestContract.AccessibilityID.gameActiveGamesCarousel, in: app)
        for gameID in gameIDs {
            let entries = popover.descendants(matching: .button)
                .matching(identifier: SurroundUITestContract.AccessibilityID.gameActiveGamesEntry(gameID))
            XCTAssertTrue(entries.firstMatch.exists(within: 10))
            XCTAssertEqual(entries.count, 1, "Each popover game must have a unique entry identifier.")
            XCTAssertTrue(entries.firstMatch.label.contains("Friendly Match"))
            XCTAssertTrue(
                entries.firstMatch.label.contains("OrbitFox"),
                "The opponent must be announced even when the games share the same name."
            )
            XCTAssertTrue(
                entries.firstMatch.label.contains("Your move"),
                "Turn status must be announced without relying on the thumbnail color."
            )
            XCTAssertEqual(entries.firstMatch.isSelected, gameID == gameIDs[0])
            XCTAssertFalse(popover.descendants(matching: .any)
                .matching(identifier: SurroundUITestContract.AccessibilityID.homeGame(gameID)).firstMatch.exists,
                "Popover entries must not reuse Home's game identifiers.")
        }
        let nextGame = popover.descendants(matching: .button)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameActiveGamesEntry(gameIDs[1])).firstMatch
        XCTAssertTrue(nextGame.exists(within: 10))
        tap(nextGame, description: "Switch to the second correspondence game", in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(gameIDs[1]), in: app)
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: popover)
        XCTAssertEqual(waitWithFinalCheck(for: [dismissed], timeout: 10), .completed)
        XCTAssertFalse(carousel.exists, "Selecting a game must return to its unobstructed board.")
        openActiveGames()
        let reopened = element(SurroundUITestContract.AccessibilityID.gameActiveGamesPopover, in: app)
        let selectedGame = reopened.descendants(matching: .button)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameActiveGamesEntry(gameIDs[1]))
            .firstMatch
        XCTAssertTrue(selectedGame.exists(within: 10))
        XCTAssertTrue(selectedGame.isSelected, "Reopening must retain the selected game.")
        tap(selectedGame, description: "Return to the selected game", in: app)
        let reopenedDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: reopened
        )
        XCTAssertEqual(waitWithFinalCheck(for: [reopenedDismissed], timeout: 10), .completed)
    }

    /// Regression for the own-game layout freeze fixed in 8f18885. Keep the
    /// real navigation shell mounted while its tab bar hides and shows again
    /// and again: open an own game, switch games through the in-game
    /// control's popover, open the live game and a finished one. Debug
    /// drivers keep the live game's clock ticking and step the control's
    /// state as each screen closes, or opens, so every hide meets every form
    /// of the control and its absence. A game whose board goes before its
    /// screen has slid away takes one step more, and so fails the check of
    /// Home. After each Back, Home's Activity bar, or the Now section on an
    /// iPad with its sidebar shown, shows what the state leads with, and no
    /// game shows a bar, as the bar's Debug element says, so every hide also
    /// meets the bar, whose content changes inside it with on-appear. On the
    /// Duo every cycle keeps the pose Device Hub set, so the journey never
    /// turns it; its games show the control as the rail's native item, whose
    /// countdown isn't read, and in the wide poses draw their own Back.
    func testOwnGameNavigationAndSwitchingRemainResponsive() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This regression exercises native iOS tab-bar layout.")
        #elseif !DEBUG
        throw XCTSkip("This regression needs the Debug fixture drivers.")
        #else
        typealias Contract = SurroundUITestContract
        let environment = ProcessInfo.processInfo.environment
        let configuredCycles = environment["SURROUND_UI_OWN_GAME_NAVIGATION_CYCLES"] ?? "20"
        guard let cycles = Int(configuredCycles), (2...100).contains(cycles) else {
            XCTFail("SURROUND_UI_OWN_GAME_NAVIGATION_CYCLES must be an integer from 2 through 100.")
            return
        }
        // Five minutes a cycle: a hosted iPadOS 18 runner took nearly 14 of
        // the 15 minutes a UI test is given by default for CI's four cycles.
        executionTimeAllowance = TimeInterval(cycles) * 300
        // The control's state steps as each game's screen closes, or with
        // SURROUND_UI_GAME_CONTROL_CYCLE=on-appear as each one opens, inside
        // the tab bar's hide.
        guard let step = Contract.GameControlCycle(
            rawValue: environment["SURROUND_UI_GAME_CONTROL_CYCLE"] ?? Contract.GameControlCycle.onDisappear.rawValue
        ) else {
            XCTFail("SURROUND_UI_GAME_CONTROL_CYCLE must be on-disappear or on-appear.")
            return
        }
        var arguments = [
            Contract.liveGameBannerNavigationLaunchArgument,
            Contract.fixtureClockTicksLaunchArgument,
            Contract.gameControlCycleLaunchArgument, step.rawValue,
        ]
        // SURROUND_UI_MAIN_THREAD_WATCHDOG=1 logs every main-queue gap of
        // 250 ms or more (MainThreadWatchdog.swift).
        if environment["SURROUND_UI_MAIN_THREAD_WATCHDOG"] == "1" {
            arguments.append(Contract.mainThreadWatchdogLaunchArgument)
        }
        // SURROUND_UI_FORUM_224_CONTROL=<low>,<high> brings back version
        // 2.4's bottom bar, which should freeze the app inside a hide.
        if let band = environment["SURROUND_UI_FORUM_224_CONTROL"] {
            let flags = [Contract.launchArgument, Contract.forum224ControlLaunchArgument, band]
            guard (try? Contract.GameControlDrivers.parse(flags))?.freezeControl != nil else {
                XCTFail("SURROUND_UI_FORUM_224_CONTROL must be <low>,<high> in points, such as 70,122.")
                return
            }
            arguments += [Contract.forum224ControlLaunchArgument, band]
        }
        // SURROUND_UI_OWN_GAME_NAVIGATION_WINDOW=375x548 runs every cycle in
        // an iPad window of that size, set by its resize grabber.
        var windowSize: CGSize?
        if let requested = environment["SURROUND_UI_OWN_GAME_NAVIGATION_WINDOW"] {
            let sides = requested.split(separator: "x", omittingEmptySubsequences: false).map { Double($0) }
            guard sides.count == 2, let width = sides[0], let height = sides[1], width > 0, height > 0 else {
                XCTFail("SURROUND_UI_OWN_GAME_NAVIGATION_WINDOW must be WIDTHxHEIGHT in points, such as 375x548.")
                return
            }
            guard UIDevice.current.userInterfaceIdiom == .pad else {
                XCTFail("SURROUND_UI_OWN_GAME_NAVIGATION_WINDOW needs an iPad, whose windows resize.")
                return
            }
            windowSize = CGSize(width: width, height: height)
        }
        let app = launchApp(additionalLaunchArguments: arguments, orientation: .portrait)
        // The Duo keeps the pose Device Hub set, which XCUIDevice can't
        // turn: every cycle runs in the orientation the pose launched in,
        // which XCTest is told too.
        var orientation = UIDeviceOrientation.portrait
        if isDuo {
            element(Contract.AccessibilityID.screenHome, in: app)
            let window = windowFrame(in: app)
            if window.width > window.height {
                orientation = .landscapeLeft
                XCUIDevice.shared.orientation = orientation
            }
        }
        defer { XCUIDevice.shared.orientation = orientation }
        if UIDevice.current.userInterfaceIdiom == .pad {
            element(Contract.AccessibilityID.screenHome, in: app)
        }
        if let windowSize {
            // iPadOS keeps a window's size across launches: give it back.
            addTeardownBlock { [weak self] in
                if app.state == .runningForeground { self?.restoreFullSizeWindow(in: app) }
            }
            let window = resizeWindow(to: windowSize, in: app)
            XCTAssertEqual(window.width, windowSize.width, accuracy: 1, "The window reaches the requested width.")
            XCTAssertEqual(window.height, windowSize.height, accuracy: 1, "The window reaches the requested height.")
            FileHandle.standardOutput.write(Data(
                "[OwnGameFreezeRegression] window=\(window) application=\(app.frame)\n".utf8))
        }
        let id = Contract.AccessibilityID.self
        let gameIDs = Contract.liveBannerCorrespondenceGameIDs
        let liveGameID = Contract.fixtureGameID
        let historyGameID = Contract.liveBannerHistoryGameID
        // Filter by exact ID first so only matches incur label, value and placeholder reads.
        // The second matcher keeps the container ID in XCTest logs and stall reports.
        func container(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == %@", identifier))
                .matching(identifier: identifier).firstMatch
        }
        let popover = container(id.gameActiveGamesPopover)
        let history = container(id.screenGameHistory)
        let board = app.descendants(matching: .any)
            .matching(identifier: id.gameBoard).firstMatch
        let firstState = app.descendants(matching: .any)
            .matching(identifier: id.gameControlFirstState).firstMatch
        let control = app.buttons.matching(identifier: id.gameActiveGamesButton).firstMatch
        // The control's state as the screens see it. The cycle starts at
        // the chip and steps as each game's screen closes, or opens.
        typealias CycleState = Contract.GameControlCycleState
        var cycleState = CycleState.chip
        // Each state Home's Activity was seen to show after a Back.
        var statesOnHome = Set<CycleState>()

        func checkpoint(_ phase: String, cycle: Int) {
            let message = "[OwnGameFreezeRegression] cycle=\(cycle)/\(cycles) phase=\(phase) "
                + "orientation=\(XCUIDevice.shared.orientation.rawValue) state=\(cycleState) "
                + "uptime=\(ProcessInfo.processInfo.systemUptime)\n"
            FileHandle.standardOutput.write(Data(message.utf8))
        }

        @discardableResult
        func requireWithEvidence(_ satisfied: Bool, _ message: String) -> Bool {
            if !satisfied {
                keepScreenshot("Own-game navigation failure", in: app)
                let hierarchy = XCTAttachment(string: app.debugDescription)
                hierarchy.name = "Own-game navigation failure – " + message
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
            }
            XCTAssertTrue(satisfied, message)
            return satisfied
        }

        /// Taps the target once it exists and is hittable: at `point` when
        /// one is given, else wherever XCTest aims an element tap.
        func tapReady(_ target: XCUIElement, description: String, at point: XCUICoordinate? = nil) {
            guard requireWithEvidence(target.exists(within: 10),
                                      "Expected \(description)."),
                  requireWithEvidence(waitUntilHittable(target, timeout: 10),
                                      "Expected responsive \(description) within ten seconds.") else { return }
            if let point {
                point.tap()
            } else {
                target.tap()
            }
        }

        func homeViewport() -> CGRect {
            // Home's scroll-view AX frame can include the entire window,
            // including native bars. Its contained screen.home node exposes
            // the actual clipped content frame; intersect the wrappers so a
            // landscape drag stays inside that visible scroll viewport.
            let window = windowFrame(in: app)
            // Nothing floats over the top of Home's content, so the viewport
            // starts at its top edge.
            var viewport = app.descendants(matching: .any).matching(identifier: id.screenHome)
                .allElementsBoundByIndex.map(\.frame)
                .filter { !$0.isEmpty && $0.intersects(window) }
                .reduce(window) { $0.intersection($1) }
                .insetBy(dx: 8, dy: 8)
            // It ends above the bottom chrome, a tab bar, the Activity bar or
            // a docked keyboard, wherever Home's frame ends: a drag that
            // starts on one doesn't move Home, and a tap reaches it.
            if let chromeTop = bottomChromeTop(over: viewport, in: app), chromeTop - 8 < viewport.maxY {
                viewport.size.height = max(0, chromeTop - 8 - viewport.minY)
            }
            return viewport
        }

        /// Taps one of Home's buttons once a bounded drag of Home's own
        /// content has brought its centre clear of the bars above and below.
        /// A button not in the tree yet lies off screen, above for games and
        /// below for the history list's button, and Home drags toward it,
        /// then the other way after three drags that didn't find it
        /// (`HomeRowSearch`).
        func tapOnHome(_ identifier: String, description: String, liesAbove: Bool) {
            let home = app.scrollViews.matching(identifier: id.screenHome).firstMatch
            guard requireWithEvidence(home.exists(within: 10),
                                      "Expected Home's scroll view.") else { return }
            let matches = home.buttons.matching(identifier: identifier)
            // A drag that carries the button past the viewport is followed
            // by shorter ones the other way, so the search settles.
            var damping: CGFloat = 1
            var draggedUp: Bool?
            var search = HomeRowSearch(liesAbove: liesAbove)
            for attempt in 0...12 {
                // Resolve again after every rotation/scroll. Existence alone
                // also matches cards clipped below the landscape tab bar.
                let target = matches.firstMatch
                let viewport = homeViewport()
                guard requireWithEvidence(!viewport.isEmpty && !viewport.isNull,
                                          "Expected Home's visible content viewport.") else { return }
                if target.exists {
                    let frame = target.frame
                    let tapPoint = CGPoint(x: frame.midX, y: frame.midY)
                    // A partially clipped board remains usable when its
                    // center is clear of both bars. Requiring the whole
                    // thumbnail to fit caused unnecessary reverse drags after
                    // native scrolling. Tap that center by position. An
                    // element tap aims at the middle of the part inside the
                    // window instead, and on an iPad in landscape XCTest
                    // sends that point unrotated when the board crosses the
                    // window's edge, so the touch lands elsewhere, such as on
                    // the sidebar.
                    if viewport.contains(tapPoint) && target.isHittable {
                        let center = home.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                            dx: tapPoint.x - home.frame.minX, dy: tapPoint.y - home.frame.minY
                        ))
                        tapReady(target, description: description, at: center)
                        return
                    }
                }
                guard attempt < 12 else { break }
                let before = target.exists ? target.frame : nil
                let delta = before.map { $0.midY - viewport.midY }
                    ?? (search.dragForMissingRow() ? -viewport.height : viewport.height)
                // Only a found button's correction shortens the next drag;
                // turning a search the other way doesn't.
                if before != nil, let draggedUp, draggedUp != (delta >= 0) { damping /= 2 }
                draggedUp = delta >= 0
                let distance = max(40, min(abs(delta), viewport.height * (before == nil ? 0.8 : 0.6)) * damping)
                let startY = delta >= 0 ? viewport.maxY : viewport.minY
                let endY = startY + (delta >= 0 ? -distance : distance)
                let origin = home.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(
                    dx: viewport.midX - home.frame.minX, dy: startY - home.frame.minY
                ))
                let end = origin.withOffset(CGVector(
                    dx: viewport.midX - home.frame.minX, dy: endY - home.frame.minY
                ))
                // Slowly, and held before lifting, so Home stops where the
                // drag ends instead of carrying on.
                start.press(forDuration: 0.05, thenDragTo: end,
                            withVelocity: .slow, thenHoldForDuration: 0.3)
                // A drag that moves nothing it has found is a frozen Home.
                guard let before else { continue }
                guard requireWithEvidence(pollUntil(timeout: 10) {
                    let refreshed = matches.firstMatch
                    return refreshed.exists && refreshed.frame != before
                }, "The scoped Home drag must move \(description) within ten seconds.") else { return }
            }
            requireWithEvidence(false, "Expected visible, responsive \(description) after scoped scrolling.")
        }

        func waitForGame(_ gameID: Int) {
            element(id.gameDetail(gameID), in: app)
            XCTAssertTrue(board.exists(within: 10))
            XCTAssertTrue(pollUntil(timeout: 10) { !popover.exists },
                          "The selected game must have an unobstructed board.")
        }

        // SURROUND_UI_SUPERCHAT_MIDWAY=1 (TEST_RUNNER_SURROUND_UI_SUPERCHAT_MIDWAY
        // through xcodebuild): after half the cycles, the moderator cover rises
        // over the open game and lowers again; the remaining navigation must
        // stay responsive. Without it the journey is unchanged.
        let raisesCoverMidway = environment["SURROUND_UI_SUPERCHAT_MIDWAY"] == "1"

        func raiseAndLowerTheCover() {
            let cover = app.descendants(matching: .any).matching(identifier: id.superchatCover).firstMatch
            guard requireWithEvidence(waitUntilHittable(board, timeout: 10),
                                      "The board must be usable before the cover rises.") else { return }
            post(.start)
            guard requireWithEvidence(cover.exists(within: 10),
                                      "The moderator cover must rise over the game within ten seconds.") else { return }
            requireWithEvidence(pollUntil(timeout: 10) { board.exists && !board.isHittable },
                                "The board must not be hittable under the cover.")
            post(.end)
            tapReady(app.buttons.matching(identifier: id.superchatCoverDone).firstMatch,
                     description: "the cover's Done")
            requireWithEvidence(pollUntil(timeout: 10) { !cover.exists },
                                "Done must lower the cover within ten seconds.")
        }

        /// The screen's one visible Back, which iOS 18 names after the
        /// screen it returns to. The control's base form shares Home's
        /// title as its label, so it never counts. In the Duo's wide poses a
        /// game hides its navigation bar and draws its own Back.
        func tapBack(to title: String, description: String) {
            let identifiedBacks = app.buttons.matching(identifier: "BackButton")
            let navigationBacks = app.navigationBars.buttons.matching(NSPredicate(
                format: "identifier != %@ AND (label == %@ OR label == %@)",
                id.gameActiveGamesButton, title, "Back"
            ))
            let gameBacks = app.buttons.matching(identifier: id.gameBack)
            var visibleBack: XCUIElement?
            XCTAssertTrue(pollUntil(timeout: 10) {
                let identified = identifiedBacks.allElementsBoundByIndex.filter { $0.isHittable }
                if identified.count == 1 {
                    visibleBack = identified[0]
                } else if identified.isEmpty {
                    let titled = navigationBacks.allElementsBoundByIndex.filter { $0.isHittable }
                    if titled.count == 1 {
                        visibleBack = titled[0]
                    } else if titled.isEmpty, isDuo {
                        let drawn = gameBacks.allElementsBoundByIndex.filter { $0.isHittable }
                        visibleBack = drawn.count == 1 ? drawn[0] : nil
                    } else {
                        visibleBack = nil
                    }
                } else {
                    visibleBack = nil
                }
                return visibleBack != nil
            }, "Expected the screen's unique visible Back control.")
            guard let visibleBack else { return }
            tapReady(visibleBack, description: description)
        }

        func leaves(_ gameID: Int) {
            XCTAssertTrue(pollUntil(timeout: 10) {
                !app.descendants(matching: .any).matching(identifier: id.gameDetail(gameID)).firstMatch.exists
            }, "Back must leave Game Detail, not merely dismiss a popover.")
        }

        func returnHome(from gameID: Int) {
            tapBack(to: "Active games", description: "Back to Home")
            element(id.screenHome, in: app)
            leaves(gameID)
        }

        func stepOnClose() {
            if step == .onDisappear { cycleState = cycleState.next }
        }

        /// What each screen's control first draws in each state: Home's
        /// correspondence games have the picker, the live game is the one
        /// the chip shows elsewhere, and Game history's finished game has
        /// no picker, so with nothing waiting it has no control.
        func expectedFirstState(in gameID: Int, meeting state: CycleState) -> String {
            let chip = "chip game-\(liveGameID) +0"
            switch (gameID, state) {
            case (liveGameID, .dot): return "dot"
            case (liveGameID, _): return "base +0"
            case (historyGameID, .base): return "none"
            case (historyGameID, .dot): return "inbox 1"
            case (_, .base): return "base +0"
            case (_, .dot): return "base +1"
            case (_, .chip), (_, .outage): return chip
            }
        }

        func checkFirstState(in gameID: Int, meeting state: CycleState, cycle: Int) {
            let expected = expectedFirstState(in: gameID, meeting: state)
            requireWithEvidence(pollUntil(timeout: 10) { firstState.value as? String == expected },
                                "Cycle \(cycle): game \(gameID) in the \(state) state first draws \(expected), "
                                    + "not \(String(describing: firstState.value)).")
        }

        /// In the chip state the chip's countdown, which its label speaks,
        /// moves between two reads. In the outage the screens show a frozen
        /// clock, so it isn't read there. The Duo's game shows the control
        /// on its rail as the native item, whose label speaks no time.
        func checkTheChipTicks(in gameID: Int, cycle: Int) {
            guard cycleState == .chip, gameID != liveGameID, !isDuo else { return }
            guard requireWithEvidence(control.exists(within: 10),
                                      "Cycle \(cycle): expected the chip in game \(gameID).") else { return }
            let before = control.label
            Thread.sleep(forTimeInterval: 2)
            let after = control.label
            requireWithEvidence(after != before, "Cycle \(cycle): the chip's countdown ticks: '\(before)', then '\(after)'.")
        }

        // The Activity bar on Home, read from one snapshot: the floating
        // bar's applied state and its lead's words, or, where an iPad's
        // sidebar shows instead, the Now section's rows on screen, top
        // first, and its status row.
        struct HomeActivity: CustomStringConvertible {
            var applied: String?
            var lead = ""
            var rows: [(id: String, words: String)] = []
            var status: String?

            /// A floating bar is applied: a UIKit accessory clearing says "none".
            var hasBar: Bool { applied.map { $0 != "none" } ?? false }

            var description: String {
                hasBar ? "bar \(applied ?? "") lead '\(lead)'"
                    : "Now rows \(rows.map { "\($0.id) '\($0.words)'" }) status \(status ?? "none")"
                        + (applied.map { ", bar \($0)" } ?? "")
            }
        }

        func homeActivity() -> HomeActivity {
            var reading = HomeActivity()
            guard let root = try? app.snapshot() else { return reading }
            let window = root.children.first { $0.elementType == .window }?.frame ?? root.frame
            var rows = [(id: String, words: String, top: CGFloat)]()
            var pending: [XCUIElementSnapshot] = [root]
            while let node = pending.popLast() {
                let words = node.label + " " + (node.value as? String ?? "")
                switch node.identifier {
                case id.activityBarState where reading.applied == nil:
                    reading.applied = node.value as? String
                case id.activityBarLead where reading.lead.isEmpty:
                    reading.lead = words
                case id.rootConnectionStatus where reading.status == nil:
                    reading.status = node.label
                case let row where row.hasPrefix("activity.now.row.") && !row.hasSuffix(".action")
                    && node.frame.intersects(window) && node.frame.minX >= window.minX - 1:
                    rows.append((id: row, words: words, top: node.frame.minY))
                default:
                    break
                }
                pending.append(contentsOf: node.children)
            }
            reading.rows = rows.sorted { $0.top < $1.top }.map { (id: $0.id, words: $0.words) }
            return reading
        }

        /// What leads Home in each state: 26268404 on your move, then on
        /// their move, the live challenge the dot state brings, which leads
        /// before a game on their move, and the outage, whose game lead says
        /// "Reconnecting to OGS" from 2 s in, and from 30 s in the bar Can’t
        /// reach OGS. The Now section says the outage in its status row,
        /// above the game's row.
        func homeShows(_ state: CycleState, _ reading: HomeActivity) -> Bool {
            let reconnecting = "Reconnecting to OGS"
            let liveGame = "game-\(liveGameID)"
            let challenge = "challenge-\(Contract.ActivityFixtureID.usualChallengeID)"
            if reading.hasBar, let applied = reading.applied {
                let kind = applied.split(separator: " ").prefix(2).joined(separator: " ")
                switch state {
                case .chip:
                    return kind == "live \(liveGame)" && reading.lead.contains("Your move")
                        && !reading.lead.contains(reconnecting)
                case .base:
                    return kind == "live \(liveGame)" && reading.lead.contains("Their move")
                        && !reading.lead.contains(reconnecting)
                case .dot:
                    return kind == "challenge \(challenge)"
                case .outage:
                    return (kind == "live \(liveGame)" && reading.lead.contains(reconnecting))
                        || applied.hasPrefix("unreachable ")
                }
            }
            guard let first = reading.rows.first else { return false }
            let isDown = [reconnecting, "Can’t reach OGS"].contains(reading.status ?? "")
            switch state {
            case .chip: return !isDown && first.id == id.activityNowRow(liveGame) && first.words.contains("Your move")
            case .base: return !isDown && first.id == id.activityNowRow(liveGame) && first.words.contains("Their move")
            case .dot: return !isDown && first.id == id.activityNowRow(challenge)
            case .outage: return isDown && first.id == id.activityNowRow(liveGame)
            }
        }

        /// After each Back to Home, the bar, or on an iPad with its sidebar
        /// shown the Now section, shows what leads in the cycle's state, as
        /// the bar's Debug element says what its host applied. With
        /// on-appear the state stepped inside the game's hide, so Home must
        /// show the new content.
        func checkTheBarOnHome(cycle: Int, after back: String) {
            var reading = HomeActivity()
            let shows = pollUntil(timeout: 10) {
                reading = homeActivity()
                return homeShows(cycleState, reading)
            }
            if shows { statesOnHome.insert(cycleState) }
            var ahead = ""
            if !shows, homeShows(cycleState.next, reading) {
                ahead = " The \(cycleState.next) state, the next one, looks like that. The cycle takes a step too many "
                    + "when a game's board goes before its screen or a game was open twice (GAME-CONTROL-CYCLE in the "
                    + "app's log)."
                // Both have the same lead, and only the outage names itself.
                if cycleState == .outage { ahead += " Or Home doesn't say that the connection is down." }
            }
            requireWithEvidence(shows, "Cycle \(cycle): after \(back), Home's Activity should show the \(cycleState) "
                + "state, but shows: \(reading).\(ahead)")
        }

        /// In each game, no floating bar: no host applies one.
        func checkNoBarInTheGame(_ gameID: Int, cycle: Int) {
            var applied: String?
            requireWithEvidence(pollUntil(timeout: 10) {
                applied = self.activityBarAppliedState(in: app)
                return applied == nil || applied == "none"
            }, "Cycle \(cycle): game \(gameID) shows no Activity bar, but its host applied \(applied ?? "none").")
        }

        /// Opens a game as `navigate` does, a hide, and checks the state the
        /// open met, and that the game shows no bar. Two seconds into an
        /// outage the status shows, so an open that meets one waits on Home
        /// first: the opened screen has the status from its first frame,
        /// during its hide.
        func openGame(_ gameID: Int, cycle: Int, by navigate: () -> Void) {
            let met = cycleState
            if met == .outage { Thread.sleep(forTimeInterval: 3) }
            navigate()
            waitForGame(gameID)
            checkFirstState(in: gameID, meeting: met, cycle: cycle)
            checkNoBarInTheGame(gameID, cycle: cycle)
            if step == .onAppear { cycleState = cycleState.next }
            checkTheChipTicks(in: gameID, cycle: cycle)
        }

        func openHistoryGame() {
            tapOnHome(id.homeHistoryViewAll, description: "Home's history list", liesAbove: false)
            guard requireWithEvidence(history.exists(within: 10),
                                      "Game history must open within ten seconds.") else { return }
            // Home keeps its own row for the game behind the pushed list.
            tapReady(history.descendants(matching: .any).matching(identifier: id.homeHistoryGame(historyGameID))
                        .firstMatch, description: "the finished game in Game history")
        }

        for cycle in 1...cycles {
            // A resized iPad window keeps its shape when the device turns,
            // and the Duo its pose.
            if windowSize == nil, !isDuo, cycle == cycles / 2 + 1 {
                XCUIDevice.shared.orientation = .landscapeLeft
                var previousViewport: CGRect?
                requireWithEvidence(pollUntil(timeout: 10) {
                    let viewport = homeViewport()
                    defer { previousViewport = viewport }
                    return XCUIDevice.shared.orientation == .landscapeLeft
                        && app.frame.width > app.frame.height
                        && !viewport.isEmpty && !viewport.isNull
                        && viewport == previousViewport
                }, "Landscape Home must expose settled content geometry within ten seconds.")
            }
            XCTContext.runActivity(named: "Own-game navigation cycle \(cycle) of \(cycles)") { _ in
                checkpoint("open-own-game", cycle: cycle)
                openGame(gameIDs[0], cycle: cycle) {
                    tapOnHome(id.homeGame(gameIDs[0]), description: "own correspondence game \(gameIDs[0])",
                              liesAbove: true)
                }

                if raisesCoverMidway && cycle == cycles / 2 + 1 {
                    checkpoint("superchat-midway", cycle: cycle)
                    raiseAndLowerTheCover()
                }

                checkpoint("switch-own-game", cycle: cycle)
                openGameControlPopover(in: app, popover: popover)
                // Keep the button named in XCTest's readiness checks so the
                // CI supervisor can prioritize a stalled entry lookup.
                let secondGame = popover.buttons.matching(
                    identifier: id.gameActiveGamesEntry(gameIDs[1])
                ).firstMatch
                tapReady(secondGame, description: "second own correspondence game")
                waitForGame(gameIDs[1])
                // A switch in place draws the state the screen shows now.
                checkFirstState(in: gameIDs[1], meeting: cycleState, cycle: cycle)
                checkNoBarInTheGame(gameIDs[1], cycle: cycle)

                // A new navigation action must still work after the popover
                // disappears. A screenshot or the visible board is not enough.
                checkpoint("return-home", cycle: cycle)
                returnHome(from: gameIDs[1])
                stepOnClose()
                checkTheBarOnHome(cycle: cycle, after: "Back from game \(gameIDs[1])")

                checkpoint("open-live-game", cycle: cycle)
                openGame(liveGameID, cycle: cycle) {
                    tapOnHome(id.homeGame(liveGameID), description: "the live game \(liveGameID)", liesAbove: true)
                }
                checkpoint("return-from-live-game", cycle: cycle)
                returnHome(from: liveGameID)
                stepOnClose()
                checkTheBarOnHome(cycle: cycle, after: "Back from the live game")

                checkpoint("open-history-game", cycle: cycle)
                openGame(historyGameID, cycle: cycle, by: openHistoryGame)
                checkpoint("return-to-game-history", cycle: cycle)
                tapBack(to: "Game history", description: "Back to Game history")
                requireWithEvidence(history.exists(within: 10),
                                    "Back must return to Game history within ten seconds.")
                leaves(historyGameID)
                stepOnClose()
                checkpoint("return-home-from-game-history", cycle: cycle)
                tapBack(to: "Active games", description: "Back to Home from Game history")
                element(id.screenHome, in: app)
                XCTAssertTrue(pollUntil(timeout: 10) { !history.exists }, "Back must leave Game history.")
                checkTheBarOnHome(cycle: cycle, after: "Back from Game history")
                checkpoint("complete", cycle: cycle)
            }
        }
        openGame(gameIDs[1], cycle: cycles + 1) {
            tapOnHome(id.homeGame(gameIDs[1]), description: "own correspondence game \(gameIDs[1])",
                      liesAbove: true)
        }
        returnHome(from: gameIDs[1])
        stepOnClose()
        checkTheBarOnHome(cycle: cycles + 1, after: "Back from game \(gameIDs[1])")
        XCTAssertEqual(statesOnHome, Set(CycleState.allCases),
                       "After its Backs Home's Activity showed every state of the cycle: \(statesOnHome)")
        keepScreenshot("Own-game navigation remained responsive after \(cycles) cycles", in: app)
        #endif
    }

    func testTheBarCountsUnreadAndTheGamePopoverReadsThem() {
        // The basic game fixture has no private messages. Explicitly seed
        // incoming messages so +N counts unread conversations.
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.messagesContentLaunchArgument,
        ], orientation: .portrait)
        let id = SurroundUITestContract.AccessibilityID.self
        let gameID = SurroundUITestContract.fixtureGameID
        // The fixture's conversations, newest first: hakhoa, then khoahong.
        let newestPeerID = 765_826
        let olderPeerID = 955_348
        let bar = app.descendants(matching: .any).matching(identifier: id.activityBar).firstMatch
        // 26268404 leads, and +N, in the bar or the Now section's All
        // activity, counts the two unread conversations.
        XCTAssertTrue(pollUntil(timeout: 10) { self.activityPlusN(in: app) == 2 },
                      "Home's +N counts the fixture's two unread conversations: "
                        + String(describing: activityPlusN(in: app)))
        keepScreenshot("Home with +2 for two unread conversations", in: app)
        tap(id.homeGame(gameID), in: app)
        let gameDetail = element(id.gameDetail(gameID), in: app)

        // The bar leaves games: in a game, Messages is in the in-game
        // control's popover, in every pose.
        XCTAssertTrue(pollUntil(timeout: 10) { !bar.exists }, "Game Detail shows no Activity bar.")
        keepScreenshot("Game Detail without the Activity bar", in: app)

        _ = openGameControlPopover(in: app)
        let popover = app.popovers.firstMatch
        let conversation = app.descendants(matching: .any).matching(identifier: "messages.conversation").firstMatch
        // Back inside the popover, never Game Detail's own Back.
        func backToActivity() {
            let back = popover.navigationBars.buttons.matching(NSPredicate(
                format: "identifier == %@ OR label == %@ OR label == %@", "BackButton", "Activity", "Back"
            )).firstMatch
            tap(back, description: "Back to Activity", in: app)
            XCTAssertTrue(pollUntil(timeout: 10) { !conversation.exists }, "Back shows Activity's list.")
            element(id.activityList, in: app)
        }

        // The control's popover lists both unread conversations under
        // Messages, and neither opens by itself.
        element(id.activityList, in: app)
        XCTAssertTrue(app.popovers.firstMatch.exists, "In a game, Activity is a popover.")
        element(id.activitySection("messages"), in: app)
        let newest = element(id.activityRow("conversation-\(newestPeerID)"), in: app)
        element(id.activityRow("conversation-\(olderPeerID)"), in: app)
        XCTAssertTrue(waitUntilHittable(newest, timeout: 10), "The popover reaches Messages.")
        XCTAssertFalse(conversation.exists, "With two unread conversations, neither opens by itself.")
        keepScreenshot("The control's popover at Messages", in: app)

        tap(newest, description: "Open the newest conversation", in: app)
        element("messages.conversation.profile.\(newestPeerID)", in: app)
        backToActivity()
        dismissPopover(in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: id.activityList).firstMatch.exists,
                       "Closing the popover closes Activity.")
        XCTAssertTrue(gameDetail.exists, "Closing Activity returns to Game Detail.")
        XCTAssertFalse(bar.exists, "Still no Activity bar in the game.")

        // Back on Home, +N counts the one unread conversation left.
        returnHomeFromFixtureGame(in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { self.activityPlusN(in: app) == 1 },
                      "Reading a conversation in the game's popover marks it read: "
                        + String(describing: activityPlusN(in: app)))
    }

    func testTheBarsLiveGameUsesHomeNavigationStack() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
        ], orientation: .portrait)
        let correspondenceID = SurroundUITestContract.liveBannerCorrespondenceGameIDs[0]
        let correspondence = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.homeGame(correspondenceID),
            in: app
        )
        scrollIntoTappableArea(correspondence, in: app)
        tap(correspondence, description: "Open correspondence game", in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(correspondenceID), in: app)
        let carousel = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameActiveGamesCarousel).firstMatch
        XCTAssertFalse(carousel.exists, "Active games must stay hidden until requested.")
        // Root screens show the live game on your move in the Activity bar,
        // or in the Now section on an iPad with its sidebar shown; a game
        // shows it in its control instead.
        let bar = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.activityBar).firstMatch
        let liveGameRow = "game-\(SurroundUITestContract.fixtureGameID)"

        func assertLiveGameOpened() {
            element(
                SurroundUITestContract.AccessibilityID.gameDetail(SurroundUITestContract.fixtureGameID),
                in: app
            )
            XCTAssertTrue(pollUntil(timeout: 10) { !bar.exists }, "A game shows no Activity bar.")
            XCTAssertFalse(carousel.exists, "The correspondence carousel must not remain on the only live game.")
            XCTAssertFalse(app.navigationBars.buttons["Close"].exists, "Active games must open in the navigation stack.")
            XCTAssertFalse(
                app.buttons[SurroundUITestContract.AccessibilityID.gameZenExit].exists,
                "The live game must open outside Zen mode."
            )
        }

        func openLiveGameFromBar() {
            let lead = activityLead(nowRow: liveGameRow, in: app)
            tap(lead, description: "Open active live game", in: app)
            assertLiveGameOpened()
        }

        /// The in-game control's chip, or Zen's control beside Exit, shows
        /// the live game on your move. Pressed at its centre, as the other
        /// journeys press the control. On the Duo the in-game control is a
        /// native item in every pose, which can't show the chip: on the
        /// rail when closed and in the wide poses, and in the tall poses in
        /// a top bar whose row the status bar shares, too narrow for the
        /// chip (`GameControlForm.narrowTopBar`). Its tap opens the popover,
        /// which leads with the chip's game, and that row makes the chip's
        /// switch. Zen's control switches at a tap everywhere.
        func openLiveGameFromControl(_ identifier: String, _ description: String) {
            let control = app.buttons.matching(identifier: identifier).firstMatch
            XCTAssertTrue(control.exists(within: 10), description)
            XCTAssertTrue(waitUntilHittable(control, timeout: 10), description)
            XCTAssertTrue(pollUntil(timeout: 10) { !bar.exists }, "A game shows no Activity bar.")
            let isTheDuosNativeItem = isDuo
                && identifier == SurroundUITestContract.AccessibilityID.gameActiveGamesButton
            activate(control, at: CGVector(dx: 0.5, dy: 0.5))
            if isTheDuosNativeItem {
                let popover = element(SurroundUITestContract.AccessibilityID.gameActiveGamesPopover, in: app)
                let row = popover.descendants(matching: .any)
                    .matching(identifier: SurroundUITestContract.AccessibilityID.activityRow(liveGameRow))
                    .firstMatch
                XCTAssertTrue(row.exists(within: 10), "The native item's popover leads with the chip's game")
                tap(row, description: "the chip's game in the native item's popover", in: app)
            }
            assertLiveGameOpened()
        }

        func backToHome() {
            #if targetEnvironment(macCatalyst)
            goBack(in: app)
            XCTAssertTrue(pollUntil(timeout: 10) { self.mainWindow(app).title == "Home" })
            #else
            // iOS 18 exposes the destination title; newer UIKit uses BackButton.
            // Trailing toolbar controls can overflow, so match Back directly,
            // never the in-game control's base form, which shares the label.
            // The Duo holds Back outside a navigation bar: UIKit's on the
            // closed screen's rail, and in the wide poses the game's own.
            let back = visibleBack(NSPredicate(
                format: "identifier IN %@ OR (identifier != %@ AND label == %@)",
                ["BackButton", SurroundUITestContract.AccessibilityID.gameBack],
                SurroundUITestContract.AccessibilityID.gameActiveGamesButton, "Active games"
            ), in: app, description: "the game's Back")
            guard let back else { return }
            tap(back, description: "Back to active games", in: app)
            // Identify Home by its navigation bar and screen, even when its
            // New game button is scrolled offscreen after returning from history.
            XCTAssertTrue(app.navigationBars["Active games"].exists(within: 10))
            #endif
            element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
            XCTAssertFalse(app.descendants(matching: .any)
                .matching(identifier: SurroundUITestContract.AccessibilityID.screenGameHistory)
                .firstMatch.exists)
        }

        activateZenControl(SurroundUITestContract.AccessibilityID.gameZenEnter, in: app)
        element(SurroundUITestContract.AccessibilityID.gameZenExit, in: app)
        openLiveGameFromControl(SurroundUITestContract.AccessibilityID.gameZenControl,
                                "Correspondence Zen shows the live game on your move")
        keepScreenshot("Zen control – replaces correspondence detail", in: app)
        backToHome()

        // From another tab, the bar's live game opens on Home's route.
        selectMainNavigation(SurroundUITestContract.AccessibilityID.navigationPublicGames, in: app)
        element(SurroundUITestContract.AccessibilityID.screenPublicGames, in: app)
        openLiveGameFromBar()
        backToHome()

        // Home's own scroll view takes the swipes, as for its history row
        // below: on the Duo's cover screen on its side, View all is below
        // the fold, and four swipes on the app left it there.
        func openGameHistory() {
            let history = elementAfterScrolling(
                SurroundUITestContract.AccessibilityID.homeHistoryViewAll,
                in: app,
                within: element(SurroundUITestContract.AccessibilityID.screenHome, in: app, matching: .scrollView),
                matching: .button
            )
            scrollIntoTappableArea(history, in: app)
            tap(history, description: "Open game history", in: app)
            element(SurroundUITestContract.AccessibilityID.screenGameHistory, in: app)
        }

        openGameHistory()
        openLiveGameFromBar()
        backToHome()

        // Two levels deep. The chip has to pop Game history *and* its detail
        // while pushing Home's own destination in the same update.
        openGameHistory()
        let historyGameID = SurroundUITestContract.liveBannerHistoryGameID
        // Home keeps its own copy of the same row behind the pushed screen, so
        // scope the query to Game history rather than taking a first match.
        let historyGame = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.screenGameHistory)
            .firstMatch
            .descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.homeHistoryGame(historyGameID))
            .firstMatch
        XCTAssertTrue(historyGame.exists(within: 10))
        scrollIntoTappableArea(historyGame, in: app)
        tap(historyGame, description: "Open your finished realtime game from history", in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(historyGameID), in: app)
        // A history game's control is the chip for the live game on your
        // move, and its popover has no picker: off Home's route a switch
        // goes through Home.
        #if DEBUG
        let firstState = element(SurroundUITestContract.AccessibilityID.gameControlFirstState, in: app)
        XCTAssertTrue((firstState.value as? String)?.hasPrefix("chip") == true,
                      "A history game shows the chip: \(String(describing: firstState.value))")
        #endif
        let historyPopover = openGameControlPopover(in: app)
        element(SurroundUITestContract.AccessibilityID.activityList, in: app)
        XCTAssertFalse(historyPopover.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameActiveGamesCarousel).firstMatch.exists,
                       "A history game's popover has no picker.")
        dismissPopover(in: app)
        openLiveGameFromControl(SurroundUITestContract.AccessibilityID.gameActiveGamesButton,
                                "Your finished realtime game offers the separate active live game")
        keepScreenshot("Chip – replaces a history detail", in: app)
        backToHome()

        // The same finished game opened from Home's own history section is
        // Home's active game. It must still offer the live game (and a
        // rematch offer). Home's own scroll view takes the swipes: the
        // app's go to the Duo's first display, its outer screen, which is
        // dark while the Duo is open.
        let homeHistoryGame = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.homeHistoryGame(historyGameID),
            in: app,
            within: element(SurroundUITestContract.AccessibilityID.screenHome, in: app, matching: .scrollView)
        )
        scrollIntoTappableArea(homeHistoryGame, in: app)
        tap(homeHistoryGame, description: "Open your finished realtime game from Home", in: app)
        element(SurroundUITestContract.AccessibilityID.gameDetail(historyGameID), in: app)
        openLiveGameFromControl(SurroundUITestContract.AccessibilityID.gameActiveGamesButton,
                                "A finished realtime game opened from Home offers the live game")
        backToHome()
    }

    func testTheZenCircleRestoresCompactChatBoard() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The compact Chat layout requires an iOS device.")
        #else
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
            SurroundUITestContract.compactGameLayoutLaunchArgument,
        ], orientation: .portrait)
        let correspondence = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.homeGame(
                SurroundUITestContract.liveBannerCorrespondenceGameIDs[0]
            ),
            in: app
        )
        scrollIntoTappableArea(correspondence, in: app)
        tap(correspondence, description: "Open correspondence game", in: app)

        selectSegment(at: 2, in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker, app: app)
        dismissCompactChatInputAndWaitForLayout(in: app)
        tap(SurroundUITestContract.AccessibilityID.gameChatBoardHide, in: app, matching: .button)
        element(SurroundUITestContract.AccessibilityID.gameChatBoardShow, in: app, matching: .button)
        XCTAssertTrue(pollUntil(timeout: 10) { !gameBoardIsShown(in: app) })

        selectSegment(at: 1, in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker, app: app)
        activateZenControl(SurroundUITestContract.AccessibilityID.gameZenEnter, in: app)
        element(SurroundUITestContract.AccessibilityID.gameZenExit, in: app)
        // Zen shows the live game on your move beside Exit, in whichever
        // form the layout gives it.
        let zenControl = element(SurroundUITestContract.AccessibilityID.gameZenControl, in: app, matching: .button)
        XCTAssertTrue(waitUntilHittable(zenControl, timeout: 10), "Zen shows the live game on your move")
        activate(zenControl, at: CGVector(dx: 0.5, dy: 0.5))
        element(
            SurroundUITestContract.AccessibilityID.gameDetail(SurroundUITestContract.fixtureGameID),
            in: app
        )
        element(SurroundUITestContract.AccessibilityID.gameZenEnter, in: app)

        // Player info always shows the board, so reopen Chat to verify that
        // the previous game's hidden-board choice was also cleared.
        selectSegment(at: 2, in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker, app: app)
        dismissCompactChatInputAndWaitForLayout(in: app)
        element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        element(SurroundUITestContract.AccessibilityID.gameChatBoardHide, in: app, matching: .button)
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameChatBoardShow).firstMatch.exists)
        keepScreenshot("Zen control – restores the compact Chat board", in: app)
        #endif
    }

    func testQuickMatchRestorationKeepsSettingsEditable() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.quickMatch.rawValue,
            SurroundUITestContract.automatchRestorationLaunchArgument,
        ])

        let speedTabs = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTabs,
            in: app
        )
        XCTAssertTrue(
            speedTabs.isEnabled,
            "Restoration must not lock the match criteria."
        )
        let liveTab = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTab("live"),
            in: app,
            matching: .button
        )
        scrollIntoTappableArea(liveTab, in: app)
        activate(liveTab)
        XCTAssertTrue(liveTab.isSelected)

        // A live request could replace a search the restore has not reported
        // yet, so Find waits — and says why.
        let find = element(
            SurroundUITestContract.AccessibilityID.quickMatchFind,
            in: app,
            matching: .button
        )
        XCTAssertFalse(find.isEnabled)
        let reason = element(
            SurroundUITestContract.AccessibilityID.quickMatchConnectionReason,
            in: app
        )
        XCTAssertEqual(reason.label, "Restoring active searches from OGS…")

        // The editor itself stays live: toggling a board size must take effect.
        let thirteen = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(13),
            in: app
        )
        scrollIntoTappableArea(thirteen, in: app)
        XCTAssertTrue(thirteen.isEnabled)
        let wasSelected = thirteen.isSelected
        activate(thirteen)
        let flipped = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == %@", NSNumber(value: !wasSelected)),
            object: thirteen
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [flipped], timeout: 5),
            .completed,
            "A board size must respond while searches are being restored."
        )

        // Accepting someone else's live game is a submission too, so the
        // matching custom games stay blocked.
        let liveChallenge = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.quickMatchOpenChallenge(
                SurroundUITestContract.restorationLiveChallengeID
            ),
            in: app
        )
        XCTAssertFalse(
            liveChallenge.isEnabled,
            "A live restore must not allow accepting a matching live game."
        )
        keepScreenshot("Quick Match – editable while restoring", in: app)

        // Correspondence is unaffected by a live restore.
        let correspondenceTab = element(
            SurroundUITestContract.AccessibilityID.quickMatchSpeedTab("correspondence"),
            in: app,
            matching: .button
        )
        scrollIntoTappableArea(correspondenceTab, in: app)
        activate(correspondenceTab)
        XCTAssertTrue(waitUntilHittable(find, timeout: 5))
        XCTAssertTrue(find.isEnabled)
        XCTAssertFalse(
            app.descendants(matching: .any)
                .matching(identifier: SurroundUITestContract.AccessibilityID.quickMatchConnectionReason)
                .firstMatch.exists,
            "A correspondence request has nothing to wait for."
        )
        // The fixture's custom games are 19×19, which the saved draft leaves
        // unselected, so select it to bring the suggestions into view.
        let nineteen = element(
            SurroundUITestContract.AccessibilityID.quickMatchBoardSize(19),
            in: app
        )
        scrollIntoTappableArea(nineteen, in: app)
        XCTAssertFalse(nineteen.isSelected)
        activate(nineteen)
        let correspondenceChallenge = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.quickMatchOpenChallenge(91_001),
            in: app
        )
        XCTAssertTrue(
            correspondenceChallenge.isEnabled,
            "A live restore must not block accepting a correspondence game."
        )
    }

    func testWidgetDeepLinkRouting() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip(
            "Widget URL interaction is exercised on iPad; Catalyst scene reuse remains a manual multi-window check."
        )
        #else
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.widgetDeepLinkRoutingLaunchArgument,
        ])
        let firstGameID = SurroundUITestContract.fixtureGameID
        let secondGameID =
            SurroundUITestContract.widgetRoutingSecondGameID
        let missingGameID =
            SurroundUITestContract.widgetRoutingMissingGameID

        // Terminate the priming launch so the first URL exercises cold launch.
        app.terminate()
        app.open(URL(string: "surround://home/\(firstGameID)")!)
        element(
            SurroundUITestContract.AccessibilityID.gameDetail(firstGameID),
            in: app
        )

        // A newer tap atomically replaces an already open game.
        app.open(URL(string: "surround://home/\(secondGameID)")!)
        element(
            SurroundUITestContract.AccessibilityID.gameDetail(secondGameID),
            in: app
        )

        let playerProfileEntry = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", SurroundUITestContract.AccessibilityID.profileBannerAvatarPrefix
        )).firstMatch
        tap(playerProfileEntry, description: "Open player profile above the active game", in: app)
        let profile = element(SurroundUITestContract.AccessibilityID.screenPlayerProfile, in: app)

        // Repeating the same game route must also remove its profile descendants
        // even though the active-game presentation flag is already true.
        app.open(URL(string: "surround://home/\(secondGameID)")!)
        element(
            SurroundUITestContract.AccessibilityID.gameDetail(secondGameID),
            in: app
        )
        let profileWasPopped = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: profile
        )
        XCTAssertEqual(waitWithFinalCheck(for: [profileWasPopped], timeout: 10), .completed)

        // A game the app has no copy of has its page all the same, which
        // says that it could not be loaded, and Back leads to Home. Do not
        // assert the loading page: app.open may reconnect after the fetch,
        // which fails at once offline.
        app.open(URL(string: "surround://home")!)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)
        app.open(URL(string: "surround://home/\(missingGameID)")!)
        element(SurroundUITestContract.AccessibilityID.gamePageError, in: app)
        tapBackFromGame(to: "Active games", in: app)
        element(SurroundUITestContract.AccessibilityID.screenHome, in: app)

        // Tracked sheets must not block a subsequent game route.
        tap(
            SurroundUITestContract.AccessibilityID.homeNewGame,
            in: app,
            matching: .button
        )
        let newGame = element(
            SurroundUITestContract.AccessibilityID.screenNewGame,
            in: app
        )
        app.open(URL(string: "surround://home/\(firstGameID)")!)
        element(
            SurroundUITestContract.AccessibilityID.gameDetail(firstGameID),
            in: app
        )
        XCTAssertFalse(
            newGame.exists,
            "Opening a routed game must dismiss the tracked New Game sheet."
        )
        #endif
    }

    func testALinkReplacesTheGameOpenedFromHome() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it hands a link over through the iOS system; on the Mac, links are checked by hand.")
        #else
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.widgetDeepLinkRoutingLaunchArgument,
        ])
        let id = SurroundUITestContract.AccessibilityID.self
        let firstGameID = SurroundUITestContract.fixtureGameID
        let secondGameID = SurroundUITestContract.widgetRoutingSecondGameID
        func gameDetail(_ gameID: Int) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id.gameDetail(gameID)).firstMatch
        }

        // A row's game covers Home's list, which a game opened at launch doesn't.
        tap(id.homeGame(firstGameID), in: app)
        element(id.gameDetail(firstGameID), in: app)

        // The link reaches the running app, as a notification's or a widget's
        // does. XCUIApplication.open(_:) would launch the app again with it.
        XCUIDevice.shared.system.open(URL(string: "surround://home/\(secondGameID)")!)
        element(id.gameDetail(secondGameID), in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !gameDetail(firstGameID).exists },
                      "The link's game takes the place of the game that was showing.")
        keepScreenshot("The link's game in place of the row's", in: app)

        tapBackFromGame(to: "Active games", in: app)
        element(id.screenHome, in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !gameDetail(secondGameID).exists },
                      "Back closes the link's game.")
        XCTAssertFalse(pollUntil(timeout: 3) { gameDetail(firstGameID).exists || gameDetail(secondGameID).exists },
                       "No game opens again after Back.")
        #endif
    }

    /// A Home link can reuse Game Detail or open another window to keep
    /// the study. The confirmation belongs only to the original branch.
    func testALinkReplacingHomesGameClosesDeleteBranch() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This journey hands a link to the running app through iOS.")
        #else
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.widgetDeepLinkRoutingLaunchArgument,
            SurroundUITestContract.sceneActivationLaunchArgument,
        ])
        let id = SurroundUITestContract.AccessibilityID.self
        let source = try sessionToPreserve(in: app)
        openFixtureGameFromHome(in: app)
        setGameAnalyzing(true, in: app)
        let board = element(id.gameBoard, in: app)
        waitForBoardToSettle(board)
        // A19 is empty in the first game.
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.025)).tap()
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String)?.hasPrefix("variation:") == true })
        tap(id.gameAnalyzeActionsMenu, in: app)
        tapAnalyzeMenuItem(id.gameAnalyzeDeleteBranch, catalystTitle: "Delete branch", in: app)
        let confirmation = element(id.gameAnalyzeConfirmDelete, in: app, matching: .button)

        let linked = SurroundUITestContract.widgetRoutingSecondGameID
        XCUIDevice.shared.system.open(URL(string: "surround://home/\(linked)")!)
        try checkLinkedGame(linked, over: confirmation, preserving: source, in: app) { receiver in
            let elements = receiver.descendants(matching: .any)
            XCTAssertFalse(elements.matching(identifier: id.gameAnalyzeConfirmDelete).firstMatch.exists,
                           "The original confirmation must never cover the linked game.")
            if source != nil {
                // A separate window starts in Play. A replacement keeps Analyze.
                tap(gameAnalyzeControl(in: app, window: receiver), description: "Analyze the linked game", in: app)
            }
            let bar = elements.matching(identifier: id.gameAnalyzeControlBar).firstMatch
            XCTAssertTrue(bar.exists(within: 10))
            tap(elements.matching(identifier: id.gameAnalyzeActionsMenu).firstMatch,
                description: "Analysis actions in the linked game", in: app)
            let delete = analyzeMenuItem(id.gameAnalyzeDeleteBranch, catalystTitle: "Delete branch", in: app)
            XCTAssertFalse(delete.isEnabled, "The new game's current move cannot be deleted.")
            if source != nil {
                dismissAnalyzeActionsMenu(containing: delete, in: app, restoring: [id.gameAnalyzeControlBar])
            }
        }
        #endif
    }

    func testALinkReplacesTheGameOpenedFromPublicGames() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it hands a link over through the iOS system; on the Mac, links are checked by hand.")
        #else
        let app = launchApp()
        let id = SurroundUITestContract.AccessibilityID.self
        // A Public games link shows the user's own games too, so one of them
        // stands in for a second public game.
        let linkedGameID = SurroundUITestContract.fixtureGameID
        func gameDetail(_ gameID: Int) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id.gameDetail(gameID)).firstMatch
        }

        selectMainNavigation(id.navigationPublicGames, in: app)
        element(id.screenPublicGames, in: app)
        let prefix = String(id.publicGame(0).dropLast())   // publicGame(_:) ends with the game's id
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
        XCTAssertTrue(card.exists(within: 10), "Public games lists the fixture's public game.")
        let publicGameID = try XCTUnwrap(Int(card.identifier.dropFirst(prefix.count)))
        tap(card, description: "Open the public game", in: app)
        element(id.gameDetail(publicGameID), in: app)

        XCUIDevice.shared.system.open(URL(string: "surround://publicGames/\(linkedGameID)")!)
        element(id.gameDetail(linkedGameID), in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !gameDetail(publicGameID).exists },
                      "The link's game takes the place of the public game that was showing.")
        keepScreenshot("The link's game in place of the public game", in: app)

        tapBackFromGame(to: "Public live games", in: app)
        element(id.screenPublicGames, in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !gameDetail(linkedGameID).exists },
                      "Back closes the link's game.")
        XCTAssertFalse(pollUntil(timeout: 3) { gameDetail(publicGameID).exists || gameDetail(linkedGameID).exists },
                       "No game opens again after Back.")
        #endif
    }

    /// Taps the one visible Back of a game's page. iOS 18 titles Back with
    /// the page below instead of identifying it.
    private func tapBackFromGame(to previousTitle: String, in app: XCUIApplication) {
        let identifiedBacks = app.buttons.matching(identifier: "BackButton")
        let titledBacks = app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier != %@ AND (label == %@ OR label == %@)",
            SurroundUITestContract.AccessibilityID.gameActiveGamesButton, previousTitle, "Back"
        ))
        var back: XCUIElement?
        XCTAssertTrue(pollUntil(timeout: 10) {
            let identified = identifiedBacks.allElementsBoundByIndex.filter { $0.isHittable }
            let titled = titledBacks.allElementsBoundByIndex.filter { $0.isHittable }
            back = identified.count == 1 ? identified[0]
                : identified.isEmpty && titled.count == 1 ? titled[0] : nil
            return back != nil
        }, "The game has one visible Back.")
        guard let back else { return }
        tap(back, description: "Back to \(previousTitle)", in: app)
    }

    func testHomeHistoryRetryRecoversAndKeepsNavigationAvailable() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.homeHistoryFailsOnceLaunchArgument,
        ])

        let error = element(
            SurroundUITestContract.AccessibilityID.homeHistoryError,
            in: app
        )
        let retry = element(
            SurroundUITestContract.AccessibilityID.homeHistoryRetry,
            in: app,
            matching: .button
        )
        // XCTest can call an element hittable while its frame still overlaps
        // the tab bar. Move Retry only when it is obscured or in that zone.
        scrollIntoTappableArea(retry, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.homeHistoryRetry,
            in: app,
            matching: .button
        )
        element(
            SurroundUITestContract.AccessibilityID.homeHistoryGame(
                SurroundUITestContract.homeHistoryRetryFixtureGameID
            ),
            in: app
        )
        let errorDisappeared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: error
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [errorDisappeared], timeout: 10),
            .completed,
            "Expected the history error to disappear after Retry succeeds."
        )

        let viewAll = element(
            SurroundUITestContract.AccessibilityID.homeHistoryViewAll,
            in: app,
            matching: .button
        )
        scrollIntoTappableArea(viewAll, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.homeHistoryViewAll,
            in: app,
            matching: .button
        )
        element(SurroundUITestContract.AccessibilityID.screenGameHistory, in: app)
        element(
            SurroundUITestContract.AccessibilityID.gameHistoryEmpty,
            in: app
        )
    }

    func testZenModeRoundTrip() {
        let app = launchApp()

        tap(
            SurroundUITestContract.AccessibilityID.homeGame(SurroundUITestContract.fixtureGameID),
            in: app
        )
        let board = element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        let livePosition = board.value as? String
        setGameAnalyzing(true, in: app)
        tap(SurroundUITestContract.AccessibilityID.gameAnalyzePrevious,
            in: app, matching: .button)
        let analysisPosition = board.value as? String
        XCTAssertNotEqual(analysisPosition, livePosition)
        activateZenControl(
            SurroundUITestContract.AccessibilityID.gameZenEnter,
            in: app
        )
        element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        XCTAssertEqual(board.value as? String, livePosition,
                       "Zen should show the live game while retaining analysis work.")
        activateZenControl(
            SurroundUITestContract.AccessibilityID.gameZenExit,
            in: app
        )
        element(SurroundUITestContract.AccessibilityID.gameZenEnter, in: app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar).firstMatch.exists)
        XCTAssertEqual(board.value as? String, analysisPosition,
                       "Leaving Zen should restore the selected analysis position.")
    }

    func testPendingMoveAndPassConfirmationSurviveRotation() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("This journey verifies native iPhone and iPad rotation.")
        #else
        let app = launchApp(orientation: .portrait)
        let id = SurroundUITestContract.AccessibilityID.self
        tap(id.homeGame(SurroundUITestContract.fixtureGameID), in: app)
        let board = element(id.gameBoard, in: app)
        let livePosition = try XCTUnwrap(board.value as? String)
        let pass = app.buttons["Pass"].firstMatch
        XCTAssertTrue(pass.exists(within: 10))
        tap(pass, description: "Open the pass confirmation", in: app)
        let confirmation = app.alerts["Are you sure you want to pass?"].firstMatch
        XCTAssertTrue(confirmation.exists(within: 10))
        XCTAssertTrue(confirmation.buttons["Pass"].isEnabled)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(pollUntil(timeout: 10) { app.frame.width > app.frame.height },
                      "The app must actually adopt landscape before validating retention.")
        XCTAssertTrue(confirmation.exists(within: 10),
                      "Rotation must preserve the pending confirmation.")
        tap(confirmation.buttons["Dismiss"], description: "Keep playing without passing", in: app)
        XCTAssertEqual(board.value as? String, livePosition)
        XCTAssertTrue(pass.isEnabled)

        // A19 is empty in the bundled ongoing fixture. The board exposes its
        // full bounds, including half-cell margins around the 19 intersections.
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.025)).tap()
        let submit = app.buttons["Submit move"].firstMatch
        XCTAssertTrue(submit.exists(within: 10),
                      "A legal tentative move must reveal the Submit move action.")
        XCTAssertTrue(submit.isEnabled)
        XCTAssertEqual(board.value as? String, livePosition,
                       "The authoritative position must not change before submission.")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(pollUntil(timeout: 10) {
            app.frame.height > app.frame.width && submit.isHittable
        })
        XCTAssertTrue(submit.isEnabled,
                      "The tentative move must survive rotation without being sent.")
        XCTAssertEqual(board.value as? String, livePosition)
        keepScreenshot("Tentative move retained after rotation", in: app)
        #endif
    }

    func testKeyboardPreflightSupportsComposerInput() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip(
            "The composer-input preflight requires an iOS device."
        )
        #else
        let app = launchApp(
            additionalLaunchArguments: [
                SurroundUITestContract.compatibilityScreenshotLaunchArgument,
                SurroundUITestContract.compatibilitySceneLaunchArgument,
                SurroundUITestContract.CompatibilityScene.activeGameBoard
                    .rawValue,
                SurroundUITestContract.compactGameLayoutLaunchArgument,
            ],
            orientation: .portrait
        )

        selectSegment(
            at: 2,
            in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker,
            app: app
        )
        let input = element(
            SurroundUITestContract.AccessibilityID.gameChatInput,
            in: app,
            matching: .textField
        )
        // Opening chat never focuses the composer; the preflight focuses it
        // the way a person does, by tapping the field.
        XCTAssertFalse(
            waitForChatInputFocus(in: app, timeout: 2),
            "Opening chat must not focus the composer."
        )

        enterText(
            "Keyboard preflight",
            into: input,
            in: app,
            focusMode: .acquireWithRetry
        )

        dismissSoftwareKeyboardIfNeeded(in: app)
        #endif
    }

    func testCompactChatCanHideAndShowMainBoard() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip(
            "The compact Chat layout requires an iOS device."
        )
        #else
        let app = launchApp(
            additionalLaunchArguments: [
                SurroundUITestContract.compatibilityScreenshotLaunchArgument,
                SurroundUITestContract.compatibilitySceneLaunchArgument,
                SurroundUITestContract.CompatibilityScene.activeGameBoard
                    .rawValue,
                SurroundUITestContract.compactGameLayoutLaunchArgument,
                SurroundUITestContract
                    .attachedSoftwareKeyboardVisibleLaunchArgument,
            ],
            orientation: .portrait
        )

        element(SurroundUITestContract.AccessibilityID.gameZenEnter, in: app)
        selectSegment(
            at: 2,
            in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker,
            app: app
        )
        dismissCompactChatInputAndWaitForLayout(in: app)
        element(
            SurroundUITestContract.AccessibilityID.gameBoard,
            in: app
        )
        let hideBoard = element(
            SurroundUITestContract.AccessibilityID.gameChatBoardHide,
            in: app,
            matching: .button
        )
        XCTAssertEqual(hideBoard.label, "Hide main board")
        XCTAssertFalse(
            app.descendants(matching: .any)[
                SurroundUITestContract.AccessibilityID.gameZenEnter
            ].exists
        )

        hideBoard.tap()
        XCTAssertTrue(
            pollUntil(timeout: 10) { !gameBoardIsShown(in: app) },
            "Expected Hide main board to remove the compact Chat board."
        )
        element(
            SurroundUITestContract.AccessibilityID.gameActionsMenu,
            in: app,
            matching: .button
        )
        let showBoard = element(
            SurroundUITestContract.AccessibilityID.gameChatBoardShow,
            in: app,
            matching: .button
        )
        XCTAssertEqual(showBoard.label, "Show main board")

        showBoard.tap()
        XCTAssertTrue(pollUntil(timeout: 10) { gameBoardIsShown(in: app) },
                      "Expected Show main board to restore the board.")
        XCTAssertEqual(
            element(
                SurroundUITestContract.AccessibilityID.gameChatBoardHide,
                in: app,
                matching: .button
            ).label,
            "Hide main board"
        )

        selectSegment(
            at: 1,
            in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker,
            app: app
        )
        element(SurroundUITestContract.AccessibilityID.gameZenEnter, in: app)
        XCTAssertFalse(
            app.descendants(matching: .any)[
                SurroundUITestContract.AccessibilityID.gameChatBoardHide
            ].exists
        )
        XCTAssertFalse(
            app.descendants(matching: .any)[
                SurroundUITestContract.AccessibilityID.gameChatBoardShow
            ].exists
        )
        #endif
    }

    /// Small layouts keep Zen beside Options in Analyze, as wide ones do.
    func testCompactAnalyzeEntersZenAndRestoresTheAnalysis() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The compact Analyze layout requires an iOS device.")
        #else
        let app = launchApp(
            additionalLaunchArguments: [
                SurroundUITestContract.compatibilityScreenshotLaunchArgument,
                SurroundUITestContract.compatibilitySceneLaunchArgument,
                SurroundUITestContract.CompatibilityScene.activeGameBoard
                    .rawValue,
                SurroundUITestContract.compactGameLayoutLaunchArgument,
            ],
            orientation: .portrait
        )
        let board = element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        let livePosition = board.value as? String
        setGameAnalyzing(true, in: app)
        tap(SurroundUITestContract.AccessibilityID.gameAnalyzePrevious,
            in: app, matching: .button)
        let analysisPosition = board.value as? String
        XCTAssertNotEqual(analysisPosition, livePosition)

        let zen = element(SurroundUITestContract.AccessibilityID.gameZenEnter, in: app, matching: .button)
        let options = element(SurroundUITestContract.AccessibilityID.gameOptions, in: app, matching: .button)
        XCTAssertTrue(waitUntilHittable(zen, timeout: 10), "Analyze keeps Zen in the toolbar")
        XCTAssertTrue(waitUntilHittable(options, timeout: 10), "Analyze keeps Options in the toolbar")
        keepScreenshot("Compact Analyze keeps Zen", in: app)
        activateZenControl(SurroundUITestContract.AccessibilityID.gameZenEnter, in: app)
        element(SurroundUITestContract.AccessibilityID.gameZenExit, in: app)
        XCTAssertEqual(board.value as? String, livePosition, "Zen shows the live game.")
        activateZenControl(SurroundUITestContract.AccessibilityID.gameZenExit, in: app)
        element(SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar, in: app)
        XCTAssertEqual(board.value as? String, analysisPosition, "Leaving Zen restores the analysis.")
        #endif
    }

    func testCompactVariationSharingHidesMainBoardAndShowsComposerPreview()
        throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip(
            "The compact Variation sharing layout requires an iOS device."
        )
        #else
        let app = launchApp(
            additionalLaunchArguments: [
                SurroundUITestContract.compatibilityScreenshotLaunchArgument,
                SurroundUITestContract.compatibilitySceneLaunchArgument,
                SurroundUITestContract.CompatibilityScene.gameAnalysis
                    .rawValue,
                SurroundUITestContract.compactGameLayoutLaunchArgument,
            ],
            orientation: .portrait
        )
        element(
            SurroundUITestContract.AccessibilityID.gameBoard,
            in: app
        )

        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
            in: app
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeNextBranch,
            in: app,
            matching: .button
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        let shareVariation = analyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
            catalystTitle: "Share variation in chat",
            in: app
        )
        let shareableVariationSelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"),
            object: shareVariation
        )
        XCTAssertEqual(
            waitWithFinalCheck(
                for: [shareableVariationSelected],
                timeout: 10
            ),
            .completed,
            "Expected branch navigation to select a shareable variation."
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
            catalystTitle: "Share variation in chat",
            in: app
        )

        let sharingTitle = element(
            SurroundUITestContract.AccessibilityID.gameVariationShareStatus,
            in: app
        )
        XCTAssertEqual(sharingTitle.label, "Sharing variation")
        let preview = element(
            SurroundUITestContract.AccessibilityID.gameVariationSharePreview,
            in: app
        )
        XCTAssertEqual(preview.frame.width, 120, accuracy: 4)
        XCTAssertEqual(preview.frame.height, 120, accuracy: 4)
        XCTAssertEqual(
            element(
                SurroundUITestContract.AccessibilityID.gameChatInput,
                in: app,
                matching: .textField
            ).label,
            "Variation name..."
        )
        let cancel = element(
            SurroundUITestContract.AccessibilityID.gameVariationShareCancel,
            in: app,
            matching: .button
        )
        XCTAssertEqual(cancel.label, "Cancel")
        XCTAssertLessThanOrEqual(
            sharingTitle.frame.maxY,
            cancel.frame.minY,
            "Expected the sharing title to appear above Cancel."
        )
        XCTAssertEqual(
            app.buttons.matching(
                identifier: SurroundUITestContract.AccessibilityID
                    .gameVariationShareCancel
            ).count,
            1,
            "Variation sharing should expose only the composer Cancel button."
        )
        dismissSoftwareKeyboardIfNeeded(in: app)

        XCTAssertTrue(
            pollUntil(timeout: 10) { !gameBoardIsShown(in: app) },
            "Expected compact Variation sharing to hide the main board."
        )
        let showBoard = element(
            SurroundUITestContract.AccessibilityID.gameChatBoardShow,
            in: app,
            matching: .button
        )
        XCTAssertEqual(showBoard.label, "Show main board")

        showBoard.tap()
        XCTAssertTrue(pollUntil(timeout: 10) { gameBoardIsShown(in: app) },
                      "Expected Show main board to restore the board.")
        XCTAssertEqual(
            element(
                SurroundUITestContract.AccessibilityID
                    .gameVariationSharePreview,
                in: app
            ).frame.width,
            120,
            accuracy: 4
        )
        let hideBoard = element(
            SurroundUITestContract.AccessibilityID.gameChatBoardHide,
            in: app,
            matching: .button
        )
        XCTAssertEqual(hideBoard.label, "Hide main board")

        hideBoard.tap()
        XCTAssertTrue(
            pollUntil(timeout: 10) { !gameBoardIsShown(in: app) },
            "Expected the toolbar to hide the main board again."
        )
        element(
            SurroundUITestContract.AccessibilityID.gameChatBoardShow,
            in: app,
            matching: .button
        ).tap()
        element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        cancel.tap()

        element(
            SurroundUITestContract.AccessibilityID.gameChatLog,
            in: app
        )
        XCTAssertEqual(
            element(
                SurroundUITestContract.AccessibilityID.gameChatInput,
                in: app
            ).label,
            "Say hi!"
        )
        element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        element(
            SurroundUITestContract.AccessibilityID.gameChatBoardHide,
            in: app,
            matching: .button
        )
        XCTAssertFalse(
            app.descendants(matching: .any)[
                SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar
            ].exists,
            "Expected Cancel to keep the compact detail in Chat."
        )
        XCTAssertFalse(
            app.descendants(matching: .any)[
                SurroundUITestContract.AccessibilityID
                    .gameVariationSharePreview
            ].exists
        )
        XCTAssertFalse(
            app.descendants(matching: .any)[
                SurroundUITestContract.AccessibilityID
                    .gameVariationShareStatus
            ].exists
        )
        XCTAssertFalse(
            app.buttons[
                SurroundUITestContract.AccessibilityID
                    .gameVariationShareCancel
            ].exists
        )

        dismissSoftwareKeyboardIfNeeded(in: app)
        element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        element(
            SurroundUITestContract.AccessibilityID.gameChatBoardHide,
            in: app,
            matching: .button
        )

        selectSegment(
            at: 0,
            in: SurroundUITestContract.AccessibilityID.gameDisplayModePicker,
            app: app
        )
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
            in: app
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeBackToFork,
            in: app,
            matching: .button
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeNext,
            in: app,
            matching: .button
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeNextBranch,
            in: app,
            matching: .button
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        XCTAssertTrue(
            analyzeMenuItem(
                SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
                catalystTitle: "Share variation in chat",
                in: app
            ).isEnabled,
            "Expected branch navigation to select a shareable variation."
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
            catalystTitle: "Share variation in chat",
            in: app
        )
        let secondPreview = element(
            SurroundUITestContract.AccessibilityID.gameVariationSharePreview,
            in: app
        )
        element(
            SurroundUITestContract.AccessibilityID.gameChatSend,
            in: app,
            matching: .button
        ).tap()
        let secondPreviewGone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: secondPreview
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [secondPreviewGone], timeout: 10),
            .completed,
            "Expected Send to dismiss the compact sharing preview."
        )
        XCTAssertTrue(
            pollUntil(timeout: 10) { !gameBoardIsShown(in: app) },
            "Expected Send to preserve the hidden main-board state."
        )
        element(
            SurroundUITestContract.AccessibilityID.gameChatBoardShow,
            in: app,
            matching: .button
        )
        #endif
    }

    func testChatLineSelectionTogglesAndBackgroundDeselects() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameChat.rawValue,
        ])
        let firstLineID = SurroundUITestContract.AccessibilityID.gameChatLine(
            "app-store-chat-1"
        )
        let secondLineID = SurroundUITestContract.AccessibilityID.gameChatLine(
            "app-store-chat-2"
        )

        tapChatItem(firstLineID, in: app, matching: .button)
        assertSelected(firstLineID, in: app)
        tapChatItem(firstLineID, in: app, matching: .button)
        assertNotSelected(firstLineID, in: app)

        tapChatItem(firstLineID, in: app, matching: .button)
        tapChatItem(secondLineID, in: app, matching: .button)
        assertNotSelected(firstLineID, in: app)
        assertSelected(secondLineID, in: app)

        let chatLog = element(
            SurroundUITestContract.AccessibilityID.gameChatLog,
            in: app,
            matching: .scrollView
        )
        let secondLine = revealChatItem(
            secondLineID,
            in: app,
            matching: .button
        )
        let background = chatLog
            .coordinate(withNormalizedOffset: .zero)
            .withOffset(
                CGVector(
                    dx: 4,
                    dy: secondLine.frame.midY - chatLog.frame.minY
                )
            )
        #if targetEnvironment(macCatalyst)
        background.click()
        #else
        background.tap()
        #endif
        assertNotSelected(secondLineID, in: app)

        let moveID = SurroundUITestContract.AccessibilityID.gameChatMove(0)
        tapChatItem(moveID, in: app, matching: .button)
        assertSelected(moveID, in: app)
        tapChatItem(firstLineID, in: app, matching: .button)
        assertNotSelected(moveID, in: app)
        assertSelected(firstLineID, in: app)

        #if targetEnvironment(macCatalyst)
        let usesRegularGameLayout = true
        #else
        let usesRegularGameLayout = UIDevice.current.userInterfaceIdiom == .pad
        #endif
        if usesRegularGameLayout {
            tapChatItem(moveID, in: app, matching: .button)
            assertSelected(moveID, in: app)
            setGameAnalyzing(true, in: app)
            let analyzeControlBar = element(
                SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
                in: app
            )
            #if targetEnvironment(macCatalyst)
            XCTAssertTrue(chatLog.exists, "Opening Analysis keeps Chat visible.")
            assertNotSelected(moveID, in: app)
            let board = element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
            let analyzedPosition = board.value as? String
            XCTAssertNotNil(analyzedPosition)
            keepWindowScreenshots("Game – Analysis with a conversation", in: app)
            tapChatItem(moveID, in: app, matching: .button)
            assertSelected(moveID, in: app)
            XCTAssertNotEqual(board.value as? String, analyzedPosition)
            XCTAssertTrue(analyzeControlBar.exists, "A preview keeps Analysis open.")
            keepWindowScreenshots("Game – Preview a move from Chat", in: app)
            click(element("game.chat.preview.return", in: app), name: "Return to Analysis")
            assertNotSelected(moveID, in: app)
            XCTAssertEqual(board.value as? String, analyzedPosition, "Dismissing the preview restores Analysis.")
            #else
            XCTAssertFalse(app.scrollViews[SurroundUITestContract.AccessibilityID.gameChatLog].exists,
                           "Analyze replaces the selected Chat preview")

            tapChatItem(moveID, in: app, matching: .button)
            assertSelected(moveID, in: app)
            let exitedAnalyze = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"),
                object: analyzeControlBar
            )
            XCTAssertEqual(
                waitWithFinalCheck(for: [exitedAnalyze], timeout: 10),
                .completed,
                "Selecting a chat preview should exit Analyze mode"
            )
            #endif
        }
    }

    func testStructuredChatFormatsRenderAcrossMoveLessLines() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameChat.rawValue,
            SurroundUITestContract.structuredChatFormatsLaunchArgument,
        ])
        dismissSoftwareKeyboardIfNeeded(in: app)
        #if !targetEnvironment(macCatalyst)
        if UIDevice.current.userInterfaceIdiom == .phone {
            // Give older lazy rows room to appear while inspecting message
            // formats; keyboard and compact-board behavior have separate tests.
            tap(SurroundUITestContract.AccessibilityID.gameChatBoardHide, in: app)
        }
        #endif

        @discardableResult
        func assertChatLine(
            _ fixtureID: String,
            contains expectedText: String? = nil,
            file: StaticString = #filePath,
            line: UInt = #line
        ) -> XCUIElement {
            let accessibilityID = SurroundUITestContract.AccessibilityID
                .gameChatLine(fixtureID)
            let chatLine = revealChatItem(
                accessibilityID,
                in: app,
                file: file,
                line: line
            )
            if let expectedText {
                XCTAssertTrue(
                    chatLine.label.contains(expectedText),
                    "Expected \(accessibilityID) to render "
                        + "\(expectedText), got \(chatLine.label)",
                    file: file,
                    line: line
                )
            }
            return chatLine
        }

        // The fixture opens at the bottom. Walk upward so lazy chat rows are
        // materialized deterministically on both iOS and Mac Catalyst.
        let analysisLine = assertChatLine(
            SurroundUITestContract.structuredChatAnalysisLineID,
            contains: "Variation: "
                + SurroundUITestContract.structuredChatAnalysisText
        )
        XCTAssertTrue(analysisLine.label.contains("CopperKoi"))
        XCTAssertEqual(analysisLine.elementType, .button,
                       "A variation must remain selectable independently of its sender's profile.")
        assertChatLine(
            SurroundUITestContract.structuredChatThirdPersonLineID,
            contains: SurroundUITestContract.structuredChatThirdPersonText
        )
        let hiddenLine = assertChatLine(
            SurroundUITestContract.structuredChatHiddenLineID,
            contains: SurroundUITestContract.structuredChatHiddenText
        )
        XCTAssertTrue(hiddenLine.label.contains("JuniperStone"))
        XCTAssertTrue(hiddenLine.label.contains("Moderator-only"))
        XCTAssertEqual(hiddenLine.elementType, .button)
        XCTAssertTrue(
            String(describing: hiddenLine.value)
                .contains("Visible only to moderators"),
            "Expected the hidden chat row to describe its moderator-only visibility; got \(String(describing: hiddenLine.value))."
        )
        let reviewRowID = SurroundUITestContract.AccessibilityID.gameChatLine(
            SurroundUITestContract.structuredChatReviewLineID
        )
        assertChatLine(SurroundUITestContract.structuredChatReviewLineID)
        let reviewLabel =
            "Review: #\(SurroundUITestContract.structuredChatReviewID)"
        let reviewLink = app.links[reviewRowID].firstMatch
        XCTAssertTrue(
            reviewLink.exists(within: 10),
            "Expected the structured review row to expose its review link."
        )
        XCTAssertTrue(
            reviewLink.label.contains(reviewLabel),
            "Expected the structured review link to render \(reviewLabel), "
                + "got \(reviewLink.label)."
        )
        XCTAssertTrue(reviewLink.label.contains("JuniperStone"),
                      "The review link must announce who shared it as well as the review ID.")
        assertChatLine(
            SurroundUITestContract.structuredChatTranslatedLineID,
            contains: SurroundUITestContract.structuredChatTranslatedText
        )

        let repeatedMoveID = SurroundUITestContract.AccessibilityID
            .gameChatMove(91)
        revealChatItem(
            repeatedMoveID,
            in: app,
            matching: .button
        )
        XCTAssertEqual(
            app.buttons.matching(identifier: repeatedMoveID).count,
            1,
            "Move-less chat lines must not create a duplicate move-91 divider."
        )
    }

    /// One sharing draft, taken through everything that must leave it alone
    /// and then replaced. Each part was a journey of its own until November
    /// 2026, launching the app and sharing the variation again. Replacing
    /// comes last because it ends the draft.
    /// `testAnalyzeShareComposerAutomaticallyFocusesAndAcceptsName` stays a
    /// journey of its own: without its declaration the runner's scan would
    /// move the themed board-depth journey into main's third part, beside
    /// the own-game navigation journey.
    func testVariationSharingDraftSurvivesNavigationUntilReplaced() {
        let draft = beginVariationSharingDraft(named: "Persistent variation")
        XCTContext.runActivity(named: "Chat selection keeps the sharing draft") { _ in
            assertVariationSharingDraftSurvivesChatSelection(draft)
        }
        XCTContext.runActivity(named: "Analyze navigation keeps the sharing draft") { _ in
            assertVariationSharingDraftSurvivesAnalyzeNavigation(draft)
        }
        XCTContext.runActivity(named: "A Zen round trip keeps the sharing draft") { _ in
            assertVariationSharingDraftSurvivesZenModeRoundTrip(draft)
        }
        XCTContext.runActivity(named: "Sharing another variation replaces the draft") { _ in
            assertSharingAnotherVariationReplaces(draft)
        }
    }

    private func assertVariationSharingDraftSurvivesChatSelection(
        _ draft: VariationSharingDraft
    ) {
        let app = draft.app
        let lineID = SurroundUITestContract.AccessibilityID.gameChatLine(
            "app-store-chat-1"
        )
        tapChatItem(lineID, in: app, matching: .button)
        assertSelected(lineID, in: app)
        let plainChatLineBoardValue = draft.mainBoard.value as? String
        XCTAssertNotNil(plainChatLineBoardValue)
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(plainChatLineBoardValue, draft.sharedSourceBoardValue,
                       "A plain chat line has no position to override Analysis.")
        #else
        XCTAssertEqual(
            plainChatLineBoardValue,
            "position:101:cq",
            "Expected a plain chat line to render the current-game fallback board."
        )
        #endif
        assertVariationSharingDraftIsIntact(draft)

        tapChatItem(lineID, in: app, matching: .button)
        assertNotSelected(lineID, in: app)
        XCTAssertEqual(
            draft.mainBoard.value as? String,
            plainChatLineBoardValue,
            "Deselecting a plain line must leave the board unchanged."
        )
        assertVariationSharingDraftIsIntact(draft)

        let moveID = SurroundUITestContract.AccessibilityID.gameChatMove(0)
        tapChatItem(moveID, in: app, matching: .button)
        assertSelected(moveID, in: app)
        XCTAssertNotEqual(
            draft.mainBoard.value as? String,
            draft.sharedSourceBoardValue,
            "Expected a chat move selection to control the main board independently of the frozen composer preview."
        )
        assertVariationSharingDraftIsIntact(draft)

        tapChatItem(moveID, in: app, matching: .button)
        assertNotSelected(moveID, in: app)
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(draft.mainBoard.value as? String, draft.sharedSourceBoardValue,
                       "Dismissing the chat preview must restore the Analysis position.")
        #endif
        assertVariationSharingDraftIsIntact(draft)
    }

    private func assertVariationSharingDraftSurvivesAnalyzeNavigation(
        _ draft: VariationSharingDraft
    ) {
        let app = draft.app

        #if targetEnvironment(macCatalyst)
        element(SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar, in: app)
        assertVariationSharingDraftIsIntact(draft)
        #else
        // Returning to Analyze hides the composer on iPhone and iPad.
        setGameAnalyzing(true, in: app)
        XCTAssertFalse(
            app.textFields[SurroundUITestContract.AccessibilityID.gameChatInput].exists,
            "Expected Analyze to replace the sharing composer."
        )
        #endif
        // tapAnalysisPosition verifies the exact Button's stable selection.
        tapAnalysisPosition(draft.selectedAnalysisPosition, in: app)
        let selectedAnalyzeBoardValue = draft.mainBoard.value as? String
        XCTAssertNotNil(selectedAnalyzeBoardValue)
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzePrevious,
            in: app,
            matching: .button
        )
        assertSelected(draft.parentAnalysisPosition, in: app)
        XCTAssertNotEqual(
            draft.mainBoard.value as? String,
            selectedAnalyzeBoardValue,
            "Expected Analyze navigation to update the main board independently of the frozen composer preview."
        )

        // tapAnalysisPosition verifies the exact Button's stable selection.
        tapAnalysisPosition(draft.selectedAnalysisPosition, in: app)
        openGameChat(in: app)
        assertVariationSharingDraftIsIntact(draft)
    }

    private func assertVariationSharingDraftSurvivesZenModeRoundTrip(
        _ draft: VariationSharingDraft
    ) {
        let app = draft.app

        assertVariationSharingDraftIsIntact(draft)
        #if !targetEnvironment(macCatalyst)
        // In compact Chat, Show/Hide main board takes the place of Zen.
        // Leave the draft intact while entering Zen from the live board.
        let compactChat = app.buttons[SurroundUITestContract.AccessibilityID.gameChatBoardHide].exists
            || app.buttons[SurroundUITestContract.AccessibilityID.gameChatBoardShow].exists
        if compactChat { setGameChatVisible(false, in: app) }
        #endif
        activateZenControl(
            SurroundUITestContract.AccessibilityID.gameZenEnter,
            in: app
        )
        element(SurroundUITestContract.AccessibilityID.gameZenExit, in: app)
        activateZenControl(
            SurroundUITestContract.AccessibilityID.gameZenExit,
            in: app
        )
        #if !targetEnvironment(macCatalyst)
        if compactChat { openGameChat(in: app) }
        _ = focusSharedVariationInput(in: app)
        let restoredPreview = draft.sharingPreview.frame
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Post-Zen focused variation composer layout"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        let screenshot = XCTAttachment(
            screenshot: XCUIScreen.main.screenshot(), quality: .original
        )
        screenshot.name = "Post-Zen focused variation composer layout"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertFalse(
            app.buttons.matching(
                identifier: SurroundUITestContract.AccessibilityID.gameZenExit
            ).firstMatch.exists,
            "Expected the normal composer layout to replace Zen mode."
        )
        XCTAssertEqual(draft.sharingTitle.label, "Sharing variation")
        XCTAssertEqual(restoredPreview.width, 120, accuracy: 4)
        XCTAssertEqual(restoredPreview.height, 120, accuracy: 4)
        // Focusing the restored composer covers the compact bottom bar.
        // Expose Analysis again only after checking the focused preview.
        if compactChat { dismissSoftwareKeyboardIfNeeded(in: app) }
        #else
        element(
            SurroundUITestContract.AccessibilityID.gameZenEnter,
            in: app,
            matching: .button
        )
        #endif
        element(
            SurroundUITestContract.AccessibilityID.gameVariationSharePreview,
            in: app
        )
        assertVariationSharingDraftIsIntact(draft)
    }

    private func assertSharingAnotherVariationReplaces(
        _ draft: VariationSharingDraft
    ) {
        let app = draft.app

        // Return to Analyze if sharing replaced it with Chat.
        setGameAnalyzing(true, in: app)
        // The Analyze part left the shared branch selected, and Zen keeps it.
        assertSelected(draft.selectedAnalysisPosition, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzePrevious,
            in: app,
            matching: .button
        )
        assertSelected(draft.parentAnalysisPosition, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
            catalystTitle: "Share variation in chat",
            in: app
        )
        let replacementNameInput = focusSharedVariationInput(in: app)

        let replacementPreview = element(
            SurroundUITestContract.AccessibilityID.gameVariationSharePreview,
            in: app
        )
        XCTAssertNotEqual(
            replacementPreview.value as? String,
            draft.frozenPreviewValue,
            "Sharing another branch should replace the frozen composer preview."
        )
        enterText(
            "Replacement variation",
            into: replacementNameInput,
            in: app,
            focusMode: .requireExistingFocus
        )
    }

    func testChatTextUsesSystemSelectionMenu() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip(
            "Touch-and-hold text selection requires an iOS device."
        )
        #else
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameChat.rawValue,
        ])
        let firstLineID = SurroundUITestContract.AccessibilityID.gameChatLine(
            "app-store-chat-1"
        )
        let selectionPoint = CGVector(dx: 0.5, dy: 0.75)
        let firstLine = revealChatItem(
            firstLineID,
            in: app,
            matching: .button,
            interactionPoint: selectionPoint
        )

        firstLine
            .coordinate(withNormalizedOffset: selectionPoint)
            .press(forDuration: 1)

        let copyCommand = app
            .descendants(matching: .any)
            .matching(
                NSPredicate(
                    format: "identifier == %@ OR label == %@",
                    "Copy",
                    "Copy"
                )
            )
            .firstMatch
        XCTAssertTrue(
            copyCommand.exists(within: 10),
            "Expected the system text-selection menu to include Copy"
        )
        assertNotSelected(firstLineID, in: app)
        #endif
    }

    private var homeConditionalLaunchArguments: [String] {
        [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ]
    }

    func testHomeBoardsStayAlignedWithConditionalMoveButtons() throws {
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom == .phone,
            "Full Home game cards require the regular-width iPad or Mac layout."
        )
        var arguments = homeConditionalLaunchArguments + [SurroundUITestContract.homeBoardAlignmentLaunchArgument]
        #if targetEnvironment(macCatalyst)
        // Request room for both rows. macOS can limit the height to the visible desktop.
        arguments += [SurroundUITestContract.catalystWindowSizeLaunchArgument, "1440x840"]
        #endif
        let app = launchApp(additionalLaunchArguments: arguments, orientation: .landscapeRight)

        let topPlanGameID = SurroundUITestContract.screenshotPrimaryGameID
        let bottomPlanGameID =
            SurroundUITestContract.homeHistoryRetryFixtureGameID
        let noPlanGameID =
            SurroundUITestContract.conditionalMovesFixtureGameID
        let topBoardID = SurroundUITestContract.AccessibilityID.homeGame(topPlanGameID)
        #if targetEnvironment(macCatalyst)
        // Wait for sizing to finish before checking the actual board and button frames.
        element(SurroundUITestContract.AccessibilityID.catalystWindowGeometry, in: app)
        let topBoard = element(topBoardID, in: app, matching: .button)
        #else
        let topBoard = elementAfterScrolling(topBoardID, in: app, matching: .button)
        scrollIntoTappableArea(topBoard, in: app)
        #endif
        let bottomBoard = element(
            SurroundUITestContract.AccessibilityID.homeGame(bottomPlanGameID),
            in: app,
            matching: .button
        )
        let noPlanBoard = element(
            SurroundUITestContract.AccessibilityID.homeGame(noPlanGameID),
            in: app,
            matching: .button
        )
        let topPlanButton = element(
            SurroundUITestContract.AccessibilityID
                .homeConditionalButton(topPlanGameID),
            in: app,
            matching: .button
        )
        let bottomPlanButton = element(
            SurroundUITestContract.AccessibilityID
                .homeConditionalButton(bottomPlanGameID),
            in: app,
            matching: .button
        )

        let topBoardFrame = topBoard.frame
        let bottomBoardFrame = bottomBoard.frame
        let noPlanBoardFrame = noPlanBoard.frame
        #if targetEnvironment(macCatalyst)
        // This fixture fits in the Mac window. XCTest can report visible
        // boards as unhittable and cannot swipe the whole application.
        let windowFrame = mainWindow(app).frame
        for frame in [topBoardFrame, bottomBoardFrame, noPlanBoardFrame, topPlanButton.frame, bottomPlanButton.frame] {
            XCTAssertTrue(windowFrame.contains(frame), "Expected \(frame) inside the Home window \(windowFrame).")
        }
        #endif
        XCTAssertLessThan(
            topBoardFrame.maxX,
            bottomBoardFrame.minX,
            "The two planned games must occupy neighboring grid columns."
        )
        #if targetEnvironment(macCatalyst)
        XCTAssertGreaterThanOrEqual(topBoardFrame.width, 266, "Large boards keep detailed stones.")
        #else
        XCTAssertGreaterThan(
            topBoardFrame.width,
            250,
            "The alignment regression must exercise full-size game cards."
        )
        #endif
        XCTAssertEqual(topBoardFrame.minY, bottomBoardFrame.minY, accuracy: 1)
        XCTAssertEqual(topBoardFrame.maxY, bottomBoardFrame.maxY, accuracy: 1)
        XCTAssertEqual(
            topBoardFrame.width,
            bottomBoardFrame.width,
            accuracy: 1
        )
        XCTAssertEqual(
            topBoardFrame.height,
            bottomBoardFrame.height,
            accuracy: 1
        )
        XCTAssertEqual(
            topBoardFrame.width,
            noPlanBoardFrame.width,
            accuracy: 1
        )
        XCTAssertEqual(
            topBoardFrame.height,
            noPlanBoardFrame.height,
            accuracy: 1
        )
        // Wide layouts have a third column; narrower iPads wrap the third game.
        if noPlanBoardFrame.minX > bottomBoardFrame.maxX {
            XCTAssertEqual(
                topBoardFrame.minY,
                noPlanBoardFrame.minY,
                accuracy: 1
            )
            XCTAssertEqual(
                topBoardFrame.maxY,
                noPlanBoardFrame.maxY,
                accuracy: 1
            )
        } else {
            XCTAssertEqual(
                topBoardFrame.minX,
                noPlanBoardFrame.minX,
                accuracy: 1,
                "The no-plan game must wrap to the first grid column."
            )
            XCTAssertGreaterThan(
                noPlanBoardFrame.minY,
                topBoardFrame.maxY,
                "The no-plan game must wrap below the planned games."
            )
        }
        // Planned moves sit below the board whichever color the user plays.
        XCTAssertGreaterThan(
            topPlanButton.frame.midY,
            topBoardFrame.maxY,
            "The Black user's conditional-plan button must sit below the board."
        )
        XCTAssertGreaterThan(
            bottomPlanButton.frame.midY,
            bottomBoardFrame.maxY,
            "The White user's conditional-plan button must sit below the board."
        )
        XCTAssertEqual(
            topPlanButton.frame.midY,
            bottomPlanButton.frame.midY,
            accuracy: 1,
            "Neighboring tiles keep their plan buttons level."
        )
        #if targetEnvironment(macCatalyst)
        keepWindowScreenshots("Home – planned moves at 1440 × 840", in: app)
        #else
        keepScreenshot("home-board-alignment-ipad", in: app)
        #endif

        XCTAssertFalse(
            app.descendants(matching: .button)
                .matching(
                    identifier: SurroundUITestContract.AccessibilityID
                        .homeConditionalButton(noPlanGameID)
                )
                .firstMatch.exists,
            "The third fixture must exercise a game without a saved plan."
        )
    }

    /// New game's menu opens saved setups. Each one starts a challenge with
    /// the same actions as its card, and the last item opens the editor.
    func testPreferredSettingsMenuStartsFromSavedSetups() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ])
        func menuItem(_ identifier: String, label: String) -> XCUIElement {
            #if targetEnvironment(macCatalyst)
            return macPreferredSettingMenuItem(identifier, title: label, in: app)
            #else
            return app.buttons.matching(NSPredicate(
                format: "identifier == %@ OR label BEGINSWITH %@", identifier, label
            )).firstMatch
            #endif
        }

        tap(SurroundUITestContract.AccessibilityID.homePreferredSettings, in: app)
        let setup = menuItem(SurroundUITestContract.AccessibilityID.homePreferredSetting(0), label: "9×9")
        XCTAssertTrue(setup.exists(within: 10), "The menu lists the saved setups.")
        #if targetEnvironment(macCatalyst)
        setup.hover()
        XCTAssertTrue(app.menuItems["Create open challenge"].firstMatch.exists(within: 10))
        let chooseOpponent = app.menuItems["Select your opponent…"].firstMatch
        XCTAssertTrue(chooseOpponent.exists(within: 10))
        chooseOpponent.click()
        #else
        tap(setup, description: "Open the first saved setup", in: app)
        XCTAssertTrue(app.buttons["Create open challenge"].firstMatch.exists(within: 10))
        let chooseOpponent = app.buttons["Select your opponent…"].firstMatch
        XCTAssertTrue(chooseOpponent.exists(within: 10))
        tap(chooseOpponent, description: "Choose an opponent for the saved setup", in: app)
        #endif
        let picker = element(SurroundUITestContract.AccessibilityID.screenOpponentPicker, in: app)
        #if targetEnvironment(macCatalyst)
        keepWindowScreenshots("Home – preferred settings opponent picker", in: app)
        goBack(in: app)
        #else
        keepScreenshot("home-preferred-settings-picker", in: app)
        let pickerNavigationBar = app.navigationBars["Select your opponent"].firstMatch
        XCTAssertTrue(pickerNavigationBar.exists(within: 10))
        // iOS 18 labels Back with the previous page's title. Scope the
        // action to this picker so the iPad sidebar button cannot match.
        let back = pickerNavigationBar.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@ OR label == %@",
            "BackButton", "Active games", "Back"
        )).firstMatch
        tap(back, description: "Return to Home without choosing", in: app)
        #endif
        let pickerDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: picker
        )
        XCTAssertEqual(waitWithFinalCheck(for: [pickerDismissed], timeout: 10), .completed,
                       "Back must leave the opponent picker without selecting a player.")
        #if targetEnvironment(macCatalyst)
        _ = macHomeControl("New Game", identifier: SurroundUITestContract.AccessibilityID.homeNewGame, in: app)
        #else
        element(SurroundUITestContract.AccessibilityID.homeNewGame, in: app, matching: .button)
        #endif

        tap(SurroundUITestContract.AccessibilityID.homePreferredSettings, in: app)
        let edit = menuItem(SurroundUITestContract.AccessibilityID.homePreferredSettingsEdit,
                            label: "Edit Preferred Settings")
        XCTAssertTrue(edit.exists(within: 10))
        #if targetEnvironment(macCatalyst)
        edit.click()
        #else
        tap(edit, description: "Open the Preferred Settings editor", in: app)
        #endif
        element(SurroundUITestContract.AccessibilityID.screenPreferredSettings, in: app)
        element(SurroundUITestContract.AccessibilityID.preferredSetting(0), in: app)
    }

    /// With no active games, Home shows its message but keeps an existing
    /// player's recent results and the way to their full history.
    func testHomeKeepsHistoryWhenNoActiveGamesRemain() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.homeFinishedOnlyLaunchArgument,
        ])
        element(SurroundUITestContract.AccessibilityID.homeFirstRun, in: app)
        _ = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.homeHistoryGame(
                SurroundUITestContract.homeFinishedOnlyHistoryGameID
            ),
            in: app
        )
        element(SurroundUITestContract.AccessibilityID.homeHistoryViewAll, in: app)
    }

    /// A game in stone removal waits on the user until they accept, even when
    /// OGS gives its clock no speed, so Home lists it under Your move.
    func testHomeListsUnclassifiedScoringUnderYourMove() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.homeStatesLaunchArgument,
        ])
        let scoring = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.homeGame(
                SurroundUITestContract.homeStatesUnknownClockScoringGameID
            ),
            in: app,
            matching: .button
        )
        let yourMove = app.descendants(matching: .any).matching(
            identifier: SurroundUITestContract.AccessibilityID.homeSection("userTurn")
        ).firstMatch
        XCTAssertTrue(
            yourMove.descendants(matching: .button).matching(identifier: scoring.identifier).firstMatch.exists,
            "Scoring that awaits the user's acceptance belongs under Your move."
        )
    }

    /// Phones keep 120 pt boards in one grouped list. Wide layouts put
    /// tiles side by side with a 266 pt minimum on iPad and Mac.
    func testHomeLayoutKeepsBoardSizesAcrossWidths() {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let app = launchApp(
            additionalLaunchArguments: [
                SurroundUITestContract.compatibilityScreenshotLaunchArgument,
                SurroundUITestContract.compatibilitySceneLaunchArgument,
                SurroundUITestContract.CompatibilityScene.home.rawValue,
            ],
            orientation: isPhone ? .portrait : .landscapeRight
        )
        let first = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.homeGame(SurroundUITestContract.screenshotNextGameID),
            in: app,
            matching: .button
        )
        let second = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.homeGame(SurroundUITestContract.compatibilityWidgetGameID),
            in: app,
            matching: .button
        )
        if isPhone {
            for board in [first, second] {
                XCTAssertEqual(board.frame.width, 120, accuracy: 1, "Compact rows keep the 120 pt board.")
            }
            XCTAssertEqual(first.frame.minX, second.frame.minX, accuracy: 1,
                           "The phone lists a section's games in one column.")
        } else {
            for board in [first, second] {
                XCTAssertGreaterThanOrEqual(board.frame.width, 266,
                                            "Large tiles keep boards at the detailed size.")
            }
            XCTAssertEqual(first.frame.minY, second.frame.minY, accuracy: 1,
                           "A wide Home bands a section's tiles side by side.")
            XCTAssertNotEqual(first.frame.minX, second.frame.minX, accuracy: 1)
        }
        #if targetEnvironment(macCatalyst)
        keepWindowScreenshots("Home – correspondence board sizes", in: app)
        #else
        keepScreenshot("home-layout-\(isPhone ? "iphone" : "ipad")", in: app)
        #endif
    }

    func testConditionalVariationsOpenAndJumpToAnalyze() {
        #if targetEnvironment(macCatalyst)
        // Leave the Analysis menu clear of the Dock. Home can scroll to the plan.
        let app = launchMac(homeConditionalLaunchArguments, size: CGSize(width: 1200, height: 680))
        let idiom = "catalyst"
        let expectedVariationBoardSize: CGFloat = 200
        #else
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let orientation: UIDeviceOrientation = isPhone
            ? .portrait : .landscapeRight
        let idiom = isPhone ? "iphone" : "ipad"
        let expectedVariationBoardSize: CGFloat = isPhone ? 160 : 200
        let app = launchApp(additionalLaunchArguments: homeConditionalLaunchArguments, orientation: orientation)
        #endif
        let gameID = SurroundUITestContract.conditionalMovesFixtureGameID

        func press(_ button: XCUIElement, _ name: String, line: UInt = #line) {
            #if targetEnvironment(macCatalyst)
            click(button, name: name, line: line)
            #else
            tap(button, description: name, in: app, line: line)
            #endif
        }

        let id = SurroundUITestContract.AccessibilityID.self
        #if targetEnvironment(macCatalyst)
        let window = mainWindow(app)
        let homeButton = macHomeRowButton(id.homeConditionalButton(gameID), in: app)
        let homeDismissalPoint = window.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.1))
        #else
        let homeButton = elementAfterScrolling(id.homeConditionalButton(gameID), in: app, matching: .button)
        scrollIntoTappableArea(homeButton, in: app)
        let homeDismissalPoint = popoverDismissalPoint(in: app, navigationTitle: "Active games")
        #endif
        XCTAssertEqual(homeButton.label, "Conditional moves")
        press(homeButton, "Home Conditional button")
        XCTAssertFalse(
            app.descendants(matching: .any)
                .matching(
                    identifier: SurroundUITestContract.AccessibilityID
                        .gameDetail(gameID)
                )
                .firstMatch.exists,
            "Opening conditional variations must not open Game Detail."
        )
        let homePopover = element(
            SurroundUITestContract.AccessibilityID
                .homeConditionalPopover(gameID),
            in: app
        )
        let homePopoverTitle = element(
            SurroundUITestContract.AccessibilityID
                .homeConditionalPopoverTitle(gameID),
            in: app
        )
        XCTAssertEqual(homePopoverTitle.label, "Conditional moves plan")
        for branchID in SurroundUITestContract
            .conditionalMovesFixtureBranchIDs {
            let variation = element(
                SurroundUITestContract.AccessibilityID
                    .homeConditionalVariation(
                        gameID,
                        branchID: branchID
                    ),
                in: app
            )
            XCTAssertEqual(
                variation.frame.width,
                expectedVariationBoardSize,
                accuracy: 4
            )
            XCTAssertEqual(
                variation.frame.height,
                expectedVariationBoardSize,
                accuracy: 4
            )
        }
        keepScreenshot("conditional-popover-home-\(idiom)", in: app)

        dismissPopover(
            in: app,
            at: homeDismissalPoint,
            containing: homePopover,
            restoring: [SurroundUITestContract.AccessibilityID.screenHome]
        )

        #if targetEnvironment(macCatalyst)
        let gameButton = element(id.homeGame(gameID), in: app, matching: .button)
        #else
        let gameButton = elementAfterScrolling(id.homeGame(gameID), in: app, matching: .button)
        scrollIntoTappableArea(gameButton, in: app)
        #endif
        press(gameButton, "conditional fixture board")
        element(id.gameDetail(gameID), in: app)

        #if targetEnvironment(macCatalyst)
        let detailButton = macToolbarItem("Conditional moves", identifier: id.gameConditionalButton, in: window)
        #else
        let detailButton = element(id.gameConditionalButton, in: app, matching: .button)
        #endif
        XCTAssertEqual(detailButton.label, "Conditional moves")
        press(detailButton, "Game Detail Conditional moves button")
        element(
            SurroundUITestContract.AccessibilityID.gameConditionalPopover,
            in: app
        )
        let detailPopoverTitle = element(
            SurroundUITestContract.AccessibilityID
                .gameConditionalPopoverTitle,
            in: app
        )
        XCTAssertEqual(detailPopoverTitle.label, "Conditional moves plan")
        let selectedPath = SurroundUITestContract
            .conditionalMovesFixturePaths[1]
        let variationID = id.gameConditionalVariation(SurroundUITestContract.conditionalMovesFixtureBranchIDs[1])
        press(element(variationID, in: app, matching: .button), "Analyze the second conditional variation")

        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
            in: app
        )
        let quickAddConditional = app.descendants(matching: .button)
            .matching(
                identifier: SurroundUITestContract.AccessibilityID
                    .gameAnalyzeQuickAddConditional
            )
            .firstMatch
        let quickRemoveConditional = app.descendants(matching: .button)
            .matching(
                identifier: SurroundUITestContract.AccessibilityID
                    .gameAnalyzeQuickRemoveConditional
            )
            .firstMatch
        XCTAssertFalse(
            quickAddConditional.exists,
            "The quick Add action should stay hidden until Add has been used."
        )
        XCTAssertFalse(
            quickRemoveConditional.exists,
            "The quick Remove action should stay hidden until Add has been used."
        )
        let selectedNodeIdentifier = SurroundUITestContract.AccessibilityID
            .gameAnalysisPosition(
                baseMoveNumber: SurroundUITestContract
                    .conditionalMovesFixtureRootMoveNumber,
                movePath: selectedPath
            )
        assertSelected(selectedNodeIdentifier, in: app)
        let selectedNode = element(selectedNodeIdentifier, in: app)
        XCTAssertTrue(
            String(describing: selectedNode.value).contains("Conditional"),
            "Expected the selected Analyze node to expose its conditional state."
        )
        let sharedPrefixNodeIdentifier = SurroundUITestContract.AccessibilityID
            .gameAnalysisPosition(
                baseMoveNumber: SurroundUITestContract
                    .conditionalMovesFixtureRootMoveNumber,
                movePath: Array(selectedPath.prefix(2))
            )
        let sharedPrefixNode = element(sharedPrefixNodeIdentifier, in: app)
        XCTAssertFalse(
            String(describing: sharedPrefixNode.value).contains("Conditional"),
            "Expected an intermediate path node not to be marked as a conditional variation."
        )

        let conflictingNodeIdentifier = SurroundUITestContract.AccessibilityID
            .gameAnalysisPosition(
                baseMoveNumber: SurroundUITestContract
                    .conditionalMovesFixtureRootMoveNumber,
                movePath: SurroundUITestContract
                    .conditionalMovesFixtureConflictingPath
            )
        tapAnalysisPosition(conflictingNodeIdentifier, in: app)
        assertSelected(conflictingNodeIdentifier, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        let replacingAddItem = analyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeAddConditional,
            catalystTitle: "Add to conditional moves",
            in: app
        )
        XCTAssertTrue(
            replacingAddItem.isEnabled,
            "Expected the conflicting analysis path to be addable."
        )
        assertAnalyzeMenuSubtitle(
            "Replaces conflicting variations",
            for: replacingAddItem,
            in: app
        )
        dismissAnalyzeActionsMenu(
            containing: replacingAddItem,
            in: app,
            restoring: [
                SurroundUITestContract.AccessibilityID.gameDetail(gameID),
                SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll,
            ]
        )
        tapAnalysisPosition(selectedNodeIdentifier, in: app)
        assertSelected(selectedNodeIdentifier, in: app)

        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        XCTAssertFalse(
            analyzeMenuItem(
                SurroundUITestContract.AccessibilityID.gameAnalyzeAddConditional,
                catalystTitle: "Add to conditional moves",
                in: app
            ).isEnabled
        )
        XCTAssertTrue(
            analyzeMenuItem(
                SurroundUITestContract.AccessibilityID.gameAnalyzeRemoveConditional,
                catalystTitle: "Remove from conditional moves",
                in: app
            ).isEnabled
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeRemoveConditional,
            catalystTitle: "Remove from conditional moves",
            in: app
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        let addAfterRemoval = analyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeAddConditional,
            catalystTitle: "Add to conditional moves",
            in: app
        )
        let removedConditionalState = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"),
            object: addAfterRemoval
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [removedConditionalState], timeout: 10),
            .completed,
            "Expected the server echo to remove the selected conditional variation."
        )
        XCTAssertFalse(
            analyzeMenuItem(
                SurroundUITestContract.AccessibilityID.gameAnalyzeRemoveConditional,
                catalystTitle: "Remove from conditional moves",
                in: app
            ).isEnabled
        )
        dismissAnalyzeActionsMenu(
            containing: addAfterRemoval,
            in: app,
            restoring: [
                SurroundUITestContract.AccessibilityID.gameDetail(gameID),
                SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll,
            ]
        )
        XCTAssertFalse(
            quickAddConditional.exists,
            "Using Remove must not unlock conditional-move quick actions."
        )
        XCTAssertFalse(
            quickRemoveConditional.exists,
            "Using Remove must not unlock conditional-move quick actions."
        )
        XCTAssertFalse(
            String(describing: element(selectedNodeIdentifier, in: app).value)
                .contains("Conditional"),
            "Expected the removed variation endpoint to lose its conditional accessibility value."
        )
        assertSelected(selectedNodeIdentifier, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeAddConditional,
            catalystTitle: "Add to conditional moves",
            in: app
        )
        let restoredConditionalState = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                String(describing: selectedNode.value).contains("Conditional")
            },
            object: selectedNode
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [restoredConditionalState], timeout: stateSettleTimeout),
            .completed,
            "Expected the server echo to restore the selected conditional variation."
        )

        #if targetEnvironment(macCatalyst)
        // The Mac's 250 pt Analysis pane uses the narrow bar. Add and
        // Remove stay in More, including after the first successful Add.
        XCTAssertFalse(quickAddConditional.exists)
        XCTAssertFalse(quickRemoveConditional.exists)
        tap(id.gameAnalyzeActionsMenu, in: app)
        let restoredRemove = analyzeMenuItem(id.gameAnalyzeRemoveConditional,
                                             catalystTitle: "Remove from conditional moves", in: app)
        XCTAssertTrue(restoredRemove.isEnabled)
        XCTAssertFalse(analyzeMenuItem(id.gameAnalyzeAddConditional,
                                       catalystTitle: "Add to conditional moves", in: app).isEnabled)
        dismissAnalyzeActionsMenu(containing: restoredRemove, in: app,
                                  restoring: [id.gameDetail(gameID), id.gameAnalyzeTreeScroll])
        #else
        let quickRemoveAfterAdd = element(
            SurroundUITestContract.AccessibilityID
                .gameAnalyzeQuickRemoveConditional,
            in: app,
            matching: .button
        )
        XCTAssertEqual(
            quickRemoveAfterAdd.label,
            "Remove from conditional moves"
        )
        // The regular side column is 400pt wide; the bar shortens the
        // shortcut to its icon there so every branch arrow stays visible.
        XCTAssertGreaterThanOrEqual(quickRemoveAfterAdd.frame.width, 44)
        XCTAssertTrue(quickRemoveAfterAdd.isHittable)
        XCTAssertEqual(quickRemoveAfterAdd.frame.height, 44, accuracy: 4)
        XCTAssertFalse(
            quickAddConditional.exists,
            "Only the available conditional-move quick action should be shown."
        )
        let markerTool = element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerMenu,
            in: app
        )
        XCTAssertGreaterThan(
            quickRemoveAfterAdd.frame.midX,
            markerTool.frame.midX,
            "The conditional-move quick action should follow the marker tool."
        )

        tapAnalysisPosition(conflictingNodeIdentifier, in: app)
        assertSelected(conflictingNodeIdentifier, in: app)
        let replacingQuickAdd = element(
            SurroundUITestContract.AccessibilityID
                .gameAnalyzeQuickAddConditional,
            in: app,
            matching: .button
        )
        XCTAssertEqual(
            replacingQuickAdd.label,
            "Add to conditional moves, Replaces conflicting variations"
        )
        XCTAssertFalse(
            quickRemoveConditional.exists,
            "Quick Add should replace Quick Remove for a conflicting branch."
        )
        tapAnalysisPosition(selectedNodeIdentifier, in: app)
        assertSelected(selectedNodeIdentifier, in: app)

        tap(
            quickRemoveAfterAdd,
            description: "Quick Remove from conditional moves",
            in: app
        )
        let quickAddAfterRemoval = element(
            SurroundUITestContract.AccessibilityID
                .gameAnalyzeQuickAddConditional,
            in: app,
            matching: .button
        )
        XCTAssertEqual(quickAddAfterRemoval.label, "Add to conditional moves")
        // The regular side column is 400pt wide; the bar shortens the
        // shortcut to its icon there so every branch arrow stays visible.
        XCTAssertGreaterThanOrEqual(quickAddAfterRemoval.frame.width, 44)
        XCTAssertTrue(quickAddAfterRemoval.isHittable)
        XCTAssertEqual(quickAddAfterRemoval.frame.height, 44, accuracy: 4)
        XCTAssertFalse(
            quickRemoveConditional.exists,
            "Quick Remove should be replaced when only Add is available."
        )

        tap(
            quickAddAfterRemoval,
            description: "Quick Add to conditional moves",
            in: app
        )
        element(
            SurroundUITestContract.AccessibilityID
                .gameAnalyzeQuickRemoveConditional,
            in: app,
            matching: .button
        )
        #endif
        keepScreenshot("conditional-analyze-detail-\(idiom)", in: app)

        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeDeleteBranch,
            catalystTitle: "Delete branch",
            in: app
        )
        let conditionalDeleteWarning =
            "This removes the selected move and every move after it in this branch. "
            + "Conditional-move variations in this branch will also be removed."
        #if targetEnvironment(macCatalyst)
        let conditionalDeleteWarningText = app.sheets.staticTexts
            .matching(NSPredicate(format: "value == %@ OR label == %@", conditionalDeleteWarning, conditionalDeleteWarning))
            .firstMatch
        #else
        let conditionalDeleteWarningText = app.staticTexts
            .matching(NSPredicate(format: "label == %@", conditionalDeleteWarning)).firstMatch
        #endif
        XCTAssertTrue(
            conditionalDeleteWarningText.exists(within: 10),
            "Expected Delete branch to warn about registered conditional variations."
        )
        tapAnalyzeDeleteConfirmation(in: app)
        let deleted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: selectedNode
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [deleted], timeout: 10),
            .completed,
            "Expected coordinated deletion to remove the selected branch after the server echo."
        )
        assertSelected(
            SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
                baseMoveNumber: SurroundUITestContract
                    .conditionalMovesFixtureRootMoveNumber,
                movePath: Array(selectedPath.dropLast())
            ),
            in: app
        )
    }

    func testAnalyzeControlBarNavigatesAndDeletesBranch() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
        ])

        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
            in: app
        )
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzePreviousBranch,
            in: app,
            matching: .button
        )
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeNextBranch,
            in: app,
            matching: .button
        )
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeBackToFork,
            in: app,
            matching: .button
        )

        let selectedIdentifier =
            SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
                baseMoveNumber:
                    SurroundUITestContract.screenshotAnalysisBaseMoveNumber,
                movePath:
                    SurroundUITestContract.screenshotAnalysisSelectedMovePath
            )
        let parentIdentifier =
            SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
                baseMoveNumber:
                    SurroundUITestContract.screenshotAnalysisBaseMoveNumber,
                movePath: Array(
                    SurroundUITestContract.screenshotAnalysisSelectedMovePath
                        .dropLast()
                )
            )
        let nestedForkIdentifier =
            SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
                baseMoveNumber:
                    SurroundUITestContract.screenshotAnalysisBaseMoveNumber,
                movePath: Array(
                    SurroundUITestContract.screenshotAnalysisSelectedMovePath
                        .dropLast(2)
                )
            )

        tapAnalysisPosition(selectedIdentifier, in: app)
        assertSelected(selectedIdentifier, in: app)
        let selectedMove = element(selectedIdentifier, in: app, matching: .button)
        XCTAssertEqual(selectedMove.label, "Move 46")
        let details = String(describing: selectedMove.value)
        XCTAssertTrue(details.contains("White at F17"), details)
        XCTAssertTrue(details.contains("Variation"), details)

        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzePreviousBranch,
            in: app,
            matching: .button
        )
        XCTAssertFalse(
            element(
                SurroundUITestContract.AccessibilityID.gameAnalyzePreviousBranch,
                in: app,
                matching: .button
            ).isEnabled
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeNextBranch,
            in: app,
            matching: .button
        )
        assertSelected(selectedIdentifier, in: app)

        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeBackToFork,
            in: app,
            matching: .button
        )
        assertSelected(nestedForkIdentifier, in: app)
        XCTAssertTrue(
            element(
                SurroundUITestContract.AccessibilityID.gameAnalyzeBackToFork,
                in: app,
                matching: .button
            ).isEnabled
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeBackToFork,
            in: app,
            matching: .button
        )
        XCTAssertFalse(
            element(
                SurroundUITestContract.AccessibilityID.gameAnalyzeBackToFork,
                in: app,
                matching: .button
            ).isEnabled
        )
        tapAnalysisPosition(selectedIdentifier, in: app)
        assertSelected(selectedIdentifier, in: app)

        XCTAssertFalse(
            element(
                SurroundUITestContract.AccessibilityID.gameAnalyzeNext,
                in: app,
                matching: .button
            ).isEnabled
        )

        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzePrevious,
            in: app,
            matching: .button
        )
        assertSelected(parentIdentifier, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeNext,
            in: app,
            matching: .button
        )
        assertSelected(selectedIdentifier, in: app)

        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        XCTAssertTrue(
            analyzeMenuItem(
                SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
                catalystTitle: "Share variation in chat",
                in: app,
            ).isEnabled
        )
        XCTAssertFalse(
            analyzeMenuItem(
                SurroundUITestContract.AccessibilityID.gameAnalyzeAddConditional,
                catalystTitle: "Add to conditional moves",
                in: app,
            ).isEnabled
        )
        XCTAssertFalse(
            analyzeMenuItem(
                SurroundUITestContract.AccessibilityID.gameAnalyzeRemoveConditional,
                catalystTitle: "Remove from conditional moves",
                in: app,
            ).isEnabled
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeDeleteBranch,
            catalystTitle: "Delete branch",
            in: app,
        )
        tapAnalyzeDeleteConfirmation(in: app)

        let deletedPosition = app.descendants(matching: .any)[selectedIdentifier]
        let deleted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: deletedPosition
        )
        XCTAssertEqual(
            waitWithFinalCheck(for: [deleted], timeout: 10),
            .completed,
            "Expected the deleted analysis position to disappear"
        )
        assertSelected(parentIdentifier, in: app)
    }

    func testAnalyzeShareComposerAutomaticallyFocusesAndAcceptsName() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
        ])
        let selectedIdentifier =
            SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
                baseMoveNumber:
                    SurroundUITestContract.screenshotAnalysisBaseMoveNumber,
                movePath:
                    SurroundUITestContract.screenshotAnalysisSelectedMovePath
            )

        tapAnalysisPosition(selectedIdentifier, in: app)
        assertSelected(selectedIdentifier, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
            catalystTitle: "Share variation in chat",
            in: app
        )

        let sharingTitle = element(
            SurroundUITestContract.AccessibilityID.gameVariationShareStatus,
            in: app
        )
        XCTAssertEqual(sharingTitle.label, "Sharing variation")
        let sharingPreview = element(
            SurroundUITestContract.AccessibilityID.gameVariationSharePreview,
            in: app
        )
        XCTAssertEqual(sharingPreview.frame.width, 120, accuracy: 4)
        XCTAssertEqual(sharingPreview.frame.height, 120, accuracy: 4)
        XCTAssertNotNil(sharingPreview.value as? String)
        let variationNameInput = focusSharedVariationInput(in: app)
        XCTAssertEqual(variationNameInput.label, "Variation name...")
        enterText(
            "Focused variation",
            into: variationNameInput,
            in: app,
            focusMode: .requireExistingFocus
        )

        assertAnalysisWhileSharing(in: app)
        dismissSoftwareKeyboardIfNeeded(in: app)
        assertAnalysisWhileSharing(in: app)
        XCTAssertEqual(variationNameInput.value as? String, "Focused variation")
        setGameAnalyzing(true, in: app)
        assertSelected(selectedIdentifier, in: app)
    }

    private func assertAnalysisWhileSharing(in app: XCUIApplication, line: UInt = #line) {
        let controls = app.descendants(matching: .any)
            .matching(identifier: SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar).firstMatch
        #if targetEnvironment(macCatalyst)
        XCTAssertTrue(controls.exists, "Analysis stays open beside Chat.", line: line)
        #else
        XCTAssertFalse(controls.exists, "Sharing opens Chat as the only panel.", line: line)
        #endif
    }

    func testShareVariationUsesSelectedChannelAndStaysInChatAfterSending() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
        ])
        let selectedIdentifier =
            SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
                baseMoveNumber:
                    SurroundUITestContract.screenshotAnalysisBaseMoveNumber,
                movePath:
                    SurroundUITestContract.screenshotAnalysisSelectedMovePath
            )

        tapAnalysisPosition(selectedIdentifier, in: app)
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        tapAnalyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
            catalystTitle: "Share variation in chat",
            in: app
        )

        let sharingTitle = element(
            SurroundUITestContract.AccessibilityID.gameVariationShareStatus,
            in: app
        )
        XCTAssertEqual(sharingTitle.label, "Sharing variation")
        let sharingPreview = element(
            SurroundUITestContract.AccessibilityID.gameVariationSharePreview,
            in: app
        )
        XCTAssertEqual(sharingPreview.frame.width, 120, accuracy: 4)
        XCTAssertEqual(sharingPreview.frame.height, 120, accuracy: 4)
        let sharingCancel = element(
            SurroundUITestContract.AccessibilityID.gameVariationShareCancel,
            in: app,
            matching: .button
        )
        _ = focusSharedVariationInput(in: app)
        dismissSoftwareKeyboardIfNeeded(in: app)
        tapChatChannel(
            SurroundUITestContract.AccessibilityID.gameChatChannelMalkovich,
            catalystTitle: "Malkovich",
            in: app
        )
        XCTAssertEqual(sharingTitle.label, "Recording variation")
        tapChatChannel(
            SurroundUITestContract.AccessibilityID.gameChatChannelPersonal,
            catalystTitle: "Personal",
            in: app
        )
        XCTAssertEqual(sharingTitle.label, "Recording variation")
        tapChatChannel(
            SurroundUITestContract.AccessibilityID.gameChatChannelMalkovich,
            catalystTitle: "Malkovich",
            in: app
        )
        XCTAssertEqual(sharingTitle.label, "Recording variation")

        let send = element(
            SurroundUITestContract.AccessibilityID.gameChatSend,
            in: app,
            matching: .button
        )
        XCTAssertEqual(send.label, "Share variation in chat")
        XCTAssertTrue(send.isEnabled, "Blank variation names should auto-number.")
        send.tap()

        let sharingTitleGone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: sharingTitle
        )
        let sharingPreviewGone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: sharingPreview
        )
        let sharingCancelGone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: sharingCancel
        )
        XCTAssertEqual(
            waitWithFinalCheck(
                for: [
                    sharingTitleGone,
                    sharingPreviewGone,
                    sharingCancelGone,
                ],
                timeout: 10
            ),
            .completed,
            "Expected local dispatch to dismiss the Variation sharing composer."
        )
        XCTAssertEqual(
            element(
                SurroundUITestContract.AccessibilityID.gameChatInput,
                in: app
            ).label,
            "Hidden from opponent during the game"
        )
        XCTAssertTrue(app.scrollViews[SurroundUITestContract.AccessibilityID.gameChatLog].exists,
                      "Sending the variation must keep Chat open.")
        assertAnalysisWhileSharing(in: app)
        dismissSoftwareKeyboardIfNeeded(in: app)
        // The branch that was just shared must still be selected.
        setGameAnalyzing(true, in: app)
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
            in: app
        )
        assertSelected(selectedIdentifier, in: app)
    }

    func testPlaybackControlBarShowsNavigationAndBackToLiveWithoutEditing() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
            SurroundUITestContract.analysisDisabledLaunchArgument,
        ])

        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
            in: app
        )
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzePrevious,
            in: app,
            matching: .button
        )
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeNext,
            in: app,
            matching: .button
        )

        for hiddenIdentifier in [
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerMenu,
            SurroundUITestContract.AccessibilityID.gameAnalyzePreviousBranch,
            SurroundUITestContract.AccessibilityID.gameAnalyzeNextBranch,
            SurroundUITestContract.AccessibilityID.gameAnalyzeBackToFork,
        ] {
            XCTAssertFalse(
                app.descendants(matching: .any)[hiddenIdentifier].exists,
                "Expected Playback mode to hide \(hiddenIdentifier)."
            )
        }
        let board = element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
        let selected = board.value as? String
        let live = element("game.analyze.live", in: app, matching: .button)
        XCTAssertTrue(live.isEnabled)
        tap(live, description: "Return playback to the live position", in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !live.isEnabled })
        XCTAssertNotEqual(board.value as? String, selected)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier:
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar).firstMatch.exists,
            "Back to live must retain the playback session.")
    }

    func testFinishedAnalysisDisabledGameShowsFullAnalyzeControlBar() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.finishedGamePlayback.rawValue,
            SurroundUITestContract.analysisDisabledLaunchArgument,
        ])

        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
            in: app
        )
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerMenu,
            in: app
        )
        for visibleIdentifier in [
            SurroundUITestContract.AccessibilityID.gameAnalyzePreviousBranch,
            SurroundUITestContract.AccessibilityID.gameAnalyzeNextBranch,
            SurroundUITestContract.AccessibilityID.gameAnalyzeBackToFork,
            SurroundUITestContract.AccessibilityID.gameAnalyzePrevious,
            SurroundUITestContract.AccessibilityID.gameAnalyzeNext,
        ] {
            element(
                visibleIdentifier,
                in: app,
                matching: .button
            )
        }
    }

    func testAnalyzeBoardQuickTaps() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
        ])
        let board = element(
            SurroundUITestContract.AccessibilityID.gameBoard,
            in: app
        )
        let baseline = "position:46:fl"
        let placed = "variation:46:jj"
        XCTAssertTrue(waitForValue(baseline, in: board, timeout: 10))

        // The accessibility text is centered on the empty K10 intersection;
        // its intrinsic frame does not describe the board's outer bounds.
        let center = board.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
        )
        center.tap()
        XCTAssertTrue(
            waitForValue(placed, in: board, timeout: 5),
            "A quick tap must place a stone without requiring a hold."
        )

        center.tap()
        XCTAssertEqual(
            board.value as? String,
            placed,
            "Tapping the occupied intersection must not create another move."
        )

        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzePrevious,
            in: app,
            matching: .button
        )
        XCTAssertTrue(waitForValue(baseline, in: board, timeout: 5))
        board.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
        ).press(forDuration: 0.01)
        XCTAssertTrue(
            waitForValue(placed, in: board, timeout: 5),
            "A brief press must select the same point again after Previous."
        )
    }

    func testAnalyzeBoardDragOutsideCancels() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
        ])
        let board = element(
            SurroundUITestContract.AccessibilityID.gameBoard,
            in: app
        )
        let controlBar = element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
            in: app
        )
        let baseline = "position:46:fl"
        XCTAssertTrue(waitForValue(baseline, in: board, timeout: 10))

        let center = board.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
        )
        let appFrame = app.frame
        let controlBarFrame = controlBar.frame
        let outsidePoint = CGPoint(
            x: controlBarFrame.midX,
            y: controlBarFrame.midY
        )
        XCTAssertTrue(controlBarFrame.width > 0 && controlBarFrame.height > 0)
        XCTAssertTrue(appFrame.contains(outsidePoint))
        // The Analyze toolbar is outside the board in either layout. Use its
        // center through app coordinates rather than the board text's width.
        let outside = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(
                dx: outsidePoint.x - appFrame.minX,
                dy: outsidePoint.y - appFrame.minY
            )
        )
        center.press(forDuration: 0.1, thenDragTo: outside)
        XCTAssertEqual(
            board.value as? String,
            baseline,
            "Releasing outside the board must cancel the hovered move."
        )

        board.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
        ).tap()
        XCTAssertTrue(
            waitForValue("variation:46:jj", in: board, timeout: 5),
            "A cancelled drag must leave the board ready for a quick tap."
        )
    }

    func testThemedBoardDepthKeepsMovesAligned() {
        auditThemedBoardDepth(appearances: [
            (theme: "nebulaPearl", appearance: "dark"),
            (theme: "surroundStudio", appearance: "light"),
            (theme: "surroundStudio", appearance: "dark"),
        ])
    }

    func testFrostPineBoardDepthKeepsMovesAligned() {
        auditThemedBoardDepth(appearances: [
            (theme: "frostPine", appearance: "light"),
            (theme: "frostPine", appearance: "dark"),
        ])
    }

    func testChristmasKeepsakesBoardDepthKeepsMovesAligned() {
        auditThemedBoardDepth(appearances: [
            (theme: "christmasKeepsakes", appearance: "light"),
            (theme: "christmasKeepsakes", appearance: "dark"),
        ])
    }

    private func auditThemedBoardDepth(appearances: [(theme: String, appearance: String)]) {
        #if targetEnvironment(macCatalyst)
        let orientations: [(name: String, value: UIDeviceOrientation)] = [("window", .unknown)]
        #else
        let orientations: [(name: String, value: UIDeviceOrientation)] = [
            ("portrait", .portrait), ("landscape", .landscapeLeft),
        ]
        defer { XCUIDevice.shared.orientation = .landscapeLeft }
        #endif

        for appearance in appearances {
            let app = launchApp(additionalLaunchArguments: [
                SurroundUITestContract.compatibilityScreenshotLaunchArgument,
                SurroundUITestContract.compatibilitySceneLaunchArgument,
                SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
                SurroundUITestContract.themeLaunchArgument, appearance.theme,
                SurroundUITestContract.appearanceLaunchArgument, appearance.appearance,
            ], orientation: orientations[0].value)
            let board = element(SurroundUITestContract.AccessibilityID.gameBoard, in: app)
            let baseline = "position:46:fl"

            for orientation in orientations {
                let name = "\(appearance.theme)-\(appearance.appearance)-\(orientation.name)"
                XCTContext.runActivity(named: name) { _ in
                    #if !targetEnvironment(macCatalyst)
                    XCUIDevice.shared.orientation = orientation.value
                    XCTAssertTrue(pollUntil(timeout: 10) {
                        orientation.value == .portrait
                            ? app.frame.height > app.frame.width
                            : app.frame.width > app.frame.height
                    }, "The window must adopt \(orientation.name) before checking board taps.")
                    #endif
                    XCTAssertTrue(waitForValue(baseline, in: board, timeout: 10))
                    waitForBoardToSettle(board)

                    // A19, K10 and T1 are empty at move 46 in copperKoiOpening.
                    // Probe inside the first/last cells of the inset face.
                    // The outer slot also contains the noninteractive slab
                    // and shadow, so its extreme corners are not grid points.
                    for point in [
                        (name: "A19", offset: CGFloat(0.05), move: "aa"),
                        (name: "K10", offset: CGFloat(0.5), move: "jj"),
                        (name: "T1", offset: CGFloat(0.95), move: "ss"),
                    ] {
                        board.coordinate(withNormalizedOffset: CGVector(dx: point.offset, dy: point.offset)).tap()
                        XCTAssertTrue(waitForValue("variation:46:\(point.move)", in: board, timeout: 5),
                                      "\(name): tapping \(point.name) must select that intersection.")
                        tap(SurroundUITestContract.AccessibilityID.gameAnalyzePrevious, in: app, matching: .button)
                        XCTAssertTrue(waitForValue(baseline, in: board, timeout: 5))
                    }

                    let controlBar = element(SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar, in: app)
                    let appFrame = app.frame
                    let controlBarFrame = controlBar.frame
                    let outsidePoint = CGPoint(x: controlBarFrame.midX, y: controlBarFrame.midY)
                    XCTAssertTrue(controlBarFrame.width > 0 && controlBarFrame.height > 0)
                    XCTAssertTrue(appFrame.contains(outsidePoint))
                    XCTAssertFalse(board.frame.contains(outsidePoint))
                    let outside = app.coordinate(withNormalizedOffset: .zero).withOffset(
                        CGVector(dx: outsidePoint.x - appFrame.minX, dy: outsidePoint.y - appFrame.minY))
                    let center = board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    center.press(forDuration: 0.1, thenDragTo: outside)
                    XCTAssertEqual(board.value as? String, baseline,
                                   "\(name): releasing outside the inset board must cancel the move.")
                    center.tap()
                    XCTAssertTrue(waitForValue("variation:46:jj", in: board, timeout: 5),
                                  "Cancelling a drag must leave the themed board ready for a quick tap.")
                    keepScreenshot("Board depth aligned — \(name)", in: app)
                    tap(SurroundUITestContract.AccessibilityID.gameAnalyzePrevious, in: app, matching: .button)
                    XCTAssertTrue(waitForValue(baseline, in: board, timeout: 5))
                }
            }
            app.terminate()
        }
    }

    func testAnalyzeBoardMarkerMenuPlacesAndTogglesSequentialLetters() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameAnalysis.rawValue,
        ])
        let markerMenu = element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerMenu,
            in: app
        )
        markerMenu.tap()
        analyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerTool(
                "letters"
            ),
            catalystTitle: "Letters",
            in: app
        ).tap()
        XCTAssertEqual(
            markerMenu.value as? String,
            "Letters, Next label: A"
        )

        let board = element(
            SurroundUITestContract.AccessibilityID.gameBoard,
            in: app
        )
        board.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
        ).tap()
        XCTAssertTrue(
            (board.value as? String)?.contains("|marks:A=") == true
        )
        XCTAssertEqual(
            markerMenu.value as? String,
            "Letters, Next label: B"
        )

        board.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
        ).tap()
        XCTAssertFalse(
            (board.value as? String)?.contains("|marks:") == true
        )
    }

    func testAnalyzeTrunkMarkersShareWithoutLeakingToLiveBoard() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.activeGameBoard.rawValue,
        ])
        let board = element(
            SurroundUITestContract.AccessibilityID.gameBoard,
            in: app
        )
        let liveBoardValue = board.value as? String
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeToggle,
            in: app
        )
        let markerMenu = element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerMenu,
            in: app
        )
        markerMenu.tap()
        analyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerTool(
                "letters"
            ),
            catalystTitle: "Letters",
            in: app
        ).tap()
        board.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
        ).tap()
        XCTAssertTrue(
            (board.value as? String)?.contains("|marks:A=") == true
        )

        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeToggle,
            in: app
        )
        XCTAssertEqual(board.value as? String, liveBoardValue)
        XCTAssertFalse(
            (board.value as? String)?.contains("|marks:") == true,
            "Expected Analyze markers to stay off the live game board."
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeToggle,
            in: app
        )
        element(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar,
            in: app
        )
        XCTAssertTrue(
            (board.value as? String)?.contains("|marks:A=") == true,
            "Expected the Analyze session to retain markers for sharing."
        )

        tap(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu,
            in: app
        )
        let share = analyzeMenuItem(
            SurroundUITestContract.AccessibilityID.gameAnalyzeShare,
            catalystTitle: "Share variation in chat",
            in: app
        )
        XCTAssertTrue(
            share.isEnabled,
            "Expected marks on a main-branch position to be shareable."
        )
        share.tap()
        let sharingTitle = element(
            SurroundUITestContract.AccessibilityID.gameVariationShareStatus,
            in: app
        )
        _ = focusSharedVariationInput(in: app)
        let preview = element(
            SurroundUITestContract.AccessibilityID.gameVariationSharePreview,
            in: app
        )
        let sharingCancel = element(
            SurroundUITestContract.AccessibilityID.gameVariationShareCancel,
            in: app,
            matching: .button
        )
        XCTAssertTrue(
            (preview.value as? String)?.contains(":|marks:A=") == true,
            "Expected a zero-move variation preview containing the marker."
        )
        dismissSoftwareKeyboardIfNeeded(in: app)
        tap(
            SurroundUITestContract.AccessibilityID.gameVariationShareCancel,
            in: app,
            matching: .button
        )

        let sharingTitleGone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: sharingTitle
        )
        let sharingPreviewGone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: preview
        )
        let sharingCancelGone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: sharingCancel
        )
        XCTAssertEqual(
            waitWithFinalCheck(
                for: [
                    sharingTitleGone,
                    sharingPreviewGone,
                    sharingCancelGone,
                ],
                timeout: stateSettleTimeout
            ),
            .completed,
            "Expected Cancel to dismiss the variation-sharing composer."
        )
        XCTAssertEqual(
            element(
                SurroundUITestContract.AccessibilityID.gameChatInput,
                in: app
            ).label,
            "Say hi!"
        )
        // Cancel leaves Chat open; Analyze retains its marked position.
        setGameAnalyzing(true, in: app)
        XCTAssertTrue(
            (board.value as? String)?.contains("|marks:A=") == true,
            "Expected Cancel to preserve the active Analyze position."
        )
    }

    func testFinishedGameOffersRematchEditor() {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.gameHistory.rawValue,
        ])

        tap(
            SurroundUITestContract.AccessibilityID.homeHistoryGame(
                SurroundUITestContract.screenshotHistoryGameIDs[0]
            ),
            in: app
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameRematch,
            in: app,
            matching: .button
        )
        element(
            SurroundUITestContract.AccessibilityID.screenCustomGame,
            in: app
        )
        element(
            SurroundUITestContract.AccessibilityID.gameRematchOpponent,
            in: app
        )
    }

    func testFinishedGameKeepsNextInActionsMenu() {
        // Next switches games as the in-game control does: from a route
        // without the picker it opens the next game on Home's route. Start
        // from Home, whose history section opens the finished game there.
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.compatibilityScreenshotLaunchArgument,
            SurroundUITestContract.compatibilitySceneLaunchArgument,
            SurroundUITestContract.CompatibilityScene.home.rawValue,
        ], orientation: .portrait)

        let finishedGame = elementAfterScrolling(
            SurroundUITestContract.AccessibilityID.homeHistoryGame(
                SurroundUITestContract.screenshotHistoryGameIDs[0]
            ),
            in: app
        )
        scrollIntoTappableArea(finishedGame, in: app)
        tap(finishedGame, description: "Open the finished game from Home's history", in: app)
        element(
            SurroundUITestContract.AccessibilityID.gameRematch,
            in: app,
            matching: .button
        )
        tap(
            SurroundUITestContract.AccessibilityID.gameActionsMenu,
            in: app
        )
        let next = requiredMenuButton(
            SurroundUITestContract.AccessibilityID.gameNext,
            title: "Next",
            in: app
        )
        XCTAssertFalse(
            menuButton(
                SurroundUITestContract.AccessibilityID.gameResign,
                title: "Resign",
                in: app
            ).exists,
            "Finished game actions should not offer Resign."
        )
        tap(next, description: "Next", in: app)
        element(
            SurroundUITestContract.AccessibilityID.gameDetail(
                SurroundUITestContract.screenshotNextGameID
            ),
            in: app
        )
    }

    /// A link's game takes the place of the screens pushed on Home. They used
    /// to leave first, and the game was pushed a moment later: over a game
    /// opened from Game history, iOS 18 could then let go of the link's game
    /// and keep its page, with nothing in it. A game that has to be fetched
    /// has its page there just the same.
    func testALinksGameTakesThePlaceOfGameHistory() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it hands a link over through the iOS system; on the Mac, links are checked by hand.")
        #else
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
            SurroundUITestContract.widgetDeepLinkRoutingLaunchArgument,
        ], orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft)
        let id = SurroundUITestContract.AccessibilityID.self
        let finishedGameID = SurroundUITestContract.liveBannerHistoryGameID
        let linkedGameID = SurroundUITestContract.liveBannerCorrespondenceGameIDs[0]
        let history = app.descendants(matching: .any).matching(identifier: id.screenGameHistory).firstMatch
        let finishedGame = app.descendants(matching: .any).matching(identifier: id.gameDetail(finishedGameID)).firstMatch
        func openGameHistory() {
            let viewAll = elementAfterScrolling(id.homeHistoryViewAll, in: app,
                                                within: element(id.screenHome, in: app, matching: .scrollView),
                                                matching: .button)
            scrollIntoTappableArea(viewAll, in: app)
            tap(viewAll, description: "Open Game history", in: app)
            element(id.screenGameHistory, in: app)
        }
        func openLink(to gameID: Int) {
            XCUIDevice.shared.system.open(URL(string: "surround://home/\(gameID)")!)
        }

        openGameHistory()
        openLink(to: SurroundUITestContract.widgetRoutingMissingGameID)
        // On a busy hosted iOS 26 simulator the offline request once took
        // 12.7 s to fail.
        let failure = app.descendants(matching: .any).matching(identifier: id.gamePageError).firstMatch
        XCTAssertTrue(failure.exists(within: 75), "The page says that the game could not be loaded.")
        XCTAssertTrue(pollUntil(timeout: 10) { !history.exists }, "The page of the link's game takes its place.")
        tapBackFromGame(to: "Active games", in: app)
        element(id.screenHome, in: app)
        XCTAssertFalse(history.exists, "Back leads to Home.")

        openGameHistory()
        let row = history.descendants(matching: .any).matching(identifier: id.homeHistoryGame(finishedGameID)).firstMatch
        XCTAssertTrue(row.exists(within: 10), "Game history lists the finished game.")
        scrollIntoTappableArea(row, in: app)
        tap(row, description: "Open the finished game from Game history", in: app)
        element(id.gameDetail(finishedGameID), in: app)
        openLink(to: linkedGameID)
        element(id.gameDetail(linkedGameID), in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !finishedGame.exists && !history.exists }, "The link's game takes their place.")
        tapBackFromGame(to: "Active games", in: app)
        element(id.screenHome, in: app)
        XCTAssertFalse(history.exists, "Back leads to Home.")
        #endif
    }

    /// As the app leaves the screen, iPadOS 18 opens the sidebar over a game
    /// and the tab container closes it again: the game's bar must not keep
    /// the sidebar's room. Added at the end: a test declared earlier moves
    /// every journey after it to another part of CI's main tests.
    func testIPadGameBarKeepsItsPlaceWhileTheAppIsAway() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac sidebar is always shown.")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "The iPad tab sidebar only.")
        let id = SurroundUITestContract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [SurroundUITestContract.sceneActivationLaunchArgument])
        element(id.screenHome, in: app)
        let settingsRow = app.cells.matching(identifier: id.navigationSettings).firstMatch
        XCTAssertTrue(waitUntilHittable(settingsRow, timeout: 10), "Landscape opens with the sidebar shown")
        let sidebarEdge = settingsRow.frame.maxX
        // The game's sidebar button stands near the start of its bar, left of
        // where the sidebar's rows ended. One snapshot reads it: just after a
        // push the page that leaves still lists a button of its own.
        var buttonFrame: CGRect?
        func barHasItsPlace() -> Bool {
            guard !iPadSidebarIsShown(in: app) else { return false }
            buttonFrame = nativeSidebarToggle(in: app).flatMap { listedSnapshot(of: $0)?.frame }
            return buttonFrame.map { $0.minX < sidebarEdge } ?? false
        }

        tap(id.homeGamePlayerInfo(SurroundUITestContract.fixtureGameID), in: app)
        element(id.gameBoard, in: app)
        XCTAssertTrue(
            pollUntil(timeout: 10, condition: barHasItsPlace),
            "The sidebar closes over a game, whose sidebar button belongs left of \(sidebarEdge); it stood at \(String(describing: buttonFrame))"
        )
        // Let the sidebar finish its change.
        Thread.sleep(forTimeInterval: 1)

        // As the app leaves, iPadOS 18 lays it out in other sizes for the app
        // switcher's pictures and opens the sidebar. That is over by then.
        try returnThroughHomeScreen(app, probe: sceneProbe(in: app), step: "A game's bar", after: 3)
        element(id.gameBoard, in: app)
        XCTAssertTrue(
            pollUntil(timeout: 10, condition: barHasItsPlace),
            "The game's sidebar button belongs left of \(sidebarEdge), where the sidebar's rows ended; it stood at \(String(describing: buttonFrame))"
        )

        // Opened sideways, the app brings the sidebar back as the game goes.
        tapBackFromGame(to: "Active games", in: app)
        XCTAssertTrue(waitUntilHittable(settingsRow, timeout: 10), "Leaving the game brings the sidebar back")
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    /// A launch whose game fetches wait for `post(.answerGameFetches)`, with
    /// the fixture game 26268404 open from Home's list, which it covers. A
    /// phone is held upright: sideways a swipe on Home's list starts on the
    /// bars under it, and doesn't scroll.
    private func launchWithAGameOpenAndFetchesHeld() -> XCUIApplication {
        let app = launchApp(additionalLaunchArguments: [
            SurroundUITestContract.liveGameBannerNavigationLaunchArgument,
            SurroundUITestContract.heldGameFetchesLaunchArgument,
        ], orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft)
        let id = SurroundUITestContract.AccessibilityID.self
        tap(id.homeGame(SurroundUITestContract.fixtureGameID), in: app)
        element(id.gameDetail(SurroundUITestContract.fixtureGameID), in: app)
        return app
    }

    /// A link to a game the app has to ask OGS for shows that game's page
    /// at once, in the place of what was there.
    private func openLinkToAGameThatIsFetched(_ gameID: Int, in app: XCUIApplication) {
        let id = SurroundUITestContract.AccessibilityID.self
        let shown = app.descendants(matching: .any)
            .matching(identifier: id.gameDetail(SurroundUITestContract.fixtureGameID)).firstMatch
        XCUIDevice.shared.system.open(URL(string: "surround://home/\(gameID)")!)
        element(id.gamePageLoading, in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !shown.exists }, "The page takes the place of the game that was showing.")
    }
    #endif

    /// A linked game that has to be fetched used to come only once OGS had
    /// answered, and over a game on screen nothing said so until then. Its
    /// page shows at once, and the game comes there.
    func testALinkedGameLoadsOnItsOwnPageOverAGame() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it hands a link over through the iOS system; on the Mac, links are checked by hand.")
        #else
        let app = launchWithAGameOpenAndFetchesHeld()
        let id = SurroundUITestContract.AccessibilityID.self
        let linkedGameID = SurroundUITestContract.liveBannerHistoryGameID
        let linkedGame = app.descendants(matching: .any).matching(identifier: id.gameDetail(linkedGameID)).firstMatch
        openLinkToAGameThatIsFetched(linkedGameID, in: app)
        keepScreenshot("A linked game's page while it loads", in: app)

        post(.answerGameFetches)
        element(id.gameDetail(linkedGameID), in: app)
        tapBackFromGame(to: "Active games", in: app)
        element(id.screenHome, in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !linkedGame.exists }, "Back closes the link's game.")
        #endif
    }

    /// A linked game that can't be loaded says so on its own page, which
    /// loads it once more on Try again and goes with Back. Nothing is left
    /// to tell on Home.
    func testAFailedLinkedGameGoesWithBack() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it hands a link over through the iOS system; on the Mac, links are checked by hand.")
        #else
        let app = launchWithAGameOpenAndFetchesHeld()
        let id = SurroundUITestContract.AccessibilityID.self
        // Where SwiftUI's TabView draws the tab bar, on an iPhone before iOS
        // 27, the page hides it, as Game Detail does.
        var readsTheTabBar = UIDevice.current.userInterfaceIdiom == .phone
        if #available(iOS 27.0, *) { readsTheTabBar = false }
        openLinkToAGameThatIsFetched(SurroundUITestContract.widgetRoutingMissingGameID, in: app)
        if readsTheTabBar {
            XCTAssertTrue(pollUntil(timeout: 5) { !tabBarShows(in: app) }, "The page that loads shows no tab bar.")
        }
        post(.answerGameFetches)
        element(id.gamePageError, in: app)
        if readsTheTabBar {
            XCTAssertFalse(pollUntil(timeout: 2) { tabBarShows(in: app) }, "Nor does the page that failed.")
        }
        keepScreenshot("A linked game's page after its load failed", in: app)
        tap(id.gamePageRetry, in: app, matching: .button)
        element(id.gamePageLoading, in: app)
        post(.answerGameFetches)
        let error = element(id.gamePageError, in: app)

        tapBackFromGame(to: "Active games", in: app)
        element(id.screenHome, in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !error.exists }, "Back closes the page.")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        if readsTheTabBar {
            XCTAssertTrue(pollUntil(timeout: 5) { tabBarShows(in: app) }, "Home's list shows the tab bar again.")
        }
        #endif
    }

    /// A game's page without its game says the window's connection status,
    /// since it hides what says it elsewhere, and its Retry reconnects.
    func testALinkedGamesPageSaysThatOGSCantBeReached() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it hands a link over through the iOS system; on the Mac, links are checked by hand.")
        #else
        let app = launchWithAGameOpenAndFetchesHeld()
        let id = SurroundUITestContract.AccessibilityID.self
        openLinkToAGameThatIsFetched(SurroundUITestContract.liveBannerHistoryGameID, in: app)
        let status = app.descendants(matching: .any).matching(identifier: id.gamePageStatus).firstMatch
        XCTAssertFalse(status.exists, "Online, the page says nothing about the connection.")
        post(.drop)
        XCTAssertTrue(status.exists(within: 10), "The page says that the app reconnects.")
        keepScreenshot("A linked game's page while the app reconnects", in: app)
        post(.passUnreachableDelay)
        let retry = element(id.gamePageStatusRetry, in: app, matching: .button)
        keepScreenshot("A linked game's page while OGS can't be reached", in: app)
        tap(retry, description: "Retry on the game's page", in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { !retry.exists }, "Retry tries again, and says so.")
        XCTAssertTrue(status.exists, "The line stays until the app is connected.")
        post(.restore)
        XCTAssertTrue(pollUntil(timeout: 10) { !status.exists }, "Connected again, the line goes.")
        element(id.gamePageLoading, in: app)
        #endif
    }

    /// A game that comes changes its own page only: once that page is left,
    /// it takes nothing from what the person opened meanwhile. A link's game
    /// used to push Game history away as it came. The link followed again
    /// loads the game once more, and then it shows.
    func testAGameThatComesLateLeavesWhatWasOpenedMeanwhile() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it hands a link over through the iOS system; on the Mac, links are checked by hand.")
        #else
        let app = launchWithAGameOpenAndFetchesHeld()
        let id = SurroundUITestContract.AccessibilityID.self
        let linkedGameID = SurroundUITestContract.liveBannerHistoryGameID
        let linkedGame = app.descendants(matching: .any).matching(identifier: id.gameDetail(linkedGameID)).firstMatch
        openLinkToAGameThatIsFetched(linkedGameID, in: app)
        tapBackFromGame(to: "Active games", in: app)
        let viewAll = elementAfterScrolling(id.homeHistoryViewAll, in: app,
                                            within: element(id.screenHome, in: app, matching: .scrollView),
                                            matching: .button)
        scrollIntoTappableArea(viewAll, in: app)
        tap(viewAll, description: "Open Game history", in: app)
        element(id.screenGameHistory, in: app)

        post(.answerGameFetches)
        XCTAssertFalse(pollUntil(timeout: 3) { linkedGame.exists }, "The link's game takes nothing over.")
        element(id.screenGameHistory, in: app)

        XCUIDevice.shared.system.open(URL(string: "surround://home/\(linkedGameID)")!)
        element(id.gamePageLoading, in: app)
        post(.answerGameFetches)
        element(id.gameDetail(linkedGameID), in: app)
        #endif
    }

    /// New game keeps what was chosen in it, and the page opened over its
    /// form, while the app is away. On iPads, and on iPhones with iOS 27,
    /// SwiftUI made the sheet's content anew as the app left and came back,
    /// while the sheet hung on Home's list (`HomeSheets`).
    func testNewGameKeepsItsFormWhileTheAppIsAway() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it leaves the app through the Home Screen.")
        #else
        let id = SurroundUITestContract.AccessibilityID.self
        let app = launchApp(
            additionalLaunchArguments: [SurroundUITestContract.sceneActivationLaunchArgument],
            orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
        )
        try skipOnTheDuosOpenScreen(app, "XCTest calls New game's rules not hittable on the Duo's open screen, though they take a tap.")
        tap(id.homeNewGame, in: app, matching: .button)
        let custom = app.segmentedControls[id.newGameOptionPicker].buttons["Custom"]
        XCTAssertTrue(custom.exists(within: 10))
        // Not `tap`: on iOS 27 the bar's area reaches over the picker, and
        // XCTest calls its segments not hittable, though they take a tap.
        activate(custom)
        XCTAssertTrue(pollUntil(timeout: 10) { custom.isSelected }, "Custom is chosen")
        let form = element(id.screenCustomGame, in: app, matching: .scrollView)
        let rule = form.buttons.matching(NSPredicate(
            format: "label == %@ OR label BEGINSWITH %@", "AGA", "AGA "
        )).firstMatch
        let advancedRules = app.buttons["Advanced rules settings"].firstMatch
        let rulesBar = app.navigationBars["Advanced rules settings"].firstMatch
        func openRules() {
            XCTAssertTrue(advancedRules.exists(within: 10))
            scrollIntoTappableArea(advancedRules, in: app)
            tap(advancedRules, description: "Open New game's advanced rules", in: app)
            XCTAssertTrue(rulesBar.exists(within: 10))
        }
        func goBack() {
            // The Duo has it outside the bar.
            visibleBack(NSPredicate(
                format: "identifier == %@ OR label == %@ OR label == %@", "BackButton", "New game", "Back"
            ), in: app, description: "Back to New game's form")?.tap()
            XCTAssertTrue(pollUntil(timeout: 10) { !rulesBar.exists }, "Back closes the rules")
        }
        // The form starts with Japanese rules.
        openRules()
        tap(app.buttons["AGA"].firstMatch, description: "Choose AGA rules", in: app)
        goBack()
        XCTAssertTrue(rule.exists(within: 10), "New game's form has the chosen rules")
        openRules()

        try returnThroughHomeScreen(app, probe: sceneProbe(in: app), step: "New game's rules", after: 3)
        XCTAssertTrue(rulesBar.exists(within: 10), "The page opened in New game is still there")
        keepScreenshot("New game's advanced rules after the app was away", in: app)
        goBack()
        XCTAssertTrue(rule.exists(within: 10), "New game's form still has the chosen rules")
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    private func openDedicatedGameForKeyboard() throws -> (XCUIApplication, String) {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchApp(additionalLaunchArguments: [
            Contract.homeStatesLaunchArgument, Contract.boardReadingLaunchArgument,
            Contract.sceneActivationLaunchArgument,
        ], language: "en")
        let source = try XCTUnwrap(sessionToPreserve(in: app))
        let game = Contract.fixtureGameID
        let row = element(id.homeGame(game), in: app)
        let open = openProfileContextMenu(for: row, expecting: id.gameMenuWindow(game),
                                          title: "Open in New Window", in: app)
        tap(open, description: "Open a dedicated game", in: app)
        let session = try waitForNewScene(beside: source, in: app, focusGameWindow: true)
        element(id.gameDetail(game), in: app)
        return (app, session)
    }

    func testIPadDedicatedBoardYieldsArrowKeysToTheLinkEditor() throws {
        let id = SurroundUITestContract.AccessibilityID.self
        let (app, session) = try openDedicatedGameForKeyboard()
        let board = element(id.gameBoard, in: app)
        app.typeKey("a", modifierFlags: [.command, .option])
        element(id.gameAnalyzeControlBar, in: app)
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String)?.contains("move 184,") == true })

        let frame = board.frame
        app.typeKey("o", modifierFlags: [.command])
        let field = app.textFields["game.link.input"].firstMatch
        XCTAssertTrue(field.exists(within: 8))
        XCTAssertTrue((frame.minX...frame.maxX).contains(field.frame.midX),
                      "The editor must be in the same Split View pane as the board")
        field.typeText("ab")
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeText("c")
        app.typeKey(.leftArrow, modifierFlags: [.command])
        app.typeText("d")
        app.typeKey(.rightArrow, modifierFlags: [.command])
        app.typeText("e")
        XCTAssertEqual(field.value as? String, "dacbe")
        keepScreenshot("Dedicated board yields arrows to the game link", in: app)

        tap(app.buttons["Cancel"].firstMatch, description: "Close the link editor", in: app)
        XCTAssertTrue(pollUntil(timeout: 5) { !field.exists })
        XCTAssertTrue((board.value as? String)?.contains("move 184,") == true)
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(pollUntil(timeout: 5) { (board.value as? String)?.contains("move 185,") == true })
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 10) { !self.sceneProbe(for: session, in: app).exists })
    }

    func testIPadBackFromRulesKeepsTheDetachedChallenge() throws {
        let id = SurroundUITestContract.AccessibilityID.self
        let (app, session) = try openDedicatedGameForKeyboard()
        tap(id.profileBannerAvatarEntry(797_416), in: app, matching: .button)
        element(id.profileLoaded, in: app)
        tap(id.profileChallenge, in: app)

        let form = element(id.screenCustomGame, in: app, matching: .scrollView)
        let rules = app.buttons["Advanced rules settings"].firstMatch
        XCTAssertTrue(rules.exists(within: 8))
        for _ in 0..<4 where !rules.isHittable { form.swipeUp() }
        tap(rules, description: "Open advanced rules in the challenge", in: app)
        let bar = app.navigationBars["Advanced rules settings"].firstMatch
        XCTAssertTrue(bar.exists(within: 8))
        tap(app.buttons["AGA"].firstMatch, description: "Choose AGA rules", in: app)
        app.typeKey("[", modifierFlags: [.command])
        let selected = form.buttons.matching(NSPredicate(
            format: "label == %@ OR label BEGINSWITH %@", "AGA", "AGA "
        )).firstMatch
        XCTAssertTrue(pollUntil(timeout: 8) { !bar.exists && form.exists && selected.exists },
                      "Back should close just the picker and keep the edited challenge")
        keepScreenshot("Detached challenge after keyboard Back", in: app)
        app.typeKey("w", modifierFlags: [.command])
        XCTAssertTrue(pollUntil(timeout: 10) { !self.sceneProbe(for: session, in: app).exists })
    }
    #endif

    /// A link to a game of yours leaves the game you watch in Public games
    /// open in its tab, and Back from each leads to its own list.
    func testTheGameInAnotherTabStaysOpenAfterALink() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("iOS only: it hands a link over through the iOS system; on the Mac, links are checked by hand.")
        #else
        let app = launchApp(orientation: UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft)
        let id = SurroundUITestContract.AccessibilityID.self
        let ownGameID = SurroundUITestContract.fixtureGameID

        selectMainNavigation(id.navigationPublicGames, in: app)
        element(id.screenPublicGames, in: app)
        let prefix = String(id.publicGame(0).dropLast())   // publicGame(_:) ends with the game's id
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
        XCTAssertTrue(card.exists(within: 10), "Public games lists the fixture's public game.")
        let watchedGameID = try XCTUnwrap(Int(card.identifier.dropFirst(prefix.count)))
        tap(card, description: "Open the public game", in: app)
        element(id.gameDetail(watchedGameID), in: app)

        XCUIDevice.shared.system.open(URL(string: "surround://home/\(ownGameID)")!)
        element(id.gameDetail(ownGameID), in: app)
        keepScreenshot("Your game, by a link from another tab", in: app)
        tapBackFromGame(to: "Active games", in: app)
        element(id.screenHome, in: app)

        selectMainNavigation(id.navigationPublicGames, in: app)
        let watched = element(id.gameDetail(watchedGameID), in: app)
        XCTAssertTrue(pollUntil(timeout: 10) { watched.isHittable }, "Public games still shows the watched game.")
        // Where SwiftUI's TabView draws the tab bar, on an iPhone before iOS
        // 27, the game shows none, and a tab bar that came back would stay.
        var readsTheTabBar = UIDevice.current.userInterfaceIdiom == .phone
        if #available(iOS 27.0, *) { readsTheTabBar = false }
        if readsTheTabBar {
            XCTAssertTrue(pollUntil(timeout: 5) { !tabBarShows(in: app) }, "The watched game shows no tab bar.")
            XCTAssertFalse(pollUntil(timeout: 2) { tabBarShows(in: app) }, "The tab bar stays away.")
        } else if UIDevice.current.userInterfaceIdiom == .phone {
            // From iOS 27 on the app names the tabs itself (DuoTabContainer).
            let tab = app.descendants(matching: .any).matching(identifier: id.navigationPublicGames).firstMatch
            XCTAssertTrue(pollUntil(timeout: 10) { !tab.exists || !tab.isHittable }, "A game hides the tab bar.")
        }
        keepScreenshot("The watched game again", in: app)
        tapBackFromGame(to: "Public live games", in: app)
        element(id.screenPublicGames, in: app)
        if readsTheTabBar {
            XCTAssertTrue(pollUntil(timeout: 5) { tabBarShows(in: app) }, "Public games' list shows the tab bar again.")
        }
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// Settings is a different scene. Both views must change while it is still open.
    func testMacRankSettingUpdatesHomeAndAnOpenGame() {
        typealias Contract = SurroundUITestContract
        let id = Contract.AccessibilityID.self
        let app = launchMac([], size: CGSize(width: 1200, height: 760), language: "en")

        func checkRanks(on player: XCUIElement, in view: String, line: UInt = #line) {
            func text() -> String {
                guard player.exists else { return "" }
                return [player.label, player.title, player.value as? String ?? ""].joined(separator: " ")
            }
            let ranked = "OrbitFox [4k]"
            XCTAssertTrue(pollUntil(timeout: 5) { text().contains(ranked) }, text(), line: line)
            for hidden in [true, false] {
                let settings = openMacSettings(in: app)
                selectMacSettingsTab("Appearance", in: app)
                clickMacSettingsSwitch(element("settings.mac.hideRatings", in: app))
                XCTAssertTrue(pollUntil(timeout: 6) {
                    let current = text()
                    return hidden ? current.contains("OrbitFox") && !current.contains("4k") : current.contains(ranked)
                }, text(), line: line)
                app.typeKey("w", modifierFlags: [.command])
                XCTAssertTrue(pollUntil(timeout: 8) { !settings.exists }, line: line)
                keepWindowScreenshots(view + (hidden ? " with ranks hidden" : " with ranks shown"), in: app)
            }
        }

        let home = element(id.homeGame(Contract.fixtureGameID), in: app, matching: .button)
        checkRanks(on: home, in: "Home")
        click(home, name: "Open the game")
        element(id.gameDetail(Contract.fixtureGameID), in: app)
        let player = element(id.profileBannerAvatarEntry(797_416), in: app, matching: .button)
        checkRanks(on: player, in: "Game")
    }
    #endif
}
