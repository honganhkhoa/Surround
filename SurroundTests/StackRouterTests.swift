import Combine
import SwiftUI
import XCTest

final class StackRouterTests: XCTestCase {
    private typealias Router = StackRouter
    private typealias User = OGSUser
    private typealias Draft = ChallengeDraft

    private let viewerID = 100
    private var firstPlayer: User { User(username: "First player", id: 101) }
    private var secondPlayer: User { User(username: "Second player", id: 102) }

    func testOnlyTheOriginatingChallengeSheetDismissesOnConfirmation() throws {
        var home = HomeViewParameters()
        home.showingNewGameView = true
        let first = try XCTUnwrap(home.newGamePresentation)
        home.showingNewGameView = true
        XCTAssertEqual(home.newGamePresentation, first)
        home.showingNewGameView = false
        home.showingNewGameView = true
        let second = try XCTUnwrap(home.newGamePresentation)
        home.dismissGameSetup(first)
        XCTAssertEqual(home.newGamePresentation, second)

        var other = HomeViewParameters()
        other.showingPreferredSettings = true
        let settings = try XCTUnwrap(other.preferredSettingsPresentation)
        other.dismissGameSetup(second)
        XCTAssertEqual(other.preferredSettingsPresentation, settings)
        other.showingPreferredSettings = false
        other.showingPreferredSettings = true
        let reopened = try XCTUnwrap(other.preferredSettingsPresentation)
        other.dismissGameSetup(settings)
        other.dismissGameSetup(nil)
        XCTAssertEqual(other.preferredSettingsPresentation, reopened)
        home.dismissGameSetup(second)
        other.dismissGameSetup(reopened)
        XCTAssertFalse(home.showingNewGameView)
        XCTAssertFalse(other.showingPreferredSettings)
    }

    func testGameTurnCycleFollowsHomeOrderWithoutRepeats() {
        func check(_ waiting: [Int], from current: Int?, next: Int?, previous: Int?,
                   line: UInt = #line) {
            let cycle = GameTurnCycle(waiting: waiting, current: current)
            XCTAssertEqual(cycle.next, next, line: line)
            XCTAssertEqual(cycle.previous, previous, line: line)
        }
        check([], from: nil, next: nil, previous: nil)
        check([-1, 0, 11], from: nil, next: 11, previous: 11)
        check([11, 11], from: 11, next: nil, previous: nil)
        let ids = [11, 22, 11, 33, 22]
        check(ids, from: nil, next: 11, previous: 33)
        check(ids, from: 44, next: 11, previous: 33)
        check(ids, from: 11, next: 22, previous: 33)
        check(ids, from: 22, next: 33, previous: 11)
        check(ids, from: 33, next: 11, previous: 22)
    }

    @MainActor
    func testBackCommandCannotPopAnotherTabOrAnotherDestination() {
        let nav = NavigationService()
        let home = nav.stack(for: .home)
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(41))
        nav.visitTurn(game)
        nav.chooseWindowDestination(.publicGames)
        nav.goBack(from: .homeGame, in: .home)
        XCTAssertEqual(home.path, [.homeGame])
        nav.chooseWindowDestination(.home)
        home.openProfile(playerID: 101)
        let path = home.path
        XCTAssertEqual(path.count, 2)
        nav.goBack(from: .homeGame, in: .home)
        XCTAssertEqual(home.path, path)
        if let profile = path.last { nav.goBack(from: profile, in: .home) }
        XCTAssertEqual(home.path, [.homeGame])
        nav.goBack(from: .homeGame, in: .home)
        XCTAssertTrue(home.path.isEmpty)
    }

    @MainActor
    func testTurnCycleCannotReplaceAStagedStoneUnderAProfileOrOnAnotherTab() throws {
        let nav = NavigationService(), other = NavigationService()
        let home = nav.stack(for: .home)
        let first = NavigationProbe.game(41), next = NavigationProbe.game(42)
        nav.visitTurn(first)
        let ticket = try XCTUnwrap(home.pages[.homeGame]?.ticket)
        let owner = UUID(), replacement = UUID()
        home.reportGameEdit(.init(ticket: ticket, kind: .stone), owner: owner)
        home.openProfile(playerID: 101)
        let path = home.path
        nav.visitTurn(next)
        XCTAssertEqual(home.path, path)
        nav.select(.publicGames)
        nav.visitTurn(next)
        XCTAssertEqual(nav.rootView, .publicGames)
        XCTAssertEqual(home.pages[.homeGame]?.ticket, ticket)
        other.visitTurn(next)
        XCTAssertEqual(other.stack(for: .home).pages[.homeGame]?.gameID, 42)

        home.reportGameEdit(.init(ticket: ticket, kind: .stone), owner: replacement)
        home.reportGameEdit(nil, owner: owner)
        XCTAssertTrue(home.hasStagedStone)
        home.reportGameEdit(nil, owner: replacement)
        nav.visitTurn(next)
        XCTAssertEqual(nav.rootView, .home)
        XCTAssertEqual(home.pages[.homeGame]?.gameID, 42)
    }

    @MainActor
    func testTurnCycleKeepsAStudyHiddenOnHomeUntilItsBoardIsInFront() throws {
        let nav = NavigationService(), home = nav.stack(for: .home)
        nav.visitTurn(NavigationProbe.game(41))
        let ticket = try XCTUnwrap(home.pages[.homeGame]?.ticket)
        let next = NavigationProbe.game(42)
        home.reportGameEdit(.init(ticket: ticket, kind: .study), owner: UUID())
        XCTAssertTrue(nav.canCycleTurns, "A visible study still offers the usual game switch")

        nav.select(.publicGames)
        XCTAssertFalse(nav.offersTurnCycle)
        nav.visitTurn(next)
        XCTAssertEqual(nav.rootView, .publicGames)
        XCTAssertEqual(home.pages[.homeGame]?.ticket, ticket)

        nav.select(.home)
        home.openProfile(playerID: 101)
        let top = try XCTUnwrap(home.path.last)
        nav.visitTurn(next)
        XCTAssertEqual(home.path.last, top)
        XCTAssertEqual(home.pages[.homeGame]?.ticket, ticket)
        nav.goBack(from: top, in: .home)
        XCTAssertTrue(nav.canCycleTurns)
        nav.visitTurn(next)
        XCTAssertEqual(home.pages[.homeGame]?.gameID, 42)
        XCTAssertFalse(nav.hasWorkToPreserve)
    }

    @MainActor
    func testTurnCycleKeepsAHomeChallengeDraftUnderTheOpponentPicker() throws {
        let nav = NavigationService(), home = nav.stack(for: .home)
        let next = NavigationProbe.game(42)
        nav.showHomeGame(NavigationProbe.game(41))
        home.openProfile(firstPlayer)
        home.openChallenge(for: firstPlayer)
        let draft = try XCTUnwrap(home.drafts.values.first)
        edit(draft)
        home.openOpponentPicker(for: draft)
        let path = home.path
        XCTAssertFalse(nav.offersTurnCycle)
        nav.visitTurn(next)
        XCTAssertEqual(home.path, path)
        nav.select(.publicGames)
        nav.visitTurn(next)
        XCTAssertEqual(nav.rootView, .publicGames)
        XCTAssertEqual(home.pages[.homeGame]?.gameID, 41)
        XCTAssertTrue(home.drafts[draft.id] === draft)
        assertEditsRetained(draft)

        let other = nav.stack(for: .publicGames)
        other.openChallenge(for: secondPlayer)
        let otherDraft = try XCTUnwrap(other.drafts.values.first)
        home.remove(.challenge(draft.id))
        XCTAssertTrue(nav.canCycleTurns)
        nav.visitTurn(next)
        XCTAssertEqual(home.pages[.homeGame]?.gameID, 42)
        XCTAssertTrue(other.drafts[otherDraft.id] === otherDraft)
    }

    @MainActor
    func testPoppingReplacingAndDisconnectingReleaseTurnProtection() throws {
        let nav = NavigationService()
        let home = nav.stack(for: .home)
        let board = NavigationProbe.game(41), owner = UUID()
        nav.showHomeGame(board)
        let old = try XCTUnwrap(home.pages[.homeGame]?.ticket)
        home.reportGameEdit(.init(ticket: old, kind: .stone), owner: owner)
        nav.showHomeGame(NavigationProbe.game(42))
        XCTAssertFalse(home.hasStagedStone)
        home.reportGameEdit(.init(ticket: old, kind: .stone), owner: owner)
        XCTAssertFalse(home.hasStagedStone, "A disappearing view cannot protect a new page")
        home.reportGameEdit(.init(ticket: try XCTUnwrap(home.pages[.homeGame]?.ticket), kind: .stone), owner: owner)
        XCTAssertTrue(home.hasStagedStone)
        nav.goBack(from: .homeGame, in: .home)
        XCTAssertFalse(home.hasStagedStone)
        nav.showHomeGame(board)
        home.reportGameEdit(.init(ticket: try XCTUnwrap(home.pages[.homeGame]?.ticket), kind: .stone), owner: owner)
        XCTAssertTrue(home.hasStagedStone)
        nav.windowClosed()
        XCTAssertFalse(home.hasStagedStone)
        XCTAssertTrue(home.pages[.homeGame]?.game === board)
    }

    @MainActor
    func testNextTurnReusesHomeGameAndPreservesOtherTabsAndWindows() {
        let nav = NavigationService()
        let other = NavigationService()
        let home = nav.stack(for: .home)
        let messages = nav.stack(for: .privateMessages)
        let first = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(41))
        let next = Game(width: 9, height: 9, blackName: "Black", whiteName: "White", gameId: .OGS(42))
        nav.chooseWindowDestination(.privateMessages)
        messages.push(.conversation(101))
        other.showHomeGame(next)
        nav.visitTurn(first)
        XCTAssertEqual(nav.rootView, .home)
        XCTAssertEqual(home.path, [.homeGame])
        XCTAssertEqual(home.pages[.homeGame]?.gameID, 41)
        XCTAssertEqual(other.stack(for: .home).pages[.homeGame]?.gameID, 42)
        nav.visitTurn(next)
        XCTAssertEqual(home.path, [.homeGame])
        XCTAssertEqual(home.pages[.homeGame]?.gameID, 42)
        XCTAssertEqual(messages.path, [.conversation(101)])
        XCTAssertEqual(other.stack(for: .home).path, [.homeGame])
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    func testMacStoreBelongsToTheWindowAndYieldsToADeepLink() throws {
        let nav = NavigationService()
        let other = NavigationService()
        nav.home.showingNewGameView = true
        nav.showMacStore(.support)
        XCTAssertNil(nav.macStore)
        nav.home.showingNewGameView = false
        nav.showMacStore(.themes)
        other.showMacStore(.support)
        nav.showMacStore(.theme(.frostPine))
        XCTAssertEqual(nav.macStore, .themes)
        nav.handle(route: try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 42)))
        XCTAssertNil(nav.macStore)
        XCTAssertEqual(nav.pendingGameOpen?.ogsGameID, 42)
        XCTAssertEqual(other.macStore, .support)
        other.windowClosed()
        XCTAssertNil(other.macStore)
    }

    @MainActor
    func testMacDemoReturnsToItsOpeningTabWithoutReplacingTheSession() {
        let nav = NavigationService()
        let home = nav.stack(for: .home)
        home.openProfile(firstPlayer)
        let original = home.path
        let session = NSObject()
        nav.demoGames.open(session)
        nav.updateMacDemoRoute()
        nav.updateMacDemoRoute()
        XCTAssertEqual(home.path, original + [.macDemo])
        XCTAssertTrue(home.pages.isEmpty)
        XCTAssertFalse(StackRoute.macDemo.drawsActivityBar)
        nav.select(.privateMessages)
        XCTAssertTrue(nav.returnToMacDemo())
        XCTAssertEqual(nav.rootView, .home)
        XCTAssertTrue(nav.demoGames.presentation === session)
        home.swiftUIWrites(original)
        XCTAssertEqual(home.path, original)
        XCTAssertNil(nav.demoGames.presentation)
        XCTAssertFalse(nav.returnToMacDemo())
        XCTAssertEqual(home.users[firstPlayer.id]?.username, firstPlayer.username)
    }

    @MainActor
    func testTurnCycleKeepsTheHomeDemoEvenFromAnotherTab() {
        let nav = NavigationService(), other = NavigationService()
        let home = nav.stack(for: .home)
        let board = NSObject(), next = NavigationProbe.game(42)
        nav.demoGames.open(board)
        nav.updateMacDemoRoute()
        XCTAssertFalse(nav.canCycleTurns)
        nav.visitTurn(next)
        XCTAssertTrue(nav.demoGames.presentation === board)
        nav.select(.publicGames)
        nav.visitTurn(next)
        XCTAssertEqual(nav.rootView, .publicGames)
        XCTAssertEqual(home.path, [.macDemo])
        XCTAssertTrue(nav.demoGames.presentation === board)
        other.visitTurn(next)
        XCTAssertEqual(other.stack(for: .home).pages[.homeGame]?.gameID, 42)
        XCTAssertTrue(nav.returnToMacDemo())
        nav.goBack(from: .macDemo, in: .home)
        XCTAssertTrue(nav.canCycleTurns)
        nav.visitTurn(next)
        XCTAssertEqual(home.pages[.homeGame]?.gameID, 42)
    }

    @MainActor
    func testATurnCanStillOpenWhenTheDemoLivesOnAnotherTab() {
        let nav = NavigationService()
        let board = NSObject()
        nav.select(.publicGames)
        nav.demoGames.open(board)
        nav.updateMacDemoRoute()
        XCTAssertTrue(nav.canCycleTurns)
        nav.visitTurn(NavigationProbe.game(42))
        XCTAssertEqual(nav.rootView, .home)
        XCTAssertEqual(nav.stack(for: .home).pages[.homeGame]?.gameID, 42)
        XCTAssertTrue(nav.returnToMacDemo())
        XCTAssertEqual(nav.rootView, .publicGames)
        XCTAssertTrue(nav.demoGames.presentation === board)
    }

    @MainActor
    func testMacLinkAndActivityOpenBothRetireAnOffscreenDemo() throws {
        for isLink in [true, false] {
            let nav = NavigationService()
            nav.select(.profile)
            let stack = nav.stack(for: .profile)
            nav.demoGames.open(NSObject())
            nav.updateMacDemoRoute()
            XCTAssertEqual(stack.path, [.macDemo])
            nav.select(.home)
            let route = try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 42))
            if isLink { nav.handle(route: route) } else { nav.requestGameOpen(route) }
            XCTAssertEqual(nav.rootView, .publicGames)
            XCTAssertEqual(nav.pendingGameOpen?.ogsGameID, 42)
            XCTAssertNil(nav.demoGames.presentation)
            XCTAssertTrue(stack.path.isEmpty)
            XCTAssertFalse(nav.returnToMacDemo())
        }
    }

    @MainActor
    func testMacDemoIsLocalToItsWindowAndEndsWithIt() {
        let window = NavigationService()
        let second = NavigationService()
        let other = NSObject()
        window.demoGames.open(NSObject())
        second.demoGames.open(other)
        window.updateMacDemoRoute()
        second.updateMacDemoRoute()
        window.windowClosed()
        XCTAssertNil(window.demoGames.presentation)
        XCTAssertTrue(window.stack(for: .home).path.isEmpty)
        XCTAssertTrue(second.demoGames.presentation === other)
        XCTAssertEqual(second.stack(for: .home).path, [.macDemo])
        let sheet = Router()
        sheet.present(.macDemo)
        sheet.presentMacDemo { XCTFail("A sheet may not own the demo") }
        XCTAssertTrue(sheet.path.isEmpty)
    }
    #endif

    /// A tab's stack outlives its views. While SwiftUI builds a tab again,
    /// as for a new account, the new view appears before the old one goes,
    /// and the stack stays active throughout: a game in it keeps its
    /// connection, which follows each change of `isActive`. Should the old
    /// view go first, the stack is inactive until the new one appears.
    func testAStackStaysActiveWhileAnyOfItsViewsIsOnScreen() {
        let router = Router(tab: .privateMessages)
        var published: [Bool] = []
        let subscription = router.$isActive.dropFirst().sink { published.append($0) }
        defer { subscription.cancel() }
        let first = UUID(), second = UUID(), third = UUID()
        router.hostAppeared(first, inSelectedTab: true)
        router.hostAppeared(second, inSelectedTab: true)
        router.hostDisappeared(first)
        XCTAssertEqual(published, [true], "The new view appeared before the old one went: active throughout")

        router.hostDisappeared(second)
        router.hostAppeared(third, inSelectedTab: true)
        XCTAssertEqual(published, [true, false, true], "The old view went first: inactive until the new one appeared")

        router.hostAppeared(third, inSelectedTab: true)
        router.hostDisappeared(third)
        XCTAssertEqual(published, [true, false, true, false], "A view counts once")
    }

    /// A tab's stack is active only while its tab is the selected one, and a
    /// view that is not on screen has no say in it.
    func testAStackIsActiveOnlyInTheSelectedTab() {
        let router = Router(tab: .home)
        let view = UUID()
        router.hostAppeared(view, inSelectedTab: false)
        XCTAssertFalse(router.isActive)
        router.tabChanged(for: view, isSelected: true)
        XCTAssertTrue(router.isActive)
        router.tabChanged(for: view, isSelected: false)
        XCTAssertFalse(router.isActive)

        router.hostDisappeared(view)
        router.tabChanged(for: view, isSelected: true)
        XCTAssertFalse(router.isActive, "The view is not on screen")
    }

    /// A tab's stack starts over as its window closes: it is then what a new
    /// stack is, as when each view owned its stack, but for its lists' games
    /// (`testATabsStackThatStartsOverKeepsItsListsGames`). It is not active
    /// any more, though the window's views can outlive it and never say that
    /// they left the screen. While the window is there, the stack keeps its
    /// screens, whichever of its views go.
    func testATabsStackStartsOverAsItsWindowCloses() {
        let router = Router(tab: .home)
        let old = UUID(), new = UUID()
        router.hostAppeared(old, inSelectedTab: true)
        var reports: [StackRoute?] = []
        router.reportTopRoute { reports.append($0) }
        router.push(.game(41))
        let link = PendingGameOpen(rootView: .home, ogsGameID: 42, clearsItsTab: true)
        router.clearTab(for: link)
        router.openProfile(firstPlayer)
        router.clearTab(for: link)
        XCTAssertEqual(router.path.count, 1, "An open clears its tab once")
        // The tab hid the tab bar while selected, then was left, and its
        // screens asked for something else: it follows the selected tab.
        let screen = UUID()
        router.setTabBarHidden(true, at: router.path.last, owner: screen)
        _ = router.hidesTabBar(tabIsSelected: true, selectedTabHidesTabBar: false)
        router.removeTabBarRequest(owner: screen)
        _ = router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: false)
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: true))

        router.hostDisappeared(old)
        XCTAssertEqual(router.path.count, 1, "The window is there, and keeps the tab's screens")
        router.hostAppeared(new, inSelectedTab: true)

        router.windowClosed()
        XCTAssertEqual(router.path, [], "The stack starts over")
        XCTAssertFalse(router.isActive, "Nothing is on screen in a window that has closed")
        router.tabChanged(for: new, isSelected: true)
        XCTAssertFalse(router.isActive, "A view that has outlived its window has no say")
        router.push(.game(43))
        XCTAssertEqual(reports, [nil, .game(41), nil, .profile(playerID: firstPlayer.id, selectionID: nil)],
                       "The old views' container hears nothing more")
        router.openProfile(firstPlayer)
        router.clearTab(for: link)
        XCTAssertEqual(router.path, [], "A new stack clears its tab for the same open")
        XCTAssertFalse(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: true),
                       "A new stack does not follow the selected tab")

        router.hostAppeared(UUID(), inSelectedTab: true)
        XCTAssertTrue(router.isActive, "The views of a window that comes back count")
    }

    /// A screen asks its stack for no tab bar until its state goes, and the
    /// state of a closed window's screens can stay. A stack that starts over
    /// forgets what they asked: its root has the tab bar, and over its list's
    /// game the game's new screen asks for itself.
    func testATabsStackThatStartsOverForgetsWhatItsScreensAskedOfTheTabBar() {
        let withProfilesGame = Router(tab: .home), withGame = Router(tab: .home)
        withProfilesGame.openProfile(firstPlayer)
        withProfilesGame.push(.game(41))
        withGame.push(.homeGame)
        let old = UUID(), new = UUID()
        withProfilesGame.setTabBarHidden(true, at: .game(41), owner: old)
        withGame.setTabBarHidden(true, at: .homeGame, owner: old)

        [withProfilesGame, withGame].forEach { $0.windowClosed() }

        XCTAssertEqual(withProfilesGame.path, [])
        XCTAssertFalse(withProfilesGame.screensHideTabBar, "The tab's root has the tab bar")
        XCTAssertEqual(withGame.path, [.homeGame])
        XCTAssertFalse(withGame.screensHideTabBar, "The game's old screen has no say")

        withGame.setTabBarHidden(true, at: .homeGame, owner: new)
        XCTAssertTrue(withGame.screensHideTabBar, "The game's new screen asks for itself")
        withGame.swiftUIWrites([])
        withGame.removeTabBarRequest(owner: new)
        XCTAssertFalse(withGame.screensHideTabBar, "Back brings the tab bar back")
        withGame.removeTabBarRequest(owner: old)
        XCTAssertFalse(withGame.screensHideTabBar, "The old screen's state goes last")
    }

    /// A tab's stack that starts over keeps its lists' own routes, with the
    /// pages they show: Home's game, or Game history and its game, and
    /// Public games' game. The window kept those games when each view owned
    /// its stack, and the views built again pushed them again.
    func testATabsStackThatStartsOverKeepsItsListsGames() {
        let withGame = Router(tab: .home), withHistory = Router(tab: .home), publicGames = Router(tab: .publicGames)
        withGame.push(.homeGame)
        withGame.openProfile(firstPlayer)
        withHistory.present(.gameHistory)
        withHistory.push(.historyGame)
        withHistory.openProfile(firstPlayer)
        publicGames.push(.publicGame)
        publicGames.openProfile(firstPlayer)
        let homesGame = withGame.pages[.homeGame]?.game

        [withGame, withHistory, publicGames].forEach { $0.windowClosed() }

        XCTAssertEqual(withGame.path, [.homeGame])
        XCTAssertNotNil(homesGame)
        XCTAssertTrue(withGame.pages[.homeGame]?.game === homesGame, "Home's game keeps its page")
        XCTAssertTrue(withGame.users.isEmpty, "The profile went")
        XCTAssertEqual(withHistory.path, [.gameHistory, .historyGame])
        XCTAssertNotNil(withHistory.pages[.historyGame]?.game)
        XCTAssertTrue(withHistory.users.isEmpty, "The profile went")
        XCTAssertEqual(publicGames.path, [.publicGame])
        XCTAssertNotNil(publicGames.pages[.publicGame]?.game)
    }

    func testSidebarOcclusionExcludesClosedNavigationChromeAndKeepsPhysicalEdges() {
        let physical = EdgeInsets(top: 24, leading: 20, bottom: 34, trailing: 12)
        let closed = EdgeInsets(top: 58, leading: 84, bottom: 34, trailing: 12)
        let open = EdgeInsets(top: 58, leading: 364, bottom: 34, trailing: 12)
        let metrics = AppSidebarInsets(current: open, closed: closed,
                                      physical: physical, sidebarVisible: true)

        XCTAssertEqual(metrics.occlusion, EdgeInsets(top: 0, leading: 280, bottom: 0, trailing: 0))
        XCTAssertEqual(metrics.physical, EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
        let collapsed = AppSidebarInsets(current: open, closed: closed,
                                        physical: physical, sidebarVisible: false)
        XCTAssertEqual(collapsed.occlusion, EdgeInsets())
        XCTAssertEqual(collapsed.physical, metrics.physical,
                       "Opening or closing navigation must not change the body's physical edge reservation.")
    }

    func testRightToLeftSidebarUsesLogicalLeadingEdgeWithoutLosingPhysicalInsets() {
        let metrics = AppSidebarInsets(
            current: .init(top: 0, leading: 320, bottom: 0, trailing: 12),
            closed: .init(top: 0, leading: 40, bottom: 0, trailing: 12),
            physical: AppSidebarInsets.horizontal(left: 12, right: 40, rightToLeft: true),
            sidebarVisible: true)

        XCTAssertEqual(metrics.occlusion.leading, 280)
        XCTAssertEqual(metrics.occlusion.trailing, 0)
        XCTAssertEqual(metrics.physical.leading, 40)
        XCTAssertEqual(metrics.physical.trailing, 12)
    }

    func testPortraitSidebarReclaimsAddedBottomChromeWithoutLosingClosedSafeArea() {
        let closed = EdgeInsets(top: 86, leading: 0, bottom: 20, trailing: 0)
        let open = EdgeInsets(top: 86, leading: 280, bottom: 64, trailing: 0)
        let metrics = AppSidebarInsets(current: open, closed: closed,
                                      physical: .init(), sidebarVisible: true)

        XCTAssertEqual(metrics.occlusion.top, 0, "The existing navigation header stays reserved.")
        XCTAssertEqual(metrics.occlusion.bottom, 44)
        XCTAssertEqual(open.bottom - metrics.occlusion.bottom, closed.bottom,
                       "Opening the drawer preserves the same vertical content viewport.")
        let hidden = AppSidebarInsets(current: open, closed: closed,
                                     physical: .init(), sidebarVisible: false)
        XCTAssertEqual(hidden.occlusion, EdgeInsets())
    }

    func testSwipeRevealedDrawerKeepsTheClosedSampleAndReclaimsItsInset() {
        // Landscape iPad Pro 13-inch on iPadOS 27, tab bar hidden.
        let closed = EdgeInsets(top: 32, leading: 0, bottom: 20, trailing: 0)
        let revealing = EdgeInsets(top: 32, leading: 0, bottom: 64, trailing: 0)

        XCTAssertTrue(AppSidebarInsets.revealsHiddenDrawer(
            current: revealing, closed: closed, physicalTop: 32, physicalBottom: 20))
        let metrics = AppSidebarInsets(current: revealing, closed: closed,
                                      physical: .init(), sidebarVisible: true)
        XCTAssertEqual(metrics.occlusion, EdgeInsets(top: 0, leading: 0, bottom: 44, trailing: 0))
        XCTAssertFalse(AppSidebarInsets.revealsHiddenDrawer(
            current: closed, closed: closed, physicalTop: 32, physicalBottom: 20))
        XCTAssertFalse(AppSidebarInsets.revealsHiddenDrawer(
            current: EdgeInsets(top: 32, leading: 0, bottom: 20.5, trailing: 0), closed: closed,
            physicalTop: 32, physicalBottom: 20), "Half a point is rounding, not a drawer.")
        XCTAssertFalse(AppSidebarInsets.revealsHiddenDrawer(
            current: revealing, closed: nil, physicalTop: 32, physicalBottom: 20),
                       "Without a closed sample, as while the tab bar hides, nothing is a drawer.")
    }

    func testZenStatusBarIsNotADrawerReveal() {
        let zen = EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0)
        let normal = EdgeInsets(top: 32, leading: 0, bottom: 20, trailing: 0)

        XCTAssertFalse(AppSidebarInsets.revealsHiddenDrawer(
            current: normal, closed: zen, physicalTop: 32, physicalBottom: 20),
                       "Leaving Zen returns the status bar to the physical edge too.")
        XCTAssertFalse(AppSidebarInsets.revealsHiddenDrawer(
            current: zen, closed: normal, physicalTop: 0, physicalBottom: 20))
    }

    func testSidebarTransitionCannotTurnReducedHostInsetsIntoNegativeOcclusion() {
        let metrics = AppSidebarInsets(
            current: .init(top: 0, leading: 20, bottom: 0, trailing: 0),
            closed: .init(top: 0, leading: 84, bottom: 0, trailing: 12),
            physical: .init(top: 0, leading: 20, bottom: 0, trailing: 0),
            sidebarVisible: true)

        XCTAssertEqual(metrics.occlusion, EdgeInsets())
        XCTAssertEqual(metrics.physical.leading, 20)
    }

    func testBiographyPlayerLinksLoadByIDAndKeepTheirSourceAboutForBack() {
        let router = Router()
        let profile = OGSPlayerProfile(user: firstPlayer, about: "A linked biography")
        router.openProfile(firstPlayer)
        router.openAbout(profile)
        router.openProfile(playerID: secondPlayer.id)

        XCTAssertEqual(router.path, [.profile(playerID: firstPlayer.id, selectionID: nil),
                                     .playerAbout(firstPlayer.id),
                                     .profile(playerID: secondPlayer.id, selectionID: nil)])
        XCTAssertNil(router.users[secondPlayer.id], "An ID-only link must not invent the player's name.")
        XCTAssertEqual(router.aboutProfilesByPlayer[firstPlayer.id]?.about, profile.about)

        router.back()
        XCTAssertEqual(router.path.last, .playerAbout(firstPlayer.id))
        XCTAssertEqual(router.aboutProfilesByPlayer[firstPlayer.id]?.about, profile.about)
        router.back()
        XCTAssertTrue(router.aboutProfilesByPlayer.isEmpty)
        XCTAssertEqual(router.users[firstPlayer.id]?.id, firstPlayer.id)
    }

    func testBiographyRoutesPreserveHistoryAcrossColumnsAndBack() {
        let router = Router()
        router.presentMessagesConversation(firstPlayer)
        router.openProfile(firstPlayer)
        router.openAbout(OGSPlayerProfile(user: firstPlayer, about: "Read more"))
        router.openProfile(playerID: secondPlayer.id)

        router.showMessagesColumns(true, peer: firstPlayer)
        XCTAssertEqual(router.path, [.profile(playerID: firstPlayer.id, selectionID: nil),
                                     .playerAbout(firstPlayer.id),
                                     .profile(playerID: secondPlayer.id, selectionID: nil)])
        router.showMessagesColumns(false, peer: firstPlayer)
        XCTAssertEqual(router.path.first, .messagesConversation(firstPlayer.id))
        router.returnTo(.messagesConversation(firstPlayer.id))

        XCTAssertTrue(router.aboutProfilesByPlayer.isEmpty)
        XCTAssertNil(router.users[secondPlayer.id])
    }

    func testBiographyGameIDLinkReusesOriginalGameAncestor() {
        let router = Router()
        let nav = NavigationService()
        let service = OGSService.previewInstance(user: firstPlayer)
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(123))
        router.push(.homeGame, showing: game)
        router.openProfile(firstPlayer)
        router.openAbout(OGSPlayerProfile(user: firstPlayer, about: "Original game"))

        router.openGame(gameID: 123, using: nav, service: service)

        XCTAssertEqual(router.path, [.homeGame])
        XCTAssertTrue(router.pages[.homeGame]?.game === game)
        XCTAssertEqual(Array(router.pages.keys), [.homeGame], "The link puts no page of its own")
        XCTAssertTrue(router.aboutProfilesByPlayer.isEmpty)
    }

    /// A biography's link to a game the app has shows it at once, and loads
    /// nothing.
    func testABiographysLinkToAGameAtHandLoadsNothing() {
        let router = Router()
        let nav = NavigationService()
        let loads = ControlledGameLoads()
        nav.gameLoader = loads.loader
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(123))
        let service = OGSService.previewInstance(user: firstPlayer, activeGames: [game])
        router.openAbout(OGSPlayerProfile(user: firstPlayer, about: "Game link"))
        router.openGame(gameID: 123, using: nav, service: service)
        XCTAssertEqual(router.path, [.playerAbout(firstPlayer.id), .game(123)])
        XCTAssertTrue(router.pages[.game(123)]?.game === game)
        XCTAssertEqual(loads.started, [])
    }

    /// A biography's link to a game the service has no copy of opens the
    /// game's page at once, and the window loads the game into it. Another
    /// game fails the page, which stays failed as a second link returns to
    /// it; Retry loads once more, a second link returns to the page, and
    /// Back ends its load, whose answer then changes nothing.
    func testUncachedBiographyGameRetainsAboutAndAcceptsOnlyItsOwnLoadedModel() throws {
        let router = Router()
        let nav = NavigationService()
        let loads = ControlledGameLoads()
        nav.gameLoader = loads.loader
        let service = OGSService.previewInstance(user: firstPlayer)
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(123))
        let wrongGame = Game(width: 9, height: 9, blackName: "Other Black", whiteName: "Other White", gameId: .OGS(124))
        router.openAbout(OGSPlayerProfile(user: firstPlayer, about: "Game link"))
        router.openGame(gameID: 123, using: nav, service: service)

        XCTAssertEqual(router.path, [.playerAbout(firstPlayer.id), .game(123)])
        XCTAssertEqual(form(of: router.pages[.game(123)]), "loading 123")
        XCTAssertEqual(loads.started, [123], "The window loads the game for its page")
        loads.answer(123, with: wrongGame)
        XCTAssertEqual(form(of: router.pages[.game(123)]), "failed 123", "Another game fills no page")
        router.openProfile(secondPlayer)
        router.openGame(gameID: 123, using: nav, service: service)
        XCTAssertEqual(router.path, [.playerAbout(firstPlayer.id), .game(123)], "A second link returns to the page")
        XCTAssertEqual(form(of: router.pages[.game(123)]), "failed 123", "which stays failed until Retry")
        XCTAssertEqual(loads.started, [123])
        nav.retryPage(at: .game(123), in: router)
        XCTAssertEqual(form(of: router.pages[.game(123)]), "loading 123")
        loads.answer(123, with: game)
        XCTAssertTrue(router.pages[.game(123)]?.game === game)
        XCTAssertEqual(loads.started, [123, 123], "Retry loads once more")
        router.openProfile(secondPlayer)
        router.openGame(gameID: 123, using: nav, service: service)
        XCTAssertEqual(router.path, [.playerAbout(firstPlayer.id), .game(123)])
        XCTAssertEqual(loads.started.count, 2, "The page already open is returned to, not loaded again")
        router.back()
        XCTAssertTrue(router.pages.isEmpty)
        router.openGame(gameID: 123, using: nav, service: service)
        let popped = try XCTUnwrap(router.pages[.game(123)]?.ticket)
        router.back()
        XCTAssertEqual(loads.cancelled, [123], "Back ends the page's load")
        XCTAssertFalse(router.fill(popped, with: game, by: .test), "A late answer fills no page")
        XCTAssertFalse(router.fail(popped, by: .test))
        router.updateShownGame(game, at: .game(123))
        XCTAssertTrue(router.pages.isEmpty, "A late response must not revive a popped game.")
        XCTAssertEqual(router.path, [.playerAbout(firstPlayer.id)])
        XCTAssertNotNil(router.aboutProfilesByPlayer[firstPlayer.id])
        router.back()
        XCTAssertTrue(router.aboutProfilesByPlayer.isEmpty)
    }

    /// A page that loads has one load: asked to load again, the window starts
    /// none, and the page keeps the load it has.
    func testAPageThatLoadsStartsNoSecondLoad() {
        let router = Router()
        let nav = NavigationService()
        let loads = ControlledGameLoads()
        nav.gameLoader = loads.loader
        let service = OGSService.previewInstance(user: firstPlayer)
        router.openAbout(OGSPlayerProfile(user: firstPlayer, about: "Game link"))
        router.openGame(gameID: 123, using: nav, service: service)
        nav.loadPage(at: .game(123), in: router)
        XCTAssertEqual(loads.started, [123])
        XCTAssertEqual(loads.cancelled, [], "The load under way goes on")
        loads.answer(123, with: Game(width: 19, height: 19, blackName: "Black", whiteName: "White",
                                     gameId: .OGS(123)))
        XCTAssertEqual(form(of: router.pages[.game(123)]), "game 123")
    }

    /// SwiftUI writes the path once its screens have changed, so the path
    /// takes whatever it writes, and the pages of the routes that went go with
    /// them. Should it ever write a game's route that has no page, the path
    /// still says what is on screen, and a game that opens there takes its
    /// place.
    func testThePathTakesWhatSwiftUIWrites() {
        let router = Router()
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(41))
        router.push(.homeGame, showing: game)
        router.openProfile(firstPlayer)
        router.back()
        XCTAssertEqual(router.path, [.homeGame])
        XCTAssertTrue(router.pages[.homeGame]?.game === game, "Back takes only the screen on top")
        // A value link pushes a screen that shows no game.
        router.swiftUIWrites([.homeGame, .waitingGames])
        XCTAssertEqual(router.path, [.homeGame, .waitingGames])
        router.backToRoot()
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.pages.isEmpty, "UIKit's own pop to the root takes the game's page too")

        router.swiftUIWrites([.homeGame])
        XCTAssertEqual(router.path, [.homeGame], "What is on screen, page or not")
        XCTAssertNil(router.pages[.homeGame])
        router.put(.shown(game), at: .homeGame, .alone, by: .test)
        XCTAssertEqual(router.path, [.homeGame])
        XCTAssertTrue(router.pages[.homeGame]?.game === game)
    }

    /// A load's answer fills only the page it was started for: not a later
    /// page at the same route, and nothing once the page shows its game.
    /// Game Detail's own copy of the same game replaces the one shown; a
    /// copy of another game changes nothing.
    func testAnAnswerFillsOnlyThePageItsLoadWasFor() throws {
        let router = Router()
        let nav = NavigationService()
        let service = OGSService.previewInstance(user: firstPlayer)
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(123))
        router.openProfile(firstPlayer)
        router.openGame(gameID: 123, using: nav, service: service)
        let first = try XCTUnwrap(router.pages[.game(123)]?.ticket)
        router.back()
        router.openGame(gameID: 123, using: nav, service: service)
        let second = try XCTUnwrap(router.pages[.game(123)]?.ticket)
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(router.fill(first, with: game, by: .test), "A page that went is not filled at its route again")
        XCTAssertFalse(router.fail(first, by: .test))
        XCTAssertEqual(form(of: router.pages[.game(123)]), "loading 123")
        XCTAssertTrue(router.fill(second, with: game, by: .test))
        XCTAssertFalse(router.fail(second, by: .test), "A page that shows its game keeps it")
        XCTAssertFalse(router.startPageAgain(at: .game(123), by: .test), "and is not loaded again")
        XCTAssertTrue(router.pages[.game(123)]?.game === game)

        let other = Game(width: 9, height: 9, blackName: "Other Black", whiteName: "Other White", gameId: .OGS(124))
        router.updateShownGame(other, at: .game(123))
        XCTAssertTrue(router.pages[.game(123)]?.game === game, "Another game's copy changes nothing")
        let copy = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(123))
        router.updateShownGame(copy, at: .game(123))
        XCTAssertTrue(router.pages[.game(123)]?.game === copy)
    }

    /// What a page shows, to compare in a test.
    private func form(of page: GamePage?) -> String {
        switch page?.content {
        case .loading(let id)?: "loading \(id)"
        case .failed(let id)?: "failed \(id)"
        case .shown(let game)?: "game \(game.ogsID ?? 0)"
        case nil: "no page"
        }
    }

    func testInvalidBiographyIDsLeaveNavigationUntouched() {
        let router = Router()
        let nav = NavigationService()
        let service = OGSService.previewInstance(user: firstPlayer)
        router.openAbout(OGSPlayerProfile(user: firstPlayer, about: "Biography"))
        for invalidID in [0, -1] {
            router.openProfile(playerID: invalidID)
            router.openGame(gameID: invalidID, using: nav, service: service)
        }
        XCTAssertEqual(router.path, [.playerAbout(firstPlayer.id)])
        XCTAssertTrue(router.pages.isEmpty)
        XCTAssertEqual(router.aboutProfilesByPlayer[firstPlayer.id]?.about, "Biography")
    }

    func testProfileGameReturnsToExistingGameAndPreservesItsModel() throws {
        let router = Router()
        let nav = NavigationService()
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(123))
        router.push(.homeGame, showing: game)
        router.openProfile(firstPlayer)
        router.openHistory(for: firstPlayer)
        router.openGame(game, using: nav)
        XCTAssertEqual(router.path, [.homeGame])
        XCTAssertTrue(router.pages[.homeGame]?.game === game)
        XCTAssertEqual(Array(router.pages.keys), [.homeGame], "The pick puts no page of its own")
        XCTAssertTrue(router.users.isEmpty)
    }

    func testNestedProfileGameRoutesReuseAndReleaseTheirState() {
        let router = Router()
        let nav = NavigationService()
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(123))
        router.openProfile(firstPlayer)
        router.openGame(game, using: nav)
        router.openProfile(secondPlayer)
        router.openHistory(for: secondPlayer, opponentID: firstPlayer.id)
        router.openGame(game, using: nav)
        XCTAssertEqual(router.path, [.profile(playerID: firstPlayer.id, selectionID: nil), .game(123)])
        XCTAssertTrue(router.pages[.game(123)]?.game === game)
        XCTAssertNil(router.users[secondPlayer.id])
        router.back()
        XCTAssertTrue(router.pages.isEmpty)
    }

    @MainActor
    func testGameWindowProfileKeepsTheOriginalBoardAndBackTargetsItsOwnStack() throws {
        let nav = NavigationService(gameWindow: .game(123))
        let router = Router()
        let host = UUID()
        nav.hostAppeared(host, of: router, inSelectedTab: true)
        let service = OGSService.previewInstance(user: firstPlayer)
        let other = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(124))
        var opened: [(Int, Game?)] = []
        router.openRelatedGame = { opened.append(($0, $1)) }
        router.openProfile(firstPlayer)
        let profile = try XCTUnwrap(router.path.last)
        router.openHistory(for: firstPlayer)
        let history = try XCTUnwrap(router.path.last)
        router.openGame(other, using: nav)
        router.openGame(gameID: 125, using: nav, service: service)
        XCTAssertEqual(opened.map(\.0), [124, 125])
        XCTAssertIdentical(opened.first?.1, other)
        XCTAssertNil(opened.last?.1)
        XCTAssertEqual(router.path, [profile, history])
        XCTAssertTrue(router.pages.isEmpty)

        let anotherWindow = NavigationService(gameWindow: .game(126))
        anotherWindow.goBack(from: history, in: .home, gameStack: router)
        nav.goBack(from: profile, in: .home, gameStack: router)
        XCTAssertEqual(router.path, [profile, history])
        nav.goBack(from: history, in: .home, gameStack: router)
        XCTAssertEqual(router.path, [profile])
        router.openGame(gameID: 123, using: nav, service: service)
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertEqual(opened.count, 2)
        router.hostDisappeared(host)
        router.openGame(other, using: nav)
        XCTAssertEqual(opened.count, 2)
    }

    func testAStackWhoseGamesOpenElsewherePushesNoGame() {
        let router = Router()
        let nav = NavigationService()
        let service = OGSService.previewInstance(user: firstPlayer)
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(123))
        var opened = [(Int, Game?)]()
        router.gameOpenOverride = { opened.append(($0, $1)) }
        router.openProfile(firstPlayer)
        router.openGame(game, using: nav)
        router.openAbout(OGSPlayerProfile(user: firstPlayer, about: "Game link"))
        router.openGame(gameID: 124, using: nav, service: service)
        router.openGame(gameID: 0, using: nav, service: service)

        XCTAssertEqual(opened.map(\.0), [123, 124], "Each game opens outside the stack; an invalid id opens nothing.")
        XCTAssertTrue(opened.first?.1 === game)
        XCTAssertNil(opened.last?.1)
        XCTAssertEqual(router.path, [.profile(playerID: firstPlayer.id, selectionID: nil), .playerAbout(firstPlayer.id)])
        XCTAssertTrue(router.pages.isEmpty)
    }

    func testAnActivityItemIsItsOwnRoute() {
        let router = Router()
        router.present(.activityItem("challenge-95002"))
        router.present(.activityItem("challenge-95002"))
        XCTAssertEqual(router.path, [.activityItem("challenge-95002")], "The same card is pushed once.")
        router.present(.activityItem("waiting-rengo-95301"))
        router.remove(.activityItem("waiting-rengo-95301"))
        XCTAssertEqual(router.path, [.activityItem("challenge-95002")])
        XCTAssertFalse(StackRoute.activityItem("challenge-95002").showsGameDetail)
    }

    func testAnActivityListLendsItsConnectionWhileItIsInTheStack() {
        let connection = ConnectionStatusSource(socketIsConnected: Just(true).eraseToAnyPublisher(),
                                                path: ConstantNetworkPath.satisfied, reconnect: {})
        // New game's Searching link pushes the list, and a conversation
        // pushed above it is Activity's.
        let newGame = Router()
        newGame.present(.waitingGames)
        newGame.setActivityList(connection, at: .waitingGames)
        newGame.openConversation(firstPlayer)
        XCTAssertIdentical(newGame.activityConnection, connection)
        newGame.backToRoot()
        XCTAssertNil(newGame.activityConnection, "The list closed with its route, though the window keeps the source.")
        newGame.openProfile(secondPlayer)
        newGame.openConversation(secondPlayer)
        XCTAssertNil(newGame.activityConnection, "A conversation from a challenger's profile later isn't Activity's.")
        newGame.setActivityList(connection, at: .waitingGames)
        XCTAssertNil(newGame.activityConnection, "A list whose route has left sets nothing.")

        // A list at its stack's root, as in the window's sheet, stays.
        let sheet = Router()
        sheet.setActivityList(connection, at: nil)
        sheet.present(.activityItem("challenge-95002"))
        sheet.backToRoot()
        XCTAssertIdentical(sheet.activityConnection, connection)
    }

    func testOnlyGamesAndConversationsDrawNoActivityBar() {
        let id = UUID()
        let noBar: [StackRoute] = [.homeGame, .historyGame, .publicGame, .game(26268404),
                                   .messagesConversation(765826), .conversation(765826)]
        let bar: [StackRoute] = [.gameHistory, .waitingGames, .playerHistory(playerID: 101, opponentID: nil),
                                 .playerActiveGames(101), .playerAbout(101), .profile(playerID: 101, selectionID: nil),
                                 .challenge(id), .opponentPicker(id), .activityItem("challenge-95002")]
        for route in noBar {
            XCTAssertFalse(route.drawsActivityBar, "\(route) hides the bar")
        }
        for route in bar {
            XCTAssertTrue(route.drawsActivityBar, "\(route) draws the bar")
        }
        // Every route that shows a game hides it, so a push never adds an
        // inset under a game.
        XCTAssertTrue((noBar + bar).filter(\.showsGameDetail).allSatisfy { !$0.drawsActivityBar })
    }

    func testProfileListsRetainOnlyTheirOwnPayloads() throws {
        let router = Router()
        let service = OGSService.previewInstance(user: firstPlayer)
        let games = try XCTUnwrap(service.profileActiveGames(from: .init(user: firstPlayer, activeGames: [])))
        router.openActiveGames(games, for: firstPlayer)
        router.openHistory(for: firstPlayer, opponentID: secondPlayer.id)
        router.openHistory(for: firstPlayer, opponentID: secondPlayer.id)
        XCTAssertEqual(router.path, [.playerActiveGames(firstPlayer.id),
                                    .playerHistory(playerID: firstPlayer.id, opponentID: secondPlayer.id)])
        XCTAssertTrue(router.activeGamesByPlayer[firstPlayer.id] === games)
        router.backToRoot()
        XCTAssertTrue(router.users.isEmpty)
        XCTAssertTrue(router.pages.isEmpty)
        XCTAssertTrue(router.activeGamesByPlayer.isEmpty)
    }

    func testMessageFromConversationProfileReturnsToExistingConversation() {
        let router = Router()
        router.openConversation(firstPlayer)
        router.openProfile(firstPlayer)
        router.openConversation(firstPlayer)

        XCTAssertEqual(router.path, [.conversation(firstPlayer.id)])
        XCTAssertEqual(router.users[firstPlayer.id]?.id, firstPlayer.id)
    }

    func testConversationAvatarReturnsToExistingProfileWithoutStacking() {
        let router = Router()
        router.present(.waitingGames)
        router.openProfile(firstPlayer)
        router.openConversation(firstPlayer)
        router.openProfile(firstPlayer)

        XCTAssertEqual(router.path, [.waitingGames, .profile(playerID: firstPlayer.id, selectionID: nil)])
        router.back()
        XCTAssertEqual(router.path, [.waitingGames])
        XCTAssertTrue(router.users.isEmpty)
    }

    func testCompactRootAndProfileMessageToSamePeerKeepDistinctBackDestinations() {
        let router = Router()
        let rootConversation = StackRoute.messagesConversation(firstPlayer.id)
        let profile = StackRoute.profile(playerID: firstPlayer.id, selectionID: nil)

        router.presentMessagesConversation(firstPlayer)
        router.openProfile(firstPlayer)
        router.openConversation(firstPlayer)

        XCTAssertEqual(router.path, [rootConversation, profile, .conversation(firstPlayer.id)])
        router.back()
        XCTAssertEqual(router.path, [rootConversation, profile],
                       "Profile's Message action must return to Profile, even for the root recipient.")

        router.back()
        XCTAssertEqual(router.path, [rootConversation])
        XCTAssertEqual(router.users[firstPlayer.id]?.id, firstPlayer.id)

        router.back()
        XCTAssertTrue(router.path.isEmpty, "Compact root Back must reveal the inbox.")
        XCTAssertTrue(router.users.isEmpty)
        router.presentMessagesConversation(firstPlayer)
        XCTAssertEqual(router.path, [rootConversation])
    }

    func testChangingToColumnsKeepsCoveredProfileAndChallenge() throws {
        let router = Router()
        router.presentMessagesConversation(firstPlayer)
        router.openProfile(secondPlayer)
        router.openChallenge(for: secondPlayer)
        let challengeDraft = try XCTUnwrap(router.drafts.values.first)
        edit(challengeDraft)

        router.showMessagesColumns(true, peer: firstPlayer)

        XCTAssertEqual(router.path, [
            .profile(playerID: secondPlayer.id, selectionID: nil), .challenge(challengeDraft.id),
        ])
        XCTAssertTrue(router.drafts[challengeDraft.id] === challengeDraft)
        assertEditsRetained(challengeDraft)
        XCTAssertEqual(router.users[secondPlayer.id]?.id, secondPlayer.id)
        XCTAssertNil(router.users[firstPlayer.id],
                     "The wide root owns its selected peer independently of the route cache.")
    }

    func testReturningToInboxAndSelectingAnotherCompactPeerShowsOnlyThatPeer() {
        let router = Router()
        router.presentMessagesConversation(firstPlayer)

        router.back()
        XCTAssertTrue(router.path.isEmpty)
        router.presentMessagesConversation(secondPlayer)
        XCTAssertEqual(router.path, [.messagesConversation(secondPlayer.id)])
        router.back()
        XCTAssertTrue(router.users.isEmpty)
        router.presentMessagesConversation(firstPlayer)
        XCTAssertEqual(router.path, [.messagesConversation(firstPlayer.id)])
    }

    func testMessagesFullHistoryBackPreservesOrigins() throws {
        let router = Router()
        router.presentMessagesConversation(firstPlayer)
        router.openProfile(secondPlayer)
        router.openChallenge(for: secondPlayer)
        let challengeDraft = try XCTUnwrap(router.drafts.values.first)
        edit(challengeDraft)
        let profile = StackRoute.profile(playerID: secondPlayer.id, selectionID: nil)

        XCTAssertEqual(router.path, [
            .messagesConversation(firstPlayer.id), profile, .challenge(challengeDraft.id),
        ])
        assertEditsRetained(challengeDraft)

        router.back()

        XCTAssertEqual(router.path, [.messagesConversation(firstPlayer.id), profile])
        XCTAssertNil(router.drafts[challengeDraft.id])
        XCTAssertEqual(router.users[secondPlayer.id]?.id, secondPlayer.id)

        router.back()

        XCTAssertEqual(router.path, [.messagesConversation(firstPlayer.id)])
        XCTAssertNil(router.users[secondPlayer.id])
        XCTAssertEqual(router.users[firstPlayer.id]?.id, firstPlayer.id)

        router.back()

        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.users.isEmpty)
    }

    func testWideRootProfileChallengeBackReturnsToInbox() throws {
        let router = Router()
        router.openProfile(firstPlayer)
        router.openChallenge(for: firstPlayer)
        let challengeDraft = try XCTUnwrap(router.drafts.values.first)
        edit(challengeDraft)
        let profile = StackRoute.profile(playerID: firstPlayer.id, selectionID: nil)

        XCTAssertEqual(router.path, [profile, .challenge(challengeDraft.id)])
        assertEditsRetained(challengeDraft)

        router.back()

        XCTAssertEqual(router.path, [profile])
        XCTAssertNil(router.drafts[challengeDraft.id])
        XCTAssertEqual(router.users[firstPlayer.id]?.id, firstPlayer.id)

        router.back()

        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.users.isEmpty)
    }

    func testRepeatedPoseChangesPreserveSamePeerProfileMessageAndChallengeSuffix() throws {
        let router = Router()
        router.presentMessagesConversation(firstPlayer)
        router.openProfile(firstPlayer)
        router.openConversation(firstPlayer)
        router.openChallenge(for: firstPlayer)
        let challengeDraft = try XCTUnwrap(router.drafts.values.first)
        edit(challengeDraft)
        let coveredRoutes: [StackRoute] = [
            .profile(playerID: firstPlayer.id, selectionID: nil),
            .conversation(firstPlayer.id), .challenge(challengeDraft.id),
        ]

        for usesColumns in [true, false, true, false] {
            router.showMessagesColumns(usesColumns, peer: firstPlayer)

            let compactRoot: [StackRoute] = usesColumns ? [] : [.messagesConversation(firstPlayer.id)]
            XCTAssertEqual(router.path, compactRoot + coveredRoutes,
                           "Only the compact root route may change while destinations cover Messages.")
            XCTAssertTrue(router.drafts[challengeDraft.id] === challengeDraft)
            assertEditsRetained(challengeDraft)
            XCTAssertEqual(router.users[firstPlayer.id]?.id, firstPlayer.id)
        }
    }

    func testPoseNormalizationWithoutRootPeerKeepsProfileMessageHistory() {
        let router = Router()
        router.openProfile(firstPlayer)
        router.openConversation(secondPlayer)
        let history = router.path

        router.showMessagesColumns(false, peer: nil)
        XCTAssertEqual(router.path, history)
        router.showMessagesColumns(true, peer: nil)
        XCTAssertEqual(router.path, history)
        XCTAssertEqual(Set(router.users.keys), [firstPlayer.id, secondPlayer.id])
    }

    private func pickerID(in router: Router) throws -> UUID {
        let id: UUID?
        if case .opponentPicker(let pickerID) = router.path.last { id = pickerID }
        else { id = nil }
        return try XCTUnwrap(id, "Expected the test setup to present an opponent picker")
    }

    private func edit(_ draft: Draft) {
        draft.gameName = "Preserved draft"
        draft.isRanked = false
        draft.isPrivate = true
        draft.boardWidth = 13
        draft.boardHeight = 13
        draft.timeControlSpeed = .correspondence
        draft.pauseOnWeekend = false
        draft.handicap = 3
        draft.automaticColor = false
        draft.yourColor = .white
        draft.rulesSet = .chinese
        draft.komi = 7.5
        draft.analysisDisabled = true
    }

    private func assertEditsRetained(_ draft: Draft, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(draft.gameName, "Preserved draft", file: file, line: line)
        XCTAssertFalse(draft.isRanked, file: file, line: line)
        XCTAssertTrue(draft.isPrivate, file: file, line: line)
        XCTAssertEqual(draft.boardWidth, 13, file: file, line: line)
        XCTAssertEqual(draft.boardHeight, 13, file: file, line: line)
        XCTAssertEqual(draft.timeControlSpeed, .correspondence, file: file, line: line)
        XCTAssertFalse(draft.pauseOnWeekend, file: file, line: line)
        XCTAssertEqual(draft.handicap, 3, file: file, line: line)
        XCTAssertFalse(draft.automaticColor, file: file, line: line)
        XCTAssertEqual(draft.yourColor, .white, file: file, line: line)
        XCTAssertEqual(draft.rulesSet, .chinese, file: file, line: line)
        XCTAssertEqual(draft.komi, 7.5, file: file, line: line)
        XCTAssertTrue(draft.analysisDisabled, file: file, line: line)
    }

    func testNestedChallengeReusesExistingDraftAndKeepsGameAncestor() throws {
        let router = Router()
        router.push(.homeGame)
        router.openProfile(firstPlayer)
        router.openChallenge(for: firstPlayer)
        let draft = try XCTUnwrap(router.drafts.values.first)
        edit(draft)
        router.openOpponentPicker(for: draft)
        let selectionID = try pickerID(in: router)
        router.openProfile(secondPlayer, selectionID: selectionID)

        router.openChallenge(for: secondPlayer)

        XCTAssertEqual(router.path, [
            .homeGame, .profile(playerID: firstPlayer.id, selectionID: nil), .challenge(draft.id),
        ])
        XCTAssertEqual(router.drafts.count, 1)
        XCTAssertTrue(router.drafts[draft.id] === draft)
        XCTAssertEqual(draft.opponent?.id, secondPlayer.id)
        XCTAssertEqual(draft.challenge.challenged?.id, secondPlayer.id)
        XCTAssertFalse(draft.isOpen)
        XCTAssertTrue(router.selections.isEmpty)
        assertEditsRetained(draft)
    }

    func testRepeatedProfileSelectionsReturnToSameEditedDraft() throws {
        let router = Router()
        router.openChallenge(for: firstPlayer)
        let draft = try XCTUnwrap(router.drafts.values.first)
        edit(draft)

        for player in [secondPlayer, firstPlayer, secondPlayer] {
            router.openOpponentPicker(for: draft)
            let selectionID = try pickerID(in: router)
            router.openProfile(player, selectionID: selectionID)
            router.selectOpponent(player, selectionID: selectionID, viewerID: viewerID)

            XCTAssertEqual(router.path, [.challenge(draft.id)])
            XCTAssertTrue(router.drafts[draft.id] === draft)
            XCTAssertEqual(draft.opponent?.id, player.id)
            XCTAssertEqual(draft.challenge.challenged?.id, player.id)
            XCTAssertTrue(router.selections.isEmpty)
            assertEditsRetained(draft)
        }
    }

    func testRootDraftSurvivesPickerAndProfileSelectionWithoutCreatingAnotherChallenge() throws {
        let router = Router()
        let draft = Draft()
        edit(draft)
        router.openOpponentPicker(for: draft)
        let selectionID = try pickerID(in: router)
        router.openProfile(secondPlayer, selectionID: selectionID)

        router.selectOpponent(secondPlayer, selectionID: selectionID, viewerID: viewerID)

        XCTAssertTrue(router.path.isEmpty)
        XCTAssertEqual(draft.opponent?.id, secondPlayer.id)
        XCTAssertFalse(draft.isOpen)
        XCTAssertTrue(router.selections.isEmpty)
        assertEditsRetained(draft)
    }

    func testInspectingAndBackingOutOfSavedSettingsProfileDoesNotInvokeCallback() throws {
        let router = Router()
        var selectedIDs: [Int] = []
        router.openSavedSettingsOpponentPicker { selectedIDs.append($0.id) }
        let selectionID = try pickerID(in: router)
        router.openProfile(firstPlayer, selectionID: selectionID)
        XCTAssertTrue(selectedIDs.isEmpty)

        router.remove(.profile(playerID: firstPlayer.id, selectionID: selectionID))
        XCTAssertEqual(router.path, [.opponentPicker(selectionID)])
        XCTAssertNotNil(router.selections[selectionID])
        XCTAssertTrue(selectedIDs.isEmpty)

        router.remove(.opponentPicker(selectionID))
        router.selectOpponent(firstPlayer, selectionID: selectionID, viewerID: viewerID)
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.selections.isEmpty)
        XCTAssertTrue(selectedIDs.isEmpty, "A stale selection must not submit a saved challenge.")
    }

    func testSavedSettingsSelectionConsumesCallbackBeforeReentryAndDuplicateTap() throws {
        let router = Router()
        var selectedIDs: [Int] = []
        var selectionID: UUID?
        router.openSavedSettingsOpponentPicker { [self] user in
            selectedIDs.append(user.id)
            XCTAssertTrue(router.path.isEmpty)
            XCTAssertTrue(router.selections.isEmpty)
            if let selectionID {
                router.selectOpponent(secondPlayer, selectionID: selectionID, viewerID: viewerID)
            }
        }
        let id = try pickerID(in: router)
        selectionID = id
        router.openProfile(firstPlayer, selectionID: id)

        router.selectOpponent(firstPlayer, selectionID: id, viewerID: viewerID)
        router.selectOpponent(secondPlayer, selectionID: id, viewerID: viewerID)

        XCTAssertEqual(selectedIDs, [firstPlayer.id])
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.drafts.isEmpty)
    }

    func testInvalidAndSelfSelectionKeepPickerAvailableWithoutCallingOut() throws {
        let router = Router()
        var callbacks = 0
        router.openSavedSettingsOpponentPicker { _ in callbacks += 1 }
        let id = try pickerID(in: router)
        for user in [User(username: "Invalid", id: 0), User(username: "Self", id: viewerID)] {
            router.selectOpponent(user, selectionID: id, viewerID: viewerID)
            XCTAssertEqual(router.path, [.opponentPicker(id)])
            XCTAssertNotNil(router.selections[id])
            XCTAssertEqual(callbacks, 0)
        }
        router.openProfile(firstPlayer, selectionID: UUID())
        XCTAssertEqual(router.path, [.opponentPicker(id)])
    }

    func testPoppingRoutesReleasesOnlyTheirOwnedDraftAndSelection() throws {
        let router = Router()
        router.openProfile(firstPlayer)
        router.openChallenge(for: firstPlayer)
        let draft = try XCTUnwrap(router.drafts.values.first)
        router.openOpponentPicker(for: draft)
        let id = try pickerID(in: router)
        router.openProfile(secondPlayer, selectionID: id)

        router.remove(.profile(playerID: secondPlayer.id, selectionID: id))
        XCTAssertTrue(router.drafts[draft.id] === draft)
        XCTAssertNotNil(router.selections[id])
        router.remove(.opponentPicker(id))
        XCTAssertTrue(router.drafts[draft.id] === draft)
        XCTAssertTrue(router.selections.isEmpty)
        router.remove(.challenge(draft.id))
        XCTAssertTrue(router.drafts.isEmpty)
        XCTAssertEqual(router.path, [.profile(playerID: firstPlayer.id, selectionID: nil)])
    }

    func testResetPreservesGameAncestorAndDiscardsProfileFlowState() throws {
        let router = Router()
        router.push(.homeGame)
        router.openProfile(firstPlayer)
        router.openChallenge(for: firstPlayer)
        let draft = try XCTUnwrap(router.drafts.values.first)
        router.openOpponentPicker(for: draft)
        let id = try pickerID(in: router)
        router.openProfile(secondPlayer, selectionID: id)

        router.reset(preserving: .homeGame)

        XCTAssertEqual(router.path, [.homeGame])
        XCTAssertTrue(router.users.isEmpty)
        XCTAssertTrue(router.drafts.isEmpty)
        XCTAssertTrue(router.selections.isEmpty)
        router.reset(preserving: .publicGame)
        XCTAssertTrue(router.path.isEmpty, "A missing preserved route should return to the stack root.")
    }

    /// A game that opens in a tab takes the place of the tab's screens in one
    /// change of the path. Two changes close together, to the root and then
    /// to the game, can leave a game's page with no game in it. Where the tab
    /// shows no game of its own, as here, the window takes none of its screens
    /// away for a link until the game comes. For a game that has to be fetched
    /// the tab's list does, first (`testALinksFetchClearsItsTabOnce`); no list
    /// is here to do it.
    @MainActor
    func testAGameTakesThePlaceOfItsTabsScreensInOneChange() throws {
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(42))
        let other = Game(width: 19, height: 19, blackName: "", whiteName: "", gameId: .OGS(41))
        let screens: [(name: String, push: (NavigationService, Router) -> Void)] = [
            ("a profile", { $1.openProfile(self.firstPlayer) }),
            ("a profile's game", { nav, router in
                router.openProfile(self.firstPlayer)
                router.openGame(other, using: nav)
            }),
            ("Game history and its game", { nav, router in
                router.present(.gameHistory)
                nav.showHistoryGame(other, in: router)
            }),
        ]
        let opens: [(name: String, rootView: RootView, route: StackRoute, waits: Bool,
                     ask: (NavigationService) throws -> Void, show: (NavigationService) throws -> Void)] = [
            ("A link to a game on Home", .home, .homeGame, true,
             { $0.handle(route: try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 42))) },
             { $0.finishGameOpen(try XCTUnwrap($0.pendingGameOpen), with: game) }),
            ("A link to a public game", .publicGames, .publicGame, true,
             { $0.handle(route: try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 42))) },
             { $0.finishGameOpen(try XCTUnwrap($0.pendingGameOpen), with: game) }),
            ("A live game's chip or banner", .home, .homeGame, false,
             { $0.goToActiveGame(game: game) }, { _ in }),
        ]
        for open in opens {
            // Game history is Home's.
            for screen in screens where open.rootView == .home || screen.name != "Game history and its game" {
                let context = "\(open.name) over \(screen.name)"
                let nav = NavigationService(), router = nav.stack(for: open.rootView)
                screen.push(nav, router)
                let before = router.path
                var paths: [[StackRoute]] = []
                let changes = router.$path.dropFirst().sink { paths.append($0) }
                defer { changes.cancel() }

                try open.ask(nav)
                if open.waits { XCTAssertEqual(router.path, before, "\(context): the screens stay for the game.") }
                try open.show(nav)

                XCTAssertEqual(paths, [[open.route]], context)
                XCTAssertTrue(router.pages[open.route]?.game === game, context)
            }
        }
    }

    /// Every tab's stack that no game opens in goes back to its root at once,
    /// or to the game that stays open in it: the window writes each one. An
    /// open writes no presented stack, a sheet's or a popover's. Off the
    /// Mac an open takes it away with its presentation, unless the open runs
    /// as the presentation leaves (an open that only changes Home's game) or
    /// over a presentation that outlasted the longest clearing. On the Mac
    /// it stays as it was. Only journeys can show these.
    @MainActor
    func testAResetClearsEveryStackThatNoGameOpensIn() throws {
        let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(41))
        let link = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 42))
        func path(in rootView: RootView, pushed: [StackRoute], after open: (NavigationService) -> Void) -> [StackRoute] {
            let nav = NavigationService(), router = nav.stack(for: rootView)
            pushed.forEach { router.push($0, showing: game) }
            router.openProfile(firstPlayer)
            open(nav)
            return router.path
        }
        let history: [StackRoute] = [.gameHistory]

        for rootView in [RootView.publicGames, .privateMessages, .settings] {
            XCTAssertEqual(path(in: rootView, pushed: [], after: { $0.handle(route: link) }), [],
                           "A link to a game on Home, in \(rootView.rawValue)")
        }
        XCTAssertEqual(path(in: .home, pushed: [.homeGame], after: { $0.handle(route: link) }), [.homeGame],
                       "The link's game replaces the one that shows, so only the profile over it goes.")
        XCTAssertEqual(path(in: .home, pushed: history, after: { $0.openMessagesInbox() }), [],
                       "All messages opens no game on Home.")
        let home = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: nil))
        XCTAssertEqual(path(in: .home, pushed: [.homeGame], after: { $0.handle(route: home) }), [],
                       "A link to Home itself")
    }

    /// A link's game that has to be fetched clears its tab first, once, and
    /// leaves the tab's own game up while there is one.
    func testALinksFetchClearsItsTabOnce() {
        for (rootView, route) in [(RootView.home, StackRoute.homeGame), (.publicGames, .publicGame)] {
            for hasGame in [true, false] {
                let context = "\(rootView.rawValue), \(hasGame ? "with its game" : "with no game")"
                let router = Router(tab: rootView)
                if hasGame { router.push(route) }
                router.openProfile(firstPlayer)
                let pushed = router.path

                router.clearTab(for: PendingGameOpen(rootView: rootView, ogsGameID: 42))
                XCTAssertEqual(router.path, pushed, "\(context): only a link's open clears its tab.")
                let link = PendingGameOpen(rootView: rootView, ogsGameID: 42, clearsItsTab: true)
                router.clearTab(for: link)
                XCTAssertEqual(router.path, hasGame ? [route] : [], context)

                router.openProfile(firstPlayer)
                let path = router.path
                router.clearTab(for: link)
                XCTAssertEqual(router.path, path, "\(context): an open that starts over takes no screens away again.")
            }
        }
    }

    func testSystemPathPopReleasesChallengeAndPickerState() throws {
        let router = Router()
        router.openProfile(firstPlayer)
        router.openChallenge(for: firstPlayer)
        let draft = try XCTUnwrap(router.drafts.values.first)
        router.openOpponentPicker(for: draft)
        _ = try pickerID(in: router)

        router.back()
        XCTAssertTrue(router.selections.isEmpty)
        XCTAssertTrue(router.drafts[draft.id] === draft)
        router.back()
        XCTAssertTrue(router.drafts.isEmpty)
        XCTAssertEqual(router.path, [.profile(playerID: firstPlayer.id, selectionID: nil)])
    }

    func testRootPickerCanSelectAgainAfterReturningFromProfile() {
        let router = Router()
        var selected: User?
        let registration = router.registerRootPicker(user: Binding(
            get: { selected }, set: { selected = $0 }
        ))
        withExtendedLifetime(registration) {
            let selection = registration.selection
            for player in [firstPlayer, secondPlayer] {
                router.openProfile(player, selectionID: selection.id)
                router.selectOpponent(player, selectionID: selection.id, viewerID: viewerID)
                XCTAssertTrue(router.path.isEmpty)
                XCTAssertNotNil(router.selections[selection.id])
                XCTAssertEqual(selected?.id, player.id)
                XCTAssertEqual(selection.selectedUser()?.id, player.id)
            }
        }
    }

    func testRootPickerRegistrationSurvivesCoveringButEndsWithItsOwner() {
        let router = Router()
        var selected: User?
        var registration: RootOpponentSelection? = router.registerRootPicker(user: Binding(
            get: { selected }, set: { selected = $0 }
        ))
        let id = registration!.selection.id
        router.openProfile(firstPlayer, selectionID: id)
        router.setActive(false)
        XCTAssertNotNil(router.selections[id])

        registration = nil

        XCTAssertNil(router.selections[id])
        router.selectOpponent(firstPlayer, selectionID: id, viewerID: viewerID)
        XCTAssertNil(selected, "A destroyed root picker must no longer receive selections.")
        router.openProfile(secondPlayer, selectionID: id)
        XCTAssertEqual(router.path, [.profile(playerID: firstPlayer.id, selectionID: id)])
    }

    func testRootPickerRegistrationDoesNotRetainRouter() {
        var router: Router? = Router()
        let isRouterReleased = { [weak router] in router == nil }
        let registration = router!.registerRootPicker(user: .constant(nil))

        router = nil

        withExtendedLifetime(registration) {
            XCTAssertTrue(isRouterReleased())
        }
    }

    func testUserCacheRetainsOnlyPlayersReferencedByRemainingRoutes() {
        let router = Router()
        router.openProfile(firstPlayer)
        router.openConversation(firstPlayer)
        router.openProfile(secondPlayer)
        XCTAssertEqual(Set(router.users.keys), [firstPlayer.id, secondPlayer.id])

        router.back()

        XCTAssertEqual(Set(router.users.keys), [firstPlayer.id])
        router.back()
        XCTAssertNotNil(router.users[firstPlayer.id], "The earlier profile still needs this player.")
        router.reset(preserving: nil)
        XCTAssertTrue(router.users.isEmpty)
    }

    func testAnotherPickerRequestReusesTheSingleActiveDraft() throws {
        let router = Router()
        let firstDraft = Draft()
        edit(firstDraft)
        router.openOpponentPicker(for: firstDraft)
        let firstSelection = try pickerID(in: router)
        router.openProfile(firstPlayer, selectionID: firstSelection)

        router.openOpponentPicker(for: Draft())

        XCTAssertEqual(router.path, [.opponentPicker(firstSelection)])
        XCTAssertEqual(router.drafts.count, 1)
        XCTAssertTrue(router.drafts[firstDraft.id] === firstDraft)
        assertEditsRetained(firstDraft)
        XCTAssertTrue(router.users.isEmpty)
    }

    func testIsOnTopFollowsPushesPopsAndMessagesColumns() {
        let router = Router()
        XCTAssertTrue(router.isOnTop(nil), "The root, and Messages' side pane with it.")

        router.push(.homeGame)
        XCTAssertTrue(router.isOnTop(.homeGame))
        XCTAssertFalse(router.isOnTop(nil))

        let profile = StackRoute.profile(playerID: firstPlayer.id, selectionID: nil)
        router.openProfile(firstPlayer)
        XCTAssertFalse(router.isOnTop(.homeGame), "Profile covers Game Detail.")
        XCTAssertTrue(router.isOnTop(profile))

        router.remove(profile)
        XCTAssertTrue(router.isOnTop(.homeGame))

        router.backToRoot()
        router.presentMessagesConversation(firstPlayer)
        XCTAssertTrue(router.isOnTop(.messagesConversation(firstPlayer.id)))

        router.showMessagesColumns(true, peer: firstPlayer)
        XCTAssertTrue(router.isOnTop(nil), "In two columns the conversation moves into the pane.")

        router.openProfile(firstPlayer)
        XCTAssertFalse(router.isOnTop(nil), "Profile from the pane's header covers it.")

        router.showMessagesColumns(false, peer: firstPlayer)
        XCTAssertEqual(router.path, [.messagesConversation(firstPlayer.id), profile])
        XCTAssertTrue(router.isOnTop(profile))
        XCTAssertFalse(router.isOnTop(.messagesConversation(firstPlayer.id)),
                       "One column puts the conversation under Profile.")
    }
}

extension StackRouterTests {
    /// The iPad's bars follow the path: a tab's router reports its top route
    /// as soon as it changes, from the path itself, once per change, whatever
    /// opened or left it.
    func testTheTopRouteIsReportedAsItChanges() {
        let router = Router()
        let profile = StackRoute.profile(playerID: firstPlayer.id, selectionID: nil)
        var reports = [StackRoute?]()
        router.reportTopRoute { reports.append($0) }
        XCTAssertEqual(reports, [nil], "Installing tells the current one at once.")

        router.push(.homeGame)
        XCTAssertEqual(reports, [nil, .homeGame], "Before the game's first layout: the path's own change.")
        router.openProfile(firstPlayer)
        XCTAssertEqual(reports, [nil, .homeGame, profile], "A profile pushed over the game.")
        router.openGame(gameID: 77, using: NavigationService(), service: OGSService.previewInstance())
        XCTAssertEqual(reports, [nil, .homeGame, profile, .game(77)], "A linked game from a pushed profile.")
        router.remove(.game(77))
        XCTAssertEqual(reports, [nil, .homeGame, profile, .game(77), profile], "As it is popped, not once it has gone.")
        router.swiftUIWrites([profile])
        XCTAssertEqual(reports.count, 5, "The game under it goes: the top route stays.")
        router.backToRoot()
        XCTAssertEqual(reports.count, 6)

        router.reportTopRoute(to: nil)
        router.push(.publicGame)
        XCTAssertEqual(reports, [nil, .homeGame, profile, .game(77), profile, nil], "Nil stops the reports.")
    }

    /// An open that replaces a tab's screens says so in one report, so the
    /// iPad's tab bar has no moment to come back between two games of one
    /// tab. A linked game that has to be fetched is the exception: its tab is
    /// cleared first. An open that goes to another tab still shows the bar for
    /// a moment.
    func testAnOpenOverAGameIsReportedOnce() {
        let router = Router()
        router.push(.homeGame)
        router.openProfile(firstPlayer)
        var reports = [StackRoute?]()
        router.reportTopRoute { reports.append($0) }
        for id in [78, 79] {
            let game = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(id))
            router.put(.shown(game), at: .homeGame, .alone, by: .test)
        }
        XCTAssertEqual(reports, [.profile(playerID: firstPlayer.id, selectionID: nil), .homeGame])
    }
}

extension StackRouterTests {
    /// A tab's stack in SwiftUI's TabView asks the tab bar for its screens,
    /// and only the selected tab's screens count. A link pops the game a
    /// tab shows as it opens a game in another tab; were the tab's request
    /// to change with that pop, SwiftUI would show the tab bar again over
    /// the other tab's game. The tab that was left keeps asking for no tab
    /// bar until its game has gone, and then asks for what the selected tab
    /// asks, so its request is already its list's when it is selected again.
    func testATabThatIsLeftNeverAsksForTheTabBarOverAnotherTabsGame() {
        let router = Router()
        let game = UUID()
        XCTAssertFalse(router.hidesTabBar(tabIsSelected: true, selectedTabHidesTabBar: false),
                       "A list asks for the tab bar.")

        router.push(.publicGame)
        XCTAssertFalse(router.hidesTabBar(tabIsSelected: true, selectedTabHidesTabBar: false),
                       "The game asks as it appears, after the push.")
        router.setTabBarHidden(true, at: .publicGame, owner: game)
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: true, selectedTabHidesTabBar: true))

        // The link: the tab is left in the pass before its game is popped,
        // while the other tab still shows its list.
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: false))
        router.reset(preserving: nil)
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: false),
                      "The popped game still asks while it goes.")
        // The other tab shows its game by the time the pop is over.
        router.removeTabBarRequest(owner: game)
        XCTAssertFalse(router.screensHideTabBar, "The list is on top, and asks for the tab bar.")
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: true),
                      "The tab that was left asks for what the selected tab's game asks.")

        // Back in the other tab, and then this tab again: nothing changes
        // as it is selected, so the tab bar stays as it is.
        XCTAssertFalse(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: false))
        XCTAssertFalse(router.hidesTabBar(tabIsSelected: true, selectedTabHidesTabBar: false))
        XCTAssertFalse(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: true),
                       "Left again from its list, it asks for the tab bar whatever the other tab shows.")
    }

    /// A game that stays in the tab that is left keeps its request: the tab
    /// asks for no tab bar while another tab shows its list, and hides the
    /// tab bar at once when it is selected again.
    func testATabLeftWithItsGameKeepsItsRequest() {
        let router = Router()
        router.push(.publicGame)
        router.setTabBarHidden(true, at: .publicGame, owner: UUID())
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: true, selectedTabHidesTabBar: true))

        XCTAssertTrue(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: false))
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: true))
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: false))
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: true, selectedTabHidesTabBar: true))
    }

    /// The other way round: a tab left from a screen that shows the tab bar
    /// never hides it when a reset brings its game back on top, as
    /// All messages does to Home's stack. The game counts once the tab is
    /// selected.
    func testATabThatIsLeftNeverHidesTheTabBarWhenAGameComesOnTop() {
        let router = Router()
        router.push(.homeGame)
        router.setTabBarHidden(true, at: .homeGame, owner: UUID())
        router.openProfile(firstPlayer)
        XCTAssertFalse(router.hidesTabBar(tabIsSelected: true, selectedTabHidesTabBar: false),
                       "A profile over the game asks for the tab bar.")

        XCTAssertFalse(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: false))
        router.reset(preserving: .homeGame)
        XCTAssertTrue(router.screensHideTabBar, "The game is on top again.")
        XCTAssertFalse(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: false),
                       "The tab asks for the tab bar that the selected tab shows.")

        XCTAssertTrue(router.hidesTabBar(tabIsSelected: true, selectedTabHidesTabBar: true))
        XCTAssertTrue(router.hidesTabBar(tabIsSelected: false, selectedTabHidesTabBar: false),
                      "Left again from its game, it asks for no tab bar.")
    }

    /// Among a stack's screens the one on top counts, and one popped from
    /// the top for as long as it lasts: the tab bar comes back when a pop is
    /// over, not as it starts, and stays away while one game takes
    /// another's place.
    func testTheTopScreenAsksAndAPoppedOneUntilItHasGone() {
        let router = Router()
        let list = UUID(), history = UUID(), game = UUID(), next = UUID()
        var changes = [Bool]()
        let observation = router.$screensHideTabBar.dropFirst().sink { changes.append($0) }
        defer { observation.cancel() }

        router.setTabBarHidden(false, at: nil, owner: list)
        router.present(.gameHistory)
        router.setTabBarHidden(false, at: .gameHistory, owner: history)
        router.push(.historyGame)
        XCTAssertEqual(changes, [], "Nothing asks to hide the tab bar before the game appears.")
        router.setTabBarHidden(true, at: .historyGame, owner: game)
        XCTAssertEqual(changes, [true])
        router.setTabBarHidden(true, at: .historyGame, owner: game)
        XCTAssertEqual(changes, [true], "The same request again changes nothing.")

        // A profile over the game shows the tab bar, and Back hides it.
        router.openProfile(firstPlayer)
        XCTAssertEqual(changes, [true, false], "A screen that is covered asks for nothing.")
        router.returnTo(.historyGame)
        XCTAssertEqual(changes, [true, false, true])

        // Home's own game takes the history game's place, as a banner's does.
        router.push(.homeGame)
        XCTAssertEqual(router.path, [.homeGame])
        XCTAssertTrue(router.screensHideTabBar, "The popped game still asks while it goes.")
        router.setTabBarHidden(true, at: .homeGame, owner: next)
        router.removeTabBarRequest(owner: game)
        router.removeTabBarRequest(owner: history)
        XCTAssertEqual(changes, [true, false, true], "One game took the other's place with no tab bar between.")

        // Back: the tab bar returns when the game has gone.
        router.backToRoot()
        XCTAssertTrue(router.screensHideTabBar)
        router.removeTabBarRequest(owner: next)
        XCTAssertEqual(changes, [true, false, true, false])

        // The root asks while nothing covers it, as no root does today.
        router.setTabBarHidden(true, at: nil, owner: list)
        XCTAssertTrue(router.screensHideTabBar)
        router.openProfile(firstPlayer)
        XCTAssertFalse(router.screensHideTabBar)
    }

    /// A window's tab stacks tell one another what the selected tab's
    /// screens ask, and draw again as any tab's screens change that.
    func testAWindowsTabStacksPublishWhatEachTabsScreensAsk() {
        let stacks = SwiftUITabStacks()
        var home: Router? = Router()
        let publicGames = Router()
        var publications = 0
        let observation = stacks.objectWillChange.sink { publications += 1 }
        defer { observation.cancel() }

        XCTAssertFalse(stacks.screensHideTabBar(in: .home), "A tab that was never shown asks for nothing.")
        stacks.add(home!, for: .home)
        stacks.add(home!, for: .home)
        stacks.add(publicGames, for: .publicGames)
        XCTAssertEqual(publications, 0, "A stack that joins changes nothing by itself.")

        let game = UUID()
        home?.push(.homeGame)
        home?.setTabBarHidden(true, at: .homeGame, owner: game)
        XCTAssertEqual(publications, 1)
        XCTAssertTrue(stacks.screensHideTabBar(in: .home))
        XCTAssertFalse(stacks.screensHideTabBar(in: .publicGames))
        // The tab that isn't selected still shows its list, so it keeps
        // asking for the tab bar, whatever Home asks.
        XCTAssertFalse(publicGames.hidesTabBar(tabIsSelected: false,
                                               selectedTabHidesTabBar: stacks.screensHideTabBar(in: .home)))

        home?.backToRoot()
        XCTAssertEqual(publications, 1, "The popped game still asks while it goes.")
        home?.removeTabBarRequest(owner: game)
        XCTAssertEqual(publications, 2)
        XCTAssertFalse(stacks.screensHideTabBar(in: .home))

        home = nil
        XCTAssertFalse(stacks.screensHideTabBar(in: .home), "A stack that has gone asks for nothing.")
    }
}

extension StackRouterTests {
    /// One window's tab bar as SwiftUI's TabView drives it, as measured on
    /// iOS 18.6 and 26.5: each tab's stack gives its request to the one tab
    /// bar when that request changes, selected or not, and the latest wins;
    /// a tab that is selected has the request it holds applied first,
    /// before it draws.
    private final class TabBarWindow {
        private let stacks = SwiftUITabStacks()
        private let tabs: [RootView] = [.home, .publicGames, .privateMessages]
        private var routers: [RootView: StackRouter] = [:]
        private var asked: [RootView: Bool] = [:]
        private var selected: RootView
        /// Whether the tab bar is hidden, and each change it has made.
        private(set) var barHidden = false
        private(set) var barChanges: [Bool] = []

        init(selected: RootView) {
            self.selected = selected
            for tab in tabs {
                let router = StackRouter()
                routers[tab] = router
                stacks.add(router, for: tab)
                asked[tab] = false
            }
            draw()
        }

        subscript(tab: RootView) -> StackRouter { routers[tab]! }

        /// Every tab's stack draws, as when any tab's screens change what
        /// they ask.
        func draw() {
            for tab in tabs {
                let hides = routers[tab]!.hidesTabBar(
                    tabIsSelected: tab == selected,
                    selectedTabHidesTabBar: stacks.screensHideTabBar(in: selected))
                guard asked[tab] != hides else { continue }
                asked[tab] = hides
                give(hides)
            }
        }

        /// `tab` is selected: the request it holds first, then every stack
        /// draws.
        func select(_ tab: RootView) {
            selected = tab
            give(asked[tab]!)
            draw()
        }

        private func give(_ hidden: Bool) {
            guard hidden != barHidden else { return }
            barHidden = hidden
            barChanges.append(hidden)
        }
    }

    /// A tab that began to ask for what the selected tab asks goes on doing
    /// so until it is selected, whatever its screens ask in between.
    /// All messages leaves Home from a profile over its game and puts the
    /// game back on top, so Home's screens ask for no tab bar, which Home
    /// did not ask when it was left. A link to a public game then pops
    /// that game, and once it has gone Home's screens ask for the tab bar
    /// again, as they did when Home was left. Were Home to take that
    /// request back, it would show the tab bar over the public game.
    func testATabThatBeganToFollowTheSelectedTabFollowsItUntilItIsSelected() {
        let window = TabBarWindow(selected: .home)
        let home = window[.home], publicGames = window[.publicGames]
        let homeGame = UUID(), publicGame = UUID()
        home.push(.homeGame)
        home.setTabBarHidden(true, at: .homeGame, owner: homeGame)
        window.draw()
        home.openProfile(firstPlayer)
        window.draw()
        XCTAssertEqual(window.barChanges, [true, false], "A profile over the game shows the tab bar.")

        // All messages: Messages is selected, and Home's game is on top again.
        window.select(.privateMessages)
        home.reset(preserving: .homeGame)
        window.draw()
        XCTAssertTrue(home.screensHideTabBar)
        XCTAssertFalse(window.barHidden, "Home asks for the tab bar that Messages shows.")

        // A public game, and then a link to another in its place.
        window.select(.publicGames)
        publicGames.push(.publicGame)
        publicGames.setTabBarHidden(true, at: .publicGame, owner: publicGame)
        window.draw()
        XCTAssertTrue(window.barHidden)
        home.reset(preserving: .publicGame)
        window.draw()
        home.removeTabBarRequest(owner: homeGame)
        window.draw()
        XCTAssertFalse(home.screensHideTabBar, "Home's list asks for the tab bar, as its profile did.")
        XCTAssertTrue(window.barHidden, "Home still follows: no tab bar comes over the public game.")

        // Back, and Home again: the request it holds is the one the tab
        // bar shows.
        publicGames.backToRoot()
        publicGames.removeTabBarRequest(owner: publicGame)
        window.draw()
        XCTAssertEqual(window.barChanges, [true, false, true, false])
        window.select(.home)
        XCTAssertEqual(window.barChanges, [true, false, true, false],
                       "Nothing changes as Home is selected again.")
    }

    /// A screen that was covered when its route left the path asks for
    /// nothing as it goes. A tab's own item pops a profile and the game
    /// under it in one step: the tab bar that the profile showed stays.
    func testAScreenThatWasCoveredWhenItsRouteLeftAsksForNothingAsItGoes() {
        let router = Router()
        let game = UUID(), next = UUID()
        var changes = [Bool]()
        let observation = router.$screensHideTabBar.dropFirst().sink { changes.append($0) }
        defer { observation.cancel() }

        router.push(.homeGame)
        router.setTabBarHidden(true, at: .homeGame, owner: game)
        router.openProfile(firstPlayer)
        XCTAssertEqual(changes, [true, false])
        router.backToRoot()
        XCTAssertFalse(router.screensHideTabBar, "The game was covered, and asks for nothing as it goes.")
        router.removeTabBarRequest(owner: game)
        XCTAssertEqual(changes, [true, false], "The tab bar stays through the pop.")

        // Home's own game takes the place of a profile over a game from
        // the history, as a banner's does: nothing asks until it appears.
        router.present(.gameHistory)
        router.push(.historyGame)
        router.setTabBarHidden(true, at: .historyGame, owner: game)
        router.openProfile(firstPlayer)
        XCTAssertEqual(changes, [true, false, true, false])
        router.push(.homeGame)
        XCTAssertEqual(router.path, [.homeGame])
        XCTAssertFalse(router.screensHideTabBar, "The game from the history was covered when it left.")
        router.setTabBarHidden(true, at: .homeGame, owner: next)
        router.removeTabBarRequest(owner: game)
        XCTAssertEqual(changes, [true, false, true, false, true])

        // A popped game whose route returns before it has gone is no
        // longer on its way out: covered and then popped, it asks for
        // nothing.
        router.backToRoot()
        XCTAssertTrue(router.screensHideTabBar, "Popped from the top, it still asks while it goes.")
        router.push(.homeGame)
        router.openProfile(firstPlayer)
        XCTAssertFalse(router.screensHideTabBar)
        router.backToRoot()
        XCTAssertFalse(router.screensHideTabBar)
        XCTAssertEqual(changes, [true, false, true, false, true, false])
    }

    /// Public games is left by the tab bar from a profile over its game,
    /// Home shows one of its own, and a link to that game, as a
    /// notification's tap sends, pops Public games' screens. Its game was
    /// covered when it left, so what Public games asks never changes, and
    /// no tab bar comes over Home's game.
    func testATabLeftFromAScreenOverItsGameChangesNothingWhenALinkPopsIt() {
        let window = TabBarWindow(selected: .publicGames)
        let home = window[.home], publicGames = window[.publicGames]
        let homeGame = UUID(), publicGame = UUID()
        publicGames.push(.publicGame)
        publicGames.setTabBarHidden(true, at: .publicGame, owner: publicGame)
        window.draw()
        publicGames.openProfile(firstPlayer)
        window.draw()
        window.select(.home)
        home.push(.homeGame)
        home.setTabBarHidden(true, at: .homeGame, owner: homeGame)
        window.draw()
        XCTAssertEqual(window.barChanges, [true, false, true])

        // The link: Home keeps its game, and Public games' stack pops.
        publicGames.reset(preserving: .homeGame)
        window.draw()
        XCTAssertFalse(publicGames.screensHideTabBar, "The public game was covered when it left.")
        publicGames.removeTabBarRequest(owner: publicGame)
        window.draw()
        XCTAssertEqual(window.barChanges, [true, false, true], "No tab bar comes over Home's game.")

        // Back, and Public games again.
        home.backToRoot()
        home.removeTabBarRequest(owner: homeGame)
        window.draw()
        XCTAssertEqual(window.barChanges, [true, false, true, false])
        window.select(.publicGames)
        XCTAssertEqual(window.barChanges, [true, false, true, false],
                       "Nothing changes as Public games is selected again.")
    }

    /// The same when the link's game is not there yet: Home is left from a
    /// profile over its game, and a link opens a public game. Whether
    /// Home's screens have gone before that game appears or after, the tab
    /// bar hides once and stays hidden.
    func testALinksGameHidesTheTabBarOnceWheneverALeftTabsScreensGo() {
        for homesScreensGoFirst in [true, false] {
            let window = TabBarWindow(selected: .home)
            let home = window[.home], publicGames = window[.publicGames]
            let homeGame = UUID(), publicGame = UUID()
            home.push(.homeGame)
            home.setTabBarHidden(true, at: .homeGame, owner: homeGame)
            window.draw()
            home.openProfile(firstPlayer)
            window.draw()
            window.select(.publicGames)

            home.reset(preserving: .publicGame)
            window.draw()
            if homesScreensGoFirst {
                home.removeTabBarRequest(owner: homeGame)
                window.draw()
            }
            publicGames.push(.publicGame)
            publicGames.setTabBarHidden(true, at: .publicGame, owner: publicGame)
            window.draw()
            if !homesScreensGoFirst {
                home.removeTabBarRequest(owner: homeGame)
                window.draw()
            }
            XCTAssertEqual(window.barChanges, [true, false, true],
                           "Home's screens go \(homesScreensGoFirst ? "first" : "last").")
        }
    }
}

/// What a screen draws once the game it shows has been let go. This proves
/// the record alone. That a game's page stays until its screen has gone, the
/// own-game journey checks (`GameControlCycleDriver.screenLeft`).
final class LastShownGameTests: XCTestCase {
    func testAScreenKeepsTheGameItDrewLast() {
        let shown = LastShownGame()
        let first = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(41))
        let next = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(42))

        XCTAssertNil(shown.keep(nil), "A screen that never had a game draws none.")
        XCTAssertTrue(shown.keep(first) === first)
        XCTAssertTrue(shown.keep(nil) === first, "Back lets the game go before the screen has gone.")
        XCTAssertTrue(shown.keep(next) === next, "Another game takes its place at once.")
        let nextAnew = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(42))
        XCTAssertTrue(shown.keep(nextAnew) === nextAnew, "So does another model of the same game.")
        XCTAssertTrue(shown.keep(nil) === nextAnew)

        var last: Game? = Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(43))
        weak var held: Game?
        held = shown.keep(last)
        last = nil
        XCTAssertNotNil(held, "The screen may be the last to hold its game.")
        XCTAssertTrue(shown.keep(nil) === held)
    }
}

/// What a tab's screens ask of the iPad's tab bar, and for how long it counts.
final class IPadTabBarRequestsTests: XCTestCase {
    private let game = UUID()

    /// The window the requests are for.
    private enum Window: CaseIterable {
        /// On iPadOS 18, the sidebar shown or hidden: the bars come back as a
        /// slide starts.
        case withASidebar
        /// On iPadOS 18, too narrow for a sidebar: they wait until the game
        /// has gone.
        case narrow
        /// Any window from iPadOS 26 on: they wait too. The container never
        /// tells the requests the top route there
        /// (`IPadTabContext.setTopRoute`, which no unit test runs).
        case fromIPadOS26On

        func shows(_ route: StackRoute?, in requests: inout IPadTabBarRequests) {
            if self != .fromIPadOS26On { requests.setTopRoute(route) }
        }

        /// The update that changed the top route is over.
        func updateEnds(_ requests: inout IPadTabBarRequests) {
            if self != .fromIPadOS26On { requests.applyTopRoute(hasSidebar: self == .withASidebar) }
        }
    }

    private let lists: [StackRoute?] = [nil, .gameHistory, .profile(playerID: 1, selectionID: nil)]

    /// A game, or a conversation, was pushed over the root or a list, and
    /// appeared, before or after the update that pushed it was over.
    private func requestsOfAGame(_ route: StackRoute = .homeGame, over list: StackRoute? = nil, in window: Window,
                                 line: UInt = #line) -> IPadTabBarRequests {
        var requests = IPadTabBarRequests()
        window.shows(list, in: &requests)
        window.updateEnds(&requests)
        window.shows(route, in: &requests)
        var appearedLater = requests
        requests.setTabBarHidden(true, by: game)
        window.updateEnds(&requests)
        XCTAssertTrue(requests.hideTabBar, "\(route) is on top; \(window)", line: line)
        window.updateEnds(&appearedLater)
        XCTAssertFalse(appearedLater.hideTabBar, "No screen asks yet, as while a linked game loads; \(window)", line: line)
        appearedLater.setTabBarHidden(true, by: game)
        XCTAssertTrue(appearedLater.hideTabBar, "\(route) is on top, and appeared later; \(window)", line: line)
        return requests
    }

    func testOnIPadOS18TheTabBarComesBackAsTheSlideStarts() {
        let window = Window.withASidebar
        for list in lists {
            for route in [StackRoute.homeGame, .historyGame, .game(7), .conversation(1), .messagesConversation(1)] {
                let slide = "from \(route) to \(list.map { "\($0)" } ?? "the root")"
                var requests = requestsOfAGame(route, over: list, in: window)
                window.shows(list, in: &requests)
                XCTAssertTrue(requests.hideTabBar, "The bars stay away until the update is over; \(slide)")
                window.updateEnds(&requests)
                XCTAssertFalse(requests.hideTabBar, "They come back as the slide starts; \(slide)")

                requests.setTabBarHidden(true, by: game)
                XCTAssertFalse(requests.hideTabBar, "The screen that leaves asks again, which counts no more; \(slide)")
                requests.setTabBarHidden(false, by: game)
                XCTAssertFalse(requests.hideTabBar, "It has gone; \(slide)")
            }
        }
    }

    func testElsewhereItWaitsUntilTheGameHasGone() {
        for window in [Window.narrow, .fromIPadOS26On] {
            for list in lists {
                var requests = requestsOfAGame(.historyGame, over: list, in: window)
                window.shows(list, in: &requests)
                window.updateEnds(&requests)
                XCTAssertTrue(requests.hideTabBar, "The game still slides away; \(window)")
                requests.setTabBarHidden(false, by: game)
                XCTAssertFalse(requests.hideTabBar, "It has gone; \(window)")
            }
        }
    }

    /// The bars are back, and a list or a profile opens while the game still
    /// slides away.
    func testAScreenThatOpensDuringTheSlideLeavesItThere() {
        let window = Window.withASidebar
        var requests = requestsOfAGame(in: window)
        window.shows(nil, in: &requests)
        window.updateEnds(&requests)
        window.shows(.profile(playerID: 1, selectionID: nil), in: &requests)
        XCTAssertFalse(requests.hideTabBar)
        window.updateEnds(&requests)
        XCTAssertFalse(requests.hideTabBar, "The profile keeps the bars, though the game has not gone yet")
    }

    func testTheNextGameKeepsItAway() {
        let window = Window.withASidebar, next = UUID()
        var requests = requestsOfAGame(in: window)
        window.shows(nil, in: &requests)
        window.shows(.publicGame, in: &requests)
        window.updateEnds(&requests)
        XCTAssertTrue(requests.hideTabBar, "Another game came in the update that popped the first")

        window.shows(nil, in: &requests)
        window.updateEnds(&requests)
        window.shows(.game(7), in: &requests)
        XCTAssertFalse(requests.hideTabBar, "The bars are back until the update that pushes the next game is over")
        window.updateEnds(&requests)
        XCTAssertTrue(requests.hideTabBar, "The next game was pushed while the last one slides away")
        requests.setTabBarHidden(true, by: next)
        requests.setTabBarHidden(false, by: game)
        XCTAssertTrue(requests.hideTabBar, "The next game is on screen, and the last one has gone")
    }

    func testBackToAGameUnderAScreenHidesIt() {
        for window in Window.allCases {
            var requests = requestsOfAGame(in: window)
            window.shows(.profile(playerID: 1, selectionID: nil), in: &requests)
            window.updateEnds(&requests)
            requests.setTabBarHidden(false, by: game)
            XCTAssertFalse(requests.hideTabBar, "The profile covers the game; \(window)")

            window.shows(.homeGame, in: &requests)
            requests.setTabBarHidden(true, by: game)
            XCTAssertTrue(requests.hideTabBar, "Back on the game; \(window)")
            window.updateEnds(&requests)
            XCTAssertTrue(requests.hideTabBar, "The update is over; \(window)")
        }
    }

    func testASwipeBackToAGameHidesItAsTheGameAppears() {
        for window in Window.allCases {
            var requests = requestsOfAGame(in: window)
            window.shows(.profile(playerID: 1, selectionID: nil), in: &requests)
            window.updateEnds(&requests)
            requests.setTabBarHidden(false, by: game)

            requests.setTabBarHidden(true, by: game)
            XCTAssertTrue(requests.hideTabBar, "The game shows under the finger, the path still ends with the profile; \(window)")
            requests.setTabBarHidden(false, by: game)
            XCTAssertFalse(requests.hideTabBar, "The swipe was cancelled; \(window)")
        }
    }
}
