//
//  HomeView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 7/10/20.
//

import SwiftUI
import Combine
import UIKit

/// Gives the same OGS game a distinct identity in each home-screen section.
/// A game can briefly exist in both an active projection and finished history
/// while the server-side transition is settling; those rows must not share a
/// SwiftUI identity inside the same lazy grid.
private struct HomeGameEntry: Identifiable {
    enum Context: Hashable {
        case live
        case userTurn
        case opponentTurn
        case history
    }

    struct ID: Hashable {
        let context: Context
        let gameID: GameID
    }

    let game: Game
    let context: Context

    var id: ID {
        ID(context: context, gameID: game.ID)
    }
}

private enum RecentFinishedGamesLoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed
}

struct HomeView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.tabBarPlacement) private var tabBarPlacement
    @Environment(\.iPadTabContext) private var iPadTabContext
    #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0)
    @Environment(\.duoTabContext) private var duoTabContext
    #endif
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    @Environment(\.surroundAllowsLocalPersistence) private var allowsLocalPersistence
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var nav: NavigationService
    /// With Whole app, Home wears the theme Game Detail shows.
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var gameThemeID = SurroundTheme.standard.rawValue
    @AppStorage(SettingKey<Bool>.themeAppliesToWholeApp.name, store: userDefaults)
    private var themeAppliesToWholeApp = true
    @State private var showingAppearance = false

    @State var displayMode: GameCell.CellDisplayMode
    #if targetEnvironment(macCatalyst)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @State private var didActivateToolbar = false
    @State private var toolbarAttachment = MacToolbarAttachment()
    private var shouldAttachToolbar: Bool { scenePhase == .active && isVisible && ogs.isLoggedIn }
    @AppStorage(SettingKey<String>.seenThemes.name, store: userDefaults)
    private var seenThemes = ""
    // The Settings window can change Home's layout while this view stays mounted.
    @AppStorage(SettingKey<String>.homeViewDisplayMode.name, store: userDefaults)
    private var storedDisplayMode = GameCell.CellDisplayMode.full
    #endif

    @State private var openingGameRequestID: UUID?
    @State private var failedGameOpen: PendingGameOpen?
    /// Resolves the window's pending game open while it is Home's, with the
    /// request it resolves.
    @State private var pendingGameOpenTask: (requestID: UUID, task: Task<Void, Never>)?

    @State var recentFinishedGames: [Game] = []
    @State var recentFinishedCancellable: AnyCancellable?
    @State private var recentFinishedLoadState: RecentFinishedGamesLoadState
    @State private var recentFinishedRequestID: UUID?
    @State private var hasSimulatedRecentFinishedGamesFailure = false
    @StateObject private var historyPreviewLoader = FinishedGamePreviewLoader()
    @State private var isVisible = false
    /// Home's own width: beside the sidebar wherever one is shown.
    @State private var width: CGFloat = 0
    @EnvironmentObject private var stackRouter: StackRouter
    /// Saved setups being sent from the star menu, one request each.
    @State private var preferredSettingRequests: [OGSChallengeTemplate: AnyCancellable] = [:]
    @State private var preferredSettingProblem: GameSetupProblem?
    
    init(previewGames: [Game] = []) {
        _recentFinishedGames = State(initialValue: previewGames)
        _recentFinishedLoadState = State(
            initialValue: previewGames.isEmpty ? .idle : .loaded
        )
        #if os(iOS)
        if SurroundUITestContract.isCapturingAppStoreScreenshots {
            _displayMode = State(initialValue: .compact)
            return
        }
        if let savedDisplayMode = userDefaults[.homeViewDisplayMode] {
            _displayMode = State(initialValue: GameCell.CellDisplayMode(rawValue: savedDisplayMode) ?? .full)
        } else {
            if UIDevice.current.userInterfaceIdiom == .phone {
                _displayMode = State(initialValue: .compact)
            } else {
                _displayMode = State(initialValue: .full)
            }
        }
        #else
        _displayMode = State(initialValue: .full)
        #endif
    }

    func showGameDetail(game: Game, showsCarousel: Bool = true) {
        print("Opening game \(game)")
        nav.showHomeGame(game, showsCarousel: showsCarousel, in: stackRouter)
    }

    /// Reloads the most recent finished games.
    ///
    /// Called whenever the home screen appears and whenever a game leaves the
    /// active list (i.e. it just finished), so a game shows up here as soon as
    /// it ends rather than only after a relaunch. Only guards against
    /// overlapping requests, not against refetching.
    func loadRecentFinishedGames() {
        guard recentFinishedLoadState != .loading else {
            return
        }
        guard allowsRemoteActivity else {
            recentFinishedLoadState = .loading
            #if DEBUG && MAIN_APP
            if SurroundUITestContract.simulatesHomeHistoryFailureOnce
                && !hasSimulatedRecentFinishedGamesFailure {
                hasSimulatedRecentFinishedGamesFailure = true
                recentFinishedGames = []
                recentFinishedLoadState = .failed
                recentFinishedRequestID = nil
                return
            }
            // Offline UI tests can carry a complete, already-hydrated history
            // snapshot. Install it directly so this path remains deterministic
            // without losing the history section that the fixtures verify.
            if SurroundUITestContract.isEnabled {
                if SurroundUITestContract.simulatesHomeHistoryFailureOnce {
                    let retryFixture = TestData.Scored19x19Korean
                    precondition(
                        retryFixture.ogsID
                            == SurroundUITestContract
                                .homeHistoryRetryFixtureGameID
                    )
                    recentFinishedGames = [retryFixture]
                } else {
                    recentFinishedGames = Array(
                        ogs.offlineUITestFinishedGames.prefix(10)
                    )
                }
            }
            #endif
            recentFinishedLoadState = .loaded
            recentFinishedRequestID = nil
            return
        }
        guard ogs.isLoggedIn else {
            return
        }
        guard let playerId = ogs.user?.id else {
            recentFinishedLoadState = .failed
            return
        }
        let requestID = UUID()
        recentFinishedLoadState = .loading
        recentFinishedRequestID = requestID
        let reusableGames = Dictionary(
            recentFinishedGames.compactMap { game in game.ogsID.map { ($0, game) } },
            uniquingKeysWith: { first, _ in first }
        )
        recentFinishedCancellable = ogs.fetchFinishedGames(
            playerId: playerId,
            page: 1,
            pageSize: 10,
            reusing: reusableGames
        )
            .receive(on: RunLoop.main)
            .sink(
                receiveCompletion: { completion in
                    guard recentFinishedRequestID == requestID else {
                        return
                    }
                    recentFinishedRequestID = nil
                    recentFinishedCancellable = nil
                    guard ogs.user?.id == playerId else {
                        return
                    }
                    switch completion {
                    case .finished:
                        if recentFinishedLoadState == .loading {
                            recentFinishedLoadState = .loaded
                        }
                    case .failure:
                        recentFinishedLoadState = .failed
                    }
                },
                receiveValue: { result in
                    // Drop a response that belongs to whoever was signed in when
                    // the request went out — otherwise a user switch mid-flight
                    // installs the previous account's history.
                    guard recentFinishedRequestID == requestID,
                          ogs.user?.id == playerId else {
                        return
                    }
                    recentFinishedGames = result.games
                    recentFinishedLoadState = .loaded
                }
            )
    }

    /// Clears history state that belongs to the previous account and reloads.
    func resetRecentFinishedGames() {
        historyPreviewLoader.cancel()
        recentFinishedCancellable?.cancel()
        recentFinishedCancellable = nil
        recentFinishedRequestID = nil
        recentFinishedLoadState = .idle
        recentFinishedGames = []
        loadRecentFinishedGames()
    }

    // MARK: - Sections

    private var bandColumns: Int { HomeLayout.compactColumns(for: width) }
    private var theme: SurroundTheme {
        SurroundTheme.current(storedID: gameThemeID, appliesToWholeApp: themeAppliesToWholeApp)
    }
    /// Section bands: full-width headers with one card per game.
    private var usesBands: Bool { bandColumns > 1 }
    #if targetEnvironment(macCatalyst)
    private var margin: CGFloat { HomeLayout.bandMargin }
    private var gamesOnMyMove: Int {
        ogs.gamesNeedingAction.count
    }
    #else
    private var margin: CGFloat { usesBands ? HomeLayout.bandMargin : HomeLayout.listMargin }
    #endif

    /// Games whose clock gives no speed are listed by turn, after the timed
    /// ones, so no game ever drops out of Home. A turn includes accepting
    /// stone removal, as in the correspondence sections.
    private var userTurnGames: [Game] {
        ogs.sortedActiveCorrespondenceGamesOnUserTurn + ogs.unclassifiedActiveGames.filter { ogs.isOnUserTurn(game: $0) }
    }

    private var opponentTurnGames: [Game] {
        ogs.sortedActiveCorrespondenceGamesNotOnUserTurn + ogs.unclassifiedActiveGames.filter { !ogs.isOnUserTurn(game: $0) }
    }

    private var hasActiveItems: Bool {
        !ogs.challengesReceived.isEmpty || !ogs.liveGames.isEmpty
            || !userTurnGames.isEmpty || !opponentTurnGames.isEmpty
    }

    private func sectionHeader<Trailing: View>(
        _ title: String, count: Int? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        #if targetEnvironment(macCatalyst)
        let heading = Font.system(size: 14, weight: .semibold)
        let gap: CGFloat = 6
        #else
        let heading = Font.title3.bold()
        let gap: CGFloat = 8
        #endif
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            HStack(alignment: .firstTextBaseline, spacing: gap) {
                Text(verbatim: title)
                    .font(heading)
                if let count {
                    Text(verbatim: count.formatted())
                        .modifier(HomeSecondaryText())
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            // Headings scroll across the scene's brightest and darkest details.
            .modifier(HomeSceneLegibility())
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }
            trailing()
                .modifier(HomeSceneLegibility())
        }
        #if targetEnvironment(macCatalyst)
        .font(.system(size: 13))
        .padding(.top, 16)
        #else
        .padding(.horizontal, 4)
        .padding(.top, 18)
        #endif
        .padding(.bottom, 8)
    }

    /// One section's games: a grouped panel in one column, or a card per
    /// game in bands. Large mode always gives each tile its own card.
    @ViewBuilder
    private func gameGrid<Item: Identifiable, Cell: View>(
        _ items: [Item], large: Bool = false, @ViewBuilder cell: @escaping (Item, Bool) -> Cell
    ) -> some View {
        #if targetEnvironment(macCatalyst)
        if large {
            let item = GridItem(.flexible(), spacing: MacHomeLayout.spacing, alignment: .top)
            LazyVGrid(columns: Array(repeating: item, count: MacHomeLayout.columns(for: width)),
                      spacing: MacHomeLayout.spacing) {
                ForEach(items) { item in
                    cell(item, false)
                        .modifier(HomeCardOnScene())
                }
            }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    cell(item, index > 0)
                }
            }
            .modifier(HomeCardOnScene())
        }
        #else
        let columns = large ? HomeLayout.largeColumns(for: width, margin: margin) : bandColumns
        let gridItems = Array(repeating: GridItem(.flexible(), spacing: HomeLayout.columnSpacing, alignment: .top),
                              count: columns)
        if columns == 1 && !large {
            LazyVStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    cell(item, index > 0)
                }
            }
            .modifier(HomeCard())
        } else {
            LazyVGrid(columns: gridItems, spacing: HomeLayout.rowSpacing) {
                ForEach(items) { item in
                    cell(item, false)
                        .modifier(HomeCard())
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private func gameCell(_ entry: HomeGameEntry, showsSeparator: Bool) -> some View {
        #if targetEnvironment(macCatalyst)
        MacHomeGameCard(game: entry.game, style: displayMode == .full ? .tile : .row,
                        showsSeparator: showsSeparator) {
            showGameDetail(game: entry.game)
        }
        #else
        let identifier = SurroundUITestContract.AccessibilityID.homeGame(entry.game)
        if displayMode == .full {
            HomeGameTile(game: entry.game, opensGame: { showGameDetail(game: entry.game) },
                         navigationAccessibilityIdentifier: identifier)
        } else {
            HomeGameRow(game: entry.game, opensGame: { showGameDetail(game: entry.game) },
                        navigationAccessibilityIdentifier: identifier, showsSeparator: showsSeparator)
        }
        #endif
    }

    /// A section of active games; Your move and Their move keep their
    /// heading with a note when they are empty, so the two read as a pair.
    @ViewBuilder
    private func gameSection(
        _ title: String, games: [Game], context: HomeGameEntry.Context, emptyText: String? = nil
    ) -> some View {
        if !games.isEmpty || emptyText != nil {
            VStack(alignment: .leading, spacing: 0) {
                #if targetEnvironment(macCatalyst)
                sectionHeader(title, count: games.isEmpty ? nil : games.count) {
                    if games.isEmpty, let emptyText {
                        Text(verbatim: emptyText).modifier(HomeSecondaryText())
                    }
                }
                if context == .live {
                    LazyVStack(spacing: MacHomeLayout.spacing) {
                        ForEach(games.map { HomeGameEntry(game: $0, context: context) }) { entry in
                            MacHomeGameCard(game: entry.game, style: .live, showsSeparator: false) {
                                showGameDetail(game: entry.game)
                            }
                            .modifier(HomeCard(cornerRadius: 12))
                        }
                    }
                } else if !games.isEmpty {
                    activeGameGrid(games, context: context)
                }
                #else
                sectionHeader(title, count: games.isEmpty ? nil : games.count)
                if games.isEmpty, let emptyText {
                    Text(verbatim: emptyText)
                        .font(.subheadline)
                        .modifier(HomeSecondaryText())
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal)
                        .padding(.vertical, 28)
                        .modifier(HomeCard())
                } else {
                    activeGameGrid(games, context: context)
                }
                #endif
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homeSection(context.sectionID))
        }
    }

    private func activeGameGrid(_ games: [Game], context: HomeGameEntry.Context) -> some View {
        gameGrid(games.map { HomeGameEntry(game: $0, context: context) },
                 large: displayMode == .full) { entry, separated in
            gameCell(entry, showsSeparator: separated)
        }
    }

    /// Quick Match searches and pending Rengo games share one card, which
    /// opens Activity.
    @ViewBuilder
    private var searchingCard: some View {
        if ogs.waitingGames > 0 || ogs.pendingRengoGames > 0 {
            ActivityOpenerButton(source: .homeSearching) {
                HStack(spacing: 12) {
                    Group {
                        if reduceMotion {
                            Image(systemName: "hourglass")
                        } else {
                            SearchSpinner()
                        }
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        if ogs.waitingGames > 0 {
                            Text(
                                ogs.waitingGames == 1
                                    ? String(localized: "Searching for a game")
                                    : String(localized: "Searching for \(ogs.waitingGames) games")
                            )
                            .font(.subheadline.bold())
                        }
                        if ogs.pendingRengoGames > 0 {
                            Text("\(ogs.pendingRengoGames) pending Rengo games ", comment: "HomeView - vary for plural")
                                .font(.subheadline)
                                .modifier(HomeSecondaryText())
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.bold())
                        .modifier(HomeSecondaryText())
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
                .modifier(HomeCard())
            }
            .buttonStyle(.plain)
            .help("Opens Activity.")
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homeSearching)
            .padding(.top, 12)
        }
    }

    /// The first load: placeholder rows where the games will be.
    private var firstLoadView: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(String(localized: "Your move", comment: "Status indicating that it is the player's turn to move."))
                .redacted(reason: .placeholder)
            gameGrid((0..<3).map { HomeSkeletonEntry(id: $0) }) { _, separated in
                HomeSkeletonRow(showsSeparator: separated)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading your games", comment: "Homeview - VoiceOver: Home is loading for the first time"))
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homeSkeleton)
    }

    /// No active games: one message. New game, first in the list, sits
    /// just above it.
    private var firstRunView: some View {
        VStack(spacing: 10) {
            Text("No active games")
                .font(.title2.bold())
            Text("Start a game, and it will show up here.", comment: "Homeview - first run, when the user has no active games")
                .modifier(HomeSecondaryText())
                .multilineTextAlignment(.center)
        }
        .modifier(HomeSceneLegibility())
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .padding(.top, 72)
        .padding(.bottom, 24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homeFirstRun)
    }

    private var challengesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(String(localized: "Challenges received", comment: "Homeview"),
                          count: ogs.challengesReceived.count)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: HomeLayout.columnSpacing, alignment: .top),
                                     count: bandColumns),
                      spacing: HomeLayout.rowSpacing) {
                ForEach(ogs.challengesReceived) { challenge in
                    ChallengeCell(challenge: challenge)
                        .padding()
                        .modifier(HomeCard())
                }
            }
        }
    }

    @ViewBuilder
    private var historySection: some View {
        #if targetEnvironment(macCatalyst)
        let title = String(localized: "Recently finished")
        let status = recentFinishedGamesStatus == .empty ? nil : recentFinishedGamesStatus
        #else
        let title = String(localized: "Game history", comment: "Homeview")
        let status = recentFinishedGamesStatus
        #endif
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(title) {
                #if targetEnvironment(macCatalyst)
                if recentFinishedGamesStatus == .empty {
                    Text("No finished games yet")
                        .modifier(HomeSecondaryText())
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homeHistoryEmpty)
                }
                #endif
                Button(action: { stackRouter.present(.gameHistory) }) {
                    #if targetEnvironment(macCatalyst)
                    Text("Show All")
                    #else
                    HStack(spacing: 4) {
                        Text("View full history", comment: "Homeview")
                        Image(systemName: "chevron.forward")
                            .font(.footnote.bold())
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    #endif
                }
                .buttonStyle(.plain)
                #if targetEnvironment(macCatalyst)
                .modifier(MacHomeActionText())
                #else
                .modifier(HomeActionText())
                #endif
                .accessibilityIdentifier(
                    SurroundUITestContract.AccessibilityID.homeHistoryViewAll
                )
            }
            if !recentFinishedGames.isEmpty {
                gameGrid(recentFinishedGames.map { HomeGameEntry(game: $0, context: .history) }) { entry, separated in
                    #if targetEnvironment(macCatalyst)
                    // This row shows the result without fetching a board replay.
                    HistoryGameCell(game: entry.game, inCard: true, showsSeparator: separated, macHome: true) {
                        showGameDetail(game: entry.game, showsCarousel: false)
                    }
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homeHistoryGame(entry.game))
                    #else
                    HistoryGameCell(game: entry.game, inCard: true, showsSeparator: separated, retryPreview: {
                        historyPreviewLoader.retry(game: entry.game, using: ogs)
                    }) {
                        showGameDetail(game: entry.game, showsCarousel: false)
                    }
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID.homeHistoryGame(entry.game)
                    )
                    .historyPreviewDemand(for: entry.game, loader: historyPreviewLoader, using: ogs,
                                          query: ogs.user?.id, screenIsVisible: isVisible)
                    #endif
                }
            }
            if let status {
                GameHistoryLoadStatusView(
                    status: status,
                    accessibilityIdentifiers: .init(
                        loading: SurroundUITestContract
                            .AccessibilityID.homeHistoryLoading,
                        error: SurroundUITestContract
                            .AccessibilityID.homeHistoryError,
                        retry: SurroundUITestContract
                            .AccessibilityID.homeHistoryRetry,
                        empty: SurroundUITestContract
                            .AccessibilityID.homeHistoryEmpty
                    ),
                    emptyVerticalPadding: 30,
                    retry: loadRecentFinishedGames
                )
                .frame(maxWidth: .infinity)
                #if targetEnvironment(macCatalyst)
                .modifier(HomeCardOnScene())
                #else
                .padding(.vertical, 8)
                .modifier(HomeCard())
                #endif
                .padding(.top, recentFinishedGames.isEmpty ? 0 : HomeLayout.rowSpacing)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homeSection("history"))
    }

    #if targetEnvironment(macCatalyst)
    private var liveTitle: String { String(localized: "Live") }
    #else
    private var liveTitle: String { String(localized: "Live games", comment: "Homeview") }
    #endif

    private var themeLapseNotice: some View {
        ThemeLapseCard {
            #if targetEnvironment(macCatalyst)
            nav.showMacStore(.support)
            #else
            nav.home.showingSupporterTiers = true
            #endif
        }
        .frame(maxWidth: usesBands ? HomeLayout.newGameMaximumWidth : .infinity, alignment: .leading)
    }

    var activeGamesView: some View {
        let isFirstLoad = !hasActiveItems && ogs.isLoadingOverview
        let isFirstRun = !hasActiveItems && !ogs.isLoadingOverview
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if targetEnvironment(macCatalyst)
                // Keep the live clocks above the notice when time matters.
                if ogs.liveGames.isEmpty { themeLapseNotice }
                #else
                themeLapseNotice
                newGameCapsule
                    .frame(maxWidth: usesBands ? HomeLayout.newGameMaximumWidth : .infinity, alignment: .leading)
                    .padding(.top, 8)
                #endif
                searchingCard
                if isFirstLoad {
                    firstLoadView
                } else if isFirstRun {
                    firstRunView
                    // A new account has no history, so it sees only the
                    // message. One whose last game just ended keeps its
                    // recent results and the way to its full history.
                    if !recentFinishedGames.isEmpty || recentFinishedLoadState == .failed {
                        historySection
                    }
                } else {
                    if !ogs.challengesReceived.isEmpty {
                        challengesSection
                    }
                    gameSection(liveTitle,
                                games: ogs.liveGames, context: .live)
                    #if targetEnvironment(macCatalyst)
                    if !ogs.liveGames.isEmpty { themeLapseNotice }
                    #endif
                    gameSection(String(localized: "Your move", comment: "Status indicating that it is the player's turn to move."),
                                games: userTurnGames, context: .userTurn,
                                emptyText: String(localized: "No correspondence games on your turn"))
                    gameSection(String(localized: "Their move"),
                                games: opponentTurnGames, context: .opponentTurn,
                                emptyText: String(localized: "No correspondence games on your opponents' turn"))
                    historySection
                }
            }
            .padding(.horizontal, margin)
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            width = newWidth
        }
        .refreshable { await refresh() }
        // The scene stays put behind the scrolling games.
        .background { ThemeSceneBackdrop() }
    }

    /// Pull to refresh: the overview, then the history preview.
    private func refresh() async {
        loadRecentFinishedGames()
        guard allowsRemoteActivity, ogs.isLoggedIn else { return }
        ogs.loadOverview()
        for await loading in ogs.$isLoadingOverview.values where !loading {
            break
        }
    }

    private var recentFinishedGamesStatus: GameHistoryLoadStatus? {
        switch recentFinishedLoadState {
        case .idle, .loading:
            return recentFinishedGames.isEmpty ? .loading : nil
        case .failed:
            return .failed
        case .loaded where recentFinishedGames.isEmpty:
            return .empty
        default:
            return nil
        }
    }

    @MainActor
    private func resolvePendingGameOpen(_ request: PendingGameOpen) async {
        guard request.rootView == .home,
              nav.pendingGameOpen?.id == request.id else {
            return
        }

        // A newer token owns all transient routing UI immediately, even when
        // the cancelled request's publisher takes a moment to unwind.
        openingGameRequestID = nil
        failedGameOpen = nil

        do {
            let resolver = GameOpenResolver<Game>(
                activeGame: { gameID in
                    guard let game = ogs.activeGames[gameID],
                          game.gameData != nil else {
                        return nil
                    }
                    return game
                },
                sharedOverviewGame: { gameID in
                    ogs.cachedOverviewGame(gameID: gameID)
                },
                restGame: { gameID in
                    #if DEBUG && MAIN_APP
                    if SurroundUITestContract.simulatesWidgetDeepLinkRouting,
                       gameID == SurroundUITestContract.widgetRoutingMissingGameID {
                        try await Task.sleep(
                            nanoseconds: SurroundUITestContract
                                .widgetRoutingRESTDelayNanoseconds
                        )
                    }
                    // A link's finished game comes half a second after
                    // another tab was chosen, while UIKit still takes Home
                    // away. A test can't time that: its tap returns only once
                    // the app rests.
                    if SurroundUITestContract.simulatesWidgetDeepLinkRouting,
                       let game = ogs.offlineUITestFinishedGames.first(where: { $0.ogsID == gameID }) {
                        while nav.rootView == .home { try await Task.sleep(nanoseconds: 10_000_000) }
                        try await Task.sleep(nanoseconds: 500_000_000)
                        return game
                    }
                    #endif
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
                onRESTRequired: {
                    stackRouter.clearTab(for: request)
                    openingGameRequestID = request.id
                }
            )
            if openingGameRequestID == request.id {
                openingGameRequestID = nil
            }
            guard !Task.isCancelled,
                  nav.pendingGameOpen?.id == request.id else {
                return
            }
            finishPendingGameOpen(request, game: resolution.game)
        } catch {
            if openingGameRequestID == request.id {
                openingGameRequestID = nil
            }
            guard !Task.isCancelled,
                  nav.gameOpenToFetch(in: .home)?.id == request.id else {
                return
            }
            failedGameOpen = request
        }
    }

    @MainActor
    private func finishPendingGameOpen(
        _ request: PendingGameOpen,
        game: Game
    ) {
        guard nav.pendingGameOpen?.id == request.id else { return }
        failedGameOpen = nil
        nav.finishGameOpen(request, with: game)
    }

    private func retryFailedGameOpen() {
        guard let failedGameOpen,
              let route = AppRoute(
                rootView: failedGameOpen.rootView,
                ogsGameID: failedGameOpen.ogsGameID
              ) else {
            return
        }
        self.failedGameOpen = nil
        nav.handle(route: route)
    }

    private func cancelFailedGameOpen() {
        if let request = failedGameOpen {
            nav.clearPendingGameOpen(id: request.id)
        }
        failedGameOpen = nil
    }

    var shouldShowSettingsButton: Bool {
        #if os(iOS)
        if let iPadTabContext {
            return !iPadTabContext.sidebarVisible
        }
        #if !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0)
        if #available(iOS 27.0, *), let duoTabContext {
            return !duoTabContext.sidebarAvailable
        }
        #endif
        if let tabBarPlacement {
            return tabBarPlacement != .sidebar
        }
        return horizontalSizeClass == .compact
        #else
        return true
        #endif
    }

    // MARK: - Header

    /// Appearance: Compact or Large games, and the theme. Its popover hangs
    /// from the button, and stays one on iPhone, so Home restyles in view
    /// behind it. That needs the button to stay in the bar: a bar that folds
    /// it into its More menu would open the popover at the top left. Home's
    /// bar holds only the account menu and Appearance, so it never does
    /// (`ThemePickerUITests.testHomeBarNeverFoldsAppearance`); keep other
    /// actions in Home's content.
    private var appearanceButton: some View {
        Button {
            showingAppearance = true
        } label: {
            Label {
                Text("Appearance", comment: "The app's look: a Settings group with the theme, and a Home button with the game layout and theme")
            } icon: {
                Image(systemName: "paintpalette")
            }
            .labelStyle(.iconOnly)
        }
        .accessibilityValue(displayMode == .compact ? Text("Compact") : Text("Large"))
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homeAppearance)
        .windowPopover(isPresented: $showingAppearance) {
            HomeAppearanceOptions(displayMode: $displayMode)
                .surroundTheme(theme, setsAppearance: false)
                .presentationCompactAdaptation(.popover)
        }
    }

    private var appearanceToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            appearanceButton
        }
    }

    /// New game with your preferred settings beside it, in the action color,
    /// first in Home's list.
    private var newGameCapsule: some View {
        HomeNewGameCapsule(newGame: { nav.beginNewGame() }) {
            preferredSettingsMenu
        }
    }

    /// The star's menu (canvas "New game and Preferred settings"): each saved
    /// setup offers the same two actions as its card in Preferred Settings,
    /// and the last item opens the editor. With none saved, it says what they
    /// are and offers to add one.
    @ViewBuilder
    private var preferredSettingsMenu: some View {
        let settings = ogs.remoteSettings[.preferredGameSettings] ?? []
        if settings.isEmpty {
            Section {
                Button(action: { openPreferredSettings(creatingNewSetting: true) }) {
                    Label {
                        Text("Add a preferred setting…", comment: "Homeview - star menu item that opens the new preferred setting form")
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homePreferredSettingsAdd)
            } header: {
                // The sentence Preferred Settings shows when it is empty. Menu
                // items stop at three lines; the header keeps all of it.
                let title = Text("No preferred settings yet", comment: "Homeview - star menu header when no preferred settings are saved")
                let explanation = Text("\(Text(verbatim: "\n"))\(Text("Add your preferred game settings to create a game with the exact settings you want faster."))")
                Text("\(title)\(explanation)")
            }
        } else {
            Section {
                ForEach(Array(settings.enumerated()), id: \.offset) { index, setting in
                    Menu {
                        Button("Create open challenge", systemImage: "person.2") {
                            sendPreferredSetting(setting, to: nil)
                        }
                        .disabled(preferredSettingRequests[setting] != nil)
                        if !setting.rengo {
                            Button {
                                let submit = preferredSettingSubmission(for: setting)
                                stackRouter.openSavedSettingsOpponentPicker { submit($0) }
                            } label: {
                                Label {
                                    Text("Select your opponent…", comment: "Homeview - star menu: challenge a chosen player with this preferred setting")
                                } icon: {
                                    Image(systemName: "person.crop.circle.badge.plus")
                                }
                            }
                            .disabled(preferredSettingRequests[setting] != nil)
                        }
                    } label: {
                        Text(verbatim: preferredSettingTitle(setting))
                        Text(verbatim: preferredSettingDetail(setting))
                    }
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homePreferredSetting(index))
                }
            } header: {
                Text("Start from a preferred setting", comment: "Homeview - star menu header above the saved preferred settings")
            }
            Section {
                Button(action: { openPreferredSettings(creatingNewSetting: false) }) {
                    Label {
                        Text("Edit Preferred Settings…", comment: "Homeview - star menu item that opens the preferred settings editor")
                    } icon: {
                        Image(systemName: "slider.horizontal.3")
                    }
                }
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homePreferredSettingsEdit)
            }
        }
    }

    private func openPreferredSettings(creatingNewSetting: Bool) {
        nav.home.preferredSettingsStartsWithNewSetting = creatingNewSetting
        nav.home.showingPreferredSettings = true
    }

    private func preferredSettingSubmission(for setting: OGSChallengeTemplate) -> (OGSUser?) -> Void {
        // A sent challenge shows up in Home's searching card; nothing to close.
        preferredSettingChallengeSubmission(
            for: setting, using: ogs, requests: $preferredSettingRequests, problem: $preferredSettingProblem
        ) {}
    }

    private func sendPreferredSetting(_ setting: OGSChallengeTemplate, to opponent: OGSUser?) {
        preferredSettingSubmission(for: setting)(opponent)
    }

    /// "19×19 · Correspondence", as the canvas names a saved setup.
    private func preferredSettingTitle(_ setting: OGSChallengeTemplate) -> String {
        let size = "\(setting.game.width)×\(setting.game.height)"
        let speed: String? = switch setting.game.resolvedSpeed {
        case .correspondence?: String(localized: "Correspondence")
        case .live?: String(localized: "Live")
        case .rapid?: String(localized: "Rapid", comment: "Name of the OGS Rapid game-speed category, between Blitz and Live.")
        case .blitz?: String(localized: "Blitz")
        case nil: nil
        }
        return [size, speed].compactMap { $0 }.joined(separator: " · ")
    }

    /// "Ranked · 3d + 1d up to 7d": what Preferred Settings' cards show.
    private func preferredSettingDetail(_ setting: OGSChallengeTemplate) -> String {
        let ranked = setting.game.ranked
            ? String(localized: "Ranked", comment: "ChallengeCell rank status")
            : String(localized: "Unranked", comment: "ChallengeCell rank status")
        let time = setting.game.timeControl.system.shortDescription
        return time.isEmpty ? ranked : "\(ranked) · \(time)"
    }

    private var accountMenu: some View {
        Menu {
            if let user = ogs.user {
                Text(verbatim: user.usernameAndRank)
            }
            Divider()
            Button("Profile", systemImage: "person.crop.circle") {
                if NavigationService.usesIPadAccountSheets {
                    nav.main.accountSheet = .profile
                } else if let user = ogs.user {
                    stackRouter.openProfile(user)
                }
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.accountMenuProfile)
            Button("Settings", systemImage: "gearshape") {
                #if targetEnvironment(macCatalyst)
                MacSettingsWindow.shared.show(using: openWindow)
                #else
                if NavigationService.usesIPadAccountSheets {
                    nav.main.accountSheet = .settings
                } else {
                    nav.home.showingSettings = true
                }
                #endif
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.accountMenuSettings)
            Divider()
            Button("Log out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                ogs.logout()
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.accountMenuLogout)
        } label: {
            AsyncImage(url: allowsRemoteActivity ? ogs.user?.iconURL(ofSize: 128) : nil) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
            }
            .appStoreScreenshotAvatar(player: ogs.user, size: 40)
            .frame(width: 40, height: 40)
            .clipShape(Circle())
            .accessibilityHidden(true)
        }
        .accessibilityLabel("Account")
        .accessibilityValue(Text(verbatim: ogs.user?.usernameAndRank ?? ""))
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.accountMenu)
    }

    private var accountMenuToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            accountMenu
        }
    }

    var body: some View {
        return VStack {
            if ogs.isLoggedIn {
                activeGamesView
            } else {
                WelcomeView()
            }
        }
        .toolbar {
            if (ogs.isLoggedIn) {
                #if targetEnvironment(macCatalyst)
                // Catalyst detaches custom toolbar views during a push.
                // Install them again when the Home root becomes visible.
                if isVisible && didActivateToolbar {
                    MacHomeToolbar(attachment: toolbarAttachment,
                                   moveCount: gamesOnMyMove, theme: theme, displayMode: $displayMode,
                                   newsCount: ThemeNews.unseen(seenThemes).count,
                                   showThemes: { nav.showMacStore(.themes) },
                                   newGame: { nav.beginNewGame() }) {
                        preferredSettingsMenu
                    }
                }
                #else
                if shouldShowSettingsButton {
                    if #available(iOS 26.0, *) {
                        accountMenuToolbarItem.sharedBackgroundVisibility(.hidden)
                    } else {
                        accountMenuToolbarItem
                    }
                }
                appearanceToolbarItem
                #endif
            }
        }
        .overlay {
            if openingGameRequestID != nil {
                ProgressView("Opening game…")
                    .padding()
                    .modifier(GameNoticeSurface(cornerRadius: 12))
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID.openingGame
                    )
            }
        }
        .gameSetupProblem($preferredSettingProblem)
        .alert(
            "Unable to open game",
            isPresented: Binding(
                get: { failedGameOpen != nil },
                set: { isPresented in
                    if !isPresented {
                        cancelFailedGameOpen()
                    }
                }
            )
        ) {
            Button("Retry", action: retryFailedGameOpen)
                .accessibilityIdentifier(
                    SurroundUITestContract.AccessibilityID.openGameRetry
                )
            Button("Cancel", role: .cancel, action: cancelFailedGameOpen)
        } message: {
            Text("The game may have ended or could not be loaded. Please try again.")
        }
        .onAppear {
            isVisible = true
            loadRecentFinishedGames()
            #if DEBUG && MAIN_APP
            if !allowsRemoteActivity && (OGSService.previewIntroEnabled || OGSService.previewOpeningEnabled) {
                OGSService.previewHome { [nav, ogs, stackRouter] in
                    if OGSService.previewIntroEnabled {
                        OGSService.previewMark("Open")
                        nav.beginNewGame()
                    } else if let game = ogs.activeGames[SurroundUITestContract.fixtureGameID] {
                        nav.showHomeGame(game, showsCarousel: true, in: stackRouter)
                    } else {
                        OGSService.previewMark("MissingGame")
                    }
                }
            }
            #endif
        }
        .onDisappear {
            isVisible = false
            // A route can push a game (a match found, a notification) while
            // Appearance is open; it should not reappear on Back.
            showingAppearance = false
            historyPreviewLoader.cancel()
        }
        .onChange(of: ogs.isLoggedIn) { _, _ in
            // An automatic logout must not leave Appearance to reopen later.
            showingAppearance = false
        }
        .onChange(of: ogs.user?.id) { _, _ in
            resetRecentFinishedGames()
        }
        .onChange(of: ogs.activeGames.count) { _, _ in
            // A game leaving (or joining) the active list usually means one
            // just finished — refresh so it appears here immediately.
            loadRecentFinishedGames()
        }
        .onReceive(ogs.automatchLifecycleEvents) { event in
            guard case .started(
                _,
                let gameID?,
                requestedLocally: true
            ) = event.kind,
                  let route = AppRoute(
                    rootView: .home,
                    ogsGameID: gameID
                  ) else {
                return
            }
            nav.announce(.init(
                .gameStarted(gameID),
                audience: .anyWindow,
                speech: String(localized: "Game found")
            ))
            nav.handle(route: route)
        }
        #if targetEnvironment(macCatalyst)
        .navigationTitle(ogs.isLoggedIn ? Text("Home") : Text("Welcome"))
        .toolbar(removing: ogs.isLoggedIn ? .title : nil)
        // Keep Home's items installed across focus changes. On a restored
        // window Catalyst can leave all three on a detached navigation bar.
        .task(id: shouldAttachToolbar) {
            guard shouldAttachToolbar else { return }
            if !didActivateToolbar {
                await Task.yield()
                guard !Task.isCancelled else { return }
                didActivateToolbar = true
            }
            // Detached controls have their final size and a parent but no
            // window. Allow the initial layout to finish before checking once.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, toolbarAttachment.isDetached else { return }
            // Finish removing the old items before supplying their replacements.
            withAnimation(nil, completionCriteria: .removed) {
                didActivateToolbar = false
            } completion: {
                didActivateToolbar = true
            }
        }
        #else
        .modifier(ThemeSceneNavigationTitle(
            title: Text(ogs.isLoggedIn ? String(localized: "Active games") : String(localized: "Welcome")),
            theme: theme
        ))
        #endif
        .surroundTheme(theme)
        .focusedSceneValue(\.homeLayout,
                           WindowCommandHost.isSupported && isVisible && ogs.isLoggedIn ? $displayMode : nil)
        // A Task, not a task(id:). A task(id:) doesn't run while Home's own
        // game covers Home, so an open from that game, such as Activity's,
        // would wait for Back. And as Home appears in a tab switch, its body
        // runs within the switch, where a push can leave a blank page on
        // iOS 27.2 while a popover is still closing; a Task starts after it.
        // Home's reappearance runs this again: an open still under way
        // carries on, and one that failed starts over, so its alert shows.
        .onChange(of: nav.gameOpenToFetch(in: .home)?.id, initial: true) {
            let request = nav.gameOpenToFetch(in: .home)
            if let request, request.id == pendingGameOpenTask?.requestID { return }
            pendingGameOpenTask?.task.cancel()
            pendingGameOpenTask = nil
            guard let request else {
                // A later open took its place, or its game has come after
                // all, so the alert of a failure goes. One that has not come
                // up, as under Home's own game, never shows.
                failedGameOpen = nil
                return
            }
            let task = Task {
                await resolvePendingGameOpen(request)
                if pendingGameOpenTask?.requestID == request.id { pendingGameOpenTask = nil }
            }
            pendingGameOpenTask = (request.id, task)
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: storedDisplayMode) { _, newMode in
            if allowsLocalPersistence { displayMode = newMode }
        }
        .onChange(of: displayMode) { _, newMode in
            if allowsLocalPersistence { storedDisplayMode = newMode }
        }
        #else
        .onChange(of: displayMode, initial: true) { _, newDisplayMode in
            guard allowsLocalPersistence else { return }
            userDefaults[.homeViewDisplayMode] = newDisplayMode.rawValue
        }
        #endif
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenHome)
        .modifier(AppReviewHomePresentation(
            isBlocked: openingGameRequestID != nil || failedGameOpen != nil
                || recentFinishedLoadState == .loading
                || recentFinishedLoadState == .failed
        ))
    }
}

/// Home's own sheets, which the window shows (`MainView`) and not Home's list:
/// there they lost what they held (`TabStack`).
struct HomeSheets: ViewModifier {
    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var sgs: SurroundService
    @EnvironmentObject private var nav: NavigationService
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var gameThemeID = SurroundTheme.standard.rawValue
    @AppStorage(SettingKey<Bool>.themeAppliesToWholeApp.name, store: userDefaults)
    private var themeAppliesToWholeApp = true

    private var initialNewGameOption: NewGameView.NewGameOption {
        switch SurroundUITestContract.compatibilityScene {
        case .quickMatch?:
            .quickMatch
        case .openChallenges?, .rengoOpenChallenges?:
            .openChallenges
        case .customGame?:
            .custom
        default:
            SurroundUITestContract.isCapturingAppStoreScreenshots
                ? .openChallenges
                : .quickMatch
        }
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $nav.home.showingSupporterTiers) {
                // It wears Home's theme, as the card that opens it.
                SupporterSheet(isPresented: $nav.home.showingSupporterTiers, store: .active)
                    .surroundTheme(
                        SurroundTheme.current(storedID: gameThemeID, appliesToWholeApp: themeAppliesToWholeApp),
                        setsAppearance: false
                    )
                    .takesNavigation(of: nav)
            }
            .sheet(isPresented: $nav.home.showingNewGameView) {
                AppNavigationStack {
                    NewGameView(newGameOption: initialNewGameOption)
                        .navigationTitle("New game")
                        .navigationBarTitleDisplayMode(.inline)
                        #if DEBUG && MAIN_APP
                        .modifier(CompatibilityScreenshotReadinessModifier(
                            scene: SurroundUITestContract.compatibilityScene
                                .flatMap { $0.isNewGame ? $0 : nil }
                        ))
                        #endif
                        #if targetEnvironment(macCatalyst)
                        .toolbar(.hidden, for: .navigationBar)
                        #else
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(action: { nav.home.showingNewGameView = false }) {
                                    Label("Close", systemImage: "xmark")
                                }
                                .labelStyle(.iconOnly)
                                .accessibilityIdentifier(
                                    SurroundUITestContract.AccessibilityID.newGameClose
                                )
                            }
                        }
                        #endif
                        .environmentObject(ogs)
                        .environmentObject(nav)
                }
                .takesNavigation(of: nav)
                #if targetEnvironment(macCatalyst)
                // Reserve room for three translated clock columns
                // and the activity legend at the minimum window size.
                .macSheetSize(width: 704, height: 576)
                #else
                .presentationSizing(.page)
                #endif
            }
            .sheet(isPresented: $nav.home.showingPreferredSettings) {
                AppNavigationStack {
                    PreferredSettingsView(startsCreatingNewSetting: nav.home.preferredSettingsStartsWithNewSetting)
                        .navigationTitle("Preferred Settings")
                        #if targetEnvironment(macCatalyst)
                        .navigationBarTitleDisplayMode(.inline)
                        #else
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(action: { nav.home.showingPreferredSettings = false }) {
                                    Text("Cancel")
                                }
                            }
                        }
                        #endif
                        .environmentObject(ogs)
                        .environmentObject(nav)
                }
                .takesNavigation(of: nav)
                #if targetEnvironment(macCatalyst)
                .macSheetSize(width: 640, height: 560)
                #endif
            }
            .sheet(isPresented: $nav.home.showingSettings) {
                AppNavigationStack {
                    SettingsView()
                        .navigationTitle("Settings")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done", systemImage: "checkmark") {
                                    nav.home.showingSettings = false
                                }
                            }
                        }
                        .environmentObject(ogs)
                        .environmentObject(sgs)
                        .environmentObject(nav)
                }
                .takesNavigation(of: nav)
            }
    }
}

private extension HomeGameEntry.Context {
    var sectionID: String {
        switch self {
        case .live: "live"
        case .userTurn: "userTurn"
        case .opponentTurn: "opponentTurn"
        case .history: "history"
        }
    }
}

private struct HomeSkeletonEntry: Identifiable {
    let id: Int
}

/// The fixed scene behind Home, Settings, Public games and Game history.
/// Titles carry their own local backing, leaving the artwork exposed.
struct ThemeSceneBackdrop: View {
    var body: some View {
        GameDetailBackdrop()
            .overlay { ThemeStatusBarContrast() }
            .ignoresSafeArea(.container)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Keep native large-title expansion and collapse while backing only the
/// words. Earlier systems expose custom inline titles only. Native title
/// metadata remains available for Back, accessibility and Mac windows.
/// On a tab's root from iOS 26 the scene's large title also draws the line
/// under root titles beneath itself, with the same backing, since the
/// system's subtitle would push it over the account button or draw plain
/// grey on the art (`RootConnectionLineCarrier.sceneTitle`).
/// Where the bars are vertical, as on the closed Duo, the system draws the
/// large title and that line, in the theme's ink over a halo of the page
/// color (`SurroundTheme.drawsSceneLargeTitle`).
/// The scene's large title takes the same room as the system's, so a page
/// whose title is large in Classic as well keeps its place when the theme
/// changes. With less room, iOS 27 would leave the page that much too high
/// once Classic is back, until someone pulls it down.
struct ThemeSceneNavigationTitle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The root's line where this title draws it; nil elsewhere.
    @Environment(\.sceneTitleConnectionLine) private var connectionLine
    @Environment(\.isVerticalToolbar) private var isVerticalToolbar
    let title: Text
    let theme: SurroundTheme

    /// The title is this modifier's own large-title item; otherwise, on a
    /// scene, the system's.
    private var drawsOwnLargeTitle: Bool {
        theme.drawsSceneLargeTitle(isVerticalToolbar: isVerticalToolbar)
    }

    private var displayMode: ToolbarTitleDisplayMode {
        if #available(iOS 26.0, *) { return theme.showsSceneArt ? .large : .automatic }
        return theme.showsSceneArt ? .inline : .automatic
    }

    /// The height of the system's own large title, as seen in iOS 26.5 and
    /// 27.2, not an Apple contract: at least 36 points above its baseline and
    /// 16 below it, and more where large letters need it. The text size is
    /// read on the page: a bar holds its items' text at xxLarge, while the
    /// system's title goes on growing. The system gives some titles a few
    /// points more, as in Vietnamese and Thai; those are left out here.
    private var systemLargeTitleHeight: CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .largeTitle, compatibleWith: UITraitCollection(
            preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize)
        ))
        return max(36, font.ascender) + max(16, -font.descender)
    }

    private func legibleTitle(font: Font) -> some View {
        title
            .font(font)
            .foregroundColor(theme.foreground)
            .lineLimit(1)
            .modifier(HomeSceneLegibility())
            .environment(\.surroundTheme, theme)
            .environment(\.colorScheme, theme.colorScheme ?? colorScheme)
            .accessibilityAddTraits(.isHeader)
    }

    /// The line under the scene's large title: the words on the title's
    /// backing, then, until the root leaves the screen, a line's room with
    /// nothing drawn in it, so the title stays still; empty, it takes no
    /// room. One text whose words change.
    private func legibleLine(_ line: RootConnectionLine) -> some View {
        Text(verbatim: line.text)
            .font(.subheadline)
            .foregroundColor(theme.foreground.opacity(0.8))
            .lineLimit(1)
            .modifier(HomeSceneLegibility())
            .environment(\.surroundTheme, theme)
            .environment(\.colorScheme, theme.colorScheme ?? colorScheme)
            .opacity(line.words == nil ? 0 : 1)
            .frame(height: line == .empty ? 0 : nil, alignment: .top)
            .padding(.top, line == .empty ? 0 : 2)
            .accessibilityHidden(line.words == nil)
    }

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .toolbarTitleDisplayMode(displayMode)
            .toolbar {
                if theme.showsSceneArt {
                    if #available(iOS 26.0, *) {
                        if drawsOwnLargeTitle {
                            ToolbarItem(placement: .largeTitle) {
                                VStack(alignment: .leading, spacing: 0) {
                                    legibleTitle(font: .largeTitle.bold())
                                        .frame(minHeight: systemLargeTitleHeight, alignment: .bottomLeading)
                                    if let connectionLine {
                                        legibleLine(connectionLine)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    } else {
                        ToolbarItem(placement: .principal) {
                            legibleTitle(font: .headline)
                        }
                    }
                }
            }
            .background {
                if #available(iOS 26.0, *) {
                    ThemeNativeTitleStyle(
                        enabled: theme.showsSceneArt,
                        foreground: theme.foreground,
                        backdrop: theme.pageBackground,
                        colorScheme: theme.colorScheme ?? colorScheme,
                        stylesLargeTitle: !drawsOwnLargeTitle
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}

/// A custom inline toolbar title can remain visible beside the expanded title.
/// Keep UIKit's native fade and style only its text with a local
/// shadow; the expanded SwiftUI title retains HomeSceneLegibility's backing.
/// Where the system draws the large title too, that title and the line
/// under it get the same ink over a wider halo.
private struct ThemeNativeTitleStyle: UIViewControllerRepresentable {
    let enabled: Bool
    let foreground: Color
    let backdrop: Color
    let colorScheme: ColorScheme
    let stylesLargeTitle: Bool

    struct Style: Equatable {
        let foreground: UIColor
        let backdrop: UIColor
        let stylesLargeTitle: Bool
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        controller.style = enabled ? Style(
            foreground: UIColor(foreground).resolvedColor(with: traits),
            backdrop: UIColor(backdrop).resolvedColor(with: traits),
            stylesLargeTitle: stylesLargeTitle
        ) : nil
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restore()
    }

    final class Controller: UIViewController {
        var style: Style? { didSet { apply() } }
        private static let slots: [ReferenceWritableKeyPath<UINavigationItem, UINavigationBarAppearance?>] = [
            \.standardAppearance, \.compactAppearance, \.scrollEdgeAppearance, \.compactScrollEdgeAppearance
        ]
        /// A text shadow is the only backing the system's title takes, so it
        /// is wider than the inline title's: it stands in for the patch of
        /// page color behind the scene's own large title.
        private static let largeTitleHaloRadius: CGFloat = 8
        private weak var styledItem: UINavigationItem?
        private var originals: [UINavigationBarAppearance?] = []
        private var installed: [UINavigationBarAppearance?] = []
        private var inherited: [UINavigationBarAppearance?] = []
        private var appliedStyle: Style?
        private var appliedSizeCategory: UIContentSizeCategory?
        private var applying = false

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Controller, _: UITraitCollection) in
                controller.apply()
            }
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            apply()
        }

        private func target() -> (UINavigationItem, UINavigationBar)? {
            var ancestor = parent
            while let owner = ancestor {
                if let navigation = owner.navigationController,
                   navigation.viewControllers.contains(where: { $0 === owner }) {
                    return (owner.navigationItem, navigation.navigationBar)
                }
                ancestor = owner.parent
            }
            return nil
        }

        private func apply() {
            guard !applying else { return }
            applying = true
            defer { applying = false }
            guard let style, let (item, bar) = target() else { restore(); return }
            if styledItem !== item {
                restore()
                styledItem = item
                originals = Self.slots.map { item[keyPath: $0] }
            }
            let current = Self.slots.map { item[keyPath: $0] }
            let sources: [UINavigationBarAppearance?] = [
                bar.standardAppearance, bar.compactAppearance, bar.scrollEdgeAppearance, bar.compactScrollEdgeAppearance
            ]
            // The line's font is fixed once its appearance is built, so a
            // change of text size builds it again.
            let sizeCategory = traitCollection.preferredContentSizeCategory
            if appliedStyle == style, appliedSizeCategory == sizeCategory, installed.count == current.count,
               zip(current, installed).allSatisfy({ $0 === $1 }),
               zip(sources, inherited).allSatisfy({ $0 === $1 }) { return }

            for index in installed.indices where current[index] !== installed[index] {
                originals[index] = current[index]
            }
            for index in Self.slots.indices {
                // Leave absent variants nil so UIKit keeps its native fallback,
                // including the transparent scroll-edge variant of standard.
                guard let source = originals[index] ?? sources[index] else {
                    item[keyPath: Self.slots[index]] = nil
                    continue
                }
                let appearance = source.copy()
                let shadow = NSShadow()
                shadow.shadowColor = style.backdrop.withAlphaComponent(0.95)
                shadow.shadowBlurRadius = 3
                shadow.shadowOffset = .zero
                appearance.titleTextAttributes[.foregroundColor] = style.foreground
                appearance.titleTextAttributes[.shadow] = shadow
                if style.stylesLargeTitle {
                    let halo = NSShadow()
                    halo.shadowColor = style.backdrop
                    halo.shadowBlurRadius = Self.largeTitleHaloRadius
                    halo.shadowOffset = .zero
                    appearance.largeTitleTextAttributes[.foregroundColor] = style.foreground
                    appearance.largeTitleTextAttributes[.shadow] = halo
                    if #available(iOS 26.0, *) {
                        // The root's line. Without the patch behind the
                        // scene's own line, it keeps the title's full ink
                        // and a heavier weight to stay readable on the art.
                        appearance.subtitleTextAttributes[.foregroundColor] = style.foreground
                        appearance.subtitleTextAttributes[.shadow] = shadow
                        appearance.largeSubtitleTextAttributes[.foregroundColor] = style.foreground
                        appearance.largeSubtitleTextAttributes[.shadow] = halo
                        appearance.largeSubtitleTextAttributes[.font] = Self.lineFont(for: sizeCategory)
                    }
                }
                item[keyPath: Self.slots[index]] = appearance
            }
            installed = Self.slots.map { item[keyPath: $0] }
            inherited = sources
            appliedStyle = style
            appliedSizeCategory = sizeCategory
        }

        /// The system's subheadline, emphasized, at a text size.
        private static func lineFont(for sizeCategory: UIContentSizeCategory) -> UIFont {
            let descriptor = UIFontDescriptor.preferredFontDescriptor(
                withTextStyle: .subheadline,
                compatibleWith: UITraitCollection(preferredContentSizeCategory: sizeCategory)
            )
            return UIFont(descriptor: descriptor.withSymbolicTraits(.traitBold) ?? descriptor, size: 0)
        }

        func restore() {
            if let item = styledItem {
                for index in installed.indices where item[keyPath: Self.slots[index]] === installed[index] {
                    item[keyPath: Self.slots[index]] = originals[index]
                }
            }
            styledItem = nil
            originals = []
            installed = []
            inherited = []
            appliedStyle = nil
            appliedSizeCategory = nil
        }
    }
}

/// Text set on a theme's scene rather than on a card: a thin halo in the
/// page color edges the glyphs, and a feathered patch of it, sized to the
/// words, quiets the art just behind them. It keeps text readable over the
/// scene's brightest and darkest details. Use a solid backing for higher
/// contrast or reduced transparency. Plain pages need neither.
struct HomeSceneLegibility: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.surroundTheme) private var theme

    func body(content: Content) -> some View {
        if theme.showsSceneArt && (reduceTransparency || contrast == .increased) {
            content
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(theme.pageBackground)
                        .padding(-4)
                        .allowsHitTesting(false)
                }
        } else if theme.showsSceneArt {
            content
                .shadow(color: theme.pageBackground.opacity(0.9), radius: 1)
                .background {
                    Capsule()
                        .fill(theme.pageBackground.opacity(0.65))
                        .padding(-8)
                        .blur(radius: 10)
                }
        } else {
            content
        }
    }
}

/// New game with its star menu in one action-colored capsule, first in
/// Home's list. New game takes the width; the star half spells out
/// Preferred Settings when there is room for both.
private struct HomeNewGameCapsule<MenuContent: View>: View {
    let newGame: () -> Void
    @ViewBuilder let menuContent: () -> MenuContent
    @State private var width: CGFloat = 0
    @State private var widthWithTitles: CGFloat = .infinity

    var body: some View {
        // A Menu reports less than its label needs, so ViewThatFits would
        // truncate the title; measure the titled row unseen instead.
        capsule(showsPreferredSettingsTitle: width >= widthWithTitles)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background {
                HStack(spacing: 0) {
                    Label("New game", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 16)
                    Color.clear.frame(width: 1)
                    Label("Preferred Settings", systemImage: "star.square.on.square")
                        .labelStyle(PreferredSettingsLabelStyle(showsTitle: true))
                        .padding(.horizontal, 16)
                }
                .font(.body.weight(.semibold))
                .fixedSize()
                .hidden()
                .accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widthWithTitles = $0 }
            }
    }

    private func capsule(showsPreferredSettingsTitle: Bool) -> some View {
        HStack(spacing: 0) {
            Button(action: newGame) {
                Label("New game", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID.homeNewGame
            )
            Rectangle()
                .fill(.white.opacity(0.45))
                .frame(width: 1, height: 26)
                .accessibilityHidden(true)
            Menu {
                menuContent()
            } label: {
                Label("Preferred Settings", systemImage: "star.square.on.square")
                    .labelStyle(PreferredSettingsLabelStyle(showsTitle: showsPreferredSettingsTitle))
                    .padding(.horizontal, 16)
                    .frame(minWidth: 56, minHeight: 50)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            // New game takes the rest, never the star half's own width.
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID.homePreferredSettings
            )
        }
        .font(.body.weight(.semibold))
        .lineLimit(1)
        .buttonStyle(.plain)
        .modifier(HomeActionSurface())
    }
}

/// Spells out Preferred Settings where it fits; otherwise the star alone.
private struct PreferredSettingsLabelStyle: LabelStyle {
    let showsTitle: Bool

    func makeBody(configuration: Configuration) -> some View {
        if showsTitle {
            HStack(spacing: 6) {
                configuration.icon
                configuration.title
            }
        } else {
            configuration.icon
        }
    }
}

#if DEBUG && MAIN_APP
#Preview("Home — Signed in") {
    AppNavigationStack {
        HomeView(
            previewGames: [
                TestData.Scored19x19Korean,
                TestData.Resigned9x9Japanese,
            ]
        )
            .modifier(RootViewSwitchingMenu())
    }
    .modifier(HomeSheets())
    .environmentObject(
        OGSService.previewInstance(
            user: OGSUser(username: "kata-bot", id: 592684),
            activeGames: [
                TestData.Ongoing19x19wBot1,
                TestData.Ongoing19x19wBot2,
            ],
            openChallengesSent: [OGSChallengeSampleData.sampleOpenChallenge],
            automatchEntries: [OGSAutomatchEntry.sampleEntry]
        )
    )
    .environmentObject(SurroundService.previewInstance())
    .environmentObject(NavigationService())
    .environment(\.surroundAllowsRemoteActivity, false)
    .environment(\.surroundAllowsLocalPersistence, false)
}

#Preview("Home — Signed out") {
    AppNavigationStack {
        HomeView()
            .modifier(RootViewSwitchingMenu())
    }
    .environmentObject(OGSService.previewInstance())
    .environmentObject(NavigationService())
    .environment(\.surroundAllowsRemoteActivity, false)
    .environment(\.surroundAllowsLocalPersistence, false)
}
#endif
