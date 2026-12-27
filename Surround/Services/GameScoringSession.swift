//
//  GameScoringSession.swift
//  Surround
//

import Foundation
import Combine

/// One scoring conversation per game and signed-in account. The windows
/// share the wait for OGS and the chance to refresh after a timeout.
/// Each window keeps its own alerts, selections and game controls.
@MainActor
final class GameScoringSession {
    enum Phase {
        case ready, waiting, unconfirmed, refreshing, refreshed

        var busy: Bool { self == .waiting || self == .refreshing }
    }

    private struct Recovery {
        let id = UUID()
        let snapshot: () -> AnyPublisher<Void, Error>
        let phaseExit: AnyPublisher<Void, Never>
        let connection: AnyPublisher<OGSWebsocketStatus, Never>
        let deadline: () -> AnyPublisher<Void, Never>
        let refresh: () -> Void
    }

    private enum Signal { case snapshot, phaseExit }
    let accountID: Int?
    @Published private(set) var phase = Phase.ready
    private var recovery: Recovery?
    private var observing: AnyCancellable?
    private var waiting: AnyCancellable?

    init(accountID: Int?) {
        self.accountID = accountID
    }

    func perform(
        confirmation: AnyPublisher<Void, Error>,
        connection: AnyPublisher<OGSWebsocketStatus, Never>,
        snapshot: @escaping () -> AnyPublisher<Void, Error>,
        phaseExit: AnyPublisher<Void, Never>,
        deadline: @escaping () -> AnyPublisher<Void, Never>,
        send: () -> Void,
        refresh: @escaping () -> Void,
        onConfirmed: @escaping () -> Void
    ) -> Bool {
        guard self.recovery == nil else { return false }
        let recovery = Recovery(snapshot: snapshot, phaseExit: phaseExit, connection: connection,
                                deadline: deadline, refresh: refresh)
        self.recovery = recovery
        phase = .waiting
        // Observe both before sending. Even an immediate echo can settle
        // the request, and a later reconnect can resolve an uncertain one.
        observe(recovery)
        wait(for: confirmation, in: recovery, success: .ready, onConfirmed: onConfirmed)
        send()
        return true
    }

    func refresh() {
        guard phase == .unconfirmed, let recovery else { return }
        phase = .refreshing
        observe(recovery)
        wait(for: recovery.snapshot(), in: recovery, success: .refreshed)
        recovery.refresh()
    }

    func dismissNotice() {
        if phase == .refreshed { phase = .ready }
    }

    private func observe(_ recovery: Recovery) {
        let snapshots = recovery.snapshot().map { Signal.snapshot }
            .catch { _ in Empty<Signal, Never>() }
        observing = snapshots.merge(with: recovery.phaseExit.map { Signal.phaseExit })
            .receive(on: DispatchQueue.main)
            .sink { [weak self, id = recovery.id] signal in
                guard let self, self.recovery?.id == id else { return }
                // During the original wait a phase exit confirms the action.
                // After uncertainty it only ends recovery. A fresh snapshot
                // always settles the board without claiming the edit worked.
                if signal == .phaseExit && self.phase == .waiting { return }
                self.finish(signal == .snapshot ? .refreshed : .ready)
            }
    }

    private func wait(
        for reply: AnyPublisher<Void, Error>,
        in recovery: Recovery,
        success: Phase,
        onConfirmed: @escaping () -> Void = {}
    ) {
        let confirmed = reply.map { true }.catch { _ in Just(false) }
        let disconnected = recovery.connection.filter { $0 != .connected }.map { _ in false }
        let expired = recovery.deadline().map { false }
        waiting = confirmed.merge(with: disconnected, expired)
            .prefix(1)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, id = recovery.id] acknowledged in
                guard let self, self.recovery?.id == id else { return }
                if acknowledged {
                    self.finish(success)
                    onConfirmed()
                } else {
                    self.waiting = nil
                    self.phase = .unconfirmed
                }
            }
    }

    private func finish(_ phase: Phase) {
        recovery = nil
        observing = nil
        waiting = nil
        self.phase = phase
    }
}
