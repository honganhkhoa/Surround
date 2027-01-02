import SwiftUI

/// Layout follows allocated space and system division regions, never hinge angle.
/// A horizontal fold does not change the column arrangement.
struct MessagesColumnLayout: Equatable {
    static let minimumWideWidth: CGFloat = 660
    let usesColumns: Bool
    let inboxWidth: CGFloat
    let gap: CGFloat

    init(size: CGSize, divisions: [CGRect] = [], usesColumns: Bool? = nil, mac: Bool = false) {
        let bounds = CGRect(origin: .zero, size: size)
        let clippedDivisions: [CGRect] = divisions.map { $0.intersection(bounds) }
        let verticalDivision: CGRect? = clippedDivisions.first { division in
            !division.isNull && division.height >= size.height * 0.5
                && division.width < size.width * 0.2
                && division.midX >= 280 && size.width - division.midX >= 280
        }
        let breakpoint: CGFloat = mac ? 580 : Self.minimumWideWidth
        self.usesColumns = usesColumns ?? (size.width >= breakpoint || verticalDivision != nil)
        if self.usesColumns, let verticalDivision {
            // Division frames include the system's fold clearance. Equal panes
            // meet at the fold; do not fabricate an interim center region.
            inboxWidth = verticalDivision.minX
            gap = verticalDivision.width
        } else {
            // A wider system sidebar can leave the Mac with less than
            // 620 pt. Give the conversation at least 300 pt at the cutoff.
            let columnWidth = mac ? min(300, max(278, size.width - 301)) : 360
            inboxWidth = self.usesColumns ? columnWidth : size.width
            gap = self.usesColumns ? 1 : 0
        }
    }
}

/// Match the expanded grid. Equal spacing at the edges and between
/// friends puts the start of the first offscreen name at the clip edge.
enum MacFriendStrip {
    static let gap: CGFloat = 8

    static func cellWidth(in viewport: CGFloat, minimum: CGFloat) -> CGFloat {
        let available = viewport - gap
        let columns = floor(available / (minimum + gap))
        guard columns > 0 else { return minimum }
        return available / columns - gap
    }
}

/// Keep the Mac toolbar aligned with the panes. Reserve space for Catalyst's
/// gaps and the native game icon before deciding which labels will fit.
struct MacMessageToolbar: Equatable {
    private static let minimumWithAvatar: CGFloat = 164
    static let actionSize: CGFloat = 34
    static let actionSpacing: CGFloat = 8

    let headingWidth: CGFloat
    let challengeWidth: CGFloat
    let actionWidth: CGFloat
    let showsChallengeTitle: Bool
    let showsGameChip: Bool

    var showsAvatar: Bool { headingWidth >= Self.minimumWithAvatar }

    init(paneWidth: CGFloat?, pushedWidth: CGFloat = 320, inActivity: Bool = false) {
        let width = paneWidth ?? pushedWidth
        showsGameChip = (paneWidth ?? 0) >= 530
        // A push needs Back. Activity has no separate game icon.
        let back: CGFloat = paneWidth == nil ? 48 : 0
        let gameIcon: CGFloat = showsGameChip || inActivity ? 0 : 48
        let clearance: CGFloat = 52 + back + gameIcon
        let profileWidth = Self.actionSpacing + Self.actionSize
        let titleWidth: CGFloat = 116
        // Adding the title must not make an already visible avatar disappear.
        let minimum = Self.minimumWithAvatar + titleWidth + profileWidth + clearance
        showsChallengeTitle = width >= minimum
        challengeWidth = showsChallengeTitle ? titleWidth : Self.actionSize
        actionWidth = challengeWidth + profileWidth
        headingWidth = min(paneWidth == nil ? 254 : 344, max(0, width - actionWidth - clearance))
    }
}

extension GeometryProxy {
    var messagesDivisionFrames: [CGRect] {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            return reservedRegions(kind: .division).filter(\.isActive).map(\.frame)
        }
        #endif
        return []
    }
}
