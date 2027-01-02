import Combine
import XCTest

final class GameControlStateTests: XCTestCase {
    private final class ScoringSocket: OGSWebsocketProtocol {
        var serverEventCallback: ((String, Any?) -> Void)?
        var onConnectTasks: [() -> Void] = []
        var onStatusChanged: (() -> Void)?
        var authenticationConfigProvider: () -> OGSUIConfig? = { nil }
        var authenticated = true
        var opened = true
        var status = OGSWebsocketStatus.connected
        var drift = 0.0
        var latency = 0.0
        var commands: [String] = []
        var removedStonePayloads: [[String: Any]] = []

        func connect() {}
        func close() {}
        func reconnectIfNeeded() {}
        func closeThenReconnect() {}
        func emit(command: String, data: Any?, resultCallback: OGSWebsocketResultCallback?) {
            commands.append(command)
            if command == "game/removed_stones/set", let data = data as? [String: Any] {
                removedStonePayloads.append(data)
            }
        }
    }

    /// Keeps each `game/move` and its callback, so a test can answer it.
    private final class MoveSocket: OGSWebsocketProtocol {
        var serverEventCallback: ((String, Any?) -> Void)?
        var onConnectTasks: [() -> Void] = []
        var onStatusChanged: (() -> Void)?
        var authenticationConfigProvider: () -> OGSUIConfig? = { nil }
        var authenticated = true
        var opened = true
        var status = OGSWebsocketStatus.connected
        var drift = 0.0
        var latency = 0.0
        var moves: [Any?] = []
        var moveCallbacks: [OGSWebsocketResultCallback] = []
        var onGameConnect: (() -> Void)?

        func connect() {}
        func close() {}
        func reconnectIfNeeded() {}
        func closeThenReconnect() {}
        func emit(command: String, data: Any?, resultCallback: OGSWebsocketResultCallback?) {
            if command == "game/connect" { onGameConnect?() }
            guard command == "game/move" else { return }
            moves.append(data)
            if let resultCallback { moveCallbacks.append(resultCallback) }
        }

        func deliver(_ name: String, _ data: Any?) {
            serverEventCallback?(name, data)
        }
    }

    private final class HapticsRecorder: MoveCommitHaptics {
        var events: [String] = []

        func prepare() { events.append("prepare") }
        func playCommit() { events.append("commit") }
        func playRefusal() { events.append("refusal") }
    }

    private final class SpeechRecorder: CountdownSpeaking {
        var spoken: [String] = []

        func prepare() {}
        func speak(_ text: String) { spoken.append(text) }
        func stop() {}
    }

    /// Counts what a board's stone sounds would play.
    private final class SoundCounter {
        var plays = 0
        var schedules = 0

        func makePlayer(_ name: String) -> StoneSoundPlaying? { CountedVoice(counter: self) }
    }

    private final class CountedVoice: StoneSoundPlaying {
        private let counter: SoundCounter
        var currentTime: TimeInterval = 0
        let deviceCurrentTime: TimeInterval = 0
        let duration: TimeInterval = 0.2

        init(counter: SoundCounter) { self.counter = counter }

        func prepareToPlay() -> Bool { true }
        func play() -> Bool {
            counter.plays += 1
            return true
        }
        func play(atTime time: TimeInterval) -> Bool {
            counter.schedules += 1
            return true
        }
        func stop() {}
    }

    private enum Failure: Error {
        case rejected
    }

    private let firstGame = GameID.OGS(1)
    private let secondGame = GameID.OGS(2)
    private let accountID = 100

    func testGameCommandsRequireAPendingStoneAndRespectTheDisplayedBoard() {
        func actions(_ move: Move? = nil, playing: Bool = true, turn: Bool = true, handicap: Bool = false,
                     cancelledInstead: Bool = false, undo: Bool = false, scoring: Bool = false,
                     connected: Bool = true, blocked: Bool = false, preview: Bool = false,
                     estimate: Bool = true) -> Set<GamePlayAction> {
            GamePlayAvailability(isPlaying: playing, turn: turn, inPlay: !scoring,
                                 handicapPlacement: handicap, canCancel: cancelledInstead,
                                 canUndo: playing && !cancelledInstead, hasUndoRequest: undo,
                                 needsScoreAcceptance: scoring, allowsEstimate: estimate,
                                 connected: connected, blocked: blocked, preview: preview, pending: move).actions
        }
        let stone = Move.placeStone(1, 2)
        XCTAssertEqual(actions(), [.enterCoordinate, .pass, .undo, .resign, .estimate])
        for unavailable in [actions(undo: true), actions(preview: true), actions(connected: false),
                            actions(blocked: true), actions(turn: false), actions(playing: false)] {
            XCTAssertFalse(unavailable.contains(.enterCoordinate))
        }
        XCTAssertEqual(actions(stone), [.submit, .clear, .resign, .estimate])
        XCTAssertEqual(actions(.pass), [.resign, .estimate], "Return can never submit a pass")
        XCTAssertEqual(actions(stone, connected: false), [.clear, .estimate])
        XCTAssertEqual(actions(stone, undo: true), [.clear, .resign, .estimate])
        XCTAssertEqual(actions(stone, turn: false), [.clear, .resign, .estimate])
        XCTAssertEqual(actions(stone, preview: true), [])
        XCTAssertEqual(actions(stone, blocked: true), [])
        XCTAssertEqual(actions(playing: false), [.estimate])
        XCTAssertEqual(actions(handicap: true, cancelledInstead: true), [.enterCoordinate, .cancel, .estimate])
        XCTAssertEqual(actions(scoring: true), [.enterCoordinate, .resign, .acceptScore])
        XCTAssertTrue(actions(turn: false, scoring: true).contains(.enterCoordinate))
        for unavailable in [actions(stone, scoring: true), actions(playing: false, scoring: true),
                            actions(scoring: true, blocked: true), actions(scoring: true, preview: true)] {
            XCTAssertFalse(unavailable.contains(.enterCoordinate))
        }
        XCTAssertEqual(actions(scoring: true, connected: false), [])
        XCTAssertFalse(actions(estimate: false).contains(.estimate))
    }

    @MainActor
    func testTypedCoordinatesOnlyPreviewForTheOpeningAccountAndPosition() throws {
        let (game, service, socket) = try liveMoveFixture()
        let user = try XCTUnwrap(service.user?.id)
        let original = game.currentPosition
        let request = GameCoordinateRequest(game: game, accountID: user)
        let state = GameControlState()
        state.updateContext(gameID: game.ID, accountID: user)
        state.coordinateRequest = request
        XCTAssertTrue(request.matches(game, account: user))
        XCTAssertFalse(request.matches(game, account: user + 1))
        let selection = try XCTUnwrap(request.board.candidate("D4"))
        XCTAssertEqual(selection.move, .placeStone(5, 3))
        XCTAssertTrue(selection.position.previousPosition === original)
        state.typedStone = selection.position
        XCTAssertFalse(state.canAutoSubmit(selection.position))
        XCTAssertFalse(state.canAutoSubmit(nil))
        let chosenByClick = try XCTUnwrap(request.board.candidate("D4"))
        XCTAssertTrue(state.canAutoSubmit(chosenByClick.position))
        XCTAssertTrue(game.currentPosition === original)
        XCTAssertNil(request.board.candidate("pass"))
        XCTAssertNil(request.board.candidate("I1"))
        game.currentPosition = selection.position
        XCTAssertFalse(request.matches(game, account: user))
        let occupied = GameCoordinateRequest(game: game, accountID: user)
        XCTAssertNil(occupied.board.candidate("d4"))
        state.updateContext(gameID: game.ID, accountID: nil)
        XCTAssertNil(state.coordinateRequest)
        XCTAssertTrue(socket.moves.isEmpty)
    }

    @MainActor
    func testOtherWindowsSeeAnalysisStepsChangeWithoutALiveMove() throws {
        let (game, _, _) = try liveMoveFixture()
        let live = game.currentPosition
        let tree = game.moveTree
        let controls = AnalysisNavigation(
            moveTree: tree,
            selectedPosition: .constant(live),
            preferredNextPositionByPosition: .constant([:]),
            currentPosition: live
        )
        XCTAssertNil(controls.destination(for: .next))
        var treeChanges = 0, gameChanges = 0
        let a = tree.objectWillChange.sink { treeChanges += 1 }
        let b = game.objectWillChange.sink { gameChanges += 1 }
        defer { a.cancel(); b.cancel() }
        let next = try game.makeMove(move: .placeStone(5, 3), fromAnalyticsPosition: live)
        XCTAssertTrue(game.currentPosition === live)
        XCTAssertTrue(controls.destination(for: .next) === next)
        XCTAssertTrue(next.previousPosition === live)
        XCTAssertEqual(treeChanges, 1)
        XCTAssertEqual(gameChanges, 0)
        let second = try game.position(after: .placeStone(5, 4), from: next)
        XCTAssertNotNil(tree.registerAnalysisLine([second], from: next))
        XCTAssertEqual(treeChanges, 2)

        XCTAssertNotNil(tree.removeBranch(startingAt: next))
        XCTAssertNil(controls.destination(for: .next))
        XCTAssertEqual(treeChanges, 3)
        XCTAssertEqual(gameChanges, 0)
    }

    @MainActor
    func testAnalysisCoordinatesOnlyExtendTheSelectedLocalBranch() throws {
        let (game, service, socket) = try liveMoveFixture()
        let account = try XCTUnwrap(service.user?.id)
        let live = game.currentPosition
        var events = 0
        let observer = game.moveApplied.sink { _ in events += 1 }
        defer { observer.cancel() }

        let request = try XCTUnwrap(AnalysisCoordinateRequest(game: game, account: account, selected: live))
        XCTAssertTrue(request.board.isAnalysis)
        XCTAssertFalse(request.board.matches(game), "A local request cannot become a live submission.")
        XCTAssertNil(request.add("I1", in: game, account: account, selected: live))
        XCTAssertNil(request.add("pass", in: game, account: account, selected: live))
        XCTAssertNil(request.add("D4", in: game, account: account + 1, selected: live))
        XCTAssertNil(request.add("D4", in: game, account: account, selected: nil))
        XCTAssertTrue(game.moveTree.nextPositionsByPosition[ObjectIdentifier(live), default: []].isEmpty)

        let first = try XCTUnwrap(request.add("d4", in: game, account: account, selected: live))
        XCTAssertTrue(first.previousPosition === live)
        XCTAssertEqual(first.lastMove, .placeStone(5, 3))
        XCTAssertNil(request.add("E4", in: game, account: account, selected: first))
        let reply = try XCTUnwrap(AnalysisCoordinateRequest(game: game, account: account, selected: first))
        XCTAssertNil(reply.add("D4", in: game, account: account, selected: first))
        let second = try XCTUnwrap(reply.add("e4", in: game, account: account, selected: first))
        XCTAssertEqual(game.moveTree.variation(to: second)?.moves, [.placeStone(5, 3), .placeStone(5, 4)])
        XCTAssertTrue(game.currentPosition === live)
        XCTAssertEqual(events, 0)
        XCTAssertTrue(socket.moves.isEmpty)

        XCTAssertNotNil(game.moveTree.removeBranch(startingAt: first))
        XCTAssertNil(reply.add("F4", in: game, account: account, selected: first))
        XCTAssertNil(AnalysisCoordinateRequest(game: game, account: account, selected: first))
    }

    @MainActor
    func testAnalysisCoordinatesMarkOccupiedPointsAndEraseWithoutAddingMoves() throws {
        let (game, service, socket) = try liveMoveFixture()
        let user = try XCTUnwrap(service.user?.id)
        let board = try game.makeMove(move: .placeStone(5, 3))
        let d4 = BoardPoint(row: 5, column: 3)
        let c4 = BoardPoint(row: 5, column: 2)
        var tools = AnalysisBoardTools(tool: .letters)
        let request = try XCTUnwrap(AnalysisCoordinateRequest(game: game, account: user,
                                                             selected: board, tools: tools))
        XCTAssertNil(request.board.candidate("C4"))
        XCTAssertNil(request.add("C4", in: game, account: user, selected: board, tools: tools))
        XCTAssertNil(request.board.updatedMarks("I1"))
        XCTAssertTrue(request.matches(game, account: user, selected: board, tools: tools))
        tools.tool = .square
        XCTAssertFalse(request.matches(game, account: user, selected: board, tools: tools))
        tools.tool = .letters
        tools.markups = try XCTUnwrap(request.board.updatedMarks("D4"))
        XCTAssertEqual(tools.markups[d4]?.label, "A")
        XCTAssertFalse(request.matches(game, account: user, selected: board, tools: tools))
        XCTAssertEqual(tools.editing(d4), [:], "Selecting the same tool clears its mark.")
        tools.markups = try XCTUnwrap(tools.editing(c4))
        XCTAssertEqual(tools.markups[c4]?.label, "B")
        tools.tool = .triangle
        tools.markups = try XCTUnwrap(tools.editing(d4))
        XCTAssertEqual(tools.markups[d4], BoardMarkup(shapes: [.triangle]))
        let row = try XCTUnwrap(BoardRowReading(rowNumber: 4, on: board, markups: tools.markups))
        XCTAssertEqual(row.black, "D4")
        XCTAssertEqual(row.marks.map(\.coordinate), ["C4", "D4"])
        XCTAssertEqual(row.marks.map(\.markup), [BoardMarkup(label: "B"), BoardMarkup(shapes: [.triangle])])
        XCTAssertTrue(BoardRowReading(rowNumber: 3, on: board, markups: tools.markups)?.marks.isEmpty == true)
        tools.tool = .eraser
        XCTAssertNil(tools.editing(BoardPoint(row: 0, column: 0)))
        XCTAssertEqual(tools.editing(d4), [c4: BoardMarkup(label: "B")])
        XCTAssertTrue(game.currentPosition === board)
        XCTAssertTrue(game.moveTree.nextPositionsByPosition[ObjectIdentifier(board), default: []].isEmpty)
        XCTAssertTrue(socket.moves.isEmpty)
    }

    @MainActor
    func testAnalysisCoordinatesRejectPlaybackAndAnotherWindowsCopyOfTheGame() throws {
        var payload = try liveGamePayload()
        payload["disable_analysis"] = true
        let (game, service, _) = try openWindow(on: payload)
        XCTAssertFalse(game.analysisAvailable)
        XCTAssertNil(AnalysisCoordinateRequest(game: game, account: service.user?.id, selected: game.currentPosition))

        let (other, otherService, _) = try liveMoveFixture()
        let account = try XCTUnwrap(otherService.user?.id)
        let sameID = Game(ogsGame: try XCTUnwrap(other.gameData))
        let position = other.currentPosition
        let request = try XCTUnwrap(AnalysisCoordinateRequest(game: other, account: account, selected: position))
        XCTAssertEqual(sameID.ID, other.ID)
        XCTAssertNil(request.add("A1", in: sameID, account: account, selected: position))
        XCTAssertNil(request.add("A1", in: other, account: account, selected: sameID.currentPosition))
        other.moveTree = MoveTree(position: position)
        XCTAssertNil(request.add("A1", in: other, account: account, selected: position))
        let replacement = try XCTUnwrap(AnalysisCoordinateRequest(game: other, account: account, selected: position))
        position.nextToMove = .white
        XCTAssertNil(replacement.add("A1", in: other, account: account, selected: position))
    }

    @MainActor
    func testTypedAndPointerHandicapPlacementsKeepBlackOnMoveUntilTheLastStone() throws {
        var payload = try liveGamePayload()
        payload["handicap"] = 3
        payload["free_handicap_placement"] = true
        let (game, _, socket) = try openWindow(on: payload)
        for (i, name) in ["D4", "D6", "F4"].enumerated() {
            let original = game.currentPosition
            let request = BoardCoordinateRequest(game: game)
            XCTAssertEqual(request.placementRule == .freeHandicap, i < 2)
            let typed = try XCTUnwrap(request.candidate(name))
            let point = try XCTUnwrap(BoardPoint(coordinate: name, width: original.width, height: original.height))
            let clicked = try XCTUnwrap(point.placement(on: original, rule: game.placementRule(from: original)))
            let next: StoneColor = i < 2 ? .black : .white
            for preview in [typed.position, clicked] {
                XCTAssertEqual(preview.nextToMove, next)
                XCTAssertEqual(preview[point.row, point.column], .hasStone(.black))
                XCTAssertTrue(preview.previousPosition === original)
            }
            XCTAssertTrue(game.currentPosition === original)
            let applied = try game.makeMove(move: typed.move)
            XCTAssertEqual(applied.nextToMove, next)
            XCTAssertNil(BoardCoordinateRequest(game: game).candidate(name))
            XCTAssertFalse(request.matches(game))
        }
        XCTAssertTrue(socket.moves.isEmpty)
    }

    func testScoringCoordinatesAndBoardReadingAgreeOnDeadStonesAndNeutralPoints() throws {
        let board = BoardPosition(width: 10, height: 2)
        board[1, 0] = .hasStone(.black)
        board[1, 1] = .hasStone(.black)
        board[1, 3] = .hasStone(.white)
        board[1, 9] = .hasStone(.white)
        let marks: Set<[Int]> = [[1, 3], [1, 2], [0, 9]]
        board.removedStones = marks
        let row = try XCTUnwrap(BoardRowReading(rowNumber: 1, on: board))
        XCTAssertEqual(row.black, "A1, B1")
        XCTAssertEqual(row.white, "D1, K1")
        XCTAssertEqual(row.dead, "D1")
        XCTAssertEqual(row.neutral, "C1")
        XCTAssertEqual(BoardRowReading(rowNumber: 2, on: board)?.neutral, "K2")
        XCTAssertNil(BoardRowReading(rowNumber: 0, on: board))
        XCTAssertNil(BoardRowReading(rowNumber: 3, on: board))

        func select(_ name: String, _ scope: StoneRemovalOption = .toggleGroup) -> ScoringSelection? {
            ScoringSelection(coordinate: name, option: scope, on: board)
        }
        let black = try XCTUnwrap(select(" b1 "))
        XCTAssertEqual(black.points, [[1, 0], [1, 1]])
        XCTAssertEqual(black.coordinates(on: board), row.black)
        XCTAssertEqual(black.state, .hasStone(.black))
        XCTAssertFalse(black.restoring)
        XCTAssertEqual(select("B1", .toggleSinglePoint)?.points, [[1, 1]])
        let white = try XCTUnwrap(select("D1"))
        XCTAssertEqual(white.points, [[1, 3]], "Leave the live white stone at K1 alone")
        XCTAssertEqual(white.state, .hasStone(.white))
        XCTAssertTrue(white.restoring)
        let neutral = try XCTUnwrap(select("K2"))
        XCTAssertEqual(neutral.state, .empty)
        XCTAssertTrue(neutral.restoring)
        XCTAssertEqual(neutral.coordinates(on: board), "K2, C1")
        XCTAssertFalse(try XCTUnwrap(select("A2")).restoring)
        for invalid in ["I1", "L2", "A0", "A3", "pass", "A1, B1"] {
            XCTAssertNil(select(invalid))
        }
        XCTAssertEqual(board.removedStones, marks)
    }

    @MainActor
    func testReviewingScoringByCoordinateNeverPlaysAndRejectsAStaleProposal() throws {
        let (game, service, socket, _) = try scoringFixture()
        let account = try XCTUnwrap(service.user?.id)
        let original = game.currentPosition
        let marks: Set<[Int]> = [[1, 2]]
        original.removedStones = marks
        let request = GameCoordinateRequest(game: game, accountID: account)
        XCTAssertTrue(request.isScoring)
        XCTAssertFalse(game.isUserTurn, "Scoring is available to both players")
        XCTAssertTrue(request.matches(game, account: account))
        XCTAssertNil(request.board.candidate("A1"))
        let selection = try XCTUnwrap(ScoringSelection(coordinate: "A1", option: .toggleSinglePoint, on: original))
        XCTAssertEqual(request.reviewedPoints(selection, in: game, account: account), [[original.height - 1, 0]])
        XCTAssertNil(request.reviewedPoints(selection, in: game, account: account + 1))
        original.removedStones = []
        XCTAssertNil(request.reviewedPoints(selection, in: game, account: account))
        original.removedStones = marks
        XCTAssertNil(request.reviewedPoints(selection, in: game, account: account), "A new proposal needs a new review")
        let reopened = GameCoordinateRequest(game: game, accountID: account)
        game.gamePhase = .play
        XCTAssertNil(reopened.reviewedPoints(selection, in: game, account: account))
        XCTAssertFalse(socket.commands.contains { $0 == "game/move" || $0.contains("/removed_stones/") })
    }

    @MainActor
    func testSendingReviewedPointsEndsTheOtherWindowsReviewWithoutAcceptingTheScore() throws {
        let (game, service, socket, _) = try scoringFixture()
        let account = try XCTUnwrap(service.user?.id)
        let board = game.currentPosition
        let point = [board.height - 1, 0]
        board.removedStones = [point]
        let other = GameControlState(), sender = GameControlState()
        other.observeScoring(for: game, using: service)
        other.coordinateRequest = GameCoordinateRequest(game: game, accountID: account)
        let review = GameCoordinateRequest(game: game, accountID: account)
        let selection = try XCTUnwrap(ScoringSelection(coordinate: "A1", option: .toggleSinglePoint, on: board))
        let approved = try XCTUnwrap(review.reviewedPoints(selection, in: game, account: account))
        XCTAssertTrue(selection.restoring)
        XCTAssertNotNil(other.coordinateRequest)
        XCTAssertTrue(socket.removedStonePayloads.isEmpty)
        let initial = socket.commands.count
        sender.toggleRemovedStones(approved, game: game, using: service) {}
        XCTAssertNil(other.coordinateRequest)
        XCTAssertEqual(Array(socket.commands.dropFirst(initial)), ["game/removed_stones/set"])
        let payload = try XCTUnwrap(socket.removedStonePayloads.first)
        XCTAssertEqual(payload["removed"] as? Int, 0)
        XCTAssertEqual(payload["stones"] as? String, BoardPosition.positionString(fromPoints: [point]))
        XCTAssertEqual(board.removedStones, [point], "Wait for OGS before changing the proposal")
    }

    @MainActor
    func testScoringConfirmationIsBoundToTheProposalAndPhase() throws {
        let (game, service, socket, _) = try scoringFixture()
        let points: Set<[Int]> = [[1, 2]]
        game.currentPosition.removedStones = points
        game.removedStonesAccepted = [:]
        let action = GameControlConfirmation.Kind.acceptScore(
            position: ObjectIdentifier(game.currentPosition), stones: points
        )
        let state = GameControlState()
        state.confirm(action, gameID: game.ID, accountID: service.user?.id)
        XCTAssertTrue(action.applies(to: game))
        game.currentPosition.removedStones = [[2, 3]]
        XCTAssertFalse(action.applies(to: game))
        game.currentPosition.removedStones = points
        game.removedStonesAccepted[try XCTUnwrap(game.userStoneColor)] = points
        XCTAssertFalse(action.applies(to: game))
        game.removedStonesAccepted = [:]
        game.gamePhase = .play
        XCTAssertFalse(action.applies(to: game))
        XCTAssertFalse(socket.commands.contains("game/removed_stones/accept"))
    }

    @MainActor
    func testDelayedEstimateCannotReturnAfterAMoveAndUndoToTheSamePosition() throws {
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: firstGame)
        game.gamePhase = .play
        let position = game.currentPosition
        let positionRevision = position.scoringRevision
        let state = GameControlState()
        let service = OGSService(previewState: .init())
        state.updateContext(gameID: game.ID, accountID: service.user?.id)
        let finished = expectation(description: "Delayed estimate finishes")
        let observation = state.$isBusy.dropFirst().filter { !$0 }.prefix(1)
            .sink { _ in finished.fulfill() }
        defer { observation.cancel() }

        // Use the existing per-game worker queue to delay the real estimator.
        let queue = game.computeQueue
        queue.suspend()
        var suspended = true
        defer { if suspended { queue.resume() } }
        state.estimateTerritory(game: game, using: service)
        XCTAssertTrue(state.isBusy)
        try game.makeMove(move: .placeStone(2, 2))
        game.undoLastMoves(count: 1)
        XCTAssertTrue(game.currentPosition === position)
        XCTAssertEqual(position.scoringRevision, positionRevision,
                       "Position identity and its own revision cannot detect the intervening move")

        queue.resume()
        suspended = false
        // The real estimator runs here, and a busy CI runner can take tens of
        // seconds; the test is about the result, not its speed.
        wait(for: [finished], timeout: 60)
        XCTAssertFalse(state.isBusy)
        XCTAssertNil(position.estimatedScores, "Undo must not revive an estimate requested before the move")
    }

    /// Entering Analyze, or picking a variation or a move in chat, gives the
    /// board to something else. An estimate asked for just before must not
    /// land on it afterwards: in Analyze nothing could clear it, and the
    /// board would take no stones.
    @MainActor
    func testAPendingEstimateIsDroppedWhenTheBoardGoesToSomethingElse() throws {
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: firstGame)
        game.gamePhase = .play
        let position = game.currentPosition
        let state = GameControlState()
        let service = OGSService(previewState: .init())
        state.updateContext(gameID: game.ID, accountID: service.user?.id)

        // Use the game's worker queue to hold the real estimator back.
        let queue = game.computeQueue
        queue.suspend()
        var suspended = true
        defer { if suspended { queue.resume() } }
        state.estimateTerritory(game: game, using: service)
        XCTAssertTrue(state.isBusy)
        // A second ask is refused while the first is pending, and must not
        // make the first one impossible to drop.
        state.estimateTerritory(game: game, using: service)

        state.cancelPendingEstimate()
        XCTAssertFalse(state.isBusy, "The row is free again at once")

        queue.resume()
        suspended = false
        let settled = expectation(description: "The worker queue drains")
        queue.async { DispatchQueue.main.async { settled.fulfill() } }
        wait(for: [settled], timeout: 60)
        XCTAssertNil(position.estimatedScores, "The estimate that was on its way never lands")

        // Any other request is not an estimate, and stays.
        let response = PassthroughSubject<Int, Never>()
        XCTAssertTrue(state.performRequest(
            gameID: game.ID, accountID: service.user?.id,
            publisher: { response }, receiveValue: { _ in }
        ))
        state.cancelPendingEstimate()
        XCTAssertTrue(state.isBusy, "Only an estimate is dropped")
        response.send(1)
        let finished = expectation(description: "The other request finishes")
        DispatchQueue.main.async { finished.fulfill() }
        wait(for: [finished], timeout: 10)
        XCTAssertFalse(state.isBusy)

        // An estimate that is left alone still arrives.
        let arrived = expectation(description: "An estimate left alone arrives")
        let observation = position.$estimatedScores.compactMap { $0 }.prefix(1).sink { _ in arrived.fulfill() }
        defer { observation.cancel() }
        state.estimateTerritory(game: game, using: service)
        wait(for: [arrived], timeout: 60)
        XCTAssertNotNil(position.estimatedScores)
    }

    /// Stepping through moves in Analyze asks for an estimate at every
    /// position. Each runs for a few tenths of a second on the game's one
    /// worker queue and cannot be stopped, so only the position still
    /// selected is estimated.
    @MainActor
    func testSteppingThroughPositionsEstimatesOnlyTheOneStillSelected() throws {
        final class Runs: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            var value: Int { lock.withLock { count } }
            func add() { lock.withLock { count += 1 } }
        }
        let runs = Runs()
        let counting: BoardPosition.TerritoryEstimator = { _, _, _, _ in runs.add() }
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: firstGame)
        var positions = [game.currentPosition]
        for step in 0..<5 {
            positions.append(try positions[step].makeMove(move: .placeStone(step, step)))
        }
        let estimate = AnalysisEstimate()
        let queue = game.computeQueue
        queue.suspend()
        var suspended = true
        defer { if suspended { queue.resume() } }
        for position in positions {
            estimate.estimate(position, on: queue, estimator: counting)
        }

        let arrived = expectation(description: "The estimate of the selected position arrives")
        let observation = estimate.$result.compactMap { $0 }.prefix(1).sink { _ in arrived.fulfill() }
        defer { observation.cancel() }
        queue.resume()
        suspended = false
        wait(for: [arrived], timeout: 10)
        queue.sync {}
        XCTAssertEqual(runs.value, 1, "The positions passed on the way are not estimated")
        let last = try XCTUnwrap(positions.last)
        XCTAssertTrue(estimate.result?.position === last)
        // The counting estimator marks nothing, so the stones stand as their
        // own: five moves, Black three and White two. The game has no rules
        // loaded, so no komi: Black by one.
        XCTAssertEqual(estimate.difference(for: last, in: game), -1)

        // Closing the chip gives up an estimate that waits its turn. The
        // position has stones of both colours, so the estimator would run.
        queue.suspend()
        suspended = true
        estimate.estimate(positions[2], on: queue, estimator: counting)
        estimate.clear()
        queue.resume()
        suspended = false
        queue.sync {}
        XCTAssertEqual(runs.value, 1)
    }

    /// The estimate of a position selected in Analyze belongs to the screen
    /// that asked: it follows the selection, shows only for the position it
    /// was made of, and never marks the position the game shares.
    @MainActor
    func testAnalysisEstimateFollowsTheSelectionWithoutMarkingThePosition() throws {
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: firstGame)
        let first = game.currentPosition
        // Stones of both colours, so the real estimator runs.
        let second = try first.makeMove(move: .placeStone(2, 2)).makeMove(move: .placeStone(6, 6))
        let estimate = AnalysisEstimate()
        XCTAssertFalse(estimate.isActive)
        XCTAssertNil(estimate.board(for: first))

        // Use the game's worker queue to hold the real estimator back.
        let queue = game.computeQueue
        queue.suspend()
        var suspended = true
        defer { if suspended { queue.resume() } }
        estimate.estimate(first, on: queue)
        XCTAssertTrue(estimate.isActive, "The chip shows while the estimate is on its way")
        XCTAssertNil(estimate.board(for: first))
        XCTAssertNil(estimate.difference(for: first, in: game))
        // The selection moves on before the first answer comes.
        estimate.estimate(second, on: queue)

        let arrived = expectation(description: "The estimate of the selected position arrives")
        let observation = estimate.$result.compactMap { $0 }.prefix(1).sink { _ in arrived.fulfill() }
        defer { observation.cancel() }
        queue.resume()
        suspended = false
        // The real estimator runs here; the test is about the result, not its speed.
        wait(for: [arrived], timeout: 60)
        XCTAssertTrue(estimate.result?.position === second, "The answer for the earlier selection is dropped")
        XCTAssertNil(estimate.board(for: first))
        let drawn = try XCTUnwrap(estimate.board(for: second))
        XCTAssertFalse(drawn === second)
        XCTAssertNotNil(drawn.estimatedScores)
        XCTAssertEqual(drawn.board, second.board)
        XCTAssertEqual(estimate.difference(for: second, in: game),
                       game.estimatedScoreDifference(try XCTUnwrap(drawn.estimatedScores), of: second))
        XCTAssertNil(first.estimatedScores, "Analyze never marks the game's own positions")
        XCTAssertNil(second.estimatedScores)

        // Selecting another position takes the old estimate off the board at once.
        estimate.estimate(first, on: queue)
        XCTAssertTrue(estimate.isActive)
        XCTAssertNil(estimate.result)
        XCTAssertNil(estimate.board(for: second))

        // Closing the chip drops an answer that is still on its way.
        estimate.clear()
        XCTAssertFalse(estimate.isActive)
        let settled = expectation(description: "The worker queue drains")
        queue.async { DispatchQueue.main.async { settled.fulfill() } }
        wait(for: [settled], timeout: 60)
        XCTAssertNil(estimate.result)
        XCTAssertNil(estimate.board(for: first))
        XCTAssertNil(first.estimatedScores)
    }

    /// The Estimate chip's tap clears the estimate the board shows and drops
    /// a second one asked for while the first showed, which used to land
    /// after it.
    @MainActor
    func testClearingTheEstimateDropsOneStillOnItsWay() throws {
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: firstGame)
        game.gamePhase = .play
        let position = game.currentPosition
        let state = GameControlState()
        let service = OGSService(previewState: .init())
        state.updateContext(gameID: game.ID, accountID: service.user?.id)
        // Entering the play phase clears removed stones a turn later, which
        // moves the scoring revision an estimate is checked against.
        let phaseSettled = expectation(description: "The play phase has settled")
        DispatchQueue.main.async { DispatchQueue.main.async { phaseSettled.fulfill() } }
        wait(for: [phaseSettled], timeout: 10)

        let arrived = expectation(description: "The first estimate arrives")
        let observation = position.$estimatedScores.compactMap { $0 }.prefix(1).sink { _ in arrived.fulfill() }
        state.estimateTerritory(game: game, using: service)
        wait(for: [arrived], timeout: 60)
        observation.cancel()
        let idle = expectation(description: "The request has finished")
        DispatchQueue.main.async { idle.fulfill() }
        wait(for: [idle], timeout: 10)
        XCTAssertFalse(state.isBusy)
        XCTAssertFalse(state.blocksGameActions, "More > Estimate score is enabled while an estimate shows")

        let queue = game.computeQueue
        queue.suspend()
        var suspended = true
        defer { if suspended { queue.resume() } }
        state.estimateTerritory(game: game, using: service)
        XCTAssertTrue(state.isBusy, "A second estimate is accepted while the first shows")
        XCTAssertNotNil(position.estimatedScores, "The first estimate is still on the board, so its chip shows")
        state.clearEstimate(of: game)
        XCTAssertNil(position.estimatedScores)
        XCTAssertFalse(state.isBusy, "The row is free again at once")
        queue.resume()
        suspended = false
        let settled = expectation(description: "The worker queue drains")
        queue.async { DispatchQueue.main.async { DispatchQueue.main.async { settled.fulfill() } } }
        wait(for: [settled], timeout: 60)
        XCTAssertNil(position.estimatedScores, "An estimate the chip cleared stays cleared")
    }

    /// When Analyze takes the board, a screen ends its own estimate of the
    /// game, and not one another window on the same game asked for: that one
    /// stays with its window, and Analyze's board leaves it out.
    @MainActor
    func testAnalyzeEndsOnlyThisScreensOwnEstimate() throws {
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: firstGame)
        game.gamePhase = .play
        let position = game.currentPosition
        let service = OGSService(previewState: .init())
        let thisWindow = GameControlState()
        let otherWindow = GameControlState()
        for state in [thisWindow, otherWindow] {
            state.updateContext(gameID: game.ID, accountID: service.user?.id)
        }
        let phaseSettled = expectation(description: "The play phase has settled")
        DispatchQueue.main.async { DispatchQueue.main.async { phaseSettled.fulfill() } }
        wait(for: [phaseSettled], timeout: 10)

        func estimate(in state: GameControlState) {
            let arrived = expectation(description: "The estimate arrives")
            let observation = position.$estimatedScores.compactMap { $0 }.prefix(1).sink { _ in arrived.fulfill() }
            state.estimateTerritory(game: game, using: service)
            wait(for: [arrived], timeout: 60)
            observation.cancel()
        }

        // Another window's estimate stays.
        estimate(in: otherWindow)
        thisWindow.endOwnEstimate(of: game)
        XCTAssertNotNil(position.estimatedScores, "Another window's estimate is not taken from it")

        // This screen's own ends.
        position.estimatedScores = nil
        estimate(in: thisWindow)
        otherWindow.endOwnEstimate(of: game)
        XCTAssertNotNil(position.estimatedScores)
        thisWindow.endOwnEstimate(of: game)
        XCTAssertNil(position.estimatedScores, "This screen's estimate ends when Analyze takes the board")

        // An estimate another window put in place of this screen's stays.
        estimate(in: thisWindow)
        var replacement = Array(repeating: Array(repeating: PointState.empty, count: 9), count: 9)
        replacement[0][0] = .hasStone(.white)
        position.estimatedScores = replacement
        thisWindow.endOwnEstimate(of: game)
        XCTAssertEqual(position.estimatedScores, replacement)

        // One still on its way is dropped.
        position.estimatedScores = nil
        let queue = game.computeQueue
        queue.suspend()
        var suspended = true
        defer { if suspended { queue.resume() } }
        thisWindow.estimateTerritory(game: game, using: service)
        XCTAssertTrue(thisWindow.isBusy)
        thisWindow.endOwnEstimate(of: game)
        XCTAssertFalse(thisWindow.isBusy)
        queue.resume()
        suspended = false
        let settled = expectation(description: "The worker queue drains")
        queue.async { DispatchQueue.main.async { DispatchQueue.main.async { settled.fulfill() } } }
        wait(for: [settled], timeout: 60)
        XCTAssertNil(position.estimatedScores)
    }

    @MainActor
    func testDelayedRequestKeepsBusyStateAndPreventsAnotherCommand() {
        let state = GameControlState()
        let response = PassthroughSubject<Int, Failure>()
        var commandCount = 0
        var receivedValues: [Int] = []
        let received = expectation(description: "Authoritative response")

        XCTAssertTrue(state.performRequest(
            gameID: firstGame,
            accountID: accountID,
            publisher: {
                commandCount += 1
                return response
            },
            receiveValue: {
                receivedValues.append($0)
                received.fulfill()
            }
        ))
        // A replacement control row reuses this owner and the same context.
        state.updateContext(gameID: firstGame, accountID: accountID)
        XCTAssertTrue(state.isBusy)
        XCTAssertFalse(state.performRequest(
            gameID: firstGame,
            accountID: accountID,
            publisher: {
                commandCount += 1
                return response
            },
            receiveValue: { _ in XCTFail("Duplicate command completed") }
        ))
        XCTAssertEqual(commandCount, 1)

        response.send(42)
        wait(for: [received], timeout: 1)
        XCTAssertEqual(receivedValues, [42])
        XCTAssertFalse(state.isBusy)
    }

    @MainActor
    func testQueuedOldResponseCannotClearTheNextGamesRequest() {
        let state = GameControlState()
        let firstResponse = PassthroughSubject<Int, Failure>()
        let secondResponse = PassthroughSubject<Int, Failure>()
        var cancelledObservations = 0
        var oldCallbacks = 0
        state.performRequest(
            gameID: firstGame,
            accountID: accountID,
            publisher: { firstResponse },
            receiveValue: { _ in oldCallbacks += 1 },
            receiveFailure: { _ in oldCallbacks += 1 },
            onCancel: { cancelledObservations += 1 }
        )
        // The response is queued for the main thread when the game changes.
        firstResponse.send(10)
        state.updateContext(gameID: secondGame, accountID: accountID)
        let received = expectation(description: "New game's response")
        state.performRequest(
            gameID: secondGame,
            accountID: accountID,
            publisher: { secondResponse },
            receiveValue: { _ in received.fulfill() }
        )
        drainMainQueue()

        XCTAssertEqual(cancelledObservations, 1)
        XCTAssertEqual(oldCallbacks, 0)
        XCTAssertTrue(state.isBusy)
        secondResponse.send(20)
        wait(for: [received], timeout: 1)
        XCTAssertFalse(state.isBusy)
    }

    @MainActor
    func testFailureReleasesBusyStateAndAllowsRetry() {
        let state = GameControlState()
        let response = PassthroughSubject<Int, Failure>()
        let failed = expectation(description: "Rejected request")
        state.performRequest(
            gameID: firstGame,
            accountID: accountID,
            publisher: { response },
            receiveValue: { _ in XCTFail("Failed request produced a value") },
            receiveFailure: { _ in failed.fulfill() }
        )
        response.send(completion: .failure(.rejected))
        wait(for: [failed], timeout: 1)
        XCTAssertFalse(state.isBusy)

        let retry = PassthroughSubject<Int, Failure>()
        XCTAssertTrue(state.performRequest(
            gameID: firstGame,
            accountID: accountID,
            publisher: { retry },
            receiveValue: { _ in }
        ))
        XCTAssertTrue(state.isBusy)
    }

    @MainActor
    func testSameGameRetainsPresentationButGameOrAccountChangesDismissIt() {
        let state = GameControlState()
        state.presentRematch(
            OGSChallengeSampleData.sampleChallengeTemplate,
            gameID: firstGame,
            accountID: accountID
        )
        let rematchID = state.rematchPresentation?.id
        state.updateContext(gameID: firstGame, accountID: accountID)
        XCTAssertEqual(state.rematchPresentation?.id, rematchID)
        XCTAssertNotNil(state.rematchPresentation)

        state.updateContext(gameID: secondGame, accountID: accountID)
        XCTAssertNil(state.rematchPresentation)
        state.confirm(.pass, gameID: secondGame, accountID: accountID)
        let confirmationID = state.confirmation?.id
        state.updateContext(gameID: secondGame, accountID: accountID)
        XCTAssertEqual(state.confirmation?.id, confirmationID)
        XCTAssertNotNil(state.confirmation)

        state.updateContext(gameID: secondGame, accountID: accountID + 1)
        XCTAssertNil(state.confirmation)
        XCTAssertFalse(state.matches(gameID: secondGame, accountID: accountID))
    }

    @MainActor
    func testAccountChangeCancelsObservationWithoutAcceptingItsResponse() {
        let state = GameControlState()
        let response = PassthroughSubject<Int, Failure>()
        var cancellations = 0
        var received = 0
        state.performRequest(
            gameID: firstGame,
            accountID: accountID,
            publisher: { response },
            receiveValue: { _ in received += 1 },
            onCancel: { cancellations += 1 }
        )
        state.updateContext(gameID: firstGame, accountID: nil)
        response.send(42)
        drainMainQueue()

        XCTAssertFalse(state.isBusy)
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(received, 0)
    }

    @MainActor
    func testScoringTimeoutIsUnconfirmedAndDoesNotResendOrClearSelection() {
        let deadline = PassthroughSubject<Void, Never>()
        let state = GameControlState(scoringDeadline: {
            deadline.eraseToAnyPublisher()
        })
        let echo = PassthroughSubject<Void, Error>()
        let snapshot = PassthroughSubject<Void, Error>()
        let connection = CurrentValueSubject<OGSWebsocketStatus, Never>(.connected)
        var commandCount = 0
        var selectedPoints: Set<[Int]> = [[1, 2]]
        func submit() -> Bool {
            state.performScoringRequest(
                gameID: firstGame, accountID: accountID,
                confirmation: echo.eraseToAnyPublisher(),
                connection: connection.eraseToAnyPublisher(),
                snapshot: { snapshot.eraseToAnyPublisher() },
                send: { commandCount += 1 }, refresh: {},
                onConfirmed: { selectedPoints.removeAll() }
            )
        }
        XCTAssertTrue(submit())
        XCTAssertFalse(submit())
        deadline.send(())
        drainMainQueue()

        XCTAssertFalse(state.isBusy)
        XCTAssertTrue(state.requiresScoringRefresh)
        XCTAssertTrue(state.blocksGameActions)
        XCTAssertEqual(state.scoringNotice, .unconfirmed)
        XCTAssertEqual(selectedPoints, [[1, 2]])
        XCTAssertFalse(submit(), "A timeout does not make a toggle safe to retry.")
        XCTAssertEqual(commandCount, 1)
        echo.send(())
        drainMainQueue()
        XCTAssertTrue(state.requiresScoringRefresh, "A late command echo is not a new snapshot.")
        XCTAssertEqual(selectedPoints, [[1, 2]])
    }

    @MainActor
    func testAuthoritativeSnapshotAndDeadlineCannotLeaveRecoveryLockedInEitherOrder() {
        for snapshotFirst in [true, false] {
            let deadline = PassthroughSubject<Void, Never>()
            let state = GameControlState(scoringDeadline: { deadline.eraseToAnyPublisher() })
            let echo = PassthroughSubject<Void, Error>()
            let snapshot = PassthroughSubject<Void, Error>()
            let connection = CurrentValueSubject<OGSWebsocketStatus, Never>(.connected)
            var commands = 0
            var confirmations = 0
            state.performScoringRequest(
                gameID: firstGame, accountID: accountID,
                confirmation: echo.eraseToAnyPublisher(),
                connection: connection.eraseToAnyPublisher(),
                snapshot: { snapshot.eraseToAnyPublisher() },
                send: { commands += 1 },
                refresh: { XCTFail("An unsolicited snapshot needs no manual refresh.") },
                onConfirmed: { confirmations += 1 }
            )
            // Both events arrive before their queued main-thread handling.
            // In particular, gamedata can replace the original BoardPosition
            // before its old removed-stones waiter reaches the deadline.
            if snapshotFirst {
                snapshot.send(())
                deadline.send(())
            } else {
                deadline.send(())
                snapshot.send(())
            }
            drainMainQueue()
            XCTAssertFalse(state.blocksGameActions)
            XCTAssertEqual(state.scoringNotice, .refreshed)
            XCTAssertEqual(commands, 1)
            XCTAssertEqual(confirmations, 0)
            deadline.send(())
            drainMainQueue()
            XCTAssertFalse(state.blocksGameActions, "A settled recovery cannot be relocked by a late timeout.")
        }
    }

    @MainActor
    func testQueuedPassiveSnapshotCannotUnlockNewEpisodeAfterReturningToSameContext() {
        for switchesAccount in [false, true] {
            let deadline = PassthroughSubject<Void, Never>()
            let state = GameControlState(scoringDeadline: { deadline.eraseToAnyPublisher() })
            let oldEcho = PassthroughSubject<Void, Error>()
            let oldSnapshot = PassthroughSubject<Void, Error>()
            let connection = CurrentValueSubject<OGSWebsocketStatus, Never>(.connected)
            state.performScoringRequest(
                gameID: firstGame, accountID: accountID,
                confirmation: oldEcho.eraseToAnyPublisher(),
                connection: connection.eraseToAnyPublisher(),
                snapshot: { oldSnapshot.eraseToAnyPublisher() }, send: {}, refresh: {}
            )
            deadline.send(())
            drainMainQueue()
            oldSnapshot.send(())
            state.updateContext(
                gameID: switchesAccount ? firstGame : secondGame,
                accountID: switchesAccount ? accountID + 1 : accountID
            )
            let newEcho = PassthroughSubject<Void, Error>()
            let newSnapshot = PassthroughSubject<Void, Error>()
            state.performScoringRequest(
                gameID: firstGame, accountID: accountID,
                confirmation: newEcho.eraseToAnyPublisher(),
                connection: connection.eraseToAnyPublisher(),
                snapshot: { newSnapshot.eraseToAnyPublisher() }, send: {}, refresh: {}
            )
            drainMainQueue()
            XCTAssertTrue(state.isBusy)
            XCTAssertNil(state.scoringNotice)
            oldSnapshot.send(())
            drainMainQueue()
            XCTAssertTrue(state.isBusy)
            newEcho.send(())
            drainMainQueue()
            XCTAssertFalse(state.blocksGameActions)
        }
    }

    @MainActor
    func testScoringRefreshSubscribesBeforeRequestAndUnlocksWithoutResending() {
        let deadline = PassthroughSubject<Void, Never>()
        let state = GameControlState(scoringDeadline: {
            deadline.eraseToAnyPublisher()
        })
        let echo = PassthroughSubject<Void, Error>()
        let snapshot = PassthroughSubject<Void, Error>()
        let connection = CurrentValueSubject<OGSWebsocketStatus, Never>(.connected)
        var commandCount = 0
        var refreshCount = 0
        var confirmedCommands = 0
        state.performScoringRequest(
            gameID: firstGame, accountID: accountID,
            confirmation: echo.eraseToAnyPublisher(),
            connection: connection.eraseToAnyPublisher(),
            snapshot: { snapshot.eraseToAnyPublisher() },
            send: { commandCount += 1 },
            refresh: {
                refreshCount += 1
                snapshot.send(())
            },
            onConfirmed: { confirmedCommands += 1 }
        )
        deadline.send(())
        drainMainQueue()
        state.refreshScoringState()
        XCTAssertTrue(state.isBusy)
        XCTAssertTrue(state.blocksGameActions)
        state.refreshScoringState()
        drainMainQueue()

        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(commandCount, 1)
        XCTAssertEqual(confirmedCommands, 0, "Refreshing does not claim the old command succeeded.")
        XCTAssertFalse(state.blocksGameActions)
        XCTAssertEqual(state.scoringNotice, .refreshed)
        state.dismissScoringNotice()
        XCTAssertNil(state.scoringNotice)
    }

    @MainActor
    func testScoringDisconnectAndRefreshTimeoutKeepRecoveryAvailable() {
        let deadline = PassthroughSubject<Void, Never>()
        let state = GameControlState(scoringDeadline: {
            deadline.eraseToAnyPublisher()
        })
        let echo = PassthroughSubject<Void, Error>()
        let snapshot = PassthroughSubject<Void, Error>()
        let connection = CurrentValueSubject<OGSWebsocketStatus, Never>(.connected)
        var refreshCount = 0
        state.performScoringRequest(
            gameID: firstGame, accountID: accountID,
            confirmation: echo.eraseToAnyPublisher(),
            connection: connection.eraseToAnyPublisher(),
            snapshot: { snapshot.eraseToAnyPublisher() }, send: {},
            refresh: { refreshCount += 1 }
        )
        connection.send(.reconnecting)
        drainMainQueue()
        XCTAssertFalse(state.isBusy)
        XCTAssertEqual(state.scoringNotice, .unconfirmed)
        state.dismissScoringNotice()
        XCTAssertEqual(state.scoringNotice, .unconfirmed)

        connection.send(.connected)
        state.refreshScoringState()
        XCTAssertTrue(state.isBusy)
        XCTAssertEqual(state.scoringNotice, .refreshing)
        deadline.send(())
        drainMainQueue()
        XCTAssertFalse(state.isBusy)
        XCTAssertTrue(state.requiresScoringRefresh)
        XCTAssertEqual(state.scoringNotice, .unconfirmed)
        state.refreshScoringState()
        XCTAssertEqual(refreshCount, 2)
        snapshot.send(())
        drainMainQueue()
        XCTAssertFalse(state.blocksGameActions)
    }

    @MainActor
    func testScoringRefreshFailureRemainsUnconfirmedAndRetryable() {
        let deadline = PassthroughSubject<Void, Never>()
        let state = GameControlState(scoringDeadline: {
            deadline.eraseToAnyPublisher()
        })
        let echo = PassthroughSubject<Void, Error>()
        let snapshot = PassthroughSubject<Void, Error>()
        let connection = CurrentValueSubject<OGSWebsocketStatus, Never>(.connected)
        state.performScoringRequest(
            gameID: firstGame, accountID: accountID,
            confirmation: echo.eraseToAnyPublisher(),
            connection: connection.eraseToAnyPublisher(),
            snapshot: { snapshot.eraseToAnyPublisher() }, send: {}, refresh: {}
        )
        echo.send(completion: .failure(Failure.rejected))
        drainMainQueue()
        state.refreshScoringState()
        snapshot.send(completion: .failure(Failure.rejected))
        drainMainQueue()
        XCTAssertFalse(state.isBusy)
        XCTAssertTrue(state.blocksGameActions)
        XCTAssertEqual(state.scoringNotice, .unconfirmed)
    }

    @MainActor
    func testQueuedScoringRefreshCannotUnlockAnotherGamesRequest() {
        let deadline = PassthroughSubject<Void, Never>()
        let state = GameControlState(scoringDeadline: {
            deadline.eraseToAnyPublisher()
        })
        let echo = PassthroughSubject<Void, Error>()
        let snapshot = PassthroughSubject<Void, Error>()
        let connection = CurrentValueSubject<OGSWebsocketStatus, Never>(.connected)
        state.performScoringRequest(
            gameID: firstGame, accountID: accountID,
            confirmation: echo.eraseToAnyPublisher(),
            connection: connection.eraseToAnyPublisher(),
            snapshot: { snapshot.eraseToAnyPublisher() }, send: {}, refresh: {}
        )
        deadline.send(())
        drainMainQueue()
        state.refreshScoringState()
        snapshot.send(())
        state.updateContext(gameID: secondGame, accountID: accountID)
        let nextResponse = PassthroughSubject<Void, Error>()
        state.performRequest(
            gameID: secondGame, accountID: accountID,
            publisher: { nextResponse }, receiveValue: { _ in }
        )
        drainMainQueue()
        XCTAssertTrue(state.isBusy)
        XCTAssertFalse(state.requiresScoringRefresh)
        XCTAssertNil(state.scoringNotice)
        nextResponse.send(())
        drainMainQueue()
        XCTAssertFalse(state.isBusy)
    }

    @MainActor
    func testSynchronousScoringEchoIsObservedBeforeDeadline() {
        let deadline = PassthroughSubject<Void, Never>()
        let state = GameControlState(scoringDeadline: {
            deadline.eraseToAnyPublisher()
        })
        let echo = PassthroughSubject<Void, Error>()
        let connection = CurrentValueSubject<OGSWebsocketStatus, Never>(.connected)
        var confirmations = 0
        state.performScoringRequest(
            gameID: firstGame, accountID: accountID,
            confirmation: echo.eraseToAnyPublisher(),
            connection: connection.eraseToAnyPublisher(),
            snapshot: { Empty().eraseToAnyPublisher() },
            send: { echo.send(()) }, refresh: {},
            onConfirmed: { confirmations += 1 }
        )
        drainMainQueue()
        XCTAssertEqual(confirmations, 1)
        XCTAssertFalse(state.blocksGameActions)
        deadline.send(())
        drainMainQueue()
        XCTAssertNil(state.scoringNotice)
    }

    @MainActor
    func testOtherWindowWaitsForTheScoringEditAndDropsItsOldConfirmation() throws {
        let (game, service, socket, _) = try scoringFixture()
        game.currentPosition.removedStones = []
        game.removedStonesAccepted = [:]
        let first = GameControlState(), second = GameControlState()
        second.observeScoring(for: game, using: service)
        second.confirm(.acceptScore(position: ObjectIdentifier(game.currentPosition), stones: []),
                       gameID: game.ID, accountID: service.user?.id)
        XCTAssertNotNil(second.confirmation)
        let points: Set<[Int]> = [[1, 2]]
        var confirmations = 0
        first.toggleRemovedStones(points, game: game, using: service) { confirmations += 1 }
        XCTAssertTrue(first.isBusy)
        XCTAssertTrue(second.isBusy)
        XCTAssertNil(second.confirmation)
        let sent = socket.commands
        XCTAssertEqual(sent.last, "game/removed_stones/set")
        second.acceptRemovedStones(game: game, using: service)
        second.resumeGameFromStoneRemoval(game: game, using: service)
        second.toggleRemovedStones([[2, 3]], game: game, using: service) { XCTFail("Second edit") }
        XCTAssertEqual(socket.commands, sent)

        socket.serverEventCallback?("game/27053412/removed_stones", [
            "all_removed": BoardPosition.positionString(fromPoints: points)
        ])
        drainMainQueue()
        XCTAssertEqual(confirmations, 1)
        XCTAssertFalse(first.blocksGameActions)
        XCTAssertFalse(second.blocksGameActions)
        second.acceptRemovedStones(game: game, using: service)
        XCTAssertTrue(first.blocksGameActions)
        XCTAssertEqual(socket.commands, sent + ["game/removed_stones/accept"])
    }

    @MainActor
    func testScoringRecoverySurvivesTheSendingWindowAndOnlyRefreshesOnce() throws {
        let (game, service, socket, raw) = try scoringFixture()
        game.currentPosition.removedStones = []
        let timeout = PassthroughSubject<Void, Never>()
        var sender: GameControlState? = GameControlState(scoringDeadline: { timeout.eraseToAnyPublisher() })
        let other = GameControlState(), reopened = GameControlState()
        other.observeScoring(for: game, using: service)
        sender?.toggleRemovedStones([[1, 2]], game: game, using: service) { XCTFail("No echo") }
        let hasClosed = { [weak sender] in sender == nil }
        sender = nil
        XCTAssertTrue(hasClosed())
        XCTAssertTrue(other.isBusy)
        timeout.send(())
        drainMainQueue()
        XCTAssertTrue(other.requiresScoringRefresh)
        reopened.observeScoring(for: game, using: service)
        XCTAssertEqual(reopened.scoringNotice, .unconfirmed)
        let sent = socket.commands
        reopened.refreshScoringState()
        other.refreshScoringState()
        XCTAssertEqual(other.scoringNotice, .refreshing)
        XCTAssertEqual(socket.commands, sent + ["game/disconnect", "game/connect"])
        socket.serverEventCallback?("game/27053412/gamedata", raw)
        drainMainQueue()
        XCTAssertEqual(reopened.scoringNotice, .refreshed)
        XCTAssertFalse(other.blocksGameActions)
        XCTAssertEqual(socket.removedStonePayloads.count, 1)
    }

    @MainActor
    func testScoringIsIndependentAcrossGamesAndServicesAndCannotClearANewerSelection() throws {
        let (game, service, socket, _) = try scoringFixture()
        let (otherGame, otherService, _, _) = try scoringFixture()
        let first = GameControlState(), second = GameControlState(), separate = GameControlState()
        game.currentPosition.removedStones = []
        first.toggleRemovedStones([[1, 2]], game: game, using: service) {
            XCTFail("The original page has left this game.")
        }
        second.observeScoring(for: game, using: service)
        XCTAssertTrue(second.isBusy)
        separate.observeScoring(for: otherGame, using: otherService)
        XCTAssertFalse(separate.isBusy, "The same game ID in a different service is independent.")
        let another = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: secondGame)
        first.observeScoring(for: another, using: service)
        XCTAssertFalse(first.blocksGameActions)
        first.observeScoring(for: game, using: service)
        XCTAssertTrue(first.isBusy, "Reopening while the other window is present must see the existing wait.")
        socket.serverEventCallback?("game/27053412/removed_stones", [
            "all_removed": BoardPosition.positionString(fromPoints: [[1, 2]])
        ])
        drainMainQueue()
        XCTAssertFalse(first.blocksGameActions)
        XCTAssertFalse(second.blocksGameActions)
    }

    @MainActor
    func testToggleWaitsForRequestedStonesAndSettlesWhenScoringEnds() throws {
        let (game, service, socket, _) = try scoringFixture()
        game.currentPosition.removedStones = []
        let state = GameControlState()
        var confirmations = 0
        let points: Set<[Int]> = [[1, 2]]
        state.toggleRemovedStones(points, game: game, using: service) {
            confirmations += 1
        }
        XCTAssertEqual(socket.commands.filter { $0 == "game/removed_stones/set" }.count, 1)
        socket.serverEventCallback?("game/27053412/removed_stones", [
            "all_removed": BoardPosition.positionString(fromPoints: [[2, 2]])
        ])
        drainMainQueue()
        XCTAssertTrue(state.isBusy, "An unrelated removed-stone update is not this toggle's confirmation.")
        socket.serverEventCallback?("game/27053412/removed_stones", [
            "all_removed": BoardPosition.positionString(fromPoints: points.union([[2, 2]]))
        ])
        drainMainQueue()
        XCTAssertFalse(state.isBusy)
        XCTAssertEqual(confirmations, 1)

        state.toggleRemovedStones(points, game: game, using: service) {
            confirmations += 1
        }
        socket.serverEventCallback?("game/27053412/phase", "finished")
        drainMainQueue()
        XCTAssertFalse(state.blocksGameActions)
        XCTAssertNil(state.scoringNotice)
    }

    @MainActor
    func testMixedStoneToggleWaitsForEveryRequestedMembershipButIgnoresOtherGroups() throws {
        let (game, service, socket, _) = try scoringFixture()
        let alreadyRemoved = [1, 2]
        let newlyRemoved = [2, 2]
        let unrelated = [3, 3]
        game.currentPosition.removedStones = [alreadyRemoved]
        let state = GameControlState()
        var confirmations = 0
        state.toggleRemovedStones([alreadyRemoved, newlyRemoved], game: game, using: service) {
            confirmations += 1
        }
        XCTAssertEqual(socket.removedStonePayloads.count, 2)
        // The add has arrived but the requested removal has not.
        socket.serverEventCallback?("game/27053412/removed_stones", [
            "all_removed": BoardPosition.positionString(fromPoints: [alreadyRemoved, newlyRemoved, unrelated])
        ])
        drainMainQueue()
        XCTAssertTrue(state.isBusy)
        // Both requested memberships now match; the other player's group is
        // unrelated to this command and must not delay confirmation.
        socket.serverEventCallback?("game/27053412/removed_stones", [
            "all_removed": BoardPosition.positionString(fromPoints: [newlyRemoved, unrelated])
        ])
        drainMainQueue()
        XCTAssertFalse(state.blocksGameActions)
        XCTAssertEqual(confirmations, 1)
        XCTAssertNil(state.scoringNotice)
    }

    @MainActor
    func testPhaseExitClearsTimedOutToggleAcceptanceAndResumeWithoutRefresh() throws {
        for action in ["toggle", "accept", "resume"] {
            for phase in ["play", "finished"] {
                let (game, service, socket, _) = try scoringFixture()
                let deadline = PassthroughSubject<Void, Never>()
                let state = GameControlState(scoringDeadline: { deadline.eraseToAnyPublisher() })
                game.currentPosition.removedStones = []
                game.removedStonesAccepted = [:]
                var confirmations = 0
                switch action {
                case "toggle":
                    state.toggleRemovedStones([[1, 2]], game: game, using: service) {
                        confirmations += 1
                    }
                case "accept": state.acceptRemovedStones(game: game, using: service)
                default: state.resumeGameFromStoneRemoval(game: game, using: service)
                }
                deadline.send(())
                drainMainQueue()
                XCTAssertTrue(state.requiresScoringRefresh, action)
                let commands = socket.commands
                socket.serverEventCallback?("game/27053412/phase", phase)
                drainMainQueue()
                XCTAssertFalse(state.blocksGameActions, "\(action), \(phase)")
                XCTAssertNil(state.scoringNotice)
                XCTAssertEqual(confirmations, 0, "A phase exit settles uncertainty without acknowledging the old command.")
                XCTAssertEqual(socket.commands, commands)
                deadline.send(())
                drainMainQueue()
                XCTAssertFalse(state.blocksGameActions)
            }
        }
    }

    @MainActor
    func testPhaseExitDuringRefreshCannotBeRelockedByRefreshTimeout() throws {
        for phaseFirst in [true, false] {
            let (game, service, socket, _) = try scoringFixture()
            let deadline = PassthroughSubject<Void, Never>()
            let state = GameControlState(scoringDeadline: { deadline.eraseToAnyPublisher() })
            state.resumeGameFromStoneRemoval(game: game, using: service)
            deadline.send(())
            drainMainQueue()
            state.refreshScoringState()
            XCTAssertTrue(state.isBusy)
            if phaseFirst {
                socket.serverEventCallback?("game/27053412/phase", "play")
                deadline.send(())
            } else {
                deadline.send(())
                socket.serverEventCallback?("game/27053412/phase", "play")
            }
            drainMainQueue()
            XCTAssertFalse(state.blocksGameActions)
            XCTAssertNil(state.scoringNotice)
        }
    }

    @MainActor
    func testReconnectSnapshotClearsScoringRecoveryWithoutManualRefresh() throws {
        let (game, service, socket, rawData) = try scoringFixture()
        let deadline = PassthroughSubject<Void, Never>()
        let state = GameControlState(scoringDeadline: { deadline.eraseToAnyPublisher() })
        game.currentPosition.removedStones = []
        var confirmations = 0
        state.toggleRemovedStones([[1, 2]], game: game, using: service) {
            confirmations += 1
        }
        deadline.send(())
        drainMainQueue()
        XCTAssertTrue(state.requiresScoringRefresh)
        let commandCount = socket.removedStonePayloads.count
        service.processOverview(overview: ["active_games": [[
            "id": 27_053_412, "json": rawData
        ]]])
        drainMainQueue()
        XCTAssertTrue(state.requiresScoringRefresh, "Cached overview data is not recovery evidence.")
        socket.status = .reconnecting
        socket.onStatusChanged?()
        socket.status = .connected
        socket.onStatusChanged?()
        socket.serverEventCallback?("game/27053412/gamedata", rawData)
        drainMainQueue()
        XCTAssertFalse(state.blocksGameActions)
        XCTAssertEqual(state.scoringNotice, .refreshed)
        XCTAssertEqual(confirmations, 0)
        XCTAssertEqual(socket.removedStonePayloads.count, commandCount)
    }

    @MainActor
    func testCachedPhaseChangeCannotSettleScoringWaitOrRecovery() throws {
        for stage in ["pending", "timed-out", "refreshing"] {
            let (game, service, socket, rawData) = try scoringFixture()
            let deadline = PassthroughSubject<Void, Never>()
            let state = GameControlState(scoringDeadline: { deadline.eraseToAnyPublisher() })
            state.resumeGameFromStoneRemoval(game: game, using: service)
            if stage != "pending" {
                deadline.send(())
                drainMainQueue()
            }
            if stage == "refreshing" { state.refreshScoringState() }
            var cached = rawData
            cached["phase"] = "play"
            service.processOverview(overview: ["active_games": [[
                "id": 27_053_412, "json": cached
            ]]])
            drainMainQueue()
            XCTAssertEqual(game.gamePhase, .play)
            XCTAssertTrue(state.blocksGameActions, "Cached phase change while \(stage) is not an authoritative reply.")
            // The live event must settle even though the displayed phase now
            // has the same value as the stale overview assignment.
            socket.serverEventCallback?("game/27053412/phase", "play")
            drainMainQueue()
            XCTAssertFalse(state.blocksGameActions, stage)
            XCTAssertNil(state.scoringNotice)
        }
    }

    @MainActor
    func testAcceptanceWaitsForThisPlayersEchoAndResumeHandlesDisconnect() throws {
        let (game, service, socket, _) = try scoringFixture()
        let state = GameControlState()
        let points: Set<[Int]> = [[1, 2]]
        game.currentPosition.removedStones = points
        game.removedStonesAccepted = [:]
        let stones = BoardPosition.positionString(fromPoints: points)
        state.acceptRemovedStones(game: game, using: service)
        XCTAssertEqual(socket.commands.last, "game/removed_stones/accept")
        socket.serverEventCallback?("game/27053412/removed_stones_accepted", [
            "player_id": game.whitePlayer!.id, "stones": stones
        ])
        drainMainQueue()
        XCTAssertTrue(state.isBusy)
        socket.serverEventCallback?("game/27053412/removed_stones_accepted", [
            "player_id": game.blackPlayer!.id, "stones": stones
        ])
        drainMainQueue()
        XCTAssertFalse(state.isBusy)

        state.resumeGameFromStoneRemoval(game: game, using: service)
        XCTAssertEqual(socket.commands.last, "game/removed_stones/reject")
        let interrupted = expectation(description: "Disconnected scoring wait releases busy")
        let observer = state.$isBusy.first { !$0 }.sink { _ in interrupted.fulfill() }
        socket.status = .reconnecting
        socket.onStatusChanged?()
        wait(for: [interrupted], timeout: 1)
        observer.cancel()
        XCTAssertEqual(state.scoringNotice, .unconfirmed)
        XCTAssertTrue(state.requiresScoringRefresh)
    }

    @MainActor
    func testRefreshRequiresMatchingAuthoritativeSnapshotAfterModelApplication() throws {
        let (game, service, socket, rawData) = try scoringFixture()
        let deadline = PassthroughSubject<Void, Never>()
        let state = GameControlState(scoringDeadline: { deadline.eraseToAnyPublisher() })
        game.currentPosition.removedStones = []
        var selected: Set<[Int]> = [[1, 2]]
        state.toggleRemovedStones(selected, game: game, using: service) {
            selected.removeAll()
        }
        deadline.send(())
        drainMainQueue()
        state.refreshScoringState()
        XCTAssertTrue(state.isBusy)
        XCTAssertEqual(Array(socket.commands.suffix(2)), ["game/disconnect", "game/connect"])

        var cachedData = rawData
        cachedData["removed"] = ""
        service.processOverview(overview: ["active_games": [[
            "id": 27_053_412, "json": cachedData
        ]]])
        drainMainQueue()
        XCTAssertEqual(game.currentPosition.removedStones, [])
        XCTAssertTrue(state.isBusy, "Cached overview assignment must not settle a fresh-snapshot wait.")
        XCTAssertTrue(state.requiresScoringRefresh)

        var otherData = try XCTUnwrap(game.gameData)
        otherData.gameId = 27_053_413
        let otherGame = Game(ogsGame: otherData)
        service.connect(to: otherGame, owner: .explicit(UUID()))
        var otherRawData = rawData
        otherRawData["game_id"] = otherData.gameId
        socket.serverEventCallback?("game/27053413/gamedata", otherRawData)
        drainMainQueue()
        XCTAssertTrue(state.isBusy, "Another game's authoritative snapshot must not unlock this game.")

        let expected = selected
        var refreshedData = rawData
        refreshedData["removed"] = BoardPosition.positionString(fromPoints: expected)
        var observedAfterApplication = false
        let applied = service.scoringSnapshots(game: game).sink(
            receiveCompletion: { _ in }, receiveValue: {
                observedAfterApplication = game.currentPosition.removedStones == expected
            }
        )
        socket.serverEventCallback?("game/27053412/gamedata", refreshedData)
        drainMainQueue()
        applied.cancel()
        XCTAssertTrue(observedAfterApplication)
        XCTAssertFalse(state.blocksGameActions)
        XCTAssertEqual(state.scoringNotice, .refreshed)
        XCTAssertEqual(selected, expected, "Recovery does not auto-clear or repeat the uncertain toggle.")
        XCTAssertEqual(socket.commands.filter { $0 == "game/removed_stones/set" }.count, 1)
    }

    @MainActor
    func testSameGroupCanBeExplicitlyResubmittedUsingRefreshedStoneState() throws {
        for firstCommandWasApplied in [false, true] {
            let (game, service, socket, rawData) = try scoringFixture()
            let deadline = PassthroughSubject<Void, Never>()
            let state = GameControlState(scoringDeadline: { deadline.eraseToAnyPublisher() })
            let points: Set<[Int]> = [[1, 2]]
            var selected = points
            game.currentPosition.removedStones = []
            state.toggleRemovedStones(selected, game: game, using: service) {
                selected.removeAll()
            }
            deadline.send(())
            drainMainQueue()
            state.refreshScoringState()
            var snapshot = rawData
            snapshot["removed"] = firstCommandWasApplied
                ? BoardPosition.positionString(fromPoints: points) : ""
            socket.serverEventCallback?("game/27053412/gamedata", snapshot)
            drainMainQueue()
            XCTAssertEqual(selected, points)
            XCTAssertEqual(socket.removedStonePayloads.count, 1)

            // This explicit board action uses the same retained selection.
            // It must run even though no Set value changed, and must derive
            // its new intent from the refreshed server state rather than replay
            // the first command's old add/remove decision.
            state.toggleRemovedStones(selected, game: game, using: service) {
                selected.removeAll()
            }
            XCTAssertEqual(socket.removedStonePayloads.count, 2)
            XCTAssertEqual(
                socket.removedStonePayloads.last?["removed"] as? Int,
                firstCommandWasApplied ? 0 : 1
            )
            XCTAssertTrue(state.isBusy)
            let expected: Set<[Int]> = firstCommandWasApplied ? [] : points
            socket.serverEventCallback?("game/27053412/removed_stones", [
                "all_removed": BoardPosition.positionString(fromPoints: expected)
            ])
            drainMainQueue()
            XCTAssertFalse(state.blocksGameActions)
            XCTAssertEqual(game.currentPosition.removedStones, expected)
            XCTAssertTrue(selected.isEmpty)
        }
    }

    @MainActor
    func testTwoWindowsShareOneSubmissionUntilTheMoveArrives() throws {
        let (game, service, socket) = try liveMoveFixture()
        let gameID = try XCTUnwrap(game.ogsID)
        let sounds = SoundCounter()
        let observations = observeStoneSounds(of: game, counter: sounds) + observeStoneSounds(of: game, counter: sounds)
        defer { observations.forEach { $0.cancel() } }
        let haptics = HapticsRecorder()
        let first = GameControlState(haptics: haptics)
        let second = GameControlState(haptics: haptics)

        XCTAssertTrue(first.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertTrue(service.hasPendingMove(in: game))
        XCTAssertFalse(second.submitMove(.placeStone(3, 4), game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertFalse(second.isBusy)
        XCTAssertEqual(haptics.events, ["commit"])

        first.updateContext(gameID: .OGS(999), accountID: service.user?.id)
        try XCTUnwrap(socket.moveCallbacks.first)(nil, nil)
        drainMainQueue()
        XCTAssertTrue(service.hasPendingMove(in: game), "The acknowledgement precedes the board")
        XCTAssertFalse(second.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(socket.moves.count, 1)
        socket.deliver("game/\(gameID)/move", ["move_number": 1, "move": [2, 1, 1_000]] as [String: Any])
        XCTAssertFalse(service.hasPendingMove(in: game))
        XCTAssertFalse(GameControlConfirmation.Kind.pass.applies(to: game), "The clock still says Black")
        XCTAssertFalse(second.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(socket.moves.count, 1)
        XCTAssertEqual(sounds.plays, 1, "Both windows heard one placement and its silent echo")
        socket.deliver("game/\(gameID)/move", ["move_number": 2, "move": [3, 4, 1_100]] as [String: Any])
        XCTAssertEqual(sounds.plays, 2, "The opponent's reply also plays once")
    }

    @MainActor
    func testSocketReconnectCannotSendASecondMoveBeforeItsSnapshot() throws {
        let payload = try liveGamePayload()
        let (game, service, socket) = try openWindow(on: payload)
        let id = try XCTUnwrap(game.ogsID)
        let answer = service.submitMove(move: .pass, forGame: game)
        XCTAssertTrue(service.hasPendingMove(in: game))
        socket.opened = false
        socket.deliver("surround/socketClosed", nil)
        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["connection": "closed"])
        socket.opened = true
        socket.deliver("surround/socketOpened", nil)
        var rejected = false
        let duplicate = service.submitMove(move: .placeStone(3, 4), forGame: game)
            .sink(receiveCompletion: { if case .failure = $0 { rejected = true } },
                  receiveValue: { XCTFail("A second move went out on a stale board") })
        XCTAssertTrue(rejected)
        XCTAssertTrue(service.hasPendingMove(in: game))
        socket.deliver("game/\(id)/gamedata", payload)
        XCTAssertFalse(service.hasPendingMove(in: game))
        XCTAssertEqual(socket.moves.count, 1)
        withExtendedLifetime((answer, duplicate)) {}
    }

    @MainActor
    func testMoveRefusalReleasesJustThatGameForAnotherWindow() throws {
        let (game, service, socket) = try liveMoveFixture()
        var data = try XCTUnwrap(game.gameData)
        data.gameId += 1
        let other = Game(ogsGame: data)
        other.ogs = service
        service.connect(to: other, owner: .explicit(UUID()))
        let first = GameControlState()
        let second = GameControlState()
        XCTAssertTrue(first.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertTrue(second.submitMove(.pass, game: other, using: service, reviewCoordinator: nil) {})
        let third = GameControlState()
        XCTAssertFalse(third.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(socket.moves.count, 2)
        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["error": "refused"])
        drainMainQueue()
        XCTAssertFalse(service.hasPendingMove(in: game))
        XCTAssertTrue(service.hasPendingMove(in: other))
        XCTAssertTrue(third.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(socket.moves.count, 3)
        for answer in socket.moveCallbacks.dropFirst() { answer(nil, ["not_sent": "disconnected"]) }
        drainMainQueue()
        XCTAssertFalse(service.hasPendingMove(in: game))
        XCTAssertFalse(service.hasPendingMove(in: other))
    }

    @MainActor
    func testEarlierMoveAnswerDoesNotUnlockTheNextTurn() throws {
        let (game, service, socket) = try liveMoveFixture()
        let id = try XCTUnwrap(game.ogsID)
        let first = GameControlState()
        let second = GameControlState()
        XCTAssertTrue(first.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        let answer = try XCTUnwrap(socket.moveCallbacks.first)
        socket.deliver("game/\(id)/move", ["move_number": 1, "move": [-1, -1, 1_000]] as [String: Any])
        socket.deliver("game/\(id)/move", ["move_number": 2, "move": [4, 4, 1_100]] as [String: Any])
        XCTAssertTrue(second.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        answer(nil, ["connection": "closed"])
        drainMainQueue()
        XCTAssertTrue(service.hasPendingMove(in: game))
        XCTAssertFalse(first.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(socket.moves.count, 2)
        try XCTUnwrap(socket.moveCallbacks.last)(nil, ["error": "refused"])
    }

    @MainActor
    func testMissingMoveEchoRequestsABoardAndNeverResubmits() throws {
        let payload = try liveGamePayload()
        let (game, service, socket) = try openWindow(on: payload, recoveryTimeout: 0.05)
        let id = try XCTUnwrap(game.ogsID)
        let first = GameControlState()
        let reconnect = expectation(description: "Targeted game refresh after the acknowledgement")
        socket.onGameConnect = { reconnect.fulfill() }
        XCTAssertTrue(first.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        try XCTUnwrap(socket.moveCallbacks.first)(nil, nil)
        socket.deliver("game/\(id)/gamedata", payload)
        drainMainQueue()
        XCTAssertTrue(first.isBusy, "An earlier snapshot did not answer that submission")
        wait(for: [reconnect], timeout: 2)
        XCTAssertTrue(service.hasPendingMove(in: game))
        game.gameData = try XCTUnwrap(game.gameData)
        XCTAssertTrue(service.hasPendingMove(in: game), "An overview cannot settle a missing echo")
        socket.deliver("game/\(id)/gamedata", payload)
        drainMainQueue()
        XCTAssertFalse(first.isBusy)
        XCTAssertFalse(service.hasPendingMove(in: game))
        XCTAssertEqual(socket.moves.count, 1)
    }

    @MainActor
    func testMoveTimeoutBlocksRetryUntilTheAuthoritativeBoardArrives() throws {
        let payload = try liveGamePayload()
        let (game, service, socket) = try openWindow(on: payload)
        let id = try XCTUnwrap(game.ogsID)
        let first = GameControlState()
        let second = GameControlState()
        XCTAssertTrue(first.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["timeout": "no response"])
        drainMainQueue()
        XCTAssertFalse(first.isBusy)
        XCTAssertTrue(service.hasPendingMove(in: game))
        XCTAssertFalse(second.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        socket.deliver("game/\(id)/gamedata", ["not": "a game"])
        XCTAssertTrue(service.hasPendingMove(in: game))
        socket.deliver("game/\(id)/gamedata", payload)
        XCTAssertTrue(second.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(socket.moves.count, 2)
        try XCTUnwrap(socket.moveCallbacks.last)(nil, ["not_sent": "offline"])
    }

    @MainActor
    func testSubmittedStoneSoundsAtCommitAndItsEchoPlaysNothing() throws {
        let (game, service, socket) = try liveMoveFixture()
        let sounds = SoundCounter()
        let observation = observeStoneSounds(of: game, counter: sounds)
        defer { observation.forEach { $0.cancel() } }
        let haptics = HapticsRecorder()
        let state = GameControlState(haptics: haptics)

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(socket.moves.count, 1)
        XCTAssertEqual(sounds.plays, 1, "The stone sounds as it is sent, not a round trip later")
        XCTAssertEqual(haptics.events, ["commit"], "One impact with the click")

        let gameID = try XCTUnwrap(game.ogsID)
        socket.deliver("game/\(gameID)/move", ["move_number": 1, "move": [2, 1, 1_000]] as [String: Any])
        XCTAssertEqual(game.currentPosition.lastMove, .placeStone(1, 2))
        XCTAssertEqual(sounds.plays, 1, "OGS's echo plays nothing again")
        XCTAssertEqual(sounds.schedules, 0)
        XCTAssertEqual(haptics.events, ["commit"], "Nor does it play a haptic")
    }

    @MainActor
    func testRefusedStoneIsWithdrawnSoNothingStaleSilencesTheNextMove() throws {
        let (game, service, socket) = try liveMoveFixture()
        let sounds = SoundCounter()
        var events = [String]()
        let observation = observeStoneSounds(of: game, counter: sounds) + [
            game.moveCommits.sink { commit in
                switch commit {
                case .committed: events.append("committed")
                case .committedElsewhere: events.append("elsewhere")
                case .withdrawn: events.append("withdrawn")
                }
            },
        ]
        defer { observation.forEach { $0.cancel() } }
        let haptics = HapticsRecorder()
        let state = GameControlState(haptics: haptics)

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["error": "refused"])
        drainMainQueue()
        XCTAssertFalse(state.isBusy)
        XCTAssertEqual(events, ["committed", "withdrawn"])
        XCTAssertEqual(haptics.events, ["commit", "refusal"], "The impact already played, so an error follows")

        // Even the same stone, arriving later as a move, sounds again.
        let gameID = try XCTUnwrap(game.ogsID)
        socket.deliver("game/\(gameID)/move", ["move_number": 1, "move": [2, 1, 1_000]] as [String: Any])
        XCTAssertEqual(sounds.plays, 2)
    }

    @MainActor
    func testPassesAndMovesSentWhileOfflineCommitNothing() throws {
        let (game, service, socket) = try liveMoveFixture()
        var commits = 0
        let observation = game.moveCommits.sink { _ in commits += 1 }
        defer { observation.cancel() }
        let haptics = HapticsRecorder()
        let state = GameControlState(haptics: haptics)

        XCTAssertTrue(state.submitMove(.pass, game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(commits, 0, "A pass stays silent")
        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["error": "refused"])
        drainMainQueue()
        XCTAssertEqual(commits, 0, "Nothing was committed, so nothing is withdrawn")

        socket.status = .reconnecting
        socket.onStatusChanged?()
        drainMainQueue()
        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(commits, 0, "A socket that is down fails the move with not_sent")
        XCTAssertTrue(haptics.events.isEmpty, "No impact without a commit, and no error after one")

        socket.status = .connected
        socket.onStatusChanged?()
        drainMainQueue()
        let emptyGame = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: .OGS(3))
        var emptyGameCommits = 0
        let emptyObservation = emptyGame.moveCommits.sink { _ in emptyGameCommits += 1 }
        defer { emptyObservation.cancel() }
        let emptyGameState = GameControlState(haptics: haptics)
        XCTAssertTrue(emptyGameState.submitMove(.placeStone(1, 2), game: emptyGame, using: service, reviewCoordinator: nil) {})
        drainMainQueue()
        XCTAssertEqual(emptyGameCommits, 0, "A game without data fails before anything is sent")
        XCTAssertTrue(emptyGame.sentMoves.isEmpty)
        XCTAssertTrue(haptics.events.isEmpty)
    }

    @MainActor
    func testAnswerLostAfterTheEchoIsNoRefusal() throws {
        let (game, service, socket) = try liveMoveFixture()
        let sounds = SoundCounter()
        var withdrawals = 0
        let observation = observeStoneSounds(of: game, counter: sounds) + [
            game.moveCommits.sink { if case .withdrawn = $0 { withdrawals += 1 } },
        ]
        defer { observation.forEach { $0.cancel() } }
        let haptics = HapticsRecorder()
        let state = GameControlState(haptics: haptics)

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        // OGS takes the move and echoes it, then the socket drops before its answer.
        let gameID = try XCTUnwrap(game.ogsID)
        socket.deliver("game/\(gameID)/move", ["move_number": 1, "move": [2, 1, 1_000]] as [String: Any])
        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["connection": "WebSocket connection closed"])
        drainMainQueue()
        XCTAssertFalse(state.isBusy)
        XCTAssertEqual(withdrawals, 0)
        XCTAssertEqual(haptics.events, ["commit"], "No error for a stone on the board")
        XCTAssertEqual(sounds.plays, 1)
    }

    @MainActor
    func testUnansweredMoveKeepsItsCommitForALateEcho() throws {
        let (game, service, socket) = try liveMoveFixture()
        let sounds = SoundCounter()
        var withdrawals = 0
        let observation = observeStoneSounds(of: game, counter: sounds) + [
            game.moveCommits.sink { if case .withdrawn = $0 { withdrawals += 1 } },
        ]
        defer { observation.forEach { $0.cancel() } }
        let haptics = HapticsRecorder()
        let state = GameControlState(haptics: haptics)

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["timeout": "No WebSocket response received within 30 seconds"])
        drainMainQueue()
        XCTAssertFalse(state.isBusy, "The controls are free again")
        XCTAssertEqual(withdrawals, 0, "OGS may have taken the move")
        XCTAssertEqual(haptics.events, ["commit"])

        let gameID = try XCTUnwrap(game.ogsID)
        socket.deliver("game/\(gameID)/move", ["move_number": 1, "move": [2, 1, 1_000]] as [String: Any])
        XCTAssertEqual(sounds.plays, 1, "The late echo does not click again")
    }

    @MainActor
    func testCommitInOneWindowReachesTheOtherWindowsModel() throws {
        let payload = try liveGamePayload()
        let (game, service, socket) = try openWindow(on: payload)
        // Exercise reconciliation even with two independent services.
        let (otherGame, otherService, otherSocket) = try openWindow(on: payload)
        defer { withExtendedLifetime(otherService) {} }
        XCTAssertFalse(game === otherGame, "Each window has its own model")
        let sounds = SoundCounter()
        let otherSounds = SoundCounter()
        var otherEvents = [String]()
        let observation = observeStoneSounds(of: game, counter: sounds)
            + observeStoneSounds(of: otherGame, counter: otherSounds) + [
                otherGame.moveCommits.sink { commit in
                    switch commit {
                    case .committed: otherEvents.append("committed")
                    case .committedElsewhere: otherEvents.append("elsewhere")
                    case .withdrawn: otherEvents.append("withdrawn")
                    }
                },
            ]
        defer { observation.forEach { $0.cancel() } }
        let state = GameControlState(haptics: HapticsRecorder())

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        XCTAssertEqual(otherEvents, ["elsewhere"])
        XCTAssertEqual(otherGame.sentMoves.count, 1, "Its countdown holds too")
        let gameID = try XCTUnwrap(game.ogsID)
        let echo = ["move_number": 1, "move": [2, 1, 1_000]] as [String: Any]
        socket.deliver("game/\(gameID)/move", echo)
        otherSocket.deliver("game/\(gameID)/move", echo)
        XCTAssertEqual(sounds.plays, 1, "The window that sent the stone plays it")
        XCTAssertEqual(otherSounds.plays, 0, "And the other window's echo stays silent")
    }

    @MainActor
    func testRefusalReachesTheOtherWindowsModel() throws {
        let payload = try liveGamePayload()
        let (game, service, socket) = try openWindow(on: payload)
        let (otherGame, otherService, _) = try openWindow(on: payload)
        defer { withExtendedLifetime(otherService) {} }
        var otherEvents = [String]()
        let observation = otherGame.moveCommits.sink { commit in
            if case .withdrawn = commit { otherEvents.append("withdrawn") }
        }
        defer { observation.cancel() }
        let state = GameControlState(haptics: HapticsRecorder())

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["move": "illegal move"])
        drainMainQueue()
        XCTAssertEqual(otherEvents, ["withdrawn"])
        XCTAssertTrue(otherGame.sentMoves.isEmpty)
    }

    func testLiveGamesTableStaysBoundedAsGamesComeAndGo() {
        // As the public games list cycles, models come and go.
        for index in 0..<300 {
            Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: .OGS(980_000 + index))
                .joinLiveGames()
        }
        let kept = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: .OGS(987_002))
        kept.joinLiveGames()
        XCTAssertTrue(Game.liveGameIDs.contains(kept.ID))
        XCTAssertFalse(Game.liveGameIDs.contains(.OGS(980_000)), "Games whose models have gone are swept")
        XCTAssertLessThan(Game.liveGameIDs.count, 40)
    }

    @MainActor
    func testRefusalAfterTheSendingScreenMovesOnStillReachesTheOtherWindow() throws {
        let payload = try liveGamePayload()
        let (game, service, socket) = try openWindow(on: payload)
        let (otherGame, otherService, _) = try openWindow(on: payload)
        defer { withExtendedLifetime(otherService) {} }
        var otherEvents = [String]()
        let observation = otherGame.moveCommits.sink { commit in
            if case .withdrawn = commit { otherEvents.append("withdrawn") }
        }
        defer { observation.cancel() }
        let state = GameControlState()

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        // The sending window turns to another game before OGS answers.
        state.updateContext(gameID: .OGS(999), accountID: service.user?.id)
        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["move": "illegal move"])
        drainMainQueue()
        XCTAssertEqual(otherEvents, ["withdrawn"], "The other window does not keep waiting for an echo")
    }

    @MainActor
    func testLeavingTheGameKeepsTheCommitForItsEcho() throws {
        let (game, service, socket) = try liveMoveFixture()
        let sounds = SoundCounter()
        var events = [String]()
        let observation = observeStoneSounds(of: game, counter: sounds) + [
            game.moveCommits.sink { commit in
                switch commit {
                case .committed: events.append("committed")
                case .committedElsewhere: events.append("elsewhere")
                case .withdrawn: events.append("withdrawn")
                }
            },
        ]
        defer { observation.forEach { $0.cancel() } }
        let state = GameControlState(haptics: HapticsRecorder())

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        let sentMoves = game.sentMoves
        // This window turns to another game. Its move has still gone to OGS.
        state.updateContext(gameID: .OGS(999), accountID: service.user?.id)
        drainMainQueue()
        XCTAssertEqual(events, ["committed"], "Another window on the game still expects the echo")
        XCTAssertEqual(game.sentMoves, sentMoves)
        XCTAssertEqual(sentMoves.count, 1)

        let gameID = try XCTUnwrap(game.ogsID)
        socket.deliver("game/\(gameID)/move", ["move_number": 1, "move": [2, 1, 1_000]] as [String: Any])
        XCTAssertEqual(sounds.plays, 1, "So it plays nothing again there")
    }

    func testPendingStoneOnlyReadiesTheCommitImpact() {
        let haptics = HapticsRecorder()
        let touch = BoardTouchHaptics(haptics: haptics)
        touch.touchBegan()
        touch.touchEnded(placingPendingStone: true)
        XCTAssertEqual(haptics.events, ["prepare", "prepare"], "A pending stone is a preview, not a success")
        touch.touchBegan()
        touch.touchEnded(placingPendingStone: false)
        XCTAssertEqual(haptics.events, ["prepare", "prepare", "prepare"])
    }

    @MainActor
    func testVoiceCountdownSaysOnlyTheUsersOwnLastSeconds() throws {
        let (game, service, _) = try liveMoveFixture(byoYomiPeriod: 5)
        let speech = SpeechRecorder()
        let announcer = VoiceCountdownAnnouncer(speaker: speech)
        let userID = service.user?.id
        // As the game screen listens: the game still holds the old clock.
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }

        game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: 3)
        XCTAssertEqual(speech.spoken, ["3"])
        // The clock that ends Black's turn still shows Black's main time.
        // (A fresh overtime period is also a period's top, skipped anyway.)
        game.clock = try byoYomiClock(for: game, toMove: .white, mainLeft: 8, lastMove: 2_000)
        XCTAssertEqual(speech.spoken, ["3"], "The user's time left after their move is not said")
        game.clock = try byoYomiClock(for: game, toMove: .white, mainLeft: 7, lastMove: 2_000)
        XCTAssertEqual(speech.spoken, ["3"])
    }

    @MainActor
    func testVoiceCountdownHoldsAfterACommitAndResumesAfterARefusal() throws {
        let (game, service, socket) = try liveMoveFixture(byoYomiPeriod: 5)
        let speech = SpeechRecorder()
        var now = Date()
        let announcer = VoiceCountdownAnnouncer(speaker: speech, now: { now })
        let userID = service.user?.id
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }
        let state = GameControlState(haptics: HapticsRecorder())

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        let committedAt = try XCTUnwrap(game.sentMoves.last?.date)
        // Black's clock still ticks until OGS's turn-ending clock arrives.
        for (offset, left) in [(0.2, 3.0), (0.6, 2.0)] as [(TimeInterval, Double)] {
            now = committedAt.addingTimeInterval(offset)
            game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: left)
        }
        XCTAssertEqual(speech.spoken, [], "Nothing is said right after a commit")

        try XCTUnwrap(socket.moveCallbacks.first)(nil, ["error": "refused"])
        drainMainQueue()
        XCTAssertTrue(game.sentMoves.isEmpty)
        now = committedAt.addingTimeInterval(0.8)
        game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: 2)
        XCTAssertEqual(speech.spoken, ["2"], "A refused move's turn goes on, and so does its count")
    }

    @MainActor
    func testRefusalOfOneWindowsMoveKeepsTheOthersCountdownHeld() throws {
        let payload = try liveGamePayload(byoYomiPeriod: 5)
        let (game, service, _) = try openWindow(on: payload)
        let (otherGame, otherService, otherSocket) = try openWindow(on: payload)
        defer { withExtendedLifetime(otherService) {} }
        let speech = SpeechRecorder()
        var now = Date()
        let announcer = VoiceCountdownAnnouncer(speaker: speech, now: { now })
        let userID = service.user?.id
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }
        let state = GameControlState(haptics: HapticsRecorder())
        let otherState = GameControlState(haptics: HapticsRecorder())

        // Two windows send different stones for the turn, 50 ms apart, and
        // OGS refuses the later one.
        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        let sentAt = try XCTUnwrap(game.sentMoves.first?.date)
        XCTAssertTrue(otherState.submitMove(.placeStone(3, 3), game: otherGame, using: otherService,
                                            reviewCoordinator: nil) {})
        try XCTUnwrap(otherSocket.moveCallbacks.first)(nil, ["move": "illegal move"])
        drainMainQueue()
        XCTAssertEqual(game.sentMoves.count, 1, "This window's move is still on its way")

        now = sentAt.addingTimeInterval(0.2)
        game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: 3)
        XCTAssertEqual(speech.spoken, [], "So its countdown holds")
    }

    @MainActor
    func testVoiceCountdownResumesAfterTheHoldButNotOnceTheMoveIsApplied() throws {
        let (game, service, socket) = try liveMoveFixture(byoYomiPeriod: 5)
        let speech = SpeechRecorder()
        var now = Date()
        let announcer = VoiceCountdownAnnouncer(speaker: speech, now: { now })
        let userID = service.user?.id
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }
        let state = GameControlState(haptics: HapticsRecorder())

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        let committedAt = try XCTUnwrap(game.sentMoves.last?.date)
        now = committedAt.addingTimeInterval(1.5)
        game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: 3)
        XCTAssertEqual(speech.spoken, ["3"], "OGS is slow and Black's clock is still running")

        let gameID = try XCTUnwrap(game.ogsID)
        socket.deliver("game/\(gameID)/move", ["move_number": 1, "move": [2, 1, 1_000]] as [String: Any])
        now = committedAt.addingTimeInterval(1.8)
        game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: 2)
        XCTAssertEqual(speech.spoken, ["3"], "The move is applied, so this clock is out of date")
    }

    @MainActor
    func testVoiceCountdownHoldEndsOnceTheBoardMovesOn() throws {
        let (game, service, socket) = try liveMoveFixture(byoYomiPeriod: 5)
        let speech = SpeechRecorder()
        var now = Date()
        let announcer = VoiceCountdownAnnouncer(speaker: speech, now: { now })
        let userID = service.user?.id
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }
        let state = GameControlState(haptics: HapticsRecorder())

        XCTAssertTrue(state.submitMove(.placeStone(1, 2), game: game, using: service, reviewCoordinator: nil) {})
        let committedAt = try XCTUnwrap(game.sentMoves.last?.date)
        // OGS echoes the move and an instant bot replies at once.
        let gameID = try XCTUnwrap(game.ogsID)
        socket.deliver("game/\(gameID)/move", ["move_number": 1, "move": [2, 1, 1_000]] as [String: Any])
        socket.deliver("game/\(gameID)/move", ["move_number": 2, "move": [4, 4, 1_100]] as [String: Any])
        now = committedAt.addingTimeInterval(0.3)
        game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: 3, lastMove: 3_000)
        XCTAssertEqual(speech.spoken, ["3"], "The next turn counts at once, within a second of the last move")
    }

    @MainActor
    func testVoiceCountdownStaysQuietBeforeTheClockStartsAndAfterTheGameEnds() throws {
        let (game, service, _) = try liveMoveFixture(byoYomiPeriod: 5)
        let speech = SpeechRecorder()
        let announcer = VoiceCountdownAnnouncer(speaker: speech)
        let userID = service.user?.id
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }

        // Waiting for the first move, the time left stays as it is.
        for _ in 0..<2 {
            game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: 5, started: false)
        }
        XCTAssertEqual(speech.spoken, [])
        game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: 4)
        XCTAssertEqual(speech.spoken, ["4"])

        // A finishing snapshot stores its clock before its phase.
        game.gameData?.outcome = "Timeout"
        game.clock = try byoYomiClock(for: game, toMove: .black, mainLeft: 3)
        XCTAssertEqual(speech.spoken, ["4"])
    }

    @MainActor
    func testVoiceCountdownCountsASnapshotsClockFromNow() throws {
        var payload = try liveGamePayload(byoYomiPeriod: 5)
        let (game, service, socket) = try openWindow(on: payload)
        let speech = SpeechRecorder()
        let announcer = VoiceCountdownAnnouncer(speaker: speech)
        let userID = service.user?.id
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }

        // On reconnecting, the snapshot's clock shows Black's 8 s as of the
        // last move, 5 s ago.
        var clock = try XCTUnwrap(payload["clock"] as? [String: Any])
        let time = ["thinking_time": 8, "periods": 5, "period_time": 5] as [String: Any]
        clock["black_time"] = time
        clock["white_time"] = time
        clock["last_move"] = Date().timeIntervalSince1970 * 1_000 - 5_000
        clock.removeValue(forKey: "expiration")
        payload["clock"] = clock
        let gameID = try XCTUnwrap(game.ogsID)
        socket.deliver("game/\(gameID)/gamedata", payload)
        XCTAssertEqual(speech.spoken, ["3"], "Not 8, the time left when the turn began")
    }

    @MainActor
    func testVoiceCountdownCountsAnOverviewsClockFromNow() throws {
        var payload = try liveGamePayload(byoYomiPeriod: 5)
        let (game, service, _) = try openWindow(on: payload)
        let speech = SpeechRecorder()
        let announcer = VoiceCountdownAnnouncer(speaker: speech)
        let userID = service.user?.id
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }

        // Back in the foreground, the overview's game data shows Black's 8 s
        // as of the last move, 5 s ago.
        var clock = try XCTUnwrap(payload["clock"] as? [String: Any])
        let time = ["thinking_time": 8, "periods": 5, "period_time": 5] as [String: Any]
        clock["black_time"] = time
        clock["white_time"] = time
        clock["last_move"] = Date().timeIntervalSince1970 * 1_000 - 5_000
        clock.removeValue(forKey: "expiration")
        payload["clock"] = clock
        let gameID = try XCTUnwrap(game.ogsID)
        service.processOverview(overview: ["active_games": [["id": gameID, "json": payload] as [String: Any]]])
        XCTAssertEqual(speech.spoken, ["3"], "Not 8, the time left when the turn began")
    }

    @MainActor
    func testVoiceCountdownSaysEachLostOneSecondPeriod() throws {
        let (game, service, _) = try liveMoveFixture(byoYomiPeriod: 1)
        let speech = SpeechRecorder()
        let announcer = VoiceCountdownAnnouncer(speaker: speech)
        let userID = service.user?.id
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }

        // Every overtime tick reads 1, the period's top. Each lost period is
        // said all the same, and the turn's start is not.
        for periodsLeft in [5, 4, 3, 2, 1] {
            game.clock = try byoYomiClock(for: game, toMove: .black, periodLeft: 1,
                                          periodsLeft: periodsLeft, periodTime: 1)
        }
        game.clock = try byoYomiClock(for: game, toMove: .black, periodLeft: 0, periodsLeft: 0, periodTime: 1)
        XCTAssertEqual(speech.spoken, ["1", "1", "1", "1", "0"])
    }

    @MainActor
    func testVoiceCountdownSkipsAByoYomiPeriodsTopAtTurnStart() throws {
        let (game, service, _) = try liveMoveFixture(byoYomiPeriod: 5)
        let speech = SpeechRecorder()
        let announcer = VoiceCountdownAnnouncer(speaker: speech)
        let userID = service.user?.id
        let observation = game.$clock.dropFirst().sink {
            announcer.clockChanged(to: $0, in: game, userID: userID)
        }
        defer { observation.cancel() }

        // In overtime each turn starts at the full period, as OGS sends it.
        for left in [5.0, 5.0, 4.0, 3.0] {
            game.clock = try byoYomiClock(for: game, toMove: .black, periodLeft: left)
        }
        XCTAssertEqual(speech.spoken, ["4", "3"])
        // A period running out mid-turn starts again from its top, said.
        for left in [2.0, 1.0, 5.0, 4.0] {
            game.clock = try byoYomiClock(for: game, toMove: .black, periodLeft: left)
        }
        XCTAssertEqual(speech.spoken, ["4", "3", "2", "1", "5", "4"])
        // The next turn starts at the top again.
        game.clock = try byoYomiClock(for: game, toMove: .white, periodLeft: 5, lastMove: 9_000)
        for left in [5.0, 4.0] {
            game.clock = try byoYomiClock(for: game, toMove: .black, periodLeft: left, lastMove: 12_000)
        }
        XCTAssertEqual(speech.spoken, ["4", "3", "2", "1", "5", "4", "4"])
    }

    /// The fixture's byo-yomi clock, with 5 s periods: the player to move
    /// has `mainLeft` seconds of main time, or in overtime `periodLeft`.
    private func byoYomiClock(
        for game: Game, toMove color: StoneColor, mainLeft: Double = 0,
        periodLeft: Double = 5, periodsLeft: Int = 5, periodTime: Double = 5,
        lastMove: Double = 1_000, started: Bool = true
    ) throws -> OGSClock {
        let black = try XCTUnwrap(game.blackPlayer?.id)
        let white = try XCTUnwrap(game.whitePlayer?.id)
        let time = ThinkingTime(
            thinkingTime: mainLeft, thinkingTimeLeft: mainLeft, periods: 5,
            periodsLeft: periodsLeft, periodTime: periodTime, periodTimeLeft: periodLeft
        )
        return OGSClock(
            blackTime: time, whiteTime: time, currentPlayerColor: color,
            lastMoveTime: lastMove, started: started, currentPlayerId: color == .black ? black : white,
            blackPlayerId: black, whitePlayerId: white
        )
    }

    /// A board's wiring of its stone sounds, as in SingleGameView.
    private func observeStoneSounds(of game: Game, counter: SoundCounter) -> [AnyCancellable] {
        let player = StonePlacementSoundPlayer(makePlayer: counter.makePlayer)
        return [
            game.moveApplied.sink { player.play(move: $0, theme: .standard, enabled: true) },
            game.moveCommits.sink { player.play(commit: $0, theme: .standard, enabled: true) },
        ]
    }

    /// An empty live 9x9 game with Black, the signed-in user, to move. With
    /// a period, its clock is byo-yomi with 30 s of main time and 5 periods.
    @MainActor
    private func liveMoveFixture(byoYomiPeriod: Int? = nil) throws -> (Game, OGSService, MoveSocket) {
        try openWindow(on: try liveGamePayload(byoYomiPeriod: byoYomiPeriod))
    }

    /// The fixture's game data: an empty live 9x9 game with Black to move.
    private func liveGamePayload(byoYomiPeriod: Int? = nil) throws -> [String: Any] {
        let bundle = Bundle(for: GameControlStateTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "game-25076729", withExtension: "json"))
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        payload["moves"] = [Any]()
        payload["phase"] = "play"
        payload["outcome"] = NSNull()
        payload["winner"] = NSNull()
        var clock = try XCTUnwrap(payload["clock"] as? [String: Any])
        clock["current_player"] = clock["black_player_id"]
        payload["clock"] = clock
        if let byoYomiPeriod {
            payload["time_control"] = [
                "system": "byoyomi", "time_control": "byoyomi", "speed": "blitz",
                "main_time": 30, "periods": 5, "period_time": byoYomiPeriod,
            ] as [String: Any]
        }
        return payload
    }

    /// An independent service signed in as Black. Actual app windows now
    /// share the service, but separate sessions must still work in isolation.
    @MainActor
    private func openWindow(on payload: [String: Any], recoveryTimeout: TimeInterval = 15)
        throws -> (Game, OGSService, MoveSocket) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let game = Game(ogsGame: try decoder.decode(
            OGSGame.self, from: JSONSerialization.data(withJSONObject: payload)
        ))
        let socket = MoveSocket()
        let suite = "com.honganhkhoa.Surround.MoveCommitTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            preferences.removePersistentDomain(forName: suite)
            socket.serverEventCallback = nil
            socket.onStatusChanged = nil
        }
        var initial = OGSService.BootstrapState()
        initial.user = game.blackPlayer
        initial.isLoggedIn = true
        initial.socketStatus = .connected
        let service = OGSService(
            environment: OGSEnvironment(rootURL: URL(string: "https://ogs.test")!),
            httpClient: OGSOfflineRejectingHTTPClient(), preferences: preferences,
            ogsWebsocket: socket, connectsAutomatically: false,
            installsObservers: false, gameResynchronizationTimeout: recoveryTimeout, initialState: initial
        )
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        XCTAssertTrue(game.isUserTurn)
        return (game, service, socket)
    }

    @MainActor
    private func scoringFixture() throws -> (Game, OGSService, ScoringSocket, [String: Any]) {
        let bundle = Bundle(for: GameControlStateTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "game-27053412", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let game = Game(ogsGame: try decoder.decode(OGSGame.self, from: data))
        let socket = ScoringSocket()
        let suite = "com.honganhkhoa.Surround.ScoringTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            preferences.removePersistentDomain(forName: suite)
            socket.serverEventCallback = nil
            socket.onStatusChanged = nil
        }
        var initial = OGSService.BootstrapState()
        initial.user = game.blackPlayer
        initial.isLoggedIn = true
        initial.socketStatus = .connected
        let service = OGSService(
            environment: OGSEnvironment(rootURL: URL(string: "https://ogs.test")!),
            httpClient: OGSOfflineRejectingHTTPClient(), preferences: preferences,
            ogsWebsocket: socket, connectsAutomatically: false,
            installsObservers: false, initialState: initial
        )
        game.ogs = service
        service.connect(to: game, owner: .explicit(UUID()))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (game, service, socket, raw)
    }

    @MainActor
    private func drainMainQueue() {
        let drained = expectation(description: "Queued callbacks delivered")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 1)
    }
}
