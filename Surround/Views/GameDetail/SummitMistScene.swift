import SwiftUI

/// The mountain belongs to the main playing field. Chat thumbnails and small
/// solid boards never acquire a second summit, and hiding the board leaves mist.
struct SummitMistSceneLayout: Equatable {
    /// Slice inside the transparent hole, retaining the source's complete
    /// irregular inner rock lip in the eight perimeter patches.
    static let aperture = CGRect(x: 236.0 / 1254, y: 264.0 / 1254,
                                 width: 774.0 / 1254, height: 751.0 / 1254)
    let board: CGRect
    let rim: CGRect
    let join: SummitMistSurfaceJoin

    /// The natural rock lip sits in front of the fully opaque playing face.
    /// Its clear aperture and contact shadow stop before the first grid line.
    var rockAperture: CGRect {
        var aperture = board.insetBy(dx: join.rockOverlap, dy: join.rockOverlap)
        aperture.size.height -= join.bottomRockOverlap - join.rockOverlap
        return aperture
    }

    init?(boards: [BoardSceneShadowRegion]) {
        guard let main = boards.filter({
            $0.isDetailed && !$0.faceBounds.isEmpty
                && $0.faceBounds.width.isFinite && $0.faceBounds.height.isFinite
                && $0.faceBounds.origin.x.isFinite && $0.faceBounds.origin.y.isFinite
        }).max(by: { $0.faceBounds.width * $0.faceBounds.height < $1.faceBounds.width * $1.faceBounds.height })
        else { return nil }
        board = main.faceBounds
        join = SummitMistSurfaceJoin(cellSize: main.cellSize)
        // The generated rim fits the live face; its outer rock, moss and pine
        // may extend behind the controls, never over the grid.
        let aperture = Self.aperture
        // Keep the pine and corner rocks in proportion on rectangular games.
        // Only the long, straight sides of the rim extend with the board.
        let scale = min(board.width / aperture.width, board.height / aperture.height)
        rim = CGRect(x: board.minX - aperture.minX * scale, y: board.minY - aperture.minY * scale,
                     width: board.width + (1 - aperture.width) * scale,
                     height: board.height + (1 - aperture.height) * scale)
    }
}

/// All contact rendering is confined to the empty half-cell outside the grid.
/// The board stays opaque; the source rock alpha supplies the edge itself.
struct SummitMistSurfaceJoin: Equatable {
    let cellSize: CGFloat
    var isDetailed: Bool { cellSize.isFinite && usesDetailedStoneRendering(at: cellSize) }
    var rockOverlap: CGFloat { isDetailed ? cellSize * 0.40 : 0 }
    // The bottom's clear source padding is slightly deeper than the sides.
    var bottomRockOverlap: CGFloat { isDetailed ? cellSize * 0.44 : 0 }
    var shadowInset: CGFloat { isDetailed ? cellSize * 0.48 : 0 }
    var contactRadius: CGFloat { isDetailed ? cellSize * 0.07 : 0 }
    var shadowRadius: CGFloat { isDetailed ? cellSize * 0.08 : 0 }
    var shadowOffset: CGSize {
        isDetailed ? CGSize(width: cellSize * 0.04, height: cellSize * 0.10) : .zero
    }
}

/// Occlusion stays at every rock/board joint. The separate daylight shadow
/// adds direction without leaving the lower edge detached from the recess.
struct SummitMistContactShadow: View {
    let layout: SummitMistSceneLayout

    var body: some View {
        Canvas { context, _ in
            var margin = Path(layout.board)
            margin.addRect(layout.board.insetBy(dx: layout.join.shadowInset,
                                               dy: layout.join.shadowInset))
            context.clip(to: margin, style: FillStyle(eoFill: true))
            let pigment = Color(themeHex: 0x142126)
            var contact = context
            contact.addFilter(.shadow(color: pigment.opacity(0.55),
                                      radius: layout.join.contactRadius,
                                      options: .shadowOnly))
            contact.drawLayer { layer in
                SummitMistRimArt.draw(in: &layer, layout: layout)
            }
            context.addFilter(.shadow(color: pigment.opacity(0.65),
                                      radius: layout.join.shadowRadius,
                                      x: layout.join.shadowOffset.width,
                                      y: layout.join.shadowOffset.height,
                                      options: .shadowOnly))
            context.drawLayer { layer in
                SummitMistRimArt.draw(in: &layer, layout: layout)
            }
        }
    }
}

struct SummitMistScene: View {
    let scheme: ColorScheme
    let boards: [BoardSceneShadowRegion]

    var body: some View {
        GeometryReader { geometry in
            SummitMistSceneDrawing(size: geometry.size, scheme: scheme,
                                   layout: SummitMistSceneLayout(boards: boards))
                .equatable()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Only the atmospheric drawing ticks; game state and layout stay outside its
/// timeline. A still phase is used for reduced motion and deterministic previews.
struct SummitMistAtmosphere: View {
    let scheme: ColorScheme
    let boards: [BoardSceneShadowRegion]
    var shells: [Path] = []
    var animates = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase

    private var moves: Bool {
        guard animates, !reduceMotion, scenePhase == .active else { return false }
        #if DEBUG && MAIN_APP
        if SurroundUITestContract.isEnabled {
            return ProcessInfo.processInfo.arguments.contains("--surround-mist-motion-preview")
        }
        #endif
        return true
    }

    var body: some View {
        if !reduceTransparency && contrast != .increased {
            field.mask {
                // Geometry is resolved outside the animated drawing. Plaques
                // keep their exact pigments and small boards remain solid.
                SummitMistAtmosphereMask(boards: boards, shells: shells)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var field: some View {
        if moves {
            TimelineView(.animation(minimumInterval: 1.0 / 20)) { tick in
                let duration = SummitMistAtmosphereField.cycleDuration
                let phase = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: duration) / duration
                SummitMistAtmosphereField(scheme: scheme, phase: phase)
            }
        } else {
            SummitMistAtmosphereField(scheme: scheme, phase: 0)
        }
    }
}

/// Broad feathered banks cross the viewport, with no uniform white wash or
/// large blur buffers. Periodic offsets join seamlessly over a 48-second drift.
struct SummitMistAtmosphereField: View {
    static let cycleDuration: TimeInterval = 48
    let scheme: ColorScheme
    let phase: Double

    var body: some View {
        Canvas { context, size in
            let angle = phase * 2 * Double.pi
            let span = max(size.width, size.height * 0.72)
            let pigment = Color(themeHex: scheme == .dark ? 0xBDCED7 : 0xEDF4F2)
            let banks: [(x: Double, y: Double, width: Double, height: Double, tilt: Double)] = [
                (0.05, 0.13, 1.20, 0.22, -0.16),
                (0.86, 0.32, 1.40, 0.26, -0.21),
                (0.28, 0.54, 1.55, 0.19, -0.12),
                (0.94, 0.73, 1.20, 0.29, -0.19),
                (0.12, 0.95, 1.50, 0.25, -0.14)
            ]
            for (index, bank) in banks.enumerated() {
                let offset = Double(index) * 1.7
                var cloud = context
                cloud.translateBy(x: size.width * bank.x + span * 0.12 * sin(angle + offset),
                                  y: size.height * bank.y + span * 0.035 * cos(angle + offset))
                cloud.rotate(by: .radians(bank.tilt))
                cloud.scaleBy(x: span * bank.width * 0.5, y: span * bank.height * 0.5)
                cloud.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                           with: .radialGradient(Gradient(stops: [
                            .init(color: pigment.opacity(0.80), location: 0),
                            .init(color: pigment.opacity(0.52), location: 0.40),
                            .init(color: pigment.opacity(0.16), location: 0.7),
                            .init(color: .clear, location: 1)
                           ]), center: .zero, startRadius: 0, endRadius: 1))
            }
            // Narrow, gently curling wisps give the eye a shape to follow
            // against the already foggy artwork. Each bank is made of three
            // overlapping lobes rather than a straight translucent stripe.
            for (index, height) in [0.34, 0.62, 0.91].enumerated() {
                let offset = Double(index) * 2.1
                let drift = span * 0.22 * sin(angle + offset)
                let rise = span * 0.055 * cos(angle + offset)
                for lobe in 0..<3 {
                    let step = Double(lobe) - 1
                    var wisp = context
                    wisp.translateBy(
                        x: size.width * 0.5 + step * span * 0.33 + drift,
                        y: size.height * height + rise
                            + span * 0.028 * sin(step * 1.8 + angle + offset))
                    wisp.rotate(by: .radians(-0.12 + 0.07 * sin(angle + step + offset)))
                    wisp.scaleBy(x: span * 0.31, y: span * (0.027 + 0.006 * cos(step + offset)))
                    wisp.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                              with: .radialGradient(Gradient(stops: [
                                .init(color: pigment.opacity(0.95), location: 0),
                                .init(color: pigment.opacity(0.68), location: 0.35),
                                .init(color: pigment.opacity(0.23), location: 0.7),
                                .init(color: .clear, location: 1)
                              ]), center: .zero, startRadius: 0, endRadius: 1))
                }
            }
        }
        // Bound the complete composited field, including overlapping banks.
        .opacity(scheme == .dark ? 0.22 : 0.28)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct SummitMistAtmosphereMask: View {
    let boards: [BoardSceneShadowRegion]
    var shells: [Path] = []

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            context.blendMode = .destinationOut
            for board in boards where !board.bounds.isEmpty {
                if board.isDetailed && usesDetailedStoneRendering(at: board.cellSize) {
                    // Feather the clearing rather than outlining the board
                    // with an abrupt rectangular hole in the atmosphere.
                    let face = board.faceBounds
                    var clearing = context
                    clearing.translateBy(x: face.midX, y: face.midY)
                    clearing.scaleBy(x: face.width * 0.7, y: face.height * 0.7)
                    clearing.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                                  with: .radialGradient(Gradient(stops: [
                                    .init(color: .white.opacity(0.85), location: 0),
                                    .init(color: .white.opacity(0.80), location: 0.60),
                                    .init(color: .clear, location: 1)
                                  ]), center: .zero, startRadius: 0, endRadius: 1))
                } else {
                    context.fill(Path(board.bounds.insetBy(dx: -1, dy: -1)), with: .color(.white))
                }
            }
            for shell in shells { context.fill(shell, with: .color(.white)) }
        }
    }
}

/// Text panels and action clusters keep their tested contrast while the mist
/// flows through the surrounding scene. This preference never measures layout.
struct SummitMistAtmosphereExclusion: ViewModifier {
    var cornerRadius: CGFloat = 12
    @Environment(\.surroundTheme) private var theme
    @Environment(\.gameDetailSlotVisible) private var visible

    func body(content: Content) -> some View {
        content.transformAnchorPreference(key: GameDetailForegroundAnchorsKey.self, value: .bounds) { anchors, bounds in
            if theme == .summitMist && visible {
                anchors.shells.append(.init(bounds: bounds, cornerRadius: cornerRadius))
            }
        }
    }
}

/// A still scene: clock ticks do not redraw the artwork and changes of layout
/// only move the summit with the board's existing geometry preferences.
private struct SummitMistSceneDrawing: View, Equatable {
    let size: CGSize
    let scheme: ColorScheme
    let layout: SummitMistSceneLayout?

    var body: some View {
        ZStack {
            SurroundTheme.summitMist.pageBackground
            Image(decorative: "SummitMistChasm", bundle: SummitMist.bundle)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .clipped()
                .colorMultiply(scheme == .dark ? Color(themeHex: 0x8196A5) : .white)
            if let layout {
                SummitMistPlayingSurface(scheme: scheme)
                    .frame(width: layout.board.width, height: layout.board.height)
                    .position(x: layout.board.midX, y: layout.board.midY)
                SummitMistContactShadow(layout: layout)
                // Preserve the generated moss and chipped limestone silhouette
                // over the board instead of dissolving the board over the rock.
                Canvas { context, _ in
                    SummitMistRimArt.draw(in: &context, layout: layout)
                }
                    .colorMultiply(scheme == .dark ? Color(themeHex: 0x9AA9B4) : .white)
            }
            if #unavailable(iOS 26.0, macCatalyst 26.0) {
                // Earlier toolbars put their symbols directly over the scene.
                VStack(spacing: 0) {
                    LinearGradient(colors: [SurroundTheme.summitMist.pageBackground,
                                            SurroundTheme.summitMist.pageBackground.opacity(0.88), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: min(96, size.height * 0.23))
                    Spacer(minLength: 0)
                    LinearGradient(colors: [.clear, SurroundTheme.summitMist.pageBackground.opacity(0.88),
                                            SurroundTheme.summitMist.pageBackground],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: min(84, size.height * 0.2))
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// The scene owns the face and its contact with the mountain. BoardView still
/// draws the live grid, stones and hit targets above this recessed surface.
private struct SummitMistPlayingSurface: View {
    let scheme: ColorScheme

    var body: some View {
        let appearance = SummitMist.board(for: scheme)
        GeometryReader { geometry in
            appearance.boardColor
                .overlay {
                    if let texture = appearance.boardTexture {
                        Image(uiImage: texture.image)
                            .resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                            .colorMultiply(texture.tint)
                    }
                }
        }
    }
}

/// Nine-slice the clear aperture once, rather than stretching a tree when a
/// rectangular Go board changes the mountain's proportions.
private enum SummitMistRimArt {
    struct Patch {
        let column: Int
        let row: Int
        let image: Image
    }

    static func draw(in context: inout GraphicsContext, layout: SummitMistSceneLayout) {
        let aperture = layout.rockAperture
        let xs = [layout.rim.minX, aperture.minX, aperture.maxX, layout.rim.maxX]
        let ys = [layout.rim.minY, aperture.minY, aperture.maxY, layout.rim.maxY]
        for patch in patches {
            context.draw(patch.image,
                         in: CGRect(x: xs[patch.column], y: ys[patch.row],
                                    width: xs[patch.column + 1] - xs[patch.column],
                                    height: ys[patch.row + 1] - ys[patch.row]))
        }
    }

    static let patches: [Patch] = {
        guard let source = UIImage(named: "SummitMistSummitRim", in: SummitMist.bundle,
                                   compatibleWith: nil)?.cgImage else { return [] }
        let aperture = SummitMistSceneLayout.aperture
        let xs = [0, Int((aperture.minX * CGFloat(source.width)).rounded()),
                  Int((aperture.maxX * CGFloat(source.width)).rounded()), source.width]
        let ys = [0, Int((aperture.minY * CGFloat(source.height)).rounded()),
                  Int((aperture.maxY * CGFloat(source.height)).rounded()), source.height]
        return (0..<3).flatMap { row in
            (0..<3).compactMap { column -> Patch? in
                guard row != 1 || column != 1,
                      let image = source.cropping(to: CGRect(x: xs[column], y: ys[row],
                          width: xs[column + 1] - xs[column], height: ys[row + 1] - ys[row])) else { return nil }
                return Patch(column: column, row: row, image: Image(decorative: image, scale: 1))
            }
        }
    }()
}

/// A shallow mineral plaque, cut inside the control's existing footprint.
/// The tiny eased corners keep the chamfer from looking like a sharp metal frame.
struct SummitMistControlShape: InsettableShape {
    let cornerRadius: CGFloat
    var compact = false
    private(set) var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard bounds.width > 0, bounds.height > 0 else { return Path() }
        let cut = max(0, min(cornerRadius * (compact ? 0.55 : 0.7),
                             min(rect.width, rect.height) * 0.2) - insetAmount * (2 - sqrt(2)))
        let corners = [
            CGPoint(x: bounds.minX + cut, y: bounds.minY),
            CGPoint(x: bounds.maxX - cut, y: bounds.minY),
            CGPoint(x: bounds.maxX, y: bounds.minY + cut),
            CGPoint(x: bounds.maxX, y: bounds.maxY - cut),
            CGPoint(x: bounds.maxX - cut, y: bounds.maxY),
            CGPoint(x: bounds.minX + cut, y: bounds.maxY),
            CGPoint(x: bounds.minX, y: bounds.maxY - cut),
            CGPoint(x: bounds.minX, y: bounds.minY + cut)
        ]
        let ease: CGFloat = compact ? 1.5 : 2.5
        func tangent(from corner: CGPoint, toward next: CGPoint) -> CGPoint {
            let dx = next.x - corner.x, dy = next.y - corner.y
            let fraction = min(0.3, ease / max(1, hypot(dx, dy)))
            return CGPoint(x: corner.x + dx * fraction, y: corner.y + dy * fraction)
        }
        return Path { path in
            for index in corners.indices {
                let corner = corners[index]
                let start = tangent(from: corner, toward: corners[(index + 7) % 8])
                if index == 0 { path.move(to: start) } else { path.addLine(to: start) }
                path.addQuadCurve(to: tangent(from: corner, toward: corners[(index + 1) % 8]),
                                  control: corner)
            }
            path.closeSubpath()
        }
    }

    func inset(by amount: CGFloat) -> Self {
        var result = self
        result.insetAmount += amount
        return result
    }
}

/// Basalt and quartzite carry the same dark/light identity as the playing
/// stones. All relief faces inward, leaving the layout and hit target unchanged.
struct SummitMistControlSurface: View {
    let color: StoneColor
    let cornerRadius: CGFloat
    var compact = false
    var running = false
    var isWarning = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.gameDetailSlotVisible) private var visible

    var body: some View {
        SummitMistControlMaterial(color: color, cornerRadius: cornerRadius, compact: compact,
                                  scheme: scheme, reduceTransparency: reduceTransparency, contrast: contrast,
                                  running: running, isWarning: isWarning)
            .anchorPreference(key: GameDetailForegroundAnchorsKey.self, value: .bounds) {
                GameDetailForegroundAnchors(shells: visible ? [.init(bounds: $0, cornerRadius: cornerRadius)] : [])
            }
    }
}

/// Explicit appearance inputs let native rendering tests exercise the same
/// material used by the environment-reading control wrapper.
struct SummitMistControlMaterial: View {
    let color: StoneColor
    let cornerRadius: CGFloat
    var compact = false
    let scheme: ColorScheme
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    var running = false
    var isWarning = false

    private var shape: SummitMistControlShape {
        SummitMistControlShape(cornerRadius: cornerRadius, compact: compact)
    }
    private var bevelWidth: CGFloat { compact ? 0.75 : 2 }
    // Preserve the complete mineral image, with enough solid pigment beneath
    // its brightest basalt flecks and darkest quartz veins for status/name ink.
    private var textureOpacity: Double { color == .black ? 0.85 : (scheme == .dark ? 0.7 : 0.52) }
    private var plain: Bool { reduceTransparency || contrast == .increased }
    private var runningInk: Color {
        if contrast == .increased { return SurroundTheme.summitMist.clockForeground(color, scheme: scheme) }
        if isWarning { return SurroundTheme.summitMist.clockSuddenDeathAccent(color, scheme: scheme) }
        return color == .black ? Color(themeHex: 0xA7BA87) : Color(themeHex: 0x617847)
    }

    var body: some View {
        let theme = SurroundTheme.summitMist
        GeometryReader { geometry in
            ZStack {
                shape.fill(theme.clockSolidSurface(color))
                if !plain {
                    if let mineral = SummitMistControlTextures.face(color) {
                        // Map the whole mineral face to the plaque. Aspect-fill
                        // crops away the edge veins on wide clocks and tall chips.
                        mineral.resizable(resizingMode: .stretch)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .opacity(textureOpacity)
                    }
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(color == .black ? 0.34 : 0.68),
                                                                .white.opacity(0.08), .black.opacity(0.26)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing),
                                       lineWidth: bevelWidth)
                        .blur(radius: compact ? 0.15 : 0.35)
                    // Tight contact shading stays inside the silhouette rather
                    // than casting a large glow over the mountain or other UI.
                    shape.strokeBorder(LinearGradient(colors: [.clear, .black.opacity(0.35)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
                } else {
                    shape.strokeBorder(theme.clockForeground(color, scheme: scheme).opacity(0.6),
                                       lineWidth: contrast == .increased ? 2 : 1)
                }
                if running {
                    shape.strokeBorder(runningInk, lineWidth: contrast == .increased ? 2 : 1)
                }
            }
            .clipShape(shape)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private enum SummitMistControlTextures {
    static let black = face(named: "SummitMistControlBlack")
    static let white = face(named: "SummitMistControlWhite")

    static func face(_ color: StoneColor) -> Image? { color == .black ? black : white }

    private static func face(named name: String) -> Image? {
        UIImage(named: name, in: SummitMist.bundle, compatibleWith: nil)
            .map { Image(uiImage: $0) }
    }
}
