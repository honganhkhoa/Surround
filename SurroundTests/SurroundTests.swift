//
//  SurroundTests.swift
//  SurroundTests
//
//  Created by Anh Khoa Hong on 6/30/20.
//

import XCTest

final class ChatLogSnapshotTests: XCTestCase {
    func testCapturedRowsSurviveChatClearingAndReplacement() throws {
        let game = Game(
            width: 5, height: 5,
            blackName: "black", whiteName: "white", gameId: .OGS(42)
        )
        game.chatLog = [
            try chatLine(id: "first", moveNumber: 1),
            try chatLine(id: "second", moveNumber: 1),
            try chatLine(id: "third", moveNumber: 2),
        ]
        let rows = ChatLogRow.snapshot(of: game.chatLog)

        game.chatLog.removeAll()
        XCTAssertTrue(ChatLogRow.snapshot(of: game.chatLog).isEmpty)
        XCTAssertEqual(rows.map(\.chatLine.id), ["first", "second", "third"])
        XCTAssertEqual(rows.map(\.moveDividerNumber), [1, nil, 2])
        XCTAssertEqual(rows.map(\.shouldMerge), [false, true, false])

        game.chatLog = [try chatLine(id: "replacement", moveNumber: 99)]
        let replacementRows = ChatLogRow.snapshot(of: game.chatLog)
        XCTAssertEqual(replacementRows.map(\.chatLine.id), ["replacement"])
        XCTAssertEqual(replacementRows.map(\.moveDividerNumber), [99])
        XCTAssertEqual(replacementRows.map(\.shouldMerge), [false])
        // A deferred lazy-row evaluation must still use its captured content
        // and metadata, even when the new log is shorter than the old log.
        XCTAssertEqual(rows.map(\.chatLine.body), ["first", "second", "third"])
        XCTAssertEqual(rows.map(\.moveDividerNumber), [1, nil, 2])
        XCTAssertEqual(rows.map(\.shouldMerge), [false, true, false])
    }

    func testMergeAndMoveDividersRespectChatBoundaries() throws {
        let lines = [
            try chatLine(id: "first", moveNumber: 1),
            try chatLine(id: "same-author", moveNumber: 1),
            try chatLine(id: "new-author", moveNumber: 1, playerID: 2),
            try chatLine(id: "new-channel", moveNumber: 1, playerID: 2, channel: "malkovich"),
            try chatLine(id: "new-move", moveNumber: 2, playerID: 2, channel: "malkovich"),
            try chatLine(id: "no-move", moveNumber: nil, playerID: 2, channel: "malkovich"),
            try chatLine(id: "same-no-move", moveNumber: nil, playerID: 2, channel: "malkovich"),
            try chatLine(id: "resume-move", moveNumber: 2, playerID: 2, channel: "malkovich"),
            try chatLine(id: "earlier-move", moveNumber: 1, playerID: 2, channel: "malkovich"),
        ]
        let rows = ChatLogRow.snapshot(of: lines)

        XCTAssertEqual(rows.map(\.chatLine.id), lines.map(\.id))
        XCTAssertEqual(
            rows.map(\.shouldMerge),
            [false, true, false, false, false, false, true, false, false]
        )
        XCTAssertEqual(
            rows.map(\.moveDividerNumber),
            [1, nil, nil, nil, 2, nil, nil, nil, 1]
        )
    }

    /// A window's first row is the same row it is in the whole chat, so
    /// nothing moves when the lines before it join.
    func testRowsFromALaterLineMatchTheWholeChat() throws {
        let lines = [
            try chatLine(id: "first", moveNumber: 1),
            try chatLine(id: "no-move", moveNumber: nil),
            try chatLine(id: "same-no-move", moveNumber: nil),
            try chatLine(id: "resume-move", moveNumber: 1),
            try chatLine(id: "same-author", moveNumber: 1),
            try chatLine(id: "new-author", moveNumber: 1, playerID: 2),
            try chatLine(id: "new-move", moveNumber: 2, playerID: 2),
        ]
        let rows = ChatLogRow.snapshot(of: lines)
        for start in 0...lines.count {
            let window = ChatLogRow.snapshot(of: lines, from: start)
            XCTAssertEqual(window.count, lines.count - start)
            XCTAssertTrue(zip(window, rows.dropFirst(start)).allSatisfy { $0.looksLike($1) }, "from \(start)")
        }
    }

    func testARowLooksDifferentWhenWhatItDrawsChanges() throws {
        func row(_ line: OGSChatLine, divider: Int? = nil, merges: Bool = false) -> ChatLogRow {
            ChatLogRow(chatLine: line, moveDividerNumber: divider, shouldMerge: merges)
        }
        let line = try chatLine(id: "line", moveNumber: 1)
        XCTAssertTrue(row(line).looksLike(row(try chatLine(id: "line", moveNumber: 1))))
        XCTAssertFalse(row(line).looksLike(row(try chatLine(id: "other", moveNumber: 1))))
        XCTAssertFalse(row(line).looksLike(row(line, divider: 1)))
        XCTAssertFalse(row(line).looksLike(row(line, merges: true)))

        // A replay can bring a line back with the same ID and other content.
        var edited = line
        edited.body = "edited"
        XCTAssertFalse(row(line).looksLike(row(edited)))
        edited = line
        edited.isAnalysis = true
        XCTAssertFalse(row(line).looksLike(row(edited)))
        var promoted = line
        promoted.user.ranking = 31
        XCTAssertFalse(row(line).looksLike(row(promoted)))
        var shared = line
        let position = BoardPosition(width: 5, height: 5)
        shared.variation = Variation(position: position, basePosition: position, moves: [])
        XCTAssertFalse(row(line).looksLike(row(shared)))
        XCTAssertTrue(row(shared).looksLike(row(shared)))
    }

    private func chatLine(
        id: String,
        moveNumber: Int?,
        playerID: Int = 1,
        channel: String = "main"
    ) throws -> OGSChatLine {
        try makeChatLine(id: id, moveNumber: moveNumber, playerID: playerID, channel: channel)
    }
}

/// Which lines of a long chat are laid out.
final class ChatLogWindowTests: XCTestCase {
    private let batch = ChatLogWindow.batch, opening = ChatLogWindow.opening

    private func lines(_ range: Range<Int>) throws -> [OGSChatLine] {
        try range.map { try makeChatLine(id: "line-\($0)", moveNumber: nil) }
    }

    func testAShortChatIsThereInFull() throws {
        let window = ChatLogWindow()
        for count in [0, 1, opening, opening + batch - 1] {
            XCTAssertEqual(window.start(in: try lines(0..<count), anchor: nil), 0, "\(count) lines")
        }
    }

    func testALongChatStartsWithItsLatestLines() throws {
        let window = ChatLogWindow()
        XCTAssertEqual(window.start(in: try lines(0..<opening + batch), anchor: nil), batch)
        // New lines move the start one batch at a time, not one line.
        XCTAssertEqual(window.start(in: try lines(0..<opening + 2 * batch - 1), anchor: nil), batch)
        XCTAssertEqual(window.start(in: try lines(0..<opening + 2 * batch), anchor: nil), 2 * batch)
        XCTAssertEqual(window.start(in: try lines(0..<1000), anchor: nil), 1000 - opening)
    }

    func testTheWindowReachesBackToTheReadersLine() throws {
        let window = ChatLogWindow(), chat = try lines(0..<1000)
        XCTAssertEqual(window.start(in: chat, anchor: "line-400"), 400 - opening)
        XCTAssertEqual(window.start(in: chat, anchor: "line-3"), 0)
        XCTAssertEqual(window.start(in: chat, anchor: "line-990"), 990 - opening)
        XCTAssertEqual(window.start(in: chat, anchor: "gone"), 1000 - opening)
    }

    /// The UI tests' long chat is one that does not open in full.
    func testTheLongChatFixtureHasEarlierLines() throws {
        let start = ChatLogWindow().start(in: try lines(0..<SurroundUITestContract.longChatLineCount), anchor: nil)
        XCTAssertGreaterThan(start, SurroundUITestContract.longChatEarlierLine)
    }

    func testNewLinesDoNotMoveAHeldWindow() throws {
        var window = ChatLogWindow()
        window.hold(in: try lines(0..<opening + batch), anchor: nil)
        XCTAssertEqual(window.firstLineID, "line-\(batch)")
        XCTAssertEqual(window.start(in: try lines(0..<1000), anchor: nil), batch)
        // Holding it again keeps the same first line.
        window.hold(in: try lines(0..<1000), anchor: "line-990")
        XCTAssertEqual(window.firstLineID, "line-\(batch)")
    }

    func testEarlierLinesJoinOneBatchAtATime() throws {
        var window = ChatLogWindow()
        let chat = try lines(0..<opening + batch)
        XCTAssertEqual(window.start(in: chat, anchor: nil), batch)
        XCTAssertTrue(window.addEarlierLines(in: chat, anchor: nil))
        XCTAssertEqual(window.start(in: chat, anchor: nil), 0)
        XCTAssertFalse(window.addEarlierLines(in: chat, anchor: nil))

        window = ChatLogWindow()
        let longer = try lines(0..<1000)
        var starts = [window.start(in: longer, anchor: nil)]
        while window.addEarlierLines(in: longer, anchor: nil) {
            starts.append(window.start(in: longer, anchor: nil))
        }
        XCTAssertEqual(starts, Array(stride(from: 1000 - opening, through: 0, by: -batch)))
    }

    func testALongWindowMovesWithTheLatestLinesAgain() throws {
        var window = ChatLogWindow()
        window.hold(in: try lines(0..<opening + batch), anchor: nil)
        XCTAssertEqual(window.firstLineID, "line-\(batch)")
        window.follow(in: try lines(0..<batch + 3 * opening))
        XCTAssertEqual(window.firstLineID, "line-\(batch)")
        window.follow(in: try lines(0..<batch + 3 * opening + 1))
        XCTAssertNil(window.firstLineID)
        XCTAssertEqual(window.start(in: try lines(0..<batch + 3 * opening + 1), anchor: nil), batch + 2 * opening)
    }

    /// A reset empties the chat until its replay brings the first line back.
    func testAMissingFirstLineFallsBackUntilItReturns() throws {
        var window = ChatLogWindow()
        let chat = try lines(0..<1000)
        window.hold(in: chat, anchor: "line-300")
        XCTAssertEqual(window.firstLineID, "line-\(300 - opening)")

        XCTAssertEqual(window.start(in: [], anchor: "line-300"), 0)
        XCTAssertEqual(window.start(in: Array(chat.prefix(batch)), anchor: "line-300"), 0)
        XCTAssertEqual(window.start(in: chat, anchor: "line-300"), 300 - opening)

        window.hold(in: [], anchor: nil)
        XCTAssertEqual(window.firstLineID, "line-\(300 - opening)")
    }

    /// Without a first line of its own, a window would begin at another line
    /// with every change of the reader's, and the list would run on by itself.
    func testABlockThatHidesTheFirstLineMovesItToTheNextOne() throws {
        let chat = try (0..<200).map { try makeChatLine(id: "line-\($0)", moveNumber: nil, playerID: $0 % 3) }
        var window = ChatLogWindow()
        window.hold(in: chat, anchor: "line-\(opening + 60)")
        XCTAssertEqual(window.firstLineID, "line-60")

        let shown = Game.chatLines(chat, hidingPlayers: [0])
        window.begin(at: try XCTUnwrap(Game.shownChatLine(for: "line-60", in: chat, hidingPlayers: [0])).id)
        for readersLine in ["line-199", "line-110", "line-70", nil] {
            XCTAssertEqual(shown[window.start(in: shown, anchor: readersLine)].id, "line-61")
        }
        XCTAssertTrue(window.addEarlierLines(in: shown, anchor: "line-70"))
        XCTAssertEqual(shown[window.start(in: shown, anchor: "line-70")].id, "line-46", "\(batch) lines that show before it.")
    }

    func testAHiddenLineGivesWayToTheNearestOneThatShows() throws {
        let chat = try [("a", 1), ("b", 2), ("c", 2), ("d", 3)].map {
            try makeChatLine(id: $0.0, moveNumber: nil, playerID: $0.1)
        }
        func line(for id: String, hidingPlayers players: Set<Int>) -> String? {
            Game.shownChatLine(for: id, in: chat, hidingPlayers: players)?.id
        }
        XCTAssertEqual(line(for: "b", hidingPlayers: []), "b")
        XCTAssertEqual(line(for: "b", hidingPlayers: [2]), "d")
        XCTAssertEqual(line(for: "d", hidingPlayers: [3]), "c", "None after it shows.")
        XCTAssertEqual(line(for: "d", hidingPlayers: [2, 3]), "a")
        XCTAssertNil(line(for: "d", hidingPlayers: [1, 2, 3]))
        XCTAssertNil(line(for: "gone", hidingPlayers: [2]))
    }
}

/// The list's place while its content grows.
@MainActor
final class ChatLogPlaceKeeperTests: XCTestCase {
    func testTheOffsetMovesWithEarlierLinesOnly() {
        let list = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        list.contentSize = CGSize(width: 300, height: 2000)
        list.contentOffset.y = 700
        let keeper = ChatLogPlaceKeeper()
        keeper.keepPlace(in: list)

        // A new message comes in below the reader.
        list.contentSize.height = 2050
        XCTAssertEqual(list.contentOffset.y, 700)

        keeper.earlierLinesWillJoin()
        list.contentSize.height = 2550
        XCTAssertEqual(list.contentOffset.y, 1200)

        // And only for the one layout they came with.
        list.contentSize.height = 2600
        XCTAssertEqual(list.contentOffset.y, 1200)
    }

    /// Chat asks this after each batch, and stops when the reader is far
    /// enough from the first line. Without a list it must not go on.
    func testItTellsWhetherTheReaderIsNearTheTop() {
        let list = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let keeper = ChatLogPlaceKeeper()
        XCTAssertFalse(keeper.isNearTop(within: 1500))
        keeper.keepPlace(in: list)
        XCTAssertTrue(keeper.isNearTop(within: 1500), "A chat shorter than the list.")
        list.contentSize.height = 4000
        list.contentOffset.y = 1499
        XCTAssertTrue(keeper.isNearTop(within: 1500))
        keeper.earlierLinesWillJoin()
        list.contentSize.height = 4300
        XCTAssertFalse(keeper.isNearTop(within: 1500))
    }

    func testItFollowsChatIntoAnotherList() {
        let closed = UIScrollView(), open = UIScrollView()
        let keeper = ChatLogPlaceKeeper()
        keeper.keepPlace(in: closed)
        keeper.keepPlace(in: open)
        keeper.earlierLinesWillJoin()
        closed.contentSize.height = 500
        XCTAssertEqual(closed.contentOffset.y, 0)
        open.contentSize.height = 500
        XCTAssertEqual(open.contentOffset.y, 500)
    }

    /// The time to settle is for the layouts after a turn. On a slow device
    /// one of them alone can take longer than a second.
    func testABusyMainThreadDoesNotUseUpTheTimeToSettle() {
        let keeper = ChatLogPlaceKeeper()
        var settled: [String] = []
        let expectation = expectation(description: "The list has settled.")
        keeper.listWillSettle { settled.append("sent again before") }
        keeper.listWillSettle { settled.append("touched") }
        keeper.listHasSettled()
        XCTAssertFalse(keeper.isSettling)
        keeper.listWillSettle {
            settled.append("left alone")
            expectation.fulfill()
        }

        Thread.sleep(forTimeInterval: 1.2)
        RunLoop.main.run(until: .now + 0.2)
        XCTAssertTrue(keeper.isSettling)

        wait(for: [expectation], timeout: 10)
        XCTAssertFalse(keeper.isSettling)
        XCTAssertEqual(settled, ["left alone"])
    }
}

private func makeChatLine(
    id: String,
    moveNumber: Int?,
    playerID: Int = 1,
    channel: String = "main"
) throws -> OGSChatLine {
    var line: [String: Any] = [
        "chat_id": id, "date": 1, "player_id": playerID,
        "username": "player", "body": id,
    ]
    line["move_number"] = moveNumber
    let data = try JSONSerialization.data(withJSONObject: [
        "channel": channel, "line": line,
    ])
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(OGSChatLine.self, from: data)
}
