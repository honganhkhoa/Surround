//
//  ChallengeCardModel.swift
//  Surround
//

import Foundation

extension OGSChallenge {
    var boardAndRankStatus: String {
        let rankStatus = game.ranked
            ? String(localized: "Ranked", comment: "ChallengeCell rank status")
            : String(localized: "Unranked", comment: "ChallengeCell rank status")
        return String(
            localized: "\(game.width)×\(game.height) \(rankStatus)",
            comment: "ChallengeCell board size and rank status"
        )
    }

    var handicapDescription: String {
        hasAutomaticHandicap ? String(localized: "Auto") : String(game.handicap)
    }

    /// Several identical actions can be visible at once. Keep the opponent,
    /// terms and any restrictions with the button when navigating by control.
    var openChallengeSummary: String {
        let clock = game.timeControl
        var parts = [challenger?.usernameAndRank ?? ""]
        if rengo { parts.append(game.name.trimmingCharacters(in: .whitespacesAndNewlines)) }
        parts.append(boardAndRankStatus)
        parts.append([clock.systemName, clock.shortDescription].filter { !$0.isEmpty }.joined(separator: ": "))
        if game.pausesOnWeekends { parts.append(String(localized: "Pause on weekend")) }
        parts.append(game.rules.fullName)
        if hasHandicap || hasAutomaticHandicap {
            parts.append(String(localized: "Handicap: ") + handicapDescription)
        }
        if useCustomKomi, let komi = game.komi {
            parts.append(String(localized: "Komi: ") + String(format: "%.1f", komi))
        }
        if game.disableAnalysis { parts.append(String(localized: "Analysis disabled")) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Select the first available kind once. A later seek graph refresh must
/// not move a player who is already browsing to a different set of actions.
struct OpenChallengeGroups {
    enum Kind: Hashable {
        case standard, rengo
    }

    let kind: Kind
    let standardCount: Int
    let rengoCount: Int
    let live: [OGSSeekgraphChallenge]
    let correspondence: [OGSSeekgraphChallenge]

    init(_ challenges: [OGSSeekgraphChallenge], selection: Kind?) {
        let teams = challenges.lazy.filter(\.rengo).count
        let standard = challenges.count - teams
        let selected = selection ?? (standard == 0 && teams > 0 ? .rengo : .standard)
        var live = [OGSSeekgraphChallenge]()
        var correspondence = [OGSSeekgraphChallenge]()
        for challenge in challenges where challenge.rengo == (selected == .rengo) {
            if challenge.game.isCorrespondence {
                correspondence.append(challenge)
            } else {
                live.append(challenge)
            }
        }
        self.kind = selected
        self.standardCount = standard
        self.rengoCount = teams
        self.live = live
        self.correspondence = correspondence
    }
}
