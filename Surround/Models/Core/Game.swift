//
//  Game.swift
//  Surround
//
//  Created by Anh Khoa Hong on 4/30/20.
//

import Foundation
import Combine
import DictionaryCoding

enum GameID: Hashable {
    case OGS(Int)
}

class Game: ObservableObject, Identifiable, CustomDebugStringConvertible, Equatable {
    /// Every subscriber receives the same event. Two visible boards of
    /// one game reconcile it independently, but only one plays its sounds.
    final class AppliedMove {
        let before: BoardPosition
        let after: BoardPosition

        init(before: BoardPosition, after: BoardPosition) {
            self.before = before
            self.after = after
        }

        fileprivate private(set) var soundClaimed = false

        // Game events are delivered synchronously on the main queue.
        func claimSound() -> Bool {
            guard !soundClaimed else { return false }
            soundClaimed = true
            return true
        }
    }

    /// A stone the user committed, kept until the board settles it. The echo
    /// is a new position object, so it is matched by value.
    struct CommittedStone: Equatable {
        let moveNumber: Int
        let move: Move?
        let color: StoneColor?

        init(_ position: BoardPosition) {
            moveNumber = position.lastMoveNumber
            move = position.lastMove
            color = position.lastMoveColor
        }

        /// Whether `position` has this stone as its move with this number.
        func isOnBoard(in position: BoardPosition) -> Bool {
            var current: BoardPosition? = position
            while let earlier = current, earlier.lastMoveNumber > moveNumber {
                current = earlier.previousPosition
            }
            return current.map { CommittedStone($0) == self } ?? false
        }
    }

    /// An echo belongs to this game, including for a board that missed the
    /// commit and happens to receive the echo first. Keep only the stone,
    /// never its chain of positions. A refusal removes just that request.
    private var soundedCommits: [UUID: CommittedStone] = [:]

    /// Successful incremental main-line moves only. Snapshot reconstruction,
    /// analysis, undo and scoring can change positions without replaying audio.
    /// Passthrough delivery also keeps a newly opened game silent. The user's
    /// own stone can sound earlier, on `moveCommits`. The matching move
    /// arrives here with its sound already claimed.
    let moveApplied = PassthroughSubject<AppliedMove, Never>()

    enum MoveCommit {
        /// A stone placement this client has just sent, under its request's
        /// ID, with the position it leads to under this game's rules.
        case committed(AppliedMove, id: UUID)
        /// The same, sent from another window on this game. That window
        /// plays it, so a board here only skips its own echo.
        case committedElsewhere(AppliedMove, id: UUID)
        /// OGS refused the request with this ID, so no echo of it is coming.
        /// Any other commit still waits, the same stone sent from another
        /// window among them.
        case withdrawn(id: UUID)
    }

    /// The user's own stone placements, as they are sent rather than when
    /// OGS echoes them a round trip later. Every board showing this game
    /// hears them, as it hears `moveApplied`, and so do the other windows'
    /// models of the same game for the same account. Passes are not
    /// announced.
    let moveCommits = PassthroughSubject<MoveCommit, Never>()

    private struct WeakGame {
        weak var game: Game?
    }

    /// Live subscriptions now share a canonical model. Independent models
    /// can still exist during loading or replacement. Main thread only.
    private static var liveGames: [GameID: [WeakGame]] = [:]
    private static var liveGamesAtLastSweep = 0

    /// Lists this model among the windows' live models of its game, so
    /// commits made in another window reach it.
    func joinLiveGames() {
        var games = Self.liveGames[self.ID, default: []].filter { $0.game != nil }
        if !games.contains(where: { $0.game === self }) {
            games.append(WeakGame(game: self))
        }
        Self.liveGames[self.ID] = games
        // Games whose models have all gone, as the public games list cycles,
        // leave in one sweep once the table has doubled since the last, so
        // an overview refresh that rejoins every game stays linear.
        if Self.liveGames.count > 2 * Self.liveGamesAtLastSweep + 16 {
            Self.liveGames = Self.liveGames.compactMapValues { entries -> [WeakGame]? in
                let live = entries.filter { $0.game != nil }
                return live.isEmpty ? nil : live
            }
            Self.liveGamesAtLastSweep = Self.liveGames.count
        }
    }

    /// The games that some window's model still shows.
    static var liveGameIDs: Set<GameID> { Set(liveGames.keys) }

    /// The other windows' models of this game, signed in to the same account.
    private var otherWindowsGames: [Game] {
        guard let accountID = ogs?.user?.id else { return [] }
        return Self.liveGames[self.ID, default: []].compactMap(\.game).filter {
            $0 !== self && $0.ogs?.user?.id == accountID
        }
    }

    /// A move the user sent, a pass included: its request, the move number
    /// of the position it was sent from, and when.
    struct SentMove: Equatable {
        let id: UUID
        let fromMoveNumber: Int
        let date: Date
    }

    /// The user's sent moves that OGS has not refused, recorded in every
    /// window's model of this game; windows can each send one for a turn.
    /// While the board still shows the position one was sent from, the
    /// voice countdown says nothing for a moment after it, as the clock that
    /// ends the turn is still on its way.
    private(set) var sentMoves: [SentMove] = []

    static func == (lhs: Game, rhs: Game) -> Bool {
        return lhs.ID == rhs.ID
    }
    
    @Published var gameData: OGSGame? {
        didSet {
            scoringRevision &+= 1
            if let data = gameData {
                // A plan can arrive before the game rules. Rebuild its
                // cached positions if the same moves now play differently.
                if !conditionalMoveBranches.isEmpty, Self.playRules(for: oldValue) != playRules {
                    moveTree.clearConditionalVariations()
                    conditionalMoveBranches = []
                }
                self.gameName = data.gameName
                self.blackPlayer = OGSUser.mergeUserInfoFromCache(user: self.blackPlayer, cachedUser: data.players.black)
                self.whitePlayer = OGSUser.mergeUserInfoFromCache(user: self.whitePlayer, cachedUser: data.players.white)
                
                if let rengoTeams = gameData?.rengoTeams {
                    for player in rengoTeams[.black] + rengoTeams[.white] {
                        playerByOGSId[player.id] = player
                    }
                    
                    if let players = gameData?.players {
                        latestPlayerUpdate = OGSPlayerUpdate(
                            players: OGSPlayerUpdate.Players(black: players.black.id, white: players.white.id),
                            rengoTeams: OGSPlayerUpdate.RengoTeams(
                                black: rengoTeams.black.map { $0.id },
                                white: rengoTeams.white.map { $0.id }
                            )
                        )
                    }
                }
                
                if let playerPool = gameData?.playerPool {
                    for player in playerPool.values {
                        playerByOGSId[player.id] = player
                    }
                }
                
                if let blackAcceptedRemovedStones = data.players.black.acceptedStones {
                    self.removedStonesAccepted[.black] = BoardPosition.points(fromPositionString: blackAcceptedRemovedStones)
                }
                if let whiteAcceptedRemovedStones = data.players.white.acceptedStones {
                    self.removedStonesAccepted[.white] = BoardPosition.points(fromPositionString:  whiteAcceptedRemovedStones)
                }
                
                do {
                    if data.initialState.white.count > 0 || data.initialState.black.count > 0 {
                        let previousBoard = initialPosition.board
                        let previousNextToMove = initialPosition.nextToMove
                        for point in BoardPosition.points(fromPositionString: data.initialState.black) {
                            initialPosition.putStone(row: point[0], column: point[1], color: .black)
                        }
                        for point in BoardPosition.points(fromPositionString: data.initialState.white) {
                            initialPosition.putStone(row: point[0], column: point[1], color: .white)
                        }
                        initialPosition.nextToMove = data.initialPlayer
                        if initialPosition.estimatedScores != nil,
                           initialPosition.board != previousBoard || initialPosition.nextToMove != previousNextToMove {
                            initialPosition.estimatedScores = nil
                        }
                    }
                    var position = initialPosition
                    if !position.hasTheSamePosition(with: moveTree.initialPosition) {
                        moveTree = MoveTree(position: position)
                    } else {
                        position = moveTree.initialPosition
                    }
                    self.positionByLastMoveNumber[position.lastMoveNumber] = position
                    for move in data.moves {
                        let next = try self.position(after: move.move, from: position)
                        position = moveTree.register(newPosition: next, fromPosition: position, mainBranch: true)
                        self.positionByLastMoveNumber[position.lastMoveNumber] = position
                        latestPlayerUpdate = move.extra?.playerUpdate
                    }
                    reconcileAuthoritativeMainBranch(endingAt: position)
                    currentPosition = position
                } catch {
                    print(error)
                }
                if let removedStones = gameData?.removed {
                    currentPosition.removedStones = BoardPosition.points(fromPositionString: removedStones)
                }
                currentPosition.gameScores = gameData?.score

                pauseControl = data.pauseControl
                var newClock = data.clock
                if data.phase != .finished { newClock.keepAutoResign(from: clock) }
                clock = newClock

                undoRequest = data.undoRequested

                autoScoringDone = data.autoScoringDone
                // Put this at the end since it will trigger score computing
                gamePhase = data.phase
            }
        }
    }
    var width: Int
    var height: Int
    @Published var blackPlayer: OGSUser? {
        didSet {
            self.blackId = blackPlayer?.id
            if let player = blackPlayer {
                if playerByOGSId[player.id] != player {
                    playerByOGSId[player.id] = player
                }
                blackName = player.username
            }
        }
    }
    @Published var whitePlayer: OGSUser? {
        didSet {
            self.whiteId = whitePlayer?.id
            if let player = whitePlayer {
                if playerByOGSId[player.id] != player {
                    playerByOGSId[player.id] = player
                }
                whiteName = player.username
            }
        }
    }
    var blackName: String
    var whiteName: String
    @Published var blackId: Int?
    @Published var whiteId: Int?
    @Published var gameName: String?
    @Published var currentPosition: BoardPosition {
        didSet {
            if currentPosition !== oldValue {
                if !soundedCommits.isEmpty {
                    // A snapshot can settle the turn without a move event.
                    // An undo must let the same stone sound on a replay.
                    let turn = currentPosition.lastMoveNumber
                    soundedCommits = turn < oldValue.lastMoveNumber
                        ? [:] : soundedCommits.filter { $0.value.moveNumber > turn }
                }
                // Estimates belong to the current position only. MoveTree can
                // reuse an earlier or analyzed node after a move or undo.
                if oldValue.estimatedScores != nil { oldValue.estimatedScores = nil }
                if currentPosition.estimatedScores != nil { currentPosition.estimatedScores = nil }
            }
            scoringRevision &+= 1
            self.positionByLastMoveNumber[currentPosition.lastMoveNumber] = currentPosition
            refreshConditionalMoveBranches()
        }
    }
    private var estimatedScoreObservation: AnyCancellable?
    @Published var undoRequest: OGSUndoRequest?
//    var blackFormattedRank: String {
//        return blackPlayer?.formattedRank() ?? "?"
//    }
//    var whiteFormattedRank: String {
//        return whitePlayer?.formattedRank() ?? "?"
//    }
    @Published var moveTree: MoveTree
    @Published private(set) var conditionalMovePlan: ConditionalMovePlan?
    @Published private(set) var conditionalMoveBranches = [ConditionalMoveBranch]()
    var initialPosition: BoardPosition
    var ID: GameID
    var ogsURL: URL? {
        if case .OGS(let id) = self.ID, id > 0 {
            return URL(string: "\(OGSService.ogsRoot)/game/\(id)")
        }
        return nil
    }
    /// Fresh history metadata can be newer than the cached finished-game detail.
    @Published var historyAnnulled: Bool?
    @Published var historySummary: FinishedGameSummary?
    @Published var historyDetailState: FinishedGameDetailState = .notRequested
    var historyDetailRequestID: UUID?
    @Published var historyPreviewPosition: BoardPosition?

    var finishedHistoryPosition: BoardPosition? {
        if let historyPreviewPosition { return historyPreviewPosition }
        guard let data = gameData, data.phase == .finished, ogsRawData != nil else { return nil }
        guard let position = positionByLastMoveNumber[data.moves.count],
              position.lastMoveNumber == data.moves.count,
              position.width == width, position.height == height else { return nil }
        return position
    }

    var hasCompleteFinishedGameDetail: Bool { finishedHistoryPosition != nil }

    @Published var ogsRawData: [String: Any]? {
        didSet {
            if let players = (ogsRawData ?? [:])["players"] as? [String: Any] {
                let decoder = DictionaryDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                if let black = players["black"] as? [String: Any], let blackPlayer = try? decoder.decode(OGSUser.self, from: black) {
                    self.blackPlayer = blackPlayer
                }
                if let white = players["white"] as? [String: Any], let whitePlayer = try? decoder.decode(OGSUser.self, from: white) {
                    self.whitePlayer = whitePlayer
                }
            }
        }
    }
    @Published var clock: OGSClock?
    /// The clock as it stood when the socket left `.connected`, taken and
    /// cleared by OGSService. Every Game Detail clock shows this one value
    /// while disconnected, so a pair mounted later (a header chip, reopened
    /// Chat, a return from a pushed screen) cannot show a later local tick.
    @Published var disconnectedClock: OGSClock?
    @Published var pauseControl: OGSPauseControl?
    var canBeCancelled: Bool {
        if gamePhase != .play {
            return false
        }
        
        if gameData?.tournamentId != nil {
            return false
        }
        
        if gameData?.ladderId != nil {
            return false
        }
        
        var maxMovePlayed = 2
        if let handicap = gameData?.handicap {
            if gameData?.freeHandicapPlacement ?? false {
                maxMovePlayed += handicap - 1
            }
        }
        return currentPosition.lastMoveNumber < maxMovePlayed
    }
    var analysisAvailable: Bool {
        return gamePhase == .finished
            || !isUserPlaying
            || !(gameData?.disableAnalysis ?? false)
    }
    
    var playerCacheObservingCancellable: AnyCancellable?
    private var chatBlockObservingCancellable: AnyCancellable?
    var preferences: UserDefaults = userDefaults
    weak var ogs: OGSService? {
        didSet {
            if let ogs = ogs {
                preferences = ogs.preferences
                if playerCacheObservingCancellable != nil {
                    playerCacheObservingCancellable?.cancel()
                }
                playerCacheObservingCancellable = ogs.$cachedUsersById.collect(.byTime(DispatchQueue.main, 2.0)).sink(receiveValue: { [weak self] values in
                    guard let self else {
                        return
                    }
                    if let cachedPlayersById = values.last {
                        self.mergeCachedPlayers(cachedPlayersById)
                    }
                })
                // Sends the service's list now, and again whenever the
                // account's block list changes.
                chatBlockObservingCancellable = ogs.$chatBlockedPlayerIDs.sink { [weak self] playerIDs in
                    self?.hideChat(ofPlayers: playerIDs)
                }
            } else {
                playerCacheObservingCancellable?.cancel()
                playerCacheObservingCancellable = nil
                chatBlockObservingCancellable?.cancel()
                chatBlockObservingCancellable = nil
            }
        }
    }

    func mergeCachedPlayers(_ cachedPlayersById: [Int: OGSUser]) {
        var players = playerByOGSId
        for playerID in Set(players.keys).union(unresolvedRengoPlayerIDs) {
            if let cachedPlayer = cachedPlayersById[playerID] {
                players[playerID] = OGSUser.mergeUserInfoFromCache(
                    user: players[playerID], cachedUser: cachedPlayer
                )
            }
        }
        // Publish the complete refresh once. The player setters below avoid
        // writing these same values back into the dictionary a second time.
        if players != playerByOGSId {
            playerByOGSId = players
        }
        if let id = blackPlayer?.id, let player = players[id], player != blackPlayer {
            blackPlayer = player
        }
        if let id = whitePlayer?.id, let player = players[id], player != whitePlayer {
            whitePlayer = player
        }
    }
    
    var autoScoringDone: Bool?
    var autoScoringCancellable: AnyCancellable?
    var toggleRemovedStoneCancellable: AnyCancellable?
    @Published var gamePhase: OGSGamePhase? {
        didSet {
            scoringRevision &+= 1
            autoScoringCancellable?.cancel()
            autoScoringCancellable = nil
            if gamePhase == .play {
                refreshConditionalMoveBranches()
            } else {
                clearConditionalMoves()
            }
            if gamePhase == .stoneRemoval {
                if !(autoScoringDone ?? false) && isUserPlaying {
                    let position = currentPosition
                    let revision = scoringRevision
                    let positionRevision = position.scoringRevision
                    self.autoScoringCancellable = estimatedRemovedStones(of: position)
                        .receive(on: DispatchQueue.main)
                        .sink(receiveValue: { [weak self, weak position] estimatedRemovedStones in
                            guard let self, let position,
                                  self.gamePhase == .stoneRemoval,
                                  self.currentPosition === position,
                                  self.scoringRevision == revision,
                                  position.scoringRevision == positionRevision else {
                                return
                            }
                            self.toggleRemovedStoneCancellable = self.ogs?.toggleRemovedStones(stones: estimatedRemovedStones, forGame: self)
                                .sink(receiveCompletion: { _ in}, receiveValue: { _ in})
                    })
                } else {
                    computeScoresAndUpdate()
                }
            } else if gamePhase == .play {
                // This flag belongs to the phase, not the current position. A
                // move can replace the position before deferred board cleanup.
                autoScoringDone = nil
                let position = currentPosition
                let revision = scoringRevision
                DispatchQueue.main.async { [weak self, weak position] in
                    guard let self, let position,
                          self.gamePhase == .play,
                          self.currentPosition === position,
                          self.scoringRevision == revision else {
                        return
                    }
                    position.gameScores = nil
                    position.removedStones = nil
                }
            }
        }
    }

    /// What to propose as removed when stone removal begins: the stones the
    /// estimate does not give to their own side, and the empty points it
    /// gives to nobody. The position is estimated for scoring, so the empty points
    /// that stones of one colour enclose stay that colour's even when the
    /// other side has no stones on the board. Call on the main thread.
    func estimatedRemovedStones(of position: BoardPosition) -> AnyPublisher<Set<[Int]>, Never> {
        let board = position.board
        return position.estimateTerritory(on: computeQueue, forScoring: true)
            .map { territory in
                var removed = Set<[Int]>()
                for row in board.indices {
                    for column in board[row].indices {
                        let isCaptured = board[row][column] != .empty && board[row][column] != territory[row][column]
                        let isDame = territory[row][column] == .empty && board[row][column] == .empty
                        if isCaptured || isDame { removed.insert([row, column]) }
                    }
                }
                return removed
            }
            .eraseToAnyPublisher()
    }

    @Published var removedStonesAccepted = [StoneColor: Set<[Int]>]()
    lazy var computeQueue = DispatchQueue(label: "com.honganhkhoa.Surround.computeQueue", qos: .default)
    private(set) var scoringRevision: UInt64 = 0
    
    /// Every chat line OGS sent, a blocked player's included. Show
    /// `visibleChatLog`; this one keeps what the log itself needs whoever is
    /// blocked: the order of the lines, the read position and the numbers
    /// already given to shared variations.
    ///
    /// At each reconnect OGS resets the chat and sends it again line by line.
    /// Emptied and filled again, it would move under the reader's finger, so
    /// the lines stay until they are back.
    @Published var chatLog = [OGSChatLine]()
    /// The lines from before a reset that are not back yet.
    private var chatLinesToReplay = Set<OGSChatLine.ID>()
    /// How long none has to come back for the rest to count as gone.
    var chatReplayPatience: TimeInterval = 15
    private var chatReplayCheck: Task<Void, Error>?
    /// The account that OGS sent the lines to. Some are for it alone.
    private var chatAccountID: Int?
    /// The players whose chat the account ignores (`block_chat` on OGS), as
    /// the game's service last gave them.
    @Published private(set) var chatHiddenPlayerIDs = Set<Int>()
    /// The chat as it is shown: `chatLog` without the lines of players the
    /// account ignores, in every channel and with their variations. A change
    /// to the block list changes it at once, in both directions.
    var visibleChatLog: [OGSChatLine] {
        guard !chatHiddenPlayerIDs.isEmpty else { return chatLog }
        return chatLog.filter { !chatHiddenPlayerIDs.contains($0.user.id) }
    }
    /// Tells of each change of `visibleChatLog` once it is made, with the
    /// lines from before it.
    let visibleChatChanges = PassthroughSubject<[OGSChatLine], Never>()

    var positionByLastMoveNumber = [Int: BoardPosition]()
    
    var rengo: Bool { gameData?.rengo ?? false }
    /// OGS's speed tag, or, where the payload has none, the speed the clock
    /// gives on this board, as the service sorts its active games into live
    /// and correspondence. Nil before the game's details arrive, and for an
    /// untagged clock system the client does not know.
    var resolvedSpeed: TimeControlSpeed? {
        gameData.flatMap { $0.timeControl.resolvedSpeed(boardWidth: $0.width, boardHeight: $0.height) }
    }
    var latestPlayerUpdate: OGSPlayerUpdate? {
        didSet {
            if let update = latestPlayerUpdate {
                if let teams = update.rengoTeams {
                    rengoTeamOrder = teams
                    refreshOrderedRengoTeams()
                }
                if let players = update.players {
                    if let black = playerByOGSId[players.black] { blackPlayer = black }
                    if let white = playerByOGSId[players.white] { whitePlayer = white }
                }
            }
        }
    }
    
    @Published private var rengoTeamOrder: OGSPlayerUpdate.RengoTeams?
    @Published var playerByOGSId: [Int: OGSUser] = [:] {
        didSet { refreshOrderedRengoTeams() }
    }

    var hasUnresolvedRengoPlayers: Bool {
        !unresolvedRengoPlayerIDs.isEmpty
    }

    var unresolvedRengoPlayerIDs: Set<Int> {
        guard let order = rengoTeamOrder else { return [] }
        return Set((order.black + order.white).filter { playerByOGSId[$0] == nil })
    }

    private func refreshOrderedRengoTeams() {
        guard let order = rengoTeamOrder else { return }
        var teams = [StoneColor: [OGSUser]]()
        for color in [StoneColor.black, StoneColor.white] {
            let ids = order[color]
            let players = ids.compactMap { playerByOGSId[$0] }
            // An incomplete roster must not promote the next known teammate
            // to the active player's slot. Retain its IDs until data arrives.
            if players.count == ids.count {
                teams[color] = players
            }
        }
        if orderedRengoTeam != teams {
            orderedRengoTeam = teams
        }
    }
    
    @Published var orderedRengoTeam: [StoneColor: [OGSUser]] = [:]
    func currentPlayer(with color: StoneColor) -> OGSUser? {
        if rengo {
            if let order = rengoTeamOrder {
                return order[color].first.flatMap { playerByOGSId[$0] }
            }
            return orderedRengoTeam[color]?.first
        } else {
            switch color {
            case .black:
                return blackPlayer
            case .white:
                return whitePlayer
            }
        }
    }
    
    var debugDescription: String {
        if case .OGS(let id) = self.ID {
            return "Game #\(id)"
        }
        return ""
    }
    var ogsID: Int? {
        if case .OGS(let id) = self.ID {
            return id
        }
        return nil
    }
    
//    func rengoTeamOrderedFromNextToMove(with stoneColor: StoneColor) -> [OGSUser] {
//        if let rengoTeamIds = self.latestPlayerUpdate?.rengoTeams[stoneColor] {
//            return rengoTeamIds.map { playerByOGSId[$0]! }
//        }
//        
//        if let rengoTeam = gameData?.rengoTeams?[stoneColor] {
//            if let nextPlayerId = clock?.nextPlayerId(with: stoneColor) {
//                if let nextPlayerIndex = rengoTeam.firstIndex(where: { $0.id == nextPlayerId }) {
//                    return Array(rengoTeam.suffix(from: nextPlayerIndex) + rengoTeam.prefix(upTo: nextPlayerIndex))
//                }
//            }
//        }
//        return []
//    }
    
    init(width: Int, height: Int, blackName: String, whiteName: String, gameId: GameID) {
        self.width = width
        self.height = height
        self.blackName = blackName
        self.whiteName = whiteName
        self.ID = gameId
        self.initialPosition = BoardPosition(width: width, height: height)
        self.positionByLastMoveNumber[self.initialPosition.lastMoveNumber] = self.initialPosition
        self.currentPosition = self.initialPosition
        self.moveTree = MoveTree(position: self.initialPosition)
        self._postInit()
    }
    
    init(ogsGame: OGSGame) {
        self.width = ogsGame.width
        self.height = ogsGame.height
        self.blackName = ogsGame.players.black.username
        self.whiteName = ogsGame.players.white.username
        self.blackId = ogsGame.players.black.id
        self.whiteId = ogsGame.players.white.id
        self.ID = .OGS(ogsGame.gameId)
        self.initialPosition = BoardPosition(width: width, height: height)
        self.positionByLastMoveNumber[self.initialPosition.lastMoveNumber] = self.initialPosition
        self.currentPosition = self.initialPosition
        self.moveTree = MoveTree(position: self.initialPosition)
        self.gameData = ogsGame
        self.clock?.calculateTimeLeft(with: ogsGame.timeControl.system, pauseControl: self.pauseControl)
        self._postInit()
    }
    
    private func _postInit() {
        // Clocks and their single-chip selection observe Game. Forward only
        // the current board's estimate changes, even when no clock is ticking.
        estimatedScoreObservation = $currentPosition
            .map { $0.$estimatedScores.dropFirst().map { _ in () } }
            .switchToLatest()
            .sink { [weak self] in self?.objectWillChange.send() }
    }

    private static func playRules(for data: OGSGame?) -> BoardPosition.PlayRules {
        guard let data else { return .init() }
        return .init(freeHandicapStones: data.freeHandicapPlacement ? data.handicap : 0,
                     allowsSelfCapture: data.allowSelfCapture)
    }

    private var playRules: BoardPosition.PlayRules { Self.playRules(for: gameData) }

    func placementRule(from position: BoardPosition) -> BoardPosition.PlacementRule {
        playRules.placement(from: position)
    }

    /// Apply the rules without registering a move or announcing it.
    func position(after move: Move, from fromPosition: BoardPosition) throws -> BoardPosition {
        try placementRule(from: fromPosition).position(after: move, from: fromPosition)
    }

    @discardableResult
    func makeMove(move: Move, fromAnalyticsPosition: BoardPosition? = nil) throws -> BoardPosition {
        let fromPosition = fromAnalyticsPosition ?? self.currentPosition
        let newPosition = try position(after: move, from: fromPosition)
        if fromPosition === currentPosition && fromAnalyticsPosition == nil {
            let registeredPosition = self.moveTree.register(newPosition: newPosition, fromPosition: self.currentPosition, mainBranch: true)
            let applied = AppliedMove(before: fromPosition, after: registeredPosition)
            if soundedCommits.values.contains(CommittedStone(registeredPosition)) {
                _ = applied.claimSound()
            }
            self.currentPosition = registeredPosition
            self.undoRequest = nil
            moveApplied.send(applied)
            return registeredPosition
        }
        if fromPosition === fromAnalyticsPosition {
            return self.moveTree.register(newPosition: newPosition, fromPosition: fromPosition, mainBranch: false)
        }
        return newPosition
    }

    /// Announces a move the user has just sent from `position`, under its
    /// request's ID, before OGS echoes it. A stone placement goes out on
    /// `moveCommits` with the position it leads to, which is returned. A
    /// pass, or a move these rules refuse, announces nothing and returns nil.
    @discardableResult
    func commitMove(_ move: Move, from position: BoardPosition, id: UUID) -> AppliedMove? {
        guard case .placeStone = move,
              let after = try? self.position(after: move, from: position) else { return nil }
        let committed = AppliedMove(before: position, after: after)
        moveCommits.send(.committed(committed, id: id))
        let others = otherWindowsGames
        for game in others {
            game.moveCommits.send(.committedElsewhere(committed, id: id))
        }
        if committed.soundClaimed {
            let stone = CommittedStone(after)
            for game in [self] + others where game.currentPosition.lastMoveNumber < stone.moveNumber {
                game.soundedCommits[id] = stone
            }
        }
        return committed
    }

    /// OGS refused request `id`, committed in this window or another, so no
    /// echo of it is coming.
    func withdrawMoveCommit(id: UUID) {
        for game in [self] + otherWindowsGames {
            game.soundedCommits[id] = nil
            game.moveCommits.send(.withdrawn(id: id))
        }
    }

    /// Records a move the user has just sent, a pass included, in every
    /// window's model of this game.
    func recordSentMove(_ sentMove: SentMove) {
        for game in [self] + otherWindowsGames {
            // Moves sent from earlier positions hold nothing any more.
            game.sentMoves.removeAll { $0.fromMoveNumber < sentMove.fromMoveNumber }
            game.sentMoves.append(sentMove)
        }
    }

    /// OGS refused request `id`, so its hold ends; any other still holds.
    func clearSentMove(id: UUID) {
        for game in [self] + otherWindowsGames {
            game.sentMoves.removeAll { $0.id == id }
        }
    }
    
    func undoMove(numbered moveNumber: Int) {
        let count = max(0, currentPosition.lastMoveNumber - moveNumber + 1)
        undoLastMoves(count: count)
    }

    func undoLastMoves(count: Int) {
        if count > 0 {
            clearConditionalMoves()
        }
        var retainedPosition = currentPosition
        var discardedBranchRoot: BoardPosition?

        for _ in 0..<max(0, count) {
            guard let previousPosition = retainedPosition.previousPosition else {
                break
            }
            discardedBranchRoot = retainedPosition
            retainedPosition = previousPosition
        }

        if let discardedBranchRoot {
            moveTree.demoteMainBranch(startingAt: discardedBranchRoot)
            removeAuthoritativePositions(after: retainedPosition.lastMoveNumber)
            currentPosition = retainedPosition
        }
        undoRequest = nil
    }

    private func reconcileAuthoritativeMainBranch(endingAt position: BoardPosition) {
        let nextMoveNumber = position.lastMoveNumber + 1
        let staleMainBranchPosition = moveTree.positionsByLastMoveNumber[nextMoveNumber]?.first ?? nil
        if let staleMainBranchPosition {
            moveTree.demoteMainBranch(startingAt: staleMainBranchPosition)
        }
        removeAuthoritativePositions(after: position.lastMoveNumber)
    }

    private func removeAuthoritativePositions(after lastMoveNumber: Int) {
        let staleMoveNumbers = positionByLastMoveNumber.keys.filter { $0 > lastMoveNumber }
        for moveNumber in staleMoveNumbers {
            positionByLastMoveNumber.removeValue(forKey: moveNumber)
        }
    }

    /// Installs a validated domain plan. This is also the intended deterministic
    /// fixture seam; production socket events enter through
    /// `applyConditionalMoves(_:expectedOwnerID:)` below.
    @discardableResult
    func setConditionalMovePlan(
        _ plan: ConditionalMovePlan,
        expectedOwnerID: Int? = nil
    ) -> Bool {
        guard plan.gameID == ogsID,
              plan.rootMoveNumber >= initialPosition.lastMoveNumber else {
            return false
        }
        if let expectedOwnerID,
           let ownerID = plan.ownerID,
           ownerID != expectedOwnerID {
            return false
        }
        guard let validatedPlan = plan.validated(width: width, height: height) else {
            return false
        }
        // An explicitly empty root is an authoritative clear. A nonempty
        // domain plan whose every branch fails validation is malformed, not a
        // clear operation, so keep the last known-good plan instead.
        guard plan.root.children.isEmpty
                || !validatedPlan.root.children.isEmpty else {
            return false
        }
        guard !validatedPlan.root.children.isEmpty else {
            clearConditionalMoves()
            return true
        }

        switch conditionalMoveProjection(for: validatedPlan) {
        case .rejected:
            return false
        case .deferred:
            moveTree.clearConditionalVariations()
            conditionalMovePlan = validatedPlan
            conditionalMoveBranches = []
            return true
        case .applied(let branches):
            conditionalMovePlan = validatedPlan
            conditionalMoveBranches = branches
            return true
        }
    }

    /// Applies one OGS socket update after checking its routed game and owner.
    /// A nullable or empty root is the server's clear operation.
    @discardableResult
    func applyConditionalMoves(
        _ update: OGSConditionalMovesUpdate,
        expectedOwnerID: Int
    ) -> Bool {
        guard let gameID = ogsID,
              update.gameID == nil || update.gameID == gameID,
              update.playerID == nil || update.playerID == expectedOwnerID,
              update.rootMoveNumber >= initialPosition.lastMoveNumber else {
            return false
        }

        guard let wireRoot = update.root else {
            clearConditionalMoves()
            return true
        }
        guard let root = ConditionalMoveNode.decodedRoot(
            wireNode: wireRoot
        ) else {
            return false
        }
        guard wireRoot.children.isEmpty || !root.children.isEmpty else {
            return false
        }

        return setConditionalMovePlan(
            ConditionalMovePlan(
                gameID: gameID,
                ownerID: update.playerID ?? expectedOwnerID,
                rootMoveNumber: update.rootMoveNumber,
                root: root
            ),
            expectedOwnerID: expectedOwnerID
        )
    }

    func clearConditionalMoves() {
        moveTree.clearConditionalVariations()
        conditionalMovePlan = nil
        conditionalMoveBranches = []
    }

    /// Builds the full conditional-move tree produced by adding the selected
    /// analyzed variation.
    func conditionalMovePlanByAddingVariation(
        endingAt position: BoardPosition,
        ownerID: Int
    ) -> ConditionalMovePlan? {
        guard let variation = conditionalReplyVariation(endingAt: position, ownerID: ownerID) else {
            return nil
        }

        let plan = conditionalMovePlan ?? ConditionalMovePlan(
            gameID: ogsID!,
            ownerID: ownerID,
            rootMoveNumber: currentPosition.lastMoveNumber,
            root: ConditionalMoveNode(response: nil)
        )
        return plan.addingCompleteVariation(
            variation.moves,
            ownerID: ownerID
        )
    }

    /// Classifies an analyzed variation for menu presentation without
    /// constructing the replacement conditional-move plan.
    func conditionalMoveAdditionEffect(
        endingAt position: BoardPosition,
        ownerID: Int
    ) -> ConditionalMoveAdditionEffect? {
        guard let variation = conditionalReplyVariation(endingAt: position, ownerID: ownerID) else {
            return nil
        }

        let plan = conditionalMovePlan ?? ConditionalMovePlan(
            gameID: ogsID!,
            ownerID: ownerID,
            rootMoveNumber: currentPosition.lastMoveNumber,
            root: ConditionalMoveNode(response: nil)
        )
        return plan.additionEffect(
            byAddingCompleteVariation: variation.moves
        )
    }

    /// Builds the full replacement tree produced by removing the selected
    /// displayed conditional variation.
    func conditionalMovePlanByRemovingVariation(
        endingAt position: BoardPosition,
        ownerID: Int
    ) -> ConditionalMovePlan? {
        guard let branch = conditionalMoveBranches.first(where: {
            $0.position === position
        }) else {
            return nil
        }
        return conditionalMovePlanByRemovingVariations(
            [branch.variationID],
            ownerID: ownerID
        )
    }

    /// Returns whether the selected position identifies a removable
    /// conditional variation, without rebuilding the retained plan.
    func canRemoveConditionalMoveVariation(
        endingAt position: BoardPosition,
        ownerID: Int
    ) -> Bool {
        canEditConditionalMoves(ownerID: ownerID)
            && conditionalMovePlan != nil
            && conditionalMoveBranches.contains(where: {
                $0.position === position
            })
    }

    /// Returns whether every projected variation can be removed from the
    /// current plan, without materializing that replacement plan.
    func canRemoveConditionalMoveVariations(
        _ variationIDs: Set<ConditionalVariationID>,
        ownerID: Int
    ) -> Bool {
        guard !variationIDs.isEmpty,
              canEditConditionalMoves(ownerID: ownerID),
              conditionalMovePlan != nil else {
            return false
        }
        let projectedVariationIDs = Set(
            conditionalMoveBranches.map(\.variationID)
        )
        return variationIDs.isSubset(of: projectedVariationIDs)
    }

    /// Builds the replacement tree used by Delete Branch when the selected
    /// subtree contains one or more registered conditional variations.
    func conditionalMovePlanByRemovingVariations(
        _ variationIDs: Set<ConditionalVariationID>,
        ownerID: Int
    ) -> ConditionalMovePlan? {
        guard canRemoveConditionalMoveVariations(
            variationIDs,
            ownerID: ownerID
        ),
              let conditionalMovePlan else {
            return nil
        }
        return conditionalMovePlan.removingVariations(
            variationIDs,
            ownerID: ownerID
        )
    }

    /// A conditional pair must be an opponent's move and our reply. During
    /// free placement Black may still have another stone to place instead.
    /// Keep existing plans available for inspection and removal.
    private func conditionalReplyVariation(endingAt position: BoardPosition, ownerID: Int) -> Variation? {
        guard canEditConditionalMoves(ownerID: ownerID),
              placementRule(from: currentPosition) != .freeHandicap,
              moveTree.contains(position),
              let variation = moveTree.variation(to: position),
              variation.basePosition === currentPosition else { return nil }
        return variation
    }

    private func canEditConditionalMoves(ownerID: Int) -> Bool {
        guard let ogsID,
              ogs?.user?.id == ownerID,
              gamePhase == .play,
              gameData?.outcome == nil,
              analysisAvailable,
              isUserPlaying,
              !rengo,
              let userStoneColor,
              currentPosition.nextToMove == userStoneColor.opponentColor()
        else {
            return false
        }

        guard let conditionalMovePlan else {
            return true
        }
        return conditionalMovePlan.gameID == ogsID
            && conditionalMovePlan.ownerID == ownerID
            && conditionalMovePlan.rootMoveNumber
                == currentPosition.lastMoveNumber
    }

    private enum ConditionalMoveProjectionResult {
        case applied([ConditionalMoveBranch])
        case deferred
        case rejected
    }

    private func conditionalMoveProjection(
        for plan: ConditionalMovePlan
    ) -> ConditionalMoveProjectionResult {
        guard gamePhase == .play,
              !rengo,
              plan.rootMoveNumber == currentPosition.lastMoveNumber,
              let basePosition = positionByLastMoveNumber[
                plan.rootMoveNumber
              ],
              basePosition === currentPosition else {
            return .deferred
        }

        let paths = plan.orderedPaths()
        let replacementResult = moveTree.replaceConditionalVariations(
            from: basePosition,
            paths: paths,
            rules: playRules
        )
        guard case .applied(let terminalPositions) = replacementResult else {
            return .rejected
        }
        return .applied(paths.compactMap { path in
            guard let terminalPosition = terminalPositions[path.variationID] else {
                return nil
            }
            return ConditionalMoveBranch(
                variationID: path.variationID,
                position: terminalPosition,
                variation: Variation(
                    position: terminalPosition,
                    basePosition: basePosition,
                    moves: path.moves
                ),
                moves: path.moves
            )
        })
    }

    private func refreshConditionalMoveBranches() {
        guard let conditionalMovePlan else {
            moveTree.clearConditionalVariations()
            conditionalMoveBranches = []
            return
        }

        switch conditionalMoveProjection(for: conditionalMovePlan) {
        case .applied(let branches):
            conditionalMoveBranches = branches
        case .deferred:
            moveTree.clearConditionalVariations()
            conditionalMoveBranches = []
        case .rejected:
            break
        }
    }
    
    private struct ScoringInput {
        let position: BoardPosition.ScoringSnapshot
        let handicap: Int
        let komi: Double
        let agaHandicapScoring: Bool
        let scoreTerritory: Bool
        let scoreStones: Bool
        let scorePrisoners: Bool
        let scoreHandicap: Bool
    }

    private func scoringInput() -> ScoringInput? {
        precondition(Thread.isMainThread)
        guard let gameData else { return nil }
        return ScoringInput(
            position: currentPosition.scoringSnapshot(),
            handicap: gameData.handicap,
            komi: gameData.komi,
            agaHandicapScoring: gameData.agaHandicapScoring,
            scoreTerritory: gameData.scoreTerritory,
            scoreStones: gameData.scoreStones,
            scorePrisoners: gameData.scorePrisoners,
            scoreHandicap: gameData.scoreHandicap
        )
    }

    /// Capture live state on the main thread; background work uses ScoringInput.
    func computeScore() -> GameScores? {
        precondition(Thread.isMainThread)
        return scoringInput().flatMap(Self.computeScore(from:))
    }

    private static func computeScore(from input: ScoringInput) -> GameScores? {
        // Territory construction mutates scratch state. This position and all
        // of its published storage belong exclusively to this computation.
        let position = input.position.makePosition()
        var score = GameScores(
            black: PlayerScore(
                handicap: 0,
                komi: 0,
                scoringPositions: Set<[Int]>(),
                stones: 0,
                territory: 0,
                prisoners: 0,
                total: 0
            ),
            white: PlayerScore(
                handicap: input.handicap,
                komi: input.komi,
                scoringPositions: Set<[Int]>(),
                stones: 0,
                territory: 0,
                prisoners: 0,
                total: 0
            )
        )
        if input.agaHandicapScoring && score.white.handicap > 0 {
            score.white.handicap -= 1
        }
        
        if input.scoreTerritory && !input.scoreStones {
            // Japanese/Korean territory is not simply every empty region
            // enclosed by one color: seki and unscorable false eyes matter.
            // Keep area rules on their existing path below; excluding such
            // points there would change Chinese/AGA scoring incorrectly.
            #if MAIN_APP || TESTING
            guard let ownership = TerritoryScorer.bundled.territoryOwnership(
                board: position.board, removedStones: position.removedStones ?? []
            ) else { return nil }
            for row in 0..<position.height {
                for column in 0..<position.width {
                    switch ownership[row][column] {
                    case .black:
                        score.black.scoringPositions.insert([row, column])
                        score.black.territory += 1
                    case .white:
                        score.white.scoringPositions.insert([row, column])
                        score.white.territory += 1
                    case nil:
                        break
                    }
                }
            }
            #else
            // The widget and the notification extensions build this model
            // only to draw a board, under tight memory limits. Each goscorer
            // call starts a JavaScript virtual machine of several megabytes,
            // one for every game in stone removal, so those targets leave
            // the scorer out and their boards carry no provisional
            // territory score.
            return nil
            #endif
        } else if input.scoreTerritory {
            // A removal mark on an empty point takes nothing from the count
            // here either. OGS's web client and the server's final score
            // count the point with the rest of its region (Beta game 22751);
            // the board still draws the mark there, in place of the square.
            for group in position.constructTerritoryGroups() {
                group.computeTerritory()
                if group.isTerritory {
                    if group.territoryColor == .black {
                        score.black.scoringPositions.formUnion(group.points)
                        score.black.territory += group.points.count
                    } else {
                        score.white.scoringPositions.formUnion(group.points)
                        score.white.territory += group.points.count
                    }
                }
            }
        }
        
        for row in 0..<position.height {
            for column in 0..<position.width {
                if case .hasStone(let color) = position[row, column] {
                    let isRemoved = position.removedStones?.contains([row, column]) ?? false
                    if !isRemoved && input.scoreStones {
                        if color == .black {
                            score.black.stones += 1
                            score.black.scoringPositions.insert([row, column])
                        } else {
                            score.white.stones += 1
                            score.white.scoringPositions.insert([row, column])
                        }
                    }
                    if isRemoved && input.scorePrisoners {
                        if color == .black {
                            score.white.prisoners += 1
                        } else {
                            score.black.prisoners += 1
                        }
                    }
                }
            }
        }
        
        if input.scorePrisoners {
            score.white.prisoners += position.captures[.white] ?? 0
            score.black.prisoners += position.captures[.black] ?? 0
        }
        
        score.black.total = Double(score.black.stones + score.black.territory + score.black.prisoners) + score.black.komi
        score.white.total = Double(score.white.stones + score.white.territory + score.white.prisoners) + score.white.komi
        if input.scoreHandicap {
            score.black.total += Double(score.black.handicap)
            score.white.total += Double(score.white.handicap)
        }
        
        return score
    }

    func computeScoresAndUpdate() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.computeScoresAndUpdate()
            }
            return
        }
        scoringRevision &+= 1
        guard let input = scoringInput() else { return }
        let position = currentPosition
        let revision = scoringRevision
        let positionRevision = position.scoringRevision
        computeQueue.async { [weak self, weak position] in
            let score = Self.computeScore(from: input)
            DispatchQueue.main.async {
                guard let self, let position,
                      self.currentPosition === position,
                      self.scoringRevision == revision,
                      position.scoringRevision == positionRevision else {
                    return
                }
                self.objectWillChange.send()
                position.gameScores = score
            }
        }
    }

    func setRemovedStones(removedString: String) {
        self.currentPosition.removedStones = BoardPosition.points(fromPositionString: removedString)
        if self.gamePhase == .stoneRemoval {
            self.computeScoresAndUpdate()
        }
    }
    
    func setAutoResign(playerId: Int, time: Double) {
        guard let player = playerByOGSId[playerId], let playerColor = stoneColor(of: player) else {
            return
        }
        
        self.clock?.autoResignTime[playerColor] = time
    }
    
    func clearAutoResign(playerId: Int) {
        guard let player = playerByOGSId[playerId], let playerColor = stoneColor(of: player) else {
            return
        }
        
        self.clock?.autoResignTime.removeValue(forKey: playerColor)
    }

    /// A Rengo player dropped from a team takes their disconnection deadline
    /// along: deadlines are kept by color, and a teammate now holds it. The
    /// web client clears that color's countdown the same way.
    func clearAutoResign(droppedIn update: OGSPlayerUpdate?) {
        guard let dropped = update?.droppedPlayers, var clock else { return }
        let colors = [StoneColor.black, .white].filter {
            !dropped[$0].isEmpty && clock.autoResignTime[$0] != nil
        }
        guard !colors.isEmpty else { return }
        for color in colors {
            clock.autoResignTime.removeValue(forKey: color)
            switch color {
            case .black: clock.blackTimeUntilAutoResign = nil
            case .white: clock.whiteTimeUntilAutoResign = nil
            }
        }
        self.clock = clock
    }

    /// Drops every disconnection deadline, so a new subscription starts from
    /// the server's state: one kept across clock updates may have gone stale,
    /// since its clear_auto_resign could be sent while unsubscribed.
    func clearAllAutoResign() {
        guard var clock, !clock.autoResignTime.isEmpty else { return }
        clock.autoResignTime = [:]
        clock.blackTimeUntilAutoResign = nil
        clock.whiteTimeUntilAutoResign = nil
        self.clock = clock
    }
    
    var isUserPlaying: Bool {
        guard let user = ogs?.user else {
            return false
        }
        if gameData?.rengo ?? false, let rengoTeams = gameData?.rengoTeams {
            let players = rengoTeams.black + rengoTeams.white
            for player in players {
                if user.id == player.id {
                    return true
                }
            }
            return false
        } else {
            return user.id == self.blackPlayer?.id || user.id == self.whitePlayer?.id
        }
    }
    
    func stoneColor(of player: OGSUser) -> StoneColor? {
        if rengo {
            if let blackTeam = orderedRengoTeam[.black] ?? gameData?.rengoTeams?[.black] {
                for blackMember in blackTeam {
                    if blackMember.id == player.id {
                        return .black
                    }
                }
            }
            if let whiteTeam = orderedRengoTeam[.white] ?? gameData?.rengoTeams?[.white] {
                for whiteMember in whiteTeam {
                    if whiteMember.id == player.id {
                        return .white
                    }
                }
            }
        } else {
            if player.id == self.blackPlayer?.id {
                return .black
            } else if player.id == self.whitePlayer?.id {
                return .white
            }
        }
        return nil
    }
    
    func stoneColor(ofPlayerWithId playerId: Int) -> StoneColor? {
        if let player = playerByOGSId[playerId] {
            return stoneColor(of: player)
        }
        
        return nil
    }

    /// Whether the player must act by moving or reviewing the current
    /// removed-stone set.
    func requiresUserAction(forPlayerWithId playerId: Int) -> Bool {
        if gamePhase == .stoneRemoval {
            guard let playerColor = stoneColor(ofPlayerWithId: playerId) else {
                return false
            }
            return removedStonesAccepted[playerColor] == nil
                || removedStonesAccepted[playerColor]
                    != currentPosition.removedStones
        }

        guard gamePhase != .finished else {
            return false
        }
        return clock?.currentPlayerId == playerId
    }
    
    var userStoneColor: StoneColor? {
        guard let user = ogs?.user else {
            return nil
        }
        if !isUserPlaying {
            return nil
        }
        return stoneColor(of: user)
    }
    
    var isUserTurn: Bool {
        guard isUserPlaying else {
            return false
        }
        
        guard let user = ogs?.user else {
            return false
        }
        
        guard self.gamePhase == .play else {
            return false
        }
        
        return self.clock?.currentPlayerId == user.id
    }
    
    /// The local territory estimate's lead, counted as the rules count the
    /// final score: komi, White's compensation for a handicap, and under
    /// territory counting the stones and prisoners. Positive values favor
    /// White; zero is even. It is separate from authoritative scoring.
    var estimatedScoreDifference: Double? {
        guard let estimatedScores = currentPosition.estimatedScores else { return nil }
        return estimatedScoreDifference(estimatedScores, of: currentPosition)
    }

    /// The lead of `estimate`, an estimate of `position`, counted with this
    /// game's rules as they stand now. The game's own estimate and Analyze's
    /// both count here, when they show, so a lead follows the rules when the
    /// game's data arrives after the estimate.
    func estimatedScoreDifference(_ estimate: [[PointState]], of position: BoardPosition) -> Double {
        position.estimatedScoreDifference(estimate, scoring: gameData?.estimateScoring ?? EstimateScoring())
    }

    var status: String {
        // Listing metadata can be newer than cached game detail. An annulled
        // result must not become a win or draw because OGS also sends a winner.
        if historySummary?.annulled ?? historyAnnulled
            ?? (ogsRawData?["annulled"] as? Bool) ?? false {
            return String(localized: "Annulled")
        }
        if gameData?.outcome?.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "cancellation" {
            return String(localized: "Cancellation", comment: "HistoryGameCell game outcome")
        }
        if let outcome = gameData?.outcome, let winnerId = gameData?.winner {
            if winnerId == 0 {
                return String(localized: "Game ended in a draw")
            }
            let firstPart = outcome.split(separator: " ").first ?? ""
            let difference = Float(firstPart)
            
            if let winner = playerByOGSId[winnerId], let winnerColor = stoneColor(of: winner) {
                switch outcome.lowercased() {
                case "resignation":
                    return winnerColor == .black ? String(localized: "Black wins by Resignation") : String(localized: "White wins by Resignation")
                case "disconnection":
                    return winnerColor == .black ? String(localized: "Black wins by Disconnection") : String(localized: "White wins by Disconnection")
                case "stone removal timeout":
                    return winnerColor == .black ? String(localized: "Black wins by Stone Removal Timeout") : String(localized: "White wins by Stone Removal Timeout")
                case "timeout":
                    return winnerColor == .black ? String(localized: "Black wins by Timeout") : String(localized: "White wins by Timeout")
                case "disqualification":
                    return winnerColor == .black ? String(localized: "Black wins by Disqualification") : String(localized: "White wins by Disqualification")
                case "moderator decision":
                    return winnerColor == .black ? String(localized: "Black wins by Moderator Decision") : String(localized: "White wins by Moderator Decision")
                case "abandonment":
                    return winnerColor == .black ? String(localized: "Black wins by Abandonment") : String(localized: "White wins by Abandonment")
                default:
                    if let difference {
                        return winnerColor == .black ? String(localized: "Black wins by \(difference, specifier: "%.1f") points") : String(localized: "White wins by \(difference, specifier: "%.1f") points")
                    }
                    return winnerColor == .black ? String(localized: "Black wins by \(outcome)") : String(localized: "White wins by \(outcome)")
                }
            } else {
                return ""
            }
        } else if let difference = estimatedScoreDifference {
            if difference > 0 {
                return String(localized: "White by \(difference, specifier: "%.1f")")
            } else if difference < 0 {
                return String(localized: "Black by \(-difference, specifier: "%.1f")")
            } else {
                return String(
                    localized: "Even",
                    comment: "Estimated score is tied; the game has not necessarily ended"
                )
            }
        } else {
            if gamePhase == .stoneRemoval {
                return String(localized: "Stone Removal Phase", comment: "Game")
            }
            if hasCurrentUndoRequest, let undoRequest {
                let requestedByUser: Bool
                if let requestedBy = undoRequest.requestedBy {
                    requestedByUser = requestedBy == ogs?.user?.id
                } else {
                    // Legacy requests do not identify the requester. Before requests
                    // were allowed on either turn, the requester was not the player to move.
                    requestedByUser = !isUserTurn
                }

                if requestedByUser {
                    return String(
                        localized: "game.undo.request.sent",
                        defaultValue: "Undo requested",
                        comment: "Game status after the user requested an undo"
                    )
                } else {
                    return String(
                        localized: "game.undo.request.received",
                        defaultValue: "Undo requested",
                        comment: "Game status when the opponent requested an undo"
                    )
                }
            }
            if isUserPlaying {
                if isUserTurn {
                    if case .pass = currentPosition.lastMove {
                        return String(localized: "Opponent passed", comment: "Game")
                    } else {
                        let time = userStoneColor == .black ? clock?.blackTime : clock?.whiteTime
                        if let timeLeft = time?.timeLeft, timeLeft <= 10 {
                            return String(localized: "Your move (\(Int(timeLeft), specifier: "%02d"))", comment: "Integer is for time left")
                        }
                        return String(localized: "Your move", comment: "Status indicating that it is the player's turn to move.")
                    }
                } else {
                    if userStoneColor == clock?.currentPlayerColor {
                        return String(localized: "Waiting for teammate", comment: "Game")
                    } else {
                        return String(localized: "Waiting for opponent", comment: "Game")
                    }
                }
            } else {
                if let currentPlayer = clock?.currentPlayerColor {
                    return currentPlayer == .black ? String(localized: "Black to move") : String(localized: "White to move")
                } else {
                    return ""
                }
            }
        }
    }
    
    var undoable: Bool {
        guard !rengo else {
            return false
        }
        
        guard isUserPlaying else {
            return false
        }
        
        guard gamePhase == .play && gameData?.outcome == nil else {
            return false
        }
        
        return undoRequest == nil && currentPosition.lastMoveNumber > initialPosition.lastMoveNumber
    }

    var hasCurrentUndoRequest: Bool {
        undoRequest?.moveNumber == currentPosition.lastMoveNumber
    }

    var canAcceptUndo: Bool {
        guard !rengo,
              isUserPlaying,
              gamePhase == .play,
              gameData?.outcome == nil,
              hasCurrentUndoRequest,
              let undoRequest,
              let user = ogs?.user else {
            return false
        }

        if let requestedBy = undoRequest.requestedBy {
            return requestedBy != user.id
        }
        return isUserTurn
    }

    var canCancelUndo: Bool {
        guard !rengo,
              isUserPlaying,
              gamePhase == .play,
              gameData?.outcome == nil,
              hasCurrentUndoRequest,
              let requestedBy = undoRequest?.requestedBy,
              let user = ogs?.user else {
            return false
        }
        return requestedBy == user.id
    }

    var undoRequestCoordinates: [[Int]] {
        guard hasCurrentUndoRequest,
              let undoRequest,
              var position = positionByLastMoveNumber[undoRequest.moveNumber] else {
            return []
        }

        var coordinates = [[Int]]()
        var remainingMoveCount = undoRequest.moveCount
        while remainingMoveCount > 0 {
            if case .placeStone(let row, let column) = position.lastMove,
               case .hasStone = currentPosition[row, column] {
                coordinates.append([row, column])
            }
            remainingMoveCount -= 1
            guard let previousPosition = position.previousPosition else {
                break
            }
            position = previousPosition
        }
        return coordinates
    }
    
    private var lastSeenChatId: String? = nil
    private var lastSeenChatIndex: Int? = nil
    /// The read lines that a replay left out. One that comes after all, as
    /// after a stall, is still read.
    private var readChatLinesLeftOut = Set<OGSChatLine.ID>()
    /// The lines among the unread ones that are hidden, and so not counted.
    private var hiddenUnreadChatLineCount = 0
    /// The visible lines that arrived after the last one read.
    @Published var chatUnreadCount: Int = 0

    private var unreadChatLineCount: Int {
        (lastSeenChatIndex.map { chatLog.count - $0 - 1 } ?? chatLog.count) - hiddenUnreadChatLineCount
    }

    private func hiddenChatLineCount(after index: Int?) -> Int {
        guard !chatHiddenPlayerIDs.isEmpty else { return 0 }
        let lines = chatLog
        let start = min(lines.count, max(0, (index ?? -1) + 1))
        return lines[start...].reduce(into: 0) { count, line in
            if chatHiddenPlayerIDs.contains(line.user.id) { count += 1 }
        }
    }

    /// Takes the account's block list from the game's service. Lines come
    /// back when a player is no longer blocked, and the unread count follows
    /// either way.
    private func hideChat(ofPlayers playerIDs: Set<Int>) {
        guard chatHiddenPlayerIDs != playerIDs else { return }
        let old = visibleChatLog
        chatHiddenPlayerIDs = playerIDs
        countUnreadChatLines()
        visibleChatChanges.send(old)
    }

    private func countUnreadChatLines() {
        hiddenUnreadChatLineCount = hiddenChatLineCount(after: lastSeenChatIndex)
        let unread = unreadChatLineCount
        if chatUnreadCount != unread { chatUnreadCount = unread }
    }

    /// A context menu can outlive a chat replay, a block or an undo. Only
    /// open the exact preview that is still visible, on its original game.
    /// Importing a line never goes through the game's live move path.
    func openChatVariationInAnalysis(_ line: OGSChatLine) -> BoardPosition? {
        guard analysisAvailable, let variation = line.variation,
              visibleChatLog.contains(where: {
                  $0.id == line.id && $0.variation?.position === variation.position
                      && $0.variationData == line.variationData
              }),
              positionByLastMoveNumber[variation.basePosition.lastMoveNumber] === variation.basePosition,
              moveTree.contains(variation.basePosition) else { return nil }

        // Replay into detached positions first. A rules change must never
        // leave the legal prefix of a now-illegal message in the tree.
        var previous = variation.basePosition
        var path = [BoardPosition]()
        for move in variation.moves {
            guard let next = try? position(after: move, from: previous) else { return nil }
            path.append(next)
            previous = next
        }
        guard previous.hasTheSamePosition(with: variation.position),
              previous.nextToMove == variation.position.nextToMove else { return nil }
        return moveTree.registerAnalysisLine(path, from: variation.basePosition)
    }

    func addChatLine(_ line: OGSChatLine) {
        var line = line
        if let variationData = line.variationData {
            if let basePosition = self.positionByLastMoveNumber[variationData.fromMoveNumber] {
                if let moves = try? variationData.decodedMoves(
                    boardWidth: width,
                    boardHeight: height
                ), var variation = try? Variation(
                    basePosition: basePosition,
                    moves: moves,
                    rules: playRules
                ) {
                    variation.markups = variationData.decodedMarkups(
                        boardWidth: width,
                        boardHeight: height
                    )
                    line.variation = variation
                }
            }
        }
        if chatLog.isEmpty { chatAccountID = ogs?.connectionAccountID }
        let old = visibleChatLog
        let index: Int
        if let earlier = chatLog.lastIndex(where: { $0.id == line.id }) {
            // OGS sent it again, as in a replay.
            index = earlier
            chatLog[index] = line
        } else {
            if let latest = chatLog.last, line.timestamp < latest.timestamp {
                index = chatLog.lastIndex { $0.timestamp <= line.timestamp }.map { $0 + 1 } ?? 0
            } else {
                index = chatLog.endIndex
            }
            chatLog.insert(line, at: index)
            if let readIndex = lastSeenChatIndex, index <= readIndex {
                lastSeenChatIndex = readIndex + 1
            } else if chatHiddenPlayerIDs.contains(line.user.id) {
                hiddenUnreadChatLineCount += 1
            }
        }
        if line.id == lastSeenChatId || readChatLinesLeftOut.contains(line.id), index > lastSeenChatIndex ?? -1 {
            lastSeenChatIndex = index
            hiddenUnreadChatLineCount = hiddenChatLineCount(after: index)
        }

        // A hidden line is in the log and is never counted as unread.
        chatUnreadCount = unreadChatLineCount
        if chatLinesToReplay.remove(line.id) != nil {
            awaitChatReplay()
        } else {
            visibleChatChanges.send(old)
        }
    }

    func resetChats() {
        if let ogsId = self.ogsID {
            lastSeenChatId = preferences[.lastSeenChatIdByOGSGameId]?[ogsId]
        }
        chatLinesToReplay = Set(chatLog.map(\.id))
        if chatAccountID == ogs?.connectionAccountID {
            awaitChatReplay()
        } else {
            removeChatLinesToReplay()
        }
    }

    /// OGS says neither when a replay is over nor what it leaves out, as a line
    /// that a moderator removed. Those go once none came back for a while.
    private func awaitChatReplay() {
        chatReplayCheck?.cancel()
        guard !chatLinesToReplay.isEmpty else { return }
        let step = chatReplayPatience / 10
        chatReplayCheck = Task { @MainActor [weak self] in
            // In steps, of which only one can end while the app is suspended.
            for _ in 1...10 {
                try await Task.sleep(for: .seconds(step))
                try Task.checkCancellation()
            }
            self?.removeChatLinesToReplay()
        }
    }

    /// Without the game's connection no line can come back. The next one
    /// sends the chat from its start, and the wait begins again with that.
    func chatConnectionEnded() {
        chatReplayCheck?.cancel()
        chatLinesToReplay = []
    }

    /// OGS may have sent some of the lines to the signed-in account alone, and
    /// that account has gone. The next connection sends the chat for the new one.
    func removeChatOfEarlierAccount() {
        chatLinesToReplay = Set(chatLog.map(\.id))
        removeChatLinesToReplay()
    }

    private func removeChatLinesToReplay() {
        chatReplayCheck?.cancel()
        let old = visibleChatLog, gone = chatLinesToReplay
        chatLinesToReplay = []
        guard !gone.isEmpty else { return }
        if let index = lastSeenChatIndex {
            let read = Set(chatLog.prefix(index + 1).map(\.id)), left = read.subtracting(gone)
            readChatLinesLeftOut.formUnion(read.intersection(gone))
            lastSeenChatIndex = left.isEmpty ? nil : left.count - 1
        }
        chatLog.removeAll { gone.contains($0.id) }
        countUnreadChatLines()
        visibleChatChanges.send(old)
    }
    
    func markAllChatAsRead() {
        guard let lastChat = chatLog.last, let ogsId = self.ogsID else {
            return
        }
        
        // A covered chat can receive another appearance callback. Publishing
        // the same count would invalidate its layout again on iOS 18.
        if chatUnreadCount != 0 {
            chatUnreadCount = 0
        }
        lastSeenChatIndex = chatLog.count - 1
        hiddenUnreadChatLineCount = 0
        if lastSeenChatId != lastChat.id {
            var lastSeenChatIdByOGSGameId = preferences[.lastSeenChatIdByOGSGameId] ?? [Int: String]()
            lastSeenChatIdByOGSGameId[ogsId] = lastChat.id
            preferences[.lastSeenChatIdByOGSGameId] = lastSeenChatIdByOGSGameId
            lastSeenChatId = lastChat.id
        }
    }
}
