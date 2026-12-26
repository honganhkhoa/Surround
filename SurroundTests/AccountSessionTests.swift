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
}
