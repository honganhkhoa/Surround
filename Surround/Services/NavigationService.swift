//
//  NavigationService.swift
//  Surround
//
//  Created by Anh Khoa Hong on 10/21/20.
//

import Foundation
import SwiftUI
import Combine
import OSLog

/// The URL schemes registered by the production and isolated beta apps.
///
/// Keeping this distinction in the typed route layer lets tests exercise both
/// variants without making one app accept links intended for the other.
enum AppURLScheme: String, CaseIterable {
    case production = "surround"
    case beta = "surround-beta"

    static var current: AppURLScheme {
        #if OGS_BETA
        return .beta
        #else
        return .production
        #endif
    }
}

/// A validated destination inside Surround.
struct AppRoute: Equatable {
    let rootView: RootView
    let ogsGameID: Int?

    init?(rootView: RootView, ogsGameID: Int? = nil) {
        if let ogsGameID {
            guard ogsGameID > 0, rootView.supportsGameRoute else { return nil }
        }

        self.rootView = rootView
        self.ogsGameID = ogsGameID
    }

    init?(url: URL, expectedScheme: AppURLScheme = .current) {
        guard
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = components.scheme,
            scheme.caseInsensitiveCompare(expectedScheme.rawValue) == .orderedSame,
            components.user == nil,
            components.password == nil,
            components.port == nil,
            components.query == nil,
            components.fragment == nil,
            let host = components.host,
            let rootView = RootView.allCases.first(where: {
                $0.rawValue.caseInsensitiveCompare(host) == .orderedSame
            })
        else {
            return nil
        }

        let pathComponents = components.path.split(separator: "/", omittingEmptySubsequences: true)
        switch pathComponents.count {
        case 0:
            guard components.path.isEmpty || components.path == "/" else { return nil }
            self.init(rootView: rootView)
        case 1:
            let pathComponent = String(pathComponents[0])
            guard
                components.path == "/\(pathComponent)",
                let ogsGameID = Int(pathComponent)
            else {
                return nil
            }
            self.init(rootView: rootView, ogsGameID: ogsGameID)
        default:
            return nil
        }
    }

    func url(scheme: AppURLScheme = .current) -> URL? {
        var components = URLComponents()
        components.scheme = scheme.rawValue
        components.host = rootView.rawValue
        if let ogsGameID {
            components.path = "/\(ogsGameID)"
        }
        return components.url
    }
}

/// An accepted game belongs to the window that asked for it. Its
/// sheet may have closed while OGS was replying.
struct ChallengeOpening: Equatable {
    let sequence: UInt64
    let newGame: UUID?
    let activity: UUID?
}

/// A unique request to resolve and present a game.
/// A new identifier is created even when the same game is tapped repeatedly,
/// allowing a `.task(id:)` consumer to retry or replace in-flight work.
struct PendingGameOpen: Identifiable, Equatable {
    let id: UUID
    let rootView: RootView
    let ogsGameID: Int
    /// Whether the screens over the tab's list go as soon as the game has to
    /// be fetched, so that the list can say so. The tab's own game stays. A
    /// link asks for that.
    let clearsItsTab: Bool
    /// The game has come and waits for its tab to go
    /// (`NavigationService.finishGameOpen(_:with:look:)`), so there is
    /// nothing left to fetch.
    fileprivate(set) var gameHasCome = false
    fileprivate(set) var challenge: ChallengeOpening?

    init(rootView: RootView, ogsGameID: Int, clearsItsTab: Bool = false, id: UUID = UUID()) {
        self.id = id
        self.rootView = rootView
        self.ogsGameID = ogsGameID
        self.clearsItsTab = clearsItsTab
    }
}

/// What a visible Game Detail shows, for display sleep, started games and
/// the low-time haptic.
struct GameDetailNotificationContext: Equatable {
    /// The user's own unfinished live game on screen. Started games count it
    /// as shown, and the low-time haptic stays quiet for it, since its clock
    /// is in view.
    var ownLiveGame: GameID?
    /// An unfinished live game is on screen, played or watched: its window
    /// keeps the display awake until the game ends.
    var showsLiveGameInPlay = false
}

extension GameDetailNotificationContext {
    init(showing game: Game) {
        let timeControl = game.gameData?.timeControl
        // Like the service's live list, a game without a speed tag counts
        // by its clock.
        let speed = timeControl?.speed ?? timeControl?.inferredSpeed(
            boardWidth: game.width, boardHeight: game.height)
        let ended = game.gamePhase == .finished
            || !(game.gameData?.outcome?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let inPlay = speed?.isRealtime == true && !ended
        self.init(ownLiveGame: inPlay && game.isUserPlaying ? game.ID : nil, showsLiveGameInPlay: inPlay)
    }
}

/// Runs `release` once SwiftUI drops the view state that owns it. Window-wide
/// registrations use it for cleanup that cannot wait for an `onDisappear`
/// that may never come, as when the system disconnects a background scene
/// whose NavigationService is reused when the window returns.
final class ViewLifetime: ObservableObject {
    var release: (() -> Void)?

    deinit {
        // Never publish while SwiftUI is tearing views down.
        if let release { DispatchQueue.main.async(execute: release) }
    }
}

/// The windows asking to keep the display awake. The app-wide switch follows
/// whether any window asks, so one window leaving the foreground never lets
/// another window's live game sleep.
struct DisplaySleepRequests {
    private(set) var windows = Set<UUID>()

    var keepsAwake: Bool { !windows.isEmpty }

    /// Returns the new app-wide state when this request changes it.
    mutating func set(_ keepsAwake: Bool, for window: UUID) -> Bool? {
        let before = self.keepsAwake
        if keepsAwake {
            windows.insert(window)
        } else {
            windows.remove(window)
        }
        return self.keepsAwake == before ? nil : self.keepsAwake
    }
}

enum GameOpenResolutionSource: Equatable {
    case activeGame
    case sharedOverview
    case rest
}

struct GameOpenResolution<GameValue> {
    let game: GameValue
    let source: GameOpenResolutionSource
}

/// Resolves a routed game through the deterministic cache-to-network order
/// shared by Home and Public Games. Keeping this independent of SwiftUI makes
/// source precedence, failure, and cancellation directly testable.
struct GameOpenResolver<GameValue> {
    let activeGame: @MainActor (Int) -> GameValue?
    let sharedOverviewGame: @MainActor (Int) -> GameValue?
    let restGame: @MainActor (Int) async throws -> GameValue

    @MainActor
    func resolve(
        gameID: Int,
        onRESTRequired: @MainActor () -> Void = {}
    ) async throws -> GameOpenResolution<GameValue> {
        if let game = activeGame(gameID) {
            return GameOpenResolution(game: game, source: .activeGame)
        }
        if let game = sharedOverviewGame(gameID) {
            return GameOpenResolution(game: game, source: .sharedOverview)
        }

        try Task.checkCancellation()
        onRESTRequired()
        let game = try await restGame(gameID)
        try Task.checkCancellation()
        return GameOpenResolution(game: game, source: .rest)
    }
}

#if MAIN_APP || TESTING
/// Where a window's game pages get the games it has no copy of
/// (`NavigationService.loadPage(at:in:)`).
struct GameLoader {
    /// The game's REST detail: one game, or an error. The publisher answers
    /// on the main queue, as the service's requests do, and ending its
    /// subscription ends the request.
    var fetch: (_ gameID: Int) -> AnyPublisher<Game, Error>

    /// The account's service. A page load does not keep it alive.
    static func service(_ ogs: OGSService) -> GameLoader {
        GameLoader { [weak ogs] gameID in
            ogs?.getGameDetail(gameID: gameID) ?? Empty().eraseToAnyPublisher()
        }
    }

    /// Never answers: a page opened before the window has its service loads
    /// until `NavigationService.attach(_:)` gives it one.
    static let none = GameLoader { _ in Empty(completeImmediately: false).eraseToAnyPublisher() }
}

/// Who puts a game on a stack, and answers its page's load: only the window.
/// `window`, the app's one value, can be named in this file alone, so a view
/// that tried would not compile (`StackRouter.put(_:showsCarousel:at:_:by:)`).
struct PageWriter {
    fileprivate static let window = PageWriter()
    #if TESTING
    /// A unit test, which sets a stack up by hand or plays the window's part.
    static let test = PageWriter()
    #endif

    private init() {}
}

/// Follow Home's order. A game can briefly be in two sections while its
/// clock is being classified. Each turn is visited once, and a single
/// game already on screen is never offered as its own successor.
struct GameTurnCycle: Equatable {
    let next: Int?
    let previous: Int?

    init(waiting: [Int], current: Int?) {
        var seen = Set<Int>()
        let ids = waiting.filter { $0 > 0 && seen.insert($0).inserted }
        if let current, let index = ids.firstIndex(of: current) {
            next = ids.count < 2 ? nil : ids[(index + 1) % ids.count]
            previous = ids.count < 2 ? nil : ids[(index + ids.count - 1) % ids.count]
        } else {
            next = ids.first
            previous = ids.last
        }
    }
}
#endif

/// What the window shows over its tabs. The selected tab itself is the
/// window's to choose (`NavigationService.rootView`).
struct MainViewParameters {
    #if MAIN_APP || TESTING
    /// The window's Activity list, while it is shown.
    var activity: ActivityRequest?
    #endif
    var accountSheet: AccountSheet?
}

#if targetEnvironment(macCatalyst) && (MAIN_APP || TESTING)
enum MacStorePage: Hashable, Identifiable {
    case themes
    case theme(SurroundTheme)
    case support

    var id: Self { self }
}
#endif

enum AccountSheet: String, Identifiable {
    case profile
    case settings

    var id: String { rawValue }
}

/// Home's sheets (`HomeSheets`). Home's game and Game history are routes on
/// Home's stack, with the pages they show (`NavigationService.stack(for:)`).
struct HomeViewParameters {
    /// A delayed challenge reply belongs to the presentation that sent
    /// it. A later sheet, even of the same kind, may hold a new draft.
    private(set) var newGamePresentation: UUID?
    private(set) var preferredSettingsPresentation: UUID?

    var showingNewGameView: Bool {
        get { newGamePresentation != nil }
        set {
            guard newValue != showingNewGameView else { return }
            newGamePresentation = newValue ? UUID() : nil
        }
    }

    var showingPreferredSettings: Bool {
        get { preferredSettingsPresentation != nil }
        set {
            guard newValue != showingPreferredSettings else { return }
            preferredSettingsPresentation = newValue ? UUID() : nil
        }
    }

    mutating func dismissGameSetup(_ presentation: UUID?) {
        guard let presentation else { return }
        if presentation == newGamePresentation { newGamePresentation = nil }
        if presentation == preferredSettingsPresentation { preferredSettingsPresentation = nil }
    }

    var showingSupporterTiers = false
    /// Whether Preferred Settings opens on a new setting.
    var preferredSettingsStartsWithNewSetting = false
    var showingSettings = false
}

class NavigationService: ObservableObject {
    #if MAIN_APP || TESTING
    /// Settings participates in scene cleanup but cannot display a
    /// notification's destination. Only a main window owns the tab stacks.
    enum WindowRole: Equatable {
        case main, game(GameWindowID), settings
    }

    let windowRole: WindowRole
    var gameWindow: GameWindowID? {
        if case .game(let id) = windowRole { return id }
        return nil
    }

    init(windowRole: WindowRole = .main) {
        self.windowRole = windowRole
    }

    convenience init(gameWindow: GameWindowID?) {
        self.init(windowRole: gameWindow.map(WindowRole.game) ?? .main)
    }

    var canUseWindowCommands: Bool {
        #if targetEnvironment(macCatalyst)
        canPresentMacSheet
        #else
        main.activity == nil && main.accountSheet == nil && !home.showingSupporterTiers
            && !home.showingNewGameView && !home.showingPreferredSettings && !home.showingSettings
        #endif
    }

    @MainActor
    private var canRevealGame: Bool {
        canUseWindowCommands && demoGames.presentation == nil
            && navigationHold?.isCovered != true && heldTap == nil && heldInternalNavigation == nil
            && pendingGameOpen == nil && !isClearingTheWindow
            && windowPresentations?.isMoving != true && windowPresentations?.names.isEmpty != false
    }

    /// A window that previously failed to load can retry on a new open.
    let dedicatedGameRevealed = PassthroughSubject<Void, Never>()

    /// A link or notification can target a game whose window is showing
    /// one of the players. Return to the same board and its study. A form,
    /// conversation or presentation stays exactly where the user left it.
    @MainActor
    func revealDedicatedGame() {
        guard case .game = gameWindow, canRevealGame else { return }
        dedicatedGameRevealed.send()
        let boards = presentedStacks.allObjects.filter { $0.isActive && $0.openRelatedGame != nil }
        guard boards.count == 1, let board = boards.first,
              board.path.allSatisfy({ route in
                  switch route {
                  case .profile(_, nil), .playerHistory, .playerActiveGames, .playerAbout: true
                  default: false
                  }
              }) else { return }
        board.reset(preserving: nil)
    }

    /// A notification can bring this board forward without reloading it.
    /// Only a loaded page at the top of the selected tab qualifies.
    /// A failed load or obstructing sheet still needs routing.
    @MainActor
    func displaysGame(_ id: Int) -> Bool {
        guard windowRole == .main, canRevealGame else { return false }
        let selected = stack(for: rootView)
        guard let top = selected.path.last else { return false }
        return selected.pages[top]?.game?.ogsID == id
    }

    var hasStagedStone: Bool { stacks.contains { $0.hasStagedStone } }

    /// A notification or widget link can reset every tab and dismiss
    /// sheets. Keep a local game and unsubmitted forms in their window.
    @MainActor
    var hasWorkToPreserve: Bool {
        demoGames.presentation != nil || hasStagedStone || stacks.contains { $0.hasStudy() || $0.hasChallengeDraft }
    }

    /// Only switch tabs to reveal a staged board if it is still on top.
    @MainActor
    func stagedGameTab(_ id: Int) -> RootView? {
        guard windowRole == .main, canRevealGame else { return nil }
        if stack(for: rootView).stagedGameOnTop == id { return rootView }
        return RootView.allCases.first { stack(for: $0).stagedGameOnTop == id }
    }
    #endif
    /// Settings can be the last visible Mac window. It inherits the
    /// reporting function alone, never the main window's identity.
    /// Previews and offline windows have no live account to report to.
    typealias AccountPhaseUpdate = (UUID, ScenePhase?) -> Void
    private(set) var accountPhaseUpdate: AccountPhaseUpdate?

    func trackAccountVisibility(using update: AccountPhaseUpdate?, lifetime: ViewLifetime) {
        accountPhaseUpdate = update
        let id = announcerWindow
        lifetime.release = { update?(id, nil) }
    }

    func reportAccountPhase(_ phase: ScenePhase?) {
        accountPhaseUpdate?(announcerWindow, phase)
    }
    /// This window in the app-wide announcer (AppAnnouncer.swift), which
    /// speaks and plays haptics once per app, not once per window.
    let announcerWindow = UUID()

    /// iPad account-sheet prototype; phone and Catalyst keep their existing navigation.
    static var usesIPadAccountSheets: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }
    
    /// Visible Game Detail owners, including UIKit-hosted tab content, and
    /// what each shows; correspondence and spectator screens still need
    /// notices. Each window has its own service.
    @Published var gameDetailNotificationContexts: [UUID: GameDetailNotificationContext] = [:]
    #if MAIN_APP || TESTING
    /// This window's demo game, while it is open. It lives here, above the
    /// screens that open it: one of them can be built anew when the window's
    /// layout changes (the Duo folded, unfolded or turned), and the demo stays
    /// open with its board. A constant, so it never publishes through this
    /// service.
    let demoGames = DemoGameCoordinator()
    /// This window's screens that hide Activity's bar: Game Detail and
    /// conversations, pushed or in Messages' side pane. A constant, so its
    /// changes never publish through this service. Only Activity's hosts
    /// observe the registry, which settles a main-queue turn later.
    let activityPlaces = ActivityPlaceRegistry()
    /// What this window's Activity bar, Now section and root lines show for
    /// the selected tab. A constant, so its changes never publish through
    /// this service; MainView attaches it.
    let activityBar = ActivityBarState()
    /// What this window's Activity lists started, and what came of it. It
    /// outlives each list, so a request still finishes after its list closes.
    let activityResults = ActivityResults()
    /// Closes the Activity list this window shows. Set by its presenter.
    var onCloseActivity: (() -> Void)?
    /// The user's own open challenges and Rengo as last known while
    /// connected, which Activity lists while the socket is down.
    let activityLastKnown = ActivityLastKnown()
    /// Unsent messages and reading positions by account and peer, shared by
    /// every stack in this window. A constant, so a keystroke never
    /// publishes through this service: only conversation views observe it.
    let conversationDrafts = ConversationDraftStore()
    /// Attached windows share the account's decision about who speaks:
    /// a focused Messages result, or the app announcer once.
    private(set) var friendshipConfirmations = FriendshipConfirmations()
    private var friendshipNotices: AnyCancellable?
    /// The live games that started while this window was open, until it
    /// shows them. A constant, so its changes never publish through this
    /// service.
    let startedGamesRecorder = StartedGamesRecorder()
    /// This window's warning haptic for another live game's last seconds.
    let lowTimeHapticWatcher = LowTimeHapticWatcher()
    #if DEBUG && MAIN_APP
    /// `--surround-activity-open game-popover`: the Game Detail showing
    /// this game opens its control's popover.
    let debugGameControlPopoverRequests = PassthroughSubject<Int, Never>()
    #endif

    /// The stacks of this window's tabs where SwiftUI's `TabView` draws the
    /// tab bar, as on an iPhone before iOS 27. A constant, so its changes
    /// never publish through this service.
    let swiftUITabStacks = SwiftUITabStacks()

    /// Each tab's own stack, made with the window and kept for its life. A
    /// tab keeps its screens while SwiftUI builds its views again, and starts
    /// over as the window closes (`windowClosed()`). The window reads any
    /// tab's stack whether or not its views exist yet. A constant, so a
    /// path's change never publishes through this service. Sheets, covers and
    /// popovers keep stacks of their own (`presentedStacks`).
    private let tabStacks = Dictionary(uniqueKeysWithValues: RootView.allCases.map {
        ($0, StackRouter(tab: $0))
    })

    /// `tab`'s own stack.
    func stack(for tab: RootView) -> StackRouter {
        guard let stack = tabStacks[tab] else { preconditionFailure("Every tab has a stack") }
        return stack
    }

    #if targetEnvironment(macCatalyst)
    @Published var macStore: MacStorePage?

    var canPresentMacSheet: Bool {
        macStore == nil && main.activity == nil && main.accountSheet == nil
            && !home.showingSupporterTiers && !home.showingNewGameView && !home.showingPreferredSettings && !home.showingSettings
    }

    /// Settings has its own scene and can still start a demo while a
    /// sheet in the requesting window covers its tab stack.
    @MainActor
    var canShowDemoFromSettings: Bool {
        windowRole == .main && canPresentMacSheet && !isClearingTheWindow
            && windowPresentations?.names.isEmpty != false && windowPresentations?.isMoving != true
    }

    func showMacStore(_ page: MacStorePage) {
        guard canPresentMacSheet else { return }
        // In the same turn as the click, bring the sidebar and the
        // navigation bar under the sheet at its final size.
        withTransaction(\.disablesAnimations, true) { macStore = page }
    }

    /// A Mac demo goes on the tab in front. The window still owns its
    /// session, so switching tabs and returning keeps the same board.
    @MainActor
    func updateMacDemoRoute() {
        guard let opening = demoGames.presentation else {
            for stack in tabStacks.values where stack.path.contains(.macDemo) {
                stack.remove(.macDemo)
            }
            return
        }
        guard !returnToMacDemo() else { return }
        stack(for: rootView).presentMacDemo { [weak demoGames, weak opening] in
            MainActor.assumeIsolated { demoGames?.close(opening) }
        }
    }

    /// Settings and Help bring an already-open demo forward without
    /// replacing its trial theme or unsubmitted move.
    @discardableResult
    func returnToMacDemo() -> Bool {
        guard let (tab, stack) = tabStacks.first(where: { $0.value.path.contains(.macDemo) }) else {
            return false
        }
        select(tab)
        stack.returnTo(.macDemo)
        return true
    }
    #endif

    /// The stacks that this window's sheets, covers and popovers brought on
    /// screen, while they live. Their views own them.
    private let presentedStacks = NSHashTable<StackRouter>.weakObjects()

    /// The view `host`, which draws `stack`, came on screen in this window.
    /// Only so does a stack become active, so none that is can be missing
    /// among the window's (`stacks`).
    func hostAppeared(_ host: UUID, of stack: StackRouter, inSelectedTab isSelected: Bool) {
        if stack.tabRoot == nil { presentedStacks.add(stack) }
        stack.hostAppeared(host, inSelectedTab: isSelected)
    }

    /// Every stack of this window: its tabs', and those of what it presents.
    private var stacks: [StackRouter] { tabStacks.values + presentedStacks.allObjects }

    /// Empties Messages' and Profile's stacks as the window's account
    /// changes, and loads again each page whose game has not come
    /// (`attach(_:)`).
    private var accountChanges: AnyCancellable?

    /// Ties the window to its account, once. Messages and Profile show the
    /// signed-in account's screens, so their stacks go back to their roots
    /// as soon as the account changes, before SwiftUI builds those tabs
    /// again for the new one. Messages' views, and Profile's in the UIKit
    /// tab containers, used to own their stacks and went with the account;
    /// Profile's in SwiftUI's `TabView` was emptied by `AccountProfileView`,
    /// which still empties the iPad account sheet's own stack. The same
    /// account set again changes nothing.
    ///
    /// The window's game pages load their games from `ogs`: a page opened
    /// before then loads now, and a new account loads again each page whose
    /// game has not come (`loadPagesAgain()`).
    func attach(_ ogs: OGSService) {
        guard accountChanges == nil else { return }
        gameLoader = .service(ogs)
        friendshipConfirmations = ogs.friendshipConfirmations
        #if MAIN_APP
        // A profile can also make a request with only a game or Settings
        // window open. Decide all copies of the same notice together.
        friendshipNotices = ogs.$friendshipNotice.compactMap { $0 }.sink { [weak self, weak ogs] notice in
            guard let self, let ogs else { return }
            let account = ogs.user?.id
            self.friendshipConfirmations.receive(
                notice,
                announce: { [weak self, weak ogs] in
                    guard let ogs, ogs.user?.id == account else { return }
                    self?.announce($0)
                },
                dismiss: { [weak ogs] in ogs?.dismissFriendshipNotice(id: notice.id) }
            )
        }
        #endif
        loadPagesAgain()
        accountChanges = ogs.$user
            .map { $0?.id }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] accountID in
                guard let self else { return }
                // A profile can open a conversation in Settings or a
                // dedicated game window, with no MainView in that scene.
                self.discardChallengeOpenings()
                self.conversationDrafts.discardDrafts(exceptAccount: accountID)
                for stack in self.stacks { stack.forgetGameEdits() }
                self.stack(for: .privateMessages).reset(preserving: nil)
                self.stack(for: .profile).reset(preserving: nil)
                self.loadPagesAgain()
            }
    }

    /// Where this window's game pages get their games; `attach(_:)` gives it
    /// the window's service, and tests their own.
    var gameLoader = GameLoader.none

    /// Loads the game of the page at `route` of `stack`, which shows loading.
    /// The load is the page's: it ends as the page is replaced or goes
    /// (`StackRouter.keep(_:for:by:)`), whatever the page's views do, and its
    /// answer changes that page alone (`answer(_:for:in:)`). A page has one
    /// load: asked again, this starts none.
    func loadPage(at route: StackRoute, in stack: StackRouter) {
        guard let page = stack.pages[route], case .loading(let gameID) = page.content,
              !stack.hasLoad(for: page.ticket) else { return }
        let ticket = page.ticket
        var answered = false
        let load = gameLoader.fetch(gameID)
            .first()
            .sink { [weak self, weak stack] _ in
                // A game came first, or the load failed.
                guard !answered else { return }
                answered = true
                guard let self, let stack else { return }
                self.onTheMainQueue { self.answer(nil, for: ticket, in: stack) }
            } receiveValue: { [weak self, weak stack] game in
                answered = true
                guard let self, let stack else { return }
                self.onTheMainQueue { self.answer(game, for: ticket, in: stack) }
            }
        stack.keep(load, for: ticket, by: .window)
    }

    /// The person's Try again on the page at `route` of `stack`, whose game
    /// could not be loaded: it shows loading again and loads once more.
    func retryPage(at route: StackRoute, in stack: StackRouter) {
        guard stack.startPageAgain(at: route, by: .window) else { return }
        loadPage(at: route, in: stack)
    }

    /// A new account loads again each page whose game has not come, a sheet's
    /// too: the old account's request cannot finish, and a game it could not
    /// load may be the new one's to see. A page that shows its game keeps it, as
    /// when each page's load was its view's.
    private func loadPagesAgain() {
        for stack in stacks {
            for route in stack.pages.keys where stack.startPageAgain(at: route, by: .window) {
                loadPage(at: route, in: stack)
            }
        }
    }

    /// The one way a load's answer reaches its page: with its game it fills
    /// the page that `ticket` names, without it it fails the page, and it
    /// does nothing else (`StackRouter.fill(_:with:by:)`,
    /// `StackRouter.fail(_:by:)`). Off the Mac it first waits while a
    /// presentation is on its way in or out, as an open waits for the window:
    /// SwiftUI can make the bar items of a game put in place then more than
    /// once (`waitsForTheWindow`).
    private func answer(_ game: Game?, for ticket: LoadTicket, in stack: StackRouter, look: Int = 1) {
        #if !targetEnvironment(macCatalyst)
        let isMoving = MainActor.assumeIsolated { windowPresentations?.isMoving == true }
        if isMoving, look < Self.longestClearing {
            looksAgain { [weak self, weak stack] in
                guard let self, let stack else { return }
                self.answer(game, for: ticket, in: stack, look: look + 1)
            }
            return
        }
        #endif
        // A game that is not the page's, which the service never gives,
        // fails the page as no game does.
        if let game, stack.fill(ticket, with: game, by: .window) { return }
        stack.fail(ticket, by: .window)
    }

    /// Runs `body` now on the main queue, or on it soon from elsewhere.
    private func onTheMainQueue(_ body: @escaping () -> Void) {
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }

    /// Set by the window's root: navigation waits while this window's account
    /// is covered by a moderator superchat.
    var navigationHold: NavigationHold?

    /// An open, whatever asks for it. It runs at once, or is held while the
    /// window is covered or being cleared for it.
    enum Open {
        case route(AppRoute)
        case gameOpen(AppRoute, closesNewGame: Bool, challenge: ChallengeOpening? = nil)
        case activeGame(Game)
        case messagesInbox
    }
    /// The latest link, widget or notification tap this window received,
    /// with its app-wide ticket.
    private(set) var heldTap: (ticket: Int, route: AppRoute)?
    /// This window's latest internal open.
    private(set) var heldInternalNavigation: Open?

    /// What covers this window's screens. Set by the window's root
    /// (`letsOpensClearItsWindow(of:)`); with none, as in most tests, every
    /// open runs at once.
    var windowPresentations: (any WindowPresentations)?
    /// The clearing of the window that is under way, and that an open waits
    /// for.
    private var clearing: UUID?
    /// Nothing may come up by itself meanwhile, such as the review prompt.
    var isClearingTheWindow: Bool { clearing != nil }
    /// Something would not leave the window, and the open that waited runs
    /// all the same.
    private var runsOverTheWindow = false
    /// Puts off the next look at what is left in the window. Tests look when
    /// they like.
    var looksAgain: (@escaping () -> Void) -> Void = {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: $0)
    }
    /// How many looks UIKit gets: ten seconds of the app's own time. While
    /// the app stands still it takes no look, so a slow device gets longer.
    static let longestClearing = 200
    /// How many looks in a row have to find nothing. SwiftUI shows a sheet
    /// that was asked for under another one 50 ms after that one has gone,
    /// and one look, or a second, can fall in between.
    static let emptyLooksInARow = 3
    private static let log = Logger(subsystem: "com.honganhkhoa.Surround", category: "Navigation")

    private func holdsInternal(_ navigation: Open) -> Bool {
        if navigationHold?.isCovered == true {
            heldInternalNavigation = navigation
            return true
        }
        #if targetEnvironment(macCatalyst)
        return false
        #else
        return MainActor.assumeIsolated { waitsForTheWindow(navigation) }
        #endif
    }

    /// Every open comes to the front: it first takes away whatever covers the
    /// window's screens, and runs once nothing is left. Says whether it waits
    /// for that.
    ///
    /// SwiftUI can make the bar items of a game that is pushed while a sheet
    /// or a popover opens or closes more than once, and an earlier set stays,
    /// in no bar. Its copy of the game's control then asks for the control's
    /// popover whenever the bar's own does: UIKit throws as it starts the one
    /// that hangs from a button with no view, or the two popovers close each
    /// other and the window can present nothing more. Seen on every iPhone,
    /// where the control is a bottom bar item; the Mac, where it never is,
    /// runs every open at once.
    @MainActor
    private func waitsForTheWindow(_ navigation: Open) -> Bool {
        // It pushes and pops no screen, so it runs at once, while the window
        // is being cleared: a row of a game's control's popover changes the
        // game as the popover closes.
        let runsAtOnce = changesHomesGameInPlace(navigation)
        if clearing == nil {
            guard !runsOverTheWindow, let windowPresentations, !windowPresentations.names.isEmpty else { return false }
            let id = UUID()
            clearing = id
            clear(windowPresentations, for: id)
            closeDemoGame()
        }
        // The latest open counts. It takes the place of one that waits, and
        // of one still on its way, such as a game being fetched, which could
        // otherwise arrive and be pushed while the window is being cleared.
        heldInternalNavigation = runsAtOnce ? nil : navigation
        if pendingGameOpen != nil { pendingGameOpen = nil }
        return !runsAtOnce
    }

    /// Takes away everything that covers the window's screens, then runs the
    /// open that waited: once nothing is left, or after the longest clearing.
    @MainActor
    private func clear(_ window: any WindowPresentations, for id: UUID, look: Int = 1, dismissals: Int = 0,
                       emptyLooks: Int = 0) {
        // UIKit ignores a dismissal while something is on its way in or out.
        // After three of them something keeps coming up, and the rest go
        // without their animations.
        let dismisses = emptyLooks == 0 && !window.isMoving
        if dismisses { window.dismiss(animated: dismissals < 3) }
        looksAgain { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.clearing == id else { return }
                let left = window.names
                let emptyLooks = left.isEmpty ? emptyLooks + 1 : 0
                guard emptyLooks == Self.emptyLooksInARow || look == Self.longestClearing else {
                    return self.clear(window, for: id, look: look + 1,
                                      dismissals: dismissals + (dismisses ? 1 : 0), emptyLooks: emptyLooks)
                }
                if !left.isEmpty {
                    // Every open that finds it there waits this long, so say
                    // what it is.
                    let names = left.map { $0.prefix(60) }.joined(separator: ", ")
                    Self.log.error("An open ran while the window still presented \(names, privacy: .public)")
                }
                self.clearing = nil
                self.runsOverTheWindow = !left.isEmpty
                self.replayHeldNavigation()
                self.runsOverTheWindow = false
            }
        }
    }

    /// The demo game is the window's, not the screen's that opened it: left
    /// open as that screen goes, another one would present it again, over
    /// what the open shows.
    private func closeDemoGame() {
        MainActor.assumeIsolated { demoGames.close(demoGames.presentation) }
    }

    /// Whether an open only changes the game of the Game Detail that Home's
    /// route already shows, on top of Home's stack. With a profile pushed
    /// over Home's game the same open pops that screen, so it waits like any
    /// other, as it does before Home's stack shows the game at all.
    private func changesHomesGameInPlace(_ navigation: Open) -> Bool {
        guard rootView == .home, stack(for: .home).isOnTop(.homeGame) else { return false }
        switch navigation {
        case .gameOpen(let route, _, _), .route(let route):
            return route.rootView == .home && route.ogsGameID != nil
        case .activeGame:
            return true
        case .messagesInbox:
            return false
        }
    }

    /// The window's cover lowered, or the window has been cleared. The app's
    /// latest tap wins; otherwise this window's latest internal open runs.
    /// Older taps are dropped. What runs waits again while the window is
    /// being cleared.
    func replayHeldNavigation() {
        guard navigationHold?.isCovered != true else { return }   // covered again: keep both
        let tap = heldTap
        let internalNavigation = heldInternalNavigation
        heldTap = nil
        heldInternalNavigation = nil
        if let tap, navigationHold?.isLatest(tap.ticket) == true {
            handle(route: tap.route)
            return
        }
        if let internalNavigation { begin(internalNavigation) }
    }

    /// The window closed, or the system took its scene away until the person
    /// comes back to it, and this service is used again. What it held is
    /// lost, so no later lowering replays it, nor the end of a clearing that
    /// was under way, and each of its stacks starts over, a sheet's too
    /// (`StackRouter.windowClosed()`). UIKit says so
    /// (`UIKitWindowPresentations`), never the window's views: they can
    /// outlive it, and a sheet's did each time (seen on iPadOS 18.6, 26.5
    /// and 27.2).
    func windowClosed() {
        discardChallengeOpenings()
        reportAccountPhase(nil)
        #if targetEnvironment(macCatalyst)
        if macStore != nil { macStore = nil }
        #endif
        heldTap = nil
        heldInternalNavigation = nil
        clearing = nil
        for stack in stacks { stack.windowClosed() }
        // Preferred Settings comes back on its list, not on an empty form.
        if home.preferredSettingsStartsWithNewSetting { home.preferredSettingsStartsWithNewSetting = false }
    }

    /// The user picked a game on a tab. The pick is the latest thing they
    /// asked for, so an open that waits for the window to be cleared, such
    /// as a link tapped as a sheet closed, never runs: of whatever kind, it
    /// would replace the pick a moment later, in its tab or by taking the
    /// window to another. The clearing goes on, and ends with nothing to
    /// run: a sheet that SwiftUI shows late, once the one over it has gone,
    /// goes too. Under a superchat's cover nothing can be picked.
    private func endOpenThatWaits() {
        if clearing != nil { heldInternalNavigation = nil }
    }
    #endif

    /// A visible Game Detail shows a live game that has not ended, whoever
    /// plays it, so this window keeps the display awake.
    var visibleGameDetailShowsLiveGameInPlay: Bool {
        gameDetailNotificationContexts.values.contains(where: \.showsLiveGameInPlay)
    }

    /// This window keeps the display awake in the foreground while the user
    /// has a live game, waits for one to start, or watches one that has not
    /// ended. A finished game stops counting before the service's live list
    /// drops it.
    func keepsDisplayAwake(isActive: Bool, liveGames: [Game], waitingLiveGames: Int) -> Bool {
        isActive && (
            liveGames.contains { $0.gamePhase != .finished && $0.gameData?.outcome == nil }
                || waitingLiveGames > 0
                || visibleGameDetailShowsLiveGameInPlay
        )
    }

    /// Drops a Game Detail's registration, for a Game Detail whose views are
    /// gone.
    func removeGameDetailNotificationContext(_ context: UUID) {
        gameDetailNotificationContexts.removeValue(forKey: context)
    }

    /// The selected tab. Views read it, and choose another through the
    /// window (`select(_:)`, `tabSelection`).
    @Published private(set) var rootView: RootView = .home
    @Published var home = HomeViewParameters()
    @Published var main = MainViewParameters()
    @Published private(set) var pendingGameOpen: PendingGameOpen?
    #if targetEnvironment(macCatalyst)
    @Published var requestsMacSettings = false
    #endif

    static func appURL(rootView: RootView, game: Game? = nil, ogsGameId: Int? = nil) -> URL? {
        AppRoute(
            rootView: rootView,
            ogsGameID: game?.ogsID ?? ogsGameId
        )?.url()
    }

    /// Ends the open under way. With `id`, it ends only that open, and only
    /// while its game has not come: a list asks for that once its fetch has
    /// failed, and another fetch of the same open can have brought the game.
    /// A window that closed and came back can have two: its old list's fetch
    /// goes on, and its new list starts one.
    func clearPendingGameOpen(id: UUID? = nil) {
        guard id == nil || (pendingGameOpen?.id == id && pendingGameOpen?.gameHasCome == false) else { return }
        pendingGameOpen = nil
    }

    #if MAIN_APP || TESTING
    // MARK: Opens

    /// Parses and applies an app URL in one place. Invalid or cross-environment
    /// URLs are ignored without disturbing the current navigation state.
    @discardableResult
    func handle(appURL: URL) -> Bool {
        guard let route = AppRoute(url: appURL) else { return false }
        handleExternal(route)
        return true
    }

    /// A drop, a pasted link or a game picked in the Settings window
    /// must not replace a draft or study in the receiving window.
    enum GameLinkPlacement: Equatable { case current, staged(RootView), inTab, separate }

    @MainActor
    func placement(forGameLink route: AppRoute) -> GameLinkPlacement {
        guard let id = route.ogsGameID else { return .inTab }
        if let gameWindow { return gameWindow == .game(id) ? .current : .separate }
        guard windowRole == .main else { return .separate }
        // Settings can send a pick to a window that is showing a sheet
        // or the local demo. The window itself would reject a drop there.
        guard canUseWindowCommands, demoGames.presentation == nil, pendingGameOpen == nil else {
            return .separate
        }
        let selected = stack(for: rootView)
        if let top = selected.path.last, selected.pages[top]?.gameID == id { return .current }
        if let tab = stagedGameTab(id) { return .staged(tab) }
        if !selected.path.isEmpty || !stack(for: route.rootView).path.isEmpty {
            return .separate
        }
        return .inTab
    }

    /// Notifications and incoming links share the same cover and replay rules.
    func handleExternal(_ route: AppRoute) {
        hasReceivedExternalRoute = true
        if let hold = navigationHold, hold.isCovered {
            heldTap = (hold.nextTicket(), route)
            return
        }
        handle(route: route)
    }

    /// An incoming request always takes precedence over scene restoration,
    /// including one that already selected its tab before the root appeared.
    private(set) var hasReceivedExternalRoute = false

    /// Replaying a scene does not compete for the focus of another
    /// window. A delivered or queued URL/notification wins even on Home.
    @discardableResult
    func restoreMainWindow(_ bookmark: MainWindowBookmark, account: Int?, hasWaitingRoute: Bool) -> Bool {
        guard windowRole == .main, rootView == .home, stack(for: .home).path.isEmpty,
              !hasReceivedExternalRoute, !hasWaitingRoute, pendingGameOpen == nil, heldTap == nil,
              let route = bookmark.route(for: account) else { return false }
        if let id = route.ogsGameID {
            guard id > 0 else { return false }
            requestGameOpen(route)
        } else {
            select(route.rootView)
        }
        return true
    }

    /// Capture the particular page as well as the game. A switch to a
    /// different game can reuse Home's route while a scene is opening.
    @MainActor
    func moveCompletion(for game: Game, on stack: StackRouter, route: StackRoute?) -> (() -> Void)? {
        guard gameWindow == nil, let route, stack.isOnTop(route),
              let page = stack.pages[route], page.game === game else { return nil }
        let ticket = page.ticket
        let tab = rootView
        return { [weak self, weak stack, weak game] in
            guard let self, let stack, let game, self.rootView == tab, stack.isActive,
                  stack.isOnTop(route), stack.pages[route]?.ticket == ticket,
                  stack.pages[route]?.game === game else { return }
            stack.remove(route)
        }
    }

    /// A link's, a notification's or a widget's route. Every tab goes back
    /// to its root, or, for a game, every tab but the game's. That tab
    /// returns to the game it shows, if it shows one, and the new game takes
    /// the place of its screens once it is there
    /// (`startGameOpen(_:in:clearsItsTab:)`, `finishGameOpen(_:with:)`). A
    /// game that has to be fetched first takes away the screens over the
    /// tab's list, all but the tab's own game (`StackRouter.clearTab(for:)`).
    func handle(route: AppRoute) {
        begin(.route(route))
    }

    // One window can accept different games in parallel. Order them by
    // the player's choices. A failed request or a decline opens nothing
    // and leaves an earlier successful request eligible.
    private var challengeSequence: UInt64 = 0
    private var earliestChallengeToOpen: UInt64 = 0

    private func discardChallengeOpenings() {
        earliestChallengeToOpen = challengeSequence + 1
    }

    /// Capture the initiating window before sending Accept or Start. If the
    /// player has since opened another form or is working on a different
    /// game, the new board stays available on Home.
    func openerForChallenge(closesNewGame: Bool) -> (Int) -> Void {
        challengeSequence += 1
        let origin = ChallengeOpening(
            sequence: challengeSequence, newGame: home.newGamePresentation, activity: main.activity?.id
        )
        return { [weak self] id in
            guard let route = AppRoute(rootView: .home, ogsGameID: id) else { return }
            self?.begin(.gameOpen(route, closesNewGame: closesNewGame, challenge: origin))
        }
    }

    private func canOpenChallenge(_ origin: ChallengeOpening) -> Bool {
        guard origin.sequence >= earliestChallengeToOpen,
              home.newGamePresentation == nil || home.newGamePresentation == origin.newGame,
              main.activity == nil || main.activity?.id == origin.activity,
              !home.showingSupporterTiers, !home.showingPreferredSettings, !home.showingSettings,
              main.accountSheet == nil,
              MainActor.assumeIsolated({ demoGames.presentation == nil }) else { return false }
        #if targetEnvironment(macCatalyst)
        guard macStore == nil else { return false }
        #endif
        let stack = stack(for: .home)
        return !stack.hasChallengeDraft && !stack.hasStagedStone && !stack.hasStudy()
    }

    /// Opens a game, as Activity's rows and Accept do, and leaves every other
    /// tab's stack as it is. The open's own tab returns to the game it shows,
    /// if it shows one, and keeps its other screens until the game is there
    /// (`finishGameOpen(_:with:)`). On an iPhone or an iPad whatever covers
    /// the window has gone by then. The Mac takes nothing away, so there
    /// `closesNewGame` says whether New game closes with the open.
    func requestGameOpen(_ route: AppRoute, closesNewGame: Bool = false) {
        begin(.gameOpen(route, closesNewGame: closesNewGame))
    }

    /// Shows `game` on Home's route with the picker of the user's games, as
    /// the in-game control and Activity's live games do: the window's
    /// sheets, New game and the Activity list close, and every other tab
    /// goes back to its root. Waits while the window is covered.
    func goToActiveGame(game: Game) {
        begin(.activeGame(game))
    }

    /// Shows Messages' inbox, for Activity's All messages. The window's
    /// sheets, New game and the Activity list close, and every tab's stack
    /// pops, Messages' own too, so the inbox is on top; Home keeps its game,
    /// as it does when a game opens there. Waits while the window is covered.
    func openMessagesInbox() {
        begin(.messagesInbox)
    }

    /// Every open goes through here: it waits while the window is covered or
    /// being cleared for it (`holdsInternal(_:)`), and otherwise runs now.
    private func begin(_ open: Open) {
        if case .gameOpen(_, _, let origin?) = open {
            // Check before clearing UIKit sheets and again on replay.
            guard canOpenChallenge(origin) else { return }
            if let pendingGameOpen {
                // Only a newer accepted game can replace another acceptance
                // that is still loading. A link or a direct pick takes priority.
                guard let previous = pendingGameOpen.challenge,
                      previous.sequence < origin.sequence else { return }
            }
            earliestChallengeToOpen = origin.sequence
        } else {
            discardChallengeOpenings()
        }
        if holdsInternal(open) { return }
        run(open)
    }

    /// Runs `open` in this turn: it closes what it closes, selects its tab,
    /// writes its tab's stack, and sends the stacks `tabsAnOpenResets(_:)`
    /// names back, to their roots or to the game they keep. Each stack's
    /// path changes once at most in this turn. A game opened by its number
    /// comes in a later one: its tab's list finds or fetches it, and
    /// `finishGameOpen(_:with:)` puts it in place of the tab's screens.
    private func run(_ open: Open) {
        switch open {
        case .route(let route):
            #if targetEnvironment(macCatalyst)
            // Settings has its own window and Catalyst owns the About panel.
            // A link to either leaves this window's game and stacks in place.
            if route.rootView == .settings {
                requestsMacSettings = true
                return
            }
            if route.rootView == .about { return }
            #endif
            closeTrackedPresentations()
            pendingGameOpen = nil
            if let gameID = route.ogsGameID {
                startGameOpen(gameID, in: route.rootView, clearsItsTab: true)
            } else {
                select(route.rootView)
            }
        case .gameOpen(let route, let closesNewGame, let origin):
            guard let gameID = route.ogsGameID else { return }
            // The game opens in the window, so the Activity list over it goes
            // with the open, and waited with it while the window was covered.
            if main.activity != nil { main.activity = nil }
            closeDemoGame()
            if closesNewGame { home.showingNewGameView = false }
            startGameOpen(gameID, in: route.rootView, clearsItsTab: false, challenge: origin)
        case .activeGame(let game):
            closeTrackedPresentations()
            pendingGameOpen = nil
            select(.home)
            stack(for: .home).put(.shown(game), showsCarousel: true, at: .homeGame, .alone, by: .window)
        case .messagesInbox:
            closeTrackedPresentations()
            pendingGameOpen = nil
            select(.privateMessages)
            stack(for: .privateMessages).reset(preserving: nil)
        }
        for (tab, keepsGame) in tabsAnOpenResets(open) {
            stack(for: tab).reset(preserving: keepsGame ? Self.gameRoute(of: tab) : nil)
        }
        #if targetEnvironment(macCatalyst)
        if macStore != nil { macStore = nil }
        // A direct game open need not reset other stacks. Remove a demo
        // left there after applying all the normal one-write path changes.
        MainActor.assumeIsolated {
            if demoGames.presentation == nil { updateMacDemoRoute() }
        }
        #endif
    }

    /// An open's game is on its way to `tab`: the tab is selected, its stack
    /// returns to the game it shows, if it shows one, and the tab's list
    /// shows the game once it is there (`finishGameOpen(_:with:)`). With
    /// `clearsItsTab`, as for a link, the screens over the tab's list go too
    /// if the game has to be fetched (`StackRouter.clearTab(for:)`).
    private func startGameOpen(_ gameID: Int, in tab: RootView, clearsItsTab: Bool,
                               challenge: ChallengeOpening? = nil) {
        select(tab)
        if let route = Self.gameRoute(of: tab) { stack(for: tab).returnTo(route) }
        var open = PendingGameOpen(rootView: tab, ogsGameID: gameID, clearsItsTab: clearsItsTab)
        open.challenge = challenge
        pendingGameOpen = open
    }

    /// The other tabs an open sends back to their roots, and whether each
    /// keeps the game it shows. A link, a notification and a widget send
    /// every tab but the game's, or every tab for no game; so do the
    /// in-game control's and Activity's live games, and All messages, for
    /// which Home keeps its game, as when a game opens there. Activity's
    /// rows and Accept send none.
    private func tabsAnOpenResets(_ open: Open) -> [(tab: RootView, keepsGame: Bool)] {
        switch open {
        case .gameOpen:
            return []
        case .route(let route):
            return RootView.allCases
                .filter { route.ogsGameID == nil || $0 != route.rootView }
                .map { ($0, false) }
        case .activeGame:
            return RootView.allCases.filter { $0 != .home }.map { ($0, false) }
        case .messagesInbox:
            return RootView.allCases.filter { $0 != .privateMessages }.map { ($0, $0 == .home) }
        }
    }

    /// The route of `tab`'s own list's game: Home's and Public games'.
    private static func gameRoute(of tab: RootView) -> StackRoute? {
        switch tab {
        case .home: .homeGame
        case .publicGames: .publicGame
        default: nil
        }
    }

    /// The presentations an open closes besides. Off the Mac UIKit has
    /// usually taken them away by now, or is doing so for an open that only
    /// changes Home's game, and this keeps their state in step. The demo
    /// game goes too.
    private func closeTrackedPresentations() {
        main.activity = nil
        closeDemoGame()
        main.accountSheet = nil
        home.showingSupporterTiers = false
        home.showingNewGameView = false
        home.showingPreferredSettings = false
        home.showingSettings = false
    }

    /// Selects `tab`: the one way to choose the window's tab, for the person
    /// and for every open. Nothing is published when it is selected already.
    func select(_ tab: RootView) {
        if rootView != tab { rootView = tab }
    }

    /// A turn shortcut can replace Home's game even from another tab.
    var hasStagedHomeStone: Bool { stack(for: .home).hasStagedStone }

    /// Cycling replaces Home's stack, including the local demo or a
    /// challenge under an opponent picker. Other tabs keep their work.
    var offersTurnCycle: Bool {
        let home = stack(for: .home)
        #if targetEnvironment(macCatalyst)
        guard !home.path.contains(.macDemo) else { return false }
        #endif
        // The player can leave the study in front of them. Never
        // discard one under a profile or on a different tab.
        let visible = rootView == .home ? home.path.last : nil
        return gameWindow == nil && !home.hasChallengeDraft && !home.hasStudy(excluding: visible)
    }

    /// Keep the toolbar slot visible but disabled while staging a stone.
    var canCycleTurns: Bool { offersTurnCycle && !hasStagedHomeStone }

    /// Like a click on Home or a switch from the game picker. Leave
    /// unrelated tabs alone, including the conversation under a profile.
    func visitTurn(_ game: Game) {
        guard canCycleTurns else { return }
        let home = stack(for: .home)
        select(.home)
        if home.isOnTop(.homeGame) {
            switchHomesGame(to: game, in: home)
        } else {
            showHomeGame(game, in: home)
        }
    }

    func chooseWindowDestination(_ tab: RootView) {
        if tab == .profile, Self.usesIPadAccountSheets {
            main.accountSheet = .profile
        } else {
            select(tab)
        }
    }

    /// A menu can remain open while a link selects another tab or pushes a
    /// new screen. Back belongs only to the destination that offered it.
    func goBack(from route: StackRoute, in tab: RootView, gameStack: StackRouter? = nil) {
        guard rootView == tab else { return }
        let stack: StackRouter
        if gameWindow != nil {
            guard let gameStack, gameStack.isActive, presentedStacks.contains(gameStack) else { return }
            stack = gameStack
        } else {
            stack = self.stack(for: tab)
        }
        guard stack.isOnTop(route) else { return }
        stack.remove(route)
    }

    #if MAIN_APP
    @MainActor var windowCommandHost: some ViewModifier {
        WindowCommandHost(stack: stack(for: rootView))
    }
    #endif

    /// The selected tab, for the tab bar, the sidebar and the menu, which
    /// show it and choose it (`select(_:)`).
    var tabSelection: Binding<RootView> {
        Binding { self.rootView } set: { self.select($0) }
    }

    /// The game an open was on its way to show has come: it shows in the
    /// open's tab in place of every screen there, and the open ends, unless
    /// something took its place meanwhile. Unlike a pick it leaves an open
    /// that waits, such as one held under a superchat's cover: that one came
    /// later, and runs in its turn.
    ///
    /// A tab that is being left takes no game until its screens have gone. As
    /// a page that is pushed there comes into the window, UIKit lays out its
    /// bar, and SwiftUI can update the page for that without the stack's
    /// environment: the app then ends at the first `@EnvironmentObject` that
    /// the page reads (`EnvironmentObject.error()`). Seen on iOS 18.6 and
    /// 26.5; why the environment is gone isn't known. The wait also ends once
    /// the person chooses the tab again, and after ten seconds.
    func finishGameOpen(_ request: PendingGameOpen, with game: Game, look: Int = 1) {
        guard pendingGameOpen?.id == request.id else { return }
        if let origin = request.challenge, !canOpenChallenge(origin) {
            pendingGameOpen = nil
            return
        }
        let isLeaving = rootView != request.rootView && stack(for: request.rootView).isOnScreen
        if isLeaving, look < Self.longestClearing {
            if pendingGameOpen?.gameHasCome == false { pendingGameOpen?.gameHasCome = true }
            return looksAgain { [weak self] in self?.finishGameOpen(request, with: game, look: look + 1) }
        }
        pendingGameOpen = nil
        guard let route = Self.gameRoute(of: request.rootView) else { return }
        // Home offers the picker of the user's games for a game still on.
        // Public games' game keeps Game Detail's default, though its route
        // has no picker (`GameControlSwitch`).
        let showsCarousel = request.rootView != .home || game.gamePhase != .finished
        stack(for: request.rootView).put(.shown(game), showsCarousel: showsCarousel, at: route, .alone, by: .window)
    }

    /// The open whose game `tab`'s list has to find or fetch, until the game
    /// has come. The lists follow this and not `pendingGameOpen`, which goes
    /// on while the game waits for its tab to go: the person can be back just
    /// before the window looks again, and the list, appearing again, would
    /// fetch the game a second time.
    func gameOpenToFetch(in tab: RootView) -> PendingGameOpen? {
        guard let open = pendingGameOpen, open.rootView == tab, !open.gameHasCome else { return nil }
        return open
    }

    // MARK: The person's own picks

    /// The user picked a game on `rootView`'s tab: in one of the window's
    /// lists, on a profile pushed on the tab's own stack, or with the control
    /// of Home's game. The pick takes the place of an open still on its way
    /// to that tab, such as a link's game being fetched, which would replace
    /// the pick when it arrived, and of an open that waits for the window to
    /// be cleared. An accepted invitation yields to a later pick on any
    /// tab. Other opens on their way to another tab can finish there
    /// without switching tabs. A game picked on a stack in a sheet
    /// or a popover, as on a profile there, is not one: it goes with its
    /// presentation as the window is cleared, and the open still runs. The
    /// popover of the control of Home's game is not such a stack: its picker
    /// and its live rows change Home's game in place, a pick on Home.
    func gameIsPicked(on rootView: RootView) {
        // An invitation from before this pick must not switch back to Home.
        discardChallengeOpenings()
        endOpenThatWaits()
        if pendingGameOpen?.rootView == rootView { pendingGameOpen = nil }
    }

    /// The person picked a game on `stack`: puts a page that shows `content`
    /// at `route`, as `placement` says, at once, whatever covers the window.
    /// A page that shows loading loads (`loadPage(at:in:)`). On a tab's own
    /// stack it is a pick on that tab (`gameIsPicked(on:)`); a stack of its
    /// own, as a sheet's or a preview's, shows it all the same.
    private func pick(_ content: GamePage.Content, at route: StackRoute, in stack: StackRouter,
                      showsCarousel: Bool, _ placement: StackRouter.Placement) {
        if let tab = stack.tabRoot { gameIsPicked(on: tab) }
        stack.put(content, showsCarousel: showsCarousel, at: route, placement, by: .window)
        loadPage(at: route, in: stack)
    }

    /// Shows a game the user picks on Home, in place of every screen of
    /// Home's stack, or of `stack`, Home's own where Home is drawn.
    func showHomeGame(_ game: Game, showsCarousel: Bool = true, in stack: StackRouter? = nil) {
        pick(.shown(game), at: .homeGame, in: stack ?? self.stack(for: .home), showsCarousel: showsCarousel, .alone)
    }

    /// Shows a game the user picks in Public games.
    func showPublicGame(_ game: Game, in stack: StackRouter? = nil) {
        pick(.shown(game), at: .publicGame, in: stack ?? self.stack(for: .publicGames), showsCarousel: true, .alone)
    }

    /// Shows a game the user picks in their own Game history, which is
    /// Home's: over Game history, so Back returns to it.
    func showHistoryGame(_ game: Game, in stack: StackRouter? = nil) {
        pick(.shown(game), at: .historyGame, in: stack ?? self.stack(for: .home), showsCarousel: false, .onTop)
    }

    /// Shows a game the user picks on a profile, in a player's games or in a
    /// biography: over the screens of `stack`, so Back returns to them.
    /// `game` is the app's own copy. Without one its page shows loading, and
    /// the window loads the game.
    func showProfileGame(_ gameID: Int, atHand game: Game?, in stack: StackRouter) {
        pick(game.map { .shown($0) } ?? .loading(gameID: gameID), at: .game(gameID), in: stack,
             showsCarousel: false, .onTop)
    }

    /// The in-game control of Home's game switches it in place, a pick on
    /// Home: the page of Home's route changes, and no screen is pushed or
    /// popped. Where Home's route is not on top of `stack`, or of Home's
    /// own, nothing changes, and no open ends.
    func switchHomesGame(to game: Game, in stack: StackRouter? = nil) {
        let stack = stack ?? self.stack(for: .home)
        guard stack.isOnTop(.homeGame) else { return }
        pick(.shown(game), at: .homeGame, in: stack, showsCarousel: stack.pages[.homeGame]?.showsCarousel ?? true,
             .inPlace)
    }

    // MARK: What views read

    /// The game Home's route shows, by its id, as it changes: Home's game
    /// counts as shown for the started games' recorder. Made once, as each
    /// publisher a view hands SwiftUI anew is subscribed to anew.
    private(set) lazy var homesGameIDs: AnyPublisher<Int?, Never> = stack(for: .home).$pages
        .map { $0[.homeGame]?.gameID }
        .removeDuplicates()
        .eraseToAnyPublisher()

    /// Whether Home's game or Game history covers Home's list.
    var homesListIsCovered: Bool {
        Self.coversHomesList(stack(for: .home).path)
    }

    /// `homesListIsCovered`, as it changes. A view that observes the window
    /// does not hear its stacks change. Made once, as each publisher a view
    /// hands SwiftUI anew is subscribed to anew.
    private(set) lazy var homesListCoverage: AnyPublisher<Bool, Never> = stack(for: .home).$path
        .map(Self.coversHomesList)
        .removeDuplicates()
        .eraseToAnyPublisher()

    private static func coversHomesList(_ path: [StackRoute]) -> Bool {
        path.contains(.homeGame) || path.contains(.gameHistory)
    }
    #endif
}

enum RootView: String, CaseIterable, Identifiable {
    var id: String { self.rawValue }

    fileprivate var supportsGameRoute: Bool {
        switch self {
        case .home, .publicGames:
            return true
        default:
            return false
        }
    }
    
    case home
    case publicGames
    case privateMessages
    case profile
    case settings
    case about
    case browser
    case forums
    
    var systemImage: String {
        switch self {
        case .home:
            return "house"
        case .publicGames:
            return "person.2"
        case .privateMessages:
            return "message"
        case .profile:
            return "person.crop.circle"
        case .settings:
            return "gearshape.2"
        case .about:
            return "info.circle"
        case .browser:
            return "safari"
        case .forums:
            return "bubble.left.and.bubble.right"
        }
    }
    
    var title: String {
        switch self {
        case .home:
            return String(localized: "Home", comment: "in navigation menu")
        case .publicGames:
            return String(localized: "Public games", comment: "in navigation menu")
        case .privateMessages:
            return String(localized: "Messages", comment: "in navigation menu")
        case .profile:
            return String(localized: "Profile", comment: "in navigation menu")
        case .settings:
            return String(localized: "Settings", comment: "in navigation menu")
        case .about:
            return String(localized: "About & Support", comment: "in navigation menu")
        case .browser:
            return String(localized: "Web version", comment: "in navigation menu")
        case .forums:
            return String(localized: "Forums", comment: "in navigation menu")
        }
    }
    
    var label: some View {
        Label(self.title, systemImage: self.systemImage)
    }
    
    #if MAIN_APP
    func menuButton(currentView: Binding<RootView>) -> some View {
        Button(action: {
            if self == .forums {
                SystemPlatformServices.shared.open(URL(string: "https://forums.online-go.com/")!)
            } else {
                currentView.wrappedValue = self
            }
        }) {
            self.label
        }
    }
    
    /// This tab's stack and screens in `navigation`'s window, whose stack
    /// it is (`NavigationService.stack(for:)`).
    @ViewBuilder
    func navigationView(in navigation: NavigationService) -> some View {
        if self == .privateMessages {
            // Messages lays its columns out around its stack, which it
            // draws itself.
            view(in: navigation)
        } else {
            TabStack(self, in: navigation) { view(in: navigation) }
        }
    }

    @ViewBuilder
    private func view(in navigation: NavigationService) -> some View {
        switch self {
        case .home:
            HomeView()
        case .publicGames:
            PublicGamesList()
        case .privateMessages:
            PrivateMessagesView(stack: navigation.stack(for: .privateMessages))
        case .profile:
            AccountProfileView()
        case .settings:
            SettingsView()
        case .about:
            AboutView()
        case .browser:
            #if DEBUG
            if SurroundUITestContract.isEnabled {
                VStack(spacing: 12) {
                    Image(systemName: "safari")
                        .font(.largeTitle)
                    Text("Web version")
                        .font(.headline)
                    Text(verbatim: "The web view is unavailable in offline UI tests.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenBrowser)
                .navigationTitle("Web version")
            } else {
                OGSBrowserView(initialURL: URL(string: "\(OGSService.ogsRoot)/overview")!)
            }
            #else
            OGSBrowserView(initialURL: URL(string: "\(OGSService.ogsRoot)/overview")!)
            #endif
        case .forums:
            OGSBrowserView(initialURL: URL(string: "https://forums.online-go.com/")!)
        }
    }

    func navigationLink(currentView: Binding<RootView?>) -> some View {
        Button(action: {
            if self == .forums {
                SystemPlatformServices.shared.open(URL(string: "https://forums.online-go.com/")!)
            } else {
                currentView.wrappedValue = self
            }
        }) {
            if currentView.wrappedValue == self {
                HStack {
                    self.label
                    Spacer()
                    Image(systemName: "checkmark")
                }
                .font(Font.body.bold())
            } else {
                self.label
            }
        }

        // Using the NavigationLink like below (seen in many SwiftUI examples) breaks so many things on iPad
        // (One example: https://stackoverflow.com/questions/62761404/create-a-swiftui-sidebar).
//        NavigationLink(
//            destination: self.view,
//            tag: self,
//            selection: currentView) {self.label}
    }
    #endif
}

#if MAIN_APP
struct RootViewSwitchingMenu: ViewModifier {
    var isEnabled = true
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @EnvironmentObject var nav: NavigationService
    @EnvironmentObject var ogs: OGSService
    @Environment(\.openPlayerProfile) private var openPlayerProfile

    func body(content: Content) -> some View {
        var compactSizeClass = false
        #if os(iOS)
        compactSizeClass = horizontalSizeClass == .compact
        #endif
        
        return content.toolbar {
            if isEnabled {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Section {
                            RootView.home.menuButton(currentView: nav.tabSelection)
                            RootView.publicGames.menuButton(currentView: nav.tabSelection)
                            if ogs.isLoggedIn {
                                RootView.privateMessages.menuButton(currentView: nav.tabSelection)
                                Button {
                                    if let user = ogs.user { openPlayerProfile?(user) }
                                } label: {
                                    RootView.profile.label
                                }
                            }
                        }
                        #if !targetEnvironment(macCatalyst)
                        Section {
                            RootView.settings.menuButton(currentView: nav.tabSelection)
                            RootView.about.menuButton(currentView: nav.tabSelection)
                        }
                        #endif
                        Section {
                            RootView.browser.menuButton(currentView: nav.tabSelection)
                            RootView.forums.menuButton(currentView: nav.tabSelection)
                        }
                    }
                    label: {
                        Label("Navigation", systemImage: nav.rootView.systemImage)
                            .font(.title2)
                            .padding(10)
                            .offset(x: -8)
                            .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .disabled(!compactSizeClass)
                    .opacity(compactSizeClass ? 1 : 0)
                }
            }
        }
    }
}
#endif

#if MAIN_APP || TESTING
extension NavigationService {
    /// Opens this window's Activity list for a tapped opener: a sheet or a
    /// popover by where the window is, decided now and kept until the list
    /// closes. `anchor` is the opener's frame in the window's global space.
    func openActivity(
        source: ActivityRequest.Source,
        focus: ActivityRequest.Focus = .top,
        anchor: CGRect = .zero,
        horizontalSizeClass: UserInterfaceSizeClass?
    ) {
        let place = activityPlaces.place(in: rootView)
        let style = ActivityPresentationStyle.style(
            horizontalSizeClass: horizontalSizeClass == .regular ? .regular : .compact,
            place: place
        )
        main.activity = ActivityRequest(source: source, focus: focus, style: style, anchor: anchor, place: place)
    }

    /// The opener of this window's Activity popover moved while it stays on
    /// screen, as on rotation, so the popover follows it. Game Detail
    /// manages its own anchor inside the game.
    func moveActivityAnchor(to anchor: CGRect, from source: ActivityRequest.Source) {
        guard var request = main.activity, request.style == .popover, request.source == source,
              source != .gameControl, request.anchor != anchor else { return }
        request.anchor = anchor
        main.activity = request
    }

    /// Closes this window's Activity popover where `source` opened it, as
    /// its opener leaves: the iPad sidebar's Now section, as the sidebar
    /// hides or the window's size class changes, would otherwise leave it
    /// pointing at nothing. A sheet, or a list another opener opened, stays.
    func closeActivityPopover(openedFrom source: ActivityRequest.Source) {
        guard let request = main.activity, request.style == .popover, request.source == source else { return }
        main.activity = nil
    }

    /// The Mac's Activity command, for this window: Activity as the Now
    /// section's All activity opens it, anchored there while the section
    /// shows it. With no section, as when nothing waits, a sheet; but over a
    /// game, where the list is always the game's popover, one that hangs
    /// from `top`.
    /// - Parameter allActivity: All activity's frame in the window's global
    ///   space; nil while the section doesn't show it.
    func openActivityFromMenuCommand(allActivity: CGRect?, top: CGRect) {
        openActivity(source: .menuCommand, anchor: allActivity ?? top,
                     horizontalSizeClass: allActivity == nil ? .compact : .regular)
    }

    /// Opens a game from Activity on Home's route: a live Accept, the
    /// correspondence row, Open game, and a game opened from a profile the
    /// list pushed.
    func openGame(_ gameID: Int, closesNewGame: Bool) {
        guard let route = AppRoute(rootView: .home, ogsGameID: gameID) else { return }
        requestGameOpen(route, closesNewGame: closesNewGame)
    }
}

/// Who speaks a friendship action confirmed for the shared account. A Messages
/// request row the user acted on shows the result in its place; when
/// VoiceOver was on that row's controls, the row moves focus to the result
/// and claims the notice as it arrives. Otherwise the window speaks it,
/// once, a main-queue turn after it arrives, so a claim made as the notice
/// arrived counts whichever saw it first. Then the notice is dismissed.
/// Main thread by convention, like its owner.
final class FriendshipConfirmations {
    private let scheduler: OGSWebsocketScheduling
    /// Notices whose turn hasn't come, so one delivered twice is decided once.
    private var waitingIDs: Set<UUID> = []
    private var claimedIDs: Set<UUID> = []

    init(scheduler: OGSWebsocketScheduling = OGSMainQueueWebsocketScheduler.shared) {
        self.scheduler = scheduler
    }

    /// A request row moved VoiceOver focus to the result this notice
    /// confirms, so the window stays silent.
    func claim(_ noticeID: UUID) {
        claimedIDs.insert(noticeID)
    }

    /// Speaks `notice` through `announce` a turn later, unless a row claimed
    /// it by then, and then calls `dismiss`.
    func receive(
        _ notice: OGSFriendshipNotice,
        announce: @escaping (AppAnnouncement) -> Void,
        dismiss: @escaping () -> Void
    ) {
        guard waitingIDs.insert(notice.id).inserted else { return }
        scheduler.async { [weak self] in
            guard let self else { return }
            waitingIDs.remove(notice.id)
            let claimed = claimedIDs.remove(notice.id) != nil
            // Every notice still to be decided is waiting, so older claims
            // can't silence anything.
            if waitingIDs.isEmpty {
                claimedIDs.removeAll()
            }
            if !claimed {
                announce(AppAnnouncement(.friendshipResult(notice.id), audience: .anyWindow,
                                         speech: notice.action.confirmation(with: notice.user)))
            }
            dismiss()
        }
    }
}

extension OGSFriendshipAction {
    /// What a confirmed action says: in the Messages request row the user
    /// acted on, and spoken when no row shows it.
    func confirmation(with player: OGSUser) -> String {
        switch self {
        case .send:
            String(localized: "Sent friend request")
        case .accept:
            String(
                localized: "You and \(player.username) are friends",
                comment: "Messages: the result of accepting a friend request, in place of the request and spoken. The placeholder is the other player’s username."
            )
        case .reject(notifyRequestor: true):
            String(
                localized: "Rejected. \(player.username) was told.",
                comment: "Messages: the result of rejecting a friend request and letting its sender know, in place of the request and spoken. The placeholder is the sender’s username."
            )
        case .reject(notifyRequestor: false):
            String(
                localized: "Rejected quietly.",
                comment: "Messages: the result of rejecting a friend request without letting its sender know, in place of the request and spoken."
            )
        case .remove:
            String(localized: "Removed friend")
        }
    }
}
#endif

#if MAIN_APP || TESTING
/// What a window presents over its screens: sheets, popovers, covers, alerts,
/// dialogs, menus, and the system's own, such as the share sheet.
@MainActor
protocol WindowPresentations: AnyObject {
    /// The classes of what there is, the outermost first.
    var names: [String] { get }
    /// Whether any of it is still on its way in or out.
    var isMoving: Bool { get }
    /// Asks for all of it to go.
    func dismiss(animated: Bool)
}
#endif

#if MAIN_APP
/// What a window's Activity results ask of it. Announcing is
/// AppAnnouncer+System.swift's `announce(_:)`, so this is app-only.
extension NavigationService: ActivityNavigating {
    /// Closes the window's Activity list, for the list's own rows.
    func closeActivity() {
        onCloseActivity?()
    }
}

extension View {
    /// Hands the window's navigation to the content of a sheet, a popover or
    /// a cover with an `AppNavigationStack` at its root. On the Mac such
    /// content is built once before its presenter's environment reaches it,
    /// when the window's root or a screen inside another sheet, cover or
    /// popover presents it. The stack reads the window's navigation in that
    /// first build, and the app stops if it is not there.
    func takesNavigation(of window: NavigationService) -> some View {
        environmentObject(window)
    }

    /// Lets this window's opens take away what covers its screens
    /// (`NavigationService.windowPresentations`). For the window's root.
    func letsOpensClearItsWindow(of navigation: NavigationService) -> some View {
        background(WindowReader(navigation: navigation)
            .frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

/// UIKit's own list of what a window presents, from the window's root up. The
/// app keeps none: SwiftUI clears the flag of whatever UIKit takes away, as it
/// does when a person swipes a sheet down. It says when the window has closed
/// too.
@MainActor
final class UIKitWindowPresentations: WindowPresentations {
    private(set) weak var window: UIWindow?
    private var closing: AnyCancellable?

    /// `closed` runs once, as UIKit disconnects the window's scene.
    init(window: UIWindow, closed: @escaping () -> Void) {
        self.window = window
        guard let session = window.windowScene?.session.persistentIdentifier else { return }
        closing = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)
            .first { ($0.object as? UIScene)?.session.persistentIdentifier == session }
            .sink { _ in closed() }
    }

    private var presented: [UIViewController] {
        guard let root = window?.rootViewController else { return [] }
        return Array(sequence(first: root, next: \.presentedViewController).dropFirst())
    }

    var names: [String] { presented.map { "\(type(of: $0))" } }
    var isMoving: Bool { presented.contains { $0.isBeingPresented || $0.isBeingDismissed } }

    func dismiss(animated: Bool) {
        window?.rootViewController?.dismiss(animated: animated)
    }
}

/// A view of no size that hands the navigation its window as it comes into
/// it, and never later: it can outlive the window, and another may have come
/// in its place.
private struct WindowReader: UIViewRepresentable {
    let navigation: NavigationService

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.navigation = navigation
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {}

    final class Probe: UIView {
        weak var navigation: NavigationService?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, let navigation,
                  (navigation.windowPresentations as? UIKitWindowPresentations)?.window !== window else { return }
            let owner = UUID()
            let id = navigation.announcerWindow
            let coordinator = AppWindowCoordinator.shared
            coordinator.connect(navigation, owner: owner, window: window)
            navigation.windowPresentations = UIKitWindowPresentations(window: window) {
                coordinator.disconnect(id, owner: owner)
            }
        }
    }
}
#endif
