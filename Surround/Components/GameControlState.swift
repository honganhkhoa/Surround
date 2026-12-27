//
//  GameControlState.swift
//  Surround
//

import Foundation
import Combine

/// Only a pending stone is a keyboard submission. A pass and the two
/// ways of ending a game always open a confirmation. Keep local actions
/// available during a disconnect, including removing a pending stone.
enum GamePlayAction: Hashable {
    case enterCoordinate, submit, clear, pass, undo, cancel, resign, estimate, acceptScore
}

struct GamePlayAvailability: Equatable {
    private(set) var actions: Set<GamePlayAction> = []

    init(isPlaying: Bool, turn: Bool, inPlay: Bool, handicapPlacement: Bool,
         canCancel: Bool, canUndo: Bool, hasUndoRequest: Bool, needsScoreAcceptance: Bool,
         allowsEstimate: Bool, connected: Bool, blocked: Bool, preview: Bool, pending: Move?) {
        guard !blocked, !preview else { return }
        if case .placeStone = pending { actions.insert(.clear) }
        if inPlay, allowsEstimate { actions.insert(.estimate) }
        guard isPlaying, connected else { return }
        actions.insert(canCancel ? .cancel : .resign)
        if needsScoreAcceptance { actions.insert(.acceptScore) }
        guard inPlay else {
            if pending == nil { actions.insert(.enterCoordinate) }
            return
        }
        if canUndo, !hasUndoRequest, pending == nil { actions.insert(.undo) }
        guard turn else { return }
        if pending == nil, !hasUndoRequest { actions.insert(.enterCoordinate) }
        if case .placeStone = pending, !hasUndoRequest {
            actions.insert(.submit)
        } else if pending == nil, !handicapPlacement {
            actions.insert(.pass)
        }
    }
}

/// Snapshot for both the sheet’s diagram and edits to the selected position.
/// Once the tool or a label changes, the displayed proposal is out of date.
struct AnalysisBoardTools: Equatable {
    var tool: AnalyzeBoardTool = .moves
    var markups: BoardMarkups = [:]

    func editing(_ point: BoardPoint) -> BoardMarkups? {
        guard tool != .moves else { return nil }
        var result = markups
        if tool.clears(markups[point]) {
            guard markups[point]?.isVisible == true else { return nil }
            result[point] = nil
        } else {
            result.paint(tool, at: point)
        }
        return result
    }
}

/// A coordinate previews a legal move on the original board. The local
/// demo uses the same rules without needing an OGS account or connection.
struct BoardCoordinateRequest: Identifiable {
    let id = UUID()
    let position: BoardPosition
    let placementRule: BoardPosition.PlacementRule
    let analysis: AnalysisBoardTools?
    var isAnalysis: Bool { analysis != nil }
    var editsMarks: Bool { analysis.map { $0.tool != .moves } ?? false }
    private let allowsPlacement: Bool

    init(game: Game) {
        position = game.currentPosition
        analysis = nil
        allowsPlacement = game.gamePhase != .stoneRemoval
        placementRule = game.placementRule(from: position)
    }

    init(game: Game, analyzing selected: BoardPosition, tools: AnalysisBoardTools) {
        position = selected
        analysis = tools
        allowsPlacement = tools.tool == .moves
        placementRule = game.placementRule(from: selected)
    }

    func updatedMarks(_ coordinate: String) -> BoardMarkups? {
        guard editsMarks, let point = BoardPoint(coordinate: coordinate, width: position.width, height: position.height)
        else { return nil }
        return analysis?.editing(point)
    }

    func matches(_ game: Game) -> Bool {
        !isAnalysis && position === game.currentPosition
            && placementRule == game.placementRule(from: position)
    }

    func candidate(_ coordinate: String) -> (move: Move, position: BoardPosition)? {
        guard allowsPlacement,
              let point = BoardPoint(coordinate: coordinate, width: position.width, height: position.height),
              let next = point.placement(on: position, rule: placementRule) else { return nil }
        return (point.move, next)
    }
}

/// A local move or annotation belongs to a particular window's tree and
/// selection. It takes the analysis path even at the live position.
struct AnalysisCoordinateRequest: Identifiable {
    let board: BoardCoordinateRequest
    private let owner: ObjectIdentifier
    private let tree: ObjectIdentifier
    private let accountID: Int?
    private let revision: UInt64
    var id: UUID { board.id }

    init?(game: Game, account: Int?, selected: BoardPosition, tools: AnalysisBoardTools = .init()) {
        guard game.analysisAvailable, game.moveTree.contains(selected) else { return nil }
        board = BoardCoordinateRequest(game: game, analyzing: selected, tools: tools)
        owner = ObjectIdentifier(game)
        tree = ObjectIdentifier(game.moveTree)
        accountID = account
        revision = selected.scoringRevision
    }

    func matches(_ game: Game, account: Int?, selected: BoardPosition?, tools: AnalysisBoardTools = .init()) -> Bool {
        guard board.analysis == tools, let selected, selected === board.position, selected.scoringRevision == revision,
              accountID == account, owner == ObjectIdentifier(game),
              tree == ObjectIdentifier(game.moveTree), game.moveTree.contains(selected) else { return false }
        return game.analysisAvailable && board.placementRule == game.placementRule(from: selected)
    }

    func add(_ coordinate: String, in game: Game, account: Int?, selected: BoardPosition?,
             tools: AnalysisBoardTools = .init()) -> BoardPosition? {
        guard matches(game, account: account, selected: selected, tools: tools),
              let move = board.candidate(coordinate)?.move else { return nil }
        return try? game.makeMove(move: move, fromAnalyticsPosition: board.position)
    }
}

/// A read-only proposal. A group can span empty points or cover many
/// intersections. Keep the exact selection until the player sends it.
struct ScoringSelection: Equatable {
    let point: BoardPoint
    let option: StoneRemovalOption
    let state: PointState
    let restoring: Bool
    let points: Set<[Int]>

    init?(coordinate: String, option: StoneRemovalOption, on board: BoardPosition) {
        guard let point = BoardPoint(coordinate: coordinate, width: board.width, height: board.height) else { return nil }
        self.init(point: point, option: option, on: board)
    }

    init?(point: BoardPoint, option: StoneRemovalOption, on board: BoardPosition) {
        guard let points = option.points(at: point, on: board), !points.isEmpty else { return nil }
        self.point = point
        self.option = option
        self.state = board[point.row, point.column]
        self.restoring = board.removedStones?.contains([point.row, point.column]) == true
        self.points = points
    }

    func coordinates(on board: BoardPosition) -> String {
        points.map { BoardPoint(row: $0[0], column: $0[1]) }.sorted().compactMap {
            $0.coordinate(width: board.width, height: board.height)
        }.joined(separator: ", ")
    }
}

/// A move belongs to the player whose turn opened the sheet. Both
/// players can edit a score, but only while its proposal is current.
struct GameCoordinateRequest: Identifiable {
    private struct Proposal: Equatable {
        let gameRevision: UInt64
        let positionRevision: UInt64
        let player: StoneColor?

        init(_ game: Game) {
            gameRevision = game.scoringRevision
            positionRevision = game.currentPosition.scoringRevision
            player = game.userStoneColor
        }
    }

    let gameID: GameID
    let accountID: Int
    let board: BoardCoordinateRequest
    private let proposal: Proposal?
    var isScoring: Bool { proposal != nil }
    var id: UUID { board.id }

    init(game: Game, accountID: Int) {
        self.gameID = game.ID
        self.accountID = accountID
        self.board = BoardCoordinateRequest(game: game)
        self.proposal = game.gamePhase == .stoneRemoval ? Proposal(game) : nil
    }

    func matches(_ game: Game, account: Int?) -> Bool {
        guard gameID == game.ID, accountID == account, board.matches(game),
              board.position.estimatedScores == nil, let player = game.userStoneColor else { return false }
        if let proposal {
            return game.gamePhase == .stoneRemoval && proposal == Proposal(game)
        }
        return game.gamePhase == .play && game.isUserTurn && player == board.position.nextToMove
            && !game.hasCurrentUndoRequest
    }

    func reviewedPoints(_ selection: ScoringSelection, in game: Game, account: Int?) -> Set<[Int]>? {
        guard isScoring, matches(game, account: account),
              selection == ScoringSelection(point: selection.point, option: selection.option, on: game.currentPosition)
        else { return nil }
        return selection.points
    }
}

struct GameControlConfirmation: Identifiable {
    enum Kind {
        case pass
        case resume
        case resign
        case cancel
        /// Score proposals can change under a visible confirmation.
        case acceptScore(position: ObjectIdentifier, stones: Set<[Int]>)

        func applies(to game: Game) -> Bool {
            switch self {
            case .pass: return game.isUserTurn && game.userStoneColor == game.currentPosition.nextToMove
            case .resume: return game.isUserPlaying && game.gamePhase == .stoneRemoval
            case .resign: return game.isUserPlaying && game.gamePhase != .finished && !game.canBeCancelled
            case .cancel: return game.isUserPlaying && game.canBeCancelled
            case let .acceptScore(position, stones):
                guard game.isUserPlaying, game.gamePhase == .stoneRemoval,
                      let color = game.userStoneColor else { return false }
                return position == ObjectIdentifier(game.currentPosition)
                    && stones == (game.currentPosition.removedStones ?? [])
                    && game.removedStonesAccepted[color] != game.currentPosition.removedStones
            }
        }
    }

    let id = UUID()
    let kind: Kind
    let gameID: GameID
    let accountID: Int?
}

struct GameRematchPresentation: Identifiable {
    let gameID: GameID
    let challenge: OGSChallengeTemplate

    var id: GameID { gameID }
}

/// Retained by the game screen, independently of its adaptive control rows.
/// Resetting this owner stops local observation; it cannot retract a command
/// that has already been sent to OGS.
@MainActor
final class GameControlState: ObservableObject {
    enum ScoringNotice: Equatable {
        case unconfirmed
        case refreshing
        case refreshed
    }

    private struct Context: Equatable {
        let gameID: GameID
        let accountID: Int?
    }

    private struct Request {
        let id: UUID
        let onCancel: () -> Void
        var cancellable: AnyCancellable?
    }

    /// An estimate this screen put on a position, while nothing has
    /// replaced or cleared it since: another window can, with an estimate
    /// equal to this one too.
    private final class OwnEstimate {
        private(set) var isCurrent = true
        private var observation: AnyCancellable?

        init(on position: BoardPosition) {
            observation = position.$estimatedScores.dropFirst().sink { [weak self] _ in
                self?.isCurrent = false
            }
        }
    }

    @Published private(set) var isBusy = false
    @Published var coordinateRequest: GameCoordinateRequest?
    // Return in the coordinate field only selects a point. Even with
    // one-click play enabled, that particular stone needs Submit.
    weak var typedStone: BoardPosition?

    func canAutoSubmit(_ position: BoardPosition?) -> Bool {
        guard let position else { return false }
        return position !== typedStone
    }
    @Published var confirmation: GameControlConfirmation?
    @Published var rematchPresentation: GameRematchPresentation?
    @Published private(set) var scoringNotice: ScoringNotice?
    var requiresScoringRefresh: Bool { scoringNotice == .unconfirmed || scoringNotice == .refreshing }

    var blocksGameActions: Bool { isBusy || requiresScoringRefresh }

    private var context: Context?
    private var request: Request?
    /// The request of an estimate that was asked for, to tell it from the
    /// other requests when the board is given to something else.
    private var estimateRequestID: UUID?
    /// The estimates this screen put on the game's positions. An estimate is
    /// stored on the position, which every window on the game shares; these
    /// are the ones this screen may take away without being asked, while the
    /// position still carries them.
    private let ownEstimates = NSMapTable<BoardPosition, OwnEstimate>.weakToStrongObjects()
    private var scoring: GameScoringSession?
    private var scoringObservation: AnyCancellable?
    private var scoringOwner = UUID()
    private let scoringDeadline: () -> AnyPublisher<Void, Never>
    private let haptics: MoveCommitHaptics

    init(scoringDeadline: @escaping () -> AnyPublisher<Void, Never> = {
        Just(())
            .delay(for: .seconds(15), scheduler: DispatchQueue.main)
            .eraseToAnyPublisher()
    }, haptics: MoveCommitHaptics? = nil) {
        self.scoringDeadline = scoringDeadline
        self.haptics = haptics ?? SystemMoveCommitHaptics.shared
    }

    deinit {
        request?.cancellable?.cancel()
        let onCancel = request?.onCancel
        Task { @MainActor in onCancel?() }
    }

    func updateContext(gameID: GameID, accountID: Int?) {
        let newContext = Context(gameID: gameID, accountID: accountID)
        guard context != newContext else { return }
        context = newContext
        confirmation = nil
        coordinateRequest = nil
        typedStone = nil
        rematchPresentation = nil
        scoringObservation = nil
        scoring = nil
        scoringNotice = nil
        let previousRequest = request
        request = nil
        estimateRequestID = nil
        isBusy = false
        previousRequest?.cancellable?.cancel()
        previousRequest?.onCancel()
    }

    func matches(gameID: GameID, accountID: Int?) -> Bool {
        context == Context(gameID: gameID, accountID: accountID)
    }

    func confirm(
        _ kind: GameControlConfirmation.Kind,
        gameID: GameID,
        accountID: Int?
    ) {
        updateContext(gameID: gameID, accountID: accountID)
        guard !blocksGameActions else { return }
        confirmation = GameControlConfirmation(
            kind: kind, gameID: gameID, accountID: accountID
        )
    }

    func presentRematch(
        _ challenge: OGSChallengeTemplate,
        gameID: GameID,
        accountID: Int?
    ) {
        updateContext(gameID: gameID, accountID: accountID)
        guard !blocksGameActions else { return }
        rematchPresentation = GameRematchPresentation(
            gameID: gameID, challenge: challenge
        )
    }

    /// The publisher is created only after reserving the request, so a second
    /// control row cannot send the same action while the first one is pending.
    @discardableResult
    func performRequest<P: Publisher>(
        gameID: GameID,
        accountID: Int?,
        publisher: () -> P,
        receiveValue: @escaping (P.Output) -> Void,
        receiveFailure: @escaping (P.Failure) -> Void = { _ in },
        onCancel: @escaping () -> Void = {}
    ) -> Bool {
        updateContext(gameID: gameID, accountID: accountID)
        guard !blocksGameActions else { return false }
        let requestID = UUID()
        request = Request(id: requestID, onCancel: onCancel)
        isBusy = true

        let cancellable = publisher()
            .prefix(1)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                guard let self, self.request?.id == requestID else { return }
                if case .failure(let error) = completion {
                    receiveFailure(error)
                }
                self.finishRequest(requestID)
            } receiveValue: { [weak self] value in
                guard let self, self.request?.id == requestID else { return }
                receiveValue(value)
                self.finishRequest(requestID)
            }
        if request?.id == requestID {
            request?.cancellable = cancellable
        } else {
            cancellable.cancel()
        }
        return true
    }

    private func finishRequest(_ requestID: UUID) {
        guard request?.id == requestID else { return }
        let completedRequest = request
        request = nil
        if estimateRequestID == requestID { estimateRequestID = nil }
        isBusy = scoring?.phase.busy == true
        completedRequest?.cancellable?.cancel()
    }

    /// The one path for Submit, auto-submit and a confirmed pass. Once the
    /// request goes out on a connected socket, a stone placement is
    /// committed under the request's own ID: boards in every window play it
    /// at once and skip OGS's echo of it, and one impact plays with its
    /// click. A refusal plays an error here and withdraws just this commit
    /// everywhere, even after this screen has moved on. An answer lost with
    /// the connection or never received does neither, since OGS may have
    /// taken the move: the board settles it. Passes are sent without either.
    /// Any move sent holds every window's voice countdown briefly, until
    /// the board moves on or OGS refuses this request. Returns whether the
    /// request was sent.
    @discardableResult
    func submitMove(
        _ move: Move,
        game: Game,
        using ogs: OGSService,
        reviewCoordinator: AppReviewCoordinator?,
        onConfirmed: @escaping () -> Void
    ) -> Bool {
        guard !ogs.hasPendingMove(in: game) else { return false }
        if game.gameData != nil, ogs.socketStatus == .connected {
            guard game.isUserTurn, game.userStoneColor == game.currentPosition.nextToMove else { return false }
        }
        let userID = ogs.user?.id
        let submittedPosition = game.currentPosition
        let expectedMoveNumber = submittedPosition.lastMoveNumber + 1
        var reviewSubmission: AppReviewSubmission?
        var answer: AnyPublisher<Void, Error>?
        var committed = false
        let haptics = self.haptics
        let requestID = UUID()

        let sent = performRequest(
            gameID: game.ID,
            accountID: userID,
            publisher: {
                if let gameID = game.ogsID,
                   gameID > 0, userID != nil,
                   game.gameData?.gameId == gameID,
                   game.isUserPlaying, game.isUserTurn {
                    reviewSubmission = reviewCoordinator?.beginMove(
                        gameID: gameID,
                        correspondence: game.gameData?.timeControl.speed
                            == .correspondence
                    )
                }
                let submission = ogs.submitMove(move: move, forGame: game)
                answer = submission
                return submission.zip(ogs.positionAfterSubmission(
                    in: game, from: submittedPosition.lastMoveNumber
                ))
            },
            receiveValue: { _, confirmedPosition in
                if let reviewSubmission {
                    let confirmed = ogs.user?.id == userID
                        && game.isUserPlaying
                        && AppReviewGameActivity.confirmsSubmittedMove(
                            move, moveNumber: expectedMoveNumber,
                            from: submittedPosition, in: confirmedPosition
                        )
                    reviewCoordinator?.finishMove(
                        reviewSubmission, succeeded: confirmed
                    )
                }
                onConfirmed()
            },
            receiveFailure: { error in
                if let reviewSubmission {
                    reviewCoordinator?.finishMove(
                        reviewSubmission, succeeded: false
                    )
                }
                // The optimistic impact already played for a refused stone.
                if committed, Self.wasRefused(error, move: move, moveNumber: expectedMoveNumber,
                                              from: submittedPosition, in: game) {
                    haptics.playRefusal()
                }
            },
            onCancel: {
                if let reviewSubmission {
                    reviewCoordinator?.abandonMove(reviewSubmission)
                }
            }
        )
        // The socket sends on its own queue after this returns, and fails a
        // command with not_sent when it is down; OGSService refuses a game
        // without data before sending. Commit only what can go out.
        guard sent, let answer, ogs.socketStatus == .connected, game.gameData != nil else { return sent }
        game.recordSentMove(Game.SentMove(
            id: requestID, fromMoveNumber: submittedPosition.lastMoveNumber, date: Date()
        ))
        committed = game.commitMove(move, from: submittedPosition, id: requestID) != nil
        if committed {
            haptics.playCommit()
        }
        Self.whenRefused(answer, move: move, moveNumber: expectedMoveNumber,
                         from: submittedPosition, in: game) {
            // A refused move's turn goes on, and so does its countdown.
            game.clearSentMove(id: requestID)
            if committed {
                game.withdrawMoveCommit(id: requestID)
            }
        }
        return sent
    }

    /// Whether a failed submission means OGS did not take the move. An
    /// answer lost with the connection, or never received, can follow a
    /// move OGS took and even echoed, so it is no refusal, and nor is any
    /// failure once the board shows the move.
    static func wasRefused(_ error: Error, move: Move, moveNumber: Int,
                           from position: BoardPosition, in game: Game) -> Bool {
        if error is OGSMoveUnansweredError { return false }
        return !AppReviewGameActivity.confirmsSubmittedMove(
            move, moveNumber: moveNumber, from: position, in: game.currentPosition
        )
    }

    /// Answers that a screen may no longer wait for: leaving it cancels its
    /// request, but every window's record of the move follows OGS's answer.
    private static var refusalWatchers: [UUID: AnyCancellable] = [:]

    /// Runs `onRefusal` if OGS refuses the move, whatever the screen that
    /// sent it has done since. The socket fails an answer that never comes
    /// within its timeout, so each watcher ends.
    private static func whenRefused(
        _ answer: AnyPublisher<Void, Error>, move: Move, moveNumber: Int,
        from position: BoardPosition, in game: Game, onRefusal: @escaping () -> Void
    ) {
        let watcherID = UUID()
        var finished = false
        let watcher = answer.sink { completion in
            finished = true
            refusalWatchers[watcherID] = nil
            if case .failure(let error) = completion,
               wasRefused(error, move: move, moveNumber: moveNumber, from: position, in: game) {
                onRefusal()
            }
        } receiveValue: { _ in }
        if !finished {
            refusalWatchers[watcherID] = watcher
        }
    }

    func toggleRemovedStones(
        _ stones: Set<[Int]>,
        game: Game,
        using ogs: OGSService,
        onConfirmed: @escaping () -> Void
    ) {
        guard !stones.isEmpty, game.gamePhase == .stoneRemoval else { return }
        let position = game.currentPosition
        let expected = stones.subtracting(position.removedStones ?? [])
        observeScoring(for: game, using: ogs)
        let phaseExit = ogs.scoringPhaseExits(game: game)
        let confirmation = position.$removedStones
            // Other players may change different groups in the same update.
            // Only the requested intersections acknowledge this toggle.
            .filter { ($0 ?? []).intersection(stones) == expected }
            .map { _ in () }
            .merge(with: phaseExit)
            .setFailureType(to: Error.self)
            .eraseToAnyPublisher()
        performScoringRequest(
            gameID: game.ID,
            accountID: ogs.user?.id,
            confirmation: confirmation,
            connection: ogs.$socketStatus.eraseToAnyPublisher(),
            snapshot: { ogs.scoringSnapshots(game: game) },
            phaseExit: phaseExit,
            send: {
                // The service emits immediately. The retained waiter owns
                // confirmation; this local Future does not acknowledge OGS.
                _ = ogs.toggleRemovedStones(stones: stones, forGame: game)
            },
            refresh: { ogs.refreshScoringState(game: game) },
            onConfirmed: onConfirmed
        )
    }

    func acceptRemovedStones(game: Game, using ogs: OGSService) {
        guard game.gamePhase == .stoneRemoval,
              let color = game.userStoneColor else { return }
        let stones = game.currentPosition.removedStones ?? []
        guard game.removedStonesAccepted[color] != stones else { return }
        let acceptance = game.$removedStonesAccepted
            .filter { $0[color] == stones }
            .map { _ in () }
        observeScoring(for: game, using: ogs)
        let phaseExit = ogs.scoringPhaseExits(game: game)
        performScoringRequest(
            gameID: game.ID,
            accountID: ogs.user?.id,
            confirmation: acceptance.merge(with: phaseExit)
                .setFailureType(to: Error.self).eraseToAnyPublisher(),
            connection: ogs.$socketStatus.eraseToAnyPublisher(),
            snapshot: { ogs.scoringSnapshots(game: game) },
            phaseExit: phaseExit,
            send: { ogs.acceptRemovedStone(game: game) },
            refresh: { ogs.refreshScoringState(game: game) }
        )
    }

    func resumeGameFromStoneRemoval(game: Game, using ogs: OGSService) {
        guard game.gamePhase == .stoneRemoval else { return }
        observeScoring(for: game, using: ogs)
        let phaseExit = ogs.scoringPhaseExits(game: game)
        performScoringRequest(
            gameID: game.ID,
            accountID: ogs.user?.id,
            confirmation: phaseExit.setFailureType(to: Error.self)
                .eraseToAnyPublisher(),
            connection: ogs.$socketStatus.eraseToAnyPublisher(),
            snapshot: { ogs.scoringSnapshots(game: game) },
            phaseExit: phaseExit,
            send: { ogs.resumeGameFromStoneRemoval(game: game) },
            refresh: { ogs.refreshScoringState(game: game) }
        )
    }

    /// Subscribe before sending, so even an immediate response is observed.
    /// This seam also lets tests drive silence, disconnects, and fresh snapshots
    /// without sending an OGS command or waiting for a wall-clock timeout.
    @discardableResult
    func performScoringRequest(
        gameID: GameID,
        accountID: Int?,
        confirmation: AnyPublisher<Void, Error>,
        connection: AnyPublisher<OGSWebsocketStatus, Never>,
        snapshot: @escaping () -> AnyPublisher<Void, Error>,
        phaseExit: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        send: () -> Void,
        refresh: @escaping () -> Void,
        onConfirmed: @escaping () -> Void = {}
    ) -> Bool {
        updateContext(gameID: gameID, accountID: accountID)
        guard !blocksGameActions else { return false }
        if scoring == nil { bindScoring(GameScoringSession(accountID: accountID)) }
        guard let scoring else { return false }
        return scoring.perform(confirmation: confirmation, connection: connection, snapshot: snapshot,
                               phaseExit: phaseExit, deadline: scoringDeadline, send: send,
                               refresh: refresh) { [weak self, owner = scoringOwner] in
            // A response belongs only to the page that sent this action.
            guard let self, self.scoring != nil, self.scoringOwner == owner else { return }
            onConfirmed()
        }
    }

    /// A second board starts watching when it appears, before the user
    /// can submit a competing toggle, acceptance or request to resume.
    func observeScoring(for game: Game, using ogs: OGSService) {
        updateContext(gameID: game.ID, accountID: ogs.user?.id)
        bindScoring(ogs.scoringSession(for: game.ID))
    }

    private func bindScoring(_ session: GameScoringSession) {
        guard scoring !== session else { return }
        scoringOwner = UUID()
        scoring = session
        scoringObservation = session.$phase.sink { [weak self] phase in
            guard let self else { return }
            let notice: ScoringNotice?
            switch phase {
            case .ready, .waiting: notice = nil
            case .unconfirmed: notice = .unconfirmed
            case .refreshing: notice = .refreshing
            case .refreshed: notice = .refreshed
            }
            if self.scoringNotice != notice { self.scoringNotice = notice }
            let busy = self.request != nil || phase.busy
            if self.isBusy != busy { self.isBusy = busy }
            if busy, self.confirmation != nil { self.confirmation = nil }
            if busy, self.coordinateRequest != nil { self.coordinateRequest = nil }
        }
    }

    func refreshScoringState() {
        guard !isBusy else { return }
        scoring?.refresh()
    }

    func dismissScoringNotice() {
        scoring?.dismissNotice()
    }

    func estimateTerritory(game: Game, using ogs: OGSService) {
        let position = game.currentPosition
        let revision = position.scoringRevision
        let gameRevision = game.scoringRevision
        let phase = game.gamePhase
        let started = performRequest(
            gameID: game.ID,
            accountID: ogs.user?.id,
            publisher: { position.estimateTerritory(on: game.computeQueue) },
            receiveValue: { [weak self] estimatedTerritory in
                guard game.currentPosition === position,
                      position.scoringRevision == revision,
                      game.scoringRevision == gameRevision,
                      game.gamePhase == phase else { return }
                position.estimatedScores = estimatedTerritory
                self?.ownEstimates.setObject(OwnEstimate(on: position), forKey: position)
            }
        )
        // A refused request leaves the one that is pending as it was.
        if started { estimateRequestID = request?.id }
    }

    /// Drops an estimate that was asked for and has not come yet. An
    /// estimate that has come is on the position and is cleared there; one
    /// still on its way would land on the board after the choice that was
    /// meant to replace it.
    func cancelPendingEstimate() {
        guard let estimateRequestID, request?.id == estimateRequestID else { return }
        finishRequest(estimateRequestID)
    }

    /// Clears the game's estimate, whichever window asked for it, and drops
    /// one still on its way: the Estimate chip's tap, and a variation or a
    /// move picked in chat, which every window on the game would otherwise
    /// see the estimate end anyway.
    func clearEstimate(of game: Game) {
        cancelPendingEstimate()
        let position = game.currentPosition
        ownEstimates.removeObject(forKey: position)
        if position.estimatedScores != nil { position.estimatedScores = nil }
    }

    /// Ends this screen's own estimate of the game when Analyze takes the
    /// board, which it does on entering, on coming back from Zen and when
    /// the game changes under it: one still on its way, and one this screen
    /// put on the game's position. An estimate another window asked for
    /// stays with that window. Analyze's board neither draws nor waits on
    /// the game's estimate, so it does not need to take it.
    func endOwnEstimate(of game: Game) {
        cancelPendingEstimate()
        let position = game.currentPosition
        guard let own = ownEstimates.object(forKey: position) else { return }
        ownEstimates.removeObject(forKey: position)
        // Another window may have cleared it and asked again since.
        if own.isCurrent { position.estimatedScores = nil }
    }
}

/// A score estimate of the position selected in Analyze. It belongs to the
/// screen that asked for it: the position itself is shared with the game,
/// its clocks and every other window, so the estimate is drawn on a copy and
/// nothing is stored on the position. While it shows, it follows the
/// selection (`Selection`): the screen asks again for each position selected,
/// and again when the one selected changes in place.
@MainActor
final class AnalysisEstimate: ObservableObject {
    /// What an estimate is made from: a position, its stones and the side to
    /// move. The game's data puts the starting stones of a handicap or a set-up
    /// board on the game's first position in place, and it can arrive after
    /// Analyze has selected that position, so the stones can change while the
    /// position stays the same.
    struct Selection: Equatable {
        let position: ObjectIdentifier
        let board: [[PointState]]
        let nextToMove: StoneColor

        init(_ position: BoardPosition) {
            self.position = ObjectIdentifier(position)
            board = position.board
            nextToMove = position.nextToMove
        }
    }

    struct Result {
        /// The position that was estimated. Held, so that no other position
        /// takes its identity while the result stands.
        let position: BoardPosition
        /// What was estimated.
        let selection: Selection
        /// A copy of the position that carries the estimate, for the board to
        /// draw.
        let board: BoardPosition
    }

    /// An estimate was asked for and not cleared; its result may still be
    /// on its way.
    @Published private(set) var isActive = false
    @Published private(set) var result: Result?

    private var request: AnyCancellable?
    private var requestID = 0

    /// Estimates `position`. A result for another position, or for this one
    /// before its stones changed, leaves at once. An answer still on its way
    /// for one is dropped, and its work is skipped if it has not begun:
    /// stepping through moves leaves one estimate to wait for, not one for
    /// every position passed. An answer that comes after the position's
    /// stones changed is dropped too; the screen asks again on the change.
    func estimate(
        _ position: BoardPosition, on queue: DispatchQueue?,
        estimator: @escaping BoardPosition.TerritoryEstimator = BoardPosition.scoreEstimator
    ) {
        requestID += 1
        let requestID = requestID
        let selection = Selection(position)
        if !isActive { isActive = true }
        if let result, result.selection != selection { self.result = nil }
        // Replacing the request cancels the one before it.
        request = position.estimateTerritory(on: queue, estimator: estimator)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] estimate in
                guard let self, self.requestID == requestID, self.isActive,
                      Selection(position) == selection else { return }
                self.result = Result(
                    position: position, selection: selection, board: position.copy(showingEstimate: estimate)
                )
            }
    }

    func clear() {
        requestID += 1
        request = nil
        if isActive { isActive = false }
        if result != nil { result = nil }
    }

    /// The board to draw in place of `position` while its estimate shows:
    /// nil once its stones have changed since it was estimated.
    func board(for position: BoardPosition) -> BoardPosition? {
        guard isActive, let result, result.selection == Selection(position) else { return nil }
        return result.board
    }

    /// The lead to show for `position`, nil until its estimate has come.
    /// Positive values favor White; zero is even. It is counted as the game's
    /// own estimate is (`Game.estimatedScoreDifference(_:of:)`), with the
    /// rules as they stand now and the position's own stones and prisoners.
    func difference(for position: BoardPosition, in game: Game) -> Double? {
        guard let estimate = board(for: position)?.estimatedScores else { return nil }
        return game.estimatedScoreDifference(estimate, of: position)
    }
}
