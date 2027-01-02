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
    var isLiveMatch = false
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
    /// The tab whose own stack shows it, nil in a sheet, a cover or a
    /// popover. A tab keeps its views for a moment after it was left, and a
    /// Game Detail can still appear there.
    var tab: RootView?
}

extension GameDetailNotificationContext {
    init(showing game: Game, in tab: RootView? = nil) {
        let timeControl = game.gameData?.timeControl
        // Like the service's live list, a game without a speed tag counts
        // by its clock.
        let speed = timeControl?.speed ?? timeControl?.inferredSpeed(
            boardWidth: game.width, boardHeight: game.height)
        let ended = game.gamePhase == .finished
            || !(game.gameData?.outcome?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let inPlay = speed?.isRealtime == true && !ended
        self.init(ownLiveGame: inPlay && game.isUserPlaying ? game.ID : nil, showsLiveGameInPlay: inPlay, tab: tab)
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

#if MAIN_APP || TESTING
/// Where a window's game pages get their games.
struct GameLoader {
    /// The app's own copy of a game, if it has one to show: such a game is
    /// not fetched (`NavigationService.content(for:)`).
    var atHand: (_ gameID: Int) -> Game?
    /// The game's REST detail, for a game the app has no copy of: one game,
    /// or an error. The publisher answers on the main queue, as the
    /// service's requests do, and ending its subscription ends the request.
    var fetch: (_ gameID: Int) -> AnyPublisher<Game, Error>

    /// The account's service. A page load does not keep it alive.
    static func service(_ ogs: OGSService) -> GameLoader {
        GameLoader { [weak ogs] gameID in
            ogs?.gameAtHand(gameID: gameID)
        } fetch: { [weak ogs] gameID in
            guard let ogs else { return Empty().eraseToAnyPublisher() }
            #if DEBUG && MAIN_APP
            if SurroundUITestContract.holdsGameFetches { return ogs.heldFetchForUITests(gameID: gameID) }
            #endif
            return ogs.getGameDetail(gameID: gameID)
        }
    }

    /// Has no game and never answers: a page opened before the window has
    /// its service loads until `NavigationService.attach(_:)` gives it one.
    static let none = GameLoader { _ in nil } fetch: { _ in
        Empty(completeImmediately: false).eraseToAnyPublisher()
    }
}

/// Who puts a game on a stack, answers its page's load, or opens Messages'
/// inbox: only the window.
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
        guard macStore == nil else { return false }
        #endif
        return main.activity == nil && main.accountSheet == nil && !home.showingSupporterTiers
            && !home.showingNewGameView && !home.showingPreferredSettings && !home.showingSettings
    }

    @MainActor
    private var canRevealGame: Bool {
        canUseWindowCommands && demoGames.presentation == nil
            && navigationHold?.isCovered != true && heldTap == nil && heldInternalNavigation == nil
            && !isClearingTheWindow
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
        board.reset()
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

    /// A notification or widget link can replace a page and dismiss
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
    /// This window's screens that hide Activity's bar: a game's page, with
    /// Game Detail or still without it, and conversations, pushed or in
    /// Messages' side pane. A constant, so its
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
    /// has had them in front. A constant, so its changes never publish
    /// through this service.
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
    @Published var hasLocalMacPresentation = false

    // The link editor must be able to finish its own dismissal. Keep
    // eligibility for a new presentation separate from that handoff.
    var canOfferMacPresentation: Bool {
        canUseWindowCommands && !hasLocalMacPresentation && navigationHold?.isCovered != true
    }

    /// Recheck UIKit when the action runs. A dialog can have appeared
    /// since the menu was built, or still be on its way out.
    @MainActor
    var canPresentMacSheet: Bool {
        canOfferMacPresentation && !isClearingTheWindow
            && windowPresentations?.names.isEmpty != false && windowPresentations?.isMoving != true
    }

    @MainActor
    var canShowDemoFromSettings: Bool {
        windowRole == .main && canPresentMacSheet
    }

    // Activity can still act on the list it already owns.
    @MainActor
    var canToggleMacActivity: Bool {
        main.activity != nil || canPresentMacSheet
    }

    @MainActor @discardableResult
    func showMacStore(_ page: MacStorePage) -> Bool {
        guard canPresentMacSheet else { return false }
        // In the same turn as the click, bring the sidebar and the
        // navigation bar under the sheet at its final size.
        withTransaction(\.disablesAnimations, true) { macStore = page }
        return true
    }

    /// Only the tab that is showing a demo suppresses a nested trial.
    /// A demo parked in another tab keeps its position and its own theme.
    var storeIsInMacDemo: Bool {
        if case .game(.demo) = windowRole { return true }
        return stack(for: rootView).path.contains(.macDemo)
    }

    enum MacDemoPlacement { case currentTab, existingDemo, separateWindow }

    @MainActor
    func placementForSettingsDemo(themeTrial: Bool) -> MacDemoPlacement {
        guard canShowDemoFromSettings else { return .separateWindow }
        guard demoGames.presentation != nil else { return .currentTab }
        return themeTrial ? .separateWindow : .existingDemo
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

    /// Tells `report` the route on top of `tab`'s own stack, nil for its
    /// root: at once, and at each change until the window closes. The iPad's
    /// tab container needs no more of a stack, and gets no more, as no view
    /// does.
    func reportTopRoute(of tab: RootView, to report: @escaping (StackRoute?) -> Void) {
        stack(for: tab).reportTopRoute(to: report)
    }

    /// The stacks that this window's sheets, covers and popovers brought on
    /// screen, while they live. Their views own them.
    private let presentedStacks = NSHashTable<StackRouter>.weakObjects()

    /// The view `host`, which draws `stack`, came on screen in this window.
    /// Only so does a stack become active, so none that is can be missing
    /// among the window's (`stacks`).
    ///
    /// A game's page on top that has no game and loads none then loads once
    /// more, as a player's profile that failed does: the connection may be
    /// back, and the load may have failed behind another tab. A stack comes
    /// on screen again as its tab is shown, and sometimes as SwiftUI or UIKit
    /// makes its view anew.
    func hostAppeared(_ host: UUID, of stack: StackRouter, inSelectedTab isSelected: Bool) {
        if stack.tabRoot == nil { presentedStacks.add(stack) }
        stack.hostAppeared(host, inSelectedTab: isSelected)
        if let route = stack.path.last, stack.pages[route]?.isLoading != true { retryPage(at: route, in: stack) }
    }

    /// Every stack of this window: its tabs', and those of what it presents.
    private var stacks: [StackRouter] { tabStacks.values + presentedStacks.allObjects }

    /// Empties Messages' and Profile's stacks as the window's account
    /// changes, and loads again each game's page but a public game's
    /// (`attach(_:)`).
    private var accountChanges: AnyCancellable?
    /// The Web version's page, by number: its tab starts over with another
    /// one as the account changes, since a page keeps its account's session.
    /// A guest who signs in on the page itself stays there.
    @Published private(set) var webPage = 0
    /// Whether a tab's web page signs the app in just now
    /// (`OGSBrowserWebView`).
    var webPageSignsIn = false
    /// Shows a game that the socket brings on the page that waits for it
    /// (`attach(_:)`).
    private var gameArrivals: AnyCancellable?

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
    /// before then loads now, and a new account loads again each page but
    /// those that show a public game (`loadPagesAgain()`).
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
        isSignedIn = { [weak ogs] in ogs?.isLoggedIn == true }
        loadPagesAgain()
        accountChanges = ogs.$user
            .map { $0?.id }
            .removeDuplicates()
            .scan((from: Int?.none, to: Int?.none)) { ($0.to, $1) }
            .dropFirst()
            .sink { [weak self] change in
                guard let self else { return }
                self.endSearchSession()
                self.conversationDrafts.discardDrafts(exceptAccount: change.to)
                for stack in self.stacks { stack.forgetGameEdits() }
                self.stack(for: .privateMessages).reset()
                self.stack(for: .profile).reset()
                for stack in self.stacks { stack.accountChanged(by: .window) }
                // Left open, they would search, and save a setting, for the
                // new account.
                self.home.showingNewGameView = false
                self.home.showingPreferredSettings = false
                if change.from != nil || !self.webPageSignsIn { self.webPage += 1 }
                // An open that waits brings no game and no messages of the
                // earlier account's.
                switch self.heldInternalNavigation {
                case .activeGame, .messagesInbox, .gameOpen(_, _, .some):
                    self.heldInternalNavigation = nil
                case .gameOpen(let route, .some, nil):
                    self.heldInternalNavigation = .gameOpen(route)
                default: break
                }
                self.loadPagesAgain()
            }
        gameArrivals = ogs.$activeGames.sink { [weak self] in self?.showArrivals(in: $0) }
    }

    /// Where this window's game pages get their games; `attach(_:)` gives it
    /// the window's service, and tests their own.
    var gameLoader = GameLoader.none
    /// Whether the window's account is signed in. With no service, as in most
    /// tests, it counts as such.
    private var isSignedIn: () -> Bool = { true }

    /// What a page for `gameID` shows at first: the app's own copy of the
    /// game, or that it loads.
    private func content(for gameID: Int) -> GamePage.Content {
        gameLoader.atHand(gameID).map { .shown($0) } ?? .loading(gameID: gameID)
    }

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

    /// The page at `route` of `stack`, whose game could not be loaded, shows
    /// loading again and loads once more, or shows the app's own copy, if
    /// there is one by now: for the person's Try again, as its stack comes on
    /// screen again (`hostAppeared`), and for a new account
    /// (`loadPagesAgain()`). A page that shows its game stays, and a route
    /// that is no game's.
    func retryPage(at route: StackRoute, in stack: StackRouter) {
        guard stack.startPageAgain(at: route, by: .window), let page = stack.pages[route] else { return }
        if let gameID = page.gameID, let game = gameLoader.atHand(gameID) {
            answer(game, for: page.ticket, in: stack)
        } else {
            loadPage(at: route, in: stack)
        }
    }

    /// A new account loads again each page whose game has not come, a sheet's
    /// too: the old account's request cannot finish, and a game it could not
    /// load may be the new one's to see. It also loads again each page that
    /// shows a private game: OGS says whether the new account, or a guest, may
    /// see it. Only a game known to be public stays, and with it what the
    /// person did there.
    ///
    /// With a private game in front, whatever covers the window goes first, as
    /// for an open (`waitsForTheWindow(_:)`): Game Detail's bars go with it.
    private func loadPagesAgain() {
        let privatePages = stacks.flatMap { stack in
            stack.pages.filter { $0.value.mayShowPrivateGame }.map { (stack: stack, route: $0.key) }
        }
        // A sheet's stack can outlive its views.
        let isInFront = privatePages.contains { stack, route in
            stack.isOnTop(route) && (stack.tabRoot.map { $0 == rootView } ?? stack.isActive)
        }
        pagesWaitForTheWindow = MainActor.assumeIsolated { (isInFront || clearing != nil) && clearsTheWindow() }
        if pagesWaitForTheWindow { return }
        // All of them before any loads again: a Game Detail that still connects
        // one would have it at hand for the others.
        for (stack, route) in privatePages { stack.giveUpGame(at: route, by: .window) }
        for stack in stacks {
            for route in stack.pages.keys { retryPage(at: route, in: stack) }
        }
    }

    /// The user's own game can come by the socket before its page's load
    /// answers, or after that failed: one that an accepted challenge starts,
    /// or Quick match finds. The page shows it as soon as its data is there.
    private func showArrivals(in activeGames: [Int: Game]) {
        for stack in stacks {
            for (route, page) in stack.pages where page.game == nil {
                guard let game = page.gameID.flatMap({ activeGames[$0] }), game.gameData != nil,
                      page.isLoading || stack.startPageAgain(at: route, by: .window),
                      let ticket = stack.pages[route]?.ticket else { continue }
                answer(game, for: ticket, in: stack)
            }
        }
    }

    /// The one way a load's answer reaches its page: with its game it fills
    /// the page that `ticket` names, without it it fails the page, and it
    /// does nothing else (`StackRouter.fill(_:with:by:)`,
    /// `StackRouter.fail(_:by:)`). A load that failed still shows the game
    /// where the app has it by now, as the socket can bring it meanwhile.
    /// VoiceOver hears how it ended if the person is on that page.
    ///
    /// It waits while the window is being cleared, for a later open or for a
    /// new account, which may put another page there: the earlier game would
    /// show for a moment.
    /// It also waits while a presentation is on its way in or out, as an open
    /// does. SwiftUI can make the bar items of a game put in place then more
    /// than once (`waitsForTheWindow`), and a sheet on its way out would still
    /// count as covering the page.
    private func answer(_ game: Game?, for ticket: LoadTicket, in stack: StackRouter, look: Int = 1) {
        let isMoving = MainActor.assumeIsolated { windowPresentations?.isMoving == true }
        if clearing != nil || isMoving, look < Self.longestClearing {
            looksAgain { [weak self, weak stack] in
                guard let self, let stack else { return }
                self.answer(game, for: ticket, in: stack, look: look + 1)
            }
            return
        }
        let isOnScreen = stack.isActive && stack.isOnTop(ticket.route) && !isCovered(stack)
        // A game that is not the page's, which the service never gives,
        // fails the page as no game does.
        if let game = game ?? stack.pages[ticket.route]?.gameID.flatMap({ gameLoader.atHand($0) }),
           stack.fill(ticket, with: game, showsCarousel: Self.offersPicker(for: game, at: ticket.route), by: .window) {
            if isOnScreen { saysHowAPageEnded(self, .shown) }
        } else if stack.fail(ticket, by: .window), isOnScreen {
            saysHowAPageEnded(self, .failed)
        }
    }

    /// Whether something covers the screens of `stack`: a superchat's cover,
    /// or, for a tab's stack, whatever the window presents. The stack of a
    /// sheet, a cover or a popover is in what the window presents.
    private func isCovered(_ stack: StackRouter) -> Bool {
        if navigationHold?.isCovered == true { return true }
        guard stack.tabRoot != nil else { return false }
        return MainActor.assumeIsolated { windowPresentations?.names.isEmpty == false }
    }

    /// How the load of a page ended.
    enum PageEnding { case shown, failed }

    /// Says to VoiceOver how the load of the page on screen ended
    /// (`sayPageEnded(_:)`). Tests hear it themselves.
    var saysHowAPageEnded: (NavigationService, PageEnding) -> Void = {
        #if MAIN_APP
        { $0.sayPageEnded($1) }
        #else
        { _, _ in }
        #endif
    }()

    /// Whether the page at `route` offers the picker of the user's games with
    /// `game`, which came with an open: Home's for a game still on, and
    /// Public games', as Game Detail does by default.
    private static func offersPicker(for game: Game, at route: StackRoute) -> Bool {
        switch route {
        case .homeGame: game.gamePhase != .finished
        case .publicGame: true
        default: false
        }
    }

    /// Runs `body` now on the main queue, or on it soon from elsewhere.
    private func onTheMainQueue(_ body: @escaping () -> Void) {
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }

    /// Set by the window's root: navigation waits while this window's account
    /// is covered by a moderator superchat.
    var navigationHold: NavigationHold?

    /// An open, whatever asks for it. It runs at once, or is held while the
    /// window is covered or being cleared for it, or if the window's tab has
    /// only just changed.
    enum Open {
        case route(AppRoute)
        case gameOpen(AppRoute, picked: Game? = nil, challenge: ChallengeOpening? = nil)
        case activeGame(Game)
        case messagesInbox
    }
    /// The latest link, widget or notification tap this window received,
    /// with its app-wide ticket.
    private(set) var heldTap: (ticket: Int, route: AppRoute)?
    /// This window's latest internal open.
    private(set) var heldInternalNavigation: Open?

    /// What covers this window's screens, and whether one of them slides away.
    /// Set by the window's root (`letsOpensClearItsWindow(of:)`); with none, as
    /// in most tests, every open runs at once.
    var windowPresentations: (any WindowPresentations)?
    /// Runs while UIKit may not have shown the latest change of this window's
    /// tab yet (`select(_:)`). Tests give it waits of their own.
    var tabChange = TabChangeClock()
    /// The clearing of the window that is under way, and that an open or a
    /// new account's pages wait for.
    private var clearing: UUID?
    /// Nothing may come up by itself meanwhile, such as the review prompt.
    var isClearingTheWindow: Bool { clearing != nil }
    /// Something would not leave the window, and what waited goes on all the
    /// same.
    private var runsOverTheWindow = false
    /// A new account's pages load again once the window has been cleared
    /// (`loadPagesAgain()`).
    private var pagesWaitForTheWindow = false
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
        return MainActor.assumeIsolated { waitsForTheWindow(navigation) }
    }

    /// Every open comes to the front: it first takes away whatever covers the
    /// window's screens, and runs once nothing is left. Says whether it waits
    /// for that.
    ///
    /// It waits as well while a screen slides away. As you go back, UIKit takes
    /// the screen from its stack at once, and SwiftUI writes the stack's path a
    /// moment later: for a swipe, once the finger lets go. Until then the path
    /// still names that screen, and a game put in its place would go with it.
    ///
    /// And it waits if the window's tab has only just changed, whoever chose
    /// it, until UIKit has had time to show that. A link took the window from
    /// Home to another tab, and before UIKit had shown it, an accepted
    /// challenge's game took the window back and was pushed on Home. SwiftUI
    /// then never told the app that the person went back from the game, so no
    /// later game showed on Home, and its list could stay without its tab bar
    /// (iOS 18.6 and 26.5).
    ///
    /// A push that comes with a change of tab while a sheet or a popover is
    /// closing can leave a blank page, on iOS 27.2 and on the Mac.
    ///
    /// On the Mac a question such as whether to resign stays in front as its
    /// flag goes, and as its game's page goes. UIKit's dismissal takes it away
    /// there too (macOS 27.2).
    ///
    /// SwiftUI can make the bar items of a game that is pushed while a sheet
    /// or a popover opens or closes more than once, and an earlier set stays,
    /// in no bar. Its copy of the game's control then asks for the control's
    /// popover whenever the bar's own does: UIKit throws as it starts the one
    /// that hangs from a button with no view, or the two popovers close each
    /// other and the window can present nothing more. Seen on every iPhone,
    /// where the control is a bottom bar item.
    @MainActor
    private func waitsForTheWindow(_ navigation: Open) -> Bool {
        let screenLeaves = windowPresentations?.screenLeaves == true
        // One that changes Home's game in place pushes and pops no screen, so
        // it runs at once, while the window is being cleared: a row of a
        // game's control's popover changes the game as the popover closes. Not
        // while a screen slides away, which can be that game's own.
        let runsAtOnce = !screenLeaves && changesHomesGameInPlace(navigation)
        guard clearsTheWindow(orWaitsForTheTab: !runsAtOnce) else { return false }
        // The latest open counts, and takes the place of one that waits. One
        // that has run already has its page, and a game that comes for that
        // page changes no other (`answer(_:for:in:)`).
        heldInternalNavigation = runsAtOnce ? nil : navigation
        return !runsAtOnce
    }

    /// Starts to clear the window, unless that is under way or there is
    /// nothing to wait for. Says whether there is something to wait for.
    ///
    /// An open can also wait for the window's latest change of tab alone
    /// (`tabChange`), with nothing to clear. The looks don't ask for that: the
    /// clock has ended before three of them have found nothing, and if the
    /// tab has changed again by then, the open waits anew.
    @MainActor
    private func clearsTheWindow(orWaitsForTheTab: Bool = false) -> Bool {
        if clearing != nil { return true }
        guard !runsOverTheWindow, let windowPresentations,
              windowPresentations.screenLeaves || !windowPresentations.names.isEmpty
                || (orWaitsForTheTab && tabChange.isRunning) else { return false }
        let id = UUID()
        clearing = id
        clear(windowPresentations, for: id)
        closeDemoGame()
        return true
    }

    /// Takes away everything that covers the window's screens, then runs the
    /// open that waited: once nothing is left and no screen slides away, or
    /// after the longest clearing. A new account's pages load again after it,
    /// so that the open brings no game of the earlier account's back.
    @MainActor
    private func clear(_ window: any WindowPresentations, for id: UUID, look: Int = 1, dismissals: Int = 0,
                       emptyLooks: Int = 0) {
        // UIKit ignores a dismissal while something is on its way in or out.
        // After three of them something keeps coming up, and the rest go
        // without their animations.
        let dismisses = emptyLooks == 0 && !window.isMoving && !window.names.isEmpty
        if dismisses { window.dismiss(animated: dismissals < 3) }
        looksAgain { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.clearing == id else { return }
                let left = window.names, isClear = left.isEmpty && !window.screenLeaves
                let emptyLooks = isClear ? emptyLooks + 1 : 0
                guard emptyLooks == Self.emptyLooksInARow || look == Self.longestClearing else {
                    return self.clear(window, for: id, look: look + 1,
                                      dismissals: dismissals + (dismisses ? 1 : 0), emptyLooks: emptyLooks)
                }
                if !isClear {
                    // Every open that finds it there waits this long, so say
                    // what it is.
                    let names = left.isEmpty ? "a screen on its way out" : left.map { $0.prefix(60) }.joined(separator: ", ")
                    Self.log.error("An open or a new account's pages went on while the window still presented \(names, privacy: .public)")
                }
                self.clearing = nil
                self.runsOverTheWindow = !isClear
                self.replayHeldNavigation()
                if self.pagesWaitForTheWindow { self.loadPagesAgain() }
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
    /// other, as it does before Home's stack shows the game at all. So does
    /// an open whose game has to be fetched: its page would take the place
    /// of Game Detail, and with it of the control that a closing popover
    /// hangs from.
    private func changesHomesGameInPlace(_ navigation: Open) -> Bool {
        let home = stack(for: .home)
        guard rootView == .home, home.isOnTop(.homeGame), home.pages[.homeGame]?.game != nil else { return false }
        switch navigation {
        case .gameOpen(let route, _, _), .route(let route):
            guard route.rootView == .home, let gameID = route.ogsGameID else { return false }
            return home.pages[.homeGame]?.gameID == gameID || gameLoader.atHand(gameID) != nil
        case .activeGame:
            return true
        case .messagesInbox:
            return false
        }
    }

    /// The window's cover lowered, or the window has been cleared. The app's
    /// latest tap wins; otherwise this window's latest internal open runs.
    /// Older taps are dropped. What runs waits again while the window is
    /// being cleared, or if its tab has only just changed.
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
        endSearchSession()
        reportAccountPhase(nil)
        #if targetEnvironment(macCatalyst)
        if hasLocalMacPresentation { hasLocalMacPresentation = false }
        if macStore != nil { macStore = nil }
        #endif
        heldTap = nil
        heldInternalNavigation = nil
        clearing = nil
        for stack in stacks { stack.windowClosed() }
        if pagesWaitForTheWindow { loadPagesAgain() }
        // Preferred Settings comes back on its list, not on an empty form.
        if home.preferredSettingsStartsWithNewSetting { home.preferredSettingsStartsWithNewSetting = false }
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
    #if targetEnvironment(macCatalyst)
    @Published var requestsMacSettings = false
    #endif

    static func appURL(rootView: RootView, game: Game? = nil, ogsGameId: Int? = nil) -> URL? {
        AppRoute(
            rootView: rootView,
            ogsGameID: game?.ogsID ?? ogsGameId
        )?.url()
    }

    #if MAIN_APP
    func navigateTo(rootView: RootView, game: Game? = nil, ogsGameId: Int? = nil) {
        if let url = NavigationService.appURL(rootView: rootView, game: game, ogsGameId: ogsGameId) {
            SystemPlatformServices.shared.open(url)
        }
    }
    #endif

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
        #if targetEnvironment(macCatalyst)
        guard !hasLocalMacPresentation else { return .separate }
        #endif
        guard canRevealGame else {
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

    /// Opening the same link again is also a retry. Leave an in-flight
    /// load or a game already on screen on its original page.
    func retryFailedGameLink(_ id: Int) {
        let selected = stack(for: rootView)
        guard let top = selected.path.last, case .failed(id)? = selected.pages[top]?.content else { return }
        retryPage(at: top, in: selected)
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
              !hasReceivedExternalRoute, !hasWaitingRoute, heldInternalNavigation == nil, heldTap == nil,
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

    /// A link's, a notification's or a widget's route. Its tab goes back to
    /// its root, or, for a game, the game takes the place of every screen
    /// there (`openGame(_:in:)`). The other tabs keep theirs. For a signed-out
    /// person's link to Profile or Messages that tab is Home (`run(_:)`).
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

    private var searchSession = UUID()

    private func endSearchSession() {
        searchSession = UUID()
        discardChallengeOpenings()
    }

    /// A live search outlasts its sheet. The player can be watching the
    /// search again in New Game or Activity. Bind the open to what is there
    /// when the match arrives, then recheck it after any cover lowers.
    /// A later game pick or a draft stays put. Where supported, the clock
    /// can still come up in a window of its own.
    @MainActor
    func openerForLiveMatch(separately: @escaping (GameWindowID) -> Bool) -> (Int) -> Bool {
        challengeSequence += 1
        let sequence = challengeSequence
        let session = searchSession
        return { [weak self] id in
            guard let self, self.searchSession == session,
                  let route = AppRoute(rootView: .home, ogsGameID: id) else { return false }
            let origin = ChallengeOpening(
                sequence: sequence, newGame: self.home.newGamePresentation,
                activity: self.main.activity?.id, isLiveMatch: true
            )
            guard self.canOpenChallenge(origin) else {
                return self.navigationHold?.isCovered != true && separately(.game(id))
            }
            self.begin(.gameOpen(route, challenge: origin))
            return true
        }
    }

    /// Capture the initiating window before sending Accept or Start. If the
    /// player has since opened another form or is working on a different
    /// game, the new board stays available on Home.
    func openerForChallenge() -> (Int) -> Void {
        challengeSequence += 1
        let origin = ChallengeOpening(
            sequence: challengeSequence, newGame: home.newGamePresentation, activity: main.activity?.id
        )
        return { [weak self] id in
            guard let route = AppRoute(rootView: .home, ogsGameID: id) else { return }
            self?.begin(.gameOpen(route, challenge: origin))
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
        guard macStore == nil, !origin.isLiveMatch || !hasLocalMacPresentation else { return false }
        #endif
        if origin.isLiveMatch, presentedStacks.allObjects.contains(where: {
            $0.isActive && (!$0.path.isEmpty || $0.hasChallengeDraft)
        }) { return false }
        let stack = stack(for: .home)
        return !stack.hasChallengeDraft && !stack.hasStagedStone && !stack.hasStudy()
    }

    /// Opens a game, as Activity's rows and Accept do, in place of every
    /// screen of its tab (`openGame(_:in:)`), and leaves every other tab's
    /// stack as it is. The window's sheets, New game and the Activity list
    /// close.
    func requestGameOpen(_ route: AppRoute, picked: Game? = nil) {
        begin(.gameOpen(route, picked: picked?.ogsID == route.ogsGameID ? picked : nil))
    }

    /// Shows `game` on Home's route with the picker of the user's games, as
    /// the in-game control and Activity's live games do: the window's
    /// sheets, New game and the Activity list close, and the other tabs keep
    /// their screens. Waits while the window is covered.
    func goToActiveGame(game: Game) {
        begin(.activeGame(game))
    }

    /// Shows Messages' inbox, for Activity's All messages. The window's
    /// sheets, New game and the Activity list close, and Messages' own stack
    /// pops, so the inbox is on top. The other tabs keep their screens.
    /// Waits while the window is covered.
    func openMessagesInbox() {
        begin(.messagesInbox)
    }

    /// Every open goes through here: it waits while the window is covered or
    /// being cleared for it, or if the tab has only just changed
    /// (`holdsInternal(_:)`), and otherwise runs now.
    private func begin(_ open: Open) {
        if case .gameOpen(_, _, let origin?) = open {
            // Check before clearing UIKit sheets and again on replay.
            guard canOpenChallenge(origin) else { return }
            earliestChallengeToOpen = origin.sequence
        } else {
            discardChallengeOpenings()
        }
        if holdsInternal(open) { return }
        run(open)
    }

    /// Runs `open` in this turn: it closes what it closes, selects its tab
    /// and writes its tab's stack. The other tabs keep theirs, as when a tab
    /// is chosen. The stack's path changes once at most, and in this turn: a
    /// game that has to be fetched has its page at once, and only that page
    /// changes as it comes.
    private func run(_ open: Open) {
        isOpening.send(true)
        defer { isOpening.send(false) }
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
            if let gameID = route.ogsGameID {
                openGame(gameID, in: route.rootView)
            } else {
                // Signed out, a link to Profile or Messages shows Home. It
                // doesn't select the other tab first: MainView would take that
                // back before UIKit had shown it, and with Profile that broke
                // Home's stack (`waitsForTheWindow(_:)`).
                let needsAccount = route.rootView == .profile || route.rootView == .privateMessages
                let tab = needsAccount && !isSignedIn() ? .home : route.rootView
                select(tab)
                stack(for: tab).reset()
            }
        case .gameOpen(let route, let game, let origin):
            if let origin, !canOpenChallenge(origin) { return }
            guard let gameID = route.ogsGameID else { return }
            closeTrackedPresentations()
            openGame(gameID, in: route.rootView, picked: game)
        case .activeGame(let game):
            closeTrackedPresentations()
            select(.home)
            stack(for: .home).put(.shown(game), showsCarousel: true, at: .homeGame, .alone, by: .window)
        case .messagesInbox:
            closeTrackedPresentations()
            select(.privateMessages)
            stack(for: .privateMessages).openInbox(by: .window)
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

    /// Selects `tab` and shows the game in place of every screen of its
    /// stack: at once where the app has a copy of its own or the tab shows
    /// that game already, and otherwise on a page that loads it
    /// (`loadPage(at:in:)`). The app's own copy comes first: the tab can
    /// show one that is no longer connected, as a public game after signing in
    /// again.
    private func openGame(_ gameID: Int, in tab: RootView, picked: Game? = nil) {
        select(tab)
        guard let route = Self.gameRoute(of: tab) else { return }
        let stack = stack(for: tab)
        let game = gameLoader.atHand(gameID) ?? picked
            ?? stack.pages[route]?.game.flatMap { $0.ogsID == gameID ? $0 : nil }
        stack.put(game.map { .shown($0) } ?? .loading(gameID: gameID),
                  showsCarousel: game.map { Self.offersPicker(for: $0, at: route) } ?? false,
                  at: route, .alone, by: .window)
        loadPage(at: route, in: stack)
    }

    /// The route of `tab`'s own list's game: Home's and Public games'.
    private static func gameRoute(of tab: RootView) -> StackRoute? {
        switch tab {
        case .home: .homeGame
        case .publicGames: .publicGame
        default: nil
        }
    }

    /// The presentations an open closes besides. UIKit has usually taken them
    /// away by now, or is doing so for an open that only changes Home's game,
    /// and this keeps their state in step. The demo game goes too.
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
        guard rootView != tab else { return }
        // Whatever chose this tab came after All messages, if that was
        // still under way.
        stack(for: .privateMessages).inboxOpenEnds()
        tabChange.start()
        rootView = tab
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

    // MARK: The person's own picks

    /// The user picked a game on a tab: in one of the window's lists, on a
    /// profile pushed on the tab's own stack, or with the control of Home's
    /// game. The pick is the latest thing they asked for, so an open that
    /// waits for the window to be cleared, such as a link tapped as a sheet
    /// closed, never runs: of whatever kind, it would replace the pick a
    /// moment later, in its tab or by taking the window to another. The
    /// clearing goes on, and ends with nothing to run: a sheet that SwiftUI
    /// shows late, once the one over it has gone, goes too. Under a
    /// superchat's cover nothing can be picked.
    ///
    /// A game picked on a stack in a sheet or a popover, as on a profile
    /// there, is not such a pick: it goes with its presentation as the window
    /// is cleared, and the open still runs. The popover of the control of
    /// Home's game is not such a stack: its picker and its live rows change
    /// Home's game in place, a pick on Home.
    func gameIsPicked() {
        discardChallengeOpenings()
        if clearing != nil { heldInternalNavigation = nil }
    }

    /// The person picked a game on `stack`: puts a page that shows `content`
    /// at `route`, as `placement` says, at once, whatever covers the window.
    /// A page that shows loading loads (`loadPage(at:in:)`). On a tab's own
    /// stack it is a pick on a tab (`gameIsPicked()`); a stack of its own,
    /// as a sheet's or a preview's, shows it all the same.
    private func pick(_ content: GamePage.Content, at route: StackRoute, in stack: StackRouter,
                      showsCarousel: Bool, _ placement: StackRouter.Placement) {
        if stack.tabRoot != nil { gameIsPicked() }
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
    /// `game` is the one picked. A biography's link knows only the number:
    /// the app's own copy shows at once, and any other game loads.
    func showProfileGame(_ gameID: Int, picked game: Game?, in stack: StackRouter) {
        pick(game.map { .shown($0) } ?? content(for: gameID), at: .game(gameID), in: stack,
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

    /// Whether an open is between its two steps, the choice of its tab and
    /// the write of that tab's stack (`run(_:)`).
    private let isOpening = CurrentValueSubject<Bool, Never>(false)

    /// The selected tab, as it changes. One that an open chooses comes in
    /// front once the open has also written its stack, which until then
    /// holds what the open replaces.
    private var tabInFront: AnyPublisher<RootView, Never> {
        $rootView.combineLatest(isOpening)
            .filter { _, isOpening in !isOpening }
            .map { tab, _ in tab }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// The game on the page in front, Home's or Public games', by its id, as
    /// it changes. The started games' recorder takes it for opened, whether
    /// the page shows it, loads it or could not load it: the page shows it as
    /// soon as it comes (`showArrivals(in:)`). A page left behind another tab
    /// doesn't count, as nobody sees its game start there.
    var gameIDInFront: AnyPublisher<Int?, Never> {
        tabInFront.combineLatest(stack(for: .home).$pages, stack(for: .publicGames).$pages)
            .map { tab, home, publicGames in
                switch tab {
                case .home: home[.homeGame]?.gameID
                case .publicGames: publicGames[.publicGame]?.gameID
                default: nil
                }
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// The user's own live games that a Game Detail shows in front, as they
    /// change: on the page on top of the selected tab's stack, or in a sheet,
    /// a cover or a popover. A tab's Game Detail can leave later than its
    /// page, also as another game takes its place there.
    var ownLiveGameIDsInFront: AnyPublisher<Set<Int>, Never> {
        tabInFront
            .map { [unowned self] tab in
                let stack = stack(for: tab)
                return stack.$path.combineLatest(stack.$pages) { path, pages in
                    path.last.flatMap { pages[$0]?.game?.ogsID }
                }
            }
            .switchToLatest()
            .combineLatest($gameDetailNotificationContexts) { gameOnTop, contexts in
                let onPages = Self.ownLiveGameIDs(in: contexts.filter { $0.value.tab != nil })
                return Self.ownLiveGameIDs(in: contexts.filter { $0.value.tab == nil })
                    .union(onPages.filter { $0 == gameOnTop })
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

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
    func openGame(_ gameID: Int) {
        guard let route = AppRoute(rootView: .home, ogsGameID: gameID) else { return }
        requestGameOpen(route)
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
    /// Whether a screen under it slides away, or a finger holds one on its
    /// way back.
    var screenLeaves: Bool { get }
    /// Asks for all of it to go.
    func dismiss(animated: Bool)
}

/// Runs for about a tenth of a second from a change of a window's tab. UIKit
/// shows the change as the run loop's turn ends, but doesn't tell. That turn
/// can take longer than one wait, which then ends with nothing shown yet. So
/// the clock waits twice, one wait after the other: UIKit has shown the
/// change before the second ends. For the main thread.
final class TabChangeClock {
    private(set) var isRunning = false
    private var changes = 0
    private let wait: (@escaping () -> Void) -> Void

    init(wait: @escaping (@escaping () -> Void) -> Void = {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: $0)
    }) {
        self.wait = wait
    }

    /// The tab has changed. Another change starts the clock again.
    func start() {
        changes += 1
        isRunning = true
        run(waits: 2, for: changes)
    }

    private func run(waits: Int, for change: Int) {
        wait { [weak self] in
            guard let self, self.changes == change else { return }
            if waits > 1 { self.run(waits: waits - 1, for: change) } else { self.isRunning = false }
        }
    }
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

    /// UIKit's navigation controllers tell it: the path of a stack can still
    /// say how it stood before. A popup that one of its screens presents gives
    /// a stack a transition too, but one with a presentation style.
    var screenLeaves: Bool {
        var controllers = [window?.rootViewController].compactMap { $0 }
        while let controller = controllers.popLast() {
            if let stack = controller as? UINavigationController, stack.viewIfLoaded?.window != nil,
               let slide = stack.transitionCoordinator, slide.presentationStyle == .none,
               slide.viewController(forKey: .to)?.parent === stack,
               let leaving = slide.viewController(forKey: .from), !stack.viewControllers.contains(leaving) { return true }
            controllers += controller.children
        }
        return false
    }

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
