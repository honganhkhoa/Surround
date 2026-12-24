import Combine
import Foundation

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
    @Published var failure: Failure? {
        didSet { isFailureTold = showsFailure }
    }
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
    /// field and its alert. It gives them back as it goes. The reader's place
    /// in the chat is one for all.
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
