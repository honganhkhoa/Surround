//
//  HomeGameCard.swift
//  Surround
//
//  Home's game row (Compact) and tile (Large), drawn in the theme Home wears
//  (canvas "Home Redesign", Direction C: CRow and CLargeTile). Both fold the
//  clocks into chips in each side's stone colors, as Game Detail's cards do.
//

import SwiftUI

/// Under this much time on the user's own running clock, its chip turns red.
private let homeLowTimeThreshold: TimeInterval = 12 * 3600

/// What the line under the opponent's name says: the first that applies.
enum HomeGameNote: Equatable {
    case stoneRemoval
    case paused(String)
    case teammateMove
    case userNextOnTeam
    case conditionalMoves
    case settings(String)

    var text: String {
        switch self {
        case .stoneRemoval: String(localized: "Stone removal", comment: "pause reason")
        case .paused(let reason): reason
        case .teammateMove: String(localized: "Teammate’s move", comment: "Homeview - rengo game whose next move is the user's teammate's")
        case .userNextOnTeam: String(localized: "You are next on your team", comment: "Homeview - rengo game where the user plays their team's next move")
        case .conditionalMoves: String(localized: "Conditional moves set", comment: "Homeview - the user has saved conditional moves for this game")
        case .settings(let settings): settings
        }
    }
}

/// One game as Home lists it, from the signed-in player's side.
@MainActor
struct HomeGameFacts {
    let game: Game
    let user: OGSUser?
    #if targetEnvironment(macCatalyst)
    var isConnected = true
    #endif

    /// The user's side; nil for a game the user only watches.
    var userColor: StoneColor? { game.userStoneColor }
    /// The upper chip is the opponent's; a watched game puts Black on top.
    var topColor: StoneColor { userColor?.opponentColor() ?? .black }
    var bottomColor: StoneColor { userColor ?? .white }
    var opponent: OGSUser? { game.currentPlayer(with: topColor) }

    var opponentTeamExtra: Int? {
        guard game.rengo, let team = game.orderedRengoTeam[topColor] ?? game.gameData?.rengoTeams?[topColor],
              team.count > 1 else { return nil }
        return team.count - 1
    }

    func clock(_ color: StoneColor) -> GameDetailClockState {
        #if targetEnvironment(macCatalyst)
        if !isConnected {
            return GameDetailClockState(game: game, color: color,
                                        clockOverride: game.disconnectedClock, isConnected: false)
        }
        #endif
        return GameDetailClockState(game: game, color: color)
    }

    var note: HomeGameNote? {
        if game.gamePhase == .stoneRemoval { return .stoneRemoval }
        if let pauseControl = game.pauseControl, pauseControl.isPaused() {
            let paused = String(localized: "Paused", comment: "pause reason")
            let reason = pauseControl.pauseReason(playerId: user?.id)
            // The user's own pause already says Paused, with the pauses left.
            if pauseControl.userPauseDetail != nil || reason.isEmpty || reason == paused {
                return .paused(reason.isEmpty ? paused : reason)
            }
            return .paused("\(paused) · \(reason)")
        }
        if game.rengo, let userColor, let user, game.gamePhase == .play,
           let toMove = game.clock?.currentPlayerColor {
            if toMove == userColor && !game.isUserTurn { return .teammateMove }
            if toMove != userColor, game.orderedRengoTeam[userColor]?.first?.id == user.id {
                return .userNextOnTeam
            }
        }
        if !game.isUserTurn, !game.conditionalMoveBranches.isEmpty { return .conditionalMoves }
        guard let gameData = game.gameData else { return nil }
        let ranked = gameData.ranked
            ? String(localized: "Ranked", comment: "ChallengeCell rank status")
            : String(localized: "Unranked", comment: "ChallengeCell rank status")
        guard let added = gameData.timeControl.system.homeAddedTime else { return .settings(ranked) }
        return .settings("\(ranked) · \(added)")
    }

    /// Time until the user's own clock runs out, counting byo-yomi periods
    /// and the current Canadian block. Activity orders games by the same
    /// value.
    var userTimeUntilTimeout: TimeInterval? {
        guard let userColor else { return nil }
        return game.timeUntilTimeout(for: userColor)
    }

    /// Low time is only ever the user's own running clock, and only where
    /// 12 hours means something: never in a live game.
    var userLowOnTime: Bool {
        guard let userColor, let gameData = game.gameData else { return false }
        let speed = gameData.timeControl.speed
            ?? gameData.timeControl.inferredSpeed(boardWidth: gameData.width, boardHeight: gameData.height)
        guard speed?.isRealtime != true, clock(userColor).running,
              let left = userTimeUntilTimeout else { return false }
        return left < homeLowTimeThreshold
    }

    func chipTime(_ color: StoneColor) -> String {
        if let left = chipTimeLeft(color) {
            return timeString(timeLeft: left)
        }
        let state = clock(color)
        if state.isScoring { return state.accepted ? String(localized: "Accepted") : "—" }
        return state.firstMoveDeadline ? String(localized: "Waiting…") : state.compactUnavailableTimeText
    }

    func chipTimeLeft(_ color: StoneColor) -> TimeInterval? {
        clock(color).chipTimeLeft
    }

    #if targetEnvironment(macCatalyst)
    /// The game switcher and Home show the same deadline. Keep seconds
    /// for live clocks. Never round a correspondence deadline up.
    func macClockText(_ color: StoneColor, live: Bool) -> String {
        guard let left = chipTimeLeft(color) else { return chipTime(color) }
        let time = GameControlClock(timeLeft: left)
        if live || time.seconds < 60 { return time.text }
        let precision = time.seconds >= 86_400 ? 3600 : 60
        return durationString(seconds: time.seconds / precision * precision)
    }
    #endif

    /// Overtime keeps its periods or stones beside the time; the main time
    /// needs no note, since the line under the name says what follows it.
    func chipDetail(_ color: StoneColor) -> String? {
        let state = clock(color)
        guard !state.isScoring, !state.isFinished, state.canShowTimer,
              !state.firstMoveDeadline, let time = state.thinkingTime,
              (time.thinkingTimeLeft ?? 0) <= 0 else { return nil }
        switch game.gameData?.timeControl.system {
        case .ByoYomi?, .Canadian?:
            let detail = state.inlineTimeDetail
            return detail.isEmpty ? nil : detail
        default:
            return nil
        }
    }

    /// Whether the game waits on the user, accepting stone removal included,
    /// as Home's sections decide it.
    var awaitsUser: Bool {
        guard let user else { return false }
        return game.requiresUserAction(forPlayerWithId: user.id)
    }

    var turnText: String {
        guard userColor != nil else { return "" }
        return awaitsUser
            ? String(localized: "Your move", comment: "Status indicating that it is the player's turn to move.")
            : String(localized: "Their move")
    }

    /// The whole row in one VoiceOver label, as the canvas's row button reads.
    func accessibilityLabel(hidesRank: Bool) -> String {
        var parts = [String]()
        if let opponent { parts.append([opponent.usernameAndRank(hidesRank: hidesRank), turnText].filter { !$0.isEmpty }.joined(separator: ", ")) }
        if let note { parts.append(note.text) }
        let topName = opponent?.username ?? (topColor == .black ? String(localized: "Black") : String(localized: "White"))
        parts.append("\(topName): \(chipTime(topColor))")
        if userColor != nil {
            parts.append("\(String(localized: "You")): \(chipTime(bottomColor))")
        } else if let player = game.currentPlayer(with: bottomColor) {
            parts.append("\(player.username): \(chipTime(bottomColor))")
        }
        if userLowOnTime { parts.append(String(localized: "Low on time", comment: "Homeview - VoiceOver: under 12 hours left on the user's running clock")) }
        return parts.joined(separator: ". ")
    }
}

// MARK: - Clock chip

/// A clock folded into a chip in its side's stone colors. A highlight shows
/// whose time is running, with a warning when the user's time is low.
struct HomeClockChip<Leading: View>: View {
    enum Size {
        case row, tile

        var minHeight: CGFloat { self == .row ? 28 : 34 }
        var radius: CGFloat { self == .row ? 8 : 9 }
        var padding: CGFloat { self == .row ? 9 : 10 }
    }

    @ObservedObject var game: Game
    let facts: HomeGameFacts
    let color: StoneColor
    var size: Size = .row
    /// Activity's low time (`ActivityModel.isLowOnTime`), which also counts
    /// a live game's last seconds: the chip wears the warning look.
    var marksLowTime = false
    @ViewBuilder var leading: () -> Leading

    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var state: GameDetailClockState { facts.clock(color) }
    private var lowOnTime: Bool { color == facts.userColor && facts.userLowOnTime }
    private var warning: Bool { marksLowTime || lowOnTime || (state.running && state.suddenDeath) }
    private var warningColor: Color { theme.clockSuddenDeathAccent(color, scheme: colorScheme) }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: size.radius, style: .continuous) }

    var body: some View {
        let timeDetail = facts.chipDetail(color)
        HStack(spacing: 4) {
            leading()
            Spacer(minLength: 4)
            statusIcon
            Text(verbatim: facts.chipTime(color))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(warning ? warningColor : theme.identityForeground(color))
                .lineLimit(1)
                .layoutPriority(1)
            if let timeDetail {
                Text(verbatim: timeDetail)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(warning ? warningColor : theme.identitySecondary(color))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(theme.identityForeground(color))
        .padding(.horizontal, size.padding)
        .frame(minHeight: size.minHeight)
        .background {
            if theme == .whittledWoodland {
                let ink = warning ? warningColor : theme.clockAccent(color)
                WhittledWoodlandControlSurface(color: color, cornerRadius: size.radius, isIdentity: true,
                                               runningInk: state.running || lowOnTime ? ink : nil)
            } else if theme == .goldenCrumb {
                GoldenCrumbCookieSurface(color: color, cornerRadius: size.radius)
            } else if theme == .feltMeadow {
                FeltControlSurface(color: color, shape: shape, runningClock: state.running || lowOnTime,
                                   isWarning: warning)
            } else if theme == .christmasKeepsakes {
                ChristmasOrnamentSurface(color: color, role: .clock, compact: true)
            } else if theme == .nightGarden {
                NightGardenPaneSurface(color: color, role: .clock, compact: true,
                                       highlight: .init(active: state.running || lowOnTime, warning: warning))
            } else {
                shape.fill(LinearGradient(colors: theme.identityChipColors(color),
                                          startPoint: .top, endPoint: .bottom))
                    .overlay {
                        if theme == .paperBlossoms {
                            if state.running || lowOnTime {
                                PaperBlossomsClockPrint(shape: shape, color: color, isWarning: warning,
                                    placement: .strip(carriesSecondaryText: size == .tile || timeDetail != nil))
                            }
                            shape.strokeBorder(theme.identityChipBorder(color), lineWidth: 1)
                        } else if theme.usesTintedClockShoulder && (state.running || lowOnTime) {
                            TintedClockShoulder(theme: theme, color: color, isWarning: warning, shape: shape)
                        }
                    }
            }
        }
        .overlay {
            if theme != .whittledWoodland && theme != .nightGarden && theme != .paperBlossoms { ring }
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        let iconSize: CGFloat = size == .row ? 10 : 11
        if state.isScoring {
            if state.accepted {
                Image(systemName: "checkmark")
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(theme.identitySecondary(color))
            }
        } else if state.paused && state.isToMove {
            Image(systemName: "pause.fill")
                .font(.system(size: iconSize))
                .foregroundStyle(theme.identitySecondary(color))
        } else if state.running {
            // The hourglass means the time is running.
            Image(systemName: "hourglass")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(warning ? warningColor : theme.homeChipAccent(color))
        }
    }

    /// Strokes, not blurred shadows: a list of rows must scroll smoothly.
    @ViewBuilder
    private var ring: some View {
        if theme.isFlowingInk || theme == .christmasKeepsakes {
            GameDetailMatteClockOutline(color: color, isRunning: state.running || lowOnTime,
                                        isWarning: warning, cornerRadius: size.radius)
        } else if theme == .frostPine {
            shape.strokeBorder(theme.identityChipBorder(color), lineWidth: 1)
                .overlay {
                    if let highlight = FrostPineClockHighlight(active: state.running || lowOnTime, warning: warning) {
                        highlight.edge(on: shape, contrast: contrast)
                    }
                }
        } else if (state.running || lowOnTime) && theme != .feltMeadow && !theme.usesTintedClockShoulder {
            let ringColor = warning ? warningColor : theme.turnOutline(scheme: colorScheme)
            let glowColor = warning ? warningColor : theme.turnGlow
            shape.strokeBorder(ringColor, lineWidth: 1)
                .background {
                    shape.inset(by: -2.5).stroke(glowColor.opacity(colorScheme == .dark ? 0.5 : 0.4), lineWidth: 3)
                }
        } else {
            shape.strokeBorder(theme.identityChipBorder(color), lineWidth: 1)
        }
    }
}

// MARK: - Opponent name

struct HomePlayerName: View {
    let player: OGSUser
    let surface: StoneColor?
    var extra: Int? = nil
    var nameFont: Font = .callout.weight(.semibold)
    var rankFont: Font = .subheadline
    var accessibilityIdentifier = ""
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    /// On a panel the surface follows the appearance; on a chip, the stone.
    private var roleSurface: StoneColor { surface ?? (colorScheme == .dark ? .black : .white) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            let name = Text(verbatim: player.username)
                .font(nameFont)
                .foregroundStyle(theme.roleColor(for: player, on: roleSurface))
                .lineLimit(1)
            if accessibilityIdentifier.isEmpty {
                name
            } else {
                name.accessibilityIdentifier(accessibilityIdentifier)
            }
            if !hidesRank {
                Text(verbatim: player.formattedRank)
                    .font(rankFont)
                    .modifier(HomeSecondaryText(surface: surface))
                    .lineLimit(1)
                    .fixedSize()
            }
            if let extra {
                Text(verbatim: "+\(extra)")
                    .font(rankFont.weight(.semibold))
                    .modifier(HomeSecondaryText(surface: surface))
                    .fixedSize()
                    .accessibilityLabel(Text("\(extra) teammates", comment: "Homeview - VoiceOver: more players on the opponent's rengo team"))
            }
        }
    }
}

/// Secondary text on a panel follows Game Detail's panels; on a chip it
/// uses the chip's own secondary pigment.
struct HomeSecondaryText: ViewModifier {
    var surface: StoneColor? = nil
    @Environment(\.surroundTheme) private var theme

    func body(content: Content) -> some View {
        if let surface {
            content.foregroundStyle(theme.identitySecondary(surface))
        } else {
            content.gameDetailSecondaryText()
        }
    }
}

// MARK: - Row (Compact)

/// The Compact row: a 120 pt board (never smaller: it is about the smallest
/// a board stays legible), the opponent, one line, and the two clocks.
struct HomeGameRow: View {
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @ObservedObject var game: Game
    var opensGame: () -> Void
    var navigationAccessibilityIdentifier = ""
    /// Rows after the first in a grouped panel draw a hairline above the text.
    var showsSeparator = false

    @EnvironmentObject private var ogs: OGSService
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The board stays 120 pt; the text beside it grows with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = HomeGameRow.boardSize + 20

    static let boardSize: CGFloat = 120

    private var facts: HomeGameFacts { HomeGameFacts(game: game, user: ogs.user) }

    var body: some View {
        let facts = facts
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    board(facts)
                    details(facts)
                }
                .padding(12)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    board(facts)
                        .padding(.vertical, 10)
                    details(facts)
                        .padding(.top, 12)
                        .padding(.bottom, 10)
                        .padding(.trailing, 12)
                        .overlay(alignment: .top) {
                            if showsSeparator {
                                Rectangle()
                                    .fill(GameDetailSurfaceStyle(role: .panelBorder))
                                    .frame(height: 0.5)
                            }
                        }
                }
                .padding(.leading, 12)
                .frame(height: max(rowHeight, Self.boardSize + 20))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: opensGame)
        .modifier(GameRowMenu(game: game, open: opensGame))
    }

    private func board(_ facts: HomeGameFacts) -> some View {
        HomeBoardButton(game: game, opensGame: opensGame,
                        accessibilityIdentifier: navigationAccessibilityIdentifier,
                        accessibilityLabel: facts.accessibilityLabel(hidesRank: hidesRank))
            .frame(width: Self.boardSize, height: Self.boardSize)
    }

    private func details(_ facts: HomeGameFacts) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let opponent = facts.opponent {
                let identifier = navigationAccessibilityIdentifier.isEmpty
                    ? "" : "\(navigationAccessibilityIdentifier).playerInfo"
                if facts.note == .conditionalMoves, game.ogsID != nil {
                    // Give the two adjacent actions their own hit areas.
                    // Otherwise a tap on the name can open Conditional moves.
                    Button(action: opensGame) {
                        HomePlayerName(player: opponent, surface: nil, extra: facts.opponentTeamExtra)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(identifier)
                } else {
                    HomePlayerName(player: opponent, surface: nil, extra: facts.opponentTeamExtra,
                                   accessibilityIdentifier: identifier)
                }
            }
            if let note = facts.note {
                HomeGameNoteLine(game: game, note: note)
            }
            Spacer(minLength: 6)
            HomeClockChip(game: game, facts: facts, color: facts.topColor) { EmptyView() }
                .accessibilityElement(children: .combine)
            HomeClockChip(game: game, facts: facts, color: facts.bottomColor) {
                if facts.userColor != nil {
                    Text("You")
                        .font(.caption.weight(.medium))
                        .opacity(0.72)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The line under the name. When it says conditional moves are set, it is
/// the button that shows them, as the old row's envelope button was.
private struct HomeGameNoteLine: View {
    @ObservedObject var game: Game
    let note: HomeGameNote
    @Environment(\.surroundTheme) private var theme

    var body: some View {
        if note == .conditionalMoves, let gameID = game.ogsID {
            ConditionalMovesButton(game: game, context: .home(gameID: gameID), usesHomeLineStyle: true)
        } else {
            HStack(spacing: 4) {
                switch note {
                case .paused:
                    Image(systemName: "pause.fill").font(.system(size: 10))
                case .teammateMove, .userNextOnTeam:
                    Image(systemName: "person.2").font(.system(size: 11))
                default:
                    EmptyView()
                }
                Text(verbatim: note.text)
                    .lineLimit(1)
            }
            .font(.footnote)
            .modifier(HomeSecondaryText())
        }
    }
}

// MARK: - Tile (Large)

/// The Large tile: the board edge to edge between the two chips. Boards are
/// never smaller than `HomeLayout.largeBoardSize`, where a 19×19 stone
/// reaches the 14 pt detail threshold, so a theme's textures and art show.
struct HomeGameTile: View {
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @ObservedObject var game: Game
    var opensGame: () -> Void
    var navigationAccessibilityIdentifier = ""

    @EnvironmentObject private var ogs: OGSService
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.boardAppearance) private var boardAppearance
    @Environment(\.displayScale) private var displayScale

    static var minimumWidth: CGFloat { HomeLayout.largeTileWidth }

    var body: some View {
        let facts = HomeGameFacts(game: game, user: ogs.user)
        BoardColumnLayout(spacing: 8, board: BoardDepthPlacement(
            boardWidth: game.currentPosition.width, boardHeight: game.currentPosition.height,
            showsCoordinates: false, displayScale: displayScale, depth: boardAppearance.boardDepth)) {
            HomeClockChip(game: game, facts: facts, color: facts.topColor, size: .tile) {
                if let opponent = facts.opponent {
                    HomePlayerName(player: opponent, surface: facts.topColor, extra: facts.opponentTeamExtra,
                                   nameFont: .subheadline.weight(.semibold), rankFont: .footnote)
                }
            }
            // The combined chip carries the name's identifier, as the row's name does.
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(navigationAccessibilityIdentifier.isEmpty
                                     ? "" : "\(navigationAccessibilityIdentifier).playerInfo")
            HomeBoardButton(game: game, opensGame: opensGame,
                            accessibilityIdentifier: navigationAccessibilityIdentifier,
                            accessibilityLabel: facts.accessibilityLabel(hidesRank: hidesRank))
                .aspectRatio(1, contentMode: .fit)
            HomeClockChip(game: game, facts: facts, color: facts.bottomColor, size: .tile) {
                if facts.userColor != nil {
                    Text("You")
                        .font(.footnote.weight(.medium))
                        .opacity(0.72)
                    if !game.isUserTurn, !game.conditionalMoveBranches.isEmpty, let gameID = game.ogsID {
                        // Dark page ink is too pale for the white clock chip.
                        ConditionalMovesButton(game: game, context: .home(gameID: gameID), usesHomeLineStyle: true,
                                               showsHomeLineTitle: false,
                                               homeIconColor: theme.isFlowingInk && colorScheme == .dark
                                                ? theme.identityForeground(facts.bottomColor) : nil)
                    }
                } else if let player = game.currentPlayer(with: facts.bottomColor) {
                    HomePlayerName(player: player, surface: facts.bottomColor,
                                   nameFont: .subheadline.weight(.semibold), rankFont: .footnote)
                }
            }
            .accessibilityElement(children: .contain)
        }
        .padding(HomeLayout.largeTilePadding)
        .contentShape(Rectangle())
        .onTapGesture(perform: opensGame)
        .modifier(GameRowMenu(game: game, open: opensGame))
    }
}

#if targetEnvironment(macCatalyst)
// MARK: - Mac Home

/// Highlight the space around the board, leaving the board and stones untouched.
struct MacHomeCellSurface: ViewModifier {
    let showsSeparator: Bool
    var cornerRadius: CGFloat = 0
    @Environment(\.surroundTheme) private var theme
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(theme.foreground.opacity(hovering ? 0.065 : 0))
            }
            .overlay(alignment: .top) {
                if showsSeparator {
                    Rectangle().fill(GameDetailSurfaceStyle(role: .panelBorder)).frame(height: 0.5)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Unlike a filled action, this text sits directly on the panel or the
/// scene. Use the theme's accent for lettering on that surface.
struct MacHomeActionText: ViewModifier {
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.foregroundStyle(theme.homeChipAccent(colorScheme == .dark ? .black : .white))
    }
}

struct MacHomeGameCard: View {
    @AppStorage(.hidesRank) private var hidesRank: Bool
    enum Style { case live, tile, row }

    @ObservedObject var game: Game
    let style: Style
    var showsSeparator = false
    let opensGame: () -> Void

    @EnvironmentObject private var ogs: OGSService
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    private var facts: HomeGameFacts {
        HomeGameFacts(game: game, user: ogs.user, isConnected: ogs.socketStatus == .connected)
    }

    private var identifier: String { SurroundUITestContract.AccessibilityID.homeGame(game) }

    var body: some View {
        Group {
            switch style {
            case .tile: tile
            case .live, .row: row
            }
        }
        .modifier(MacHomeCellSurface(showsSeparator: showsSeparator, cornerRadius: style == .row ? 0 : 10))
        .onTapGesture(perform: opensGame)
        .modifier(GameRowMenu(game: game, open: opensGame))
    }

    private var metadata: String {
        var parts = [String]()
        if style == .live {
            switch game.resolvedSpeed {
            case .live: parts.append(String(localized: "Live"))
            case .rapid: parts.append(String(localized: "Rapid"))
            case .blitz: parts.append(String(localized: "Blitz"))
            default: break
            }
        }
        parts.append(ActivityRowContents.board(width: game.width, height: game.height))
        if let data = game.gameData {
            if style != .tile {
                let control = data.timeControl.system.shortDescription
                if !control.isEmpty { parts.append(control) }
            }
            parts.append(String(localized: "Move \(game.currentPosition.lastMoveNumber)"))
        }
        return parts.joined(separator: " · ")
    }

    private var liveLowTime: Bool {
        guard style == .live, facts.isConnected, let user = ogs.user,
              let live = ActivityModel.LiveGame(game: game, userID: user.id) else { return false }
        return ActivityModel.isLowOnTime(live)
    }

    private var board: some View {
        var label = [facts.accessibilityLabel(hidesRank: hidesRank), metadata].joined(separator: ". ")
        if liveLowTime { label += ". " + String(localized: "Low on time") }
        return HomeBoardButton(game: game, opensGame: opensGame,
                               accessibilityIdentifier: identifier, accessibilityLabel: label)
            .help(Text(verbatim: label))
    }

    @ViewBuilder
    private var player: some View {
        let nameFont = Font.system(size: style == .live ? 15 : 14, weight: .semibold)
        if let opponent = facts.opponent {
            HomePlayerName(player: opponent, surface: nil, extra: facts.opponentTeamExtra,
                           nameFont: nameFont, rankFont: .system(size: style == .live ? 14 : 12),
                           accessibilityIdentifier: "\(identifier).playerInfo")
        } else {
            Text(verbatim: game.gameName ?? String(localized: "Loading game…"))
                .font(nameFont)
                .lineLimit(1)
                .accessibilityIdentifier("\(identifier).playerInfo")
        }
    }

    /// The envelope is its own control, independent of the row's game action.
    @ViewBuilder
    private var plan: some View {
        if !game.isUserTurn, !game.conditionalMoveBranches.isEmpty, let gameID = game.ogsID {
            ConditionalMovesButton(game: game, context: .home(gameID: gameID),
                                   usesHomeLineStyle: true, showsHomeLineTitle: false)
        }
    }

    private var status: String? {
        guard let note = facts.note else { return nil }
        return switch note {
        case .stoneRemoval, .paused, .teammateMove, .userNextOnTeam: note.text
        default: nil
        }
    }

    /// Live and Compact share the same thumbnail, name and trailing clock edges.
    private var row: some View {
        HStack(spacing: 12) {
            board.frame(width: HomeGameRow.boardSize, height: HomeGameRow.boardSize)
            if style == .live {
                liveDetails
                Spacer(minLength: 0)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    liveClockRow(facts.topColor)
                    liveClockRow(facts.bottomColor)
                }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    player
                    Text(verbatim: [status, metadata].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12))
                        .modifier(HomeSecondaryText())
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                plan
                clock(correspondenceColor)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, style == .live ? 10 : 8)
    }

    private var liveDetails: some View {
        VStack(alignment: .leading, spacing: 4) {
            player
            Text(verbatim: metadata)
                .font(.system(size: 12))
                .modifier(HomeSecondaryText())
                .lineLimit(2)
            HStack(spacing: 8) {
                let text = status ?? facts.turnText
                if !text.isEmpty {
                    let ink = facts.awaitsUser
                        ? theme.homeChipAccent(colorScheme == .dark ? .black : .white)
                        : theme.detailSecondaryForeground
                    HStack(spacing: 5) {
                        Circle().frame(width: 6, height: 6)
                        Text(verbatim: text).font(.system(size: 12, weight: .medium)).lineLimit(2)
                    }
                    .foregroundStyle(ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(ink.opacity(0.14), in: Capsule())
                }
                plan
            }
            .padding(.top, 5)
        }
    }

    private func liveClockRow(_ color: StoneColor) -> some View {
        let state = facts.clock(color)
        let player = game.currentPlayer(with: color)
        let name = player?.id == ogs.user?.id ? state.roleName : player?.username ?? state.roleName
        return GridRow {
            Text(verbatim: name)
                .font(.system(size: 13))
                .lineLimit(1)
                .modifier(HomeSecondaryText())
            clock(color)
                .gridColumnAlignment(.trailing)
        }
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 8) {
            board.aspectRatio(1, contentMode: .fit)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    player
                    Spacer(minLength: 0)
                    clock(correspondenceColor)
                }
                HStack(spacing: 4) {
                    Text(verbatim: metadata)
                        .font(.system(size: 12))
                        .modifier(HomeSecondaryText())
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    plan
                }
                if let status {
                    Text(verbatim: status)
                        .font(.system(size: 12))
                        .modifier(HomeSecondaryText())
                        .lineLimit(2)
                }
            }
        }
        .padding(MacHomeLayout.tilePadding)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The one time under a correspondence board follows the side to move.
    /// In scoring, show the acceptance countdown for the side still to act.
    private var correspondenceColor: StoneColor {
        if game.gamePhase == .stoneRemoval {
            return facts.awaitsUser ? facts.bottomColor : facts.topColor
        }
        return facts.clock(.black).isToMove ? .black : .white
    }

    private func clock(_ color: StoneColor) -> some View {
        let state = facts.clock(color)
        let low = color == facts.userColor && (style == .live ? liveLowTime : facts.userLowOnTime)
        let warning = low || (state.running && state.suddenDeath)
        let active = state.isScoring ? facts.isConnected && !state.accepted
            : state.running && (style == .live || facts.awaitsUser)
        let accent = theme.clockSuddenDeathAccent(colorScheme == .dark ? .black : .white, scheme: colorScheme)
        let normal = style == .live ? theme.foreground : theme.detailSecondaryForeground
        return HStack(spacing: 3) {
            if warning {
                Image(systemName: "exclamationmark.circle").font(.caption)
            }
            Text(verbatim: facts.macClockText(color, live: style == .live))
                .font(.system(size: style == .live ? 16 : 14, weight: .semibold))
                .monospacedDigit()
            if let detail = facts.chipDetail(color) {
                Text(verbatim: detail).font(.caption)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .layoutPriority(1)
        .foregroundStyle(warning ? accent : (active ? theme.homeChipAccent(colorScheme == .dark ? .black : .white) : normal))
    }
}
#endif

// MARK: - Board

/// The board is the row's button; the rest of the row opens the game with
/// a tap, so the conditional-moves line keeps its own button.
private struct HomeBoardButton: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject var game: Game
    var opensGame: () -> Void
    var accessibilityIdentifier: String
    var accessibilityLabel: String

    var body: some View {
        Button(action: opensGame) {
            ZStack {
                ZStack {
                    PositionBoardView(boardPosition: game.currentPosition).equatable()
                    if game.gameData == nil {
                        Rectangle().fill(GameDetailSurfaceStyle(role: .panel).opacity(reduceTransparency ? 1 : 0.65))
                        ProgressView()
                            .accessibilityLabel(Text("Loading game…"))
                    }
                }
                .allowsHitTesting(false)
                Color.clear.contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }
}

// MARK: - Surfaces

/// A themed card: the theme's panel with its border, as in Game Detail.
struct HomeCard: ViewModifier {
    var cornerRadius: CGFloat = 18

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(GameDetailSurfaceStyle(role: .panel), in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(GameDetailSurfaceStyle(role: .panelBorder), lineWidth: 1) }
    }
}

/// A row on a screen that wears the theme sits on Home's card over the
/// theme's scene. Classic keeps the screen's plain page, and the row stays as
/// it was there.
struct HomeCardOnScene: ViewModifier {
    var padding: CGFloat = 0
    @Environment(\.surroundTheme) private var theme

    func body(content: Content) -> some View {
        if theme.hasScene {
            content
                .padding(padding)
                .modifier(HomeCard())
        } else {
            content
        }
    }
}

/// Links and small actions use a pigment readable on the theme's cards.
struct HomeActionText: ViewModifier {
    @Environment(\.surroundTheme) private var theme

    func body(content: Content) -> some View {
        content.foregroundStyle(theme.homeActionForeground)
    }
}

/// The main action: white on the theme's action color, as New game is.
struct HomeActionSurface: ViewModifier {
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .foregroundStyle(.white)
            .background(theme.prominentActionFill, in: Capsule())
            .overlay {
                Capsule().strokeBorder(.white.opacity(contrast == .increased ? 1 : 0.3),
                                       lineWidth: contrast == .increased ? 2 : 1)
            }
    }
}

// MARK: - Placeholder

/// The first load's placeholder row: static shapes, no shimmer.
struct HomeSkeletonRow: View {
    var showsSeparator = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.quaternary)
                .frame(width: HomeGameRow.boardSize, height: HomeGameRow.boardSize)
                .padding(.vertical, 10)
            VStack(alignment: .leading, spacing: 8) {
                Capsule().fill(.quaternary).frame(width: 120, height: 14)
                Capsule().fill(.quaternary).frame(width: 160, height: 10)
                Spacer(minLength: 6)
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary).frame(height: 28)
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary).frame(height: 28)
            }
            .padding(.vertical, 12)
            .padding(.trailing, 12)
            .overlay(alignment: .top) {
                if showsSeparator {
                    Rectangle().fill(GameDetailSurfaceStyle(role: .panelBorder)).frame(height: 0.5)
                }
            }
        }
        .padding(.leading, 12)
        .frame(height: HomeGameRow.boardSize + 20)
        .accessibilityHidden(true)
    }
}
