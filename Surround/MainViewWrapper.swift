//
//  ContentView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 4/18/20.
//

import SwiftUI
import Combine

struct MainViewWrapper: View {
    private let gameWindow: GameWindowID?

    init(gameWindow: GameWindowID? = nil) {
        self.gameWindow = gameWindow
        #if DEBUG && MAIN_APP
        previewDependencies = nil
        #endif
    }

    #if DEBUG && MAIN_APP
    private struct PreviewDependencies {
        let ogs: OGSService
        let sgs: SurroundService
        let nav: NavigationService
    }

    private let previewDependencies: PreviewDependencies?

    init(
        previewOGS: OGSService,
        previewSGS: SurroundService,
        previewNavigation: NavigationService
    ) {
        gameWindow = nil
        previewDependencies = PreviewDependencies(
            ogs: previewOGS,
            sgs: previewSGS,
            nav: previewNavigation
        )
    }
    #endif

    @ViewBuilder
    var body: some View {
        #if DEBUG && MAIN_APP
        if let previewDependencies {
            previewRootView(using: previewDependencies)
        } else if SurroundUITestContract.isEnabled {
            OfflineUITestRootView(gameWindow: gameWindow)
        } else {
            LiveAccountWindow(gameWindow: gameWindow)
        }
        #else
        LiveAccountWindow(gameWindow: gameWindow)
        #endif
    }

    #if DEBUG && MAIN_APP
    private func previewRootView(
        using dependencies: PreviewDependencies
    ) -> some View {
        // As every root does, so a preview's game pages load (and, offline,
        // fail) through its service.
        dependencies.nav.attach(dependencies.ogs)
        return MainView(allowsRemoteActivity: false)
            .environmentObject(dependencies.ogs)
            .environmentObject(dependencies.sgs)
            .environmentObject(dependencies.nav)
            .environment(\.openURL, OpenURLAction { _ in .discarded })
            .environment(\.surroundAllowsLocalPersistence, false)
    }
    #endif
}

private struct LiveAccountWindow: View {
    @StateObject private var window: AccountWindow
    @Environment(\.scenePhase) private var scenePhase

    init(gameWindow: GameWindowID?) {
        _window = StateObject(wrappedValue: AccountWindow(gameWindow: gameWindow))
    }

    var body: some View {
        let ogs = window.ogs
        let nav = window.navigation
        let sgs = SurroundService.shared
        return Group {
            if let id = nav.gameWindow {
                DetachedGameWindow(id: id)
            } else {
                #if OGS_BETA
                MainView()
                #else
                AppReviewScene {
                    MainView()
                }
                #endif
            }
        }
            .modifier(SuperchatCoverMount(ogs: ogs, nav: nav, store: .shared))
            // The window's connection source, width class and shape, around
            // the cover's mount so the cover shares the source.
            .modifier(ConnectionStatusHost(ogs: ogs, path: SystemNetworkPathMonitor.shared, navigation: nav))
            .onChange(of: scenePhase, initial: true) { _, phase in window.update(phase) }
            .environmentObject(ogs)
            .environmentObject(sgs)
            .environmentObject(nav)
            .environment(\.demoGames, nav.demoGames)
            #if DEBUG && OGS_BETA && MAIN_APP && targetEnvironment(simulator)
            .onAppear { BetaSimulatorLoginBridge.startIfRequested(service: ogs) }
            #endif
            #if DEBUG && MAIN_APP
            .overlay(alignment: .top) {
                if ProcessInfo.processInfo.arguments.contains(
                    SurroundUITestContract.connectionStatusProbeLaunchArgument
                ) {
                    ConnectionStatusProbe(ogs: ogs)
                }
            }
            #endif
    }
}

#if DEBUG && MAIN_APP
private struct OfflineUITestRootView: View {
    /// After a test ended on an iPad game window, iPadOS can relaunch
    /// that scene alone. Start the requested fixture in a main scene
    /// before retiring any game that belonged to an earlier test run.
    private static let runID = UUID().uuidString
    private static let mainReady = CurrentValueSubject<Bool, Never>(false)
    private static var requestedMain = false
    @SceneStorage("offline.fixtureGameRun") private var fixtureGameRun: String?
    @Environment(\.dismissWindow) private var dismissWindow

    private func prepareWindow() {
        guard nav.gameWindow != nil else {
            if !Self.mainReady.value { Self.mainReady.send(true) }
            return
        }
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        if Self.mainReady.value {
            // A window requested by this test is part of its journey.
            if fixtureGameRun == nil { fixtureGameRun = Self.runID }
            return
        }
        guard !Self.requestedMain else { return }
        Self.requestedMain = true
        UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest()) { _ in
            Self.requestedMain = false
        }
    }

    private func retireEarlierFixture() {
        guard UIDevice.current.userInterfaceIdiom == .pad, let id = nav.gameWindow,
              let fixtureGameRun, fixtureGameRun != Self.runID else { return }
        dismissWindow(id: GameWindowID.groupID, value: id)
    }

    @StateObject private var ogs: OGSService
    @StateObject private var sgs: SurroundService
    @StateObject private var nav: NavigationService
    @State private var reviewCoordinator: AppReviewCoordinator?
    private let compatibilityScene:
        SurroundUITestContract.CompatibilityScene?
    /// Captures keep their own contract: no superchat cover, held navigation
    /// or store, as the fixture factory skips them (OGSService+Fixtures.swift),
    /// and no window connection source but where the game's socket is down.
    /// They do get the window's width class and shape (`OfflineWindowHosts`).
    private static var mountsSuperchatCover: Bool {
        !SurroundUITestContract.isCapturingAppStoreScreenshots
            && !SurroundUITestContract.isCapturingCompatibilityScreenshots
    }

    /// The first window's service, made at launch by `prepareFirstService()`.
    private static var preparedService: OGSService?

    /// In the superchat state, making the first service starts the moderator's
    /// superchat (`ActivityFixtures.finish`), which changes the app-wide store
    /// that the Debug menu observes. SwiftUI warns when an observed object
    /// changes during a view update, and the root makes its service in one,
    /// so this makes that service at launch instead. The first window still
    /// opens covered.
    static func prepareFirstService() {
        guard SurroundUITestContract.isEnabled, !SurroundUITestContract.testsAppReviewPresentation,
              mountsSuperchatCover, ActivityFixtures.selected?.state == .superchat,
              ActivityFixtures.selectedSeed == nil else { return }
        preparedService = OGSService.offlineUITestInstance()
    }

    /// Offline scenes share the same account and boards, just as live
    /// scenes do. A restored game never falls through to LiveAccount.
    private static let sharedService: OGSService = {
        let ogs: OGSService
        if SurroundUITestContract.testsAppReviewPresentation {
            guard var gameData = TestData.Ongoing19x19wBot2.gameData else {
                preconditionFailure("App review presentation needs the bundled game fixture.")
            }
            // Keep the review context neutral: the test toggles one local
            // presentation blocker instead of starting live or network work.
            gameData.timeControl = TimeControlSystem.Fischer(
                initialTime: 3 * 86_400,
                timeIncrement: 86_400,
                maxTime: 7 * 86_400
            ).timeControlObject
            let game = Game(ogsGame: gameData)
            game.ogsRawData = [:]
            guard let user = game.whitePlayer else {
                preconditionFailure("App review presentation needs a signed-in fixture player.")
            }
            guard let gameID = game.ogsID else {
                preconditionFailure("App review presentation needs an identified fixture game.")
            }
            var state = OGSService.BootstrapState()
            state.user = user
            state.isLoggedIn = true
            state.socketStatus = .connected
            // Preview defaults deliberately model an overview still loading.
            // This fixture is complete and has no transport to finish a load.
            state.isLoadingOverview = false
            state.activeGames = [gameID: game]
            state.publicGames = [gameID: game]
            state.sortedPublicGames = [game]
            state.finishedGamesSnapshot = []
            ogs = OGSService(previewState: state)
        } else if let prepared = Self.preparedService {
            Self.preparedService = nil
            ogs = prepared
        } else {
            ogs = OGSService.offlineUITestInstance()
        }
        return ogs
    }()

    init(gameWindow: GameWindowID?) {
        let ogs = Self.sharedService
        let sgs = SurroundService.offlineUITestInstance
        let nav = NavigationService(gameWindow: gameWindow)
        nav.attach(ogs)
        let compatibilityScene = gameWindow == nil ? SurroundUITestContract.compatibilityScene : nil

        if let compatibilityScene {
            sgs.initializeProductsForPreview()
            nav.configureForCompatibilityScreenshot(compatibilityScene)
        }
        let arguments = ProcessInfo.processInfo.arguments
        if gameWindow == nil, arguments.contains(SurroundUITestContract.demoGameLaunchArgument) {
            // On the theme the argument names, or else on the person's own.
            let named = SurroundTheme.uiTesting(named: SurroundUITestContract.demoGameLaunchArgument, in: arguments)
            nav.demoGames.open(on: named ?? SurroundTheme.current(
                storedID: userDefaults[.gameTheme] ?? SurroundTheme.standard.rawValue
            ), store: sgs)
        }

        _ogs = StateObject(wrappedValue: ogs)
        _sgs = StateObject(wrappedValue: sgs)
        _nav = StateObject(wrappedValue: nav)
        if Self.mountsSuperchatCover {
            // The App Review root's preview service has no store, so it never covers.
            nav.holdNavigationWhileCovered(by: ogs, store: .shared)
        }
        _reviewCoordinator = State(initialValue: SurroundUITestContract.testsAppReviewPresentation
            ? AppReviewCoordinator(history: AppReviewHistoryStore(
                preferences: AppReviewUITestPreferences(),
                // An empty marketing version makes every review attempt
                // ineligible, even if future test actions create activity.
                marketingVersion: ""
            )) : nil)
        self.compatibilityScene = compatibilityScene
    }

    var body: some View {
        Group {
            if let id = nav.gameWindow {
                DetachedGameWindow(id: id)
            } else if let reviewCoordinator {
                AppReviewScene(coordinator: reviewCoordinator) {
                    MainView(allowsRemoteActivity: false)
                }
            } else if let compatibilityScene {
                CompatibilityScreenshotRootView(scene: compatibilityScene)
            } else {
                MainView(allowsRemoteActivity: false)
            }
        }
            .modifier(OfflineWindowHosts(isMounted: Self.mountsSuperchatCover, ogs: ogs, nav: nav))
            .onAppear(perform: prepareWindow)
            .onReceive(Self.mainReady.filter { $0 }) { _ in retireEarlierFixture() }
            .friendshipResponseUITestHarness()
            .environmentObject(ogs)
            .environmentObject(sgs)
            .environmentObject(nav)
            .environment(\.demoGames, nav.demoGames)
            .environment(\.openURL, OpenURLAction { _ in .discarded })
            .environment(\.surroundAllowsRemoteActivity, false)
            .overlay(alignment: .topLeading) {
                if ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.sceneActivationLaunchArgument) {
                    SceneActivationUITestProbe()
                        .frame(width: 8, height: 8).allowsHitTesting(false)
                }
            }
            #if targetEnvironment(macCatalyst)
            .background {
                // The relaunch check needs the system's own frames and
                // sessions. The positioner normally retires older windows.
                if nav.gameWindow == nil, !SurroundUITestContract.restoresOfflineWindows {
                    CatalystUITestWindowPositioner()
                }
            }
            #endif
    }
}

/// The superchat cover in offline runs, inside the window's connection
/// source, width class and shape, as the production root has them. Captures
/// get only the width class and shape, so a capture in a narrow window draws
/// the frames a person sees there. The store is touched only when mounted,
/// so captures never create it, and their views read no connection source,
/// but for the opt-in captures whose game's socket is down: those show the
/// game's connection status as a person sees it, from the window's source.
private struct OfflineWindowHosts: ViewModifier {
    let isMounted: Bool
    let ogs: OGSService
    let nav: NavigationService

    func body(content: Content) -> some View {
        if isMounted {
            content
                .modifier(SuperchatCoverMount(ogs: ogs, nav: nav, store: .shared))
                .modifier(ConnectionStatusHost(navigation: nav, source: Self.connectionSource(ogs)))
        } else if SurroundUITestContract.simulatesGameDetailSocketDown {
            content.modifier(ConnectionStatusHost(navigation: nav, source: Self.connectionSource(ogs)))
        } else {
            content.modifier(GameControlWindowClassHost())
        }
    }

    /// The window's source. A fixed network path: offline runs never read
    /// the device's. On the held clock where the launch asks, so a journey's
    /// outage says "Reconnecting…" until the journey passes its 30 s.
    private static func connectionSource(_ ogs: OGSService) -> ConnectionStatusSource {
        if SurroundUITestContract.holdsConnectionOutage {
            return ConnectionStatusSource(ogs: ogs, path: ConstantNetworkPath.satisfied, heldBy: .shared)
        }
        return ConnectionStatusSource(ogs: ogs, path: ConstantNetworkPath.satisfied)
    }
}

extension MainViewWrapper {
    /// Called once at launch, before any window's first update (AppDelegate).
    static func prepareOfflineUITestRoot() {
        // A signed-out launch's flags stop the launch here when it can't
        // take them, also under roots that make no offline service.
        _ = SurroundUITestContract.startsSignedOutOffline
        OfflineUITestRootView.prepareFirstService()
    }
}

/// Reports UIKit session identities, rather than counting accessibility windows,
/// and how often the scene entered the background. This probe exists only in
/// the opt-in offline root.
private struct SceneActivationUITestProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { ProbeView() }
    func updateUIView(_ uiView: UIView, context: Context) {}

    private final class ProbeView: UIView {
        private var backgroundEntries = 0

        init() {
            super.init(frame: .zero)
            isAccessibilityElement = true
            accessibilityIdentifier = "test.sceneActivation"
            accessibilityLabel = "Offline scene activation"
            for name in [UIScene.didActivateNotification, UIScene.didEnterBackgroundNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(scenePhaseChanged), name: name, object: nil)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        deinit { NotificationCenter.default.removeObserver(self) }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.updateSnapshot() }
        }

        @objc private func scenePhaseChanged(_ notification: Notification) {
            guard notification.object as? UIScene === window?.windowScene else { return }
            if notification.name == UIScene.didEnterBackgroundNotification { backgroundEntries += 1 }
            DispatchQueue.main.async { [weak self] in self?.updateSnapshot() }
        }

        private func updateSnapshot() {
            guard let scene = window?.windowScene else { return }
            let value: [String: Any] = [
                "sessionID": scene.session.persistentIdentifier,
                "sessionIDs": UIApplication.shared.openSessions
                    .filter { $0.role == .windowApplication }.map(\.persistentIdentifier).sorted(),
                "isActive": scene.activationState == .foregroundActive,
                "backgroundEntries": backgroundEntries,
                "supportsMultipleScenes": UIApplication.shared.supportsMultipleScenes,
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return }
            accessibilityValue = String(data: data, encoding: .utf8)
        }
    }
}

/// AppReviewHistoryStore uses only these two methods. Review test history never
/// reads from or writes to any persistent UserDefaults domain.
private final class AppReviewUITestPreferences: UserDefaults {
    private var values = [String: Data]()

    override func data(forKey defaultName: String) -> Data? {
        values[defaultName]
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        values[defaultName] = value as? Data
    }
}

private extension NavigationService {
    func configureForCompatibilityScreenshot(
        _ scene: SurroundUITestContract.CompatibilityScene
    ) {
        switch scene {
        case .publicGames:
            select(.publicGames)
        case .messagesInbox:
            select(.privateMessages)
        #if targetEnvironment(macCatalyst)
        case .settings, .about:
            // The capture opens these windows from the app menu.
            select(.home)
        #else
        case .settings:
            select(.settings)
        case .about:
            select(.about)
        #endif
        case .browser:
            select(.browser)
        case .quickMatch, .openChallenges, .rengoOpenChallenges, .customGame:
            select(.home)
            home.showingNewGameView = scene != .quickMatch || !ProcessInfo.processInfo.arguments.contains(
                SurroundUITestContract.quickMatchFromHomeLaunchArgument
            )
        default:
            select(.home)
        }
    }
}

private struct CompatibilityScreenshotRootView: View {
    let scene: SurroundUITestContract.CompatibilityScene
    @State private var gameChatSessions = GameChatSessionStore()

    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var sgs: SurroundService
    @EnvironmentObject private var nav: NavigationService
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedOpponent: OGSUser?
    @StateObject private var gameDraft = ChallengeDraft()

    private var primaryGame: Game {
        guard let game = ogs.activeGames[
            SurroundUITestContract.screenshotPrimaryGameID
        ] else {
            preconditionFailure(
                "The compatibility fixture is missing its primary game."
            )
        }
        return game
    }

    private var finishedGame: Game {
        let targetGameID = SurroundUITestContract.screenshotHistoryGameIDs[0]
        guard let game = ogs.offlineUITestFinishedGames.first(where: {
            $0.ogsID == targetGameID
        }) else {
            preconditionFailure(
                "The compatibility fixture is missing finished game \(targetGameID)."
            )
        }
        if SurroundUITestContract.simulatesAnalysisDisabled {
            precondition(
                game.gameData?.disableAnalysis == true,
                "The finished playback fixture must disable analysis."
            )
        }
        return game
    }

    private var publicGame: Game {
        guard let game = ogs.publicGames[
            SurroundUITestContract.screenshotPublicGameID
        ] else {
            preconditionFailure(
                "The compatibility fixture is missing its public game."
            )
        }
        return game
    }

    private var messagePeer: OGSUser {
        guard let peerID = ogs.privateMessagesActivePeerIds.sorted().first,
        let firstMessage = ogs.privateMessagesByPeerId[peerID]?.first else {
            preconditionFailure(
                "The compatibility fixture is missing its private messages."
            )
        }
        return firstMessage.from.id == peerID
            ? firstMessage.from
            : firstMessage.to
    }

    private var preferredSetting: OGSChallengeTemplate {
        guard let setting = ogs.remoteSettings[
            .preferredGameSettings
        ]?.first else {
            preconditionFailure(
                "The compatibility fixture is missing its preferred setting."
            )
        }
        return setting
    }

    @ViewBuilder
    private var sceneView: some View {
        switch scene {
        case .welcome, .home, .publicGames, .messagesInbox, .browser:
            MainView(allowsRemoteActivity: false)
        #if targetEnvironment(macCatalyst)
        case .settings, .about:
            MainView(allowsRemoteActivity: false)
        #else
        case .settings:
            if horizontalSizeClass == .compact {
                AppNavigationStack {
                    SettingsView()
                }
            } else {
                MainView(allowsRemoteActivity: false)
            }
        case .about:
            if horizontalSizeClass == .compact {
                AppNavigationStack {
                    AboutView()
                }
            } else {
                MainView(allowsRemoteActivity: false)
            }
        #endif
        case .gameHistory:
            AppNavigationStack {
                GameHistoryView()
            }
        case .messageThread:
            AppNavigationStack {
                PrivateMessageLog(peer: messagePeer)
                    .navigationTitle(messagePeer.username)
                    .navigationBarTitleDisplayMode(.inline)
            }
        case .thanks:
            AppNavigationStack {
                ThanksView()
            }
        case .supporter:
            AppNavigationStack {
                SupporterView()
            }
        case .unsupportedGoogle:
            AppNavigationStack {
                UnsupportedGoogleLoginView()
            }
        case .activeGameBoard:
            AppNavigationStack {
                GameDetailView(currentGame: .constant(primaryGame))
            }
        case .gameAnalysis, .initialGameAnalysis:
            AppNavigationStack {
                GameDetailView(
                    currentGame: .constant(primaryGame),
                    interaction: GameDetailInteraction.forGame(panel: .analyze)
                )
            }
        case .zenMode:
            AppNavigationStack {
                GameDetailView(
                    currentGame: .constant(primaryGame),
                    zenMode: true
                )
            }
        case .gameOptions:
            AppNavigationStack {
                GameDetailView(
                    currentGame: .constant(primaryGame),
                    showSettings: true
                )
            }
        case .finishedGamePlayback:
            AppNavigationStack {
                GameDetailView(
                    currentGame: .constant(finishedGame),
                    allowsActiveGamesCarousel: false,
                    interaction: GameDetailInteraction.forGame(panel: .analyze)
                )
            }
        case .publicGameSpectator:
            AppNavigationStack {
                GameDetailView(
                    currentGame: .constant(publicGame),
                    allowsActiveGamesCarousel: false
                )
            }
        case .quickMatch, .openChallenges, .rengoOpenChallenges, .customGame:
            MainView(allowsRemoteActivity: false)
        case .opponentPicker:
            AppNavigationStack {
                UserSelectionView(user: $selectedOpponent)
                    .navigationTitle("Select your opponent ")
                    .navigationBarTitleDisplayMode(.inline)
            }
        case .advancedTime:
            AppNavigationStack {
                TimeSystemPickerView(draft: gameDraft)
            }
        case .advancedRules:
            AppNavigationStack {
                RulesPickerView(draft: gameDraft)
            }
        case .waitingGames:
            AppNavigationStack {
                ActivityRouteList()
            }
        case .preferredSettings:
            AppNavigationStack {
                PreferredSettingsView()
                    .navigationTitle("Preferred Settings")
            }
        case .preferredSettingEditor:
            AppNavigationStack {
                CustomGameForm(
                    initialChallenge: preferredSetting,
                    mode: .editPreferredSetting(original: preferredSetting)
                )
                .navigationTitle("Edit preferred setting")
                .navigationBarTitleDisplayMode(.inline)
            }
        case .gameChat:
            AppNavigationStack {
                GameDetailView(currentGame: .constant(primaryGame))
            }
        }
    }

    var body: some View {
        sceneView
            .environmentObject(gameChatSessions)
            .onReceive(ogs.$user.map { $0?.id }.removeDuplicates()) { accountID in
                gameChatSessions.discardOtherAccounts(keeping: accountID)
            }
            .modifier(GameLayoutTransitionUITestModifier())
            .modifier(
                CompatibilityScreenshotReadinessModifier(
                    scene: scene.isNewGame ? nil : scene
                )
            )
    }
}

struct CompatibilityScreenshotReadinessModifier: ViewModifier {
    let scene: SurroundUITestContract.CompatibilityScene?
    @State private var isReady = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                if let scene, isReady && scene != .gameOptions {
                    Text(verbatim: scene.rawValue)
                        .foregroundStyle(.clear)
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier(
                            SurroundUITestContract.AccessibilityID
                                .compatibilityScreen(scene)
                        )
                }
            }
            .task(id: scene) {
                isReady = false
                guard scene != nil else { return }
                // Let navigation, lazy fixture lists, and the first layout pass
                // settle before XCTest treats the route as capture-ready.
                try? await Task.sleep(nanoseconds: 600_000_000)
                isReady = true
            }
    }
}

#if targetEnvironment(macCatalyst)
private struct CatalystUITestWindowPositioner: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        PositioningView(frame: .zero)
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    private final class PositioningView: UIView {
        private var effectiveGeometryObservation: NSKeyValueObservation?
        private var ownsWindowScene = false
        private var geometryUpdateCompleted = false
        private var geometryRequestInFlight = false
        private var geometryUpdateAttempts = 0
        private var geometryRetryScheduled = false
        private var geometryRetryCount = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            accessibilityIdentifier = SurroundUITestContract.AccessibilityID
                .catalystWindowGeometry
            accessibilityLabel = "Catalyst window content size"
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()

            effectiveGeometryObservation?.invalidate()
            effectiveGeometryObservation = nil
            ownsWindowScene = false
            // This view exists only in the offline Debug fixture. Apply
            // traits to that window and leave system preferences alone.
            if requestsAccessibilityTraits, let window {
                window.traitOverrides.accessibilityContrast = .high
                window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            }
            updateAccessibilityGeometry()
            guard let windowScene = window?.windowScene else { return }

            effectiveGeometryObservation = windowScene.observe(
                \.effectiveGeometry,
                options: [.initial, .new]
            ) { [weak self, weak windowScene] _, _ in
                DispatchQueue.main.async {
                    guard let self,
                          let windowScene,
                          self.window?.windowScene === windowScene else {
                        return
                    }
                    self.updateAccessibilityGeometry()
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.window?.windowScene === windowScene else {
                    return
                }
                let claim = OfflineUITestWindowCoordinator.claim(windowScene)
                switch claim {
                case .rejected:
                    UIApplication.shared.requestSceneSessionDestruction(
                        windowScene.session,
                        options: nil
                    )
                    return
                case .freshDefault:
                    accessibilityIdentifier = SurroundUITestContract
                        .AccessibilityID.catalystFreshWindowGeometry
                case .primary, .additional:
                    break
                }

                if claim == .primary,
                   SurroundUITestContract.shouldUseCatalystDefaultWindowSize {
                    OfflineUITestWindowCoordinator.openFreshDefaultScene(
                        from: windowScene
                    )
                } else if claim != .additional {
                    for session in UIApplication.shared.openSessions
                        where session.persistentIdentifier
                            != windowScene.session.persistentIdentifier
                            && OfflineUITestWindowCoordinator.isBootstrap(session)
                            && !MacSettingsWindow.shared.owns(session) {
                        UIApplication.shared.requestSceneSessionDestruction(
                            session,
                            options: nil
                        )
                    }
                }

                // launchMac waits on this probe before sending window commands.
                // Don't expose a transient match during state restoration.
                isAccessibilityElement = geometryUpdateCompleted || requestedContentSize == nil
                ownsWindowScene = true
                updateAccessibilityGeometry()
                setNeedsLayout()
                scheduleGeometryUpdateIfReady()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateAccessibilityGeometry()
            scheduleGeometryUpdateIfReady()
        }

        private func scheduleGeometryUpdateIfReady() {
            // Size the window at launch only. Requesting that size again
            // during a live resize can dislodge Catalyst's title bar items.
            guard ownsWindowScene,
                  !geometryUpdateCompleted,
                  !geometryRequestInFlight,
                  !geometryRetryScheduled,
                  geometryUpdateAttempts < 3,
                  let window,
                  bounds.width > 0,
                  bounds.height > 0,
                  window.windowScene?.activationState != .unattached else {
                return
            }

            geometryRequestInFlight = true
            DispatchQueue.main.async { [weak self] in
                self?.requestGeometryUpdate()
            }
        }

        private func requestGeometryUpdate() {
            guard let window,
                  let windowScene = window.windowScene else {
                retryGeometryUpdate()
                return
            }

            guard windowScene.activationState == .foregroundActive else {
                retryGeometryUpdate()
                return
            }

            guard !windowScene.isFullScreen, let contentSize = requestedContentSize else {
                finishLaunch()
                return
            }
            let currentSystemFrame = windowScene.effectiveGeometry.systemFrame
            let currentContentSize = bounds.size
            guard !currentSystemFrame.isNull,
                  !currentSystemFrame.isInfinite,
                  currentSystemFrame.width.isFinite,
                  currentSystemFrame.height.isFinite,
                  currentSystemFrame.width > 0,
                  currentSystemFrame.height > 0,
                  currentContentSize.width.isFinite,
                  currentContentSize.height.isFinite,
                  currentContentSize.width > 0,
                  currentContentSize.height > 0 else {
                retryGeometryUpdate()
                return
            }

            if contentSizeApproximatelyMatches(
                currentContentSize,
                contentSize
            ) {
                validateLaunchSize(contentSize, attempt: geometryUpdateAttempts)
                return
            }

            let contentToSystemScale =
                currentSystemFrame.width / currentContentSize.width
            guard contentToSystemScale.isFinite,
                  contentToSystemScale > 0 else {
                retryGeometryUpdate()
                return
            }
            let chromeSize = CGSize(
                width: max(
                    0,
                    currentSystemFrame.width
                        - currentContentSize.width * contentToSystemScale
                ),
                height: max(
                    0,
                    currentSystemFrame.height
                        - currentContentSize.height * contentToSystemScale
                )
            )
            let targetSystemSize = CGSize(
                width: contentSize.width * contentToSystemScale
                    + chromeSize.width,
                height: contentSize.height * contentToSystemScale
                    + chromeSize.height
            )
            let targetSystemFrame = CGRect(
                origin: currentSystemFrame.origin,
                size: targetSystemSize
            )
            if let sizeRestrictions = windowScene.sizeRestrictions {
                print(
                    "Offline UI-test window size restrictions: "
                        + "minimum \(sizeRestrictions.minimumSize); "
                        + "maximum \(sizeRestrictions.maximumSize)."
                )
            }
            print(
                "Offline UI-test window geometry request: content "
                    + "\(Int(currentContentSize.width))x"
                    + "\(Int(currentContentSize.height)) -> "
                    + "\(Int(contentSize.width))x\(Int(contentSize.height)); "
                    + "system \(currentSystemFrame) -> \(targetSystemFrame)."
            )
            let preferences = UIWindowScene.GeometryPreferences.Mac(
                systemFrame: targetSystemFrame
            )
            geometryUpdateAttempts += 1
            let requestAttempt = geometryUpdateAttempts
            windowScene.requestGeometryUpdate(preferences) { [weak self] error in
                guard let self,
                      geometryRequestInFlight,
                      geometryUpdateAttempts == requestAttempt else {
                    return
                }
                print(
                    "Offline UI-test window geometry update failed: "
                        + error.localizedDescription
                )
                retryGeometryUpdate()
            }
            validateLaunchSize(contentSize, attempt: requestAttempt)
        }

        // Catalyst can restore the previous frame after the toolbar is
        // installed, even when the first check already sees the right size.
        private func validateLaunchSize(
            _ contentSize: CGSize, attempt requestAttempt: Int, confirming: Bool = false
        ) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                [weak self] in
                guard let self,
                      geometryRequestInFlight,
                      geometryUpdateAttempts == requestAttempt,
                      self.window != nil else { return }
                let updatedContentSize = bounds.size
                updateAccessibilityGeometry()
                guard contentSizeApproximatelyMatches(
                    updatedContentSize,
                    contentSize
                ) else {
                    print(
                        "Offline UI-test window geometry update did not "
                            + "reach \(Int(contentSize.width))x"
                            + "\(Int(contentSize.height)); content is "
                            + "\(Int(updatedContentSize.width))x"
                            + "\(Int(updatedContentSize.height))."
                    )
                    retryGeometryUpdate()
                    return
                }
                if confirming {
                    finishLaunch()
                } else {
                    validateLaunchSize(contentSize, attempt: requestAttempt, confirming: true)
                }
            }
        }

        private func finishLaunch() {
            geometryRequestInFlight = false
            geometryUpdateCompleted = true
            isAccessibilityElement = true
            updateAccessibilityGeometry()
            if let scene = window?.windowScene {
                OfflineUITestWindowCoordinator.didFinishSizing(scene)
            }
        }

        private func retryGeometryUpdate() {
            geometryRequestInFlight = false
            guard !geometryRetryScheduled else { return }
            guard geometryUpdateAttempts < 3, geometryRetryCount < 30 else {
                // Publish the actual size so a failed request is diagnosable.
                finishLaunch()
                return
            }

            geometryRetryCount += 1
            geometryRetryScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                [weak self] in
                guard let self else { return }
                geometryRetryScheduled = false
                setNeedsLayout()
                scheduleGeometryUpdateIfReady()
            }
        }

        private func updateAccessibilityGeometry() {
            let contentSize = bounds.size
            guard geometryUpdateCompleted || requestedContentSize == nil,
                  window != nil,
                  contentSize.width.isFinite,
                  contentSize.height.isFinite,
                  contentSize.width > 0,
                  contentSize.height > 0 else {
                accessibilityValue = "unavailable"
                return
            }

            let contentGeometry = formattedGeometry(contentSize)
            let windowGeometry = formattedGeometry(window?.bounds.size)
            let systemGeometry = formattedGeometry(
                window?.windowScene?.effectiveGeometry.systemFrame.size
            )
            let presentation = window?.windowScene?.isFullScreen == true
                ? "full-screen"
                : "windowed"
            var geometryComponents = [
                contentGeometry,
                "window-\(windowGeometry)",
                "system-\(systemGeometry)",
                presentation,
            ]
            if requestsAccessibilityTraits, traitCollection.accessibilityContrast == .high,
               traitCollection.preferredContentSizeCategory == .accessibilityExtraLarge {
                geometryComponents.append("high-contrast-ax3")
            }
            accessibilityValue = geometryComponents.joined(separator: "|")
        }

        private let requestsAccessibilityTraits = ProcessInfo.processInfo.arguments.contains(
            SurroundUITestContract.catalystAccessibilityLaunchArgument
        )

        private func formattedGeometry(_ size: CGSize?) -> String {
            guard let size else { return "unavailable" }
            return [
                Int(size.width.rounded()),
                Int(size.height.rounded()),
            ]
                .map(String.init)
                .joined(separator: "x")
        }

        private func contentSizeApproximatelyMatches(
            _ first: CGSize,
            _ second: CGSize
        ) -> Bool {
            abs(first.width - second.width) <= 0.5
                && abs(first.height - second.height) <= 0.5
        }

        private var requestedContentSize: CGSize? {
            if SurroundUITestContract.shouldUseCatalystDefaultWindowSize {
                return nil
            }
            return SurroundUITestContract.catalystWindowSize
                ?? CGSize(width: 1_200, height: 760)
        }

        deinit {
            effectiveGeometryObservation?.invalidate()
        }
    }
}

@MainActor
private enum OfflineUITestWindowCoordinator {
    enum Claim: Equatable {
        case primary
        case additional
        case freshDefault
        case rejected
    }

    private static var claimedSessionIdentifier: String?
    private static var launchSessions = Set<String>()
    private static var primaryWindowReady = false

    static func didFinishSizing(_ scene: UIWindowScene) {
        if scene.session.persistentIdentifier == claimedSessionIdentifier {
            primaryWindowReady = true
        }
    }

    /// Discard stale restored scenes once. A new main or game window
    /// opened during the journey is deliberately part of the test.
    static func isBootstrap(_ session: UISceneSession) -> Bool {
        launchSessions.contains(session.persistentIdentifier)
            || defaultSizeBootstrapSessionIdentifiers.contains(session.persistentIdentifier)
    }

    private static var defaultSizeBootstrapSessionIdentifier: String?
    private static var defaultSizeBootstrapSessionIdentifiers = Set<String>()
    private static var freshDefaultRequestStarted = false
    private static var freshDefaultSessionIdentifier: String?

    static func claim(_ windowScene: UIWindowScene) -> Claim {
        let sessionIdentifier = windowScene.session.persistentIdentifier
        if SurroundUITestContract.shouldUseCatalystDefaultWindowSize {
            if let freshDefaultSessionIdentifier {
                return freshDefaultSessionIdentifier == sessionIdentifier
                    ? .freshDefault
                    : .rejected
            }
            if let defaultSizeBootstrapSessionIdentifier {
                if defaultSizeBootstrapSessionIdentifier
                    == sessionIdentifier {
                    return .primary
                }

                guard freshDefaultRequestStarted,
                      !defaultSizeBootstrapSessionIdentifiers.contains(
                        sessionIdentifier
                      ) else {
                    return .rejected
                }

                // A sessionless activation request creates exactly one fresh
                // WindowGroup scene after the restored bootstrap sessions.
                freshDefaultSessionIdentifier = sessionIdentifier
                claimedSessionIdentifier = sessionIdentifier
                return .freshDefault
            }

            defaultSizeBootstrapSessionIdentifier = sessionIdentifier
            claimedSessionIdentifier = sessionIdentifier
            return .primary
        }
        if let claimedSessionIdentifier {
            if claimedSessionIdentifier == sessionIdentifier { return .primary }
            // Restored sessions can connect after the first openSessions
            // snapshot. The journey opens new windows only after launchMac
            // has the settled geometry of the primary window.
            return primaryWindowReady && !isBootstrap(windowScene.session) ? .additional : .rejected
        }
        launchSessions = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
        claimedSessionIdentifier = sessionIdentifier
        return .primary
    }

    static func openFreshDefaultScene(from bootstrapScene: UIWindowScene) {
        guard SurroundUITestContract.shouldUseCatalystDefaultWindowSize,
              defaultSizeBootstrapSessionIdentifier
                == bootstrapScene.session.persistentIdentifier,
              !freshDefaultRequestStarted else {
            return
        }

        let openSessions = UIApplication.shared.openSessions
        defaultSizeBootstrapSessionIdentifiers = Set(
            openSessions.map(\.persistentIdentifier)
        )
        freshDefaultRequestStarted = true

        for session in openSessions
            where session.persistentIdentifier
                != bootstrapScene.session.persistentIdentifier
                && !MacSettingsWindow.shared.owns(session) {
            UIApplication.shared.requestSceneSessionDestruction(
                session,
                options: nil
            )
        }

        UIApplication.shared.activateSceneSession(
            for: UISceneSessionActivationRequest()
        ) { error in
            print(
                "Offline UI-test fresh default scene activation failed: "
                    + error.localizedDescription
            )
        }
    }
}
#endif
#endif

#if DEBUG && MAIN_APP
private struct MainViewWrapperPreview: View {
    @StateObject private var ogs = OGSService.previewInstance()
    @StateObject private var sgs = SurroundService.previewInstance()
    @StateObject private var nav = NavigationService()

    var body: some View {
        MainViewWrapper(
            previewOGS: ogs,
            previewSGS: sgs,
            previewNavigation: nav
        )
    }
}

#Preview("App shell — Signed out") {
    MainViewWrapperPreview()
}
#endif
