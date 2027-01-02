//
//  MacSettingsWindow.swift
//  Surround
//

#if targetEnvironment(macCatalyst)
import SwiftUI

private struct MacDemoKey: EnvironmentKey {
    static let defaultValue: ((DemoGamePresentation) -> Void)? = nil
}

extension EnvironmentValues {
    /// A theme in Settings closes its sheet, then sends the demo to the main window.
    var openMacDemo: ((DemoGamePresentation) -> Void)? {
        get { self[MacDemoKey.self] }
        set { self[MacDemoKey.self] = newValue }
    }
}

extension FocusedValues {
    @Entry var macHelpDemo: NavigationService?
}

struct MacWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.macHelpDemo) private var demo

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { MacSettingsWindow.shared.show(using: openWindow, from: demo) }
                .keyboardShortcut(",", modifiers: .command)
        }
        MacHelpCommands(openDemo: demo.map { navigation in
            {
                guard navigation.canShowDemoFromSettings else { return }
                let coordinator = navigation.demoGames
                guard !navigation.returnToMacDemo() else { return }
                guard coordinator.presentation == nil else { return }
                let theme = SurroundTheme.current(storedID: userDefaults[.gameTheme] ?? SurroundTheme.standard.rawValue)
                coordinator.open(on: theme)
            }
        })
    }
}

/// Only main windows register. Settings uses the shared account and
/// keeps a weak reference to the window that requested it most recently.
struct MacMainWindowAnchor: UIViewRepresentable {
    let ogs: OGSService
    let sgs: SurroundService
    let nav: NavigationService

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.source = self
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.source = self
    }

    final class Anchor: UIView {
        var source: MacMainWindowAnchor?

        // UIKit can retain a closing scene after the user's window is gone.
        var connectedScene: UIWindowScene? {
            guard let scene = window?.windowScene, scene.activationState != .unattached else { return nil }
            return scene
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { MacSettingsWindow.shared.register(self) }
        }
    }
}

/// Catalyst's typed WindowGroup permits two windows even for the same value.
/// A request lasts from the first ⌘, until the Settings session disconnects.
/// Only its value can attach, so a session restored after quit never builds
/// Settings or starts an account service.
@MainActor
final class MacSettingsWindow {
    static let shared = MacSettingsWindow()
    static let id = "settings"

    private typealias Main = MacMainWindowAnchor.Anchor
    private let windows = NSHashTable<Main>.weakObjects()
    private let awaitingMain = MainWindowActivation<(Main) -> Void>()
    private weak var scene: UIWindowScene?
    private weak var owner: Main?
    private var request: UUID?
    private var openedAt = Date.distantPast

    private var main: Main? {
        let connected = windows.allObjects.filter { $0.connectedScene != nil }
        if let preferred = AppWindowCoordinator.shared.preferredMainNavigation,
           let match = connected.first(where: { $0.source?.nav === preferred }) {
            return match
        }
        // A single main window can register before its focus anchor.
        return connected.count == 1 ? connected.first : nil
    }

    fileprivate func register(_ window: MacMainWindowAnchor.Anchor) {
        windows.add(window)
        guard let action = awaitingMain.attached() else { return }
        DispatchQueue.main.async { [weak window] in
            guard let window, window.connectedScene != nil else { return }
            action(window)
        }
    }

    private func openMain(then action: @escaping (Main) -> Void) {
        awaitingMain.request(action) { failed in
            UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest()) { _ in failed() }
        }
    }

    func show(using openWindow: OpenWindowAction, from navigation: NavigationService? = nil) {
        let sender = navigation.flatMap { nav in windows.allObjects.first { $0.source?.nav === nav && $0.connectedScene != nil } }
        if let scene, scene.activationState != .unattached {
            // ⌘, brings the singleton forward. A later Try in Demo
            // should return to this sender, even if another opened it.
            if let sender { owner = sender }
            UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: scene.session))
            return
        }
        // Coalesce key repeats during creation. openWindow has no failure
        // callback on Catalyst, so a failed request must be retryable.
        guard request == nil || Date().timeIntervalSince(openedAt) > 3 else { return }
        guard let main = sender ?? main else {
            openMain { [weak self] anchor in self?.show(using: openWindow, from: anchor.source?.nav) }
            return
        }
        guard main.source?.ogs.superchatCover == nil else { return }
        owner = main
        openedAt = Date()
        let id = UUID()
        request = id
        openWindow(id: Self.id, value: id)
    }

    func owns(_ session: UISceneSession) -> Bool {
        scene?.session.persistentIdentifier == session.persistentIdentifier
    }

    fileprivate typealias Source = (ogs: OGSService, sgs: SurroundService, report: NavigationService.AccountPhaseUpdate?)

    fileprivate func source(for id: UUID?) -> Source? {
        guard let id, request == id, let source = owner?.source ?? main?.source else { return nil }
        return (source.ogs, source.sgs, source.nav.accountPhaseUpdate)
    }

    fileprivate func attach(_ window: UIWindowScene, for id: UUID?) {
        guard let id, id == request, scene == nil || scene === window else {
            UIApplication.shared.requestSceneSessionDestruction(window.session, options: nil)
            return
        }
        scene = window
        window.title = String(localized: "Settings")
        window.sizeRestrictions?.allowsFullScreen = false
    }

    fileprivate func disconnected(_ session: UISceneSession) {
        guard owns(session) else { return }
        scene = nil
        request = nil
        owner = nil
    }

    fileprivate func present(_ destination: MacSettingsDestination, using openWindow: OpenWindowAction) {
        let present: (Main) -> Void = { window in
            guard let source = window.source, let scene = window.connectedScene,
                  source.ogs.superchatCover == nil else { return }
            @MainActor func activate() {
                UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: scene.session))
            }
            switch destination {
            case .demo(let demo, let themeTrial):
                switch source.nav.placementForSettingsDemo(themeTrial: themeTrial) {
                case .separateWindow:
                    source.nav.openThemeTrial(demo, using: openWindow, separately: true)
                case .existingDemo:
                    activate()
                    source.nav.returnToMacDemo()
                case .currentTab:
                    activate()
                    source.nav.demoGames.open(demo)
                }
            case .game(let id, let board, let account):
                guard account == source.ogs.user?.id,
                      let route = AppRoute(rootView: .home, ogsGameID: id) else { return }
                let loaded = board?.gameData != nil && board?.ogsID == id ? board : nil
                AppWindowCoordinator.shared.openLocalGame(route, in: source.nav, loaded: loaded, activate: activate) { key in
                    if let board = loaded,
                       let request = GameWindowRequest(game: board, accountID: account) {
                        AppWindowCoordinator.shared.show(request, using: openWindow)
                    } else {
                        AppWindowCoordinator.shared.show(key, using: openWindow)
                    }
                }
            }
        }
        if let owner, owner.connectedScene != nil {
            present(owner)
        } else if let main {
            present(main)
        } else {
            // Settings may be the last open main-window accessory.
            if case .game(let id, _, _) = destination,
               AppWindowCoordinator.shared.focusGame(.game(id)) { return }
            openMain(then: present)
        }
    }
}

struct MacSettingsRoot: View {
    let request: UUID?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var phase
    @State private var source: MacSettingsWindow.Source?
    @StateObject private var lifetime = ViewLifetime()
    @StateObject private var nav = NavigationService(windowRole: .settings)
    @StateObject private var chats = GameChatSessionStore()

    init(request: UUID?) {
        self.request = request
        _source = State(initialValue: MacSettingsWindow.shared.source(for: request))
    }

    var body: some View {
        ZStack {
            if let source {
                MacSettingsView { MacSettingsWindow.shared.present($0, using: openWindow) }
                    .letsOpensClearItsWindow(of: nav)
                    .modifier(AppAnnouncerWindowRegistration(window: nav.announcerWindow))
                    .onAppear {
                        nav.attach(source.ogs)
                        nav.trackAccountVisibility(using: source.report, lifetime: lifetime)
                        nav.reportAccountPhase(phase)
                    }
                    .onChange(of: phase) { _, phase in nav.reportAccountPhase(phase) }
                    .modifier(SuperchatCoverMount(ogs: source.ogs, nav: nav, store: .shared))
                    .modifier(ConnectionStatusHost(ogs: source.ogs, navigation: nav))
                    .environmentObject(source.ogs)
                    .environmentObject(source.sgs)
                    .environmentObject(nav)
                    .environmentObject(chats)
                    .environment(\.surroundAllowsRemoteActivity, !SurroundUITestContract.isEnabled)
                    .transformEnvironment(\.openURL) { action in
                        if SurroundUITestContract.isEnabled { action = OpenURLAction { _ in .discarded } }
                    }
            }
        }
        .background(SettingsSceneAnchor(request: request))
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { note in
            if let window = note.object as? UIWindowScene {
                MacSettingsWindow.shared.disconnected(window.session)
            }
        }
    }
}

private struct SettingsSceneAnchor: UIViewRepresentable {
    let request: UUID?

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.request = request
        return view
    }

    func updateUIView(_ uiView: Anchor, context: Context) {}

    final class Anchor: UIView {
        var request: UUID?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene else { return }
            MacSettingsWindow.shared.attach(scene, for: request)
        }
    }
}
#endif
