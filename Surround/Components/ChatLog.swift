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
    let contentInsets: EdgeInsets
    let overflows: Bool

    init(_ geometry: ScrollGeometry) {
        containerSize = geometry.containerSize
        contentInsets = geometry.contentInsets
        overflows = geometry.contentSize.height
            > containerSize.height - contentInsets.top - contentInsets.bottom
    }
}

/// Inside the transcript, hands the scroll view around it to `placeKeeper`.
private struct ChatLogListFinder: UIViewRepresentable {
    let placeKeeper: ChatLogPlaceKeeper

    func makeUIView(context: Context) -> FinderView {
        FinderView(placeKeeper: placeKeeper)
    }

    func updateUIView(_ uiView: FinderView, context: Context) {}

    final class FinderView: UIView {
        private let placeKeeper: ChatLogPlaceKeeper

        init(placeKeeper: ChatLogPlaceKeeper) {
            self.placeKeeper = placeKeeper
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            accessibilityElementsHidden = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            placeKeeper.keepPlace(in: ancestor as? UIScrollView)
        }
    }
}

/// A message with its move divider. The transcript is built again with every
/// move, clock update and typed letter, and lays out all its rows, so a row
/// skips its part unless what it draws changed. Its actions are not compared:
/// those of an older pass still act on the same game.
private struct ChatLogRowView: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme

    let row: ChatLogRow
    let game: Game
    let isOwnMessage: Bool
    /// The sender's name reads this setting itself. It is here to draw the
    /// name again when the setting changes.
    let hidesRank: Bool
    let isMoveSelected: Bool
    let isLineSelected: Bool
    let selectMove: (Int) -> Void
    let selectLine: (OGSChatLine) -> Void
    /// From the transcript's environment: each pass of the game screen sets a
    /// new closure there, which would build every row that reads it again.
    let openProfile: ((OGSUser) -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.game === rhs.game
            && lhs.isOwnMessage == rhs.isOwnMessage
            && lhs.hidesRank == rhs.hidesRank
            && lhs.isMoveSelected == rhs.isMoveSelected
            && lhs.isLineSelected == rhs.isLineSelected
            && (lhs.openProfile == nil) == (rhs.openProfile == nil)
            && lhs.row.looksLike(rhs.row)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let moveNumber = row.moveDividerNumber {
                Button {
                    selectMove(moveNumber)
                } label: {
                    ZStack {
                        Divider()
                            .allowsHitTesting(false)
                        HStack {
                            Spacer()
                            Text("Move \(moveNumber)")
                                .font(.caption2)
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
                                            isMoveSelected ? Color.accentColor : .clear,
                                            lineWidth: 2
                                        )
                                }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isMoveSelected ? .isSelected : [])
                .accessibilityIdentifier(
                    SurroundUITestContract.AccessibilityID.gameChatMove(moveNumber)
                )
                Spacer().frame(height: 2)
            }
            ChatLine(
                chatLine: row.chatLine,
                showUsername: !row.shouldMerge,
                horizontalAlignment: isOwnMessage ? .trailing : .leading,
                isSelected: isLineSelected,
                accessibilityIdentifier: SurroundUITestContract
                    .AccessibilityID.gameChatLine(row.chatLine.id),
                select: {
                    selectLine(row.chatLine)
                },
                openProfile: openProfile.map { action in
                    { action(row.chatLine.user) }
                }
            )
            Spacer().frame(height: 2)
        }
    }
}

struct ChatLog: View {
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    @Setting(.hidesRank) private var hidesRank: Bool
    @ObservedObject var game: Game
    @ObservedObject var session: ChatSessionState
    @EnvironmentObject var ogs: OGSService
    var selection: Binding<ChatLogSelection?> = .constant(nil)
    var selectedChannel: Binding<OGSChatSendChannel> = .constant(.main)
    var variationShareDraft: Binding<VariationShareDraft?> = .constant(nil)
    var showsComposer = true
    var onInteraction: () -> Void = {}
    var onVariationShared: () -> Void = {}
    var onCancelVariationSharing: () -> Void = {}
    
    @State private var isVisible = false
    @State private var visibleLineIDs: Set<OGSChatLine.ID> = []
    @State private var followsLatestMessages = true
    @State private var scrollPosition = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var scrollPhase: ScrollPhase = .idle
    @State private var transcriptOverflows = false
    @State private var window = ChatLogWindow()
    @State private var placeKeeper = ChatLogPlaceKeeper()
    /// The reader's line belongs at the top of the list. It goes back there
    /// whenever the list or its lines change, until the reader scrolls.
    @State private var pinsReadingAnchor = false

    /// The line the reader was last at, away from the latest message.
    private var readingAnchor: OGSChatLine.ID? {
        session.isAtEndOfChat ? nil : session.scrollAnchor
    }

    private var firstVisibleLineID: OGSChatLine.ID? {
        game.chatLog.first { visibleLineIDs.contains($0.id) }?.id
    }

    private static func isUserScrolling(_ phase: ScrollPhase) -> Bool {
        phase == .interacting || phase == .decelerating
    }

    /// Earlier lines join while the reader is this near to the first one laid
    /// out, so that they are there before a swipe gets to them.
    private static let earlierLinesDistance: CGFloat = 1500

    private func setFollowsLatestMessages(_ follows: Bool) {
        if followsLatestMessages != follows { followsLatestMessages = follows }
        if !follows && (window.firstLineID == nil || window.holdsAroundTheReadersLine) {
            window.hold(in: game.visibleChatLog, anchor: readingAnchor)
        }
    }

    /// Asked of the list itself: SwiftUI's geometry can be a step behind it.
    private func rememberUserPositionWhereTheListIs() {
        guard isVisible, let end = placeKeeper.listEnd else { return }
        rememberUserPosition(atEnd: end.isReached)
    }

    private func rememberUserPosition(atEnd: Bool) {
        // The list is the reader's now, as after a touch: where Chat sent it
        // is behind it, and the reader's next move counts at once.
        placeKeeper.listHasSettled()
        pinsReadingAnchor = false
        setFollowsLatestMessages(atEnd)
        session.recordScrollPosition(
            atEnd: atEnd, anchor: firstVisibleLineID, userInitiated: true
        )
        if atEnd { game.markAllChatAsRead() }
    }

    /// Whether the reader moved the list.
    private func isReadersMove(_ move: ChatLogPlaceKeeper.Move) -> Bool {
        move.end.isReadersMove(
            from: move.old, interacting: move.isInteracting, settling: placeKeeper.isSettling,
            followsNewLines: followsLatestMessages && placeKeeper.settlesForNewLines
        )
    }

    /// The list moved, or a size that says where its end is changed. Where
    /// the reader leaves it, Chat follows the latest message or not, also
    /// after a move it took for another's.
    private func listMoved(_ move: ChatLogPlaceKeeper.Move) {
        guard isVisible else { return }
        let isReached = move.end.isReached, wasReached = move.old?.isReached
        if isReadersMove(move) {
            if isReached != wasReached || isReached != followsLatestMessages {
                rememberUserPosition(atEnd: isReached)
            }
        } else if isReached && wasReached == false {
            if followsLatestMessages {
                game.markAllChatAsRead()
            } else {
                // The list grew, as the keyboard went away, and the reader's
                // line came down with the end of the chat.
                pinsReadingAnchor = true
            }
        }
    }

    /// Another line is the first on screen, away from the latest message. The
    /// reader went there, or a change of the list or its lines did it. While
    /// the list settles, the reader's line goes back to the top. Later it only
    /// gives way once it is off screen, as with a page that VoiceOver scrolls.
    private func firstVisibleLineChanged(whileSettling wasSettling: Bool) {
        guard isVisible, !followsLatestMessages, scrollPhase != .tracking,
              let firstVisibleLineID, firstVisibleLineID != readingAnchor else { return }
        if let readingAnchor, pinsReadingAnchor, wasSettling || placeKeeper.isSettling {
            scrollToReadingAnchor(readingAnchor)
        } else if !pinsReadingAnchor || !visibleLineIDs.contains(where: { $0 == readingAnchor }) {
            rememberUserPosition(atEnd: false)
        }
    }

    private func scrollToLatestMessageIfFollowing(forNewLines: Bool = false) {
        guard isVisible, followsLatestMessages, session.isAtEndOfChat,
              scrollPhase != .tracking, scrollPhase != .interacting else { return }
        // A swipe that runs out at the end is over.
        scrollPhase = .idle
        placeKeeper.listWillSettle(forNewLines: forNewLines, then: addEarlierLinesIfNear)
        if transcriptOverflows, let latestMessageID = game.visibleChatLog.last?.id {
            // A repeated edge request can stay at the old end, so ask for
            // the last row itself.
            scrollPosition.scrollTo(id: latestMessageID, anchor: .bottom)
        } else {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }

    /// Brings the reader's line to the top of the list, and back there with
    /// every change that follows until the reader scrolls. One time is not
    /// enough: an iPhone's list is taller for a moment as it turns upright,
    /// which near the end leaves the line short of the top.
    private func placeReadingAnchor() {
        guard isVisible, !followsLatestMessages, let readingAnchor,
              !Self.isUserScrolling(scrollPhase) else { return }
        pinsReadingAnchor = true
        // A finger rests on the list: once it is lifted.
        guard scrollPhase != .tracking else { return }
        placeKeeper.listWillSettle(then: addEarlierLinesIfNear)
        scrollToReadingAnchor(readingAnchor)
    }

    /// Sends the list to the reader's line, or while a reconnect has yet to
    /// bring that line back, to the end of the chat. On iOS 18 a request for
    /// the line the position holds already, as it does after the reader's own
    /// scroll, changes nothing: a line asked for before it was back would
    /// never be scrolled to.
    private func scrollToReadingAnchor(_ readingAnchor: OGSChatLine.ID) {
        if game.visibleChatLog.contains(where: { $0.id == readingAnchor }) {
            scrollPosition.scrollTo(id: readingAnchor, anchor: .top)
        } else {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }

    private func addEarlierLinesIfNear() {
        if placeKeeper.isNearTop(within: Self.earlierLinesDistance) { addEarlierLines() }
    }

    private func addEarlierLines() {
        // Sent to a line, SwiftUI can go to where it was before others joined
        // above it. So they wait until the list is there.
        guard !placeKeeper.isSettling else { return }
        // A reconnect empties the chat and replays it. The lines the reader
        // had come back by themselves, so the window stays as it was.
        let isReplaying = [window.firstLineID, readingAnchor].contains { id in
            id != nil && !game.chatLog.contains { $0.id == id }
        }
        guard !isReplaying || Self.isUserScrolling(scrollPhase) else { return }
        if window.addEarlierLines(in: game.visibleChatLog, anchor: readingAnchor) {
            placeKeeper.earlierLinesWillJoin()
        }
    }

    private func clearSelection() {
        selection.wrappedValue = nil
    }

    /// The chat's lines changed, or those a block hides. The model publishes
    /// both before it stores them.
    private func transcriptChanged(_ chatLog: [OGSChatLine], hidingPlayers hiddenPlayerIDs: Set<Int>) {
        let shown = Game.chatLines(chatLog, hidingPlayers: hiddenPlayerIDs)
        if !selectionStillExists(in: shown) { clearSelection() }
        leaveHiddenLines(of: chatLog, hidingPlayers: hiddenPlayerIDs)
        if followsLatestMessages {
            if scrollPhase == .idle { window.follow(in: shown) }
            // The new row joins the layout after this model emission.
            DispatchQueue.main.async {
                scrollToLatestMessageIfFollowing(forNewLines: true)
                if isVisible && session.isAtEndOfChat {
                    game.markAllChatAsRead()
                }
            }
        } else if let readingAnchor {
            // A reconnect takes all lines away and brings them back one by
            // one. The window waits for the reader's, which is in its place
            // once enough others follow it.
            window.keep(readingAnchor, in: shown)
            let isGone = !shown.contains { $0.id == readingAnchor }
            let isOnItsWay = pinsReadingAnchor && (placeKeeper.isSettling
                ? firstVisibleLineID != readingAnchor
                : !visibleLineIDs.contains(readingAnchor))
            if isGone || isOnItsWay { DispatchQueue.main.async(execute: placeReadingAnchor) }
        }
    }

    /// A block can hide the line the reader is at, or the first one laid out.
    /// The next line that shows takes its place.
    private func leaveHiddenLines(of chatLog: [OGSChatLine], hidingPlayers hiddenPlayerIDs: Set<Int>) {
        guard !hiddenPlayerIDs.isEmpty else { return }
        func shownLine(for id: OGSChatLine.ID) -> OGSChatLine.ID? {
            Game.shownChatLine(for: id, in: chatLog, hidingPlayers: hiddenPlayerIDs)?.id
        }
        if let first = window.firstLineID, let line = shownLine(for: first), line != first {
            window.begin(at: line)
        }
        if let readingAnchor, let line = shownLine(for: readingAnchor), line != readingAnchor {
            session.recordScrollPosition(atEnd: false, anchor: line, userInitiated: true)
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

    private var chatLines: some View {
        // A blocked player's lines are not among the visible ones, so they
        // take no row, no move divider and no part in merging their neighbors.
        let lines = game.visibleChatLog
        let start = window.start(in: lines, anchor: readingAnchor)
        let target = selection.wrappedValue?.target
        return ForEach(ChatLogRow.snapshot(of: lines, from: start), id: \.chatLine.id) { row in
            ChatLogRowView(
                row: row,
                game: game,
                isOwnMessage: ogs.user?.id == row.chatLine.user.id,
                hidesRank: hidesRank,
                isMoveSelected: target != nil && target == row.moveDividerNumber.map(ChatLogSelection.Target.move),
                isLineSelected: target == .chatLine(row.chatLine.id),
                selectMove: toggleMoveSelection,
                selectLine: toggleChatLineSelection,
                openProfile: openPlayerProfile
            )
            .equatable()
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
                    // Not lazy: a lazy stack estimates the height of rows it
                    // does not show. When an iPhone turned, the estimate went
                    // back and forth between two values and the list moved
                    // with it, other rows showed, and so on for ever: the
                    // app hung. `window` keeps the number of rows in check.
                    VStack(spacing: 0) {
                        chatLines
                        Color.clear.frame(height: 8)
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 10)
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
                    .background {
                        ChatLogListFinder(placeKeeper: placeKeeper)
                            .frame(width: 0, height: 0)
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
                    GameChatTranscriptLayout(geometry)
                } action: { oldLayout, layout in
                    guard layout.containerSize.height > 0 else { return }
                    if transcriptOverflows != layout.overflows { transcriptOverflows = layout.overflows }
                    // The keyboard and folds use the settled viewport. A resize
                    // never changes the user's reading intent. Appends follow
                    // through the chat log itself.
                    guard oldLayout.containerSize != layout.containerSize
                            || oldLayout.contentInsets != layout.contentInsets else { return }
                    placeKeeper.listWasResized()
                    let changesWidth = oldLayout.containerSize.width != layout.containerSize.width
                    // A swipe that runs out ends with a turn: from here on the
                    // lines move because of the turn.
                    if changesWidth && scrollPhase == .decelerating { scrollPhase = .idle }
                    scrollToLatestMessageIfFollowing()
                    // In another width lines wrap at other words, and the
                    // same offset shows other messages.
                    if pinsReadingAnchor || changesWidth { placeReadingAnchor() }
                }
                .onScrollGeometryChange(for: Int?.self) { geometry in
                    // In steps, to ask again as the reader goes on.
                    let distance = geometry.visibleRect.minY
                    guard geometry.containerSize.height > 0,
                          distance < Self.earlierLinesDistance else { return nil }
                    return Int((distance / 250).rounded(.down))
                } action: { _, step in
                    if step != nil { DispatchQueue.main.async { addEarlierLines() } }
                }
                .onChange(of: window.firstLineID) { _, _ in
                    // Each batch brings the next while the reader is near.
                    // Not in this update, where the list has yet to move on.
                    DispatchQueue.main.async(execute: addEarlierLinesIfNear)
                }
                .onReceive(placeKeeper.moves, perform: listMoved)
                .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.5) { ids in
                    guard isVisible else { return }
                    visibleLineIDs = Set(ids)
                    // Earlier lines are laid out, but the list has yet to
                    // move on by their height.
                    guard !placeKeeper.expectsEarlierLines else { return }
                    // Once the other changes of this update are known.
                    let wasSettling = placeKeeper.isSettling
                    DispatchQueue.main.async { firstVisibleLineChanged(whileSettling: wasSettling) }
                }
                .onScrollPhaseChange { _, newPhase in
                    guard isVisible else { return }
                    let oldPhase = scrollPhase
                    scrollPhase = newPhase
                    if Self.isUserScrolling(newPhase)
                        || (newPhase == .idle && Self.isUserScrolling(oldPhase)) {
                        placeKeeper.listHasSettled()
                        rememberUserPositionWhereTheListIs()
                    } else if newPhase == .idle && oldPhase == .tracking {
                        scrollToLatestMessageIfFollowing()
                        if pinsReadingAnchor { placeReadingAnchor() }
                    }
                }
                .coordinateSpace(name: "scrollView")
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier(
                    SurroundUITestContract.AccessibilityID.gameChatLog
                )
                .onAppear {
                    isVisible = true
                    placeKeeper.listAppears()
                    leaveHiddenLines(of: game.chatLog, hidingPlayers: game.chatHiddenPlayerIDs)
                    if let readingAnchor {
                        // A replay may have yet to bring the reader's line
                        // back: the window waits for it.
                        if followsLatestMessages { followsLatestMessages = false }
                        window.keep(readingAnchor, in: game.visibleChatLog)
                        placeReadingAnchor()
                    } else {
                        setFollowsLatestMessages(session.isAtEndOfChat)
                        scrollToLatestMessageIfFollowing()
                        game.markAllChatAsRead()
                    }
                }
                .onDisappear {
                    isVisible = false
                    scrollPhase = .idle
                    placeKeeper.listHasSettled()
                }
                .onChange(of: game.ID) { _, _ in
                    // The active-game picker retains this transcript view. Its
                    // local reading intent must reset with the owning session.
                    session.resetReadingPosition()
                    followsLatestMessages = true
                    scrollPhase = .idle
                    window = ChatLogWindow()
                    pinsReadingAnchor = false
                    visibleLineIDs = []
                    placeKeeper.listWillSettle(then: addEarlierLinesIfNear)
                    scrollPosition.scrollTo(edge: .bottom)
                    if isVisible { game.markAllChatAsRead() }
                }
                .onReceive(game.$chatHiddenPlayerIDs.dropFirst()) { hiddenPlayerIDs in
                    // A selected line can be one a new block hides. Lines a
                    // change to the list hides or brings back move the
                    // latest one, as a new line does, and the reader's.
                    transcriptChanged(game.chatLog, hidingPlayers: hiddenPlayerIDs)
                    DispatchQueue.main.async(execute: placeReadingAnchor)
                }
                .onReceive(game.$chatLog) { newChatLog in
                    transcriptChanged(newChatLog, hidingPlayers: game.chatHiddenPlayerIDs)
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
    @ScaledMetric(relativeTo: .body) private var sendIconSize: CGFloat = 30
    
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
                .padding(.horizontal, 10)
                .padding(.top, 10)
            }

            HStack {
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
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.bold())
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
                            .frame(width: 44, height: 44)
                    }
                    .disabled(!canSend)
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID.gameChatSend
                    )
                } else {
                    ProgressView()
                        .frame(width: 44, height: 44)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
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
