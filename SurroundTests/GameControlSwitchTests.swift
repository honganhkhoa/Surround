//
//  GameControlSwitchTests.swift
//  SurroundTests
//
//  How a Game Detail switches to another game: in place only on Home's route
//  with the picker allowed, and through Home everywhere else. And when the
//  in-game control's popover is open, with the window's request it made,
//  and when the native item that opens it may be made again.
//

import XCTest

final class GameControlSwitchTests: XCTestCase {
    private func game(_ id: Int) -> Game {
        Game(width: 19, height: 19, blackName: "Black \(id)", whiteName: "White \(id)", gameId: .OGS(id))
    }

    private func request() -> ActivityRequest {
        ActivityRequest(source: .gameControl, style: .popover,
                        place: .game(id: 41, isOwnGame: true, isLive: true, isOver: false))
    }

    func testOnlyHomesRouteWithThePickerSwitchesInPlace() {
        let cases: [(route: StackRoute?, allowsCarousel: Bool, expected: GameControlSwitch)] = [
            (.homeGame, true, .inPlace),
            (.homeGame, false, .throughHome),       // Home's finished games
            (nil, true, .inPlace),                  // a stack's root: compatibility scenes and previews
            (nil, false, .throughHome),
            (.publicGame, true, .throughHome),      // its flag keeps the default
            (.publicGame, false, .throughHome),
            (.historyGame, false, .throughHome),
            (.historyGame, true, .throughHome),
            (.game(41), false, .throughHome),       // a profile's game, the iPad Profile sheet's too
            (.game(41), true, .throughHome),
            (.gameHistory, true, .throughHome),
        ]
        for (route, allowsCarousel, expected) in cases {
            let rule = GameControlSwitch(route: route, allowsActiveGamesCarousel: allowsCarousel)
            let name = "\(route.map { "\($0)" } ?? "root") \(allowsCarousel)"
            XCTAssertEqual(rule, expected, name)
            XCTAssertEqual(rule.allowsPicker, expected == .inPlace, "The picker follows the same rule: \(name)")
        }
    }

    /// In place on Home's route, the control shows the game with
    /// `NavigationService.switchHomesGame(to:in:)`, which changes only the
    /// page of Home's route and is a pick on Home: the window's Activity
    /// request closes, an older open on its way to Home ends, and no stack's
    /// path changes. That an open that waits ends too is
    /// `AppRouteTests.testASwitchByHomesGameControlEndsTheOpenThatWaits`.
    @MainActor
    func testInPlaceReplacesHomesPageEndsTheOpenOnItsWayAndResetsNoStack() throws {
        let navigation = NavigationService()
        let current = game(41), next = game(42), watched = game(40)
        let home = navigation.stack(for: .home), publicGames = navigation.stack(for: .publicGames)
        home.put(.shown(current), showsCarousel: true, at: .homeGame, .alone, by: .test)
        publicGames.put(.shown(watched), showsCarousel: true, at: .publicGame, .alone, by: .test)
        navigation.requestGameOpen(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 99)))
        navigation.main.activity = request()
        var pathWrites = 0, homesPages = 0
        let observations = [home, publicGames].map { $0.$path.dropFirst().sink { _ in pathWrites += 1 } }
            + [home.$pages.dropFirst().sink { _ in homesPages += 1 }]
        defer { observations.forEach { $0.cancel() } }
        let homesRoute = GameControlSwitch(route: .homeGame, allowsActiveGamesCarousel: true)
        var animations = 0

        homesRoute.perform(next, on: .homeGame, in: home, navigation: navigation, animation: { change in
            animations += 1
            XCTAssertNil(navigation.main.activity, "Activity's request closes before the animation")
            XCTAssertEqual(homesPages, 0)
            change()
            XCTAssertEqual(homesPages, 1, "The page changes inside the animation")
        }) { _ in
            XCTFail("Home's route changes its game through the window")
        }

        XCTAssertEqual(animations, 1)
        XCTAssertEqual(homesPages, 1, "The route's own game changes, once.")
        XCTAssertTrue(navigation.homesGame === next)
        XCTAssertNil(navigation.main.activity, "A switch closes the window's Activity request.")
        XCTAssertNil(navigation.pendingGameOpen, "An older open can't replace the switch.")
        XCTAssertEqual(pathWrites, 0, "No stack's path changes.")
        XCTAssertTrue(navigation.publicGamesGame === watched, "Other tabs keep their games.")
        XCTAssertEqual(navigation.rootView, .home)

        // An open on its way to Public games, which the user left for Home's
        // game meanwhile, stays: its game shows there, and the window stays.
        navigation.requestGameOpen(try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 98)))
        let publicOpen = try XCTUnwrap(navigation.pendingGameOpen)
        navigation.select(.home)
        homesRoute.perform(current, on: .homeGame, in: home, navigation: navigation) { _ in
            XCTFail("Home's route changes its game through the window")
        }
        XCTAssertEqual(navigation.pendingGameOpen, publicOpen, "An open on its way to another tab stays.")
        navigation.finishGameOpen(publicOpen, with: game(98))
        XCTAssertEqual(navigation.publicGamesGame?.ogsID, 98)
        XCTAssertTrue(navigation.homesGame === current)
        XCTAssertEqual(navigation.rootView, .home)
    }

    /// At a stack's root, which only compatibility scenes and previews use,
    /// the control shows the game itself, in place: no stack changes, and
    /// an open on its way to Home stays, as no tab picked anything.
    @MainActor
    func testAtAStacksRootTheSwitchShowsTheGameItself() throws {
        let navigation = NavigationService()
        navigation.requestGameOpen(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 99)))
        let open = try XCTUnwrap(navigation.pendingGameOpen)
        navigation.main.activity = request()
        var shown = [Int?](), animating = false

        GameControlSwitch(route: nil, allowsActiveGamesCarousel: true).perform(game(42), on: nil, in: nil,
                                                                           navigation: navigation, animation: {
            animating = true
            $0()
            animating = false
        }) {
            XCTAssertTrue(animating, "The root shows the game inside the animation")
            shown.append($0.ogsID)
        }

        XCTAssertEqual(shown, [42])
        XCTAssertNil(navigation.main.activity, "A switch closes the window's Activity request.")
        XCTAssertEqual(navigation.pendingGameOpen, open)
        XCTAssertTrue(navigation.stack(for: .home).path.isEmpty)
        XCTAssertNil(navigation.homesGame)
    }

    /// Next (N) follows the rule too: on Public games or a history game it
    /// would otherwise file the user's own game under that route, and on a
    /// profile's game do nothing. Through Home, every other tab goes back to
    /// its root, as it did before step 1.4 (`NavigationTwinTests`).
    @MainActor
    func testEveryOtherRouteOpensTheGameOnHomesRoute() throws {
        for route: StackRoute in [.publicGame, .historyGame, .game(41)] {
            let navigation = NavigationService()
            let next = game(42)
            navigation.select(.publicGames)
            navigation.stack(for: .publicGames).put(.shown(game(41)), showsCarousel: true, at: .publicGame, .alone, by: .test)
            navigation.main.accountSheet = .profile
            navigation.main.activity = request()
            var shown = 0

            GameControlSwitch(route: route, allowsActiveGamesCarousel: true).perform(next, on: route, in: nil,
                                                                                    navigation: navigation) { _ in
                shown += 1
            }

            XCTAssertEqual(shown, 0, "The route's own game stays: \(route)")
            XCTAssertEqual(navigation.rootView, .home, "\(route)")
            XCTAssertTrue(navigation.homesGame === next, "\(route)")
            XCTAssertEqual(navigation.stack(for: .home).path, [.homeGame], "\(route)")
            XCTAssertEqual(navigation.homesGameShowsCarousel, true, "Home's route has the picker: \(route)")
            XCTAssertNil(navigation.publicGamesGame, "Nothing is filed under Public games: \(route)")
            XCTAssertEqual(navigation.stack(for: .publicGames).path, [], "Every other stack resets: \(route)")
            XCTAssertNil(navigation.main.accountSheet, "The account sheet closes: \(route)")
            XCTAssertNil(navigation.main.activity, "\(route)")
        }
    }
}

/// Game Detail owns the popover, with the window's request it made.
final class GameControlPopoverTests: XCTestCase {
    private let place = ActivityModel.Place.game(id: 41, isOwnGame: true, isLive: false, isOver: false)

    func testPopoverUsesTheChipFrameInsideItsGame() {
        let game = CGRect(x: 320, y: 80, width: 400, height: 600)
        let chip = CGRect(x: 350, y: 600, width: 160, height: 44)
        let local = GameControlPopover.anchor(at: .bottomBar, form: .bottomBar, item: chip, in: game,
                                              railOnLeadingEdge: false, rightToLeft: false,
                                              followers: .init(buttons: 4))
        XCTAssertEqual(local, CGRect(x: 30, y: 520, width: 160, height: 44))
    }

    func testNativePopoverTracksTheRailAndStaysInsideTheGame() {
        // Closed, upright and on its side, with every button showing.
        for size in [CGSize(width: 466, height: 678), CGSize(width: 678, height: 466)] {
            let game = CGRect(origin: .zero, size: size)
            func anchor(buttons: Int = 4, ink: Bool = false, leading: Bool = false, rtl: Bool = false) -> CGRect {
                GameControlPopover.anchor(at: .compactRail, form: .rail, item: nil, in: game,
                                          railOnLeadingEdge: leading, rightToLeft: rtl,
                                          followers: .init(buttons: buttons, hasThemeButton: ink))
            }
            XCTAssertTrue(game.contains(anchor()))
            XCTAssertTrue(game.contains(anchor(buttons: 5, ink: true)))
            XCTAssertGreaterThan(anchor().midX, game.midX)
            XCTAssertLessThan(anchor(leading: true).midX, game.midX)
            XCTAssertEqual(anchor(leading: true), anchor(rtl: true))
        }
    }

    /// On its side, the closed Duo moves the last buttons into More, so
    /// Activity stands lower than a full rail would put it.
    func testClosedDuoOnItsSidePointsToActivityAboveMore() {
        func centerY(_ size: CGSize, buttons: Int, ink: Bool = false) -> CGFloat {
            GameControlPopover.anchor(at: .compactRail, form: .rail, item: nil, in: CGRect(origin: .zero, size: size),
                                      railOnLeadingEdge: true, rightToLeft: false,
                                      followers: .init(buttons: buttons, hasThemeButton: ink)).midY
        }
        // Centers measured in a game opened from Home, with Back above.
        let side = CGSize(width: 678, height: 466), upright = CGSize(width: 466, height: 678)
        XCTAssertEqual(centerY(side, buttons: 4), 202, accuracy: 10, "Every button fits")
        XCTAssertEqual(centerY(side, buttons: 5), 188, accuracy: 10, "Zen and Options are in More")
        XCTAssertEqual(centerY(side, buttons: 5, ink: true), 174, accuracy: 10, "Chat is in More too")
        XCTAssertEqual(centerY(upright, buttons: 5, ink: true), 290, accuracy: 10, "Every button fits")
    }

    /// The rail ends above the keyboard, and the buttons without room move
    /// into More.
    func testDuosRailPointsToActivityAboveTheKeyboard() {
        func centerY(_ placement: GameActiveGamesPlacement, _ size: CGSize, keyboard: CGFloat,
                     buttons: Int = 4, ink: Bool = false, isBelowBack: Bool = false) -> CGFloat {
            GameControlPopover.anchor(at: placement, form: .rail, item: nil, in: CGRect(origin: .zero, size: size),
                                      railOnLeadingEdge: false, rightToLeft: false,
                                      followers: .init(buttons: buttons, hasThemeButton: ink),
                                      keyboardOverlap: keyboard, isBelowBack: isBelowBack).midY
        }
        // Centers measured in a game opened from Home, with chat's field in use.
        let upright = CGSize(width: 466, height: 678), side = CGSize(width: 678, height: 466)
        for (buttons, ink) in [(4, false), (5, false), (4, true)] {
            XCTAssertEqual(centerY(.compactRail, upright, keyboard: 304, buttons: buttons, ink: ink), 282, accuracy: 10,
                           "Every other button is in More: \(buttons), \(ink)")
            XCTAssertEqual(centerY(.compactRail, side, keyboard: 230, buttons: buttons, ink: ink), 204, accuracy: 10,
                           "Activity is in More too: \(buttons), \(ink)")
        }
        let open = CGSize(width: 951, height: 669)
        for buttons in [4, 5] {
            XCTAssertEqual(centerY(.wideRail, open, keyboard: 264, buttons: buttons, isBelowBack: true), 253, accuracy: 10,
                           "Below Back, above one button and More: \(buttons)")
        }
        XCTAssertEqual(centerY(.wideRail, open, keyboard: 264, ink: true, isBelowBack: true), 247, accuracy: 10,
                       "Below Back, above the theme's button and More")
        XCTAssertEqual(centerY(.compactRail, upright, keyboard: 0), 414, accuracy: 10, "No keyboard")
    }

    /// Conditional moves' plan points at its button, or at More while that
    /// holds the button.
    func testConditionalMovesPlanPointsToItsButtonOrMore() {
        func centerY(_ placement: GameActiveGamesPlacement = .wideRail, _ size: CGSize = CGSize(width: 951, height: 669),
                     keyboard: CGFloat, ink: Bool = false, index: Int = 0, activity: Bool = true) -> CGFloat {
            GameControlPopover.conditionalMovesAnchor(
                at: placement, index: index, isControlShown: activity, in: size,
                railOnLeadingEdge: false, rightToLeft: false,
                followers: .init(buttons: 5, hasThemeButton: ink),
                keyboardOverlap: keyboard, isBelowBack: placement == .wideRail && keyboard > 0
            ).midY
        }
        // Centers measured with the bar's buttons above the keyboard.
        XCTAssertEqual(centerY(keyboard: 0), 413, accuracy: 10, "Every button fits")
        XCTAssertEqual(centerY(keyboard: 264), 313, accuracy: 10, "The one button above More")
        XCTAssertEqual(centerY(keyboard: 264, index: 1), 373, accuracy: 10, "The next button is in More")
        XCTAssertEqual(centerY(keyboard: 264, ink: true), 373, accuracy: 10, "More holds every button of the group")

        // Without Activity, the group has its room.
        XCTAssertEqual(centerY(keyboard: 0, ink: true, activity: false), 410, accuracy: 10, "Nothing moves in a full bar")
        XCTAssertEqual(centerY(keyboard: 264, activity: false), 258, accuracy: 10, "Analyze also stays above More")
        XCTAssertEqual(centerY(keyboard: 264, ink: true, activity: false), 310, accuracy: 10,
                       "The button stays between the theme's and More")
        let upright = CGSize(width: 466, height: 678)
        XCTAssertEqual(centerY(.compactRail, upright, keyboard: 304, activity: false), 279, accuracy: 10,
                       "The one button above More, on the closed Duo")
        XCTAssertEqual(centerY(.compactRail, upright, keyboard: 304, ink: true, activity: false), 342, accuracy: 10,
                       "The theme's button takes that place")
    }

    func testTallDuoPointsToActivityBeforeTheOtherButtonsBesideTheClock() {
        let game = CGRect(x: 0, y: 0, width: 669, height: 951)
        let window = GameControlWindowClass(windowSize: game.size, isRegularWidth: true, isPhone: true)
        let form = GameControlForm(.wideTopBar, isCatalyst: false, windowClass: window)
        func center(buttons: Int = 4, rtl: Bool = false) -> CGPoint {
            let rect = GameControlPopover.anchor(at: .wideTopBar, form: form, item: nil, in: game,
                                                 railOnLeadingEdge: false, rightToLeft: rtl,
                                                 followers: .init(buttons: buttons))
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        XCTAssertEqual(center(), CGPoint(x: 266, y: 48))
        XCTAssertEqual(center(rtl: true), CGPoint(x: 403, y: 48))
        XCTAssertEqual(center(buttons: 5), CGPoint(x: 209, y: 48), "Conditional moves moves it one place")
    }

    func testBookLeavesTheControlVisibleAboveThePopover() {
        let anchor = CGRect(x: 359, y: 26, width: 44, height: 44)
        let fold = CGRect(x: 0, y: 456, width: 669, height: 39)
        let height = GameControlPopover.idealHeight(below: anchor, division: fold)
        XCTAssertLessThanOrEqual(anchor.maxY + 16 + height, fold.minY)
        XCTAssertEqual(GameControlPopover.idealHeight(below: anchor, division: nil), 620)
    }

    func testMacToolbarPointsToActivityBeforeTheOtherButtons() {
        let game = CGRect(x: 0, y: 0, width: 900, height: 700)
        let rect = GameControlPopover.anchor(at: .wideTopBar, form: .mac, item: nil, in: game,
                                             railOnLeadingEdge: false, rightToLeft: false,
                                             followers: .init(buttons: 4))
        XCTAssertEqual(CGPoint(x: rect.midX, y: rect.midY), CGPoint(x: 697, y: 26))
    }

    func testMacPopoverTracksTheModeGroupBeforeLayoutZenAndOptions() {
        for (width, modes, control) in [(900, 124, 609), (1180, 364, 649)] {
            let game = CGRect(x: 64, y: 30, width: width, height: 700)
            let followers = GameControlPopover.Followers(buttons: 3, modeGroupWidth: CGFloat(modes) + 8)
            for rtl in [false, true] {
                let rect = GameControlPopover.anchor(at: .wideTopBar, form: .mac, item: nil, in: game,
                                                     railOnLeadingEdge: false, rightToLeft: rtl,
                                                     followers: followers)
                XCTAssertEqual(rect.midX, CGFloat(rtl ? width - control : control))
                XCTAssertEqual(rect.midY, 26)
                XCTAssertTrue(CGRect(origin: .zero, size: game.size).contains(rect))
            }
        }
    }

    func testOpenDuoPointsToTheControlAboveTheOtherButtons() {
        let game = CGRect(x: 0, y: 0, width: 951, height: 669)
        func anchor(buttons: Int, ink: Bool) -> CGRect {
            GameControlPopover.anchor(at: .wideRail, form: .rail, item: nil, in: game,
                                      railOnLeadingEdge: false, rightToLeft: false,
                                      followers: .init(buttons: buttons, hasThemeButton: ink))
        }
        // Centers measured with the normal and Flowing Ink toolbars.
        XCTAssertTrue(anchor(buttons: 4, ink: false).contains(CGPoint(x: 903, y: 405)))
        XCTAssertTrue(anchor(buttons: 4, ink: true).contains(CGPoint(x: 903, y: 340)))
        XCTAssertLessThan(anchor(buttons: 5, ink: false).midY, anchor(buttons: 4, ink: false).midY)
    }

    @MainActor
    func testOpeningMakesTheWindowsRequestForThisGame() throws {
        let navigation = NavigationService()
        var popover = GameControlPopover()
        XCTAssertFalse(popover.isOpen)
        popover.open(at: .bottomBar, place: place, navigation: navigation)
        let request = try XCTUnwrap(navigation.main.activity)
        XCTAssertEqual(request.source, .gameControl)
        XCTAssertEqual(request.style, .popover)
        XCTAssertEqual(request.place, place, "The list reads the game's own place.")
        XCTAssertEqual(popover.sessionID, request.sessionID)
        XCTAssertEqual(popover.listSessionID, request.sessionID, "The list's session is the request's.")
        XCTAssertTrue(popover.isPresented(at: .bottomBar))
        XCTAssertFalse(popover.isPresented(at: .compactTopBar))
    }

    /// A turn moves the slot to the top bar. Game Detail closes its
    /// popover and clears its request before the next hold opens it there.
    @MainActor
    func testMovingToAnotherBarClosesThePopoverAndClearsItsRequest() throws {
        let navigation = NavigationService()
        var popover = GameControlPopover()
        popover.open(at: .bottomBar, place: place, navigation: navigation)
        popover.close(navigation: navigation)
        XCTAssertNil(navigation.main.activity, "The request goes with the popover.")
        XCTAssertFalse(popover.isOpen)
        XCTAssertFalse(popover.isPresented(at: .compactTopBar), "The new item starts closed.")

        popover.open(at: .compactTopBar, place: place, navigation: navigation)
        XCTAssertTrue(popover.isPresented(at: .compactTopBar), "It opens again from the new item.")
        let reopened = try XCTUnwrap(navigation.main.activity?.sessionID)
        popover.itemClosed(at: .bottomBar, navigation: navigation)
        XCTAssertTrue(popover.isPresented(at: .compactTopBar), "A late report from the old item closes nothing.")
        XCTAssertEqual(navigation.main.activity?.sessionID, reopened)

        popover.itemClosed(at: .compactTopBar, navigation: navigation)
        XCTAssertFalse(popover.isOpen, "A tap outside closes it.")
        XCTAssertNil(navigation.main.activity)
        XCTAssertEqual(popover.listSessionID, reopened, "The list keeps its session while the popover goes.")
    }

    /// The popover's content takes the list's session as its identity. A
    /// popover opened again, even while the last one is still closing, has
    /// a new session, so its list is new: none of the last list's results,
    /// and its actions go to the new session.
    @MainActor
    func testEachOpeningGivesTheListANewSession() throws {
        let navigation = NavigationService()
        var popover = GameControlPopover()
        popover.open(at: .bottomBar, place: place, navigation: navigation)
        let first = popover.listSessionID
        popover.close(navigation: navigation)
        XCTAssertEqual(popover.listSessionID, first, "Closing keeps the session while the popover goes.")
        popover.open(at: .bottomBar, place: place, navigation: navigation)
        XCTAssertNotEqual(popover.listSessionID, first, "Opened again at once, the list has a new session.")
        XCTAssertEqual(popover.listSessionID, try XCTUnwrap(navigation.main.activity?.sessionID))
    }

    /// Closing clears only this popover's request, and a request that goes or
    /// changes closes the popover.
    @MainActor
    func testOnlyItsOwnRequestIsCleared() {
        let navigation = NavigationService()
        var popover = GameControlPopover()
        popover.open(at: .wideTopBar, place: place, navigation: navigation)
        // Another Game Detail's control, as the iPad Profile sheet's over a tab's game.
        let other = ActivityRequest(source: .gameControl, style: .popover, place: place)
        navigation.main.activity = other
        popover.windowRequestChanged(to: other.sessionID)
        XCTAssertFalse(popover.isOpen, "One list per window: the other replaces this one.")
        popover.close(navigation: navigation)
        XCTAssertEqual(navigation.main.activity?.sessionID, other.sessionID, "The other's request stays.")

        popover.open(at: .compactRail, place: place, navigation: navigation)
        popover.windowRequestChanged(to: popover.sessionID)
        XCTAssertTrue(popover.isOpen, "Its own request changes nothing.")
        // The window's navigation resets, or the list's own action closes it.
        navigation.main.activity = nil
        popover.windowRequestChanged(to: nil)
        XCTAssertFalse(popover.isOpen)
        XCTAssertNil(popover.sessionID)
    }

    /// The rail's and the Mac's native item is made again when its badge
    /// changes while its popover is closed, so iOS 27 can't keep a stale
    /// badge. The item that opened the popover stays until the popover
    /// has left the screen, even when a live Accept or a switch closes it in
    /// the same pass that changes the badge.
    func testTheNativeItemStaysUntilItsPopoverHasLeftTheScreen() {
        typealias Badge = GameControlNativeItem.Badge
        let noBadge = Badge.none
        var identity = GameControlNativeIdentity()
        identity.follow(.count(1), isPopoverOpen: false)
        XCTAssertEqual(identity.id(showing: .count(1), isPopoverOpen: false), .count(1))
        XCTAssertEqual(identity.id(showing: .count(2), isPopoverOpen: false), .count(2),
                       "Closed, a new badge makes the item again.")
        identity.follow(.count(2), isPopoverOpen: false)

        XCTAssertEqual(identity.id(showing: .count(2), isPopoverOpen: true), .count(2), "Opening keeps the item.")
        identity.popoverAppeared()
        identity.follow(.count(3), isPopoverOpen: true)
        XCTAssertEqual(identity.id(showing: .count(3), isPopoverOpen: true), .count(2),
                       "While it is open the badge changes, the item doesn't.")

        // A live Accept closes the popover in code, and its card goes.
        identity.follow(noBadge, isPopoverOpen: false)
        XCTAssertTrue(identity.holds(isPopoverOpen: false))
        XCTAssertEqual(identity.id(showing: noBadge, isPopoverOpen: false), .count(2),
                       "Closed in code but still on screen: the item that can dismiss it stays.")

        identity.popoverDisappeared()
        XCTAssertFalse(identity.holds(isPopoverOpen: false))
        XCTAssertEqual(identity.id(showing: noBadge, isPopoverOpen: false), noBadge,
                       "Once the popover has gone, the item takes the badge it shows.")
        identity.follow(noBadge, isPopoverOpen: false)
        XCTAssertEqual(identity.badge, noBadge)

        // A tap outside: the binding turns false first, the content disappears after.
        identity.popoverAppeared()
        identity.follow(.dot, isPopoverOpen: false)
        XCTAssertEqual(identity.id(showing: .dot, isPopoverOpen: false), noBadge)
        identity.popoverDisappeared()
        XCTAssertEqual(identity.id(showing: .dot, isPopoverOpen: false), .dot)
        XCTAssertNil(identity.id(showing: nil, isPopoverOpen: false), "No item: the slot hides.")
    }
}
