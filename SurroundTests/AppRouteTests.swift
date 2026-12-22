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
        navigation.home.activeGame = currentHomeGame
        navigation.home.activeGameShowsCarousel = false
        navigation.publicGames.activeGame = Game(
            width: 13,
            height: 13,
            blackName: "Public Black",
            whiteName: "Public White",
            gameId: .OGS(40)
        )
        navigation.main.activity = ActivityRequest(source: .homeSearching, style: .sheet)
        navigation.home.showingNewGameView = true
        navigation.home.showingPreferredSettings = true
        navigation.home.showingGameHistory = true
        navigation.home.showingSettings = true

        navigation.handle(
            route: try XCTUnwrap(
                AppRoute(rootView: .home, ogsGameID: 42)
            )
        )

        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertNil(navigation.main.activity, "A link closes the Activity list.")
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertFalse(navigation.home.showingPreferredSettings)
        XCTAssertFalse(navigation.home.showingGameHistory)
        XCTAssertFalse(navigation.home.showingSettings)
        XCTAssertTrue(navigation.home.activeGame === currentHomeGame)
        XCTAssertFalse(navigation.home.activeGameShowsCarousel)
        XCTAssertNil(navigation.publicGames.activeGame)
        XCTAssertEqual(navigation.pendingGameOpen?.rootView, .home)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
        XCTAssertEqual(navigation.pendingGameOpen?.clearsItsTab, true,
                       "The screens over Home's list go if a link's game has to be fetched.")
    }

    @MainActor
    func testHomeRouteWithoutGameClearsCurrentDetail() throws {
        let navigation = NavigationService()
        navigation.home.activeGame = Game(
            width: 19,
            height: 19,
            blackName: "Black",
            whiteName: "White",
            gameId: .OGS(41)
        )
        navigation.home.activeGameShowsCarousel = false

        navigation.handle(
            route: try XCTUnwrap(AppRoute(rootView: .home))
        )

        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertNil(navigation.home.activeGame)
        XCTAssertTrue(navigation.home.activeGameShowsCarousel)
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
        navigation.home.activeGame = currentGame
        navigation.home.activeGameShowsCarousel = false
        navigation.requestGameOpen(
            try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 99))
        )
        XCTAssertNotNil(navigation.pendingGameOpen)

        // The current Home destination must remain presented throughout the
        // replacement; publishing nil would start a competing back navigation.
        var publishedHomeGameIDs = [Int?]()
        let observation = navigation.$home.sink {
            publishedHomeGameIDs.append($0.activeGame?.ogsID)
        }
        defer { observation.cancel() }

        navigation.goToActiveGame(game: liveGame)

        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertTrue(navigation.home.activeGame === liveGame)
        XCTAssertTrue(navigation.home.activeGameShowsCarousel)
        XCTAssertNil(navigation.pendingGameOpen)
        XCTAssertFalse(publishedHomeGameIDs.contains { $0 == nil })
        XCTAssertEqual(publishedHomeGameIDs.last ?? nil, liveGame.ogsID)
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
        XCTAssertTrue(navigation.home.activeGame === picked)
        XCTAssertFalse(navigation.home.activeGameShowsCarousel)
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
        XCTAssertTrue(navigation.home.activeGame === picked)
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
        XCTAssertTrue(navigation.publicGames.activeGame === picked)
    }

    @MainActor
    func testAGamePickedInGameHistoryTakesThePlaceOfAnOpenOnItsWayToHome() throws {
        let navigation = NavigationService()
        let picked = makeGame(41)
        navigation.requestGameOpen(try route(.publicGames, game: 98))
        navigation.showHistoryGame(picked)
        XCTAssertEqual(navigation.pendingGameOpen?.rootView, .publicGames,
                       "A pick in Game history leaves an open on its way to Public games.")

        navigation.requestGameOpen(try route(.home, game: 99))
        navigation.showHistoryGame(picked)

        XCTAssertNil(navigation.pendingGameOpen,
                     "Game history is Home's: the open's game would take its place when it arrived.")
        XCTAssertTrue(navigation.gameHistory.activeGame === picked)
    }

    /// An open's game shows in the open's tab when it comes, unless another
    /// open took the open's place meanwhile.
    @MainActor
    func testAnOpensGameShowsInItsTabWhenItArrives() throws {
        let navigation = NavigationService()
        navigation.home.activeGameShowsCarousel = false
        navigation.requestGameOpen(try route(.home, game: 40))
        let replaced = try XCTUnwrap(navigation.pendingGameOpen)
        navigation.requestGameOpen(try route(.home, game: 41))
        let latest = try XCTUnwrap(navigation.pendingGameOpen)

        navigation.finishGameOpen(replaced, with: makeGame(40))
        XCTAssertNil(navigation.home.activeGame, "An open whose place another took shows nothing")
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 41)

        navigation.finishGameOpen(latest, with: makeGame(41))
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 41)
        XCTAssertTrue(navigation.home.activeGameShowsCarousel, "A game that has not finished shows its carousel")
        XCTAssertNil(navigation.pendingGameOpen)

        navigation.requestGameOpen(try route(.publicGames, game: 42))
        navigation.finishGameOpen(try XCTUnwrap(navigation.pendingGameOpen), with: makeGame(42))
        XCTAssertEqual(navigation.publicGames.activeGame?.ogsID, 42)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 41, "Home keeps its game")
        XCTAssertNil(navigation.pendingGameOpen)

        navigation.requestGameOpen(try route(.home, game: 43))
        let finished = makeGame(43)
        finished.gamePhase = .finished
        navigation.finishGameOpen(try XCTUnwrap(navigation.pendingGameOpen), with: finished)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 43)
        XCTAssertFalse(navigation.home.activeGameShowsCarousel, "A finished game shows none")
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
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 40)
        XCTAssertNil(navigation.pendingGameOpen)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45, "The open held under the cover runs")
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
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 40)
        covering.goes()
        XCTAssertFalse(navigation.isClearingTheWindow)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45, "The open held under the cover runs")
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
            navigation.publicGames.activeGame = Game(
                width: 19,
                height: 19,
                blackName: "Public Black",
                whiteName: "Public White",
                gameId: .OGS(40)
            )
            navigation.requestGameOpen(
                try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 99))
            )
            navigation.main.rootView = section

            navigation.goToActiveGame(game: liveGame)

            XCTAssertEqual(navigation.main.rootView, .home, section.rawValue)
            XCTAssertTrue(navigation.home.activeGame === liveGame, section.rawValue)
            XCTAssertTrue(navigation.home.activeGameShowsCarousel, section.rawValue)
            XCTAssertNil(navigation.publicGames.activeGame, section.rawValue)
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
        navigation.home.showingGameHistory = true
        navigation.gameHistory.activeGame = Game(
            width: 19,
            height: 19,
            blackName: "History Black",
            whiteName: "History White",
            gameId: .OGS(40)
        )
        navigation.home.activeGameShowsCarousel = false
        navigation.openActivity(source: .activityBar, anchor: CGRect(x: 100, y: 60, width: 120, height: 44),
                                horizontalSizeClass: .regular)
        navigation.home.showingNewGameView = true
        navigation.home.showingPreferredSettings = true
        navigation.home.showingSettings = true
        XCTAssertNotNil(navigation.main.activity)

        navigation.goToActiveGame(game: liveGame)

        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertTrue(navigation.home.activeGame === liveGame)
        XCTAssertTrue(navigation.home.activeGameShowsCarousel)
        XCTAssertFalse(navigation.home.showingGameHistory)
        XCTAssertNil(navigation.gameHistory.activeGame)
        XCTAssertNil(navigation.main.activity, "Opening a game closes the Activity list.")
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
        navigation.home.activeGame = correspondence
        let rule = GameControlSwitch(route: .homeGame, allowsActiveGamesCarousel: true)
        let speed = { (game: Game) in game.gameData?.timeControl.speed }
        var shown = correspondence
        XCTAssertEqual(speed(correspondence), .correspondence)

        rule.perform(live, navigation: navigation) { shown = $0 }
        XCTAssertTrue(shown === live, "The switch happens in place.")
        XCTAssertEqual(speed(live)?.isRealtime, true)
        XCTAssertTrue(GameDetailDisplayReset.restoresDisplayDefaults(from: speed(correspondence), to: speed(shown)),
                      "From correspondence to live, Zen ends, and the panels and the compact Chat board return.")

        rule.perform(otherLive, navigation: navigation) { shown = $0 }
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
        navigation.publicGames.activeGame = currentPublicGame

        navigation.handle(
            route: try XCTUnwrap(
                AppRoute(rootView: .publicGames, ogsGameID: 42)
            )
        )

        XCTAssertEqual(navigation.main.rootView, .publicGames)
        XCTAssertTrue(
            navigation.publicGames.activeGame === currentPublicGame
        )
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
        navigation.home.activeGame = currentGame
        navigation.home.showingNewGameView = true
        navigation.home.showingSettings = true
        let resetID = navigation.navigationResetID

        navigation.requestGameOpen(
            try XCTUnwrap(
                AppRoute(rootView: .home, ogsGameID: 42)
            )
        )

        XCTAssertTrue(navigation.home.activeGame === currentGame)
        XCTAssertEqual(navigation.navigationResetID, resetID)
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

    /// Each `handle(route:)` or `goToActiveGame` that runs resets tracked
    /// navigation once; `requestGameOpen` on its own resets nothing.
    private func countResets(of navigation: NavigationService) -> Count {
        Count(navigation.$navigationResetID.dropFirst())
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
        navigation.home.activeGame = homeGame
        navigation.home.showingNewGameView = true
        navigation.home.showingSettings = true
        let activity = ActivityRequest(source: .nowSection, style: .popover,
                                       anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
        navigation.main.activity = activity
        navigation.main.accountSheet = .profile
        let resetID = navigation.navigationResetID
        cover.isRaised = true
        let publishes = Count(navigation.objectWillChange)

        XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 42)), "A held link is still handled.")
        XCTAssertTrue(navigation.handle(appURL: try link(.settings)))
        XCTAssertFalse(navigation.handle(appURL: URL(string: "surround://home/0")!))
        navigation.handle(route: try route(.home, game: 43))
        navigation.requestGameOpen(try route(.home, game: 44), closesNewGame: true)
        navigation.openMessagesInbox()
        navigation.goToActiveGame(game: makeGame(45))

        XCTAssertEqual(navigation.main.rootView, .publicGames)
        XCTAssertEqual(navigation.pendingGameOpen, pending)
        XCTAssertTrue(navigation.home.activeGame === homeGame)
        XCTAssertTrue(navigation.home.showingNewGameView)
        XCTAssertTrue(navigation.home.showingSettings)
        XCTAssertEqual(navigation.main.activity, activity, "The Activity list stays as it was.")
        XCTAssertEqual(navigation.main.accountSheet, .profile)
        XCTAssertEqual(navigation.navigationResetID, resetID)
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
             { $0.home.activeGame?.ogsID == 47 }),
            ("All messages", { $0.openMessagesInbox() },
             { $0.main.rootView == .privateMessages }),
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
            navigation.main.rootView = .publicGames
            navigation.publicGames.activeGame = makeGame(41)
            let resets = countResets(of: navigation)
            let publishes = Count(navigation.objectWillChange)

            try open(navigation)

            XCTAssertEqual(covering.dismissals, [true], "\(name) clears the window")
            XCTAssertTrue(covering.isLookedAt())
            XCTAssertFalse(hasRun(navigation), "\(name) waits for that")
            XCTAssertEqual(navigation.main.rootView, .publicGames, name)
            XCTAssertEqual(navigation.publicGames.activeGame?.ogsID, 41, name)
            XCTAssertEqual(resets.value, 0, name)
            XCTAssertEqual(publishes.value, 0, "\(name): waiting publishes nothing, so nothing redraws")

            covering.goes()

            XCTAssertTrue(hasRun(navigation), "\(name) runs once nothing is left")
            XCTAssertNotEqual(navigation.main.rootView, .publicGames, name)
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
            navigation.main.rootView = .publicGames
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
            let resets = countResets(of: navigation)

            try open(navigation)
            XCTAssertEqual(covering.dismissals, [true], name)
            let opened = navigation.pendingGameOpen?.ogsGameID ?? navigation.home.activeGame?.ogsID
            XCTAssertEqual(opened, game, "\(name) runs at once")
            let ran = resets.value

            covering.goes()
            XCTAssertEqual(resets.value, ran, "\(name): nothing is left to run")
            XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID ?? navigation.home.activeGame?.ogsID, game, name)
        }

        // It takes the place of one that waits.
        let (navigation, covering) = coveredWindow()
        showHomesGame(41, in: navigation)
        navigation.openMessagesInbox()
        navigation.goToActiveGame(game: makeGame(47))
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 47)
        covering.goes()
        XCTAssertEqual(navigation.main.rootView, .home, "All messages never runs")
    }

    /// Home's game changes in place only while it is the screen on top of
    /// Home's stack, and Home the tab on screen. With a profile pushed over
    /// it the same open pops the profile, so it waits. The window reads its
    /// own Home stack, with or without Home's views, which these tests never
    /// build: Home's views used to tell it, and before they did it took
    /// Home's game to be on top.
    @MainActor
    func testAHomeGameThatIsNotOnTopDoesNotChangeInPlace() throws {
        try skipOnTheMac()
        let (navigation, covering) = coveredWindow()
        showHomesGame(41, in: navigation)
        navigation.stack(for: .home).openProfile(playerID: 7)
        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 41, "A profile covers Home's game")
        covering.goes()
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45)

        let (unshown, underway) = coveredWindow()
        unshown.home.activeGame = makeGame(41)
        unshown.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(unshown.home.activeGame?.ogsID, 41, "Home's stack does not show its game yet")
        underway.goes()
        XCTAssertEqual(unshown.home.activeGame?.ogsID, 45)

        let (elsewhere, overIt) = coveredWindow()
        elsewhere.main.rootView = .publicGames
        elsewhere.home.activeGame = makeGame(41)
        elsewhere.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(elsewhere.home.activeGame?.ogsID, 41, "Home is not on screen")
        overIt.goes()
        XCTAssertEqual(elsewhere.home.activeGame?.ogsID, 45)
    }

    /// Should something never leave the window, the open runs all the same,
    /// once, after the longest clearing, and the next one asks again.
    @MainActor
    func testAnOpenRunsAnywayWhenSomethingWouldNotGo() throws {
        try skipOnTheMac()
        for (name, open, hasRun) in everyOpen {
            let (navigation, covering) = coveredWindow()
            navigation.main.rootView = .publicGames
            try open(navigation)
            for _ in 1..<NavigationService.longestClearing { XCTAssertTrue(covering.isLookedAt()) }
            XCTAssertFalse(hasRun(navigation), "\(name) waits until the last look")
            covering.isLookedAt()
            XCTAssertTrue(hasRun(navigation), name)
            XCTAssertFalse(covering.isLookedAt(), "\(name): the looking ends")
            XCTAssertEqual(covering.dismissals, [true], "\(name) does not ask a second time")

            covering.isMoving = false
            navigation.main.rootView = .publicGames
            navigation.openMessagesInbox()
            XCTAssertEqual(covering.dismissals, [true, true], "\(name): the next open does")
            XCTAssertEqual(navigation.main.rootView, .publicGames, name)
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
        XCTAssertEqual(navigation.main.rootView, .privateMessages)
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
        XCTAssertNotEqual(navigation.main.rootView, .privateMessages, "Another sheet may still come")
        XCTAssertEqual(covering.dismissals, [true], "Nothing is there to close")

        covering.comesUp()
        XCTAssertTrue(covering.isLookedAt())
        XCTAssertEqual(covering.dismissals, [true, true], "The second closes like the first")
        covering.goes(looks: NavigationService.emptyLooksInARow - 1)
        XCTAssertNotEqual(navigation.main.rootView, .privateMessages, "The looks count from the start again")
        XCTAssertTrue(covering.isLookedAt())
        XCTAssertEqual(navigation.main.rootView, .privateMessages)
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
        XCTAssertNil(navigation.home.activeGame, "The open waits for the window")

        cover.isRaised = true
        covering.goes()
        XCTAssertNil(navigation.home.activeGame, "Covered again as the window is clear")
        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45)
    }

    /// A window whose views went away drops the open that waited, and looks
    /// no more.
    @MainActor
    func testAWindowWhoseViewsWentRunsNothing() throws {
        try skipOnTheMac()
        let (navigation, covering) = coveredWindow()
        navigation.goToActiveGame(game: makeGame(45))
        navigation.dropHeldNavigation()
        XCTAssertTrue(covering.isLookedAt())
        XCTAssertFalse(covering.isLookedAt())
        covering.goes()
        XCTAssertNil(navigation.home.activeGame)

        navigation.goToActiveGame(game: makeGame(46))
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 46, "Its next open runs")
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
            ("A pick on Home", .home, { nav, _, game in nav.showHomeGame(game) }, { nav, _ in nav.home.activeGame }),
            ("A pick in Public games", .publicGames,
             { nav, _, game in nav.showPublicGame(game) }, { nav, _ in nav.publicGames.activeGame }),
            ("A pick in Game history", .home,
             { nav, _, game in nav.showHistoryGame(game) }, { nav, _ in nav.gameHistory.activeGame }),
            ("A pick on a profile on Home", .home,
             { nav, stack, game in stack.openGame(game, using: nav) }, { _, stack in self.topGame(of: stack) }),
            ("A pick on a profile in Public games", .publicGames,
             { nav, stack, game in stack.openGame(game, using: nav) }, { _, stack in self.topGame(of: stack) }),
        ]
        for (pickName, rootView, pick, shown) in picks {
            for (name, open, hasRun) in everyOpen {
                let (navigation, covering) = coveredWindow()
                navigation.main.rootView = rootView
                let stack = stackWithAProfile(on: rootView)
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
                XCTAssertEqual(navigation.main.rootView, rootView, "\(pickName) after \(name)")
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
        navigation.main.rootView = .publicGames
        navigation.goToActiveGame(game: makeGame(45))
        // UIKit has taken the sheet away, so a clearing that the pick ended
        // would leave nothing for the next open to wait for.
        covering.goes(looks: NavigationService.emptyLooksInARow - 1)
        navigation.showPublicGame(makeGame(41))
        navigation.openGame(46, closesNewGame: true)
        XCTAssertNil(navigation.pendingGameOpen, "It waits for the clearing under way")
        XCTAssertEqual(covering.dismissals, [true], "UIKit is asked once")

        covering.goes()
        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 46)
        XCTAssertNil(navigation.home.activeGame, "Only the latest open runs")
        XCTAssertEqual(navigation.publicGames.activeGame?.ogsID, 41, "Public games keeps the pick")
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
             { $0.home.activeGame == nil }),
            ("A link to a public game", { XCTAssertTrue($0.handle(appURL: try self.link(.publicGames, game: 43))) },
             { $0.pendingGameOpen?.ogsGameID == 43 }),
            ("All messages", { $0.openMessagesInbox() }, { $0.main.rootView == .privateMessages }),
        ]
        for (name, open, hasRun) in opens {
            let (navigation, covering) = coveredWindow()
            showHomesGame(40, in: navigation)
            try open(navigation)
            covering.goes(looks: NavigationService.emptyLooksInARow - 1)
            XCTAssertFalse(hasRun(navigation), "\(name) waits")
            let picked = makeGame(41)

            GameControlSwitch.inPlace.perform(picked, navigation: navigation) { navigation.home.activeGame = $0 }
            covering.goes()

            XCTAssertFalse(hasRun(navigation), "The switch ends \(name), which never runs")
            XCTAssertTrue(navigation.home.activeGame === picked, "The switch stays after \(name)")
            XCTAssertEqual(navigation.main.rootView, .home, name)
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
        stackWithAProfile(on: nil).openGame(makeGame(41), using: navigation)
        covering.goes()
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45, "The open runs")
    }

    /// A game picked on a profile on a tab's own stack takes the place of an
    /// open on its way to that tab, as a pick in the tab's list does, and
    /// leaves one on its way to another. One picked in a sheet ends nothing.
    @MainActor
    func testAPickOnAProfileTakesThePlaceOfAnOpenOnItsWayToItsTab() throws {
        let navigation = NavigationService()
        navigation.requestGameOpen(try route(.home, game: 99))
        stackWithAProfile(on: nil).openGame(makeGame(41), using: navigation)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 99, "A pick in a sheet ends nothing")
        stackWithAProfile(on: .publicGames).openGame(makeGame(41), using: navigation)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 99, "A pick on another tab leaves it")

        let home = stackWithAProfile(on: .home)
        home.openGame(makeGame(41), using: navigation)
        XCTAssertNil(navigation.pendingGameOpen, "Its game would replace the pick when it arrived")
        XCTAssertEqual(topGame(of: home)?.ogsID, 41)

        navigation.requestGameOpen(try route(.home, game: 98))
        let biography = stackWithAProfile(on: .home)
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
        XCTAssertNil(navigation.home.activeGame, "The open that waited never runs")
        XCTAssertFalse(navigation.isClearingTheWindow)
    }

    /// A tab's own stack, or with nil a sheet's, with a profile pushed on it.
    @MainActor
    private func stackWithAProfile(on rootView: RootView?) -> StackRouter {
        let stack = StackRouter(tab: rootView)
        stack.openProfile(playerID: 7)
        return stack
    }

    /// Home shows `id`'s game on top of its stack, where Home's views put it
    /// (`StackDestinationBinding`), which these tests never build.
    @MainActor
    private func showHomesGame(_ id: Int, in navigation: NavigationService) {
        navigation.home.activeGame = makeGame(id)
        navigation.stack(for: .home).present(.homeGame)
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

    /// A new account loads again each game page whose game has not come,
    /// in every stack whose pages the window loaded, a sheet's too; a page
    /// that shows its game keeps it. Messages' and Profile's stacks are
    /// emptied as before, and their pages' loads end.
    @MainActor
    func testANewAccountLoadsAgainEachPageWhoseGameHasNotCome() {
        let navigation = NavigationService(), ogs = OGSService.previewInstance()
        ogs.user = OGSUser(username: "First", id: 101)
        navigation.attach(ogs)
        let loads = ControlledGameLoads()
        navigation.gameLoader = loads.loader
        let home = navigation.stack(for: .home), sheet = StackRouter()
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

    /// No view writes the window's record of where it is, which only the
    /// window (NavigationService.swift) and its stacks (StackRouter.swift)
    /// keep: no other file of the app's takes a tab's stack from the window,
    /// writes a stack's path, names the window's reset, replaces its main
    /// parameters, chooses the tab, or names the window's game slots or Game
    /// history's flag. The slots and the flag go in step 1.4, and the tab is
    /// chosen through the window from step 1.5 (`NavigationTwinTests` says
    /// what the steps are). Until then only those may fail; the rest holds
    /// already. Detours the compiler allows and no pattern finds, such as a
    /// key path to the window's main parameters or a bare reference to
    /// `stack(for:)`, are left to review: none exists, and each would be
    /// deliberate.
    @MainActor
    func testNoViewWritesTheNavigationRecord() throws {
        typealias Name = (pattern: String, what: String, finds: [String], passes: [String])
        let held: [Name] = [
            (#"\bstack\s*\(\s*for\s*:"#, "takes a tab's stack from the window",
             ["nav.stack(for: .home)", "window.stack(\n    for: .home)"], ["nav.stacks(forAll: true)"]),
            (#"\b(navigation|router|stack|stackRouter|tabStack)\.path\s*(=[^=]|\.(append|insert|remove\w*)\()"#,
             "writes a stack's path",
             ["navigation.path = []", "router.path.append(.waitingGames)", "stack.path.removeLast()"],
             ["navigation.path == []", "router.path.last"]),
            (#"\bnavigationResetID\b"#, "names the window's reset", ["nav.navigationResetID"], []),
            (#"(?<!let )(?<!var )\bmain\s*=[^=]"#, "replaces the window's main parameters",
             ["nav.main = MainViewParameters()"], ["guard let main = boards.first", "nav.main == saved"]),
        ]
        let untilStep15: [Name] = [
            (#"\bmain\.rootView\s*=[^=]"#, "chooses the tab",
             ["nav.main.rootView = .home"], ["nav.main.rootView == .home"]),
            (#"\b(home|publicGames|gameHistory)\.activeGame|\$(home|publicGames|gameHistory)\b[^\n]*\bactiveGame"#,
             "names one of the window's game slots",
             ["nav.home.activeGame = nil", "nav.home.activeGameShowsCarousel = true",
              "navigation.$home.map { $0.activeGame?.ogsID }"],
             ["ogs.$publicGames.sink { _ in }"]),
            (#"\bshowingGameHistory\b"#, "names Game history's flag", ["nav.home.showingGameHistory = true"], []),
        ]
        // Each pattern compiles and tells what it forbids from what it doesn't,
        // so a pattern that can never match cannot pass for one that holds.
        for name in held + untilStep15 {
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
        func scan(_ names: [Name]) {
            for source in sources {
                for name in names where source.text.range(of: name.pattern, options: .regularExpression) != nil {
                    XCTFail("\(source.name) \(name.what). Only the window and its stacks may.")
                }
            }
        }
        scan(held)
        // As a step takes the last of one of these away, it moves up.
        let options = XCTExpectedFailure.Options()
        options.isStrict = true
        XCTExpectFailure("""
            Until step 1.5 of the navigation rewrite: views choose the tab, and name the window's game slots and \
            Game history's flag, which steps 1.4 and 1.5 take away.
            """, options: options)
        scan(untilStep15)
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
        windowA.main.rootView = .about
        let resetsA = countResets(of: windowA), resetsB = countResets(of: windowB)

        XCTAssertTrue(windowA.handle(appURL: try link(.home, game: 51)))
        XCTAssertTrue(windowB.handle(appURL: try link(.publicGames, game: 52)))
        XCTAssertEqual(resetsA.value + resetsB.value, 0)

        // Done lowers the cover in every window of the account.
        coverA.isRaised = false
        coverB.isRaised = false
        windowA.replayHeldNavigation()
        windowB.replayHeldNavigation()

        XCTAssertEqual(resetsA.value, 0, "Another window's later tap replaced this one.")
        XCTAssertEqual(windowA.main.rootView, .about)
        XCTAssertNil(windowA.pendingGameOpen)
        XCTAssertEqual(resetsB.value, 1)
        XCTAssertEqual(windowB.main.rootView, .publicGames)
        XCTAssertEqual(windowB.pendingGameOpen?.ogsGameID, 52)

        windowA.replayHeldNavigation()
        windowB.replayHeldNavigation()
        XCTAssertEqual(resetsA.value, 0, "A dropped tap never comes back.")
        XCTAssertEqual(resetsB.value, 1, "A replayed tap runs once.")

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
        XCTAssertEqual(resetsA.value, 0, "The latest tap's replay leaves the earlier one dropped.")
        XCTAssertEqual(windowA.main.rootView, .about)
        XCTAssertNil(windowA.pendingGameOpen)
        XCTAssertEqual(resetsB.value, 2)
        XCTAssertEqual(windowB.pendingGameOpen?.ogsGameID, 54)
    }

    @MainActor
    func testATapBeatsALaterInternalOpen() throws {
        let cover = Cover()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let resets = countResets(of: navigation)
        XCTAssertTrue(navigation.handle(appURL: try link(.publicGames, game: 61)))
        // Home's automatch start, after the tap.
        navigation.handle(route: try route(.home, game: 62))

        cover.isRaised = false
        navigation.replayHeldNavigation()

        XCTAssertEqual(resets.value, 1, "Only the tap ran.")
        XCTAssertEqual(navigation.main.rootView, .publicGames)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 61)
        navigation.replayHeldNavigation()
        XCTAssertEqual(resets.value, 1, "The internal open was dropped, not kept for later.")

        // A tap that another window's later tap replaced gives way to its
        // own window's internal open.
        let store = SuperchatStore(preferences: nil)
        let coverA = Cover(), coverB = Cover()
        let windowA = window(store: store, cover: coverA)
        let windowB = window(store: store, cover: coverB)
        windowA.main.rootView = .about
        XCTAssertTrue(windowA.handle(appURL: try link(.publicGames, game: 63)))
        windowA.handle(route: try route(.home, game: 64))
        XCTAssertTrue(windowB.handle(appURL: try link(.publicGames, game: 65)))
        coverA.isRaised = false
        coverB.isRaised = false
        windowA.replayHeldNavigation()
        XCTAssertEqual(windowA.main.rootView, .home)
        XCTAssertEqual(windowA.pendingGameOpen?.ogsGameID, 64)
    }

    @MainActor
    func testInternalOpensReplayWithoutATap() throws {
        let cover = Cover()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let resets = countResets(of: navigation)
        navigation.main.rootView = .publicGames
        navigation.home.showingNewGameView = true
        let activity = ActivityRequest(source: .nowSection, style: .popover,
                                       anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
        navigation.main.activity = activity

        // An open challenge's accept, still in flight when the cover rose.
        navigation.requestGameOpen(try route(.home, game: 71), closesNewGame: true)
        XCTAssertTrue(navigation.home.showingNewGameView, "New game stays open under the cover.")
        XCTAssertEqual(navigation.main.activity, activity, "So does the Activity list.")
        XCTAssertEqual(navigation.main.rootView, .publicGames)
        XCTAssertNil(navigation.pendingGameOpen)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertNil(navigation.main.activity, "The list closes with the open it waited for.")
        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 71)
        XCTAssertEqual(resets.value, 0, "As when unheld, the accept resets nothing else.")

        // The bar's live game, after another internal open: only the
        // window's latest one runs.
        let game = makeGame(72)
        navigation.main.rootView = .settings
        cover.isRaised = true
        navigation.handle(route: try route(.publicGames, game: 73))
        navigation.goToActiveGame(game: game)
        XCTAssertNil(navigation.home.activeGame)
        XCTAssertEqual(navigation.main.rootView, .settings)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertTrue(navigation.home.activeGame === game)
        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertNil(navigation.pendingGameOpen)
        XCTAssertEqual(resets.value, 1, "Only the window's latest internal open ran.")
    }

    @MainActor
    func testAllMessagesShowsTheInboxOnTopAndHomeKeepsItsGame() throws {
        let cover = Cover(isRaised: false)
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let homeGame = makeGame(46)
        navigation.home.activeGame = homeGame
        navigation.publicGames.activeGame = makeGame(47)
        navigation.home.showingNewGameView = true
        navigation.main.rootView = .publicGames
        navigation.main.activity = ActivityRequest(source: .activityBar, style: .popover,
                                                   anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
        let resets = countResets(of: navigation)

        navigation.openMessagesInbox()

        XCTAssertEqual(navigation.main.rootView, .privateMessages)
        XCTAssertNil(navigation.main.activity, "The list closes.")
        XCTAssertFalse(navigation.home.showingNewGameView, "So does New game.")
        XCTAssertEqual(resets.value, 1, "Every stack pops, Messages' own too, so the inbox is on top.")
        XCTAssertEqual(navigation.preservingActiveGameOnReset, .home)
        XCTAssertTrue(navigation.home.activeGame === homeGame, "Home keeps its game, as when a game opens there.")
        XCTAssertNil(navigation.publicGames.activeGame)

        // Under the cover it waits, then replays the same way.
        navigation.main.rootView = .settings
        cover.isRaised = true
        let publishes = Count(navigation.objectWillChange)
        navigation.openMessagesInbox()
        XCTAssertEqual(navigation.main.rootView, .settings)
        XCTAssertEqual(publishes.value, 0, "Holding publishes nothing.")
        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(navigation.main.rootView, .privateMessages)
        XCTAssertEqual(resets.value, 2)
        XCTAssertTrue(navigation.home.activeGame === homeGame)
    }

    @MainActor
    func testAReplayWhileCoveredAgainKeepsTheHolds() throws {
        let cover = Cover()
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        let resets = countResets(of: navigation)
        let tap = try route(.publicGames, game: 81)
        XCTAssertTrue(navigation.handle(appURL: try XCTUnwrap(tap.url())))
        navigation.handle(route: try route(.home, game: 82))

        // The cover rose again before the lowering's next main turn.
        navigation.replayHeldNavigation()
        XCTAssertEqual(resets.value, 0)
        XCTAssertNil(navigation.pendingGameOpen)
        XCTAssertEqual(navigation.heldTap?.route, tap)
        guard case .route(let internalOpen)? = navigation.heldInternalNavigation else {
            return XCTFail("The internal open stays held.")
        }
        XCTAssertEqual(internalOpen.ogsGameID, 82)

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertEqual(resets.value, 1)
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
        windowA.main.rootView = .about
        windowB.main.rootView = .settings
        let resetsA = countResets(of: windowA), resetsB = countResets(of: windowB)
        XCTAssertTrue(windowA.handle(appURL: try link(.home, game: 101)))
        // Window B holds the app's latest tap and an automatch-style open.
        XCTAssertTrue(windowB.handle(appURL: try link(.publicGames, game: 102)))
        windowB.handle(route: try route(.home, game: 103))

        // B's views go while it is covered: the window closed, or the system
        // disconnected its scene.
        let publishes = Count(windowB.objectWillChange)
        windowB.dropHeldNavigation()
        XCTAssertNil(windowB.heldTap)
        XCTAssertNil(windowB.heldInternalNavigation)
        XCTAssertEqual(publishes.value, 0)

        // Done in A. B held the app's latest tap, so nothing replays it, and
        // A's earlier tap stays dropped.
        coverA.isRaised = false
        windowA.replayHeldNavigation()
        XCTAssertEqual(resetsA.value, 0)
        XCTAssertEqual(windowA.main.rootView, .about)
        XCTAssertNil(windowA.pendingGameOpen)

        // B comes back, and its cover's next lowering replays nothing.
        coverB.isRaised = false
        windowB.replayHeldNavigation()
        XCTAssertEqual(resetsB.value, 0)
        XCTAssertEqual(windowB.main.rootView, .settings)
        XCTAssertNil(windowB.pendingGameOpen)
    }

    @MainActor
    func testReplayWithoutAHoldDoesNothing() throws {
        // Without a hold every route runs at once, and a replay finds nothing.
        let unheld = NavigationService()
        let unheldResets = countResets(of: unheld)
        XCTAssertTrue(unheld.handle(appURL: try link(.home, game: 91)))
        XCTAssertEqual(unheldResets.value, 1)
        let pending = try XCTUnwrap(unheld.pendingGameOpen)
        XCTAssertEqual(pending.ogsGameID, 91)
        let unheldPublishes = Count(unheld.objectWillChange)
        unheld.replayHeldNavigation()
        XCTAssertEqual(unheldPublishes.value, 0)
        XCTAssertEqual(unheld.pendingGameOpen, pending)
        XCTAssertEqual(unheldResets.value, 1)

        // Nor does a hold whose cover is down hold anything.
        let navigation = window(store: SuperchatStore(preferences: nil), cover: Cover(isRaised: false))
        let resets = countResets(of: navigation)
        XCTAssertTrue(navigation.handle(appURL: try link(.publicGames, game: 92)))
        navigation.goToActiveGame(game: makeGame(93))
        XCTAssertEqual(resets.value, 2)
        XCTAssertNil(navigation.heldTap)
        XCTAssertNil(navigation.heldInternalNavigation)
        let publishes = Count(navigation.objectWillChange)
        navigation.replayHeldNavigation()
        XCTAssertEqual(publishes.value, 0)
        XCTAssertEqual(resets.value, 2)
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
