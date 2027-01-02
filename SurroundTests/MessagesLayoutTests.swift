import SwiftUI
import XCTest

final class MessagesLayoutTests: XCTestCase {
    func testMacFriendsFillWholeColumnsInTheInbox() {
        XCTAssertEqual(MacFriendStrip.cellWidth(in: 0, minimum: 55), 55)
        XCTAssertEqual(MacFriendStrip.cellWidth(in: 280, minimum: 55), 60)
        for minimum in [CGFloat(55), 62, 72.5, 98] {
            for width in stride(from: CGFloat(258), through: 580, by: 0.5) {
                let cell = MacFriendStrip.cellWidth(in: width, minimum: minimum)
                let gap = MacFriendStrip.gap
                let columns = floor((width - gap) / (minimum + gap))
                XCTAssertGreaterThanOrEqual(cell, minimum)
                XCTAssertEqual(gap + columns * (cell + gap), width, accuracy: 0.01)
            }
        }
    }

    func testMacToolbarReservesRoomForPeerAndGameWhileResizing() {
        for width in stride(from: CGFloat(580), through: 1600, by: 1) {
            let panes = MessagesColumnLayout(size: CGSize(width: width, height: 600), mac: true)
            let detail = width - panes.inboxWidth - panes.gap
            let bar = MacMessageToolbar(paneWidth: detail)
            let nativeIcon: CGFloat = bar.showsGameChip ? 0 : 48
            XCTAssertLessThanOrEqual(bar.headingWidth + bar.actionWidth + nativeIcon + 52, detail)
            XCTAssertGreaterThanOrEqual(bar.headingWidth, bar.showsGameChip ? 320 : 120)
            if detail >= 530 { XCTAssertTrue(bar.showsGameChip) }
            XCTAssertEqual(bar.showsChallengeTitle, detail >= 422)
            XCTAssertEqual(bar.showsAvatar, detail >= 340)
            XCTAssertEqual(bar.challengeWidth, bar.showsChallengeTitle ? 116 : 34)
            XCTAssertEqual(bar.actionWidth, bar.challengeWidth + 8 + 34)
        }
    }

    func testPushedMacConversationReservesBackBeforeAddingTheChallengeTitle() {
        XCTAssertFalse(MacMessageToolbar(paneWidth: nil).showsChallengeTitle, "First layout before measurement")
        for activity in [false, true] {
            let clearance: CGFloat = activity ? 100 : 148
            for width in stride(from: CGFloat(300), through: 960, by: 1) {
                let bar = MacMessageToolbar(paneWidth: nil, pushedWidth: width, inActivity: activity)
                XCTAssertFalse(bar.showsGameChip)
                XCTAssertLessThanOrEqual(bar.headingWidth + bar.actionWidth + clearance, width)
                XCTAssertGreaterThanOrEqual(bar.headingWidth, 76)
                XCTAssertEqual(bar.showsChallengeTitle, width >= clearance + 322)
                XCTAssertEqual(bar.showsAvatar, width >= clearance + 240)
                XCTAssertEqual(bar.actionWidth, bar.showsChallengeTitle ? 158 : 76)
            }
        }
        let popover = MacMessageToolbar(paneWidth: nil, pushedWidth: 400, inActivity: true)
        XCTAssertTrue(popover.showsAvatar)
        XCTAssertEqual(popover.headingWidth, 224)
        XCTAssertFalse(popover.showsChallengeTitle)
    }

    func testMacSidebarAndInboxLeaveSpaceForTheConversation() {
        for width in [CGFloat(580), 581, 600, 601, 655, 680, 980, 1480] {
            let layout = MessagesColumnLayout(size: CGSize(width: width, height: 600), mac: true)
            XCTAssertTrue(layout.usesColumns)
            XCTAssertEqual(layout.inboxWidth, min(300, width - 301))
            XCTAssertGreaterThanOrEqual(width - layout.inboxWidth - layout.gap, 300)
        }
        let one = MessagesColumnLayout(size: CGSize(width: 579, height: 760), mac: true)
        XCTAssertFalse(one.usesColumns)
        XCTAssertEqual(one.inboxWidth, 579)
        XCTAssertEqual(one.gap, 0)
    }

    #if DEBUG
    func testSearchProbeRequiresBothOfflineMessagesAndExplicitOptIn() {
        typealias Contract = SurroundUITestContract
        let offline = [Contract.launchArgument, Contract.messagesContentLaunchArgument]
        let probe = Contract.messagesSearchProbeLaunchArgument
        XCTAssertTrue(Contract.probesMessagesSearch(in: offline + [probe]))
        XCTAssertFalse(Contract.probesMessagesSearch(in: offline))
        XCTAssertFalse(Contract.probesMessagesSearch(in: offline + [Contract.keyboardIdleProbeLaunchArgument]))
        XCTAssertFalse(Contract.probesMessagesSearch(in: [Contract.launchArgument, probe]))
        XCTAssertFalse(Contract.probesMessagesSearch(in: [Contract.messagesContentLaunchArgument, probe]))
    }
    #endif

    func testWidthBelowMessagesBreakpointUsesOnePane() {
        let layout = MessagesColumnLayout(size: CGSize(width: 659, height: 900))

        XCTAssertFalse(layout.usesColumns)
        XCTAssertEqual(layout.inboxWidth, 659)
        XCTAssertEqual(layout.gap, 0)
    }

    func testBreakpointAndDuoPortraitUse360PointInbox() {
        let widths: [CGFloat] = [660, 669]
        for width in widths {
            let layout = MessagesColumnLayout(size: CGSize(width: width, height: 900))

            XCTAssertTrue(layout.usesColumns, "Width \(width) must retain portrait columns")
            XCTAssertEqual(layout.inboxWidth, 360)
            XCTAssertEqual(layout.gap, 1)
        }
    }

    func testAuthoritativeCompactModeOverridesStaleExpandedWidth() {
        // A covered destination can retain its expanded bounds during closing.
        let layout = MessagesColumnLayout(size: CGSize(width: 669, height: 900), usesColumns: false)

        XCTAssertFalse(layout.usesColumns)
        XCTAssertEqual(layout.inboxWidth, 669)
        XCTAssertEqual(layout.gap, 0)
    }

    func testAuthoritativeColumnModeSurvivesToolbarReducedWidth() {
        // Native toolbar space can reduce the content width below the breakpoint.
        let layout = MessagesColumnLayout(size: CGSize(width: 585, height: 900), usesColumns: true)

        XCTAssertTrue(layout.usesColumns)
        XCTAssertEqual(layout.inboxWidth, 360)
        XCTAssertEqual(layout.gap, 1)
    }

    func testWideTabletKeepsInboxWidthWhileDetailUsesRemainingSpace() {
        let widths: [CGFloat] = [834, 1024, 1366]
        for width in widths {
            let layout = MessagesColumnLayout(size: CGSize(width: width, height: 1024))

            XCTAssertTrue(layout.usesColumns)
            XCTAssertEqual(layout.inboxWidth, 360)
            XCTAssertEqual(layout.gap, 1)
        }
    }

    func testBookUsesEqualPanesAtTheSystemVerticalDivision() {
        let size = CGSize(width: 1104, height: 720)
        let division = CGRect(x: 540, y: 0, width: 24, height: 720)
        let layout = MessagesColumnLayout(size: size, divisions: [division])

        XCTAssertTrue(layout.usesColumns)
        XCTAssertEqual(layout.inboxWidth, 540)
        XCTAssertEqual(layout.gap, 24)
        XCTAssertEqual(layout.inboxWidth, size.width - layout.inboxWidth - layout.gap)
        XCTAssertEqual(layout.inboxWidth, division.minX)
    }

    func testHorizontalPortraitDivisionKeepsColumnsWithoutAddingFoldGap() {
        let size = CGSize(width: 669, height: 1000)
        let division = CGRect(x: 0, y: 488, width: 669, height: 24)
        let flat = MessagesColumnLayout(size: size)
        let folded = MessagesColumnLayout(size: size, divisions: [division])

        XCTAssertEqual(folded, flat)
        XCTAssertTrue(folded.usesColumns)
        XCTAssertEqual(folded.inboxWidth, 360)
        XCTAssertEqual(folded.gap, 1, "The horizontal fold adds no center clearance to the columns")
    }

    func testNativeBookDivisionStaysAlignedWhenTrailingToolbarConsumesSpace() {
        // The observed 951-point native host reserves 84 points for its
        // trailing toolbar. The fold remains centered in the physical host.
        let size = CGSize(width: 867, height: 635)
        let division = CGRect(x: 455.5, y: 0, width: 40, height: 669)
        let layout = MessagesColumnLayout(size: size, divisions: [division])

        XCTAssertTrue(layout.usesColumns)
        XCTAssertEqual(layout.inboxWidth, 455.5)
        XCTAssertEqual(layout.gap, 40)
        XCTAssertEqual(size.width - layout.inboxWidth - layout.gap, 371.5)
    }

    func testHorizontalDivisionBelowBreakpointKeepsCompactLayout() {
        let size = CGSize(width: 600, height: 1000)
        let division = CGRect(x: 0, y: 488, width: 600, height: 24)
        let layout = MessagesColumnLayout(size: size, divisions: [division])

        XCTAssertFalse(layout.usesColumns)
        XCTAssertEqual(layout.inboxWidth, 600)
        XCTAssertEqual(layout.gap, 0)
    }

    func testKeyboardReducedPortraitViewportKeepsColumnsAndInboxWidth() {
        // Native keyboard avoidance can leave only the upper display visible.
        // The shorter viewport must not be interpreted as a landscape pose or
        // rearranged into top/bottom panes; the system owns composer avoidance.
        let size = CGSize(width: 669, height: 470)
        let divisionBelowViewport = CGRect(x: 0, y: 488, width: 669, height: 24)
        let layout = MessagesColumnLayout(size: size, divisions: [divisionBelowViewport])

        XCTAssertTrue(layout.usesColumns)
        XCTAssertEqual(layout.inboxWidth, 360)
        XCTAssertEqual(layout.gap, 1)
    }

    func testActivitysBarNeverChangesTheColumnMode() {
        // A conversation in the side pane hides Activity's bar, which gives the
        // content its height back. If the mode followed the height, hiding the
        // bar could put Messages back in one column and bring the bar back.
        for width: CGFloat in [659, 660, 700, 1024] {
            for (withBar, withoutBar) in [(CGFloat(319), CGFloat(375)), (900, 964)] {
                XCTAssertEqual(
                    MessagesColumnLayout(size: CGSize(width: width, height: withBar)).usesColumns,
                    MessagesColumnLayout(size: CGSize(width: width, height: withoutBar)).usesColumns,
                    "Width \(width)")
            }
        }
        let division = CGRect(x: 540, y: 0, width: 24, height: 720)
        XCTAssertEqual(
            MessagesColumnLayout(size: CGSize(width: 1104, height: 656), divisions: [division]),
            MessagesColumnLayout(size: CGSize(width: 1104, height: 720), divisions: [division]))
    }

}
