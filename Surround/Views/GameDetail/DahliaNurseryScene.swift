import SwiftUI

/// Nursery flowers keep the scale of the playing blooms. Planting continues
/// beneath the native opaque board, whose timber rim supplies the occlusion.
struct DahliaNurserySceneLayout: Equatable {
    let cellSize: CGFloat
    let gravelTileSize: CGFloat
    let apricot: CGRect
    let coral: CGRect

    init(size: CGSize, boards: [BoardSceneShadowRegion]) {
        let width = size.width.isFinite ? max(0, size.width) : 0
        let height = size.height.isFinite ? max(0, size.height) : 0
        let viewport = CGRect(x: 0, y: 0, width: width, height: height)
        let visible = boards.filter {
            $0.bounds.minX.isFinite && $0.bounds.minY.isFinite
                && $0.bounds.width.isFinite && $0.bounds.height.isFinite
                && !$0.bounds.isEmpty && $0.bounds.intersects(viewport)
        }
        let main = visible.max {
            let a = $0.faceBounds.intersection(viewport)
            let b = $1.faceBounds.intersection(viewport)
            return a.width * a.height < b.width * b.height
        }
        // A hidden board leaves a modest planted scene, with no stale geometry.
        let fallback = max(14, min(32, min(width, height) / 19))
        let resolvedCell = main.map { $0.cellSize.isFinite && $0.cellSize > 0 ? $0.cellSize : fallback } ?? fallback
        cellSize = resolvedCell
        // One quiet ground field covers the scene without a repeated pebble grid.
        gravelTileSize = max(max(width, height), max(128, cellSize * 24))
        // Flower sizes are measured from the source art, not its leafy bounds.
        // Mapping both whole images in points avoids an aspect-fill enlargement
        // when a phone rotates, a side panel opens, or the Duo changes pose.
        let apricotSide = cellSize * 16
        let coralSide = cellSize * 12.8
        apricot = CGRect(x: -cellSize * 2, y: -cellSize * 2,
                         width: apricotSide, height: apricotSide)
        coral = CGRect(x: width - coralSide, y: height - coralSide,
                       width: coralSide, height: coralSide)
    }
}

struct DahliaNurseryScene: View {
    let scheme: ColorScheme
    var boards: [BoardSceneShadowRegion] = []

    var body: some View {
        GeometryReader { geometry in
            let layout = DahliaNurserySceneLayout(size: geometry.size, boards: boards)
            ZStack {
                DahliaNursery.page
                Canvas { context, size in
                    let side = layout.gravelTileSize
                    let image = context.resolve(Image(decorative: "DahliaNurseryGravel", bundle: DahliaNursery.bundle))
                    context.draw(image, in: CGRect(x: (size.width - side) / 2,
                                                   y: (size.height - side) / 2,
                                                   width: side, height: side))
                    // Composite the photographic shade directly against the
                    // path in one Canvas: white stays neutral under multiply.
                    // The native opaque playing face is drawn above this scene.
                    var sunlight = context
                    sunlight.blendMode = .multiply
                    sunlight.opacity = scheme == .dark ? 0.45 : 0.70
                    sunlight.draw(Image(decorative: "DahliaNurseryShade", bundle: DahliaNursery.bundle),
                                  in: CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2,
                                             width: side, height: side))
                }
                .colorMultiply(scheme == .dark ? Color(themeHex: 0x969087) : .white)

                Canvas { context, _ in
                    context.draw(Image(decorative: "DahliaNurseryDriftApricot", bundle: DahliaNursery.bundle),
                                 in: layout.apricot)
                    context.draw(Image(decorative: "DahliaNurseryDriftCoral", bundle: DahliaNursery.bundle),
                                 in: layout.coral)
                }
                .colorMultiply(scheme == .dark ? Color(themeHex: 0xAAA59B) : .white)
                .shadow(color: Color(themeHex: 0x332D1F).opacity(scheme == .dark ? 0.22 : 0.32),
                        radius: layout.cellSize * 0.24,
                        x: layout.cellSize * 0.35, y: layout.cellSize * 0.55)
                // The board face and sidewall are opaque above this scene.
                // Let them cover whole plants naturally at the timber edge;
                // an expanded mask would cut and fade blooms outside the rim.
                if #unavailable(iOS 26, macCatalyst 26) {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [DahliaNursery.page.opacity(0.94), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 76)
                        Spacer(minLength: 0)
                        LinearGradient(colors: [.clear, DahliaNursery.page.opacity(0.94)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 66)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
