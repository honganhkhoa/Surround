//
//  ChallengeCell.swift
//  Surround
//
//  Created by Anh Khoa Hong on 10/2/20.
//

import SwiftUI

private extension View {
    func challengeContext(_ challenge: any OGSChallenge, viewerID: Int? = nil, hidesRank: Bool) -> some View {
        let summary = Text(verbatim: challenge.actionSummary(for: viewerID, hidesRank: hidesRank))
        return accessibilityValue(summary).help(summary)
    }
}

#if targetEnvironment(macCatalyst)
private func rengoTeamName(_ color: StoneColor?) -> String {
    switch color {
    case .black: String(localized: "Black")
    case .white: String(localized: "White")
    case nil: String(localized: "Unassigned", comment: "Rengo team list on Mac. A player has not yet been assigned to either team.")
    }
}
#endif

struct RengoPlayerCard: View {
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @EnvironmentObject var ogs: OGSService
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    var challenge: any OGSChallenge
    var player: OGSUser
    var color: StoneColor?
    @StateObject private var request = ChallengeRequest()
    @State private var draftAccessibilityID = UUID()

    private var teamChangePending: Bool {
        guard let challenge = challenge as? OGSSeekgraphChallenge else { return false }
        return ogs.hasPendingChallengeAction(challenge.id)
    }

    private var canManageTeams: Bool {
        player.id > 0
            && challenge is OGSSeekgraphChallenge
            && ogs.user?.id != nil
            && challenge.challenger?.id == ogs.user?.id
    }

    private var canOpenProfile: Bool {
        player.id > 0 && openPlayerProfile != nil
    }

    private var challengeAccessibilityID: String {
        if let challenge = challenge as? any OGSSubmittedChallenge {
            return String(challenge.id)
        }
        return "draft-\(draftAccessibilityID.uuidString)"
    }

    #if !targetEnvironment(macCatalyst)
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    private var avatar: some View {
        AsyncImage(url: allowsRemoteActivity ? player.iconURL(ofSize: 40) : nil) { $0.resizable() } placeholder: { Color.gray }
            .frame(width: 40, height: 40)
    }
    #endif
    
    private func assignPlayer(to newColor: StoneColor?) {
        guard canManageTeams, let challenge = challenge as? OGSSeekgraphChallenge else { return }
        request.perform(using: ogs, ogs.assignRengoTeam(challenge: challenge, player: player, color: newColor))
    }

    private var playerMenu: some View {
        Menu {
            if player.id > 0, let openPlayerProfile {
                Button {
                    openPlayerProfile(player)
                } label: {
                    Text("View Profile")
                    Text(verbatim: player.usernameAndRank(hidesRank: hidesRank))
                    Image(systemName: "person.crop.circle")
                }
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileRengoEntry(challengeAccessibilityID, player.id))
            } else {
                Text(verbatim: player.usernameAndRank(hidesRank: hidesRank))
            }
            if canManageTeams {
                Divider()
                Group {
                    if color != .black {
                        Button(action: { assignPlayer(to: .black) }) {
                            Label("Move to Black team", systemImage: "arrow.up")
                        }
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.rengoMoveToBlack)
                    }
                    if color != .white {
                        Button(action: { assignPlayer(to: .white) }) {
                            Label("Move to White team", systemImage: color == nil ? "arrow.up" : "arrow.down")
                        }
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.rengoMoveToWhite)
                    }
                    if color != nil {
                        Button(action: { assignPlayer(to: nil) }) {
                            Label("Unassign", systemImage: "arrow.down")
                        }
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.rengoUnassign)
                    }
                }
                .disabled(request.isPending || teamChangePending)
                .requiresChallengeConnection()
            }
        } label: {
            #if targetEnvironment(macCatalyst)
            // Catalyst renders only the menu arrow for an arbitrary
            // SwiftUI image hierarchy. Give the menu a native title.
            Text(verbatim: player.usernameAndRank(hidesRank: hidesRank))
            #else
            avatar
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            #endif
        }
        .accessibilityLabel(Text(verbatim: player.usernameAndRank(hidesRank: hidesRank)))
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileRengoMenu(challengeAccessibilityID, player.id))
        #if targetEnvironment(macCatalyst)
        .help(Text(verbatim: player.usernameAndRank(hidesRank: hidesRank)))
        .accessibilityValue(Text(verbatim: rengoTeamName(color)))
        #endif
    }

    var body: some View {
        HStack(spacing: 1) {
            #if targetEnvironment(macCatalyst)
            if canManageTeams {
                playerMenu
            } else if player.id > 0, let openPlayerProfile {
                // A visitor has just one action. Keep the name visible
                // and open the profile directly, as on a 1v1 card.
                Button { openPlayerProfile(player) } label: {
                    Text(verbatim: player.usernameAndRank(hidesRank: hidesRank))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.bordered)
                .help(Text("View \(player.username)’s profile"))
                .accessibilityLabel(Text(verbatim: player.usernameAndRank(hidesRank: hidesRank)))
                .accessibilityValue(Text(verbatim: rengoTeamName(color)))
                .accessibilityHint(Text("View Profile"))
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileRengoEntry(challengeAccessibilityID, player.id))
            } else {
                Text(verbatim: player.usernameAndRank(hidesRank: hidesRank))
            }
            #else
            if canOpenProfile || canManageTeams {
                playerMenu
            } else {
                avatar
            }
            #endif
            if !request.isPending {
                #if !targetEnvironment(macCatalyst)
                if !hidesRank {
                    Text(verbatim: "[\(player.formattedRank)]")
                        .font(.caption).bold()
                        .foregroundColor(player.nameLabelColor)
                }
                #endif
            } else {
                ProgressView()
            }
        }
        .gameSetupProblem($request.problem)
        .appReviewPresentationBlocked(request.isPending)
    }
}

struct RengoPlayersDetail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var ogs: OGSService
    var challenge: OGSSeekgraphChallenge
    
    @Namespace var playerCards

    private func member(_ id: Int) -> OGSUser? {
        if let player = ogs.cachedUsersById[id] { return player }
        if let host = challenge.challenger, host.id == id { return host }
        if let user = ogs.user, user.id == id { return user }
        return nil
    }

    @ViewBuilder
    private func players(_ ids: [Int], color: StoneColor?) -> some View {
        ForEach(ids, id: \.self) { id in
            if let player = member(id) {
                RengoPlayerCard(challenge: challenge, player: player, color: color)
                    .matchedGeometryEffect(id: id, in: playerCards)
            } else {
                Text("Loading profile…")
                    .font(.subheadline)
            }
        }
    }

    #if targetEnvironment(macCatalyst)
    /// An empty team needs only its label and count. Menu titles stay in
    /// the card even when a player has no avatar or images are offline.
    private func team(_ ids: [Int], color: StoneColor?) -> some View {
        GridRow(alignment: .top) {
            HStack(spacing: 6) {
                Stone(color: color, shadowRadius: 1)
                    .frame(width: 16, height: 16)
                Text(verbatim: rengoTeamName(color))
                Text(verbatim: ids.count.formatted())
                    .monospacedDigit()
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 24)
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 4) {
                players(ids, color: color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    #else
    @ViewBuilder
    private func team(_ ids: [Int], color: StoneColor?) -> some View {
        HStack {
            Stone(color: color, shadowRadius: 2)
                .frame(width: 15, height: 15)
            HStack(spacing: 2) {
                Text(verbatim: "\(ids.count)×")
                Image(systemName: "person.fill")
            }
            .font(.subheadline)
            Spacer()
        }
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                Spacer().frame(width: 0)
                Rectangle()
                    .fill(color == .black ? Color.black : color == .white ? Color.white : Color.gray)
                    .border(.black, width: color == .white ? 0.5 : 0)
                    .frame(width: 3, height: 40)
                players(ids, color: color)
                Spacer()
            }
        }
        .padding(.trailing, -16)
    }
    #endif

    @ViewBuilder
    private func teams(black: [Int], white: [Int], nominees: [Int], showNominees: Bool) -> some View {
        team(black, color: .black)
        team(white, color: .white)
        if showNominees { team(nominees, color: nil) }
    }

    private func casualAttributedNotice() -> AttributedString {
        var casualText = AttributedString(localized: "**Casual**")
        casualText.font = .subheadline.bold()
        var casualSuffix = AttributedString(localized: " — players may drop mid-game")
        casualSuffix.font = .caption
        casualText.append(casualSuffix)
        return casualText
    }

    var body: some View {
        if let blackTeam = challenge.game.rengoBlackTeam, let whiteTeam = challenge.game.rengoWhiteTeam, let nominees = challenge.game.rengoNominees, let userId = ogs.user?.id {
            VStack(alignment: .leading, spacing: 0) {
                Label(challenge.game.name, systemImage: "person.2.fill")
                    .font(.body.bold())
                    #if !targetEnvironment(macCatalyst)
                    .foregroundColor(Color(.systemPurple))
                    #endif
                Spacer().frame(height: 10)
                if challenge.game.rengoCasualMode ?? false {
                    let casualText = casualAttributedNotice()
                    Text(casualText)
                        .leadingAlignedInScrollView()
                    Spacer().frame(height: 5)
                }
                if let autoStart = challenge.game.rengoAutoStart, autoStart > 0 {
                    Text("Game starts automatically when there are **\(autoStart)** players.")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                        .padding(.bottom, 10)
                } else if challenge.rengoAutoStartWithoutCount {
                    Text("Game starts automatically.",
                         comment: "Rengo challenge where OGS reports automatic start without a player count.")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                        .padding(.bottom, 10)
                }
                let showNominees = !nominees.isEmpty || challenge.challenger?.id == userId
                Group {
                    #if targetEnvironment(macCatalyst)
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                        teams(black: blackTeam, white: whiteTeam, nominees: nominees, showNominees: showNominees)
                    }
                    #else
                    VStack(alignment: .leading, spacing: 5) {
                        teams(black: blackTeam, white: whiteTeam, nominees: nominees, showNominees: showNominees)
                    }
                    #endif
                }
                .animation(reduceMotion ? nil : .easeInOut, value: challenge.game.rengoWhiteTeam)
                .animation(reduceMotion ? nil : .easeInOut, value: challenge.game.rengoBlackTeam)
                .animation(reduceMotion ? nil : .easeInOut, value: challenge.game.rengoNominees)
            }
        }
    }
}

struct RengoActions: View {
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var challenge: OGSSeekgraphChallenge
    @EnvironmentObject var ogs: OGSService
    @StateObject private var request = ChallengeRequest()
    @EnvironmentObject var nav: NavigationService
    @Environment(\.openPlayerConversation) private var openPlayerConversation
    @Environment(\.activityCellActions) private var activityCellActions

    /// A request is in flight: the card's own (Join), or Activity's.
    private var isRequesting: Bool {
        (activityCellActions?.isPending ?? false) || request.isPending
    }

    /// In a card Activity pushed, Cancel, Start and Leave go through the
    /// window's results store, which also decides what a started game does.
    private func cancel() {
        if let activityCellActions { activityCellActions.withdraw(challenge) } else { cancelRengoChallenge() }
    }

    private func start() {
        if let activityCellActions { activityCellActions.start(challenge) } else { startRengoGame() }
    }

    private func leave() {
        if let activityCellActions { activityCellActions.leave(challenge) } else { leaveRengoChallenge() }
    }

    private var messageOrganizerLabel: some View {
        HStack(spacing: 4) {
            Text("Message organizer")
            Image(systemName: "chevron.forward")
        }
        .font(.subheadline.bold())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func joinRengoChallenge() {
        request.perform(using: ogs, ogs.joinRengoChallenge(challenge: challenge))
    }

    private func leaveRengoChallenge() {
        request.perform(using: ogs, ogs.leaveRengoChallenge(challenge: challenge))
    }

    private func cancelRengoChallenge() {
        request.perform(using: ogs, ogs.withdrawOrDeclineChallenge(challenge: challenge))
    }

    private func startRengoGame() {
        let open = nav.openerForChallenge()
        request.perform(using: ogs, ogs.startRengoGame(challenge: challenge)) { newGameID in
            // Only a live Rengo game should take the organizer to the board.
            guard ActivityModel.isRealtime(
                challenge.game.timeControl, width: challenge.game.width, height: challenge.game.height
            ) else { return }
            withAnimation(reduceMotion ? nil : .default) { open(newGameID) }
        }
    }

    var body: some View {
        if let participants = challenge.game.rengoParticipants, let userId = ogs.user?.id, let host = challenge.challenger {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    if isRequesting {
                        ProgressView()
                            .activityCardPending(activityCellActions)
                    } else {
                        if userId == host.id {
                            HStack {
                                Button(role: .destructive, action: { cancel() }) {
                                    Text("Cancel").bold()
                                }
                                .disabled(ogs.hasPendingChallengeAction(challenge.id))
                                .activityCardAction(activityCellActions, .withdraw)
                                Spacer()
                                Button(action: { start() }) {
                                    Text("Start").bold()
                                }
                                .disabled(!challenge.game.rengoReadyToStart || ogs.hasPendingChallengeAction(challenge.id))
                                .activityCardAction(activityCellActions, .start)
                            }
                        } else {
                            if participants.firstIndex(of: userId) == nil {
                                HStack {
                                    Spacer()
                                    Button(action: { joinRengoChallenge() }) {
                                        Text("Join", comment: "joinRengoChallenge").bold()
                                    }
                                    .challengeContext(challenge, hidesRank: hidesRank)
                                    .disabled(ogs.hasPendingChallengeAction(challenge.id))
                                    .requiresChallengeConnection()
                                }
                            } else {
                                Button(role: .destructive, action: { leave() }) {
                                    Text("Leave", comment: "leaveRengoChallenge").bold()
                                }
                                .disabled(ogs.hasPendingChallengeAction(challenge.id))
                                .activityCardAction(activityCellActions, .leave)
                            }
                        }
                    }
                    Spacer()
                }
                if userId == host.id {
                    #if targetEnvironment(macCatalyst)
                    Text("Use the player menus to assign teams.", comment: "Mac Rengo organizer instruction. Each player's name opens a menu with team assignments.")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                    #else
                    Text("Tap on avatars to assign players into teams.")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                    #endif
                } else if participants.firstIndex(of: userId) != nil {
                    Text("Waiting for players to join and the organizer to start the game.")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                    if host.id > 0 {
                        if let openPlayerConversation {
                            Button {
                                openPlayerConversation(host)
                            } label: {
                                messageOrganizerLabel
                            }
                        } else {
                            AppNavigationLink(
                                destination: PrivateMessageLog(peer: host)
                                    .navigationBarTitle(host.username)
                                    .navigationBarTitleDisplayMode(.inline)
                            ) {
                                messageOrganizerLabel
                            }
                        }
                    }
                }
            }
            .gameSetupProblem($request.problem)
            .appReviewPresentationBlocked(request.isPending)
        }
    }
}

struct ChallengeCell<SettingActions: View>: View {
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var nav: NavigationService
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    @Environment(\.activityCellActions) private var activityCellActions
    var challenge: any OGSChallenge
    let hidePlayerDetails: Bool
    private let settingActions: SettingActions

    init(challenge: any OGSChallenge, hidePlayerDetails: Bool = false,
         @ViewBuilder settingActions: () -> SettingActions = { EmptyView() }) {
        self.challenge = challenge
        self.hidePlayerDetails = hidePlayerDetails
        self.settingActions = settingActions()
    }

    @StateObject private var request = ChallengeRequest()
    @State private var draftAccessibilityID = UUID()

    /// The same challenge can also appear in Activity or another window.
    private var isRequesting: Bool {
        (activityCellActions?.isPending ?? false) || request.isPending
            || (challenge as? any OGSSubmittedChallenge).map { ogs.hasPendingChallengeAction($0.id) } == true
    }

    /// In a card Activity pushed, Accept, Reject and Withdraw go through the
    /// window's results store, which also decides what an accepted game does.
    private func accept(_ challenge: any OGSSubmittedChallenge) {
        if let activityCellActions { activityCellActions.accept(challenge) } else { acceptChallenge(challenge: challenge) }
    }

    private func reject(_ challenge: any OGSSubmittedChallenge) {
        if let activityCellActions { activityCellActions.reject(challenge) } else { withdrawOrDeclineChallenge(challenge: challenge) }
    }

    private func withdraw(_ challenge: any OGSSubmittedChallenge) {
        if let activityCellActions { activityCellActions.withdraw(challenge) } else { withdrawOrDeclineChallenge(challenge: challenge) }
    }

    private var challengeAccessibilityID: String {
        if let challenge = challenge as? any OGSSubmittedChallenge {
            return String(challenge.id)
        }
        return "draft-\(draftAccessibilityID.uuidString)"
    }

    /// Keeps every identity target comfortably tappable. Callers group their
    /// content so the minimum is already covered, leaving the card's height
    /// unchanged while small text sizes still get a full-height target.
    @ViewBuilder
    private func profileEntry<Content: View>(
        for player: OGSUser,
        accessibilityIdentifier: String,
        accessibilityValue: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if player.id > 0, let openPlayerProfile {
            Button {
                openPlayerProfile(player)
            } label: {
                content()
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text(
                    "View \(player.username)’s profile",
                    comment: "Accessibility label for a button that opens a player's profile"
                )
            )
            .accessibilityValue(Text(verbatim: accessibilityValue ?? player.usernameAndRank(hidesRank: hidesRank)))
            .accessibilityIdentifier(accessibilityIdentifier)
        } else {
            content()
        }
    }

    private func termText(_ term: ChallengeTerm) -> Text {
        var label = AttributedString(term.label)
        label.font = .subheadline.bold()
        label.append(AttributedString(term.value))
        return Text(label)
    }

    /// Prefer one line. Keep each term intact and wrap at the normal
    /// type size if the card is narrow or the labels are long.
    private func detailPair(_ first: Text, _ second: Text) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                first
                Spacer(minLength: 10)
                second
            }
            VStack(alignment: .leading, spacing: 3) {
                first
                second
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
        
    private func withdrawOrDeclineChallenge(challenge: any OGSSubmittedChallenge) {
        request.perform(using: ogs, ogs.withdrawOrDeclineChallenge(challenge: challenge))
    }

    private func acceptChallenge(challenge: any OGSSubmittedChallenge) {
        let open = nav.openerForChallenge()
        request.perform(using: ogs, ogs.acceptChallenge(challenge: challenge)) { newGameID in
            // Always open an offer the player picked. A direct correspondence
            // invitation stays on the current screen until the list refreshes.
            guard challenge.challenged == nil || ActivityModel.isRealtime(
                challenge.game.timeControl, width: challenge.game.width, height: challenge.game.height
            ) else { return }
            withAnimation(reduceMotion ? nil : .default) { open(newGameID) }
        }
    }

    @ViewBuilder
    private func avatar(_ player: OGSUser, size: CGFloat) -> some View {
        #if DEBUG && MAIN_APP
        if SurroundUITestContract.isCapturingAppStoreScreenshots {
            AppStoreScreenshotAvatar(player: player, size: size)
        } else {
            remoteAvatar(player, size: size)
        }
        #else
        remoteAvatar(player, size: size)
        #endif
    }

    @ViewBuilder
    private func remoteAvatar(_ player: OGSUser, size: CGFloat) -> some View {
        if let url = player.iconURL(ofSize: max(40, Int(size))) {
            AsyncImage(url: url) { $0.resizable() } placeholder: { Color.gray }
                .frame(width: size, height: size)
                .background(Color.gray)
        }
    }

    #if targetEnvironment(macCatalyst)
    private func playerLine(_ player: OGSUser, color: StoneColor?) -> some View {
        HStack(spacing: 6) {
            Stone(color: color, shadowRadius: 1)
                .frame(width: 16, height: 16)
            if SurroundUITestContract.isCapturingAppStoreScreenshots || player.iconURL(ofSize: 40) != nil {
                avatar(player, size: 20)
                    .clipShape(Circle())
                    .accessibilityHidden(true)
            }
            Text(verbatim: player.usernameAndRank(hidesRank: hidesRank))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func invitationActions(_ invitation: any OGSSubmittedChallenge, viewerID: Int) -> some View {
        if isRequesting {
            ProgressView()
                .activityCardPending(activityCellActions)
        } else if invitation.challenger?.id == viewerID {
            Button("Withdraw") { withdraw(invitation) }
                .buttonStyle(.bordered)
                .challengeContext(invitation, viewerID: viewerID, hidesRank: hidesRank)
                .activityCardAction(activityCellActions, .withdraw)
        } else if invitation.challenged == nil {
            Button("Accept") { accept(invitation) }
                .buttonStyle(.bordered)
                .challengeContext(invitation, hidesRank: hidesRank)
                .activityCardAction(activityCellActions, .accept)
        } else if invitation.challenged?.id == viewerID {
            HStack(spacing: 10) {
                Button("Reject") { reject(invitation) }
                    .buttonStyle(.bordered)
                    .challengeContext(invitation, viewerID: viewerID, hidesRank: hidesRank)
                    .activityCardAction(activityCellActions, .reject)
                Button("Accept") { accept(invitation) }
                    .buttonStyle(.borderedProminent)
                    .challengeContext(invitation, viewerID: viewerID, hidesRank: hidesRank)
                    .activityCardAction(activityCellActions, .accept)
            }
        }
    }

    /// Keep both names and colors together. When the names or translated
    /// actions need more room, move the whole action pair below the players.
    private func invitationHeader(_ invitation: any OGSSubmittedChallenge, from host: OGSUser, viewerID: Int) -> some View {
        let players = VStack(alignment: .leading, spacing: 3) {
            profileEntry(
                for: host,
                accessibilityIdentifier: SurroundUITestContract.AccessibilityID.profileChallengeEntry(invitation.id, host.id),
                accessibilityValue: [
                    invitation.game.name, host.usernameAndRank(hidesRank: hidesRank),
                    invitation.game.isPrivate ? String(localized: "Private") : nil,
                ].compactMap { $0 }.joined(separator: ", ")
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        if invitation.game.isPrivate {
                            Image(systemName: "lock.fill")
                                .accessibilityLabel(Text("Private"))
                        }
                        Text(verbatim: invitation.game.name)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.headline)
                    playerLine(host, color: invitation.challengerColor)
                }
            }
            if let guest = invitation.challenged {
                playerLine(guest, color: invitation.challengerColor?.opponentColor())
            }
        }
        let actions = invitationActions(invitation, viewerID: viewerID).fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                players
                Spacer(minLength: 12)
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                players
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
    #endif

    var playerInfos: some View {
        let challengerStoneColor = challenge.challengerColor
        
        return VStack {
            if hidePlayerDetails {
                HStack(spacing: 8) {
                    Text(verbatim: challenge.game.name)
                        .font(.headline)
                        .leadingAlignedInScrollView()
                    settingActions
                        .fixedSize()
                }
                if challenge.game.isPrivate {
                    Text("Private")
                        .italic()
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                }
                if challenge.rengo {
                    Text("Rengo")
                        .italic()
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                }
                if let challengerStoneColor {
                    Text(challengerStoneColor == .black ? "You play as Black" : "You play as White")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                }
            } else {
                if let challenger = challenge.challenger ?? ogs.user {
                    HStack(alignment: .top) {
                        if SurroundUITestContract.isCapturingAppStoreScreenshots
                            || challenger.iconURL(ofSize: 64) != nil
                        {
                            profileEntry(
                                for: challenger,
                                accessibilityIdentifier: SurroundUITestContract.AccessibilityID.profileChallengeAvatarEntry(challengeAccessibilityID, challenger.id)
                            ) {
                                ZStack(alignment: .bottomTrailing) {
                                    avatar(challenger, size: 64)
                                    Stone(color: challengerStoneColor, shadowRadius: 1)
                                        .frame(width: 20, height: 20)
                                        .offset(x: 10, y: 10)
                                }
                            }
                        }
                        // Keep the title and name in one target so the 44-point
                        // minimum does not add a second full-height text row.
                        profileEntry(
                            for: challenger,
                            accessibilityIdentifier: SurroundUITestContract.AccessibilityID.profileChallengeEntry(challengeAccessibilityID, challenger.id),
                            accessibilityValue: [
                                challenge.game.name,
                                challenger.usernameAndRank(hidesRank: hidesRank),
                                challenge.game.isPrivate ? String(localized: "Private") : nil,
                            ].compactMap { $0 }.joined(separator: ", ")
                        ) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(challenge.game.name)
                                    .font(.headline)
                                HStack {
                                    if !SurroundUITestContract.isCapturingAppStoreScreenshots
                                        && challenger.icon == nil
                                    {
                                        Stone(color: challengerStoneColor, shadowRadius: 1)
                                            .frame(width: 20, height: 20)
                                    }
                                    Text(verbatim: challenger.usernameAndRank(hidesRank: hidesRank))
                                }
                                if challenge.game.isPrivate {
                                    Text("Private")
                                        .italic()
                                        .font(.subheadline)
                                }
                            }
                        }
                        Spacer()
                        if let challenge = challenge as? (any OGSSubmittedChallenge) {
                            if challenger.id == ogs.user?.id {
                                if isRequesting {
                                    ProgressView()
                                        .activityCardPending(activityCellActions)
                                } else {
                                    Button(role: .destructive, action: { withdraw(challenge) }) {
                                        Text("Withdraw").bold()
                                    }
                                    .activityCardAction(activityCellActions, .withdraw)
                                }
                            } else if challenge.challenged == nil {
                                if isRequesting {
                                    ProgressView()
                                        .activityCardPending(activityCellActions)
                                } else {
                                    Button(action: { accept(challenge) }) {
                                        Text("Accept")
                                            .bold()
                                    }
                                    .challengeContext(challenge, hidesRank: hidesRank)
                                    .activityCardAction(activityCellActions, .accept)
                                }
                            }
                        }
                    }
                    Spacer().frame(height: 15)
                }
                if let challenge = challenge as? (any OGSSubmittedChallenge), let challenged = challenge.challenged {
                    HStack(alignment: .top) {
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(verbatim: challenged.usernameAndRank(hidesRank: hidesRank))
                            if challenged.id == ogs.user?.id {
                                if isRequesting {
                                    ProgressView()
                                        .activityCardPending(activityCellActions)
                                } else {
                                    HStack {
                                        Button(role: .destructive, action: { reject(challenge) }) {
                                            Text("Reject").bold()
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .contentShape(RoundedRectangle(cornerRadius: 10))
                                        .hoverEffect(.highlight)
                                        .activityCardAction(activityCellActions, .reject)
                                        Button(action: { accept(challenge) }) {
                                            Text("Accept")
                                                .bold()
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .contentShape(RoundedRectangle(cornerRadius: 10))
                                        .hoverEffect(.highlight)
                                        .activityCardAction(activityCellActions, .accept)
                                    }
                                    .offset(x: 10)
                                }
                            }
                        }
                        if SurroundUITestContract.isCapturingAppStoreScreenshots
                            || challenged.iconURL(ofSize: 64) != nil
                        {
                            ZStack(alignment: .bottomLeading) {
                                avatar(challenged, size: 64)
                                Stone(color: challengerStoneColor?.opponentColor(), shadowRadius: 1)
                                    .frame(width: 20, height: 20)
                                    .offset(x: -10, y: 10)
                            }
                        }
                    }
                }
                Spacer().frame(height: 15)
            }
        }
    }
    
    var gameDetails: some View {
        let game = challenge.game
        return VStack(alignment: .leading, spacing: 3) {
            Label {
                detailPair(Text(verbatim: challenge.boardAndRankStatus), termText(challenge.handicapTerm))
            } icon: {
                Image(systemName: "squareshape.split.3x3")
            }
            Label {
                let rules = termText(ChallengeTerm(String(localized: "Rules: "), game.rules.fullName))
                if let komi = challenge.komiTerm {
                    detailPair(rules, termText(komi))
                } else {
                    rules.fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "text.badge.checkmark")
            }
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: challenge.clockDescription)
                        .leadingAlignedInScrollView()
                    if game.pausesOnWeekends {
                        Text("Pause on weekend")
                    }
                }
            } icon: {
                Image(systemName: "clock")
            }
            if (game.disableAnalysis) {
                Label("Analysis disabled", systemImage: "arrow.triangle.branch")
            } else {
                Label("Analysis enabled", systemImage: "arrow.triangle.branch")
            }
            if let minRank = game.minRank, let maxRank = game.maxRank {
                if minRank > -1000 && maxRank < 1000 {
                    Label(String("\(RankUtils.formattedRank(Double(minRank), longFormat: true)) - \(RankUtils.formattedRank(Double(maxRank), longFormat: true))"), systemImage: "arrow.up.and.down.square")
                }
            }
        }
        .font(.subheadline)
    }
    
    var body: some View {
        VStack {
            if let challenge = challenge as? OGSSeekgraphChallenge, challenge.rengo {
                RengoPlayersDetail(challenge: challenge)
                RengoActions(challenge: challenge)
            } else {
                #if targetEnvironment(macCatalyst)
                if !hidePlayerDetails, let invitation = challenge as? any OGSSubmittedChallenge,
                   let host = invitation.challenger, let viewerID = ogs.user?.id {
                    invitationHeader(invitation, from: host, viewerID: viewerID)
                } else {
                    playerInfos
                }
                #else
                playerInfos
                #endif
            }
            Divider()
            if challenge.isUnusual {
                HStack {
                    VStack(alignment: .leading) {
                        ChallengeWarningLines(challenge: challenge)
                        Spacer().frame(height: 10)
                    }
                    .font(Font.subheadline.bold())
                    .foregroundStyle(Color.readableWarning)
                    Spacer()
                }
            }
            gameDetails
        }
        .gameSetupProblem($request.problem)
        .appReviewPresentationBlocked(request.isPending)
    }
}

/// What makes a challenge unusual, one warning per line: the challenge card
/// and Activity's rows show the same. The game-over card also names an
/// automatic handicap, which it counts as unusual.
struct ChallengeWarningLines: View {
    let challenge: any OGSChallenge
    var namesAutomaticHandicap = false

    var body: some View {
        if challenge.useCustomKomi, let komi = challenge.game.komi {
            Label("Custom komi: \(komi, specifier: "%.1f")", systemImage: "exclamationmark.triangle.fill")
        }
        if challenge.hasHandicap {
            Label("Has handicap: \(challenge.game.handicap)", systemImage: "exclamationmark.triangle.fill")
        }
        if namesAutomaticHandicap, challenge.hasAutomaticHandicap {
            // "Handicap: Auto", as the challenge card's details say it.
            Label(challenge.handicapTerm.text,
                  systemImage: "exclamationmark.triangle.fill")
        }
        if challenge.game.timeControl.system.isUnusual {
            Label("Unusual time settings", systemImage: "exclamationmark.triangle.fill")
        }
        if challenge.unusualBoardSize {
            Label("Unusual board size: \(challenge.game.width)×\(challenge.game.height)", systemImage: "exclamationmark.triangle.fill")
        }
    }
}

#if DEBUG
private func challengePreview(
    challenge: any OGSChallenge,
    ogs: OGSService,
    cellBackground: Color = Color(UIColor.systemBackground)
) -> some View {
    VStack {
        ChallengeCell(challenge: challenge)
            .padding()
            .background(cellBackground.shadow(radius: 2))
    }
    .padding()
    .environmentObject(ogs)
    .environmentObject(NavigationService())
}

private func directChallengeWithoutRemoteAvatars(
    _ source: OGSDirectChallenge
) -> OGSDirectChallenge {
    var challenge = source
    if var challenger = challenge.challenger {
        challenger.icon = nil
        challenger.iconUrl = nil
        challenge.challenger = challenger
    }
    if var challenged = challenge.challenged {
        challenged.icon = nil
        challenged.iconUrl = nil
        challenge.challenged = challenged
    }
    return challenge
}

#Preview("Rengo", traits: .fixedLayout(width: 320, height: 600)) {
    challengePreview(
        challenge: OGSChallengeSampleData.sampleRengoChallenge,
        ogs: OGSService.previewInstance(
            user: OGSUser(
                username: "honganhkhoa", id: 1526
            ),
            cachedUsers: [
                OGSUser(
                    username: "hakhoa2", id: 1767
                ),
                OGSUser(
                    username: "hakhoa4", id: 1769
                ),
                OGSUser(
                    username: "honganhkhoa", id: 1526
                ),
            ]
        )
    )
}

#Preview("Open challenge", traits: .fixedLayout(width: 320, height: 600)) {
    challengePreview(
        challenge: OGSChallengeSampleData.sampleOpenChallenge,
        ogs: OGSService.previewInstance(
            user: OGSUser(username: "HongAnhKhoa", id: 314459)
        )
    )
}

#Preview("Direct challenge — Dark", traits: .fixedLayout(width: 320, height: 600)) {
    challengePreview(
        challenge: directChallengeWithoutRemoteAvatars(
            OGSChallengeSampleData.sampleChallenge
        ),
        ogs: OGSService.previewInstance(
            user: OGSUser(username: "HongAnhKhoa", id: 314459)
        ),
        cellBackground: Color(UIColor.systemGray5)
    )
    .background(Color(UIColor.systemBackground))
    .colorScheme(.dark)
}

#Preview("Challenge template", traits: .fixedLayout(width: 320, height: 600)) {
    challengePreview(
        challenge: OGSChallengeSampleData.sampleChallengeTemplate,
        ogs: OGSService.previewInstance(
            user: OGSUser(username: "HongAnhKhoa", id: 314459)
        )
    )
}
#endif
