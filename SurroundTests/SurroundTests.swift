//
//  SurroundTests.swift
//  SurroundTests
//
//  Created by Anh Khoa Hong on 6/30/20.
//

import SwiftUI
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

    /// Chat reopened at the reader's line, 950 of 1,000, while a replay had
    /// brought back only the first 20. Held then, the window would keep them
    /// and all that follow: it waits for the reader's line.
    func testTheWindowWaitsForTheReadersLineThatAReplayBringsBack() throws {
        var window = ChatLogWindow()
        let chat = try lines(0..<1000)
        for count in 20...chat.count {
            window.keep("line-950", in: Array(chat.prefix(count)))
            if count == 950 { XCTAssertNil(window.firstLineID, "Not before the reader's line is back.") }
        }
        XCTAssertEqual(window.firstLineID, "line-\(950 - opening)")
        XCTAssertEqual(chat.count - window.start(in: chat, anchor: "line-950"), 1000 - 950 + opening)
    }

    /// Chat reopened at the reader's line while a replay had brought back only
    /// the latest lines. Out of order, the reader's line can come after them,
    /// and the lines before it later still.
    func testTheWindowHoldsAsManyLinesBeforeTheReadersLineAsComeBack() throws {
        var window = ChatLogWindow()
        let chat = try lines(0..<200), latest = Array(chat.suffix(opening))
        window.keep("line-120", in: latest)
        XCTAssertNil(window.firstLineID, "Not held without the reader's line.")
        window.keep("line-120", in: [chat[120]] + latest)
        XCTAssertEqual(window.firstLineID, "line-120", "No line before it is back yet.")
        window.keep("line-120", in: Array(chat[100...]))
        XCTAssertEqual(window.firstLineID, "line-100")
        window.keep("line-120", in: chat)
        XCTAssertEqual(window.firstLineID, "line-\(120 - opening)")
        window.keep("line-120", in: chat + (try lines(200..<300)))
        XCTAssertEqual(window.firstLineID, "line-\(120 - opening)", "New lines do not move it.")
    }

    /// Lines 0 to 19 replayed, then the reader's line, 950 of 1,000, then all
    /// the others: held at line 0, the window would lay out every line.
    func testAReplayOutOfOrderLaysOutOnlyTheLinesAroundTheReadersLine() throws {
        var window = ChatLogWindow()
        let chat = try lines(0..<1000)
        window.keep("line-950", in: Array(chat.prefix(20)) + [chat[950]])
        XCTAssertEqual(window.firstLineID, "line-0")
        window.keep("line-950", in: Array(chat.prefix(500)) + [chat[950]])
        XCTAssertEqual(window.firstLineID, "line-\(500 - opening)")
        window.keep("line-950", in: Array(chat.prefix(951)))
        window.keep("line-950", in: chat)
        XCTAssertEqual(window.firstLineID, "line-\(950 - opening)")
        XCTAssertEqual(chat.count - window.start(in: chat, anchor: "line-950"), 1000 - 950 + opening)
    }

    /// Once the reader moves, or earlier lines join, the window stays as it
    /// is laid out: lines that come back before the reader's line join it.
    func testTheWindowStaysAsItIsOnceTheReaderMoves() throws {
        let chat = try lines(0..<1000), early = Array(chat.prefix(100)) + [chat[950]]
        var window = ChatLogWindow()
        window.keep("line-950", in: early)
        XCTAssertEqual(window.firstLineID, "line-\(100 - opening)")
        XCTAssertTrue(window.holdsAroundTheReadersLine)
        window.hold(in: early, anchor: "line-950")
        XCTAssertFalse(window.holdsAroundTheReadersLine)
        window.keep("line-950", in: chat)
        XCTAssertEqual(window.firstLineID, "line-\(100 - opening)", "Held by the reader.")

        window = ChatLogWindow()
        window.keep("line-950", in: early)
        XCTAssertTrue(window.addEarlierLines(in: early, anchor: "line-950"))
        window.keep("line-950", in: chat)
        XCTAssertEqual(window.firstLineID, "line-\(100 - opening - batch)", "Earlier lines joined.")
    }

    /// Held after the reader's line, by a block or by the reader before a
    /// reconnect, a window reaches back to the reader's line.
    func testAWindowHeldAfterTheReadersLineReachesBackToIt() throws {
        let chat = try lines(0..<200)
        var window = ChatLogWindow()
        window.begin(at: "line-150")
        window.keep("line-170", in: chat)
        XCTAssertEqual(window.firstLineID, "line-150", "A line the window holds.")
        window.keep("line-150", in: chat)
        XCTAssertEqual(window.firstLineID, "line-150", "The first line held.")
        window.keep("gone", in: chat)
        XCTAssertEqual(window.firstLineID, "line-150")
        window.keep("line-120", in: Array(chat.prefix(140)))
        XCTAssertEqual(window.firstLineID, "line-150", "The first line held is not back yet.")
        window.keep("line-120", in: chat)
        XCTAssertEqual(window.firstLineID, "line-\(120 - opening)")

        let unheld = ChatLogWindow()
        XCTAssertEqual(
            unheld.start(in: chat, anchor: "line-120"), 120 - opening,
            "Without a first line, the window finds the reader's line itself."
        )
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

/// Who moved Chat's list to its end or away from it.
final class GameChatEndTests: XCTestCase {
    /// A list 400 points tall over 2,000 points of messages.
    private func end(
        at offset: CGFloat, contentHeight: CGFloat = 2000, height: CGFloat = 400, bottomInset: CGFloat = 0
    ) -> GameChatEnd {
        GameChatEnd(
            offset: offset, contentHeight: contentHeight, containerSize: CGSize(width: 300, height: height),
            contentInsets: UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        )
    }

    func testTheEndIsReachedWithTheSpaceBelowTheLatestMessage() {
        XCTAssertTrue(end(at: 1600).isReached)
        XCTAssertTrue(end(at: 1592).isReached, "8 points short of the end.")
        XCTAssertFalse(end(at: 1500).isReached)
        XCTAssertFalse(end(at: 0).isReached)
    }

    /// The status bar's scroll to the top reports no scroll phase on iOS 18
    /// and 26. A list that follows the latest message settles for a second
    /// after each new one, and Chat moves it then only to its end.
    func testALeftEndOfAListThatFollowsNewLinesIsTheReadersMoveAlsoWhileItSettles() {
        for settling in [false, true] {
            XCTAssertTrue(
                end(at: 0).isReadersMove(from: end(at: 1600), interacting: false, settling: settling, followsNewLines: true),
                "Settling: \(settling)."
            )
        }
    }

    func testChatsOwnMovesAreNotTheReaders() {
        // A new message lengthens the list below a reader at its end, and the
        // list follows it down.
        let longer = end(at: 1600, contentHeight: 2050)
        XCTAssertFalse(longer.isReadersMove(from: end(at: 1600), interacting: false, settling: true, followsNewLines: true))
        XCTAssertFalse(
            end(at: 1650, contentHeight: 2050).isReadersMove(from: longer, interacting: false, settling: true, followsNewLines: true)
        )
        // A list that turns moves a moment after each new size, also away
        // from its end, and Chat sends it back there.
        XCTAssertFalse(end(at: 1500).isReadersMove(from: end(at: 1600), interacting: false, settling: true, followsNewLines: false))
        // The reader's line goes back to the top while the list settles, near
        // the end of the chat.
        XCTAssertFalse(end(at: 1600).isReadersMove(from: end(at: 1500), interacting: false, settling: true, followsNewLines: false))
    }

    func testASettledListMovesOnlyForTheReader() {
        XCTAssertTrue(end(at: 1600).isReadersMove(from: end(at: 1500), interacting: false, settling: false, followsNewLines: false))
        XCTAssertTrue(end(at: 1500).isReadersMove(from: end(at: 1600), interacting: false, settling: false, followsNewLines: false))
        XCTAssertTrue(
            end(at: 1500).isReadersMove(from: end(at: 1600), interacting: true, settling: true, followsNewLines: false),
            "A finger on the list."
        )
        XCTAssertFalse(end(at: 1500).isReadersMove(from: nil, interacting: false, settling: false, followsNewLines: false))
        // The keyboard or a turn changes a size: of the messages, of the
        // list, or of the space at its bottom.
        let resized = [
            end(at: 1500, contentHeight: 2100), end(at: 1200, height: 300), end(at: 1200, bottomInset: 300),
        ]
        for moved in resized {
            XCTAssertFalse(moved.isReached)
            XCTAssertFalse(moved.isReadersMove(from: end(at: 1600), interacting: false, settling: true, followsNewLines: true))
        }
    }

    /// A new message lengthened the list, and in the same frame the status
    /// bar began its scroll to the top: the list was short of its end before
    /// the reader's next step took it further away.
    func testAnyMoveAwayFromTheEndOfAListThatFollowsNewLinesIsTheReaders() {
        let lengthened = end(at: 1600, contentHeight: 2074)
        XCTAssertFalse(lengthened.isReached)
        XCTAssertTrue(
            end(at: 1400, contentHeight: 2074).isReadersMove(from: lengthened, interacting: false, settling: true, followsNewLines: true)
        )
        XCTAssertFalse(
            end(at: 1674, contentHeight: 2074).isReadersMove(from: lengthened, interacting: false, settling: true, followsNewLines: true),
            "Chat's scroll to the new message."
        )
        XCTAssertFalse(
            end(at: 1592).isReadersMove(from: end(at: 1600), interacting: false, settling: true, followsNewLines: true),
            "Chat leaves the space below the latest message."
        )
        XCTAssertFalse(
            end(at: 1400, contentHeight: 2074).isReadersMove(from: lengthened, interacting: false, settling: true, followsNewLines: false),
            "After a turn the list moves by itself."
        )
    }

    func testEarlierLinesLeaveTheListAsFarFromItsEnd() {
        XCTAssertEqual(end(at: 1500).withEarlierLines(300), end(at: 1800, contentHeight: 2300))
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

    /// After a new line, Chat moves a list that follows it only to its end.
    /// A turn or the keyboard moves it too, and so does Chat when it settles
    /// for another reason that the new line comes into.
    func testItSettlesForNewLinesOnlyWhileNothingElseMovesTheList() {
        let keeper = ChatLogPlaceKeeper()
        keeper.listWillSettle(forNewLines: true) {}
        XCTAssertTrue(keeper.settlesForNewLines)
        keeper.listWillSettle(forNewLines: true) {}
        XCTAssertTrue(keeper.settlesForNewLines, "Another new line.")
        keeper.listWasResized()
        XCTAssertFalse(keeper.settlesForNewLines, "A turn.")
        keeper.listWillSettle(forNewLines: true) {}
        XCTAssertFalse(keeper.settlesForNewLines, "A new line while the list settles after a turn.")
        keeper.listHasSettled()
        keeper.listWillSettle(forNewLines: true) {}
        XCTAssertTrue(keeper.settlesForNewLines, "A new line once the list has settled.")
        keeper.listWillSettle {}
        XCTAssertFalse(keeper.settlesForNewLines, "Sent to a line.")
        keeper.listHasSettled()
        keeper.listWillSettle(forNewLines: true) {}
        keeper.listHasSettled()
        XCTAssertFalse(keeper.settlesForNewLines, "A touch.")
    }

    /// After a turn, or as Chat opens, the list can move without the reader
    /// for a second. New lines that come faster keep it settling, but not for
    /// that reason: a second on, leaving the end is the reader's doing again.
    func testNewLinesDoNotMakeTheSecondAfterATurnLonger() throws {
        let keeper = ChatLogPlaceKeeper()
        keeper.listWasResized()
        keeper.listWillSettle {}
        let turned = Date.now
        var since: TimeInterval?
        while since == nil, Date.now < turned + 10 {
            keeper.listWillSettle(forNewLines: true) {}
            if keeper.settlesForNewLines { since = Date.now.timeIntervalSince(turned) }
            RunLoop.main.run(until: .now + 0.4)
        }
        let time = try XCTUnwrap(since, "New lines every 0.4 s kept the turn's reason for 10 s.")
        XCTAssertGreaterThanOrEqual(time, 1)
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

    /// A list 400 points tall over `height` points of messages, told of once.
    private func makeList(height: CGFloat = 2000, at offset: CGFloat, keptBy keeper: ChatLogPlaceKeeper) -> UIScrollView {
        let list = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        list.contentSize = CGSize(width: 300, height: height)
        keeper.keepPlace(in: list)
        _ = moves(of: keeper) { list.contentOffset.y = offset }
        return list
    }

    /// What the keeper tells of `changes`, all made in one turn of the main
    /// thread.
    private func moves(of keeper: ChatLogPlaceKeeper, during changes: () -> Void) -> [ChatLogPlaceKeeper.Move] {
        var moves: [ChatLogPlaceKeeper.Move] = []
        let subscription = keeper.moves.sink { moves.append($0) }
        changes()
        RunLoop.main.run(until: .now + 0.05)
        subscription.cancel()
        return moves
    }

    private func isReadersMove(_ move: ChatLogPlaceKeeper.Move?) -> Bool {
        move.map { $0.end.isReadersMove(from: $0.old, interacting: false, settling: false, followsNewLines: false) } ?? false
    }

    /// SwiftUI ran at most two of its reports of the list's geometry in a
    /// frame and dropped the rest: the reader's return to the end went
    /// untold. The keeper tells each turn's last place, and every turn's.
    func testItTellsWhereTheListIsAfterEachTurnOfTheMainThread() throws {
        let keeper = ChatLogPlaceKeeper(), list = makeList(at: 100, keptBy: keeper)
        let told = moves(of: keeper) {
            list.contentOffset.y = 900
            list.contentOffset.y = 1200
            list.contentOffset.y = 1600
        }
        XCTAssertEqual(told.count, 1)
        let move = try XCTUnwrap(told.first)
        XCTAssertFalse(try XCTUnwrap(move.old).isReached)
        XCTAssertTrue(move.end.isReached)
        XCTAssertTrue(isReadersMove(move), "Without a touch, as VoiceOver or the keys of a keyboard move it.")

        var steps: [ChatLogPlaceKeeper.Move] = []
        for offset in [1500, 1400, 1300] as [CGFloat] {
            steps += moves(of: keeper) { list.contentOffset.y = offset }
        }
        XCTAssertEqual(steps.map(\.end.distance), [100, 200, 300])
        XCTAssertTrue(moves(of: keeper) { list.contentOffset.y = 1300 }.isEmpty, "Nothing moved.")
    }

    /// Earlier lines join as the reader goes back to the end, in the same
    /// turn: the list goes down with them, which is no move of the reader's,
    /// and the reader's move is told as it was.
    func testEarlierLinesDoNotHideAMoveOfTheReadersInTheSameTurn() throws {
        for linesJoinFirst in [false, true] {
            let keeper = ChatLogPlaceKeeper(), list = makeList(at: 100, keptBy: keeper)
            let told = moves(of: keeper) {
                if !linesJoinFirst { list.contentOffset.y = 1600 }
                keeper.earlierLinesWillJoin()
                list.contentSize.height = 2500
                if linesJoinFirst { list.contentOffset.y = 2100 }
            }
            XCTAssertEqual(list.contentOffset.y, 2100)
            XCTAssertEqual(told.count, 1)
            XCTAssertTrue(told.first?.end.isReached == true)
            XCTAssertTrue(isReadersMove(told.first), "Earlier lines first: \(linesJoinFirst).")
        }

        let keeper = ChatLogPlaceKeeper(), list = makeList(at: 100, keptBy: keeper)
        XCTAssertTrue(moves(of: keeper) {
            keeper.earlierLinesWillJoin()
            list.contentSize.height = 2500
        }.isEmpty, "Earlier lines alone.")
        XCTAssertEqual(list.contentOffset.y, 600)
    }

    /// A layout sets the list's sizes and its offset one after the other, in
    /// either order: as SwiftUI keeps a list that follows at its end.
    func testALayoutThatMovesTheListWithItsContentIsNotTheReaders() {
        let keeper = ChatLogPlaceKeeper(), list = makeList(at: 1592, keptBy: keeper)
        let sizeFirst = moves(of: keeper) {
            list.contentSize.height = 2074
            list.contentOffset.y = 1666
        }
        XCTAssertEqual(sizeFirst.count, 1)
        XCTAssertFalse(isReadersMove(sizeFirst.first))
        let offsetFirst = moves(of: keeper) {
            list.contentOffset.y = 1740
            list.contentSize.height = 2148
        }
        XCTAssertEqual(offsetFirst.count, 1)
        XCTAssertFalse(isReadersMove(offsetFirst.first))
    }

    /// A turn or the keyboard that the list itself tells of: for a second it
    /// can move without the reader, also while new lines come.
    func testAChangeOfTheListsSizeKeepsItFromSettlingForNewLines() {
        let keeper = ChatLogPlaceKeeper(), list = makeList(at: 1592, keptBy: keeper)
        keeper.listWillSettle(forNewLines: true) {}
        XCTAssertTrue(keeper.settlesForNewLines)
        _ = moves(of: keeper) { list.contentOffset.y = 1590 }
        XCTAssertTrue(keeper.settlesForNewLines, "A move of the list alone.")
        _ = moves(of: keeper) {
            list.frame.size = CGSize(width: 600, height: 300)
            list.contentOffset.y = 1690
        }
        XCTAssertFalse(keeper.settlesForNewLines)
        keeper.listHasSettled()
    }

    /// Where the list was before Chat went away tells nothing of the reader.
    func testAListThatShowsAgainStartsOver() {
        let keeper = ChatLogPlaceKeeper(), list = makeList(at: 100, keptBy: keeper)
        keeper.listAppears()
        let told = moves(of: keeper) { list.contentOffset.y = 1600 }
        XCTAssertEqual(told.count, 1)
        XCTAssertNil(told.first?.old)
        XCTAssertFalse(isReadersMove(told.first))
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
