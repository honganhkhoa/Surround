import XCTest

final class DemoGameTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let supporter = ThemeEntitlements(hasSupporterTier: true)
    private let free = ThemeEntitlements()

    // MARK: The game

    func testTheDemoStartsOnTenOpeningMovesWithBlackToPlay() throws {
        let game = try DemoGame.makeGame(now: now)
        XCTAssertEqual(game.width, 19)
        XCTAssertEqual(game.height, 19)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 10)
        XCTAssertEqual(game.currentPosition.nextToMove, .black)
        // The last opening move is White's, at column 16, row 9.
        XCTAssertEqual(game.currentPosition.lastMove, .placeStone(9, 16))
        XCTAssertEqual(game.gameData?.komi, 6.5)
        XCTAssertNotNil(game.gameData?.timeControl, "Game Detail's clocks read the time control from the game's data.")
    }

    func testTheDemosClockIsTwentySecondsThenFivePeriodsOfFifteen() throws {
        let game = try DemoGame.makeGame(now: now)
        let clock = try XCTUnwrap(game.clock)
        XCTAssertEqual(clock.currentPlayerColor, .black)
        for time in [clock.blackTime, clock.whiteTime] {
            XCTAssertEqual(time.thinkingTime, 20)
            XCTAssertEqual(time.periods, 5)
            XCTAssertEqual(time.periodTime, 15)
        }
    }

    func testAnEmptyBoardIsAGameToo() throws {
        let game = try DemoGame.makeGame(moves: [], now: now)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertEqual(game.currentPosition.nextToMove, .black)
        XCTAssertEqual(game.clock?.currentPlayerColor, .black)
    }

    func testBothSidesArePlayedByHandAndAMoveCanBeTakenBack() throws {
        let game = try DemoGame.makeGame(now: now)
        try game.makeMove(move: .placeStone(9, 9))
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 11)
        XCTAssertEqual(game.currentPosition.nextToMove, .white)
        try game.makeMove(move: .placeStone(9, 3))
        XCTAssertEqual(game.currentPosition.nextToMove, .black)

        game.undoLastMoves(count: 1)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 11)
        XCTAssertEqual(game.currentPosition.nextToMove, .white)
        // The opening moves can be taken back as well, down to an empty board.
        game.undoLastMoves(count: 11)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 0)
        XCTAssertNil(game.currentPosition.previousPosition)
    }

    // MARK: The clock

    func testAMoveInMainTimeKeepsWhatIsLeftAndPassesTheTurn() throws {
        var clock = try XCTUnwrap(DemoGame.makeGame(now: now).clock)
        clock.blackTime.thinkingTimeLeft = 12
        let after = DemoGame.clock(clock, after: .black, next: .white, now: now.addingTimeInterval(8))
        XCTAssertEqual(after.blackTime.thinkingTime, 12)
        XCTAssertEqual(after.currentPlayerColor, .white)
        XCTAssertEqual(after.currentPlayerId, after.whitePlayerId)
        XCTAssertEqual(after.lastMoveTime, now.addingTimeInterval(8).timeIntervalSince1970 * 1000)
        XCTAssertEqual(after.whiteTime.thinkingTime, 20, "The other side's clock is untouched.")
    }

    func testAMoveInAPeriodStartsThatPeriodAgain() {
        var time = ThinkingTime(thinkingTime: 0, thinkingTimeLeft: 0, periods: 5, periodTime: 15)
        time.periodsLeft = 3
        time.periodTimeLeft = 4
        let after = DemoGame.timeAfterMove(time)
        XCTAssertEqual(after.thinkingTime, 0)
        XCTAssertEqual(after.periods, 3, "Periods used up stay used.")
        XCTAssertEqual(after.periodTimeLeft, 15)
    }

    func testTakingAMoveBackHandsTheTurnBackFromNow() throws {
        let clock = try XCTUnwrap(DemoGame.makeGame(now: now).clock)
        let turned = DemoGame.turned(clock, to: .white, now: now.addingTimeInterval(30))
        XCTAssertEqual(turned.currentPlayerColor, .white)
        XCTAssertEqual(turned.currentPlayerId, turned.whitePlayerId)
        XCTAssertEqual(turned.lastMoveTime, now.addingTimeInterval(30).timeIntervalSince1970 * 1000)
        XCTAssertEqual(turned.blackTime.thinkingTime, clock.blackTime.thinkingTime)
    }

    // MARK: What the demo wears

    func testAThemeThePersonCanUseBecomesTheirThemeAtOnce() {
        let result = DemoThemeChoice.choosing(.rakedGarden, saved: .standard, entitlements: free, enforcing: true)
        XCTAssertEqual(result.choice, DemoThemeChoice())
        XCTAssertEqual(result.saves, .rakedGarden)

        // A Supporter can use a paid theme, so it is saved like any other.
        let paid = DemoThemeChoice.choosing(.feltMeadow, saved: .standard, entitlements: supporter, enforcing: true)
        XCTAssertEqual(paid.choice, DemoThemeChoice())
        XCTAssertEqual(paid.saves, .feltMeadow)
    }

    func testALockedThemeIsOnlyWornInTheDemo() {
        let result = DemoThemeChoice.choosing(.feltMeadow, saved: .rakedGarden, entitlements: free, enforcing: true)
        XCTAssertEqual(result.choice, DemoThemeChoice(trying: .feltMeadow))
        XCTAssertNil(result.saves, "Nothing is saved for a theme that is not theirs.")
        XCTAssertEqual(result.choice.worn(saved: .rakedGarden, entitlements: free, enforcing: true), .feltMeadow)
        XCTAssertTrue(result.choice.isTrying(saved: .rakedGarden, entitlements: free, enforcing: true))
    }

    func testChoosingTheirOwnThemeAgainEndsATrialAndSavesNothing() {
        let trying = DemoThemeChoice(trying: .feltMeadow)
        XCTAssertTrue(trying.isTrying(saved: .standard, entitlements: free, enforcing: true))
        let result = DemoThemeChoice.choosing(.standard, saved: .standard, entitlements: free, enforcing: true)
        XCTAssertEqual(result.choice, DemoThemeChoice())
        XCTAssertNil(result.saves)
        XCTAssertFalse(result.choice.isTrying(saved: .standard, entitlements: free, enforcing: true))
    }

    func testAThemeBoughtFromTheDemoStopsBeingATrial() {
        let trying = DemoThemeChoice(trying: .feltMeadow)
        // The purchase saves the theme and the account now owns it.
        let owner = ThemeEntitlements(ownedThemeIDs: ["feltMeadow"])
        XCTAssertEqual(trying.worn(saved: .feltMeadow, entitlements: owner, enforcing: true), .feltMeadow)
        XCTAssertFalse(trying.isTrying(saved: .feltMeadow, entitlements: owner, enforcing: true))
    }

    func testWhilePaidThemesAreNotSoldEveryThemeIsSimplyChosen() {
        let result = DemoThemeChoice.choosing(.feltMeadow, saved: .standard, entitlements: free, enforcing: false)
        XCTAssertEqual(result.choice, DemoThemeChoice())
        XCTAssertEqual(result.saves, .feltMeadow)
    }

    func testFlowingInkKeepsItsLookWhenItsTileIsChosenAgain() {
        let result = DemoThemeChoice.choosing(.flowingInk, saved: .flowingInkJade, entitlements: free, enforcing: true)
        XCTAssertNil(result.saves, "Choosing the family again keeps its current look.")
        XCTAssertEqual(result.choice.worn(saved: .flowingInkJade, entitlements: free, enforcing: true), .flowingInkJade)
    }
}
