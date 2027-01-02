//
//  SingleGameView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 30/05/2021.
//

import SwiftUI
import Combine

#if targetEnvironment(macCatalyst)
private struct MacGamePanelHeading: ViewModifier {
    let title: LocalizedStringKey
    let panel: MacGamePanelMove.Panel
    var side = true

    @ViewBuilder
    func body(content: Content) -> some View {
        if side {
            titled(content)
        } else {
            content
        }
    }

    private func titled(_ content: Content) -> some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, GameChatMetrics.horizontalInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 36)
                .modifier(MacGamePanelHandle(panel: panel))
            Divider()
            content
        }
        .background(GameDetailAppearance.panel)
    }
}
#endif

struct SingleGameView: View {
    var compact: Bool
    @ObservedObject var game: Game
    var goToNextGame: (() -> ())?
    var horizontal = false
    @Binding var zenMode: Bool
    var zenBoardCenterY: CGFloat? = nil
    /// Duo wide poses: the top of the band that holds our own chrome.
    var chromeBandTop: CGFloat? = nil
    var festivalViewport: FestivalDeckViewport? = nil
    /// The pose uses the vertical toolbar, also in Zen where it is turned off.
    var verticalToolbarPose = false
    /// The window's connection status, for what the game says while it is
    /// down: the one clock's mark with no clock in play, and the action.
    @ObservedObject var connection = ConnectionStatusSource.neverOffline
    /// A remembered Chat panel opens once Game Detail has measured its width.
    var restoresChatPanel = false
    var macArrangement: MacGameArrangement = .chatRight

    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject private var stackRouter: StackRouter
    @EnvironmentObject private var navigation: NavigationService
    @Environment(\.owningStackRoute) private var owningStackRoute
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.isVerticalToolbar) private var isVerticalToolbar
    @Environment(\.boardAppearance) private var boardAppearance
    @Environment(\.surroundTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var clockScale: CGFloat = 1
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appReviewCoordinator) private var appReviewCoordinator
    @Environment(\.gameToolbarActions) private var toolbarActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.initialWindowStudy) private var initialWindowStudy
    @Environment(\.attachedGameWindows) private var attachedGameWindows
    @Environment(\.openWindow) private var openWindow
    @State private var isVisibleForAppReview = false
    @State private var reviewObservationOwnerID = UUID()
    @State private var observedReviewGameID: Int?
    #if SURROUND_ANIMATION_DIAGNOSTICS
    @State private var animationObservationID = UUID()
    #endif
    #if DEBUG && MAIN_APP
    @State private var hasAppliedUITestScene = false
    @Environment(\.gameControlCycleScreen) private var gameControlCycleScreen
    #endif
    @State var pendingMove: Move? = nil
    @State var pendingPosition: BoardPosition? = nil
    @State private var editOwner = UUID()
    @StateObject private var editLifetime = ViewLifetime()

    private var gameEdit: StackRouter.GameEdit? {
        guard WindowCommandHost.isSupported,
              pendingMove != nil || analysisEntry != nil || currentGameVariationShareDraft.wrappedValue != nil
                || windowStudy.hasEdits(in: game.moveTree),
              let route = owningStackRoute, let page = stackRouter.pages[route],
              page.game?.ID == game.ID else { return nil }
        return .init(ticket: page.ticket, kind: pendingMove != nil ? .stone : .study)
    }

    @State var stoneRemovalSelectedPoints = Set<[Int]>()
    @State var stoneRemovalOption = StoneRemovalOption.toggleGroup
    var attachedKeyboardVisible = false
    var keyboardOverlap: CGFloat = 0
    @State private var messageComposerHeight = GameChatMetrics.minimumComposerHeight
    @State private var variationComposerHeight: CGFloat = 188
    #if DEBUG && MAIN_APP
    /// Every size the conversation laid out at since it appeared, for UI tests.
    @State private var chatPanelLayoutSizes: [String] = []
    #endif
    
    @Binding var interaction: GameDetailInteraction
    private var displayedPanel: GameDetailPanel {
        get { interaction.panel }
        nonmutating set { interaction.selectPanel(newValue) }
    }
    @ObservedObject var chatSession: ChatSessionState
    /// This page, to a chat that another page of its game can share.
    var chatPage: UUID? = nil
    @ObservedObject var gameControlState = GameControlState()
    var selectedConditionalVariation: Binding<ConditionalMoveBranch?> = .constant(nil)
    @State private var preferredNextPositionByPosition =
        [ObjectIdentifier: BoardPosition]()
    var showsCompactChatBoard: Binding<Bool> = .constant(true)
    var variationShareDraft: Binding<VariationShareDraft?> = .constant(nil)
    var selectedChatChannel: Binding<OGSChatSendChannel> = .constant(.main)
    @AppStorage(SettingKey<Bool>.showsBoardCoordinates.name, store: userDefaults)
    private var showsBoardCoordinates = SettingKey<Bool>.showsBoardCoordinates.defaultValue
    @AppStorage(.soundOnStonePlacement) var soundOnStonePlacement: Bool
    @AppStorage(.hidesRank) private var hidesRank: Bool

    @State private var selectedChatItem: ChatLogSelection?
    @State private var hoveredChatItem: ChatLogSelection?
    
    @State var analyticsPosition: BoardPosition?
    
    @State var analyticsPendingMove: Move? = nil
    @State var analyticsPendingPosition: BoardPosition? = nil
    @State private var analyzeBoardTool = AnalyzeBoardTool.moves
    @State private var analysisEntry: AnalysisCoordinateRequest?
    @State private var analyzeMarkupsByPosition =
        [ObjectIdentifier: BoardMarkups]()
    
    /// The score estimate of the position selected in Analyze. It is this
    /// screen's own, so the game's clocks keep showing the game.
    @StateObject private var analysisEstimate = AnalysisEstimate()
    @StateObject private var stoneSoundPlayer = StonePlacementSoundPlayer()
    @StateObject private var conditionalMoveRequest = GameControlState()
    @State private var showingConditionalMoveSubmissionError = false
    @State private var hasUsedAddToConditionalMoves =
        userDefaults[.hasUsedAddToConditionalMoves] ?? false
    
    
    typealias DisplayMode = GameDetailPanel

    private struct AnalyzeControlBarConditionalState {
        var canAdd = false
        var addReplacesVariations = false
        var canRemove = false
        var canDeleteBranch = false
        var deletesVariations = false
    }

    private struct ReviewGameObservationIdentity: Equatable {
        let gameID: GameID
        let accountID: Int?
        let scenePhase: ScenePhase
        let isVisible: Bool
        let sceneContextID: UUID?
    }

    private var reviewGameObservationIdentity: ReviewGameObservationIdentity {
        ReviewGameObservationIdentity(
            gameID: game.ID,
            accountID: ogs.user?.id,
            scenePhase: scenePhase,
            isVisible: isVisibleForAppReview,
            sceneContextID: appReviewCoordinator?.gameObservationContextID
        )
    }

    private var isChatRouteActive: Bool {
        (stackRouter.tabRoot == nil || navigation.rootView == stackRouter.tabRoot)
            && stackRouter.path.last == owningStackRoute
    }

    private func tellChatWhetherItShows() {
        chatSession.setGamePresentationActive(isChatRouteActive && !zenMode, on: chatPage,
                                              isPresented: stackRouter.tabRoot == nil)
    }

    private var chatSelection: Binding<ChatLogSelection?> {
        Binding(
            get: { selectedChatItem },
            set: { newSelection in
                hoveredChatItem = nil
                selectedChatItem = newSelection
                if newSelection != nil {
                    interaction.beginChatPreview()
                    if newSelection?.preview.position != nil {
                        showsCompactChatBoard.wrappedValue = true
                        if interaction.isAnalyzing { analysisEstimate.clear() }
                        // One thing at a time: a variation or a move on the
                        // board ends an estimate of the game's position, one
                        // that is still on its way too.
                        gameControlState.clearEstimate(of: game)
                    }
                }
            }
        )
    }

    private var stoneRemovalSelection: Binding<Set<[Int]>> {
        Binding(
            get: { stoneRemovalSelectedPoints },
            set: { points in
                guard !blocksLiveGameActions else { return }
                stoneRemovalSelectedPoints = points
                // A board commit is an action even when the same group remains
                // selected after an unconfirmed request and explicit refresh.
                let selection = $stoneRemovalSelectedPoints
                gameControlState.toggleRemovedStones(points, game: game, using: ogs) {
                    selection.wrappedValue.removeAll()
                }
            }
        )
    }

    private var currentGameVariationShareDraft: Binding<VariationShareDraft?> {
        Binding(
            get: {
                guard let draft = variationShareDraft.wrappedValue,
                      draft.gameID == game.ID else {
                    return nil
                }
                return draft
            },
            set: { draft in
                guard draft == nil || draft?.gameID == game.ID else {
                    return
                }
                variationShareDraft.wrappedValue = draft
            }
        )
    }

    private var analysisPositionSelection: Binding<BoardPosition?> {
        Binding(get: { analyticsPosition }, set: { position in
            interaction.setAnalyzing(true)
            clearChatPreview()
            analyticsPosition = position
        })
    }

    private var analysisToolSelection: Binding<AnalyzeBoardTool> {
        Binding(get: { analyzeBoardTool }, set: { tool in
            interaction.setAnalyzing(true)
            clearChatPreview()
            analyzeBoardTool = tool
        })
    }

    private func analyzeMarkups(for position: BoardPosition) -> BoardMarkups {
        analyzeMarkupsByPosition[ObjectIdentifier(position)] ?? [:]
    }

    private func analyzeMarkupsBinding(
        for position: BoardPosition
    ) -> Binding<BoardMarkups> {
        let identifier = ObjectIdentifier(position)
        return Binding(
            get: { analyzeMarkupsByPosition[identifier] ?? [:] },
            set: { markups in
                interaction.setAnalyzing(true)
                if markups.isEmpty {
                    analyzeMarkupsByPosition[identifier] = nil
                } else {
                    analyzeMarkupsByPosition[identifier] = markups
                }
            }
        )
    }

    private func reconcileStudy() {
        let retained = windowStudy.reconciled(in: game.moveTree, live: game.currentPosition)
        if retained.markups.count != analyzeMarkupsByPosition.count { analyzeMarkupsByPosition = retained.markups }
        if retained.preferred.count != preferredNextPositionByPosition.count {
            preferredNextPositionByPosition = retained.preferred
        }
        if retained.position !== analyticsPosition {
            analyticsPendingMove = nil
            analyticsPendingPosition = nil
            analyticsPosition = retained.position
        }
    }
    private var reviewGamePhase: AppReviewGamePhase? {
        AppReviewGameActivity.phase(
            game.gamePhase,
            authoritativePhase: game.gameData?.phase,
            outcome: game.gameData?.outcome
        )
    }

    private func updateReviewGameObservation() {
        guard isVisibleForAppReview,
              scenePhase == .active,
              let gameID = game.ogsID,
              gameID > 0,
              ogs.user != nil,
              game.gameData?.timeControl.speed?.isRealtime == true else {
            stopReviewGameObservation()
            return
        }
        if observedReviewGameID != gameID {
            stopReviewGameObservation()
            observedReviewGameID = gameID
        }
        guard let phase = reviewGamePhase else {
            return
        }
        appReviewCoordinator?.observeLiveGame(
            ownerID: reviewObservationOwnerID,
            gameID: gameID,
            isParticipant: game.isUserPlaying,
            phase: phase
        )
    }

    private func stopReviewGameObservation() {
        if let observedReviewGameID {
            appReviewCoordinator?.stopObservingLiveGame(
                ownerID: reviewObservationOwnerID, gameID: observedReviewGameID
            )
        }
        observedReviewGameID = nil
    }
    
    private var showsAnalysisPanel: Bool {
        !zenMode && interaction.isAnalyzing
    }

    private func clearChatPreview() {
        hoveredChatItem = nil
        selectedChatItem = nil
    }

    private var hasBoardEdits: Bool {
        // A scoring tap sends immediately. Any retained points are for
        // an explicit retry. The scoring session blocks actions until
        // the request or its refresh settles.
        pendingMove != nil || analyticsPendingMove != nil
    }

    /// Passing over Chat must not cover a staged stone or take its Escape
    /// and Submit commands away. Clicking to pin a message is still explicit.
    private var allowsChatHover: Bool {
        showsChatPanel && isChatRouteActive && !hasBoardEdits && !blocksLiveGameActions
            && !analysisEstimate.isActive && game.currentPosition.estimatedScores == nil
            && gameControlState.confirmation == nil && gameControlState.coordinateRequest == nil && analysisEntry == nil
    }

    private var displayedChatItem: ChatLogSelection? {
        guard !zenMode else { return nil }
        if let hoveredChatItem, allowsChatHover { return hoveredChatItem }
        return selectedChatItem
    }

    private var showsChatPreview: Bool {
        displayedChatItem?.preview.position != nil
    }

    /// What the chip in the main action's place says while a chat variation
    /// or move is on the board.
    private var chatPreviewShowing: GameBoardShowing? {
        guard showsChatPreview else { return nil }
        if case let .move(number) = displayedChatItem?.target {
            return .chatMove(number)
        }
        return .chatVariation
    }

    var boardView: some View {
        let selectedChatPreview = displayedChatItem?.preview
        return ZStack {
            if let selectedChatPosition = selectedChatPreview?.position {
                BoardView(
                    boardPosition: selectedChatPosition,
                    variation: selectedChatPreview?.variation,
                    showsCoordinate: showsBoardCoordinates,
                    surfaceIsInScene: theme.usesSceneBoardSurface,
                    highlightCoordinates: selectedChatPreview?.coordinates ?? [],
                    markups: .constant(
                        selectedChatPreview?.variation?.markups ?? [:]
                    )
                )
            } else if let analyticsPosition = analyticsPosition, showsAnalysisPanel {
                let estimateBoard = analysisEstimate.board(for: analyticsPosition)
                BoardView(
                    // Analyze's estimate is drawn on a copy of the position,
                    // and is read, not played on: no stones and no markers
                    // meanwhile. The game's estimate, which another window
                    // may have asked for, is left out of the position itself.
                    boardPosition: estimateBoard ?? analyticsPosition,
                    variation: game.moveTree.variation(to: analyticsPosition),
                    showsCoordinate: showsBoardCoordinates,
                    playable: game.analysisAvailable && !analysisEstimate.isActive,
                    newMove: $analyticsPendingMove,
                    newPosition: $analyticsPendingPosition,
                    placementRule: game.placementRule(from: analyticsPosition),
                    surfaceIsInScene: theme.usesSceneBoardSurface,
                    highlightCoordinates: selectedChatPreview?.coordinates ?? [],
                    boardTool: analysisToolSelection,
                    markups: analyzeMarkupsBinding(for: analyticsPosition),
                    showsEstimate: estimateBoard != nil
                )
                .onChange(of: analyticsPendingMove) { _, move in
                    guard let move else { return }
                    guard let next = try? game.makeMove(move: move, fromAnalyticsPosition: analyticsPosition) else {
                        analyticsPendingMove = nil
                        analyticsPendingPosition = nil
                        return
                    }
                    selectAnalysisMove(next)
                }
            } else {
                BoardView(
                    boardPosition: game.currentPosition,
                    showsCoordinate: showsBoardCoordinates,
                    playable: game.isUserTurn && game.userStoneColor == game.currentPosition.nextToMove
                        && !blocksLiveGameActions && ogs.socketStatus == .connected,
                    stoneRemovable: game.isUserPlaying && game.gamePhase == .stoneRemoval && !blocksLiveGameActions && ogs.socketStatus == .connected,
                    stoneRemovalOption: stoneRemovalOption,
                    newMove: $pendingMove,
                    newPosition: $pendingPosition,
                    placementRule: game.placementRule(from: game.currentPosition),
                    stoneRemovalSelectedPoints: stoneRemovalSelection,
                    surfaceIsInScene: theme.usesSceneBoardSurface,
                    highlightCoordinates: selectedChatPreview?.coordinates ?? [],
                    undoRequestCoordinates: game.undoRequestCoordinates
                )
            }
            if game.gameData == nil {
                Color(UIColor.systemBackground).opacity(reduceTransparency ? 1 : 0.65)
                ProgressView("Loading game…")
            }
            boardReading
                .background {
                    #if DEBUG && MAIN_APP
                    if NoticesProbeBoardMarker.logs { NoticesProbeBoardMarker() }
                    #endif
                }
        }
        // Only the primary board anchors board-aligned garden or summit art. A detailed
        // variation thumbnail in chat must not reposition the scene when it hides.
        .transformEnvironment(\.excludesBoardsFromSceneShadows) { $0 = $0 || theme == .summitMist || theme == .dahliaNursery || theme == .festivalDeck }
    }

    // An editor for a local variation never occupies the live game's
    // coordinate request, pending stone or submission state.
    private var editableAnalysisPosition: BoardPosition? {
        guard WindowCommandHost.isSupported, showsAnalysisPanel, isChatRouteActive,
              !showsChatPreview, !analysisEstimate.isActive,
              game.analysisAvailable, game.gameData != nil, ogs.superchatCover == nil,
              !hasBoardEdits, !blocksLiveGameActions, !conditionalMoveRequest.isBusy,
              gameControlState.confirmation == nil, gameControlState.rematchPresentation == nil,
              gameControlState.coordinateRequest == nil, let analyticsPosition,
              game.moveTree.contains(analyticsPosition) else { return nil }
        return analyticsPosition
    }

    private var analysisTools: AnalysisBoardTools {
        AnalysisBoardTools(tool: analyzeBoardTool, markups: analyticsPosition.map { analyzeMarkups(for: $0) } ?? [:])
    }

    private var enterAnalysisCoordinate: (() -> Void)? {
        guard analysisEntry == nil, let selected = editableAnalysisPosition else { return nil }
        let account = ogs.user?.id
        return {
            guard analysisEntry == nil, selected === editableAnalysisPosition, account == ogs.user?.id else { return }
            analysisEntry = AnalysisCoordinateRequest(game: game, account: account, selected: selected,
                                                      tools: analysisTools)
        }
    }

    private var analysisEntryApplies: Bool {
        analysisEntry?.matches(game, account: ogs.user?.id, selected: editableAnalysisPosition,
                               tools: analysisTools) ?? true
    }

    private func selectAnalysisMove(_ position: BoardPosition) {
        interaction.setAnalyzing(true)
        analyticsPosition = position
        analyticsPendingMove = nil
        analyticsPendingPosition = nil
        // Local moves are silent, with the same impact for a click or Return.
        SystemMoveCommitHaptics.shared.playCommit()
    }

    private var boardReading: BoardReading {
        let chat = displayedChatItem?.preview
        let preview = chat?.position ?? (showsAnalysisPanel ? analyticsPosition : nil)
        let marks = chat?.position != nil ? chat?.variation?.markups : (showsAnalysisPanel ? analysisTools.markups : nil)
        let controls = gameActions.playControls(using: ogs, review: appReviewCoordinator)
        var enter = enterAnalysisCoordinate
        if WindowCommandHost.isSupported, preview == nil, controls.availability.actions.contains(.enterCoordinate) {
            enter = { controls.perform(.enterCoordinate) }
        }
        return BoardReading(position: preview ?? pendingPosition ?? game.currentPosition,
                            pending: preview == nil ? pendingMove : nil, showsPreview: preview != nil,
                            testValue: testBoardValue,
                            enterCoordinate: enter,
                            scoring: preview == nil && game.gamePhase == .stoneRemoval, markups: marks ?? [:])
    }

    private var testBoardValue: String? {
        #if DEBUG && MAIN_APP
        if SurroundUITestContract.isEnabled,
           !ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.boardReadingLaunchArgument) {
            return boardUITestAccessibilityValue
        }
        #endif
        return nil
    }

    #if DEBUG && MAIN_APP
    private var boardUITestAccessibilityValue: String {
        if let preview = displayedChatItem?.preview,
           let position = preview.position {
            return boardUITestAccessibilityValue(
                position: position,
                variation: preview.variation,
                markups: preview.variation?.markups ?? [:]
            )
        }
        if let analyticsPosition,
           showsAnalysisPanel {
            return boardUITestAccessibilityValue(
                position: analyticsPosition,
                variation: game.moveTree.variation(to: analyticsPosition),
                markups: analyzeMarkups(for: analyticsPosition)
            )
        }
        return boardUITestAccessibilityValue(
            position: game.currentPosition,
            variation: nil,
            markups: [:]
        )
    }

    private func boardUITestAccessibilityValue(
        position: BoardPosition,
        variation: Variation?,
        markups: BoardMarkups
    ) -> String {
        let markerSuffix = boardUITestMarkerSuffix(markups)
        if let variation {
            return "variation:\(variation.basePosition.lastMoveNumber):"
                + variation.moves.map { $0.toOGSString() }
                    .joined(separator: "-")
                + markerSuffix
        }
        return "position:\(position.lastMoveNumber):"
            + (position.lastMove?.toOGSString() ?? "none")
            + markerSuffix
    }

    private func boardUITestMarkerSuffix(_ markups: BoardMarkups) -> String {
        let encoded = markups.ogsMarks(
            boardWidth: game.width,
            boardHeight: game.height
        )
        guard !encoded.isEmpty else {
            return ""
        }
        return "|marks:"
            + encoded.keys.sorted().map { key in
                "\(key)=\(encoded[key]!)"
            }.joined(separator: ",")
    }
    #endif
    
    var userColor: StoneColor {
        return game.userStoneColor ?? .white
    }

    private func showConditionalVariation(
        _ branch: ConditionalMoveBranch
    ) {
        clearChatPreview()
        analyticsPosition = branch.position
        withAnimation(reduceMotion ? nil : .default) {
            zenMode = false
            displayedPanel = .analyze
        }
    }

    private var openChatVariation: ((OGSChatLine) -> Void)? {
        guard Self.isCatalyst || UIDevice.current.userInterfaceIdiom == .pad,
              game.analysisAvailable else { return nil }
        return { line in
            guard isChatRouteActive, showsChatPanel, let variation = line.variation,
                  let position = game.openChatVariationInAnalysis(line) else { return }
            chatSession.dismissInput()
            resetAnalyzeBoardTool()
            analysisEstimate.clear()
            gameControlState.endOwnEstimate(of: game)
            // Keep the reader's existing annotations when a line is shared
            // again. Bring in marks on any points they haven't edited.
            if !variation.markups.isEmpty {
                analyzeMarkupsByPosition[ObjectIdentifier(position), default: [:]]
                    .merge(variation.markups) { existing, _ in existing }
            }
            analysisPositionSelection.wrappedValue = position
        }
    }

    private var canShareSelectedVariation: Bool {
        guard game.analysisAvailable,
              ogs.user != nil,
              let analyticsPosition else {
            return false
        }
        return shareableVariation(at: analyticsPosition) != nil
    }

    private func shareableVariation(
        at position: BoardPosition
    ) -> Variation? {
        let markups = analyzeMarkups(for: position)
        if var variation = game.moveTree.variation(to: position) {
            variation.markups = markups
            return variation
        }

        guard !markups.isEmpty,
              game.moveTree.indexByBoardPosition[ObjectIdentifier(position)]
                == 0 else {
            return nil
        }
        return Variation(
            position: position,
            basePosition: position,
            moves: [],
            markups: markups
        )
    }

    private func beginSharingSelectedVariation() {
        guard canShareSelectedVariation,
              let analyticsPosition,
              let variation = shareableVariation(at: analyticsPosition) else {
            return
        }

        #if SURROUND_ANIMATION_DIAGNOSTICS
        SurroundAnimationDiagnostics.record(
            "share.begin", ownerID: animationObservationID,
            focusRequestID: variationShareDraft.wrappedValue?.focusRequestID,
            fields: ["compact": String(compact)]
        )
        #endif

        analyticsPendingMove = nil
        analyticsPendingPosition = nil
        clearChatPreview()
        variationShareDraft.wrappedValue = VariationShareDraft(
            gameID: game.ID,
            variation: variation
        )
        #if SURROUND_ANIMATION_DIAGNOSTICS
        SurroundAnimationDiagnostics.record(
            "share.draftAssigned", ownerID: animationObservationID,
            focusRequestID: variationShareDraft.wrappedValue?.focusRequestID
        )
        #endif
        withAnimation(reduceMotion ? nil : .default) {
            showsCompactChatBoard.wrappedValue = false
            interaction.beginChatInteraction()
        }
    }

    private func cancelVariationSharing() {
        #if SURROUND_ANIMATION_DIAGNOSTICS
        SurroundAnimationDiagnostics.record(
            "share.cancel", ownerID: animationObservationID,
            focusRequestID: variationShareDraft.wrappedValue?.focusRequestID
        )
        #endif
        variationShareDraft.wrappedValue = nil
    }

    private func finishVariationSharing() {
        #if SURROUND_ANIMATION_DIAGNOSTICS
        SurroundAnimationDiagnostics.record(
            "share.finished", ownerID: animationObservationID,
            focusRequestID: variationShareDraft.wrappedValue?.focusRequestID
        )
        #endif
        variationShareDraft.wrappedValue = nil
    }
    
    var topLeftPlayerColor: StoneColor {
        if game.isUserPlaying {
            return userColor.opponentColor()
        } else {
            return .black
        }
    }

    /// What the Analyze bar's chip says: nothing until an estimate is asked
    /// for, then the selected position's lead once it has come.
    private var analysisEstimateChip: AnalyzeControlBar.Estimate? {
        guard analysisEstimate.isActive else { return nil }
        guard let analyticsPosition,
              let difference = analysisEstimate.difference(for: analyticsPosition, in: game) else { return .estimating }
        return .difference(difference)
    }

    private func estimateSelectedPosition() {
        guard game.analysisAvailable, let analyticsPosition else {
            analysisEstimate.clear()
            return
        }
        analyticsPendingMove = nil
        analyticsPendingPosition = nil
        clearChatPreview()
        analysisEstimate.estimate(analyticsPosition, on: game.computeQueue)
    }

    func analyzeControlBar(verticalTree: Bool) -> some View {
        let state = analyzeControlBarConditionalState
        return AnalyzeControlBar(
            moveTree: game.moveTree,
            selectedPosition: analysisPositionSelection,
            preferredNextPositionByPosition: $preferredNextPositionByPosition,
            boardTool: analysisToolSelection,
            markups: analyticsPosition.map {
                analyzeMarkups(for: $0)
            } ?? [:],
            analysisAvailable: game.analysisAvailable,
            canShareVariation: canShareSelectedVariation,
            canAddConditionalMoves: state.canAdd,
            addReplacesConditionalVariations:
                state.addReplacesVariations,
            canRemoveConditionalMoves: state.canRemove,
            showsConditionalMoveQuickAction:
                hasUsedAddToConditionalMoves,
            canDeleteSelectedBranch: state.canDeleteBranch,
            deletesConditionalVariations:
                state.deletesVariations,
            shareVariation: beginSharingSelectedVariation,
            addToConditionalMoves: addSelectedVariationToConditionalMoves,
            removeFromConditionalMoves:
                removeSelectedVariationFromConditionalMoves,
            deleteBranch: deleteAnalysisBranch,
            verticalTree: verticalTree,
            currentPosition: game.currentPosition,
            estimate: analysisEstimateChip,
            estimateScore: estimateSelectedPosition,
            clearEstimate: { analysisEstimate.clear() },
            enterCoordinate: enterAnalysisCoordinate
        )
    }

    private var conditionalMoveSubmissionPending: Bool {
        ogs.isConditionalMoveSubmissionPending(gameID: game.ogsID)
    }

    private func resetAnalyzeBoardTool() {
        analyzeBoardTool = .moves
        analyticsPendingMove = nil
        analyticsPendingPosition = nil
    }

    private var analyzeControlBarConditionalState:
        AnalyzeControlBarConditionalState {
        var state = AnalyzeControlBarConditionalState()
        guard game.analysisAvailable, let analyticsPosition else {
            return state
        }

        guard !conditionalMoveSubmissionPending else {
            return state
        }

        let canStructurallyDelete =
            game.moveTree.canStructurallyRemoveBranch(
                startingAt: analyticsPosition
            )
        var selectedVariationIDs = Set<ConditionalVariationID>()
        if canStructurallyDelete {
            selectedVariationIDs =
                game.moveTree.conditionalVariationIDs(
                    inSubtreeStartingAt: analyticsPosition
                )
            state.deletesVariations = !selectedVariationIDs.isEmpty
            if selectedVariationIDs.isEmpty {
                state.canDeleteBranch = true
            }
        }

        guard let ownerID = ogs.user?.id else {
            return state
        }

        let additionEffect = game.conditionalMoveAdditionEffect(
            endingAt: analyticsPosition,
            ownerID: ownerID
        )
        state.canAdd = additionEffect == .addsVariation
            || additionEffect == .replacesExistingVariations
        state.addReplacesVariations =
            additionEffect == .replacesExistingVariations
        state.canRemove = game.canRemoveConditionalMoveVariation(
            endingAt: analyticsPosition,
            ownerID: ownerID
        )
        if canStructurallyDelete && !selectedVariationIDs.isEmpty {
            state.canDeleteBranch =
                game.canRemoveConditionalMoveVariations(
                    selectedVariationIDs,
                    ownerID: ownerID
                )
        }
        return state
    }

    private func addSelectedVariationToConditionalMoves() {
        guard !conditionalMoveSubmissionPending,
              let analyticsPosition,
              let ownerID = ogs.user?.id,
              let plan = game.conditionalMovePlanByAddingVariation(
                endingAt: analyticsPosition,
                ownerID: ownerID
              ) else {
            return
        }
        hasUsedAddToConditionalMoves = true
        userDefaults[.hasUsedAddToConditionalMoves] = true
        submitConditionalMovePlan(plan)
    }

    private func removeSelectedVariationFromConditionalMoves() {
        guard !conditionalMoveSubmissionPending,
              let analyticsPosition,
              let ownerID = ogs.user?.id,
              let plan = game.conditionalMovePlanByRemovingVariation(
                endingAt: analyticsPosition,
                ownerID: ownerID
              ) else {
            return
        }
        submitConditionalMovePlan(plan)
    }

    private func deleteAnalysisBranch(startingAt position: BoardPosition) {
        guard let parentPosition = position.previousPosition,
              game.moveTree.canStructurallyRemoveBranch(
                startingAt: position
              ) else {
            return
        }

        let variationIDs = game.moveTree.conditionalVariationIDs(
            inSubtreeStartingAt: position
        )
        guard !variationIDs.isEmpty else {
            completeAnalysisBranchDeletion(
                startingAt: position,
                parentPosition: parentPosition
            )
            return
        }
        guard let ownerID = ogs.user?.id,
              let plan = game.conditionalMovePlanByRemovingVariations(
                variationIDs,
                ownerID: ownerID
              ) else {
            showingConditionalMoveSubmissionError = true
            return
        }
        submitConditionalMovePlan(plan) {
            completeAnalysisBranchDeletion(
                startingAt: position,
                parentPosition: parentPosition,
                reportsConditionalMoveFailure: true
            )
        }
    }

    private func completeAnalysisBranchDeletion(
        startingAt position: BoardPosition,
        parentPosition: BoardPosition,
        reportsConditionalMoveFailure: Bool = false
    ) {
        if game.moveTree.contains(position) {
            guard let destination = game.moveTree.removeBranch(
                startingAt: position
            ) else {
                if reportsConditionalMoveFailure {
                    showingConditionalMoveSubmissionError = true
                }
                return
            }
            analyticsPosition = destination
            reconcileStudy()
        } else if game.moveTree.contains(parentPosition) {
            analyticsPosition = parentPosition
        }
    }

    private func submitConditionalMovePlan(
        _ plan: ConditionalMovePlan,
        onSuccess: (() -> Void)? = nil
    ) {
        // From iOS 26 on, SwiftUI doesn't show an alert that is asked for
        // while a bar button's popover is open, such as Conditional moves,
        // and leaves its flag on. Off again, it can show the next failure.
        showingConditionalMoveSubmissionError = false
        conditionalMoveRequest.performRequest(
            gameID: game.ID,
            accountID: ogs.user?.id,
            publisher: { ogs.submitConditionalMovePlan(plan, for: game) },
            receiveValue: { onSuccess?() },
            receiveFailure: { _ in showingConditionalMoveSubmissionError = true }
        )
    }
    
    private var showsChatPanel: Bool {
        !zenMode && interaction.isChatVisible
    }

    // MARK: Connection status

    private static var isCatalyst: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }

    /// Where this game says the window's connection is down, by the rule the
    /// toolbar follows, from the same inputs and the chat preview this view
    /// keeps: never from what a layout drew.
    private var connectionPlacement: GameConnectionPlacement {
        GameConnectionPlacement(GameConnectionPlacement.Input(
            game: game, blocksActions: blocksLiveGameActions, panel: interaction.panel,
            restoresChatPanel: restoresChatPanel, showsChatPreview: showsChatPreview,
            isVerticalToolbar: isVerticalToolbar, isZen: zenMode, isCatalyst: Self.isCatalyst
        ))
    }

    /// What the body's clocks add to the socket's own state.
    private var clockConnection: GameDetailClockConnection {
        GameDetailClockConnection(
            hasConnected: connection.hasConnected,
            marksOneClock: connectionPlacement.clocks == .oneClock && connection.status.showsInGame
        )
    }

    private var usesMacLayout: Bool { Self.isCatalyst && !compact }

    private func actionRow(horizontal: Bool = true, columnRow: Bool = false, wrapsMainAction: Bool = false,
                           alignsControlsToBottom: Bool = false, alignsControlsToLeading: Bool = false,
                           alignsMoreToTrailing: Bool = false) -> GameControlRow {
        GameControlRow(game: game, state: gameControlState,
                       usesMacLayout: usesMacLayout,
                       horizontal: horizontal, columnRow: columnRow, wrapsMainAction: wrapsMainAction,
                       alignsControlsToBottom: alignsControlsToBottom,
                       alignsControlsToLeading: alignsControlsToLeading,
                       alignsMoreToTrailing: alignsMoreToTrailing,
                       pendingMove: $pendingMove, pendingPosition: $pendingPosition,
                       goToNextGame: goToNextGame, stoneRemovalOption: $stoneRemovalOption,
                       connectionAction: connectionPlacement.action,
                       connectionWords: connection.status.gameActionWords(hasConnected: connection.hasConnected,
                                                                          socket: ogs.socketStatus),
                       chatPreview: chatPreviewShowing,
                       endChatPreview: clearChatPreview,
                       previewOnly: showsAnalysisPanel, windowActions: windowActions)
    }


    private var gameActions: GameControlRow {
        actionRow()
    }

    private var blocksLiveGameActions: Bool {
        gameControlState.blocksGameActions || ogs.hasPendingMove(in: game)
    }

    private var canLeavePage: Bool {
        !hasBoardEdits
            && !chatSession.hasUnsentDraft && !chatSession.isSending && variationShareDraft.wrappedValue == nil
            && !blocksLiveGameActions && !conditionalMoveRequest.isBusy
            && gameControlState.confirmation == nil && gameControlState.rematchPresentation == nil
            && gameControlState.coordinateRequest == nil && analysisEntry == nil
    }

    private var windowStudy: GameWindowStudy {
        GameWindowStudy(position: analyticsPosition, preferred: preferredNextPositionByPosition,
                        markups: analyzeMarkupsByPosition)
    }

    private var windowMode: GameWindowMode {
        GameWindowMode(chat: interaction.isChatVisible, analysis: interaction.isAnalyzing, zen: zenMode)
    }

    private var windowActions: GameWindowActions? {
        guard AppWindowCoordinator.supportsGameWindows, navigation.gameWindow == nil,
              let id = game.ogsID, id > 0 else { return nil }
        let finish = navigation.moveCompletion(for: game, on: stackRouter, route: owningStackRoute)
        let canMove = !attachedGameWindows.values.contains(.game(id)) && finish != nil && canLeavePage
        return GameWindowActions(canMove: canMove) { move in
            guard isVisibleForAppReview, isChatRouteActive, ogs.superchatCover == nil,
                  !move || (canMove && canLeavePage) else { return }
            let mode = windowMode, study = windowStudy
            guard let request = GameWindowRequest(game: game, mode: mode, study: study, accountID: ogs.user?.id,
                                                  finish: {
                // Another click or markup while UIKit creates the scene
                // belongs to the source. Leave that page open too.
                if move && canLeavePage && windowStudy == study && windowMode == mode { finish?() }
            }) else { return }
            AppWindowCoordinator.shared.show(request, using: openWindow)
        }
    }

    private var commandTarget: GameCommandTarget? {
        guard let toolbarActions, isChatRouteActive, isVisibleForAppReview,
              gameControlState.confirmation == nil, gameControlState.rematchPresentation == nil,
              gameControlState.coordinateRequest == nil, analysisEntry == nil else { return nil }
        let analysis = showsAnalysisPanel && !showsChatPreview ? AnalysisNavigation(
            moveTree: game.moveTree, selectedPosition: analysisPositionSelection,
            preferredNextPositionByPosition: $preferredNextPositionByPosition,
            currentPosition: game.currentPosition
        ) : nil
        return GameCommandTarget(
            nav: navigation, controls: gameActions.playControls(using: ogs, review: appReviewCoordinator),
            toolbar: toolbarActions, session: chatSession, analysis: analysis,
            enterAnalysisCoordinate: enterAnalysisCoordinate,
            setCoordinates: { showsBoardCoordinates = $0 },
            estimateAnalysis: estimateSelectedPosition,
            isVisible: { isVisibleForAppReview && isChatRouteActive && analysisEntry == nil },
            windowActions: windowActions,
            coordinates: showsBoardCoordinates
        )
    }

    private var recoveryHeight: CGFloat {
        gameControlState.scoringNotice == nil ? 0 : max(72, 72 * min(clockScale, 1.65))
    }

    private var recoveryBanner: some View {
        Group {
            if gameControlState.scoringNotice != nil {
                gameActions.recoveryStatus
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// v149: both column chips keep their second line (rank, Rengo's Next)
    /// unless it is empty for both or the column's cards wrap.
    private func columnChipSecondLine(_ plan: GameDetailLayoutPlan) -> Bool {
        GameDetailPlayerIdentity.columnChipsHaveSecondLine(game: game, hidesRank: hidesRank)
            && !plan.compactColumnIdentityDropsSecondLine
    }

    private func actionCorner(plan: GameDetailLayoutPlan, columnStyle: ColumnIdentityStyle) -> some View {
        let compactIdentity = compact && !plan.verticalActions && dynamicTypeSize < .xxxLarge
            && plan.hidesOpponentIdentity
        let stacksCorner = plan.verticalActions || plan.columnActionRow
        let layout = stacksCorner
            ? AnyLayout(VStackLayout(alignment: plan.horizontalActionsInColumn ? .leading : .trailing, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        // A row hugs its content at the trailing edge. A leading Spacer would
        // also take the stack's 10 pt spacing, which your name needs (iPhone
        // 15 Pro: "Submit move" left it 105 of its 110 pt).
        return layout {
            if !showsAnalysisPanel || showsChatPreview {
                actionRow(horizontal: !plan.verticalActions || plan.horizontalActionsInColumn,
                          columnRow: plan.columnActionRow,
                          wrapsMainAction: plan.wrapsMainAction,
                          alignsControlsToBottom: zenMode,
                          alignsControlsToLeading: plan.horizontalActionsInColumn,
                          alignsMoreToTrailing: plan.trailsMoreInColumn)
                    .layoutPriority(stacksCorner ? 1 : 0)
            }
            #if targetEnvironment(macCatalyst)
            if !compact && !zenMode {
                // In Analysis the preview stands alone. Give its label the
                // space left by the player name before expanding the gap.
                Spacer(minLength: 0)
                    .layoutPriority(showsAnalysisPanel && showsChatPreview && !stacksCorner ? -1 : 0)
            }
            #endif
            if !plan.hidesActionIdentity {
                GameDetailPlayerIdentity(game: game, color: topLeftPlayerColor.opponentColor(),
                                         vertical: stacksCorner && plan.verticalOpponentIdentity,
                                         facesBoard: stacksCorner,
                                         compactHeader: compactIdentity,
                                         columnAvatarSize: plan.compactColumnIdentity ? 32 : columnStyle.avatarSize,
                                         columnPadding: columnStyle.padding,
                                         compactColumn: plan.compactColumnIdentity,
                                         columnSecondLine: columnChipSecondLine(plan),
                                         wrapsName: plan.wrapsColumnNames,
                                         showsCaptures: Self.isCatalyst && plan.clocksInHeader)
                    .frame(maxWidth: stacksCorner ? .infinity : nil,
                           alignment: stacksCorner && !plan.compactColumnIdentity ? .leading : .trailing)
                    .layoutPriority(stacksCorner ? 0 : 1)
            }
        }
        .sceneControlReservation(theme.usesSceneControlReservations && !plan[.actions].isEmpty)
        .frame(maxWidth: stacksCorner ? nil : .infinity, maxHeight: stacksCorner ? .infinity : nil,
               alignment: stacksCorner ? .bottom : .trailing)
    }

    /// Using the conversation keeps chat the open panel. A chat that is closing
    /// (its views fade out briefly) never re-presents itself, for example when
    /// its field regains focus after the toolbar's overflow menu closes.
    private func chatInteractionOccurred() {
        guard showsChatPanel else { return }
        interaction.beginChatInteraction()
    }

    // Opening chat never focuses the field; the keyboard appears only when
    // the field is tapped. Sharing a variation still requests focus itself.
    private var conversationPanel: some View {
        ChatLog(game: game, session: chatSession, page: chatPage, selection: chatSelection,
                pointerPreview: Binding(get: { hoveredChatItem }, set: { item in
                    // Recheck after the hover delay. A blocked preview must
                    // not spring up when the player clears the stone.
                    hoveredChatItem = allowsChatHover ? item : nil
                }),
                selectedChannel: selectedChatChannel,
                variationShareDraft: currentGameVariationShareDraft,
                showsComposer: false,
                onInteraction: chatInteractionOccurred,
                onVariationShared: finishVariationSharing,
                onCancelVariationSharing: cancelVariationSharing,
                openInAnalysis: openChatVariation)
            .background(GameDetailAppearance.panel)
            #if DEBUG && MAIN_APP
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                guard SurroundUITestContract.isEnabled else { return }
                let entry = "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
                if chatPanelLayoutSizes.last != entry && chatPanelLayoutSizes.count < 64 {
                    chatPanelLayoutSizes.append(entry)
                }
            }
            .onDisappear { chatPanelLayoutSizes = [] }
            #endif
    }

    private var chatComposerHeight: CGFloat {
        guard ogs.user != nil else { return 0 }
        return currentGameVariationShareDraft.wrappedValue == nil
            ? messageComposerHeight : variationComposerHeight
    }

    private var chatComposer: some View {
        NewChatInput(game: game, session: chatSession, page: chatPage,
                     selectedChannel: selectedChatChannel,
                     variationShareDraft: currentGameVariationShareDraft,
                     onInteraction: chatInteractionOccurred,
                     onVariationShared: finishVariationSharing,
                     onCancelVariationSharing: cancelVariationSharing)
            .id(chatSession.composerPresentationID)
            .frame(minHeight: GameChatMetrics.minimumComposerHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                let height = max(GameChatMetrics.minimumComposerHeight, height)
                if currentGameVariationShareDraft.wrappedValue == nil {
                    if messageComposerHeight != height { messageComposerHeight = height }
                } else if variationComposerHeight != height {
                    variationComposerHeight = height
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background(GameDetailAppearance.panel)
            .overlay(alignment: .top) { Divider().allowsHitTesting(false) }
    }

    private func analysisPanel(plan: GameDetailLayoutPlan) -> some View {
        AnalyzeTreeView(game: game, selectedPosition: analysisPositionSelection,
                        vertical: plan.verticalAnalysisTree)
            #if targetEnvironment(macCatalyst)
            .id(plan.verticalAnalysisTree)
            .modifier(MacGamePanelHeading(title: game.analysisAvailable ? "Analysis" : "Playback",
                                          panel: .analysis, side: plan.verticalAnalysisTree))
            #else
            .background(GameDetailAppearance.panel, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            #endif
    }

    @ViewBuilder private func analysisTools(plan: GameDetailLayoutPlan) -> some View {
        #if targetEnvironment(macCatalyst)
        if usesMacLayout && !plan.verticalAnalysisTree {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(game.analysisAvailable ? "Analysis" : "Playback")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if let position = analyticsPosition {
                        Text("Move \(position.lastMoveNumber)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(theme.detailSecondaryForeground)
                    }
                }
                .padding(.horizontal, GameChatMetrics.horizontalInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .modifier(MacGamePanelHandle(panel: .analysis))
                analyzeControlBar(verticalTree: false)
            }
            .background(GameDetailAppearance.panel)
            .overlay(alignment: .trailing) { Divider() }
        } else {
            analyzeControlBar(verticalTree: plan.verticalAnalysisTree)
        }
        #else
        analyzeControlBar(verticalTree: plan.verticalAnalysisTree)
        #endif
    }

    /// The display's fold across the game's content, divided or not (Book and
    /// Open). Game Detail reads it too, for the Zen layout drawn here.
    static func availablePanelDivision(in geometry: GeometryProxy) -> CGRect? {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            return geometry.reservedRegions(kind: .division, options: .includeInactive)
                .first.map(\.frame)
        }
        #endif
        return nil
    }

    /// The fold where it divides the game's content (Book).
    static func activeDivision(in geometry: GeometryProxy) -> CGRect? {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            // ReservedRegion.frame already includes its interaction margins.
            // Expanding it again needlessly takes space from both screen panes.
            return geometry.reservedRegions(kind: .division)
                .first(where: \.isActive).map(\.frame)
        }
        #endif
        return nil
    }

    private struct ColumnIdentityStyle {
        let avatarSize: CGFloat
        let padding: CGFloat
    }

    private func columnIdentityStyle(in geometry: GeometryProxy) -> ColumnIdentityStyle {
        if compact { return .init(avatarSize: 40, padding: 5) }
        if let division = Self.activeDivision(in: geometry), division.width > division.height {
            return .init(avatarSize: 56, padding: 8)
        }
        return .init(avatarSize: 52, padding: 8)
    }

    private func layoutPlan(in geometry: GeometryProxy, columnStyle: ColumnIdentityStyle) -> GameDetailLayoutPlan {
        let actionMetrics = GameControlRowMetrics(dynamicTypeSize: dynamicTypeSize, locale: locale,
                                                 phase: game.gamePhase,
                                                 relabelsOffline: connectionPlacement.action == .relabelled,
                                                 usesMacLayout: usesMacLayout)
        // v149: the Duo Closed landscape column's detail lines, measured for
        // the values the cards show (the disconnect snapshot while offline).
        let connected = ogs.socketStatus == .connected
        let frozenClock = connected ? nil : game.disconnectedClock
        func columnDetail(fullCards: Bool) -> GameDetailColumnDetailLayouts {
            GameDetailColumnDetailLayouts(game: game, fullCards: fullCards, cardWidth: 126,
                                          scale: min(clockScale, 1.65),
                                          clockOverride: frozenClock, isConnected: connected,
                                          horizontalPadding: GameDetailClockPair.horizontalContentPadding(
                                            theme: theme, leading: fullCards ? 10 : 8, compact: !fullCards))
        }
        var plan = GameDetailLayoutPlan(
            size: festivalViewport?.size ?? geometry.size, compact: compact, zen: zenMode,
            analyze: showsAnalysisPanel, chat: showsChatPanel,
            hidesBoard: !showsCompactChatBoard.wrappedValue,
            keyboard: attachedKeyboardVisible,
            accessibility: dynamicTypeSize.isAccessibilitySize,
            foldsClock: dynamicTypeSize >= .xxxLarge, clockScale: min(clockScale, 1.65),
            actionSize: actionMetrics.horizontalSize, actionMetrics: actionMetrics,
            composerHeight: chatComposerHeight, keyboardOverlap: keyboardOverlap,
            division: Self.activeDivision(in: geometry), panelDivision: Self.availablePanelDivision(in: geometry),
            usesVerticalToolbar: festivalViewport?.verticalToolbar ?? (isVerticalToolbar || verticalToolbarPose),
            zenBoardCenterY: zenBoardCenterY,
            identityRowHeight: GameDetailPlayerIdentity.rowHeight(dynamicTypeSize: dynamicTypeSize),
            identityTwoLineRowHeight: GameDetailPlayerIdentity.twoLineRowHeight(dynamicTypeSize: dynamicTypeSize),
            identityColumnHeight: GameDetailPlayerIdentity.columnHeight(
                dynamicTypeSize: dynamicTypeSize, avatarSize: columnStyle.avatarSize,
                padding: columnStyle.padding),
            opponentSharesStatusWhenFolded: compact && UIDevice.current.userInterfaceIdiom == .pad
                && Self.availablePanelDivision(in: geometry) == nil,
            recoveryHeight: recoveryHeight,
            fullClockFooterWidth: GameDetailClockPair.fullFooterWidth(game: game, scale: min(clockScale, 1.65), theme: theme),
            compactClockLineWidth: GameDetailClockPair.compactLineWidth(game: game, scale: min(clockScale, 1.65), theme: theme),
            compactClockBorderAllowance: theme.compactClockBorderAllowance,
            narrowChipWidth: GameDetailClockPair.narrowChipWidth(game: game, scale: min(clockScale, 1.65), theme: theme),
            spaciousNarrowChipWidth: GameDetailClockPair.narrowChipWidth(game: game, scale: min(clockScale, 1.65),
                                                                         spacious: true, theme: theme),
            compactColumnIdentityHeight: GameDetailPlayerIdentity.compactColumnHeight(
                dynamicTypeSize: dynamicTypeSize,
                secondLine: GameDetailPlayerIdentity.columnChipsHaveSecondLine(game: game, hidesRank: hidesRank)),
            compactColumnIdentityShortHeight: GameDetailPlayerIdentity.compactColumnHeight(
                dynamicTypeSize: dynamicTypeSize, secondLine: false),
            columnDetail: columnDetail(fullCards: true), compactColumnDetail: columnDetail(fullCards: false),
            chromeBandTop: chromeBandTop, boardDepth: boardDepthPlacement,
            alignsPlayerChipsToGrid: theme == .reefLight,
            usesMacLayout: usesMacLayout, macArrangement: macArrangement)
        if let top = festivalViewport?.top, top != 0 {
            plan.frames = plan.frames.mapValues { $0.isEmpty ? .zero : $0.offsetBy(dx: 0, dy: top) }
        }
        return plan
    }

    /// How the board draws inside its slot. Every board this screen shows has the game's size.
    private var boardDepthPlacement: BoardDepthPlacement {
        BoardDepthPlacement(boardWidth: game.currentPosition.width, boardHeight: game.currentPosition.height,
                            showsCoordinates: showsBoardCoordinates, displayScale: displayScale,
                            depth: boardAppearance.boardDepth)
    }

    #if DEBUG && MAIN_APP
    private var clockModelDiagnostic: String {
        let black = game.clock?.blackTime.timeLeft.map { timeString(timeLeft: $0) } ?? "-"
        let white = game.clock?.whiteTime.timeLeft.map { timeString(timeLeft: $0) } ?? "-"
        return "black=\(black);white=\(white);frozen=\(game.disconnectedClock != nil)"
    }

    private func layoutDiagnostic(in geometry: GeometryProxy, plan: GameDetailLayoutPlan) -> String {
        var value = "content=\(geometry.size);global=\(geometry.frame(in: .global));safeArea=\(geometry.safeAreaInsets);board=\(plan[.board])"
        value += ";drawnBoard=\(boardDepthPlacement.visibleBoard(in: plan[.board]))"
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            let regions = geometry.reservedRegions(kind: .division, options: .includeInactive)
            for region in regions {
                value += ";division(active=\(region.isActive),frame=\(region.frame),margins=\(region.margins))"
            }
        }
        #endif
        return value
    }
    #endif

    private var gameContent: some View {
        GeometryReader { geometry in
            let columnStyle = columnIdentityStyle(in: geometry)
            let plan = layoutPlan(in: geometry, columnStyle: columnStyle)
            // Chat and Analyze come and go at full size, with the same fade and
            // slide. Entering Zen is the exception: it can move the content up,
            // and a message list or a tree that moves while it leaves is laid
            // out again and again. So a panel that Zen hides leaves at once.
            let chatTransition = GameDetailPanelTransition(panel: plan[.chat], board: plan[.board])
            let analysisTransition = GameDetailPanelTransition(panel: plan[.analysis], board: plan[.board])
            let opponentFacesBoard = plan.verticalActions
                || (plan[.opponent].width > 0 && plan[.opponent].maxX < plan[.board].minX)
            GameDetailLayout(plan: plan) {
                // Keep this board in a single structural slot across every pose,
                // panel and Zen transition. Selection lives in this screen. The
                // layout animates its frame, so it redraws at every size.
                boardView
                    .gameDetailSlot(.board, plan: plan)
                GameDetailClockPair(game: game, topLeftPlayerColor: topLeftPlayerColor,
                                    stacked: plan.stackedClocks, style: plan.clockStyle,
                                    narrowFullCards: plan.narrowFullClocks,
                                    narrowCompactCards: plan.narrowCompactClocks,
                                    spaciousCompact: plan.spaciousCompactClocks,
                                    columnCards: plan.columnClockCards,
                                    columnDetailLayouts: plan.columnDetailLayouts,
                                    columnCardsGrow: plan.columnCardsGrow,
                                    showsCurrentPlayerOnly: plan.showsCurrentPlayerClockOnly,
                                    fullCardScale: plan.fullClockScale,
                                    showsRoleNames: plan.hidesIdentity && !zenMode && dynamicTypeSize.isAccessibilitySize,
                                    blocksGameActions: blocksLiveGameActions,
                                    showsStatus: true, connection: clockConnection)
                    .gameDetailSlot(.clocks, plan: plan)
                recoveryBanner
                    .gameDetailSlot(.status, plan: plan).zIndex(2)
                HStack(spacing: 12) {
                    GameDetailPlayerIdentity(game: game, color: topLeftPlayerColor,
                                             vertical: plan.verticalOpponentIdentity,
                                             facesBoard: opponentFacesBoard,
                                             columnAvatarSize: plan.compactColumnIdentity ? 32 : columnStyle.avatarSize,
                                             columnPadding: columnStyle.padding,
                                             compactColumn: plan.compactColumnIdentity,
                                             columnSecondLine: columnChipSecondLine(plan),
                                             wrapsName: plan.wrapsColumnNames,
                                             showsCaptures: Self.isCatalyst && plan.clocksInHeader)
                        .sceneControlReservation(theme.usesSceneControlReservations && !plan[.opponent].isEmpty)
                        .layoutPriority(1)
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: opponentFacesBoard ? .topTrailing : .leading)
                    .gameDetailSlot(.opponent, plan: plan)
                actionCorner(plan: plan, columnStyle: columnStyle)
                    .gameDetailSlot(.actions, plan: plan)
                GameDetailPanelSlot(slot: .analysis, plan: plan, isShown: showsAnalysisPanel,
                                    transition: analysisTransition, leavesAtOnce: zenMode) {
                    analysisPanel(plan: plan)
                        .modifier(SummitMistAtmosphereExclusion())
                }
                GameDetailPanelSlot(slot: .analysisControls, plan: plan, isShown: showsAnalysisPanel,
                                    transition: analysisTransition, leavesAtOnce: zenMode) {
                    analysisTools(plan: plan)
                        .modifier(SummitMistAtmosphereExclusion())
                }
                // On Book the scroll view fills the pane, but a short card
                // leaves room for the walkway below its painted background.
                GameDetailInformationCard(game: game,
                                          reservesVisibleCard: theme == .festivalDeck && !plan[.information].isEmpty)
                    .gameDetailSlot(.information, plan: plan)
                GameDetailPanelSlot(slot: .chat, plan: plan, isShown: showsChatPanel,
                                    transition: chatTransition, leavesAtOnce: zenMode) {
                    conversationPanel
                        #if targetEnvironment(macCatalyst)
                        .modifier(MacGamePanelHeading(title: "Chat", panel: .chat))
                        #else
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12))
                        #endif
                        .modifier(SummitMistAtmosphereExclusion())
                }
                GameDetailPanelSlot(slot: .composer, plan: plan, isShown: showsChatPanel && ogs.user != nil,
                                    transition: chatTransition, leavesAtOnce: zenMode) {
                    chatComposer.clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
                        .modifier(SummitMistAtmosphereExclusion())
                }
            }
            .transformAnchorPreference(key: GameDetailForegroundAnchorsKey.self, value: .bounds) { anchors, bounds in
                guard theme.usesSceneControlReservations else { return }
                let panels = [plan[.clocks], plan[.status], plan[.analysis], plan[.analysisControls],
                              theme == .koiPond ? plan[.information] : .zero, plan[.chat], plan[.composer]]
                anchors.sceneLayout = GameDetailSceneLayout(bounds: bounds, panels: panels.filter { !$0.isEmpty },
                                                            showsBoard: !plan[.board].isEmpty)
            }
            .preference(key: GameDetailClocksInHeaderPreferenceKey.self, value: plan.clocksInHeader)
            .preference(key: GameDetailCurrentPlayerClockInHeaderPreferenceKey.self,
                        value: plan.clocksInHeader && plan.showsCurrentPlayerClockOnly)
            .preference(key: GameDetailOpponentHeaderPreferenceKey.self,
                        value: plan.hidesOpponentIdentity)
            #if targetEnvironment(macCatalyst)
            .modifier(MacGamePanelArea(game: ObjectIdentifier(game), size: geometry.size))
            .preference(key: MacStagedStoneKey.self, value: pendingMove != nil)
            #endif
            #if DEBUG && MAIN_APP
            .overlay(alignment: .topLeading) {
                if SurroundUITestContract.isEnabled {
                    ZStack {
                        Color.clear.frame(width: 1, height: 1)
                            .allowsHitTesting(false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: "Game layout geometry"))
                            .accessibilityIdentifier("game.layout.geometry")
                            .accessibilityValue(Text(verbatim: layoutDiagnostic(in: geometry, plan: plan)))
                        Color.clear.frame(width: 1, height: 1)
                            .allowsHitTesting(false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: "Chat panel layout sizes"))
                            .accessibilityIdentifier("game.chat.layoutSizes")
                            .accessibilityValue(Text(verbatim: chatPanelLayoutSizes.joined(separator: ";")))
                        // The shared model clock, which keeps ticking locally
                        // while the displayed clocks hold the disconnect value.
                        Color.clear.frame(width: 1, height: 1)
                            .allowsHitTesting(false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: "Clock model"))
                            .accessibilityIdentifier("game.clock.model")
                            .accessibilityValue(Text(verbatim: clockModelDiagnostic))
                    }
                }
            }
            #endif
            .overlay {
                if chatSession.wantsInputFocus && showsChatPanel && attachedKeyboardVisible {
                    // A first tap outside the composer dismisses the on-screen
                    // keyboard without triggering the board, a clock popover, or
                    // an action. With a hardware keyboard nothing covers the
                    // board, so the tap plays and ends editing (below).
                    let outsideChat = Path { path in
                        path.addRect(CGRect(origin: .zero, size: geometry.size))
                        path.addRect(plan[.chat])
                        path.addRect(plan[.composer])
                    }
                    outsideChat.fill(.clear, style: FillStyle(eoFill: true))
                        .contentShape(outsideChat, eoFill: true)
                        .onTapGesture {
                            chatSession.dismissInput()
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        .accessibilityHidden(true)
                }
            }
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                // Hardware keyboard: a tap outside chat ends editing while the
                // board, clock or action under it still receives the tap.
                guard chatSession.wantsInputFocus, showsChatPanel, !attachedKeyboardVisible,
                      !plan[.chat].contains(tap.location), !plan[.composer].contains(tap.location)
                else { return }
                chatSession.dismissInput()
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            })
        }
        .modifier(GameDetailVoiceCountdown(game: game))
    }

    private var presentedGameContent: some View {
        gameContent
        .modifier(GameCommandFocus(target: commandTarget, moveTree: game.moveTree))
        .sheet(item: $analysisEntry) { request in
            BoardCoordinateEntry(request: request.board) { coordinate in
                guard analysisEntry?.id == request.id, analysisEntryApplies else { return }
                if request.board.editsMarks {
                    guard let marks = request.board.updatedMarks(coordinate) else { return }
                    analysisEntry = nil
                    analyzeMarkupsBinding(for: request.board.position).wrappedValue = marks
                } else if let next = request.add(coordinate, in: game, account: ogs.user?.id,
                                                  selected: editableAnalysisPosition, tools: analysisTools) {
                    analysisEntry = nil
                    selectAnalysisMove(next)
                }
            }
        }
        .onChange(of: analysisEntryApplies) { _, applies in
            if !applies { analysisEntry = nil }
        }
        .modifier(GameControlPresentation(
            state: gameControlState,
            game: game,
            pendingMove: $pendingMove,
            pendingPosition: $pendingPosition,
            showsLivePosition: isChatRouteActive && !showsAnalysisPanel && !showsChatPreview,
            stoneRemovalOption: stoneRemovalOption,
            stoneRemovalSelection: stoneRemovalSelection
        ))
        .onChange(of: isChatRouteActive) { _, _ in tellChatWhetherItShows() }
        #if SURROUND_ANIMATION_DIAGNOSTICS
        .surroundAnimationObservation(
            "game.content", ownerID: animationObservationID,
            focusRequestID: variationShareDraft.wrappedValue?.focusRequestID
        )
        .surroundAnimationState(
            "game.layoutState",
            value: "compact=\(compact);horizontal=\(horizontal);analyze=\(interaction.isAnalyzing);attachedKeyboard=\(attachedKeyboardVisible);zen=\(zenMode)",
            ownerID: animationObservationID,
            focusRequestID: variationShareDraft.wrappedValue?.focusRequestID
        )
        #endif
    }

    private var observedGameContent: some View {
        presentedGameContent
        .onChange(of: gameEdit, initial: true) { _, edit in
            guard edit != nil || editLifetime.release != nil else { return }
            stackRouter.reportGameEdit(edit, owner: editOwner)
            if editLifetime.release == nil {
                let stack = stackRouter, owner = editOwner
                editLifetime.release = { [weak stack] in
                    stack?.reportGameEdit(nil, owner: owner)
                }
            }
        }
        .onReceive(game.$currentPosition) { [game] newPosition in
            // Snapshots and undo change the board without a move.
            stoneSoundPlayer.boardChanged(to: newPosition)
            self.pendingMove = nil
            self.pendingPosition = nil
            if !gameControlState.requiresScoringRefresh {
                self.stoneRemovalSelectedPoints.removeAll()
            }
            
            if game.currentPosition === analyticsPosition {
                analyticsPosition = newPosition
            }
        }
        .onReceive(game.moveApplied) { move in
            stoneSoundPlayer.play(move: move, theme: theme,
                                  enabled: soundOnStonePlacement && isVisibleForAppReview)
        }
        .onReceive(game.moveCommits) { commit in
            stoneSoundPlayer.play(commit: commit, theme: theme,
                                  enabled: soundOnStonePlacement && isVisibleForAppReview)
        }
        .onAppear {
            tellChatWhetherItShows()
            isVisibleForAppReview = true
            stoneSoundPlayer.prepare(theme: theme, enabled: soundOnStonePlacement)
            if let incoming = initialWindowStudy.wrappedValue {
                let study = incoming.reconciled(in: game.moveTree, live: game.currentPosition)
                analyticsPosition = study.position
                preferredNextPositionByPosition = study.preferred
                analyzeMarkupsByPosition = study.markups
                initialWindowStudy.wrappedValue = nil
            } else {
                reconcileStudy()
            }
            #if DEBUG && MAIN_APP
            if !hasAppliedUITestScene, navigation.gameWindow == nil {
                hasAppliedUITestScene = true
                OGSService.beginPreviewOpening(game, pendingMove: $pendingMove,
                                               pendingPosition: $pendingPosition, zen: $zenMode)
                let designArtboard = SurroundUITestContract.gameDetailDesignArtboard
                let designAnalysis = designArtboard.map { (22...31).contains($0) || [72, 82].contains($0) } ?? false
                let scene = SurroundUITestContract.compatibilityScene
                if designAnalysis || scene == .gameAnalysis || scene == .finishedGamePlayback {
                    displayedPanel = .analyze
                    DispatchQueue.main.async {
                        if designAnalysis {
                            analyticsPosition = game.moveTree.positionsByLastMoveNumber[
                                SurroundUITestContract.gameDetailDesignAnalysisSelectedMoveNumber
                            ]?.compactMap { $0 }.first {
                                $0.lastMove == .placeStone(
                                    SurroundUITestContract.gameDetailDesignAnalysisSelectedRow,
                                    SurroundUITestContract.gameDetailDesignAnalysisSelectedColumn
                                )
                            } ?? game.currentPosition
                        } else {
                            analyticsPosition = game.positionByLastMoveNumber[
                                SurroundUITestContract.screenshotAnalysisSelectedMoveNumber
                            ] ?? game.currentPosition
                        }
                    }
                } else if scene == .gameChat {
                    displayedPanel = .chat
                }
            }
            #endif
        }
        .task(id: reviewGameObservationIdentity) {
            // Visibility and parent context readiness both restart observation,
            // including when this task starts before the view's onAppear.
            guard !Task.isCancelled else {
                return
            }
            updateReviewGameObservation()
        }
        .onChange(of: theme) { _, _ in
            stoneSoundPlayer.prepare(theme: theme, enabled: soundOnStonePlacement && isVisibleForAppReview)
        }
        .onChange(of: soundOnStonePlacement) { _, _ in
            stoneSoundPlayer.prepare(theme: theme, enabled: soundOnStonePlacement && isVisibleForAppReview)
        }
        .onDisappear {
            isVisibleForAppReview = false
            hoveredChatItem = nil
            stopReviewGameObservation()
            stoneSoundPlayer.reset()
            // This owner survives adaptive layout changes. Leaving its route
            // suspends keyboard focus without discarding the chat draft.
            chatSession.gamePresentationDisappeared(from: chatPage)
            // Preserve analysis, markups, and chat selection across both pushed
            // destinations and tab switches. Game/mode changes below reset
            // them; removing this game route destroys the retained view state.
            #if DEBUG && MAIN_APP
            // The own-game journey's driver compares this with the screen's
            // leaving.
            if let gameControlCycleScreen { GameControlCycleDriver.boardLeft(gameControlCycleScreen) }
            #endif
        }
        .onReceive(game.moveTree.objectWillChange) {
            // The tree publishes before removing nodes. Wait for the edit,
            // leaving a later selection or a different game alone.
            let selected = analyticsPosition
            DispatchQueue.main.async {
                if analyticsPosition === selected { reconcileStudy() }
            }
        }
    }

    private var interactiveGameContent: some View {
        observedGameContent
        .onChange(of: selectedConditionalVariation.wrappedValue) { _, branch in
            guard let branch else { return }
            selectedConditionalVariation.wrappedValue = nil
            guard game.conditionalMoveBranches.contains(where: { $0.id == branch.id }) else { return }
            showConditionalVariation(branch)
        }
        .onChange(of: interaction.isChatVisible) { _, visible in
            if !visible {
                clearChatPreview()
                // A task switch dismisses input; replacing its adaptive host
                // during rotation still preserves focus through the session.
                chatSession.dismissInput()
            }
        }
        .onChange(of: interaction.isAnalyzing, initial: true) { _, analyzing in
            guard analyzing else {
                // An estimate made in Analyze ends with it.
                analysisEstimate.clear()
                return
            }
            // One thing at a time: Analyze takes the board from a chat
            // variation. This screen's estimate of the game ends with
            // `showsAnalysisPanel` below.
            clearChatPreview()
            if analyticsPosition == nil {
                analyticsPosition = game.currentPosition
            }
        }
        .onChange(of: showsAnalysisPanel, initial: true) { _, shows in
            // One thing at a time: Analyze takes the board from this screen's
            // estimate of the game, which has no chip here, and from one
            // still on its way. That is on entering Analyze and on leaving
            // Zen, which keeps Analyze open beneath it and may have asked for
            // an estimate meanwhile.
            if shows { gameControlState.endOwnEstimate(of: game) }
        }
        .onChange(of: analyticsPosition.map { AnalysisEstimate.Selection($0) }) { _, _ in
            // The estimate follows the selected position, and its stones: the
            // game's data can put a handicap on the first position after
            // Analyze selected it.
            if analysisEstimate.isActive { estimateSelectedPosition() }
        }
        .onChange(of: game.currentPosition.estimatedScores != nil) { _, estimated in
            // One thing at a time: an estimate that arrives, from this window
            // or another one on the game, ends a chat variation on the board.
            if estimated { clearChatPreview() }
        }
        .onChange(of: showsChatPanel, initial: true) { _, visible in
            if visible && !chatSession.isWithAnotherPage(than: chatPage) { game.markAllChatAsRead() }
        }
        .onChange(of: allowsChatHover) { _, allowed in
            if !allowed { hoveredChatItem = nil }
        }
        .onChange(of: interaction.analysisResetRevision) { _, _ in
            // Account and game-speed changes reset the session. Panel switches,
            // folding and chat previews retain its position and tools.
            analysisEstimate.clear()
            analyticsPosition = interaction.isAnalyzing ? game.currentPosition : nil
            analyticsPendingMove = nil
            analyticsPendingPosition = nil
            preferredNextPositionByPosition.removeAll()
            resetAnalyzeBoardTool()
        }
        .onChange(of: analyzeBoardTool) { _, newValue in
            if newValue != .moves {
                analyticsPendingMove = nil
                analyticsPendingPosition = nil
            }
        }
        .onChange(of: zenMode) { _, newValue in
            tellChatWhetherItShows()
            if !newValue && currentGameVariationShareDraft.wrappedValue != nil {
                // Leaving Zen explicitly resumes the suspended sharing flow.
                // A size-class change alone keeps any keyboard dismissal.
                chatSession.requestInputFocus()
            }
        }
    }

    var body: some View {
        interactiveGameContent
        .onChange(of: game.ID) { _, _ in
            stoneSoundPlayer.reset()
            stoneSoundPlayer.prepare(theme: theme, enabled: soundOnStonePlacement && isVisibleForAppReview)
            updateReviewGameObservation()
            // Drafts and pending sends belong to the game; GameDetail owns
            // this route's main-channel-on-switch policy.
            tellChatWhetherItShows()
            conditionalMoveRequest.updateContext(gameID: game.ID, accountID: ogs.user?.id)
            showingConditionalMoveSubmissionError = false
            preferredNextPositionByPosition.removeAll()
            pendingMove = nil
            pendingPosition = nil
            stoneRemovalSelectedPoints.removeAll()
            clearChatPreview()
            analysisEstimate.clear()
            analyzeMarkupsByPosition.removeAll()
            resetAnalyzeBoardTool()
            if analyticsPosition != nil {
                // The previous game's position is not in this game's move
                // tree. Keep Analyze on the game that is actually on screen.
                analyticsPosition = game.currentPosition
            }
            // An estimate this screen left on the game it comes back to ends
            // when Analyze shows it, as on entering Analyze.
            if showsAnalysisPanel { gameControlState.endOwnEstimate(of: game) }
        }
        .onChange(of: game.gamePhase) { _, phase in
            if phase != .stoneRemoval { stoneRemovalSelectedPoints.removeAll() }
        }
        .onChange(of: reviewGamePhase) { _, _ in
            updateReviewGameObservation()
        }
        .onChange(of: game.gameData?.timeControl.speed) { _, _ in
            updateReviewGameObservation()
        }
        .onChange(of: game.isUserPlaying) { _, _ in
            updateReviewGameObservation()
        }
        .onChange(of: ogs.user?.id) { _, _ in
            // As with a new game, the old account's sounds and commit go.
            stoneSoundPlayer.reset()
            stoneSoundPlayer.prepare(theme: theme, enabled: soundOnStonePlacement && isVisibleForAppReview)
            chatSession.reset()
            // The new account's chat knows no page yet, and this one may
            // stay on screen, as under a sheet.
            tellChatWhetherItShows()
            conditionalMoveRequest.updateContext(gameID: game.ID, accountID: ogs.user?.id)
            showingConditionalMoveSubmissionError = false
            clearChatPreview()
            analysisEstimate.clear()
            analyzeMarkupsByPosition.removeAll()
            pendingMove = nil
            pendingPosition = nil
            stoneRemovalSelectedPoints.removeAll()
            stopReviewGameObservation()
            updateReviewGameObservation()
        }
        .onChange(of: scenePhase) { _, _ in
            updateReviewGameObservation()
        }
        .onChange(of: game.analysisAvailable) { _, newValue in
            if !newValue {
                resetAnalyzeBoardTool()
                analysisEstimate.clear()
            }
        }
        .onChange(of: game.conditionalMoveBranches.map(\.id)) {
            reconcileStudy()
        }
        .alert(
            "Couldn’t update conditional moves",
            isPresented: $showingConditionalMoveSubmissionError
        ) {} message: {
            Text("Please try again.")
        }
    }
}

#if DEBUG
#Preview("Play — Player info", traits: .fixedLayout(width: 390, height: 844)) {
    @Previewable @State var zenMode = false
    @Previewable @StateObject var chatSession = ChatSessionState()
    @Previewable @State var interaction = GameDetailInteraction(panel: .playerInfo)
    let game = TestData.Ongoing19x19wBot3
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "kata-bot", id: 592684),
        activeGames: [game]
    )

    NavigationView {
        SingleGameView(
            compact: true,
            game: game,
            zenMode: $zenMode,
            interaction: $interaction,
            chatSession: chatSession
        )
        .navigationBarTitleDisplayMode(.inline)
    }
    .environmentObject(ogs)
    .environmentObject(StackRouter())
    .environmentObject(NavigationService())
}

#Preview("Play — Analysis", traits: .fixedLayout(width: 390, height: 844)) {
    @Previewable @State var zenMode = false
    @Previewable @StateObject var chatSession = ChatSessionState()
    @Previewable @State var interaction = GameDetailInteraction(panel: .analyze)
    let game = TestData.Ongoing19x19wBot3
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "kata-bot", id: 592684),
        activeGames: [game]
    )

    NavigationView {
        SingleGameView(
            compact: true,
            game: game,
            zenMode: $zenMode,
            interaction: $interaction,
            chatSession: chatSession
        )
        .navigationBarTitleDisplayMode(.inline)
    }
    .environmentObject(ogs)
    .environmentObject(StackRouter())
    .environmentObject(NavigationService())
}

#Preview("Finished game — Chat", traits: .fixedLayout(width: 390, height: 844)) {
    @Previewable @State var zenMode = false
    @Previewable @StateObject var chatSession = ChatSessionState()
    @Previewable @State var interaction = GameDetailInteraction(panel: .chat)
    let game = TestData.EuropeanChampionshipWithChat
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "artem92", id: 655950),
        activeGames: [game]
    )

    NavigationView {
        SingleGameView(
            compact: true,
            game: game,
            zenMode: $zenMode,
            interaction: $interaction,
            chatSession: chatSession
        )
        .navigationBarTitleDisplayMode(.inline)
    }
    .environmentObject(ogs)
    .environmentObject(StackRouter())
    .environmentObject(NavigationService())
}

#Preview("Stone removal", traits: .fixedLayout(width: 390, height: 844)) {
    @Previewable @State var zenMode = false
    @Previewable @StateObject var chatSession = ChatSessionState()
    @Previewable @State var interaction = GameDetailInteraction(panel: .playerInfo)
    let game = TestData.StoneRemoval9x9
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "HongAnhKhoa", id: 314459),
        activeGames: [game]
    )

    NavigationView {
        SingleGameView(
            compact: true,
            game: game,
            zenMode: $zenMode,
            interaction: $interaction,
            chatSession: chatSession
        )
        .navigationBarTitleDisplayMode(.inline)
    }
    .environmentObject(ogs)
    .environmentObject(StackRouter())
    .environmentObject(NavigationService())
}

#Preview("Finished game — Score and playback", traits: .fixedLayout(width: 390, height: 844)) {
    @Previewable @State var zenMode = false
    @Previewable @StateObject var chatSession = ChatSessionState()
    @Previewable @State var interaction = GameDetailInteraction(panel: .playerInfo)
    let game = TestData.Scored19x19Korean
    let ogs = OGSService.previewInstance(
        user: OGSUser(username: "HongAnhKhoa", id: 314459),
        activeGames: [game]
    )

    NavigationView {
        SingleGameView(
            compact: true,
            game: game,
            zenMode: $zenMode,
            interaction: $interaction,
            chatSession: chatSession
        )
        .navigationBarTitleDisplayMode(.inline)
    }
    .environmentObject(ogs)
    .environmentObject(StackRouter())
    .environmentObject(NavigationService())
}
#endif
