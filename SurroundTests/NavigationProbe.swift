import XCTest

/// Plays a window's views for the unit tests, which run in xctest, with no
/// host app and no window scene to run the app's screens in. Each test of a
/// fault (`NavigationTwinTests`, which says what the rewrite's steps are) is
/// written once against the probe, and as the navigation's rewrite takes the
/// views' part away, only the probe changes.
///
/// Until step 1.4 the list views keep the window's game slots and its stacks
/// in step (`StackDestinationBinding`), each tab's stack resets as the window
/// says (`navigationResetID`), and each goes back to Home's or Public games'
/// game as an open for that tab comes (`StackHost`). Until step 2.1 Home and
/// Public games fetch the game an open asks for (`HomeView`,
/// `PublicGamesList`), and until step 1.3 a profile's game page loads its own
/// game (`StackGameDestination`). The probe does all of that by hand. On Back
/// a list's binding hears that its route has gone before the list, appearing
/// again, acts on what its slot holds (78c14b84). In UIKit's own pop, a
/// layout can bring the list back first, the order that let 6ff030bb
/// through, and the probe plays that order for it.
///
/// Every action the probe takes ends as the views have acted on it
/// (`settleViews()`). The games it opens are never at hand unless a test
/// says so (`hasAtHand(_:)`); `answer(_:)` and `fail(_:)` end their loads.
@MainActor
final class NavigationProbe {
    /// What a tab shows.
    enum Shows: Equatable, CustomStringConvertible {
        /// The tab's root, such as Home's list, with nothing over it.
        case root
        /// A game's page, showing its game.
        case game(Int)
        /// A game's page, loading its game.
        case loading(Int)
        /// A game's page whose game could not be loaded.
        case failed(Int)
        /// Any other screen of the tab's stack.
        case screen(StackRoute)

        var description: String {
            switch self {
            case .root: "its root"
            case .game(let id): "game \(id)"
            case .loading(let id): "game \(id) loading"
            case .failed(let id): "game \(id) failed"
            case .screen(let route): "\(route)"
            }
        }
    }

    let window: NavigationService
    /// The window's service, from which a profile's game pages take games.
    let service = OGSService.previewInstance()
    /// The tabs whose views SwiftUI has built.
    private var tabsWithViews: Set<RootView>
    /// The window's covering, when the test made one.
    private let covering: ProbeCovering?

    /// The last reset the stacks heard of.
    private var resetHeard: UUID
    /// The last open the stacks heard of.
    private var openHeard: UUID?
    /// Each tab's path as its views last heard of it.
    private var pathHeard: [RootView: [StackRoute]] = [:]
    /// The tab that was selected as the views last acted.
    private var selectedHeard: RootView?
    /// The value each list's binding last acted on.
    private var actedOn: [StackRoute: Bool] = [:]
    /// The open each list took up last: Home's and Public games'.
    private var openTakenUp: [RootView: UUID] = [:]
    /// The opens whose games are being fetched, by the open.
    private var openFetches: [UUID: PendingGameOpen] = [:]
    /// The open whose fetch failed, as Home's alert over its list says.
    private var homesFailedOpen: PendingGameOpen?
    /// The tabs whose bindings hear of a route going before their lists act
    /// again: those the system's Back just went back in.
    private var departuresFirst: Set<RootView> = []
    /// The game pages on screen whose loads are under way.
    private var pageLoads: Set<PageLoad> = []
    /// The game pages whose loads failed.
    private var failedPages: Set<PageLoad> = []
    /// The loads started, by game.
    private var loadsStarted: [Int: Int] = [:]
    /// The games the window's service already has.
    private var gamesAtHand: [Int: Game] = [:]

    private struct PageLoad: Hashable {
        let tab: RootView
        let gameID: Int
    }

    /// A window with Home selected, whose `tabs` SwiftUI has built, every
    /// one unless the test says otherwise. A covered window has something
    /// over its screens, as a sheet, until the test says it went
    /// (`coverGoes()`).
    init(viewsOf tabs: Set<RootView> = Set(RootView.allCases), covered: Bool = false) {
        window = NavigationService()
        tabsWithViews = tabs
        resetHeard = window.navigationResetID
        if covered {
            let covering = ProbeCovering()
            window.windowPresentations = covering
            window.looksAgain = covering.looksAgain
            self.covering = covering
        } else {
            covering = nil
        }
        settleViews()
    }

    // MARK: What the window shows

    /// What `tab` shows on top of its stack.
    func shows(_ tab: RootView) -> Shows {
        let stack = window.stack(for: tab)
        guard let route = stack.path.last else { return .root }
        switch route {
        case .homeGame:
            return window.home.activeGame?.ogsID.map(Shows.game) ?? .screen(route)
        case .publicGame:
            return window.publicGames.activeGame?.ogsID.map(Shows.game) ?? .screen(route)
        case .historyGame:
            return window.gameHistory.activeGame?.ogsID.map(Shows.game) ?? .screen(route)
        case .game(let id):
            if stack.games[id] != nil { return .game(id) }
            return failedPages.contains(PageLoad(tab: tab, gameID: id)) ? .failed(id) : .loading(id)
        default:
            return .screen(route)
        }
    }

    /// How many loads of `gameID`'s game were started.
    func loads(of gameID: Int) -> Int { loadsStarted[gameID, default: 0] }

    /// Whether an open of the window's own waits for the window to be
    /// cleared.
    var anOpenWaits: Bool { window.heldInternalNavigation != nil }

    // MARK: Opens

    /// A link, a notification or a widget opens `gameID`'s game in `tab`.
    func link(to gameID: Int, in tab: RootView = .home) {
        guard let route = AppRoute(rootView: tab, ogsGameID: gameID) else {
            XCTFail("\(tab) has no game route")
            return
        }
        window.handle(route: route)
        settleViews()
    }

    /// An accepted challenge opens its new game, on Home.
    func accept(_ gameID: Int) {
        guard let route = AppRoute(rootView: .home, ogsGameID: gameID) else {
            XCTFail("Home has no game route")
            return
        }
        window.requestGameOpen(route)
        settleViews()
    }

    /// The control's chip, or a row of Activity, opens `gameID`'s game,
    /// which the window has (`goToActiveGame`).
    func chip(to gameID: Int) {
        window.goToActiveGame(game: gamesAtHand[gameID] ?? Self.game(gameID))
        settleViews()
    }

    /// The window's service has `gameID`'s game, so an open shows it at once.
    func hasAtHand(_ gameID: Int) {
        gamesAtHand[gameID] = Self.game(gameID)
    }

    /// Whether the window still keeps a record of `gameID`'s game in `tab`,
    /// on screen or not: one of the slots of Home's or Public games', or a
    /// game of the tab's stack.
    func remembers(_ gameID: Int, in tab: RootView) -> Bool {
        switch tab {
        case .home:
            if window.home.activeGame?.ogsID == gameID || window.gameHistory.activeGame?.ogsID == gameID {
                return true
            }
        case .publicGames:
            if window.publicGames.activeGame?.ogsID == gameID { return true }
        default:
            break
        }
        return window.stack(for: tab).games[gameID] != nil
    }

    /// The game being loaded for `gameID` comes.
    func answer(_ gameID: Int) {
        let game = gamesAtHand[gameID] ?? Self.game(gameID)
        for (id, open) in openFetches where open.ogsGameID == gameID {
            openFetches[id] = nil
            if window.pendingGameOpen?.id == id { window.finishGameOpen(open, with: game) }
        }
        for load in pageLoads where load.gameID == gameID {
            pageLoads.remove(load)
            window.stack(for: load.tab).updateGame(game, for: gameID)
        }
        settleViews()
    }

    /// The game being loaded for `gameID` could not be loaded.
    func fail(_ gameID: Int) {
        for (id, open) in openFetches where open.ogsGameID == gameID {
            openFetches[id] = nil
            guard window.pendingGameOpen?.id == id else { continue }
            switch open.rootView {
            case .home: homesFailedOpen = open
            default: window.clearPendingGameOpen(id: id)
            }
        }
        for load in pageLoads where load.gameID == gameID {
            pageLoads.remove(load)
            failedPages.insert(load)
        }
        settleViews()
    }

    /// What covered the window has gone, and the window looks until it knows.
    func coverGoes() {
        guard let covering else {
            XCTFail("The window was not covered")
            return
        }
        covering.goes()
        settleViews()
    }

    // MARK: The person's own actions

    /// The person chooses `tab`.
    func select(_ tab: RootView) {
        window.main.rootView = tab
        settleViews()
    }

    /// The person picks `gameID`'s game in `tab`'s list: Home's or Public
    /// games'.
    func pick(_ gameID: Int, in tab: RootView = .home) {
        let game = gamesAtHand[gameID] ?? Self.game(gameID)
        switch tab {
        case .home: window.showHomeGame(game)
        case .publicGames: window.showPublicGame(game)
        default: XCTFail("\(tab) has no list of games")
        }
        settleViews()
    }

    /// The person opens Game history from Home's list.
    func openGameHistory() {
        window.home.showingGameHistory = true
        settleViews()
    }

    /// The person opens a player's profile on `tab`'s stack.
    func openProfile(_ playerID: Int, in tab: RootView) {
        window.stack(for: tab).openProfile(playerID: playerID)
        settleViews()
    }

    /// The person picks `gameID`'s game on a profile in `tab`'s stack.
    func pickOnAProfile(_ gameID: Int, in tab: RootView) {
        window.stack(for: tab).openGame(gameID: gameID, using: window, service: service)
        settleViews()
    }

    /// The Back button: SwiftUI takes the top screen off `tab`'s stack, and
    /// a binding hears that its route went before its list, appearing
    /// again, acts (`StackDestinationBinding`). A swipe shows the list
    /// first, with the route still on the stack, which ends the same way
    /// for the bindings.
    func back(in tab: RootView) {
        let stack = window.stack(for: tab)
        guard !stack.path.isEmpty else { return }
        stack.path.removeLast()
        departuresFirst.insert(tab)
        settleViews()
    }

    /// UIKit's pop to the root as the person chooses the tab already
    /// selected: SwiftUI empties `tab`'s stack. A layout inside the pop can
    /// bring the list back before its binding hears that its route went, as
    /// the Duo's sidebar did (6ff030bb). The Duo's container no longer lays
    /// out there, but nothing else rules it out, and the probe plays it.
    func popToRoot(in tab: RootView) {
        window.stack(for: tab).path = []
        settleViews()
    }

    // MARK: The views

    /// SwiftUI builds `tab`'s views anew while the tab's stack stays. No
    /// rebuild the app makes today does this for Home or Public games: a
    /// new account builds only Messages' and Profile's views again, and the
    /// window empties those stacks first, and a window that comes back has
    /// lost all its views, so its stacks started over
    /// (`StackRouter.removeHost(_:)`). It checks who owns what the views
    /// did: the new views' state is new and they appear, a list's own
    /// Task, such as Home's fetch, runs on, and a page's load, a task of its
    /// view, ends.
    func buildViewsAgain(of tab: RootView) {
        tabsWithViews.insert(tab)
        openTakenUp[tab] = nil
        if tab == .home { homesFailedOpen = nil }
        pathHeard[tab] = nil
        pageLoads = pageLoads.filter { $0.tab != tab }
        failedPages = failedPages.filter { $0.tab != tab }
        settleViews()
    }

    /// SwiftUI no longer runs `tab`'s views, so nothing of theirs acts or
    /// reports, as before they are built.
    func dropViews(of tab: RootView) {
        tabsWithViews.remove(tab)
        openTakenUp[tab] = nil
        pathHeard[tab] = nil
        pageLoads = pageLoads.filter { $0.tab != tab }
        settleViews()
    }

    /// The views of the tabs that SwiftUI has built act on what changed,
    /// update after update until they change nothing more, and the game
    /// page on screen loads its game.
    func settleViews() {
        var updates = 0
        while settleOnce(), updates < 8 { updates += 1 }
        XCTAssertLessThan(updates, 8, "The probe's views never settled")
        updatePageLoads()
    }

    /// One update of the views, which says whether they changed anything:
    /// - Each stack resets as the window says, and goes back to Home's or
    ///   Public games' game as an open for that tab comes.
    /// - Home and Public games take up a game opened in them.
    /// - The view that appears on top of the selected tab, if it was not on
    ///   screen before, acts on its bindings with what their slots hold now
    ///   (`onChange(initial: true)`).
    /// - Each binding acts on a change of its slot.
    /// - Only then does each binding hear of its route going from the stack,
    ///   unless Back just went back in the tab, when it hears first.
    private func settleOnce() -> Bool {
        let before = snapshot()
        let selected = window.main.rootView
        let tabs = RootView.allCases.filter(tabsWithViews.contains)
        if window.navigationResetID != resetHeard {
            resetHeard = window.navigationResetID
            for tab in tabs { window.stack(for: tab).reset(in: tab, using: window) }
        }
        if window.pendingGameOpen?.id != openHeard {
            openHeard = window.pendingGameOpen?.id
            for tab in tabs {
                switch window.pendingGameOpen?.rootView {
                case .home: window.stack(for: tab).returnTo(.homeGame)
                case .publicGames: window.stack(for: tab).returnTo(.publicGame)
                default: break
                }
            }
        }
        for tab in tabs {
            let stack = window.stack(for: tab)
            let heard = pathHeard[tab]
            let appears = tab == selected
                && (heard == nil || selectedHeard != tab || heard?.last != stack.path.last)
            // After Back the bindings hear first, before the list does anything.
            var earlier = heard ?? []
            if departuresFirst.remove(tab) != nil {
                hearDepartures(in: tab, since: earlier)
                earlier = stack.path
            }
            if tab == .home || tab == .publicGames {
                takeUpOpen(in: tab, listAppears: appears && stack.path.isEmpty)
            }
            // Game history's view goes with its route, and a new one acts afresh.
            if tab == .home, !stack.path.contains(.gameHistory) { actedOn[.historyGame] = nil }
            let bindings = bindings(in: tab, path: stack.path)
            if appears {
                for binding in bindings where binding.view == stack.path.last {
                    stack.follow(binding.isPresented, of: binding.route, in: tab, using: window)
                    actedOn[binding.route] = binding.isPresented
                }
            }
            for binding in bindings where actedOn[binding.route] != binding.isPresented {
                stack.follow(binding.isPresented, of: binding.route, in: tab, using: window)
                actedOn[binding.route] = binding.isPresented
            }
            hearDepartures(in: tab, since: earlier)
            pathHeard[tab] = stack.path
        }
        selectedHeard = selected
        return snapshot() != before
    }

    /// Each binding of `tab`'s views whose route was on the stack `earlier`,
    /// and is no longer, hears that it went and clears its slot.
    private func hearDepartures(in tab: RootView, since earlier: [StackRoute]) {
        let path = window.stack(for: tab).path
        for binding in bindings(in: tab, path: earlier)
        where earlier.contains(binding.route) && !path.contains(binding.route) {
            binding.close()
        }
    }

    /// What the views act on, to tell when they are done.
    private struct Snapshot: Equatable {
        let paths: [[StackRoute]]
        let slots: [Bool]
        let open: UUID?
    }

    private func snapshot() -> Snapshot {
        Snapshot(
            paths: RootView.allCases.map { window.stack(for: $0).path },
            slots: [window.home.activeGame != nil, window.home.showingGameHistory,
                    window.gameHistory.activeGame != nil, window.publicGames.activeGame != nil],
            open: window.pendingGameOpen?.id
        )
    }

    private struct Binding {
        /// The route on top of which its view draws: nil for a list.
        let view: StackRoute?
        let route: StackRoute
        let isPresented: Bool
        let close: () -> Void
    }

    /// The bindings of `tab`'s list views, as they are with `path`: Home's
    /// game and Game history in Home's list, Game history's own game while
    /// Game history is on Home's stack, and Public games' game in its list.
    private func bindings(in tab: RootView, path: [StackRoute]) -> [Binding] {
        let window = window
        switch tab {
        case .home:
            var bindings = [
                Binding(view: nil, route: .homeGame, isPresented: window.home.activeGame != nil) {
                    window.home.activeGame = nil
                    window.home.activeGameShowsCarousel = true
                },
                Binding(view: nil, route: .gameHistory, isPresented: window.home.showingGameHistory) {
                    window.closeGameHistory()
                },
            ]
            if path.contains(.gameHistory) {
                bindings.append(Binding(
                    view: .gameHistory, route: .historyGame, isPresented: window.gameHistory.activeGame != nil
                ) {
                    window.gameHistory.activeGame = nil
                })
            }
            return bindings
        case .publicGames:
            return [Binding(view: nil, route: .publicGame, isPresented: window.publicGames.activeGame != nil) {
                window.publicGames.activeGame = nil
            }]
        default:
            return []
        }
    }

    /// Home and Public games take up a game opened in their tab once. One
    /// at hand shows at once; one that must be fetched clears the screens
    /// over the list, if the open says so, while it loads. A newer open, or
    /// none, ends the one before. As the list appears again, an open under
    /// way carries on, and one whose fetch failed starts over (c3e84ff4).
    private func takeUpOpen(in tab: RootView, listAppears: Bool) {
        let open = window.pendingGameOpen?.rootView == tab ? window.pendingGameOpen : nil
        guard let open else {
            openTakenUp[tab] = nil
            if tab == .home { homesFailedOpen = nil }
            return
        }
        if openTakenUp[tab] == open.id, !listAppears || openFetches[open.id] != nil { return }
        if let previous = openTakenUp[tab], previous != open.id { openFetches[previous] = nil }
        openTakenUp[tab] = open.id
        if tab == .home { homesFailedOpen = nil }
        if let game = gamesAtHand[open.ogsGameID] {
            window.finishGameOpen(open, with: game)
            return
        }
        window.stack(for: tab).clearTab(for: open, using: window)
        openFetches[open.id] = open
        loadsStarted[open.ogsGameID, default: 0] += 1
    }

    /// The game page on top of the selected tab's stack is on screen: it
    /// loads its game while it has none, unless its load failed. A page
    /// that goes from the screen ends its load (`.task(id:)`).
    private func updatePageLoads() {
        let selected = window.main.rootView
        var onScreen: PageLoad?
        if tabsWithViews.contains(selected),
           case .game(let id) = window.stack(for: selected).path.last,
           window.stack(for: selected).games[id] == nil {
            onScreen = PageLoad(tab: selected, gameID: id)
        }
        pageLoads = pageLoads.filter { $0 == onScreen }
        failedPages = failedPages.filter { window.stack(for: $0.tab).path.contains(.game($0.gameID)) }
        if let onScreen, !pageLoads.contains(onScreen), !failedPages.contains(onScreen) {
            pageLoads.insert(onScreen)
            loadsStarted[onScreen.gameID, default: 0] += 1
        }
    }

    static func game(_ id: Int) -> Game {
        Game(width: 9, height: 9, blackName: "Black", whiteName: "White", gameId: .OGS(id))
    }
}

/// What covers a probe's window, such as a sheet. It stays until the test
/// says that it has gone, and the window looks at it when it asks to.
@MainActor
private final class ProbeCovering: WindowPresentations {
    private(set) var names = ["A sheet"]
    private(set) var isMoving = false
    private var nextLook: (() -> Void)?

    func dismiss(animated: Bool) { isMoving = true }

    func looksAgain(_ look: @escaping () -> Void) { nextLook = look }

    /// UIKit took everything away, and the window looks until it knows.
    func goes() {
        names = []
        isMoving = false
        for _ in 0..<NavigationService.emptyLooksInARow {
            guard let look = nextLook else { return }
            nextLook = nil
            look()
        }
    }
}
