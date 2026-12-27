//
//  BoardPosition.swift
//  Surround
//
//  Created by Anh Khoa Hong on 4/18/20.
//

import Foundation
import Dispatch
import Combine

private let coordinateLabels = "abcdefghijklmnopqrstuvwxyz".map { $0 }

enum PointState: Equatable {
    case empty
    case hasStone(StoneColor)
}

enum StoneColor: String, Codable {
    case black
    case white
    func opponentColor() -> StoneColor {
        if case .black = self {
            return .white
        } else {
            return .black
        }
    }
}

enum Move: Equatable, Hashable {
    case placeStone(Int, Int)
    case pass
    
    func toOGSString() -> String {
        switch self {
        case .placeStone(let row, let column):
            return "\(coordinateLabels[column])\(coordinateLabels[row])"
        case .pass:
            return ".."
        }
    }
    
    static func fromMoveString(
        moveString: String,
        boardWidth: Int,
        boardHeight: Int
    ) throws -> [Move] {
        guard boardWidth > 0, boardHeight > 0 else {
            throw MoveStringError.invalidBoardSize
        }

        let bytes = Array(moveString.utf8)
        guard bytes.count.isMultiple(of: 2) else {
            throw MoveStringError.oddLength
        }
        guard !bytes.contains(Character("!").asciiValue!) else {
            throw MoveStringError.editedMoveUnsupported
        }

        var result = [Move]()
        result.reserveCapacity(bytes.count / 2)
        for index in stride(from: 0, to: bytes.count, by: 2) {
            let columnByte = bytes[index]
            let rowByte = bytes[index + 1]
            if columnByte == Character(".").asciiValue!,
               rowByte == Character(".").asciiValue! {
                result.append(.pass)
                continue
            }

            guard let column = coordinateIndex(from: columnByte),
                  let row = coordinateIndex(from: rowByte) else {
                throw MoveStringError.invalidCoordinate
            }
            guard column < boardWidth, row < boardHeight else {
                throw MoveStringError.outOfBounds
            }
            result.append(.placeStone(row, column))
        }
        return result
    }

    static func moveString(
        from moves: [Move],
        boardWidth: Int,
        boardHeight: Int
    ) throws -> String {
        guard boardWidth > 0, boardHeight > 0 else {
            throw MoveStringError.invalidBoardSize
        }

        var result = ""
        result.reserveCapacity(moves.count * 2)
        for move in moves {
            if case .placeStone(let row, let column) = move {
                guard row >= 0,
                      column >= 0,
                      row < boardHeight,
                      column < boardWidth,
                      row < coordinateLabels.count,
                      column < coordinateLabels.count else {
                    throw MoveStringError.outOfBounds
                }
            }
            result += move.toOGSString()
        }
        return result
    }

    private static func coordinateIndex(from byte: UInt8) -> Int? {
        let lowercaseA = Character("a").asciiValue!
        let lowercaseZ = Character("z").asciiValue!
        let uppercaseA = Character("A").asciiValue!
        let uppercaseZ = Character("Z").asciiValue!
        if byte >= lowercaseA, byte <= lowercaseZ {
            return Int(byte - lowercaseA)
        }
        if byte >= uppercaseA, byte <= uppercaseZ {
            return Int(byte - uppercaseA)
        }
        return nil
    }
}

enum MoveStringError: Error, Equatable {
    case invalidBoardSize
    case oddLength
    case editedMoveUnsupported
    case invalidCoordinate
    case outOfBounds
}

enum MoveError: Error {
    case pointAlreadyOccupied
    case illegalKoMove
    case suicidalMove
    case unexpectedInvalidMove
}

class TerritoryGroup: Equatable, Hashable {
    var points: Set<[Int]>
    var state: PointState
    var neighbors = Set<TerritoryGroup>()

    var debugDescription: String {
        "\(points.count) points: \(points.map({ "[\($0[0]), \($0[1])]" }).joined(separator: ", "))"
    }
    
    init(points: Set<[Int]>, state: PointState) {
        self.points = points
        self.state = state
    }
    
    static func == (lhs: TerritoryGroup, rhs: TerritoryGroup) -> Bool {
        return lhs.points == rhs.points
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(points)
    }

    var isTerritory = false
    var territoryColor = StoneColor.black
    func computeTerritory() {
        guard state == .empty else {
            return
        }
        
        for neighbor in neighbors {
            if case .hasStone(let color) = neighbor.state {
                for neighbor in neighbors {
                    if neighbor.state != .empty && neighbor.state != .hasStone(color) {
                        return
                    }
                }
                isTerritory = true
                territoryColor = color
                break
            }
        }
    }
}

/// Whether anyone still waits for a piece of queued work. The wait ends on
/// the main thread; the worker queue reads it when the work's turn comes.
private final class QueuedWorkInterest: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting = true

    var isWaiting: Bool { lock.withLock { waiting } }
    func end() { lock.withLock { waiting = false } }
}

class BoardPosition: ObservableObject {
    var width: Int {
        didSet { scoringRevision &+= 1 }
    }
    var height: Int {
        didSet { scoringRevision &+= 1 }
    }
    var board: [[PointState]] {
        didSet { scoringRevision &+= 1 }
    }
    var nextToMove: StoneColor {
        didSet { scoringRevision &+= 1 }
    }
    var previousPosition: BoardPosition?
    var lastMove: Move?
    var lastMoveColor: StoneColor?
    var captures: [StoneColor: Int] = [.black: 0, .white: 0] {
        didSet { scoringRevision &+= 1 }
    }
    @Published var removedStones: Set<[Int]>? {
        didSet { scoringRevision &+= 1 }
    }
    private(set) var scoringRevision: UInt64 = 0

    /// Value-only inputs; a scoring worker must never retain the live board.
    struct ScoringSnapshot: Equatable {
        let width: Int
        let height: Int
        let board: [[PointState]]
        let captures: [StoneColor: Int]
        let removedStones: Set<[Int]>?

        func makePosition() -> BoardPosition {
            let position = BoardPosition(width: width, height: height)
            position.board = board
            position.captures = captures
            position.removedStones = removedStones
            return position
        }
    }

    func scoringSnapshot() -> ScoringSnapshot {
        precondition(Thread.isMainThread)
        return ScoringSnapshot(
            width: width, height: height, board: board,
            captures: captures, removedStones: removedStones
        )
    }
    @Published var gameScores: GameScores?
    @Published var estimatedScores: [[PointState]]?
    var lastMoveNumber = 0
    
    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        self.board = Array(repeating: Array(repeating: .empty, count: self.width), count: self.height)
        self.nextToMove = .black
    }
    
    init(fromPreviousPosition previousPosition: BoardPosition, lastMove: Move) {
        self.width = previousPosition.width
        self.height = previousPosition.height
        self.lastMove = lastMove
        self.lastMoveColor = previousPosition.nextToMove
        self.nextToMove = previousPosition.nextToMove.opponentColor()
        self.board = previousPosition.board
        self.captures = previousPosition.captures
        self.lastMoveNumber = previousPosition.lastMoveNumber + 1

        self.previousPosition = previousPosition
    }
    
    subscript(row: Int, column: Int) -> PointState {
        get {
            return self.board[row][column]
        }
        set {
            self.board[row][column] = newValue
        }
    }
    
    subscript(point: [Int]) -> PointState {
        get {
            return self[point[0], point[1]]
        }
        set {
            self[point[0], point[1]] = newValue
        }
    }
    
    func hasTheSamePosition(with otherPosition: BoardPosition) -> Bool {
        if self.width != otherPosition.width || self.height != otherPosition.height {
            return false
        }
        
        for row in 0..<self.height {
            for column in 0..<self.width {
                switch (self[row, column], otherPosition[row, column]) {
                case (.hasStone(let color), .hasStone(let otherColor)):
                    if color != otherColor {
                        return false
                    }
                case (.empty, .empty):
                    break
                default:
                    return false
                }
            }
        }
        return true
    }
    
    func putStone(row: Int, column: Int, color: StoneColor) {
        self.board[row][column] = .hasStone(color)
    }
    
    func neighbors(row: Int, column: Int) -> Set<[Int]> {
        let neighbors = [[-1, 0], [0, 1], [1, 0], [0, -1]].map { delta in
            return [row + delta[0], column + delta[1]]
        }
        
        return Set(neighbors.filter { neighbor in
            return neighbor[0] >= 0 && neighbor[0] < self.height && neighbor[1] >= 0 && neighbor[1] < self.width
        })
    }
    
    func neighbors(of point: [Int]) -> Set<[Int]> {
        return self.neighbors(row: point[0], column: point[1])
    }
    
    func groupWithSameState(atRow row: Int, column: Int) -> Set<[Int]> {
        var result = Set<[Int]>([[row, column]])
        var currentPoints = Set<[Int]>([[row, column]])
        while currentPoints.count > 0 {
            var nextPoints = Set<[Int]>()
            for point in currentPoints {
                for neighbor in neighbors(of: point).filter({ self[$0] == self[point] }) {
                    if !result.contains(neighbor) {
                        result.insert(neighbor)
                        nextPoints.insert(neighbor)
                    }
                }
            }
            currentPoints = nextPoints
        }
        return result
    }
    
    func stoneGroup(atRow row: Int, column: Int) -> Set<[Int]> {
        guard case .hasStone = self[row, column] else {
            return []
        }
        
        return groupWithSameState(atRow: row, column: column)
    }
    
    func stoneGroup(at point: [Int]) -> Set<[Int]> {
        return self.stoneGroup(atRow: point[0], column: point[1])
    }
    
    func liberties(group: Set<[Int]>) -> Set<[Int]> {
        var liberties = Set<[Int]>()
        for point in group {
            for neighbor in self.neighbors(of: point) {
                if case .empty = self[neighbor] {
                    liberties.insert(neighbor)
                }
            }
        }
        return liberties
    }
    
    func captureGroup(group: Set<[Int]>) {
        guard group.count > 0 else {
            return
        }
        
        guard case .hasStone(let color) = self[group.randomElement()!] else {
            return
        }

        self.captures[color.opponentColor(), default: 0] += group.count
        for point in group {
            self[point] = .empty
        }
    }
    
    /// A variation may start during free placement and end in normal play.
    /// Select the rule anew for each move, including in a detached preview.
    struct PlayRules: Equatable {
        var freeHandicapStones = 0
        var allowsSelfCapture = false

        func placement(from board: BoardPosition) -> PlacementRule {
            if freeHandicapStones > 1, board.lastMoveNumber < freeHandicapStones - 1 {
                return .freeHandicap
            }
            return allowsSelfCapture ? .selfCaptureAllowed : .standard
        }
    }

    /// Preview, pointer selection and commitment all need the same next
    /// player. During free handicap placement Black can move again.
    enum PlacementRule: Equatable {
        case standard, selfCaptureAllowed, freeHandicap

        func position(after move: Move, from board: BoardPosition) throws -> BoardPosition {
            if self == .freeHandicap { return try board.makeHandicapPlacement(move: move) }
            return try board.makeMove(move: move, allowsSelfCapture: self == .selfCaptureAllowed)
        }
    }

    func makeHandicapPlacement(move: Move) throws -> BoardPosition {
        switch move {
        case .pass:
            throw MoveError.unexpectedInvalidMove
        case .placeStone(let row, let column):
            if case .hasStone = self[row, column] {
                throw MoveError.pointAlreadyOccupied
            }
            let newPosition = BoardPosition(fromPreviousPosition: self, lastMove: move)
            newPosition.nextToMove = self.nextToMove
            newPosition[row, column] = .hasStone(self.nextToMove)
            return newPosition
        }
    }
    
    func makeMove(move: Move, allowsSelfCapture: Bool = false) throws -> BoardPosition {
        switch move {
        case .pass:
            return BoardPosition(fromPreviousPosition: self, lastMove: move)
        case .placeStone(let row, let column):
            if case .hasStone = self[row, column] {
                throw MoveError.pointAlreadyOccupied
            }
            let newPosition = BoardPosition(fromPreviousPosition: self, lastMove: move)
            newPosition[row, column] = .hasStone(self.nextToMove)
            
            // Capture
            var hasCapture = false
            for neighbor in newPosition.neighbors(row: row, column: column) {
                if case .hasStone(let color) = newPosition[neighbor] {
                    if color == self.nextToMove.opponentColor() {
                        let neighborGroup = newPosition.stoneGroup(at: neighbor)
                        if newPosition.liberties(group: neighborGroup).count == 0 {
                            newPosition.captureGroup(group: neighborGroup)
                            hasCapture = true
                        }
                    }
                }
            }
            
            if hasCapture {
                if self.previousPosition?.hasTheSamePosition(with: newPosition) ?? false {
                    throw MoveError.illegalKoMove
                }
            } else {
                let groupWithNewMove = newPosition.stoneGroup(atRow: row, column: column)
                if newPosition.liberties(group: groupWithNewMove).count == 0 {
                    if !allowsSelfCapture {
                        throw MoveError.suicidalMove
                    } else {
                        newPosition.captureGroup(group: groupWithNewMove)
                    }
                }
            }
            
            return newPosition
        }
    }
    
    func printPosition() {
        for i in 0..<self.height {
            print((0..<self.width).map({
                switch self[i, $0] {
                case .empty:
                    return " "
                case .hasStone(let color):
                    return color == .black ? "x" : "o"
                }
            }).joined(separator: ""))
        }
    }
    
    static func points(fromPositionString positionString: String) -> Set<[Int]> {
        var result = Set<[Int]>()
        for index in stride(from: 0, to: positionString.count, by: 2) {
            let column = positionString[positionString.index(positionString.startIndex, offsetBy: index)].asciiValue! - "a".first!.asciiValue!
            let row = positionString[positionString.index(positionString.startIndex, offsetBy: index + 1)].asciiValue! - "a".first!.asciiValue!
            result.insert([Int(row), Int(column)])
        }
        return result
    }
    
    static func positionString(fromPoints points: Set<[Int]>) -> String {
        var result = ""
        let sortedPoints = points.sorted {
            return $0[0] < $1[0] || ($0[0] == $1[0] && $0[1] < $1[1])
        }
        for point in sortedPoints {
            let row = point[0]
            let column = point[1]
            result += "\(coordinateLabels[column])\(coordinateLabels[row])"
        }
        return result
    }
    
    /// Marks each point of a row-major board (1 Black, -1 White, 0 empty)
    /// with the side expected to own it.
    typealias TerritoryEstimator = (_ width: Int, _ height: Int, _ data: inout [CInt], _ whiteToMove: Bool) -> Void

    static let scoreEstimator: TerritoryEstimator = { width, height, data, whiteToMove in
        se_estimate(CInt(width), CInt(height), &data, whiteToMove ? -1 : 1, 1000, Float(0.3))
    }

    /// One estimate at a time across games. `se_estimate` keeps a lock of its
    /// own for every caller; this one is taken before it, so that work given
    /// up while another game's estimate held the estimator is skipped once
    /// its turn comes instead of running.
    private static let estimatorLock = NSLock()

    /// Call on the main thread to capture live state before dispatching work.
    ///
    /// The work waits its turn on `queue`, and the estimator cannot be stopped
    /// once it runs: a 19×19 estimate takes a few tenths of a second. So work
    /// whose subscriber has gone by the time its turn comes is skipped, on
    /// the queue and again once it holds the estimator, which another game
    /// may have held meanwhile. A queue of estimates nobody waits for would
    /// otherwise hold up the one that is wanted, and the scoring that shares
    /// the queue. The publisher is for one subscriber: when it cancels,
    /// nobody waits.
    ///
    /// A board without stones of both colours is not estimated unless
    /// `forScoring` is true. `Goban.cc` (`computeTerritory` +
    /// `computeStrongLife`) assigns every point of an empty or one-colour
    /// board to the lone colour regardless of who is to move or whether stones
    /// were captured — so an opening capture (such as B19, A19, A18) would
    /// otherwise award all points to Black. Leaving the rest open keeps each
    /// stone on its own side as the estimator does once both colours remain on
    /// the board. A board estimated `forScoring` always goes to the estimator
    /// so enclosed territory on a settled one-colour board stays that colour's.
    func estimateTerritory(
        on queue: DispatchQueue?, forScoring: Bool = false,
        estimator: @escaping TerritoryEstimator = BoardPosition.scoreEstimator
    ) -> AnyPublisher<[[PointState]], Never> {
        precondition(Thread.isMainThread)
        let snapshot = scoringSnapshot()
        let width = snapshot.width
        let height = snapshot.height
        let board = snapshot.board
        let nextToMove = self.nextToMove
        let interest = QueuedWorkInterest()
        return Future<[[PointState]], Never> { promise in
            let queue = queue ?? DispatchQueue.global()
            queue.async {
                guard interest.isWaiting else { return }
                var data = board.joined().map({ state -> CInt in
                    switch state {
                    case .empty:
                        return 0
                    case .hasStone(let color):
                        return color == .white ? -1 : 1
                    }
                })
                if forScoring || (data.contains(1) && data.contains(-1)) {
                    let ran = BoardPosition.estimatorLock.withLock { () -> Bool in
                        guard interest.isWaiting else { return false }
                        estimator(width, height, &data, nextToMove == .white)
                        return true
                    }
                    guard ran else { return }
                }

                var estimatedTerritory = Array(repeating: Array(repeating: PointState.empty, count: width), count: height)
                for i in 0..<height * width {
                    let row = i / width
                    let column = i % width
                    if data[i] == 0 {
                        estimatedTerritory[row][column] = .empty
                    } else if data[i] == -1 {
                        estimatedTerritory[row][column] = .hasStone(.white)
                    } else {
                        estimatedTerritory[row][column] = .hasStone(.black)
                    }
                }
                promise(.success(estimatedTerritory))
            }
        }
        .handleEvents(receiveCancel: { interest.end() })
        .eraseToAnyPublisher()
    }
    
    func estimateScore() {
        DispatchQueue.global().async { [self] in
            var data = board.joined().map({ state -> CInt in
                switch state {
                case .empty:
                    return 0
                case .hasStone(let color):
                    return color == .white ? -1 : 1
                }
            })
            
            print(data)
            se_estimate(CInt(width), CInt(height), &data, nextToMove == .white ? -1 : 1, 1000, Float(0.3))
            print(data)

            DispatchQueue.main.async { [self] in
                estimatedScores = Array(repeating: Array(repeating: .empty, count: width), count: height)
                for i in 0..<height * width {
                    let row = i / width
                    let column = i % width
                    if data[i] == 0 {
                        estimatedScores![row][column] = .empty
                    } else if data[i] == -1 {
                        estimatedScores![row][column] = .hasStone(.white)
                    } else {
                        estimatedScores![row][column] = .hasStone(.black)
                    }
                }
            }
        }
    }
    
    private var _territoryGroupId: [[Int]] = []
    private var _currentTerritoryId = 0
    private var _territoryGroupById = [Int: TerritoryGroup]()
    private func _territoryGroup(atRow row: Int, column: Int) -> TerritoryGroup? {
        return _territoryGroupById[_territoryGroupId[row][column]]
    }
    
    /// What a point is when area is counted: a stone marked as removed leaves
    /// an empty point. A removal mark on an empty point changes nothing,
    /// because OGS counts such a point like any other empty one (Beta game
    /// 22751, in the test fixtures).
    private func _territoryState(of point: [Int]) -> PointState {
        (removedStones?.contains(point) ?? false) ? .empty : self[point]
    }

    private func _constructTerritoryGroupFromPoint(row: Int, column: Int, state: PointState) -> TerritoryGroup {
        var pointsForGroup = Set([[row, column]])
        var currentPoints = Set(pointsForGroup)
        while currentPoints.count > 0 {
            var nextPoints = Set<[Int]>()
            for point in currentPoints {
                for neighbor in neighbors(of: point) {
                    if _territoryState(of: neighbor) == state {
                        if _territoryGroupId[neighbor[0]][neighbor[1]] == 0 {
                            _territoryGroupId[neighbor[0]][neighbor[1]] = _currentTerritoryId
                            nextPoints.insert(neighbor)
                            pointsForGroup.insert(neighbor)
                        }
                    }
                }
            }
            currentPoints = nextPoints
        }
        let group = TerritoryGroup(points: pointsForGroup, state: state)
        return group
    }
    
    func constructTerritoryGroups() -> [TerritoryGroup] {
        _territoryGroupId = Array(repeating: Array(repeating: 0, count: self.width), count: self.height)
        _currentTerritoryId = 0
        var groups = [TerritoryGroup]()
        _territoryGroupById = [Int: TerritoryGroup]()
        for row in 0..<height {
            for column in 0..<width {
                if _territoryGroupId[row][column] == 0 {
                    _currentTerritoryId += 1
                    _territoryGroupId[row][column] = _currentTerritoryId
                    let newGroup = _constructTerritoryGroupFromPoint(row: row, column: column, state: _territoryState(of: [row, column]))
                    groups.append(newGroup)
                    _territoryGroupById[_currentTerritoryId] = newGroup
                }
            }
        }
        for group in groups {
            for point in group.points {
                for neighbor in neighbors(of: point) {
                    let neighborGroupId = _territoryGroupId[neighbor[0]][neighbor[1]]
                    group.neighbors.insert(_territoryGroupById[neighborGroupId]!)
                }
            }
        }
        return groups
    }
    
    func groupForStoneRemoval(atRow row: Int, column: Int) -> Set<[Int]> {
        let isInitialPointRemoved = removedStones?.contains([row, column]) ?? false
        if self[row, column] == .empty {
            return groupWithSameState(atRow: row, column: column).filter({
                let isRemoved = self.removedStones?.contains($0) ?? false
                return isRemoved == isInitialPointRemoved
            })
        } else {
            var result = Set<[Int]>([[row, column]])
            var visited = Set<[Int]>(result)
            let initialPointState = self[row, column]
            var currentPoints = Set<[Int]>(result)
            while currentPoints.count > 0 {
                var nextPoints = Set<[Int]>()
                for point in currentPoints {
                    for neighbor in neighbors(of: point) {
                        let isNeighborEmpty = self[neighbor] == .empty
                        let isNeighborRemoved = removedStones?.contains(neighbor) ?? false
                        let isNeighborInSameState = self[neighbor] == initialPointState
                        if isNeighborEmpty || (isNeighborInSameState && (isNeighborRemoved == isInitialPointRemoved)) {
                            if !visited.contains(neighbor) {
                                visited.insert(neighbor)
                                nextPoints.insert(neighbor)
                                if !isNeighborEmpty {
                                    result.insert(neighbor)
                                }
                            }
                        }
                    }
                }
                currentPoints = nextPoints
            }
            
            return result
        }
    }
}

/// What a game's rules make of a territory estimate's ownership.
struct EstimateScoring: Equatable {
    var komi: Double = 0
    /// White's points for Black's handicap stones where the rules score them
    /// (`OGSGame.handicapCompensation`).
    var handicapCompensation = 0
    /// Territory counting (Japanese and Korean rules): territory and
    /// prisoners score, stones on the board do not.
    var countsTerritory = false
}

extension BoardPosition {
    /// A detached copy of the stones that shows `estimate`. This position,
    /// which the game, its move tree and its clocks share, is left as it is.
    /// Scoring marks and removed stones stay behind: an estimate is of the
    /// stones as they stand.
    func copy(showingEstimate estimate: [[PointState]]) -> BoardPosition {
        let copy = BoardPosition(width: width, height: height)
        copy.board = board
        copy.nextToMove = nextToMove
        copy.previousPosition = previousPosition
        copy.lastMove = lastMove
        copy.lastMoveColor = lastMoveColor
        copy.captures = captures
        copy.lastMoveNumber = lastMoveNumber
        copy.estimatedScores = estimate
        return copy
    }

    /// The lead of `estimate`, an estimate of this position's stones, counted
    /// as the final score counts it (`Game.computeScore`). Positive values
    /// favor White; zero is even.
    ///
    /// The estimator marks every point with its owner, live stones included,
    /// which is an area count. Under territory counting a stone is no point:
    /// a live one is not territory, and a dead one is its owner's loss twice,
    /// as the opponent's territory and as a prisoner. So each stone on the
    /// board gives its opponent a point back, and the prisoners already taken
    /// are added, as the web client's `adjust_estimate` does.
    func estimatedScoreDifference(_ estimate: [[PointState]], scoring: EstimateScoring) -> Double {
        var difference = scoring.komi + Double(scoring.handicapCompensation)
        for row in 0..<min(height, estimate.count) {
            for column in 0..<min(width, estimate[row].count) {
                if case .hasStone(let owner) = estimate[row][column] {
                    difference += owner == .white ? 1 : -1
                }
                if scoring.countsTerritory, case .hasStone(let stone) = self[row, column] {
                    difference += stone == .black ? 1 : -1
                }
            }
        }
        if scoring.countsTerritory {
            // `captures[color]` holds the prisoners that color has taken.
            difference += Double((captures[.white] ?? 0) - (captures[.black] ?? 0))
        }
        return difference
    }

    /// Whether scoring draws an ownership square at a point: a scored or
    /// estimated owner. Dame marks only empty removed points, never a square.
    /// A board that leaves the position's estimate out passes
    /// `includingEstimate: false`.
    func hasOwnershipMark(atRow row: Int, column: Int, includingEstimate: Bool = true) -> Bool {
        guard row >= 0, row < height, column >= 0, column < width else { return false }
        if let scores = gameScores,
           !(self[row, column] == .empty && (removedStones?.contains([row, column]) ?? false)),
           scores.black.scoringPositions.contains([row, column])
            || scores.white.scoringPositions.contains([row, column]) {
            return true
        }
        if includingEstimate, let estimate = estimatedScores, case .hasStone = estimate[row][column] {
            return true
        }
        return false
    }
}
