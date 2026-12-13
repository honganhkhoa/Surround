// Frozen territory ownership fixtures for the native scorer adapter.
// Oracle: ogs/submodules/goban/src/third_party/goscorer/goscorer.mjs
// Oracle SHA-256: 68ed0f29de29b16cac856195282ed492426a9678dd45f8f2ad175a2cfb898d48
// That file is lightvector/goscorer v1.0.0 (MIT) plus Goban's commit cbd803a6, a bounds check for boards such as 3×1.
// Generated with Node from that local reference, not from the implementation under test.
// Rows are top-to-bottom; coordinates are zero-based [row, column].
// '.' means no territory, 'X' Black territory, and 'O' White territory.
// This file contains board positions only, with no account or message data.

struct TerritoryScoringFixture {
    let name: String
    let stones: [String]
    let removed: Set<[Int]>
    let territory: [String]
}

enum TerritoryScoringFixtures {
    static let all: [TerritoryScoringFixture] = [
        // Recorded finished 9×9 board and accepted removal set. F6 is unscorable. Restore this fixture after the next fixture to test restoration.
        TerritoryScoringFixture(
            name: "game22735Original",
            stones: [
                "..XOXXXX.",
                ".OOOOOOXX",
                "O.OXOXXX.",
                ".XOXX.XXX",
                ".XO.XXOOO",
                ".XOOOOOO.",
                ".XO.O.OXX",
                ".OOOXOX.O",
                "...X...X."
            ],
            removed: [[0, 2], [3, 1], [4, 1], [5, 1], [6, 1], [6, 7], [6, 8], [7, 4], [7, 6], [8, 3], [8, 7]],
            territory: [
                "OOO.....X",
                "O........",
                ".O......X",
                "OO.......",
                "OO.......",
                "OO......O",
                "OO.O.O.OO",
                "O...O.OO.",
                "OOOOOOOOO"
            ]
        ),
        // Same recorded board after reviving the connected group through H1; only C9 stays removed. Both F6 and F3 are unscorable.
        TerritoryScoringFixture(
            name: "game22735H1Revived",
            stones: [
                "..XOXXXX.",
                ".OOOOOOXX",
                "O.OXOXXX.",
                ".XOXX.XXX",
                ".XO.XXOOO",
                ".XOOOOOO.",
                ".XO.O.OXX",
                ".OOOXOX.O",
                "...X...X."
            ],
            removed: [[0, 2]],
            territory: [
                "OOO.....X",
                "O........",
                "........X",
                ".........",
                ".........",
                ".........",
                "...O.....",
                ".........",
                "........."
            ]
        ),
        // Independent one-eye mutual-life shape, also used by Goban ScoreEstimator.test.ts test “don’t score territory in seki (japanese)”. The private eyes score no Japanese territory.
        TerritoryScoringFixture(
            name: "mutualOneEyeSeki",
            stones: [
                ".XO.",
                "XX.O"
            ],
            removed: [],
            territory: [
                "....",
                "...."
            ]
        ),
        // Reduced synthetic shape derived from the recorded position. At [1,3], isFalseEye is true but isUnscorableFalseEye is false and White scores the point. All present groups have liberties.
        TerritoryScoringFixture(
            name: "falseEyeThatStillScores",
            stones: [
                "OOOOOO.",
                "O.O.OXX",
                "OOXOX.O",
                ".X...O."
            ],
            removed: [],
            territory: [
                ".......",
                ".O.O...",
                ".......",
                "......O"
            ]
        ),
        // Changing only [3,5] from White to Black changes the global eye relationships: [1,3] becomes an unscorable false eye. A local diagonal-only rule cannot distinguish this pair.
        TerritoryScoringFixture(
            name: "unscorableFalseEye",
            stones: [
                "OOOOOO.",
                "O.O.OXX",
                "OOXOX.O",
                ".X...X."
            ],
            removed: [],
            territory: [
                ".......",
                ".......",
                ".......",
                "......."
            ]
        ),
        // Two living groups: Black has a corner eye and an interior eye; White has two corner eyes and a bottom-edge eye. No dead stones or seki.
        TerritoryScoringFixture(
            name: "livingGroupsWithCornerAndEdgeEyes",
            stones: [
                ".XXXX",
                "XX.XX",
                "XXXXX",
                "OOOOO",
                ".O.O."
            ],
            removed: [],
            territory: [
                "X....",
                "..X..",
                ".....",
                ".....",
                "O.O.O"
            ]
        ),
        // Existing native wide-board accounting shape: five points each, with neutral space between.
        TerritoryScoringFixture(
            name: "wideRectangle",
            stones: [
                ".X...O.",
                ".X...O.",
                ".X...O.",
                ".X...O.",
                ".X...O."
            ],
            removed: [],
            territory: [
                "X.....O",
                "X.....O",
                "X.....O",
                "X.....O",
                "X.....O"
            ]
        ),
        // Transpose of the wide rectangle, preserving ownership under row/column conversion.
        TerritoryScoringFixture(
            name: "tallRectangle",
            stones: [
                ".....",
                "XXXXX",
                ".....",
                ".....",
                ".....",
                "OOOOO",
                "....."
            ],
            removed: [],
            territory: [
                "XXXXX",
                ".....",
                ".....",
                ".....",
                ".....",
                ".....",
                "OOOOO"
            ]
        ),
        // 1×9 dimensions accepted by the live game UI. Exact oracle ownership, without asserting conventional life-and-death semantics for this degenerate board.
        TerritoryScoringFixture(
            name: "oneColumn",
            stones: [
                ".",
                ".",
                "X",
                ".",
                ".",
                ".",
                "O",
                ".",
                "."
            ],
            removed: [],
            territory: [
                ".",
                ".",
                ".",
                ".",
                ".",
                ".",
                ".",
                ".",
                "."
            ]
        ),
        // 9×1 transpose of oneColumn; exercises the other dimension without indexing beyond the board.
        TerritoryScoringFixture(
            name: "oneRow",
            stones: [
                "..X...O.."
            ],
            removed: [],
            territory: [
                "........."
            ]
        ),
        // Empty 1×9 input has no owned territory.
        TerritoryScoringFixture(
            name: "emptyOneColumn",
            stones: [
                ".",
                ".",
                ".",
                ".",
                ".",
                ".",
                ".",
                ".",
                "."
            ],
            removed: [],
            territory: [
                ".",
                ".",
                ".",
                ".",
                ".",
                ".",
                ".",
                ".",
                "."
            ]
        ),
        // Existing native settled one-colour example: Black’s two eyes remain territory.
        TerritoryScoringFixture(
            name: "oneColourWithTwoEyes",
            stones: [
                "X.X",
                "XXX",
                "X.X"
            ],
            removed: [],
            territory: [
                ".X.",
                "...",
                ".X."
            ]
        ),
        // Native accounting control: Black 10 territory and White 5. Its area ownership is XXXOO on every row, so area accounting must remain separate.
        TerritoryScoringFixture(
            name: "simpleAccountingRegions",
            stones: [
                "..XO.",
                "..XO.",
                "..XO.",
                "..XO.",
                "..XO."
            ],
            removed: [],
            territory: [
                "XX..O",
                "XX..O",
                "XX..O",
                "XX..O",
                "XX..O"
            ]
        ),
        // A removal mark on an empty point changes nothing: [0,0] counts as it does in the fixture above.
        TerritoryScoringFixture(
            name: "removalMarkOnAnEmptyPoint",
            stones: [
                "..XO.",
                "..XO.",
                "..XO.",
                "..XO.",
                "..XO."
            ],
            removed: [[0, 0]],
            territory: [
                "XX..O",
                "XX..O",
                "XX..O",
                "XX..O",
                "XX..O"
            ]
        ),
        // Recorded finished 9×9 board and accepted removal set: every empty point of Black's area and one of White's (H5) carried a removal mark. The server's final score counted them all, Black 36 and White 27; this map is its scoring positions, and the oracle's.
        TerritoryScoringFixture(
            name: "game22750MarkedEmptyPoints",
            stones: [
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO..."
            ],
            removed: [
                [0, 0], [0, 1], [0, 2], [0, 3], [1, 0], [1, 1], [1, 2], [1, 3], [2, 0], [2, 1], [2, 2], [2, 3],
                [3, 0], [3, 1], [3, 2], [3, 3], [4, 0], [4, 1], [4, 2], [4, 3], [5, 0], [5, 1], [5, 2], [5, 3],
                [6, 0], [6, 1], [6, 2], [6, 3], [7, 0], [7, 1], [7, 2], [7, 3], [8, 0], [8, 1], [8, 2], [8, 3],
                [4, 7]
            ],
            territory: [
                "XXXX..OOO",
                "XXXX..OOO",
                "XXXX..OOO",
                "XXXX..OOO",
                "XXXX..OOO",
                "XXXX..OOO",
                "XXXX..OOO",
                "XXXX..OOO",
                "XXXX..OOO"
            ]
        ),
    ]
}

// Frozen area ownership fixtures for the app's own area-rules path (Chinese, AGA, New Zealand, Ing).
// Oracle: goscorer.areaScoring in the same file, read as OGS's GobanEngine.computeScore reads it:
// a point that comes back as a colour is a stone of that colour or a point of its territory.
// Generated with Node from that local reference, not from the implementation under test.
// 'X' means Black's area and 'O' White's, their living stones included; '.' means nobody's.

struct AreaScoringFixture {
    let name: String
    let stones: [String]
    let removed: Set<[Int]>
    let area: [String]
}

enum AreaScoringFixtures {
    static let all: [AreaScoringFixture] = [
        // Recorded finished 9×9 Chinese-rules game with the board and accepted removal set of game 22750 above: every empty point of Black's area and one of White's (H5) carried a removal mark. The server's final score counted them all, Black 9 stones and 36 points, White 9 and 27; this map is its scoring positions, and the oracle's.
        AreaScoringFixture(
            name: "game22751MarkedEmptyPoints",
            stones: [
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO...",
                "....XO..."
            ],
            removed: [
                [0, 0], [0, 1], [0, 2], [0, 3], [1, 0], [1, 1], [1, 2], [1, 3], [2, 0], [2, 1], [2, 2], [2, 3],
                [3, 0], [3, 1], [3, 2], [3, 3], [4, 0], [4, 1], [4, 2], [4, 3], [5, 0], [5, 1], [5, 2], [5, 3],
                [6, 0], [6, 1], [6, 2], [6, 3], [7, 0], [7, 1], [7, 2], [7, 3], [8, 0], [8, 1], [8, 2], [8, 3],
                [4, 7]
            ],
            area: [
                "XXXXXOOOO",
                "XXXXXOOOO",
                "XXXXXOOOO",
                "XXXXXOOOO",
                "XXXXXOOOO",
                "XXXXXOOOO",
                "XXXXXOOOO",
                "XXXXXOOOO",
                "XXXXXOOOO"
            ]
        ),
        // A removal mark between the two colours divides nothing. The three empty points are one region that touches both colours, so they are nobody's with the mark at [1,2] as without it; the points beside the mark do not become Black's and White's.
        AreaScoringFixture(
            name: "markBetweenTheColours",
            stones: [
                "XXXOO",
                "X...O",
                "XXXOO"
            ],
            removed: [[1, 2]],
            area: [
                "XXXOO",
                "X...O",
                "XXXOO"
            ]
        ),
        // Removal marks on empty points beside a dead stone. Only the mark on White's stone at [1,1] matters: the stone's point and the fourteen empty points around it are Black's, the marked ones at [0,0], [1,0] and [1,2] among them.
        AreaScoringFixture(
            name: "marksBesideADeadStone",
            stones: [
                "...XO",
                ".O.XO",
                "...XO",
                "...XO",
                "...XO"
            ],
            removed: [[1, 1], [0, 0], [1, 0], [1, 2]],
            area: [
                "XXXXO",
                "XXXXO",
                "XXXXO",
                "XXXXO",
                "XXXXO"
            ]
        ),
    ]
}
