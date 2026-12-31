import SwiftUI

final class KoiPondBoard {
    private init() {}

    private static let pebbles: StoneImages? = {
        let bundle = Bundle(for: KoiPondBoard.self)
        guard let charcoal = UIImage(named: "KoiPondBlackStone", in: bundle, compatibleWith: nil),
              let cream = UIImage(named: "KoiPondWhiteStone", in: bundle, compatibleWith: nil) else { return nil }
        return StoneImages(black: [charcoal], white: [cream])
    }()

    fileprivate static let charcoalGrain = Image(decorative: "KoiPondBlackGrain", bundle: KoiPond.bundle)
    fileprivate static let creamGrain = Image(decorative: "KoiPondWhiteGrain", bundle: KoiPond.bundle)

    static func appearance(for scheme: ColorScheme) -> BoardAppearance {
        let night = scheme == .dark
        let pond = Color(themeHex: night ? 0x466886 : 0x508284)
        let ink = Color(themeHex: night ? 0x081126 : 0x071D20)
        let cream = Color(themeHex: night ? 0xF7FCFF : 0xFFF7E8)
        let lettering = night ? cream : Color(themeHex: 0x00080A)
        let line = night ? Color(themeHex: 0xB9D3EA) : ink
        let leaves = Color(themeHex: night ? 0x86FBC1 : 0x082D17)
        let vermilion = Color(themeHex: night ? 0xFFC6B3 : 0x531017)
        let highlight = Color(themeHex: night ? 0xFFE2B4 : 0x031E2F)
        let casing = night ? ink : cream
        return BoardAppearance(
            boardColor: pond,
            // Compensate for the deeper water visible beneath the pane so its
            // overall color stays close to the solid board at small sizes.
            waterGlass: Color(themeHex: night ? 0x517495 : 0x5B8B8B).opacity(0.85),
            castsBoardShadow: false, gridLineScale: 1.2, gridStyle: .incised,
            gridLipColor: ink.opacity(night ? 0.60 : 0.36),
            stoneImages: pebbles, imageStoneShadow: .contact,
            gridColor: line, coordinateColor: lettering,
            black: StonePalette(
                highlight: Color(themeHex: night ? 0x50688A : 0x445559), shade: ink,
                flat: Color(themeHex: night ? 0x101623 : 0x181E22),
                lastMove: cream, label: cream, detailedMarkerCasing: ink),
            white: StonePalette(
                highlight: cream, shade: Color(themeHex: night ? 0x94A1AD : 0xAE9980),
                flat: Color(themeHex: night ? 0xEDF0F4 : 0xF6EFDD), outline: ink,
                lastMove: ink, label: ink, detailedMarkerCasing: cream),
            emptyPointMarker: lettering, markOutline: line, dameColor: Color(themeHex: night ? 0xF4D5FF : 0x291433),
            highlightColor: highlight, highlightCasing: casing,
            crosshair: .init(valid: leaves, invalid: vermilion, removal: highlight),
            crosshairWidth: 1.5, removeMark: vermilion, restoreMark: leaves,
            removalMarkCasing: casing, removedStoneOutline: line)
    }
}

/// The chip's fine mineral inclusions come from the corresponding board stone.
/// Their scale stays fixed as the identity becomes a header, row or column.
struct KoiPondPebbleChip: View {
    let color: StoneColor
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let dark = color == .black
        let night = scheme == .dark
        let face = dark ? Color(themeHex: night ? 0x1A2B3C : 0x303636)
                        : Color(themeHex: night ? 0xB5C8D8 : 0xF3E5CD)
        let light = dark ? Color(themeHex: night ? 0x859FB5 : 0x96958A)
                         : Color(themeHex: night ? 0xF3FAFF : 0xFFFCED)
        let shade = dark ? Color(themeHex: 0x080F13)
                         : Color(themeHex: night ? 0x8199B0 : 0xAD9981)
        let highContrast = contrast == .increased
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let shoulder = min(6, side * 0.10)
            let shape = RoundedRectangle(cornerRadius: max(cornerRadius, min(17, side * 0.26)),
                                         style: .continuous)
            ZStack {
                // A broad soft shoulder rolls away from the upper-left light.
                // Both shadows are inside the stone, beneath its mineral grain.
                shape.fill(face
                    .shadow(.inner(color: light.opacity(0.48), radius: shoulder * 0.55,
                                   x: shoulder * 0.30, y: shoulder * 0.68))
                    .shadow(.inner(color: shade.opacity(0.50), radius: shoulder * 0.68,
                                   x: -shoulder * 0.25, y: -shoulder * 0.72)))
                if !highContrast {
                    shape.fill(ImagePaint(image: dark ? KoiPondBoard.charcoalGrain : KoiPondBoard.creamGrain,
                                          scale: 0.48))
                        .mask {
                            RadialGradient(stops: [.init(color: .white.opacity(0.38), location: 0),
                                                   .init(color: .white.opacity(0.46), location: 0.65),
                                                   .init(color: .white.opacity(0.82), location: 1)],
                                           center: .center, startRadius: 0,
                                           endRadius: max(1, max(geometry.size.width, geometry.size.height) / 2))
                        }
                }
                shape.strokeBorder(LinearGradient(colors: [light, shade],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing),
                                   lineWidth: highContrast ? 1.5 : max(0.65, 1 / displayScale))
                if night && !highContrast {
                    KoiPondSheen(shape: shape)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The pond runs continuously below the glass in Game Detail. An isolated
/// board supplies the water and submerged koi behind its own pane.
struct KoiPondGlassFace: View {
    let tint: Color
    let opaqueColor: Color
    let surfaceIsInScene: Bool
    let cellSize: CGFloat
    let cornerRadius: CGFloat
    let reduceTransparency: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Keep the entire bevel within 15% of a cell. The first grid line
        // sits half a cell in, well beyond the polished edge.
        let rim = min(1.35, cellSize * 0.05)
        let bevel = 2 * rim
        let night = scheme == .dark
        let glint = Color(themeHex: night ? 0xD5F0FF : 0xE1FFFA)
        let shape = RoundedRectangle(cornerRadius: max(cornerRadius, min(4, cellSize * 0.14)),
                                     style: .continuous)
        ZStack {
            if !surfaceIsInScene && !reduceTransparency {
                KoiPondSubmergedView(scheme: scheme)
            }
            // The cut edge sees the same pond through a deeper tint.
            // Keep the opaque backing under the entire cut for Reduce Transparency.
            shape.inset(by: reduceTransparency ? 0 : bevel)
                .fill(reduceTransparency ? opaqueColor : tint)
            shape.strokeBorder(LinearGradient(colors: [
                Color(themeHex: night ? 0x598DBB : 0x428F8C).opacity(0.46),
                Color(themeHex: night ? 0x0C243D : 0x073940).opacity(0.72)
            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: bevel)

            // Sun catches the outer cut by the lilies, then reappears along
            // the inside of the lower lip. Both highlights stay off the grid.
            shape.strokeBorder(LinearGradient(stops: [
                .init(color: glint.opacity(0.68), location: 0),
                .init(color: .white, location: 0.08),
                .init(color: glint.opacity(0.53), location: 0.22),
                .init(color: glint.opacity(0.22), location: 0.55),
                .init(color: glint.opacity(0.42), location: 1)
            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: rim * 0.85)
            shape.inset(by: bevel).strokeBorder(LinearGradient(colors: [
                glint.opacity(0.21), glint.opacity(0.08), glint.opacity(0.58)
            ], startPoint: .top, endPoint: .bottom), lineWidth: rim)
            if surfaceIsInScene && night && !reduceTransparency {
                KoiPondSheen(shape: shape, boardRim: bevel)
            }
        }
        .clipShape(shape)
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
