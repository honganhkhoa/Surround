//
//  ActiveGamesCarousel.swift
//  Surround
//
//  Created by Anh Khoa Hong on 9/9/20.
//

import SwiftUI
import Combine

/// The picker of the user's games at the shown game's speed, the shown game
/// ringed. It has no heading of its own: in the in-game control's popover it
/// sits above Activity's sections, whose Live games already says what it is.
struct ActiveGamesCarousel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var currentGame: Binding<Game?>
    @Namespace var selectingGame
    var activeGames: [Game]
    @State var scrollTarget: GameID?
    @State var discardNextScrollTarget = false
    @State var renderedCurrentGame: PassthroughSubject<Bool, Never> = PassthroughSubject<Bool, Never>()
    @State var renderedCurrentGameCollected: AnyPublisher<[Bool], Never> = PassthroughSubject<[Bool], Never>().eraseToAnyPublisher()
    var cellSize: CGFloat = 120.0
    var selectionRingPadding: CGFloat = 5.0
    var padding: CGFloat = 5.0
    var onSelectGame: (() -> Void)?
    /// Shows a picked game, as its Game Detail switches games. Without it
    /// the picker sets `currentGame` itself.
    var switchGame: ((Game) -> Void)?

    func gameCell(game: Game) -> some View {
        ActiveGamePopoverEntry(
            game: game,
            isSelected: game.ID == currentGame.wrappedValue?.ID,
            cellSize: cellSize,
            selectionRingPadding: selectionRingPadding,
            selectionNamespace: selectingGame
        ) {
            withAnimation(reduceMotion ? nil : .default) {
                discardNextScrollTarget = true
                if let switchGame {
                    switchGame(game)
                } else {
                    currentGame.wrappedValue = game
                }
                scrollTarget = game.ID
            }
            onSelectGame?()
        }
        .id(game.ID)
        .onChange(of: currentGame.wrappedValue) { _, _ in
            self.renderedCurrentGame.send(game == currentGame.wrappedValue)
        }
    }
    
    var body: some View {
        ScrollView(.horizontal) {
            ScrollViewReader { scrollView in
                LazyHStack(alignment: .bottom, spacing: 0) {
                    ForEach(activeGames) { game in
                        gameCell(game: game)
                    }
                }
                .padding(.horizontal, 5)
                .onChange(of: scrollTarget) { _, target in
                    if let target = target {
                        if discardNextScrollTarget {
                            discardNextScrollTarget = false
                        } else {
                            DispatchQueue.main.async {
                                withAnimation(reduceMotion ? nil : .default) {
                                    scrollView.scrollTo(target)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(height: cellSize + selectionRingPadding * 2 + padding * 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Active games"))
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gameActiveGamesCarousel)
        .onReceive(renderedCurrentGameCollected) { rendered in
            if rendered.allSatisfy({ !$0 }) {
                if scrollTarget != currentGame.wrappedValue?.ID {
                    scrollTarget = currentGame.wrappedValue?.ID
                }
            }
        }
        .onAppear {
            scrollTarget = currentGame.wrappedValue?.ID
            self.renderedCurrentGameCollected = self.renderedCurrentGame.collect(.byTime(DispatchQueue.main, 1.0)).eraseToAnyPublisher()
        }
    }
}

private struct ActiveGamePopoverEntry: View {
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.surroundTheme) private var theme
    @ObservedObject private var preferences = userDefaults
    @ObservedObject var game: Game
    let isSelected: Bool
    let cellSize: CGFloat
    let selectionRingPadding: CGFloat
    let selectionNamespace: Namespace.ID
    let onSelect: () -> Void

    private func playerLabel(_ player: OGSUser) -> String {
        player.usernameAndRank(hidesRank: preferences[.hidesRank] ?? false)
    }

    private var matchupLabel: String? {
        let versus = String(localized: "vs.")
        if let user = ogs.user, let color = game.stoneColor(of: user) {
            let opponentColor = color.opponentColor()
            let opponents = (game.rengo ? game.orderedRengoTeam[opponentColor] : nil)
                ?? game.currentPlayer(with: opponentColor).map { [$0] }
                ?? []
            if !opponents.isEmpty {
                return "\(versus) " + opponents.map(playerLabel).joined(separator: ", ")
            }
        }
        if let black = game.blackPlayer, let white = game.whitePlayer {
            return "\(playerLabel(black)) \(versus) \(playerLabel(white))"
        }
        return nil
    }

    private var accessibilityLabel: String {
        let gameName = game.gameName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var parts = [gameName, matchupLabel ?? ""].filter { !$0.isEmpty }
        if parts.isEmpty { parts.append(String(localized: "Game")) }
        let status = game.status
        if !status.isEmpty { parts.append(status) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .trailing) {
                ZStack(alignment: .center) {
                    if game.gamePhase == .stoneRemoval {
                        theme.stoneRemovalMark.cornerRadius(3)
                    } else if game.clock?.currentPlayerId == ogs.user?.id {
                        theme.userTurnMark.cornerRadius(3)
                            .shadow(color: theme.userTurnGlow ?? .clear, radius: 5)
                    } else {
                        theme.idleGameMark(scheme: colorScheme)
                    }
                    PositionBoardView(boardPosition: game.currentPosition).equatable()
                        .frame(width: cellSize, height: cellSize)
                        .padding(.horizontal, 5)
                    if isSelected {
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(style: StrokeStyle(lineWidth: 2, dash: [5]))
                            .padding(1)
                            .foregroundColor(Color(UIColor.label))
                            .matchedGeometryEffect(id: "selectionIndicator", in: selectionNamespace)
                    }
                }
                .frame(width: cellSize + selectionRingPadding * 2, height: cellSize + selectionRingPadding * 2)
            }
            .padding(.horizontal, selectionRingPadding / 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gameActiveGamesEntry(game))
        .contentShape(Rectangle())
        .hoverEffect(.lift)
    }
}

#if DEBUG
private struct ActiveGamesCarouselPreviewState {
    let games: [Game]
    var currentGame: Game?

    init() {
        let games = [
            TestData.Ongoing19x19wBot1,
            TestData.Ongoing19x19wBot2,
            TestData.Ongoing19x19wBot3,
        ]
        self.games = games
        currentGame = games[0]
    }
}

#Preview("Active games carousel", traits: .fixedLayout(width: 350, height: 150)) {
    @Previewable @State var preview = ActiveGamesCarouselPreviewState()
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "kata-bot", id: 592684),
        activeGames: preview.games
    )

    ActiveGamesCarousel(
        currentGame: $preview.currentGame,
        activeGames: preview.games
    )
    .environmentObject(ogs)
}
#endif
