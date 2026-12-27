//
//  PublicGamesList.swift
//  Surround
//
//  Created by Anh Khoa Hong on 5/1/20.
//

import SwiftUI

/// A tab's appearance and its final teardown can both release the same
/// claim. A second scene (or a new host for this tab) has a separate ID.
struct PublicGameFeedHost: ViewModifier {
    let feed: OGSService.PublicGameFeed
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    @State private var owner = UUID()
    @StateObject private var lifetime = ViewLifetime()

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard allowsRemoteActivity else { return }
                let owner = owner, service = ogs
                lifetime.release = { [weak service] in service?.showPublicGames(nil, for: owner) }
                service.showPublicGames(feed, for: owner)
            }
            .onDisappear {
                lifetime.release?()
                lifetime.release = nil
            }
    }
}

struct PublicGamesList: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var nav: NavigationService
    @EnvironmentObject private var stackRouter: StackRouter
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var gameThemeID = SurroundTheme.standard.rawValue
    @AppStorage(SettingKey<Bool>.themeAppliesToWholeApp.name, store: userDefaults)
    private var themeAppliesToWholeApp = true

    private var theme: SurroundTheme {
        SurroundTheme.current(storedID: gameThemeID, appliesToWholeApp: themeAppliesToWholeApp)
    }

    /// Resolves the window's pending game open while it is Public games',
    /// with the request it resolves.
    @State private var pendingGameOpenTask: (requestID: UUID, task: Task<Void, Never>)?

    @MainActor
    private func resolvePendingGameOpen(_ request: PendingGameOpen) async {
        guard request.rootView == .publicGames,
              nav.pendingGameOpen?.id == request.id else {
            return
        }

        do {
            let resolver = GameOpenResolver<Game>(
                activeGame: { gameID in
                    if let game = ogs.activeGames[gameID],
                       game.gameData != nil {
                        return game
                    }
                    if let game = ogs.sortedPublicGames.first(where: {
                        $0.ogsID == gameID
                    }), game.gameData != nil {
                        return game
                    }
                    return nil
                },
                sharedOverviewGame: { _ in nil },
                restGame: { gameID in
                    for try await game in ogs.getGameDetail(
                        gameID: gameID
                    ).values {
                        return game
                    }
                    throw OGSServiceError.invalidJSON
                }
            )
            let resolution = try await resolver.resolve(
                gameID: request.ogsGameID,
                onRESTRequired: { stackRouter.clearTab(for: request) }
            )
            guard !Task.isCancelled,
                  nav.pendingGameOpen?.id == request.id else {
                return
            }
            nav.finishGameOpen(request, with: resolution.game)
        } catch {
            guard !Task.isCancelled,
                  nav.pendingGameOpen?.id == request.id else {
                return
            }
            nav.clearPendingGameOpen(id: request.id)
        }
    }
    
    var body: some View {
        Group {
            ScrollView {
                #if targetEnvironment(macCatalyst)
                macGrid
                #else
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300))]) {
                    ForEach(ogs.sortedPublicGames) { game in
                        let open = { nav.showPublicGame(game, in: stackRouter) }
                        Button(action: open) {
                            GameCell(game: game)
                                .modifier(HomeCardOnScene(padding: 12))
                        }
                        .modifier(GameRowMenu(game: game, open: open))
                        .accessibilityIdentifier(
                            SurroundUITestContract.AccessibilityID.publicGame(game)
                        )
                        .buttonStyle(.plain)
                        .padding()
                    }
                }
                .background(theme.hasScene ? .clear : Color(colorScheme == .dark ? UIColor.systemGray5 : UIColor.white))
                #endif
            }
            // On the scroll view itself: on the group, the identifier would
            // also mark the backdrop's empty host, and a first match finds that.
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenPublicGames)
            #if targetEnvironment(macCatalyst)
            .overlay { if ogs.sortedPublicGames.isEmpty { macPlaceholder } }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // When display traits change at launch, Catalyst can
                    // replace the native button while its toolbar group is
                    // installing constraints. Keep the item mounted.
                    MacToolbarControls {
                        Button(action: ogs.refreshPublicGameList) {
                            Label("Refresh public games", systemImage: "arrow.clockwise")
                                .labelStyle(.iconOnly)
                                .font(.system(size: 15, weight: .medium))
                                .frame(width: 36, height: 36)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .modifier(FloatingControlSurface(shape: Circle(), theme: theme))
                        .help("Refresh public games")
                        .disabled(!canRefresh)
                        .accessibilityIdentifier("publicGames.refresh")
                    }
                    .frame(width: 36, height: 36)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            #endif
            // The scene stays put behind the scrolling games.
            .background { if theme.hasScene { ThemeSceneBackdrop() } }
            .surroundTheme(theme)
        }
        .modifier(PublicGameFeedHost(feed: .list))
        // A Task, not a task(id:): a task(id:) doesn't run while a public
        // game covers the list, so a game requested then, such as a link's,
        // would wait for Back. The list's reappearance runs this again, and
        // an open still under way carries on.
        .onChange(of: nav.gameOpenToFetch(in: .publicGames)?.id, initial: true) {
            let request = nav.gameOpenToFetch(in: .publicGames)
            if let request, request.id == pendingGameOpenTask?.requestID { return }
            pendingGameOpenTask?.task.cancel()
            pendingGameOpenTask = nil
            guard let request else { return }
            let task = Task {
                await resolvePendingGameOpen(request)
                if pendingGameOpenTask?.requestID == request.id { pendingGameOpenTask = nil }
            }
            pendingGameOpenTask = (request.id, task)
        }
        .modifier(ThemeSceneNavigationTitle(title: Text("Public live games"), theme: theme))
    }

    #if targetEnvironment(macCatalyst)
    private var canRefresh: Bool {
        allowsRemoteActivity && ogs.socketStatus == .connected && ogs.publicGameLoad != .loading
    }

    @ViewBuilder private var macPlaceholder: some View {
        Group {
            if ogs.publicGameLoad == .loading {
                ProgressView("Loading games…")
            } else if ogs.publicGameLoad == .failed {
                ContentUnavailableView {
                    Label("Couldn’t load games", systemImage: "exclamationmark.triangle")
                } actions: {
                    retry
                }
            } else if allowsRemoteActivity && ogs.socketStatus != .connected {
                ProgressView("Reconnecting…")
            } else {
                ContentUnavailableView {
                    Label("No public games", systemImage: "square.grid.2x2")
                } actions: {
                    if allowsRemoteActivity { retry }
                }
            }
        }
        .frame(maxWidth: 400, maxHeight: 220)
        .modifier(HomeCardOnScene(padding: 12))
        .accessibilityIdentifier("publicGames.placeholder")
    }

    private var retry: some View {
        Button("Try again", action: ogs.refreshPublicGameList)
            .disabled(!canRefresh)
            .accessibilityIdentifier("publicGames.retry")
    }

    private var macGrid: some View {
        let slot = GridItem(.adaptive(minimum: MacHomeLayout.minimumTileWidth),
                            spacing: MacHomeLayout.spacing, alignment: .top)
        return VStack(spacing: 12) {
            if !ogs.sortedPublicGames.isEmpty && ogs.publicGameLoad == .failed {
                HStack {
                    Label("Couldn’t refresh games", systemImage: "exclamationmark.triangle")
                    Spacer()
                    retry
                }
                .modifier(HomeCardOnScene(padding: 10))
            }
            LazyVGrid(columns: [slot], spacing: MacHomeLayout.spacing) {
                ForEach(ogs.sortedPublicGames) { game in
                    MacPublicBoard(game: game) { nav.showPublicGame(game, in: stackRouter) }
                        .modifier(HomeCardOnScene())
                }
            }
        }
        .padding(.horizontal, HomeLayout.bandMargin)
        .padding(.vertical, 12)
    }
    #endif
}

#if targetEnvironment(macCatalyst)
/// Home's board size and hover target, with both players and clocks in
/// view. A spectator needs both sides of the game.
private struct MacPublicBoard: View {
    @ObservedObject var game: Game
    let open: () -> Void

    private var title: String {
        let black = game.currentPlayer(with: .black)?.usernameAndRank ?? String(localized: "Black")
        let white = game.currentPlayer(with: .white)?.usernameAndRank ?? String(localized: "White")
        let size = ActivityRowContents.board(width: game.width, height: game.height)
        return String(localized: "\(black) vs. \(white), \(size)")
    }

    var body: some View {
        Button(action: open) {
            GameCell(game: game)
                .padding(MacHomeLayout.tilePadding)
                .modifier(MacHomeCellSurface(showsSeparator: false, cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .modifier(GameRowMenu(game: game, open: open))
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.publicGame(game))
        .help(Text(verbatim: title))
    }
}
#endif

#if DEBUG
private func publicGamesPreview(games: [Game]) -> some View {
    let nav = NavigationService()
    nav.select(.publicGames)
    return AppNavigationStack {
        PublicGamesList()
            .modifier(RootViewSwitchingMenu())
    }
    .environmentObject(OGSService.previewInstance(publicGames: games))
    .environmentObject(nav)
}

#Preview("Public games — Loaded") {
    publicGamesPreview(
        games: [
            TestData.Ongoing19x19HandicappedWithNoInitialState,
            TestData.Scored15x17,
            TestData.Resigned9x9Japanese,
            TestData.StoneRemoval9x9,
        ]
    )
    .preferredColorScheme(.dark)
}

#Preview("Public games — Empty") {
    publicGamesPreview(games: [])
}
#endif
