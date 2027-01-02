//
//  OGSServiceEventTests.swift
//  SurroundTests
//

import Alamofire
import Combine
import DictionaryCoding
import XCTest

// Async tests share the main actor with service timers and socket callbacks.
// @Published emits before storing its new value, so an expectation must not
// resume a test midway through the callback's remaining state updates.
final class OGSServiceEventTests: XCTestCase {
    private final class RejectingURLProtocol: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            client?.urlProtocol(
                self,
                didFailWithError: URLError(.notConnectedToInternet)
            )
        }

        override func stopLoading() {}
    }

    private final class QuickMatchStatsURLProtocol: URLProtocol {
        enum Plan {
            case response(statusCode: Int, body: Data)
            case failure(URLError)
            case hold
        }

        private static let lock = NSLock()
        private static var plans = [String: [Plan]]()
        private static var requests = [URLRequest]()
        private static var requestObservers = [String: () -> Void]()
        private static var stopObservers = [String: () -> Void]()

        static func reset() {
            lock.lock()
            plans.removeAll()
            requests.removeAll()
            requestObservers.removeAll()
            stopObservers.removeAll()
            lock.unlock()
        }

        static func ranks(in request: URLRequest) -> String? {
            guard let url = request.url,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.path == "/termination-api/automatch-stats" else {
                return nil
            }
            return components.queryItems?.first { $0.name == "ranks" }?.value
        }

        static func enqueue(_ plan: Plan, ranks: String) {
            lock.lock()
            plans[ranks, default: []].append(plan)
            lock.unlock()
        }

        static func observeNextRequest(ranks: String, _ observer: @escaping () -> Void) {
            lock.lock()
            requestObservers[ranks] = observer
            lock.unlock()
        }

        static func requestSnapshot() -> [URLRequest] {
            lock.lock()
            defer { lock.unlock() }
            return requests
        }

        static func observeNextStop(ranks: String, _ observer: @escaping () -> Void) {
            lock.lock()
            stopObservers[ranks] = observer
            lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(
            for request: URLRequest
        ) -> URLRequest { request }

        override func startLoading() {
            let ranks = Self.ranks(in: request) ?? ""
            Self.lock.lock()
            Self.requests.append(request)
            var pendingPlans = Self.plans[ranks, default: []]
            let plan = pendingPlans.isEmpty
                ? Plan.failure(URLError(.resourceUnavailable))
                : pendingPlans.removeFirst()
            Self.plans[ranks] = pendingPlans
            let observer = Self.requestObservers.removeValue(forKey: ranks)
            Self.lock.unlock()
            observer?()

            switch plan {
            case .response(let statusCode, let body):
                respond(statusCode: statusCode, body: body)
            case .failure(let error):
                client?.urlProtocol(self, didFailWithError: error)
            case .hold:
                break
            }
        }

        override func stopLoading() {
            let ranks = Self.ranks(in: request) ?? ""
            Self.lock.lock()
            let observer = Self.stopObservers.removeValue(forKey: ranks)
            Self.lock.unlock()
            observer?()
        }

        private func respond(statusCode: Int, body: Data) {
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(
                self,
                didReceive: response,
                cacheStoragePolicy: .notAllowed
            )
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private final class QuickMatchStatsEventMonitor: EventMonitor {
        let queue = DispatchQueue.main
        private var observedRequests = Set<UUID>()
        private var completionObservers = [String: (AFDataResponse<Data?>) -> Void]()

        func observeCompletion(
            ranks: String,
            _ observer: @escaping (AFDataResponse<Data?>) -> Void
        ) {
            completionObservers[ranks] = observer
        }

        func request<Value>(_ request: DataRequest, didParseResponse response: DataResponse<Value, AFError>) {
            guard let urlRequest = request.request,
                  let ranks = QuickMatchStatsURLProtocol.ranks(in: urlRequest),
                  observedRequests.insert(request.id).inserted,
                  let observer = completionObservers.removeValue(forKey: ranks) else {
                return
            }
            // didParseResponse precedes the service callback. A second response
            // handler runs after responseJSON's handler on the same main queue.
            request.response(queue: .main, completionHandler: observer)
        }
    }

    private class FakeWebsocket: OGSWebsocketProtocol {
        struct Emission {
            let command: String
            let data: Any?
            let hasResultCallback: Bool
        }

        var serverEventCallback: ((String, Any?) -> Void)?
        var onConnectTasks: [() -> Void] = []
        var onStatusChanged: (() -> Void)?
        var authenticationConfigProvider: () -> OGSUIConfig? = { nil }
        var authenticated = true
        var authenticatedUserID: Int?
        var opened = true
        var status = OGSWebsocketStatus.connected
        var drift = 0.0
        var latency = 0.0
        var emissions = [Emission]()
        var gamelistResults: [[String: Any]]?
        var holdGameList = false
        var gameListReplies: [OGSWebsocketResultCallback] = []
        private(set) var closeThenReconnectCount = 0
        var onCloseThenReconnect: (() -> Void)?
        private(set) var connectCount = 0
        /// Off for a Retry whose attempt fails: the socket reports
        /// `.connecting` and the test drops it again.
        var connectOpensSocket = true

        func connect() {
            connectCount += 1
            guard connectOpensSocket else {
                status = .connecting
                onStatusChanged?()
                return
            }
            openSocket()
        }

        func openSocket(authenticate: Bool = false) {
            opened = true
            authenticated = false
            status = .connected
            onStatusChanged?()
            let tasks = onConnectTasks
            onConnectTasks = []
            tasks.forEach { $0() }
            deliver(name: "surround/socketOpened")
            if authenticate {
                markAuthenticated()
            }
        }

        func markAuthenticated() {
            authenticated = true
            deliver(name: "surround/socketAuthenticated")
        }

        func dropSocket() {
            opened = false
            authenticated = false
            status = .reconnecting
            onStatusChanged?()
            deliver(name: "surround/socketClosed")
        }

        func close() {
            opened = false
            authenticated = false
            status = .disconnected
            onStatusChanged?()
        }

        func reconnectIfNeeded() {}
        func closeThenReconnect() {
            closeThenReconnectCount += 1
            onCloseThenReconnect?()
            dropSocket()
        }

        func emit(command: String, data: Any?, resultCallback: OGSWebsocketResultCallback?) {
            emissions.append(.init(
                command: command,
                data: data,
                hasResultCallback: resultCallback != nil
            ))
            if command == "gamelist/query", holdGameList, let resultCallback {
                gameListReplies.append(resultCallback)
            } else if command == "gamelist/query", let gamelistResults {
                resultCallback?(["results": gamelistResults], nil)
            } else {
                resultCallback?(nil, nil)
            }
        }

        func deliver(name: String, data: Any? = nil) {
            serverEventCallback?(name, data)
        }
    }

    private var preferenceSuite: String!

    override func tearDown() {
        QuickMatchStatsURLProtocol.reset()
        ChallengePostURLProtocol.body = ""
        ChallengePostURLProtocol.statusCode = 200
        if let preferenceSuite {
            UserDefaults.standard.removePersistentDomain(forName: preferenceSuite)
        }
        super.tearDown()
    }

    func testSendChatEmitsOnlyPrimaryClientChannelsWithCompletePayload() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 42))
        let channels: [OGSChatSendChannel] = [
            .main,
            .malkovich,
            .personal,
        ]

        for channel in channels {
            _ = service.sendChat(
                in: game,
                channel: channel,
                body: "message on \(channel.rawValue)"
            )
        }

        let chatEmissions = socket.emissions.filter {
            $0.command == "game/chat"
        }
        XCTAssertEqual(chatEmissions.count, channels.count)

        for (emission, channel) in zip(chatEmissions, channels) {
            let payload = try XCTUnwrap(emission.data as? [String: Any])
            XCTAssertEqual(payload["type"] as? String, channel.rawValue)
            XCTAssertEqual(payload["game_id"] as? Int, 42)
            XCTAssertEqual(payload["move_number"] as? Int, 0)
            XCTAssertEqual(
                payload["body"] as? String,
                "message on \(channel.rawValue)"
            )
            XCTAssertFalse(emission.hasResultCallback)
        }

        XCTAssertEqual(
            Set(chatEmissions.compactMap {
                ($0.data as? [String: Any])?["type"] as? String
            }),
            Set(["main", "malkovich", "personal"])
        )
    }

    func testShareVariationEmitsTypedPayloadWithOfficialMoveAndTrimmedName() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 242))
        game.ogs = service
        service.user = game.blackPlayer
        service.isLoggedIn = true
        var variation = try makeShareableVariation(in: game)
        variation.markups = [
            BoardPoint(row: 2, column: 4): BoardMarkup(label: "A"),
            BoardPoint(row: 0, column: 0): BoardMarkup(
                shapes: [.triangle]
            ),
        ]
        service.connect(
            to: game,
            withChat: true,
            owner: .explicit(UUID())
        )
        socket.emissions.removeAll()

        try service.shareVariation(
            variation,
            in: game,
            channel: .personal,
            name: "  Study line  \n"
        )

        XCTAssertEqual(socket.emissions.count, 1)
        let emission = try XCTUnwrap(socket.emissions.first)
        XCTAssertEqual(emission.command, "game/chat")
        XCTAssertFalse(emission.hasResultCallback)
        let payload = try XCTUnwrap(emission.data as? [String: Any])
        XCTAssertEqual(payload["game_id"] as? Int, 242)
        XCTAssertEqual(payload["move_number"] as? Int, 2)
        XCTAssertEqual(payload["type"] as? String, "personal")
        let body = try XCTUnwrap(payload["body"] as? [String: Any])
        XCTAssertEqual(body["type"] as? String, "analysis")
        XCTAssertEqual(body["from"] as? Int, 1)
        XCTAssertEqual(body["moves"] as? String, "bb..")
        XCTAssertEqual(body["name"] as? String, "Study line")
        let marks = try XCTUnwrap(body["marks"] as? [String: String])
        XCTAssertEqual(marks["A"], "ec")
        XCTAssertEqual(marks["triangle"], "aa")
    }

    func testShareMarksOnlyVariationFromMainBranchPosition() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 246))
        game.ogs = service
        service.user = game.blackPlayer
        service.isLoggedIn = true
        service.connect(
            to: game,
            withChat: true,
            owner: .explicit(UUID())
        )
        socket.emissions.removeAll()
        let position = game.currentPosition
        let variation = Variation(
            position: position,
            basePosition: position,
            moves: [],
            markups: [
                BoardPoint(row: 0, column: 0): BoardMarkup(label: "A")
            ]
        )

        try service.shareVariation(
            variation,
            in: game,
            channel: .main,
            name: "Marks only"
        )

        let emission = try XCTUnwrap(socket.emissions.first)
        let payload = try XCTUnwrap(emission.data as? [String: Any])
        let body = try XCTUnwrap(payload["body"] as? [String: Any])
        XCTAssertEqual(body["from"] as? Int, position.lastMoveNumber)
        XCTAssertEqual(body["moves"] as? String, "")
        XCTAssertEqual((body["marks"] as? [String: String])?["A"], "aa")
    }

    func testReceivedMarksOnlyVariationDoesNotMutateLivePosition() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 247))
        game.ogs = service
        let livePosition = game.currentPosition
        service.connect(
            to: game,
            withChat: true,
            owner: .explicit(UUID())
        )

        socket.deliver(
            name: "game/247/chat",
            data: analysisChatEvent(
                name: "Marks only",
                from: livePosition.lastMoveNumber,
                moves: "",
                marks: ["A": "ec", "triangle": "aa"]
            )
        )

        let receivedVariation = try XCTUnwrap(game.chatLog.last?.variation)
        XCTAssertTrue(game.currentPosition === livePosition)
        XCTAssertTrue(receivedVariation.basePosition === livePosition)
        XCTAssertTrue(receivedVariation.position === livePosition)
        XCTAssertTrue(receivedVariation.moves.isEmpty)
        XCTAssertEqual(
            receivedVariation.markups[BoardPoint(row: 2, column: 4)]?.label,
            "A"
        )
        XCTAssertEqual(
            receivedVariation.markups[
                BoardPoint(row: 0, column: 0)
            ]?.shapes,
            [.triangle]
        )
    }

    func testReceivedTranslatedBotChatWithNullMoveNumberIsRetained() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 248))
        game.ogs = service
        service.connect(
            to: game,
            withChat: true,
            owner: .explicit(UUID())
        )

        socket.deliver(
            name: "game/248/chat",
            data: [
                "channel": "main",
                "line": [
                    "body": [
                        "type": "translated",
                        "en": "Undo requested",
                    ],
                    "chat_id": "translated-bot-line",
                    "date": 1_700_000_000.0,
                    "move_number": NSNull(),
                    "player_id": 0,
                    "username": "DangoApp",
                ],
            ]
        )

        let receivedLine = try XCTUnwrap(game.chatLog.last)
        XCTAssertEqual(receivedLine.id, "translated-bot-line")
        XCTAssertEqual(receivedLine.body, "Undo requested")
        XCTAssertNil(receivedLine.moveNumber)
        XCTAssertEqual(receivedLine.user.id, 0)
        XCTAssertEqual(receivedLine.user.username, "DangoApp")
    }

    func testReceivedLegacyAnalysisUsesTypedDecoderInServicePath() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 249))
        game.ogs = service
        service.connect(
            to: game,
            withChat: true,
            owner: .explicit(UUID())
        )

        socket.deliver(
            name: "game/249/chat",
            data: [
                "channel": "main",
                "line": [
                    "body": [
                        "type": "analysis",
                        "branch_move": 1,
                        "moves": "aa",
                        "name": "Legacy branch",
                    ],
                    "chat_id": "legacy-analysis-line",
                    "date": 1_700_000_000.0,
                    "move_number": NSNull(),
                    "player_id": 1,
                    "username": "black",
                ],
            ]
        )

        let receivedLine = try XCTUnwrap(game.chatLog.last)
        XCTAssertTrue(receivedLine.isAnalysis)
        XCTAssertEqual(receivedLine.variationData?.fromMoveNumber, 0)
        XCTAssertEqual(receivedLine.variationData?.moves, "aa")
        XCTAssertNotNil(receivedLine.variation)

        socket.deliver(
            name: "game/249/chat",
            data: [
                "channel": "main",
                "line": [
                    "body": [
                        "type": "analysis",
                        "branch_move": Int.min,
                        "from": 0,
                        "moves": "bb",
                        "name": "Checked legacy branch",
                    ],
                    "chat_id": "checked-legacy-analysis-line",
                    "date": 1_700_000_001.0,
                    "move_number": NSNull(),
                    "player_id": 1,
                    "username": "black",
                ],
            ]
        )

        let checkedLine = try XCTUnwrap(game.chatLog.last)
        XCTAssertEqual(checkedLine.id, "checked-legacy-analysis-line")
        XCTAssertEqual(checkedLine.variationData?.fromMoveNumber, 0)
        XCTAssertEqual(checkedLine.variationData?.moves, "bb")
        XCTAssertNotNil(checkedLine.variation)
    }

    func testShareVariationAutoNamesFromReceivedAndReservedNumbersAndResolvesSpectatorChannel() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 243))
        game.ogs = service
        service.user = OGSUser(
            username: "spectator",
            id: 99,
            ranking: 25,
            uiClass: "",
            professional: false,
            ratings: nil
        )
        service.isLoggedIn = true
        let variation = try makeShareableVariation(in: game)
        service.connect(
            to: game,
            withChat: true,
            owner: .explicit(UUID())
        )
        socket.deliver(
            name: "game/243/chat",
            data: analysisChatEvent(
                name: "Variation 4",
                from: 1,
                moves: "bb..",
                marks: ["A": "ec", "circle": "aa"]
            )
        )
        let receivedVariation = try XCTUnwrap(game.chatLog.last?.variation)
        XCTAssertEqual(
            receivedVariation.markups[BoardPoint(row: 2, column: 4)]?.label,
            "A"
        )
        XCTAssertEqual(
            receivedVariation.markups[BoardPoint(row: 0, column: 0)]?.shapes,
            [.circle]
        )
        // A reconnect has yet to bring that line back.
        socket.deliver(name: "game/243/reset-chats")
        socket.emissions.removeAll()

        try service.shareVariation(
            variation,
            in: game,
            channel: .personal,
            name: " \n"
        )
        try service.shareVariation(
            variation,
            in: game,
            channel: .malkovich,
            name: ""
        )
        try service.shareVariation(
            variation,
            in: game,
            channel: .personal,
            name: " v12 appendix "
        )
        try service.shareVariation(
            variation,
            in: game,
            channel: .personal,
            name: ""
        )

        let chatEmissions = socket.emissions.filter { $0.command == "game/chat" }
        XCTAssertEqual(chatEmissions.count, 4)
        XCTAssertEqual(
            chatEmissions.compactMap {
                (($0.data as? [String: Any])?["body"] as? [String: Any])?["name"]
                    as? String
            },
            ["5", "6", "v12 appendix", "13"]
        )
        XCTAssertEqual(
            Set(chatEmissions.compactMap {
                ($0.data as? [String: Any])?["type"] as? String
            }),
            ["main"]
        )
        XCTAssertTrue(chatEmissions.allSatisfy {
            (($0.data as? [String: Any])?["body"] as? [String: Any])?["marks"] == nil
        })
    }

    func testShareVariationRejectsUnavailableSocketChatAndStaleVariationWithoutEmission() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 244))
        game.ogs = service
        service.user = game.blackPlayer
        let variation = try makeShareableVariation(in: game)
        service.connect(
            to: game,
            withChat: false,
            owner: .explicit(UUID())
        )
        socket.emissions.removeAll()

        XCTAssertThrowsError(
            try service.shareVariation(
                variation,
                in: game,
                channel: .main,
                name: "Not logged in"
            )
        )
        service.isLoggedIn = true
        XCTAssertThrowsError(
            try service.shareVariation(
                variation,
                in: game,
                channel: .main,
                name: "No chat"
            )
        )

        let chatOwner = OGSService.GameConnectionOwner.explicit(UUID())
        service.connect(to: game, withChat: true, owner: chatOwner)
        socket.emissions.removeAll()
        socket.authenticated = false
        XCTAssertThrowsError(
            try service.shareVariation(
                variation,
                in: game,
                channel: .main,
                name: "No auth"
            )
        )
        socket.authenticated = true

        let unregisteredPosition = try game.initialPosition.makeMove(
            move: .placeStone(4, 4)
        )
        let staleVariation = Variation(
            position: unregisteredPosition,
            basePosition: game.initialPosition,
            moves: [.placeStone(4, 4)]
        )
        XCTAssertThrowsError(
            try service.shareVariation(
                staleVariation,
                in: game,
                channel: .main,
                name: "Stale"
            )
        )
        XCTAssertFalse(socket.emissions.contains { $0.command == "game/chat" })
    }

    func testShareVariationRejectsDifferentGameInstanceForConnectedGameID() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let connectedGame = Game(ogsGame: try makeEmptyGameData(id: 245))
        let staleGame = Game(ogsGame: try makeEmptyGameData(id: 245))
        connectedGame.ogs = service
        staleGame.ogs = service
        service.user = connectedGame.blackPlayer
        service.isLoggedIn = true
        service.connect(
            to: connectedGame,
            withChat: true,
            owner: .explicit(UUID())
        )
        let staleVariation = try makeShareableVariation(in: staleGame)
        socket.emissions.removeAll()

        XCTAssertThrowsError(
            try service.shareVariation(
                staleVariation,
                in: staleGame,
                channel: .main,
                name: "Stale model"
            )
        )
        XCTAssertFalse(socket.emissions.contains { $0.command == "game/chat" })
    }

    func testGameEventsUpdateConnectedGameAndReconnectSubscription() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let gameData = try makeEmptyGameData(id: 42)
        let game = Game(ogsGame: gameData)
        game.ogs = service

        service.connect(to: game, owner: .explicit(UUID()))
        XCTAssertEqual(socket.emissions.map(\.command), ["game/connect"])

        socket.deliver(
            name: "game/42/move",
            data: ["move_number": 1, "move": [0, 0, 125, false]]
        )
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 1)
        XCTAssertEqual(game.currentPosition.lastMove, .placeStone(0, 0))
        XCTAssertEqual(game.currentPosition[0, 0], .hasStone(.black))

        socket.deliver(name: "game/42/undo_requested", data: 1)
        XCTAssertEqual(game.undoRequest, OGSUndoRequest(moveNumber: 1))

        socket.deliver(name: "game/42/undo_accepted", data: 1)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)

        socket.deliver(name: "game/42/phase", data: "stone removal")
        XCTAssertEqual(game.gamePhase, .stoneRemoval)

        socket.dropSocket()
        socket.openSocket(authenticate: true)
        XCTAssertEqual(socket.emissions.filter { $0.command == "game/connect" }.count, 2)
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }

    /// v148: one disconnect snapshot per game, shared by every Game Detail
    /// clock. A later local tick or another pair asking again cannot move it;
    /// reconnection clears it.
    func testDisconnectFreezesOneClockSnapshotPerGameUntilReconnected() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        socket.openSocket(authenticate: true)
        drainMainQueue()
        XCTAssertEqual(service.socketStatus, .connected)
        let data = try makeEmptyGameData(id: 4242)
        let game = Game(ogsGame: data)
        game.clock = data.clock
        game.clock?.blackTime.thinkingTimeLeft = 272
        let canonical = service.connect(to: game, owner: .detail(UUID()))
        XCTAssertNil(canonical.disconnectedClock, "Connected games hold no snapshot")

        socket.dropSocket()
        drainMainQueue()
        XCTAssertEqual(service.socketStatus, .reconnecting)
        XCTAssertEqual(canonical.disconnectedClock?.blackTime.thinkingTimeLeft, 272,
                       "Leaving .connected freezes the clock it had")
        canonical.clock?.blackTime.thinkingTimeLeft = 265
        service.freezeClockIfDisconnected(canonical)
        XCTAssertEqual(canonical.disconnectedClock?.blackTime.thinkingTimeLeft, 272,
                       "A pair mounted later reads the same snapshot, not the local tick")
        XCTAssertEqual(canonical.clock?.blackTime.thinkingTimeLeft, 265, "The shared model is never stopped")

        socket.openSocket(authenticate: true)
        drainMainQueue()
        XCTAssertNil(canonical.disconnectedClock, "Reconnection clears the snapshot")
        service.freezeClockIfDisconnected(canonical)
        XCTAssertNil(canonical.disconnectedClock, "No snapshot is taken while connected")
    }

    func testGameOpenedWhileDisconnectedFreezesAtItsKnownClock() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        socket.openSocket(authenticate: true)
        socket.dropSocket()
        drainMainQueue()
        XCTAssertEqual(service.socketStatus, .reconnecting)
        let data = try makeEmptyGameData(id: 4243)
        let game = Game(ogsGame: data)
        game.clock = data.clock
        game.clock?.whiteTime.thinkingTimeLeft = 375
        let canonical = service.connect(to: game, owner: .detail(UUID()))
        XCTAssertEqual(canonical.disconnectedClock?.whiteTime.thinkingTimeLeft, 375)
        canonical.clock?.whiteTime.thinkingTimeLeft = 360
        XCTAssertEqual(canonical.disconnectedClock?.whiteTime.thinkingTimeLeft, 375)
    }

    func testMissingRengoPlayersRequestOneSnapshotAndRecoverInServerOrder() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var data = try makeEmptyGameData(id: 425)
        data.rengo = true
        let game = Game(ogsGame: data)
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        socket.emissions.removeAll()
        let blackID = data.players.black.id
        let whiteID = data.players.white.id
        let missingID = 999_999
        let update: [String: Any] = [
            "players": ["black": missingID, "white": whiteID],
            "rengo_teams": ["black": [missingID, blackID], "white": [whiteID]],
        ]

        socket.deliver(name: "game/425/player_update", data: update)
        socket.deliver(name: "game/425/player_update", data: update)

        XCTAssertNil(game.currentPlayer(with: .black))
        XCTAssertNil(game.orderedRengoTeam[.black])
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])

        var replacement = try makeEmptyGameDataPayload(id: 425)
        let missing: [String: Any] = ["username": "New teammate", "id": missingID]
        let players = try XCTUnwrap(replacement["players"] as? [String: Any])
        replacement["rengo"] = true
        replacement["rengo_teams"] = [
            "black": [missing, try XCTUnwrap(players["black"])],
            "white": [try XCTUnwrap(players["white"])],
        ]
        replacement["player_pool"] = [String(missingID): missing]
        socket.deliver(name: "game/425/gamedata", data: replacement)

        XCTAssertFalse(game.hasUnresolvedRengoPlayers)
        XCTAssertEqual(game.currentPlayer(with: .black)?.id, missingID)
        XCTAssertEqual(game.orderedRengoTeam[.black]?.map(\.id), [missingID, blackID])
        XCTAssertEqual(game.orderedRengoTeam[.white]?.map(\.id), [whiteID])
        socket.emissions.removeAll()
        socket.deliver(name: "game/425/player_update", data: update)
        XCTAssertTrue(socket.emissions.isEmpty)
    }

    func testIncompleteRengoSnapshotFinishesRecoveryWithoutRepeatingRosterRequests() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, gameResynchronizationTimeout: 0)
        var data = try makeEmptyGameData(id: 427)
        data.rengo = true
        let game = Game(ogsGame: data)
        game.ogs = service
        let owner = OGSService.GameConnectionOwner.explicit(UUID())
        service.connect(to: game, owner: owner)
        defer { service.releaseConnection(gameID: 427, owner: owner) }
        socket.emissions.removeAll()
        let update: [String: Any] = [
            "rengo_teams": [
                "black": [999_997, data.players.black.id],
                "white": [data.players.white.id],
            ],
        ]
        socket.deliver(name: "game/427/player_update", data: update)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])

        var incomplete = try makeEmptyGameDataPayload(id: 427)
        incomplete["rengo"] = true
        incomplete["moves"] = [[0, 0, 0, false, ["player_update": update]] as [Any]]
        socket.deliver(name: "game/427/gamedata", data: incomplete)
        XCTAssertTrue(game.hasUnresolvedRengoPlayers)
        socket.emissions.removeAll()
        socket.deliver(name: "game/427/player_update", data: update)
        socket.deliver(name: "game/427/move", data: [
            "move_number": 2, "move": [1, 0, 0],
        ])

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
        XCTAssertTrue(socket.emissions.isEmpty)

        let unexpectedFallback = expectation(description: "Accepted snapshot cancels transport fallback")
        unexpectedFallback.isInverted = true
        socket.onCloseThenReconnect = { unexpectedFallback.fulfill() }
        wait(for: [unexpectedFallback], timeout: 0.05)
        XCTAssertEqual(socket.closeThenReconnectCount, 0)

        // Missing player metadata must not block repair of a later board gap.
        socket.deliver(name: "game/427/move", data: [
            "move_number": 4, "move": [2, 0, 0],
        ])
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
    }

    func testRengoUpdateDuringRecoveryDoesNotSuppressUnrequestedPlayers() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var data = try makeEmptyGameData(id: 428)
        data.rengo = true
        let game = Game(ogsGame: data)
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        socket.emissions.removeAll()
        let firstUpdate: [String: Any] = [
            "rengo_teams": [
                "black": [999_991, data.players.black.id],
                "white": [data.players.white.id],
            ],
        ]
        let secondUpdate: [String: Any] = [
            "rengo_teams": [
                "black": [999_992, data.players.black.id],
                "white": [data.players.white.id],
            ],
        ]
        socket.deliver(name: "game/428/player_update", data: firstUpdate)
        socket.deliver(name: "game/428/player_update", data: secondUpdate)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])

        var snapshot = try makeEmptyGameDataPayload(id: 428)
        snapshot["rengo"] = true
        snapshot["moves"] = [[0, 0, 0, false, ["player_update": firstUpdate]] as [Any]]
        socket.deliver(name: "game/428/gamedata", data: snapshot)
        socket.emissions.removeAll()
        socket.deliver(name: "game/428/player_update", data: firstUpdate)
        XCTAssertTrue(socket.emissions.isEmpty)
        socket.deliver(name: "game/428/player_update", data: secondUpdate)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])
    }

    func testRengoRosterResolutionAndConnectionReleaseAllowNewRecoveryEpisodes() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var data = try makeEmptyGameData(id: 429)
        data.rengo = true
        let game = Game(ogsGame: data)
        game.ogs = service
        let owner = OGSService.GameConnectionOwner.explicit(UUID())
        service.connect(to: game, owner: owner)
        let missingUpdate: [String: Any] = [
            "rengo_teams": [
                "black": [999_993, data.players.black.id],
                "white": [data.players.white.id],
            ],
        ]
        var snapshot = try makeEmptyGameDataPayload(id: 429)
        snapshot["rengo"] = true
        snapshot["moves"] = [[0, 0, 0, false, ["player_update": missingUpdate]] as [Any]]
        socket.deliver(name: "game/429/gamedata", data: snapshot)
        socket.emissions.removeAll()
        socket.deliver(name: "game/429/player_update", data: missingUpdate)
        XCTAssertTrue(socket.emissions.isEmpty)

        socket.deliver(name: "game/429/player_update", data: [
            "rengo_teams": [
                "black": [data.players.black.id], "white": [data.players.white.id],
            ],
        ])
        XCTAssertFalse(game.hasUnresolvedRengoPlayers)
        socket.deliver(name: "game/429/player_update", data: missingUpdate)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])

        socket.deliver(name: "game/429/gamedata", data: snapshot)
        service.releaseConnection(gameID: 429, owner: owner)
        service.connect(to: game, owner: owner)
        socket.emissions.removeAll()
        socket.deliver(name: "game/429/player_update", data: missingUpdate)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])
    }

    func testMoveWithUnresolvedRengoPlayerRequestsFreshGameData() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var data = try makeEmptyGameData(id: 426)
        data.rengo = true
        let game = Game(ogsGame: data)
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        socket.emissions.removeAll()
        let update: [String: Any] = [
            "players": ["black": 999_998, "white": data.players.white.id],
            "rengo_teams": [
                "black": [999_998, data.players.black.id],
                "white": [data.players.white.id],
            ],
        ]
        socket.deliver(name: "game/426/move", data: [
            "move_number": 1,
            "move": [0, 0, 125, false, ["player_update": update]] as [Any],
        ])

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 1)
        XCTAssertTrue(game.hasUnresolvedRengoPlayers)
        XCTAssertNil(game.currentPlayer(with: .black))
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])
    }

    func testRengoMoveIgnoresPlayerOnlyMetadataAndStillAppliesLegalMove() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var data = try makeEmptyGameData(id: 430)
        var replacementBlack = data.players.black
        replacementBlack.id = 900_101
        var replacementWhite = data.players.white
        replacementWhite.id = 900_102
        data.rengo = true
        data.rengoTeams = .init(
            black: [data.players.black, replacementBlack],
            white: [data.players.white, replacementWhite]
        )
        data.playerPool = [replacementBlack.id: replacementBlack, replacementWhite.id: replacementWhite]
        let game = Game(ogsGame: data)
        game.ogs = service
        let owner = OGSService.GameConnectionOwner.explicit(UUID())
        service.connect(to: game, owner: owner)
        defer { service.releaseConnection(gameID: 430, owner: owner) }
        socket.emissions.removeAll()

        socket.deliver(name: "game/430/move", data: [
            "move_number": 1,
            "move": [0, 0, 125, false, ["player_update": [
                "players": ["black": replacementBlack.id, "white": replacementWhite.id],
                "rengo_teams": [String: Any](),
            ]]] as [Any],
        ])

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 1)
        XCTAssertEqual(game.currentPosition.lastMove, .placeStone(0, 0))
        XCTAssertEqual(game.currentPosition[0, 0], .hasStone(.black))
        XCTAssertEqual(game.blackPlayer?.id, data.players.black.id)
        XCTAssertEqual(game.whitePlayer?.id, data.players.white.id)
        XCTAssertEqual(game.orderedRengoTeam[.black]?.map(\.id), [data.players.black.id, replacementBlack.id])
        XCTAssertEqual(game.orderedRengoTeam[.white]?.map(\.id), [data.players.white.id, replacementWhite.id])
        XCTAssertNil(game.latestPlayerUpdate)
        XCTAssertFalse(game.hasUnresolvedRengoPlayers)
        XCTAssertTrue(socket.emissions.isEmpty)
    }

    func testOrdinaryMoveAppliesPlayerOnlyMetadataUsingKnownPlayerPool() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var data = try makeEmptyGameData(id: 431)
        var replacementBlack = data.players.black
        replacementBlack.id = 900_103
        var replacementWhite = data.players.white
        replacementWhite.id = 900_104
        data.playerPool = [replacementBlack.id: replacementBlack, replacementWhite.id: replacementWhite]
        let game = Game(ogsGame: data)
        game.ogs = service
        let owner = OGSService.GameConnectionOwner.explicit(UUID())
        service.connect(to: game, owner: owner)
        defer { service.releaseConnection(gameID: 431, owner: owner) }
        socket.emissions.removeAll()

        socket.deliver(name: "game/431/move", data: [
            "move_number": 1,
            "move": [0, 0, 125, false, ["played_by": data.players.black.id, "player_update": [
                "players": ["black": replacementBlack.id, "white": replacementWhite.id],
                "rengo_teams": [String: Any](),
            ]]] as [Any],
        ])

        XCTAssertFalse(game.rengo)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 1)
        XCTAssertEqual(game.currentPosition[0, 0], .hasStone(.black))
        XCTAssertEqual(game.blackPlayer?.id, replacementBlack.id)
        XCTAssertEqual(game.whitePlayer?.id, replacementWhite.id)
        XCTAssertEqual(game.latestPlayerUpdate?.players?.black, replacementBlack.id)
        XCTAssertEqual(game.latestPlayerUpdate?.players?.white, replacementWhite.id)
        XCTAssertNil(game.latestPlayerUpdate?.rengoTeams)
        XCTAssertTrue(socket.emissions.isEmpty)
    }

    func testConditionalMovesEventRoutesRuntimePayloadAndSurvivesReconnectAndGameData() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 120))
        game.ogs = service
        service.user = game.blackPlayer
        service.connect(to: game, owner: .explicit(UUID()))
        try game.makeMove(move: .placeStone(4, 4))
        let playerID = try XCTUnwrap(game.blackId)

        socket.deliver(
            name: "game/120/conditional_moves",
            data: [
                "game_id": 120,
                "player_id": playerID,
                "move_number": 1,
                "moves": twoBranchConditionalMovesRoot(),
            ]
        )

        XCTAssertEqual(game.conditionalMovePlan?.gameID, 120)
        XCTAssertEqual(game.conditionalMovePlan?.ownerID, playerID)
        XCTAssertEqual(game.conditionalMovePlan?.rootMoveNumber, 1)
        XCTAssertEqual(
            game.conditionalMoveBranches.map(\.id),
            ["1:..cc", "1:aabb"]
        )

        socket.dropSocket()
        socket.openSocket(authenticate: true)

        XCTAssertNotNil(game.conditionalMovePlan)
        XCTAssertEqual(
            game.conditionalMoveBranches.map(\.id),
            ["1:..cc", "1:aabb"]
        )

        var gameData = try makeEmptyGameDataPayload(id: 120)
        gameData["moves"] = [[4, 4, 0]]
        socket.deliver(name: "game/120/gamedata", data: gameData)

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 1)
        XCTAssertNotNil(game.conditionalMovePlan)
        XCTAssertEqual(
            game.conditionalMoveBranches.map(\.id),
            ["1:..cc", "1:aabb"]
        )
    }

    func testConditionalMoveSubmissionSendsFullTreeWithoutCallbackAndWaitsForPush() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 125))
        game.ogs = service
        service.user = game.blackPlayer
        service.connect(to: game, owner: .explicit(UUID()))
        try game.makeMove(move: .placeStone(4, 4))
        let ownerID = try XCTUnwrap(game.blackId)
        let plan = try ConditionalMovePlan(
            gameID: 125,
            ownerID: ownerID,
            rootMoveNumber: 1,
            paths: [[.placeStone(0, 0), .placeStone(1, 1)]]
        )
        let completed = expectation(description: "conditional moves acknowledged")
        var completionResult: Result<Void, Error>?
        let cancellable = service.submitConditionalMovePlan(plan, for: game).sink(
            receiveCompletion: { completion in
                switch completion {
                case .finished:
                    completionResult = .success(())
                case .failure(let error):
                    completionResult = .failure(error)
                }
                completed.fulfill()
            },
            receiveValue: {}
        )

        let emitted = expectation(description: "conditional command emitted")
        DispatchQueue.main.async { emitted.fulfill() }
        wait(for: [emitted], timeout: 1)

        let emission = try XCTUnwrap(
            socket.emissions.last { $0.command == "game/conditional_moves/set" }
        )
        XCTAssertFalse(emission.hasResultCallback)
        let payload = try XCTUnwrap(emission.data as? [String: Any])
        XCTAssertEqual(payload["game_id"] as? Int, 125)
        XCTAssertEqual(payload["move_number"] as? Int, 1)
        let root = try XCTUnwrap(payload["conditional_moves"] as? [Any])
        XCTAssertEqual(root.count, 2)
        XCTAssertTrue(root[0] is NSNull)
        let children = try XCTUnwrap(root[1] as? [String: Any])
        let firstReply = try XCTUnwrap(children["aa"] as? [Any])
        XCTAssertEqual(firstReply[0] as? String, "bb")
        XCTAssertNil(game.conditionalMovePlan)
        XCTAssertTrue(service.isConditionalMoveSubmissionPending(gameID: 125))

        socket.deliver(
            name: "game/125/conditional_moves",
            data: [
                "game_id": 125,
                "player_id": ownerID,
                "move_number": 1,
                "moves": root,
            ]
        )

        wait(for: [completed], timeout: 1)
        withExtendedLifetime(cancellable) {}
        if case .failure(let error) = completionResult {
            XCTFail("Unexpected conditional update failure: \(error)")
        }
        XCTAssertEqual(game.conditionalMovePlan, plan)
        XCTAssertFalse(service.isConditionalMoveSubmissionPending(gameID: 125))
    }

    @MainActor
    func testOfflineConditionalMoveSubmissionEchoesAuthoritativeUpdate() async throws {
        let service = makeService(
            socket: OGSOfflineNoOpWebsocket(),
            conditionalMoveSubmissionTimeout: 1
        )
        let game = Game(ogsGame: try makeEmptyGameData(id: 126))
        game.ogs = service
        service.user = game.blackPlayer
        service.connect(to: game, owner: .explicit(UUID()))
        try game.makeMove(move: .placeStone(4, 4))
        let ownerID = try XCTUnwrap(game.blackId)
        let initialPlan = try ConditionalMovePlan(
            gameID: 126,
            ownerID: ownerID,
            rootMoveNumber: 1,
            paths: [
                [.placeStone(0, 0), .placeStone(1, 1)],
                [.placeStone(2, 2), .placeStone(3, 3)],
            ]
        )
        XCTAssertTrue(
            game.setConditionalMovePlan(initialPlan, expectedOwnerID: ownerID)
        )
        let removedBranch = try XCTUnwrap(game.conditionalMoveBranches.first)
        let removedID = removedBranch.variationID
        let replacement = try XCTUnwrap(
            initialPlan.removingVariations([removedID], ownerID: ownerID)
        )
        let completed = expectation(description: "offline conditional echo")
        var completionError: Error?
        let cancellable = service.submitConditionalMovePlan(
            replacement,
            for: game
        ).sink { completion in
            if case .failure(let error) = completion {
                completionError = error
            }
            completed.fulfill()
        } receiveValue: {}

        // The offline echo and its Combine completion are dispatched through
        // the main run loop. Give a contended CI runner enough time to service
        // those callbacks while keeping the production submission timeout at
        // one second so this still exercises the same behavior.
        await fulfillment(of: [completed], timeout: 10)
        withExtendedLifetime(cancellable) {}
        XCTAssertNil(completionError)
        XCTAssertEqual(game.conditionalMovePlan, replacement)
        XCTAssertFalse(
            game.moveTree.isConditionalVariationPosition(
                removedBranch.position
            )
        )
    }

    func testConditionalMovesEventBeforeGameDataRetainsPlanUntilRootHydrates() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let hydrationData = try makeEmptyGameData(id: 124)
        let game = Game(
            width: 5,
            height: 5,
            blackName: hydrationData.players.black.username,
            whiteName: hydrationData.players.white.username,
            gameId: .OGS(124)
        )
        game.blackPlayer = hydrationData.players.black
        game.whitePlayer = hydrationData.players.white
        game.ogs = service
        service.user = game.blackPlayer
        service.connect(to: game, owner: .explicit(UUID()))
        let playerID = try XCTUnwrap(game.blackId)

        socket.deliver(
            name: "game/124/conditional_moves",
            data: [
                "game_id": 124,
                "player_id": playerID,
                "move_number": 1,
                "moves": oneBranchConditionalMovesRoot(),
            ]
        )

        XCTAssertNil(game.gameData)
        XCTAssertEqual(game.conditionalMovePlan?.rootMoveNumber, 1)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)

        var gameData = try makeEmptyGameDataPayload(id: 124)
        gameData["moves"] = [[4, 4, 0]]
        socket.deliver(name: "game/124/gamedata", data: gameData)

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 1)
        XCTAssertEqual(game.conditionalMovePlan?.rootMoveNumber, 1)
        XCTAssertEqual(game.conditionalMoveBranches.map(\.id), ["1:aabb"])
    }

    func testConditionalMovesEventAcceptsProtocolAliasAndExplicitClearForms() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 121))
        game.ogs = service
        service.user = game.blackPlayer
        service.connect(to: game, owner: .explicit(UUID()))
        let playerID = try XCTUnwrap(game.blackId)

        socket.deliver(
            name: "game/121/conditional_moves",
            data: [
                "game_id": 121,
                "player_id": playerID,
                "move_number": 0,
                "conditional_moves": oneBranchConditionalMovesRoot(),
            ]
        )
        XCTAssertEqual(game.conditionalMoveBranches.map(\.id), ["0:aabb"])

        socket.deliver(
            name: "game/121/conditional_moves",
            data: [
                "game_id": 121,
                "player_id": playerID,
                "move_number": 0,
                "moves": NSNull(),
            ]
        )
        XCTAssertNil(game.conditionalMovePlan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)

        socket.deliver(
            name: "game/121/conditional_moves",
            data: [
                "game_id": 121,
                "player_id": playerID,
                "move_number": 0,
                "moves": oneBranchConditionalMovesRoot(),
            ]
        )
        XCTAssertNotNil(game.conditionalMovePlan)

        socket.deliver(
            name: "game/121/conditional_moves",
            data: [
                "game_id": 121,
                "player_id": playerID,
                "move_number": 0,
                "conditional_moves": [NSNull(), [String: Any]()],
            ]
        )
        XCTAssertNil(game.conditionalMovePlan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)

        socket.deliver(
            name: "game/121/conditional_moves",
            data: [
                "game_id": 121,
                "player_id": playerID,
                "move_number": 0,
                "moves": oneBranchConditionalMovesRoot(),
            ]
        )
        XCTAssertNotNil(game.conditionalMovePlan)
        socket.deliver(name: "game/121/phase", data: "finished")
        XCTAssertNil(game.conditionalMovePlan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)
    }

    func testConditionalMovesEventRejectsWrongGameAndOwnerWithoutReplacingPlan() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 122))
        game.ogs = service
        service.user = game.blackPlayer
        service.connect(to: game, owner: .explicit(UUID()))
        let playerID = try XCTUnwrap(game.blackId)

        socket.deliver(
            name: "game/122/conditional_moves",
            data: [
                "game_id": 122,
                "player_id": playerID,
                "move_number": 0,
                "moves": oneBranchConditionalMovesRoot(),
            ]
        )
        let installedPlan = try XCTUnwrap(game.conditionalMovePlan)

        socket.deliver(
            name: "game/122/conditional_moves",
            data: [
                "game_id": 999,
                "player_id": playerID,
                "move_number": 0,
                "moves": NSNull(),
            ]
        )
        XCTAssertEqual(game.conditionalMovePlan, installedPlan)

        // Both wire moves are valid, but the response repeats the occupied
        // opponent point. The all-illegal update must be transactional.
        socket.deliver(
            name: "game/122/conditional_moves",
            data: [
                "game_id": 122,
                "player_id": playerID,
                "move_number": 0,
                "moves": [
                    NSNull(),
                    ["cc": ["cc", [String: Any]()] as [Any]],
                ] as [Any],
            ]
        )
        XCTAssertEqual(game.conditionalMovePlan, installedPlan)
        XCTAssertEqual(game.conditionalMoveBranches.map(\.id), ["0:aabb"])

        socket.deliver(
            name: "game/122/conditional_moves",
            data: [
                "game_id": 122,
                "player_id": playerID,
                "move_number": 0,
                "moves": ["aa", [String: Any]()],
            ]
        )
        XCTAssertEqual(game.conditionalMovePlan, installedPlan)

        socket.deliver(
            name: "game/122/conditional_moves",
            data: [
                "game_id": 122,
                "player_id": try XCTUnwrap(game.whiteId),
                "move_number": 0,
                "moves": NSNull(),
            ]
        )
        XCTAssertEqual(game.conditionalMovePlan, installedPlan)

        socket.deliver(
            name: "game/999/conditional_moves",
            data: [
                "game_id": 122,
                "player_id": playerID,
                "move_number": 0,
                "moves": NSNull(),
            ]
        )
        XCTAssertEqual(game.conditionalMovePlan, installedPlan)

        socket.deliver(
            name: "game/122/conditional_moves",
            data: [
                "game_id": 122,
                "player_id": playerID,
                "move_number": 0,
                "moves": [
                    NSNull(),
                    ["zz": ["AA", [String: Any]()] as [Any]],
                ] as [Any],
            ]
        )
        XCTAssertEqual(game.conditionalMovePlan, installedPlan)

        socket.deliver(
            name: "game/122/conditional_moves",
            data: [
                "game_id": 122,
                "player_id": playerID,
                "move_number": 0,
                "moves": [
                    NSNull(),
                    ["aa": ["bb"] as [Any]],
                ] as [Any],
            ]
        )
        XCTAssertEqual(game.conditionalMovePlan, installedPlan)
    }

    func testAcceptedUndoClearsConditionalMoves() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 123))
        game.ogs = service
        service.user = game.blackPlayer
        service.connect(to: game, owner: .explicit(UUID()))
        try game.makeMove(move: .placeStone(4, 4))
        let playerID = try XCTUnwrap(game.blackId)

        socket.deliver(
            name: "game/123/conditional_moves",
            data: [
                "game_id": 123,
                "player_id": playerID,
                "move_number": 1,
                "moves": oneBranchConditionalMovesRoot(),
            ]
        )
        XCTAssertNotNil(game.conditionalMovePlan)

        socket.deliver(
            name: "game/123/undo_requested",
            data: ["move_number": 1, "undo_move_count": 1]
        )
        socket.deliver(
            name: "game/123/undo_accepted",
            data: ["move_number": 1, "undo_move_count": 1]
        )

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertNil(game.conditionalMovePlan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)
    }

    func testUndoRequestEventsSupportObjectStringAndCancellation() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 142))
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))

        socket.deliver(name: "game/142/undo_requested", data: "7")
        XCTAssertEqual(game.undoRequest, OGSUndoRequest(moveNumber: 7))

        socket.deliver(
            name: "game/142/undo_requested",
            data: [
                "move_number": "8",
                "requested_by": 123,
                "undo_move_count": 0,
            ]
        )
        XCTAssertEqual(
            game.undoRequest,
            OGSUndoRequest(moveNumber: 8, requestedBy: 123, moveCount: 1)
        )

        socket.deliver(name: "game/142/undo_requested", data: true)
        XCTAssertEqual(
            game.undoRequest,
            OGSUndoRequest(moveNumber: 8, requestedBy: 123, moveCount: 1)
        )

        socket.deliver(
            name: "game/142/undo_requested",
            data: ["move_number": "not-a-move"]
        )
        XCTAssertEqual(
            game.undoRequest,
            OGSUndoRequest(moveNumber: 8, requestedBy: 123, moveCount: 1)
        )

        socket.deliver(name: "game/142/undo_canceled")
        XCTAssertNil(game.undoRequest)
    }

    func testUndoAcceptedUsesPositiveObjectMoveCount() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 143))
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        try game.makeMove(move: .placeStone(0, 0))
        try game.makeMove(move: .placeStone(1, 0))
        let requesterID = try XCTUnwrap(game.blackId)

        socket.deliver(
            name: "game/143/undo_requested",
            data: [
                "move_number": 2,
                "requested_by": requesterID,
                "undo_move_count": 1,
            ]
        )
        socket.deliver(
            name: "game/143/undo_accepted",
            data: ["move_number": 2, "undo_move_count": 2]
        )

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertNil(game.currentPosition.lastMove)
        XCTAssertNil(game.undoRequest)
    }

    func testLegacyUndoAcceptedFallsBackToRequestedMoveCount() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 150))
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        try game.makeMove(move: .placeStone(0, 0))
        try game.makeMove(move: .placeStone(1, 0))

        socket.deliver(
            name: "game/150/undo_requested",
            data: ["move_number": 2, "undo_move_count": 2]
        )
        socket.deliver(name: "game/150/undo_accepted", data: 2)

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertNil(game.undoRequest)
    }

    func testUndoAcceptedWithoutPendingRequestResynchronizesOnlyThatGame() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        let game = Game(ogsGame: try makeEmptyGameData(id: 144))
        let otherGame = Game(ogsGame: try makeEmptyGameData(id: 244))
        game.ogs = service
        otherGame.ogs = service
        let ownerID = UUID()
        service.connect(to: game, withChat: true, owner: .explicit(ownerID))
        service.connect(to: otherGame, owner: .explicit(UUID()))
        try game.makeMove(move: .placeStone(0, 0))
        try game.makeMove(move: .placeStone(1, 0))
        let staleBranchRoot = try XCTUnwrap(game.positionByLastMoveNumber[1])
        let staleFinalPosition = game.currentPosition
        socket.emissions.removeAll()
        let reconnectCount = socket.closeThenReconnectCount

        socket.deliver(
            name: "game/144/undo_accepted",
            data: ["move_number": 2, "undo_move_count": 2]
        )

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
        XCTAssertEqual(game.currentPosition.lastMove, .placeStone(1, 0))
        XCTAssertNil(game.undoRequest)
        XCTAssertEqual(
            socket.emissions.map(\.command),
            ["game/disconnect", "chat/part", "game/connect", "chat/join"]
        )
        XCTAssertEqual(socket.closeThenReconnectCount, reconnectCount)
        XCTAssertEqual(
            (socket.emissions[0].data as? [String: Any])?["game_id"] as? Int,
            144
        )
        XCTAssertEqual(
            (socket.emissions[2].data as? [String: Any])?["game_id"] as? Int,
            144
        )
        XCTAssertEqual(
            (socket.emissions[2].data as? [String: Any])?["chat"] as? Bool,
            true
        )

        socket.emissions.removeAll()
        socket.deliver(
            name: "game/144/undo_accepted",
            data: ["move_number": 2, "undo_move_count": 2]
        )
        XCTAssertTrue(socket.emissions.isEmpty)

        socket.deliver(
            name: "game/144/gamedata",
            data: try makeEmptyGameDataPayload(id: 144)
        )

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertNil(game.positionByLastMoveNumber[1])
        XCTAssertNil(game.positionByLastMoveNumber[2])
        XCTAssertNil(game.moveTree.positionsByLastMoveNumber[1]?[0])
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[1]?[1] === staleBranchRoot)
        XCTAssertTrue(
            game.moveTree.variation(to: staleFinalPosition)?.basePosition === game.initialPosition
        )

        socket.deliver(name: "game/244/phase", data: "stone removal")
        XCTAssertEqual(otherGame.gamePhase, .stoneRemoval)

        socket.emissions.removeAll()
        service.releaseConnection(gameID: 144, owner: .explicit(ownerID))
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])
    }

    func testUndoResynchronizationTimeoutFallsBackToSocketReconnect() throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            installsObservers: false,
            gameResynchronizationTimeout: 0
        )
        let game = Game(ogsGame: try makeEmptyGameData(id: 245))
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        try game.makeMove(move: .placeStone(0, 0))
        socket.emissions.removeAll()
        let fallback = expectation(description: "Undo recovery falls back to socket reconnect")
        socket.onCloseThenReconnect = { fallback.fulfill() }

        socket.deliver(
            name: "game/245/undo_accepted",
            data: ["move_number": 1, "undo_move_count": 1]
        )

        wait(for: [fallback], timeout: 1)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 1)
        XCTAssertEqual(
            socket.emissions.map(\.command),
            ["game/disconnect", "game/connect"]
        )
        XCTAssertEqual(socket.closeThenReconnectCount, 1)
    }

    func testUndoCommandsUseCurrentMoveNumber() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 145))
        try game.makeMove(move: .placeStone(0, 0))

        service.requestUndo(game: game)
        service.acceptUndo(game: game)
        service.cancelUndo(game: game)

        XCTAssertEqual(
            socket.emissions.map(\.command),
            ["game/undo/request", "game/undo/accept", "game/undo/cancel"]
        )
        for emission in socket.emissions {
            let payload = try XCTUnwrap(emission.data as? [String: Any])
            XCTAssertEqual(payload["game_id"] as? Int, 145)
            XCTAssertEqual(payload["move_number"] as? Int, 1)
        }
    }

    func testInitialGameDataDecodesLegacyAndObjectUndoRequests() throws {
        XCTAssertEqual(
            try makeEmptyGameData(id: 146, undoRequested: 4).undoRequested,
            OGSUndoRequest(moveNumber: 4)
        )
        XCTAssertEqual(
            try makeEmptyGameData(id: 147, undoRequested: "5").undoRequested,
            OGSUndoRequest(moveNumber: 5)
        )
        XCTAssertEqual(
            try makeEmptyGameData(
                id: 148,
                undoRequested: [
                    "move_number": "6",
                    "requested_by": 321,
                    "undo_move_count": 2,
                ]
            ).undoRequested,
            OGSUndoRequest(moveNumber: 6, requestedBy: 321, moveCount: 2)
        )
        XCTAssertEqual(
            try makeEmptyGameData(
                id: 149,
                undoRequested: ["move_number": 7, "undo_move_count": -3]
            ).undoRequested,
            OGSUndoRequest(moveNumber: 7, moveCount: 1)
        )
    }

    func testReleasedFinishedGameDoesNotConnectWhenSocketOpens() throws {
        let socket = FakeWebsocket()
        socket.dropSocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 43, phase: "finished"))
        game.ogs = service
        let ownerID = UUID()

        service.connect(to: game, withChat: true, owner: .explicit(ownerID))
        service.releaseConnection(gameID: 43, owner: .explicit(ownerID))
        socket.openSocket(authenticate: true)

        XCTAssertFalse(socket.emissions.contains { $0.command == "game/connect" })
        XCTAssertFalse(socket.emissions.contains { $0.command == "chat/join" })
    }

    func testReleasedPlayerGameDoesNotConnectAfterAuthentication() throws {
        let socket = FakeWebsocket()
        socket.authenticated = false
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 44))
        game.ogs = service
        service.user = game.blackPlayer
        let ownerID = UUID()

        service.connect(to: game, withChat: true, owner: .explicit(ownerID))
        service.releaseConnection(gameID: 44, owner: .explicit(ownerID))
        socket.markAuthenticated()

        XCTAssertFalse(socket.emissions.contains { $0.command == "game/connect" })
        XCTAssertFalse(socket.emissions.contains { $0.command == "chat/join" })
    }

    func testReleasedFinishedGameDoesNotReconnectAfterSocketDrop() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 45, phase: "finished"))
        game.ogs = service
        let ownerID = UUID()

        service.connect(to: game, withChat: true, owner: .explicit(ownerID))
        socket.emissions.removeAll()
        socket.dropSocket()
        service.releaseConnection(gameID: 45, owner: .explicit(ownerID))
        socket.openSocket(authenticate: true)

        XCTAssertFalse(socket.emissions.contains { $0.command == "game/connect" })
        XCTAssertFalse(socket.emissions.contains { $0.command == "chat/join" })
    }

    func testStaleSameIDGameCannotReleaseCanonicalConnection() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let canonicalGame = Game(ogsGame: try makeEmptyGameData(id: 48))
        let staleGame = Game(ogsGame: try makeEmptyGameData(id: 48))
        canonicalGame.ogs = service
        staleGame.ogs = service
        let canonicalOwnerID = UUID()
        let staleOwnerID = UUID()

        service.connect(
            to: canonicalGame,
            withChat: true,
            owner: .explicit(canonicalOwnerID)
        )
        service.connect(
            to: staleGame,
            withChat: true,
            owner: .explicit(staleOwnerID)
        )
        socket.emissions.removeAll()
        service.disconnect(from: staleGame, owner: .explicit(staleOwnerID))

        XCTAssertTrue(socket.emissions.isEmpty)
        socket.dropSocket()
        socket.openSocket(authenticate: true)
        XCTAssertEqual(socket.emissions.filter { $0.command == "game/connect" }.count, 1)
        XCTAssertEqual(socket.emissions.filter { $0.command == "chat/join" }.count, 1)
    }

    func testActiveGameRemainsDesiredWhenDetailReleasesIt() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        socket.deliver(name: "active_game", data: makeShortGameData(id: 46, phase: "play"))
        let game = try XCTUnwrap(service.activeGames[46])
        let detailOwnerID = UUID()
        service.connect(to: game, withChat: true, owner: .detail(detailOwnerID))

        socket.emissions.removeAll()
        socket.dropSocket()
        service.releaseConnection(gameID: 46, owner: .detail(detailOwnerID))
        socket.openSocket(authenticate: true)

        XCTAssertEqual(socket.emissions.filter { $0.command == "game/connect" }.count, 1)
    }

    func testFinishedActiveGameReopensWithHistoryModelAsCanonicalConnection() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var activeEvent = makeShortGameData(id: 49, phase: "play")
        socket.deliver(name: "active_game", data: activeEvent)
        let formerActiveGame = try XCTUnwrap(service.activeGames[49])

        socket.emissions.removeAll()
        activeEvent["phase"] = "finished"
        socket.deliver(name: "active_game", data: activeEvent)

        XCTAssertNil(service.activeGames[49])
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect"])

        let historyGame = Game(ogsGame: try makeEmptyGameData(id: 49, phase: "finished"))
        historyGame.ogs = service
        let detailOwnerID = UUID()
        let connectedGame = service.connect(
            to: historyGame,
            withChat: true,
            owner: .detail(detailOwnerID)
        )

        XCTAssertTrue(connectedGame === historyGame)
        socket.deliver(name: "game/49/phase", data: "stone removal")
        XCTAssertEqual(historyGame.gamePhase, .stoneRemoval)
        XCTAssertNotEqual(formerActiveGame.gamePhase, .stoneRemoval)

        socket.emissions.removeAll()
        service.releaseConnection(gameID: 49, owner: .detail(detailOwnerID))
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])

        socket.emissions.removeAll()
        socket.dropSocket()
        socket.openSocket(authenticate: true)
        XCTAssertFalse(socket.emissions.contains { $0.command == "game/connect" })
    }

    func testFinishedActiveGameKeepsVisibleDetailOwnerUntilDetailCloses() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var activeEvent = makeShortGameData(id: 50, phase: "play")
        socket.deliver(name: "active_game", data: activeEvent)
        let game = try XCTUnwrap(service.activeGames[50])
        let detailOwnerID = UUID()
        service.connect(to: game, withChat: true, owner: .detail(detailOwnerID))

        socket.emissions.removeAll()
        activeEvent["phase"] = "finished"
        socket.deliver(name: "active_game", data: activeEvent)

        XCTAssertNil(service.activeGames[50])
        XCTAssertTrue(socket.emissions.isEmpty)
        socket.deliver(name: "game/50/phase", data: "stone removal")
        XCTAssertEqual(game.gamePhase, .stoneRemoval)

        service.releaseConnection(gameID: 50, owner: .detail(detailOwnerID))
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])
    }

    func testWelcomeAndPublicGamesShareOneFeedAndOneCountAcrossWindows() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        service.showPublicGames(.welcome, for: a)
        service.showPublicGames(.welcome, for: a)
        service.showPublicGames(.welcome, for: b)
        service.showPublicGames(.list, for: c)
        service.showPublicGames(.list, for: d)
        service.showPublicGames(nil, for: a)
        service.showPublicGames(nil, for: c)
        let queries = { socket.emissions.filter { $0.command == "gamelist/query" }.compactMap {
            ($0.data as? [String: Any])?["limit"] as? Int
        } }
        XCTAssertEqual(queries(), [10, 30])
        XCTAssertEqual(socket.emissions.filter { $0.command == "gamelist/count/subscribe" }.count, 1)
        XCTAssertFalse(socket.emissions.contains { $0.command == "gamelist/count/unsubscribe" })
        service.showPublicGames(nil, for: d)
        XCTAssertEqual(queries(), [10, 30, 10])
        service.showPublicGames(nil, for: b)
        service.showPublicGames(nil, for: b)
        XCTAssertEqual(socket.emissions.filter { $0.command == "gamelist/count/unsubscribe" }.count, 1)
    }

    func testPublicFeedReconcilesOnlyTheSurvivingViewersOnReconnect() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let a = UUID(), b = UUID()
        socket.dropSocket()
        service.showPublicGames(.welcome, for: a)
        service.showPublicGames(nil, for: a)
        socket.openSocket()
        XCTAssertFalse(socket.emissions.contains { $0.command.hasPrefix("gamelist/") })
        service.showPublicGames(.welcome, for: b)
        socket.emissions.removeAll()
        socket.dropSocket()
        socket.openSocket()
        XCTAssertEqual(socket.emissions.filter { $0.command == "gamelist/count/subscribe" }.count, 1)
        XCTAssertEqual(socket.emissions.filter { $0.command == "gamelist/query" }.count, 1)
        service.showPublicGames(nil, for: b)
    }

    func testPublicRefreshKeepsBoardsOnFailureAndDistinguishesAnEmptyResponse() throws {
        let socket = FakeWebsocket()
        socket.holdGameList = true
        let service = makeService(socket: socket, cachedUsers: try makePublicGameUsers())
        let owner = UUID(), other = UUID()
        service.showPublicGames(.list, for: owner)
        service.showPublicGames(.list, for: other)
        service.refreshPublicGameList()
        XCTAssertEqual(socket.gameListReplies.count, 1)
        XCTAssertEqual(service.publicGameLoad, .loading)
        let sample = makeShortGameData(id: 62, phase: "play")
        try XCTUnwrap(socket.gameListReplies.last)(["results": [sample, sample]], nil)
        XCTAssertEqual(service.sortedPublicGames.compactMap(\.ogsID), [62])
        XCTAssertEqual(service.publicGameLoad, .loaded)
        service.refreshPublicGameList()
        let failed = try XCTUnwrap(socket.gameListReplies.last)
        failed(nil, ["code": "timeout"])
        XCTAssertEqual(service.publicGameLoad, .failed)
        XCTAssertEqual(service.sortedPublicGames.compactMap(\.ogsID), [62])
        service.showPublicGames(nil, for: owner)
        service.refreshPublicGameList()
        service.refreshPublicGameList()
        XCTAssertEqual(socket.gameListReplies.count, 3)
        failed(["results": []], nil)
        XCTAssertEqual(service.publicGameLoad, .loading)
        try XCTUnwrap(socket.gameListReplies.last)(["results": [["id": -1]]], nil)
        XCTAssertEqual(service.publicGameLoad, .failed)
        XCTAssertTrue(service.publicGames[62] != nil)
        service.refreshPublicGameList()
        try XCTUnwrap(socket.gameListReplies.last)(["results": []], nil)
        XCTAssertEqual(service.publicGameLoad, .loaded)
        XCTAssertTrue(service.sortedPublicGames.isEmpty)
        service.showPublicGames(nil, for: other)
        service.refreshPublicGameList()
        XCTAssertEqual(service.publicGameLoad, .idle)
        XCTAssertEqual(socket.gameListReplies.count, 4)
    }

    func testLatePublicQueriesCannotReplaceTheListOrReconnectClosedWindows() throws {
        let socket = FakeWebsocket()
        socket.holdGameList = true
        let service = makeService(socket: socket, cachedUsers: try makePublicGameUsers())
        let a = UUID(), b = UUID()
        service.showPublicGames(.welcome, for: a)
        service.showPublicGames(.list, for: b)
        XCTAssertEqual(socket.gameListReplies.count, 2)
        let answer = try XCTUnwrap(socket.gameListReplies.last)
        answer(["results": [makeShortGameData(id: 62, phase: "play")]], nil)
        let delayed = try XCTUnwrap(socket.gameListReplies.first)
        delayed(["results": [makeShortGameData(id: 61, phase: "play")]], nil)
        XCTAssertEqual(service.sortedPublicGames.compactMap(\.ogsID), [62])
        let owner = UUID()
        let game = try XCTUnwrap(service.publicGames[62])
        service.connect(to: game, withChat: true, owner: .detail(owner))
        service.showPublicGames(nil, for: b)
        let final = try XCTUnwrap(socket.gameListReplies.last)
        socket.emissions.removeAll()
        service.showPublicGames(nil, for: a)
        final(["results": [makeShortGameData(id: 63, phase: "play")]], nil)
        XCTAssertFalse(socket.emissions.contains { $0.command == "game/disconnect" || $0.command == "game/connect" })
        XCTAssertNil(service.publicGames[63])
        service.releaseConnection(gameID: 62, owner: .detail(owner))
        XCTAssertEqual(socket.emissions.filter { $0.command == "game/disconnect" }.count, 1)
    }

    func testPublicGameRefreshReleasesOnlyPublicListOwners() throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            cachedUsers: try makePublicGameUsers()
        )
        let historyGame = Game(ogsGame: try makeEmptyGameData(id: 51, phase: "finished"))
        historyGame.ogs = service
        let detailOwnerID = UUID()
        service.connect(to: historyGame, withChat: true, owner: .detail(detailOwnerID))

        socket.emissions.removeAll()
        socket.gamelistResults = [makeShortGameData(id: 52, phase: "play")]
        service.fetchPublicGames()

        XCTAssertFalse(socket.emissions.contains { emission in
            emission.command == "game/disconnect"
                && (emission.data as? [String: Any])?["game_id"] as? Int == 51
        })
        socket.deliver(name: "game/51/phase", data: "stone removal")
        XCTAssertEqual(historyGame.gamePhase, .stoneRemoval)

        socket.emissions.removeAll()
        socket.gamelistResults = []
        service.fetchPublicGames()

        XCTAssertTrue(socket.emissions.contains { emission in
            emission.command == "game/disconnect"
                && (emission.data as? [String: Any])?["game_id"] as? Int == 52
        })
        XCTAssertFalse(socket.emissions.contains { emission in
            emission.command == "game/disconnect"
                && (emission.data as? [String: Any])?["game_id"] as? Int == 51
        })
    }

    func testRapidPublicGameHydratesItsAuthoritativeBoard() throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            cachedUsers: try makePublicGameUsers()
        )
        socket.gamelistResults = [makeShortGameData(id: 260, phase: "play")]

        service.fetchPublicGames()

        let game = try XCTUnwrap(service.publicGames[260])
        XCTAssertNil(game.gameData)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)

        var gameData = try makeEmptyGameDataPayload(id: 260)
        var timeControl = try XCTUnwrap(gameData["time_control"] as? [String: Any])
        timeControl["speed"] = "rapid"
        gameData["time_control"] = timeControl
        gameData["moves"] = [
            [0, 0, 0],
            [1, 0, 0],
            [0, 1, 0],
        ]

        socket.deliver(name: "game/260/gamedata", data: gameData)

        XCTAssertEqual(game.gameData?.timeControl.speed, .rapid)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 3)
        XCTAssertEqual(game.currentPosition[0, 0], .hasStone(.black))
        XCTAssertEqual(game.currentPosition[0, 1], .hasStone(.white))
        XCTAssertEqual(game.currentPosition[1, 0], .hasStone(.black))
    }

    func testUnknownTimeControlPreservesAuthoritativeBoardWithoutInventingClockValues() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 269))
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        var payload = try makeEmptyGameDataPayload(id: 269)
        payload["time_control"] = [
            "system": "future-clock", "time_control": "byoyomi", "speed": "live",
        ]
        payload["moves"] = [[0, 0, 0], [1, 0, 0]]
        let clock = try XCTUnwrap(payload["clock"] as? [String: Any])

        socket.deliver(name: "game/269/gamedata", data: payload)

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
        XCTAssertEqual(game.currentPosition[0, 0], .hasStone(.black))
        XCTAssertEqual(game.currentPosition[0, 1], .hasStone(.white))
        XCTAssertEqual(game.gameData?.timeControl.system, .Unknown("future-clock"))
        XCTAssertEqual(game.gameData?.timeControl.codingData.system, "future-clock")
        XCTAssertEqual(game.gameData?.timeControl.timeControl, "future-clock")

        socket.deliver(name: "game/269/clock", data: clock)

        XCTAssertNotNil(game.clock)
        XCTAssertNil(game.clock?.blackTime.timeLeft)
        XCTAssertNil(game.clock?.whiteTime.timeLeft)
        XCTAssertNil(game.clock?.timeUntilExpiration)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
    }

    /// OGS sends a disconnection deadline only as `auto_resign`; clock events
    /// keep it until `clear_auto_resign` or a `player_update` that drops the
    /// player. Once the subscription ends (a dropped socket), the next
    /// gamedata starts from the server's state.
    func testAutoResignDeadlineSurvivesClockEventsUntilClearedOrResubscribed() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 270))
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        let payload = try makeEmptyGameDataPayload(id: 270)
        socket.deliver(name: "game/270/gamedata", data: payload)
        let whiteID = try XCTUnwrap(game.whitePlayer?.id)
        let deadline = Date().timeIntervalSince1970 * 1_000 + 120_000
        let autoResign: [String: Any] = ["game_id": 270, "player_id": whiteID, "expiration": deadline]
        socket.deliver(name: "game/270/auto_resign", data: autoResign)
        XCTAssertEqual(game.clock?.autoResignTime[.white], deadline)

        let clock = try XCTUnwrap(payload["clock"] as? [String: Any])
        socket.deliver(name: "game/270/clock", data: clock)
        XCTAssertEqual(game.clock?.autoResignTime[.white], deadline, "A clock event keeps the deadline")
        XCTAssertNotNil(game.clock?.whiteTimeUntilAutoResign)
        socket.deliver(name: "game/270/gamedata", data: payload)
        XCTAssertEqual(game.clock?.autoResignTime[.white], deadline, "So does gamedata on the same subscription")

        // Deadlines are kept by color, so a Rengo player dropped while
        // disconnected must not pass their countdown to the teammate.
        let blackID = try XCTUnwrap(game.blackPlayer?.id)
        let blackDeadline = deadline + 30_000
        socket.deliver(name: "game/270/auto_resign",
                       data: ["game_id": 270, "player_id": blackID, "expiration": blackDeadline] as [String: Any])
        socket.deliver(name: "game/270/player_update", data: [
            "players": ["black": blackID, "white": whiteID],
            "dropped_players": ["white": [whiteID]],
        ] as [String: Any])
        XCTAssertNil(game.clock?.autoResignTime[.white], "A dropped player's deadline goes with them")
        XCTAssertNil(game.clock?.whiteTimeUntilAutoResign)
        XCTAssertEqual(game.clock?.autoResignTime[.black], blackDeadline, "The other team's deadline stays")
        socket.deliver(name: "game/270/clear_auto_resign", data: ["game_id": 270, "player_id": blackID])
        socket.deliver(name: "game/270/auto_resign", data: autoResign)

        socket.deliver(name: "game/270/clear_auto_resign", data: ["game_id": 270, "player_id": whiteID])
        XCTAssertNil(game.clock?.autoResignTime[.white])

        socket.deliver(name: "game/270/auto_resign", data: autoResign)
        socket.dropSocket()
        XCTAssertEqual(game.clock?.autoResignTime[.white], deadline,
                       "Offline, the deadline stays for the disconnected snapshot")
        socket.openSocket(authenticate: true)
        socket.deliver(name: "game/270/gamedata", data: payload)
        XCTAssertNil(game.clock?.autoResignTime[.white],
                     "A missed clear_auto_resign cannot leave a stale deadline")
    }

    func testMalformedTimeControlCannotHydrateGameAndLaterValidDataRecovers() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, cachedUsers: try makePublicGameUsers())
        socket.gamelistResults = [makeShortGameData(id: 267, phase: "play")]
        service.fetchPublicGames()
        let game = try XCTUnwrap(service.publicGames[267])
        var payload = try makeEmptyGameDataPayload(id: 267)
        payload["time_control"] = [
            "time_control": "byoyomi", "main_time": 0, "periods": 5,
        ]
        let clock = try XCTUnwrap(payload["clock"] as? [String: Any])

        socket.deliver(name: "game/267/gamedata", data: payload)
        socket.deliver(name: "game/267/clock", data: clock)

        XCTAssertNil(game.gameData)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)

        payload["time_control"] = [
            "time_control": "byoyomi", "main_time": 0, "periods": 5, "period_time": 30,
        ]
        socket.deliver(name: "game/267/gamedata", data: payload)
        socket.deliver(name: "game/267/clock", data: clock)

        XCTAssertEqual(game.gameData?.timeControl.system, .ByoYomi(mainTime: 0, periods: 5, periodTime: 30))
    }

    func testMalformedTimeControlSnapshotRetainsGameAndAcceptsSubsequentClocks() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 268))
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        let originalTimeControl = try XCTUnwrap(game.gameData?.timeControl)
        var replacement = try makeEmptyGameDataPayload(id: 268)
        replacement["moves"] = [[0, 0, 0]]
        var clock = try XCTUnwrap(replacement["clock"] as? [String: Any])
        clock["black_time"] = ["thinking_time": 120]
        clock["white_time"] = ["thinking_time": 60]
        clock["last_move"] = Date().timeIntervalSince1970 * 1000 - 5_000

        for field in ["main_time", "periods", "period_time"] {
            for value in [nil, NSNull()] as [Any?] {
                var control: [String: Any] = [
                    "time_control": "byoyomi", "main_time": 0, "periods": 5, "period_time": 30,
                ]
                control[field] = value
                replacement["time_control"] = control

                socket.deliver(name: "game/268/gamedata", data: replacement)
                socket.deliver(name: "game/268/clock", data: clock)

                XCTAssertEqual(game.gameData?.timeControl, originalTimeControl)
                XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
                XCTAssertEqual(game.clock?.blackTime.thinkingTime, 120)
                XCTAssertEqual(game.clock?.blackTime.thinkingTimeLeft, 10)
            }
        }
    }

    func testMoveEventsRequireHydrationAndSequentialMoveNumbers() throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            cachedUsers: try makePublicGameUsers()
        )
        socket.gamelistResults = [makeShortGameData(id: 261, phase: "play")]
        service.fetchPublicGames()
        let game = try XCTUnwrap(service.publicGames[261])
        socket.emissions.removeAll()

        socket.deliver(
            name: "game/261/move",
            data: ["move_number": 1, "move": [0, 0, 0]]
        )

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertTrue(socket.emissions.isEmpty)

        socket.deliver(
            name: "game/261/move",
            data: ["move_number": 1, "move": [0, 0, 0]]
        )
        XCTAssertTrue(socket.emissions.isEmpty)

        var replacement = try makeEmptyGameDataPayload(id: 261)
        replacement["moves"] = [[0, 0, 0]]
        socket.deliver(name: "game/261/gamedata", data: replacement)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 1)

        socket.deliver(
            name: "game/261/move",
            data: ["move_number": 2, "move": [1, 0, 0]]
        )
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
        XCTAssertEqual(game.currentPosition[0, 1], .hasStone(.white))

        socket.emissions.removeAll()
        socket.deliver(
            name: "game/261/move",
            data: ["move_number": 2, "move": [2, 0, 0]]
        )
        socket.deliver(
            name: "game/261/move",
            data: ["move_number": 4, "move": [3, 0, 0]]
        )
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])

        replacement["moves"] = [[0, 0, 0], [1, 0, 0]]
        socket.deliver(name: "game/261/gamedata", data: replacement)
        socket.emissions.removeAll()
        socket.deliver(name: "game/261/move", data: ["move": [2, 0, 0]])
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])

        socket.deliver(name: "game/261/gamedata", data: replacement)
    }

    func testUndecodableInitialGameDataDoesNotStartReconnectRecovery() throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            cachedUsers: try makePublicGameUsers(),
            gameResynchronizationTimeout: 0
        )
        socket.gamelistResults = [makeShortGameData(id: 262, phase: "play")]
        service.fetchPublicGames()
        let game = try XCTUnwrap(service.publicGames[262])
        socket.emissions.removeAll()
        let reconnect = expectation(description: "Undecodable initial data must not reconnect")
        reconnect.isInverted = true
        socket.onCloseThenReconnect = { reconnect.fulfill() }

        socket.deliver(name: "game/262/gamedata", data: ["game_id": 262])
        socket.deliver(
            name: "game/262/move",
            data: ["move_number": 1, "move": [0, 0, 0]]
        )
        socket.deliver(
            name: "game/262/move",
            data: ["move_number": 2, "move": [1, 0, 0]]
        )

        wait(for: [reconnect], timeout: 0.05)
        XCTAssertNil(game.gameData)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertTrue(socket.emissions.isEmpty)
        XCTAssertEqual(socket.closeThenReconnectCount, 0)
    }

    func testConcurrentResynchronizationsEscalateSharedSocketOnlyOnceUntilRecovery() throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            gameResynchronizationTimeout: 0.01
        )
        let firstGame = Game(ogsGame: try makeEmptyGameData(id: 263))
        let secondGame = Game(ogsGame: try makeEmptyGameData(id: 264))
        firstGame.ogs = service
        secondGame.ogs = service
        service.connect(to: firstGame, owner: .explicit(UUID()))
        service.connect(to: secondGame, owner: .explicit(UUID()))
        socket.emissions.removeAll()
        let firstFallback = expectation(description: "One shared reconnect fallback")
        socket.onCloseThenReconnect = { firstFallback.fulfill() }

        for gameID in [263, 264] {
            socket.deliver(
                name: "game/\(gameID)/move",
                data: ["move_number": 2, "move": [0, 0, 0]]
            )
        }

        wait(for: [firstFallback], timeout: 1)
        XCTAssertEqual(socket.closeThenReconnectCount, 1)
        XCTAssertEqual(
            socket.emissions.map(\.command),
            ["game/disconnect", "game/connect", "game/disconnect", "game/connect"]
        )

        socket.openSocket()
        socket.deliver(name: "game/263/gamedata", data: ["game_id": 263])
        socket.deliver(name: "game/264/gamedata", data: ["game_id": 264])
        socket.emissions.removeAll()
        let repeatedFallback = expectation(description: "Incompatible snapshots must not re-arm fallback")
        repeatedFallback.isInverted = true
        socket.onCloseThenReconnect = { repeatedFallback.fulfill() }

        for gameID in [263, 264] {
            socket.deliver(
                name: "game/\(gameID)/move",
                data: ["move_number": 2, "move": [1, 0, 0]]
            )
        }

        wait(for: [repeatedFallback], timeout: 0.05)
        XCTAssertEqual(socket.closeThenReconnectCount, 1)
        XCTAssertTrue(socket.emissions.isEmpty)

        socket.deliver(
            name: "game/263/gamedata",
            data: try makeEmptyGameDataPayload(id: 263)
        )
        let fallbackAfterRecovery = expectation(description: "Valid data resets recovery cap")
        socket.onCloseThenReconnect = { fallbackAfterRecovery.fulfill() }
        socket.deliver(
            name: "game/263/move",
            data: ["move_number": 2, "move": [2, 0, 0]]
        )

        wait(for: [fallbackAfterRecovery], timeout: 1)
        XCTAssertEqual(socket.closeThenReconnectCount, 2)
    }

    func testScoringRefreshStartsNewRecoveryEpisodeAfterFailedSocketFallback() throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            gameResynchronizationTimeout: 0
        )
        let game = Game(ogsGame: try makeEmptyGameData(id: 266))
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        socket.emissions.removeAll()
        let firstFallback = expectation(description: "Initial scoring refresh falls back once")
        socket.onCloseThenReconnect = { firstFallback.fulfill() }

        service.refreshScoringState(game: game)
        wait(for: [firstFallback], timeout: 1)
        XCTAssertEqual(socket.closeThenReconnectCount, 1)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])

        socket.openSocket()
        socket.deliver(name: "game/266/gamedata", data: ["game_id": 266])
        socket.emissions.removeAll()
        socket.deliver(
            name: "game/266/move",
            data: ["move_number": 2, "move": [0, 0, 0]]
        )
        XCTAssertTrue(socket.emissions.isEmpty, "Automatic recovery remains coalesced after fallback.")

        let retryFallback = expectation(description: "Explicit retry gets one new bounded fallback")
        socket.onCloseThenReconnect = { retryFallback.fulfill() }
        service.refreshScoringState(game: game)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])
        socket.deliver(
            name: "game/266/move",
            data: ["move_number": 2, "move": [1, 0, 0]]
        )
        XCTAssertEqual(socket.emissions.count, 2, "Automatic gaps do not duplicate the explicit refresh.")
        wait(for: [retryFallback], timeout: 1)
        XCTAssertEqual(socket.closeThenReconnectCount, 2)

        socket.openSocket()
        socket.deliver(name: "game/266/gamedata", data: ["game_id": 266])
        socket.emissions.removeAll()
        let repeatedFallback = expectation(description: "Retry does not enable an automatic reconnect loop")
        repeatedFallback.isInverted = true
        socket.onCloseThenReconnect = { repeatedFallback.fulfill() }
        socket.deliver(
            name: "game/266/move",
            data: ["move_number": 2, "move": [2, 0, 0]]
        )
        wait(for: [repeatedFallback], timeout: 0.05)
        XCTAssertEqual(socket.closeThenReconnectCount, 2)
        XCTAssertTrue(socket.emissions.isEmpty)
    }

    func testReplacementGameDataInvalidatesActiveGameOverviewCache() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        socket.deliver(
            name: "active_game",
            data: makeShortGameData(id: 265, phase: "play")
        )
        let game = try XCTUnwrap(service.activeGames[265])
        socket.deliver(
            name: "game/265/gamedata",
            data: try makeEmptyGameDataPayload(id: 265)
        )
        service.preferences[.latestOGSOverviewOutdated] = false
        socket.emissions.removeAll()

        socket.deliver(
            name: "game/265/move",
            data: ["move_number": 2, "move": [0, 0, 0]]
        )
        var replacement = try makeEmptyGameDataPayload(id: 265)
        replacement["moves"] = [[0, 0, 0], [1, 0, 0]]
        socket.deliver(name: "game/265/gamedata", data: replacement)

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
        XCTAssertEqual(game.currentPosition[0, 0], .hasStone(.black))
        XCTAssertEqual(game.currentPosition[0, 1], .hasStone(.white))
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "game/connect"])
        XCTAssertEqual(service.preferences[.latestOGSOverviewOutdated], true)
    }

    func testDetailOwnersAreIndependentAndChatDowngradesToPublicConnection() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 53, phase: "finished"))
        game.ogs = service
        let firstDetailOwnerID = UUID()
        let secondDetailOwnerID = UUID()

        service.connect(to: game, owner: .publicGames)
        service.connect(to: game, withChat: true, owner: .detail(firstDetailOwnerID))
        service.connect(to: game, withChat: true, owner: .detail(secondDetailOwnerID))
        socket.emissions.removeAll()

        service.releaseConnection(gameID: 53, owner: .detail(firstDetailOwnerID))
        XCTAssertTrue(socket.emissions.isEmpty)

        service.releaseConnection(gameID: 53, owner: .detail(secondDetailOwnerID))
        XCTAssertEqual(
            socket.emissions.map(\.command),
            ["game/disconnect", "chat/part", "game/connect"]
        )

        socket.emissions.removeAll()
        socket.dropSocket()
        socket.openSocket(authenticate: true)
        XCTAssertEqual(socket.emissions.filter { $0.command == "game/connect" }.count, 1)
        XCTAssertFalse(socket.emissions.contains { $0.command == "chat/join" })

        socket.emissions.removeAll()
        service.releaseConnection(gameID: 53, owner: .publicGames)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect"])
    }

    func testGameDetailCoordinatorReturnsCanonicalGameForRepeatedSameIDAcquisition() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let canonicalGame = Game(ogsGame: try makeEmptyGameData(id: 55))
        let staleGame = Game(ogsGame: try makeEmptyGameData(id: 55))
        canonicalGame.ogs = service
        staleGame.ogs = service

        service.connect(
            to: canonicalGame,
            withChat: true,
            owner: .explicit(UUID())
        )
        socket.emissions.removeAll()

        let coordinator = GameDetailConnectionCoordinator(ownerID: UUID())
        let firstAcquisition = coordinator.connect(to: staleGame, using: service)
        let secondAcquisition = coordinator.connect(to: staleGame, using: service)

        XCTAssertTrue(firstAcquisition === canonicalGame)
        XCTAssertTrue(secondAcquisition === canonicalGame)
        XCTAssertEqual(coordinator.connectedGameID, 55)
        XCTAssertTrue(socket.emissions.isEmpty)
    }

    func testGameDetailCoordinatorSwitchReleasesOldGameBeforeConnectingNewGame() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let firstGame = Game(ogsGame: try makeEmptyGameData(id: 56))
        let secondGame = Game(ogsGame: try makeEmptyGameData(id: 57))
        firstGame.ogs = service
        secondGame.ogs = service
        let coordinator = GameDetailConnectionCoordinator(ownerID: UUID())

        coordinator.connect(to: firstGame, using: service)
        socket.emissions.removeAll()
        coordinator.connect(to: secondGame, using: service)

        XCTAssertEqual(
            socket.emissions.map(\.command),
            ["game/disconnect", "chat/part", "game/connect", "chat/join"]
        )
        guard socket.emissions.count == 4 else {
            return
        }
        XCTAssertEqual(
            (socket.emissions[0].data as? [String: Any])?["game_id"] as? Int,
            56
        )
        XCTAssertEqual(
            (socket.emissions[1].data as? [String: Any])?["channel"] as? String,
            "game-56"
        )
        XCTAssertEqual(
            (socket.emissions[2].data as? [String: Any])?["game_id"] as? Int,
            57
        )
        XCTAssertEqual(
            (socket.emissions[2].data as? [String: Any])?["chat"] as? Bool,
            true
        )
        XCTAssertEqual(
            (socket.emissions[3].data as? [String: Any])?["channel"] as? String,
            "game-57"
        )
        XCTAssertEqual(coordinator.connectedGameID, 57)
    }

    func testGameDetailCoordinatorReleaseIsIdempotentAndPreventsReconnect() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 58))
        game.ogs = service
        let coordinator = GameDetailConnectionCoordinator(ownerID: UUID())

        coordinator.connect(to: game, using: service)
        socket.emissions.removeAll()

        coordinator.release()
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])
        XCTAssertNil(coordinator.connectedGameID)

        coordinator.release()
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])

        socket.emissions.removeAll()
        socket.dropSocket()
        socket.openSocket(authenticate: true)

        XCTAssertFalse(socket.emissions.contains { $0.command == "game/connect" })
        XCTAssertFalse(socket.emissions.contains { $0.command == "chat/join" })
    }

    func testGameDetailCoordinatorDestructionReleasesFinalOwnerAndPreventsReconnect() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 59, phase: "finished"))
        game.ogs = service
        var coordinator: GameDetailConnectionCoordinator? = GameDetailConnectionCoordinator()
        let isCoordinatorReleased = { [weak coordinator] in coordinator == nil }

        coordinator?.connect(to: game, using: service)
        socket.emissions.removeAll()

        // A covered game route can disappear without another onDisappear call.
        coordinator = nil

        XCTAssertTrue(isCoordinatorReleased())
        socket.deliver(name: "game/59/phase", data: "play")
        XCTAssertEqual(game.gamePhase, .finished)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])
        XCTAssertEqual(
            (socket.emissions.first?.data as? [String: Any])?["game_id"] as? Int,
            59
        )

        socket.emissions.removeAll()
        socket.dropSocket()
        socket.openSocket(authenticate: true)
        XCTAssertFalse(socket.emissions.contains { $0.command == "game/connect" })
        XCTAssertFalse(socket.emissions.contains { $0.command == "chat/join" })
    }

    func testGameDetailCoordinatorDestructionPreservesOtherDetailAndPublicOwners() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 60, phase: "finished"))
        game.ogs = service
        var first: GameDetailConnectionCoordinator? = GameDetailConnectionCoordinator()
        var second: GameDetailConnectionCoordinator? = GameDetailConnectionCoordinator()
        service.connect(to: game, owner: .publicGames)
        first?.connect(to: game, using: service)
        second?.connect(to: game, using: service)
        socket.emissions.removeAll()

        first = nil

        socket.deliver(name: "game/60/phase", data: "stone removal")
        XCTAssertEqual(game.gamePhase, .stoneRemoval)
        XCTAssertTrue(socket.emissions.isEmpty)
        XCTAssertEqual(second?.connectedGameID, 60)

        second = nil

        socket.deliver(name: "game/60/phase", data: "play")
        XCTAssertEqual(game.gamePhase, .play)
        XCTAssertEqual(
            socket.emissions.map(\.command),
            ["game/disconnect", "chat/part", "game/connect"]
        )
        XCTAssertEqual(
            (socket.emissions.last?.data as? [String: Any])?["chat"] as? Bool,
            false
        )

        socket.emissions.removeAll()
        socket.dropSocket()
        socket.openSocket(authenticate: true)
        XCTAssertEqual(socket.emissions.filter { $0.command == "game/connect" }.count, 1)
        XCTAssertFalse(socket.emissions.contains { $0.command == "chat/join" })

        socket.emissions.removeAll()
        service.releaseConnection(gameID: 60, owner: .publicGames)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect"])
    }

    func testCoveredGameSuspendsForInactiveStackAndResumesUntilRouteIsRemoved() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 61))
        let router = StackRouter()
        router.push(.homeGame)
        router.setActive(true)
        let coordinator = GameDetailConnectionCoordinator()
        var acquiredGames: [Game] = []
        coordinator.observeLifetime(in: router, route: .homeGame) { acquiredGames.append($0) }
        coordinator.connect(to: game, using: service)
        router.openProfile(OGSUser(username: "Opponent", id: 101))
        socket.emissions.removeAll()

        router.setActive(false)

        XCTAssertNil(coordinator.connectedGameID)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])
        XCTAssertEqual(router.path.count, 2, "Tab changes preserve the covered game and profile.")
        socket.emissions.removeAll()
        let acquisitionCount = acquiredGames.count

        router.setActive(true)

        XCTAssertEqual(coordinator.connectedGameID, 61)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/connect", "chat/join"])
        XCTAssertEqual(acquiredGames.count, acquisitionCount + 1)
        XCTAssertTrue(acquiredGames.last === game)

        router.setActive(false)
        router.remove(.homeGame)
        socket.emissions.removeAll()
        router.setActive(true)
        router.push(.homeGame)
        socket.dropSocket()
        socket.openSocket(authenticate: true)

        XCTAssertNil(coordinator.connectedGameID)
        XCTAssertFalse(socket.emissions.contains { $0.command == "game/connect" || $0.command == "chat/join" })
    }

    /// An open whose game has to be fetched puts a page that loads it at the
    /// route of the game on screen: that game lets go of its connection at
    /// once, though its views may be kept for a while, and takes it no more.
    func testAGameWhosePageLoadsAnotherLetsGoOfItsConnection() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 64))
        let router = StackRouter()
        router.push(.homeGame, showing: game)
        router.setActive(true)
        let coordinator = GameDetailConnectionCoordinator()
        coordinator.observeLifetime(in: router, route: .homeGame) { _ in }
        coordinator.connect(to: game, using: service)
        XCTAssertEqual(coordinator.connectedGameID, 64)
        socket.emissions.removeAll()

        router.put(.loading(gameID: 65), showsCarousel: false, at: .homeGame, .alone, by: .test)

        XCTAssertNil(coordinator.connectedGameID)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])
        socket.emissions.removeAll()
        let ticket = try XCTUnwrap(router.pages[.homeGame]?.ticket)
        XCTAssertTrue(router.fill(ticket, with: Game(ogsGame: try makeEmptyGameData(id: 65)), by: .test))
        router.setActive(false)
        router.setActive(true)
        XCTAssertTrue(socket.emissions.isEmpty, "Its views have no route any more, also once the other game came")
        XCTAssertNil(coordinator.connectedGameID)
    }

    /// Connecting a game can answer with the service's own copy of it, which
    /// takes the place of the page's copy: that is no news for the
    /// connection, which is asked for once.
    func testTheServicesCopyTakesThePagesPlaceWithoutConnectingAgain() throws {
        let service = makeService(socket: FakeWebsocket())
        let gameData = try makeEmptyGameData(id: 66)
        let connected = Game(ogsGame: gameData), opened = Game(ogsGame: gameData)
        service.connect(to: connected, owner: .publicGames)
        let router = StackRouter()
        router.push(.homeGame, showing: opened)
        router.setActive(true)
        let coordinator = GameDetailConnectionCoordinator()
        var answers: [Game] = []
        coordinator.observeLifetime(in: router, route: .homeGame) { game in
            answers.append(game)
            router.updateShownGame(game, at: .homeGame)
        }

        XCTAssertTrue(coordinator.connect(to: opened, using: service) === connected)

        XCTAssertTrue(router.pages[.homeGame]?.game === connected)
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(coordinator.connectedGameID, 66)
    }

    /// An account change lets go of every game, and the new account's socket
    /// asks for none by itself. A game that stays on screen asks again
    /// (`GameDetailView`, on a change of the account) while that socket is
    /// still on its way, and has its connection back once it is there. The
    /// test asks in the page's place: it checks the service and the page's
    /// connection, not that Game Detail asks.
    func testAGameOnScreenGetsItsConnectionBackAfterAnAccountChange() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        service.ogsUIConfig = try makeUIConfig(jwt: "old", userID: 1)
        socket.openSocket(authenticate: true)
        let game = Game(ogsGame: try makeEmptyGameData(id: 67))
        let router = StackRouter()
        router.push(.homeGame, showing: game)
        router.setActive(true)
        let coordinator = GameDetailConnectionCoordinator()
        coordinator.observeLifetime(in: router, route: .homeGame) { _ in }
        coordinator.connect(to: game, using: service)

        service.ogsUIConfig = try makeUIConfig(jwt: "new", userID: 2)
        socket.emissions.removeAll()
        socket.openSocket(authenticate: true)
        func asked() -> [String] {
            socket.emissions.map(\.command).filter { $0 == "game/connect" || $0 == "chat/join" }
        }
        XCTAssertEqual(asked(), [], "The service asks for no game by itself.")
        socket.dropSocket()

        XCTAssertTrue(coordinator.connect(to: game, using: service) === game, "The page keeps its copy of the game.")

        XCTAssertEqual(asked(), [])
        socket.openSocket(authenticate: true)
        XCTAssertEqual(asked(), ["game/connect", "chat/join"])
        router.setActive(false)
        XCTAssertNil(coordinator.connectedGameID)
    }

    /// A closed window's screens can outlive it, and a window that comes back
    /// uses the same stacks. The old ones never connect their games there again.
    func testAClosedWindowsScreenNeverConnectsItsGameAgain() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 64))
        let router = StackRouter(tab: .home)
        router.push(.homeGame, showing: game)
        router.hostAppeared(UUID(), inSelectedTab: true)
        let old = GameDetailConnectionCoordinator()
        old.observeLifetime(in: router, route: .homeGame) { _ in }
        old.connect(to: game, using: service)
        XCTAssertEqual(old.connectedGameID, 64)
        socket.emissions.removeAll()

        router.windowClosed()

        XCTAssertNil(old.connectedGameID)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])
        XCTAssertEqual(router.path, [.homeGame], "A window that comes back shows its game again.")
        socket.emissions.removeAll()

        router.hostAppeared(UUID(), inSelectedTab: true)

        XCTAssertNil(old.connectedGameID, "The closed window's screen shows its game to nobody.")
        XCTAssertTrue(socket.emissions.isEmpty)
        let new = GameDetailConnectionCoordinator()
        new.observeLifetime(in: router, route: .homeGame) { _ in }
        new.connect(to: game, using: service)
        XCTAssertEqual(new.connectedGameID, 64)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/connect", "chat/join"])
    }

    func testRootGameDefersAcquisitionUntilStackAppearsAndReleasesWithOwner() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 62))
        let router = StackRouter()
        var coordinator: GameDetailConnectionCoordinator? = GameDetailConnectionCoordinator()
        let isCoordinatorReleased = { [weak coordinator] in coordinator == nil }
        var acquisitions = 0
        coordinator?.observeLifetime(in: router, route: nil) { _ in acquisitions += 1 }
        coordinator?.connect(to: game, using: service)
        XCTAssertNil(coordinator?.connectedGameID)
        XCTAssertEqual(acquisitions, 0)
        socket.emissions.removeAll()

        router.setActive(true)

        XCTAssertEqual(coordinator?.connectedGameID, 62)
        XCTAssertEqual(acquisitions, 1, "Deferred acquisition must deliver the canonical game for detail loading.")
        router.openProfile(OGSUser(username: "Opponent", id: 101))
        XCTAssertEqual(coordinator?.connectedGameID, 62)
        socket.emissions.removeAll()
        router.setActive(false)
        XCTAssertEqual(socket.emissions.map(\.command), ["game/disconnect", "chat/part"])

        coordinator = nil

        XCTAssertTrue(isCoordinatorReleased(), "The router's subscription must not retain the game owner.")
        socket.emissions.removeAll()
        router.setActive(true)
        XCTAssertFalse(socket.emissions.contains { $0.command == "game/connect" })
    }

    func testMissingOwningRouteCannotAcquireOrReconnect() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 63))
        let router = StackRouter()
        router.setActive(true)
        let coordinator = GameDetailConnectionCoordinator()
        var acquisitions = 0
        coordinator.observeLifetime(in: router, route: .historyGame) { _ in acquisitions += 1 }
        socket.emissions.removeAll()

        coordinator.connect(to: game, using: service)
        router.push(.historyGame)
        router.setActive(false)
        router.setActive(true)

        XCTAssertNil(coordinator.connectedGameID)
        XCTAssertEqual(acquisitions, 0)
        XCTAssertTrue(socket.emissions.isEmpty)
    }

    func testPublicRefreshReusesDesiredCanonicalModelWhileSocketIsDown() throws {
        let socket = FakeWebsocket()
        socket.dropSocket()
        let canonicalGame = Game(ogsGame: try makeEmptyGameData(id: 54))
        let service = makeService(
            socket: socket,
            cachedUsers: Array(canonicalGame.playerByOGSId.values)
        )
        canonicalGame.ogs = service
        service.connect(to: canonicalGame, owner: .explicit(UUID()))

        socket.gamelistResults = [makeShortGameData(id: 54, phase: "play")]
        service.fetchPublicGames()

        XCTAssertEqual(service.sortedPublicGames.count, 1)
        XCTAssertTrue(service.sortedPublicGames[0] === canonicalGame)

        socket.openSocket(authenticate: true)
        socket.deliver(name: "game/54/phase", data: "stone removal")
        XCTAssertEqual(canonicalGame.gamePhase, .stoneRemoval)
    }

    func testAccountIdentityChangeInvalidatesFinishedGameAndChatIntent() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        service.ogsUIConfig = try makeUIConfig(jwt: "old-test-jwt", userID: 1)
        socket.openSocket(authenticate: true)

        let game = Game(ogsGame: try makeEmptyGameData(id: 47, phase: "finished"))
        game.ogs = service
        service.connect(to: game, withChat: true, owner: .explicit(UUID()))
        XCTAssertTrue(
            game.setConditionalMovePlan(
                try ConditionalMovePlan(
                    gameID: 47,
                    ownerID: 1,
                    rootMoveNumber: 0,
                    paths: [[.placeStone(0, 0), .placeStone(1, 1)]]
                )
            )
        )
        XCTAssertNotNil(game.conditionalMovePlan)
        socket.emissions.removeAll()
        let reconnectCountBeforeChange = socket.closeThenReconnectCount

        service.ogsUIConfig = try makeUIConfig(jwt: "new-test-jwt", userID: 2)

        XCTAssertNil(game.conditionalMovePlan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)
        XCTAssertEqual(socket.emissions.filter { $0.command == "game/disconnect" }.count, 1)
        XCTAssertEqual(socket.emissions.filter { $0.command == "chat/part" }.count, 1)
        XCTAssertEqual(socket.closeThenReconnectCount, reconnectCountBeforeChange + 1)

        socket.emissions.removeAll()
        socket.openSocket(authenticate: true)
        XCTAssertFalse(socket.emissions.contains { $0.command == "game/connect" })
        XCTAssertFalse(socket.emissions.contains { $0.command == "chat/join" })
    }

    func testSameUserJWTRotationPreservesFinishedGameAndChatIntent() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        service.ogsUIConfig = try makeUIConfig(jwt: "old-test-jwt", userID: 1)
        socket.openSocket(authenticate: true)

        let game = Game(ogsGame: try makeEmptyGameData(id: 48, phase: "finished"))
        game.ogs = service
        service.connect(to: game, withChat: true, owner: .explicit(UUID()))
        socket.emissions.removeAll()
        let reconnectCountBeforeRotation = socket.closeThenReconnectCount

        service.ogsUIConfig = try makeUIConfig(jwt: "new-test-jwt", userID: 1)

        XCTAssertFalse(socket.emissions.contains { $0.command == "game/disconnect" })
        XCTAssertFalse(socket.emissions.contains { $0.command == "chat/part" })
        XCTAssertEqual(socket.closeThenReconnectCount, reconnectCountBeforeRotation)
        XCTAssertEqual(service.ogsUIConfig?.userJwt, "new-test-jwt")

        socket.dropSocket()
        socket.emissions.removeAll()
        socket.openSocket(authenticate: true)
        XCTAssertEqual(socket.emissions.filter { $0.command == "game/connect" }.count, 1)
        XCTAssertEqual(socket.emissions.filter { $0.command == "chat/join" }.count, 1)
    }

    /// Some lines are for one account alone. The service may no longer know a
    /// game that is still open, as in a tab that was left. And with a second
    /// window, the next account can be stored while this one's socket still
    /// brings the last account's lines.
    func testAnotherAccountDoesNotGetTheLastOnesChat() throws {
        for anotherWindowSignsIn in [false, true] {
            let socket = FakeWebsocket()
            let service = makeService(socket: socket, installsObservers: false)
            let next = try makeUIConfig(jwt: "new-test-jwt", userID: 2)
            service.ogsUIConfig = try makeUIConfig(jwt: "old-test-jwt", userID: 1)
            socket.authenticatedUserID = 1
            socket.openSocket(authenticate: true)
            if anotherWindowSignsIn { service.preferences[.ogsUIConfig] = next }
            let game = Game(ogsGame: try makeEmptyGameData(id: 51, phase: "finished"))
            game.ogs = service
            let owner = OGSService.GameConnectionOwner.explicit(UUID())
            service.connect(to: game, withChat: true, owner: owner)
            socket.deliver(name: "game/51/reset-chats")
            for number in 1...2 { socket.deliver(name: "game/51/chat", data: makePersonalChatLine(number)) }
            service.disconnect(from: game, owner: owner)
            XCTAssertEqual(game.visibleChatLog.count, 2)
            game.markAllChatAsRead()

            service.ogsUIConfig = next
            socket.authenticatedUserID = 2
            socket.openSocket(authenticate: true)
            service.connect(to: game, withChat: true, owner: owner)
            socket.deliver(name: "game/51/reset-chats")
            XCTAssertTrue(game.visibleChatLog.isEmpty)
            XCTAssertEqual(game.chatUnreadCount, 0)

            // This account gets the first line too, which was read here.
            for number in [1, 3] { socket.deliver(name: "game/51/chat", data: makePersonalChatLine(number)) }
            XCTAssertEqual(game.chatUnreadCount, 1)
            socket.deliver(name: "game/51/reset-chats")
            XCTAssertEqual(game.visibleChatLog.map(\.id), ["note 1", "note 3"], "They are for this account.")
        }
    }

    /// A public game's page stays as the account changes. The lines that OGS
    /// sent for the earlier account alone go at once: the socket can be away,
    /// or no longer connect that game. A game without a page loses them too.
    func testAnAccountChangeTakesTheEarlierOnesChat() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        service.preferences[.ogsSessionId] = "test-session"
        service.ogsUIConfig = try makeUIConfig(jwt: "old-test-jwt", userID: 1)
        XCTAssertEqual(service.user?.id, 1)
        socket.authenticatedUserID = 1
        socket.openSocket(authenticate: true)
        let navigation = NavigationService(), home = navigation.stack(for: .home)
        navigation.attach(service)
        let owner = OGSService.GameConnectionOwner.explicit(UUID())
        let games = try [55, 56, 57].map { id in
            let game = Game(ogsGame: try makeEmptyGameData(id: id, phase: "finished"))
            game.ogs = service
            service.connect(to: game, withChat: true, owner: owner)
            socket.deliver(name: "game/\(id)/reset-chats")
            socket.deliver(name: "game/\(id)/chat", data: makePersonalChatLine())
            if id != 57 { home.openGame(game, using: navigation) }
            return game
        }
        service.disconnect(from: games[1], owner: owner)
        socket.dropSocket()
        XCTAssertEqual(games.map(\.visibleChatLog.count), [1, 1, 1])

        service.logout()
        XCTAssertEqual(games.map(\.visibleChatLog.count), [0, 0, 0])
        XCTAssertEqual(games.map(\.chatUnreadCount), [0, 0, 0])
        XCTAssertTrue(home.pages[.game(55)]?.game === games[0])
        XCTAssertTrue(home.pages[.game(56)]?.game === games[1])
    }

    /// An account change ends all connections, those of the public games too,
    /// and the list's are asked for again only once a screen shows it. A game
    /// that is listed again stays the one it was, with what a page behind
    /// another tab did in it. OGS may have listed a private game for one of its
    /// players, which goes with the account.
    func testAnAccountChangeLeavesThePublicGamesToTheirList() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        service.ogsUIConfig = try makeUIConfig(jwt: "old-test-jwt", userID: 1)
        socket.openSocket(authenticate: true)
        socket.gamelistResults = [57, 58].map { makeShortGameData(id: $0, phase: "play") }
        service.fetchPublicGames()
        service.publicGames[58]?.gameData = try {
            var data = try makeEmptyGameData(id: 58)
            data.private = true
            return data
        }()
        func count(_ command: String) -> Int { socket.emissions.filter { $0.command == command }.count }
        XCTAssertEqual(service.sortedPublicGames.compactMap(\.ogsID), [57, 58])

        socket.dropSocket()
        socket.emissions.removeAll()
        socket.openSocket(authenticate: true)
        XCTAssertEqual(count("game/connect"), 2, "The same account's connections come back by themselves")
        XCTAssertEqual(count("gamelist/query"), 0)

        service.ogsUIConfig = try makeUIConfig(jwt: "new-test-jwt", userID: 2)
        XCTAssertEqual(service.sortedPublicGames.compactMap(\.ogsID), [57])
        XCTAssertNil(service.gameAtHand(gameID: 58))
        let known = try XCTUnwrap(service.sortedPublicGames.first)
        socket.emissions.removeAll()
        socket.gamelistResults = [57, 59].map { makeShortGameData(id: $0, phase: "play") }
        socket.openSocket(authenticate: true)
        XCTAssertEqual(count("gamelist/query"), 0, "No screen shows them")
        XCTAssertEqual(count("game/connect"), 0)

        service.fetchPublicGames()
        XCTAssertEqual(service.sortedPublicGames.compactMap(\.ogsID), [57, 59])
        XCTAssertTrue(service.sortedPublicGames.first === known)
        XCTAssertEqual(count("game/connect"), 2)
    }

    /// A guest's first lines can come before the socket has its identity.
    func testAGuestsChatStaysOverAReconnect() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        socket.openSocket()
        let game = Game(ogsGame: try makeEmptyGameData(id: 52, phase: "finished"))
        game.ogs = service
        service.connect(to: game, withChat: true, owner: .explicit(UUID()))
        socket.deliver(name: "game/52/chat", data: makePersonalChatLine())
        socket.authenticatedUserID = 0
        socket.deliver(name: "game/52/reset-chats")
        XCTAssertEqual(game.visibleChatLog.count, 1)
    }

    /// Without the game's connection no line can come, so a replay that was
    /// cut off is not over. The next one starts again, however soon.
    func testALostConnectionDoesNotEndAChatReplay() throws {
        enum Loss { case ofTheSocket, asTheGameIsLeft, asOnlyTheBoardStays, toGetTheGameAgain }
        let losses: [(Loss, steps: Int)] = [
            (.ofTheSocket, 12), (.ofTheSocket, 0), (.asTheGameIsLeft, 12), (.asTheGameIsLeft, 0),
            (.asOnlyTheBoardStays, 12), (.asOnlyTheBoardStays, 0), (.toGetTheGameAgain, 0),
        ]
        for (loss, steps) in losses {
            let socket = FakeWebsocket()
            let service = makeService(socket: socket, installsObservers: false)
            service.ogsUIConfig = try makeUIConfig(jwt: "test-jwt", userID: 1)
            socket.openSocket(authenticate: true)
            let game = Game(ogsGame: try makeEmptyGameData(id: 49, phase: "finished"))
            game.ogs = service
            game.chatReplayPatience = 0.2
            let owner = OGSService.GameConnectionOwner.explicit(UUID())
            service.connect(to: game, withChat: true, owner: owner)
            for number in 1...3 { socket.deliver(name: "game/49/chat", data: makePersonalChatLine(number)) }
            socket.deliver(name: "game/49/reset-chats")
            socket.deliver(name: "game/49/chat", data: makePersonalChatLine(1))
            socket.emissions.removeAll()

            switch loss {
            case .ofTheSocket: socket.dropSocket()
            case .asTheGameIsLeft: service.disconnect(from: game, owner: owner)
            case .asOnlyTheBoardStays:
                service.connect(to: game, owner: .explicit(UUID()))
                service.disconnect(from: game, owner: owner)
                // An answer to the connection with the chat, on its way.
                socket.deliver(name: "game/49/reset-chats")
            case .toGetTheGameAgain: service.refreshScoringState(game: game)
            }
            if steps > 0 { waitAsForAReplay(steps: steps, of: .milliseconds(20)) }
            switch loss {
            case .ofTheSocket: socket.openSocket(authenticate: true)
            case .asTheGameIsLeft, .asOnlyTheBoardStays: service.connect(to: game, withChat: true, owner: owner)
            case .toGetTheGameAgain: break
            }
            let connection = try XCTUnwrap(socket.emissions.last { $0.command == "game/connect" }?.data as? [String: Any])
            XCTAssertEqual(connection["chat"] as? Bool, true, "Connected again after the loss \(loss).")
            // A line that was on its way, and OGS has yet to begin again.
            socket.deliver(name: "game/49/chat", data: makePersonalChatLine(2))
            waitAsForAReplay(steps: 12, of: .milliseconds(20))
            XCTAssertEqual(
                game.visibleChatLog.map(\.id), ["note 1", "note 2", "note 3"], "After the loss \(loss), \(steps) steps long."
            )

            game.chatReplayPatience = 0.05
            socket.deliver(name: "game/49/reset-chats")
            for number in 1...2 { socket.deliver(name: "game/49/chat", data: makePersonalChatLine(number)) }
            XCTAssertEqual(game.visibleChatLog.count, 3)
            let isOver = expectation(description: "The replay is over without the third line.")
            let observation = game.visibleChatChanges.sink { _ in isOver.fulfill() }
            defer { observation.cancel() }
            wait(for: [isOver], timeout: 5)
            XCTAssertEqual(game.visibleChatLog.map(\.id), ["note 1", "note 2"])
        }
    }

    /// A game waits for a replay in ten steps. Counted the same way, a wait of
    /// the test's is as much longer on a busy device as the game's is.
    private func waitAsForAReplay(steps: Int, of step: Duration) {
        let isOver = expectation(description: "\(steps) steps are over.")
        Task { @MainActor in
            for _ in 1...steps { try? await Task.sleep(for: step) }
            isOver.fulfill()
        }
        wait(for: [isOver], timeout: 30)
    }

    private func makePersonalChatLine(_ number: Int = 1) -> [String: Any] {
        ["channel": "personal", "line": [
            "chat_id": "note \(number)", "date": Double(number), "player_id": 1, "username": "player",
            "body": "To myself",
        ] as [String: Any]]
    }

    func testPushedUserJWTUpdatesConfigWithoutReconnecting() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        service.ogsUIConfig = try makeUIConfig(jwt: "old-test-jwt", userID: 1)
        let reconnectCountBeforePush = socket.closeThenReconnectCount

        socket.deliver(
            name: "user/jwt",
            data: OGSWebsocketJWTUpdate(
                userJwt: "pushed-test-jwt",
                authenticatedUserID: 1
            )
        )

        XCTAssertEqual(service.ogsUIConfig?.userJwt, "pushed-test-jwt")
        XCTAssertEqual(
            socket.authenticationConfigProvider()?.userJwt,
            "pushed-test-jwt"
        )
        XCTAssertEqual(socket.closeThenReconnectCount, reconnectCountBeforePush)
    }

    func testPushedJWTFromPreviousAccountDoesNotOverwriteCurrentConfig() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        service.ogsUIConfig = try makeUIConfig(jwt: "old-account-jwt", userID: 1)
        service.ogsUIConfig = try makeUIConfig(jwt: "current-account-jwt", userID: 2)
        let reconnectCountAfterSwitch = socket.closeThenReconnectCount

        socket.deliver(
            name: "user/jwt",
            data: OGSWebsocketJWTUpdate(
                userJwt: "late-old-account-jwt",
                authenticatedUserID: 1
            )
        )

        XCTAssertEqual(service.ogsUIConfig?.user.id, 2)
        XCTAssertEqual(service.ogsUIConfig?.userJwt, "current-account-jwt")
        XCTAssertEqual(socket.closeThenReconnectCount, reconnectCountAfterSwitch)
    }

    func testMalformedAndUnknownGameEventsAreIgnored() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 77))
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))

        socket.deliver(name: "game/not-an-id/move", data: ["move": [0, 0]])
        socket.deliver(name: "game/77/move", data: ["move": []])
        socket.deliver(name: "game/77/move", data: ["move": ["bad", "data"]])
        socket.deliver(name: "game/77/not-a-real-event", data: ["anything": true])
        socket.deliver(name: "net/pong", data: [String: Double]())

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertNil(game.currentPosition.lastMove)
    }

    func testMoveAcknowledgementErrorBecomesPublisherFailure() throws {
        final class RejectingWebsocket: FakeWebsocket {
            override func emit(command: String, data: Any?, resultCallback: OGSWebsocketResultCallback?) {
                emissions.append(.init(
                    command: command,
                    data: data,
                    hasResultCallback: resultCallback != nil
                ))
                resultCallback?(nil, ["move": "illegal move"])
            }
        }

        let socket = RejectingWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 88))
        game.ogs = service
        let completed = expectation(description: "move rejected")
        var receivedError: Error?
        let cancellable = service.submitMove(move: .placeStone(0, 0), forGame: game).sink(
            receiveCompletion: {
                if case .failure(let error) = $0 { receivedError = error }
                completed.fulfill()
            },
            receiveValue: { XCTFail("Rejected move must not succeed") }
        )

        wait(for: [completed], timeout: 1)
        withExtendedLifetime(cancellable) {}
        XCTAssertEqual(receivedError?.localizedDescription, "move: illegal move")
    }

    func testStoneAcceptanceIncludesTheRequiredStrictSekiFlag() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let game = Game(ogsGame: try makeEmptyGameData(id: 99))

        service.acceptRemovedStone(game: game)

        let emission = try XCTUnwrap(socket.emissions.last)
        XCTAssertEqual(emission.command, "game/removed_stones/accept")
        let data = try XCTUnwrap(emission.data as? [String: Any])
        XCTAssertEqual(data["game_id"] as? Int, 99)
        XCTAssertEqual(data["stones"] as? String, "")
        XCTAssertEqual(data["strict_seki_mode"] as? Bool, false)
    }

    func testFinishedActiveGameEventRemovesGameWithoutCreatingFinishedGames() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var event = makeShortGameData(id: 101, phase: "finished")

        socket.deliver(name: "active_game", data: event)

        XCTAssertNil(service.activeGames[101])
        XCTAssertTrue(socket.emissions.isEmpty)

        event["phase"] = "play"
        socket.deliver(name: "active_game", data: event)
        XCTAssertNotNil(service.activeGames[101])
        XCTAssertEqual(socket.emissions.map(\.command), ["game/connect"])

        event["phase"] = "finished"
        socket.deliver(name: "active_game", data: event)
        XCTAssertNil(service.activeGames[101])
        XCTAssertEqual(socket.emissions.map(\.command), ["game/connect", "game/disconnect"])
    }

    /// A game can end while the connection is away. Its data says so once it
    /// is connected again, and OGS may send no `active_game` event for it. It
    /// leaves Home's lists, and a page that shows it keeps it.
    func testAGameThatEndedWhileTheConnectionWasAwayLeavesTheActiveGames() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let player = try makeEmptyGameData(id: 100).players.black
        service.user = player
        service.processOverview(overview: ["active_games": [
            try makeOverviewGameData(id: 101, speed: "correspondence", currentPlayerID: player.id),
            try makeOverviewGameData(id: 102, speed: "live", currentPlayerID: player.id),
            try makeOverviewGameData(id: 103, speed: "correspondence", currentPlayerID: player.id),
        ]])
        let shown = try XCTUnwrap(service.activeGames[102])
        service.connect(to: shown, withChat: true, owner: .detail(UUID()))
        XCTAssertEqual(service.sortedActiveCorrespondenceGames.map(\.ogsID).sorted { $0! < $1! }, [101, 103])
        XCTAssertEqual(service.liveGames.map(\.ogsID), [102])

        socket.dropSocket()
        socket.openSocket(authenticate: true)
        socket.emissions.removeAll()
        for (gameID, phase) in [(101, "finished"), (102, "finished"), (103, "play")] {
            socket.deliver(name: "game/\(gameID)/gamedata",
                           data: try makeEmptyGameDataPayload(id: gameID, phase: phase))
        }
        XCTAssertEqual(service.activeGames.keys.sorted(), [103])
        XCTAssertEqual(service.sortedActiveCorrespondenceGames.map(\.ogsID), [103])
        XCTAssertTrue((service.liveGames + service.unclassifiedActiveGames).isEmpty)
        XCTAssertEqual(shown.gameData?.phase, .finished)
        XCTAssertEqual(socket.emissions.filter { $0.command == "game/disconnect" }
            .map { ($0.data as? [String: Any])?["game_id"] as? Int }, [101])
    }

    func testFinishedActiveGameEventImmediatelyRemovesGameFromDerivedPresentationCollections() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        let fixture = try makeEmptyGameData(id: 100)
        service.user = fixture.players.black

        let onUserTurnID = 101
        let notOnUserTurnID = 102
        let liveID = 103
        service.processOverview(overview: [
            "active_games": [
                try makeOverviewGameData(
                    id: onUserTurnID,
                    speed: "correspondence",
                    currentPlayerID: fixture.players.black.id
                ),
                try makeOverviewGameData(
                    id: notOnUserTurnID,
                    speed: "correspondence",
                    currentPlayerID: fixture.players.white.id
                ),
                try makeOverviewGameData(
                    id: liveID,
                    speed: "live",
                    currentPlayerID: fixture.players.black.id
                ),
            ],
        ])

        XCTAssertEqual(
            service.sortedActiveCorrespondenceGamesOnUserTurn.compactMap(\.ogsID),
            [onUserTurnID]
        )
        XCTAssertEqual(
            service.sortedActiveCorrespondenceGamesNotOnUserTurn.compactMap(\.ogsID),
            [notOnUserTurnID]
        )
        XCTAssertEqual(
            service.sortedActiveCorrespondenceGames.compactMap(\.ogsID),
            [onUserTurnID, notOnUserTurnID]
        )
        XCTAssertEqual(service.liveGames.compactMap(\.ogsID), [liveID])

        for gameID in [onUserTurnID, notOnUserTurnID, liveID] {
            socket.deliver(
                name: "active_game",
                data: makeShortGameData(id: gameID, phase: "finished")
            )

            XCTAssertNil(service.activeGames[gameID])
            XCTAssertFalse(
                service.sortedActiveCorrespondenceGamesOnUserTurn.contains {
                    $0.ogsID == gameID
                }
            )
            XCTAssertFalse(
                service.sortedActiveCorrespondenceGamesNotOnUserTurn.contains {
                    $0.ogsID == gameID
                }
            )
            XCTAssertFalse(
                service.sortedActiveCorrespondenceGames.contains {
                    $0.ogsID == gameID
                }
            )
            XCTAssertFalse(service.liveGames.contains { $0.ogsID == gameID })
        }
    }

    func testUnknownClockGamesRemainVisibleWithoutInventingSpeed() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        let fixture = try makeEmptyGameData(id: 100)
        service.user = fixture.players.black

        func overviewGame(id: Int, speed: String?) throws -> [String: Any] {
            var entry = try makeOverviewGameData(
                id: id, speed: "live", currentPlayerID: fixture.players.black.id
            )
            var gameData = try XCTUnwrap(entry["json"] as? [String: Any])
            var timeControl: [String: Any] = [
                "system": "future-clock", "time_control": "future-clock",
            ]
            timeControl["speed"] = speed
            gameData["time_control"] = timeControl
            entry["json"] = gameData
            return entry
        }

        service.processOverview(overview: [
            "active_games": [
                try overviewGame(id: 312, speed: "future-speed"),
                try overviewGame(id: 311, speed: nil),
                try overviewGame(id: 313, speed: "live"),
                try overviewGame(id: 314, speed: "correspondence"),
                makeShortGameData(id: 315, phase: "play"),
            ],
        ])

        XCTAssertEqual(service.unclassifiedActiveGames.compactMap(\.ogsID), [311, 312])
        XCTAssertEqual(service.liveGames.compactMap(\.ogsID), [313])
        XCTAssertEqual(service.sortedActiveCorrespondenceGames.compactMap(\.ogsID), [314])
        XCTAssertNil(service.activeGames[315]?.gameData)

        socket.deliver(name: "active_game", data: makeShortGameData(id: 312, phase: "finished"))
        XCTAssertEqual(service.unclassifiedActiveGames.compactMap(\.ogsID), [311])

        service.processOverview(overview: [
            "active_games": [
                try overviewGame(id: 311, speed: "live"),
                try overviewGame(id: 313, speed: "live"),
                try overviewGame(id: 314, speed: "correspondence"),
            ],
        ])
        XCTAssertTrue(service.unclassifiedActiveGames.isEmpty)
        XCTAssertEqual(Set(service.liveGames.compactMap(\.ogsID)), [311, 313])
        XCTAssertEqual(service.sortedActiveCorrespondenceGames.compactMap(\.ogsID), [314])

        service.processOverview(overview: ["active_games": [[String: Any]]()])
        XCTAssertTrue(service.unclassifiedActiveGames.isEmpty)
        XCTAssertTrue(service.liveGames.isEmpty)
        XCTAssertTrue(service.sortedActiveCorrespondenceGames.isEmpty)
    }

    func testKnownClockGamesWithoutSpeedAreClassifiedFromTheirClock() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        let fixture = try makeEmptyGameData(id: 100)
        service.user = fixture.players.black

        func overviewGame(
            id: Int,
            size: Int,
            timeControl: [String: Any],
            currentPlayerID: Int
        ) throws -> [String: Any] {
            var entry = try makeOverviewGameData(
                id: id, speed: "live", currentPlayerID: currentPlayerID
            )
            var gameData = try XCTUnwrap(entry["json"] as? [String: Any])
            gameData["width"] = size
            gameData["height"] = size
            gameData["time_control"] = timeControl
            entry["width"] = size
            entry["height"] = size
            entry["json"] = gameData
            return entry
        }
        // About 1581 s per move on 19×19, but 7018 s on 9×9.
        let absolute: [String: Any] = [
            "system": "absolute", "time_control": "absolute", "total_time": 200_000,
        ]
        let blitzFischer: [String: Any] = [
            "system": "fischer", "time_control": "fischer",
            "initial_time": 30, "time_increment": 5, "max_time": 60,
        ]
        let userID = fixture.players.black.id
        let opponentID = fixture.players.white.id

        service.processOverview(overview: [
            "active_games": [
                try overviewGame(id: 321, size: 19, timeControl: absolute, currentPlayerID: userID),
                try overviewGame(id: 322, size: 9, timeControl: absolute, currentPlayerID: userID),
                try overviewGame(id: 323, size: 19, timeControl: blitzFischer, currentPlayerID: opponentID),
                try overviewGame(
                    id: 324, size: 9,
                    timeControl: ["system": "none", "time_control": "none"],
                    currentPlayerID: opponentID
                ),
                try overviewGame(
                    id: 325, size: 19,
                    timeControl: blitzFischer.merging(["speed": "correspondence"]) { $1 },
                    currentPlayerID: opponentID
                ),
                try overviewGame(
                    id: 326, size: 19,
                    timeControl: ["system": "future-clock", "time_control": "future-clock"],
                    currentPlayerID: userID
                ),
            ],
        ])

        for id in [321, 322, 323, 324, 326] {
            XCTAssertNil(service.activeGames[id]?.gameData?.timeControl.speed, "game \(id)")
        }
        XCTAssertEqual(Set(service.liveGames.compactMap(\.ogsID)), [321, 323])
        XCTAssertEqual(service.sortedActiveCorrespondenceGamesOnUserTurn.compactMap(\.ogsID), [322])
        XCTAssertEqual(
            Set(service.sortedActiveCorrespondenceGamesNotOnUserTurn.compactMap(\.ogsID)), [324, 325]
        )
        XCTAssertEqual(service.unclassifiedActiveGames.compactMap(\.ogsID), [326])
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    func testDockReappliesOnlyTheFirstPositiveLaunchCount() {
        var writes = [Int]()
        let badge = MacDockBadge { count, done in
            writes.append(count)
            done()
        }
        badge.update(2)
        badge.update(2)
        badge.update(1)
        badge.update(0)
        badge.update(1)
        XCTAssertEqual(writes, [0, 2, 2, 1, 0, 1])

        writes.removeAll()
        let initiallyEmpty = MacDockBadge { count, done in
            writes.append(count)
            done()
        }
        initiallyEmpty.update(0)
        initiallyEmpty.update(1)
        XCTAssertEqual(writes, [0, 1])
    }

    @MainActor
    func testNewerDockCountWinsDuringResetAndPendingWrites() throws {
        var writes = [Int]()
        var finish: (@MainActor () -> Void)?
        let badge = MacDockBadge { count, done in
            XCTAssertNil(finish, "Badge writes must be serialized.")
            writes.append(count)
            finish = done
        }
        @MainActor func complete() throws {
            let done = try XCTUnwrap(finish)
            finish = nil
            done()
        }
        badge.update(3)
        badge.update(2)
        XCTAssertEqual(writes, [0])
        try complete()
        XCTAssertEqual(writes, [0, 2], "A move during startup replaced the older count.")
        badge.update(1)
        badge.update(0)
        try complete()
        try complete()
        XCTAssertNil(finish)
        XCTAssertEqual(writes, [0, 2, 0], "Logout must not be followed by a stale turn count.")
    }

    @MainActor
    func testDockBadgeWaitsForActualGamesWhenRestoringAnAccount() async throws {
        let beforeOverview = expectation(description: "No badge write from the initial empty dictionary")
        beforeOverview.isInverted = true
        var waiting = true
        var badges = [Int]()
        let service = makeService(
            socket: FakeWebsocket(), installsObservers: true,
            restoredAccount: try makeUIConfig(jwt: "test", userID: 1),
            setApplicationBadge: { count in
                if waiting { beforeOverview.fulfill() }
                badges.append(count)
            }
        )
        XCTAssertTrue(service.isLoggedIn)
        // Let the one-second sorting batch run with the overview still outstanding.
        await fulfillment(of: [beforeOverview], timeout: 1.5)
        waiting = false
        service.reapplyKnownBadge()
        XCTAssertTrue(badges.isEmpty)
        service.processOverview(overview: ["active_games": [[String: Any]]()])
        XCTAssertEqual(badges, [0], "An empty response clears the badge.")
    }
    #endif

    func testApplicationBadgeRestoresTheCorrespondenceCountAfterEachOverviewAndClearsOnLogout() throws {
        var badges = [Int]()
        let service = makeService(socket: FakeWebsocket(), setApplicationBadge: { badges.append($0) })
        let players = try makeEmptyGameData(id: 100).players
        service.ogsUIConfig = try makeUIConfig(jwt: "test", userID: players.black.id)
        service.user = players.black
        badges.removeAll()
        let live = try makeOverviewGameData(id: 101, speed: "live", currentPlayerID: players.black.id)
        let mine = try makeOverviewGameData(id: 102, speed: "correspondence", currentPlayerID: players.black.id)
        let theirs = try makeOverviewGameData(id: 103, speed: "correspondence", currentPlayerID: players.white.id)
        let mixed = ["active_games": [live, mine, theirs]]
        service.processOverview(overview: mixed)
        // A delivered notification can set a different count between two
        // identical overviews. The app must restore its count both times.
        service.processOverview(overview: mixed)
        service.processOverview(overview: ["active_games": [live, theirs]])
        service.processOverview(overview: mixed)
        service.reapplyKnownBadge()
        service.logout()
        service.reapplyKnownBadge()
        XCTAssertEqual(badges, [1, 1, 0, 1, 1, 0])
    }

    func testApplicationBadgeUsesScoreAcceptanceEvenWhenTheClockPointsElsewhere() throws {
        var badges = [Int]()
        let service = makeService(socket: FakeWebsocket(), setApplicationBadge: { badges.append($0) })
        let players = try makeEmptyGameData(id: 100).players
        service.user = players.black
        func scoring(_ id: Int, clock: Int, accepted: String?) throws -> [String: Any] {
            var row = try makeOverviewGameData(id: id, speed: "correspondence", currentPlayerID: clock)
            var game = try XCTUnwrap(row["json"] as? [String: Any])
            var seats = try XCTUnwrap(game["players"] as? [String: Any])
            var black = try XCTUnwrap(seats["black"] as? [String: Any])
            black["accepted_stones"] = accepted
            seats["black"] = black
            game["players"] = seats
            game["phase"] = "stone removal"
            game["removed"] = "aa"
            row["json"] = game
            row["phase"] = "stone removal"
            return row
        }
        let review = try scoring(112, clock: players.white.id, accepted: nil)
        let accepted = try scoring(113, clock: players.black.id, accepted: "aa")
        let changed = try scoring(114, clock: players.white.id, accepted: "bb")
        service.processOverview(overview: ["active_games": [review, accepted, changed]])
        XCTAssertEqual(Set(service.sortedActiveCorrespondenceGamesOnUserTurn.compactMap(\.ogsID)), [112, 114])
        service.processOverview(overview: ["active_games": [accepted]])
        XCTAssertEqual(badges, [2, 0])
    }

    func testOverviewSortsTiedCorrespondenceGamesByGameID() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket, installsObservers: false)
        let fixture = try makeEmptyGameData(id: 100)
        service.user = fixture.players.black

        let gameIDs = [308, 301, 306, 303, 305, 302, 307, 304]
        service.processOverview(overview: [
            "active_games": try gameIDs.map {
                try makeOverviewGameData(
                    id: $0,
                    speed: "correspondence",
                    currentPlayerID: fixture.players.black.id
                )
            },
        ])

        let sortedGames = service.sortedActiveCorrespondenceGamesOnUserTurn
        let timesLeft = sortedGames.compactMap {
            $0.clock?.blackTime.thinkingTimeLeft
        }
        XCTAssertEqual(timesLeft.count, gameIDs.count)
        XCTAssertEqual(Set(timesLeft).count, 1)
        XCTAssertEqual(
            sortedGames.compactMap(\.ogsID),
            gameIDs.sorted()
        )
    }

    func testFindAutomatchRequiresAnOpenAuthenticatedSocket() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var lifecycleEvents = [OGSAutomatchLifecycleEvent.Kind]()
        let lifecycleCancellable = service.automatchLifecycleEvents.sink {
            lifecycleEvents.append($0.kind)
        }
        defer { lifecycleCancellable.cancel() }
        let entry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "service-test-id")

        XCTAssertTrue(service.findAutomatch(entry: entry))

        let emission = try XCTUnwrap(socket.emissions.last)
        XCTAssertEqual(emission.command, "automatch/find_match")
        let payload = try XCTUnwrap(emission.data as? [String: Any])
        XCTAssertEqual(payload["uuid"] as? String, "service-test-id")
        XCTAssertNil(payload["time_control"])
        let options = try XCTUnwrap(
            payload["size_speed_options"] as? [[String: Any]]
        )
        XCTAssertEqual(options.first?["size"] as? String, "9x9")
        XCTAssertEqual(options.first?["speed"] as? String, "rapid")
        XCTAssertEqual(options.first?["system"] as? String, "fischer")
        XCTAssertEqual(service.autoMatchEntryById[entry.uuid], entry)

        socket.deliver(name: "automatch/start", data: [
            "uuid": entry.uuid,
            "game_id": 901,
        ])
        XCTAssertEqual(
            lifecycleEvents.last,
            .started(
                uuid: entry.uuid,
                gameID: 901,
                requestedLocally: true
            )
        )

        socket.opened = false
        XCTAssertFalse(service.findAutomatch(entry: entry))

        socket.opened = true
        socket.authenticated = false
        XCTAssertFalse(service.findAutomatch(entry: entry))
        XCTAssertFalse(service.cancelAutomatch(entry: entry))

        socket.opened = false
        socket.authenticated = true
        XCTAssertFalse(service.cancelAutomatch(entry: entry))

        XCTAssertEqual(socket.emissions.count, 1)
    }

    func testFindAutomatchDoesNotReplaceRestoredLiveSearch() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let restoredEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "restored-live-entry")
        let replacementEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .blitz,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "replacement-live-entry")

        socket.deliver(
            name: "automatch/entry",
            data: restoredEntry.jsonObject
        )

        XCTAssertEqual(service.activeLiveAutomatchEntry, restoredEntry)
        XCTAssertFalse(service.findAutomatch(entry: replacementEntry))
        XCTAssertTrue(socket.emissions.isEmpty)
        XCTAssertEqual(
            service.autoMatchEntryById,
            [restoredEntry.uuid: restoredEntry]
        )

        let correspondenceEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .correspondence,
            system: .fischer
        ).makeAutomatchEntry(uuid: "additional-correspondence-entry")
        XCTAssertTrue(service.findAutomatch(entry: correspondenceEntry))
        XCTAssertEqual(
            socket.emissions.last?.command,
            "automatch/find_match"
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry, restoredEntry)
        XCTAssertEqual(service.autoMatchEntryById.count, 2)
    }

    func testRealtimeGameStartedNotificationCancelsLiveAutomatch() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "live-search-before-direct-game")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)

        socket.deliver(name: "notification", data: [
            "id": "game-started-902",
            "type": "gameStarted",
            "game_id": 902,
            "speed": "rapid",
        ])

        let cancellations = socket.emissions.filter {
            $0.command == "automatch/cancel"
        }
        XCTAssertEqual(cancellations.count, 1)
        XCTAssertEqual(
            (try XCTUnwrap(cancellations.first?.data as? [String: Any]))["uuid"]
                as? String,
            liveEntry.uuid
        )
        socket.deliver(name: "automatch/start", data: [
            "uuid": liveEntry.uuid,
            "game_id": 902,
        ])
        XCTAssertNil(service.activeLiveAutomatchEntry)
    }

    func testCurrentStartDuringConfirmationReconciliationCancelsLiveSearch() {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 60,
            automatchConfirmationTimeout: 60
        )
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "live-search-awaiting-confirmation")

        XCTAssertTrue(service.findAutomatch(entry: liveEntry))
        service.handleAutomatchConfirmationTimeout(for: liveEntry.uuid)
        XCTAssertTrue(service.isReconcilingAutomatches)

        socket.deliver(name: "notification", data: [
            "id": "current-start-during-confirmation-list",
            "type": "gameStarted",
            "game_id": 915,
            "speed": "rapid",
        ])

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    func testServerEchoWithoutTimestampKeepsLocalSubmissionBoundary() {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchConfirmationTimeout: 60,
            currentTime: 2_000_000_120
        )
        socket.deliver(name: "net/pong", data: [
            "client": 2_000_000_120_000 as NSNumber,
            "server": 2_000_000_000_000 as NSNumber,
        ])
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "local-entry-with-timestampless-echo")

        XCTAssertTrue(service.findAutomatch(entry: liveEntry))
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)

        socket.deliver(name: "notification", data: [
            "id": "start-before-local-submission",
            "type": "gameStarted",
            "game_id": 926,
            "speed": "rapid",
            "timestamp": 1_999_999_999,
        ])
        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )

        socket.deliver(name: "notification", data: [
            "id": "start-after-local-submission",
            "type": "gameStarted",
            "game_id": 927,
            "speed": "rapid",
            "timestamp": 2_000_000_001,
        ])
        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    func testTimestampLessDuplicatePreservesKnownServerCreationTimestamp()
        throws
    {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "timestamped-entry-then-duplicate")

        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_999_999_900
            )
        )
        XCTAssertEqual(
            try XCTUnwrap(
                service.autoMatchEntryById[liveEntry.uuid]?.creationTimestamp
            ),
            1_999_999_900,
            accuracy: 0.001
        )

        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)

        XCTAssertEqual(
            try XCTUnwrap(
                service.autoMatchEntryById[liveEntry.uuid]?.creationTimestamp
            ),
            1_999_999_900,
            accuracy: 0.001
        )
    }

    @MainActor
    func testRealtimeGameStartedNotificationBeforeRestoredEntryCancelsOnce()
        async throws
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let notification: [String: Any] = [
            "id": "game-started-before-restored-entry",
            "type": "gameStarted",
            "game_id": 908,
            "speed": "rapid",
            // Exercise the millisecond form used by some OGS notifications.
            "timestamp": 2_000_000_000_000 as NSNumber,
        ]
        let correspondenceEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .correspondence,
            system: .fischer
        ).makeAutomatchEntry(uuid: "restored-correspondence-entry")
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "restored-live-entry-after-notification")
        let reconciliationFinished = expectation(
            description: "Current game start replay was reconciled"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "net/pong", data: [
            "client": 2_000_000_000_000 as NSNumber,
            "server": 2_000_000_000_000 as NSNumber,
        ])
        socket.deliver(name: "notification", data: notification)
        socket.deliver(name: "notification", data: notification)
        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )

        // A correspondence replay must not consume the pending realtime start.
        socket.deliver(
            name: "automatch/entry",
            data: correspondenceEntry.jsonObject
        )
        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )

        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_999_999_999
            )
        )
        socket.deliver(name: "notification", data: notification)
        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        let cancellations = socket.emissions.filter {
            $0.command == "automatch/cancel"
        }
        XCTAssertEqual(cancellations.count, 1)
        XCTAssertEqual(
            (try XCTUnwrap(cancellations.first?.data as? [String: Any]))["uuid"]
                as? String,
            liveEntry.uuid
        )
    }

    @MainActor
    func testCompletedHistoricalGameBeforeRestoredEntryDoesNotCancelSearch()
        async
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "search-restored-after-finished-game")
        let reconciliationFinished = expectation(
            description: "Historical completed game replay was reconciled"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "notification", data: [
            "id": "historical-start-before-end",
            "type": "gameStarted",
            "game_id": 911,
            "speed": "rapid",
            "timestamp": 1_900_000_000,
        ])
        socket.deliver(name: "notification", data: [
            "id": "historical-end-before-entry",
            "type": "gameEnded",
            "game_id": 911,
            "timestamp": 1_900_000_120,
        ])
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_999_999_900
            )
        )

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, liveEntry.uuid)
    }

    @MainActor
    func testGameEndedAfterRestoredEntrySuppressesPendingCurrentStart() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .blitz,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "search-restored-before-game-ended")
        let reconciliationFinished = expectation(
            description: "Late completion in notification replay was observed"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "notification", data: [
            "id": "start-before-restored-entry",
            "type": "gameStarted",
            "game_id": 912,
            "speed": "blitz",
            "time": 2_000_000_000,
        ])
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_999_999_900
            )
        )
        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        socket.deliver(name: "notification", data: [
            "id": "end-after-restored-entry",
            "type": "gameEnded",
            "game_id": 912,
            "time": 2_000_000_001,
        ])

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, liveEntry.uuid)
    }

    @MainActor
    func testColdLaunchOldUnfinishedStartDoesNotCancelRestoredSearch() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .blitz,
            system: .fischer
        ).makeAutomatchEntry(uuid: "cold-launch-restored-search")
        let reconciliationFinished = expectation(
            description: "Cold-launch notification replay was reconciled"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "notification", data: [
            "id": "old-unfinished-game-start",
            "type": "gameStarted",
            "game_id": 913,
            "speed": "rapid",
            "timestamp": 1_900_000_000,
        ])
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_950_000_000
            )
        )

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, liveEntry.uuid)
    }

    @MainActor
    func testStalePreDisconnectActiveGameDoesNotOverrideHistoricalStartAge()
        async
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let staleGameID = 917

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(
            name: "active_game",
            data: makeShortGameData(
                id: staleGameID,
                phase: "play",
                timePerMove: 60
            )
        )
        XCTAssertNotNil(service.activeGames[staleGameID])
        socket.deliver(name: "surround/socketClosed")
        XCTAssertNotNil(
            service.activeGames[staleGameID],
            "Active games remain visible while the socket reconnects."
        )

        let reconciliationFinished = expectation(
            description: "Historical start ignored after reconnect"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }
        let restoredEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "search-restored-with-stale-active-game")

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "notification", data: [
            "id": "old-start-for-stale-active-game",
            "type": "gameStarted",
            "game_id": staleGameID,
            "speed": "rapid",
            "timestamp": 1_900_000_000,
        ])
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                restoredEntry,
                creationTimestamp: 1_950_000_000
            )
        )

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, restoredEntry.uuid)
    }

    @MainActor
    func testCurrentActiveGameDoesNotOverrideNewerAutomatchTimestamp()
        async
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let activeGameID = 918
        let restoredEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .blitz,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "search-restored-with-current-active-game")
        let reconciliationFinished = expectation(
            description: "Current active game reconciled"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(
            name: "active_game",
            data: makeShortGameData(
                id: activeGameID,
                phase: "play",
                timePerMove: 60
            )
        )
        socket.deliver(name: "notification", data: [
            "id": "old-start-for-current-active-game",
            "type": "gameStarted",
            "game_id": activeGameID,
            "speed": "blitz",
            "timestamp": 1_900_000_000,
        ])
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                restoredEntry,
                creationTimestamp: 1_950_000_000
            )
        )

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, restoredEntry.uuid)
    }

    @MainActor
    func testActiveGameNewerThanAutomatchCancelsDespiteAbsoluteAge() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let activeGameID = 924
        let restoredEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .blitz,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "older-search-with-current-active-game")
        let reconciliationFinished = expectation(
            description: "Ordered active game replay finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(
            name: "active_game",
            data: makeShortGameData(
                id: activeGameID,
                phase: "play",
                timePerMove: 60
            )
        )
        socket.deliver(name: "notification", data: [
            "id": "newer-start-for-current-active-game",
            "type": "gameStarted",
            "game_id": activeGameID,
            "speed": "blitz",
            "timestamp": 1_900_000_000,
        ])
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                restoredEntry,
                creationTimestamp: 1_800_000_000
            )
        )

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    @MainActor
    func testLateActiveGameStartOlderThanAutomatchDoesNotCancel() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let activeGameID = 919
        let reconciliationFinished = expectation(
            description: "Authenticated replay finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(
            name: "active_game",
            data: makeShortGameData(
                id: activeGameID,
                phase: "play",
                timePerMove: 60
            )
        )
        await fulfillment(of: [reconciliationFinished], timeout: 1)

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "late-search-with-current-active-game")
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_950_000_000
            )
        )
        socket.deliver(name: "notification", data: [
            "id": "late-old-start-for-current-active-game",
            "type": "gameStarted",
            "game_id": activeGameID,
            "speed": "rapid",
            "timestamp": 1_900_000_000,
        ])

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, liveEntry.uuid)
    }

    @MainActor
    func testLateActiveGameStartNewerThanAutomatchCancels() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let activeGameID = 925
        let reconciliationFinished = expectation(
            description: "Authenticated replay finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(
            name: "active_game",
            data: makeShortGameData(
                id: activeGameID,
                phase: "play",
                timePerMove: 60
            )
        )
        await fulfillment(of: [reconciliationFinished], timeout: 1)

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "older-search-with-late-active-start")
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_800_000_000
            )
        )
        socket.deliver(name: "notification", data: [
            "id": "late-newer-start-for-current-active-game",
            "type": "gameStarted",
            "game_id": activeGameID,
            "speed": "rapid",
            "timestamp": 1_900_000_000,
        ])

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    @MainActor
    func testLateHistoricalStartAfterReplayWindowDoesNotCancelSearch() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let reconciliationFinished = expectation(
            description: "Authenticated replay window finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciliationFinished], timeout: 1)
        socket.deliver(name: "net/pong", data: [
            "client": 2_000_000_000_000 as NSNumber,
            "server": 2_000_000_000_000 as NSNumber,
        ])

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "search-before-late-history")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)
        socket.deliver(name: "notification", data: [
            "id": "late-historical-game-start",
            "type": "gameStarted",
            "game_id": 914,
            "speed": "rapid",
            "timestamp": 1_900_000_000,
        ])
        socket.deliver(name: "notification", data: [
            "id": "invalid-future-game-start",
            "type": "gameStarted",
            "game_id": 916,
            "speed": "rapid",
            "timestamp": 2_100_000_000,
        ])

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, liveEntry.uuid)
    }

    @MainActor
    func testPendingGameStartedNotificationExpiresBeforeNewLocalSearch() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            automatchConfirmationTimeout: 60
        )
        let notification: [String: Any] = [
            "id": "game-started-without-restored-entry",
            "type": "gameStarted",
            "game_id": 909,
            "speed": "blitz",
        ]
        let reconciliationFinished = expectation(
            description: "Authenticated automatch replay finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "notification", data: notification)
        await fulfillment(of: [reconciliationFinished], timeout: 1)

        let localEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .blitz,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "new-local-search-after-reconciliation")
        XCTAssertTrue(service.findAutomatch(entry: localEntry))

        socket.deliver(name: "notification", data: notification)

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry, localEntry)
    }

    @MainActor
    func testSocketCloseDiscardsPendingGameStartedNotificationGeneration()
        async
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let notification: [String: Any] = [
            "id": "game-started-across-reconnect",
            "type": "gameStarted",
            "game_id": 910,
            "speed": "rapid",
            "timestamp": 2_000_000_000,
        ]
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "live-entry-after-second-authentication")

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "notification", data: notification)
        socket.deliver(name: "surround/socketClosed")

        let reconciliationFinished = expectation(
            description: "Second authenticated replay was reconciled"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "net/pong", data: [
            "client": 2_000_000_000_000 as NSNumber,
            "server": 2_000_000_000_000 as NSNumber,
        ])
        socket.deliver(name: "notification", data: notification)
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_999_999_900
            )
        )

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    @MainActor
    func testReplayWithoutCreationTimestampKeepsSearchEvenForActiveGame()
        async
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "restored-search-without-ordering")
        let reconciliationFinished = expectation(
            description: "Ambiguous replay finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(
            name: "active_game",
            data: makeShortGameData(id: 920, phase: "play", timePerMove: 60)
        )
        socket.deliver(name: "notification", data: [
            "id": "active-start-without-search-ordering",
            "type": "gameStarted",
            "game_id": 920,
            "speed": "rapid",
            "timestamp": 2_000_000_000,
        ])
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, liveEntry.uuid)
    }

    @MainActor
    func testFreshPongCorrectsDeviceClockForLateNotificationRecency() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 2_000_000_120
        )
        let reconciliationFinished = expectation(
            description: "Authenticated replay finished before late push"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciliationFinished], timeout: 1)
        socket.deliver(name: "net/pong", data: [
            "client": 2_000_000_120_000 as NSNumber,
            "server": 2_000_000_000_000 as NSNumber,
        ])

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .rapid,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "late-search-with-clock-skew")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)
        socket.deliver(name: "notification", data: [
            "id": "current-start-with-clock-skew",
            "type": "gameStarted",
            "game_id": 921,
            "speed": "rapid",
            "timestamp": 2_000_000_001,
        ])

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
        XCTAssertEqual(socket.drift, 120_000, accuracy: 0.001)
    }

    @MainActor
    func testFreshPongCorrectsSlowDeviceClockForLateNotificationRecency()
        async
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 1_999_999_880
        )
        let reconciliationFinished = expectation(
            description: "Replay finished on a slow device clock"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciliationFinished], timeout: 1)
        socket.deliver(name: "net/pong", data: [
            "client": 1_999_999_880_000 as NSNumber,
            "server": 2_000_000_000_000 as NSNumber,
        ])

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "late-search-with-slow-clock")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)
        socket.deliver(name: "notification", data: [
            "id": "current-start-with-slow-clock",
            "type": "gameStarted",
            "game_id": 923,
            "speed": "rapid",
            "timestamp": 2_000_000_001,
        ])

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
        XCTAssertEqual(socket.drift, -120_000, accuracy: 0.001)
    }

    @MainActor
    func testLateNotificationWithoutCurrentConnectionPongIsConservative()
        async
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 2_000_000_120
        )
        let reconciliationFinished = expectation(
            description: "Authenticated replay finished without a pong"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciliationFinished], timeout: 1)

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .rapid,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "late-search-without-clock-sample")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)
        socket.deliver(name: "notification", data: [
            "id": "ambiguous-start-without-clock-sample",
            "type": "gameStarted",
            "game_id": 922,
            "speed": "rapid",
            "timestamp": 2_000_000_001,
        ])

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, liveEntry.uuid)
    }

    @MainActor
    func testKnownNewerServerOrderingCancelsWithoutPongOrActiveGame()
        async
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 2_000_000_120
        )
        let reconciliationFinished = expectation(
            description: "Authenticated replay finished without a pong"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciliationFinished], timeout: 1)

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .rapid,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "ordered-search-without-clock-sample")
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_999_999_900
            )
        )
        socket.deliver(name: "notification", data: [
            "id": "ordered-start-without-clock-sample",
            "type": "gameStarted",
            "game_id": 928,
            "speed": "rapid",
            "timestamp": 2_000_000_001,
        ])

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    @MainActor
    func testLateServerEntryReconsidersNewerOrphanGameStart() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let reconciliationFinished = expectation(
            description: "Authenticated replay finished before game start"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciliationFinished], timeout: 1)
        socket.deliver(name: "notification", data: [
            "id": "orphan-start-before-entry",
            "type": "gameStarted",
            "game_id": 929,
            "speed": "rapid",
            "timestamp": 2_000_000_000,
        ])
        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "entry-after-current-start")
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_999_999_900
            )
        )

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    @MainActor
    func testLateServerEntryIgnoresOlderAndCompletedOrphanStarts() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let reconciliationFinished = expectation(
            description: "Authenticated replay finished before orphan events"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciliationFinished], timeout: 1)
        socket.deliver(name: "notification", data: [
            "id": "old-orphan-start-before-entry",
            "type": "gameStarted",
            "game_id": 930,
            "speed": "rapid",
            "timestamp": 1_900_000_000,
        ])
        socket.deliver(name: "notification", data: [
            "id": "completed-orphan-start-before-entry",
            "type": "gameStarted",
            "game_id": 931,
            "speed": "rapid",
            "timestamp": 2_000_000_000,
        ])
        socket.deliver(name: "notification", data: [
            "id": "completed-orphan-end-before-entry",
            "type": "gameEnded",
            "game_id": 931,
            "timestamp": 2_000_000_001,
        ])

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "entry-after-old-and-completed-starts")
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_950_000_000
            )
        )

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry?.uuid, liveEntry.uuid)
    }

    @MainActor
    func testReconnectReplaysHandledOrphanBeforeRestoredEntry() async throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01
        )
        let firstReconciliationFinished = expectation(
            description: "Initial authenticated replay finished"
        )
        let firstCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in firstReconciliationFinished.fulfill() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [firstReconciliationFinished], timeout: 1)
        firstCancellable.cancel()

        let notification: [String: Any] = [
            "id": "orphan-replayed-after-reconnect",
            "type": "gameStarted",
            "game_id": 932,
            "speed": "rapid",
            "timestamp": 2_000_000_000,
        ]
        socket.deliver(name: "notification", data: notification)
        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )

        socket.deliver(name: "surround/socketClosed")
        let secondReconciliationFinished = expectation(
            description: "Reconnect replay correlated restored entry"
        )
        let secondCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in secondReconciliationFinished.fulfill() }
        defer { secondCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "notification", data: notification)
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "entry-restored-after-orphan-replay")
        socket.deliver(
            name: "automatch/entry",
            data: inboundAutomatchPayload(
                liveEntry,
                creationTimestamp: 1_999_999_900
            )
        )

        await fulfillment(of: [secondReconciliationFinished], timeout: 1)

        let cancellations = socket.emissions.filter {
            $0.command == "automatch/cancel"
        }
        XCTAssertEqual(cancellations.count, 1)
        XCTAssertEqual(
            (try XCTUnwrap(cancellations.first?.data as? [String: Any]))["uuid"]
                as? String,
            liveEntry.uuid
        )
    }

    @MainActor
    func testFreshPongReconsidersInconclusiveStartForLocalSearch() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            automatchConfirmationTimeout: 60,
            currentTime: 2_000_000_120
        )
        let reconciliationFinished = expectation(
            description: "Authenticated replay finished before local search"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciliationFinished], timeout: 1)

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .rapid,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "local-search-before-first-pong")
        XCTAssertTrue(service.findAutomatch(entry: liveEntry))
        socket.deliver(name: "notification", data: [
            "id": "current-start-before-first-pong",
            "type": "gameStarted",
            "game_id": 933,
            "speed": "rapid",
            "timestamp": 2_000_000_001,
        ])
        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )

        socket.deliver(name: "net/pong", data: [
            "client": 2_000_000_120_000 as NSNumber,
            "server": 2_000_000_000_000 as NSNumber,
        ])

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    @MainActor
    func testFreshPongUsesRecencyForTimestampLessRestoredEntry() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 2_000_000_120
        )
        let reconciliationFinished = expectation(
            description: "Authenticated replay finished before restored entry"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciliationFinished], timeout: 1)

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "restored-search-before-first-pong")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)
        socket.deliver(name: "notification", data: [
            "id": "current-start-for-timestampless-restored-entry",
            "type": "gameStarted",
            "game_id": 934,
            "speed": "rapid",
            "timestamp": 2_000_000_001,
        ])
        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )

        socket.deliver(name: "net/pong", data: [
            "client": 2_000_000_120_000 as NSNumber,
            "server": 2_000_000_000_000 as NSNumber,
        ])

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    @MainActor
    func testJSONNumberOneTimestampIsNotRejectedAsBoolean() async throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 1
        )
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .blitz,
            system: .fischer
        ).makeAutomatchEntry(uuid: "numeric-one-timestamp-search")
        let reconciliationFinished = expectation(
            description: "Numeric-one timestamp replay finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(
            name: "active_game",
            data: makeShortGameData(id: 2, phase: "play", timePerMove: 60)
        )
        socket.deliver(
            name: "notification",
            data: try jsonDictionary(
                #"{"id":"numeric-one-time","type":"gameStarted","game_id":2,"speed":"blitz","timestamp":1}"#
            )
        )
        var entryPayload = liveEntry.jsonObject
        // Keep this deliberately in seconds: values this close to the epoch
        // are ambiguous with the server's usual millisecond wire form, while
        // this fixture specifically exercises JSON NSNumber(1) vs Bool.
        entryPayload["timestamp"] = 0.5 as NSNumber
        socket.deliver(name: "automatch/entry", data: entryPayload)

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    @MainActor
    func testJSONBooleanTimestampIsRejected() async throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 1
        )
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .blitz,
            system: .fischer
        ).makeAutomatchEntry(uuid: "boolean-timestamp-search")
        let reconciliationFinished = expectation(
            description: "Boolean timestamp replay finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(
            name: "active_game",
            data: makeShortGameData(id: 2, phase: "play", timePerMove: 60)
        )
        socket.deliver(
            name: "notification",
            data: try jsonDictionary(
                #"{"id":"boolean-time","type":"gameStarted","game_id":2,"speed":"blitz","timestamp":true}"#
            )
        )
        var entryPayload = liveEntry.jsonObject
        entryPayload["timestamp"] = 0.5 as NSNumber
        socket.deliver(name: "automatch/entry", data: entryPayload)

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
    }

    @MainActor
    func testJSONNumberOneGameIDCorrelatesCompletion() async throws {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 2
        )
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "numeric-one-game-id-search")
        let reconciliationFinished = expectation(
            description: "Numeric-one game completion replay finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(name: "net/pong", data: [
            "client": 2_000 as NSNumber,
            "server": 2_000 as NSNumber,
        ])
        socket.deliver(
            name: "notification",
            data: try jsonDictionary(
                #"{"id":"numeric-one-game-start","type":"gameStarted","game_id":1,"speed":"rapid","timestamp":2}"#
            )
        )
        socket.deliver(
            name: "notification",
            data: try jsonDictionary(
                #"{"id":"numeric-one-game-end","type":"gameEnded","game_id":1,"timestamp":2}"#
            )
        )
        var entryPayload = liveEntry.jsonObject
        entryPayload["timestamp"] = 1 as NSNumber
        socket.deliver(name: "automatch/entry", data: entryPayload)

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
    }

    @MainActor
    func testJSONBooleanGameIDDoesNotCorrelateCompletionForGameOne()
        async throws
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 2
        )
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "boolean-game-id-search")
        let reconciliationFinished = expectation(
            description: "Boolean game ID completion replay finished"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        socket.deliver(name: "surround/socketAuthenticated")
        socket.deliver(
            name: "notification",
            data: try jsonDictionary(
                #"{"id":"numeric-game-start-before-boolean-end","type":"gameStarted","game_id":1,"speed":"rapid","timestamp":2}"#
            )
        )
        socket.deliver(
            name: "notification",
            data: try jsonDictionary(
                #"{"id":"boolean-game-end","type":"gameEnded","game_id":true,"timestamp":2}"#
            )
        )
        var entryPayload = liveEntry.jsonObject
        entryPayload["timestamp"] = 1 as NSNumber
        socket.deliver(name: "automatch/entry", data: entryPayload)

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    func testPositiveIntegerRejectsJSONBridgeAndOverflowEdges() throws {
        let service = makeService(socket: FakeWebsocket())
        let values = try jsonDictionary(
            #"{"one":1,"zero":0,"max":9223372036854775807,"overflow":9223372036854775808,"fraction":1.5,"boolean":true}"#
        )

        XCTAssertEqual(service.positiveInteger(values["one"]), 1)
        XCTAssertNil(service.positiveInteger(values["zero"]))
        XCTAssertEqual(service.positiveInteger(values["max"]), Int.max)
        XCTAssertNil(service.positiveInteger(values["overflow"]))
        XCTAssertNil(service.positiveInteger(values["fraction"]))
        XCTAssertNil(service.positiveInteger(values["boolean"]))
    }

    func testCorrespondenceGameStartedNotificationDoesNotCancelLiveAutomatch() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .blitz,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "live-search-kept-for-correspondence")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)

        socket.deliver(
            name: "notification",
            data: [
                "id": "game-started-903",
                "type": "gameStarted",
                "game_id": 903,
                "speed": "correspondence",
            ]
        )

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry, liveEntry)
    }

    func testActiveGameReplayDoesNotCancelLiveAutomatch() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "live-search-during-reconnect")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)

        socket.deliver(
            name: "active_game",
            data: makeShortGameData(
                id: 905,
                phase: "play",
                timePerMove: 60
            )
        )

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry, liveEntry)
        XCTAssertNotNil(service.activeGames[905])
    }

    func testAutomatchStartBeforeGameStartedNotificationDoesNotCancelAgain() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "automatch-starts-first")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)
        socket.deliver(name: "automatch/start", data: [
            "uuid": liveEntry.uuid,
            "game_id": 906,
        ])

        socket.deliver(name: "notification", data: [
            "id": "game-started-906",
            "type": "gameStarted",
            "game_id": 906,
            "speed": "rapid",
        ])

        XCTAssertTrue(
            socket.emissions.allSatisfy { $0.command != "automatch/cancel" }
        )
        XCTAssertNil(service.activeLiveAutomatchEntry)
    }

    func testReplayedGameStartedNotificationDoesNotCancelNewerAutomatch() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let firstEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .blitz,
            system: .fischer
        ).makeAutomatchEntry(uuid: "search-before-notification")
        let newerEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "search-after-notification")
        let notification: [String: Any] = [
            "id": "replayed-game-started",
            "type": "gameStarted",
            "game_id": 907,
            "speed": "rapid",
        ]

        socket.deliver(name: "automatch/entry", data: firstEntry.jsonObject)
        socket.deliver(name: "notification", data: notification)
        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
        socket.deliver(name: "automatch/cancel", data: [
            "uuid": firstEntry.uuid,
        ])
        socket.deliver(name: "automatch/entry", data: newerEntry.jsonObject)

        socket.deliver(name: "notification", data: notification)

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
        XCTAssertEqual(service.activeLiveAutomatchEntry, newerEntry)
    }

    func testFindAutomatchWaitsForReconnectReconciliation() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let entry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "premature-live-entry")

        socket.deliver(name: "surround/socketAuthenticated")
        XCTAssertTrue(service.isReconcilingAutomatches)
        XCTAssertEqual(socket.emissions.last?.command, "automatch/list")
        XCTAssertTrue(
            (socket.emissions.last?.data as? [String: Any])?.isEmpty
                == true
        )
        let emissionCount = socket.emissions.count

        XCTAssertFalse(service.findAutomatch(entry: entry))
        XCTAssertEqual(socket.emissions.count, emissionCount)
        XCTAssertTrue(service.autoMatchEntryById.isEmpty)
    }

    func testAnonymousAuthenticationRequestsAutomatchListExactlyOnce() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)

        XCTAssertNil(socket.authenticationConfigProvider())

        socket.deliver(name: "surround/socketAuthenticated")

        XCTAssertTrue(service.isReconcilingAutomatches)
        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/list" }.count,
            1
        )
    }

    @MainActor
    func testPongBeforeDelayedAnonymousAuthenticationRemainsFresh()
        async
    {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            currentTime: 2_000_000_120
        )
        let reconciliationFinished = expectation(
            description: "Delayed anonymous authentication reconciled"
        )
        let reconciliationCancellable = service.$isReconcilingAutomatches
            .dropFirst()
            .first { !$0 }
            .sink { _ in reconciliationFinished.fulfill() }
        defer { reconciliationCancellable.cancel() }

        XCTAssertNil(socket.authenticationConfigProvider())
        socket.openSocket()
        socket.deliver(name: "net/pong", data: [
            "client": 2_000_000_120_000 as NSNumber,
            "server": 2_000_000_000_000 as NSNumber,
        ])
        socket.markAuthenticated()

        await fulfillment(of: [reconciliationFinished], timeout: 1)

        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "restored-after-delayed-anonymous-auth")
        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)
        socket.deliver(name: "notification", data: [
            "id": "current-start-after-delayed-anonymous-auth",
            "type": "gameStarted",
            "game_id": 927,
            "speed": "rapid",
            "timestamp": 2_000_000_000,
        ])

        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/cancel" }.count,
            1
        )
    }

    func testAutomatchLifecycleRemovesIndividualAndAllSearches() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        var lifecycleEvents = [OGSAutomatchLifecycleEvent.Kind]()
        let lifecycleCancellable = service.automatchLifecycleEvents.sink {
            lifecycleEvents.append($0.kind)
        }
        defer { lifecycleCancellable.cancel() }
        let liveEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "live-entry")
        let firstCorrespondenceEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .correspondence,
            system: .fischer
        ).makeAutomatchEntry(uuid: "correspondence-entry-1")
        let secondCorrespondenceEntry = OGSQuickMatchDraft(
            mode: .flexible,
            boardSize: 19,
            speed: .correspondence,
            system: .fischer
        ).makeAutomatchEntry(uuid: "correspondence-entry-2")

        for entry in [
            liveEntry,
            firstCorrespondenceEntry,
            secondCorrespondenceEntry,
        ] {
            socket.deliver(name: "automatch/entry", data: entry.jsonObject)
        }
        XCTAssertEqual(service.autoMatchEntryById.count, 3)

        socket.deliver(name: "automatch/start", data: [
            "uuid": liveEntry.uuid,
            "game_id": 123,
        ])
        XCTAssertNil(service.autoMatchEntryById[liveEntry.uuid])
        XCTAssertEqual(
            lifecycleEvents.last,
            .started(
                uuid: liveEntry.uuid,
                gameID: 123,
                requestedLocally: false
            )
        )

        socket.deliver(name: "automatch/cancel", data: [
            "uuid": firstCorrespondenceEntry.uuid,
        ])
        XCTAssertNil(
            service.autoMatchEntryById[firstCorrespondenceEntry.uuid]
        )
        XCTAssertNotNil(
            service.autoMatchEntryById[secondCorrespondenceEntry.uuid]
        )
        XCTAssertEqual(
            lifecycleEvents.last,
            .cancelled(
                uuid: firstCorrespondenceEntry.uuid,
                removedCount: 1
            )
        )

        socket.deliver(name: "automatch/cancel", data: [
            "uuid": "unknown-entry",
        ])
        XCTAssertEqual(
            lifecycleEvents.last,
            .cancelled(uuid: "unknown-entry", removedCount: 0)
        )

        socket.deliver(name: "automatch/entry", data: liveEntry.jsonObject)
        XCTAssertEqual(service.autoMatchEntryById.count, 2)
        socket.deliver(name: "automatch/cancel", data: [
            "uuid": NSNull(),
        ])

        XCTAssertTrue(service.autoMatchEntryById.isEmpty)
        XCTAssertEqual(
            lifecycleEvents.last,
            .cancelled(uuid: nil, removedCount: 2)
        )
    }

    func testAutomatchListReplayRestoresEntriesAfterAuthentication() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let entry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .live,
            system: .byoyomi
        ).makeAutomatchEntry(uuid: "replayed-entry")

        socket.deliver(name: "automatch/entry", data: entry.jsonObject)
        XCTAssertNotNil(service.autoMatchEntryById[entry.uuid])

        socket.deliver(name: "surround/socketAuthenticated")
        XCTAssertTrue(service.isReconcilingAutomatches)
        XCTAssertEqual(service.autoMatchEntryById[entry.uuid], entry)
        XCTAssertEqual(socket.emissions.last?.command, "automatch/list")
        XCTAssertTrue(
            (socket.emissions.last?.data as? [String: Any])?.isEmpty
                == true
        )

        socket.deliver(name: "automatch/entry", data: entry.jsonObject)
        XCTAssertNotNil(service.autoMatchEntryById[entry.uuid])
    }

    @MainActor
    func testAutomatchReconciliationRemovesAnEntryMissingFromReplay() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            automatchConfirmationTimeout: 60
        )
        var lifecycleEvents = [OGSAutomatchLifecycleEvent.Kind]()
        let reconciled = expectation(
            description: "Missing automatch entry reconciled"
        )
        let lifecycleCancellable = service.automatchLifecycleEvents.sink {
            lifecycleEvents.append($0.kind)
            if $0.kind == .notFoundAfterReconciliation(
                uuid: "missing-replayed-entry"
            ) {
                reconciled.fulfill()
            }
        }
        defer { lifecycleCancellable.cancel() }
        let entry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .live,
            system: .fischer
        ).makeAutomatchEntry(uuid: "missing-replayed-entry")

        socket.deliver(name: "automatch/entry", data: entry.jsonObject)
        socket.deliver(name: "surround/socketAuthenticated")
        await fulfillment(of: [reconciled], timeout: 1)

        XCTAssertNil(service.autoMatchEntryById[entry.uuid])
        XCTAssertFalse(service.isReconcilingAutomatches)
        XCTAssertEqual(
            lifecycleEvents.last,
            .notFoundAfterReconciliation(uuid: entry.uuid)
        )
    }

    @MainActor
    func testUnconfirmedOutboundAutomatchReconcilesInsteadOfStayingForever() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            automatchConfirmationTimeout: 0.01
        )
        var lifecycleEvents = [OGSAutomatchLifecycleEvent.Kind]()
        let reconciled = expectation(
            description: "Unconfirmed outbound automatch reconciled"
        )
        let lifecycleCancellable = service.automatchLifecycleEvents.sink {
            lifecycleEvents.append($0.kind)
            if $0.kind == .notFoundAfterReconciliation(
                uuid: "unconfirmed-outbound-entry"
            ) {
                reconciled.fulfill()
            }
        }
        defer { lifecycleCancellable.cancel() }
        let entry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .rapid,
            system: .fischer
        ).makeAutomatchEntry(uuid: "unconfirmed-outbound-entry")

        XCTAssertTrue(service.findAutomatch(entry: entry))
        XCTAssertNotNil(service.autoMatchEntryById[entry.uuid])
        await fulfillment(of: [reconciled], timeout: 1)

        XCTAssertNil(service.autoMatchEntryById[entry.uuid])
        XCTAssertTrue(
            socket.emissions.contains {
                $0.command == "automatch/list"
                    && ($0.data as? [String: Any])?.isEmpty == true
            }
        )
        XCTAssertEqual(
            lifecycleEvents.last,
            .notFoundAfterReconciliation(uuid: entry.uuid)
        )
    }

    @MainActor
    func testSubmissionCompletesAfterDisconnectAndMissingReconnectReplay() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            automatchConfirmationTimeout: 60
        )
        let entry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .correspondence,
            system: .fischer
        ).makeAutomatchEntry(uuid: "interrupted-correspondence-submission")
        var submission = QuickMatchSubmissionState()
        let reconciled = expectation(description: "Submission released after reconnect")
        let lifecycleCancellable = service.automatchLifecycleEvents.sink {
            submission.handle($0.kind)
            if $0.kind == .notFoundAfterReconciliation(uuid: entry.uuid) {
                reconciled.fulfill()
            }
        }
        defer { lifecycleCancellable.cancel() }

        XCTAssertTrue(submission.begin(entryIDs: [entry.uuid]))
        XCTAssertTrue(service.findAutomatch(entry: entry))
        XCTAssertTrue(submission.isSubmitting)
        socket.dropSocket()
        service.handleAutomatchConfirmationTimeout(for: entry.uuid)
        XCTAssertTrue(submission.isSubmitting)
        XCTAssertFalse(submission.begin(entryIDs: ["accidental-retry"]))

        socket.openSocket(authenticate: true)
        await fulfillment(of: [reconciled], timeout: 1)

        XCTAssertFalse(submission.isSubmitting)
        XCTAssertNil(service.autoMatchEntryById[entry.uuid])
        XCTAssertTrue(submission.begin(entryIDs: ["new-attempt"]))
    }

    func testConfirmedRequestTimerCannotReconcileNewerRequest() {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 60,
            automatchConfirmationTimeout: 60
        )
        let confirmedEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .correspondence,
            system: .fischer
        ).makeAutomatchEntry(uuid: "confirmed-request-a")
        let newerEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 13,
            speed: .correspondence,
            system: .fischer
        ).makeAutomatchEntry(uuid: "unconfirmed-request-b")

        XCTAssertTrue(service.findAutomatch(entry: confirmedEntry))
        socket.deliver(
            name: "automatch/entry",
            data: confirmedEntry.jsonObject
        )
        XCTAssertTrue(service.findAutomatch(entry: newerEntry))
        let emissionCount = socket.emissions.count

        service.handleAutomatchConfirmationTimeout(for: confirmedEntry.uuid)

        XCTAssertEqual(socket.emissions.count, emissionCount)
        XCTAssertFalse(service.isReconcilingAutomatches)
        XCTAssertEqual(service.autoMatchEntryById[newerEntry.uuid], newerEntry)

        service.handleAutomatchConfirmationTimeout(for: newerEntry.uuid)

        XCTAssertTrue(service.isReconcilingAutomatches)
        XCTAssertEqual(socket.emissions.last?.command, "automatch/list")
    }

    @MainActor
    func testExpiredConfirmationWaitsForActiveReconciliation() async {
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            automatchReconciliationTimeout: 0.01,
            automatchConfirmationTimeout: 60
        )
        let firstEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 9,
            speed: .correspondence,
            system: .fischer
        ).makeAutomatchEntry(uuid: "first-expired-request")
        let queuedEntry = OGSQuickMatchDraft(
            mode: .exact,
            boardSize: 19,
            speed: .correspondence,
            system: .fischer
        ).makeAutomatchEntry(uuid: "queued-expired-request")
        let queuedReconciled = expectation(
            description: "Queued automatch reconciliation completed"
        )
        let lifecycleCancellable = service.automatchLifecycleEvents.sink {
            if $0.kind == .notFoundAfterReconciliation(
                uuid: queuedEntry.uuid
            ) {
                queuedReconciled.fulfill()
            }
        }
        defer { lifecycleCancellable.cancel() }

        XCTAssertTrue(service.findAutomatch(entry: firstEntry))
        XCTAssertTrue(service.findAutomatch(entry: queuedEntry))
        service.handleAutomatchConfirmationTimeout(for: firstEntry.uuid)
        XCTAssertTrue(service.isReconcilingAutomatches)
        service.handleAutomatchConfirmationTimeout(for: queuedEntry.uuid)

        await fulfillment(of: [queuedReconciled], timeout: 1)

        XCTAssertNil(service.autoMatchEntryById[queuedEntry.uuid])
        XCTAssertEqual(
            socket.emissions.filter { $0.command == "automatch/list" }.count,
            2
        )
    }

    func testDegradedInboundAutomatchEntryRemainsCancellable() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let uuid = "future-automatch-id"

        socket.deliver(name: "automatch/entry", data: [
            "uuid": uuid,
            "size_speed_options": [
                ["size": "9x9", "speed": "hyper", "system": "canadian"],
            ],
            "rules": ["condition": "optional", "value": "future-rules"],
            "handicap": "future-handicap-shape",
        ])

        let entry = try XCTUnwrap(service.autoMatchEntryById[uuid])
        XCTAssertEqual(entry.uuid, uuid)
        XCTAssertTrue(entry.sizeSpeedOptions.isEmpty)

        XCTAssertTrue(service.cancelAutomatch(entry: entry))

        let emission = try XCTUnwrap(socket.emissions.last)
        XCTAssertEqual(emission.command, "automatch/cancel")
        let payload = try XCTUnwrap(emission.data as? [String: String])
        XCTAssertEqual(payload, ["uuid": uuid])
    }

    func testAvailableAutomatchParserKeepsOnlyStrictKnownOptions() throws {
        let entry = try XCTUnwrap(OGSAutomatchAvailableEntry([
            "uuid": "available-id",
            "player": [
                "id": 42,
                "bounded_rank": 20.5,
            ],
            "preferences": [
                "lower_rank_diff": 2,
                "upper_rank_diff": 4,
                "size_speed_options": [
                    [
                        "size": "9x9",
                        "speed": "rapid",
                        "system": "fischer",
                    ],
                    [
                        "size": "9x9",
                        "speed": "rapid",
                        "system": "fischer",
                    ],
                    [
                        "size": "13x13",
                        "speed": "rapid",
                        "system": "future-clock",
                    ],
                    [
                        "size": "19x19",
                        "speed": "live",
                    ],
                ],
            ],
        ]))

        XCTAssertEqual(entry.uuid, "available-id")
        XCTAssertEqual(entry.playerID, 42)
        XCTAssertEqual(entry.playerBoundedRank, 20.5)
        XCTAssertEqual(entry.lowerRankDifference, 2)
        XCTAssertEqual(entry.upperRankDifference, 4)
        XCTAssertEqual(
            entry.sizeSpeedOptions,
            [
                OGSAutomatchSizeSpeedOption(
                    size: 9,
                    speed: .rapid,
                    system: .fischer
                ),
            ]
        )

        let degraded = try XCTUnwrap(
            OGSAutomatchAvailableEntry(["uuid": "degraded-id"])
        )
        XCTAssertTrue(degraded.sizeSpeedOptions.isEmpty)
        XCTAssertNil(degraded.playerID)
        XCTAssertNil(degraded.playerBoundedRank)
        XCTAssertNil(degraded.lowerRankDifference)
        XCTAssertNil(degraded.upperRankDifference)
    }

    func testAvailableAutomatchParserRejectsUnsafeNumericCoercions() throws {
        let entry = try XCTUnwrap(OGSAutomatchAvailableEntry([
            "uuid": "strict-numbers",
            "player": [
                "id": true,
                "bounded_rank": Double.infinity,
            ],
            "preferences": [
                "lower_rank_diff": 1.5,
                "upper_rank_diff": -1,
                "size_speed_options": [],
            ],
        ]))

        XCTAssertNil(entry.playerID)
        XCTAssertNil(entry.playerBoundedRank)
        XCTAssertNil(entry.lowerRankDifference)
        XCTAssertNil(entry.upperRankDifference)
    }

    func testActivityParsersDistinguishJSONNumbersFromBooleans() throws {
        let availabilityObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(#"""
            {
              "uuid": "json-numbers",
              "player": { "id": 1, "bounded_rank": 20 },
              "preferences": {
                "lower_rank_diff": 0,
                "upper_rank_diff": 1,
                "size_speed_options": [
                  { "size": "9x9", "speed": "rapid", "system": "fischer" }
                ]
              }
            }
            """#.utf8)) as? [String: Any]
        )
        let entry = try XCTUnwrap(
            OGSAutomatchAvailableEntry(availabilityObject)
        )
        XCTAssertEqual(entry.playerID, 1)
        XCTAssertEqual(entry.playerBoundedRank, 20)
        XCTAssertEqual(entry.lowerRankDifference, 0)
        XCTAssertEqual(entry.upperRankDifference, 1)

        let statsObject = try JSONSerialization.jsonObject(with: Data(#"""
        {
          "9x9": {
            "rapid": { "fischer": 1, "byoyomi": 0 },
            "live": { "fischer": true }
          }
        }
        """#.utf8))
        let stats = try XCTUnwrap(
            OGSQuickMatchPopularityStats(jsonObject: statsObject)
        )
        XCTAssertEqual(stats.total(boardSize: 9), 1)
        XCTAssertEqual(stats.realtimeTotal(boardSize: 9), 1)
        XCTAssertEqual(
            stats.count(
                boardSize: 9,
                speed: .rapid,
                system: .fischer
            ),
            1
        )
    }

    func testQuickMatchPopularityUsesOfficialStrictThresholds() throws {
        let boundaryStats = try XCTUnwrap(
            OGSQuickMatchPopularityStats(jsonObject: [
                "9x9": ["rapid": ["fischer": 33]],
                "13x13": ["rapid": ["fischer": 33]],
                "19x19": ["rapid": ["fischer": 34]],
            ])
        )
        let aboveBoundaryStats = try XCTUnwrap(
            OGSQuickMatchPopularityStats(jsonObject: [
                "9x9": ["rapid": ["fischer": 331]],
                "13x13": ["rapid": ["fischer": 334]],
                "19x19": ["rapid": ["fischer": 335]],
            ])
        )

        XCTAssertEqual(
            activitySnapshot(popularity: boundaryStats)
                .status(forBoardSize: 9),
            .none
        )
        XCTAssertEqual(
            activitySnapshot(popularity: aboveBoundaryStats)
                .status(forBoardSize: 9),
            .popular
        )

        let clockBoundaryStats = try XCTUnwrap(
            OGSQuickMatchPopularityStats(jsonObject: [
                "9x9": [
                    "rapid": ["fischer": 2, "byoyomi": 2],
                    "live": ["fischer": 3, "byoyomi": 3],
                ],
            ])
        )
        let clockAboveBoundaryStats = try XCTUnwrap(
            OGSQuickMatchPopularityStats(jsonObject: [
                "9x9": [
                    "rapid": ["fischer": 3, "byoyomi": 2],
                    "live": ["fischer": 3, "byoyomi": 3],
                ],
            ])
        )

        XCTAssertEqual(
            activitySnapshot(popularity: clockBoundaryStats).status(
                for: .rapid,
                system: .fischer,
                boardSizes: [9]
            ),
            .none
        )
        XCTAssertEqual(
            activitySnapshot(popularity: clockAboveBoundaryStats).status(
                for: .rapid,
                system: .fischer,
                boardSizes: [9]
            ),
            .popular
        )
    }

    func testPopularityRankQueryPreservesTheUsersFractionalRank() {
        XCTAssertEqual(
            OGSQuickMatchPopularityStats.rankQueryParameter(
                userRank: 28.25,
                lowerRankDifference: 2,
                upperRankDifference: 1
            ),
            "26.25,27.25,28.25,29.25"
        )
        XCTAssertNil(
            OGSQuickMatchPopularityStats.rankQueryParameter(
                userRank: 28.25,
                lowerRankDifference: 10,
                upperRankDifference: 1
            )
        )
        XCTAssertEqual(
            OGSQuickMatchPopularityStats.rankQueryParameter(
                userRank: 28,
                lowerRankDifference: 2,
                upperRankDifference: 1
            ),
            "26,27,28,29"
        )
    }

    func testPopularityParserRejectsOverflowingServerTotals() {
        XCTAssertNil(
            OGSQuickMatchPopularityStats(jsonObject: [
                "9x9": [
                    "rapid": [
                        "fischer": Int.max,
                        "byoyomi": 1,
                    ],
                ],
            ])
        )
        XCTAssertNil(
            OGSQuickMatchPopularityStats(jsonObject: [
                "9x9": [
                    "rapid": ["fischer": Int.max],
                    "live": ["byoyomi": 1],
                ],
            ])
        )
        XCTAssertNil(
            OGSQuickMatchPopularityStats(jsonObject: [
                "9x9": ["future-speed": ["future-system": Int.max]],
                "13x13": ["rapid": ["fischer": 1]],
            ])
        )
    }

    func testPopularityParserIsTolerantWithoutChangingDenominators() throws {
        XCTAssertNil(OGSQuickMatchPopularityStats(jsonObject: "future-shape"))
        let empty = try XCTUnwrap(
            OGSQuickMatchPopularityStats(jsonObject: [:])
        )
        XCTAssertEqual(empty.totalAcrossBoardSizes, 0)

        let stats = try XCTUnwrap(
            OGSQuickMatchPopularityStats(jsonObject: [
                "9x9": [
                    "rapid": [
                        "fischer": 3,
                        "byoyomi": true,
                    ],
                    "future-speed": [
                        "future-system": 100,
                    ],
                    "live": [
                        "fischer": -4,
                        "byoyomi": 2.5,
                    ],
                ],
            ])
        )

        XCTAssertEqual(stats.total(boardSize: 9), 103)
        XCTAssertEqual(stats.realtimeTotal(boardSize: 9), 3)
        XCTAssertEqual(
            stats.count(
                boardSize: 9,
                speed: .rapid,
                system: .fischer
            ),
            3
        )
    }

    func testQuickMatchActivityAppliesMutualRankFilters() throws {
        let cases: [(String, Int?, Double?, Int?, Int?, Bool)] = [
            ("self", 10, 20, 3, 3, false),
            ("lower-inclusive", 11, 17, 3, 3, true),
            ("upper-inclusive", 12, 22, 2, 3, true),
            ("below-range", 13, 16.9, 9, 9, false),
            ("above-range", 14, 22.1, 9, 9, false),
            ("peer-too-narrow-lower", 15, 22, 1, 9, false),
            ("peer-lower-inclusive", 16, 22, 2, 9, true),
            ("peer-too-narrow-upper", 17, 18, 9, 1, false),
            ("peer-upper-inclusive", 18, 18, 9, 2, true),
            ("missing-id", nil, 20, 3, 3, false),
            ("missing-rank", 19, nil, 3, 3, false),
            ("missing-lower", 20, 20, nil, 3, false),
            ("missing-upper", 21, 20, 3, nil, false),
        ]

        for (uuid, playerID, rank, lower, upper, expectedWaiting) in cases {
            let entry = try XCTUnwrap(
                availableEntry(
                    uuid: uuid,
                    playerID: playerID,
                    boundedRank: rank,
                    lowerRankDifference: lower,
                    upperRankDifference: upper
                )
            )
            let snapshot = activitySnapshot(availableEntries: [entry])
            XCTAssertEqual(
                snapshot.status(forBoardSize: 9),
                expectedWaiting ? .playersWaiting : .none,
                uuid
            )
        }
    }

    func testQuickMatchActivityPrecedenceMultipleAndCorrespondence() throws {
        let stats = try XCTUnwrap(
            OGSQuickMatchPopularityStats(jsonObject: [
                "9x9": ["rapid": ["fischer": 1, "byoyomi": 9]],
                "13x13": ["rapid": ["fischer": 1, "byoyomi": 9]],
                "19x19": ["rapid": ["fischer": 8, "byoyomi": 2]],
            ])
        )
        let waitingOn13 = try XCTUnwrap(
            availableEntry(
                uuid: "waiting-13",
                playerID: 11,
                boundedRank: 20,
                lowerRankDifference: 3,
                upperRankDifference: 3,
                options: [[
                    "size": "13x13",
                    "speed": "rapid",
                    "system": "fischer",
                ]]
            )
        )
        let snapshot = activitySnapshot(
            availableEntries: [waitingOn13],
            popularity: stats
        )

        XCTAssertEqual(
            snapshot.status(
                for: .rapid,
                system: .fischer,
                boardSizes: [9, 13]
            ),
            .playersWaiting
        )
        XCTAssertEqual(
            snapshot.status(
                for: .rapid,
                system: .fischer,
                boardSizes: [9]
            ),
            .none
        )
        XCTAssertEqual(
            snapshot.status(
                for: .rapid,
                system: .fischer,
                boardSizes: [19]
            ),
            .popular
        )
        XCTAssertEqual(
            snapshot.status(
                for: .rapid,
                system: .byoyomi,
                boardSizes: [13]
            ),
            .popular
        )
        XCTAssertEqual(
            snapshot.status(
                for: .correspondence,
                system: .fischer,
                boardSizes: [9, 13, 19]
            ),
            .popular
        )
    }

    func testAvailabilityEndsOnWindowClosureOrLossOfViewState() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let first = ChallengeScreenSubscription(.availability)
        let a = StackRouter(), b = StackRouter()
        first.appear(using: service, in: a)
        do {
            let second = ChallengeScreenSubscription(.availability)
            second.appear(using: service, in: b)
            second.appear(using: service, in: b)
            a.windowClosed()
            first.disappear()
            XCTAssertFalse(socket.emissions.contains { $0.command == "automatch/available/unsubscribe" })
            socket.dropSocket()
            socket.openSocket(authenticate: true)
            XCTAssertEqual(socket.emissions.filter { $0.command == "automatch/available/subscribe" }.count, 2)
            withExtendedLifetime(second) {}
        }
        drainMainQueue()
        b.windowClosed()
        XCTAssertEqual(socket.emissions.filter { $0.command == "automatch/available/unsubscribe" }.count, 1)
        socket.dropSocket()
        socket.openSocket(authenticate: true)
        XCTAssertEqual(socket.emissions.filter { $0.command == "automatch/available/subscribe" }.count, 2)
        withExtendedLifetime(service) {}
    }

    func testAutomatchAvailabilitySubscriptionReconnectsAndCleansUp() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let payload = availableEntryPayload(
            uuid: "available-live",
            playerID: 11,
            boundedRank: 20,
            lowerRankDifference: 3,
            upperRankDifference: 3
        )

        let first = UUID(), second = UUID()
        service.subscribeToAutomatchAvailability(for: first)
        service.subscribeToAutomatchAvailability(for: first)
        service.subscribeToAutomatchAvailability(for: second)
        XCTAssertEqual(socket.emissions.filter { $0.command == "automatch/available/subscribe" }.count, 1)
        XCTAssertEqual(
            socket.emissions.last?.command,
            "automatch/available/subscribe"
        )

        socket.deliver(name: "automatch/available/add", data: payload)
        XCTAssertNotNil(service.automatchAvailableEntryByID["available-live"])
        socket.deliver(
            name: "automatch/available/remove",
            data: "available-live"
        )
        XCTAssertNil(service.automatchAvailableEntryByID["available-live"])

        socket.deliver(name: "automatch/available/add", data: payload)
        socket.dropSocket()
        XCTAssertTrue(service.automatchAvailableEntryByID.isEmpty)
        socket.openSocket(authenticate: true)
        XCTAssertEqual(
            socket.emissions.filter {
                $0.command == "automatch/available/subscribe"
            }.count,
            2
        )

        socket.deliver(name: "automatch/available/add", data: payload)
        service.unsubscribeFromAutomatchAvailability(for: first)
        service.unsubscribeFromAutomatchAvailability(for: first)
        XCTAssertNotNil(service.automatchAvailableEntryByID["available-live"])
        XCTAssertFalse(socket.emissions.contains { $0.command == "automatch/available/unsubscribe" })
        service.unsubscribeFromAutomatchAvailability(for: second)
        XCTAssertEqual(
            socket.emissions.last?.command,
            "automatch/available/unsubscribe"
        )
        socket.deliver(name: "automatch/available/add", data: payload)
        XCTAssertTrue(service.automatchAvailableEntryByID.isEmpty)
    }

    func testGameCountSubscriptionAndUnsubscriptionUseTheGlobalChannel() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)

        service.subscribeToGameCount()
        XCTAssertEqual(
            socket.emissions.last?.command,
            "gamelist/count/subscribe"
        )
        XCTAssertEqual(
            (socket.emissions.last?.data as? [String: String])?["channel"],
            ""
        )

        service.unsubscribeFromGameCount()
        XCTAssertEqual(
            socket.emissions.last?.command,
            "gamelist/count/unsubscribe"
        )
        XCTAssertEqual(
            (socket.emissions.last?.data as? [String: String])?["channel"],
            ""
        )
    }

    func testQuickMatchPopularityRequestLifecycle() throws {
        let owner = UUID()
        QuickMatchStatsURLProtocol.reset()
        let monitor = QuickMatchStatsEventMonitor()
        let socket = FakeWebsocket()
        let service = makeService(
            socket: socket,
            urlProtocolClass: QuickMatchStatsURLProtocol.self,
            eventMonitors: [monitor]
        )
        service.subscribeToAutomatchAvailability(for: owner)

        // These are deadlines, not sleeps: normal completions return early.
        // Each completion travels roughly eight queue hops, one of them
        // Alamofire's .utility-QoS CompositeEventMonitor queue, which a
        // saturated CI runner starves while this thread spins in XCTWaiter.
        // Measured tail under 4x CPU oversubscription is ~12 seconds.
        let requestTimeout: TimeInterval = 30
        let normalRanks = "26,27,28,29"
        var publishedTotals = [Int]()
        let updates = service.$quickMatchPopularityByOwner.compactMap { $0[owner] }.removeDuplicates().sink {
            publishedTotals.append($0.totalAcrossBoardSizes)
        }
        defer { updates.cancel() }

        func waitForRequests(
            _ expectations: [XCTestExpectation],
            file: StaticString = #filePath,
            line: UInt = #line
        ) -> Bool {
            let result = XCTWaiter.wait(for: expectations, timeout: requestTimeout)
            XCTAssertEqual(
                result, .completed,
                "Waiting for: \(expectations.map(\.expectationDescription).joined(separator: ", "))",
                file: file, line: line
            )
            return result == .completed
        }

        func completion(
            _ description: String,
            ranks: String,
            cancelled: Bool = false
        ) -> XCTestExpectation {
            let completed = XCTestExpectation(description: description)
            monitor.observeCompletion(ranks: ranks) { response in
                if cancelled {
                    XCTAssertTrue(response.error?.isExplicitlyCancelledError == true)
                }
                completed.fulfill()
            }
            return completed
        }

        QuickMatchStatsURLProtocol.enqueue(.response(
            statusCode: 200,
            body: Data(#"{"9x9":{"rapid":{"fischer":4}}}"#.utf8)
        ), ranks: normalRanks)
        let validUpdate = completion("valid stats processed", ranks: normalRanks)
        service.refreshQuickMatchPopularityStats(
            for: owner,
            userRank: 28,
            lowerRankDifference: 2,
            upperRankDifference: 1
        )
        guard waitForRequests([validUpdate]) else { return }
        XCTAssertEqual(service.quickMatchPopularityStats(for: owner).totalAcrossBoardSizes, 4)
        XCTAssertEqual(publishedTotals, [4])

        let request = try XCTUnwrap(
            QuickMatchStatsURLProtocol.requestSnapshot().last
        )
        let components = try XCTUnwrap(
            URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
        )
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(components.path, "/termination-api/automatch-stats")
        XCTAssertEqual(
            components.queryItems?.first { $0.name == "ranks" }?.value,
            normalRanks
        )

        QuickMatchStatsURLProtocol.enqueue(.response(
            statusCode: 200,
            body: Data("{}".utf8)
        ), ranks: normalRanks)
        let emptyUpdate = completion("valid empty stats processed", ranks: normalRanks)
        service.refreshQuickMatchPopularityStats(
            for: owner,
            userRank: 28,
            lowerRankDifference: 2,
            upperRankDifference: 1
        )
        guard waitForRequests([emptyUpdate]) else { return }
        XCTAssertEqual(service.quickMatchPopularityStats(for: owner), .empty)
        XCTAssertEqual(publishedTotals, [4, 0])

        QuickMatchStatsURLProtocol.enqueue(.response(
            statusCode: 200,
            body: Data(#"{"13x13":{"rapid":{"fischer":7}}}"#.utf8)
        ), ranks: normalRanks)
        let replacementUpdate = completion("replacement stats processed", ranks: normalRanks)
        service.refreshQuickMatchPopularityStats(
            for: owner,
            userRank: 28,
            lowerRankDifference: 2,
            upperRankDifference: 1
        )
        guard waitForRequests([replacementUpdate]) else { return }
        XCTAssertEqual(service.quickMatchPopularityStats(for: owner).totalAcrossBoardSizes, 7)
        XCTAssertEqual(publishedTotals, [4, 0, 7])

        for (description, plan) in [
            ("malformed response processed", QuickMatchStatsURLProtocol.Plan.response(
                statusCode: 200,
                body: Data("[]".utf8)
            )),
            ("failed response processed", .failure(URLError(.timedOut))),
        ] {
            QuickMatchStatsURLProtocol.enqueue(plan, ranks: normalRanks)
            let processed = completion(description, ranks: normalRanks)
            service.refreshQuickMatchPopularityStats(
                for: owner,
                userRank: 28,
                lowerRankDifference: 2,
                upperRankDifference: 1
            )
            // Observe publications through the service callback, rather than
            // letting an inverted timeout pass before the response is handled.
            guard waitForRequests([processed]) else { return }
            XCTAssertEqual(publishedTotals, [4, 0, 7])
            XCTAssertEqual(service.quickMatchPopularityStats(for: owner).totalAcrossBoardSizes, 7)
        }

        let supersededRanks = "19,20,21"
        QuickMatchStatsURLProtocol.enqueue(.hold, ranks: supersededRanks)
        let firstStarted = XCTestExpectation(description: "superseded request started")
        QuickMatchStatsURLProtocol.observeNextRequest(ranks: supersededRanks) {
            firstStarted.fulfill()
        }
        let firstCompleted = completion(
            "superseded cancellation processed", ranks: supersededRanks, cancelled: true
        )
        service.refreshQuickMatchPopularityStats(
            for: owner,
            userRank: 20,
            lowerRankDifference: 1,
            upperRankDifference: 1
        )
        guard waitForRequests([firstStarted]) else { return }
        let firstStopped = XCTestExpectation(description: "superseded request stopped")
        QuickMatchStatsURLProtocol.observeNextStop(ranks: supersededRanks) {
            firstStopped.fulfill()
        }

        let supersedingRanks = "20,21,22"
        QuickMatchStatsURLProtocol.enqueue(.response(
            statusCode: 200,
            body: Data(#"{"19x19":{"rapid":{"fischer":9}}}"#.utf8)
        ), ranks: supersedingRanks)
        let supersedingUpdate = completion("newer response processed", ranks: supersedingRanks)
        service.refreshQuickMatchPopularityStats(
            for: owner,
            userRank: 21,
            lowerRankDifference: 1,
            upperRankDifference: 1
        )
        // Await both callbacks before checking that the cancelled predecessor
        // cannot overwrite the replacement. URLSession discards responses sent
        // through a URLProtocol after cancellation.
        guard waitForRequests([firstStopped, firstCompleted, supersedingUpdate]) else { return }
        XCTAssertEqual(publishedTotals, [4, 0, 7, 9])
        let other = UUID()
        service.subscribeToAutomatchAvailability(for: other)
        QuickMatchStatsURLProtocol.enqueue(.response(
            statusCode: 200,
            body: Data(#"{"9x9":{"rapid":{"fischer":3}}}"#.utf8)
        ), ranks: normalRanks)
        let secondForm = completion("independent rank range", ranks: normalRanks)
        service.refreshQuickMatchPopularityStats(
            for: other, userRank: 28, lowerRankDifference: 2, upperRankDifference: 1
        )
        guard waitForRequests([secondForm]) else { return }
        XCTAssertEqual(service.quickMatchPopularityStats(for: other).totalAcrossBoardSizes, 3)
        XCTAssertEqual(service.quickMatchPopularityStats(for: owner).totalAcrossBoardSizes, 9)
        service.unsubscribeFromAutomatchAvailability(for: other)
        XCTAssertEqual(service.quickMatchPopularityStats(for: other), .empty)
        XCTAssertEqual(service.quickMatchPopularityStats(for: owner).totalAcrossBoardSizes, 9)

        QuickMatchStatsURLProtocol.enqueue(.hold, ranks: normalRanks)
        let cancellationStarted = XCTestExpectation(description: "request before unsubscribe")
        QuickMatchStatsURLProtocol.observeNextRequest(ranks: normalRanks) {
            cancellationStarted.fulfill()
        }
        let unsubscribeCompleted = completion(
            "unsubscribe cancellation processed", ranks: normalRanks, cancelled: true
        )
        service.refreshQuickMatchPopularityStats(
            for: owner,
            userRank: 28,
            lowerRankDifference: 2,
            upperRankDifference: 1
        )
        guard waitForRequests([cancellationStarted]) else { return }
        let unsubscribeCancelled = XCTestExpectation(description: "unsubscribe cancels request")
        QuickMatchStatsURLProtocol.observeNextStop(ranks: normalRanks) {
            unsubscribeCancelled.fulfill()
        }
        service.unsubscribeFromAutomatchAvailability(for: owner)
        guard waitForRequests([unsubscribeCancelled, unsubscribeCompleted]) else { return }
        XCTAssertEqual(service.quickMatchPopularityStats(for: owner), .empty)

        service.subscribeToAutomatchAvailability(for: owner)
        QuickMatchStatsURLProtocol.enqueue(.hold, ranks: normalRanks)
        let accountRequestStarted = XCTestExpectation(description: "request before account switch")
        QuickMatchStatsURLProtocol.observeNextRequest(ranks: normalRanks) {
            accountRequestStarted.fulfill()
        }
        let accountSwitchCompleted = completion(
            "account switch cancellation processed", ranks: normalRanks, cancelled: true
        )
        service.refreshQuickMatchPopularityStats(
            for: owner,
            userRank: 28,
            lowerRankDifference: 2,
            upperRankDifference: 1
        )
        guard waitForRequests([accountRequestStarted]) else { return }
        let accountSwitchCancelled = XCTestExpectation(description: "account switch cancels request")
        QuickMatchStatsURLProtocol.observeNextStop(ranks: normalRanks) {
            accountSwitchCancelled.fulfill()
        }
        service.ogsUIConfig = try makeUIConfig(jwt: "new-account", userID: 2)
        guard waitForRequests([accountSwitchCancelled, accountSwitchCompleted]) else { return }
        XCTAssertEqual(service.quickMatchPopularityStats(for: owner), .empty)
    }

    func testSeekGraphSubscriptionWaitsForAuthenticationAndReconnects() {
        let socket = FakeWebsocket()
        socket.authenticated = false
        let service = makeService(socket: socket)
        service.user = OGSUser(username: "current", id: 1, rank: 25)

        service.subscribeToSeekGraph()
        XCTAssertFalse(
            socket.emissions.contains { $0.command == "seek_graph/connect" }
        )

        socket.markAuthenticated()
        XCTAssertEqual(
            socket.emissions.filter {
                $0.command == "seek_graph/connect"
            }.count,
            1
        )

        service.subscribeToSeekGraph()
        service.unsubscribeFromSeekGraphWhenDone()
        XCTAssertFalse(
            socket.emissions.contains {
                $0.command == "seek_graph/disconnect"
            }
        )

        socket.dropSocket()
        socket.openSocket(authenticate: true)
        XCTAssertEqual(
            socket.emissions.filter {
                $0.command == "seek_graph/connect"
            }.count,
            2
        )
        service.onSeekGraphEvent(data: [])

        service.unsubscribeFromSeekGraphWhenDone()
        XCTAssertEqual(
            socket.emissions.last?.command,
            "seek_graph/disconnect"
        )
    }

    func testChallengeTermsRejectMalformedKomiAndUnknownRulesInEveryFormat() throws {
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = JSONDecoder()
        json.keyDecodingStrategy = .convertFromSnakeCase
        func check<T: OGSChallenge>(_ type: T.Type, _ row: [String: Any],
                                    expected: Double?, valid: Bool) throws {
            let data = try JSONSerialization.data(withJSONObject: row)
            if valid {
                XCTAssertEqual(try decoder.decode(type, from: row).game.komi, expected)
                XCTAssertEqual(try json.decode(type, from: data).game.komi, expected)
            } else {
                XCTAssertThrowsError(try decoder.decode(type, from: row))
                XCTAssertThrowsError(try json.decode(type, from: data))
            }
        }

        let samples: [(Any?, String, Double?, Bool)] = [
            (nil, "aga", nil, true), (NSNull(), "japanese", nil, true),
            (5.5, "chinese", 5.5, true), ("-0.5", "nz", -0.5, true),
            (" 7 ", "ing", 7, true), ("", "aga", nil, false),
            ("invalid", "korean", nil, false), ("NaN", "aga", nil, false),
            ("-inf", "aga", nil, false), (6.5, "unrecognized", nil, false),
        ]
        for (komi, rules, expected, valid) in samples {
            var row = seekGraphChallengePayload(id: 5)
            row["komi"] = komi
            row["rules"] = rules
            try check(OGSSeekgraphChallenge.self, row, expected: expected, valid: valid)
            row["id"] = row["game_id"]
            var envelope: [String: Any] = ["id": 5, "game": row, "challenger_color": "automatic"]
            try check(OGSChallengeTemplate.self, envelope, expected: expected, valid: valid)
            let clock = try XCTUnwrap(row["time_control_parameters"])
            row["time_control_parameters"] = String(decoding: try JSONSerialization.data(withJSONObject: clock), as: UTF8.self)
            envelope["game"] = row
            try check(OGSDirectChallenge.self, envelope, expected: expected, valid: valid)
        }
    }

    func testAccountChangesClearBothDirectionsOfDirectChallengesImmediately() throws {
        let service = makeService(socket: FakeWebsocket())
        func direct(_ id: Int, from sender: Int, to recipient: Int) throws -> [String: Any] {
            var game = seekGraphChallengePayload(id: id, challengerID: sender)
            game["id"] = game["game_id"]
            let clock = try XCTUnwrap(game["time_control_parameters"])
            game["time_control_parameters"] = String(decoding: try JSONSerialization.data(withJSONObject: clock), as: UTF8.self)
            return ["id": id, "game": game, "challenger_color": "automatic",
                    "challenger": ["id": sender, "username": "sender"],
                    "challenged": ["id": recipient, "username": "recipient"]]
        }
        service.ogsUIConfig = try makeUIConfig(jwt: "original", userID: 1)
        service.user = OGSUser(username: "player", id: 1)
        let challenges = try [direct(11, from: 1, to: 3), direct(12, from: 3, to: 1)]
        service.processOverview(overview: ["challenges": challenges])
        service.ogsUIConfig = try makeUIConfig(jwt: "refresh", userID: 1)
        XCTAssertEqual(service.challengesSent.map(\.id), [11])
        XCTAssertEqual(service.challengesReceived.map(\.id), [12])
        service.ogsUIConfig = try makeUIConfig(jwt: "next", userID: 2)
        XCTAssertTrue(service.challengesSent.isEmpty)
        XCTAssertTrue(service.challengesReceived.isEmpty)
        XCTAssertEqual(service.waitingLiveGames, 0)

        service.processOverview(overview: ["challenges": challenges])
        XCTAssertFalse(service.challengesReceived.isEmpty)
        service.logout()
        XCTAssertTrue(service.challengesReceived.isEmpty)
        XCTAssertTrue(service.challengesSent.isEmpty)
    }

    func testSeekGraphReadsBothRankAndRengoStartFormats() throws {
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = JSONDecoder()
        json.keyDecodingStrategy = .convertFromSnakeCase
        var row = seekGraphChallengePayload(id: 1)
        row["rank"] = nil
        row["ranking"] = 38.25
        row["professional"] = true
        row["rengo"] = true
        func read() throws -> OGSSeekgraphChallenge {
            let value = try decoder.decode(OGSSeekgraphChallenge.self, from: row)
            let data = try JSONSerialization.data(withJSONObject: row)
            XCTAssertEqual(try json.decode(OGSSeekgraphChallenge.self, from: data), value)
            return value
        }
        row["rengo_auto_start"] = true
        let automatic = try read()
        XCTAssertEqual(automatic.challenger?.rank, 38.25)
        XCTAssertEqual(automatic.challenger?.professional, true)
        XCTAssertTrue(automatic.rengoAutoStartWithoutCount)
        XCTAssertNil(automatic.game.rengoAutoStart)

        row["rank"] = 21
        row["pro"] = 0
        row["rengo_auto_start"] = false
        let manual = try read()
        XCTAssertEqual(manual.challenger?.rank, 21)
        XCTAssertEqual(manual.challenger?.professional, false)
        XCTAssertFalse(manual.rengoAutoStartWithoutCount)
        row["rengo_auto_start"] = 6
        let six = try read()
        XCTAssertEqual(six.game.rengoAutoStart, 6)
        XCTAssertFalse(six.rengoAutoStartWithoutCount)
    }

    func testSeekGraphRetiresStartedOrUnreadableOffersWithoutDroppingOtherGames() {
        let service = makeService(socket: FakeWebsocket())
        service.user = OGSUser(username: "current", id: 1, rank: 25)
        service.subscribeToSeekGraph()
        var first = seekGraphChallengePayload(id: 10)
        var second = seekGraphChallengePayload(id: 11)
        second["rank"] = nil
        second["ranking"] = 26.75
        var team = seekGraphChallengePayload(id: 12, challengerID: 1)
        team["rengo"] = true
        team["rengo_participants"] = [1, 2]
        service.onSeekGraphEvent(data: [first, second, team, seekGraphChallengePayload(id: 13, challengerID: 1)])
        XCTAssertEqual(Set(service.eligibleOpenChallengeById.keys), [10, 11])
        XCTAssertNotNil(service.hostingRengoChallengeById[12])
        XCTAssertNotNil(service.participatingRengoChallengeById[12])
        XCTAssertNotNil(service.openChallengeSentById[13])

        first["rules"] = "unrecognized"
        let updates: [[String: Any]] = [
            first, ["challenge_id": 12, "game_started": true, "game_id": 1012],
            ["challenge_id": 13, "delete": true], seekGraphChallengePayload(id: 14),
        ]
        service.onSeekGraphEvent(data: updates)
        XCTAssertEqual(Set(service.eligibleOpenChallengeById.keys), [11, 14])
        XCTAssertTrue(service.hostingRengoChallengeById.isEmpty)
        XCTAssertTrue(service.participatingRengoChallengeById.isEmpty)
        XCTAssertTrue(service.openChallengeSentById.isEmpty)

        second["komi"] = "not a number"
        service.onSeekGraphEvent(data: [second, seekGraphChallengePayload(id: 10)])
        XCTAssertEqual(Set(service.eligibleOpenChallengeById.keys), [10, 14])
    }

    func testSeekGraphReplacementsKeepOnlyCurrentChallengeRoles() {
        let (service, _) = seekGraphHoldService()
        service.subscribeToSeekGraph()
        let mine = seekGraphChallengePayload(id: 10, challengerID: 1)
        var team = mine
        team["rengo"] = true
        team["rengo_participants"] = [1, 2]
        service.onSeekGraphEvent(data: [mine, team, seekGraphChallengePayload(id: 11)])
        XCTAssertTrue(service.openChallengeSentById.isEmpty)
        XCTAssertNotNil(service.hostingRengoChallengeById[10])
        XCTAssertNotNil(service.participatingRengoChallengeById[10])
        XCTAssertEqual(service.pendingRengoGames, 1, "A host who is playing counts once.")

        team["user_id"] = 2
        team["username"] = "player-2"
        service.onSeekGraphEvent(data: [team])
        XCTAssertTrue(service.hostingRengoChallengeById.isEmpty)
        XCTAssertNotNil(service.participatingRengoChallengeById[10])
        XCTAssertEqual(service.pendingRengoGames, 1)

        service.onSeekGraphEvent(data: [seekGraphChallengePayload(id: 10)])
        XCTAssertTrue(service.participatingRengoChallengeById.isEmpty)
        XCTAssertEqual(service.pendingRengoGames, 0)
        XCTAssertEqual(Set(service.eligibleOpenChallengeById.keys), [10, 11])
        service.unsubscribeFromSeekGraphWhenDone()
    }

    func testSeekGraphKeepsAHostedGameWithoutTeamMembershipUntilItEnds() {
        let (service, socket) = seekGraphHoldService()
        let send = SeekGraphSendHold(service: service)
        service.onSeekGraphEvent(data: [])
        send.challengeSent(id: 21, isOpen: true)
        var team = seekGraphChallengePayload(id: 21, challengerID: 1)
        team["rengo"] = true
        team["rengo_participants"] = [2, 3]
        service.onSeekGraphEvent(data: [team])
        drainMainQueue()
        XCTAssertFalse(send.isHeld)
        XCTAssertNotNil(service.hostingRengoChallengeById[21])
        XCTAssertTrue(service.participatingRengoChallengeById.isEmpty)
        XCTAssertEqual(service.pendingRengoGames, 1)
        XCTAssertEqual(seekGraphDisconnects(socket), 0)

        socket.dropSocket()
        socket.openSocket(authenticate: true)
        service.onSeekGraphEvent(data: [team])
        drainMainQueue()
        XCTAssertEqual(seekGraphConnects(socket), 2)
        XCTAssertEqual(service.pendingRengoGames, 1)

        let end: [String: Any] = ["challenge_id": 21, "game_started": true, "game_id": 1021]
        service.onSeekGraphEvent(data: [end])
        drainMainQueue()
        XCTAssertEqual(service.pendingRengoGames, 0)
        XCTAssertEqual(seekGraphDisconnects(socket), 1)
    }

    func testSeekGraphReconnectReplacesThePreviousSnapshot() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        service.user = OGSUser(username: "current", id: 1, rank: 25)

        service.subscribeToSeekGraph()
        service.onSeekGraphEvent(data: [seekGraphChallengePayload(id: 10)])
        XCTAssertNotNil(service.eligibleOpenChallengeById[10])

        socket.dropSocket()
        XCTAssertTrue(service.eligibleOpenChallengeById.isEmpty)

        socket.openSocket(authenticate: true)
        service.onSeekGraphEvent(data: [])
        XCTAssertTrue(service.eligibleOpenChallengeById.isEmpty)
        XCTAssertEqual(
            socket.emissions.filter { $0.command == "seek_graph/connect" }.count,
            2
        )
    }

    func testSeekGraphAccountSwitchClearsAccountOwnedSnapshot() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        service.ogsUIConfig = try makeUIConfig(jwt: "old", userID: 1)
        socket.openSocket(authenticate: true)
        service.user = OGSUser(username: "old", id: 1, rank: 25)
        service.subscribeToSeekGraph()
        service.onSeekGraphEvent(
            data: [seekGraphChallengePayload(id: 11, challengerID: 1)]
        )
        XCTAssertNotNil(service.openChallengeSentById[11])

        service.ogsUIConfig = try makeUIConfig(jwt: "new", userID: 2)

        XCTAssertTrue(service.openChallengeSentById.isEmpty)
        XCTAssertTrue(service.eligibleOpenChallengeById.isEmpty)
        socket.openSocket(authenticate: true)
        XCTAssertEqual(
            socket.emissions.filter { $0.command == "seek_graph/connect" }.count,
            2,
            "The visible screen keeps ownership, but the old account's request does not."
        )
    }

    // MARK: - Open live challenge keepalive

    /// Runs scheduled work only when the test advances it.
    private final class ManualScheduler: OGSWebsocketScheduling {
        private final class Cancellation: Cancellable {
            private var handler: (() -> Void)?
            init(_ handler: @escaping () -> Void) { self.handler = handler }
            func cancel() {
                handler?()
                handler = nil
            }
        }

        private var nextID = 0
        private var work = [Int: (delay: TimeInterval, block: () -> Void)]()

        var pendingDelays: [TimeInterval] { work.values.map { $0.delay } }

        func async(_ block: @escaping () -> Void) { block() }

        func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> Cancellable {
            nextID += 1
            let id = nextID
            work[id] = (delay, block)
            return Cancellation { [weak self] in self?.work.removeValue(forKey: id) }
        }

        func scheduleRepeating(every interval: TimeInterval, _ block: @escaping () -> Void) -> Cancellable {
            preconditionFailure("The keepalive schedules one tick at a time.")
        }

        /// Runs the work that is due, as if one interval passed.
        func advance() {
            let due = work.sorted { $0.key < $1.key }
            work.removeAll()
            due.forEach { $0.value.block() }
        }
    }

    /// Answers every request with `body` and `statusCode`, for the
    /// challenge POSTs.
    private final class ChallengePostURLProtocol: URLProtocol {
        static var body = ""
        static var statusCode = 200

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: Self.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func keepaliveService() -> (OGSService, FakeWebsocket, ManualScheduler) {
        let socket = FakeWebsocket()
        let scheduler = ManualScheduler()
        let service = makeService(socket: socket, keepAliveScheduler: scheduler)
        service.user = OGSUser(username: "current", id: 1, rank: 25)
        service.subscribeToSeekGraph()
        return (service, socket, scheduler)
    }

    private func listOwnChallenge(_ id: Int, on socket: FakeWebsocket) {
        socket.deliver(
            name: "seekgraph/global",
            data: [seekGraphChallengePayload(id: id, challengerID: 1)]
        )
    }

    private func keptAliveChallengeIDs(_ socket: FakeWebsocket) -> [Int] {
        socket.emissions
            .filter { $0.command == "challenge/keepalive" }
            .compactMap { ($0.data as? [String: Any])?["challenge_id"] as? Int }
    }

    private func liveChallengeTemplate() -> OGSChallengeTemplate {
        OGSChallengeTemplate(game: .init(
            width: 9,
            height: 9,
            ranked: false,
            handicap: 0,
            disableAnalysis: false,
            name: "keepalive-test",
            rules: .japanese,
            timeControl: TimeControlSystem.Fischer(initialTime: 120, timeIncrement: 30, maxTime: 300).timeControlObject
        ))
    }

    /// A tick on a closed socket used to return without rescheduling and leave
    /// a stale flag set, so nothing could start the loop again.
    func testOpenLiveChallengeKeepaliveResumesAfterTheSocketDrops() {
        let (service, socket, scheduler) = keepaliveService()
        listOwnChallenge(51, on: socket)
        XCTAssertEqual(keptAliveChallengeIDs(socket), [51])
        XCTAssertEqual(scheduler.pendingDelays, [1])

        socket.dropSocket()
        XCTAssertTrue(service.openChallengeSentById.isEmpty)
        XCTAssertTrue(scheduler.pendingDelays.isEmpty, "A closed socket stops the loop.")

        socket.openSocket(authenticate: true)
        XCTAssertEqual(keptAliveChallengeIDs(socket), [51], "Nothing is listed until the new snapshot.")
        listOwnChallenge(51, on: socket)
        XCTAssertEqual(keptAliveChallengeIDs(socket), [51, 51])
        scheduler.advance()
        XCTAssertEqual(keptAliveChallengeIDs(socket), [51, 51, 51])
        XCTAssertEqual(scheduler.pendingDelays, [1])
    }

    /// With the socket gone and no close event yet, the tick stops cleanly,
    /// and the next authentication starts the loop again.
    func testAuthenticationRestartsAKeepaliveThatStoppedOnAClosedSocket() {
        // The socket's callbacks hold the service weakly, so the test keeps it.
        let (service, socket, scheduler) = keepaliveService()
        listOwnChallenge(52, on: socket)
        socket.opened = false
        scheduler.advance()
        XCTAssertEqual(keptAliveChallengeIDs(socket), [52])
        XCTAssertTrue(scheduler.pendingDelays.isEmpty)

        socket.opened = true
        socket.markAuthenticated()
        XCTAssertEqual(keptAliveChallengeIDs(socket), [52, 52])
        XCTAssertEqual(scheduler.pendingDelays, [1])
        withExtendedLifetime(service) {}
    }

    /// The loop used to give up for good when its first tick came before the
    /// seek graph listed the new challenge.
    func testKeepaliveStartsWhenTheSeekGraphListsASentChallengeLate() throws {
        ChallengePostURLProtocol.body = #"{"status":"ok","challenge":53,"game":1053}"#
        let socket = FakeWebsocket()
        let scheduler = ManualScheduler()
        let service = makeService(
            socket: socket,
            urlProtocolClass: ChallengePostURLProtocol.self,
            keepAliveScheduler: scheduler
        )
        service.ogsUIConfig = try makeUIConfig(jwt: "jwt", userID: 1)
        socket.openSocket(authenticate: true)
        service.user = OGSUser(username: "current", id: 1, rank: 25)
        service.subscribeToSeekGraph()
        service.onSeekGraphEvent(data: [])

        let sent = expectation(description: "challenge sent")
        var sentID: Int?
        let request = service.sendChallenge(opponent: nil, challenge: liveChallengeTemplate()).sink(
            receiveCompletion: { _ in sent.fulfill() },
            receiveValue: { sentID = $0 }
        )
        wait(for: [sent], timeout: 2)
        XCTAssertEqual(sentID, 53)
        scheduler.advance()
        XCTAssertTrue(keptAliveChallengeIDs(socket).isEmpty)
        XCTAssertTrue(scheduler.pendingDelays.isEmpty)

        listOwnChallenge(53, on: socket)
        XCTAssertEqual(keptAliveChallengeIDs(socket), [53])
        XCTAssertEqual(scheduler.pendingDelays, [1])
        request.cancel()
    }

    /// A fresh service that never posted, as after a relaunch or in another
    /// window, keeps its own live open challenge alive too.
    func testKeepaliveCoversALiveOpenChallengeThisServiceDidNotSend() {
        let (service, socket, scheduler) = keepaliveService()
        var correspondence = seekGraphChallengePayload(id: 56, challengerID: 1)
        correspondence["time_control_parameters"] = [
            "per_move": 86_400, "pause_on_weekends": false, "speed": "correspondence",
            "system": "simple", "time_control": "simple",
        ] as [String: Any]
        socket.deliver(name: "seekgraph/global", data: [
            seekGraphChallengePayload(id: 55, challengerID: 1),
            correspondence,
            seekGraphChallengePayload(id: 57, challengerID: 2),
        ])
        XCTAssertEqual(Set(service.openChallengeSentById.keys), [55, 56])
        XCTAssertEqual(keptAliveChallengeIDs(socket), [55])

        service.onSeekGraphEvent(data: [["challenge_id": 55, "delete": 1]])
        scheduler.advance()
        XCTAssertEqual(keptAliveChallengeIDs(socket), [55])
        XCTAssertTrue(scheduler.pendingDelays.isEmpty, "Nothing live is left, so the loop stops.")
    }

    func testKeepaliveWaitsForAnAuthenticatedSocket() {
        // The socket's callbacks hold the service weakly, so the test keeps it.
        let (service, socket, scheduler) = keepaliveService()
        socket.authenticated = false
        listOwnChallenge(60, on: socket)
        XCTAssertTrue(keptAliveChallengeIDs(socket).isEmpty)
        XCTAssertTrue(scheduler.pendingDelays.isEmpty)

        socket.markAuthenticated()
        XCTAssertEqual(keptAliveChallengeIDs(socket), [60])
        XCTAssertEqual(scheduler.pendingDelays, [1])
        withExtendedLifetime(service) {}
    }

    func testKeepaliveNeverRunsTwoLoops() {
        let (service, socket, scheduler) = keepaliveService()
        listOwnChallenge(58, on: socket)
        listOwnChallenge(58, on: socket)
        socket.deliver(name: "seekgraph/global", data: [seekGraphChallengePayload(id: 59, challengerID: 2)])
        socket.markAuthenticated()
        service.startKeepAliveForOpenLiveChallengesIfNeeded()
        XCTAssertEqual(keptAliveChallengeIDs(socket), [58])
        XCTAssertEqual(scheduler.pendingDelays, [1])

        scheduler.advance()
        XCTAssertEqual(keptAliveChallengeIDs(socket), [58, 58])
        XCTAssertEqual(scheduler.pendingDelays, [1])
    }

    func testUnconfirmedChallengeIDsCannotStartAKeepaliveOrDismissAForm() throws {
        for body in [
            #"{"status":"ok","challenge":true,"game":12}"#,
            #"{"status":"ok","challenge":54,"game":{"id":false}}"#,
            #"{"status":"ok","challenge":54,"game":0}"#,
            #"{"status":"ok","challenge":-54,"game":12}"#,
        ] {
            let (service, socket, scheduler) = try challengePostService(challengeID: 54)
            service.subscribeToSeekGraph()
            service.onSeekGraphEvent(data: [])
            let initial = seekGraphDisconnects(socket)
            ChallengePostURLProtocol.body = body
            XCTAssertNil(sendOpenChallenge(using: service))
            service.unsubscribeFromSeekGraphWhenDone()
            XCTAssertEqual(seekGraphDisconnects(socket), initial + 1)
            XCTAssertTrue(keptAliveChallengeIDs(socket).isEmpty)
            XCTAssertTrue(scheduler.pendingDelays.isEmpty)
        }
    }

    func testSendChallengeAcceptsTheGameAsAnObject() throws {
        ChallengePostURLProtocol.body = #"{"status":"ok","challenge":54,"game":{"id":1054}}"#
        let service = makeService(socket: FakeWebsocket(), urlProtocolClass: ChallengePostURLProtocol.self)
        service.ogsUIConfig = try makeUIConfig(jwt: "jwt", userID: 1)

        let finished = expectation(description: "challenge sent")
        var outcome: Result<Int, Error>?
        let request = service.sendChallenge(opponent: nil, challenge: liveChallengeTemplate()).sink(
            receiveCompletion: { completion in
                if case .failure(let error) = completion {
                    outcome = .failure(error)
                }
                finished.fulfill()
            },
            receiveValue: { outcome = .success($0) }
        )
        wait(for: [finished], timeout: 2)
        XCTAssertEqual(try outcome?.get(), 54)
        request.cancel()
    }

    @MainActor
    func testChallengeCreationAnswersOnlyTheSendingSession() async throws {
        for direct in [false, true] {
            let (service, _, _) = try challengePostService(challengeID: 54)
            let reply = expectation(description: "Challenge reply")
            let recipient = direct ? OGSUser(username: "other", id: 3, rank: 25) : nil
            let request = service.sendChallenge(opponent: recipient, challenge: liveChallengeTemplate()).sink(
                receiveCompletion: { result in
                    defer { reply.fulfill() }
                    guard case .failure(let error) = result, case .staleAuthenticationContext? = error as? OGSServiceError else {
                        return XCTFail("Discard a challenge reply from the old sign-in")
                    }
                },
                receiveValue: { _ in XCTFail("The previous sign-in cannot close the current challenge editor") }
            )
            // Alamofire delivers on main, after both local sign-in changes.
            service.ogsUIConfig = try makeUIConfig(jwt: "other", userID: 2)
            service.ogsUIConfig = try makeUIConfig(jwt: "again", userID: 1)
            await fulfillment(of: [reply], timeout: 2)
            request.cancel()
        }
    }

    /// A signed-in service whose challenge POST answers with `challengeID`.
    private func challengePostService(
        challengeID: Int
    ) throws -> (OGSService, FakeWebsocket, ManualScheduler) {
        ChallengePostURLProtocol.body =
            #"{"status":"ok","challenge":\#(challengeID),"game":\#(challengeID + 1_000)}"#
        let socket = FakeWebsocket()
        let scheduler = ManualScheduler()
        let service = makeService(
            socket: socket,
            urlProtocolClass: ChallengePostURLProtocol.self,
            keepAliveScheduler: scheduler
        )
        service.ogsUIConfig = try makeUIConfig(jwt: "jwt", userID: 1)
        socket.openSocket(authenticate: true)
        service.user = OGSUser(username: "current", id: 1, rank: 25)
        return (service, socket, scheduler)
    }

    /// Sends an open live challenge and returns the id OGS answered with.
    private func sendOpenChallenge(using service: OGSService) -> Int? {
        let sent = expectation(description: "challenge sent")
        var sentID: Int?
        let request = service.sendChallenge(opponent: nil, challenge: liveChallengeTemplate()).sink(
            receiveCompletion: { _ in sent.fulfill() },
            receiveValue: { sentID = $0 }
        )
        wait(for: [sent], timeout: 2)
        request.cancel()
        return sentID
    }

    private func seekGraphConnects(_ socket: FakeWebsocket) -> Int {
        socket.emissions.filter { $0.command == "seek_graph/connect" }.count
    }

    /// Closing New game's sheet as the response arrived used to release the
    /// seek graph before it listed the new challenge, which then never got a
    /// keepalive. The send holds the seek graph itself.
    func testAnOpenChallengeKeepsTheSeekGraphAfterItsScreenCloses() throws {
        let (service, socket, scheduler) = try challengePostService(challengeID: 61)
        service.subscribeToSeekGraph()
        service.onSeekGraphEvent(data: [])

        XCTAssertEqual(sendOpenChallenge(using: service), 61)
        service.unsubscribeFromSeekGraphWhenDone()
        XCTAssertEqual(seekGraphDisconnects(socket), 0, "The send still holds the seek graph.")

        listOwnChallenge(61, on: socket)
        drainMainQueue()
        XCTAssertEqual(keptAliveChallengeIDs(socket), [61])
        XCTAssertEqual(scheduler.pendingDelays, [1])
        XCTAssertEqual(seekGraphDisconnects(socket), 0,
                       "The service keeps the seek graph for the challenge it now tracks.")
        withExtendedLifetime(service) {}
    }

    /// A challenge made from a profile or a conversation has no screen that
    /// holds the seek graph, so the send connects it.
    func testAnOpenChallengeConnectsTheSeekGraphWithoutAScreen() throws {
        let (service, socket, scheduler) = try challengePostService(challengeID: 64)
        XCTAssertEqual(seekGraphConnects(socket), 0)

        XCTAssertEqual(sendOpenChallenge(using: service), 64)
        XCTAssertEqual(seekGraphConnects(socket), 1)

        listOwnChallenge(64, on: socket)
        drainMainQueue()
        XCTAssertEqual(keptAliveChallengeIDs(socket), [64])
        XCTAssertEqual(scheduler.pendingDelays, [1])
        XCTAssertEqual(seekGraphDisconnects(socket), 0)
        withExtendedLifetime(service) {}
    }

    /// Without a speed tag, a challenge is classified by its clock and board
    /// size, as Activity classifies it. A challenge with no time limit is
    /// correspondence and gets no keepalive; an untagged live one still does.
    func testKeepaliveClassifiesAnUntaggedChallengeByItsClock() {
        let (service, socket, scheduler) = keepaliveService()
        var noTimeLimit = seekGraphChallengePayload(id: 62, challengerID: 1)
        noTimeLimit["time_control_parameters"] = [
            "system": "none", "time_control": "none",
        ] as [String: Any]
        var untaggedLive = seekGraphChallengePayload(id: 63, challengerID: 1)
        untaggedLive["time_control_parameters"] = [
            "per_move": 20, "pause_on_weekends": false, "system": "simple", "time_control": "simple",
        ] as [String: Any]
        socket.deliver(name: "seekgraph/global", data: [noTimeLimit, untaggedLive])

        XCTAssertEqual(Set(service.openChallengeSentById.keys), [62, 63])
        XCTAssertEqual(keptAliveChallengeIDs(socket), [63])
        XCTAssertEqual(scheduler.pendingDelays, [1])
        withExtendedLifetime(service) {}
    }

    /// The live count and the keepalive share one rule. OGS's tag decides
    /// when present; without one the clock and board size do, and a clock
    /// system the client does not know counts as live.
    func testOpenChallengesChooseAnAvailableCategoryOnceAndKeepEachClockGroupInOrder() throws {
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func offer(_ id: Int, team: Bool, correspondence: Bool) throws -> OGSSeekgraphChallenge {
            var row = seekGraphChallengePayload(id: id)
            row["rengo"] = team
            row["time_control_parameters"] = ["system": "simple", "per_move": correspondence ? 172_800 : 30] as [String: Any]
            return try decoder.decode(OGSSeekgraphChallenge.self, from: row)
        }

        let standard = try offer(57, team: false, correspondence: false)
        let team = try offer(58, team: true, correspondence: true)
        let another = try offer(14, team: true, correspondence: true)
        let fast = try offer(90, team: true, correspondence: false)
        XCTAssertEqual(OpenChallengeGroups([], selection: nil).kind, .standard)
        XCTAssertEqual(OpenChallengeGroups([team], selection: nil).kind, .rengo)
        let mixed = [team, standard, fast, another]
        let initial = OpenChallengeGroups(mixed, selection: nil)
        XCTAssertEqual(initial.kind, .standard)
        XCTAssertEqual(initial.standardCount, 1)
        XCTAssertEqual(initial.rengoCount, 3)
        XCTAssertEqual(initial.live.map(\.id), [57])
        XCTAssertTrue(initial.correspondence.isEmpty)
        let teams = OpenChallengeGroups(mixed, selection: .rengo)
        XCTAssertEqual(teams.live.map(\.id), [90])
        XCTAssertEqual(teams.correspondence.map(\.id), [58, 14])

        let updated = OpenChallengeGroups([standard], selection: teams.kind)
        XCTAssertEqual(updated.kind, .rengo, "A disappearing offer must not switch the actions under the pointer.")
        XCTAssertEqual(updated.standardCount, 1)
        XCTAssertTrue(updated.live.isEmpty && updated.correspondence.isEmpty)
        XCTAssertEqual(OpenChallengeGroups([fast], selection: .standard).kind, .standard)
    }

    func testChallengeCardsGroupUntaggedClocksAndShowWeekendPausesOnlyForCorrespondence() throws {
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func details(_ size: Int, pause: Bool = true, speed: String? = nil) throws -> OGSSeekgraphChallenge.GameDetail {
            var payload = seekGraphChallengePayload(id: 66)
            payload["width"] = size
            payload["height"] = size
            var clock: [String: Any] = [
                "system": "absolute", "total_time": 200_000, "pause_on_weekends": pause,
            ]
            clock["speed"] = speed
            payload["time_control_parameters"] = clock
            return try decoder.decode(OGSSeekgraphChallenge.self, from: payload).game
        }
        XCTAssertTrue(try details(9).isCorrespondence)
        XCTAssertTrue(try details(9).pausesOnWeekends)
        XCTAssertFalse(try details(9, pause: false).pausesOnWeekends)
        XCTAssertFalse(try details(9, speed: "live").pausesOnWeekends)
        XCTAssertFalse(try details(19).isCorrespondence)
        XCTAssertFalse(try details(19).pausesOnWeekends)
        XCTAssertTrue(try details(19, speed: "correspondence").pausesOnWeekends)
    }

    func testTheWaitingLiveRuleReadsUntaggedClocksAndKeepsUnknownOnesLive() {
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func isWaitingLive(_ timeControl: [String: Any], size: Int = 19) throws -> Bool {
            var payload = seekGraphChallengePayload(id: 65, challengerID: 1)
            payload["time_control_parameters"] = timeControl
            payload["width"] = size
            payload["height"] = size
            let challenge = try decoder.decode(OGSSeekgraphChallenge.self, from: payload)
            return OGSService.isWaitingLive(challenge.game)
        }
        let days: [String: Any] = [
            "system": "fischer", "time_control": "fischer",
            "initial_time": 259_200, "time_increment": 86_400, "max_time": 604_800,
        ]
        var taggedLive = days
        taggedLive["speed"] = "live"
        let longGame: [String: Any] = ["system": "absolute", "time_control": "absolute", "total_time": 200_000]

        XCTAssertTrue(try isWaitingLive(taggedLive), "The tag decides when present.")
        XCTAssertFalse(try isWaitingLive(days))
        XCTAssertFalse(try isWaitingLive(["system": "none", "time_control": "none"]),
                       "No time limit is correspondence.")
        XCTAssertTrue(try isWaitingLive(longGame, size: 19))
        XCTAssertFalse(try isWaitingLive(longGame, size: 9), "The board size counts.")
        XCTAssertTrue(try isWaitingLive(["system": "future-clock", "time_control": "future-clock"]),
                      "An unknown clock counts as live.")
    }

    func testAcceptChallengeTakesTheGameAsAnIdOrAnObject() throws {
        for (body, expected) in [(#"{"game":1077}"#, 1077), (#"{"game":{"id":1078}}"#, 1078)] {
            ChallengePostURLProtocol.body = body
            let service = makeService(socket: FakeWebsocket(), urlProtocolClass: ChallengePostURLProtocol.self)
            service.ogsUIConfig = try makeUIConfig(jwt: "jwt", userID: 1)

            let finished = expectation(description: "challenge accepted")
            var outcome: Result<Int, Error>?
            let request = service.acceptChallenge(challenge: OGSChallengeSampleData.sampleOpenChallenge).sink(
                receiveCompletion: { completion in
                    if case .failure(let error) = completion {
                        outcome = .failure(error)
                    }
                    finished.fulfill()
                },
                receiveValue: { outcome = .success($0) }
            )
            wait(for: [finished], timeout: 2)
            XCTAssertEqual(try outcome?.get(), expected, body)
            request.cancel()
        }
        XCTAssertEqual(OGSService.gameID(inChallengeResponse: ["game": 1]), 1)
        XCTAssertEqual(OGSService.gameID(inChallengeResponse: ["game": ["id": Int.max]]), Int.max)
        for raw: Any in [NSNumber(value: true), false, 0, -1, 1.5, UInt64.max, "1079", NSNull()] {
            XCTAssertNil(OGSService.gameID(inChallengeResponse: ["game": raw]))
            XCTAssertNil(OGSService.gameID(inChallengeResponse: ["game": ["id": raw]]))
        }
        XCTAssertNil(OGSService.gameID(inChallengeResponse: [:]))
    }

    private func hostedRengoPayload(id: Int = 80, white: [Int] = [3, 4]) -> [String: Any] {
        var row = seekGraphChallengePayload(id: id, challengerID: 1)
        row["rengo"] = true
        row["rengo_black_team"] = [1, 2]
        row["rengo_white_team"] = white
        row["rengo_participants"] = [1, 2] + white
        return row
    }

    /// Use the actual REST request, with URLProtocol supplying the reply.
    /// A second window shares the organizer's reservation on this service.
    private func teamChangeService() throws -> OGSService {
        let service = makeService(socket: FakeWebsocket(), urlProtocolClass: ChallengePostURLProtocol.self)
        service.ogsUIConfig = try makeUIConfig(jwt: "jwt", userID: 1)
        service.user = OGSUser(username: "current", id: 1, rank: 25)
        service.onSeekGraphEvent(data: [hostedRengoPayload(), hostedRengoPayload(id: 81)])
        ChallengePostURLProtocol.statusCode = 200
        ChallengePostURLProtocol.body =
            #"{"challenge":80,"rengo_black_team":[1,2,4],"rengo_white_team":[3],"rengo_nominees":[]}"#
        return service
    }

    private func organizerResult<T>(_ publisher: AnyPublisher<T, Error>) throws -> T {
        let done = expectation(description: "Organizer reply")
        var output: Result<T, Error>?
        let subscription = publisher.sink(receiveCompletion: { end in
            if case .failure(let error) = end { output = .failure(error) }
            done.fulfill()
        }, receiveValue: { output = .success($0) })
        wait(for: [done], timeout: 3)
        subscription.cancel()
        return try XCTUnwrap(output).get()
    }

    func testHostCanRetryRengoWithdrawalAfterAJoinOrLostReply() throws {
        let service = try teamChangeService()
        let original = try XCTUnwrap(service.hostingRengoChallengeById[80])
        defer { ChallengePostURLProtocol.statusCode = 200 }
        ChallengePostURLProtocol.statusCode = 503
        XCTAssertThrowsError(try organizerResult(service.withdrawOrDeclineChallenge(challenge: original)))
        service.onSeekGraphEvent(data: [hostedRengoPayload(white: [3, 4, 5])])
        ChallengePostURLProtocol.statusCode = 200
        try organizerResult(service.withdrawOrDeclineChallenge(challenge: original))
        service.onSeekGraphEvent(data: [["challenge_id": 80, "delete": true]])
        ChallengePostURLProtocol.statusCode = 404
        XCTAssertThrowsError(try organizerResult(service.withdrawOrDeclineChallenge(challenge: original))) { error in
            XCTAssertEqual((error as? AFError)?.responseCode, 404, "Activity needs the server's answer to resolve Retry")
        }
        service.user = OGSUser(username: "another", id: 3)
        ChallengePostURLProtocol.statusCode = 200
        XCTAssertThrowsError(try organizerResult(service.withdrawOrDeclineChallenge(challenge: original)))
    }

    func testRengoChangeWaitsAcrossWindowsAndAppliesTheConfirmedOrder() throws {
        let service = try teamChangeService()
        let original = try XCTUnwrap(service.hostingRengoChallengeById[80])
        let player = OGSUser(username: "four", id: 4, rank: 25)
        let move = service.assignRengoTeam(challenge: original, player: player, color: .black)
        XCTAssertTrue(service.hasPendingChallengeAction(80))
        XCTAssertFalse(service.hasPendingChallengeAction(81))
        XCTAssertEqual(service.hostingRengoChallengeById[80], original)
        let overlap = service.assignRengoTeam(challenge: original, player: player, color: nil)
        let start = service.startRengoGame(challenge: original)
        let withdraw = service.withdrawOrDeclineChallenge(challenge: original)
        try organizerResult(move)
        XCTAssertThrowsError(try organizerResult(overlap))
        XCTAssertThrowsError(try organizerResult(start))
        XCTAssertThrowsError(try organizerResult(withdraw))
        let updated = try XCTUnwrap(service.hostingRengoChallengeById[80])
        XCTAssertEqual(updated.game.rengoBlackTeam, [1, 2, 4])
        XCTAssertEqual(updated.game.rengoWhiteTeam, [3])
        XCTAssertEqual(service.participatingRengoChallengeById[80], updated)
        XCTAssertFalse(service.hasPendingChallengeAction(80))
        XCTAssertThrowsError(try organizerResult(service.startRengoGame(challenge: original)),
                             "An old card must not start a different lineup.")
    }

    func testRengoChangeCannotUndoAStreamUpdateOrRecreateAGoneChallenge() throws {
        for state in ["joined", "reverted", "deleted", "confirmed", "account"] {
            let service = try teamChangeService()
            let original = try XCTUnwrap(service.hostingRengoChallengeById[80])
            let player = OGSUser(username: "four", id: 4, rank: 25)
            let move = service.assignRengoTeam(challenge: original, player: player, color: .black)
            var next = hostedRengoPayload(white: [3, 4, 5])
            if state == "confirmed" {
                next["rengo_black_team"] = [4, 1, 2]
                next["rengo_white_team"] = [3, 5]
            }
            service.onSeekGraphEvent(data: [next])
            if state == "reverted" { service.onSeekGraphEvent(data: [hostedRengoPayload()]) }
            if state == "deleted" { service.onSeekGraphEvent(data: [["challenge_id": 80, "delete": true]]) }
            if state == "account" {
                service.ogsUIConfig = try makeUIConfig(jwt: "other", userID: 2)
                service.ogsUIConfig = try makeUIConfig(jwt: "again", userID: 1)
                XCTAssertFalse(service.hasPendingChallengeAction(80))
            }
            let latest = service.hostingRengoChallengeById[80]
            if state == "confirmed" {
                try organizerResult(move)
            } else {
                XCTAssertThrowsError(try organizerResult(move), state)
            }
            XCTAssertEqual(service.hostingRengoChallengeById[80], latest, state)
            XCTAssertFalse(service.hasPendingChallengeAction(80), state)
        }
    }

    func testClosingTheRosterPreservesThePendingAssignmentUntilOGSAnswers() throws {
        let service = try teamChangeService()
        let original = try XCTUnwrap(service.hostingRengoChallengeById[80])
        let player = OGSUser(username: "four", id: 4, rank: 25)
        let updated = expectation(description: "The shared account still received its reply")
        let subscriber = service.$hostingRengoChallengeById.sink { challenges in
            if challenges[80]?.game.rengoBlackTeam == [1, 2, 4] { updated.fulfill() }
        }
        let window = service.assignRengoTeam(challenge: original, player: player, color: .black)
            .sink(receiveCompletion: { _ in XCTFail("Closed card") }, receiveValue: { XCTFail("Closed card") })
        window.cancel()
        XCTAssertTrue(service.hasPendingChallengeAction(80))
        wait(for: [updated], timeout: 3)
        subscriber.cancel()
    }

    func testRengoChangeRejectsAnUnrelatedOrIncompleteReply() throws {
        let service = try teamChangeService()
        let original = try XCTUnwrap(service.hostingRengoChallengeById[80])
        let player = OGSUser(username: "four", id: 4, rank: 25)
        let correct = ChallengePostURLProtocol.body
        for pair in [("80", "81"), ("2,4", "4"), ("2,4", "2,4,4"), ("2,4", "2,4,5"),
                     ("2,4", "2,3"), ("1,2", "true,2"), ("[3]", "[3,4]"), ("[]", "[4]")] {
            ChallengePostURLProtocol.body = correct.replacingOccurrences(of: pair.0, with: pair.1)
            let change = service.assignRengoTeam(challenge: original, player: player, color: .black)
            XCTAssertThrowsError(try organizerResult(change), ChallengePostURLProtocol.body)
            XCTAssertEqual(service.hostingRengoChallengeById[80], original)
            XCTAssertFalse(service.hasPendingChallengeAction(80))
        }
    }

    func testStartingRengoTakesTheGameFromTheReplyOrElseFromTheChallenge() throws {
        defer { ChallengePostURLProtocol.statusCode = 200 }
        let replies: [(status: Int, body: String, game: Int)] = [
            (200, #"{"game":1079}"#, 1_079),
            (200, #"{"game":{"id":1079}}"#, 1_079),
            (200, "{}", 1_080),
            (200, #"{"status":"ok"}"#, 1_080),
            (204, "", 1_080),
        ]
        for reply in replies {
            ChallengePostURLProtocol.statusCode = reply.status
            ChallengePostURLProtocol.body = reply.body
            let service = makeService(socket: FakeWebsocket(), urlProtocolClass: ChallengePostURLProtocol.self)
            service.ogsUIConfig = try makeUIConfig(jwt: "jwt", userID: 1)

            service.user = OGSUser(username: "current", id: 1, rank: 25)
            service.onSeekGraphEvent(data: [hostedRengoPayload(id: 80)])
            let challenge = try XCTUnwrap(service.hostingRengoChallengeById[80])
            XCTAssertEqual(challenge.game.id, 1_080)

            let finished = expectation(description: "Rengo game started")
            var outcome: Result<Int, Error>?
            let request = service.startRengoGame(challenge: challenge).sink(
                receiveCompletion: { completion in
                    if case .failure(let error) = completion {
                        outcome = .failure(error)
                    }
                    finished.fulfill()
                },
                receiveValue: { outcome = .success($0) }
            )
            wait(for: [finished], timeout: 2)
            XCTAssertEqual(try outcome?.get(), reply.game, "\(reply.status) \(reply.body)")
            request.cancel()
        }
    }

    // MARK: - Activity's waiting times

    func testTheFirstSeenObserverRecordsWaitingItemsAsTheyArrive() {
        ActivitySession.reset()
        defer { ActivitySession.reset() }
        let service = makeService(socket: FakeWebsocket())
        service.user = OGSUser(username: "current", id: 1, rank: 25)
        var clock: TimeInterval = 100
        let observer = ActivityFirstSeenObserver(ogs: service, now: { clock })

        service.onSeekGraphEvent(data: [seekGraphChallengePayload(id: 31, challengerID: 1)])
        clock = 160
        service.onSeekGraphEvent(data: [
            seekGraphChallengePayload(id: 32, challengerID: 1),
            seekGraphChallengePayload(id: 33, challengerID: 2),
        ])

        XCTAssertEqual(ActivitySession.firstSeen["open-31"], 100, "A later sighting keeps the first time.")
        XCTAssertEqual(ActivitySession.firstSeen["open-32"], 160)
        XCTAssertNil(ActivitySession.firstSeen["open-33"], "Another player's challenge isn't the user's to wait for.")
        withExtendedLifetime(observer) {}
    }

    func testAnOpenChallengeWaitsFromWhenOGSCreatedIt() {
        let service = makeService(socket: FakeWebsocket())
        service.user = OGSUser(username: "current", id: 1, rank: 25)
        var created = seekGraphChallengePayload(id: 41, challengerID: 1)
        created["created"] = "2024-03-21T02:58:09"
        service.onSeekGraphEvent(data: [created, seekGraphChallengePayload(id: 42, challengerID: 1)])

        let input = ActivityModel.Input(
            ogs: service, place: .root(isMessagesTab: false),
            firstSeen: ["open-41": 5, "open-42": 6], now: 2_000_000_000
        )
        let since = Dictionary(uniqueKeysWithValues: input.waiting.map { ($0.id, $0.since) })
        XCTAssertEqual(since["open-41"], 1_710_989_889, "OGS's creation time beats the first sighting.")
        XCTAssertEqual(since["open-42"], 6, "Without one, the first sighting stands in.")
    }

    func testTheInputReadsTheOpenChallengesItIsGiven() {
        let service = makeService(socket: FakeWebsocket())
        service.user = OGSUser(username: "current", id: 1, rank: 25)
        service.onSeekGraphEvent(data: [seekGraphChallengePayload(id: 41, challengerID: 1)])
        let place = ActivityModel.Place.root(isMessagesTab: false)
        XCTAssertEqual(ActivityModel.Input(ogs: service, place: place, now: 100).waiting.map(\.id), ["open-41"],
                       "Without a copy, the service's own rows.")

        var open = OGSChallengeSampleData.sampleOpenChallenge
        open.id = 43
        var rengo = OGSChallengeSampleData.sampleRengoChallenge
        rengo.id = 44
        let lastKnown = ActivityLastKnown.OpenChallenges(
            openChallengeSentById: [43: open], participatingRengoChallengeById: [44: rengo]
        )
        let input = ActivityModel.Input(ogs: service, place: place, now: 100, openChallenges: lastKnown)
        XCTAssertEqual(Set(input.waiting.map(\.id)), ["open-43", "rengo-44"],
                       "The window's last-known rows stand in for the service's.")
    }

    // MARK: - Challenge send holds

    private func seekGraphHoldService() -> (OGSService, FakeWebsocket) {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        service.user = OGSUser(username: "current", id: 1, rank: 25)
        return (service, socket)
    }

    private func seekGraphDisconnects(_ socket: FakeWebsocket) -> Int {
        socket.emissions.filter { $0.command == "seek_graph/disconnect" }.count
    }

    func testClosingANewGameWindowReleasesOnlyItsOwnSeekGraphSubscription() {
        let (service, socket) = seekGraphHoldService()
        let newGame = ChallengeScreenSubscription(.seekGraph), preferred = ChallengeScreenSubscription(.seekGraph)
        let first = StackRouter(), second = StackRouter()
        newGame.appear(using: service, in: first)
        newGame.appear(using: service, in: first)
        preferred.appear(using: service, in: second)
        service.onSeekGraphEvent(data: [])
        XCTAssertEqual(seekGraphConnects(socket), 1)

        first.windowClosed()
        newGame.disappear()
        newGame.disappear()
        XCTAssertEqual(seekGraphDisconnects(socket), 0)
        socket.dropSocket()
        socket.openSocket(authenticate: true)
        service.onSeekGraphEvent(data: [])
        XCTAssertEqual(seekGraphConnects(socket), 2)

        second.windowClosed()
        XCTAssertEqual(seekGraphDisconnects(socket), 1)
        preferred.disappear()
        XCTAssertEqual(seekGraphDisconnects(socket), 1)
    }

    func testReplacingAChallengeSheetIgnoresTheOldWindowAndReleasesDroppedState() {
        let (service, socket) = seekGraphHoldService()
        let old = StackRouter(), replacement = StackRouter()
        weak var released: ChallengeScreenSubscription?
        do {
            let screen = ChallengeScreenSubscription(.seekGraph)
            released = screen
            screen.appear(using: service, in: old)
            service.onSeekGraphEvent(data: [])
            screen.appear(using: service, in: replacement)
            old.windowClosed()
            XCTAssertEqual(seekGraphConnects(socket), 1)
            XCTAssertEqual(seekGraphDisconnects(socket), 0)
            withExtendedLifetime(screen) {}
        }
        XCTAssertNil(released)
        drainMainQueue()
        XCTAssertEqual(seekGraphDisconnects(socket), 1)
        replacement.windowClosed()
        XCTAssertEqual(seekGraphDisconnects(socket), 1)
        withExtendedLifetime(service) {}
    }

    func testClosingAWindowDuringAChallengeSendCannotReleaseTheSendsHold() {
        let (service, socket) = seekGraphHoldService()
        let screen = ChallengeScreenSubscription(.seekGraph), stack = StackRouter()
        screen.appear(using: service, in: stack)
        let send = SeekGraphSendHold(service: service)
        service.onSeekGraphEvent(data: [])
        stack.windowClosed()
        screen.disappear()
        XCTAssertEqual(seekGraphDisconnects(socket), 0)
        send.release()
        XCTAssertEqual(seekGraphDisconnects(socket), 1)
    }

    func testSendHoldKeepsTheSeekGraphUntilItsOpenChallengeArrives() {
        let (service, socket) = seekGraphHoldService()
        let hold = SeekGraphSendHold(service: service)
        XCTAssertTrue(socket.emissions.contains { $0.command == "seek_graph/connect" })
        service.onSeekGraphEvent(data: [])

        hold.challengeSent(id: 21, isOpen: true)
        XCTAssertTrue(hold.isHeld, "The request returned before the seek graph showed the challenge.")
        XCTAssertEqual(seekGraphDisconnects(socket), 0)

        service.onSeekGraphEvent(data: [seekGraphChallengePayload(id: 21, challengerID: 1)])
        drainMainQueue()
        XCTAssertFalse(hold.isHeld)
        XCTAssertNotNil(service.openChallengeSentById[21])
        XCTAssertEqual(seekGraphDisconnects(socket), 0,
                       "The service keeps the seek graph for the challenge it now tracks.")
    }

    func testSendHoldSeesAChallengeAddedAndRemovedBeforeTheResponse() {
        let (service, socket) = seekGraphHoldService()
        let hold = SeekGraphSendHold(service: service)
        service.onSeekGraphEvent(data: [])
        service.onSeekGraphEvent(data: [seekGraphChallengePayload(id: 22, challengerID: 1)])
        service.onSeekGraphEvent(data: [["challenge_id": 22, "delete": 1]])
        XCTAssertTrue(hold.isHeld)

        hold.challengeSent(id: 22, isOpen: true)
        XCTAssertFalse(hold.isHeld, "A challenge already gone must not leave the hold waiting.")
        XCTAssertEqual(seekGraphDisconnects(socket), 1)
    }

    func testSendHoldReleasesForAHostedRengoChallenge() {
        let (service, _) = seekGraphHoldService()
        let hold = SeekGraphSendHold(service: service)
        service.onSeekGraphEvent(data: [])
        var rengo = seekGraphChallengePayload(id: 23, challengerID: 1)
        rengo["rengo"] = true
        rengo["rengo_participants"] = [1]
        service.onSeekGraphEvent(data: [rengo])
        XCTAssertNotNil(service.hostingRengoChallengeById[23])

        hold.challengeSent(id: 23, isOpen: true)
        XCTAssertFalse(hold.isHeld, "Rengo challenges arrive among those hosted, not those sent.")
    }

    func testSendHoldReleasesForDirectChallengesFailuresAndAccountChanges() {
        let (service, socket) = seekGraphHoldService()
        let direct = SeekGraphSendHold(service: service)
        direct.challengeSent(id: 24, isOpen: false)
        XCTAssertFalse(direct.isHeld, "A direct challenge never appears in the seek graph.")

        let failed = SeekGraphSendHold(service: service)
        let pending = SeekGraphSendHold(service: service)
        service.onSeekGraphEvent(data: [])
        failed.release()
        XCTAssertTrue(pending.isHeld)
        let disconnectsWhilePending = seekGraphDisconnects(socket)

        service.user = OGSUser(username: "other", id: 2, rank: 25)
        XCTAssertFalse(pending.isHeld, "A send belongs to the account that made it.")
        XCTAssertGreaterThan(seekGraphDisconnects(socket), disconnectsWhilePending,
                             "Releasing the last hold releases the seek graph.")
    }

    func testSendHoldsEndAfterTheirTimeout() {
        let (service, _) = seekGraphHoldService()
        let hold = SeekGraphSendHold(service: service, timeout: 0.05)
        hold.challengeSent(id: 25, isOpen: true)
        let expired = expectation(description: "hold times out")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            XCTAssertFalse(hold.isHeld)
            expired.fulfill()
        }
        wait(for: [expired], timeout: 2)
    }

    private func activitySnapshot(
        availableEntries: [OGSAutomatchAvailableEntry] = [],
        popularity: OGSQuickMatchPopularityStats = .empty
    ) -> OGSQuickMatchActivitySnapshot {
        OGSQuickMatchActivitySnapshot(
            availableEntries: availableEntries,
            popularity: popularity,
            currentUserID: 10,
            currentRank: 20,
            lowerRankDifference: 3,
            upperRankDifference: 2
        )
    }

    private func availableEntry(
        uuid: String,
        playerID: Int?,
        boundedRank: Double?,
        lowerRankDifference: Int?,
        upperRankDifference: Int?,
        options: [[String: Any]] = [[
            "size": "9x9",
            "speed": "rapid",
            "system": "fischer",
        ]]
    ) -> OGSAutomatchAvailableEntry? {
        OGSAutomatchAvailableEntry(
            availableEntryPayload(
                uuid: uuid,
                playerID: playerID,
                boundedRank: boundedRank,
                lowerRankDifference: lowerRankDifference,
                upperRankDifference: upperRankDifference,
                options: options
            )
        )
    }

    private func availableEntryPayload(
        uuid: String,
        playerID: Int?,
        boundedRank: Double?,
        lowerRankDifference: Int?,
        upperRankDifference: Int?,
        options: [[String: Any]] = [[
            "size": "9x9",
            "speed": "rapid",
            "system": "fischer",
        ]]
    ) -> [String: Any] {
        var player = [String: Any]()
        if let playerID { player["id"] = playerID }
        if let boundedRank { player["bounded_rank"] = boundedRank }
        var preferences: [String: Any] = [
            "size_speed_options": options,
        ]
        if let lowerRankDifference {
            preferences["lower_rank_diff"] = lowerRankDifference
        }
        if let upperRankDifference {
            preferences["upper_rank_diff"] = upperRankDifference
        }
        return [
            "uuid": uuid,
            "player": player,
            "preferences": preferences,
        ]
    }

    private func seekGraphChallengePayload(
        id: Int,
        challengerID: Int = 2
    ) -> [String: Any] {
        [
            "challenge_id": id,
            "user_id": challengerID,
            "username": "player-\(challengerID)",
            "rank": 25.0,
            "min_rank": 5,
            "max_rank": 38,
            "game_id": id + 1_000,
            "name": "Event test",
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
            "rengo_participants": [],
            "rengo_casual_mode": false,
            "rengo_auto_start": 0,
        ]
    }

    // MARK: - Announcements once per app

    private final class SpokenText: AppAnnouncerOutput {
        private(set) var texts = [String]()
        func speak(_ text: String, priority: AppAnnouncement.Priority) { texts.append(text) }
        func play(_ haptic: AppAnnouncement.Haptic) {}
    }

    /// Two windows listening to one account announce each cancellation once.
    func testTwoWindowsSpeakOneSearchCancellationOnce() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let windows = AppAnnouncerWindowRegistry()
        let windowA = UUID(), windowB = UUID()
        windows.update(windowA, owner: UUID(), activation: .active)
        windows.update(windowB, owner: UUID(), activation: .active)
        let output = SpokenText()
        var time: TimeInterval = 100
        let announcer = AppAnnouncer(now: { time }, scenes: windows, output: output)

        // What NewGameView does with the event, in each window.
        func announceCancellations(_ service: OGSService, from window: UUID) -> AnyCancellable {
            service.automatchLifecycleEvents.sink { event in
                guard case .cancelled(let uuid?, _) = event.kind else { return }
                announcer.post(.init(
                    .quickMatchCancelled(uuid), audience: .anyWindow, speech: "Search cancelled"
                ), from: window)
            }
        }
        let subscriptions = [
            announceCancellations(service, from: windowA),
            announceCancellations(service, from: windowB),
        ]
        defer { subscriptions.forEach { $0.cancel() } }

        socket.deliver(name: "automatch/cancel", data: ["uuid": "search-1"])
        time += 0.3
        socket.deliver(name: "automatch/cancel", data: ["uuid": "search-1"])
        XCTAssertEqual(output.texts, ["Search cancelled"])

        socket.deliver(name: "automatch/cancel", data: ["uuid": "search-2"])
        socket.deliver(name: "automatch/cancel", data: ["uuid": "search-2"])
        XCTAssertEqual(output.texts, ["Search cancelled", "Search cancelled"],
                       "Another search is another event.")
    }

    /// Only the window that searched learns it found a game, even when the
    /// user is in the other window; Activity's later Game started is the
    /// same event.
    @MainActor
    func testOnlyTheWindowThatSearchedSaysGameFoundAndOnlyOnce() throws {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        let first = NavigationService(), other = NavigationService()
        first.home.showingNewGameView = true
        other.home.showingNewGameView = true
        let draft = other.home.newGamePresentation
        let windows = AppAnnouncerWindowRegistry()
        let windowA = first.announcerWindow, windowB = other.announcerWindow
        windows.update(windowA, owner: UUID(), activation: .active)
        windows.update(windowB, owner: UUID(), activation: .active)
        XCTAssertEqual(windows.frontmostWindow, windowB)
        let output = SpokenText()
        let announcer = AppAnnouncer(now: { 100 }, scenes: windows, output: output)

        let open = first.openerForLiveMatch { _ in
            XCTFail("The original window is ready")
            return false
        }
        var openings = 0
        let entry = OGSQuickMatchDraft(
            mode: .exact, boardSize: 9, speed: .rapid, system: .fischer
        ).makeAutomatchEntry(uuid: "found-search")
        XCTAssertTrue(service.findAutomatch(entry: entry) { gameID in
            guard open(gameID) else { return XCTFail("Open the match exactly once") }
            openings += 1
            announcer.post(.init(.gameStarted(gameID), audience: .anyWindow, speech: "Game found"), from: windowA)
        })
        for _ in 0..<2 {
            socket.deliver(name: "automatch/start", data: ["uuid": entry.uuid, "game_id": 901])
        }
        XCTAssertEqual(openings, 1)
        XCTAssertEqual(first.gameLoading(in: .home), 901)
        XCTAssertFalse(other.isLoadingTabGame)
        XCTAssertTrue(other.home.showingNewGameView)
        XCTAssertEqual(other.home.newGamePresentation, draft)
        XCTAssertEqual(output.texts, ["Game found"])
        XCTAssertEqual(
            announcer.post(.init(.gameStarted(901), audience: .frontmostWindow, speech: "Game started"),
                           from: windowB),
            .duplicate
        )
    }

    private func makeService(
        socket: OGSWebsocketProtocol,
        cachedUsers: [OGSUser] = [],
        urlProtocolClass: AnyClass = RejectingURLProtocol.self,
        eventMonitors: [EventMonitor] = [],
        installsObservers: Bool = false,
        restoredAccount: OGSUIConfig? = nil,
        setApplicationBadge: @escaping (Int) -> Void = { _ in },
        gameResynchronizationTimeout: TimeInterval = 15,
        conditionalMoveSubmissionTimeout: TimeInterval = 10,
        automatchReconciliationTimeout: TimeInterval = 5,
        automatchConfirmationTimeout: TimeInterval = 8,
        currentTime: TimeInterval = 2_000_000_000,
        // A scheduler nobody advances, so a test that lists its own live
        // challenge never leaves a keepalive loop running after it ends.
        keepAliveScheduler: OGSWebsocketScheduling = ManualScheduler()
    ) -> OGSService {
        preferenceSuite = "com.honganhkhoa.Surround.EventTests.\(UUID().uuidString)"
        let environment = OGSEnvironment(rootURL: URL(string: "https://ogs.test")!)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [urlProtocolClass]
        configuration.httpCookieStorage = nil
        let httpClient = AlamofireOGSHTTPClient(
            session: Session(configuration: configuration, eventMonitors: eventMonitors),
            cookieStorage: nil
        )
        var initialState: OGSService.BootstrapState?
        if !cachedUsers.isEmpty {
            var state = OGSService.BootstrapState()
            state.cachedUsersById = Dictionary(
                cachedUsers.map { ($0.id, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            initialState = state
        }
        let preferences = UserDefaults(suiteName: preferenceSuite)!
        if let restoredAccount {
            preferences[.ogsUIConfig] = restoredAccount
            preferences[.ogsSessionId] = "fixture"
        }
        return OGSService(
            environment: environment,
            httpClient: httpClient,
            preferences: preferences,
            ogsWebsocket: socket,
            connectsAutomatically: false,
            usesSurroundOverviewService: false,
            enablesAppSideEffects: false,
            setApplicationBadge: setApplicationBadge,
            startsTimers: false,
            installsObservers: installsObservers,
            gameResynchronizationTimeout: gameResynchronizationTimeout,
            conditionalMoveSubmissionTimeout: conditionalMoveSubmissionTimeout,
            automatchReconciliationTimeout: automatchReconciliationTimeout,
            automatchConfirmationTimeout: automatchConfirmationTimeout,
            currentTime: { currentTime },
            keepAliveScheduler: keepAliveScheduler,
            initialState: initialState
        )
    }

    private func inboundAutomatchPayload(
        _ entry: OGSAutomatchEntry,
        creationTimestamp: TimeInterval
    ) -> [String: Any] {
        var payload = entry.jsonObject
        payload["timestamp"] = creationTimestamp * 1_000
        return payload
    }

    private func jsonDictionary(_ source: String) throws -> [String: Any] {
        try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(source.utf8))
                as? [String: Any]
        )
    }

    private func makePublicGameUsers() throws -> [OGSUser] {
        let data = try JSONSerialization.data(withJSONObject: [
            ["id": 1, "username": "black"],
            ["id": 2, "username": "white"],
        ])
        return try JSONDecoder().decode([OGSUser].self, from: data)
    }

    private func makeShareableVariation(in game: Game) throws -> Variation {
        let branchPoint = try game.makeMove(move: .placeStone(0, 0))
        try game.makeMove(move: .placeStone(0, 1))
        let branch = try game.makeMove(
            move: .placeStone(1, 1),
            fromAnalyticsPosition: branchPoint
        )
        let terminal = try game.makeMove(
            move: .pass,
            fromAnalyticsPosition: branch
        )
        return try XCTUnwrap(game.moveTree.variation(to: terminal))
    }

    private func analysisChatEvent(
        name: String,
        from: Int,
        moves: String,
        marks: [String: String]? = nil
    ) -> [String: Any] {
        var body: [String: Any] = [
            "type": "analysis",
            "from": from,
            "moves": moves,
            "name": name,
        ]
        if let marks {
            body["marks"] = marks
        }
        return [
            "channel": "main",
            "line": [
                "body": body,
                "chat_id": "received-analysis-\(name)",
                "date": 1_700_000_000.0,
                "move_number": 2,
                "player_id": 1,
                "professional": false,
                "ranking": 25.0,
                "ui_class": "",
                "username": "black",
            ],
        ]
    }

    private func makeShortGameData(
        id: Int,
        phase: String,
        timePerMove: Int? = nil
    ) -> [String: Any] {
        var result: [String: Any] = [
            "id": id,
            "phase": phase,
            "width": 5,
            "height": 5,
            "black": ["id": 1, "username": "black"],
            "white": ["id": 2, "username": "white"],
        ]
        if let timePerMove {
            result["time_per_move"] = timePerMove
        }
        return result
    }

    private func oneBranchConditionalMovesRoot() -> [Any] {
        [
            NSNull(),
            [
                "aa": ["bb", [String: Any]()] as [Any],
            ],
        ]
    }

    private func twoBranchConditionalMovesRoot() -> [Any] {
        [
            NSNull(),
            [
                "..": ["cc", [String: Any]()] as [Any],
                "aa": ["bb", [String: Any]()] as [Any],
            ],
        ]
    }

    private func makeOverviewGameData(
        id: Int,
        speed: String,
        currentPlayerID: Int
    ) throws -> [String: Any] {
        let bundle = Bundle(for: OGSServiceEventTests.self)
        let url = try XCTUnwrap(
            bundle.url(forResource: "game-25076729", withExtension: "json")
        )
        var gameData = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        gameData["game_id"] = id
        gameData["game_name"] = "event-test-\(id)"
        gameData["width"] = 5
        gameData["height"] = 5
        gameData["moves"] = []
        gameData["phase"] = "play"
        gameData["outcome"] = NSNull()
        gameData["winner"] = NSNull()

        var timeControl = try XCTUnwrap(gameData["time_control"] as? [String: Any])
        timeControl["speed"] = speed
        gameData["time_control"] = timeControl

        var clock = try XCTUnwrap(gameData["clock"] as? [String: Any])
        clock["game_id"] = id
        clock["current_player"] = currentPlayerID
        gameData["clock"] = clock

        let players = try XCTUnwrap(gameData["players"] as? [String: Any])
        return [
            "id": id,
            "phase": "play",
            "width": 5,
            "height": 5,
            "black": players["black"] as Any,
            "white": players["white"] as Any,
            "json": gameData,
        ]
    }

    private func makeEmptyGameData(
        id: Int,
        phase: String = "play",
        undoRequested: Any? = nil
    ) throws -> OGSGame {
        let object = try makeEmptyGameDataPayload(
            id: id,
            phase: phase,
            undoRequested: undoRequested
        )
        // Socket `gamedata` and overview payloads both use this decoder in
        // production, including its nested snake-case key conversion.
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(OGSGame.self, from: object)
    }

    private func makeEmptyGameDataPayload(
        id: Int,
        phase: String = "play",
        undoRequested: Any? = nil
    ) throws -> [String: Any] {
        let bundle = Bundle(for: OGSServiceEventTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "game-25076729", withExtension: "json"))
        let data = try Data(contentsOf: url)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["game_id"] = id
        object["game_name"] = "event-test-\(id)"
        object["width"] = 5
        object["height"] = 5
        object["moves"] = []
        object["phase"] = phase
        object["outcome"] = NSNull()
        object["winner"] = NSNull()
        if let undoRequested {
            object["undo_requested"] = undoRequested
        } else {
            object.removeValue(forKey: "undo_requested")
        }
        return object
    }

    private func makeUIConfig(jwt: String, userID: Int) throws -> OGSUIConfig {
        let data = try JSONSerialization.data(withJSONObject: [
            "csrf_token": "test-csrf",
            "user_jwt": jwt,
            "user": [
                "username": "player-\(userID)",
                "id": userID,
                "anonymous": false,
            ],
        ])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(OGSUIConfig.self, from: data)
    }
}

// MARK: - Connection status (in-app notices)

extension OGSServiceEventTests {
    private final class TestClock {
        var now: TimeInterval = 1_000
    }

    private final class FakeNetworkPath: NetworkPathMonitoring {
        let subject: CurrentValueSubject<NetworkPathStatus, Never>

        init(_ status: NetworkPathStatus = .satisfied) {
            subject = CurrentValueSubject(status)
        }

        var pathStatus: AnyPublisher<NetworkPathStatus, Never> { subject.eraseToAnyPublisher() }
    }

    /// An on-screen source for a service whose socket has already opened.
    private func onScreenSource(
        for service: OGSService,
        path: NetworkPathMonitoring = FakeNetworkPath(),
        scheduler: ManualScheduler,
        clock: TestClock
    ) -> ConnectionStatusSource {
        let source = ConnectionStatusSource(ogs: service, path: path, scheduler: scheduler, now: { clock.now })
        source.setVisible(true)
        return source
    }

    /// Every `--surround-activity-state`, built on the offline journey's game
    /// 26268404 with the user as White, the offline no-op socket and the
    /// journey's `.connected` bootstrap.
    private func activityFixtureServices() throws -> [OGSService] {
        let bundle = Bundle(for: OGSServiceEventTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "game-26268404", withExtension: "json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let game = Game(ogsGame: try decoder.decode(OGSGame.self, from: Data(contentsOf: url)))
        game.ogsRawData = [:]
        var journey = OGSService.BootstrapState()
        journey.user = try XCTUnwrap(game.whitePlayer)
        journey.isLoggedIn = true
        journey.socketStatus = .connected
        journey.isLoadingOverview = false
        journey.activeGames[SurroundUITestContract.fixtureGameID] = game
        let suite = "com.honganhkhoa.Surround.EventTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let clock = ActivityFixtures.Clock(reference: 1_794_220_920)
        return SurroundUITestContract.ActivityFixtureState.allCases.map { fixture -> OGSService in
            var state = journey
            ActivityFixtures.apply(fixture, to: &state, clock: clock)
            let service = OGSService(
                environment: OGSEnvironment(rootURL: URL(string: "https://ogs.test")!),
                httpClient: OGSOfflineRejectingHTTPClient(),
                preferences: UserDefaults(suiteName: suite)!,
                ogsWebsocket: OGSOfflineNoOpWebsocket(),
                connectsAutomatically: false,
                usesSurroundOverviewService: false,
                enablesAppSideEffects: false,
                startsTimers: false,
                installsObservers: false,
                initialState: state
            )
            ActivityFixtures.finish(fixture, service: service)
            return service
        }
    }

    func testConnectionStatusFollowsTheWindowsSocket() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        socket.openSocket()
        drainMainQueue()
        let scheduler = ManualScheduler()
        let clock = TestClock()
        let source = onScreenSource(for: service, scheduler: scheduler, clock: clock)
        var announcements = [ConnectionStatusModel.Announcement]()
        let observation = source.announcements.sink { announcements.append($0) }
        defer { observation.cancel() }
        XCTAssertEqual(source.status, .hidden)
        XCTAssertTrue(scheduler.pendingDelays.isEmpty, "Nothing runs while connected.")

        socket.dropSocket()
        drainMainQueue()
        XCTAssertEqual(scheduler.pendingDelays, [2])
        clock.now += 1
        socket.openSocket()
        drainMainQueue()
        XCTAssertEqual(source.status, .hidden, "A blip shows nothing.")
        XCTAssertTrue(scheduler.pendingDelays.isEmpty)

        socket.dropSocket()
        drainMainQueue()
        clock.now += 2
        scheduler.advance()
        XCTAssertEqual(source.status, .reconnecting)
        clock.now += 28
        scheduler.advance()
        XCTAssertEqual(source.status, .unreachable(.timedOut))
        socket.openSocket()
        drainMainQueue()
        XCTAssertEqual(source.status, .connected)
        clock.now += 2
        scheduler.advance()
        XCTAssertEqual(source.status, .hidden)
        XCTAssertEqual(announcements, [.reconnecting, .connected])
    }

    func testRetryAfterCantReachOGSGoesThroughConnect() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        socket.openSocket()
        drainMainQueue()
        let scheduler = ManualScheduler()
        let clock = TestClock()
        let source = onScreenSource(for: service, scheduler: scheduler, clock: clock)
        socket.dropSocket()
        drainMainQueue()
        clock.now += 2
        scheduler.advance()
        clock.now += 28
        scheduler.advance()
        XCTAssertEqual(source.status, .unreachable(.timedOut))

        socket.connectOpensSocket = false
        source.retry()
        XCTAssertEqual(socket.connectCount, 1, "Retry starts a fresh attempt through connect().")
        XCTAssertEqual(source.status, .reconnecting)
        XCTAssertEqual(scheduler.pendingDelays, [30], "Retry restarts the 30 s.")
        drainMainQueue()
        XCTAssertEqual(service.socketStatus, .connecting)
        XCTAssertEqual(source.status, .reconnecting, "An attempt in progress is not a connection.")
        socket.dropSocket()
        drainMainQueue()
        XCTAssertEqual(source.status, .reconnecting,
                       "The failed attempt's connecting and reconnecting both read as not connected.")

        socket.connectOpensSocket = true
        clock.now += 30
        scheduler.advance()
        XCTAssertEqual(source.status, .unreachable(.timedOut))
        source.retry()
        XCTAssertEqual(socket.connectCount, 2)
        drainMainQueue()
        XCTAssertEqual(source.status, .connected)
    }

    func testRetryConnectionActsOnlyWhileTheSocketIsReconnecting() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        for status: OGSWebsocketStatus in [.connected, .connecting, .disconnected] {
            socket.status = status
            service.retryConnection()
        }
        XCTAssertEqual(socket.connectCount, 0,
                       "connect() would swap an open transport or throw away an attempt in flight.")

        socket.dropSocket()
        service.retryConnection()
        XCTAssertEqual(socket.connectCount, 1, "A socket in its reconnect loop starts again at once.")
        drainMainQueue()
    }

    func testTheNetworkComingBackReconnectsTheWindowsSocket() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        socket.openSocket()
        drainMainQueue()
        let path = FakeNetworkPath()
        let scheduler = ManualScheduler()
        let clock = TestClock()
        let source = onScreenSource(for: service, path: path, scheduler: scheduler, clock: clock)
        path.subject.send(.unsatisfied)
        socket.dropSocket()
        drainMainQueue()
        clock.now += 2
        scheduler.advance()
        XCTAssertEqual(source.status, .unreachable(.noNetwork))
        XCTAssertEqual(socket.connectCount, 0)

        path.subject.send(.satisfied)
        XCTAssertEqual(socket.connectCount, 1, "The socket doesn't sit out its backoff once the network is back.")
        XCTAssertEqual(source.status, .reconnecting)
        drainMainQueue()
        XCTAssertEqual(source.status, .connected)
    }

    func testEachWindowShowsItsOwnSocketsStatus() {
        let socketA = FakeWebsocket()
        let socketB = FakeWebsocket()
        let serviceA = makeService(socket: socketA)
        let suiteA = preferenceSuite!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteA) }
        let serviceB = makeService(socket: socketB)
        socketA.openSocket()
        socketB.openSocket()
        drainMainQueue()
        let path = FakeNetworkPath()
        let clock = TestClock()
        let schedulerA = ManualScheduler()
        let schedulerB = ManualScheduler()
        let sourceA = onScreenSource(for: serviceA, path: path, scheduler: schedulerA, clock: clock)
        let sourceB = onScreenSource(for: serviceB, path: path, scheduler: schedulerB, clock: clock)

        socketA.dropSocket()
        drainMainQueue()
        clock.now += 2
        schedulerA.advance()
        schedulerB.advance()
        XCTAssertEqual(sourceA.status, .reconnecting)
        XCTAssertEqual(sourceB.status, .hidden, "Each window follows its own socket.")

        path.subject.send(.unsatisfied)
        XCTAssertEqual(sourceA.status, .unreachable(.noNetwork))
        XCTAssertEqual(sourceB.status, .hidden, "B's socket still works, so B says nothing.")

        path.subject.send(.satisfied)
        XCTAssertEqual(socketA.connectCount, 1)
        XCTAssertEqual(socketB.connectCount, 0, "An open socket is never reconnected.")
        drainMainQueue()
        XCTAssertEqual(sourceA.status, .connected)
        XCTAssertEqual(sourceB.status, .hidden)
    }

    func testSignedOutWindowsShowConnectionStatus() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        socket.openSocket()
        drainMainQueue()
        let scheduler = ManualScheduler()
        let clock = TestClock()
        let source = onScreenSource(for: service, scheduler: scheduler, clock: clock)
        XCTAssertFalse(service.isLoggedIn)
        XCTAssertNil(service.user)

        socket.dropSocket()
        drainMainQueue()
        clock.now += 2
        scheduler.advance()
        XCTAssertEqual(source.status, .reconnecting, "Public games use the socket too.")
    }

    func testAWindowInTheBackgroundShowsNothingAndNoConnectedOnReturn() {
        let socket = FakeWebsocket()
        let service = makeService(socket: socket)
        socket.openSocket()
        drainMainQueue()
        let scheduler = ManualScheduler()
        let clock = TestClock()
        let source = onScreenSource(for: service, scheduler: scheduler, clock: clock)
        var announcements = [ConnectionStatusModel.Announcement]()
        let observation = source.announcements.sink { announcements.append($0) }
        defer { observation.cancel() }
        socket.dropSocket()
        drainMainQueue()
        clock.now += 2
        scheduler.advance()
        XCTAssertEqual(source.status, .reconnecting)

        source.setVisible(false)
        XCTAssertEqual(source.status, .hidden)
        XCTAssertTrue(scheduler.pendingDelays.isEmpty, "Nothing runs for a window nobody sees.")
        socket.openSocket()
        drainMainQueue()
        source.setVisible(true)
        XCTAssertEqual(source.status, .hidden, "Nobody saw the outage end, so no Connected.")
        XCTAssertEqual(announcements, [.reconnecting])
    }

    func testOfflineFixturesNeverShowAnOutage() throws {
        let services = try [OGSService.previewInstance()] + activityFixtureServices()
        for service in services {
            XCTAssertEqual(service.socketStatus, .connected)
            let scheduler = ManualScheduler()
            let clock = TestClock()
            let source = ConnectionStatusSource(
                ogs: service,
                path: ConstantNetworkPath.satisfied,
                scheduler: scheduler,
                now: { clock.now }
            )
            var announcements = [ConnectionStatusModel.Announcement]()
            let observation = source.announcements.sink { announcements.append($0) }
            source.setVisible(true)
            source.retry()
            source.setVisible(false)
            source.setVisible(true)
            clock.now += 3_600
            scheduler.advance()
            XCTAssertEqual(source.status, .hidden)
            XCTAssertTrue(scheduler.pendingDelays.isEmpty, "The offline fixtures never run a timer.")
            XCTAssertTrue(announcements.isEmpty)
            observation.cancel()
        }
    }

    func testTheSocketDownDesignFixtureShowsTheOutage() {
        let service = OGSService.previewInstance(socketStatus: .reconnecting)
        let scheduler = ManualScheduler()
        let clock = TestClock()
        let source = ConnectionStatusSource(
            ogs: service,
            path: ConstantNetworkPath.satisfied,
            scheduler: scheduler,
            now: { clock.now }
        )
        source.setVisible(true)
        XCTAssertEqual(source.status, .hidden)
        clock.now += 2
        scheduler.advance()
        XCTAssertEqual(source.status, .reconnecting,
                       "A design fixture that drops the socket shows the outage, for review.")
    }
}
