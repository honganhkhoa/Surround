//
//  ConnectionStatusSource.swift
//  Surround
//
//  One window's connection status, for the screens that show it. The
//  window's root owns it (ConnectionStatusHost.swift) and shares it with
//  every screen that says it: root screens and their Activity bar, the Now
//  section, games, Activity's lists, conversations and the moderator
//  superchat cover. Only captures, which have no window source, give a list
//  its own. It feeds `ConnectionStatusModel` from the window's `OGSService`
//  socket status, the device's network path and whether the window is on
//  screen, and wakes itself at the model's next deadline.
//

import Combine
import Foundation

/// The device's network path, for `ConnectionStatusSource`.
protocol NetworkPathMonitoring: AnyObject {
    /// The current status at once, then each change, on the main queue.
    var pathStatus: AnyPublisher<NetworkPathStatus, Never> { get }
}

/// A path that never changes, for the offline UI-test roots, previews and tests.
final class ConstantNetworkPath: NetworkPathMonitoring {
    static let satisfied = ConstantNetworkPath(.satisfied)

    let pathStatus: AnyPublisher<NetworkPathStatus, Never>

    init(_ status: NetworkPathStatus) {
        pathStatus = Just(status).eraseToAnyPublisher()
    }
}

#if DEBUG
/// The clock of a UI test's held outage (TESTING.md). What a journey reads
/// while a window says "Reconnecting…" must not depend on how long its launch
/// and its steps took, and a journey that needs "Can't reach OGS" should not
/// wait 30 s for it. On this clock a window's source waits `unreachableDelay`
/// where the rule waits 30 s, longer than any journey, so the outage keeps
/// saying "Reconnecting…" until `passUnreachableDelay()` moves the clock on
/// by that much, which wakes every source whose deadline it passes. All else
/// runs in real time: the 2 s rules, and the next outage's wait.
///
/// Main thread only, like the sources it wakes.
final class HeldOutageClock: OGSWebsocketScheduling {
    static let shared = HeldOutageClock()

    /// What a source on this clock waits before "Can't reach OGS".
    static let unreachableDelay: TimeInterval = 3_600

    private struct Work {
        let deadline: TimeInterval
        let block: () -> Void
        let timer: Cancellable
    }

    private let scheduler: OGSWebsocketScheduling
    private let uptime: () -> TimeInterval
    private var passed: TimeInterval = 0
    private var nextID = 0
    private var pending = [Int: Work]()

    /// - Parameters:
    ///   - scheduler: Runs the work in real time.
    ///   - uptime: Seconds of real time on that scheduler's clock.
    init(
        scheduler: OGSWebsocketScheduling = OGSMainQueueWebsocketScheduler.shared,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.scheduler = scheduler
        self.uptime = uptime
    }

    /// Real time, plus every wait passed so far.
    var now: TimeInterval { uptime() + passed }

    func async(_ block: @escaping () -> Void) {
        scheduler.async(block)
    }

    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> Cancellable {
        nextID += 1
        let id = nextID
        pending[id] = Work(deadline: now + delay, block: block, timer: timer(for: id, after: delay))
        return AnyCancellable { [weak self] in
            self?.pending.removeValue(forKey: id)?.timer.cancel()
        }
    }

    /// The real timer that runs `id`'s work, if it is still pending then.
    private func timer(for id: Int, after delay: TimeInterval) -> Cancellable {
        scheduler.schedule(after: delay) { [weak self] in
            self?.pending.removeValue(forKey: id)?.block()
        }
    }

    func scheduleRepeating(every interval: TimeInterval, _ block: @escaping () -> Void) -> Cancellable {
        scheduler.scheduleRepeating(every: interval, block)
    }

    /// The held wait passes at once: an outage that says "Reconnecting…"
    /// says "Can't reach OGS". One begun afterwards, by a Retry too, is held
    /// again. Work the clock doesn't reach waits the rest in real time.
    func passUnreachableDelay() {
        passed += Self.unreachableDelay
        let time = now
        for id in pending.keys.sorted() {
            guard let work = pending[id] else { continue }
            work.timer.cancel()
            if work.deadline <= time {
                pending.removeValue(forKey: id)
                work.block()
            } else {
                pending[id] = Work(deadline: work.deadline, block: work.block,
                                   timer: timer(for: id, after: work.deadline - time))
            }
        }
    }
}
#endif

/// Main thread only, like `OGSService`. A source starts off screen and says
/// nothing until its host calls `setVisible(true)`.
final class ConnectionStatusSource: ObservableObject {
    @Published private(set) var status = ConnectionStatusModel.Status.hidden
    /// The window's socket has been open at least once since the source
    /// started, on screen or not. Until then the window is still making its
    /// first connection; only after it can a connection be lost.
    @Published private(set) var hasConnected = false

    /// What VoiceOver should hear. The app posts these once per app, from
    /// the frontmost window; a window never posts its own.
    var announcements: AnyPublisher<ConnectionStatusModel.Announcement, Never> {
        announcementSubject.eraseToAnyPublisher()
    }

    private var state = ConnectionStatusModel.State()
    private let announcementSubject = PassthroughSubject<ConnectionStatusModel.Announcement, Never>()
    private let reconnect: () -> Void
    private let scheduler: OGSWebsocketScheduling
    private let now: () -> TimeInterval
    private var wakeUp: Cancellable?
    private var subscriptions = Set<AnyCancellable>()

    /// - Parameters:
    ///   - socketIsConnected: Whether the window's socket is open, current
    ///     value first.
    ///   - path: The device's network path, shared by every window.
    ///   - reconnect: A fresh connection attempt with the backoff reset.
    ///   - scheduler: Wakes the source at the model's deadlines.
    ///   - now: Seconds on the scheduler's clock. The default stops while the
    ///     device sleeps, as `DispatchTime` does.
    ///   - unreachableDelay: How long an outage says "Reconnecting…": the
    ///     rule's 30 s, but for a UI test's held clock.
    init(
        socketIsConnected: AnyPublisher<Bool, Never>,
        path: NetworkPathMonitoring,
        reconnect: @escaping () -> Void,
        scheduler: OGSWebsocketScheduling = OGSMainQueueWebsocketScheduler.shared,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        unreachableDelay: TimeInterval = ConnectionStatusModel.unreachableDelay
    ) {
        self.reconnect = reconnect
        self.scheduler = scheduler
        self.now = now
        state.unreachableDelay = unreachableDelay
        socketIsConnected
            .removeDuplicates()
            .sink { [weak self] in self?.send(.socket(isConnected: $0)) }
            .store(in: &subscriptions)
        path.pathStatus
            .removeDuplicates()
            .sink { [weak self] in self?.send(.path($0)) }
            .store(in: &subscriptions)
    }

    /// A window's source. Signed-out windows count too: public games use the
    /// socket.
    convenience init(
        ogs: OGSService,
        path: NetworkPathMonitoring,
        scheduler: OGSWebsocketScheduling = OGSMainQueueWebsocketScheduler.shared,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        unreachableDelay: TimeInterval = ConnectionStatusModel.unreachableDelay
    ) {
        self.init(
            // `socketStatus` republishes `.reconnecting` on every failed
            // attempt; the designated initializer drops the repeats.
            socketIsConnected: ogs.$socketStatus.map { $0 == .connected }.eraseToAnyPublisher(),
            path: path,
            reconnect: { [weak ogs] in ogs?.retryConnection() },
            scheduler: scheduler,
            now: now,
            unreachableDelay: unreachableDelay
        )
    }

    #if DEBUG
    /// A window's source on a UI test's held clock: its outage says
    /// "Reconnecting…" until the clock passes the wait.
    convenience init(ogs: OGSService, path: NetworkPathMonitoring, heldBy clock: HeldOutageClock) {
        self.init(ogs: ogs, path: path, scheduler: clock, now: { clock.now },
                  unreachableDelay: HeldOutageClock.unreachableDelay)
    }
    #endif

    deinit {
        wakeUp?.cancel()
    }

    /// Whether the window is on screen: its scene is not in the background.
    func setVisible(_ isVisible: Bool) {
        send(.visibility(isVisible))
    }

    /// Retry, from "Can't reach OGS · Retry".
    func retry() {
        send(.retry)
    }

    private func send(_ event: ConnectionStatusModel.Event) {
        let time = now()
        let effects = ConnectionStatusModel.reduce(&state, event, now: time)
        let newStatus = ConnectionStatusModel.status(state, now: time)
        if newStatus != status {
            status = newStatus
        }
        if state.hasConnected != hasConnected {
            hasConnected = state.hasConnected
        }
        scheduleWakeUp(at: ConnectionStatusModel.nextDeadline(state, now: time), from: time)
        for effect in effects {
            switch effect {
            case .connect:
                reconnect()
            case .announce(let announcement):
                announcementSubject.send(announcement)
            }
        }
    }

    private func scheduleWakeUp(at deadline: TimeInterval?, from time: TimeInterval) {
        wakeUp?.cancel()
        wakeUp = nil
        guard let deadline else { return }
        wakeUp = scheduler.schedule(after: max(0, deadline - time)) { [weak self] in
            self?.send(.tick)
        }
    }
}

extension ConnectionStatusModel.Announcement {
    /// Whether a window's root posts what its source reports, from the place
    /// the selected tab shows and the platform: from every screen, a root, a
    /// conversation or a game, since each says the window's status, and on
    /// the Mac too, whose VoiceOver users would otherwise hear nothing of an
    /// outage. Once per app, from the window in front, as `AppAnnouncer`
    /// decides. Activity's lists and the moderator cover never post.
    static func windowPosts(from place: ActivityModel.Place, on platform: ActivityHostPolicy.Platform) -> Bool {
        true
    }

    /// What the app posts for it: once per app, from the window the user is
    /// in, with "Connected" at low priority.
    var appAnnouncement: AppAnnouncement {
        switch self {
        case .reconnecting:
            AppAnnouncement(.connection(self), audience: .frontmostWindow, speech: String(
                localized: "Reconnecting to OGS",
                comment: "VoiceOver: spoken once when the app loses its connection to OGS and starts reconnecting"
            ))
        case .unreachable:
            AppAnnouncement(.connection(self), audience: .frontmostWindow, speech: String(
                localized: "Can’t reach OGS",
                comment: "Activity: under the title while the app can't connect to OGS; shown with Retry"
            ))
        case .connected:
            AppAnnouncement(.connection(self), audience: .frontmostWindow,
                            speech: String(localized: "Connected", comment: "Connection status"),
                            priority: .low)
        }
    }
}
