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

/// A unique request to resolve and present a game from an external route.
/// A new identifier is created even when the same game is tapped repeatedly,
/// allowing a `.task(id:)` consumer to retry or replace in-flight work.
struct PendingGameOpen: Identifiable, Equatable {
    let id: UUID
    let rootView: RootView
    let ogsGameID: Int

    init(rootView: RootView, ogsGameID: Int, id: UUID = UUID()) {
        self.id = id
        self.rootView = rootView
        self.ogsGameID = ogsGameID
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

struct MainViewParameters {
    var rootView: RootView = .home
    #if MAIN_APP || TESTING
    /// The window's Activity list, while it is shown.
    var activity: ActivityRequest?
    #endif
    var accountSheet: AccountSheet?
}

enum AccountSheet: String, Identifiable {
    case profile
    case settings

    var id: String { rawValue }
}

struct HomeViewParameters {
    var activeGame: Game?
    var activeGameShowsCarousel = true
    var showingGameHistory = false
    var showingNewGameView = false
    var showingPreferredSettings = false
    var showingSettings = false
}

struct PublicGamesViewParameter {
    var activeGame: Game?
}

struct GameHistoryViewParameters {
    var activeGame: Game?    // history → detail push
}

class NavigationService: ObservableObject {
    static var shared = NavigationService()
    static var instances = [String: NavigationService]()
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
    #if MAIN_APP
    /// This window's demo game, while it is open. It lives here, above the
    /// screens that open it: they are rebuilt when the window's layout
    /// changes (the Duo folded, unfolded or turned), and the demo stays open
    /// with its board. A constant, so it never publishes through this service.
    let demoGames = DemoGameCoordinator()
    #endif
    #if MAIN_APP || TESTING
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
    /// Who speaks this window's confirmed friendship actions: the Messages
    /// request row that shows the result, or else the window, once.
    let friendshipConfirmations = FriendshipConfirmations()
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

    /// Set by the window's root: navigation waits while this window's account
    /// is covered by a moderator superchat.
    var navigationHold: NavigationHold?

    /// A sheet or a popover of this window that an open closes as it runs.
    enum Presentation: CaseIterable {
        /// The Activity list as a sheet or a popover, a game's control's
        /// popover among them.
        case activityList
        case newGame
        /// The iPad's account sheet.
        case accountSheet
        /// Home's Settings, and its preferred settings.
        case settings
        /// A sheet, a popover, an alert or a confirmation dialog that one
        /// screen presents and keeps the state of, such as a game's
        /// settings, a player's details, Home's Appearance or "Delete
        /// branch?". An open that resets the stacks pops its screen, and it
        /// closes with the screen. Only the screen can close it before
        /// that, so it reports how (`reportsScreenPresentation(close:)`,
        /// `reportsScreenDialog(isPresented:close:)`).
        case ofAScreen
        /// The window's demo game, a cover over everything else. Inside a
        /// sheet it goes with the sheet, as what a screen presents does.
        /// Where a tab's own screen presents it, it is still the window's
        /// (`DemoGameCoordinator`): when that screen is popped or its tab is
        /// left, the window's root presents it again, over what the open
        /// has just shown. So there every open closes it first, a game
        /// open too.
        case demoGame
    }

    /// What the app itself asked for while covered, or while the window
    /// still showed something that the open closes.
    enum HeldNavigation {
        case route(AppRoute)
        case gameOpen(AppRoute, closesNewGame: Bool, closesAccountSheet: Bool)
        case activeGame(Game)
        case messagesInbox

        /// What it closes of what the window presents. A game open resets
        /// no stack and lists nothing that a screen presents: it closes
        /// that only where it shows its game in the tab on screen
        /// (`showsItsGameInTheTabOnScreen`). The others reset every stack,
        /// and so close that too.
        var closes: Set<Presentation> {
            switch self {
            case .gameOpen(_, let closesNewGame, let closesAccountSheet):
                var closes: Set<Presentation> = [.activityList]
                if closesNewGame { closes.insert(.newGame) }
                if closesAccountSheet { closes.insert(.accountSheet) }
                return closes
            case .route, .activeGame, .messagesInbox:
                return Set(Presentation.allCases)
            }
        }
    }

    /// One presentation on screen, as its content reported it.
    private struct ReportedPresentation {
        let presentation: Presentation
        /// The reported presentation whose content presents this one. This
        /// one goes with it.
        let enclosing: UUID?
        /// Stop a window-owned cover moving to another host when the
        /// presentation it belongs to is told to close.
        let whenParentCloses: (() -> Void)?
        /// Closes a screen's own presentation.
        let close: (() -> Void)?
        /// An alert or a confirmation dialog. It has no content whose
        /// disappearance says that it has gone: it is reported by its
        /// flag, and the window says when it has gone
        /// (`windowPresentsSomething`).
        let isDialog: Bool
    }
    /// The latest link, widget or notification tap this window received,
    /// with its app-wide ticket.
    private(set) var heldTap: (ticket: Int, route: AppRoute)?
    /// This window's latest internal open.
    private(set) var heldInternalNavigation: HeldNavigation?

    /// What this window presents now: each from its content's appearance to
    /// its disappearance, which comes once the sheet or the popover has gone
    /// (`reportsPresentation(_:to:)`, `reportsScreenPresentation(close:)`).
    private var presentationsOnScreen: [UUID: ReportedPresentation] = [:]
    /// Those of them that an open told to close and that have not gone yet:
    /// the outermost ones, since what is inside one goes with it. Every open
    /// waits for all of them, the one that closed them and any that takes
    /// its place.
    private var closingPresentations: Set<UUID> = []
    /// The wait that is under way: for those to go, for the main-queue turn
    /// after the last of them went, or for the window to present nothing.
    private var presentationWait: UUID?

    /// How long an open waits for a presentation that never reports it has
    /// gone. A sheet goes in about half a second, and a game's control's
    /// popover in about a second and a half.
    static var longestPresentationWait: TimeInterval = 3
    private static let presentationLog = Logger(subsystem: "com.honganhkhoa.Surround", category: "Navigation")
    /// Whether UIKit presents anything over this window now. Set by the
    /// window's root (`readsPresentationWindow(for:)`); with none, as in
    /// tests, nothing does.
    var windowPresentsSomething: (() -> Bool)?
    /// Whether Home's stack shows Home's game on top, with no screen pushed
    /// over it. Set by Home's stack (`AppNavigationStack`); with none, as in
    /// tests, it does while Home has a game.
    var homesGameIsOnTop: (() -> Bool)?
    /// Until when the open that waits also waits for the window to present
    /// nothing: it closed an alert or a dialog, or a sheet with one on it.
    /// In the system's uptime, which a change of the clock doesn't move.
    private var dialogWaitDeadline: TimeInterval?
    /// How often an open that waits for an alert or a dialog to go asks.
    static var dialogPoll: TimeInterval = 0.05
    /// Runs an open that waited: a main-queue turn after what it waited for
    /// reported that it had gone. The report comes from inside SwiftUI's
    /// update for the disappearance, and the open pops a screen, switches
    /// tabs and pushes a game, which it starts outside that update. Tests
    /// run it at once.
    var runsAfterPresentations: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }

    /// A presentation's content is on screen, or an alert's or a dialog's
    /// flag is set (`isDialog`). `enclosing` is the reported presentation
    /// whose content presents it, and `close` closes a screen's own.
    func presentationAppeared(_ presentation: Presentation, whenParentCloses: (() -> Void)? = nil,
                              id: UUID, inside enclosing: UUID? = nil, close: (() -> Void)? = nil,
                              isDialog: Bool = false) {
        presentationsOnScreen[id] = ReportedPresentation(presentation: presentation, enclosing: enclosing,
                                                         whenParentCloses: whenParentCloses,
                                                         close: close, isDialog: isDialog)
        // A cover can first appear as the app returns from the background,
        // after an incoming link has already closed its sheet.
        if let whenParentCloses, isInsideWhatIsClosing(id) { whenParentCloses() }
        // An alert or a dialog that first shows on something an open has
        // already told to close goes with it, like one that was there
        // before: the open that waits also waits for the window.
        if isDialog, isInsideWhatIsClosing(id) {
            dialogWaitDeadline = ProcessInfo.processInfo.systemUptime + Self.longestPresentationWait
        }
    }

    private func isInsideWhatIsClosing(_ id: UUID) -> Bool {
        guard let enclosing = presentationsOnScreen[id]?.enclosing, presentationsOnScreen[enclosing] != nil
        else { return false }
        return closingPresentations.contains(enclosing) || isInsideWhatIsClosing(enclosing)
    }

    /// It has gone, and what its content presented with it. An open that
    /// waits tries again once everything that was told to close has gone
    /// (`runsAfterPresentations`). A sheet inside a sheet that closes
    /// reports that it has gone at once, then appears and goes once more
    /// (iOS 27.1), so only the outer one's going counts for it.
    func presentationDisappeared(_ id: UUID) {
        guard presentationsOnScreen.removeValue(forKey: id) != nil else { return }
        removePresentations(inside: id)
        closingPresentations.formIntersection(presentationsOnScreen.keys)
        guard let wait = presentationWait, closingPresentations.isEmpty else { return }
        runsAfterPresentations { [weak self] in
            guard let self, self.presentationWait == wait else { return }
            self.replayHeldNavigation()
        }
    }

    private func removePresentations(inside enclosing: UUID) {
        for (id, reported) in presentationsOnScreen where reported.enclosing == enclosing {
            presentationsOnScreen[id] = nil
            removePresentations(inside: id)
        }
    }

    private func holdsInternal(_ navigation: HeldNavigation) -> Bool {
        if navigationHold?.isCovered == true {
            heldInternalNavigation = navigation
            return true
        }
        #if !targetEnvironment(macCatalyst)
        // An open first closes what it closes of the window's sheets and
        // popovers, and runs once those have gone. SwiftUI can make the bar
        // items of a game that is pushed while a sheet or a popover opens
        // or closes more than once, and an earlier set stays, in no bar.
        // Its copy of the game's control then asks for the control's
        // popover whenever the bar's own does: UIKit throws as it starts
        // the one that hangs from a button with no view, or the two
        // popovers close each other and the window can present nothing
        // more. Seen on every iPhone, where the control is a bottom bar
        // item; the Mac, where it never is, runs every open at once. An
        // open that resets the stacks, as a link's, a notification's and a
        // found match's do, would close what a screen presents as it pops
        // the screen and pushes the game, so it closes that first too. So
        // does a game open that shows its game in the tab on screen.
        let closesMore = !changesHomesGameInPlace(navigation)
            && closeWhatIsOnScreen(of: navigation.closes, andOfTheTabsScreens: showsItsGameInTheTabOnScreen(navigation))
        if !closingPresentations.isEmpty {
            // Its own, or an earlier open's: all of it goes first, also
            // what this open would have left on screen. A link closes
            // Home's Settings, an accepted challenge's game takes the
            // link's place, and Settings is closing all the same.
            if closesMore || presentationWait == nil { waitForWhatIsClosing() }
        } else if presentationWait == nil {
            // Nothing is closing and no open waits. An alert or a dialog
            // that an open closed may still be on its way out.
            guard aDialogIsStillGoing() else { return false }
            askAboutTheDialogAgain()
        }
        // A wait is under way. This open takes the place of the one that
        // waited, and runs when that one would have.
        heldInternalNavigation = navigation
        // It also takes the place of an open still on its way, such as a
        // game being fetched, as it will when it runs. Left until then, the
        // fetch could finish within the wait and show that game, pushed
        // while what this open closed was still going.
        if pendingGameOpen != nil { pendingGameOpen = nil }
        return true
        #else
        return false
        #endif
    }

    /// Whether an open only changes the game of the Game Detail that Home's
    /// route already shows, on top of Home's stack. It pushes and pops no
    /// screen, so it has nothing to wait for: a row of a game's control's
    /// popover changes the game at once. With a profile pushed over Home's
    /// game the same open pops that screen, with whatever it presents, so it
    /// waits like any other.
    private func changesHomesGameInPlace(_ navigation: HeldNavigation) -> Bool {
        guard main.rootView == .home, home.activeGame != nil, homesGameIsOnTop?() ?? true else { return false }
        switch navigation {
        case .gameOpen(let route, _, _), .route(let route):
            return route.rootView == .home && route.ogsGameID != nil
        case .activeGame:
            return true
        case .messagesInbox:
            return false
        }
    }

    /// Whether a game open shows its game in the tab on screen. It resets
    /// no stack, yet it changes that tab's screens: it pushes the game
    /// over the tab's root, pops what is pushed over the game, or, on
    /// Home, makes a game that was not shown yet the only screen. So it
    /// first closes what a tab's screen presents, whether that screen goes
    /// or stays under the game. A profile's page in Safari would go with
    /// the profile, as when an accepted challenge's answer comes after its
    /// list has closed. Home's Appearance would stay until Home closes it
    /// under the game, which is harmless while it is fully open. But the
    /// open cannot tell that it is: pushed 0.2 s after Appearance began to
    /// open, or 0.3 s after a tap outside it, the game got three sets of
    /// bar items (iOS 27.0). Told to close and waited for, it has gone
    /// either way. An open for another tab leaves what the tab on screen
    /// presents.
    private func showsItsGameInTheTabOnScreen(_ navigation: HeldNavigation) -> Bool {
        guard case .gameOpen(let route, _, _) = navigation else { return false }
        return route.rootView == main.rootView
    }

    /// Tells everything on screen of `kinds` to close that is not closing
    /// yet, and says whether there was any. With `tabsScreens`, also what a
    /// tab's screen presents: not what a screen inside a sheet does, which
    /// a game open leaves in place with its sheet. What a screen presents
    /// inside a presentation that goes is left to go with it, and has
    /// gone once that one has: Settings' Supporter sheet with Settings,
    /// an alert on New game with New game. Closing both would ask UIKit
    /// to dismiss a sheet that is already going. The window's own flags
    /// are not spared like that: every kind on screen has its flag
    /// cleared, so the Activity list inside the iPad's account sheet is
    /// told to close with the sheet. Its flag left set would name a list
    /// that is no longer there. The demo game over a tab's own screen
    /// closes for every open, a game open too: the open leaves that tab
    /// or pops that screen, and the window's root would present the demo
    /// again (`Presentation.demoGame`).
    private func closeWhatIsOnScreen(of kinds: Set<Presentation>, andOfTheTabsScreens tabsScreens: Bool) -> Bool {
        func isClosed(_ reported: ReportedPresentation) -> Bool {
            if kinds.contains(reported.presentation) { return true }
            guard reported.presentation == .demoGame || (tabsScreens && reported.presentation == .ofAScreen)
            else { return false }
            return reported.enclosing.map { presentationsOnScreen[$0] == nil } ?? true
        }
        func goes(_ id: UUID) -> Bool {
            guard let reported = presentationsOnScreen[id] else { return false }
            return closingPresentations.contains(id) || isClosed(reported)
                || reported.enclosing.map(goes) == true
        }
        let closes = presentationsOnScreen.filter { id, reported in
            isClosed(reported) && !closingPresentations.contains(id)
                && reported.enclosing.map(goes) != true
        }
        guard !closes.isEmpty else { return false }
        // An alert or a dialog reports only that it was told to close, and
        // one on a sheet that closes reports nothing more. So the open also
        // waits until the window presents nothing, which is how what goes
        // here leaves it.
        if presentationsOnScreen.contains(where: { $0.value.isDialog && goes($0.key) }) {
            dialogWaitDeadline = ProcessInfo.processInfo.systemUptime + Self.longestPresentationWait
        }
        closingPresentations.formUnion(closes.keys)
        // The outer sheet is still the only one told to dismiss. Its demo
        // must stay with it even if the window outlives the sheet's host.
        for (id, reported) in presentationsOnScreen {
            if let stopHandoff = reported.whenParentCloses, isInsideWhatIsClosing(id) { stopHandoff() }
        }
        let onScreen = kinds.intersection(presentationsOnScreen.values.map(\.presentation))
        if onScreen.contains(.activityList), main.activity != nil { main.activity = nil }
        if onScreen.contains(.newGame), home.showingNewGameView { home.showingNewGameView = false }
        if onScreen.contains(.accountSheet), main.accountSheet != nil { main.accountSheet = nil }
        if onScreen.contains(.settings) {
            if home.showingSettings { home.showingSettings = false }
            if home.showingPreferredSettings { home.showingPreferredSettings = false }
        }
        // What a screen presents closes as its own Done would.
        closes.values.forEach { $0.close?() }
        return true
    }

    /// Starts the wait for what is closing. Should some of it never report
    /// that it has gone, the open runs anyway.
    private func waitForWhatIsClosing() {
        let wait = UUID()
        presentationWait = wait
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.longestPresentationWait) { [weak self] in
            guard let self, self.presentationWait == wait else { return }
            // A sheet or a popover whose content never reports makes every
            // open that closes it wait this long, so say when it happens.
            // Only what was told to close is forgotten: what an open left
            // on screen is still there, and a later open that closes it
            // waits for it.
            let silent = self.closingPresentations.filter { self.presentationsOnScreen[$0] != nil }
            if !silent.isEmpty {
                Self.presentationLog.error(
                    "An open ran without \(silent.count) presentation(s) reporting that they had gone"
                )
            }
            for id in silent {
                self.presentationsOnScreen[id] = nil
                self.removePresentations(inside: id)
            }
            self.closingPresentations.removeAll()
            self.replayHeldNavigation()
        }
    }

    /// Whether an alert or a dialog that an open closed is still on its way
    /// out, by what the window presents. Past the longest wait the open
    /// runs anyway, and the app says so.
    private func aDialogIsStillGoing() -> Bool {
        guard let deadline = dialogWaitDeadline else { return false }
        if windowPresentsSomething?() == true {
            if ProcessInfo.processInfo.systemUptime < deadline { return true }
            Self.presentationLog.error("An open ran while the window still presented an alert or a dialog")
        }
        dialogWaitDeadline = nil
        return false
    }

    /// The open that waits for an alert or a dialog tries again shortly.
    private func askAboutTheDialogAgain() {
        let wait = UUID()
        presentationWait = wait
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dialogPoll) { [weak self] in
            guard let self, self.presentationWait == wait else { return }
            self.replayHeldNavigation()
        }
    }

    /// The window's cover lowered, or something an open waited for has gone.
    /// The app's latest tap wins; otherwise this window's latest internal
    /// open runs. Older taps are dropped. What runs waits again while the
    /// window still shows something that it closes.
    func replayHeldNavigation() {
        guard navigationHold?.isCovered != true else { return }   // covered again: keep both
        presentationWait = nil
        let tap = heldTap
        let internalNavigation = heldInternalNavigation
        heldTap = nil
        heldInternalNavigation = nil
        if let tap, navigationHold?.isLatest(tap.ticket) == true {
            handle(route: tap.route)
            return
        }
        switch internalNavigation {
        case .route(let route): handle(route: route)
        case .gameOpen(let route, let closesNewGame, let closesAccountSheet):
            requestGameOpen(route, closesNewGame: closesNewGame, closesAccountSheet: closesAccountSheet)
        case .activeGame(let game): goToActiveGame(game: game)
        case .messagesInbox: openMessagesInbox()
        case nil: break
        }
    }

    /// The window's views went away: it closed, or the system disconnected
    /// its scene. What it held is lost, so no later lowering replays it, and
    /// nothing it presented is on screen.
    func dropHeldNavigation() {
        heldTap = nil
        heldInternalNavigation = nil
        presentationsOnScreen.removeAll()
        closingPresentations.removeAll()
        presentationWait = nil
        dialogWaitDeadline = nil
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

    @Published var home = HomeViewParameters()
    @Published var main = MainViewParameters()
    @Published var publicGames = PublicGamesViewParameter()
    @Published var gameHistory = GameHistoryViewParameters()
    @Published private(set) var pendingGameOpen: PendingGameOpen?
    #if targetEnvironment(macCatalyst)
    @Published var requestsMacSettings = false
    #endif
    @Published private(set) var navigationResetID = UUID()
    private(set) var preservingActiveGameOnReset: RootView?

    static func instance(forSceneWithID sceneID: String) -> NavigationService {
        if let result = instances[sceneID] {
            return result
        } else {
            let result = NavigationService()
            instances[sceneID] = result
            return result
        }
    }
    
    static func appURL(rootView: RootView, game: Game? = nil, ogsGameId: Int? = nil) -> URL? {
        AppRoute(
            rootView: rootView,
            ogsGameID: game?.ogsID ?? ogsGameId
        )?.url()
    }

    /// Parses and applies an app URL in one place. Invalid or cross-environment
    /// URLs are ignored without disturbing the current navigation state.
    @discardableResult
    func handle(appURL: URL) -> Bool {
        guard let route = AppRoute(url: appURL) else { return false }
        #if MAIN_APP || TESTING
        if let hold = navigationHold, hold.isCovered {
            heldTap = (hold.nextTicket(), route)
            return true
        }
        #endif
        handle(route: route)
        return true
    }

    func handle(route: AppRoute) {
        #if MAIN_APP || TESTING
        if holdsInternal(.route(route)) { return }
        #endif
        #if targetEnvironment(macCatalyst)
        // Neither is a tab on the Mac. A Settings link raises the window.
        // Catalyst owns the About panel and opens it through the app menu.
        // A legacy link must not clear a game to select a nonexistent tab.
        if route.rootView == .settings {
            requestsMacSettings = true
            return
        }
        if route.rootView == .about { return }
        #endif
        dismissTrackedNavigation(
            preservingActiveGameIn: route.ogsGameID == nil
                ? nil
                : route.rootView
        )

        if route.ogsGameID == nil {
            main.rootView = route.rootView
        } else {
            requestGameOpen(route)
        }
    }

    /// Publishes a game-open request without applying the broad dismissal
    /// policy used for external URLs, so internal flows such as challenge
    /// acceptance keep the navigation they own. `closesNewGame` closes New
    /// game with the open, and `closesAccountSheet` the iPad's account
    /// sheet, so each waits with it while the window is covered.
    func requestGameOpen(_ route: AppRoute, closesNewGame: Bool = false, closesAccountSheet: Bool = false) {
        #if MAIN_APP || TESTING
        if holdsInternal(.gameOpen(route, closesNewGame: closesNewGame, closesAccountSheet: closesAccountSheet)) {
            return
        }
        #endif
        guard let ogsGameID = route.ogsGameID else { return }
        #if MAIN_APP || TESTING
        // The game opens in the window, so the Activity list over it goes
        // with the open, and waits with it while the window is covered.
        if main.activity != nil { main.activity = nil }
        #endif
        if closesNewGame { home.showingNewGameView = false }
        if closesAccountSheet { main.accountSheet = nil }

        main.rootView = route.rootView
        pendingGameOpen = PendingGameOpen(
            rootView: route.rootView,
            ogsGameID: ogsGameID
        )
    }

    /// Home owns the history branch, including a detail removed by multi-level Back.
    func closeGameHistory() {
        home.showingGameHistory = false
        gameHistory.activeGame = nil
    }

    func clearPendingGameOpen(id: UUID? = nil) {
        guard id == nil || pendingGameOpen?.id == id else { return }
        pendingGameOpen = nil
    }

    /// Shows a game the user picks on Home. It takes the place of an open
    /// still on its way there, such as a link's game being fetched, which
    /// would otherwise replace the pick when it arrives.
    func showHomeGame(_ game: Game, showsCarousel: Bool = true) {
        if pendingGameOpen?.rootView == .home { pendingGameOpen = nil }
        home.activeGameShowsCarousel = showsCarousel
        home.activeGame = game
    }

    /// Shows a game the user picks in Public games. Like a pick on Home, it
    /// takes the place of an open still on its way there.
    func showPublicGame(_ game: Game) {
        if pendingGameOpen?.rootView == .publicGames { pendingGameOpen = nil }
        publicGames.activeGame = game
    }

    private func dismissTrackedNavigation(
        preservingActiveGameIn rootView: RootView?
    ) {
        pendingGameOpen = nil

        #if MAIN_APP || TESTING
        main.activity = nil
        #endif
        main.accountSheet = nil

        if rootView != .home {
            home.activeGame = nil
            home.activeGameShowsCarousel = true
        }
        home.showingGameHistory = false
        home.showingNewGameView = false
        home.showingPreferredSettings = false
        home.showingSettings = false

        if rootView != .publicGames {
            publicGames.activeGame = nil
        }
        gameHistory.activeGame = nil

        // Publish after the tracked state is reset so each stack can remove
        // child destinations even when its existing game remains selected.
        preservingActiveGameOnReset = rootView
        navigationResetID = UUID()
    }
    
    #if MAIN_APP
    func navigateTo(rootView: RootView, game: Game? = nil, ogsGameId: Int? = nil) {
        if let url = NavigationService.appURL(rootView: rootView, game: game, ogsGameId: ogsGameId) {
            SystemPlatformServices.shared.open(url)
        }
    }
    #endif
    
    func goToActiveGame(game: Game) {
        #if MAIN_APP || TESTING
        if holdsInternal(.activeGame(game)) { return }
        #endif
        // Reuse Home's detail destination, including when another game is
        // already open. Clear pending routes so they cannot replace this tap.
        dismissTrackedNavigation(preservingActiveGameIn: .home)
        main.rootView = .home
        home.activeGameShowsCarousel = true
        home.activeGame = game
    }

    /// Shows Messages' inbox, for Activity's All messages. The window's
    /// sheets, New game and the Activity list close, and every stack pops,
    /// Messages' own too, so the inbox is on top; Home keeps its game, as it
    /// does when a game opens there. Waits while the window is covered.
    func openMessagesInbox() {
        #if MAIN_APP || TESTING
        if holdsInternal(.messagesInbox) { return }
        #endif
        dismissTrackedNavigation(preservingActiveGameIn: .home)
        main.rootView = .privateMessages
    }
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
    
    @ViewBuilder
    var navigationView : some View {
        if self == .privateMessages {
            PrivateMessagesView()
        } else {
            AppNavigationStack(rootView: self) { self.view }
        }
    }

    @ViewBuilder
    var view: some View {
        switch self {
        case .home:
            HomeView()
        case .publicGames:
            PublicGamesList()
        case .privateMessages:
            PrivateMessagesView()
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
                    Text("The web view is unavailable in offline UI tests.")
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
                            RootView.home.menuButton(currentView: $nav.main.rootView)
                            RootView.publicGames.menuButton(currentView: $nav.main.rootView)
                            if ogs.isLoggedIn {
                                RootView.privateMessages.menuButton(currentView: $nav.main.rootView)
                                Button {
                                    if let user = ogs.user { openPlayerProfile?(user) }
                                } label: {
                                    RootView.profile.label
                                }
                            }
                        }
                        #if !targetEnvironment(macCatalyst)
                        Section {
                            RootView.settings.menuButton(currentView: $nav.main.rootView)
                            RootView.about.menuButton(currentView: $nav.main.rootView)
                        }
                        #endif
                        Section {
                            RootView.browser.menuButton(currentView:$nav.main.rootView)
                            RootView.forums.menuButton(currentView: $nav.main.rootView)
                        }
                    }
                    label: {
                        Label("Navigation", systemImage: nav.main.rootView.systemImage)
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
        let place = activityPlaces.place(in: main.rootView)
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
    /// list pushed. The account sheet closes, as a game in the iPad Profile
    /// sheet can open its control's popover there. `closesNewGame` closes
    /// New game too.
    func openGame(_ gameID: Int, closesNewGame: Bool) {
        guard let route = AppRoute(rootView: .home, ogsGameID: gameID) else { return }
        requestGameOpen(route, closesNewGame: closesNewGame, closesAccountSheet: true)
    }
}

/// Who speaks a friendship action OGS confirmed in one window. A Messages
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
    /// Tells this window's navigation while the content of a sheet, a
    /// popover or a cover is on screen, so an open that closes it runs once
    /// it has gone (`NavigationService.Presentation`). For the content's
    /// root. `close` closes one whose state the navigation does not hold,
    /// as the demo game's.
    ///
    /// The content also takes `navigation` as its environment object. On the
    /// Mac a sheet's or a cover's content is built once before its
    /// presenter's environment reaches it, when the window's root or a
    /// screen inside another sheet, cover or popover presents it. An
    /// `AppNavigationStack` at the content's root reads the window's
    /// navigation in that first build, and the app stops if it is not
    /// there.
    func reportsPresentation(_ presentation: NavigationService.Presentation,
                             to navigation: NavigationService, whenParentCloses: (() -> Void)? = nil,
                             close: (() -> Void)? = nil) -> some View {
        modifier(PresentationReport(presentation: presentation, navigation: navigation,
                                    whenParentCloses: whenParentCloses, close: close))
            .environmentObject(navigation)
    }

    /// The same for a sheet or a popover that one screen presents
    /// (`NavigationService.Presentation.ofAScreen`): every `sheet` and
    /// `popover` that `reportsPresentation(_:to:)` does not cover. `close`
    /// closes it, as its own Done would. For the content's root, in any
    /// view: the window's navigation comes from the environment. Content
    /// with an `AppNavigationStack` at its root takes
    /// `reportsScreenPresentation(handingOver:close:)` instead.
    func reportsScreenPresentation(close: @escaping () -> Void) -> some View {
        modifier(PresentationReport(presentation: .ofAScreen, navigation: nil, close: close))
    }

    /// The same for one whose content has an `AppNavigationStack` at its
    /// root. It reports as `reportsScreenPresentation(close:)` does, and the
    /// content also takes `navigation` as its environment object, for the
    /// Mac's first build (`reportsPresentation(_:to:)`). `navigation` is the
    /// window's, from the presenting view's environment.
    func reportsScreenPresentation(handingOver navigation: NavigationService,
                                   close: @escaping () -> Void) -> some View {
        modifier(PresentationReport(presentation: .ofAScreen, navigation: nil, close: close))
            .environmentObject(navigation)
    }

    /// The same for an alert or a confirmation dialog that one screen
    /// presents. Neither has content whose appearance could report it, so
    /// this follows its flag: `isPresented` is what its own `isPresented`
    /// reads, and `close` clears that. For the view that presents it.
    func reportsScreenDialog(isPresented: Bool, close: @escaping () -> Void) -> some View {
        modifier(DialogReport(isPresented: isPresented, close: close))
    }

    /// Where the sheets and popovers of the screens inside report. For the
    /// window's root, and for what UIKit hosts outside its tree.
    func screenPresentationsReport(to navigation: NavigationService) -> some View {
        environment(\.presentationReports, PresentationReports(navigation: navigation, enclosing: nil))
    }

    /// Lets this window's navigation ask UIKit whether the window still
    /// presents anything (`NavigationService.windowPresentsSomething`). For
    /// the window's root.
    func readsPresentationWindow(for navigation: NavigationService) -> some View {
        background(PresentationWindowReader(navigation: navigation)
            .frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

/// Where the content of a sheet or a popover reports itself, and the
/// reported presentation it is inside.
struct PresentationReports: Equatable {
    /// None in previews and in scenes with no window root, where nothing
    /// reports.
    fileprivate(set) weak var navigation: NavigationService?
    fileprivate(set) var enclosing: UUID?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.navigation === rhs.navigation && lhs.enclosing == rhs.enclosing
    }
}

private struct PresentationReportsKey: EnvironmentKey {
    static let defaultValue = PresentationReports()
}

extension EnvironmentValues {
    var presentationReports: PresentationReports {
        get { self[PresentationReportsKey.self] }
        set { self[PresentationReportsKey.self] = newValue }
    }
}

private struct PresentationReport: ViewModifier {
    let presentation: NavigationService.Presentation
    /// The window's navigation where the presenter has it. A screen's own
    /// content takes the environment's.
    let navigation: NavigationService?
    var whenParentCloses: (() -> Void)? = nil
    let close: (() -> Void)?
    @Environment(\.presentationReports) private var reports
    @State private var id = UUID()

    func body(content: Content) -> some View {
        let navigation = navigation ?? reports.navigation
        let enclosing = reports.enclosing
        content
            .environment(\.presentationReports, PresentationReports(navigation: navigation, enclosing: id))
            .onAppear {
                navigation?.presentationAppeared(presentation, whenParentCloses: whenParentCloses,
                                                 id: id, inside: enclosing, close: close)
            }
            .onDisappear { navigation?.presentationDisappeared(id) }
    }
}

private struct DialogReport: ViewModifier {
    let isPresented: Bool
    let close: () -> Void
    @Environment(\.presentationReports) private var reports
    @State private var id = UUID()
    /// Ends the report with the view's state, should the view go while its
    /// flag is still set.
    @StateObject private var lifetime = ViewLifetime()

    func body(content: Content) -> some View {
        content.onChange(of: isPresented, initial: true) { _, isPresented in
            guard let navigation = reports.navigation else { return }
            let id = id
            if isPresented {
                navigation.presentationAppeared(.ofAScreen, id: id, inside: reports.enclosing, close: close,
                                                isDialog: true)
                lifetime.release = { [weak navigation] in navigation?.presentationDisappeared(id) }
            } else {
                navigation.presentationDisappeared(id)
                lifetime.release = nil
            }
        }
    }
}

/// A view of no size that hands the navigation its window.
private struct PresentationWindowReader: UIViewRepresentable {
    let navigation: NavigationService

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.navigation = navigation
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.navigation = navigation
        probe.tellNavigation()
    }

    final class Probe: UIView {
        weak var navigation: NavigationService?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tellNavigation()
        }

        func tellNavigation() {
            guard let window else { return }
            navigation?.windowPresentsSomething = { [weak window] in
                window?.rootViewController?.presentedViewController != nil
            }
        }
    }
}
#endif
