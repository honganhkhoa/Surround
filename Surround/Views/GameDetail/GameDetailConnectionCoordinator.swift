//
//  GameDetailConnectionCoordinator.swift
//  Surround
//

import Foundation
import Combine

/// Owns the realtime game subscription for one `GameDetailView` identity.
///
/// SwiftUI retains this owner in `@State` while a pushed destination covers the
/// game. Destroying the host route releases its claim even when the game does
/// not appear again, and so does a page put at that route that has to load
/// another game: Game Detail goes then, but UIKit's caches can keep it for a
/// while. The service remains the source of truth for the game.
final class GameDetailConnectionCoordinator {
    let ownerID: UUID
    private(set) var connectedGameID: Int?
    private weak var connectedService: OGSService?
    private weak var requestedService: OGSService?
    private var requestedGame: Game?
    private var isOwnerActive = true
    private var isRoutePresent = true
    private weak var observedRouter: StackRouter?
    private var owningRoute: StackRoute?
    private var lifetimeObservation: AnyCancellable?
    private var onCanonicalGame: ((Game) -> Void)?

    init(ownerID: UUID = UUID()) {
        self.ownerID = ownerID
    }

    deinit {
        releaseOwnedConnection()
    }

    /// Observe the stack directly: a covered SwiftUI view need not appear again
    /// for a tab switch to suspend or resume its connection.
    func observeLifetime(
        in router: StackRouter,
        route: StackRoute?,
        onCanonicalGame: @escaping (Game) -> Void
    ) {
        guard route.map({ router.path.contains($0) }) ?? true else {
            release()
            return
        }
        isRoutePresent = true
        self.onCanonicalGame = onCanonicalGame
        guard observedRouter !== router || owningRoute != route else { return }
        lifetimeObservation?.cancel()
        observedRouter = router
        owningRoute = route
        // Whether the page has a game at all: another copy of the same game,
        // which this object's own answer may put there, is no news.
        let hasGame = router.$pages
            .map { pages in route.map { !$0.showsGameDetail || pages[$0]?.game != nil } ?? true }
            .removeDuplicates()
        lifetimeObservation = Publishers.CombineLatest3(router.$isActive, router.$path, hasGame)
            // A window that comes back shows its games on the same stacks, in
            // screens of its own. This one can outlive the window that closed,
            // and would connect its game again beside theirs.
            .prefix(untilOutputFrom: router.windowCloses)
            .sink { [weak self] _ in
                self?.release()
            } receiveValue: { [weak self] isActive, path, hasGame in
                guard let self else { return }
                guard hasGame, route.map({ path.contains($0) }) ?? true else {
                    self.release()
                    return
                }
                self.isOwnerActive = isActive
                self.updateConnection()
            }
    }

    /// Acquires the requested game and returns the service's canonical model.
    ///
    /// Switching games releases the previous claim first. Reacquiring the same
    /// id is intentionally idempotent because it uses the same owner token.
    @discardableResult
    func connect(to requestedGame: Game, using ogs: OGSService) -> Game {
        guard isRoutePresent else { return requestedGame }
        guard let requestedGameID = requestedGame.ogsID else {
            release()
            return requestedGame
        }

        if connectedGameID != requestedGameID || connectedService !== ogs {
            releaseOwnedConnection()
        }

        self.requestedGame = requestedGame
        requestedService = ogs
        return updateConnection() ?? requestedGame
    }

    /// End this route's intent. Activity changes cannot reacquire it afterward.
    func release() {
        isRoutePresent = false
        isOwnerActive = false
        lifetimeObservation?.cancel()
        lifetimeObservation = nil
        observedRouter = nil
        owningRoute = nil
        requestedGame = nil
        requestedService = nil
        onCanonicalGame = nil
        releaseOwnedConnection()
    }

    @discardableResult
    private func updateConnection() -> Game? {
        guard isOwnerActive, let requestedGame, let ogs = requestedService else {
            releaseOwnedConnection()
            return self.requestedGame
        }

        let canonicalGame = ogs.connect(
            to: requestedGame,
            withChat: true,
            owner: .detail(ownerID)
        )
        connectedService = ogs
        connectedGameID = canonicalGame.ogsID
        self.requestedGame = canonicalGame
        onCanonicalGame?(canonicalGame)
        return canonicalGame
    }

    private func releaseOwnedConnection() {
        guard let connectedGameID else {
            return
        }

        let service = connectedService
        self.connectedGameID = nil
        connectedService = nil
        service?.releaseConnection(
            gameID: connectedGameID,
            owner: .detail(ownerID)
        )
    }
}

/// The game a screen last drew. Back lets the game go while its page still
/// slides away, and one pass without a game would take the whole Game Detail
/// away: the next builds it again, and the tab bar comes back too early, or
/// comes and goes. `onChange` notes a game a pass too late for that, so the
/// screen notes it as it draws, by reference, which redraws nothing, as
/// `ActivityBarLastDrawn` does.
final class LastShownGame {
    private var game: Game?

    /// What to draw: `game`, or while there is none, the one drawn last.
    /// There is none at all only until the first.
    func keep(_ game: Game?) -> Game? {
        if let game { self.game = game }
        return self.game
    }
}
