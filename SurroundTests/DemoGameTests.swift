import XCTest

/// The demo that `NavigationService` holds here: its views are the app's own,
/// and the unit tests build none of them.
typealias DemoGameCoordinator = DemoGameHosts<NSObject>

final class DemoGameTests: XCTestCase {
    func testMacDemoClocksUseOnlySpaceLeftOverByTheBoard() {
        let regular = MacDemoGameLayout(size: CGSize(width: 1200, height: 760))
        XCTAssertEqual(regular.panelWidth, 300)
        XCTAssertEqual(regular.boardSide, 682)
        XCTAssertEqual(regular.clockWidth, 182)
        let narrow = MacDemoGameLayout(size: CGSize(width: 900, height: 760))
        XCTAssertNil(narrow.clockWidth)
        XCTAssertEqual(narrow.boardSide, 612)
        for width in stride(from: 760, through: 2000, by: 10) {
            for height in stride(from: 460, through: 1200, by: 20) {
                let size = CGSize(width: width, height: height)
                let layout = MacDemoGameLayout(size: size)
                XCTAssertGreaterThanOrEqual(layout.boardSide, 400)
                XCTAssertLessThanOrEqual(layout.boardSide + 56, size.height)
                let available = size.width - layout.panelWidth - 2 * MacDemoGameLayout.gap
                let spare = available - layout.boardSide - MacDemoGameLayout.gap
                XCTAssertEqual(layout.clockWidth, spare >= 176 ? min(220, spare) : nil)
            }
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let supporter = ThemeEntitlements(hasSupporterTier: true)
    private let free = ThemeEntitlements()

    // MARK: The game

    func testCoordinatePreviewsDoNotPlayOrCarryAcrossLocalBoards() throws {
        let demo = try DemoGame.makeGame(moves: [])
        let original = demo.currentPosition
        let request = BoardCoordinateRequest(game: demo)
        let another = try DemoGame.makeGame(moves: [])
        XCTAssertEqual(another.ID, demo.ID)
        XCTAssertFalse(request.matches(another))
        XCTAssertTrue(request.matches(demo))
        XCTAssertNil(request.candidate("I1"))
        XCTAssertNil(request.candidate("pass"))
        let choice = try XCTUnwrap(request.candidate("d4"))
        XCTAssertEqual(choice.move, .placeStone(15, 3))
        XCTAssertEqual(choice.position[15, 3], .hasStone(.black))
        XCTAssertTrue(demo.currentPosition === original)
        XCTAssertEqual(demo.currentPosition.lastMoveNumber, 0)
        try demo.makeMove(move: choice.move)
        XCTAssertFalse(request.matches(demo))
        let next = BoardCoordinateRequest(game: demo)
        XCTAssertNil(next.candidate("D4"))
        let white = try XCTUnwrap(next.candidate("Q16"))
        XCTAssertEqual(white.position[3, 15], .hasStone(.white))
        XCTAssertEqual(demo.currentPosition.lastMoveNumber, 1)
    }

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

    func testAPauseNeitherCountsNorRefundsTime() throws {
        var clock = try XCTUnwrap(DemoGame.makeGame(now: now).clock)
        let system = DemoGame.timeControlSystem
        func blackLeft(at date: Date, _ clock: OGSClock) -> Double? {
            var clock = clock
            clock.calculateTimeLeft(with: system, pauseControl: nil, now: date.timeIntervalSince1970 * 1000)
            return clock.blackTime.timeLeft
        }
        // Fifteen seconds into Black's turn, five are left. The demo is
        // covered for a minute and comes back.
        let leaving = now.addingTimeInterval(15)
        XCTAssertEqual(try XCTUnwrap(blackLeft(at: leaving, clock)), 5, accuracy: 0.01)
        clock = DemoGame.resumed(clock, afterPause: 60)
        let back = leaving.addingTimeInterval(60)
        XCTAssertEqual(try XCTUnwrap(blackLeft(at: back, clock)), 5, accuracy: 0.01, "The turn goes on from where it stopped.")
        XCTAssertEqual(try XCTUnwrap(blackLeft(at: back.addingTimeInterval(2), clock)), 3, accuracy: 0.01)

        // In overtime too: a period that was used up stays used.
        var late = try XCTUnwrap(DemoGame.makeGame(now: now).clock)
        let inSecondPeriod = now.addingTimeInterval(20 + 15 + 4)
        late.calculateTimeLeft(with: system, pauseControl: nil, now: inSecondPeriod.timeIntervalSince1970 * 1000)
        XCTAssertEqual(late.blackTime.periodsLeft, 4)
        late = DemoGame.resumed(late, afterPause: 300)
        late.calculateTimeLeft(with: system, pauseControl: nil, now: inSecondPeriod.addingTimeInterval(300).timeIntervalSince1970 * 1000)
        XCTAssertEqual(late.blackTime.periodsLeft, 4)
        XCTAssertEqual(try XCTUnwrap(late.blackTime.periodTimeLeft), 11, accuracy: 0.01)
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
        XCTAssertEqual(result.choice, DemoThemeChoice(showing: .feltMeadow))
        XCTAssertNil(result.saves, "Nothing is saved for a theme that is not theirs.")
        XCTAssertEqual(result.choice.worn(saved: .rakedGarden), .feltMeadow)
        XCTAssertTrue(result.choice.isTrying(saved: .rakedGarden, entitlements: free, enforcing: true))
        XCTAssertFalse(result.choice.isShowingUnchosen(saved: .rakedGarden, entitlements: free, enforcing: true))
    }

    func testChoosingTheirOwnThemeAgainEndsATrialAndSavesNothing() {
        let trying = DemoThemeChoice(showing: .feltMeadow)
        XCTAssertTrue(trying.isTrying(saved: .standard, entitlements: free, enforcing: true))
        let result = DemoThemeChoice.choosing(.standard, saved: .standard, entitlements: free, enforcing: true)
        XCTAssertEqual(result.choice, DemoThemeChoice())
        XCTAssertNil(result.saves)
        XCTAssertFalse(result.choice.isTrying(saved: .standard, entitlements: free, enforcing: true))
    }

    func testTheDemoOpensOnTheThemeItWasAskedFor() {
        // From a locked theme's page.
        let locked = DemoThemeChoice.opening(on: .frostPine, saved: .standard)
        XCTAssertEqual(locked.worn(saved: .standard), .frostPine)
        XCTAssertTrue(locked.isTrying(saved: .standard, entitlements: free, enforcing: true))

        // From the page of a theme that was just unlocked there: it is shown,
        // not Classic, and nothing was saved by opening the demo.
        let unlocked = DemoThemeChoice.opening(on: .frostPine, saved: .standard)
        XCTAssertEqual(unlocked.worn(saved: .standard), .frostPine)
        XCTAssertFalse(unlocked.isTrying(saved: .standard, entitlements: supporter, enforcing: true))
        XCTAssertTrue(unlocked.isShowingUnchosen(saved: .standard, entitlements: supporter, enforcing: true))

        // From Settings, on their own theme.
        let own = DemoThemeChoice.opening(on: .rakedGarden, saved: .rakedGarden)
        XCTAssertEqual(own, DemoThemeChoice())
        XCTAssertEqual(own.worn(saved: .rakedGarden), .rakedGarden)
        XCTAssertFalse(own.isShowingUnchosen(saved: .rakedGarden, entitlements: free, enforcing: true))
    }

    func testAThemeBoughtFromTheDemoStopsBeingATrial() {
        let trying = DemoThemeChoice(showing: .feltMeadow)
        // The purchase saves the theme and the account now owns it.
        let owner = ThemeEntitlements(ownedThemeIDs: ["feltMeadow"])
        XCTAssertEqual(trying.worn(saved: .feltMeadow), .feltMeadow)
        XCTAssertFalse(trying.isTrying(saved: .feltMeadow, entitlements: owner, enforcing: true))
        XCTAssertFalse(trying.isShowingUnchosen(saved: .feltMeadow, entitlements: owner, enforcing: true))
    }

    func testBecomingASupporterInTheDemoKeepsTheThemeOnScreen() {
        // A tier saves no theme. The demo keeps showing what was being
        // tried, now as a theme they can choose, and does not jump back.
        let trying = DemoThemeChoice(showing: .frostPine)
        XCTAssertEqual(trying.worn(saved: .standard), .frostPine)
        XCTAssertFalse(trying.isTrying(saved: .standard, entitlements: supporter, enforcing: true))
        XCTAssertTrue(trying.isShowingUnchosen(saved: .standard, entitlements: supporter, enforcing: true))
        // Tapping it makes it their theme.
        let chosen = DemoThemeChoice.choosing(.frostPine, saved: .standard, entitlements: supporter, enforcing: true)
        XCTAssertEqual(chosen.saves, .frostPine)
        XCTAssertEqual(chosen.choice, DemoThemeChoice())
    }

    func testWhilePaidThemesAreNotSoldEveryThemeIsSimplyChosen() {
        let result = DemoThemeChoice.choosing(.feltMeadow, saved: .standard, entitlements: free, enforcing: false)
        XCTAssertEqual(result.choice, DemoThemeChoice())
        XCTAssertEqual(result.saves, .feltMeadow)
    }

    func testFlowingInkKeepsItsLookWhenItsTileIsChosenAgain() {
        let result = DemoThemeChoice.choosing(.flowingInk, saved: .flowingInkJade, entitlements: free, enforcing: true)
        XCTAssertNil(result.saves, "Choosing the family again keeps its current look.")
        XCTAssertEqual(result.choice.worn(saved: .flowingInkJade), .flowingInkJade)
        // Opened on Flowing Ink while a look of it is theirs: that look is worn.
        XCTAssertEqual(DemoThemeChoice.opening(on: .flowingInk, saved: .flowingInkJade).worn(saved: .flowingInkJade), .flowingInkJade)
    }

    func testTheLookButtonGoesThroughFlowingInksFourLooksAndSavesEach() throws {
        var worn = SurroundTheme.flowingInk
        var looks = [SurroundTheme]()
        for _ in 0..<4 {
            let result = try XCTUnwrap(DemoThemeChoice.cyclingLook(worn: worn, entitlements: free, enforcing: true))
            XCTAssertEqual(result.choice, DemoThemeChoice(), "A look they can use is theirs, not only shown.")
            let saved = try XCTUnwrap(result.saves)
            // The demo wears what was saved.
            worn = result.choice.worn(saved: saved)
            looks.append(worn)
        }
        XCTAssertEqual(looks, [.flowingInkJade, .flowingInkJadePlain, .flowingInkPlain, .flowingInk])
    }

    func testTheLookButtonIsOnlyForFlowingInk() {
        for theme in SurroundTheme.allCases where !theme.isFlowingInk {
            XCTAssertNil(DemoThemeChoice.cyclingLook(worn: theme, entitlements: supporter, enforcing: true), "\(theme)")
        }
    }

    func testALookShownInPlaceOfAnotherThemeIsWorn() {
        // The demo can show one of Flowing Ink's looks while another theme
        // is the person's own.
        let showing = DemoThemeChoice(showing: .flowingInkJadePlain)
        XCTAssertEqual(showing.worn(saved: .rakedGarden), .flowingInkJadePlain)
        // Once a look of the family is saved, the saved look is worn.
        XCTAssertEqual(showing.worn(saved: .flowingInkPlain), .flowingInkPlain)
    }

    // MARK: How the demo arranges itself

    func testATallWindowStacksTheBoardOverTheTray() {
        // An iPhone 17 inside its bars: room for the full tray.
        let phone = DemoGameLayout(size: CGSize(width: 402, height: 720), hasRail: false)
        XCTAssertEqual(phone.arrangement, .stacked(.full))
        XCTAssertFalse(phone.actionsInRail)
        // A short phone: the board keeps the width and the tray gives way.
        let short = DemoGameLayout(size: CGSize(width: 375, height: 603), hasRail: false)
        XCTAssertEqual(short.arrangement, .stacked(.short))
        // An iPad upright: the board stops at 700 pt, so the full tray fits.
        let pad = DemoGameLayout(size: CGSize(width: 1024, height: 1250), hasRail: false)
        XCTAssertEqual(pad.arrangement, .stacked(.full))
    }

    func testTheDuosCoverScreenKeepsTheBoardLargeAndPutsItsActionsInTheRail() {
        // 466 × 678 less the 84 pt rail.
        let closed = DemoGameLayout(size: CGSize(width: 382, height: 657), hasRail: true)
        XCTAssertEqual(closed.arrangement, .stacked(.short))
        XCTAssertTrue(closed.actionsInRail)
        // The same screen on its side: a column beside the board, three themes across.
        let sideways = DemoGameLayout(size: CGSize(width: 594, height: 445), hasRail: true)
        XCTAssertEqual(sideways.arrangement, .beside(columnWidth: 240, fold: 0))
        XCTAssertEqual(sideways.panelColumns, 3)
    }

    func testAWideWindowPutsThePanelBesideTheBoard() {
        // The iPad on its side: the column stops at 400 pt, five themes across.
        let pad = DemoGameLayout(size: CGSize(width: 1180, height: 750), hasRail: false)
        XCTAssertEqual(pad.arrangement, .beside(columnWidth: 400, fold: 0))
        XCTAssertEqual(pad.panelColumns, 5)
        // The Duo open flat, beside its rail: four across, as designed.
        let open = DemoGameLayout(size: CGSize(width: 867, height: 645), hasRail: true)
        XCTAssertEqual(open.arrangement, .beside(columnWidth: 312, fold: 0))
        XCTAssertEqual(open.panelColumns, 4)
        // A phone on its side has no tray under a board that small.
        let phone = DemoGameLayout(size: CGSize(width: 750, height: 360), hasRail: false)
        guard case .beside(let column, 0) = phone.arrangement else {
            return XCTFail("A phone on its side puts the panel beside the board: \(phone.arrangement)")
        }
        XCTAssertGreaterThanOrEqual(column, 240)
        XCTAssertLessThanOrEqual(column, 400)
    }

    func testTheDuosFoldStaysFreeInBook() {
        // Half open: the fold runs down the middle, and the column is the leading screen.
        let fold = CGRect(x: 414, y: 0, width: 40, height: 645)
        let book = DemoGameLayout(size: CGSize(width: 867, height: 645), hasRail: true, fold: fold)
        XCTAssertEqual(book.arrangement, .beside(columnWidth: 414, fold: 40))
        XCTAssertEqual(book.panelColumns, 5)
        // Turned: the fold runs across, the game above it and the panel below.
        let across = CGRect(x: 0, y: 380, width: 669, height: 40)
        let turned = DemoGameLayout(size: CGSize(width: 669, height: 840), hasRail: false, fold: across)
        XCTAssertEqual(turned.arrangement, .acrossFold(top: 380, fold: 40))
        // A fold at the window's edge divides nothing.
        let edge = CGRect(x: 0, y: 0, width: 40, height: 645)
        XCTAssertEqual(DemoGameLayout(size: CGSize(width: 867, height: 645), hasRail: true, fold: edge).arrangement,
                       .beside(columnWidth: 312, fold: 0))
    }

    func testEveryArrangementHasOnePlaceForUnlock() {
        // A phone: in the bar over the full tray, a link in the short one.
        XCTAssertEqual(DemoGameLayout(size: CGSize(width: 402, height: 720), hasRail: false).unlockPlace, .bar)
        XCTAssertEqual(DemoGameLayout(size: CGSize(width: 375, height: 603), hasRail: false).unlockPlace, .tray)
        // A rail has no room for Unlock, whatever the tray: the Duo's cover
        // screen, and a tall window beside a rail with room for the full tray.
        XCTAssertEqual(DemoGameLayout(size: CGSize(width: 382, height: 657), hasRail: true).unlockPlace, .tray)
        let tallBesideARail = DemoGameLayout(size: CGSize(width: 382, height: 700), hasRail: true)
        XCTAssertEqual(tallBesideARail.arrangement, .stacked(.full))
        XCTAssertEqual(tallBesideARail.unlockPlace, .tray)
        // Beside the board and below the fold, the panel holds it.
        XCTAssertEqual(DemoGameLayout(size: CGSize(width: 1180, height: 750), hasRail: false).unlockPlace, .panel)
        XCTAssertEqual(DemoGameLayout(size: CGSize(width: 867, height: 645), hasRail: true).unlockPlace, .panel)
        let across = CGRect(x: 0, y: 380, width: 669, height: 40)
        XCTAssertEqual(DemoGameLayout(size: CGSize(width: 669, height: 840), hasRail: false, fold: across).unlockPlace, .panel)
    }

    // MARK: Which screen presents the demo

    func testAScreenLeftInAnotherTabDoesNotPresentTheDemo() {
        // The Duo's open screen and the Mac: About and Settings are tabs,
        // and a tab keeps its stack mounted while the other is selected.
        let window = DemoGamePresenter(id: UUID(), place: .window, depth: 0)
        let pageInAbout = DemoGamePresenter(id: UUID(), place: .tab(.about), depth: 2)
        let settings = DemoGamePresenter(id: UUID(), place: .tab(.settings), depth: 1)
        let mounted = [window, pageInAbout, settings]
        XCTAssertEqual(DemoGamePresenter.presenting(among: mounted, selectedTab: .settings), settings.id,
                       "Settings presents its own demo, whatever is left open in About.")
        XCTAssertEqual(DemoGamePresenter.presenting(among: mounted, selectedTab: .about), pageInAbout.id)
        XCTAssertEqual(DemoGamePresenter.presenting(among: mounted, selectedTab: .home), window.id,
                       "With neither tab selected the window's root keeps the demo open.")
        XCTAssertNil(DemoGamePresenter.presenting(among: [pageInAbout], selectedTab: .settings))
    }

    func testAPresentedStackPresentsTheDemoBeforeTheTabUnderIt() {
        // iPad: Settings is a sheet over the selected tab, here About with a
        // theme's page open. The page cannot present from under the sheet.
        let window = DemoGamePresenter(id: UUID(), place: .window, depth: 0)
        let pageInAbout = DemoGamePresenter(id: UUID(), place: .tab(.about), depth: 2)
        let settingsSheet = DemoGamePresenter(id: UUID(), place: .presented, depth: 1)
        XCTAssertEqual(DemoGamePresenter.presenting(among: [window, pageInAbout, settingsSheet], selectedTab: .about),
                       settingsSheet.id)
        // A theme's page pushed inside that sheet is above Settings.
        let pageInSheet = DemoGamePresenter(id: UUID(), place: .presented, depth: 2)
        XCTAssertEqual(DemoGamePresenter.presenting(among: [window, pageInAbout, settingsSheet, pageInSheet], selectedTab: .about),
                       pageInSheet.id)
        // In one stack the deepest presents, and among equals the newest.
        let settings = DemoGamePresenter(id: UUID(), place: .tab(.settings), depth: 1)
        let page = DemoGamePresenter(id: UUID(), place: .tab(.settings), depth: 2)
        let newerPage = DemoGamePresenter(id: UUID(), place: .tab(.settings), depth: 2)
        XCTAssertEqual(DemoGamePresenter.presenting(among: [window, page, settings], selectedTab: .settings), page.id)
        XCTAssertEqual(DemoGamePresenter.presenting(among: [window, page, newerPage], selectedTab: .settings), newerPage.id)
    }

    // MARK: What happens when the presenting screen goes away

    private final class Opening {}
    private let windowHost = DemoGamePresenter(id: UUID(), place: .window, depth: 0)
    private let sheetHost = DemoGamePresenter(id: UUID(), place: .presented, depth: 2)

    @MainActor
    private func openDemo(_ opening: Opening) -> DemoGameHosts<Opening> {
        let coordinator = DemoGameHosts<Opening>()
        coordinator.add(windowHost)
        coordinator.add(sheetHost)
        coordinator.open(opening)
        return coordinator
    }

    @MainActor
    func testAnOrdinaryHostChangeKeepsTheSameDemoOpen() {
        let opening = Opening()
        let coordinator = openDemo(opening)
        XCTAssertEqual(coordinator.presentingHost(selectedTab: .home), sheetHost.id)

        coordinator.removeHost(sheetHost.id)
        XCTAssertEqual(coordinator.presentingHost(selectedTab: .home), windowHost.id)
        XCTAssertTrue(coordinator.presentation === opening)
    }

    @MainActor
    func testAnOlderDemosCallbacksLeaveTheNewOpeningAlone() {
        let old = Opening()
        let coordinator = openDemo(old)
        let current = Opening()
        coordinator.open(current)

        coordinator.close(old)
        coordinator.removeHost(sheetHost.id)
        XCTAssertTrue(coordinator.presentation === current)
        XCTAssertEqual(coordinator.presentingHost(selectedTab: .home), windowHost.id)
    }
}
