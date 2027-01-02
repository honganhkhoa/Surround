import SwiftUI
import Combine
import UIKit
import Observation

/// Lightweight routes. Editable forms and selection callbacks live outside the path.
enum StackRoute: Hashable {
    case homeGame
    case gameHistory
    case historyGame
    case publicGame
    case waitingGames
    #if targetEnvironment(macCatalyst)
    case macDemo
    #endif
    case game(Int)
    case playerHistory(playerID: Int, opponentID: Int?)
    case playerActiveGames(Int)
    case playerAbout(Int)
    case profile(playerID: Int, selectionID: UUID?)
    case challenge(UUID)
    case opponentPicker(UUID)
    case messagesConversation(Int)
    case conversation(Int)
    /// A challenge or search from the Activity list, by its item id
    /// (`ActivityModel.Item.id`), shown as its full card.
    case activityItem(String)
}

extension StackRoute {
    var showsGameDetail: Bool {
        switch self {
        case .homeGame, .historyGame, .publicGame, .game: true
        default: false
        }
    }

    /// The game that the route itself names; a list's routes say theirs only
    /// through their pages.
    var ownGameID: Int? {
        if case .game(let gameID) = self { gameID } else { nil }
    }

    /// A route of the window's own lists: Home's game, Game history and its
    /// game, and Public games' game.
    var isAListsOwn: Bool {
        switch self {
        case .homeGame, .gameHistory, .historyGame, .publicGame: true
        default: false
        }
    }

    /// Whether the screen is only for the account that opened it: a picker of an
    /// opponent and a challenge's form send what that account chose, and a
    /// conversation is with it.
    var isAnAccountsOwn: Bool {
        switch self {
        case .opponentPicker, .challenge, .messagesConversation, .conversation: true
        default: false
        }
    }

    /// Whether the screen draws Activity's custom bar where its window hosts
    /// one: every pushed screen but Game Detail's routes, a linked game's
    /// loading and error screens included, and conversations. Before iPadOS 26
    /// it also tells the iPad container from when on the tab bar can come back
    /// (`IPadTabBarRequests`).
    var drawsActivityBar: Bool {
        switch self {
        #if targetEnvironment(macCatalyst)
        case .macDemo: false
        #endif
        case .homeGame, .historyGame, .publicGame, .game, .messagesConversation, .conversation: false
        case .gameHistory, .waitingGames, .playerHistory, .playerActiveGames, .playerAbout, .profile, .challenge,
             .opponentPicker, .activityItem: true
        }
    }
}

enum OpponentSelectionAction: Equatable {
    case selectOpponent
    case challengeWithSettings
}

struct OpponentSelection: Identifiable {
    let id: UUID
    let action: OpponentSelectionAction
    let draftID: UUID?
    let selectedUser: () -> OGSUser?
    let onSelect: (OGSUser) -> Void
    var isRoot = false
}

/// The root picker retains this registration while covered by a destination.
/// Destroying that picker releases its callbacks even if the stack survives.
final class RootOpponentSelection {
    let selection: OpponentSelection
    private weak var router: StackRouter?

    init(selection: OpponentSelection, router: StackRouter) {
        self.selection = selection
        self.router = router
    }

    deinit {
        router?.unregisterRootPicker(id: selection.id)
    }
}

/// One instance belongs to one navigation stack, including each presented sheet.
/// A tab's own stack belongs to the window (`NavigationService.stack(for:)`);
/// a presented stack's belongs to its view.
/// Conversation drafts belong to the window (ConversationDraftStore), so no
/// route change here can drop one.
final class StackRouter: ObservableObject {
    /// A tab's own stack, or with nil a sheet's, a cover's or a popover's.
    init(tab: RootView? = nil) {
        tabRoot = tab
    }

    /// Compact presentation of Messages' selected root peer. Generic Profile
    /// conversations keep their own route, including when they share this peer.
    func presentMessagesConversation(_ user: OGSUser) {
        guard user.id > 0 else { return }
        users[user.id] = user
        present(.messagesConversation(user.id))
    }

    /// Move only the root conversation's compact presentation across a layout
    /// edge. Covering destinations remain full-width with unchanged history.
    /// An edge older than All messages' open brings no conversation over the
    /// inbox that it opened (`openInbox(by:)`).
    func showMessagesColumns(_ usesColumns: Bool, peer: OGSUser?) {
        if usesColumns {
            if case .messagesConversation = path.first { path.removeFirst() }
        } else if !inboxIsOpening, let peer, peer.id > 0 {
            users[peer.id] = peer
            if case .messagesConversation = path.first { return }
            path.insert(.messagesConversation(peer.id), at: 0)
        }
    }

    /// The window opened Messages' inbox while another tab was in front, no
    /// tab was chosen since, and Messages has not been in front yet, or only
    /// for a moment.
    private(set) var inboxIsOpening = false

    /// The window opens Messages' inbox, for All messages: every screen over
    /// it goes. A window that became narrow behind another tab tells Messages
    /// so only as Messages' own tab comes to the front, which would bring the
    /// conversation that stood beside the inbox over it.
    func openInbox(by _: PageWriter) {
        inboxIsOpening = !isActive
        reset()
    }

    /// Messages has been in front, or a tab was chosen before it was: from
    /// now on a layout edge brings the conversation again.
    func inboxOpenEnds() { inboxIsOpening = false }

    /// The routes over the stack's root. A screen pushed as a view
    /// (`AppNavigationLink`, `appNavigationDestination`) is not among them.
    ///
    /// Only this file writes it: the stack's own actions, and SwiftUI's
    /// `NavigationStack` (`StackHost`). SwiftUI writes what is on screen
    /// already, after Back, a swipe back, UIKit's own pop of a tab that is
    /// chosen again, or a value link's push, so the path takes whatever it
    /// writes. Were a write refused, the screen would stay as SwiftUI has it,
    /// and the path would say something else (iOS 18 to 27).
    @Published fileprivate(set) var path: [StackRoute] = [] {
        didSet {
            discardInactiveState()
            if path.last != oldValue.last { topRouteReport?(path.last) }
            notePoppedScreens(after: oldValue)
            updateScreensHideTabBar()
        }
    }

    #if TESTING
    /// SwiftUI's part in the unit tests, which draw no stack.
    func swiftUIWrites(_ path: [StackRoute]) {
        self.path = path
    }
    #endif

    /// Told the top route, nil for the root, as it changes, from the path's
    /// own change, which every way a game opens in a tab, and every way it is
    /// left, goes through: as soon as a game is asked for, before the game's
    /// first layout, and as soon as it is left. The iPad's container installs
    /// it for each tab (`IPadTabContainer`), so it takes the Activity bar away
    /// before a game lays out beside it. On iPadOS 18, in a window with a
    /// sidebar, it also brings the tab bar back as the slide away from a game
    /// starts (`IPadTabBarRequests`).
    private var topRouteReport: ((StackRoute?) -> Void)?

    /// Installs `report` and tells it the top route at once; later, each time
    /// that changes. Nil stops the reports.
    func reportTopRoute(to report: ((StackRoute?) -> Void)?) {
        topRouteReport = report
        report?(path.last)
    }

    private(set) var users: [Int: OGSUser] = [:]
    /// What each of the stack's game routes shows (`GamePage`). A page comes
    /// with its route and goes with it (`discardInactiveState()`).
    @Published private(set) var pages: [StackRoute: GamePage] = [:] {
        didSet { edits.discardReplacedPages(in: pages) }
    }

    /// Two views can briefly host a page. Keep only the reason to avoid
    /// replacing it, never a copy of a move, variation or annotation.
    struct GameEdit: Equatable {
        enum Kind { case stone, study }
        let ticket: LoadTicket
        let kind: Kind
    }

    @Observable fileprivate final class GameEdits {
        var owners: [UUID: GameEdit] = [:]

        func discardReplacedPages(in pages: [StackRoute: GamePage]) {
            let retained = owners.filter { pages[$0.value.ticket.route]?.ticket == $0.value.ticket }
            if retained.count != owners.count { owners = retained }
        }
    }

    private let edits = GameEdits()
    var hasStagedStone: Bool { edits.owners.values.contains { $0.kind == .stone } }

    func hasStudy(excluding visible: StackRoute? = nil) -> Bool {
        edits.owners.values.contains { $0.kind == .study && $0.ticket.route != visible }
    }

    var stagedGameOnTop: Int? {
        guard !edits.owners.isEmpty, let top = path.last, let page = pages[top],
              edits.owners.values.contains(where: { $0.ticket == page.ticket }) else { return nil }
        return page.game?.ogsID
    }

    func reportGameEdit(_ edit: GameEdit?, owner: UUID) {
        guard edits.owners[owner] != edit else { return }
        if let ticket = edit?.ticket, pages[ticket.route]?.ticket != ticket { return }
        edits.owners[owner] = edit
    }

    func forgetGameEdits() {
        if !edits.owners.isEmpty { edits.owners = [:] }
    }

    /// The loads of the pages that show loading, by their tickets. A load
    /// ends as its page is replaced or goes, whatever the page's views do.
    private var pageLoads: [LoadTicket: AnyCancellable] = [:]
    /// The number of the stack's latest ticket.
    private var lastTicket: UInt64 = 0
    private(set) var activeGamesByPlayer: [Int: ProfileActiveGames] = [:]
    private(set) var aboutProfilesByPlayer: [Int: OGSPlayerProfile] = [:]
    private(set) var drafts: [UUID: ChallengeDraft] = [:]
    // A form at the root of New Game or Rematch, or a preferred setting
    // pushed as a view, has no .challenge route. Its view owns the draft,
    // including while the user switches panes in New Game.
    weak var formDraft: ChallengeDraft?
    var hasChallengeDraft: Bool {
        (tabRoot != nil || isActive) && (!drafts.isEmpty || formDraft != nil)
    }
    private(set) var selections: [UUID: OpponentSelection] = [:]
    @Published private(set) var isActive = false

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        // Messages has heard by now of a layout change that waited for its
        // tab (iOS 18.6 to 27.2); the moment more is for one that is late.
        // From then on a window becomes narrow in front of the person.
        if active, inboxIsOpening {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.inboxOpenEnds() }
        }
    }

    /// The views on screen that draw this stack, each with whether its tab
    /// is the selected one; the stack is active while any such view's is. A
    /// tab's stack outlives its views: while SwiftUI builds a tab again, as
    /// for a new account, the new view appears before the old one goes.
    private var hosts: [UUID: Bool] = [:] {
        didSet { setActive(hosts.values.contains(true)) }
    }

    /// The view `host`, which draws this stack, came on screen. A view says
    /// it through its window (`NavigationService.hostAppeared`).
    func hostAppeared(_ host: UUID, inSelectedTab isSelected: Bool) {
        hosts[host] = isSelected
    }

    /// The view `host` left the screen.
    func hostDisappeared(_ host: UUID) {
        hosts[host] = nil
    }

    /// The window selected another tab. A view that is not on screen has no
    /// say, nor has one that has outlived its window.
    func tabChanged(for host: UUID, isSelected: Bool) {
        guard hosts[host] != nil else { return }
        hosts[host] = isSelected
    }

    /// Says that this stack's window closes. What followed the stack for a
    /// view of that window, which can outlive it, lets go for good, as a Game
    /// Detail's connection does (`GameDetailConnectionCoordinator`).
    let windowCloses = PassthroughSubject<Void, Never>()

    /// This stack's window has closed, or the system took it away until the
    /// person comes back to it (`NavigationService.windowClosed()`). The
    /// stack forgets the window's views, which may never say that they left
    /// the screen, and starts over, as when each view owned its stack: a
    /// window that comes back shows each tab's root, or the game or Game
    /// history its list showed. A sheet that it shows again has a new stack.
    func windowClosed() {
        windowCloses.send()
        forgetGameEdits()
        formDraft = nil
        hosts = [:]
        startOver()
    }

    /// What a new stack has: no screen over its root, and nothing asked of
    /// the tab bar or reported to the tab's container. A tab's lists keep
    /// their games, and Home its Game history, with the pages they show:
    /// those were the window's to keep when each view owned its stack, and
    /// came back with the tab's views. SwiftUI then builds a list under its
    /// game too (seen on iOS 18.6, 26.5 and 27.2). The game's new screen asks
    /// for the tab bar to hide as it appears; the old one's request would
    /// last as long as its state, which can outlive the window, and hide the
    /// tab bar at the tab's root.
    private func startOver() {
        topRouteReport = nil
        tabBarRequests = [:]
        poppedTabBarOwners = []
        let kept = path.filter(\.isAListsOwn)
        if path != kept { path = kept }
        updateScreensHideTabBar()
        hidTabBarWhileSelected = false
        followsSelectedTab = false
        inboxOpenEnds()
    }

    /// Whether the screen for `route` is on top: nothing is pushed above it and
    /// it has not been popped. Nil is the stack's root, including Messages'
    /// side pane. Conversations already read their focus this way
    /// (MessagesConversationView's read marking and composer focus).
    func isOnTop(_ route: StackRoute?) -> Bool {
        path.last == route
    }

    /// What one screen of this stack asks of the tab bar, and where it is.
    private struct TabBarRequest: Equatable {
        let route: StackRoute?
        let hidden: Bool
    }

    /// What this stack's screens ask of the tab bar (`appTabBarHidden(_:)`),
    /// by the screen that asks. Only a tab's stack in SwiftUI's `TabView`
    /// is told; see `hidesTabBar(tabIsSelected:selectedTabHidesTabBar:)`.
    private var tabBarRequests: [UUID: TabBarRequest] = [:]
    /// The screens that were on top when their route left the path: popped,
    /// and not gone yet.
    private var poppedTabBarOwners = Set<UUID>()
    /// Whether those screens ask for the tab bar to hide: the screen on top
    /// does, or one that was popped from the top and has not gone yet. Such
    /// a screen's request lasts as long as the screen does, so the tab bar
    /// comes back when a pop is over, not as it starts, and stays away
    /// while one game takes another's place. A screen that was covered
    /// asked for nothing, and asks for nothing as it goes: a pop to the
    /// root from a profile over a game would otherwise hide the tab bar
    /// until the game had gone. Published, so the stack draws again.
    @Published private(set) var screensHideTabBar = false
    /// What this stack last asked of the tab bar while its tab was selected.
    private var hidTabBarWhileSelected = false
    /// It asks for what the selected tab asks until it is selected: its view
    /// was made while another tab was, or its screens have asked for something
    /// else since its tab was left.
    private var followsSelectedTab = false
    /// The window's tab stacks in SwiftUI's `TabView`, which draw again as
    /// this one's screens start or stop asking for the tab bar to hide.
    fileprivate weak var tabStacks: SwiftUITabStacks?

    /// The screen at `route`, nil for the root, asks for the tab bar to hide
    /// or to show.
    func setTabBarHidden(_ hidden: Bool, at route: StackRoute?, owner: UUID) {
        let request = TabBarRequest(route: route, hidden: hidden)
        guard tabBarRequests[owner] != request else { return }
        tabBarRequests[owner] = request
        updateScreensHideTabBar()
    }

    /// That screen has gone, and asks for nothing more.
    func removeTabBarRequest(owner: UUID) {
        poppedTabBarOwners.remove(owner)
        guard tabBarRequests.removeValue(forKey: owner) != nil else { return }
        updateScreensHideTabBar()
    }

    /// Notes which screens the path's change popped from the top. One whose
    /// route is in the path again is no longer on its way out.
    private func notePoppedScreens(after oldPath: [StackRoute]) {
        for (owner, request) in tabBarRequests {
            guard let route = request.route else { continue }
            if path.contains(route) {
                poppedTabBarOwners.remove(owner)
            } else if route == oldPath.last {
                poppedTabBarOwners.insert(owner)
            }
        }
    }

    private func updateScreensHideTabBar() {
        let hide = tabBarRequests.contains { owner, request in
            guard request.hidden else { return false }
            guard let route = request.route else { return path.isEmpty }
            return route == path.last || (!path.contains(route) && poppedTabBarOwners.contains(owner))
        }
        guard hide != screensHideTabBar else { return }
        tabStacks?.objectWillChange.send()
        screensHideTabBar = hide
    }

    /// Whether this stack asks for the tab bar to hide. For a tab's stack
    /// in SwiftUI's `TabView`, which asks the tab bar for this each time it
    /// draws, in its screens' place.
    ///
    /// SwiftUI gives every tab's request to the one tab bar as the request
    /// changes, whether or not the tab is selected, and the latest wins. A
    /// tab's request used to be its top screen's own, so a tab that wasn't
    /// selected changed it when that screen did: a link used to pop the game
    /// a tab showed as it opened a game in another tab. That pop ended after
    /// the other tab asked to hide the tab bar for its game, so the tab that
    /// was left showed the tab bar again, over that game. Screens of a tab
    /// that isn't selected still go as the account changes.
    ///
    /// So only the selected tab asks for what its screens ask. A tab that
    /// isn't selected keeps the request it last made while it was, for as
    /// long as its screens still ask for that. Once they ask for something
    /// else, as after such a pop, it asks for what the selected tab asks,
    /// and goes on doing so until it is selected again, whatever its
    /// screens ask in between. Were it to take its old request back when
    /// they ask for that again, the change would be the latest, and could
    /// show the tab bar over the selected tab's game.
    ///
    /// A new view's first request is the latest too. SwiftUI also makes the
    /// views of tabs that nobody sees: as a tab is added or removed, for
    /// example at a sign-in, and as a tab starts over for another account.
    /// Such a view asks for what the selected tab asks from the start
    /// (`viewIsNew()`).
    ///
    /// Nothing such a tab says can differ from the selected tab, so when
    /// it is selected the request it holds is the one the tab bar
    /// already shows, and its screens' own follows as it draws. Kept
    /// instead, an old request would be applied first on its return, and
    /// the tab bar would hide and show again.
    func hidesTabBar(tabIsSelected: Bool, selectedTabHidesTabBar: Bool) -> Bool {
        if tabIsSelected {
            hidTabBarWhileSelected = screensHideTabBar
            followsSelectedTab = false
            return screensHideTabBar
        }
        if screensHideTabBar != hidTabBarWhileSelected { followsSelectedTab = true }
        return followsSelectedTab ? selectedTabHidesTabBar : hidTabBarWhileSelected
    }

    /// A new view draws this stack, and has asked for nothing yet.
    func viewIsNew() {
        followsSelectedTab = true
    }

    /// Pushes the screen for `route`, unless the path holds it already. A
    /// game's route comes only with its page, from the window
    /// (`put(_:showsCarousel:at:_:by:)`), so this refuses one. Game history
    /// takes the place of whatever the stack shows, in one change of the
    /// path: Home's game and Game history are siblings, and neither lies over
    /// the other.
    func present(_ route: StackRoute) {
        #if targetEnvironment(macCatalyst)
        guard route != .macDemo else { return }  // Requires the window's local session.
        #endif
        guard !route.showsGameDetail, !path.contains(route) else { return }
        if route == .gameHistory {
            path = [route]
        } else {
            path.append(route)
        }
    }

    #if targetEnvironment(macCatalyst)
    private var demoDidClose: (() -> Void)?

    /// The demo belongs to a tab, like a game, but never has a remote game
    /// page, a player to look up, or a WebSocket subscription.
    func presentMacDemo(onRemoval: @escaping () -> Void) {
        guard tabRoot != nil, !path.contains(.macDemo) else { return }
        demoDidClose = onRemoval
        path.append(.macDemo)
    }
    #endif

    func remove(_ route: StackRoute) {
        guard let index = path.firstIndex(of: route) else { return }
        path.removeSubrange(index...)
    }

    /// The screens over `route` go. With none over it, or with no such
    /// route, the path stays as it is, unwritten.
    func returnTo(_ route: StackRoute) {
        guard let index = path.firstIndex(of: route), index < path.count - 1 else { return }
        path = Array(path.prefix(through: index))
    }

    /// Back to the root. A stack already there is left unwritten.
    func reset() {
        if !path.isEmpty { path = [] }
    }

    /// Where `put(_:showsCarousel:at:_:by:)` puts a game's route.
    enum Placement {
        /// In place of every screen of the stack: the path becomes the route
        /// alone, in one change, or stays as it is when it is that already.
        ///
        /// Were the screens to go first and the game to be pushed a moment
        /// later, as it used to be, SwiftUI on iOS 18 and 26 can write the
        /// path back as empty after the push: the app lets go of the game,
        /// and its page stays on screen with nothing in it. It happens when
        /// the push is asked for before the tab's list is back, some 50 ms
        /// after the pop. So a game that has to be fetched has its route at
        /// once too, and only its page changes later.
        ///
        /// An open does so only once no screen of the window slides away
        /// (`NavigationService.waitsForTheWindow`): until SwiftUI has told the
        /// path that a screen goes, the path still names it.
        case alone
        /// Over the stack's screens: pushed, or, where the path holds the
        /// route already, the screens over it go.
        case onTop
        /// Only the page of the route on top changes; the path never does.
        case inPlace
    }

    /// Puts a page that shows `content` at `route`, a game's route, with a
    /// new ticket, and the route where `placement` says, in one change of
    /// the path at most. The load of the page it replaces ends. Where
    /// `.inPlace` finds the route not on top, or `route` shows no game, it
    /// changes nothing.
    ///
    /// Only the window puts a game on a stack, and only it answers a page's
    /// load (`PageWriter`). A view asks the window for a pick or an open.
    func put(_ content: GamePage.Content, showsCarousel: Bool = false, at route: StackRoute,
             _ placement: Placement, by _: PageWriter) {
        guard route.showsGameDetail else { return }
        if placement == .inPlace, !isOnTop(route) { return }
        // The page first: the path's change keeps only the pages of its
        // routes.
        setPage(content, showsCarousel: showsCarousel, at: route)
        switch placement {
        case .alone:
            if path != [route] { path = [route] }
        case .onTop:
            if path.contains(route) { returnTo(route) } else { path.append(route) }
        case .inPlace:
            break
        }
    }

    func openProfile(_ user: OGSUser, selectionID: UUID? = nil) {
        guard user.id > 0 else { return }
        if let selectionID, selections[selectionID] == nil { return }
        users[user.id] = user
        let route = StackRoute.profile(playerID: user.id, selectionID: selectionID)
        if path.contains(route) { returnTo(route) }
        else { present(route) }
    }

    /// Biography links can identify a player before their name is cached.
    /// The destination loads the full profile and supplies its real identity.
    func openProfile(playerID: Int) {
        guard playerID > 0 else { return }
        let route = StackRoute.profile(playerID: playerID, selectionID: nil)
        if path.contains(route) { returnTo(route) }
        else { present(route) }
    }

    func openAbout(_ profile: OGSPlayerProfile) {
        guard profile.id > 0 else { return }
        users[profile.id] = profile.user
        aboutProfilesByPlayer[profile.id] = profile
        let route = StackRoute.playerAbout(profile.id)
        if path.contains(route) { returnTo(route) }
        else { present(route) }
    }

    func openConversation(_ user: OGSUser) {
        guard user.id > 0 else { return }
        users[user.id] = user
        let route = StackRoute.conversation(user.id)
        if path.contains(route) { returnTo(route) }
        else { present(route) }
    }

    /// Set by a stack whose games open outside it, as Activity's own stack
    /// does: a game opened from a profile there closes the list and opens
    /// in the window instead of being pushed.
    /// Forward the available board as well. A Settings pick can go to
    /// another window without downloading a finished game a second time.
    var gameOpenOverride: ((Int, Game?) -> Void)?
    /// A dedicated board is the root of its stack, without a game route.
    /// Profiles can open another game without changing this window's identity.
    var openRelatedGame: ((Int, Game?) -> Void)?
    /// The tab whose own stack this is; nil in a sheet, a cover or a
    /// popover. A game picked on a tab's stack takes the place of the opens
    /// that would replace it (`NavigationService.gameIsPicked()`).
    let tabRoot: RootView?
    /// The connection status of the Activity list in this stack, while the
    /// list is in it. The cards the list pushes dim their actions by it, as
    /// its rows do, and a conversation pushed above it is Activity's.
    private(set) weak var activityConnection: ConnectionStatusSource?
    /// Where the Activity list is: nil at the stack's root, where it stays
    /// for the stack's life, else the route it was pushed at.
    private var activityListRoute: StackRoute?

    /// The Activity list at `route`, or at the stack's root for nil, shows
    /// with `connection`. A list whose route has left the path sets nothing.
    func setActivityList(_ connection: ConnectionStatusSource, at route: StackRoute?) {
        if let route, !path.contains(route) { return }
        activityConnection = connection
        activityListRoute = route
    }

    /// The person picked a game on a profile or in a history on this stack.
    func openGame(_ game: Game, using navigation: NavigationService) {
        guard let gameID = game.ogsID, gameID > 0 else { return }
        openGame(gameID, picked: game, using: navigation)
    }

    /// A biography's game link stays in its originating stack, where it is a
    /// pick like any other. The app's own copy of the game keeps its
    /// connection owner; the window loads any other game's REST detail into
    /// the route's page (`NavigationService.loadPage(at:in:)`).
    func openGame(gameID: Int, using navigation: NavigationService) {
        guard gameID > 0 else { return }
        openGame(gameID, picked: nil, using: navigation)
    }

    /// Opening a game already below the profile returns to that same screen,
    /// retaining its analysis, chat draft and connection owner. The window
    /// puts any other over the stack's screens. On a tab's own stack either
    /// is a pick on that tab.
    private func openGame(_ gameID: Int, picked game: Game?, using navigation: NavigationService) {
        if let gameOpenOverride { return gameOpenOverride(gameID, game) }
        if case .game(let current) = navigation.gameWindow, let openRelatedGame {
            guard isActive else { return }
            if gameID == current { reset() }
            else { openRelatedGame(gameID, game) }
            return
        }
        if let route = routeShowing(gameID: gameID) {
            if tabRoot != nil { navigation.gameIsPicked() }
            returnTo(route)
        } else {
            navigation.showProfileGame(gameID, picked: game, in: self)
        }
    }

    /// The route of this stack that shows the game `gameID` already: a
    /// list's, or else a profile's.
    private func routeShowing(gameID: Int) -> StackRoute? {
        let listRoutes: [StackRoute] = [.homeGame, .historyGame, .publicGame]
        if let route = listRoutes.first(where: { path.contains($0) && pages[$0]?.gameID == gameID }) { return route }
        let route = StackRoute.game(gameID)
        return path.contains(route) ? route : nil
    }

    /// Game Detail's own copy of the game that the page at `route` shows,
    /// as the game's connection gives it one. A page still loading, or
    /// another game, changes nothing.
    func updateShownGame(_ game: Game?, at route: StackRoute) {
        guard let game, let shown = pages[route]?.game,
              shown.ogsID == game.ogsID, shown !== game else { return }
        pages[route]?.content = .shown(game)
    }

    /// Puts a page that shows `content` at `route`, with a new ticket, and
    /// ends the load of the page it replaces. Pushes nothing: the route
    /// comes on the stack in the same turn.
    private func setPage(_ content: GamePage.Content, showsCarousel: Bool, at route: StackRoute) {
        lastTicket += 1
        let ticket = LoadTicket(route: route, number: lastTicket)
        if let replaced = pages[route] { pageLoads[replaced.ticket] = nil }
        pages[route] = GamePage(content: content, showsCarousel: showsCarousel, ticket: ticket)
    }

    /// Holds `load` for the page `ticket` names, while that page stays and
    /// still shows loading. Otherwise the load ends here.
    func keep(_ load: AnyCancellable, for ticket: LoadTicket, by _: PageWriter) {
        guard let page = pages[ticket.route], page.ticket == ticket, page.isLoading else { return }
        pageLoads[ticket] = load
    }

    /// Whether the page `ticket` names has its load already: one under way,
    /// or one whose answer waits to reach the page.
    func hasLoad(for ticket: LoadTicket) -> Bool { pageLoads[ticket] != nil }

    /// The game that the page `ticket` names was loading comes, and with it
    /// whether Game Detail offers the picker of the user's games. A page that
    /// has gone, holds another ticket or no longer loads changes nothing,
    /// and neither does another game. Says whether the page shows it.
    @discardableResult
    func fill(_ ticket: LoadTicket, with game: Game, showsCarousel: Bool = false, by _: PageWriter) -> Bool {
        guard let page = pages[ticket.route], page.ticket == ticket,
              case .loading(let gameID) = page.content, game.ogsID == gameID else { return false }
        pageLoads[ticket] = nil
        pages[ticket.route] = GamePage(content: .shown(game), showsCarousel: showsCarousel, ticket: ticket)
        return true
    }

    /// The game that the page `ticket` names was loading could not be
    /// loaded, and the page says so. Like `fill(_:with:by:)`, it changes only
    /// that page while it loads. Says whether it did.
    @discardableResult
    func fail(_ ticket: LoadTicket, by _: PageWriter) -> Bool {
        guard let page = pages[ticket.route], page.ticket == ticket,
              case .loading(let gameID) = page.content else { return false }
        pageLoads[ticket] = nil
        pages[ticket.route]?.content = .failed(gameID: gameID)
        return true
    }

    /// The page at `route`, a game's route on the stack whose game has not
    /// come, shows loading again with a new ticket, for the window to load
    /// (`NavigationService.retryPage(at:in:)`) or to fill with a game that
    /// has come. A page that shows its game stays. Says whether it starts
    /// again.
    func startPageAgain(at route: StackRoute, by _: PageWriter) -> Bool {
        guard path.contains(route), pages[route]?.game == nil,
              let gameID = pages[route]?.gameID ?? route.ownGameID else { return false }
        setPage(.loading(gameID: gameID), showsCarousel: false, at: route)
        return true
    }

    /// The window's account changes. The first screen that is only for the
    /// earlier one goes, and what lies over it. What stays shows nothing that
    /// OGS sent to that account alone; its pages of private games load again
    /// (`giveUpGame(at:by:)`).
    func accountChanged(by _: PageWriter) {
        if let first = path.firstIndex(where: \.isAnAccountsOwn) { path.removeSubrange(first...) }
        for games in activeGamesByPlayer.values { games.keepPublicGames() }
        for page in pages.values { page.game?.removeChatOfEarlierAccount() }
    }

    /// The page at `route` lets its game go, as if the game could not be
    /// loaded, for the window to load it again for a new account
    /// (`NavigationService.loadPagesAgain()`).
    func giveUpGame(at route: StackRoute, by _: PageWriter) {
        guard let page = pages[route], page.game != nil, let gameID = page.gameID else { return }
        pages[route]?.content = .failed(gameID: gameID)
    }

    func openHistory(for user: OGSUser, opponentID: Int? = nil) {
        guard user.id > 0, opponentID.map({ $0 > 0 && $0 != user.id }) ?? true else { return }
        users[user.id] = user
        let route = StackRoute.playerHistory(playerID: user.id, opponentID: opponentID)
        if path.contains(route) { returnTo(route) }
        else { present(route) }
    }

    func openActiveGames(_ games: ProfileActiveGames, for user: OGSUser) {
        guard user.id > 0 else { return }
        users[user.id] = user
        activeGamesByPlayer[user.id] = games
        let route = StackRoute.playerActiveGames(user.id)
        if path.contains(route) { returnTo(route) }
        else { present(route) }
    }

    func openChallenge(for user: OGSUser) {
        guard user.id > 0 else { return }
        if let draft = activeDraft {
            draft.opponent = user
            draft.isOpen = false
            returnToDraft(draft)
            return
        }
        var template = ChallengeDraft.defaultChallengeTemplate
        template.challenged = user
        let draft = ChallengeDraft(initialChallenge: template)
        drafts[draft.id] = draft
        path.append(.challenge(draft.id))
    }

    func openOpponentPicker(for proposedDraft: ChallengeDraft) {
        // Every stack edits at most one draft, including a form at its root.
        let draft = activeDraft ?? proposedDraft
        if let route = path.first(where: { route in
            if case .opponentPicker(let id) = route {
                return selections[id]?.draftID == draft.id
            }
            return false
        }) {
            returnTo(route)
            return
        }
        drafts[draft.id] = draft
        let selection = OpponentSelection(
            id: UUID(), action: .selectOpponent, draftID: draft.id,
            selectedUser: { draft.opponent },
            onSelect: { draft.opponent = $0; draft.isOpen = false }
        )
        selections[selection.id] = selection
        path.append(.opponentPicker(selection.id))
    }

    private var activeDraft: ChallengeDraft? { drafts.values.first }

    private func returnToDraft(_ draft: ChallengeDraft) {
        if path.contains(.challenge(draft.id)) {
            returnTo(.challenge(draft.id))
        } else if let selection = selections.values.first(where: { $0.draftID == draft.id }) {
            remove(.opponentPicker(selection.id))
        }
    }

    func openSavedSettingsOpponentPicker(onSelect: @escaping (OGSUser) -> Void) {
        if let route = path.first(where: { route in
            if case .opponentPicker(let id) = route {
                return selections[id]?.action == .challengeWithSettings
            }
            return false
        }) {
            returnTo(route)
            return
        }
        let selection = OpponentSelection(
            id: UUID(), action: .challengeWithSettings, draftID: nil,
            selectedUser: { nil }, onSelect: onSelect
        )
        selections[selection.id] = selection
        path.append(.opponentPicker(selection.id))
    }

    /// Supports a picker that is itself a stack's root (previews and fixture scenes).
    func registerRootPicker(user: Binding<OGSUser?>) -> RootOpponentSelection {
        let selection = OpponentSelection(
            id: UUID(), action: .selectOpponent, draftID: nil,
            selectedUser: { user.wrappedValue }, onSelect: { user.wrappedValue = $0 },
            isRoot: true
        )
        selections[selection.id] = selection
        return RootOpponentSelection(selection: selection, router: self)
    }

    fileprivate func unregisterRootPicker(id: UUID) {
        guard selections[id]?.isRoot == true else { return }
        selections.removeValue(forKey: id)
    }

    func selectOpponent(_ user: OGSUser, selectionID: UUID, viewerID: Int?) {
        guard user.id > 0, user.id != viewerID,
              let selection = selections[selectionID] else { return }
        if let index = path.firstIndex(of: .opponentPicker(selectionID)) {
            // Consume before calling out: saved settings may immediately send a challenge.
            selections.removeValue(forKey: selectionID)
            path = Array(path.prefix(index))
        } else if selection.isRoot {
            // Root pickers only update a binding and stay visible. Keep their
            // selection available for another row or profile inspection.
            path = []
        } else {
            return
        }
        selection.onSelect(user)
    }

    private func discardInactiveState() {
        #if targetEnvironment(macCatalyst)
        if let close = demoDidClose, !path.contains(.macDemo) {
            demoDidClose = nil
            close()
        }
        #endif
        let playerIDs = Set(path.compactMap { route -> Int? in
            switch route {
            case .profile(let id, _), .conversation(let id), .messagesConversation(let id),
                 .playerHistory(let id, _), .playerActiveGames(let id), .playerAbout(let id): return id
            default: return nil
            }
        })
        users = users.filter { playerIDs.contains($0.key) }
        // A page goes with its route, and its load with it.
        if pages.keys.contains(where: { !path.contains($0) }) {
            for (route, page) in pages where !path.contains(route) { pageLoads[page.ticket] = nil }
            pages = pages.filter { path.contains($0.key) }
        }
        let activeListIDs = Set(path.compactMap { route -> Int? in
            if case .playerActiveGames(let id) = route { return id }; return nil
        })
        activeGamesByPlayer = activeGamesByPlayer.filter { activeListIDs.contains($0.key) }
        let aboutIDs = Set(path.compactMap { route -> Int? in
            if case .playerAbout(let id) = route { return id }; return nil
        })
        aboutProfilesByPlayer = aboutProfilesByPlayer.filter { aboutIDs.contains($0.key) }
        let pickerIDs = Set(path.compactMap { route -> UUID? in
            if case .opponentPicker(let id) = route { return id }; return nil
        })
        selections = selections.filter { $0.value.isRoot || pickerIDs.contains($0.key) }
        let draftIDs = Set(path.compactMap { route -> UUID? in
            if case .challenge(let id) = route { return id }; return nil
        }).union(selections.values.compactMap(\.draftID))
        drafts = drafts.filter { draftIDs.contains($0.key) }
        // A list pushed at a route leaves with it, its connection too, though
        // the window keeps the source: what is pushed later isn't Activity's.
        if let route = activityListRoute, !path.contains(route) {
            activityConnection = nil
            activityListRoute = nil
        }
    }
}

/// What a game's route shows: its game, or a screen of its own while the
/// window loads the game, or after the load failed. The page is the
/// stack's (`StackRouter.pages`), and so is its load, never a view's.
struct GamePage {
    enum Content {
        case loading(gameID: Int)
        case failed(gameID: Int)
        case shown(Game)
    }

    fileprivate(set) var content: Content
    /// Whether Game Detail may offer the picker of the user's games: on
    /// Home's game where Home says so, and never on a history or a profile
    /// game. Public games' game keeps Game Detail's default, true, though
    /// only Home's route has the picker (`GameControlSwitch`).
    let showsCarousel: Bool
    /// This page among all its stack has had: a load answers only the page
    /// it was started for.
    let ticket: LoadTicket

    /// The game the page shows, once it has come.
    var game: Game? {
        if case .shown(let game) = content { game } else { nil }
    }

    /// Whether the page shows a game that another account, or a guest, may
    /// not see: one that isn't known to be public.
    var mayShowPrivateGame: Bool {
        game.map { $0.gameData?.private != false } ?? false
    }

    var isLoading: Bool {
        if case .loading = content { true } else { false }
    }

    /// The game the page is for, shown or not.
    var gameID: Int? {
        switch content {
        case .loading(let gameID), .failed(let gameID): gameID
        case .shown(let game): game.ogsID
        }
    }
}

/// One page of one stack, and with it the load started for that page: the
/// load's answer fills or fails that page alone, never a later one at the
/// same route (`StackRouter.fill(_:with:by:)`).
struct LoadTicket: Hashable {
    let route: StackRoute
    fileprivate let number: UInt64
}

/// The stacks of one window's tabs in SwiftUI's `TabView`, so that a tab
/// that isn't selected can ask the tab bar for what the selected tab asks
/// (`StackRouter.hidesTabBar(tabIsSelected:selectedTabHidesTabBar:)`), and
/// for the Activity bar in SwiftUI's accessory, which waits for the tab bar.
/// Publishes as the screens of any of them start or stop asking for the tab
/// bar to hide. A constant of the window's navigation, so its changes never
/// publish through that.
final class SwiftUITabStacks: ObservableObject {
    private struct Stack {
        weak var router: StackRouter?
    }

    private var stacks: [RootView: Stack] = [:]

    /// `router` is `tab`'s own stack. A tab's stack tells this each time it
    /// draws, which changes nothing after the first.
    func add(_ router: StackRouter, for tab: RootView) {
        guard stacks[tab]?.router !== router else { return }
        stacks[tab] = Stack(router: router)
        router.tabStacks = self
    }

    /// Whether `tab`'s screens ask for the tab bar to hide. A tab whose
    /// stack has not been drawn yet is not registered here, and its screens
    /// have asked for nothing; the window's stack for it may already hold
    /// screens.
    func screensHideTabBar(in tab: RootView) -> Bool {
        stacks[tab]?.router?.screensHideTabBar ?? false
    }
}

/// Distinguish a drawer's added occlusion from the closed host's own chrome.
/// Content reclaims the drawer inset while retaining the window's physical edges.
struct AppSidebarInsets: Equatable {
    let occlusion: EdgeInsets
    let physical: EdgeInsets

    init(current: EdgeInsets, closed: EdgeInsets, physical: EdgeInsets, sidebarVisible: Bool) {
        occlusion = EdgeInsets(top: sidebarVisible ? max(0, current.top - closed.top) : 0,
            leading: sidebarVisible ? max(0, current.leading - closed.leading) : 0,
            bottom: sidebarVisible ? max(0, current.bottom - closed.bottom) : 0,
            trailing: sidebarVisible ? max(0, current.trailing - closed.trailing) : 0)
        self.physical = EdgeInsets(top: 0, leading: max(0, physical.leading),
                                   bottom: 0, trailing: max(0, physical.trailing))
    }

    static func horizontal(left: CGFloat, right: CGFloat, rightToLeft: Bool) -> EdgeInsets {
        EdgeInsets(top: 0, leading: rightToLeft ? right : left,
                   bottom: 0, trailing: rightToLeft ? left : right)
    }

    /// iPadOS 27's edge swipe lays out its overlay drawer while the sidebar
    /// still reports hidden. With hidden tabs, a closed host reserves only the
    /// physical vertical edges, so an inset past both those edges and the
    /// closed sample is that drawer. The physical edge keeps a returning
    /// status bar (leaving Zen) out. Hiding the tab bar clears the closed
    /// samples, and without one nothing counts.
    static func revealsHiddenDrawer(current: EdgeInsets, closed: EdgeInsets?,
                                    physicalTop: CGFloat, physicalBottom: CGFloat) -> Bool {
        guard let closed else { return false }
        return current.top > max(physicalTop, closed.top) + 0.5
            || current.bottom > max(physicalBottom, closed.bottom) + 0.5
    }
}

/// What one tab's screens ask of the tab bar in the iPad container
/// (`appTabBarHidden(_:)`), and for how long.
///
/// A screen asks from when it appears until it has gone, which is after its
/// slide. On iPadOS 18 that is late in a window with a sidebar, shown or
/// hidden: a list takes no tap during the slide, and few or none while UIKit
/// then brings the bars back. So there they come back as the slide starts, and
/// what the screens that were left ask counts no more.
///
/// From iPadOS 26 on a list and Back can take taps during the slide, and beside
/// an open sidebar they lose most of them if the bars move meanwhile. In a
/// narrow window the tab bar lies at the bottom, as on an iPhone. In both cases
/// it comes back once the screen has gone.
struct IPadTabBarRequests {
    /// The screens that ask for no tab bar and have not gone.
    private var screens = Set<UUID>()
    /// The tab's top route; nil is the root.
    private var topRoute: StackRoute?
    private var count = true

    var hideTabBar: Bool { count && !screens.isEmpty }

    /// A screen that comes on screen counts at once. As a swipe back brings a
    /// game up, the path still ends with the screen above it.
    mutating func setTabBarHidden(_ hidden: Bool, by screen: UUID) {
        if !hidden { screens.remove(screen) }
        else if screens.insert(screen).inserted { count = true }
    }

    /// The tab's top route changed; nil is the root. It counts from
    /// `applyTopRoute(hasSidebar:)` on. From iPadOS 26 on the container calls
    /// neither.
    mutating func setTopRoute(_ route: StackRoute?) { topRoute = route }

    /// The update that changed the top route is over. With a game or a
    /// conversation on top, what the screens ask counts. A screen with a tab
    /// bar ends that for the screens that were left, if the window has a
    /// sidebar, shown or hidden.
    mutating func applyTopRoute(hasSidebar: Bool) {
        if topRoute?.drawsActivityBar == false { count = true }
        else if hasSidebar { count = false }
    }
}

#if MAIN_APP
/// Central switch for reclaiming Duo's empty navigation inset in compact layouts.
enum AppNavigationLayout {
    // The top band still handles system scroll-to-top taps. Compact game modes
    // live in the toolbar; the remaining avatar/team-icon edge overlap is accepted.
    // Intentional kill switch: keep reclamation independently reversible.
    static let reclaimsEmptyVerticalBarTopInset = true
    static let maximumEmptyVerticalBarTopInset: CGFloat = 24
}

private struct IsVerticalToolbarKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Synchronous toolbar orientation supplied by the navigation content host.
    var isVerticalToolbar: Bool {
        get { self[IsVerticalToolbarKey.self] }
        set { self[IsVerticalToolbarKey.self] = newValue }
    }
}

/// Apply inside NavigationStack: its UIKit content host supplies its own safe
/// area, so ignoring the safe area on the outside of the stack has no effect.
/// Keep this private so navigation entry points own the policy, not screens.
struct AppNavigationContentLayout: ViewModifier {
    /// iPad's sidebar overlays only Game Detail, which uses the whole window.
    /// Other iPad screens keep the inset UIKit gives them beside the sidebar.
    var overlaysIPadSidebar = false

    func body(content: Content) -> some View {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            content.modifier(VerticalNavigationContentLayout())
                .modifier(SidebarNavigationContentLayout(overlaysIPadSidebar: overlaysIPadSidebar))
        } else {
            content.environment(\.isVerticalToolbar, false)
                .modifier(SidebarNavigationContentLayout(overlaysIPadSidebar: overlaysIPadSidebar))
        }
        #elseif os(iOS) && !targetEnvironment(macCatalyst)
        content.environment(\.isVerticalToolbar, false)
            .modifier(SidebarNavigationContentLayout(overlaysIPadSidebar: overlaysIPadSidebar))
        #else
        content.environment(\.isVerticalToolbar, false)
        #endif
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
/// Reclaim only sidebar occlusion inside the navigation content host. UIKit
/// retains its safe area for the title and toolbars outside this body.
private struct SidebarNavigationContentLayout: ViewModifier {
    @Environment(\.duoTabContext) private var duoTabs
    @Environment(\.iPadTabContext) private var iPadTabs
    let overlaysIPadSidebar: Bool

    private var preservedInsets: EdgeInsets? {
        // Measure outside this content: feeding its own safe-area geometry back
        // into padding can oscillate at pixel boundaries during native layout.
        if let iPadTabs, iPadTabs.sidebarAvailable {
            return overlaysIPadSidebar ? iPadTabs.physicalHorizontalInsets : nil
        }
        if let duoTabs, duoTabs.sidebarAvailable { return duoTabs.physicalHorizontalInsets }
        return nil
    }

    func body(content: Content) -> some View {
        let preservedInsets = preservedInsets
        let usesOverlap = preservedInsets != nil
        // A portrait native sidebar can also reserve space for hidden tab
        // chrome. Reclaim only its delta from the settled closed host, keeping
        // navigation bars and the physical bottom safe area in place.
        let sidebarInsets = overlaysIPadSidebar && iPadTabs?.sidebarAvailable == true
            ? iPadTabs?.sidebarInsets : nil
        content
            .frame(maxWidth: usesOverlap ? .infinity : nil)
            .padding(.leading, preservedInsets?.leading ?? 0)
            .padding(.trailing, preservedInsets?.trailing ?? 0)
            .padding(.top, -(sidebarInsets?.top ?? 0))
            .padding(.bottom, -(sidebarInsets?.bottom ?? 0))
            .ignoresSafeArea(.container, edges: usesOverlap ? .horizontal : [])
    }
}

#endif

private struct UsesSwiftUITabBarKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether SwiftUI's `TabView` draws this window's tab bar, as on an
    /// iPhone before iOS 27. Set on that `TabView`, so false in the UIKit
    /// tab containers.
    var usesSwiftUITabBar: Bool {
        get { self[UsesSwiftUITabBarKey.self] }
        set { self[UsesSwiftUITabBarKey.self] = newValue }
    }
}

/// A tab's own stack in SwiftUI's `TabView`, for its screens that hide the
/// tab bar: they tell its router, and the stack asks the tab bar for them
/// (`StackRouter.hidesTabBar(tabIsSelected:selectedTabHidesTabBar:)`).
/// Empty in a presented stack and in the UIKit tab containers.
struct SwiftUITabStack: Equatable {
    fileprivate(set) weak var router: StackRouter?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.router === rhs.router
    }
}

private struct SwiftUITabStackKey: EnvironmentKey {
    static let defaultValue = SwiftUITabStack()
}

extension EnvironmentValues {
    var swiftUITabStack: SwiftUITabStack {
        get { self[SwiftUITabStackKey.self] }
        set { self[SwiftUITabStackKey.self] = newValue }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
private struct AppTabBarVisibility: ViewModifier {
    #if canImport(SwiftUI, _version: 8.0)
    @Environment(\.duoTabContext) private var tabs
    #endif
    @Environment(\.iPadTabContext) private var iPadTabs
    @Environment(\.swiftUITabStack) private var tabStack
    @Environment(\.owningStackRoute) private var owningStackRoute
    @Environment(\.swiftUITabBarEarlyHide) private var tabBarEarlyHide
    @Environment(\.owningTabRoot) private var owningTabRoot
    @State private var owner = UUID()
    @State private var hasAppeared = false
    /// Ends this screen's request to its stack in SwiftUI's `TabView` with
    /// the screen's state. The request outlasts `onDisappear`, which also
    /// comes when the tab is left and when another screen covers this one.
    @StateObject private var lifetime = ViewLifetime()
    let hidden: Bool

    func body(content: Content) -> some View {
        content
            // In SwiftUI's `TabView` the stack's own request, made outside
            // this one, takes its place.
            .toolbar(hidden ? .hidden : .automatic, for: .tabBar)
            .onAppear {
                tellSwiftUITabStack(hidden)
                // The stack's request reaches the tab bar too late for UIKit
                // as the screen is pushed (`SwiftUITabBarEarlyHide`). When
                // the screen shows again, uncovered or with its tab selected
                // again, the stack's request applies alone, as before.
                if !hasAppeared {
                    hasAppeared = true
                    if hidden, let owningTabRoot {
                        tabBarEarlyHide?.hideTabBar(for: owningTabRoot)
                    }
                }
                iPadTabs?.setTabBarHidden(hidden, owner: owner)
                #if canImport(SwiftUI, _version: 8.0)
                if #available(iOS 27.0, *) {
                    tabs?.setTabBarHidden(hidden, owner: owner)
                }
                #endif
            }
            .onChange(of: hidden) { _, value in
                tellSwiftUITabStack(value)
                iPadTabs?.setTabBarHidden(value, owner: owner)
                #if canImport(SwiftUI, _version: 8.0)
                if #available(iOS 27.0, *) {
                    tabs?.setTabBarHidden(value, owner: owner)
                }
                #endif
            }
            .onChange(of: owningStackRoute) { _, _ in
                tellSwiftUITabStack(hidden)
            }
            .onDisappear {
                iPadTabs?.removeTabBarHiddenRequest(owner: owner)
                #if canImport(SwiftUI, _version: 8.0)
                if #available(iOS 27.0, *) {
                    tabs?.removeTabBarHiddenRequest(owner: owner)
                }
                #endif
            }
    }

    /// Tells a tab's stack in SwiftUI's `TabView` what this screen asks of
    /// the tab bar, until the screen has gone.
    private func tellSwiftUITabStack(_ hidden: Bool) {
        guard let router = tabStack.router else { return }
        let owner = owner
        if lifetime.release == nil {
            lifetime.release = { [weak router] in router?.removeTabBarRequest(owner: owner) }
        }
        router.setTabBarHidden(hidden, at: owningStackRoute, owner: owner)
    }
}

/// A tab's own stack in SwiftUI's `TabView` asks the tab bar for its
/// screens: a request made here, outside the stack, takes the place of any
/// that a screen inside makes
/// (`StackRouter.hidesTabBar(tabIsSelected:selectedTabHidesTabBar:)`).
/// Other stacks ask for nothing here. Which kind a stack is never changes
/// in its life, so the branch keeps the stack's identity.
private struct SwiftUITabStackTabBar: ViewModifier {
    /// The tab whose own stack this is; nil for any other stack.
    let tab: RootView?
    /// Read as the stack draws, so a tab that is left holds its request in
    /// the same pass, before its screens change.
    let selectedTab: RootView
    let router: StackRouter
    /// Draws the stack again as any tab's screens change what they ask.
    @ObservedObject var tabStacks: SwiftUITabStacks
    /// Held by reference, so noting the first draw draws nothing again.
    @State private var draws = Draws()

    private final class Draws {
        var isFirst = true
    }

    func body(content: Content) -> some View {
        if let tab {
            content.toolbar(hidesTabBar(for: tab) ? .hidden : .automatic, for: .tabBar)
        } else {
            content
        }
    }

    /// Joins the window's tab stacks as the stack first draws, before any
    /// of its screens can ask, so every later change draws it again.
    private func hidesTabBar(for tab: RootView) -> Bool {
        tabStacks.add(router, for: tab)
        if draws.isFirst { router.viewIsNew() }
        draws.isFirst = false
        return router.hidesTabBar(
            tabIsSelected: tab == selectedTab,
            selectedTabHidesTabBar: tabStacks.screensHideTabBar(in: selectedTab)
        )
    }
}

/// SwiftUI's `TabView` on an iPhone before iOS 26 hides its tab bar for a
/// pushed screen, as the screen's stack asks
/// (`StackRouter.hidesTabBar(tabIsSelected:selectedTabHidesTabBar:)`), only
/// once the push is under way, after UIKit has placed the screen's bottom
/// toolbar above the tab bar; UIKit brings the toolbar down to its place
/// only as the push ends. A push that ends late, as some do under load,
/// leaves the toolbar 49 points high over an empty band for seconds. So a
/// screen of the selected tab's own stack that hides the tab bar
/// (`appTabBarHidden(_:)`) hides it here as it is pushed, before UIKit
/// places its toolbar.
///
/// `setTabBarHidden(_:animated:)` makes the same call to the controller as
/// SwiftUI's own hide, so that hide then changes nothing, and SwiftUI's
/// show once the screen is popped brings the tab bar back as before.
/// Nothing is hidden while something is presented: a screen in a sheet
/// must never hide the tab bar behind it.
struct SwiftUITabBarEarlyHide: Equatable {
    let selectedTab: RootView
    fileprivate let anchor: WindowAnchor

    func hideTabBar(for tab: RootView) {
        guard tab == selectedTab,
              let window = anchor.view?.window,
              let root = window.rootViewController,
              root.presentedViewController == nil,
              let tabs = Self.tabBarController(under: root, in: window),
              !tabs.isTabBarHidden else { return }
        tabs.setTabBarHidden(true, animated: false)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selectedTab == rhs.selectedTab && lhs.anchor === rhs.anchor
    }

    private static func tabBarController(under controller: UIViewController,
                                         in window: UIWindow) -> UITabBarController? {
        if let tabs = controller as? UITabBarController, tabs.viewIfLoaded?.window === window { return tabs }
        for child in controller.children {
            if let found = tabBarController(under: child, in: window) { return found }
        }
        return nil
    }
}

private struct SwiftUITabBarEarlyHideKey: EnvironmentKey {
    static let defaultValue: SwiftUITabBarEarlyHide? = nil
}

extension EnvironmentValues {
    /// Set only by SwiftUI's `TabView` on an iPhone before iOS 26.
    var swiftUITabBarEarlyHide: SwiftUITabBarEarlyHide? {
        get { self[SwiftUITabBarEarlyHideKey.self] }
        set { self[SwiftUITabBarEarlyHideKey.self] = newValue }
    }
}

/// Gives the screens of SwiftUI's `TabView` on an iPhone before iOS 26 the
/// early hide of its tab bar (`SwiftUITabBarEarlyHide`), with a view behind
/// the `TabView` that finds its window.
struct SwiftUITabBarEarlyHideHost: ViewModifier {
    let selectedTab: RootView
    @State private var anchor = WindowAnchor()

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content
                .environment(\.swiftUITabBarEarlyHide,
                             SwiftUITabBarEarlyHide(selectedTab: selectedTab, anchor: anchor))
                .background {
                    WindowAnchorView(anchor: anchor)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
        }
    }
}

private final class WindowAnchor {
    weak var view: UIView?
}

private struct WindowAnchorView: UIViewRepresentable {
    let anchor: WindowAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
#endif

extension View {
    /// SwiftUI shells keep their native preference; owned native containers
    /// receive the same request without inspecting generated controllers.
    func appTabBarHidden(_ hidden: Bool) -> some View {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        modifier(AppTabBarVisibility(hidden: hidden))
        #else
        toolbar(hidden ? .hidden : .automatic, for: .tabBar)
        #endif
    }
}

/// Registers a screen that hides Activity's bar with its window's
/// ActivityPlaceRegistry. Whether it is covered comes from its stack's path,
/// not from onDisappear: switching tabs, re-parenting the Duo and iPad tab
/// hosts and a cancelled back swipe all send disappear and appear while the
/// screen stays on top of its own stack. Appearing and disappearing only
/// refresh from the path. The registration ends when SwiftUI drops the
/// screen's state, which can be some time after its window has closed.
private struct ActivityPlaceRegistration: ViewModifier {
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var stackRouter: StackRouter
    @Environment(\.owningStackRoute) private var owningStackRoute
    @Environment(\.owningTabRoot) private var owningTabRoot
    @State private var owner = UUID()
    @StateObject private var lifetime = ViewLifetime()
    let place: ActivityModel.Place?

    private var registration: ActivityPlaceRegistry.Registration? {
        guard let place else { return nil }
        return ActivityPlaceRegistry.Registration(
            place: place,
            root: owningTabRoot,
            isOnTop: stackRouter.isOnTop(owningStackRoute)
        )
    }

    func body(content: Content) -> some View {
        content
            // These schedule the registry's next turn; nothing publishes
            // here, even when onAppear runs inside setTabBarHidden's layout.
            .onAppear { apply(registration) }
            .onChange(of: registration) { _, newValue in apply(newValue) }
            .onDisappear { apply(registration) }
    }

    private func apply(_ registration: ActivityPlaceRegistry.Registration?) {
        let registry = nav.activityPlaces
        let owner = owner
        if lifetime.release == nil {
            lifetime.release = { registry.remove(owner) }
        }
        if let registration {
            registry.set(registration, for: owner)
        } else {
            registry.remove(owner)
        }
    }
}

extension View {
    /// Hides Activity's bar while this screen is on top of its tab's stack:
    /// a game's page, with Game Detail or still without it, and
    /// conversations. Pass nil while the screen shows nothing that hides it.
    /// Apply inside a stack (`TabStack` or `AppNavigationStack`), which
    /// supplies the StackRouter and the tab.
    func activityPlace(_ place: ActivityModel.Place?) -> some View {
        modifier(ActivityPlaceRegistration(place: place))
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0.85)
@available(iOS 27.1, *)
private struct VerticalNavigationContentLayout: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var hasEmptyTopBand = false

    func body(content: Content) -> some View {
        let reclaimsTop = AppNavigationLayout.reclaimsEmptyVerticalBarTopInset
            // Regular game layouts can put the playable board at the top.
            // Preserve their inset so top-row touches remain available.
            && horizontalSizeClass == .compact
            && toolbarVerticalEdge != nil && hasEmptyTopBand

        content
            .environment(\.isVerticalToolbar, toolbarVerticalEdge != nil)
            .ignoresSafeArea(.container, edges: reclaimsTop ? .top : [])
            // Observe outside ignoresSafeArea to retain the original inset,
            // without a GeometryReader changing the content's ideal size.
            .onGeometryChange(for: Bool.self) { geometry in
                // iOS 27.1 leaves an empty navigation bar at y=24 even when
                // its height and the window's top inset are zero. Keep larger
                // insets for titles/search. The bound is observed behavior,
                // not an Apple contract or a fixed offset to subtract.
                let topInset = geometry.safeAreaInsets.top
                guard topInset > 0,
                      topInset <= AppNavigationLayout.maximumEmptyVerticalBarTopInset
                else { return false }
                let topBand = CGRect(x: 0, y: -topInset,
                                     width: geometry.size.width, height: topInset)
                return !geometry.reservedRegions(kind: .occlusion).contains { region in
                    let frame = region.frame
                    let margins = region.margins
                    let reservedFrame = CGRect(
                        x: frame.minX - margins.leading,
                        y: frame.minY - margins.top,
                        width: frame.width + margins.leading + margins.trailing,
                        height: frame.height + margins.top + margins.bottom
                    )
                    return reservedFrame.intersects(topBand)
                }
            } action: { hasEmptyTopBand = $0 }
    }
}
#endif

/// Keep SDK-specific toolbar presentation alongside the navigation policy.
/// Callers use `isVerticalToolbar` and need no availability branches.
struct AppVerticalToolbarGroup<Content: View>: ToolbarContent {
    var separatesNextGroup: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some ToolbarContent {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            ToolbarItemGroup(placement: .bottomBar, content: content)
                .axisBehavior(.verticalPreferred)
                .visibilityPriority(.high)
            if separatesNextGroup {
                ToolbarSpacer(.fixed, placement: .bottomBar)
            }
        }
        #else
        ToolbarItem(placement: .bottomBar) { EmptyView() }
        #endif
    }
}

/// Direct-view pushes need the same content layout as the stack's routed pushes.
/// Use a value-based NavigationLink for StackRoute, or this wrapper for views:
/// SwiftUI's own link with a view can also stop the app for seconds as its page
/// opens (`PushedPage`).
/// Never link to a game's route by its value: SwiftUI would push it with no
/// page. A game comes with its page, through `StackRouter.openGame(_:using:)`
/// or the window.
struct AppNavigationLink<Label: View, Destination: View>: View {
    private let destination: () -> Destination
    private let label: Label

    init(destination: Destination, @ViewBuilder label: () -> Label) {
        self.destination = { destination }
        self.label = label()
    }

    init(@ViewBuilder destination: @escaping () -> Destination,
         @ViewBuilder label: () -> Label) {
        self.destination = destination
        self.label = label()
    }

    var body: some View {
        NavigationLink {
            PushedPage(destination())
        } label: {
            label
        }
    }
}

extension View {
    /// Boolean destinations have their own navigation content host, independent
    /// of the root and StackRoute destination builder of a stack (`StackHost`).
    /// SwiftUI's own modifier can also stop the app for seconds as the page
    /// opens (`PushedPage`).
    func appNavigationDestination<Destination: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        navigationDestination(isPresented: isPresented) {
            PushedPage(destination())
        }
    }
}

/// The page of a link or a Boolean push, handed to SwiftUI behind one
/// reference.
///
/// Until SwiftUI has worked out, in the background, how to compare the page's
/// types, it compares copies of the page byte by byte, and two copies can then
/// look different though nothing has changed. After such a push SwiftUI drew
/// the new page, and those below it that were pushed the same way or by an
/// item, again and again until that work was done: the app stood still for
/// seconds (seen on iOS 18, 26 and 27, for example as the demo game's Unlock
/// page, All themes or a theme's page opened). A reference is the same in
/// every copy.
///
/// The view that pushes makes a new one each time its own body runs, so its
/// body must not run each time SwiftUI draws the pages again. It did in the
/// challenge form, which its route's closure made with closures of its own
/// (`ChallengeRouteScreen`). On iOS 18 it did in the theme row too, which had
/// a binding made of closures (`SurroundTheme.storedBinding`), and, in a Debug
/// build, in the signed-out Home, which read a closure from the environment.
private struct PushedPage<Page: View>: View {
    private final class Box {
        let page: Page

        init(_ page: Page) {
            self.page = page
        }
    }

    private let box: Box

    init(_ page: Page) {
        box = Box(page)
    }

    var body: some View {
        box.page
            // A pushed screen has no line under its title, though it was
            // built inside the root.
            .environment(\.sceneTitleConnectionLine, nil)
            .activityCustomBar(.pushed)
            .modifier(AppNavigationContentLayout())
            .modifier(DirectDestinationCommands())
    }
}

private struct OwningStackRouteKey: EnvironmentKey {
    static let defaultValue: StackRoute? = nil
}

extension EnvironmentValues {
    var owningStackRoute: StackRoute? {
        get { self[OwningStackRouteKey.self] }
        set { self[OwningStackRouteKey.self] = newValue }
    }
}

private struct ActivityConnectionKey: EnvironmentKey {
    static let defaultValue: ConnectionStatusSource? = nil
}

extension EnvironmentValues {
    /// In a stack with an Activity list, the list's connection status, so a
    /// conversation it pushes goes offline with it. Nil in every other
    /// stack, Messages' own included, and in New game's once its list closes.
    var activityConnection: ConnectionStatusSource? {
        get { self[ActivityConnectionKey.self] }
        set { self[ActivityConnectionKey.self] = newValue }
    }
}

private struct OwningTabRootKey: EnvironmentKey {
    static let defaultValue: RootView? = nil
}

extension EnvironmentValues {
    /// The tab whose stack shows this view. Every stack sets it
    /// (`StackHost`): a tab's stack to its tab, and a presented stack
    /// (sheets, covers, popovers) or a root without tabs (compatibility
    /// scenes, previews) to nil, so presented content never takes its
    /// presenter's tab.
    var owningTabRoot: RootView? {
        get { self[OwningTabRootKey.self] }
        set { self[OwningTabRootKey.self] = newValue }
    }
}

private struct WindowEnvironmentKey: EnvironmentKey {
    static let defaultValue: EnvironmentValues? = nil
}

private struct PlaceEnvironmentKey: EnvironmentKey {
    static let defaultValue: EnvironmentValues? = nil
}

extension EnvironmentValues {
    /// The environment around the window's tabs, for a popover in one of them
    /// (`windowPopover(isPresented:content:)`). Nil without tabs
    /// (compatibility scenes, previews).
    var windowEnvironment: EnvironmentValues? {
        get { self[WindowEnvironmentKey.self] }
        set { self[WindowEnvironmentKey.self] = newValue }
    }

    /// The environment around a `WindowPopover`.
    fileprivate var placeEnvironment: EnvironmentValues? {
        get { self[PlaceEnvironmentKey.self] }
        set { self[PlaceEnvironmentKey.self] = newValue }
    }
}

/// Holds a window's tabs, which find its environment in `windowEnvironment`.
/// `content` gets it too, for the tabs that UIKit hosts outside this view's
/// tree.
///
/// Here and in `windowPopover` the environment is taken with
/// `transformEnvironment`. The one that a view reads with
/// `@Environment(\.self)` is that view's own and not one to hand on: it stays
/// as it is until a value changes that this view has used, and it records what
/// the views below read from it. iOS 18 and 26 read any key of the type
/// `EnvironmentValues` that way, so both keys are optional.
struct WindowEnvironmentHost<Content: View>: View {
    @ViewBuilder let content: (EnvironmentValues?) -> Content

    var body: some View {
        Reader(content: content)
            .transformEnvironment(\.self) { $0.windowEnvironment = $0 }
    }

    private struct Reader: View {
        @Environment(\.windowEnvironment) private var windowEnvironment
        @ViewBuilder let content: (EnvironmentValues?) -> Content

        var body: some View { content(windowEnvironment) }
    }
}

extension View {
    /// The popover of a bar button on a tab's first screen. Its content takes
    /// the window's environment, not the button's. Of a bar's looks it keeps
    /// two: larger symbols and, on the Mac, buttons without a border. What only
    /// the screen or its tab has, such as the screen's theme, `content` has to
    /// set itself.
    ///
    /// SwiftUI hands an open popover its button's environment again with every
    /// change. On a tab's first screen that comes from two hosts in turn
    /// (`TabStack`): an update between the two builds the popover anew, and
    /// what it had opened closes. As the app was left, a theme's page closed
    /// that way on an iPad with iPadOS 18.6, and one with the demo game over it
    /// on an iPad mini with 27.2. The window's environment comes from one host.
    func windowPopover<Popover: View>(
        isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Popover
    ) -> some View {
        modifier(WindowPopover(isPresented: isPresented, popover: content))
            .transformEnvironment(\.self) { $0.placeEnvironment = $0 }
    }
}

private struct WindowPopover<Popover: View>: ViewModifier {
    let isPresented: Binding<Bool>
    @ViewBuilder let popover: () -> Popover
    @Environment(\.placeEnvironment) private var placeEnvironment

    func body(content: Content) -> some View {
        // `windowPopover` sets it around this modifier.
        let environment = placeEnvironment ?? EnvironmentValues()
        content
            // The button keeps its own.
            .environment(\.self, environment)
            .popover(isPresented: isPresented) {
                // As in a bar, where the Mac draws buttons without a border.
                popover().buttonStyle(.borderless)
            }
            // In a bar and its popovers SwiftUI draws symbols larger and, from
            // iOS 26 on, text without a font of its own heavier. Only the
            // symbols' size can be handed on.
            .imageScale(environment.imageScale)
            .environment(\.self, environment.windowEnvironment ?? environment)
    }
}

/// A tab's own stack. Its router is the window's
/// (`NavigationService.stack(for:)`), made with the window and kept for its
/// life: SwiftUI may build this view again, as it does Messages' for a new
/// account, and Profile's in the UIKit containers; the window has emptied
/// those two stacks itself by then (`NavigationService.attach(_:)`). As the
/// window closes, the stack starts over: back to its root, or to the game or
/// Game history its list showed, with their pages
/// (`StackRouter.windowClosed()`).
///
/// A tab's first screen shows no sheet of its own: the window shows it, as it
/// does Home's (`HomeSheets`). In a tab that UIKit hosts, the first screen of
/// this `NavigationStack` gets each change of its environment twice, from the
/// tab's host and then from the stack's own, and SwiftUI builds a sheet anew
/// when its environment comes from another host than before. So a sheet on
/// that screen lost its state and its pushed screens each time the app turned
/// inactive, light and dark switched, the device was turned, or a Duo was
/// folded or unfolded (iPadOS 18.6, 26.5 and 27.2, iOS 27.2). Hung around the
/// stack, a sheet keeps what it holds, but a second sheet that it opens does
/// not. That one lost its screens on iPhones with iOS 18.6 and 26.5 too, where
/// SwiftUI hosts the tabs. Hung from the window, both keep theirs. A pushed
/// screen's sheets keep theirs too, but a second sheet over one of those does
/// not. Home's Appearance popover has to hang from its button, and takes the
/// window's environment instead (`windowPopover(isPresented:content:)`). The
/// conditional moves on a game's card keep their button's: they hold only
/// their scroll place.
///
/// The exception is Settings, the only tab in the UIKit containers with
/// sheets of its own. It is a tab where an iPhone with iOS 27 has the
/// sidebar, on the open Duo and on a large iPhone on its side, and stays one
/// until another tab is chosen. There its sheets still lose the screens
/// pushed in them, but nothing that was entered.
struct TabStack<Content: View>: View {
    private let navigation: StackRouter
    private let content: () -> Content

    /// `tab`'s stack in `window`.
    init(_ tab: RootView, in window: NavigationService,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(window.stack(for: tab), content: content)
    }

    /// A tab's stack, the one its window made (`NavigationService.stack(for:)`).
    init(_ stack: StackRouter, @ViewBuilder content: @escaping () -> Content) {
        assert(stack.tabRoot != nil, "A tab's stack is the window's, which knows its tab")
        navigation = stack
        self.content = content
    }

    var body: some View {
        StackHost(navigation: navigation, content: content)
    }
}

/// The stack of a sheet's, a cover's or a popover's content, or of a root
/// without tabs (compatibility scenes, previews). It owns its router.
///
/// As the root of a sheet's, a cover's or a popover's content it takes the
/// window's navigation from its presenter, not from the environment it
/// inherits: `takesNavigation(of:)` hands it over. On the Mac the content's
/// first build can come before that environment, and the stack's body reads
/// the navigation.
struct AppNavigationStack<Content: View>: View {
    @StateObject private var navigation = StackRouter()
    private let isWindowRoot: Bool
    private let content: () -> Content

    init(isWindowRoot: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.isWindowRoot = isWindowRoot
        self.content = content
    }

    var body: some View {
        StackHost(navigation: navigation, isWindowRoot: isWindowRoot, content: content)
    }
}

/// Owns the root and StackRoute destination layout of a tab's stack
/// (`TabStack`) or a presented one (`AppNavigationStack`). Direct-view and
/// Boolean pushes use AppNavigationLink/appNavigationDestination for the
/// same policy, but don't get a presented stack's size class: none of them
/// changes its bar by it.
struct StackHost<Content: View>: View {
    @EnvironmentObject private var nav: NavigationService
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var gameThemeID = SurroundTheme.standard.rawValue
    @Environment(\.iPadTabContext) private var iPadTabContext
    #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0)
    @Environment(\.duoTabContext) private var duoTabContext
    #endif
    @Environment(\.usesSwiftUITabBar) private var usesSwiftUITabBar
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// The tab whose own stack this is; nil for a presented stack.
    private var rootView: RootView? { navigation.tabRoot }
    @ObservedObject private var navigation: StackRouter
    private let content: () -> Content
    /// This view among those that draw its stack.
    @State private var host = UUID()

    private let isWindowRoot: Bool

    init(navigation: StackRouter, isWindowRoot: Bool = false, content: @escaping () -> Content) {
        self.navigation = navigation
        self.isWindowRoot = isWindowRoot || navigation.tabRoot != nil
        self.content = content
    }

    /// The native Back button belongs to this host, outside the destination's
    /// tint scope. Illustrated garden and keepsake scenes need matching ink.
    private var legacyGameDetailTint: Color? {
        let theme = SurroundTheme.current(storedID: gameThemeID)
        guard theme.usesCustomDetailTint, theme != .feltMeadow,
              let route = navigation.path.last else { return nil }
        return route.showsGameDetail ? theme.foreground : nil
    }

    /// Whether this is a tab's own stack in SwiftUI's `TabView`. A presented
    /// stack is not, though it inherits its presenter's environment.
    private var isSwiftUITabStack: Bool {
        usesSwiftUITabBar && rootView != nil
    }

    var body: some View {
        NavigationStack(path: $navigation.path) {
            content()
                // The window's status under the root's title, where the
                // window says it there; none in a presented stack.
                .rootConnectionLine(rootView)
                // Each screen draws its own custom bar, so it slides with
                // each push and pop between screens that keep the tab bar. A
                // route that shows a game or a conversation draws none, and
                // under one the bar goes and comes in place, with the tab bar.
                .activityCustomBar(.root)
                .modifier(AppNavigationContentLayout())
                .environment(\.owningStackRoute, nil)
                .navigationDestination(for: StackRoute.self) { route in
                    destination(for: route)
                        .activityCustomBar(route.drawsActivityBar ? .pushed : nil)
                        .modifier(AppNavigationContentLayout(overlaysIPadSidebar: route.showsGameDetail))
                        .environment(\.owningStackRoute, route)
                        // A screen that is pushed in an iPad's narrow sheet
                        // first gets the window's size class, regular, and a
                        // moment later the sheet's own. So a game's page began
                        // with a wide window's buttons and changed them once it
                        // knew its width, just as UIKit laid out the bar for
                        // the push. On iPadOS 18 that ended the app: UIKit
                        // dropped its wrapper around a button's view and went
                        // on using a constraint to it. So a presented stack
                        // gives its routes' screens its own class, which is
                        // right by then.
                        .transformEnvironment(\.horizontalSizeClass) {
                            if rootView == nil { $0 = horizontalSizeClass }
                        }
                }
        }
        .modifier(GameDetailLegacyTint(color: legacyGameDetailTint))
        .environmentObject(navigation)
        // Presented stacks reset it: a sheet or popover inherits its
        // presenter's environment, but never hides that tab's bar.
        .environment(\.owningTabRoot, rootView)
        .environment(\.isWindowStack, isWindowRoot)
        .environment(\.iPadTabContext, rootView == nil ? nil : iPadTabContext)
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0)
        // Presented stacks have their own safe area and chrome ownership.
        .environment(\.duoTabContext, rootView == nil ? nil : duoTabContext)
        #endif
        #if os(iOS) && !targetEnvironment(macCatalyst)
        .modifier(SwiftUITabStackTabBar(
            tab: isSwiftUITabStack ? rootView : nil, selectedTab: nav.rootView,
            router: navigation, tabStacks: nav.swiftUITabStacks
        ))
        #endif
        .environment(\.swiftUITabStack, isSwiftUITabStack ? SwiftUITabStack(router: navigation) : SwiftUITabStack())
        // Each holds the stack alone: UIKit's caches keep the environment of
        // a view that has gone, and would keep this whole view too.
        .environment(\.openPlayerProfile) { [navigation] in navigation.openProfile($0) }
        .environment(\.openPlayerConversation) { [navigation] in navigation.openConversation($0) }
        .onAppear { nav.hostAppeared(host, of: navigation, inSelectedTab: isInSelectedTab) }
        .onDisappear { navigation.hostDisappeared(host) }
        .onChange(of: nav.rootView) { _, _ in
            navigation.tabChanged(for: host, isSelected: isInSelectedTab)
        }
    }

    private var isInSelectedTab: Bool { rootView == nil || rootView == nav.rootView }

    @ViewBuilder
    private func destination(for route: StackRoute) -> some View {
        switch route {
        case .homeGame, .historyGame, .publicGame, .game:
            GameRouteScreen(route: route)
        case .gameHistory:
            GameHistoryView()
        case .waitingGames:
            ActivityRouteList()
        #if targetEnvironment(macCatalyst)
        case .macDemo:
            if let demo = nav.demoGames.presentation {
                MacDemoRouteScreen(navigation: navigation, presentation: demo)
            }
        #endif
        case .playerHistory(let playerID, let opponentID):
            if let player = navigation.users[playerID] {
                GameHistoryView(player: player, opponentID: opponentID,
                                perspectivePlayerID: opponentID ?? playerID)
            }
        case .playerActiveGames(let playerID):
            if let player = navigation.users[playerID],
               let games = navigation.activeGamesByPlayer[playerID] {
                PlayerActiveGamesView(player: player, games: games)
            }
        case .profile(let playerID, let selectionID):
            PlayerProfileView(playerID: playerID, seedUser: navigation.users[playerID],
                              selectionID: selectionID)
        case .playerAbout(let playerID):
            if let profile = navigation.aboutProfilesByPlayer[playerID] {
                PlayerAboutView(profile: profile)
            }
        case .messagesConversation(let playerID), .conversation(let playerID):
            if let user = navigation.users[playerID] {
                MessagesConversationView(peer: user)
                    .environment(\.activityConnection, navigation.activityConnection)
            }
        case .challenge(let id):
            if let draft = navigation.drafts[id] {
                ChallengeRouteScreen(navigation: navigation, id: id, draft: draft)
            }
        case .opponentPicker(let id):
            if let selection = navigation.selections[id] {
                UserSelectionView(selection: selection)
                    .navigationTitle("Select your opponent ")
                    .navigationBarTitleDisplayMode(.inline)
            }
        case .activityItem(let itemID):
            ActivityItemCard(itemID: itemID)
        }
    }
}

#if targetEnvironment(macCatalyst)
/// Keep the dismissal closure out of the stack's destination builder,
/// just as for the challenge form below.
private struct MacDemoRouteScreen: View {
    let navigation: StackRouter
    let presentation: DemoGamePresentation

    var body: some View {
        DemoGameView(presentation: presentation) { navigation.remove(.macDemo) }
    }
}
#endif

/// A challenge's form as a route's page. SwiftUI calls
/// `StackHost.destination(for:)` each time it draws the pages again
/// (`PushedPage`). The form takes closures, so made there it was a new one
/// every time, with new links to its time and rules settings, and the app
/// stopped for seconds as one of them opened. This holds only what stays the
/// same.
private struct ChallengeRouteScreen: View {
    let navigation: StackRouter
    let id: UUID
    let draft: ChallengeDraft

    var body: some View {
        CustomGameForm(onChallengeCreated: { navigation.remove(.challenge(id)) },
                       draft: draft,
                       onChooseOpponent: { navigation.openOpponentPicker(for: draft) })
            .navigationTitle("Challenge")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// What a game's route shows, from its page (`StackRouter.pages`): Game
/// Detail once the game has come, and until then a screen that says it
/// loads, or that it could not (`UnloadedGameScreen`). A game the app has no
/// copy of loads through the window (`NavigationService.loadPage(at:in:)`),
/// wherever its route is, so the load carries on while another screen or tab
/// hides this one, and appearing again starts no second one. A page that
/// failed loads once more by Try again, as its stack comes on screen again
/// while it is on top (`NavigationService.hostAppeared`), as when its tab is
/// shown, or for a new account. The user's own game can also come by the
/// socket, to a page that loads it or failed. A list's route whose page has
/// gone names no game: it says it failed, with no Try again. As the route
/// leaves, its page goes at once, and the screen keeps what the page showed
/// until it has gone, or until the next game comes to the same route, which
/// it then shows too.
private struct GameRouteScreen: View {
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var navigation: StackRouter
    @Environment(\.restoredMainWindow) private var restore
    let route: StackRoute
    /// What the route's page showed last.
    @State private var shownLast: Shown?

    private enum Form { case game, loading, failed }

    /// What a page shows, as this screen draws it.
    private struct Shown: Equatable {
        var form: Form
        var gameID: Int?
        var showsCarousel: Bool
    }

    /// What the route's page shows, while it has one.
    private var pageShows: Shown? {
        guard let page = navigation.pages[route] else { return nil }
        let form: Form = switch page.content {
        case .shown: .game
        case .loading: .loading
        case .failed: .failed
        }
        return Shown(form: form, gameID: page.gameID, showsCarousel: page.showsCarousel)
    }

    private var shown: Shown {
        if let pageShows { return pageShows }
        // A route still on the stack has lost its page, and says so. One
        // that is leaving keeps what its page showed, and Game Detail then
        // draws the game it showed (`LastShownGame`).
        if navigation.path.contains(route) {
            return Shown(form: .failed, gameID: shownLast?.gameID ?? route.ownGameID, showsCarousel: false)
        }
        return shownLast ?? Shown(form: .loading, gameID: route.ownGameID, showsCarousel: false)
    }

    var body: some View {
        let shown = shown
        Group {
            switch shown.form {
            case .game:
                let mode = restore?.mode(for: shown.gameID, tab: navigation.tabRoot)
                GameDetailView(currentGame: Binding(
                    get: { navigation.pages[route]?.game },
                    set: { navigation.updateShownGame($0, at: route) }
                ), allowsActiveGamesCarousel: shown.showsCarousel, zenMode: mode?.zen ?? false,
                   interaction: mode?.interaction ?? .forGame(), hasRestoredChatPanel: mode != nil)
            case .loading, .failed:
                UnloadedGameScreen(route: route, hasFailed: shown.form == .failed)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        // As Game Detail asks, from the push on: the tab bar would otherwise
        // go only as the game comes.
        .appTabBarHidden(true)
        // Activity's bar never shows on a game's route: the loading and error
        // screens hide it until the game loads, and then the loaded Game
        // Detail registers its own place.
        .activityPlace(shown.form == .game ? nil : .unloadedGame)
        .onChange(of: pageShows, initial: true) { _, pageShows in
            if let pageShows { shownLast = pageShows }
        }
        #if DEBUG
        .modifier(GameControlCycleScreen())
        #endif
    }
}

/// A game's page without Game Detail: it says that its game loads, or that it
/// could not be loaded, with Try again. It wears the games' theme, as Game
/// Detail does, and draws what Game Detail draws for itself: the sidebar's
/// toggle, and the window's connection status.
private struct UnloadedGameScreen: View {
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var navigation: StackRouter
    @Environment(\.connectionStatus) private var connection
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var gameThemeID = SurroundTheme.standard.rawValue
    let route: StackRoute
    let hasFailed: Bool

    var body: some View {
        // At large text sizes in landscape the page scrolls.
        ViewThatFits(in: .vertical) {
            card
            ScrollView { card }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeSceneBackdrop() }
        .navigationTitle("Game")
        .iPadSidebarToggle()
        // As Game Detail does, a departing screen gives the window back at
        // once.
        .surroundTheme(.current(storedID: gameThemeID), ownsWindow: navigation.path.contains(route))
    }

    private var card: some View {
        VStack(spacing: 16) {
            if hasFailed {
                ContentUnavailableView {
                    Label("Unable to load game", systemImage: "squareshape.split.3x3")
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gamePageError)
                } description: {
                    Text("Check your connection and try again. The game may no longer be available.")
                } actions: {
                    // A list's route whose page went names no game to load.
                    // A page that slides away keeps what it showed.
                    if navigation.pages[route] != nil || route.ownGameID != nil || !navigation.path.contains(route) {
                        Button("Try again") { nav.retryPage(at: route, in: navigation) }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gamePageRetry)
                    }
                }
                // Its own height: it would otherwise fill the page.
                .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView("Loading game…")
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gamePageLoading)
            }
            if let connection {
                UnloadedGameStatusLine(connection: connection, bar: nav.activityBar)
            }
        }
        .frame(maxWidth: 420)
        .modifier(HomeCardOnScene(padding: 24))
        .padding()
        .frame(maxWidth: .infinity)
    }
}

/// The window's connection status on a game's page without Game Detail, which
/// hides the root's line and Activity's bar: the words, with Retry once OGS
/// can't be reached. None where the Now section beside the page says it.
private struct UnloadedGameStatusLine: View {
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.iPadTabContext) private var iPadTabContext
    @ObservedObject var connection: ConnectionStatusSource
    /// Says whether the Now section has room for a row, as it changes.
    @ObservedObject var bar: ActivityBarState

    private var isBesideNowSection: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        iPadTabContext?.activitySidebar == .shown
        #endif
    }

    var body: some View {
        if connection.dimsActivityActions,
           !(isBesideNowSection && bar.nowSectionSaysStatus && bar.nowSectionRows > 0) {
            ActivityStatusLine(connection: connection, socket: ogs.socketStatus,
                               statusIdentifier: SurroundUITestContract.AccessibilityID.gamePageStatus,
                               retryIdentifier: SurroundUITestContract.AccessibilityID.gamePageStatusRetry)
        }
    }
}
#endif
