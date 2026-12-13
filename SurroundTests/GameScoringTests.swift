//
//  GameScoringTests.swift
//  SurroundTests
//

import XCTest
import Combine

final class GameScoringTests: XCTestCase {
    private struct ScoringRules {
        var scoreTerritory = true
        var scoreStones = false
        var scorePrisoners = true
        var scoreHandicap = false
        var agaHandicapScoring = false

        // Territory rules (Japanese/Korean): territory + prisoners, handicap stones are free.
        static let territory = ScoringRules()
        // Area rules (Chinese/AGA): stones + territory, prisoners ignored, handicap compensates white.
        static let area = ScoringRules(scoreStones: true, scorePrisoners: false, scoreHandicap: true)
    }

    func testScoringWorksOnRectangularBoards() throws {
        let wideBoard = [
            "-b---w-",
            "-b---w-",
            "-b---w-",
            "-b---w-",
            "-b---w-"
        ]
        let wide = try makeGame(visualStrings: wideBoard, rules: .territory, komi: 6.5)
        BoardPositionTests.assertPositionEqual(position: wide.currentPosition, visualStrings: wideBoard)

        let wideScore = try XCTUnwrap(wide.computeScore())
        XCTAssertEqual(wideScore.black.territory, 5)
        XCTAssertEqual(wideScore.white.territory, 5)
        XCTAssertEqual(wideScore.black.total, 5)
        XCTAssertEqual(wideScore.white.total, 11.5)

        let tall = try makeGame(
            visualStrings: [
                "-----",
                "bbbbb",
                "-----",
                "-----",
                "-----",
                "wwwww",
                "-----"
            ],
            rules: .territory,
            komi: 6.5
        )
        let tallScore = try XCTUnwrap(tall.computeScore())
        XCTAssertEqual(tallScore.black.territory, 5)
        XCTAssertEqual(tallScore.white.territory, 5)
        XCTAssertEqual(tallScore.black.total, 5)
        XCTAssertEqual(tallScore.white.total, 11.5)
    }

    func testTerritoryScoringCountsTerritoryPrisonersAndDeadStones() throws {
        let game = try makeGame(
            visualStrings: [
                "--bw-",
                "--bw-",
                "--bwb",
                "--bw-",
                "--bw-"
            ],
            rules: .territory,
            komi: 6.5,
            removed: "ec" // the dead black stone at row 2, column 4
        )
        game.currentPosition.captures[.black] = 2

        let score = try XCTUnwrap(game.computeScore())

        XCTAssertEqual(score.black.territory, 10)
        XCTAssertEqual(score.black.prisoners, 2)
        XCTAssertEqual(score.black.stones, 0)
        XCTAssertEqual(score.black.scoringPositions.count, 10)
        XCTAssertEqual(score.black.total, 12)

        XCTAssertEqual(score.white.territory, 5)
        XCTAssertEqual(score.white.prisoners, 1)
        XCTAssertEqual(score.white.stones, 0)
        XCTAssertTrue(score.white.scoringPositions.contains([2, 4]))
        XCTAssertEqual(score.white.total, 12.5)
    }

    func testAreaScoringCountsStonesAndIgnoresCaptures() throws {
        let game = try makeGame(
            visualStrings: [
                "--bw-",
                "--bw-",
                "--bw-",
                "--bw-",
                "--bw-"
            ],
            rules: .area,
            komi: 7.5
        )
        game.currentPosition.captures[.black] = 3
        game.currentPosition.captures[.white] = 4

        let score = try XCTUnwrap(game.computeScore())

        XCTAssertEqual(score.black.territory, 10)
        XCTAssertEqual(score.black.stones, 5)
        XCTAssertEqual(score.black.prisoners, 0)
        XCTAssertEqual(score.black.scoringPositions.count, 15)
        XCTAssertEqual(score.black.total, 15)

        XCTAssertEqual(score.white.territory, 5)
        XCTAssertEqual(score.white.stones, 5)
        XCTAssertEqual(score.white.prisoners, 0)
        XCTAssertEqual(score.white.scoringPositions.count, 10)
        XCTAssertEqual(score.white.total, 17.5)
    }

    func testHandicapScoring() throws {
        // Three more black stones than white ones, as a handicap of three
        // leaves. A board with as many stones of each colour hid that an
        // estimate under territory rules counted stones as area.
        let board = [
            "b-bw-",
            "b-bw-",
            "b-bw-",
            "--bw-",
            "--bw-"
        ]

        let area = try makeGame(visualStrings: board, rules: .area, komi: 0.5, handicap: 3)
        let areaScore = try XCTUnwrap(area.computeScore())
        XCTAssertEqual(areaScore.white.handicap, 3)
        XCTAssertEqual(areaScore.black.handicap, 0)
        XCTAssertEqual(areaScore.white.total, 13.5)
        XCTAssertEqual(areaScore.black.total, 15)

        var agaRules = ScoringRules.area
        agaRules.agaHandicapScoring = true
        let aga = try makeGame(visualStrings: board, rules: agaRules, komi: 0.5, handicap: 3)
        let agaScore = try XCTUnwrap(aga.computeScore())
        XCTAssertEqual(agaScore.white.handicap, 2)
        XCTAssertEqual(agaScore.white.total, 12.5)

        let agaEven = try makeGame(visualStrings: board, rules: agaRules, komi: 7.5, handicap: 0)
        let agaEvenScore = try XCTUnwrap(agaEven.computeScore())
        XCTAssertEqual(agaEvenScore.white.handicap, 0)
        XCTAssertEqual(agaEvenScore.white.total, 17.5)

        // Territory rules never add the handicap to the total, and count
        // prisoners: Black has taken two, White one.
        let territory = try makeGame(visualStrings: board, rules: .territory, komi: 6.5, handicap: 3)
        territory.currentPosition.captures = [.black: 2, .white: 1]
        let territoryScore = try XCTUnwrap(territory.computeScore())
        XCTAssertEqual(territoryScore.white.handicap, 3)
        XCTAssertEqual(territoryScore.white.total, 12.5)
        XCTAssertEqual(territoryScore.black.total, 9)

        // An estimate's lead counts as the final score does, so the two are
        // the same for the same ownership: here Black holds the three columns
        // on the left and White the two on the right.
        let ownership = Array(repeating: [PointState.hasStone(.black), .hasStone(.black), .hasStone(.black),
                                          .hasStone(.white), .hasStone(.white)], count: 5)
        for game in [area, aga, agaEven, territory] {
            game.currentPosition.estimatedScores = ownership
        }
        XCTAssertEqual(area.gameData?.handicapCompensation, 3)
        XCTAssertEqual(area.estimatedScoreDifference, areaScore.white.total - areaScore.black.total)
        XCTAssertEqual(area.estimatedScoreDifference, -1.5)
        XCTAssertEqual(aga.gameData?.handicapCompensation, 2)
        XCTAssertEqual(aga.estimatedScoreDifference, agaScore.white.total - agaScore.black.total)
        XCTAssertEqual(aga.estimatedScoreDifference, -2.5)
        XCTAssertEqual(agaEven.gameData?.handicapCompensation, 0)
        XCTAssertEqual(agaEven.estimatedScoreDifference, agaEvenScore.white.total - agaEvenScore.black.total)
        XCTAssertEqual(territory.gameData?.handicapCompensation, 0, "Territory rules give nothing for a handicap")
        XCTAssertEqual(territory.estimatedScoreDifference, territoryScore.white.total - territoryScore.black.total)
        XCTAssertEqual(territory.estimatedScoreDifference, 3.5)
    }

    /// Under territory rules an estimate's lead equals the final score for
    /// the same ownership, whatever the stones on the board: an even game in
    /// which Black has played one more stone, and a dead stone, which is its
    /// owner's loss twice (territory and a prisoner).
    func testEstimateLeadMatchesTheFinalScoreUnderTerritoryRules() throws {
        let ownership = Array(repeating: [PointState.hasStone(.black), .hasStone(.black), .hasStone(.black),
                                          .hasStone(.white), .hasStone(.white)], count: 5)
        let even = try makeGame(visualStrings: [
            "b-bw-",
            "--bw-",
            "--bw-",
            "--bw-",
            "--bw-"
        ], rules: .territory, komi: 6.5)
        let evenScore = try XCTUnwrap(even.computeScore())
        even.currentPosition.estimatedScores = ownership
        XCTAssertEqual(even.estimatedScoreDifference, evenScore.white.total - evenScore.black.total)
        XCTAssertEqual(even.estimatedScoreDifference, 2.5)

        let dead = try makeGame(visualStrings: [
            "--bw-",
            "--bw-",
            "--bwb",
            "--bw-",
            "--bw-"
        ], rules: .territory, komi: 6.5, removed: "ec")
        dead.currentPosition.captures[.black] = 2
        let deadScore = try XCTUnwrap(dead.computeScore())
        dead.currentPosition.estimatedScores = ownership
        XCTAssertEqual(dead.estimatedScoreDifference, deadScore.white.total - deadScore.black.total)
        XCTAssertEqual(dead.estimatedScoreDifference, 0.5)
    }

    func testMutualLibertiesBetweenLiveGroupsScoreNothing() throws {
        let game = try makeGame(
            visualStrings: [
                "-b-w-",
                "-b-w-",
                "-b-w-",
                "-b-w-",
                "-b-w-"
            ],
            rules: .territory,
            komi: 6.5
        )

        let score = try XCTUnwrap(game.computeScore())

        XCTAssertEqual(score.black.territory, 5)
        XCTAssertEqual(score.white.territory, 5)
        XCTAssertFalse(score.black.scoringPositions.contains([2, 2]))
        XCTAssertFalse(score.white.scoringPositions.contains([2, 2]))
        XCTAssertEqual(score.black.total, 5)
        XCTAssertEqual(score.white.total, 11.5)
    }

    /// A removal mark on an empty point takes nothing from the count: OGS's
    /// web client and the server's final score count the point all the same
    /// (Beta game 22750, in the fixtures). The board still draws the mark
    /// there, in place of the square.
    func testRemovalMarksOnEmptyPointsLeaveTheTerritoryCountAlone() throws {
        let game = try makeGame(
            visualStrings: [
                "--bw-",
                "--bw-",
                "--bw-",
                "--bw-",
                "--bw-"
            ],
            rules: .territory,
            komi: 6.5,
            removed: "aa" // the empty point at row 0, column 0 carries a removal mark
        )

        let score = try XCTUnwrap(game.computeScore())

        XCTAssertEqual(score.black.territory, 10)
        XCTAssertTrue(score.black.scoringPositions.contains([0, 0]))
        XCTAssertEqual(score.white.territory, 5)
        XCTAssertEqual(score.black.total, 10)
        XCTAssertEqual(score.white.total, 11.5)

        game.currentPosition.gameScores = score
        XCTAssertFalse(game.currentPosition.hasOwnershipMark(atRow: 0, column: 0))
        XCTAssertTrue(game.currentPosition.hasOwnershipMark(atRow: 1, column: 0))
    }

    func testTerritoryCountsAndBoardMarkersMatchOGSFalseEyeAndSekiFixtures() throws {
        for fixture in TerritoryScoringFixtures.all {
            let game = try makeGame(
                visualStrings: nativeRows(fixture.stones), rules: .territory, komi: 0,
                removed: BoardPosition.positionString(fromPoints: fixture.removed)
            )
            let score = try XCTUnwrap(game.computeScore(), fixture.name)
            let black = territoryPoints(fixture.territory, color: "X")
            let white = territoryPoints(fixture.territory, color: "O")
            XCTAssertEqual(score.black.scoringPositions, black, fixture.name)
            XCTAssertEqual(score.white.scoringPositions, white, fixture.name)
            XCTAssertEqual(score.black.territory, black.count, fixture.name)
            XCTAssertEqual(score.white.territory, white.count, fixture.name)
            game.currentPosition.gameScores = score
            for row in 0..<game.height {
                for column in 0..<game.width {
                    // An empty point with a removal mark counts, but the
                    // board draws the mark there and no square.
                    let isMarkedEmptyPoint = fixture.removed.contains([row, column])
                        && game.currentPosition[row, column] == .empty
                    let isTerritory = black.contains([row, column]) || white.contains([row, column])
                    XCTAssertEqual(game.currentPosition.hasOwnershipMark(atRow: row, column: column),
                                   isTerritory && !isMarkedEmptyPoint, fixture.name)
                }
            }
        }
    }

    func testRecordedJapaneseScoreAfterDeadStoneRevivalAndRestoration() throws {
        let original = try XCTUnwrap(TerritoryScoringFixtures.all.first { $0.name == "game22735Original" })
        let revived = try XCTUnwrap(TerritoryScoringFixtures.all.first { $0.name == "game22735H1Revived" })
        let game = try makeGame(visualStrings: nativeRows(original.stones), rules: .territory, komi: 6.5)
        game.currentPosition.captures = [.black: 2, .white: 3]
        for (fixture, whiteTotal) in [(original, 51.5), (revived, 15.5), (original, 51.5)] {
            game.currentPosition.removedStones = fixture.removed
            let score = try XCTUnwrap(game.computeScore())
            XCTAssertEqual(score.black.total, 4)
            XCTAssertEqual(score.white.total, whiteTotal)
            XCTAssertEqual(score.black.scoringPositions, territoryPoints(fixture.territory, color: "X"))
            XCTAssertEqual(score.white.scoringPositions, territoryPoints(fixture.territory, color: "O"))
            XCTAssertFalse(score.black.scoringPositions.contains([3, 5]), "F6 is an unscorable false eye")
        }
    }

    func testFalseEyeCorrectionDoesNotChangeChineseOrAGAAreaScoring() throws {
        // Frozen from goscorer.areaScoring, independently of the native path.
        // F6 still counts as Black area, and F3 as White area after revival.
        let cases: [(String, [String], Double, Double)] = [
            ("game22735Original", [
                "OOOOXXXXX", "OOOOOOOXX", "OOOXOXXXX", "OOOXXXXXX", "OOO.XXOOO",
                "OOOOOOOOO", "OOOOOOOOO", "OOOOOOOOO", "OOOOOOOOO"
            ], 20, 69.5),
            ("game22735H1Revived", [
                "OOOOXXXXX", "OOOOOOOXX", "O.OXOXXXX", ".XOXXXXXX", ".XO.XXOOO",
                ".XOOOOOO.", ".XOOOOOXX", ".OOOXOX.O", "...X...X."
            ], 30, 44.5)
        ]
        for (name, ownership, blackTotal, chineseWhiteTotal) in cases {
            let fixture = try XCTUnwrap(TerritoryScoringFixtures.all.first { $0.name == name })
            for aga in [false, true] {
                var rules = ScoringRules.area
                rules.agaHandicapScoring = aga
                let game = try makeGame(
                    visualStrings: nativeRows(fixture.stones), rules: rules, komi: 6.5, handicap: 3,
                    removed: BoardPosition.positionString(fromPoints: fixture.removed)
                )
                game.currentPosition.captures = [.black: 2, .white: 3]
                let score = try XCTUnwrap(game.computeScore())
                XCTAssertEqual(score.black.total, blackTotal)
                XCTAssertEqual(score.white.total, chineseWhiteTotal - (aga ? 1 : 0))
                XCTAssertEqual(score.black.prisoners, 0)
                XCTAssertEqual(score.white.prisoners, 0)
                XCTAssertEqual(score.black.scoringPositions, territoryPoints(ownership, color: "X"))
                XCTAssertEqual(score.white.scoringPositions, territoryPoints(ownership, color: "O"))
            }
        }
    }

    /// Under area rules too, a removal mark on an empty point takes nothing
    /// from the count and divides no region: OGS counts the point with the
    /// empty points around it. The maps are frozen from goscorer.areaScoring,
    /// independently of the native path. The board still draws the mark at
    /// such a point, in place of the square.
    func testAreaCountsAndBoardMarkersMatchOGSFixturesWithMarkedEmptyPoints() throws {
        for fixture in AreaScoringFixtures.all {
            let game = try makeGame(
                visualStrings: nativeRows(fixture.stones), rules: .area, komi: 0,
                removed: BoardPosition.positionString(fromPoints: fixture.removed)
            )
            let score = try XCTUnwrap(game.computeScore(), fixture.name)
            let black = territoryPoints(fixture.area, color: "X")
            let white = territoryPoints(fixture.area, color: "O")
            XCTAssertEqual(score.black.scoringPositions, black, fixture.name)
            XCTAssertEqual(score.white.scoringPositions, white, fixture.name)
            XCTAssertEqual(score.black.stones + score.black.territory, black.count, fixture.name)
            XCTAssertEqual(score.white.stones + score.white.territory, white.count, fixture.name)
            XCTAssertEqual(score.black.total, Double(black.count), fixture.name)
            XCTAssertEqual(score.white.total, Double(white.count), fixture.name)
            game.currentPosition.gameScores = score
            for row in 0..<game.height {
                for column in 0..<game.width {
                    let isMarkedEmptyPoint = fixture.removed.contains([row, column])
                        && game.currentPosition[row, column] == .empty
                    let isArea = black.contains([row, column]) || white.contains([row, column])
                    XCTAssertEqual(game.currentPosition.hasOwnershipMark(atRow: row, column: column),
                                   isArea && !isMarkedEmptyPoint, fixture.name)
                }
            }
        }
    }

    /// Beta game 22751, Chinese rules with 7.5 komi: both players accepted a
    /// removal set that marked every empty point of Black's area and one of
    /// White's. The server scored Black 45 (9 stones and 36 points) and White
    /// 43.5 (9, 27 and komi), Black by 1.5. The app used to leave the marked
    /// points out and showed Black 9, White 42.5 until the game ended.
    func testRecordedChineseScoreWithRemovalMarksOnEmptyPoints() throws {
        let fixture = try XCTUnwrap(AreaScoringFixtures.all.first { $0.name == "game22751MarkedEmptyPoints" })
        let game = try makeGame(
            visualStrings: nativeRows(fixture.stones), rules: .area, komi: 7.5,
            removed: BoardPosition.positionString(fromPoints: fixture.removed)
        )
        let score = try XCTUnwrap(game.computeScore())
        XCTAssertEqual(score.black.stones, 9)
        XCTAssertEqual(score.black.territory, 36)
        XCTAssertEqual(score.black.prisoners, 0)
        XCTAssertEqual(score.black.total, 45)
        XCTAssertEqual(score.white.stones, 9)
        XCTAssertEqual(score.white.territory, 27)
        XCTAssertEqual(score.white.prisoners, 0)
        XCTAssertEqual(score.white.total, 43.5)
    }

    func testComputeScoreRequiresGameData() {
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(123))
        XCTAssertNil(game.computeScore())
    }

    func testScoringSnapshotOwnsBoardRemovalsAndCaptures() throws {
        let game = try makeGame(visualStrings: ["bw", "--"], rules: .territory, komi: 6.5)
        let position = game.currentPosition
        position.removedStones = [[0, 0]]
        position.captures[.black] = 2
        let snapshot = position.scoringSnapshot()

        position[0, 0] = .empty
        position.removedStones?.remove([0, 0])
        position.captures[.black] = 9

        let workerPosition = snapshot.makePosition()
        XCTAssertFalse(workerPosition === position)
        XCTAssertEqual(workerPosition[0, 0], .hasStone(.black))
        XCTAssertEqual(workerPosition.removedStones, [[0, 0]])
        XCTAssertEqual(workerPosition.captures[.black], 2)
    }

    func testQueuedScoringPublishesOnMainThreadWithUnchangedMath() throws {
        let game = try makeGame(
            visualStrings: ["--bw-", "--bw-", "--bwb", "--bw-", "--bw-"],
            rules: .territory, komi: 6.5, removed: "ec"
        )
        game.currentPosition.captures[.black] = 2
        var publicationWasOnMainThread = false
        let observation = game.currentPosition.$gameScores.dropFirst().sink { _ in
            publicationWasOnMainThread = Thread.isMainThread
        }
        defer { observation.cancel() }

        game.computeScoresAndUpdate()
        drainScoring(for: game)

        let score = try XCTUnwrap(game.currentPosition.gameScores)
        XCTAssertTrue(publicationWasOnMainThread)
        XCTAssertEqual(score.black.total, 12)
        XCTAssertEqual(score.white.total, 12.5)
        XCTAssertEqual(score.white.prisoners, 1)
    }

    func testQueuedScoringRejectsChangedRemovedStonesEvenWhenRestored() throws {
        let game = try makeGame(visualStrings: ["bw", "--"], rules: .territory, komi: 6.5)
        game.currentPosition.removedStones = []
        game.computeQueue.suspend()
        game.computeScoresAndUpdate()
        game.currentPosition.removedStones?.insert([0, 0])
        game.currentPosition.removedStones?.remove([0, 0])
        game.computeQueue.resume()
        drainScoring(for: game)

        XCTAssertNil(game.currentPosition.gameScores)
    }

    func testQueuedScoringRejectsChangedCapturesAndBoard() throws {
        for changesCaptures in [false, true] {
            let game = try makeGame(visualStrings: ["bw", "--"], rules: .territory, komi: 6.5)
            game.computeQueue.suspend()
            game.computeScoresAndUpdate()
            if changesCaptures {
                game.currentPosition.captures[.black] = 2
            } else {
                game.currentPosition[0, 0] = .empty
            }
            game.computeQueue.resume()
            drainScoring(for: game)

            XCTAssertNil(game.currentPosition.gameScores)
        }
    }

    func testQueuedScoringNeverWritesToReplacementPosition() throws {
        let game = try makeGame(visualStrings: ["bw", "--"], rules: .territory, komi: 6.5)
        let original = game.currentPosition
        game.computeQueue.suspend()
        game.computeScoresAndUpdate()
        game.currentPosition = original.scoringSnapshot().makePosition()
        game.computeQueue.resume()
        drainScoring(for: game)

        XCTAssertNil(original.gameScores)
        XCTAssertNil(game.currentPosition.gameScores)
    }

    func testQueuedScoringCannotOverwriteRefreshedAuthoritativeScore() throws {
        let game = try makeGame(visualStrings: ["bw", "--"], rules: .territory, komi: 6.5)
        var authoritativeScore = try XCTUnwrap(game.computeScore())
        authoritativeScore.black.total = 42
        game.computeQueue.suspend()
        game.computeScoresAndUpdate()
        game.gameData?.score = authoritativeScore
        game.computeQueue.resume()
        drainScoring(for: game)

        XCTAssertEqual(game.currentPosition.gameScores?.black.total, 42)
    }

    func testQueuedScoringAndPlayCleanupCannotOverwriteNewPhase() throws {
        let game = try makeGame(visualStrings: ["bw", "--"], rules: .territory, komi: 6.5)
        var authoritativeScore = try XCTUnwrap(game.computeScore())
        authoritativeScore.black.total = 42
        game.computeQueue.suspend()
        game.computeScoresAndUpdate()
        game.gamePhase = .play
        game.gamePhase = .finished
        game.currentPosition.gameScores = authoritativeScore
        game.computeQueue.resume()
        drainScoring(for: game)

        XCTAssertEqual(game.currentPosition.gameScores?.black.total, 42)
    }

    func testResumingPlayResetsAutoScoringBeforePositionReplacement() throws {
        let game = try makeGame(visualStrings: ["bw", "--"], rules: .territory, komi: 6.5)
        game.autoScoringDone = true
        game.gamePhase = .play
        game.currentPosition = try game.currentPosition.makeMove(move: .pass)
        drainScoring(for: game)

        XCTAssertNil(game.autoScoringDone)
    }

    func testOnlyLatestRemovedStoneRequestPublishes() throws {
        let game = try makeGame(
            visualStrings: ["--bw-", "--bw-", "--bwb", "--bw-", "--bw-"],
            rules: .territory, komi: 6.5
        )
        var publications = 0
        let observation = game.currentPosition.$gameScores.dropFirst().sink { _ in
            publications += 1
        }
        defer { observation.cancel() }

        game.computeQueue.suspend()
        game.gamePhase = .stoneRemoval
        game.setRemovedStones(removedString: "ec")
        game.computeQueue.resume()
        drainScoring(for: game)

        XCTAssertEqual(publications, 1)
        XCTAssertEqual(game.currentPosition.gameScores?.white.prisoners, 1)
        XCTAssertEqual(game.currentPosition.gameScores?.white.total, 12.5)
    }

    func testScoringWhileObservedRemovedStonesChangeKeepsLatestResult() throws {
        let game = try makeGame(
            visualStrings: ["--bw-", "--bw-", "--bwb", "--bw-", "--bw-"],
            rules: .territory, komi: 6.5
        )
        var removalPublications = 0
        let observation = game.currentPosition.$removedStones.dropFirst().sink { _ in
            removalPublications += 1
            XCTAssertTrue(Thread.isMainThread)
        }
        defer { observation.cancel() }
        game.gamePhase = .stoneRemoval
        for index in 0..<50 {
            game.setRemovedStones(removedString: index.isMultiple(of: 2) ? "" : "ec")
        }
        drainScoring(for: game)

        XCTAssertEqual(removalPublications, 50)
        XCTAssertEqual(game.currentPosition.gameScores?.white.prisoners, 1)
        XCTAssertEqual(game.currentPosition.gameScores?.white.total, 12.5)
    }

    /// Under territory rules the Analyze chip's lead counts the selected
    /// position's own stones and prisoners, not the game's.
    @MainActor
    func testAnalysisLeadCountsTheSelectedPositionsStonesAndPrisoners() throws {
        let game = try makeGame(visualStrings: Array(repeating: "-----", count: 5), rules: .territory, komi: 6.5)
        let position = BoardPosition(width: 5, height: 5)
        // Eight black stones and five white ones, as a handicap of three leaves.
        for row in 0..<5 {
            position.board[row][2] = .hasStone(.black)
            position.board[row][3] = .hasStone(.white)
        }
        for row in 0..<3 { position.board[row][0] = .hasStone(.black) }
        position.captures = [.black: 2, .white: 1]
        let estimate = AnalysisEstimate()
        let arrived = expectation(description: "The estimate arrives")
        let observation = estimate.$result.compactMap { $0 }.prefix(1).sink { _ in arrived.fulfill() }
        defer { observation.cancel() }
        estimate.estimate(position, on: nil, estimator: Self.leftThreeColumnsBlack)
        wait(for: [arrived], timeout: 10)
        // Komi 6.5, owners 10 against 15, three more black stones on the
        // board, and Black's one more prisoner: White by 3.5. Counted as
        // area, it would be White by 1.5.
        XCTAssertEqual(estimate.difference(for: position, in: game), 3.5)
    }

    /// A game opened from a list can enter Analyze before its rules arrive,
    /// and an estimate asked for then is counted without komi. The rules
    /// arriving at move zero keep the position the estimate was made of, so
    /// nothing asks again. The lead used to keep the rules it was counted
    /// with; it now counts with the rules as they stand, as the game's own
    /// estimate does.
    @MainActor
    func testAnAnalyzeLeadFollowsRulesThatArriveAfterTheEstimate() throws {
        let board = [
            "b-bw-",
            "b-bw-",
            "b-bw-",
            "--bw-",
            "--bw-"
        ]
        let short = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(1))
        let position = short.currentPosition
        for row in 0..<5 {
            position.board[row][2] = .hasStone(.black)
            position.board[row][3] = .hasStone(.white)
        }
        for row in 0..<3 { position.board[row][0] = .hasStone(.black) }
        XCTAssertNil(short.gameData)

        let estimate = AnalysisEstimate()
        let arrived = expectation(description: "The estimate arrives")
        let observation = estimate.$result.compactMap { $0 }.prefix(1).sink { _ in arrived.fulfill() }
        defer { observation.cancel() }
        estimate.estimate(position, on: nil, estimator: Self.leftThreeColumnsBlack)
        wait(for: [arrived], timeout: 10)
        // No rules yet: owners 15 against 10, counted as area without komi.
        XCTAssertEqual(estimate.difference(for: position, in: short), -5)

        let rules = try makeGame(visualStrings: board, rules: .territory, komi: 6.5)
        short.gameData = rules.gameData
        drainScoring(for: short)
        XCTAssertTrue(short.currentPosition === position, "The rules keep the position that was estimated")
        XCTAssertNotNil(estimate.board(for: position))
        // Komi 6.5, owners 10 against 15, and three more black stones on the
        // board: White by 4.5.
        XCTAssertEqual(estimate.difference(for: position, in: short), 4.5)

        // The game's own estimate of the same ownership counts the same way.
        position.estimatedScores = try XCTUnwrap(estimate.board(for: position)?.estimatedScores)
        XCTAssertEqual(short.estimatedScoreDifference, 4.5)
    }

    /// A settled board with stones of one colour: one living Black group
    /// with two eyes, and White never played. Stone removal proposes nothing,
    /// so the eyes stay Black's: Black by 1.5 under Japanese rules with 0.5
    /// komi, not White by 0.5 with the eyes left to nobody.
    func testStoneRemovalKeepsTheTerritoryOfABoardWithStonesOfOneColour() throws {
        let game = try makeGame(visualStrings: ["b-b", "bbb", "b-b"], rules: .territory, komi: 0.5)
        let proposed = expectation(description: "The proposal arrives")
        var removed: Set<[Int]>?
        let request = game.estimatedRemovedStones(of: game.currentPosition)
            .receive(on: DispatchQueue.main)
            .sink { removed = $0; proposed.fulfill() }
        defer { request.cancel() }
        wait(for: [proposed], timeout: 60)
        XCTAssertEqual(removed, [])

        game.gamePhase = .stoneRemoval
        game.setRemovedStones(removedString: BoardPosition.positionString(fromPoints: try XCTUnwrap(removed)))
        drainScoring(for: game)
        let scores = try XCTUnwrap(game.currentPosition.gameScores)
        XCTAssertEqual(scores.black.total - scores.white.total, 1.5)
    }

    /// Analyze estimates a handicap game's first position before the game's
    /// data arrives. The data puts the two handicap stones on that position in
    /// place. The estimate made without them is not drawn, the screen's key
    /// for the selection changes so it asks again, and the new estimate has
    /// the stones: White by 0.5 under area rules with 0.5 komi and two points
    /// of compensation, not White by 2.5 on an empty board.
    @MainActor
    func testAnAnalyzeEstimateIsMadeAgainWhenTheHandicapStonesArrive() throws {
        var rows = Array(repeating: "---------", count: 9)
        rows[2] = "------b--"
        rows[6] = "--b------"
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: .OGS(1))
        let position = game.currentPosition
        func stones(_ position: BoardPosition) -> Int {
            position.board.joined().filter { if case .hasStone = $0 { return true } else { return false } }.count
        }
        let estimate = AnalysisEstimate()
        let first = expectation(description: "The first estimate arrives")
        let firstObservation = estimate.$result.compactMap { $0 }.prefix(1).sink { _ in first.fulfill() }
        defer { firstObservation.cancel() }
        estimate.estimate(position, on: game.computeQueue)
        wait(for: [first], timeout: 60)
        let selected = AnalysisEstimate.Selection(position)

        let rules = try makeGame(visualStrings: rows, rules: .area, komi: 0.5, handicap: 2)
        game.gameData = rules.gameData
        drainScoring(for: game)
        XCTAssertTrue(game.initialPosition === position, "The stones are put on the same position")
        XCTAssertEqual(stones(position), 2)
        XCTAssertNotEqual(AnalysisEstimate.Selection(position), selected, "The screen asks again")
        XCTAssertNil(estimate.board(for: position), "The empty board's estimate is not drawn")
        XCTAssertNil(estimate.difference(for: position, in: game))

        let again = expectation(description: "The new estimate arrives")
        let againObservation = estimate.$result.dropFirst().compactMap { $0 }.prefix(1).sink { _ in again.fulfill() }
        defer { againObservation.cancel() }
        estimate.estimate(position, on: game.computeQueue)
        wait(for: [again], timeout: 60)
        XCTAssertEqual(estimate.board(for: position).map(stones), 2)
        XCTAssertEqual(estimate.difference(for: position, in: game), 0.5)
    }

    /// When a game is opened at move 0 before its data arrives and the player
    /// requests the game's own score estimate, arriving `gameData` with handicap
    /// stones mutates `initialPosition` in place (`currentPosition === position`).
    /// The stale estimate from before the stones arrived must be cleared, while
    /// re-receiving identical `initialState` keeps an already valid estimate.
    @MainActor
    func testGamesOwnEstimateClearsWhenHandicapStonesArriveInPlace() throws {
        var rows = Array(repeating: "---------", count: 9)
        rows[2] = "------b--"
        rows[6] = "--b------"
        let game = Game(width: 9, height: 9, blackName: "black", whiteName: "white", gameId: .OGS(1))
        let position = game.currentPosition
        let first = expectation(description: "The first estimate arrives")
        let firstObservation = position.estimateTerritory(on: game.computeQueue)
            .receive(on: DispatchQueue.main)
            .sink { estimate in
                position.estimatedScores = estimate
                first.fulfill()
            }
        defer { firstObservation.cancel() }
        wait(for: [first], timeout: 60)
        XCTAssertEqual(game.estimatedScoreDifference, 0)

        let rules = try makeGame(visualStrings: rows, rules: .area, komi: 0.5, handicap: 2, phase: "play")
        game.gameData = rules.gameData
        drainScoring(for: game)
        XCTAssertTrue(game.initialPosition === position)
        XCTAssertTrue(game.currentPosition === position)
        XCTAssertNil(game.currentPosition.estimatedScores)
        XCTAssertNil(game.estimatedScoreDifference)

        let again = expectation(description: "The updated estimate arrives")
        let againObservation = position.estimateTerritory(on: game.computeQueue)
            .receive(on: DispatchQueue.main)
            .sink { estimate in
                position.estimatedScores = estimate
                again.fulfill()
            }
        defer { againObservation.cancel() }
        wait(for: [again], timeout: 60)
        XCTAssertEqual(game.estimatedScoreDifference, 0.5)

        // Re-delivering the same game data must keep the valid move-0 estimate.
        game.gameData = rules.gameData
        drainScoring(for: game)
        XCTAssertNotNil(game.currentPosition.estimatedScores)
        XCTAssertEqual(game.estimatedScoreDifference, 0.5)
    }

    /// Black owns the three columns on the left, White the rest.
    private static let leftThreeColumnsBlack: BoardPosition.TerritoryEstimator = { width, height, data, _ in
        for index in 0..<width * height { data[index] = index % width < 3 ? 1 : -1 }
    }

    private func drainScoring(for game: Game) {
        // All workers have enqueued their main-thread completions before this
        // sentinel. No sleeps or assumptions about the worker's speed.
        game.computeQueue.sync {}
        let drained = expectation(description: "Scoring completions drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }

    private func nativeRows(_ rows: [String]) -> [String] {
        rows.map { $0.replacingOccurrences(of: "X", with: "b").replacingOccurrences(of: "O", with: "w") }
    }

    private func territoryPoints(_ rows: [String], color: Character) -> Set<[Int]> {
        var points = Set<[Int]>()
        for (row, text) in rows.enumerated() {
            for (column, value) in text.enumerated() where value == color {
                points.insert([row, column])
            }
        }
        return points
    }

    private func makeGame(
        visualStrings: [String],
        rules: ScoringRules,
        komi: Double,
        handicap: Int = 0,
        removed: String? = nil,
        // Scoring happens on a finished (or stone-removal) game. Using "finished"
        // also avoids the "play"-phase didSet that asynchronously clears
        // removedStones, which would otherwise race the synchronous assertions.
        phase: String = "finished"
    ) throws -> Game {
        let height = visualStrings.count
        let width = visualStrings[0].count
        var blackPoints = Set<[Int]>()
        var whitePoints = Set<[Int]>()
        for (row, rowString) in visualStrings.enumerated() {
            for (column, character) in rowString.enumerated() {
                switch character {
                case "b":
                    blackPoints.insert([row, column])
                case "w":
                    whitePoints.insert([row, column])
                default:
                    break
                }
            }
        }

        var object: [String: Any] = [
            "allow_ko": false,
            "allow_self_capture": false,
            "allow_superko": true,
            "automatic_stone_removal": false,
            "white_must_pass_last": false,
            "black_player_id": 1,
            "white_player_id": 2,
            "disable_analysis": false,
            "free_handicap_placement": false,
            "width": width,
            "height": height,
            "game_id": 1,
            "game_name": "scoring-test",
            "handicap": handicap,
            "ranked": false,
            "rules": "japanese",
            "initial_player": "black",
            "initial_state": [
                "black": BoardPosition.positionString(fromPoints: blackPoints),
                "white": BoardPosition.positionString(fromPoints: whitePoints)
            ],
            "komi": komi,
            "moves": [[Int]](),
            "players": [
                "black": ["id": 1, "username": "black"],
                "white": ["id": 2, "username": "white"]
            ],
            "time_control": [
                "system": "simple",
                "time_control": "simple",
                "per_move": 86400,
                "speed": "correspondence",
                "pause_on_weekends": false
            ],
            "clock": [
                "black_player_id": 1,
                "white_player_id": 2,
                "current_player": 1,
                "last_move": 0,
                "black_time": ["thinking_time": 86400],
                "white_time": ["thinking_time": 86400]
            ],
            "score_handicap": rules.scoreHandicap,
            "score_passes": true,
            "score_prisoners": rules.scorePrisoners,
            "score_stones": rules.scoreStones,
            "score_territory": rules.scoreTerritory,
            "score_territory_in_seki": false,
            "strict_seki_mode": false,
            "aga_handicap_scoring": rules.agaHandicapScoring,
            "phase": phase
        ]
        if let removed = removed {
            object["removed"] = removed
        }

        let data = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return Game(ogsGame: try decoder.decode(OGSGame.self, from: data))
    }
}
