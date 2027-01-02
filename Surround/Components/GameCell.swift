//
//  GameCell.swift
//  Surround
//
//  Created by Anh Khoa Hong on 5/1/20.
//

import SwiftUI

struct PlayerInfoLine: View {
    @ObservedObject var game: Game
    @AppStorage(.hidesRank) private var hidesRank: Bool
    var color: StoneColor
    var displayMode: GameCell.CellDisplayMode
    var conditionalMovesContext: ConditionalMovesPresentationContext?
    var navigationAccessibilityIdentifier: String
    @EnvironmentObject var ogs: OGSService
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .subheadline)
    private var conditionalMovesLineMinimumHeight: CGFloat = 30

    var isUserLine: Bool {
        guard let user = ogs.user else {
            return false
        }
        if game.rengo {
            return game.gameData?.rengoTeams?[color].firstIndex(where: { $0.id == user.id }) != nil
        } else {
            return color == game.userStoneColor
        }
    }
    
    var body: some View {
        if displayMode == .full {
            HStack {
                Stone(color: color, shadowRadius: 1).frame(width: 15, height: 15)
                HStack(alignment: .firstTextBaseline) {
                    Group {
                        if isUserLine {
                            userLabel
                        } else {
                            if let player = game.currentPlayer(with: color) {
                                opponentLabel(player)
                            }
                        }
                    }
                    if game.rengo, let rengoTeam = game.gameData?.rengoTeams?[color], rengoTeam.count > 1 {
                        HStack(spacing: 2) {
                            Text(verbatim: "+ \(rengoTeam.count - 1)×")
                            Image(systemName: "person.fill")
                        }
                        .font(.subheadline)
                    }
                    Spacer()
                    #if targetEnvironment(macCatalyst)
                    publicClock
                    #else
                    InlineTimerView(timeControl: game.gameData?.timeControl, clock: game.clock, player: color, pauseControl: game.pauseControl)
                    #endif
                }
            }
            .frame(
                minHeight: conditionalMovesContext == nil
                    ? nil
                    : conditionalMovesLineMinimumHeight
            )
        } else {
            HStack(alignment: .top) {
                Stone(color: color, shadowRadius: 1).frame(width: 15, height: 15)
                    .offset(y: 2)
                VStack(alignment: .leading) {
                    HStack {
                        Group {
                            if isUserLine {
                                userLabel
                            } else {
                                if let player = game.currentPlayer(with: color) {
                                    opponentLabel(player)
                                }
                            }
                        }
                        if game.rengo, let rengoTeam = game.gameData?.rengoTeams?[color], rengoTeam.count > 1 {
                            HStack(spacing: 2) {
                                Text(verbatim: "+ \(rengoTeam.count - 1)×")
                                Image(systemName: "person.fill")
                            }
                            .font(.subheadline)
                        }
                    }
                    InlineTimerView(timeControl: game.gameData?.timeControl, clock: game.clock, player: color, pauseControl: game.pauseControl)
                }
                Spacer()
            }
        }
    }

    #if targetEnvironment(macCatalyst)
    /// Public Games uses Home's clock state, including its last connected
    /// position. Give the digits room before truncating a long player name.
    private var publicClock: some View {
        let facts = HomeGameFacts(game: game, user: ogs.user, isConnected: ogs.socketStatus == .connected)
        let state = facts.clock(color)
        let detail = state.canShowTimer && !state.firstMoveDeadline && !state.isScoring && !state.isFinished
            ? state.inlineTimeDetail : ""
        let surface: StoneColor = colorScheme == .dark ? .black : .white
        let ink = state.suddenDeath ? theme.clockSuddenDeathAccent(surface, scheme: colorScheme)
            : state.running ? theme.homeChipAccent(surface) : theme.foreground
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if state.reconnecting {
                Image(systemName: "wifi.slash")
            } else if state.paused && !state.isScoring && !state.isFinished {
                Image(systemName: "pause.fill")
            } else if state.running {
                Image(systemName: "hourglass")
            }
            Text(verbatim: facts.macClockText(color, live: true))
                .font(.system(size: 14, weight: .semibold))
            if !detail.isEmpty {
                Text(verbatim: detail)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(ink)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .layoutPriority(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(state.accessibilityLabel), \(state.accessibilityValue)"))
    }
    #endif

    @ViewBuilder
    private var userLabel: some View {
        Text("You")
            .font(Font.subheadline.bold())
            .padding(.horizontal, 3)
            .background(Color(UIColor.systemTeal).cornerRadius(5))
            .offset(x: -3)
        if let conditionalMovesContext,
           !game.conditionalMoveBranches.isEmpty {
            ConditionalMovesButton(
                game: game,
                context: conditionalMovesContext
            )
        }
    }

    @ViewBuilder
    private func opponentLabel(_ player: OGSUser) -> some View {
        #if targetEnvironment(macCatalyst)
        if displayMode == .full {
            HomePlayerName(player: player, surface: nil,
                           nameFont: .system(size: 14, weight: .semibold), rankFont: .system(size: 12),
                           accessibilityIdentifier: navigationAccessibilityIdentifier)
        } else {
            standardLabel(player)
        }
        #else
        standardLabel(player)
        #endif
    }

    @ViewBuilder
    private func standardLabel(_ player: OGSUser) -> some View {
        let label = Text(verbatim: player.usernameAndRank(hidesRank: hidesRank))
            .font(.subheadline)
            .bold()
            .lineLimit(1)
            // On a theme's card, its role colors read as they do on Home.
            .foregroundColor(theme.hasScene
                ? theme.roleColor(for: player, on: colorScheme == .dark ? .black : .white)
                : player.nameLabelColor)
        if navigationAccessibilityIdentifier.isEmpty {
            label
        } else {
            label.accessibilityIdentifier(navigationAccessibilityIdentifier)
        }
    }
}

struct GameCell: View {
    @ObservedObject var game: Game
    @AppStorage(.hidesRank) private var hidesRank: Bool
    var displayMode: CellDisplayMode = .full
    var opensGame: (() -> Void)?
    var showsConditionalMoves = false
    var navigationAccessibilityIdentifier = ""
    @EnvironmentObject var ogs: OGSService
    @Environment(\.boardAppearance) private var boardAppearance
    @Environment(\.displayScale) private var displayScale

    enum CellDisplayMode: String, Codable {
        case full
        case compact
    }
    
    var gameOutCome: some View {
        VStack {
            if game.gameData?.winner == game.gameData?.players.black.id {
                Text("B+", comment: "Black wins (short status on large thumbnails)").font(.title).bold()
            } else {
                Text("W+", comment: "White wins (short status on large thumbnails)").font(.title).bold()
            }
            Text(game.gameData?.outcome ?? "")
        }
        .padding()
        .background(Color.gray.opacity(0.9))
        .cornerRadius(5)
    }

    private var conditionalMovesContext: ConditionalMovesPresentationContext? {
        guard showsConditionalMoves, let gameID = game.ogsID else {
            return nil
        }
        return .home(gameID: gameID)
    }

    private var playerInfoNavigationAccessibilityIdentifier: String {
        guard !navigationAccessibilityIdentifier.isEmpty else {
            return ""
        }
        return "\(navigationAccessibilityIdentifier).playerInfo"
    }

    private var navigationAccessibilityLabel: Text {
        if let gameName = game.gameName?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !gameName.isEmpty {
            return Text(verbatim: gameName)
        }
        if let user = ogs.user,
           let userColor = game.stoneColor(of: user),
           let opponent = game.currentPlayer(
            with: userColor.opponentColor()
           ) {
            let versus = String(localized: "vs.")
            return Text(verbatim: "\(versus) \(opponent.usernameAndRank(hidesRank: hidesRank))")
        }
        if let blackPlayer = game.blackPlayer,
           let whitePlayer = game.whitePlayer {
            let versus = String(localized: "vs.")
            return Text(
                verbatim: "\(blackPlayer.usernameAndRank(hidesRank: hidesRank)) \(versus) "
                    + whitePlayer.usernameAndRank(hidesRank: hidesRank)
            )
        }
        return Text("Game")
    }

    private var boardContent: some View {
        ZStack {
            PositionBoardView(boardPosition: game.currentPosition).equatable()
            if game.gameData == nil {
                Color(UIColor.systemBackground).opacity(0.65)
                ProgressView()
                    .accessibilityLabel(Text("Loading game…"))
            } else if game.gameData?.outcome != nil {
                gameOutCome
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var boardNavigation: some View {
        if let opensGame {
            Button(action: opensGame) {
                ZStack {
                    boardContent
                    Color.clear
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityIdentifier(navigationAccessibilityIdentifier)
            .accessibilityLabel(navigationAccessibilityLabel)
        } else {
            boardContent
        }
    }

    @ViewBuilder
    private var cellContent: some View {
        if displayMode == .full {
            // The players' lines run edge to edge with the board as drawn.
            BoardColumnLayout(board: BoardDepthPlacement(
                boardWidth: game.currentPosition.width, boardHeight: game.currentPosition.height,
                showsCoordinates: false, displayScale: displayScale, depth: boardAppearance.boardDepth)) {
                PlayerInfoLine(
                    game: game,
                    color: .black,
                    displayMode: displayMode,
                    conditionalMovesContext: conditionalMovesContext,
                    navigationAccessibilityIdentifier:
                        playerInfoNavigationAccessibilityIdentifier
                )
                boardNavigation
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxHeight: .infinity)
                PlayerInfoLine(
                    game: game,
                    color: .white,
                    displayMode: displayMode,
                    conditionalMovesContext: conditionalMovesContext,
                    navigationAccessibilityIdentifier:
                        playerInfoNavigationAccessibilityIdentifier
                )
            }
            .contentShape(Rectangle())
        } else {
            GeometryReader { geometry in
                HStack {
                    boardNavigation
                        .frame(width: geometry.size.height, height: geometry.size.height, alignment: .center)
                    VStack {
                        PlayerInfoLine(
                            game: game,
                            color: .black,
                            displayMode: displayMode,
                            conditionalMovesContext: conditionalMovesContext,
                            navigationAccessibilityIdentifier:
                                playerInfoNavigationAccessibilityIdentifier
                        )
                        PlayerInfoLine(
                            game: game,
                            color: .white,
                            displayMode: displayMode,
                            conditionalMovesContext: conditionalMovesContext,
                            navigationAccessibilityIdentifier:
                                playerInfoNavigationAccessibilityIdentifier
                        )
                    }
                }
            }
            .frame(minHeight: 120)
            .contentShape(Rectangle())
        }
    }

    var body: some View {
        if let opensGame {
            cellContent
                .onTapGesture(perform: opensGame)
                .modifier(GameRowMenu(game: game, open: opensGame))
        } else {
            // Public Games supplies one button for the entire card. It
            // owns its menu too, including the area around the board.
            cellContent
        }
    }
}

/// Local and demo games have no web destination. Every row supplies the
/// action it already uses so opening a result keeps its navigation stack.
struct GameRowOpenActions: View {
    let game: Game
    let open: () -> Void

    var body: some View {
        if WindowCommandHost.isSupported, let id = game.ogsID, id > 0 {
            Button(action: open) {
                // "Open" alone is the audience of a public challenge.
                Label("Open game", systemImage: "arrow.up.forward.app")
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gameMenuOpen(id))
            OpenGameWindowButton(game: game)
            if let url = game.ogsURL {
                GameLinkActions(url: url)
                Button { SystemPlatformServices.shared.open(url) } label: {
                    Label("Open in browser", systemImage: "safari")
                }
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gameMenuBrowser(id))
            }
        }
    }
}

struct GameRowMenu: ViewModifier {
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @ObservedObject var game: Game
    let open: () -> Void
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.openPlayerProfile) private var openPlayerProfile

    private var players: [OGSUser] {
        var seen = Set<Int>()
        return [StoneColor.black, .white].flatMap { color -> [OGSUser] in
            if game.rengo,
               let team = game.orderedRengoTeam[color]
                ?? game.gameData?.rengoTeams?[color],
               !team.isEmpty {
                return team
            }
            let player = color == .black ? game.blackPlayer : game.whitePlayer
            return player.map { [$0] } ?? []
        }
        .filter { player in
            player.id > 0
                && player.id != ogs.user?.id
                && seen.insert(player.id).inserted
        }
    }

    func body(content: Content) -> some View {
        let profilePlayers = players
        if let gameID = game.ogsID, gameID > 0,
           WindowCommandHost.isSupported || (openPlayerProfile != nil && !profilePlayers.isEmpty) {
            content.contextMenu {
                GameRowOpenActions(game: game, open: open)
                if let openPlayerProfile, !profilePlayers.isEmpty {
                    if WindowCommandHost.isSupported { Divider() }
                    ForEach(profilePlayers, id: \.id) { player in
                        Button {
                            openPlayerProfile(player)
                        } label: {
                            Label("View Profile", systemImage: "person.crop.circle")
                            Text(verbatim: player.usernameAndRank(hidesRank: hidesRank))
                        }
                        .accessibilityIdentifier(
                            SurroundUITestContract.AccessibilityID.profileGameMenuEntry(
                                gameID, player.id
                            )
                        )
                    }
                }
            }
            .modifier(GameLinkDrag(url: game.ogsURL))
        } else {
            content
        }
    }
}

#if DEBUG
#Preview("Rengo 3 vs. 1", traits: .fixedLayout(width: 375, height: 500)) {
    let game = TestData.Rengo3v1
    List([game]) { game in
        GameCell(game: game)
    }
    .listStyle(GroupedListStyle())
    .environmentObject(
        OGSService.previewInstance(user: OGSUser(username: "honganhkhoa", id: 1526))
    )
}

#Preview("Rengo 2 vs. 2 — Compact", traits: .fixedLayout(width: 375, height: 500)) {
    let game = TestData.Rengo2v2
    List([game]) { game in
        GameCell(game: game, displayMode: .compact)
    }
    .listStyle(GroupedListStyle())
    .environmentObject(
        OGSService.previewInstance(user: OGSUser(username: "honganhkhoa", id: 1526))
    )
}

#Preview("Handicap resignation — Dark", traits: .fixedLayout(width: 375, height: 500)) {
    let game = TestData.Resigned19x19HandicappedWithInitialState
    List([game]) { game in
        GameCell(game: game)
    }
    .listStyle(GroupedListStyle())
    .colorScheme(.dark)
    .environmentObject(
        OGSService.previewInstance(user: OGSUser(username: "hhs214", id: 749506))
    )
}

#Preview("Conditional moves — Full", traits: .fixedLayout(width: 390, height: 560)) {
    let game = Game.conditionalMovesPreviewFixture()
    GameCell(
        game: game,
        showsConditionalMoves: true
    )
    .padding()
    .environmentObject(
        OGSService.previewInstance(
            user: OGSUser(username: "kata-bot", id: 592684),
            activeGames: [game]
        )
    )
}

#Preview("Conditional moves — Compact", traits: .fixedLayout(width: 390, height: 150)) {
    let game = Game.conditionalMovesPreviewFixture()
    GameCell(
        game: game,
        displayMode: .compact,
        showsConditionalMoves: true
    )
    .padding()
    .environmentObject(
        OGSService.previewInstance(
            user: OGSUser(username: "kata-bot", id: 592684),
            activeGames: [game]
        )
    )
}
#endif
