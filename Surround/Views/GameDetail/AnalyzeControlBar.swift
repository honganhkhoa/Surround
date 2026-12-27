//
//  AnalyzeControlBar.swift
//  Surround
//

import SwiftUI

/// Each arrow and its keyboard equivalent follow the same branch,
/// including the remembered child when stepping back and then forward.
struct AnalysisNavigation {
    enum Step: CaseIterable {
        case first, previous, next, live, previousBranch, nextBranch, fork

        struct Command {
            let title: LocalizedStringKey
            let shortcut: KeyboardShortcut
            let keys: String

            init(_ title: LocalizedStringKey, _ key: KeyEquivalent, _ keys: String,
                 modifiers: EventModifiers = []) {
                self.title = title
                shortcut = KeyboardShortcut(key, modifiers: modifiers)
                self.keys = keys
            }
        }

        static let menuOrder: [Self] = [.previous, .next, .previousBranch, .nextBranch, .first, .live]

        /// The keys stay put when the tree changes orientation. Its
        /// chevrons, on the other hand, follow the direction of play.
        var command: Command? {
            switch self {
            case .previous: Command("Previous Move", .leftArrow, "←")
            case .next: Command("Next Move", .rightArrow, "→")
            case .previousBranch: Command("Previous Branch", .upArrow, "↑")
            case .nextBranch: Command("Next Branch", .downArrow, "↓")
            case .first: Command("First Move", .leftArrow, "⌘←", modifiers: .command)
            case .live: Command("Back to Live", .rightArrow, "⌘→", modifiers: .command)
            case .fork: nil
            }
        }

        func help(_ title: LocalizedStringKey) -> Text {
            guard WindowCommandHost.isSupported, let command else { return Text(title) }
            return Text("\(Text(command.title)) (\(command.keys))")
        }
    }

    let moveTree: MoveTree
    @Binding var selectedPosition: BoardPosition?
    @Binding var preferredNextPositionByPosition: [ObjectIdentifier: BoardPosition]
    let currentPosition: BoardPosition?

    func destination(for step: Step) -> BoardPosition? {
        guard let selectedPosition,
              moveTree.indexByBoardPosition[ObjectIdentifier(selectedPosition)] != nil else { return nil }
        switch step {
        case .first: return selectedPosition === moveTree.initialPosition ? nil : moveTree.initialPosition
        case .previous: return previousPosition
        case .next: return nextPosition
        case .live: return livePosition
        case .previousBranch: return previousBranch
        case .nextBranch: return nextBranch
        case .fork: return nearestForkDestination
        }
    }

    func follow(_ step: Step) {
        guard let destination = destination(for: step) else { return }
        if step == .previous, let selectedPosition {
            preferredNextPositionByPosition[ObjectIdentifier(destination)] = selectedPosition
        }
        selectedPosition = destination
    }

    private var previousPosition: BoardPosition? {
        guard let selectedPosition,
              selectedPosition !== moveTree.initialPosition,
              moveTree.indexByBoardPosition[ObjectIdentifier(selectedPosition)] != nil,
              let previousPosition = selectedPosition.previousPosition,
              moveTree.indexByBoardPosition[ObjectIdentifier(previousPosition)] != nil else {
            return nil
        }
        return previousPosition
    }

    private var nextPosition: BoardPosition? {
        guard let selectedPosition else {
            return nil
        }

        let selectedIdentifier = ObjectIdentifier(selectedPosition)
        let nextPositions = (
            moveTree.nextPositionsByPosition[selectedIdentifier] ?? []
        ).filter {
            $0.previousPosition === selectedPosition
                && moveTree.indexByBoardPosition[ObjectIdentifier($0)] != nil
        }
        guard !nextPositions.isEmpty else {
            return nil
        }

        if let mainPosition = nextPositions.first(where: {
            moveTree.indexByBoardPosition[ObjectIdentifier($0)] == 0
        }) {
            return mainPosition
        }

        if let preferredPosition =
            preferredNextPositionByPosition[selectedIdentifier],
           nextPositions.contains(where: { $0 === preferredPosition }) {
            return preferredPosition
        }

        return nextPositions.first
    }

    private var nearestForkDestination: BoardPosition? {
        guard let selectedPosition else {
            return nil
        }
        return moveTree.nearestParentWithMultipleChildren(
            for: selectedPosition
        )
    }

    private var previousBranch: BoardPosition? {
        guard let selectedPosition else {
            return nil
        }
        return moveTree.adjacentBranch(
            from: selectedPosition,
            direction: .previous
        )
    }

    private var nextBranch: BoardPosition? {
        guard let selectedPosition else {
            return nil
        }
        return moveTree.adjacentBranch(
            from: selectedPosition,
            direction: .next
        )
    }

    private var livePosition: BoardPosition? {
        guard let currentPosition, selectedPosition !== currentPosition,
              moveTree.indexByBoardPosition[ObjectIdentifier(currentPosition)] != nil else { return nil }
        return currentPosition
    }
}

struct AnalyzeControlBar: View {
    private enum ConditionalMoveQuickActionPresentation {
        case labeled
        case iconOnly
    }

    typealias Estimate = AnalyzeChipEstimate

    @ObservedObject var moveTree: MoveTree
    @Binding var selectedPosition: BoardPosition?
    @Binding var preferredNextPositionByPosition: [ObjectIdentifier: BoardPosition]
    @Binding var boardTool: AnalyzeBoardTool
    var markups: BoardMarkups
    var analysisAvailable: Bool
    var canShareVariation: Bool
    var canAddConditionalMoves: Bool
    var addReplacesConditionalVariations: Bool
    var canRemoveConditionalMoves: Bool
    var showsConditionalMoveQuickAction: Bool
    var canDeleteSelectedBranch: Bool
    var deletesConditionalVariations: Bool
    var shareVariation: () -> Void
    var addToConditionalMoves: () -> Void
    var removeFromConditionalMoves: () -> Void
    var deleteBranch: (BoardPosition) -> Void
    var verticalTree = false
    var currentPosition: BoardPosition? = nil
    /// The estimate on the board, if any. Its chip takes the editing tools'
    /// place: a tap on it clears the estimate.
    var estimate: Estimate? = nil
    var estimateScore: () -> Void = {}
    var clearEstimate: () -> Void = {}
    var enterCoordinate: (() -> Void)? = nil

    // Home can switch games in place, keeping this bar and its state.
    // The confirmation belongs to the exact branch that requested it.
    @State private var pendingDeletion: BoardPosition?
    #if SURROUND_ANIMATION_DIAGNOSTICS
    @State private var animationObservationID = UUID()
    #endif

    private var navigation: AnalysisNavigation {
        AnalysisNavigation(moveTree: moveTree, selectedPosition: $selectedPosition,
                           preferredNextPositionByPosition: $preferredNextPositionByPosition,
                           currentPosition: currentPosition)
    }

    var body: some View {
        // ViewThatFits picks the first row whose ideal width fits, then gives
        // it the whole bar, so the row's spacer keeps the editing tools at the
        // leading edge and navigation at the trailing edge. Fixing the rows'
        // width would collapse that spacer and centre every control together.
        ViewThatFits(in: .horizontal) {
            if let estimate {
                // The editing tools do not apply to an estimate, so its chip
                // takes their place. The arrows still move, and the estimate
                // follows them; the outer ones give way first, and at the
                // bar's 254 pt minimum Previous and Next remain.
                estimateBarContent(estimate, showsAdjacentBranches: true, showsFork: true)
                estimateBarContent(estimate, showsAdjacentBranches: false, showsFork: true)
                estimateBarContent(estimate, showsAdjacentBranches: false, showsFork: false)
            } else if analysisAvailable {
                if showsConditionalMoveQuickAction && selectedPosition != nil
                    && (canAddConditionalMoves || canRemoveConditionalMoves) {
                    // Measure the complete row rather than impose width
                    // thresholds. Shorten the conditional label before hiding
                    // branch navigation, so a 400pt bar retains every arrow.
                    controlBarContent(
                        showsAdjacentBranches: true,
                        conditionalMoveQuickActionPresentation: .labeled,
                        showsLiveButton: false
                    )
                    controlBarContent(
                        showsAdjacentBranches: true,
                        conditionalMoveQuickActionPresentation: .iconOnly,
                        showsLiveButton: false
                    )
                    controlBarContent(
                        showsAdjacentBranches: false,
                        conditionalMoveQuickActionPresentation: .labeled,
                        showsLiveButton: false
                    )
                    controlBarContent(
                        showsAdjacentBranches: false,
                        conditionalMoveQuickActionPresentation: .iconOnly,
                        showsLiveButton: false
                    )
                } else {
                    controlBarContent(
                        showsAdjacentBranches: true,
                        conditionalMoveQuickActionPresentation: .labeled,
                        showsLiveButton: false,
                        showsConditionalShortcut: false
                    )
                }
                // At the absolute 254pt minimum, the conditional action remains
                // in More and the five essential targets retain their width.
                controlBarContent(
                    showsAdjacentBranches: false,
                    conditionalMoveQuickActionPresentation: .labeled,
                    showsLiveButton: false,
                    showsConditionalShortcut: false
                )
            } else {
                controlBarContent(
                    showsAdjacentBranches: false,
                    conditionalMoveQuickActionPresentation: .labeled
                )
            }
        }
        #if targetEnvironment(macCatalyst)
        .controlSize(.small)
        #endif
        .padding(.horizontal, AnalyzeControlBarMetrics.padding)
        .frame(maxWidth: .infinity, minHeight: AnalyzeControlBarMetrics.height)
        .modifier(AnalyzeControlBarSurface())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(
            SurroundUITestContract.AccessibilityID.gameAnalyzeControlBar
        )
        #if SURROUND_ANIMATION_DIAGNOSTICS
        .surroundAnimationObservation(
            "analyze.controlBar", ownerID: animationObservationID
        )
        #endif
        .onReceive(moveTree.objectWillChange) {
            DispatchQueue.main.async {
                prunePreferredNextPositions()
            }
        }
        .onChange(of: deletablePosition.map(ObjectIdentifier.init)) {
            pendingDeletion = nil
        }
        .confirmationDialog(
            "Delete branch?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { position in
            Button("Delete branch", role: .destructive) {
                guard position === deletablePosition else { return }
                deleteBranch(position)
            }
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID.gameAnalyzeConfirmDelete
            )
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            if deletesConditionalVariations {
                Text("This removes the selected move and every move after it in this branch. Conditional-move variations in this branch will also be removed.")
            } else {
                Text("This removes the selected move and every move after it in this branch.")
            }
        }
    }

    private func controlBarContent(
        showsAdjacentBranches: Bool,
        conditionalMoveQuickActionPresentation:
            ConditionalMoveQuickActionPresentation,
        showsLiveButton: Bool = true,
        showsConditionalShortcut: Bool = true
    ) -> some View {
        HStack(spacing: 2) {
            if analysisAvailable {
                actionsMenu
                    #if SURROUND_ANIMATION_DIAGNOSTICS
                    .surroundAnimationObservation(
                        "analyze.actionsMenu", ownerID: animationObservationID,
                        context: "\(showsAdjacentBranches ? "adjacent" : "basic").\(conditionalMoveQuickActionPresentation)"
                    )
                    #endif
                if selectedPosition != nil {
                    MarkerToolMenu(
                        markups: markups,
                        tool: $boardTool
                    )
                    if showsConditionalShortcut {
                        conditionalMoveQuickAction(
                            presentation: conditionalMoveQuickActionPresentation
                        )
                    }
                }
            }
            Spacer(minLength: 8)
            navigationControls(showsAdjacentBranches: analysisAvailable && showsAdjacentBranches,
                               showsFork: analysisAvailable, showsLiveButton: showsLiveButton)
        }
        #if SURROUND_ANIMATION_DIAGNOSTICS
        .surroundAnimationObservation(
            "analyze.variant", ownerID: animationObservationID,
            context: "\(showsAdjacentBranches ? "adjacent" : "basic").\(conditionalMoveQuickActionPresentation)"
        )
        #endif
    }

    @ViewBuilder
    private func navigationControls(showsAdjacentBranches: Bool, showsFork: Bool,
                                    showsLiveButton: Bool) -> some View {
        if showsAdjacentBranches {
            controlButton(
                "Previous branch",
                systemImage: verticalTree ? "arrow.left" : "arrow.up",
                accessibilityIdentifier: SurroundUITestContract
                    .AccessibilityID.gameAnalyzePreviousBranch,
                step: .previousBranch
            )
            controlButton(
                "Next branch",
                systemImage: verticalTree ? "arrow.right" : "arrow.down",
                accessibilityIdentifier: SurroundUITestContract
                    .AccessibilityID.gameAnalyzeNextBranch,
                step: .nextBranch
            )
        }
        if showsFork {
            controlButton(
                "Back to fork",
                systemImage: verticalTree ? "arrow.turn.up.left" : "arrow.turn.left.up",
                accessibilityIdentifier: SurroundUITestContract
                    .AccessibilityID.gameAnalyzeBackToFork,
                step: .fork
            )
        }
        controlButton(
            "Previous",
            systemImage: verticalTree ? "chevron.up" : "chevron.left",
            accessibilityIdentifier: SurroundUITestContract
                .AccessibilityID.gameAnalyzePrevious,
            step: .previous
        )
        controlButton(
            "Next",
            systemImage: verticalTree ? "chevron.down" : "chevron.right",
            accessibilityIdentifier: SurroundUITestContract
                .AccessibilityID.gameAnalyzeNext,
            step: .next
        )
        if showsLiveButton {
            controlButton("Back to live", systemImage: "forward.end",
                          accessibilityIdentifier: "game.analyze.live",
                          step: .live)
        }
    }

    private func estimateBarContent(_ estimate: Estimate, showsAdjacentBranches: Bool,
                                    showsFork: Bool) -> some View {
        HStack(spacing: AnalyzeControlBarMetrics.controlSpacing) {
            AnalyzeEstimateChip(estimate: estimate, clear: clearEstimate)
            Spacer(minLength: AnalyzeControlBarMetrics.spacerMinimum)
            navigationControls(showsAdjacentBranches: showsAdjacentBranches, showsFork: showsFork,
                               showsLiveButton: false)
        }
    }

    // Group these actions with Divider rather than Section. iOS 27 drops the
    // accessibility identifier and value of every Menu item wrapped in a
    // Section, leaving only its localized label, which no longer identifies an
    // action across the App Store capture's thirteen languages. Divider draws
    // the same separators in the same places and keeps the identifiers.
    private var actionsMenu: some View {
        Menu {
            if WindowCommandHost.isSupported {
                Button {
                    navigation.follow(.first)
                } label: {
                    Label("First move", systemImage: "backward.end")
                }
                .disabled(navigation.destination(for: .first) == nil)
                .accessibilityIdentifier("game.analyze.first.menu")
            }
            Button {
                navigation.follow(.live)
            } label: {
                Label("Back to live", systemImage: "forward.end")
            }
            .disabled(navigation.destination(for: .live) == nil)
            .accessibilityIdentifier("game.analyze.live.menu")

            if let enterCoordinate {
                Button(action: enterCoordinate) {
                    Label("Enter Coordinate…", systemImage: "keyboard")
                }
                .accessibilityIdentifier("game.analyze.coordinate")
            }

            Button(action: shareVariation) {
                Label("Share variation in chat", systemImage: "message")
            }
            .disabled(!canShareVariation)
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID.gameAnalyzeShare
            )

            Button(action: estimateScore) {
                Label("Estimate score", systemImage: GameShowingChipMark.estimateSystemImage)
            }
            .disabled(selectedPosition == nil)
            .accessibilityIdentifier("game.analyze.estimate")

            Divider()

            Button(action: addToConditionalMoves) {
                Label(
                    "Add to conditional moves",
                    image: "custom.envelope.and.arrow.trianglehead.branch.badge.plus"
                )
                if addReplacesConditionalVariations {
                    Text("Replaces conflicting variations")
                }
            }
            .disabled(!canAddConditionalMoves)
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID.gameAnalyzeAddConditional
            )
            .accessibilityLabel(
                Text("\(Text("Add to conditional moves")), \(Text("Replaces conflicting variations"))"),
                isEnabled: addReplacesConditionalVariations
            )

            Button(action: removeFromConditionalMoves) {
                Label(
                    "Remove from conditional moves",
                    image: "custom.envelope.and.arrow.trianglehead.branch.badge.minus"
                )
            }
            .disabled(!canRemoveConditionalMoves)
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID.gameAnalyzeRemoveConditional
            )

            Divider()

            Button(role: .destructive) {
                pendingDeletion = deletablePosition
            } label: {
                Label("Delete branch", systemImage: "trash")
            }
            .disabled(!canDeleteSelectedBranch)
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID.gameAnalyzeDeleteBranch
            )
        } label: {
            Label("More analysis actions", systemImage: "ellipsis.circle")
                .labelStyle(IconOnlyLabelStyle())
                .frame(width: AnalyzeControlBarMetrics.labelSize, height: AnalyzeControlBarMetrics.labelSize)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .hoverEffect(.highlight)
        .accessibilityIdentifier(
            SurroundUITestContract.AccessibilityID.gameAnalyzeActionsMenu
        )
    }

    @ViewBuilder
    private func conditionalMoveQuickAction(
        presentation: ConditionalMoveQuickActionPresentation
    ) -> some View {
        if showsConditionalMoveQuickAction {
            if canRemoveConditionalMoves {
                conditionalMoveQuickActionButton(
                    "Remove from conditional moves",
                    shortTitle: "Remove",
                    image: "custom.envelope.and.arrow.trianglehead.branch.badge.minus",
                    accessibilityIdentifier: SurroundUITestContract
                        .AccessibilityID.gameAnalyzeQuickRemoveConditional,
                    presentation: presentation,
                    action: removeFromConditionalMoves
                )
            } else if canAddConditionalMoves {
                conditionalMoveQuickActionButton(
                    "Add to conditional moves",
                    shortTitle: "Add",
                    image: "custom.envelope.and.arrow.trianglehead.branch.badge.plus",
                    accessibilityIdentifier: SurroundUITestContract
                        .AccessibilityID.gameAnalyzeQuickAddConditional,
                    presentation: presentation,
                    includesReplacementWarning:
                        addReplacesConditionalVariations,
                    action: addToConditionalMoves
                )
            }
        }
    }

    private func conditionalMoveQuickActionButton(
        _ title: LocalizedStringKey,
        shortTitle: LocalizedStringKey,
        image: String,
        accessibilityIdentifier: String,
        presentation: ConditionalMoveQuickActionPresentation,
        includesReplacementWarning: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            switch presentation {
            case .labeled:
                Label(shortTitle, image: image)
                    .labelStyle(TitleAndIconLabelStyle())
                    .font(.subheadline)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 44, minHeight: 44)
            case .iconOnly:
                Label(shortTitle, image: image)
                    .labelStyle(IconOnlyLabelStyle())
                    .frame(width: 44, height: 44)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .hoverEffect(.highlight)
        .foregroundStyle(Color.conditionalMoveHighlight)
        .help(Text(title))
        .accessibilityLabel(
            includesReplacementWarning
                ? Text("\(Text(title)), \(Text("Replaces conflicting variations"))")
                : Text(title)
        )
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func controlButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        accessibilityIdentifier: String,
        step: AnalysisNavigation.Step
    ) -> some View {
        Button {
            navigation.follow(step)
        } label: {
            Label(title, systemImage: systemImage)
                .labelStyle(IconOnlyLabelStyle())
                .frame(width: AnalyzeControlBarMetrics.labelSize, height: AnalyzeControlBarMetrics.labelSize)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .hoverEffect(.highlight)
        .disabled(navigation.destination(for: step) == nil)
        .help(step.help(title))
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var deletablePosition: BoardPosition? {
        canDeleteSelectedBranch ? selectedPosition : nil
    }

    private func prunePreferredNextPositions() {
        let registeredPositionIdentifiers = Set(
            moveTree.indexByBoardPosition.keys
        )
        let retainedPreferences = preferredNextPositionByPosition.filter {
            identifier, position in
            registeredPositionIdentifiers.contains(identifier)
                && registeredPositionIdentifiers.contains(
                    ObjectIdentifier(position)
                )
        }
        if retainedPreferences.count != preferredNextPositionByPosition.count {
            preferredNextPositionByPosition = retainedPreferences
        }
    }
}

/// The estimate of the selected position, in the bar's leading place: the
/// estimate glyph, the leader's stone and the lead, then the close mark. The
/// whole chip clears the estimate. Where the bar is short the chip gives up
/// its glyph, then text size, so the lead and "Even" are never cut.
private struct AnalyzeEstimateChip: View {
    var estimate: AnalyzeControlBar.Estimate
    var clear: () -> Void

    var body: some View {
        Button(action: clear) {
            ViewThatFits(in: .horizontal) {
                AnalyzeEstimateChipLabel(estimate: estimate, step: .full)
                AnalyzeEstimateChipLabel(estimate: estimate, step: .withoutGlyph)
                AnalyzeEstimateChipLabel(estimate: estimate, step: .smaller)
                AnalyzeEstimateChipLabel(estimate: estimate, step: .smallest)
            }
        }
        .buttonStyle(AnalyzeEstimateChipStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(GameBoardShowing.estimateAccessibilityLabel)
        .accessibilityValue(Text(verbatim: estimate.accessibilityValue))
        .accessibilityIdentifier("game.analyze.estimate.clear")
    }
}

/// The game's chip dims while pressed; so does this one.
private struct AnalyzeEstimateChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct MarkerToolMenu: View {
    var markups: BoardMarkups
    @Binding var tool: AnalyzeBoardTool

    var body: some View {
        Menu {
            Picker("Board editing tool", selection: $tool) {
                ForEach(AnalyzeBoardTool.allCases, id: \.self) { option in
                    Label(toolTitle(option), systemImage: toolSystemImage(option))
                        .tag(option)
                        .accessibilityIdentifier(
                            SurroundUITestContract.AccessibilityID
                                .gameAnalyzeMarkerTool(option.rawValue)
                        )
                }
            }
        } label: {
            Group {
                if tool == .letters || tool == .numbers {
                    Text(verbatim: currentLiteral)
                        .font(.body.bold().monospaced())
                } else {
                    Image(systemName: toolSystemImage(tool))
                }
            }
            .frame(width: AnalyzeControlBarMetrics.labelSize, height: AnalyzeControlBarMetrics.labelSize)
            .foregroundColor(tool == .moves ? .primary : .accentColor)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(
                        tool == .moves
                            ? Color.clear
                            : Color.accentColor.opacity(0.14)
                    )
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .hoverEffect(.highlight)
        .help("Board editing tool")
        .accessibilityLabel("Board editing tool")
        .accessibilityValue(Text(verbatim: accessibilityValue))
        .accessibilityIdentifier(
            SurroundUITestContract.AccessibilityID.gameAnalyzeMarkerMenu
        )
    }

    private var currentLiteral: String {
        tool == .letters
            ? markups.nextBoardLetter
            : markups.nextBoardNumber
    }

    private var accessibilityValue: String {
        switch tool {
        case .letters, .numbers:
            return String(localized: toolTitle(tool))
                + ", "
                + String(
                    localized: "Next label: \(currentLiteral)",
                    comment: "Accessibility value announcing the next automatic letter or number that the Analyze board marker tool will place."
                )
        default:
            return String(localized: toolTitle(tool))
        }
    }

    private func toolTitle(_ tool: AnalyzeBoardTool) -> LocalizedStringResource {
        switch tool {
        case .moves: LocalizedStringResource("Add moves")
        case .letters: LocalizedStringResource("Letters")
        case .numbers: LocalizedStringResource("Numbers")
        case .triangle: LocalizedStringResource("Triangle")
        case .square: LocalizedStringResource("Square")
        case .circle: LocalizedStringResource("Circle")
        case .cross: LocalizedStringResource("X")
        case .eraser: LocalizedStringResource("Eraser")
        }
    }

    private func toolSystemImage(_ tool: AnalyzeBoardTool) -> String {
        switch tool {
        case .moves: "circle.tophalf.filled"
        case .letters: "character"
        case .numbers: "number"
        case .triangle: "triangle"
        case .square: "square"
        case .circle: "circle"
        case .cross: "xmark"
        case .eraser: "eraser"
        }
    }
}

private struct AnalyzeControlBarSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background { ChristmasKeepsakesSurfaceLighting() }
            .background(GameDetailAppearance.panel, ignoresSafeAreaEdges: [])
            .overlay {
                Rectangle().stroke(GameDetailAppearance.panelBorder, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}
