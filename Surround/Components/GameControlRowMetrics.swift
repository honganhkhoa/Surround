import SwiftUI

/// Reserve the current phase's labels independently of the visible action.
/// Identity can borrow unused horizontal space without changing the board budget.
struct GameControlRowMetrics {
    static let moreDiameter: CGFloat = 44
    static let spacing: CGFloat = 8
    private static let horizontalPadding: CGFloat = 28
    private static let columnPadding: CGFloat = 24
    private static let verticalPadding: CGFloat = 12
    /// The showing chip in a row: its caption, then its close mark.
    static let chipLeadingPadding: CGFloat = 16
    static let chipSpacing: CGFloat = 8
    static let chipTrailingPadding: CGFloat = 9
    private static let chipMarkDiameter: CGFloat = 26

    let font: UIFont
    let columnFont: UIFont
    private let labels: [String]
    let horizontalSize: CGSize
    let twoLineStatusHeight: CGFloat
    /// The pill and More share a face height. On Mac the faces can sit
    /// inside a larger hit area, and both grow with the label.
    let faceHeight: CGFloat
    let moreButtonDiameter: CGFloat
    /// The chip's close mark, which grows with More.
    var chipMarkDiameter: CGFloat {
        (Self.chipMarkDiameter * moreButtonDiameter / Self.moreDiameter).rounded()
    }
    /// What a row chip adds to its caption's width.
    var chipChromeWidth: CGFloat {
        Self.chipLeadingPadding + Self.chipSpacing + chipMarkDiameter + Self.chipTrailingPadding
    }
    /// The main action's slot in a row: the phase's reservation beside More.
    var mainActionReservation: CGFloat {
        max(0, horizontalSize.width - Self.spacing - moreButtonDiameter)
    }

    /// - Parameter relabelsOffline: The main action reads "Reconnecting…",
    ///   or "Connecting…" before the window's first connection, while the
    ///   window's connection status shows, as it does where the layout has
    ///   no title slot and no clock is in play. Only there are those labels
    ///   reserved, so no other layout's pill changes.
    /// - Parameter localizedChipCaptions: The showing chip's fixed captions,
    ///   which share the pill's slot in every phase. "Move 38" is not among
    ///   them: its number varies, so where it is wider than the slot the chip
    ///   steps down to fit it (`GameShowingChipLabel`).
    init(dynamicTypeSize: DynamicTypeSize, locale: Locale = .current,
         phase: OGSGamePhase? = .play,
         localizedLabels: [String]? = nil,
         localizedChipCaptions: [String]? = nil,
         relabelsOffline: Bool = false, usesMacLayout: Bool = false) {
        let category: UIContentSizeCategory
        switch dynamicTypeSize {
        case .xSmall: category = .extraSmall
        case .small: category = .small
        case .medium: category = .medium
        case .large: category = .large
        case .xLarge: category = .extraLarge
        case .xxLarge: category = .extraExtraLarge
        case .xxxLarge: category = .extraExtraExtraLarge
        case .accessibility1: category = .accessibilityMedium
        case .accessibility2: category = .accessibilityLarge
        case .accessibility3: category = .accessibilityExtraLarge
        case .accessibility4: category = .accessibilityExtraExtraLarge
        case .accessibility5: category = .accessibilityExtraExtraExtraLarge
        @unknown default: category = .large
        }
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: usesMacLayout ? 14 : 17, weight: .semibold),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category)
        )
        // Unit geometry tests run without the app's localization bundle, so
        // they can supply the same visible labels directly.
        var labels: [String]
        // Labels supplied without captions measure the labels alone.
        let chipCaptions = localizedChipCaptions ?? (localizedLabels != nil ? [] : [
            String(localized: "Variation", locale: locale,
                   comment: "Caption of the chip that takes the main action's place while the board shows a variation picked in game chat; a tap on the chip returns to the game. Keep it to one short word."),
            String(localized: "Estimate", locale: locale,
                   comment: "Noun. Caption of the chip that takes the main action's place while the board shows a score estimate; a tap on the chip clears the estimate. Keep it to one short word.")
        ])
        if let localizedLabels {
            labels = localizedLabels
        } else if phase == .stoneRemoval {
            labels = [
                String(localized: "Accept removed stones", locale: locale,
                       comment: "Displayed next to Stone Removal Phase - keep short. eg: 'Accept'")
            ]
        } else {
            labels = [
                String(localized: "Pass", locale: locale),
                String(localized: "Submit move", locale: locale),
                String(localized: "Rematch", locale: locale),
                // Reserve a count independently of the currently waiting games.
                String(localized: "Next", locale: locale) + " (999+)"
            ]
        }
        if relabelsOffline {
            labels.append(String(localized: "Reconnecting…", locale: locale))
            labels.append(String(localized: "Connecting…", locale: locale,
                                 comment: "While the app first connects to OGS: a game's clock badge and title capsule, and the connection status in the Activity bar, the Now section, under root titles, in the Activity list and on the moderator cover"))
        }
        self.font = font
        let statusFont = UIFont.preferredFont(
            forTextStyle: .subheadline,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category)
        )
        self.twoLineStatusHeight = ceil(statusFont.lineHeight * 2 + 8)
        self.columnFont = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 15, weight: .semibold),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category)
        )
        self.labels = labels
        let labelWidth = labels.map {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        faceHeight = max(usesMacLayout ? 36 : Self.moreDiameter, ceil(font.lineHeight) + Self.verticalPadding)
        let moreButtonDiameter = max(Self.moreDiameter, faceHeight)
        self.moreButtonDiameter = moreButtonDiameter
        let captionWidth = chipCaptions.map {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }.max()
        let chipMark = (Self.chipMarkDiameter * moreButtonDiameter / Self.moreDiameter).rounded()
        let chipWidth = captionWidth.map {
            ceil($0) + Self.chipLeadingPadding + Self.chipSpacing + chipMark + Self.chipTrailingPadding
        } ?? 0
        horizontalSize = CGSize(
            width: max(ceil(labelWidth) + Self.horizontalPadding, chipWidth)
                + Self.spacing + moreButtonDiameter,
            height: moreButtonDiameter
        )
    }

    /// A row prefers the phase reservation, but may give unused width to its
    /// neighboring identity. The current action is a minimum, never a board input.
    /// An unspecified proposal reports the stable ideal; a zero proposal reports
    /// the real minimum so HStack can prioritize the name without shrinking a label.
    func rowSize(proposedWidth: CGFloat?, mainActionWidth: CGFloat,
                 wrapsMainAction: Bool) -> CGSize {
        // Flexible SwiftUI frames normally return their intrinsic ideal for an
        // unspecified proposal. Keep the phase reservation if a child ever
        // reports an unbounded size instead of propagating infinity to HStack.
        let measuredActionWidth = mainActionWidth.isFinite ? max(0, mainActionWidth)
            : horizontalSize.width - Self.spacing - moreButtonDiameter
        let minimumWidth = measuredActionWidth > 0
            ? max(moreButtonDiameter, measuredActionWidth) + Self.spacing + moreButtonDiameter
            : moreButtonDiameter
        let idealWidth = max(horizontalSize.width, minimumWidth)
        guard wrapsMainAction else {
            let width = proposedWidth.map { max(minimumWidth, min(idealWidth, $0)) } ?? idealWidth
            return CGSize(width: width, height: horizontalSize.height)
        }

        // Wrapping is the layout's explicit last resort. Its height still comes
        // from all phase labels, not whichever action happens to be visible.
        let availableWidth = proposedWidth.flatMap { $0.isFinite ? $0 : nil }
        let width = max(96, availableWidth ?? idealWidth)
        return CGSize(width: width, height: rowHeight(at: width))
    }

    func columnHeight(at width: CGFloat) -> CGFloat {
        let labelHeight = min(
            maximumLabelHeight(at: width, font: columnFont, padding: Self.columnPadding), ceil(columnFont.lineHeight * 2)
        )
        return max(Self.moreDiameter, labelHeight + Self.verticalPadding)
            + Self.spacing + moreButtonDiameter
    }

    /// Duo Closed landscape's column row: a pill beside More within `width`,
    /// its label at the column font on at most two lines (it scales down to
    /// 70% before a third), reserved for every label of the phase.
    func columnRowHeight(width: CGFloat) -> CGFloat {
        let pillWidth = max(1, width - Self.spacing - moreButtonDiameter)
        let labelHeight = min(maximumLabelHeight(at: pillWidth, font: columnFont, padding: 12),
                              ceil(columnFont.lineHeight * 2))
        return max(moreButtonDiameter, labelHeight + 8)
    }

    /// A caller can switch to identity/action rows when a side column cannot
    /// fit every label within two lines, even at the allowed 70% text scale.
    func fitsColumn(at width: CGFloat) -> Bool {
        let minimumFont = columnFont.withSize(columnFont.pointSize * 0.7)
        return width >= Self.moreDiameter
            && maximumLabelHeight(at: width, font: minimumFont, padding: Self.columnPadding)
                <= ceil(minimumFont.lineHeight * 2) + 1
    }

    /// Height for the last-resort, full-width action row at large text sizes.
    func rowHeight(at width: CGFloat) -> CGFloat {
        let pillWidth = width - Self.spacing - moreButtonDiameter
        return max(
            moreButtonDiameter,
            maximumLabelHeight(at: pillWidth, font: font) + Self.verticalPadding
        )
    }

    private func maximumLabelHeight(at width: CGFloat, font: UIFont, padding: CGFloat = Self.horizontalPadding) -> CGFloat {
        labels.map {
            ceil(($0 as NSString).boundingRect(
                with: CGSize(width: max(1, width - padding),
                             height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font], context: nil
            ).height)
        }.max() ?? ceil(font.lineHeight)
    }
}

// MARK: The showing chip
//
// The chip that takes the main action's place while the board shows
// something other than the game, and the Analyze bar's estimate chip.
// They live beside the row's metrics so that unit tests can measure them.

/// What the board shows instead of the game. The chip that takes the main
/// action's place names it, and a tap on the chip ends it.
enum GameBoardShowing: Equatable {
    /// A variation picked in chat.
    case chatVariation
    /// A "Move N" divider picked in chat.
    case chatMove(Int)
    /// A score estimate of the game's position.
    case estimate

    var caption: Text {
        switch self {
        case .chatVariation:
            Text("Variation", comment: "Caption of the chip that takes the main action's place while the board shows a variation picked in game chat; a tap on the chip returns to the game. Keep it to one short word.")
        case .chatMove(let number):
            Text("Move \(number)")
        case .estimate:
            Text("Estimate", comment: "Noun. Caption of the chip that takes the main action's place while the board shows a score estimate; a tap on the chip clears the estimate. Keep it to one short word.")
        }
    }

    /// Stands for the caption where no caption fits. A variation wears the
    /// numbered stone the board draws for it, not Analyze's branch, which
    /// the toolbar beside it already uses for another thing.
    var systemImage: String {
        switch self {
        case .chatVariation: "1.circle.fill"
        case .chatMove: "number"
        case .estimate: GameShowingChipMark.estimateSystemImage
        }
    }

    /// What it shows, then what a tap does.
    var accessibilityLabel: Text {
        switch self {
        case .chatVariation:
            Text("\(Text("Chat variation", comment: "VoiceOver name of the chip shown while the board shows a variation picked in game chat.")), \(Self.returnToGame)")
        case .chatMove(let number):
            Text("\(Text("Move \(number)")), \(Self.returnToGame)")
        case .estimate:
            Self.estimateAccessibilityLabel
        }
    }

    private static var returnToGame: Text {
        Text("Return to game", comment: "VoiceOver action of the chip that closes a chat variation or an earlier move shown on the board and brings back the game's own position.")
    }

    static var estimateAccessibilityLabel: Text {
        Text("\(Text("Estimate", comment: "Noun. Caption of the chip that takes the main action's place while the board shows a score estimate; a tap on the chip clears the estimate. Keep it to one short word.")), \(Text("Clear estimates", comment: "VoiceOver action of the chip shown while the board shows a score estimate: a tap removes the estimate from the board."))")
    }
}

/// The chip's close mark, in the action color: the chip's only strong color.
struct GameShowingChipMark: View {
    static let estimateSystemImage = "dot.squareshape.split.2x2"

    var diameter: CGFloat
    @Environment(\.surroundTheme) private var theme

    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: diameter * 0.46, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(theme.actionTint ?? Color.accentColor, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The chip's caption and close mark. A row's chip hugs them; a column's
/// fills the pill's width. The caption never wraps: where the width is short
/// it gives up padding first, then size down to 70%, then gives way to a glyph,
/// which itself shrinks where even it does not fit.
struct GameShowingChipLabel: View {
    var showing: GameBoardShowing
    var metrics: GameControlRowMetrics
    var font: UIFont
    var fillsWidth: Bool
    /// Duo Closed landscape's 74 pt pill holds no caption.
    var glyphOnly: Bool
    var foreground: Color

    var body: some View {
        if glyphOnly {
            glyph
        } else if fillsWidth {
            steps
        } else {
            // A row reads its main action's natural width as the least it may
            // give it. The chip's natural width is the step that fits the
            // phase's reserved slot, so a wide "Move 388" steps down there
            // instead of widening the row and taking the name's room.
            ProposesWidthWhenUnspecified(width: metrics.mainActionReservation) { steps }
        }
    }

    private var steps: some View {
        ViewThatFits(in: .horizontal) {
            captioned(scale: 1, leading: fillsWidth ? 14 : GameControlRowMetrics.chipLeadingPadding,
                      spacing: fillsWidth ? 6 : GameControlRowMetrics.chipSpacing,
                      trailing: GameControlRowMetrics.chipTrailingPadding)
            captioned(scale: 1, leading: 10, spacing: 4, trailing: 6)
            captioned(scale: 0.85, leading: 10, spacing: 4, trailing: 6)
            captioned(scale: 0.7, leading: 10, spacing: 4, trailing: 6)
            glyph
        }
    }

    private func captioned(scale: CGFloat, leading: CGFloat, spacing: CGFloat, trailing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            showing.caption
                .font(.system(size: font.pointSize * scale, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
            if fillsWidth { Spacer(minLength: 0) }
            GameShowingChipMark(diameter: metrics.chipMarkDiameter)
        }
        .foregroundStyle(foreground)
        .padding(.leading, leading)
        .padding(.trailing, trailing)
        .frame(maxWidth: fillsWidth ? .infinity : nil)
    }

    /// The glyph at the caption's size, or, where that does not fit (the
    /// narrowest side column at the largest text sizes), scaled down into
    /// the width that is left beside the close mark.
    private var glyph: some View {
        ViewThatFits(in: .horizontal) {
            glyphRow(shrinks: false)
            glyphRow(shrinks: true)
        }
    }

    private func glyphRow(shrinks: Bool) -> some View {
        HStack(spacing: 4) {
            if shrinks {
                Image(systemName: showing.systemImage)
                    .resizable()
                    .scaledToFit()
                    .font(.system(size: font.pointSize, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: font.pointSize)
                    .foregroundStyle(foreground)
                    // Ahead of the spacer, so the glyph takes what it needs.
                    .layoutPriority(1)
            } else {
                Image(systemName: showing.systemImage)
                    .font(.system(size: font.pointSize, weight: .semibold))
                    .foregroundStyle(foreground)
            }
            if fillsWidth { Spacer(minLength: 0) }
            GameShowingChipMark(diameter: metrics.chipMarkDiameter)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(maxWidth: fillsWidth ? .infinity : nil)
    }
}

/// Proposes `width` to its content where its container proposes no width,
/// as a row does when it reads its main action's natural width.
private struct ProposesWidthWhenUnspecified: Layout {
    var width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width ?? width,
                                                      height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// What the bar's chip says while a score estimate of the selected
/// position is on the board.
enum AnalyzeChipEstimate: Equatable {
    /// Asked for; its result has not come yet.
    case estimating
    /// The lead, komi included: positive favors White, zero is even.
    case difference(Double)

    /// What VoiceOver reads after the chip's name.
    var accessibilityValue: String {
        switch self {
        case .estimating:
            String(localized: "Calculating score…")
        case .difference(let difference):
            if difference > 0 {
                String(localized: "White by \(difference, specifier: "%.1f")")
            } else if difference < 0 {
                String(localized: "Black by \(-difference, specifier: "%.1f")")
            } else {
                String(localized: "Even", comment: "Estimated score is tied; the game has not necessarily ended")
            }
        }
    }
}

/// Layout shared by the game chat transcript and composer.
enum GameChatMetrics {
    #if targetEnvironment(macCatalyst)
    static let horizontalInset: CGFloat = 12
    static let messageFont = Font.body
    static let captionFont = Font.callout
    static let moveDividerHeight: CGFloat = 32
    // Match the Analysis footer until a draft or larger text needs more room.
    static let minimumComposerHeight = AnalyzeControlBarMetrics.height
    static let composerSpacing: CGFloat? = 6
    static let sendIconSize: CGFloat = 20
    static let sendTarget: CGFloat = 32

    static func spaceBeforeMessage(_ row: ChatLogRow, firstID: OGSChatLine.ID?) -> CGFloat {
        guard row.moveDividerNumber == nil, row.chatLine.id != firstID else { return 0 }
        // The preceding bubble already leaves 2 pt for its selection stroke.
        return (row.shouldMerge ? 4 : 8) - 2
    }
    #else
    static let horizontalInset: CGFloat = 10
    static let messageFont = Font.callout
    static let captionFont = Font.caption2
    static let moveDividerHeight: CGFloat = 44
    static let minimumComposerHeight: CGFloat = 50
    static let composerSpacing: CGFloat? = nil
    static let sendIconSize: CGFloat = 30
    static let sendTarget: CGFloat = 44
    #endif
}

/// The Analyze bar's fixed measures, which its estimate chip must fit.
enum AnalyzeControlBarMetrics {
    static let height: CGFloat = 52
    // Catalyst adds native margins and menu chevrons outside the label.
    #if targetEnvironment(macCatalyst)
    static let labelSize: CGFloat = 20
    #else
    static let labelSize = controlTarget
    #endif
    /// The narrowest bar its rows are laid out for.
    static let minimumWidth: CGFloat = 254
    static let padding: CGFloat = 8
    static let controlSpacing: CGFloat = 2
    static let spacerMinimum: CGFloat = 8
    static let controlTarget: CGFloat = 44
    /// The estimate chip's width on the narrowest bar, where Previous and
    /// Next are all that stay beside it.
    static let narrowestEstimateChipWidth = minimumWidth - 2 * padding - spacerMinimum
        - 3 * controlSpacing - 2 * controlTarget
}

/// One step of the Analyze estimate chip, from its widest to its narrowest.
struct AnalyzeEstimateChipLabel: View {
    enum Step: CaseIterable {
        /// The glyph, the leader's stone, the lead and the close mark. The
        /// bar's other controls keep one size; the chip grows a little.
        case full
        case withoutGlyph
        case smaller
        /// The narrowest bar at the largest text sizes, with "+123.5" or a
        /// long word for "Even": one size below the default, where German's
        /// "Gleichstand" is 1 pt too wide at the default.
        case smallest

        var largestTypeSize: DynamicTypeSize {
            switch self {
            case .full, .withoutGlyph: .accessibility1
            case .smaller: .xxxLarge
            case .smallest: .medium
            }
        }
    }

    /// The leader's stone; nil when even or still estimating.
    var leader: StoneColor?
    /// The lead or "Even"; nil while estimating.
    var text: Text?
    var step: Step

    init(leader: StoneColor?, text: Text?, step: Step) {
        self.leader = leader
        self.text = text
        self.step = step
    }

    init(estimate: AnalyzeChipEstimate, step: Step) {
        switch estimate {
        case .estimating:
            self.init(leader: nil, text: nil, step: step)
        case .difference(let difference) where difference == 0:
            self.init(leader: nil,
                      text: Text("Even", comment: "Estimated score is tied; the game has not necessarily ended"),
                      step: step)
        case .difference(let difference):
            self.init(leader: difference > 0 ? .white : .black,
                      text: Text(verbatim: "+\(gameDetailPoints(abs(difference)))"), step: step)
        }
    }

    var body: some View {
        let tight = step == .smallest
        HStack(spacing: tight ? 4 : 6) {
            if step == .full {
                Image(systemName: GameShowingChipMark.estimateSystemImage)
                    .font(.footnote.weight(.semibold))
            }
            if let text {
                if let leader {
                    Circle()
                        .fill(leader == .white ? Color.white : Color.black)
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.5), lineWidth: 1) }
                        .frame(width: 13, height: 13)
                }
                text
            } else {
                ProgressView().controlSize(.small)
            }
            GameShowingChipMark(diameter: 26)
        }
        .font(.body.weight(.semibold))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(.primary)
        .padding(.leading, tight ? 8 : 10)
        .padding(.trailing, tight ? 4 : 5)
        .frame(height: 36)
        .background(Color.primary.opacity(0.12), in: Capsule())
        .frame(minHeight: 44)
        .contentShape(Capsule())
        .dynamicTypeSize(...step.largestTypeSize)
    }
}
