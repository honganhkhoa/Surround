//
//  AccountSessionTests.swift
//  SurroundTests
//

import SwiftUI
import XCTest

final class AccountSessionTests: XCTestCase {
    @MainActor
    private func makeSession() -> AccountSession {
        AccountSession(ogs: OGSService(previewState: .init()))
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

    func testForegroundNoticesNeverCompeteWithActivityOrTheGameBeingPlayed() throws {
        let turn = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 123))
        func notice(_ focused: GameWindowID?, enabled: Bool = true) -> MacGameNotice {
            .init(route: turn, focusedGame: focused, notificationsEnabled: enabled)
        }
        XCTAssertEqual(notice(nil), .quiet)
        XCTAssertEqual(notice(.game(123)), .quiet)
        XCTAssertEqual(notice(.game(124)), .banner)
        XCTAssertEqual(notice(.demo(UUID())), .banner)
        XCTAssertEqual(notice(.game(124), enabled: false), .quiet)
        XCTAssertEqual(MacGameNotice(route: nil, focusedGame: .game(124), notificationsEnabled: true), .quiet)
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
