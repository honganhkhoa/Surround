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
    let hidesRank: Bool
    /// The pointer callback captures the scene phase from its environment.
    /// Refresh it on reactivation even if the line itself has not changed.
    let isSceneActive: Bool
    let isMoveSelected: Bool
    let isLineSelected: Bool
    let selectMove: (Int) -> Void
    let selectLine: (OGSChatLine) -> Void
    let pointerChanged: (ChatLogSelection.Target, Bool) -> Void
    let openInAnalysis: ((OGSChatLine) -> Void)?
    /// From the transcript's environment: each pass of the game screen sets a
    /// new closure there, which would build every row that reads it again.
    let openProfile: ((OGSUser) -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.game === rhs.game
            && lhs.isOwnMessage == rhs.isOwnMessage
            && lhs.hidesRank == rhs.hidesRank
            && lhs.isSceneActive == rhs.isSceneActive
            && lhs.isMoveSelected == rhs.isMoveSelected
            && lhs.isLineSelected == rhs.isLineSelected
            && (lhs.openInAnalysis == nil) == (rhs.openInAnalysis == nil)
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
                                            isMoveSelected ? Color.accentColor : .clear,
                                            lineWidth: 2
                                        )
                                }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: GameChatMetrics.moveDividerHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .chatPointerPreview { pointerChanged(.move(moveNumber), $0) }
                .accessibilityAddTraits(isMoveSelected ? .isSelected : [])
                .accessibilityIdentifier(
                    SurroundUITestContract.AccessibilityID.gameChatMove(moveNumber)
                )
                Spacer().frame(height: 2)
            }
            ChatLine(
                chatLine: row.chatLine,
                hidesRank: hidesRank,
                showUsername: !row.shouldMerge,
                horizontalAlignment: isOwnMessage ? .trailing : .leading,
                isSelected: isLineSelected,
                accessibilityIdentifier: SurroundUITestContract
                    .AccessibilityID.gameChatLine(row.chatLine.id),
                select: {
                    selectLine(row.chatLine)
                },
                previewVariation: row.chatLine.variation == nil ? nil : { over in
                    pointerChanged(.chatLine(row.chatLine.id), over)
                },
                openProfile: openProfile.map { action in
                    { action(row.chatLine.user) }
                },
                openInAnalysis: openInAnalysis.map { action in
                    { action(row.chatLine) }
                }
            )
            Spacer().frame(height: 2)
        }
    }
}

struct ChatLog: View {
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @ObservedObject var game: Game
    @ObservedObject var session: ChatSessionState
    /// The page the list is on, to a chat that another page of its game can
    /// share.
    var page: UUID? = nil
    @EnvironmentObject var ogs: OGSService
    var selection: Binding<ChatLogSelection?> = .constant(nil)
    var pointerPreview: Binding<ChatLogSelection?> = .constant(nil)
    var selectedChannel: Binding<OGSChatSendChannel> = .constant(.main)
    var variationShareDraft: Binding<VariationShareDraft?> = .constant(nil)
    var showsComposer = true
    var onInteraction: () -> Void = {}
    var onVariationShared: () -> Void = {}
    var onCancelVariationSharing: () -> Void = {}
    var openInAnalysis: ((OGSChatLine) -> Void)?
    
    @State private var isVisible = false
    @State private var pointerTarget: ChatLogSelection.Target?
    @Environment(\.scenePhase) private var scenePhase
    @State private var visibleLineIDs: Set<OGSChatLine.ID> = []
    @State private var followsLatestMessages = true
    @State private var scrollPosition = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var scrollPhase: ScrollPhase = .idle
    @State private var transcriptOverflows = false
    /// The picker for active games can change the game in place. The window of
    /// the game before must not say which lines of this one are laid out.
    @State private var windowByGameID = [GameID: ChatLogWindow]()
    @State private var placeKeeper = ChatLogPlaceKeeper()
    /// The reader's line belongs at the top of the list. It goes back there
    /// whenever the list or its lines change, until the reader scrolls.
    @State private var pinsReadingAnchor = false

    private var window: ChatLogWindow {
        get { windowByGameID[game.ID] ?? ChatLogWindow() }
        nonmutating set { windowByGameID = [game.ID: newValue] }
    }

    /// Whether the list is on screen and its page has the chat. Under a sheet
    /// that shows the same game, other than in Zen, it has not: the place in
    /// the chat, and what is read of it, are then the other page's to say,
    /// whatever the keyboard or a turn does here.
    private var hasReader: Bool {
        isVisible && !session.isWithAnotherPage(than: page)
    }

    /// The line the reader was last at, away from the latest message.
    private var readingAnchor: ChatLogAnchor? {
        session.isAtEndOfChat ? nil : session.scrollAnchor
    }

    /// That line, or the one that stands in for it. Nil until one of them is
    /// there: a game opened again gets its chat line by line.
    private var readingLineID: OGSChatLine.ID? {
        guard let readingAnchor else { return nil }
        let lines = game.visibleChatLog
        return readingAnchor.index(in: lines).map { lines[$0].id }
    }

    private var firstVisibleLine: OGSChatLine? {
        game.visibleChatLog.first { visibleLineIDs.contains($0.id) }
    }

    private static func isUserScrolling(_ phase: ScrollPhase) -> Bool {
        phase == .interacting || phase == .decelerating
    }

    /// Earlier lines join while the reader is this near to the first one laid
    /// out, so that they are there before a swipe gets to them.
    private static let earlierLinesDistance: CGFloat = 1500

    private func setFollowsLatestMessages(_ follows: Bool) {
        if followsLatestMessages != follows { followsLatestMessages = follows }
        let lines = game.visibleChatLog
        if !follows && !window.isHeld(in: lines) { window.hold(in: lines, readingAnchor: readingAnchor) }
    }

    /// Asked of the list itself: SwiftUI's geometry can be a step behind it.
    private func rememberUserPositionWhereTheListIs() {
        guard hasReader, let end = placeKeeper.listEnd else { return }
        rememberUserPosition(atEnd: end.isReached)
    }

    private func rememberUserPosition(atEnd: Bool) {
        // The list is the reader's now, as after a touch: where Chat sent it
        // is behind it, and the reader's next move counts at once.
        placeKeeper.listHasSettled()
        pinsReadingAnchor = false
        setFollowsLatestMessages(atEnd)
        session.recordScrollPosition(
            // Among the hidden lines too, as a block can end.
            atEnd: atEnd, anchor: firstVisibleLine.map { ChatLogAnchor($0, in: game.chatLog) }, userInitiated: true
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
        guard hasReader else { return }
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
    /// gives way once it is off screen, as with a page that VoiceOver scrolls,
    /// and not before it is there.
    private func firstVisibleLineChanged(whileSettling wasSettling: Bool) {
        let readingLineID = readingLineID
        guard hasReader, !followsLatestMessages, scrollPhase != .tracking,
              let first = firstVisibleLine?.id, first != readingLineID else { return }
        if !pinsReadingAnchor || readingAnchor == nil {
            rememberUserPosition(atEnd: false)
        } else if wasSettling || placeKeeper.isSettling {
            scrollToReadingAnchor()
        } else if let readingLineID, !visibleLineIDs.contains(readingLineID) {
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
        guard isVisible, !followsLatestMessages, readingAnchor != nil,
              !Self.isUserScrolling(scrollPhase) else { return }
        pinsReadingAnchor = true
        // A finger rests on the list: once it is lifted.
        guard scrollPhase != .tracking else { return }
        placeKeeper.listWillSettle(then: addEarlierLinesIfNear)
        scrollToReadingAnchor()
    }

    /// Sends the list to the reader's line, or until that line is there, to
    /// the end of the chat. On iOS 18 a request for the line the position
    /// holds already, as it does after the reader's own scroll, changes
    /// nothing: a line asked for too early would never be scrolled to.
    private func scrollToReadingAnchor() {
        if let readingLineID {
            scrollPosition.scrollTo(id: readingLineID, anchor: .top)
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
        // The next near-top check can run before the last batch grows the
        // list. Let the list move by that batch's height before adding more.
        guard !placeKeeper.expectsEarlierLines else { return }
        // A chat that still loads brings the lines the reader had by itself,
        // so the window stays as it was.
        guard !window.isWaiting(in: game.visibleChatLog) else { return }
        if window.addEarlierLines(in: game.visibleChatLog, readingAnchor: readingAnchor) {
            placeKeeper.earlierLinesWillJoin()
        }
    }

    private func clearSelection() {
        selection.wrappedValue = nil
    }

    /// The lines that show changed from `old`: new ones came, a replay ended
    /// without some, or the players that a block hides are others.
    private func transcriptChanged(from old: [OGSChatLine]) {
        let shown = game.visibleChatLog
        if !selectionStillExists(in: shown) { clearSelection() }
        // As it is laid out, with the lines before the change.
        if let readingAnchor {
            window.keep(readingAnchor, in: old)
            // Not in a chat that still loads: the line can be hidden and
            // others that follow it on their way.
            if readingAnchor.index(in: old) != nil { followIfTheRestIsHidden() }
        }
        if followsLatestMessages {
            if scrollPhase == .idle { window.follow(in: shown) }
            // The new row joins the layout after this model emission.
            DispatchQueue.main.async {
                scrollToLatestMessageIfFollowing(forNewLines: true)
                if hasReader && session.isAtEndOfChat {
                    game.markAllChatAsRead()
                }
            }
        } else if let readingAnchor {
            // The reader's line is in its place once enough others follow it,
            // until more come before it. The list waits for it at its end.
            let isInPlace = readingLineID.map {
                placeKeeper.isSettling ? firstVisibleLine?.id == $0 : visibleLineIDs.contains($0)
            } ?? false
            if (pinsReadingAnchor && !isInPlace) || readingAnchor.isMoved(from: old, to: shown) {
                DispatchQueue.main.async(execute: placeReadingAnchor)
            }
        }
    }

    /// A block can hide the line the reader is at and all that follow it, as
    /// with many messages of one player. The chat then ends before them, and
    /// the reader is at its end.
    private func followIfTheRestIsHidden() {
        guard !session.isWithAnotherPage(than: page), let readingAnchor, readingLineID == nil,
              readingAnchor.index(in: game.chatLog) != nil else { return }
        window = ChatLogWindow()
        pinsReadingAnchor = false
        session.recordScrollPosition(atEnd: true, anchor: nil, userInitiated: true)
        setFollowsLatestMessages(true)
    }

    /// The page that had the chat has gone from over this list. The list goes
    /// to where the reader was there, unless it is there already or the reader
    /// moves it.
    private func readerCameBack() {
        guard isVisible, !Self.isUserScrolling(scrollPhase) else { return }
        let isThere = !followsLatestMessages && readingLineID != nil && firstVisibleLine?.id == readingLineID
        if !isThere { showReadersPlace() }
    }

    /// The list goes to where the reader is.
    private func showReadersPlace() {
        followIfTheRestIsHidden()
        if let readingAnchor {
            // The window waits for a line that is not there yet.
            if followsLatestMessages { followsLatestMessages = false }
            window.keep(readingAnchor, in: game.visibleChatLog)
            placeReadingAnchor()
        } else {
            setFollowsLatestMessages(session.isAtEndOfChat)
            scrollToLatestMessageIfFollowing()
            if hasReader { game.markAllChatAsRead() }
        }
        // Once more when they are laid out, as after new lines.
        transcriptChanged(from: game.visibleChatLog)
    }

    private func clearSelectionAndDismissInput() {
        clearSelection()
        session.dismissInput()
    }

    private func moveSelection(_ moveNumber: Int) -> ChatLogSelection {
        ChatLogSelection(
            target: .move(moveNumber),
            preview: ChatLogSelectionPreview(
                position: game.positionByLastMoveNumber[moveNumber]
            )
        )
    }

    private func toggleSelection(_ item: ChatLogSelection) {
        clearPointerPreview()
        guard selection.wrappedValue?.target != item.target else {
            clearSelection()
            return
        }
        selection.wrappedValue = item
    }

    private func lineSelection(_ line: OGSChatLine) -> ChatLogSelection {
        var line = line
        return ChatLogSelection(
            target: .chatLine(line.id),
            preview: ChatLogSelectionPreview(
                position: line.variation?.position,
                variation: line.variation,
                coordinates: line.coordinates
            )
        )
    }

    private func clearPointerPreview() {
        if pointerTarget != nil { pointerTarget = nil }
        if pointerPreview.wrappedValue != nil { pointerPreview.wrappedValue = nil }
    }

    private func pointerChanged(_ target: ChatLogSelection.Target, over: Bool) {
        if over {
            guard isVisible, scrollPhase == .idle, scenePhase == .active else { return }
            if pointerPreview.wrappedValue != nil { pointerPreview.wrappedValue = nil }
            pointerTarget = target
        } else if pointerTarget == target {
            clearPointerPreview()
        }
    }

    /// Wait for a pause before replacing the board. The task follows the
    /// target so a click, a scroll or moving to another row cancels it.
    private func previewAtPointer() async {
        guard let target = pointerTarget else { return }
        do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
        guard isVisible, scenePhase == .active, scrollPhase == .idle,
              pointerTarget == target, !Task.isCancelled else { return }
        let item: ChatLogSelection
        switch target {
        case .move(let number):
            item = moveSelection(number)
        case .chatLine(let id):
            guard let line = game.visibleChatLog.first(where: { $0.id == id }) else { return }
            item = lineSelection(line)
        }
        if item.preview.position != nil { pointerPreview.wrappedValue = item }
    }

    private var chatLines: some View {
        // A blocked player's lines are not among the visible ones, so they
        // take no row, no move divider and no part in merging their neighbors.
        let lines = game.visibleChatLog
        let start = window.start(in: lines, readingAnchor: readingAnchor)
        let target = selection.wrappedValue?.target
        #if targetEnvironment(macCatalyst)
        let firstID = lines.first?.id
        #endif
        return ForEach(ChatLogRow.snapshot(of: lines, from: start), id: \.chatLine.id) { row in
            ChatLogRowView(
                row: row,
                game: game,
                isOwnMessage: ogs.user?.id == row.chatLine.user.id,
                hidesRank: hidesRank,
                isSceneActive: scenePhase == .active,
                isMoveSelected: target != nil && target == row.moveDividerNumber.map(ChatLogSelection.Target.move),
                isLineSelected: target == .chatLine(row.chatLine.id),
                selectMove: { toggleSelection(moveSelection($0)) },
                selectLine: { toggleSelection(lineSelection($0)) },
                pointerChanged: pointerChanged,
                openInAnalysis: row.chatLine.variation == nil ? nil : openInAnalysis,
                openProfile: openPlayerProfile
            )
            .equatable()
            #if targetEnvironment(macCatalyst)
            .padding(.top, GameChatMetrics.spaceBeforeMessage(row, firstID: firstID))
            #endif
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
                .onChange(of: window) { _, _ in
                    // Each batch brings the next while the reader is near.
                    // Not in this update, where the list has yet to move on.
                    DispatchQueue.main.async(execute: addEarlierLinesIfNear)
                }
                .onReceive(placeKeeper.moves, perform: listMoved)
                .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.5) { ids in
                    guard isVisible, let lines = placeKeeper.linesOnScreen(reported: ids) else { return }
                    visibleLineIDs = lines
                    // Once the other changes of this update are known.
                    let wasSettling = placeKeeper.isSettling
                    DispatchQueue.main.async { firstVisibleLineChanged(whileSettling: wasSettling) }
                }
                .task(id: pointerTarget) { await previewAtPointer() }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { clearPointerPreview() }
                }
                .onScrollPhaseChange { _, newPhase in
                    guard isVisible else { return }
                    if newPhase != .idle { clearPointerPreview() }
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
                    showReadersPlace()
                }
                .onChange(of: session.isWithAnotherPage(than: page)) { _, isElsewhere in
                    if !isElsewhere { readerCameBack() }
                }
                .onDisappear {
                    isVisible = false
                    clearPointerPreview()
                    scrollPhase = .idle
                    placeKeeper.listHasSettled()
                }
                .onChange(of: game.ID) { _, _ in
                    clearPointerPreview()
                    // The active-game picker retains this transcript view. Its
                    // local reading intent must reset with the owning session.
                    session.resetReadingPosition()
                    followsLatestMessages = true
                    scrollPhase = .idle
                    pinsReadingAnchor = false
                    visibleLineIDs = []
                    placeKeeper.listWillSettle(then: addEarlierLinesIfNear)
                    scrollPosition.scrollTo(edge: .bottom)
                    if hasReader { game.markAllChatAsRead() }
                }
                .onChange(of: ObjectIdentifier(game)) { _, _ in
                    // Another object can also come for the same game, with
                    // other lines, or none yet. The reader's place goes with
                    // it, after all else that changes.
                    DispatchQueue.main.async {
                        pinsReadingAnchor = readingAnchor != nil
                        transcriptChanged(from: game.visibleChatLog)
                    }
                }
                .onReceive(game.visibleChatChanges, perform: transcriptChanged)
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
        .background {
            ChristmasKeepsakesSurfaceLighting()
            KoiPondSheen(shape: UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12))
        }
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
    /// The game's page that this field is on.
    var page: UUID? = nil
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

    private func channelVisibility(_ channel: OGSChatSendChannel) -> LocalizedStringResource {
        switch channel {
        case .main:
            return LocalizedStringResource(
                "Visible to everyone",
                comment: "Subtitle for the public game-chat channel"
            )
        case .malkovich:
            return LocalizedStringResource(
                "Hidden from opponent, visible to spectators",
                comment: "Malkovich game-chat visibility; used as the channel subtitle and accessibility value"
            )
        case .personal:
            return personalVisibilityDescription
        }
    }

    private func channelMenuButton(_ channel: OGSChatSendChannel) -> some View {
        Button {
            guard session.isActiveComposer(composerID) else { return }
            onInteraction()
            selectedChannel.wrappedValue = channel
        } label: {
            Label {
                Text(channelTitle(channel))
            } icon: {
                Image(systemName: selectedChannel.wrappedValue == channel ? "checkmark.circle.fill" : "circle")
            }
            Text(channelVisibility(channel))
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
            return AnyShapeStyle(theme.chatBubble(for: .malkovich))
        case .personal:
            return AnyShapeStyle(theme.chatBubble(for: .personal))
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

    private var sendLabel: Text {
        variationShareDraft.wrappedValue == nil ? Text("Send message") : Text("Share variation in chat")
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
                        channelMenuButton(.main)
                        channelMenuButton(.malkovich)
                        channelMenuButton(.personal)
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
                    // Keep the audience available after typing hides the placeholder.
                    .help(Text(channelVisibility(effectiveChannel)))
                    .accessibilityHint(Text(channelVisibility(effectiveChannel)))
                    Divider()
                        .frame(height: channelDividerHeight)
                }
                TextField(text: inputText) {
                    EmptyView()
                }
                .focused($isInputFocused)
                .accessibilityLabel(
                    Text(channelPlaceholder)
                )
                .accessibilityIdentifier(
                    SurroundUITestContract.AccessibilityID.gameChatInput
                )
                .background(alignment: .leading) {
                    if inputText.wrappedValue.isEmpty {
                        Text(channelPlaceholder)
                            .foregroundStyle(theme.chatPlaceholder)
                            .lineLimit(1)
                            .allowsTightening(true)
                            .minimumScaleFactor(0.7)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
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
                    .help(sendLabel)
                    #endif
                    .disabled(!canSend)
                    .accessibilityLabel(sendLabel)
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
        .background {
            ChristmasKeepsakesSurfaceLighting()
            KoiPondSheen(shape: UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
        }
        .background(backgroundColor)
        .onAppear {
            session.composerAppeared(
                id: composerID, on: page,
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
            session.composerDisappeared(id: composerID, on: page)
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
                get: { session.showsFailureAlert(composerID: composerID) },
                set: { isPresented in
                    if !isPresented { session.failureAlertClosed(composerID: composerID) }
                }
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
