//
//  AccountSession.swift
//  Surround
//

import SwiftUI

/// One OGS connection, overview and set of game subscriptions. A sign-in
/// change updates that same service and the navigation of every open scene.
/// A scene owns its navigation. Nothing here keeps a closed scene alive.
@MainActor
final class AccountSession {
    let ogs: OGSService

    init(ogs: OGSService) {
        self.ogs = ogs
    }

    func makeNavigation(gameWindow: GameWindowID? = nil) -> NavigationService {
        let navigation = NavigationService(gameWindow: gameWindow)
        navigation.attach(ogs)
        return navigation
    }

    enum Change: Equatable {
        case foreground(firstLaunch: Bool)
        case background
    }

    private var foregroundWindows: Set<UUID> = []
    private var hasLaunched = false
    private var isForeground = false

    /// An inactive window (an alert, the menu bar, a move to another
    /// window) is still on screen. Start work on the first activation,
    /// wind it down when the last visible scene leaves. A disconnected
    /// scene can leave without passing through the background.
    func update(window: UUID, phase: ScenePhase?) -> Change? {
        if phase == .active || phase == .inactive {
            foregroundWindows.insert(window)
        } else {
            foregroundWindows.remove(window)
        }
        if !isForeground && phase == .active {
            let first = !hasLaunched
            hasLaunched = true
            isForeground = true
            return .foreground(firstLaunch: first)
        }
        if isForeground && foregroundWindows.isEmpty {
            isForeground = false
            return .background
        }
        return nil
    }
}

/// A main window exposes waiting games through Activity, Now or the
/// in-game control. A dedicated window intentionally has none of those.
/// Keep it on its game and allow a quiet banner for another game only.
enum MacGameNotice: Equatable {
    case quiet
    case banner

    init(route: AppRoute?, focusedGame: GameWindowID?, notificationsEnabled: Bool) {
        guard notificationsEnabled, let gameID = route?.ogsGameID, let focusedGame,
              focusedGame != .game(gameID) else {
            self = .quiet
            return
        }
        self = .banner
    }
}
