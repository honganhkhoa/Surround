//
//  DetachedGameWindow.swift
//  Surround
//

import Combine
import SwiftUI

/// A game scene has exactly one root. It shares the account and the
/// canonical boards with the main windows. Its stack, commands, drafts and
/// restoration state belong to this scene.
struct DetachedGameWindow: View {
    let id: GameWindowID
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.scenePhase) private var phase
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    @State private var chat = GameChatSessionStore()
    @StateObject private var lifetime = ViewLifetime()

    private var awake: Bool {
        nav.keepsDisplayAwake(isActive: phase == .active, liveGames: ogs.liveGames,
                              waitingLiveGames: ogs.waitingLiveGames)
    }

    private func keepAwake(_ enabled: Bool) {
        guard allowsRemoteActivity else { return }
        let key = nav.announcerWindow
        SystemPlatformServices.shared.setPreventsDisplaySleep(enabled, for: key)
        if lifetime.release == nil {
            lifetime.release = { SystemPlatformServices.shared.setPreventsDisplaySleep(false, for: key) }
        }
    }

    @ViewBuilder private var root: some View {
        switch id {
        case .game(let number):
            DetachedBoardStack(number: number, account: ogs.user?.id)
                .id(ogs.user?.id)
        case .demo(let key):
            DetachedDemo(key: key)
                .modifier(nav.windowCommandHost)
        }
    }

    var body: some View {
        root
            .environmentObject(chat)
            .onReceive(ogs.$user.map { $0?.id }.removeDuplicates()) { chat.discardOtherAccounts(keeping: $0) }
            .modifier(AppAnnouncerWindowRegistration(window: nav.announcerWindow))
            .letsOpensClearItsWindow(of: nav)
            #if targetEnvironment(macCatalyst)
            .modifier(MacHelpPresentation())
            .modifier(MacStorePresentation())
            #endif
            .onChange(of: awake, initial: true) { _, value in keepAwake(value) }
            .onDisappear { keepAwake(false) }
            .onOpenURL { url in AppWindowCoordinator.shared.handle(url: url, from: nav, ownGames: ogs.activeGames) }
    }
}

@MainActor
extension AppWindowCoordinator {
    static var supportsGameWindows: Bool {
        WindowCommandHost.isSupported && UIApplication.shared.supportsMultipleScenes
    }

    func show(_ opening: GameWindowRequest, using openWindow: OpenWindowAction) {
        guard Self.supportsGameWindows else { return }
        request(opening) { openWindow(id: GameWindowID.groupID, value: $0) }
    }

    func show(_ id: GameWindowID, using openWindow: OpenWindowAction) {
        guard Self.supportsGameWindows else { return }
        requestGameWindow(id) { openWindow(id: GameWindowID.groupID, value: $0) }
    }
}

struct OpenGameWindowButton: View {
    let game: Game
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.openWindow) private var openWindow
    @Environment(\.sidebarOpenWindow) private var sidebarOpenWindow

    var body: some View {
        if AppWindowCoordinator.supportsGameWindows, let id = game.ogsID, id > 0 {
            Button {
                guard ogs.superchatCover == nil,
                      let request = GameWindowRequest(game: game, accountID: ogs.user?.id) else { return }
                AppWindowCoordinator.shared.show(request, using: sidebarOpenWindow ?? openWindow)
            } label: {
                Label("Open in New Window", systemImage: "macwindow.badge.plus")
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gameMenuWindow(id))
        }
    }
}

/// Both the native menu and More act on the same live page. Opening a
/// copy is safe while editing, but moving must not discard a draft.
@MainActor
struct GameWindowActions {
    let canMove: Bool
    let open: (_ move: Bool) -> Void
}

struct MoveDemoWindow: Equatable {
    let id: UUID
    let perform: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func callAsFunction() { perform() }
}

extension FocusedValues {
    @Entry var moveDemoWindow: MoveDemoWindow?
}

struct DemoWindowActions: ViewModifier {
    let presentation: DemoGamePresentation
    let close: () -> Void
    @EnvironmentObject private var nav: NavigationService
    @Environment(\.openWindow) private var openWindow
    @State private var action: MoveDemoWindow?

    private func move() {
        guard nav.gameWindow == nil, nav.demoGames.presentation === presentation else { return }
        let hosts = nav.demoGames
        let opening = GameWindowRequest(demo: presentation, id: presentation.id) {
            guard hosts.presentation === presentation else { return }
            close()
        }
        AppWindowCoordinator.shared.show(opening, using: openWindow)
    }

    func body(content: Content) -> some View {
        if AppWindowCoordinator.supportsGameWindows, nav.gameWindow == nil {
            content
                .focusedSceneValue(\.moveDemoWindow, action)
                .onChange(of: presentation.id, initial: true) { _, id in
                    action = MoveDemoWindow(id: id, perform: move)
                }
                .onDisappear { action = nil }
                #if !targetEnvironment(macCatalyst)
                .toolbar {
                    ToolbarItem(placement: .secondaryAction) {
                        Button(action: move) {
                            Label("Move Game to New Window", systemImage: "macwindow.badge.plus")
                        }
                    }
                }
                #endif
        } else {
            content
        }
    }
}

/// The storage location belongs to one stack or dedicated scene. Its
/// reference identity stays stable while clocks and game contents update.
struct GameModeRecorder: Equatable {
    let owner: AnyObject
    let save: (Int, GameWindowMode) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.owner === rhs.owner }
    func callAsFunction(_ id: Int, _ mode: GameWindowMode) { save(id, mode) }
}

extension EnvironmentValues {
    @Entry var sidebarOpenWindow: OpenWindowAction?
    @Entry var attachedGameWindows: [UUID: GameWindowID] = [:]
    @Entry var initialWindowStudy: Binding<GameWindowStudy?> = .constant(nil)
    @Entry var saveGameWindowMode: GameModeRecorder?
    @Entry var restoredMainWindow: MainWindowBookmark?
}

/// Profiles and their histories live above the game. Back and delayed link
/// drops must observe this stack, not the unused Home tab of a game scene.
private struct DetachedBoardStack: View {
    let number: Int
    let account: Int?
    @StateObject private var stack = StackRouter()
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        StackHost(navigation: stack, isWindowRoot: true) {
            DetachedBoard(number: number, account: account)
        }
        .modifier(WindowCommandHost(stack: stack))
        .onAppear {
            let ogs = ogs
            stack.openRelatedGame = { [weak ogs, account, openWindow] id, game in
                guard let ogs, ogs.user?.id == account, ogs.superchatCover == nil else { return }
                let hub = AppWindowCoordinator.shared
                if let game, let request = GameWindowRequest(game: game, accountID: account) {
                    hub.show(request, using: openWindow)
                } else {
                    hub.show(.game(id), using: openWindow)
                }
            }
        }
        .onDisappear { stack.openRelatedGame = nil }
    }
}

/// Content is looked up once per account. A delayed REST response never
/// replaces a board that now belongs to another signed-in player.
private struct DetachedBoard: View {
    let number: Int
    let account: Int?
    @Environment(\.attachedGameWindows) private var attached
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    @State private var game: Game?
    @State private var initialMode: GameWindowMode?
    @State private var study: GameWindowStudy?
    @State private var ticket: UUID?
    @State private var failed = false
    @State private var attempt = 0
    @SceneStorage("gameWindow.mode") private var savedMode: Data?

    private var id: GameWindowID { .game(number) }

    private func load() async {
        guard game == nil, account == ogs.user?.id else { return }
        let opening = AppWindowCoordinator.shared.opening(id, for: account)
        if case .game(let board, let mode) = opening?.content {
            initialMode = mode
            study = opening?.study
            ticket = opening?.ticket
            game = board
            return
        }
        if let savedMode {
            initialMode = try? JSONDecoder().decode(GameWindowMode.self, from: savedMode)
        }
        if let cached = ogs.gameAtHand(gameID: number) {
            game = cached
            return
        }
        guard allowsRemoteActivity, number > 0 else { failed = true; return }
        do {
            for try await board in nav.gameLoader.fetch(number).values {
                guard !Task.isCancelled, account == ogs.user?.id, board.ogsID == number else { return }
                game = board
                return
            }
        } catch is CancellationError {
            return
        } catch {}
        if !Task.isCancelled { failed = true }
    }

    var body: some View {
        Group {
            if game != nil {
                GameDetailView(currentGame: $game, allowsActiveGamesCarousel: false,
                               zenMode: initialMode?.zen ?? false,
                               interaction: initialMode?.interaction ?? .forGame(),
                               hasRestoredChatPanel: initialMode != nil)
                    .environment(\.initialWindowStudy, $study)
                    .environment(\.saveGameWindowMode, GameModeRecorder(owner: nav) { _, mode in
                        savedMode = try? JSONEncoder().encode(mode)
                    })
                    .task(id: attached[nav.announcerWindow] == id && study == nil) {
                        // The child consumes the study on appearance. A
                        // mounted window alone cannot release the old page.
                        guard !Task.isCancelled, attached[nav.announcerWindow] == id,
                              study == nil, let ticket, account == ogs.user?.id else { return }
                        AppWindowCoordinator.shared.confirm(id, ticket: ticket, in: nav, account: account)
                        self.ticket = nil
                    }
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t load game", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Game \(number, format: .number.grouping(.never))")
                } actions: {
                    Button("Try again", action: retry)
                }
            } else {
                ProgressView("Loading game…")
            }
        }
        .task(id: attempt) { await load() }
        .onReceive(nav.dedicatedGameRevealed) {
            if failed { retry() }
        }
        .onChange(of: ogs.activeGames[number] != nil || ogs.publicGames[number] != nil) { _, available in
            if available, game == nil { retry() }
        }
    }

    private func retry() {
        guard game == nil, account == ogs.user?.id else { return }
        failed = false
        attempt += 1
    }
}

private struct DetachedDemo: View {
    let key: UUID
    @Environment(\.attachedGameWindows) private var attached
    @Environment(\.dismissWindow) private var dismissWindow
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var store: SurroundService
    @SceneStorage("gameWindow.demo") private var saved: Data?
    @State private var presentation: DemoGamePresentation?
    @State private var ticket: UUID?

    private func prepare() {
        guard presentation == nil else { return }
        let opening = AppWindowCoordinator.shared.opening(.demo(key), for: nil)
        let board: DemoGamePresentation
        if case .demo(_, let live) = opening?.content {
            board = live
            ticket = opening?.ticket
        } else {
            let snapshot = saved.flatMap { try? JSONDecoder().decode(DemoWindowSnapshot.self, from: $0) }
                .flatMap { $0.id == key ? $0 : nil }
            let theme = snapshot?.theme ?? userDefaults[.gameTheme] ?? SurroundTheme.standard.rawValue
            board = DemoGamePresentation(initialTheme: SurroundTheme.current(storedID: theme),
                                         tab: snapshot.flatMap { DemoTrayTab(rawValue: $0.tray) } ?? .theme,
                                         store: store, id: key, restoredGame: snapshot?.game(for: key))
        }
        nav.demoGames.open(board)
        presentation = board
    }

    @ViewBuilder private var screen: some View {
        if let presentation {
            DemoGameView(presentation: presentation) {
                dismissWindow(id: GameWindowID.groupID, value: GameWindowID.demo(key))
            }
            .background(DemoSceneRecorder(presentation: presentation, session: presentation.session,
                                          saved: $saved))
            .task(id: attached[nav.announcerWindow]) {
                guard attached[nav.announcerWindow] == .demo(key), let ticket else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                AppWindowCoordinator.shared.confirm(.demo(key), ticket: ticket, in: nav, account: nil)
                self.ticket = nil
            }
        } else {
            ProgressView().onAppear(perform: prepare)
        }
    }

    var body: some View {
        #if targetEnvironment(macCatalyst)
        AppNavigationStack(isWindowRoot: true) { screen }
        #else
        screen
        #endif
    }
}

/// Observe game replacement (Clear) as well as moves on that game.
private struct DemoSceneRecorder: View {
    @ObservedObject var presentation: DemoGamePresentation
    @ObservedObject var session: DemoGameSession
    @Binding var saved: Data?

    var body: some View {
        Color.clear
            .onReceive(session.game.$currentPosition) { record($0) }
            .onChange(of: presentation.choice) { _, _ in record(session.game.currentPosition) }
            .onChange(of: presentation.tab) { _, _ in record(session.game.currentPosition) }
            .allowsHitTesting(false)
    }

    private func record(_ position: BoardPosition) {
        let snapshot = DemoWindowSnapshot(id: presentation.id, position: position,
                                          theme: presentation.choice.showing?.rawValue,
                                          tray: presentation.tab.rawValue)
        if let data = try? JSONEncoder().encode(snapshot), saved != data { saved = data }
    }
}
