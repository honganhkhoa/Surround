//
//  AppWindowCoordinator.swift
//  Surround
//

import Foundation
import Combine
#if MAIN_APP
import UIKit
#endif

/// Stable identity for a game scene. A demo has no server ID.
enum GameWindowID: Codable, Hashable {
    static let groupID = "game"
    case game(Int)
    case demo(UUID)
}

extension AppRoute {
    init?(notification: [AnyHashable: Any]) {
        guard let name = notification["rootView"] as? String,
              let root = RootView(rawValue: name) else { return nil }
        // A received challenge has no game yet. Only that specific push
        // may open Home without a numeric game ID.
        if notification["notificationCategory"] as? String == SettingKey<Bool>.notificationOnChallengeReceived.mainName {
            guard root == .home, notification["ogsGameId"] == nil else { return nil }
            self.init(rootView: .home)
            return
        }
        guard let number = notification["ogsGameId"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let id = number as? Int else { return nil }
        self.init(rootView: root, ogsGameID: id)
    }
}

/// UIKit can coalesce scene activation without sending either a window
/// or an error. Expire that attempt so the next user action can retry.
/// Only the attachment point decides what to do with a successful launch.
@MainActor
final class MainWindowActivation<Payload> {
    private var pending: (id: UUID, payload: Payload)?

    func request(_ payload: Payload, using activate: (@escaping () -> Void) -> Void) {
        // Repeated taps change the destination, not the number of windows.
        if let id = pending?.id {
            pending = (id, payload)
            return
        }
        let id = UUID()
        pending = (id, payload)
        let release = { [weak self] in
            guard self?.pending?.id == id else { return }
            self?.pending = nil
        }
        activate(release)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { release() }
    }

    @discardableResult
    func attached() -> Payload? {
        defer { pending = nil }
        return pending?.payload
    }
}

/// The application routes once. Each scene owns the navigation that carries
/// out a route, including its presentation dismissal and superchat hold.
@MainActor
final class AppWindowCoordinator: ObservableObject {
    private struct Entry {
        let owner: UUID
        let attached: Int
        weak var navigation: NavigationService?
        let activate: () -> Void
    }

    private let focus: AppAnnouncerWindowRegistry
    private let supportsMultipleScenes: Bool
    private let requestMain: (@escaping () -> Void) -> Void
    private var attachmentCount = 0
    private let mainRequest = MainWindowActivation<Void>()
    private var entries: [UUID: Entry] = [:]
    /// A link may have only an ID. It still needs to reserve its scene
    /// until UIKit attaches the window, just like a board handed over in memory.
    private struct Launch {
        let ticket: UUID
        var handoff: GameWindowRequest?
    }
    private var openings: [GameWindowID: Launch] = [:]
    @Published private(set) var waiting: AppRoute?
    @Published private(set) var attachedGames: [UUID: GameWindowID] = [:]

    /// A scene's SwiftUI content and its UIKit window can arrive in
    /// either order. Publish the actual attachments outside UIKit layout
    /// and coalesce stale disconnects using the current owners.
    private func updateGameWindows() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let games = self.entries.compactMapValues { $0.navigation?.gameWindow }
            if games != self.attachedGames { self.attachedGames = games }
        }
    }

    var frontmostNavigation: NavigationService? {
        guard let id = focus.frontmostWindow else { return nil }
        return entries[id]?.navigation
    }

    /// Settings can outlive the window that opened it. A game scene is
    /// never a substitute for a main window, even when it has focus.
    var preferredMainNavigation: NavigationService? {
        preferred { $0.windowRole == .main }?.navigation
    }

    init(focus: AppAnnouncerWindowRegistry, supportsMultipleScenes: Bool = true,
         requestMain: @escaping (@escaping () -> Void) -> Void = { _ in }) {
        self.focus = focus
        self.supportsMultipleScenes = supportsMultipleScenes
        self.requestMain = requestMain
    }

    func connect(_ navigation: NavigationService, owner: UUID, activate: @escaping () -> Void) {
        if let game = navigation.gameWindow {
            // A move still needs a receipt from the board itself.
            if openings[game]?.handoff == nil { openings[game] = nil }
        } else if navigation.windowRole == .main {
            mainRequest.attached()
        }
        entries = entries.filter { $0.value.navigation != nil }
        let id = navigation.announcerWindow
        let order: Int
        if let previous = entries[id], previous.owner == owner {
            order = previous.attached
        } else {
            attachmentCount += 1
            order = attachmentCount
        }
        entries[id] = Entry(owner: owner, attached: order, navigation: navigation, activate: activate)
        updateGameWindows()
        // Attachment runs in a UIKit layout pass. Defer the cold launch
        // until SwiftUI can publish navigation. A newer tap can replace it.
        if waiting != nil {
            DispatchQueue.main.async { [weak self] in self?.deliverWaitingRoute() }
        }
    }

    func disconnect(_ window: UUID, owner: UUID) {
        guard let entry = entries[window], entry.owner == owner else { return }
        entries[window] = nil
        if let game = entry.navigation?.gameWindow,
           !entries.values.contains(where: { $0.navigation?.gameWindow == game }) {
            // The recipient closed before acknowledging a handoff. A
            // later window for the same game must never pop that source.
            openings[game] = nil
        }
        updateGameWindows()
        entry.navigation?.windowClosed()
    }

    private func preferred(_ matches: (NavigationService) -> Bool) -> Entry? {
        let candidates = entries.filter { $0.value.navigation.map(matches) ?? false }
        if let id = focus.windows.preferredWindow(among: Set(candidates.keys)) {
            return candidates[id]
        }
        // Before the focus anchors arrive, use the most recently attached
        // matching scene. A random window ID says nothing about its order.
        return candidates.values.max { $0.attached < $1.attached }
    }

    @discardableResult
    func focusGame(_ id: GameWindowID) -> Bool {
        guard let existing = preferred({ $0.gameWindow == id }) else { return false }
        existing.navigation?.revealDedicatedGame()
        existing.activate()
        return true
    }

    /// A user picked a game locally. Bring the source forward only when
    /// it will display the game. Settings can be a different window.
    func openLocalGame(_ route: AppRoute, in source: NavigationService, loaded: Game? = nil,
                       activate: () -> Void = {}, separately: (GameWindowID) -> Void) {
        guard let id = route.ogsGameID, !focusGame(.game(id)), openings[.game(id)] == nil else { return }
        switch source.placement(forGameLink: route) {
        case .current:
            break
        case .staged(let tab):
            source.select(tab)
        case .inTab:
            source.requestGameOpen(route)
            // The same completion path as a Home fetch. Never complete
            // another game or a request deferred by a covering sheet.
            if let loaded, loaded.ogsID == id, let pending = source.pendingGameOpen,
               pending.ogsGameID == id, pending.rootView == route.rootView {
                source.finishGameOpen(pending, with: loaded)
            }
        case .separate:
            separately(.game(id))
            return
        }
        activate()
    }

    /// One open per key, including the time between requesting a scene
    /// and UIKit actually attaching its window. The timeout only releases
    /// the handoff. It can never carry out a delayed Back.
    func request(_ opening: GameWindowRequest, launch: (GameWindowID) -> Void) {
        requestWindow(opening.id, handoff: opening, launch: launch)
    }

    func requestGameWindow(_ id: GameWindowID, launch: (GameWindowID) -> Void) {
        guard case .game(let number) = id, number > 0 else { return }
        requestWindow(id, handoff: nil, launch: launch)
    }

    private func requestWindow(_ id: GameWindowID, handoff: GameWindowRequest?, launch: (GameWindowID) -> Void) {
        guard openings[id] == nil else { return }
        // An existing board may have its own study. Focus it, but never
        // close the source without a recipient for this particular request.
        if focusGame(id) { return }
        let ticket = handoff?.ticket ?? UUID()
        openings[id] = Launch(ticket: ticket, handoff: handoff)
        launch(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.cancel(id, ticket: ticket)
        }
    }

    /// A sign-out followed by a quick sign-in can return to the same
    /// numeric ID before UIKit attaches the requested scene. Retain the
    /// reservation, but never give it the old board or a delayed Back.
    /// A local demo is independent of the OGS session.
    func discardAccountHandoffs() {
        for id in openings.keys {
            if case .game = id { openings[id]?.handoff = nil }
        }
    }

    func opening(_ id: GameWindowID, for account: Int?) -> GameWindowRequest? {
        guard let opening = openings[id]?.handoff, opening.belongs(to: account) else { return nil }
        return opening
    }

    func cancel(_ id: GameWindowID, ticket: UUID) {
        guard openings[id]?.ticket == ticket else { return }
        openings[id] = nil
        // A failed scene activation must not swallow a later notification.
        // A newer route has already replaced or cleared the waiting one.
        if case .game(let number) = id, waiting?.ogsGameID == number {
            deliverWaitingRoute()
        }
    }

    func confirm(_ id: GameWindowID, ticket: UUID, in window: NavigationService, account: Int?) {
        guard window.gameWindow == id, entries[window.announcerWindow]?.navigation === window,
              let opening = opening(id, for: account), opening.ticket == ticket else { return }
        openings[id] = nil
        opening.finish()
    }

    @discardableResult
    func handle(url: URL, from source: NavigationService, ownGames: [Int: Game] = [:]) -> Bool {
        let link = OGSGameLink(url.absoluteString)
        guard let route = AppRoute(url: url) ?? link.flatMap({ $0.route(ownGame: ownGames[$0.gameID] != nil) }) else {
            return false
        }
        open(route, from: source)
        return true
    }

    func open(_ route: AppRoute, from source: NavigationService? = nil) {
        if waiting != nil { waiting = nil }
        if let id = route.ogsGameID {
            if focusGame(.game(id)) { return }
            // A tap can arrive between Open in New Window and the first
            // attachment. Keep the existing window and its draft intact.
            if openings[.game(id)] != nil {
                waiting = route
                return
            }
        }

        // Even the widget's Home link resets stacks. On a multi-window
        // device, choose another window before discarding local work.
        func canReceive(_ navigation: NavigationService) -> Bool {
            guard navigation.windowRole == .main else { return false }
            #if targetEnvironment(macCatalyst)
            // These use their own windows and leave the tab stacks intact.
            if route.rootView == .settings || route.rootView == .about { return true }
            #endif
            return !supportsMultipleScenes || !navigation.hasWorkToPreserve
        }
        if let source, canReceive(source) {
            // UIKit can deliver a URL before the window reader registers.
            source.handleExternal(route)
            return
        }
        if supportsMultipleScenes, let id = route.ogsGameID {
            if let source, let tab = source.stagedGameTab(id) {
                source.select(tab)
                return
            }
            // A notification or a link that needs another window can use
            // a visible copy or uncover a pending stone or local study.
            if let visible = preferred({ $0.displaysGame(id) }) {
                visible.activate()
                return
            }
            if let staged = preferred({ $0.stagedGameTab(id) != nil }),
               let navigation = staged.navigation, let tab = navigation.stagedGameTab(id) {
                navigation.select(tab)
                staged.activate()
                return
            }
        }
        if let main = preferred(canReceive), let navigation = main.navigation {
            main.activate()
            navigation.handleExternal(route)
        } else {
            waiting = route
            requestMainIfNeeded()
        }
    }

    /// On cold launch wait for the system's first scene. That scene can
    /// restore a different game, in which case a main window is still
    /// needed. Later on the Mac every scene may have been closed.
    private func requestMainIfNeeded() {
        guard attachmentCount > 0 else { return }
        // A failed activation must not expire the pending notification.
        mainRequest.request((), using: requestMain)
    }

    func deliverWaitingRoute() {
        if let waiting { open(waiting) }
    }
}

#if MAIN_APP
extension AppWindowCoordinator {
    static let shared = AppWindowCoordinator(
        focus: AppAnnouncer.windows, supportsMultipleScenes: UIApplication.shared.supportsMultipleScenes
    ) { failed in
        let application = UIApplication.shared
        guard application.supportsMultipleScenes else { failed(); return }
        application.activateSceneSession(for: UISceneSessionActivationRequest()) { _ in failed() }
    }

    func connect(_ navigation: NavigationService, owner: UUID, window: UIWindow) {
        if let id = navigation.gameWindow, let scene = window.windowScene,
           let existing = preferred({ $0.gameWindow == id && $0 !== navigation }) {
            existing.activate()
            UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
            return
        }
        let windowID = navigation.announcerWindow
        connect(navigation, owner: owner) { [weak window] in
            guard let window, let scene = window.windowScene, scene.activationState != .unattached,
                  !window.isKeyWindow || scene.activationState != .foregroundActive ||
                  AppAnnouncer.windows.frontmostWindow != windowID else { return }
            UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: scene.session))
        }
    }
}
#endif
