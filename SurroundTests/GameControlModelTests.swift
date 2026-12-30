//
//  GameControlModelTests.swift
//  SurroundTests
//
//  The value Game Detail's Active games slot shows, computed from one input
//  with no state from before it: a pure value, and a window's first read of
//  each Activity state. Also the window's width class and shape, which the
//  control's frames follow; what each form draws, its frames and its drop
//  order; the rail's and the Mac's native states; what a tap and a hold do,
//  with the press timing; and what VoiceOver says.
//

import Combine
import XCTest
import SwiftUI
import UIKit

final class GameControlModelTests: XCTestCase {
    private typealias Model = ActivityModel
    private typealias Context = ActivityModel.GameControlContext

    private func yourMove(_ id: Int, left: TimeInterval = 300) -> Model.LiveGame {
        Model.LiveGame(id: id, isYourMove: true, isClockRunning: true, timeUntilTimeout: left)
    }

    // MARK: The value

    func testTheSlotKeepsTheStateButNotTheClock() {
        let game = yourMove(7, left: 42)
        XCTAssertEqual(GameControlSlot(.chip(game, plusN: 3, hasDot: true)), .chip(gameID: 7, plusN: 3, hasDot: true))
        XCTAssertEqual(GameControlSlot(.gameStarted(game, plusN: 0, hasDot: false)),
                       .gameStarted(gameID: 7, plusN: 0, hasDot: false))
        XCTAssertEqual(GameControlSlot(.gameOverCard(challengeID: 95, plusN: 2)),
                       .gameOverCard(challengeID: 95, plusN: 2))
        XCTAssertEqual(GameControlSlot(.base(plusN: 4)), .base(plusN: 4))
        XCTAssertEqual(GameControlSlot(.dot), .dot)
        XCTAssertEqual(GameControlSlot(.inbox(count: 1)), .inbox(count: 1))

        var ticked = game
        ticked.timeUntilTimeout = 41
        ticked.isInLastByoyomiPeriod = true
        XCTAssertNotEqual(ticked, game)
        XCTAssertEqual(GameControlSlot(.chip(ticked, plusN: 3, hasDot: true)),
                       GameControlSlot(.chip(game, plusN: 3, hasDot: true)),
                       "The clock ticks inside the control, never through the slot.")
    }

    func testTheSlotNeedsOneInputAndNothingFromBefore() {
        var input = Model.Input()
        input.liveGames = [yourMove(1), yourMove(2, left: 100)]
        input.place = .game(id: 1, isOwnGame: true, isLive: true, isOver: false)
        let first = GameControlSlot(input, context: .home)
        XCTAssertEqual(first, .chip(gameID: 2, plusN: 0, hasDot: false))

        var switched = input
        switched.place = .game(id: 2, isOwnGame: true, isLive: true, isOver: false)
        XCTAssertEqual(GameControlSlot(switched, context: .home), .chip(gameID: 1, plusN: 0, hasDot: false),
                       "After an in-place switch the next read has the new game's slot.")
        XCTAssertEqual(GameControlSlot(input, context: .home), first, "Nothing carries over between reads.")
        XCTAssertEqual(GameControlSlot(input, context: Context(isZen: true)), first, "Zen keeps only the chip.")
        XCTAssertNil(GameControlSlot(Model.Input(), context: .home), "A root screen has no slot.")
    }

    func testAHiddenChallengeLeavesTheControlsPlusN() {
        var input = Model.Input()
        input.liveGames = [yourMove(1), yourMove(2, left: 100)]
        input.challengesReceived = [Model.Challenge(id: 5, isLive: true), Model.Challenge(id: 6, isLive: false)]
        input.place = .game(id: 90, isOwnGame: true, isLive: false, isOver: false)
        XCTAssertEqual(GameControlSlot(input, context: .home), .chip(gameID: 2, plusN: 3, hasDot: false))
        XCTAssertEqual(GameControlSlot(input.hiding(["challenge-5"]), context: .home),
                       .chip(gameID: 2, plusN: 2, hasDot: false),
                       "A challenge rejected in the popover leaves +N at once, before OGS's next update.")
    }

    // MARK: A conversation's control

    func testAConversationsSlotShowsTheGameThatNeedsYouWithNothingBeyondIt() {
        var input = Model.Input()
        input.liveGames = [yourMove(1, left: 200), yourMove(2, left: 100)]
        input.challengesReceived = [Model.Challenge(id: 5, isLive: true)]
        input.place = .conversation
        XCTAssertEqual(GameControlSlot(conversation: input), .chip(gameID: 2, plusN: 0, hasDot: false),
                       "Least time first, with no +N and no dot.")

        input.liveGames.append(Model.LiveGame(id: 7, isYourMove: false))
        input.startedGames = [7: 1_000]
        input.now = 1_005
        XCTAssertEqual(GameControlSlot(conversation: input), .gameStarted(gameID: 7, plusN: 0, hasDot: false))

        input.liveGames = [Model.LiveGame(id: 3, isYourMove: false)]
        input.startedGames = [:]
        XCTAssertNil(GameControlSlot(conversation: input), "Nothing shows unless a live game needs you.")

        input.liveGames = [yourMove(1)]
        input.place = .root(isMessagesTab: true)
        XCTAssertNil(GameControlSlot(conversation: input), "Only a conversation's input gives the slot.")
    }

    func testEachItemRoleHasItsOwnIdentifier() {
        typealias ID = SurroundUITestContract.AccessibilityID
        XCTAssertEqual(GameControlItemRole.activeGames.accessibilityIdentifier, ID.gameActiveGamesButton)
        XCTAssertEqual(GameControlItemRole.zen.accessibilityIdentifier, ID.gameZenControl)
        XCTAssertEqual(GameControlItemRole.conversation.accessibilityIdentifier, "messages.conversation.gameControl")
        XCTAssertEqual(Set(GameControlItemRole.allCases.map(\.accessibilityIdentifier)).count,
                       GameControlItemRole.allCases.count, "A journey for one control never passes against another.")
        XCTAssertFalse(GameControlItemRole.activeGames.isTapOnly, "The slot's item holds for its popover.")
        XCTAssertTrue(GameControlItemRole.zen.isTapOnly)
        XCTAssertTrue(GameControlItemRole.conversation.isTapOnly, "A conversation's control has no hold and no popover.")
    }

    /// One row for each line of where a conversation shows the game that
    /// needs you, from the window's size classes, the Duo's vertical toolbar
    /// and the platform alone.
    func testAConversationsControlGoesWhereItsWindowSays() {
        typealias Placement = ConversationGameControlPlacement
        func place(pane: Bool = false, activity: Bool = false, vertical: Bool = false,
                   compactWidth: Bool, compactHeight: Bool, catalyst: Bool = false) -> Placement {
            Placement(.init(isPane: pane, isInActivityStack: activity, isVerticalToolbar: vertical,
                            isCompactWidth: compactWidth, isCompactHeight: compactHeight, isCatalyst: catalyst))
        }
        // Pushed with a horizontal bar in compact width and regular height: a
        // phone in portrait, or a compact iPad window.
        XCTAssertEqual(place(compactWidth: true, compactHeight: false), .barIcon)
        // Pushed with a horizontal bar elsewhere: an iPhone in landscape, a
        // Max in landscape, an iPad in regular width.
        XCTAssertEqual(place(compactWidth: true, compactHeight: true), .barChip)
        XCTAssertEqual(place(compactWidth: false, compactHeight: true), .barChip)
        XCTAssertEqual(place(compactWidth: false, compactHeight: false), .barChip)
        // Pushed with the Duo's vertical toolbar: Closed upright, Book and Open.
        XCTAssertEqual(place(vertical: true, compactWidth: true, compactHeight: false), .railIcon)
        XCTAssertEqual(place(vertical: true, compactWidth: false, compactHeight: false), .railIcon)
        // Messages' side pane with a horizontal bar: an iPad, a phone's two
        // columns in landscape.
        XCTAssertEqual(place(pane: true, compactWidth: false, compactHeight: false), .headingChip)
        XCTAssertEqual(place(pane: true, compactWidth: true, compactHeight: true), .headingChip)
        XCTAssertEqual(place(pane: true, compactWidth: false, compactHeight: true), .headingChip)
        // Messages' side pane on the Duo's wide poses, with a vertical toolbar.
        XCTAssertEqual(place(pane: true, vertical: true, compactWidth: false, compactHeight: false), .railIcon)
        // Any conversation on the closed Duo turned sideways: compact both
        // ways, with a vertical bar edge.
        XCTAssertEqual(place(pane: true, vertical: true, compactWidth: true, compactHeight: true), .none)
        XCTAssertEqual(place(vertical: true, compactWidth: true, compactHeight: true), .none)
        // The Mac: pushed from a profile, and Messages' two columns.
        XCTAssertEqual(place(compactWidth: false, compactHeight: false, catalyst: true), .macToolbarIcon)
        XCTAssertEqual(place(pane: true, compactWidth: false, compactHeight: false, catalyst: true), .headingChip)
        XCTAssertEqual(Placement(.init(isPane: true, isCompactWidth: false, isCompactHeight: false,
                                       isCatalyst: true, macPaneFitsChip: false)), .macToolbarIcon)
        // Inside Activity's own stack, whatever the window.
        for pane in [false, true] {
            for vertical in [false, true] {
                for compactWidth in [false, true] {
                    for compactHeight in [false, true] {
                        for catalyst in [false, true] {
                            XCTAssertEqual(place(pane: pane, activity: true, vertical: vertical,
                                                 compactWidth: compactWidth, compactHeight: compactHeight,
                                                 catalyst: catalyst), .none,
                                           "\(pane) \(vertical) \(compactWidth) \(compactHeight) \(catalyst)")
                        }
                    }
                }
            }
        }
        // Each place's form: the chip draws in the top bar's, the icons are
        // native items, whose labels carry no time.
        XCTAssertNil(Placement.none.form)
        XCTAssertEqual(Placement.barChip.form, .topBar)
        XCTAssertEqual(Placement.headingChip.form, .topBar)
        XCTAssertEqual(Placement.barIcon.form, .narrowTopBar)
        XCTAssertEqual(Placement.railIcon.form, .rail)
        XCTAssertEqual(Placement.macToolbarIcon.form, .mac)
        for placement in [Placement.barIcon, .railIcon, .macToolbarIcon] {
            XCTAssertEqual(placement.form?.isNative, true, "\(placement)")
        }
        for slot in [GameControlSlot.chip(gameID: 7, plusN: 0, hasDot: false), .gameStarted(gameID: 8, plusN: 0, hasDot: false)] {
            XCTAssertEqual(GameControlNativeItem(slot, allowsPicker: false), GameControlNativeItem(icon: .grid, badge: .count(1)),
                           "\(slot): the grid icon with a badge of 1")
        }
    }

    // MARK: The window

    private typealias WindowClass = GameControlWindowClass
    private typealias WidthClass = GameControlWindowClass.WidthClass

    func testTheWidthClassesChangeAt375And390And402Points() {
        XCTAssertEqual(WidthClass(width: 320), .floor, "Display Zoom's narrowest phone")
        XCTAssertEqual(WidthClass(width: 374.5), .floor, "Below 375 pt")
        XCTAssertEqual(WidthClass(width: 375), .narrow, "The iPhone SE and the narrowest iPad window")
        XCTAssertEqual(WidthClass(width: 389.5), .narrow, "Below 390 pt")
        XCTAssertEqual(WidthClass(width: 390), .standard, "390 pt itself, as the iPhone 16e")
        XCTAssertEqual(WidthClass(width: 393), .standard, "The iPhone 16")
        XCTAssertEqual(WidthClass(width: 401.5), .standard, "Below 402 pt")
        XCTAssertEqual(WidthClass(width: 402), .wide, "402 pt itself, as the iPhone 17 Pro")
        XCTAssertEqual(WidthClass(width: 1366), .wide)
        XCTAssertEqual(WidthClass.allCases, [.floor, .narrow, .standard, .wide],
                       "The classes go from narrowest to widest.")
        XCTAssertLessThan(WidthClass.floor, .narrow)
        XCTAssertLessThan(WidthClass.narrow, .standard)
        XCTAssertLessThan(WidthClass.standard, .wide)
    }

    func testEachClassRunsFromItsMinimumToTheNextOne() {
        let classes = WidthClass.allCases
        let minimums = classes.map(\.minimumWidth)
        XCTAssertEqual(minimums.first, 0, "Every width has a class.")
        XCTAssertEqual(minimums, minimums.sorted(), "Declared narrowest first.")
        XCTAssertEqual(Set(minimums).count, minimums.count, "No two classes start at one width.")
        for widthClass in classes {
            XCTAssertEqual(WidthClass(width: widthClass.minimumWidth), widthClass, "\(widthClass) starts at its minimum.")
        }
        for (narrower, wider) in zip(classes, classes.dropFirst()) {
            XCTAssertEqual(WidthClass(width: wider.minimumWidth - 0.5), narrower,
                           "Just under \(wider)'s minimum is still \(narrower).")
        }
    }

    func testTheShapeIsLandscapeOnlyWhenTheWindowIsWiderThanTall() {
        XCTAssertEqual(WindowClass(windowSize: CGSize(width: 402, height: 874)),
                       WindowClass(widthClass: .wide, shape: .portrait))
        XCTAssertEqual(WindowClass(windowSize: CGSize(width: 874, height: 402)),
                       WindowClass(widthClass: .wide, shape: .landscape))
        XCTAssertEqual(WindowClass(windowSize: CGSize(width: 390, height: 844)),
                       WindowClass(widthClass: .standard, shape: .portrait))
        XCTAssertEqual(WindowClass(windowSize: CGSize(width: 320, height: 568)),
                       WindowClass(widthClass: .floor, shape: .portrait))
        XCTAssertEqual(WindowClass(windowSize: CGSize(width: 568, height: 320)),
                       WindowClass(widthClass: .wide, shape: .landscape), "Turned, the same window is wide enough.")
        XCTAssertEqual(WindowClass(windowSize: CGSize(width: 375, height: 548)),
                       WindowClass(widthClass: .narrow, shape: .portrait))
        XCTAssertEqual(WindowClass(windowSize: CGSize(width: 600, height: 600)).shape, .portrait,
                       "A square window isn't landscape-shaped.")
    }

    func testAResizeWithinAClassAndShapeKeepsTheValue() {
        let standardPhones = [CGSize(width: 390, height: 844), CGSize(width: 393, height: 852)]
        let widePhones = [CGSize(width: 402, height: 874), CGSize(width: 440, height: 956)]
        XCTAssertTrue(standardPhones.allSatisfy { WindowClass(windowSize: $0) == WindowClass(widthClass: .standard,
                                                                                               shape: .portrait) },
                      "Only a resize across a boundary, or a turn, gives the root a new value to publish.")
        XCTAssertTrue(widePhones.allSatisfy { WindowClass(windowSize: $0) == WindowClass(widthClass: .wide,
                                                                                           shape: .portrait) })
        let turned = (standardPhones + widePhones).map { WindowClass(windowSize: CGSize(width: $0.height,
                                                                                         height: $0.width)) }
        XCTAssertTrue(turned.allSatisfy { $0 == WindowClass(widthClass: .wide, shape: .landscape) })
    }

    func testAFullSizeTopBarLacksRoomForTheChipOnlyWhereTheStatusBarSharesItsRow() {
        func fits(_ width: CGFloat, _ height: CGFloat, regular: Bool = true, phone: Bool = false) -> Bool {
            WindowClass(windowSize: CGSize(width: width, height: height), isRegularWidth: regular,
                        isPhone: phone).topBarFitsChip
        }
        // The windows measured with the chip beside three modes.
        XCTAssertFalse(fits(669, 951, phone: true),
                       "The Duo in its tall poses: the status bar takes the row's end, and Zen and Options went to More")
        XCTAssertTrue(fits(668, 741), "iPadOS 27's narrowest regular window, its window controls in the row")
        XCTAssertTrue(fits(671, 741), "iPadOS 26's narrowest regular window")
        XCTAssertTrue(fits(715, 915), "Stage Manager's narrowest regular window on iPadOS 18")
        XCTAssertTrue(fits(834, 1210))
        XCTAssertTrue(fits(1210, 834))
        XCTAssertTrue(fits(744, 1133), "An iPad mini in portrait")
        XCTAssertTrue(fits(956, 440, phone: true), "A Max iPhone in landscape, whose status bar hides")
        XCTAssertTrue(fits(402, 874, regular: false, phone: true), "A compact window shows no full-size top bar")
        XCTAssertTrue(fits(375, 548, regular: false))
        XCTAssertTrue(WindowClass(windowSize: CGSize(width: 669, height: 951)).topBarFitsChip,
                      "Without a size class the window counts as compact")

        // The row's need against what the window leaves it.
        let need = WindowClass.topBarRowForChip, share = WindowClass.statusBarShareOfTopBarRow
        XCTAssertTrue(fits(need, need + 100))
        XCTAssertFalse(fits(need - 0.5, need + 100))
        XCTAssertTrue(fits(need + share, need + share + 100, phone: true), "A tall phone window with room beside the status bar")
        XCTAssertFalse(fits(need + share - 0.5, need + share + 100, phone: true))
        XCTAssertTrue(fits(need + share - 0.5, need, phone: true), "Turned wider than tall, the status bar leaves the row")
    }

    // MARK: What each form draws

    private typealias Drawing = GameControlDrawing
    private let wide = GameControlWindowClass(widthClass: .wide, shape: .portrait)
    private let standard = GameControlWindowClass(widthClass: .standard, shape: .portrait)
    private let narrow = GameControlWindowClass(widthClass: .narrow, shape: .portrait)
    private let floor = GameControlWindowClass(widthClass: .floor, shape: .portrait)

    private func drawing(_ slot: GameControlSlot, _ form: GameControlForm, _ windowClass: GameControlWindowClass? = nil,
                         modes: Int = 2, size: UIContentSizeCategory = .large, allowsPicker: Bool = true,
                         hasCountdown: Bool = true, suddenDeath: Bool = false) throws -> Drawing {
        try XCTUnwrap(Drawing(slot, form: form, windowClass: windowClass, modeCount: modes, sizeCategory: size,
                              allowsPicker: allowsPicker, hasCountdown: hasCountdown, isSuddenDeath: suddenDeath),
                      "\(slot) in \(form)")
    }

    func testTheBottomBarDrawsEachStatesParts() throws {
        let chip = try drawing(.chip(gameID: 7, plusN: 3, hasDot: true), .bottomBar, standard)
        XCTAssertEqual(chip.parts, [.opponent, .hourglass, .clock, .plusN])
        XCTAssertEqual(chip.dropOrder, [.hourglass, .plusN, .opponent], "The hourglass drops first, then +N; the opponent last.")
        XCTAssertEqual(chip.plusN, 3)
        XCTAssertTrue(chip.hasDot, "The dot at the top trailing corner while a challenge or message waits.")
        XCTAssertFalse(chip.isSuddenDeath)

        let suddenDeath = try drawing(.chip(gameID: 7, plusN: 3, hasDot: false), .bottomBar, standard, suddenDeath: true)
        XCTAssertEqual(suddenDeath.parts, [.opponent, .suddenDeathMark, .clock], "The mark in the hourglass's place, and no +N.")
        XCTAssertEqual(suddenDeath.dropOrder, [.opponent], "The mark and the clock never drop; the opponent goes last.")
        XCTAssertEqual(suddenDeath.plusN, 0)
        XCTAssertTrue(suddenDeath.isSuddenDeath)

        let noCountdown = try drawing(.chip(gameID: 7, plusN: 3, hasDot: false), .bottomBar, standard, hasCountdown: false)
        XCTAssertEqual(noCountdown.parts, [.opponent, .hourglass, .plusN], "The hourglass alone, which stays.")
        XCTAssertEqual(noCountdown.dropOrder, [.plusN])
        XCTAssertEqual(try drawing(.chip(gameID: 7, plusN: 0, hasDot: false), .bottomBar).parts,
                       [.opponent, .hourglass, .clock], "No capsule at 0.")

        let started = try drawing(.gameStarted(gameID: 8, plusN: 2, hasDot: true), .bottomBar)
        XCTAssertEqual(started.parts, [.opponent, .plusN])
        XCTAssertEqual(started.dropOrder, [.plusN])
        XCTAssertTrue(started.hasDot)
        XCTAssertEqual(try drawing(.gameOverCard(challengeID: 9, plusN: 2), .bottomBar).parts, [.tile, .plusN])
        XCTAssertEqual(try drawing(.base(plusN: 0), .bottomBar).parts, [.icon(.grid)])
        XCTAssertEqual(try drawing(.base(plusN: 3), .bottomBar).parts, [.icon(.grid), .plusN])
        XCTAssertEqual(try drawing(.inbox(count: 3), .bottomBar).parts, [.icon(.inbox), .plusN])
        XCTAssertEqual(try drawing(.inbox(count: 3), .bottomBar).plusN, 3, "The inbox draws its count as +N.")
        let dot = try drawing(.dot, .bottomBar)
        XCTAssertEqual(dot.parts, [.icon(.grid)])
        XCTAssertTrue(dot.hasDot)
        XCTAssertEqual(try drawing(.dot, .bottomBar, allowsPicker: false).parts, [.icon(.inbox)],
                       "Where there is no picker, the dot is on the inbox glyph.")
    }

    func testTopBarsDrawTheChipWithoutItsCount() throws {
        let chip = try drawing(.chip(gameID: 7, plusN: 3, hasDot: true), .topBar, standard)
        XCTAssertEqual(chip.parts, [.opponent, .hourglass, .clock])
        XCTAssertEqual(chip.dropOrder, [.hourglass, .opponent], "The hourglass drops first, then the opponent.")
        XCTAssertEqual(chip.plusN, 0)
        XCTAssertFalse(chip.hasDot)
        let suddenDeath = try drawing(.chip(gameID: 7, plusN: 3, hasDot: false), .topBar, suddenDeath: true)
        XCTAssertEqual(suddenDeath.parts, [.opponent, .suddenDeathMark, .clock])
        XCTAssertEqual(suddenDeath.dropOrder, [.opponent], "The glyph may push the opponent out; the clock and the glyph stay.")
        XCTAssertEqual(try drawing(.chip(gameID: 7, plusN: 0, hasDot: false), .topBar, hasCountdown: false).dropOrder, [])
        let started = try drawing(.gameStarted(gameID: 8, plusN: 2, hasDot: true), .topBar)
        XCTAssertEqual(started.parts, [.opponent], "The opponent alone.")
        XCTAssertFalse(started.hasDot)
        XCTAssertEqual(try drawing(.gameOverCard(challengeID: 9, plusN: 2), .topBar).parts, [.tile])
        XCTAssertEqual(try drawing(.base(plusN: 3), .topBar).parts, [.icon(.grid), .plusN])
        XCTAssertEqual(try drawing(.inbox(count: 3), .topBar).parts, [.icon(.inbox), .plusN])
        XCTAssertTrue(try drawing(.dot, .topBar).hasDot)
        for form in [GameControlForm.rail, .mac, .narrowTopBar] {
            XCTAssertNil(Drawing(.base(plusN: 3), form: form, windowClass: standard, modeCount: 2, sizeCategory: .large,
                             allowsPicker: true),
                         "\(form) draws the system's item, not a custom view.")
        }
    }

    func testEachFormHasFixedFramesPerStateAndWindowClass() throws {
        let chipStates: [GameControlSlot] = [.chip(gameID: 7, plusN: 3, hasDot: false),
                                             .gameStarted(gameID: 8, plusN: 3, hasDot: false),
                                             .gameOverCard(challengeID: 9, plusN: 3)]
        for slot in chipStates {
            for modes in [2, 3] {
                XCTAssertEqual(try drawing(slot, .bottomBar, nil, modes: modes).frame.width, 160, "\(slot): nil gives the full frame")
                XCTAssertEqual(try drawing(slot, .bottomBar, standard, modes: modes).frame.width, 160, "\(slot)")
                XCTAssertEqual(try drawing(slot, .bottomBar, wide, modes: modes).frame.width, 160, "\(slot)")
                XCTAssertEqual(try drawing(slot, .bottomBar, floor, modes: modes).frame.width, 44, "\(slot): the floor")
                for windowClass in [nil, floor, narrow, standard, wide] {
                    XCTAssertEqual(try drawing(slot, .topBar, windowClass, modes: modes).frame.width, 96, "\(slot)")
                }
            }
            XCTAssertEqual(try drawing(slot, .bottomBar, narrow, modes: 3).frame.width, 120, "\(slot) beside three modes")
            XCTAssertEqual(try drawing(slot, .bottomBar, narrow, modes: 2).frame.width, 160, "\(slot) beside two modes")
        }
        for form in [GameControlForm.bottomBar, .topBar] {
            XCTAssertEqual(try drawing(.base(plusN: 0), form, standard).frame.width, 44)
            XCTAssertEqual(try drawing(.base(plusN: 3), form, standard).frame.width, 84)
            XCTAssertEqual(try drawing(.base(plusN: 3), form, narrow, modes: 3).frame.width, 84)
            XCTAssertEqual(try drawing(.inbox(count: 3), form, standard).frame.width, 84)
            XCTAssertEqual(try drawing(.dot, form, standard).frame.width, 44)
        }
        XCTAssertEqual(try drawing(.base(plusN: 3), .bottomBar, floor).frame.width, 44)
        XCTAssertEqual(try drawing(.base(plusN: 3), .topBar, floor).frame.width, 84, "Top bars have no floor.")
        let heights = Set(try chipStates.map { try drawing($0, .topBar).frame.height })
        XCTAssertEqual(heights, [44])
    }

    func testNoFrameDependsOnTheClock() throws {
        for form in [GameControlForm.bottomBar, .topBar] {
            for windowClass in [nil, floor, narrow, standard, wide] {
                for modes in [2, 3] {
                    let frames = Set(try [(true, false), (true, true), (false, false)].map { countdown, suddenDeath in
                        try drawing(.chip(gameID: 7, plusN: 3, hasDot: false), form, windowClass, modes: modes,
                                    hasCountdown: countdown, suddenDeath: suddenDeath).frame.width
                    })
                    XCTAssertEqual(frames.count, 1, "\(form) \(String(describing: windowClass)) \(modes): \(frames)")
                }
            }
        }
    }

    /// Above the default text size the bar's own items grow, and a 390 pt
    /// bar on iOS 27 keeps wider side insets: beside three modes the chip
    /// then narrows in a window from 390 pt to 402 pt as well. From 402 pt,
    /// beside two modes and in top bars it keeps its frame at every size.
    func testAboveTheDefaultTextSizeTheChipNarrowsBesideThreeModesBelow402Points() throws {
        XCTAssertEqual(GameControlDrawing.narrowsFromTextSize, .extraLarge,
                       "At 390 pt on iOS 27.2 the full chip fits at the default size and folds the bar from XL.")
        let sizes: [UIContentSizeCategory] = [
            .extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge, .extraExtraExtraLarge,
            .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge, .accessibilityExtraExtraLarge,
            .accessibilityExtraExtraExtraLarge,
        ]
        let chipStates: [GameControlSlot] = [.chip(gameID: 7, plusN: 3, hasDot: false),
                                             .gameStarted(gameID: 8, plusN: 3, hasDot: false),
                                             .gameOverCard(challengeID: 9, plusN: 3)]
        for slot in chipStates {
            for size in sizes {
                let large = size >= GameControlDrawing.narrowsFromTextSize
                let name = "\(slot) at \(size.rawValue)"
                XCTAssertEqual(try drawing(slot, .bottomBar, standard, modes: 3, size: size).frame.width,
                               large ? 120 : 160, "\(name) beside three modes from 390 pt")
                XCTAssertEqual(try drawing(slot, .bottomBar, standard, modes: 2, size: size).frame.width, 160,
                               "\(name) beside two modes")
                XCTAssertEqual(try drawing(slot, .bottomBar, wide, modes: 3, size: size).frame.width, 160,
                               "\(name) from 402 pt")
                XCTAssertEqual(try drawing(slot, .bottomBar, narrow, modes: 3, size: size).frame.width, 120,
                               "\(name) from 375 pt")
                XCTAssertEqual(try drawing(slot, .bottomBar, floor, modes: 3, size: size).frame.width, 44,
                               "\(name) below 375 pt")
                XCTAssertEqual(try drawing(slot, .bottomBar, nil, modes: 3, size: size).frame.width, 160,
                               "\(name) before the root has measured the window")
                XCTAssertEqual(try drawing(slot, .topBar, standard, modes: 3, size: size).frame.width, 96, name)
                XCTAssertEqual(GameControlDrawing.narrowsBesideModes(.standard, modeCount: 3, sizeCategory: size), large,
                               name)
            }
            XCTAssertEqual(try drawing(slot, .bottomBar, standard, modes: 3, size: .unspecified).frame.width, 160,
                           "An unknown text size counts as the default one.")
        }
        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            XCTAssertEqual(try drawing(.base(plusN: 0), .bottomBar, standard, modes: 3, size: size).frame.width, 44)
            XCTAssertEqual(try drawing(.base(plusN: 3), .bottomBar, standard, modes: 3, size: size).frame.width, 84)
            XCTAssertEqual(try drawing(.inbox(count: 3), .bottomBar, standard, modes: 3, size: size).frame.width, 84)
            XCTAssertEqual(try drawing(.dot, .bottomBar, standard, modes: 3, size: size).frame.width, 44)
        }
    }

    func testTheFloorShowsTheBaseIconAloneWithTheDot() throws {
        let chip = try drawing(.chip(gameID: 7, plusN: 3, hasDot: true), .bottomBar, floor, modes: 3)
        XCTAssertEqual(chip.parts, [.icon(.grid)], "Whatever the mode count")
        XCTAssertEqual(chip.dropOrder, [])
        XCTAssertEqual(chip.plusN, 0, "No +N; the popover carries the rest.")
        XCTAssertTrue(chip.hasDot, "The dot where it applies")
        let suddenDeath = try drawing(.chip(gameID: 7, plusN: 0, hasDot: false), .bottomBar, floor, suddenDeath: true)
        XCTAssertEqual(suddenDeath.parts, [.icon(.grid)])
        XCTAssertFalse(suddenDeath.isSuddenDeath, "No chip, so no outline.")
        XCTAssertFalse(try drawing(.base(plusN: 3), .bottomBar, floor).hasDot)
        XCTAssertEqual(try drawing(.inbox(count: 3), .bottomBar, floor).parts, [.icon(.inbox)])
        XCTAssertEqual(try drawing(.dot, .bottomBar, floor, allowsPicker: false).parts, [.icon(.inbox)])
        XCTAssertTrue(GameControlForm.bottomBar.showsIconAlone(in: floor))
        XCTAssertFalse(GameControlForm.bottomBar.showsIconAlone(in: narrow))
        XCTAssertFalse(GameControlForm.bottomBar.showsIconAlone(in: nil))
        XCTAssertFalse(GameControlForm.topBar.showsIconAlone(in: floor))
    }

    // MARK: The drop order

    private let unpadded = GameControlChipSpacing(leading: 0, trailing: 0, between: 0, beforeClock: 0)

    private func widths(_ clock: CGFloat, plusN: CGFloat = 30) -> (GameControlPart) -> CGFloat {
        { part in
            switch part {
            case .opponent, .tile: 28
            case .icon: 24
            case .hourglass: 14
            case .suddenDeathMark: 26
            case .clock: clock
            case .plusN: plusN
            }
        }
    }

    func testLowerPartsDropUntilTheRestFits() throws {
        // Unpadded: the opponent 28, the hourglass 14 and +N 30, around the clock.
        let chip = try drawing(.chip(gameID: 7, plusN: 3, hasDot: false), .bottomBar, standard)
        XCTAssertEqual(chip.fit(spacing: unpadded, width: widths(44)).parts, [.opponent, .hourglass, .clock, .plusN])
        XCTAssertEqual(chip.fit(spacing: unpadded, width: widths(100)).parts, [.opponent, .clock, .plusN],
                       "172 of 160: the hourglass goes first.")
        XCTAssertEqual(chip.fit(spacing: unpadded, width: widths(110)).parts, [.opponent, .clock],
                       "Then +N, and the hourglass doesn't come back into the room +N leaves.")
        XCTAssertEqual(chip.fit(spacing: unpadded, width: widths(110)).width, 138)
        XCTAssertEqual(chip.fit(spacing: unpadded, width: widths(140)).parts, [.clock],
                       "The opponent goes last, for a clock wider than any the chip shows.")

        let narrowChip = try drawing(.chip(gameID: 7, plusN: 3, hasDot: false), .bottomBar, narrow, modes: 3)
        XCTAssertEqual(narrowChip.fit(spacing: unpadded, width: widths(44)).parts, [.opponent, .hourglass, .clock, .plusN])
        XCTAssertEqual(narrowChip.fit(spacing: unpadded, width: widths(50)).parts, [.opponent, .clock, .plusN])
        XCTAssertEqual(narrowChip.fit(spacing: unpadded, width: widths(70)).parts, [.opponent, .clock])

        let topChip = try drawing(.chip(gameID: 7, plusN: 3, hasDot: false), .topBar)
        XCTAssertEqual(topChip.fit(spacing: unpadded, width: widths(54)).parts, [.opponent, .hourglass, .clock])
        XCTAssertEqual(topChip.fit(spacing: unpadded, width: widths(60)).parts, [.opponent, .clock])
        XCTAssertEqual(topChip.fit(spacing: unpadded, width: widths(70)).parts, [.clock])

        let base = try drawing(.base(plusN: 3), .bottomBar)
        XCTAssertEqual(base.fit(spacing: unpadded, width: widths(0, plusN: 60)).parts, [.icon(.grid), .plusN], "84 of 84")
        XCTAssertEqual(base.fit(spacing: unpadded, width: widths(0, plusN: 61)).parts, [.icon(.grid)], "+N gives way.")
    }

    func testTheClockAndTheMarkNeverDropAndAnOverflowIsReported() throws {
        let suddenDeath = try drawing(.chip(gameID: 7, plusN: 3, hasDot: false), .bottomBar, narrow, modes: 3,
                                      suddenDeath: true)
        let fits = suddenDeath.fit(spacing: unpadded, width: widths(66))
        XCTAssertEqual(fits.parts, [.opponent, .suddenDeathMark, .clock], "120 of 120")
        XCTAssertTrue(fits.fits)
        let wider = suddenDeath.fit(spacing: unpadded, width: widths(67))
        XCTAssertEqual(wider.parts, [.suddenDeathMark, .clock], "A clock wider than any in sudden death: the opponent gives way.")
        XCTAssertTrue(wider.fits)
        let topBar = try drawing(.chip(gameID: 7, plusN: 0, hasDot: false), .topBar, suddenDeath: true)
        let overflows = topBar.fit(spacing: unpadded, width: widths(80))
        XCTAssertEqual(overflows.parts, [.suddenDeathMark, .clock], "Nothing that never drops goes, and nothing truncates.")
        XCTAssertFalse(overflows.fits)
        XCTAssertEqual(overflows.width, 106)
    }

    func testSpacingJoinsTheClockToItsHourglassOrMark() {
        let spacing = GameControlChipSpacing(leading: 5, trailing: 5, between: 4, beforeClock: 2)
        let width = widths(44)
        XCTAssertEqual(spacing.width(of: [.opponent, .hourglass, .clock, .plusN], width), 5 + 28 + 4 + 14 + 2 + 44 + 4 + 30 + 5)
        XCTAssertEqual(spacing.width(of: [.opponent, .clock], width), 5 + 28 + 4 + 44 + 5)
        XCTAssertEqual(spacing.width(of: [.suddenDeathMark, .clock], width), 5 + 26 + 2 + 44 + 5)
        XCTAssertEqual(spacing.width(of: [], width), 0)
    }

    func testTheOpponentsStoneStaysClearOfTheNextPart() {
        // The stone's ring reaches past the avatar into the gap every bar
        // keeps after it, so it never touches the next part.
        for spacing in [GameControlChipSpacing.bottomBar, .topBar] {
            XCTAssertLessThan(GameControlChipMetrics.stoneReach.width, spacing.between)
        }
    }

    // MARK: The clock and the mark

    func testTheClockIsDigitsOnly() {
        let cases: [(TimeInterval, String, String)] = [
            (42, "00:42", "00:00"), (0, "00:00", "00:00"), (-5, "00:00", "00:00"), (61.9, "01:01", "00:00"),
            (3599, "59:59", "00:00"), (3600, "1:00:00", "0:00:00"), (5400, "1:30:00", "0:00:00"),
            (35999, "9:59:59", "0:00:00"), (36000, "10:00:00", "00:00:00"), (45000, "12:30:00", "00:00:00"),
            (.nan, "00:00", "00:00"), (.infinity, "00:00", "00:00"),
        ]
        for (timeLeft, text, sample) in cases {
            let clock = GameControlClock(timeLeft: timeLeft)
            XCTAssertEqual(clock.text, text, "\(timeLeft)")
            XCTAssertEqual(clock.widestSample, sample, "\(timeLeft)")
            XCTAssertEqual(clock.widestSample.count, clock.text.count)
        }
        XCTAssertEqual(GameControlClock(timeLeft: 42.9).seconds, 42, "Truncated, as Home's chip reads it")
    }

    func testTheMarkIsTheLanguagesTextWhereItFitsItsSlot() {
        XCTAssertEqual(GameControlSuddenDeathMark(bottomBar: "SD"), .text("SD"))
        XCTAssertEqual(GameControlSuddenDeathMark(bottomBar: "MS"), .text("MS"))
        XCTAssertEqual(GameControlSuddenDeathMark(bottomBar: "残1回"), .glyph)
        XCTAssertEqual(GameControlSuddenDeathMark(bottomBar: "最后一次读秒"), .glyph)
        XCTAssertEqual(GameControlSuddenDeathMark(bottomBar: ""), .glyph)
        XCTAssertEqual(GameControlSuddenDeathMark.drawn(in: .topBar), .glyph, "Top bars always draw the glyph.")
        XCTAssertEqual(GameControlSuddenDeathMark.drawn(in: .bottomBar), .text("SD"), "The app's own SD, in English here")
    }

    // MARK: The native forms

    func testTheRailAndTheMacFollowTheirPlacement() {
        XCTAssertEqual(GameControlForm(.bottomBar, isCatalyst: false), .bottomBar)
        XCTAssertEqual(GameControlForm(.topBar, isCatalyst: false), .topBar)
        XCTAssertEqual(GameControlForm(.rail, isCatalyst: false), .rail)
        XCTAssertEqual(GameControlForm(.topBar, isCatalyst: true), .mac, "The Mac is always wide and always native.")
        XCTAssertEqual([GameControlForm.bottomBar, .topBar, .rail, .mac].map(\.isNative), [false, false, true, true])
    }

    func testAWideWindowsTopBarWithoutRoomForTheChipShowsTheNativeItem() {
        let duoTall = WindowClass(windowSize: CGSize(width: 669, height: 951), isRegularWidth: true, isPhone: true)
        let iPadWindow = WindowClass(windowSize: CGSize(width: 671, height: 741), isRegularWidth: true, isPhone: false)
        XCTAssertEqual(GameControlForm(.wideTopBar, isCatalyst: false, windowClass: duoTall), .narrowTopBar)
        XCTAssertTrue(GameControlForm.narrowTopBar.isNative)
        XCTAssertEqual(GameControlForm(.wideTopBar, isCatalyst: false, windowClass: iPadWindow), .topBar)
        XCTAssertEqual(GameControlForm(.wideTopBar, isCatalyst: false, windowClass: nil), .topBar,
                       "Before the root has measured its window, the chip, as the full frames")
        XCTAssertEqual(GameControlForm(.compactTopBar, isCatalyst: false, windowClass: duoTall), .topBar,
                       "Compact landscape's bar always has room")
        XCTAssertEqual(GameControlForm(.bottomBar, isCatalyst: false, windowClass: duoTall), .bottomBar)
        XCTAssertEqual(GameControlForm(.compactRail, isCatalyst: false, windowClass: duoTall), .rail)
        XCTAssertEqual(GameControlForm(.wideRail, isCatalyst: false, windowClass: duoTall), .rail)
        XCTAssertEqual(GameControlForm(.wideTopBar, isCatalyst: true, windowClass: duoTall), .mac)
        XCTAssertEqual(GameControlForm(.wideTopBar, isCatalyst: true, windowClass: iPadWindow), .mac)
    }

    func testTheNativeItemsShowTheSystemsIconAndCount() {
        typealias Item = GameControlNativeItem
        XCTAssertEqual(Item(.chip(gameID: 7, plusN: 2, hasDot: true), allowsPicker: true),
                       Item(icon: .grid, badge: .count(3)), "The chip's game and +N")
        XCTAssertEqual(Item(.gameStarted(gameID: 8, plusN: 0, hasDot: false), allowsPicker: true),
                       Item(icon: .grid, badge: .count(1)))
        XCTAssertEqual(Item(.gameOverCard(challengeID: 9, plusN: 2), allowsPicker: false),
                       Item(icon: .grid, badge: .count(3)))
        XCTAssertEqual(Item(.base(plusN: 0), allowsPicker: true), Item(icon: .grid, badge: .none))
        XCTAssertEqual(Item(.base(plusN: 3), allowsPicker: true), Item(icon: .grid, badge: .count(3)))
        XCTAssertEqual(Item(.dot, allowsPicker: true), Item(icon: .grid, badge: .dot), "An empty-text badge: a red dot")
        XCTAssertEqual(Item(.dot, allowsPicker: false), Item(icon: .inbox, badge: .dot))
        XCTAssertEqual(Item(.inbox(count: 3), allowsPicker: false), Item(icon: .inbox, badge: .count(3)))
        XCTAssertNil(Item(nil, allowsPicker: true), "The slot hides, on the Duo's wide rail too.")
        let zen = ActivityModel.gameControl(zenInput(), context: Context(isZen: true)).map(GameControlSlot.init)
        XCTAssertEqual(zen.flatMap { Item($0, allowsPicker: true) }, Item(icon: .grid, badge: .count(1)),
                       "In Zen a badge of 1")
        XCTAssertEqual(GameControlIcon.grid.systemName, "square.grid.2x2")
        XCTAssertEqual(GameControlIcon.inbox.systemName, "tray")
    }

    private func zenInput() -> Model.Input {
        var input = Model.Input()
        input.liveGames = [yourMove(1), yourMove(2, left: 100), yourMove(3, left: 50)]
        input.challengesReceived = [Model.Challenge(id: 5, isLive: true)]
        input.place = .game(id: 1, isOwnGame: true, isLive: true, isOver: false)
        return input
    }

    // MARK: Tap, touch and hold

    private typealias Interaction = GameControlInteraction

    func testATapShowsTheChipsGameAndAHoldOpensThePopover() {
        for form in [GameControlForm.bottomBar, .topBar] {
            let chip = Interaction(.chip(gameID: 7, plusN: 3, hasDot: true), form: form, windowClass: standard)
            XCTAssertEqual(chip.tap, .show(gameID: 7), "\(form)")
            XCTAssertEqual(chip.hold, .openPopover)
            XCTAssertTrue(chip.offersOpenActivity)
            let started = Interaction(.gameStarted(gameID: 8, plusN: 0, hasDot: false), form: form)
            XCTAssertEqual(started.tap, .show(gameID: 8))
            XCTAssertEqual(started.hold, .openPopover)
            XCTAssertTrue(started.offersOpenActivity)
            for slot in [GameControlSlot.gameOverCard(challengeID: 9, plusN: 2), .base(plusN: 3), .dot, .inbox(count: 3)] {
                let interaction = Interaction(slot, form: form)
                XCTAssertEqual(interaction.tap, .openPopover, "\(slot)")
                XCTAssertEqual(interaction.hold, .openPopover, "\(slot)")
                XCTAssertFalse(interaction.offersOpenActivity, "\(slot): a tap already opens it")
            }
        }
    }

    func testTheNativeItemsAndTheFloorOpenThePopoverOnATap() {
        for form in [GameControlForm.rail, .mac, .narrowTopBar] {
            for slot in [GameControlSlot.chip(gameID: 7, plusN: 0, hasDot: false), .gameStarted(gameID: 8, plusN: 0, hasDot: false),
                         .gameOverCard(challengeID: 9, plusN: 0), .base(plusN: 0), .dot, .inbox(count: 1)] {
                let interaction = Interaction(slot, form: form)
                XCTAssertEqual(interaction.tap, .openPopover, "\(form) \(slot)")
                XCTAssertEqual(interaction.hold, .none, "\(form): a native item takes no hold")
                XCTAssertFalse(interaction.offersOpenActivity)
            }
        }
        let floorChip = Interaction(.chip(gameID: 7, plusN: 3, hasDot: false), form: .bottomBar, windowClass: floor)
        XCTAssertEqual(floorChip.tap, .openPopover, "The floor shows no chip, so a tap can't switch to it.")
        XCTAssertEqual(floorChip.hold, .openPopover)
        XCTAssertFalse(floorChip.offersOpenActivity)
    }

    func testInZenATapSwitchesAndNothingElse() {
        for form in [GameControlForm.topBar, .bottomBar, .rail, .mac] {
            let zen = Interaction(.chip(gameID: 7, plusN: 0, hasDot: false), form: form, isZen: true)
            XCTAssertEqual(zen.tap, .show(gameID: 7), "\(form)")
            XCTAssertEqual(zen.hold, .none, "\(form): no popover in Zen")
            XCTAssertFalse(zen.offersOpenActivity)
            XCTAssertEqual(zen.release(after: 0.8, holdFired: false), .none, "\(form)")
        }
    }

    /// A conversation's control acts as Zen's: a tap shows the game, the
    /// one that started included, and a hold does nothing.
    func testAConversationsControlOnlyShowsItsGame() {
        let role = GameControlItemRole.conversation
        for form in [GameControlForm.topBar, .narrowTopBar, .rail, .mac] {
            for (slot, gameID) in [(GameControlSlot.chip(gameID: 7, plusN: 0, hasDot: false), 7),
                                   (.gameStarted(gameID: 8, plusN: 0, hasDot: false), 8)] {
                let interaction = Interaction(slot, form: form, isZen: role.isTapOnly)
                XCTAssertEqual(interaction.tap, .show(gameID: gameID), "\(form) \(slot)")
                XCTAssertEqual(interaction.hold, .none, "\(form) \(slot): no popover")
                XCTAssertFalse(interaction.offersOpenActivity)
                XCTAssertEqual(interaction.release(after: 0.8, holdFired: false), .none, "\(form) \(slot)")
            }
        }
    }

    func testAReleaseHalfASecondAfterThePressNeverSwitches() {
        XCTAssertEqual(Interaction.holdDuration, 0.5)
        let chip = Interaction(.chip(gameID: 7, plusN: 3, hasDot: false), form: .bottomBar)
        XCTAssertEqual(chip.release(after: 0.1, holdFired: false), .show(gameID: 7), "A tap switches.")
        XCTAssertEqual(chip.release(after: 0.49, holdFired: false), .show(gameID: 7))
        XCTAssertEqual(chip.release(after: 0.5, holdFired: false), .openPopover,
                       "A hold that something else took opens the popover, as a hold would.")
        XCTAssertEqual(chip.release(after: 3, holdFired: false), .openPopover)
        XCTAssertEqual(chip.release(after: 1, holdFired: true), .none, "The hold already opened it.")
        XCTAssertEqual(chip.release(after: 0.3, holdFired: true), .none)
        let started = Interaction(.gameStarted(gameID: 8, plusN: 0, hasDot: false), form: .topBar)
        XCTAssertEqual(started.release(after: 0.2, holdFired: false), .show(gameID: 8))
        XCTAssertEqual(started.release(after: 0.6, holdFired: false), .openPopover)
        let base = Interaction(.base(plusN: 3), form: .bottomBar)
        XCTAssertEqual(base.release(after: 0.2, holdFired: false), .openPopover)
        XCTAssertEqual(base.release(after: 1, holdFired: false), .openPopover)
        XCTAssertEqual(base.release(after: 1, holdFired: true), .none)
        for duration in stride(from: 0.5, through: 5, by: 0.25) {
            for slot in [GameControlSlot.chip(gameID: 7, plusN: 0, hasDot: true), .gameStarted(gameID: 8, plusN: 1, hasDot: false)] {
                for form in [GameControlForm.bottomBar, .topBar] {
                    for held in [false, true] {
                        if case .show = Interaction(slot, form: form).release(after: duration, holdFired: held) {
                            XCTFail("\(slot) in \(form) switched after \(duration) s")
                        }
                    }
                }
            }
        }
    }

    /// A finger whose touch the test moves.
    private final class Finger: UITouch {
        private var time: TimeInterval
        private var state = UITouch.Phase.began

        init(at time: TimeInterval) { self.time = time }

        override var timestamp: TimeInterval { time }
        override var phase: UITouch.Phase { state }

        /// Rests on the screen, or shifts a little.
        func stays(at time: TimeInterval, _ phase: UITouch.Phase) {
            self.time = time
            state = phase
        }

        func leaves(at time: TimeInterval, _ phase: UITouch.Phase = .ended) {
            self.time = time
            state = phase
        }

        /// A pointer's next click.
        func comesDownAgain(at time: TimeInterval) {
            self.time = time
            state = .began
        }
    }

    /// A press on the chip, whose frames and main-queue turns the test runs.
    private final class Press {
        private var frame = [() -> Void]()
        private var turn = [() -> Void]()
        private(set) lazy var press = GameControlPress(nextFrame: { [unowned self] in self.frame.append($0) },
                                                       nextTurn: { [unowned self] in self.turn.append($0) })
        /// How often a hold opened the popover.
        private(set) var holds = 0

        /// The next frame, its touches handled.
        func nextFrame() {
            let work = frame
            frame = []
            work.forEach { $0() }
        }

        /// The main queue's next turn.
        func nextTurn() {
            let work = turn
            turn = []
            work.forEach { $0() }
        }

        /// SwiftUI's long press fires.
        func longPress() {
            press.hold { [unowned self] in self.holds += 1 }
        }

        /// What the chip does for a release now.
        func release() -> GameControlAction {
            let release = press.release()
            return Interaction(.chip(gameID: 7, plusN: 0, hasDot: false), form: .bottomBar)
                .release(after: release.duration, holdFired: release.holdFired)
        }
    }

    /// The touch says how long the finger was down, however late the app
    /// handles it. In a busy app everything then comes at once, in this order
    /// or another: SwiftUI's long press fires by the app's clock, for a quick
    /// tap too, the press hears that the finger has left, and the button
    /// releases. The release alone judges such a press.
    func testAPressLastsAsLongAsItsFingerIsDown() {
        enum Step { case longPress, lift, end, release }
        let orders: [[Step]] = [
            [.lift, .end, .release],
            [.lift, .release, .end],
            [.longPress, .lift, .end, .release],
            [.lift, .end, .longPress, .release],
            [.lift, .end, .release, .longPress],
            [.lift, .release, .longPress, .end],
        ]
        for (duration, action) in [(0.1, GameControlAction.show(gameID: 7)), (0.49, .show(gameID: 7)),
                                   (0.5, .openPopover), (3, .openPopover)] {
            for (order, frameIsFirst) in orders.flatMap({ [($0, true), ($0, false)] }) {
                let chip = Press(), finger = Finger(at: 1_000)
                chip.press.begin(finger)
                for step in order {
                    switch step {
                    case .longPress: chip.longPress()
                    case .lift: finger.leaves(at: 1_000 + duration)
                    case .end: chip.press.end(finger)
                    case .release: XCTAssertEqual(chip.release(), action, "\(duration) s, \(order)")
                    }
                }
                if frameIsFirst { chip.nextFrame() }
                chip.nextTurn()
                chip.nextFrame()
                XCTAssertEqual(chip.holds, 0, "No hold after the release, \(duration) s, \(order)")
            }
        }
    }

    /// If the finger still rests in the next frame after SwiftUI's long press
    /// fired, the press is a hold: the popover opens, and the release does
    /// nothing more. A press that ends off the item gets no release, and
    /// nothing of it reaches the next press, which has no finger here.
    func testAPressEndsWithItsFinger() {
        let chip = Press()
        // A finger that rests may shift a little.
        for (holds, phase) in [(1, UITouch.Phase.began), (2, .moved), (3, .stationary)] {
            let hold = Finger(at: 1_000)
            chip.press.begin(hold)
            hold.stays(at: 1_000.4, phase)
            chip.longPress()
            chip.nextTurn()
            XCTAssertEqual(chip.holds, holds - 1, "The finger may have left: its lift can wait for the next frame.")
            hold.stays(at: 1_000.51, phase)
            chip.nextFrame()
            XCTAssertEqual(chip.holds, holds, "phase \(phase.rawValue)")
            hold.leaves(at: 1_003)
            chip.press.end(hold)
            XCTAssertEqual(chip.release(), .none, "Released on the item, the hold's own release does nothing more.")
            chip.nextTurn()
        }

        for (holds, phase) in [(true, UITouch.Phase.ended), (false, .ended), (true, .cancelled), (false, .cancelled)] {
            let finger = Finger(at: 1_010)
            chip.press.begin(finger)
            if holds {
                chip.longPress()
                chip.nextFrame()
            }
            finger.leaves(at: 1_011, phase)
            chip.press.end(finger)
            chip.nextTurn()
            XCTAssertEqual(chip.release(), .show(gameID: 7),
                           "A release without a finger is a tap: a hold before it \(holds), phase \(phase.rawValue)")
        }

        // The popover closes while the finger that opened it still rests, and
        // while one rests that hasn't held yet.
        let resting = Finger(at: 1_020)
        chip.press.begin(resting)
        chip.longPress()
        chip.nextFrame()
        chip.press.popoverClosed()
        resting.leaves(at: 1_022)
        chip.press.end(resting)
        XCTAssertEqual(chip.release(), .none, "The hold's own release does nothing more, whatever closed the popover.")
        chip.nextTurn()
        let early = Finger(at: 1_030)
        chip.press.begin(early)
        chip.press.popoverClosed()
        early.leaves(at: 1_031)
        chip.press.end(early)
        XCTAssertEqual(chip.release(), .openPopover, "The closing leaves a finger's press alone.")
        chip.nextTurn()

        // A hold whose finger the press never saw opens the popover at once,
        // and ends with its release or as the popover closes.
        for closes in [false, true] {
            let holds = chip.holds
            chip.longPress()
            XCTAssertEqual(chip.holds, holds + 1)
            if closes { chip.press.popoverClosed() } else { XCTAssertEqual(chip.release(), .none) }
            chip.nextTurn()
            XCTAssertEqual(chip.release(), .show(gameID: 7), "The next release is its own, the popover closed \(closes).")
        }
    }

    func testOneFingerNeverTakesAnothersPress() {
        let chip = Press()
        // The next finger is down before the turn that ends the last one, and
        // before the frame in which the last one's long press would hold.
        let last = Finger(at: 1_000), next = Finger(at: 1_000.3)
        chip.press.begin(last)
        chip.longPress()
        last.leaves(at: 1_000.1)
        chip.press.end(last)
        XCTAssertEqual(chip.release(), .show(gameID: 7))
        chip.press.begin(next)
        chip.nextTurn()
        chip.nextFrame()
        XCTAssertEqual(chip.holds, 0, "The next finger hasn't held.")
        next.leaves(at: 1_001)
        chip.press.end(next)
        XCTAssertEqual(chip.release(), .openPopover, "The last finger's end leaves the next one's press alone.")
        chip.nextTurn()

        // A busy app hears of a hold that ends off the item and of the next
        // finger in one turn, or never hears that the hold's finger left.
        for (phase, isHeard) in [(UITouch.Phase.ended, true), (.ended, false), (.cancelled, true), (.cancelled, false)] {
            let hold = Finger(at: 1_005), tap = Finger(at: 1_006.1)
            chip.press.begin(hold)
            chip.longPress()
            chip.nextFrame()
            hold.leaves(at: 1_006, phase)
            if isHeard { chip.press.end(hold) }
            chip.press.begin(tap)
            tap.leaves(at: 1_006.2)
            chip.press.end(tap)
            XCTAssertEqual(chip.release(), .show(gameID: 7),
                           "The next finger's press is its own: phase \(phase.rawValue), heard \(isHeard)")
            chip.nextTurn()
        }

        // The same goes for a pointer's two clicks that share one touch.
        let pointer = Finger(at: 1_007), holds = chip.holds
        chip.press.begin(pointer)
        chip.longPress()
        pointer.leaves(at: 1_007.2)
        chip.press.end(pointer)
        pointer.comesDownAgain(at: 1_007.4)
        chip.press.begin(pointer)
        chip.nextTurn()
        chip.nextFrame()
        XCTAssertEqual(chip.holds, holds, "The second click hasn't held.")
        pointer.leaves(at: 1_008.4)
        chip.press.end(pointer)
        XCTAssertEqual(chip.release(), .openPopover, "The second click was held for a second.")
        chip.nextTurn()

        // Its next click can also land off the item, where the press hears
        // nothing of it. In a busy app that click can come before the frame in
        // which the last one's long press would hold. The button has released
        // by then; a later release would still count the last one's time.
        for isBeforeTheRelease in [false, true] {
            let pointer = Finger(at: 1_009), holds = chip.holds
            chip.press.begin(pointer)
            chip.longPress()
            pointer.leaves(at: 1_009.2)
            chip.press.end(pointer)
            if isBeforeTheRelease { pointer.comesDownAgain(at: 1_009.9) }
            XCTAssertEqual(chip.release(), .show(gameID: 7), "The click on the chip was quick.")
            if !isBeforeTheRelease { pointer.comesDownAgain(at: 1_009.9) }
            chip.nextFrame()
            XCTAssertEqual(chip.holds, holds, "The click elsewhere doesn't hold the chip.")
            chip.nextTurn()
        }

        // A second finger taps beside the one that holds.
        let first = Finger(at: 1_010), second = Finger(at: 1_010.2)
        chip.press.begin(first)
        chip.press.begin(second)
        second.leaves(at: 1_010.3)
        chip.press.end(second)
        chip.nextTurn()
        first.leaves(at: 1_010.6)
        XCTAssertEqual(chip.release(), .openPopover, "The first finger was down for 0.6 seconds.")
    }

    /// The recognizer passes the finger on and leaves its touch to the
    /// button and the bar.
    func testTheRecognizerOnlyTellsThePressOfItsFinger() {
        let chip = Press(), event = UIEvent()
        let recognizer = GameControlFingerRecognizer(press: chip.press)
        XCTAssertFalse(recognizer.cancelsTouchesInView)
        XCTAssertFalse(recognizer.delaysTouchesBegan)
        XCTAssertFalse(recognizer.delaysTouchesEnded)
        let other = UITapGestureRecognizer()
        XCTAssertFalse(recognizer.canPrevent(other))
        XCTAssertFalse(recognizer.canBePrevented(by: other), "It sees the finger's end after the hold recognized.")

        let finger = Finger(at: 1_000)
        recognizer.touchesBegan([finger], with: event)
        XCTAssertEqual(recognizer.state, .possible)
        finger.leaves(at: 1_001)
        recognizer.touchesEnded([finger], with: event)
        XCTAssertEqual(chip.release(), .openPopover, "The press knows when the finger came down.")
        chip.nextTurn()

        // The press hears of the end, whichever it is.
        for phase in [UITouch.Phase.ended, .cancelled] {
            let recognizer = GameControlFingerRecognizer(press: chip.press), finger = Finger(at: 1_010)
            recognizer.touchesBegan([finger], with: event)
            finger.leaves(at: 1_011, phase)
            if phase == .ended {
                recognizer.touchesEnded([finger], with: event)
            } else {
                recognizer.touchesCancelled([finger], with: event)
            }
            chip.nextTurn()
            XCTAssertEqual(chip.release(), .show(gameID: 7), "Nothing of the press is left, phase \(phase.rawValue).")
            // From iOS 26 on, the state changes only for the touches that
            // UIKit itself delivers.
            if #unavailable(iOS 26.0) { XCTAssertEqual(recognizer.state, .failed) }
        }
    }

    // MARK: VoiceOver

    private typealias Spoken = GameControlAccessibility
    private let english = Locale(identifier: "en_US")

    func testTheTimeIsSpokenInFullUnits() {
        XCTAssertEqual(Spoken.spokenDuration(42, locale: english), "42 seconds")
        XCTAssertEqual(Spoken.spokenDuration(1, locale: english), "1 second")
        XCTAssertEqual(Spoken.spokenDuration(0, locale: english), "0 seconds")
        XCTAssertEqual(Spoken.spokenDuration(61.9, locale: english), "1 minute, 1 second", "Truncated as the digits are")
        XCTAssertEqual(Spoken.spokenDuration(3600, locale: english), "1 hour")
        XCTAssertEqual(Spoken.spokenDuration(5400, locale: english), "1 hour, 30 minutes")
        XCTAssertEqual(Spoken.spokenDuration(45000, locale: english), "12 hours, 30 minutes")
    }

    func testVoiceOverSaysTheDrawnStates() {
        let chip = Spoken(.chip(gameID: 7, plusN: 3, hasDot: false), form: .bottomBar, name: "HarborMist",
                          timeLeft: 42, locale: english)
        XCTAssertEqual(chip, Spoken(label: "HarborMist, your move in your live game, 42 seconds left",
                                    value: "3 more in Activity", hint: "Switches to that game.",
                                    updatesFrequently: true, offersOpenActivity: true))
        XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 0, hasDot: false), form: .topBar, name: "HarborMist",
                              timeLeft: 8, isSuddenDeath: true, locale: english).label,
                       "HarborMist, your move in your live game, sudden death, 8 seconds left")
        XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 0, hasDot: true), form: .bottomBar, name: "HarborMist",
                              timeLeft: 42, locale: english).value, "New activity waiting")
        XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 2, hasDot: true), form: .bottomBar, name: "HarborMist",
                              timeLeft: 42, locale: english).value, "2 more in Activity, New activity waiting")
        XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 1, hasDot: false), form: .bottomBar, name: "HarborMist",
                              timeLeft: 5400, locale: english),
                       Spoken(label: "HarborMist, your move in your live game, 1 hour, 30 minutes left",
                              value: "1 more in Activity", hint: "Switches to that game.",
                              updatesFrequently: true, offersOpenActivity: true))
        XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 0, hasDot: false), form: .bottomBar, name: "HarborMist",
                              locale: english),
                       Spoken(label: "HarborMist, your move in your live game", value: nil,
                              hint: "Switches to that game.", updatesFrequently: false, offersOpenActivity: true),
                       "Without a countdown")
        XCTAssertEqual(Spoken(.gameStarted(gameID: 8, plusN: 3, hasDot: false), form: .bottomBar, name: "CedarWave",
                              timeLeft: 42, locale: english),
                       Spoken(label: "Game started with CedarWave", value: "3 more in Activity", hint: "Opens that game.",
                              updatesFrequently: false, offersOpenActivity: true))
        XCTAssertEqual(Spoken(.gameOverCard(challengeID: 9, plusN: 2), form: .bottomBar, name: "OrbitFox", locale: english),
                       Spoken(label: "Challenge from OrbitFox", value: "2 more waiting", hint: "Opens Activity.",
                              updatesFrequently: false, offersOpenActivity: false))
        XCTAssertNil(Spoken(.gameOverCard(challengeID: 9, plusN: 0), form: .topBar, name: "OrbitFox").value)
        XCTAssertEqual(Spoken(.base(plusN: 3), form: .bottomBar),
                       Spoken(label: "Active games", value: "3 waiting", hint: nil,
                              updatesFrequently: false, offersOpenActivity: false))
        XCTAssertEqual(Spoken(.base(plusN: 0), form: .topBar).label, "Active games",
                       "The base keeps the label journeys find it by.")
        XCTAssertNil(Spoken(.base(plusN: 0), form: .topBar).value)
        XCTAssertEqual(Spoken(.dot, form: .bottomBar),
                       Spoken(label: "Active games", value: "New activity waiting", hint: nil,
                              updatesFrequently: false, offersOpenActivity: false))
        XCTAssertEqual(Spoken(.dot, form: .bottomBar, allowsPicker: false).label, "Activity")
        XCTAssertEqual(Spoken(.inbox(count: 3), form: .topBar),
                       Spoken(label: "Activity", value: "3 waiting", hint: nil,
                              updatesFrequently: false, offersOpenActivity: false))
        XCTAssertEqual(Spoken(.inbox(count: 1), form: .bottomBar).value, "1 waiting")
        XCTAssertEqual(Spoken.openActivity, "Open Activity")
    }

    func testVoiceOverInZenSaysTheChipWithoutAValue() {
        XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 0, hasDot: false), form: .topBar, isZen: true,
                              name: "HarborMist", timeLeft: 42, locale: english),
                       Spoken(label: "HarborMist, your move in your live game, 42 seconds left", value: nil,
                              hint: "Switches to that game.", updatesFrequently: true, offersOpenActivity: false))
        XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 0, hasDot: false), form: .mac, isZen: true,
                              name: "HarborMist", timeLeft: 42, locale: english),
                       Spoken(label: "HarborMist, your move in your live game", value: nil,
                              hint: "Switches to that game.", updatesFrequently: false, offersOpenActivity: false),
                       "The Mac's Zen item: no time in a native label")
    }

    /// A conversation's control is spoken as Zen's chip, and a game that
    /// started elsewhere says that a tap opens it.
    func testVoiceOverSaysAConversationsControlAsZensChip() {
        let isZen = GameControlItemRole.conversation.isTapOnly
        XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 0, hasDot: false), form: .topBar, isZen: isZen,
                              allowsPicker: false, name: "HarborMist", timeLeft: 42, locale: english),
                       Spoken(label: "HarborMist, your move in your live game, 42 seconds left", value: nil,
                              hint: "Switches to that game.", updatesFrequently: true, offersOpenActivity: false))
        XCTAssertEqual(Spoken(.gameStarted(gameID: 8, plusN: 0, hasDot: false), form: .topBar, isZen: isZen,
                              allowsPicker: false, name: "CedarWave", locale: english),
                       Spoken(label: "Game started with CedarWave", value: nil, hint: "Opens that game.",
                              updatesFrequently: false, offersOpenActivity: false))
        for form in [GameControlForm.narrowTopBar, .rail, .mac] {
            XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 0, hasDot: false), form: form, isZen: isZen,
                                  allowsPicker: false, name: "HarborMist", timeLeft: 42, locale: english),
                           Spoken(label: "HarborMist, your move in your live game", value: nil,
                                  hint: "Switches to that game.", updatesFrequently: false, offersOpenActivity: false),
                           "\(form): no time in a native label")
            XCTAssertEqual(Spoken(.gameStarted(gameID: 8, plusN: 0, hasDot: false), form: form, isZen: isZen,
                                  allowsPicker: false, name: "CedarWave", locale: english),
                           Spoken(label: "Game started with CedarWave", value: nil, hint: "Opens that game.",
                                  updatesFrequently: false, offersOpenActivity: false), "\(form)")
        }
    }

    /// A Game Detail that a stack keeps under another screen, or one in
    /// another tab, announces no started game. On screen it announces the
    /// started game its control shows, and nothing else.
    func testOnlyAGameDetailOnScreenAnnouncesAStartedGame() {
        typealias OnScreen = GameControlOnScreen
        let started = GameControlSlot.gameStarted(gameID: 8, plusN: 2, hasDot: true)
        XCTAssertEqual(OnScreen.startedGameToAnnounce(started, isOnScreen: true), 8)
        XCTAssertNil(OnScreen.startedGameToAnnounce(started, isOnScreen: false), "Off screen it says nothing.")
        let others: [GameControlSlot?] = [.chip(gameID: 7, plusN: 0, hasDot: false), .gameOverCard(challengeID: 9, plusN: 0),
                                          .base(plusN: 1), .dot, .inbox(count: 2), nil]
        for slot in others {
            XCTAssertNil(OnScreen.startedGameToAnnounce(slot, isOnScreen: true), "\(String(describing: slot))")
            XCTAssertNil(OnScreen.startedGameToAnnounce(slot, isOnScreen: false), "\(String(describing: slot))")
        }
    }

    /// The native items' hint, which their button applies, says that a tap
    /// opens Activity in every state, an inbox at 0 too, as Zen's native item
    /// says that a tap switches.
    func testTheNativeItemsHintThatATapOpensActivity() {
        let slots: [GameControlSlot] = [.chip(gameID: 7, plusN: 2, hasDot: true), .gameStarted(gameID: 8, plusN: 0, hasDot: false),
                                        .gameOverCard(challengeID: 9, plusN: 1), .base(plusN: 0), .base(plusN: 3), .dot,
                                        .inbox(count: 0), .inbox(count: 3)]
        for form in [GameControlForm.rail, .mac, .narrowTopBar] {
            for slot in slots {
                for allowsPicker in [true, false] {
                    XCTAssertEqual(Spoken(slot, form: form, allowsPicker: allowsPicker, name: "HarborMist").hint,
                                   "Opens Activity.", "\(form) \(slot) \(allowsPicker)")
                }
            }
            XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 0, hasDot: false), form: form, isZen: true, name: "HarborMist").hint,
                           "Switches to that game.", "\(form) in Zen")
        }
    }

    func testTheNativeLabelCarriesTheCountButNoTime() {
        for form in [GameControlForm.rail, .mac, .narrowTopBar] {
            let chip = Spoken(.chip(gameID: 7, plusN: 2, hasDot: false), form: form, name: "HarborMist",
                              timeLeft: 42, locale: english)
            XCTAssertEqual(chip, Spoken(label: "HarborMist, your move in your live game, 2 more in Activity", value: nil,
                                        hint: "Opens Activity.", updatesFrequently: false, offersOpenActivity: false))
            XCTAssertEqual(Spoken(.chip(gameID: 7, plusN: 2, hasDot: false), form: form, name: "HarborMist",
                                  timeLeft: 41, locale: english), chip, "\(form): a tick never relabels it")
            XCTAssertEqual(Spoken(.gameStarted(gameID: 8, plusN: 0, hasDot: false), form: form, name: "CedarWave").label,
                           "Game started with CedarWave")
            XCTAssertEqual(Spoken(.gameOverCard(challengeID: 9, plusN: 2), form: form, name: "OrbitFox").label,
                           "Challenge from OrbitFox, 2 more waiting")
            XCTAssertEqual(Spoken(.base(plusN: 3), form: form).label, "Active games, 3 waiting")
            XCTAssertEqual(Spoken(.dot, form: form).label, "Active games, New activity waiting")
            XCTAssertEqual(Spoken(.inbox(count: 3), form: form, allowsPicker: false).label, "Activity, 3 waiting")
            XCTAssertEqual(Spoken(.base(plusN: 0), form: form).hint, "Opens Activity.")
        }
        let floorChip = Spoken(.chip(gameID: 7, plusN: 3, hasDot: true), form: .bottomBar, windowClass: floor,
                               name: "HarborMist", timeLeft: 42, locale: english)
        XCTAssertEqual(floorChip, Spoken(label: "HarborMist, your move in your live game, 3 more in Activity, New activity waiting",
                                         value: nil, hint: "Opens Activity.", updatesFrequently: false,
                                         offersOpenActivity: false), "The floor shows the icon alone, as the native items do.")
    }

    // MARK: Zen in compact layouts

    func testCompactLandscapeZenPutsTheCircleUnderExitWhereTheChipWouldReachOverTheBoard() {
        typealias Corner = GameControlZenCorner
        func corner(_ size: CGSize, trailingInset: CGFloat = 0, verticalToolbar: Bool = false) -> Corner {
            let plan = GameDetailLayoutPlan(size: size, compact: true, zen: true, analyze: false, chat: false,
                                            hidesBoard: false, keyboard: false, accessibility: false,
                                            foldsClock: false, usesVerticalToolbar: verticalToolbar)
            return Corner(column: size.width - plan[.board].maxX, trailingInset: trailingInset)
        }
        // The Zen layouts measured, where the platter lay over the board's
        // corner (by 96 pt in Duo Closed landscape and 21.5 pt on the SE),
        // and where it cleared the board.
        XCTAssertEqual(corner(CGSize(width: 678, height: 466), verticalToolbar: true), .circle(showsCountdown: true),
                       "Duo Closed landscape: a 78 pt column holds the 76 pt button")
        XCTAssertEqual(corner(CGSize(width: 667, height: 375)), .circle(showsCountdown: true),
                       "The iPhone SE in landscape: a 154 pt column")
        XCTAssertEqual(corner(CGSize(width: 750, height: 402), trailingInset: 62), .barChip,
                       "The iPhone 17 Pro in landscape: 182 pt beside the board and 62 beyond the content")

        XCTAssertEqual(Corner(column: Corner.barChipRoom, trailingInset: 0), .barChip)
        XCTAssertEqual(Corner(column: Corner.barChipRoom - 62, trailingInset: 62), .barChip,
                       "The bar puts the platter beyond the content beside a Dynamic Island")
        XCTAssertEqual(Corner(column: Corner.barChipRoom - 0.5, trailingInset: 0), .circle(showsCountdown: true))
        XCTAssertEqual(Corner(column: 76, trailingInset: 0), .circle(showsCountdown: true))
        XCTAssertEqual(Corner(column: 75.5, trailingInset: 100), .circle(showsCountdown: false),
                       "The circle stays inside the content")
        XCTAssertEqual(Corner(column: 44, trailingInset: 0), .circle(showsCountdown: false))
        XCTAssertEqual(Corner(column: 43.5, trailingInset: 0), .noRoom)
        XCTAssertEqual(Corner.width(showsCountdown: true), 76)
        XCTAssertEqual(Corner.width(showsCountdown: false), 44)
    }

    func testAnIPadsCompactZenMovesTheCircleUnderExitWhereBesideItWouldReachOverTheClocks() {
        typealias Corner = GameControlZenCorner
        /// An iPad's compact window, its content from the window's top to
        /// 10 pt above its bottom, with the fixture's 156 pt chips, and Exit
        /// 16 pt from the content's top and 24 from its trailing edge.
        func corner(window: CGSize) -> (corner: Corner?, column: CGFloat, plan: GameDetailLayoutPlan) {
            let size = CGSize(width: window.width, height: window.height - 10)
            let plan = GameDetailLayoutPlan(size: size, compact: true, zen: true, analyze: false, chat: false,
                                            hidesBoard: false, keyboard: false, accessibility: false,
                                            foldsClock: false, zenBoardCenterY: window.height / 2,
                                            narrowChipWidth: 156)
            let column = size.width - plan[.board].maxX
            let exit = CGRect(x: size.width - 24 - 44, y: 16, width: 44, height: 44)
            let corner = Corner(contentExit: exit, countdownBelow: window.width > window.height, width: size.width,
                                column: column, occupied: [plan[.clocks], plan[.board], plan[.actions]])
            return (corner, column, plan)
        }
        // The window measured: barely wider than tall, so the clocks sit above
        // the board, and the circle beside Exit reached over the white clock
        // and the board's top. The 96 pt column under Exit holds it.
        let measured = corner(window: CGSize(width: 524, height: 486))
        XCTAssertEqual(measured.plan[.board], CGRect(x: 96, y: 84, width: 332, height: 332), "As drawn")
        XCTAssertEqual(measured.plan[.clocks], CGRect(x: 102, y: 8, width: 320, height: 68), "As drawn")
        XCTAssertEqual(measured.column, 96)
        XCTAssertEqual(measured.corner, .circle(showsCountdown: true))
        XCTAssertEqual(Corner.columnFrame(showsCountdown: true, width: 524, column: 96, top: 68),
                       CGRect(x: 438, y: 68, width: 76, height: 70), "Clear of the clocks, which end at 422")
        XCTAssertEqual(corner(window: CGSize(width: 486, height: 486)).corner, .circle(showsCountdown: true),
                       "A square window")
        // Wider, the board is centred between columns and the circle stays
        // beside Exit; tall, the board's centring takes the clocks below
        // Exit's band.
        XCTAssertNil(corner(window: CGSize(width: 582, height: 486)).corner)
        XCTAssertNil(corner(window: CGSize(width: 375, height: 800)).corner)
        // A portrait window not much taller than wide keeps its clocks at the
        // top: the circle alone where the column holds it, else none.
        XCTAssertEqual(corner(window: CGSize(width: 486, height: 540)).corner, .circle(showsCountdown: false))
        XCTAssertEqual(corner(window: CGSize(width: 486, height: 600)).corner, .noRoom)

        XCTAssertEqual(Corner.besideExitFrame(CGRect(x: 456, y: 16, width: 44, height: 44), countdownBelow: true),
                       CGRect(x: 378, y: 16, width: 76, height: 70), "2 pt before Exit, as drawn")
        XCTAssertEqual(Corner.besideExitFrame(CGRect(x: 766, y: 16, width: 44, height: 44), countdownBelow: false),
                       CGRect(x: 624, y: 16, width: 124, height: 44), "The circle 18 pt before Exit, as drawn")
    }

    func testAnIPadsHalfScreenZenKeepsTheCircleAloneBesideExitWhereItStaysClearOfTheClocks() {
        typealias Corner = GameControlZenCorner
        /// An iPad window, its content from `top` below the window's top to
        /// `bottom` above its bottom, with the fixture's 156 pt chips, and
        /// Exit 16 pt from the content's top and 24 from its trailing edge.
        func corner(_ width: CGFloat, _ height: CGFloat, top: CGFloat, bottom: CGFloat)
            -> (corner: Corner?, exit: CGRect, plan: GameDetailLayoutPlan) {
            let size = CGSize(width: width, height: height - top - bottom)
            let plan = GameDetailLayoutPlan(size: size, compact: true, zen: true, analyze: false, chat: false,
                                            hidesBoard: false, keyboard: false, accessibility: false,
                                            foldsClock: false, zenBoardCenterY: height / 2 - top,
                                            narrowChipWidth: 156)
            let exit = CGRect(x: width - 24 - 44, y: 16, width: 44, height: 44)
            let corner = Corner(contentExit: exit, countdownBelow: width > height, width: width,
                                column: width - plan[.board].maxX,
                                occupied: [plan[.clocks], plan[.board], plan[.actions]])
            return (corner, exit, plan)
        }
        // Half of an 11-inch iPad in landscape, measured: the clocks sit
        // above the board, the board fills the width, and the circle alone
        // stays beside Exit, 10 pt clear of the white clock.
        let half = corner(600, 834, top: 0, bottom: 20)
        XCTAssertEqual(half.plan[.clocks], CGRect(x: 140, y: 41, width: 320, height: 68), "As drawn")
        XCTAssertEqual(half.plan[.board], CGRect(x: 0, y: 117, width: 600, height: 600), "As drawn")
        XCTAssertEqual(half.corner, .besideExitAlone)
        let circle = Corner.besideExitAloneFrame(half.exit)
        XCTAssertEqual(circle, CGRect(x: 470, y: 16, width: 44, height: 44), "18 pt before Exit, at its top")
        XCTAssertEqual(circle.minX - half.plan[.clocks].maxX, 10)
        // Half of an iPad mini in landscape: within 8 pt of the clock, and
        // no column.
        XCTAssertEqual(corner(561.5, 744, top: 0, bottom: 20).corner, .noRoom)
        // The cramped windows keep the column, which comes first.
        XCTAssertEqual(corner(524, 486, top: 0, bottom: 10).corner, .circle(showsCountdown: true))
        XCTAssertEqual(corner(489, 541, top: 10, bottom: 10).corner, .circle(showsCountdown: false))
        // Portrait halves (11-inch, 13-inch, mini), a landscape third and
        // iPadOS 18.6's narrow Stage Manager window keep the circle and its
        // countdown beside Exit. Wider windows are regular, with the layouts
        // the next test reads.
        let besideExit: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (412, 1210, 0, 20), (511, 1376, 0, 20), (367, 1133, 0, 20), (400, 834, 0, 20), (456, 915, 24, 25),
        ]
        for (width, height, top, bottom) in besideExit {
            XCTAssertNil(corner(width, height, top: top, bottom: bottom).corner, "\(width) × \(height)")
        }
        // The clearance, both ways: 8 pt all round.
        let exit = CGRect(x: 532, y: 16, width: 44, height: 44)
        let lone = Corner.besideExitAloneFrame(exit)
        func clock(endingAt maxX: CGFloat) -> [CGRect] { [CGRect(x: 0, y: 0, width: maxX, height: 100)] }
        XCTAssertEqual(Corner(contentExit: exit, countdownBelow: false, width: 600, column: 0,
                              occupied: clock(endingAt: lone.minX - 8)), .besideExitAlone)
        XCTAssertEqual(Corner(contentExit: exit, countdownBelow: false, width: 600, column: 0,
                              occupied: clock(endingAt: lone.minX - 7.5)), .noRoom)
        XCTAssertEqual(Corner(contentExit: exit, countdownBelow: false, width: 600, column: 44,
                              occupied: clock(endingAt: lone.minX - 7.5)), .circle(showsCountdown: false),
                       "Then the column alone")
    }

    func testAtRegularWidthTheCircleBesideExitClearsTheLayoutTheContentDraws() {
        typealias Corner = GameControlZenCorner
        /// A Zen layout at regular width, as the game's content draws it in a
        /// window whose content runs from `top` below the window's top to
        /// `bottom` above its bottom: the board centred on the window's
        /// middle, the actions' measured labels at `text`, two-line chips
        /// that fit the familiar pair, spacious where no fold crosses the
        /// content, and Exit 16 pt from the content's top and 24 from its
        /// trailing edge, 16 in landscape, where the countdown hangs below.
        func corner(_ window: CGSize, top: CGFloat = 0, bottom: CGFloat, text: DynamicTypeSize = .large,
                    fold: CGRect? = nil) -> (corner: Corner?, exit: CGRect, plan: GameDetailLayoutPlan) {
            let size = CGSize(width: window.width, height: window.height - top - bottom)
            let landscape = window.width > window.height
            #if targetEnvironment(macCatalyst)
            // This fixture reproduces iPad and Duo clock collisions.
            // Catalyst ignores the simulated content-size category.
            // Feed it the iOS body scale, including the app's 1.65 cap.
            let scale: CGFloat = text.isAccessibilitySize ? 1.65 : (text == .xxxLarge ? 23.0 / 17 : 1)
            #else
            let scale = min(UIFontMetrics(forTextStyle: .body).scaledValue(
                for: 1, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(text))
            ), 1.65)
            #endif
            let actions = GameControlRowMetrics(dynamicTypeSize: text, phase: .play,
                                                localizedLabels: ["Pass", "Submit move", "Rematch", "Next (999+)"])
            let plan = GameDetailLayoutPlan(size: size, compact: false, zen: true, analyze: false, chat: false,
                                            hidesBoard: false, keyboard: false, accessibility: text.isAccessibilitySize,
                                            foldsClock: text >= .xxxLarge, clockScale: scale,
                                            actionSize: actions.horizontalSize, actionMetrics: actions,
                                            panelDivision: fold, zenBoardCenterY: window.height / 2 - top,
                                            narrowChipWidth: 156, spaciousNarrowChipWidth: 172)
            let exit = CGRect(x: size.width - (landscape ? 16 : 24) - 44, y: 16, width: 44, height: 44)
            let corner = Corner(contentExit: exit, countdownBelow: landscape, width: size.width,
                                column: size.width - plan[.board].maxX,
                                occupied: [plan[.clocks], plan[.board], plan[.actions]])
            return (corner, exit, plan)
        }
        // An iPad window in portrait under about 900 pt tall puts the
        // clocks at its content's top, where the countdown beside the circle
        // reached over the white clock. The circle stays beside Exit
        // without it, 30 pt clear of the clock.
        let narrow = corner(CGSize(width: 680, height: 760), bottom: 10)
        XCTAssertTrue(narrow.plan.spaciousCompactClocks)
        XCTAssertEqual(narrow.plan[.clocks], CGRect(x: 160, y: 10, width: 360, height: 76))
        XCTAssertEqual(narrow.plan[.board], CGRect(x: 54, y: 94, width: 572, height: 572))
        XCTAssertTrue(Corner.besideExitFrame(narrow.exit, countdownBelow: false).intersects(narrow.plan[.clocks]))
        XCTAssertEqual(narrow.corner, .besideExitAlone)
        XCTAssertEqual(Corner.besideExitAloneFrame(narrow.exit).minX - narrow.plan[.clocks].maxX, 30)
        let wider = corner(CGSize(width: 744, height: 800), bottom: 10)
        XCTAssertEqual(wider.plan[.clocks], CGRect(x: 192, y: 10, width: 360, height: 76))
        XCTAssertTrue(Corner.besideExitFrame(wider.exit, countdownBelow: false).intersects(wider.plan[.clocks]))
        XCTAssertEqual(wider.corner, .besideExitAlone)
        // Taller, the board's centring takes the clocks below Exit's band.
        let taller = corner(CGSize(width: 680, height: 940), bottom: 10)
        XCTAssertEqual(taller.plan[.clocks].minY, 70)
        XCTAssertNil(taller.corner)
        // At the largest text size the clocks cover the circle as well as its
        // countdown in windows 680 to 768 pt wide: the circle never stays
        // beside Exit, and at 680 pt nothing clears them.
        for window in [CGSize(width: 680, height: 760), CGSize(width: 744, height: 800),
                       CGSize(width: 768, height: 880)] {
            let large = corner(window, bottom: 10, text: .accessibility5)
            XCTAssertTrue(Corner.besideExitAloneFrame(large.exit).intersects(large.plan[.clocks]), "\(window)")
            XCTAssertNotNil(large.corner, "\(window)")
            XCTAssertNotEqual(large.corner, .besideExitAlone, "\(window)")
        }
        XCTAssertEqual(corner(CGSize(width: 680, height: 760), bottom: 10, text: .accessibility5).corner, .noRoom)

        // Duo Open tall: 669 × 907 of content, 24 pt below the window's top,
        // with the inactive fold across it, so the chips are the phone's own.
        // At the default text size the clocks sit below Exit's band; from
        // xxxLarge they reach into it, and with no column beside the board
        // nothing clears them.
        let duo = CGSize(width: 669, height: 951)
        let fold = CGRect(x: 0, y: 431.5, width: 669, height: 40)
        let open = corner(duo, top: 24, bottom: 20, fold: fold)
        XCTAssertFalse(open.plan.spaciousCompactClocks)
        XCTAssertEqual(open.plan[.clocks], CGRect(x: 174.5, y: 65, width: 320, height: 68))
        XCTAssertNil(open.corner)
        for text in [DynamicTypeSize.xxxLarge, .accessibility5] {
            let large = corner(duo, top: 24, bottom: 20, text: text, fold: fold)
            XCTAssertLessThan(large.plan[.clocks].minY, large.exit.maxY, "\(text)")
            XCTAssertTrue(Corner.besideExitFrame(large.exit, countdownBelow: false).intersects(large.plan[.clocks]),
                          "\(text)")
            XCTAssertEqual(large.corner, .noRoom, "\(text)")
        }
        XCTAssertEqual(corner(duo, top: 24, bottom: 20).corner, .besideExitAlone,
                       "Read without its fold, the layout would have the iPad's spacious chips at its top")

        // Full-screen iPads keep the circle and its countdown beside Exit,
        // also at the largest text size in portrait. In landscape there the
        // 13-inch iPad's board reaches the countdown below the circle, which
        // moves under Exit in the board's trailing column.
        let fullScreen: [(CGSize, DynamicTypeSize)] = [
            (CGSize(width: 820, height: 1180), .large), (CGSize(width: 1180, height: 820), .large),
            (CGSize(width: 744, height: 1133), .large), (CGSize(width: 1133, height: 744), .large),
            (CGSize(width: 834, height: 1210), .large), (CGSize(width: 1210, height: 834), .large),
            (CGSize(width: 1032, height: 1376), .large), (CGSize(width: 1376, height: 1032), .large),
            (CGSize(width: 820, height: 1180), .accessibility5), (CGSize(width: 744, height: 1133), .accessibility5),
            (CGSize(width: 834, height: 1210), .accessibility5),
        ]
        for (window, text) in fullScreen {
            XCTAssertNil(corner(window, bottom: 20, text: text).corner, "\(window) at \(text)")
        }
        let thirteen = corner(CGSize(width: 1376, height: 1032), bottom: 20, text: .accessibility5)
        XCTAssertTrue(Corner.besideExitFrame(thirteen.exit, countdownBelow: true).intersects(thirteen.plan[.board]))
        XCTAssertEqual(thirteen.corner, .circle(showsCountdown: true))
        let moved = Corner.columnFrame(showsCountdown: true, width: 1376,
                                       column: 1376 - thirteen.plan[.board].maxX, top: thirteen.exit.maxY + 8)
        XCTAssertFalse(moved.intersects(thirteen.plan[.board]))
    }

    #if DEBUG
    // MARK: A window's first read

    private typealias Fixtures = ActivityFixtures
    private typealias State = SurroundUITestContract.ActivityFixtureState
    private typealias ID = SurroundUITestContract.ActivityFixtureID
    private let clock = ActivityFixtures.Clock(reference: 1_794_220_920)   // 9 Nov 2026, 10:42 UTC
    private var suites = [String]()

    override func tearDown() {
        suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        suites.removeAll()
        super.tearDown()
    }

    /// The plain offline journey's start, as `OGSService.offlineUITestInstance()` builds it.
    private func journeyState() throws -> OGSService.BootstrapState {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "game-26268404", withExtension: "json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var data = try decoder.decode(OGSGame.self, from: Data(contentsOf: url))
        data.players.black.username = "OrbitFox"
        data.players.white.username = "PuzzleHeron"
        let game = Game(ogsGame: data)
        game.ogsRawData = [:]
        var state = OGSService.BootstrapState()
        state.user = try XCTUnwrap(game.whitePlayer)
        state.isLoggedIn = true
        state.socketStatus = .connected
        state.isLoadingOverview = false
        state.activeGames[SurroundUITestContract.fixtureGameID] = game
        state.finishedGamesSnapshot = []
        return state
    }

    /// A window's service as `selected` starts it, before anything publishes,
    /// with Game Detail's game, 26268404.
    private func openWindow(_ selected: State) throws -> (ogs: OGSService, game: Game, seed: Fixtures.Seed) {
        var state = try journeyState()
        let seed = Fixtures.apply(selected, to: &state, clock: clock)
        let suite = "com.honganhkhoa.Surround.GameControlModelTests.\(UUID().uuidString)"
        suites.append(suite)
        let service = OGSService(
            environment: OGSEnvironment(rootURL: URL(string: "https://ogs.test")!),
            httpClient: OGSOfflineRejectingHTTPClient(), preferences: UserDefaults(suiteName: suite)!,
            ogsWebsocket: OGSOfflineNoOpWebsocket(), connectsAutomatically: false,
            usesSurroundOverviewService: false, enablesAppSideEffects: false, startsTimers: false,
            installsObservers: false, initialState: state)
        Fixtures.finish(selected, service: service)
        let game = try XCTUnwrap(service.activeGames[SurroundUITestContract.fixtureGameID], "\(selected)")
        return (service, game, seed)
    }

    private func firstSlot(_ selected: State, _ context: Context = .home) throws -> GameControlSlot? {
        let window = try openWindow(selected)
        return GameControlSlot(ogs: window.ogs, showing: window.game, context: context,
                               startedGames: window.seed.startedGames, now: clock.now)
    }

    func testAWindowsFirstReadGivesEachSlot() throws {
        let harborMist = ID.harborMistGameID
        XCTAssertEqual(try firstSlot(.liveYourMove), .chip(gameID: harborMist, plusN: 0, hasDot: false))
        XCTAssertEqual(try firstSlot(.several), .chip(gameID: harborMist, plusN: 0, hasDot: true))
        XCTAssertEqual(try firstSlot(.several, Context(isZen: true)), .chip(gameID: harborMist, plusN: 0, hasDot: false))
        XCTAssertEqual(try firstSlot(.gameStarted), .gameStarted(gameID: ID.startedGameID, plusN: 0, hasDot: false))
        XCTAssertEqual(try firstSlot(.challengeReceived), .dot)
        XCTAssertEqual(try firstSlot(.nothingLeads), .base(plusN: 3))
        XCTAssertEqual(try firstSlot(.nothingLeads, Context(allowsPicker: false)), .inbox(count: 3))
        XCTAssertEqual(try firstSlot(.nothingWaiting), .base(plusN: 0))
        XCTAssertNil(try firstSlot(.nothingWaiting, Context(allowsPicker: false)))
        XCTAssertEqual(try firstSlot(.rematchOffered), .base(plusN: 1))
        XCTAssertEqual(try firstSlot(.rematchOffered, Context(cardChallengeID: ID.rematchChallengeID)),
                       .gameOverCard(challengeID: ID.rematchChallengeID, plusN: 0))
    }

    func testTheWindowsStartedGamesAndTimeAreInputs() throws {
        let window = try openWindow(.gameStarted)
        let started = window.seed.startedGames
        XCTAssertEqual(GameControlSlot(ogs: window.ogs, showing: window.game, context: .home,
                                       startedGames: [:], now: clock.now),
                       .base(plusN: 0), "Without the window's started games it is a live game on their move.")
        XCTAssertEqual(GameControlSlot(ogs: window.ogs, showing: window.game, context: .home,
                                       startedGames: started, now: clock.now + Model.startedLeadDuration),
                       .base(plusN: 0), "It leads for 30 s.")
    }

    func testTheGameOnScreenCountsAsOverTheMomentItEnds() throws {
        let window = try openWindow(.challengeReceived)
        func slot() -> GameControlSlot? {
            GameControlSlot(ogs: window.ogs, showing: window.game, context: .home,
                            startedGames: window.seed.startedGames, now: clock.now)
        }
        XCTAssertEqual(slot(), .dot)
        window.game.gamePhase = .finished
        XCTAssertTrue(window.ogs.liveGames.contains { $0 === window.game }, "The service still lists it as live.")
        XCTAssertEqual(slot(), .base(plusN: 1), "Game over releases what waited, read from the game itself.")
    }

    /// Answers every reject at once, as OGS's 2xx does.
    private static let confirmingClient = ActivityResults.Client(
        accept: { _ in Empty(completeImmediately: false).eraseToAnyPublisher() },
        withdrawOrDecline: { _ in Just(()).setFailureType(to: Error.self).eraseToAnyPublisher() },
        cancelAutomatch: { _ in true },
        leaveRengo: { _ in Empty(completeImmediately: false).eraseToAnyPublisher() },
        startRengo: { _ in Empty(completeImmediately: false).eraseToAnyPublisher() },
        hasActiveGame: { _ in false },
        automatchLifecycleEvents: Empty(completeImmediately: false).eraseToAnyPublisher()
    )

    private final class SilentNavigator: ActivityNavigating {
        func openerForChallenge(closesNewGame: Bool) -> (Int) -> Void { { _ in } }
        func announce(_ announcement: AppAnnouncement) {}
    }

    /// Holds every block, so nothing the store schedules runs.
    private final class HeldScheduler: OGSWebsocketScheduling {
        func async(_ block: @escaping () -> Void) {}
        func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> Cancellable { AnyCancellable {} }
        func scheduleRepeating(every interval: TimeInterval, _ block: @escaping () -> Void) -> Cancellable {
            AnyCancellable {}
        }
    }

    /// Game Detail's control reads the window's input, so a challenge
    /// rejected in its popover leaves +N, and the game-over card, as soon as
    /// OGS confirms it, though the service lists it until OGS's next update.
    func testAChallengeRejectedInThePopoverLeavesTheControlAtOnce() throws {
        let window = try openWindow(.challengeReceived)
        window.game.gamePhase = .finished
        let navigator = SilentNavigator()
        let nav = NavigationService()
        nav.activityResults.attach(client: Self.confirmingClient, navigator: navigator, scheduler: HeldScheduler())
        func slot(_ context: Context) -> GameControlSlot? {
            let input = Model.Input.window(ogs: window.ogs, nav: nav, place: Model.Place(showing: window.game),
                                           now: clock.now, fixture: nil)
            return GameControlSlot(input, context: context)
        }
        let card = Context(cardChallengeID: ID.usualChallengeID)
        XCTAssertEqual(slot(.home), .base(plusN: 1))
        XCTAssertEqual(slot(card), .gameOverCard(challengeID: ID.usualChallengeID, plusN: 0))

        let challenge = try XCTUnwrap(window.ogs.challengesReceived.first { $0.id == ID.usualChallengeID })
        nav.activityResults.reject(challenge: challenge, session: UUID(), itemID: "challenge-\(challenge.id)",
                                   display: ActivityRowDisplay(title: "CedarWave", detail: "19×19"),
                                   section: .challengesReceived, after: nil)
        XCTAssertTrue(window.ogs.challengesReceived.contains { $0.id == ID.usualChallengeID },
                      "The service lists it until OGS's next update.")
        XCTAssertEqual(slot(.home), .base(plusN: 0), "It leaves +N at once.")
        XCTAssertEqual(slot(card), .base(plusN: 0), "And the card, whose popover keeps its result.")
    }

    /// Signed out there is no slot, so no item shows.
    func testSignedOutThereIsNoSlot() throws {
        let window = try openWindow(.several)
        window.ogs.user = nil
        window.ogs.isLoggedIn = false
        for context in [Context.home, Context(isZen: true), Context(allowsPicker: false)] {
            let slot = GameControlSlot(ogs: window.ogs, showing: window.game, context: context,
                                       startedGames: window.seed.startedGames, now: clock.now)
            XCTAssertNil(slot, "\(context)")
            XCTAssertNil(GameControlNativeItem(slot, allowsPicker: context.allowsPicker), "\(context)")
        }
    }
    #endif
}
