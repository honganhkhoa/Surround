import XCTest
import UIKit

final class GameDetailClockStateTests: XCTestCase {
    private func game(_ system: TimeControlSystem = .ByoYomi(mainTime: 600, periods: 3, periodTime: 30)) throws -> Game {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "game-27053412", withExtension: "json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var data = try decoder.decode(OGSGame.self, from: Data(contentsOf: url))
        data.phase = .play
        data.outcome = nil
        data.winner = nil
        data.moves = []
        data.pauseControl = nil
        data.timeControl = system.timeControlObject
        data.clock.started = true
        data.clock.expiration = nil
        data.clock.timeUntilExpiration = nil
        data.clock.stoneRemovalExpiration = nil
        data.clock.timeUntilStoneRemovalExpiration = nil
        data.clock.currentPlayerColor = .black
        data.clock.currentPlayerId = data.players.black.id
        data.clock.lastMoveTime = Date().timeIntervalSince1970 * 1_000
        data.clock.blackTime = ThinkingTime(thinkingTime: 272, thinkingTimeLeft: 272,
            periods: 3, periodsLeft: 3, periodTime: 30, periodTimeLeft: 30)
        data.clock.whiteTime = data.clock.blackTime
        let game = Game(ogsGame: data)
        game.clock = data.clock
        return game
    }

    /// v149: Duo Closed landscape's 126 pt column cards keep a detail line
    /// on one line while it fits at the 75% minimum scale; otherwise it takes
    /// a second line, broken at " · " when both parts fit. Only White's card
    /// (komi on its own line) needs the cards to grow; Black's has a spare line.
    func testColumnDetailLinesWrapOnlyWhenTheyDoNotFitAtTheMinimumScale() throws {
        let game = try game()
        let state = GameDetailClockState(game: game, color: .white)
        XCTAssertEqual(state.cardDetail(full: true)?.text, "+ 3× " + timeString(timeLeft: 30))
        XCTAssertTrue(state.showsColumnKomiLine)
        XCTAssertFalse(GameDetailClockState(game: game, color: .black).showsColumnKomiLine)
        #if targetEnvironment(macCatalyst)
        // Catalyst's 9 pt system font is wider. Exercise the same one-line
        // boundary without imposing the Duo's physical width on the Mac.
        let detail = try XCTUnwrap(state.cardDetail(full: true))
        let line = detail.text + " · " + String(localized: "\(state.captures) captures")
        let font = UIFont.systemFont(ofSize: 9, weight: detail.emphasized ? .semibold : .regular)
        let lineWidth = (line as NSString).size(withAttributes: [.font: font]).width
        let horizontalPadding: CGFloat = 20
        let fittingWidth = ceil(lineWidth) + horizontalPadding + 1
        #else
        // On the Duo, the English line must fit the actual 126 pt card.
        let fittingWidth: CGFloat = 126
        #endif
        let english = GameDetailColumnDetailLayouts(game: game, fullCards: true, cardWidth: fittingWidth, scale: 1)
        XCTAssertEqual(english, GameDetailColumnDetailLayouts())
        XCTAssertFalse(english.needsGrowth)
        // A narrower card stands in for a longer translation.
        let narrow = GameDetailColumnDetailLayouts(game: game, fullCards: true, cardWidth: 100, scale: 1)
        XCTAssertEqual(narrow.black, .splitAtSeparator)
        XCTAssertEqual(narrow.white, .splitAtSeparator)
        XCTAssertTrue(narrow.needsGrowth, "White's wrap needs the cards to grow")
        // A finished card has no komi line, so its wrap fits without growth.
        game.gamePhase = .finished
        XCTAssertFalse(GameDetailClockState(game: game, color: .white).showsColumnKomiLine)
        // Scoring has no detail line: its breakdown wraps by itself.
        game.gamePhase = .stoneRemoval
        XCTAssertNil(GameDetailClockState(game: game, color: .white).cardDetail(full: true))
        XCTAssertEqual(GameDetailColumnDetailLayouts(game: game, fullCards: true, cardWidth: 100, scale: 1),
                       GameDetailColumnDetailLayouts())
    }

    func testColumnDetailsReserveTheTurnedCornerBeforeChoosingOneLine() throws {
        let game = try game()
        let state = GameDetailClockState(game: game, color: .white)
        for fullCards in [true, false] {
            let detail = try XCTUnwrap(state.cardDetail(full: fullCards)?.text)
            let captures = String(localized: "\(state.captures) captures")
            let font = UIFont.systemFont(ofSize: (fullCards ? 12 : 11) * 0.75)
            let lineWidth = ((detail + " · " + captures) as NSString)
                .size(withAttributes: [.font: font]).width
            let standardPadding: CGFloat = fullCards ? 20 : 16
            let foldedPadding: CGFloat = fullCards ? 32 : 22
            // Leave two points of spare text width on an ordinary card. The
            // same outer frame cannot fit that line after reserving the fold.
            let cardWidth = ceil(lineWidth) + standardPadding + 2
            let ordinary = GameDetailColumnDetailLayouts(game: game, fullCards: fullCards,
                                                         cardWidth: cardWidth, scale: 1)
            let folded = GameDetailColumnDetailLayouts(game: game, fullCards: fullCards,
                                                       cardWidth: cardWidth, scale: 1,
                                                       horizontalPadding: foldedPadding)
            XCTAssertEqual(ordinary.black, .oneLine)
            XCTAssertEqual(ordinary.white, .oneLine)
            XCTAssertFalse(ordinary.needsGrowth)
            XCTAssertEqual(folded.black, .splitAtSeparator)
            XCTAssertEqual(folded.white, .splitAtSeparator)
            XCTAssertTrue(folded.needsGrowth, "Reserve the extra row before drawing the folded card")
        }
    }

    func testByoYomiUsesCurrentPeriodAndCountsOnlyFollowingPeriods() throws {
        let game = try game()
        game.clock?.blackTime = ThinkingTime(thinkingTimeLeft: 0, periods: 3, periodsLeft: 3,
            periodTime: 30, periodTimeLeft: 21)
        let state = GameDetailClockState(game: game, color: .black)
        XCTAssertTrue(state.canShowTimer)
        XCTAssertTrue(state.running)
        XCTAssertEqual(state.valueClock?.blackTime.thinkingTimeLeft, 21)
        XCTAssertEqual(state.inlineTimeDetail, "+2×")
        XCTAssertTrue(state.timeDetail.contains("2×"))
        XCTAssertFalse(state.suddenDeath)
    }

    func testSuddenDeathAppliesOnlyToFinalPeriodNotFinishedResult() throws {
        let game = try game()
        game.clock?.blackTime = ThinkingTime(thinkingTimeLeft: 0, periods: 1, periodsLeft: 1,
            periodTime: 30, periodTimeLeft: 8)
        var state = GameDetailClockState(game: game, color: .black)
        XCTAssertTrue(state.suddenDeath)
        XCTAssertEqual(state.inlineTimeDetail, "SD")
        XCTAssertTrue(state.accessibilityValue.contains("Sudden death"))
        game.gamePhase = .finished
        state = GameDetailClockState(game: game, color: .black)
        XCTAssertFalse(state.suddenDeath)
        XCTAssertFalse(state.running)
    }

    func testCanadianOvertimeSeparatesBlockTimeFromStonesRemaining() throws {
        let game = try game(.Canadian(mainTime: 600, periodTime: 180, stonesPerPeriod: 10))
        game.clock?.blackTime = ThinkingTime(thinkingTimeLeft: 0, movesLeft: 7, blockTimeLeft: 102)
        let state = GameDetailClockState(game: game, color: .black)
        XCTAssertTrue(state.canShowTimer)
        XCTAssertEqual(state.valueClock?.blackTime.thinkingTimeLeft, 102)
        XCTAssertEqual(state.timeDetail, "7 of 10 stones left")
        XCTAssertEqual(state.inlineTimeDetail, "7 stones")
        XCTAssertTrue(state.accessibilityValue.contains("7 of 10 stones left"))
    }

    func testFischerSimpleAndAbsoluteKeepTimeSystemMetadata() throws {
        for (system, detail) in [
            (TimeControlSystem.Fischer(initialTime: 600, timeIncrement: 30, maxTime: 600), "+ " + timeString(timeLeft: 30)),
            (.Simple(perMove: 30), "per move"),
            (.Absolute(totalTime: 600), "total")
        ] {
            let state = GameDetailClockState(game: try game(system), color: .black)
            XCTAssertTrue(state.canShowTimer)
            XCTAssertEqual(state.timeDetail, detail)
            XCTAssertTrue(state.accessibilityValue.contains(detail))
        }
    }

    func testDaySizedFischerIncrementsStayReadableInEveryClockSize() throws {
        for (increment, detail) in [(86_400, "+ 1d"), (172_800, "+ 2d"), (129_600, "+ 1d 12h")] {
            let state = GameDetailClockState(game: try game(.Fischer(
                initialTime: 259_200, timeIncrement: increment, maxTime: 604_800
            )), color: .black)
            XCTAssertEqual(state.timeDetail, detail)
            XCTAssertEqual(state.fullTimeDetail, detail)
            XCTAssertEqual(state.inlineTimeDetail, detail)
            XCTAssertTrue(state.accessibilityValue.contains(detail))
            XCTAssertEqual(state.valueClock?.blackTime.thinkingTimeLeft, 272,
                           "Formatting an increment must not alter the remaining clock value.")
        }
        let live = GameDetailClockState(game: try game(.Fischer(
            initialTime: 600, timeIncrement: 30, maxTime: 600
        )), color: .white)
        XCTAssertEqual(live.fullTimeDetail, "+ " + timeString(timeLeft: 30) + " per move")
    }

    func testUntimedKeepsCardsWithoutRunningIndicator() throws {
        let state = GameDetailClockState(game: try game(.None), color: .white)
        XCTAssertFalse(state.running)
        XCTAssertFalse(state.canShowTimer)
        XCTAssertEqual(state.unavailableTimeText, "No time limit")
        XCTAssertTrue(state.accessibilityValue.contains("komi"))
    }

    func testMissingClockFieldsProducePlaceholderRatherThanUnsafeTimer() throws {
        let game = try game()
        game.clock?.blackTime = ThinkingTime(thinkingTimeLeft: 0)
        let state = GameDetailClockState(game: game, color: .black)
        XCTAssertFalse(state.canShowTimer)
        XCTAssertEqual(state.unavailableTimeText, "—")
    }

    func testPreStartWithoutDeadlineUsesInertStartingValues() throws {
        let game = try game()
        game.clock?.started = false
        game.clock?.blackTime = ThinkingTime()
        let state = GameDetailClockState(game: game, color: .black)
        XCTAssertTrue(state.canShowTimer)
        XCTAssertFalse(state.running)
        XCTAssertFalse(state.firstMoveDeadline)
        XCTAssertEqual(state.valueClock?.blackTime.thinkingTimeLeft, 600)
        XCTAssertEqual(state.valueClock?.currentPlayerColor, .white)
        XCTAssertEqual(state.fullTimeDetail, state.timeDetail)
        XCTAssertTrue(state.fullTimeDetail.contains("3×"), "An unstarted clock still explains its starting overtime periods.")
        XCTAssertTrue(state.accessibilityValue.contains("Clock not started"))
        XCTAssertFalse(try XCTUnwrap(game.clock).started, "Displaying a starting value must not start the model clock.")
        XCTAssertNil(game.clock?.blackTime.thinkingTimeLeft)
    }

    func testPreStartKeepsEachTimeSystemsStartingMetadata() throws {
        let systems: [(TimeControlSystem, String)] = [
            (.Fischer(initialTime: 600, timeIncrement: 30, maxTime: 600), "+ " + timeString(timeLeft: 30) + " per move"),
            (.Canadian(mainTime: 600, periodTime: 180, stonesPerPeriod: 10), "+ " + timeString(timeLeft: 180) + " for 10 stones"),
            (.Simple(perMove: 30), "per move"),
            (.Absolute(totalTime: 600), "total")
        ]
        for (system, expectedDetail) in systems {
            let game = try game(system)
            game.clock?.started = false
            game.clock?.blackTime = ThinkingTime()
            game.clock?.whiteTime = ThinkingTime()
            for color in [StoneColor.black, .white] {
                let state = GameDetailClockState(game: game, color: color)
                XCTAssertTrue(state.canShowTimer)
                XCTAssertFalse(state.running)
                XCTAssertEqual(state.fullTimeDetail, expectedDetail)
            }
            XCTAssertNil(game.clock?.blackTime.thinkingTimeLeft)
            XCTAssertNil(game.clock?.whiteTime.thinkingTimeLeft)
        }
    }

    func testFirstMoveDeadlineHasMetadataOnlyForPlayerToMove() throws {
        let game = try game()
        game.clock?.started = false
        game.clock?.timeUntilExpiration = 45
        let black = GameDetailClockState(game: game, color: .black)
        let white = GameDetailClockState(game: game, color: .white)
        XCTAssertTrue(black.running)
        XCTAssertEqual(black.inlineTimeDetail, "first move")
        XCTAssertEqual(black.chipTimeLeft, 45)
        XCTAssertNil(white.chipTimeLeft)
        XCTAssertTrue(black.accessibilityValue.contains("first move"))
        XCTAssertFalse(white.running)
        XCTAssertEqual(white.inlineTimeDetail, "")
        XCTAssertTrue(white.accessibilityValue.contains("Waiting"))
    }

    func testPauseKeepsTimeButRetiresGlowAndExplainsReason() throws {
        let game = try game(.Fischer(initialTime: 259200, timeIncrement: 86400, maxTime: 604800))
        game.pauseControl = try JSONDecoder().decode(OGSPauseControl.self, from: Data(#"{"weekend":true}"#.utf8))
        let state = GameDetailClockState(game: game, color: .black)
        XCTAssertTrue(state.paused)
        XCTAssertFalse(state.running)
        XCTAssertEqual(state.pauseReason, "Weekend")
        XCTAssertTrue(state.accessibilityValue.contains("Weekend"))
    }

    func testPausedClockKeepsTheTurnBadgeOnTheSideToMove() throws {
        // Clock table states 5 and 10 (rule 18): the badge stays on the side
        // to move while paused; the clock does not run, so no glow.
        let game = try game(.Fischer(initialTime: 259200, timeIncrement: 86400, maxTime: 604800))
        game.pauseControl = try JSONDecoder().decode(OGSPauseControl.self, from: Data(#"{"weekend":true}"#.utf8))
        let service = OGSService(previewState: .init(user: game.blackPlayer, isLoggedIn: true))
        game.ogs = service
        let black = GameDetailClockState(game: game, color: .black)
        let white = GameDetailClockState(game: game, color: .white)
        XCTAssertEqual(black.badgeTitle(), "Your move")
        XCTAssertEqual(black.badgeTitle(narrow: true), "To move")
        XCTAssertEqual(white.badgeTitle(), "")
        XCTAssertFalse(black.running)
        XCTAssertTrue(black.accessibilityValue.hasPrefix("Your move"))
        XCTAssertTrue(black.accessibilityValue.contains("Weekend"))
        game.clock?.currentPlayerColor = .white
        game.clock?.currentPlayerId = game.whitePlayer?.id ?? 0
        XCTAssertEqual(GameDetailClockState(game: game, color: .white).badgeTitle(), "Their move")
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).badgeTitle(), "")
        XCTAssertFalse(GameDetailClockState(game: game, color: .white).running)
    }

    func testSingleTitleChipShowsTheViewerOrTheWinnerWhenNoOneIsToMove() throws {
        // Rule 14: with no one to move, the single title chip is the
        // viewer's own; spectators see the winner's, Black's without one.
        let game = try game()
        game.clock?.currentPlayerColor = .black
        XCTAssertEqual(GameDetailClockState.singleChipColor(game: game, clock: nil), .black)
        game.gamePhase = .finished
        game.gameData?.outcome = "resignation"
        game.gameData?.winner = game.whitePlayer?.id
        XCTAssertEqual(GameDetailClockState.singleChipColor(game: game, clock: nil), .white, "Spectator: the winner")
        let service = OGSService(previewState: .init(user: game.blackPlayer, isLoggedIn: true))
        game.ogs = service
        XCTAssertEqual(GameDetailClockState.singleChipColor(game: game, clock: nil), .black, "The viewer's own result")
        game.gameData?.winner = 0
        game.ogs = nil
        XCTAssertEqual(GameDetailClockState.singleChipColor(game: game, clock: nil), .black, "No winner: Black")
    }

    func testDisconnectionDeadlineReplacesGameClockAndGlow() throws {
        let game = try game()
        game.clock?.blackTimeUntilAutoResign = 291
        let state = GameDetailClockState(game: game, color: .black)
        XCTAssertEqual(state.autoResign, 291)
        XCTAssertFalse(state.running)
        XCTAssertTrue(state.accessibilityValue.contains("Disconnected"))
        XCTAssertTrue(state.accessibilityValue.contains(timeString(timeLeft: 291)))
    }

    func testScoringUsesCurrentScoreAndAcceptedRemovalSet() throws {
        let game = try game()
        game.autoScoringDone = true
        game.gamePhase = .stoneRemoval
        game.currentPosition.removedStones = [[0, 0]]
        game.removedStonesAccepted[.black] = [[0, 0]]
        game.removedStonesAccepted[.white] = []
        game.currentPosition.gameScores = scores(black: 60, white: 56.5)
        let black = GameDetailClockState(game: game, color: .black)
        let white = GameDetailClockState(game: game, color: .white)
        XCTAssertTrue(black.isScoring)
        XCTAssertFalse(black.running)
        XCTAssertTrue(black.accepted)
        XCTAssertFalse(white.accepted)
        XCTAssertEqual(white.score?.total, 56.5)
        game.currentPosition.removedStones = []
        XCTAssertFalse(GameDetailClockState(game: game, color: .black).accepted)
    }

    func testScoringDeadlineUsesLegacyFallbackOnlyUntilPlayResumesOrTheGameEnds() throws {
        let game = try game()
        let black = GameDetailClockState(game: game, color: .black)
        game.autoScoringDone = true
        game.gamePhase = .stoneRemoval
        game.removedStonesAccepted = [:]
        XCTAssertNil(black.chipTimeLeft, "A player clock is not a scoring deadline.")
        game.clock?.timeUntilExpiration = 48
        XCTAssertEqual(black.scoringTimeLeft, 48)
        XCTAssertEqual(black.chipTimeLeft, 48)
        XCTAssertTrue(black.accessibilityValue.contains(timeString(timeLeft: 48)))
        game.clock?.timeUntilExpiration = -1
        XCTAssertEqual(black.chipTimeLeft, 0)
        XCTAssertFalse(black.chipTimeTicks)

        game.gamePhase = .play
        XCTAssertNil(black.scoringTimeLeft)
        XCTAssertEqual(black.chipTimeLeft, 272)
        game.gamePhase = .finished
        XCTAssertNil(black.chipTimeLeft)
    }

    func testPointResultUsesServerFinalScoreRatherThanEstimate() throws {
        let game = try game()
        game.gameData?.phase = .finished
        game.gameData?.winner = game.blackPlayer?.id
        game.gameData?.outcome = "6.5 points"
        game.gameData?.score = scores(black: 63, white: 56.5)
        game.currentPosition.gameScores = scores(black: 90, white: 20)
        let black = GameDetailClockState(game: game, color: .black)
        let white = GameDetailClockState(game: game, color: .white)
        XCTAssertEqual(black.resultTitle, "Won")
        XCTAssertEqual(black.resultDetail, "63 points")
        XCTAssertEqual(white.resultTitle, "Lost")
        XCTAssertEqual(white.resultDetail, "56.5 points")
    }

    func testCanceledAndAnnulledOverrideServerWinner() throws {
        let game = try game()
        game.gameData?.phase = .finished
        game.gameData?.winner = game.blackPlayer?.id
        game.gameData?.outcome = "Cancellation"
        game.currentPosition.lastMoveNumber = 2
        for color in [StoneColor.black, .white] {
            let state = GameDetailClockState(game: game, color: color)
            XCTAssertEqual(state.resultTitle, "Canceled")
            XCTAssertEqual(state.resultDetail, "before move 3")
            XCTAssertTrue(state.accessibilityValue.contains("before move 3"))
        }
        game.historyAnnulled = true
        for color in [StoneColor.black, .white] {
            let state = GameDetailClockState(game: game, color: color)
            XCTAssertEqual(state.resultTitle, "Annulled")
            XCTAssertEqual(state.resultDetail, "no winner")
        }
    }

    func testDrawResignationAndTimeoutTitles() throws {
        let game = try game()
        game.gameData?.phase = .finished
        game.gameData?.winner = 0
        game.gameData?.outcome = "0 points"
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).resultTitle, "Draw")
        game.gameData?.winner = game.blackPlayer?.id
        game.gameData?.outcome = "Resignation"
        XCTAssertEqual(GameDetailClockState(game: game, color: .white).resultTitle, "Resigned")
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).resultDetail, "by resignation")
        game.gameData?.outcome = "Timeout"
        XCTAssertEqual(GameDetailClockState(game: game, color: .white).resultTitle, "Out of time")
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).resultDetail, "on time")
    }

    func testDisconnectedDisplaySnapshotStaysFrozenWithoutChangingSharedClock() throws {
        let game = try game()
        let snapshot = try XCTUnwrap(game.clock)
        game.clock?.blackTime.thinkingTimeLeft = 100
        let frozen = GameDetailClockState(game: game, color: .black,
            clockOverride: snapshot, isConnected: false)
        XCTAssertEqual(frozen.valueClock?.blackTime.thinkingTimeLeft, 272)
        XCTAssertFalse(frozen.running)
        XCTAssertEqual(game.clock?.blackTime.thinkingTimeLeft, 100)
        let reconnected = GameDetailClockState(game: game, color: .black)
        XCTAssertEqual(reconnected.valueClock?.blackTime.thinkingTimeLeft, 100)
        XCTAssertTrue(reconnected.running)
    }

    func testFestivalDeckHighlightFollowsTheRunningTurnAcrossClockSizes() throws {
        let game = try game()
        let black = GameDetailClockState(game: game, color: .black)
        let white = GameDetailClockState(game: game, color: .white)
        XCTAssertEqual(FestivalDeckClockHighlight(state: black, showsBadge: true), .badge)
        XCTAssertEqual(FestivalDeckClockHighlight(state: black, showsBadge: false), .rim)
        XCTAssertEqual(FestivalDeckClockHighlight(state: white, showsBadge: false), .none)

        let service = OGSService(previewState: .init(user: game.blackPlayer, isLoggedIn: true))
        game.ogs = service
        XCTAssertEqual(FestivalDeckClockHighlight(state: black, showsBadge: true), .badge)
        game.clock?.currentPlayerColor = .white
        game.clock?.currentPlayerId = game.whitePlayer?.id ?? 0
        XCTAssertEqual(FestivalDeckClockHighlight(state: black, showsBadge: true), .none)
        XCTAssertEqual(FestivalDeckClockHighlight(state: white, showsBadge: true), .badge)
        XCTAssertEqual(FestivalDeckClockHighlight(state: white, showsBadge: false), .rim)

        game.pauseControl = try JSONDecoder().decode(OGSPauseControl.self, from: Data(#"{"weekend":true}"#.utf8))
        XCTAssertFalse(white.badgeTitle().isEmpty)
        XCTAssertEqual(FestivalDeckClockHighlight(state: white, showsBadge: true), .none)
    }

    func testFestivalDeckLeavesEstimatesAndUndoBadgesUnlit() throws {
        let game = try game()
        let black = GameDetailClockState(game: game, color: .black)
        game.gameData?.komi = 6.5
        setEstimate(game, black: 12, white: 5)
        XCTAssertTrue(black.showsEstimateBadge)
        XCTAssertEqual(FestivalDeckClockHighlight(state: black, showsBadge: true), .rim)
        setEstimate(game, black: 8, white: 5)
        XCTAssertTrue(black.badgeTitle().isEmpty)
        XCTAssertEqual(FestivalDeckClockHighlight(state: black, showsBadge: true), .rim)

        game.currentPosition.estimatedScores = nil
        game.undoRequest = OGSUndoRequest(moveNumber: game.currentPosition.lastMoveNumber,
                                          requestedBy: game.blackPlayer?.id)
        XCTAssertTrue(black.ownsUndoRequest)
        XCTAssertEqual(FestivalDeckClockHighlight(state: black, showsBadge: true), .rim)
        game.undoRequest = nil
        XCTAssertEqual(FestivalDeckClockHighlight(state: black, showsBadge: true), .badge)
    }

    func testFestivalDeckWarningTakesPrecedenceOnlyWhileRunning() throws {
        let game = try game()
        game.clock?.blackTime = ThinkingTime(thinkingTimeLeft: 0, periods: 1, periodsLeft: 1,
            periodTime: 30, periodTimeLeft: 8)
        let black = GameDetailClockState(game: game, color: .black)
        let frozen = GameDetailClockState(game: game, color: .black, clockOverride: game.clock, isConnected: false)
        for showsBadge in [true, false] {
            XCTAssertEqual(FestivalDeckClockHighlight(state: black, showsBadge: showsBadge), .warning)
            XCTAssertEqual(FestivalDeckClockHighlight(state: frozen, showsBadge: showsBadge), .none)
        }
    }

    func testTurnBadgeBelongsOnlyToPlayerToMoveAndUsesPerspective() throws {
        let game = try game()
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).badgeTitle(), "To move")
        XCTAssertEqual(GameDetailClockState(game: game, color: .white).badgeTitle(), "")
        let service = OGSService(previewState: .init(user: game.blackPlayer, isLoggedIn: true))
        game.ogs = service
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).badgeTitle(), "Your move")
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).badgeTitle(narrow: true), "To move")
        game.clock?.currentPlayerColor = .white
        game.clock?.currentPlayerId = game.whitePlayer?.id ?? 0
        XCTAssertEqual(GameDetailClockState(game: game, color: .white).badgeTitle(), "Their move")
    }

    func testPassedBadgeStaysOnPasserWhileTurnBadgeMovesToOpponent() throws {
        let game = try game()
        try game.makeMove(move: .pass)
        game.clock?.currentPlayerColor = .white
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).badgeTitle(), "Passed")
        XCTAssertEqual(GameDetailClockState(game: game, color: .white).badgeTitle(), "To move")
        game.gamePhase = .stoneRemoval
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).badgeTitle(), "")
    }

    func testRengoBadgeNamesTeammateInsteadOfClaimingUsersTurn() throws {
        let game = try game()
        let black = try XCTUnwrap(game.blackPlayer)
        let white = try XCTUnwrap(game.whitePlayer)
        let teammate = OGSUser(username: "Teammate", id: 999_999)
        let service = OGSService(previewState: .init(user: black, isLoggedIn: true))
        game.gameData?.rengo = true
        game.gameData?.rengoTeams = .init(black: [black, teammate], white: [white])
        game.ogs = service
        game.clock?.currentPlayerColor = .black
        game.clock?.currentPlayerId = teammate.id
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).badgeTitle(), "Teammate")
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).badgeTitle(narrow: true), "Teammate")
    }

    func testUndoBadgeAndActionsFollowRequesterRatherThanCurrentTurn() throws {
        let game = try game()
        let service = OGSService(previewState: .init(user: game.blackPlayer, isLoggedIn: true))
        game.ogs = service
        game.undoRequest = OGSUndoRequest(moveNumber: game.currentPosition.lastMoveNumber,
                                          requestedBy: game.whitePlayer?.id)
        let opponent = GameDetailClockState(game: game, color: .white)
        XCTAssertEqual(opponent.badgeTitle(), "Undo?")
        XCTAssertTrue(opponent.canAnswerUndo)
        XCTAssertFalse(GameDetailClockState(game: game, color: .black).ownsUndoRequest)

        game.undoRequest = OGSUndoRequest(moveNumber: game.currentPosition.lastMoveNumber,
                                          requestedBy: game.blackPlayer?.id)
        let own = GameDetailClockState(game: game, color: .black)
        XCTAssertEqual(own.badgeTitle(), "Undo asked")
        XCTAssertTrue(own.canWithdrawUndo)
        XCTAssertFalse(own.canAnswerUndo)

        game.undoRequest = OGSUndoRequest(moveNumber: game.currentPosition.lastMoveNumber - 1,
                                          requestedBy: game.blackPlayer?.id)
        XCTAssertFalse(GameDetailClockState(game: game, color: .black).ownsUndoRequest)
    }

    func testReconnectBadgeReplacesTurnOnlyOnFrozenActiveClock() throws {
        let game = try game()
        let snapshot = try XCTUnwrap(game.clock)
        let black = GameDetailClockState(game: game, color: .black,
                                         clockOverride: snapshot, isConnected: false)
        let white = GameDetailClockState(game: game, color: .white,
                                         clockOverride: snapshot, isConnected: false)
        XCTAssertEqual(black.badgeTitle(), "Reconnecting…")
        XCTAssertTrue(black.accessibilityValue.contains("Reconnecting"))
        XCTAssertEqual(white.badgeTitle(), "")
        XCTAssertFalse(black.running)
    }

    /// Before the app's first connection (launch, sign-in) there is nothing
    /// to reconnect, so the badge reads "Connecting…", as the window's other
    /// carriers do.
    func testFirstConnectionBadgeReadsConnecting() throws {
        let game = try game()
        let snapshot = try XCTUnwrap(game.clock)
        let black = GameDetailClockState(game: game, color: .black, clockOverride: snapshot,
                                         isConnected: false, recoversConnection: false)
        XCTAssertEqual(black.badgeTitle(), "Connecting…")
        XCTAssertTrue(black.accessibilityValue.contains("Connecting"))
    }

    /// Once the window has connected, a lost connection reads Reconnecting…,
    /// also while Retry or a returning network makes a fresh attempt, which
    /// the socket calls connecting. Connecting… is only for the window's
    /// first connection. The badge never says Can’t reach OGS.
    func testTheBadgeReadsReconnectingOnceTheWindowHasConnected() throws {
        let rule = GameDetailClockState.recoversConnection(hasConnected:socket:)
        XCTAssertTrue(rule(false, .reconnecting), "The socket recovers a connection it had")
        XCTAssertTrue(rule(true, .connecting), "Retry or a returning network, after the first connection")
        XCTAssertTrue(rule(true, .disconnected))
        XCTAssertFalse(rule(false, .connecting), "The window's first connection")
        XCTAssertFalse(rule(false, .disconnected))

        let game = try game()
        let snapshot = try XCTUnwrap(game.clock)
        for (hasConnected, socket, title) in [(true, OGSWebsocketStatus.connecting, "Reconnecting…"),
                                              (false, .connecting, "Connecting…"),
                                              (false, .reconnecting, "Reconnecting…")] {
            let state = GameDetailClockState(game: game, color: .black, clockOverride: snapshot, isConnected: false,
                                             recoversConnection: rule(hasConnected, socket))
            XCTAssertEqual(state.badgeTitle(), title, "\(hasConnected) \(socket)")
            XCTAssertTrue(state.accessibilityValue.hasPrefix(title), state.accessibilityValue)
            XCTAssertFalse(state.accessibilityValue.contains("Can’t reach OGS"))
        }
    }

    /// With no clock in play (stone removal, after the game), the one clock
    /// that carries the window's status in Chat or Analyze says it in the
    /// badge's place, which is otherwise empty there, and VoiceOver hears it
    /// in the clock's value. The other clock says nothing.
    func testWithNoClockInPlayTheClockThatCarriesTheStatusSaysIt() throws {
        let game = try game()
        for phase in [OGSGamePhase.stoneRemoval, .finished] {
            game.gamePhase = phase
            let carrying = GameDetailClockState(game: game, color: .white, isConnected: false,
                                                carriesConnectionStatus: true)
            let other = GameDetailClockState(game: game, color: .black, isConnected: false)
            XCTAssertFalse(carrying.reconnecting, "No clock is in play: \(phase)")
            XCTAssertTrue(carrying.showsConnectionMark)
            XCTAssertEqual(carrying.badgeTitle(), "Reconnecting…", "\(phase)")
            XCTAssertTrue(carrying.accessibilityValue.hasPrefix("Reconnecting…"), carrying.accessibilityValue)
            XCTAssertFalse(other.showsConnectionMark)
            XCTAssertEqual(other.badgeTitle(), "", "\(phase)")
            XCTAssertFalse(other.accessibilityValue.contains("Reconnecting"), other.accessibilityValue)

            let firstConnection = GameDetailClockState(game: game, color: .white, isConnected: false,
                                                       recoversConnection: false, carriesConnectionStatus: true)
            XCTAssertEqual(firstConnection.badgeTitle(), "Connecting…", "\(phase)")
        }
    }

    /// The title slot's capsule says what every carrier of the window's
    /// status says: Connecting… before the window's first connection, while
    /// its socket is on its first attempt, then Reconnecting…, and Can’t
    /// reach OGS once the window gives up waiting. Never Connected.
    func testTheTitleCapsuleSaysConnectingBeforeTheFirstConnection() {
        typealias Status = ConnectionStatusModel.Status
        XCTAssertEqual(Status.reconnecting.gameCapsuleWords(hasConnected: false, socket: .connecting), .connecting)
        XCTAssertEqual(Status.reconnecting.gameCapsuleWords(hasConnected: false, socket: .reconnecting), .reconnecting,
                       "A failed first attempt reconnects, as the clocks say.")
        XCTAssertEqual(Status.reconnecting.gameCapsuleWords(hasConnected: true, socket: .connecting), .reconnecting)
        for hasConnected in [false, true] {
            for reason in [ConnectionStatusModel.UnreachableReason.noNetwork, .timedOut] {
                XCTAssertEqual(Status.unreachable(reason).gameCapsuleWords(hasConnected: hasConnected,
                                                                           socket: .reconnecting), .unreachable)
            }
            XCTAssertNil(Status.connected.gameCapsuleWords(hasConnected: hasConnected, socket: .connected),
                         "The slot goes back to what it held.")
            XCTAssertNil(Status.hidden.gameCapsuleWords(hasConnected: hasConnected, socket: .connected))
        }
        XCTAssertEqual(ActivityBarWords.status(.connecting), "Connecting…")
        XCTAssertEqual(ActivityBarWords.status(.reconnecting), "Reconnecting…")
        XCTAssertEqual(ActivityBarWords.status(.unreachable), "Can’t reach OGS")
    }

    /// The relabelled main action says what the clocks and the capsule say:
    /// Connecting… before the window's first connection, while its socket is
    /// on its first attempt, then Reconnecting…, also once the window can't
    /// reach OGS, whose words it never says. Only where the game relabels it.
    func testTheRelabelledActionSaysConnectingBeforeTheFirstConnection() {
        typealias Status = ConnectionStatusModel.Status
        typealias Action = GameConnectionPlacement.Action
        let relabelled = Action.relabelled
        XCTAssertEqual(relabelled.relabel(Status.reconnecting.gameActionWords(hasConnected: false, socket: .connecting)),
                       .connecting)
        XCTAssertEqual(relabelled.relabel(Status.reconnecting.gameActionWords(hasConnected: false, socket: .reconnecting)),
                       .reconnecting, "A failed first attempt reconnects, as the clocks say.")
        XCTAssertEqual(relabelled.relabel(Status.reconnecting.gameActionWords(hasConnected: true, socket: .connecting)),
                       .reconnecting)
        for reason in [ConnectionStatusModel.UnreachableReason.noNetwork, .timedOut] {
            XCTAssertEqual(relabelled.relabel(Status.unreachable(reason).gameActionWords(hasConnected: false,
                                                                                         socket: .connecting)),
                           .connecting, "No network at a first launch: the clocks' word")
            XCTAssertEqual(relabelled.relabel(Status.unreachable(reason).gameActionWords(hasConnected: true,
                                                                                         socket: .reconnecting)),
                           .reconnecting, "Never Can’t reach OGS")
        }
        for status in [Status.connected, .hidden] {
            XCTAssertNil(relabelled.relabel(status.gameActionWords(hasConnected: true, socket: .connected)),
                         "The action reads its name again.")
        }
        for action in [Action.disabled, .none] {
            XCTAssertNil(action.relabel(Status.reconnecting.gameActionWords(hasConnected: false, socket: .connecting)),
                         "\(action): the game doesn't relabel it")
        }
    }

    /// The VoiceOver value of every action that needs the connection says
    /// the same words while the status shows, wherever the user plays.
    func testTheActionsVoiceOverValueSaysConnectingBeforeTheFirstConnection() {
        typealias Status = ConnectionStatusModel.Status
        typealias Action = GameConnectionPlacement.Action
        for action in [Action.disabled, .relabelled] {
            XCTAssertEqual(action.value(Status.reconnecting.gameActionWords(hasConnected: false, socket: .connecting)),
                           .connecting, "\(action)")
            XCTAssertEqual(action.value(Status.reconnecting.gameActionWords(hasConnected: false, socket: .reconnecting)),
                           .reconnecting, "\(action)")
            XCTAssertEqual(action.value(Status.reconnecting.gameActionWords(hasConnected: true, socket: .connecting)),
                           .reconnecting, "\(action)")
            XCTAssertEqual(action.value(Status.unreachable(.timedOut).gameActionWords(hasConnected: true,
                                                                                      socket: .reconnecting)),
                           .reconnecting, "\(action): never Can’t reach OGS")
            XCTAssertNil(action.value(Status.connected.gameActionWords(hasConnected: true, socket: .connected)),
                         "\(action): no value once the outage ends")
        }
        XCTAssertNil(Action.none.value(Status.reconnecting.gameActionWords(hasConnected: false, socket: .connecting)),
                     "The user doesn't play, so no such action shows.")
    }

    /// OGS sends a disconnection deadline only as an `auto_resign` event, so
    /// the next clock or gamedata payload must keep it until
    /// `clear_auto_resign`. A finished game drops it.
    func testAutoResignDeadlineSurvivesClockAndGamedataReplacement() throws {
        let game = try game()
        var data = try XCTUnwrap(game.gameData)
        game.gameData = data
        let whiteID = data.players.white.id
        let deadline = Date().timeIntervalSince1970 * 1_000 + 120_000
        game.setAutoResign(playerId: whiteID, time: deadline)
        XCTAssertEqual(game.clock?.autoResignTime[.white], deadline)

        var replacement = data.clock
        replacement.keepAutoResign(from: game.clock)
        game.clock = replacement
        XCTAssertEqual(game.clock?.autoResignTime[.white], deadline, "A replacement clock keeps the deadline")

        game.gameData = data
        XCTAssertEqual(game.clock?.autoResignTime[.white], deadline, "A gamedata update keeps the deadline")
        game.clock?.calculateTimeLeft(with: data.timeControl.system, pauseControl: nil)
        XCTAssertNotNil(GameDetailClockState(game: game, color: .white).autoResign)

        game.clearAutoResign(playerId: whiteID)
        XCTAssertNil(game.clock?.autoResignTime[.white])

        game.setAutoResign(playerId: whiteID, time: deadline)
        data.phase = .finished
        game.gameData = data
        XCTAssertNil(game.clock?.autoResignTime[.white], "A finished game drops the deadline")
    }

    func testWhiteEstimateLeadIncludesKomiAndKeepsClockAndScore() throws {
        let game = try game()
        game.gameData?.komi = 6.5
        game.currentPosition.gameScores = scores(black: 60, white: 56.5)
        setEstimate(game, black: 8, white: 5)
        let black = GameDetailClockState(game: game, color: .black)
        let white = GameDetailClockState(game: game, color: .white)

        XCTAssertEqual(white.estimatedLead, 3.5)
        XCTAssertEqual(white.badgeTitle(), "+3.5")
        XCTAssertEqual(white.badgeTitle(narrow: true), "+3.5")
        XCTAssertTrue(white.showsEstimateBadge)
        XCTAssertTrue(white.accessibilityValue.contains("estimate: ahead by 3.5"))
        XCTAssertEqual(black.badgeTitle(), "", "The running side keeps its glow instead of a turn badge")
        XCTAssertFalse(black.showsEstimateBadge)
        XCTAssertTrue(black.running)
        XCTAssertFalse(white.running)
        XCTAssertFalse(black.isScoring)
        XCTAssertTrue(black.canShowTimer)
        XCTAssertEqual(black.valueClock?.blackTime.thinkingTimeLeft, 272)
        XCTAssertEqual(white.valueClock?.whiteTime.thinkingTimeLeft, 272)
        XCTAssertEqual(black.score?.total, 60)
        XCTAssertEqual(white.score?.total, 56.5)
    }

    func testBlackEstimateLeadClearsBackToTheTurnBadge() throws {
        let game = try game()
        game.gameData?.komi = 6.5
        setEstimate(game, black: 12, white: 5)
        let black = GameDetailClockState(game: game, color: .black)
        let white = GameDetailClockState(game: game, color: .white)
        XCTAssertEqual(black.estimatedLead, 0.5)
        XCTAssertEqual(black.badgeTitle(), "+0.5")
        XCTAssertTrue(black.accessibilityValue.contains("estimate: ahead by 0.5"))
        XCTAssertEqual(white.badgeTitle(), "")

        game.currentPosition.estimatedScores = nil
        XCTAssertNil(black.estimatedLead)
        XCTAssertFalse(black.showsEstimateBadge)
        XCTAssertEqual(black.badgeTitle(), "To move")
        XCTAssertEqual(white.badgeTitle(), "")
        XCTAssertFalse(black.accessibilityValue.contains("estimate:"))
    }

    func testEvenEstimateAppearsOnBothClocksWithoutChangingTheRunningSide() throws {
        let game = try game()
        game.gameData?.komi = 3
        setEstimate(game, black: 8, white: 5)
        for color in [StoneColor.black, .white] {
            let state = GameDetailClockState(game: game, color: color)
            XCTAssertEqual(state.estimatedLead, 0)
            XCTAssertTrue(state.showsEstimateBadge)
            XCTAssertEqual(state.badgeTitle(), "Even")
            XCTAssertEqual(state.badgeTitle(narrow: true), "Even")
            XCTAssertTrue(state.accessibilityValue.contains("estimate: even"))
            XCTAssertEqual(state.running, color == .black)
        }
    }

    func testEstimateOutranksPassedOnlyOnTheLeadingClock() throws {
        let game = try game()
        game.gameData?.komi = 6.5
        try game.makeMove(move: .pass)
        game.clock?.currentPlayerColor = .white
        setEstimate(game, black: 12, white: 5)
        let black = GameDetailClockState(game: game, color: .black)
        let white = GameDetailClockState(game: game, color: .white)
        XCTAssertTrue(black.passed)
        XCTAssertEqual(black.badgeTitle(), "+0.5")
        XCTAssertEqual(white.badgeTitle(), "")

        setEstimate(game, black: 8, white: 5)
        XCTAssertEqual(black.badgeTitle(), "Passed")
        XCTAssertFalse(black.showsEstimateBadge)
        XCTAssertEqual(white.badgeTitle(), "+3.5")
    }

    func testUndoAndReconnectBadgesTakePrecedenceOverEstimateLead() throws {
        let game = try game()
        game.gameData?.komi = 6.5
        let service = OGSService(previewState: .init(user: game.blackPlayer, isLoggedIn: true))
        game.ogs = service
        setEstimate(game, black: 8, white: 5)
        game.undoRequest = OGSUndoRequest(moveNumber: game.currentPosition.lastMoveNumber,
                                          requestedBy: game.whitePlayer?.id)
        let white = GameDetailClockState(game: game, color: .white)
        XCTAssertEqual(white.badgeTitle(), "Undo?")
        XCTAssertTrue(white.canAnswerUndo)
        XCTAssertFalse(white.showsEstimateBadge)

        game.clock?.currentPlayerColor = .white
        let reconnecting = GameDetailClockState(game: game, color: .white,
                                                clockOverride: game.clock, isConnected: false)
        XCTAssertEqual(reconnecting.badgeTitle(), "Reconnecting…")
        XCTAssertFalse(reconnecting.showsEstimateBadge)
        XCTAssertFalse(reconnecting.running)
        game.undoRequest = nil
        XCTAssertEqual(white.badgeTitle(), "+3.5", "The estimate returns when the higher-priority status clears")
        XCTAssertTrue(white.showsEstimateBadge)
    }

    func testEstimateNeverReplacesStoneRemovalOrFinishedResults() throws {
        let game = try game()
        game.autoScoringDone = true
        game.gamePhase = .stoneRemoval
        game.currentPosition.gameScores = scores(black: 60, white: 56.5)
        setEstimate(game, black: 0, white: 10)
        for color in [StoneColor.black, .white] {
            let state = GameDetailClockState(game: game, color: color)
            XCTAssertNil(state.estimatedLead)
            XCTAssertFalse(state.showsEstimateBadge)
            XCTAssertEqual(state.badgeTitle(), "")
            XCTAssertFalse(state.accessibilityValue.contains("estimate:"))
        }
        XCTAssertEqual(GameDetailClockState(game: game, color: .black).score?.total, 60)

        game.gameData?.phase = .finished
        game.gameData?.winner = game.blackPlayer?.id
        game.gameData?.outcome = "6.5 points"
        game.gameData?.score = scores(black: 63, white: 56.5)
        setEstimate(game, black: 0, white: 10)
        let white = GameDetailClockState(game: game, color: .white)
        XCTAssertNil(white.estimatedLead)
        XCTAssertFalse(white.showsEstimateBadge)
        XCTAssertEqual(white.badgeTitle(), "")
        XCTAssertEqual(white.resultTitle, "Lost")
        XCTAssertEqual(white.resultDetail, "56.5 points")
    }

    func testSingleTitleChipSelectsEstimateLeaderAndUsesViewerFallbackForTie() throws {
        let game = try game()
        game.gameData?.komi = 6.5
        setEstimate(game, black: 8, white: 5)
        XCTAssertEqual(GameDetailClockState.singleChipColor(game: game, clock: nil), .white,
                       "The leader appears even when Black is to move")
        game.clock?.currentPlayerColor = .white
        setEstimate(game, black: 12, white: 5)
        XCTAssertEqual(GameDetailClockState.singleChipColor(game: game, clock: nil), .black)

        game.gameData?.komi = 3
        game.clock?.currentPlayerColor = .white
        setEstimate(game, black: 8, white: 5)
        XCTAssertEqual(GameDetailClockState.singleChipColor(game: game, clock: nil), .black,
                       "A spectator sees Black for an even estimate")
        let service = OGSService(previewState: .init(user: game.whitePlayer, isLoggedIn: true))
        game.ogs = service
        game.clock?.currentPlayerColor = .black
        XCTAssertEqual(GameDetailClockState.singleChipColor(game: game, clock: nil), .white,
                       "A player sees their own clock for an even estimate")
        game.currentPosition.estimatedScores = nil
        XCTAssertEqual(GameDetailClockState.singleChipColor(game: game, clock: nil), .black)
    }

    private func setEstimate(_ game: Game, black: Int, white: Int) {
        var estimate = Array(repeating: Array(repeating: PointState.empty, count: game.width), count: game.height)
        for index in 0..<(black + white) {
            estimate[index / game.width][index % game.width] = .hasStone(index < black ? .black : .white)
        }
        game.currentPosition.estimatedScores = estimate
    }

    private func scores(black: Double, white: Double) -> GameScores {
        GameScores(
            black: PlayerScore(handicap: 0, komi: 0, scoringPositions: [], stones: 0, territory: 58, prisoners: 2, total: black),
            white: PlayerScore(handicap: 0, komi: 6.5, scoringPositions: [], stones: 0, territory: 49, prisoners: 1, total: white))
    }

    /// A Game Detail keeps its window awake while it shows a live game that
    /// has not ended, played or watched, and lets it sleep once the game ends.
    func testWatchedLiveGameKeepsTheWindowAwakeUntilItEnds() throws {
        let live = try game()
        let context = GameDetailNotificationContext(showing: live)
        XCTAssertTrue(context.showsLiveGameInPlay, "A spectated live game in play keeps the display awake")
        XCTAssertNil(context.ownLiveGame, "Watching is not playing")

        let nav = NavigationService()
        let contextID = UUID()
        nav.gameDetailNotificationContexts[contextID] = context
        XCTAssertTrue(nav.visibleGameDetailShowsLiveGameInPlay)

        live.gamePhase = .stoneRemoval
        XCTAssertTrue(GameDetailNotificationContext(showing: live)
            .showsLiveGameInPlay, "Stone removal is still part of the game")
        live.gamePhase = .finished
        let ended = GameDetailNotificationContext(showing: live)
        XCTAssertFalse(ended.showsLiveGameInPlay, "A finished game lets the display sleep")
        nav.gameDetailNotificationContexts[contextID] = ended
        XCTAssertFalse(nav.visibleGameDetailShowsLiveGameInPlay)

        let resigned = try game()
        resigned.gameData?.outcome = "Resignation"
        XCTAssertFalse(GameDetailNotificationContext(showing: resigned)
            .showsLiveGameInPlay, "A result ends the game before its phase does")

        let correspondence = try game(.Simple(perMove: 86_400))
        XCTAssertFalse(GameDetailNotificationContext(showing: correspondence)
            .showsLiveGameInPlay, "A correspondence game never keeps the display awake")
    }

    /// Only the foreground counts; a finished live game stops counting before
    /// the service's live list drops it.
    func testWindowKeepsTheDisplayAwakeForLiveGamesInPlay() throws {
        let live = try game()
        let nav = NavigationService()
        func keepsAwake(isActive: Bool = true, liveGames: [Game] = [], waiting: Int = 0) -> Bool {
            nav.keepsDisplayAwake(isActive: isActive, liveGames: liveGames, waitingLiveGames: waiting)
        }
        XCTAssertFalse(keepsAwake())
        XCTAssertTrue(keepsAwake(liveGames: [live]))
        XCTAssertTrue(keepsAwake(waiting: 1), "Waiting for a live game to start")
        nav.gameDetailNotificationContexts[UUID()] = GameDetailNotificationContext(showing: live)
        XCTAssertTrue(keepsAwake(), "Watching a live game in play")
        XCTAssertFalse(keepsAwake(isActive: false, liveGames: [live], waiting: 1))
        live.gamePhase = .finished
        nav.gameDetailNotificationContexts.removeAll()
        XCTAssertFalse(keepsAwake(liveGames: [live]))
    }

    /// Each window asks for itself. The app-wide switch turns off only once
    /// no window asks, so one window leaving the foreground cannot let
    /// another window's live game sleep.
    func testDisplayStaysAwakeWhileAnyWindowAsks() {
        var requests = DisplaySleepRequests()
        let first = UUID(), second = UUID()
        XCTAssertEqual(requests.set(true, for: first), true)
        XCTAssertNil(requests.set(true, for: second), "Already awake")
        XCTAssertNil(requests.set(true, for: first), "Repeating a request changes nothing")
        XCTAssertNil(requests.set(false, for: first), "The second window still asks")
        XCTAssertTrue(requests.keepsAwake)
        XCTAssertEqual(requests.set(false, for: second), false)
        XCTAssertNil(requests.set(false, for: second))
        XCTAssertFalse(requests.keepsAwake)
    }

    /// A Game Detail torn down without onDisappear (a background scene the
    /// system disconnects, whose NavigationService returns with the window)
    /// still withdraws its registration, so a finished game cannot keep the
    /// restored window awake or hide notices.
    func testRegistrationOutlivingItsViewsIsWithdrawn() {
        let nav = NavigationService()
        let context = UUID()
        nav.gameDetailNotificationContexts[context] = GameDetailNotificationContext(showsLiveGameInPlay: true)
        var lifetime: ViewLifetime? = ViewLifetime()
        lifetime?.release = { nav.removeGameDetailNotificationContext(context) }
        XCTAssertTrue(nav.keepsDisplayAwake(isActive: true, liveGames: [], waitingLiveGames: 0))

        let released = expectation(description: "Released after the view state goes")
        lifetime = nil
        DispatchQueue.main.async { released.fulfill() }
        wait(for: [released], timeout: 1)
        XCTAssertFalse(nav.keepsDisplayAwake(isActive: true, liveGames: [], waitingLiveGames: 0))
        XCTAssertTrue(nav.gameDetailNotificationContexts.isEmpty)
    }

    func testWidestCountdownSamplesIncludeTheDayAndHourForm() {
        // A 30-day clock shows "30 days" at its maximum, but "29 days 23h"
        // one second under it: the samples must include the wider form.
        let maximum = 2_592_000
        let samples = GameDetailClockState.widestCountdownSamples(maximumTime: maximum)
        XCTAssertTrue(samples.contains(maximum - 1))
        XCTAssertGreaterThan(timeString(timeLeft: maximum - 1).count, timeString(timeLeft: maximum).count)
    }
}
