import Combine
import XCTest

/// Plays a window's views for the unit tests, which run in xctest, with no
/// host app and no window scene to run the app's screens in. Each test of a
/// fault (`NavigationTwinTests`, which says what the rewrite's steps are) is
/// written once against the probe, and as the navigation's rewrite takes the
/// views' part away, only the probe changes.
///
/// Since step 1.4 the window writes every stack an open or a pick changes,
/// and a list's game is a page of its stack, like a profile's: no view keeps
/// a record of its own in step with the stacks, so Back and UIKit's own pop
/// are final. Until step 2.1 Home and Public games fetch the game an open
/// asks for (`HomeView`, `PublicGamesList`), and the probe plays that. Since
/// step 1.3 the window loads a profile's game page itself, through the
/// probe's loader (`loads`).
///
/// Every action the probe takes ends as the views have acted on it
/// (`settleViews()`). A game it opens by its number is never at hand:
/// `answer(_:)` and `fail(_:)` end its load.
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
        /// A list's game route whose page has gone: it says it failed, with
        /// no Try again.
        case lostItsPage(StackRoute)
        /// Any other screen of the tab's stack.
        case screen(StackRoute)

        var description: String {
            switch self {
            case .root: "its root"
            case .game(let id): "game \(id)"
            case .loading(let id): "game \(id) loading"
            case .failed(let id): "game \(id) failed"
            case .lostItsPage(let route): "\(route) without its page"
            case .screen(let route): "\(route)"
            }
        }
    }

    let window: NavigationService
    /// The window's service, from which a profile's game pages take games.
    let service = OGSService.previewInstance()
    /// The window's loader of a profile's game pages.
    let loads = ControlledGameLoads()
    /// The tabs whose views SwiftUI has built.
    private var tabsWithViews: Set<RootView>
    /// The window's covering, when the test made one.
    private let covering: ProbeCovering?

    /// Each tab's path as its views last heard of it.
    private var pathHeard: [RootView: [StackRoute]] = [:]
    /// The tab that was selected as the views last acted.
    private var selectedHeard: RootView?
    /// The open each list took up last: Home's and Public games'.
    private var openTakenUp: [RootView: UUID] = [:]
    /// The opens whose games are being fetched, by the open.
    private var openFetches: [UUID: PendingGameOpen] = [:]
    /// The fetches Home and Public games started, by game.
    private var fetchesStarted: [Int: Int] = [:]
    /// The open whose game could not be fetched, as Home's alert says, while
    /// the alert is up.
    private(set) var homesAlert: UUID?

    /// A window with Home selected, whose `tabs` SwiftUI has built, every
    /// one unless the test says otherwise. A covered window has something
    /// over its screens, as a sheet, until the test says it went
    /// (`coverGoes()`).
    init(viewsOf tabs: Set<RootView> = Set(RootView.allCases), covered: Bool = false) {
        window = NavigationService()
        window.gameLoader = loads.loader
        tabsWithViews = tabs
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
        guard route.showsGameDetail else { return .screen(route) }
        switch stack.pages[route]?.content {
        case .shown(let game)?: return game.ogsID.map(Shows.game) ?? .screen(route)
        case .loading(let id)?: return .loading(id)
        case .failed(let id)?: return .failed(id)
        // A route on the stack with no page says it failed (`GameRouteScreen`):
        // a profile's game with Try again, a list's game without it.
        case nil:
            if case .game(let id) = route { return .failed(id) }
            return .lostItsPage(route)
        }
    }

    /// How many loads of `gameID`'s game were started, by a list or by the
    /// window.
    func loads(of gameID: Int) -> Int { fetchesStarted[gameID, default: 0] + loads.loads(of: gameID) }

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
        window.goToActiveGame(game: Self.game(gameID))
        settleViews()
    }

    /// Whether the window still keeps a record of `gameID`'s game in `tab`,
    /// on screen or not: a page of the tab's stack, the only record there is
    /// since step 1.4.
    func remembers(_ gameID: Int, in tab: RootView) -> Bool {
        window.stack(for: tab).pages.values.contains { $0.gameID == gameID }
    }

    /// The game being loaded for `gameID` comes.
    func answer(_ gameID: Int) {
        let game = Self.game(gameID)
        for (id, open) in openFetches where open.ogsGameID == gameID {
            openFetches[id] = nil
            if window.pendingGameOpen?.id == id { window.finishGameOpen(open, with: game) }
        }
        loads.answer(gameID, with: game)
        settleViews()
    }

    /// The game being loaded for `gameID` could not be loaded.
    func fail(_ gameID: Int) {
        for (id, open) in openFetches where open.ogsGameID == gameID {
            openFetches[id] = nil
            if open.rootView != .home {
                window.clearPendingGameOpen(id: id)
            } else if window.gameOpenToFetch(in: .home)?.id == id {
                // Home says so in an alert over its list and keeps the open.
                homesAlert = id
            }
        }
        loads.fail(gameID)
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
        window.select(tab)
        settleViews()
    }

    /// The person picks `gameID`'s game in `tab`'s list: Home's or Public
    /// games'.
    func pick(_ gameID: Int, in tab: RootView = .home) {
        let game = Self.game(gameID)
        switch tab {
        case .home: window.showHomeGame(game)
        case .publicGames: window.showPublicGame(game)
        default: XCTFail("\(tab) has no list of games")
        }
        settleViews()
    }

    /// The person opens Game history from Home's list.
    func openGameHistory() {
        window.stack(for: .home).present(.gameHistory)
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

    /// The Back button, or a swipe: SwiftUI takes the top screen off `tab`'s
    /// stack. Until step 1.4 a list's binding then cleared its slot, before
    /// or after the list appeared again (78c14b84).
    func back(in tab: RootView) {
        let stack = window.stack(for: tab)
        guard !stack.path.isEmpty else { return }
        stack.back()
        settleViews()
    }

    /// UIKit's pop to the root as the person chooses the tab already
    /// selected: SwiftUI empties `tab`'s stack. Until step 1.4 a layout
    /// inside the pop could bring the list back before its binding heard
    /// that its route went, and the binding put the route back, as on the
    /// Duo's sidebar (6ff030bb).
    func popToRoot(in tab: RootView) {
        window.stack(for: tab).backToRoot()
        settleViews()
    }

    // MARK: The views

    /// SwiftUI builds `tab`'s views anew while the tab's stack stays. No
    /// rebuild the app makes today does this for Home or Public games: a
    /// new account builds only Messages' and Profile's views again, and the
    /// window empties those stacks first, and a window that comes back
    /// started its stacks over as it closed
    /// (`NavigationService.windowClosed()`). It checks who owns what the views
    /// did: the new views' state is new and they appear, and a list's own
    /// Task, such as Home's fetch, runs on, as does a page's load, the
    /// window's.
    func buildViewsAgain(of tab: RootView) {
        tabsWithViews.insert(tab)
        openTakenUp[tab] = nil
        pathHeard[tab] = nil
        settleViews()
    }

    /// SwiftUI no longer runs `tab`'s views, so nothing of theirs acts or
    /// reports, as before they are built.
    func dropViews(of tab: RootView) {
        tabsWithViews.remove(tab)
        openTakenUp[tab] = nil
        pathHeard[tab] = nil
        settleViews()
    }

    /// The views of the tabs that SwiftUI has built act on what changed,
    /// update after update until they change nothing more.
    func settleViews() {
        var updates = 0
        while settleOnce(), updates < 8 { updates += 1 }
        XCTAssertLessThan(updates, 8, "The probe's views never settled")
    }

    /// One update of the views, which says whether they changed anything:
    /// Home and Public games take up a game opened in them, and the list on
    /// top of the selected tab, if it was not on screen before, appears
    /// again.
    private func settleOnce() -> Bool {
        let before = snapshot()
        let selected = window.rootView
        for tab in RootView.allCases where tabsWithViews.contains(tab) {
            let stack = window.stack(for: tab)
            let heard = pathHeard[tab]
            let appears = tab == selected
                && (heard == nil || selectedHeard != tab || heard?.last != stack.path.last)
            if tab == .home || tab == .publicGames {
                takeUpOpen(in: tab, listAppears: appears && stack.path.isEmpty)
            }
            pathHeard[tab] = stack.path
        }
        selectedHeard = selected
        return snapshot() != before
    }

    /// What the views act on, to tell when they are done.
    private struct Snapshot: Equatable {
        let paths: [[StackRoute]]
        let games: [[Int?]]
        let open: UUID?
    }

    private func snapshot() -> Snapshot {
        Snapshot(
            paths: RootView.allCases.map { window.stack(for: $0).path },
            games: RootView.allCases.map { tab in
                let stack = window.stack(for: tab)
                return stack.path.map { stack.pages[$0]?.gameID }
            },
            open: window.pendingGameOpen?.id
        )
    }

    /// Home and Public games take up a game opened in their tab once. It
    /// must be fetched, and clears the screens over the list, if the open
    /// says so, while it loads. A newer open, or none to fetch, ends the
    /// fetch before it and takes Home's alert away. As the list appears
    /// again, an open under way carries on, and one whose fetch failed
    /// starts over (c3e84ff4).
    private func takeUpOpen(in tab: RootView, listAppears: Bool) {
        let open = window.gameOpenToFetch(in: tab)
        if let open, openTakenUp[tab] == open.id, !listAppears || openFetches[open.id] != nil { return }
        if let previous = openTakenUp[tab], previous != open?.id { openFetches[previous] = nil }
        openTakenUp[tab] = open?.id
        if tab == .home { homesAlert = nil }
        guard let open else { return }
        window.stack(for: tab).clearTab(for: open)
        openFetches[open.id] = open
        fetchesStarted[open.ogsGameID, default: 0] += 1
    }

    static func game(_ id: Int) -> Game {
        Game(width: 9, height: 9, blackName: "Black", whiteName: "White", gameId: .OGS(id))
    }
}

/// What covers a probe's window, such as a sheet. It stays until the test
/// says that it has gone, and the window looks at it when it asks to: for
/// the open that waits, and for a page's answer that waits while it moves.
@MainActor
private final class ProbeCovering: WindowPresentations {
    private(set) var names = ["A sheet"]
    private(set) var isMoving = false
    let screenLeaves = false
    private var nextLooks: [() -> Void] = []

    func dismiss(animated: Bool) { isMoving = true }

    func looksAgain(_ look: @escaping () -> Void) { nextLooks.append(look) }

    /// UIKit took everything away, and the window looks until it knows.
    func goes() {
        names = []
        isMoving = false
        for _ in 0..<NavigationService.emptyLooksInARow {
            let looks = nextLooks
            nextLooks = []
            guard !looks.isEmpty else { return }
            looks.forEach { $0() }
        }
    }
}

/// A window's game loader for tests (`NavigationService.gameLoader`): each
/// load waits until the test answers it, and says when it ends unanswered.
final class ControlledGameLoads {
    /// The game of each load started, in order.
    private(set) var started: [Int] = []
    /// The game of each load that ended before it was answered, in order.
    private(set) var cancelled: [Int] = []
    /// The loads that wait for an answer.
    private var waiting: [(gameID: Int, subject: PassthroughSubject<Game, Error>)] = []

    var loader: GameLoader {
        GameLoader { [weak self] gameID in
            guard let self else { return Empty().eraseToAnyPublisher() }
            let subject = PassthroughSubject<Game, Error>()
            self.started.append(gameID)
            self.waiting.append((gameID, subject))
            return subject
                .handleEvents(receiveCancel: { [weak self, weak subject] in
                    guard let self, let subject,
                          let index = self.waiting.firstIndex(where: { $0.subject === subject }) else { return }
                    self.waiting.remove(at: index)
                    self.cancelled.append(gameID)
                })
                .eraseToAnyPublisher()
        }
    }

    /// How many loads of `gameID`'s game were started.
    func loads(of gameID: Int) -> Int { started.filter { $0 == gameID }.count }

    /// Every load of `gameID`'s game that waits gets `game`.
    func answer(_ gameID: Int, with game: Game) {
        for subject in take(gameID) {
            subject.send(game)
            subject.send(completion: .finished)
        }
    }

    /// Every load of `gameID`'s game that waits fails.
    func fail(_ gameID: Int) {
        for subject in take(gameID) { subject.send(completion: .failure(URLError(.notConnectedToInternet))) }
    }

    private func take(_ gameID: Int) -> [PassthroughSubject<Game, Error>] {
        let taken = waiting.filter { $0.gameID == gameID }.map(\.subject)
        waiting.removeAll { $0.gameID == gameID }
        return taken
    }
}

// MARK: What the tests read and write of a window's stacks

/// What the unit tests read of a window's lists' games. Since step 1.4 each
/// is the page of its route on a tab's stack, which keeps it only while the
/// route is on the stack: no window keeps a game of its own.
extension NavigationService {
    /// The game Home's route shows, on top of Home's stack or under others.
    var homesGame: Game? { stack(for: .home).pages[.homeGame]?.game }
    /// Whether Home's game offers the picker of the user's games; nil while
    /// Home's route is not on Home's stack.
    var homesGameShowsCarousel: Bool? { stack(for: .home).pages[.homeGame]?.showsCarousel }
    /// The game Public games' route shows.
    var publicGamesGame: Game? { stack(for: .publicGames).pages[.publicGame]?.game }
    /// The game that Game history's route shows, on Home's stack.
    var historysGame: Game? { stack(for: .home).pages[.historyGame]?.game }
}

extension StackRouter {
    /// Back, or a swipe back, as SwiftUI writes it: the screen on top went.
    func back(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(path.isEmpty, "There is a screen to go back from", file: file, line: line)
        swiftUIWrites(Array(path.dropLast()))
    }

    /// UIKit's own pop to the root, as SwiftUI writes it: every screen went.
    func backToRoot() {
        swiftUIWrites([])
    }

    /// Pushes `route` as the views and the window used to before step 1.4,
    /// for tests whose stacks only need the route there: Home's and Public
    /// games' game, and Game history, take the place of every screen, and any
    /// other route goes over them. A game's route comes with a page that
    /// shows `game`, or a game of the route's own id, as it does in the app
    /// (`put(_:showsCarousel:at:_:by:)`). A route the path holds stays where
    /// it is.
    func push(_ route: StackRoute, showing game: Game? = nil) {
        guard route.showsGameDetail else { return present(route) }
        guard !path.contains(route) else { return }
        let id: Int = if case .game(let id) = route { id } else { 1 }
        let shown = game ?? Game(width: 9, height: 9, blackName: "Black", whiteName: "White", gameId: .OGS(id))
        switch route {
        case .homeGame, .publicGame: put(.shown(shown), at: route, .alone, by: .test)
        default: put(.shown(shown), at: route, .onTop, by: .test)
        }
    }
}
