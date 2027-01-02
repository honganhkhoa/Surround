import Combine
import SwiftUI
import UIKit

/// One game owns this state; adaptive chat views only present it.
final class ChatSessionState: ObservableObject {
    enum Failure: Hashable, Identifiable {
        case messageSend
        case invalidVariation
        case variationUnavailable
        case variationRetryable

        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .messageSend:
                return LocalizedStringResource("Couldn’t send message")
            case .invalidVariation, .variationUnavailable, .variationRetryable:
                return LocalizedStringResource(
                    "Couldn’t share variation",
                    comment: "Alert title shown when sending an analyzed variation to game chat fails."
                )
            }
        }

        var message: LocalizedStringResource {
            switch self {
            case .invalidVariation:
                return LocalizedStringResource(
                    "This variation is no longer available.",
                    comment: "Message shown when an analyzed variation can no longer be shared because its branch has changed or been removed."
                )
            case .variationUnavailable:
                return LocalizedStringResource(
                    "This variation cannot be shared right now.",
                    comment: "Message shown after a temporary connection or account-state problem prevents an analyzed variation from being shared."
                )
            case .messageSend, .variationRetryable:
                return LocalizedStringResource("Please try again.")
            }
        }
    }

    // Different retained routes can present the same game in different channels.
    // The route owns its selection; every draft operation names its channel.
    @Published private var draftsByChannel: [OGSChatSendChannel: String] = [:]
    var hasUnsentDraft: Bool { !draftsByChannel.isEmpty }

    func message(in channel: OGSChatSendChannel) -> String {
        draftsByChannel[channel] ?? ""
    }

    func setMessage(_ message: String, in channel: OGSChatSendChannel) {
        draftsByChannel[channel] = message.isEmpty ? nil : message
    }

    func setMessage(_ message: String, in channel: OGSChatSendChannel, from composerID: UUID) {
        guard isActiveComposer(composerID) else { return }
        setMessage(message, in: channel)
    }
    @Published private(set) var isSending = false
    @Published var failure: Failure? {
        didSet { isFailureTold = showsFailure }
    }
    @Published private(set) var wantsInputFocus = false
    @Published private(set) var focusRestorationRevision = 0
    @Published private(set) var composerPresentationID = UUID()
    var scrollAnchor: ChatLogAnchor?
    private(set) var isAtEndOfChat = true

    /// Layout changes can move the visible end without changing reading intent.
    /// Only a user scroll may enter history mode or resume following messages.
    func recordScrollPosition(atEnd: Bool, anchor: ChatLogAnchor?, userInitiated: Bool) {
        guard userInitiated else { return }
        isAtEndOfChat = atEnd
        if atEnd {
            scrollAnchor = nil
        } else if let anchor {
            scrollAnchor = anchor
        }
    }

    /// Switching games starts the transcript at its latest message.
    func resetReadingPosition() {
        scrollAnchor = nil
        isAtEndOfChat = true
    }

    private var sendCancellable: AnyCancellable?
    private var sendID: UUID?
    /// A game's page on screen that can show this chat, also while its Chat is
    /// closed. One without a name stands for any page until the first one says
    /// that it shows. Previews and most tests have only that one.
    private struct Page {
        let id: UUID?
        /// In a sheet or a popover, so over every tab's page.
        let isPresented: Bool
    }
    /// The pages on screen that can show this chat, in the order in which they
    /// came, a sheet's after every tab's. One game can be on two: in a sheet
    /// over its own page, and, for a moment, on a page that a link or a change
    /// of tabs leaves and on the one that shows the game next. The page that
    /// is left can go after the other has come. The last one has the chat: the
    /// field, its alert and the reader's place. It gives them back as it goes.
    private var pages = [Page(id: nil, isPresented: false)]
    private var isGamePresentationActive: Bool { !pages.isEmpty }
    /// Each page's field. A page that is hidden or covered can draw its next
    /// one while another page has the chat.
    private var composers: [UUID?: UUID] = [:]
    private var activeComposerID: UUID? { pages.last.flatMap { composers[$0.id] } }
    /// Whether the failure's alert has shown, as the failure came or since.
    /// Only a told failure goes with its page: one that came while the page
    /// was away, or while its chat was closed, waits until the chat shows.
    private var isFailureTold = false
    private var hasFocusIntent = false
    /// The shared variations that have asked for the keyboard. Each asks
    /// once, though two can wait at a time, on two pages of the game.
    private var usedShareFocusRequests: Set<UUID> = []
    private(set) var focusRevision = 0
    private var sizeTransitionFocus: (id: UUID, revision: Int)?

    /// UIKit may temporarily resign an unchanged field while its window rotates.
    /// Only the focus intent present at the start of that transition survives it.
    func beginWindowSizeTransition() -> UUID? {
        guard isGamePresentationActive, activeComposerID != nil,
              wantsInputFocus else { return nil }
        let id = UUID()
        sizeTransitionFocus = (id, focusRevision)
        return id
    }

    func completeWindowSizeTransition(_ id: UUID, allowsRestoration: Bool = true) {
        guard let transition = sizeTransitionFocus, transition.id == id else { return }
        sizeTransitionFocus = nil
        guard allowsRestoration, isGamePresentationActive, activeComposerID != nil,
              wantsInputFocus, transition.revision == focusRevision else { return }
        focusRestorationRevision += 1
    }

    func preservesInputFocusDuringWindowTransition(composerID: UUID) -> Bool {
        isActiveComposer(composerID) && wantsInputFocus
            && sizeTransitionFocus?.revision == focusRevision
    }

    /// The operation belongs to the game session, never the current TextField.
    func sendMessage(
        in channel: OGSChatSendChannel,
        from composerID: UUID,
        using send: (OGSChatSendChannel, String) -> AnyPublisher<Void, Error>
    ) {
        guard isActiveComposer(composerID) else { return }
        sendMessage(in: channel, using: send)
    }

    func sendMessage(
        in channel: OGSChatSendChannel,
        using send: (OGSChatSendChannel, String) -> AnyPublisher<Void, Error>
    ) {
        let submittedMessage = message(in: channel)
        guard !isSending, !submittedMessage.isEmpty else { return }
        let requestID = UUID()
        sendID = requestID
        isSending = true
        failure = nil
        sendCancellable = send(channel, submittedMessage)
            .first()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                guard let self, self.sendID == requestID else { return }
                self.sendID = nil
                self.sendCancellable = nil
                self.isSending = false
                switch completion {
                case .finished:
                    // The user may have started a different draft while sending.
                    if self.message(in: channel) == submittedMessage {
                        self.setMessage("", in: channel)
                    }
                case .failure:
                    self.failure = .messageSend
                }
            } receiveValue: { _ in }
    }

    func composerAppeared(id: UUID, on page: UUID? = nil, shareFocusRequestID: UUID?) {
        composers[page] = id
        guard isActiveComposer(id) else { return }
        askForFailureAlert()
        requestShareFocus(shareFocusRequestID)
    }

    func composerDisappeared(id: UUID, on page: UUID? = nil) {
        guard composers[page] == id else { return }
        composers[page] = nil
    }

    /// The game screen was left or replaced by Zen, rather than resized.
    /// Keep drafts and requests, but reject focus events from its old composer.
    /// A page that did not have the chat ends nothing, and one that lies under
    /// the page that goes has the chat again.
    func gamePresentationDisappeared(from page: UUID? = nil) {
        guard let index = pages.firstIndex(where: { $0.id == page }) else { return }
        if index == pages.endIndex - 1 { endInput() }
        pages.remove(at: index)
        if isGamePresentationActive { askForFailureAlert() }
    }

    /// The page that has the chat loses it.
    private func endInput() {
        guard let page = pages.last else { return }
        sizeTransitionFocus = nil
        composers[page.id] = nil
        // An alert that showed goes with the page, and its failure with it.
        if isFailureTold { failure = nil }
        if hasFocusIntent {
            dismissInput()
        }
        // Navigation can restore UIKit's retained first responder independently
        // of FocusState. Retain the draft, but give the next field a fresh host.
        composerPresentationID = UUID()
    }

    /// `page` of the game is on screen, or is not any more. One that is there
    /// already keeps its place. A tab's page that comes under a sheet's, as
    /// when the window's size builds it again, does not take the chat from it.
    func setGamePresentationActive(_ active: Bool, on page: UUID? = nil, isPresented: Bool = false) {
        guard active else { return gamePresentationDisappeared(from: page) }
        if page != nil { pages.removeAll { $0.id == nil } }
        if !pages.contains(where: { $0.id == page }) {
            let place = isPresented ? pages.endIndex : pages.firstIndex(where: \.isPresented) ?? pages.endIndex
            if place == pages.endIndex { endInput() }
            pages.insert(Page(id: page, isPresented: isPresented), at: place)
        }
        askForFailureAlert()
    }

    func isActiveComposer(_ id: UUID) -> Bool {
        isGamePresentationActive && activeComposerID == id
    }

    /// Whether another page of the game than `page` has the chat, as a
    /// sheet's page has it while it lies over `page`.
    func isWithAnotherPage(than page: UUID?) -> Bool {
        pages.last.map { $0.id != nil && $0.id != page } ?? false
    }

    /// A failure's alert shows over the page with the chat only, never over
    /// the game that took its place.
    func showsFailureAlert(composerID: UUID) -> Bool {
        failure != nil && isActiveComposer(composerID)
    }

    /// The alert has gone, by its button or with everything else as an open
    /// clears the window. Either way the failure has been told. A composer
    /// that another layout has replaced ends nothing: the next one tells it.
    func failureAlertClosed(composerID: UUID) {
        if isActiveComposer(composerID) { failure = nil }
    }

    /// The failure's alert shows now: over its page, with its chat.
    private var showsFailure: Bool {
        failure != nil && activeComposerID.map(isActiveComposer) == true
    }

    /// The composer has become the active one, which nothing publishes. Its
    /// alert then shows, and the failure has been told.
    private func askForFailureAlert() {
        guard failure != nil else { return }
        if showsFailure { isFailureTold = true }
        objectWillChange.send()
    }

    func shouldRestoreInputFocus(composerID: UUID, revision: Int) -> Bool {
        isActiveComposer(composerID) && wantsInputFocus
            && focusRevision == revision
    }

    func requestShareFocus(_ requestID: UUID?) {
        guard let requestID, usedShareFocusRequests.insert(requestID).inserted else { return }
        requestInputFocus()
    }

    func requestInputFocus() {
        guard isGamePresentationActive else { return }
        sizeTransitionFocus = nil
        focusRevision += 1
        hasFocusIntent = true
        wantsInputFocus = true
    }

    func dismissInput() {
        sizeTransitionFocus = nil
        focusRevision += 1
        hasFocusIntent = true
        wantsInputFocus = false
    }

    func recordInputFocus(
        _ focused: Bool,
        composerID: UUID,
        expectedRevision: Int? = nil
    ) {
        guard isActiveComposer(composerID),
              expectedRevision == nil || expectedRevision == focusRevision else {
            return
        }
        if !focused && preservesInputFocusDuringWindowTransition(composerID: composerID) {
            return
        }
        if wantsInputFocus != focused { focusRevision += 1 }
        hasFocusIntent = true
        wantsInputFocus = focused
    }

    /// Discarding an account or route invalidates its state and late callbacks.
    func reset() {
        sizeTransitionFocus = nil
        sendID = nil
        sendCancellable?.cancel()
        sendCancellable = nil
        isSending = false
        draftsByChannel.removeAll()
        failure = nil
        // Account changes can leave this route mounted, but its old field and
        // queued focus callbacks must not carry over to the new session.
        focusRevision += 1
        hasFocusIntent = false
        usedShareFocusRequests = []
        wantsInputFocus = false
        composers.removeAll()
        composerPresentationID = UUID()
        resetReadingPosition()
    }
}

/// A window keeps unsent work when switching games or popping a game route.
/// Each game retains its own requests, channel drafts and duplicate-send guard.
final class GameChatSessionStore: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()

    private struct Key: Hashable {
        let accountID: Int?
        let gameID: GameID?
    }

    private var sessions: [Key: ChatSessionState] = [:]
    private var sessionObservations: [Key: AnyCancellable] = [:]

    func session(for gameID: GameID?, accountID: Int?) -> ChatSessionState {
        let key = Key(accountID: accountID, gameID: gameID)
        if let session = sessions[key] { return session }
        let session = ChatSessionState()
        sessions[key] = session
        // Game Detail reads focus intent for its toolbar as well as passing
        // this session to observed child views. Keep that owner up to date
        // when a hardware keyboard produces no window-geometry change.
        sessionObservations[key] = session.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        return session
    }

    func deactivate(gameID: GameID?, accountID: Int?, on page: UUID? = nil) {
        sessions[Key(accountID: accountID, gameID: gameID)]?
            .gamePresentationDisappeared(from: page)
    }

    /// Account changes must also invalidate callbacks held by old composers.
    /// The new account may already have acquired its empty session this render.
    func discardOtherAccounts(keeping accountID: Int?) {
        let discardedKeys = sessions.keys.filter { $0.accountID != accountID }
        for key in discardedKeys {
            sessionObservations.removeValue(forKey: key)?.cancel()
            sessions.removeValue(forKey: key)?.reset()
        }
    }
}

/// Keeps the messages on screen where they are while earlier ones join above
/// them. SwiftUI does that only for a list at its end. Anywhere else, and in
/// the middle of a swipe, its offset stays as far from the top as it was, and
/// the reader would go back by as much as the content grew: far enough to ask
/// for the next lines, and so on to the start of the chat.
///
/// All that the content grows by counts. A new message moves the reader by its
/// height if it comes in the same frame as earlier ones.
///
/// It also tells Chat of every change of where the list is, from the list
/// itself. SwiftUI's reports of a scroll view's geometry run at most two
/// changes in a frame and drop the rest for good: the reader's return to the
/// end, amid earlier lines joining, went untold.
@MainActor
final class ChatLogPlaceKeeper {
    /// A change of where the list is, or of a size that says where its end is.
    struct Move {
        let old: GameChatEnd?
        let end: GameChatEnd
        /// A finger moved the list since the change before.
        let isInteracting: Bool
    }

    /// Each change, once the turn of the main thread that made it is over.
    /// A layout sets the list's sizes and offset one after the other: told
    /// together, they show that the list moved with its content.
    let moves = PassthroughSubject<Move, Never>()

    private weak var list: UIScrollView?
    private var contentSize: NSKeyValueObservation?
    private var contentOffset: NSKeyValueObservation?
    private var settling: Task<Void, Never>?
    /// Where the list was at the last change told, or since then came to rest.
    private var end: GameChatEnd?
    private var isMoveDue = false
    private var isInteracting = false
    private var movesWithEarlierLines = false

    /// The content grows at its top with the next layout.
    private(set) var expectsEarlierLines = false

    /// Whether the list may still be on its way to the line it was sent to.
    var isSettling: Bool { settling != nil }

    /// Whether the list settles only for new lines that it follows. Chat then
    /// moves it to its end and nowhere else.
    var settlesForNewLines: Bool {
        isSettling && isForNewLines && movesForAnotherReason == nil
    }

    private var isForNewLines = false

    /// For a second after Chat sent the list elsewhere, or its size changed,
    /// the list can still move without the reader. New lines that keep it
    /// settling do not make that second longer.
    private var movesForAnotherReason: Task<Void, Never>?

    func earlierLinesWillJoin() {
        expectsEarlierLines = true
    }

    /// The lines on screen, by SwiftUI's report of them. Nil if it tells of a
    /// place the list is about to leave: earlier lines are laid out, and the
    /// list has yet to move on by their height. Those on screen before are
    /// still there then. The report of them that should follow can fail to
    /// come, and a list at rest makes no other.
    func linesOnScreen<ID: Hashable>(reported ids: [ID]) -> Set<ID>? {
        expectsEarlierLines ? nil : Set(ids)
    }

    /// The list was sent to a line. It has a second to get there.
    func listWillSettle(forNewLines: Bool = false, then action: @escaping () -> Void) {
        isForNewLines = forNewLines
        if !forNewLines { listMovesForAnotherReason() }
        settling?.cancel()
        settling = afterASecond { [self] in
            settling = nil
            action()
        }
    }

    /// A turn or the keyboard changed the list's size. Its offset can follow
    /// a moment later, without the reader.
    func listWasResized() {
        listMovesForAnotherReason()
    }

    func listHasSettled() {
        settling?.cancel()
        settling = nil
        movesForAnotherReason?.cancel()
        movesForAnotherReason = nil
        isForNewLines = false
        listRests()
    }

    /// The reader's next move starts from where the list is now. A scroll
    /// view tells of a change of its size or insets along with its offset, but
    /// nothing says that it always will. Next to a place from before one, a
    /// move to the end in one step would pass for a move that the change made.
    private func listRests() {
        if !isMoveDue { end = listEnd }
    }

    private func listMovesForAnotherReason() {
        movesForAnotherReason?.cancel()
        movesForAnotherReason = afterASecond { [self] in movesForAnotherReason = nil }
    }

    /// Counted in steps: on a slow device one layout alone can take longer.
    private func afterASecond(_ action: @escaping () -> Void) -> Task<Void, Never> {
        Task {
            for _ in 1...10 { try? await Task.sleep(for: .milliseconds(100)) }
            // Asked here, as the list can be sent on after the last step ended
            // and before the main thread gets to this.
            guard !Task.isCancelled else { return }
            listRests()
            action()
        }
    }

    /// Whether less than `distance` of the content is above what the list
    /// shows.
    func isNearTop(within distance: CGFloat) -> Bool {
        guard let list else { return false }
        return list.contentOffset.y + list.adjustedContentInset.top < distance
    }

    /// Where the list is now, from its end.
    var listEnd: GameChatEnd? {
        guard let list, list.bounds.height > 0, list.contentSize.height > 0 else { return nil }
        return GameChatEnd(list)
    }

    func keepPlace(in list: UIScrollView?) {
        guard list !== self.list else { return }
        self.list = list
        expectsEarlierLines = false
        end = listEnd
        // The offset moves in the same step as the size, so no frame shows
        // another place, and a swipe goes on at its speed.
        contentSize = list?.observe(\.contentSize, options: [.old, .new]) { [weak self] list, change in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.expectsEarlierLines, let old = change.oldValue?.height,
                   let new = change.newValue?.height, new != old {
                    self.expectsEarlierLines = false
                    if new > old { self.moveDown(list, by: new - old) }
                }
                self.listChanged(list)
            }
        }
        contentOffset = list?.observe(\.contentOffset) { [weak self] list, _ in
            MainActor.assumeIsolated {
                guard let self, !self.movesWithEarlierLines else { return }
                self.listChanged(list)
            }
        }
    }

    /// Earlier lines joined above the list. It goes down with them, and stays
    /// as far from its end as it was: that is no move of the reader's, also
    /// when the reader moved it in the same turn.
    private func moveDown(_ list: UIScrollView, by height: CGFloat) {
        movesWithEarlierLines = true
        list.contentOffset.y += height
        movesWithEarlierLines = false
        end = end?.withEarlierLines(height)
    }

    private func listChanged(_ list: UIScrollView) {
        if list.isDragging { isInteracting = true }
        guard !isMoveDue else { return }
        isMoveDue = true
        DispatchQueue.main.async { [weak self] in self?.tellMove() }
    }

    private func tellMove() {
        isMoveDue = false
        let interacting = isInteracting
        isInteracting = false
        guard let new = listEnd, new != end else { return }
        let old = end
        end = new
        // The list moves a moment after a turn or the keyboard, without the
        // reader: Chat's own report of that can come too late.
        if let old, !old.hasSameContainer(as: new) { listWasResized() }
        moves.send(Move(old: old, end: new, isInteracting: interacting))
    }
}

/// Where Chat's list is from its end, and the sizes that say where its end is.
struct GameChatEnd: Equatable {
    let isReached: Bool
    /// How far the bottom of the list is above the end of its content.
    let distance: CGFloat
    private let containerSize: CGSize
    private let contentInsets: UIEdgeInsets
    private let contentHeight: CGFloat

    /// A list that follows rests with its latest message at the bottom, the
    /// 8 points of space below it short of its end.
    init(offset: CGFloat, contentHeight: CGFloat, containerSize: CGSize, contentInsets: UIEdgeInsets) {
        self.init(
            distance: contentHeight - (offset + containerSize.height - contentInsets.bottom),
            contentHeight: contentHeight, containerSize: containerSize, contentInsets: contentInsets
        )
    }

    init(_ list: UIScrollView) {
        self.init(
            offset: list.contentOffset.y, contentHeight: list.contentSize.height,
            containerSize: list.bounds.size, contentInsets: list.adjustedContentInset
        )
    }

    private init(distance: CGFloat, contentHeight: CGFloat, containerSize: CGSize, contentInsets: UIEdgeInsets) {
        self.distance = distance
        self.contentHeight = contentHeight
        self.containerSize = containerSize
        self.contentInsets = contentInsets
        isReached = distance <= 10
    }

    /// The same place, with earlier lines `height` tall above it.
    func withEarlierLines(_ height: CGFloat) -> Self {
        Self(distance: distance, contentHeight: contentHeight + height, containerSize: containerSize, contentInsets: contentInsets)
    }

    func hasSameSizes(as other: Self) -> Bool {
        hasSameContainer(as: other) && contentHeight == other.contentHeight
    }

    /// The size of the list and the space at its edges, which a turn and the
    /// keyboard change.
    func hasSameContainer(as other: Self) -> Bool {
        containerSize == other.containerSize && contentInsets == other.contentInsets
    }

    /// Whether the reader brought the list here from `old`. New lines, the
    /// keyboard and a turn move the end too, also while a swipe runs out, but
    /// then a size changes. With the same sizes, only the reader can have
    /// moved a list that has settled, also without a touch: with VoiceOver,
    /// the status bar or the keys of a keyboard. Some systems report no
    /// scroll phase for those. While the list settles, Chat moves it too, and
    /// after a turn so does the list itself, a moment after its size. But a
    /// list that settles only for new lines that it follows goes to its end
    /// alone: away from it, any move is the reader's doing.
    func isReadersMove(from old: Self?, interacting: Bool, settling: Bool, followsNewLines: Bool) -> Bool {
        if interacting { return true }
        guard let old, old.hasSameSizes(as: self) else { return false }
        if followsNewLines && !isReached && distance > old.distance { return true }
        return !settling
    }
}
