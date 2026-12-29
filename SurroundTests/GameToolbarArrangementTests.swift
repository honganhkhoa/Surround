import XCTest

/// The choice of arrangement matches the inline branches it replaced
/// (notices build item 4): GameDetailView.swift:453-459, 1152 and 1503-1588 at
/// de44c66. The slot leads the modes in every arrangement.
final class GameToolbarArrangementTests: XCTestCase {
    private struct Inputs {
        var isVerticalToolbar, compact, landscape, isCatalyst: Bool
        var compactLandscape: Bool { compact && landscape }   // as GameDetailView derives it
    }

    private let allInputs: [Inputs] = (0..<16).map { b in
        Inputs(isVerticalToolbar: b & 1 != 0, compact: b & 2 != 0, landscape: b & 4 != 0,
               isCatalyst: b & 8 != 0)
    }

    private func arrangement(_ i: Inputs) -> GameToolbarArrangement {
        GameToolbarArrangement(isVerticalToolbar: i.isVerticalToolbar, compact: i.compact,
                               compactLandscape: i.compactLandscape, isCatalyst: i.isCatalyst)
    }

    private func originalPlacesTop(_ i: Inputs) -> Bool {          // 453-459
        i.isCatalyst ? true : !i.isVerticalToolbar && (!i.compact || i.compactLandscape)
    }

    private func originalArrangement(_ i: Inputs) -> GameToolbarArrangement {   // 1507, 1552, 1569
        if i.isVerticalToolbar { return .vertical }
        if i.compact && !i.compactLandscape && !originalPlacesTop(i) { return .bottomBar }
        if i.compactLandscape { return .compactLandscape }
        return .wide
    }

    func testArrangementFollowsTheBranchesItReplaced() {
        for i in allInputs {
            XCTAssertEqual(arrangement(i), originalArrangement(i), "\(i)")
            XCTAssertEqual(GameToolbarArrangement.placesActiveGamesAtTop(
                isVerticalToolbar: i.isVerticalToolbar, compact: i.compact,
                compactLandscape: i.compactLandscape, isCatalyst: i.isCatalyst), originalPlacesTop(i), "\(i)")
            // usesBottomChatToolbar, 1152
            XCTAssertEqual(arrangement(i) == .bottomBar, i.compact && !i.compactLandscape
                           && !originalPlacesTop(i) && !i.isVerticalToolbar, "\(i)")
            // The wide branch's repeated placesActiveGamesAtTop (1580) always held.
            if originalArrangement(i) == .wide { XCTAssertTrue(originalPlacesTop(i), "\(i)") }
        }
    }

    func testEachArrangementPlacesTheSlotBeforeTheModes() {
        for i in allInputs {
            let expected: GameActiveGamesPlacement
            switch originalArrangement(i) {
            // A place for Closed and one for the wide poses, so a fold closes the popover.
            case .vertical: expected = i.compact ? .compactRail : .wideRail
            case .bottomBar: expected = .bottomBar
            case .compactLandscape: expected = .compactTopBar
            case .wide: expected = .wideTopBar
            }
            XCTAssertEqual(arrangement(i).activeGamesPlacement(compact: i.compact), expected, "\(i)")
        }
    }

    func testPlacementsMapToTheDrawnForms() {
        XCTAssertEqual([GameActiveGamesPlacement.compactRail, .wideRail, .bottomBar, .compactTopBar,
                        .wideTopBar].map(\.form), [.rail, .rail, .bottomBar, .topBar, .topBar])
    }
}
