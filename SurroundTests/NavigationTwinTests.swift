import XCTest

/// The navigation's faults, past and present, each written once against the
/// probe (`NavigationProbe`), which plays the views' part. A test whose fault
/// the navigation's rewrite has yet to remove expects to fail, strictly,
/// until the step that removes it, which removes the mark; between steps only
/// the probe changes. Those with no mark hold already and stay as guards, but
/// for the tests of a fetched game that waits for its tab to go: they end
/// with that wait at step 2.1. The game ids are ones no service has.
///
/// The steps, as the tests name them: from 1.3 the window loads a game linked
/// from a biography once, into its own page; from 1.4 the tabs' stacks are
/// the only record of their games; from 1.5 no view can write the window's
/// tab or a stack's path; from 2.1 a game that has to be fetched opens on a
/// page of its own at once.
final class NavigationTwinTests: XCTestCase {
    /// Marks the rest of a test as failing until `step` of the rewrite,
    /// because of `reason`. Should it pass before, it fails. Only the test's
    /// own checks count as the failure it expects: one of the probe's, such
    /// as views that never settle, fails the test.
    private func failsUntil(_ step: String, because reason: String) {
        let options = XCTExpectedFailure.Options()
        options.isStrict = true
        let tests = URL(fileURLWithPath: #filePath).lastPathComponent
        options.issueMatcher = { $0.sourceCodeContext.location?.fileURL.lastPathComponent == tests }
        XCTExpectFailure("Until step \(step): \(reason)", options: options)
    }

    // MARK: Opens whose games must be fetched

    /// A link's game that must be fetched opens on its own page at once,
    /// wherever the person is, and says that it is loading.
    @MainActor
    func testALinksGameThatMustBeFetchedShowsItsOwnPageAtOnce() {
        failsUntil("2.1", because: """
            the open only asks for the game (NavigationService.handle(route:), in startGameOpen), and Home \
            empties its stack and shows its list, with an overlay, while it fetches (StackRouter.clearTab(for:))
            """)
        let probe = NavigationProbe()
        probe.openProfile(7, in: .home)
        probe.link(to: 90_001)
        XCTAssertEqual(probe.shows(.home), .loading(90_001))
        probe.answer(90_001)
        XCTAssertEqual(probe.shows(.home), .game(90_001))
    }

    /// A link's game that could not be fetched says so on its own page,
    /// and Back takes the page away for good.
    @MainActor
    func testAFailedOpenStaysOnItsPageAndGoesWithBack() {
        failsUntil("2.1", because: "the failure is an alert over Home's list (HomeView), and there is no page")
        let probe = NavigationProbe()
        probe.link(to: 90_002)
        probe.fail(90_002)
        XCTAssertEqual(probe.shows(.home), .failed(90_002))
        probe.back(in: .home)
        XCTAssertEqual(probe.shows(.home), .root)
        probe.select(.publicGames)
        probe.select(.home)
        XCTAssertEqual(probe.shows(.home), .root, "The failed page never comes back")
    }

    /// A link's game that comes after the person went Back and opened Game
    /// history fills only its own page, which went with Back.
    @MainActor
    func testALateGameFillsOnlyItsOwnPage() {
        failsUntil("2.1", because: """
            the late game still comes to Home's list, which puts it in place of every screen of Home's \
            stack, Game history's too (NavigationService.finishGameOpen)
            """)
        let probe = NavigationProbe()
        probe.link(to: 90_003)
        probe.back(in: .home)
        probe.openGameHistory()
        probe.answer(90_003)
        XCTAssertEqual(probe.shows(.home), .screen(.gameHistory))
    }

    /// An accepted challenge's game that must be fetched opens on its own
    /// page. When the game comes after the person went Back and opened Game
    /// history, it fills only its own page, which went with Back. The
    /// probe's Accept starts at the server's answer, so this does not test
    /// one that is answered after the person has moved on.
    @MainActor
    func testALateAcceptedGameFillsOnlyItsOwnPage() {
        failsUntil("2.1", because: """
            the accepted game has no page while it is fetched (NavigationService.requestGameOpen only asks \
            for it, and Home keeps its list), and when it comes it takes the place of every screen of \
            Home's stack, Game history's too (NavigationService.finishGameOpen)
            """)
        let probe = NavigationProbe()
        probe.accept(90_004)
        XCTAssertEqual(probe.shows(.home), .loading(90_004))
        probe.back(in: .home)
        probe.openGameHistory()
        probe.answer(90_004)
        XCTAssertEqual(probe.shows(.home), .screen(.gameHistory))
    }

    /// A fetched game that comes as its tab is left waits until the tab has
    /// gone. If the person is back before the window looks again, the tab's
    /// list appears again and fetches nothing: its game has come already.
    @MainActor
    func testAGameThatWaitsForItsTabToGoIsFetchedOnce() {
        for tab in [RootView.home, .publicGames] {
            let probe = NavigationProbe()
            var looks: [() -> Void] = []
            probe.window.looksAgain = { looks.append($0) }
            let stack = probe.window.stack(for: tab)
            let host = UUID()
            probe.link(to: 90_015, in: tab)
            stack.hostAppeared(host, inSelectedTab: true)
            probe.select(.profile)
            stack.tabChanged(for: host, isSelected: false)
            probe.answer(90_015)
            XCTAssertEqual(probe.shows(tab), .root, "\(tab) is still on screen, on its way out")

            stack.hostDisappeared(host)
            probe.select(tab)
            XCTAssertEqual(probe.loads(of: 90_015), 1, "\(tab)'s game has come already")
            probe.fail(90_015)
            looks.forEach { $0() }
            XCTAssertEqual(probe.shows(tab), .game(90_015))
        }
    }

    /// Two fetches of one open: once one has brought the game, which waits
    /// for its tab to go, the failure of the other takes nothing away, though
    /// Public games' list then asks the window to end the open.
    @MainActor
    func testASecondFetchThatFailsTakesNoGameAway() throws {
        let (probe, open, tabGoes) = try leave(.publicGames, whileFetchingTwice: 90_016)
        probe.answer(90_016)
        probe.window.clearPendingGameOpen(id: open.id)
        tabGoes()
        XCTAssertEqual(probe.shows(.publicGames), .game(90_016))

        let other = NavigationProbe()
        other.link(to: 90_018, in: .publicGames)
        other.fail(90_018)
        XCTAssertNil(other.window.pendingGameOpen, "With no game, the open ends as its fetch fails")
    }

    /// Two fetches of one open: Home's alert says that one has failed. As the
    /// other brings the game after all, the alert goes, and the game shows
    /// once Home has gone, even if the alert closes before Home hears of the
    /// game, and so asks the window to end the open.
    @MainActor
    func testHomesAlertGoesAsTheGameComesAfterAll() throws {
        let (probe, open, tabGoes) = try leave(.home, whileFetchingTwice: 90_017)
        probe.fail(90_017)
        XCTAssertEqual(probe.homesAlert, open.id)
        probe.window.finishGameOpen(open, with: NavigationProbe.game(90_017))
        probe.window.clearPendingGameOpen(id: open.id)
        probe.settleViews()
        XCTAssertNil(probe.homesAlert)
        tabGoes()
        XCTAssertEqual(probe.shows(.home), .game(90_017))
    }

    /// `tab` is being left while a link's game is fetched twice, by the old
    /// views of its list and by new ones, as in a window that comes back.
    /// The probe answers for the new ones, and the test for the old. Returns
    /// what lets the tab go from the screen, as the window then sees.
    @MainActor
    private func leave(
        _ tab: RootView, whileFetchingTwice gameID: Int
    ) throws -> (probe: NavigationProbe, open: PendingGameOpen, tabGoes: () -> Void) {
        let probe = NavigationProbe()
        var looks: [() -> Void] = []
        probe.window.looksAgain = { looks.append($0) }
        let stack = probe.window.stack(for: tab)
        let host = UUID()
        probe.link(to: gameID, in: tab)
        let open = try XCTUnwrap(probe.window.pendingGameOpen)
        probe.buildViewsAgain(of: tab)
        XCTAssertEqual(probe.loads(of: gameID), 2, "The old views' fetch and the new views'")
        stack.hostAppeared(host, inSelectedTab: true)
        probe.select(.profile)
        stack.tabChanged(for: host, isSelected: false)
        return (probe, open, {
            stack.hostDisappeared(host)
            looks.forEach { $0() }
        })
    }

    // MARK: Back and UIKit's pops (78c14b84, 6ff030bb)

    /// Back from Home's game leaves no record of it, so Home's list,
    /// appearing again, cannot bring the game back (78c14b84). Since step
    /// 1.4 the only record is the stack's pages, and this checks that Back
    /// takes the game's page away; before, it was Home's slot, which the
    /// probe's own binding cleared.
    @MainActor
    func testBackLeavesNoOtherRecordOfTheGame() {
        let probe = NavigationProbe()
        probe.pick(90_005)
        XCTAssertEqual(probe.shows(.home), .game(90_005))
        probe.back(in: .home)
        XCTAssertEqual(probe.shows(.home), .root)
        XCTAssertFalse(probe.remembers(90_005, in: .home), "Back leaves no record of the game")
        probe.select(.publicGames)
        probe.select(.home)
        XCTAssertEqual(probe.shows(.home), .root, "Home's list, appearing again, does not bring the game back")
    }

    /// UIKit's pop to the root, as the person chooses the tab already
    /// selected, is final: the game it took away can be opened again
    /// (6ff030bb, the Duo's sidebar). Held since step 1.4: no slot and no
    /// binding puts the game's route back after the pop.
    @MainActor
    func testUIKitsPopOnReselectingATabIsFinal() {
        let probe = NavigationProbe()
        probe.pick(90_006)
        probe.popToRoot(in: .home)
        XCTAssertEqual(probe.shows(.home), .root)
        probe.pick(90_006)
        XCTAssertEqual(probe.shows(.home), .game(90_006))
    }

    // MARK: Opens with no views (5ececf64, 9e5235c6)

    /// A game opened in Home shows though no view of Home's has been built:
    /// the window opens it, not Home's list.
    @MainActor
    func testAnOpenForHomeShowsWithNoHomeViews() {
        failsUntil("2.1", because: """
            only Home's list takes up a game opened in Home (HomeView), and a link's game has no page while \
            it is fetched (NavigationService.handle(route:), in startGameOpen)
            """)
        let probe = NavigationProbe(viewsOf: Set(RootView.allCases).subtracting([.home]))
        probe.link(to: 90_007)
        XCTAssertEqual(probe.loads(of: 90_007), 1, "The game is fetched, with Home's views or without")
        XCTAssertEqual(probe.shows(.home), .loading(90_007))
        probe.answer(90_007)
        XCTAssertEqual(probe.shows(.home), .game(90_007))
    }

    /// A game opened in Public games shows though no view of Public games'
    /// has been built.
    @MainActor
    func testAnOpenForPublicGamesShowsWithNoPublicGamesViews() {
        failsUntil("2.1", because: """
            only Public games' list takes up a game opened there (PublicGamesList), and a link's game has no \
            page while it is fetched (NavigationService.handle(route:), in startGameOpen)
            """)
        let probe = NavigationProbe(viewsOf: Set(RootView.allCases).subtracting([.publicGames]))
        probe.link(to: 90_008, in: .publicGames)
        XCTAssertEqual(probe.loads(of: 90_008), 1, "The game is fetched, with Public games' views or without")
        XCTAssertEqual(probe.shows(.publicGames), .loading(90_008))
        probe.answer(90_008)
        XCTAssertEqual(probe.shows(.publicGames), .game(90_008))
    }

    // MARK: Loads that outlive their views (c3e84ff4)

    /// A profile's game page loads its game once, though the page goes from
    /// the screen and appears again while it loads. Held since step 1.3:
    /// the load is the window's, and ends only with its page.
    @MainActor
    func testALoadSurvivesItsPageAppearingAgain() {
        let probe = NavigationProbe()
        probe.select(.profile)
        probe.openProfile(7, in: .profile)
        probe.pickOnAProfile(90_009, in: .profile)
        XCTAssertEqual(probe.shows(.profile), .loading(90_009))
        probe.select(.home)
        probe.select(.profile)
        XCTAssertEqual(probe.loads(of: 90_009), 1)
        probe.answer(90_009)
        XCTAssertEqual(probe.shows(.profile), .game(90_009))
    }

    /// A link's game is loaded once, though Home's views are built anew
    /// while it loads: the load is the window's, not a view's. The app
    /// builds Home's views anew only for a window that comes back, whose
    /// stacks start over, so this checks only who owns the load.
    @MainActor
    func testALinksLoadSurvivesHomesViewsBeingBuiltAgain() {
        failsUntil("2.1", because: "the load is a task of Home's view (HomeView), which a new view starts again")
        let probe = NavigationProbe()
        probe.link(to: 90_010)
        probe.buildViewsAgain(of: .home)
        XCTAssertEqual(probe.loads(of: 90_010), 1)
        probe.answer(90_010)
        XCTAssertEqual(probe.shows(.home), .game(90_010))
    }

    // MARK: Guards that hold already (58b372b7, 48d15cbc)

    /// Home's game under a profile is not on top, though no view of Home's
    /// is there to say so: a game opened over a covered window waits for
    /// the window to be cleared, and changes nothing in place (58b372b7,
    /// held since the window keeps each tab's stack).
    @MainActor
    func testHomesGameUnderAProfileWaitsWithoutHomesViews() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac runs every open at once (NavigationService.holdsInternal).")
        #else
        let probe = NavigationProbe(covered: true)
        probe.pick(90_011)
        probe.openProfile(7, in: .home)
        probe.dropViews(of: .home)
        probe.chip(to: 90_012)
        XCTAssertTrue(probe.anOpenWaits, "Not in place: the open waits for the window to be cleared")
        XCTAssertEqual(probe.shows(.home), .screen(.profile(playerID: 7, selectionID: nil)))
        probe.coverGoes()
        XCTAssertFalse(probe.anOpenWaits, "Nothing waits any more")
        XCTAssertEqual(probe.shows(.home), .game(90_012), "The open ran")
        #endif
    }

    /// A game the person picks on Home takes the place of a link's game
    /// still on its way, which never replaces the pick (48d15cbc).
    @MainActor
    func testALateAnswerCannotReplaceAPick() {
        let probe = NavigationProbe()
        probe.link(to: 90_013)
        probe.pick(90_014)
        probe.answer(90_013)
        XCTAssertEqual(probe.shows(.home), .game(90_014))
    }
}
