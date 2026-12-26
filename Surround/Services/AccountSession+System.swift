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
        session = AccountSession(ogs: ogs)
    }

    func update(window: UUID, phase: ScenePhase?, navigation: NavigationService? = nil) {
        switch session.update(window: window, phase: phase) {
        case .foreground:
            enterForeground(navigation: navigation)
        case .background:
            enterBackground()
        case nil:
            break
        }
    }

    private func enterForeground(navigation: NavigationService?) {
        endBackgroundTask()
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
        ogs.ensureConnect { [weak self, weak navigation] in
            guard let self, self.foreground == visit else { return }
            defer { self.needsInitialOverview = false }
            if ogs.isLoggedIn {
                ogs.updateUIConfig()
                if self.needsInitialOverview, let latest = userDefaults[.latestOGSOverview],
                   let overview = try? JSONSerialization.jsonObject(with: latest) as? [String: Any] {
                    ogs.processOverview(overview: overview)
                }
                ogs.loadOverview(allowsCache: false) { [weak self] in
                    guard self?.foreground == visit else { return }
                    // A short refresh claim. New Game and Preferred Settings
                    // own theirs independently, in every window.
                    ogs.subscribeToSeekGraph()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                        ogs.unsubscribeFromSeekGraphWhenDone()
                    }
                }
            }
            if navigation?.rootView == .publicGames { ogs.fetchPublicGames() }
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

    init() {
        let account = LiveAccount.shared
        ogs = account.session.ogs
        navigation = account.session.makeNavigation()
        navigation.holdNavigationWhileCovered(by: ogs, store: .shared)
        let id = navigation.announcerWindow
        let close = { account.update(window: id, phase: nil) }
        navigation.accountWindowClosed = close
        lifetime.release = close
    }

    func update(_ phase: ScenePhase) {
        LiveAccount.shared.update(window: navigation.announcerWindow, phase: phase, navigation: navigation)
    }
}
