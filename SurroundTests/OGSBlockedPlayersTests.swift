//
//  OGSBlockedPlayersTests.swift
//  SurroundTests
//
//  The account's OGS block list (`me/blocks`), read through a real
//  OGSService on a fake socket and a stubbed HTTP session, and what it
//  hides: game chat, private messages, friend requests and open challenges.
//

import Alamofire
import Combine
import DictionaryCoding
import XCTest

final class OGSBlockedPlayersTests: XCTestCase {
    /// The socket as OGSService sees it. The test delivers server events and
    /// reads what the service asked OGS for.
    private final class FakeWebsocket: OGSWebsocketProtocol {
        var serverEventCallback: ((String, Any?) -> Void)?
        var onConnectTasks: [() -> Void] = []
        var onStatusChanged: (() -> Void)?
        var authenticationConfigProvider: () -> OGSUIConfig? = { nil }
        var authenticated = false
        var opened = false
        var status = OGSWebsocketStatus.disconnected
        var drift = 0.0
        var latency = 0.0
        var authenticatedUserID: Int?
        private(set) var loadedConversations = [Int]()
        /// The peers `chat/pm` went out to. With `echoesPrivateMessages`
        /// each is answered with the message, as OGS answers.
        private(set) var sentPrivateMessagePeers = [Int]()
        var echoesPrivateMessages = false
        var privateMessageTimestamp = 200.0
        var beforePrivateMessageAcknowledgement: (([String: Any]) -> Void)?

        func connect() {}
        func close() {}
        func reconnectIfNeeded() {}
        func closeThenReconnect() {}
        func emit(command: String, data: Any?, resultCallback: OGSWebsocketResultCallback?) {
            if command == "chat/pm/load", let peerID = (data as? [String: Any])?["player_id"] as? Int {
                loadedConversations.append(peerID)
            }
            if command == "chat/pm", let message = data as? [String: Any],
               let peerID = message["player_id"] as? Int {
                sentPrivateMessagePeers.append(peerID)
                if echoesPrivateMessages, let senderID = authenticatedUserID {
                    let acknowledgement: [String: Any] = [
                        "from": ["id": senderID, "username": "player-\(senderID)"],
                        "to": ["id": peerID, "username": "player-\(peerID)"],
                        "message": ["i": message["uid"] ?? "probe.1", "m": message["message"] ?? "", "t": privateMessageTimestamp],
                    ]
                    beforePrivateMessageAcknowledgement?(acknowledgement)
                    resultCallback?(acknowledgement, nil)
                    return
                }
            }
            resultCallback?(nil, nil)
        }

        func deliver(_ name: String, _ data: Any? = nil) {
            serverEventCallback?(name, data)
        }

        func authenticate() {
            deliver("surround/socketAuthenticated")
        }

        /// The web client's `ITC.send("update-blocks", true)`, as OGS relays
        /// it to the account's other connections.
        func deliverBlocksChanged() {
            deliver("itc", ["event": "update-blocks", "data": true])
        }
    }

    private final class IdleScheduler: OGSWebsocketScheduling {
        func async(_ block: @escaping () -> Void) { block() }
        func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> Cancellable { AnyCancellable {} }
        func scheduleRepeating(every interval: TimeInterval, _ block: @escaping () -> Void) -> Cancellable {
            AnyCancellable {}
        }
    }

    /// Answers `me/blocks` as the test says, and anything else with `{}`.
    private final class BlocksURLProtocol: URLProtocol {
        enum Answer {
            case body(String)
            case status(Int)
            /// Keeps the request until `releaseHeld(with:)`.
            case hold
        }

        private static let lock = NSLock()
        private static var answer = Answer.body("[]")
        private static var blocksRequests = 0
        private static var held = [BlocksURLProtocol]()
        /// The answer to `termination-api/players`, where the player cache
        /// is filled from.
        private static var players = "[]"

        /// The service's read keeps its session until the read ends, so a
        /// read still held when a test ends is ended here.
        static func reset() {
            lock.lock()
            let requests = held
            answer = .body("[]")
            blocksRequests = 0
            held = []
            players = "[]"
            lock.unlock()
            requests.forEach { $0.fail() }
        }

        static func answer(_ answer: Answer) {
            lock.lock()
            defer { lock.unlock() }
            self.answer = answer
        }

        static func answerPlayers(_ body: String) {
            lock.lock()
            defer { lock.unlock() }
            players = body
        }

        static var blocksRequestCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return blocksRequests
        }

        static var heldCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return held.count
        }

        static func releaseHeld(with body: String) {
            lock.lock()
            let requests = held
            held = []
            lock.unlock()
            requests.forEach { $0.respond(body) }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            if request.url?.path == "/termination-api/players" {
                Self.lock.lock()
                let players = Self.players
                Self.lock.unlock()
                return respond(players)
            }
            guard request.url?.path == "/api/v1/me/blocks" else { return respond("{}") }
            Self.lock.lock()
            Self.blocksRequests += 1
            let answer = Self.answer
            if case .hold = answer { Self.held.append(self) }
            Self.lock.unlock()
            switch answer {
            case .body(let body): respond(body)
            case .status(let code): respond("", statusCode: code)
            case .hold: break
            }
        }

        private var isStopped = false

        override func stopLoading() {
            Self.lock.lock()
            isStopped = true
            Self.lock.unlock()
        }

        /// Whether the task still waits for an answer. A cancelled task has
        /// been told so by the system already.
        private var isLoading: Bool {
            Self.lock.lock()
            defer { Self.lock.unlock() }
            return !isStopped
        }

        func fail() {
            guard isLoading else { return }
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        }

        func respond(_ body: String, statusCode: Int = 200) {
            guard isLoading else { return }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: statusCode, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { client?.urlProtocol(self, didLoad: Data(body.utf8)) }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private let viewerID = 7
    private let otherAccountID = 8
    /// Ignored: "block_chat".
    private let ignoredID = 11
    /// Only "block_games".
    private let gamesBlockedID = 12
    private let strangerID = 21
    private let moderatorID = 301

    private var cancellables = Set<AnyCancellable>()
    private var preferenceSuites = [String]()

    override func setUp() {
        super.setUp()
        BlocksURLProtocol.reset()
    }

    override func tearDown() {
        cancellables.removeAll()
        BlocksURLProtocol.reset()
        preferenceSuites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        preferenceSuites.removeAll()
        super.tearDown()
    }

    // MARK: Reading `me/blocks`

    func testAListReadsFlagsAsBooleansOrNumbersAndLeavesOutWhatItCannotRead() throws {
        let players = try OGSBlockedPlayer.list(from: Data(#"""
            [
              {"blocked": 11, "block_chat": true, "block_games": false, "block_announcements": false},
              {"blocked": 12, "block_chat": 0, "block_games": 1, "block_announcements": 1},
              {"blocked": "13", "block_chat": true},
              {"block_chat": true},
              {"blocked": 0, "block_chat": true},
              "14",
              {"blocked": 15}
            ]
            """#.utf8))
        XCTAssertEqual(players, [
            OGSBlockedPlayer(playerID: 11, blockChat: true),
            OGSBlockedPlayer(playerID: 12, blockGames: true, blockAnnouncements: true),
            OGSBlockedPlayer(playerID: 15),
        ], "One entry that can't be read must not unblock the others.")
        XCTAssertEqual(try OGSBlockedPlayer.list(from: Data("[]".utf8)), [])
    }

    /// The answer's shape on OGS Beta on 2 Dec 2026: booleans, and the
    /// announcements flag under a name the web client does not use.
    func testAListReadsTheLiveServersShape() throws {
        let players = try OGSBlockedPlayer.list(from: Data(#"""
            [
              {"block_chat": true, "block_games": false, "announcements_blocked": false, "blocked": 11},
              {"block_chat": false, "block_games": true, "announcements_blocked": true, "blocked": 12}
            ]
            """#.utf8))
        XCTAssertEqual(players, [
            OGSBlockedPlayer(playerID: 11, blockChat: true),
            OGSBlockedPlayer(playerID: 12, blockGames: true, blockAnnouncements: true),
        ])
    }

    func testAnAnswerThatIsNotAListIsAnError() {
        XCTAssertThrowsError(try OGSBlockedPlayer.list(from: Data("{}".utf8)))
        XCTAssertThrowsError(try OGSBlockedPlayer.list(from: Data(#"{"detail":"Authentication required"}"#.utf8)))
        XCTAssertThrowsError(try OGSBlockedPlayer.list(from: Data()))
    }

    func testTheStoredListKeepsOGSNamesWhateverTheDecoder() throws {
        let preferences = makePreferences()
        let list = [OGSBlockedPlayer(playerID: 11, blockChat: true), OGSBlockedPlayer(playerID: 12, blockGames: true)]
        preferences[.blockedPlayersByOGSAccountID] = [viewerID: list]
        XCTAssertEqual(preferences[.blockedPlayersByOGSAccountID], [viewerID: list])

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let encoded = try JSONEncoder().encode(list)
        XCTAssertEqual(try decoder.decode([OGSBlockedPlayer].self, from: encoded), list)
        XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains(#""block_chat":true"#))
    }

    // MARK: The list's lifecycle

    func testSocketAuthenticationOverviewAndUpdateBlocksEachReadTheList() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        try signIn(service, as: viewerID)
        XCTAssertEqual(BlocksURLProtocol.blocksRequestCount, 0, "Signing in reads nothing before the socket authenticates.")

        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.authenticate()
        waitUntil("the list read at socket authentication") { service.chatBlockedPlayerIDs == [self.ignoredID] }
        XCTAssertEqual(BlocksURLProtocol.blocksRequestCount, 1)

        // Another kind of message between the account's tabs reads nothing.
        socket.deliver("itc", ["event": "logout", "data": true])
        socket.deliver("itc", "update-blocks")
        XCTAssertEqual(BlocksURLProtocol.blocksRequestCount, 1)

        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID], games: [gamesBlockedID])))
        socket.deliverBlocksChanged()
        waitUntil("the list read after update-blocks") { service.blockedPlayersByID.count == 2 }
        XCTAssertEqual(service.blockedPlayersByID[gamesBlockedID],
                       OGSBlockedPlayer(playerID: gamesBlockedID, blockGames: true))
        XCTAssertEqual(service.chatBlockedPlayerIDs, [ignoredID], "Blocking a player's games does not ignore their chat.")

        // The overview loads at launch and each time the app comes forward.
        BlocksURLProtocol.answer(.body("[]"))
        service.loadOverview()
        waitUntil("the list read with the overview") { service.blockedPlayersByID.isEmpty }
        XCTAssertEqual(BlocksURLProtocol.blocksRequestCount, 3)
    }

    func testAFailedReadOrAnAnswerThatIsNotAListKeepsTheList() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        try signIn(service, as: viewerID)
        var history = [Set<Int>]()
        service.$chatBlockedPlayerIDs.sink { history.append($0) }.store(in: &cancellables)
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.authenticate()
        waitUntil("the first list") { service.chatBlockedPlayerIDs == [self.ignoredID] }

        for (count, answer) in [BlocksURLProtocol.Answer.status(503), .body("{}"), .body("null")].enumerated() {
            BlocksURLProtocol.answer(answer)
            socket.deliverBlocksChanged()
            waitUntil("the request was answered") { BlocksURLProtocol.blocksRequestCount == count + 2 }
            settle()
            XCTAssertEqual(service.chatBlockedPlayerIDs, [ignoredID])
        }

        // A list, even an empty one, is believed.
        BlocksURLProtocol.answer(.body(blocks(chat: [strangerID])))
        socket.deliverBlocksChanged()
        waitUntil("the next list") { service.chatBlockedPlayerIDs == [self.strangerID] }
        XCTAssertEqual(history, [[], [ignoredID], [strangerID]], "No failed read may empty the list on the way.")
        XCTAssertEqual(service.preferences[.blockedPlayersByOGSAccountID]?[viewerID],
                       [OGSBlockedPlayer(playerID: strangerID, blockChat: true)])
    }

    func testTheListIsStoredByAccountAndHidesFromLaunchBeforeItIsReadAgain() throws {
        let preferences = makePreferences()
        let socket = FakeWebsocket()
        let service = makeService(preferences: preferences, socket: socket)
        try signIn(service, as: viewerID)
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID], games: [gamesBlockedID])))
        socket.authenticate()
        waitUntil("the list") { service.blockedPlayersByID.count == 2 }
        XCTAssertEqual(preferences[.blockedPlayersByOGSAccountID], [viewerID: [
            OGSBlockedPlayer(playerID: ignoredID, blockChat: true),
            OGSBlockedPlayer(playerID: gamesBlockedID, blockGames: true),
        ]])

        // The next launch: the same stored sign-in, and OGS not answering.
        BlocksURLProtocol.reset()
        BlocksURLProtocol.answer(.hold)
        let nextSocket = FakeWebsocket()
        let relaunched = makeService(preferences: preferences, socket: nextSocket)
        XCTAssertEqual(relaunched.chatBlockedPlayerIDs, [ignoredID], "The stored list is there as the service starts.")
        XCTAssertEqual(relaunched.blockedPlayersByID[gamesBlockedID]?.blockGames, true)
        try restoreSignIn(relaunched, as: viewerID)
        XCTAssertEqual(relaunched.chatBlockedPlayerIDs, [ignoredID])
        XCTAssertEqual(BlocksURLProtocol.blocksRequestCount, 0)

        // A game opened at once filters by the stored list.
        let game = makeGame(id: 42, service: relaunched)
        game.addChatLine(try chatLine(id: "a", from: ignoredID, at: 1))
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 2))
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["b"])
        XCTAssertEqual(game.chatUnreadCount, 1)

        // An empty list read later clears what was stored.
        BlocksURLProtocol.answer(.body("[]"))
        nextSocket.authenticate()
        waitUntil("the emptied list") { relaunched.blockedPlayersByID.isEmpty }
        XCTAssertNil(preferences[.blockedPlayersByOGSAccountID]?[viewerID])
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["a", "b"])
    }

    func testAccountChangeAndSignOutClearTheListAndAnEarlierAccountsAnswerIsDropped() throws {
        let preferences = makePreferences()
        let socket = FakeWebsocket()
        let service = makeService(preferences: preferences, socket: socket)
        try signIn(service, as: viewerID)
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.authenticate()
        waitUntil("the first account's list") { service.chatBlockedPlayerIDs == [self.ignoredID] }
        let game = makeGame(id: 43, service: service)
        game.addChatLine(try chatLine(id: "a", from: ignoredID, at: 1))
        XCTAssertTrue(game.visibleChatLog.isEmpty)

        // A read for the first account is still out when the account changes.
        BlocksURLProtocol.answer(.hold)
        socket.deliverBlocksChanged()
        waitUntil("the read was sent") { BlocksURLProtocol.heldCount == 1 }
        try signIn(service, as: otherAccountID)
        XCTAssertTrue(service.blockedPlayersByID.isEmpty, "Another account starts with no one blocked.")
        XCTAssertTrue(service.chatBlockedPlayerIDs.isEmpty)
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["a"])
        BlocksURLProtocol.releaseHeld(with: blocks(chat: [ignoredID, strangerID]))
        settle()
        XCTAssertTrue(service.blockedPlayersByID.isEmpty, "The first account's answer must not block for the second.")
        XCTAssertEqual(preferences[.blockedPlayersByOGSAccountID]?[viewerID],
                       [OGSBlockedPlayer(playerID: ignoredID, blockChat: true)])
        XCTAssertNil(preferences[.blockedPlayersByOGSAccountID]?[otherAccountID])

        BlocksURLProtocol.answer(.body(blocks(chat: [strangerID])))
        socket.authenticate()
        waitUntil("the second account's list") { service.chatBlockedPlayerIDs == [self.strangerID] }
        XCTAssertEqual(preferences[.blockedPlayersByOGSAccountID]?[otherAccountID],
                       [OGSBlockedPlayer(playerID: strangerID, blockChat: true)])

        service.logout()
        XCTAssertNil(service.user)
        XCTAssertTrue(service.blockedPlayersByID.isEmpty, "Signed out, nothing is blocked.")
        XCTAssertTrue(service.chatBlockedPlayerIDs.isEmpty)
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        let requests = BlocksURLProtocol.blocksRequestCount
        socket.authenticate()
        socket.deliverBlocksChanged()
        service.loadOverview()
        XCTAssertEqual(BlocksURLProtocol.blocksRequestCount, requests, "Signed out, there is no list to read.")

        // Each account's list waits for its next sign-in.
        BlocksURLProtocol.answer(.hold)
        try signIn(service, as: viewerID)
        XCTAssertEqual(service.chatBlockedPlayerIDs, [ignoredID])
        try signIn(service, as: otherAccountID)
        XCTAssertEqual(service.chatBlockedPlayerIDs, [strangerID])
    }

    /// Two windows share the stored sign-in, and each has its own service.
    /// One window's read for the first account is still out when the other
    /// signs in as another account. The first window then takes the stored
    /// sign-in as `fetchUIConfig` gives it, which it does not see as an
    /// account change of its own.
    func testAnotherWindowsAccountChangeDropsThisWindowsEarlierRead() throws {
        let preferences = makePreferences()
        let other = makeService(preferences: preferences, socket: FakeWebsocket())
        try signIn(other, as: viewerID)
        let socket = FakeWebsocket()
        let window = makeService(preferences: preferences, socket: socket)
        try restoreSignIn(window, as: viewerID)

        BlocksURLProtocol.answer(.hold)
        socket.deliverBlocksChanged()
        waitUntil("the window's read was sent") { BlocksURLProtocol.heldCount == 1 }

        try signIn(other, as: otherAccountID)
        XCTAssertEqual(window.user?.id, viewerID, "The window keeps its account until it reads the sign-in again.")
        try restoreSignIn(window, as: otherAccountID)

        BlocksURLProtocol.releaseHeld(with: blocks(chat: [ignoredID]))
        settle()
        XCTAssertNil(preferences[.blockedPlayersByOGSAccountID]?[otherAccountID],
                     "The first account's list must not be stored as the second's.")
        XCTAssertTrue(window.chatBlockedPlayerIDs.isEmpty, "The first account's list must not block for the second.")
        withExtendedLifetime(other) {}
    }

    /// The order the app runs when a window comes back after another one
    /// changed the account: it starts a read while it still has the old
    /// account, with the new account's cookies, then takes the stored
    /// sign-in. That answer is the new account's, and is kept.
    func testAReadSentAfterAnotherWindowChangedTheAccountIsKept() throws {
        let preferences = makePreferences()
        let other = makeService(preferences: preferences, socket: FakeWebsocket())
        try signIn(other, as: viewerID)
        let socket = FakeWebsocket()
        let window = makeService(preferences: preferences, socket: socket)
        try restoreSignIn(window, as: viewerID)
        try signIn(other, as: otherAccountID)
        XCTAssertEqual(window.user?.id, viewerID)

        BlocksURLProtocol.answer(.hold)
        socket.deliverBlocksChanged()
        waitUntil("the window's read was sent") { BlocksURLProtocol.heldCount == 1 }
        try restoreSignIn(window, as: otherAccountID)
        BlocksURLProtocol.releaseHeld(with: blocks(chat: [strangerID]))
        waitUntil("the second account's list") { window.chatBlockedPlayerIDs == [self.strangerID] }
        XCTAssertEqual(preferences[.blockedPlayersByOGSAccountID]?[otherAccountID],
                       [OGSBlockedPlayer(playerID: strangerID, blockChat: true)])
        withExtendedLifetime(other) {}
    }

    func testTheAccountItselfIsNeverBlocked() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        try signIn(service, as: viewerID)
        BlocksURLProtocol.answer(.body(blocks(chat: [viewerID, ignoredID])))
        socket.authenticate()
        waitUntil("the list") { !service.chatBlockedPlayerIDs.isEmpty }
        XCTAssertEqual(service.chatBlockedPlayerIDs, [ignoredID])
    }

    // MARK: Game chat

    func testGameChatLeavesOutIgnoredPlayersInEveryChannelAndUnblockingBringsThemBack() throws {
        let socket = FakeWebsocket()
        let service = makeFixtureService(socket: socket, blocked: [
            OGSBlockedPlayer(playerID: ignoredID, blockChat: true),
            OGSBlockedPlayer(playerID: gamesBlockedID, blockGames: true),
        ])
        let game = makeGame(id: 44, service: service)
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 1, move: 1))
        game.addChatLine(try chatLine(id: "b", from: ignoredID, at: 2, move: 2))
        game.addChatLine(try chatLine(id: "c", from: ignoredID, at: 3, move: 2, channel: "malkovich"))
        game.addChatLine(try chatLine(id: "d", from: ignoredID, at: 4, move: 3, channel: "spectator", body: [
            "type": "analysis", "from": 0, "moves": "aa", "name": "1",
        ]))
        game.addChatLine(try chatLine(id: "e", from: gamesBlockedID, at: 5, move: 3))
        XCTAssertEqual(game.chatLog.map(\.id), ["a", "b", "c", "d", "e"], "The log itself keeps every line.")
        XCTAssertNotNil(game.chatLog[3].variationData, "The hidden variation still takes its number.")
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["a", "e"])
        XCTAssertEqual(game.chatUnreadCount, 2)
        XCTAssertEqual(ChatLogRow.snapshot(of: game.visibleChatLog).compactMap(\.moveDividerNumber), [1, 3],
                       "A move with only hidden lines has no divider.")

        // Unblocked on the web: the lines come back without reloading the game.
        BlocksURLProtocol.answer(.body("[]"))
        socket.deliverBlocksChanged()
        waitUntil("the unblock") { service.chatBlockedPlayerIDs.isEmpty }
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(game.chatUnreadCount, 5)

        // And blocked again: they go at once.
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.deliverBlocksChanged()
        waitUntil("the block") { service.chatBlockedPlayerIDs == [self.ignoredID] }
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["a", "e"])
        XCTAssertEqual(game.chatUnreadCount, 2)
    }

    func testAnIgnoredPlayersNewLinesAreNeverUnread() throws {
        let service = makeFixtureService(blocked: [OGSBlockedPlayer(playerID: ignoredID, blockChat: true)])
        let game = makeGame(id: 45, service: service)
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 1))
        game.addChatLine(try chatLine(id: "b", from: ignoredID, at: 2))
        XCTAssertEqual(game.chatUnreadCount, 1)
        game.markAllChatAsRead()
        XCTAssertEqual(game.chatUnreadCount, 0)
        XCTAssertEqual(service.preferences[.lastSeenChatIdByOGSGameId]?[45], "b",
                       "The read position is the log's last line, shown or not.")

        var counts = [Int]()
        game.$chatUnreadCount.dropFirst().sink { counts.append($0) }.store(in: &cancellables)
        game.addChatLine(try chatLine(id: "c", from: ignoredID, at: 3))
        game.addChatLine(try chatLine(id: "d", from: ignoredID, at: 4))
        XCTAssertEqual(game.chatUnreadCount, 0)
        XCTAssertEqual(Set(counts), [0], "A hidden line must never show as an unread one, even for a moment.")
        game.addChatLine(try chatLine(id: "e", from: strangerID, at: 5))
        XCTAssertEqual(game.chatUnreadCount, 1)
        // A hidden line that arrives late, before lines already there.
        game.addChatLine(try chatLine(id: "f", from: ignoredID, at: 4.5))
        XCTAssertEqual(game.chatLog.map(\.id), ["a", "b", "c", "d", "f", "e"])
        XCTAssertEqual(game.chatUnreadCount, 1)
    }

    func testTheReadPositionCountsOnlyShownLinesAfterIt() throws {
        let service = makeFixtureService(blocked: [OGSBlockedPlayer(playerID: ignoredID, blockChat: true)])
        service.preferences[.lastSeenChatIdByOGSGameId] = [46: "b"]
        let game = makeGame(id: 46, service: service)
        game.resetChats()
        // The lines after the read one arrive first, as a replay out of order.
        game.addChatLine(try chatLine(id: "c", from: ignoredID, at: 3))
        game.addChatLine(try chatLine(id: "d", from: strangerID, at: 4))
        game.addChatLine(try chatLine(id: "e", from: ignoredID, at: 5))
        XCTAssertEqual(game.chatUnreadCount, 1)
        game.addChatLine(try chatLine(id: "a", from: ignoredID, at: 1))
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 2))
        XCTAssertEqual(game.chatLog.map(\.id), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(game.chatUnreadCount, 1, "Only d is shown after the line last read.")
    }

    func testALateOlderLineLeavesAReadChatReadWhenTheBlockListChanges() throws {
        let socket = FakeWebsocket()
        let service = makeFixtureService(socket: socket, blocked: [OGSBlockedPlayer(playerID: ignoredID, blockChat: true)])
        let game = makeGame(id: 47, service: service)
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 2))
        game.markAllChatAsRead()
        XCTAssertEqual(game.chatUnreadCount, 0)
        // An older line from an ignored player arrives late, and is placed
        // before the line last read.
        game.addChatLine(try chatLine(id: "z", from: ignoredID, at: 1))
        XCTAssertEqual(game.chatLog.map(\.id), ["z", "a"])
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["a"])
        XCTAssertEqual(game.chatUnreadCount, 0)

        // Another player is ignored: the unread lines are counted again.
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID, moderatorID])))
        socket.deliverBlocksChanged()
        waitUntil("the other block") { service.chatBlockedPlayerIDs.count == 2 }
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["a"], "Nothing shown changed.")
        XCTAssertEqual(game.chatUnreadCount, 0, "The line that was read is still read.")

        // And the first one no longer: its line is shown, before the read one.
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        socket.deliverBlocksChanged()
        waitUntil("the unblock") { service.chatBlockedPlayerIDs == [self.moderatorID] }
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["z", "a"])
        XCTAssertEqual(game.chatUnreadCount, 0)
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 3))
        XCTAssertEqual(game.chatUnreadCount, 1)
    }

    func testALineThatArrivesLateBeforeTheOneLastReadIsNotUnread() throws {
        let service = makeFixtureService()
        let game = makeGame(id: 48, service: service)
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 2))
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 4))
        game.markAllChatAsRead()
        game.addChatLine(try chatLine(id: "z", from: strangerID, at: 1))
        XCTAssertEqual(game.chatLog.map(\.id), ["z", "a", "b"])
        XCTAssertEqual(game.chatUnreadCount, 0, "A line placed before the one last read is not after it.")
        // One placed after it is.
        game.addChatLine(try chatLine(id: "d", from: strangerID, at: 6))
        game.addChatLine(try chatLine(id: "c", from: strangerID, at: 5))
        XCTAssertEqual(game.chatLog.map(\.id), ["z", "a", "b", "c", "d"])
        XCTAssertEqual(game.chatUnreadCount, 2)
    }

    // MARK: Private messages

    func testMessagesWithAnIgnoredPlayerAreDroppedInBothDirectionsBeforeAnythingIsKept() throws {
        let preferences = makePreferences()
        let socket = FakeWebsocket()
        let service = makeService(preferences: preferences, socket: socket)
        try signIn(service, as: viewerID)
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID], games: [gamesBlockedID])))
        socket.authenticate()
        waitUntil("the list") { service.blockedPlayersByID.count == 2 }

        socket.deliver("private-message", message(from: ignoredID, to: viewerID, id: "in"))
        socket.deliver("private-message", message(from: viewerID, to: ignoredID, id: "out"))
        socket.deliver("private-message", message(from: gamesBlockedID, to: viewerID, id: "games"))
        socket.deliver("private-message", message(from: strangerID, to: viewerID, id: "stranger"))

        XCTAssertEqual(Set(service.privateMessagesByPeerId.keys), [gamesBlockedID, strangerID])
        XCTAssertEqual(service.privateMessagesActivePeerIds, [gamesBlockedID, strangerID])
        XCTAssertEqual(service.privateMessagesUnreadPeerIds, [gamesBlockedID, strangerID])
        XCTAssertEqual(service.privateMessagesUnreadCount, 2)
        XCTAssertFalse(socket.loadedConversations.contains(ignoredID), "No conversation is asked for with an ignored player.")
        XCTAssertEqual(Set(preferences[.recentPrivateMessagePeerIDsByOGSAccountID]?[viewerID] ?? []),
                       [gamesBlockedID, strangerID])
        XCTAssertNil(preferences[.latestPrivateMessageTimestampByOGSAccountAndPeerID]?[viewerID]?[ignoredID])
    }

    func testIgnoringAPlayerRemovesTheirConversationFromTheServiceAndFromWhatIsStored() throws {
        let preferences = makePreferences()
        let socket = FakeWebsocket()
        let service = makeService(preferences: preferences, socket: socket)
        try signIn(service, as: viewerID)
        socket.authenticate()
        waitUntil("the empty list was read") { BlocksURLProtocol.blocksRequestCount == 1 }
        settle()
        socket.deliver("private-message", message(from: ignoredID, to: viewerID, id: "first"))
        socket.deliver("private-message", message(from: strangerID, to: viewerID, id: "second"))
        XCTAssertEqual(service.privateMessagesUnreadCount, 2)
        XCTAssertEqual(Set(preferences[.recentPrivateMessagePeerIDsByOGSAccountID]?[viewerID] ?? []), [ignoredID, strangerID])

        var unreadCounts = [Int]()
        service.$privateMessagesUnreadCount.dropFirst().sink { unreadCounts.append($0) }.store(in: &cancellables)
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.deliverBlocksChanged()
        waitUntil("the block") { service.chatBlockedPlayerIDs == [self.ignoredID] }
        XCTAssertEqual(Set(service.privateMessagesByPeerId.keys), [strangerID])
        XCTAssertEqual(service.privateMessagesActivePeerIds, [strangerID])
        XCTAssertEqual(service.privateMessagesUnreadPeerIds, [strangerID])
        XCTAssertEqual(service.privateMessagesUnreadCount, 1)
        XCTAssertEqual(unreadCounts.last, 1, "The tab's count and Activity follow the block.")
        XCTAssertEqual(preferences[.recentPrivateMessagePeerIDsByOGSAccountID]?[viewerID], [strangerID])
        XCTAssertNil(preferences[.latestPrivateMessageTimestampByOGSAccountAndPeerID]?[viewerID]?[ignoredID])

        // The next launch asks OGS only for the conversation that is left.
        let nextSocket = FakeWebsocket()
        BlocksURLProtocol.answer(.hold)
        let relaunched = makeService(preferences: preferences, socket: nextSocket)
        try restoreSignIn(relaunched, as: viewerID)
        nextSocket.authenticate()
        XCTAssertEqual(nextSocket.loadedConversations, [strangerID])
        XCTAssertEqual(relaunched.privateMessagesActivePeerIds, [strangerID])

        // No longer ignored: the conversation returns with the player's next
        // message, not before.
        BlocksURLProtocol.answer(.body("[]"))
        socket.deliverBlocksChanged()
        waitUntil("the unblock") { service.chatBlockedPlayerIDs.isEmpty }
        XCTAssertEqual(Set(service.privateMessagesByPeerId.keys), [strangerID])
        socket.deliver("private-message", message(from: ignoredID, to: viewerID, id: "third"))
        XCTAssertEqual(service.privateMessagesByPeerId[ignoredID]?.map(\.content.id), ["third"])
        XCTAssertTrue(socket.loadedConversations.contains(ignoredID))
    }

    func testAStoredConversationWithAPlayerIgnoredElsewhereIsNotLoadedAtLaunch() throws {
        // What is stored can still name a conversation with a player the
        // stored list ignores, when another window's service wrote it.
        let preferences = makePreferences()
        let socket = FakeWebsocket()
        let service = makeService(preferences: preferences, socket: socket)
        try signIn(service, as: viewerID)
        preferences[.recentPrivateMessagePeerIDsByOGSAccountID] = [viewerID: [ignoredID, strangerID]]
        preferences[.blockedPlayersByOGSAccountID] = [viewerID: [OGSBlockedPlayer(playerID: ignoredID, blockChat: true)]]

        let nextSocket = FakeWebsocket()
        BlocksURLProtocol.answer(.hold)
        let relaunched = makeService(preferences: preferences, socket: nextSocket)
        try restoreSignIn(relaunched, as: viewerID)
        nextSocket.authenticate()
        XCTAssertEqual(nextSocket.loadedConversations, [strangerID])
        XCTAssertEqual(relaunched.privateMessagesActivePeerIds, [strangerID])
        // The list as OGS has it: reading it drops the stored place too.
        waitUntil("the read was sent") { BlocksURLProtocol.heldCount == 1 }
        BlocksURLProtocol.releaseHeld(with: blocks(chat: [ignoredID]))
        waitUntil("the stored place went") {
            preferences[.recentPrivateMessagePeerIDsByOGSAccountID]?[self.viewerID] == [self.strangerID]
        }
    }

    func testASuperchatsConversationIsShownWhileItIsOnWhateverTheBlockListSays() throws {
        let preferences = makePreferences()
        let secondModeratorID = 302
        let socket = FakeWebsocket()
        let service = makeService(preferences: preferences, socket: socket)
        try signIn(service, as: viewerID)
        socket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID, secondModeratorID, ignoredID])))
        socket.authenticate()
        waitUntil("the list") { service.chatBlockedPlayerIDs.count == 3 }

        // Without a superchat an ignored moderator is ignored like anyone
        // else, as on the web client.
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "before", senderClass: "moderator"))
        XCTAssertNil(service.privateMessagesByPeerId[moderatorID])
        XCTAssertFalse(socket.loadedConversations.contains(moderatorID))

        // A superchat names its moderator, and its conversation is asked
        // for: OGS re-sends a superchat only with that replay.
        socket.deliver("private-superchat", superchat(moderatorID, enable: true))
        XCTAssertTrue(socket.loadedConversations.contains(moderatorID))
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "before", senderClass: "moderator"))
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "during"))
        socket.deliver("private-message", message(from: viewerID, to: moderatorID, id: "answer"))
        XCTAssertEqual(Set(service.privateMessagesByPeerId[moderatorID]?.map(\.content.id) ?? []),
                       ["before", "during", "answer"])

        // The list read again leaves it in place while the superchat is on.
        socket.deliverBlocksChanged()
        waitUntil("the list was read again") { BlocksURLProtocol.blocksRequestCount == 2 }
        settle()
        XCTAssertEqual(service.privateMessagesByPeerId[moderatorID]?.count, 3)
        XCTAssertTrue(preferences[.recentPrivateMessagePeerIDsByOGSAccountID]?[viewerID]?.contains(moderatorID) == true)

        // From its end on the moderator is ignored again. This service has
        // no cover to show the conversation, so it goes at once, with its
        // stored place, and a later message sets nothing up.
        let loads = socket.loadedConversations.count
        socket.deliver("private-superchat", superchat(moderatorID, enable: false))
        XCTAssertNil(service.privateMessagesByPeerId[moderatorID])
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "after"))
        XCTAssertNil(service.privateMessagesByPeerId[moderatorID])
        XCTAssertEqual(socket.loadedConversations.count, loads)
        XCTAssertFalse(preferences[.recentPrivateMessagePeerIDsByOGSAccountID]?[viewerID]?.contains(moderatorID) ?? false)

        // A superchat still on from an earlier launch, on the account's
        // cover: its conversation is asked for at the next connection.
        let store = SuperchatStore(preferences: nil, scheduler: IdleScheduler(), now: { 1_000 })
        store.receive(enable: true, moderatorID: secondModeratorID, username: "second", accountID: viewerID)
        let nextSocket = FakeWebsocket()
        nextSocket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.hold)
        let relaunched = makeService(preferences: preferences, socket: nextSocket)
        relaunched.superchatStore = store
        try restoreSignIn(relaunched, as: viewerID)
        XCTAssertTrue(relaunched.chatBlockedPlayerIDs.contains(secondModeratorID))
        nextSocket.authenticate()
        XCTAssertTrue(nextSocket.loadedConversations.contains(secondModeratorID))
        XCTAssertFalse(nextSocket.loadedConversations.contains(moderatorID),
                       "A superchat that ended in an earlier launch no longer shows an ignored moderator.")
        XCTAssertFalse(nextSocket.loadedConversations.contains(ignoredID))
        nextSocket.deliver("private-message", message(from: secondModeratorID, to: viewerID, id: "still on"))
        XCTAssertEqual(relaunched.privateMessagesByPeerId[secondModeratorID]?.map(\.content.id), ["still on"])

        // Everyone else on the list stays hidden.
        socket.deliver("private-message", message(from: ignoredID, to: viewerID, id: "ignored"))
        XCTAssertNil(service.privateMessagesByPeerId[ignoredID])
    }

    func testAnIgnoredModeratorIsIgnoredAgainFromTheSuperchatsEndAndTheConversationGoesAtDone() throws {
        let preferences = makePreferences()
        let socket = FakeWebsocket()
        let service = makeService(preferences: preferences, socket: socket)
        let store = SuperchatStore(preferences: nil, scheduler: IdleScheduler(), now: { 1_000 })
        service.superchatStore = store
        try signIn(service, as: viewerID)
        socket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        socket.authenticate()
        waitUntil("the list") { service.chatBlockedPlayerIDs == [self.moderatorID] }

        socket.deliver("private-superchat", superchat(moderatorID, enable: true))
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "during"))
        XCTAssertEqual(service.privateMessagesByPeerId[moderatorID]?.map(\.content.id), ["during"])

        // The end. The end card still shows the conversation, and its reply
        // field takes the user's last answer; the moderator is ignored again.
        socket.deliver("private-superchat", superchat(moderatorID, enable: false))
        XCTAssertEqual(store.covers[viewerID]?.awaitsDone, true)
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "after the end", at: afterTheEnd))
        let moderator = OGSUser(username: "moderator", id: moderatorID)
        socket.echoesPrivateMessages = true
        socket.privateMessageTimestamp = afterTheEnd
        service.sendPrivateMessage(to: moderator, message: "last answer")
            .sink(receiveCompletion: { _ in }, receiveValue: { _ in }).store(in: &cancellables)
        XCTAssertEqual(Set(service.privateMessagesByPeerId[moderatorID]?.map(\.content.message) ?? []),
                       ["during", "last answer"])
        // The list read again while the end card is up keeps what it shows.
        socket.deliverBlocksChanged()
        waitUntil("the list was read again") { BlocksURLProtocol.blocksRequestCount == 2 }
        settle()
        XCTAssertEqual(service.privateMessagesByPeerId[moderatorID]?.count, 2)

        // Done: the conversation goes with the cover, and its stored place.
        // Another window can dismiss the cover while the reply is in flight.
        socket.beforePrivateMessageAcknowledgement = { _ in store.done(accountID: self.viewerID) }
        service.sendPrivateMessage(to: moderator, message: "in flight")
            .sink(receiveCompletion: { _ in }, receiveValue: { _ in }).store(in: &cancellables)
        XCTAssertNil(store.covers[viewerID])
        XCTAssertNil(service.privateMessagesByPeerId[moderatorID])
        XCTAssertFalse(service.privateMessagesActivePeerIds.contains(moderatorID))
        XCTAssertFalse(preferences[.recentPrivateMessagePeerIDsByOGSAccountID]?[viewerID]?.contains(moderatorID) ?? false)
        let loads = socket.loadedConversations.count
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "after done"))
        socket.deliver("private-message", message(from: viewerID, to: moderatorID, id: "own, after done"))
        XCTAssertNil(service.privateMessagesByPeerId[moderatorID], "Outside a superchat an ignored moderator is ignored like anyone else.")
        XCTAssertEqual(socket.loadedConversations.count, loads)
    }

    func testAClosedConnectionForgetsTheSuperchatsItHeard() throws {
        // A service with no cover, as a superuser's is: only the connection
        // knows that the superchat is on.
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        try signIn(service, as: viewerID)
        socket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        socket.authenticate()
        waitUntil("the list") { service.chatBlockedPlayerIDs == [self.moderatorID] }
        socket.deliver("private-superchat", superchat(moderatorID, enable: true))
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "during"))
        XCTAssertEqual(service.privateMessagesByPeerId[moderatorID]?.count, 1)

        // The connection drops and the superchat ends unheard: OGS does not
        // send it to the next connection, and the list read there hides the
        // moderator again.
        socket.deliver("surround/socketClosed")
        socket.authenticate()
        waitUntil("the conversation went") { service.privateMessagesByPeerId[self.moderatorID] == nil }
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "after"))
        XCTAssertNil(service.privateMessagesByPeerId[moderatorID])

        // One still on is sent again, and shows again.
        socket.deliver("private-superchat", superchat(moderatorID, enable: true))
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "during"))
        XCTAssertEqual(service.privateMessagesByPeerId[moderatorID]?.map(\.content.id), ["during"])
    }

    /// The thread of an ignored moderator is opened from their profile
    /// (PrivateMessageLog sets the peer up), so its replay is dropped. The
    /// replay ends with a superchat that is on.
    func testASuperchatFoundByAReplayThatWasFilteredAsksForItsConversationAgain() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        try signIn(service, as: viewerID)
        socket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        socket.authenticate()
        waitUntil("the list") { service.chatBlockedPlayerIDs == [self.moderatorID] }

        service.setUpNewPeerIfNecessary(peerId: moderatorID)
        XCTAssertEqual(socket.loadedConversations.filter { $0 == moderatorID }.count, 1)
        // The replay: the history first, then the superchat as its last frame.
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "history"))
        XCTAssertEqual(service.privateMessagesByPeerId[moderatorID]?.count, 0, "Not yet known to be a superchat's.")
        socket.deliver("private-superchat", superchat(moderatorID, enable: true))
        XCTAssertEqual(socket.loadedConversations.filter { $0 == moderatorID }.count, 2,
                       "The history the filter dropped must be asked for again.")
        // The second replay, and its own closing frame, which asks no more.
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "history"))
        socket.deliver("private-superchat", superchat(moderatorID, enable: true))
        XCTAssertEqual(service.privateMessagesByPeerId[moderatorID]?.map(\.content.id), ["history"])
        XCTAssertEqual(socket.loadedConversations.filter { $0 == moderatorID }.count, 2)
    }

    func testAFixtureServicesMessagesAreFilteredByItsOwnList() {
        var state = signedInState()
        state.blockedPlayers = [OGSBlockedPlayer(playerID: ignoredID, blockChat: true)]
        let viewer = OGSUser(username: "viewer", id: viewerID)
        state.privateMessages = [ignoredID, strangerID].map { peerID in
            OGSPrivateMessage(from: OGSUser(username: "player-\(peerID)", id: peerID), to: viewer,
                              content: OGSPrivateMessageContent(id: "m\(peerID)", message: "hello", timestamp: 100))
        }
        let service = makeFixtureService(state: state)
        XCTAssertEqual(Set(service.privateMessagesByPeerId.keys), [strangerID])
        XCTAssertEqual(service.privateMessagesUnreadCount, 1)
    }

    // MARK: Friend requests

    func testFriendRequestsFromIgnoredPlayersAreNeitherListedNorCounted() {
        var state = signedInState()
        state.blockedPlayers = [
            OGSBlockedPlayer(playerID: ignoredID, blockChat: true),
            OGSBlockedPlayer(playerID: gamesBlockedID, blockGames: true),
        ]
        state.friendInvitations = [ignoredID, gamesBlockedID, strangerID].map {
            OGSFriendInvitation(fromUser: OGSUser(username: "player-\($0)", id: $0))
        }
        state.friendshipByPlayerID = [ignoredID: .requestReceived]
        let socket = FakeWebsocket()
        let service = makeFixtureService(socket: socket, state: state)
        XCTAssertEqual(service.visibleFriendInvitations.map(\.id), [gamesBlockedID, strangerID])
        XCTAssertEqual(service.friendInvitations.count, 3, "The request itself still waits on OGS.")
        XCTAssertEqual(service.friendship(for: ignoredID), .requestReceived,
                       "The player's profile still says that a request waits.")

        BlocksURLProtocol.answer(.body("[]"))
        socket.deliverBlocksChanged()
        waitUntil("the unblock") { service.chatBlockedPlayerIDs.isEmpty }
        XCTAssertEqual(service.visibleFriendInvitations.map(\.id), [ignoredID, gamesBlockedID, strangerID])
    }

    // MARK: Challenges

    func testOpenChallengesFromGameBlockedPlayersAreHiddenAndComeBack() {
        let socket = FakeWebsocket()
        let service = makeFixtureService(socket: socket, blocked: [
            OGSBlockedPlayer(playerID: gamesBlockedID, blockGames: true),
            OGSBlockedPlayer(playerID: ignoredID, blockChat: true),
        ])
        socket.deliver("seekgraph/global", [
            seekGraphChallenge(51, challengerID: gamesBlockedID),
            seekGraphChallenge(52, challengerID: ignoredID),
            seekGraphChallenge(53, challengerID: strangerID),
        ])
        XCTAssertEqual(Set(service.eligibleOpenChallengeById.keys), [52, 53],
                       "Only block_games hides a player's open challenges.")

        // Blocked while their challenge is listed.
        BlocksURLProtocol.answer(.body(blocks(games: [gamesBlockedID, strangerID])))
        socket.deliverBlocksChanged()
        waitUntil("the block") { service.blockedPlayersByID[self.strangerID]?.blockGames == true }
        XCTAssertEqual(Set(service.eligibleOpenChallengeById.keys), [52])

        // A challenge withdrawn while hidden stays gone when its player is unblocked.
        socket.deliver("seekgraph/global", [["challenge_id": 53, "delete": 1]])
        BlocksURLProtocol.answer(.body("[]"))
        socket.deliverBlocksChanged()
        waitUntil("the unblock") { service.blockedPlayersByID.isEmpty }
        XCTAssertEqual(Set(service.eligibleOpenChallengeById.keys), [51, 52])
    }

    func testSwitchingAccountsRechecksAlreadyListedOpenChallenges() throws {
        let preferences = makePreferences()
        let other = makeService(preferences: preferences, socket: FakeWebsocket())
        try signIn(other, as: viewerID)
        let socket = FakeWebsocket()
        let window = makeService(preferences: preferences, socket: socket)
        try restoreSignIn(window, as: viewerID)
        BlocksURLProtocol.answer(.body(blocks(games: [otherAccountID])))
        socket.authenticate()
        waitUntil("the first account's block") { window.blockedPlayersByID[self.otherAccountID]?.blockGames == true }
        socket.deliver("seekgraph/global", [
            seekGraphChallenge(51, challengerID: otherAccountID),
            seekGraphChallenge(52, challengerID: strangerID),
            seekGraphChallenge(53, challengerID: viewerID),
        ])
        XCTAssertEqual(Set(window.eligibleOpenChallengeById.keys), [52])

        try signIn(other, as: otherAccountID)
        waitUntil("the first window releases the old block") { window.eligibleOpenChallengeById[51] != nil }
        try restoreSignIn(window, as: otherAccountID)
        XCTAssertEqual(Set(window.eligibleOpenChallengeById.keys), [52, 53])
    }

    func testAFixtureServicesOpenChallengesAreFilteredAndDirectChallengesAreNot() throws {
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var state = signedInState()
        state.blockedPlayers = [OGSBlockedPlayer(playerID: gamesBlockedID, blockChat: true, blockGames: true)]
        for (id, challengerID) in [(51, gamesBlockedID), (52, strangerID)] {
            state.eligibleOpenChallengeById[id] = try decoder.decode(
                OGSSeekgraphChallenge.self, from: seekGraphChallenge(id, challengerID: challengerID))
        }
        var direct = OGSChallengeSampleData.sampleChallenge
        direct.challenger = OGSUser(username: "player-\(gamesBlockedID)", id: gamesBlockedID)
        state.challengesReceived = [direct]
        let service = makeFixtureService(state: state)
        XCTAssertEqual(Set(service.eligibleOpenChallengeById.keys), [52])
        XCTAssertEqual(service.challengesReceived.map(\.challenger?.id), [gamesBlockedID],
                       "A challenge sent to the user directly is shown, as on the web client.")
    }

    // MARK: A second window, another account

    /// Another window signs in with a second account, which blocks the
    /// first. This window still shows the first account when its read of the
    /// list (sent on its return, with the second account's cookies) is
    /// answered. The list is the second account's, whole, once the window
    /// has read the sign-in again: the first account was dropped from it as
    /// a block of itself.
    func testAListReadBeforeTheWindowCaughtUpIsTheAccountsThatAskedForIt() throws {
        let preferences = makePreferences()
        let other = makeService(preferences: preferences, socket: FakeWebsocket())
        try signIn(other, as: viewerID)
        let window = makeService(preferences: preferences, socket: FakeWebsocket())
        try restoreSignIn(window, as: viewerID)
        BlocksURLProtocol.answer(.hold)
        try signIn(other, as: otherAccountID)
        settle()
        XCTAssertEqual(window.user?.id, viewerID, "The window keeps its account until it reads the sign-in again.")

        window.loadOverview()
        waitUntil("the window's read was sent") { BlocksURLProtocol.heldCount >= 1 }
        BlocksURLProtocol.releaseHeld(with: blocks(chat: [viewerID, strangerID]))
        waitUntil("the list") { !window.chatBlockedPlayerIDs.isEmpty }
        XCTAssertEqual(window.chatBlockedPlayerIDs, [strangerID],
                       "Until the window catches up it hides nothing of the account it still shows.")
        XCTAssertEqual(preferences[.blockedPlayersByOGSAccountID]?[otherAccountID]?.map(\.playerID),
                       [viewerID, strangerID], "Stored under the account that asked for it.")
        XCTAssertNil(preferences[.blockedPlayersByOGSAccountID]?[viewerID])
        try restoreSignIn(window, as: otherAccountID)

        XCTAssertEqual(window.chatBlockedPlayerIDs, [viewerID, strangerID],
                       "The second account's block of the first must not be dropped as a block of itself.")
        withExtendedLifetime(other) {}
    }

    /// The same read answered after the window has read the sign-in again.
    func testAListReadAnsweredAfterTheWindowCaughtUpIsWhole() throws {
        let preferences = makePreferences()
        let other = makeService(preferences: preferences, socket: FakeWebsocket())
        try signIn(other, as: viewerID)
        let window = makeService(preferences: preferences, socket: FakeWebsocket())
        try restoreSignIn(window, as: viewerID)
        BlocksURLProtocol.answer(.hold)
        try signIn(other, as: otherAccountID)
        settle()

        window.loadOverview()
        waitUntil("the window's read was sent") { BlocksURLProtocol.heldCount >= 1 }
        try restoreSignIn(window, as: otherAccountID)
        BlocksURLProtocol.releaseHeld(with: blocks(chat: [viewerID, strangerID]))
        waitUntil("the list") { !window.chatBlockedPlayerIDs.isEmpty }
        XCTAssertEqual(window.chatBlockedPlayerIDs, [viewerID, strangerID])
        withExtendedLifetime(other) {}
    }

    /// A read the window sent for the first account, answered after another
    /// window signed in with a second: the first account's list is not
    /// applied, nor stored under either account.
    func testAListReadForTheEarlierAccountIsNotApplied() throws {
        let preferences = makePreferences()
        let other = makeService(preferences: preferences, socket: FakeWebsocket())
        try signIn(other, as: viewerID)
        let window = makeService(preferences: preferences, socket: FakeWebsocket())
        try restoreSignIn(window, as: viewerID)
        BlocksURLProtocol.answer(.hold)
        window.loadOverview()
        waitUntil("the window's read was sent") { BlocksURLProtocol.heldCount >= 1 }
        try signIn(other, as: otherAccountID)
        settle()

        BlocksURLProtocol.releaseHeld(with: blocks(chat: [ignoredID]))
        settle()
        XCTAssertTrue(window.chatBlockedPlayerIDs.isEmpty)
        XCTAssertNil(preferences[.blockedPlayersByOGSAccountID]?[viewerID])
        XCTAssertNil(preferences[.blockedPlayersByOGSAccountID]?[otherAccountID])
        withExtendedLifetime(other) {}
    }

    /// Another window signs in with a second account. This window drops the
    /// first account's list when it hears of it, and takes the list the
    /// other window stored for the second account when it catches up.
    func testAWindowWhoseAccountAnotherWindowChangedDropsTheEarlierAccountsList() throws {
        let preferences = makePreferences()
        let otherSocket = FakeWebsocket()
        let other = makeService(preferences: preferences, socket: otherSocket)
        try signIn(other, as: viewerID)
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        otherSocket.authenticate()
        waitUntil("the first account's list") { other.chatBlockedPlayerIDs == [self.ignoredID] }
        let window = makeService(preferences: preferences, socket: FakeWebsocket())
        try restoreSignIn(window, as: viewerID)
        XCTAssertEqual(window.chatBlockedPlayerIDs, [ignoredID], "The window starts with the stored list.")

        try signIn(other, as: otherAccountID)
        BlocksURLProtocol.answer(.body(blocks(chat: [strangerID])))
        otherSocket.authenticate()
        waitUntil("the second account's list") { other.chatBlockedPlayerIDs == [self.strangerID] }
        XCTAssertEqual(preferences[.blockedPlayersByOGSAccountID]?[otherAccountID],
                       [OGSBlockedPlayer(playerID: strangerID, blockChat: true)])
        settle()
        XCTAssertFalse(window.chatBlockedPlayerIDs.contains(ignoredID),
                       "The first account's list must not hide for the second.")

        // The window comes back, and its own read is not answered yet.
        BlocksURLProtocol.answer(.hold)
        window.loadOverview()
        waitUntil("the window's read was sent") { BlocksURLProtocol.heldCount >= 1 }
        try restoreSignIn(window, as: otherAccountID)
        XCTAssertEqual(window.user?.id, otherAccountID)
        XCTAssertEqual(window.chatBlockedPlayerIDs, [strangerID],
                       "The second account's stored list stands in until its list is read.")

        BlocksURLProtocol.releaseHeld(with: blocks(chat: [strangerID, ignoredID]))
        waitUntil("the read's answer") { window.chatBlockedPlayerIDs == [self.strangerID, self.ignoredID] }
        withExtendedLifetime(other) {}
    }

    /// Another window signs out. This window still shows the account until
    /// it reads the sign-in again (older than the block list, and wider),
    /// but its block list goes at once.
    func testAnotherWindowsSignOutTakesThisWindowsList() throws {
        let preferences = makePreferences()
        let otherSocket = FakeWebsocket()
        let other = makeService(preferences: preferences, socket: otherSocket)
        try signIn(other, as: viewerID)
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        otherSocket.authenticate()
        waitUntil("the list") { other.chatBlockedPlayerIDs == [self.ignoredID] }
        let window = makeService(preferences: preferences, socket: FakeWebsocket())
        try restoreSignIn(window, as: viewerID)
        XCTAssertEqual(window.chatBlockedPlayerIDs, [ignoredID])

        other.logout()
        settle()
        XCTAssertNil(preferences[.ogsUIConfig], "The stored sign-in is gone.")
        XCTAssertTrue(window.chatBlockedPlayerIDs.isEmpty, "Signed out, nothing is blocked.")
        XCTAssertEqual(preferences[.blockedPlayersByOGSAccountID]?[viewerID]?.map(\.playerID), [ignoredID],
                       "What was stored stays for the account's next sign-in.")
        // Nor does the window read a list with no sign-in behind it.
        let reads = BlocksURLProtocol.blocksRequestCount
        window.loadOverview()
        settle()
        XCTAssertEqual(BlocksURLProtocol.blocksRequestCount, reads)
    }

    // MARK: Two windows and a superchat

    /// The second window opened the ignored moderator's thread, so its
    /// replay was dropped; the first window hears the superchat first.
    func testAWindowWhoseReplayWasDroppedAsksAgainWhenAnotherWindowHeardTheSuperchatFirst() throws {
        let preferences = makePreferences()
        let store = SuperchatStore(preferences: nil, scheduler: IdleScheduler(), now: { 1_000 })
        let firstSocket = FakeWebsocket()
        let first = makeService(preferences: preferences, socket: firstSocket)
        first.superchatStore = store
        try signIn(first, as: viewerID)
        firstSocket.authenticatedUserID = viewerID
        let secondSocket = FakeWebsocket()
        let second = makeService(preferences: preferences, socket: secondSocket)
        second.superchatStore = store
        try restoreSignIn(second, as: viewerID)
        secondSocket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        firstSocket.authenticate()
        secondSocket.authenticate()
        waitUntil("both lists") {
            first.chatBlockedPlayerIDs == [self.moderatorID] && second.chatBlockedPlayerIDs == [self.moderatorID]
        }

        second.setUpNewPeerIfNecessary(peerId: moderatorID)
        secondSocket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "history"))
        XCTAssertEqual(second.privateMessagesByPeerId[moderatorID]?.count, 0)
        XCTAssertEqual(secondSocket.loadedConversations.filter { $0 == moderatorID }.count, 1)

        firstSocket.deliver("private-superchat", superchat(moderatorID, enable: true))
        XCTAssertEqual(second.superchatCover?.isOn, true, "The second window is covered from the shared store.")
        // The second window's own frame, the last of its replay.
        secondSocket.deliver("private-superchat", superchat(moderatorID, enable: true))
        XCTAssertEqual(secondSocket.loadedConversations.filter { $0 == moderatorID }.count, 2,
                       "The history the filter dropped must be asked for again.")
        secondSocket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "history"))
        XCTAssertEqual(second.privateMessagesByPeerId[moderatorID]?.map(\.content.id), ["history"])
        withExtendedLifetime(first) {}
    }

    /// A window opened after the superchat ended and before Done. Its end
    /// card's log asks for the conversation (PrivateMessageLog.onAppear),
    /// and shows what the first window's card shows.
    func testAWindowOpenedAfterASuperchatEndedShowsWhatTheFirstWindowShows() throws {
        let preferences = makePreferences()
        let store = SuperchatStore(preferences: nil, scheduler: IdleScheduler(), now: { 1_000 })
        let firstSocket = FakeWebsocket()
        let first = makeService(preferences: preferences, socket: firstSocket)
        first.superchatStore = store
        try signIn(first, as: viewerID)
        firstSocket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        firstSocket.authenticate()
        waitUntil("the list") { first.chatBlockedPlayerIDs == [self.moderatorID] }
        firstSocket.deliver("private-superchat", superchat(moderatorID, enable: true))
        firstSocket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "question"))
        firstSocket.deliver("private-message", message(from: viewerID, to: moderatorID, id: "answer"))
        firstSocket.deliver("private-superchat", superchat(moderatorID, enable: false))
        XCTAssertEqual(store.covers[viewerID]?.awaitsDone, true)
        XCTAssertEqual(Set(first.privateMessagesByPeerId[moderatorID]?.map(\.content.id) ?? []), ["question", "answer"])

        let secondSocket = FakeWebsocket()
        secondSocket.authenticatedUserID = viewerID
        let second = makeService(preferences: preferences, socket: secondSocket)
        second.superchatStore = store
        try restoreSignIn(second, as: viewerID)
        secondSocket.authenticate()
        XCTAssertEqual(second.superchatCover?.awaitsDone, true, "The new window is covered too.")
        second.setUpNewPeerIfNecessary(peerId: moderatorID)
        XCTAssertTrue(secondSocket.loadedConversations.contains(moderatorID))
        // The replay: both sides, and no superchat frame, since it has ended.
        secondSocket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "question"))
        secondSocket.deliver("private-message", message(from: viewerID, to: moderatorID, id: "answer"))
        XCTAssertEqual(Set(second.privateMessagesByPeerId[moderatorID]?.map(\.content.id) ?? []), ["question", "answer"],
                       "Both windows' end cards show the same conversation.")

        // What the moderator writes after the end is dropped in both.
        for (socket, service) in [(firstSocket, first), (secondSocket, second)] {
            socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "later", at: afterTheEnd))
            XCTAssertEqual(Set(service.privateMessagesByPeerId[moderatorID]?.map(\.content.id) ?? []),
                           ["question", "answer"])
        }
        store.done(accountID: viewerID)
        XCTAssertNil(second.privateMessagesByPeerId[moderatorID])
        withExtendedLifetime(first) {}
    }

    /// Both windows hear the start; only the first one's connection hears
    /// the end. The second window ignores the moderator again from the end
    /// on, as the shared cover says, and drops the conversation at Done.
    func testAWindowThatDidNotHearTheEndItselfIgnoresTheModeratorAgain() throws {
        let preferences = makePreferences()
        let store = SuperchatStore(preferences: nil, scheduler: IdleScheduler(), now: { 1_000 })
        let firstSocket = FakeWebsocket()
        let first = makeService(preferences: preferences, socket: firstSocket)
        first.superchatStore = store
        try signIn(first, as: viewerID)
        firstSocket.authenticatedUserID = viewerID
        let secondSocket = FakeWebsocket()
        let second = makeService(preferences: preferences, socket: secondSocket)
        second.superchatStore = store
        try restoreSignIn(second, as: viewerID)
        secondSocket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        firstSocket.authenticate()
        secondSocket.authenticate()
        waitUntil("both lists") {
            first.chatBlockedPlayerIDs == [self.moderatorID] && second.chatBlockedPlayerIDs == [self.moderatorID]
        }
        firstSocket.deliver("private-superchat", superchat(moderatorID, enable: true))
        secondSocket.deliver("private-superchat", superchat(moderatorID, enable: true))
        secondSocket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "during"))
        XCTAssertEqual(second.privateMessagesByPeerId[moderatorID]?.map(\.content.id), ["during"])

        firstSocket.deliver("private-superchat", superchat(moderatorID, enable: false))
        XCTAssertEqual(store.covers[viewerID]?.awaitsDone, true)
        secondSocket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "after the end",
                                                        at: afterTheEnd))
        XCTAssertEqual(second.privateMessagesByPeerId[moderatorID]?.map(\.content.id), ["during"],
                       "After the end the moderator is ignored again, in every window.")
        store.done(accountID: viewerID)
        XCTAssertNil(second.privateMessagesByPeerId[moderatorID], "At Done the conversation goes, in every window.")
        withExtendedLifetime(first) {}
    }

    /// The order OGS gives: each window hears the end on its own
    /// connection, the first window's first.
    func testBothWindowsHearingTheEndIgnoreTheModeratorAgain() throws {
        let preferences = makePreferences()
        let store = SuperchatStore(preferences: nil, scheduler: IdleScheduler(), now: { 1_000 })
        let firstSocket = FakeWebsocket()
        let first = makeService(preferences: preferences, socket: firstSocket)
        first.superchatStore = store
        try signIn(first, as: viewerID)
        firstSocket.authenticatedUserID = viewerID
        let secondSocket = FakeWebsocket()
        let second = makeService(preferences: preferences, socket: secondSocket)
        second.superchatStore = store
        try restoreSignIn(second, as: viewerID)
        secondSocket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        firstSocket.authenticate()
        secondSocket.authenticate()
        waitUntil("both lists") {
            first.chatBlockedPlayerIDs == [self.moderatorID] && second.chatBlockedPlayerIDs == [self.moderatorID]
        }
        firstSocket.deliver("private-superchat", superchat(moderatorID, enable: true))
        secondSocket.deliver("private-superchat", superchat(moderatorID, enable: true))
        secondSocket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "during"))

        firstSocket.deliver("private-superchat", superchat(moderatorID, enable: false))
        secondSocket.deliver("private-superchat", superchat(moderatorID, enable: false))
        secondSocket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "after the end",
                                                        at: afterTheEnd))
        XCTAssertEqual(second.privateMessagesByPeerId[moderatorID]?.map(\.content.id), ["during"])
        store.done(accountID: viewerID)
        XCTAssertNil(second.privateMessagesByPeerId[moderatorID])
        XCTAssertNil(first.privateMessagesByPeerId[moderatorID])
    }

    // MARK: A chat reset

    /// Two read lines, a chat reset, then a change to the list.
    func testAChatResetFollowedByABlockListChangeNeverCountsBelowZero() throws {
        let socket = FakeWebsocket()
        let service = makeFixtureService(socket: socket)
        let game = makeGame(id: 49, service: service)
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 1))
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 2))
        game.markAllChatAsRead()
        XCTAssertEqual(game.chatUnreadCount, 0)
        var counts = [Int]()
        game.$chatUnreadCount.dropFirst().sink { counts.append($0) }.store(in: &cancellables)

        game.resetChats()
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.deliverBlocksChanged()
        waitUntil("the block") { service.chatBlockedPlayerIDs == [self.ignoredID] }
        XCTAssertEqual(game.chatUnreadCount, 0, "Both lines are read.")
        XCTAssertTrue(counts.allSatisfy { $0 >= 0 }, "Published after the reset: \(counts)")
    }

    /// The reset and the replay alone, with no block list: nothing read
    /// counts as unread on the way, and nothing below zero.
    func testAReplayAfterAChatResetCountsOnlyWhatWasNotRead() throws {
        let service = makeFixtureService()
        let game = makeGame(id: 50, service: service)
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 1))
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 2))
        game.addChatLine(try chatLine(id: "c", from: strangerID, at: 3))
        game.markAllChatAsRead()
        var counts = [Int]()
        game.$chatUnreadCount.dropFirst().sink { counts.append($0) }.store(in: &cancellables)

        game.resetChats()
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 1))
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 2))
        game.addChatLine(try chatLine(id: "c", from: strangerID, at: 3))
        game.addChatLine(try chatLine(id: "d", from: strangerID, at: 4))
        XCTAssertEqual(game.chatUnreadCount, 1, "The replay ends at the line last read; one came after it.")
        XCTAssertEqual(counts, [0, 0, 0, 1], "Published during the replay")
    }

    /// Lines replayed out of order after a reset.
    func testAReplayOutOfOrderAfterAChatResetEndsRead() throws {
        let service = makeFixtureService()
        let game = makeGame(id: 51, service: service)
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 1))
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 2))
        game.addChatLine(try chatLine(id: "c", from: strangerID, at: 3))
        game.markAllChatAsRead()

        game.resetChats()
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 2))
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 1))
        game.addChatLine(try chatLine(id: "c", from: strangerID, at: 3))
        XCTAssertEqual(game.chatLog.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(game.chatUnreadCount, 0, "Once the line last read has come again, nothing is unread.")
        game.addChatLine(try chatLine(id: "d", from: strangerID, at: 4))
        XCTAssertEqual(game.chatUnreadCount, 1)
    }

    /// A replay that no longer has the line last read: what came before it
    /// stays read, and what comes after counts.
    func testAReplayWithoutTheLineLastReadKeepsWhatCameBeforeItRead() throws {
        let service = makeFixtureService()
        let game = makeGame(id: 52, service: service)
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 1))
        game.addChatLine(try chatLine(id: "b", from: strangerID, at: 2))
        game.markAllChatAsRead()

        game.resetChats()
        game.addChatLine(try chatLine(id: "a", from: strangerID, at: 1))
        XCTAssertEqual(game.chatUnreadCount, 0)
        game.addChatLine(try chatLine(id: "c", from: strangerID, at: 3))
        XCTAssertEqual(game.chatUnreadCount, 1)
    }

    /// A replay can stall for longer than the chat waits for it. A line that
    /// comes after that is as read as it was, whatever others were sent in the
    /// same second.
    func testLinesThatComeAfterTheWaitForAReplayAreAsReadAsBefore() throws {
        let service = makeFixtureService(blocked: [OGSBlockedPlayer(playerID: ignoredID, blockChat: true)])
        let game = makeGame(id: 55, service: service)
        game.chatReplayPatience = 0.05
        let oldest = try chatLine(id: "oldest", from: strangerID, at: 1)
        let read = [
            try chatLine(id: "middle", from: strangerID, at: 2), try chatLine(id: "hidden", from: ignoredID, at: 2),
            try chatLine(id: "last-but-one", from: strangerID, at: 3),
        ]
        let removed = try chatLine(id: "removed", from: strangerID, at: 3), new = try chatLine(id: "new", from: strangerID, at: 3)
        ([oldest] + read + [removed]).forEach(game.addChatLine)
        game.markAllChatAsRead()
        game.addChatLine(new)
        XCTAssertEqual(game.chatUnreadCount, 1)

        for replay in 1...2 {
            game.resetChats()
            game.addChatLine(oldest)
            waitUntil("the end of the wait") { game.chatLog.count == 1 }
            XCTAssertEqual(game.chatUnreadCount, 0)
            for line in read {
                game.addChatLine(line)
                XCTAssertEqual(game.chatUnreadCount, 0, "Replay \(replay), \(line.id).")
            }
            game.addChatLine(new)
            XCTAssertEqual(game.chatUnreadCount, 1, "Replay \(replay).")
        }
    }

    func testASecondResetKeepsTheOriginalCutoffUntilTheReadLineReturns() throws {
        let service = makeFixtureService(blocked: [OGSBlockedPlayer(playerID: ignoredID, blockChat: true)])
        let game = makeGame(id: 53, service: service)
        let oldest = try chatLine(id: "oldest", from: strangerID, at: 1)
        let middle = try chatLine(id: "middle", from: strangerID, at: 2)
        let lastRead = try chatLine(id: "last-read", from: strangerID, at: 3)
        [oldest, middle, lastRead].forEach { game.addChatLine($0) }
        game.markAllChatAsRead()

        game.resetChats()
        game.addChatLine(oldest)
        game.resetChats()
        game.addChatLine(middle)
        XCTAssertEqual(game.chatUnreadCount, 0)

        game.addChatLine(try chatLine(id: "hidden", from: ignoredID, at: 5))
        game.addChatLine(try chatLine(id: "new", from: strangerID, at: 4))
        game.addChatLine(oldest)
        XCTAssertEqual(game.chatUnreadCount, 1)
        game.addChatLine(lastRead)
        XCTAssertEqual(game.chatUnreadCount, 1)
    }

    /// The lines from before a reset still show until the replay has caught
    /// up: a player blocked meanwhile is gone from them at once.
    func testABlockDuringAReplayHidesTheLinesThatStillShow() throws {
        let socket = FakeWebsocket()
        let service = makeFixtureService(socket: socket)
        let game = makeGame(id: 54, service: service)
        let lines = [
            try chatLine(id: "a", from: strangerID, at: 1), try chatLine(id: "b", from: ignoredID, at: 2),
            try chatLine(id: "c", from: strangerID, at: 3),
        ]
        lines.forEach(game.addChatLine)
        var shown = [[String]]()
        game.visibleChatChanges.sink { _ in shown.append(game.visibleChatLog.map(\.id)) }.store(in: &cancellables)

        game.resetChats()
        game.addChatLine(lines[0])
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.deliverBlocksChanged()
        waitUntil("the block") { service.chatBlockedPlayerIDs == [self.ignoredID] }
        XCTAssertEqual(shown, [["a", "c"]])
        lines.dropFirst().forEach(game.addChatLine)
        XCTAssertEqual(shown, [["a", "c"]])
        XCTAssertEqual(game.visibleChatLog.map(\.id), ["a", "c"])
        XCTAssertEqual(game.chatLog.map(\.id), ["a", "b", "c"])
    }

    // MARK: Writing to an ignored player

    /// A message typed in a thread whose peer the account ignores, opened
    /// from the player's profile: as in the web client's chat window, it
    /// goes to OGS and shows in the thread. The player's own stay hidden.
    func testAMessageSentToAnIgnoredPlayerGoesAndIsShown() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        try signIn(service, as: viewerID)
        socket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.authenticate()
        waitUntil("the list") { service.chatBlockedPlayerIDs == [self.ignoredID] }
        service.setUpNewPeerIfNecessary(peerId: ignoredID)

        socket.echoesPrivateMessages = true
        var echo: [String: Any]?
        socket.beforePrivateMessageAcknowledgement = { frame in
            echo = frame
            socket.deliver("private-message", frame)
        }
        var outcome = "no answer"
        service.sendPrivateMessage(to: OGSUser(username: "player-\(ignoredID)", id: ignoredID, rank: 25), message: "Hello")
            .sink(receiveCompletion: { if case .failure(let error) = $0 { outcome = "failure: \(error)" } },
                  receiveValue: { _ in outcome = "success" })
            .store(in: &cancellables)
        settle(0.1)
        XCTAssertEqual(outcome, "success")
        XCTAssertEqual(socket.sentPrivateMessagePeers, [ignoredID], "It goes to OGS.")
        XCTAssertEqual(service.privateMessagesByPeerId[ignoredID]?.map(\.content.message), ["Hello"],
                       "And shows in the thread it was typed in.")

        socket.beforePrivateMessageAcknowledgement = nil
        socket.deliver("private-message", try XCTUnwrap(echo))
        socket.deliver("private-message", message(from: viewerID, to: ignoredID, id: "old replay", at: 50))
        socket.deliver("private-message", message(from: viewerID, to: ignoredID, id: "another window", at: 250))
        socket.deliver("private-message", message(from: ignoredID, to: viewerID, id: "reply", at: 300))
        XCTAssertEqual(service.privateMessagesByPeerId[ignoredID]?.map(\.content.message), ["Hello"],
                       "The ignored player's reply stays hidden.")
        XCTAssertEqual(service.privateMessagesUnreadCount, 0)
        // A list read again keeps what was sent here.
        socket.deliverBlocksChanged()
        waitUntil("the list was read again") { BlocksURLProtocol.blocksRequestCount == 2 }
        settle()
        XCTAssertEqual(service.privateMessagesByPeerId[ignoredID]?.map(\.content.message), ["Hello"])
    }

    func testDoneRestoresOnlyMessagesSentLocallyBeforeTheSuperchat() throws {
        let preferences = makePreferences()
        let socket = FakeWebsocket()
        let service = makeService(preferences: preferences, socket: socket)
        let store = SuperchatStore(preferences: nil, scheduler: IdleScheduler())
        service.superchatStore = store
        try signIn(service, as: viewerID)
        socket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [moderatorID])))
        socket.authenticate()
        waitUntil("the list") { service.chatBlockedPlayerIDs == [self.moderatorID] }

        let moderator = OGSUser(username: "moderator", id: moderatorID)
        socket.echoesPrivateMessages = true
        service.sendPrivateMessage(to: moderator, message: "ordinary send")
            .sink(receiveCompletion: { _ in }, receiveValue: { _ in }).store(in: &cancellables)
        socket.deliver("private-superchat", superchat(moderatorID, enable: true))
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "notice", at: 300))
        socket.deliver("private-superchat", superchat(moderatorID, enable: false))
        service.sendPrivateMessage(to: moderator, message: "end card reply")
            .sink(receiveCompletion: { _ in }, receiveValue: { _ in }).store(in: &cancellables)
        XCTAssertEqual(Set(service.privateMessagesByPeerId[moderatorID]?.map(\.content.message) ?? []),
                       ["ordinary send", "notice", "end card reply"])

        store.done(accountID: viewerID)
        XCTAssertEqual(service.privateMessagesByPeerId[moderatorID]?.map(\.content.message), ["ordinary send"])
        XCTAssertEqual(service.privateMessagesUnreadCount, 0)
        XCTAssertEqual(preferences[.latestPrivateMessageTimestampByOGSAccountAndPeerID]?[viewerID]?[moderatorID], 200)
        // A later superchat may replay the same notice.
        socket.deliver("private-superchat", superchat(moderatorID, enable: true))
        socket.deliver("private-message", message(from: moderatorID, to: viewerID, id: "notice", at: 300))
        XCTAssertEqual(service.privateMessagesByPeerId[moderatorID]?.map(\.content.message), ["ordinary send", "notice"])
    }

    /// A conversation left open in the Messages pane when its peer is
    /// blocked: it empties, as the app drops a newly ignored player's
    /// conversation, and what is sent from it then goes and shows.
    func testAThreadLeftOpenWhenItsPeerIsBlockedShowsWhatIsSentFromIt() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        try signIn(service, as: viewerID)
        socket.authenticatedUserID = viewerID
        socket.authenticate()
        settle()
        socket.deliver("private-message", message(from: strangerID, to: viewerID, id: "hi"))
        XCTAssertEqual(service.privateMessagesByPeerId[strangerID]?.count, 1)

        BlocksURLProtocol.answer(.body(blocks(chat: [strangerID])))
        socket.deliverBlocksChanged()
        waitUntil("the block") { service.chatBlockedPlayerIDs == [self.strangerID] }
        XCTAssertNil(service.privateMessagesByPeerId[strangerID])

        socket.echoesPrivateMessages = true
        service.sendPrivateMessage(to: OGSUser(username: "player-\(strangerID)", id: strangerID, rank: 25), message: "Bye")
            .sink(receiveCompletion: { _ in }, receiveValue: { _ in })
            .store(in: &cancellables)
        settle(0.1)
        XCTAssertEqual(socket.sentPrivateMessagePeers, [strangerID])
        XCTAssertEqual(service.privateMessagesByPeerId[strangerID]?.map(\.content.message), ["Bye"])
    }

    /// A player the user wrote to while ignoring them, then unblocked, then
    /// blocked again: the second block empties the thread as any new block
    /// does, what the player wrote between the two included.
    func testABlockAgainAfterAnUnblockHidesWhatThePlayerWroteMeanwhile() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        try signIn(service, as: viewerID)
        socket.authenticatedUserID = viewerID
        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.authenticate()
        waitUntil("the list") { service.chatBlockedPlayerIDs == [self.ignoredID] }
        service.setUpNewPeerIfNecessary(peerId: ignoredID)
        socket.echoesPrivateMessages = true
        service.sendPrivateMessage(to: OGSUser(username: "player-\(ignoredID)", id: ignoredID, rank: 25), message: "Hello")
            .sink(receiveCompletion: { _ in }, receiveValue: { _ in })
            .store(in: &cancellables)
        settle(0.1)
        XCTAssertEqual(service.privateMessagesByPeerId[ignoredID]?.map(\.content.message), ["Hello"])

        BlocksURLProtocol.answer(.body(blocks()))
        socket.deliverBlocksChanged()
        waitUntil("the unblock") { service.chatBlockedPlayerIDs.isEmpty }
        socket.deliver("private-message", message(from: ignoredID, to: viewerID, id: "between", at: 300))
        XCTAssertTrue(service.privateMessagesByPeerId[ignoredID]?.contains { $0.content.message == "between" } == true,
                      "While the player is not ignored, what they write shows.")

        BlocksURLProtocol.answer(.body(blocks(chat: [ignoredID])))
        socket.deliverBlocksChanged()
        waitUntil("the block again") { service.chatBlockedPlayerIDs == [self.ignoredID] }
        settle()
        XCTAssertNil(service.privateMessagesByPeerId[ignoredID], "The second block empties the thread.")
        XCTAssertFalse(service.privateMessagesUnreadPeerIds.contains(ignoredID))
        XCTAssertEqual(service.privateMessagesUnreadCount, 0)
    }

    // MARK: An unblocked challenger

    /// A player cached while their open challenge was hidden: the challenge
    /// comes back with what the cache knows of them, as a listed one has it.
    func testAChallengePutBackHasItsCachedPlayer() throws {
        let socket = FakeWebsocket()
        let service = makeFixtureService(socket: socket, blocked: [
            OGSBlockedPlayer(playerID: gamesBlockedID, blockGames: true),
        ])
        socket.deliver("seekgraph/global", [seekGraphChallenge(51, challengerID: gamesBlockedID)])
        XCTAssertTrue(service.eligibleOpenChallengeById.isEmpty)
        let icon = "https://blocks.ogs.test/icon-\(gamesBlockedID).png"
        BlocksURLProtocol.answerPlayers(#"[{"id":\#(gamesBlockedID),"username":"player-\#(gamesBlockedID)","icon":"\#(icon)"}]"#)
        service.performFetchCachedPlayers(withIds: [gamesBlockedID])
        waitUntil("the player was cached") { service.cachedUsersById[self.gamesBlockedID] != nil }
        // The cache's observer merges the challenges listed then, after 0.2 s.
        settle(0.5)

        BlocksURLProtocol.answer(.body("[]"))
        socket.deliverBlocksChanged()
        waitUntil("the unblock") { service.blockedPlayersByID.isEmpty }
        XCTAssertEqual(service.eligibleOpenChallengeById[51]?.challenger?.icon, icon)
    }

    // MARK: Builders

    private func makePreferences() -> UserDefaults {
        let suite = "com.honganhkhoa.Surround.BlockedPlayersTests.\(UUID().uuidString)"
        preferenceSuites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func makeHTTPClient() -> AlamofireOGSHTTPClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BlocksURLProtocol.self]
        return AlamofireOGSHTTPClient(
            session: Session(configuration: configuration),
            cookieStorage: configuration.httpCookieStorage
        )
    }

    /// A service as the app makes it: it keeps its account's state in its
    /// preferences, and starts signed in when they hold a sign-in.
    private func makeService(preferences: UserDefaults? = nil, socket: FakeWebsocket) -> OGSService {
        makeService(preferences: preferences ?? makePreferences(), socket: socket, state: nil)
    }

    /// A signed-in service from a bootstrap state, as previews and offline
    /// UI tests make it. It reads `me/blocks` like any other.
    private func makeFixtureService(
        socket: FakeWebsocket = FakeWebsocket(),
        blocked: [OGSBlockedPlayer] = [],
        state: OGSService.BootstrapState? = nil
    ) -> OGSService {
        var state = state ?? signedInState()
        if !blocked.isEmpty { state.blockedPlayers = blocked }
        return makeService(preferences: makePreferences(), socket: socket, state: state)
    }

    private func signedInState() -> OGSService.BootstrapState {
        var state = OGSService.BootstrapState()
        state.isLoggedIn = true
        state.user = OGSUser(username: "viewer", id: viewerID, rank: 25)
        return state
    }

    private func makeService(
        preferences: UserDefaults, socket: FakeWebsocket, state: OGSService.BootstrapState?
    ) -> OGSService {
        OGSService(
            environment: OGSEnvironment(rootURL: URL(string: "https://blocks.ogs.test")!),
            httpClient: makeHTTPClient(),
            preferences: preferences,
            ogsWebsocket: socket,
            connectsAutomatically: false,
            usesSurroundOverviewService: false,
            enablesAppSideEffects: false,
            startsTimers: false,
            installsObservers: false,
            keepAliveScheduler: IdleScheduler(),
            initialState: state
        )
    }

    private func signIn(_ service: OGSService, as userID: Int) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        service.preferences[.ogsSessionId] = "test-session-\(userID)"
        service.ogsUIConfig = try decoder.decode(OGSUIConfig.self, from: Data(
            #"{"csrf_token":"test-csrf","user_jwt":"test-jwt-\#(userID)","user":{"id":\#(userID),"username":"player-\#(userID)","anonymous":false}}"#.utf8
        ))
        XCTAssertEqual(service.user?.id, userID)
    }

    /// What a launch does once its observers are in: a service made here
    /// without them reads the stored sign-in when it is given again. The
    /// account is the same, so nothing is reset.
    private func restoreSignIn(_ service: OGSService, as userID: Int) throws {
        XCTAssertEqual(service.preferences[.ogsUIConfig]?.user.id, userID)
        try signIn(service, as: userID)
    }

    private func makeGame(id: Int, service: OGSService) -> Game {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(id))
        game.ogs = service
        return game
    }

    /// A `me/blocks` answer, in the two shapes a flag has been seen in.
    private func blocks(chat: [Int] = [], games: [Int] = []) -> String {
        let entries = chat.map { #"{"blocked":\#($0),"block_chat":true,"block_games":false,"block_announcements":false}"# }
            + games.map { #"{"blocked":\#($0),"block_chat":0,"block_games":1,"block_announcements":0}"# }
        return "[" + entries.joined(separator: ",") + "]"
    }

    private func chatLine(
        id: String, from playerID: Int, at timestamp: Double, move: Int? = nil,
        channel: String = "main", body: Any = "Hello"
    ) throws -> OGSChatLine {
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var line: [String: Any] = [
            "chat_id": id, "date": timestamp, "player_id": playerID,
            "username": "player-\(playerID)", "body": body,
        ]
        if let move { line["move_number"] = move }
        return try decoder.decode(OGSChatLine.self, from: ["channel": channel, "line": line])
    }

    /// - Parameter time: OGS's time for the message. The default is long
    ///   before any superchat a test ends, whose end is timed by the clock.
    private func message(from senderID: Int, to recipientID: Int, id: String, senderClass: String? = nil,
                         at time: Double = 100) -> [String: Any] {
        var sender: [String: Any] = ["id": senderID, "username": "player-\(senderID)"]
        if let senderClass { sender["ui_class"] = senderClass }
        return [
            "from": sender,
            "to": ["id": recipientID, "username": "player-\(recipientID)"],
            "message": ["i": id, "m": id, "t": time],
        ]
    }

    /// A time after the end of a superchat a test ends now.
    private var afterTheEnd: Double { Date().timeIntervalSince1970 + 3_600 }

    private func superchat(_ moderatorID: Int, enable: Bool) -> [String: Any] {
        [
            "moderator_id": moderatorID, "moderator_username": "moderator-\(moderatorID)", "enable": enable,
            "player_id": viewerID, "player_username": "viewer",
        ]
    }

    private func seekGraphChallenge(_ id: Int, challengerID: Int) -> [String: Any] {
        [
            "challenge_id": id,
            "user_id": challengerID,
            "username": "player-\(challengerID)",
            "rank": 25.0,
            "min_rank": 5,
            "max_rank": 38,
            "game_id": id + 1_000,
            "name": "Blocked players",
            "ranked": false,
            "handicap": 0,
            "komi": NSNull(),
            "rules": "japanese",
            "width": 9,
            "height": 9,
            "challenger_color": "black",
            "disable_analysis": false,
            "time_control_parameters": [
                "per_move": 20,
                "pause_on_weekends": false,
                "speed": "live",
                "system": "simple",
                "time_control": "simple",
            ],
            "rengo": false,
            "rengo_nominees": [],
            "rengo_black_team": [],
            "rengo_white_team": [],
            "rengo_auto_start": 0,
        ]
    }

    // MARK: Waiting

    /// Runs the main run loop, where the service hears its answers, until
    /// `condition` holds.
    private func waitUntil(
        _ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "Timed out waiting for \(what)", file: file, line: line)
    }

    /// Gives an answer that must change nothing the time to arrive. A check
    /// after it can only pass early, never fail by timing.
    private func settle(_ interval: TimeInterval = 0.3) {
        let deadline = Date().addingTimeInterval(interval)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }
}
