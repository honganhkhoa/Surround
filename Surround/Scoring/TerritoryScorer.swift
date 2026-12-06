//
//  TerritoryScorer.swift
//  Surround
//

import Foundation
import JavaScriptCore

/// Exact provisional territory ownership, using the same goscorer as OGS.
/// The script is immutable bundled code. No web view, network or user-provided
/// JavaScript participates: board values cross the bridge as arrays only.
struct TerritoryScorer {
    private final class Resources: NSObject {}

    static let bundled = TerritoryScorer(source: {
        guard let url = Bundle(for: Resources.self).url(forResource: "goscorer", withExtension: "js") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }())

    private let source: String?

    /// Source injection also makes a missing or invalid bundled script testable.
    init(source: String?) {
        self.source = source
    }

    /// A fresh JavaScript context belongs to this invocation and never escapes
    /// its thread. Different games may score concurrently; no JS state is shared.
    /// Only Swift values leave the autorelease pool. A missing script, exception
    /// or malformed result yields no score, never the old enclosure approximation.
    func territoryOwnership(board: [[PointState]], removedStones: Set<[Int]>) -> [[StoneColor?]]? {
        guard let source, let width = board.first?.count, width > 0,
              board.allSatisfy({ $0.count == width }) else { return nil }

        let stones = board.map { row in
            row.map { point -> Int in
                switch point {
                case .empty: return 0
                case .hasStone(.black): return 1
                case .hasStone(.white): return 2
                }
            }
        }
        let dead = board.enumerated().map { row, points in
            points.enumerated().map { column, point in
                point != .empty && removedStones.contains([row, column])
            }
        }

        return autoreleasepool {
            guard let context = JSContext() else { return nil }
            context.evaluateScript(source)
            guard context.exception == nil else { return nil }
            let function = context.evaluateScript("""
                (function(stones, markedDead) {
                    return territoryScoring(stones, markedDead).map(function(row) {
                        return row.map(function(point) { return point.isTerritoryFor; });
                    });
                })
                """)
            guard context.exception == nil,
                  let value = function?.call(withArguments: [stones, dead]),
                  context.exception == nil,
                  let rows = value.toArray() as? [[NSNumber]],
                  rows.count == board.count,
                  rows.allSatisfy({ $0.count == width }) else { return nil }

            var ownership = Array(repeating: Array<StoneColor?>(repeating: nil, count: width), count: board.count)
            for row in board.indices {
                for column in 0..<width {
                    let owner = rows[row][column].doubleValue
                    guard owner == 0 || owner == 1 || owner == 2 else { return nil }
                    // OGS removals can also mark an empty point as dame. It is
                    // not a dead stone for goscorer, and never earns a point or
                    // a territory square in Surround.
                    if board[row][column] == .empty && removedStones.contains([row, column]) { continue }
                    if owner == 1 { ownership[row][column] = .black }
                    if owner == 2 { ownership[row][column] = .white }
                }
            }
            return ownership
        }
    }
}
