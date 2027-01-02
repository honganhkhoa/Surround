//
//  ActivityRows.swift
//  Surround
//
//  The Activity list's rows, one view per kind: live games, challenges
//  received, the user's own searches and challenges, the correspondence
//  row, conversations, All messages, and a row whose item went after the
//  user acted on it. Each row is one VoiceOver element whose label reads it
//  as a sentence; its buttons stay separate elements with full labels, and
//  a result takes VoiceOver focus from the button that acted. At
//  accessibility sizes a row's lines wrap, and its trailing view and actions
//  go under its words. Also the hook through which the challenge and Quick
//  Match cards act inside Activity.
//

import SwiftUI

private typealias ID = SurroundUITestContract.AccessibilityID

// MARK: - The cards' hook

/// How the challenge and Quick Match cards act inside Activity: through the
/// window's results store, which owns each request. Unset elsewhere, where
/// the cards send their own requests and navigate as they always have.
struct ActivityCellActions {
    /// The item's request is in flight: the card shows its spinner and sends
    /// nothing more.
    var isPending = false
    /// The list that pushed the card is offline: the card's actions are off
    /// and read Reconnecting…, as the list's rows do.
    var isOffline = false
    /// The card's VoiceOver focus, and the item it acts on, so a failure
    /// can take focus from the control that acted.
    var focus: ActivityFocusBinding?
    var itemID = ""
    /// The action whose request is in flight.
    var pendingAction: ActivityAction?
    var accept: (any OGSSubmittedChallenge) -> Void
    var reject: (any OGSSubmittedChallenge) -> Void
    /// The user's own open or sent challenge, or a Rengo challenge the user
    /// hosts.
    var withdraw: (any OGSSubmittedChallenge) -> Void
    var withdrawSearch: (OGSAutomatchEntry) -> Void
    var leave: (OGSSeekgraphChallenge) -> Void
    var start: (OGSSeekgraphChallenge) -> Void
}

private struct ActivityCellActionsKey: EnvironmentKey {
    static let defaultValue: ActivityCellActions? = nil
}

extension EnvironmentValues {
    var activityCellActions: ActivityCellActions? {
        get { self[ActivityCellActionsKey.self] }
        set { self[ActivityCellActionsKey.self] = newValue }
    }
}

/// Only controls that send a request depend on the connection. The profile
/// and the challenge details remain available during the outage.
private struct ActivityCardActionAvailability: ViewModifier {
    @Environment(\.dimsChallengeActions) private var windowIsOffline
    @Environment(\.activityCellActions) private var actions

    func body(content: Content) -> some View {
        if windowIsOffline || actions?.isOffline == true {
            content
                .disabled(true)
                .accessibilityValue(Text("Reconnecting…"))
        } else {
            content
        }
    }
}

extension ActivityCellActions {
    /// A control that sends `action`. While its own request is in flight, a
    /// control the card keeps on screen stands in as its spinner.
    func focusTarget(for action: ActivityAction) -> ActivityFocus {
        pendingAction == action ? .pending(itemID) : .control(itemID, .action(action))
    }
}

extension View {
    func requiresChallengeConnection() -> some View {
        modifier(ActivityCardActionAvailability())
    }

    /// A card's control that sends `action` through Activity: off while the
    /// list is offline, and part of the card's VoiceOver focus.
    func activityCardAction(_ actions: ActivityCellActions?, _ action: ActivityAction) -> some View {
        requiresChallengeConnection()
            .resultFocus(actions?.focus, actions?.focusTarget(for: action))
    }

    /// The spinner a card shows while its request is in flight: VoiceOver
    /// says what is being sent, and focus moves here from the control.
    @ViewBuilder
    func activityCardPending(_ actions: ActivityCellActions?) -> some View {
        if let actions, let action = actions.pendingAction {
            accessibilityLabel(Text(verbatim: action.pendingText))
                .resultFocus(actions.focus, .pending(actions.itemID))
        } else {
            resultFocus(actions?.focus, actions.map { ActivityFocus.pending($0.itemID) })
        }
    }
}

// MARK: - VoiceOver focus

typealias ActivityFocusBinding = AccessibilityFocusState<ActivityFocus?>.Binding

extension View {
    /// Binds this element to `value` in a list's, card's or inbox's VoiceOver
    /// focus, when it has one.
    @ViewBuilder
    func resultFocus<Row: Hashable, Control: Hashable>(
        _ focus: AccessibilityFocusState<ResultFocus<Row, Control>?>.Binding?,
        _ value: ResultFocus<Row, Control>?
    ) -> some View {
        if let focus, let value {
            accessibilityFocused(focus, equals: value)
        } else {
            self
        }
    }
}

// MARK: - Density

/// The rows of the sheet and of a popover on a root screen, the denser rows
/// of a game's popover, or the iPad's and the Mac's Now section, whose rows
/// fit a sidebar.
enum ActivityRowDensity {
    case regular, dense
    /// The Now section's: a 32 pt tile in a 60 pt row, the name in 15 pt
    /// semibold with the rank in 13 pt, as `ActivityNowRowMetrics` measures.
    case now

    var tile: CGFloat {
        switch self {
        case .regular: 40
        case .dense: 36
        case .now: ActivityNowRowMetrics.tileSize
        }
    }

    var rowHeight: CGFloat {
        switch self {
        case .regular, .now: 60
        case .dense: 56
        }
    }

    var liveGameHeight: CGFloat {
        switch self {
        case .regular: 72
        case .dense: 56
        case .now: ActivityNowRowMetrics.height
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .regular: 12
        case .dense: 16
        case .now: 10
        }
    }

    var titleFont: Font { self == .regular ? .callout.weight(.semibold) : .subheadline.weight(.semibold) }
    var rankFont: Font { self == .regular ? .subheadline : .footnote }
    /// Separators start past the tile.
    var separatorInset: CGFloat { horizontalPadding + tile + 12 }
}

// MARK: - Words

/// A row's words, from the service's objects. They also become the frozen
/// `ActivityRowDisplay` an action keeps.
struct ActivityRowContent {
    var title: String
    var rank: String?
    /// Line two, joined with middle dots.
    var details: [String] = []
    /// A challenge's time control and komi: line three in the sheet.
    var moreDetails: [String] = []
    var user: OGSUser?
    /// The glyph circle of the user's own searches and challenges.
    var symbol: String?

    var detail: String { details.joined(separator: " · ") }

    var display: ActivityRowDisplay {
        ActivityRowDisplay(
            title: title,
            detail: (details + moreDetails).joined(separator: " · "),
            avatarURL: user?.iconURL(ofSize: 80),
            initial: user.map { String($0.username.prefix(1)).uppercased() },
            kindSymbol: symbol
        )
    }

    /// The row as VoiceOver reads it.
    var spoken: String {
        let name = [title, rank].compactMap { $0 }.joined(separator: " ")
        return ([name] + details + moreDetails).joined(separator: ", ")
    }

    /// The row as VoiceOver reads it, for a row whose last detail is a time
    /// that changes each second: the label keeps the rest, so it holds
    /// still, and the time is the value.
    func spoken(lastDetailTicks: Bool) -> (label: String, value: String) {
        guard lastDetailTicks, let time = details.last else { return (spoken, "") }
        var steady = self
        steady.details.removeLast()
        return (steady.spoken, time)
    }
}

@MainActor
enum ActivityRowContents {
    static func speed(isLive: Bool) -> String {
        isLive ? String(localized: "Live") : String(localized: "Correspondence")
    }

    static func board(width: Int, height: Int) -> String { "\(width)×\(height)" }

    /// Nil while the user hides ranks.
    static func rank(_ user: OGSUser?, hidesRank: Bool) -> String? {
        hidesRank ? nil : user?.formattedRank
    }

    /// What a live game's row says in place of the turn: "Stone removal"
    /// while it is scored, "Paused" while paused; nil otherwise.
    static func pauseState(of game: Game) -> String? {
        if game.gamePhase == .stoneRemoval {
            return String(localized: "Stone removal", comment: "pause reason")
        }
        if game.pauseControl?.isPaused() ?? false {
            return String(localized: "Paused", comment: "pause reason")
        }
        return nil
    }

    static func liveGame(_ facts: HomeGameFacts, hidesRank: Bool) -> ActivityRowContent {
        let game = facts.game
        let state = pauseState(of: game) ?? facts.turnText
        let clock = game.gameData?.timeControl.system.shortDescription ?? ""
        return ActivityRowContent(
            title: facts.opponent?.username ?? "",
            rank: rank(facts.opponent, hidesRank: hidesRank),
            details: [state, board(width: game.width, height: game.height), clock].filter { !$0.isEmpty },
            user: facts.opponent
        )
    }

    static func challenge(_ challenge: OGSDirectChallenge, isLive: Bool, hidesRank: Bool) -> ActivityRowContent {
        let game = challenge.game
        let ranked = game.ranked
            ? String(localized: "Ranked", comment: "ChallengeCell rank status")
            : String(localized: "Unranked", comment: "ChallengeCell rank status")
        let komi = game.komi ?? game.rules.defaultKomi
        let more = [game.timeControl.shortDescription, String(localized: "\(komi, specifier: "%.1f") komi")]
        return ActivityRowContent(
            title: challenge.challenger?.username ?? "",
            rank: rank(challenge.challenger, hidesRank: hidesRank),
            details: [board(width: game.width, height: game.height), ranked, speed(isLive: isLive)],
            moreDetails: more.filter { !$0.isEmpty },
            user: challenge.challenger
        )
    }

    /// - Parameter waited: How long the search has run, from its `since`.
    static func quickMatch(_ entry: OGSAutomatchEntry, waited: TimeInterval) -> ActivityRowContent {
        let sizes = Set(entry.sizeSpeedOptions.map(\.size)).sorted(by: >).map { board(width: $0, height: $0) }
        var details = [speed(isLive: !entry.isCorrespondence)]
        if !sizes.isEmpty {
            details.append(sizes.formatted(.list(type: .and)))
        }
        details.append(ActivityElapsed.text(waited))
        return ActivityRowContent(title: String(localized: "Quick match"), details: details, symbol: "hourglass")
    }

    static func openChallenge(_ challenge: OGSSeekgraphChallenge, isLive: Bool,
                              waited: TimeInterval) -> ActivityRowContent {
        ActivityRowContent(
            title: String(
                localized: "Open challenge",
                comment: "Activity: a row for an open challenge the user posted, which anyone can accept"
            ),
            details: [speed(isLive: isLive), board(width: challenge.game.width, height: challenge.game.height),
                      ActivityElapsed.text(waited)],
            symbol: "hourglass"
        )
    }

    static func sentChallenge(_ challenge: OGSDirectChallenge, isLive: Bool) -> ActivityRowContent {
        let name = challenge.challenged?.username ?? ""
        return ActivityRowContent(
            title: String(
                localized: "Challenge to \(name)",
                comment: "Activity: a row for a challenge the user sent to this player"
            ),
            details: [speed(isLive: isLive), board(width: challenge.game.width, height: challenge.game.height)],
            symbol: "paperplane"
        )
    }

    static func rengo(_ challenge: OGSSeekgraphChallenge, isLive: Bool) -> ActivityRowContent {
        let gameName = challenge.game.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = gameName.isEmpty ? (challenge.challenger?.username ?? "") : gameName
        let players = challenge.game.rengoParticipants?.count ?? 0
        return ActivityRowContent(
            title: String(
                localized: "Rengo · \(name)",
                comment: "Activity: a row for a Rengo challenge the user hosts or joined, with its name"
            ),
            details: [
                speed(isLive: isLive), board(width: challenge.game.width, height: challenge.game.height),
                String(localized: "\(players) players", comment: "Activity: how many players a Rengo challenge has"),
            ],
            symbol: "person.2.fill"
        )
    }

    static func correspondence(count: Int) -> ActivityRowContent {
        ActivityRowContent(
            title: String(
                localized: "Your move in \(count) games",
                comment: "Activity: one row for the correspondence games on the user's move; opens the most urgent"
            ),
            symbol: "squareshape.split.3x3"
        )
    }

    /// What a waiting row's Withdraw names: the row without its elapsed
    /// time, which would change the label each second.
    static func withdrawLabel(_ content: ActivityRowContent, hasElapsedTime: Bool) -> String {
        let details = hasElapsedTime ? Array(content.details.dropLast()) : content.details
        let subject = ([content.title] + details).joined(separator: ", ")
        return String(
            localized: "Withdraw \(subject)",
            comment: "Activity: VoiceOver, the Withdraw button of the user's own search or challenge, with its row"
        )
    }
}

// MARK: - Pieces

/// A row's leading tile: the player's avatar, or a glyph circle for the
/// user's own searches and challenges. A resolved row draws its frozen
/// picture.
struct ActivityRowTile: View {
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    let user: OGSUser?
    let symbol: String?
    var display: ActivityRowDisplay? = nil
    let size: CGFloat

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.45, weight: .medium))
                    .foregroundStyle(MessagesStyle.accent)
                    .frame(width: size - 4, height: size - 4)
                    .background(MessagesStyle.paleAccent, in: Circle())
            } else if let user {
                MessageAvatar(user: user, size: size)
            } else {
                AsyncImage(url: allowsRemoteActivity ? display?.avatarURL : nil) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Text(verbatim: display?.initial ?? "")
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(MessagesStyle.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(MessagesStyle.paleAccent)
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: max(9, size * 0.23)))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Line one, then line two (and a challenge's line three). At accessibility
/// sizes lines two and three wrap in full, and nothing shares line one with
/// a name it would break inside a word: a rank that doesn't fit beside the
/// name goes under it, and so does the trailing view.
struct ActivityRowLines<Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let content: ActivityRowContent
    let density: ActivityRowDensity
    var showsMoreDetails = false
    /// Beside line one, such as a live game's clock; under it at
    /// accessibility sizes.
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            let lineOne = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            lineOne {
                nameAndRank
                    .frame(maxWidth: .infinity, alignment: .leading)
                trailing()
            }
            if !content.details.isEmpty {
                Text(verbatim: content.detail)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(detailLineLimit)
            }
            if showsMoreDetails, !content.moreDetails.isEmpty {
                Text(verbatim: content.moreDetails.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(detailLineLimit)
            }
        }
    }

    private var detailLineLimit: Int? { dynamicTypeSize.isAccessibilitySize ? nil : 1 }

    @ViewBuilder private var nameAndRank: some View {
        let name = Text(verbatim: content.title)
            .font(density.titleFont)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
        if let rank = content.rank {
            let rankText = Text(verbatim: rank)
                .font(density.rankFont)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            let beside = HStack(alignment: .firstTextBaseline, spacing: 4) {
                name
                rankText
            }
            if dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    beside
                    VStack(alignment: .leading, spacing: 0) {
                        name
                        rankText
                    }
                }
            } else {
                beside
            }
        } else {
            name
        }
    }
}

extension ActivityRowLines where Trailing == EmptyView {
    init(content: ActivityRowContent, density: ActivityRowDensity, showsMoreDetails: Bool = false) {
        self.init(content: content, density: density, showsMoreDetails: showsMoreDetails) { EmptyView() }
    }
}

/// A trailing text button, such as Withdraw or View: accent text in the
/// sheet, a small capsule in a game's popover.
private struct ActivityTrailingButtonStyle: ViewModifier {
    let density: ActivityRowDensity
    /// View is tinted; Withdraw is neutral in a game's popover.
    var isAccent = true

    func body(content: Content) -> some View {
        switch density {
        case .regular:
            content
                .buttonStyle(.borderless)
                .font(.callout.weight(.semibold))
                .tint(MessagesStyle.accent)
                .frame(minHeight: 44)
        case .dense, .now:
            content
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .font(.subheadline.weight(.semibold))
                .tint(isAccent ? MessagesStyle.accent : Color.primary)
                .frame(minHeight: 44)
        }
    }
}

/// The spinner that stands in for an action's button while it is sent, with
/// the button's identifier. VoiceOver moves here from the button.
private struct ActivityPendingControl: View {
    let action: ActivityAction
    let identifier: String
    let itemID: String
    let focus: ActivityFocusBinding?

    var body: some View {
        ProgressView()
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: action.pendingText))
            .accessibilityIdentifier(identifier)
            .resultFocus(focus, .pending(itemID))
    }
}

/// What replaces a row's actions once it acted: its result (with Open game
/// for a correspondence game that started), its failure with Retry, or, for
/// a row whose item went while it was sent, a spinner. The result takes
/// VoiceOver focus from the control that acted, in `focus`. At accessibility
/// sizes the button goes under the words, so neither breaks inside a word.
struct ActivityEntryLine: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let itemID: String
    let entry: ActivityResults.Entry
    let actionState: ActivityRowActionState
    let focus: ActivityFocusBinding?
    let retry: () -> Void
    let openGame: (Int) -> Void
    /// Room on each side of Retry's and Open game's labels. A waiting row in
    /// the sheet leaves 4 pt at its edge and pads Withdraw's label by 8, so
    /// it passes 8 to keep them in line with Withdraw.
    var labelInset: CGFloat = 0

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize && !entry.state.isPending
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            switch entry.state {
            case .pending:
                ProgressView()
                    .accessibilityHidden(true)
                Text(verbatim: entry.action.pendingText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(ID.activityRowResult(itemID))
                    .resultFocus(focus, .pending(itemID))
            case .succeeded(let outcome):
                Text(verbatim: outcome.text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(ID.activityRowResult(itemID))
                    .resultFocus(focus, .result(itemID))
                if case .gameStarted(let gameID) = outcome {
                    Button {
                        openGame(gameID)
                    } label: {
                        Text("Open game", comment: "Activity: opens the correspondence game an accepted challenge started")
                            .padding(.horizontal, labelInset)
                            .contentShape(Rectangle())
                    }
                    .modifier(ActivityTrailingButtonStyle(density: .regular))
                    .disabled(!actionState.isEnabled(.openGame))
                    .accessibilityIdentifier(ID.activityRow(itemID, .openGame))
                }
            case .failed:
                Text(verbatim: entry.action.failureText)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(ID.activityRowResult(itemID))
                    .resultFocus(focus, .result(itemID))
                Button(action: retry) {
                    Text("Retry")
                        .padding(.horizontal, labelInset)
                        .contentShape(Rectangle())
                }
                .modifier(ActivityTrailingButtonStyle(density: .regular))
                .disabled(!actionState.isEnabled(.retry))
                .accessibilityValue(Text(verbatim: actionState.accessibilityValue(.retry) ?? ""))
                .accessibilityIdentifier(ID.activityRow(itemID, .retry))
                .resultFocus(focus, .control(itemID, .retry))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private extension ActivityResults.Entry {
    /// A result or a failure, which replaces the row's actions.
    var replacesActions: Bool { !state.isPending }
}

// MARK: - Live game

/// Only a row for one game can share its URL. Keep Activity's own Open
/// action so a click in a game's popover still switches on that page.
struct ActivityGameMenu: ViewModifier {
    let game: Game
    let open: () -> Void

    func body(content: Content) -> some View {
        if WindowCommandHost.isSupported, let id = game.ogsID, id > 0 {
            content
                .contextMenu { GameRowOpenActions(game: game, open: open) }
                .modifier(GameLinkDrag(url: game.ogsURL))
        } else {
            content
        }
    }
}

/// One of the user's live games: the opponent, their move or the user's,
/// and the user's clock as Home draws it. The row opens the game.
struct ActivityLiveGameRow: View {
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @ObservedObject var game: Game
    let itemID: String
    let user: OGSUser?
    /// The theme Home wears, for the clock chip.
    let theme: SurroundTheme
    let isLowOnTime: Bool
    let density: ActivityRowDensity
    let open: () -> Void

    var body: some View {
        let facts = HomeGameFacts(game: game, user: user)
        let content = ActivityRowContents.liveGame(facts, hidesRank: hidesRank)
        Button(action: open) {
            HStack(spacing: 12) {
                ActivityRowTile(user: facts.opponent, symbol: nil, size: density.tile)
                ActivityRowLines(content: content, density: density) {
                    HomeClockChip(game: game, facts: facts, color: facts.bottomColor,
                                  marksLowTime: isLowOnTime) { EmptyView() }
                        .environment(\.surroundTheme, theme)
                        .fixedSize()
                }
            }
            .padding(.horizontal, density.horizontalPadding)
            .padding(.vertical, 6)
            .frame(minHeight: density.liveGameHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: content.spoken))
        .accessibilityValue(Text(verbatim: clockValue(facts)))
        .accessibilityAddTraits(
            facts.userColor.map { facts.clock($0).chipTimeTicks } == true ? .updatesFrequently : []
        )
        .accessibilityIdentifier(ID.activityRow(itemID))
        .modifier(ActivityGameMenu(game: game, open: open))
    }

    /// The user's clock as a spoken duration, such as "42 seconds", as the
    /// in-game control says it, then Low on time: the row's value, which
    /// changes each second while the user's clock runs, so the label holds
    /// still.
    private func clockValue(_ facts: HomeGameFacts) -> String {
        var parts = [String]()
        if facts.userColor != nil {
            let time = facts.chipTimeLeft(facts.bottomColor).map { GameControlAccessibility.spokenDuration($0) }
            parts.append("\(String(localized: "You")): \(time ?? facts.chipTime(facts.bottomColor))")
        }
        if isLowOnTime {
            parts.append(String(
                localized: "Low on time",
                comment: "Homeview - VoiceOver: under 12 hours left on the user's running clock"
            ))
        }
        return parts.joined(separator: ". ")
    }
}

// MARK: - Challenge received

/// A challenge someone sent the user. A usual one, outside a game's
/// popover, takes Reject and Accept on their own line; an unusual one, or
/// any other in a game's popover, shows its warnings and View, which opens
/// the full card. The game-over card, which leads a finished game's
/// popover, is the exception there: a usual one takes Reject and Accept,
/// and an automatic handicap counts as unusual.
struct ActivityChallengeRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let itemID: String
    let challenge: OGSDirectChallenge
    let content: ActivityRowContent
    let density: ActivityRowDensity
    let actionState: ActivityRowActionState
    let entry: ActivityResults.Entry?
    let focus: ActivityFocusBinding?
    let accept: () -> Void
    let reject: () -> Void
    let view: () -> Void
    let retry: () -> Void
    let openGame: (Int) -> Void
    /// The game-over card shows the time control and komi in a game's
    /// popover too, as the sheet's rows do, since its Accept needs no View.
    var isGameOverCard = false

    private var name: String { challenge.challenger?.username ?? "" }

    /// The challenge has warnings to show: on the game-over card an
    /// automatic handicap is one.
    private var isUnusual: Bool {
        isGameOverCard ? challenge.isUnusualOnGameOverCard : challenge.isUnusual
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                summary
                if !actionState.showsInlineAcceptAndReject, !dynamicTypeSize.isAccessibilitySize {
                    viewButton
                }
            }
            if !actionState.showsInlineAcceptAndReject {
                if isUnusual {
                    VStack(alignment: .leading, spacing: 2) {
                        ChallengeWarningLines(challenge: challenge, namesAutomaticHandicap: isGameOverCard)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.readableWarning)
                    .accessibilityElement(children: .combine)
                }
                if dynamicTypeSize.isAccessibilitySize {
                    viewButton
                }
            }
            if let entry, entry.replacesActions || !actionState.showsInlineAcceptAndReject {
                ActivityEntryLine(itemID: itemID, entry: entry, actionState: actionState, focus: focus,
                                  retry: retry, openGame: openGame)
            } else if actionState.showsInlineAcceptAndReject {
                inlineActions
            }
        }
        .padding(.horizontal, density.horizontalPadding)
        .padding(.vertical, 12)
        .frame(minHeight: density.rowHeight)
        .accessibilityElement(children: .contain)
    }

    private var summary: some View {
        HStack(spacing: 12) {
            ActivityRowTile(user: challenge.challenger, symbol: nil, size: density.tile)
            ActivityRowLines(content: content, density: density,
                             showsMoreDetails: density == .regular || isGameOverCard)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: content.spoken))
        .accessibilityIdentifier(ID.activityRow(itemID))
    }

    private var viewButton: some View {
        Button(action: view) {
            Text("View", comment: "Activity: opens a challenge's full card, for a challenge that needs a closer look")
                .fixedSize()
        }
        .modifier(ActivityTrailingButtonStyle(density: density))
        .disabled(!actionState.isEnabled(.view))
        .accessibilityLabel(Text(
            "View the challenge from \(name)",
            comment: "Activity: VoiceOver, the View button of a challenge someone sent the user"
        ))
        .accessibilityIdentifier(ID.activityRow(itemID, .view))
    }

    /// Reject and Accept, side by side; at accessibility sizes, one above
    /// the other.
    private var inlineActions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if entry?.action == .reject {
                ActivityPendingControl(action: .reject, identifier: ID.activityRow(itemID, .reject),
                                       itemID: itemID, focus: focus)
                    .frame(maxWidth: .infinity)
            } else {
                Button(action: reject) {
                    Text("Reject").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Color.primary)
                .modifier(InlineActionShape(isEnabled: actionState.isEnabled(.reject)))
                .accessibilityLabel(Text(
                    "Reject \(name)’s challenge",
                    comment: "Activity: VoiceOver, rejecting a challenge someone sent the user"
                ))
                .accessibilityValue(Text(verbatim: actionState.accessibilityValue(.reject) ?? ""))
                .accessibilityIdentifier(ID.activityRow(itemID, .reject))
                .resultFocus(focus, .control(itemID, .action(.reject)))
            }
            if entry?.action == .accept {
                ActivityPendingControl(action: .accept, identifier: ID.activityRow(itemID, .accept),
                                       itemID: itemID, focus: focus)
                    .frame(maxWidth: .infinity)
            } else {
                Button(action: accept) {
                    Text("Accept").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(MessagesStyle.accent)
                .modifier(InlineActionShape(isEnabled: actionState.isEnabled(.accept)))
                .accessibilityLabel(Text(
                    "Accept \(name)’s challenge",
                    comment: "Activity: VoiceOver, accepting a challenge someone sent the user"
                ))
                .accessibilityValue(Text(verbatim: actionState.accessibilityValue(.accept) ?? ""))
                .accessibilityIdentifier(ID.activityRow(itemID, .accept))
                .resultFocus(focus, .control(itemID, .action(.accept)))
            }
        }
    }

    private struct InlineActionShape: ViewModifier {
        let isEnabled: Bool

        func body(content: Content) -> some View {
            content
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .font(.callout.weight(.semibold))
                .disabled(!isEnabled)
        }
    }
}

// MARK: - Waiting for opponents

/// One of the user's own searches or challenges. Withdraw sits trailing; a
/// row whose card holds its actions shows a chevron instead. A Quick Match
/// or Rengo row opens its card.
struct ActivityWaitingRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let itemID: String
    let content: ActivityRowContent
    let density: ActivityRowDensity
    let withdrawsInPlace: Bool
    /// The VoiceOver label of Withdraw.
    let withdrawLabel: String
    /// The last detail is how long the row has waited, which changes each
    /// second: VoiceOver reads it as the row's value.
    let hasElapsedTime: Bool
    /// Pushes the row's card; nil for a row without one.
    let open: (() -> Void)?
    let actionState: ActivityRowActionState
    let entry: ActivityResults.Entry?
    let focus: ActivityFocusBinding?
    let withdraw: () -> Void
    let retry: () -> Void
    /// A Rengo game the user started from the card, when it is correspondence.
    let openGame: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                summary
                trailing
            }
            if let entry, entry.replacesActions || !withdrawsInPlace {
                ActivityEntryLine(itemID: itemID, entry: entry, actionState: actionState, focus: focus,
                                  retry: retry, openGame: openGame, labelInset: density == .regular ? 8 : 0)
            }
        }
        .padding(.leading, density.horizontalPadding)
        .padding(.trailing, density == .regular ? 4 : density.horizontalPadding)
        .padding(.vertical, entry == nil ? 0 : 8)
        .frame(minHeight: density.rowHeight)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var summary: some View {
        let lines = HStack(spacing: 12) {
            ActivityRowTile(user: content.user, symbol: content.symbol, size: density.tile)
            ActivityRowLines(content: content, density: density)
            if open != nil, !withdrawsInPlace || dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, density == .regular ? 8 : 0)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        let spoken = content.spoken(lastDetailTicks: hasElapsedTime)
        if let open {
            Button(action: open) { lines }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: spoken.label))
                .accessibilityValue(Text(verbatim: spoken.value))
                .accessibilityAddTraits(hasElapsedTime ? .updatesFrequently : [])
                .accessibilityIdentifier(ID.activityRow(itemID))
        } else {
            lines
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: spoken.label))
                .accessibilityValue(Text(verbatim: spoken.value))
                .accessibilityAddTraits(hasElapsedTime ? .updatesFrequently : [])
                .accessibilityIdentifier(ID.activityRow(itemID))
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if withdrawsInPlace, entry?.replacesActions != true {
            if entry?.state.isPending == true {
                ActivityPendingControl(action: .withdraw, identifier: ID.activityRow(itemID, .withdraw),
                                       itemID: itemID, focus: focus)
            } else {
                Button(action: withdraw) {
                    // In the sheet the row leaves 4 pt, so the label sits 12 pt in.
                    Text("Withdraw")
                        .fixedSize()
                        .padding(.horizontal, density == .regular ? 8 : 0)
                        .contentShape(Rectangle())
                }
                .modifier(ActivityTrailingButtonStyle(density: density, isAccent: false))
                .disabled(!actionState.isEnabled(.withdraw))
                .accessibilityLabel(Text(verbatim: withdrawLabel))
                .accessibilityValue(Text(verbatim: actionState.accessibilityValue(.withdraw) ?? ""))
                .accessibilityIdentifier(ID.activityRow(itemID, .withdraw))
                .resultFocus(focus, .control(itemID, .action(.withdraw)))
            }
        }
    }
}

// MARK: - Correspondence, conversations, All messages

/// A plain row that opens something: the correspondence row, All messages.
struct ActivityLinkRow: View {
    let content: ActivityRowContent
    let density: ActivityRowDensity
    let identifier: String
    var showsTile = true
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                if showsTile {
                    ActivityRowTile(user: nil, symbol: content.symbol, size: density.tile)
                }
                ActivityRowLines(content: content, density: density)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, density.horizontalPadding)
            .frame(minHeight: showsTile ? density.rowHeight : 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: content.spoken))
        .accessibilityIdentifier(identifier)
    }
}

/// A conversation: the peer, the last message on one line, and an unread
/// dot. It opens the conversation inside the list's stack.
struct ActivityConversationRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let itemID: String
    let peer: OGSUser
    let lastMessage: String
    let isUnread: Bool
    let density: ActivityRowDensity
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                MessageAvatar(user: peer, size: density.tile)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: peer.username)
                        .font(density.titleFont)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    if !dynamicTypeSize.isAccessibilitySize {
                        Text(verbatim: lastMessage)
                            .font(density == .regular ? .subheadline : .footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isUnread {
                    Circle()
                        .fill(MessagesStyle.accent)
                        .frame(width: 10, height: 10)
                }
            }
            .padding(.leading, density.horizontalPadding)
            .padding(.trailing, density == .regular ? 14 : density.horizontalPadding)
            .frame(minHeight: density.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(peer.username): \(lastMessage)"))
        .accessibilityValue(isUnread ? Text("Unread conversation") : Text(verbatim: ""))
        .accessibilityIdentifier(ID.activityRow(itemID))
    }
}

// MARK: - A resolved row

/// A row whose item went after the user acted on it, drawn as it was then,
/// with its result, or its failure and Retry.
struct ActivityResolvedRowView: View {
    let row: ActivityResolvedRow
    let entry: ActivityResults.Entry?
    let density: ActivityRowDensity
    let actionState: ActivityRowActionState
    let focus: ActivityFocusBinding?
    let retry: () -> Void
    let openGame: (Int) -> Void

    var body: some View {
        let content = ActivityRowContent(
            title: row.display.title,
            details: row.display.detail.isEmpty ? [] : [row.display.detail],
            symbol: row.display.kindSymbol
        )
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ActivityRowTile(user: nil, symbol: row.display.kindSymbol, display: row.display, size: density.tile)
                ActivityRowLines(content: content, density: density)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: content.spoken))
            .accessibilityIdentifier(ID.activityRow(row.id))
            if let entry {
                ActivityEntryLine(itemID: row.id, entry: entry, actionState: actionState, focus: focus,
                                  retry: retry, openGame: openGame)
            }
        }
        .padding(.horizontal, density.horizontalPadding)
        .padding(.vertical, 10)
        .frame(minHeight: density.rowHeight)
        .accessibilityElement(children: .contain)
    }
}
