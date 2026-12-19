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
        nav.main.rootView = .publicGames
        let game = Game(width: 9, height: 9, blackName: "Black", whiteName: "White", gameId: .OGS(42))
        nav.publicGames.activeGame = game
        let reset = nav.navigationResetID
        nav.handle(appURL: try XCTUnwrap(AppRoute(rootView: .about)?.url()))
        XCTAssertFalse(nav.requestsMacSettings)
        XCTAssertTrue(nav.handle(appURL: try XCTUnwrap(AppRoute(rootView: .settings)?.url())))
        XCTAssertTrue(nav.requestsMacSettings)
        XCTAssertEqual(nav.main.rootView, .publicGames)
        XCTAssertTrue(nav.publicGames.activeGame === game)
        XCTAssertEqual(nav.navigationResetID, reset)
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

    /// Every game Activity opens closes the iPad's account sheet, as a game
    /// in the Profile sheet can open its control's popover there. A live
    /// Accept, the correspondence row, Open game and a game opened from a
    /// profile the list pushed all open through `openGame`. Under the
    /// moderator cover the sheet waits with the open.
    @MainActor
    func testEveryGameActivityOpensClosesTheAccountSheet() throws {
        let navigation = NavigationService()
        navigation.main.rootView = .publicGames
        navigation.main.accountSheet = .profile
        navigation.home.showingNewGameView = true
        navigation.openGame(42, closesNewGame: true)
        XCTAssertNil(navigation.main.accountSheet, "The account sheet closes.")
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)

        navigation.main.accountSheet = .settings
        navigation.home.showingNewGameView = true
        navigation.openGame(43, closesNewGame: false)
        XCTAssertNil(navigation.main.accountSheet, "Whichever account sheet is up.")
        XCTAssertTrue(navigation.home.showingNewGameView, "New game stays unless asked.")
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 43)

        let cover = Cover()
        let covered = window(store: SuperchatStore(preferences: nil), cover: cover)
        covered.main.accountSheet = .profile
        covered.openGame(44, closesNewGame: false)
        XCTAssertEqual(covered.main.accountSheet, .profile, "Under the cover the sheet waits with the open.")
        XCTAssertNil(covered.pendingGameOpen)
        cover.isRaised = false
        covered.replayHeldNavigation()
        XCTAssertNil(covered.main.accountSheet, "The replayed open closes it.")
        XCTAssertEqual(covered.pendingGameOpen?.ogsGameID, 44)

        let plain = NavigationService()
        plain.main.accountSheet = .profile
        plain.requestGameOpen(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 45)))
        XCTAssertEqual(plain.main.accountSheet, .profile, "Other internal opens keep the navigation they own.")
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

    @MainActor
    func testInternalGameRequestDoesNotDismissCallerOwnedNavigation() throws {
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

        navigation.requestGameOpen(
            try XCTUnwrap(
                AppRoute(rootView: .home, ogsGameID: 42)
            )
        )

        XCTAssertTrue(navigation.home.activeGame === currentGame)
        XCTAssertTrue(navigation.home.showingNewGameView)
        XCTAssertTrue(navigation.home.showingSettings)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
    }

    @MainActor
    func testAGameOpenClosesTheActivityListOverIt() throws {
        let navigation = NavigationService()
        navigation.openActivity(source: .nowSection, anchor: CGRect(x: 10, y: 20, width: 44, height: 44),
                                horizontalSizeClass: .regular)
        navigation.home.showingNewGameView = true
        XCTAssertNotNil(navigation.main.activity)

        // A challenge accepted on Home finished while the list was open.
        navigation.requestGameOpen(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 42)))

        XCTAssertNil(navigation.main.activity, "The game opens in the window, so the list over it closes.")
        XCTAssertTrue(navigation.home.showingNewGameView, "New game closes only when the open asks.")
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

    // MARK: An open waits for what it closes

    /// An open asked for while the Activity list is on screen closes it and
    /// runs once it has gone, on Home as on another tab. A game pushed as a
    /// sheet or a popover closed could get a second set of bar items from
    /// SwiftUI, in no bar, whose copy of the game's control asked for its
    /// popover too.
    @MainActor
    func testAnOpenWaitsUntilTheActivityListHasGone() throws {
        try skipOnTheMac()
        for (root, style) in [(RootView.publicGames, ActivityPresentationStyle.popover), (.home, .sheet)] {
            let navigation = waitingWindow()
            navigation.main.rootView = root
            navigation.main.activity = ActivityRequest(source: .gameControl, style: style,
                                                       anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
            let list = UUID()
            navigation.presentationAppeared(.activityList, id: list)

            navigation.openGame(42, closesNewGame: true)

            XCTAssertNil(navigation.main.activity, "\(root): the open closes the list")
            XCTAssertEqual(navigation.main.rootView, root, "\(root): and waits for it to go")
            XCTAssertNil(navigation.pendingGameOpen, "\(root)")

            navigation.presentationDisappeared(list)

            XCTAssertEqual(navigation.main.rootView, .home, "\(root)")
            XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42, "\(root)")
            XCTAssertNil(navigation.heldInternalNavigation, "\(root)")
        }
    }

    @MainActor
    func testEveryKindOfOpenWaitsForTheListAndTheLatestRuns() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.main.rootView = .publicGames
        let resets = countResets(of: navigation)
        let list = UUID()
        navigation.presentationAppeared(.activityList, id: list)

        navigation.handle(route: try route(.settings))
        navigation.openMessagesInbox()
        XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 43)))
        navigation.goToActiveGame(game: makeGame(45))

        XCTAssertEqual(navigation.main.rootView, .publicGames)
        XCTAssertNil(navigation.home.activeGame)
        XCTAssertEqual(resets.value, 0, "Nothing is reset while the list is on screen")

        navigation.presentationDisappeared(list)

        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45, "The latest open runs")
        XCTAssertEqual(resets.value, 1)
    }

    /// An open that closes New game, as a found match and a row of the list
    /// in New game's stack do, closes it first too. Here it closes the list
    /// and New game, and waits for both.
    @MainActor
    func testAnOpenWaitsForEverythingItCloses() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.home.showingNewGameView = true
        let newGame = UUID(), list = UUID()
        navigation.presentationAppeared(.newGame, id: newGame)
        navigation.presentationAppeared(.activityList, id: list)

        navigation.openGame(42, closesNewGame: true)
        XCTAssertFalse(navigation.home.showingNewGameView, "The open closes New game")
        XCTAssertNil(navigation.pendingGameOpen)

        navigation.presentationDisappeared(list)
        XCTAssertNil(navigation.pendingGameOpen, "New game is still on screen")

        navigation.presentationDisappeared(newGame)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
    }

    /// A game open that keeps New game, as accepting a direct challenge
    /// there does, runs at once under it. One that closes everything, as a
    /// notification's does, waits for New game, the account sheet and Home's
    /// Settings alike.
    @MainActor
    func testAnOpenWaitsOnlyForWhatItCloses() throws {
        try skipOnTheMac()
        let kept = waitingWindow()
        kept.home.showingNewGameView = true
        kept.presentationAppeared(.newGame, id: UUID())
        kept.requestGameOpen(try route(.home, game: 42))
        XCTAssertEqual(kept.pendingGameOpen?.ogsGameID, 42, "New game stays, and the game opens under it")
        XCTAssertTrue(kept.home.showingNewGameView)

        for presentation in NavigationService.Presentation.allCases {
            let navigation = waitingWindow()
            navigation.home.showingNewGameView = presentation == .newGame
            navigation.main.accountSheet = presentation == .accountSheet ? .settings : nil
            navigation.home.showingSettings = presentation == .settings
            navigation.home.showingPreferredSettings = presentation == .settings
            let id = UUID()
            navigation.presentationAppeared(presentation, id: id)

            navigation.goToActiveGame(game: makeGame(45))
            XCTAssertNil(navigation.home.activeGame, "\(presentation) is on screen")
            XCTAssertFalse(navigation.home.showingNewGameView, "\(presentation)")
            XCTAssertNil(navigation.main.accountSheet, "\(presentation)")
            XCTAssertFalse(navigation.home.showingSettings, "\(presentation)")
            XCTAssertFalse(navigation.home.showingPreferredSettings, "\(presentation)")

            navigation.presentationDisappeared(id)
            XCTAssertEqual(navigation.home.activeGame?.ogsID, 45, "\(presentation) has gone")
        }
    }

    /// An open that only changes the game Home's route already shows pushes
    /// no screen, so it runs at once: a row of that game's control's popover
    /// changes the game as the popover closes. From another tab, and for
    /// Messages, it waits.
    @MainActor
    func testAnOpenThatChangesHomesGameInPlaceRunsAtOnce() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.home.activeGame = makeGame(41)
        navigation.main.activity = ActivityRequest(source: .gameControl, style: .popover,
                                                   anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
        let popover = UUID()
        navigation.presentationAppeared(.activityList, id: popover)

        navigation.openGame(42, closesNewGame: true)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
        XCTAssertNil(navigation.main.activity, "The open closes the list as it runs")

        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45)

        XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 43)))
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 43)

        navigation.openMessagesInbox()
        XCTAssertEqual(navigation.main.rootView, .home, "Messages is another screen")
        navigation.presentationDisappeared(popover)
        XCTAssertEqual(navigation.main.rootView, .privateMessages)

        let elsewhere = waitingWindow()
        elsewhere.main.rootView = .publicGames
        elsewhere.home.activeGame = makeGame(41)
        elsewhere.presentationAppeared(.activityList, id: popover)
        elsewhere.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(elsewhere.home.activeGame?.ogsID, 41, "Home is not on screen: its game comes on with the open")
        elsewhere.presentationDisappeared(popover)
        XCTAssertEqual(elsewhere.home.activeGame?.ogsID, 45)
    }

    /// Home's game changes in place only while it is the screen on top of
    /// Home's stack. With a profile pushed over it, the same open pops the
    /// profile and whatever the profile presents, so it closes that first
    /// and waits: Activity's list opened from the profile, or the
    /// biography's page in Safari under a notification's game.
    @MainActor
    func testAHomeGameUnderAnotherScreenDoesNotChangeInPlace() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.home.activeGame = makeGame(41)
        var gameIsOnTop = false
        navigation.homesGameIsOnTop = { gameIsOnTop }
        navigation.main.activity = ActivityRequest(source: .activityBar, style: .sheet,
                                                   anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
        let list = UUID()
        navigation.presentationAppeared(.activityList, id: list)

        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertNil(navigation.main.activity, "The row's open closes the list")
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 41, "and pops the profile once the list has gone")
        navigation.presentationDisappeared(list)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45)

        let resets = countResets(of: navigation)
        let safari = UUID()
        var closed = 0
        navigation.presentationAppeared(.ofAScreen, id: safari) { closed += 1 }
        XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 43)))
        XCTAssertEqual(closed, 1, "A notification's game closes the biography's page")
        XCTAssertEqual(resets.value, 0, "and pops nothing while the page is on screen")
        XCTAssertNil(navigation.pendingGameOpen)
        navigation.presentationDisappeared(safari)
        XCTAssertEqual(resets.value, 1)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 43)

        // Back on the game itself, its control's popover changes the game
        // as it closes.
        gameIsOnTop = true
        navigation.presentationAppeared(.activityList, id: list)
        navigation.goToActiveGame(game: makeGame(46))
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 46)
    }

    @MainActor
    func testAPresentationThatGoesWithNothingWaitingChangesNothing() throws {
        let navigation = waitingWindow()
        navigation.main.rootView = .publicGames
        let publishes = Count(navigation.objectWillChange)
        let list = UUID()

        navigation.presentationAppeared(.activityList, id: list)
        navigation.presentationDisappeared(list)
        navigation.presentationDisappeared(list)

        XCTAssertEqual(navigation.main.rootView, .publicGames)
        XCTAssertEqual(publishes.value, 0)

        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45, "With nothing on screen an open runs at once")
    }

    /// What waited under the cover waits for the list as the cover lowers,
    /// and closes it.
    @MainActor
    func testAnOpenHeldUnderTheCoverThenWaitsForTheList() throws {
        try skipOnTheMac()
        let cover = Cover(isRaised: true)
        let navigation = window(store: SuperchatStore(preferences: nil), cover: cover)
        navigation.runsAfterPresentations = { $0() }
        let activity = ActivityRequest(source: .gameControl, style: .popover,
                                       anchor: CGRect(x: 10, y: 20, width: 44, height: 44))
        navigation.main.activity = activity
        let list = UUID()
        navigation.presentationAppeared(.activityList, id: list)

        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(navigation.main.activity, activity, "Under the cover the Activity list stays as it was")

        cover.isRaised = false
        navigation.replayHeldNavigation()
        XCTAssertNil(navigation.main.activity, "The cover lowered: the list closes")
        XCTAssertNil(navigation.home.activeGame, "and the open waits for it to go")

        navigation.presentationDisappeared(list)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45)
    }

    /// A presentation that never reports that it has gone holds an open no
    /// longer than `longestPresentationWait`.
    @MainActor
    func testAnOpenRunsAnywayWhenAPresentationNeverReports() throws {
        try skipOnTheMac()
        let usual = NavigationService.longestPresentationWait
        NavigationService.longestPresentationWait = 0.05
        defer { NavigationService.longestPresentationWait = usual }
        let navigation = waitingWindow()
        navigation.presentationAppeared(.activityList, id: UUID())

        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertNil(navigation.home.activeGame)

        let ran = expectation(description: "The open runs after the longest wait")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { ran.fulfill() }
        wait(for: [ran], timeout: 5)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45)

        navigation.openMessagesInbox()
        XCTAssertEqual(navigation.main.rootView, .privateMessages, "It no longer counts as on screen")
    }

    /// A window whose views went away presents nothing, so its next open
    /// waits for nothing.
    @MainActor
    func testAWindowWhoseViewsWentPresentsNothing() throws {
        let navigation = waitingWindow()
        navigation.presentationAppeared(.activityList, id: UUID())
        navigation.dropHeldNavigation()

        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45)
    }

    /// A link's open, the bar's game and All messages reset every stack,
    /// which pops a screen with the sheet or the popover it presents: a
    /// game's settings, a player's details. Each closes that first, as the
    /// screen itself would, and resets nothing until it has gone.
    @MainActor
    func testAnOpenThatResetsTheStacksFirstClosesWhatAScreenPresents() throws {
        try skipOnTheMac()
        let opens: [(String, (NavigationService) throws -> Void)] = [
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.home, game: 43))) }),
            ("The bar's game", { $0.goToActiveGame(game: self.makeGame(43)) }),
            ("All messages", { $0.openMessagesInbox() }),
        ]
        for (name, open) in opens {
            let navigation = waitingWindow()
            navigation.main.rootView = .publicGames
            navigation.publicGames.activeGame = makeGame(41)
            let resets = countResets(of: navigation)
            let settings = UUID()
            var closed = 0
            navigation.presentationAppeared(.ofAScreen, id: settings) { closed += 1 }

            try open(navigation)

            XCTAssertEqual(closed, 1, "\(name) closes the watched game's settings")
            XCTAssertEqual(resets.value, 0, "\(name) resets nothing while they are on screen")
            XCTAssertEqual(navigation.publicGames.activeGame?.ogsID, 41, name)
            XCTAssertEqual(navigation.main.rootView, .publicGames, name)

            navigation.presentationDisappeared(settings)

            XCTAssertEqual(resets.value, 1, "\(name) runs once they have gone")
            XCTAssertNil(navigation.publicGames.activeGame, name)
            XCTAssertNotEqual(navigation.main.rootView, .publicGames, name)
            XCTAssertEqual(closed, 1, name)
        }
    }

    /// A game open resets no stack, and one for another tab changes no
    /// screen of the tab on screen: what a screen there presents stays over
    /// the game it opens, and the open neither closes it nor waits. Nor
    /// does an open that only changes the game Home's route already shows.
    @MainActor
    func testAnOpenThatChangesNoScreenOnScreenLeavesWhatTheScreenPresents() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.main.rootView = .publicGames
        navigation.publicGames.activeGame = makeGame(41)
        var closed = 0
        navigation.presentationAppeared(.ofAScreen, id: UUID()) { closed += 1 }

        navigation.requestGameOpen(try route(.home, game: 42))

        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42, "An accepted challenge's game opens under it")
        XCTAssertEqual(navigation.publicGames.activeGame?.ogsID, 41)
        XCTAssertEqual(closed, 0)

        let home = waitingWindow()
        home.home.activeGame = makeGame(41)
        home.presentationAppeared(.ofAScreen, id: UUID()) { closed += 1 }
        XCTAssertTrue(home.handle(appURL: try link(.home, game: 43)))
        XCTAssertEqual(home.pendingGameOpen?.ogsGameID, 43, "Home's game changes in place under its own settings")
        XCTAssertEqual(closed, 0)
    }

    /// What a screen presents inside another reported presentation, as
    /// Settings' Supporter sheet inside Home's Settings, goes as that one
    /// closes. The open closes only the outer one and waits for both.
    @MainActor
    func testWhatAScreenPresentsInsideAnotherPresentationGoesWithIt() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.home.showingSettings = true
        let settings = UUID(), supporter = UUID(), details = UUID(), nested = UUID()
        var closed: [String] = []
        navigation.presentationAppeared(.settings, id: settings)
        navigation.presentationAppeared(.ofAScreen, id: supporter, inside: settings) { closed.append("supporter") }

        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertFalse(navigation.home.showingSettings, "The open closes Settings")
        XCTAssertEqual(closed, [], "and leaves the sheet inside it to go with it")

        // As iOS 27.1 reports them: the inner sheet goes at once and
        // appears once more, under a new identity, while the outer one
        // closes.
        navigation.presentationDisappeared(supporter)
        let supporterAgain = UUID()
        navigation.presentationAppeared(.ofAScreen, id: supporterAgain, inside: settings) {
            closed.append("supporter again")
        }
        XCTAssertNil(navigation.home.activeGame, "Settings is still on screen")
        navigation.presentationDisappeared(settings)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45, "What Settings presented went with it")
        XCTAssertEqual(closed, [])
        navigation.presentationDisappeared(supporterAgain)

        // A screen's own inside a screen's own: the outer one closes both,
        // and both have gone once it has.
        navigation.presentationAppeared(.ofAScreen, id: details) { closed.append("details") }
        navigation.presentationAppeared(.ofAScreen, id: nested, inside: details) { closed.append("nested") }
        navigation.openMessagesInbox()
        XCTAssertEqual(closed, ["details"])
        XCTAssertEqual(navigation.main.rootView, .home)
        navigation.presentationDisappeared(details)
        XCTAssertEqual(navigation.main.rootView, .privateMessages)
        XCTAssertEqual(closed, ["details"])

        // One inside a presentation that has gone already closes by itself.
        navigation.presentationAppeared(.ofAScreen, id: nested, inside: details) { closed.append("nested") }
        navigation.goToActiveGame(game: makeGame(46))
        XCTAssertEqual(closed, ["details", "nested"])
        navigation.presentationDisappeared(nested)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 46)
    }

    /// Every sheet, popover, alert and confirmation dialog of the app
    /// reports itself to its window's navigation: the window's own by
    /// `reportsPresentation(_:to:)`, a screen's sheet or popover by
    /// `reportsScreenPresentation(close:)`, or by
    /// `reportsScreenPresentation(handingOver:close:)` where its content has an
    /// `AppNavigationStack` at its root, and its alert or dialog by
    /// `reportsScreenDialog(isPresented:close:)`. One that does not closes
    /// as an open pushes a game, which can leave the game's control opening
    /// nothing, or stop the app.
    func testEverySheetPopoverAlertAndDialogReportsItself() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Surround")
        guard FileManager.default.isReadableFile(atPath: #filePath) else {
            throw XCTSkip("The source tree is not readable from this test run.")
        }
        // The reports a file has beyond its own sheets and popovers, or,
        // below zero, its presentations whose content reports in another
        // file.
        let reportsElsewhere = [
            // One popover, whose two forms each report.
            "ConditionalMovesPopover.swift": 1,
        ]
        let sources = (FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? [])
            // The UI-test harnesses are Debug-only and open by a launch argument.
            .filter { $0.pathExtension == "swift" && !$0.pathComponents.contains("UITesting") }
        var presentations = 0, dialogs = 0
        for source in sources {
            let lines = try String(contentsOf: source, encoding: .utf8)
                .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            func count(_ starts: [String]) -> Int {
                lines.filter { line in starts.contains { line.hasPrefix($0) } }.count
            }
            let name = source.lastPathComponent
            let presents = count([".sheet(", ".popover(", ".fullScreenCover("])
            let reports = lines.filter {
                $0.contains(".reportsPresentation(") || $0.contains(".reportsScreenPresentation")
            }.count
            presentations += presents
            XCTAssertEqual(
                reports, presents + (reportsElsewhere[name] ?? 0),
                """
                \(name) has \(presents) sheets and popovers and \(reports) reports. Give the content of a new \
                one `.reportsScreenPresentation { … }` with what closes it \
                (`.reportsScreenPresentation(handingOver: nav) { … }` where an `AppNavigationStack` is its \
                root), or, where its content reports in another file, say so in `reportsElsewhere`.
                """
            )
            let asks = count([".alert(", ".confirmationDialog("])
            let dialogReports = count([".reportsScreenDialog("])
            dialogs += asks
            XCTAssertEqual(
                dialogReports, asks,
                """
                \(name) has \(asks) alerts and confirmation dialogs and \(dialogReports) reports. Follow a new \
                one with `.reportsScreenDialog(isPresented: …) { … }`: its flag, and what clears it.
                """
            )
        }
        XCTAssertGreaterThanOrEqual(presentations, 19, "The scan found the app's sheets and popovers")
        XCTAssertGreaterThanOrEqual(dialogs, 9, "and its alerts and dialogs")
    }

    /// An alert or a confirmation dialog has no content whose disappearance
    /// says that it has gone: it reports its flag. The open that closed it
    /// asks the window, and runs once the window presents nothing.
    @MainActor
    func testAnOpenThatClosedADialogWaitsUntilTheWindowPresentsNothing() throws {
        try skipOnTheMac()
        let usual = NavigationService.dialogPoll
        NavigationService.dialogPoll = 0.01
        defer { NavigationService.dialogPoll = usual }
        let navigation = waitingWindow()
        navigation.main.rootView = .publicGames
        navigation.publicGames.activeGame = makeGame(41)
        var windowPresents = true
        navigation.windowPresentsSomething = { windowPresents }
        let dialog = UUID()
        var closed = 0
        navigation.presentationAppeared(.ofAScreen, id: dialog, close: { closed += 1 }, isDialog: true)

        XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 43)))
        XCTAssertEqual(closed, 1, "The link closes the dialog")
        // Its flag cleared, as its reporter sees at SwiftUI's next update.
        navigation.presentationDisappeared(dialog)
        XCTAssertNil(navigation.pendingGameOpen, "The dialog is still on its way out")

        pause(0.1)
        XCTAssertNil(navigation.pendingGameOpen, "Asked several times, the window still presents it")
        XCTAssertEqual(navigation.publicGames.activeGame?.ogsID, 41)

        windowPresents = false
        pause(0.1)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 43, "The window presents nothing: the open runs")
        XCTAssertEqual(navigation.main.rootView, .home)
        XCTAssertEqual(closed, 1)
    }

    /// A dialog that never leaves the window holds an open no longer than
    /// the longest wait. And an open that closed no alert or dialog never
    /// asks the window: what it closed reported its own going.
    @MainActor
    func testADialogHoldsAnOpenNoLongerThanTheLongestWait() throws {
        try skipOnTheMac()
        let usualPoll = NavigationService.dialogPoll, usualWait = NavigationService.longestPresentationWait
        NavigationService.dialogPoll = 0.01
        NavigationService.longestPresentationWait = 0.1
        defer {
            NavigationService.dialogPoll = usualPoll
            NavigationService.longestPresentationWait = usualWait
        }
        let navigation = waitingWindow()
        navigation.windowPresentsSomething = { true }
        let dialog = UUID()
        navigation.presentationAppeared(.ofAScreen, id: dialog, close: {}, isDialog: true)
        navigation.goToActiveGame(game: makeGame(45))
        navigation.presentationDisappeared(dialog)
        XCTAssertNil(navigation.home.activeGame)
        pause(0.4)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45, "It runs anyway")

        let other = waitingWindow()
        var asked = 0
        other.windowPresentsSomething = {
            asked += 1
            return true
        }
        let settings = UUID()
        other.presentationAppeared(.ofAScreen, id: settings) {}
        other.goToActiveGame(game: makeGame(46))
        other.presentationDisappeared(settings)
        XCTAssertEqual(other.home.activeGame?.ogsID, 46, "A sheet's own report is enough")
        XCTAssertEqual(asked, 0)
    }

    /// An alert on a sheet that the open closes goes with the sheet, and
    /// the open still waits for the window to present nothing.
    @MainActor
    func testADialogOnASheetGoesWithTheSheet() throws {
        try skipOnTheMac()
        let usual = NavigationService.dialogPoll
        NavigationService.dialogPoll = 0.01
        defer { NavigationService.dialogPoll = usual }
        let navigation = waitingWindow()
        navigation.home.showingNewGameView = true
        var windowPresents = true
        navigation.windowPresentsSomething = { windowPresents }
        let newGame = UUID(), alert = UUID()
        var closed = 0
        navigation.presentationAppeared(.newGame, id: newGame)
        navigation.presentationAppeared(.ofAScreen, id: alert, inside: newGame, close: { closed += 1 }, isDialog: true)

        navigation.goToActiveGame(game: makeGame(45))
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertEqual(closed, 0, "The alert is left to go with New game")

        navigation.presentationDisappeared(newGame)
        XCTAssertNil(navigation.home.activeGame, "The window still presents them")
        windowPresents = false
        pause(0.1)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 45)
    }

    /// Lets the main queue run for a while.
    @MainActor
    private func pause(_ seconds: TimeInterval) {
        let done = expectation(description: "\(seconds) s later")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.fulfill() }
        wait(for: [done], timeout: seconds + 5)
    }

    /// An open that waited runs a main-queue turn after what it waited for
    /// reports that it has gone, not inside that report, which SwiftUI makes
    /// from its update for the disappearance. An open that arrives within
    /// that turn takes its place.
    @MainActor
    func testAnOpenThatWaitedRunsAMainQueueTurnLater() throws {
        try skipOnTheMac()
        let navigation = NavigationService()
        navigation.main.rootView = .publicGames
        let list = UUID()
        navigation.presentationAppeared(.activityList, id: list)
        navigation.goToActiveGame(game: makeGame(45))

        navigation.presentationDisappeared(list)
        XCTAssertNil(navigation.home.activeGame, "Not inside the report")
        navigation.goToActiveGame(game: makeGame(46))
        XCTAssertNil(navigation.home.activeGame, "A later open waits for the same turn")

        let turn = expectation(description: "The next main-queue turn")
        DispatchQueue.main.async { turn.fulfill() }
        wait(for: [turn], timeout: 5)
        XCTAssertEqual(navigation.home.activeGame?.ogsID, 46, "The latest open runs")
        XCTAssertNil(navigation.heldInternalNavigation)
    }

    /// While an open waits, what it closed is still going. A later open
    /// that would close nothing itself, as an accepted challenge's game or
    /// a change of Home's game in place, waits with it and takes its place.
    @MainActor
    func testALaterOpenWaitsWithTheOneThatWaits() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.main.rootView = .publicGames
        navigation.publicGames.activeGame = makeGame(41)
        let resets = countResets(of: navigation)
        let settings = UUID()
        navigation.presentationAppeared(.ofAScreen, id: settings) {}
        XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 43)))

        navigation.requestGameOpen(try route(.home, game: 44))
        XCTAssertNil(navigation.pendingGameOpen, "The watched game's settings are still closing")

        navigation.presentationDisappeared(settings)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 44, "The later open runs")
        XCTAssertEqual(resets.value, 0, "and the link it replaced never does")

        // On Home's own game, a change in place waits with All messages.
        let home = waitingWindow()
        home.home.activeGame = makeGame(41)
        let popover = UUID()
        home.presentationAppeared(.activityList, id: popover)
        home.openMessagesInbox()
        home.goToActiveGame(game: makeGame(45))
        XCTAssertEqual(home.home.activeGame?.ogsID, 41)
        home.presentationDisappeared(popover)
        XCTAssertEqual(home.home.activeGame?.ogsID, 45)
        XCTAssertEqual(home.main.rootView, .home, "The later open took All messages' place")
    }

    /// The later open waits for everything the earlier one closed, also for
    /// what it would not have closed itself. A link closes Home's Settings
    /// with the Supporter sheet on it, and an accepted challenge's game
    /// takes the link's place: the sheet inside reports first that it has
    /// gone, and Settings is still closing then. So too for two
    /// presentations side by side, of which the later open closes one.
    @MainActor
    func testALaterOpenWaitsForAllThatTheEarlierOneClosed() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.home.showingSettings = true
        let settings = UUID(), supporter = UUID()
        navigation.presentationAppeared(.settings, id: settings)
        navigation.presentationAppeared(.ofAScreen, id: supporter, inside: settings) {}
        XCTAssertTrue(navigation.handle(appURL: try link(.publicGames, game: 43)))
        XCTAssertFalse(navigation.home.showingSettings, "The link closes Settings")

        navigation.requestGameOpen(try route(.home, game: 44))
        XCTAssertNil(navigation.pendingGameOpen)
        navigation.presentationDisappeared(supporter)
        XCTAssertNil(navigation.pendingGameOpen, "Settings is still closing")
        navigation.presentationDisappeared(settings)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 44, "The accepted challenge's game opens")
        XCTAssertEqual(navigation.main.rootView, .home)

        let sideBySide = waitingWindow()
        sideBySide.home.showingNewGameView = true
        let newGame = UUID(), list = UUID()
        sideBySide.presentationAppeared(.newGame, id: newGame)
        sideBySide.presentationAppeared(.activityList, id: list)
        XCTAssertTrue(sideBySide.handle(appURL: try link(.publicGames, game: 43)))
        XCTAssertFalse(sideBySide.home.showingNewGameView, "The link closes New game and the list")

        sideBySide.requestGameOpen(try route(.home, game: 44))
        sideBySide.presentationDisappeared(list)
        XCTAssertNil(sideBySide.pendingGameOpen, "New game is still closing, though this open would have kept it")
        sideBySide.presentationDisappeared(newGame)
        XCTAssertEqual(sideBySide.pendingGameOpen?.ogsGameID, 44)
    }

    /// An open that waits takes the place of one still on its way, such as
    /// a game that was being fetched when the user picked another from
    /// Activity. The earlier request ends as the later open starts to wait:
    /// left alone, its fetch could finish within the wait and show that
    /// game, pushed while the list was still closing.
    @MainActor
    func testAnOpenThatWaitsEndsTheOpenThatWasOnItsWay() throws {
        try skipOnTheMac()
        let opens: [(String, (NavigationService) throws -> Void)] = [
            ("A row of the list", { $0.openGame(42, closesNewGame: true) }),
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.publicGames, game: 42))) }),
            ("The bar's game", { $0.goToActiveGame(game: self.makeGame(42)) }),
            ("All messages", { $0.openMessagesInbox() }),
        ]
        for (name, open) in opens {
            let navigation = waitingWindow()
            navigation.requestGameOpen(try route(.home, game: 40))
            XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 40, "\(name): game 40 is being fetched")
            let list = UUID()
            navigation.presentationAppeared(.activityList, id: list)

            try open(navigation)
            XCTAssertNil(navigation.pendingGameOpen, "\(name): game 40's request ends as the open starts to wait")

            navigation.presentationDisappeared(list)
            XCTAssertNotEqual(navigation.pendingGameOpen?.ogsGameID, 40, "\(name) ran in its place")
            XCTAssertNil(navigation.heldInternalNavigation, name)
        }
    }

    /// An alert on a sheet goes with the sheet whichever open closes it. An
    /// accepted challenge's game closes New game and nothing a screen
    /// presents, yet the search-failure alert on New game goes with it, and
    /// the open waits until the window presents nothing.
    @MainActor
    func testAnAlertOnASheetThatAGameOpenClosesIsWaitedFor() throws {
        try skipOnTheMac()
        let usual = NavigationService.dialogPoll
        NavigationService.dialogPoll = 0.01
        defer { NavigationService.dialogPoll = usual }
        let navigation = waitingWindow()
        navigation.home.showingNewGameView = true
        var windowPresents = true
        navigation.windowPresentsSomething = { windowPresents }
        let newGame = UUID(), alert = UUID()
        var closed = 0
        navigation.presentationAppeared(.newGame, id: newGame)
        navigation.presentationAppeared(.ofAScreen, id: alert, inside: newGame, close: { closed += 1 }, isDialog: true)

        navigation.requestGameOpen(try route(.home, game: 42), closesNewGame: true)
        XCTAssertFalse(navigation.home.showingNewGameView, "The game's open closes New game")
        XCTAssertEqual(closed, 0, "and leaves the alert to go with it")

        navigation.presentationDisappeared(newGame)
        XCTAssertNil(navigation.pendingGameOpen, "The window still presents the alert")
        pause(0.1)
        XCTAssertNil(navigation.pendingGameOpen)
        windowPresents = false
        pause(0.1)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)

        // With no alert on it, New game's own report is enough.
        let plain = waitingWindow()
        plain.home.showingNewGameView = true
        var asked = 0
        plain.windowPresentsSomething = {
            asked += 1
            return true
        }
        plain.presentationAppeared(.newGame, id: newGame)
        plain.requestGameOpen(try route(.home, game: 42), closesNewGame: true)
        plain.presentationDisappeared(newGame)
        XCTAssertEqual(plain.pendingGameOpen?.ogsGameID, 42)
        XCTAssertEqual(asked, 0)
    }

    /// An alert can first show on a sheet that an open has already told to
    /// close: a quick match's cancellation times out as New game goes, and
    /// its alert reports then. It goes with the sheet like one that was
    /// there before, so the open waits for the window all the same. One
    /// that shows elsewhere meanwhile is not the open's to wait for.
    @MainActor
    func testAnAlertThatShowsOnAClosingSheetIsWaitedFor() throws {
        try skipOnTheMac()
        let usual = NavigationService.dialogPoll
        NavigationService.dialogPoll = 0.01
        defer { NavigationService.dialogPoll = usual }
        let navigation = waitingWindow()
        navigation.home.showingNewGameView = true
        var windowPresents = true
        navigation.windowPresentsSomething = { windowPresents }
        let newGame = UUID(), alert = UUID()
        navigation.presentationAppeared(.newGame, id: newGame)

        navigation.requestGameOpen(try route(.home, game: 42), closesNewGame: true)
        XCTAssertFalse(navigation.home.showingNewGameView, "The game's open closes New game")
        navigation.presentationAppeared(.ofAScreen, id: alert, inside: newGame, close: {}, isDialog: true)

        navigation.presentationDisappeared(newGame)
        XCTAssertNil(navigation.pendingGameOpen, "The window still presents the alert")
        pause(0.1)
        XCTAssertNil(navigation.pendingGameOpen)
        windowPresents = false
        pause(0.1)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)

        let elsewhere = waitingWindow()
        elsewhere.main.rootView = .publicGames
        elsewhere.home.showingNewGameView = true
        var asked = 0
        elsewhere.windowPresentsSomething = {
            asked += 1
            return true
        }
        elsewhere.presentationAppeared(.newGame, id: newGame)
        elsewhere.requestGameOpen(try route(.home, game: 42), closesNewGame: true)
        elsewhere.presentationAppeared(.ofAScreen, id: alert, close: {}, isDialog: true)
        elsewhere.presentationDisappeared(newGame)
        XCTAssertEqual(elsewhere.pendingGameOpen?.ogsGameID, 42, "The game opens under an alert that is not on New game")
        XCTAssertEqual(asked, 0)
    }

    /// A game open resets no stack, yet in the tab on screen it changes the
    /// screens: it pops what is pushed over that tab's game, on Home every
    /// screen where the game was not shown yet, and over the tab's root it
    /// pushes the game. An accepted challenge's answer can come after its
    /// list closed, with a profile over Home's game showing its biography's
    /// page in Safari, or with Home's Appearance over Home's root: the open
    /// closes that first, as the screen itself would, and waits, whether
    /// the screen goes or stays under the game. What a screen inside a
    /// sheet presents stays, and so does what the tab on screen presents
    /// when the game opens in another tab.
    @MainActor
    func testAGameOpenInTheTabOnScreenFirstClosesWhatItsScreensPresent() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.home.activeGame = makeGame(41)
        navigation.homesGameIsOnTop = { false }
        let safari = UUID()
        var closed = 0
        navigation.presentationAppeared(.ofAScreen, id: safari) { closed += 1 }

        navigation.openGame(44, closesNewGame: true)
        XCTAssertEqual(closed, 1, "The accepted game closes the biography's page")
        XCTAssertNil(navigation.pendingGameOpen, "and pops nothing while the page is on screen")
        navigation.presentationDisappeared(safari)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 44)

        // A sheet inside a sheet belongs to a screen of that sheet's own
        // stack, which the open leaves: a game's settings inside the
        // iPad's account sheet stay, under a challenge accepted there.
        let account = UUID(), settingsInside = UUID()
        navigation.presentationAppeared(.accountSheet, id: account)
        navigation.presentationAppeared(.ofAScreen, id: settingsInside, inside: account) { closed += 1 }
        navigation.requestGameOpen(try route(.home, game: 45))
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 45, "The game opens under the account sheet")
        XCTAssertEqual(closed, 1)
        navigation.presentationDisappeared(account)

        // With Home's root on top the open pops nothing, and pushes its
        // game. Home's Appearance would stay until Home closes it under
        // the game; the open cannot tell whether it is fully open, still
        // opening, or already closing after a tap outside it, so it closes
        // it first and waits for it too.
        let root = waitingWindow()
        let appearance = UUID()
        root.presentationAppeared(.ofAScreen, id: appearance) { closed += 1 }
        root.requestGameOpen(try route(.home, game: 46))
        XCTAssertEqual(closed, 2, "The accepted game closes Home's Appearance")
        XCTAssertNil(root.pendingGameOpen, "and pushes nothing while it is on screen")
        root.presentationDisappeared(appearance)
        XCTAssertEqual(root.pendingGameOpen?.ogsGameID, 46)

        // From another tab, Home's stack pops its profile unseen, and what
        // the tab on screen presents stays: a game you watch keeps its
        // settings over the accepted game.
        let watching = waitingWindow()
        watching.main.rootView = .publicGames
        watching.publicGames.activeGame = makeGame(41)
        watching.presentationAppeared(.ofAScreen, id: UUID()) { closed += 1 }
        watching.requestGameOpen(try route(.home, game: 47))
        XCTAssertEqual(watching.pendingGameOpen?.ogsGameID, 47)
        XCTAssertEqual(closed, 2)
    }

    /// Home's Appearance can show All themes, a theme's page on that, and
    /// the demo game on the page. An accepted challenge's game over Home's
    /// root tells only Appearance to close, as a link does: what is inside
    /// it goes with it, the demo too, and the game is pushed once
    /// Appearance has gone. Home's own game, changed in place under the
    /// same, closes nothing.
    @MainActor
    func testAGameOpenOverHomesRootClosesOnlyTheOutermostOfWhatItPresents() throws {
        try skipOnTheMac()
        func window() -> (NavigationService, appearance: UUID, inside: [UUID], closed: () -> [String]) {
            let navigation = waitingWindow()
            var closed = [String]()
            let appearance = UUID(), allThemes = UUID(), page = UUID(), demo = UUID()
            navigation.presentationAppeared(.ofAScreen, id: appearance) { closed.append("appearance") }
            navigation.presentationAppeared(.ofAScreen, id: allThemes, inside: appearance) { closed.append("allThemes") }
            navigation.presentationAppeared(.ofAScreen, id: page, inside: allThemes) { closed.append("page") }
            navigation.presentationAppeared(.demoGame, id: demo, inside: page) { closed.append("demo") }
            return (navigation, appearance, [demo, page, allThemes], { closed })
        }
        let opens: [(String, (NavigationService) throws -> Void)] = [
            ("An accepted challenge's game", { $0.requestGameOpen(try self.route(.home, game: 46)) }),
            ("A row of the list", { $0.openGame(46, closesNewGame: true) }),
            ("A link", { XCTAssertTrue($0.handle(appURL: try self.link(.home, game: 46))) }),
        ]
        for (name, open) in opens {
            let (navigation, appearance, inside, closed) = window()
            try open(navigation)
            XCTAssertEqual(closed(), ["appearance"], "\(name) closes the outermost only")
            XCTAssertNil(navigation.pendingGameOpen, "\(name) waits")
            // The inner ones report first that they have gone.
            for id in inside { navigation.presentationDisappeared(id) }
            XCTAssertNil(navigation.pendingGameOpen, "\(name): Appearance is still closing")
            navigation.presentationDisappeared(appearance)
            XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 46, name)
            XCTAssertEqual(closed(), ["appearance"], name)
        }

        let (inPlace, _, _, closed) = window()
        inPlace.home.activeGame = makeGame(41)
        inPlace.requestGameOpen(try route(.home, game: 47))
        XCTAssertEqual(inPlace.pendingGameOpen?.ogsGameID, 47, "Home's game changes in place at once")
        XCTAssertEqual(closed(), [])
    }

    /// The theme page is pushed inside All themes. A demo that goes with
    /// the sheet must not move to the window's root over the linked game,
    /// even when the outer popover never reports its dismissal.
    @MainActor
    func testNestedDemoStopsChangingHostsBeforeAppearanceCloses() throws {
        try skipOnTheMac()
        let usual = NavigationService.longestPresentationWait
        defer { NavigationService.longestPresentationWait = usual }
        for silent in [false, true] {
            NavigationService.longestPresentationWait = silent ? 0.05 : usual
            let navigation = waitingWindow()
            let appearance = UUID(), sheet = UUID(), demo = UUID()
            var events = [String]()
            var opened = [Int]()
            let observation = navigation.$pendingGameOpen.compactMap { $0?.ogsGameID }.sink { opened.append($0) }
            defer { observation.cancel() }
            navigation.presentationAppeared(.ofAScreen, id: appearance) { events.append("close Appearance") }
            navigation.presentationAppeared(.ofAScreen, id: sheet, inside: appearance) { XCTFail("Extra dismissal") }
            navigation.presentationAppeared(.demoGame, whenParentCloses: { events.append("stop handoff") },
                                            id: demo, inside: sheet) { XCTFail("Extra dismissal") }

            XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 42)))
            XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 43)))
            XCTAssertEqual(events, ["stop handoff", "close Appearance"])
            XCTAssertTrue(opened.isEmpty)
            if silent {
                pause(0.3)
            } else {
                navigation.presentationDisappeared(appearance)
            }
            XCTAssertEqual(opened, [43])
            navigation.presentationDisappeared(demo)
            navigation.presentationDisappeared(appearance)
            XCTAssertEqual(opened, [43])
            XCTAssertEqual(events, ["stop handoff", "close Appearance"])
        }
    }

    @MainActor
    func testDemoFirstReportedInsideAClosingSheetStaysWithIt() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        let sheet = UUID()
        var stops = 0
        navigation.presentationAppeared(.ofAScreen, id: sheet) {}
        navigation.requestGameOpen(try route(.home, game: 42))
        navigation.presentationAppeared(.demoGame, whenParentCloses: { stops += 1 },
                                        id: UUID(), inside: sheet) { XCTFail("Extra dismissal") }
        XCTAssertEqual(stops, 1)
        XCTAssertNil(navigation.pendingGameOpen)
        navigation.presentationDisappeared(sheet)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42)
    }

    /// Home's "Unable to open game" alert is its root's own too. An
    /// accepted challenge's game over Home's root closes it, as a link
    /// does, and is pushed once the window presents nothing.
    @MainActor
    func testAGameOpenOverHomesRootWaitsForHomesAlertToGo() throws {
        try skipOnTheMac()
        let usual = NavigationService.dialogPoll
        NavigationService.dialogPoll = 0.01
        defer { NavigationService.dialogPoll = usual }
        let navigation = waitingWindow()
        var windowPresents = true
        navigation.windowPresentsSomething = { windowPresents }
        let alert = UUID()
        var closed = 0
        navigation.presentationAppeared(.ofAScreen, id: alert, close: { closed += 1 }, isDialog: true)

        navigation.requestGameOpen(try route(.home, game: 46))
        XCTAssertEqual(closed, 1, "The accepted game closes the alert")
        // Its flag cleared, as its reporter sees at SwiftUI's next update.
        navigation.presentationDisappeared(alert)
        pause(0.1)
        XCTAssertNil(navigation.pendingGameOpen, "The alert is still on its way out")

        windowPresents = false
        pause(0.1)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 46, "The window presents nothing: the game is pushed")
        XCTAssertEqual(closed, 1)
    }

    /// The demo game is a cover that its window keeps. Where a tab's own
    /// screen presents it, as Settings does on the Duo's open screen, an
    /// open that left that tab or popped that screen used to take the cover
    /// away while it pushed its game, and the window's root presented the
    /// demo again over that game. So an open closes it first there, as its
    /// own Close does, and runs once it has gone: a link, and an accepted
    /// challenge's game too. Inside a sheet the demo goes with the sheet:
    /// an open that closes the sheet waits for the sheet, and one that
    /// leaves the sheet leaves the demo. An open that only changes Home's
    /// game in place pushes nothing, and closes nothing.
    @MainActor
    func testAnOpenClosesTheDemoGameOverATabsScreen() throws {
        try skipOnTheMac()
        let navigation = waitingWindow()
        navigation.main.rootView = .settings
        let demo = UUID()
        var closed = 0
        navigation.presentationAppeared(.demoGame, id: demo) { closed += 1 }

        XCTAssertTrue(navigation.handle(appURL: try link(.home, game: 43)))
        XCTAssertEqual(closed, 1, "The link closes the demo")
        XCTAssertEqual(navigation.main.rootView, .settings, "and waits for it")
        XCTAssertNil(navigation.pendingGameOpen)
        navigation.presentationDisappeared(demo)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 43)
        XCTAssertEqual(navigation.main.rootView, .home)

        // A game open resets no stack, yet it leaves the demo's tab.
        let accepted = waitingWindow()
        accepted.main.rootView = .settings
        accepted.presentationAppeared(.demoGame, id: demo) { closed += 1 }
        accepted.requestGameOpen(try route(.home, game: 44))
        XCTAssertEqual(closed, 2, "An accepted challenge's game closes the demo")
        XCTAssertNil(accepted.pendingGameOpen)
        accepted.presentationDisappeared(demo)
        XCTAssertEqual(accepted.pendingGameOpen?.ogsGameID, 44)

        // Inside Home's Settings, as on an iPhone: a link closes Settings,
        // and the demo goes with it.
        let inSettings = waitingWindow()
        inSettings.home.showingSettings = true
        let settings = UUID()
        inSettings.presentationAppeared(.settings, id: settings)
        inSettings.presentationAppeared(.demoGame, id: demo, inside: settings) { closed += 1 }
        XCTAssertTrue(inSettings.handle(appURL: try link(.home, game: 45)))
        XCTAssertFalse(inSettings.home.showingSettings, "The link closes Settings")
        XCTAssertEqual(closed, 2, "and leaves the demo to go with it")
        XCTAssertNil(inSettings.pendingGameOpen)
        inSettings.presentationDisappeared(settings)
        XCTAssertEqual(inSettings.pendingGameOpen?.ogsGameID, 45)

        // A game open keeps Settings, and the demo inside it.
        inSettings.home.showingSettings = true
        inSettings.presentationAppeared(.settings, id: settings)
        inSettings.presentationAppeared(.demoGame, whenParentCloses: { XCTFail("Settings stays") },
                                        id: demo, inside: settings) { closed += 1 }
        let activity = UUID()
        inSettings.presentationAppeared(.activityList, id: activity)
        // The unrelated Activity list closes while Settings stays.
        inSettings.requestGameOpen(try route(.home, game: 46))
        XCTAssertNil(inSettings.pendingGameOpen)
        inSettings.presentationDisappeared(activity)
        XCTAssertEqual(inSettings.pendingGameOpen?.ogsGameID, 46, "The game opens under Settings and the demo")
        XCTAssertTrue(inSettings.home.showingSettings)
        XCTAssertEqual(closed, 2)

        // Home's game, changed in place under the demo.
        let inPlace = waitingWindow()
        inPlace.home.activeGame = makeGame(41)
        inPlace.presentationAppeared(.demoGame, id: demo) { closed += 1 }
        inPlace.requestGameOpen(try route(.home, game: 47))
        XCTAssertEqual(inPlace.pendingGameOpen?.ogsGameID, 47, "It runs at once")
        XCTAssertEqual(closed, 2)
    }

    /// The longest wait forgets only what the open closed and never heard
    /// from. A presentation that the open left on screen still counts, so a
    /// later open that closes it waits for it.
    @MainActor
    func testTheLongestWaitForgetsOnlyWhatTheOpenClosed() throws {
        try skipOnTheMac()
        let usual = NavigationService.longestPresentationWait
        NavigationService.longestPresentationWait = 0.05
        defer { NavigationService.longestPresentationWait = usual }
        let navigation = waitingWindow()
        navigation.home.showingNewGameView = true
        let newGame = UUID()
        navigation.presentationAppeared(.newGame, id: newGame)
        navigation.presentationAppeared(.activityList, id: UUID())

        // A direct challenge accepted in New game keeps New game, and the
        // list over it never reports.
        navigation.requestGameOpen(try route(.home, game: 42))
        XCTAssertNil(navigation.pendingGameOpen)
        pause(0.3)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 42, "It runs anyway")
        XCTAssertTrue(navigation.home.showingNewGameView, "New game stays")

        NavigationService.longestPresentationWait = usual
        navigation.openGame(43, closesNewGame: true)
        XCTAssertFalse(navigation.home.showingNewGameView)
        XCTAssertNotEqual(navigation.pendingGameOpen?.ogsGameID, 43, "New game is still on screen, and still counted")
        navigation.presentationDisappeared(newGame)
        XCTAssertEqual(navigation.pendingGameOpen?.ogsGameID, 43)
    }

    /// A window whose held opens run as soon as what they waited for has
    /// gone, without the main-queue turn the app gives them.
    @MainActor
    private func waitingWindow() -> NavigationService {
        let navigation = NavigationService()
        navigation.runsAfterPresentations = { $0() }
        return navigation
    }

    /// The Mac runs every open at once (`NavigationService.holdsInternal`).
    private func skipOnTheMac() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac's opens wait for no presentation.")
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
