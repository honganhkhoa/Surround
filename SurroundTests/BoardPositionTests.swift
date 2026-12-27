//
//  BoardPositionTests.swift
//  SurroundTests
//
//  Created by Anh Khoa Hong on 25/05/2021.
//

import Combine
import XCTest

class BoardPositionTests: XCTestCase {
    func testPrintedCoordinatesRoundTripEveryIntersectionAndSkipI() throws {
        for (width, height) in [(9, 9), (13, 19), (19, 13), (19, 19), (25, 25)] {
            for row in 0..<height {
                for column in 0..<width {
                    let point = BoardPoint(row: row, column: column)
                    let name = try XCTUnwrap(point.coordinate(width: width, height: height))
                    XCTAssertFalse(name.contains("I"))
                    XCTAssertEqual(BoardPoint(coordinate: name.lowercased(), width: width, height: height), point)
                }
            }
        }
        XCTAssertEqual(BoardPoint(coordinate: "A1", width: 19, height: 13)?.move, .placeStone(12, 0))
        XCTAssertEqual(BoardPoint(coordinate: " t13\n", width: 19, height: 13)?.move, .placeStone(0, 18))
        XCTAssertEqual(BoardPoint(coordinate: "j9", width: 9, height: 9)?.move, .placeStone(0, 8))
        for text in ["", " ", "I3", "i1", "J0", "A-1", "A+2", "1A", "K1", "A10", "A 1", "ß1",
                     "A09", "A١", "A１", "A1x", "A1B2", "pass", "..", "9.1", "A0000000000000000001"] {
            XCTAssertNil(BoardPoint(coordinate: text, width: 9, height: 9), text)
        }
    }


    func testPointerAndReleaseShareTheGridAcrossWindowSizes() {
        for (width, height) in [(9, 9), (13, 19), (19, 13), (19, 19), (25, 25)] {
            for scale: CGFloat in [1, 2, 3] {
                for side: CGFloat in [400, 401, 510, 763, 1220] {
                    let cell = floor(side / CGFloat(max(width, height)) * scale) / scale
                    let grid = BoardHitGrid(width: width, height: height, cell: cell)
                    for row in 0..<height {
                        for column in 0..<width {
                            let point = BoardPoint(row: row, column: column)
                            let center = grid.center(of: point)
                            XCTAssertEqual(grid.point(at: center), point)
                            for offset in [-cell * 0.499, cell * 0.499] {
                                let edge = CGPoint(x: center.x + offset, y: center.y - offset)
                                XCTAssertEqual(grid.point(at: edge), point)
                            }
                        }
                    }
                    XCTAssertNil(grid.point(at: CGPoint(x: -0.01, y: cell)))
                    XCTAssertNil(grid.point(at: CGPoint(x: cell, y: -0.01)))
                    XCTAssertNil(grid.point(at: CGPoint(x: cell * CGFloat(width), y: 0)))
                    XCTAssertNil(grid.point(at: CGPoint(x: 0, y: cell * CGFloat(height))))
                }
            }
        }
        XCTAssertNil(BoardHitGrid(width: 9, height: 9, cell: 0).point(at: .zero))
        XCTAssertNil(BoardHitGrid(width: 9, height: 9, cell: 8).point(at: CGPoint(x: CGFloat.nan, y: 1)))
    }

    func testBoardPressMustFinishOnItsOriginalGridAndPosition() {
        let board = BoardPosition(width: 19, height: 19)
        let other = BoardPosition(width: 19, height: 19)
        func target(_ position: BoardPosition, cell: CGFloat = 28, x: CGFloat = 0,
                    rule: BoardPosition.PlacementRule = .standard) -> BoardPress.Target {
            BoardPress.Target(position: ObjectIdentifier(position), frame: CGRect(x: x, y: 0, width: 532, height: 532),
                              grid: BoardHitGrid(width: 19, height: 19, cell: cell), action: .play(rule))
        }

        let start = target(board)
        var press = BoardPress.idle
        XCTAssertFalse(press.end(on: start))
        XCTAssertTrue(press.update(on: start))
        XCTAssertTrue(press.end(on: start), "A quick click only needs one drag update.")
        let changes: [BoardPress.Target?] = [
            target(other), target(board, cell: 28.5), target(board, x: 280),
            target(board, rule: .selfCaptureAllowed), target(board, rule: .freeHandicap), nil
        ]
        for replacement in changes {
            XCTAssertTrue(press.update(on: start))
            XCTAssertFalse(press.end(on: replacement))
            XCTAssertTrue(press.update(on: start))
            XCTAssertFalse(press.update(on: replacement))
            XCTAssertFalse(press.update(on: start), "Resizing back must not revive a cancelled gesture.")
            XCTAssertFalse(press.end(on: start))
        }
        XCTAssertTrue(press.update(on: start))
        XCTAssertTrue(press.update(on: start))
        XCTAssertTrue(press.end(on: start))
    }

    func testScoringUsesTheReleasePointAndDropsAChangedProposal() {
        let board = Self.position(fromVisualStrings: ["bbw", "--w"])
        let grid = BoardHitGrid(width: 3, height: 2, cell: 28)
        func scoring(_ option: StoneRemovalOption = .toggleGroup) -> BoardPress.Target {
            BoardPress.Target(position: ObjectIdentifier(board),
                              frame: CGRect(x: 12, y: 18, width: 84, height: 56), grid: grid,
                              action: .score(option, removed: board.removedStones ?? []))
        }
        let group = scoring(), single = scoring(.toggleSinglePoint)
        let black = grid.point(at: CGPoint(x: 14, y: 14))
        let white = grid.point(at: CGPoint(x: 70, y: 42))
        XCTAssertEqual(group.scoringPoints(at: black, on: board), [[0, 0], [0, 1]])
        XCTAssertEqual(group.scoringPoints(at: white, on: board), [[0, 2], [1, 2]])
        XCTAssertEqual(single.scoringPoints(at: white, on: board), [[1, 2]])
        XCTAssertEqual(group.scoringPoints(at: BoardPoint(row: 1, column: 0), on: board), [[1, 0], [1, 1]])
        XCTAssertNil(group.scoringPoints(at: grid.point(at: CGPoint(x: 84, y: 42)), on: board))
        XCTAssertNil(group.scoringPoints(at: black, on: BoardPosition(width: 3, height: 2)))

        var press = BoardPress.idle
        XCTAssertTrue(press.update(on: group))
        XCTAssertFalse(press.end(on: single), "A different removal tool requires a new gesture.")
        XCTAssertTrue(press.update(on: group))
        board.removedStones = [[0, 0]]
        XCTAssertNil(group.scoringPoints(at: black, on: board), "The same object now holds a different proposal.")
        XCTAssertFalse(press.end(on: scoring()))
        XCTAssertEqual(scoring().scoringPoints(at: black, on: board), [[0, 0]])
        XCTAssertTrue(press.update(on: scoring()))
        XCTAssertFalse(press.update(on: nil))
        XCTAssertFalse(press.end(on: scoring()), "Returning to the window cannot send the interrupted edit.")
        XCTAssertEqual(board.removedStones, [[0, 0]])
    }

    func testPreviewChecksLegalityWithoutAlteringThePosition() throws {
        let original = ["--wb-", "-w-wb", "--wb-"]
        let board = Self.position(fromVisualStrings: original)
        let point = BoardPoint(row: 1, column: 2)
        let preview = try XCTUnwrap(point.placement(on: board, rule: .standard))
        XCTAssertTrue(preview.previousPosition === board)
        XCTAssertEqual(preview.lastMove, point.move)
        Self.assertPositionEqual(position: board, visualStrings: original)
        XCTAssertEqual(board.nextToMove, .black)
        XCTAssertEqual(board.lastMoveNumber, 0)
        XCTAssertNil(BoardPoint(row: -1, column: 1).placement(on: board, rule: .selfCaptureAllowed))
        XCTAssertNil(BoardPoint(row: 0, column: 5).placement(on: board, rule: .selfCaptureAllowed))
        XCTAssertNil(BoardPoint(row: 1, column: 1).placement(on: board, rule: .standard))
        XCTAssertNil(BoardPoint(row: 1, column: 3).placement(on: preview, rule: .standard),
                     "The ko recapture is illegal even though that intersection is empty")
        let selfCapture = Self.position(fromVisualStrings: ["----w", "---wb", "--wb-"])
        let corner = BoardPoint(row: 2, column: 4)
        XCTAssertNil(corner.placement(on: selfCapture, rule: .standard))
        XCTAssertNotNil(corner.placement(on: selfCapture, rule: .selfCaptureAllowed))
        Self.assertPositionEqual(position: selfCapture, visualStrings: ["----w", "---wb", "--wb-"])
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testCapture() throws {
        let position = BoardPositionTests.position(fromVisualStrings: [
            "-bbbw",
            "bww--",
            "-bb--",
        ])
        BoardPositionTests.assertPositionEqual(position: try! position.makeMove(move: .placeStone(1, 4)), visualStrings: [
            "-bbb-",
            "bww-b",
            "-bb--"
        ])
        BoardPositionTests.assertPositionEqual(position: try! position.makeMove(move: .placeStone(1, 3)), visualStrings: [
            "-bbbw",
            "b--b-",
            "-bb--"
        ])
    }
    
    func testSimpleInvalidMoves() throws {
        let position = BoardPositionTests.position(fromVisualStrings: [
            "-w--",
            "w-w-",
            "-w--"
        ])
        XCTAssertThrowsError(try position.makeMove(move: .placeStone(0, 0)))
        XCTAssertThrowsError(try position.makeMove(move: .placeStone(0, 1)))
        XCTAssertThrowsError(try position.makeMove(move: .placeStone(1, 1)))
        XCTAssertNoThrow(try position.makeMove(move: .placeStone(0, 2)))
    }
    
    func testSelfCapture() throws {
        let position = BoardPositionTests.position(fromVisualStrings: [
            "----w",
            "---wb",
            "--wb-"
        ])
        XCTAssertThrowsError(try position.makeMove(move: .placeStone(2, 4)))
        BoardPositionTests.assertPositionEqual(position: try! position.makeMove(move: .placeStone(2, 4), allowsSelfCapture: true), visualStrings: [
            "----w",
            "---w-",
            "--w--"
        ])
    }
    
    func testKo() throws {
        var position = BoardPositionTests.position(fromVisualStrings: [
            "--wb-",
            "-w-wb",
            "--wb-"
        ])
        position = try! position.makeMove(move: .placeStone(1, 2))
        BoardPositionTests.assertPositionEqual(position: position, visualStrings: [
            "--wb-",
            "-wb-b",
            "--wb-"
        ])
        XCTAssertThrowsError(try position.makeMove(move: .placeStone(1, 3)))
        position = try! position.makeMove(move: .placeStone(0, 0))
        position = try! position.makeMove(move: .pass)
        position = try! position.makeMove(move: .placeStone(1, 3))
        BoardPositionTests.assertPositionEqual(position: position, visualStrings: [
            "w-wb-",
            "-w-wb",
            "--wb-"
        ])
        XCTAssertThrowsError(try position.makeMove(move: .placeStone(1, 2)))
    }

    func testCoordinateStringRoundTrips() throws {
        let points: Set<[Int]> = [[0, 0], [2, 4], [18, 3]]
        let encoded = BoardPosition.positionString(fromPoints: points)
        XCTAssertEqual(encoded, "aaecds")
        XCTAssertEqual(BoardPosition.points(fromPositionString: encoded), points)
        XCTAssertEqual(BoardPosition.points(fromPositionString: ""), [])

        XCTAssertEqual(Move.placeStone(2, 4).toOGSString(), "ec")
        XCTAssertEqual(Move.pass.toOGSString(), "..")
        XCTAssertEqual(
            try Move.fromMoveString(
                moveString: "aaecds",
                boardWidth: 19,
                boardHeight: 19
            ),
            [.placeStone(0, 0), .placeStone(2, 4), .placeStone(18, 3)]
        )
        XCTAssertEqual(
            try Move.fromMoveString(
                moveString: "..AaBC",
                boardWidth: 3,
                boardHeight: 3
            ),
            [.pass, .placeStone(0, 0), .placeStone(2, 1)]
        )
        XCTAssertEqual(
            try Move.moveString(
                from: [.pass, .placeStone(0, 0), .placeStone(2, 1)],
                boardWidth: 3,
                boardHeight: 3
            ),
            "..aabc"
        )
    }

    func testMoveStringRejectsMalformedEditedAndOutOfBoardPaths() throws {
        XCTAssertThrowsError(
            try Move.fromMoveString(
                moveString: "a",
                boardWidth: 19,
                boardHeight: 19
            )
        ) { error in
            XCTAssertEqual(error as? MoveStringError, .oddLength)
        }
        XCTAssertThrowsError(
            try Move.fromMoveString(
                moveString: "!1aa",
                boardWidth: 19,
                boardHeight: 19
            )
        ) { error in
            XCTAssertEqual(error as? MoveStringError, .editedMoveUnsupported)
        }
        XCTAssertThrowsError(
            try Move.fromMoveString(
                moveString: ".a",
                boardWidth: 19,
                boardHeight: 19
            )
        ) { error in
            XCTAssertEqual(error as? MoveStringError, .invalidCoordinate)
        }
        XCTAssertThrowsError(
            try Move.fromMoveString(
                moveString: "af",
                boardWidth: 5,
                boardHeight: 5
            )
        ) { error in
            XCTAssertEqual(error as? MoveStringError, .outOfBounds)
        }
        XCTAssertThrowsError(
            try Move.fromMoveString(
                moveString: "💥",
                boardWidth: 19,
                boardHeight: 19
            )
        ) { error in
            XCTAssertEqual(error as? MoveStringError, .invalidCoordinate)
        }
        XCTAssertThrowsError(
            try Move.moveString(
                from: [.placeStone(5, 0)],
                boardWidth: 5,
                boardHeight: 5
            )
        ) { error in
            XCTAssertEqual(error as? MoveStringError, .outOfBounds)
        }
        XCTAssertThrowsError(
            try Move.moveString(
                from: [.placeStone(-1, 0)],
                boardWidth: 5,
                boardHeight: 5
            )
        ) { error in
            XCTAssertEqual(error as? MoveStringError, .outOfBounds)
        }
        XCTAssertThrowsError(
            try Move.moveString(
                from: [.placeStone(0, 26)],
                boardWidth: 27,
                boardHeight: 27
            )
        ) { error in
            XCTAssertEqual(error as? MoveStringError, .outOfBounds)
        }
    }

    func testVariationMarkupsAreValueScopedWhenZeroMovePositionsAlias() throws {
        let basePosition = BoardPosition(width: 5, height: 5)
        var markedVariation = try Variation(
            basePosition: basePosition,
            moves: []
        )
        let plainVariation = try Variation(
            basePosition: basePosition,
            moves: []
        )

        XCTAssertTrue(markedVariation.position === basePosition)
        XCTAssertTrue(plainVariation.position === basePosition)
        markedVariation.markups[BoardPoint(row: 0, column: 0)] = BoardMarkup(
            label: "A"
        )
        XCTAssertEqual(markedVariation.markups.count, 1)
        XCTAssertTrue(plainVariation.markups.isEmpty)
    }

    func testZeroMoveVariationUsesPositionIndicators() throws {
        let basePosition = BoardPosition(width: 5, height: 5)
        let zeroMoveVariation = try Variation(
            basePosition: basePosition,
            moves: []
        )
        let placedMoveVariation = try Variation(
            basePosition: basePosition,
            moves: [.placeStone(0, 0)]
        )
        let passVariation = try Variation(
            basePosition: basePosition,
            moves: [.pass]
        )

        XCTAssertEqual(
            BoardStoneIndicatorMode(variation: nil),
            .positionIndicators
        )
        XCTAssertEqual(
            BoardStoneIndicatorMode(variation: zeroMoveVariation),
            .positionIndicators
        )
        XCTAssertEqual(
            BoardStoneIndicatorMode(variation: placedMoveVariation),
            .variationNumberings
        )
        XCTAssertTrue(passVariation.nonDuplicatingMoveCoordinatesByLabel.isEmpty)
        XCTAssertEqual(
            BoardStoneIndicatorMode(variation: passVariation),
            .variationNumberings
        )
    }

    func testExplicitMarkupReplacesAutomaticIndicatorsOnlyAtItsPoint() {
        let markedPoint = BoardPoint(row: 1, column: 1)
        let otherPoint = BoardPoint(row: 1, column: 2)
        let annotations = [BoardMarkup(label: "A"), BoardMarkup(label: "100")]
            + BoardMarkShape.allCases.map { BoardMarkup(shapes: [$0]) }

        for markup in annotations {
            let policy = BoardPointIndicatorPolicy(markups: [markedPoint: markup])
            XCTAssertFalse(policy.showsLastMove(at: markedPoint, pending: false))
            XCTAssertFalse(policy.showsVariationNumber(at: markedPoint))
            XCTAssertTrue(policy.showsLastMove(at: otherPoint, pending: false))
            XCTAssertTrue(policy.showsVariationNumber(at: otherPoint))
        }
    }

    /// The last-move ring yields only to a square drawn on its own point:
    /// territory scoring leaves a finished game's last stone unmarked, area
    /// scoring and estimates cover it, and dame never draws a square.
    func testOwnershipMarksFollowTheSquaresScoringDraws() {
        let position = BoardPosition(width: 5, height: 5)
        position.putStone(row: 1, column: 1, color: .black)
        position.putStone(row: 3, column: 3, color: .white)
        func score(_ points: Set<[Int]>) -> PlayerScore {
            PlayerScore(handicap: 0, komi: 0, scoringPositions: points, stones: 0, territory: 0, prisoners: 0, total: 0)
        }
        position.removedStones = [[2, 2]]
        position.gameScores = GameScores(black: score([[0, 0], [2, 2]]), white: score([[4, 4]]))
        XCTAssertFalse(position.hasOwnershipMark(atRow: 1, column: 1), "Territory scoring leaves stones unmarked")
        XCTAssertFalse(position.hasOwnershipMark(atRow: 3, column: 3))
        XCTAssertTrue(position.hasOwnershipMark(atRow: 0, column: 0))
        XCTAssertTrue(position.hasOwnershipMark(atRow: 4, column: 4))
        XCTAssertFalse(position.hasOwnershipMark(atRow: 2, column: 2), "Dame is drawn as an outline, not a square")
        XCTAssertFalse(position.hasOwnershipMark(atRow: -1, column: 0))
        XCTAssertFalse(position.hasOwnershipMark(atRow: 0, column: 5))

        position.gameScores = GameScores(black: score([[1, 1]]), white: score([]))
        XCTAssertTrue(position.hasOwnershipMark(atRow: 1, column: 1), "Area scoring covers the stone")

        position.gameScores = nil
        var estimate = Array(repeating: Array(repeating: PointState.empty, count: 5), count: 5)
        estimate[3][3] = .hasStone(.white)
        position.estimatedScores = estimate
        XCTAssertTrue(position.hasOwnershipMark(atRow: 3, column: 3))
        XCTAssertFalse(position.hasOwnershipMark(atRow: 1, column: 1), "An unestimated stone keeps its ring")
    }

    /// One rule decides whether a markup draws anything, for the overlay and
    /// for automatic indicators alike.
    /// The stones and the annotation overlay share one plan, so each status
    /// point shows exactly one indicator: the ring, a pending cross, an undo
    /// glyph or the annotation.
    func testIndicatorPlanGivesEachStatusPointOneIndicator() throws {
        let base = BoardPosition(width: 5, height: 5)
        let played = try base.makeMove(move: .placeStone(2, 2))
        let lastPoint = BoardPoint(row: 2, column: 2)
        let other = BoardPoint(row: 0, column: 0)
        let marks: BoardMarkups = [lastPoint: BoardMarkup(label: "A"), other: BoardMarkup(shapes: [.circle])]

        // The ring alone, and an annotation in its place.
        var plan = BoardIndicatorPlan(position: played, variation: nil, markups: [:])
        XCTAssertEqual(plan.lastMove, BoardIndicatorPlan.LastMove(point: lastPoint, pending: false))
        plan = BoardIndicatorPlan(position: played, variation: nil, markups: marks)
        XCTAssertNil(plan.lastMove)
        XCTAssertEqual(plan.visibleMarkups, marks)

        // A pending cross takes the point; its annotation waits.
        plan = BoardIndicatorPlan(position: played, variation: nil, markups: marks, isLastMovePending: true)
        XCTAssertEqual(plan.lastMove, BoardIndicatorPlan.LastMove(point: lastPoint, pending: true))
        XCTAssertEqual(plan.visibleMarkups, [other: BoardMarkup(shapes: [.circle])])

        // An undo glyph replaces both the ring and the annotation.
        plan = BoardIndicatorPlan(position: played, variation: nil, markups: marks,
                                  undoRequestCoordinates: [[2, 2]])
        XCTAssertEqual(plan.undoPoints, [lastPoint])
        XCTAssertNil(plan.lastMove)
        XCTAssertEqual(plan.visibleMarkups, [other: BoardMarkup(shapes: [.circle])])

        // An ownership square covers the point; with no cross drawn, the
        // annotation stays.
        var estimate = Array(repeating: Array(repeating: PointState.empty, count: 5), count: 5)
        estimate[2][2] = .hasStone(.black)
        played.estimatedScores = estimate
        plan = BoardIndicatorPlan(position: played, variation: nil, markups: marks, isLastMovePending: true)
        XCTAssertNil(plan.lastMove)
        XCTAssertEqual(plan.visibleMarkups, marks)
        played.estimatedScores = nil

        // A board that leaves the position's estimate out (Analyze, over
        // the game's estimate) keeps the ring the square would have taken.
        played.estimatedScores = estimate
        plan = BoardIndicatorPlan(position: played, variation: nil, markups: [:], includesEstimate: false)
        XCTAssertEqual(plan.lastMove, BoardIndicatorPlan.LastMove(point: lastPoint, pending: false))
        XCTAssertFalse(played.hasOwnershipMark(atRow: 2, column: 2, includingEstimate: false))
        played.estimatedScores = nil

        // Stone removal draws no ring.
        plan = BoardIndicatorPlan(position: played, variation: nil, markups: [:], showsLastMove: false)
        XCTAssertNil(plan.lastMove)
    }

    /// An ownership square gives way to whatever else is drawn on its point:
    /// a variation's move number, an annotation and an undo glyph. Under an
    /// Analyze estimate the square merged with a number or a letter.
    func testOwnershipSquaresGiveWayToNumbersAndAnnotations() throws {
        let base = BoardPosition(width: 5, height: 5)
        // The second stone is captured later in the variation, so its number
        // stands on an empty point.
        let variation = try Variation(basePosition: base, moves: [
            .placeStone(2, 2), .placeStone(0, 0), .placeStone(0, 1), .placeStone(4, 4), .placeStone(1, 0)
        ])
        XCTAssertEqual(variation.position[0, 0], .empty, "The variation captures its second stone")
        let letter = BoardPoint(row: 3, column: 3)
        let hidden = BoardPoint(row: 3, column: 1)
        let marks: BoardMarkups = [letter: BoardMarkup(label: "A"), hidden: BoardMarkup()]
        let plan = BoardIndicatorPlan(position: variation.position, variation: variation, markups: marks)
        let numbered: Set<BoardPoint> = [
            BoardPoint(row: 2, column: 2), BoardPoint(row: 0, column: 0), BoardPoint(row: 0, column: 1),
            BoardPoint(row: 4, column: 4), BoardPoint(row: 1, column: 0)
        ]
        XCTAssertEqual(plan.squareHiddenPoints, numbered.union([letter]),
                       "Every number and every annotation drawn keeps its point clear; an empty annotation draws nothing")

        // Without a variation: annotations and undo glyphs, and not the point
        // of an annotation a pending cross holds back.
        let played = try base.makeMove(move: .placeStone(2, 2))
        let lastPoint = BoardPoint(row: 2, column: 2)
        let positionMarks: BoardMarkups = [letter: BoardMarkup(shapes: [.triangle]),
                                           lastPoint: BoardMarkup(label: "B")]
        var positionPlan = BoardIndicatorPlan(position: played, variation: nil, markups: positionMarks)
        XCTAssertEqual(positionPlan.squareHiddenPoints, [letter, lastPoint])
        positionPlan = BoardIndicatorPlan(position: played, variation: nil, markups: positionMarks,
                                          isLastMovePending: true)
        XCTAssertEqual(positionPlan.squareHiddenPoints, [letter])
        positionPlan = BoardIndicatorPlan(position: played, variation: nil, markups: [:],
                                          undoRequestCoordinates: [[2, 2]])
        XCTAssertEqual(positionPlan.squareHiddenPoints, [lastPoint])
        XCTAssertTrue(BoardIndicatorPlan(position: played, variation: nil, markups: [:]).squareHiddenPoints.isEmpty)
    }

    /// Analyze draws its estimate on a copy, so the position that the game,
    /// its move tree, its clocks and other windows share never carries it.
    func testCopyShowingEstimateLeavesThePositionItself() throws {
        let first = try BoardPosition(width: 5, height: 5).makeMove(move: .placeStone(1, 1))
        let position = try first.makeMove(move: .placeStone(3, 3))
        var estimate = Array(repeating: Array(repeating: PointState.empty, count: 5), count: 5)
        estimate[0][0] = .hasStone(.black)
        estimate[4][4] = .hasStone(.white)
        estimate[4][3] = .hasStone(.white)

        let copy = position.copy(showingEstimate: estimate)
        XCTAssertFalse(copy === position)
        XCTAssertNil(position.estimatedScores, "The shared position stays unmarked")
        XCTAssertFalse(position.hasOwnershipMark(atRow: 4, column: 4))
        XCTAssertEqual(copy.estimatedScores, estimate)
        XCTAssertTrue(copy.hasOwnershipMark(atRow: 4, column: 4))
        XCTAssertEqual(copy.board, position.board)
        XCTAssertEqual(copy.nextToMove, position.nextToMove)
        XCTAssertEqual(copy.lastMove, position.lastMove)
        XCTAssertEqual(copy.lastMoveColor, position.lastMoveColor)
        XCTAssertEqual(copy.lastMoveNumber, position.lastMoveNumber)
        XCTAssertEqual(copy.captures, position.captures)
        XCTAssertTrue(copy.previousPosition === first, "The copy keeps the move before it")

        // Positive favors White, komi included. Area counting counts the
        // estimate's owners alone.
        func lead(komi: Double, handicap: Int = 0) -> Double {
            position.estimatedScoreDifference(estimate, scoring: EstimateScoring(komi: komi, handicapCompensation: handicap))
        }
        XCTAssertEqual(lead(komi: 6.5), 7.5)
        XCTAssertEqual(lead(komi: 0), 1)
        estimate[4][4] = .hasStone(.black)
        XCTAssertEqual(lead(komi: 0), -1)
        // White's points for a handicap count like komi: nine stones turn
        // Black by 4.5 into White by 4.5.
        XCTAssertEqual(lead(komi: -3.5), -4.5)
        XCTAssertEqual(lead(komi: -3.5, handicap: 9), 4.5)
        estimate[4][4] = .empty
        XCTAssertEqual(lead(komi: 0), 0, "Even")
        // Territory counting gives each stone on the board, here one of each
        // colour, back to its opponent, and adds the prisoners taken.
        let territory = EstimateScoring(countsTerritory: true)
        XCTAssertEqual(position.estimatedScoreDifference(estimate, scoring: territory), 0)
        position.captures = [.black: 3, .white: 1]
        XCTAssertEqual(position.estimatedScoreDifference(estimate, scoring: territory), -2)
        XCTAssertEqual(lead(komi: 0), 0, "Area counting leaves prisoners out")
    }

    /// The estimator cannot be stopped once it runs, so work nobody waits
    /// for any more is skipped when its turn comes on the queue.
    func testAnEstimateNobodyWaitsForIsSkipped() throws {
        final class Runs: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            var value: Int { lock.withLock { count } }
            func add() { lock.withLock { count += 1 } }
        }
        let runs = Runs()
        let counting: BoardPosition.TerritoryEstimator = { _, _, _, _ in runs.add() }
        // Stones of both colours, so the estimator would run.
        let position = try BoardPosition(width: 5, height: 5).makeMove(move: .placeStone(1, 1))
            .makeMove(move: .placeStone(3, 3))
        let queue = DispatchQueue(label: "BoardPositionTests.estimates")
        queue.suspend()
        var suspended = true
        defer { if suspended { queue.resume() } }

        // Three estimates wait their turn; the first two are given up.
        let first = position.estimateTerritory(on: queue, estimator: counting).sink { _ in }
        let second = position.estimateTerritory(on: queue, estimator: counting).sink { _ in }
        let arrived = expectation(description: "The estimate still wanted arrives")
        var answer: [[PointState]]?
        let third = position.estimateTerritory(on: queue, estimator: counting)
            .receive(on: DispatchQueue.main)
            .sink { estimate in
                answer = estimate
                arrived.fulfill()
            }
        defer { third.cancel() }
        first.cancel()
        second.cancel()

        queue.resume()
        suspended = false
        wait(for: [arrived], timeout: 10)
        queue.sync {}
        XCTAssertEqual(runs.value, 1, "Only the estimate somebody still waits for runs")
        XCTAssertEqual(answer?.count, 5)
        XCTAssertEqual(answer?[1][1], .hasStone(.black), "The estimator marked nothing, so the stone stays as it was")
    }

    /// Whoever is to move, the estimator gives every point of an empty board
    /// to Black, Black by 354.5 at move zero of a 19×19 game, and every point
    /// of a board with stones of one colour to that colour. A board without
    /// stones of both colours is not estimated unless it is counted for
    /// scoring. Each stone stays its own side's and the rest is left open, as
    /// the estimator leaves it once both colours remain on the board.
    func testABoardWithoutStonesOfBothColoursIsNotEstimated() throws {
        let empty = BoardPosition(width: 9, height: 9)
        let blackOnly = try empty.makeMove(move: .placeStone(4, 4))
        let whiteOnly = BoardPosition(width: 9, height: 9)
        whiteOnly.board[2][2] = .hasStone(.white)
        whiteOnly.board[6][6] = .hasStone(.white)
        for (name, position) in [("empty", empty), ("Black only", blackOnly), ("White only", whiteOnly)] {
            let estimate = try XCTUnwrap(estimateTerritory(of: position), name)
            for row in 0..<9 {
                for column in 0..<9 {
                    XCTAssertEqual(estimate[row][column], position[row, column],
                                   "\(name): only the stones have an owner, at \(row), \(column)")
                }
            }
        }
        // Komi alone at move zero, and one point for Black's first stone.
        let area = EstimateScoring(komi: 6.5)
        XCTAssertEqual(empty.estimatedScoreDifference(try XCTUnwrap(estimateTerritory(of: empty)), scoring: area), 6.5)
        XCTAssertEqual(blackOnly.estimatedScoreDifference(try XCTUnwrap(estimateTerritory(of: blackOnly)),
                                                          scoring: area), 5.5)

        // Once both colours are on the board, the estimator runs.
        let runs = EstimatorRuns()
        let counting: BoardPosition.TerritoryEstimator = { _, _, _, _ in runs.add() }
        _ = estimateTerritory(of: blackOnly, estimator: counting)
        XCTAssertEqual(runs.value, 0)
        _ = estimateTerritory(of: try blackOnly.makeMove(move: .placeStone(2, 6)), estimator: counting)
        XCTAssertEqual(runs.value, 1)
    }

    /// An opening capture (B19, A19, A18 on 19×19) leaves only Black stones on
    /// the board even though White has played. The display estimator must not
    /// claim all 361 points for Black, whereas `forScoring: true` still runs
    /// the estimator so settled one-colour territory stays owned.
    func testOneColourBoardAfterOpeningCaptureStaysUnclaimedWhileScoringStillEstimates() throws {
        // On 19×19: Black plays B19 (0, 1), White plays A19 (0, 0), Black
        // captures at A18 (1, 0), leaving two Black stones and one prisoner.
        let captured = try BoardPosition(width: 19, height: 19)
            .makeMove(move: .placeStone(0, 1))
            .makeMove(move: .placeStone(0, 0))
            .makeMove(move: .placeStone(1, 0))
        XCTAssertEqual(captured[0, 0], .empty)
        XCTAssertEqual(captured.captures[.black], 1)
        let estimate = try XCTUnwrap(estimateTerritory(of: captured))
        for row in 0..<19 {
            for column in 0..<19 {
                XCTAssertEqual(estimate[row][column], captured[row, column],
                               "Empty board remains unclaimed after opening capture at \(row), \(column)")
            }
        }
        XCTAssertEqual(
            captured.estimatedScoreDifference(estimate, scoring: EstimateScoring(komi: 6.5, countsTerritory: true)),
            5.5
        )

        // One living Black group with two eyes, and White never played.
        let settled = BoardPosition(width: 3, height: 3)
        for (row, column) in [(0, 0), (0, 2), (1, 0), (1, 1), (1, 2), (2, 0), (2, 2)] {
            settled.board[row][column] = .hasStone(.black)
        }
        let opening = try XCTUnwrap(estimateTerritory(of: settled))
        XCTAssertEqual(opening[0][1], .empty, "Estimated for the reader, empty points stay open")
        let scored = try XCTUnwrap(estimateTerritory(of: settled, forScoring: true))
        for row in 0..<3 {
            for column in 0..<3 {
                XCTAssertEqual(scored[row][column], .hasStone(.black), "Counted for scoring, Black's at \(row), \(column)")
            }
        }
    }

    /// Another game's estimate holds the estimator while this game's work
    /// waits for it. Work given up meanwhile, as the selection moved on, is
    /// skipped once it holds the estimator instead of running ahead of the
    /// estimate that is wanted.
    func testAnEstimateGivenUpWhileAnotherGameHeldTheEstimatorIsSkipped() throws {
        let runs = EstimatorRuns()
        let counting: BoardPosition.TerritoryEstimator = { _, _, _, _ in runs.add() }
        let held = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let holding: BoardPosition.TerritoryEstimator = { _, _, _, _ in
            held.signal()
            release.wait()
        }
        // Stones of both colours, so the estimator would run.
        let position = try BoardPosition(width: 5, height: 5).makeMove(move: .placeStone(1, 1))
            .makeMove(move: .placeStone(3, 3))
        let otherGame = DispatchQueue(label: "BoardPositionTests.otherGame")
        let thisGame = DispatchQueue(label: "BoardPositionTests.thisGame")

        let other = position.estimateTerritory(on: otherGame, estimator: holding).sink { _ in }
        defer { other.cancel() }
        XCTAssertEqual(held.wait(timeout: .now() + 10), .success)
        var released = false
        defer { if !released { release.signal() } }

        let givenUp = position.estimateTerritory(on: thisGame, estimator: counting).sink { _ in }
        // This game's work starts and waits for the estimator, so a block
        // queued behind it does not run while the other game holds it.
        let behind = DispatchSemaphore(value: 0)
        thisGame.async { behind.signal() }
        XCTAssertEqual(behind.wait(timeout: .now() + 0.5), .timedOut)
        givenUp.cancel()

        release.signal()
        released = true
        XCTAssertEqual(behind.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(runs.value, 0, "The estimate given up while it waited does not run")
    }

    /// The territory `position.estimateTerritory` publishes, waited for here.
    private func estimateTerritory(
        of position: BoardPosition, forScoring: Bool = false,
        estimator: @escaping BoardPosition.TerritoryEstimator = BoardPosition.scoreEstimator
    ) -> [[PointState]]? {
        let arrived = expectation(description: "The estimate arrives")
        var answer: [[PointState]]?
        let request = position.estimateTerritory(on: nil, forScoring: forScoring, estimator: estimator)
            .receive(on: DispatchQueue.main)
            .sink { estimate in
                answer = estimate
                arrived.fulfill()
            }
        defer { request.cancel() }
        wait(for: [arrived], timeout: 60)
        return answer
    }

    /// Two games estimate on their own queues at once. The estimator sizes
    /// its scratch grids by dimensions it keeps for the whole process, which
    /// each estimate sets as it starts, and clears only the cells inside the
    /// size a grid takes. A grid sized for the small board while the large
    /// one is estimated leaves the rest of the large board's counts as the
    /// stack had them. The stack is filled with a large White count before
    /// each large estimate, so such a grid turns the large board's Black
    /// group White. Without the filling those cells held zeros from the
    /// thread's previous estimate, and the test passed without the lock.
    func testConcurrentNativeEstimatesKeepEachBoardsDimensions() {
        let large = TwoEyedBoard(width: 19, height: 19, color: 1)
        let small = TwoEyedBoard(width: 9, height: 9, color: -1)
        let race = ConcurrentEstimates()
        let finished = DispatchGroup()
        func run(_ body: @escaping @Sendable () -> Void) {
            finished.enter()
            let thread = Thread {
                body()
                finished.leave()
            }
            // Room for the filled blocks below the estimator's own frames.
            thread.stackSize = 8 << 20
            thread.start()
        }
        run {
            for _ in 0..<12 {
                fillStackBelowCaller(with: -2_000_000_000, blocks: 64)
                let isRight = large.estimatesItsOwnColor(trials: 256)
                race.update { if !isRight { $0.wrongLarge += 1 } }
            }
            race.update { $0.largeFinished = true }
        }
        run {
            while !race.counts.largeFinished {
                let isRight = small.estimatesItsOwnColor(trials: 64)
                race.update {
                    $0.smallEstimates += 1
                    if !isRight { $0.wrongSmall += 1 }
                }
                // Leaves the lock free for the large board's next estimate.
                usleep(200)
            }
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 120), .success)
        let counts = race.counts
        XCTAssertGreaterThan(counts.smallEstimates, 0)
        XCTAssertEqual(counts.wrongLarge, 0, "Large-board estimates that took the small board's size")
        XCTAssertEqual(counts.wrongSmall, 0)
    }

    func testIndicatorPlanKeepsOnlyUndoRequestsOnStones() throws {
        let position = try BoardPosition(width: 5, height: 5).makeMove(move: .placeStone(1, 1))
        let plan = BoardIndicatorPlan(position: position, variation: nil, markups: [:],
                                      undoRequestCoordinates: [[1, 1], [0, 0], [5, 0], [0, -1], [1]])
        XCTAssertEqual(plan.undoPoints, [BoardPoint(row: 1, column: 1)])
    }

    /// A variation numbers its own moves: no status indicators, every annotation.
    func testIndicatorPlanLeavesVariationsToTheirNumbers() throws {
        let base = BoardPosition(width: 5, height: 5)
        let variation = try Variation(basePosition: base, moves: [.placeStone(2, 2), .placeStone(2, 3)])
        let marks: BoardMarkups = [BoardPoint(row: 2, column: 3): BoardMarkup(label: "A")]
        let plan = BoardIndicatorPlan(position: variation.position, variation: variation, markups: marks,
                                      undoRequestCoordinates: [[2, 2]], isLastMovePending: true)
        XCTAssertNil(plan.lastMove)
        XCTAssertTrue(plan.undoPoints.isEmpty)
        XCTAssertEqual(plan.visibleMarkups, marks)
        XCTAssertFalse(plan.policy.showsVariationNumber(at: BoardPoint(row: 2, column: 3)))
        XCTAssertTrue(plan.policy.showsVariationNumber(at: BoardPoint(row: 2, column: 2)))
    }

    func testMarkupVisibilityIgnoresEmptyLabels() {
        XCTAssertFalse(BoardMarkup().isVisible)
        XCTAssertFalse(BoardMarkup(label: "").isVisible)
        XCTAssertTrue(BoardMarkup(label: "A").isVisible)
        XCTAssertTrue(BoardMarkup(shapes: [.circle]).isVisible)
        XCTAssertTrue(BoardMarkup(label: "", shapes: [.cross]).isVisible)
    }

    func testInvisibleMarkupKeepsAutomaticIndicatorsVisible() {
        let point = BoardPoint(row: 1, column: 1)
        let markups: [BoardMarkups] = [
            [:],
            [point: BoardMarkup()],
            [point: BoardMarkup(label: "")]
        ]

        for marks in markups {
            let policy = BoardPointIndicatorPolicy(markups: marks)
            XCTAssertTrue(policy.showsLastMove(at: point, pending: false))
            XCTAssertTrue(policy.showsVariationNumber(at: point))
        }
    }

    func testPendingMoveIndicatorRemainsVisibleOverExplicitMarkup() {
        let point = BoardPoint(row: 1, column: 1)
        let annotations = [
            BoardMarkup(label: "A"),
            BoardMarkup(shapes: [.cross]),
            BoardMarkup(label: "A", shapes: [.circle, .triangle])
        ]

        for markup in annotations {
            let policy = BoardPointIndicatorPolicy(markups: [point: markup])
            XCTAssertTrue(policy.showsLastMove(at: point, pending: true))
            XCTAssertFalse(policy.showsLastMove(at: point, pending: false))
        }
    }

    func testPendingMoveTemporarilyHidesOnlyItsAnnotation() {
        let pendingPoint = BoardPoint(row: 1, column: 1)
        let otherPoint = BoardPoint(row: 1, column: 2)
        let marks: BoardMarkups = [
            pendingPoint: BoardMarkup(label: "A", shapes: [.circle]),
            otherPoint: BoardMarkup(label: "B")
        ]
        let policy = BoardPointIndicatorPolicy(markups: marks)

        XCTAssertFalse(policy.showsMarkup(at: pendingPoint, pendingMove: pendingPoint))
        XCTAssertTrue(policy.showsMarkup(at: otherPoint, pendingMove: pendingPoint))
        XCTAssertTrue(policy.showsMarkup(at: pendingPoint))
        XCTAssertEqual(policy.markups, marks)
    }

    func testUndoIndicatorsTemporarilyHideOnlyTheirAnnotations() {
        let firstUndoPoint = BoardPoint(row: 1, column: 1)
        let secondUndoPoint = BoardPoint(row: 1, column: 2)
        let otherPoint = BoardPoint(row: 2, column: 2)
        let marks: BoardMarkups = [
            firstUndoPoint: BoardMarkup(label: "A"),
            secondUndoPoint: BoardMarkup(shapes: [.triangle]),
            otherPoint: BoardMarkup(label: "B")
        ]
        let policy = BoardPointIndicatorPolicy(markups: marks)
        let undoPoints: Set<BoardPoint> = [firstUndoPoint, secondUndoPoint]

        XCTAssertFalse(policy.showsMarkup(at: firstUndoPoint, undoPoints: undoPoints))
        XCTAssertFalse(policy.showsMarkup(at: secondUndoPoint, undoPoints: undoPoints))
        XCTAssertTrue(policy.showsMarkup(at: otherPoint, undoPoints: undoPoints))
        XCTAssertTrue(policy.showsMarkup(at: firstUndoPoint))
        XCTAssertTrue(policy.showsMarkup(at: secondUndoPoint))
        XCTAssertEqual(policy.markups, marks)
    }

    func testBoardMarkupSequencesUseTheCurrentNode() {
        var markups = BoardMarkups()
        XCTAssertEqual(markups.nextBoardLetter, "A")
        XCTAssertEqual(markups.nextBoardNumber, "1")

        markups[BoardPoint(row: 0, column: 0)] = BoardMarkup(label: "A")
        markups[BoardPoint(row: 0, column: 1)] = BoardMarkup(label: "C")
        markups[BoardPoint(row: 0, column: 2)] = BoardMarkup(label: "custom")
        markups[BoardPoint(row: 1, column: 0)] = BoardMarkup(label: "2")
        markups[BoardPoint(row: 1, column: 1)] = BoardMarkup(label: "10")
        XCTAssertEqual(markups.nextBoardLetter, "D")
        XCTAssertEqual(markups.nextBoardNumber, "11")

        markups[BoardPoint(row: 2, column: 0)] = BoardMarkup(label: "z")
        XCTAssertEqual(markups.nextBoardLetter, "A")
    }

    func testBoardMarkupToolsReplaceAndEraseExistingMarkup() {
        let point = BoardPoint(row: 1, column: 1)
        var markups = BoardMarkups()

        markups.paint(.letters, at: point)
        XCTAssertEqual(markups[point]?.label, "A")
        XCTAssertTrue(AnalyzeBoardTool.letters.matches(markups[point]))

        markups.paint(.triangle, at: point)
        XCTAssertNil(markups[point]?.label)
        XCTAssertEqual(markups[point]?.shapes, [.triangle])
        XCTAssertTrue(AnalyzeBoardTool.triangle.matches(markups[point]))

        markups.paint(.eraser, at: point)
        XCTAssertNil(markups[point])
    }

    func testBoardMarkupOGSCodecRoundTripsSupportedMarks() {
        let original: BoardMarkups = [
            BoardPoint(row: 2, column: 4): BoardMarkup(
                label: "A",
                shapes: [.circle]
            ),
            BoardPoint(row: 0, column: 0): BoardMarkup(shapes: [.triangle]),
            BoardPoint(row: 1, column: 2): BoardMarkup(shapes: [.triangle]),
        ]

        let encoded = original.ogsMarks(boardWidth: 5, boardHeight: 3)
        XCTAssertEqual(encoded["A"], "ec")
        XCTAssertEqual(encoded["circle"], "ec")
        XCTAssertEqual(encoded["triangle"], "aacb")
        XCTAssertEqual(
            BoardMarkupCodec.decode(encoded, boardWidth: 5, boardHeight: 3),
            original
        )
    }

    func testBoardMarkupDecoderSkipsMalformedUnsupportedAndOutOfBoundsData() {
        let decoded = BoardMarkupCodec.decode(
            [
                "A": "aaeczzq",
                "square": "ba",
                "triangle": "a",
                "black": "aa",
                "removal": "aa",
            ],
            boardWidth: 5,
            boardHeight: 3
        )

        XCTAssertEqual(decoded[BoardPoint(row: 0, column: 0)]?.label, "A")
        XCTAssertEqual(decoded[BoardPoint(row: 2, column: 4)]?.label, "A")
        XCTAssertEqual(
            decoded[BoardPoint(row: 0, column: 1)]?.shapes,
            [.square]
        )
        XCTAssertEqual(decoded.count, 3)
    }

    static func position(fromVisualStrings visualStrings: [String], nextToMove: StoneColor = .black) -> BoardPosition {
        let position = BoardPosition(width: visualStrings[0].count, height: visualStrings.count)
        for row in 0..<position.height {
            let positionRow = visualStrings[row]
            for column in 0..<position.width {
                let char = positionRow[positionRow.index(positionRow.startIndex, offsetBy: column)]
                switch char {
                case "w":
                    position[row, column] = .hasStone(.white)
                case "b":
                    position[row, column] = .hasStone(.black)
                default:
                    break
                }
            }
        }
        position.nextToMove = nextToMove
        return position
    }
    
    static func assertPositionEqual(position: BoardPosition, visualStrings: [String], file: StaticString = #file, line: UInt = #line) {
        let otherPosition = BoardPositionTests.position(fromVisualStrings: visualStrings)
        for row in 0..<position.height {
            for column in 0..<position.width {
                if position[row, column] != otherPosition[row, column] {
                    XCTFail("Row \(row) column \(column) is \(position[row, column]), expected \(otherPosition[row, column])", file: file, line: line)
                }
            }
        }
    }
}

/// A board filled by one group of `color` with two eyes: every rollout gives
/// every point to that group, the far corner of the board included.
private struct TwoEyedBoard: Sendable {
    let width: Int
    let height: Int
    let color: CInt

    func estimatesItsOwnColor(trials: CInt) -> Bool {
        let expected = Array(repeating: color, count: width * height)
        var stones = expected
        stones[width + 1] = 0
        stones[(height - 2) * width + width - 2] = 0
        se_estimate(CInt(width), CInt(height), &stones, 1, trials, 0.3)
        return stones == expected
    }
}

/// What two threads estimating at once have counted.
private final class ConcurrentEstimates: @unchecked Sendable {
    struct Counts {
        var largeFinished = false
        var smallEstimates = 0
        var wrongLarge = 0
        var wrongSmall = 0
    }

    private let lock = NSLock()
    private var current = Counts()

    var counts: Counts { lock.withLock { current } }

    func update(_ change: (inout Counts) -> Void) {
        lock.withLock { change(&current) }
    }
}

/// Writes `value` over `blocks` blocks of 4 KB of the stack below the
/// caller, where the next call's frames will be.
@inline(never)
private func fillStackBelowCaller(with value: CInt, blocks: Int) {
    let lane = SIMD64<CInt>(repeating: value)
    var block = (lane, lane, lane, lane, lane, lane, lane, lane,
                 lane, lane, lane, lane, lane, lane, lane, lane)
    withUnsafeMutableBytes(of: &block) { keepFilledBlock($0) }
    if blocks > 1 {
        fillStackBelowCaller(with: value, blocks: blocks - 1)
    }
}

@inline(never)
private func keepFilledBlock(_ bytes: UnsafeMutableRawBufferPointer) {}

/// Counts the runs of an estimator that tests pass in its place.
private final class EstimatorRuns: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
