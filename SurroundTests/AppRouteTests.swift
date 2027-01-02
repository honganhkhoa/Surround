//
//  AppRouteTests.swift
//  SurroundTests
//

import Combine
import SwiftUI
import XCTest

final class AppRouteTests: XCTestCase {
    #if targetEnvironment(macCatalyst)
    @MainActor
    func testMacPresentationCommandsCheckTheReceivingWindowAgain() throws {
        let main = NavigationService()
        let detached = NavigationService(gameWindow: .game(42))
        let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 43))
        for nav in [main, detached] {
            let window = Covering()
            nav.windowPresentations = window
            XCTAssertFalse(nav.canPresentMacSheet)
            XCTAssertFalse(nav.canToggleMacActivity)
            XCTAssertFalse(nav.canShowDemoFromSettings)
            XCTAssertEqual(nav.placement(forGameLink: route), .separate)
            XCTAssertFalse(nav.showMacStore(.support), "Leave the lapse notice available.")
            XCTAssertNil(nav.macStore)
            XCTAssertTrue(window.dismissals.isEmpty)

            window.goes()
            window.isMoving = true
            XCTAssertEqual(nav.placement(forGameLink: route), .separate)
            XCTAssertFalse(nav.showMacStore(.themes))
            window.goes()
            nav.hasLocalMacPresentation = true
            XCTAssertFalse(nav.canOfferMacPresentation)
            XCTAssertFalse(nav.showMacStore(.themes))
            nav.hasLocalMacPresentation = false

            XCTAssertTrue(nav.showMacStore(.support))
            XCTAssertFalse(nav.canUseWindowCommands)
            XCTAssertFalse(nav.canToggleMacActivity)
            XCTAssertFalse(nav.showMacStore(.themes))
            XCTAssertEqual(nav.macStore, .support)
            nav.macStore = nil
        }
        XCTAssertEqual(main.placement(forGameLink: route), .inTab)
        XCTAssertTrue(main.canShowDemoFromSettings)
        XCTAssertFalse(detached.canShowDemoFromSettings)
        main.home.showingNewGameView = true
        XCTAssertFalse(main.canShowDemoFromSettings)
        XCTAssertFalse(main.canToggleMacActivity)
        main.home.showingNewGameView = false
        main.openActivityFromMenuCommand(allActivity: nil, top: .zero)
        XCTAssertTrue(main.canToggleMacActivity)
        XCTAssertFalse(main.canPresentMacSheet)
        XCTAssertTrue(detached.canPresentMacSheet)
    }

    @MainActor
    func testMacThemeTrialLeavesAParkedDemoAlone() {
        let nav = NavigationService()
        XCTAssertEqual(nav.placementForSettingsDemo(themeTrial: true), .currentTab)
        let existing = NSObject()
        nav.demoGames.open(existing)
        nav.updateMacDemoRoute()
        XCTAssertTrue(nav.storeIsInMacDemo)
        nav.select(.publicGames)
        XCTAssertFalse(nav.storeIsInMacDemo)
        XCTAssertEqual(nav.placementForSettingsDemo(themeTrial: false), .existingDemo)
        XCTAssertEqual(nav.placementForSettingsDemo(themeTrial: true), .separateWindow)
        XCTAssertEqual(nav.rootView, .publicGames)
        XCTAssertTrue(nav.demoGames.presentation === existing)
        XCTAssertTrue(nav.returnToMacDemo())
        XCTAssertEqual(nav.rootView, .home)
        XCTAssertTrue(nav.storeIsInMacDemo)
        XCTAssertTrue(NavigationService(gameWindow: .demo(UUID())).storeIsInMacDemo)
    }

    @MainActor
    func testMacSettingsAndAboutLinksPreserveTheCurrentGame() throws {
        let nav = NavigationService()
        nav.select(.publicGames)
        let game = makeGame(42)
        nav.showPublicGame(game)
        let changes = countStackChanges(of: nav)

        XCTAssertTrue(nav.handle(appURL: try link(.about)))
        XCTAssertFalse(nav.requestsMacSettings)
        XCTAssertTrue(nav.handle(appURL: try link(.settings)))
        XCTAssertTrue(nav.requestsMacSettings)
        XCTAssertEqual(nav.rootView, .publicGames)
        XCTAssertTrue(nav.publicGamesGame === game)
        XCTAssertEqual(nav.stack(for: .publicGames).path, [.publicGame])
        XCTAssertEqual(changes.value, 0)
    }
    #endif


    func testProductionAndBetaRoundTrips() throws {
        for scheme in AppURLScheme.allCases {
            let home = try XCTUnwrap(
                AppRoute(rootView: .home, ogsGameID: 42)
            )
            let homeURL = try XCTUnwrap(home.url(scheme: scheme))
            XCTAssertEqual(
                AppRoute(url: homeURL, expectedScheme: scheme),
                home
            )

            let publicGame = try XCTUnwrap(
                AppRoute(rootView: .publicGames, ogsGameID: 7)
            )
            let publicURL = try XCTUnwrap(publicGame.url(scheme: scheme))
            XCTAssertEqual(
                AppRoute(url: publicURL, expectedScheme: scheme),
                publicGame
            )
        }
    }

    func testHomeRouteWithoutGameRoundTrips() throws {
        let route = try XCTUnwrap(AppRoute(rootView: .home))
        let url = try XCTUnwrap(route.url(scheme: .production))
        XCTAssertEqual(url.absoluteString, "surround://home")
        XCTAssertEqual(
            AppRoute(url: url, expectedScheme: .production),
            route
        )
    }

    func testRejectsInvalidGameDestinations() {
        XCTAssertNil(AppRoute(rootView: .home, ogsGameID: 0))
        XCTAssertNil(AppRoute(rootView: .home, ogsGameID: -1))
        XCTAssertNil(AppRoute(rootView: .settings, ogsGameID: 1))
    }

    func testRejectsMalformedURLs() {
        let invalidURLs = [
            "https://home/1",
            "surround://unknown/1",
            "surround://home/0",
            "surround://home/-1",
            "surround://home/1/2",
            "surround://settings/1",
            "surround://user:password@home/1",
            "surround://home:123/1",
            "surround://home/1?source=widget",
            "surround://home/1#fragment",
        ]

        for string in invalidURLs {
            XCTAssertNil(
                AppRoute(
                    url: URL(string: string)!,
                    expectedScheme: .production
                ),
                string
            )
        }
    }

    func testWrongEnvironmentSchemeIsRejected() throws {
        let betaURL = try XCTUnwrap(
            AppRoute(rootView: .home, ogsGameID: 1)?.url(scheme: .beta)
        )
        XCTAssertNil(
            AppRoute(url: betaURL, expectedScheme: .production)
        )
    }

    @MainActor
    func testFoundGameRouteDismissesTrackedSheetsAndLoadsOnItsPage() throws {
        let navigation = NavigationService()
        let currentHomeGame = Game(
            width: 19,
            height: 19,
            blackName: "Current Black",
            whiteName: "Current White",
            gameId: .OGS(41)
        )
        showHomesGame(currentHomeGame, showsCarousel: false, in: navigation)
        navigation.stack(for: .home).openProfile(playerID: 7)
        showPublicGamesGame(Game(
            width: 13,
            height: 13,
            blackName: "Public Black",
            whiteName: "Public White",
            gameId: .OGS(40)
        ), in: navigation)
        navigation.main.activity = ActivityRequest(source: .homeSearching, style: .sheet)
        navigation.home.showingSupporterTiers = true
        navigation.home.showingNewGameView = true
        navigation.home.showingPreferredSettings = true
        navigation.home.showingSettings = true

        navigation.handle(
            route: try XCTUnwrap(
                AppRoute(rootView: .home, ogsGameID: 42)
            )
        )

        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertNil(navigation.main.activity, "A link closes the Activity list.")
        XCTAssertFalse(navigation.home.showingSupporterTiers)
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertFalse(navigation.home.showingPreferredSettings)
        XCTAssertFalse(navigation.home.showingSettings)
        XCTAssertEqual(navigation.stack(for: .home).path, [.homeGame])
        XCTAssertEqual(navigation.gameLoading(in: .home), 42, "The link's page takes the place of Home's game at once.")
        XCTAssertNil(navigation.homesGame, "Home keeps no other record of its game.")
        XCTAssertEqual(navigation.homesGameShowsCarousel, false)
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [.publicGame], "Another tab keeps its screens.")
        XCTAssertEqual(navigation.publicGamesGame?.ogsID, 40)
    }

    @MainActor
    func testHomeRouteWithoutGameClearsCurrentDetail() throws {
        let navigation = NavigationService()
        showHomesGame(Game(
            width: 19,
            height: 19,
            blackName: "Black",
            whiteName: "White",
            gameId: .OGS(41)
        ), showsCarousel: false, in: navigation)

        navigation.handle(
            route: try XCTUnwrap(AppRoute(rootView: .home))
        )

        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertEqual(navigation.stack(for: .home).path, [])
        XCTAssertNil(navigation.homesGame)
    }

    @MainActor
    func testActiveGameTapReplacesHomesPageWithoutPoppingAndEndsItsLoad() throws {
        let navigation = NavigationService(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let currentGame = Game(
            width: 19,
            height: 19,
            blackName: "Current Black",
            whiteName: "Current White",
            gameId: .OGS(41)
        )
        let liveGame = Game(
            width: 9,
            height: 9,
            blackName: "Live Black",
            whiteName: "Live White",
            gameId: .OGS(42)
        )
        showHomesGame(currentGame, showsCarousel: false, in: navigation)
        navigation.requestGameOpen(
            try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 99))
        )
        XCTAssertEqual(navigation.gameLoading(in: .home), 99)

        // The current Home destination must remain presented throughout the
        // replacement; a path without it would start a competing back
        // navigation. Only the page of Home's route changes.
        let homePaths = Count(navigation.stack(for: .home).$path.dropFirst())
        var publishedHomeGameIDs = [Int?]()
        let observation = navigation.gameIDInFront.dropFirst().sink {
            publishedHomeGameIDs.append($0)
        }
        defer { observation.cancel() }

        navigation.goToActiveGame(game: liveGame)

        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertTrue(navigation.homesGame === liveGame)
        XCTAssertEqual(navigation.homesGameShowsCarousel, true)
        XCTAssertEqual(loads.cancelled, [99], "The load goes with the page it was for")
        XCTAssertEqual(homePaths.value, 0, "Home's path is never written")
        XCTAssertEqual(publishedHomeGameIDs, [liveGame.ogsID])
    }

    @MainActor
    func testAGamePickedOnHomeTakesThePlaceOfOneThatLoads() throws {
        let navigation = NavigationService(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let picked = Game(
            width: 19,
            height: 19,
            blackName: "Picked Black",
            whiteName: "Picked White",
            gameId: .OGS(41)
        )
        navigation.requestGameOpen(
            try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 99))
        )
        XCTAssertEqual(navigation.gameLoading(in: .home), 99)

        navigation.showHomeGame(picked, showsCarousel: false)

        XCTAssertEqual(loads.cancelled, [99], "The load must not replace the picked game when it would end.")
        XCTAssertTrue(navigation.homesGame === picked)
        XCTAssertEqual(navigation.homesGameShowsCarousel, false)
        XCTAssertEqual(navigation.stack(for: .home).path, [.homeGame])
    }

    @MainActor
    func testAGamePickedOnHomeLeavesOneThatLoadsInPublicGames() throws {
        let navigation = NavigationService()
        let picked = Game(
            width: 19,
            height: 19,
            blackName: "Picked Black",
            whiteName: "Picked White",
            gameId: .OGS(41)
        )
        navigation.requestGameOpen(
            try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 99))
        )

        navigation.showHomeGame(picked)

        XCTAssertEqual(navigation.gameLoading(in: .publicGames), 99)
        XCTAssertTrue(navigation.homesGame === picked)
    }

    @MainActor
    func testAGamePickedInPublicGamesTakesThePlaceOfOneThatLoads() throws {
        let navigation = NavigationService(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let picked = Game(
            width: 19,
            height: 19,
            blackName: "Picked Black",
            whiteName: "Picked White",
            gameId: .OGS(41)
        )
        navigation.requestGameOpen(
            try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 98))
        )
        navigation.showPublicGame(picked)
        XCTAssertEqual(navigation.gameLoading(in: .home), 98,
                       "A pick in Public games leaves the game that loads on Home.")

        navigation.requestGameOpen(
            try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 99))
        )
        navigation.showPublicGame(picked)

        XCTAssertEqual(loads.cancelled, [99], "The load must not replace the picked game when it would end.")
        XCTAssertTrue(navigation.publicGamesGame === picked)
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [.publicGame])
    }

    /// An open's game takes the place of Home's screens at once, Game
    /// history's too, and a game picked in Game history afterwards stays:
    /// the open's page went with Back, and its load with it.
    @MainActor
    func testAGamePickedInGameHistoryStaysAfterAnOpenToHome() throws {
        let navigation = NavigationService(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let home = navigation.stack(for: .home)
        home.present(.gameHistory)
        navigation.requestGameOpen(try route(.publicGames, game: 98))
        XCTAssertEqual(home.path, [.gameHistory], "An open to Public games leaves Game history")
        navigation.requestGameOpen(try route(.home, game: 99))
        XCTAssertEqual(home.path, [.homeGame])
        home.back()
        XCTAssertEqual(loads.cancelled, [99], "Back ends the load")

        let picked = makeGame(41)
        home.present(.gameHistory)
        navigation.showHistoryGame(picked)
        loads.answer(99, with: makeGame(99))
        XCTAssertTrue(navigation.historysGame === picked)
        XCTAssertEqual(home.path, [.gameHistory, .historyGame], "Over Game history")
        XCTAssertEqual(navigation.gameLoading(in: .publicGames), 98, "Public games' page loads on")
    }

    /// An open's game shows on the page its open put in the open's tab,
    /// unless another open's page took that page's place meanwhile. Only
    /// then is it known whether Home's game offers the picker.
    @MainActor
    func testAnOpensGameShowsOnItsPageWhenItComes() throws {
        let navigation = NavigationService(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        navigation.requestGameOpen(try route(.home, game: 40))
        navigation.requestGameOpen(try route(.home, game: 41))
        XCTAssertEqual(loads.cancelled, [40], "The second open's page took the first's place")
        loads.answer(40, with: makeGame(40))
        XCTAssertNil(navigation.homesGame, "An open whose place another took shows nothing")
        XCTAssertEqual(navigation.gameLoading(in: .home), 41)
        XCTAssertEqual(navigation.homesGameShowsCarousel, false, "No picker while the game loads")

        loads.answer(41, with: makeGame(41))
        XCTAssertEqual(navigation.homesGame?.ogsID, 41)
        XCTAssertEqual(navigation.homesGameShowsCarousel, true, "A game that has not finished shows its carousel")

        navigation.requestGameOpen(try route(.publicGames, game: 42))
        loads.answer(42, with: makeGame(42))
        XCTAssertEqual(navigation.publicGamesGame?.ogsID, 42)
        XCTAssertEqual(navigation.stack(for: .publicGames).pages[.publicGame]?.showsCarousel, true)
        XCTAssertEqual(navigation.homesGame?.ogsID, 41, "Home keeps its game")
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [.publicGame])

        navigation.requestGameOpen(try route(.home, game: 43))
        let finished = makeGame(43)
        finished.gamePhase = .finished
        loads.answer(43, with: finished)
        XCTAssertEqual(navigation.homesGame?.ogsID, 43)
        XCTAssertEqual(navigation.homesGameShowsCarousel, false, "A finished game shows none")
        XCTAssertEqual(loads.started, [40, 41, 42, 43], "Each game is fetched once")
    }

    /// A game the app has a copy of shows at once and is not fetched, with
    /// the picker as when it is fetched. A link to the game a tab shows takes
    /// the app's own copy, or keeps the one on screen where the app has none,
    /// and pops what was pushed over it.
    @MainActor
    func testAnOpensGameThatIsAtHandShowsAtOnce() throws {
        let navigation = NavigationService(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let finished = makeGame(43)
        finished.gamePhase = .finished
        loads.atHand = [42: makeGame(42), 43: finished]
        navigation.handle(route: try route(.home, game: 42))
        XCTAssertTrue(navigation.homesGame === loads.atHand[42])
        XCTAssertEqual(navigation.homesGameShowsCarousel, true)
        navigation.handle(route: try route(.home, game: 43))
        XCTAssertTrue(navigation.homesGame === finished)
        XCTAssertEqual(navigation.homesGameShowsCarousel, false, "A finished game shows none")

        let watched = makeGame(44)
        showPublicGamesGame(watched, in: navigation)
        navigation.stack(for: .publicGames).openProfile(playerID: 7)
        loads.atHand[44] = makeGame(44)
        navigation.handle(route: try route(.publicGames, game: 44))
        XCTAssertTrue(navigation.publicGamesGame === loads.atHand[44],
                      "The app's own copy comes first: the one on screen may no longer be connected")
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [.publicGame])
        loads.atHand = [:]
        let shown = try XCTUnwrap(navigation.publicGamesGame)
        navigation.handle(route: try route(.publicGames, game: 44))
        XCTAssertTrue(navigation.publicGamesGame === shown, "With none, the copy on screen stays")
        XCTAssertEqual(loads.started, [], "Nothing is fetched")
    }

    /// An open's game that comes while the window's account is covered by a
    /// superchat fills its page, and an open held under the cover, which
    /// came later, still runs once the cover lowers: a game that comes ends
    /// no open.
    @MainActor
    func testAGameThatComesLeavesTheOpenHeldUnderTheCover() throws {
        let cover = Cover(isRaised: false), loads = ControlledGameLoads()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        navigation.gameLoader = loads.loader
        navigation.requestGameOpen(try route(.home, game: 40))
        cover.isRaised = true
        navigation.goToActiveGame(game: makeGame(45))

        loads.answer(40, with: makeGame(40))
        XCTAssertEqual(navigation.homesGame?.ogsID, 40)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.homesGame?.ogsID, 45, "The open held under the cover runs")
    }

    /// The same while the window is being cleared for a later open: the game
    /// waits until that open has run, though nothing moves any more, and
    /// comes too late, as the open's page takes the place of its own.
    /// Without that wait it would show for the last looks of the clearing.
    @MainActor
    func testAGameThatComesAsTheWindowIsClearedLeavesTheOpenThatWaits() throws {
        let (navigation, covering) = coveredWindow(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        covering.goes()
        navigation.requestGameOpen(try route(.home, game: 40))
        covering.comesUp()
        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertTrue(navigation.isClearingTheWindow, "Home's page shows no game yet, so nothing changes in place")
        XCTAssertTrue(covering.isMoving)

        loads.answer(40, with: makeGame(40))
        XCTAssertEqual(navigation.gameLoading(in: .home), 40, "The page loads on while the sheet moves")
        covering.goes(looks: 1)
        XCTAssertEqual(navigation.gameLoading(in: .home), 40, "and once it has gone, until the open runs")
        covering.goes()
        XCTAssertEqual(navigation.homesGame?.ogsID, 45, "The open that waited runs")
        while covering.isLookedAt() {}
        XCTAssertEqual(navigation.homesGame?.ogsID, 45, "and the game that came shows nowhere")
    }

    @MainActor
    func testActiveGameTapReturnsHomeFromEveryOtherSection() throws {
        let liveGame = Game(
            width: 9,
            height: 9,
            blackName: "Live Black",
            whiteName: "Live White",
            gameId: .OGS(42)
        )

        for section in RootView.allCases where section != .home {
            let navigation = NavigationService()
            showPublicGamesGame(Game(
                width: 19,
                height: 19,
                blackName: "Public Black",
                whiteName: "Public White",
                gameId: .OGS(40)
            ), in: navigation)
            navigation.requestGameOpen(
                try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 99))
            )
            navigation.select(section)

            navigation.goToActiveGame(game: liveGame)

            XCTAssertEqual(navigation.rootView, .home, section.rawValue)
            XCTAssertTrue(navigation.homesGame === liveGame, section.rawValue)
            XCTAssertEqual(navigation.homesGameShowsCarousel, true, section.rawValue)
            XCTAssertEqual(navigation.stack(for: .publicGames).path, [.publicGame], section.rawValue)
            XCTAssertEqual(navigation.gameLoading(in: .publicGames), 99, "Its page loads on: \(section.rawValue)")
        }
    }

    @MainActor
    func testActiveGameTapDismissesTrackedSheetsAndGameHistory() {
        let navigation = NavigationService()
        let liveGame = Game(
            width: 9,
            height: 9,
            blackName: "Live Black",
            whiteName: "Live White",
            gameId: .OGS(42)
        )
        navigation.stack(for: .home).present(.gameHistory)
        navigation.showHistoryGame(Game(
            width: 19,
            height: 19,
            blackName: "History Black",
            whiteName: "History White",
            gameId: .OGS(40)
        ))
        navigation.openActivity(source: .activityBar, anchor: CGRect(x: 100, y: 60, width: 120, height: 44),
                                horizontalSizeClass: .regular)
        navigation.home.showingSupporterTiers = true
        navigation.home.showingNewGameView = true
        navigation.home.showingPreferredSettings = true
        navigation.home.showingSettings = true
        XCTAssertNotNil(navigation.main.activity)

        navigation.goToActiveGame(game: liveGame)

        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertTrue(navigation.homesGame === liveGame)
        XCTAssertEqual(navigation.homesGameShowsCarousel, true)
        XCTAssertEqual(navigation.stack(for: .home).path, [.homeGame],
                       "Home's game takes the place of Game history and its game, in one change.")
        XCTAssertNil(navigation.historysGame)
        XCTAssertNil(navigation.main.activity, "Opening a game closes the Activity list.")
        XCTAssertFalse(navigation.home.showingSupporterTiers)
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertFalse(navigation.home.showingPreferredSettings)
        XCTAssertFalse(navigation.home.showingSettings)
    }

    // MARK: - Opening the Activity list

    @MainActor
    func testActivityOpensAsASheetOrAPopoverByWidthAndPlace() {
        let navigation = NavigationService()
        let card = CGRect(x: 16, y: 120, width: 360, height: 52)

        navigation.openActivity(source: .homeSearching, anchor: card, horizontalSizeClass: .compact)
        let sheet = navigation.main.activity
        XCTAssertEqual(sheet?.style, .sheet, "A compact root screen gets the sheet.")
        XCTAssertEqual(sheet?.source, .homeSearching)
        XCTAssertEqual(sheet?.place, .root(isMessagesTab: false))

        navigation.openActivity(source: .homeSearching, anchor: card, horizontalSizeClass: .regular)
        XCTAssertEqual(navigation.main.activity?.style, .popover, "A regular width gets a popover.")
        XCTAssertEqual(navigation.main.activity?.anchor, card, "It is anchored where its opener was tapped.")
        XCTAssertNotEqual(navigation.main.activity?.sessionID, sheet?.sessionID, "Each request is a new session.")

        let game = ActivityModel.Place.game(id: 42, isOwnGame: true, isLive: true, isOver: false)
        navigation.activityPlaces.set(.init(place: game, root: .home, isOnTop: true), for: UUID())
        let settled = expectation(description: "The place settles a main-queue turn later.")
        DispatchQueue.main.async { settled.fulfill() }
        wait(for: [settled], timeout: 1)
        navigation.openActivity(source: .activityBar, horizontalSizeClass: .compact)
        XCTAssertEqual(navigation.main.activity?.style, .popover, "A game gets a popover at any width.")
        XCTAssertEqual(navigation.main.activity?.place, game)
    }

    @MainActor
    func testAnActivityPopoverFollowsOnlyItsOwnOpener() {
        let navigation = NavigationService()
        let bar = CGRect(x: 120, y: 60, width: 140, height: 44)
        let moved = bar.offsetBy(dx: 200, dy: 0)
        navigation.openActivity(source: .activityBar, anchor: bar, horizontalSizeClass: .regular)
        let session = navigation.main.activity?.sessionID

        navigation.moveActivityAnchor(to: moved, from: .nowSection)
        XCTAssertEqual(navigation.main.activity?.anchor, bar, "Another opener moves nothing.")
        navigation.moveActivityAnchor(to: moved, from: .activityBar)
        XCTAssertEqual(navigation.main.activity?.anchor, moved, "The popover follows its opener, as on rotation.")
        XCTAssertEqual(navigation.main.activity?.sessionID, session, "It is the same list.")

        navigation.openActivity(source: .homeSearching, anchor: bar, horizontalSizeClass: .compact)
        navigation.moveActivityAnchor(to: moved, from: .homeSearching)
        XCTAssertEqual(navigation.main.activity?.anchor, bar, "A sheet has nothing to follow.")

        let game = ActivityModel.Place.game(id: 42, isOwnGame: true, isLive: false, isOver: false)
        navigation.main.activity = ActivityRequest(source: .gameControl, style: .popover, place: game)
        navigation.moveActivityAnchor(to: moved, from: .gameControl)
        XCTAssertEqual(navigation.main.activity?.anchor, .zero,
                       "Game Detail tracks the control's anchor locally.")
    }

    // MARK: - Game detail display reset

    func testCrossingTheSpeedBoundaryRestoresDisplayDefaults() {
        // The in-game control's chip, its Zen circle and its popover's live
        // rows switch between speed classes in place, as the Activity bar's
        // live game and a link to a game the app has jump between them; each
        // starts again from the full game view.
        XCTAssertTrue(
            GameDetailDisplayReset.restoresDisplayDefaults(
                from: .correspondence,
                to: .live
            )
        )
        XCTAssertTrue(
            GameDetailDisplayReset.restoresDisplayDefaults(
                from: .correspondence,
                to: .blitz
            )
        )
        // The mirror case: a route into a correspondence game must not leave
        // Zen mode or Analyze on from the live game that was open.
        XCTAssertTrue(
            GameDetailDisplayReset.restoresDisplayDefaults(
                from: .live,
                to: .correspondence
            )
        )
        XCTAssertTrue(
            GameDetailDisplayReset.restoresDisplayDefaults(
                from: .blitz,
                to: .correspondence
            )
        )
    }

    func testSwitchingInsideOneSpeedClassKeepsDisplayChoices() {
        // These are the carousel and Next game, which never leave their speed
        // class, and the in-game control's switches from one live game to
        // another, in Zen too. A browsing session there keeps what the player
        // chose.
        XCTAssertFalse(
            GameDetailDisplayReset.restoresDisplayDefaults(
                from: .correspondence,
                to: .correspondence
            )
        )
        for from in [TimeControlSpeed.blitz, .rapid, .live] {
            for to in [TimeControlSpeed.blitz, .rapid, .live] {
                XCTAssertFalse(
                    GameDetailDisplayReset.restoresDisplayDefaults(
                        from: from,
                        to: to
                    ),
                    "\(from.rawValue) to \(to.rawValue)"
                )
            }
        }
    }

    func testUnknownSpeedIsTreatedAsACrossingOnlyAgainstAKnownOne() {
        // A game whose detail has not arrived yet is an external jump, not a
        // carousel move, so it restores the defaults…
        XCTAssertTrue(
            GameDetailDisplayReset.restoresDisplayDefaults(from: .correspondence, to: nil)
        )
        XCTAssertTrue(
            GameDetailDisplayReset.restoresDisplayDefaults(from: nil, to: .live)
        )
        // …while two unknowns say nothing, and must not disturb the view.
        XCTAssertFalse(
            GameDetailDisplayReset.restoresDisplayDefaults(from: nil, to: nil)
        )
    }

    /// The in-game control switches games in place on Home's route, across
    /// speed classes too: in a correspondence game its chip, or in Zen its
    /// circle, shows another live game on your move. Zen ends there, and the
    /// panels and the compact Chat board return; from one live game to
    /// another they stay.
    @MainActor
    func testASwitchInPlaceFromCorrespondenceToLiveRestoresDisplayDefaults() throws {
        let navigation = NavigationService()
        let correspondence = try displayResetGame(41, .Simple(perMove: 86_400))
        let live = try displayResetGame(42, .ByoYomi(mainTime: 600, periods: 3, periodTime: 30))
        let otherLive = try displayResetGame(43, .Fischer(initialTime: 1_800, timeIncrement: 30, maxTime: 1_800))
        showHomesGame(correspondence, in: navigation)
        let rule = GameControlSwitch(route: .homeGame, allowsActiveGamesCarousel: true)
        let speed = { (game: Game) in game.gameData?.timeControl.speed }
        let switchTo = { (game: Game) in
            rule.perform(game, on: .homeGame, in: nil, navigation: navigation) { _ in
                XCTFail("Home's route changes its game through the window")
            }
        }
        XCTAssertEqual(speed(correspondence), .correspondence)

        switchTo(live)
        var shown = try XCTUnwrap(navigation.homesGame)
        XCTAssertTrue(shown === live, "The switch happens in place.")
        XCTAssertEqual(navigation.stack(for: .home).path, [.homeGame])
        XCTAssertEqual(speed(live)?.isRealtime, true)
        XCTAssertTrue(GameDetailDisplayReset.restoresDisplayDefaults(from: speed(correspondence), to: speed(shown)),
                      "From correspondence to live, Zen ends, and the panels and the compact Chat board return.")

        switchTo(otherLive)
        shown = try XCTUnwrap(navigation.homesGame)
        XCTAssertTrue(shown === otherLive)
        XCTAssertFalse(GameDetailDisplayReset.restoresDisplayDefaults(from: speed(live), to: speed(shown)),
                       "From one live game to another, Zen and the panels stay.")
    }

    /// OGS can send a game without its speed tag. Such a game counts by the
    /// speed its clock gives on its board, as the service sorts it: from an
    /// untagged live game to another live game Zen and the panels stay, and
    /// from an untagged correspondence game to a live game they reset.
    func testAGameWithoutASpeedTagCountsByItsClock() throws {
        let untaggedLive = try displayResetGame(44, .ByoYomi(mainTime: 600, periods: 3, periodTime: 30), tagged: false)
        let untaggedCorrespondence = try displayResetGame(45, .Simple(perMove: 86_400), tagged: false)
        let live = try displayResetGame(42, .Fischer(initialTime: 1_800, timeIncrement: 30, maxTime: 1_800))
        XCTAssertNil(untaggedLive.gameData?.timeControl.speed, "The payload has no speed tag.")
        XCTAssertNil(untaggedCorrespondence.gameData?.timeControl.speed)
        XCTAssertEqual(untaggedLive.resolvedSpeed, .live)
        XCTAssertEqual(untaggedCorrespondence.resolvedSpeed, .correspondence)
        XCTAssertEqual(live.resolvedSpeed, live.gameData?.timeControl.speed, "A tag is taken as it is.")

        XCTAssertFalse(GameDetailDisplayReset.restoresDisplayDefaults(from: untaggedLive, to: live),
                       "From one live game to another, Zen and the panels stay.")
        XCTAssertFalse(GameDetailDisplayReset.restoresDisplayDefaults(from: live, to: untaggedLive))
        XCTAssertTrue(GameDetailDisplayReset.restoresDisplayDefaults(from: untaggedCorrespondence, to: live),
                      "From correspondence to live, Zen ends, and the panels and the compact Chat board return.")
        XCTAssertTrue(GameDetailDisplayReset.restoresDisplayDefaults(from: untaggedLive, to: untaggedCorrespondence))
    }

    /// The picker lists the user's games at the speed of the game on screen.
    /// For a game without a speed tag that speed is the one the service
    /// sorted it by, so the picker lists the game's own list.
    func testAGameWithoutASpeedTagHasTheSpeedOfTheListItIsIn() throws {
        let untaggedLive = try displayResetGame(44, .ByoYomi(mainTime: 600, periods: 3, periodTime: 30), tagged: false)
        let untaggedCorrespondence = try displayResetGame(45, .Simple(perMove: 86_400), tagged: false)
        var state = OGSService.BootstrapState()
        state.activeGames = [44: untaggedLive, 45: untaggedCorrespondence]
        let suite = "com.honganhkhoa.Surround.AppRouteTests.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let service = OGSService(
            environment: OGSEnvironment(rootURL: URL(string: "https://ogs.test")!),
            httpClient: OGSOfflineRejectingHTTPClient(), preferences: try XCTUnwrap(UserDefaults(suiteName: suite)),
            ogsWebsocket: OGSOfflineNoOpWebsocket(), connectsAutomatically: false,
            usesSurroundOverviewService: false, enablesAppSideEffects: false, startsTimers: false,
            installsObservers: false, initialState: state
        )
        XCTAssertTrue(service.liveGames.contains { $0 === untaggedLive })
        XCTAssertEqual(untaggedLive.resolvedSpeed?.isRealtime, true, "Its picker lists the live games.")
        XCTAssertTrue(service.sortedActiveCorrespondenceGames.contains { $0 === untaggedCorrespondence })
        XCTAssertEqual(untaggedCorrespondence.resolvedSpeed, .correspondence,
                       "Its picker lists the correspondence games.")
    }

    /// The fixture's 9×9 game with `system`'s clock, and OGS's speed tag
    /// unless `tagged` is false.
    private func displayResetGame(_ id: Int, _ system: TimeControlSystem, tagged: Bool = true) throws -> Game {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "game-27053412", withExtension: "json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var data = try decoder.decode(OGSGame.self, from: Data(contentsOf: url))
        data.gameId = id
        data.timeControl = system.timeControlObject
        if !tagged {
            data.timeControl.codingData.speed = nil
        }
        return Game(ogsGame: data)
    }

    @MainActor
    func testAPublicGameRouteTakesThePlaceOfThePublicGame() throws {
        let navigation = NavigationService()
        let currentPublicGame = Game(
            width: 19,
            height: 19,
            blackName: "Black",
            whiteName: "White",
            gameId: .OGS(41)
        )
        showPublicGamesGame(currentPublicGame, in: navigation)

        navigation.handle(
            route: try XCTUnwrap(
                AppRoute(rootView: .publicGames, ogsGameID: 42)
            )
        )

        XCTAssertEqual(navigation.rootView, .publicGames)
        XCTAssertNil(navigation.publicGamesGame, "The link's page takes the place of the game shown.")
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [.publicGame])
        XCTAssertEqual(navigation.gameLoading(in: .publicGames), 42)
    }

    /// A game open resets no other tab. It closes the window's sheets, whose
    /// flags UIKit's clearing has usually reset by then.
    @MainActor
    func testAGameOpenLeavesTheTabsAsTheyAre() throws {
        let navigation = NavigationService()
        let currentGame = Game(
            width: 19,
            height: 19,
            blackName: "Black",
            whiteName: "White",
            gameId: .OGS(41)
        )
        showHomesGame(currentGame, in: navigation)
        navigation.stack(for: .publicGames).openProfile(playerID: 7)
        navigation.home.showingNewGameView = true
        navigation.home.showingSettings = true
        navigation.home.showingPreferredSettings = true
        navigation.home.showingSupporterTiers = true
        navigation.main.accountSheet = .profile
        let stackChanges = countStackChanges(of: navigation)

        navigation.requestGameOpen(
            try XCTUnwrap(
                AppRoute(rootView: .home, ogsGameID: 42)
            )
        )

        XCTAssertEqual(navigation.gameLoading(in: .home), 42)
        XCTAssertEqual(stackChanges.value, 1, "Only the page of Home's game changes.")
        XCTAssertEqual(navigation.stack(for: .publicGames).path.count, 1)
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertFalse(navigation.home.showingSettings)
        XCTAssertFalse(navigation.home.showingPreferredSettings)
        XCTAssertFalse(navigation.home.showingSupporterTiers)
        XCTAssertNil(navigation.main.accountSheet)
    }

    @MainActor
    func testAGameOpenClosesTheActivityListOverIt() throws {
        let navigation = NavigationService()
        navigation.openActivity(source: .nowSection, anchor: CGRect(x: 10, y: 20, width: 44, height: 44),
                                horizontalSizeClass: .regular)
        XCTAssertNotNil(navigation.main.activity)

        // A challenge accepted on Home finished while the list was open.
        navigation.requestGameOpen(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 42)))

        XCTAssertNil(navigation.main.activity, "The game opens in the window, so the list over it closes.")
        XCTAssertEqual(navigation.gameLoading(in: .home), 42)
    }

    @MainActor
    func testChallengeReplyOpensFromItsOwnOrDismissedSheet() {
        for dismissed in [false, true] {
            let navigation = NavigationService(), loads = ControlledGameLoads()
            navigation.gameLoader = loads.loader
            navigation.home.showingNewGameView = true
            let open = navigation.openerForChallenge()
            if dismissed { navigation.home.showingNewGameView = false }
            open(42)
            XCTAssertFalse(navigation.home.showingNewGameView)
            XCTAssertEqual(navigation.gameLoading(in: .home), 42)
            loads.answer(42, with: makeGame(42))
            XCTAssertEqual(navigation.homesGame?.ogsID, 42)
        }
    }

    @MainActor
    func testLiveMatchFollowsTheSearchThroughNewGameAndActivity() {
        for showActivity in [false, true] {
            let navigation = NavigationService()
            navigation.home.showingNewGameView = true
            let open = navigation.openerForLiveMatch { _ in
                XCTFail("The search is still visible")
                return false
            }
            navigation.home.showingNewGameView = false
            if showActivity {
                navigation.openActivity(source: .homeSearching, horizontalSizeClass: .regular)
            } else {
                navigation.home.showingNewGameView = true
            }
            XCTAssertTrue(open(42))
            XCTAssertFalse(navigation.home.showingNewGameView)
            XCTAssertNil(navigation.main.activity)
            XCTAssertEqual(navigation.gameLoading(in: .home), 42)
        }
    }

    @MainActor
    func testLiveMatchProtectsANewDraftAndLaterGamePicks() {
        for canOpenWindow in [false, true] {
            let navigation = NavigationService()
            var requests: [GameWindowID] = []
            let open = navigation.openerForLiveMatch { requests.append($0); return canOpenWindow }
            let sheet = StackRouter(), draft = ChallengeDraft()
            navigation.home.showingNewGameView = true
            navigation.hostAppeared(UUID(), of: sheet, inSelectedTab: true)
            sheet.formDraft = draft
            XCTAssertEqual(open(42), canOpenWindow)
            XCTAssertEqual(requests, [.game(42)])
            XCTAssertTrue(navigation.home.showingNewGameView)
            XCTAssertTrue(sheet.formDraft === draft)
            XCTAssertNil(navigation.gameLoading(in: .home))

            sheet.formDraft = nil
            navigation.home.showingNewGameView = false
            let later = navigation.openerForLiveMatch { requests.append($0); return canOpenWindow }
            navigation.showHomeGame(makeGame(41))
            XCTAssertEqual(later(43), canOpenWindow)
            XCTAssertEqual(requests, [.game(42), .game(43)])
            XCTAssertEqual(navigation.homesGame?.ogsID, 41)
            let stale = navigation.openerForLiveMatch { _ in
                XCTFail("The searching window closed")
                return true
            }
            navigation.windowClosed()
            XCTAssertFalse(stale(44))
            XCTAssertNil(navigation.gameLoading(in: .home))
        }
    }

    @MainActor
    func testChallengeReplyCannotClearANewerSheetOrAReusedWindow() {
        let (navigation, window) = coveredWindow()
        navigation.home.showingNewGameView = true
        let open = navigation.openerForChallenge()
        navigation.home.showingNewGameView = false
        navigation.home.showingNewGameView = true
        let replacement = navigation.home.newGamePresentation
        open(42)
        XCTAssertEqual(navigation.home.newGamePresentation, replacement)
        XCTAssertNil(navigation.gameLoading(in: .home))
        XCTAssertTrue(window.dismissals.isEmpty, "Check the origin before asking UIKit to close anything.")

        navigation.home.showingNewGameView = false
        navigation.home.showingPreferredSettings = true
        open(42)
        XCTAssertTrue(navigation.home.showingPreferredSettings)
        XCTAssertTrue(window.dismissals.isEmpty)
        navigation.home.showingPreferredSettings = false
        window.goes()
        navigation.windowClosed()
        open(42)
        XCTAssertNil(navigation.gameLoading(in: .home))
        navigation.openerForChallenge()(43)
        XCTAssertEqual(navigation.gameLoading(in: .home), 43)
    }

    @MainActor
    func testChallengeReplyRechecksTheActivityListWhenTheCoverLowers() {
        let cover = Cover()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        func activity() -> ActivityRequest {
            ActivityRequest(source: .nowSection, style: .popover,
                            anchor: CGRect(x: 8, y: 8, width: 44, height: 44))
        }
        navigation.main.activity = activity()
        navigation.openerForChallenge()(42)
        XCTAssertNotNil(navigation.heldInternalNavigation)
        let replacement = activity()
        navigation.main.activity = replacement
        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.main.activity, replacement)
        XCTAssertNil(navigation.gameLoading(in: .home))
        navigation.openerForChallenge()(43)
        XCTAssertEqual(navigation.gameLoading(in: .home), 43)
        XCTAssertNil(navigation.main.activity)
    }

    @MainActor
    func testAnEarlierInvitationCannotReplaceANewerAcceptedGame() throws {
        for loading in [false, true] {
            let navigation = NavigationService(), loads = ControlledGameLoads()
            navigation.gameLoader = loads.loader
            let first = navigation.openerForChallenge()
            let second = navigation.openerForChallenge()
            if loading { first(41) }
            second(42)
            XCTAssertEqual(navigation.gameLoading(in: .home), 42)
            if loading {
                XCTAssertEqual(loads.cancelled, [41])
                loads.answer(41, with: makeGame(41))
                XCTAssertEqual(navigation.gameLoading(in: .home), 42)
            }
            loads.answer(42, with: makeGame(42))
            if !loading { first(41) }
            XCTAssertNil(navigation.gameLoading(in: .home))
            XCTAssertEqual(navigation.homesGame?.ogsID, 42)
        }
    }

    @MainActor
    func testChallengeRepliesKeepTheMostRecentSuccessfulChoiceUnderACover() {
        let cover = Cover()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let first = navigation.openerForChallenge()
        let second = navigation.openerForChallenge()
        _ = navigation.openerForChallenge() // No game came back.
        second(42)
        first(41)
        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.gameLoading(in: .home), 42)
    }

    @MainActor
    func testPickingAPublicGamePreventsALateInvitationFromTakingFocus() {
        let navigation = NavigationService()
        let open = navigation.openerForChallenge()
        navigation.select(.publicGames)
        navigation.showPublicGame(makeGame(41))
        open(42)
        XCTAssertNil(navigation.gameLoading(in: .home))
        XCTAssertEqual(navigation.rootView, .publicGames)
        XCTAssertEqual(navigation.publicGamesGame?.ogsID, 41)
    }

    @MainActor
    func testChallengeReplyProtectsLaterGameChoicesAndEditsWhileClearing() throws {
        let navigation = NavigationService()
        let stale = navigation.openerForChallenge()
        navigation.showHomeGame(makeGame(41))
        stale(42)
        XCTAssertNil(navigation.gameLoading(in: .home))
        let stack = navigation.stack(for: .home)
        let page = try XCTUnwrap(stack.pages[.homeGame])
        for kind in [StackRouter.GameEdit.Kind.stone, .study] {
            for whileClearing in [false, true] {
                let window = Covering()
                navigation.windowPresentations = window
                navigation.looksAgain = window.looksAgain
                let open = navigation.openerForChallenge()
                if whileClearing {
                    open(42)
                    XCTAssertTrue(navigation.isClearingTheWindow)
                }
                let owner = UUID()
                stack.reportGameEdit(.init(ticket: page.ticket, kind: kind), owner: owner)
                if !whileClearing { open(42) }
                window.goes()
                XCTAssertFalse(navigation.isClearingTheWindow)
                XCTAssertNil(navigation.gameLoading(in: .home))
                XCTAssertEqual(navigation.homesGame?.ogsID, 41)
                stack.reportGameEdit(nil, owner: owner)
            }
        }
        let open = navigation.openerForChallenge()
        navigation.demoGames.open(NSObject())
        open(42)
        XCTAssertNotNil(navigation.demoGames.presentation)
        XCTAssertNil(navigation.gameLoading(in: .home))
    }

    /// A link followed again while its game loads, or after it could not be
    /// loaded, loads it anew on a page of its own.
    @MainActor
    func testARepeatedLinkGivesThePageANewTicket() throws {
        let navigation = NavigationService(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let home = navigation.stack(for: .home), link = try route(.home, game: 42)
        navigation.handle(route: link)
        let first = try XCTUnwrap(home.pages[.homeGame]?.ticket)
        navigation.handle(route: link)
        let second = try XCTUnwrap(home.pages[.homeGame]?.ticket)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(loads.cancelled, [42], "The first load ends")
        loads.fail(42)
        XCTAssertEqual(home.pages[.homeGame]?.isLoading, false)
        navigation.handle(route: link)
        XCTAssertEqual(navigation.gameLoading(in: .home), 42, "A link to a page that failed loads it again")
        XCTAssertEqual(loads.started, [42, 42, 42])
        loads.answer(42, with: makeGame(42))
        XCTAssertEqual(navigation.homesGame?.ogsID, 42)
    }

    // MARK: A list's page and its load

    /// The two lists whose games an open puts on a page of its own.
    private static let lists: [(tab: RootView, route: StackRoute)] = [(.home, .homeGame), (.publicGames, .publicGame)]

    /// Try again on a list's page whose game could not be loaded: a new
    /// ticket and one more load, or the app's own copy, if there is one by
    /// now, with the picker as the open would have shown it.
    @MainActor
    func testTryAgainOnAListsPageLoadsItAgain() throws {
        for (tab, route) in Self.lists {
            let navigation = NavigationService(), loads = ControlledGameLoads()
            navigation.gameLoader = loads.loader
            let stack = navigation.stack(for: tab)
            navigation.handle(route: try self.route(tab, game: 42))
            loads.fail(42)
            let failed = try XCTUnwrap(stack.pages[route])
            XCTAssertFalse(failed.isLoading, "\(tab)")
            XCTAssertEqual(failed.gameID, 42, "\(tab)")

            navigation.retryPage(at: route, in: stack)
            XCTAssertEqual(navigation.gameLoading(in: tab), 42, "\(tab)")
            XCTAssertNotEqual(stack.pages[route]?.ticket, failed.ticket, "\(tab)")
            XCTAssertEqual(loads.started, [42, 42], "\(tab)")
            loads.fail(42)
            loads.atHand = [42: makeGame(42)]
            navigation.retryPage(at: route, in: stack)
            XCTAssertTrue(stack.pages[route]?.game === loads.atHand[42], "\(tab): the app has a copy by now")
            XCTAssertEqual(stack.pages[route]?.showsCarousel, true, "\(tab)")
            XCTAssertEqual(loads.started, [42, 42], "\(tab): and fetches nothing")
            XCTAssertEqual(stack.path, [route], "\(tab)")
        }
    }

    /// A load that failed shows the game all the same where the app has it by
    /// then, as the socket can bring it while the request runs.
    @MainActor
    func testALoadThatFailsShowsTheGameTheAppHasByThen() throws {
        for (tab, route) in Self.lists {
            let navigation = NavigationService(), loads = ControlledGameLoads()
            navigation.gameLoader = loads.loader
            navigation.handle(route: try self.route(tab, game: 42))
            loads.atHand = [42: makeGame(42)]
            loads.fail(42)
            let page = navigation.stack(for: tab).pages[route]
            XCTAssertTrue(page?.game === loads.atHand[42], "\(tab)")
            XCTAssertEqual(page?.showsCarousel, true, "\(tab): with the picker, as the open would have shown it")
        }
    }

    /// VoiceOver hears how the load of a page ended, every time, while the
    /// person is on that page: not under another screen, nor on another tab.
    @MainActor
    func testVoiceOverHearsHowTheLoadOfThePageOnScreenEnded() throws {
        let navigation = NavigationService(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        var heard: [NavigationService.PageEnding] = []
        navigation.saysHowAPageEnded = { _, ending in heard.append(ending) }
        let home = navigation.stack(for: .home), view = UUID()
        home.hostAppeared(view, inSelectedTab: true)

        navigation.handle(route: try route(.home, game: 42))
        XCTAssertEqual(heard, [], "The push says that a page came")
        loads.fail(42)
        navigation.retryPage(at: .homeGame, in: home)
        loads.fail(42)
        XCTAssertEqual(heard, [.failed, .failed], "Try again that fails again is said again")
        navigation.retryPage(at: .homeGame, in: home)
        loads.answer(42, with: makeGame(42))
        XCTAssertEqual(heard, [.failed, .failed, .shown])

        navigation.handle(route: try route(.home, game: 43))
        home.openProfile(playerID: 7)
        loads.answer(43, with: makeGame(43))
        XCTAssertEqual(navigation.homesGame?.ogsID, 43)
        navigation.handle(route: try route(.home, game: 44))
        home.tabChanged(for: view, isSelected: false)
        loads.fail(44)
        home.tabChanged(for: view, isSelected: true)
        navigation.handle(route: try route(.home, game: 45))
        home.back()
        loads.fail(45)
        XCTAssertEqual(heard.count, 3, "Nobody is on these pages")
    }

    /// What covers a page keeps its ending from VoiceOver: a sheet over a
    /// tab's page, and a superchat's cover over any. A sheet does not cover
    /// the page on its own stack.
    @MainActor
    func testVoiceOverHearsNothingOfAPageThatIsCovered() throws {
        for (what, isTabs, hasSheet, isRaised, isHeard) in [
            ("A tab's page", true, false, false, true), ("A tab's page under a sheet", true, true, false, false),
            ("A sheet's own page", false, true, false, true), ("A tab's page under a superchat", true, false, true, false),
            ("A sheet's own page under a superchat", false, true, true, false),
        ] {
            let navigation = NavigationService(), loads = ControlledGameLoads()
            let covering = Covering(), cover = Cover(isRaised: isRaised)
            if hasSheet { navigation.windowPresentations = covering }
            navigation.navigationHold = NavigationHold(store: SuperchatStore(preferences: nil),
                                                       isCovered: { cover.isRaised })
            navigation.gameLoader = loads.loader
            var heard: [NavigationService.PageEnding] = []
            navigation.saysHowAPageEnded = { _, ending in heard.append(ending) }
            let stack = isTabs ? navigation.stack(for: .home) : StackRouter()
            navigation.hostAppeared(UUID(), of: stack, inSelectedTab: true)
            stack.put(.loading(gameID: 42), at: .game(42), .onTop, by: .test)

            navigation.loadPage(at: .game(42), in: stack)
            loads.fail(42)
            navigation.retryPage(at: .game(42), in: stack)
            loads.answer(42, with: makeGame(42))

            XCTAssertNotNil(stack.pages[.game(42)]?.game, "\(what): the page has its game all the same")
            XCTAssertEqual(heard, isHeard ? [.failed, .shown] : [], what)
        }
    }

    /// A load can end while the person closes a sheet over its page.
    /// VoiceOver hears it once the sheet has gone.
    @MainActor
    func testAnEndingIsSaidOnceTheSheetHasGone() throws {
        let navigation = NavigationService(), covering = Covering(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        var heard: [NavigationService.PageEnding] = []
        navigation.saysHowAPageEnded = { _, ending in heard.append(ending) }
        navigation.hostAppeared(UUID(), of: navigation.stack(for: .home), inSelectedTab: true)

        navigation.handle(route: try route(.home, game: 42))
        navigation.windowPresentations = covering
        navigation.looksAgain = covering.looksAgain
        covering.isMoving = true
        loads.fail(42)
        XCTAssertEqual(heard, [], "The sheet is still going")
        covering.goes(looks: 1)
        XCTAssertEqual(heard, [.failed])
    }

    /// Back from a page that loads ends its load, and a game that comes
    /// after all shows nowhere. A link to another tab leaves the page where
    /// it is: it loads on, and its game comes to it.
    @MainActor
    func testBackFromALoadingPageEndsItsLoad() throws {
        for (tab, gameRoute) in Self.lists {
            let navigation = NavigationService(), loads = ControlledGameLoads()
            navigation.gameLoader = loads.loader
            navigation.handle(route: try route(tab, game: 42))
            navigation.stack(for: tab).back()
            XCTAssertEqual(loads.cancelled, [42], "\(tab)")
            loads.answer(42, with: makeGame(42))
            XCTAssertEqual(navigation.stack(for: tab).path, [], "\(tab)")
            XCTAssertTrue(navigation.stack(for: tab).pages.isEmpty, "\(tab)")

            navigation.handle(route: try route(tab, game: 43))
            // Use a second tab on every platform. Settings has its own window on Mac.
            let elsewhere: RootView = tab == .home ? .publicGames : .home
            navigation.handle(route: try route(elsewhere))
            XCTAssertEqual(navigation.rootView, elsewhere)
            XCTAssertEqual(loads.cancelled, [42], "\(tab): a link elsewhere")
            XCTAssertEqual(navigation.gameLoading(in: tab), 43, "\(tab)")
            loads.answer(43, with: makeGame(43))
            XCTAssertEqual(navigation.stack(for: tab).pages[gameRoute]?.game?.ogsID, 43, "\(tab)")
            XCTAssertEqual(navigation.rootView, elsewhere, "\(tab): the game that comes moves nothing")
        }
    }

    /// An open whose game has to be fetched never changes Home's game in
    /// place: its page would take the place of Game Detail, and of the
    /// control that a closing popover hangs from. It waits for the window to
    /// be cleared, as an open to another screen does.
    @MainActor
    func testAFetchedGameNeverChangesHomesGameInPlaceDuringAClear() throws {
        let (navigation, covering) = coveredWindow(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        showHomesGame(41, in: navigation)
        navigation.handle(route: try route(.home, game: 43))
        XCTAssertEqual(navigation.homesGame?.ogsID, 41, "Home's game stays while the window is cleared")
        XCTAssertEqual(loads.started, [])
        covering.goes()
        XCTAssertEqual(navigation.gameLoading(in: .home), 43)

        let (shown, underway) = coveredWindow()
        showHomesGame(41, in: shown)
        shown.gameLoader = loads.loader
        shown.handle(route: try route(.home, game: 41))
        XCTAssertNil(shown.heldInternalNavigation, "A link to the game on screen changes nothing, so it runs at once")
        XCTAssertEqual(shown.homesGame?.ogsID, 41)
        XCTAssertEqual(underway.dismissals, [true], "and clears the window all the same")
    }

    // MARK: - Held navigation under a moderator superchat cover

    /// One window's cover, which the test raises and lowers.
    private final class Cover {
        var isRaised: Bool
        init(isRaised: Bool = true) { self.isRaised = isRaised }
    }

    /// Counts what a publisher sends from now on.
    private final class Count {
        private(set) var value = 0
        private var observation: AnyCancellable?

        init<Sent: Publisher>(_ publisher: Sent) where Sent.Failure == Never {
            observation = publisher.sink { [unowned self] _ in self.value += 1 }
        }
    }

    /// A window whose navigation waits while its cover is raised, as the
    /// window's root sets it up. Windows of one store share its tap tickets.
    private func window(store: SuperchatStore, cover: Cover) -> NavigationService {
        let navigation = NavigationService()
        navigation.navigationHold = NavigationHold(store: store, isCovered: { cover.isRaised })
        return navigation
    }

    /// Each game open that runs puts a page of its own, with a ticket of its
    /// own, in its tab's list, however the tab's stack stands.
    @MainActor
    private func countGameOpens(of navigation: NavigationService) -> Count {
        Count(Publishers.MergeMany(Self.lists.map { tab, route in
            navigation.stack(for: tab).$pages.map { $0[route]?.ticket }.removeDuplicates().dropFirst().compactMap { $0 }
        }))
    }

    /// Every change of the window's stacks: of a path, or of a page.
    @MainActor
    private func countStackChanges(of navigation: NavigationService) -> Count {
        Count(Publishers.MergeMany(RootView.allCases.flatMap { tab -> [AnyPublisher<Void, Never>] in
            let stack = navigation.stack(for: tab)
            return [stack.$path.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                    stack.$pages.dropFirst().map { _ in () }.eraseToAnyPublisher()]
        }))
    }

    private func route(_ rootView: RootView, game: Int? = nil) throws -> AppRoute {
        try XCTUnwrap(AppRoute(rootView: rootView, ogsGameID: game))
    }

    private func link(_ rootView: RootView, game: Int? = nil) throws -> URL {
        try XCTUnwrap(route(rootView, game: game).url())
    }

    private func makeGame(_ id: Int) -> Game {
        Game(width: 9, height: 9, blackName: "Black", whiteName: "White", gameId: .OGS(id))
    }

    @MainActor
    func testRoutesWaitWhileCovered() throws {
        let cover = Cover(isRaised: false)
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        // What the window shows when the cover rises: a public game that
        // loads, a Home game and tracked sheets.
        navigation.requestGameOpen(try route(.publicGames, game: 40))
        let homeGame = makeGame(41)
        showHomesGame(homeGame, in: navigation)
        navigation.home.showingNewGameView = true
        navigation.home.showingSettings = true
        let activity = ActivityRequest(source: .nowSection, style: .popover,
                                       anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
        navigation.main.activity = activity
        navigation.main.accountSheet = .profile
        let stackChanges = countStackChanges(of: navigation)
        cover.isRaised = true
        let publishes = Count(navigation.objectWillChange)

        XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 42)), "A held link is still handled.")
        XCTAssertTrue(navigation.handle(appURL: try link(.settings)))
        XCTAssertFalse(navigation.handle(appURL: URL(string: "surround://home/0")!))
        navigation.handle(route: try route(.home, game: 43))
        navigation.requestGameOpen(try route(.home, game: 44))
        navigation.openMessagesInbox()
        navigation.goToActiveGame(game: makeGame(45))

        XCTAssertEqual(navigation.rootView, .publicGames)
        XCTAssertEqual(navigation.gameLoading(in: .publicGames), 40)
        XCTAssertTrue(navigation.homesGame === homeGame)
        XCTAssertTrue(navigation.home.showingNewGameView)
        XCTAssertTrue(navigation.home.showingSettings)
        XCTAssertEqual(navigation.main.activity, activity, "The Activity list stays as it was.")
        XCTAssertEqual(navigation.main.accountSheet, .profile)
        XCTAssertEqual(stackChanges.value, 0, "Holding changes no stack.")
        XCTAssertEqual(publishes.value, 0, "Holding publishes nothing, so nothing redraws.")
        XCTAssertEqual(navigation.heldTap?.route, try route(.settings), "The window keeps its latest valid tap.")
        guard case .activeGame(let held)? = navigation.heldInternalNavigation else {
            return XCTFail("The window keeps its latest internal open.")
        }
        XCTAssertEqual(held.ogsID, 45)
    }

    // MARK: An open first clears the window

    /// What covers a window's screens, for tests. It stays until the test
    /// says that it has gone, and the service looks at it when the test says.
    @MainActor
    private final class Covering: WindowPresentations {
        private(set) var names = ["A sheet"]
        var isMoving = false
        var screenLeaves = false
        /// Whether UIKit takes its time to show a change of the window's tab,
        /// until the test says that it has (`tabIsShown()`). Otherwise the
        /// window's clock ends at once.
        var tabTakesTime = false
        private var tabWaits: [() -> Void] = []
        /// The dismissals asked for: whether each was animated.
        private(set) var dismissals: [Bool] = []
        /// The looks the service asked for, oldest first. Each is its own, as
        /// in the app: a clear's and a game page's answer's wait side by side.
        private var nextLooks: [() -> Void] = []

        /// UIKit starts to close it, and ignores another dismissal meanwhile.
        func dismiss(animated: Bool) {
            dismissals.append(animated)
            isMoving = true
        }

        func waitsForTheTab(_ end: @escaping () -> Void) {
            if tabTakesTime { tabWaits.append(end) } else { end() }
        }
        func tabIsShown() {
            while !tabWaits.isEmpty { tabWaits.removeFirst()() }
        }
        func comesUp() { names = ["A sheet"] }
        func looksAgain(_ look: @escaping () -> Void) { nextLooks.append(look) }

        /// The service takes the oldest look it asked for. Says whether it was
        /// to take one.
        @discardableResult
        func isLookedAt() -> Bool {
            guard !nextLooks.isEmpty else { return false }
            nextLooks.removeFirst()()
            return true
        }

        /// UIKit took everything away and no screen slides, and the service
        /// looks until it knows: each round, every look it had asked for.
        func goes(looks: Int = NavigationService.emptyLooksInARow) {
            names = []
            isMoving = false
            screenLeaves = false
            for _ in 0..<looks {
                let round = nextLooks
                nextLooks = []
                for look in round { look() }
            }
        }
    }

    /// A window with something over its screens: a sheet, a popover, an
    /// alert, a menu or the system's share sheet. The navigation cannot tell
    /// which.
    @MainActor
    private func coveredWindow() -> (NavigationService, Covering) {
        let navigation = NavigationService(), covering = Covering()
        navigation.windowPresentations = covering
        navigation.looksAgain = covering.looksAgain
        navigation.tabChange = TabChangeClock(wait: covering.waitsForTheTab)
        return (navigation, covering)
    }

    /// Every way to open something, each to a place of its own.
    private var everyOpen: [(name: String, open: @MainActor (NavigationService) throws -> Void,
                             hasRun: @MainActor (NavigationService) -> Bool)] {
        [
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.home, game: 43))) },
             { $0.gameLoading(in: .home) == 43 }),
            ("A found match", { $0.handle(route: try self.route(.home, game: 44)) },
             { $0.gameLoading(in: .home) == 44 }),
            ("An accepted challenge's game", { $0.requestGameOpen(try self.route(.home, game: 45)) },
             { $0.gameLoading(in: .home) == 45 }),
            ("A row of the list", { $0.openGame(46) },
             { $0.gameLoading(in: .home) == 46 }),
            ("The bar's game", { $0.goToActiveGame(game: self.makeGame(47)) },
             { $0.homesGame?.ogsID == 47 }),
            ("All messages", { $0.openMessagesInbox() },
             { $0.rootView == .privateMessages }),
        ]
    }

    /// An open takes away whatever covers the window and runs once nothing
    /// is left. A game pushed while a sheet or a popover opens or closes can
    /// get a second set of bar items from SwiftUI, in no bar, whose copy of
    /// the game's control asks for its popover too.
    @MainActor
    func testEveryOpenFirstClearsTheWindow() throws {
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            navigation.select(.publicGames)
            showPublicGamesGame(makeGame(41), in: navigation)
            let stackChanges = countStackChanges(of: navigation)
            let publishes = Count(navigation.objectWillChange)

            try open(navigation)

            XCTAssertEqual(covering.dismissals, [true], "\(name) clears the window")
            XCTAssertTrue(covering.isLookedAt())
            XCTAssertFalse(hasRun(navigation), "\(name) waits for that")
            XCTAssertEqual(navigation.rootView, .publicGames, name)
            XCTAssertEqual(navigation.publicGamesGame?.ogsID, 41, name)
            XCTAssertEqual(stackChanges.value, 0, "\(name): waiting changes no stack")
            XCTAssertEqual(publishes.value, 0, "\(name): waiting publishes nothing, so nothing redraws")

            covering.goes()

            XCTAssertTrue(hasRun(navigation), "\(name) runs once nothing is left")
            XCTAssertNotEqual(navigation.rootView, .publicGames, name)
            XCTAssertNil(navigation.heldInternalNavigation, name)
            XCTAssertEqual(covering.dismissals, [true], name)
            XCTAssertFalse(covering.isLookedAt(), "\(name): the looking ends with it")
        }
    }

    /// The demo game is the window's: kept, its request would have another
    /// screen present the demo again, over what the open shows. It ends as
    /// the window starts to be cleared, and a later one as the open runs.
    @MainActor
    func testEveryOpenEndsTheDemoGame() throws {
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            navigation.demoGames.open(NSObject())
            try open(navigation)
            XCTAssertNil(navigation.demoGames.presentation, "\(name) ends the demo")
            navigation.demoGames.open(NSObject())
            covering.goes()
            XCTAssertNil(navigation.demoGames.presentation, "\(name): and one that opened meanwhile")
            XCTAssertTrue(hasRun(navigation), name)
        }
    }

    /// With nothing over the window's screens, and its tab at rest, an open
    /// runs at once.
    @MainActor
    func testAnOpenInAClearWindowRunsAtOnce() throws {
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            covering.goes()
            try open(navigation)
            XCTAssertTrue(hasRun(navigation), name)
            XCTAssertEqual(covering.dismissals, [], name)
        }
    }

    /// As you go back, UIKit takes the screen from its stack at once, and
    /// SwiftUI writes the stack's path a moment later, for a swipe once the
    /// finger lets go. An open that comes in between waits, one that only
    /// changes Home's game too: that game is on its way out, and would take
    /// the open's with it.
    @MainActor
    func testEveryOpenWaitsWhileAScreenLeaves() throws {
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            covering.goes()
            showHomesGame(41, in: navigation)
            covering.screenLeaves = true
            let stackChanges = countStackChanges(of: navigation)

            try open(navigation)
            XCTAssertTrue(covering.isLookedAt())
            XCTAssertEqual(stackChanges.value, 0, "\(name) waits")
            navigation.stack(for: .home).swiftUIWrites([])
            XCTAssertTrue(covering.isLookedAt())
            XCTAssertFalse(hasRun(navigation), "\(name) waits until the list is back")

            covering.goes()
            XCTAssertTrue(hasRun(navigation), "\(name) runs then")
            XCTAssertNil(navigation.heldInternalNavigation, name)
            XCTAssertEqual(covering.dismissals, [], "\(name): UIKit has nothing to close")
        }
    }

    /// An open can come in the very moment in which the tab changes, as an
    /// accepted challenge's game can just as a link leaves Home. It waits
    /// until UIKit has had time to show that change. Run at once, that game
    /// would stay on Home's path after Back, and no later game would show.
    @MainActor
    func testEveryOpenWaitsUntilTheTabBeforeItIsOnScreen() throws {
        let changes: [(name: String, changesTheTab: @MainActor (NavigationService) throws -> Void)] = [
            ("the person's tab", { $0.tabSelection.wrappedValue = .publicGames }),
            ("a link's tab", { XCTAssertTrue($0.handle(appURL: try self.link(.publicGames))) }),
        ]
        for (change, changesTheTab) in changes {
            for (name, open, hasRun) in everyOpen {
                let (navigation, covering) = coveredWindow(), context = "\(name) after \(change)"
                covering.goes()
                covering.tabTakesTime = true
                try changesTheTab(navigation)
                let stackChanges = countStackChanges(of: navigation)

                try open(navigation)
                XCTAssertTrue(covering.isLookedAt(), context)
                XCTAssertEqual(navigation.rootView, .publicGames, "\(context) waits")
                XCTAssertEqual(stackChanges.value, 0, context)

                covering.tabIsShown()
                covering.goes()
                XCTAssertTrue(hasRun(navigation), "\(context) runs then")
                XCTAssertTrue(navigation.tabChange.isRunning, "\(context): its own tab counts too")
                XCTAssertEqual(covering.dismissals, [], "\(context): UIKit has nothing to close")
                XCTAssertFalse(covering.isLookedAt(), "\(context): the looking ends")
            }
        }
    }

    /// An open that only changes the game an earlier one has just shown on
    /// Home changes no tab and no path. It waits for no tab, so nobody sees
    /// the earlier game first, and nothing that comes up meanwhile is closed.
    @MainActor
    func testAnOpenThatOnlyChangesHomesGameWaitsForNoTab() throws {
        let (navigation, covering) = coveredWindow(), loads = ControlledGameLoads()
        loads.atHand = [43: makeGame(43), 45: makeGame(45)]
        navigation.gameLoader = loads.loader
        covering.goes()
        navigation.select(.publicGames)
        covering.tabTakesTime = true
        navigation.handle(route: try route(.home, game: 43))
        XCTAssertTrue(navigation.tabChange.isRunning)

        navigation.requestGameOpen(try route(.home, game: 45))
        XCTAssertEqual(navigation.homesGame?.ogsID, 45)
        XCTAssertFalse(navigation.isClearingTheWindow)
        XCTAssertFalse(covering.isLookedAt())
    }

    /// Only another tab starts the window's clock, and UIKit gets at least a
    /// tenth of a second to show it.
    @MainActor
    func testTheWindowsClockRunsATenthOfASecondFromAChangeOfTab() {
        let navigation = NavigationService()
        navigation.select(navigation.rootView)
        XCTAssertFalse(navigation.tabChange.isRunning, "That tab is in front already")

        let start = DispatchTime.now().uptimeNanoseconds
        navigation.select(.publicGames)
        XCTAssertTrue(navigation.tabChange.isRunning)
        let latest = Date(timeIntervalSinceNow: 60)
        while navigation.tabChange.isRunning, Date() < latest {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertFalse(navigation.tabChange.isRunning)
        XCTAssertGreaterThan(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9, 0.09)
    }

    /// A change of tab counts until two waits have passed, one after the
    /// other, and another change starts them again.
    @MainActor
    func testTheClockOfAChangeOfTabWaitsTwice() {
        var waits: [() -> Void] = []
        let clock = TabChangeClock { waits.append($0) }
        XCTAssertFalse(clock.isRunning)

        clock.start()
        XCTAssertTrue(clock.isRunning)
        XCTAssertEqual(waits.count, 1, "The second wait begins as the first one ends")
        waits.removeFirst()()
        XCTAssertTrue(clock.isRunning)
        XCTAssertEqual(waits.count, 1)

        clock.start()
        waits.removeFirst()()
        XCTAssertTrue(clock.isRunning, "The earlier change's second wait ends nothing")
        XCTAssertEqual(waits.count, 1)
        waits.removeFirst()()
        XCTAssertTrue(clock.isRunning)
        waits.removeFirst()()
        XCTAssertFalse(clock.isRunning)
        XCTAssertTrue(waits.isEmpty)
    }

    /// Signed out there is no Profile and no Messages. A link to one shows
    /// Home's list, and never selects the other tab: MainView would take that
    /// back before UIKit had shown it, and with Profile that broke Home's
    /// stack.
    @MainActor
    func testALinkToAnAccountsTabShowsHomeToAGuest() throws {
        for isSignedIn in [false, true] {
            for tab in [RootView.profile, .privateMessages] {
                for start in [RootView.home, .publicGames] {
                    let navigation = NavigationService(), ogs = OGSService.previewInstance()
                    let context = "\(tab) from \(start), signed in: \(isSignedIn)"
                    ogs.isLoggedIn = isSignedIn
                    navigation.attach(ogs)
                    showHomesGame(41, in: navigation)
                    navigation.select(start)
                    var tabs: [RootView] = []
                    let changes = navigation.$rootView.dropFirst().sink { tabs.append($0) }

                    XCTAssertTrue(navigation.handle(appURL: try link(tab)), context)
                    XCTAssertEqual(tabs, isSignedIn ? [tab] : start == .home ? [] : [.home], context)
                    XCTAssertEqual(navigation.stack(for: .home).path, isSignedIn ? [.homeGame] : [], context)
                    changes.cancel()
                }
            }
        }
    }

    /// The person can choose a tab as an open is about to run. The open waits
    /// for that change too, and then runs.
    @MainActor
    func testAnOpenWaitsForATabThatIsChosenAsItWaits() throws {
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            covering.tabTakesTime = true
            try open(navigation)
            covering.goes(looks: NavigationService.emptyLooksInARow - 1)
            navigation.select(.publicGames)
            XCTAssertTrue(covering.isLookedAt())
            XCTAssertEqual(navigation.rootView, .publicGames, "\(name) waits")

            covering.tabIsShown()
            covering.goes()
            XCTAssertTrue(hasRun(navigation), "\(name) runs then")
            XCTAssertFalse(covering.isLookedAt(), "\(name): the looking ends")
        }
    }

    /// A finger can hold a screen for as long as it likes. The open runs then
    /// after the longest clearing, once.
    @MainActor
    func testAnOpenRunsAnywayWhileAScreenIsHeld() {
        let (navigation, covering) = coveredWindow()
        covering.goes()
        covering.screenLeaves = true
        navigation.openMessagesInbox()
        for _ in 1..<NavigationService.longestClearing { XCTAssertTrue(covering.isLookedAt()) }
        XCTAssertEqual(navigation.rootView, .home)
        covering.isLookedAt()
        XCTAssertEqual(navigation.rootView, .privateMessages)
        XCTAssertFalse(covering.isLookedAt(), "The looking ends")
        XCTAssertFalse(navigation.isClearingTheWindow)
    }

    /// Several opens can come while the window is being cleared, such as a
    /// link and then the answer to an accepted challenge. UIKit is asked
    /// once, and the latest open runs.
    @MainActor
    func testTheLatestOpenRunsOnceTheWindowIsClear() throws {
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            navigation.select(.publicGames)
            for (_, earlier, _) in everyOpen { try earlier(navigation) }
            try open(navigation)
            XCTAssertEqual(covering.dismissals, [true], name)
            XCTAssertTrue(navigation.isClearingTheWindow, "\(name): no review prompt now")

            covering.goes()
            XCTAssertFalse(navigation.isClearingTheWindow, name)
            let ran = everyOpen.filter { $0.hasRun(navigation) }.map(\.name)
            XCTAssertTrue(hasRun(navigation), name)
            XCTAssertEqual(ran, [name], "and none of the others")
        }
    }

    /// An open that waits leaves the page of the one before it as it is, a
    /// game that still loads too, until it runs. That game, coming
    /// meanwhile, changes neither the clearing nor the open that waits: it
    /// waits itself while the list is closing, and then fills its own page,
    /// if that is still there.
    @MainActor
    func testAnOpenThatWaitsTakesThePlaceOfAPageThatLoads() throws {
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow(), loads = ControlledGameLoads()
            navigation.gameLoader = loads.loader
            covering.goes()
            navigation.requestGameOpen(try route(.home, game: 40))
            covering.comesUp()

            try open(navigation)
            XCTAssertEqual(navigation.gameLoading(in: .home), 40, "\(name): game 40's page loads on")
            loads.answer(40, with: makeGame(40))
            XCTAssertEqual(navigation.gameLoading(in: .home), 40, "\(name): its game waits while the list closes")
            covering.goes()
            XCTAssertTrue(hasRun(navigation), "\(name) ran in its turn")
            while covering.isLookedAt() {}
            XCTAssertTrue(hasRun(navigation), "\(name): game 40, coming after all, takes no place")
            if navigation.rootView == .home { XCTAssertNotEqual(navigation.homesGame?.ogsID, 40, name) }
        }
    }

    /// An open that only changes the game Home's route already shows pushes
    /// no screen, so it runs at once: a row of that game's control's popover
    /// changes the game as the popover closes. It still clears the window,
    /// so a link to the game you are in closes that game's Settings. The
    /// app has a copy of each game here: one it has to fetch waits
    /// (`testAFetchedGameNeverChangesHomesGameInPlaceDuringAClear`).
    @MainActor
    func testAnOpenThatChangesHomesGameInPlaceRunsAtOnce() throws {
        let loads = ControlledGameLoads()
        loads.atHand = [43: makeGame(43), 45: makeGame(45)]
        let opens: [(String, @MainActor (NavigationService) throws -> Void, Int)] = [
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.home, game: 43))) }, 43),
            ("An accepted challenge's game", { $0.requestGameOpen(try self.route(.home, game: 45)) }, 45),
            ("A row of the popover", { $0.goToActiveGame(game: self.makeGame(47)) }, 47),
        ]
        for (name, open, game) in opens {
            let (navigation, covering) = coveredWindow()
            navigation.gameLoader = loads.loader
            showHomesGame(41, in: navigation)
            let stackChanges = countStackChanges(of: navigation), opens = countGameOpens(of: navigation)

            try open(navigation)
            XCTAssertEqual(covering.dismissals, [true], name)
            XCTAssertEqual(navigation.homesGame?.ogsID, game, "\(name) runs at once")
            XCTAssertNil(navigation.heldInternalNavigation, name)
            let ran = stackChanges.value
            XCTAssertEqual(opens.value, 1, name)

            covering.goes()
            XCTAssertEqual(stackChanges.value, ran, "\(name): nothing is left to run")
            XCTAssertEqual(opens.value, 1, "\(name) does not run again")
            XCTAssertEqual(navigation.homesGame?.ogsID, game, name)
        }
        XCTAssertEqual(loads.started, [], "Nothing is fetched")

        // It takes the place of one that waits.
        let (navigation, covering) = coveredWindow()
        showHomesGame(41, in: navigation)
        navigation.openMessagesInbox()
        navigation.goToActiveGame(game: makeGame(47))
        XCTAssertEqual(navigation.homesGame?.ogsID, 47)
        covering.goes()
        XCTAssertEqual(navigation.rootView, .home, "All messages never runs")
    }

    /// Home's game changes in place only while it is the screen on top of
    /// Home's stack, and Home the tab on screen. With a profile pushed over
    /// it the same open pops the profile, so it waits, and with no game on
    /// Home's stack it pushes one. The window reads its own Home stack, with
    /// or without Home's views, which these tests never build: Home's views
    /// used to tell it, and before they did it took Home's game to be on
    /// top.
    @MainActor
    func testAHomeGameThatIsNotOnTopDoesNotChangeInPlace() throws {
        let (navigation, covering) = coveredWindow()
        showHomesGame(41, in: navigation)
        navigation.stack(for: .home).openProfile(playerID: 7)
        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(navigation.homesGame?.ogsID, 41, "A profile covers Home's game")
        covering.goes()
        XCTAssertEqual(navigation.homesGame?.ogsID, 45)

        let (unshown, underway) = coveredWindow()
        unshown.goToActiveGame(game: makeGame(45))
        XCTAssertNil(unshown.homesGame, "Home's stack shows no game: the open pushes one")
        underway.goes()
        XCTAssertEqual(unshown.homesGame?.ogsID, 45)

        let (elsewhere, overIt) = coveredWindow()
        elsewhere.select(.publicGames)
        showHomesGame(41, in: elsewhere)
        elsewhere.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(elsewhere.homesGame?.ogsID, 41, "Home is not on screen")
        overIt.goes()
        XCTAssertEqual(elsewhere.homesGame?.ogsID, 45)
    }

    /// Should something never leave the window, the open runs all the same,
    /// once, after the longest clearing, and the next one asks again.
    @MainActor
    func testAnOpenRunsAnywayWhenSomethingWouldNotGo() throws {
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            navigation.select(.publicGames)
            try open(navigation)
            for _ in 1..<NavigationService.longestClearing { XCTAssertTrue(covering.isLookedAt()) }
            XCTAssertFalse(hasRun(navigation), "\(name) waits until the last look")
            covering.isLookedAt()
            XCTAssertTrue(hasRun(navigation), name)
            XCTAssertFalse(covering.isLookedAt(), "\(name): the looking ends")
            XCTAssertEqual(covering.dismissals, [true], "\(name) does not ask a second time")

            covering.isMoving = false
            navigation.select(.publicGames)
            navigation.openMessagesInbox()
            XCTAssertEqual(covering.dismissals, [true, true], "\(name): the next open does")
            XCTAssertEqual(navigation.rootView, .publicGames, name)
        }
    }

    /// UIKit ignores a dismissal while something is on its way in or out, so
    /// it is asked once that has settled, and again whenever something new
    /// has come up: from the fourth time on without the animation.
    @MainActor
    func testUIKitIsAskedOnceNothingMoves() throws {
        let (navigation, covering) = coveredWindow()
        covering.isMoving = true
        navigation.openMessagesInbox()
        covering.isLookedAt()
        XCTAssertEqual(covering.dismissals, [], "A sheet is still opening")
        for _ in 1...5 {
            covering.isMoving = false
            covering.isLookedAt()
        }
        XCTAssertEqual(covering.dismissals, [true, true, true, false, false])
        covering.goes()
        XCTAssertEqual(navigation.rootView, .privateMessages)
    }

    /// SwiftUI keeps back a sheet that is asked for under another one, and
    /// shows it a moment after that one has gone. An open that ran in that
    /// moment would have the sheet open over it.
    @MainActor
    func testASheetThatWaitedUnderAnotherGoesToo() throws {
        let (navigation, covering) = coveredWindow()
        navigation.openMessagesInbox()
        covering.goes(looks: NavigationService.emptyLooksInARow - 1)
        XCTAssertNotEqual(navigation.rootView, .privateMessages, "Another sheet may still come")
        XCTAssertEqual(covering.dismissals, [true], "Nothing is there to close")

        covering.comesUp()
        XCTAssertTrue(covering.isLookedAt())
        XCTAssertEqual(covering.dismissals, [true, true], "The second closes like the first")
        covering.goes(looks: NavigationService.emptyLooksInARow - 1)
        XCTAssertNotEqual(navigation.rootView, .privateMessages, "The looks count from the start again")
        XCTAssertTrue(covering.isLookedAt())
        XCTAssertEqual(navigation.rootView, .privateMessages)
    }

    /// Under a moderator's message an open neither runs nor clears the
    /// window. It does both once the message has been answered, also when
    /// the message came up while the window was being cleared.
    @MainActor
    func testAnOpenHeldUnderTheCoverThenClearsTheWindow() throws {
        let cover = Cover(isRaised: true)
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let covering = Covering()
        navigation.windowPresentations = covering
        navigation.looksAgain = covering.looksAgain

        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(covering.dismissals, [], "Under the cover the window stays as it was")
        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(covering.dismissals, [true])
        XCTAssertNil(navigation.homesGame, "The open waits for the window")

        cover.isRaised = true
        covering.goes()
        XCTAssertNil(navigation.homesGame, "Covered again as the window is clear")
        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.homesGame?.ogsID, 45)
    }

    /// A window that closes drops the open that waited, and looks no more.
    @MainActor
    func testAWindowThatClosesRunsNothing() throws {
        let (navigation, covering) = coveredWindow()
        navigation.goToActiveGame(game: makeGame(45))
        navigation.windowClosed()
        XCTAssertTrue(covering.isLookedAt())
        XCTAssertFalse(covering.isLookedAt())
        covering.goes()
        XCTAssertNil(navigation.homesGame)

        navigation.goToActiveGame(game: makeGame(46))
        XCTAssertEqual(navigation.homesGame?.ogsID, 46, "Its next open runs")
    }

    /// A window that closes starts each of its tabs over, and none of its
    /// stacks is active, whether or not its views have gone. The tab stays
    /// selected and Home keeps its game, as the window always kept them for
    /// when it comes back. So does a sheet of Home's, but Preferred Settings
    /// comes back on its list.
    @MainActor
    func testAWindowThatClosesStartsItsTabsOver() {
        let navigation = NavigationService()
        navigation.goToActiveGame(game: makeGame(45))
        let home = navigation.stack(for: .home), about = navigation.stack(for: .about)
        home.openProfile(playerID: 7)
        about.openProfile(playerID: 8)
        navigation.hostAppeared(UUID(), of: home, inSelectedTab: true)
        navigation.home.preferredSettingsStartsWithNewSetting = true
        navigation.home.showingPreferredSettings = true

        navigation.windowClosed()

        XCTAssertTrue(navigation.home.showingPreferredSettings)
        XCTAssertFalse(navigation.home.preferredSettingsStartsWithNewSetting)
        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertEqual(home.path, [.homeGame])
        XCTAssertEqual(navigation.homesGame?.ogsID, 45)
        XCTAssertFalse(home.isActive)
        XCTAssertEqual(about.path, [])
    }

    /// The stack of a sheet starts over with its window too: the sheet's
    /// views stay when the window closes under it, and its game would keep
    /// its connection. Another window's sheet stays as it is.
    @MainActor
    func testAWindowThatClosesStartsItsSheetsOver() {
        let window = NavigationService(), other = NavigationService()
        let sheets = [window, other].map { navigation in
            let sheet = StackRouter()
            sheet.openProfile(playerID: 7)
            navigation.hostAppeared(UUID(), of: sheet, inSelectedTab: true)
            return sheet
        }

        window.windowClosed()

        XCTAssertEqual(sheets[0].path, [])
        XCTAssertFalse(sheets[0].isActive, "Its game lets go of its connection")
        XCTAssertEqual(sheets[1].path.count, 1)
        XCTAssertTrue(sheets[1].isActive)
    }

    /// A game the user picks while the window is being cleared for an open,
    /// as in the moment between a sheet going and the open running, is the
    /// latest thing they asked for. The open that waited never runs: of
    /// whatever kind, it would replace the pick, in its tab or by taking the
    /// window to another.
    @MainActor
    func testAPickWhileTheWindowIsClearedEndsTheOpenThatWaits() throws {
        let picks: [(name: String, rootView: RootView,
                     pick: @MainActor (NavigationService, StackRouter, Game) -> Void,
                     shown: @MainActor (NavigationService, StackRouter) -> Game?)] = [
            ("A pick on Home", .home, { nav, _, game in nav.showHomeGame(game) }, { nav, _ in nav.homesGame }),
            ("A pick in Public games", .publicGames,
             { nav, _, game in nav.showPublicGame(game) }, { nav, _ in nav.publicGamesGame }),
            ("A pick in Game history", .home,
             { nav, _, game in nav.showHistoryGame(game) }, { nav, _ in nav.historysGame }),
            ("A pick on a profile on Home", .home,
             { nav, stack, game in stack.openGame(game, using: nav) }, { _, stack in self.topGame(of: stack) }),
            ("A pick on a profile in Public games", .publicGames,
             { nav, stack, game in stack.openGame(game, using: nav) }, { _, stack in self.topGame(of: stack) }),
        ]
        for (pickName, rootView, pick, shown) in picks {
            for (name, open, hasRun) in everyOpen {
                let (navigation, covering) = coveredWindow()
                navigation.select(rootView)
                let stack = stackWithAProfile(on: rootView, in: navigation)
                try open(navigation)
                // UIKit has taken the sheet away; one more look has to find nothing.
                covering.goes(looks: NavigationService.emptyLooksInARow - 1)
                XCTAssertFalse(hasRun(navigation), "\(name) waits")
                let picked = makeGame(41)

                pick(navigation, stack, picked)
                XCTAssertTrue(navigation.isClearingTheWindow, "\(pickName) after \(name): the clearing goes on")
                covering.goes()

                XCTAssertFalse(hasRun(navigation), "\(pickName) ends \(name), which never runs")
                XCTAssertTrue(shown(navigation, stack) === picked, "\(pickName) stays after \(name)")
                XCTAssertEqual(navigation.rootView, rootView, "\(pickName) after \(name)")
                XCTAssertFalse(navigation.isClearingTheWindow, "\(pickName) after \(name)")
                XCTAssertFalse(covering.isLookedAt(), "\(pickName) after \(name): the looking ends")
            }
        }
    }

    /// An open that comes after the pick is later still: it waits for the
    /// clearing under way, and runs once the window is clear. The pick is in
    /// Public games: after one on Home, once Home's stack shows the game, an
    /// open to Home of a game that the app has at hand would only change it,
    /// and run at once.
    @MainActor
    func testAnOpenAfterAPickWaitsAndRuns() throws {
        let (navigation, covering) = coveredWindow()
        navigation.select(.publicGames)
        navigation.goToActiveGame(game: makeGame(45))
        // UIKit has taken the sheet away, so a clearing that the pick ended
        // would leave nothing for the next open to wait for.
        covering.goes(looks: NavigationService.emptyLooksInARow - 1)
        navigation.showPublicGame(makeGame(41))
        navigation.openGame(46)
        XCTAssertNil(navigation.gameLoading(in: .home), "It waits for the clearing under way")
        XCTAssertEqual(covering.dismissals, [true], "UIKit is asked once")

        covering.goes()
        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertEqual(navigation.gameLoading(in: .home), 46, "Only the latest open runs")
        XCTAssertEqual(navigation.publicGamesGame?.ogsID, 41, "Public games keeps the pick")
    }

    /// The control of Home's game switches it in place, which is a pick on
    /// Home: an open that waits never runs. With Home's game on top an open
    /// waits that leaves the game, or whose game has to be fetched; one that
    /// only changes the game runs at once.
    @MainActor
    func testASwitchByHomesGameControlEndsTheOpenThatWaits() throws {
        let opens: [(name: String, open: @MainActor (NavigationService) throws -> Void,
                     hasRun: @MainActor (NavigationService) -> Bool)] = [
            ("A link to Home", { XCTAssertTrue($0.handle(appURL: try self.link(.home))) },
             { $0.homesGame == nil }),
            ("A link to a public game", { XCTAssertTrue($0.handle(appURL: try self.link(.publicGames, game: 43))) },
             { $0.gameLoading(in: .publicGames) == 43 }),
            ("All messages", { $0.openMessagesInbox() }, { $0.rootView == .privateMessages }),
        ]
        for (name, open, hasRun) in opens {
            let (navigation, covering) = coveredWindow()
            showHomesGame(40, in: navigation)
            try open(navigation)
            covering.goes(looks: NavigationService.emptyLooksInARow - 1)
            XCTAssertFalse(hasRun(navigation), "\(name) waits")
            let picked = makeGame(41)

            GameControlSwitch.inPlace.perform(picked, on: .homeGame, in: nil, navigation: navigation) { _ in
                XCTFail("Home's route changes its game through the window")
            }
            covering.goes()

            XCTAssertFalse(hasRun(navigation), "The switch ends \(name), which never runs")
            XCTAssertTrue(navigation.homesGame === picked, "The switch stays after \(name)")
            XCTAssertEqual(navigation.rootView, .home, name)
            XCTAssertFalse(covering.isLookedAt(), "\(name): the looking ends")
        }
    }

    /// A game picked in a sheet or a popover, as on a profile there, goes
    /// with it as the window is cleared, so the open that waits still runs.
    @MainActor
    func testAPickInASheetLeavesTheOpenThatWaits() throws {
        let (navigation, covering) = coveredWindow()
        navigation.goToActiveGame(game: makeGame(45))
        stackWithAProfile(on: nil, in: navigation).openGame(makeGame(41), using: navigation)
        covering.goes()
        XCTAssertEqual(navigation.homesGame?.ogsID, 45, "The open runs")
    }

    /// A game picked on a profile goes over the page that an open left
    /// loading below it, which loads on: Back leads there. The game that
    /// comes for that page moves nothing.
    @MainActor
    func testAPickOnAProfileGoesOverAPageThatLoads() throws {
        let navigation = NavigationService(), loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        navigation.requestGameOpen(try route(.home, game: 99))
        stackWithAProfile(on: nil, in: navigation).openGame(makeGame(41), using: navigation)
        stackWithAProfile(on: .publicGames, in: navigation).openGame(makeGame(41), using: navigation)
        XCTAssertEqual(navigation.gameLoading(in: .home), 99, "A pick in a sheet, or on another tab, leaves it")

        let home = stackWithAProfile(on: .home, in: navigation)
        home.openGame(makeGame(41), using: navigation)
        XCTAssertEqual(topGame(of: home)?.ogsID, 41)
        let path = home.path
        XCTAssertEqual(path.first, .homeGame, "The page that loads is still below")
        loads.answer(99, with: makeGame(99))
        XCTAssertEqual(home.path, path, "Its game moves nothing")
        XCTAssertEqual(navigation.homesGame?.ogsID, 99, "and fills the page below")
        XCTAssertEqual(topGame(of: home)?.ogsID, 41)

        let biography = stackWithAProfile(on: .home, in: navigation)
        biography.openGame(gameID: 42, using: navigation)
        XCTAssertEqual(biography.path.last, .game(42), "A biography's game link is a pick too")
        XCTAssertEqual(biography.pages[.game(42)]?.isLoading, true)
    }

    /// Picking the game below a profile again returns to it, and is a pick
    /// all the same: the open that waits never runs. The window's own Home
    /// stack knows its tab before any view of it appears: views used to
    /// tell it as they appeared.
    @MainActor
    func testAPickOfTheGameBelowAProfileEndsTheOpenThatWaits() throws {
        let (navigation, covering) = coveredWindow()
        let stack = navigation.stack(for: .home)
        let picked = makeGame(41)
        stack.openGame(picked, using: navigation)
        stack.openProfile(playerID: 7)
        navigation.goToActiveGame(game: makeGame(45))
        covering.goes(looks: NavigationService.emptyLooksInARow - 1)

        stack.openGame(picked, using: navigation)
        covering.goes()

        XCTAssertEqual(stack.path, [.game(41)], "It returns to the game below the profile")
        XCTAssertNil(navigation.homesGame, "The open that waited never runs")
        XCTAssertFalse(navigation.isClearingTheWindow)
    }

    /// The window's own stack of a tab, or with nil a sheet's, with a profile
    /// on top.
    @MainActor
    private func stackWithAProfile(on rootView: RootView?, in navigation: NavigationService) -> StackRouter {
        let stack = rootView.map { navigation.stack(for: $0) } ?? StackRouter()
        stack.openProfile(playerID: 7)
        return stack
    }

    /// Home shows `game` alone on its stack, as a pick leaves it, with none
    /// of a pick's other effects.
    @MainActor
    private func showHomesGame(_ game: Game, showsCarousel: Bool = true, in navigation: NavigationService) {
        navigation.stack(for: .home).put(.shown(game), showsCarousel: showsCarousel, at: .homeGame, .alone, by: .test)
    }

    @MainActor
    private func showHomesGame(_ id: Int, in navigation: NavigationService) {
        showHomesGame(makeGame(id), in: navigation)
    }

    /// Public games shows `game` alone on its stack, as a pick leaves it.
    @MainActor
    private func showPublicGamesGame(_ game: Game, in navigation: NavigationService) {
        navigation.stack(for: .publicGames).put(.shown(game), showsCarousel: true, at: .publicGame, .alone, by: .test)
    }

    /// Each tab has one stack, the window's, made with it and kept for its
    /// life, and each knows its tab. A window's stacks are its own.
    @MainActor
    func testEachTabHasOneStackThatKnowsItsTab() {
        let navigation = NavigationService(), other = NavigationService()
        var stacks = Set<ObjectIdentifier>()
        for tab in RootView.allCases {
            let stack = navigation.stack(for: tab)
            XCTAssertEqual(stack.tabRoot, tab)
            XCTAssertTrue(stack === navigation.stack(for: tab), "\(tab) keeps its stack")
            XCTAssertFalse(stack === other.stack(for: tab), "\(tab): each window has its own")
            stacks.insert(ObjectIdentifier(stack))
        }
        XCTAssertEqual(stacks.count, RootView.allCases.count)
        XCTAssertNil(StackRouter().tabRoot, "A sheet's stack is no tab's")
    }

    /// Messages and Profile show the account's own screens: as the account
    /// changes their stacks go back to their roots, and no other tab's
    /// does. The same account set again changes nothing. A window ties
    /// itself to its own account once, however often its root is built, and
    /// keeps that tie.
    @MainActor
    func testAnAccountChangeEmptiesMessagesAndProfile() {
        let navigation = NavigationService(), ogs = OGSService.previewInstance()
        let other = OGSService.previewInstance()
        ogs.user = OGSUser(username: "First", id: 101)
        other.user = OGSUser(username: "Elsewhere", id: 201)
        navigation.attach(ogs)
        navigation.attach(ogs)
        navigation.attach(other)
        let tabs: [RootView] = [.home, .privateMessages, .profile]
        for tab in tabs { navigation.stack(for: tab).openProfile(playerID: 7) }
        let messagesPaths = Count(navigation.stack(for: .privateMessages).$path.dropFirst())

        ogs.user = OGSUser(username: "First", id: 101)
        other.user = OGSUser(username: "Elsewhere too", id: 202)
        for tab in tabs {
            XCTAssertEqual(navigation.stack(for: tab).path.count, 1,
                           "\(tab): the same account, and another window's")
        }

        ogs.user = OGSUser(username: "Second", id: 102)
        XCTAssertEqual(messagesPaths.value, 1, "Messages' stack is emptied once")
        XCTAssertEqual(navigation.stack(for: .privateMessages).path, [])
        XCTAssertEqual(navigation.stack(for: .profile).path, [])
        XCTAssertEqual(navigation.stack(for: .home).path.count, 1, "Home keeps its screens")

        navigation.stack(for: .profile).openProfile(playerID: 7)
        ogs.user = nil
        XCTAssertEqual(navigation.stack(for: .profile).path, [], "Signing out is a change too")
    }

    /// The game on top of a stack.
    @MainActor
    private func topGame(of stack: StackRouter) -> Game? {
        guard let route = stack.path.last, case .game = route else { return nil }
        return stack.pages[route]?.game
    }

    /// A game page's answer waits while something is on its way in or out
    /// of the window, as an open does, and then fills the page.
    @MainActor
    func testAGamePagesAnswerWaitsWhileAPresentationMoves() {
        let (navigation, covering) = coveredWindow()
        let loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let stack = navigation.stack(for: .profile)
        stack.openProfile(playerID: 7)
        stack.openGame(gameID: 90_101, using: navigation)
        covering.isMoving = true
        loads.answer(90_101, with: NavigationProbe.game(90_101))
        XCTAssertEqual(stack.pages[.game(90_101)]?.isLoading, true, "It waits while the sheet moves")
        XCTAssertTrue(covering.isLookedAt())
        XCTAssertEqual(stack.pages[.game(90_101)]?.isLoading, true, "and looks again")
        covering.isMoving = false
        XCTAssertTrue(covering.isLookedAt())
        XCTAssertEqual(stack.pages[.game(90_101)]?.game?.ogsID, 90_101)
        XCTAssertFalse(covering.isLookedAt(), "Then it looks no more")
    }

    /// An answer that waits while a presentation moves fills only the page
    /// its load was for: not the page that took its place, as you went Back
    /// and followed the same link again, or as a new account loaded the page
    /// again. It changes no stack either; the new load fills the page where
    /// it stands, under whatever was pushed over it.
    @MainActor
    func testAWaitingAnswerFillsNoPageThatTookItsPlace() {
        let gameID = 90_301
        for change in ["Back, then the same link", "A new account"] {
            let (navigation, covering) = coveredWindow()
            let ogs = OGSService.previewInstance()
            ogs.user = OGSUser(username: "First", id: 101)
            navigation.attach(ogs)
            let loads = ControlledGameLoads()
            navigation.gameLoader = loads.loader
            let stack = navigation.stack(for: .home)
            stack.openProfile(playerID: 7)
            stack.openGame(gameID: gameID, using: navigation)
            covering.isMoving = true
            loads.answer(gameID, with: NavigationProbe.game(gameID))
            XCTAssertEqual(stack.pages[.game(gameID)]?.isLoading, true, "\(change): the answer waits")

            if change == "A new account" {
                ogs.user = OGSUser(username: "Second", id: 102)
            } else {
                stack.remove(.game(gameID))
                stack.openGame(gameID: gameID, using: navigation)
            }
            XCTAssertEqual(loads.started, [gameID, gameID], "\(change): the page loads again")
            let path = stack.path
            covering.isMoving = false
            XCTAssertTrue(covering.isLookedAt(), "\(change): the waiting answer looks again")
            XCTAssertEqual(stack.pages[.game(gameID)]?.isLoading, true, "\(change): and fills nothing")
            XCTAssertEqual(stack.path, path, "\(change): nor moves anything")
            XCTAssertFalse(covering.isLookedAt(), "\(change): then it looks no more")

            stack.openProfile(playerID: 8)
            let covered = stack.path
            loads.answer(gameID, with: NavigationProbe.game(gameID))
            XCTAssertEqual(stack.pages[.game(gameID)]?.game?.ogsID, gameID, "\(change): the new load fills it")
            XCTAssertEqual(stack.path, covered, "\(change): under the profile pushed over it")
        }
    }

    /// A new account loads again each game page whose game has not come, in
    /// every stack of the window, a sheet's too; a page that shows a public
    /// game keeps it. Messages' and Profile's stacks are emptied as before,
    /// and their pages' loads end.
    @MainActor
    func testANewAccountLoadsAgainEachPageWhoseGameHasNotCome() throws {
        let navigation = NavigationService(), ogs = OGSService.previewInstance()
        ogs.user = OGSUser(username: "First", id: 101)
        navigation.attach(ogs)
        let loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let home = navigation.stack(for: .home), sheet = StackRouter()
        navigation.hostAppeared(UUID(), of: sheet, inSelectedTab: true)
        let profile = navigation.stack(for: .profile)
        let (loading, failed, shown, inASheet, onProfile) = (90_201, 90_202, 90_203, 90_204, 90_205)
        for (stack, gameID) in [(home, loading), (home, failed), (home, shown), (sheet, inASheet), (profile, onProfile)] {
            stack.openProfile(playerID: gameID)
            stack.openGame(gameID: gameID, using: navigation)
        }
        loads.fail(failed)
        loads.answer(shown, with: try game(shown, isPrivate: false))
        XCTAssertEqual(loads.started, [loading, failed, shown, inASheet, onProfile])

        ogs.user = OGSUser(username: "First", id: 101)
        XCTAssertEqual(loads.started.count, 5, "The same account loads nothing again")
        ogs.user = OGSUser(username: "Second", id: 102)
        XCTAssertEqual(loads.started.sorted(), [loading, loading, failed, failed, shown, inASheet, inASheet, onProfile],
                       "Each page whose game has not come loads again")
        XCTAssertEqual(loads.cancelled.sorted(), [loading, inASheet, onProfile], "Their earlier loads end")
        XCTAssertEqual(home.pages[.game(failed)]?.isLoading, true, "A page that failed loads again")
        XCTAssertEqual(home.pages[.game(shown)]?.game?.ogsID, shown, "A page that shows a public game keeps it")
        XCTAssertTrue(profile.pages.isEmpty, "Profile's stack is emptied")
        let (homePath, sheetPath) = (home.path, sheet.path)
        loads.answer(loading, with: NavigationProbe.game(loading))
        loads.answer(inASheet, with: NavigationProbe.game(inASheet))
        XCTAssertEqual(home.pages[.game(loading)]?.game?.ogsID, loading)
        XCTAssertEqual(sheet.pages[.game(inASheet)]?.game?.ogsID, inASheet)
        XCTAssertEqual(home.path, homePath, "A page is filled where it stands, under other screens")
        XCTAssertEqual(sheet.path, sheetPath)
    }

    /// The fixture's game with its data, private or public.
    private func game(_ id: Int, isPrivate: Bool) throws -> Game {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "game-27053412", withExtension: "json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var data = try decoder.decode(OGSGame.self, from: Data(contentsOf: url))
        data.gameId = id
        data.private = isPrivate
        return Game(ogsGame: data)
    }

    /// What only the earlier account can go on with goes as the account
    /// changes, and what lies over it: a picker or a form left open would send
    /// that account's choice for the new one. The screens below stay.
    @MainActor
    func testAnAccountChangeTakesPickersFormsAndConversationsAway() throws {
        let player = OGSUser(username: "Player", id: 7)
        var picks = 0
        let opens: [(name: String, open: (StackRouter) -> Void)] = [
            ("A picker for a saved setting", { $0.openSavedSettingsOpponentPicker { _ in picks += 1 } }),
            ("A challenge's form", { $0.openChallenge(for: player) }),
            ("A form's picker", { $0.openOpponentPicker(for: ChallengeDraft()) }),
            ("A conversation", { $0.openConversation(player) }),
        ]
        for (name, open) in opens {
            let navigation = NavigationService(), ogs = OGSService.previewInstance()
            ogs.user = OGSUser(username: "First", id: 101)
            navigation.attach(ogs)
            let home = navigation.stack(for: .home)
            home.put(.shown(try game(41, isPrivate: false)), showsCarousel: true, at: .homeGame, .alone, by: .test)
            home.openProfile(playerID: player.id)
            let below = home.path
            open(home)
            home.openHistory(for: player)
            let opened = home.path, selection = home.selections.keys.first
            XCTAssertEqual(opened.count, below.count + 2, name)

            ogs.user = OGSUser(username: "First", id: 101)
            XCTAssertEqual(home.path, opened, "\(name): the same account")
            ogs.user = OGSUser(username: "Second", id: 102)
            XCTAssertEqual(home.path, below, name)
            XCTAssertEqual(home.pages[.homeGame]?.game?.ogsID, 41, name)
            XCTAssertTrue(home.selections.isEmpty && home.drafts.isEmpty, name)
            if let selection { home.selectOpponent(player, selectionID: selection, viewerID: 102) }
        }
        XCTAssertEqual(picks, 0)
    }

    /// New game and Preferred Settings close as the account changes, in any
    /// window: they would search, and save a setting that the earlier account
    /// was editing, for the new one.
    @MainActor
    func testAnAccountChangeClosesNewGameAndPreferredSettings() {
        for accountID in [102, nil] as [Int?] {
            let navigation = NavigationService(), ogs = OGSService.previewInstance()
            ogs.user = OGSUser(username: "First", id: 101)
            navigation.attach(ogs)
            navigation.home.showingNewGameView = true
            navigation.home.showingPreferredSettings = true
            ogs.user = OGSUser(username: "First", id: 101)
            XCTAssertTrue(navigation.home.showingNewGameView && navigation.home.showingPreferredSettings)
            let lateMatch = navigation.openerForLiveMatch { _ in
                XCTFail("A search belongs to the previous account")
                return true
            }
            ogs.user = accountID.map { OGSUser(username: "Second", id: $0) }
            XCTAssertFalse(lateMatch(42))
            XCTAssertFalse(navigation.home.showingNewGameView)
            XCTAssertFalse(navigation.home.showingPreferredSettings)
        }
    }

    /// The Web version's page keeps its account's session, so it starts over
    /// as the account changes. Only a guest who signs in on the page itself
    /// stays there.
    @MainActor
    func testTheWebVersionStartsOverForAnotherAccountButNotForASignInOnItsPage() {
        let first = OGSUser(username: "First", id: 101), second = OGSUser(username: "Second", id: 102)
        let changes: [(name: String, pageSignsIn: Bool, from: OGSUser?, to: OGSUser?, startsOver: Bool)] = [
            ("A sign-in on the page", true, nil, first, false),
            ("A sign-in on another page, or in another window", false, nil, first, true),
            ("A sign-out", false, first, nil, true),
            ("A sign-out while the page signs in", true, first, nil, true),
            ("Another account", false, first, second, true),
            ("The same account", false, first, first, false),
        ]
        for (name, pageSignsIn, from, to, startsOver) in changes {
            let navigation = NavigationService(), ogs = OGSService.previewInstance()
            ogs.user = from
            navigation.attach(ogs)
            // The tab in front doesn't count: the person can have left it, or
            // sign in elsewhere while it is in front.
            navigation.select(pageSignsIn ? .home : .browser)
            navigation.webPageSignsIn = pageSignsIn
            let page = navigation.webPage
            ogs.user = to
            XCTAssertEqual(navigation.webPage != page, startsOver, name)
        }
    }

    /// A page that shows a private game starts again for a new account. In
    /// front, a popover can hang from its Game Detail's bars, which go with
    /// the page's game, so the window is cleared first, as for an open. Behind
    /// another tab the page starts again at once.
    @MainActor
    func testAPrivateGamesPageStartsAgainOnceNothingHangsFromIt() throws {
        let places: [(name: String, route: StackRoute, isInFront: Bool)] = [
            ("In front", .homeGame, true), ("Behind another tab", .homeGame, false),
            ("In a sheet", .game(41), true), ("In a sheet that has closed", .game(41), false),
        ]
        for (name, route, isInFront) in places {
            let (navigation, covering) = coveredWindow(), ogs = OGSService.previewInstance()
            ogs.user = OGSUser(username: "First", id: 101)
            navigation.attach(ogs)
            let loads = ControlledGameLoads(), sheet = StackRouter(), sheetsView = UUID()
            navigation.gameLoader = loads.loader
            let stack = route == .homeGame ? navigation.stack(for: .home) : sheet
            stack.put(.shown(try game(41, isPrivate: true)), showsCarousel: true, at: route, .alone, by: .test)
            if stack === sheet { navigation.hostAppeared(sheetsView, of: sheet, inSelectedTab: true) }
            if !isInFront {
                navigation.select(.publicGames)
                // The stack can live on without its views.
                sheet.hostDisappeared(sheetsView)
            }

            ogs.user = nil
            XCTAssertEqual(covering.dismissals, isInFront ? [true] : [], name)
            XCTAssertEqual(stack.pages[route]?.game?.ogsID, isInFront ? 41 : nil, name)
            covering.goes()
            XCTAssertEqual(stack.pages[route]?.isLoading, true, name)
            XCTAssertEqual(loads.started, [41], name)
            loads.fail(41)
            XCTAssertNil(stack.pages[route]?.game, name)

            // With nothing over it, it starts again at once, also as the
            // tab has just changed.
            ogs.user = OGSUser(username: "First", id: 101)
            loads.answer(41, with: try game(41, isPrivate: true))
            XCTAssertNotNil(stack.pages[route]?.game, name)
            covering.tabTakesTime = true
            let tab = navigation.rootView
            navigation.select(.settings)
            navigation.select(tab)
            XCTAssertTrue(navigation.tabChange.isRunning, name)
            ogs.user = nil
            XCTAssertEqual(stack.pages[route]?.isLoading, true, name)
        }
    }

    /// An open can wait as the account changes, for the window to be cleared
    /// or under a superchat's cover. One that brings a game of the earlier
    /// account's doesn't run, and neither does All messages. A link does, and
    /// the game it finds on a page starts again there.
    @MainActor
    func testAnOpenThatWaitedBringsNoPrivateGameBack() throws {
        let controlsGame: @MainActor (NavigationService) throws -> Void = {
            $0.goToActiveGame(game: try self.game(42, isPrivate: true))
        }
        let opens: [(name: String, isUnderACover: Bool, isLink: Bool, open: @MainActor (NavigationService) throws -> Void)] = [
            ("The control's game", false, false, controlsGame),
            ("The control's game, under a superchat", true, false, controlsGame),
            ("All messages", false, false, { $0.openMessagesInbox() }),
            ("A link to the page's game", false, true, { $0.handle(route: try self.route(.home, game: 41)) }),
        ]
        for (name, isUnderACover, isLink, open) in opens {
            let (navigation, covering) = coveredWindow(), ogs = OGSService.previewInstance()
            let cover = Cover(isRaised: isUnderACover)
            navigation.navigationHold = NavigationHold(store: SuperchatStore(preferences: nil),
                                                       isCovered: { cover.isRaised })
            ogs.user = OGSUser(username: "First", id: 101)
            navigation.attach(ogs)
            let loads = ControlledGameLoads(), home = navigation.stack(for: .home)
            navigation.gameLoader = loads.loader
            showHomesGame(try game(41, isPrivate: true), in: navigation)
            navigation.select(.publicGames)

            try open(navigation)
            ogs.user = nil
            cover.isRaised = false
            navigation.replayHeldNavigation()
            covering.goes()
            XCTAssertEqual(navigation.rootView, isLink ? .home : .publicGames, name)
            XCTAssertEqual(home.pages[.homeGame]?.isLoading, true, name)
            XCTAssertEqual(loads.started, [41], name)
            XCTAssertFalse(covering.isLookedAt(), "\(name): nothing more is waited for")
        }
    }

    /// The window can close as a page waits for it to be cleared. Home keeps
    /// the page for when the window comes back.
    @MainActor
    func testAClosedWindowKeepsNoPrivateGameOfAnEarlierAccount() throws {
        let (navigation, covering) = coveredWindow(), ogs = OGSService.previewInstance()
        ogs.user = OGSUser(username: "First", id: 101)
        navigation.attach(ogs)
        let loads = ControlledGameLoads(), home = navigation.stack(for: .home)
        navigation.gameLoader = loads.loader
        showHomesGame(try game(41, isPrivate: true), in: navigation)
        ogs.user = nil
        XCTAssertNotNil(home.pages[.homeGame]?.game)
        navigation.windowClosed()
        covering.goes()
        XCTAssertEqual(home.path, [.homeGame])
        XCTAssertNil(home.pages[.homeGame]?.game)
    }

    /// Every open takes away what covers the window, through UIKit, and
    /// SwiftUI then clears the popup's flag. One whose flag ignores that
    /// comes straight back, and the open waits for nothing until it gives up.
    /// The scan knows only the plainest such binding, an empty setter.
    func testNoBindingHasAnEmptySetter() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Surround")
        guard FileManager.default.isReadableFile(atPath: #filePath) else {
            throw XCTSkip("The source tree is not readable from this test run.")
        }
        let sources = (FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(sources.count, 100, "The scan found the app's sources")
        for source in sources {
            let text = try String(contentsOf: source, encoding: .utf8)
            XCTAssertFalse(
                text.contains("set: { _ in }"),
                """
                \(source.lastPathComponent) has a binding that ignores what it is set to. A sheet, a popover, an \
                alert or a dialog shown by it comes back when an open closes it: let the setter clear its flag.
                """
            )
        }
    }

    /// No route's page gets a closure where its stack makes it
    /// (`StackHost.destination(for:)`). SwiftUI calls that each time it draws
    /// the pages again (`PushedPage`), so a page with a closure is a new one
    /// every time, and the app stopped for seconds as the challenge's form
    /// opened its time settings. This reads the function's source, where only
    /// a condition may open a brace, at the end of its line. A method handed
    /// over by its name, and an object made there, which is a new one every
    /// time too, are left to review.
    func testNoRoutesPageIsMadeWithAClosure() throws {
        // A brace on a line that is no condition, or one with more after it. A
        // line that begins with `let` goes on with a condition after a comma.
        let pattern = #"(?m)^(?!\s*(if|let|switch|\} else)\b).*\{|(?<!,\n)^[ \t]*let\b.*\{|\{[ \t]*\S"#
        for line in ["CustomGameForm(onChallengeCreated: { navigation.remove(.challenge(id)) },",
                     "               onChooseOpponent: { navigation.openOpponentPicker(for: draft) })",
                     "UserSelectionView(selection: selection) {",
                     "let remove = { navigation.remove(.challenge(id)) }", "let remove = {",
                     "let form = CustomGameForm(draft: draft) {"] {
            XCTAssertNotNil(line.range(of: pattern, options: .regularExpression), line)
        }
        for line in ["switch route {", "    if let draft = navigation.drafts[id] {", "    } else {",
                     "if let player = navigation.users[playerID],\n   let games = navigation.activeGamesByPlayer[playerID] {",
                     "ChallengeRouteScreen(navigation: navigation, id: id, draft: draft)"] {
            XCTAssertNil(line.range(of: pattern, options: .regularExpression), line)
        }
        let router = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Surround/Services/StackRouter.swift")
        guard FileManager.default.isReadableFile(atPath: #filePath) else {
            throw XCTSkip("The source tree is not readable from this test run.")
        }
        let text = try String(contentsOf: router, encoding: .utf8)
        let start = try XCTUnwrap(text.range(of: "    private func destination(for route: StackRoute) -> some View {\n"))
        let end = try XCTUnwrap(text.range(of: "\n    }\n", range: start.upperBound..<text.endIndex))
        let pages = String(text[start.upperBound..<end.lowerBound])
        XCTAssertTrue(pages.contains("ChallengeRouteScreen("), "This is the function that makes the routes' pages")
        XCTAssertNil(pages.range(of: pattern, options: .regularExpression),
                     "A route's page is made with a closure, which can stop the app for seconds. It needs a view of its own that holds only what stays the same, as ChallengeRouteScreen does.")
    }

    /// No view writes the window's record of where it is, which only the
    /// window (NavigationService.swift) and its stacks (StackRouter.swift)
    /// keep. The compiler sees to most of it: no other file can write the
    /// selected tab, a stack's path or the pages of its games. This reads the
    /// app's sources for the rest. No other file takes a tab's stack from the
    /// window, which would let one tab's views take another's screens away.
    /// None links by value to what may be a game's route, which SwiftUI would
    /// push with no page. None pushes a page by SwiftUI's own flag or item, or
    /// by its own link with a view: `appNavigationDestination` and
    /// `AppNavigationLink` spare the app a freeze (`PushedPage`). And none
    /// names the window's reset, its game slots or Game history's flag, the
    /// second record that went (`NavigationTwinTests`). Detours no pattern
    /// finds, such as a bare reference to `stack(for:)`, are left to review:
    /// none exists, and each would be deliberate.
    @MainActor
    func testNoViewWritesTheNavigationRecord() throws {
        typealias Name = (pattern: String, what: String, finds: [String], passes: [String])
        let names: [Name] = [
            (#"\bstack\s*\(\s*for\s*:"#, "takes a tab's stack from the window",
             ["nav.stack(for: .home)", "window.stack(\n    for: .home)"], ["nav.stacks(forAll: true)"]),
            // Any value but the one route the app links to like this, which
            // shows no game. Another that shows none can be named beside it.
            (#"\bNavigationLink\s*\([^{]*?\bvalue\s*:(?!\s*StackRoute\.waitingGames\b)"#,
             "links by value to what may be a game's route",
             ["NavigationLink(value: StackRoute.homeGame) {", "NavigationLink(value: StackRoute.game(5)) {",
              "NavigationLink(\"Game\", value: route)", "NavigationLink(\n    value: StackRoute.waitingGamesToo) {"],
             ["NavigationLink(value: StackRoute.waitingGames) {", "AppNavigationLink(destination: ThanksView()) {"]),
            // Without a `value:` between its own brackets.
            (#"\bNavigationLink\s*(\{|\((?!(?:[^(){}]|\((?:[^(){}]|\([^(){}]*\))*\))*?\bvalue\s*:))"#,
             "pushes a page by SwiftUI's own link, which can stop the app for seconds, not by AppNavigationLink",
             ["NavigationLink {", "NavigationLink(destination: ThanksView()) {", "NavigationLink(\"Thanks\") {",
              "NavigationLink(\"Thanks\", destination: ThanksView())\nNavigationLink(value: StackRoute.waitingGames) {"],
             ["NavigationLink(value: StackRoute.waitingGames) {",
              "NavigationLink(String(localized: \"Waiting\"), value: StackRoute.waitingGames)",
              "NavigationLink(\"Waiting (\\(count))\", value: StackRoute.waitingGames)",
              "AppNavigationLink {", "AppNavigationLink(destination: ThanksView()) {"]),
            (#"\bnavigationDestination\s*\(\s*(isPresented|item)\s*:"#,
             "pushes a page by SwiftUI's own flag or item, which can stop the app for seconds, not by appNavigationDestination",
             [".navigationDestination(isPresented: $showsTiers) {", "navigationDestination(\n    isPresented: $showsTiers",
              ".navigationDestination(item: $shownTheme) { theme in"],
             [".appNavigationDestination(isPresented: $showsTiers) {", ".navigationDestination(for: StackRoute.self) { route in"]),
            (#"\bnavigationResetID\b"#, "names the window's reset", ["nav.navigationResetID"], []),
            (#"\b(home|publicGames|gameHistory)\.activeGame|\$(home|publicGames|gameHistory)\b[^\n]*\bactiveGame"#,
             "names one of the window's game slots",
             ["nav.home.activeGame = nil", "nav.home.activeGameShowsCarousel = true",
              "navigation.$home.map { $0.activeGame?.ogsID }"],
             ["ogs.$publicGames.sink { _ in }"]),
            (#"\bshowingGameHistory\b"#, "names Game history's flag", ["nav.home.showingGameHistory = true"], []),
        ]
        // Each pattern compiles and tells what it forbids from what it doesn't,
        // so a pattern that can never match cannot pass for one that holds.
        for name in names {
            XCTAssertNoThrow(try NSRegularExpression(pattern: name.pattern), "The pattern that \(name.what) compiles")
            for line in name.finds {
                XCTAssertNotNil(line.range(of: name.pattern, options: .regularExpression), "\(name.what): \(line)")
            }
            for line in name.passes {
                XCTAssertNil(line.range(of: name.pattern, options: .regularExpression), "\(name.what), wrongly: \(line)")
            }
        }
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Surround")
        guard FileManager.default.isReadableFile(atPath: #filePath) else {
            throw XCTSkip("The source tree is not readable from this test run.")
        }
        let keepers: Set<String> = ["NavigationService.swift", "StackRouter.swift"]
        let sources = try (FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "swift" && !keepers.contains($0.lastPathComponent) }
            .map { (name: $0.lastPathComponent, text: try String(contentsOf: $0, encoding: .utf8)) }
        XCTAssertGreaterThan(sources.count, 100, "The scan found the app's sources")
        for source in sources {
            for name in names where source.text.range(of: name.pattern, options: .regularExpression) != nil {
                XCTFail("\(source.name) \(name.what). Only NavigationService.swift and StackRouter.swift may.")
            }
        }
    }

    /// No tab's first screen shows a sheet or a cover of its own, which would
    /// lose what it holds (`TabStack`), and Home's Appearance popover takes the
    /// window's environment (`windowPopover(isPresented:content:)`). This reads
    /// those screens' files, without `HomeSheets`, which the window shows.
    /// Settings' own may stay, as `TabStack` says. A sheet or a popover that a
    /// component brings to such a screen from another file, such as the
    /// conditional moves on Home's cards, is left to review.
    @MainActor
    func testNoTabsFirstScreenShowsASheetOfItsOwn() throws {
        func files(of tab: RootView) -> [String] {
            switch tab {
            case .home: ["HomeView", "WelcomeView"]
            case .publicGames: ["PublicGamesList"]
            case .privateMessages: ["PrivateMessagesView"]
            case .profile: ["PlayerProfileView", "WelcomeView"]
            case .settings: []
            case .about: ["AboutView"]
            case .browser, .forums: ["OGSBrowserView"]
            }
        }
        let pattern = #"\b(sheet|fullScreenCover|popover)\s*\(\s*(isPresented|item)\s*:"#
        for line in [".sheet(isPresented: $shows) {", "sheet(\n            item: $page\n", ".fullScreenCover(item: $game) {",
                     ".popover(isPresented: $shows) {"] {
            XCTAssertNotNil(line.range(of: pattern, options: .regularExpression), line)
        }
        for line in [".windowPopover(isPresented: $shows) {", "SupporterSheet(isPresented: $shows, store: store)", "/// as a sheet (`TabStack`)"] {
            XCTAssertNil(line.range(of: pattern, options: .regularExpression), line)
        }
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Surround")
        guard FileManager.default.isReadableFile(atPath: #filePath) else {
            throw XCTSkip("The source tree is not readable from this test run.")
        }
        let window = try String(contentsOf: app.appendingPathComponent("Views/MainView.swift"), encoding: .utf8)
        let host = #"WindowEnvironmentHost \{ tabNavigation\(in: \$0\) \}\s*\.modifier\(nav\.windowCommandHost\)"#
        let sheets = #"\s*\.modifier\(HomeSheets\(\)\)\s*\.modifier\(ActivitySheetPresenter\(\)\)"#
        XCTAssertNotNil(window.range(of: host + sheets, options: .regularExpression),
                        "The window shows Home's sheets outside the tab commands and inside Activity's.")
        for name in Set(RootView.allCases.flatMap(files)).sorted() {
            var text = try String(contentsOf: app.appendingPathComponent("Views/\(name).swift"), encoding: .utf8)
            if name == "HomeView",
               let sheets = text.range(of: #"(?s)\nstruct HomeSheets: ViewModifier \{.*?\n\}\n"#, options: .regularExpression) {
                XCTAssertNotNil(text[sheets].range(of: pattern, options: .regularExpression), "Home's sheets are found")
                text.removeSubrange(sheets)
            }
            XCTAssertNil(text.range(of: pattern, options: .regularExpression),
                         "\(name).swift shows a sheet, a cover or a popover. A tab's first screen lets the window show a sheet or a cover, as Home does (HomeSheets), and gives a popover the window's environment (windowPopover). If the window shows it already, or a screen that is only ever pushed does, move it to a file of its own.")
        }
    }

    /// The tab bar, the sidebar and the menu choose the tab through the
    /// window, which publishes only a change (`NavigationService.select(_:)`).
    @MainActor
    func testTheTabIsChosenThroughTheWindow() {
        let navigation = NavigationService()
        let publishes = Count(navigation.objectWillChange)
        let tab = navigation.tabSelection
        tab.wrappedValue = .home
        XCTAssertEqual(publishes.value, 0, "Home is selected already")
        tab.wrappedValue = .about
        XCTAssertEqual(navigation.rootView, .about)
        XCTAssertEqual(publishes.value, 1)
        navigation.select(.settings)
        XCTAssertEqual(tab.wrappedValue, .settings, "It shows the tab the window selects, however it does")
    }

    @MainActor
    func testOnlyTheAppsLatestHeldTapRuns() throws {
        let store = SuperchatStore(preferences: nil)
        let coverA = Cover(), coverB = Cover()
        let windowA = window(store: store, cover: coverA)
        let windowB = window(store: store, cover: coverB)
        windowA.select(.about)
        let opensA = countGameOpens(of: windowA), opensB = countGameOpens(of: windowB)

        XCTAssertTrue(windowA.handle(appURL: try link(.home, game: 51)))
        XCTAssertTrue(windowB.handle(appURL: try link(.publicGames, game: 52)))
        XCTAssertEqual(opensA.value + opensB.value, 0)

        // Done lowers the cover in every window of the account.
        coverA.isRaised = false
        coverB.isRaised = false
        windowA.replayHeldNavigation()
        windowB.replayHeldNavigation()

        XCTAssertEqual(opensA.value, 0, "Another window's later tap replaced this one.")
        XCTAssertEqual(windowA.rootView, .about)
        XCTAssertEqual(opensB.value, 1)
        XCTAssertEqual(windowB.rootView, .publicGames)
        XCTAssertEqual(windowB.gameLoading(in: .publicGames), 52)

        windowA.replayHeldNavigation()
        windowB.replayHeldNavigation()
        XCTAssertEqual(opensA.value, 0, "A dropped tap never comes back.")
        XCTAssertEqual(opensB.value, 1, "A replayed tap runs once.")

        // Each window replays from its own cover's lowering, in either order:
        // the earlier window replaying last still drops its tap.
        coverA.isRaised = true
        coverB.isRaised = true
        XCTAssertTrue(windowA.handle(appURL: try link(.home, game: 53)))
        XCTAssertTrue(windowB.handle(appURL: try link(.publicGames, game: 54)))
        coverA.isRaised = false
        coverB.isRaised = false
        windowB.replayHeldNavigation()
        windowA.replayHeldNavigation()
        XCTAssertEqual(opensA.value, 0, "The latest tap's replay leaves the earlier one dropped.")
        XCTAssertEqual(windowA.rootView, .about)
        XCTAssertEqual(opensB.value, 2)
        XCTAssertEqual(windowB.gameLoading(in: .publicGames), 54)
    }

    @MainActor
    func testATapBeatsALaterInternalOpen() throws {
        let cover = Cover()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let opens = countGameOpens(of: navigation)
        XCTAssertTrue(navigation.handle(appURL: try link(.publicGames, game: 61)))
        // Home's automatch start, after the tap.
        navigation.handle(route: try route(.home, game: 62))

        cover.isRaised = false
        navigation.replayHeldNavigation()

        XCTAssertEqual(opens.value, 1, "Only the tap ran.")
        XCTAssertEqual(navigation.rootView, .publicGames)
        XCTAssertEqual(navigation.gameLoading(in: .publicGames), 61)
        navigation.replayHeldNavigation()
        XCTAssertEqual(opens.value, 1, "The internal open was dropped, not kept for later.")

        // A tap that another window's later tap replaced gives way to its
        // own window's internal open.
        let store = SuperchatStore(preferences: nil)
        let coverA = Cover(), coverB = Cover()
        let windowA = window(store: store, cover: coverA)
        let windowB = window(store: store, cover: coverB)
        windowA.select(.about)
        XCTAssertTrue(windowA.handle(appURL: try link(.publicGames, game: 63)))
        windowA.handle(route: try route(.home, game: 64))
        XCTAssertTrue(windowB.handle(appURL: try link(.publicGames, game: 65)))
        coverA.isRaised = false
        coverB.isRaised = false
        windowA.replayHeldNavigation()
        XCTAssertEqual(windowA.rootView, .home)
        XCTAssertEqual(windowA.gameLoading(in: .home), 64)
    }

    @MainActor
    func testInternalOpensReplayWithoutATap() throws {
        let cover = Cover()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let opens = countGameOpens(of: navigation)
        navigation.select(.publicGames)
        let messages = navigation.stack(for: .privateMessages)
        messages.openProfile(playerID: 7)
        navigation.home.showingNewGameView = true
        let activity = ActivityRequest(source: .nowSection, style: .popover,
                                       anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
        navigation.main.activity = activity

        // An open challenge's accept, still in flight when the cover rose.
        navigation.requestGameOpen(try route(.home, game: 71))
        XCTAssertTrue(navigation.home.showingNewGameView, "New game stays open under the cover.")
        XCTAssertEqual(navigation.main.activity, activity, "So does the Activity list.")
        XCTAssertEqual(navigation.rootView, .publicGames)
        XCTAssertEqual(opens.value, 0)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertNil(navigation.main.activity, "The list closes with the open it waited for.")
        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertEqual(navigation.gameLoading(in: .home), 71)
        XCTAssertEqual(opens.value, 1)
        XCTAssertEqual(messages.path.count, 1, "As when unheld, the accept resets nothing else.")

        // The bar's live game, after another internal open: only the
        // window's latest one runs.
        let game = makeGame(72)
        navigation.select(.settings)
        cover.isRaised = true
        navigation.handle(route: try route(.publicGames, game: 73))
        navigation.goToActiveGame(game: game)
        XCTAssertNil(navigation.homesGame)
        XCTAssertEqual(navigation.rootView, .settings)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertTrue(navigation.homesGame === game)
        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertEqual(opens.value, 2, "Only the window's latest internal open ran: the link's never started.")
        XCTAssertEqual(messages.path.count, 1, "The bar's game leaves the other tabs as they are.")
    }

    @MainActor
    func testAllMessagesShowsTheInboxOnTopAndTheOtherTabsKeepTheirScreens() throws {
        let cover = Cover(isRaised: false)
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let homeGame = makeGame(46)
        showHomesGame(homeGame, in: navigation)
        navigation.stack(for: .home).openProfile(playerID: 7)
        showPublicGamesGame(makeGame(47), in: navigation)
        let messages = navigation.stack(for: .privateMessages)
        messages.openProfile(playerID: 8)
        navigation.home.showingNewGameView = true
        navigation.select(.publicGames)
        navigation.main.activity = ActivityRequest(source: .activityBar, style: .popover,
                                                   anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
        let paths = RootView.allCases.map { Count(navigation.stack(for: $0).$path.dropFirst()) }

        navigation.openMessagesInbox()

        XCTAssertEqual(navigation.rootView, .privateMessages)
        XCTAssertNil(navigation.main.activity, "The list closes.")
        XCTAssertFalse(navigation.home.showingNewGameView, "So does New game.")
        XCTAssertEqual(messages.path, [], "Messages' own stack pops, so the inbox is on top.")
        XCTAssertTrue(navigation.homesGame === homeGame, "Home keeps its game,")
        XCTAssertEqual(navigation.stack(for: .home).path.count, 2, "and the profile over it.")
        XCTAssertEqual(navigation.publicGamesGame?.ogsID, 47, "So does Public games.")
        XCTAssertEqual(paths.map(\.value), RootView.allCases.map { $0 == .privateMessages ? 1 : 0 },
                       "Messages' stack changes once, and no other changes.")

        // Under the cover it waits, then replays the same way.
        messages.openProfile(playerID: 8)
        navigation.select(.settings)
        cover.isRaised = true
        let publishes = Count(navigation.objectWillChange)
        navigation.openMessagesInbox()
        XCTAssertEqual(navigation.rootView, .settings)
        XCTAssertEqual(messages.path.count, 1, "Holding pops nothing.")
        XCTAssertEqual(publishes.value, 0, "Holding publishes nothing.")
        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.rootView, .privateMessages)
        XCTAssertEqual(messages.path, [])
        XCTAssertTrue(navigation.homesGame === homeGame)
    }

    @MainActor
    func testAReplayWhileCoveredAgainKeepsTheHolds() throws {
        let cover = Cover()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let opens = countGameOpens(of: navigation)
        let tap = try route(.publicGames, game: 81)
        XCTAssertTrue(navigation.handle(appURL: try XCTUnwrap(tap.url())))
        navigation.handle(route: try route(.home, game: 82))

        // The cover rose again before the lowering's next main turn.
        navigation.replayHeldNavigation()
        XCTAssertEqual(opens.value, 0)
        XCTAssertEqual(navigation.heldTap?.route, tap)
        guard case .route(let internalOpen)? = navigation.heldInternalNavigation else {
            return XCTFail("The internal open stays held.")
        }
        XCTAssertEqual(internalOpen.ogsGameID, 82)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(opens.value, 1)
        XCTAssertEqual(navigation.gameLoading(in: .publicGames), 81, "The kept tap still wins.")
        XCTAssertNil(navigation.heldTap)
        XCTAssertNil(navigation.heldInternalNavigation)
    }

    @MainActor
    func testAClosedWindowDropsItsHolds() throws {
        let store = SuperchatStore(preferences: nil)
        let coverA = Cover(), coverB = Cover()
        let windowA = window(store: store, cover: coverA)
        let windowB = window(store: store, cover: coverB)
        windowA.select(.about)
        windowB.select(.settings)
        let opensA = countGameOpens(of: windowA), opensB = countGameOpens(of: windowB)
        XCTAssertTrue(windowA.handle(appURL: try link(.home, game: 101)))
        // Window B holds the app's latest tap and an automatch-style open.
        XCTAssertTrue(windowB.handle(appURL: try link(.publicGames, game: 102)))
        windowB.handle(route: try route(.home, game: 103))

        // B closes while it is covered, or the system takes its scene away.
        let publishes = Count(windowB.objectWillChange)
        windowB.windowClosed()
        XCTAssertNil(windowB.heldTap)
        XCTAssertNil(windowB.heldInternalNavigation)
        XCTAssertEqual(publishes.value, 0)

        // Done in A. B held the app's latest tap, so nothing replays it, and
        // A's earlier tap stays dropped.
        coverA.isRaised = false
        windowA.replayHeldNavigation()
        XCTAssertEqual(opensA.value, 0)
        XCTAssertEqual(windowA.rootView, .about)

        // B comes back, and its cover's next lowering replays nothing.
        coverB.isRaised = false
        windowB.replayHeldNavigation()
        XCTAssertEqual(opensB.value, 0)
        XCTAssertEqual(windowB.rootView, .settings)
    }

    @MainActor
    func testReplayWithoutAHoldDoesNothing() throws {
        // Without a hold every route runs at once, and a replay finds nothing.
        let unheld = NavigationService()
        let unheldOpens = countGameOpens(of: unheld)
        XCTAssertTrue(unheld.handle(appURL: try link(.home, game: 91)))
        XCTAssertEqual(unheldOpens.value, 1)
        XCTAssertEqual(unheld.gameLoading(in: .home), 91)
        let unheldPublishes = Count(unheld.objectWillChange)
        unheld.replayHeldNavigation()
        XCTAssertEqual(unheldPublishes.value, 0)
        XCTAssertEqual(unheld.gameLoading(in: .home), 91)
        XCTAssertEqual(unheldOpens.value, 1)

        // Nor does a hold whose cover is down hold anything.
        let navigation = window(store: SuperchatStore(preferences: nil), cover: Cover(isRaised: false))
        let opens = countGameOpens(of: navigation)
        XCTAssertTrue(navigation.handle(appURL: try link(.publicGames, game: 92)))
        XCTAssertEqual(opens.value, 1)
        navigation.goToActiveGame(game: makeGame(93))
        XCTAssertEqual(navigation.homesGame?.ogsID, 93, "Both ran at once.")
        XCTAssertEqual(opens.value, 2)
        XCTAssertNil(navigation.heldTap)
        XCTAssertNil(navigation.heldInternalNavigation)
        let publishes = Count(navigation.objectWillChange)
        let stackChanges = countStackChanges(of: navigation)
        navigation.replayHeldNavigation()
        XCTAssertEqual(publishes.value, 0)
        XCTAssertEqual(stackChanges.value, 0)
        XCTAssertEqual(opens.value, 2)
    }

    // MARK: The window writes its stacks

    /// Each open writes its own tab's stack once, in the turn it runs, and
    /// leaves the other tabs' as they are. With nothing over the window's
    /// screens each runs at once.
    @MainActor
    func testEveryOpenWritesItsOwnTabsStackOnce() throws {
        let shown: [RootView: [StackRoute]] = [
            .home: [.homeGame, .profile(playerID: 7, selectionID: nil)],
            .publicGames: [.publicGame, .profile(playerID: 8, selectionID: nil)],
            .privateMessages: [.profile(playerID: 9, selectionID: nil)],
            .profile: [.profile(playerID: 10, selectionID: nil)],
        ]
        let opens: [(name: String, open: @MainActor (NavigationService) throws -> Void, tab: RootView,
                     path: [StackRoute], homesGame: Int)] = [
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.home, game: 43))) }, .home, [.homeGame], 43),
            ("A link to a public game", { XCTAssertTrue($0.handle(appURL: try self.link(.publicGames, game: 48))) },
             .publicGames, [.publicGame], 40),
            ("A link to Home", { XCTAssertTrue($0.handle(appURL: try self.link(.home))) }, .home, [], 0),
            ("A link to a tab", { XCTAssertTrue($0.handle(appURL: try self.link(.profile))) }, .profile, [], 40),
            ("A found match", { $0.handle(route: try self.route(.home, game: 44)) }, .home, [.homeGame], 44),
            ("An accepted challenge's game", { $0.requestGameOpen(try self.route(.home, game: 45)) }, .home,
             [.homeGame], 45),
            ("A row of the list", { $0.openGame(46) }, .home, [.homeGame], 46),
            ("The bar's game", { $0.goToActiveGame(game: self.makeGame(47)) }, .home, [.homeGame], 47),
            ("All messages", { $0.openMessagesInbox() }, .privateMessages, [], 40),
        ]
        for (name, open, tab, ownPath, homesGame) in opens {
            let navigation = NavigationService()
            showHomesGame(40, in: navigation)
            showPublicGamesGame(makeGame(41), in: navigation)
            for (tab, path) in shown {
                for case .profile(let playerID, _) in path { navigation.stack(for: tab).openProfile(playerID: playerID) }
            }
            let writes = RootView.allCases.map { tab in (tab, Count(navigation.stack(for: tab).$path.dropFirst())) }

            try open(navigation)

            var expected = shown
            expected[tab] = ownPath
            for (tab, count) in writes {
                let path = navigation.stack(for: tab).path
                XCTAssertEqual(path, expected[tab] ?? [], "\(name): \(tab)")
                XCTAssertEqual(count.value, path == (shown[tab] ?? []) ? 0 : 1, "\(name) writes \(tab)'s stack once at most")
            }
            XCTAssertEqual(navigation.stack(for: .home).pages[.homeGame]?.gameID ?? 0,
                           expected[.home]?.contains(.homeGame) == true ? homesGame : 0, name)
            XCTAssertEqual(navigation.rootView, tab, name)
            XCTAssertNil(navigation.heldInternalNavigation, "\(name) is not kept to run again")
        }
    }

    /// The iPad's tab container takes the Activity bar away as soon as the
    /// chosen tab asks for a game: before that tab comes on screen, or, if the
    /// person has only just left the tab, once UIKit has selected it again
    /// (`IPadTabContainer`). So an open chooses its tab first and writes the
    /// tab's stack after it, also where the tab was never shown.
    @MainActor
    func testAnOpensGameIsReportedOnceItsTabIsChosen() throws {
        let opens: [(name: String, open: @MainActor (NavigationService) throws -> Void, tab: RootView, route: StackRoute)] = [
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.home, game: 43))) }, .home, .homeGame),
            ("A link to a public game", { XCTAssertTrue($0.handle(appURL: try self.link(.publicGames, game: 48))) },
             .publicGames, .publicGame),
            ("A found match", { $0.handle(route: try self.route(.home, game: 44)) }, .home, .homeGame),
            ("An accepted challenge's game", { $0.requestGameOpen(try self.route(.home, game: 45)) }, .home, .homeGame),
            ("A row of the list", { $0.openGame(46) }, .home, .homeGame),
            ("The bar's game", { $0.goToActiveGame(game: self.makeGame(47)) }, .home, .homeGame),
        ]
        for (name, open, tab, route) in opens {
            let navigation = NavigationService()
            navigation.select(.about)
            var reports: [(tab: RootView, route: StackRoute?, chosen: RootView?)] = []
            for tab in RootView.allCases {
                navigation.reportTopRoute(of: tab) { [weak navigation] in reports.append((tab, $0, navigation?.rootView)) }
            }
            XCTAssertEqual(reports.map(\.tab), RootView.allCases, "Each tab's route is told at once")
            XCTAssertTrue(reports.allSatisfy { $0.route == nil }, "Each shows its root")
            reports = []

            try open(navigation)

            XCTAssertEqual(reports.count, 1, "\(name) is reported once")
            XCTAssertEqual(reports.first?.tab, tab, name)
            XCTAssertEqual(reports.first?.route, route, name)
            XCTAssertEqual(reports.first?.chosen, tab, "\(name): its tab is chosen by then")
        }
    }

    /// A later open wins over an earlier one at every stage of the earlier:
    /// held under a superchat's cover, waiting for the window to be cleared,
    /// with its page loading, and shown. The earlier is a found match's
    /// game, which has to be fetched; its game, coming after all, moves
    /// nothing. The later is each kind of open. None is a tap, which would
    /// win over an internal open held with it. All messages opens in its
    /// own tab, and Home keeps the earlier's page, which loads on.
    @MainActor
    func testALaterOpenWinsAtEveryStage() throws {
        enum Stage: String, CaseIterable {
            case held = "held under the cover", waiting = "waiting for the window to be cleared",
                 loading = "with its page loading", shown = "shown"
        }
        // Each later open: the game it fetches, if any, the tab it ends on,
        // and the game Home shows then.
        let laters: [(name: String, open: @MainActor (NavigationService) throws -> Void, fetches: Int?,
                      tab: RootView, homesGame: (Stage) -> Int?)] = [
            ("The bar's game", { $0.goToActiveGame(game: self.makeGame(45)) }, nil, .home, { _ in 45 }),
            ("A link to another game", { $0.handle(route: try self.route(.home, game: 46)) }, 46, .home, { _ in 46 }),
            ("An accepted challenge's game", { $0.requestGameOpen(try self.route(.home, game: 47)) }, 47, .home,
             { _ in 47 }),
            ("A link to Home", { $0.handle(route: try self.route(.home)) }, nil, .home, { _ in nil }),
            ("All messages", { $0.openMessagesInbox() }, nil, .privateMessages,
             { [.loading, .shown].contains($0) ? 40 : nil }),
        ]
        for stage in Stage.allCases {
            for later in laters {
                let context = "\(later.name), the earlier \(stage.rawValue)"
                let cover = Cover(isRaised: stage == .held), loads = ControlledGameLoads()
                let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
                navigation.gameLoader = loads.loader
                let covering = Covering()
                if stage == .waiting {
                    navigation.windowPresentations = covering
                    navigation.looksAgain = covering.looksAgain
                }
                let home = navigation.stack(for: .home)

                navigation.handle(route: try route(.home, game: 40))
                switch stage {
                case .held, .waiting:
                    XCTAssertNotNil(navigation.heldInternalNavigation, "\(context): the earlier waits")
                    XCTAssertEqual(navigation.isClearingTheWindow, stage == .waiting, context)
                    XCTAssertEqual(loads.started, [], context)
                case .loading:
                    XCTAssertEqual(navigation.gameLoading(in: .home), 40, "\(context): the earlier's page loads")
                case .shown:
                    loads.answer(40, with: makeGame(40))
                    XCTAssertEqual(navigation.homesGame?.ogsID, 40, "\(context): the earlier shows")
                }

                try later.open(navigation)
                switch stage {
                case .held:
                    cover.isRaised = false
                    navigation.replayHeldNavigation()
                case .waiting:
                    covering.goes()
                case .loading, .shown:
                    break
                }
                if let fetches = later.fetches {
                    XCTAssertEqual(navigation.gameLoading(in: .home), fetches, context)
                }
                let path = home.path
                loads.answer(40, with: makeGame(40))
                XCTAssertEqual(home.path, path, "\(context): the earlier's game, coming after all, moves nothing")
                if let fetches = later.fetches { loads.answer(fetches, with: makeGame(fetches)) }

                let homesGame = later.homesGame(stage)
                XCTAssertEqual(navigation.homesGame?.ogsID, homesGame, "\(context): the later open shows")
                XCTAssertEqual(home.path, homesGame == nil ? [] : [.homeGame], context)
                XCTAssertEqual(navigation.rootView, later.tab, context)
                XCTAssertNil(navigation.gameLoading(in: .home), "\(context): nothing is left to load")
                XCTAssertNil(navigation.heldInternalNavigation, context)
                XCTAssertFalse(navigation.isClearingTheWindow, context)
            }
        }
    }

    /// What the person does applies at once, whatever covers the window,
    /// and asks UIKit to take nothing away: only opens wait for the window
    /// to be cleared. That is so on a tab's stack, for a tab chosen, and for
    /// what the person opens over the window, Activity, New game, Settings
    /// or the account sheet. The popover of the control of Home's game
    /// covers the window as a sheet does, and its picker switches the game
    /// under it.
    @MainActor
    func testEveryPersonsActionAppliesAtOnceUnderACoveredWindow() throws {
        let profile = StackRoute.profile(playerID: 7, selectionID: nil)
        let actions: [(name: String, act: @MainActor (NavigationService) -> Void,
                       applied: @MainActor (NavigationService) -> Bool)] = [
            ("A pick on Home", { $0.showHomeGame(self.makeGame(41)) },
             { $0.stack(for: .home).path == [.homeGame] && $0.homesGame?.ogsID == 41 }),
            ("A pick in Public games", { $0.showPublicGame(self.makeGame(42)) },
             { $0.stack(for: .publicGames).path == [.publicGame] && $0.publicGamesGame?.ogsID == 42 }),
            ("Game history", { $0.stack(for: .home).present(.gameHistory) },
             { $0.stack(for: .home).path == [.gameHistory] }),
            ("A pick in Game history", { nav in
                nav.stack(for: .home).present(.gameHistory)
                nav.showHistoryGame(self.makeGame(43))
            }, { $0.stack(for: .home).path == [.gameHistory, .historyGame] && $0.historysGame?.ogsID == 43 }),
            ("A switch by the control of Home's game", { nav in
                self.showHomesGame(40, in: nav)
                GameControlSwitch.inPlace.perform(self.makeGame(44), on: .homeGame, in: nil, navigation: nav) { _ in
                    XCTFail("Home's route changes its game through the window")
                }
            }, { $0.stack(for: .home).path == [.homeGame] && $0.homesGame?.ogsID == 44 }),
            ("Back from Home's game", { nav in
                nav.showHomeGame(self.makeGame(41))
                nav.stack(for: .home).back()
            }, { $0.stack(for: .home).path == [] && $0.homesGame == nil }),
            ("Choosing a tab", { $0.select(.publicGames) }, { $0.rootView == .publicGames }),
            ("A profile", { $0.stack(for: .profile).openProfile(playerID: 7) },
             { $0.stack(for: .profile).path == [profile] }),
            ("A profile's game", { nav in
                let stack = nav.stack(for: .profile)
                stack.openProfile(playerID: 7)
                stack.openGame(self.makeGame(45), using: nav)
            }, { $0.stack(for: .profile).path == [profile, .game(45)] }),
            ("Try again on a profile's game", { nav in
                let stack = nav.stack(for: .profile)
                stack.openProfile(playerID: 7)
                stack.put(.failed(gameID: 46), at: .game(46), .onTop, by: .test)
                nav.retryPage(at: .game(46), in: stack)
            }, { $0.stack(for: .profile).path == [profile, .game(46)]
                && $0.stack(for: .profile).pages[.game(46)]?.isLoading == true }),
            ("Activity", { $0.openActivity(source: .activityBar, horizontalSizeClass: .regular) },
             { $0.main.activity != nil }),
            ("New game", { $0.home.showingNewGameView = true }, { $0.home.showingNewGameView }),
            ("Settings", { $0.home.showingSettings = true }, { $0.home.showingSettings }),
            ("The account sheet", { $0.main.accountSheet = .profile }, { $0.main.accountSheet == .profile }),
        ]
        for (name, act, applied) in actions {
            let (navigation, covering) = coveredWindow()
            act(navigation)
            XCTAssertTrue(applied(navigation), "\(name) applies at once")
            XCTAssertEqual(covering.dismissals, [], "\(name) takes nothing away")
            XCTAssertFalse(covering.isLookedAt(), "\(name) waits for nothing")
            XCTAssertFalse(navigation.isClearingTheWindow, name)
        }
    }

    /// Home's game and Game history are siblings: each takes the place of
    /// the other, and of whatever lies over it, in one change of Home's
    /// path, and the page of the one that went goes with it.
    @MainActor
    func testHistoryAndHomesGameTakeEachOthersPlaceInOneChange() {
        let navigation = NavigationService()
        let home = navigation.stack(for: .home)
        navigation.showHomeGame(makeGame(40))
        home.openProfile(playerID: 7)
        var paths: [[StackRoute]] = []
        let observation = home.$path.dropFirst().sink { paths.append($0) }
        defer { observation.cancel() }

        home.present(.gameHistory)
        XCTAssertEqual(paths, [[.gameHistory]], "Game history takes the place of Home's game in one change")
        XCTAssertNil(navigation.homesGame, "Home's game goes with its route")

        navigation.showHistoryGame(makeGame(41))
        home.openProfile(playerID: 8)
        paths = []
        navigation.showHomeGame(makeGame(42))
        XCTAssertEqual(paths, [[.homeGame]], "Home's game takes the place of Game history in one change")
        XCTAssertNil(navigation.historysGame, "Game history's game goes with its route")
        XCTAssertEqual(navigation.homesGame?.ogsID, 42)
    }

    /// The control of Home's game switches it in place: only the page of
    /// Home's route changes, with a new ticket, and keeps its picker flag;
    /// the path is never written, so nothing is pushed or popped. Where
    /// Home's route is not on top, the switch changes nothing: neither a
    /// page there that loads nor an open that waits for the window to be
    /// cleared.
    @MainActor
    func testInPlaceSwitchReplacesHomesPageOnly() throws {
        let navigation = NavigationService()
        let home = navigation.stack(for: .home)
        showHomesGame(makeGame(40), showsCarousel: false, in: navigation)
        let ticket = try XCTUnwrap(home.pages[.homeGame]?.ticket)
        let paths = Count(home.$path.dropFirst())
        let next = makeGame(41)

        GameControlSwitch.inPlace.perform(next, on: .homeGame, in: home, navigation: navigation) { _ in
            XCTFail("Home's route changes its game through the window")
        }

        XCTAssertTrue(navigation.homesGame === next)
        XCTAssertNotEqual(home.pages[.homeGame]?.ticket, ticket, "A page of its own")
        XCTAssertEqual(navigation.homesGameShowsCarousel, false, "The page keeps its picker flag")
        XCTAssertEqual(paths.value, 0, "The path is never written")

        navigation.requestGameOpen(try route(.home, game: 99))
        home.openProfile(playerID: 7)
        let pushes = paths.value
        navigation.switchHomesGame(to: makeGame(42))
        XCTAssertEqual(navigation.gameLoading(in: .home), 99, "Under a profile Home's page loads on")
        XCTAssertEqual(paths.value, pushes, "Only the profile's push")

        let (covered, covering) = coveredWindow()
        showHomesGame(40, in: covered)
        covered.stack(for: .home).openProfile(playerID: 7)
        covered.requestGameOpen(try route(.home, game: 98))
        XCTAssertNotNil(covered.heldInternalNavigation, "The open waits for the window to be cleared")
        covered.switchHomesGame(to: makeGame(43))
        XCTAssertEqual(covered.homesGame?.ogsID, 40)
        covering.goes()
        XCTAssertEqual(covered.gameLoading(in: .home), 98, "The open that waited runs")
    }

    /// Whether Home's game or Game history covers Home's list, for the
    /// review prompt. Its publisher says how the list stands at once, then
    /// each change once, as it happens.
    @MainActor
    func testHomesListCoverageFollowsHomesStack() throws {
        let navigation = NavigationService()
        let home = navigation.stack(for: .home)
        var sent: [Bool] = []
        let observation = navigation.homesListCoverage.sink { sent.append($0) }
        defer { observation.cancel() }
        let steps: [(name: String, act: @MainActor () throws -> Void, covered: Bool)] = [
            ("A profile over Home's list", { home.openProfile(playerID: 7) }, false),
            ("Home's game", { navigation.showHomeGame(self.makeGame(40)) }, true),
            ("A profile over Home's game", { home.openProfile(playerID: 8) }, true),
            ("Back to Home's game", { home.back() }, true),
            ("Back to the list", { home.back() }, false),
            ("Game history", { home.present(.gameHistory) }, true),
            ("Its game", { navigation.showHistoryGame(self.makeGame(41)) }, true),
            ("Back to Game history", { home.back() }, true),
            ("A link to Public games", { navigation.handle(route: try self.route(.publicGames)) }, true),
            ("A link to Home", { navigation.handle(route: try self.route(.home)) }, false),
            ("The bar's game", { navigation.goToActiveGame(game: self.makeGame(42)) }, true),
        ]
        var expected = [false]
        XCTAssertEqual(sent, expected, "How Home's list stands, at once")
        for (name, act, covered) in steps {
            try act()
            XCTAssertEqual(navigation.homesListIsCovered, covered, name)
            if expected.last != covered { expected.append(covered) }
            XCTAssertEqual(sent, expected, "\(name): each change once, as it happens")
        }
    }
}

extension AppRouteTests {
    /// The iPad's Now section is in its sidebar: as the sidebar goes, a
    /// popover it opened would point at nothing, so it closes. A sheet, or a
    /// list another opener opened, stays.
    @MainActor
    func testTheNowSectionsPopoverClosesAsItsSidebarGoes() {
        let navigation = NavigationService()
        let row = CGRect(x: 10, y: 600, width: 250, height: 60)
        navigation.openActivity(source: .nowSection, anchor: row, horizontalSizeClass: .regular)
        navigation.closeActivityPopover(openedFrom: .activityBar)
        XCTAssertNotNil(navigation.main.activity, "Another opener's close leaves it.")
        navigation.closeActivityPopover(openedFrom: .nowSection)
        XCTAssertNil(navigation.main.activity)

        navigation.openActivity(source: .activityBar, anchor: row, horizontalSizeClass: .regular)
        navigation.closeActivityPopover(openedFrom: .nowSection)
        XCTAssertEqual(navigation.main.activity?.source, .activityBar, "The bar's popover stays.")

        navigation.openActivity(source: .nowSection, anchor: row, horizontalSizeClass: .compact)
        navigation.closeActivityPopover(openedFrom: .nowSection)
        XCTAssertEqual(navigation.main.activity?.style, .sheet, "A sheet has no opener to lose.")
    }

    /// The Mac's Activity command opens the list as All activity does: a
    /// popover anchored at All activity while the Now section shows it, which
    /// follows it and outlives the section's own close; with no section, a
    /// sheet; over a game, the game's popover at any rate, hanging from the
    /// window's top.
    @MainActor
    func testTheMenuCommandOpensActivityAsAllActivityDoes() {
        let navigation = NavigationService()
        let allActivity = CGRect(x: 10, y: 696, width: 200, height: 44)
        let top = CGRect(x: 600, y: 52, width: 0, height: 0)

        navigation.openActivityFromMenuCommand(allActivity: allActivity, top: top)
        let popover = navigation.main.activity
        XCTAssertEqual(popover?.source, .menuCommand)
        XCTAssertEqual(popover?.style, .popover)
        XCTAssertEqual(popover?.anchor, allActivity, "It hangs from All activity.")
        XCTAssertEqual(popover?.focus, .top)
        XCTAssertEqual(popover?.place, .root(isMessagesTab: false))
        let moved = allActivity.offsetBy(dx: 0, dy: 160)
        navigation.moveActivityAnchor(to: moved, from: .nowSection)
        XCTAssertEqual(navigation.main.activity?.anchor, allActivity, "The section's own popover moves, not this one.")
        navigation.moveActivityAnchor(to: moved, from: .menuCommand)
        XCTAssertEqual(navigation.main.activity?.anchor, moved, "It follows All activity as the window resizes.")
        navigation.closeActivityPopover(openedFrom: .nowSection)
        XCTAssertEqual(navigation.main.activity?.sessionID, popover?.sessionID, "The section's close leaves it.")

        navigation.openActivityFromMenuCommand(allActivity: nil, top: top)
        XCTAssertEqual(navigation.main.activity?.style, .sheet, "With no Now section, nothing waiting, a sheet.")
        XCTAssertEqual(navigation.main.activity?.source, .menuCommand)
        XCTAssertNotEqual(navigation.main.activity?.sessionID, popover?.sessionID, "Each command is a new session.")

        let game = ActivityModel.Place.game(id: 42, isOwnGame: true, isLive: true, isOver: false)
        navigation.activityPlaces.set(.init(place: game, root: .home, isOnTop: true), for: UUID())
        let settled = expectation(description: "The place settles a main-queue turn later.")
        DispatchQueue.main.async { settled.fulfill() }
        wait(for: [settled], timeout: 1)
        navigation.openActivityFromMenuCommand(allActivity: nil, top: top)
        XCTAssertEqual(navigation.main.activity?.style, .popover, "Over a game, the game's popover.")
        XCTAssertEqual(navigation.main.activity?.anchor, top, "With no All activity, it hangs from the window's top.")
        XCTAssertEqual(navigation.main.activity?.place, game)
        navigation.openActivityFromMenuCommand(allActivity: allActivity, top: top)
        XCTAssertEqual(navigation.main.activity?.anchor, allActivity, "Over a game too it hangs from All activity.")
        XCTAssertEqual(navigation.main.activity?.style, .popover)
    }
}
