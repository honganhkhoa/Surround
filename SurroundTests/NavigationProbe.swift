import Combine
import XCTest

/// Drives a window's navigation in the unit tests, which run in xctest, with
/// no host app and no window scene to run the app's screens in. It says what
/// comes, a link, a server's answer or the person's own action, in the words
/// of the tests of its faults (`NavigationTwinTests`), and what each tab
/// shows then.
///
/// The window writes every stack, and loads each page's game itself, through
/// the probe's loader (`loads`). So a probe has no views, and everything it
/// shows comes about without any.
///
/// A game it opens by its number is at hand only if the test says so
/// (`ControlledGameLoads.atHand`); `answer(_:)` and `fail(_:)` end the load
/// of any other.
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
    /// The window's loader of its game pages.
    let loads = ControlledGameLoads()
    /// The window's covering, when the test made one.
    private let covering: ProbeCovering?

    /// A window with Home selected. A covered window has something over its
    /// screens, as a sheet, until the test says it went (`coverGoes()`).
    init(covered: Bool = false) {
        window = NavigationService()
        window.gameLoader = loads.loader
        if covered {
            let covering = ProbeCovering()
            window.windowPresentations = covering
            window.looksAgain = covering.looksAgain
            window.tabChange = TabChangeClock { $0() }
            self.covering = covering
        } else {
            covering = nil
        }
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

    /// How many loads of `gameID`'s game the window started.
    func loads(of gameID: Int) -> Int { loads.loads(of: gameID) }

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
    }

    /// An accepted challenge opens its new game, on Home.
    func accept(_ gameID: Int) {
        guard let route = AppRoute(rootView: .home, ogsGameID: gameID) else {
            XCTFail("Home has no game route")
            return
        }
        window.requestGameOpen(route)
    }

    /// The control's chip, or a row of Activity, opens `gameID`'s game,
    /// which the window has (`goToActiveGame`).
    func chip(to gameID: Int) {
        window.goToActiveGame(game: Self.game(gameID))
    }

    /// Whether the window still keeps a record of `gameID`'s game in `tab`,
    /// on screen or not: a page of the tab's stack, the only record there is.
    func remembers(_ gameID: Int, in tab: RootView) -> Bool {
        window.stack(for: tab).pages.values.contains { $0.gameID == gameID }
    }

    /// The game being loaded for `gameID` comes.
    func answer(_ gameID: Int) {
        loads.answer(gameID, with: Self.game(gameID))
    }

    /// The game being loaded for `gameID` could not be loaded.
    func fail(_ gameID: Int) {
        loads.fail(gameID)
    }

    /// What covered the window has gone, and the window looks until it knows.
    func coverGoes() {
        guard let covering else {
            XCTFail("The window was not covered")
            return
        }
        covering.goes()
    }

    // MARK: The person's own actions

    /// The person chooses `tab`.
    func select(_ tab: RootView) {
        window.select(tab)
    }

    /// `tab`'s view, `host`, comes on screen, as SwiftUI and the tab
    /// containers say when its tab is selected.
    func tabAppears(_ tab: RootView, drawnBy host: UUID) {
        window.hostAppeared(host, of: window.stack(for: tab), inSelectedTab: window.rootView == tab)
    }

    /// The person chooses `tab`, and the view `host` of the tab they leave
    /// goes from the screen.
    func leavesFor(_ tab: RootView, from left: RootView, drawnBy host: UUID) {
        select(tab)
        window.stack(for: left).hostDisappeared(host)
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
    }

    /// The person opens Game history from Home's list.
    func openGameHistory() {
        window.stack(for: .home).present(.gameHistory)
    }

    /// The person opens a player's profile on `tab`'s stack.
    func openProfile(_ playerID: Int, in tab: RootView) {
        window.stack(for: tab).openProfile(playerID: playerID)
    }

    /// The person picks `gameID`'s game on a profile in `tab`'s stack.
    func pickOnAProfile(_ gameID: Int, in tab: RootView) {
        window.stack(for: tab).openGame(gameID: gameID, using: window)
    }

    /// The Back button, or a swipe: SwiftUI takes the top screen off `tab`'s
    /// stack.
    func back(in tab: RootView) {
        let stack = window.stack(for: tab)
        guard !stack.path.isEmpty else { return }
        stack.back()
    }

    /// UIKit's pop to the root as the person chooses the tab already
    /// selected: SwiftUI empties `tab`'s stack.
    func popToRoot(in tab: RootView) {
        window.stack(for: tab).backToRoot()
    }

    // MARK: The window

    /// The window closes, or the system takes it away until the person comes
    /// back to it, as UIKit says when its scene goes. The same window comes
    /// back with the stacks it has then: nothing here stands for its views.
    func windowCloses() {
        window.windowClosed()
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
    /// The games the app has copies of, which need no load.
    var atHand: [Int: Game] = [:]
    /// The game of each load started, in order.
    private(set) var started: [Int] = []
    /// The game of each load that ended before it was answered, in order.
    private(set) var cancelled: [Int] = []
    /// The loads that wait for an answer.
    private var waiting: [(gameID: Int, subject: PassthroughSubject<Game, Error>)] = []

    var loader: GameLoader {
        GameLoader { [weak self] gameID in
            self?.atHand[gameID]
        } fetch: { [weak self] gameID in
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

/// What the unit tests read of a window's lists' games. Each is the page of
/// its route on a tab's stack, which keeps it only while the route is on the
/// stack: no window keeps a game of its own.
extension NavigationService {
    /// The game Home's route shows, on top of Home's stack or under others.
    var homesGame: Game? { stack(for: .home).pages[.homeGame]?.game }
    /// Whether Home's game offers the picker of the user's games; nil while
    /// Home's route is not on Home's stack.
    var homesGameShowsCarousel: Bool? { stack(for: .home).pages[.homeGame]?.showsCarousel }
    /// The game that the page of `tab`'s own list is loading, by its id, as
    /// an open that has run leaves it until the game comes.
    func gameLoading(in tab: RootView) -> Int? {
        let route: StackRoute = tab == .publicGames ? .publicGame : .homeGame
        return stack(for: tab).pages[route].flatMap { $0.isLoading ? $0.gameID : nil }
    }
    var isLoadingTabGame: Bool {
        gameLoading(in: .home) != nil || gameLoading(in: .publicGames) != nil
    }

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

    /// Pushes `route`, for tests whose stacks only need the route there:
    /// Home's and Public games' game, and Game history, take the place of
    /// every screen, and any other route goes over them. A game's route comes
    /// with a page that shows `game`, or a game of the route's own id, as it
    /// does in the app (`put(_:showsCarousel:at:_:by:)`). A route the path
    /// holds stays where it is.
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
