//
//  GameControlRow.swift
//  Surround
//
//  Created by Anh Khoa Hong on 9/25/20.
//

import SwiftUI

private struct GameActionControlsLayout: Layout {
    var horizontal: Bool
    var columnRow = false
    var wrapsMainAction: Bool
    var alignsToBottom: Bool
    var alignsToLeading: Bool
    var alignsMoreToTrailing: Bool
    var metrics: GameControlRowMetrics

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                     cache: inout ()) -> CGSize {
        if columnRow {
            let width = max(metrics.moreButtonDiameter * 2, proposal.width ?? 126)
            return CGSize(width: width, height: metrics.columnRowHeight(width: width))
        }
        if horizontal {
            let mainWidth = subviews.first?.sizeThatFits(.unspecified).width ?? 0
            return metrics.rowSize(proposedWidth: proposal.width,
                                   mainActionWidth: mainWidth,
                                   wrapsMainAction: wrapsMainAction)
        }
        let width = max(44, proposal.width ?? 104)
        return CGSize(width: width, height: metrics.columnHeight(at: width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let diameter = metrics.moreButtonDiameter
        let spacing = GameControlRowMetrics.spacing
        if horizontal {
            let reservedMainWidth = max(0, bounds.width - diameter - spacing)
            // A leading-aligned row keeps the pill at the phase's reserved
            // width, not the visible label's, so it never grows (rule 19).
            let phaseMainWidth = metrics.mainActionReservation
            let mainWidth = alignsToLeading && !columnRow
                ? min(reservedMainWidth, max(0, phaseMainWidth)) : reservedMainWidth
            subviews[0].place(at: bounds.origin, anchor: .topLeading,
                             proposal: ProposedViewSize(width: mainWidth,
                                                        height: bounds.height))
            let moreY = alignsToBottom ? bounds.maxY - diameter : bounds.midY - diameter / 2
            let moreX = alignsToLeading ? bounds.minX + mainWidth + (mainWidth > 0 ? spacing : 0)
                : bounds.maxX - diameter
            subviews[1].place(at: CGPoint(x: moreX, y: moreY),
                             anchor: .topLeading,
                             proposal: ProposedViewSize(width: diameter, height: diameter))
        } else {
            subviews[0].place(at: bounds.origin, anchor: .topLeading,
                             proposal: ProposedViewSize(width: bounds.width,
                                                        height: bounds.height - diameter - spacing))
            let moreX = alignsMoreToTrailing ? bounds.maxX - diameter : bounds.midX - diameter / 2
            subviews[1].place(at: CGPoint(x: moreX, y: bounds.maxY - diameter),
                             anchor: .topLeading,
                             proposal: ProposedViewSize(width: diameter, height: diameter))
        }
    }
}

private struct GameControlGlass<Surface: InsettableShape>: ViewModifier {
    var shape: Surface
    var interactive = true
    var prominent = false
    /// A disabled main action: a grey pill with no accent glow, on every iOS
    /// version (iOS 18 resolved the accent to grey by itself; iOS 26+ glass
    /// kept its tint, so a disabled Accept looked active).
    var disabled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.surroundTheme) private var theme

    private var prominentFill: Color {
        if disabled { return Color(uiColor: .systemGray) }
        #if targetEnvironment(macCatalyst)
        return theme.prominentActionFill
        #else
        return theme.actionTint ?? Color.accentColor
        #endif
    }

    private var needsSolidSurface: Bool {
        #if targetEnvironment(macCatalyst)
        // In a background window, Catalyst removes the glass tint but
        // leaves the white action title. Keep the theme's opaque fill
        // for the primary button and spinner across focus changes.
        prominent || reduceTransparency || contrast == .increased
        #else
        reduceTransparency || (theme.usesLightSceneSurfaces && contrast == .increased)
        #endif
    }

    func body(content: Content) -> some View {
        face(content)
            // Stop the atmosphere at the painted edge, before expanding
            // the hit area to the full size of the control.
            .modifier(SummitMistAtmosphereExclusion(cornerRadius: 1000))
            #if targetEnvironment(macCatalyst)
            .frame(minWidth: GameControlRowMetrics.moreDiameter,
                   minHeight: GameControlRowMetrics.moreDiameter)
            .contentShape(shape)
            #endif
    }

    @ViewBuilder
    private func face(_ content: Content) -> some View {
        let lit = content.background {
            if theme == .koiPond && !disabled { KoiPondSheen(shape: shape) }
        }
        if theme == .festivalDeck {
            let side: StoneColor = prominent ? .black : .white
            content
                .background(prominent ? prominentFill : theme.clockSolidSurface(side), in: shape)
                .overlay {
                    shape.stroke(theme.identityChipBorder(side), lineWidth: contrast == .increased ? 2 : 1)
                        .allowsHitTesting(false)
                }
        } else if theme.isFlowingInk || theme == .paperBlossoms || theme == .whittledWoodland {
            // Matte controls keep their pigment independent of scenery.
            content
                .background(prominent ? prominentFill : theme.panel, in: shape)
                .overlay {
                    if !prominent {
                        shape.stroke(theme.panelBorder, lineWidth: contrast == .increased ? 2 : 1)
                            .allowsHitTesting(false)
                    }
                    if theme == .paperBlossoms {
                        PaperBlossomsActionOutline(prominent: prominent, interactive: interactive, disabled: disabled)
                    }
                }
        } else if needsSolidSurface {
            content.background(prominent ? prominentFill : Color(uiColor: .secondarySystemGroupedBackground), in: shape)
        } else if #available(iOS 26, *) {
            if prominent {
                lit.glassEffect(.regular.tint(disabled ? prominentFill : (theme.actionGlassTint ?? prominentFill))
                    .interactive(interactive && !disabled && !reduceMotion), in: shape)
            } else {
                // Scene decorations can pass beneath More. Give its ink
                // a stable surface that follows the current appearance.
                lit.glassEffect((theme == .nightGarden || theme == .christmasKeepsakes || theme == .sakuraStream || theme == .reefLight || theme == .koiPond || theme == .goldenCrumb || theme == .summitMist || theme == .dahliaNursery
                    ? Glass.regular.tint(theme.panel.opacity(0.9)) : .clear)
                    .interactive(interactive && !reduceMotion), in: shape)
            }
        } else if prominent {
            if theme.usesLightSceneSurfaces && !disabled {
                lit.background {
                    shape.fill(.regularMaterial)
                        .overlay { shape.fill(prominentFill.opacity(0.92)) }
                }
            } else {
                content.background(prominentFill, in: shape)
            }
        } else {
            lit.background(.thinMaterial, in: shape)
        }
    }
}

private struct GameMainActionStyle: ButtonStyle {
    var font: UIFont
    var minimumHeight: CGFloat
    var lineLimit: Int?
    var horizontal: Bool
    var alignsToBottom: Bool
    var columnRow = false
    /// Submit move's press-down readies the impact its release commits.
    var preparesCommitHaptics = false
    // The button's own state: Pass, Submit move and Accept while actions are
    // blocked or the socket is down. The sending spinner is not a button.
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.surroundTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        // One view structure for the row and the column: a branch here gave
        // the pill a new identity whenever the actions moved between a row
        // and a column (opening chat), so it faded out at its old place and in
        // at the new one. Only the modifiers' values change, and it moves.
        // In a row the pill fills the slot reserved for the phase's labels
        // (rule 19), so Pass becoming Submit move never grows it.
        configuration.label
            .font(.system(size: font.pointSize, weight: .semibold))
            .lineLimit(lineLimit)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.center)
            .padding(.horizontal, columnRow ? 6 : (horizontal ? 14 : 12))
            .padding(.vertical, columnRow ? 4 : 6)
            .fixedSize(horizontal: false, vertical: horizontal)
            .frame(maxWidth: .infinity, maxHeight: horizontal ? nil : .infinity)
            .frame(minHeight: horizontal ? minimumHeight : nil)
            .foregroundStyle(theme == .festivalDeck && isEnabled ? theme.identityForeground(.black) : .white)
            .contentShape(Capsule())
            .modifier(GameControlGlass(shape: Capsule(), prominent: true, disabled: !isEnabled))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onChange(of: configuration.isPressed) { _, isPressed in
                if isPressed && preparesCommitHaptics {
                    SystemMoveCommitHaptics.shared.prepare()
                }
            }
            // The reserved layout slot keeps More stationary. Only the painted
            // pill hugs its actual label, even when a longer possible action
            // needs a taller slot. Zen keeps their bottom edge beside the board;
            // ordinary rows keep controls centered with the adjacent identity.
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: horizontal ? (alignsToBottom ? .bottomTrailing : .trailing) : .center)
    }
}

/// The chip keeps its own surface, not the main action's, and sits where the
/// painted pill would: beside More in a row, across the pill's slot in a column.
private struct GameShowingChipStyle: ButtonStyle {
    var height: CGFloat
    var alignment: Alignment
    var fillsSlot: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(height: height)
            .contentShape(Capsule())
            .modifier(GameControlGlass(shape: Capsule()))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .frame(maxWidth: fillsSlot ? .infinity : nil, maxHeight: .infinity, alignment: alignment)
    }
}

private struct RematchChallengeSheet: View {
    @Environment(\.dismiss) private var dismiss

    let challenge: OGSChallengeTemplate

    var body: some View {
        AppNavigationStack {
            CustomGameForm(
                initialChallenge: challenge,
                mode: .rematch
            )
            .navigationTitle("Rematch")
            .navigationBarTitleDisplayMode(.inline)
            #if !targetEnvironment(macCatalyst)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            #endif
        }
        #if targetEnvironment(macCatalyst)
        .macSheetSize(width: 640, height: 560)
        #endif
    }
}

/// Shared by the control row and the focused Game menu. The bindings
/// belong to the game screen, independent of which adaptive row is visible.
@MainActor
struct GamePlayControls {
    let game: Game
    let state: GameControlState
    let ogs: OGSService
    let appReviewCoordinator: AppReviewCoordinator?
    let pendingMove: Binding<Move?>
    let pendingPosition: Binding<BoardPosition?>
    let analysis: Bool
    let hasPreview: Bool
    let endPreview: () -> Void

    var blocked: Bool { state.blocksGameActions || ogs.hasPendingMove(in: game) }

    // A realtime move and the clock's new current player arrive separately.
    var canPlay: Bool {
        game.isUserTurn && game.userStoneColor == game.currentPosition.nextToMove
    }

    var availability: GamePlayAvailability {
        let accepts = game.userStoneColor.map {
            game.gamePhase == .stoneRemoval && game.removedStonesAccepted[$0] != game.currentPosition.removedStones
        } ?? false
        return GamePlayAvailability(
            isPlaying: game.isUserPlaying && (game.gamePhase == .play || game.gamePhase == .stoneRemoval),
            turn: canPlay, inPlay: game.gamePhase == .play,
            handicapPlacement: game.gameData?.freeHandicapPlacement == true
                && game.currentPosition.lastMoveNumber < (game.gameData?.handicap ?? 0),
            canCancel: game.canBeCancelled, canUndo: game.undoable, hasUndoRequest: game.hasCurrentUndoRequest,
            needsScoreAcceptance: accepts, allowsEstimate: !(game.isUserPlaying && game.gameData?.disableAnalysis == true),
            connected: ogs.socketStatus == .connected,
            blocked: blocked || state.confirmation != nil || state.rematchPresentation != nil
                || state.coordinateRequest != nil,
            preview: analysis || hasPreview || game.currentPosition.estimatedScores != nil,
            pending: pendingMove.wrappedValue
        )
    }

    func clear() {
        pendingMove.wrappedValue = nil
        pendingPosition.wrappedValue = nil
    }

    func submit(_ move: Move) {
        guard !blocked, canPlay, !game.hasCurrentUndoRequest, ogs.socketStatus == .connected,
              case .placeStone = move, pendingMove.wrappedValue == move,
              let placed = pendingPosition.wrappedValue, placed.previousPosition === game.currentPosition,
              placed.lastMove == move else { return }
        let moveBinding = pendingMove, positionBinding = pendingPosition
        state.submitMove(move, game: game, using: ogs, reviewCoordinator: appReviewCoordinator) {
            moveBinding.wrappedValue = nil
            positionBinding.wrappedValue = nil
        }
    }

    func estimate() {
        guard !blocked else { return }
        endPreview()
        clear()
        state.estimateTerritory(game: game, using: ogs)
    }

    func confirm(_ kind: GameControlConfirmation.Kind) {
        guard !blocked, ogs.socketStatus == .connected, kind.applies(to: game) else { return }
        state.confirm(kind, gameID: game.ID, accountID: ogs.user?.id)
    }

    func perform(_ action: GamePlayAction) {
        guard availability.actions.contains(action) else { return }
        switch action {
        case .enterCoordinate:
            guard WindowCommandHost.isSupported, let account = ogs.user?.id,
                  state.matches(gameID: game.ID, accountID: account),
                  game.gameData != nil else { return }
            let request = GameCoordinateRequest(game: game, accountID: account)
            guard request.matches(game, account: account) else { return }
            state.coordinateRequest = request
        case .submit:
            if let move = pendingMove.wrappedValue { submit(move) }
        case .clear: clear()
        case .pass: confirm(.pass)
        case .cancel: confirm(.cancel)
        case .resign: confirm(.resign)
        case .undo: ogs.requestUndo(game: game)
        case .estimate: estimate()
        case .acceptScore:
            confirm(.acceptScore(position: ObjectIdentifier(game.currentPosition),
                                 stones: game.currentPosition.removedStones ?? []))
        }
    }
}

struct GameControlRow: View {
    @EnvironmentObject var ogs: OGSService
    @Environment(\.appReviewCoordinator) private var appReviewCoordinator
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var game: Game
    @ObservedObject var state: GameControlState
    var usesMacLayout = false
    var horizontal = true
    /// Duo Closed landscape: the pill and More share the 126 pt column's line.
    var columnRow = false
    var wrapsMainAction = false
    var alignsControlsToBottom = false
    var alignsControlsToLeading = false
    var alignsMoreToTrailing = false
    var pendingMove: Binding<Move?> = .constant(nil)
    var pendingPosition: Binding<BoardPosition?> = .constant(nil)
    var goToNextGame: (() -> ())?
    var stoneRemovalOption: Binding<StoneRemovalOption> = .constant(.toggleGroup)
    /// What the actions that need the connection show while it is down, by
    /// the game's connection placement.
    var connectionAction = GameConnectionPlacement.Action.disabled
    /// What they say while the window's connection status shows: Connecting…
    /// before the window's first connection, else Reconnecting…; nil while
    /// nothing shows (`ConnectionStatusModel.Status.gameActionWords`).
    var connectionWords: RootConnectionLine.Words?
    /// The chat variation or move this screen shows on the board, if any.
    var chatPreview: GameBoardShowing?
    var endChatPreview: () -> Void = {}
    var previewOnly = false
    var windowActions: GameWindowActions?

    @Setting(.autoSubmitForLiveGames) var autoSubmitForLiveGames: Bool
    @Setting(.autoSubmitForCorrespondenceGames) var autoSubmitForCorrespondenceGames: Bool

    private var blocksGameActions: Bool {
        controls.blocked || ogs.socketStatus != .connected
    }

    /// An action that needs the connection: disabled at once while the
    /// socket is down, in every layout. While the window's status shows it
    /// says Reconnecting…, or Connecting… before the window's first
    /// connection, as its VoiceOver value, so VoiceOver hears why it waits,
    /// and in place of its name where nothing else in the game says the
    /// connection is down (no title slot, no clock in play), where the game
    /// relabels it; VoiceOver keeps the name.
    private func connectionGatedButton(_ name: Text, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            if let relabel = connectionAction.relabel(connectionWords) {
                // One word: in the Duo's narrow column it shrinks to fit a
                // line rather than breaking mid-word.
                connectionText(relabel).lineLimit(1).minimumScaleFactor(0.5)
            } else {
                name
            }
        }
        .disabled(blocksGameActions)
        .accessibilityLabel(name)
        .accessibilityValue(connectionAction.value(connectionWords).map(connectionText) ?? Text(verbatim: ""))
    }

    private func connectionText(_ words: RootConnectionLine.Words) -> Text {
        words == .connecting
            ? Text("Connecting…", comment: "While the app first connects to OGS: a game's clock badge and title capsule, and the connection status in the Activity bar, the Now section, under root titles, in the Activity list and on the moderator cover")
            : Text("Reconnecting…")
    }

    private var moreForeground: Color {
        if theme == .festivalDeck { return theme.identityForeground(.white) }
        if theme.isFlowingInk || theme == .paperBlossoms || theme == .whittledWoodland { return theme.homeActionForeground }
        guard theme == .nightGarden || theme == .christmasKeepsakes || theme == .sakuraStream || theme == .reefLight || theme == .koiPond || theme == .goldenCrumb || theme == .summitMist || theme == .dahliaNursery else {
            return theme == .feltMeadow ? theme.foreground : .accentColor
        }
        // Glass can choose its own content appearance over the scene. Keep
        // the dots paired with the panel's palette through moves and rotation.
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        return Color(uiColor: UIColor(theme.foreground).resolvedColor(with: traits))
    }

    /// The chip's caption wears the theme's ink on More's surface: More's own
    /// where a theme gives it one, the page's where More uses the accent.
    private var chipForeground: Color {
        if theme.isFlowingInk || theme == .paperBlossoms || theme == .whittledWoodland { return theme.foreground }
        let more = moreForeground
        return more == .accentColor ? theme.foreground : more
    }

    /// What the board shows instead of the game. A chat variation or move is
    /// this screen's own; an estimate belongs to the game's position, so every
    /// window on the game shows it, a spectator's and Zen included.
    private var showing: GameBoardShowing? {
        chatPreview ?? (game.currentPosition.estimatedScores != nil ? .estimate : nil)
    }

    private func showingChip(_ showing: GameBoardShowing) -> some View {
        let row = horizontal && !columnRow
        return Button {
            if showing == .estimate {
                clearEstimatedTerritory()
            } else {
                endChatPreview()
            }
        } label: {
            GameShowingChipLabel(showing: showing, metrics: metrics,
                                 font: row ? metrics.font : metrics.columnFont,
                                 fillsWidth: !row, glyphOnly: columnRow,
                                 foreground: chipForeground)
        }
        .buttonStyle(GameShowingChipStyle(
            height: metrics.faceHeight,
            alignment: row ? (alignsControlsToBottom ? .bottomTrailing : .trailing)
                : (columnRow && alignsControlsToBottom ? .bottom : .center),
            fillsSlot: !(usesMacLayout && previewOnly && row)
        ))
        .accessibilityLabel(showing.accessibilityLabel)
        .accessibilityIdentifier(showing == .estimate ? "game.estimate.clear" : "game.chat.preview.return")
    }

    private func performGameAction(_ action: () -> Void) {
        guard !blocksGameActions else { return }
        action()
    }

    func playControls(using service: OGSService, review: AppReviewCoordinator?) -> GamePlayControls {
        GamePlayControls(game: game, state: state, ogs: service, appReviewCoordinator: review,
                         pendingMove: pendingMove, pendingPosition: pendingPosition,
                         analysis: previewOnly, hasPreview: chatPreview != nil, endPreview: endChatPreview)
    }

    private var controls: GamePlayControls {
        playControls(using: ogs, review: appReviewCoordinator)
    }

    private func acceptRemovedStones() {
        guard !blocksGameActions else { return }
        if WindowCommandHost.isSupported {
            controls.perform(.acceptScore)
        } else {
            state.acceptRemovedStones(game: game, using: ogs)
        }
    }

    /// The Estimate chip's tap: the board goes back to the game, and a second
    /// estimate asked for while the first showed does not land after it.
    func clearEstimatedTerritory() {
        state.clearEstimate(of: game)
    }

    private var rematchChallenge: OGSChallengeTemplate? {
        guard !state.isBusy,
              game.currentPosition.estimatedScores == nil,
              game.userStoneColor != nil else {
            return nil
        }
        return OGSChallengeTemplate.rematch(for: game)
    }

    private var nextGameCount: Int? {
        guard game.isUserPlaying,
              let gameSpeed = game.resolvedSpeed else {
            return nil
        }

        let gamesWaiting = gameSpeed == .correspondence
            ? ogs.sortedActiveCorrespondenceGamesOnUserTurn.count
            : ogs.liveGames.filter { ogs.isOnUserTurn(game: $0) }.count
        return gamesWaiting > 0 ? gamesWaiting : nil
    }

    var actionsMenu: some View {
        Menu {
            Section {
                if WindowCommandHost.isSupported, controls.availability.actions.contains(.clear) {
                    Button { controls.clear() } label: {
                        Label("Clear pending stone", systemImage: "xmark.circle")
                    }
                    .accessibilityIdentifier("game.pending.clear")
                }
                if game.gamePhase == .finished,
                   let goToNextGame,
                   let gamesWaiting = nextGameCount {
                    Button(action: goToNextGame) {
                        Label {
                            Text("\(Text("Next"))\(Text(verbatim: " (\(gamesWaiting))"))")
                        } icon: {
                            Image(systemName: "arrow.right")
                        }
                    }
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID.gameNext
                    )
                }
                if WindowCommandHost.isSupported && controls.availability.actions.contains(.enterCoordinate) {
                    Button { controls.perform(.enterCoordinate) } label: {
                        Label("Enter Coordinate…", systemImage: "keyboard")
                    }
                    .accessibilityIdentifier("game.menu.coordinate")
                }
                if game.gamePhase == .play {
                    Button(action: { controls.estimate() }) {
                        Label("Estimate score", systemImage: "dot.squareshape.split.2x2")
                    }.disabled(controls.blocked || (
                        game.isUserPlaying
                        && (game.gameData?.disableAnalysis ?? false)
                    ))
                }
                if game.isUserPlaying {
                    if game.gamePhase == .play {
                        // Keep pending undo responses reachable when the clock's
                        // status label is omitted by a compact layout.
                        if game.canAcceptUndo {
                            Button(action: {
                                performGameAction {
                                    guard game.canAcceptUndo else { return }
                                    ogs.acceptUndo(game: game)
                                }
                            }) {
                                Label("Accept undo", systemImage: "arrow.uturn.left")
                            }.disabled(blocksGameActions)
                            Button(action: {
                                performGameAction {
                                    guard game.canAcceptUndo else { return }
                                    ogs.cancelUndo(game: game)
                                }
                            }) {
                                Label("Reject undo", systemImage: "xmark")
                            }.disabled(blocksGameActions)
                        } else if game.canCancelUndo {
                            Button(action: {
                                performGameAction {
                                    guard game.canCancelUndo else { return }
                                    ogs.cancelUndo(game: game)
                                }
                            }) {
                                Label("Cancel undo", systemImage: "xmark")
                            }.disabled(blocksGameActions)
                        }
                        if !game.rengo && game.undoRequest == nil {
                            Button(action: { controls.perform(.undo) }) {
                                Label("Request undo", systemImage: "arrow.uturn.left")
                            }.disabled(!controls.availability.actions.contains(.undo))
                        }
                        if game.pauseControl?.userPauseDetail == nil {
                            Button(action: { performGameAction { ogs.pause(game: game) } }) {
                                Label("Pause game", systemImage: "pause")
                            }
                            .disabled(blocksGameActions)
                        } else {
                            Button(action: { performGameAction { ogs.resume(game: game) } }) {
                                Label("Resume game", systemImage: "play")
                            }
                            .disabled(blocksGameActions)
                        }
                    } else if game.gamePhase == .stoneRemoval {
                        Picker(selection: stoneRemovalOption, label: Text("Stone removal option")) {
                            Text("Toggle group").tag(StoneRemovalOption.toggleGroup)
                            Text("Toggle single point").tag(StoneRemovalOption.toggleSinglePoint)
                        }
                        .disabled(blocksGameActions)
                        Button(action: { controls.confirm(.resume) }) {
                            Label("Resume game", systemImage: "play")
                                .foregroundColor(.red)
                        }
                        .disabled(blocksGameActions)
                    }
                }
            }
            if let id = game.ogsID, id > 0, let url = game.ogsURL {
                Section {
                    if let windowActions {
                        Button { windowActions.open(true) } label: {
                            Label("Move Game to New Window", systemImage: "macwindow.badge.plus")
                        }
                        .disabled(!windowActions.canMove)
                        .accessibilityIdentifier("game.menu.moveWindow")
                    }
                    if WindowCommandHost.isSupported { GameLinkActions(url: url) }
                    Button(action: { SystemPlatformServices.shared.open(url) }) {
                        Label("Open in browser", systemImage: "safari")
                    }
                }
            }
            if game.isUserPlaying && game.gamePhase != .finished {
                Section {
                    if game.canBeCancelled {
                        Button(action: { controls.confirm(.cancel) }) {
                            Label("Cancel game", systemImage: "xmark").foregroundColor(.red)
                        }
                        .disabled(blocksGameActions)
                    } else {
                        Button(role: .destructive, action: { controls.confirm(.resign) }) {
                            Label("Resign", systemImage: "flag")
                        }
                        .accessibilityIdentifier(
                            SurroundUITestContract.AccessibilityID.gameResign
                        )
                        .disabled(blocksGameActions)
                    }
                }
            }
        }
        label: {
            Label("More actions", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .font(.system(size: 18 * metrics.faceHeight / GameControlRowMetrics.moreDiameter,
                              weight: .semibold))
                .foregroundStyle(moreForeground)
                .frame(width: metrics.moreButtonDiameter, height: metrics.moreButtonDiameter)
                .contentShape(Circle())
                #if !targetEnvironment(macCatalyst)
                .modifier(GameControlGlass(shape: Circle()))
                #endif
                .accessibilityShowsLargeContentViewer()
        }
        #if targetEnvironment(macCatalyst)
        .menuIndicator(.hidden)
        .menuStyle(.button)
        #endif
        .buttonStyle(.plain)
        .frame(width: metrics.moreButtonDiameter, height: metrics.moreButtonDiameter)
        #if targetEnvironment(macCatalyst)
        // Catalyst stretches glass inside a Menu label to the full click
        // target. Paint it independently, at the height of the Pass button.
        .background {
            Color.clear
                .frame(width: metrics.faceHeight, height: metrics.faceHeight)
                .modifier(GameControlGlass(shape: Circle(), interactive: false))
                .allowsHitTesting(false)
        }
        #endif
        .help("More actions")
        .accessibilityIdentifier(
            SurroundUITestContract.AccessibilityID.gameActionsMenu
        )
    }
    
    var mainActionButton: some View {
        Group {
            if let showing {
                // The board shows something other than the game: its chip
                // stands here whatever the game would offer, for a spectator
                // too, so there is always a way back.
                showingChip(showing)
            } else if state.requiresScoringRefresh {
                // The persistent recovery banner owns Refresh; normal scoring
                // actions stay unavailable until a fresh snapshot arrives.
                EmptyView()
            } else if !state.isBusy && !ogs.hasPendingMove(in: game) {
                if let userColor = game.userStoneColor {
                    let isUserTurnToPlay = controls.canPlay
                    let userNeedsToAcceptStoneRemoval =
                        game.isUserPlaying
                        && game.gamePhase == .stoneRemoval
                        && game.removedStonesAccepted[userColor] != game.currentPosition.removedStones
                    let isHandicapPlacement = (game.gameData?.freeHandicapPlacement ?? false) && (game.currentPosition.lastMoveNumber < (game.gameData?.handicap ?? 0))
                    Group {
                        if let rematch = rematchChallenge {
                            connectionGatedButton(Text("Rematch")) {
                                state.presentRematch(
                                    rematch, gameID: game.ID,
                                    accountID: ogs.user?.id
                                )
                            }
                            .accessibilityIdentifier(
                                SurroundUITestContract.AccessibilityID.gameRematch
                            )
                        } else if isUserTurnToPlay {
                            if let pendingMove = pendingMove.wrappedValue {
                                if !game.hasCurrentUndoRequest {
                                    connectionGatedButton(Text("Submit move")) { controls.submit(pendingMove) }
                                        .help("Submit move (⌘↩)")
                                }
                            } else if !isHandicapPlacement {
                                connectionGatedButton(Text("Pass")) { controls.confirm(.pass) }
                            }
                        } else if userNeedsToAcceptStoneRemoval {
                            connectionGatedButton(Text("Accept removed stones",
                                                       comment: "Displayed next to Stone Removal Phase - keep short. eg: 'Accept'")) {
                                acceptRemovedStones()
                            }
                        } else if game.isUserPlaying {
                            if let goToNextGame, let gamesWaiting = nextGameCount {
                                Button(action: goToNextGame) {
                                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                                        Text("Next")
                                        Text(verbatim: "(\(gamesWaiting))")
                                            .font(Font.caption2.bold())
                                    }
                                }
                                .help("Next Game That Needs You")
                                .accessibilityIdentifier(
                                    SurroundUITestContract.AccessibilityID.gameNext
                                )
                            }
                        }
                    }
                } else {
                    EmptyView()
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: usesMacLayout ? metrics.faceHeight : .infinity)
                    .tint(.white)
                    .modifier(GameControlGlass(shape: Capsule(), interactive: false, prominent: true))
                    .accessibilityLabel("Sending")
            }
        }
    }
    
    private var metrics: GameControlRowMetrics {
        GameControlRowMetrics(dynamicTypeSize: dynamicTypeSize, locale: locale,
                              phase: game.gamePhase, relabelsOffline: connectionAction == .relabelled,
                              usesMacLayout: usesMacLayout)
    }

    /// The adaptive layout owns this banner's slot, so recovery cannot resize
    /// the board by adding a new safe-area inset below the screen.
    @ViewBuilder var recoveryStatus: some View {
        if let notice = state.scoringNotice {
            GameScoringRecoveryStatus(state: state, notice: notice)
        }
    }

    var actionButtons: some View {
        GameActionControlsLayout(horizontal: horizontal || columnRow,
                                 columnRow: columnRow,
                                 wrapsMainAction: wrapsMainAction,
                                 alignsToBottom: alignsControlsToBottom,
                                 alignsToLeading: alignsControlsToLeading,
                                 alignsMoreToTrailing: alignsMoreToTrailing,
                                 metrics: metrics) {
            // Preserve the pill slot even when only More is available.
            ZStack { mainActionButton }
                .buttonStyle(GameMainActionStyle(
                    font: horizontal && !columnRow ? metrics.font : metrics.columnFont,
                    minimumHeight: usesMacLayout ? metrics.faceHeight : GameControlRowMetrics.moreDiameter,
                    lineLimit: columnRow ? 2 : (horizontal ? (wrapsMainAction ? nil : 1) : 2),
                    horizontal: horizontal || columnRow,
                    alignsToBottom: alignsControlsToBottom,
                    columnRow: columnRow,
                    preparesCommitHaptics: pendingMove.wrappedValue != nil
                ))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Keep Menu's semantic host separate from the adjacent action.
            // A Menu placed directly in a custom Layout can otherwise inherit
            // the whole row's accessibility frame when it is the last control.
            ZStack { actionsMenu }
                .frame(width: metrics.moreButtonDiameter, height: metrics.moreButtonDiameter)
                .accessibilityElement(children: .contain)
        }
    }

    var body: some View {
        Group {
            if previewOnly {
                // The board returns to Analysis. The game's live actions
                // and score estimate don't belong to this position.
                if let chatPreview { showingChip(chatPreview) }
            } else if #available(iOS 26, *) {
                GlassEffectContainer(spacing: 4) { actionButtons }
            } else {
                actionButtons
            }
        }
        .onChange(of: pendingMove.wrappedValue) { _, newPendingMove in
            if let newPendingMove = newPendingMove {
                if let timeControl = game.gameData?.timeControl {
                    var shouldAutoSubmitMove = timeControl.speed == .correspondence && autoSubmitForCorrespondenceGames
                    shouldAutoSubmitMove = shouldAutoSubmitMove
                        || (timeControl.speed?.isRealtime == true && autoSubmitForLiveGames)
                    if shouldAutoSubmitMove && state.canAutoSubmit(pendingPosition.wrappedValue) {
                        controls.submit(newPendingMove)
                    }
                }
            }
        }
    }
}

/// Attach once outside the adaptive game layouts so folding keeps both the
/// presented form's edits and any confirmation attached to the same host.
struct GameControlPresentation: ViewModifier {
    @ObservedObject var state: GameControlState
    @ObservedObject var game: Game
    var pendingMove: Binding<Move?>
    var pendingPosition: Binding<BoardPosition?>
    var showsLivePosition: Bool
    var stoneRemovalOption: StoneRemovalOption
    var stoneRemovalSelection: Binding<Set<[Int]>>
    @EnvironmentObject private var ogs: OGSService
    /// For the rematch sheet: a presented stack takes the window's navigation
    /// from its presenter (`takesNavigation(of:)`).
    @EnvironmentObject private var nav: NavigationService
    @Environment(\.appReviewCoordinator) private var appReviewCoordinator

    private var droppingFromCasualRengo: Bool {
        guard game.rengo,
              game.gameData?.rengoCasualMode == true,
              let color = game.userStoneColor,
              let team = game.orderedRengoTeam[color] else { return false }
        return team.count > 1
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $state.coordinateRequest) { request in
                if request.isScoring {
                    ScoringCoordinateEntry(board: request.board.position, option: stoneRemovalOption) { selection in
                        guard state.coordinateRequest?.id == request.id, coordinateStillApplies,
                              let points = request.reviewedPoints(selection, in: game, account: ogs.user?.id)
                        else { return }
                        state.coordinateRequest = nil
                        // Use the same pending marks, network request and recovery as a click.
                        stoneRemovalSelection.wrappedValue = points
                    }
                } else {
                    BoardCoordinateEntry(request: request.board) { coordinate in
                        // Return only stages the stone. The usual Submit button
                        // and the Game menu still own the network action.
                        guard state.coordinateRequest?.id == request.id, coordinateStillApplies,
                              let next = request.board.candidate(coordinate) else { return }
                        state.typedStone = next.position
                        pendingPosition.wrappedValue = next.position
                        pendingMove.wrappedValue = next.move
                        state.coordinateRequest = nil
                    }
                }
            }
            .onChange(of: coordinateStillApplies) { _, applies in
                if !applies { state.coordinateRequest = nil }
            }
            .sheet(item: $state.rematchPresentation) { presentation in
                RematchChallengeSheet(challenge: presentation.challenge)
                    .takesNavigation(of: nav)
            }
            .alert(item: $state.confirmation, content: confirmationAlert)
            .onChange(of: confirmationStillApplies) { _, applies in
                if !applies { state.confirmation = nil }
            }
            .onChange(of: game.ID, initial: true) { _, _ in
                updateContext()
            }
            .onChange(of: ogs.user?.id) { _, _ in
                updateContext()
            }
    }

    private var coordinateStillApplies: Bool {
        guard let request = state.coordinateRequest else { return true }
        return showsLivePosition && request.matches(game, account: ogs.user?.id)
            && !ogs.hasPendingMove(in: game)
            && state.matches(gameID: game.ID, accountID: ogs.user?.id)
            && !state.blocksGameActions && state.confirmation == nil && state.rematchPresentation == nil
            && pendingMove.wrappedValue == nil && ogs.socketStatus == .connected && ogs.superchatCover == nil
    }

    private func updateContext() {
        state.observeScoring(for: game, using: ogs)
    }

    /// A confirmation answers for the game as it stood when it was asked.
    /// Once a move, a phase change or the result rules its action out, it
    /// closes, and an answer already on its way is dropped.
    private var confirmationStillApplies: Bool {
        state.confirmation.map { !ogs.hasPendingMove(in: game) && $0.kind.applies(to: game) } ?? true
    }

    private func confirmationAlert(
        _ confirmation: GameControlConfirmation
    ) -> Alert {
        let title: LocalizedStringKey
        let actionTitle: LocalizedStringKey
        switch confirmation.kind {
        case .acceptScore:
            title = "Accept the current removed stones?"
            actionTitle = "Accept removed stones"
        case .pass:
            title = "Are you sure you want to pass?"
            actionTitle = "Pass"
        case .resume:
            title = "Are you sure you want to resume the game?"
            actionTitle = "Resume"
        case .resign:
            title = droppingFromCasualRengo
                ? "Are you sure you want to abandon your team?"
                : "Are you sure you want to resign this game?"
            actionTitle = "Resign"
        case .cancel:
            title = "Are you sure you want to cancel this game?"
            actionTitle = "Cancel game"
        }
        return Alert(
            title: Text(title),
            primaryButton: .destructive(Text(actionTitle)) {
                performConfirmedAction(confirmation)
            },
            secondaryButton: .cancel(Text("Dismiss"))
        )
    }

    private func performConfirmedAction(
        _ confirmation: GameControlConfirmation
    ) {
        guard confirmation.gameID == game.ID,
              confirmation.accountID == ogs.user?.id,
              state.matches(
                gameID: confirmation.gameID,
                accountID: confirmation.accountID
              ), !state.blocksGameActions, !ogs.hasPendingMove(in: game), ogs.socketStatus == .connected,
              confirmation.kind.applies(to: game) else { return }
        switch confirmation.kind {
        case .pass:
            let pendingMove = pendingMove
            let pendingPosition = pendingPosition
            state.submitMove(
                .pass, game: game, using: ogs,
                reviewCoordinator: appReviewCoordinator
            ) {
                pendingMove.wrappedValue = nil
                pendingPosition.wrappedValue = nil
            }
        case .acceptScore:
            state.acceptRemovedStones(game: game, using: ogs)
        case .resume:
            state.resumeGameFromStoneRemoval(game: game, using: ogs)
        case .resign:
            ogs.resign(game: game)
        case .cancel:
            ogs.cancel(game: game)
        }
    }
}

private struct GameScoringRecoveryStatus: View {
    @ObservedObject var state: GameControlState
    let notice: GameControlState.ScoringNotice
    // Read here, not by the row: SingleGameView builds the row only to take
    // this banner from it, so the row's environment is never installed.
    @EnvironmentObject private var ogs: OGSService
    @State private var showsExplanation = false

    private var explanation: LocalizedStringKey {
        switch notice {
        case .unconfirmed: return "The server may have applied this change. Refresh the game before trying again."
        case .refreshing: return "Refreshing game…"
        case .refreshed: return "Game refreshed. Check the board before making another change."
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            switch notice {
            case .unconfirmed:
                explanationButton("Scoring unconfirmed")
                Button(action: state.refreshScoringState) {
                    Label("Refresh game", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                    // Offline, Refresh could only fail again at once; the
                    // recovery settles by itself on the gamedata after reconnecting.
                    .disabled(ogs.socketStatus != .connected)
                    .accessibilityIdentifier("game.scoring.refresh")
            case .refreshing:
                Text("Refreshing game…").frame(maxWidth: .infinity, alignment: .leading)
                ProgressView().frame(width: 44, height: 44)
            case .refreshed:
                explanationButton("Check refreshed board")
                Button(action: state.dismissScoringNotice) {
                    Label("Dismiss", systemImage: "xmark")
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
        }
        .font(.footnote)
        .lineLimit(2).minimumScaleFactor(0.7)
        .buttonStyle(.borderless)
        .padding(.leading, 8)
        .frame(height: 44)
        .modifier(GameNoticeSurface(cornerRadius: 10))
        .modifier(SummitMistAtmosphereExclusion(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("game.scoring.recovery")
        .popover(isPresented: $showsExplanation) {
            Text(explanation).padding().frame(idealWidth: 300)
                .presentationCompactAdaptation(.popover)
        }
    }

    private func explanationButton(_ title: LocalizedStringKey) -> some View {
        Button { showsExplanation = true } label: {
            Text(title).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(explanation))
        .accessibilityHint("Shows details")
    }
}

#if DEBUG
private func gameControlRowPreviewData() -> (games: [Game], ogs: OGSService) {
    let games = [
        TestData.Ongoing19x19wBot1,
        TestData.Ongoing19x19wBot2,
        TestData.Ongoing19x19wBot3
    ]
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "kata-bot", id: 592684),
        activeGames: games
    )
    for game in games {
        game.ogs = ogs
    }
    return (games, ogs)
}

#Preview("Horizontal controls", traits: .fixedLayout(width: 320, height: 60)) {
    @Previewable @StateObject var state = GameControlState()
    let previewData = gameControlRowPreviewData()
    GameControlRow(game: previewData.games[2], state: state)
        .environmentObject(previewData.ogs)
        .environmentObject(NavigationService())
}

#Preview("Vertical controls", traits: .fixedLayout(width: 320, height: 120)) {
    @Previewable @StateObject var state = GameControlState()
    let previewData = gameControlRowPreviewData()
    HStack {
        Spacer()
        GameControlRow(game: previewData.games[2], state: state, horizontal: false)
    }
    .environmentObject(previewData.ogs)
    .environmentObject(NavigationService())
}

#endif
