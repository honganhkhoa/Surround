//
//  AppWindowCoordinatorTests.swift
//  SurroundTests
//

import Combine
import XCTest

final class AppWindowCoordinatorTests: XCTestCase {
    @MainActor
    func testColdTapBeforeFocusAnchorsFollowsTheLastNewMainAttachment() throws {
        let a = NavigationService(), b = NavigationService()
        for (first, second) in [(a, b), (b, a)] {
            let windows = AppWindowCoordinator(focus: .init())
            let owner = UUID()
            var raised: [UUID] = []
            windows.connect(first, owner: owner) { XCTFail("An older main window was raised") }
            windows.connect(second, owner: UUID()) { raised.append(second.announcerWindow) }
            let game = NavigationService(gameWindow: .game(72))
            windows.connect(game, owner: UUID()) { XCTFail("A different game was raised") }
            windows.connect(first, owner: owner) { XCTFail("A repeated attachment stole the tap") }
            windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 73)))
            XCTAssertEqual(raised, [second.announcerWindow])
            XCTAssertEqual(second.gameLoading(in: .home), 73)
            XCTAssertFalse(first.isLoadingTabGame)
            second.stack(for: .home).back()
        }
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    func testSettingsDemoNeedsAnotherSceneWhileTheRequestingWindowHasASheet() {
        let main = NavigationService()
        XCTAssertTrue(main.canShowDemoFromSettings)
        main.home.showingNewGameView = true
        XCTAssertFalse(main.canShowDemoFromSettings)
        main.home.showingNewGameView = false
        main.macStore = .themes
        XCTAssertFalse(main.canShowDemoFromSettings)
        main.macStore = nil
        XCTAssertTrue(main.canShowDemoFromSettings)
        XCTAssertFalse(NavigationService(windowRole: .settings).canShowDemoFromSettings)
        XCTAssertFalse(NavigationService(gameWindow: .game(42)).canShowDemoFromSettings)
    }
    #endif

    @MainActor
    func testMainWindowActivationConsumesOnlyTheLatestSettingsActionOnce() throws {
        let activation = MainWindowActivation<() -> Void>()
        var failures: [() -> Void] = []
        var actions: [Int] = []
        for destination in [21, 22] {
            activation.request({ actions.append(destination) }) { failures.append($0) }
        }
        XCTAssertEqual(failures.count, 1)
        let perform = try XCTUnwrap(activation.attached())
        XCTAssertNil(activation.attached())
        perform()
        XCTAssertEqual(actions, [22])

        // A delayed failure or expiry for the attached window must not
        // cancel the request following a second close.
        activation.request({ actions.append(23) }) { failures.append($0) }
        try XCTUnwrap(failures.first)()
        try XCTUnwrap(activation.attached())()
        XCTAssertEqual(actions, [22, 23])
    }

    @MainActor
    func testMainWindowRetryIgnoresAStaleFailureAndClearsAnUnclaimedAction() throws {
        let activation = MainWindowActivation<Int>()
        var failures: [() -> Void] = []
        activation.request(1) { failures.append($0) }
        let expired = try XCTUnwrap(failures.first)
        expired()
        XCTAssertNil(activation.attached(), "A later unrelated window must not run this action")
        activation.request(2) { failures.append($0) }
        expired()
        activation.request(3) { failures.append($0) }
        XCTAssertEqual(failures.count, 2)
        XCTAssertEqual(activation.attached(), 3)
    }

    @MainActor
    func testSettingsCanFindTheLastMainWindowAfterItsOwnerCloses() {
        let focus = AppAnnouncerWindowRegistry()
        let windows = AppWindowCoordinator(focus: focus)
        let first = NavigationService(), second = NavigationService()
        let game = NavigationService(gameWindow: .game(12))
        let a = UUID(), b = UUID(), c = UUID()
        for (navigation, owner) in [(first, a), (second, b), (game, c)] {
            windows.connect(navigation, owner: owner) { XCTFail("Looking up a window must not activate it.") }
            focus.update(navigation.announcerWindow, owner: owner, activation: .active, focused: true)
        }
        XCTAssertTrue(windows.frontmostNavigation === game)
        XCTAssertTrue(windows.preferredMainNavigation === second)
        windows.disconnect(second.announcerWindow, owner: b)
        XCTAssertTrue(windows.preferredMainNavigation === first)
        windows.disconnect(first.announcerWindow, owner: a)
        XCTAssertNil(windows.preferredMainNavigation)
    }

    @MainActor
    func testOpeningSettingsCannotConsumeAPendingNotificationOrBecomeItsDestination() throws {
        let focus = AppAnnouncerWindowRegistry()
        var requests = 0
        let windows = AppWindowCoordinator(focus: focus) { _ in requests += 1 }
        let home = NavigationService(), owner = UUID()
        let settings = NavigationService(windowRole: .settings), accessory = UUID()
        windows.connect(home, owner: owner) {}
        windows.disconnect(home.announcerWindow, owner: owner)
        let first = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 17))
        let latest = try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 18))
        windows.open(first)
        XCTAssertEqual(requests, 1)
        windows.connect(settings, owner: accessory) { XCTFail("Settings cannot show a game") }
        focus.update(settings.announcerWindow, owner: accessory, activation: .active, focused: true)
        windows.deliverWaitingRoute()
        XCTAssertEqual(windows.waiting, first)
        XCTAssertNil(windows.preferredMainNavigation)
        XCTAssertEqual(settings.placement(forGameLink: latest), .separate)
        windows.open(latest, from: settings)
        XCTAssertEqual(requests, 1, "An accessory cannot complete a main-window request")
        XCTAssertEqual(windows.waiting, latest)
        XCTAssertFalse(settings.hasReceivedExternalRoute)
        let replacement = NavigationService()
        windows.connect(replacement, owner: UUID()) {}
        windows.deliverWaitingRoute()
        XCTAssertTrue(windows.preferredMainNavigation === replacement)
        XCTAssertNil(windows.waiting)
        XCTAssertEqual(replacement.gameLoading(in: .publicGames), 18)
        XCTAssertFalse(settings.isLoadingTabGame)
    }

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
    func testChallengeNotificationOpensHomeWithoutInventingAGame() throws {
        let payload: [String: Any] = ["rootView": "home", "notificationCategory": "onChallengeReceived"]
        let route = try XCTUnwrap(AppRoute(notification: payload))
        XCTAssertEqual(route, AppRoute(rootView: .home))
        for change in [["rootView": "profile"], ["notificationCategory": "onYourTurn"],
                       ["ogsGameId": "9"], ["ogsGameId": 9], ["ogsGameId": NSNull()]] as [[String: Any]] {
            XCTAssertNil(AppRoute(notification: payload.merging(change) { _, new in new }))
        }

        let windows = AppWindowCoordinator(focus: .init())
        windows.open(route)
        XCTAssertEqual(windows.waiting, route)
        let main = NavigationService()
        main.select(.publicGames)
        windows.connect(main, owner: UUID()) {}
        windows.deliverWaitingRoute()
        XCTAssertTrue(main.hasReceivedExternalRoute)
        XCTAssertEqual(main.rootView, .home)
        XCTAssertFalse(main.isLoadingTabGame)
        XCTAssertNil(windows.waiting)
    }

    @MainActor
    func testOnlyTheLatestColdTapReachesTheFirstMainWindow() throws {
        var requests = 0
        let windows = AppWindowCoordinator(focus: .init()) { _ in requests += 1 }
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 21)))
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 22)))
        XCTAssertEqual(requests, 0, "The first system window may already be the intended destination.")
        let unrelated = NavigationService(gameWindow: .game(55))
        windows.connect(unrelated, owner: UUID()) { XCTFail("Wrong game") }
        windows.deliverWaitingRoute()
        XCTAssertEqual(windows.waiting?.ogsGameID, 22)
        XCTAssertEqual(requests, 1)
        let main = NavigationService()
        var activations = 0
        windows.connect(main, owner: UUID()) { activations += 1 }
        windows.deliverWaitingRoute()
        let ticket = main.stack(for: .home).pages[.homeGame]?.ticket
        XCTAssertEqual(main.gameLoading(in: .home), 22)
        XCTAssertNil(windows.waiting)
        windows.deliverWaitingRoute()
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(main.stack(for: .home).pages[.homeGame]?.ticket, ticket)
        XCTAssertFalse(unrelated.isLoadingTabGame)
    }

    @MainActor
    func testColdTapCanGoStraightToTheRestoredGameWithoutOpeningAMainWindow() throws {
        let windows = AppWindowCoordinator(focus: .init()) { _ in XCTFail("No main needed") }
        let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 31))
        windows.open(route)
        let restored = NavigationService(gameWindow: .game(31))
        var activations = 0
        windows.connect(restored, owner: UUID()) { activations += 1 }
        windows.deliverWaitingRoute()
        XCTAssertEqual(activations, 1)
        XCTAssertNil(windows.waiting)
        XCTAssertFalse(restored.isLoadingTabGame)
    }

    @MainActor
    func testAfterClosingTheLastWindowATapCanRetryAFailedActivationWithoutLosingItsRoute() throws {
        var failures = [() -> Void]()
        let windows = AppWindowCoordinator(focus: .init()) { failures.append($0) }
        let original = NavigationService(), owner = UUID()
        windows.connect(original, owner: owner) { XCTFail("Closed") }
        windows.disconnect(original.announcerWindow, owner: owner)
        let first = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 31))
        let latest = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 32))
        windows.open(first)
        windows.open(latest)
        XCTAssertEqual(failures.count, 1)
        let failure = try XCTUnwrap(failures.first)
        failure()
        XCTAssertEqual(windows.waiting, latest)
        windows.open(latest)
        failure()
        windows.deliverWaitingRoute()
        XCTAssertEqual(failures.count, 2, "A stale callback cannot cancel a newer window request.")
        let replacement = NavigationService()
        windows.connect(replacement, owner: UUID()) {}
        windows.deliverWaitingRoute()
        XCTAssertNil(windows.waiting)
        XCTAssertEqual(replacement.gameLoading(in: .home), 32)
        XCTAssertFalse(original.isLoadingTabGame)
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
        XCTAssertFalse(a.isLoadingTabGame)
        XCTAssertEqual(b.gameLoading(in: .home), 42)
        let url = try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 17)?.url())
        XCTAssertTrue(windows.handle(url: url, from: a))
        XCTAssertEqual(a.gameLoading(in: .publicGames), 17)
        XCTAssertEqual(b.gameLoading(in: .home), 42)
        XCTAssertEqual(activations, ["b"])
        focus.update(a.announcerWindow, owner: ownerA, activation: .active, focused: true)
        focus.update(b.announcerWindow, owner: ownerB, activation: .background)
        focus.update(a.announcerWindow, owner: ownerA, activation: .background)
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 43)))
        XCTAssertEqual(activations, ["b", "a"])
        XCTAssertEqual(a.gameLoading(in: .home), 43)
        XCTAssertEqual(b.gameLoading(in: .home), 42)
    }

    @MainActor
    func testNotificationRaisesAnOpenBoardBeforeReplacingTheFrontWindow() throws {
        let focus = AppAnnouncerWindowRegistry()
        let windows = AppWindowCoordinator(focus: focus)
        let study = NavigationService(), front = NavigationService()
        let a = UUID(), b = UUID()
        var activated: [String] = []
        windows.connect(study, owner: a) { activated.append("study") }
        windows.connect(front, owner: b) { activated.append("front") }
        focus.update(study.announcerWindow, owner: a, activation: .active, focused: true)
        focus.update(front.announcerWindow, owner: b, activation: .active, focused: true)
        let board = NavigationProbe.game(71), other = NavigationProbe.game(72)
        study.showHomeGame(board)
        front.showHomeGame(other)
        let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 71))
        let ticket = try XCTUnwrap(study.stack(for: .home).pages[.homeGame]?.ticket)
        windows.open(route)
        XCTAssertEqual(activated, ["study"])
        XCTAssertFalse(study.isLoadingTabGame)
        XCTAssertFalse(front.isLoadingTabGame)
        XCTAssertEqual(study.stack(for: .home).pages[.homeGame]?.ticket, ticket)
        XCTAssertTrue(front.stack(for: .home).pages[.homeGame]?.game === other)

        let dedicated = NavigationService(gameWindow: .game(71))
        let owner = UUID()
        windows.connect(dedicated, owner: owner) { activated.append("game") }
        windows.open(route)
        XCTAssertEqual(activated.last, "game")
        windows.disconnect(dedicated.announcerWindow, owner: owner)
        study.select(.publicGames)
        windows.open(route)
        XCTAssertEqual(activated.last, "front")
        XCTAssertEqual(front.gameLoading(in: .home), 71)
        XCTAssertEqual(study.rootView, .publicGames)
    }

    @MainActor
    func testNotificationRevealsAStagedMoveOrChoosesAnotherMainWindow() throws {
        let focus = AppAnnouncerWindowRegistry()
        let windows = AppWindowCoordinator(focus: focus) { _ in XCTFail("Both games have room") }
        let front = NavigationService(), other = NavigationService()
        let a = UUID(), b = UUID()
        var raised: [String] = []
        windows.connect(other, owner: a) { raised.append("other") }
        windows.connect(front, owner: b) { raised.append("front") }
        focus.update(other.announcerWindow, owner: a, activation: .active, focused: true)
        focus.update(front.announcerWindow, owner: b, activation: .active, focused: true)
        front.showHomeGame(NavigationProbe.game(81))
        let home = front.stack(for: .home)
        let ticket = try XCTUnwrap(home.pages[.homeGame]?.ticket)
        home.reportGameEdit(.init(ticket: ticket, kind: .stone), owner: UUID())
        front.select(.publicGames)

        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 82)))
        XCTAssertEqual(raised, ["other"])
        XCTAssertEqual(other.gameLoading(in: .home), 82)
        XCTAssertEqual(front.rootView, .publicGames)
        XCTAssertFalse(front.isLoadingTabGame)
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 81)))
        XCTAssertEqual(raised, ["other", "front"])
        XCTAssertEqual(front.rootView, .home)
        XCTAssertFalse(front.isLoadingTabGame)
        XCTAssertEqual(home.pages[.homeGame]?.ticket, ticket)
        XCTAssertTrue(home.hasStagedStone)
    }

    @MainActor
    func testNotificationWaitsForANewMainInsteadOfClearingAStagedMove() throws {
        var requests = 0
        let windows = AppWindowCoordinator(focus: .init()) { _ in requests += 1 }
        let front = NavigationService()
        windows.connect(front, owner: UUID()) { XCTFail("This window has an unfinished move") }
        front.showHomeGame(NavigationProbe.game(83))
        let home = front.stack(for: .home)
        home.reportGameEdit(.init(ticket: try XCTUnwrap(home.pages[.homeGame]?.ticket), kind: .stone), owner: UUID())
        front.home.showingNewGameView = true
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 83)))
        XCTAssertEqual(windows.waiting?.ogsGameID, 83, "Do not dismiss the form over the same game")
        let latest = try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 84))
        windows.open(latest)
        XCTAssertEqual(windows.waiting, latest)
        XCTAssertEqual(requests, 1)

        let other = NavigationService()
        windows.connect(other, owner: UUID()) {}
        windows.deliverWaitingRoute()
        XCTAssertEqual(other.gameLoading(in: .publicGames), 84)
        XCTAssertNil(windows.waiting)
        XCTAssertFalse(front.isLoadingTabGame)
        XCTAssertTrue(front.home.showingNewGameView)
        XCTAssertTrue(home.hasStagedStone)
    }

    @MainActor
    func testWidgetLinksKeepTheReceivingWindowsPendingStone() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let receiver = NavigationService(), other = NavigationService()
        var raised = 0
        windows.connect(receiver, owner: UUID()) { XCTFail("The system delivered the URL here") }
        windows.connect(other, owner: UUID()) { raised += 1 }
        receiver.showHomeGame(NavigationProbe.game(85))
        let home = receiver.stack(for: .home)
        let ticket = try XCTUnwrap(home.pages[.homeGame]?.ticket)
        home.reportGameEdit(.init(ticket: ticket, kind: .stone), owner: UUID())
        receiver.select(.publicGames)

        let same = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 85)?.url())
        XCTAssertTrue(windows.handle(url: same, from: receiver))
        XCTAssertEqual(receiver.rootView, .home)
        XCTAssertFalse(receiver.isLoadingTabGame)
        XCTAssertEqual(raised, 0)

        let another = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 86)?.url())
        XCTAssertTrue(windows.handle(url: another, from: receiver))
        XCTAssertEqual(other.gameLoading(in: .home), 86)
        XCTAssertFalse(receiver.isLoadingTabGame)
        XCTAssertEqual(raised, 1)

        let list = try XCTUnwrap(AppRoute(rootView: .home)?.url())
        XCTAssertTrue(windows.handle(url: list, from: receiver))
        XCTAssertEqual(raised, 2)
        XCTAssertFalse(other.isLoadingTabGame)
        XCTAssertEqual(other.rootView, .home)
        XCTAssertEqual(home.pages[.homeGame]?.ticket, ticket)
        XCTAssertTrue(home.hasStagedStone)
    }

    @MainActor
    func testProfileGameOnAnotherTabKeepsItsStoneWhenAWidgetOrNotificationOpens() throws {
        var requests = 0, activations = 0
        let windows = AppWindowCoordinator(focus: .init()) { _ in requests += 1 }
        let main = NavigationService()
        windows.connect(main, owner: UUID()) { activations += 1 }
        main.select(.publicGames)
        let tab = main.stack(for: .publicGames)
        tab.openProfile(playerID: 101)
        tab.openGame(NavigationProbe.game(93), using: main)
        let ticket = try XCTUnwrap(tab.pages[.game(93)]?.ticket)
        let owner = UUID()
        tab.reportGameEdit(.init(ticket: ticket, kind: .stone), owner: owner)
        main.select(.home)
        let path = tab.path
        let same = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 93))
        XCTAssertEqual(main.placement(forGameLink: same), .staged(.publicGames))
        XCTAssertTrue(windows.handle(url: try XCTUnwrap(same.url()), from: main))
        XCTAssertEqual(main.rootView, .publicGames)
        XCTAssertEqual(activations, 0)
        XCTAssertFalse(main.isLoadingTabGame)
        XCTAssertEqual(tab.pages[.game(93)]?.ticket, ticket)

        // A turn shortcut changes only Home and should still work there.
        main.visitTurn(NavigationProbe.game(94))
        XCTAssertEqual(main.rootView, .home)
        XCTAssertEqual(main.stack(for: .home).pages[.homeGame]?.gameID, 94)
        windows.open(same)
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(main.rootView, .publicGames)
        XCTAssertEqual(requests, 0)

        let other = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 95))
        windows.open(other)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(windows.waiting, other)
        XCTAssertEqual(tab.path, path)
        XCTAssertTrue(main.hasStagedStone)
        tab.reportGameEdit(nil, owner: owner)
        XCTAssertFalse(main.hasStagedStone)
        windows.deliverWaitingRoute()
        XCTAssertEqual(main.gameLoading(in: .home), 95)
    }

    @MainActor
    func testAProfileOverThePendingBoardOrAPresentedStackIsNeverDiscarded() throws {
        var requests = 0
        let windows = AppWindowCoordinator(focus: .init()) { _ in requests += 1 }
        let main = NavigationService()
        windows.connect(main, owner: UUID()) { XCTFail("The only main window is busy") }
        let tab = main.stack(for: .privateMessages)
        tab.openGame(NavigationProbe.game(96), using: main)
        let ticket = try XCTUnwrap(tab.pages[.game(96)]?.ticket)
        tab.reportGameEdit(.init(ticket: ticket, kind: .stone), owner: UUID())
        tab.openProfile(playerID: 102)
        let path = tab.path
        let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 96))
        windows.open(route)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(windows.waiting, route)
        XCTAssertEqual(tab.path, path)
        XCTAssertNil(main.stagedGameTab(96))
        tab.reset()
        XCTAssertFalse(main.hasStagedStone)

        let sheet = StackRouter()
        main.hostAppeared(UUID(), of: sheet, inSelectedTab: true)
        sheet.openGame(NavigationProbe.game(97), using: main)
        sheet.reportGameEdit(.init(ticket: try XCTUnwrap(sheet.pages[.game(97)]?.ticket), kind: .stone), owner: UUID())
        let list = try XCTUnwrap(AppRoute(rootView: .home))
        windows.open(list, from: main)
        XCTAssertEqual(windows.waiting, list)
        XCTAssertEqual(sheet.stagedGameOnTop, 97)
        XCTAssertTrue(main.hasStagedStone)
        XCTAssertNil(main.stagedGameTab(97))
        main.windowClosed()
        XCTAssertFalse(main.hasStagedStone)
    }

    @MainActor
    func testWidgetSkipsAChallengeOnAnUnselectedTabUntilTheDraftIsClosed() throws {
        let windows = AppWindowCoordinator(focus: .init()) { _ in XCTFail("A spare main window is open") }
        let main = NavigationService(), spare = NavigationService()
        var activations: [String] = []
        windows.connect(spare, owner: UUID()) { activations.append("spare") }
        windows.connect(main, owner: UUID()) { activations.append("main") }
        let tab = main.stack(for: .privateMessages)
        tab.openChallenge(for: OGSUser(username: "White", id: 19))
        let draft = try XCTUnwrap(tab.drafts.values.first)
        draft.gameName = "Saturday"
        tab.openOpponentPicker(for: draft)
        let path = tab.path
        main.select(.publicGames)
        let url = try XCTUnwrap(AppRoute(rootView: .home)?.url())
        XCTAssertTrue(windows.handle(url: url, from: main))
        XCTAssertEqual(activations, ["spare"])
        XCTAssertTrue(spare.hasReceivedExternalRoute)
        XCTAssertFalse(main.hasReceivedExternalRoute)
        XCTAssertEqual(main.rootView, .publicGames)
        XCTAssertEqual(tab.path, path)
        XCTAssertTrue(tab.drafts[draft.id] === draft)
        XCTAssertEqual(draft.gameName, "Saturday")

        tab.reset()
        XCTAssertTrue(windows.handle(url: url, from: main))
        XCTAssertTrue(main.hasReceivedExternalRoute)
        XCTAssertEqual(main.rootView, .home)
        XCTAssertEqual(activations, ["spare"])
    }

    @MainActor
    func testNotificationLeavesASheetOwnedFormAndDoesNotRetainItsDraft() throws {
        var requests = 0
        let windows = AppWindowCoordinator(focus: .init()) { _ in requests += 1 }
        let main = NavigationService(), sheet = StackRouter(), host = UUID()
        windows.connect(main, owner: UUID()) { XCTFail("Leave the custom form open") }
        main.home.showingNewGameView = true
        main.hostAppeared(host, of: sheet, inSelectedTab: true)
        var draft: ChallengeDraft? = ChallengeDraft()
        sheet.formDraft = draft
        let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 82))
        windows.open(route)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(windows.waiting, route)
        XCTAssertTrue(main.home.showingNewGameView)
        XCTAssertFalse(main.isLoadingTabGame)
        let other = NavigationService()
        windows.connect(other, owner: UUID()) {}
        windows.deliverWaitingRoute()
        XCTAssertNil(windows.waiting)
        XCTAssertEqual(other.gameLoading(in: .home), 82)
        XCTAssertTrue(sheet.formDraft === draft)
        sheet.hostDisappeared(host)
        XCTAssertFalse(main.hasWorkToPreserve)
        main.hostAppeared(host, of: sheet, inSelectedTab: true)
        XCTAssertTrue(main.hasWorkToPreserve)
        draft = nil
        XCTAssertNil(sheet.formDraft)
        XCTAssertFalse(main.hasWorkToPreserve)
    }

    @MainActor
    func testAHomeLinkLeavesTheDemoIntactOnlyWhenAnotherWindowCanTakeIt() throws {
        let home = try XCTUnwrap(AppRoute(rootView: .home))
        let main = NavigationService(), board = NSObject()
        main.demoGames.open(board)
        let windows = AppWindowCoordinator(focus: .init())
        windows.connect(main, owner: UUID()) { XCTFail("Keep the demo open") }
        windows.open(home, from: main)
        XCTAssertEqual(windows.waiting, home)
        XCTAssertTrue(main.demoGames.presentation === board)
        XCTAssertFalse(main.hasReceivedExternalRoute)

        let phone = AppWindowCoordinator(focus: .init(), supportsMultipleScenes: false) { _ in
            XCTFail("The only window has to handle the link")
        }
        phone.connect(main, owner: UUID()) {}
        phone.open(home, from: main)
        XCTAssertTrue(main.hasReceivedExternalRoute)
        XCTAssertNil(main.demoGames.presentation)
        XCTAssertNil(phone.waiting)
    }

    @MainActor
    func testLinkFromADedicatedWindowWaitsForASafeMainWindow() throws {
        var requests = 0
        let windows = AppWindowCoordinator(focus: .init()) { _ in requests += 1 }
        let main = NavigationService(), game = NavigationService(gameWindow: .game(87))
        windows.connect(main, owner: UUID()) { XCTFail("Home has a pending move") }
        windows.connect(game, owner: UUID()) { XCTFail("This is a different game") }
        main.showHomeGame(NavigationProbe.game(88))
        let home = main.stack(for: .home)
        home.reportGameEdit(.init(ticket: try XCTUnwrap(home.pages[.homeGame]?.ticket), kind: .stone), owner: UUID())
        let route = try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 89))
        XCTAssertTrue(windows.handle(url: try XCTUnwrap(route.url()), from: game))
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(windows.waiting, route)
        let replacement = NavigationService()
        windows.connect(replacement, owner: UUID()) {}
        windows.deliverWaitingRoute()
        XCTAssertEqual(replacement.gameLoading(in: .publicGames), 89)
        XCTAssertNil(windows.waiting)
        XCTAssertFalse(main.isLoadingTabGame)
        XCTAssertTrue(home.hasStagedStone)
    }

    @MainActor
    func testExplicitLinkAndSingleWindowRoutingKeepTheirOriginalSemantics() throws {
        let shown = NavigationService(), receiver = NavigationService()
        shown.showHomeGame(NavigationProbe.game(73))
        let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 73))
        let windows = AppWindowCoordinator(focus: .init())
        windows.connect(shown, owner: UUID()) { XCTFail("URL has a receiving window") }
        windows.connect(receiver, owner: UUID()) {}
        windows.open(route, from: receiver)
        XCTAssertEqual(receiver.gameLoading(in: .home), 73)
        XCTAssertFalse(shown.isLoadingTabGame)

        XCTAssertTrue(shown.displaysGame(73))
        shown.home.showingNewGameView = true
        XCTAssertFalse(shown.displaysGame(73))
        shown.home.showingNewGameView = false
        let phone = AppWindowCoordinator(focus: .init(), supportsMultipleScenes: false)
        phone.connect(shown, owner: UUID()) {}
        phone.open(route)
        XCTAssertEqual(shown.homesGame?.ogsID, 73)
        XCTAssertTrue(shown.displaysGame(73), "A link reuses a game the page already shows.")
    }

    @MainActor
    func testADedicatedGameWinsWithoutReopeningOrNavigatingTheWrongGame() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let main = NavigationService(), detached = NavigationService(gameWindow: .game(22))
        var activations = [String]()
        windows.connect(main, owner: UUID()) { activations.append("main") }
        windows.connect(detached, owner: UUID()) { activations.append("game") }
        main.home.showingNewGameView = true
        var reveals = 0
        let subscription = detached.dedicatedGameRevealed.sink { reveals += 1 }
        let game = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 22))
        windows.open(game)
        XCTAssertTrue(windows.handle(url: try XCTUnwrap(game.url()), from: main))
        XCTAssertEqual(activations, ["game", "game"])
        XCTAssertEqual(reveals, 2, "A previously failed game gets a new chance on each open")
        subscription.cancel()
        XCTAssertFalse(main.isLoadingTabGame)
        XCTAssertTrue(main.home.showingNewGameView)
        XCTAssertFalse(detached.isLoadingTabGame)
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 99)), from: detached)
        XCTAssertEqual(activations.last, "main")
        XCTAssertEqual(main.gameLoading(in: .home), 99)
        XCTAssertFalse(detached.isLoadingTabGame)
    }

    @MainActor
    func testTargetingADedicatedGameRevealsItsBoardOnly() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let game = NavigationService(gameWindow: .game(22)), other = NavigationService(gameWindow: .game(23))
        let board = StackRouter(), second = StackRouter(), sheet = StackRouter()
        board.openRelatedGame = { _, _ in XCTFail("The original board already exists") }
        second.openRelatedGame = { _, _ in XCTFail("The other board must stay put") }
        game.hostAppeared(UUID(), of: board, inSelectedTab: true)
        game.hostAppeared(UUID(), of: sheet, inSelectedTab: true)
        other.hostAppeared(UUID(), of: second, inSelectedTab: true)
        let user = OGSUser(username: "Black", id: 18)
        for stack in [board, second, sheet] { stack.openProfile(user) }
        board.openHistory(for: user)
        var raised = 0
        windows.connect(game, owner: UUID()) { raised += 1 }
        windows.connect(other, owner: UUID()) { XCTFail("Wrong game window") }

        let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 22))
        windows.open(route)
        XCTAssertTrue(board.path.isEmpty)
        XCTAssertEqual(second.path, [.profile(playerID: user.id, selectionID: nil)])
        XCTAssertEqual(sheet.path, second.path)
        board.openProfile(user)
        XCTAssertTrue(windows.handle(url: try XCTUnwrap(route.url()), from: other))
        XCTAssertTrue(board.path.isEmpty)
        XCTAssertEqual(raised, 2)
        XCTAssertFalse(game.isLoadingTabGame)
    }

    @MainActor
    func testTargetingAGameProtectsItsSheetConversationAndChallengeDraft() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let game = NavigationService(gameWindow: .game(22))
        let board = StackRouter(), host = UUID()
        board.openRelatedGame = { _, _ in XCTFail("Unexpected launch") }
        windows.connect(game, owner: UUID()) {}
        let user = OGSUser(username: "White", id: 19)
        board.openProfile(user)
        let profile = board.path
        game.hostAppeared(host, of: board, inSelectedTab: false)
        XCTAssertTrue(windows.focusGame(.game(22)))
        XCTAssertEqual(board.path, profile)
        game.hostAppeared(host, of: board, inSelectedTab: true)
        game.main.accountSheet = .settings
        XCTAssertTrue(windows.focusGame(.game(22)))
        XCTAssertEqual(board.path, profile)
        game.main.accountSheet = nil
        for covered in [profile + [.conversation(user.id)], [.profile(playerID: user.id, selectionID: UUID())]] {
            board.swiftUIWrites(covered)
            XCTAssertTrue(windows.focusGame(.game(22)))
            XCTAssertEqual(board.path, covered)
        }
        board.swiftUIWrites(profile)
        board.openChallenge(for: user)
        let draft = try XCTUnwrap(board.drafts.values.first)
        board.openProfile(playerID: 100)
        let editing = board.path
        XCTAssertTrue(windows.focusGame(.game(22)))
        XCTAssertEqual(board.path, editing)
        XCTAssertTrue(board.drafts[draft.id] === draft)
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
        XCTAssertEqual(main.gameLoading(in: .home), 51)
    }

    func testAnotherWindowDeletingAVariationReturnsItsReaderToTheNearestSurvivingMove() throws {
        let game = Game(width: 9, height: 9, blackName: "Black", whiteName: "White", gameId: .OGS(20))
        let fork = try game.makeMove(move: .placeStone(1, 1))
        let live = try game.makeMove(move: .placeStone(1, 2))
        let branch = try game.makeMove(move: .placeStone(2, 2), fromAnalyticsPosition: fork)
        let leaf = try game.makeMove(move: .placeStone(2, 3), fromAnalyticsPosition: branch)
        let marks = [BoardPoint(row: 0, column: 0): BoardMarkup(label: "A")]
        let reader = GameWindowStudy(position: leaf, preferred: [ObjectIdentifier(fork): branch],
                                     markups: [ObjectIdentifier(fork): marks, ObjectIdentifier(leaf): marks])
        let tree = game.moveTree
        XCTAssertEqual(reader.reconciled(in: tree, live: live), reader)
        XCTAssertTrue(tree.removeBranch(startingAt: branch) === fork)
        let recovered = reader.reconciled(in: tree, live: live)
        XCTAssertTrue(recovered.position === fork)
        XCTAssertTrue(recovered.preferred.isEmpty)
        XCTAssertEqual(recovered.markups, [ObjectIdentifier(fork): marks])
        let next = try game.makeMove(move: .placeStone(3, 3), fromAnalyticsPosition: try XCTUnwrap(recovered.position))
        XCTAssertTrue(tree.contains(next))
        let replacement = MoveTree(position: live)
        XCTAssertTrue(reader.reconciled(in: replacement, live: live).position === live)
    }

    func testAnAnalysisBranchOrMarksOffScreenNeedProtectionButPlaybackDoesNot() throws {
        let start = BoardPosition(width: 9, height: 9)
        let tree = MoveTree(position: start)
        let recorded = tree.register(newPosition: try start.makeMove(move: .placeStone(2, 2)),
                                     fromPosition: start, mainBranch: true)
        let variation = tree.register(newPosition: try start.makeMove(move: .placeStone(4, 4)),
                                      fromPosition: start, mainBranch: false)
        let playback = GameWindowStudy(position: recorded, preferred: [:], markups: [:])
        let branch = GameWindowStudy(position: variation, preferred: [:], markups: [:])
        let marks = [ObjectIdentifier(start): [BoardPoint(row: 0, column: 0): BoardMarkup(label: "A")]]
        let annotated = GameWindowStudy(position: recorded, preferred: [:], markups: marks)
        XCTAssertFalse(playback.hasEdits(in: tree))
        XCTAssertTrue(branch.hasEdits(in: tree))
        XCTAssertTrue(annotated.hasEdits(in: tree))
        XCTAssertFalse(branch.hasEdits(in: MoveTree(position: start)), "A replaced game has its own tree")
    }

    @MainActor
    func testALinkReturnsToTheLocalStudyAndOtherNotificationsUseASpareWindow() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let main = NavigationService(), spare = NavigationService()
        windows.connect(main, owner: UUID()) { XCTFail("Keep the study intact") }
        windows.connect(spare, owner: UUID()) {}
        main.showHomeGame(NavigationProbe.game(73))
        let stack = main.stack(for: .home), owner = UUID()
        let ticket = try XCTUnwrap(stack.pages[.homeGame]?.ticket)
        stack.reportGameEdit(.init(ticket: ticket, kind: .study), owner: owner)
        XCTAssertTrue(main.hasWorkToPreserve)
        XCTAssertFalse(main.hasStagedHomeStone, "A variation is not an unplayed online stone")
        main.select(.publicGames)
        let same = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 73))
        windows.open(same, from: main)
        XCTAssertEqual(main.rootView, .home)
        XCTAssertFalse(main.isLoadingTabGame)
        XCTAssertEqual(stack.pages[.homeGame]?.ticket, ticket)
        let other = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 74))
        windows.open(other, from: main)
        XCTAssertEqual(spare.gameLoading(in: .home), 74)
        XCTAssertFalse(main.hasReceivedExternalRoute)
        stack.reportGameEdit(.init(ticket: ticket, kind: .stone), owner: owner)
        XCTAssertTrue(main.hasStagedHomeStone)
        stack.reportGameEdit(nil, owner: owner)
        XCTAssertFalse(main.hasWorkToPreserve)
        windows.open(other, from: main)
        XCTAssertEqual(main.gameLoading(in: .home), 74)
    }

    func testEditsWhileOpeningAStudyKeepTheSourcePage() {
        let a = BoardPosition(width: 9, height: 9), b = BoardPosition(width: 9, height: 9)
        let key = ObjectIdentifier(a)
        let marks = [key: [BoardPoint(row: 2, column: 2): BoardMarkup(label: "A")]]
        let sent = GameWindowStudy(position: a, preferred: [key: b], markups: marks)
        XCTAssertEqual(sent, GameWindowStudy(position: a, preferred: [key: b], markups: marks))
        XCTAssertNotEqual(sent, GameWindowStudy(position: b, preferred: [key: b], markups: marks))
        XCTAssertNotEqual(sent, GameWindowStudy(position: a, preferred: [key: a], markups: marks))
        XCTAssertNotEqual(sent, GameWindowStudy(position: a, preferred: [:], markups: marks))
        XCTAssertNotEqual(sent, GameWindowStudy(position: a, preferred: [key: b], markups: [:]))
        XCTAssertEqual(GameWindowStudy(position: nil, preferred: [:], markups: [:]),
                       GameWindowStudy(position: nil, preferred: [:], markups: [:]))
    }

    @MainActor
    func testRepeatedGameLinksAndAMoveRequestLaunchOnlyOneWindow() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let key = GameWindowID.game(58)
        let linked = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 58))
        let source = NavigationService()
        var launches: [GameWindowID] = [], raised = 0, moves = 0
        let move = try XCTUnwrap(GameWindowRequest(game: NavigationProbe.game(58), accountID: 7) { moves += 1 })
        windows.requestGameWindow(.game(0)) { launches.append($0) }
        windows.requestGameWindow(.demo(UUID())) { launches.append($0) }
        windows.requestGameWindow(key) { launches.append($0) }
        windows.requestGameWindow(key) { launches.append($0) }
        windows.request(move) { launches.append($0) }
        windows.openLocalGame(linked, in: source) { launches.append($0) }
        XCTAssertFalse(source.isLoadingTabGame)
        XCTAssertNil(windows.opening(key, for: 7), "A link never acquires a later move's handoff.")
        XCTAssertEqual(launches, [key])

        let scene = NavigationService(gameWindow: key), owner = UUID()
        windows.connect(scene, owner: owner) { raised += 1 }
        windows.requestGameWindow(key) { launches.append($0) }
        XCTAssertEqual(raised, 1)
        windows.disconnect(scene.announcerWindow, owner: owner)
        windows.request(move) { launches.append($0) }
        windows.requestGameWindow(key) { launches.append($0) }
        XCTAssertEqual(launches, [key, key])
        XCTAssertEqual(windows.opening(key, for: 7)?.ticket, move.ticket)
        XCTAssertEqual(moves, 0)
    }

    @MainActor
    func testLinkAndNotificationWaitForTheRequestedGameInsteadOfReplacingAForm() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let main = NavigationService(), key = GameWindowID.game(73)
        windows.connect(main, owner: UUID()) { XCTFail("The new game form is still open") }
        main.home.showingNewGameView = true
        windows.requestGameWindow(key) { XCTAssertEqual($0, key) }
        let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 73))
        windows.open(route)
        XCTAssertEqual(windows.waiting, route)
        XCTAssertTrue(windows.handle(url: try XCTUnwrap(route.url()), from: main))
        XCTAssertEqual(windows.waiting, route)
        XCTAssertFalse(main.isLoadingTabGame)

        var raised = 0
        let game = NavigationService(gameWindow: key)
        windows.connect(game, owner: UUID()) { raised += 1 }
        windows.deliverWaitingRoute()
        windows.deliverWaitingRoute()
        XCTAssertEqual(raised, 1)
        XCTAssertTrue(main.home.showingNewGameView)
        XCTAssertFalse(main.isLoadingTabGame)
        XCTAssertNil(windows.waiting)
    }

    @MainActor
    func testAbandonedGameLaunchDeliversOnlyTheLatestMatchingTap() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let main = NavigationService()
        var raised = 0
        windows.connect(main, owner: UUID()) { raised += 1 }
        let first = try XCTUnwrap(GameWindowRequest(game: NavigationProbe.game(71), accountID: 7) {
            XCTFail("No handoff was confirmed")
        })
        let second = try XCTUnwrap(GameWindowRequest(game: NavigationProbe.game(72), accountID: 7) {
            XCTFail("No handoff was confirmed")
        })
        windows.request(first) { _ in }
        windows.request(second) { _ in }
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 71)))
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 72)))
        windows.cancel(.game(71), ticket: first.ticket)
        windows.cancel(.game(72), ticket: first.ticket)
        XCTAssertEqual(raised, 0)
        XCTAssertEqual(windows.waiting?.ogsGameID, 72)
        windows.cancel(.game(72), ticket: second.ticket)
        windows.cancel(.game(72), ticket: second.ticket)
        XCTAssertEqual(raised, 1)
        XCTAssertEqual(main.gameLoading(in: .home), 72)
        XCTAssertNil(windows.waiting)
    }

    @MainActor
    func testRecipientClosingBeforeConfirmationReleasesTheRequestAndProtectsTheSource() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let key = GameWindowID.game(59)
        let board = NavigationProbe.game(59)
        var finishes = 0, launches = 0
        let first = try XCTUnwrap(GameWindowRequest(game: board, accountID: 7) { finishes += 1 })
        windows.request(first) { _ in launches += 1 }
        let recipient = NavigationService(gameWindow: key)
        let oldOwner = UUID(), owner = UUID()
        windows.connect(recipient, owner: oldOwner) {}
        windows.connect(recipient, owner: owner) {}
        windows.disconnect(recipient.announcerWindow, owner: oldOwner)
        XCTAssertEqual(windows.opening(key, for: 7)?.ticket, first.ticket)
        windows.disconnect(recipient.announcerWindow, owner: owner)
        XCTAssertNil(windows.opening(key, for: 7))

        let retry = try XCTUnwrap(GameWindowRequest(game: board, accountID: 7) { finishes += 10 })
        windows.request(retry) { _ in launches += 1 }
        let next = NavigationService(gameWindow: key)
        windows.connect(next, owner: UUID()) {}
        windows.confirm(key, ticket: first.ticket, in: next, account: 7)
        windows.cancel(key, ticket: first.ticket)
        XCTAssertEqual(finishes, 0)
        windows.confirm(key, ticket: retry.ticket, in: next, account: 7)
        XCTAssertEqual(launches, 2)
        XCTAssertEqual(finishes, 10)
    }

    @MainActor
    func testOnlyTheAttachedWindowCanCompleteAMoveOnceForTheOpeningAccount() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let game = NavigationProbe.game(23)
        let id = GameWindowID.game(23)
        var opened = [GameWindowID](), finishes = 0, activations = 0
        let request = try XCTUnwrap(GameWindowRequest(game: game, accountID: 5) { finishes += 1 })
        windows.request(request) { opened.append($0) }
        windows.request(request) { opened.append($0) }
        XCTAssertEqual(opened, [id])
        guard case let .game(received, _)? = windows.opening(id, for: 5)?.content else {
            return XCTFail("The in-memory board was lost")
        }
        XCTAssertTrue(received === game)
        XCTAssertNil(windows.opening(id, for: 6))
        let destination = NavigationService(gameWindow: id)
        windows.confirm(id, ticket: request.ticket, in: destination, account: 5)
        windows.connect(destination, owner: UUID()) { activations += 1 }
        windows.confirm(id, ticket: UUID(), in: destination, account: 5)
        windows.confirm(id, ticket: request.ticket, in: destination, account: 6)
        XCTAssertEqual(finishes, 0)
        windows.confirm(id, ticket: request.ticket, in: destination, account: 5)
        windows.confirm(id, ticket: request.ticket, in: destination, account: 5)
        XCTAssertEqual(finishes, 1)
        XCTAssertNil(windows.opening(id, for: 5))
        windows.request(request) { _ in XCTFail("Game is already open") }
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(finishes, 1, "Focusing cannot consume a new study or pop its page.")
    }

    @MainActor
    func testPublishedDestinationsTrackAttachmentAndIgnoreAStaleOwner() async {
        let windows = AppWindowCoordinator(focus: .init())
        let main = NavigationService()
        let game = NavigationService(gameWindow: .game(17))
        let old = UUID(), new = UUID()
        let attached = expectation(description: "Game has its own window")
        let closed = expectation(description: "Move is available again")
        var changes = [[UUID: GameWindowID]]()
        let observer = windows.$attachedGames.dropFirst().sink { current in
            changes.append(current)
            if current.isEmpty { closed.fulfill() } else { attached.fulfill() }
        }
        defer { observer.cancel() }
        windows.connect(main, owner: UUID()) {}
        windows.connect(game, owner: old) {}
        windows.connect(game, owner: new) {}
        windows.disconnect(game.announcerWindow, owner: old)
        XCTAssertTrue(windows.attachedGames.isEmpty, "Layout must finish before notifying SwiftUI")
        await fulfillment(of: [attached], timeout: 2)
        XCTAssertEqual(windows.attachedGames, [game.announcerWindow: .game(17)])
        windows.disconnect(game.announcerWindow, owner: new)
        await fulfillment(of: [closed], timeout: 2)
        XCTAssertEqual(changes, [[game.announcerWindow: .game(17)], [:]])
    }

    @MainActor
    func testDelayedWindowDoesNotPopANewerHomeSelectionOrADifferentTab() throws {
        let source = NavigationService()
        let stack = source.stack(for: .home)
        source.hostAppeared(UUID(), of: stack, inSelectedTab: true)
        let first = NavigationProbe.game(701), second = NavigationProbe.game(702)
        source.showHomeGame(first)
        let finish = try XCTUnwrap(source.moveCompletion(for: first, on: stack, route: .homeGame))
        source.showHomeGame(second)
        finish()
        XCTAssertTrue(stack.pages[.homeGame]?.game === second)
        let move = try XCTUnwrap(source.moveCompletion(for: second, on: stack, route: .homeGame))
        source.select(.publicGames)
        move()
        XCTAssertTrue(stack.pages[.homeGame]?.game === second)
        source.select(.home)
        source.hostAppeared(UUID(), of: stack, inSelectedTab: true)
        let latest = try XCTUnwrap(source.moveCompletion(for: second, on: stack, route: .homeGame))
        latest()
        XCTAssertTrue(stack.path.isEmpty)
        XCTAssertNil(stack.pages[.homeGame])
    }

    @MainActor
    func testDemoHandoffKeepsTheLivePresentationAndCancellationDoesNotCloseItsSource() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let source = DemoGameCoordinator()
        let board = NSObject()
        source.open(board)
        let key = UUID()
        let show = { @MainActor in GameWindowRequest(demo: board, id: key) { source.close(board) } }
        let cancelled = show()
        windows.request(cancelled) { XCTAssertEqual($0, .demo(key)) }
        windows.cancel(.demo(key), ticket: cancelled.ticket)
        XCTAssertNil(windows.opening(.demo(key), for: nil))
        XCTAssertTrue(source.presentation === board)
        let retry = show()
        windows.request(retry) { XCTAssertEqual($0, .demo(key)) }
        windows.cancel(.demo(key), ticket: cancelled.ticket)
        guard case .demo(let received, let live)? = windows.opening(.demo(key), for: 1)?.content else {
            return XCTFail("The first timeout cancelled a retry")
        }
        XCTAssertTrue(live === board)
        XCTAssertEqual(received, key)
        let destination = NavigationService(gameWindow: .demo(key))
        windows.connect(destination, owner: UUID()) {}
        destination.demoGames.open(live)
        windows.confirm(.demo(key), ticket: retry.ticket, in: destination, account: nil)
        XCTAssertNil(source.presentation)
        XCTAssertTrue(destination.demoGames.presentation === board)
    }

    #if DEBUG
    func testOfflineWindowRestorationRequiresAnExplicitHomeLaunchWithoutCaptureOrReplay() {
        typealias Test = SurroundUITestContract
        let required = [Test.launchArgument, Test.homeStatesLaunchArgument, Test.restoreWindowsLaunchArgument]
        XCTAssertTrue(Test.restoresWindows(in: required))
        for flag in required {
            XCTAssertFalse(Test.restoresWindows(in: required.filter { $0 != flag }), flag)
        }
        for flag in [
            Test.replayMainWindowLaunchArgument, Test.catalystDefaultWindowSizeLaunchArgument,
            Test.screenshotLaunchArgument, Test.compatibilityScreenshotLaunchArgument,
            Test.screenshotWidgetFixtureCleanupLaunchArgument, Test.appReviewPresentationLaunchArgument,
            Test.signedOutOfflineLaunchArgument, Test.activityStateLaunchArgument, Test.demoGameLaunchArgument,
        ] {
            XCTAssertFalse(Test.restoresWindows(in: required + [flag]), flag)
        }
    }
    #endif

    func testWindowModeRestoresOnlySupportedPanelsAndWindowKeysNeverOverlap() throws {
        let id = UUID()
        for key in [GameWindowID.game(11), .demo(id)] {
            XCTAssertEqual(try JSONDecoder().decode(GameWindowID.self, from: JSONEncoder().encode(key)), key)
        }
        let mode = GameWindowMode(chat: true, analysis: true, zen: false)
        XCTAssertEqual(try JSONDecoder().decode(GameWindowMode.self, from: JSONEncoder().encode(mode)), mode)
        let restored = mode.interaction
        XCTAssertTrue(restored.isAnalyzing)
        XCTAssertEqual(restored.isChatVisible, restored.allowsConcurrentPanels)
        XCTAssertNotEqual(GameWindowID.demo(id), .demo(UUID()))
    }

    func testDemoSnapshotRestoresOnlyItsOwnLocalStonesAndTrial() throws {
        let demo = try DemoGame.makeGame()
        try demo.makeMove(move: .placeStone(1, 2))
        let key = UUID()
        let snapshot = DemoWindowSnapshot(id: key, position: demo.currentPosition,
                                          theme: "frostPine", tray: "gameplay")
        let restored = try JSONDecoder().decode(DemoWindowSnapshot.self,
                                                from: JSONEncoder().encode(snapshot))
        let game = try XCTUnwrap(restored.game(for: key))
        XCTAssertEqual(restored, snapshot)
        XCTAssertNil(restored.game(for: UUID()))
        XCTAssertEqual(game.currentPosition.board, demo.currentPosition.board)
        XCTAssertEqual(game.currentPosition.lastMove, .placeStone(1, 2))
        XCTAssertEqual(game.currentPosition.nextToMove, demo.currentPosition.nextToMove)
        let cleared = try DemoGame.makeGame(moves: [])
        let empty = DemoWindowSnapshot(id: key, position: cleared.currentPosition, theme: nil, tray: "theme")
        XCTAssertEqual(empty.game(for: key)?.currentPosition.lastMoveNumber, 0)
    }

    func testSpeechFollowsFocusAndStopsOnceWhenTheLastWindowLeaves() {
        let registry = AppAnnouncerWindowRegistry()
        let first = UUID(), second = UUID(), a = UUID(), b = UUID()
        var heard = [UUID?]()
        let subscription = registry.frontmostChanges.sink { heard.append($0) }
        registry.update(first, owner: a, activation: .active, focused: true)
        registry.update(first, owner: a, activation: .active, focused: true)
        registry.update(second, owner: b, activation: .active, focused: true)
        registry.remove(first, owner: UUID())
        registry.update(second, owner: b, activation: .background)
        registry.remove(first, owner: a)
        registry.remove(second, owner: b)
        subscription.cancel()
        XCTAssertEqual(heard, [nil, first, second, first, nil])
    }

    @MainActor
    func testRelaunchRestoresTheMainGameForItsOwnAccountOnly() throws {
        let mode = GameWindowMode(chat: true, analysis: false, zen: true)
        let saved = MainWindowBookmark(root: .publicGames, accountID: 5, gameID: 8, panels: mode)
        let bookmark = try JSONDecoder().decode(MainWindowBookmark.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(bookmark, saved)
        XCTAssertEqual(bookmark.mode(for: 8, tab: .publicGames), mode)
        XCTAssertNil(bookmark.mode(for: 8, tab: .home))
        XCTAssertNil(bookmark.mode(for: 42, tab: .publicGames))
        let main = NavigationService()
        XCTAssertFalse(main.restoreMainWindow(bookmark, account: nil, hasWaitingRoute: false))
        XCTAssertFalse(main.restoreMainWindow(bookmark, account: 7, hasWaitingRoute: false))
        XCTAssertFalse(main.isLoadingTabGame)
        XCTAssertTrue(main.restoreMainWindow(bookmark, account: 5, hasWaitingRoute: false))
        XCTAssertEqual(main.rootView, .publicGames)
        XCTAssertEqual(main.gameLoading(in: .publicGames), 8)
        XCTAssertFalse(main.restoreMainWindow(bookmark, account: 5, hasWaitingRoute: false))
        let game = NavigationService(gameWindow: .game(100))
        XCTAssertFalse(game.restoreMainWindow(bookmark, account: 5, hasWaitingRoute: false))
        XCTAssertFalse(game.isLoadingTabGame)
    }

    @MainActor
    func testColdRouteCompletionReleasesOtherWindowsToRestoreTheirOwnBookmarks() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let first = NavigationService(), second = NavigationService()
        let saved = MainWindowBookmark(root: .home, accountID: 5, gameID: 24)
        windows.open(try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 42)))
        var ready: [Bool] = []
        let subscription = windows.$waiting.map { $0 == nil }.removeDuplicates().sink { ready.append($0) }
        windows.connect(first, owner: UUID()) { XCTFail("The most recent main should receive the route") }
        windows.connect(second, owner: UUID()) {}
        XCTAssertEqual(ready, [false])
        windows.deliverWaitingRoute()
        XCTAssertEqual(ready, [false, true])
        XCTAssertTrue(first.restoreMainWindow(saved, account: 5, hasWaitingRoute: windows.waiting != nil))
        XCTAssertFalse(second.restoreMainWindow(saved, account: 5, hasWaitingRoute: windows.waiting != nil))
        XCTAssertEqual(first.gameLoading(in: .home), 24)
        XCTAssertEqual(second.gameLoading(in: .home), 42)
        subscription.cancel()
    }

    @MainActor
    func testNoBookmarkCanOverruleAnIncomingRequestOrANewerPick() throws {
        let bookmark = MainWindowBookmark(root: .home, accountID: 1, gameID: 5)
        let main = NavigationService()
        XCTAssertFalse(main.restoreMainWindow(bookmark, account: 1, hasWaitingRoute: true))
        main.handleExternal(try XCTUnwrap(AppRoute(rootView: .home)))
        XCTAssertFalse(main.restoreMainWindow(bookmark, account: 1, hasWaitingRoute: false))
        XCTAssertFalse(main.isLoadingTabGame)
        let early = NavigationService()
        XCTAssertTrue(early.restoreMainWindow(bookmark, account: 1, hasWaitingRoute: false))
        early.handleExternal(try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 7)))
        XCTAssertEqual(early.gameLoading(in: .publicGames), 7)
        let selected = NavigationService()
        selected.showHomeGame(NavigationProbe.game(9))
        XCTAssertFalse(selected.restoreMainWindow(bookmark, account: 1, hasWaitingRoute: false))
        XCTAssertEqual(selected.homesGame?.ogsID, 9)
        for root in [RootView.settings, .about, .forums, .browser, .privateMessages, .profile] {
            XCTAssertNil(MainWindowBookmark(root: root, accountID: nil, gameID: nil).route(for: nil))
        }
        XCTAssertNil(MainWindowBookmark(root: .home, accountID: 1, gameID: -1).route(for: 1))
        XCTAssertNil(MainWindowBookmark(root: .privateMessages, accountID: 1, gameID: 33).route(for: 1))
    }
}
