//
//  AccountSession+System.swift
//  Surround
//

import SwiftUI
import WidgetKit

/// Created only by production windows. A preview or an offline journey must
/// never initialize a real socket, read the live account or update widgets.
@MainActor
final class LiveAccount {
    static let shared = LiveAccount()

    let session: AccountSession
    private var foreground: UUID?
    private var hasWidgets = false
    private var backgroundTask: PlatformBackgroundTask?
    private var backgroundRequest: UUID?
    private var needsInitialOverview = true

    private init() {
        let ogs = OGSService()
        ogs.superchatStore = .shared
        session = AccountSession(ogs: ogs, windows: .shared)
    }

    func update(window: UUID, phase: ScenePhase?) {
        let wasActive = session.hasActiveWindow
        switch session.update(window: window, phase: phase) {
        case .foreground(let firstLaunch):
            if !firstLaunch { session.ogs.refreshVisiblePublicGames() }
            enterForeground()
        case .background:
            enterBackground()
        case nil:
            if !wasActive, session.hasActiveWindow { resumeVisibleAccount() }
        }
    }

    /// A click can arrive without any background transition. A cold launch
    /// gets its fresh overview from enterForeground instead.
    func openedNotification() {
        guard foreground != nil else { return }
        session.ogs.refreshAfterNotification()
    }

    private func resumeVisibleAccount() {
        SurroundService.shared.retryPendingPushUpdates()
        let ogs = session.ogs
        guard let visit = foreground, ogs.isLoggedIn, userDefaults[.notificationEnabled] == true else { return }
        // A badge-only push leaves no item in Notification Center. A simple
        // window handoff needs no new socket or network overview.
        ogs.reapplyKnownBadge()
        let generation = ogs.authenticationGeneration
        let revision = ogs.appliedOverviewCount
        UNUserNotificationCenter.current().getDeliveredNotifications { [weak self] notifications in
            let ids = notifications.compactMap { notification -> String? in
                let request = notification.request
                return AppRoute(notification: request.content.userInfo) == nil ? nil : request.identifier
            }
            guard !ids.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self, self.foreground == visit, self.session.hasActiveWindow else { return }
                let ogs = self.session.ogs
                guard ogs.authenticationGeneration == generation else { return }
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
                if ogs.appliedOverviewCount == revision { ogs.refreshAfterNotification() }
            }
        }
    }

    private func enterForeground() {
        endBackgroundTask()
        SurroundService.shared.retryPendingPushUpdates()
        let visit = UUID()
        foreground = visit
        WidgetCenter.shared.getCurrentConfigurations { [weak self] result in
            guard case .success(let widgets) = result else { return }
            let foundWidgets = !widgets.isEmpty
            DispatchQueue.main.async {
                guard let self, self.foreground == visit else { return }
                self.hasWidgets = foundWidgets
            }
        }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        let ogs = session.ogs
        ogs.ensureConnect { [weak self] in
            guard let self, self.foreground == visit else { return }
            defer { self.needsInitialOverview = false }
            if ogs.isLoggedIn, let account = ogs.user?.id {
                ogs.updateUIConfig()
                if self.needsInitialOverview, let latest = userDefaults[.latestOGSOverview],
                   let overview = try? JSONSerialization.jsonObject(with: latest) as? [String: Any] {
                    ogs.processOverview(overview: overview)
                }
                ogs.loadOverview(allowsCache: false) { [weak self] in
                    guard self?.foreground == visit, ogs.user?.id == account else { return }
                    // A short refresh claim. New Game and Preferred Settings
                    // own theirs independently, in every window.
                    ogs.subscribeToSeekGraph()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                        ogs.unsubscribeFromSeekGraphWhenDone()
                    }
                }
            }
        }
    }

    private func enterBackground() {
        foreground = nil
        let request = UUID()
        backgroundRequest = request
        let finish = { [weak self] in
            guard let self, self.backgroundRequest == request else { return }
            self.endBackgroundTask()
        }
        backgroundTask = SystemPlatformServices.shared.beginBackgroundTask(expirationHandler: finish)
        userDefaults[.cachedOGSGames] = [Int: Data]()
        if hasWidgets {
            WidgetCenter.shared.reloadAllTimelines()
            finish()
        } else {
            session.ogs.loadOverview(finishCallback: finish)
        }
    }

    private func endBackgroundTask() {
        backgroundRequest = nil
        SystemPlatformServices.shared.endBackgroundTask(backgroundTask)
        backgroundTask = nil
    }
}

/// Owned by SwiftUI for the lifetime of one production scene. Its navigation
/// (including its stacks and presentations) has no app-wide strong owner.
@MainActor
final class AccountWindow: ObservableObject {
    let ogs: OGSService
    let navigation: NavigationService
    private let lifetime = ViewLifetime()

    init(gameWindow: GameWindowID? = nil) {
        let account = LiveAccount.shared
        ogs = account.session.ogs
        navigation = account.session.makeNavigation(gameWindow: gameWindow)
        navigation.holdNavigationWhileCovered(by: ogs, store: .shared)
        navigation.trackAccountVisibility(using: account.update, lifetime: lifetime)
    }

    func update(_ phase: ScenePhase) {
        navigation.reportAccountPhase(phase)
    }
}
