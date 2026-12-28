import SwiftUI

/// The market is always at night. The playing face and both clocks use the
/// same pigments in every window, including an independently themed preview.
final class FestivalDeck {
    private init() {}
    static let bundle = Bundle(for: FestivalDeck.self)
    static let page = Color(themeHex: 0x101934)
    static let plum = Color(themeHex: 0x28182F)
    static let ivory = Color(themeHex: 0xFFF1CC)
    static let brass = Color(themeHex: 0xFFC153)
    static let rose = Color(themeHex: 0xF0CFD6)
    static let wine = Color(themeHex: 0x703448)
    static let chatBubble = Color(themeHex: 0x45304A)
    static let conditional = Color(themeHex: 0x8DDDEA)
    static let idle = Color(themeHex: 0x806D8C)
    static let timber = Color(themeHex: 0xBFB3DE)

    private static let lanterns: StoneImages? = {
        guard let black = UIImage(named: "FestivalDeckBlackStone", in: bundle, compatibleWith: nil),
              let white = UIImage(named: "FestivalDeckWhiteStone", in: bundle, compatibleWith: nil)
        else { return nil }
        // Let the last-move ring keep the brightest ivory on the board.
        return StoneImages(black: [black], white: [white], footprint: 0.94, whiteFaceGain: 0.94)
    }()

    static let board: BoardAppearance = {
        let texture = UIImage(named: "FestivalDeckBoard", in: bundle, compatibleWith: nil)
            .map { BoardTexture(image: $0, mapping: .board) }
        let ink = Color(themeHex: 0x16162C)
        let mulberry = Color(themeHex: 0x39152B)
        let silk = Color(themeHex: 0xFFF4CB)
        let jade = Color(themeHex: 0x164135)
        let red = Color(themeHex: 0x761634)
        let blue = Color(themeHex: 0x123D61)
        return BoardAppearance(
            boardColor: timber, compactBoardColor: timber, castsBoardShadow: false,
            boardTexture: texture, gridStyle: .satinBrass, stoneImages: lanterns,
            imageStoneShading: .shadedSilk,
            gridColor: Color(themeHex: 0x341B28), coordinateColor: ink,
            black: StonePalette(highlight: wine, shade: plum, flat: mulberry, outline: ink,
                                lastMove: silk, label: silk, detailedMarkerCasing: mulberry,
                                detailedLastMoveFill: mulberry),
            white: StonePalette(highlight: .white, shade: brass, flat: silk, outline: mulberry,
                                lastMove: ink, label: ink, detailedMarkerCasing: silk,
                                detailedLastMoveFill: silk),
            emptyPointMarker: ink, markOutline: ink, dameColor: Color(themeHex: 0x542954),
            highlightColor: blue, highlightCasing: silk,
            crosshair: .init(valid: jade, invalid: red, removal: blue), crosshairWidth: 1.5,
            removeMark: red, restoreMark: jade, removalMarkCasing: silk, removedStoneOutline: ink)
    }()
}

/// Both clocks and player chips pick up the warm light of the blurred market.
struct FestivalDeckPlayerSurface: View {
    let color: StoneColor
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    static func tintColors(_ color: StoneColor) -> [Color] {
        color == .white
            ? [Color(themeHex: 0xFFCC98).opacity(0.92), Color(themeHex: 0xFFCAAA).opacity(0.84),
               Color(themeHex: 0xDFB8C9).opacity(0.72), Color(themeHex: 0xEEBDB6).opacity(0.73),
               Color(themeHex: 0xE1BAD3).opacity(0.73)]
            : [FestivalDeck.plum.opacity(0.80), Color(themeHex: 0x462437).opacity(0.77)]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        if reduceTransparency || contrast == .increased {
            shape.fill(SurroundTheme.festivalDeck.clockSolidSurface(color))
                .overlay {
                    shape.strokeBorder(SurroundTheme.festivalDeck.identityChipBorder(color), lineWidth: 1)
                }
        } else {
            shape.fill(.ultraThinMaterial)
                .overlay {
                    shape.fill(LinearGradient(colors: Self.tintColors(color),
                                              startPoint: .leading, endPoint: .trailing))
                }
        }
    }
}

enum FestivalDeckClockHighlight: Equatable {
    case none, badge, rim, warning

    init(state: GameDetailClockState, showsBadge: Bool) {
        guard state.running else { self = .none; return }
        guard !state.suddenDeath else { self = .warning; return }
        // Estimates can suppress the turn on both sides. Preserve the
        // running cue without relighting an unrelated status or undo menu.
        let turn = showsBadge && state.isToMove && state.estimatedLead == nil
            && !state.ownsUndoRequest && !state.passed && !state.showsConnectionMark
        self = turn ? .badge : .rim
    }
}

struct FestivalDeckTurnBadge: View {
    let color: StoneColor

    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: [Color(themeHex: 0xFFE18B), FestivalDeck.brass],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                if color == .white {
                    Capsule().strokeBorder(FestivalDeck.plum.opacity(0.6), lineWidth: 1)
                }
            }
    }
}

/// The badge can swap sides or move into the countdown row. Resolve its
/// bounds in the clock's background so the light follows the actual label.
struct FestivalDeckTurnLight: View {
    let color: StoneColor
    let badge: CGRect
    let clockSize: CGSize
    let cornerRadius: CGFloat

    var body: some View {
        // Narrow columns put the countdown directly under the badge. Draw
        // a shallow pool there so the numerals stay on dark glass.
        let spread = min(clockSize.width * 0.21, clockSize.height * 0.65, 68)
        let radius = badge.width / 2 + spread * 0.75
        let light = Color(themeHex: 0xFF941B)
        let glow = RadialGradient(colors: [light.opacity(color == .black ? 0.80 : 0.60), light.opacity(0)],
                                  center: .center, startRadius: 0, endRadius: radius)
            .frame(width: 2 * radius, height: 2 * radius)
            .scaleEffect(x: 1, y: spread / max(1, radius))
            .position(x: badge.midX, y: badge.midY)
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        glow.clipShape(shape)
            .overlay {
                shape.strokeBorder(FestivalDeck.brass, lineWidth: 1).mask(glow)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The Open display gives the navigation bar's top or trailing space back
/// to the game in Zen. Keep both layouts in the same coordinate space, even
/// on the pass where the native bar still belongs to the previous mode.
struct FestivalDeckViewport: Equatable {
    let size: CGSize
    let top: CGFloat
    let verticalToolbar: Bool

    func expanded(width: CGFloat) -> Self {
        Self(size: CGSize(width: width, height: size.height + top), top: 0, verticalToolbar: false)
    }
}

/// The native playing face supplies the opening in the painted stage. Only
/// the main board reports an anchor, including when Chat shrinks it to a
/// solid board. Scenery stays outside that opening at every cell size.
struct FestivalDeckSceneLayout: Equatable {
    let face: CGRect?
    let spansWidth: Bool

    init(size: CGSize, boards: [BoardSceneShadowRegion]) {
        let viewport = CGRect(origin: .zero, size: size)
        let visible = boards.filter {
            let face = $0.faceBounds
            return !face.isEmpty && face.width.isFinite && face.height.isFinite
                && face.minX.isFinite && face.minY.isFinite && !face.intersection(viewport).isEmpty
        }
        let main = visible.max { lhs, rhs in
            if lhs.isDetailed != rhs.isDetailed { return rhs.isDetailed }
            let a = lhs.faceBounds.intersection(viewport)
            let b = rhs.faceBounds.intersection(viewport)
            return a.width * a.height < b.width * b.height
        }?.faceBounds
        face = main
        // Keep the side rails when Zen leaves a narrow gutter. Only a
        // board touching both edges of the display needs the separate pier.
        spansWidth = main.map {
            size.height > size.width && abs($0.minX) <= 1 && abs(size.width - $0.maxX) <= 1
        } ?? false
    }
}

/// Fit the eight surrounding pieces of a single painting to the live board.
/// Cuts run just inside the blank wood to keep the lanterns and bridge ends
/// intact. Excess scenery extends offscreen instead of squeezing into a gutter.
struct FestivalDeckStage {
    struct Painting {
        let name: String
        let size: CGSize
        let opening: CGRect
        let walkway: CGRect
        let stairs: CGRect

        // Inner edges of the rails and the two wooden crossings in source pixels.
        static let wide = Painting(name: "FestivalDeckStage", size: CGSize(width: 1536, height: 1024),
                                   opening: CGRect(x: 526, y: 271, width: 483, height: 438),
                                   walkway: CGRect(x: 396, y: 456, width: 130, height: 83),
                                   stairs: CGRect(x: 704, y: 709, width: 120, height: 137))
        static let tall = Painting(name: "FestivalDeckStageTall", size: CGSize(width: 941, height: 1672),
                                   opening: CGRect(x: 278, y: 982, width: 375, height: 374),
                                   walkway: CGRect(x: 179, y: 1147, width: 99, height: 71),
                                   stairs: CGRect(x: 416, y: 1356, width: 98, height: 118))
    }

    struct Band {
        let source: CGFloat
        let origin: CGFloat
        let length: CGFloat
        let scale: CGFloat

        func position(_ pixel: CGFloat) -> CGFloat {
            origin + (pixel - source) * scale
        }

        /// Only controls between the landing and the shore can cover a crossing.
        func offset(_ crossing: ClosedRange<CGFloat>, along axis: Axis,
                    across depth: ClosedRange<CGFloat>, avoiding controls: [CGRect]) -> CGFloat {
            let obstacles: [ClosedRange<CGFloat>] = controls.compactMap { frame in
                guard !frame.isEmpty, frame.minX.isFinite, frame.minY.isFinite,
                      frame.maxX.isFinite, frame.maxY.isFinite else { return nil }
                let rect = frame.insetBy(dx: -6, dy: -6)
                if axis == .horizontal {
                    guard depth.overlaps(rect.minY...rect.maxY) else { return nil }
                    return rect.minX...rect.maxX
                }
                guard depth.overlaps(rect.minX...rect.maxX) else { return nil }
                return rect.minY...rect.maxY
            }
            let start = position(crossing.lowerBound), end = position(crossing.upperBound)
            guard obstacles.contains(where: { $0.overlaps(start...end) }) else { return 0 }
            let leading = start - origin, trailing = origin + length - end
            // Limit compression on the short side even in a crowded column.
            let limits = (-leading * 0.65)...(trailing * 0.65)
            // Prefer the nearest clear position and stay still under a full panel.
            func cost(_ offset: CGFloat) -> CGFloat {
                obstacles.reduce(abs(offset) * 0.08) { total, obstacle in
                    total + max(0, min(end + offset, obstacle.upperBound)
                                   - max(start + offset, obstacle.lowerBound))
                }
            }
            let initial = cost(0)
            var shift: CGFloat = 0, best = initial
            for obstacle in obstacles {
                for edge in [obstacle.lowerBound - end, obstacle.upperBound - start] {
                    let delta = min(limits.upperBound, max(limits.lowerBound, edge))
                    let score = cost(delta)
                    if score < best {
                        shift = delta
                        best = score
                    }
                }
            }
            // A narrow sliver between two cards isn't worth moving the bank for.
            return initial - best > (end - start) * 0.12 ? shift : 0
        }

        /// Slide a crossing intact along its rail, keeping both corners fixed.
        func fitting(_ crossing: ClosedRange<CGFloat>, shift requested: CGFloat) -> [Band] {
            guard requested != 0 else { return [self] }
            let start = position(crossing.lowerBound), end = position(crossing.upperBound)
            let leading = start - origin, trailing = origin + length - end
            let shift = min(trailing * 0.65, max(-leading * 0.65, requested))
            return [
                Band(source: source, origin: origin, length: leading + shift,
                     scale: scale * (leading + shift) / leading),
                Band(source: crossing.lowerBound, origin: start + shift, length: end - start, scale: scale),
                Band(source: crossing.upperBound, origin: end + shift, length: trailing - shift,
                     scale: scale * (trailing - shift) / trailing)
            ]
        }
    }

    /// The portrait pier has no side rails. Pan the entire bank and enlarge
    /// it just enough to cover the window, keeping the market stalls in scale.
    static func pierFrame(in region: CGRect, controls: [CGRect]) -> CGRect {
        let scale = max(region.width / 941, region.height / 332)
        let width = 941 * scale
        let band = Band(source: 0, origin: region.midX - width / 2, length: width, scale: scale)
        let depth = region.minY...min(region.maxY, region.minY + 167 * scale)
        let shift = band.offset(375...538, along: .horizontal, across: depth, avoiding: controls)
        guard shift != 0 else {
            return CGRect(x: band.origin, y: region.minY, width: width, height: 332 * scale)
        }
        let center = min(region.maxX - 84 * scale, max(region.minX + 84 * scale, band.position(456) + shift))
        let zoom = min(scale * 1.3, max(scale, (center - region.minX) / 456, (region.maxX - center) / 485))
        let x = max(region.maxX - 941 * zoom, min(region.minX, center - 456 * zoom))
        return CGRect(x: x, y: region.minY, width: 941 * zoom, height: 332 * zoom)
    }

    let painting: Painting
    let columns: [Band]
    let rows: [Band]
    let walkwayRows: [Band]
    let stairColumns: [Band]

    /// The close view has a separate, more detailed bank. Its walkway runs
    /// off the right edge, so we can crop the planks at the board's rail.
    struct WestBank {
        static let size = CGSize(width: 887, height: 1774)
        static let walkway = CGRect(x: 535, y: 823, width: 352, height: 91)
        // The strip between the suspended lanterns and the lower row of
        // stalls is uninterrupted water in the original stage painting.
        static let water = CGRect(x: 451, y: 140, width: 28, height: 672)
        let frame: CGRect
        let rail: CGFloat
        let landing: CGRect

        init(side: Band, crossing: Band, height: CGFloat) {
            let walk = Self.walkway
            let center = crossing.position(Painting.wide.walkway.midY)
            rail = side.position(513)
            // Cover both ends even when the clock pushes the crossing well
            // above or below center. Buildings and planks share one scale.
            // Crop the planks as the rail moves. Zooming in proportion to
            // the growing board also moved the roofs vertically in Zen.
            let pierLength = rail - side.position(Painting.wide.walkway.minX)
            let scale = max(pierLength / walk.width, rail / Self.size.width,
                            center / walk.midY, (height - center) / (Self.size.height - walk.midY))
            let shore = min(0, side.position(Painting.wide.walkway.minX) - walk.minX * scale)
            frame = CGRect(x: max(rail - Self.size.width * scale, shore), y: center - walk.midY * scale,
                           width: Self.size.width * scale, height: Self.size.height * scale)
            let start = frame.minX + walk.minX * scale
            landing = CGRect(x: start, y: frame.minY + walk.minY * scale,
                             width: rail - start, height: walk.height * scale)
        }
    }

    /// With little room beside the board, the visible shops are along the
    /// upper shore instead. Match the waterline and crop the roof and eaves.
    struct NorthBank {
        static let size = CGSize(width: 2172, height: 724)
        static let waterline: CGFloat = 430
        let frame: CGRect
        let blend: ClosedRange<CGFloat>

        init(top: Band, width: CGFloat) {
            blend = top.position(168)...top.position(185)
            let scale = max(width / Self.size.width, blend.lowerBound / Self.waterline)
            frame = CGRect(x: (width - Self.size.width * scale) / 2,
                           y: blend.lowerBound - Self.waterline * scale,
                           width: Self.size.width * scale, height: Self.size.height * scale)
        }
    }

    let westBank: WestBank?
    let northBank: NorthBank?

    /// Zen removes or shrinks the very controls that selected a landing.
    /// Keep the displacement from the board center in points so the market
    /// doesn't pan through the clocks when the closest clear side changes.
    struct Crossings: Equatable {
        let viewport: CGSize
        let walkway: CGFloat
        let stairs: CGFloat
    }
    let crossings: Crossings

    init(face: CGRect, viewport: CGSize, controls: [CGRect] = [], keeping play: Crossings? = nil) {
        // A low board needs the longer stretch of river. Choose by the
        // space above it, since portrait windows can also have high boards.
        let wide = Painting.wide.opening
        painting = face.minY > face.height * wide.minY / wide.height ? .tall : .wide
        let opening = painting.opening
        let natural = min(face.width / opening.width, face.height / opening.height)
        // Allow the water margins to grow with larger player labels. A
        // distant view would crop too much of the stage to keep that join.
        let water = WestBank.water
        let closeScale = max(natural * 0.9, face.minY / (wide.minY - water.minY),
                             (viewport.height - face.maxY) / (water.maxY - wide.maxY))
        let showsWest = painting.name == Painting.wide.name && closeScale <= natural * 1.1
            && face.minX > (wide.minX - water.minX) * closeScale
        let scale = showsWest ? closeScale : natural * 0.9
        func bands(_ start: CGFloat, _ end: CGFloat, _ limit: CGFloat,
                   _ low: CGFloat, _ high: CGFloat, _ extent: CGFloat) -> [Band] {
            let before = max(scale, low / start)
            let after = max(scale, (extent - high) / (limit - end))
            let inset = min(32, (high - low) / (2 * (before + after)))
            let first = low + inset * before, last = high - inset * after
            let left = low - start * before
            return [
                Band(source: 0, origin: left, length: first - left, scale: before),
                Band(source: start + inset, origin: first, length: last - first,
                     scale: (last - first) / (end - start - 2 * inset)),
                Band(source: end - inset, origin: last, length: (limit - end + inset) * after, scale: after)
            ]
        }
        columns = bands(opening.minX, opening.maxX, painting.size.width, face.minX, face.maxX, viewport.width)
        rows = bands(opening.minY, opening.maxY, painting.size.height, face.minY, face.maxY, viewport.height)
        let walk = painting.walkway, stairs = painting.stairs
        if let play, play.viewport == viewport {
            crossings = play
        } else {
            crossings = Crossings(viewport: viewport,
                walkway: rows[1].offset(walk.minY...walk.maxY, along: .vertical,
                                        across: columns[0].position(walk.minX)...face.minX, avoiding: controls),
                stairs: columns[1].offset(stairs.minX...stairs.maxX, along: .horizontal,
                                          across: face.maxY...rows[2].position(stairs.maxY), avoiding: controls))
        }
        walkwayRows = rows[1].fitting(walk.minY...walk.maxY, shift: crossings.walkway)
        stairColumns = columns[1].fitting(stairs.minX...stairs.maxX, shift: crossings.stairs)
        westBank = showsWest ? WestBank(side: columns[0], crossing: walkwayRows[walkwayRows.count / 2],
                                        height: viewport.height) : nil
        // Beyond these two banks the river turns at the corners, so the
        // full-width panorama would cut through the lanterns or the bridge.
        let showsNorth = painting.name == Painting.wide.name && rows[0].position(168) > 0
            && columns[0].position(water.minX) <= 0 && columns[2].position(1100) >= viewport.width
        northBank = showsNorth ? NorthBank(top: rows[0], width: viewport.width) : nil
    }

    func draw(in context: GraphicsContext, viewport: CGRect, face: CGRect) {
        let stage = context.resolve(Image(decorative: painting.name, bundle: FestivalDeck.bundle))
        var scene = context
        scene.clip(to: Path(face), style: FillStyle(antialiased: false), options: .inverse)
        func draw(_ x: Band, _ y: Band) {
            let region = CGRect(x: x.origin, y: y.origin, width: x.length, height: y.length)
            guard region.intersects(viewport) else { return }
            var tile = scene
            tile.clip(to: Path(region), style: FillStyle(antialiased: false))
            tile.draw(stage, in: CGRect(x: x.position(0), y: y.position(0),
                                        width: painting.size.width * x.scale, height: painting.size.height * y.scale))
        }
        for x in columns { draw(x, rows[0]) }
        for y in walkwayRows { draw(columns[0], y) }
        draw(columns[2], rows[1])
        draw(columns[0], rows[2])
        for x in stairColumns { draw(x, rows[2]) }
        draw(columns[2], rows[2])

        if let northBank {
            let bank = context.resolve(Image(decorative: "FestivalDeckNorthBank", bundle: FestivalDeck.bundle))
            scene.clipToLayer { mask in
                mask.fill(Path(viewport), with: .linearGradient(Gradient(colors: [.black, .clear]),
                    startPoint: CGPoint(x: 0, y: northBank.blend.lowerBound),
                    endPoint: CGPoint(x: 0, y: northBank.blend.upperBound)))
            }
            scene.draw(bank, in: northBank.frame)
            return
        }
        if let westBank {
            let side = columns[0], crossing = walkwayRows[walkwayRows.count / 2]
            let walk = painting.walkway
            let bank = context.resolve(Image(decorative: "FestivalDeckWestBank", bundle: FestivalDeck.bundle))
            scene.clipToLayer { mask in
                // Keep the original lanterns, corner fittings and reflections.
                // Through the crossing replace the old pier right up to the rail.
                mask.fill(Path(viewport), with: .linearGradient(Gradient(colors: [.black, .clear]),
                    startPoint: CGPoint(x: side.position(WestBank.water.minX), y: 0),
                    endPoint: CGPoint(x: side.position(WestBank.water.maxX), y: 0)))
                let oldPier = CGRect(x: 0, y: crossing.position(walk.minY), width: westBank.rail,
                                     height: walk.height * crossing.scale)
                let margin = side.scale * 24
                let joint = oldPier.union(westBank.landing).insetBy(dx: 0, dy: -margin)
                let fade = margin / joint.height
                let coverage = Gradient(stops: [.init(color: .clear, location: 0),
                                                .init(color: .black, location: fade),
                                                .init(color: .black, location: 1 - fade),
                                                .init(color: .clear, location: 1)])
                mask.fill(Path(joint), with: .linearGradient(coverage,
                          startPoint: CGPoint(x: 0, y: joint.minY), endPoint: CGPoint(x: 0, y: joint.maxY)),
                          style: FillStyle(antialiased: false))
            }
            scene.draw(bank, in: westBank.frame)
            return
        }

        // The rail can flex between its corner fittings. Give the buildings
        // beyond it more room by panning the whole bank up to the overhead
        // lanterns and the bottom stalls. Blend the join in open water.
        guard walkwayRows.count == 3, painting.name == Painting.wide.name else { return }
        let side = columns[0], walk = walkwayRows[1]
        let edge = side.position(475)
        guard edge > 0 else { return }
        let bank = Band(source: 0, origin: side.origin, length: edge - side.origin, scale: side.scale)
        let top = max(0, rows[0].position(115)), bottom = min(viewport.height, rows[2].position(802))
        let end = walk.origin + walk.length
        let before = painting.walkway.minY - 115, after = 802 - painting.walkway.maxY
        let topScale = max(top > 0 ? 0 : side.scale, (walk.origin - top) / before)
        let bottomScale = max(bottom < viewport.height ? 0 : side.scale, (bottom - end) / after)
        scene.clipToLayer { mask in
            mask.fill(Path(viewport), with: .linearGradient(Gradient(colors: [.black, .clear]),
                startPoint: CGPoint(x: side.position(451), y: 0), endPoint: CGPoint(x: edge, y: 0)))
        }
        if walk.origin > top {
            draw(bank, Band(source: painting.walkway.minY - (walk.origin - top) / topScale,
                            origin: top, length: walk.origin - top, scale: topScale))
        }
        if bottom > end {
            draw(bank, Band(source: painting.walkway.maxY, origin: end, length: bottom - end, scale: bottomScale))
        }
    }
}

struct FestivalDeckScene: View {
    let boards: [BoardSceneShadowRegion]
    var controls: [CGRect] = []
    var keepsCrossings = false
    @State private var playCrossings: FestivalDeckStage.Crossings?

    var body: some View {
        GeometryReader { geometry in
            let layout = FestivalDeckSceneLayout(size: geometry.size, boards: boards)
            if let face = layout.face, !layout.spansWidth {
                let stage = FestivalDeckStage(face: face, viewport: geometry.size, controls: controls,
                                              keeping: keepsCrossings ? playCrossings : nil)
                Canvas { context, size in
                    let viewport = CGRect(origin: .zero, size: size)
                    context.fill(Path(viewport), with: .color(FestivalDeck.page))
                    stage.draw(in: context, viewport: viewport, face: face)
                }
                .onChange(of: stage.crossings, initial: true) { _, crossings in
                    if !keepsCrossings { playCrossings = crossings }
                }
            } else {
                canal(face: layout.face)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func canal(face: CGRect?) -> some View {
        Canvas { context, size in
            let viewport = CGRect(origin: .zero, size: size)
            context.fill(Path(viewport), with: .color(FestivalDeck.page))
            if let face {
                // Clip the artwork at the live board instead of stretching its
                // baked empty center. The bridge and stairs meet opposite rails.
                context.fill(Path(CGRect(x: 0, y: face.minY, width: size.width, height: face.height)),
                             with: .color(FestivalDeck.timber))
                drawBank("FestivalDeckMarket", in: CGRect(x: 0, y: 0, width: size.width, height: face.minY),
                         above: true, context: context)
                drawBank("FestivalDeckPier", in: CGRect(x: 0, y: face.maxY, width: size.width,
                                                       height: size.height - face.maxY),
                         above: false, context: context)
            } else {
                let canal = context.resolve(Image(decorative: "FestivalDeckCanal", bundle: FestivalDeck.bundle))
                guard canal.size.width > 0, canal.size.height > 0 else { return }
                let scale = max(size.width / canal.size.width, size.height / canal.size.height)
                let width = canal.size.width * scale
                let height = canal.size.height * scale
                context.draw(canal, in: CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2,
                                              width: width, height: height))
            }
        }
    }

    private func drawBank(_ name: String, in region: CGRect, above: Bool, context: GraphicsContext) {
        guard region.size.height > 0 else { return }
        let bank = context.resolve(Image(decorative: name, bundle: FestivalDeck.bundle))
        guard bank.size.width > 0, bank.size.height > 0 else { return }
        var drawing = context
        drawing.clip(to: Path(region))
        if above {
            let scale = max(region.width / bank.size.width, region.height / bank.size.height)
            let width = bank.size.width * scale, height = bank.size.height * scale
            drawing.draw(bank, in: CGRect(x: region.midX - width / 2, y: region.maxY - height,
                                          width: width, height: height))
        } else {
            drawing.draw(bank, in: FestivalDeckStage.pierFrame(in: region, controls: controls))
        }
    }
}

/// Shade the market behind the native toolbar groups. No effect on a
/// preview tile, the playing surface or the controls themselves.
struct FestivalDeckToolbarShade: View {
    private var barShade: Color {
        if #available(iOS 26, macCatalyst 26, *) { return FestivalDeck.page.opacity(0.46) }
        return FestivalDeck.page.opacity(0.88)
    }

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [barShade, barShade, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 116)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, barShade, barShade], startPoint: .top, endPoint: .bottom)
                .frame(height: 114)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
