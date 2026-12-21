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
    @Published var failure: Failure?
    @Published private(set) var wantsInputFocus = false
    @Published private(set) var focusRestorationRevision = 0
    @Published private(set) var composerPresentationID = UUID()
    var scrollAnchor: String?
    private(set) var isAtEndOfChat = true

    /// Layout changes can move the visible end without changing reading intent.
    /// Only a user scroll may enter history mode or resume following messages.
    func recordScrollPosition(atEnd: Bool, anchor: String?, userInitiated: Bool) {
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
    private var activeComposerID: UUID?
    private var isGamePresentationActive = true
    private var hasFocusIntent = false
    private var consumedShareFocusRequestID: UUID?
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

    func composerAppeared(id: UUID, shareFocusRequestID: UUID?) {
        activeComposerID = id
        guard isGamePresentationActive else { return }
        requestShareFocus(shareFocusRequestID)
    }

    func composerDisappeared(id: UUID) {
        guard activeComposerID == id else { return }
        activeComposerID = nil
    }

    /// The game screen was left or replaced by Zen, rather than resized.
    /// Keep drafts and requests, but reject focus events from its old composer.
    func gamePresentationDisappeared() {
        guard isGamePresentationActive else { return }
        sizeTransitionFocus = nil
        isGamePresentationActive = false
        activeComposerID = nil
        if hasFocusIntent {
            dismissInput()
        }
        // Navigation can restore UIKit's retained first responder independently
        // of FocusState. Retain the draft, but give the next field a fresh host.
        composerPresentationID = UUID()
    }

    func setGamePresentationActive(_ active: Bool) {
        if active {
            isGamePresentationActive = true
        } else {
            gamePresentationDisappeared()
        }
    }

    func isActiveComposer(_ id: UUID) -> Bool {
        isGamePresentationActive && activeComposerID == id
    }

    func shouldRestoreInputFocus(composerID: UUID, revision: Int) -> Bool {
        isActiveComposer(composerID) && wantsInputFocus
            && focusRevision == revision
    }

    func requestShareFocus(_ requestID: UUID?) {
        guard let requestID,
              requestID != consumedShareFocusRequestID else { return }
        consumedShareFocusRequestID = requestID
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
        consumedShareFocusRequestID = nil
        wantsInputFocus = false
        activeComposerID = nil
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

    func deactivate(gameID: GameID?, accountID: Int?) {
        sessions[Key(accountID: accountID, gameID: gameID)]?
            .gamePresentationDisappeared()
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
@MainActor
final class ChatLogPlaceKeeper {
    private weak var list: UIScrollView?
    private var contentSize: NSKeyValueObservation?
    private var settling: Task<Void, Never>?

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
            action()
        }
    }

    /// Whether less than `distance` of the content is above what the list
    /// shows.
    func isNearTop(within distance: CGFloat) -> Bool {
        guard let list else { return false }
        return list.contentOffset.y + list.adjustedContentInset.top < distance
    }

    func keepPlace(in list: UIScrollView?) {
        guard list !== self.list else { return }
        self.list = list
        expectsEarlierLines = false
        // The offset moves in the same step as the size, so no frame shows
        // another place, and a swipe goes on at its speed.
        contentSize = list?.observe(\.contentSize, options: [.old, .new]) { [weak self] list, change in
            MainActor.assumeIsolated {
                guard let self, self.expectsEarlierLines,
                      let old = change.oldValue?.height, let new = change.newValue?.height,
                      new != old else { return }
                self.expectsEarlierLines = false
                if new > old { list.contentOffset.y += new - old }
            }
        }
    }
}

/// Whether Chat's list is at its end, and the sizes that say where its end is.
struct GameChatEnd: Equatable {
    let isReached: Bool
    private let containerSize: CGSize
    private let contentInsets: EdgeInsets
    private let contentHeight: CGFloat

    /// A list that follows rests with its latest message at the bottom, the
    /// 8 points of space below it short of its end.
    init(_ geometry: ScrollGeometry) {
        containerSize = geometry.containerSize
        contentInsets = geometry.contentInsets
        contentHeight = geometry.contentSize.height
        isReached = geometry.visibleRect.maxY - contentInsets.bottom >= contentHeight - 10
    }

    func hasSameSizes(as other: Self) -> Bool {
        containerSize == other.containerSize && contentInsets == other.contentInsets
            && contentHeight == other.contentHeight
    }

    /// Whether the reader brought the list here from `old`, to its end or
    /// away from it. New lines, the keyboard and a turn move the end too,
    /// also while a swipe runs out, but then a size changes. With the same
    /// sizes, only the reader can have moved a list that has settled, also
    /// without a touch: with VoiceOver, the status bar or the keys of a
    /// keyboard. Some systems report no scroll phase for those. While the
    /// list settles, Chat moves it too, and after a turn so does the list
    /// itself, a moment after its size. But a list that settles only for new
    /// lines that it follows goes to its end alone: leaving it is the
    /// reader's doing.
    func isReadersMove(from old: Self?, interacting: Bool, settling: Bool, followsNewLines: Bool) -> Bool {
        if interacting { return true }
        guard let old, old.hasSameSizes(as: self) else { return false }
        if followsNewLines && old.isReached && !isReached { return true }
        return !settling
    }
}
