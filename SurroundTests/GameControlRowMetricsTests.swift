import SwiftUI
import XCTest

final class GameControlRowMetricsTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")
    /// The showing chip's fixed captions, which every phase reserves.
    private let chipCaptions = ["Variation", "Estimate"]

    func testMacActionFacesKeepFullTargetsAndReserveEveryLabel() {
        let labels = ["Pass", "Submit move", "Rematch", "Next (999+)", "Reconnecting…"]
        let mac = GameControlRowMetrics(dynamicTypeSize: .large, localizedLabels: labels,
                                        localizedChipCaptions: chipCaptions, usesMacLayout: true)
        let mobile = GameControlRowMetrics(dynamicTypeSize: .large, localizedLabels: labels,
                                           localizedChipCaptions: chipCaptions)
        XCTAssertEqual(mac.font.pointSize, 14)
        XCTAssertEqual(mac.faceHeight, 36)
        XCTAssertEqual(mac.moreButtonDiameter, 44)
        XCTAssertEqual(mac.horizontalSize.height, 44)
        XCTAssertEqual(mobile.font.pointSize, 17)
        XCTAssertEqual(mobile.faceHeight, mobile.moreButtonDiameter)
        XCTAssertLessThan(mac.horizontalSize.width, mobile.horizontalSize.width)
        for label in labels {
            let width = (label as NSString).size(withAttributes: [.font: mac.font]).width + 28
            XCTAssertEqual(mac.rowSize(proposedWidth: nil, mainActionWidth: width,
                                       wrapsMainAction: false), mac.horizontalSize, label)
        }
    }

    func testMacActionFacesGrowWithLargerText() {
        let metrics = GameControlRowMetrics(dynamicTypeSize: .accessibility5, locale: locale, usesMacLayout: true)
        XCTAssertGreaterThanOrEqual(metrics.faceHeight, ceil(metrics.font.lineHeight) + 12)
        XCTAssertGreaterThanOrEqual(metrics.moreButtonDiameter, metrics.faceHeight)
        XCTAssertEqual(metrics.horizontalSize.height, metrics.moreButtonDiameter)
    }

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

    /// A "Move 388" chip is wider than the captions every phase reserves in
    /// English and four other languages. In a row that is not wrapped it
    /// steps down to fit the phase's slot, as it does elsewhere, instead of
    /// widening the row and taking the name's room.
    @MainActor
    func testARowChipStepsDownInsteadOfWideningTheRow() {
        for size: DynamicTypeSize in [.large, .accessibility3] {
            let metrics = GameControlRowMetrics(dynamicTypeSize: size, locale: locale)
            let caption = ("Move 388" as NSString).size(withAttributes: [.font: metrics.font]).width
            if size == .large {
                XCTAssertGreaterThan(ceil(caption) + metrics.chipChromeWidth, metrics.mainActionReservation,
                                     "The chip at its widest is wider than the slot")
            }
            let chip = GameShowingChipLabel(showing: .chatMove(388), metrics: metrics, font: metrics.font,
                                            fillsWidth: false, glyphOnly: false, foreground: .primary)
            // The row reads its main action's width with no width proposed
            // (`GameActionControlsLayout`), as `fixedSize` proposes it.
            let natural = Self.size(of: chip.fixedSize(horizontal: true, vertical: false),
                                    proposing: CGSize(width: 1000, height: metrics.moreButtonDiameter)).width
            XCTAssertLessThanOrEqual(natural, metrics.mainActionReservation + 0.5, "\(size)")
            let rowWidth = metrics.rowSize(proposedWidth: 1000, mainActionWidth: natural,
                                           wrapsMainAction: false).width
            XCTAssertEqual(rowWidth, metrics.horizontalSize.width, accuracy: 0.5,
                           "\(size): the row keeps the phase's width with the chip in it")
            let placed = Self.size(of: chip, proposing: CGSize(width: metrics.mainActionReservation,
                                                                height: metrics.moreButtonDiameter))
            XCTAssertLessThanOrEqual(placed.width, metrics.mainActionReservation + 0.5, "\(size)")
        }
    }

    /// Where no caption fits, the chip shows a glyph beside its close mark.
    /// At the largest text sizes the glyph at the caption's size is wider
    /// than the narrowest side column (103 pt) and than Duo Closed
    /// landscape's 74 pt pill, so it shrinks into the width it is given.
    @MainActor
    func testTheChipsGlyphFitsTheNarrowestColumnAtTheLargestTextSizes() {
        for size: DynamicTypeSize in [.large, .accessibility3, .accessibility5] {
            let metrics = GameControlRowMetrics(dynamicTypeSize: size, locale: locale)
            for showing: GameBoardShowing in [.chatVariation, .chatMove(388), .estimate] {
                for (width, glyphOnly) in [(CGFloat(103), false), (74, true)] {
                    let chip = GameShowingChipLabel(showing: showing, metrics: metrics, font: metrics.columnFont,
                                                    fillsWidth: false, glyphOnly: glyphOnly, foreground: .primary)
                    let fitted = Self.size(of: chip, proposing: CGSize(width: width, height: metrics.moreButtonDiameter))
                    XCTAssertLessThanOrEqual(fitted.width, width + 0.5,
                                             "\(size) \(showing) in \(width) pt: \(fitted.width)")
                }
            }
        }
    }

    /// The Analyze chip steps down (its glyph, then its text size) where the
    /// bar is short. Its narrowest step must hold a three-digit lead and every
    /// language's word for "Even" beside Previous and Next on the narrowest
    /// bar, at the largest text size, so that no step needs to cut the text.
    @MainActor
    func testTheAnalyzeChipNeverCutsItsLeadOnTheNarrowestBar() throws {
        #if targetEnvironment(macCatalyst)
        // Include Catalyst's native button margins in the 250 pt panel.
        typealias Bar = AnalyzeControlBarMetrics
        let budget = MacGamePanels(chat: true, analysis: true).leading
        #else
        let budget = AnalyzeControlBarMetrics.narrowestEstimateChipWidth
        XCTAssertEqual(budget, 136)
        #endif
        var cases: [(StoneColor?, String)] = [(.white, "+123.5"), (.black, "+368.5"), (nil, "Even")]
        for language in ["de", "es", "fr", "id", "ja", "ko", "ms", "pt-BR", "pt-PT", "th", "vi", "zh-Hans", "zh-Hant"] {
            cases.append((nil, try Self.catalogValue("Even", language)))
        }
        for size: DynamicTypeSize in [.large, .accessibility1, .accessibility5] {
            for (leader, text) in cases {
                let chip = AnalyzeEstimateChipLabel(leader: leader, text: Text(verbatim: text), step: .smallest)
                    .dynamicTypeSize(size)
                    .fixedSize()
                #if targetEnvironment(macCatalyst)
                let bar = HStack(spacing: Bar.controlSpacing) {
                    chip
                    Spacer(minLength: Bar.spacerMinimum)
                    ForEach(["chevron.left", "chevron.right"], id: \.self) { icon in
                        Button {} label: {
                            Image(systemName: icon).frame(width: Bar.labelSize, height: Bar.labelSize)
                        }
                    }
                }
                .controlSize(.small)
                .padding(.horizontal, Bar.padding)
                .fixedSize()
                let width = Self.size(of: bar, proposing: CGSize(width: 1000, height: 100)).width
                #else
                let width = Self.size(of: chip, proposing: CGSize(width: 1000, height: 100)).width
                #endif
                XCTAssertLessThanOrEqual(width, budget, "\(size) '\(text)': \(width)")
            }
        }
    }

    /// VoiceOver reads the Analyze chip's state after its name, while the
    /// estimate is on its way too.
    func testTheAnalyzeChipsValueSaysWhatItShows() {
        XCTAssertEqual(AnalyzeChipEstimate.estimating.accessibilityValue, "Calculating score…")
        XCTAssertEqual(AnalyzeChipEstimate.difference(2.5).accessibilityValue, "White by 2.5")
        XCTAssertEqual(AnalyzeChipEstimate.difference(-12.5).accessibilityValue, "Black by 12.5")
        XCTAssertEqual(AnalyzeChipEstimate.difference(0).accessibilityValue, "Even")
    }

    /// The size SwiftUI gives `view` for `proposal`.
    @MainActor
    private static func size<V: View>(of view: V, proposing proposal: CGSize) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: proposal)
    }

    /// A translation from the app's catalog: unit tests run without the
    /// app's localization bundle.
    private static func catalogValue(_ key: String, _ language: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Surround/Localizable.xcstrings")
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try XCTUnwrap(catalog["strings"] as? [String: Any])
        let entry = try XCTUnwrap(strings[key] as? [String: Any])
        let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any])
        let localization = try XCTUnwrap(localizations[language] as? [String: Any], "\(key) in \(language)")
        let unit = try XCTUnwrap(localization["stringUnit"] as? [String: Any])
        return try XCTUnwrap(unit["value"] as? String)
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
        // Includes no action, Pass, Next, and an action wider than the
        // labels the phase reserves.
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
        #if targetEnvironment(macCatalyst)
        // The Mac's preferred font can be identical across these categories.
        for (metrics, category) in [(regular, UIContentSizeCategory.large), (large, .accessibilityExtraLarge)] {
            let font = UIFont.preferredFont(forTextStyle: .subheadline,
                compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
            XCTAssertEqual(metrics.twoLineStatusHeight, ceil(2 * font.lineHeight + 8))
        }
        #else
        XCTAssertGreaterThan(large.twoLineStatusHeight, regular.twoLineStatusHeight)
        #endif
        XCTAssertEqual(large.twoLineStatusHeight, scoring.twoLineStatusHeight)
        XCTAssertEqual(large.twoLineStatusHeight, longLabels.twoLineStatusHeight)
    }
}
