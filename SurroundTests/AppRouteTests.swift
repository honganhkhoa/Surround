//
//  AppRouteTests.swift
//  SurroundTests
//

import Combine
import SwiftUI
import XCTest

final class AppRouteTests: XCTestCase {
    private enum ResolverError: Error {
        case failed
    }

    #if targetEnvironment(macCatalyst)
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
    func testFoundGameRouteDismissesTrackedSheetsAndRemainsPending() throws {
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
        XCTAssertEqual(navigation.stack(for: .home).path, [.homeGame], "Home returns to its game.")
        XCTAssertTrue(navigation.homesGame === currentHomeGame)
        XCTAssertEqual(navigation.homesGameShowsCarousel, false)
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [], "Every other tab goes back to its root.")
        XCTAssertNil(navigation.publicGamesGame)
        XCTAssertEqual(navigation.pendingGameOpen?.rootView, .home)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
        XCTAssertEqual(navigation.pendingGameOpen?.clearsItsTab, true,
                       "The screens over Home's list go if a link's game has to be fetched.")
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
        XCTAssertNil(navigation.pendingGameOpen)
    }

    @MainActor
    func testActiveGameTapReplacesHomeDetailWithoutPoppingAndSupersedesPendingRoute() throws {
        let navigation = NavigationService()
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
        XCTAssertNotNil(navigation.pendingGameOpen)

        // The current Home destination must remain presented throughout the
        // replacement; a path without it would start a competing back
        // navigation. Only the page of Home's route changes.
        let homePaths = Count(navigation.stack(for: .home).$path.dropFirst())
        var publishedHomeGameIDs = [Int?]()
        let observation = navigation.homesGameIDs.dropFirst().sink {
            publishedHomeGameIDs.append($0)
        }
        defer { observation.cancel() }

        navigation.goToActiveGame(game: liveGame)

        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertTrue(navigation.homesGame === liveGame)
        XCTAssertEqual(navigation.homesGameShowsCarousel, true)
        XCTAssertNil(navigation.pendingGameOpen)
        XCTAssertEqual(homePaths.value, 0, "Home's path is never written")
        XCTAssertEqual(publishedHomeGameIDs, [liveGame.ogsID])
    }

    @MainActor
    func testAGamePickedOnHomeTakesThePlaceOfAnOpenOnItsWay() throws {
        let navigation = NavigationService()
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
        XCTAssertNotNil(navigation.pendingGameOpen)

        navigation.showHomeGame(picked, showsCarousel: false)

        XCTAssertNil(navigation.pendingGameOpen,
                     "The open on its way must not replace the picked game when it arrives.")
        XCTAssertTrue(navigation.homesGame === picked)
        XCTAssertEqual(navigation.homesGameShowsCarousel, false)
        XCTAssertEqual(navigation.stack(for: .home).path, [.homeGame])
    }

    @MainActor
    func testAGamePickedOnHomeKeepsAnOpenOnItsWayToPublicGames() throws {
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

        XCTAssertEqual(navigation.pendingGameOpen?.rootView, .publicGames)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 99)
        XCTAssertTrue(navigation.homesGame === picked)
    }

    @MainActor
    func testAGamePickedInPublicGamesTakesThePlaceOfAnOpenOnItsWay() throws {
        let navigation = NavigationService()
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
        XCTAssertEqual(navigation.pendingGameOpen?.rootView, .home,
                       "A pick in Public games leaves an open on its way to Home.")

        navigation.requestGameOpen(
            try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 99))
        )
        navigation.showPublicGame(picked)

        XCTAssertNil(navigation.pendingGameOpen,
                     "The open on its way must not replace the picked game when it arrives.")
        XCTAssertTrue(navigation.publicGamesGame === picked)
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [.publicGame])
    }

    @MainActor
    func testAGamePickedInGameHistoryTakesThePlaceOfAnOpenOnItsWayToHome() throws {
        let navigation = NavigationService()
        let picked = makeGame(41)
        navigation.stack(for: .home).present(.gameHistory)
        navigation.requestGameOpen(try route(.publicGames, game: 98))
        navigation.showHistoryGame(picked)
        XCTAssertEqual(navigation.pendingGameOpen?.rootView, .publicGames,
                       "A pick in Game history leaves an open on its way to Public games.")

        navigation.requestGameOpen(try route(.home, game: 99))
        navigation.showHistoryGame(picked)

        XCTAssertNil(navigation.pendingGameOpen,
                     "Game history is Home's: the open's game would take its place when it arrived.")
        XCTAssertTrue(navigation.historysGame === picked)
        XCTAssertEqual(navigation.stack(for: .home).path, [.gameHistory, .historyGame], "Over Game history")
    }

    /// An open's game shows in the open's tab when it comes, unless another
    /// open took the open's place meanwhile.
    @MainActor
    func testAnOpensGameShowsInItsTabWhenItArrives() throws {
        let navigation = NavigationService()
        navigation.requestGameOpen(try route(.home, game: 40))
        let replaced = try XCTUnwrap(navigation.pendingGameOpen)
        navigation.requestGameOpen(try route(.home, game: 41))
        let latest = try XCTUnwrap(navigation.pendingGameOpen)

        navigation.finishGameOpen(replaced, with: makeGame(40))
        XCTAssertNil(navigation.homesGame, "An open whose place another took shows nothing")
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 41)

        navigation.finishGameOpen(latest, with: makeGame(41))
        XCTAssertEqual(navigation.homesGame?.ogsID, 41)
        XCTAssertEqual(navigation.homesGameShowsCarousel, true, "A game that has not finished shows its carousel")
        XCTAssertNil(navigation.pendingGameOpen)

        navigation.requestGameOpen(try route(.publicGames, game: 42))
        navigation.finishGameOpen(try XCTUnwrap(navigation.pendingGameOpen), with: makeGame(42))
        XCTAssertEqual(navigation.publicGamesGame?.ogsID, 42)
        XCTAssertEqual(navigation.homesGame?.ogsID, 41, "Home keeps its game")
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [.publicGame])
        XCTAssertNil(navigation.pendingGameOpen)

        navigation.requestGameOpen(try route(.home, game: 43))
        let finished = makeGame(43)
        finished.gamePhase = .finished
        navigation.finishGameOpen(try XCTUnwrap(navigation.pendingGameOpen), with: finished)
        XCTAssertEqual(navigation.homesGame?.ogsID, 43)
        XCTAssertEqual(navigation.homesGameShowsCarousel, false, "A finished game shows none")
    }

    /// A tab that is left stays on screen for about a second. An open's game
    /// that comes meanwhile waits until it has gone, or until the person is
    /// back in it, and the window stays in the tab that the person chose.
    @MainActor
    func testAGameThatArrivesAsItsTabIsLeftWaitsUntilTheTabHasGone() throws {
        for comesBack in [false, true] {
            let context = comesBack ? "Back in the tab" : "Once the tab has gone"
            let navigation = NavigationService()
            var looks: [() -> Void] = []
            navigation.looksAgain = { looks.append($0) }
            func look() {
                let next = looks
                looks = []
                next.forEach { $0() }
            }
            let home = navigation.stack(for: .home)
            let host = UUID()
            home.hostAppeared(host, inSelectedTab: true)
            navigation.requestGameOpen(try route(.home, game: 40))
            let request = try XCTUnwrap(navigation.pendingGameOpen)
            navigation.select(.publicGames)
            home.tabChanged(for: host, isSelected: false)

            navigation.finishGameOpen(request, with: makeGame(40))
            look()
            XCTAssertNil(navigation.homesGame, "Home is still on screen, on its way out")
            XCTAssertEqual(navigation.pendingGameOpen?.id, request.id, "The open is still on its way")

            if comesBack { navigation.select(.home) } else { home.hostDisappeared(host) }
            look()
            XCTAssertEqual(navigation.homesGame?.ogsID, 40, context)
            XCTAssertNil(navigation.pendingGameOpen, context)
            XCTAssertEqual(navigation.rootView, comesBack ? .home : .publicGames, context)
            XCTAssertTrue(looks.isEmpty, "\(context): it looks no more")
        }
    }

    /// While it waits another open can take its place, as before it came. It
    /// waits for ten seconds of looks at most, and not at all for a tab that
    /// is not on screen.
    @MainActor
    func testAGameWaitsForItsTabToGoOnlyWhileItsOpenIsTheLatestAndNotForEver() throws {
        let navigation = NavigationService()
        let home = navigation.stack(for: .home)
        let host = UUID()
        var next: (() -> Void)?
        var looks = 0
        navigation.looksAgain = { next = $0; looks += 1 }
        func leaveHome() throws -> PendingGameOpen {
            home.hostAppeared(host, inSelectedTab: true)
            navigation.requestGameOpen(try route(.home, game: 40))
            navigation.select(.publicGames)
            home.tabChanged(for: host, isSelected: false)
            return try XCTUnwrap(navigation.pendingGameOpen)
        }

        navigation.finishGameOpen(try leaveHome(), with: makeGame(40))
        navigation.requestGameOpen(try route(.publicGames, game: 98))
        next?()
        XCTAssertNil(navigation.homesGame, "Another open took its place")
        XCTAssertEqual(looks, 1)

        looks = 0
        navigation.finishGameOpen(try leaveHome(), with: makeGame(40))
        for _ in 2..<NavigationService.longestClearing { next?() }
        XCTAssertNil(navigation.homesGame, "It waits until the last look")
        next?()
        XCTAssertEqual(navigation.homesGame?.ogsID, 40, "The tab never goes")
        XCTAssertEqual(looks, NavigationService.longestClearing - 1)

        looks = 0
        home.reset(preserving: nil)
        let request = try leaveHome()
        home.hostDisappeared(host)
        navigation.finishGameOpen(request, with: makeGame(40))
        XCTAssertEqual(navigation.homesGame?.ogsID, 40, "Home has gone already")
        XCTAssertEqual(looks, 0)
    }

    /// An open's game that comes while the window's account is covered by a
    /// superchat shows, and an open held under the cover, which came later,
    /// still runs once the cover lowers: an arrival ends no open but its own.
    @MainActor
    func testAGameThatArrivesLeavesTheOpenHeldUnderTheCover() throws {
        let cover = Cover(isRaised: false)
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        navigation.requestGameOpen(try route(.home, game: 40))
        let request = try XCTUnwrap(navigation.pendingGameOpen)
        cover.isRaised = true
        navigation.goToActiveGame(game: makeGame(45))

        navigation.finishGameOpen(request, with: makeGame(40))
        XCTAssertEqual(navigation.homesGame?.ogsID, 40)
        XCTAssertNil(navigation.pendingGameOpen)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.homesGame?.ogsID, 45, "The open held under the cover runs")
    }

    /// The same while the window is being cleared, where a pick would end
    /// the open held under the cover. An open of another of Home's games
    /// runs at once while Home's game is on top, and starts the clearing.
    @MainActor
    func testAGameThatArrivesAsTheWindowIsClearedLeavesTheOpenHeldUnderTheCover() throws {
        try skipOnTheMac()
        let cover = Cover(isRaised: false)
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let covering = Covering()
        navigation.windowPresentations = covering
        navigation.looksAgain = covering.looksAgain
        showHomesGame(39, in: navigation)
        navigation.requestGameOpen(try route(.home, game: 40))
        let request = try XCTUnwrap(navigation.pendingGameOpen)
        XCTAssertTrue(navigation.isClearingTheWindow)
        cover.isRaised = true
        navigation.goToActiveGame(game: makeGame(45))

        navigation.finishGameOpen(request, with: makeGame(40))
        XCTAssertEqual(navigation.homesGame?.ogsID, 40)
        covering.goes()
        XCTAssertFalse(navigation.isClearingTheWindow)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.homesGame?.ogsID, 45, "The open held under the cover runs")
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
            XCTAssertEqual(navigation.stack(for: .publicGames).path, [], section.rawValue)
            XCTAssertNil(navigation.publicGamesGame, section.rawValue)
            XCTAssertNil(navigation.pendingGameOpen, section.rawValue)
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
        // live game and resolved routes jump between them; each starts again
        // from the full game view.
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
    func testPublicGameRoutePreservesCurrentPublicDetail() throws {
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
        XCTAssertTrue(
            navigation.publicGamesGame === currentPublicGame
        )
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [.publicGame])
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
    }

    /// A game open resets no tab. What covers the window is not its business:
    /// on an iPhone or an iPad the window has been cleared by then, and the
    /// Mac leaves it.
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
        let stackChanges = countStackChanges(of: navigation)

        navigation.requestGameOpen(
            try XCTUnwrap(
                AppRoute(rootView: .home, ogsGameID: 42)
            )
        )

        XCTAssertTrue(navigation.homesGame === currentGame)
        XCTAssertEqual(stackChanges.value, 0, "Home's game was on top already, and no other stack changes.")
        XCTAssertEqual(navigation.stack(for: .publicGames).path.count, 1)
        XCTAssertTrue(navigation.home.showingNewGameView, "The Mac keeps New game unless the open closes it.")
        XCTAssertTrue(navigation.home.showingSettings)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
        XCTAssertEqual(navigation.pendingGameOpen?.clearsItsTab, false, "Home keeps its screens until the game is there.")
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
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
    }

    @MainActor
    func testChallengeReplyOpensFromItsOwnOrDismissedSheet() throws {
        for dismissed in [false, true] {
            let navigation = NavigationService()
            navigation.home.showingNewGameView = true
            let open = navigation.openerForChallenge(closesNewGame: true)
            if dismissed { navigation.home.showingNewGameView = false }
            open(42)
            XCTAssertFalse(navigation.home.showingNewGameView)
            let request = try XCTUnwrap(navigation.pendingGameOpen)
            XCTAssertEqual(request.ogsGameID, 42)
            navigation.finishGameOpen(request, with: makeGame(42))
            XCTAssertEqual(navigation.homesGame?.ogsID, 42)
        }
    }

    @MainActor
    func testChallengeReplyCannotClearANewerSheetOrAReusedWindow() {
        let (navigation, window) = coveredWindow()
        navigation.home.showingNewGameView = true
        let open = navigation.openerForChallenge(closesNewGame: true)
        navigation.home.showingNewGameView = false
        navigation.home.showingNewGameView = true
        let replacement = navigation.home.newGamePresentation
        open(42)
        XCTAssertEqual(navigation.home.newGamePresentation, replacement)
        XCTAssertNil(navigation.pendingGameOpen)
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
        XCTAssertNil(navigation.pendingGameOpen)
        navigation.openerForChallenge(closesNewGame: false)(43)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 43)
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
        navigation.openerForChallenge(closesNewGame: true)(42)
        XCTAssertNotNil(navigation.heldInternalNavigation)
        let replacement = activity()
        navigation.main.activity = replacement
        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.main.activity, replacement)
        XCTAssertNil(navigation.pendingGameOpen)
        navigation.openerForChallenge(closesNewGame: true)(43)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 43)
        XCTAssertNil(navigation.main.activity)
    }

    @MainActor
    func testAnEarlierInvitationCannotReplaceANewerAcceptedGame() throws {
        for loading in [false, true] {
            let navigation = NavigationService()
            let first = navigation.openerForChallenge(closesNewGame: false)
            let second = navigation.openerForChallenge(closesNewGame: false)
            if loading { first(41) }
            let previous = navigation.pendingGameOpen
            second(42)
            let selected = try XCTUnwrap(navigation.pendingGameOpen)
            XCTAssertEqual(selected.ogsGameID, 42)
            if let previous {
                navigation.finishGameOpen(previous, with: makeGame(41))
                XCTAssertEqual(navigation.pendingGameOpen?.id, selected.id)
            }
            navigation.finishGameOpen(selected, with: makeGame(42))
            if !loading { first(41) }
            XCTAssertNil(navigation.pendingGameOpen)
            XCTAssertEqual(navigation.homesGame?.ogsID, 42)
        }
    }

    @MainActor
    func testChallengeRepliesKeepTheMostRecentSuccessfulChoiceUnderACover() {
        let cover = Cover()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let first = navigation.openerForChallenge(closesNewGame: false)
        let second = navigation.openerForChallenge(closesNewGame: false)
        _ = navigation.openerForChallenge(closesNewGame: false) // No game came back.
        second(42)
        first(41)
        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
    }

    @MainActor
    func testPickingAPublicGamePreventsALateInvitationFromTakingFocus() {
        let navigation = NavigationService()
        let open = navigation.openerForChallenge(closesNewGame: false)
        navigation.select(.publicGames)
        navigation.showPublicGame(makeGame(41))
        open(42)
        XCTAssertNil(navigation.pendingGameOpen)
        XCTAssertEqual(navigation.rootView, .publicGames)
        XCTAssertEqual(navigation.publicGamesGame?.ogsID, 41)
    }

    @MainActor
    func testChallengeReplyProtectsLaterGameChoicesAndEditsThroughLoading() throws {
        let navigation = NavigationService()
        let stale = navigation.openerForChallenge(closesNewGame: false)
        navigation.showHomeGame(makeGame(41))
        stale(42)
        XCTAssertNil(navigation.pendingGameOpen)
        let stack = navigation.stack(for: .home)
        let page = try XCTUnwrap(stack.pages[.homeGame])
        for kind in [StackRouter.GameEdit.Kind.stone, .study] {
            for whileLoading in [false, true] {
                let open = navigation.openerForChallenge(closesNewGame: false)
                if whileLoading { open(42) }
                let owner = UUID()
                stack.reportGameEdit(.init(ticket: page.ticket, kind: kind), owner: owner)
                if whileLoading {
                    let request = try XCTUnwrap(navigation.pendingGameOpen)
                    navigation.finishGameOpen(request, with: makeGame(42))
                } else {
                    open(42)
                }
                XCTAssertNil(navigation.pendingGameOpen)
                XCTAssertEqual(navigation.homesGame?.ogsID, 41)
                stack.reportGameEdit(nil, owner: owner)
            }
        }
        let open = navigation.openerForChallenge(closesNewGame: false)
        navigation.demoGames.open(NSObject())
        open(42)
        XCTAssertNotNil(navigation.demoGames.presentation)
        XCTAssertNil(navigation.pendingGameOpen)
    }

    @MainActor
    func testRepeatedGameRouteCreatesUniqueRetryToken() throws {
        let navigation = NavigationService()
        let route = try XCTUnwrap(
            AppRoute(rootView: .home, ogsGameID: 42)
        )

        navigation.handle(route: route)
        let firstID = try XCTUnwrap(navigation.pendingGameOpen?.id)
        navigation.handle(route: route)
        let secondID = try XCTUnwrap(navigation.pendingGameOpen?.id)

        XCTAssertNotEqual(firstID, secondID)
    }

    @MainActor
    func testGameResolverPrefersActiveThenSharedOverview() async throws {
        var requestedREST = false
        var restRequired = false
        let activeResolver = GameOpenResolver<String>(
            activeGame: { _ in "active" },
            sharedOverviewGame: { _ in "overview" },
            restGame: { _ in
                requestedREST = true
                return "rest"
            }
        )
        let active = try await activeResolver.resolve(
            gameID: 1,
            onRESTRequired: { restRequired = true }
        )
        XCTAssertEqual(active.game, "active")
        XCTAssertEqual(active.source, .activeGame)
        XCTAssertFalse(requestedREST)
        XCTAssertFalse(restRequired)

        let overviewResolver = GameOpenResolver<String>(
            activeGame: { _ in nil },
            sharedOverviewGame: { _ in "overview" },
            restGame: { _ in
                requestedREST = true
                return "rest"
            }
        )
        let overview = try await overviewResolver.resolve(gameID: 1)
        XCTAssertEqual(overview.game, "overview")
        XCTAssertEqual(overview.source, .sharedOverview)
        XCTAssertFalse(requestedREST)
    }

    @MainActor
    func testGameResolverUsesRESTAndAllowsFinishedValue() async throws {
        var restRequired = false
        let resolver = GameOpenResolver<String>(
            activeGame: { _ in nil },
            sharedOverviewGame: { _ in nil },
            restGame: { gameID in "finished-\(gameID)" }
        )

        let resolution = try await resolver.resolve(
            gameID: 42,
            onRESTRequired: { restRequired = true }
        )

        XCTAssertTrue(restRequired)
        XCTAssertEqual(resolution.game, "finished-42")
        XCTAssertEqual(resolution.source, .rest)
    }

    @MainActor
    func testGameResolverPropagatesRESTFailure() async {
        let resolver = GameOpenResolver<String>(
            activeGame: { _ in nil },
            sharedOverviewGame: { _ in nil },
            restGame: { _ in throw ResolverError.failed }
        )

        do {
            _ = try await resolver.resolve(gameID: 42)
            XCTFail("Expected REST failure")
        } catch {
            XCTAssertTrue(error is ResolverError)
        }
    }

    @MainActor
    func testGameResolverHonorsCancellation() async {
        let resolver = GameOpenResolver<String>(
            activeGame: { _ in nil },
            sharedOverviewGame: { _ in nil },
            restGame: { _ in
                try await Task.sleep(for: .seconds(5))
                return "late"
            }
        )
        let task = Task { try await resolver.resolve(gameID: 42) }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testGameResolverCallbacksStayOnMainActor() async throws {
        var didRequireREST = false
        let resolver = GameOpenResolver<String>(
            activeGame: { _ in
                XCTAssertTrue(Thread.isMainThread)
                return nil
            },
            sharedOverviewGame: { _ in
                XCTAssertTrue(Thread.isMainThread)
                return nil
            },
            restGame: { _ in
                XCTAssertTrue(Thread.isMainThread)
                return "rest"
            }
        )

        let resolution = try await resolver.resolve(
            gameID: 42,
            onRESTRequired: {
                XCTAssertTrue(Thread.isMainThread)
                didRequireREST = true
            }
        )

        XCTAssertTrue(didRequireREST)
        XCTAssertEqual(resolution.game, "rest")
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

    /// Each game open that runs starts a request of its own, with an id of
    /// its own (`PendingGameOpen`), however its tab's stack stands.
    @MainActor
    private func countGameOpens(of navigation: NavigationService) -> Count {
        Count(navigation.$pendingGameOpen.dropFirst().compactMap { $0?.id }.removeDuplicates())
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
        // What the window shows when the cover rises: an open in flight,
        // a Home game and tracked sheets.
        navigation.requestGameOpen(try route(.publicGames, game: 40))
        let pending = try XCTUnwrap(navigation.pendingGameOpen)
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
        navigation.requestGameOpen(try route(.home, game: 44), closesNewGame: true)
        navigation.openMessagesInbox()
        navigation.goToActiveGame(game: makeGame(45))

        XCTAssertEqual(navigation.rootView, .publicGames)
        XCTAssertEqual(navigation.pendingGameOpen, pending)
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

        /// UIKit took everything away, and the service looks until it knows:
        /// each round, every look it had asked for.
        func goes(looks: Int = NavigationService.emptyLooksInARow) {
            names = []
            isMoving = false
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
        return (navigation, covering)
    }

    /// Every way to open something, each to a place of its own.
    private var everyOpen: [(name: String, open: @MainActor (NavigationService) throws -> Void,
                             hasRun: @MainActor (NavigationService) -> Bool)] {
        [
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.home, game: 43))) },
             { $0.pendingGameOpen?.ogsGameID == 43 }),
            ("A found match", { $0.handle(route: try self.route(.home, game: 44)) },
             { $0.pendingGameOpen?.ogsGameID == 44 }),
            ("An accepted challenge's game", { $0.requestGameOpen(try self.route(.home, game: 45)) },
             { $0.pendingGameOpen?.ogsGameID == 45 }),
            ("A row of the list", { $0.openGame(46, closesNewGame: true) },
             { $0.pendingGameOpen?.ogsGameID == 46 }),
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
        try skipOnTheMac()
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

    /// New game goes with whatever else covers the window, also when the
    /// open does not ask for it: that flag is for the Mac.
    @MainActor
    func testEveryOpenClosesNewGameOnAnIPhoneOrAnIPad() throws {
        try skipOnTheMac()
        let (navigation, covering) = coveredWindow()
        navigation.openGame(46, closesNewGame: false)
        XCTAssertEqual(covering.dismissals, [true])
        XCTAssertNil(navigation.pendingGameOpen)
        covering.goes()
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 46)
    }

    /// The demo game is the window's: kept, its request would have another
    /// screen present the demo again, over what the open shows. It ends as
    /// the window starts to be cleared, and a later one as the open runs. On
    /// the Mac the open runs at once, and ends it too.
    @MainActor
    func testEveryOpenEndsTheDemoGame() throws {
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            navigation.demoGames.open(NSObject())
            try open(navigation)
            XCTAssertNil(navigation.demoGames.presentation, "\(name) ends the demo")
            #if !targetEnvironment(macCatalyst)
            navigation.demoGames.open(NSObject())
            covering.goes()
            XCTAssertNil(navigation.demoGames.presentation, "\(name): and one that opened meanwhile")
            #endif
            XCTAssertTrue(hasRun(navigation), name)
        }
    }

    /// With nothing over the window's screens an open runs at once.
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

    /// Several opens can come while the window is being cleared, such as a
    /// link and then the answer to an accepted challenge. UIKit is asked
    /// once, and the latest open runs.
    @MainActor
    func testTheLatestOpenRunsOnceTheWindowIsClear() throws {
        try skipOnTheMac()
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

    /// An open that waits takes the place of one still on its way, such as a
    /// game that was being fetched when the user picked another from
    /// Activity. The earlier request ends as the later open starts to wait:
    /// left alone, its fetch could finish meanwhile and push that game while
    /// the list is still closing.
    @MainActor
    func testAnOpenThatWaitsEndsTheOpenThatWasOnItsWay() throws {
        try skipOnTheMac()
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            covering.goes()
            navigation.requestGameOpen(try route(.home, game: 40))
            XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 40, "\(name): game 40 is being fetched")
            covering.comesUp()

            try open(navigation)
            XCTAssertNil(navigation.pendingGameOpen, "\(name): game 40's request ends as the open starts to wait")
            covering.goes()
            XCTAssertTrue(hasRun(navigation), "\(name) ran in its place")
        }
    }

    /// An open that only changes the game Home's route already shows pushes
    /// no screen, so it runs at once: a row of that game's control's popover
    /// changes the game as the popover closes. It still clears the window,
    /// so a link to the game you are in closes that game's Settings.
    @MainActor
    func testAnOpenThatChangesHomesGameInPlaceRunsAtOnce() throws {
        try skipOnTheMac()
        let opens: [(String, @MainActor (NavigationService) throws -> Void, Int)] = [
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.home, game: 43))) }, 43),
            ("An accepted challenge's game", { $0.requestGameOpen(try self.route(.home, game: 45)) }, 45),
            ("A row of the popover", { $0.goToActiveGame(game: self.makeGame(47)) }, 47),
        ]
        for (name, open, game) in opens {
            let (navigation, covering) = coveredWindow()
            showHomesGame(41, in: navigation)
            let stackChanges = countStackChanges(of: navigation), opens = countGameOpens(of: navigation)

            try open(navigation)
            XCTAssertEqual(covering.dismissals, [true], name)
            let opened = navigation.pendingGameOpen?.ogsGameID ?? navigation.homesGame?.ogsID
            XCTAssertEqual(opened, game, "\(name) runs at once")
            XCTAssertNil(navigation.heldInternalNavigation, name)
            let ran = stackChanges.value, requests = opens.value

            covering.goes()
            XCTAssertEqual(stackChanges.value, ran, "\(name): nothing is left to run")
            XCTAssertEqual(opens.value, requests, "\(name) does not run again")
            XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID ?? navigation.homesGame?.ogsID, game, name)
        }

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
        try skipOnTheMac()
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
        try skipOnTheMac()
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
        try skipOnTheMac()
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
        try skipOnTheMac()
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
        try skipOnTheMac()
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
        try skipOnTheMac()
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
        try skipOnTheMac()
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
    /// open to Home only changes it, and runs at once.
    @MainActor
    func testAnOpenAfterAPickWaitsAndRuns() throws {
        try skipOnTheMac()
        let (navigation, covering) = coveredWindow()
        navigation.select(.publicGames)
        navigation.goToActiveGame(game: makeGame(45))
        // UIKit has taken the sheet away, so a clearing that the pick ended
        // would leave nothing for the next open to wait for.
        covering.goes(looks: NavigationService.emptyLooksInARow - 1)
        navigation.showPublicGame(makeGame(41))
        navigation.openGame(46, closesNewGame: true)
        XCTAssertNil(navigation.pendingGameOpen, "It waits for the clearing under way")
        XCTAssertEqual(covering.dismissals, [true], "UIKit is asked once")

        covering.goes()
        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 46)
        XCTAssertNil(navigation.homesGame, "Only the latest open runs")
        XCTAssertEqual(navigation.publicGamesGame?.ogsID, 41, "Public games keeps the pick")
    }

    /// The control of Home's game switches it in place, which is a pick on
    /// Home: an open that waits never runs. With Home's game on top only an
    /// open that leaves the game waits; one that changes it runs at once.
    @MainActor
    func testASwitchByHomesGameControlEndsTheOpenThatWaits() throws {
        try skipOnTheMac()
        let opens: [(name: String, open: @MainActor (NavigationService) throws -> Void,
                     hasRun: @MainActor (NavigationService) -> Bool)] = [
            ("A link to Home", { XCTAssertTrue($0.handle(appURL: try self.link(.home))) },
             { $0.homesGame == nil }),
            ("A link to a public game", { XCTAssertTrue($0.handle(appURL: try self.link(.publicGames, game: 43))) },
             { $0.pendingGameOpen?.ogsGameID == 43 }),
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
        try skipOnTheMac()
        let (navigation, covering) = coveredWindow()
        navigation.goToActiveGame(game: makeGame(45))
        stackWithAProfile(on: nil, in: navigation).openGame(makeGame(41), using: navigation)
        covering.goes()
        XCTAssertEqual(navigation.homesGame?.ogsID, 45, "The open runs")
    }

    /// A game picked on a profile on a tab's own stack takes the place of an
    /// open on its way to that tab, as a pick in the tab's list does, and
    /// leaves one on its way to another. One picked in a sheet ends nothing.
    @MainActor
    func testAPickOnAProfileTakesThePlaceOfAnOpenOnItsWayToItsTab() throws {
        let navigation = NavigationService()
        navigation.requestGameOpen(try route(.home, game: 99))
        stackWithAProfile(on: nil, in: navigation).openGame(makeGame(41), using: navigation)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 99, "A pick in a sheet ends nothing")
        stackWithAProfile(on: .publicGames, in: navigation).openGame(makeGame(41), using: navigation)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 99, "A pick on another tab leaves it")

        let home = stackWithAProfile(on: .home, in: navigation)
        home.openGame(makeGame(41), using: navigation)
        XCTAssertNil(navigation.pendingGameOpen, "Its game would replace the pick when it arrived")
        XCTAssertEqual(topGame(of: home)?.ogsID, 41)

        navigation.requestGameOpen(try route(.home, game: 98))
        let biography = stackWithAProfile(on: .home, in: navigation)
        biography.openGame(gameID: 42, using: navigation, service: OGSService.previewInstance())
        XCTAssertNil(navigation.pendingGameOpen, "A biography's game link is a pick too")
        XCTAssertEqual(biography.path.last, .game(42))
    }

    /// Picking the game below a profile again returns to it, and is a pick
    /// all the same: the open that waits never runs. The window's own Home
    /// stack knows its tab before any view of it appears: views used to
    /// tell it as they appeared.
    @MainActor
    func testAPickOfTheGameBelowAProfileEndsTheOpenThatWaits() throws {
        try skipOnTheMac()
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
    func testAGamePagesAnswerWaitsWhileAPresentationMoves() throws {
        try skipOnTheMac()
        let (navigation, covering) = coveredWindow()
        let loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let stack = navigation.stack(for: .profile)
        stack.openProfile(playerID: 7)
        stack.openGame(gameID: 90_101, using: navigation, service: .previewInstance())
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
    func testAWaitingAnswerFillsNoPageThatTookItsPlace() throws {
        try skipOnTheMac()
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
            stack.openGame(gameID: gameID, using: navigation, service: ogs)
            covering.isMoving = true
            loads.answer(gameID, with: NavigationProbe.game(gameID))
            XCTAssertEqual(stack.pages[.game(gameID)]?.isLoading, true, "\(change): the answer waits")

            if change == "A new account" {
                ogs.user = OGSUser(username: "Second", id: 102)
            } else {
                stack.remove(.game(gameID))
                stack.openGame(gameID: gameID, using: navigation, service: ogs)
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
    /// every stack of the window, a sheet's too; a page that shows its game
    /// keeps it. Messages' and Profile's stacks are emptied as before, and
    /// their pages' loads end.
    @MainActor
    func testANewAccountLoadsAgainEachPageWhoseGameHasNotCome() {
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
            stack.openGame(gameID: gameID, using: navigation, service: ogs)
        }
        loads.fail(failed)
        loads.answer(shown, with: NavigationProbe.game(shown))
        XCTAssertEqual(loads.started, [loading, failed, shown, inASheet, onProfile])

        ogs.user = OGSUser(username: "First", id: 101)
        XCTAssertEqual(loads.started.count, 5, "The same account loads nothing again")
        ogs.user = OGSUser(username: "Second", id: 102)
        XCTAssertEqual(loads.started.sorted(), [loading, loading, failed, failed, shown, inASheet, inASheet, onProfile],
                       "Each page whose game has not come loads again")
        XCTAssertEqual(loads.cancelled.sorted(), [loading, inASheet, onProfile], "Their earlier loads end")
        XCTAssertEqual(home.pages[.game(failed)]?.isLoading, true, "A page that failed loads again")
        XCTAssertEqual(home.pages[.game(shown)]?.game?.ogsID, shown, "A page that shows its game keeps it")
        XCTAssertTrue(profile.pages.isEmpty, "Profile's stack is emptied")
        let (homePath, sheetPath) = (home.path, sheet.path)
        loads.answer(loading, with: NavigationProbe.game(loading))
        loads.answer(inASheet, with: NavigationProbe.game(inASheet))
        XCTAssertEqual(home.pages[.game(loading)]?.game?.ogsID, loading)
        XCTAssertEqual(sheet.pages[.game(inASheet)]?.game?.ogsID, inASheet)
        XCTAssertEqual(home.path, homePath, "A page is filled where it stands, under other screens")
        XCTAssertEqual(sheet.path, sheetPath)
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

    /// The Mac runs every open at once (`NavigationService.holdsInternal`).
    private func skipOnTheMac() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac's opens wait for nothing.")
        #endif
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
        XCTAssertNil(windowA.pendingGameOpen)
        XCTAssertEqual(opensB.value, 1)
        XCTAssertEqual(windowB.rootView, .publicGames)
        XCTAssertEqual(windowB.pendingGameOpen?.ogsGameID, 52)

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
        XCTAssertNil(windowA.pendingGameOpen)
        XCTAssertEqual(opensB.value, 2)
        XCTAssertEqual(windowB.pendingGameOpen?.ogsGameID, 54)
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
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 61)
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
        XCTAssertEqual(windowA.pendingGameOpen?.ogsGameID, 64)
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
        navigation.requestGameOpen(try route(.home, game: 71), closesNewGame: true)
        XCTAssertTrue(navigation.home.showingNewGameView, "New game stays open under the cover.")
        XCTAssertEqual(navigation.main.activity, activity, "So does the Activity list.")
        XCTAssertEqual(navigation.rootView, .publicGames)
        XCTAssertNil(navigation.pendingGameOpen)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertNil(navigation.main.activity, "The list closes with the open it waited for.")
        XCTAssertEqual(navigation.rootView, .home)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 71)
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
        XCTAssertNil(navigation.pendingGameOpen)
        XCTAssertEqual(opens.value, 1, "Only the window's latest internal open ran: the link's never started.")
        XCTAssertEqual(messages.path, [], "The bar's game sends every other tab back to its root.")
    }

    @MainActor
    func testAllMessagesShowsTheInboxOnTopAndHomeKeepsItsGame() throws {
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
        XCTAssertEqual(messages.path, [], "Every stack pops, Messages' own too, so the inbox is on top.")
        XCTAssertEqual(navigation.stack(for: .home).path, [.homeGame])
        XCTAssertTrue(navigation.homesGame === homeGame, "Home keeps its game, as when a game opens there.")
        XCTAssertEqual(navigation.stack(for: .publicGames).path, [])
        XCTAssertNil(navigation.publicGamesGame)
        let changed: Set<RootView> = [.home, .publicGames, .privateMessages]
        XCTAssertEqual(paths.map(\.value), RootView.allCases.map { changed.contains($0) ? 1 : 0 },
                       "Each stack with screens to pop changes once, and no other changes.")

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
        XCTAssertNil(navigation.pendingGameOpen)
        XCTAssertEqual(navigation.heldTap?.route, tap)
        guard case .route(let internalOpen)? = navigation.heldInternalNavigation else {
            return XCTFail("The internal open stays held.")
        }
        XCTAssertEqual(internalOpen.ogsGameID, 82)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(opens.value, 1)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 81, "The kept tap still wins.")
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
        XCTAssertNil(windowA.pendingGameOpen)

        // B comes back, and its cover's next lowering replays nothing.
        coverB.isRaised = false
        windowB.replayHeldNavigation()
        XCTAssertEqual(opensB.value, 0)
        XCTAssertEqual(windowB.rootView, .settings)
        XCTAssertNil(windowB.pendingGameOpen)
    }

    @MainActor
    func testReplayWithoutAHoldDoesNothing() throws {
        // Without a hold every route runs at once, and a replay finds nothing.
        let unheld = NavigationService()
        let unheldOpens = countGameOpens(of: unheld)
        XCTAssertTrue(unheld.handle(appURL: try link(.home, game: 91)))
        XCTAssertEqual(unheldOpens.value, 1)
        let pending = try XCTUnwrap(unheld.pendingGameOpen)
        XCTAssertEqual(pending.ogsGameID, 91)
        let unheldPublishes = Count(unheld.objectWillChange)
        unheld.replayHeldNavigation()
        XCTAssertEqual(unheldPublishes.value, 0)
        XCTAssertEqual(unheld.pendingGameOpen, pending)
        XCTAssertEqual(unheldOpens.value, 1)

        // Nor does a hold whose cover is down hold anything.
        let navigation = window(store: SuperchatStore(preferences: nil), cover: Cover(isRaised: false))
        let opens = countGameOpens(of: navigation)
        XCTAssertTrue(navigation.handle(appURL: try link(.publicGames, game: 92)))
        XCTAssertEqual(opens.value, 1)
        navigation.goToActiveGame(game: makeGame(93))
        XCTAssertEqual(navigation.homesGame?.ogsID, 93, "Both ran at once.")
        XCTAssertNil(navigation.heldTap)
        XCTAssertNil(navigation.heldInternalNavigation)
        let publishes = Count(navigation.objectWillChange)
        let stackChanges = countStackChanges(of: navigation)
        navigation.replayHeldNavigation()
        XCTAssertEqual(publishes.value, 0)
        XCTAssertEqual(stackChanges.value, 0)
        XCTAssertEqual(opens.value, 1)
    }

    // MARK: The window writes its stacks

    /// Each open writes each stack it changes once, in the turn it runs: its
    /// own tab's, and the others it sends back to their roots. Those are the
    /// same as before step 1.4: every other tab for a link to a game, a found
    /// match, the bar's game and All messages, where Home keeps its game;
    /// every tab for a link with no game; none for an accepted challenge or a
    /// row. With nothing over the window's screens each runs at once, which
    /// is how the Mac runs every open (`holdsInternal`).
    @MainActor
    func testEveryOpenWritesEachStackOnce() throws {
        let shown: [RootView: [StackRoute]] = [
            .home: [.homeGame, .profile(playerID: 7, selectionID: nil)],
            .publicGames: [.publicGame, .profile(playerID: 8, selectionID: nil)],
            .privateMessages: [.profile(playerID: 9, selectionID: nil)],
            .profile: [.profile(playerID: 10, selectionID: nil)],
        ]
        let rootsButHome: [RootView: [StackRoute]] = [.home: [.homeGame], .publicGames: [], .privateMessages: [],
                                                      .profile: []]
        let onlyHome: [RootView: [StackRoute]] = [.home: [.homeGame], .publicGames: shown[.publicGames]!,
                                                  .privateMessages: shown[.privateMessages]!,
                                                  .profile: shown[.profile]!]
        let roots: [RootView: [StackRoute]] = [.home: [], .publicGames: [], .privateMessages: [], .profile: []]
        let opens: [(name: String, open: @MainActor (NavigationService) throws -> Void,
                     paths: [RootView: [StackRoute]], homesGame: Int, tab: RootView)] = [
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.home, game: 43))) }, rootsButHome, 40, .home),
            ("A link to a public game", { XCTAssertTrue($0.handle(appURL: try self.link(.publicGames, game: 48))) },
             [.home: [], .publicGames: [.publicGame], .privateMessages: [], .profile: []], 0, .publicGames),
            ("A link to Home", { XCTAssertTrue($0.handle(appURL: try self.link(.home))) }, roots, 0, .home),
            ("A link to a tab", { XCTAssertTrue($0.handle(appURL: try self.link(.browser))) }, roots, 0, .browser),
            ("A found match", { $0.handle(route: try self.route(.home, game: 44)) }, rootsButHome, 40, .home),
            ("An accepted challenge's game", { $0.requestGameOpen(try self.route(.home, game: 45)) }, onlyHome, 40,
             .home),
            ("A row of the list", { $0.openGame(46, closesNewGame: true) }, onlyHome, 40, .home),
            ("The bar's game", { $0.goToActiveGame(game: self.makeGame(47)) }, rootsButHome, 47, .home),
            ("All messages", { $0.openMessagesInbox() }, rootsButHome, 40, .privateMessages),
        ]
        for (name, open, expected, homesGame, tab) in opens {
            let navigation = NavigationService()
            showHomesGame(40, in: navigation)
            showPublicGamesGame(makeGame(41), in: navigation)
            for (tab, path) in shown {
                for case .profile(let playerID, _) in path { navigation.stack(for: tab).openProfile(playerID: playerID) }
            }
            let writes = RootView.allCases.map { tab in (tab, Count(navigation.stack(for: tab).$path.dropFirst())) }

            try open(navigation)

            for (tab, count) in writes {
                let path = navigation.stack(for: tab).path
                XCTAssertEqual(path, expected[tab] ?? [], "\(name): \(tab)")
                XCTAssertEqual(count.value, path == (shown[tab] ?? []) ? 0 : 1, "\(name) writes \(tab)'s stack once at most")
            }
            XCTAssertEqual(navigation.homesGame?.ogsID ?? 0, homesGame, name)
            XCTAssertEqual(navigation.rootView, tab, name)
            XCTAssertNil(navigation.heldInternalNavigation, "\(name) is not kept to run again")
        }
    }

    /// A later open wins over an earlier one at every stage of the earlier:
    /// held under a superchat's cover, waiting for the window to be cleared,
    /// with its game on its way, and shown. The earlier is a found match's
    /// game, which has to be fetched; its game, coming after all, changes
    /// nothing. The later is each kind of open. None is a tap, which would
    /// win over an internal open held with it.
    @MainActor
    func testALaterOpenWinsAtEveryStage() throws {
        enum Stage: String, CaseIterable {
            case held = "held under the cover", waiting = "waiting for the window to be cleared",
                 onItsWay = "with its game on its way", shown = "shown"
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
            ("All messages", { $0.openMessagesInbox() }, nil, .privateMessages, { $0 == .shown ? 40 : nil }),
        ]
        var stages = Stage.allCases
        #if targetEnvironment(macCatalyst)
        stages.removeAll { $0 == .waiting }   // The Mac runs every open at once.
        #endif
        for stage in stages {
            for later in laters {
                let context = "\(later.name), the earlier \(stage.rawValue)"
                let cover = Cover(isRaised: stage == .held)
                let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
                let covering = Covering()
                if stage == .waiting {
                    navigation.windowPresentations = covering
                    navigation.looksAgain = covering.looksAgain
                }
                let home = navigation.stack(for: .home)

                navigation.handle(route: try route(.home, game: 40))
                let earlier = navigation.pendingGameOpen
                switch stage {
                case .held, .waiting:
                    XCTAssertNotNil(navigation.heldInternalNavigation, "\(context): the earlier waits")
                    XCTAssertEqual(navigation.isClearingTheWindow, stage == .waiting, context)
                    XCTAssertNil(earlier, context)
                case .onItsWay:
                    XCTAssertEqual(earlier?.ogsGameID, 40, "\(context): the earlier's game is fetched")
                case .shown:
                    navigation.finishGameOpen(try XCTUnwrap(earlier, context), with: makeGame(40))
                    XCTAssertEqual(navigation.homesGame?.ogsID, 40, "\(context): the earlier shows")
                }

                try later.open(navigation)
                switch stage {
                case .held:
                    cover.isRaised = false
                    navigation.replayHeldNavigation()
                case .waiting:
                    covering.goes()
                case .onItsWay, .shown:
                    break
                }
                if let fetches = later.fetches {
                    let request = try XCTUnwrap(navigation.pendingGameOpen, context)
                    XCTAssertEqual(request.ogsGameID, fetches, context)
                }
                let path = home.path, page = home.pages[.homeGame]?.game
                if let earlier { navigation.finishGameOpen(earlier, with: makeGame(40)) }
                XCTAssertEqual(home.path, path, "\(context): the earlier's game, coming after all, moves nothing")
                XCTAssertTrue(home.pages[.homeGame]?.game === page, "\(context): and shows nowhere")
                if let fetches = later.fetches, let request = navigation.pendingGameOpen {
                    navigation.finishGameOpen(request, with: makeGame(fetches))
                }

                let homesGame = later.homesGame(stage)
                XCTAssertEqual(navigation.homesGame?.ogsID, homesGame, "\(context): the later open shows")
                XCTAssertEqual(home.path, homesGame == nil ? [] : [.homeGame], context)
                XCTAssertEqual(navigation.rootView, later.tab, context)
                XCTAssertNil(navigation.pendingGameOpen, "\(context): no open is left on its way")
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
    /// Home's route is not on top, the switch changes nothing and ends no
    /// open: neither one on its way to Home nor one that waits for the
    /// window to be cleared.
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
        XCTAssertTrue(navigation.homesGame === next, "Under a profile nothing changes")
        XCTAssertEqual(paths.value, pushes, "Only the profile's push")
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 99, "The open on its way to Home stays")

        #if !targetEnvironment(macCatalyst)
        let (covered, covering) = coveredWindow()
        showHomesGame(40, in: covered)
        covered.stack(for: .home).openProfile(playerID: 7)
        covered.requestGameOpen(try route(.home, game: 98))
        XCTAssertNotNil(covered.heldInternalNavigation, "The open waits for the window to be cleared")
        covered.switchHomesGame(to: makeGame(43))
        covering.goes()
        XCTAssertEqual(covered.pendingGameOpen?.ogsGameID, 98, "The open that waited runs")
        XCTAssertEqual(covered.homesGame?.ogsID, 40)
        #endif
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
            ("A link to Public games", { navigation.handle(route: try self.route(.publicGames)) }, false),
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
