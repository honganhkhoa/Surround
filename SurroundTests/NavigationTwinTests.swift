import XCTest

/// The faults the navigation has had, each written once against the probe
/// (`NavigationProbe`) and kept as a guard. The game ids are ones no service
/// has.
final class NavigationTwinTests: XCTestCase {
    // MARK: Opens whose games must be fetched

    /// A link's game that must be fetched opens on its own page at once,
    /// wherever the person is, and says that it is loading. The link used to
    /// empty Home's stack, and Home's list showed meanwhile.
    @MainActor
    func testALinksGameThatMustBeFetchedShowsItsOwnPageAtOnce() {
        let probe = NavigationProbe()
        probe.openProfile(7, in: .home)
        probe.link(to: 90_001)
        XCTAssertEqual(probe.shows(.home), .loading(90_001))
        probe.answer(90_001)
        XCTAssertEqual(probe.shows(.home), .game(90_001))
    }

    /// A link's game that could not be fetched says so on its own page,
    /// and Back takes the page away for good. An alert of Home's list used to
    /// say it, from iOS 26 on only once that list was on screen.
    @MainActor
    func testAFailedOpenStaysOnItsPageAndGoesWithBack() {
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
    /// history fills only its own page, which went with Back. It used to
    /// take the place of every screen of Home's stack.
    @MainActor
    func testALateGameFillsOnlyItsOwnPage() {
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
        let probe = NavigationProbe()
        probe.accept(90_004)
        XCTAssertEqual(probe.shows(.home), .loading(90_004))
        probe.back(in: .home)
        probe.openGameHistory()
        probe.answer(90_004)
        XCTAssertEqual(probe.shows(.home), .screen(.gameHistory))
    }

    // MARK: Back and UIKit's pops (78c14b84, 6ff030bb)

    /// Back from Home's game leaves no record of it, so Home's list,
    /// appearing again, cannot bring the game back (78c14b84). The only
    /// record is the stack's pages, and Back takes the game's page away.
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
    /// (6ff030bb, the Duo's sidebar). No second record of the game puts its
    /// route back after the pop.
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

    /// A game opened in Home shows though no view of Home's has been built,
    /// as none is here: the window opens it, not Home's list.
    @MainActor
    func testAnOpenForHomeShowsWithNoHomeViews() {
        let probe = NavigationProbe()
        probe.link(to: 90_007)
        XCTAssertEqual(probe.loads(of: 90_007), 1, "The game is fetched, with Home's views or without")
        XCTAssertEqual(probe.shows(.home), .loading(90_007))
        probe.answer(90_007)
        XCTAssertEqual(probe.shows(.home), .game(90_007))
    }

    /// A game opened in Public games shows though no view of Public games'
    /// has been built, as none is here.
    @MainActor
    func testAnOpenForPublicGamesShowsWithNoPublicGamesViews() {
        let probe = NavigationProbe()
        probe.link(to: 90_008, in: .publicGames)
        XCTAssertEqual(probe.loads(of: 90_008), 1, "The game is fetched, with Public games' views or without")
        XCTAssertEqual(probe.shows(.publicGames), .loading(90_008))
        probe.answer(90_008)
        XCTAssertEqual(probe.shows(.publicGames), .game(90_008))
    }

    // MARK: Loads that outlive their views (c3e84ff4)

    /// A profile's game page loads its game once, though the page goes from
    /// the screen and appears again while it loads: the load is the
    /// window's, and ends only with its page.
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

    /// A page that could not get its game loads again as its tab is shown
    /// again, once each time, also when its load failed behind another tab:
    /// a game of a profile, and a link's on Home and in Public games. One
    /// that loads, or shows its game, starts nothing.
    @MainActor
    func testAFailedPageLoadsAgainAsItsTabIsShownAgain() {
        let pages: [(tab: RootView, other: RootView, gameID: Int)] = [
            (.profile, .home, 90_020), (.home, .publicGames, 90_021), (.publicGames, .home, 90_022)]
        for (tab, other, gameID) in pages {
            let probe = NavigationProbe(), host = UUID()
            func comesBack() {
                probe.leavesFor(other, from: tab, drawnBy: host)
                probe.select(tab)
                probe.tabAppears(tab, drawnBy: host)
            }
            probe.select(tab)
            probe.tabAppears(tab, drawnBy: host)
            if tab == .profile {
                probe.openProfile(7, in: tab)
                probe.pickOnAProfile(gameID, in: tab)
            } else {
                probe.link(to: gameID, in: tab)
            }

            probe.leavesFor(other, from: tab, drawnBy: host)
            probe.fail(gameID)
            XCTAssertEqual(probe.shows(tab), .failed(gameID), "The load failed behind another tab")
            XCTAssertEqual(probe.loads(of: gameID), 1)
            probe.select(tab)
            probe.tabAppears(tab, drawnBy: host)
            XCTAssertEqual(probe.shows(tab), .loading(gameID), "The page loads again as its tab is shown")
            XCTAssertEqual(probe.loads(of: gameID), 2)

            comesBack()
            probe.tabAppears(tab, drawnBy: UUID())
            XCTAssertEqual(probe.loads(of: gameID), 2, "A page that loads starts no second load")
            probe.fail(gameID)
            XCTAssertEqual(probe.shows(tab), .failed(gameID), "The second load fails too")
            XCTAssertEqual(probe.loads(of: gameID), 2, "A failure starts no load by itself")
            comesBack()
            XCTAssertEqual(probe.loads(of: gameID), 3)
            probe.answer(gameID)
            XCTAssertEqual(probe.shows(tab), .game(gameID))
            comesBack()
            XCTAssertEqual(probe.loads(of: gameID), 3, "Nor does a page that shows its game")
        }
    }

    /// Where the app has the failed page's game by the time its tab is shown
    /// again, the page shows it with no load. And a failed link's page loads
    /// again as its window comes back with new views.
    @MainActor
    func testAFailedPageShowsTheAppsOwnCopyAndLoadsAgainInAWindowThatComesBack() {
        let probe = NavigationProbe(), host = UUID()
        probe.tabAppears(.home, drawnBy: host)
        probe.link(to: 90_023)
        probe.fail(90_023)
        probe.leavesFor(.publicGames, from: .home, drawnBy: host)
        probe.loads.atHand[90_023] = NavigationProbe.game(90_023)
        probe.select(.home)
        probe.tabAppears(.home, drawnBy: host)
        XCTAssertEqual(probe.shows(.home), .game(90_023))
        XCTAssertEqual(probe.loads(of: 90_023), 1)

        probe.link(to: 90_024)
        probe.fail(90_024)
        probe.windowCloses()
        XCTAssertEqual(probe.shows(.home), .failed(90_024), "Home's stack keeps the page")
        probe.tabAppears(.home, drawnBy: UUID())
        XCTAssertEqual(probe.shows(.home), .loading(90_024))
        XCTAssertEqual(probe.loads(of: 90_024), 2)
    }

    /// All messages shows the inbox, also where the window became narrow
    /// behind another tab. Messages hears of that only as its tab is shown,
    /// just before its stack is on screen, and brings no conversation over
    /// the inbox; the test has it hear just after too, which no run showed.
    /// The conversation beside the inbox still comes over it in a window that
    /// becomes narrow with Messages in front, and as the person chooses
    /// Messages after it did behind another tab, also where All messages was
    /// overtaken by another open.
    @MainActor
    func testAllMessagesShowsTheInboxInAWindowThatBecameNarrow() {
        let peer = OGSUser(username: "Peer", id: 5)
        for hearsFirst in [true, false] {
            let probe = NavigationProbe(), host = UUID()
            let messages = probe.window.stack(for: .privateMessages)
            probe.select(.privateMessages)
            probe.tabAppears(.privateMessages, drawnBy: host)
            messages.showMessagesColumns(true, peer: peer)
            probe.leavesFor(.home, from: .privateMessages, drawnBy: host)

            probe.window.openMessagesInbox()
            if hearsFirst { messages.showMessagesColumns(false, peer: peer) }
            probe.tabAppears(.privateMessages, drawnBy: host)
            if !hearsFirst { messages.showMessagesColumns(false, peer: peer) }
            XCTAssertEqual(probe.shows(.privateMessages), .root, "All messages shows the inbox")

            let inFront = expectation(description: "Messages has been in front for a moment")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { inFront.fulfill() }
            wait(for: [inFront], timeout: 10)
            XCTAssertEqual(probe.shows(.privateMessages), .root, "The inbox stays")
            for choosesAllMessages in [false, true] {
                if choosesAllMessages { probe.window.openMessagesInbox() }
                messages.showMessagesColumns(true, peer: peer)
                messages.showMessagesColumns(false, peer: peer)
                XCTAssertEqual(probe.shows(.privateMessages), .screen(.messagesConversation(peer.id)),
                               "The window became narrow with Messages in front, All messages chosen there: \(choosesAllMessages)")
            }

            // The person comes back by the tab; also after the in-game
            // control's game, or after a link that overtook All messages before
            // Messages was on screen.
            for before in ["nothing", "a game", "All messages and a link"] {
                messages.showMessagesColumns(true, peer: peer)
                probe.leavesFor(.home, from: .privateMessages, drawnBy: host)
                if before == "a game" { probe.chip(to: 90_025) }
                if before == "All messages and a link" { probe.window.openMessagesInbox(); probe.link(to: 90_026) }
                probe.select(.privateMessages)
                messages.showMessagesColumns(false, peer: peer)
                probe.tabAppears(.privateMessages, drawnBy: host)
                XCTAssertEqual(probe.shows(.privateMessages), .screen(.messagesConversation(peer.id)),
                               "The person chose Messages after \(before)")
            }
        }
    }

    /// A link's game is loaded once, though its window closes while it loads
    /// and comes back with new views: the load is the page's, which Home's
    /// stack keeps as it starts over. It used to be a task of Home's view,
    /// which a new view started again.
    @MainActor
    func testALinksLoadSurvivesItsWindowClosing() {
        let probe = NavigationProbe()
        probe.link(to: 90_010)
        probe.windowCloses()
        XCTAssertEqual(probe.shows(.home), .loading(90_010))
        XCTAssertEqual(probe.loads(of: 90_010), 1)
        probe.answer(90_010)
        XCTAssertEqual(probe.shows(.home), .game(90_010))
    }

    // MARK: Home's game under a profile, and a pick over a link's game (58b372b7, 48d15cbc)

    /// Home's game under a profile is not on top, though no view of Home's
    /// is there to say so: a game opened over a covered window waits for
    /// the window to be cleared, and changes nothing in place (58b372b7,
    /// held since the window keeps each tab's stack).
    @MainActor
    func testHomesGameUnderAProfileWaitsWithoutHomesViews() throws {
        let probe = NavigationProbe(covered: true)
        probe.pick(90_011)
        probe.openProfile(7, in: .home)
        probe.chip(to: 90_012)
        XCTAssertTrue(probe.anOpenWaits, "Not in place: the open waits for the window to be cleared")
        XCTAssertEqual(probe.shows(.home), .screen(.profile(playerID: 7, selectionID: nil)))
        probe.coverGoes()
        XCTAssertFalse(probe.anOpenWaits, "Nothing waits any more")
        XCTAssertEqual(probe.shows(.home), .game(90_012), "The open ran")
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
