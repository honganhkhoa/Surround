#if targetEnvironment(macCatalyst)
import SwiftUI
import UserNotifications

/// Observe the keys individually. A plain Setting binding reads a new value
/// when asked, but does not invalidate an already visible Mac switch.
private extension AppStorage where Value == Bool {
    init(_ key: SettingKey<Bool>) {
        self.init(wrappedValue: key.defaultValue, key.name, store: userDefaults)
    }
}

enum MacSettingsDestination {
    case demo(DemoGamePresentation, themeTrial: Bool)
    case game(Int, board: Game?, account: Int)
}

/// Account pages share the store browser's outer dimensions.
struct MacBrowserSheet<Content: View>: View {
    let doneID: String
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            AppNavigationStack { content() }
            Divider()
            Button("Done", action: close)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(doneID)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding()
        }
        .macSheetSize(width: 600, height: 600)
    }
}

/// Settings shares the main window's account, but owns its presentations.
struct MacSettingsView: View {
    private typealias ID = SurroundUITestContract.AccessibilityID

    let openInMain: (MacSettingsDestination) -> Void
    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var sgs: SurroundService
    @EnvironmentObject private var nav: NavigationService
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var preferences = userDefaults
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var themeID = SurroundTheme.standard.rawValue
    @AppStorage(SettingKey<Bool>.themeAppliesToWholeApp.name, store: userDefaults)
    private var wholeApp = true
    @AppStorage(SettingKey<String>.seenThemes.name, store: userDefaults)
    private var seenThemes = ""
    @AppStorage(SettingKey<String>.homeViewDisplayMode.name, store: userDefaults)
    private var homeDisplayMode = GameCell.CellDisplayMode.full
    @AppStorage(SettingKey<Bool>.regularGameChatVisible.name, store: userDefaults)
    private var showsChat = SettingKey<Bool>.regularGameChatVisible.defaultValue

    @AppStorage(.hidesRank) private var hidesRank: Bool
    @AppStorage(.profileShowsRatings) private var showsRatings: Bool
    @AppStorage(.showsBoardCoordinates) private var showsCoordinates: Bool
    @AppStorage(.soundOnStonePlacement) private var stoneSounds: Bool
    @AppStorage(.voiceCountdown) private var voiceCountdown: Bool
    @AppStorage(.autoSubmitForLiveGames) private var autoSubmitLive: Bool
    @AppStorage(.autoSubmitForCorrespondenceGames) private var autoSubmitCorrespondence: Bool
    @AppStorage(.notificationEnabled) private var notificationsEnabled: Bool
    @AppStorage(.notificationOnUserTurn) private var notifyTurn: Bool
    @AppStorage(.notificationOnTimeRunningOut) private var notifyTime: Bool
    @AppStorage(.notificationOnNewGame) private var notifyStart: Bool
    @AppStorage(.notiticationOnGameEnd) private var notifyEnd: Bool
    @State private var notificationAccess = MacNotificationOptions.Access.checking
    @State private var requestingFor: Int?

    private enum Sheet: Hashable, Identifiable {
        case store(MacStorePage), profile, signIn
        var id: Self { self }
        var isAccount: Bool { self == .profile || self == .signIn }
    }

    @State private var sheet: Sheet?
    @State private var pendingDestination: MacSettingsDestination?
    @State private var selection = Pane.general
    private static let paneInset: CGFloat = 24

    private enum Pane: String, CaseIterable {
        case general, appearance, gameplay, notifications, account

        var title: LocalizedStringKey {
            switch self {
            case .general: "General"
            case .appearance: "Appearance"
            case .gameplay: "Gameplay"
            case .notifications: "Notifications"
            case .account: "Account"
            }
        }

        var icon: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .appearance: "circle.lefthalf.filled"
            case .gameplay: "scope"
            case .notifications: "bell"
            case .account: "person.crop.circle"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Catalyst collapses a toolbar TabView into a single pop-up at
            // this window's width. Keep every pane one click away.
            HStack(spacing: 4) {
                ForEach(Pane.allCases, id: \.self) { pane in
                    let current = selection == pane
                    Button {
                        selection = pane
                    } label: {
                        VStack(spacing: 4) {
                            // The symbols have different intrinsic heights.
                            Image(systemName: pane.icon)
                                .font(.system(size: 16))
                                .frame(height: 20)
                            Text(pane.title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(current ? SurroundTheme.macAccentLabel(on: scheme)
                                                 : SurroundTheme.macSecondaryLabel)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 46)
                        .background(.primary.opacity(current ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(pane.title))
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .accessibilityIdentifier("settings.mac.tab.\(pane.rawValue)")
                }
            }
            .padding(.horizontal, Self.paneInset)
            .padding(.bottom, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch selection {
                    case .general: general
                    case .appearance: appearance
                    case .gameplay: gameplay
                    case .notifications: notifications
                    case .account: account
                    }
                }
                .padding(.horizontal, Self.paneInset)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings.mac.\(selection.rawValue)")
            }
            .id(selection)
            .toggleStyle(MacSettingsSwitchStyle())
            .labeledContentStyle(MacSettingsRowStyle())
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.screenSettings)
        .sheet(item: $sheet, onDismiss: openPendingDestination) { page in
            Group {
                if case .store(let route) = page {
                    MacStoreSheet(page: route, store: sgs) { sheet = nil }
                } else {
                    MacBrowserSheet(doneID: "settings.mac.done", close: { sheet = nil }) {
                        accountDestination(page)
                    }
                }
            }
            .environmentObject(ogs)
            .environmentObject(sgs)
            .environment(\.openMacDemo, { dismissAndOpen(.demo($0, themeTrial: true)) })
            .takesNavigation(of: nav)
        }
        .onChange(of: ogs.user?.id) { _, _ in
            requestingFor = nil
            if case .game = pendingDestination { pendingDestination = nil }
            if sheet?.isAccount == true { sheet = nil }
        }
        .task(id: requestingFor) {
            if let account = requestingFor { await requestNotifications(for: account) }
        }
    }

    private func dismissAndOpen(_ destination: MacSettingsDestination) {
        pendingDestination = destination
        sheet = nil
    }

    private func openPendingDestination() {
        guard let pendingDestination else { return }
        self.pendingDestination = nil
        openInMain(pendingDestination)
    }

    @ViewBuilder private func accountDestination(_ page: Sheet) -> some View {
        switch page {
        case .store:
            EmptyView()
        case .profile:
            MacSettingsProfile { id, game in
                guard let account = ogs.user?.id else { return }
                dismissAndOpen(.game(id, board: game, account: account))
            }
        case .signIn:
            OGSBrowserView(initialURL: OGSEnvironment.current.rootURL.appendingPathComponent("sign-in"),
                           showsURLBar: true)
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var general: some View {
        Group {
            MacSettingsGroup("Games") {
                Toggle("Show chat when opening a game", isOn: $showsChat)
            } footer: {
                Text("Surround remembers whether you left chat open in the last game.")
            }

            MacSettingsGroup("Profile") {
                LabeledContent("Rating display") {
                    Picker("Rating display", selection: $showsRatings) {
                        Text("Rank").tag(false)
                        Text("Rating").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 200)
                }
                .disabled(hidesRank)
            } footer: {
                if hidesRank {
                    Text("Ranks and ratings are hidden in Appearance.")
                }
            }
        }
    }

    private var theme: SurroundTheme { SurroundTheme.current(storedID: themeID) }

    private var appearance: some View {
        Group {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Theme")
                        .font(.subheadline.weight(.medium))
                        .systemSecondaryText()
                        .accessibilityAddTraits(.isHeader)
                        .padding(.leading, 12)
                    Spacer()
                    let count = ThemeNews.unseen(seenThemes).count
                    if count > 0 {
                        Text("\(count) new")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(SurroundTheme.standard.prominentActionFill, in: Capsule())
                            .accessibilityIdentifier(ID.themeNewCount)
                    }
                    Button("All Themes…") { sheet = .store(.themes) }
                        .accessibilityIdentifier(ID.themeAllThemes)
                }
                MacSettingsGroup {
                    themeGrid(SurroundTheme.released)
                        .padding(.vertical, 8)
                    Divider()
                    LabeledContent("Use the theme on") {
                        Picker("Use the theme on", selection: $wholeApp) {
                            Text("Whole app").tag(true)
                            Text("Games only").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .disabled(theme == .standard)
                        .fixedSize()
                        .accessibilityIdentifier(ID.themeScope)
                    }
                } footer: {
                    if let lost = preferences[.lostTheme], let locked = lost.theme,
                       !sgs.themeEntitlements.unlocks(locked) {
                        ThemeLapseLine(theme: locked, reason: lost.reason, offersTiers: sgs.canMakePayments) {
                            sheet = .store(.support)
                        }
                    }
                    if theme.colorScheme == .dark {
                        Text("\(theme.title) is always dark, even in Light Mode.")
                    }
                    if SurroundTheme.paid.contains(where: { !sgs.themeEntitlements.unlocks($0) }) {
                        Text("Select a locked theme to try it in a demo game. You can buy it on its own or unlock every theme with a Supporter tier.")
                    }
                }
            }

            MacSettingsGroup {
                LabeledContent("Games on Home") {
                    Picker("Games on Home", selection: $homeDisplayMode) {
                        Text("Boards").tag(GameCell.CellDisplayMode.full)
                        Text("List").tag(GameCell.CellDisplayMode.compact)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityIdentifier(ID.homeDisplayMode)
                }
                Divider()
                Toggle("Hide ranks and ratings", isOn: $hidesRank)
                    .accessibilityIdentifier("settings.mac.hideRatings")
            }
            let debugThemes = SurroundTheme.pickerThemes.filter(\.isDebugOnly)
            if !debugThemes.isEmpty {
                MacSettingsGroup("Debug") {
                    themeGrid(debugThemes)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    /// Keep unreleased themes below the normal settings in Debug builds.
    private func themeGrid(_ themes: [SurroundTheme]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
            ForEach(themes) { option in
                let locked = !sgs.themeEntitlements.unlocks(option)
                let selected = !locked && theme.pickerTheme == option
                ThemeTileButton(theme: option, selected: selected, locked: locked, landscape: true) {
                    if locked {
                        sheet = .store(.theme(option))
                    } else if !selected {
                        // A click on Flowing Ink in use keeps its chosen look.
                        themeID = option.rawValue
                    }
                }
            }
        }
    }

    private var gameplay: some View {
        Group {
            MacSettingsGroup("Board") {
                Toggle("Show coordinates", isOn: $showsCoordinates)
                    .accessibilityIdentifier("settings.mac.coordinates")
            }
            MacSettingsGroup("Sound") {
                Toggle("Stone sounds", isOn: $stoneSounds)
                Divider()
                Toggle("Voice countdown", isOn: $voiceCountdown)
            } footer: {
                Text("Sounds follow your Mac’s output volume.")
            }
            MacSettingsGroup("Submit moves automatically") {
                Toggle("Live games", isOn: $autoSubmitLive)
                Divider()
                Toggle("Correspondence games", isOn: $autoSubmitCorrespondence)
            } footer: {
                Text("When this is off, choose Submit Move to play the stone you placed.")
            }
            Button("Try It in a Demo Game…") {
                openInMain(.demo(DemoGamePresentation(initialTheme: theme, tab: .gameplay, store: sgs), themeTrial: false))
            }
            .accessibilityIdentifier(ID.settingsTryDemo)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var notificationOptions: MacNotificationOptions {
        .init(production: OGSEnvironment.current.hasCompanionService,
              account: ogs.isLoggedIn ? ogs.user?.id : nil,
              eligible: CorrespondenceNotifications.canToggle(enabled: false, user: ogs.user, store: sgs),
              enabled: notificationsEnabled, access: notificationAccess)
    }

    private func refreshNotificationAccess() async {
        guard phase == .active, requestingFor == nil else { return }
        guard allowsRemoteActivity, !SurroundUITestContract.isEnabled, notificationOptions.production else {
            if notificationAccess == .checking { notificationAccess = .ready }
            return
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard !Task.isCancelled, requestingFor == nil else { return }
        notificationAccess = settings.authorizationStatus == .denied ? .denied : .ready
    }

    private func setNotifications(_ enabled: Bool) {
        if enabled {
            guard notificationOptions.canEnable else { return }
            requestingFor = notificationOptions.account
        } else {
            requestingFor = nil
            CorrespondenceNotifications.savePreference(false, store: sgs)
        }
    }

    private func requestNotifications(for account: Int) async {
        defer { if !Task.isCancelled && requestingFor == account { requestingFor = nil } }
        guard notificationOptions.canApplyGrant(for: account) else { return }
        let granted: Bool
        if allowsRemoteActivity && !SurroundUITestContract.isEnabled {
            do {
                granted = try await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound, .badge])
            } catch {
                if !Task.isCancelled { notificationAccess = .failed }
                return
            }
        } else {
            granted = !ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.denyMacNotifications)
        }
        guard !Task.isCancelled, requestingFor == account,
              notificationOptions.canApplyGrant(for: account) else { return }
        notificationAccess = granted ? .ready : .denied
        guard granted else { return }
        CorrespondenceNotifications.savePreference(true, store: sgs)
        // The AppStorage value in this view may update on the next pass.
        if allowsRemoteActivity && !SurroundUITestContract.isEnabled {
            SystemPlatformServices.shared.registerForRemoteNotifications()
        }
    }

    /// The registration body carries the four event choices. Reuse
    /// the app's registration queue instead of retaining an APNs token.
    private func refreshNotificationEvents() {
        guard allowsRemoteActivity, !SurroundUITestContract.isEnabled, notificationOptions.canEditEvents else {
            return
        }
        SystemPlatformServices.shared.registerForRemoteNotifications()
    }

    private var notifications: some View {
        let options = notificationOptions
        return Group {
            MacSettingsGroup("Correspondence games") {
                Toggle("Correspondence games notifications", isOn: Binding(
                    get: { notificationsEnabled },
                    set: setNotifications
                ))
                .disabled(requestingFor != nil || !options.canToggle)
                .accessibilityIdentifier("settings.mac.notifications.enabled")
            } footer: {
                switch options.notice {
                case .beta:
                    Text("Push notifications are unavailable on OGS Beta.")
                case .signedOut:
                    Text("Sign in to receive correspondence game notifications.")
                case .supporter:
                    Text("Push notifications for correspondence games are available to Supporters.")
                    Button("Support Surround…") { sheet = .store(.support) }
                case .denied:
                    Text("Allow notifications for Surround in System Settings → Notifications.")
                        .accessibilityIdentifier("settings.mac.notifications.denied")
                    Button("Open Notification Settings…") {
                        guard allowsRemoteActivity,
                              let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
                        SystemPlatformServices.shared.open(url)
                    }
                    .accessibilityIdentifier("settings.mac.notifications.system")
                case .failed:
                    Text("Couldn’t request notification permission. Try again.")
                case nil:
                    EmptyView()
                }
            }
            .task(id: phase) { await refreshNotificationAccess() }
            MacSettingsGroup("Send a notification on...") {
                Toggle("My turn", isOn: $notifyTurn)
                    .accessibilityIdentifier("settings.mac.notifications.turn")
                Divider()
                Toggle("Time running low", isOn: $notifyTime)
                Divider()
                Toggle("A game starts", isOn: $notifyStart)
                Divider()
                Toggle("A game ends", isOn: $notifyEnd)
            }
            .disabled(!options.canEditEvents)
            .onChange(of: [notifyTurn, notifyTime, notifyStart, notifyEnd]) { _, _ in
                refreshNotificationEvents()
            }
        }
    }

    private var account: some View {
        Group {
            MacSettingsGroup("Online-go.com Account") {
                if let user = ogs.user, ogs.isLoggedIn {
                    LabeledContent {
                        Button("View your profile") { sheet = .profile }
                            .accessibilityIdentifier(ID.profileSettingsEntry)
                    } label: {
                        Text(verbatim: user.usernameAndRank)
                    }
                    Divider()
                    Button("Log out", role: .destructive) { ogs.logout() }
                        .accessibilityIdentifier(ID.accountMenuLogout)
                } else {
                    Button("Sign in to your Account") { sheet = .signIn }
                        .disabled(!allowsRemoteActivity || SurroundUITestContract.isEnabled)
                }
            }
            MacSettingsGroup("Support Surround") {
                if sgs.supporterProductId != nil {
                    SupporterThanks(store: sgs)
                    Divider()
                }
                Button("Support Surround…") { sheet = .store(.support) }
            }
        }
    }
}

/// A pick in the profile's history leaves the Settings window.
private struct MacSettingsProfile: View {
    @EnvironmentObject private var router: StackRouter
    let openGame: (Int, Game?) -> Void

    var body: some View {
        AccountProfileView()
            .onAppear { router.gameOpenOverride = openGame }
    }
}

/// Catalyst puts controls next to labels even when the form is wider.
private struct MacSettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            configuration.content
        }
    }
}

private struct MacSettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }
}

private struct MacSettingsGroup<Rows: View, Footer: View>: View {
    let title: LocalizedStringKey?
    @ViewBuilder let rows: () -> Rows
    @ViewBuilder let footer: () -> Footer

    init(_ title: LocalizedStringKey? = nil, @ViewBuilder rows: @escaping () -> Rows,
         @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }) {
        self.title = title
        self.rows = rows
        self.footer = footer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .systemSecondaryText()
                    .padding(.leading, 12)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 6) { rows() }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(.fill.tertiary))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                }
            if Footer.self != EmptyView.self {
                VStack(alignment: .leading, spacing: 5) { footer() }
                    .font(.footnote)
                    .systemSecondaryText()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
        }
    }
}
#endif
