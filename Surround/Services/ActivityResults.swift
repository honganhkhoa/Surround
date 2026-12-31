//
//  ActivityResults.swift
//  Surround
//
//  What the user does in a window's Activity list and its chrome, and what
//  came of it. The store sends every request the list, its pushed cards, the
//  Activity bar and the Now section start, so a request outlives the row,
//  the push and the list that started it. Results are kept by the list's
//  session and the row's item id, so a row shows its result until its list
//  closes. The bar and the Now section share one standing session of their
//  own, published apart from the lists', whose result shows for 4 s after it
//  settles. One per window, held by NavigationService. Main thread by
//  convention, like its owner; it is not actor-isolated, because
//  NavigationService makes it in a property initializer.
//

import Alamofire
import Combine
import Foundation

/// What the results store asks of its window.
protocol ActivityNavigating: AnyObject {
    /// Captures this window's destination at the start of the request.
    func openerForChallenge(closesNewGame: Bool) -> (Int) -> Void
    /// Speaks once per app, on behalf of this window.
    func announce(_ announcement: AppAnnouncement)
}

final class ActivityResults: ObservableObject {
    /// The requests, over one window's OGSService. Tests pass fakes.
    struct Client {
        var accept: (any OGSSubmittedChallenge) -> AnyPublisher<Int, Error>
        var withdrawOrDecline: (any OGSSubmittedChallenge) -> AnyPublisher<Void, Error>
        /// False when the socket couldn't send the cancel.
        var cancelAutomatch: (OGSAutomatchEntry) -> Bool
        var leaveRengo: (OGSSeekgraphChallenge) -> AnyPublisher<Void, Error>
        var startRengo: (OGSSeekgraphChallenge) -> AnyPublisher<Int, Error>
        /// Whether the game with this id is among the user's games.
        var hasActiveGame: (Int) -> Bool
        var automatchLifecycleEvents: AnyPublisher<OGSAutomatchLifecycleEvent, Never>
        var hostedRengo: AnyPublisher<[Int: OGSSeekgraphChallenge], Never>?

        static func live(_ ogs: OGSService) -> Client {
            Client(
                accept: { ogs.acceptChallenge(challenge: $0) },
                withdrawOrDecline: { ogs.withdrawOrDeclineChallenge(challenge: $0) },
                cancelAutomatch: { ogs.cancelAutomatch(entry: $0) },
                leaveRengo: { ogs.leaveRengoChallenge(challenge: $0) },
                startRengo: { ogs.startRengoGame(challenge: $0) },
                hasActiveGame: { ogs.activeGames[$0] != nil },
                automatchLifecycleEvents: ogs.automatchLifecycleEvents.eraseToAnyPublisher(),
                hostedRengo: ogs.$hostingRengoChallengeById.eraseToAnyPublisher()
            )
        }
    }

    /// A row's latest action in the live session.
    struct Entry: Equatable {
        var action: ActivityAction
        var state: ActivityActionState
        /// The row as it was when the action started.
        var display: ActivityRowDisplay
        var section: ActivitySection
        /// The id before it in its section when the action started.
        var after: String?
    }

    /// The live session's entries, by item id.
    @Published private(set) var entries: [String: Entry] = [:]
    /// Items OGS confirmed gone that the service may still list until its
    /// next overview or seek graph update. The list leaves them out, and
    /// calls `forget(hidden:)` once its source has dropped them.
    @Published private(set) var hiddenIDs: Set<String> = []

    /// The latest begun session, whose entries publish: the list on screen,
    /// which a card it pushed acts for.
    var liveSession: UUID? { sessionOrder.last }

    /// The window's chrome, the Activity bar and the Now section, share this
    /// standing session. No list begins or ends it, so it is never the live
    /// session, and no list's session hides its results.
    let chromeSession = UUID()
    /// The chrome's actions, in the order they were sent, a Retry last: each
    /// pending, then its result until `chromeResultDuration` after it
    /// settles. The bar shows the latest.
    @Published private(set) var chromeResults: [ActivityBarResult] = []
    /// How long the chrome shows a result after it settles.
    static let chromeResultDuration: TimeInterval = 4

    /// The live session's entries as rows to merge into the list, by id.
    var resolvedRows: [ActivityResolvedRow] {
        entries
            .map { ActivityResolvedRow(id: $0.key, section: $0.value.section, after: $0.value.after, display: $0.value.display) }
            .sorted { $0.id < $1.id }
    }

    private enum Request {
        case accept(any OGSSubmittedChallenge, isLive: Bool)
        case reject(any OGSSubmittedChallenge)
        case withdraw(any OGSSubmittedChallenge)
        case withdrawAutomatch(OGSAutomatchEntry)
        case leave(OGSSeekgraphChallenge)
        case start(OGSSeekgraphChallenge, isLive: Bool)

        var action: ActivityAction {
            switch self {
            case .accept: .accept
            case .reject: .reject
            case .withdraw, .withdrawAutomatch: .withdraw
            case .leave: .leave
            case .start: .start
            }
        }

        /// OGS's 2xx reply confirms the item is gone, but the service lists
        /// it until its next update. An accepted challenge or a started Rengo
        /// is gone too: the list that acted keeps its result row, and a list
        /// opened before the update never offers it again. A Quick Match
        /// search leaves the service with OGS's cancel.
        var hidesOnSuccess: Bool {
            switch self {
            case .accept, .reject, .withdraw, .leave, .start: true
            case .withdrawAutomatch: false
            }
        }

        /// The game OGS made with the challenge, which starts if the
        /// challenge is accepted; nil for a request that has none.
        var gameID: Int? {
            switch self {
            case .reject(let challenge), .withdraw(let challenge):
                (challenge as? OGSDirectChallenge)?.game.id ?? (challenge as? OGSSeekgraphChallenge)?.game.id
            case .leave(let challenge):
                challenge.game.id
            case .accept, .withdrawAutomatch, .start:
                nil
            }
        }
    }

    /// What a row's earlier tries came to, which tells what a Retry's "not
    /// found" means.
    private struct Tries {
        /// A try found the item already gone.
        var foundGone = false
        /// A try failed after it may have reached OGS and gone through.
        var mayHaveGoneThrough = false
    }

    /// One try at a request.
    private struct Attempt {
        let id: Int
        let session: UUID
        let itemID: String
        let request: Request
        /// The row's tries before this one: none, unless it is a Retry.
        let earlier: Tries
        let openGame: ((Int) -> Void)?
    }

    /// A row's latest attempt in one session.
    private struct Record {
        var entry: Entry
        var request: Request
        var attemptID: Int
        /// Its tries so far, the latest included once it fails.
        var tries: Tries
    }

    /// A Quick Match withdraw that OGS hasn't confirmed.
    private struct QuickMatchWithdraw {
        let attempt: Attempt
        var withdrawal: ActivityQuickMatchWithdrawal.Entry
    }

    private enum Resolution {
        case succeeded(ActivityOutcome)
        /// A live game: the game opens, and the list closes with it.
        case opensGame(Int)
        case failed
        /// The search being withdrawn went with no outcome: a game started
        /// from it, or OGS no longer had it after a reconnect.
        case removed
    }

    /// The request never answered.
    private struct NoReply: Error {}

    private var now: () -> TimeInterval
    private var client: Client?
    private weak var navigator: ActivityNavigating?
    private var scheduler: OGSWebsocketScheduling = OGSMainQueueWebsocketScheduler.shared
    private var lifecycleSubscription: AnyCancellable?
    private var rengoSubscription: AnyCancellable?
    private var hostedRengo: [Int: OGSSeekgraphChallenge]?

    /// The begun sessions, oldest first. The last is live.
    private var sessionOrder: [UUID] = []
    private var records: [UUID: [String: Record]] = [:]
    private var lastAttemptID = 0
    private var replies: [Int: AnyCancellable] = [:]
    /// By attempt. A failed one stays while its session lives, for a late
    /// cancel from OGS.
    private var quickMatchWithdraws: [Int: QuickMatchWithdraw] = [:]
    private var deadline: Cancellable?
    /// When each of the chrome's results settled, by item id, on `now`'s clock.
    private var chromeSettledAt: [String: TimeInterval] = [:]
    /// Wakes the store as the chrome's oldest result ends.
    private var chromeDeadline: Cancellable?
    /// Items whose announcement waits for the next turn, and how many wait.
    private var awaitingAnnouncement: [String: Int] = [:]
    private var claimedIDs: Set<String> = []
    /// Moves on with `reset()`, so nothing from before it lands.
    private var generation = 0

    /// - Parameter now: Seconds on the scheduler's clock. The default stops
    ///   while the device sleeps, as `DispatchTime` does.
    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        records[chromeSession] = [:]
    }

    deinit {
        deadline?.cancel()
        chromeDeadline?.cancel()
    }

    /// Connects the store to its window: the window's requests, its
    /// navigation and the queue its deadlines and announcements run on.
    /// - Parameter now: The queue's clock, in place of the one the store was
    ///   made with; nil keeps that one.
    func attach(
        client: Client,
        navigator: ActivityNavigating,
        scheduler: OGSWebsocketScheduling = OGSMainQueueWebsocketScheduler.shared,
        now: (() -> TimeInterval)? = nil
    ) {
        self.client = client
        self.navigator = navigator
        self.scheduler = scheduler
        if let now {
            self.now = now
        }
        lifecycleSubscription = client.automatchLifecycleEvents
            .sink { [weak self] event in self?.receive(event.kind) }
        hostedRengo = nil
        rengoSubscription = client.hostedRengo?.sink { [weak self] challenges in
            self?.hostedRengo = challenges
            self?.dropObsoleteStarts()
        }
    }

    /// A retry cannot start a different lineup. Show the current card again
    /// so the host can review the new teams before choosing Start.
    private func isObsoleteStart(_ request: Request) -> Bool {
        guard case .start(let original, _) = request, let hostedRengo else { return false }
        return hostedRengo[original.id]?.game != original.game
    }

    private func dropObsoleteStarts() {
        for (session, rows) in records {
            let outdated = rows.filter { $0.value.entry.state == .failed && isObsoleteStart($0.value.request) }
            guard !outdated.isEmpty else { continue }
            for item in outdated.keys {
                records[session]?[item] = nil
                if session == chromeSession { chromeSettledAt[item] = nil }
            }
            if session == chromeSession { scheduleChromeDeadline() }
            publish(session)
        }
    }

    // MARK: Sessions

    /// A list appeared. The latest begun session is the live one, whose
    /// entries publish; an earlier one keeps its entries until it ends.
    func begin(session: UUID) {
        guard session != chromeSession else { return }
        sessionOrder.removeAll { $0 == session }
        sessionOrder.append(session)
        if records[session] == nil {
            records[session] = [:]
        }
        publishLiveSession()
    }

    /// A list closed or went away: its entries go. Its requests still
    /// finish, record nothing and still speak, and a live game still opens.
    func end(session: UUID) {
        guard session != chromeSession else { return }
        sessionOrder.removeAll { $0 == session }
        records[session] = nil
        // Its failed Quick Match withdraws have no row left to correct.
        quickMatchWithdraws = quickMatchWithdraws.filter {
            $0.value.attempt.session != session || $0.value.withdrawal.state.isPending
        }
        publishLiveSession()
    }

    /// Forgets every entry, hidden id and request, for an account change.
    /// Replies to the old account's requests change nothing.
    func reset() {
        generation += 1
        replies.values.forEach { $0.cancel() }
        replies = [:]
        quickMatchWithdraws = [:]
        deadline?.cancel()
        deadline = nil
        records = records.mapValues { _ in [:] }
        chromeSettledAt = [:]
        chromeDeadline?.cancel()
        chromeDeadline = nil
        awaitingAnnouncement = [:]
        claimedIDs = []
        if !hiddenIDs.isEmpty {
            hiddenIDs = []
        }
        publishLiveSession()
        publishChrome()
    }

    // MARK: Requests

    /// Accepts a challenge sent to the user. A live game closes the list and
    /// opens; a correspondence game stays as the row's result.
    func accept(
        challenge: any OGSSubmittedChallenge, isLive: Bool, session: UUID, itemID: String,
        display: ActivityRowDisplay, section: ActivitySection, after: String?
    ) {
        send(.accept(challenge, isLive: isLive), session: session, itemID: itemID,
             display: display, section: section, after: after)
    }

    func reject(
        challenge: any OGSSubmittedChallenge, session: UUID, itemID: String,
        display: ActivityRowDisplay, section: ActivitySection, after: String?
    ) {
        send(.reject(challenge), session: session, itemID: itemID, display: display, section: section, after: after)
    }

    /// Withdraws the user's own open or sent challenge, or cancels a Rengo
    /// challenge the user hosts.
    func withdraw(
        challenge: any OGSSubmittedChallenge, session: UUID, itemID: String,
        display: ActivityRowDisplay, section: ActivitySection, after: String?
    ) {
        send(.withdraw(challenge), session: session, itemID: itemID, display: display, section: section, after: after)
    }

    /// Withdraws a Quick Match search. OGS confirms it over the socket
    /// within `ActivityQuickMatchWithdrawal.confirmationLimit`, or it fails.
    func withdraw(
        automatch entry: OGSAutomatchEntry, session: UUID, itemID: String,
        display: ActivityRowDisplay, section: ActivitySection, after: String?
    ) {
        send(.withdrawAutomatch(entry), session: session, itemID: itemID,
             display: display, section: section, after: after)
    }

    /// Leaves a Rengo challenge the user joined.
    func leave(
        rengo challenge: OGSSeekgraphChallenge, session: UUID, itemID: String,
        display: ActivityRowDisplay, section: ActivitySection, after: String?
    ) {
        send(.leave(challenge), session: session, itemID: itemID, display: display, section: section, after: after)
    }

    /// Starts a Rengo game the user hosts, by the same rule as Accept.
    func start(
        rengo challenge: OGSSeekgraphChallenge, isLive: Bool, session: UUID, itemID: String,
        display: ActivityRowDisplay, section: ActivitySection, after: String?
    ) {
        send(.start(challenge, isLive: isLive), session: session, itemID: itemID,
             display: display, section: section, after: after)
    }

    /// Repeats a session's failed action on `itemID`: the live session's,
    /// or the chrome's for `chromeSession`.
    func retry(itemID: String, session: UUID? = nil) {
        guard let session = session ?? sessionOrder.last, let record = records[session]?[itemID],
              record.entry.state == .failed else {
            return
        }
        let entry = record.entry
        send(record.request, session: session, itemID: itemID, display: entry.display,
             section: entry.section, after: entry.after, isRetry: true)
    }

    /// The list's source no longer lists `id`, so it needs no hiding.
    func forget(hidden id: String) {
        guard hiddenIDs.contains(id) else { return }
        hiddenIDs.remove(id)
    }

    /// The row moved VoiceOver focus to its result, so the store doesn't
    /// announce it too. It counts from the moment the result publishes in
    /// `entries` until the store decides, a main-queue turn later; a row
    /// claims from its `entries` subscription, in the publish itself.
    func claim(itemID: String) {
        guard awaitingAnnouncement[itemID] != nil else { return }
        claimedIDs.insert(itemID)
    }

    // MARK: Sending

    private func send(
        _ request: Request, session: UUID, itemID: String, display: ActivityRowDisplay,
        section: ActivitySection, after: String?, isRetry: Bool = false
    ) {
        lastAttemptID += 1
        let earlier = isRetry ? records[session]?[itemID]?.tries ?? Tries() : Tries()
        let attempt = Attempt(id: lastAttemptID, session: session, itemID: itemID, request: request,
                              earlier: earlier, openGame: navigator?.openerForChallenge(closesNewGame: true))
        let time = now()
        if records[session] != nil {
            records[session]?[itemID] = Record(
                entry: Entry(action: request.action, state: .pending(since: time), display: display,
                             section: section, after: after),
                request: request,
                attemptID: attempt.id,
                tries: earlier
            )
            // A Retry takes over from the failed withdraw it repeats.
            quickMatchWithdraws = quickMatchWithdraws.filter {
                $0.value.attempt.session != session || $0.value.attempt.itemID != itemID
            }
            if session == chromeSession, chromeSettledAt.removeValue(forKey: itemID) != nil {
                scheduleChromeDeadline()
            }
            publish(session)
        }
        guard let client else {
            resolve(attempt, .failed)
            return
        }
        switch request {
        case .accept(let challenge, let isLive):
            subscribe(to: client.accept(challenge), for: attempt) { [weak self] result in
                self?.resolve(attempt, Self.resolution(result, isLive: isLive))
            }
        case .reject(let challenge):
            subscribe(to: client.withdrawOrDecline(challenge), for: attempt) { [weak self] result in
                self?.resolveRemoval(attempt, result, outcome: .rejected)
            }
        case .withdraw(let challenge):
            subscribe(to: client.withdrawOrDecline(challenge), for: attempt) { [weak self] result in
                self?.resolveRemoval(attempt, result, outcome: .withdrawn)
            }
        case .withdrawAutomatch(let entry):
            let withdrawal = ActivityQuickMatchWithdrawal.start(
                uuid: entry.uuid, sent: client.cancelAutomatch(entry), at: time)
            guard withdrawal.state.isPending else {
                resolve(attempt, .failed)
                return
            }
            quickMatchWithdraws[attempt.id] = QuickMatchWithdraw(attempt: attempt, withdrawal: withdrawal)
            scheduleDeadline()
        case .leave(let challenge):
            subscribe(to: client.leaveRengo(challenge), for: attempt) { [weak self] result in
                self?.resolveRemoval(attempt, result, outcome: .left)
            }
        case .start(let challenge, let isLive):
            subscribe(to: client.startRengo(challenge), for: attempt) { [weak self] result in
                self?.resolve(attempt, Self.resolution(result, isLive: isLive))
            }
        }
    }

    /// Keeps the reply's subscription until it finishes. A reply that is
    /// already there finishes at once.
    private func subscribe<Value>(
        to reply: AnyPublisher<Value, Error>,
        for attempt: Attempt,
        _ completion: @escaping (Result<Value, Error>) -> Void
    ) {
        var value: Value?
        var finished = false
        let subscription = reply.sink(
            receiveCompletion: { [weak self] end in
                finished = true
                self?.replies[attempt.id] = nil
                switch end {
                case .finished:
                    completion(value.map { .success($0) } ?? .failure(NoReply()))
                case .failure(let error):
                    completion(.failure(error))
                }
            },
            receiveValue: { value = $0 }
        )
        if !finished {
            replies[attempt.id] = subscription
        }
    }

    private static func resolution(_ result: Result<Int, Error>, isLive: Bool) -> Resolution {
        guard case .success(let gameID) = result else { return .failed }
        switch ActivityAcceptRule(isLive: isLive, gameID: gameID) {
        case .closeAndOpen(let gameID): return .opensGame(gameID)
        case .stay(let outcome): return .succeeded(outcome)
        }
    }

    /// What a reject, withdraw or leave came to. "Not found" says the item
    /// has gone: into a game, when the user now plays the game OGS made for
    /// it; or by an earlier try, when one may have gone through and no try
    /// had found it gone already. Anything else is a failure, kept on the
    /// row for a Retry to read.
    private func resolveRemoval(_ attempt: Attempt, _ result: Result<Void, Error>, outcome: ActivityOutcome) {
        guard case .failure(let error) = result else {
            resolve(attempt, .succeeded(outcome))
            return
        }
        if Self.isNotFound(error) {
            if let gameID = attempt.request.gameID, client?.hasActiveGame(gameID) == true {
                resolve(attempt, .succeeded(.gameStarted(gameID: gameID)))
                return
            }
            if attempt.earlier.mayHaveGoneThrough, !attempt.earlier.foundGone {
                resolve(attempt, .succeeded(outcome))
                return
            }
        }
        if records[attempt.session]?[attempt.itemID]?.attemptID == attempt.id {
            var tries = attempt.earlier
            tries.foundGone = tries.foundGone || Self.isNotFound(error)
            tries.mayHaveGoneThrough = tries.mayHaveGoneThrough || Self.mayHaveGoneThrough(error)
            records[attempt.session]?[attempt.itemID]?.tries = tries
        }
        resolve(attempt, .failed)
    }

    private static func isNotFound(_ error: Error) -> Bool {
        (error as? AFError)?.responseCode == 404
    }

    /// The request timed out or lost its connection, so it may have reached
    /// OGS and gone through, losing only its reply. One that never left the
    /// device, offline or unable to connect, didn't.
    private static func mayHaveGoneThrough(_ error: Error) -> Bool {
        guard let code = ((error as? URLError) ?? ((error as? AFError)?.underlyingError as? URLError))?.code else {
            return false
        }
        return code == .timedOut || code == .networkConnectionLost
    }

    // MARK: Quick Match

    private func receive(_ event: OGSAutomatchLifecycleEvent.Kind) {
        guard !quickMatchWithdraws.isEmpty else { return }
        settle(ActivityQuickMatchWithdrawal.apply(event, to: quickMatchWithdraws.mapValues(\.withdrawal)))
    }

    private func deadlinePassed() {
        deadline = nil
        settle(ActivityQuickMatchWithdrawal.expire(quickMatchWithdraws.mapValues(\.withdrawal), at: now()))
    }

    /// Resolves each withdraw a transition changed.
    private func settle(_ next: [Int: ActivityQuickMatchWithdrawal.Entry]) {
        for (id, withdraw) in quickMatchWithdraws.sorted(by: { $0.key < $1.key }) {
            let attempt = withdraw.attempt
            guard let updated = next[id] else {
                quickMatchWithdraws[id] = nil
                resolve(attempt, .removed)
                continue
            }
            guard updated.state != withdraw.withdrawal.state else { continue }
            switch updated.state {
            case .succeeded(let outcome):
                quickMatchWithdraws[id] = nil
                resolve(attempt, .succeeded(outcome))
            case .failed:
                if records[attempt.session] != nil {
                    quickMatchWithdraws[id]?.withdrawal = updated
                } else {
                    quickMatchWithdraws[id] = nil
                }
                resolve(attempt, .failed)
            case .pending:
                quickMatchWithdraws[id]?.withdrawal = updated
            }
        }
        scheduleDeadline()
    }

    /// Wakes the store at the next Quick Match deadline, if any is pending.
    private func scheduleDeadline() {
        deadline?.cancel()
        deadline = nil
        guard let next = ActivityQuickMatchWithdrawal.nextDeadline(
            entries: quickMatchWithdraws.mapValues(\.withdrawal)
        ) else {
            return
        }
        deadline = scheduler.schedule(after: max(0, next - now())) { [weak self] in
            self?.deadlinePassed()
        }
    }

    // MARK: Results

    private func resolve(_ attempt: Attempt, _ resolution: Resolution) {
        let action = attempt.request.action
        let itemID = attempt.itemID
        switch resolution {
        case .opensGame(let gameID):
            record(.succeeded(.gameStarted(gameID: gameID)), for: attempt)
            if attempt.request.hidesOnSuccess, !hiddenIDs.contains(itemID) {
                hiddenIDs.insert(itemID)
            }
            // A closed list is fine. Its replacement belongs to another action.
            attempt.openGame?(gameID)
        case .succeeded(let outcome):
            // The announcement waits before the result publishes, so a row
            // that takes VoiceOver focus as it publishes can claim it.
            announceNextTurn(
                AppAnnouncement(.activityResult(itemID: itemID, action: action), audience: .anyWindow,
                                speech: outcome.text),
                about: itemID
            )
            record(.succeeded(outcome), for: attempt)
            if attempt.request.hidesOnSuccess, !hiddenIDs.contains(itemID) {
                hiddenIDs.insert(itemID)
            }
        case .failed:
            announceNextTurn(
                AppAnnouncement(.activityFailure(itemID: itemID, action: action), audience: .anyWindow,
                                speech: action.failureText),
                about: itemID
            )
            if isObsoleteStart(attempt.request) {
                resolve(attempt, .removed)
            } else {
                record(.failed, for: attempt)
            }
        case .removed:
            guard records[attempt.session]?[itemID]?.attemptID == attempt.id else { return }
            records[attempt.session]?[itemID] = nil
            if attempt.session == chromeSession, chromeSettledAt.removeValue(forKey: itemID) != nil {
                scheduleChromeDeadline()
            }
            publish(attempt.session)
        }
    }

    /// Records a state for the attempt, unless its session ended or a later
    /// attempt took over. The chrome's result starts its 4 s as it settles.
    private func record(_ state: ActivityActionState, for attempt: Attempt) {
        guard records[attempt.session]?[attempt.itemID]?.attemptID == attempt.id else { return }
        records[attempt.session]?[attempt.itemID]?.entry.state = state
        if attempt.session == chromeSession, !state.isPending {
            chromeSettledAt[attempt.itemID] = now()
            scheduleChromeDeadline()
        }
        publish(attempt.session)
    }

    // MARK: The chrome's results

    /// Wakes the store as the chrome's oldest result ends, if one has settled.
    private func scheduleChromeDeadline() {
        chromeDeadline?.cancel()
        chromeDeadline = nil
        guard let oldest = chromeSettledAt.values.min() else { return }
        chromeDeadline = scheduler.schedule(after: max(0, oldest + Self.chromeResultDuration - now())) { [weak self] in
            self?.chromeResultsEnded()
        }
    }

    /// The results that have shown for `chromeResultDuration` go, and the
    /// chrome shows what the window has instead. A Quick Match withdraw that
    /// failed and went with its result has no row left to correct.
    private func chromeResultsEnded() {
        chromeDeadline = nil
        let time = now()
        for (itemID, settled) in chromeSettledAt where time - settled >= Self.chromeResultDuration {
            chromeSettledAt[itemID] = nil
            records[chromeSession]?[itemID] = nil
        }
        quickMatchWithdraws = quickMatchWithdraws.filter { _, withdraw in
            withdraw.attempt.session != chromeSession || withdraw.withdrawal.state.isPending
                || records[chromeSession]?[withdraw.attempt.itemID]?.attemptID == withdraw.attempt.id
        }
        publishChrome()
        scheduleChromeDeadline()
    }

    /// Speaks one turn later, unless the row claimed the result by then. A
    /// SwiftUI state change can apply after a block queued now runs, so the
    /// row's claim never waits for its own redraw.
    private func announceNextTurn(_ announcement: AppAnnouncement, about itemID: String) {
        awaitingAnnouncement[itemID, default: 0] += 1
        let generation = generation
        scheduler.async { [weak self] in
            guard let self, generation == self.generation else { return }
            let stillWaiting = (awaitingAnnouncement[itemID] ?? 1) - 1
            awaitingAnnouncement[itemID] = stillWaiting > 0 ? stillWaiting : nil
            if claimedIDs.remove(itemID) != nil {
                return
            }
            navigator?.announce(announcement)
        }
    }

    private func publish(_ session: UUID) {
        if session == chromeSession {
            publishChrome()
            return
        }
        guard session == sessionOrder.last else { return }
        publishLiveSession()
    }

    private func publishLiveSession() {
        let live = sessionOrder.last.flatMap { records[$0] }?.mapValues(\.entry) ?? [:]
        if entries != live {
            entries = live
        }
    }

    /// The chrome's entries apart from the lists', each attempt in its turn.
    private func publishChrome() {
        let chrome = (records[chromeSession] ?? [:])
            .sorted { $0.value.attemptID < $1.value.attemptID }
            .map { itemID, record in
                ActivityBarResult(itemID: itemID, action: record.entry.action, state: record.entry.state,
                                  display: record.entry.display)
            }
        if chromeResults != chrome {
            chromeResults = chrome
        }
    }
}
