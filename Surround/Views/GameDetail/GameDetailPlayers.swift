import SwiftUI

private func gameDetailProfileColor(_ player: OGSUser?, dark: Bool) -> Color {
    guard let player else { return .secondary }
    return SurroundTheme.standard.roleColor(for: player, on: dark ? .black : .white)
}

/// The neutral Game Detail surfaces follow the theme, and in the standard
/// theme the system's light/dark appearance.
enum GameDetailAppearance {
    static let background = GameDetailSurfaceStyle(role: .page)
    static let panel = GameDetailSurfaceStyle(role: .panel)
    static let panelBorder = GameDetailSurfaceStyle(role: .panelBorder)
}

/// The order follows the players' corners, independently of their stone colors.
struct GameDetailClockPair: View {
    @ObservedObject var game: Game
    var topLeftPlayerColor: StoneColor
    var stacked = false
    var style: GameDetailClockStyle = .full
    var narrowFullCards = false
    var narrowCompactCards = false
    var spaciousCompact = false
    /// Duo Closed landscape's 126 pt column: badge row, time, komi on its
    /// own line (White) and periods · captures on one line.
    var columnCards = false
    /// v149, the same column: each card's detail line where it needs a
    /// second line (the layout plan allows it only when the column has the
    /// room), and whether both cards grow by that line.
    var columnDetailLayouts = GameDetailColumnDetailLayouts()
    var columnCardsGrow = false
    var isInToolbar = false
    var showsCurrentPlayerOnly = false
    /// The layout's full-card scale, which regular accessibility sizes cap.
    var fullCardScale: CGFloat? = nil
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.surroundTheme) private var theme
    var showsRoleNames = false
    /// A header can consume the first tap to dismiss an attached keyboard.
    var onTapBeforeDetails: (() -> Bool)? = nil
    var blocksGameActions = false
    var showsStatus = true
    /// What the window's connection source adds to the socket's own state.
    var connection = GameDetailClockConnection()
    /// A local game (the demo) has no connection to lose: its clocks run
    /// and never read Reconnecting…, online or not.
    var alwaysConnected = false
    @EnvironmentObject private var ogs: OGSService

    /// The game's one disconnect snapshot (OGSService), shared by the body
    /// and header pairs, so remounting a pair never shows a later local tick.
    private var disconnectedClock: OGSClock? {
        alwaysConnected || ogs.socketStatus == .connected ? nil : game.disconnectedClock
    }

    private var recoversConnection: Bool {
        GameDetailClockState.recoversConnection(hasConnected: connection.hasConnected, socket: ogs.socketStatus)
    }

    /// With no clock in play, the clock a single chip shows carries the
    /// window's status, wherever the layout puts the pair.
    private func carriesConnectionStatus(_ color: StoneColor) -> Bool {
        connection.marksOneClock
            && color == GameDetailClockState.singleChipColor(game: game, clock: disconnectedClock)
    }

    private var layout: AnyLayout {
        // Inline faces are 10pt shorter than their touch targets. The two
        // expanded targets share 2pt; both open the same game information.
        stacked ? AnyLayout(VStackLayout(alignment: style == .inline ? .trailing : .center,
                                         spacing: style == .inline ? -2 : 8))
            : AnyLayout(HStackLayout(spacing: 8))
    }

    @ViewBuilder private var cards: some View {
        if isInToolbar && style == .inline && !stacked {
            #if targetEnvironment(macCatalyst)
            // The Mac reserves room for both clocks and the turn badge.
            clockCards(currentOnly: false, detail: .macToolbar)
            #else
            // A title slot gets what Back and the bar items leave, which can be
            // less than the layout plan expects. Fit the chips before painting:
            // a pair shows the glow alone; a single chip drops its turn label,
            // then its periods.
            ViewThatFits(in: .horizontal) {
                if !showsCurrentPlayerOnly {
                    clockCards(currentOnly: false, detail: .withoutStatusLabel)
                        .fixedSize(horizontal: true, vertical: false)
                }
                clockCards(currentOnly: true, detail: .full)
                    .fixedSize(horizontal: true, vertical: false)
                clockCards(currentOnly: true, detail: .withoutStatusLabel)
                    .fixedSize(horizontal: true, vertical: false)
                clockCards(currentOnly: true, detail: .countdownOnly)
            }
            #endif
        } else {
            clockCards(currentOnly: showsCurrentPlayerOnly, detail: .full)
        }
    }

    private func clockCards(currentOnly: Bool, detail: GameDetailInlineChipDetail) -> some View {
        layout {
            if currentOnly {
                card(GameDetailClockState.singleChipColor(game: game, clock: disconnectedClock),
                     currentOnly: true, detail: detail)
            } else {
                card(topLeftPlayerColor, currentOnly: false, detail: detail)
                card(topLeftPlayerColor.opponentColor(), currentOnly: false, detail: detail)
            }
        }
        .frame(maxWidth: stacked && style == .inline ? .infinity : nil, alignment: .trailing)
    }

    private var scale: CGFloat { min(textScale, 1.65) }

    private var cardHeight: CGFloat {
        #if targetEnvironment(macCatalyst)
        if isInToolbar && style == .inline && !stacked { return MacGameToolbarClocks.height }
        #endif
        if style == .full && columnCards {
            return ceil(GameDetailColumnDetailLayouts.fullCardHeight(grown: columnCardsGrow) * scale)
        }
        if style == .compact {
            let height = GameDetailClockStyle.compactCardHeight(scale: scale, accessibility: dynamicTypeSize.isAccessibilitySize,
                spacious: spaciousCompact, separateStatusRow: compactStatusOnOwnRow,
                borderAllowance: theme.compactClockBorderAllowance)
            let detailHeight = columnCardsGrow ? GameDetailColumnDetailLayouts.compactLineGrowth * scale : 0
            return max(44, height + detailHeight)
        }
        let baseHeight: CGFloat = style == .full && narrowFullCards ? 110 : style.cardHeight
        let cardScale = style == .full ? min(scale, fullCardScale ?? scale) : scale
        return max(44, baseHeight * cardScale)
    }

    private var compactStatusOnOwnRow: Bool {
        narrowCompactCards || (showsStatus && (spaciousCompact || textScale > 1.2))
    }

    @ViewBuilder private func card(_ color: StoneColor, currentOnly: Bool,
                                   detail: GameDetailInlineChipDetail) -> some View {
        if style != .inline || !isInToolbar {
            // Scene clocks use the proposal, independently of the current
            // countdown, turn badge or phase. GeometryReader gives both sides
            // equal flexible slots in a row and the full width when stacked.
            // Only native title-bar chips are allowed to hug their content.
            GeometryReader { geometry in
                clockCard(color, cardWidth: geometry.size.width, currentOnly: currentOnly, detail: detail)
            }.frame(height: cardHeight)
        } else {
            clockCard(color, currentOnly: currentOnly, detail: detail)
        }
    }

    private func clockCard(_ color: StoneColor, cardWidth: CGFloat = .infinity,
                           currentOnly: Bool, detail: GameDetailInlineChipDetail) -> some View {
        GameDetailClockCard(game: game, color: color, style: style,
                            height: cardHeight,
                            narrowFullCard: narrowFullCards,
                            narrowCompactCard: compactStatusOnOwnRow,
                            spaciousCompact: spaciousCompact,
                            columnCard: columnCards && style == .full,
                            columnDetailLayout: style == .inline ? .oneLine : columnDetailLayouts[color],
                            capsFullCountdown: style == .full && (fullCardScale ?? scale) < scale,
                            cardWidth: cardWidth,
                            clockOverride: disconnectedClock,
                            isConnected: alwaysConnected || ogs.socketStatus == .connected,
                            recoversConnection: recoversConnection,
                            carriesConnectionStatus: !alwaysConnected && carriesConnectionStatus(color),
                            mirrored: !currentOnly && !stacked && color != topLeftPlayerColor,
                            showsRoleName: showsRoleNames,
                            revealsBothClocks: currentOnly,
                            onTapBeforeDetails: onTapBeforeDetails,
                            blocksGameActions: blocksGameActions,
                            showsStatus: showsStatus,
                            inlineDetail: detail)
        .frame(maxWidth: style == .inline && isInToolbar ? nil : .infinity)
    }

    /// The width a full card needs to keep its periods and captures on one
    /// line, card padding included, for the game's current values. Both cards
    /// share the widest so the pair keeps one height.
    static func fullFooterWidth(game: Game, scale: CGFloat, theme: SurroundTheme) -> CGFloat {
        let font = UIFont.systemFont(ofSize: 13 * scale)
        let emphasizedFont = UIFont.systemFont(ofSize: 13 * scale, weight: .semibold)
        func width(_ text: String, _ font: UIFont) -> CGFloat {
            text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
        return [StoneColor.black, .white].map { color -> CGFloat in
            let state = GameDetailClockState(game: game, color: color)
            // Scoring cards show their breakdown in place of this footer.
            guard !state.isScoring else { return 0 }
            var detail = width(state.isFinished ? state.resultDetail : "", font)
            if state.autoResign != nil {
                detail = width(String(localized: "Disconnected"), emphasizedFont)
            } else if !state.isFinished && state.canShowTimer {
                detail = width(state.paused ? state.pauseReason : state.fullTimeDetail, font)
                    + (state.paused ? ceil(13 * scale) + 3 : 0)
            }
            let captures = width(String(localized: "\(state.captures) captures"), font)
            // Two 4 pt gaps around the spacer, plus the actual face insets.
            return detail + captures + 8 + horizontalContentPadding(theme: theme, leading: 12, compact: false)
        }.max() ?? 0
    }

    private struct CompactChipParts {
        let padding, countdown, badge, komi: CGFloat
        var komiPart: CGFloat { komi > 0 ? 4 + komi : 0 }
    }

    /// The parts of a two-line chip at full size for the game's time system
    /// and text size: its widest countdown, widest turn badge and komi.
    private static func compactChipParts(game: Game, scale: CGFloat, spacious: Bool,
                                         theme: SurroundTheme) -> CompactChipParts {
        func width(_ text: String, _ font: UIFont) -> CGFloat {
            text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
        let maximumTime: Int
        switch game.gameData?.timeControl.system {
        case .ByoYomi(let main, _, let period): maximumTime = max(main, period)
        case .Fischer(let initial, let increment, let maximum): maximumTime = max(initial, increment, maximum)
        case .Canadian(let main, let period, _): maximumTime = max(main, period)
        case .Simple(let perMove): maximumTime = perMove
        case .Absolute(let total): maximumTime = total
        default: maximumTime = 0
        }
        let timeFont = UIFont.monospacedDigitSystemFont(ofSize: (spacious ? 24 : 20) * scale, weight: .semibold)
        let countdown = GameDetailClockState.widestCountdownSamples(maximumTime: maximumTime)
            .map { width(timeString(timeLeft: TimeInterval($0)), timeFont) }.max() ?? 0
        let badgeFont = UIFont.systemFont(ofSize: 12 * scale, weight: .semibold)
        let titles = [String(localized: "Your move", comment: "Status indicating that it is the player's turn to move."), String(localized: "Their move"),
                      String(localized: "To move"), String(localized: "Teammate"), String(localized: "Passed")]
        // Title, hourglass and its 3 pt gap, 6 pt capsule padding per side.
        // Typed in parts: Xcode 26.2's type checker times out on one expression.
        let widestTitle: CGFloat = titles.map { width($0, badgeFont) }.max() ?? 0
        let hourglass: CGFloat = ceil(10 * scale)
        let badge: CGFloat = widestTitle + hourglass + 3 + 12
        let komi = game.gameData.map {
            width(String(localized: "\(gameDetailPoints($0.komi)) komi"),
                  UIFont.systemFont(ofSize: (spacious ? 13 : 11) * scale))
        } ?? 0
        let padding = horizontalContentPadding(theme: theme, leading: spacious ? 14 : 8, compact: true)
        return CompactChipParts(padding: padding, countdown: countdown, badge: badge, komi: komi)
    }

    /// Measurement and rendering share the fold clearance, including narrow
    /// column cards whose metadata can require an extra line.
    static func trailingContentPadding(theme: SurroundTheme, leading: CGFloat, compact: Bool) -> CGFloat {
        theme == .paperBlossoms
            ? max(leading, PaperBlossomsControlShape.contentClearance(compact: compact)) : leading
    }

    static func horizontalContentPadding(theme: SurroundTheme, leading: CGFloat, compact: Bool) -> CGFloat {
        leading + trailingContentPadding(theme: theme, leading: leading, compact: compact)
    }

    /// The width a two-line chip needs to keep its time, turn badge and komi
    /// on one line, for the game's time system at this text size (rule 12:
    /// the badge never truncates and both chips keep the same time size).
    /// Chips narrower than this put the badge on its own row, both of them.
    static func compactLineWidth(game: Game, scale: CGFloat, theme: SurroundTheme) -> CGFloat {
        let parts = compactChipParts(game: game, scale: scale, spacious: false, theme: theme)
        // 4 pt between the parts.
        return parts.padding + parts.countdown + 4 + parts.badge + parts.komiPart
    }

    /// The width a narrow two-line chip needs at full size: its first row
    /// holds the badge and White's komi, the second the time.
    static func narrowChipWidth(game: Game, scale: CGFloat, spacious: Bool = false, theme: SurroundTheme) -> CGFloat {
        let parts = compactChipParts(game: game, scale: scale, spacious: spacious, theme: theme)
        return parts.padding + max(parts.countdown, parts.badge + parts.komiPart)
    }

    var body: some View {
        Group {
            if #available(iOS 26, *), !isInToolbar {
                GlassEffectContainer(spacing: 4) { cards }
            } else {
                // The native toolbar already hosts glass. Nesting a separate
                // container here can create a zero-sized interaction host.
                cards
            }
        }
        .opacity(ogs.socketStatus == .connected ? 1 : 0.65)
        // Keep scenery-toggle animations out of full, compact and header clocks;
        // color-only cycles and ordinary clock/layout updates still animate.
        .animation(nil, value: theme.isFlowingInk && theme.showsSceneArt)
        .onChange(of: game.ID, initial: true) { _, _ in
            // A game the service did not freeze (shown before its connection
            // was requested) takes its snapshot here, once for every pair.
            ogs.freezeClockIfDisconnected(game)
        }
        .onReceive(game.$clock.dropFirst()) { _ in
            // If the screen opened before its first clock arrived, keep that
            // first value while disconnected. Never stop the shared model.
            DispatchQueue.main.async { ogs.freezeClockIfDisconnected(game) }
        }
    }
}

/// What a title-slot chip keeps when the native bar leaves it less room.
enum GameDetailInlineChipDetail {
    case full, withoutStatusLabel, countdownOnly, macToolbar
}

/// What a clock pair says about the window's connection, besides the
/// socket's own state, which marks the to-move clock in play at once.
struct GameDetailClockConnection: Equatable {
    /// The window has connected before, as its connection source records.
    var hasConnected = false
    /// No clock is in play, the window's status shows, and neither the title
    /// slot's capsule nor the main action says so: one clock carries the
    /// mark.
    var marksOneClock = false
}

private struct GameDetailClockBadgeAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct GameDetailClockCard: View {
    @ObservedObject var game: Game
    let color: StoneColor
    let style: GameDetailClockStyle
    let height: CGFloat
    var narrowFullCard = false
    var narrowCompactCard = false
    var spaciousCompact = false
    var columnCard = false
    /// v149: in Duo Closed landscape's column, the detail line can take a
    /// second line (decided by the layout plan for both cards).
    var columnDetailLayout = GameDetailColumnDetailLayout.oneLine
    var capsFullCountdown = false
    var cardWidth: CGFloat = .infinity
    var clockOverride: OGSClock?
    var isConnected: Bool
    var recoversConnection: Bool
    var carriesConnectionStatus = false
    var mirrored: Bool
    var showsRoleName: Bool
    var revealsBothClocks = false
    var onTapBeforeDetails: (() -> Bool)? = nil
    var blocksGameActions = false
    var showsStatus = true
    var inlineDetail = GameDetailInlineChipDetail.full
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.gameDetailSlotVisible) private var slotVisible
    @State private var showsDetails = false
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.surroundTheme) private var theme

    private var state: GameDetailClockState {
        .init(game: game, color: color, clockOverride: clockOverride, isConnected: isConnected,
              recoversConnection: recoversConnection, carriesConnectionStatus: carriesConnectionStatus)
    }
    private var foreground: Color {
        theme.clockForeground(color, scheme: colorScheme)
    }
    private var metadataForeground: Color {
        theme == .festivalDeck || state.suddenDeath ? accent : foreground
    }
    private var accent: Color {
        if state.suddenDeath {
            return theme.clockSuddenDeathAccent(color, scheme: colorScheme)
        }
        return theme.clockAccent(color)
    }
    private var turnOutline: Color {
        if state.suddenDeath { return Color(uiColor: .systemRed) }
        return theme.turnOutline(scheme: colorScheme)
    }
    private var turnGlow: Color {
        state.suddenDeath ? Color(uiColor: .systemRed) : theme.turnGlow
    }
    // Match the scale used by the layout plan. Letting semantic fonts grow
    // beyond that cap makes their ideal height escape the fixed clock surface.
    private var scale: CGFloat { min(textScale, 1.65) }
    private var detailFont: Font {
        .system(size: (columnCard ? 12 : (style == .full || spaciousCompact ? 13 : 11)) * scale)
    }
    private var smallFont: Font { .system(size: 12 * scale) }
    private var mainFont: Font {
        let size: CGFloat = columnCard ? 18 : style == .full ? (cardWidth < 145 ? 21 : 30)
            : (style == .compact ? (spaciousCompact ? 24 : (cardWidth < 145 ? 18 : 20)) : 15)
        // A capped accessibility card keeps the countdown near 36 pt so the
        // larger metadata lines fit the same card.
        let countdownScale = capsFullCountdown ? min(scale, 1.2) : scale
        return .system(size: size * countdownScale, weight: .semibold).monospacedDigit()
    }
    /// A narrow title chip can drop its turn label; the highlight still shows the turn.
    private var displaysStatus: Bool {
        // An estimate stays readable when a title chip drops its turn label
        // or time metadata to fit the navigation bar. A lost connection shows
        // on chips that hide every other status too (Analyze's).
        inlineDetail == .macToolbar || state.showsEstimateBadge
            || ((showsStatus || state.showsConnectionMark) && (style != .inline || inlineDetail == .full))
    }
    private var clockCornerRadius: CGFloat {
        inlineDetail == .macToolbar ? height / 2 : (spaciousCompact ? 14 : 12)
    }
    /// Only the mobile inline chips share the toolbar's glass and reserve
    /// extra space around the face for a larger touch target.
    private var mobileHeaderChip: Bool { style == .inline && inlineDetail != .macToolbar }
    private var faceHeight: CGFloat { mobileHeaderChip ? max(34, height - 10) : height }
    private var undoTargetHeight: CGFloat { inlineDetail == .macToolbar ? height : 44 }
    private var compactWoodClock: Bool { theme == .whittledWoodland && style == .compact }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: clockCornerRadius) }
    private var compactPaperCorner: Bool { style != .full }
    private var compactNightGardenPane: Bool {
        style == .inline || (style == .compact && !spaciousCompact)
            || columnCard || narrowFullCard || narrowCompactCard
    }
    private var compactClockArtwork: Bool {
        style != .full || columnCard || narrowFullCard || narrowCompactCard
    }
    private var hasSakuraEtchCorner: Bool {
        // Static etching uses only Black's empty full header corner. Komi,
        // role labels and accessibility text keep their original reservations.
        color == .black && style == .full && !columnCard && !narrowFullCard && !showsRoleName
            && cardWidth >= 160 && !dynamicTypeSize.isAccessibilitySize
    }
    private var leadingContentPadding: CGFloat {
        if inlineDetail == .macToolbar { return 12 }
        return spaciousCompact ? 14 : (style == .full ? (columnCard ? 10 : 12) : 8)
    }
    private var trailingContentPadding: CGFloat {
        GameDetailClockPair.trailingContentPadding(theme: theme, leading: leadingContentPadding,
                                                   compact: compactPaperCorner)
    }

    private var alignment: HorizontalAlignment { mirrored ? .trailing : .leading }
    private var frameAlignment: Alignment { mirrored ? .trailing : .leading }
    private var badgeTitle: String {
        displaysStatus ? state.badgeTitle(narrow: style != .inline && cardWidth < 125) : ""
    }
    private var hasUndoMenu: Bool {
        displaysStatus && isConnected && (state.canAnswerUndo || state.canWithdrawUndo)
    }
    private var festivalHighlight: FestivalDeckClockHighlight {
        guard theme == .festivalDeck else { return .none }
        // Inline clocks use unboxed status text. With stronger contrast or
        // opaque surfaces the solid rim also works without the light spill.
        return FestivalDeckClockHighlight(state: state, showsBadge: style != .inline && displaysStatus
                                             && !reduceTransparency && contrast != .increased)
    }
    private var badgeColors: (fill: Color, ink: Color) {
        if state.showsConnectionMark { return (theme.statusBadge, .white) }
        if state.ownsUndoRequest { return (theme.clockUndoBadge(scheme: colorScheme), .white) }
        if state.showsEstimateBadge { return (Color(white: 0.25), .white) }
        if state.passed || (state.notStarted && !state.firstMoveDeadline) {
            if theme == .festivalDeck { return (theme.identitySecondary(color), theme.clockSolidSurface(color)) }
            return (SurroundTheme.inactiveClockBadge, .white)
        }
        if state.suddenDeath { return (theme.clockSuddenDeathBadge(scheme: colorScheme), .white) }
        if theme == .reefLight, state.running { return (ReefLight.turnBadge(on: color), .white) }
        if theme == .festivalDeck { return (turnOutline, theme.clockSolidSurface(.black)) }
        return (theme.statusBadge, .white)
    }
    private var agreementColor: Color {
        theme.clockAgreementAccent(color, scheme: colorScheme)
    }
    private var disconnectedColor: Color {
        theme.clockDisconnectedAccent(color, scheme: colorScheme)
    }
    private var inlineStatusForeground: Color {
        guard state.ownsUndoRequest else { return foreground }
        if state.reconnecting {
            // Reconnecting has replaced the undo label; its badge pigment
            // is too dark as text on night slate or charcoal felt clocks.
            return theme.isFlowingInk || theme.usesCustomDetailTint || (theme == .surroundStudio && colorScheme == .dark)
                ? foreground : badgeColors.fill
        }
        return theme.clockUndoAccent(color, scheme: colorScheme)
    }

    var body: some View {
        Button {
            guard onTapBeforeDetails?() != true else { return }
            showsDetails = true
        } label: {
            content
                // Column cards keep their rows aligned across the pair: the
                // white card's komi line leaves the black card space below.
                .padding(.top, columnCard ? 4 * scale : 0)
                .frame(maxHeight: columnCard ? .infinity : nil, alignment: .top)
                .foregroundStyle(foreground)
                .padding(.leading, leadingContentPadding)
                .padding(.trailing, trailingContentPadding)
                .frame(minWidth: 44, maxWidth: style == .inline && !cardWidth.isFinite ? nil : .infinity)
                .frame(height: faceHeight)
                .backgroundPreferenceValue(GameDetailClockBadgeAnchor.self) { anchor in
                    if festivalHighlight == .badge, let anchor {
                        GeometryReader { geometry in
                            FestivalDeckTurnLight(color: color, badge: geometry[anchor], clockSize: geometry.size,
                                                  cornerRadius: clockCornerRadius)
                        }
                    }
                }
                .background {
                    surface
                        .overlay {
                            if theme.usesTintedClockShoulder && state.running {
                                TintedClockShoulder(theme: theme, color: color,
                                                    isWarning: state.suddenDeath, shape: shape)
                            } else if style != .inline && theme != .summitMist && theme != .dahliaNursery {
                                ChristmasKeepsakesSurfaceLighting(profile: showsThemeGlass
                                    ? (color == .white ? .ivoryGlassCard : .glassCard) : .pigmentCard)
                                    .clipShape(shape)
                            }
                        }
                }
                .overlay {
                    if theme == .sakuraStream && showsThemeGlass {
                        SakuraStreamGlassEtching(color: color, cornerRadius: clockCornerRadius,
                                                 role: .clock, compact: compactClockArtwork,
                                                 spareClockCorner: hasSakuraEtchCorner, mirrored: mirrored)
                    }
                }
                .overlay {
                    if theme != .koiPond && theme != .whittledWoodland && theme != .frostPine && theme != .nightGarden && theme != .paperBlossoms && theme != .summitMist && theme != .dahliaNursery {
                        clockOutline
                    }
                }
                .modifier(GameDetailClearGlass(shape: shape,
                                               enabled: theme.allowsGlassOnPlayerSurfaces
                                                   && (!mobileHeaderChip || theme != .sakuraStream)
                                                   && !reduceTransparency
                                                   && contrast != .increased,
                                               tint: showsThemeGlass ? theme.clockGlassTint(color) : nil))
                .frame(height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: state.accessibilityLabel))
        .accessibilityValue(Text(verbatim: state.accessibilityValue))
        .accessibilityHint("Shows game details")
        // VoiceOver skips a clock kept mounted in an empty slot, but XCTest
        // still lists it; only the clock on screen carries the clock's name.
        .accessibilityIdentifier((color == .black ? "game.clock.black" : "game.clock.white")
            + (slotVisible ? "" : ".hidden"))
        .overlayPreferenceValue(GameDetailClockBadgeAnchor.self) { anchor in
            if hasUndoMenu, let anchor {
                GeometryReader { geometry in
                    let frame = geometry[anchor]
                    undoMenu
                        .frame(width: max(44, frame.width), height: max(undoTargetHeight, frame.height))
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .popover(isPresented: $showsDetails) {
            GameDetailClockDetails(game: game, showsClocks: revealsBothClocks || style == .inline,
                                   clockOverride: clockOverride, isConnected: isConnected,
                                   recoversConnection: state.recoversConnection)
        }
    }

    private var undoMenu: some View {
        Group {
            if let onTapBeforeDetails {
                Button { _ = onTapBeforeDetails() } label: { undoMenuLabel }
            } else {
                Menu {
                    if state.canAnswerUndo {
                        Button {
                            guard !blocksGameActions, ogs.socketStatus == .connected,
                                  state.canAnswerUndo else { return }
                            ogs.acceptUndo(game: game)
                        } label: { Label("Accept undo", systemImage: "arrow.uturn.left") }
                        Button {
                            guard !blocksGameActions, ogs.socketStatus == .connected,
                                  state.canAnswerUndo else { return }
                            ogs.cancelUndo(game: game)
                        } label: { Label("Reject undo", systemImage: "xmark") }
                    } else if state.canWithdrawUndo {
                        Button {
                            guard !blocksGameActions, ogs.socketStatus == .connected,
                                  state.canWithdrawUndo else { return }
                            ogs.cancelUndo(game: game)
                        } label: { Label("Cancel undo", systemImage: "xmark") }
                    }
                } label: { undoMenuLabel }
            }
        }
        .buttonStyle(.plain)
        .disabled(blocksGameActions || !isConnected)
        .accessibilityLabel(Text(verbatim: badgeTitle))
        .accessibilityIdentifier("game.clock.undo")
    }

    private var undoMenuLabel: some View {
        statusBadge.frame(minWidth: 44, minHeight: undoTargetHeight).contentShape(Rectangle())
    }

    private var statusBadgeSlot: some View {
        statusBadge.opacity(hasUndoMenu ? 0 : 1)
            // The Mac keeps the full turn label ahead of the flexible time
            // fields, including when the opponent has a day-long countdown.
            .layoutPriority(inlineDetail == .macToolbar ? 1 : 0)
            .anchorPreference(key: GameDetailClockBadgeAnchor.self, value: .bounds) { $0 }
    }

    /// A lost connection on a chip with no room for its label: the badge's
    /// spinner alone, in the chip's own text colour. It takes width only
    /// while the clock carries the mark, so a connected chip's layout
    /// doesn't change.
    private var connectionSpinner: some View {
        ProgressView().controlSize(.mini).tint(foreground).accessibilityHidden(true)
    }

    /// The mark of a clock that carries the window's status while no clock
    /// is in play: the badge where the chip shows status, else its spinner.
    @ViewBuilder private var idleConnectionMark: some View {
        if state.carriesConnectionStatus {
            if displaysStatus { statusBadgeSlot } else { connectionSpinner }
        }
    }

    @ViewBuilder private var statusBadge: some View {
        if !badgeTitle.isEmpty {
            if mobileHeaderChip {
                HStack(spacing: 4) {
                    if theme != .koiPond || !mirrored { inlineStatusDivider }
                    if state.showsConnectionMark {
                        ProgressView().controlSize(.mini).tint(inlineStatusForeground)
                    } else if state.ownsUndoRequest {
                        Image(systemName: "arrow.uturn.left")
                    } else if state.showsEstimateBadge {
                        Image(systemName: "dot.squareshape.split.2x2")
                    }
                    Text(verbatim: badgeTitle)
                    if hasUndoMenu { Image(systemName: "chevron.down").font(.system(size: 8 * scale)) }
                    if theme == .koiPond && mirrored { inlineStatusDivider }
                }
                .font(.system(size: 12 * scale, weight: .semibold))
                .foregroundStyle(inlineStatusForeground)
                .lineLimit(1).minimumScaleFactor(0.7)
            } else {
                let badge = badgeColors
                HStack(spacing: 3) {
                    if state.showsConnectionMark {
                        ProgressView().controlSize(.mini).tint(badge.ink)
                    } else if state.ownsUndoRequest {
                        Image(systemName: "arrow.uturn.left").font(.system(size: 10 * scale))
                    } else if state.showsEstimateBadge {
                        Image(systemName: "dot.squareshape.split.2x2").font(.system(size: 10 * scale))
                    } else if theme != .koiPond && state.running && !state.ownsUndoRequest && !state.notStarted {
                        // The hourglass, like the glow, means the time is running.
                        Image(systemName: "hourglass").font(.system(size: 10 * scale))
                    }
                    Text(verbatim: badgeTitle)
                    if hasUndoMenu { Image(systemName: "chevron.down").font(.system(size: 8 * scale, weight: .semibold)) }
                }
                .font(.system(size: (inlineDetail == .macToolbar ? 11 : 12) * scale, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, inlineDetail == .macToolbar ? 8 : 6)
                .padding(.vertical, inlineDetail == .macToolbar ? 3 : 2)
                .foregroundStyle(badge.ink)
                .background {
                    if festivalHighlight == .badge {
                        FestivalDeckTurnBadge(color: color)
                    } else {
                        Capsule().fill(badge.fill)
                    }
                }
            }
        }
    }

    private var inlineStatusDivider: some View {
        Rectangle().fill(foreground.opacity(0.3)).frame(width: 1, height: 12 * scale)
    }

    /// Mac toolbar items hide the bar's shared background and keep each
    /// clock's own glass. Mobile header chips already sit on the bar's glass.
    private var showsThemeGlass: Bool {
        guard theme.allowsGlassOnPlayerSurfaces, theme.usesGlassControls, !mobileHeaderChip,
              !reduceTransparency, contrast != .increased else {
            return false
        }
        if #available(iOS 26, *) { return true }
        return false
    }

    @ViewBuilder private var surface: some View {
        if theme == .koiPond {
            KoiPondPebbleChip(color: color, cornerRadius: clockCornerRadius)
                .background(alignment: .bottom) {
                    // The rail occupies the clearance below the face. It has
                    // no part in sizing the clock or its button.
                    KoiPondBambooLedge(compact: style != .full, running: state.running)
                        .offset(y: KoiPondBambooLedge.height - KoiPondBambooLedge.overlap)
                }
        } else if theme == .goldenCrumb {
            GoldenCrumbCookieSurface(color: color, cornerRadius: clockCornerRadius,
                                     edgeClearance: compactClockArtwork || dynamicTypeSize.isAccessibilitySize ? 4 : 6,
                                     flour: state.running ? (state.suddenDeath ? .warning : .running) : nil)
        } else if theme == .summitMist {
            SummitMistControlSurface(color: color, cornerRadius: clockCornerRadius,
                                     compact: compactClockArtwork,
                                     running: state.running, isWarning: state.suddenDeath)
        } else if theme == .dahliaNursery {
            DahliaNurseryControlSurface(color: color, cornerRadius: clockCornerRadius,
                                       compact: compactClockArtwork,
                                       running: state.running, isWarning: state.suddenDeath,
                                       role: .clock, reliefOnLeadingEdge: mirrored)
        } else if theme == .reefLight {
            ReefLightShellSurface(color: color, cornerRadius: clockCornerRadius, role: .clock,
                                  compact: style != .full || narrowFullCard || columnCard)
        } else if theme == .whittledWoodland {
            WhittledWoodlandControlSurface(color: color, cornerRadius: clockCornerRadius,
                                           runningInk: state.running ? accent : nil)
        } else if theme == .frostPine {
            FrostPineWoodPlateSurface(color: color, cornerRadius: clockCornerRadius, role: .clock,
                                     compact: style == .inline,
                                     highlight: .init(active: state.running, warning: state.suddenDeath))
        } else if theme == .paperBlossoms {
            PaperBlossomsControlSurface(color: color, cornerRadius: clockCornerRadius,
                                        compact: compactPaperCorner)
                .overlay {
                    let face = PaperBlossomsControlShape(cornerRadius: clockCornerRadius, compact: compactPaperCorner,
                                                         faceOnly: true, folded: !reduceTransparency && contrast != .increased)
                    if state.running {
                        PaperBlossomsClockPrint(shape: face, color: color, isWarning: state.suddenDeath,
                                                placement: style == .inline ? .strip(carriesSecondaryText: true)
                                                                            : .card(countdownTrailing: mirrored))
                    }
                    face.strokeBorder(foreground.opacity(contrast == .increased ? 0.5 : 0.22),
                                      lineWidth: contrast == .increased ? 2 : 1)
                }
        } else if theme == .festivalDeck {
            FestivalDeckPlayerSurface(color: color, cornerRadius: clockCornerRadius)
        } else if theme.isFlowingInk {
            shape.fill(theme.clockSolidSurface(color))
        } else if theme == .feltMeadow {
            FeltControlSurface(color: color, shape: shape, runningClock: state.running, isWarning: state.suddenDeath)
        } else if theme == .christmasKeepsakes {
            ChristmasOrnamentSurface(color: color, role: .clock,
                                     compact: style == .inline || columnCard || narrowFullCard || narrowCompactCard,
                                     clockHighlight: state.running ? (state.suddenDeath ? .warning : .running) : nil)
        } else if theme == .nightGarden {
            NightGardenPaneSurface(color: color, role: .clock, compact: compactNightGardenPane,
                                   highlight: .init(active: state.running, warning: state.suddenDeath))
        } else if showsThemeGlass {
            shape.fill(theme.playerGlassBacking(color))
        } else if theme == .sakuraStream && (reduceTransparency || contrast == .increased) {
            SakuraStreamSolidControlSurface(color: color, cornerRadius: clockCornerRadius,
                                           scheme: colorScheme, contrast: contrast)
        } else if reduceTransparency || contrast == .increased {
            shape.fill(theme.clockSolidSurface(color))
        } else {
            shape.fill(LinearGradient(stops: theme.clockSurfaceStops(color, scheme: colorScheme),
                                      startPoint: .top, endPoint: .bottom))
                .opacity(theme.usesLightSceneSurfaces && style != .inline ? (color == .black ? 0.94 : 0.90) : 1)
                .background {
                    if theme.usesLightSceneSurfaces && style != .inline {
                        shape.fill(.regularMaterial)
                    }
                }
        }
    }

    private var clockOutline: some View {
        ZStack {
            if theme == .reefLight {
                ReefLightClockHighlight(color: color, cornerRadius: clockCornerRadius, isRunning: state.running,
                                        isWarning: state.suddenDeath, plain: reduceTransparency || contrast == .increased)
            } else if theme == .christmasKeepsakes {
                // The running clock carries holly on the wooden corners.
                if !state.running && contrast == .increased {
                    ChristmasOrnamentOutline(role: .clock).strokeBorder(foreground.opacity(0.5), lineWidth: 1)
                }
            } else if theme.isFlowingInk {
                GameDetailMatteClockOutline(color: color, isRunning: state.running,
                                           isWarning: state.suddenDeath, cornerRadius: clockCornerRadius)
            } else if theme == .festivalDeck {
                // The amber rim needs a dark inside edge against ivory, especially
                // when a folded clock has no room for the turn badge.
                let highlight = festivalHighlight
                if highlight == .rim || highlight == .warning {
                    let width: CGFloat = contrast == .increased ? 2.5 : 1.5
                    if color == .white {
                        shape.strokeBorder(theme.clockSolidSurface(.black), lineWidth: width + 1)
                    }
                    shape.strokeBorder(turnOutline, lineWidth: width)
                }
            } else if theme != .goldenCrumb || reduceTransparency || contrast == .increased {
                let highlightsOutline = state.running && theme != .feltMeadow && !theme.usesTintedClockShoulder
                if highlightsOutline && contrast != .increased {
                    shape.strokeBorder(turnGlow.opacity(colorScheme == .dark ? 0.6 : 0.55), lineWidth: 6)
                        .blur(radius: style == .inline ? 6 : (colorScheme == .dark ? 9 : 8))
                }
                shape.strokeBorder(
                    highlightsOutline
                        ? turnOutline.opacity(contrast == .increased ? 1 : (colorScheme == .dark ? 0.85 : 0.7))
                        : (contrast == .increased ? foreground.opacity(0.5) : theme.panelBorder),
                    lineWidth: contrast == .increased ? 2 : 1
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        if style == .inline {
            inlineContent(showsTimeDetail: inlineDetail != .countdownOnly && inlineTimeDetailFits)
            .font(detailFont)
            .opacity(state.paused || (state.notStarted && !state.firstMoveDeadline) ? 0.6 : 1)
            .lineLimit(1)
            // Toolbar space also depends on Back and notification controls.
            // Accept its proposal so the complete time/detail row scales
            // inside the card instead of painting across neighboring buttons.
            .minimumScaleFactor(0.5)
        } else {
            VStack(alignment: alignment, spacing: columnCard ? 1 : 3) {
                if showsRoleName && style != .compact {
                    Text(verbatim: state.roleName).font(smallFont.weight(.semibold))
                }
                if style == .full { header.frame(height: columnCard ? 18 * scale : nil) }
                primaryContent.frame(maxWidth: .infinity, alignment: frameAlignment)
            }
            // A full card can contain a header and two metadata lines. Eight
            // points per edge made SwiftUI shrink the 30pt countdown to fit its
            // 96pt surface; four preserves the type size and centered content.
            // The compact wood block has a deeper lower bevel. Leave a
            // little more room there while keeping the turn badge off the top edge.
            .padding(.top, compactWoodClock ? 3 : 4)
            .padding(.bottom, 4)
            .padding(.vertical, style == .compact ? theme.compactClockBorderAllowance : 0)
        }
    }

    private func inlineContent(showsTimeDetail: Bool) -> some View {
        HStack(spacing: inlineDetail == .macToolbar ? 6 : 4) {
            if inlineDetail == .macToolbar {
                Stone(color: color)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(foreground.opacity(0.5), lineWidth: 0.75))
                    .accessibilityHidden(true)
            }
            if state.isScoring && inlineDetail == .macToolbar {
                scoreValue
                // A toolbar Label can shrink its title to half size even while
                // the other clock has room. Fit the status before the points.
                clockIndicator
                    .labelStyle(.titleAndIcon)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)
            } else if state.isScoring {
                Image(systemName: state.accepted ? "checkmark.circle.fill" : "hourglass")
                    .foregroundStyle(state.accepted ? agreementColor : accent)
                scoreValue
                if let expiration = state.scoringTimeLeft {
                    Text(timeString(timeLeft: expiration)).font(detailFont.monospacedDigit())
                }
                idleConnectionMark
            } else if state.isFinished {
                Text(state.resultTitle).font(mainFont)
                idleConnectionMark
            } else if let deadline = state.autoResign {
                Image(systemName: "bolt.slash")
                    .foregroundStyle(disconnectedColor)
                Text(timeString(timeLeft: deadline)).font(mainFont)
                    .foregroundStyle(disconnectedColor)
                if displaysStatus {
                    if state.reconnecting || state.showsEstimateBadge {
                        statusBadgeSlot
                    } else {
                        Text("Disconnected").font(detailFont)
                            .foregroundStyle(disconnectedColor)
                    }
                } else if state.reconnecting {
                    connectionSpinner
                }
            } else if state.canShowTimer {
                let statusFirst = theme == .koiPond && mirrored
                if statusFirst {
                    turnSlot { inlineTurnIndicator }
                    inlineDetailText(showsTimeDetail: showsTimeDetail)
                }
                inlineValue { clock in countdown(for: clock) }
                    .foregroundStyle(state.suddenDeath ? accent : foreground)
                if !statusFirst {
                    inlineDetailText(showsTimeDetail: showsTimeDetail)
                    turnSlot { inlineTurnIndicator }
                }
            } else {
                Text(state.compactUnavailableTimeText).font(mainFont)
                inlineTurnIndicator
            }
        }
    }

    @ViewBuilder private func inlineDetailText(showsTimeDetail: Bool) -> some View {
        // The pause applies to both clocks. In the Mac toolbar the waiting
        // side carries the reason, leaving the other side room for the turn.
        let sharesPauseReason = inlineDetail == .macToolbar && state.paused && state.isToMove
        if !sharesPauseReason && (showsTimeDetail || !hasOptionalInlineTimeDetail) {
            inlineValue { clock in
                Text(clock.paused ? clock.pauseReason : clock.inlineTimeDetail)
                    .font(inlineDetail == .macToolbar ? .system(size: 10, weight: .medium) : detailFont)
            }
            .layoutPriority(inlineDetail == .macToolbar && hasOptionalInlineTimeDetail ? -1 : 0)
        }
    }

    /// A single native title chip hugs its contents and follows the turn. Fit
    /// its countdown and period slots to either player before choosing a title
    /// variant, so a handoff between a long and a short clock keeps its width.
    @ViewBuilder private func inlineValue<Value: View>(
        @ViewBuilder _ value: (GameDetailClockState) -> Value
    ) -> some View {
        if theme == .koiPond && revealsBothClocks && !cardWidth.isFinite && !state.notStarted && !state.paused {
            let other = GameDetailClockState(game: game, color: color.opponentColor(), clockOverride: clockOverride)
            ZStack(alignment: .leading) {
                if other.canShowTimer && other.autoResign == nil {
                    value(other).hidden().accessibilityHidden(true)
                }
                value(state)
            }
        } else {
            value(state)
        }
    }

    /// Increments and overtime details remain in accessibility and game details
    /// when a one-line chip needs its width for the countdown and current status.
    /// Pause reasons and first-move deadlines are always retained.
    private var hasOptionalInlineTimeDetail: Bool {
        guard !state.paused, !state.firstMoveDeadline else { return false }
        switch game.gameData?.timeControl.system {
        case .ByoYomi, .Fischer, .Canadian: return true
        default: return false
        }
    }

    private var inlineTimeDetailReservation: (maximumTime: Int, labels: [String])? {
        switch game.gameData?.timeControl.system {
        case .ByoYomi(let main, let periods, let period):
            return (max(0, main, period), ["+\(max(1, periods))×", String(localized: "SD")])
        case .Fischer(let initial, let increment, let maximum):
            let duration = increment >= 86_400
                ? durationString(seconds: increment) : timeString(timeLeft: increment)
            return (max(0, initial, increment, maximum), ["+ \(duration)"])
        case .Canadian(let main, let period, let moves):
            return (max(0, main, period), ["+ \(timeString(timeLeft: period))/\(moves)",
                                            String(localized: "\(moves) stones")])
        default: return nil
        }
    }

    /// Decide from the slot and the game's rules, never the current countdown
    /// or badge. A turn, undo request or reconnect must not add/remove metadata
    /// while the same matched pair remains in place.
    private var inlineTimeDetailFits: Bool {
        // A pair of day-and-hour countdowns needs the room for the turn
        // badge. Keep the increment in clock details for both players.
        if inlineDetail == .macToolbar,
           case .Fischer(let initial, let increment, let maximum) = game.gameData?.timeControl.system {
            return max(initial, increment, maximum) < 86_400
        }
        guard cardWidth.isFinite, let reservation = inlineTimeDetailReservation else {
            return true
        }
        let mainFont = UIFont.monospacedDigitSystemFont(ofSize: 15 * scale, weight: .semibold)
        let detailFont = UIFont.systemFont(ofSize: 11 * scale)
        let badgeFont = UIFont.systemFont(ofSize: 12 * scale, weight: .semibold)
        let maximumTime = reservation.maximumTime
        let countdownWidth = GameDetailClockState.widestCountdownSamples(maximumTime: maximumTime).map {
            (timeString(timeLeft: TimeInterval($0)) as NSString).size(withAttributes: [.font: mainFont]).width
        }.max() ?? 0
        let detailWidth = reservation.labels.map {
            ($0 as NSString).size(withAttributes: [.font: detailFont]).width
        }.max() ?? 0
        let statusWidth: CGFloat
        if showsStatus {
            let titles = [String(localized: "Reconnecting…"),
                          String(localized: "Connecting…", comment: "While the app first connects to OGS: a game's clock badge and title capsule, and the connection status in the Activity bar, the Now section, under root titles, in the Activity list and on the moderator cover"),
                          String(localized: "Undo?"),
                          String(localized: "Undo asked"), String(localized: "Passed"),
                          String(localized: "Not started"), String(localized: "To move"),
                          String(localized: "Teammate"), String(localized: "Your move", comment: "Status indicating that it is the player's turn to move."),
                          String(localized: "Their move")]
            let titleWidth = titles.map {
                ($0 as NSString).size(withAttributes: [.font: badgeFont]).width
            }.max() ?? 0
            // The badge already permits 70% text scaling. Reserve every title,
            // spinner/undo icon and disclosure at that supported minimum before
            // removing useful time metadata from a wider one-line clock.
            statusWidth = (titleWidth + 24 * scale) * 0.7 + 12
        } else {
            statusWidth = 12 * scale
        }
        return cardWidth >= ceil(leadingContentPadding + trailingContentPadding
                                 + countdownWidth + detailWidth + statusWidth + 8)
    }

    @ViewBuilder private var inlineTurnIndicator: some View {
        if displaysStatus && !badgeTitle.isEmpty {
            // A status label replaces the running hourglass. Showing both
            // needlessly shrinks the countdown inside a narrow matched chip.
            statusBadgeSlot
        } else if state.reconnecting {
            // Every variant carries a lost connection, the smallest as the
            // badge's spinner beside the countdown.
            connectionSpinner
        } else if state.paused || (inlineDetail == .full && theme != .koiPond) {
            // A chip fitted to its slot reserves no hidden hourglass. While
            // paused, only the side to move shows the pause glyph.
            Image(systemName: state.paused ? "pause.fill" : "hourglass")
                .font(smallFont)
                .opacity(state.paused ? (state.isToMove ? 1 : 0) : (displaysStatus && state.running ? 1 : 0))
                .accessibilityHidden(true)
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            if columnCard {
                // Only the badge: komi has its own line under the time.
                clockIndicator
                Spacer(minLength: 0)
            } else {
                if mirrored { clockIndicator }
                if !mirrored { komiHeader }
                Spacer(minLength: 0)
                if mirrored { komiHeader }
                if !mirrored { clockIndicator }
            }
        }
        .font(detailFont.weight(.medium)).lineLimit(1)
        // Keep the full clock's komi, countdown and footer at the same height
        // when the normal turn capsule appears on the opposite stone.
        .frame(minHeight: theme == .koiPond && !columnCard && displaysStatus && state.canShowTimer
               ? ceil(UIFont.systemFont(ofSize: 12 * scale, weight: .semibold).lineHeight) + 4 : 14)
    }

    @ViewBuilder private var komiHeader: some View {
        if color == .white, let komi = game.gameData?.komi {
            let label = Text("\(gameDetailPoints(komi)) komi")
            if theme == .festivalDeck { label.foregroundStyle(metadataForeground) } else { label }
        }
    }

    @ViewBuilder private var clockIndicator: some View {
        if state.isScoring {
            if state.carriesConnectionStatus {
                // The window's status takes the badge's place, which holds
                // the scoring state while connected; VoiceOver keeps both.
                idleConnectionMark
            } else if state.accepted {
                Label("Accepted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(agreementColor)
            } else if let expiration = state.scoringTimeLeft {
                Label(timeString(timeLeft: expiration), systemImage: "hourglass")
            } else {
                Image(systemName: "hourglass")
            }
        } else if displaysStatus {
            statusBadgeSlot
        } else if state.running && theme != .koiPond {
            Image(systemName: "hourglass").foregroundStyle(accent)
        }
    }

    private func countdown(for clock: GameDetailClockState) -> some View {
        TimerView(timeControl: clock.valueTimeControl, clock: clock.valueClock, player: clock.color,
                  mainFont: mainFont, subFont: style == .inline ? smallFont.monospacedDigit() : detailFont)
    }

    /// Leave room for the normal turn label while its clock is waiting. The stone,
    /// countdown and adjacent period count then stay put when the bamboo changes sides.
    @ViewBuilder private func turnSlot<Mark: View>(@ViewBuilder mark: () -> Mark) -> some View {
        if theme == .koiPond && displaysStatus && !state.paused && !state.notStarted
            && (style != .inline || inlineDetail == .full) {
            ZStack(alignment: mirrored ? .trailing : .leading) {
                ZStack {
                    Text("Passed")
                    if (style != .inline && cardWidth < 125) || game.userStoneColor == nil {
                        Text("To move")
                    } else {
                        if revealsBothClocks || game.userStoneColor == color {
                            Text("Your move", comment: "Status indicating that it is the player's turn to move.")
                            if game.rengo { Text("Teammate") }
                        }
                        if revealsBothClocks || game.userStoneColor != color { Text("Their move") }
                    }
                }
                .font(.system(size: 12 * scale, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, style == .inline ? 2.5 : 6)
                .padding(.vertical, style == .inline ? 0 : 2)
                .hidden()
                .accessibilityHidden(true)
                mark()
            }
        } else {
            mark()
        }
    }

    @ViewBuilder private var primaryContent: some View {
        if state.isScoring {
            VStack(alignment: alignment, spacing: 2) {
                if style == .compact && narrowCompactCard {
                    HStack(spacing: 4) {
                        compactScoringIndicator
                        Spacer(minLength: 0)
                        compactKomi
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if style == .compact && !narrowCompactCard && mirrored {
                        compactScoringIndicator
                        Spacer(minLength: 0)
                    }
                    scoreValue
                    if style == .compact && !narrowCompactCard {
                        compactKomi
                    }
                    if style == .compact && !narrowCompactCard && !mirrored {
                        Spacer(minLength: 0)
                        compactScoringIndicator
                    }
                }
                Text(state.scoreBreakdown)
                    .font(detailFont)
                    .lineLimit(style == .compact ? 1 : nil)
                    .fixedSize(horizontal: false, vertical: true)
            }.lineLimit(1).minimumScaleFactor(0.7)
        } else if state.isFinished {
            VStack(alignment: alignment, spacing: 2) {
                Text(state.resultTitle).font(mainFont)
                detailRow(state.resultDetail)
            }.lineLimit(1).minimumScaleFactor(0.7)
        } else if let deadline = state.autoResign {
            VStack(alignment: alignment, spacing: 2) {
                if style == .compact && narrowCompactCard { compactStatusRow }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "bolt.slash")
                        .font(.system(size: (style == .full ? 18 : 12) * scale, weight: .semibold))
                        .foregroundStyle(disconnectedColor)
                    Text(timeString(timeLeft: deadline)).font(mainFont)
                        .foregroundStyle(disconnectedColor)
                    if style == .compact && !narrowCompactCard { statusBadgeSlot }
                }
                detailRow(String(localized: "Disconnected"), emphasized: true, detailColor: disconnectedColor)
            }.lineLimit(1).minimumScaleFactor(0.7)
        } else if state.canShowTimer {
            VStack(alignment: alignment, spacing: 2) {
                if style == .compact && narrowCompactCard { compactStatusRow }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if style == .compact && !narrowCompactCard && mirrored { compactKomi }
                    if style == .compact && !narrowCompactCard && theme == .koiPond && mirrored {
                        turnSlot { statusBadgeSlot }
                    }
                    if style == .compact && !displaysStatus && state.running && theme != .koiPond {
                        Image(systemName: "hourglass")
                            .font(smallFont).foregroundStyle(accent)
                    }
                    countdown(for: state)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, alignment: frameAlignment)
                    if style == .compact && !narrowCompactCard && (theme != .koiPond || !mirrored) {
                        turnSlot { statusBadgeSlot }
                    }
                    if style == .compact && !narrowCompactCard && !mirrored { compactKomi }
                }
                if columnCard { komiHeader.font(detailFont).lineLimit(1) }
                detailRow(state.paused ? state.pauseReason : (style == .full ? state.fullTimeDetail : state.timeDetail),
                          symbol: state.paused ? "pause.fill" : nil)
            }
            .foregroundStyle(state.suddenDeath ? accent : foreground)
            .opacity(state.paused || (state.notStarted && !state.firstMoveDeadline) ? 0.6 : 1)
            .lineLimit(1)
        } else {
            VStack(alignment: alignment, spacing: 2) {
                if style == .compact && narrowCompactCard { compactStatusRow }
                Text(style == .full ? state.unavailableTimeText : state.compactUnavailableTimeText).font(.system(size: (style == .full ? 20 : 15) * scale))
                if style == .compact && !narrowCompactCard { statusBadgeSlot }
                detailRow("")
            }.lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    /// A narrow chip's first row, laid out on both cards so the time and the
    /// line under it never move when the turn passes (an empty badge alone
    /// would not reserve it). As on a full card's header: White's komi on
    /// the outer side, the badge on the inner (board) side.
    private var compactStatusRow: some View {
        HStack(spacing: 4) {
            if mirrored { statusBadgeSlot } else { compactKomi }
            Spacer(minLength: 0)
            if mirrored { compactKomi } else { statusBadgeSlot }
        }
        .frame(height: (compactWoodClock ? 16 : 18) * scale)
    }

    private var scoreValue: Text {
        let score = Text(verbatim: state.scoreValue).font(mainFont)
        if state.score == nil { return score }
        let points = Text(" pts").font(detailFont).foregroundColor(foreground.opacity(0.75))
        return Text("\(score)\(points)")
    }

    private var compactScoringIndicator: some View {
        HStack(spacing: 3) {
            Image(systemName: state.accepted ? "checkmark.circle.fill" : "hourglass")
                .foregroundStyle(state.accepted ? agreementColor : accent)
            if let expiration = state.scoringTimeLeft {
                Text(timeString(timeLeft: expiration)).monospacedDigit()
            }
        }.font(detailFont).fixedSize()
    }

    @ViewBuilder private var compactKomi: some View {
        if !dynamicTypeSize.isAccessibilitySize {
            komiHeader.font(detailFont).fixedSize()
        }
    }

    @ViewBuilder private func detailRow(_ detail: String, symbol: String? = nil, emphasized: Bool = false,
                                       detailColor: Color? = nil) -> some View {
        if columnCard {
            Group {
                if let detailColor {
                    tintedCompactDetail(detail, tint: detailColor)
                } else {
                    metadataLine(compactDetail(detail), symbol: symbol)
                }
            }
            .font(detailFont.weight(emphasized ? .semibold : .regular))
            // The card's own foreground: a nil colour would reset the line to
            // the system primary (black on the black card, white on white in
            // dark mode). A tinted detail keeps its tint on its own segment.
            .foregroundColor(metadataForeground)
            // v149: a second line rather than an ellipsis (German), still
            // with the 75% minimum scale.
            .lineLimit(columnDetailLayout.wraps ? 2 : 1).minimumScaleFactor(0.75)
        } else if style == .compact {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: alignment, spacing: 0) {
                    metadataLine(detail, symbol: symbol).foregroundColor(detailColor ?? metadataForeground)
                    captures
                }
                .font(.system(size: 13 * scale))
            } else {
                Group {
                    if let detailColor {
                        tintedCompactDetail(detail, tint: detailColor)
                    } else {
                        metadataLine(compactDetail(detail), symbol: symbol)
                    }
                }
                    .foregroundColor(metadataForeground)
                    .lineLimit(columnDetailLayout.wraps ? 2 : 1).minimumScaleFactor(0.75)
                    .font(detailFont.weight(emphasized ? .semibold : .regular))
            }
        } else if narrowFullCard {
            VStack(alignment: alignment, spacing: 0) {
                metadataLine(detail, symbol: symbol).fontWeight(emphasized ? .semibold : .regular)
                    .foregroundColor(detailColor ?? metadataForeground)
                captures
            }.font(detailFont)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    if mirrored { captures.fixedSize() }
                    if mirrored { Spacer(minLength: 0) }
                    metadataLine(detail, symbol: symbol).fontWeight(emphasized ? .semibold : .regular).fixedSize()
                        .foregroundColor(detailColor ?? metadataForeground)
                    if !mirrored { Spacer(minLength: 0) }
                    if !mirrored { captures.fixedSize() }
                }
                VStack(alignment: alignment, spacing: 0) {
                    metadataLine(detail, symbol: symbol).fontWeight(emphasized ? .semibold : .regular)
                        .foregroundColor(detailColor ?? metadataForeground)
                    captures
                }
            }
            .font(detailFont)
        }
    }

    private func metadataLine(_ detail: String, symbol: String?) -> some View {
        // A two-line detail keeps its pause symbol on the first line.
        HStack(alignment: columnDetailLayout.wraps ? .firstTextBaseline : .center, spacing: 3) {
            if let symbol { Image(systemName: symbol) }
            Text(verbatim: detail)
        }
        .multilineTextAlignment(mirrored ? .trailing : .leading)
    }

    /// " · " between the parts; a column line split at it breaks after the
    /// dot, so the periods (or note) and the captures each stay whole.
    private var compactDetailSeparator: String {
        columnDetailLayout == .splitAtSeparator ? " ·\n" : " · "
    }

    private func compactDetail(_ detail: String) -> String {
        let captures = String(localized: "\(state.captures) captures")
        let parts = mirrored ? [captures, detail] : [detail, captures]
        return parts.filter { !$0.isEmpty }.joined(separator: compactDetailSeparator)
    }

    private func tintedCompactDetail(_ detail: String, tint: Color) -> Text {
        let captures = String(localized: "\(state.captures) captures")
        let detailText = Text(verbatim: detail).foregroundColor(tint)
        let capturesText = Text(verbatim: mirrored ? captures + compactDetailSeparator
                                                   : compactDetailSeparator + captures)
        return mirrored ? Text("\(capturesText)\(detailText)") : Text("\(detailText)\(capturesText)")
    }

    private var captureCount: Text {
        let label = Text("\(state.captures) captures")
        return theme == .festivalDeck ? label.foregroundColor(metadataForeground) : label
    }

    @ViewBuilder private var captures: some View {
        if style == .compact && dynamicTypeSize.isAccessibilitySize
            && showsRoleName && game.userStoneColor == color {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(state.roleName).font(.system(size: 11 * scale, weight: .medium))
                Spacer(minLength: 2)
                captureCount
            }
        } else {
            captureCount
        }
    }
}

private struct GameDetailClearGlass: ViewModifier {
    let shape: RoundedRectangle
    let enabled: Bool
    /// Regular glass in this tint; nil keeps clear glass over a solid fill.
    var tint: Color? = nil
    var interactive = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(iOS 26, *), enabled {
            if let tint {
                content.glassEffect(.regular.tint(tint).interactive(interactive && !reduceMotion), in: shape)
            } else {
                content.glassEffect(.clear.interactive(interactive && !reduceMotion), in: shape)
            }
        } else {
            content
        }
    }
}

struct GameDetailPlayerIdentity: View {
    /// Match the uncapped semantic name/rank fonts when reserving a footer.
    /// Accessibility sizes use a fixed 64 pt row with capped text.
    static func rowHeight(dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return accessibilityRowHeight }
        let traits = identityTraits(dynamicTypeSize)
        let name = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
        let rank = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
        return ceil(max(44, name.lineHeight + rank.lineHeight + 1) + 8)
    }

    /// A row chip in a short column (iPhone landscape): its name may take
    /// two lines, which the layout reserves.
    static func twoLineRowHeight(dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return accessibilityRowHeight }
        let traits = identityTraits(dynamicTypeSize)
        let name = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
        let rank = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
        return ceil(max(44, name.lineHeight * 2 + rank.lineHeight + 1) + 8)
    }

    /// Reserve both permitted name lines, so long names cannot move the board.
    static func columnHeight(dynamicTypeSize: DynamicTypeSize,
                             avatarSize: CGFloat = 52, padding: CGFloat = 8) -> CGFloat {
        let traits = identityTraits(dynamicTypeSize)
        let name = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
        let rank = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
        return ceil(max(44, avatarSize) + 8
                    + max(44, name.lineHeight * 2 + rank.lineHeight + 1) + padding * 2)
    }

    /// Duo Closed landscape's 126 pt column chip: a 32 pt avatar over the
    /// name and rank on one line each, 5 pt padding, 6 pt between. Without
    /// its second line (v149: ranks hidden, or the column's cards wrap) the
    /// chip is the avatar and the name only.
    static func compactColumnHeight(dynamicTypeSize: DynamicTypeSize, secondLine: Bool = true) -> CGFloat {
        let traits = identityTraits(dynamicTypeSize)
        let name = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
        let rank = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
        return ceil(5 + 32 + 6 + name.lineHeight + (secondLine ? 1 + rank.lineHeight : 0) + 5)
    }

    /// Whether a chip has a second line to show: the rank, unless ranks are
    /// hidden, or a Rengo team's Next and team size.
    static func hasSecondLine(game: Game, color: StoneColor, hidesRank: Bool) -> Bool {
        if !hidesRank && game.currentPlayer(with: color) != nil { return true }
        guard game.rengo else { return false }
        let teamSize = (game.orderedRengoTeam[color] ?? game.gameData?.rengoTeams?[color] ?? []).count
        return !GameDetailClockState(game: game, color: color).isFinished || teamSize > 1
    }

    /// The column's two chips share one height: either has a second line.
    static func columnChipsHaveSecondLine(game: Game, hidesRank: Bool) -> Bool {
        hasSecondLine(game: game, color: .black, hidesRank: hidesRank)
            || hasSecondLine(game: game, color: .white, hidesRank: hidesRank)
    }

    private static let accessibilityRowHeight: CGFloat = 64

    private static func identityTraits(_ dynamicTypeSize: DynamicTypeSize) -> UITraitCollection {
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
        return UITraitCollection(preferredContentSizeCategory: category)
    }

    @ObservedObject var game: Game
    var color: StoneColor
    var vertical = false
    var facesBoard = false
    var navigationHeader = false
    var compactHeader = false
    var avatarOnly = false
    var columnAvatarSize: CGFloat = 52
    var columnPadding: CGFloat = 8
    /// Duo Closed landscape's column: one compact chip that opens the
    /// profile, on the board side (right) whichever corner it is.
    var compactColumn = false
    /// v149: the column chip's second line (rank, Rengo's Next). The layout
    /// drops it on both chips when the cards wrap, or when it has nothing.
    var columnSecondLine = true
    /// A row chip in a short column, whose name may take two lines.
    var wrapsName = false
    /// Toolbar clocks leave their capture counts on the Mac's player chips.
    var showsCaptures = false
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.surroundTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @State private var showsTeam = false
    #if DEBUG && MAIN_APP
    @State private var nameWidths = (shown: CGFloat(0), ideal: CGFloat(0))
    @State private var columnWidths = (column: CGFloat(0), secondLine: CGFloat(0), chip: CGFloat(0), chipHeight: CGFloat(0))
    #endif

    private var player: OGSUser? { game.currentPlayer(with: color) }
    private var team: [OGSUser] { game.orderedRengoTeam[color] ?? game.gameData?.rengoTeams?[color] ?? [] }
    private var secondaryColor: Color {
        theme.identitySecondary(color)
    }
    private var nameColor: Color { roleColor(player) }
    private var macPlayerChip: Bool {
        #if targetEnvironment(macCatalyst)
        return !vertical && !navigationHeader && !compactHeader && !avatarOnly
        #else
        return false
        #endif
    }
    /// The Mac's 44 pt chip includes both 4 pt insets.
    private var targetHeight: CGFloat { macPlayerChip ? 36 : 44 }
    /// A row chip at accessibility sizes: 44 pt avatar, 22/20 pt text, 64 pt row.
    private var accessibleRow: Bool {
        !vertical && !navigationHeader && !compactHeader && dynamicTypeSize.isAccessibilitySize
    }

    private func roleColor(_ player: OGSUser?) -> Color {
        guard let player else { return secondaryColor }
        return theme.roleColor(for: player, on: color)
    }

    var body: some View {
        Group {
            if game.rengo {
                Button { showsTeam = true } label: { identityContent.frame(minHeight: targetHeight).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: team.map { $0.usernameAndRank(hidesRank: hidesRank) }.joined(separator: ", ")))
                    .accessibilityValue(Text("Next: \(player?.username ?? "—")"))
                    .accessibilityHint("Shows team turn order")
            } else {
                identityContent
            }
        }
        .padding(.trailing, theme == .paperBlossoms
                 ? max(0, PaperBlossomsControlShape.contentClearance(compact: compactPaperCorner) - chipPadding) : 0)
        .padding(chipPadding)
        .frame(minHeight: 44)
        // Paint the whole two-line reservation, keeping unused name space
        // inside the identity instead of enlarging its gap to the clock.
        .frame(height: vertical ? (compactColumn ? Self.compactColumnHeight(dynamicTypeSize: dynamicTypeSize,
                                                                            secondLine: columnSecondLine)
                                   : Self.columnHeight(dynamicTypeSize: dynamicTypeSize,
                                                       avatarSize: columnAvatarSize,
                                                       padding: columnPadding)) : nil,
               alignment: isBottomRightPlayer ? .bottom : .top)
        .background {
            // This background is part of the glass's foreground content, so
            // native glass cannot cover the light and names remain above it.
            if !navigationHeader && !avatarOnly && theme != .summitMist && theme != .dahliaNursery {
                ChristmasKeepsakesSurfaceLighting(profile: showsThemeGlass
                    ? (color == .white ? .ivoryGlassCard : .glassCard) : .pigmentCard)
                    .clipShape(RoundedRectangle(cornerRadius: chipCornerRadius))
            }
        }
        .background {
            if theme == .koiPond {
                KoiPondPebbleChip(color: color, cornerRadius: chipCornerRadius)
            } else if theme == .goldenCrumb {
                GoldenCrumbCookieSurface(color: color, cornerRadius: chipCornerRadius,
                                         edgeClearance: max(2, chipPadding))
            } else if theme == .summitMist {
                SummitMistControlSurface(color: color, cornerRadius: chipCornerRadius,
                                         compact: true)
            } else if theme == .dahliaNursery {
                DahliaNurseryControlSurface(color: color, cornerRadius: chipCornerRadius,
                                           compact: true, role: .identity,
                                           reliefOnLeadingEdge: identityAlignment == .trailing)
            } else if theme == .reefLight {
                ReefLightShellSurface(color: color, cornerRadius: chipCornerRadius, role: .player,
                                      compact: navigationHeader || compactHeader || compactColumn || avatarOnly,
                                      shellOnLeading: shellOnLeading, hairlineOnly: avatarOnly)
            } else if theme == .whittledWoodland {
                WhittledWoodlandControlSurface(color: color, cornerRadius: chipCornerRadius, isIdentity: true)
            } else if theme == .frostPine {
                FrostPineWoodPlateSurface(color: color, cornerRadius: chipCornerRadius, role: .player,
                                         compact: navigationHeader || compactHeader || avatarOnly || compactColumn)
            } else if theme == .paperBlossoms {
                PaperBlossomsControlSurface(color: color, cornerRadius: chipCornerRadius,
                                            compact: compactPaperCorner)
                    .overlay {
                        PaperBlossomsIdentityOutline(color: color, cornerRadius: chipCornerRadius,
                                                     compact: compactPaperCorner)
                    }
            } else if theme == .festivalDeck {
                FestivalDeckPlayerSurface(color: color, cornerRadius: chipCornerRadius)
            } else if theme.isFlowingInk {
                RoundedRectangle(cornerRadius: chipCornerRadius)
                    .fill(theme.clockSolidSurface(color))
                    .overlay {
                        RoundedRectangle(cornerRadius: chipCornerRadius)
                            .strokeBorder(theme.identityChipBorder(color), lineWidth: 1)
                    }
            } else if theme == .feltMeadow {
                FeltControlSurface(color: color, shape: RoundedRectangle(cornerRadius: chipCornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: chipCornerRadius)
                            .strokeBorder(theme.identityChipBorder(color), lineWidth: 1)
                    }
            } else if theme == .christmasKeepsakes {
                ChristmasOrnamentSurface(color: color, role: .player,
                                        compact: navigationHeader || compactHeader || avatarOnly || vertical)
            } else if theme == .nightGarden {
                NightGardenPaneSurface(color: color, role: .player,
                                       compact: navigationHeader || compactHeader || avatarOnly || vertical)
            } else if theme == .sakuraStream && (reduceTransparency || contrast == .increased) {
                SakuraStreamSolidControlSurface(color: color, cornerRadius: chipCornerRadius,
                                               scheme: colorScheme, contrast: contrast)
            } else if showsThemeGlass {
                RoundedRectangle(cornerRadius: chipCornerRadius)
                    .fill(theme.playerGlassBacking(color))
            } else {
                let translucentScene = theme.usesLightSceneSurfaces && !navigationHeader
                    && !reduceTransparency && contrast != .increased
                RoundedRectangle(cornerRadius: chipCornerRadius)
                    .fill(LinearGradient(colors: theme.identityChipColors(color), startPoint: .top, endPoint: .bottom))
                    .opacity(translucentScene ? (color == .black ? 0.94 : 0.90) : 1)
                    .background {
                        if translucentScene {
                            RoundedRectangle(cornerRadius: chipCornerRadius).fill(.regularMaterial)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: chipCornerRadius)
                            .strokeBorder(theme.identityChipBorder(color), lineWidth: 1)
                    }
            }
        }
        .overlay {
            if theme == .sakuraStream && showsThemeGlass {
                SakuraStreamGlassEtching(color: color, cornerRadius: chipCornerRadius, role: .player,
                                         compact: compactHeader || avatarOnly || compactColumn)
            }
        }
        // The avatar and name are the chip's buttons; the glass itself
        // stays still.
        .modifier(GameDetailClearGlass(shape: RoundedRectangle(cornerRadius: chipCornerRadius),
                                       enabled: showsThemeGlass,
                                       tint: theme.identityGlassTint(color), interactive: false))
        .foregroundStyle(theme.identityForeground(color))
        #if DEBUG && MAIN_APP
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            columnWidths.chip = $0.width
            columnWidths.chipHeight = $0.height
        }
        #endif
        .popover(isPresented: $showsTeam) {
            GameDetailTeamDetails(game: game, color: color)
        }
        #if DEBUG && MAIN_APP
        .overlay(alignment: .topLeading) {
            if SurroundUITestContract.isEnabled && !navigationHeader && !avatarOnly {
                // Text truncation has no accessibility signal; compare the
                // name's laid-out width with its single-line ideal.
                Color.clear.frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "Identity name fit"))
                    .accessibilityIdentifier("game.identity.nameFit.\(color == .black ? "black" : "white")")
                    .accessibilityValue(Text(verbatim: String(format: "%@ shown=%.1f ideal=%.1f column=%.1f line2=%.1f chip=%.1f height=%.1f secondLine=%@",
                        nameWidths.shown + 0.5 >= nameWidths.ideal ? "full"
                            : (nameLines == 1 && nameWidths.shown + 0.5 >= nameWidths.ideal * Self.nameMinimumScale ? "scaled"
                               : (nameLines == 2 && (nameWidths.shown + 0.5) * 2 >= nameWidths.ideal ? "wrapped" : "truncated")),
                        nameWidths.shown, nameWidths.ideal,
                        columnWidths.column, columnWidths.secondLine, columnWidths.chip, columnWidths.chipHeight,
                        Self.hasSecondLine(game: game, color: color, hidesRank: hidesRank)
                            && (!compactColumn || columnSecondLine) ? "yes" : "no")))
            }
        }
        #endif
    }

    private var chipCornerRadius: CGFloat { compactColumn ? 9 : (vertical ? 12 : 10) }
    /// Put the shell detail opposite the avatar. Navigation headers always
    /// lead with it, and stacked layouts align it with the identity text.
    private var shellOnLeading: Bool {
        !navigationHeader && (vertical ? identityAlignment == .trailing : !avatarLeads)
    }
    private var compactPaperCorner: Bool { !vertical || compactColumn || navigationHeader || compactHeader || avatarOnly }
    private var chipPadding: CGFloat {
        vertical ? (compactColumn ? 5 : columnPadding) : (compactHeader ? 0 : (accessibleRow ? 6 : 4))
    }

    /// Scene chips in a glass theme; the navigation header sits on the bar's
    /// glass, and accessibility settings keep the solid chip.
    private var showsThemeGlass: Bool {
        guard theme.allowsGlassOnPlayerSurfaces, theme.usesGlassControls, !navigationHeader,
              !reduceTransparency, contrast != .increased else {
            return false
        }
        if #available(iOS 26, *) { return true }
        return false
    }

    private static let nameMinimumScale: CGFloat = 0.9

    /// A name in a short column may break anywhere (canvas). A break
    /// opportunity after every character keeps the system from hyphenating
    /// a username, which would show a "-" that is not part of it.
    private var displayedName: String {
        let name = player?.username ?? "—"
        guard wrapsName && !vertical else { return name }
        return name.map(String.init).joined(separator: "\u{200B}")
    }
    private var nameLines: Int { (vertical && !compactColumn) || (wrapsName && !vertical) ? 2 : 1 }

    private var nameFont: Font {
        if accessibleRow { return .system(size: 22, weight: .semibold) }
        if macPlayerChip { return .system(size: 13, weight: .semibold) }
        return (vertical ? Font.subheadline : .callout).weight(.semibold)
    }

    private var detailFont: Font {
        if accessibleRow { return .system(size: 20) }
        return macPlayerChip ? .system(size: 11) : .footnote
    }

    @ViewBuilder private var identityContent: some View {
        if navigationHeader {
            HStack(spacing: 4) {
                profilePart(isAvatar: true) { avatar }
                profilePart(isAvatar: false) { identityText }
            }
        } else {
            chip
        }
    }

    @ViewBuilder private var chip: some View {
        if vertical && compactColumn {
            wholeChipProfile {
                VStack(alignment: .trailing, spacing: 6) {
                    if !isBottomRightPlayer { avatar }
                    stackedIdentityText
                    if isBottomRightPlayer { avatar }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else if vertical {
            VStack(alignment: identityAlignment, spacing: 8) {
                if !isBottomRightPlayer {
                    profilePart(isAvatar: true) { avatar }
                }
                profilePart(isAvatar: false) { identityText }
                if isBottomRightPlayer {
                    profilePart(isAvatar: true) { avatar }
                }
            }
            .frame(maxWidth: .infinity, alignment: identityFrameAlignment)
        } else {
            HStack(spacing: 4) {
                if avatarLeads { profilePart(isAvatar: true) { avatar } }
                // The name is laid out first, whichever side the avatar is
                // on. A Rengo chip's second line cannot shrink, so HStack
                // otherwise split the width evenly with a trailing avatar and
                // truncated your name beside free space (live Beta "hakho…").
                if !avatarOnly { profilePart(isAvatar: false) { identityText }.layoutPriority(1) }
                if !avatarLeads { profilePart(isAvatar: true) { avatar } }
            }
        }
    }

    /// The compact column chip is small enough to be one target.
    @ViewBuilder private func wholeChipProfile<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if !game.rengo, let player, player.id > 0, let openPlayerProfile {
            Button { openPlayerProfile(player) } label: { content().contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help(Text("View \(player.username)’s profile"))
                .accessibilityLabel(Text("View \(player.username)’s profile"))
                .accessibilityValue(Text(verbatim: player.usernameAndRank(hidesRank: hidesRank)))
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileBannerAvatarEntry(player.id))
        } else {
            content()
        }
    }

    private var isBottomRightPlayer: Bool { color == (game.userStoneColor ?? .white) }
    private var avatarLeads: Bool { facesBoard ? isBottomRightPlayer : !isBottomRightPlayer }
    private var identityAlignment: HorizontalAlignment {
        if compactColumn { return .trailing }
        if vertical || facesBoard { return isBottomRightPlayer ? .leading : .trailing }
        return isBottomRightPlayer ? .trailing : .leading
    }
    private var identityFrameAlignment: Alignment { identityAlignment == .trailing ? .trailing : .leading }

    @ViewBuilder private var identityText: some View {
        if compactHeader {
            HStack(spacing: 4) {
                Text(verbatim: player?.username ?? "—")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(nameColor)
                    .lineLimit(1).truncationMode(.tail)
                    .minimumScaleFactor(Self.nameMinimumScale)
                if !hidesRank, let player {
                    Text(verbatim: player.formattedRank)
                        .font(.footnote).foregroundStyle(secondaryColor).fixedSize()
                }
                if game.rengo, team.count > 1 {
                    Text(verbatim: "+\(team.count - 1)")
                        .font(.footnote).foregroundStyle(secondaryColor).fixedSize()
                }
            }
            .padding(theme == .whittledWoodland && !avatarLeads ? .leading : .trailing, 6)
        } else {
            stackedIdentityText
        }
    }

    private var stackedIdentityText: some View {
        VStack(alignment: identityAlignment, spacing: macPlayerChip ? 2 : 1) {
            Text(verbatim: displayedName)
                .font(nameFont)
                .foregroundStyle(nameColor)
                .lineLimit(nameLines)
                .truncationMode(.tail)
                // A one-line name in a full row gives a little size before
                // it truncates; a two-line name wraps instead.
                .minimumScaleFactor(nameLines == 1 ? Self.nameMinimumScale : 1)
                // A short column reserves both lines; a stack must not
                // offer this chip less height before it wraps.
                .fixedSize(horizontal: false, vertical: wrapsName && !vertical)
                .accessibilityLabel(Text(verbatim: player?.username ?? "—"))
                .multilineTextAlignment(identityAlignment == .trailing ? .trailing : .leading)
                #if DEBUG && MAIN_APP
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { nameWidths.shown = $0 }
                .background(alignment: .leading) {
                    if SurroundUITestContract.isEnabled {
                        Text(verbatim: player?.username ?? "—").font(nameFont)
                            .fixedSize().hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { nameWidths.ideal = $0 }
                    }
                }
                #endif
            // Captures can still occupy the second line with ranks hidden.
            // Omit the whole line when none of its parts are visible.
            let hasRankOrTeam = Self.hasSecondLine(game: game, color: color, hidesRank: hidesRank)
            let hasCaptures = macPlayerChip && showsCaptures
            if (hasRankOrTeam || hasCaptures) && (!compactColumn || columnSecondLine) {
                HStack(spacing: 4) {
                    if !hidesRank, let player {
                        Text(verbatim: player.formattedRank).fixedSize()
                    }
                    if game.rengo {
                        // "Next" names the team's coming player; a finished game has none.
                        if !GameDetailClockState(game: game, color: color).isFinished {
                            Text("Next").fixedSize()
                        }
                        if team.count > 1 {
                            Label("+\(team.count - 1)", systemImage: "person.fill")
                                .font(.caption2.weight(.semibold)).fixedSize()
                                .padding(.horizontal, 4).padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    if hasCaptures {
                        if hasRankOrTeam { Text(verbatim: "·") }
                        Text("\(GameDetailClockState(game: game, color: color).captures) captures")
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .accessibilityIdentifier("game.mac.captures.\(color == .black ? "black" : "white")")
                    }
                }.font(detailFont).foregroundStyle(secondaryColor)
                #if DEBUG && MAIN_APP
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidths.secondLine = $0 }
                #endif
            }
        }
        #if DEBUG && MAIN_APP
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidths.column = $0 }
        #endif
        .padding(.horizontal, vertical ? 0 : 4)
    }

    private var avatar: some View {
        let size: CGFloat = vertical ? columnAvatarSize : (compactHeader || macPlayerChip ? 32 : (accessibleRow ? 44 : 40))
        return ZStack {
            if game.rengo, team.count > 1 {
                framedAvatar(team[1], size: size)
                    .offset(x: -6, y: -4)
            }
            framedAvatar(player, size: size)
        }.frame(width: game.rengo ? size + 6 : size, height: size)
    }

    private func framedAvatar(_ player: OGSUser?, size: CGFloat) -> some View {
        let rim = RoundedRectangle(cornerRadius: 6)
        let initials = theme == .festivalDeck
            ? (fill: theme.identityForeground(color), ink: theme.clockSolidSurface(color)) : nil
        return GameDetailAvatar(player: player, size: size, initialColors: initials)
            .overlay {
                if theme == .whittledWoodland && contrast != .increased {
                    // The top wall of the recess is in shadow; its lower lip catches light.
                    rim.inset(by: -0.75)
                        .strokeBorder(LinearGradient(colors: [.black.opacity(0.8), .black.opacity(0.55),
                                                              .white.opacity(color == .black ? 0.28 : 0.6)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 2)
                } else if theme != .festivalDeck || contrast == .increased {
                    rim.strokeBorder(roleColor(player), lineWidth: 2)
                }
            }
    }

    @ViewBuilder private func profilePart<Content: View>(isAvatar: Bool, @ViewBuilder content: () -> Content) -> some View {
        if !game.rengo, let player, player.id > 0, let openPlayerProfile {
            Button { openPlayerProfile(player) } label: { content().contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .frame(minWidth: isAvatar ? targetHeight : 0, minHeight: targetHeight)
                .help(Text("View \(player.username)’s profile"))
                .accessibilityLabel(Text("View \(player.username)’s profile"))
                .accessibilityValue(Text(verbatim: player.usernameAndRank(hidesRank: hidesRank)))
                .accessibilityIdentifier(isAvatar
                    ? SurroundUITestContract.AccessibilityID.profileBannerAvatarEntry(player.id)
                    : SurroundUITestContract.AccessibilityID.profileBannerNameEntry(player.id))
        } else {
            content()
        }
    }
}

private struct GameDetailAvatar: View {
    let player: OGSUser?
    let size: CGFloat
    var initialColors: (fill: Color, ink: Color)? = nil
    var body: some View {
        Group {
            if initialColors != nil && player?.icon == nil && player?.iconUrl == nil {
                placeholder
            } else {
                #if DEBUG && MAIN_APP
                if SurroundUITestContract.gameDetailDesignArtboard != nil, let player {
                    GameDetailDesignAvatar(player: player, size: size)
                } else if (SurroundUITestContract.isCapturingAppStoreScreenshots || OGSService.previewOpeningEnabled), let player {
                    AppStoreScreenshotAvatar(player: player, size: size)
                } else {
                    remoteAvatar
                }
                #else
                remoteAvatar
                #endif
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }
    private var remoteAvatar: some View {
        AsyncImage(url: player?.iconURL(ofSize: Int(size * 2))) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            initialColors?.fill ?? (player?.uiColor ?? .gray).opacity(0.22)
            let letter = Text(verbatim: String(player?.username.prefix(1) ?? "?"))
                .font(.system(size: size * 0.44, weight: .semibold))
            if let initialColors {
                letter.textCase(.uppercase).foregroundStyle(initialColors.ink)
            } else {
                letter
            }
        }
    }
}

#if DEBUG && MAIN_APP
/// Bundled avatar data for the opt-in design fixture, with no remote image load.
private struct GameDetailDesignAvatar: View {
    let player: OGSUser
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var fill: Color {
        let rgb: (Double, Double, Double)
        switch player.username {
        case "tenuki_tom", "the_extremely_patient_kibitzer": rgb = (63, 95, 143)
        case "kosumi", "sabaki_and_shinogi_forever": rgb = (154, 75, 44)
        case "shusaku_fan": rgb = (47, 107, 79)
        case "honinbo_jr": rgb = (122, 78, 154)
        case "bob_k": rgb = (47, 127, 127)
        case "carol": rgb = (181, 101, 29)
        case "dave": rgb = (94, 127, 58)
        case "emma": rgb = (138, 79, 140)
        default: rgb = (128, 128, 128)
        }
        return Color(red: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(fill)
            .overlay {
                Text(verbatim: player.username.prefix(1).uppercased())
                    .font(.system(size: (size * 0.42).rounded(), weight: .semibold))
                    .foregroundStyle(.white)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(colorScheme == .dark
                        ? Color(red: 72 / 255, green: 72 / 255, blue: 74 / 255)
                        : Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255), lineWidth: 1)
            }
            .frame(width: size, height: size)
    }
}
#endif

/// Popovers anchored to the tapped clock or team, on every device. An opaque
/// surface keeps text readable above the board's high-contrast grid and
/// stones; glass let both show through. Content scrolls only when the window
/// cannot fit it. A tap outside, or the escape gesture, closes it.
private struct GameDetailOpaquePopover: ViewModifier {
    let identifier: String

    func body(content: Content) -> some View {
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView { content }
        }
        .frame(width: 340)
        .background(GameDetailAppearance.panel)
        .presentationBackground(GameDetailAppearance.panel)
        .presentationCompactAdaptation(.popover)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

private struct GameDetailTeamDetails: View {
    @ObservedObject var game: Game
    let color: StoneColor
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: GameDetailTeamRows.title(game: game, color: color)).font(.headline)
                Spacer(minLength: 0)
                Text("Turn order").font(.caption).gameDetailSecondaryText()
            }
            .padding(.bottom, 8)
            Divider()
            GameDetailTeamRows(game: game, color: color, onSelect: openPlayerProfile.map { open in
                { player in
                    dismiss()
                    open(player)
                }
            })
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .modifier(GameDetailOpaquePopover(identifier: "game.team.details"))
    }
}

/// A Rengo team in turn order: the team's next player first, marked Next,
/// and you marked You (one "You · next" pill when you are next). A finished
/// game has no next player. Shared by the team popover and game details.
private struct GameDetailTeamRows: View {
    @Environment(\.surroundTheme) private var theme
    @ObservedObject var game: Game
    let color: StoneColor
    var onSelect: ((OGSUser) -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(.hidesRank) private var hidesRank: Bool
    private var team: [OGSUser] { game.orderedRengoTeam[color] ?? game.gameData?.rengoTeams?[color] ?? [] }

    static func title(game: Game, color: StoneColor) -> String {
        let side = color == .black ? String(localized: "Black") : String(localized: "White")
        return color == game.userStoneColor
            ? String(localized: "Your team · \(side)") : String(localized: "\(side) team")
    }

    var body: some View {
        let finished = GameDetailClockState(game: game, color: color).isFinished
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(team.enumerated()), id: \.element.id) { index, player in
                Button {
                    onSelect?(player)
                } label: {
                    HStack(spacing: 10) {
                        Text(verbatim: String(index + 1))
                            .font(.caption.monospacedDigit()).gameDetailSecondaryText()
                            .frame(minWidth: 18)
                        ZStack(alignment: .bottomTrailing) {
                            GameDetailAvatar(player: player, size: 32)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(gameDetailProfileColor(player, dark: colorScheme == .dark), lineWidth: 2)
                                }
                            Stone(color: color, shadowRadius: 0)
                                .frame(width: 11, height: 11).offset(x: 3, y: 2)
                        }
                        let name = Text(verbatim: player.username).fontWeight(.semibold)
                            .foregroundColor(gameDetailProfileColor(player, dark: colorScheme == .dark))
                        let rank = Text(verbatim: hidesRank ? "" : " [\(player.formattedRank)]")
                            .foregroundColor(theme.detailSecondaryForeground)
                        Text("\(name)\(rank)")
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        let isNext = index == 0 && !finished
                        let isYou = player.id == game.ogs?.user?.id
                        if isNext && isYou {
                            teamBadge("You · next", prominent: true)
                        } else if isNext {
                            teamBadge("Next", prominent: true)
                        } else if isYou {
                            teamBadge("You", prominent: false)
                        }
                    }.frame(minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(onSelect == nil || player.id <= 0)
                if index < team.count - 1 { Divider() }
            }
        }
    }

    private func teamBadge(_ title: LocalizedStringKey, prominent: Bool) -> some View {
        Text(title).font(.caption2.bold())
            .foregroundStyle(prominent ? Color.accentColor : theme.detailSecondaryForeground)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(prominent ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.1), in: Capsule())
    }
}

private struct GameDetailClockDetails: View {
    @ObservedObject var game: Game
    var showsClocks = false
    var clockOverride: OGSClock?
    var isConnected = true
    var recoversConnection = true
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        GameDetailInformationContent(game: game, showsClocks: showsClocks,
                                     clockOverride: clockOverride, isConnected: isConnected,
                                     recoversConnection: recoversConnection)
            .padding(18)
            .modifier(GameDetailOpaquePopover(identifier: "game.details"))
            .environment(\.openPlayerProfile, openPlayerProfile.map { action in
                { player in dismiss(); action(player) }
            })
    }
}

/// The same complete game details as the clock sheet, available in Book's
/// otherwise empty information pane. Long titles and accessibility text scroll.
struct GameDetailInformationCard: View {
    @ObservedObject var game: Game
    let reservesVisibleCard: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                GameDetailInformationContent(game: game,
                    columns: geometry.size.width >= 560 && !dynamicTypeSize.isAccessibilitySize)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GameDetailAppearance.panel, in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(GameDetailAppearance.panelBorder) }
                    .sceneControlReservation(reservesVisibleCard)
                    .modifier(SummitMistAtmosphereExclusion(cornerRadius: 14))
            }
        }
        .accessibilityIdentifier("game.information")
    }
}

private struct GameDetailInformationContent: View {
    @Environment(\.surroundTheme) private var theme
    @ObservedObject var game: Game
    var columns = false
    var showsClocks = false
    var clockOverride: OGSClock?
    var isConnected = true
    var recoversConnection = true
    @Environment(\.openPlayerProfile) private var openPlayerProfile
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @State private var selectedTeam: StoneColor?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            title
            if game.gamePhase == .stoneRemoval || game.gamePhase == .finished {
                scoreDetails
            }
            Divider()
            if columns {
                HStack(alignment: .top, spacing: 24) {
                    players.frame(maxWidth: .infinity, alignment: .leading)
                    metadata.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                players
                Divider()
                metadata
            }
        }
        .font(.subheadline)
    }

    @ViewBuilder private var players: some View {
        let firstColor: StoneColor = game.isUserPlaying ? (game.userStoneColor?.opponentColor() ?? .black) : .black
        if game.rengo {
            // Rengo lists both whole teams in turn order, as the team popover
            // does, rather than only the pair at the board.
            VStack(alignment: .leading, spacing: 6) {
                ForEach([firstColor, firstColor.opponentColor()], id: \.self) { color in
                    if color != firstColor { Divider() }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: GameDetailTeamRows.title(game: game, color: color))
                            .font(.caption.weight(.semibold)).gameDetailSecondaryText()
                        Spacer(minLength: 0)
                        if showsClocks { clockReadout(color) }
                    }
                    GameDetailTeamRows(game: game, color: color,
                                       onSelect: openPlayerProfile.map { open in { open($0) } })
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("game.details.rengoTeams")
        } else {
            VStack(spacing: 0) {
                playerRow(firstColor)
                Divider()
                playerRow(firstColor.opponentColor())
            }
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let data = game.gameData {
                VStack(spacing: 7) {
                    if let tournament = data.tournamentId {
                        metadataRow("Tournament", value: "#\(tournament)")
                        Divider()
                    }
                    metadataRow("Rules", value: data.rules.fullName)
                    Divider()
                    metadataRow("Komi", value: gameDetailPoints(data.komi))
                    if data.handicap > 0 {
                        Divider()
                        metadataRow("Handicap", value: String(data.handicap))
                    }
                    Divider()
                    metadataRow("Time control", value: data.timeControl.system.name)
                }
                .font(.subheadline)
                data.timeControl.system.descriptionText
                    .font(.caption)
                    .gameDetailSecondaryText()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: game.gameName.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Game details"))
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            if let data = game.gameData {
                let classification = data.ranked ? String(localized: "Ranked") : String(localized: "Unranked")
                let speed = game.resolvedSpeed?.localizedString().localizedCapitalized
                Text(verbatim: [classification, "\(data.width)×\(data.height)", speed].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).gameDetailSecondaryText()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func playerRow(_ color: StoneColor) -> some View {
        let player = game.currentPlayer(with: color)
        return Button {
            if game.rengo { selectedTeam = color }
            else if let player { openPlayerProfile?(player) }
        } label: {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    GameDetailAvatar(player: player, size: 28)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(gameDetailProfileColor(player, dark: colorScheme == .dark), lineWidth: 2)
                        }
                    Stone(color: color, shadowRadius: 0).frame(width: 10, height: 10).offset(x: 3, y: 2)
                }
                VStack(alignment: .leading, spacing: 4) {
                    let name = Text(verbatim: player?.username ?? "—")
                        .foregroundColor(gameDetailProfileColor(player, dark: colorScheme == .dark))
                    let rank = Text(verbatim: !hidesRank ? " [\(player?.formattedRank ?? "—")]" : "")
                        .foregroundColor(theme.detailSecondaryForeground)
                    Text("\(name)\(rank)")
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if showsClocks { clockReadout(color) }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).gameDetailSecondaryText()
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!game.rengo && (openPlayerProfile == nil || (player?.id ?? 0) <= 0))
        .popover(isPresented: Binding(get: { selectedTeam == color }, set: { if !$0 { selectedTeam = nil } })) {
            GameDetailTeamDetails(game: game, color: color)
        }
    }

    @ViewBuilder private func clockReadout(_ color: StoneColor) -> some View {
        let state = GameDetailClockState(game: game, color: color,
                                         clockOverride: clockOverride, isConnected: isConnected,
                                         recoversConnection: recoversConnection)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if state.isFinished {
                Text(verbatim: state.resultTitle).font(.subheadline)
                Text(verbatim: state.resultDetail).font(.caption).gameDetailSecondaryText()
            } else if state.isScoring {
                Text(verbatim: state.scoreText).font(.subheadline)
                Text(state.accepted ? "Accepted" : "Not accepted")
                    .font(.caption).gameDetailSecondaryText()
            } else if let deadline = state.autoResign {
                Text(verbatim: timeString(timeLeft: deadline)).font(.subheadline.monospacedDigit())
                Text("Disconnected").font(.caption).gameDetailSecondaryText()
            } else if state.canShowTimer {
                TimerView(timeControl: state.valueTimeControl, clock: state.valueClock,
                          player: color, mainFont: .subheadline.monospacedDigit(), subFont: .caption)
                Text(verbatim: state.paused ? state.pauseReason : state.timeDetail)
                    .font(.caption).gameDetailSecondaryText()
            } else {
                Text(verbatim: state.unavailableTimeText).font(.subheadline)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: state.accessibilityLabel))
        .accessibilityValue(Text(verbatim: state.accessibilityValue))
        .accessibilityIdentifier(color == .black ? "game.details.clock.black" : "game.details.clock.white")
    }

    private func metadataRow(_ title: LocalizedStringKey, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).gameDetailSecondaryText()
            Spacer(minLength: 0)
            Text(verbatim: value).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var scoreDetails: some View {
        let black = GameDetailClockState(game: game, color: .black).score
        let white = GameDetailClockState(game: game, color: .white).score
        return VStack(alignment: .leading, spacing: 8) {
            Text(game.gamePhase == .finished ? "Final score" : "Provisional score")
                .font(.caption.weight(.semibold)).gameDetailSecondaryText()
            if game.gamePhase == .finished { Text(verbatim: game.status).font(.subheadline) }
            // A resignation or timeout has no score; show no table of dashes.
            if black != nil || white != nil {
            Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 6) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text("Black")
                    Text("White")
                }.font(.caption).gameDetailSecondaryText()
                if let data = game.gameData {
                    if data.scoreTerritory { scoreRow("Territory", black: black.map { String($0.territory) }, white: white.map { String($0.territory) }) }
                    if data.scoreStones { scoreRow("Stones", black: black.map { String($0.stones) }, white: white.map { String($0.stones) }) }
                    if data.scorePrisoners { scoreRow("Captures", black: black.map { String($0.prisoners) }, white: white.map { String($0.prisoners) }) }
                    scoreRow("Komi", black: black.map { gameDetailPoints($0.komi) }, white: white.map { gameDetailPoints($0.komi) })
                    if data.scoreHandicap { scoreRow("Handicap", black: black.map { String($0.handicap) }, white: white.map { String($0.handicap) }) }
                }
                Divider()
                scoreRow("Total", black: black.map { gameDetailPoints($0.total) }, white: white.map { gameDetailPoints($0.total) }).bold()
            }
            .monospacedDigit()
            }
        }
    }

    private func scoreRow(_ title: LocalizedStringKey, black: String?, white: String?) -> some View {
        GridRow {
            Text(title).frame(maxWidth: .infinity, alignment: .leading).gridColumnAlignment(.leading)
            Text(verbatim: black ?? "—")
            Text(verbatim: white ?? "—")
        }
    }
}

/// Apply once to the persistent game screen, not to each responsive clock card.
struct GameDetailVoiceCountdown: ViewModifier {
    @ObservedObject var game: Game
    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var navigation: NavigationService
    private var inFront: Bool { AppAnnouncer.windows.frontmostWindow == navigation.announcerWindow }
    @AppStorage(.voiceCountdown) private var voiceCountdown: Bool
    @StateObject private var announcer = VoiceCountdownAnnouncer()
    // A screen pushed over the game, or another tab, keeps this view and its
    // clock subscription alive, so speech follows visibility, as the stone
    // sounds do.
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                isVisible = true
                updateSpeaker()
            }
            .onChange(of: voiceCountdown) { _, _ in updateSpeaker() }
            .onReceive(AppAnnouncer.windows.frontmostChanges) { _ in updateSpeaker() }
            .onChange(of: game.ID) { _, _ in announcer.stop(); updateSpeaker() }
            .onChange(of: game.isUserPlaying) { _, _ in updateSpeaker() }
            .onChange(of: ogs.socketStatus) { _, status in
                if status != .connected { announcer.stop() }
            }
            .onDisappear {
                isVisible = false
                announcer.stop()
            }
            .onReceive(game.$clock) { clock in
                // Judge the delivered clock: the game still holds the last one.
                guard isVisible, inFront, voiceCountdown, ogs.socketStatus == .connected else { return }
                announcer.clockChanged(to: clock, in: game, userID: ogs.user?.id)
            }
    }

    private func updateSpeaker() {
        if isVisible && inFront && voiceCountdown && game.isUserPlaying {
            announcer.prepare()
        } else {
            announcer.stop()
        }
    }
}
