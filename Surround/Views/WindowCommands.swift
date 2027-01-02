//
//  WindowCommands.swift
//  Surround
//

import SwiftUI

/// A keyboard command belongs to one scene. The toolbar and a key can
/// both outlive a focus change, so check the attached window again at use.
@MainActor
final class CommandWindow: ObservableObject {
    weak var window: UIWindow?
    @Published var showsGameLink = false

    /// The board's arrows and Escape must leave text selection, IME
    /// composition and completion to the field in this window.
    var isEditingText: Bool {
        func editing(_ view: UIView) -> Bool {
            if view.isFirstResponder, view is UITextInput { return true }
            return view.subviews.contains(where: editing)
        }
        return window.map(editing) ?? false
    }

    var acceptsCommands: Bool {
        guard !showsGameLink, let window, window.isKeyWindow,
              window.windowScene?.activationState == .foregroundActive else { return false }
        return window.rootViewController?.presentedViewController == nil
    }
}

/// System scene storage is separate for each main window. The route is
/// captured only from the selected stack. A covered window or an incoming
/// open cannot be displaced by its launch state.
private struct MainWindowRestoration: ViewModifier {
    @ObservedObject var stack: StackRouter
    @ObservedObject var coordinator: AppWindowCoordinator
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.surroundAllowsRemoteActivity) private var live
    // A fixture must never consume or replace a live window's bookmark.
    private static var bookmarkKey: String {
        #if DEBUG && MAIN_APP
        if SurroundUITestContract.restoresOfflineWindows { return "offline.mainWindow.bookmark" }
        #endif
        return "mainWindow.bookmark"
    }
    @SceneStorage(MainWindowRestoration.bookmarkKey) private var sceneBookmark: Data?
    #if DEBUG && MAIN_APP
    // In the opt-in offline journey, New Window reads a copy of the
    // previous window's encoded state. Nothing survives the test process.
    private static var fixtureBookmark: Data?
    private var replaying: Bool {
        !live && SurroundUITestContract.isEnabled && ProcessInfo.processInfo.arguments.contains(
            SurroundUITestContract.replayMainWindowLaunchArgument
        )
    }
    #endif

    private var savesLocation: Bool {
        #if DEBUG && MAIN_APP
        live || replaying || SurroundUITestContract.restoresOfflineWindows
        #else
        live
        #endif
    }

    private var saved: Data? {
        get {
            #if DEBUG && MAIN_APP
            if replaying { return Self.fixtureBookmark }
            #endif
            return sceneBookmark
        }
        nonmutating set {
            #if DEBUG && MAIN_APP
            if replaying { Self.fixtureBookmark = newValue; return }
            #endif
            sceneBookmark = newValue
        }
    }
    @State private var checkedLaunch = false
    @State private var restoring: MainWindowBookmark?
    @State private var last: MainWindowBookmark?

    private var current: MainWindowBookmark? {
        guard stack.tabRoot == nav.rootView, nav.heldInternalNavigation == nil, nav.heldTap == nil else { return nil }
        if let top = stack.path.last, let page = stack.pages[top], page.game == nil { return nil }
        let id: Int?
        switch stack.path.last {
        case .homeGame, .publicGame: id = stack.path.last.flatMap { stack.pages[$0]?.gameID }
        default: id = nil
        }
        return MainWindowBookmark(root: nav.rootView, accountID: ogs.user?.id, gameID: id)
    }

    private func record(_ location: MainWindowBookmark, mode: GameWindowMode? = nil) {
        guard let tab = RootView(rawValue: location.root), location.route(for: ogs.user?.id) != nil else {
            last = nil
            saved = nil
            return
        }
        let prior = last?.accountID == location.accountID ? last?.mode(for: location.gameID, tab: tab) : nil
        let updated = MainWindowBookmark(root: tab, accountID: location.accountID, gameID: location.gameID,
                                         panels: mode ?? prior)
        guard updated != last else { return }
        last = updated
        saved = try? JSONEncoder().encode(updated)
    }

    private func restore() {
        // During a cold open the intended window may still be attaching.
        // Don't overwrite another window's bookmark with its initial Home.
        guard !checkedLaunch, coordinator.waiting == nil else { return }
        checkedLaunch = true
        if let saved, let bookmark = try? JSONDecoder().decode(MainWindowBookmark.self, from: saved),
           nav.restoreMainWindow(bookmark, account: ogs.user?.id, hasWaitingRoute: false) {
            last = bookmark
            if bookmark.gameID != nil { restoring = bookmark }
        } else if let current {
            record(current)
        }
    }

    func body(content: Content) -> some View {
        if nav.gameWindow == nil && savesLocation {
            content
                .environment(\.restoredMainWindow, restoring)
                .environment(\.saveGameWindowMode, GameModeRecorder(owner: stack) { id, mode in
                    guard checkedLaunch, let current, current.gameID == id else { return }
                    restoring = nil
                    record(current, mode: mode)
                })
                .onChange(of: coordinator.waiting == nil, initial: true) { _, _ in restore() }
                .onChange(of: current) { _, location in
                    guard checkedLaunch, let location else { return }
                    if restoring?.gameID != location.gameID || restoring?.root != location.root { restoring = nil }
                    record(location)
                }
        } else {
            content
        }
    }
}

private struct CommandWindowReader: UIViewRepresentable {
    let target: CommandWindow

    final class Anchor: UIView {
        var target: CommandWindow?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { target?.window = window }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.target = target
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {}
}

extension OGSService {
    /// The same three groups that Home counts in its toolbar.
    var gamesNeedingAction: [Game] {
        liveGames.filter { isOnUserTurn(game: $0) }
            + sortedActiveCorrespondenceGamesOnUserTurn
            + unclassifiedActiveGames.filter { isOnUserTurn(game: $0) }
    }

    func turnCycle(from current: Int?) -> GameTurnCycle {
        GameTurnCycle(waiting: gamesNeedingAction.compactMap(\.ogsID), current: current)
    }
}

extension NavigationService {
    func visitTurn(_ id: Int, using ogs: OGSService) {
        guard gameWindow == nil, canUseWindowCommands, ogs.isLoggedIn,
              ogs.superchatCover == nil, let game = ogs.activeGames[id],
              ogs.isOnUserTurn(game: game) else { return }
        visitTurn(game)
    }

    func beginNewGame() {
        guard !WindowCommandHost.isSupported || canUseWindowCommands else { return }
        home.showingNewGameView = true
    }
}

struct WindowCommandState: Equatable {
    let root: RootView
    let signedIn: Bool
    let top: StackRoute?
    let turns: GameTurnCycle
    let accountID: Int?
}

@MainActor
struct WindowCommandTarget {
    let window: CommandWindow
    let nav: NavigationService
    let stack: StackRouter
    let ogs: OGSService
    let state: WindowCommandState

    var isCurrent: Bool {
        window.acceptsCommands && nav.rootView == state.root && nav.canUseWindowCommands
            && ogs.superchatCover == nil && ogs.user?.id == state.accountID
    }

    func select(_ destination: RootView) {
        guard isCurrent, nav.gameWindow == nil else { return }
        if destination == .privateMessages || destination == .profile, !ogs.isLoggedIn { return }
        nav.chooseWindowDestination(destination)
    }

    func openGameLink() {
        guard isCurrent else { return }
        window.showsGameLink = true
    }

    func newGame() {
        guard isCurrent, nav.gameWindow == nil, ogs.isLoggedIn else { return }
        nav.beginNewGame()
    }

    func turn(_ id: Int?) {
        guard isCurrent, let id else { return }
        nav.visitTurn(id, using: ogs)
    }

    func pop() {
        guard isCurrent, let top = state.top else { return }
        nav.goBack(from: top, in: state.root, gameStack: stack)
    }
}

extension FocusedValues {
    @Entry var windowNavigation: WindowCommandTarget?
    @Entry var windowDismiss: DismissAction?
}

#if !targetEnvironment(macCatalyst)
extension EnvironmentValues {
    @Entry var tabCommandTarget: WindowCommandTarget?
}
#endif

extension FocusedValues {
    @Entry var homeLayout: Binding<GameCell.CellDisplayMode>?
}

struct HostedPageDismiss {
    let owner: UUID
    let tab: RootView?
    let action: DismissAction
}

extension EnvironmentValues {
    // A detached board or demo owns Back even without a tab. A sheet's
    // stack, including one above a detached board, owns its own navigation.
    @Entry var isWindowStack: Bool = false
    @Entry var hostedPageDismiss: Binding<[HostedPageDismiss]>?
}

/// Unlike routes, direct-view destinations aren't in StackRouter.path.
/// Publish the destination's own dismiss action until it leaves the window.
struct DirectDestinationCommands: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.owningTabRoot) private var tab
    @Environment(\.hostedPageDismiss) private var hosted
    @Environment(\.isWindowStack) private var isWindowStack
    @State private var owner = UUID()
    func body(content: Content) -> some View {
        if let hosted, isWindowStack {
            content
                .onAppear {
                    // A cancelled swipe can briefly bring the previous page
                    // back. Removing it again must reveal the top action.
                    var pages = hosted.wrappedValue.filter { $0.owner != owner }
                    pages.append(HostedPageDismiss(owner: owner, tab: tab, action: dismiss))
                    hosted.wrappedValue = pages
                }
                .onDisappear {
                    hosted.wrappedValue.removeAll { $0.owner == owner }
                }
        } else {
            content
        }
    }
}

struct WindowCommandHost: ViewModifier {
    static var isSupported: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        UIDevice.current.userInterfaceIdiom == .pad
        #endif
    }

    @ObservedObject var stack: StackRouter
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var ogs: OGSService
    @StateObject private var window = CommandWindow()
    @State private var published: WindowCommandTarget?
    @State private var pages: [HostedPageDismiss] = []

    // Keep a stable dismiss action in the scene. Reading and publishing
    // it on each layout of a pushed page can trigger another layout.
    private var dismissPage: DismissAction? {
        let root = nav.gameWindow == nil ? nav.rootView : nil
        return pages.last { $0.tab == root }?.action
    }
    @ObservedObject private var coordinator = AppWindowCoordinator.shared

    private var state: WindowCommandState? {
        // Withdraw the menu shortcuts and the iPad's priority keys while
        // the link field owns editing. Rejecting the action is too late.
        guard !window.showsGameLink, ogs.superchatCover == nil, nav.canUseWindowCommands else { return nil }
        #if targetEnvironment(macCatalyst)
        guard !nav.hasLocalMacPresentation else { return nil }
        #endif
        let current = stack.path.last.flatMap { stack.pages[$0]?.gameID }
        let canCycle = ogs.isLoggedIn && nav.canCycleTurns
        let turns = canCycle ? ogs.turnCycle(from: current) : GameTurnCycle(waiting: [], current: nil)
        return WindowCommandState(root: nav.rootView, signedIn: ogs.isLoggedIn, top: stack.path.last,
                                  turns: turns, accountID: ogs.user?.id)
    }

    func body(content: Content) -> some View {
        if Self.isSupported {
            content
                .modifier(MainWindowRestoration(stack: stack, coordinator: coordinator))
                .modifier(GameLinkReceiver(window: window, stack: stack))
                .environment(\.attachedGameWindows, coordinator.attachedGames)
                .background { CommandWindowReader(target: window).frame(width: 0, height: 0) }
                .environment(\.hostedPageDismiss, $pages)
                .focusedSceneValue(\.windowDismiss, dismissPage)
                .focusedSceneValue(\.windowNavigation, published)
                #if !targetEnvironment(macCatalyst)
                .environment(\.tabCommandTarget, published)
                #endif
                .onChange(of: state, initial: true) { _, new in
                    published = new.map {
                        WindowCommandTarget(window: window, nav: nav, stack: stack, ogs: ogs, state: $0)
                    }
                }
        } else {
            content
        }
    }
}

extension PublishedGameCommands {
    /// Turn cycling replaces the current board. Keep an unsubmitted
    /// stone in place even while a menu still has the previous snapshot.
    func protectsStone(in nav: NavigationService) -> Bool {
        target.nav === nav && (selection.pending != nil || target.controls.pendingMove.wrappedValue != nil)
    }
}

/// The shortcuts match the sidebar order. Signed-out destinations remain
/// discoverable in the menu, with their commands disabled.
struct WindowNavigationCommands: Commands {
    @FocusedValue(\.windowNavigation) private var target
    @FocusedValue(\.gameCommands) private var game
    @FocusedValue(\.windowDismiss) private var dismiss
    @FocusedBinding(\.homeLayout) private var layout

    private var onMainWindow: Bool { target != nil && target?.nav.gameWindow == nil }
    private var hasPendingStone: Bool {
        guard let target else { return false }
        return game?.protectsStone(in: target.nav) == true
    }
    private var signedInMain: Bool { onMainWindow && target?.state.signedIn == true }
    private var onHome: Bool { target?.state.root == .home && target?.state.top == nil && signedInMain && layout != nil }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Game…") { target?.newGame() }
                .keyboardShortcut("n")
                .disabled(!signedInMain)
            Button("New Window") {
                UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest())
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(!UIApplication.shared.supportsMultipleScenes)
            Button("Open Game Link…") { target?.openGameLink() }
                .keyboardShortcut("o")
                .disabled(target == nil)
        }
        CommandGroup(after: .sidebar) {
            Divider()
            Toggle("as Boards", isOn: selection(.full))
                .disabled(!onHome)
            Toggle("as List", isOn: selection(.compact))
                .disabled(!onHome)
        }
        CommandMenu("Go") {
            Button("Back") {
                guard let target, target.isCurrent else { return }
                if let dismiss { dismiss() } else { target.pop() }
            }
            .keyboardShortcut("[")
            .disabled(target == nil || (dismiss == nil && target?.state.top == nil))
            Divider()
            Button("Home") { target?.select(.home) }.keyboardShortcut("1")
                .disabled(!onMainWindow)
            Button("Public Games") { target?.select(.publicGames) }.keyboardShortcut("2")
                .disabled(!onMainWindow)
            Button("Messages") { target?.select(.privateMessages) }.keyboardShortcut("3")
                .disabled(!signedInMain)
            Button("Profile") { target?.select(.profile) }.keyboardShortcut("4")
                .disabled(!signedInMain)
            Button("Web Version") { target?.select(.browser) }.keyboardShortcut("5")
                .disabled(!onMainWindow)
            Divider()
            Button("Next Game That Needs You") {
                if !hasPendingStone { target?.turn(target?.state.turns.next) }
            }
            .keyboardShortcut(.tab, modifiers: .control)
            .disabled(hasPendingStone || target?.state.turns.next == nil)
            Button("Previous Game That Needs You") {
                if !hasPendingStone { target?.turn(target?.state.turns.previous) }
            }
            .keyboardShortcut(.tab, modifiers: [.control, .shift])
            .disabled(hasPendingStone || target?.state.turns.previous == nil)
        }
    }

    private func selection(_ mode: GameCell.CellDisplayMode) -> Binding<Bool> {
        Binding(get: { onHome && layout == mode }, set: { _ in
            guard onHome, target?.isCurrent == true else { return }
            layout = mode
        })
    }
}
