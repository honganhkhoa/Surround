//
//  ChallengeCardModel.swift
//  Surround
//

import Foundation
import Combine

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

    var handicapTerm: ChallengeTerm {
        let value = hasAutomaticHandicap ? String(localized: "Auto") : String(game.handicap)
        return ChallengeTerm(String(localized: "Handicap: "), value)
    }

    var komiTerm: ChallengeTerm? {
        guard useCustomKomi, let komi = game.komi else { return nil }
        return ChallengeTerm(String(localized: "Komi: "), komi.formatted(.number.precision(.fractionLength(1))))
    }

    var clockDescription: String {
        let clock = game.timeControl
        return [clock.systemName, clock.shortDescription].filter { !$0.isEmpty }.joined(separator: ": ")
    }

    /// Several identical actions can be visible at once. Keep the opponent,
    /// terms and any restrictions with the button when navigating by control.
    func actionSummary(for viewerID: Int? = nil) -> String {
        let sent = viewerID != nil && challenger?.id == viewerID
        let opponent = sent ? challenged : challenger
        var parts = [opponent?.usernameAndRank ?? ""]
        if rengo || challenged != nil || sent {
            parts.append(game.name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if game.isPrivate { parts.append(String(localized: "Private")) }
        if let viewerID, let color = challengerColor, sent || challenged?.id == viewerID {
            let mine = sent ? color : color.opponentColor()
            parts.append(mine == .black ? String(localized: "You play as Black") : String(localized: "You play as White"))
        }
        parts.append(boardAndRankStatus)
        parts.append(clockDescription)
        if game.pausesOnWeekends { parts.append(String(localized: "Pause on weekend")) }
        parts.append(game.rules.fullName)
        if hasHandicap || hasAutomaticHandicap { parts.append(handicapTerm.text) }
        if let komiTerm { parts.append(komiTerm.text) }
        if game.disableAnalysis { parts.append(String(localized: "Analysis disabled")) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Keep the visible details and the button's spoken summary in sync.
struct ChallengeTerm {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        // Some translations omit a space after a narrow colon. A full-width
        // colon already provides its own space.
        self.label = label.hasSuffix(":") ? label + " " : label
        self.value = value
    }

    var text: String { label + value }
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

/// Keep edits on screen if OGS did not confirm the write. A challenge
/// might already exist on the server, so never retry it automatically.
enum GameSetupProblem {
    case setting(Error)
    case challenge
    case challengeResponse

    var title: String {
        switch self {
        case .setting: String(localized: "Couldn’t update preferred settings")
        case .challenge, .challengeResponse: String(localized: "Couldn’t confirm the challenge")
        }
    }

    var message: String {
        switch self {
        case .setting(let error):
            switch error as? OGSService.PreferredSettingError {
            case .loading:
                String(localized: "Your settings are still loading. Try again in a moment.")
            case .unreadable:
                String(localized: "Some saved settings couldn’t be read. Review them on OGS before making changes.")
            case .changed:
                String(localized: "Your list has changed. Reopen Preferred Settings and try again.")
            case .alreadySaved:
                String(localized: "You’ve already saved these settings.")
            case .unconfirmed, nil:
                String(localized: "Check your connection and try again.")
            }
        case .challenge:
            String(localized: "Check your challenges before trying again.")
        case .challengeResponse:
            String(localized: "Check your games and challenges before trying again.", comment: "An action on an existing challenge may already have started a game.")
        }
    }
}

/// The non-Activity challenge buttons share one request at a time per
/// control. An unconfirmed answer may have reached OGS, so never replay it.
@MainActor
final class ChallengeCardRequest: ObservableObject {
    @Published private(set) var isPending = false
    @Published var problem: GameSetupProblem?
    private var subscription: AnyCancellable?

    func perform<Reply>(
        using service: OGSService,
        _ send: @autoclosure () -> AnyPublisher<Reply, Error>,
        onSuccess: @escaping (Reply) -> Void = { _ in }
    ) {
        // Future starts work at construction. Check before calling send().
        guard !isPending else { return }
        let account = service.authenticationGeneration
        isPending = true
        problem = nil
        subscription = send()
            // Bound the lifetime of the reply even if the row disappears.
            .timeout(.seconds(60), scheduler: DispatchQueue.main)
            .first()
            .map(Optional.some)
            .replaceEmpty(with: nil)
            .replaceError(with: nil)
            // Even an immediate refusal must arrive after the subscription
            // has been stored. Otherwise the card spins indefinitely.
            .receive(on: DispatchQueue.main)
            .sink { [self] answer in
                subscription = nil
                defer { isPending = false }
                // Ignore a late reply even if the player has since logged
                // out and back into the same account.
                guard service.authenticationGeneration == account else { return }
                if let answer {
                    onSuccess(answer)
                } else {
                    problem = .challengeResponse
                }
            }
    }
}
