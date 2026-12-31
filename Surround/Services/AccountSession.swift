//
//  AccountSession.swift
//  Surround
//

import Combine
import SwiftUI

/// One OGS connection, overview and set of game subscriptions. A sign-in
/// change updates that same service and the navigation of every open scene.
/// A scene owns its navigation. Nothing here keeps a closed scene alive.
@MainActor
final class AccountSession {
    let ogs: OGSService

    private var accountChanges: AnyCancellable?

    init(ogs: OGSService, windows: AppWindowCoordinator? = nil) {
        self.ogs = ogs
        if let windows {
            accountChanges = ogs.$user
                .map { $0?.id }
                .removeDuplicates()
                .dropFirst()
                .sink { [weak windows] _ in windows?.discardAccountHandoffs() }
        }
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
    private var activeWindows: Set<UUID> = []
    var hasActiveWindow: Bool { !activeWindows.isEmpty }
    private var hasLaunched = false
    private var isForeground = false

    /// An inactive window (an alert, the menu bar, a move to another
    /// window) is still on screen. Start work on the first activation,
    /// wind it down when the last visible scene leaves. A disconnected
    /// scene can leave without passing through the background.
    func update(window: UUID, phase: ScenePhase?) -> Change? {
        if phase == .active { activeWindows.insert(window) }
        else { activeWindows.remove(window) }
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

/// Main windows provide Now and Activity. Settings and dedicated game
/// windows have neither, so a turn elsewhere can use a silent banner.
enum MacGameNotice: Equatable {
    case quiet
    case banner

    init(route: AppRoute?, focusedWindow: NavigationService.WindowRole?, notificationsEnabled: Bool,
         hasVisibleScene: Bool = true) {
        // A foreground app can have no open windows. A visible scene that
        // is still attaching, in contrast, may already show this turn.
        if focusedWindow == nil, !hasVisibleScene, notificationsEnabled, route != nil {
            self = .banner
            return
        }
        guard notificationsEnabled, let route, let focusedWindow else {
            self = .quiet
            return
        }
        switch focusedWindow {
        case .main: self = .quiet
        case .settings: self = .banner
        case .game(let current): self = route.ogsGameID.map(GameWindowID.game) == current ? .quiet : .banner
        }
    }
}

/// The user's saved preference and the system's permission are separate.
/// A blocked account may always opt out, even after losing a subscription.
struct MacNotificationOptions {
    enum Access: Equatable { case checking, ready, denied, failed }
    enum Notice: Equatable { case beta, signedOut, supporter, denied, failed }

    let production: Bool
    let account: Int?
    let eligible: Bool
    let enabled: Bool
    let access: Access

    var notice: Notice? {
        if !production { return .beta }
        if account == nil { return .signedOut }
        if !eligible { return .supporter }
        if access == .denied { return .denied }
        if access == .failed { return .failed }
        return nil
    }

    var canEnable: Bool {
        production && account != nil && eligible && (access == .ready || access == .failed)
    }

    var canToggle: Bool { enabled || canEnable }

    var canEditEvents: Bool {
        production && account != nil && eligible && enabled && access == .ready
    }

    func canApplyGrant(for requestedAccount: Int) -> Bool {
        canEnable && account == requestedAccount && !enabled
    }
}
