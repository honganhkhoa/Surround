//
//  BoardMarkup.swift
//  Surround
//

import CoreGraphics
import Foundation

struct BoardPoint: Hashable, Comparable {
    let row: Int
    let column: Int

    static func < (lhs: BoardPoint, rhs: BoardPoint) -> Bool {
        lhs.row == rhs.row
            ? lhs.column < rhs.column
            : lhs.row < rhs.row
    }
}

/// Coordinates inside the grid's own frame. The labels and the depth of
/// the board are outside this frame. Both pointer and touch use the same
/// half-cell edges as the grid, even when the cell was rounded to a pixel.
struct BoardHitGrid: Equatable {
    let width: Int
    let height: Int
    let cell: CGFloat

    func point(at location: CGPoint) -> BoardPoint? {
        guard cell.isFinite, cell > 0, location.x.isFinite, location.y.isFinite,
              location.x >= 0, location.y >= 0,
              location.x < CGFloat(width) * cell, location.y < CGFloat(height) * cell else { return nil }
        let row = Int(location.y / cell), column = Int(location.x / cell)
        guard row < height, column < width else { return nil }
        return BoardPoint(row: row, column: column)
    }

    func center(of point: BoardPoint) -> CGPoint {
        CGPoint(x: (CGFloat(point.column) + 0.5) * cell, y: (CGFloat(point.row) + 0.5) * cell)
    }
}

enum StoneRemovalOption: Int {
    case toggleGroup
    case toggleSinglePoint

    /// A typed point and a press on the same intersection must select
    /// exactly the same stones, including any existing scoring marks.
    func points(at point: BoardPoint, on board: BoardPosition) -> Set<[Int]>? {
        guard (0..<board.height).contains(point.row), (0..<board.width).contains(point.column) else { return nil }
        switch self {
        case .toggleGroup: return board.groupForStoneRemoval(atRow: point.row, column: point.column)
        case .toggleSinglePoint: return [[point.row, point.column]]
        }
    }
}

/// Keep a press tied to the position and grid where it began. SwiftUI
/// may continue sending drag updates after the window or game changes.
enum BoardPress: Equatable {
    enum Action: Equatable {
        case play(BoardPosition.PlacementRule)
        case score(StoneRemovalOption, removed: Set<[Int]>)
    }

    struct Target: Equatable {
        let position: ObjectIdentifier
        let frame: CGRect
        let grid: BoardHitGrid
        let action: Action

        /// The opponent can edit the proposal without replacing the
        /// position. Recheck it here even before SwiftUI redraws.
        func scoringPoints(at point: BoardPoint?, on board: BoardPosition) -> Set<[Int]>? {
            guard let point, position == ObjectIdentifier(board),
                  case let .score(option, removed) = action,
                  removed == (board.removedStones ?? []) else { return nil }
            return option.points(at: point, on: board)
        }
    }

    case idle, tracking(Target), cancelled

    mutating func update(on target: Target?) -> Bool {
        if case .idle = self, let target { self = .tracking(target) }
        guard case .tracking(let original) = self, original == target else {
            self = .cancelled
            return false
        }
        return true
    }

    mutating func end(on target: Target?) -> Bool {
        defer { self = .idle }
        guard case .tracking(let original) = self else { return false }
        return original == target
    }
}

extension BoardPoint {
    var move: Move { .placeStone(row, column) }

    /// A1 is the lower left in the coordinates printed on a Go board.
    /// OGS move strings use a different origin and include the letter I.
    private static let columns = Array("ABCDEFGHJKLMNOPQRSTUVWXYZ".utf8)

    init?(coordinate input: String, width: Int, height: Int) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...3).contains(text.utf8.count), let letter = text.utf8.first else { return nil }
        let uppercase = (97...122).contains(letter) ? letter - 32 : letter
        guard let column = Self.columns.firstIndex(of: uppercase), column < width else { return nil }
        let digits = text.utf8.dropFirst()
        guard digits.first != 48, digits.allSatisfy({ (48...57).contains($0) }),
              let number = Int(text.dropFirst()), number <= height else { return nil }
        self.init(row: height - number, column: column)
    }

    func coordinate(width: Int, height: Int) -> String? {
        guard (0..<width).contains(column), (0..<height).contains(row),
              Self.columns.indices.contains(column) else { return nil }
        return "\(UnicodeScalar(Self.columns[column]))\(height - row)"
    }

    /// Make a temporary position to check captures, suicide and ko. An
    /// illegal intersection is never redirected to a different legal one.
    func placement(on board: BoardPosition, rule: BoardPosition.PlacementRule) -> BoardPosition? {
        guard (0..<board.height).contains(row), (0..<board.width).contains(column) else { return nil }
        return try? rule.position(after: move, from: board)
    }
}

/// The board uses zero-based rows from the top. The printed Go
/// coordinates and VoiceOver row numbers both start at the bottom.
struct BoardRowReading: Equatable {
    let black: String
    let white: String
    let dead: String
    let neutral: String
    struct Mark: Equatable {
        let coordinate: String
        let markup: BoardMarkup
    }
    let marks: [Mark]

    init?(rowNumber: Int, on board: BoardPosition, markups: BoardMarkups = [:]) {
        guard rowNumber > 0, rowNumber <= board.height else { return nil }
        let row = board.height - rowNumber
        var black = [String](), white = [String](), dead = [String](), neutral = [String]()
        var marks = [Mark]()
        for column in 0..<board.width {
            guard let name = BoardPoint(row: row, column: column)
                .coordinate(width: board.width, height: board.height) else { continue }
            if let markup = markups[BoardPoint(row: row, column: column)], markup.isVisible {
                marks.append(Mark(coordinate: name, markup: markup))
            }
            let marked = board.removedStones?.contains([row, column]) == true
            switch board[row, column] {
            case .hasStone(let color):
                if color == .black { black.append(name) } else { white.append(name) }
                if marked { dead.append(name) }
            case .empty:
                if marked { neutral.append(name) }
            }
        }
        self.black = black.joined(separator: ", ")
        self.white = white.joined(separator: ", ")
        self.dead = dead.joined(separator: ", ")
        self.neutral = neutral.joined(separator: ", ")
        self.marks = marks
    }
}

enum BoardMarkShape: String, CaseIterable, Hashable {
    case triangle
    case square
    case circle
    case cross
}

struct BoardMarkup: Equatable {
    var label: String?
    var shapes = Set<BoardMarkShape>()

    init(label: String? = nil, shapes: Set<BoardMarkShape> = []) {
        self.label = label
        self.shapes = shapes
    }

    var isEmpty: Bool {
        label == nil && shapes.isEmpty
    }

    /// Whether the board draws anything for it. An empty label draws
    /// nothing, so it neither shows a mark nor hides automatic indicators.
    var isVisible: Bool {
        label?.isEmpty == false || !shapes.isEmpty
    }
}

typealias BoardMarkups = [BoardPoint: BoardMarkup]

enum AnalyzeBoardTool: String, CaseIterable, Hashable {
    case moves
    case letters
    case numbers
    case triangle
    case square
    case circle
    case cross
    case eraser

    var shape: BoardMarkShape? {
        BoardMarkShape(rawValue: rawValue)
    }

    /// The first point decides whether a stroke adds marks or erases them.
    /// A coordinate applies the same rule to a single intersection.
    func clears(_ markup: BoardMarkup?) -> Bool {
        self == .eraser || matches(markup)
    }

    func matches(_ markup: BoardMarkup?) -> Bool {
        guard let markup else {
            return false
        }
        if let shape {
            return markup.shapes.contains(shape)
        }
        switch self {
        case .letters:
            return markup.label?.isBoardLetter == true
        case .numbers:
            return markup.label?.isBoardNumber == true
        default:
            return false
        }
    }
}

extension Dictionary where Key == BoardPoint, Value == BoardMarkup {
    mutating func paint(_ tool: AnalyzeBoardTool, at point: BoardPoint) {
        if let shape = tool.shape {
            self[point] = BoardMarkup(shapes: [shape])
        } else if tool == .letters {
            self[point] = BoardMarkup(label: nextBoardLetter)
        } else if tool == .numbers {
            self[point] = BoardMarkup(label: nextBoardNumber)
        } else if tool == .eraser {
            self[point] = nil
        }
    }

    var nextBoardLetter: String {
        let sequence = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        let highestIndex = values.compactMap { markup -> Int? in
            guard let label = markup.label,
                  label.count == 1,
                  let character = label.first else {
                return nil
            }
            return sequence.firstIndex(of: character)
        }.max() ?? -1
        return String(sequence[(highestIndex + 1) % sequence.count])
    }

    var nextBoardNumber: String {
        let highestNumber = values.compactMap { markup -> Int? in
            guard let label = markup.label, label.isBoardNumber else {
                return nil
            }
            return Int(label)
        }.max() ?? 0
        return String(highestNumber == Int.max ? 1 : highestNumber + 1)
    }

    func ogsMarks(boardWidth: Int, boardHeight: Int) -> [String: String] {
        var pointsByKey = [String: [BoardPoint]]()
        for (point, markup) in self where point.row >= 0
            && point.column >= 0
            && point.row < boardHeight
            && point.column < boardWidth {
            if let label = markup.label, !label.isEmpty, label.count <= 3 {
                pointsByKey[label, default: []].append(point)
            }
            for shape in markup.shapes {
                pointsByKey[shape.rawValue, default: []].append(point)
            }
        }

        return pointsByKey.reduce(into: [:]) { result, entry in
            let coordinates = entry.value.sorted().compactMap { point in
                BoardMarkupCodec.ogsCoordinate(for: point)
            }.joined()
            if !coordinates.isEmpty {
                result[entry.key] = coordinates
            }
        }
    }
}

enum BoardMarkupCodec {
    static func decode(
        _ marks: [String: String]?,
        boardWidth: Int,
        boardHeight: Int
    ) -> BoardMarkups {
        guard let marks else {
            return [:]
        }

        var result = BoardMarkups()
        for (key, coordinates) in marks {
            let shape = BoardMarkShape(rawValue: key)
            let label = shape == nil && !key.isEmpty && key.count <= 3
                ? key
                : nil
            guard shape != nil || label != nil else {
                continue
            }

            let bytes = Array(coordinates.utf8)
            for index in stride(from: 0, to: bytes.count - 1, by: 2) {
                guard let column = coordinateIndex(bytes[index]),
                      let row = coordinateIndex(bytes[index + 1]),
                      row < boardHeight,
                      column < boardWidth else {
                    continue
                }
                let point = BoardPoint(row: row, column: column)
                var markup = result[point] ?? BoardMarkup()
                if let shape {
                    markup.shapes.insert(shape)
                }
                if let label {
                    markup.label = label
                }
                result[point] = markup
            }
        }
        return result
    }

    fileprivate static func ogsCoordinate(for point: BoardPoint) -> String? {
        let labels = Array("abcdefghijklmnopqrstuvwxyz")
        guard point.row >= 0,
              point.column >= 0,
              point.row < labels.count,
              point.column < labels.count else {
            return nil
        }
        return String(labels[point.column]) + String(labels[point.row])
    }

    private static func coordinateIndex(_ byte: UInt8) -> Int? {
        let a = Character("a").asciiValue!
        let z = Character("z").asciiValue!
        guard byte >= a, byte <= z else {
            return nil
        }
        return Int(byte - a)
    }
}

private extension String {
    var isBoardLetter: Bool {
        count == 1 && first?.isASCII == true && first?.isLetter == true
    }

    var isBoardNumber: Bool {
        !isEmpty && allSatisfy(\.isNumber) && Int(self) != nil
    }
}
