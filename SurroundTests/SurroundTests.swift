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
        #if targetEnvironment(macCatalyst)
        let padding = rows.map { GameChatMetrics.spaceBeforeMessage($0, firstID: lines.first?.id) }
        XCTAssertEqual(padding, [0, 2, 6, 6, 0, 6, 2, 6, 0])
        XCTAssertEqual(GameChatMetrics.spaceBeforeMessage(rows[5], firstID: rows[5].chatLine.id), 0)
        #endif
    }

    private func chatLine(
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
}
