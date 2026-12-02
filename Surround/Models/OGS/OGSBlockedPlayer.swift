//
//  OGSBlockedPlayer.swift
//  Surround
//

import Foundation

/// One entry of OGS's `me/blocks`: what the signed-in account has blocked of
/// another player (`BlockState` in the web client's BlockPlayer.ts). People
/// block from the web client; the app only reads the list.
struct OGSBlockedPlayer: Codable, Equatable, Identifiable {
    /// The blocked player.
    var playerID: Int
    /// "Ignore" on the web client: the player's game chat, private messages
    /// and friend requests are hidden.
    var blockChat: Bool
    /// The player's open challenges are hidden.
    var blockGames: Bool
    /// The player's announcements are hidden. The app shows none.
    var blockAnnouncements: Bool

    var id: Int { playerID }

    /// OGS's own names: the app's stored copy has the shape of `me/blocks`.
    enum CodingKeys: String, CodingKey {
        case playerID = "blocked"
        case blockChat = "block_chat"
        case blockGames = "block_games"
        case blockAnnouncements = "block_announcements"
    }

    /// A key by its spelling, to read a flag under either of its names.
    private struct FlagKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(playerID: Int, blockChat: Bool = false, blockGames: Bool = false, blockAnnouncements: Bool = false) {
        self.playerID = playerID
        self.blockChat = blockChat
        self.blockGames = blockGames
        self.blockAnnouncements = blockAnnouncements
    }

    init(from decoder: Decoder) throws {
        playerID = try decoder.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .playerID)
        // The web client sets a flag with 0 or 1 and reads it as a truth
        // value, so take either a boolean or a number; a missing flag is off.
        // Most of the app's decoders turn `block_chat` into `blockChat`
        // before a key is looked up, and a flag read as off by mistake would
        // show what should be hidden, so look under both spellings.
        let container = try decoder.container(keyedBy: FlagKey.self)
        func flag(_ key: CodingKeys, _ otherNames: String...) -> Bool {
            for name in [key.rawValue] + otherNames {
                let key = FlagKey(stringValue: name)
                if let value = try? container.decode(Bool.self, forKey: key) { return value }
                if let value = try? container.decode(Int.self, forKey: key) { return value != 0 }
            }
            return false
        }
        blockChat = flag(.blockChat, "blockChat")
        blockGames = flag(.blockGames, "blockGames")
        // The server answers `announcements_blocked` (OGS Beta, 2 Dec 2026);
        // the web client reads and sets `block_announcements`.
        blockAnnouncements = flag(.blockAnnouncements, "blockAnnouncements",
                                  "announcements_blocked", "announcementsBlocked")
    }

    /// The entries of a `me/blocks` response. An entry that can't be read is
    /// left out, so one malformed entry does not unblock everyone else; a
    /// response that is not a list throws, and the caller keeps what it had.
    static func list(from data: Data) throws -> [OGSBlockedPlayer] {
        struct Entry: Decodable {
            let player: OGSBlockedPlayer?

            init(from decoder: Decoder) throws {
                player = try? OGSBlockedPlayer(from: decoder)
            }
        }
        return try JSONDecoder().decode([Entry].self, from: data)
            .compactMap(\.player)
            .filter { $0.playerID > 0 }
    }
}
