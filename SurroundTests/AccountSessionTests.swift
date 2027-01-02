//
//  AccountSessionTests.swift
//  SurroundTests
//

import SwiftUI
import XCTest

final class AccountSessionTests: XCTestCase {
    func testMacNotificationChoicesRequireApprovalForTheCurrentAccount() {
        func options(_ access: MacNotificationOptions.Access = .ready, production: Bool = true,
                     account: Int? = 24, eligible: Bool = true, enabled: Bool = false) -> MacNotificationOptions {
            .init(production: production, account: account, eligible: eligible, enabled: enabled, access: access)
        }
        XCTAssertFalse(options(.checking).canEnable)
        XCTAssertNil(options().notice)
        XCTAssertTrue(options().canApplyGrant(for: 24))
        XCTAssertFalse(options().canApplyGrant(for: 25))
        XCTAssertFalse(options(account: nil).canApplyGrant(for: 24))
        XCTAssertEqual(options(account: nil).notice, .signedOut)
        XCTAssertFalse(options(eligible: false).canEnable)
        XCTAssertEqual(options(eligible: false).notice, .supporter)
        XCTAssertTrue(options(eligible: false, enabled: true).canToggle, "A former supporter can opt out.")
        XCTAssertFalse(options(eligible: false, enabled: true).canEditEvents)
        XCTAssertTrue(options(.denied, enabled: true).canToggle)
        XCTAssertFalse(options(.denied).canToggle)
        XCTAssertEqual(options(production: false).notice, .beta)
        XCTAssertFalse(options(production: false).canEnable)
        XCTAssertFalse(options(production: false, enabled: true).canEditEvents)
        XCTAssertEqual(options(.denied).notice, .denied)
        XCTAssertFalse(options(.denied).canApplyGrant(for: 24))
        XCTAssertFalse(options(.denied, enabled: true).canEditEvents)
        XCTAssertTrue(options(.failed).canEnable, "A failed request can be retried.")
        XCTAssertFalse(options().canEditEvents)
        XCTAssertTrue(options(enabled: true).canEditEvents)
        XCTAssertFalse(options(enabled: true).canApplyGrant(for: 24), "A second callback cannot register again.")
    }

    @MainActor
    private func makeSession() -> AccountSession {
        AccountSession(ogs: OGSService(previewState: .init()))
    }

    @MainActor
    func testFriendshipClaimInMessagesSilencesTheSharedResultInEveryWindow() async {
        let session = makeSession()
        let messages = session.makeNavigation(), main = session.makeNavigation()
        let game = session.makeNavigation(gameWindow: .game(88))
        let notice = OGSFriendshipNotice(action: .accept, user: OGSUser(username: "River", id: 14))
        let decided = expectation(description: "Decide the shared notice once")
        decided.assertForOverFulfill = true
        for window in [game, main, messages] {
            window.friendshipConfirmations.receive(notice, announce: { _ in
                XCTFail("The Messages row took VoiceOver focus")
            }, dismiss: { decided.fulfill() })
        }
        messages.friendshipConfirmations.claim(notice.id)
        await fulfillment(of: [decided], timeout: 2)
    }

    @MainActor
    func testSigningBackInCannotReviveAGameHandoffWhileTheWindowOpens() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let session = AccountSession(ogs: OGSService(previewState: .init()), windows: windows)
        let user = OGSUser(username: "first", id: 101)
        session.ogs.user = user
        let request = try XCTUnwrap(GameWindowRequest(game: NavigationProbe.game(41), accountID: user.id) {
            XCTFail("The previous session cannot close a page")
        })
        let demo = GameWindowRequest(demo: NSObject(), id: UUID()) {}
        windows.request(request) { XCTAssertEqual($0, .game(41)) }
        windows.request(demo) { XCTAssertEqual($0, demo.id) }

        session.ogs.user = OGSUser(username: "renamed", id: user.id)
        XCTAssertEqual(windows.opening(request.id, for: user.id)?.ticket, request.ticket)
        session.ogs.user = nil
        session.ogs.user = user
        XCTAssertNil(windows.opening(request.id, for: user.id))
        XCTAssertEqual(windows.opening(demo.id, for: nil)?.ticket, demo.ticket)
        windows.requestGameWindow(request.id) { _ in XCTFail("UIKit is still opening the first scene") }
        let recipient = session.makeNavigation(gameWindow: request.id)
        let owner = UUID()
        windows.connect(recipient, owner: owner) {}
        windows.confirm(request.id, ticket: request.ticket, in: recipient, account: user.id)
        windows.disconnect(recipient.announcerWindow, owner: owner)
        var reopened = false
        windows.requestGameWindow(request.id) { _ in reopened = true }
        XCTAssertTrue(reopened)
    }

    @MainActor
    func testOneRefreshAcrossWindowsAndOneBackgroundTransition() {
        let session = makeSession()
        let a = UUID(), b = UUID()
        XCTAssertNil(session.update(window: a, phase: .inactive))
        XCTAssertNil(session.update(window: b, phase: .background))
        XCTAssertEqual(session.update(window: a, phase: .active), .foreground(firstLaunch: true))
        XCTAssertNil(session.update(window: a, phase: .active))
        XCTAssertNil(session.update(window: b, phase: .active))
        XCTAssertNil(session.update(window: a, phase: .inactive))
        XCTAssertNil(session.update(window: b, phase: .background))
        XCTAssertNil(session.update(window: a, phase: .active))
        XCTAssertEqual(session.update(window: a, phase: .background), .background)
        XCTAssertNil(session.update(window: a, phase: nil))
        XCTAssertEqual(session.update(window: b, phase: .active), .foreground(firstLaunch: false))
    }

    @MainActor
    func testAccountFocusReturnsWithoutAnotherForegroundTransition() {
        let session = makeSession()
        let first = UUID(), second = UUID()
        XCTAssertEqual(session.update(window: first, phase: .active), .foreground(firstLaunch: true))
        XCTAssertTrue(session.hasActiveWindow)
        XCTAssertNil(session.update(window: second, phase: .active))
        XCTAssertNil(session.update(window: first, phase: .inactive))
        XCTAssertTrue(session.hasActiveWindow)
        XCTAssertNil(session.update(window: second, phase: .inactive))
        XCTAssertFalse(session.hasActiveWindow)
        XCTAssertNil(session.update(window: first, phase: .active))
        XCTAssertTrue(session.hasActiveWindow)
        XCTAssertNil(session.update(window: first, phase: nil))
        XCTAssertFalse(session.hasActiveWindow)
        XCTAssertEqual(session.update(window: second, phase: .background), .background)
    }

    @MainActor
    func testDisconnectWithoutBackgroundAndDuplicateTeardown() {
        let session = makeSession()
        let a = UUID(), b = UUID()
        XCTAssertEqual(session.update(window: a, phase: .active), .foreground(firstLaunch: true))
        XCTAssertNil(session.update(window: b, phase: .inactive))
        XCTAssertNil(session.update(window: a, phase: nil))
        XCTAssertNil(session.update(window: b, phase: .active))
        XCTAssertEqual(session.update(window: b, phase: nil), .background)
        XCTAssertNil(session.update(window: b, phase: nil))
        XCTAssertEqual(session.update(window: a, phase: .active), .foreground(firstLaunch: false))
    }

    @MainActor
    func testSettingsKeepsTheAccountVisibleAfterTheLastMainWindowCloses() {
        let session = makeSession()
        let main = session.makeNavigation(), settings = NavigationService(windowRole: .settings)
        let owner = ViewLifetime(), accessory = ViewLifetime()
        var transitions: [AccountSession.Change] = []
        main.trackAccountVisibility(using: { id, phase in
            if let change = session.update(window: id, phase: phase) { transitions.append(change) }
        }, lifetime: owner)
        main.reportAccountPhase(.active)
        settings.trackAccountVisibility(using: main.accountPhaseUpdate, lifetime: accessory)
        settings.reportAccountPhase(.active)
        main.windowClosed()
        owner.release?()
        XCTAssertEqual(transitions, [.foreground(firstLaunch: true)])

        settings.reportAccountPhase(.background)
        XCTAssertEqual(transitions, [.foreground(firstLaunch: true), .background])
        settings.reportAccountPhase(.active)
        XCTAssertEqual(transitions.last, .foreground(firstLaunch: false))
        accessory.release?()
        settings.windowClosed()
        XCTAssertEqual(transitions, [.foreground(firstLaunch: true), .background,
                                     .foreground(firstLaunch: false), .background])
    }

    @MainActor
    func testSharingAnAccountKeepsWindowNavigationIndependentAndReleasesIt() {
        let session = makeSession()
        let other = session.makeNavigation()
        let messages = other.stack(for: .privateMessages)
        other.select(.privateMessages)
        messages.openProfile(playerID: 87)
        let path = messages.path
        XCTAssertFalse(path.isEmpty)
        weak var released: NavigationService?
        autoreleasepool {
            let window = session.makeNavigation()
            released = window
            XCTAssertNotEqual(window.announcerWindow, other.announcerWindow)
            XCTAssertFalse(window.stack(for: .privateMessages) === messages)
            XCTAssertTrue(window.stack(for: .privateMessages).path.isEmpty)
            window.home.showingNewGameView = true
            XCTAssertFalse(other.home.showingNewGameView)
            window.windowClosed()
        }
        XCTAssertNil(released)
        XCTAssertEqual(other.rootView, .privateMessages)
        XCTAssertEqual(messages.path, path)
        // Both windows use the same account publisher. The remaining
        // account-bound stack still clears on sign-in after the first closes.
        session.ogs.user = OGSUser(username: "new", id: 213)
        XCTAssertTrue(messages.path.isEmpty)
    }

    @MainActor
    func testAccountChangeClearsPrivateDraftsAndReadingPositionsWithoutAMainView() {
        let session = makeSession()
        let user = OGSUser(username: "first", id: 101)
        session.ogs.user = user
        let game = session.makeNavigation(gameWindow: .game(17))
        let settings = NavigationService(windowRole: .settings)
        settings.attach(session.ogs)
        let windows = [session.makeNavigation(), game, settings]
        let drafts = windows.map { $0.conversationDrafts.draft(for: 15, accountID: user.id) }
        let bookmarks = windows.map { $0.conversationDrafts.scrollBookmark(for: 15, accountID: user.id) }
        for (index, draft) in drafts.enumerated() { draft.wrappedValue = "Window \(index)" }
        session.ogs.user = OGSUser(username: "renamed", id: user.id)
        XCTAssertEqual(drafts.map(\.wrappedValue), ["Window 0", "Window 1", "Window 2"])

        session.ogs.user = OGSUser(username: "other", id: 102)
        XCTAssertTrue(drafts.allSatisfy { $0.wrappedValue.isEmpty })
        session.ogs.user = user
        for (index, window) in windows.enumerated() {
            let store = window.conversationDrafts
            XCTAssertTrue(store.draft(for: 15, accountID: user.id).wrappedValue.isEmpty)
            XCTAssertFalse(store.scrollBookmark(for: 15, accountID: user.id) === bookmarks[index])
            store.draft(for: 15, accountID: user.id).wrappedValue = "New draft"
        }
        session.ogs.user = nil
        for window in windows {
            XCTAssertTrue(window.conversationDrafts.draft(for: 15, accountID: user.id).wrappedValue.isEmpty)
        }
    }

    func testForegroundNoticesNeverCompeteWithActivityOrTheGameBeingPlayed() throws {
        let turn = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 123))
        func notice(_ window: NavigationService.WindowRole?, enabled: Bool = true) -> MacGameNotice {
            .init(route: turn, focusedWindow: window, notificationsEnabled: enabled)
        }
        XCTAssertEqual(notice(nil), .quiet, "A visible window may still be attaching")
        XCTAssertEqual(MacGameNotice(route: turn, focusedWindow: nil, notificationsEnabled: true,
                                     hasVisibleScene: false), .banner)
        XCTAssertEqual(MacGameNotice(route: turn, focusedWindow: nil, notificationsEnabled: false,
                                     hasVisibleScene: false), .quiet)
        XCTAssertEqual(MacGameNotice(route: nil, focusedWindow: nil, notificationsEnabled: true,
                                     hasVisibleScene: false), .quiet)
        XCTAssertEqual(notice(.main), .quiet)
        XCTAssertEqual(notice(.game(.game(123))), .quiet)
        XCTAssertEqual(notice(.game(.game(124))), .banner)
        XCTAssertEqual(notice(.game(.demo(UUID()))), .banner)
        XCTAssertEqual(notice(.game(.game(124)), enabled: false), .quiet)
        XCTAssertEqual(notice(.settings), .banner)
        XCTAssertEqual(notice(.settings, enabled: false), .quiet)
        XCTAssertEqual(MacGameNotice(route: nil, focusedWindow: .settings, notificationsEnabled: true), .quiet)

        let challenge = AppRoute(notification: ["rootView": "home", "notificationCategory": "onChallengeReceived"])
        XCTAssertEqual(MacGameNotice(route: challenge, focusedWindow: .main, notificationsEnabled: true), .quiet)
        XCTAssertEqual(MacGameNotice(route: challenge, focusedWindow: .game(.game(123)), notificationsEnabled: true), .banner)
        XCTAssertEqual(MacGameNotice(route: challenge, focusedWindow: .settings, notificationsEnabled: true), .banner)
        XCTAssertEqual(MacGameNotice(route: challenge, focusedWindow: .settings, notificationsEnabled: false), .quiet)
    }

    @MainActor
    func testSettingsTakesFocusWithoutTakingGameNotificationsOrTheirDestination() throws {
        let focus = AppAnnouncerWindowRegistry()
        let windows = AppWindowCoordinator(focus: focus)
        let game = NavigationService(gameWindow: .game(42)), board = UUID()
        let settings = NavigationService(windowRole: .settings), panel = UUID()
        var raised = 0
        windows.connect(game, owner: board) { raised += 1 }
        windows.connect(settings, owner: panel) { XCTFail("Settings must stay out of game routing") }
        let turn = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 42))
        func notice() -> MacGameNotice {
            .init(route: turn, focusedWindow: windows.frontmostNavigation?.windowRole, notificationsEnabled: true)
        }
        focus.update(game.announcerWindow, owner: board, activation: .active, focused: true)
        XCTAssertEqual(notice(), .quiet)
        focus.update(settings.announcerWindow, owner: panel, activation: .active, focused: true)
        XCTAssertTrue(windows.frontmostNavigation === settings)
        XCTAssertEqual(notice(), .banner)
        XCTAssertEqual(raised, 0)
        windows.open(turn)
        XCTAssertEqual(raised, 1)
        XCTAssertFalse(settings.isLoadingTabGame)
        focus.remove(settings.announcerWindow, owner: panel)
        XCTAssertEqual(notice(), .quiet)
    }

    @MainActor
    func testWindowFocusForNoticesDoesNotFollowABackgroundGameOrSelectAnotherScene() {
        let focus = AppAnnouncerWindowRegistry()
        let hub = AppWindowCoordinator(focus: focus)
        let game = NavigationService(gameWindow: .game(42))
        let home = NavigationService()
        let first = UUID(), second = UUID()
        hub.connect(game, owner: first) { XCTFail("Receiving a push must not activate any window") }
        hub.connect(home, owner: second) { XCTFail("Receiving a push must not activate any window") }
        focus.update(game.announcerWindow, owner: first, activation: .active, focused: true)
        XCTAssertTrue(hub.frontmostNavigation === game)
        focus.update(home.announcerWindow, owner: second, activation: .active, focused: true)
        XCTAssertTrue(hub.frontmostNavigation === home)
        focus.update(game.announcerWindow, owner: first, activation: .background)
        hub.disconnect(home.announcerWindow, owner: second)
        XCTAssertNil(hub.frontmostNavigation)
    }
}
