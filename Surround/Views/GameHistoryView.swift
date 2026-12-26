//
//  GameHistoryView.swift
//  Surround
//
//  Paginated finished games, from Home or a player profile. An optional
//  opponent restricts the list to games between those two players.
//

import SwiftUI
import Combine

enum GameHistoryLoadStatus {
    case loading
    case failed
    case empty
}

struct GameHistoryLoadStatusView: View {
    struct AccessibilityIdentifiers {
        let loading: String
        let error: String
        let retry: String
        let empty: String
    }

    let status: GameHistoryLoadStatus
    let accessibilityIdentifiers: AccessibilityIdentifiers
    let emptyVerticalPadding: CGFloat
    let retry: () -> Void

    init(
        status: GameHistoryLoadStatus,
        accessibilityIdentifiers: AccessibilityIdentifiers,
        emptyVerticalPadding: CGFloat = 40,
        retry: @escaping () -> Void
    ) {
        self.status = status
        self.accessibilityIdentifiers = accessibilityIdentifiers
        self.emptyVerticalPadding = emptyVerticalPadding
        self.retry = retry
    }

    @ViewBuilder
    var body: some View {
        switch status {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding()
                .accessibilityIdentifier(accessibilityIdentifiers.loading)
        case .failed:
            VStack(spacing: 10) {
                Text(
                    "Couldn’t load game history",
                    comment: "GameHistoryView loading error"
                )
                .foregroundColor(.secondary)
                .accessibilityIdentifier(accessibilityIdentifiers.error)
                Button(action: retry) {
                    Text(
                        "Try Again",
                        comment: "GameHistoryView retry loading"
                    )
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(accessibilityIdentifiers.retry)
            }
            .frame(maxWidth: .infinity)
            .padding()
        case .empty:
            Text("No finished games yet")
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, emptyVerticalPadding)
                .accessibilityIdentifier(accessibilityIdentifiers.empty)
        }
    }
}

struct GameHistoryView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var nav: NavigationService
    @EnvironmentObject private var navigation: StackRouter

    private static let pageSize = 10

    let player: OGSUser?
    let opponentID: Int?
    let perspectivePlayerID: Int?

    private struct QueryIdentity: Equatable {
        let playerID: Int?
        let opponentID: Int?
        let viewerID: Int?
        let botGames: Bool
    }

    @State private var pagination = GameHistoryPaginationState()
    @State private var fetchCancellable: AnyCancellable?
    @State private var activeIdentity: QueryIdentity?
    @StateObject private var previewLoader = FinishedGamePreviewLoader()
    @State private var isVisible = false
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var gameThemeID = SurroundTheme.standard.rawValue
    @AppStorage(SettingKey<Bool>.themeAppliesToWholeApp.name, store: userDefaults)
    private var themeAppliesToWholeApp = true

    private var theme: SurroundTheme {
        SurroundTheme.current(storedID: gameThemeID, appliesToWholeApp: themeAppliesToWholeApp)
    }

    init(
        player: OGSUser? = nil,
        opponentID: Int? = nil,
        perspectivePlayerID: Int? = nil,
        pagination: GameHistoryPaginationState = GameHistoryPaginationState()
    ) {
        self.player = player
        self.opponentID = opponentID
        self.perspectivePlayerID = perspectivePlayerID
        _pagination = State(initialValue: pagination)
    }

    private var queryIdentity: QueryIdentity {
        QueryIdentity(
            playerID: player?.id ?? ogs.user?.id,
            opponentID: opponentID,
            viewerID: ogs.user?.id,
            botGames: player?.isBot == true
        )
    }

    var body: some View {
        historyContent
    }

    private var historyContent: some View {
        ScrollView {
            if let player {
                Text(verbatim: player.username)
                    .font(.headline)
                    .modifier(HomeSceneLegibility())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            #if targetEnvironment(macCatalyst)
            VStack(spacing: 12) {
                if !pagination.games.isEmpty {
                    MacHistoryTable(games: pagination.games,
                                    perspectivePlayerID: perspectivePlayerID ?? player?.id,
                                    identifier: rowIdentifier, lastRowAppeared: loadNextPage,
                                    open: openGame)
                }
                statusRow
            }
            .profileContentMargins()
            .padding(.vertical, 12)
            #else
            // On a theme's scene each game sits on its own card, as on Home.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300))],
                      spacing: theme.hasScene ? HomeLayout.rowSpacing : nil) {
                ForEach(pagination.games) { game in
                    HistoryGameCell(game: game, perspectivePlayerID: perspectivePlayerID ?? player?.id,
                                    inCard: theme.hasScene,
                                    retryPreview: { previewLoader.retry(game: game, using: ogs) }) { openGame(game) }
                    .accessibilityIdentifier(rowIdentifier(game))
                    .modifier(HomeCardOnScene())
                    .padding(.horizontal)
                    .historyPreviewDemand(for: game, loader: previewLoader, using: ogs,
                                          query: queryIdentity, screenIsVisible: isVisible)
                    .onAppear {
                        if game.ogsID == pagination.games.last?.ogsID {
                            loadNextPage()
                        }
                    }
                }
                statusRow
            }
            // Cards keep clear of the title and the bottom edge, as on Home.
            .padding(.top, theme.hasScene ? 8 : 0)
            .padding(.bottom, theme.hasScene ? 24 : 0)
            .background(theme.hasScene ? .clear : Color(colorScheme == .dark ? UIColor.systemGray5 : UIColor.white))
            #endif
        }
        // On the scroll view itself: after the backdrop, the identifier would
        // also mark the backdrop's empty host, and a first match finds that.
        .accessibilityIdentifier(
            player == nil
                ? SurroundUITestContract.AccessibilityID.screenGameHistory
                : SurroundUITestContract.AccessibilityID.screenProfileGameHistory
        )
        // The scene stays put behind the scrolling games.
        .background { if theme.hasScene { ThemeSceneBackdrop() } }
        .surroundTheme(theme)
        .onAppear {
            isVisible = true
            if let activeIdentity, activeIdentity != queryIdentity {
                resetPages(for: queryIdentity)
                return
            }
            activeIdentity = queryIdentity
            if !pagination.loadedOnce {
                loadNextPage()
            }
        }
        .onDisappear {
            isVisible = false
            previewLoader.cancel()
        }
        .onChange(of: queryIdentity) { _, identity in
            resetPages(for: identity)
        }
        .modifier(ThemeSceneNavigationTitle(title: Text("Game history"), theme: theme))
    }

    private func openGame(_ game: Game) {
        if player != nil {
            navigation.openGame(game, using: nav)
        } else {
            nav.showHistoryGame(game, in: navigation)
        }
    }

    private func rowIdentifier(_ game: Game) -> String {
        if player != nil, let gameID = game.ogsID {
            return SurroundUITestContract.AccessibilityID.profileHistoryGame(gameID)
        }
        return SurroundUITestContract.AccessibilityID.homeHistoryGame(game)
    }

    @ViewBuilder
    private var statusRow: some View {
        if let loadStatus {
            GameHistoryLoadStatusView(
                status: loadStatus,
                accessibilityIdentifiers: .init(
                    loading: SurroundUITestContract.AccessibilityID
                        .gameHistoryLoading,
                    error: SurroundUITestContract.AccessibilityID
                        .gameHistoryError,
                    retry: SurroundUITestContract.AccessibilityID
                        .gameHistoryRetry,
                    empty: SurroundUITestContract.AccessibilityID
                        .gameHistoryEmpty
                ),
                retry: loadNextPage
            )
            .modifier(HomeCardOnScene(padding: 8))
            .padding(.horizontal, theme.hasScene ? 16 : 0)
        }
    }

    private var loadStatus: GameHistoryLoadStatus? {
        if pagination.isLoading {
            return .loading
        }
        if pagination.lastRequestFailed {
            return .failed
        }
        if pagination.loadedOnce && pagination.games.isEmpty {
            return .empty
        }
        return nil
    }

    private func loadNextPage() {
        let identity = queryIdentity
        if activeIdentity == nil { activeIdentity = identity }
        guard activeIdentity == identity,
              let request = pagination.beginRequest(playerID: identity.playerID) else {
            return
        }
        fetchCancellable = ogs.fetchFinishedGames(
            playerId: request.playerID,
            page: request.page,
            pageSize: Self.pageSize,
            opponentId: identity.opponentID,
            botGames: identity.botGames,
            reusing: pagination.reusableGames
        )
            .map { page in
                GameHistoryPaginationState.PageResult.success(
                    games: page.games,
                    hasNextPage: page.hasNextPage
                )
            }
            .catch { _ in
                Just(GameHistoryPaginationState.PageResult.failure)
            }
            .receive(on: RunLoop.main)
            .sink { result in
                guard activeIdentity == identity, ogs.user?.id == identity.viewerID else { return }
                let action = pagination.finish(
                    result,
                    for: request,
                    currentPlayerID: queryIdentity.playerID
                )
                guard action != .ignored else {
                    return
                }

                fetchCancellable = nil
                if action == .loadNextPage {
                    // A shifted page can contain only ids already present.
                    // Advance again rather than waiting for a new last row
                    // whose `onAppear` can never fire.
                    DispatchQueue.main.async {
                        guard activeIdentity == identity else { return }
                        loadNextPage()
                    }
                }
            }
    }

    /// Invalidate both pagination tokens and the broader query when its player,
    /// opponent, or viewing account changes.
    private func resetPages(for identity: QueryIdentity) {
        previewLoader.cancel()
        fetchCancellable?.cancel()
        fetchCancellable = nil
        activeIdentity = identity
        pagination.reset(playerID: identity.playerID)
        loadNextPage()
    }
}

#if DEBUG
private func gameHistoryPreviewPagination(
    playerID: Int,
    result: GameHistoryPaginationState.PageResult
) -> GameHistoryPaginationState {
    var pagination = GameHistoryPaginationState()
    guard let request = pagination.beginRequest(playerID: playerID) else {
        preconditionFailure("A fresh preview pagination state must accept its first request.")
    }
    _ = pagination.finish(
        result,
        for: request,
        currentPlayerID: playerID
    )
    return pagination
}

private func gameHistoryPreview(
    result: GameHistoryPaginationState.PageResult
) -> some View {
    let user = OGSUser(username: "HongAnhKhoa", id: 314459)
    let pagination = gameHistoryPreviewPagination(
        playerID: user.id,
        result: result
    )

    return AppNavigationStack {
        GameHistoryView(pagination: pagination)
    }
    .environmentObject(OGSService.previewInstance(user: user))
    .environmentObject(NavigationService())
}

#Preview("Game history — Loaded") {
    gameHistoryPreview(
        result: .success(
            games: [TestData.Scored19x19Korean],
            hasNextPage: false
        )
    )
}

#Preview("Game history — Empty") {
    gameHistoryPreview(
        result: .success(games: [], hasNextPage: false)
    )
}

#Preview("Game history — Load error") {
    gameHistoryPreview(result: .failure)
}
#endif
