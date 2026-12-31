//
//  AnalyzeTree.swift
//  Surround
//
//  Created by Anh Khoa Hong on 31/05/2021.
//

import SwiftUI

/// A move number can identify several nodes. Name each by its stone and its
/// visible line in the tree, including passes and free handicap placements.
private struct AnalysisMoveText {
    let label: Text
    let value: Text
    var help: Text { Text("\(label), \(value)") }

    init(position: BoardPosition, color: StoneColor, level: Int, conditional: Bool) {
        label = Text("Move \(position.lastMoveNumber)")
        let stone = color == .black ? Text("Black") : Text("White")
        let move: Text
        switch position.lastMove {
        case .placeStone(let row, let column):
            let point = BoardPoint(row: row, column: column)
            if let name = point.coordinate(width: position.width, height: position.height) {
                move = Text("\(stone) at \(name)")
            } else {
                move = stone
            }
        case .pass:
            move = color == .black ? Text("Black passed") : Text("White passed")
        case nil:
            move = stone
        }
        let line = level == 0 ? Text("Main line") : Text("Variation \(level)")
        let detail = Text("\(move), \(line)")
        value = conditional ? Text("\(detail), \(Text("Conditional"))") : detail
    }
}

struct AnalyzeTreeSlice: View {
    struct SelectionFrame: Equatable {
        let position: ObjectIdentifier
        let vertical: Bool
        let rect: CGRect
    }

    @Environment(\.surroundTheme) private var theme
    @Environment(\.boardAppearance) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var moveTree: MoveTree
    var lastMoveNumber: Int
    @Binding var selectedPosition: BoardPosition?
    var vertical = false
    var onSelectedBranchFrameChange: ((SelectionFrame) -> Void)?

    private var metrics: AnalyzeTreeMetrics { .layout(vertical: vertical) }

    private var selectionDiameter: CGFloat {
        metrics.selection(keylined: theme.treeMarkKeyline != nil)
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        vertical ? CGPoint(x: y, y: x) : CGPoint(x: x, y: y)
    }

    private func accessibilityIdentifier(
        for position: BoardPosition
    ) -> String {
        guard SurroundUITestContract.isEnabled,
              let variation = moveTree.variation(to: position) else {
            return ""
        }
        return SurroundUITestContract.AccessibilityID.gameAnalysisPosition(
            baseMoveNumber: variation.basePosition.lastMoveNumber,
            movePath: variation.moves.map { $0.toOGSString() }
        )
    }

    private func isSelected(_ position: BoardPosition) -> Bool {
        selectedPosition === position
    }
    
    var body: some View {
        if vertical {
            HStack(spacing: 0) {
                nodes.padding(.horizontal, metrics.gap / 2)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: metrics.mac ? 0 : nil) {
                nodes.padding(.vertical, metrics.gap / 2)
                Spacer()
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var nodes: some View {
            ZStack {
                ForEach(Array((moveTree.positionsByLastMoveNumber[lastMoveNumber] ?? []).enumerated()), id: \.0) { _, position in
                    if let position = position {
                        if let lastMoveColor = position.lastMoveColor, let level = moveTree.levelByBoardPosition[ObjectIdentifier(position)] {
                            let isConditionalVariation = moveTree
                                .isConditionalVariationPosition(position)
                            let description = AnalysisMoveText(
                                position: position, color: lastMoveColor, level: level,
                                conditional: isConditionalVariation
                            )
                            let branch = metrics.branchCenter(level)
                            let center = point(metrics.center, branch)
                            if let previousPosition = position.previousPosition, let previousLevel = moveTree.levelByBoardPosition[ObjectIdentifier(previousPosition)] {
                                let previous = point(metrics.center - metrics.step, metrics.branchCenter(previousLevel))
                                Path { path in
                                    path.move(to: center)
                                    path.addCurve(
                                        to: previous,
                                        control1: point(-metrics.step / 4, branch),
                                        control2: previous
                                    )
                                }.stroke(Color(.label))
                                    .allowsHitTesting(false)
                            }
                            if isConditionalVariation {
                                (theme.conditionalMark ?? .conditionalMoveHighlight)
                                    .frame(width: metrics.step, height: metrics.step)
                                    .cornerRadius(metrics.step / 2)
                                    .position(center)
                            }
                            if isSelected(position) {
                                theme.selectionMark
                                    .frame(width: selectionDiameter, height: selectionDiameter)
                                    .cornerRadius(selectionDiameter / 2)
                                    .position(center)
                            }
                            if let keyline = theme.treeMarkKeyline,
                               isConditionalVariation || isSelected(position) {
                                keyline.frame(width: metrics.keyline, height: metrics.keyline)
                                    .cornerRadius(metrics.keyline / 2)
                                    .position(center)
                            }
                            
                            Stone(color: lastMoveColor, shadowRadius: metrics.mac ? 1 : 2)
                                .frame(width: metrics.stone, height: metrics.stone)
                                .overlay {
                                    // Charcoal materials need a quiet edge on
                                    // their night panels, independently of marks.
                                    if (theme == .feltMeadow || theme == .paperBlossoms
                                        || theme == .whittledWoodland || theme == .goldenCrumb),
                                       colorScheme == .dark, lastMoveColor == .black {
                                        (appearance.stoneImages?.outline ?? .circle)
                                            .strokeBorder(appearance.white.flat.opacity(0.55), lineWidth: 0.75)
                                            .allowsHitTesting(false)
                                    }
                                }
                                #if targetEnvironment(macCatalyst)
                                .overlay {
                                    // Monochrome themes use the same ink for both rings.
                                    if metrics.mac && isConditionalVariation && isSelected(position) {
                                        Circle().fill(appearance.stones(lastMoveColor).lastMove)
                                            .frame(width: 6, height: 6)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .frame(width: metrics.cell, height: metrics.cell)
                                .contentShape(Rectangle())
                                #endif
                                .onTapGesture {
                                    self.selectedPosition = position
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(description.label)
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAddTraits(
                                    isSelected(position) ? .isSelected : []
                                )
                                .accessibilityValue(description.value)
                                .accessibilityIdentifier(
                                    accessibilityIdentifier(for: position)
                                )
                                #if targetEnvironment(macCatalyst)
                                .help(description.help)
                                #endif
                                .position(center)
                                // Recreate the platform accessibility element
                                // after server-confirmed membership changes.
                                .id(isConditionalVariation)
                        } else if lastMoveNumber == 0 {
                            Image(systemName: "squareshape.split.3x3")
                                // The board's label pigment keeps this icon
                                // readable on each colored board material.
                                .foregroundColor(theme.usesCustomDetailTint || (theme == .surroundStudio && colorScheme == .dark)
                                    ? appearance.emptyPointMarker : nil)
                                .background(appearance.boardColor.cornerRadius(2))
                                #if targetEnvironment(macCatalyst)
                                .frame(width: metrics.cell, height: metrics.cell)
                                .contentShape(Rectangle())
                                #endif
                                .onTapGesture {
                                    self.selectedPosition = position
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Initial position")
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAddTraits(isSelected(position) ? .isSelected : [])
                                #if targetEnvironment(macCatalyst)
                                .help("Initial position")
                                #endif
                                .position(x: metrics.center, y: metrics.center)
                        }
                    }
                }
            }
            .frame(width: vertical ? metrics.branchSpan(moveTree.maxLevel) : metrics.cell,
                   height: vertical ? metrics.cell : metrics.branchSpan(moveTree.maxLevel))
            .onGeometryChange(for: SelectionFrame?.self) { geometry in
                guard onSelectedBranchFrameChange != nil,
                      let selectedPosition,
                      selectedPosition.lastMoveNumber == lastMoveNumber,
                      let level = moveTree.levelByBoardPosition[ObjectIdentifier(selectedPosition)] else {
                    return nil
                }
                let frame = geometry.frame(in: .named("analysisBranchContent"))
                let ring = selectionDiameter
                let start = metrics.branchCenter(level) - ring / 2
                let rect = vertical
                    ? CGRect(x: frame.minX + start, y: 0,
                             width: ring, height: ring)
                    : CGRect(x: 0, y: frame.minY + start,
                             width: ring, height: ring)
                return SelectionFrame(position: ObjectIdentifier(selectedPosition),
                                      vertical: vertical, rect: rect)
            } action: { frame in
                if let frame { onSelectedBranchFrameChange?(frame) }
            }
    }
}

struct BackgroundSlice: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.surroundTheme) private var theme
    var height: CGFloat
    var game: Game
    var lastMoveNumber: Int
    @Binding var selectedPosition: BoardPosition?
    var vertical = false
    
    private var metrics: AnalyzeTreeMetrics { .layout(vertical: vertical) }

    private var shouldShowBoardThumbnail: Bool {
        let tree = game.moveTree
        let reach = metrics.previewReach
        for move in (lastMoveNumber - reach)...(lastMoveNumber + reach) {
            let outermost = tree.positionsByLastMoveNumber[move]?.last ?? nil
            let level = outermost.flatMap { tree.levelByBoardPosition[ObjectIdentifier($0)] } ?? 0
            if !metrics.previewFits(in: height, highestLevel: level) { return false }
        }
        return true
    }
    
    var shouldShowAxis: Bool {
        return lastMoveNumber > 0 && lastMoveNumber % 5 == 0
    }
    
    var body: some View {
        if shouldShowAxis {
            let center = metrics.center
            let preview = height - metrics.previewCenterInset
            let side = AnalyzeTreeMetrics.previewSize
            ZStack(alignment: .bottom) {
                Path { path in
                    path.move(to: vertical ? CGPoint(x: metrics.cell, y: center) : CGPoint(x: center, y: metrics.cell))
                    path.addLine(to: vertical ? CGPoint(x: height, y: center) : CGPoint(x: center, y: 800))
                }.stroke(theme.treeGuide(scheme: colorScheme))
                if shouldShowBoardThumbnail {
                    if let position = game.positionByLastMoveNumber[lastMoveNumber] {
                        ZStack {
                            if selectedPosition === position {
                                theme.selectionMark
                                    .cornerRadius(3)
                                    .frame(width: side, height: side)
                            }
                            BoardView(boardPosition: position)
                                .frame(width: side - 6, height: side - 6)
                        }
                        .frame(width: side, height: side)
                        .help(Text("Move \(lastMoveNumber)"))
                        // The same main-line position already has a labeled button.
                        .accessibilityHidden(true)
                        .position(vertical ? CGPoint(x: preview, y: center) : CGPoint(x: center, y: preview))
                        .onTapGesture {
                            self.selectedPosition = position
                        }
                    }
                }
            }.frame(width: vertical ? nil : metrics.cell, height: vertical ? metrics.cell : nil)
        }
    }
}

struct AnalyzeTreeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var game: Game
    @Binding var selectedPosition: BoardPosition?
    var vertical = false
    @State private var branchScrollPosition = ScrollPosition(edge: .top)
    @State private var branchViewport = CGRect.zero
    @State private var horizontalViewport = CGSize.zero
    @State private var selectedBranchFrame: AnalyzeTreeSlice.SelectionFrame?

    private struct ScrollRequest: Equatable {
        let game: ObjectIdentifier
        let moveNumber: Int
        let lastMoveNumber: Int
        let viewport: CGSize
        let vertical: Bool
        let selection: ObjectIdentifier?
    }

    private func scrollRequest(in viewport: CGSize) -> ScrollRequest {
        ScrollRequest(game: ObjectIdentifier(game),
                      moveNumber: selectedPosition?.lastMoveNumber ?? game.moveTree.largestLastMoveNumber,
                      lastMoveNumber: game.moveTree.largestLastMoveNumber,
                      viewport: viewport, vertical: vertical,
                      selection: selectedPosition.map(ObjectIdentifier.init))
    }

    @MainActor private func restoreSelection(_ request: ScrollRequest, in proxy: ScrollViewProxy) async {
        // Let the lazy rows join this layout. A new selection or viewport
        // cancels the previous task, so an earlier launch-size request cannot
        // overwrite the final centered position.
        await Task.yield()
        guard !Task.isCancelled, request.viewport.width > 0,
              request.viewport.height > 0 else { return }
        proxy.scrollTo(request.moveNumber, anchor: .center)
        revealSelectedBranchIfNeeded()
    }

    private func revealSelectedBranchIfNeeded() {
        guard let selectedPosition, let selectedBranchFrame,
              selectedBranchFrame.position == ObjectIdentifier(selectedPosition),
              selectedBranchFrame.vertical == vertical else { return }
        let frame = selectedBranchFrame.rect
        let viewportLength = vertical ? branchViewport.width : branchViewport.height
        guard viewportLength > 0 else { return }
        let metrics = AnalyzeTreeMetrics.layout(vertical: vertical)
        guard let offset = metrics.revealOffset(
            selection: vertical ? frame.minX : frame.minY, diameter: frame.width,
            viewport: vertical ? branchViewport.minX : branchViewport.minY,
            length: viewportLength
        ) else { return }
        if vertical { branchScrollPosition.scrollTo(x: offset) }
        else { branchScrollPosition.scrollTo(y: offset) }
    }

    private func recordBranchViewport(from old: CGRect, to new: CGRect) {
        branchViewport = new
        // Manual scrolling may leave selection offscreen. Restore only
        // when the viewport changes, or when a new selection is made.
        if old.size != new.size { revealSelectedBranchIfNeeded() }
    }
    
    var body: some View {
        GeometryReader { geometry in
            if vertical {
                verticalTree(in: geometry.size)
            } else {
            #if targetEnvironment(macCatalyst)
            bottomTree(in: geometry.size)
            #else
            ScrollView(.vertical) {
                VStack {
                    ScrollView(.horizontal, showsIndicators: true) {
                        ScrollViewReader { horizontalScrollView in
                            LazyHStack(alignment: .top) {
                                ForEach(Array(self.game.moveTree.moveNumberRange), id: \.self) { lastMoveNumber in
                                    ZStack {
                                        BackgroundSlice(
                                            height: geometry.size.height,
                                            game: game,
                                            lastMoveNumber: lastMoveNumber,
                                            selectedPosition: self.$selectedPosition
                                        )
                                        VStack(spacing: 0) {
                                            Spacer().frame(height: 5)
                                            if lastMoveNumber % 5 == 0 {
                                                Text(verbatim: "\(lastMoveNumber)").font(.body.monospacedDigit()).bold()
                                            } else {
                                                Text(verbatim: "\(lastMoveNumber)").font(.body.monospacedDigit())
                                                    .fontWeight(.light)
                                            }
                                            AnalyzeTreeSlice(
                                                moveTree: self.game.moveTree,
                                                lastMoveNumber: lastMoveNumber,
                                                selectedPosition: self.$selectedPosition,
                                                onSelectedBranchFrameChange: { frame in
                                                    selectedBranchFrame = frame
                                                    revealSelectedBranchIfNeeded()
                                                }
                                            )
                                        }
                                    }
                                    .zIndex(-Double(lastMoveNumber))
                                    .id(lastMoveNumber)
                                }
                                Spacer().frame(width: 60)
                                EmptyView().id("endOfAnalyzeTree")
                            }
                            .padding(.horizontal, 10)
                            .task(id: scrollRequest(in: horizontalViewport)) {
                                await restoreSelection(scrollRequest(in: horizontalViewport), in: horizontalScrollView)
                            }
                        }
                    }
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll
                    )
                    .frame(minHeight: geometry.size.height)
                    .onScrollGeometryChange(for: CGSize.self) { $0.containerSize } action: { _, size in
                        // A parent resize can precede the native scroll view's
                        // layout. Center only after its actual viewport changes.
                        horizontalViewport = size
                    }
                }
                .frame(minHeight: geometry.size.height)
                .coordinateSpace(name: "analysisBranchContent")
            }
            .scrollPosition($branchScrollPosition)
            .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { old, new in
                recordBranchViewport(from: old, to: new)
            }
            .frame(height: geometry.size.height)
            #endif
            }
        }
        // Slices overlap to connect branches; clip only the complete viewport
        // so scrolling cannot draw or receive taps beneath a side toolbar.
        .clipped()
        .contentShape(Rectangle())
        .background {
            ChristmasKeepsakesSurfaceLighting()
            KoiPondSheen(shape: RoundedRectangle(cornerRadius: 12))
        }
        .background(GameDetailAppearance.panel, ignoresSafeAreaEdges: [])
    }

    #if targetEnvironment(macCatalyst)
    /// A short strip has no thumbnail row. Pin the move numbers above the
    /// branches when a deep variation scrolls the stones underneath them.
    private func bottomTree(in size: CGSize) -> some View {
        let metrics = AnalyzeTreeMetrics.layout(vertical: false)
        let height = metrics.contentBreadth(viewport: size.height, lastLevel: game.moveTree.maxLevel)
        return ScrollView(.vertical) {
            ScrollViewReader { scrollView in
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(alignment: .top, spacing: 0) {
                        ForEach(Array(game.moveTree.moveNumberRange), id: \.self) { number in
                            VStack(spacing: 0) {
                                Text(verbatim: "\(number)")
                                    .font(.subheadline.monospacedDigit())
                                    .fontWeight(number % 5 == 0 ? .bold : .regular)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                                    .frame(width: metrics.cell, height: metrics.gutter)
                                    .background {
                                        if branchViewport.minY > 0 {
                                            Rectangle().fill(GameDetailAppearance.panel)
                                                .padding(.top, -metrics.inset)
                                        }
                                    }
                                    .offset(y: max(0, branchViewport.minY))
                                    .zIndex(1)
                                AnalyzeTreeSlice(moveTree: game.moveTree, lastMoveNumber: number,
                                                 selectedPosition: $selectedPosition,
                                                 onSelectedBranchFrameChange: { frame in
                                                     selectedBranchFrame = frame
                                                     revealSelectedBranchIfNeeded()
                                                 })
                                    .background {
                                        if number > 0 && number % 5 == 0 {
                                            Rectangle().fill(GameDetailAppearance.panelBorder)
                                                .frame(width: 0.5)
                                                .padding(.top, metrics.cell)
                                        }
                                    }
                            }
                            .frame(width: metrics.cell)
                            .zIndex(-Double(number))
                            .id(number)
                        }
                        Color.clear.frame(width: 36)
                    }
                    .padding(.vertical, metrics.inset)
                    .padding(.horizontal, 10)
                    .task(id: scrollRequest(in: size)) {
                        await restoreSelection(scrollRequest(in: size), in: scrollView)
                    }
                }
                .frame(width: size.width, height: height)
                .coordinateSpace(name: "analysisBranchContent")
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll)
            }
        }
        .scrollPosition($branchScrollPosition)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { old, new in
            recordBranchViewport(from: old, to: new)
        }
        .frame(height: size.height)
    }
    #endif

    private func verticalTree(in size: CGSize) -> some View {
        let metrics = AnalyzeTreeMetrics.layout(vertical: true)
        let contentWidth = metrics.contentBreadth(viewport: size.width, lastLevel: game.moveTree.maxLevel)
        return ScrollView(.horizontal) {
            ScrollViewReader { scrollView in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: metrics.gap) {
                        ForEach(Array(game.moveTree.moveNumberRange), id: \.self) { moveNumber in
                            ZStack(alignment: .leading) {
                                BackgroundSlice(height: contentWidth - metrics.margins, game: game,
                                                lastMoveNumber: moveNumber,
                                                selectedPosition: $selectedPosition, vertical: true)
                                    .padding(.leading, metrics.gutter)
                                HStack(spacing: metrics.numberGap) {
                                    Text(verbatim: "\(moveNumber)")
                                        .font(.body.monospacedDigit())
                                        .fontWeight(moveNumber % 5 == 0 ? .bold : .light)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.5)
                                        .frame(width: metrics.numberWidth, height: metrics.cell)
                                        #if targetEnvironment(macCatalyst)
                                        .background {
                                            if branchViewport.minX > 0 {
                                                Rectangle().fill(GameDetailAppearance.panel)
                                                    .padding(.leading, -metrics.inset)
                                                    .padding(.trailing, -metrics.numberGap)
                                            }
                                        }
                                        .offset(x: max(0, branchViewport.minX))
                                        .zIndex(1)
                                        #endif
                                    AnalyzeTreeSlice(moveTree: game.moveTree,
                                                     lastMoveNumber: moveNumber,
                                                     selectedPosition: $selectedPosition,
                                                     vertical: true,
                                                     onSelectedBranchFrameChange: { frame in
                                                         selectedBranchFrame = frame
                                                         revealSelectedBranchIfNeeded()
                                                     })
                                }
                            }
                            .frame(height: metrics.cell)
                            .zIndex(-Double(moveNumber))
                            .id(moveNumber)
                        }
                        Color.clear.frame(height: 60).id("endOfAnalyzeTree")
                    }
                    .padding(metrics.inset)
                    .task(id: scrollRequest(in: size)) {
                        await restoreSelection(scrollRequest(in: size), in: scrollView)
                    }
                }
                .frame(width: contentWidth, height: size.height)
                .coordinateSpace(name: "analysisBranchContent")
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gameAnalyzeTreeScroll)
            }
        }
        .scrollPosition($branchScrollPosition)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { old, new in
            recordBranchViewport(from: old, to: new)
        }
        .frame(height: size.height)
    }
}

#if DEBUG
private struct AnalyzeTreePreviewState {
    let game: Game
    var selectedPosition: BoardPosition?

    init() {
        let game = TestData.Ongoing19x19wBot3
        try! game.makeMove(
            move: .placeStone(1, 1),
            fromAnalyticsPosition: game.positionByLastMoveNumber[7]!
        )
        selectedPosition = try! game.makeMove(
            move: .placeStone(0, 0),
            fromAnalyticsPosition: game.positionByLastMoveNumber[7]!
        )
        try! game.makeMove(
            move: .placeStone(1, 1),
            fromAnalyticsPosition: game.positionByLastMoveNumber[6]!
        )
        try! game.makeMove(
            move: .placeStone(1, 1),
            fromAnalyticsPosition: game.positionByLastMoveNumber[6]!
        )
        let position = try! game.makeMove(
            move: .placeStone(0, 0),
            fromAnalyticsPosition: game.positionByLastMoveNumber[6]!
        )
        try! game.makeMove(move: .placeStone(2, 2), fromAnalyticsPosition: position)
        self.game = game
    }
}

private struct ConditionalAnalyzeTreePreviewState {
    let game: Game
    var selectedPosition: BoardPosition?

    init() {
        let game = Game.conditionalMovesPreviewFixture()
        self.game = game
        selectedPosition = game.conditionalMoveBranches.last?.position
    }
}

#Preview("Analysis tree — Light", traits: .fixedLayout(width: 390, height: 300)) {
    @Previewable @State var preview = AnalyzeTreePreviewState()

    AnalyzeTreeView(
        game: preview.game,
        selectedPosition: $preview.selectedPosition
    )
}

#Preview("Analysis tree — Dark", traits: .fixedLayout(width: 390, height: 300)) {
    @Previewable @State var preview = AnalyzeTreePreviewState()

    AnalyzeTreeView(
        game: preview.game,
        selectedPosition: $preview.selectedPosition
    )
        .colorScheme(.dark)
}

#Preview("Analysis tree — Conditional", traits: .fixedLayout(width: 390, height: 300)) {
    @Previewable @State var preview = ConditionalAnalyzeTreePreviewState()

    AnalyzeTreeView(
        game: preview.game,
        selectedPosition: $preview.selectedPosition
    )
}

#Preview("Analysis tree — Vertical conditional", traits: .fixedLayout(width: 320, height: 600)) {
    @Previewable @State var preview = ConditionalAnalyzeTreePreviewState()
    AnalyzeTreeView(game: preview.game, selectedPosition: $preview.selectedPosition, vertical: true)
}
#endif
