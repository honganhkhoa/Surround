//
//  GameTests.swift
//  SurroundTests
//
//  Created by Anh Khoa Hong on 21/05/2021.
//

import XCTest
import DictionaryCoding
import Combine

class GameTests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testParsingOngoingGameWithFreeHandicapPlacement() throws {
        let game = GameTests.sampleGame(ogsId: 26268396)
        
        XCTAssertNil(game.gameData?.outcome)
        XCTAssertEqual(game.currentPosition.lastMoveNumber, 81)
        XCTAssertEqual(game.currentPosition.lastMove, .placeStone(13, 13))
        XCTAssertEqual(game.currentPosition.nextToMove, .black)

        XCTAssertEqual(game.positionByLastMoveNumber[2]?.nextToMove, .black)
        XCTAssertEqual(game.positionByLastMoveNumber[3]?.nextToMove, .black)
        XCTAssertEqual(game.positionByLastMoveNumber[8]?.nextToMove, .white)
        
        BoardPositionTests.assertPositionEqual(position: game.currentPosition, visualStrings: [
            "-------------------",
            "-------------------",
            "------b-----b------",
            "-b-b-b-b-b---b-b---",
            "-wb---b---------bb-",
            "-------------b-ww--",
            "-------------------",
            "-bb-----------b-w--",
            "-wb----------------",
            "-w-b-----b---bbb-w-",
            "--w----------bwbw--",
            "--wbbbb---bbbw-bbw-",
            "---wwbwb--bwww-bw--",
            "--w--wwb-ww--wbbw--",
            "-------ww-----ww---",
            "---b-----b----wb---",
            "--w----w-------ww--",
            "-------------------",
            "-------------------"
        ])
    }

    func testGameDeallocatesWhenOnlyPlayerCacheSubscriptionRemains() {
        let service = OGSService.previewInstance()
        weak var weakGame: Game?

        withExtendedLifetime(service) {
            var game: Game? = Game(
                width: 5,
                height: 5,
                blackName: "black",
                whiteName: "white",
                gameId: .OGS(1)
            )
            weakGame = game
            game?.ogs = service

            XCTAssertNotNil(game?.playerCacheObservingCancellable)
            game = nil
            XCTAssertNil(weakGame)

            // Break the historical cycle if this assertion is run against a
            // regressed implementation, so the failed test cleans up after itself.
            weakGame?.ogs = nil
        }
    }

    func testAnnulledStatusTakesPrecedenceOverWinnerAndDraw() throws {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        game.gameData?.outcome = "Resignation"
        game.historyAnnulled = true
        game.ogsRawData = ["annulled": false]

        for winner in [try XCTUnwrap(game.whitePlayer?.id), 0] {
            game.gameData?.winner = winner
            XCTAssertEqual(game.status, String(localized: "Annulled"))
        }
    }

    func testAnnulledStatusUsesRawDetailWithoutHistoryMetadata() {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        game.ogsRawData = ["annulled": true]

        XCTAssertEqual(game.status, String(localized: "Annulled"))
    }

    func testFreshHistoryCanClearCachedAnnulmentStatus() throws {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        game.gameData?.outcome = "Resignation"
        game.gameData?.winner = try XCTUnwrap(game.whitePlayer?.id)
        game.ogsRawData = ["annulled": true]
        game.historyAnnulled = false

        XCTAssertEqual(game.status, String(localized: "White wins by Resignation"))
    }

    func testHistorySummaryAnnulmentTakesPrecedenceOverCachedMetadata() {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        game.historySummary = FinishedGameSummary(
            gameID: 26_268_396, blackPlayerID: 1, whitePlayerID: 2,
            width: 19, height: 19, annulled: true
        )
        game.historyAnnulled = false
        game.ogsRawData = ["annulled": false]

        XCTAssertEqual(game.status, String(localized: "Annulled"))
    }

    func testCancellationStatusNeverClaimsAWinOrDraw() throws {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        let whiteID = try XCTUnwrap(game.whitePlayer?.id)
        let winners: [Int?] = [nil, 0, whiteID]
        for outcome in ["Cancellation", " CANCELLATION\n"] {
            game.gameData?.outcome = outcome
            for winner in winners {
                game.gameData?.winner = winner
                XCTAssertEqual(game.status, String(localized: "Cancellation"))
            }
        }
    }

    func testOrdinaryFinishedStatusesRetainWinnerAndDraw() throws {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        game.gameData?.outcome = "Resignation"
        game.gameData?.winner = try XCTUnwrap(game.blackPlayer?.id)
        XCTAssertEqual(game.status, String(localized: "Black wins by Resignation"))

        game.gameData?.outcome = "6.5 points"
        game.gameData?.winner = try XCTUnwrap(game.whitePlayer?.id)
        XCTAssertEqual(game.status, String(localized: "White wins by \(Float(6.5), specifier: "%.1f") points"))

        game.gameData?.outcome = "0 points"
        game.gameData?.winner = 0
        XCTAssertEqual(game.status, String(localized: "Game ended in a draw"))
    }

    func testPlayerCacheRefreshPublishesOneRosterAndSkipsUnchangedValues() {
        let game = Game(width: 5, height: 5, blackName: "Black", whiteName: "White", gameId: .OGS(1))
        game.blackPlayer = OGSUser(username: "Black", id: -101)
        game.whitePlayer = OGSUser(username: "White", id: -102)
        var black = game.blackPlayer!
        var white = game.whitePlayer!
        black.icon = "https://example.invalid/black.png"
        white.icon = "https://example.invalid/white.png"
        var rosters = [[Int: OGSUser]]()
        var changes = 0
        let rosterObservation = game.$playerByOGSId.dropFirst().sink { rosters.append($0) }
        let gameObservation = game.objectWillChange.sink { changes += 1 }
        defer {
            rosterObservation.cancel()
            gameObservation.cancel()
        }

        game.mergeCachedPlayers([black.id: black, white.id: white])

        XCTAssertEqual(rosters.count, 1)
        XCTAssertEqual(rosters.first?[black.id]?.icon, black.icon)
        XCTAssertEqual(rosters.first?[white.id]?.icon, white.icon)
        XCTAssertEqual(game.blackPlayer?.icon, black.icon)
        XCTAssertEqual(game.whitePlayer?.icon, white.icon)

        changes = 0
        game.mergeCachedPlayers([black.id: black, white.id: white])
        XCTAssertEqual(rosters.count, 1)
        XCTAssertEqual(changes, 0)
    }

    func testAnalysisAvailabilityRespectsDisabledSettingUntilGameFinishes() throws {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        game.gameData?.disableAnalysis = true

        let participant = try XCTUnwrap(game.blackPlayer)
        let participantService = OGSService.previewInstance(user: participant)
        withExtendedLifetime(participantService) {
            game.ogs = participantService

            game.gamePhase = .play
            XCTAssertTrue(game.isUserPlaying)
            XCTAssertFalse(game.analysisAvailable)

            game.autoScoringDone = true
            game.gamePhase = .stoneRemoval
            XCTAssertFalse(game.analysisAvailable)

            game.gamePhase = .finished
            XCTAssertTrue(game.analysisAvailable)
        }

        let spectatorService = OGSService.previewInstance(
            user: OGSUser(username: "Spectator", id: -1)
        )
        withExtendedLifetime(spectatorService) {
            game.ogs = spectatorService
            game.gamePhase = .play
            XCTAssertFalse(game.isUserPlaying)
            XCTAssertTrue(game.analysisAvailable)
        }
    }

    func testRequiresUserActionUsesAcceptanceDuringStoneRemoval() throws {
        let game = GameTests.sampleGame(ogsId: 27_053_412)
        let blackId = try XCTUnwrap(game.blackPlayer?.id)
        let whiteId = try XCTUnwrap(game.whitePlayer?.id)
        let removedStones = try XCTUnwrap(game.currentPosition.removedStones)

        XCTAssertEqual(game.gamePhase, .stoneRemoval)
        XCTAssertEqual(game.clock?.currentPlayerId, blackId)
        XCTAssertTrue(game.requiresUserAction(forPlayerWithId: blackId))
        XCTAssertTrue(game.requiresUserAction(forPlayerWithId: whiteId))
        XCTAssertFalse(game.requiresUserAction(forPlayerWithId: -1))

        game.removedStonesAccepted[.black] = []
        XCTAssertTrue(game.requiresUserAction(forPlayerWithId: blackId))

        game.removedStonesAccepted[.black] = removedStones
        XCTAssertFalse(game.requiresUserAction(forPlayerWithId: blackId))
        XCTAssertTrue(game.requiresUserAction(forPlayerWithId: whiteId))

        game.removedStonesAccepted[.white] = removedStones
        XCTAssertFalse(game.requiresUserAction(forPlayerWithId: blackId))
        XCTAssertFalse(game.requiresUserAction(forPlayerWithId: whiteId))
    }

    func testRequiresUserActionUsesClockOutsideStoneRemoval() throws {
        let game = GameTests.sampleGame(ogsId: 27_053_412)
        let blackId = try XCTUnwrap(game.blackPlayer?.id)
        let whiteId = try XCTUnwrap(game.whitePlayer?.id)

        game.gamePhase = .play
        XCTAssertEqual(game.clock?.currentPlayerId, blackId)
        XCTAssertTrue(game.requiresUserAction(forPlayerWithId: blackId))
        XCTAssertFalse(game.requiresUserAction(forPlayerWithId: whiteId))

        game.gamePhase = .finished
        XCTAssertFalse(game.requiresUserAction(forPlayerWithId: blackId))
        XCTAssertFalse(game.requiresUserAction(forPlayerWithId: whiteId))
    }
    
    func testMarkAllChatAsReadPublishesOnlyWhenUnreadCountChanges() throws {
        let suite = "GameTests.chat-read.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(42))
        game.preferences = preferences
        game.addChatLine(try chatLine(id: "first", timestamp: 1))
        XCTAssertEqual(game.chatUnreadCount, 1)

        var changes = 0
        let observation = game.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }

        game.markAllChatAsRead()
        XCTAssertEqual(game.chatUnreadCount, 0)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(preferences[.lastSeenChatIdByOGSGameId]?[42], "first")

        game.markAllChatAsRead()
        game.markAllChatAsRead()
        XCTAssertEqual(changes, 1, "Repeated appearance callbacks must not invalidate the game again.")

        game.addChatLine(try chatLine(id: "second", timestamp: 2))
        XCTAssertEqual(game.chatUnreadCount, 1)
        let changesBeforeReading = changes
        game.markAllChatAsRead()
        XCTAssertEqual(game.chatUnreadCount, 0)
        XCTAssertEqual(changes, changesBeforeReading + 1)
        XCTAssertEqual(preferences[.lastSeenChatIdByOGSGameId]?[42], "second")
        game.markAllChatAsRead()
        XCTAssertEqual(changes, changesBeforeReading + 1)
    }

    func testMarkAllChatAsReadUpdatesReadPositionWhenCountIsAlreadyZero() throws {
        let suite = "GameTests.chat-read-position.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(43))
        game.preferences = preferences
        game.chatLog = [
            try chatLine(id: "first", timestamp: 1),
            try chatLine(id: "second", timestamp: 2),
        ]
        XCTAssertEqual(game.chatUnreadCount, 0)

        var changes = 0
        let observation = game.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        game.markAllChatAsRead()
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(preferences[.lastSeenChatIdByOGSGameId]?[43], "second")

        // The read index still has to advance, even without a count change.
        game.addChatLine(try chatLine(id: "third", timestamp: 3))
        XCTAssertEqual(game.chatUnreadCount, 1)
        game.markAllChatAsRead()
        XCTAssertEqual(game.chatUnreadCount, 0)
        XCTAssertEqual(preferences[.lastSeenChatIdByOGSGameId]?[43], "third")
    }

    /// The IDs of the lines that a game's chat shows after each change that
    /// it tells of.
    private final class ShownChat {
        private(set) var changes = [[String]]()
        private var observation: AnyCancellable?

        init(of game: Game) {
            var shown = game.visibleChatLog.map(\.id)
            observation = game.visibleChatChanges.sink { [weak self, unowned game] old in
                XCTAssertEqual(old.map(\.id), shown, "It comes with the lines from before the change.")
                shown = game.visibleChatLog.map(\.id)
                self?.changes.append(shown)
            }
        }
    }

    private func chatLines(_ numbers: ClosedRange<Int>) throws -> [OGSChatLine] {
        try numbers.map { try chatLine(id: "\($0)", timestamp: Double($0)) }
    }

    private func makeGame(withChat chat: [OGSChatLine]) throws -> Game {
        let suite = "GameTests.chat-replay.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { preferences.removePersistentDomain(forName: suite) }
        let game = Game(width: 5, height: 5, blackName: "black", whiteName: "white", gameId: .OGS(44))
        game.preferences = preferences
        chat.forEach(game.addChatLine)
        return game
    }

    func testAChatShowsEachLineOfItsFirstReplay() throws {
        let game = try makeGame(withChat: []), shown = ShownChat(of: game)
        game.resetChats()
        for line in try chatLines(1...3) { game.addChatLine(line) }
        XCTAssertEqual(shown.changes, [["1"], ["1", "2"], ["1", "2", "3"]])
    }

    /// A chat whose first `count` lines are read.
    private func makeGame(withChat chat: [OGSChatLine], readUpTo count: Int) throws -> Game {
        let game = try makeGame(withChat: Array(chat.prefix(count)))
        game.markAllChatAsRead()
        chat.dropFirst(count).forEach(game.addChatLine)
        return game
    }

    /// Emptied and filled again, a chat would move under the reader's finger.
    func testAReconnectKeepsTheChatWhileOGSReplaysIt() throws {
        let chat = try chatLines(1...4), ids = chat.map(\.id)
        for order in [[0, 1, 2, 3], [3, 2, 1, 0], [2, 3, 0, 1]] {
            let game = try makeGame(withChat: chat, readUpTo: 2), shown = ShownChat(of: game)
            game.resetChats()
            game.addChatLine(chat[0])
            // The connection can break again before the replay is over.
            game.resetChats()
            for index in order {
                XCTAssertEqual(game.visibleChatLog.map(\.id), ids)
                XCTAssertEqual(game.chatUnreadCount, 2)
                game.addChatLine(chat[index])
            }
            XCTAssertEqual(shown.changes, [], "Replayed as \(order).")
            game.addChatLine(try chatLine(id: "5", timestamp: 5))
            XCTAssertEqual(shown.changes, [ids + ["5"]])
            XCTAssertEqual(game.chatUnreadCount, 3)
        }
    }

    /// Those of a moment ago, and those that the lost connection missed.
    func testNewMessagesShowDuringAReplay() throws {
        let chat = try chatLines(1...6), before = chat.filter { !["3", "6"].contains($0.id) }
        let game = try makeGame(withChat: before), shown = ShownChat(of: game)
        game.resetChats()
        for number in [6, 1, 3, 2, 4, 5] { game.addChatLine(chat[number - 1]) }
        XCTAssertEqual(shown.changes, [["1", "2", "4", "5", "6"], ["1", "2", "3", "4", "5", "6"]])
        // One that came by itself can come again with the replay.
        game.addChatLine(chat[5])
        XCTAssertEqual(game.visibleChatLog.map(\.id), chat.map(\.id))
        XCTAssertEqual(game.chatUnreadCount, 6)
    }

    /// Lines that a moderator removed do not come back.
    func testLinesThatAReplayLeavesOutGoOnceNoMoreComeBack() throws {
        let chat = try chatLines(1...6)
        for (gone, unread) in [([3], 2), ([4], 2), ([6], 1), ([1, 2, 3, 4], 2), ([1, 2, 3, 4, 5, 6], 0)] {
            let left = (1...6).filter { !gone.contains($0) }.map(String.init)
            let game = try makeGame(withChat: chat, readUpTo: 4), shown = ShownChat(of: game)
            game.chatReplayPatience = 0.05
            let isOver = expectation(description: "The replay is over without \(gone).")
            let observation = game.visibleChatChanges.sink { _ in isOver.fulfill() }
            game.resetChats()
            for line in chat where left.contains(line.id) { game.addChatLine(line) }
            XCTAssertEqual(shown.changes, [])
            wait(for: [isOver], timeout: 5)
            observation.cancel()
            XCTAssertEqual(shown.changes, [left])
            XCTAssertEqual(game.chatUnreadCount, unread, "Without \(gone).")
            game.addChatLine(try chatLine(id: "7", timestamp: 7))
            XCTAssertEqual(game.chatUnreadCount, unread + 1, "Without \(gone).")
        }

        // Messages that keep coming do not put it off.
        let game = try makeGame(withChat: chat), deadline = Date() + 5
        game.chatReplayPatience = 0.1
        game.resetChats()
        var number = 7
        while game.visibleChatLog.first?.id == "1", Date() < deadline {
            game.addChatLine(try chatLine(id: "\(number)", timestamp: Double(number)))
            number += 1
            RunLoop.main.run(until: Date() + 0.02)
        }
        XCTAssertEqual(game.visibleChatLog.map(\.id), (7..<number).map(String.init))

        // Those that come back do, however slowly.
        let slow = try makeGame(withChat: chat)
        slow.chatReplayPatience = 0.2
        slow.resetChats()
        for line in chat.dropFirst() {
            RunLoop.main.run(until: Date() + 0.08)
            XCTAssertEqual(slow.visibleChatLog.count, 6, "Before line \(line.id) is back.")
            slow.addChatLine(line)
        }
    }

    /// Chat marks what it shows as read, and during a replay that is more than
    /// what is back.
    func testReadingDuringAReplayKeepsTheReadPosition() throws {
        let before = try chatLines(1...3)
        for missed in [[], try chatLines(4...5)] {
            let chat = before + missed
            for replayed in 0...before.count {
                let game = try makeGame(withChat: before)
                game.resetChats()
                missed.forEach(game.addChatLine)
                before.prefix(replayed).forEach(game.addChatLine)
                game.markAllChatAsRead()
                XCTAssertEqual(game.preferences[.lastSeenChatIdByOGSGameId]?[44], chat.last?.id)
                chat.dropFirst(replayed).forEach(game.addChatLine)
                XCTAssertEqual(game.chatUnreadCount, 0, "\(replayed) of \(chat.count) lines back.")
                game.addChatLine(try chatLine(id: "6", timestamp: 6))
                XCTAssertEqual(game.chatUnreadCount, 1, "\(replayed) of \(chat.count) lines back.")
            }
        }
    }

    /// A public game stays on its page as a guest signs in, and OGS sends its
    /// chat again. What they have read stays read, also once their overview,
    /// which doesn't list the game, has taken the stored place away.
    func testAGuestWhoSignsInKeepsWhatTheyHaveRead() throws {
        let chat = try chatLines(1...4)
        for isStored in [true, false] {
            let game = try makeGame(withChat: chat, readUpTo: 2)
            XCTAssertEqual(game.chatUnreadCount, 2)
            game.removeChatOfEarlierAccount()
            XCTAssertEqual(game.chatUnreadCount, 0)
            if !isStored { game.preferences.reset(.lastSeenChatIdByOGSGameId) }
            game.resetChats()
            chat.forEach(game.addChatLine)
            XCTAssertEqual(game.chatUnreadCount, 2, "stored: \(isStored)")
        }
    }

    func testRengoUpdateWaitsForMissingPlayersWithoutChangingOrder() {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        game.gameData?.rengo = true
        let black = OGSUser(username: "Black", id: -101)
        let white = OGSUser(username: "White", id: -102)
        let missing = OGSUser(username: "Arriving player", id: -103)
        game.playerByOGSId = [black.id: black, white.id: white]
        game.latestPlayerUpdate = OGSPlayerUpdate(
            rengoTeams: .init(black: [missing.id, black.id], white: [white.id])
        )

        XCTAssertTrue(game.hasUnresolvedRengoPlayers)
        XCTAssertNil(game.orderedRengoTeam[.black])
        XCTAssertNil(game.currentPlayer(with: .black))
        XCTAssertEqual(game.currentPlayer(with: .white)?.id, white.id)

        // A move without another team update must not forget the pending order.
        game.latestPlayerUpdate = nil
        game.mergeCachedPlayers([missing.id: missing])

        XCTAssertFalse(game.hasUnresolvedRengoPlayers)
        XCTAssertEqual(game.orderedRengoTeam[.black]?.map(\.id), [missing.id, black.id])
        XCTAssertEqual(game.currentPlayer(with: .black)?.id, missing.id)
        XCTAssertEqual(game.orderedRengoTeam[.white]?.map(\.id), [white.id])
    }

    func testRengoNewOrderReplacesPendingOrderAndRefreshesPlayerDetails() {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        game.gameData?.rengo = true
        let first = OGSUser(username: "First", id: -111)
        var second = OGSUser(username: "Second", id: -112)
        game.playerByOGSId = [first.id: first, second.id: second]
        game.latestPlayerUpdate = OGSPlayerUpdate(
            rengoTeams: .init(black: [-113, first.id], white: [second.id])
        )
        game.latestPlayerUpdate = OGSPlayerUpdate(
            rengoTeams: .init(black: [second.id, first.id], white: [])
        )
        game.playerByOGSId[-113] = OGSUser(username: "Obsolete member", id: -113)
        second.icon = "https://example.invalid/avatar.png"
        game.playerByOGSId[second.id] = second

        XCTAssertFalse(game.hasUnresolvedRengoPlayers)
        XCTAssertEqual(game.orderedRengoTeam[.black]?.map(\.id), [second.id, first.id])
        XCTAssertEqual(game.orderedRengoTeam[.black]?.first?.icon, second.icon)
        XCTAssertEqual(game.currentPlayer(with: .black)?.id, second.id)
        XCTAssertEqual(game.orderedRengoTeam[.white], [])
        XCTAssertNil(game.currentPlayer(with: .white))
    }

    func testIncompleteRengoRosterPublishesActivePlayerChanges() {
        let game = GameTests.sampleGame(ogsId: 26_268_396)
        game.gameData?.rengo = true
        let first = OGSUser(username: "First", id: -121)
        let next = OGSUser(username: "Next", id: -122)
        game.playerByOGSId = [first.id: first]
        game.latestPlayerUpdate = OGSPlayerUpdate(
            rengoTeams: .init(black: [first.id, -123], white: [])
        )
        var publications = 0
        let observation = game.objectWillChange.sink { publications += 1 }
        defer { observation.cancel() }

        game.latestPlayerUpdate = OGSPlayerUpdate(
            rengoTeams: .init(black: [next.id, -123], white: [])
        )
        XCTAssertGreaterThan(publications, 0)
        XCTAssertNil(game.currentPlayer(with: .black))
        publications = 0
        game.playerByOGSId[next.id] = next

        XCTAssertGreaterThan(publications, 0)
        XCTAssertEqual(game.currentPlayer(with: .black)?.id, next.id)
        XCTAssertNil(game.orderedRengoTeam[.black])
    }

    private func chatLine(id: String, timestamp: Double) throws -> OGSChatLine {
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(OGSChatLine.self, from: [
            "channel": "main",
            "line": [
                "chat_id": id, "date": timestamp, "player_id": 1,
                "username": "player", "body": "Hello",
            ],
        ])
    }

    static func sampleGame(ogsId: Int) -> Game {
        let fileURL = Bundle(for: GameTests.self).url(forResource: "game-\(ogsId)", withExtension: "json")!
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let ogsGame = try! decoder.decode(OGSGame.self, from: Data(contentsOf: fileURL))
        let game = Game(ogsGame: ogsGame)
        if let chatURL = Bundle.main.url(forResource: "chat-\(ogsId)", withExtension: "json") {
            if let chatLines = try? JSONSerialization.jsonObject(with: Data(contentsOf: chatURL)) as? [[String: Any]] {
                let dictDecoder = DictionaryDecoder()
                dictDecoder.keyDecodingStrategy = .convertFromSnakeCase
                for chatLine in chatLines {
                    if let line = try? dictDecoder.decode(OGSChatLine.self, from: chatLine) {
                        game.addChatLine(line)
                    }
                }
            }
        }
        return game
    }
}
