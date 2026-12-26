//
//  AppWindowCoordinatorTests.swift
//  SurroundTests
//

import XCTest

final class AppWindowCoordinatorTests: XCTestCase {
    func testNotificationsNeedTheGameAndNumericIDExpectedByBothSenders() {
        XCTAssertEqual(AppRoute(notification: ["rootView": "home", "ogsGameId": 91]),
                       AppRoute(rootView: .home, ogsGameID: 91))
        for invalid: Any in [0, -10, "91", true, NSNumber(value: false), 1.1, NSNull()] {
            XCTAssertNil(AppRoute(notification: ["rootView": "home", "ogsGameId": invalid]))
        }
        XCTAssertNil(AppRoute(notification: ["rootView": "home"]))
        XCTAssertNil(AppRoute(notification: ["rootView": "profile", "ogsGameId": 91]))
        XCTAssertNil(AppRoute(notification: ["rootView": "unknown", "ogsGameId": 91]))
    }

    @MainActor
    func testOnlyTheLatestColdTapReachesTheFirstMainWindow() throws {
        var requests = 0
        let windows = AppWindowCoordinator(focus: .init()) { requests += 1 }
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 21)))
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 22)))
        XCTAssertEqual(requests, 1)
        let unrelated = NavigationService(gameWindow: .game(55))
        windows.connect(unrelated, owner: UUID()) { XCTFail("Wrong game") }
        windows.deliverWaitingRoute()
        XCTAssertEqual(windows.waiting?.ogsGameID, 22)
        XCTAssertEqual(requests, 1)
        let main = NavigationService()
        var activations = 0
        windows.connect(main, owner: UUID()) { activations += 1 }
        windows.deliverWaitingRoute()
        let ticket = main.pendingGameOpen?.id
        XCTAssertEqual(main.pendingGameOpen?.ogsGameID, 22)
        XCTAssertNil(windows.waiting)
        windows.deliverWaitingRoute()
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(main.pendingGameOpen?.id, ticket)
        XCTAssertNil(unrelated.pendingGameOpen)
    }

    @MainActor
    func testAReceivingMainWindowKeepsItsLinkAndNotificationsFollowFocus() throws {
        let focus = AppAnnouncerWindowRegistry()
        let windows = AppWindowCoordinator(focus: focus)
        let a = NavigationService(), b = NavigationService()
        let ownerA = UUID(), ownerB = UUID()
        var activations = [String]()
        windows.connect(a, owner: ownerA) { activations.append("a") }
        windows.connect(b, owner: ownerB) { activations.append("b") }
        focus.update(a.announcerWindow, owner: ownerA, activation: .active, focused: true)
        focus.update(b.announcerWindow, owner: ownerB, activation: .active, focused: true)
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 42)))
        XCTAssertEqual(activations, ["b"])
        XCTAssertNil(a.pendingGameOpen)
        XCTAssertEqual(b.pendingGameOpen?.ogsGameID, 42)
        let url = try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 17)?.url())
        XCTAssertTrue(windows.handle(url: url, from: a))
        XCTAssertEqual(a.pendingGameOpen?.ogsGameID, 17)
        XCTAssertEqual(b.pendingGameOpen?.ogsGameID, 42)
        XCTAssertEqual(activations, ["b"])
        focus.update(a.announcerWindow, owner: ownerA, activation: .active, focused: true)
        focus.update(b.announcerWindow, owner: ownerB, activation: .background)
        focus.update(a.announcerWindow, owner: ownerA, activation: .background)
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 43)))
        XCTAssertEqual(activations, ["b", "a"])
        XCTAssertEqual(a.pendingGameOpen?.ogsGameID, 43)
        XCTAssertEqual(b.pendingGameOpen?.ogsGameID, 42)
    }

    @MainActor
    func testADedicatedGameWinsWithoutReopeningOrNavigatingTheWrongGame() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let main = NavigationService(), detached = NavigationService(gameWindow: .game(22))
        var activations = [String]()
        windows.connect(main, owner: UUID()) { activations.append("main") }
        windows.connect(detached, owner: UUID()) { activations.append("game") }
        main.home.showingNewGameView = true
        let game = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 22))
        windows.open(game)
        XCTAssertTrue(windows.handle(url: try XCTUnwrap(game.url()), from: main))
        XCTAssertEqual(activations, ["game", "game"])
        XCTAssertNil(main.pendingGameOpen)
        XCTAssertTrue(main.home.showingNewGameView)
        XCTAssertNil(detached.pendingGameOpen)
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 99)), from: detached)
        XCTAssertEqual(activations.last, "main")
        XCTAssertEqual(main.pendingGameOpen?.ogsGameID, 99)
        XCTAssertNil(detached.pendingGameOpen)
    }

    @MainActor
    func testAStaleDisconnectDoesNotCloseTheReplacementAndAClosedWindowIsReleased() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let main = NavigationService()
        windows.connect(main, owner: UUID()) {}
        let oldOwner = UUID(), newOwner = UUID()
        weak var released: NavigationService?
        autoreleasepool {
            let window = NavigationService(gameWindow: .game(51))
            released = window
            windows.connect(window, owner: oldOwner) { XCTFail("Old scene") }
            windows.connect(window, owner: newOwner) {}
            windows.disconnect(window.announcerWindow, owner: oldOwner)
            XCTAssertTrue(windows.focusGame(.game(51)))
            windows.disconnect(window.announcerWindow, owner: newOwner)
            XCTAssertFalse(windows.focusGame(.game(51)))
        }
        XCTAssertNil(released)
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 51)))
        XCTAssertEqual(main.pendingGameOpen?.ogsGameID, 51)
    }
}
