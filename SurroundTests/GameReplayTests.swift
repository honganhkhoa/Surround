//
//  GameReplayTests.swift
//  SurroundTests
//

import Combine
import XCTest

final class GameReplayTests: XCTestCase {
    func testMoveAppliedEmitsOnceAfterSuccessfulMainLineMoves() throws {
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: .OGS(1))
        let initial = game.currentPosition
        var events = [Game.AppliedMove]()
        let subscription = game.moveApplied.sink { event in
            XCTAssertTrue(game.currentPosition === event.after, "Observers see the committed position")
            events.append(event)
        }
        defer { subscription.cancel() }
        XCTAssertTrue(events.isEmpty, "Subscribing must not replay the current board")

        let placed = try game.makeMove(move: .placeStone(2, 2))
        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(events.first?.before === initial)
        XCTAssertTrue(events.first?.after === placed)
        XCTAssertEqual(events.first?.after.lastMoveColor, .black)

        let passed = try game.makeMove(move: .pass)
        XCTAssertEqual(events.count, 2, "A pass is a move too, though it plays nothing and leaves earlier sounds playing")
        XCTAssertTrue(events.last?.before === placed)
        XCTAssertTrue(events.last?.after === passed)
        XCTAssertEqual(events.last?.after.lastMove, .pass)
    }

    func testMoveAppliedIgnoresInvalidMovesAnalysisUndoAndScoring() throws {
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: .OGS(1))
        try game.makeMove(move: .placeStone(2, 2))
        var events = [Game.AppliedMove]()
        let subscription = game.moveApplied.sink { events.append($0) }
        defer { subscription.cancel() }

        XCTAssertThrowsError(try game.makeMove(move: .placeStone(2, 2)))
        let authoritativePosition = game.currentPosition
        try game.makeMove(move: .placeStone(3, 3), fromAnalyticsPosition: authoritativePosition)
        XCTAssertTrue(game.currentPosition === authoritativePosition)
        game.undoLastMoves(count: 1)
        game.currentPosition.removedStones = [[1, 1]]
        game.gamePhase = .stoneRemoval
        XCTAssertTrue(events.isEmpty)

        // Promoting an already existing analysis branch is still a new live
        // move, even when MoveTree reuses the same BoardPosition object.
        let variation = try game.makeMove(move: .placeStone(4, 4), fromAnalyticsPosition: game.currentPosition)
        XCTAssertTrue(events.isEmpty)
        let live = try game.makeMove(move: .placeStone(4, 4))
        XCTAssertTrue(live === variation)
        XCTAssertEqual(events.count, 1)
    }

    func testCommittedStoneMatchesItsEchoUnderTheGamesRulesWithoutRegistering() throws {
        typealias Capture = StonePlacementSoundPlayer.Capture
        let cases: [(name: String, setup: [Move], move: Move, captures: [Capture])] = [
            ("capture", [.placeStone(0, 1), .placeStone(0, 0)], .placeStone(1, 0),
             [Capture(color: .white, count: 1, tier: .single)]),
            ("self-capture", [.placeStone(4, 4), .placeStone(0, 1), .placeStone(4, 6), .placeStone(1, 0)],
             .placeStone(0, 0), [Capture(color: .black, count: 1, tier: .single)]),
            ("free handicap", [], .placeStone(2, 2), []),
        ]
        for testCase in cases {
            var data = try loadGameFixture(id: 25_076_729)
            data.moves = []
            data.allowSelfCapture = testCase.name == "self-capture"
            data.handicap = testCase.name == "free handicap" ? 2 : 0
            data.freeHandicapPlacement = testCase.name == "free handicap"
            let game = Game(ogsGame: data)
            for move in testCase.setup {
                try game.makeMove(move: move)
            }
            var applied = [Game.AppliedMove]()
            var commits = 0
            let subscriptions = [
                game.moveApplied.sink { applied.append($0) },
                game.moveCommits.sink { _ in commits += 1 },
            ]
            defer { subscriptions.forEach { $0.cancel() } }

            let before = game.currentPosition
            XCTAssertNil(game.commitMove(.pass, from: before, id: UUID()), "A pass is not announced: \(testCase.name)")
            let committed = try XCTUnwrap(game.commitMove(testCase.move, from: before, id: UUID()), testCase.name)
            XCTAssertEqual(commits, 1, testCase.name)
            XCTAssertTrue(game.currentPosition === before, "Committing registers nothing: \(testCase.name)")
            XCTAssertFalse(game.moveTree.contains(committed.after), testCase.name)
            XCTAssertTrue((game.moveTree.nextPositionsByPosition[ObjectIdentifier(before)] ?? []).isEmpty,
                          testCase.name)
            XCTAssertTrue(applied.isEmpty, testCase.name)

            try game.makeMove(move: testCase.move)
            let echo = try XCTUnwrap(applied.first, testCase.name)
            XCTAssertEqual(StonePlacementSoundPlayer.captures(after: committed.before, in: committed.after),
                           testCase.captures, testCase.name)
            XCTAssertEqual(StonePlacementSoundPlayer.captures(after: echo.before, in: echo.after),
                           testCase.captures, testCase.name)
            XCTAssertEqual(StonePlacementSoundPlayer.placedStoneColor(after: committed.before, in: committed.after),
                           .black, testCase.name)
            XCTAssertEqual(committed.after.nextToMove, echo.after.nextToMove, testCase.name)
            XCTAssertTrue(committed.after.hasTheSamePosition(with: echo.after), testCase.name)

            // Reopening this game in another window may start from a
            // full snapshot rather than receive the live move event.
            let replay = (testCase.setup + [testCase.move]).map { move in
                if case let .placeStone(row, column) = move { return [column, row] }
                return [-1, -1]
            }
            data.moves = try JSONDecoder().decode([OGSMove].self, from: JSONEncoder().encode(replay))
            let reopened = Game(ogsGame: data).currentPosition
            XCTAssertEqual(reopened.lastMoveNumber, echo.after.lastMoveNumber, testCase.name)
            XCTAssertEqual(reopened.nextToMove, echo.after.nextToMove, testCase.name)
            XCTAssertTrue(reopened.hasTheSamePosition(with: echo.after), testCase.name)
            XCTAssertEqual(reopened.captures, echo.after.captures, testCase.name)
        }
    }

    func testMoveAppliedIgnoresOneMoveReconnectAndCatchUpSnapshots() throws {
        let fullSnapshot = try loadGameFixture(id: 25_076_729)
        var snapshot = fullSnapshot
        snapshot.moves = Array(fullSnapshot.moves.prefix(1))
        let game = Game(ogsGame: snapshot)
        let before = game.currentPosition
        var events = [Game.AppliedMove]()
        let subscription = game.moveApplied.sink { events.append($0) }
        defer { subscription.cancel() }
        XCTAssertTrue(events.isEmpty, "Initial game construction must not be replayed on subscription")

        snapshot.moves = Array(fullSnapshot.moves.prefix(2))
        game.gameData = snapshot
        XCTAssertEqual(game.currentPosition.lastMoveNumber, before.lastMoveNumber + 1)
        XCTAssertTrue(game.currentPosition.previousPosition === before,
                      "A one-move snapshot can reuse the live parent and still must remain silent")
        XCTAssertTrue(events.isEmpty)

        snapshot.moves = Array(fullSnapshot.moves.prefix(5))
        game.gameData = snapshot
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 5)
        XCTAssertTrue(events.isEmpty)
    }

    func testEstimatedScoreStatusDistinguishesLeadsAndEvenScore() {
        let game = Game(width: 2, height: 1, blackName: "black", whiteName: "white", gameId: .OGS(1))
        XCTAssertNil(game.estimatedScoreDifference)

        game.currentPosition.estimatedScores = [[.hasStone(.black), .hasStone(.black)]]
        XCTAssertEqual(game.estimatedScoreDifference, -2)
        XCTAssertEqual(game.status, String(localized: "Black by \(2.0, specifier: "%.1f")"))

        game.currentPosition.estimatedScores = [[.hasStone(.white), .hasStone(.white)]]
        XCTAssertEqual(game.estimatedScoreDifference, 2)
        XCTAssertEqual(game.status, String(localized: "White by \(2.0, specifier: "%.1f")"))

        game.currentPosition.estimatedScores = [[.hasStone(.black), .hasStone(.white)]]
        XCTAssertEqual(game.estimatedScoreDifference, 0)
        XCTAssertEqual(
            game.status,
            String(
                localized: "Even",
                comment: "Estimated score is tied; the game has not necessarily ended"
            )
        )
    }

    func testEstimatedScoreDifferenceIncludesKomiAndClearsWithTheEstimate() throws {
        var data = try loadGameFixture(id: 27_053_412)
        data.phase = .play
        data.outcome = nil
        data.winner = nil
        data.moves = []
        data.komi = 6.5
        let game = Game(ogsGame: data)
        var estimate = Array(repeating: Array(repeating: PointState.empty, count: game.width), count: game.height)
        estimate[0][0] = .hasStone(.black)
        estimate[0][1] = .hasStone(.black)
        estimate[0][2] = .hasStone(.white)
        game.currentPosition.estimatedScores = estimate

        XCTAssertEqual(game.estimatedScoreDifference, 5.5,
                       "Count estimated ownership and komi, leaving neutral intersections out")
        XCTAssertEqual(game.status, String(localized: "White by \(5.5, specifier: "%.1f")"))

        game.currentPosition.estimatedScores = nil
        XCTAssertNil(game.estimatedScoreDifference)

        game.currentPosition.estimatedScores = estimate
        try game.makeMove(move: .placeStone(0, 0))
        XCTAssertNil(game.estimatedScoreDifference, "A new current position must not reuse the previous estimate")
    }

    func testMovesAndUndoClearEstimatesOnReusedPositions() throws {
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: .OGS(1))
        let estimate = Array(repeating: Array(repeating: PointState.hasStone(.black), count: 9), count: 9)
        let initial = game.currentPosition
        initial.estimatedScores = estimate

        let variation = try game.makeMove(move: .placeStone(2, 2), fromAnalyticsPosition: initial)
        XCTAssertNotNil(initial.estimatedScores, "Exploring a variation does not change the live estimate")
        variation.estimatedScores = estimate
        let live = try game.makeMove(move: .placeStone(2, 2))
        XCTAssertTrue(live === variation)
        XCTAssertNil(initial.estimatedScores)
        XCTAssertNil(game.estimatedScoreDifference, "Promoting an analysis node must clear its old estimate")

        // An analyzed node can carry a local estimate when an undo returns to it.
        initial.estimatedScores = estimate
        live.estimatedScores = estimate
        game.undoLastMoves(count: 1)
        XCTAssertTrue(game.currentPosition === initial)
        XCTAssertNil(initial.estimatedScores)
        XCTAssertNil(live.estimatedScores)
        XCTAssertNil(game.estimatedScoreDifference)
    }

    func testCurrentEstimateChangesNotifyGameObserversWithoutClockUpdates() throws {
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: .OGS(1))
        let estimate = Array(repeating: Array(repeating: PointState.hasStone(.black), count: 9), count: 9)
        let initial = game.currentPosition
        var notifications = 0
        let subscription = game.objectWillChange.sink { notifications += 1 }
        defer { subscription.cancel() }

        initial.estimatedScores = estimate
        XCTAssertEqual(notifications, 1)
        initial.estimatedScores = nil
        XCTAssertEqual(notifications, 2)

        try game.makeMove(move: .placeStone(2, 2))
        notifications = 0
        initial.estimatedScores = estimate
        XCTAssertEqual(notifications, 0, "A historical board must no longer notify game observers")
        game.currentPosition.estimatedScores = estimate
        XCTAssertEqual(notifications, 1)
        game.currentPosition.estimatedScores = nil
        XCTAssertEqual(notifications, 2)
    }

    func testFinishedGameFixtureReplaysMovesPassesAndScoringState() throws {
        let gameData = try loadGameFixture(id: 18_759_438)
        let game = Game(ogsGame: gameData)

        XCTAssertEqual(gameData.moves.count, 257)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, gameData.moves.count)
        XCTAssertEqual(game.currentPosition.lastMove, .pass)
        XCTAssertEqual(game.currentPosition.previousPosition?.lastMove, .pass)
        XCTAssertEqual(game.currentPosition.nextToMove, .white)
        XCTAssertEqual(game.gamePhase, .finished)
        XCTAssertEqual(game.positionByLastMoveNumber.count, gameData.moves.count + 1)

        for moveNumber in 0...gameData.moves.count {
            XCTAssertEqual(game.positionByLastMoveNumber[moveNumber]?.lastMoveNumber, moveNumber)
        }

        let removed = try XCTUnwrap(gameData.removed)
        XCTAssertEqual(game.currentPosition.removedStones, BoardPosition.points(fromPositionString: removed))
        XCTAssertEqual(game.currentPosition.gameScores?.black.total, 70)
        XCTAssertEqual(game.currentPosition.gameScores?.white.total, 126.5)
        XCTAssertEqual(game.removedStonesAccepted[.black], BoardPosition.points(fromPositionString: removed))
        XCTAssertEqual(game.removedStonesAccepted[.white], BoardPosition.points(fromPositionString: removed))
    }

    func testRefreshingIdenticalGameDataReusesTheExistingMainBranch() throws {
        let gameData = try loadGameFixture(id: 25_076_729)
        let game = Game(ogsGame: gameData)
        let originalPositions = game.positionByLastMoveNumber
        let originalFinalPosition = game.currentPosition

        game.gameData = gameData

        XCTAssertTrue(game.currentPosition === originalFinalPosition)
        XCTAssertEqual(game.positionByLastMoveNumber.count, originalPositions.count)
        for (moveNumber, position) in originalPositions {
            XCTAssertTrue(game.positionByLastMoveNumber[moveNumber] === position)
        }
        XCTAssertEqual(game.moveTree.positionsByLastMoveNumber.count, gameData.moves.count + 1)
    }

    func testLiveMovesCaptureAndUndoPreservesTheDiscardedLineAsVariation() throws {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(1))
        let moves: [Move] = [
            .placeStone(1, 1),
            .placeStone(0, 1),
            .placeStone(4, 4),
            .placeStone(1, 0),
            .placeStone(4, 3),
            .placeStone(1, 2),
            .placeStone(3, 4),
            .placeStone(2, 1)
        ]

        for move in moves {
            try game.makeMove(move: move)
        }

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 8)
        XCTAssertEqual(game.currentPosition[1, 1], .empty)
        XCTAssertEqual(game.currentPosition.captures[.white], 1)
        XCTAssertEqual(game.positionByLastMoveNumber.count, 9)

        let discardedBranchRoot = try XCTUnwrap(game.positionByLastMoveNumber[6])
        let discardedFinalPosition = game.currentPosition
        game.undoMove(numbered: 6)

        XCTAssertEqual(game.currentPosition.lastMoveNumber, 5)
        XCTAssertEqual(game.currentPosition.lastMove, .placeStone(4, 3))
        XCTAssertNil(game.positionByLastMoveNumber[6])
        XCTAssertNil(game.positionByLastMoveNumber[8])
        XCTAssertNil(game.moveTree.positionsByLastMoveNumber[6]?[0])
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[6]?[1] === discardedBranchRoot)
        XCTAssertNil(game.moveTree.positionsByLastMoveNumber[8]?[0])
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[8]?[1] === discardedFinalPosition)
        XCTAssertTrue(
            game.moveTree.nextPositionsByPosition[ObjectIdentifier(game.currentPosition)]?
                .contains { $0 === discardedBranchRoot } == true
        )
        let discardedVariation = try XCTUnwrap(game.moveTree.variation(to: discardedFinalPosition))
        XCTAssertTrue(discardedVariation.basePosition === game.currentPosition)
        XCTAssertEqual(game.moveTree.largestLastMoveNumber, 8)
        XCTAssertEqual(game.moveTree.moveNumberRange, 0..<9)
        XCTAssertEqual(game.moveTree.maxLevel, 1)

        let replacementPosition = try game.makeMove(move: .placeStone(2, 2))
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 6)
        XCTAssertEqual(game.currentPosition.lastMove, .placeStone(2, 2))
        XCTAssertEqual(game.positionByLastMoveNumber.count, 7)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[6]?[0] === replacementPosition)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[6]?[1] === discardedBranchRoot)
        XCTAssertTrue(game.moveTree.variation(to: discardedFinalPosition)?.position === discardedFinalPosition)
    }

    func testAnalysisVariationDoesNotReplaceTheLiveMainBranch() throws {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(2))
        let firstMainPosition = try game.makeMove(move: .placeStone(0, 0))
        try game.makeMove(move: .placeStone(1, 1))
        let finalMainPosition = try game.makeMove(move: .placeStone(0, 2))

        let firstVariationPosition = try game.makeMove(
            move: .placeStone(2, 2),
            fromAnalyticsPosition: firstMainPosition
        )
        let finalVariationPosition = try game.makeMove(
            move: .placeStone(2, 1),
            fromAnalyticsPosition: firstVariationPosition
        )

        XCTAssertTrue(game.currentPosition === finalMainPosition)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 3)
        XCTAssertEqual(game.moveTree.positionsByLastMoveNumber[2]?.compactMap { $0 }.count, 2)
        XCTAssertEqual(game.moveTree.positionsByLastMoveNumber[3]?.compactMap { $0 }.count, 2)

        let variation = try XCTUnwrap(game.moveTree.variation(to: finalVariationPosition))
        XCTAssertTrue(variation.basePosition === firstMainPosition)
        XCTAssertTrue(variation.position === finalVariationPosition)
        XCTAssertEqual(variation.moves, [.placeStone(2, 2), .placeStone(2, 1)])
        XCTAssertEqual(variation.nonDuplicatingMoveCoordinatesByLabel[1], [2, 2])
        XCTAssertEqual(variation.nonDuplicatingMoveCoordinatesByLabel[2], [2, 1])
    }

    func testOpeningChatAnalysisReusesMainAndLocalPrefixesWithoutPlaying() throws {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(92))
        let first = try game.makeMove(move: .placeStone(0, 0))
        let live = try game.makeMove(move: .placeStone(1, 1))
        let prefix = try game.makeMove(move: .placeStone(2, 2), fromAnalyticsPosition: first)
        game.addChatLine(try decodeAnalysisChatLine(name: "Shared", from: 0, moves: "aacc..dd"))
        let line = try XCTUnwrap(game.visibleChatLog.last)
        let preview = try XCTUnwrap(line.variation)
        let previewParent = preview.position.previousPosition
        var movesPlayed = 0
        let subscription = game.moveApplied.sink { _ in movesPlayed += 1 }
        defer { subscription.cancel() }

        let tip = try XCTUnwrap(game.openChatVariationInAnalysis(line))
        XCTAssertTrue(game.moveTree.contains(tip))
        XCTAssertFalse(tip === preview.position)
        XCTAssertTrue(tip.previousPosition?.previousPosition === prefix)
        XCTAssertTrue(preview.position.previousPosition === previewParent, "The chat preview stays independent.")
        XCTAssertTrue(tip.hasTheSamePosition(with: preview.position))
        XCTAssertEqual(game.moveTree.variation(to: tip)?.moves, [.placeStone(2, 2), .pass, .placeStone(3, 3)])
        XCTAssertFalse(game.moveTree.isConditionalMovePosition(tip))
        let count = game.moveTree.indexByBoardPosition.count
        XCTAssertTrue(game.openChatVariationInAnalysis(line) === tip)
        XCTAssertEqual(game.moveTree.indexByBoardPosition.count, count)
        XCTAssertTrue(game.currentPosition === live)
        XCTAssertEqual(game.positionByLastMoveNumber.count, 3)
        XCTAssertTrue(game.positionByLastMoveNumber[2] === live)
        XCTAssertEqual(movesPlayed, 0)
    }

    func testChatAnalysisRejectsReplacedOrUndoneLinesAndKeepsMarksOnlyMessages() throws {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(93))
        let live = try game.makeMove(move: .placeStone(0, 0))
        var marks = try decodeAnalysisChatLine(name: "Marks", from: 1, moves: "")
        marks.variationData?.marks = ["triangle": "bb"]
        game.addChatLine(marks)
        let message = try XCTUnwrap(game.visibleChatLog.last)
        XCTAssertTrue(game.openChatVariationInAnalysis(message) === live)
        XCTAssertEqual(message.variation?.markups[BoardPoint(row: 1, column: 1)]?.shapes, [.triangle])
        game.addChatLine(try decodeAnalysisChatLine(name: "Line", from: 1, moves: "bbcc"))
        let old = try XCTUnwrap(game.visibleChatLog.last)
        game.addChatLine(try decodeAnalysisChatLine(name: "Line", from: 1, moves: "ddee"))
        let replacement = try XCTUnwrap(game.visibleChatLog.last)
        XCTAssertEqual(old.id, replacement.id)
        XCTAssertNil(game.openChatVariationInAnalysis(old))
        game.undoLastMoves(count: 1)
        XCTAssertNil(game.openChatVariationInAnalysis(replacement))
        XCTAssertEqual(game.moveTree.indexByBoardPosition.count, 2)
        XCTAssertTrue(game.currentPosition === game.initialPosition)
    }

    private func freeHandicapFixture() throws -> OGSGame {
        var data = try loadGameFixture(id: 25_076_729)
        data.moves = []
        data.handicap = 3
        data.freeHandicapPlacement = true
        data.disableAnalysis = false
        data.initialPlayer = .black
        data.initialState = .init(black: "", white: "")
        data.phase = .play
        data.outcome = nil
        return data
    }

    func testChatPreviewAndAnalysisPlayTheSameFreeHandicapLine() throws {
        let game = Game(ogsGame: try freeHandicapFixture())
        let first = try game.makeMove(move: .placeStone(0, 0))
        var events = 0
        let observer = game.moveApplied.sink { _ in events += 1 }
        defer { observer.cancel() }

        game.addChatLine(try decodeAnalysisChatLine(name: "Opening", from: 1, moves: "bbccdd"))
        let line = try XCTUnwrap(game.chatLog.last)
        let preview = try XCTUnwrap(line.variation)
        XCTAssertTrue(preview.basePosition === first)
        XCTAssertEqual(preview.position[1, 1], .hasStone(.black))
        XCTAssertEqual(preview.position[2, 2], .hasStone(.black))
        XCTAssertEqual(preview.position[3, 3], .hasStone(.white))
        XCTAssertFalse(game.moveTree.contains(preview.position))
        let opened = try XCTUnwrap(game.openChatVariationInAnalysis(line))
        XCTAssertTrue(opened.hasTheSamePosition(with: preview.position))
        XCTAssertEqual(moveTreePath(from: first, to: opened).map(\.nextToMove), [.black, .white, .black])
        XCTAssertTrue(game.currentPosition === first)
        XCTAssertEqual(events, 0)
    }

    func testConditionalPlanReplaysAfterTheRulesArriveEvenWhenTheFirstStoneLooksTheSame() throws {
        let data = try freeHandicapFixture()
        let game = Game(width: data.width, height: data.height, blackName: "Black", whiteName: "White",
                        gameId: .OGS(data.gameId))
        game.gamePhase = .play
        let owner = data.players.white.id
        let moves: [Move] = [.placeStone(0, 0), .placeStone(1, 1), .placeStone(2, 2), .placeStone(3, 3)]
        let plan = try ConditionalMovePlan(gameID: data.gameId, ownerID: owner, rootMoveNumber: 0, paths: [moves])
        XCTAssertTrue(game.setConditionalMovePlan(plan, expectedOwnerID: owner))
        let provisional = try XCTUnwrap(game.conditionalMoveBranches.first?.position)
        XCTAssertEqual(provisional[1, 1], .hasStone(.white))

        game.gameData = data
        let terminal = try XCTUnwrap(game.conditionalMoveBranches.first?.position)
        let branch = moveTreePath(from: game.initialPosition, to: terminal)
        XCTAssertEqual(branch.map(\.nextToMove), [.black, .black, .white, .black])
        XCTAssertEqual(terminal[1, 1], .hasStone(.black))
        XCTAssertEqual(terminal[3, 3], .hasStone(.white))
        XCTAssertFalse(game.moveTree.isConditionalMovePosition(provisional))
        XCTAssertTrue(game.setConditionalMovePlan(plan, expectedOwnerID: owner))
        XCTAssertTrue(game.conditionalMoveBranches.first?.position === terminal)
        XCTAssertTrue(game.currentPosition === game.initialPosition)
        let reused = try game.makeMove(move: moves[0])
        XCTAssertTrue(reused === branch.first)
        XCTAssertEqual(reused.nextToMove, .black)
    }

    func testWhiteCanPlanAReplyOnlyOnceTheNextHandicapStoneGivesWhiteTheTurn() throws {
        let data = try freeHandicapFixture()
        let owner = data.players.white.id
        let service = OGSService(previewState: .init(user: data.players.white, isLoggedIn: true))
        let game = Game(ogsGame: data)
        game.ogs = service
        defer { withExtendedLifetime(service) {} }

        let first = try game.makeMove(move: .placeStone(0, 0))
        let second = try game.makeMove(move: .placeStone(1, 1), fromAnalyticsPosition: first)
        let third = try game.makeMove(move: .placeStone(2, 2), fromAnalyticsPosition: second)
        XCTAssertNil(game.conditionalMoveAdditionEffect(endingAt: third, ownerID: owner))
        XCTAssertNil(game.conditionalMovePlanByAddingVariation(endingAt: third, ownerID: owner))

        XCTAssertTrue(try game.makeMove(move: .placeStone(1, 1)) === second)
        let reply = try game.makeMove(move: .placeStone(3, 3), fromAnalyticsPosition: third)
        XCTAssertEqual(game.conditionalMoveAdditionEffect(endingAt: reply, ownerID: owner), .addsVariation)
        let plan = try XCTUnwrap(game.conditionalMovePlanByAddingVariation(endingAt: reply, ownerID: owner))
        XCTAssertEqual(plan.rootMoveNumber, 2)
        XCTAssertEqual(plan.orderedPaths().first?.moves, [.placeStone(2, 2), .placeStone(3, 3)])
        XCTAssertTrue(game.currentPosition === second)
    }

    func testChatAnalysisReconstructionUsesSelfCaptureRuleAndKeepsMalformedLinesVisible() throws {
        var gameData = try loadGameFixture(id: 25_076_729)
        gameData.gameId = 246
        gameData.width = 3
        gameData.height = 3
        gameData.moves = []
        gameData.handicap = 0
        gameData.freeHandicapPlacement = false
        gameData.initialPlayer = .black
        gameData.initialState = .init(
            black: "",
            white: "baabcbbc"
        )
        gameData.allowSelfCapture = true

        let selfCaptureGame = Game(ogsGame: gameData)
        selfCaptureGame.addChatLine(
            try decodeAnalysisChatLine(
                name: "Self capture",
                from: 0,
                moves: "bb"
            )
        )
        let selfCaptureLine = try XCTUnwrap(selfCaptureGame.chatLog.last)
        XCTAssertEqual(selfCaptureLine.body, "Self capture")
        let selfCaptureVariation = try XCTUnwrap(selfCaptureLine.variation)
        XCTAssertEqual(selfCaptureVariation.moves, [.placeStone(1, 1)])
        XCTAssertEqual(selfCaptureVariation.position[1, 1], .empty)
        let opened = try XCTUnwrap(selfCaptureGame.openChatVariationInAnalysis(selfCaptureLine))
        XCTAssertEqual(opened[1, 1], .empty)
        XCTAssertEqual(opened.lastMoveNumber, 1)
        XCTAssertEqual(selfCaptureGame.currentPosition.lastMoveNumber, 0)

        selfCaptureGame.addChatLine(
            try decodeAnalysisChatLine(
                name: "Out of bounds",
                from: 0,
                moves: "az"
            )
        )
        let malformedLine = try XCTUnwrap(selfCaptureGame.chatLog.last)
        XCTAssertEqual(malformedLine.body, "Out of bounds")
        XCTAssertNotNil(malformedLine.variationData)
        XCTAssertNil(malformedLine.variation)
        XCTAssertNil(selfCaptureGame.openChatVariationInAnalysis(malformedLine))

        gameData.allowSelfCapture = false
        let standardGame = Game(ogsGame: gameData)
        standardGame.addChatLine(
            try decodeAnalysisChatLine(
                name: "Illegal self capture",
                from: 0,
                moves: "bb"
            )
        )
        XCTAssertEqual(standardGame.chatLog.last?.body, "Illegal self capture")
        XCTAssertNil(standardGame.chatLog.last?.variation)
    }

    func testMoveTreeNavigationUsesNearestForkAndDisplayedLevels() throws {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(7))
        let mainPosition1 = try game.makeMove(move: .placeStone(0, 0))
        let mainPosition2 = try game.makeMove(move: .placeStone(0, 1))
        let mainPosition3 = try game.makeMove(move: .placeStone(0, 2))

        let unaryBranch = try game.makeMove(
            move: .placeStone(4, 4),
            fromAnalyticsPosition: mainPosition3
        )
        let unaryBranchContinuation = try game.makeMove(
            move: .placeStone(4, 3),
            fromAnalyticsPosition: unaryBranch
        )
        let staleChild = BoardPosition(
            fromPreviousPosition: mainPosition3,
            lastMove: .pass
        )
        game.moveTree.nextPositionsByPosition[
            ObjectIdentifier(mainPosition3),
            default: []
        ].append(contentsOf: [unaryBranch, staleChild])
        XCTAssertNil(
            game.moveTree.nearestParentWithMultipleChildren(for: staleChild)
        )
        XCTAssertNil(
            game.moveTree.nearestParentWithMultipleChildren(
                for: unaryBranchContinuation
            )
        )
        XCTAssertTrue(game.moveTree.canRemoveBranch(startingAt: unaryBranch))
        XCTAssertFalse(game.moveTree.canRemoveBranch(startingAt: mainPosition2))

        let firstBranch = try game.makeMove(
            move: .placeStone(2, 2),
            fromAnalyticsPosition: mainPosition1
        )
        let firstBranchContinuation = try game.makeMove(
            move: .placeStone(2, 3),
            fromAnalyticsPosition: firstBranch
        )
        let secondBranch = try game.makeMove(
            move: .placeStone(3, 2),
            fromAnalyticsPosition: mainPosition1
        )

        XCTAssertTrue(
            game.moveTree.nearestParentWithMultipleChildren(
                for: firstBranchContinuation
            ) === mainPosition1
        )
        XCTAssertTrue(
            game.moveTree.nearestParentWithMultipleChildren(
                for: mainPosition2
            ) === mainPosition1
        )

        XCTAssertNil(game.moveTree.adjacentBranch(from: mainPosition2, direction: .previous))
        XCTAssertTrue(
            game.moveTree.adjacentBranch(from: mainPosition2, direction: .next) === firstBranch
        )
        XCTAssertTrue(
            game.moveTree.adjacentBranch(from: firstBranch, direction: .previous) === mainPosition2
        )
        XCTAssertTrue(
            game.moveTree.adjacentBranch(from: firstBranch, direction: .next) === secondBranch
        )
        XCTAssertTrue(
            game.moveTree.adjacentBranch(from: secondBranch, direction: .previous) === firstBranch
        )
        XCTAssertNil(game.moveTree.adjacentBranch(from: secondBranch, direction: .next))

        let nestedSibling = try game.makeMove(
            move: .placeStone(3, 3),
            fromAnalyticsPosition: firstBranch
        )
        XCTAssertTrue(
            game.moveTree.nearestParentWithMultipleChildren(
                for: firstBranchContinuation
            ) === firstBranch
        )
        XCTAssertTrue(
            game.moveTree.nearestParentWithMultipleChildren(
                for: firstBranch
            ) === mainPosition1
        )
        XCTAssertTrue(
            game.moveTree.removeBranch(startingAt: nestedSibling) === firstBranch
        )
        XCTAssertTrue(
            game.moveTree.nearestParentWithMultipleChildren(
                for: firstBranchContinuation
            ) === mainPosition1
        )

        let passBranch = try game.makeMove(move: .pass, fromAnalyticsPosition: mainPosition1)
        let passContinuation = try game.makeMove(move: .pass, fromAnalyticsPosition: passBranch)
        XCTAssertTrue(
            game.moveTree.nearestParentWithMultipleChildren(
                for: passContinuation
            ) === mainPosition1
        )

        let rootBranch = try game.makeMove(
            move: .placeStone(4, 0),
            fromAnalyticsPosition: game.initialPosition
        )
        XCTAssertTrue(
            game.moveTree.nearestParentWithMultipleChildren(
                for: rootBranch
            ) === game.initialPosition
        )
    }

    func testRemoveBranchDeletesSubtreeAndPreservesMainAndSiblingBranches() throws {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(8))
        let mainPosition1 = try game.makeMove(move: .placeStone(0, 0))
        let mainPosition2 = try game.makeMove(move: .placeStone(0, 1))
        let mainPosition3 = try game.makeMove(move: .placeStone(0, 2))

        let removedPosition2 = try game.makeMove(
            move: .placeStone(2, 2),
            fromAnalyticsPosition: mainPosition1
        )
        let removedPosition3 = try game.makeMove(
            move: .placeStone(2, 3),
            fromAnalyticsPosition: removedPosition2
        )
        let removedPosition4 = try game.makeMove(
            move: .placeStone(3, 3),
            fromAnalyticsPosition: removedPosition3
        )
        let removedPosition5 = try game.makeMove(
            move: .placeStone(4, 4),
            fromAnalyticsPosition: removedPosition4
        )
        let siblingPosition2 = try game.makeMove(
            move: .placeStone(3, 2),
            fromAnalyticsPosition: mainPosition1
        )
        let siblingPosition3 = try game.makeMove(
            move: .placeStone(3, 3),
            fromAnalyticsPosition: siblingPosition2
        )
        let siblingPosition4 = try game.makeMove(
            move: .placeStone(4, 3),
            fromAnalyticsPosition: siblingPosition3
        )

        var publicationCount = 0
        let observation = game.moveTree.objectWillChange.sink {
            publicationCount += 1
        }

        XCTAssertNil(game.moveTree.removeBranch(startingAt: game.initialPosition))
        XCTAssertNil(game.moveTree.removeBranch(startingAt: mainPosition2))
        XCTAssertEqual(publicationCount, 0)

        let parentPosition = game.moveTree.removeBranch(startingAt: removedPosition2)

        XCTAssertTrue(parentPosition === mainPosition1)
        XCTAssertEqual(publicationCount, 1)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[2]?[0] === mainPosition2)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[2]?[1] === siblingPosition2)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[0] === mainPosition3)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[1] === siblingPosition3)
        XCTAssertNil(game.moveTree.indexByBoardPosition[ObjectIdentifier(removedPosition2)])
        XCTAssertNil(game.moveTree.indexByBoardPosition[ObjectIdentifier(removedPosition3)])
        XCTAssertNil(game.moveTree.indexByBoardPosition[ObjectIdentifier(removedPosition4)])
        XCTAssertNil(game.moveTree.indexByBoardPosition[ObjectIdentifier(removedPosition5)])
        XCTAssertNil(game.moveTree.positionsByLastMoveNumber[5])
        XCTAssertEqual(game.moveTree.indexByBoardPosition[ObjectIdentifier(siblingPosition2)], 1)
        XCTAssertEqual(game.moveTree.levelByBoardPosition[ObjectIdentifier(siblingPosition2)], 1)
        XCTAssertEqual(game.moveTree.largestLastMoveNumber, 4)
        XCTAssertEqual(game.moveTree.moveNumberRange, 0..<5)
        XCTAssertEqual(game.moveTree.maxLevel, 1)

        let mainChildren = try XCTUnwrap(
            game.moveTree.nextPositionsByPosition[ObjectIdentifier(mainPosition1)]
        )
        XCTAssertTrue(mainChildren.contains { $0 === mainPosition2 })
        XCTAssertTrue(mainChildren.contains { $0 === siblingPosition2 })
        XCTAssertFalse(mainChildren.contains { $0 === removedPosition2 })
        XCTAssertTrue(
            game.moveTree.nextPositionsByPosition[ObjectIdentifier(siblingPosition2)]?.first
                === siblingPosition3
        )
        XCTAssertTrue(
            game.moveTree.nextPositionsByPosition[ObjectIdentifier(siblingPosition3)]?.first
                === siblingPosition4
        )
        withExtendedLifetime(observation) {}
    }

    func testUndoLastMovesDemotesTwoMovesClampsAtRootAndClearsRequest() throws {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(3))
        for move in [
            Move.placeStone(0, 0),
            .placeStone(1, 1),
            .placeStone(0, 1),
            .placeStone(1, 2),
        ] {
            try game.makeMove(move: move)
        }

        let retainedPosition = try XCTUnwrap(game.positionByLastMoveNumber[2])
        let discardedBranchRoot = try XCTUnwrap(game.positionByLastMoveNumber[3])
        let discardedFinalPosition = game.currentPosition
        XCTAssertTrue(
            game.moveTree.nextPositionsByPosition[ObjectIdentifier(retainedPosition)]?
                .contains { $0 === discardedBranchRoot } == true
        )

        game.undoRequest = OGSUndoRequest(moveNumber: 4, requestedBy: 1, moveCount: 2)
        game.undoLastMoves(count: 2)

        XCTAssertTrue(game.currentPosition === retainedPosition)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 2)
        XCTAssertNil(game.undoRequest)
        XCTAssertNil(game.positionByLastMoveNumber[3])
        XCTAssertNil(game.positionByLastMoveNumber[4])
        XCTAssertNil(game.moveTree.positionsByLastMoveNumber[3]?[0])
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[1] === discardedBranchRoot)
        XCTAssertNil(game.moveTree.positionsByLastMoveNumber[4]?[0])
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[4]?[1] === discardedFinalPosition)
        XCTAssertTrue(
            game.moveTree.nextPositionsByPosition[ObjectIdentifier(retainedPosition)]?
                .contains { $0 === discardedBranchRoot } == true
        )
        let discardedVariation = try XCTUnwrap(game.moveTree.variation(to: discardedFinalPosition))
        XCTAssertTrue(discardedVariation.basePosition === retainedPosition)
        XCTAssertEqual(game.moveTree.largestLastMoveNumber, 4)
        XCTAssertEqual(game.moveTree.moveNumberRange, 0..<5)
        XCTAssertEqual(game.moveTree.maxLevel, 1)

        let replacementPosition = try game.makeMove(move: .placeStone(3, 3))
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[0] === replacementPosition)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[1] === discardedBranchRoot)
        XCTAssertTrue(
            game.moveTree.nextPositionsByPosition[ObjectIdentifier(retainedPosition)]?
                .contains { $0 === replacementPosition } == true
        )
        XCTAssertTrue(game.moveTree.variation(to: discardedFinalPosition)?.position === discardedFinalPosition)

        game.undoRequest = OGSUndoRequest(moveNumber: 3, moveCount: 99)
        game.undoLastMoves(count: 99)

        XCTAssertTrue(game.currentPosition === game.initialPosition)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertNil(game.undoRequest)
        XCTAssertEqual(Set(game.positionByLastMoveNumber.keys), [0])
        XCTAssertEqual(Set(game.moveTree.positionsByLastMoveNumber.keys), [0, 1, 2, 3, 4])
        XCTAssertEqual(game.moveTree.largestLastMoveNumber, 4)
        XCTAssertEqual(game.moveTree.moveNumberRange, 0..<5)
        XCTAssertTrue(game.moveTree.variation(to: discardedFinalPosition)?.basePosition === game.initialPosition)
    }

    func testUndoDemotionPreservesSiblingAnalysisVariation() throws {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(6))
        try game.makeMove(move: .placeStone(0, 0))
        let retainedPosition = try game.makeMove(move: .placeStone(1, 1))
        let discardedBranchRoot = try game.makeMove(move: .placeStone(0, 1))
        let discardedFinalPosition = try game.makeMove(move: .placeStone(1, 2))
        let siblingBranchRoot = try game.makeMove(
            move: .placeStone(3, 3),
            fromAnalyticsPosition: retainedPosition
        )
        let siblingFinalPosition = try game.makeMove(
            move: .placeStone(4, 4),
            fromAnalyticsPosition: siblingBranchRoot
        )

        game.undoLastMoves(count: 2)

        XCTAssertNil(game.moveTree.positionsByLastMoveNumber[3]?[0])
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[1] === discardedBranchRoot)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[2] === siblingBranchRoot)
        XCTAssertNil(game.moveTree.positionsByLastMoveNumber[4]?[0])
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[4]?[1] === discardedFinalPosition)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[4]?[2] === siblingFinalPosition)
        XCTAssertTrue(game.moveTree.variation(to: discardedFinalPosition)?.basePosition === retainedPosition)
        XCTAssertTrue(game.moveTree.variation(to: siblingFinalPosition)?.basePosition === retainedPosition)

        let replacementPosition = try game.makeMove(move: .placeStone(2, 2))
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[0] === replacementPosition)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[1] === discardedBranchRoot)
        XCTAssertTrue(game.moveTree.positionsByLastMoveNumber[3]?[2] === siblingBranchRoot)
        let retainedChildren = try XCTUnwrap(
            game.moveTree.nextPositionsByPosition[ObjectIdentifier(retainedPosition)]
        )
        XCTAssertTrue(retainedChildren.first === replacementPosition)
    }

    func testShorterAuthoritativeGameDataDemotesMissedUndoTail() throws {
        let fullGameData = try loadGameFixture(id: 25_076_729)
        var shortenedGameData = fullGameData
        let game = Game(ogsGame: fullGameData)
        let originalFinalPosition = game.currentPosition
        let retainedMoveNumber = fullGameData.moves.count - 2
        let retainedPosition = try XCTUnwrap(game.positionByLastMoveNumber[retainedMoveNumber])
        let staleBranchRoot = try XCTUnwrap(game.positionByLastMoveNumber[retainedMoveNumber + 1])

        shortenedGameData.moves = Array(fullGameData.moves.prefix(retainedMoveNumber))
        game.gameData = shortenedGameData

        XCTAssertTrue(game.currentPosition === retainedPosition)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, retainedMoveNumber)
        XCTAssertNil(game.positionByLastMoveNumber[retainedMoveNumber + 1])
        XCTAssertNil(game.moveTree.positionsByLastMoveNumber[retainedMoveNumber + 1]?[0])
        XCTAssertTrue(
            game.moveTree.positionsByLastMoveNumber[retainedMoveNumber + 1]?[1] === staleBranchRoot
        )
        XCTAssertTrue(
            game.moveTree.nextPositionsByPosition[ObjectIdentifier(retainedPosition)]?
                .contains { $0 === staleBranchRoot } == true
        )
        let staleFinalPosition = try XCTUnwrap(
            game.moveTree.positionsByLastMoveNumber[shortenedGameData.moves.count + 2]?[1]
        )
        XCTAssertTrue(game.moveTree.variation(to: staleFinalPosition)?.basePosition === retainedPosition)
        XCTAssertEqual(game.moveTree.largestLastMoveNumber, retainedMoveNumber + 2)
        XCTAssertEqual(game.moveTree.moveNumberRange, 0..<(retainedMoveNumber + 3))

        game.gameData = fullGameData

        XCTAssertTrue(game.currentPosition === originalFinalPosition)
        XCTAssertTrue(
            game.moveTree.positionsByLastMoveNumber[retainedMoveNumber + 1]?[0] === staleBranchRoot
        )
        XCTAssertEqual(
            game.moveTree.positionsByLastMoveNumber[retainedMoveNumber + 1]?.compactMap { $0 }.count,
            1
        )
    }

    func testUndoRequestCoordinatesCountPassesAndExcludeCapturedStones() throws {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(4))
        let moves: [Move] = [
            .placeStone(1, 1),
            .placeStone(0, 1),
            .pass,
            .placeStone(1, 0),
            .placeStone(4, 4),
            .placeStone(1, 2),
            .pass,
            .placeStone(2, 1),
        ]
        for move in moves {
            try game.makeMove(move: move)
        }

        XCTAssertEqual(game.currentPosition[1, 1], .empty)

        game.undoRequest = OGSUndoRequest(moveNumber: 8, moveCount: 2)
        XCTAssertEqual(game.undoRequestCoordinates, [[2, 1]])

        game.undoRequest = OGSUndoRequest(moveNumber: 8, moveCount: 8)
        XCTAssertEqual(
            game.undoRequestCoordinates,
            [[2, 1], [1, 2], [4, 4], [1, 0], [0, 1]]
        )
        XCTAssertFalse(game.undoRequestCoordinates.contains([1, 1]))
    }

    func testUndoRequestStatusRolesAvailabilityAndMoveClearing() throws {
        let black = OGSUser(username: "Black player", id: 1)
        let white = OGSUser(username: "White player", id: 2)
        let service = OGSService(previewState: .init(user: black, isLoggedIn: true))
        let game = Game(width: 5, height: 5, blackName: black.username, whiteName: white.username, gameId: .OGS(5))
        game.blackPlayer = black
        game.whitePlayer = white
        game.ogs = service
        game.gamePhase = .play
        game.clock = OGSClock(
            blackTime: ThinkingTime(),
            whiteTime: ThinkingTime(),
            currentPlayerColor: .black,
            lastMoveTime: 0,
            currentPlayerId: black.id,
            blackPlayerId: black.id,
            whitePlayerId: white.id
        )
        try game.makeMove(move: .placeStone(0, 0))

        XCTAssertTrue(game.undoable)

        game.undoRequest = OGSUndoRequest(moveNumber: 1, requestedBy: white.id)
        XCTAssertTrue(game.hasCurrentUndoRequest)
        XCTAssertTrue(game.canAcceptUndo)
        XCTAssertFalse(game.canCancelUndo)
        XCTAssertEqual(game.status, "Undo requested")
        XCTAssertFalse(game.undoable)

        game.undoRequest = OGSUndoRequest(moveNumber: 1, requestedBy: black.id)
        XCTAssertFalse(game.canAcceptUndo)
        XCTAssertTrue(game.canCancelUndo)
        XCTAssertEqual(game.status, "Undo requested")

        game.undoRequest = OGSUndoRequest(moveNumber: 1, requestedBy: 999)
        XCTAssertTrue(game.canAcceptUndo)
        XCTAssertFalse(game.canCancelUndo)
        XCTAssertEqual(game.status, "Undo requested")

        game.undoRequest = OGSUndoRequest(moveNumber: 0, requestedBy: white.id)
        XCTAssertFalse(game.hasCurrentUndoRequest)
        XCTAssertFalse(game.canAcceptUndo)
        XCTAssertFalse(game.canCancelUndo)
        XCTAssertTrue(game.undoRequestCoordinates.isEmpty)
        XCTAssertNotEqual(game.status, "Undo requested")

        game.undoRequest = OGSUndoRequest(moveNumber: 1)
        XCTAssertTrue(game.canAcceptUndo)
        XCTAssertFalse(game.canCancelUndo)

        try game.makeMove(move: .placeStone(1, 1))
        XCTAssertNil(game.undoRequest)
    }

    func testConditionalMovePlanFlattensDeterministicBranchesAndPasses() throws {
        let game = Game(
            width: 19,
            height: 19,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(42)
        )
        game.gamePhase = .play
        let plan = try ConditionalMovePlan(
            gameID: 42,
            ownerID: 7,
            rootMoveNumber: 0,
            paths: [
                [.pass, .placeStone(11, 11)],
                [
                    .placeStone(9, 9),
                    .placeStone(9, 10),
                    .placeStone(8, 9),
                    .placeStone(8, 10),
                ],
                [
                    .placeStone(9, 9),
                    .placeStone(9, 10),
                    .placeStone(10, 9),
                    .placeStone(10, 10),
                ],
            ]
        )

        XCTAssertTrue(game.setConditionalMovePlan(plan, expectedOwnerID: 7))
        XCTAssertEqual(
            game.conditionalMoveBranches.map(\.id),
            ["0:..ll", "0:jjkjjiki", "0:jjkjjkkk"]
        )
        XCTAssertEqual(game.conditionalMoveBranches[0].moves, [.pass, .placeStone(11, 11)])
        XCTAssertTrue(
            game.conditionalMoveBranches.allSatisfy {
                $0.variation.basePosition === game.initialPosition
                    && $0.variation.position === $0.position
            }
        )
        XCTAssertEqual(game.conditionalMoveBranches[0].position.lastMoveNumber, 2)
        XCTAssertEqual(game.conditionalMoveBranches[0].position[11, 11], .hasStone(.white))
        XCTAssertEqual(game.conditionalMoveBranches[1].position[9, 9], .hasStone(.black))
        XCTAssertEqual(game.conditionalMoveBranches[1].position[9, 10], .hasStone(.white))
        XCTAssertEqual(game.conditionalMoveBranches[1].position[8, 9], .hasStone(.black))
        XCTAssertEqual(game.conditionalMoveBranches[1].position[8, 10], .hasStone(.white))
    }

    func testConditionalMovePlanProjectsOpponentOnlyTerminalLeaf() throws {
        let game = Game(
            width: 9,
            height: 9,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(50)
        )
        game.gamePhase = .play
        let plan = try ConditionalMovePlan(
            gameID: 50,
            ownerID: 7,
            rootMoveNumber: 0,
            paths: [[.placeStone(4, 4)]]
        )

        XCTAssertTrue(game.setConditionalMovePlan(plan, expectedOwnerID: 7))
        let branch = try XCTUnwrap(game.conditionalMoveBranches.first)
        XCTAssertEqual(game.conditionalMoveBranches.count, 1)
        XCTAssertEqual(branch.id, "0:ee")
        XCTAssertEqual(branch.moves, [.placeStone(4, 4)])
        XCTAssertTrue(game.moveTree.contains(branch.position))
        XCTAssertTrue(
            game.moveTree.isConditionalVariationPosition(branch.position)
        )
        XCTAssertEqual(branch.position.lastMove, .placeStone(4, 4))
        XCTAssertEqual(branch.position.nextToMove, .white)
    }

    func testConditionalMovePlanEditorMergesConflictsAndRemovesLeaves() throws {
        let ownerID = 7
        let original = try ConditionalMovePlan(
            gameID: 50,
            ownerID: ownerID,
            rootMoveNumber: 12,
            paths: [
                [.placeStone(0, 0), .placeStone(1, 1), .placeStone(2, 2), .placeStone(3, 3)],
                [.pass, .placeStone(4, 4)],
            ]
        )

        let mergedSibling = try XCTUnwrap(
            original.addingCompleteVariation(
                [.placeStone(0, 0), .placeStone(1, 1), .placeStone(2, 3), .placeStone(3, 2)],
                ownerID: ownerID
            )
        )
        XCTAssertEqual(mergedSibling.orderedPaths().map(\.moves), [
            [.pass, .placeStone(4, 4)],
            [.placeStone(0, 0), .placeStone(1, 1), .placeStone(2, 2), .placeStone(3, 3)],
            [.placeStone(0, 0), .placeStone(1, 1), .placeStone(2, 3), .placeStone(3, 2)],
        ])
        XCTAssertNil(
            mergedSibling.addingCompleteVariation(
                [.placeStone(0, 0), .placeStone(1, 1), .placeStone(2, 2), .placeStone(3, 3)],
                ownerID: ownerID
            )
        )

        let replacement = try XCTUnwrap(
            mergedSibling.addingCompleteVariation(
                [.placeStone(0, 0), .placeStone(4, 0), .placeStone(0, 4), .placeStone(4, 4)],
                ownerID: ownerID
            )
        )
        XCTAssertEqual(replacement.orderedPaths().map(\.moves), [
            [.pass, .placeStone(4, 4)],
            [.placeStone(0, 0), .placeStone(4, 0), .placeStone(0, 4), .placeStone(4, 4)],
        ])
        XCTAssertNil(
            replacement.addingCompleteVariation(
                [.placeStone(3, 0)],
                ownerID: ownerID
            )
        )

        let passID = try XCTUnwrap(
            replacement.orderedPaths().first { $0.moves.first == .pass }
        ).variationID
        let withoutPass = try XCTUnwrap(
            replacement.removingVariations([passID], ownerID: ownerID)
        )
        XCTAssertEqual(withoutPass.orderedPaths().count, 1)
        let lastID = try XCTUnwrap(withoutPass.orderedPaths().first).variationID
        let empty = try XCTUnwrap(
            withoutPass.removingVariations([lastID], ownerID: ownerID)
        )
        XCTAssertTrue(empty.root.children.isEmpty)
    }

    func testConditionalMovePlanClassifiesAdditionEffectWithoutRebuilding() throws {
        let plan = try ConditionalMovePlan(
            gameID: 50,
            ownerID: 7,
            rootMoveNumber: 12,
            paths: [
                [.placeStone(0, 0), .placeStone(1, 1), .placeStone(2, 2), .placeStone(3, 3)],
                [.placeStone(0, 0), .placeStone(1, 1), .placeStone(2, 3), .placeStone(3, 2)],
                [.pass],
            ]
        )

        XCTAssertEqual(
            plan.additionEffect(byAddingCompleteVariation: [
                .placeStone(0, 0), .placeStone(1, 1),
                .placeStone(2, 2), .placeStone(3, 3),
            ]),
            .noChange
        )
        XCTAssertEqual(
            plan.additionEffect(byAddingCompleteVariation: [
                .placeStone(0, 0), .placeStone(1, 1),
            ]),
            .noChange
        )
        XCTAssertEqual(
            plan.additionEffect(byAddingCompleteVariation: [
                .placeStone(0, 0), .placeStone(1, 1),
                .placeStone(4, 0), .placeStone(0, 4),
            ]),
            .addsVariation
        )
        XCTAssertEqual(
            plan.additionEffect(byAddingCompleteVariation: [
                .placeStone(4, 4), .placeStone(4, 3),
            ]),
            .addsVariation
        )
        XCTAssertEqual(
            plan.additionEffect(byAddingCompleteVariation: [
                .placeStone(0, 0), .placeStone(4, 0),
            ]),
            .replacesExistingVariations
        )
        XCTAssertEqual(
            plan.additionEffect(byAddingCompleteVariation: [
                .placeStone(0, 0), .placeStone(1, 1),
                .placeStone(2, 2), .placeStone(4, 0),
            ]),
            .replacesExistingVariations
        )
        XCTAssertEqual(
            plan.additionEffect(byAddingCompleteVariation: [
                .pass, .placeStone(4, 4),
            ]),
            .replacesExistingVariations
        )
        XCTAssertNil(
            plan.additionEffect(
                byAddingCompleteVariation: [.placeStone(0, 0)]
            )
        )
    }

    func testDeleteBranchCoordinatesConditionalVariationsInItsSubtree() throws {
        let game = Game(
            width: 5,
            height: 5,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(52)
        )
        game.gamePhase = .play
        let plan = try ConditionalMovePlan(
            gameID: 52,
            ownerID: 7,
            rootMoveNumber: 0,
            paths: [
                [.placeStone(1, 1), .placeStone(2, 2), .placeStone(3, 3), .placeStone(4, 4)],
                [.placeStone(1, 1), .placeStone(2, 2), .placeStone(3, 2), .placeStone(4, 2)],
                [.pass, .placeStone(0, 0)],
            ]
        )
        XCTAssertTrue(game.setConditionalMovePlan(plan, expectedOwnerID: 7))

        let sharedBranch = try XCTUnwrap(
            game.conditionalMoveBranches.first {
                $0.moves.first == .placeStone(1, 1)
            }
        )
        let sharedPrefix = try XCTUnwrap(
            moveTreePath(
                from: game.currentPosition,
                to: sharedBranch.position
            ).first
        )
        let expectedIDs = Set(
            game.conditionalMoveBranches
                .filter { $0.moves.first == .placeStone(1, 1) }
                .map(\.variationID)
        )

        XCTAssertEqual(
            game.moveTree.conditionalVariationIDs(
                inSubtreeStartingAt: sharedPrefix
            ),
            expectedIDs
        )
        XCTAssertTrue(
            game.moveTree.canStructurallyRemoveBranch(startingAt: sharedPrefix)
        )
        XCTAssertFalse(game.moveTree.canRemoveBranch(startingAt: sharedPrefix))
        XCTAssertNil(game.moveTree.removeBranch(startingAt: sharedPrefix))
    }

    func testConditionalMovePlanRemovalRejectsUnknownVariationIDs() throws {
        let ownerID = 7
        let owner = OGSUser(username: "white", id: ownerID)
        let opponent = OGSUser(username: "black", id: 8)
        let service = OGSService(
            previewState: .init(user: owner, isLoggedIn: true)
        )
        let game = Game(
            width: 5,
            height: 5,
            blackName: opponent.username,
            whiteName: owner.username,
            gameId: .OGS(54)
        )
        game.blackPlayer = opponent
        game.whitePlayer = owner
        game.ogs = service
        game.gamePhase = .play

        let plan = try ConditionalMovePlan(
            gameID: 54,
            ownerID: ownerID,
            rootMoveNumber: 0,
            paths: [[.placeStone(1, 1), .placeStone(2, 2)]]
        )
        XCTAssertTrue(
            game.setConditionalMovePlan(plan, expectedOwnerID: ownerID)
        )
        let validID = try XCTUnwrap(
            game.conditionalMoveBranches.first?.variationID
        )
        let fabricatedID = ConditionalVariationID(
            rootMoveNumber: 0,
            moves: [.placeStone(3, 3), .placeStone(4, 4)]
        )

        XCTAssertNotNil(
            game.conditionalMovePlanByRemovingVariations(
                [validID],
                ownerID: ownerID
            )
        )
        XCTAssertNil(
            game.conditionalMovePlanByRemovingVariations(
                [validID, fabricatedID],
                ownerID: ownerID
            )
        )
    }

    func testConditionalMovePlanRetainsBeforeHydrationAndOnlyProjectsAtLiveRoot() throws {
        let game = Game(
            width: 5,
            height: 5,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(43)
        )
        let plan = try ConditionalMovePlan(
            gameID: 43,
            ownerID: 7,
            rootMoveNumber: 1,
            paths: [[.placeStone(1, 1), .placeStone(2, 2)]]
        )

        XCTAssertTrue(game.setConditionalMovePlan(plan, expectedOwnerID: 7))
        XCTAssertEqual(game.conditionalMovePlan, plan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)

        game.gamePhase = .play
        XCTAssertEqual(game.conditionalMovePlan, plan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)

        try game.makeMove(move: .placeStone(0, 0))
        XCTAssertEqual(game.conditionalMovePlan, plan)
        XCTAssertEqual(game.conditionalMoveBranches.map(\.id), ["1:bbcc"])

        try game.makeMove(move: .placeStone(0, 1))
        XCTAssertEqual(game.conditionalMovePlan, plan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)

        game.undoLastMoves(count: 1)
        XCTAssertNil(game.conditionalMovePlan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)
    }

    func testPreHydrationConditionalMovePlanNeverProjectsAfterRengoHydration() throws {
        var rengoGameData = try loadGameFixture(id: 25_076_729)
        rengoGameData.moves = []
        rengoGameData.phase = .play
        rengoGameData.rengo = true
        let game = Game(
            width: rengoGameData.width,
            height: rengoGameData.height,
            blackName: rengoGameData.players.black.username,
            whiteName: rengoGameData.players.white.username,
            gameId: .OGS(rengoGameData.gameId)
        )
        let plan = try ConditionalMovePlan(
            gameID: rengoGameData.gameId,
            ownerID: rengoGameData.players.black.id,
            rootMoveNumber: 0,
            paths: [[.pass, .pass]]
        )

        XCTAssertTrue(game.setConditionalMovePlan(plan))
        XCTAssertNil(game.gameData)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)

        game.gameData = rengoGameData

        XCTAssertTrue(game.rengo)
        XCTAssertEqual(game.gamePhase, .play)
        XCTAssertEqual(game.conditionalMovePlan, plan)
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)
    }

    func testConditionalMovePlanSkipsIllegalPathAndPreservesValidSibling() throws {
        let game = Game(
            width: 3,
            height: 3,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(44)
        )
        game.gamePhase = .play
        try game.makeMove(move: .placeStone(0, 0))
        let plan = try ConditionalMovePlan(
            gameID: 44,
            ownerID: nil,
            rootMoveNumber: 1,
            paths: [
                [.placeStone(0, 0), .placeStone(1, 1)],
                [.pass, .placeStone(2, 2)],
            ]
        )

        XCTAssertTrue(game.setConditionalMovePlan(plan))
        XCTAssertEqual(game.conditionalMoveBranches.map(\.id), ["1:..cc"])
    }

    func testAllIllegalConditionalPlanPreservesKnownGoodProjection() throws {
        let game = Game(
            width: 3,
            height: 3,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(51)
        )
        game.gamePhase = .play
        try game.makeMove(move: .placeStone(0, 0))
        let knownGoodPlan = try ConditionalMovePlan(
            gameID: 51,
            ownerID: 7,
            rootMoveNumber: 1,
            paths: [[.pass, .placeStone(2, 2)]]
        )
        XCTAssertTrue(
            game.setConditionalMovePlan(knownGoodPlan, expectedOwnerID: 7)
        )
        let knownGoodBranch = try XCTUnwrap(game.conditionalMoveBranches.first)
        let knownGoodPath = moveTreePath(
            from: game.currentPosition,
            to: knownGoodBranch.position
        )

        let allIllegalPlan = try ConditionalMovePlan(
            gameID: 51,
            ownerID: 7,
            rootMoveNumber: 1,
            paths: [[.placeStone(0, 0), .placeStone(1, 1)]]
        )
        XCTAssertFalse(
            game.setConditionalMovePlan(allIllegalPlan, expectedOwnerID: 7)
        )

        XCTAssertEqual(game.conditionalMovePlan, knownGoodPlan)
        let retainedBranch = try XCTUnwrap(game.conditionalMoveBranches.first)
        XCTAssertEqual(game.conditionalMoveBranches.count, 1)
        XCTAssertEqual(retainedBranch.id, knownGoodBranch.id)
        XCTAssertTrue(retainedBranch.position === knownGoodBranch.position)
        XCTAssertTrue(game.moveTree.contains(knownGoodBranch.position))
        XCTAssertTrue(
            game.moveTree.isConditionalVariationPosition(
                knownGoodBranch.position
            )
        )
        let retainedPath = moveTreePath(
            from: game.currentPosition,
            to: retainedBranch.position
        )
        XCTAssertEqual(knownGoodPath.count, retainedPath.count)
        for (knownGoodPosition, retainedPosition) in
            zip(knownGoodPath, retainedPath) {
            XCTAssertTrue(knownGoodPosition === retainedPosition)
        }
    }

    func testConditionalMoveValidationRejectsWrongIdentityAndMalformedDomainBranch() throws {
        let game = Game(
            width: 5,
            height: 5,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(45)
        )
        game.gamePhase = .play
        let valid = try ConditionalMovePlan(
            gameID: 45,
            ownerID: 7,
            rootMoveNumber: 0,
            paths: [[.placeStone(0, 0), .placeStone(1, 1)]]
        )
        XCTAssertTrue(game.setConditionalMovePlan(valid, expectedOwnerID: 7))

        XCTAssertFalse(
            game.setConditionalMovePlan(
                ConditionalMovePlan(
                    gameID: 999,
                    ownerID: 7,
                    rootMoveNumber: 0,
                    root: valid.root
                ),
                expectedOwnerID: 7
            )
        )
        XCTAssertFalse(
            game.setConditionalMovePlan(
                ConditionalMovePlan(
                    gameID: 45,
                    ownerID: 8,
                    rootMoveNumber: 0,
                    root: valid.root
                ),
                expectedOwnerID: 7
            )
        )
        XCTAssertFalse(
            game.setConditionalMovePlan(
                ConditionalMovePlan(
                    gameID: 45,
                    ownerID: 7,
                    rootMoveNumber: 0,
                    root: ConditionalMoveNode(response: .pass)
                ),
                expectedOwnerID: 7
            )
        )
        let malformed = ConditionalMovePlan(
            gameID: 45,
            ownerID: 7,
            rootMoveNumber: 0,
            root: ConditionalMoveNode(
                response: nil,
                children: [
                    .placeStone(0, 0): ConditionalMoveNode(
                        response: nil,
                        children: [
                            .placeStone(1, 1): ConditionalMoveNode(response: .pass)
                        ]
                    )
                ]
            )
        )
        XCTAssertFalse(game.setConditionalMovePlan(malformed, expectedOwnerID: 7))
        XCTAssertEqual(game.conditionalMovePlan, valid)
        XCTAssertEqual(game.conditionalMoveBranches.map(\.id), ["0:aabb"])

        let outOfBounds = ConditionalMovePlan(
            gameID: 45,
            ownerID: 7,
            rootMoveNumber: 0,
            root: ConditionalMoveNode(
                response: nil,
                children: [
                    .placeStone(-1, 0): ConditionalMoveNode(response: .pass)
                ]
            )
        )
        XCTAssertFalse(game.setConditionalMovePlan(outOfBounds, expectedOwnerID: 7))
        XCTAssertEqual(game.conditionalMovePlan, valid)
        XCTAssertEqual(game.conditionalMoveBranches.map(\.id), ["0:aabb"])
    }

    func testConditionalVariationsMaterializeCanonicalSharedAndPassNodes() throws {
        let game = Game(
            width: 5,
            height: 5,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(46)
        )
        game.gamePhase = .play
        let plan = try ConditionalMovePlan(
            gameID: 46,
            ownerID: 7,
            rootMoveNumber: 0,
            paths: [
                [.pass, .pass],
                [
                    .placeStone(1, 1),
                    .placeStone(2, 2),
                    .placeStone(3, 3),
                    .placeStone(4, 3),
                ],
                [
                    .placeStone(1, 1),
                    .placeStone(2, 2),
                    .placeStone(3, 2),
                    .placeStone(4, 2),
                ],
            ]
        )

        XCTAssertTrue(game.setConditionalMovePlan(plan, expectedOwnerID: 7))
        XCTAssertEqual(game.conditionalMoveBranches.count, 3)
        XCTAssertFalse(game.moveTree.isConditionalMovePosition(game.currentPosition))

        for branch in game.conditionalMoveBranches {
            XCTAssertTrue(game.moveTree.contains(branch.position))
            XCTAssertTrue(
                game.moveTree.isConditionalVariationPosition(branch.position)
            )
            XCTAssertTrue(branch.variation.position === branch.position)
            XCTAssertEqual(branch.variation.moves, branch.moves)
            XCTAssertEqual(
                game.moveTree.variation(to: branch.position)?.moves,
                branch.moves
            )
            let path = moveTreePath(
                from: branch.variation.basePosition,
                to: branch.position
            )
            for position in path {
                XCTAssertTrue(game.moveTree.isConditionalMovePosition(position))
                XCTAssertTrue(
                    game.moveTree.conditionalVariationIDs(for: position)
                        .contains(branch.variationID)
                )
            }
            for position in path.dropLast() {
                XCTAssertFalse(
                    game.moveTree.isConditionalVariationPosition(position)
                )
            }
        }

        let passBranch = try XCTUnwrap(
            game.conditionalMoveBranches.first { $0.moves == [.pass, .pass] }
        )
        XCTAssertEqual(passBranch.id, "0:....")
        XCTAssertEqual(passBranch.position.lastMove, .pass)
        XCTAssertTrue(
            passBranch.position.hasTheSamePosition(with: game.initialPosition)
        )

        let sharedBranches = game.conditionalMoveBranches.filter {
            $0.moves.first == .placeStone(1, 1)
        }
        XCTAssertEqual(sharedBranches.count, 2)
        let firstSharedPrefix = moveTreePath(
            from: game.initialPosition,
            to: sharedBranches[0].position
        )
        let secondSharedPrefix = moveTreePath(
            from: game.initialPosition,
            to: sharedBranches[1].position
        )
        XCTAssertTrue(firstSharedPrefix[0] === secondSharedPrefix[0])
        XCTAssertTrue(firstSharedPrefix[1] === secondSharedPrefix[1])
        XCTAssertEqual(
            game.moveTree.conditionalVariationIDs(for: firstSharedPrefix[0]),
            Set(sharedBranches.map(\.variationID))
        )
    }

    func testConditionalVariationRefreshIsIdempotentAndRetainsOldSuffixAsAnalysis() throws {
        let game = Game(
            width: 5,
            height: 5,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(47)
        )
        game.gamePhase = .play
        let manualSibling = try game.makeMove(
            move: .placeStone(0, 4),
            fromAnalyticsPosition: game.initialPosition
        )
        let initialPlan = try ConditionalMovePlan(
            gameID: 47,
            ownerID: nil,
            rootMoveNumber: 0,
            paths: [[
                .placeStone(1, 1),
                .placeStone(2, 2),
                .placeStone(3, 3),
                .placeStone(4, 4),
            ]]
        )

        XCTAssertTrue(game.setConditionalMovePlan(initialPlan))
        let originalBranch = try XCTUnwrap(game.conditionalMoveBranches.first)
        let originalPath = moveTreePath(
            from: game.initialPosition,
            to: originalBranch.position
        )
        XCTAssertTrue(game.setConditionalMovePlan(initialPlan))
        let refreshedBranch = try XCTUnwrap(game.conditionalMoveBranches.first)
        let refreshedPath = moveTreePath(
            from: game.initialPosition,
            to: refreshedBranch.position
        )
        XCTAssertEqual(originalPath.count, refreshedPath.count)
        for (original, refreshed) in zip(originalPath, refreshedPath) {
            XCTAssertTrue(original === refreshed)
        }

        let replacementPlan = try ConditionalMovePlan(
            gameID: 47,
            ownerID: nil,
            rootMoveNumber: 0,
            paths: [[
                .placeStone(1, 1),
                .placeStone(2, 2),
                .placeStone(3, 2),
                .placeStone(4, 2),
            ]]
        )
        XCTAssertTrue(game.setConditionalMovePlan(replacementPlan))
        let replacementBranch = try XCTUnwrap(game.conditionalMoveBranches.first)
        let replacementPath = moveTreePath(
            from: game.initialPosition,
            to: replacementBranch.position
        )

        XCTAssertTrue(originalPath[0] === replacementPath[0])
        XCTAssertTrue(originalPath[1] === replacementPath[1])
        XCTAssertTrue(game.moveTree.contains(originalPath[2]))
        XCTAssertTrue(game.moveTree.contains(originalPath[3]))
        XCTAssertFalse(
            game.moveTree.isConditionalMovePosition(originalPath[2])
        )
        XCTAssertFalse(
            game.moveTree.isConditionalMovePosition(originalPath[3])
        )
        XCTAssertTrue(
            game.moveTree.canRemoveBranch(startingAt: originalPath[2])
        )
        XCTAssertTrue(game.moveTree.contains(manualSibling))
        XCTAssertFalse(game.moveTree.isConditionalMovePosition(manualSibling))
    }

    func testRemovingSharedConditionalVariationRetainsItsBranchForAnalysis() throws {
        let game = Game(
            width: 5,
            height: 5,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(53)
        )
        game.gamePhase = .play
        let ownerID = 7
        let initialPlan = try ConditionalMovePlan(
            gameID: 53,
            ownerID: ownerID,
            rootMoveNumber: 0,
            paths: [
                [
                    .placeStone(1, 1),
                    .placeStone(2, 2),
                    .placeStone(3, 3),
                    .placeStone(4, 4),
                ],
                [
                    .placeStone(1, 1),
                    .placeStone(2, 2),
                    .placeStone(3, 2),
                    .placeStone(4, 2),
                ],
            ]
        )
        XCTAssertTrue(
            game.setConditionalMovePlan(
                initialPlan,
                expectedOwnerID: ownerID
            )
        )

        let removedBranch = try XCTUnwrap(
            game.conditionalMoveBranches.first {
                $0.moves[2] == .placeStone(3, 3)
            }
        )
        let retainedBranch = try XCTUnwrap(
            game.conditionalMoveBranches.first {
                $0.moves[2] == .placeStone(3, 2)
            }
        )
        let removedPath = moveTreePath(
            from: game.initialPosition,
            to: removedBranch.position
        )
        let retainedPath = moveTreePath(
            from: game.initialPosition,
            to: retainedBranch.position
        )
        XCTAssertTrue(removedPath[0] === retainedPath[0])
        XCTAssertTrue(removedPath[1] === retainedPath[1])

        let reducedPlan = try XCTUnwrap(
            initialPlan.removingVariations(
                [removedBranch.variationID],
                ownerID: ownerID
            )
        )
        XCTAssertTrue(
            game.setConditionalMovePlan(
                reducedPlan,
                expectedOwnerID: ownerID
            )
        )

        XCTAssertEqual(
            game.conditionalMoveBranches.map(\.variationID),
            [retainedBranch.variationID]
        )
        for position in removedPath.dropFirst(2) {
            XCTAssertTrue(game.moveTree.contains(position))
            XCTAssertFalse(game.moveTree.isConditionalMovePosition(position))
        }
        XCTAssertTrue(
            game.moveTree.isConditionalMovePosition(removedPath[0])
        )
        XCTAssertTrue(
            game.moveTree.isConditionalMovePosition(removedPath[1])
        )

        XCTAssertTrue(
            game.moveTree.canRemoveBranch(startingAt: removedPath[2])
        )
        XCTAssertTrue(
            game.moveTree.removeBranch(startingAt: removedPath[2])
                === removedPath[1]
        )
        XCTAssertFalse(game.moveTree.contains(removedPath[2]))
        XCTAssertFalse(game.moveTree.contains(removedPath[3]))
        XCTAssertTrue(game.moveTree.contains(retainedBranch.position))
    }

    func testClearingConditionalVariationsPreservesProjectedAnalysisBranches() throws {
        let game = Game(
            width: 5,
            height: 5,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(48)
        )
        game.gamePhase = .play
        let manualFirst = try game.makeMove(
            move: .placeStone(1, 1),
            fromAnalyticsPosition: game.initialPosition
        )
        let manualSecond = try game.makeMove(
            move: .placeStone(2, 2),
            fromAnalyticsPosition: manualFirst
        )
        let plan = try ConditionalMovePlan(
            gameID: 48,
            ownerID: nil,
            rootMoveNumber: 0,
            paths: [
                [.placeStone(1, 1), .placeStone(2, 2)],
                [.placeStone(0, 0), .placeStone(4, 4)],
            ]
        )

        XCTAssertTrue(game.setConditionalMovePlan(plan))
        let overlappingBranch = try XCTUnwrap(
            game.conditionalMoveBranches.first {
                $0.moves == [.placeStone(1, 1), .placeStone(2, 2)]
            }
        )
        let projectedBranch = try XCTUnwrap(
            game.conditionalMoveBranches.first {
                $0.moves == [.placeStone(0, 0), .placeStone(4, 4)]
            }
        )
        let projectedPath = moveTreePath(
            from: game.initialPosition,
            to: projectedBranch.position
        )
        XCTAssertTrue(overlappingBranch.position === manualSecond)
        XCTAssertFalse(game.moveTree.canRemoveBranch(startingAt: manualFirst))
        XCTAssertNil(game.moveTree.removeBranch(startingAt: manualFirst))

        let manualExtension = try game.makeMove(
            move: .placeStone(3, 3),
            fromAnalyticsPosition: overlappingBranch.position
        )
        game.clearConditionalMoves()

        XCTAssertTrue(game.moveTree.contains(manualFirst))
        XCTAssertTrue(game.moveTree.contains(manualSecond))
        XCTAssertTrue(game.moveTree.contains(manualExtension))
        XCTAssertFalse(game.moveTree.isConditionalMovePosition(manualFirst))
        XCTAssertFalse(game.moveTree.isConditionalMovePosition(manualSecond))
        XCTAssertTrue(game.moveTree.canRemoveBranch(startingAt: manualFirst))
        for position in projectedPath {
            XCTAssertTrue(game.moveTree.contains(position))
            XCTAssertFalse(game.moveTree.isConditionalMovePosition(position))
        }
        XCTAssertTrue(
            game.moveTree.canRemoveBranch(startingAt: projectedPath[0])
        )
    }

    func testAuthoritativeMovePromotesConditionalNodeAndRetainsItsFutureAsAnalysis() throws {
        let game = Game(
            width: 5,
            height: 5,
            blackName: "black",
            whiteName: "white",
            gameId: .OGS(49)
        )
        game.gamePhase = .play
        let firstMove = Move.placeStone(1, 1)
        let plan = try ConditionalMovePlan(
            gameID: 49,
            ownerID: nil,
            rootMoveNumber: 0,
            paths: [[
                firstMove,
                .placeStone(2, 2),
                .placeStone(3, 3),
                .placeStone(4, 4),
            ]]
        )
        XCTAssertTrue(game.setConditionalMovePlan(plan))
        let branch = try XCTUnwrap(game.conditionalMoveBranches.first)
        let projectedPath = moveTreePath(
            from: game.initialPosition,
            to: branch.position
        )

        let authoritativePosition = try game.makeMove(move: firstMove)

        XCTAssertTrue(authoritativePosition === projectedPath[0])
        XCTAssertTrue(game.currentPosition === projectedPath[0])
        XCTAssertTrue(game.positionByLastMoveNumber[1] === projectedPath[0])
        XCTAssertEqual(
            game.moveTree.indexByBoardPosition[
                ObjectIdentifier(projectedPath[0])
            ],
            0
        )
        XCTAssertFalse(
            game.moveTree.isConditionalMovePosition(projectedPath[0])
        )
        for position in projectedPath.dropFirst() {
            XCTAssertTrue(game.moveTree.contains(position))
            XCTAssertFalse(game.moveTree.isConditionalMovePosition(position))
        }
        XCTAssertTrue(
            game.moveTree.canRemoveBranch(startingAt: projectedPath[1])
        )
        XCTAssertTrue(game.conditionalMoveBranches.isEmpty)
        XCTAssertNotNil(game.conditionalMovePlan)
    }

    func testMoveTreeDistinguishesPassFromSameBoardSelfCapture() throws {
        let initialPosition = BoardPosition(width: 1, height: 1)
        let moveTree = MoveTree(position: initialPosition)
        let passPosition = moveTree.register(
            newPosition: try initialPosition.makeMove(move: .pass),
            fromPosition: initialPosition,
            mainBranch: false
        )
        let selfCapturePosition = moveTree.register(
            newPosition: try initialPosition.makeMove(
                move: .placeStone(0, 0),
                allowsSelfCapture: true
            ),
            fromPosition: initialPosition,
            mainBranch: false
        )

        XCTAssertFalse(passPosition === selfCapturePosition)
        XCTAssertEqual(passPosition.lastMove, .pass)
        XCTAssertEqual(selfCapturePosition.lastMove, .placeStone(0, 0))
        XCTAssertTrue(passPosition.hasTheSamePosition(with: selfCapturePosition))
        XCTAssertEqual(
            moveTree.positionsByLastMoveNumber[1]?.compactMap { $0 }.count,
            2
        )
    }

    private func moveTreePath(
        from basePosition: BoardPosition,
        to terminalPosition: BoardPosition
    ) -> [BoardPosition] {
        var reversedPath = [BoardPosition]()
        var position: BoardPosition? = terminalPosition
        while let currentPosition = position,
              currentPosition !== basePosition {
            reversedPath.append(currentPosition)
            position = currentPosition.previousPosition
        }
        return Array(reversedPath.reversed())
    }

    private func loadGameFixture(id: Int) throws -> OGSGame {
        let bundle = Bundle(for: GameReplayTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "game-\(id)", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(OGSGame.self, from: data)
    }

    private func decodeAnalysisChatLine(
        name: String,
        from: Int,
        moves: String
    ) throws -> OGSChatLine {
        let payload: [String: Any] = [
            "channel": "main",
            "line": [
                "body": [
                    "type": "analysis",
                    "from": from,
                    "moves": moves,
                    "name": name,
                ],
                "chat_id": "analysis-\(name)",
                "date": 1_700_000_000.0,
                "move_number": 0,
                "player_id": 1,
                "professional": false,
                "ranking": 25.0,
                "ui_class": "",
                "username": "black",
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(OGSChatLine.self, from: data)
    }
}
