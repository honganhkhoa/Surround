import SwiftUI
import XCTest

final class GameControlRowMetricsTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")
    /// The showing chip's fixed captions, which every phase reserves.
    private let chipCaptions = ["Variation", "Estimate"]

    func testPlayingAndFinishedReserveOnlyPlayingLabels() {
        let expected = GameControlRowMetrics(
            dynamicTypeSize: .large, locale: locale,
            localizedLabels: ["Pass", "Submit move", "Rematch", "Next (999+)"],
            localizedChipCaptions: chipCaptions
        )
        for phase: OGSGamePhase? in [.play, .finished, nil] {
            let metrics = GameControlRowMetrics(dynamicTypeSize: .large,
                                                locale: locale, phase: phase)
            XCTAssertEqual(metrics.horizontalSize, expected.horizontalSize)
            XCTAssertEqual(metrics.columnHeight(at: 104), expected.columnHeight(at: 104))
            XCTAssertEqual(metrics.rowHeight(at: 210), expected.rowHeight(at: 210))
        }
    }

    func testScoringDoesNotReservePlayOrRematchLabels() {
        // The logic-test target has no app localization catalog, so Accept uses
        // its source key here rather than the catalog's short English translation.
        let expected = GameControlRowMetrics(
            dynamicTypeSize: .accessibility3, locale: locale,
            localizedLabels: ["Accept removed stones"],
            localizedChipCaptions: chipCaptions
        )
        let scoring = GameControlRowMetrics(dynamicTypeSize: .accessibility3,
                                            locale: locale, phase: .stoneRemoval)
        XCTAssertEqual(scoring.horizontalSize, expected.horizontalSize)
        XCTAssertEqual(scoring.columnHeight(at: 104), expected.columnHeight(at: 104))
        XCTAssertEqual(scoring.fitsColumn(at: 104), expected.fitsColumn(at: 104))
    }

    /// Where the main action reads "Reconnecting…" while the connection is
    /// down (no title slot, no clock in play), the row reserves that label
    /// too, so the pill doesn't grow when it relabels. Every other row keeps
    /// its phase's reservation, so its pill doesn't change.
    func testReconnectingIsReservedOnlyWhereTheActionRelabels() {
        let cases: [(OGSGamePhase, [String])] = [
            (.stoneRemoval, ["Accept removed stones"]),
            (.finished, ["Pass", "Submit move", "Rematch", "Next (999+)"]),
        ]
        for (phase, labels) in cases {
            for size: DynamicTypeSize in [.large, .accessibility3] {
                let plain = GameControlRowMetrics(dynamicTypeSize: size, locale: locale, phase: phase)
                let expectedPlain = GameControlRowMetrics(dynamicTypeSize: size, locale: locale, localizedLabels: labels,
                                                          localizedChipCaptions: chipCaptions)
                XCTAssertEqual(plain.horizontalSize, expectedPlain.horizontalSize, "\(phase) \(size)")
                XCTAssertEqual(plain.rowHeight(at: 160), expectedPlain.rowHeight(at: 160), "\(phase) \(size)")

                let relabelling = GameControlRowMetrics(dynamicTypeSize: size, locale: locale, phase: phase,
                                                        relabelsOffline: true)
                let expected = GameControlRowMetrics(dynamicTypeSize: size, locale: locale,
                                                     localizedLabels: labels + ["Reconnecting…", "Connecting…"],
                                                     localizedChipCaptions: chipCaptions)
                XCTAssertEqual(relabelling.horizontalSize, expected.horizontalSize, "\(phase) \(size)")
                XCTAssertEqual(relabelling.rowHeight(at: 160), expected.rowHeight(at: 160), "\(phase) \(size)")
                XCTAssertEqual(relabelling.columnRowHeight(width: 126), expected.columnRowHeight(width: 126),
                               "\(phase) \(size)")
            }
        }
        // A label narrower than "Reconnecting…" widens only the relabelling row.
        let short = GameControlRowMetrics(dynamicTypeSize: .large, locale: locale, localizedLabels: ["Pass"])
        let shortRelabelling = GameControlRowMetrics(dynamicTypeSize: .large, locale: locale,
                                                     localizedLabels: ["Pass"], relabelsOffline: true)
        XCTAssertGreaterThan(shortRelabelling.horizontalSize.width, short.horizontalSize.width)
    }

    /// The chip that stands in the main action's place while the board shows
    /// a chat variation or an estimate shares the pill's slot: its two fixed
    /// captions are reserved with the phase's labels, so the row keeps its
    /// width when the chip comes and goes.
    func testChipCaptionsShareThePillsSlot() {
        for size: DynamicTypeSize in [.large, .accessibility3] {
            let short = GameControlRowMetrics(dynamicTypeSize: size, locale: locale, localizedLabels: ["Pass"])
            let withChip = GameControlRowMetrics(dynamicTypeSize: size, locale: locale,
                                                 localizedLabels: ["Pass"], localizedChipCaptions: chipCaptions)
            let captionWidth = chipCaptions.map {
                ($0 as NSString).size(withAttributes: [.font: withChip.font]).width
            }.max() ?? 0
            XCTAssertEqual(withChip.horizontalSize.width,
                           ceil(captionWidth) + withChip.chipChromeWidth
                               + GameControlRowMetrics.spacing + withChip.moreButtonDiameter,
                           "\(size): a short label leaves the slot to the chip")
            XCTAssertGreaterThan(withChip.horizontalSize.width, short.horizontalSize.width, "\(size)")
            XCTAssertEqual(withChip.horizontalSize.height, short.horizontalSize.height,
                           "\(size): the chip is as tall as the pill")
            XCTAssertLessThan(withChip.chipMarkDiameter, withChip.moreButtonDiameter, "\(size)")

            // A label wider than the chip keeps its own reservation.
            let long = ["Confirm all stones selected for removal"]
            XCTAssertEqual(
                GameControlRowMetrics(dynamicTypeSize: size, locale: locale, localizedLabels: long,
                                      localizedChipCaptions: chipCaptions).horizontalSize,
                GameControlRowMetrics(dynamicTypeSize: size, locale: locale, localizedLabels: long).horizontalSize,
                "\(size)")
        }
        // The scoring phase has one short label, so its slot is the chip's.
        let scoring = GameControlRowMetrics(dynamicTypeSize: .large, locale: locale,
                                            localizedLabels: ["Accept"], localizedChipCaptions: chipCaptions)
        let accept = GameControlRowMetrics(dynamicTypeSize: .large, locale: locale, localizedLabels: ["Accept"])
        XCTAssertGreaterThan(scoring.horizontalSize.width, accept.horizontalSize.width)
    }

    func testNameBorrowsOnlyUnusedReservationBeforeActionShrinks() {
        let metrics = GameControlRowMetrics(dynamicTypeSize: .large, locale: locale)
        let actionWidth: CGFloat = 64
        let minimum = actionWidth + GameControlRowMetrics.spacing + GameControlRowMetrics.moreDiameter
        let reservation = metrics.horizontalSize.width
        XCTAssertGreaterThan(reservation, minimum + 12)

        XCTAssertEqual(metrics.rowSize(proposedWidth: nil, mainActionWidth: actionWidth,
                                       wrapsMainAction: false).width, reservation)
        XCTAssertEqual(metrics.rowSize(proposedWidth: reservation - 12, mainActionWidth: actionWidth,
                                       wrapsMainAction: false).width, reservation - 12)
        XCTAssertEqual(metrics.rowSize(proposedWidth: 0, mainActionWidth: actionWidth,
                                       wrapsMainAction: false).width, minimum)
        XCTAssertEqual(metrics.rowSize(proposedWidth: reservation + 100, mainActionWidth: actionWidth,
                                       wrapsMainAction: false).width, reservation)
    }

    func testOnlyMoreCanYieldTheEntireUnusedMainActionSlot() {
        let metrics = GameControlRowMetrics(dynamicTypeSize: .large, locale: locale)
        XCTAssertEqual(metrics.rowSize(proposedWidth: 0, mainActionWidth: 0,
                                       wrapsMainAction: false).width,
                       GameControlRowMetrics.moreDiameter)
        XCTAssertEqual(metrics.rowSize(proposedWidth: nil, mainActionWidth: 0,
                                       wrapsMainAction: false), metrics.horizontalSize)
    }

    func testCurrentActionNeverChangesReservedRowHeight() {
        let metrics = GameControlRowMetrics(dynamicTypeSize: .accessibility3,
                                            locale: locale, phase: .play)
        let reserved = metrics.horizontalSize
        // Includes no action, Pass, Next, and a "Move 388" chip, which is wider
        // than the captions the phase reserves.
        for currentWidth: CGFloat in [0, 64, 120, reserved.width + 60] {
            let row = metrics.rowSize(proposedWidth: 300, mainActionWidth: currentWidth,
                                      wrapsMainAction: false)
            XCTAssertEqual(row.height, reserved.height)
            if currentWidth > 0 {
                XCTAssertGreaterThanOrEqual(row.width,
                    currentWidth + GameControlRowMetrics.spacing + GameControlRowMetrics.moreDiameter)
            }
            XCTAssertEqual(metrics.horizontalSize, reserved,
                           "The current action must not change the board's phase budget")
        }
    }

    func testLastResortWrappingKeepsPhaseHeightAcrossActionChanges() {
        let metrics = GameControlRowMetrics(dynamicTypeSize: .accessibility5,
                                            locale: locale, phase: .stoneRemoval)
        let width: CGFloat = 359
        for currentWidth: CGFloat in [0, 64, 200, 500] {
            let row = metrics.rowSize(proposedWidth: width, mainActionWidth: currentWidth,
                                      wrapsMainAction: true)
            XCTAssertEqual(row.width, width)
            XCTAssertEqual(row.height, metrics.rowHeight(at: width))
        }
    }

    func testUnboundedLayoutProposalStillReturnsFiniteSize() {
        let metrics = GameControlRowMetrics(dynamicTypeSize: .accessibility5,
                                            locale: locale)
        for wraps in [false, true] {
            for currentWidth: CGFloat in [64, .infinity, .nan] {
                let size = metrics.rowSize(proposedWidth: .infinity, mainActionWidth: currentWidth,
                                           wrapsMainAction: wraps)
                XCTAssertTrue(size.width.isFinite)
                XCTAssertTrue(size.height.isFinite)
            }
        }
    }

    func testTwoLineStatusBudgetScalesWithoutDependingOnPhaseOrActionLabels() {
        let regular = GameControlRowMetrics(dynamicTypeSize: .large, locale: locale)
        let large = GameControlRowMetrics(dynamicTypeSize: .accessibility3, locale: locale)
        let scoring = GameControlRowMetrics(dynamicTypeSize: .accessibility3, locale: locale,
                                             phase: .stoneRemoval)
        let longLabels = GameControlRowMetrics(dynamicTypeSize: .accessibility3, locale: locale,
                                               localizedLabels: [String(repeating: "Long action ", count: 12)])
        XCTAssertGreaterThan(large.twoLineStatusHeight, regular.twoLineStatusHeight)
        XCTAssertEqual(large.twoLineStatusHeight, scoring.twoLineStatusHeight)
        XCTAssertEqual(large.twoLineStatusHeight, longLabels.twoLineStatusHeight)
    }
}
