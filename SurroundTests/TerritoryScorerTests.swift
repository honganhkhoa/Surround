import XCTest

final class TerritoryScorerTests: XCTestCase {
    func testBundledScorerMatchesFrozenOGSOwnership() throws {
        for fixture in TerritoryScoringFixtures.all {
            let ownership = try XCTUnwrap(TerritoryScorer.bundled.territoryOwnership(
                board: board(fixture.stones), removedStones: fixture.removed
            ), fixture.name)
            XCTAssertEqual(rows(ownership), fixture.territory, fixture.name)
        }
    }

    func testMissingInvalidOrFailingScriptDoesNotReturnEnclosureApproximation() {
        // This point would be awarded by the old enclosing-color calculation.
        let stones = board(["XXX", "X.X", "XXX"])
        for source in [nil, "", "throw new Error('unavailable');",
                       "function territoryScoring() { throw new Error('failed'); }",
                       "function territoryScoring() { return [[{isTerritoryFor: 9}]]; }"] as [String?] {
            XCTAssertNil(TerritoryScorer(source: source).territoryOwnership(board: stones, removedStones: []))
        }
    }

    func testRejectsMalformedBoardWithoutCallingJavaScript() {
        XCTAssertNil(TerritoryScorer.bundled.territoryOwnership(board: [], removedStones: []))
        XCTAssertNil(TerritoryScorer.bundled.territoryOwnership(board: [[]], removedStones: []))
        XCTAssertNil(TerritoryScorer.bundled.territoryOwnership(board: [[.empty], []], removedStones: []))
    }

    func testConcurrentGamesDoNotShareJavaScriptState() {
        let fixtures = Array(TerritoryScoringFixtures.all.prefix(6))
        let lock = NSLock()
        var failures = [String]()
        DispatchQueue.concurrentPerform(iterations: 12) { index in
            let fixture = fixtures[index % fixtures.count]
            let result = TerritoryScorer.bundled.territoryOwnership(
                board: board(fixture.stones), removedStones: fixture.removed
            )
            if result.map(rows) != fixture.territory {
                lock.withLock { failures.append(fixture.name) }
            }
        }
        XCTAssertEqual(failures, [])
    }

    private func board(_ rows: [String]) -> [[PointState]] {
        rows.map { $0.map { $0 == "X" ? .hasStone(.black) : $0 == "O" ? .hasStone(.white) : .empty } }
    }

    private func rows(_ ownership: [[StoneColor?]]) -> [String] {
        ownership.map { String($0.map { $0 == .black ? Character("X") : $0 == .white ? Character("O") : Character(".") }) }
    }
}
