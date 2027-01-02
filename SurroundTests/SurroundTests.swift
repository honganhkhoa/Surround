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
        #if targetEnvironment(macCatalyst)
        let padding = rows.map { GameChatMetrics.spaceBeforeMessage($0, firstID: lines.first?.id) }
        XCTAssertEqual(padding, [0, 2, 6, 6, 0, 6, 2, 6, 0])
        XCTAssertEqual(GameChatMetrics.spaceBeforeMessage(rows[5], firstID: rows[5].chatLine.id), 0)
        #endif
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

    /// Each sent a second after the one before.
    private func lines(_ range: Range<Int>) throws -> [OGSChatLine] {
        try range.map { try makeChatLine(id: "line-\($0)", moveNumber: nil, date: $0) }
    }

    private func anchor(_ number: Int) -> ChatLogAnchor {
        ChatLogAnchor(lineID: "line-\(number)", timestamp: Date(timeIntervalSince1970: Double(number)))
    }

    /// A window opened at a line, or kept there before the lines changed.
    private func window(at number: Int, in lines: [OGSChatLine]) -> ChatLogWindow {
        var window = ChatLogWindow()
        window.keep(anchor(number), in: lines)
        return window
    }

    func testAShortChatIsThereInFull() throws {
        let window = ChatLogWindow()
        for count in [0, 1, opening, opening + batch - 1] {
            XCTAssertEqual(window.start(in: try lines(0..<count), readingAnchor: nil), 0, "\(count) lines")
        }
    }

    func testALongChatStartsWithItsLatestLines() throws {
        let window = ChatLogWindow()
        XCTAssertEqual(window.start(in: try lines(0..<opening + batch), readingAnchor: nil), batch)
        // New lines move the start one batch at a time, not one line.
        XCTAssertEqual(window.start(in: try lines(0..<opening + 2 * batch - 1), readingAnchor: nil), batch)
        XCTAssertEqual(window.start(in: try lines(0..<opening + 2 * batch), readingAnchor: nil), 2 * batch)
        XCTAssertEqual(window.start(in: try lines(0..<1000), readingAnchor: nil), 1000 - opening)
    }

    func testTheWindowReachesBackToTheReadersLine() throws {
        let window = ChatLogWindow(), chat = try lines(0..<1000)
        XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(400)), 400 - opening)
        XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(3)), 0)
        XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(990)), 990 - opening)
        XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(1000)), 1000 - opening, "Neither it nor a later one is there.")
    }

    /// The UI tests' long chat is one that does not open in full.
    func testTheLongChatFixtureHasEarlierLines() throws {
        let start = ChatLogWindow().start(in: try lines(0..<SurroundUITestContract.longChatLineCount), readingAnchor: nil)
        XCTAssertGreaterThan(start, SurroundUITestContract.longChatEarlierLine)
    }

    func testNewLinesDoNotMoveAHeldWindow() throws {
        var window = ChatLogWindow()
        let chat = try lines(0..<1000)
        window.hold(in: Array(chat.prefix(opening + batch)), readingAnchor: nil)
        XCTAssertTrue(window.isHeld(in: chat))
        for count in [opening + batch, opening + 2 * batch, 1000] {
            XCTAssertEqual(window.start(in: Array(chat.prefix(count)), readingAnchor: nil), batch, "\(count) lines")
        }
        // Holding it again keeps the same first line, and so does the reader
        // who goes on to other lines.
        window.hold(in: chat, readingAnchor: anchor(990))
        for number in [990, 400, 12, 10] {
            window.keep(anchor(number), in: chat)
            XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(number)), batch, "At line \(number).")
        }
    }

    func testEarlierLinesJoinOneBatchAtATime() throws {
        var window = ChatLogWindow()
        let chat = try lines(0..<opening + batch)
        XCTAssertEqual(window.start(in: chat, readingAnchor: nil), batch)
        XCTAssertTrue(window.addEarlierLines(in: chat, readingAnchor: nil))
        XCTAssertEqual(window.start(in: chat, readingAnchor: nil), 0)
        XCTAssertFalse(window.addEarlierLines(in: chat, readingAnchor: nil))

        let longer = try lines(0..<1000)
        for opened in [ChatLogWindow(), self.window(at: 990, in: longer)] {
            var window = opened
            var starts = [window.start(in: longer, readingAnchor: nil)]
            while window.addEarlierLines(in: longer, readingAnchor: nil) {
                starts.append(window.start(in: longer, readingAnchor: nil))
            }
            XCTAssertEqual(starts, Array(stride(from: starts[0], through: 0, by: -batch)))
        }
    }

    func testALongWindowMovesWithTheLatestLinesAgain() throws {
        var window = ChatLogWindow()
        window.hold(in: try lines(0..<opening + batch), readingAnchor: nil)
        let long = try lines(0..<batch + 3 * opening), longer = try lines(0..<batch + 3 * opening + 1)
        window.follow(in: long)
        XCTAssertEqual(window.start(in: long, readingAnchor: nil), batch)
        window.follow(in: longer)
        XCTAssertFalse(window.isHeld(in: longer))
        XCTAssertEqual(window.start(in: longer, readingAnchor: nil), batch + 2 * opening)
    }

    /// The chat can go and come back line by line. The window begins where it
    /// did once the reader's line is there.
    func testAReplayBringsBackTheWindowAsItWas() throws {
        let chat = try lines(0..<1000)
        var window = window(at: 300, in: chat)
        XCTAssertTrue(window.addEarlierLines(in: chat, readingAnchor: anchor(300)))
        for count in [0, batch, opening + batch, 300] {
            let replayed = Array(chat.prefix(count))
            window.keep(anchor(300), in: replayed)
            XCTAssertTrue(window.isWaiting(in: replayed))
            XCTAssertLessThan(count - window.start(in: replayed, readingAnchor: anchor(300)), opening + batch, "\(count) lines back")
        }
        XCTAssertFalse(window.isWaiting(in: chat))
        XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(300)), 300 - opening - batch)
    }

    /// Chat reopened at the reader's line, 950 of 1,000, while a replay had
    /// brought back only the first 20. Held by one of those, the window would
    /// keep them and all that follow: it waits for the reader's line.
    func testTheWindowWaitsForTheReadersLineThatAReplayBringsBack() throws {
        let chat = try lines(0..<1000)
        var window = window(at: 950, in: Array(chat.prefix(20)))
        for count in 20...chat.count {
            let replayed = Array(chat.prefix(count))
            XCTAssertEqual(window.isWaiting(in: replayed), count <= 950, "\(count) lines back")
            let rows = count - window.start(in: replayed, readingAnchor: anchor(950))
            XCTAssertLessThanOrEqual(rows, 1000 - 950 + opening, "\(count) lines back")
            window.keep(anchor(950), in: replayed)
        }
        XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(950)), 950 - opening)
    }

    /// Chat reopened at the reader's line while a replay had brought back only
    /// the latest lines. Out of order, the reader's line can come after them,
    /// and the lines before it later still.
    func testTheWindowHoldsAsManyLinesBeforeTheReadersLineAsComeBack() throws {
        let chat = try lines(0..<200), latest = Array(chat.suffix(opening))
        var window = window(at: 120, in: latest)
        for (replayed, start) in [
            (latest, 0), ([chat[120]] + latest, 0), (Array(chat[100...]), 0), (chat, 120 - opening),
            (chat + (try lines(200..<300)), 120 - opening),
        ] {
            window.keep(anchor(120), in: replayed)
            XCTAssertEqual(window.start(in: replayed, readingAnchor: anchor(120)), start, "\(replayed.count) lines back")
        }
    }

    /// The first 100 lines replayed, then the reader's, 950 of 1,000, then
    /// after a pause all the others. Earlier lines join in the pause, or the
    /// reader goes on by a few lines: held by an early line, the window would
    /// lay out every line after it.
    func testAReplayOutOfOrderLaysOutOnlyTheLinesAroundTheReadersLine() throws {
        let chat = try lines(0..<1000), early = Array(chat.prefix(100)) + [chat[950]]
        let before = window(at: 950, in: chat)
        XCTAssertEqual(before.start(in: early, readingAnchor: anchor(950)), 100 - opening)
        XCTAssertEqual(before.start(in: chat, readingAnchor: anchor(950)), 950 - opening)

        var paused = before
        XCTAssertFalse(paused.isWaiting(in: early), "Earlier lines can join.")
        XCTAssertTrue(paused.addEarlierLines(in: early, readingAnchor: anchor(950)))
        XCTAssertEqual(paused.start(in: early, readingAnchor: anchor(950)), 100 - opening - batch)
        paused.keep(anchor(950), in: early)
        XCTAssertEqual(paused.start(in: chat, readingAnchor: anchor(950)), 950 - opening - batch)

        let later = early + chat[951...]
        paused.keep(anchor(953), in: later)
        XCTAssertEqual(paused.start(in: later, readingAnchor: anchor(953)), 100 - opening - batch, "Nothing moves as the reader goes on.")
        XCTAssertEqual(paused.start(in: chat, readingAnchor: anchor(953)), 950 - opening - batch)
    }

    /// A moderator removed the reader's line, and the replay leaves it out.
    func testTheNextLineStandsInForOneThatAReplayLeavesOut() throws {
        let chat = try lines(0..<1000), window = window(at: 400, in: chat)
        func replayed(_ count: Int, leavingOut gone: Range<Int>) -> [OGSChatLine] {
            chat.prefix(count).enumerated().filter { !gone.contains($0.offset) }.map(\.element)
        }
        XCTAssertTrue(window.isWaiting(in: replayed(400, leavingOut: 400..<401)))
        for (count, gone) in [(402, 400..<401), (1000, 400..<401), (1000, 400..<405), (1000, 380..<401)] {
            let lines = replayed(count, leavingOut: gone)
            XCTAssertEqual(anchor(400).index(in: lines).map { lines[$0].id }, "line-\(gone.upperBound)")
            XCTAssertFalse(window.isWaiting(in: lines), "Earlier lines can join again.")
            XCTAssertEqual(window.start(in: lines, readingAnchor: anchor(400)), gone.lowerBound - opening)
        }
        // It was only late, and the reader goes back to it.
        XCTAssertEqual(anchor(400).index(in: chat), 400)
        // The last line of the chat: the next message to come stands in.
        XCTAssertNil(anchor(999).index(in: replayed(1000, leavingOut: 999..<1000)))
        XCTAssertEqual(anchor(999).index(in: replayed(1000, leavingOut: 999..<1000) + (try lines(1000..<1001))), 999)
    }

    /// OGS counts in seconds, and lines can share one. Those before the
    /// reader's line never stand in for it.
    func testOnlyALineAfterTheReadersStandsInForItAmongThoseOfItsSecond() throws {
        let chat = try [1, 2, 2, 2, 2, 3].enumerated().map { try makeChatLine(id: "line-\($0)", moveNumber: nil, playerID: $0, date: $1) }
        let anchor = ChatLogAnchor(chat[3], in: chat)
        func line(without gone: Set<Int>) -> String? {
            let lines = chat.filter { !gone.contains($0.user.id) }
            return anchor.index(in: lines).map { lines[$0].id }
        }
        XCTAssertEqual(line(without: []), "line-3")
        XCTAssertEqual(line(without: [3]), "line-4")
        XCTAssertEqual(line(without: [2, 3, 4]), "line-5")
        XCTAssertNil(line(without: [3, 4, 5]), "The chat ends before it.")

        // So does the latest line, which holds a window that the reader leaves.
        var window = ChatLogWindow()
        window.hold(in: Array(chat[...3]), readingAnchor: nil)
        XCTAssertTrue(window.isWaiting(in: Array(chat[...2])))
        XCTAssertFalse(window.isWaiting(in: Array(chat[...2]) + [chat[4]]))
    }

    /// Chat takes the reader's line back to the top where it moved. A new
    /// message leaves it, and the list, where they are.
    func testOnlyLinesBeforeTheReadersMoveIt() throws {
        let chat = try lines(0..<100), anchor = anchor(60)
        XCTAssertFalse(anchor.isMoved(from: chat, to: chat + (try lines(100..<101))), "A new message.")
        XCTAssertFalse(anchor.isMoved(from: Array(chat[...60]), to: chat), "The lines after it.")
        XCTAssertTrue(anchor.isMoved(from: Array(chat[..<20]) + [chat[60]], to: Array(chat[...20]) + [chat[60]]), "One before it.")
        XCTAssertTrue(anchor.isMoved(from: chat, to: []), "A reset.")
        XCTAssertTrue(anchor.isMoved(from: Array(chat[..<60]), to: Array(chat[...60])), "It is back.")
        XCTAssertTrue(anchor.isMoved(from: Array(chat[..<60]), to: Array(chat[..<60]) + [chat[61]]), "The next one stands in.")
        XCTAssertTrue(anchor.isMoved(from: Array(chat[..<60]) + [chat[61]], to: Array(chat[...61])), "It came back later.")
    }

    /// Held by the latest message as the reader left it, the window reaches
    /// back to a line before it at which Chat opens again.
    func testAWindowHeldAfterTheReadersLineReachesBackToIt() throws {
        let chat = try lines(0..<200)
        var window = ChatLogWindow()
        window.hold(in: chat, readingAnchor: nil)
        window.keep(anchor(170), in: chat)
        XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(170)), 150, "A line the window holds.")
        window.keep(anchor(120), in: chat)
        XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(120)), 120 - opening)
        XCTAssertEqual(
            ChatLogWindow().start(in: chat, readingAnchor: anchor(120)), 120 - opening,
            "Not held, the window finds the reader's line itself."
        )
    }

    /// Held by no line, a window would begin at another one with every change
    /// of the reader's, and the list would run on by itself.
    func testABlockThatHidesTheLineThatHoldsTheWindow() throws {
        let chat = try (0..<200).map { try makeChatLine(id: "line-\($0)", moveNumber: nil, playerID: $0 % 3, date: $0) }
        var window = window(at: 111, in: chat)
        XCTAssertEqual(window.start(in: chat, readingAnchor: anchor(111)), 111 - opening)

        let shown = chat.filter { $0.user.id != 0 }
        let start = try XCTUnwrap(shown.firstIndex { $0.id == "line-112" }) - opening
        for number in [199, 112, 70] {
            XCTAssertEqual(window.start(in: shown, readingAnchor: anchor(number)), start)
        }
        XCTAssertTrue(window.isHeld(in: shown))
        XCTAssertTrue(window.addEarlierLines(in: shown, readingAnchor: anchor(70)))
        XCTAssertEqual(window.start(in: shown, readingAnchor: anchor(70)), start - batch, "\(batch) lines that show before it.")
    }

    func testAHiddenLineGivesWayToTheNextOneThatShows() throws {
        let chat = try (0..<4).map { try makeChatLine(id: "line-\($0)", moveNumber: nil, playerID: [1, 2, 2, 3][$0], date: $0) }
        func line(for number: Int, hidingPlayers players: Set<Int>) -> String? {
            let shown = chat.filter { !players.contains($0.user.id) }
            return anchor(number).index(in: shown).map { shown[$0].id }
        }
        XCTAssertEqual(line(for: 1, hidingPlayers: []), "line-1")
        XCTAssertEqual(line(for: 1, hidingPlayers: [2]), "line-3")
        XCTAssertEqual(line(for: 0, hidingPlayers: [1, 2]), "line-3")
        XCTAssertNil(line(for: 3, hidingPlayers: [3]), "The chat ends before it.")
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

    /// SwiftUI reports the lines at the old offset before the list has moved
    /// on with those that join above. A swipe that stopped there left Chat
    /// with a place some 10 messages too early, and Chat opened there again.
    func testLinesReportedBeforeTheListMovesOnAreNotOnScreen() {
        let list = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        list.contentSize = CGSize(width: 300, height: 2000)
        list.contentOffset.y = 1490
        let keeper = ChatLogPlaceKeeper()
        keeper.keepPlace(in: list)
        XCTAssertEqual(keeper.linesOnScreen(reported: ["209", "210"]), ["209", "210"])

        // More than one report can come before the list moves on.
        keeper.earlierLinesWillJoin()
        XCTAssertNil(keeper.linesOnScreen(reported: ["198", "199"]))
        XCTAssertNil(keeper.linesOnScreen(reported: ["199", "200"]))

        list.contentSize.height = 2800
        XCTAssertEqual(list.contentOffset.y, 2290)
        XCTAssertEqual(keeper.linesOnScreen(reported: ["208", "209"]), ["208", "209"])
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

    /// The keyboard changes the list's height. UIKit tells of that as a change
    /// of the offset, also where the offset stays as it was.
    func testAChangeOfTheListsHeightAloneIsTold() {
        let keeper = ChatLogPlaceKeeper(), list = makeList(at: 100, keptBy: keeper)
        let resized = moves(of: keeper) { list.frame.size.height = 300 }
        XCTAssertEqual(resized.count, 1)
        XCTAssertFalse(isReadersMove(resized.first))
        XCTAssertTrue(isReadersMove(moves(of: keeper) { list.contentOffset.y = 1700 }.first), "One jump to the end.")
        keeper.listHasSettled()
    }

    /// Chat opens with a list that is laid out already. The first move, in one
    /// step to the end as with the keys of a keyboard, is the reader's.
    func testTheFirstMoveStartsFromWhereTheListWasLaidOut() {
        let list = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        list.contentSize = CGSize(width: 300, height: 2000)
        list.contentOffset.y = 700
        let keeper = ChatLogPlaceKeeper()
        keeper.keepPlace(in: UIScrollView())
        keeper.keepPlace(in: list)
        let told = moves(of: keeper) { list.contentOffset.y = 1600 }
        XCTAssertEqual(told.count, 1)
        XCTAssertEqual(told.first?.old?.distance, 900)
        XCTAssertTrue(isReadersMove(told.first))
    }

    /// A keeper counts its second in steps, so it is longer on a busy device.
    /// This waits for another keeper's, which ends with one that began just
    /// before, or a moment apart.
    private func waitForAKeepersSecond() {
        let isOver = expectation(description: "The second is over.")
        ChatLogPlaceKeeper().listWillSettle { isOver.fulfill() }
        wait(for: [isOver], timeout: 30)
        RunLoop.main.run(until: .now + 0.1)
    }

    /// Tells nobody of the space at its bottom.
    private final class SilentList: UIScrollView {
        var bottomInset: CGFloat = 0
        override var adjustedContentInset: UIEdgeInsets { UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0) }
    }

    /// The keeper does not count on being told of every change of the list's
    /// size and insets. Once the list is at rest, its next move starts from
    /// what they are then.
    func testTheNextMoveOfAListAtRestStartsFromWhereItIs() throws {
        let rests: [(String, (ChatLogPlaceKeeper) -> Void)] = [
            ("A second after a change of its size.", { $0.listWasResized(); self.waitForAKeepersSecond() }),
            ("Once it has settled.", { $0.listWillSettle {}; self.waitForAKeepersSecond() }),
            ("At a touch.", { $0.listWasResized(); $0.listHasSettled() }),
        ]
        for (rest, comesToRest) in rests {
            let list = SilentList(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
            list.contentSize = CGSize(width: 300, height: 2000)
            list.contentOffset.y = 700
            let keeper = ChatLogPlaceKeeper()
            keeper.keepPlace(in: list)
            XCTAssertTrue(moves(of: keeper) { list.bottomInset = 100 }.isEmpty)
            comesToRest(keeper)
            let told = moves(of: keeper) { list.contentOffset.y = 1700 }
            XCTAssertEqual(told.count, 1)
            let move = try XCTUnwrap(told.first)
            XCTAssertEqual(move.old?.distance, 1000, rest)
            XCTAssertTrue(move.end.isReached)
            XCTAssertTrue(isReadersMove(move), rest)
        }
    }

    /// The reader touches the list in the turn that moved it.
    func testAMoveIsToldAlsoWhenTheListSettlesBeforeThat() {
        let keeper = ChatLogPlaceKeeper(), list = makeList(at: 100, keptBy: keeper)
        let told = moves(of: keeper) {
            list.contentOffset.y = 1600
            keeper.listHasSettled()
        }
        XCTAssertEqual(told.count, 1)
        XCTAssertEqual(told.first?.old?.distance, 1500)
    }
}

private func makeChatLine(
    id: String,
    moveNumber: Int?,
    playerID: Int = 1,
    channel: String = "main",
    date: Int = 1
) throws -> OGSChatLine {
    var line: [String: Any] = [
        "chat_id": id, "date": date, "player_id": playerID,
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
