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
    static let defaultContentHeight: CGFloat = 760
    // Catalyst sizes a new scene with a 32 pt title bar. Home's native
    // toolbar brings it to 52 pt after activation, keeping the outer frame.
    static let defaultWindowHeight = defaultContentHeight + (52 - 32)
    static let minimumWidth: CGFloat = 900
    static let minimumHeight: CGFloat = 600
}
#endif

@main
struct SurroundApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        #if DEBUG && MAIN_APP
        MainThreadWatchdog.startIfRequested()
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
    
    var body: some Scene {
        WindowGroup {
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
            height: CatalystDesktopWindowMetrics.defaultWindowHeight
        )
        .windowResizability(.contentMinSize)
        // View > Activity, the keyboard's way to the window's Activity.
        .commands {
            ActivityMenuCommands()
            MacWindowCommands()
        }
        #endif
        #if DEBUG && MAIN_APP
        // The Superchat (Debug) menu; empty outside offline UI-test runs.
        .commands { SuperchatDebugMenu() }
        #endif

        #if targetEnvironment(macCatalyst)
        WindowGroup(id: MacSettingsWindow.id, for: UUID.self) { request in
            MacSettingsRoot(request: request.wrappedValue)
                .frame(width: 640, height: 568)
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
            .frame(
                minWidth: CatalystDesktopWindowMetrics.minimumWidth,
                idealWidth: CatalystDesktopWindowMetrics.defaultContentWidth,
                maxWidth: .infinity,
                minHeight: CatalystDesktopWindowMetrics.minimumHeight,
                idealHeight: CatalystDesktopWindowMetrics.defaultContentHeight,
                maxHeight: .infinity
            )
            .background(CatalystWindowResizeConfigurator())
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
        if userDefaults[.notificationEnabled] == true {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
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
    
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        guard !SurroundUITestContract.isEnabled else {
            completionHandler()
            return
        }
        
        let userInfo = response.notification.request.content.userInfo
        if let rootViewString = userInfo["rootView"] as? String,
           let rootView = RootView(rawValue: rootViewString),
           let ogsGameId = userInfo["ogsGameId"] as? Int {
            NavigationService.shared.navigateTo(rootView: rootView, ogsGameId: ogsGameId)
        }
        
        completionHandler()
    }
}
