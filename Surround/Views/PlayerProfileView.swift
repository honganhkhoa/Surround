//
//  PlayerProfileView.swift
//  Surround
//

import SwiftUI
import Combine

private struct OpenPlayerProfileKey: EnvironmentKey {
    static let defaultValue: ((OGSUser) -> Void)? = nil
}

private struct OpenPlayerConversationKey: EnvironmentKey {
    static let defaultValue: ((OGSUser) -> Void)? = nil
}

extension EnvironmentValues {
    /// Actions belong to the nearest app navigation stack. Standalone content
    /// has no action, so it does not expose buttons that cannot navigate.
    ///
    /// They are for the parts of a screen, such as a game's cell or a chat. A
    /// screen with a link or a flag that opens a page in the same stack asks
    /// that stack itself (`StackRouter.openProfile`), as Home does. In a Debug
    /// build a closure that a view reads from the environment is a new one at
    /// every update, and on iOS 18 the app then stopped as the page opened
    /// (`PushedPage`). A sheet with a stack of its own, such as a game's
    /// Settings, is not affected.
    var openPlayerProfile: ((OGSUser) -> Void)? {
        get { self[OpenPlayerProfileKey.self] }
        set { self[OpenPlayerProfileKey.self] = newValue }
    }

    var openPlayerConversation: ((OGSUser) -> Void)? {
        get { self[OpenPlayerConversationKey.self] }
        set { self[OpenPlayerConversationKey.self] = newValue }
    }
}

struct PlayerProfileView: View {
    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var navigation: StackRouter
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let playerID: Int
    private let seedUser: OGSUser?
    var selectionID: UUID? = nil

    init(user: OGSUser, selectionID: UUID? = nil) {
        playerID = user.id
        seedUser = user
        self.selectionID = selectionID
    }

    init(playerID: Int, seedUser: OGSUser? = nil, selectionID: UUID? = nil) {
        self.playerID = playerID
        self.seedUser = seedUser
        self.selectionID = selectionID
    }

    private enum LoadState {
        case loading
        case loaded(OGSPlayerProfile)
        case failed
    }

    private struct LoadIdentity: Equatable {
        let playerID: Int
        let viewerID: Int?
        let attempt: Int
    }

    @State private var state: LoadState = .loading
    @State private var attempt = 0
    @State private var loadedFor: LoadIdentity?
    @State private var refreshAfterEditing = false
    @State private var activeGames: ProfileActiveGames?
    @State private var isVisible = false

    private var loadIdentity: LoadIdentity {
        LoadIdentity(playerID: playerID, viewerID: ogs.user?.id, attempt: attempt)
    }

    private var profileURL: URL {
        URL(string: OGSService.ogsRoot)!
            .appendingPathComponent("player")
            .appendingPathComponent(String(playerID))
    }

    private var loadedProfile: OGSPlayerProfile? {
        guard case .loaded(let profile) = state else { return nil }
        return profile
    }

    private var isLoadingProfile: Bool {
        if case .loading = state { return true }
        return false
    }

    private var isOwnProfile: Bool { playerID == ogs.user?.id }

    private var title: Text {
        guard let player = loadedProfile?.user ?? seedUser else { return Text("Profile") }
        return player.id == ogs.user?.id ? Text("Profile") : Text(verbatim: player.username)
    }

    @ViewBuilder
    private var identityHeader: some View {
        if let displayedUser = loadedProfile?.user ?? seedUser {
            PlayerProfileIdentity(
                user: displayedUser,
                isOwnProfile: displayedUser.id == ogs.user?.id,
                registrationDate: loadedProfile?.registrationDate
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(loadedProfile == nil ? SurroundUITestContract.AccessibilityID.profileIdentity : SurroundUITestContract.AccessibilityID.profileLoaded)
            #if DEBUG && MAIN_APP
            .accessibilityValue(Text(verbatim: SurroundUITestContract.isEnabled
                ? (colorScheme == .dark ? "dark" : "light") : ""))
            #endif
        }
    }

    private func loadProfile(for identity: LoadIdentity) async {
        guard loadedFor != identity else { return }
        state = .loading
        do {
            for try await profile in ogs.fetchPlayerProfile(playerId: identity.playerID).values {
                try Task.checkCancellation()
                guard identity == loadIdentity else { return }
                activeGames = ogs.profileActiveGames(from: profile)
                state = .loaded(profile)
                loadedFor = identity
                return
            }
            if !Task.isCancelled { state = .failed }
        } catch {
            if !Task.isCancelled { state = .failed }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                identityHeader
                    .profileContentMargins()
                    .padding(.vertical, 12)
                switch state {
                case .loading:
                    ProgressView("Loading profile…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileLoading)
                case .loaded(let profile):
                    PlayerBiographySummary(profile: profile)
                    if !isOwnProfile || showsInlineAccountActions {
                        actions(for: profile.user)
                            .profileContentMargins()
                            .padding(.bottom, 16)
                    }
                    PlayerProfileRatings(user: profile.user)
                    PlayerProfileGames(profile: profile, activeGames: activeGames,
                                       refreshID: attempt)
                case .failed:
                    ContentUnavailableView {
                        Label("Unable to load profile", systemImage: "person.crop.circle.badge.exclamationmark")
                            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileError)
                    } description: {
                        Text("Check your connection and try again. The player may no longer be available.")
                    } actions: {
                        Button("Try again") { attempt += 1 }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileRetry)
                    }
                }
            }
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(false)
        .toolbar(.visible, for: .navigationBar)
        #if targetEnvironment(macCatalyst)
        .toolbar {
            if loadedProfile != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: profileURL) {
                        Label("Share profile", systemImage: "square.and.arrow.up")
                    }
                    .help("Share profile")
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileShare)
                }
                if isOwnProfile {
                    ToolbarItem(placement: .topBarTrailing) {
                        MacToolbarControls {
                            Button(action: editProfile) {
                                HStack(spacing: 6) {
                                    Text("Edit on OGS")
                                    Image(systemName: "arrow.up.right.square")
                                }
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .contentShape(Capsule())
                            }
                            .fixedSize()
                            .buttonStyle(.plain)
                            .modifier(FloatingControlSurface(shape: Capsule()))
                            .help("Edit on OGS")
                            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileEdit)
                        }
                        .frame(width: editButtonWidth, height: 34)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
        }
        #endif
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenPlayerProfile)
        .task(id: loadIdentity) {
            isVisible = true
            let revisiting = loadedFor == loadIdentity
            await loadProfile(for: loadIdentity)
            if revisiting { await refreshFriendship() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, refreshAfterEditing {
                refreshAfterEditing = false
                attempt += 1
            }
            if phase == .active { Task { await refreshFriendship() } }
        }
        .onChange(of: ogs.friendshipRefreshRevision) { _, _ in
            Task { await refreshFriendship(force: true) }
        }
        .onDisappear { isVisible = false }
    }

    private func refreshFriendship(force: Bool = false) async {
        guard isVisible, !isLoadingProfile, ogs.isLoggedIn, !isOwnProfile else { return }
        do {
            for try await _ in ogs.refreshFriendship(playerID: playerID, force: force).values {}
        } catch {
            // Keep the last known relationship on a background refresh failure.
            // The friendship control exposes an explicit retry if it is unknown.
        }
    }

    #if targetEnvironment(macCatalyst)
    private var editButtonWidth: CGFloat {
        let title = String(localized: "Edit on OGS") as NSString
        let font = UIFont.systemFont(ofSize: 13, weight: .medium)
        return ceil(title.size(withAttributes: [.font: font]).width) + 44
    }
    #endif

    private var showsInlineAccountActions: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        true
        #endif
    }

    private func editProfile() {
        refreshAfterEditing = true
        openURL(profileURL)
    }

    private var playerActionLayout: AnyLayout {
        #if targetEnvironment(macCatalyst)
        if !dynamicTypeSize.isAccessibilitySize {
            return AnyLayout(HStackLayout(spacing: 10))
        }
        #endif
        return AnyLayout(VStackLayout(spacing: 8))
    }

    @ViewBuilder
    private func actions(for player: OGSUser) -> some View {
        if player.id == ogs.user?.id {
            VStack(spacing: 8) {
                Button(action: editProfile) {
                    Label("Edit on OGS", systemImage: "arrow.up.right.square")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileEdit)
                ShareLink(item: profileURL) {
                    Label("Share profile", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileShare)
            }
        } else if ogs.isLoggedIn {
            VStack(spacing: 8) {
                if ogs.friendship(for: player.id) == .requestReceived {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Friend request from \(player.username)", systemImage: "person.badge.plus")
                            .font(.subheadline.bold())
                        FriendshipControls(user: player, presentation: .requestBanner)
                    }
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileFriendRequest)
                }
                playerActionLayout {
                    if let selectionID, let selection = navigation.selections[selectionID] {
                        Button {
                            navigation.selectOpponent(player, selectionID: selectionID, viewerID: ogs.user?.id)
                        } label: {
                            switch selection.action {
                            case .selectOpponent:
                                Label("Select opponent", systemImage: "person.crop.circle.badge.checkmark")
                                    .profileActionSize()
                            case .challengeWithSettings:
                                Label {
                                    Text("Challenge with these settings")
                                } icon: {
                                    Image("custom.squareshape.split.3x3.bubble.right")
                                }
                                    .profileActionSize()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(selection.action == .selectOpponent
                                                 ? SurroundUITestContract.AccessibilityID.profileSelectOpponent : SurroundUITestContract.AccessibilityID.profileChallengeWithSettings)
                    } else if selectionID == nil {
                        Button {
                            navigation.openChallenge(for: player)
                        } label: {
                            Label {
                                Text("Challenge")
                            } icon: {
                                Image("custom.squareshape.split.3x3.bubble.right")
                            }
                                .profileActionSize()
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileChallenge)
                    }
                    let layout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 8))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
                    layout {
                        Button {
                            navigation.openConversation(player)
                        } label: {
                            Label("Message", systemImage: "bubble.left.and.bubble.right")
                                .profileActionSize()
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileMessage)
                        if ogs.friendship(for: player.id) != .requestReceived {
                            FriendshipControls(user: player)
                        }
                    }
                }
            }
        }
    }
}

extension View {
    func profileActionSize() -> some View {
        #if targetEnvironment(macCatalyst)
        self
        #else
        frame(maxWidth: .infinity, minHeight: 32)
        #endif
    }
}

struct AccountProfileView: View {
    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var navigation: StackRouter

    var body: some View {
        Group {
            if let user = ogs.user, ogs.isLoggedIn {
                PlayerProfileView(user: user)
                    .id(user.id)
            } else {
                WelcomeView()
            }
        }
        .onChange(of: ogs.user?.id) { _, _ in
            navigation.reset(preserving: nil)
        }
    }
}

private struct PlayerProfileIdentity: View {
    @ObservedObject private var settings = userDefaults
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var availableWidth: CGFloat = 0
    private static let countryCodes = Set(Locale.Region.isoRegions.map(\.identifier))

    let user: OGSUser
    let isOwnProfile: Bool
    var registrationDate: Date?

    private var countryName: String? {
        guard let country = user.country?.uppercased(),
              country != "UN",
              Self.countryCodes.contains(country) else {
            return nil
        }
        return Locale.current.localizedString(forRegionCode: country)
    }

    private var nameColor: Color {
        // The standard orange/green role colors are too light on white.
        if colorScheme == .light, !user.isOGSModerator, !user.isOGSAdmin {
            if user.isOGSProfessional {
                return Color(red: 0.06, green: 0.42, blue: 0.20)
            }
            if user.isOGSSupporter {
                return Color(red: 0.60, green: 0.28, blue: 0.03)
            }
        }
        return user.nameLabelColor
    }

    var body: some View {
        identityLayout {
            avatar
            details
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.width
        } action: { width in
            availableWidth = width
        }
    }

    private var identityLayout: AnyLayout {
        // Retain one avatar while changing layout. Narrow headers leave too
        // little room beside the 96-point image for readable identity details.
        if dynamicTypeSize.isAccessibilitySize || (availableWidth > 0 && availableWidth < 320) {
            return AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
        }
        #if targetEnvironment(macCatalyst)
        return AnyLayout(HStackLayout(alignment: .center, spacing: 16))
        #else
        return AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        #endif
    }

    private var avatar: some View {
        AsyncImage(url: allowsRemoteActivity ? user.iconURL(ofSize: 128) : nil) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: "person.crop.square.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.secondary)
        }
        #if targetEnvironment(macCatalyst)
        .frame(width: 72, height: 72)
        #else
        .frame(width: 96, height: 96)
        #endif
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if targetEnvironment(macCatalyst)
            HStack(alignment: .center, spacing: 8) {
                Text(verbatim: user.username)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(nameColor)
                    .fixedSize(horizontal: false, vertical: true)
                if !(settings[.hidesRank] ?? false) {
                    Text(verbatim: user.formattedRank)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
                if isOwnProfile {
                    Text("You").font(.caption.bold())
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.tint.opacity(0.12), in: Capsule())
                        .fixedSize()
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { membership }.fixedSize()
                VStack(alignment: .leading, spacing: 4) { membership }
            }
            #else
            Text(verbatim: user.usernameAndRank)
                .font(.title2.bold())
                .foregroundStyle(nameColor)
                .fixedSize(horizontal: false, vertical: true)
            if isOwnProfile {
                Text("You")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.tint.opacity(0.12), in: Capsule())
            }
            membership
            #endif
        }
    }

    @ViewBuilder
    private var membership: some View {
        if user.isOGSSupporter {
            Label("OGS Supporter", systemImage: "heart.fill")
                .font(.caption)
        }
        if let countryName {
            Label(countryName, systemImage: "globe")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        if let registrationDate {
            Label {
                Text("Member since \(registrationDate, format: .dateTime.month(.wide).year())")
            } icon: {
                Image(systemName: "calendar")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }
}

#if DEBUG
private func profilePreview(isOwnProfile: Bool) -> some View {
    let viewer = OGSUser(username: "JuniperStone", id: 314459)
    let player = isOwnProfile ? viewer : OGSUser(username: "CopperKoi", id: 429553, country: "tw")
    let profile = OGSPlayerProfile(
        user: player,
        registrationDate: Date(timeIntervalSince1970: 1_443_657_600)
    )
    return AppNavigationStack {
        PlayerProfileView(user: player)
    }
    .environmentObject(OGSService(previewState: .init(
        user: viewer,
        isLoggedIn: true,
        playerProfilesById: [profile.id: profile]
    )))
    .environmentObject(NavigationService())
    .environment(\.surroundAllowsRemoteActivity, false)
}

#Preview("Profile — Other player") {
    profilePreview(isOwnProfile: false)
}

#Preview("Profile — Own, dark") {
    profilePreview(isOwnProfile: true)
        .preferredColorScheme(.dark)
}
#endif
