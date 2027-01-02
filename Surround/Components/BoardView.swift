//
//  BoardView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 4/18/20.
//

import SwiftUI
import WidgetKit

func stoneSize(geometry: GeometryProxy, boardSize: Int, displayScale: CGFloat) -> CGFloat {
    let size = min(geometry.size.width, geometry.size.height)
    return CGFloat(
        floor(size / CGFloat(boardSize) * displayScale) / displayScale
    )
}

#if DEBUG
/// Draw the production interaction layers deterministically in the audit.
/// Gestures and game state continue to use their normal bindings.
struct BoardMarkerAuditState {
    var highlightedRow = -1
    var highlightedColumn = -1
    var hoverValid: Bool? = nil
    var removalPoints = Set<[Int]>()
}

private struct BoardMarkerAuditStateKey: EnvironmentKey {
    static let defaultValue: BoardMarkerAuditState? = nil
}

extension EnvironmentValues {
    var boardMarkerAuditState: BoardMarkerAuditState? {
        get { self[BoardMarkerAuditStateKey.self] }
        set { self[BoardMarkerAuditStateKey.self] = newValue }
    }
}
#endif

/// Rebuild the batched geometry only when the grid itself changes, rather
/// than on every move, clock tick or crosshair update in the parent board.
/// The Canvas rasterizes it in the app: as a filled shape, its thousands of
/// edge points made the render server redraw it on every frame of a resize.
private struct RaggedGobanGrid: View, Equatable {
    var geometry: RaggedGridGeometry
    var color: Color

    var body: some View {
        Canvas { context, _ in
            context.fill(geometry.path, with: .color(color))
        }
    }
}

private struct StitchedGobanGrid: View, Equatable {
    var geometry: StitchedGridGeometry
    var color: Color

    var body: some View {
        Canvas { context, _ in
            context.stroke(geometry.path, with: .color(color),
                           style: StrokeStyle(lineWidth: min(1.15, geometry.cellSize * 0.028),
                                              lineCap: .round))
        }
    }
}

/// Transparent relief over the wool image: one Canvas, without a separate
/// view, blur or offscreen shadow for every square. Geometry is independent
/// of the game state, so clocks and moves do not rebuild the felt surface.
private struct PaddedFeltGrid: View, Equatable {
    var geometry: FeltGridGeometry
    var shade: Color

    var body: some View {
        Canvas { context, _ in
            let cells = geometry.cellRects
            let radius = geometry.cellCornerRadius
            var edges = Path()
            for (index, rect) in cells.enumerated() {
                let cell = Path(roundedRect: rect, cornerRadius: radius)
                edges.addPath(cell)
                let loft = cellLoft(at: index)
                context.fill(cell, with: .linearGradient(Gradient(stops: [
                    .init(color: .white.opacity(0.19 * loft), location: 0),
                    .init(color: .white.opacity(0.045 * loft), location: 0.22),
                    .init(color: .clear, location: 0.48),
                    .init(color: shade.opacity(0.08 * loft), location: 0.74),
                    .init(color: shade.opacity(0.34 * loft), location: 1)
                ]), startPoint: CGPoint(x: rect.midX, y: rect.minY),
                   endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
                context.fill(cell, with: .linearGradient(Gradient(stops: [
                    .init(color: .white.opacity(0.11), location: 0),
                    .init(color: .clear, location: 0.28),
                    .init(color: .clear, location: 0.65),
                    .init(color: shade.opacity(0.22), location: 1)
                ]), startPoint: CGPoint(x: rect.minX, y: rect.midY),
                   endPoint: CGPoint(x: rect.maxX, y: rect.midY)))
            }
            // Batched, translucent edges sink into the seam; the rounded
            // corners leave a small dark recess at each playing intersection.
            context.stroke(edges, with: .color(shade.opacity(0.16)),
                           lineWidth: geometry.cellSize * 0.035)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A small, stable difference in loft keeps the wool handmade. Typed
    /// steps outside the Canvas closure keep Xcode 26.6 able to type-check it.
    private func cellLoft(at index: Int) -> Double {
        let row: Int = index / max(1, geometry.width - 1)
        let variation: Int = (index * 13 + row * 7) % 5
        return 0.92 + Double(variation) * 0.04
    }
}

/// Soft textile binding sits inside the existing board slot, including its
/// coordinate gutter. It never changes the playable surface's dimensions.
private struct FeltBoardRim: View, Equatable {
    var cellSize: CGFloat
    var cornerRadius: CGFloat
    var shade: Color

    var body: some View {
        Canvas { context, size in
            let width = min(7, cellSize * 0.16)
            let bounds = CGRect(origin: .zero, size: size)
            let outer = Path(roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2),
                             cornerRadius: max(0, cornerRadius - width / 2))
            context.stroke(outer, with: .linearGradient(Gradient(colors: [
                .white.opacity(0.25), .white.opacity(0.04), shade.opacity(0.42)
            ]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)), lineWidth: width)
            let inner = Path(roundedRect: bounds.insetBy(dx: width, dy: width),
                             cornerRadius: max(0, cornerRadius - width))
            context.stroke(inner, with: .color(shade.opacity(0.12)), lineWidth: width * 0.45)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

#if MAIN_APP
/// The pointer owns a candidate intersection only. In particular it has
/// no binding to the pending position that can trigger automatic submission.
private struct BoardPointerPreview: ViewModifier {
    let board: BoardPosition?
    let target: BoardPress.Target?
    @Environment(\.boardAppearance) private var appearance
    @State private var candidate: BoardPoint?
    @State private var legal = false

    func body(content: Content) -> some View {
        // Keep the grid in the same branch as play starts and stops.
        // The board already disables hit testing when it cannot take a move.
        if WindowCommandHost.isSupported {
            content
                .overlay(alignment: .topLeading) {
                    if let board, let grid = target?.grid, legal, let candidate {
                        let diameter = max(0, grid.cell - 2 * appearance.stonePadding(at: grid.cell))
                        let detailed = usesDetailedStoneRendering(at: grid.cell)
                        Stone(color: board.nextToMove, shadowRadius: detailed ? 1 : 0)
                            .frame(width: diameter, height: diameter)
                            .opacity(detailed ? 0.56 : 1)
                            .position(grid.center(of: candidate))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .transition(.identity)
                    }
                }
                .onContinuousHover { phase in
                    guard let board, let target, case .play(let placementRule) = target.action,
                          case .active(let location) = phase,
                          let point = target.grid.point(at: location) else {
                        clear()
                        return
                    }
                    guard point != candidate else { return }
                    candidate = point
                    legal = point.placement(on: board, rule: placementRule) != nil
                }
                .onChange(of: target) { _, _ in clear() }
                .onDisappear(perform: clear)
        } else {
            content
        }
    }

    private func clear() {
        candidate = nil
        legal = false
    }
}
#endif

/// Both play and scoring use the release location. Hover feedback can
/// lag the last drag event and must never decide which action gets sent.
private struct BoardPressGesture: ViewModifier {
    let target: BoardPress.Target?
    let changed: (BoardPoint?) -> Void
    let ended: (BoardPoint?) -> Void
    let clear: () -> Void
    @GestureState private var pressing = false
    @State private var press = BoardPress.idle

    func body(content: Content) -> some View {
        content
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressing) { _, active, _ in active = true }
                    .onChanged { value in
                        guard press.update(on: target) else { return }
                        changed(target?.grid.point(at: value.location))
                    }
                    .onEnded { value in
                        defer { clear() }
                        guard press.end(on: target) else { return }
                        ended(target?.grid.point(at: value.location))
                    }
            )
            .onChange(of: target) { _, updated in
                if press != .idle && !press.update(on: updated) { clear() }
            }
            .onChange(of: pressing) { _, active in
                // A system interruption can end a gesture without onEnded.
                if !active { cancel() }
            }
            .onDisappear(perform: cancel)
    }

    private func cancel() {
        guard press != .idle else { return }
        press = .idle
        clear()
    }
}

struct Goban: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.boardAppearance) private var appearance
    #if DEBUG
    @Environment(\.boardMarkerAuditState) private var markerAuditState
    #endif
    var geometry: GeometryProxy
    var width: Int
    var height: Int
    var showsCoordinates = false
    var playable = false
    var stoneRemovable = false
    @Binding var highlightedRow: Int
    @Binding var highlightedColumn: Int
    var hoveredPoint: Binding<BoardPoint?> = .constant(nil)
    var isHoveredPointValid: Bool? = nil
    var selectPoint: (BoardPoint?) -> Bool = { _ in false }
    var pointerBoard: BoardPosition?
    var placementRule: BoardPosition.PlacementRule = .standard
    var hasPendingStone = false
    #if MAIN_APP
    @State var selectionFeedbackGenerator: UISelectionFeedbackGenerator? = nil
    #endif

    @Setting(.hapticsFeedback) var hapticsFeedbback: Bool
    @Environment(\.scenePhase) private var scenePhase

    private func clearFeedback() {
        highlightedRow = -1
        highlightedColumn = -1
        hoveredPoint.wrappedValue = nil
        #if MAIN_APP
        selectionFeedbackGenerator = nil
        #endif
    }

    var body: some View {
        let size = stoneSize(geometry: geometry, boardSize: max(width, height), displayScale: displayScale)
        let hitGrid = BoardHitGrid(width: width, height: height, cell: size)
        let target = pointerBoard.flatMap { board -> BoardPress.Target? in
            guard scenePhase == .active else { return nil }
            return BoardPress.Target(position: ObjectIdentifier(board), frame: geometry.frame(in: .global),
                                     grid: hitGrid, action: .play(placementRule))
        }
        let padded = appearance.gridStyle.usesPaddedCells(at: size)
        let engraved = appearance.gridStyle.usesEngraving(at: size)
        let customStars = engraved || (appearance.gridStyle == .satinBrass && usesDetailedStoneRendering(at: size))
        let engravedInk = engraved ? appearance.engravedInk : nil
        let coordinateColor = engravedInk?.coordinates ?? appearance.coordinateColor
        let grid = StraightGridGeometry(width: width, height: height, cellSize: size)
        let coreOpacity = grid.opacity(in: appearance.gridStyle)
        // Engraved ink reaches the plain grid only where it stands in for
        // the engraved grid, on a board of one line.
        let lineColor = (engravedInk?.grid ?? appearance.gridColor).opacity(coreOpacity)
        let replacesPlainGrid = grid.isReplaced(by: appearance.gridStyle)
        #if DEBUG
        let drawnRow = markerAuditState?.highlightedRow ?? highlightedRow
        let drawnColumn = markerAuditState?.highlightedColumn ?? highlightedColumn
        let drawnHoverValid = markerAuditState.map { $0.hoverValid } ?? isHoveredPointValid
        #else
        let drawnRow = highlightedRow
        let drawnColumn = highlightedColumn
        let drawnHoverValid = isHoveredPointValid
        #endif
        var starPoints = [[CGFloat]]()
        if size > 10 {
            if height == 19 && width == 19 {
                starPoints = [3, 9, 15].flatMap({ x in [3, 9, 15].map({ y in [x, y] })})
            } else if height == 13 && width == 13 {
                starPoints = [[3, 3], [3, 9], [6, 6], [9, 3], [9, 9]]
            } else if height == 9 && width == 9 {
                starPoints = [[2, 2], [2, 6], [4, 4], [6, 2], [6, 6]]
            }
        }
        let highlightColor = stoneRemovable
            ? appearance.crosshair.removal
            : (drawnHoverValid ?? false) ? appearance.crosshair.valid : appearance.crosshair.invalid
        let coordinates = "ABCDEFGHJKLMNOPQRSTUVWXYZ".map { String($0) }
        return Group {
            ZStack {
                if showsCoordinates {
                    ForEach(0..<width, id: \.self) { col in
                        Text(verbatim: "\(coordinates[col])").font(.system(size: size > 30 ? size / 1.5 : size))
                            .minimumScaleFactor(0.2)
                            .foregroundColor(coordinateColor)
                            .frame(width: size, height: size)
                            .position(x: (CGFloat(col) + 0.5) * size, y: -0.5 * size)
                    }
                    ForEach(0..<height, id: \.self) { row in
                        Text(verbatim: "\(height - row)").font(.system(size: size > 30 ? size / 1.5 : size))
                            .minimumScaleFactor(0.2)
                            .foregroundColor(coordinateColor)
                            .frame(width: size, height: size)
                            .position(x: -0.5 * size, y: (CGFloat(row) + 0.5) * size)
                    }
                }
                // Keep detail layers mounted across the threshold. A board
                // resizing through 14 pt switches pigment without a cross-fade.
                if appearance.gridStyle == .stitched {
                    PaddedFeltGrid(geometry: FeltGridGeometry(width: width, height: height, cellSize: size),
                                   shade: appearance.gridColor)
                        .equatable()
                        .opacity(padded ? 1 : 0)
                        .animation(nil, value: padded)
                }
                if appearance.gridStyle == .ragged {
                    RaggedGobanGrid(
                        geometry: RaggedGridGeometry(width: width, height: height,
                                                     cellSize: size, lineScale: appearance.gridLineScale),
                        color: appearance.gridColor
                    ).equatable()
                        .opacity(appearance.gridStyle.usesRaggedEdges(at: size) ? 1 : 0)
                        .animation(nil, value: appearance.gridStyle.usesRaggedEdges(at: size))
                }
                if appearance.gridStyle == .engraved {
                    EngravedGobanGrid(
                        geometry: EngravedGridGeometry(width: width, height: height,
                                                      cellSize: size, lineScale: appearance.gridLineScale),
                        color: engravedInk?.grid ?? appearance.gridColor
                    ).equatable()
                }
                if appearance.gridStyle == .shortbreadScore {
                    ShortbreadScoredGrid(
                        geometry: EngravedGridGeometry(width: width, height: height,
                                                      cellSize: size, lineScale: appearance.gridLineScale),
                        shade: appearance.boardDepth?.shade ?? appearance.gridColor,
                        highlight: appearance.boardDepth?.highlight ?? .white
                    ).equatable()
                }
                if appearance.gridStyle == .soilSeam {
                    SoilSeamGrid(
                        geometry: EngravedGridGeometry(width: width, height: height,
                                                      cellSize: size, lineScale: appearance.gridLineScale),
                        shade: appearance.gridColor,
                        highlight: appearance.boardDepth?.highlight ?? .white
                    ).equatable()
                }
                if appearance.gridStyle == .incised {
                    // A wood cut catches light and an etching in glass casts a shadow.
                    // The core and hoshi use the exact native paths below.
                    Canvas { context, _ in
                        guard usesDetailedStoneRendering(at: size) else { return }
                        let grid = EngravedGridGeometry(width: width, height: height, cellSize: size)
                        let offset = min(0.8, size * 0.024)
                        let lip = appearance.gridLipColor ?? appearance.boardDepth?.highlight ?? .white
                        context.translateBy(x: offset, y: offset)
                        context.stroke(grid.innerPath, with: .color(lip), lineWidth: 0.72 * appearance.gridLineScale)
                        context.stroke(grid.outlinePath, with: .color(lip), lineWidth: appearance.gridLineScale)
                    }
                    .animation(nil, value: usesDetailedStoneRendering(at: size))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                Group {
                    grid.innerPath
                        .stroke(lineColor, lineWidth: size < 10 ? 1 / displayScale : 0.5 * appearance.gridLineScale)
                    grid.outlinePath
                        .stroke(lineColor, lineWidth: size < 10 ? 0.5 : appearance.gridLineScale)
                }
                .opacity(replacesPlainGrid ? 0 : 1)
                .animation(nil, value: appearance.gridStyle.usesRaggedEdges(at: size))
                .animation(nil, value: engraved)
                .animation(nil, value: coreOpacity)
                if appearance.gridStyle == .satinBrass {
                    SatinBrassGrid(
                        geometry: EngravedGridGeometry(width: width, height: height,
                                                      cellSize: size, lineScale: appearance.gridLineScale),
                        ink: appearance.gridColor
                    ).equatable()
                }
                if appearance.gridStyle == .stitched {
                    StitchedGobanGrid(
                        geometry: StitchedGridGeometry(width: width, height: height, cellSize: size),
                        color: appearance.gridStitchColor
                    ).equatable()
                        .opacity(appearance.gridStyle.usesStitches(at: size) ? 1 : 0)
                        .animation(nil, value: appearance.gridStyle.usesStitches(at: size))
                        .allowsHitTesting(false)
                }
                if starPoints.count > 0 {
                    Path { path in
                        for starPoint in starPoints {
                            let starPointSize: CGFloat = size > 20 ? 6.0 : 4.0
                            let starPointRect = CGRect(x: (starPoint[0] + 0.5) * size - starPointSize / 2, y: (starPoint[1] + 0.5) * size - starPointSize / 2, width: starPointSize, height: starPointSize)
                            path.addEllipse(in: starPointRect)
                        }
                    }.fill(appearance.gridColor)
                        .opacity(customStars ? 0 : 1)
                        .animation(nil, value: customStars)
                }
                if drawnColumn >= 0 && drawnColumn < width && drawnRow >= 0 && drawnRow < height {
                    let crosshair = Path { path in
                        path.move(to: CGPoint(x: size / 2, y: (CGFloat(drawnRow) + 0.5) * size))
                        path.addLine(to: CGPoint(x: (CGFloat(width) - 0.5) * size, y:(CGFloat(drawnRow) + 0.5) * size))

                        path.move(to: CGPoint(x: (CGFloat(drawnColumn) + 0.5) * size, y: size / 2))
                        path.addLine(to: CGPoint(x: (CGFloat(drawnColumn) + 0.5) * size, y: (CGFloat(height) - 0.5) * size))
                    }
                    // On a large deck the dark groove can be wider than the crosshair.
                    if appearance.gridStyle == .satinBrass, let casing = appearance.highlightCasing {
                        crosshair.stroke(casing, lineWidth: appearance.crosshairWidth + 1.5)
                            .opacity(usesDetailedStoneRendering(at: size) ? 1 : 0)
                            .animation(nil, value: usesDetailedStoneRendering(at: size))
                    }
                    crosshair.stroke(highlightColor, lineWidth: appearance.crosshairWidth)
                }
            }
        }
        .frame(width: size * CGFloat(width), height: size * CGFloat(height))
        .contentShape(Rectangle())
        #if MAIN_APP
        .modifier(BoardPointerPreview(board: pointerBoard,
                                      target: hasPendingStone || hoveredPoint.wrappedValue != nil ? nil : target))
        #endif
        .modifier(BoardPressGesture(target: target, changed: { point in
            #if MAIN_APP
            if selectionFeedbackGenerator == nil && hapticsFeedbback {
                selectionFeedbackGenerator = SystemPlatformServices.shared.makeSelectionFeedbackGenerator()
                BoardTouchHaptics().touchBegan()
            }
            #endif
            _ = selectPoint(nil)
            highlightedRow = point?.row ?? -1
            highlightedColumn = point?.column ?? -1
            if hoveredPoint.wrappedValue != point {
                hoveredPoint.wrappedValue = point
                #if MAIN_APP
                if point != nil { selectionFeedbackGenerator?.selectionChanged() }
                #endif
            }
        }, ended: { point in
            let didSelectPoint = selectPoint(point)
            #if MAIN_APP
            if hapticsFeedbback {
                BoardTouchHaptics().touchEnded(placingPendingStone: didSelectPoint)
            }
            #endif
        }, clear: clearFeedback))
    }
}

struct VariationNumberings: View {
    @Environment(\.boardAppearance) private var appearance
    var variation: Variation
    var cellSize: CGFloat
    var policy = BoardPointIndicatorPolicy(markups: [:])
    
    var body: some View {
        let labels = variation.nonDuplicatingMoveCoordinatesByLabel.keys.sorted()
        let marker = StoneMarkerGeometry(cellSize: cellSize)
        
        return ZStack {
            ForEach(labels, id: \.self) { label -> AnyView in
                if let coordinate = variation.nonDuplicatingMoveCoordinatesByLabel[label],
                   policy.showsVariationNumber(at: BoardPoint(row: coordinate[0], column: coordinate[1])) {
                    let stoneColor: StoneColor? = {
                        if case .hasStone(let color) = variation.position[coordinate] { return color }
                        return nil
                    }()
                    let detailed = usesDetailedStoneRendering(at: cellSize)
                    return AnyView(
                        StoneMarkerText(text: "\(label)", fontSize: cellSize * 0.62,
                                        foreground: stoneColor.map { appearance.stones($0).label } ?? appearance.emptyPointMarker,
                                        casing: detailed ? appearance.textCasing(on: stoneColor) : nil,
                                        casingWidth: marker.casingWidth)
                            .equatable()
                            .frame(width: marker.stoneDiameter * 0.78, height: marker.stoneDiameter * 0.78)
                            .background {
                                if stoneColor == nil {
                                    Circle().fill(appearance.surfaceColor(detailed: detailed))
                                        .frame(width: marker.stoneDiameter * 0.88, height: marker.stoneDiameter * 0.88)
                                }
                            }
                            .position(
                                x: (CGFloat(coordinate[1]) + 0.5) * cellSize,
                                y: (CGFloat(coordinate[0]) + 0.5) * cellSize
                            )
                    )
                } else {
                    return AnyView(EmptyView())
                }
            }
        }
    }
}

/// The board's reflected light, beneath the grid and stones: a gradient sheen
/// and a tiled image of dust and glints, drawn once, that fades away from the
/// light. Views rather than a Canvas, so a resize redraws nothing; the specks
/// keep their density per area and stay put like the texture.
private struct BoardReflectionView: View {
    let reflection: BoardReflection
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let tile = BoardReflectionTile.image(dustDensity: reflection.dustDensity,
                                             glintDensity: reflection.glintDensity, scale: displayScale)
        let light = UnitPoint(x: -0.12, y: -0.12)
        GeometryReader { geometry in
            let reach = reflection.reach * max(geometry.size.width, geometry.size.height)
            ZStack {
                Rectangle().fill(RadialGradient(stops: [
                    .init(color: reflection.color.opacity(reflection.corner), location: 0),
                    .init(color: reflection.color.opacity(reflection.middle), location: 0.45),
                    .init(color: reflection.color.opacity(reflection.edge), location: 1)
                ], center: light, startRadius: 0, endRadius: reach))
                // Specks are brighter where the sheen is: full near the
                // light, fading to 35% two thirds of the way out.
                Image(uiImage: tile)
                    .resizable(resizingMode: .tile)
                    .mask(RadialGradient(stops: [.init(color: .white, location: 0),
                                                 .init(color: .white.opacity(0.35), location: 0.65)],
                                         center: light, startRadius: 0, endRadius: reach))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The reflection's dust and glints on one seamless tile, rendered once per
/// density and display scale. Its side is not a multiple of the texture's,
/// so the two repeats do not line up.
@MainActor
private enum BoardReflectionTile {
    nonisolated static let side: CGFloat = 384

    private struct Key: Hashable {
        let dust: CGFloat
        let glints: CGFloat
        let scale: CGFloat
    }

    private static var cache: [Key: UIImage] = [:]

    static func image(dustDensity: CGFloat, glintDensity: CGFloat, scale: CGFloat) -> UIImage {
        let key = Key(dust: dustDensity, glints: glintDensity, scale: scale)
        if let image = cache[key] { return image }
        let image = render(dustDensity: dustDensity, glintDensity: glintDensity, scale: scale)
        cache[key] = image
        return image
    }

    private static func render(dustDensity: CGFloat, glintDensity: CGFloat, scale: CGFloat) -> UIImage {
        var state: UInt64 = 0x57A2_2026
        func next() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(state >> 33) / CGFloat(1 << 31)
        }
        let area = side * side / 10_000
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { renderer in
            let context = renderer.cgContext
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            // Each speck is drawn again across any edge it overlaps, so the
            // tile repeats without seams.
            func wrapped(_ center: CGPoint, reach: CGFloat, draw: (CGPoint) -> Void) {
                for dx in [-side, 0, side] where center.x + dx + reach > 0 && center.x + dx - reach < side {
                    for dy in [-side, 0, side] where center.y + dy + reach > 0 && center.y + dy - reach < side {
                        draw(CGPoint(x: center.x + dx, y: center.y + dy))
                    }
                }
            }
            for _ in 0..<Int(area * dustDensity) {
                let center = CGPoint(x: next() * side, y: next() * side)
                let radius = 0.25 + 0.35 * pow(next(), 3)
                let opacity = 0.12 + 0.3 * next()
                context.setFillColor(CGColor(srgbRed: 0.86, green: 0.89, blue: 1, alpha: opacity))
                wrapped(center, reach: radius) { point in
                    context.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius,
                                                   width: radius * 2, height: radius * 2))
                }
            }
            for _ in 0..<Int(area * glintDensity) {
                let center = CGPoint(x: next() * side, y: next() * side)
                let radius = 0.5 + 0.5 * pow(next(), 3)
                let strength = 0.55 + 0.35 * next()
                let halo = radius * 5
                let gradient = CGGradient(colorsSpace: colorSpace, colors: [
                    CGColor(srgbRed: 0.91, green: 0.93, blue: 1, alpha: 0.3 * strength),
                    CGColor(srgbRed: 0.91, green: 0.93, blue: 1, alpha: 0)] as CFArray, locations: [0, 1])!
                wrapped(center, reach: halo) { point in
                    context.drawRadialGradient(gradient, startCenter: point, startRadius: 0,
                                               endCenter: point, endRadius: halo, options: [])
                    context.setFillColor(CGColor(srgbRed: 0.96, green: 0.96, blue: 1, alpha: strength))
                    context.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius,
                                                   width: radius * 2, height: radius * 2))
                }
            }
        }
    }
}

/// All mappings use the same prepared images during a board resize.
private struct BoardTextureImage: View {
    let texture: BoardTexture
    /// The margin's lift: `brightness(0.1)` then `contrast(1.25)`.
    let lifted: Bool
    let boardSize: CGSize

    var body: some View {
        let image = BoardTextureImages.image(for: texture, lifted: lifted)
        Group {
            switch texture.mapping {
            case .tiled:
                Image(uiImage: image).resizable(resizingMode: .tile)
            case .board:
                let scale = texture.paintScale(in: boardSize)
                Color.clear
                    .overlay(alignment: .topLeading) {
                        Image(uiImage: image).resizable()
                            .frame(width: texture.image.size.width * scale,
                                   height: texture.image.size.height * scale)
                    }
                    .clipped()
            case .framed:
                texture.framedImage(image, in: boardSize)
            }
        }
        .colorMultiply(texture.tint)
    }
}

/// Texture images prepared once: a tile given its point size, and copies
/// with the margin's lift applied, which is 1.25× each channel, rather than
/// filters computed on every frame.
@MainActor
private enum BoardTextureImages {
    static func image(for texture: BoardTexture, lifted: Bool) -> UIImage {
        let tileSize = texture.mapping == .tiled ? texture.tileSize : nil
        if !lifted, tileSize == nil, texture.image.imageOrientation == .up { return texture.image }
        let key = BoardTexture.Source.Key(lifted: lifted, tileSize: tileSize)
        if let image = texture.source.prepared[key] { return image }
        guard let source = texture.image.cgImage else { return texture.image }
        let pixels = lifted ? liftedCopy(of: source) ?? source : source
        let scale = tileSize.map { CGFloat(source.width) / max(1, $0) } ?? texture.image.scale
        let image = UIImage(cgImage: pixels, scale: scale, orientation: .up)
        texture.source.prepared[key] = image
        return image
    }

    private static func liftedCopy(of source: CGImage) -> CGImage? {
        let width = source.width, height = source.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            for index in stride(from: 0, to: buffer.count, by: 4) {
                let alpha = buffer[index + 3]
                for channel in 0..<3 {
                    buffer[index + channel] = UInt8(min(Int(alpha), Int(buffer[index + channel]) * 5 / 4))
                }
            }
            return context.makeImage()
        }
    }
}

/// The top-left quarter of a rounded bevel, rotated for the other corners.
private struct BoardBorderCorner: Shape {
    let width: CGFloat
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        guard radius > 0, width > 0 else { return Path() }
        let center = CGPoint(x: radius, y: radius)
        var path = Path()
        path.addArc(center: center, radius: radius,
                    startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.addLine(to: CGPoint(x: side, y: 0))
        path.addLine(to: CGPoint(x: side, y: width))
        path.addLine(to: CGPoint(x: radius, y: width))
        path.addArc(center: center, radius: max(0, radius - width),
                    startAngle: .degrees(270), endAngle: .degrees(180), clockwise: true)
        path.addLine(to: CGPoint(x: width, y: side))
        path.addLine(to: CGPoint(x: 0, y: side))
        path.closeSubpath()
        return path
    }
}

/// Narrow strips and corner patches keep the bevel's rendering work near
/// the edges, instead of redrawing a board-sized gradient stroke on resize.
private struct BoardBorder: View {
    let start: Color
    let middle: Color
    let end: Color
    let width: CGFloat
    var cornerRadius: CGFloat = 0
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // Give each patch a whole-pixel frame, with short straight arms from
        // its true radius to the strips. Fractional frames can round their
        // joins differently; overlapping them would double translucent colors.
        let patchSide = ceil(cornerRadius * displayScale) / displayScale
        ZStack {
            // Clear views hold the strips apart, not spacers. SwiftUI leaves
            // a custom bottom-bar item out of the bar when its button's label
            // holds a Spacer (iOS 18 to 27), and the in-game control's chip
            // draws its board in such a label.
            VStack(spacing: 0) {
                LinearGradient(colors: [start, middle], startPoint: .leading, endPoint: .trailing)
                    .frame(height: width)
                Color.clear
                LinearGradient(colors: [middle, end], startPoint: .leading, endPoint: .trailing)
                    .frame(height: width)
            }
            .padding(.horizontal, patchSide)
            // Square bevels still stop at the top and bottom strips.
            HStack(spacing: 0) {
                LinearGradient(colors: [start, middle], startPoint: .top, endPoint: .bottom)
                    .frame(width: width)
                Color.clear
                LinearGradient(colors: [middle, end], startPoint: .top, endPoint: .bottom)
                    .frame(width: width)
            }
            .padding(.vertical, max(width, patchSide))
            // Small quarter rings join the strips without rasterizing a
            // board-sized gradient stroke each time the board resizes.
            BoardBorderCorner(width: width, radius: cornerRadius).fill(start)
                .frame(width: patchSide, height: patchSide)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            BoardBorderCorner(width: width, radius: cornerRadius).fill(middle)
                .frame(width: patchSide, height: patchSide).rotationEffect(.degrees(90))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            BoardBorderCorner(width: width, radius: cornerRadius).fill(middle)
                .frame(width: patchSide, height: patchSide).rotationEffect(.degrees(-90))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            BoardBorderCorner(width: width, radius: cornerRadius).fill(end)
                .frame(width: patchSide, height: patchSide).rotationEffect(.degrees(180))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .allowsHitTesting(false)
    }
}

/// Shallow knife cuts along the maple edge. The irregular inner line stays
/// inside the empty half-cell margin, including on rectangular boards.
private struct WhittledBoardRim: View {
    let material: BoardDepth
    let geometry: BoardDepthGeometry
    let columns: Int
    let rows: Int

    var body: some View {
        Canvas { context, size in
            let depth = geometry.thickness
            let height = size.height - depth
            guard depth > 0, size.width > 0, height > 0,
                  usesDetailedStoneRendering(at: geometry.cellSize) else { return }
            let width = min(depth * 1.35, geometry.cellSize * 0.36)
            let face = CGRect(x: 0, y: 0, width: size.width, height: height)
            var bevel = context
            bevel.clip(to: Path(roundedRect: face, cornerRadius: geometry.cornerRadius))
            let corners = [CGPoint.zero, CGPoint(x: face.maxX, y: 0),
                           CGPoint(x: face.maxX, y: face.maxY), CGPoint(x: 0, y: face.maxY)]
            for (side, corner) in corners.enumerated() {
                var edge = bevel
                edge.translateBy(x: corner.x, y: corner.y)
                edge.rotate(by: .degrees(Double(side) * 90))
                let horizontal = side.isMultiple(of: 2)
                cut(edge, length: horizontal ? face.width : face.height, width: width,
                    count: horizontal ? columns : rows, side: side)
            }
            // The blade leaves a second plane on the front wall. Clip to
            // the same silhouette as the slab that casts the board shadow.
            var wall = context
            wall.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size),
                               cornerRadius: geometry.cornerRadius))
            wall.translateBy(x: 0, y: height)
            cut(wall, length: face.width, width: depth, count: columns, side: 4)
        }
        .padding(.bottom, -geometry.thickness)
        .animation(nil, value: usesDetailedStoneRendering(at: geometry.cellSize))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func cut(_ context: GraphicsContext, length: CGFloat, width: CGFloat, count: Int, side: Int) {
        let count = max(2, count)
        let step = length / CGFloat(count)
        let wall = side == 4
        let cornerInset = wall ? 0 : width
        let facingLight = side == 0 || side == 3
        // Positions belong to the cuts, so they stay put as the board resizes.
        func sample(_ index: Int, _ channel: Int) -> CGFloat {
            var bits = UInt32(truncatingIfNeeded: (index + 1) * 68_917 + side * 92_821 + channel * 31_337)
            bits ^= bits >> 16
            bits &*= 0x7FEB_352D
            bits ^= bits >> 15
            return CGFloat(bits & 0xFFFF) / 65_535
        }
        func points(_ index: Int) -> (outer: CGPoint, inner: CGPoint) {
            let end = index == 0 || index == count
            let fraction = CGFloat(index) / CGFloat(count)
            let outerX = fraction * length + (end ? 0 : (sample(index, 0) - 0.5) * step * 0.55)
            let innerX = cornerInset + fraction * (length - 2 * cornerInset)
                + (end ? 0 : (sample(index, 1) - 0.5) * step * 0.64)
            let innerY = end || wall ? width : width * (0.48 + 0.52 * sample(index, 2))
            return (CGPoint(x: outerX, y: 0), CGPoint(x: innerX, y: innerY))
        }
        func triangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ pigment: Color) {
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            path.addLine(to: c)
            path.closeSubpath()
            context.fill(path, with: .color(pigment))
        }
        var start = points(0)
        for index in 0..<count {
            let next = points(index + 1)
            let pigment = facingLight ? material.highlight : material.shade
            let strength = Double(sample(index, 3))
            triangle(start.outer, next.outer, next.inner, pigment.opacity(0.23 + strength * 0.53))
            triangle(start.outer, next.inner, start.inner, pigment.opacity(0.08 + strength * 0.38))
            start = next
        }
    }
}

/// The nursery's slim timber lip stays inside the empty half-cell margin.
/// It paints only the perimeter and never changes the board's measured face.
struct SoilBoardRim: View {
    let material: BoardDepth
    let cellSize: CGFloat
    let cornerRadius: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let width = max(0, min(4, cellSize * 0.18))
        Canvas { context, size in
            guard width > 0 else { return }
            // Sample a rounded cross-section across the lip rather than draw
            // parallel keylines. Light rolls over its crest and falls away
            // gently at both sides; the lower-right edge turns from the sun.
            let steps = 12
            let band = width / CGFloat(steps)
            for step in 0..<steps {
                let t = (CGFloat(step) + 0.5) / CGFloat(steps)
                let inset = width * t
                let crest = sin(Double(t) * .pi)
                let path = Path(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset),
                                cornerRadius: max(0, cornerRadius - inset))
                let stroke = band + 0.20 / displayScale
                context.stroke(path, with: .color(material.upperFace), lineWidth: stroke)
                context.stroke(path, with: .color(material.shade.opacity(0.16 * (1 - crest))), lineWidth: stroke)
                context.stroke(path, with: .linearGradient(Gradient(stops: [
                    .init(color: material.highlight.opacity(0.10 + 0.58 * crest), location: 0),
                    .init(color: .clear, location: 0.48),
                    .init(color: material.shade.opacity(0.12 + 0.24 * (1 - crest)), location: 1)
                ]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)), lineWidth: stroke)
            }
        }
        .opacity(usesDetailedStoneRendering(at: cellSize) ? 1 : 0)
        .animation(nil, value: usesDetailedStoneRendering(at: cellSize))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A shallow material face below the board, contained in its layout slot.
/// Only this simple silhouette casts a shadow; the stones are never flattened
/// into an offscreen image to obtain a board-shaped shadow.
private struct BoardDepthView: View {
    let material: BoardDepth
    let thickness: CGFloat
    let cornerRadius: CGFloat
    let shadowRadius: CGFloat
    let shadowOffset: CGFloat
    var shadowXOffset: CGFloat = 0
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
            ZStack(alignment: .bottom) {
                shape.fill(material.upperFace)
                Group {
                    if material.edgeStyle == .rolledTin {
                        // The lid supplies the metal highlight. Keep its wall
                        // continuous and darker toward the contact edge;
                        // repeated bright bands read as stacked thin plates.
                        LinearGradient(stops: [
                            .init(color: material.upperFace, location: 0),
                            .init(color: material.lowerFace, location: 0.78),
                            .init(color: material.lowerFace, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        .overlay {
                            LinearGradient(colors: [.white.opacity(0.06), .clear, .black.opacity(0.10)],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                    } else {
                        LinearGradient(colors: [material.upperFace, material.lowerFace],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .frame(height: thickness + 1 / displayScale)
            }
            .overlay {
                let outline = material.edgeStyle == .rolledTin ? material.lowerFace : material.shade
                BoardBorder(start: .clear, middle: outline.opacity(0.15),
                            end: outline.opacity(0.6),
                            width: min(1 / displayScale, thickness * 0.2), cornerRadius: cornerRadius)
            }
            .clipShape(shape)
            .background {
                shape.fill(material.lowerFace)
                    .shadow(color: material.shadow, radius: shadowRadius, x: shadowXOffset, y: shadowOffset)
            }
            .frame(width: geometry.size.width, height: geometry.size.height + thickness)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Continue the fired glaze around the lower lip. The upper row of the wall
/// meets the face at the same color and the underside turns away from daylight.
private struct PorcelainBoardWall: View {
    let material: BoardDepth
    let texture: BoardTexture?
    let layout: BoardDepthGeometry
    let cornerRadius: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let tuck = layout.thickness * 0.18
            let silhouette = RoundedRectangle(cornerRadius: cornerRadius + layout.thickness * 0.4, style: .circular)
            // Expose the same glaze below the curved corners and the straight
            // front. The downward shading begins where the straight lip ends.
            let overlap = max(cornerRadius, 1 / displayScale)
            let strip = CGSize(width: geometry.size.width, height: layout.thickness + overlap)
            let lip = overlap / strip.height
            silhouette.fill(material.upperFace)
                .overlay(alignment: .bottom) {
                    ZStack {
                        if let texture, let glaze = texture.frontSurface {
                            texture.framedImage(glaze, in: strip, faceSize: geometry.size)
                                .colorMultiply(texture.tint)
                        }
                        LinearGradient(stops: [
                            .init(color: material.lowerFace.opacity(0), location: lip),
                            .init(color: material.lowerFace.opacity(0.23), location: lip + (1 - lip) * 0.46),
                            .init(color: material.lowerFace, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .frame(width: strip.width, height: strip.height)
                }
                .clipShape(silhouette)
                .background {
                    silhouette.fill(material.lowerFace)
                        .shadow(color: material.shadow, radius: layout.shadowRadius, y: layout.shadowOffset)
                }
                .padding(.horizontal, tuck)
                .frame(width: geometry.size.width, height: geometry.size.height + layout.thickness)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The shortbread turns down around the same two arcs as the face. Project
/// the small crumb photograph along that contour so the crust has the same
/// thickness at the curved shoulders as it has across the straight front.
private struct ShortbreadBoardWall: View {
    let material: BoardDepth
    let texture: BoardTexture?
    let layout: BoardDepthGeometry
    let cornerRadius: CGFloat

    var body: some View {
        GeometryReader { geometry in
            let depth = layout.thickness
            let silhouette = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
            silhouette.fill(material.upperFace)
                .overlay(alignment: .bottom) {
                    Canvas { context, size in
                        guard depth > 0, let crumb = context.resolveSymbol(id: 0) else { return }
                        // These windows meet at a shared texel and carry the same
                        // image, including the face's nine-slice mapping on rectangles.
                        func draw(from a: CGPoint, to b: CGPoint) {
                            guard b.x > a.x else { return }
                            var side = context
                            let window = CGRect(x: a.x, y: 0, width: b.x - a.x, height: size.height)
                            side.clip(to: Path(window), style: FillStyle(antialiased: false))
                            let slope = (b.y - a.y) / (b.x - a.x)
                            side.concatenate(CGAffineTransform(a: 1, b: slope, c: 0, d: 1,
                                                               tx: 0, ty: a.y - slope * a.x))
                            side.draw(crumb, at: .zero, anchor: .topLeading)
                        }
                        draw(from: CGPoint(x: cornerRadius, y: cornerRadius),
                             to: CGPoint(x: size.width - cornerRadius, y: cornerRadius))
                        var previous = CGPoint.zero
                        for segment in 1...8 {
                            let angle = CGFloat(segment) * .pi / 16
                            let next = CGPoint(x: cornerRadius * (1 - cos(angle)), y: cornerRadius * sin(angle))
                            draw(from: previous, to: next)
                            draw(from: CGPoint(x: size.width - next.x, y: next.y),
                                 to: CGPoint(x: size.width - previous.x, y: previous.y))
                            previous = next
                        }
                    } symbols: {
                        ZStack {
                            LinearGradient(colors: [material.upperFace, material.lowerFace],
                                           startPoint: .top, endPoint: .bottom)
                            if let texture, let crust = texture.frontSurface {
                                texture.framedImage(crust, in: CGSize(width: geometry.size.width, height: depth),
                                                    faceSize: geometry.size)
                                    .colorMultiply(texture.tint)
                            }
                        }
                        .frame(width: geometry.size.width, height: depth)
                        .tag(0)
                    }
                    .frame(height: cornerRadius + depth)
                }
                .clipShape(silhouette)
                .background {
                    // Both shadows touch the biscuit. Only the softer cast moves
                    // down and right, within the fade already reserved by layout.
                    silhouette.fill(material.lowerFace)
                        .shadow(color: material.shadow.opacity(0.78), radius: depth * 0.10, y: depth * 0.08)
                        .shadow(color: material.shadow.opacity(0.39), radius: layout.shadowRadius * 0.65,
                                x: depth * 0.10, y: layout.shadowOffset * 0.55)
                }
                .frame(width: geometry.size.width, height: geometry.size.height + depth)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One translucent silhouette lets the scene show through the lower ice wall.
/// The opaque playing face covers the slab up to the start of the blue gradient.
private struct FrostedBoardWall: View {
    let material: BoardDepth
    let layout: BoardDepthGeometry
    let cornerRadius: CGFloat

    var body: some View {
        let size = layout.visibleRect.size
        let topOfWall = UnitPoint(x: 0.5, y: layout.faceRect.height / max(1, size.height))
        RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
            .fill(LinearGradient(colors: [material.upperFace, material.lowerFace],
                                 startPoint: topOfWall, endPoint: .bottom))
            .frame(width: size.width, height: size.height)
            .shadow(color: material.shadow, radius: layout.shadowRadius, y: layout.shadowOffset)
            .frame(width: layout.faceRect.width, height: layout.faceRect.height, alignment: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Rime scatters light across a soft lip instead of forming a hard metallic
/// bevel. Thin nested edge strips stay beneath the grid and do not require a
/// board-sized blur or offscreen rendering when the board resizes.
private struct FrostedBoardEdge: View {
    let material: BoardDepth
    let cellSize: CGFloat
    let thickness: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        ZStack {
            BoardBorder(start: material.highlight.opacity(0.20),
                        middle: material.highlight.opacity(0.10), end: material.highlight.opacity(0.17),
                        width: min(6, min(cellSize * 0.26, thickness * 1.6)), cornerRadius: cornerRadius)
            BoardBorder(start: material.highlight.opacity(0.36),
                        middle: material.highlight.opacity(0.18), end: material.highlight.opacity(0.28),
                        width: min(3, min(cellSize * 0.13, thickness * 0.8)), cornerRadius: cornerRadius)
            BoardBorder(start: material.highlight,
                        middle: material.highlight.opacity(0.50), end: material.highlight.opacity(0.72),
                        width: min(1, min(cellSize * 0.045, thickness * 0.3)), cornerRadius: cornerRadius)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One directional reflection gives the enamel board a rolled metal lip.
/// The inset pressed channel stays in the unused half-cell board margin;
/// strips and corner patches avoid a board-sized gradient stroke on resize.
private struct RolledTinBoardEdge: View {
    let material: BoardDepth
    let cellSize: CGFloat
    let thickness: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        let lip = min(2, min(cellSize * 0.08, thickness * 0.42))
        let seam = min(0.5, thickness * 0.09)
        let inset = lip
        ZStack {
            BoardBorder(start: material.highlight.opacity(0.85),
                        middle: material.highlight.opacity(0.45), end: material.shade,
                        width: lip, cornerRadius: cornerRadius)
            BoardBorder(start: material.shade.opacity(0.38),
                        middle: material.shade.opacity(0.25), end: material.shade.opacity(0.18),
                        width: seam, cornerRadius: max(0, cornerRadius - inset))
                .padding(inset)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ImageStone: Equatable {
    var rect: CGRect
    var color: StoneColor
    var isRemoved: Bool
    var variant: Int
    var fiberSeed: UInt32
}

/// Rendered stones in one Canvas, so a full board is a few dozen image draws
/// rather than a view per stone. Shadows are batched below all stones,
/// following the images' key-light direction. Equatable: a Canvas redraws
/// whenever its view updates, so an unchanged board (a clock tick on a row
/// or in Game Detail) must not repaint its stones and their blurred shadows.
private struct ImageStoneCanvas: View, Equatable {
    var stones: [ImageStone]
    var images: StoneImages?
    var cellSize: CGFloat
    var displayScale: CGFloat
    var lightDirection: StoneLightDirection
    var shadowStyle: ImageStoneShadowStyle
    var shading: ImageStoneShading
    var hasIvoryPaperBacking: Bool
    var lanternGrid: EngravedGridGeometry?
    var blackPalette: StonePalette
    var whitePalette: StonePalette
    #if MAIN_APP || TESTING
    var moonlight: KoiPondMoonlight?
    #endif
    // The raised profile is capped at a 3 pt blur and 3 pt offset; allow
    // three blur radii beyond that offset, including edge intersections.
    private var overhang: CGFloat { shadowStyle == .contact ? 6 : 12 }

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, _ in
            guard let images, let diameter = stones.first?.rect.width else { return }
            context.translateBy(x: overhang, y: overhang)
            func resolve(_ color: StoneColor) -> [GraphicsContext.ResolvedImage] {
                let artwork = images.artwork(color, at: cellSize, diameter: diameter, displayScale: displayScale) { index in
                    stones.contains { $0.color == color && $0.variant == index }
                }
                return artwork.map { context.resolve(Image(uiImage: $0).interpolation(.high)) }
            }
            let black = resolve(.black)
            let white = resolve(.white)
            let backingOffset = IvoryPaperBacking.offset(forCellSize: cellSize)

            // Long casts shift the apparent center of a tiny stone. Keep
            // phone-size shadows close to its footprint; larger boards
            // retain the theme's full raised profile and light direction.
            let glass = shadowStyle.usesRaisedGlassProfile
            let shadowScale = min(1, max(glass ? 0.5 : 0.35, (cellSize - 10) / 30))
            // Broad dark halos join dense cranberry groups at phone size.
            // Keep a tight contact there, returning to the original raised
            // glass treatment continuously by a 32 pt cell.
            let phoneGlass = glass ? min(1, max(0, (32 - cellSize) / 10)) : 0
            func glassValue(_ original: CGFloat, phone: CGFloat) -> CGFloat {
                original + (phone - original) * phoneGlass
            }

            if let lanternGrid {
                drawShadow(in: context, radius: min(1.8, cellSize * 0.04),
                           x: min(0.8, cellSize * 0.015), y: min(1.7, cellSize * 0.035),
                           inset: 0.1, opacity: 0.52, whiteOpacity: 0.18)
                drawLanternLight(in: context, grid: lanternGrid)
            } else if shadowStyle == .ice {
                drawShadow(in: context, radius: min(1.8, max(0.65, cellSize * 0.04)),
                           x: min(0.8, cellSize * 0.018), y: min(1.2, cellSize * 0.03),
                           inset: 0.25, opacity: shadowStyle.contactOpacity(for: .black, cellSize: cellSize))
            } else if shadowStyle == .raisedBloom {
                // Short casts reveal the cupped petals without shifting a
                // phone bloom's center or joining neighboring flower heads.
                // Each cast follows the same petal variant as its visible face.
                drawArtworkShadow(in: context, black: black, white: white, footprint: images.footprint,
                                  radius: min(1.6, max(0.8, cellSize * 0.04)),
                                  x: min(1.2, cellSize * 0.03), y: min(1.8, cellSize * 0.055),
                                  inset: 0.35, opacity: 0.38)
                drawArtworkShadow(in: context, black: black, white: white, footprint: images.footprint,
                                  radius: min(0.65, max(0.35, cellSize * 0.015)),
                                  x: min(0.6, cellSize * 0.018), y: min(0.85, cellSize * 0.03),
                                  inset: 0.35, opacity: shadowStyle.contactOpacity(for: .black, cellSize: cellSize))
            } else if shadowStyle != .contact {
                // A full-footprint cast stays visible against wood grain at
                // phone size. Cap its spread so larger boards do not float.
                drawShadow(in: context, radius: glassValue(min(3, max(1.8, cellSize * 0.07)) * shadowScale, phone: 0.6),
                           x: glassValue(min(2, max(0.8, cellSize * 0.035)) * shadowScale, phone: 0.2),
                           y: glassValue(min(3, max(1.6, cellSize * 0.065)) * shadowScale, phone: 0.4),
                           inset: 0, opacity: Double(glassValue(0.34, phone: 0.18)))
                // The tighter edge keeps the curved stone grounded; the
                // cast above is softer than the default contact-only shadow.
                // Glass needs a distinct contact edge on dark enamel even
                // at phone size. Keep it tight so the stone stays centered.
                drawShadow(in: context,
                           radius: glassValue(min(1, max(glass ? 0.5 : 0.45, cellSize * (glass ? 0.025 : 0.02))), phone: 0.35),
                           x: glassValue(min(glass ? 0.9 : 0.5, cellSize * (glass ? 0.025 : 0.01)), phone: 0.2),
                           y: glassValue(min(glass ? 1.5 : 0.8, cellSize * (glass ? 0.045 : 0.02)), phone: 0.4),
                           inset: glass ? 0.1 : 0.2,
                           opacity: shadowStyle.contactOpacity(for: .black, cellSize: cellSize),
                           whiteOpacity: shadowStyle == .raisedIvoryGlass
                               ? shadowStyle.contactOpacity(for: .white, cellSize: cellSize) : nil)
            } else {
                drawShadow(in: context, radius: max(0.6, cellSize * 0.06 * shadowScale),
                           x: cellSize * 0.03 * shadowScale, y: cellSize * 0.06 * shadowScale,
                           inset: 0.5, opacity: shadowStyle.contactOpacity(for: .black, cellSize: cellSize))
            }

            // Batch the loose fibers by player and captured state. Their
            // roots follow the actual artwork rather than a perfect circle.
            var fiberBodies = [Path](repeating: Path(), count: 4)
            var fiberWisps = [Path](repeating: Path(), count: 4)
            var fiberTemplates = [Int: FeltEdgeFibers]()
            for stone in stones {
                let variants = stone.color == .black ? black : white
                guard !variants.isEmpty else { continue }
                var stoneContext = context
                // Scoring fades the whole stone, as removed flat stones do.
                if stone.isRemoved { stoneContext.opacity = 0.5 }
                let side = stone.rect.width / images.footprint
                let artworkRect = CGRect(x: stone.rect.midX - side / 2, y: stone.rect.midY - side / 2,
                                         width: side, height: side)
                let artwork = variants[stone.variant % variants.count]
                if hasIvoryPaperBacking, stone.color == .white, !stone.isRemoved {
                    var backing = artwork
                    backing.shading = .color(IvoryPaperBacking.color)
                    stoneContext.draw(backing, in: artworkRect.offsetBy(dx: backingOffset.width,
                                                                        dy: backingOffset.height))
                }
                var artworkContext = stoneContext
                let faceGain = images.faceGain(for: stone.color)
                if faceGain != 1 {
                    var matrix = ColorMatrix()
                    matrix.r1 = Float(faceGain)
                    matrix.g2 = Float(faceGain)
                    matrix.b3 = Float(faceGain)
                    // Grade only the face. Native contact shadows, surface
                    // accents and all game marks retain their own colors.
                    artworkContext.addFilter(.colorMatrix(matrix))
                }
                artworkContext.draw(artwork, in: artworkRect)
                // Removed stones retain their original faded artwork. The
                // living face gets a small shoulder accent before all marks.
                if !stone.isRemoved {
                    shading.draw(in: stoneContext, rect: stone.rect, color: stone.color,
                                 cellSize: cellSize, lightDirection: lightDirection, outline: images.outline)
                    #if MAIN_APP || TESTING
                    moonlight?.drawStoneTint(in: stoneContext, rect: stone.rect, color: stone.color)
                    #endif
                }
                if let contour = images.fiberContour(stone.color, variant: stone.variant) {
                    // Eight stable tuft patterns per artwork keep a dense
                    // board from constructing every strand for every stone.
                    let key = (stone.variant * 8 + Int(stone.fiberSeed)) * 2 + (stone.color == .black ? 0 : 1)
                    let fibers: FeltEdgeFibers
                    if let cached = fiberTemplates[key] {
                        fibers = cached
                    } else {
                        fibers = FeltEdgeFibers.stone(contour: contour,
                            in: CGRect(origin: .zero, size: stone.rect.size),
                            seed: stone.fiberSeed, footprint: images.footprint)
                        fiberTemplates[key] = fibers
                    }
                    let index = (stone.color == .black ? 0 : 2) + (stone.isRemoved ? 1 : 0)
                    let offset = CGAffineTransform(translationX: stone.rect.minX, y: stone.rect.minY)
                    fiberBodies[index].addPath(fibers.body, transform: offset)
                    fiberWisps[index].addPath(fibers.wisps, transform: offset)
                }
            }
            if lanternGrid != nil {
                drawReflectedLight(in: context)
            }
            for index in 0..<4 where !fiberBodies[index].isEmpty || !fiberWisps[index].isEmpty {
                let palette = index < 2 ? blackPalette : whitePalette
                var fibers = context
                fibers.opacity = index.isMultiple(of: 2) ? 1 : 0.5
                fibers.stroke(fiberBodies[index], with: .color(palette.shade.opacity(0.7)),
                              style: StrokeStyle(lineWidth: 0.3, lineCap: .round))
                fibers.stroke(fiberWisps[index], with: .color(palette.highlight.opacity(0.75)),
                              style: StrokeStyle(lineWidth: 0.22, lineCap: .round))
            }
        }
        // Tint only the rendered stones and their black contact shadows;
        // move numbers, territory and interaction marks remain independent.
        .colorMultiply(images?.tint ?? .white)
        .animation(nil, value: images?.usesSmallArtwork(at: cellSize) ?? false)
        // Room for the edge stones' shadows.
        .padding(-overhang)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The soft light falls on the wood. A narrower reflection follows the
    /// brass lip and disappears before the next intersection. Draw underneath
    /// the whole position, so placing a stone never changes the light order.
    private func drawLanternLight(in context: GraphicsContext, grid: EngravedGridGeometry) {
        let amber = Color(red: 1, green: 0.63, blue: 0.17)
        let gold = Color(red: 1, green: 0.88, blue: 0.45)
        // Keep the amber pool tight where neighbouring lanterns overlap.
        // The fine glint on the brass can travel farther along the grid.
        let radius = cellSize * 0.80
        let reach = cellSize * 0.94
        let bounds = grid.gridRect
        var surface = context
        surface.clip(to: Path(CGRect(x: 0, y: 0, width: CGFloat(grid.width) * cellSize,
                                     height: CGFloat(grid.height) * cellSize)))
        for stone in stones where stone.color == .white && !stone.isRemoved {
            let center = CGPoint(x: stone.rect.midX, y: stone.rect.midY)
            let halo = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            surface.fill(Path(ellipseIn: halo), with: .radialGradient(
                Gradient(colors: [amber.opacity(0.40), amber.opacity(0.13), amber.opacity(0)]),
                center: center, startRadius: stone.rect.width / 2, endRadius: radius))
            guard !bounds.isEmpty else { continue }
            let offset = min(2, cellSize * 0.021)
            var glint = Path()
            glint.move(to: CGPoint(x: max(bounds.minX, center.x - reach), y: center.y + offset))
            glint.addLine(to: CGPoint(x: min(bounds.maxX, center.x + reach), y: center.y + offset))
            glint.move(to: CGPoint(x: center.x + offset, y: max(bounds.minY, center.y - reach)))
            glint.addLine(to: CGPoint(x: center.x + offset, y: min(bounds.maxY, center.y + reach)))
            surface.stroke(glint, with: .radialGradient(Gradient(colors: [gold, gold.opacity(0)]),
                center: center, startRadius: stone.rect.width / 2, endRadius: reach),
                lineWidth: min(1.8, max(0.48, cellSize * 0.026)))
        }
    }

    /// One clip for all dark lanterns. Only a living neighbour's near rim
    /// can fall inside a White's radius, keeping the mulberry centre unlit.
    private func drawReflectedLight(in context: GraphicsContext) {
        var silk = Path()
        for stone in stones where stone.color == .black && !stone.isRemoved {
            silk.addEllipse(in: stone.rect)
        }
        guard !silk.isEmpty else { return }
        var reflected = context
        reflected.clip(to: silk)
        let gold = Color(red: 1, green: 0.66, blue: 0.25)
        let radius = cellSize * 0.74
        for stone in stones where stone.color == .white && !stone.isRemoved {
            let center = CGPoint(x: stone.rect.midX, y: stone.rect.midY)
            let area = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            reflected.fill(Path(ellipseIn: area), with: .radialGradient(
                Gradient(colors: [gold.opacity(0.5), gold.opacity(0.1), gold.opacity(0)]),
                center: center, startRadius: cellSize / 2, endRadius: radius))
        }
    }

    private func drawArtworkShadow(in context: GraphicsContext,
                                   black: [GraphicsContext.ResolvedImage], white: [GraphicsContext.ResolvedImage],
                                   footprint: CGFloat, radius: CGFloat,
                                   x: CGFloat, y: CGFloat, inset: CGFloat, opacity: Double) {
        var shadows = context
        shadows.opacity *= opacity
        shadows.addFilter(.blur(radius: radius))
        // Composite the silhouettes before filtering, so each pass blurs one
        // shared layer rather than creating a filtered layer for every stone.
        shadows.drawLayer { layer in
            for stone in stones where !stone.isRemoved {
                let variants = stone.color == .black ? black : white
                guard !variants.isEmpty else { continue }
                let rect = stone.rect.insetBy(dx: inset, dy: inset)
                    .offsetBy(dx: lightDirection.shadowXSign * x, dy: y)
                let side = rect.width / footprint
                var silhouette = variants[stone.variant % variants.count]
                silhouette.shading = .color(.black)
                layer.draw(silhouette, in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2,
                                                 width: side, height: side))
            }
        }
    }

    private func drawShadow(in context: GraphicsContext, radius: CGFloat,
                            x: CGFloat, y: CGFloat, inset: CGFloat, opacity: Double,
                            whiteOpacity: Double? = nil) {
        context.drawLayer { shadows in
            shadows.addFilter(.blur(radius: radius))
            var path = Path()
            var whitePath = Path()
            for stone in stones where !stone.isRemoved {
                let rect = stone.rect
                    .offsetBy(dx: lightDirection.shadowXSign * x, dy: y)
                    .insetBy(dx: inset, dy: inset)
                if stone.color == .white, whiteOpacity != nil {
                    whitePath.addEllipse(in: rect)
                } else {
                    path.addEllipse(in: rect)
                }
            }
            shadows.fill(path, with: .color(.black.opacity(opacity)))
            // Only an opted-in material separates the white contact pass.
            // All other profiles retain their original shared path and blur.
            if let whiteOpacity {
                shadows.fill(whitePath, with: .color(.black.opacity(whiteOpacity)))
            }
        }
    }
}

struct Stones: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.boardAppearance) private var appearance
    #if MAIN_APP || TESTING
    @Environment(\.koiPondMoonlight) private var moonlight
    #endif
    @ObservedObject var boardPosition: BoardPosition
    var variation: Variation?
    var geometry: GeometryProxy
    /// Which status indicators to draw, shared with the annotation overlay.
    var indicators: BoardIndicatorPlan
    /// Whether the position's score estimate is drawn (`BoardView.showsEstimate`).
    var showsEstimate = true
    var surfaceIsInScene = false

    var body: some View {
        let width = boardPosition.width
        let height = boardPosition.height
        let indicatorMode = BoardStoneIndicatorMode(variation: variation)
        let estimatedScores = showsEstimate ? boardPosition.estimatedScores : nil
                
        let size = stoneSize(geometry: geometry, boardSize: max(width, height), displayScale: displayScale)
        let whiteLivingPath = CGMutablePath()
        let blackLivingPath = CGMutablePath()
        let whiteCapturedPath = CGMutablePath()
        let blackCapturedPath = CGMutablePath()
        let whiteScoreIndicator = CGMutablePath()
        let blackScoreIndicator = CGMutablePath()
        let dameIndicator = CGMutablePath()
        let whiteEstimatedScore = CGMutablePath()
        let blackEstimatedScore = CGMutablePath()
        let scoresOnBlackStones = CGMutablePath()
        let scoresOnWhiteStones = CGMutablePath()

        let drawsShadow = appearance.usesShadedStones && usesDetailedStoneRendering(at: size)
        let shadowXSign = appearance.stoneLightDirection.shadowXSign
        let shadowScale = min(1, max(0.35, (size - 10) / 30))
        let shadowOffset = min(2, max(1, size / 30)) * shadowScale
        // A detailed empty board needs its wood but has no faces to paint.
        // Resolve the set once, when we encounter the first occupied point.
        var needsImages = drawsShadow && appearance.$stoneImages.compact != nil
        var stoneImages: StoneImages?
        let padding = appearance.stonePadding(at: size)
        var imageStones = [ImageStone]()
        
        let whitePaths = [CGMutablePath(), CGMutablePath(), CGMutablePath(), CGMutablePath()]
        let blackPaths = [CGMutablePath(), CGMutablePath(), CGMutablePath(), CGMutablePath()]

        let scoreHiddenPoints = indicators.squareHiddenPoints

        for row in 0..<height {
            for column in 0..<width {
                if case .hasStone(let stoneColor) = boardPosition[row, column] {
                    if needsImages {
                        stoneImages = appearance.stoneImages
                        needsImages = false
                    }
                    let nominalRect = CGRect(x: CGFloat(column) * size + padding, y: CGFloat(row) * size + padding, width: size - padding * 2, height: size - padding * 2)
                    let stoneRect = stoneImages?.displayRect(in: nominalRect, cellSize: size) ?? nominalRect
                    let isRemoved = boardPosition.removedStones?.contains([row, column]) ?? false
                    if let stoneImages {
                        imageStones.append(ImageStone(
                            rect: stoneRect, color: stoneColor, isRemoved: isRemoved,
                            variant: StoneImages.variantIndex(row: row, column: column,
                                                              count: stoneImages.variants(stoneColor, at: size).count),
                            fiberSeed: UInt32(StoneImages.variantIndex(row: row, column: column, count: 8))
                        ))
                    }
                    if isRemoved {
                        let captured = stoneColor == .white ? whiteCapturedPath : blackCapturedPath
                        let outline = stoneImages?.outline ?? .circle
                        captured.addPath(outline.path(in: stoneRect).cgPath)
                    } else {
                        if stoneColor == .white {
                            whiteLivingPath.addEllipse(in: stoneRect)
                            
                            // Needs 4 paths to avoid drawing adjacent (orthogonally and diagonally)
                            // stones in the same path.
                            whitePaths[(row % 2) * 2 + (column % 2)].addEllipse(in: stoneRect)
                        } else {
                            blackLivingPath.addEllipse(in: stoneRect)
                            blackPaths[(row % 2) * 2 + (column % 2)].addEllipse(in: stoneRect)
                        }
                    }
                    
                }
                // An undo glyph, a variation's number and an annotation stay
                // readable over a score square. The scores remain intact, and
                // the square returns when what covered it ends.
                if scoreHiddenPoints.contains(BoardPoint(row: row, column: column)) { continue }
                let scoringRectSize = max(size / 3, 2)
                let scoringRectPadding = (size - scoringRectSize) / 2
                let scoringRect = CGRect(
                    x: CGFloat(column) * size + scoringRectPadding,
                    y: CGFloat(row) * size + scoringRectPadding,
                    width: scoringRectSize,
                    height: scoringRectSize)
                if let scores = boardPosition.gameScores {
                    let isRemoved = boardPosition.removedStones?.contains([row, column]) ?? false
                    if boardPosition[row, column] == .empty && isRemoved {
                        dameIndicator.addRect(scoringRect)
                    } else {
                        if scores.black.scoringPositions.contains([row, column]) {
                            blackScoreIndicator.addRect(scoringRect)
                        } else if scores.white.scoringPositions.contains([row, column]) {
                            whiteScoreIndicator.addRect(scoringRect)
                        }
                    }
                }
                if let estimatedScores {
                    if case .hasStone(let color) = estimatedScores[row][column] {
                        if color == .black {
                            blackEstimatedScore.addRect(scoringRect)
                        } else {
                            whiteEstimatedScore.addRect(scoringRect)
                        }
                    }
                }
                if boardPosition.hasOwnershipMark(atRow: row, column: column, includingEstimate: showsEstimate),
                   case .hasStone(let color) = boardPosition[row, column] {
                    (color == .black ? scoresOnBlackStones : scoresOnWhiteStones).addRect(scoringRect)
                }
            }
        }
        
        let marker = StoneMarkerGeometry(cellSize: size)
        
        // One structure at every size: shaded stones and the small flat ones
        // differ only in style. Switching views at the 14 pt threshold (or
        // identifying the paths by their contents) made a resizing board, as
        // when chat opens, fade between two boards of different sizes.
        // Image stones take over at detailed sizes; the drawn layers stay in
        // place, transparent, for the same reason.
        let drawsPaths = stoneImages == nil
        let dropShadow = drawsShadow && drawsPaths ? Color(.sRGBLinear, white: 0, opacity: 0.33) : .clear
        let black = appearance.black
        let white = appearance.white
        let fill = { (palette: StonePalette) -> AnyShapeStyle in
            if !drawsPaths { return AnyShapeStyle(Color.clear) }
            return drawsShadow
                ? AnyShapeStyle(palette.highlight
                    .shadow(.inner(color: palette.shade, radius: size / 4,
                                   x: -shadowXSign * size / 2.5, y: -size / 2.5)))
                : AnyShapeStyle(palette.flat)
        }
        // Edges are always present and only change color, for the same reason.
        let edge = { (palette: StonePalette) in
            drawsPaths ? (drawsShadow ? palette.rim : palette.outline) ?? .clear : .clear
        }
        var canvas = ImageStoneCanvas(stones: imageStones, images: stoneImages, cellSize: size,
                                      displayScale: displayScale,
                                      lightDirection: appearance.stoneLightDirection,
                                      shadowStyle: appearance.imageStoneShadow,
                                      shading: appearance.imageStoneShading,
                                      hasIvoryPaperBacking: appearance.hasIvoryPaperBacking,
                                      lanternGrid: appearance.gridStyle == .satinBrass
                                          ? EngravedGridGeometry(width: width, height: height, cellSize: size) : nil,
                                      blackPalette: black, whitePalette: white)
        #if MAIN_APP || TESTING
        if surfaceIsInScene, appearance.waterGlass != nil, !imageStones.isEmpty, let moonlight {
            // The pixel-rounded stone grid is centered inside the coordinate margins.
            let frame = geometry.frame(in: .global)
            canvas.moonlight = moonlight.local(to: frame.insetBy(
                dx: (frame.width - size * CGFloat(width)) / 2, dy: (frame.height - size * CGFloat(height)) / 2))
        }
        #endif
        return ZStack {
            ForEach(whitePaths.indices, id: \.self) { index in
                Path(whitePaths[index]).fill(fill(white))
                .shadow(color: dropShadow, radius: 2 * shadowScale, x: shadowXSign * shadowOffset, y: shadowOffset)
            }
            Path(whiteLivingPath).stroke(edge(white), lineWidth: drawsShadow ? 0.5 : white.flatOutlineWidth(forStoneDiameter: marker.stoneDiameter))
            ForEach(blackPaths.indices, id: \.self) { index in
                Path(blackPaths[index]).fill(fill(black))
                .shadow(color: dropShadow, radius: 2 * shadowScale, x: shadowXSign * shadowOffset, y: shadowOffset)
            }
            Path(blackLivingPath).stroke(edge(black), lineWidth: drawsShadow ? 0.75 : black.flatOutlineWidth(forStoneDiameter: marker.stoneDiameter))
            // The Canvas overhangs the board for edge shadows, and that
            // overhang widens the board's accessibility frame. Mount it only
            // for themes with image stones; the choice follows the theme, not
            // the cell size, so a resizing board never mounts or removes it.
            if appearance.$stoneImages.compact != nil {
                canvas.equatable()
            }
            
            if boardPosition.removedStones != nil {
                Path(whiteCapturedPath).fill(drawsPaths ? white.flat : .clear).opacity(0.5)
                Path(whiteCapturedPath).stroke(drawsPaths ? appearance.markOutline : .clear)
                Path(blackCapturedPath).fill(drawsPaths ? black.flat : .clear).opacity(0.5)
                let removedOutline = appearance.removedStoneOutline ?? .clear
                let removedOutlineStyle = StrokeStyle(lineWidth: size >= 20 ? 1 : 0.75,
                                                      dash: [max(1.5, size * 0.12), max(1.5, size * 0.1)])
                Path(whiteCapturedPath).stroke(removedOutline, style: removedOutlineStyle)
                Path(blackCapturedPath).stroke(removedOutline, style: removedOutlineStyle)
            }

            if indicatorMode == .variationNumberings, let variation {
                VariationNumberings(variation: variation, cellSize: size, policy: indicators.policy)
            } else if let lastMove = indicators.lastMove {
                let lastRow = lastMove.point.row
                let lastColumn = lastMove.point.column
                if case .hasStone(let lastColor) = boardPosition[lastRow, lastColumn] {
                    let palette = appearance.stones(lastColor)
                    let mark = Path { path in
                        let center = CGPoint(x: (CGFloat(lastColumn) + 0.5) * size,
                                             y: (CGFloat(lastRow) + 0.5) * size)
                        if lastMove.pending {
                            let radius = marker.pendingDiameter / 2
                            path.move(to: CGPoint(x: center.x - radius, y: center.y))
                            path.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                            path.move(to: CGPoint(x: center.x, y: center.y - radius))
                            path.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                        } else {
                            let radius = marker.ringDiameter / 2
                            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                                       width: radius * 2, height: radius * 2))
                        }
                    }
                    if !lastMove.pending, let fill = palette.detailedLastMoveFill {
                        mark.fill(drawsShadow ? fill : .clear)
                    }
                    // A solid, symmetric keyline, never an offset glow. Only
                    // themes with a casing draw it; it stays in place, clear,
                    // below the detail threshold.
                    if let casing = palette.detailedMarkerCasing {
                        mark.stroke(drawsShadow ? casing : .clear,
                                    style: StrokeStyle(lineWidth: marker.lineWidth + 2 * marker.casingWidth,
                                                       lineCap: .round, lineJoin: .round))
                    }
                    mark.stroke(palette.lastMove,
                                style: StrokeStyle(lineWidth: marker.lineWidth,
                                                   lineCap: .round, lineJoin: .round))
                }
            }

            if indicatorMode == .positionIndicators {
                ForEach(Array(indicators.undoPoints.enumerated()), id: \.offset) { _, point in
                    let row = point.row
                    let column = point.column
                    if case .hasStone(let stoneColor) = boardPosition[row, column] {
                        StoneMarkerText(text: "", systemImage: "arrow.uturn.backward", fontSize: size * 0.55,
                                        foreground: appearance.stones(stoneColor).label,
                                        casing: drawsShadow ? appearance.textCasing(on: stoneColor) : nil,
                                        casingWidth: marker.casingWidth)
                            .equatable()
                            .frame(width: marker.stoneDiameter * 0.8, height: marker.stoneDiameter * 0.8)
                            .position(
                                x: (CGFloat(column) + 0.5) * size,
                                y: (CGFloat(row) + 0.5) * size
                            )
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            
            if boardPosition.gameScores != nil {
                Path(dameIndicator).stroke(appearance.dameColor, lineWidth: marker.lineWidth)
                Path(whiteScoreIndicator).fill(white.territoryMark)
                Path(whiteScoreIndicator).stroke(appearance.markOutline, lineWidth: 0.5)
                Path(blackScoreIndicator).fill(black.territoryMark)
                Path(blackScoreIndicator).stroke(appearance.markOutline, lineWidth: 0.5)
            }

            if estimatedScores != nil {
                Path(whiteEstimatedScore).fill(white.territoryMark)
                Path(whiteEstimatedScore).stroke(appearance.markOutline, lineWidth: 0.5)
                Path(blackEstimatedScore).fill(black.territoryMark)
                Path(blackEstimatedScore).stroke(appearance.markOutline, lineWidth: 0.5)
            }
            Path(scoresOnBlackStones).stroke(appearance.scoreMarkOutline(on: .black), lineWidth: marker.scoreLineWidth)
            Path(scoresOnWhiteStones).stroke(appearance.scoreMarkOutline(on: .white), lineWidth: marker.scoreLineWidth)
        }
        .frame(width: size * CGFloat(width), height: size * CGFloat(height))
    }
}

struct StoneRemovalOverlay: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.boardAppearance) private var appearance
    #if DEBUG
    @Environment(\.boardMarkerAuditState) private var markerAuditState
    #endif
    @ObservedObject var boardPosition: BoardPosition
    var stoneRemovalOption = StoneRemovalOption.toggleGroup
    var geometry: GeometryProxy
    @Binding var highlightedRow: Int
    @Binding var highlightedColumn: Int
    @Environment(\.scenePhase) private var scenePhase
    @State private var hoveredGroup = Set<[Int]>()
    var stoneRemovalSelectedPoints: Binding<Set<[Int]>> = .constant(Set<[Int]>())

    var body: some View {
        let width = boardPosition.width
        let height = boardPosition.height
        let size = stoneSize(geometry: geometry, boardSize: max(width, height), displayScale: displayScale)
        let marker = StoneMarkerGeometry(cellSize: size)
        let target = scenePhase == .active ? BoardPress.Target(
            position: ObjectIdentifier(boardPosition), frame: geometry.frame(in: .global),
            grid: BoardHitGrid(width: width, height: height, cell: size),
            action: .score(stoneRemovalOption, removed: boardPosition.removedStones ?? [])
        ) : nil

        let toBeRemovedPath = CGMutablePath()
        let toBeAddedPath = CGMutablePath()
        
        #if DEBUG
        let drawnGroup = markerAuditState?.removalPoints ?? hoveredGroup
        #else
        let drawnGroup = hoveredGroup
        #endif
        for point in drawnGroup {
            let row = point[0]
            let column = point[1]
            
            let indicatorRectSize = marker.actionDiameter
            let indicatorRectPadding = (size - indicatorRectSize) / 2
            let indicatorRect = CGRect(
                x: CGFloat(column) * size + indicatorRectPadding,
                y: CGFloat(row) * size + indicatorRectPadding,
                width: indicatorRectSize,
                height: indicatorRectSize)
            
            if boardPosition.removedStones?.contains([row, column]) ?? false {
                toBeAddedPath.move(to: CGPoint(x: indicatorRect.midX, y: indicatorRect.minY))
                toBeAddedPath.addLine(to: CGPoint(x: indicatorRect.midX, y: indicatorRect.maxY))
                toBeAddedPath.move(to: CGPoint(x: indicatorRect.minX, y: indicatorRect.midY))
                toBeAddedPath.addLine(to: CGPoint(x: indicatorRect.maxX, y: indicatorRect.midY))
            } else {
                toBeRemovedPath.move(to: CGPoint(x: indicatorRect.minX, y: indicatorRect.maxY))
                toBeRemovedPath.addLine(to: CGPoint(x: indicatorRect.maxX, y: indicatorRect.minY))
                toBeRemovedPath.move(to: CGPoint(x: indicatorRect.minX, y: indicatorRect.minY))
                toBeRemovedPath.addLine(to: CGPoint(x: indicatorRect.maxX, y: indicatorRect.maxY))
            }
        }
        let indicatorWidth = marker.actionLineWidth
        
        let casing = appearance.removalMarkCasing ?? .clear
        let casingStyle = StrokeStyle(lineWidth: indicatorWidth + 2 * marker.casingWidth, lineCap: .round)
        let markStyle = StrokeStyle(lineWidth: indicatorWidth, lineCap: .round)
        let restoreWidth = marker.restoreLineWidth(displayScale: displayScale)
        let restoreCasing = marker.restoreCasingWidth(displayScale: displayScale)
        return ZStack {
            Color.clear
            Path(toBeRemovedPath).stroke(casing, style: casingStyle)
            Path(toBeAddedPath).stroke(casing, style: StrokeStyle(lineWidth: restoreWidth + 2 * restoreCasing, lineCap: .round))
            Path(toBeRemovedPath).stroke(appearance.removeMark, style: markStyle)
            Path(toBeAddedPath).stroke(appearance.restoreMark, style: StrokeStyle(lineWidth: restoreWidth, lineCap: .round))
        }
        .frame(width: size * CGFloat(width), height: size * CGFloat(height))
        .contentShape(Rectangle())
        .modifier(BoardPressGesture(target: target, changed: { point in
            guard let point else {
                clearFeedback()
                return
            }
            guard point.row != highlightedRow || point.column != highlightedColumn else { return }
            highlightedRow = point.row
            highlightedColumn = point.column
            if !hoveredGroup.contains([point.row, point.column]) {
                hoveredGroup = target?.scoringPoints(at: point, on: boardPosition) ?? []
            }
        }, ended: { point in
            guard let group = target?.scoringPoints(at: point, on: boardPosition), !group.isEmpty else { return }
            stoneRemovalSelectedPoints.wrappedValue = group
        }, clear: clearFeedback))
    }

    private func clearFeedback() {
        highlightedRow = -1
        highlightedColumn = -1
        hoveredGroup.removeAll()
    }
}

struct CoordinateHighlightOverlay: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.boardAppearance) private var appearance
    @ObservedObject var boardPosition: BoardPosition
    var geometry: GeometryProxy
    var highlightCoordinates: [[Int]]

    var body: some View {
        let width = boardPosition.width
        let height = boardPosition.height
                
        let size = stoneSize(geometry: geometry, boardSize: max(width, height), displayScale: displayScale)
        let highlightedCoordinatesPath = CGMutablePath()
        let brackets = StoneMarkerGeometry(cellSize: size).coordinateBrackets(displayScale: displayScale)
        let highlightWidth = brackets.lineWidth

        for coordinate in highlightCoordinates {
            let row = boardPosition.height - coordinate[0] - 1
            let column = coordinate[1]

            // Corner brackets identify the point while keeping its center
            // clear for move numbers, annotations and an undo request.
            let highlightRectSize = brackets.side
            let highlightRectPadding = (size - highlightRectSize) / 2
            let highlightRect = CGRect(
                x: CGFloat(column) * size + highlightRectPadding,
                y: CGFloat(row) * size + highlightRectPadding,
                width: highlightRectSize,
                height: highlightRectSize)
            
            let arm = brackets.arm
            for (x, y, dx, dy) in [(highlightRect.minX, highlightRect.minY, CGFloat(1), CGFloat(1)),
                                   (highlightRect.maxX, highlightRect.minY, -1, 1),
                                   (highlightRect.minX, highlightRect.maxY, 1, -1),
                                   (highlightRect.maxX, highlightRect.maxY, -1, -1)] {
                highlightedCoordinatesPath.move(to: CGPoint(x: x, y: y + dy * arm))
                highlightedCoordinatesPath.addLine(to: CGPoint(x: x, y: y))
                highlightedCoordinatesPath.addLine(to: CGPoint(x: x + dx * arm, y: y))
            }
        }
        
        return ZStack {
            if let casing = appearance.highlightCasing {
                Path(highlightedCoordinatesPath)
                    .stroke(casing, style: StrokeStyle(lineWidth: highlightWidth + 2 * brackets.casingWidth,
                                                       lineCap: .round, lineJoin: .round))
            }
            Path(highlightedCoordinatesPath)
                .stroke(appearance.highlightColor, style: StrokeStyle(lineWidth: highlightWidth,
                                                                      lineCap: .round, lineJoin: .round))
        }.frame(width: size * CGFloat(width), height: size * CGFloat(height))
    }
}

struct BoardMarkupOverlay: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.boardAppearance) private var appearance
    @ObservedObject var boardPosition: BoardPosition
    var markups: BoardMarkups
    var geometry: GeometryProxy
    var widgetRenderingMode: WidgetRenderingMode

    var body: some View {
        let size = stoneSize(
            geometry: geometry,
            boardSize: max(boardPosition.width, boardPosition.height),
            displayScale: displayScale
        )
        let marker = StoneMarkerGeometry(cellSize: size)

        ZStack {
            ForEach(markups.keys.sorted(), id: \.self) { point in
                if point.row >= 0,
                   point.row < boardPosition.height,
                   point.column >= 0,
                   point.column < boardPosition.width,
                   let markup = markups[point], markup.isVisible {
                    let foreground = markerColor(at: point)
                    ZStack {
                        if boardPosition[point.row, point.column] == .empty {
                            Circle()
                                .fill(emptyPointBackground(cellSize: size))
                                .frame(width: markup.label?.isEmpty == false ? marker.stoneDiameter * 0.88 : size * 0.62,
                                       height: markup.label?.isEmpty == false ? marker.stoneDiameter * 0.88 : size * 0.62)
                        }
                        let casing = markerCasing(at: point, cellSize: size)
                        ForEach(BoardMarkShape.allCases, id: \.self) { shape in
                            if markup.shapes.contains(shape) {
                                if let casing {
                                    BoardMarkShapeView(shape: shape)
                                        .stroke(casing,
                                                style: StrokeStyle(
                                                    lineWidth: max(1 / displayScale, marker.lineWidth) + 2 * marker.casingWidth,
                                                    lineCap: .round, lineJoin: .round))
                                        .frame(width: marker.shapeDiameter, height: marker.shapeDiameter)
                                }
                                BoardMarkShapeView(shape: shape)
                                    .stroke(
                                        foreground,
                                        style: StrokeStyle(
                                            lineWidth: max(1 / displayScale, marker.lineWidth),
                                            lineCap: .round,
                                            lineJoin: .round
                                        )
                                    )
                                    .frame(width: marker.shapeDiameter, height: marker.shapeDiameter)
                            }
                        }
                        if let label = markup.label {
                            StoneMarkerText(text: label, fontSize: size * 0.55, foreground: foreground,
                                            casing: textCasing(at: point, cellSize: size),
                                            casingWidth: marker.casingWidth)
                                .equatable()
                                .frame(width: marker.stoneDiameter * 0.78, height: marker.stoneDiameter * 0.78)
                        }
                    }
                    .position(
                        x: (CGFloat(point.column) + 0.5) * size,
                        y: (CGFloat(point.row) + 0.5) * size
                    )
                }
            }
        }
        .frame(
            width: size * CGFloat(boardPosition.width),
            height: size * CGFloat(boardPosition.height)
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func emptyPointBackground(cellSize: CGFloat) -> Color {
        widgetRenderingMode == .fullColor
            ? appearance.surfaceColor(detailed: usesDetailedStoneRendering(at: cellSize))
            : Color.white.opacity(0.8)
    }

    /// A shape's casing, only on stones whose theme defines one. It stays in
    /// place, clear, below the detail threshold, so resizing never swaps views.
    private func markerCasing(at point: BoardPoint, cellSize: CGFloat) -> Color? {
        guard case .hasStone(let color) = boardPosition[point.row, point.column],
              let casing = appearance.stones(color).detailedMarkerCasing else { return nil }
        return usesDetailedStoneRendering(at: cellSize) ? casing : .clear
    }

    private func textCasing(at point: BoardPoint, cellSize: CGFloat) -> Color? {
        guard usesDetailedStoneRendering(at: cellSize),
              case .hasStone(let color) = boardPosition[point.row, point.column] else { return nil }
        return appearance.textCasing(on: color)
    }

    private func markerColor(at point: BoardPoint) -> Color {
        if case .hasStone(let color) = boardPosition[point.row, point.column] {
            return appearance.stones(color).label
        }
        return widgetRenderingMode == .fullColor ? appearance.emptyPointMarker : .black
    }
}

private struct BoardMarkShapeView: Shape {
    let shape: BoardMarkShape

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch shape {
        case .triangle:
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            // Equilateral and centered by its centroid, like the other marks.
            path.addLine(to: CGPoint(x: rect.midX + rect.width * 0.433, y: rect.midY + rect.height / 4))
            path.addLine(to: CGPoint(x: rect.midX - rect.width * 0.433, y: rect.midY + rect.height / 4))
            path.closeSubpath()
        case .square:
            path.addRect(rect)
        case .circle:
            path.addEllipse(in: rect)
        case .cross:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        return path
    }
}

private struct BoardMarkupEditingOverlay: View {
    private enum GestureMode {
        case paint
        case clear
    }

    @Environment(\.displayScale) private var displayScale
    @ObservedObject var boardPosition: BoardPosition
    @Binding var markups: BoardMarkups
    @Binding var tool: AnalyzeBoardTool
    var geometry: GeometryProxy
    @State private var visitedPoints = Set<BoardPoint>()
    @State private var gestureMode: GestureMode?
    #if MAIN_APP
    @State private var selectionFeedbackGenerator: UISelectionFeedbackGenerator?
    #endif
    @Setting(.hapticsFeedback) private var hapticsFeedback: Bool

    var body: some View {
        let size = stoneSize(
            geometry: geometry,
            boardSize: max(boardPosition.width, boardPosition.height),
            displayScale: displayScale
        )

        Color.clear
            .frame(
                width: size * CGFloat(boardPosition.width),
                height: size * CGFloat(boardPosition.height)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        editPoint(at: value.location, cellSize: size)
                    }
                    .onEnded { _ in
                        #if MAIN_APP
                        // Each point already ticked. A routine stroke ends
                        // without a success pattern, as a stone does.
                        selectionFeedbackGenerator = nil
                        #endif
                        visitedPoints.removeAll()
                        gestureMode = nil
                    }
            )
    }

    private func editPoint(at location: CGPoint, cellSize: CGFloat) {
        let row = Int((location.y / cellSize - 0.5).rounded())
        let column = Int((location.x / cellSize - 0.5).rounded())
        guard row >= 0,
              row < boardPosition.height,
              column >= 0,
              column < boardPosition.width else {
            return
        }

        let point = BoardPoint(row: row, column: column)
        guard visitedPoints.insert(point).inserted else {
            return
        }
        if gestureMode == nil {
            gestureMode = tool.clears(markups[point])
                ? .clear
                : .paint
        }

        var updatedMarkups = markups
        switch gestureMode {
        case .clear:
            updatedMarkups[point] = nil
        case .paint:
            updatedMarkups.paint(tool, at: point)
        case nil:
            break
        }
        markups = updatedMarkups

        #if MAIN_APP
        if selectionFeedbackGenerator == nil && hapticsFeedback {
            selectionFeedbackGenerator = SystemPlatformServices.shared
                .makeSelectionFeedbackGenerator()
        }
        selectionFeedbackGenerator?.selectionChanged()
        #endif
    }
}

/// A board that shows a position and nothing else, as in list rows and
/// cards. A live game's row re-renders on every clock tick; compared by the
/// position it shows, the board is skipped then instead of redrawing its
/// stones. It still follows the position's own changes and the theme. Its
/// own compositing group keeps the render server from redrawing its stones'
/// shadows when the row's clock text changes beside it. (A geometry group
/// would too, but it moves the grid by a pixel on fractional positions.)
struct PositionBoardView: View, Equatable {
    let boardPosition: BoardPosition

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.boardPosition === rhs.boardPosition
    }

    var body: some View {
        BoardView(boardPosition: boardPosition)
            .compositingGroup()
    }
}

struct BoardView: View {
    @Environment(\.boardAppearance) private var appearance
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var widgetRenderingMode: WidgetRenderingMode = .fullColor
    @ObservedObject var boardPosition: BoardPosition
    var variation: Variation?
    var showsCoordinate = false
    var playable = false
    var stoneRemovable = false
    var stoneRemovalOption = StoneRemovalOption.toggleGroup
    var newMove: Binding<Move?> = .constant(nil)
    var newPosition: Binding<BoardPosition?> = .constant(nil)
    var placementRule: BoardPosition.PlacementRule = .standard
    @State var hoveredPoint: BoardPoint? = nil
    @State var isHoveredPointValid: Bool? = nil
    @State var highlightedRow = -1
    @State var highlightedColumn = -1
    var stoneRemovalSelectedPoints: Binding<Set<[Int]>> = .constant(Set<[Int]>())
    /// Some detailed game surfaces are painted in the scene behind this board.
    var surfaceIsInScene = false
    var cornerRadius: CGFloat = 0.0
    var highlightCoordinates: [[Int]] = []
    var undoRequestCoordinates: [[Int]] = []
    var boardTool: Binding<AnalyzeBoardTool> = .constant(.moves)
    var markups: Binding<BoardMarkups> = .constant([:])
    /// Whether the position's score estimate is drawn, and keeps the board
    /// from taking stones while it shows. The game's estimate is stored on
    /// its position, which Analyze shows at the latest move: Analyze draws
    /// its own estimate on a copy and leaves the position's out.
    var showsEstimate = true
    #if DEBUG
    var markerAuditState: BoardMarkerAuditState? = nil
    #endif

    @ViewBuilder
    private func withMarkerAudit<Content: View>(_ content: Content) -> some View {
        #if DEBUG
        content.environment(\.boardMarkerAuditState, markerAuditState)
        #else
        content
        #endif
    }
    
    private func selectPoint(_ point: BoardPoint?) -> Bool {
        guard let point,
              let position = point.placement(on: boardPosition, rule: placementRule) else {
            newMove.wrappedValue = nil
            newPosition.wrappedValue = nil
            return false
        }
        // Consumers observe newMove, so publish its matching position first.
        newPosition.wrappedValue = position
        newMove.wrappedValue = point.move
        return true
    }

    var gobanAndStones: some View {
        let displayedPosition = (newMove.wrappedValue != nil && newPosition.wrappedValue != nil) ?
            newPosition.wrappedValue! : boardPosition
        // One plan for the stones and the overlay: a status indicator and an
        // annotation never both claim, or both leave empty, the same point.
        let indicators = BoardIndicatorPlan(
            position: displayedPosition, variation: variation, markups: markups.wrappedValue,
            undoRequestCoordinates: undoRequestCoordinates,
            isLastMovePending: newMove.wrappedValue != nil, showsLastMove: !stoneRemovable,
            includesEstimate: showsEstimate)
        let acceptsMoves = playable && boardTool.wrappedValue == .moves
            && !(showsEstimate && displayedPosition.estimatedScores != nil)
        return withMarkerAudit(GeometryReader { boardGeometry in
            ZStack(alignment: .center) {
                Goban(
                    geometry: boardGeometry,
                    width: boardPosition.width,
                    height: boardPosition.height,
                    showsCoordinates: showsCoordinate,
                    playable: playable,
                    stoneRemovable: stoneRemovable,
                    highlightedRow: $highlightedRow,
                    highlightedColumn: $highlightedColumn,
                    hoveredPoint: $hoveredPoint,
                    isHoveredPointValid: isHoveredPointValid,
                    selectPoint: selectPoint,
                    pointerBoard: acceptsMoves ? boardPosition : nil,
                    placementRule: placementRule,
                    hasPendingStone: newMove.wrappedValue != nil
                )
                .allowsHitTesting(acceptsMoves)
                .onChange(of: hoveredPoint) { _, value in
                    isHoveredPointValid = value.map {
                        $0.placement(on: boardPosition, rule: placementRule) != nil
                    }
                }
                Stones(
                    boardPosition: displayedPosition,
                    variation: variation,
                    geometry: boardGeometry,
                    indicators: indicators,
                    showsEstimate: showsEstimate,
                    surfaceIsInScene: surfaceIsInScene
                )
                BoardMarkupOverlay(
                    boardPosition: displayedPosition,
                    markups: indicators.visibleMarkups,
                    geometry: boardGeometry,
                    widgetRenderingMode: widgetRenderingMode
                )
                CoordinateHighlightOverlay(
                    boardPosition: boardPosition,
                    geometry: boardGeometry,
                    highlightCoordinates: highlightCoordinates
                )
                if playable && boardTool.wrappedValue != .moves {
                    BoardMarkupEditingOverlay(
                        boardPosition: boardPosition,
                        markups: markups,
                        tool: boardTool,
                        geometry: boardGeometry
                    )
                }
                if stoneRemovable {
                    StoneRemovalOverlay(
                        boardPosition: boardPosition,
                        stoneRemovalOption: stoneRemovalOption,
                        geometry: boardGeometry,
                        highlightedRow: $highlightedRow,
                        highlightedColumn: $highlightedColumn,
                        stoneRemovalSelectedPoints: stoneRemovalSelectedPoints
                    )
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).aspectRatio(1, contentMode: .fit)
        })
    }
    
    private func boardFace(in geometry: GeometryProxy, depthGeometry: BoardDepthGeometry) -> some View {
        let width: CGFloat = CGFloat(boardPosition.width)
        let height: CGFloat = CGFloat(boardPosition.height)
        return Group {
            // The grid's cell, as Goban and Stones size it. Below the detail
            // threshold the surface is its solid color alone; its layers stay
            // in place, hidden, so a resizing board does not fade between two.
            let gridSize = boardGridSize(containerSize: geometry.size, boardWidth: boardPosition.width,
                                         boardHeight: boardPosition.height, showsCoordinates: showsCoordinate)
            let cellSize = floor(min(gridSize.width, gridSize.height) / max(width, height) * displayScale) / displayScale
            let detailed = usesDetailedStoneRendering(at: cellSize)
            let padded = appearance.gridStyle.usesPaddedCells(at: cellSize)
            let feltRadius = padded ? min(12, cellSize * 0.24) : 0
            let soilRadius = appearance.gridStyle == .soilSeam && detailed ? min(8, cellSize * 0.35) : 0
            let faceRadius = max(cornerRadius, detailed ? max(depthGeometry.cornerRadius, max(feltRadius, soilRadius)) : 0)
            #if MAIN_APP || TESTING
            let showsWaterGlass = appearance.waterGlass != nil
            #else
            let showsWaterGlass = false
            #endif
            ZStack(alignment: .center) {
                if widgetRenderingMode == .fullColor {
                    #if MAIN_APP || TESTING
                    if let glass = appearance.waterGlass {
                        KoiPondGlassFace(tint: glass, opaqueColor: appearance.surfaceColor(detailed: false),
                                         surfaceIsInScene: surfaceIsInScene, cellSize: cellSize,
                                         cornerRadius: cornerRadius, reduceTransparency: reduceTransparency)
                            .opacity(detailed ? 1 : 0)
                            .animation(nil, value: detailed)
                    }
                    #endif
                    appearance.surfaceColor(detailed: detailed)
                        .overlay {
                            if let texture = detailed ? appearance.boardTexture : appearance.$boardTexture.compact {
                                BoardTextureImage(texture: texture, lifted: false, boardSize: geometry.size)
                                    .overlay {
                                        if appearance.boardBevel && (!showsCoordinate || texture.brightensCoordinateMargins)
                                            && appearance.boardDepth?.edgeStyle != .rolledTin
                                            && appearance.boardDepth?.edgeStyle != .whittled {
                                            // Lift the existing mineral detail only in the margin,
                                            // fading before the outer grid line half a cell in.
                                            let fade = 0.45 / (max(width, height) + (showsCoordinate ? 1 : 0))
                                            let stops: [Gradient.Stop] = [
                                                .init(color: .white.opacity(0.75), location: 0),
                                                .init(color: .clear, location: fade),
                                                .init(color: .clear, location: 1 - fade),
                                                .init(color: .white.opacity(0.75), location: 1)
                                            ]
                                            BoardTextureImage(texture: texture, lifted: true, boardSize: geometry.size)
                                                .mask {
                                                    LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
                                                        .overlay {
                                                            LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
                                                        }
                                                }
                                        }
                                    }
                                    .modifier(BoardTextureVisibility(opacity: texture.opacity, cellSize: cellSize))
                            }
                        }
                        .overlay {
                            if let reflection = appearance.boardReflection {
                                BoardReflectionView(reflection: reflection)
                                    .opacity(detailed ? 1 : 0)
                            }
                        }
                        .overlay {
                            if let frost = appearance.surfaceFrost {
                                BoardSurfaceOverlayView(surface: frost, cellSize: cellSize)
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: faceRadius, style: .circular))
                        .overlay {
                            ZStack {
                                if let edge = appearance.boardEdge {
                                    BoardBorder(start: edge, middle: edge, end: edge, width: 1)
                                        .opacity(detailed && (appearance.boardDepth != nil || padded) ? 0 : 1)
                                }
                                if appearance.gridStyle == .stitched {
                                    FeltBoardRim(cellSize: cellSize, cornerRadius: faceRadius, shade: appearance.gridColor)
                                        .equatable()
                                        .opacity(padded ? 1 : 0)
                                        .animation(nil, value: padded)
                                }
                                if appearance.gridStyle == .soilSeam, let depth = appearance.boardDepth {
                                    SoilBoardRim(material: depth, cellSize: cellSize, cornerRadius: faceRadius)
                                }
                                if appearance.boardBevel && appearance.boardDepth?.edgeStyle != .whittled {
                                    Group {
                                        if let depth = appearance.boardDepth, depth.edgeStyle == .frosted {
                                            FrostedBoardEdge(material: depth, cellSize: depthGeometry.cellSize,
                                                             thickness: depthGeometry.rimThickness,
                                                             cornerRadius: faceRadius)
                                        } else if let depth = appearance.boardDepth, depth.edgeStyle == .rolledTin {
                                            RolledTinBoardEdge(material: depth, cellSize: depthGeometry.cellSize,
                                                               thickness: depthGeometry.thickness,
                                                               cornerRadius: faceRadius)
                                        } else {
                                            BoardBorder(start: appearance.boardDepth?.highlight ?? .white.opacity(0.18), middle: .clear,
                                                        end: appearance.boardDepth?.shade ?? .black.opacity(0.45),
                                                        width: appearance.boardDepth == nil ? 3 : min(2, depthGeometry.thickness * 0.35),
                                                        cornerRadius: appearance.boardDepth == nil ? 0 : faceRadius)
                                        }
                                    }
                                    .opacity(detailed ? 1 : 0)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: faceRadius, style: .circular))
                        }
                        // The board's shape casts the shadow, so the layers above
                        // are not drawn offscreen to find their outline.
                        .background {
                            if let depth = appearance.boardDepth {
                                ZStack {
                                    // Retain the solid backing at fractional-pixel
                                    // compact edges, where the face is antialiased.
                                    RoundedRectangle(cornerRadius: cornerRadius)
                                        .fill(appearance.surfaceColor(detailed: detailed))
                                        .opacity(detailed ? 0 : 1)
                                    Group {
                                        if depth.edgeStyle == .frosted {
                                            FrostedBoardWall(material: depth, layout: depthGeometry,
                                                             cornerRadius: faceRadius)
                                        } else if depth.edgeStyle == .porcelain {
                                            PorcelainBoardWall(material: depth, texture: appearance.boardTexture,
                                                               layout: depthGeometry, cornerRadius: faceRadius)
                                        } else if depth.edgeStyle == .shortbread {
                                            ShortbreadBoardWall(material: depth, texture: appearance.boardTexture,
                                                                layout: depthGeometry, cornerRadius: faceRadius)
                                        } else {
                                            BoardDepthView(material: depth, thickness: depthGeometry.thickness,
                                                           cornerRadius: faceRadius, shadowRadius: depthGeometry.shadowRadius,
                                                           shadowOffset: depthGeometry.shadowOffset,
                                                           shadowXOffset: appearance.gridStyle == .soilSeam ? depthGeometry.shadowOffset : 0)
                                        }
                                    }
                                    .opacity(detailed ? 1 : 0)
                                }
                            } else {
                                RoundedRectangle(cornerRadius: faceRadius)
                                    .fill(appearance.surfaceColor(detailed: detailed))
                                    .shadow(color: .black.opacity(detailed && appearance.castsBoardShadow ? (appearance.boardBevel ? 0.55 : 0.33) : 0),
                                            radius: appearance.boardBevel ? 10 : 2,
                                            y: appearance.boardBevel ? 6 : 0)
                            }
                        }
                        .overlay {
                            if appearance.boardDepth?.edgeStyle == .frosted, let frost = appearance.surfaceFrost {
                                FrostPineCornerDeposit(surface: frost, layout: depthGeometry, cornerRadius: faceRadius)
                                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                                    .animation(nil, value: detailed)
                            } else if let depth = appearance.boardDepth, depth.edgeStyle == .whittled {
                                WhittledBoardRim(material: depth, geometry: depthGeometry,
                                                columns: boardPosition.width, rows: boardPosition.height)
                                    .opacity(detailed ? 1 : 0)
                            }
                        }
                        .opacity((surfaceIsInScene || showsWaterGlass) && detailed ? 0 : 1)
                        .animation(nil, value: detailed)
                        .animation(nil, value: padded)
                } else {
                    Color.white.cornerRadius(cornerRadius).opacity(0.5)
                }
                gobanAndStones
                    .frame(width: gridSize.width, height: gridSize.height)
                    .offset(
                        x: showsCoordinate ? geometry.size.width / (width + 1) / 2 : 0,
                        y: showsCoordinate ? geometry.size.height / (height + 1) / 2 : 0
                    )
            }
            .background(alignment: .topLeading) {
                // Match the rounded slab and its sidewall, leaving the space
                // reserved for its soft shadow in the surrounding scene.
                Color.clear
                    .frame(width: geometry.size.width, height: geometry.size.height + depthGeometry.thickness)
                    .modifier(BoardSceneShadowExclusion(cornerRadius: faceRadius,
                                                        isDetailed: detailed, cellSize: cellSize,
                                                        frontDepth: depthGeometry.thickness))
                    .transformEnvironment(\.excludesBoardsFromSceneShadows) { $0 = $0 || surfaceIsInScene }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = BoardDepthGeometry(
                containerSize: geometry.size,
                boardWidth: boardPosition.width, boardHeight: boardPosition.height, showsCoordinates: showsCoordinate,
                displayScale: displayScale,
                depth: widgetRenderingMode == .fullColor ? appearance.boardDepth : nil)
            GeometryReader { faceGeometry in
                boardFace(in: faceGeometry, depthGeometry: layout)
            }
            .frame(width: layout.faceRect.width, height: layout.faceRect.height)
            .position(x: layout.faceRect.midX, y: layout.faceRect.midY)
        }
        .onChange(of: boardTool.wrappedValue) { _, _ in
            hoveredPoint = nil
            isHoveredPointValid = nil
            newMove.wrappedValue = nil
            newPosition.wrappedValue = nil
        }
    }
}

#if DEBUG
#Preview("Analysis variation", traits: .fixedLayout(width: 375, height: 375)) {
    let game = TestData.EuropeanChampionshipWithChat
    let chatLine = game.chatLog[36]
    BoardView(
        boardPosition: chatLine.variation!.position,
        variation: chatLine.variation,
        showsCoordinate: true,
        highlightCoordinates: [[2, 2]]
    )
}

#Preview("Board markers", traits: .fixedLayout(width: 375, height: 375)) {
    let position = TestData.Resigned9x9Japanese.currentPosition
    BoardView(
        boardPosition: position,
        showsCoordinate: true,
        markups: .constant([
            BoardPoint(row: 2, column: 2): BoardMarkup(label: "A"),
            BoardPoint(row: 3, column: 3): BoardMarkup(shapes: [.triangle]),
            BoardPoint(row: 4, column: 4): BoardMarkup(shapes: [.square]),
            BoardPoint(row: 5, column: 5): BoardMarkup(shapes: [.circle]),
            BoardPoint(row: 6, column: 6): BoardMarkup(shapes: [.cross])
        ])
    )
}

#Preview("9×9 Undo request with coordinates", traits: .fixedLayout(width: 200, height: 200)) {
    let game = {
        let game = TestData.Resigned9x9Japanese
        game.undoRequest = OGSUndoRequest(
            moveNumber: game.currentPosition.lastMoveNumber,
            moveCount: 2
        )
        return game
    }()
    BoardView(
        boardPosition: game.currentPosition,
        showsCoordinate: true,
        undoRequestCoordinates: game.undoRequestCoordinates
    )
}

#Preview("Scored 19×19", traits: .fixedLayout(width: 500, height: 500)) {
    BoardView(boardPosition: TestData.Scored19x19Korean.currentPosition)
}

#Preview("Game card thumbnail", traits: .fixedLayout(width: 120, height: 120)) {
    BoardView(boardPosition: TestData.Scored19x19Korean.currentPosition)
}

#Preview("Compact handicap thumbnail", traits: .fixedLayout(width: 44, height: 44)) {
    BoardView(
        boardPosition: TestData.Resigned19x19HandicappedWithInitialState.currentPosition
    )
}
#endif
