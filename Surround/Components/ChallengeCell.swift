//
//  ChallengeCell.swift
//  Surround
//
//  Created by Anh Khoa Hong on 10/2/20.
//

import SwiftUI
import Combine

struct RengoPlayerCard: View {
    @EnvironmentObject var ogs: OGSService
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    var challenge: any OGSChallenge
    var player: OGSUser
    var color: StoneColor?
    @State var playerAsssignCancellable: AnyCancellable?
    @State private var draftAccessibilityID = UUID()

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

    private var avatar: some View {
        AsyncImage(url: player.iconURL(ofSize: 40)) { $0.resizable() } placeholder: { Color.gray }
            .frame(width: 40, height: 40)
    }
    
    func assignPlayer(to newColor: StoneColor?) {
        if let challenge = challenge as? OGSSeekgraphChallenge {
            playerAsssignCancellable = ogs.assignRengoTeam(challenge: challenge, player: player, color: newColor).sink(receiveCompletion: { completion in
                playerAsssignCancellable = nil
            }, receiveValue: {
                playerAsssignCancellable = nil
            })
        }
    }
    
    var body: some View {
        HStack(spacing: 1) {
            if canOpenProfile || canManageTeams {
                Menu {
                    if player.id > 0, let openPlayerProfile {
                        Button {
                            openPlayerProfile(player)
                        } label: {
                            Text("View Profile")
                            Text(verbatim: player.usernameAndRank)
                            Image(systemName: "person.crop.circle")
                        }
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileRengoEntry(challengeAccessibilityID, player.id))
                    } else {
                        Text(verbatim: player.usernameAndRank)
                    }
                    if canManageTeams {
                        Divider()
                        if color != .black {
                            Button(action: { assignPlayer(to: .black) }) {
                                Label("Move to Black team", systemImage: "arrow.up")
                            }
                        }
                        if color != .white {
                            if color == nil {
                                Button(action: { assignPlayer(to: .white) }) {
                                    Label("Move to White team", systemImage: "arrow.up")
                                }
                            } else {
                                Button(action: { assignPlayer(to: .white) }) {
                                    Label("Move to White team", systemImage: "arrow.down")
                                }
                            }
                        }
                        if color != nil {
                            Button(action: { assignPlayer(to: nil) }) {
                                Label("Unassign", systemImage: "arrow.down")
                            }
                        }
                    }
                } label: {
                    avatar
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: player.usernameAndRank))
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileRengoMenu(challengeAccessibilityID, player.id))
            } else {
                avatar
            }
            if playerAsssignCancellable == nil {
                if !Setting(.hidesRank).wrappedValue {
                    Text(verbatim: "[\(player.formattedRank)]")
                        .font(.caption).bold()
                        .foregroundColor(player.nameLabelColor)
                }
            } else {
                ProgressView()
            }
        }
    }
}

struct RengoPlayersDetail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var ogs: OGSService
    var challenge: OGSSeekgraphChallenge
    
    @Namespace var playerCards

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
                .foregroundColor(Color(.systemPurple))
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
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Stone(color: .black, shadowRadius: 2)
                            .frame(width: 15, height: 15)
                        HStack(spacing: 2) {
                            Text(verbatim: "\(blackTeam.count)×")
                            Image(systemName: "person.fill")
                        }
                        .font(.subheadline)
                        Spacer()
                    }
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            Spacer().frame(width: 0)
                            Rectangle().fill(.black).frame(width: 3, height: 40)
                            ForEach(blackTeam, id: \.self) { playerId in
                                if let player = ogs.cachedUsersById[playerId] {
                                    RengoPlayerCard(challenge: challenge, player: player, color: .black)
                                        .matchedGeometryEffect(id: player.id, in: playerCards)
                                }
                            }
                            Spacer()
                        }
                    }.padding(.trailing, -16)
                    HStack {
                        Stone(color: .white, shadowRadius: 2)
                            .frame(width: 15, height: 15)
                        HStack(spacing: 2) {
                            Text(verbatim: "\(whiteTeam.count)×")
                            Image(systemName: "person.fill")
                        }
                        .font(.subheadline)
                        Spacer()
                    }
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            Spacer().frame(width: 0)
                            Rectangle().fill(.white).border(.black, width: 0.5 ).frame(width: 3, height: 40)
                            ForEach(whiteTeam, id: \.self) { playerId in
                                if let player = ogs.cachedUsersById[playerId] {
                                    RengoPlayerCard(challenge: challenge, player: player, color: .white)
                                        .matchedGeometryEffect(id: player.id, in: playerCards)
                                }
                            }
                            Spacer()
                        }
                    }.padding(.trailing, -16)
                    if nominees.count > 0 || challenge.challenger?.id == userId {
                        HStack {
                            Stone(color: nil, shadowRadius: 2)
                                .frame(width: 15, height: 15)
                            HStack(spacing: 2) {
                                Text(verbatim: "\(nominees.count)×")
                                Image(systemName: "person.fill")
                            }
                            .font(.subheadline)
                            Spacer()
                        }
                        ScrollView(.horizontal) {
                            HStack(spacing: 5) {
                                Spacer().frame(width: 0)
                                Rectangle().fill(.gray).frame(width: 3, height: 40)
                                ForEach(nominees, id: \.self) { playerId in
                                    if let player = ogs.cachedUsersById[playerId] {
                                        RengoPlayerCard(challenge: challenge, player: player, color: nil)
                                            .matchedGeometryEffect(id: player.id, in: playerCards)
                                    }
                                }
                                Spacer()
                            }
                        }.padding(.trailing, -16)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut, value: challenge.game.rengoWhiteTeam)
                .animation(reduceMotion ? nil : .easeInOut, value: challenge.game.rengoBlackTeam)
                .animation(reduceMotion ? nil : .easeInOut, value: challenge.game.rengoNominees)
            }
        }
    }
}

struct RengoActions: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var challenge: OGSSeekgraphChallenge
    @EnvironmentObject var ogs: OGSService
    @State var ogsRequestCancellable: AnyCancellable?
    @EnvironmentObject var nav: NavigationService
    @Environment(\.openPlayerConversation) private var openPlayerConversation
    @Environment(\.activityCellActions) private var activityCellActions

    /// A request is in flight: the card's own (Join), or Activity's.
    private var isRequesting: Bool {
        (activityCellActions?.isPending ?? false) || ogsRequestCancellable != nil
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

    func joinRengoChallenge() {
        self.ogsRequestCancellable = ogs.joinRengoChallenge(challenge: challenge)
            .sink(receiveCompletion: { completion in
                self.ogsRequestCancellable = nil
            }, receiveValue: {
                self.ogsRequestCancellable = nil
            })
    }
    
    func leaveRengoChallenge() {
        self.ogsRequestCancellable = ogs.leaveRengoChallenge(challenge: challenge)
            .sink(receiveCompletion: {  completion in
                self.ogsRequestCancellable = nil
            }, receiveValue: {
                self.ogsRequestCancellable = nil
            })
    }
    
    func cancelRengoChallenge() {
        self.ogsRequestCancellable = ogs.withdrawOrDeclineChallenge(challenge: challenge)
            .zip(ogs.$hostingRengoChallengeById.setFailureType(to: Error.self))
            .sink(receiveCompletion: { completion in
                self.ogsRequestCancellable = nil
            }, receiveValue: { _ in})
    }
    
    func startRengoGame() {
        self.ogsRequestCancellable = ogs.startRengoGame(challenge: challenge)
            .zip(ogs.$hostingRengoChallengeById.setFailureType(to: Error.self))
            .sink(receiveCompletion: { completion in
                self.ogsRequestCancellable = nil
            }, receiveValue: { value in
                let newGameId = value.0
                self.ogsRequestCancellable?.cancel()
                self.ogsRequestCancellable = nil
                // A live game opens. A correspondence game leaves the user
                // where they are; the challenge goes with the next update.
                guard ActivityModel.isRealtime(
                    challenge.game.timeControl, width: challenge.game.width, height: challenge.game.height
                ) else { return }
                withAnimation(reduceMotion ? nil : .default) {
                    if let route = AppRoute(
                        rootView: .home,
                        ogsGameID: newGameId
                    ) {
                        nav.requestGameOpen(route, closesNewGame: challenge.challenged == nil)
                    }
                }
            })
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
                                .activityCardAction(activityCellActions, .withdraw)
                                Spacer()
                                Button(action: { start() }) {
                                    Text("Start").bold()
                                }
                                .disabled(!challenge.game.rengoReadyToStart)
                                .activityCardAction(activityCellActions, .start)
                            }
                        } else {
                            if participants.firstIndex(of: userId) == nil {
                                HStack {
                                    Spacer()
                                    Button(action: { joinRengoChallenge() }) {
                                        Text("Join", comment: "joinRengoChallenge").bold()
                                    }
                                }
                            } else {
                                Button(role: .destructive, action: { leave() }) {
                                    Text("Leave", comment: "leaveRengoChallenge").bold()
                                }
                                .activityCardAction(activityCellActions, .leave)
                            }
                        }
                    }
                    Spacer()
                }
                if userId == host.id {
                    Text("Tap on avatars to assign players into teams.")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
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
        }
    }
}

struct ChallengeCell<SettingActions: View>: View {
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

    @State var ogsRequestCancellable: AnyCancellable?
    @State private var draftAccessibilityID = UUID()

    /// A request is in flight: the cell's own, or Activity's.
    private var isRequesting: Bool {
        (activityCellActions?.isPending ?? false) || ogsRequestCancellable != nil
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
            .accessibilityValue(Text(verbatim: accessibilityValue ?? player.usernameAndRank))
            .accessibilityIdentifier(accessibilityIdentifier)
        } else {
            content()
        }
    }

    private func rulesAttributedLabel(for rulesName: String) -> AttributedString {
        var rulesLabel = AttributedString(String(localized: "Rules: "))
        rulesLabel.font = .subheadline.bold()

        var rulesNameLabel = AttributedString(rulesName)
        rulesNameLabel.font = .subheadline
        rulesLabel.append(rulesNameLabel)

        return rulesLabel
    }
        
    func withdrawOrDeclineChallenge(challenge: any OGSSubmittedChallenge) {
        self.ogsRequestCancellable = ogs.withdrawOrDeclineChallenge(challenge: challenge)
            .zip(ogs.$challengesSent.setFailureType(to: Error.self))
            .sink(receiveCompletion: { _ in
                self.ogsRequestCancellable = nil
            }, receiveValue: { _ in})
    }
    
    func acceptChallenge(challenge: any OGSSubmittedChallenge) {
        self.ogsRequestCancellable = ogs.acceptChallenge(challenge: challenge)
            .zip(ogs.$challengesReceived.setFailureType(to: Error.self))
            .sink(receiveCompletion: { completion in
                print(completion)
                self.ogsRequestCancellable = nil
            }, receiveValue: { value in
                let newGameId = value.0
                self.ogsRequestCancellable?.cancel()
                self.ogsRequestCancellable = nil
                // An open challenge's game opens, live or correspondence: the
                // user took it while looking for a game. Of a challenge sent
                // to the user, a live game opens, and a correspondence game
                // leaves the user where they are; its row goes when the
                // overview drops the challenge.
                guard challenge.challenged == nil || ActivityModel.isRealtime(
                    challenge.game.timeControl, width: challenge.game.width, height: challenge.game.height
                ) else { return }
                withAnimation(reduceMotion ? nil : .default) {
                    if let route = AppRoute(
                        rootView: .home,
                        ogsGameID: newGameId
                    ) {
                        nav.requestGameOpen(route, closesNewGame: challenge.challenged == nil)
                    }
                }
            })
    }
    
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
                                    Group {
                                        #if DEBUG && MAIN_APP
                                        if SurroundUITestContract.isCapturingAppStoreScreenshots {
                                            AppStoreScreenshotAvatar(player: challenger, size: 64)
                                        } else if let iconURL = challenger.iconURL(ofSize: 64) {
                                            AsyncImage(url: iconURL) { $0.resizable() } placeholder: { Color.gray }
                                        }
                                        #else
                                        if let iconURL = challenger.iconURL(ofSize: 64) {
                                            AsyncImage(url: iconURL) { $0.resizable() } placeholder: { Color.gray }
                                        }
                                        #endif
                                    }
                                        .frame(width: 64, height: 64)
                                        .background(Color.gray)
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
                                challenger.usernameAndRank,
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
                                    Text(verbatim: challenger.usernameAndRank)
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
                                    Button(action: { withdraw(challenge) }) {
                                        Text("Withdraw")
                                            .bold()
                                            .foregroundColor(.red)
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
                            Text(verbatim: challenged.usernameAndRank)
                            if challenged.id == ogs.user?.id {
                                if isRequesting {
                                    ProgressView()
                                        .activityCardPending(activityCellActions)
                                } else {
                                    HStack {
                                        Button(action: { reject(challenge) }) {
                                            Text("Reject")
                                                .bold()
                                                .foregroundColor(.red)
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
                                Group {
                                    #if DEBUG && MAIN_APP
                                    if SurroundUITestContract.isCapturingAppStoreScreenshots {
                                        AppStoreScreenshotAvatar(player: challenged, size: 64)
                                    } else if let iconURL = challenged.iconURL(ofSize: 64) {
                                        AsyncImage(url: iconURL) { $0.resizable() } placeholder: { Color.gray }
                                    }
                                    #else
                                    if let iconURL = challenged.iconURL(ofSize: 64) {
                                        AsyncImage(url: iconURL) { $0.resizable() } placeholder: { Color.gray }
                                    }
                                    #endif
                                }
                                    .frame(width: 64, height: 64)
                                    .background(Color.gray)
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
            Label{
                HStack {
                let rankStatus = game.ranked
                    ? String(localized: "Ranked", comment: "ChallengeCell rank status")
                    : String(localized: "Unranked", comment: "ChallengeCell rank status")
                Text(
                    String(
                        localized: "\(game.width)×\(game.height) \(rankStatus)",
                        comment: "ChallengeCell board size and rank status"
                    )
                )
                        .leadingAlignedInScrollView()
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                    Spacer()
                    Text("Handicap: ").bold()
                        .offset(x: 8)
                    if game.handicap == -1 {
                        Text("Auto")
                    } else {
                        Text(verbatim: "\(game.handicap)")
                    }
                }
            } icon: {
                Image(systemName: "squareshape.split.3x3")
            }
            Label {
                HStack {
                    let rulesLabel = rulesAttributedLabel(for: game.rules.fullName)
                    Text(rulesLabel)
                        .leadingAlignedInScrollView()
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                    if challenge.useCustomKomi {
                        Spacer()
                        Text("Komi: ").bold()
                            .offset(x: 8)
                        Text(verbatim: String(format: "%.1f", game.komi!))
                    }
                }
            } icon: {
                Image(systemName: "text.badge.checkmark")
            }
            let timeControl = game.timeControl
            Label {
                VStack(alignment: .leading) {
                    Text(verbatim: "\(timeControl.systemName): \(timeControl.shortDescription)")
                        .leadingAlignedInScrollView()
                    if (timeControl.pauseOnWeekends ?? false) && timeControl.speed == .correspondence {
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
                playerInfos
            }
            Divider()
            if challenge.isUnusual {
                HStack {
                    VStack(alignment: .leading) {
                        ChallengeWarningLines(challenge: challenge)
                        Spacer().frame(height: 10)
                    }
                    .font(Font.subheadline.bold())
                    .foregroundColor(Color(.systemOrange))
                    Spacer()
                }
            }
            gameDetails
        }
        .appReviewPresentationBlocked(ogsRequestCancellable != nil)
    }
}

/// What makes a challenge unusual, one warning per line: the challenge card
/// and Activity's rows show the same. The game-over card also names an
/// automatic handicap, which it counts as unusual.
struct ChallengeWarningLines: View {
    let challenge: any OGSChallenge
    var namesAutomaticHandicap = false

    var body: some View {
        if challenge.useCustomKomi {
            Label("Custom komi: \(challenge.game.komi!, specifier: "%.1f")", systemImage: "exclamationmark.triangle.fill")
        }
        if challenge.hasHandicap {
            Label("Has handicap: \(challenge.game.handicap)", systemImage: "exclamationmark.triangle.fill")
        }
        if namesAutomaticHandicap, challenge.hasAutomaticHandicap {
            // "Handicap: Auto", as the challenge card's details say it.
            Label(String(localized: "Handicap: ") + String(localized: "Auto"),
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
