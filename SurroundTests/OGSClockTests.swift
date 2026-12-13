//
//  OGSClockTests.swift
//  SurroundTests
//

import XCTest

final class OGSClockTests: XCTestCase {
    // All scenarios use a fixed last-move timestamp and an explicit `now`, both
    // in milliseconds like the OGS wire format. Fixtures are kept coherent with
    // that contract: `expiration` equals the time left on the running clock added
    // to `last_move`, and simple clocks arrive as scalar millisecond values.
    private let lastMove = 1_700_000_000_000.0

    func testByoYomiMainTimeCountsDown() throws {
        var clock = try makeClock(blackTime: byoYomiTime(thinkingTime: 600, periods: 5, periodTime: 30))

        clock.calculateTimeLeft(with: .ByoYomi(mainTime: 600, periods: 5, periodTime: 30), pauseControl: nil, now: lastMove + 30_000)

        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 570)
        XCTAssertEqual(clock.blackTime.periodsLeft, 5)
        XCTAssertEqual(clock.blackTime.periodTimeLeft, 30)
        XCTAssertEqual(clock.whiteTime.thinkingTimeLeft, 600)
    }

    /// The exact moment main time runs out. With 10s main and 30s periods, 40s
    /// elapsed consumes exactly one period, leaving four periods with a full 30s
    /// on the current one — matching goban's `computeNewPlayerClock`.
    func testByoYomiFirstPeriodBoundary() throws {
        var clock = try makeClock(blackTime: byoYomiTime(thinkingTime: 10, periods: 5, periodTime: 30))

        clock.calculateTimeLeft(with: .ByoYomi(mainTime: 10, periods: 5, periodTime: 30), pauseControl: nil, now: lastMove + 40_000)

        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 0)
        XCTAssertEqual(clock.blackTime.periodsLeft, 4)
        XCTAssertEqual(clock.blackTime.periodTimeLeft, 30)
    }

    func testByoYomiConsumesPeriodsAfterMainTime() throws {
        var clock = try makeClock(blackTime: byoYomiTime(thinkingTime: 10, periods: 5, periodTime: 30))

        clock.calculateTimeLeft(with: .ByoYomi(mainTime: 10, periods: 5, periodTime: 30), pauseControl: nil, now: lastMove + 95_000)

        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 0)
        XCTAssertEqual(clock.blackTime.periodsLeft, 3)
        XCTAssertEqual(clock.blackTime.periodTimeLeft, 5)
        XCTAssertEqual(clock.blackTime.timeLeft, 5)
    }

    /// Down to the last of two periods, partway through it: one period remains
    /// with the elapsed overtime subtracted from the current period.
    func testByoYomiFinalPeriodBoundary() throws {
        var clock = try makeClock(blackTime: byoYomiTime(thinkingTime: 10, periods: 2, periodTime: 30))

        clock.calculateTimeLeft(with: .ByoYomi(mainTime: 10, periods: 2, periodTime: 30), pauseControl: nil, now: lastMove + 55_000)

        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 0)
        XCTAssertEqual(clock.blackTime.periodsLeft, 1)
        XCTAssertEqual(clock.blackTime.periodTimeLeft, 15)
    }

    /// Well past every period, periods_left clamps to zero and the effective time
    /// left reads zero — not the leftover period time goban keeps for display.
    func testByoYomiTimeoutShowsNoTimeLeft() throws {
        var clock = try makeClock(blackTime: byoYomiTime(thinkingTime: 10, periods: 2, periodTime: 30))

        clock.calculateTimeLeft(with: .ByoYomi(mainTime: 10, periods: 2, periodTime: 30), pauseControl: nil, now: lastMove + 200_000)

        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 0)
        XCTAssertEqual(clock.blackTime.periodsLeft, 0)
        XCTAssertEqual(clock.blackTime.periodTimeLeft, 0)
        XCTAssertEqual(clock.blackTime.timeLeft, 0)
    }

    /// At exact exhaustion — the last period consumed to the second — the clock
    /// must still read zero rather than a full fresh period.
    func testByoYomiExactExhaustionShowsNoTimeLeft() throws {
        var clock = try makeClock(blackTime: byoYomiTime(thinkingTime: 10, periods: 2, periodTime: 30))

        clock.calculateTimeLeft(with: .ByoYomi(mainTime: 10, periods: 2, periodTime: 30), pauseControl: nil, now: lastMove + 70_000)

        XCTAssertEqual(clock.blackTime.periodsLeft, 0)
        XCTAssertEqual(clock.blackTime.periodTimeLeft, 0)
        XCTAssertEqual(clock.blackTime.timeLeft, 0)
    }

    func testCanadianMainTimeOverflowsIntoServerBlockTime() throws {
        // block_time (100) is deliberately different from the time control's
        // period_time (180) so the overtime draws down the server-sent block.
        var clock = try makeClock(blackTime: #"{"thinking_time": 60, "moves_left": 10, "block_time": 100}"#)

        clock.calculateTimeLeft(with: .Canadian(mainTime: 600, periodTime: 180, stonesPerPeriod: 10), pauseControl: nil, now: lastMove + 90_000)

        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 0)
        XCTAssertEqual(clock.blackTime.blockTimeLeft, 70)
        XCTAssertEqual(clock.blackTime.timeLeft, 70)
    }

    func testCanadianTimeoutClampsBlockToZero() throws {
        var clock = try makeClock(blackTime: #"{"thinking_time": 60, "moves_left": 10, "block_time": 100}"#)

        clock.calculateTimeLeft(with: .Canadian(mainTime: 600, periodTime: 180, stonesPerPeriod: 10), pauseControl: nil, now: lastMove + 300_000)

        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 0)
        XCTAssertEqual(clock.blackTime.blockTimeLeft, 0)
    }

    func testFischerUsesExpirationAndServerTimeOffsetWhileRunning() throws {
        let clock = try makeFischerClock(now: lastMove + 30_000)
        XCTAssertEqual(clock.timeUntilExpiration, 270)
        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 270)
        XCTAssertEqual(clock.whiteTime.thinkingTimeLeft, 300)

        var offsetClock = try makeClock(
            blackTime: #"{"thinking_time": 300}"#,
            extraFields: #""expiration": \#(lastMove + 300_000),"#
        )
        offsetClock.calculateTimeLeft(
            with: .Fischer(initialTime: 300, timeIncrement: 10, maxTime: 300),
            serverTimeOffset: 5000,
            pauseControl: nil,
            now: lastMove + 30_000
        )
        XCTAssertEqual(offsetClock.blackTime.thinkingTimeLeft, 275)
    }

    func testFischerClampsToZeroAfterExpiration() throws {
        let clock = try makeFischerClock(now: lastMove + 360_000)
        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 0)
    }

    func testAbsoluteClampsToZeroAfterExpiration() throws {
        var clock = try makeClock(
            blackTime: #"{"thinking_time": 900}"#,
            extraFields: #""expiration": \#(lastMove + 900_000),"#
        )

        clock.calculateTimeLeft(with: .Absolute(totalTime: 900), pauseControl: nil, now: lastMove + 1_000_000)

        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 0)
    }

    func testPausedClockFreezesElapsedTimeAtPauseTime() throws {
        var clock = try makeClock(
            blackTime: #"{"thinking_time": 900}"#,
            extraFields: #""expiration": \#(lastMove + 900_000), "paused_since": \#(lastMove + 10_000),"#
        )
        let weekendPause = try makePauseControl(#"{"weekend": true}"#)

        clock.calculateTimeLeft(with: .Absolute(totalTime: 900), pauseControl: weekendPause, now: lastMove + 500_000)

        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 890)
    }

    /// A scalar clock (simple time) is milliseconds on the wire and must decode to
    /// seconds, independently of the later calculateTimeLeft() overwrite. Asserted
    /// on the non-current player, whose raw value survives decoding untouched.
    func testSimpleScalarClockDecodesMillisecondsToSeconds() throws {
        let clock = try makeClock(
            blackTime: "30000",
            extraFields: #""expiration": \#(lastMove + 30_000),"#
        )

        XCTAssertEqual(clock.whiteTime.thinkingTime, 30)
        XCTAssertEqual(clock.whiteTime.thinkingTimeLeft, 30)
    }

    func testSimpleScalarClockResetsOtherPlayerAndClampsWhenExpired() throws {
        // Simple time controls arrive as scalar millisecond values on the wire.
        var running = try makeClock(
            blackTime: "30000",
            extraFields: #""expiration": \#(lastMove + 30_000),"#
        )
        running.calculateTimeLeft(with: .Simple(perMove: 30), pauseControl: nil, now: lastMove + 5_000)
        XCTAssertEqual(running.blackTime.thinkingTimeLeft, 25)
        XCTAssertEqual(running.whiteTime.thinkingTimeLeft, 30)

        var expired = try makeClock(
            blackTime: "30000",
            extraFields: #""expiration": \#(lastMove + 30_000),"#
        )
        expired.calculateTimeLeft(with: .Simple(perMove: 30), pauseControl: nil, now: lastMove + 40_000)
        XCTAssertEqual(expired.blackTime.thinkingTimeLeft, 0)
        XCTAssertEqual(expired.whiteTime.thinkingTimeLeft, 30)
    }

    func testSimpleClockFreezesWhenPaused() throws {
        var paused = try makeClock(
            blackTime: "30000",
            extraFields: #""expiration": \#(lastMove + 30_000), "paused_since": \#(lastMove + 10_000),"#
        )
        let weekendPause = try makePauseControl(#"{"weekend": true}"#)
        paused.calculateTimeLeft(with: .Simple(perMove: 30), pauseControl: weekendPause, now: lastMove + 500_000)
        XCTAssertEqual(paused.blackTime.thinkingTimeLeft, 20)
        XCTAssertEqual(paused.whiteTime.thinkingTimeLeft, 30)
    }

    func testPausedSimpleClockNormalizesEpochScalarsBeforeAtAndAfterLastMove() throws {
        let perMove = 172_800
        let deadline = lastMove + Double(perMove * 1000)
        let vacationPause = try makePauseControl(#"{"vacation-2": true}"#)

        for currentPlayer in [1, 2] {
            for pauseOffset in [-10_000.0, 0, 10_000, 172_801_000] {
                for serverOffset in [-5_000.0, 0, 5_000] {
                    var clock = try makeClock(
                        blackTime: String(deadline),
                        currentPlayer: currentPlayer,
                        extraFields: #""expiration": \#(deadline), "paused_since": \#(lastMove + pauseOffset),"#
                    )
                    let expectedCurrent = max(0, Double(perMove) - max(0, pauseOffset) / 1000)
                    let scenario = "player=\(currentPlayer), pause=\(pauseOffset), drift=\(serverOffset)"

                    // Later refreshes must leave the paused budget unchanged,
                    // even though the wall-clock expiration has passed.
                    for now in [lastMove + 400_000_000, lastMove + 500_000_000] {
                        clock.calculateTimeLeft(
                            with: .Simple(perMove: perMove), serverTimeOffset: serverOffset,
                            pauseControl: vacationPause, now: now
                        )
                        XCTAssertEqual(clock.blackTime.timeLeft, currentPlayer == 1 ? expectedCurrent : Double(perMove), scenario)
                        XCTAssertEqual(clock.whiteTime.timeLeft, currentPlayer == 2 ? expectedCurrent : Double(perMove), scenario)
                    }
                }
            }
        }
    }

    func testPausedSimpleClockResetsBothBudgetsWhenTheTurnChanges() throws {
        let perMove = 172_800
        let vacationPause = try makePauseControl(#"{"vacation-2": true}"#)

        // Each move replaces the clock payload while the original pause remains.
        // The epoch-sized scalar must never follow the newly inactive player.
        for (move, currentPlayer) in [1, 2, 1].enumerated() {
            let moveTime = lastMove + Double(move * 10_000)
            let deadline = moveTime + Double(perMove * 1000)
            var clock = try makeClock(
                blackTime: String(deadline), currentPlayer: currentPlayer,
                lastMoveTime: moveTime,
                extraFields: #""expiration": \#(deadline), "paused_since": \#(lastMove),"#
            )
            clock.calculateTimeLeft(
                with: .Simple(perMove: perMove), pauseControl: vacationPause,
                now: moveTime + 500_000
            )

            XCTAssertEqual(clock.currentPlayerColor, currentPlayer == 1 ? .black : .white)
            XCTAssertEqual(clock.blackTime.timeLeft, Double(perMove), "move=\(move)")
            XCTAssertEqual(clock.whiteTime.timeLeft, Double(perMove), "move=\(move)")
        }
    }

    func testRunningSimpleClockWithoutExpirationClampsNonpositiveElapsedTime() throws {
        for currentPlayer in [1, 2] {
            for serverOffset in [-5_000.0, 0, 5_000] {
                for elapsed in [-1_000.0, 0, 5_000] {
                    var clock = try makeClock(blackTime: String(lastMove + 30_000), currentPlayer: currentPlayer)
                    clock.calculateTimeLeft(
                        with: .Simple(perMove: 30), serverTimeOffset: serverOffset,
                        pauseControl: nil, now: lastMove + serverOffset + elapsed
                    )

                    let expectedCurrent = 30 - max(0, elapsed) / 1000
                    let scenario = "player=\(currentPlayer), elapsed=\(elapsed), drift=\(serverOffset)"
                    XCTAssertEqual(clock.blackTime.timeLeft, currentPlayer == 1 ? expectedCurrent : 30, scenario)
                    XCTAssertEqual(clock.whiteTime.timeLeft, currentPlayer == 2 ? expectedCurrent : 30, scenario)
                }
            }
        }
    }

    func testRunningSimpleClockUsesExpirationAndOffsetAtTheStartOfEitherTurn() throws {
        for currentPlayer in [1, 2] {
            for serverOffset in [-5_000.0, 0, 5_000] {
                for elapsed in [0.0, 5_000, 40_000] {
                    var clock = try makeClock(
                        blackTime: String(lastMove + 30_000), currentPlayer: currentPlayer,
                        extraFields: #""expiration": \#(lastMove + 30_000),"#
                    )
                    clock.calculateTimeLeft(
                        with: .Simple(perMove: 30), serverTimeOffset: serverOffset,
                        pauseControl: nil, now: lastMove + serverOffset + elapsed
                    )

                    let expectedCurrent = max(0, 30 - elapsed / 1000)
                    let scenario = "player=\(currentPlayer), elapsed=\(elapsed), drift=\(serverOffset)"
                    XCTAssertEqual(clock.blackTime.timeLeft, currentPlayer == 1 ? expectedCurrent : 30, scenario)
                    XCTAssertEqual(clock.whiteTime.timeLeft, currentPlayer == 2 ? expectedCurrent : 30, scenario)
                }
            }
        }
    }

    func testSimpleStartModeOnlyUpdatesExpiration() throws {
        var clock = try makeClock(
            blackTime: String(lastMove + 30_000),
            extraFields: #""start_mode": true, "expiration": \#(lastMove + 30_000),"#
        )
        let blackTimeBefore = clock.blackTime.timeLeft
        let whiteTimeBefore = clock.whiteTime.timeLeft

        clock.calculateTimeLeft(with: .Simple(perMove: 30), pauseControl: nil, now: lastMove + 5_000)

        XCTAssertFalse(clock.started)
        XCTAssertEqual(clock.timeUntilExpiration, 25)
        XCTAssertEqual(clock.blackTime.timeLeft, blackTimeBefore)
        XCTAssertEqual(clock.whiteTime.timeLeft, whiteTimeBefore)
    }

    func testOtherClockSystemsKeepTheirValuesAtNonpositiveElapsedTime() throws {
        let systems: [TimeControlSystem] = [
            .ByoYomi(mainTime: 600, periods: 5, periodTime: 30),
            .Canadian(mainTime: 600, periodTime: 100, stonesPerPeriod: 10),
            .Fischer(initialTime: 600, timeIncrement: 10, maxTime: 600),
            .Absolute(totalTime: 600)
        ]
        for system in systems {
            for elapsed in [-1_000.0, 0] {
                var clock = try makeClock(
                    blackTime: #"{"thinking_time": 600, "periods": 5, "period_time": 30, "block_time": 100}"#,
                    extraFields: #""expiration": \#(lastMove + 600_000),"#
                )
                clock.calculateTimeLeft(with: system, pauseControl: nil, now: lastMove + elapsed)

                XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 600)
                XCTAssertEqual(clock.whiteTime.thinkingTimeLeft, 600)
                XCTAssertEqual(clock.blackTime.periodsLeft, 5)
                XCTAssertEqual(clock.blackTime.periodTimeLeft, 30)
                XCTAssertEqual(clock.blackTime.blockTimeLeft, 100)
            }
        }
    }

    func testStoneRemovalDeadlineTicksWhilePlayIsPaused() throws {
        let system = TimeControlSystem.ByoYomi(mainTime: 600, periods: 5, periodTime: 30)
        let pause = try makePauseControl(#"{"stone-removal":true}"#)
        var clock = try makeClock(
            blackTime: byoYomiTime(thinkingTime: 326, periods: 5, periodTime: 30),
            extraFields: #"""
                "paused_since": \#(lastMove),
                "expiration": \#(lastMove + 475_000),
                "stone_removal_expiration": \#(lastMove + 300_000),
                """#
        )
        XCTAssertEqual(clock.stoneRemovalExpiration, lastMove + 300_000)
        clock.calculateTimeLeft(with: system, serverTimeOffset: 500, pauseControl: pause, now: lastMove + 3_500)
        XCTAssertEqual(clock.timeUntilStoneRemovalExpiration, 297)
        XCTAssertEqual(clock.timeUntilExpiration, 472)
        XCTAssertEqual(clock.blackTime.timeLeft, 326)

        clock.calculateTimeLeft(with: system, serverTimeOffset: 500, pauseControl: pause, now: lastMove + 24_500)
        XCTAssertEqual(clock.timeUntilStoneRemovalExpiration, 276)
        XCTAssertEqual(clock.blackTime.timeLeft, 326)
    }

    func testAutoResignCountdownUsesInjectedNow() throws {
        var clock = try makeClock(
            blackTime: #"{"thinking_time": 300}"#,
            extraFields: #""expiration": \#(lastMove + 300_000),"#
        )
        clock.autoResignTime[.black] = lastMove + 60_000

        clock.calculateTimeLeft(with: .Fischer(initialTime: 300, timeIncrement: 10, maxTime: 300), pauseControl: nil, now: lastMove + 20_000)

        XCTAssertEqual(clock.blackTimeUntilAutoResign, 40)
        XCTAssertNil(clock.whiteTimeUntilAutoResign)
    }

    func testStartModeClockOnlyUpdatesExpiration() throws {
        var clock = try makeClock(
            blackTime: byoYomiTime(thinkingTime: 600, periods: 5, periodTime: 30),
            extraFields: #""start_mode": true, "expiration": \#(lastMove + 300_000),"#
        )

        clock.calculateTimeLeft(with: .ByoYomi(mainTime: 600, periods: 5, periodTime: 30), pauseControl: nil, now: lastMove + 30_000)

        XCTAssertFalse(clock.started)
        XCTAssertEqual(clock.timeUntilExpiration, 270)
        XCTAssertEqual(clock.blackTime.thinkingTimeLeft, 600)
        XCTAssertEqual(clock.blackTime.periodsLeft, 5)
    }

    /// Only a truthy start_mode freezes the clock. An explicit false and an
    /// omitted key are both "started", so the normal clock runs — matching the
    /// truthiness test the official client uses.
    func testStartModeFalseOrOmittedMeansTheGameHasStarted() throws {
        let omitted = try makeClock(blackTime: byoYomiTime(thinkingTime: 600, periods: 5, periodTime: 30))
        XCTAssertTrue(omitted.started)

        var explicitFalse = try makeClock(
            blackTime: byoYomiTime(thinkingTime: 600, periods: 5, periodTime: 30),
            extraFields: #""start_mode": false,"#
        )
        XCTAssertTrue(explicitFalse.started)

        explicitFalse.calculateTimeLeft(with: .ByoYomi(mainTime: 600, periods: 5, periodTime: 30), pauseControl: nil, now: lastMove + 30_000)
        XCTAssertEqual(explicitFalse.blackTime.thinkingTimeLeft, 570)
    }

    func testUnknownSystemClearsDerivedClockValuesInPlayAndStartMode() throws {
        for started in [true, false] {
            var clock = try makeClock(
                blackTime: byoYomiTime(thinkingTime: 600, periods: 5, periodTime: 30),
                extraFields: #""start_mode": \#(!started), "expiration": \#(lastMove + 300_000),"#
            )
            clock.autoResignTime[.black] = lastMove + 60_000
            clock.calculateTimeLeft(
                with: .Unknown("future-system"), pauseControl: nil, now: lastMove + 30_000
            )

            XCTAssertNil(clock.blackTime.timeLeft)
            XCTAssertNil(clock.whiteTime.timeLeft)
            XCTAssertNil(clock.blackTime.periodsLeft)
            XCTAssertNil(clock.whiteTime.periodsLeft)
            XCTAssertNil(clock.timeUntilExpiration)
            XCTAssertNil(clock.blackTimeUntilAutoResign)
            XCTAssertEqual(clock.blackTime.thinkingTime, 600)
            XCTAssertEqual(clock.whiteTime.thinkingTime, 600)
            XCTAssertEqual(clock.blackTime.periods, 5)
            XCTAssertEqual(clock.blackTime.periodTime, 30)
            XCTAssertEqual(clock.expiration, lastMove + 300_000)
            XCTAssertEqual(clock.autoResignTime[.black], lastMove + 60_000)
            XCTAssertEqual(clock.currentPlayerId, 1)
            XCTAssertEqual(clock.blackPlayerId, 1)
            XCTAssertEqual(clock.whitePlayerId, 2)
        }
    }

    private func makeFischerClock(now: Double) throws -> OGSClock {
        var clock = try makeClock(
            blackTime: #"{"thinking_time": 300}"#,
            extraFields: #""expiration": \#(lastMove + 300_000),"#
        )
        clock.calculateTimeLeft(with: .Fischer(initialTime: 300, timeIncrement: 10, maxTime: 300), pauseControl: nil, now: now)
        return clock
    }

    private func byoYomiTime(thinkingTime: Int, periods: Int, periodTime: Int) -> String {
        #"{"thinking_time": \#(thinkingTime), "periods": \#(periods), "period_time": \#(periodTime)}"#
    }

    private func makeClock(
        blackTime: String, whiteTime: String? = nil, currentPlayer: Int = 1,
        lastMoveTime: Double? = nil, extraFields: String = ""
    ) throws -> OGSClock {
        let json = #"""
        {
            "black_player_id": 1,
            "white_player_id": 2,
            "current_player": \#(currentPlayer),
            \#(extraFields)
            "last_move": \#(lastMoveTime ?? lastMove),
            "black_time": \#(blackTime),
            "white_time": \#(whiteTime ?? blackTime)
        }
        """#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(OGSClock.self, from: Data(json.utf8))
    }

    private func makePauseControl(_ json: String) throws -> OGSPauseControl {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(OGSPauseControl.self, from: Data(json.utf8))
    }
}
