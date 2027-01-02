//
//  SurroundApp.swift
//  Surround
//
//  Created by Anh Khoa Hong on 6/30/20.
//

import SwiftUI

#if targetEnvironment(macCatalyst)
enum CatalystDesktopWindowMetrics {
    static let defaultContentWidth: CGFloat = 1_200
    static let defaultGameWidth: CGFloat = 900
    static let defaultContentHeight: CGFloat = 760
    // The launch window already has its 52 pt toolbar when Catalyst sizes it.
    // Additional windows start with a 32 pt title bar. The toolbar then takes
    // 20 pt from their content while the outer frame stays the same.
    static let additionalWindowHeight = defaultContentHeight + (52 - 32)
    static let minimumWidth: CGFloat = 900
    static let minimumHeight: CGFloat = 600
}
#endif

@main
struct SurroundApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    #if targetEnvironment(macCatalyst)
    @State private var hasPresentedMainWindow = false
    #endif

    init() {
        #if DEBUG && MAIN_APP
        MainThreadWatchdog.startIfRequested()
        LateFingers.startIfRequested()
        KeyboardIdleProbe.startIfRequested()
        XCTestAnimationCount.correctInUITests()
        #if !SURROUND_ANIMATION_DIAGNOSTICS
        // Only a build made for them has the animation diagnostics, so a
        // launch that asks for a trace stops instead of running without one.
        precondition(
            !ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.animationDiagnosticsLaunchArgument),
            "\(SurroundUITestContract.animationDiagnosticsLaunchArgument) needs a build that sets the SURROUND_ANIMATION_DIAGNOSTICS compilation condition (TESTING.md)."
        )
        #endif
        if SurroundUITestContract
            .isClearingAppStoreScreenshotWidgetFixture
        {
            OGSService.clearAppStoreScreenshotWidgetFixture()
        }
        #endif
    }
    
    private func mainWindows<Content: View>(
        @ViewBuilder makeContent: @escaping () -> Content
    ) -> WindowGroup<Content> {
        #if targetEnvironment(macCatalyst)
        // Without an explicit ID, Catalyst can give a fresh Home window
        // the detached game's default width. Keep the two groups distinct.
        WindowGroup(id: "main", makeContent: makeContent)
        #else
        WindowGroup(makeContent: makeContent)
        #endif
    }

    var body: some Scene {
        mainWindows {
            #if DEBUG && MAIN_APP
            if SurroundUITestContract
                .isClearingAppStoreScreenshotWidgetFixture
            {
                EmptyView()
            } else if ThemePreviewExport.isRequested {
                ThemePreviewExportView()
            } else if let cellSize = BoardMarkerAuditContract.cellSize {
                BoardMarkerAuditView(cellSize: cellSize)
                    .modifier(FixtureColorScheme(colorScheme: Self.fixtureColorScheme))
            } else {
                appContent
            }
            #else
            appContent
            #endif
        }
        #if targetEnvironment(macCatalyst)
        .defaultSize(
            width: CatalystDesktopWindowMetrics.defaultContentWidth,
            height: hasPresentedMainWindow
                ? CatalystDesktopWindowMetrics.additionalWindowHeight
                : CatalystDesktopWindowMetrics.defaultContentHeight
        )
        .windowResizability(.contentMinSize)
        // View > Activity, the keyboard's way to the window's Activity.
        .commands {
            WindowNavigationCommands()
            ActivityMenuCommands()
            GameCommands()
            MacGameLayoutCommands()
            MacWindowCommands()
            MacStoreCommands()
        }
        #else
        .commands {
            if WindowCommandHost.isSupported {
                WindowNavigationCommands()
                GameCommands()
            }
        }
        #endif
        #if DEBUG && MAIN_APP
        // The Superchat (Debug) menu; empty outside offline UI-test runs.
        .commands { SuperchatDebugMenu() }
        #endif

        WindowGroup("Game", id: GameWindowID.groupID, for: GameWindowID.self) { selection in
            if let id = selection.wrappedValue {
                MainViewWrapper(gameWindow: id)
                    .id(id)
                    #if targetEnvironment(macCatalyst)
                    .modifier(CatalystMainWindow(detached: true))
                    #endif
                    .modifier(WholeAppThemeAppearance())
                    .modifier(FixtureColorScheme(colorScheme: Self.fixtureColorScheme))
            }
        }
        #if targetEnvironment(macCatalyst)
        .defaultSize(
            width: CatalystDesktopWindowMetrics.defaultGameWidth,
            height: CatalystDesktopWindowMetrics.additionalWindowHeight
        )
        .windowResizability(.contentMinSize)
        #endif
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        #if targetEnvironment(macCatalyst)
        WindowGroup(id: MacSettingsWindow.id, for: UUID.self) { request in
            MacSettingsRoot(request: request.wrappedValue)
                .frame(width: 640, height: 568)
                .modifier(WholeAppThemeAppearance())
                .modifier(FixtureColorScheme(colorScheme: Self.fixtureColorScheme))
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])
        #endif
    }

    private var appContent: some View {
        MainViewWrapper()
            #if targetEnvironment(macCatalyst)
            .modifier(CatalystMainWindow())
            .onAppear { hasPresentedMainWindow = true }
            #endif
            .modifier(WholeAppThemeAppearance())
            .modifier(FixtureColorScheme(colorScheme: Self.fixtureColorScheme))
    }

    /// A UI-test or capture run's fixed appearance; nil otherwise. The
    /// moderator cover's own window applies it too (SuperchatCover.swift).
    static var fixtureColorScheme: ColorScheme? {
        #if DEBUG && MAIN_APP
        if let appearance = SurroundUITestContract.appearanceOverride {
            return appearance == .dark ? .dark : .light
        }
        // A requested theme decides its own appearance.
        if ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.themeLaunchArgument) {
            return nil
        }
        #endif
        if SurroundUITestContract.isCapturingAppStoreScreenshots
            || SurroundUITestContract.isCapturingCompatibilityScreenshots {
            return .light
        }
        return nil
    }
}

/// A dark-only theme on the whole app turns every screen dark, including
/// those that do not wear themes yet, and the system's sheets and bars.
/// With Games only, games alone turn dark, as they always have. The
/// moderator cover's own window wears it too (SuperchatCover.swift).
struct WholeAppThemeAppearance: ViewModifier {
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var themeID = SurroundTheme.standard.rawValue
    @AppStorage(SettingKey<Bool>.themeAppliesToWholeApp.name, store: userDefaults)
    private var appliesToWholeApp = true

    func body(content: Content) -> some View {
        content.surroundWindowAppearance(
            SurroundTheme.current(storedID: themeID, appliesToWholeApp: appliesToWholeApp).colorScheme
        )
    }
}

/// Applies a fixture's appearance only when it has one. An unconditional
/// `preferredColorScheme(nil)` at the root would replace a screen's own choice.
struct FixtureColorScheme: ViewModifier {
    let colorScheme: ColorScheme?

    func body(content: Content) -> some View {
        if let colorScheme {
            content.preferredColorScheme(colorScheme)
        } else {
            content
        }
    }
}

#if targetEnvironment(macCatalyst)
/// The same root that establishes the window's ordinary content minimum
/// raises it while a game needs room for its board and open panels.
private struct CatalystMainWindow: ViewModifier {
    @StateObject private var gameWindow: CatalystGameWindow
    private let idealWidth: CGFloat

    init(detached: Bool = false) {
        let minimum: CGFloat = detached ? 760 : CatalystDesktopWindowMetrics.minimumWidth
        _gameWindow = StateObject(wrappedValue: CatalystGameWindow(baseWidth: minimum))
        idealWidth = detached ? CatalystDesktopWindowMetrics.defaultGameWidth
                              : CatalystDesktopWindowMetrics.defaultContentWidth
    }

    func body(content: Content) -> some View {
        content
            .environment(\.catalystGameWindow, gameWindow)
            // Keep the navigation stack inside the current window until
            // Catalyst has applied the larger minimum for both panels.
            .containerRelativeFrame(.horizontal)
            .frame(
                minWidth: gameWindow.minimumWidth,
                idealWidth: max(gameWindow.minimumWidth, idealWidth),
                maxWidth: .infinity,
                minHeight: CatalystDesktopWindowMetrics.minimumHeight,
                idealHeight: CatalystDesktopWindowMetrics.defaultContentHeight,
                maxHeight: .infinity
            )
            .background(CatalystWindowResizeConfigurator())
    }
}

extension EnvironmentValues {
    @Entry var catalystGameWindow: CatalystGameWindow?
}

/// Owned by one window. In a main window the Now section supplies its tab
/// controller when it installs the sidebar, including after a sign-in change.
@MainActor
final class CatalystGameWindow: ObservableObject {
    private let baseWidth: CGFloat
    @Published private(set) var minimumWidth: CGFloat

    init(baseWidth: CGFloat = CatalystDesktopWindowMetrics.minimumWidth) {
        self.baseWidth = baseWidth
        minimumWidth = baseWidth
    }
    private weak var tabs: UITabBarController?
    private var sidebarWasHidden: Bool?
    private var visibleRoute: UUID?
    private var gameWidth: CGFloat = 0
    fileprivate var hasSidebar: Bool { tabs != nil }
    var isSidebarVisible: Bool { tabs?.sidebar.isHidden == false }

    func attach(to controller: UITabBarController) {
        guard tabs !== controller else { return }
        tabs = controller
        if visibleRoute != nil { hideSidebar() }
    }

    fileprivate func enter(_ route: UUID, minimumGameWidth: CGFloat) {
        guard route != visibleRoute else { return }
        visibleRoute = route
        gameWidth = minimumGameWidth
        hideSidebar()
    }

    private func hideSidebar() {
        if let tabs {
            if sidebarWasHidden == nil { sidebarWasHidden = tabs.sidebar.isHidden }
            tabs.sidebar.isHidden = true
        }
        updateMinimum()
    }

    fileprivate func toggleSidebar() {
        guard let tabs, visibleRoute != nil else { return }
        tabs.sidebar.isHidden.toggle()
        updateMinimum()
    }

    fileprivate func update(_ route: UUID, minimumGameWidth: CGFloat? = nil) {
        guard route == visibleRoute else { return }
        if let minimumGameWidth { gameWidth = minimumGameWidth }
        updateMinimum()
    }

    fileprivate func leave(_ route: UUID) {
        // A previous destination can disappear after its successor arrived.
        guard route == visibleRoute else { return }
        visibleRoute = nil
        if let sidebarWasHidden { tabs?.sidebar.isHidden = sidebarWasHidden }
        sidebarWasHidden = nil
        minimumWidth = baseWidth
    }

    private func updateMinimum() {
        // The sidebar is tiled on the Mac. Its bottom bar spans the column,
        // even when there are no Now rows. Read it again after a toggle.
        let sidebarWidth = tabs?.sidebar.isHidden == false ? (tabs?.sidebar.bottomBarView?.bounds.width ?? 0) : 0
        let width = max(baseWidth, gameWidth + sidebarWidth)
        guard minimumWidth != width else { return }
        // The scene uses contentMinSize. Let Catalyst apply the new width
        // without issuing a second resize during the toolbar transition.
        minimumWidth = width
    }
}

private struct MacGameWindowModifier: ViewModifier {
    @Environment(\.catalystGameWindow) private var window
    @State private var route = UUID()
    let minimumGameWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .toolbar {
                if window?.hasSidebar == true {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { window?.toggleSidebar() } label: {
                            Label("Toggle sidebar", systemImage: "sidebar.left")
                        }
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gameSidebarToggle)
                    }
                }
            }
            .onAppear { window?.enter(route, minimumGameWidth: minimumGameWidth) }
            .onChange(of: minimumGameWidth) { _, width in
                // Finish the toolbar action before the window starts resizing.
                DispatchQueue.main.async { window?.update(route, minimumGameWidth: width) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                window?.update(route)
            }
            .onDisappear { window?.leave(route) }
    }
}

extension View {
    func macGameWindow(minimumGameWidth: CGFloat) -> some View {
        modifier(MacGameWindowModifier(minimumGameWidth: minimumGameWidth))
    }
}

/// Keeps the SwiftUI-derived content minimum while correcting Catalyst's
/// transient default-size ceiling as the scene moves between displays.
private struct CatalystWindowResizeConfigurator: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        ConfigurationView(frame: .zero)
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    private final class ConfigurationView: UIView {
        private var geometryObservation: NSKeyValueObservation?
        private var maximumSizeFloor = CGSize.zero
        private var updateScheduled = false

        override func didMoveToWindow() {
            super.didMoveToWindow()

            geometryObservation?.invalidate()
            geometryObservation = nil
            maximumSizeFloor = .zero
            guard let windowScene = window?.windowScene else { return }

            applyMaximumSize(to: windowScene)
            geometryObservation = windowScene.observe(
                \.effectiveGeometry,
                options: [.initial, .new]
            ) { [weak self, weak windowScene] _, _ in
                DispatchQueue.main.async {
                    guard let self,
                          let windowScene,
                          self.window?.windowScene === windowScene else {
                        return
                    }
                    self.applyMaximumSize(to: windowScene)
                }
            }
            scheduleMaximumSizeUpdate()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            applyMaximumSize()
            scheduleMaximumSizeUpdate()
        }

        private func scheduleMaximumSizeUpdate() {
            guard !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                updateScheduled = false
                applyMaximumSize()
            }
        }

        private func applyMaximumSize(
            to suppliedScene: UIWindowScene? = nil
        ) {
            guard let windowScene = suppliedScene ?? window?.windowScene,
                  let sizeRestrictions = windowScene.sizeRestrictions else {
                return
            }

            // This target uses the Mac UI idiom (`UIDeviceFamily` 6), where
            // UIKit screen points are 1:1 with macOS system-space points. If
            // it ever switches to Scale Interface to Match iPad, convert
            // `displaySize` before combining these values.
            let displaySize = windowScene.screen.bounds.size
            let systemFrame = windowScene.effectiveGeometry.systemFrame
                .standardized
            let minimumSize = sizeRestrictions.minimumSize
            let currentMaximumSize = sizeRestrictions.maximumSize
            guard !systemFrame.isNull,
                  !systemFrame.isInfinite,
                  systemFrame.width.isFinite,
                  systemFrame.height.isFinite,
                  systemFrame.width > 0,
                  systemFrame.height > 0,
                  displaySize.width.isFinite,
                  displaySize.height.isFinite,
                  displaySize.width > 0,
                  displaySize.height > 0,
                  currentMaximumSize.width.isFinite,
                  currentMaximumSize.height.isFinite,
                  currentMaximumSize.width > 0,
                  currentMaximumSize.height > 0 else {
                return
            }

            // `maximumSize` declares the largest size the app supports; it
            // does not resize the window. The scene can briefly report its
            // previous display while macOS restores or moves a window. Keep
            // this per-scene floor monotonic, including on smaller displays,
            // so neither the handoff nor a later SwiftUI layout pass clamps a
            // restored wide window. macOS still applies its system limits.
            maximumSizeFloor = CGSize(
                width: largest(
                    maximumSizeFloor.width,
                    currentMaximumSize.width,
                    displaySize.width,
                    systemFrame.width,
                    minimumSize.width
                ),
                height: largest(
                    maximumSizeFloor.height,
                    currentMaximumSize.height,
                    displaySize.height,
                    systemFrame.height,
                    minimumSize.height
                )
            )
            guard currentMaximumSize != maximumSizeFloor else { return }
            sizeRestrictions.maximumSize = maximumSizeFloor
        }

        private func largest(_ values: CGFloat...) -> CGFloat {
            values.max() ?? 0
        }

        deinit {
            geometryObservation?.invalidate()
        }
    }
}
#endif

class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    #if targetEnvironment(macCatalyst)
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        if builder.system == .main { builder.remove(menu: .document) }
    }
    #endif

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil) -> Bool {
        #if DEBUG && MAIN_APP
        if SurroundUITestContract
            .isClearingAppStoreScreenshotWidgetFixture
        {
            return false
        }
        if OGSService.previewIntroEnabled || OGSService.previewOpeningEnabled {
            OGSService.previewMark("Launch")
        }
        MainViewWrapper.prepareOfflineUITestRoot()
        #endif

        guard !SurroundUITestContract.isEnabled else {
            return true
        }
        
        SystemPlatformServices.shared.configureAmbientAudioSession()
        
        UNUserNotificationCenter.current().delegate = self
        if OGSEnvironment.current.hasCompanionService, userDefaults[.notificationEnabled] == true {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                #if SURROUND_MAC_PUSH_TEST && MAIN_APP
                MacPushTest.report(granted ? "allowed" : "denied")
                UNUserNotificationCenter.current().getNotificationSettings { settings in
                    MacPushTest.report(settings.badgeSetting == .enabled ? "badge-enabled" : "badge-disabled")
                    MacPushTest.report(settings.alertSetting == .enabled ? "alerts-enabled" : "alerts-disabled")
                }
                #endif
                if granted {
                    DispatchQueue.main.async {
                        SystemPlatformServices.shared.registerForRemoteNotifications()
                    }
                }
            }
        }

        return true
    }
    
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard !SurroundUITestContract.isEnabled else { return }
        SurroundService.shared.registerDeviceIfLoggedIn(pushToken: deviceToken)
    }

    #if SURROUND_MAC_PUSH_TEST && MAIN_APP
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        MacPushTest.report("registration-failed")
    }

    func applicationWillTerminate(_ application: UIApplication) {
        // A notification launch rebuilds the fixture from the signed bundle.
        // Discard the temporary companion login and cached test games.
        userDefaults.removePersistentDomain(forName: userDefaultsSuite)
    }
    #endif
    
    #if targetEnvironment(macCatalyst)
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        guard !SurroundUITestContract.isEnabled else { completionHandler([]); return }
        let route = AppRoute(notification: notification.request.content.userInfo)
        DispatchQueue.main.async {
            let navigation = AppWindowCoordinator.shared.frontmostNavigation
            let visible = UIApplication.shared.connectedScenes.contains {
                $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
            }
            let notice = MacGameNotice(route: route, focusedWindow: navigation?.windowRole,
                                       notificationsEnabled: userDefaults[.notificationEnabled] == true,
                                       hasVisibleScene: visible)
            #if SURROUND_MAC_PUSH_TEST && MAIN_APP
            MacPushTest.report(notice == .banner ? "banner" : "quiet", number: route?.ogsGameID)
            #endif
            // The shared account owns the current Dock badge and sounds.
            // Only a click can switch windows or navigate away.
            completionHandler(notice == .banner ? [.banner, .list] : [])
        }
    }
    #endif

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        guard !SurroundUITestContract.isEnabled else {
            completionHandler()
            return
        }
        
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let route = AppRoute(notification: response.notification.request.content.userInfo) else {
            completionHandler()
            return
        }
        DispatchQueue.main.async {
            AppWindowCoordinator.shared.open(route)
            LiveAccount.shared.openedNotification()
            #if SURROUND_MAC_PUSH_TEST && MAIN_APP
            MacPushTest.report("opened", number: route.ogsGameID)
            #endif
            completionHandler()
        }
    }
}
