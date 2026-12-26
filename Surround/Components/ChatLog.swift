//
//  ChatLog.swift
//  Surround
//
//  Created by Anh Khoa Hong on 05/01/2021.
//

import SwiftUI
import Combine

struct VariationShareDraft {
    let focusRequestID = UUID()
    let gameID: GameID
    let variation: Variation
    var name: String

    init(
        gameID: GameID,
        variation: Variation,
        name: String = ""
    ) {
        self.gameID = gameID
        self.variation = variation
        self.name = name
        #if SURROUND_ANIMATION_DIAGNOSTICS
        SurroundAnimationDiagnostics.record(
            "draft.created", focusRequestID: focusRequestID
        )
        #endif
    }
}

struct ChatLogSelection: Hashable {
    enum Target: Hashable {
        case move(Int)
        case chatLine(OGSChatLine.ID)
    }

    let target: Target
    let preview: ChatLogSelectionPreview

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.target == rhs.target
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(target)
    }
}

struct ChatLogSelectionPreview {
    var position: BoardPosition?
    var variation: Variation?
    var coordinates: [[Int]] = []
}

private struct GameChatTranscriptLayout: Equatable {
    let containerSize: CGSize
    let contentSize: CGSize
    let contentInsets: EdgeInsets

    var overflows: Bool {
        contentSize.height > containerSize.height - contentInsets.top - contentInsets.bottom
    }
}

struct ChatLog: View {
    @ObservedObject var game: Game
    @ObservedObject var session: ChatSessionState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    @EnvironmentObject var ogs: OGSService
    var selection: Binding<ChatLogSelection?> = .constant(nil)
    var selectedChannel: Binding<OGSChatSendChannel> = .constant(.main)
    var variationShareDraft: Binding<VariationShareDraft?> = .constant(nil)
    var showsComposer = true
    var onInteraction: () -> Void = {}
    var onVariationShared: () -> Void = {}
    var onCancelVariationSharing: () -> Void = {}
    
    @State private var isVisible = false
    @State private var visibleScrollAnchor: String?
    @State private var followsLatestMessages = true
    @State private var scrollPosition = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var scrollPhase: ScrollPhase = .idle
    @State private var transcriptLayout: GameChatTranscriptLayout?

    private static func isUserScrolling(_ phase: ScrollPhase) -> Bool {
        phase == .interacting || phase == .decelerating
    }

    private func rememberUserPosition(in geometry: ScrollGeometry) {
        guard isVisible, geometry.containerSize.height > 0,
              geometry.contentSize.height > 0 else { return }
        let atEnd = geometry.visibleRect.maxY - geometry.contentInsets.bottom
            >= geometry.contentSize.height - 2
        if followsLatestMessages != atEnd { followsLatestMessages = atEnd }
        session.recordScrollPosition(
            atEnd: atEnd, anchor: visibleScrollAnchor, userInitiated: true
        )
        if atEnd { game.markAllChatAsRead() }
    }

    private func scrollToLatestMessageIfFollowing() {
        guard isVisible, followsLatestMessages, session.isAtEndOfChat,
              scrollPhase != .tracking, !Self.isUserScrolling(scrollPhase) else { return }
        if let layout = transcriptLayout, layout.overflows,
           let latestMessageID = game.visibleChatLog.last?.id {
            // Lazy rows can still have estimated heights during a keyboard
            // resize. Target the actual last row rather than an estimated
            // content offset, which can temporarily land beyond all content.
            scrollPosition.scrollTo(id: latestMessageID, anchor: .bottom)
        } else {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }

    private func clearSelection() {
        selection.wrappedValue = nil
    }

    /// The lines shown changed: `shown`, which the model publishes before
    /// it stores them.
    private func transcriptChanged(shown: [OGSChatLine]) {
        if !selectionStillExists(in: shown) { clearSelection() }
        if followsLatestMessages {
            // Lazy rows may join layout after this model emission.
            DispatchQueue.main.async {
                scrollToLatestMessageIfFollowing()
                if isVisible && session.isAtEndOfChat {
                    game.markAllChatAsRead()
                }
            }
        }
    }

    private func clearSelectionAndDismissInput() {
        clearSelection()
        session.dismissInput()
    }

    private func toggleMoveSelection(_ moveNumber: Int) {
        let target = ChatLogSelection.Target.move(moveNumber)
        guard selection.wrappedValue?.target != target else {
            clearSelection()
            return
        }

        selection.wrappedValue = ChatLogSelection(
            target: target,
            preview: ChatLogSelectionPreview(
                position: game.positionByLastMoveNumber[moveNumber]
            )
        )
    }

    private func toggleChatLineSelection(_ line: OGSChatLine) {
        let target = ChatLogSelection.Target.chatLine(line.id)
        guard selection.wrappedValue?.target != target else {
            clearSelection()
            return
        }

        var line = line
        selection.wrappedValue = ChatLogSelection(
            target: target,
            preview: ChatLogSelectionPreview(
                position: line.variation?.position,
                variation: line.variation,
                coordinates: line.coordinates
            )
        )
    }

    var chatLines: some View {
        // Lazy rows can outlive this version of the game's chat. Capture each
        // line and its neighboring-row metadata together before rendering.
        // A blocked player's lines are not among them, so they take no row,
        // no move divider and no part in merging their neighbors.
        let rows = ChatLogRow.snapshot(of: game.visibleChatLog)
        #if targetEnvironment(macCatalyst)
        let firstID = rows.first?.chatLine.id
        #endif
        return ForEach(rows, id: \.chatLine) { row in
            VStack(spacing: 0) {
                let chatLine = row.chatLine
                if let moveNumber = row.moveDividerNumber {
                    let moveTarget = ChatLogSelection.Target.move(
                        moveNumber
                    )
                    Button {
                        toggleMoveSelection(moveNumber)
                    } label: {
                        ZStack {
                            Divider()
                                .allowsHitTesting(false)
                            HStack {
                                Spacer()
                                Text("Move \(moveNumber)")
                                    .font(GameChatMetrics.captionFont)
                                    .padding(.leading, 5)
                                    .background {
                                        RoundedRectangle(cornerRadius: 4)
                                            .fill(
                                                Color(
                                                    colorScheme == .dark
                                                        ? UIColor.systemBackground
                                                        : UIColor.systemGray6
                                                )
                                            )
                                    }
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(
                                                selection.wrappedValue?.target
                                                    == moveTarget
                                                    ? Color.accentColor
                                                    : .clear,
                                                lineWidth: 2
                                            )
                                    }
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: GameChatMetrics.moveDividerHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(
                        selection.wrappedValue?.target == moveTarget
                            ? .isSelected
                            : []
                    )
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID.gameChatMove(
                            moveNumber
                        )
                    )
                    Spacer().frame(height: 2)
                }
                let lineTarget = ChatLogSelection.Target.chatLine(chatLine.id)
                ChatLine(
                    chatLine: chatLine,
                    showUsername: !row.shouldMerge,
                    horizontalAlignment: ogs.user?.id == chatLine.user.id
                        ? .trailing
                        : .leading,
                    isSelected: selection.wrappedValue?.target == lineTarget,
                    accessibilityIdentifier: SurroundUITestContract
                        .AccessibilityID.gameChatLine(chatLine.id),
                    select: {
                        toggleChatLineSelection(chatLine)
                    },
                    openProfile: openPlayerProfile.map { action in
                        { action(chatLine.user) }
                    }
                )
                #if targetEnvironment(macCatalyst)
                .padding(.top, GameChatMetrics.spaceBeforeMessage(row, firstID: firstID))
                #endif
                Spacer().frame(height: 2)
            }
            .id(row.chatLine.id)
        }
    }

    private func selectionStillExists(in chatLog: [OGSChatLine]) -> Bool {
        guard let target = selection.wrappedValue?.target else {
            return true
        }

        switch target {
        case .move(let moveNumber):
            return chatLog.contains { $0.moveNumber == moveNumber }
        case .chatLine(let id):
            return chatLog.contains { $0.id == id }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { scrollViewGeometry in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        chatLines
                        Color.clear.frame(height: 8)
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, GameChatMetrics.horizontalInset)
                    .padding(.top, 10)
                    // Fill the viewport so blank chat space keeps the same tap
                    // behavior as row gutters, while short transcripts stay at the bottom.
                    .frame(
                        maxWidth: .infinity,
                        minHeight: scrollViewGeometry.size.height,
                        alignment: .bottom
                    )
                    .background {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(perform: clearSelectionAndDismissInput)
                            .accessibilityHidden(true)
                    }
                }
                .scrollPosition($scrollPosition, anchor: followsLatestMessages ? .bottom : .top)
                .defaultScrollAnchor(
                    session.isAtEndOfChat ? .bottom : .top, for: .initialOffset
                )
                .defaultScrollAnchor(.bottom, for: .alignment)
                .defaultScrollAnchor(
                    followsLatestMessages ? .bottom : nil, for: .sizeChanges
                )
                .onScrollGeometryChange(for: GameChatTranscriptLayout.self) { geometry in
                    GameChatTranscriptLayout(
                        containerSize: geometry.containerSize,
                        contentSize: geometry.contentSize,
                        contentInsets: geometry.contentInsets
                    )
                } action: { oldLayout, layout in
                    guard layout.containerSize.height > 0,
                          layout.contentSize.height > 0 else { return }
                    transcriptLayout = layout
                    // The keyboard and folds use the settled viewport. A resize
                    // never changes the user's reading intent. Appends follow
                    // through the chat log itself: a content size change alone
                    // can come from this scroll realizing lazy rows of another
                    // estimated height, and answering it would never settle.
                    guard oldLayout.containerSize != layout.containerSize
                            || oldLayout.contentInsets != layout.contentInsets else { return }
                    scrollToLatestMessageIfFollowing()
                }
                .onScrollGeometryChange(for: Bool?.self) { geometry in
                    guard geometry.containerSize.height > 0,
                          geometry.contentSize.height > 0 else { return nil }
                    return geometry.visibleRect.maxY - geometry.contentInsets.bottom
                        >= geometry.contentSize.height - 2
                } action: { _, atEnd in
                    guard isVisible, let atEnd else { return }
                    let userInitiated = Self.isUserScrolling(scrollPhase)
                    session.recordScrollPosition(
                        atEnd: atEnd, anchor: visibleScrollAnchor,
                        userInitiated: userInitiated
                    )
                    if userInitiated && followsLatestMessages != atEnd {
                        followsLatestMessages = atEnd
                    }
                    if atEnd && followsLatestMessages { game.markAllChatAsRead() }
                }
                .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.5) { ids in
                    guard isVisible, Self.isUserScrolling(scrollPhase) else { return }
                    let visibleIDs = Set(ids)
                    visibleScrollAnchor = game.chatLog.first {
                        visibleIDs.contains($0.id)
                    }?.id
                    session.recordScrollPosition(
                        atEnd: followsLatestMessages, anchor: visibleScrollAnchor,
                        userInitiated: true
                    )
                }
                .onScrollPhaseChange { oldPhase, newPhase, context in
                    guard isVisible else { return }
                    scrollPhase = newPhase
                    if Self.isUserScrolling(newPhase)
                        || (newPhase == .idle && Self.isUserScrolling(oldPhase)) {
                        rememberUserPosition(in: context.geometry)
                    } else if newPhase == .idle && oldPhase == .tracking {
                        scrollToLatestMessageIfFollowing()
                    }
                }
                .coordinateSpace(name: "scrollView")
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier(
                    SurroundUITestContract.AccessibilityID.gameChatLog
                )
                .onAppear {
                    isVisible = true
                    followsLatestMessages = session.isAtEndOfChat
                    if let anchor = session.scrollAnchor, !session.isAtEndOfChat {
                        scrollPosition.scrollTo(id: anchor, anchor: .top)
                    } else {
                        scrollToLatestMessageIfFollowing()
                        game.markAllChatAsRead()
                    }
                }
                .onDisappear {
                    isVisible = false
                    scrollPhase = .idle
                }
                .onChange(of: game.ID) { _, _ in
                    // The active-game picker retains this transcript view. Its
                    // local reading intent must reset with the owning session.
                    session.resetReadingPosition()
                    followsLatestMessages = true
                    visibleScrollAnchor = nil
                    scrollPosition.scrollTo(edge: .bottom)
                    if isVisible { game.markAllChatAsRead() }
                }
                .onReceive(game.$chatHiddenPlayerIDs.dropFirst()) { hiddenPlayerIDs in
                    // A selected line can be one a new block hides. Lines a
                    // change to the list hides or brings back move the
                    // latest one, as a new line does.
                    transcriptChanged(shown: Game.chatLines(game.chatLog, hidingPlayers: hiddenPlayerIDs))
                }
                .onReceive(game.$chatLog) { newChatLog in
                    transcriptChanged(shown: Game.chatLines(newChatLog, hidingPlayers: game.chatHiddenPlayerIDs))
                }
            }
            if showsComposer && ogs.user != nil {
                Divider()
                NewChatInput(
                    game: game,
                    session: session,
                    selectedChannel: selectedChannel,
                    variationShareDraft: variationShareDraft,
                    onInteraction: onInteraction,
                    onVariationShared: onVariationShared,
                    onCancelVariationSharing: onCancelVariationSharing
                )
                    .id(session.composerPresentationID)
            }
        }
        .background { ChristmasKeepsakesSurfaceLighting() }
        .background(GameDetailAppearance.panel)
        .onChange(of: game.ID) { _, _ in
            clearSelection()
        }
    }
}

private struct VariationSharePreviewRow: View {
    let variation: Variation
    let channel: OGSChatSendChannel
    let onCancel: () -> Void

    private var title: LocalizedStringResource {
        switch channel {
        case .main:
            return LocalizedStringResource(
                "Sharing variation",
                comment: "Title shown beside a draft variation preview while it is being prepared for public game chat."
            )
        case .malkovich, .personal:
            return LocalizedStringResource(
                "Recording variation",
                comment: "Title shown beside a draft variation preview while it is being prepared for Malkovich or personal chat, where it is recorded privately rather than shared publicly."
            )
        }
    }

    private var accessibilityValue: String {
        let moves = "\(variation.basePosition.lastMoveNumber):"
            + variation.moves.map { $0.toOGSString() }.joined(separator: "-")
        let marks = variation.markups.ogsMarks(
            boardWidth: variation.position.width,
            boardHeight: variation.position.height
        ).sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ",")
        return marks.isEmpty ? moves : "\(moves)|marks:\(marks)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            BoardView(
                boardPosition: variation.position,
                variation: variation,
                markups: .constant(variation.markups)
            )
            .frame(width: 120, height: 120)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID
                    .gameVariationSharePreview
            )
            .accessibilityValue(
                Text(verbatim: accessibilityValue),
                isEnabled: SurroundUITestContract.isEnabled
            )

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 8) {
                Text(title)
                    .font(Font.title2.bold())
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID
                            .gameVariationShareStatus
                    )
                Button("Cancel", action: onCancel)
                    .padding(10)
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID
                            .gameVariationShareCancel
                    )
            }
            .frame(height: 120, alignment: .top)
        }
    }
}

struct NewChatInput: View {
    var game: Game
    @ObservedObject var session: ChatSessionState
    @EnvironmentObject var ogs: OGSService
    @Environment(\.surroundTheme) private var theme
    var selectedChannel: Binding<OGSChatSendChannel> = .constant(.main)
    var variationShareDraft: Binding<VariationShareDraft?> = .constant(nil)
    var onInteraction: () -> Void = {}
    var onVariationShared: () -> Void = {}
    var onCancelVariationSharing: () -> Void = {}
    @ScaledMetric(relativeTo: .body) private var channelDividerHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var sendIconSize = GameChatMetrics.sendIconSize
    
    @FocusState private var isInputFocused: Bool
    @State private var composerID = UUID()
    @State private var isRestoringFocus = false
    /// An open from elsewhere put the failure's alert away. The failure
    /// stays, and the alert comes back the next time this input shows.
    @State private var failureAlertIsPutAway = false
    #if SURROUND_ANIMATION_DIAGNOSTICS
    @State private var animationObservationID = UUID()
    #endif

    private func focusInput() {
        let requestedRevision = session.focusRevision
        #if SURROUND_ANIMATION_DIAGNOSTICS
        let requestedFocusID = variationShareDraft.wrappedValue?.focusRequestID
        SurroundAnimationDiagnostics.record(
            "composer.focusQueued", ownerID: animationObservationID,
            focusRequestID: requestedFocusID,
            fields: ["alreadyFocused": String(isInputFocused)]
        )
        #endif
        DispatchQueue.main.async {
            guard session.shouldRestoreInputFocus(
                composerID: composerID, revision: requestedRevision
            ), !isInputFocused else { return }
            #if SURROUND_ANIMATION_DIAGNOSTICS
            SurroundAnimationDiagnostics.record(
                "composer.focusExecuting", ownerID: animationObservationID,
                focusRequestID: requestedFocusID,
                fields: [
                    "currentFocusRequest": variationShareDraft.wrappedValue?
                        .focusRequestID.uuidString ?? "none",
                    "alreadyFocused": String(isInputFocused),
                ]
            )
            #endif
            isRestoringFocus = true
            isInputFocused = true
        }
    }

    private func channelTitle(_ channel: OGSChatSendChannel) -> LocalizedStringResource {
        switch channel {
        case .main:
            return LocalizedStringResource("Chat")
        case .malkovich:
            return LocalizedStringResource(
                "Malkovich",
                comment: "Name of the game-chat channel whose messages are hidden from the opponent during the game"
            )
        case .personal:
            return LocalizedStringResource(
                "Personal",
                comment: "Name of the private game-chat channel visible only to the message author"
            )
        }
    }

    private var selectedChannelTitle: LocalizedStringResource {
        channelTitle(effectiveChannel)
    }

    private var effectiveChannel: OGSChatSendChannel {
        selectedChannel.wrappedValue.resolved(isUserPlaying: game.isUserPlaying)
    }

    private var channelPlaceholder: LocalizedStringResource {
        if variationShareDraft.wrappedValue != nil {
            return LocalizedStringResource(
                "Variation name...",
                comment: "Single-line game-chat composer placeholder shown while naming an analyzed variation before sharing it; the field may be left blank for an automatic numeric name."
            )
        }

        switch effectiveChannel {
        case .main:
            return LocalizedStringResource("Say hi!")
        case .malkovich:
            return LocalizedStringResource(
                "Hidden from opponent during the game",
                comment: "Malkovich game-chat visibility; used as the message-field placeholder"
            )
        case .personal:
            return personalVisibilityDescription
        }
    }

    private var personalVisibilityDescription: LocalizedStringResource {
        LocalizedStringResource(
            "Visible only to you",
            comment: "Personal game-chat visibility; used as the channel subtitle, message-field placeholder, and accessibility value"
        )
    }

    private func channelMenuButton(
        _ channel: OGSChatSendChannel,
        title: LocalizedStringResource,
        subtitle: LocalizedStringResource
    ) -> some View {
        Button {
            guard session.isActiveComposer(composerID) else { return }
            onInteraction()
            selectedChannel.wrappedValue = channel
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: selectedChannel.wrappedValue == channel ? "checkmark.circle.fill" : "circle")
            }
            Text(subtitle)
        }
        .accessibilityAddTraits(
            selectedChannel.wrappedValue == channel ? .isSelected : []
        )
        .accessibilityIdentifier(channelAccessibilityIdentifier(channel))
    }

    private func channelAccessibilityIdentifier(
        _ channel: OGSChatSendChannel
    ) -> String {
        switch channel {
        case .main:
            return SurroundUITestContract.AccessibilityID.gameChatChannelMain
        case .malkovich:
            return SurroundUITestContract.AccessibilityID
                .gameChatChannelMalkovich
        case .personal:
            return SurroundUITestContract.AccessibilityID
                .gameChatChannelPersonal
        }
    }

    private var backgroundColor: AnyShapeStyle {
        switch effectiveChannel {
        case .main:
            return AnyShapeStyle(GameDetailAppearance.panel)
        case .malkovich:
            return AnyShapeStyle(Color(.systemGreen).opacity(0.2))
        case .personal:
            return AnyShapeStyle(Color(.systemBlue).opacity(0.2))
        }
    }

    private var inputText: Binding<String> {
        if variationShareDraft.wrappedValue != nil {
            return Binding(
                get: {
                    variationShareDraft.wrappedValue?.name ?? ""
                },
                set: { name in
                    guard session.isActiveComposer(composerID) else { return }
                    guard var draft = variationShareDraft.wrappedValue else {
                        return
                    }
                    draft.name = name
                    variationShareDraft.wrappedValue = draft
                    onInteraction()
                }
            )
        }
        // Capture this field's channel so a queued edit cannot migrate text
        // into a newly selected channel or another retained game presentation.
        let channel = effectiveChannel
        return Binding(
            get: { session.message(in: channel) },
            set: { message in
                guard session.isActiveComposer(composerID) else { return }
                session.setMessage(message, in: channel, from: composerID)
                onInteraction()
            }
        )
    }

    private var canSend: Bool {
        variationShareDraft.wrappedValue != nil
            || (!session.message(in: effectiveChannel).isEmpty && !session.isSending)
    }

    private func send() {
        // A removed field can deliver a queued submit after another game has
        // changed the route's channel. Never send its retained draft then.
        guard session.isActiveComposer(composerID) else { return }
        onInteraction()
        if let draft = variationShareDraft.wrappedValue {
            session.failure = nil
            do {
                try ogs.shareVariation(
                    draft.variation,
                    in: game,
                    channel: effectiveChannel,
                    name: draft.name
                )
                onVariationShared()
            } catch let error as OGSServiceError {
                switch error {
                case .invalidVariation:
                    session.failure = .invalidVariation
                    onVariationShared()
                case .variationSharingUnavailable:
                    session.failure = .variationUnavailable
                default:
                    session.failure = .variationRetryable
                }
            } catch {
                session.failure = .variationRetryable
            }
            return
        }

        session.sendMessage(in: effectiveChannel, from: composerID) { channel, message in
            ogs.sendChat(in: game, channel: channel, body: message)
                .zip(game.$chatLog.setFailureType(to: Error.self))
                .map { _ in () }
                .eraseToAnyPublisher()
        }
    }
    
    var body: some View {
        VStack(spacing: 0) {
            if let draft = variationShareDraft.wrappedValue {
                VariationSharePreviewRow(
                    variation: draft.variation,
                    channel: effectiveChannel,
                    onCancel: onCancelVariationSharing
                )
                .padding(.horizontal, GameChatMetrics.horizontalInset)
                .padding(.top, 10)
            }

            HStack(spacing: GameChatMetrics.composerSpacing) {
                if game.isUserPlaying {
                    Menu {
                        channelMenuButton(
                            .main,
                            title: channelTitle(.main),
                            subtitle: LocalizedStringResource(
                                "Visible to everyone",
                                comment: "Subtitle for the public game-chat channel"
                            )
                        )
                        channelMenuButton(
                            .malkovich,
                            title: channelTitle(.malkovich),
                            subtitle: LocalizedStringResource(
                                "Hidden from opponent, visible to spectators",
                                comment: "Malkovich game-chat visibility; used as the channel subtitle and accessibility value"
                            )
                        )
                        channelMenuButton(
                            .personal,
                            title: channelTitle(.personal),
                            subtitle: personalVisibilityDescription
                        )
                    } label: {
                        HStack(spacing: 4) {
                            Text(selectedChannelTitle)
                                .lineLimit(1)
                                .allowsTightening(true)
                                .minimumScaleFactor(0.8)
                            #if !targetEnvironment(macCatalyst)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.bold())
                            #endif
                        }
                    }
                    .layoutPriority(1)
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID
                            .gameChatChannelPicker
                    )
                    .accessibilityLabel(
                        Text(
                            "Chat channel",
                            comment: "Accessibility label for the menu that selects who can see a game-chat message"
                        )
                    )
                    .accessibilityValue(Text(selectedChannelTitle))
                    Divider()
                        .frame(height: channelDividerHeight)
                }
                TextField(text: inputText) {
                    EmptyView()
                }
                .focused($isInputFocused)
                .background(alignment: .leading) {
                    if inputText.wrappedValue.isEmpty {
                        Text(channelPlaceholder)
                            // System placeholder ink is too translucent on
                            // Paper Blossoms' cream and oxblood panels.
                            .foregroundStyle(theme == .paperBlossoms
                                ? theme.detailSecondaryForeground : Color(.placeholderText))
                            .lineLimit(1)
                            .allowsTightening(true)
                            .minimumScaleFactor(0.7)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(
                    Text(channelPlaceholder)
                )
                .accessibilityIdentifier(
                    SurroundUITestContract.AccessibilityID.gameChatInput
                )
                .layoutPriority(1)
                .submitLabel(.send)
                .onSubmit {
                    self.send()
                }
                if variationShareDraft.wrappedValue != nil
                    || !session.isSending {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: min(sendIconSize, 40)))
                            .frame(width: GameChatMetrics.sendTarget, height: GameChatMetrics.sendTarget)
                            #if targetEnvironment(macCatalyst)
                            .contentShape(Rectangle())
                            #endif
                    }
                    #if targetEnvironment(macCatalyst)
                    .buttonStyle(.borderless)
                    #endif
                    .disabled(!canSend)
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID.gameChatSend
                    )
                } else {
                    ProgressView()
                        .frame(width: GameChatMetrics.sendTarget, height: GameChatMetrics.sendTarget)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, GameChatMetrics.horizontalInset)
            #if targetEnvironment(macCatalyst)
            .frame(minHeight: GameChatMetrics.minimumComposerHeight)
            #endif
        }
        .background { ChristmasKeepsakesSurfaceLighting() }
        .background(backgroundColor)
        .onAppear {
            session.composerAppeared(
                id: composerID,
                shareFocusRequestID: variationShareDraft.wrappedValue?.focusRequestID
            )
            if session.wantsInputFocus {
                focusInput()
            } else {
                // A retained navigation destination may still hold its old
                // FocusState even though the game owner suspended input.
                isRestoringFocus = false
                isInputFocused = false
            }
        }
        .onDisappear {
            session.composerDisappeared(id: composerID)
        }
        .onChange(of: variationShareDraft.wrappedValue?.focusRequestID) {
            _, focusRequestID in
            #if SURROUND_ANIMATION_DIAGNOSTICS
            SurroundAnimationDiagnostics.record(
                "composer.draftChangeCallback", ownerID: animationObservationID,
                focusRequestID: focusRequestID
            )
            #endif
            session.requestShareFocus(focusRequestID)
            if session.wantsInputFocus {
                focusInput()
            }
        }
        .onChange(of: session.wantsInputFocus) { _, wantsFocus in
            if wantsFocus {
                focusInput()
            } else {
                isInputFocused = false
            }
        }
        .onChange(of: session.focusRestorationRevision) { _, _ in
            if session.wantsInputFocus { focusInput() }
        }
        .onChange(of: isInputFocused) { _, focused in
            if focused {
                guard session.isActiveComposer(composerID) else { return }
                session.recordInputFocus(true, composerID: composerID)
                if !isRestoringFocus {
                    onInteraction()
                }
                isRestoringFocus = false
            } else {
                // A window transition can resign and restore the same native
                // field. Do not queue that transient loss as a user dismissal.
                guard !session.preservesInputFocusDuringWindowTransition(
                    composerID: composerID
                ) else { return }
                // Focus can fall before onDisappear during layout replacement.
                // Record a user dismissal only if this composer remains active.
                let revision = session.focusRevision
                DispatchQueue.main.async {
                    guard !isInputFocused else { return }
                    session.recordInputFocus(
                        false, composerID: composerID,
                        expectedRevision: revision
                    )
                }
            }
        }
        #if SURROUND_ANIMATION_DIAGNOSTICS
        .surroundAnimationObservation(
            "composer", ownerID: animationObservationID,
            focusRequestID: variationShareDraft.wrappedValue?.focusRequestID
        )
        .surroundAnimationState(
            "composer.focusState", value: String(isInputFocused),
            ownerID: animationObservationID,
            focusRequestID: variationShareDraft.wrappedValue?.focusRequestID
        )
        #endif
        .alert(
            Text(session.failure?.title ?? LocalizedStringResource("Couldn’t send message")),
            isPresented: Binding(
                get: { session.failure != nil && !failureAlertIsPutAway },
                // Adaptive replacement can dismiss the old alert presenter.
                // Only acknowledging the error discards the retained failure.
                set: { _ in }
            ),
            presenting: session.failure
        ) { failure in
            Button("OK") {
                if session.failure == failure {
                    session.failure = nil
                }
            }
        } message: {
            Text($0.message)
        }
        // An open that leaves this game closes the alert without
        // acknowledging the error, which the session keeps.
        .reportsScreenDialog(isPresented: session.failure != nil && !failureAlertIsPutAway) {
            failureAlertIsPutAway = true
        }
        .onAppear { failureAlertIsPutAway = false }
        .onChange(of: session.failure) { _, _ in failureAlertIsPutAway = false }
    }
}

#if DEBUG
#Preview("New message input", traits: .fixedLayout(width: 350, height: 100)) {
    @Previewable @StateObject var session = ChatSessionState()
    @Previewable @State var selectedChannel = OGSChatSendChannel.main
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "artem92", id: 655950)
    )
    let game = TestData.EuropeanChampionshipWithChat
    game.ogs = ogs
    return NewChatInput(game: game, session: session, selectedChannel: $selectedChannel)
        .environmentObject(ogs)
}

#Preview("New Malkovich message input", traits: .fixedLayout(width: 350, height: 100)) {
    @Previewable @StateObject var session = ChatSessionState()
    @Previewable @State var selectedChannel = OGSChatSendChannel.malkovich
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "artem92", id: 655950)
    )
    let game = TestData.EuropeanChampionshipWithChat
    game.ogs = ogs
    return NewChatInput(game: game, session: session, selectedChannel: $selectedChannel)
        .environmentObject(ogs)
}

#Preview("New personal message input", traits: .fixedLayout(width: 350, height: 100)) {
    @Previewable @StateObject var session = ChatSessionState()
    @Previewable @State var selectedChannel = OGSChatSendChannel.personal
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "artem92", id: 655950)
    )
    let game = TestData.EuropeanChampionshipWithChat
    game.ogs = ogs
    return NewChatInput(game: game, session: session, selectedChannel: $selectedChannel)
        .environmentObject(ogs)
}

#Preview("New personal message input — Accessibility", traits: .fixedLayout(width: 350, height: 140)) {
    @Previewable @StateObject var session = ChatSessionState()
    @Previewable @State var selectedChannel = OGSChatSendChannel.personal
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "artem92", id: 655950)
    )
    let game = TestData.EuropeanChampionshipWithChat
    game.ogs = ogs
    return NewChatInput(game: game, session: session, selectedChannel: $selectedChannel)
        .environmentObject(ogs)
        .environment(\.dynamicTypeSize, .accessibility3)
}

#Preview("Variation name input", traits: .fixedLayout(width: 350, height: 180)) {
    @Previewable @StateObject var session = ChatSessionState()
    @Previewable @State var selectedChannel = OGSChatSendChannel.main
    @Previewable @State var variationShareDraft: VariationShareDraft? = {
        let game = TestData.EuropeanChampionshipWithChat
        return VariationShareDraft(
            gameID: game.ID,
            variation: Variation(
                position: game.currentPosition,
                basePosition: game.initialPosition
            )
        )
    }()
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "artem92", id: 655950)
    )
    let game = TestData.EuropeanChampionshipWithChat
    game.ogs = ogs
    return NewChatInput(
        game: game,
        session: session,
        selectedChannel: $selectedChannel,
        variationShareDraft: $variationShareDraft,
        onCancelVariationSharing: {
            variationShareDraft = nil
        }
    )
    .environmentObject(ogs)
}

#Preview("Variation name input — Accessibility", traits: .fixedLayout(width: 350, height: 240)) {
    @Previewable @StateObject var session = ChatSessionState()
    @Previewable @State var selectedChannel = OGSChatSendChannel.malkovich
    @Previewable @State var variationShareDraft: VariationShareDraft? = {
        let game = TestData.EuropeanChampionshipWithChat
        return VariationShareDraft(
            gameID: game.ID,
            variation: Variation(
                position: game.currentPosition,
                basePosition: game.initialPosition
            )
        )
    }()
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "artem92", id: 655950)
    )
    let game = TestData.EuropeanChampionshipWithChat
    game.ogs = ogs
    return NewChatInput(
        game: game,
        session: session,
        selectedChannel: $selectedChannel,
        variationShareDraft: $variationShareDraft,
        onCancelVariationSharing: {
            variationShareDraft = nil
        }
    )
    .environmentObject(ogs)
    .environment(\.dynamicTypeSize, .accessibility3)
}

#Preview("New spectator message input", traits: .fixedLayout(width: 350, height: 100)) {
    @Previewable @StateObject var session = ChatSessionState()
    @Previewable @State var selectedChannel = OGSChatSendChannel.main
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "spectator", id: -1)
    )
    let game = TestData.EuropeanChampionshipWithChat
    game.ogs = ogs
    return NewChatInput(game: game, session: session, selectedChannel: $selectedChannel)
        .environmentObject(ogs)
}

#Preview("Game chat", traits: .fixedLayout(width: 350, height: 400)) {
    @Previewable @StateObject var session = ChatSessionState()
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "artem92", id: 655950)
    )
    let game = TestData.EuropeanChampionshipWithChat
    game.ogs = ogs
    return ChatLog(game: game, session: session)
        .environmentObject(ogs)
}

#Preview("Game chat — Signed out", traits: .fixedLayout(width: 350, height: 400)) {
    @Previewable @StateObject var session = ChatSessionState()
    // `Game.ogs` is weak, so the preview keeps the game's service.
    @Previewable @StateObject var gameService = OGSService.previewInstance(
        user: OGSUser(username: "artem92", id: 655950)
    )
    let game = TestData.EuropeanChampionshipWithChat
    game.ogs = gameService
    return ChatLog(game: game, session: session)
        .environmentObject(OGSService.previewInstance())
}
#endif
