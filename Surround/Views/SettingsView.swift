//
//  SettingsView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 9/30/20.
//

import SwiftUI
import URLImage
import UserNotifications

/// The Settings window and the mobile Settings screen share eligibility and
/// registration. Someone who loses access can still turn notifications off.
enum CorrespondenceNotifications {
    static func canToggle(enabled: Bool, user: OGSUser?, store: SurroundService) -> Bool {
        if enabled || store.supporterProductId != nil { return true }
        guard let user else { return false }
        return user.isOGSSupporter || user.isOGSAdmin || user.isOGSModerator
    }

    static func savePreference(_ enabled: Bool, store: SurroundService) {
        userDefaults[.notificationEnabled] = enabled
        guard !SurroundUITestContract.isEnabled else { return }
        store.pushPreferenceChanged()
    }

    static func setEnabled(_ enabled: Bool, store: SurroundService) {
        savePreference(enabled, store: store)
        guard enabled, !SurroundUITestContract.isEnabled, OGSEnvironment.current.hasCompanionService else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error {
                print(error)
            } else if granted {
                DispatchQueue.main.async {
                    SystemPlatformServices.shared.registerForRemoteNotifications()
                }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var sgs: SurroundService
    /// For the Support Surround sheet: a presented stack takes the window's
    /// navigation from its presenter (`takesNavigation(of:)`).
    @EnvironmentObject private var nav: NavigationService
        
    @State var notificationEnabled = Setting(.notificationEnabled).wrappedValue
    @State var showSupporterView = false
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @EnvironmentObject private var stackRouter: StackRouter
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var themeID = SurroundTheme.standard.rawValue
    @AppStorage(SettingKey<Bool>.themeAppliesToWholeApp.name, store: userDefaults)
    private var themeAppliesToWholeApp = true
    /// A host's group box style, kept for Classic.
    @Environment(\.backgroundStyle) private var hostBackgroundStyle

    /// With Whole app, Settings wears the games' theme.
    private var theme: SurroundTheme {
        SurroundTheme.current(storedID: themeID, appliesToWholeApp: themeAppliesToWholeApp)
    }

    var accountSettings: some View {
        Group {
            if let user = ogs.user {
                GroupBox(label: Text("Online-go.com Account")) {
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            stackRouter.openProfile(user)
                        } label: {
                            HStack(spacing: 12) {
                                if let url = user.iconURL(ofSize: 64) {
                                    URLImage(url: url) { $0.resizable() }
                                        .frame(width: 64, height: 64)
                                        .background(Color.gray)
                                        .cornerRadius(10)
                                } else {
                                    Image(systemName: "person.crop.square.fill")
                                        .resizable()
                                        .frame(width: 64, height: 64)
                                        .foregroundStyle(.secondary)
                                }
                                Text(verbatim: user.usernameAndRank(hidesRank: hidesRank))
                                    .font(.title3)
                                    .foregroundStyle(user.nameLabelColor)
                                Spacer()
                                Image(systemName: "chevron.forward")
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("View your profile")
                        .accessibilityValue(Text(verbatim: user.usernameAndRank(hidesRank: hidesRank)))
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileSettingsEntry)
                        Button(action: { ogs.logout() }) {
                            Text("Logout")
                        }
                        // A theme's ink would otherwise make it read as a label.
                        .foregroundStyle(.tint)
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                        .hoverEffect()
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal)
            } else {
                GroupBox(label: Text("Online-go.com Account")) {
                    AppNavigationLink(
                        destination: OGSBrowserView(
                            initialURL: URL(string: "\(OGSService.ogsRoot)/sign-in")!,
                            showsURLBar: true,
                            closesOnSignIn: true
                        )
                        .navigationBarTitleDisplayMode(.inline)
                    ) {
                        Text("Sign in to your Account")
                            .leadingAlignedInScrollView()
                            .padding(.vertical, 8)
                    }
                }
                .padding(.horizontal)
            }
        }
    }
    
    var generalSettings: some View {
        GroupBox(label: Text("General")) {
            Toggle(String(localized: "Hide ranks and ratings"), isOn: $hidesRank)
        }
        .padding(.horizontal)
    }
    
    var canToggleNotifications: Bool {
        guard OGSEnvironment.current.hasCompanionService else { return notificationEnabled }
        return CorrespondenceNotifications.canToggle(enabled: notificationEnabled, user: ogs.user, store: sgs)
    }

    var notificationSupporterNotice: AttributedString {
        var notice = AttributedString(String(localized: "Currently, notification is only available for Supporters, due to ongoing server cost associated with the feature. "))
        notice.font = .subheadline
        var suffix = AttributedString(String(localized: "Learn more..."))
        suffix.font = .subheadline.bold()
        notice.append(suffix)
        return notice
    }
    
    var notificationSettings: some View {
        return GroupBox(
            label: Toggle(isOn: $notificationEnabled) {
                Text("Correspondence games notifications")
                    .leadingAlignedInScrollView()
            }.disabled(!canToggleNotifications)
        ) {
            if OGSEnvironment.current == .beta {
                Text("Push notifications are unavailable on OGS Beta.")
                    .leadingAlignedInScrollView()
            } else if !canToggleNotifications && OGSEnvironment.current.hasCompanionService {
                Button(action: { showSupporterView = true }) {
                    Text(notificationSupporterNotice)
                        .foregroundColor(Color(.label))
                        .leadingAlignedInScrollView()
                }
            }
            GroupBox(label: Text("Send a notification on...")) {
                Toggle(String(localized: "My turn", comment: "Correspondence games notification setting"), isOn: Setting(.notificationOnUserTurn).binding)
                Toggle(String(localized: "Time running low", comment: "Correspondence games notification setting"), isOn: Setting(.notificationOnTimeRunningOut).binding)
//                Toggle("Challenge received", isOn: Setting(.notificationOnChallengeReceived).binding)
                Toggle(String(localized: "A game starts", comment: "Correspondence games notification setting"), isOn: Setting(.notificationOnNewGame).binding)
                Toggle(String(localized: "A game ends", comment: "Correspondence games notification setting"), isOn: Setting(.notiticationOnGameEnd).binding)
            }
            .disabled(!notificationEnabled || !OGSEnvironment.current.hasCompanionService)
        }
        .padding(.horizontal)
        .onChange(of: notificationEnabled) { _, enabled in
            CorrespondenceNotifications.setEnabled(enabled, store: sgs)
        }
        .sheet(isPresented: $showSupporterView) {
            AppNavigationStack {
                SupporterView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(action: { showSupporterView = false }) {
                                Text("Close")
                            }
                        }
                    }
            }
            .environmentObject(sgs)
            .environmentObject(ogs)
            .takesNavigation(of: nav)
        }
    }
    
    var body: some View {
        ScrollView {
            VStack {
                accountSettings
                GroupBox {
                    AppNavigationLink(
                        destination: AboutView()
                    ) {
                        HStack {
                            Text("About & Support")
                                .bold()
                                .leadingAlignedInScrollView()
                            Spacer()
                            Image(systemName: "chevron.forward")
                        }
                    }
                }.padding(.horizontal)
                AppearanceSettings()
                generalSettings
                GameplaySettings(withDemoOption: true)
                notificationSettings
            }
            .frame(maxWidth: 600)
        }
        // Group boxes sit on the theme's panels over its scene. Changing the
        // theme here keeps this view's identity, so the scroll position stays.
        .environment(\.backgroundStyle, theme.hasScene ? AnyShapeStyle(theme.panel) : hostBackgroundStyle)
        .background {
            if theme.hasScene {
                ThemeSceneBackdrop()
            }
        }
        .surroundTheme(theme)
        .modifier(ThemeSceneNavigationTitle(title: Text("Settings"), theme: theme))
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenSettings)
    }
}

struct GameplaySettings: View {
    @AppStorage(.showsBoardCoordinates) private var showsCoordinates: Bool
    @AppStorage(.soundOnStonePlacement) private var stoneSounds: Bool
    @AppStorage(.voiceCountdown) private var voiceCountdown: Bool
    @AppStorage(.autoSubmitForLiveGames) private var autoSubmitLive: Bool
    @AppStorage(.hapticsFeedback) private var haptics: Bool
    @AppStorage(.autoSubmitForCorrespondenceGames) private var autoSubmitCorrespondence: Bool
    var withDemoOption = false
    @Environment(\.demoGames) private var demoGames
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var themeID = SurroundTheme.standard.rawValue

    /// The group's header: its name, and where Settings offers it the demo
    /// game, opened on these settings.
    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Gameplay")
            Spacer(minLength: 12)
            if withDemoOption {
                Button {
                    demoGames?.open(on: SurroundTheme.current(storedID: themeID), tab: .gameplay)
                } label: {
                    HStack(spacing: 6) {
                        Text("Try it out", comment: "Demo board in settings")
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline)
                    // In themed Settings a theme's ink would make the link read as a label.
                    .foregroundStyle(.tint)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.settingsTryDemo)
            }
        }
    }

    var body: some View {
        GroupBox(label: header) {
            Toggle("Board coordinates", isOn: $showsCoordinates)
            #if !targetEnvironment(macCatalyst)
            Toggle("Haptics", isOn: $haptics)
            #endif
            Toggle("Stone sounds", isOn: $stoneSounds)
            Toggle("Voice countdown", isOn: $voiceCountdown)
            #if targetEnvironment(macCatalyst)
            Text("Sounds follow your Mac’s output volume.")
                .font(.caption)
                .leadingAlignedInScrollView()
            #else
            (Text("Note: Sounds and voice countdown will not play when your device is in **Silent** mode."))
                .font(.caption)
                .leadingAlignedInScrollView()
            #endif
            GroupBox(label: Text("Auto submiting moves")) {
                Toggle("Live games", isOn: $autoSubmitLive)
                Toggle("Correspondence games", isOn: $autoSubmitCorrespondence)
            }
        }
        .padding(.horizontal)
        // Where UIKit hosts Settings as a tab, what it presents is built anew
        // when the window's layout changes (TabStack); the demo it opened
        // stays open (DemoGameCoordinator).
        .demoGameHost(withDemoOption ? demoGames : nil, depth: 1)
    }
}

#if DEBUG
#Preview("Settings — Signed out, Dark") {
    let nav = NavigationService()
    nav.select(.settings)
    return AppNavigationStack {
        SettingsView()
            .modifier(RootViewSwitchingMenu())
    }
    .environmentObject(OGSService.previewInstance())
    .environmentObject(nav)
    .environmentObject(SurroundService.previewInstance())
    .preferredColorScheme(.dark)
}

#Preview("Settings — Signed in") {
    let nav = NavigationService()
    nav.select(.settings)
    return AppNavigationStack {
        SettingsView()
            .modifier(RootViewSwitchingMenu())
    }
    .environmentObject(
        OGSService.previewInstance(
            user: OGSUser(
                username: "kata-bot",
                id: 592684,
                ranking: 27
            )
        )
    )
    .environmentObject(nav)
    .environmentObject(SurroundService.previewInstance())
}
#endif
