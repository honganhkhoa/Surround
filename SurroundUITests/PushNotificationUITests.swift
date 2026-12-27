import XCTest
import UIKit

#if !targetEnvironment(macCatalyst)
/// A push from end to end: the app registers with a companion server, that
/// server's own job sends through Apple's sandbox, the notification service
/// extension rewrites the text, and a tap on the banner opens the game.
///
/// It needs servers on this Mac and a simulator that can reach Apple, so it
/// skips unless its runner names the servers' address (see TESTING.md). The
/// app launches as a user's does, without the offline fixtures: those leave
/// notifications out. `LocalPushTestServers` keeps it on this Mac.
final class PushNotificationUITests: SurroundJourneyUITestCase {
    private typealias ID = SurroundUITestContract.AccessibilityID

    /// What the runner's stand-in for OGS changes, and what must follow.
    private struct Push {
        let kind: String
        let gameID: Int
        let otherGameID: Int
        let title: String
        /// The extension's wording.
        let body: String
    }

    private let timeRunningOut = Push(
        kind: "timeRunningOut", gameID: 900_000_101, otherGameID: 900_000_102,
        title: "Time running out", body: "You have 12 hours to make your move in the game with Juniper."
    )
    private let yourTurn = Push(
        kind: "yourTurn", gameID: 900_000_102, otherGameID: 900_000_101,
        title: "Your turn", body: "It is your turn in the game with Sparrow."
    )

    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var server: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard let address = ProcessInfo.processInfo.environment["SURROUND_PUSH_TEST_SERVER"] else {
            throw XCTSkip("A real push needs local servers and Apple's sandbox; see TESTING.md.")
        }
        server = try XCTUnwrap(URL(string: address))
    }

    func testABannerOpensItsGameInAnAppInTheBackground() throws {
        let app = try launchRegisteredApp()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        try receiveAndOpen(timeRunningOut, in: app)
    }

    func testABannerStartsAClosedAppInItsGame() throws {
        let app = try launchRegisteredApp()
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        try receiveAndOpen(yourTurn, in: app)
    }

    /// Launches the app and waits until the companion server knows its push
    /// token and the games as they are before the change.
    private func launchRegisteredApp() throws -> XCUIApplication {
        _ = try ask("reset")
        let app = XCUIApplication()
        app.launchArguments = languageLaunchArguments
        registerAppTermination(app)
        app.launch()
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        var answer: [String: Any] = [:]
        let registered = pollUntil(timeout: 60) {
            if allow.exists { allow.tap() }
            answer = (try? ask("state")) ?? [:]
            return answer["ready"] as? Bool == true
        }
        if !registered { keepScreenshot("Not registered", in: app) }
        XCTAssertTrue(registered, "The companion server never got the app's registration and games: \(answer)")
        return app
    }

    private func receiveAndOpen(_ push: Push, in app: XCUIApplication) throws {
        let answer = try ask("send", kind: push.kind)
        XCTAssertEqual(answer["apnsStatuses"] as? [Int], [200], "Apple must take exactly one push: \(answer)")
        // The server's own text can be word for word the extension's, so the
        // runner changes what it sends. Otherwise a banner proves nothing here.
        let sent = try XCTUnwrap((answer["sentBodies"] as? [String])?.first, "The runner must tell the text it sent: \(answer)")
        XCTAssertFalse(sent.contains(push.body), "The text that was sent must differ from the extension's: \(sent)")

        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", push.title, push.body)).firstMatch
        let arrived = banner.exists(within: 30)
        keepScreenshot(arrived ? "Banner" : "No banner", in: app)
        XCTAssertTrue(arrived, "Expected a banner with the extension's text: \(push.body)")
        banner.tap()

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "The banner must bring the app to the front.")
        let game = app.descendants(matching: .any).matching(identifier: ID.gameDetail(push.gameID)).firstMatch
        guard game.exists(within: 20) else {
            keepScreenshot("No game", in: app)
            XCTFail("The banner must open its own game.")
            return
        }
        // The game can appear in the accessibility tree while Home's toolbar is still on screen.
        let options = app.buttons.matching(identifier: ID.gameOptions).firstMatch
        let ready = waitUntilHittable(options, timeout: stateSettleTimeout) && game.exists
        keepScreenshot(ready ? "The game" : "Game controls unavailable", in: app)
        XCTAssertTrue(ready, "The banner's game must stay open with a usable Options button.")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: ID.gameDetail(push.otherGameID)).firstMatch.exists)
    }

    /// Asks the runner's stand-in for OGS to do something, and returns its answer.
    private func ask(_ action: String, kind: String? = nil) throws -> [String: Any] {
        var components = try XCTUnwrap(URLComponents(url: server.appendingPathComponent("push-test/\(action)"), resolvingAgainstBaseURL: false))
        components.queryItems = kind.map { [URLQueryItem(name: "kind", value: $0)] }
        var request = URLRequest(url: try XCTUnwrap(components.url), timeoutInterval: 60)
        request.httpMethod = "POST"
        var result: Result<Data, Error> = .failure(URLError(.timedOut))
        let answered = expectation(description: "The test server answers \(action)")
        URLSession.shared.dataTask(with: request) { data, _, error in
            result = error.map { .failure($0) } ?? .success(data ?? Data())
            answered.fulfill()
        }.resume()
        wait(for: [answered], timeout: 65)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: result.get()) as? [String: Any])
    }
}
#endif
