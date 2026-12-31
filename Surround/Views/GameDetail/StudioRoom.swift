import SwiftUI

/// Let two windows and quick appearance changes reuse the same artwork.
/// Either entry can be evicted under pressure. On backgrounding, release
/// the unused appearance even when the system has plenty of memory.
final class StudioMaterial<Value> {
    private final class Entry {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private let cache = NSCache<NSNumber, Entry>()
    private let lock = NSLock()

    func value(dark: Bool, render: () -> Value) -> Value {
        let key = NSNumber(value: dark)
        if let entry = cache.object(forKey: key) { return entry.value }
        lock.lock()
        defer { lock.unlock() }
        if let entry = cache.object(forKey: key) { return entry.value }
        let value = render()
        cache.setObject(Entry(value), forKey: key)
        return value
    }

    func discard(dark: Bool) {
        cache.removeObject(forKey: NSNumber(value: dark))
    }
}

/// One room seen through differently sized windows. The board and the two
/// plants keep their own layout when a panel opens or the window resizes.
struct StudioRoom: View {
    let scheme: ColorScheme
    @Environment(\.scenePhase) private var scenePhase

    /// A domestic six-mat floor. The short ends of A and B meet without
    /// cloth. Each mat supplies its own pair of long edges, including along
    /// the perimeter and both sides of the A–D, B–D and D–F joins.
    enum Plan {
        static let size = CGSize(width: 1448, height: 1086)
        static let unit: CGFloat = 328
        static let floor = CGRect(x: 68, y: 80, width: 4 * unit, height: 3 * unit)
        static let binding: CGFloat = 10
        static let mats: [CGRect] = {
            func mat(_ x: CGFloat, _ y: CGFloat, upright: Bool = false) -> CGRect {
                CGRect(x: floor.minX + x * unit, y: floor.minY + y * unit,
                       width: upright ? unit : 2 * unit, height: upright ? 2 * unit : unit)
            }
            // A A B B
            // C D D E
            // C F F E
            return [mat(0, 0), mat(2, 0), mat(0, 1, upright: true),
                    mat(1, 1), mat(3, 1, upright: true), mat(1, 2)]
        }()

        static func scale(in viewport: CGSize) -> CGFloat {
            max(viewport.width / size.width, viewport.height / size.height)
        }
    }

    var body: some View {
        Self.prepare()
        let dark = scheme == .dark
        let (screen, daylight) = Self.lighting.value(dark: dark) {
            (Self.makeScreen(dark: dark), dark ? nil : Self.makeDaylight())
        }
        return Canvas(opaque: true) { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let scale = Plan.scale(in: size)
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            context.scaleBy(x: scale, y: scale)
            let room = Room(dark: scheme == .dark)
            room.mats(in: &context, daylight: daylight)
            room.frame(in: &context)
            room.light(in: &context)
            if let screen {
                context.draw(screen, in: CGRect(origin: .zero, size: Self.screenSize))
            } else {
                room.screen(in: context)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Self.discardUnused(keeping: scheme)
            }
        }
    }

    @MainActor
    static func discardUnused(keeping scheme: ColorScheme) {
        let discardDark = scheme == .light
        lighting.discard(dark: discardDark)
        board.discard(dark: discardDark)
        StudioStones.discard(dark: discardDark)
    }

    private static let board = StudioMaterial<BoardTexture>()

    static func kaya(dark: Bool) -> BoardTexture {
        board.value(dark: dark) { makeKaya(dark: dark) }
    }

    private static func paint(_ size: CGSize, opaque: Bool = false, scale: CGFloat = 1,
                              draw: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = opaque
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }
    }

    // Raking light picks out the rounded ribs of the two upright mats.
    // The crosswise stitches are less prominent on this grain.
    private static let rush = (horizontal: makeRush(upright: false), vertical: makeRush(upright: true))

    // Overlap the room with layout. Drawing both maps simultaneously
    // increases CPU work in Core Graphics, so give the pair one worker.
    // Leave the shadow mask to the room's first draw. Rendering its
    // overlapping shadows alongside the frame can change the mask pixels.
    private static let prepareRoom: Void = {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = rush
        }
    }()

    static func prepare() {
        _ = prepareRoom
    }

    // Both maps carry only brightness. One channel keeps the pair at
    // 1.25× smaller than a single four-channel texture at 1×.
    private static func makeRush(upright: Bool) -> UIImage {
        let area = CGRect(x: 0, y: 0, width: 832, height: 432)
        let scale: CGFloat = 1.25
        let width = Int(area.width * scale), height = Int(area.height * scale)
        if let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                             bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            c.translateBy(x: 0, y: CGFloat(height))
            c.scaleBy(x: scale, y: -scale)
            drawRush(in: c, area: area, upright: upright)
            if let image = c.makeImage() {
                return UIImage(cgImage: image, scale: scale, orientation: .up)
            }
        }
        return paint(area.size, opaque: true, scale: scale) { drawRush(in: $0, area: area, upright: upright) }
    }

    private static func drawRush(in c: CGContext, area: CGRect, upright: Bool) {
        var grain = StudioGrain(seed: upright ? 2459 : 1049)
        c.setFillColor(gray: 0.5, alpha: 1)
        c.fill(area)
        grain.stipple(c, in: area, columns: 13, rows: 11, opacity: 0.14)
        grain.stipple(c, in: area, columns: 270, rows: 16, opacity: 0.12)
        grain.stipple(c, in: area, columns: 29, rows: 237, opacity: 0.14)
        c.setLineCap(.round)
        func strand(_ a: CGPoint, _ b: CGPoint, _ width: CGFloat, _ tone: CGFloat, _ opacity: CGFloat) {
            c.setStrokeColor(gray: tone, alpha: opacity)
            c.setLineWidth(width)
            c.strokeLineSegments(between: [a, b])
        }
        // The rushes cross the short side, sometimes bunching together.
        var x: CGFloat = -2
        while x < area.maxX + 2 {
            let pitch = 1.35 + grain.next() * 1.8
            let lean = 6 * grain.next() - 3
            c.setStrokeColor(gray: grain.next(), alpha: upright ? 0.11 : 0.16)
            c.setLineWidth(pitch * 0.88)
            c.move(to: CGPoint(x: x, y: 0))
            c.addCurve(to: CGPoint(x: x - lean, y: area.maxY),
                       control1: CGPoint(x: x + lean, y: 90),
                       control2: CGPoint(x: x - lean * 1.6, y: 285))
            c.strokePath()
            x += pitch
        }

        // Alternate the light and recessed ribs. Vary the spacing,
        // crest height and drift so the ridges don't form a ruled grid.
        let spacing: CGFloat = upright ? 5.05 : 5.65
        let relief: CGFloat = upright ? 0.835 : 0.705
        var accent: CGFloat = upright ? 0.3 : 0.13
        var y: CGFloat = -8
        while y < area.maxY + 5 {
            let pitch = spacing + (grain.next() - 0.5) * 1.1
            var drift = grain.next() * 1.2
            x = -3
            while x < area.maxX {
                let length = 10 + grain.next() * 32
                let level = y + drift
                drift = 0.78 * drift + (grain.next() - 0.5) * (upright ? 0.91 : 1.2)
                let swell = 0.70 * sin(x * 0.034 + y * 0.008)
                    + 0.46 * sin(x * 0.059 - y * 0.031)
                let density = max(0.06, 1.03 + swell + 0.42 * sin(x * 0.11 + y * 0.016))
                let depth = (0.23 + grain.next() * 1.02) * relief * (1 + accent - 0.17 * swell)
                func row(_ dy: CGFloat, _ width: CGFloat, _ value: CGFloat, _ opacity: CGFloat) {
                    strand(CGPoint(x: x, y: level + dy), CGPoint(x: x + length, y: y + drift + dy),
                           width, value, depth * opacity)
                }
                row(-0.7, 2.7, 0.08, 0.19)
                row(0, 0.93, 0, 0.405)
                row(1.4, 1.61, 1, 0.35)
                row(2.7, 2.15, 0.88, 0.16)
                strand(CGPoint(x: x, y: level), CGPoint(x: x + 1.4, y: level + grain.next()),
                       1.6, 0, 0.14 + grain.next() * 0.29)

                // Stitches show through in close, short runs where the
                // rounded crests are compressed by the warp.
                var u = x
                while u < x + length {
                    let start = level + grain.next() * 0.75
                    let rise = pitch * (0.46 + grain.next() * 0.43)
                    let dx = grain.next() * 0.94 - 0.47
                    let weight = (0.45 + grain.next() * 0.55) * (upright ? 0.108 : 0.205) * density
                    strand(CGPoint(x: u, y: start), CGPoint(x: u + dx, y: start + rise), 0.86, 0, weight)
                    strand(CGPoint(x: u + 1, y: start + 0.3),
                           CGPoint(x: u + 1 + dx, y: start + rise), 0.95, 1, weight * 0.88)
                    u += 2.19 + grain.next() * 1.22
                }
                x += length
            }
            y += pitch
            accent = -accent
        }
        grain.stipple(c, in: area, columns: 798, rows: 307, opacity: upright ? 0.12 : 0.15)
    }

    // A separate, tightly woven selvage turns with the long edges only.
    private static let cloth = paint(CGSize(width: 816, height: 16), opaque: true) { c in
        var grain = StudioGrain(seed: 1123)
        let bounds = CGRect(x: 0, y: 0, width: 816, height: 16)
        c.setFillColor(gray: 0.5, alpha: 1)
        c.fill(bounds)
        grain.stipple(c, in: bounds, columns: 36, rows: 3, opacity: 0.30)
        grain.stipple(c, in: bounds, columns: 806, rows: 14, opacity: 0.31)
        for i in 0..<816 {
            let x = CGFloat(i)
            c.setLineWidth(0.7)
            c.setStrokeColor(gray: i.isMultiple(of: 2) ? 1 : 0, alpha: 0.08 + grain.next() * 0.24)
            c.move(to: CGPoint(x: x, y: 0))
            c.addLine(to: CGPoint(x: x + 3 + grain.next() * 2, y: 16))
            c.strokePath()
        }
    }

    /// Lengthwise grain, with tapered streaks bending around the same knots.
    private static let wood = paint(CGSize(width: 1448, height: 68), opaque: true) { c in
        var grain = StudioGrain()
        let face = CGRect(x: 0, y: 0, width: 1448, height: 68)
        c.setFillColor(gray: 0.5, alpha: 1)
        c.fill(face)
        grain.stipple(c, in: face, columns: 36, rows: 5, opacity: 0.25)
        grain.stipple(c, in: face, columns: 85, rows: 48, opacity: 0.18)
        grain.stipple(c, in: face, columns: 1114, rows: 40, opacity: 0.085)
        for _ in 0..<530 {
            let y = grain.next() * 88 - 10
            let light = grain.next() > 0.46
            c.setStrokeColor(gray: light ? 1 : 0, alpha: 0.035 + grain.next() * 0.23)
            c.setLineWidth(grain.next() < 0.08 ? 2.6 : 0.25 + grain.next() * 0.7)
            let start = grain.next() * 1660 - 250
            let end = start + 16 + grain.next() * 340
            for x in stride(from: start, to: end, by: 5) {
                let wave = sin(x * 0.024 + y * 0.096) + 1.6 * sin(x * 0.015 - y * 0.06)
                let dx = (x - 345) / 44, dy = (y - 27) / 8
                let bend = dy * 15 * exp(-dx * dx - dy * dy)
                let point = CGPoint(x: x, y: y + wave + bend + grain.next() * 1.25)
                if x == start { c.move(to: point) } else { c.addLine(to: point) }
            }
            c.strokePath()
        }
    }

    private static let paper = paint(CGSize(width: 1448, height: 34), opaque: true) { c in
        let sheet = CGRect(x: 0, y: 0, width: 1448, height: 34)
        var grain = StudioGrain(seed: 1277)
        c.setFillColor(gray: 0.5, alpha: 1)
        c.fill(sheet)
        grain.stipple(c, in: sheet, columns: 59, rows: 3, opacity: 0.25)
        grain.stipple(c, in: sheet, columns: 199, rows: 8, opacity: 0.16)
        grain.stipple(c, in: sheet, columns: 528, rows: 23, opacity: 0.16)
        grain.stipple(c, in: sheet, columns: 1448, rows: 34, opacity: 0.096)
    }

    // The two center doors slide in front of the fixed outer panels.
    // The sliding channel continues under the feet of both meeting stiles.
    private enum Track {
        case front, rear

        var ledge: CGFloat { self == .front ? 31.4 : 25.4 }
        var bevel: CGFloat { ledge + 10.4 }
        var foot: CGFloat { self == .front ? 59.5 : 45.5 }
    }

    private static let slidingSpan: ClosedRange<CGFloat> = 302...1145
    private static let meeting: CGFloat = 721.4

    // A post has a footprint on the track and a narrower visible face. Keep
    // the footprint for the long projection as the face turns in perspective.
    private struct Upright {
        enum Kind { case jamb, lattice, stile, meeting }

        let x: CGFloat
        let width: CGFloat
        let top: ClosedRange<CGFloat>
        let base: ClosedRange<CGFloat>
        let side: CGFloat
        var track: Track = .front
        var kind: Kind = .lattice

        var post: Bool { kind != .lattice }
        var height: CGFloat { post ? track.foot : track.ledge + 8.1 }

        // The floor projection follows the existing footprints in the sill,
        // even where a thin lattice piece ends higher on the back rail.
        var projectionY: CGFloat { post ? 59 : 40 }

        // The return is visible on the side facing the center of the room.
        var edge: CGFloat { side > 0 ? top.upperBound : top.lowerBound }
        var corner: CGFloat { side > 0 ? base.upperBound : base.lowerBound }

        // The return ends where the stile joins the lower rail. Only
        // the outer jambs show their full depth down to the sill.
        var sideHeight: CGFloat { kind == .stile ? track.bevel : height }
        var shoulder: CGFloat { sideHeight - (post ? 6.75 : 2.4) }
        var innerCorner: CGFloat {
            edge + (corner - edge) * shoulder / height + side * (post ? 0.61 : 0.74)
        }
    }

    // The back stiles are partly hidden by the moving ones. Their short
    // shadows fall on the rear rail, inside the outer edges of the sliders.
    private static let backStiles = [
        Upright(x: 290, width: 18, top: 264.7...282, base: 282.2...299.2, side: 7.3, track: .rear, kind: .stile),
        Upright(x: 1154, width: 18, top: 1165...1182, base: 1148.4...1165.1, side: -7.3, track: .rear, kind: .stile)
    ]

    // Only these timbers cast long shadows. The two at each overlap
    // share a single silhouette in the projection.
    private static let uprights = [
        Upright(x: 14, width: 29, top: -25.2...0.8, base: 5.5...30.4, side: 9.7, kind: .jamb),
        Upright(x: 176, width: 9, top: 154.8...164.1, base: 171.4...178.5, side: 3, track: .rear),
        Upright(x: 307, width: 21, top: 276.2...296, base: 299.4...316.6, side: 9.9, kind: .stile),
        Upright(x: 434, width: 9, top: 417.8...428.3, base: 429.3...437.9, side: 2.5),
        Upright(x: 571, width: 9, top: 558.3...570.1, base: 565.8...574.7, side: 2.3),
        Upright(x: 724, width: 33, top: 704...739.5, base: 705.1...738.2, side: 0, kind: .meeting),
        Upright(x: 874, width: 9, top: 874.2...884.7, base: 870.4...879.2, side: -2),
        Upright(x: 1013, width: 9, top: 1017.8...1027.4, base: 1007.4...1017.4, side: -3.3),
        Upright(x: 1137, width: 21, top: 1150.5...1170.5, base: 1130.2...1147.8, side: -9.2, kind: .stile),
        Upright(x: 1271, width: 9, top: 1281.8...1293.4, base: 1270.4...1278.6, side: -3.4, track: .rear),
        Upright(x: 1431, width: 29, top: 1438.4...1463.5, base: 1417.2...1440.6, side: -8.7, kind: .jamb)
    ]

    private static let screenTimbers = backStiles + uprights

    // Cache the rails, channel and uprights together. The strip sits in
    // front of the projected light and uses the same room coordinates at
    // every window size. At 1.5x the fine bevels survive an enlarged crop.
    private static let screenSize = CGSize(width: Plan.size.width, height: 68)
    @MainActor private static let lighting = StudioMaterial<(screen: Image?, daylight: Image?)>()

    @MainActor
    private static func makeScreen(dark: Bool) -> Image? {
        let screen = Canvas { context, _ in
            Room(dark: dark).screen(in: context)
        }.frame(width: screenSize.width, height: screenSize.height)
        let renderer = ImageRenderer(content: screen)
        renderer.scale = 1.5
        guard let image = renderer.cgImage else { return nil }
        return Image(decorative: image, scale: renderer.scale)
    }

    // Paint the silhouettes off the left edge so only their shadows land
    // on the paper and rail. The short contact follows each timber's foot.
    private static func contactShadows(in c: CGContext) {
        c.setFillColor(UIColor.black.cgColor)
        let offset = Plan.size.width + 32
        c.translateBy(x: -offset, y: 0)
        for bar in screenTimbers {
            let left = bar.base.lowerBound, right = bar.base.upperBound
            let shape = CGMutablePath()
            let slope = (right + left - bar.top.lowerBound - bar.top.upperBound) / (2 * bar.height)
            shape.move(to: CGPoint(x: bar.top.lowerBound + min(0, bar.side) - 12 * slope, y: -12))
            shape.addLine(to: CGPoint(x: bar.top.upperBound + max(0, bar.side) - 12 * slope, y: -12))
            if bar.side > 0 { shape.addLine(to: CGPoint(x: bar.innerCorner, y: bar.shoulder)) }
            shape.addLine(to: CGPoint(x: right, y: bar.height))
            shape.addLine(to: CGPoint(x: left, y: bar.height))
            if bar.side < 0 { shape.addLine(to: CGPoint(x: bar.innerCorner, y: bar.shoulder)) }
            shape.closeSubpath()
            c.setShadow(offset: CGSize(width: offset + (bar.post ? 2.6 : 1.3), height: 0),
                        blur: bar.post ? 7 : 3, color: UIColor.black.withAlphaComponent(0.48).cgColor)
            c.addPath(shape)
            c.fillPath()
            c.setShadow(offset: CGSize(width: offset, height: 0), blur: bar.post ? 3.5 : 2,
                        color: UIColor.black.withAlphaComponent(bar.post ? 0.37 : 0.24).cgColor)
            c.fill(CGRect(x: left - 1, y: bar.height - 1.75, width: right - left + 3, height: 3.5))
        }
    }

    // Only the broad daylight gradients go into this 256 × 192 layer.
    // Keep the finer weave, binding and projected silhouettes separate.
    @MainActor private static func makeDaylight() -> Image? {
        let layer = Canvas(opaque: true) { c, _ in
            c.translateBy(x: -Plan.floor.minX, y: -Plan.floor.minY)
            Room(dark: false).lightOnRush(in: &c)
        }.frame(width: Plan.floor.width, height: Plan.floor.height)
        let renderer = ImageRenderer(content: layer)
        renderer.scale = 256 / Plan.floor.width
        guard let image = renderer.cgImage else { return nil }
        return Image(decorative: image, scale: renderer.scale)
    }

    private static let projectionSlope: CGFloat = 0.82

    // One half-resolution silhouette for both appearances. Project each bar
    // from its own foot, losing focus as the distance from the paper grows.
    static let projection = paint(CGSize(width: 600, height: 500)) { c in
        // Keep the entire sheared silhouette outside the bitmap. Only its
        // soft shadow belongs on the floor, even at the end of a long bar.
        let offset: CGFloat = 1200
        c.translateBy(x: -offset, y: 0)
        c.setFillColor(UIColor.black.cgColor)
        func soften(_ radius: CGFloat, _ strength: CGFloat) {
            c.setShadow(offset: CGSize(width: offset, height: 0), blur: radius,
                        color: UIColor.black.withAlphaComponent(strength).cgColor)
        }
        c.saveGState()
        c.scaleBy(x: 0.5, y: 0.5)
        // A narrow cone of light spreads each continuous shadow from the
        // same foot. Sum the weighted silhouettes on the transparent mask
        // so there are no joins between sections with different blur radii.
        for ray in -6...6 {
            let shear = projectionSlope + 0.0105 * CGFloat(ray)
            c.saveGState()
            c.setBlendMode(.plusLighter)
            c.concatenate(CGAffineTransform(a: 1, b: 0, c: shear, d: 1, tx: 0, ty: 0))
            // Gaussian weights with a two-sample deviation sum to 0.91.
            soften(2.7, 0.182 * exp(-CGFloat(ray * ray) / 8))
            for bar in uprights where bar.x < 1100 {
                let width = bar.width * (bar.post ? 1.78 : 2.25)
                let x = bar.x - shear * bar.projectionY - width / 2
                c.fill(CGRect(x: x, y: bar.projectionY, width: width, height: 880 - bar.projectionY))
            }
            c.restoreGState()
        }
        c.concatenate(CGAffineTransform(a: 1, b: 0, c: projectionSlope, d: 1, tx: 0, ty: 0))
        for y: CGFloat in [162, 265, 393] {
            soften(2 + y * 0.013, 0.84)
            c.fill(CGRect(x: -420, y: y, width: 1550, height: 16))
        }
        c.restoreGState()
        c.saveGState()
        c.translateBy(x: 6, y: 39)
        c.scaleBy(x: 0.68, y: 0.68)
        func leaf(x: CGFloat, y: CGFloat, radius: CGFloat, angle: CGFloat, onPaper: Bool = false) {
            c.saveGState()
            // Even at the sill the paper diffuses the light. Below one
            // mask pixel Core Graphics leaves the tips almost hard-edged.
            if !onPaper {
                let distance = min(1, max(0, (y - 24) / 200))
                soften(1.05 + 0.30 * distance, 0.91 - 0.075 * distance)
            }
            let spread: CGFloat = onPaper ? 1 : 1.11
            c.translateBy(x: x, y: y)
            c.scaleBy(x: radius, y: radius * 0.67)
            c.rotate(by: angle)
            for i in -3...3 {
                c.saveGState()
                let variation = sin(CGFloat(i) * 3.64 + angle * 7)
                c.rotate(by: CGFloat(i) * 0.66 + variation * 0.06)
                let length = 1.0 - CGFloat(i * i) * 0.066 + variation * 0.063
                let tip = CGPoint(x: variation * 0.073, y: -length)
                c.move(to: .zero)
                c.addCurve(to: tip, control1: CGPoint(x: -0.21 * spread, y: -length * 0.28),
                           control2: CGPoint(x: -0.105 * spread, y: -length * 0.67))
                c.addCurve(to: .zero, control1: CGPoint(x: 0.065 * spread, y: -length * 0.61),
                           control2: CGPoint(x: 0.19 * spread, y: -length * 0.32))
                c.restoreGState()
            }
            c.fillPath()
            c.restoreGState()
        }
        soften(1.17, 0.74)
        c.setLineCap(.round)
        c.setLineWidth(1.77)
        c.move(to: CGPoint(x: 6, y: -4))
        c.addCurve(to: CGPoint(x: 384, y: 221), control1: CGPoint(x: 169, y: 97),
                   control2: CGPoint(x: 223, y: 24))
        c.move(to: CGPoint(x: 182, y: 62))
        c.addLine(to: CGPoint(x: 224, y: 33))
        c.move(to: CGPoint(x: 246, y: 84))
        c.addLine(to: CGPoint(x: 274, y: 132))
        c.move(to: CGPoint(x: 318, y: 142))
        c.addLine(to: CGPoint(x: 361, y: 110))
        c.move(to: CGPoint(x: 84, y: 35))
        c.addQuadCurve(to: CGPoint(x: 108, y: 83), control: CGPoint(x: 104, y: 58))
        c.move(to: CGPoint(x: 172, y: 58))
        c.addLine(to: CGPoint(x: 143, y: 26))
        c.move(to: CGPoint(x: 332, y: 154))
        c.addLine(to: CGPoint(x: 316, y: 182))
        c.strokePath()
        leaf(x: 108, y: 83, radius: 24, angle: 2.43)
        leaf(x: 143, y: 26, radius: 18, angle: -0.33)
        leaf(x: 316, y: 182, radius: 27, angle: 3.91)
        leaf(x: 83, y: 34, radius: 30, angle: 0.68)
        leaf(x: 172, y: 58, radius: 51, angle: 2.55)
        leaf(x: 224, y: 33, radius: 38, angle: 0.33)
        leaf(x: 274, y: 132, radius: 59, angle: 2.02)
        leaf(x: 361, y: 110, radius: 38, angle: 0.84)
        leaf(x: 384, y: 221, radius: 37, angle: 2.7)
        c.restoreGState()

        // The sill reflects the paper. Let that extra light fall away
        // across the wooden lip and the recessed edge of the tatami.
        c.saveGState()
        c.setBlendMode(.destinationOut)
        let reflection = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(),
                                    colorComponents: [0, 0.73, 0, 0.73, 0, 0.56, 0, 0.18, 0, 0],
                                    locations: [0, 0.81, 0.885, 0.95, 1], count: 5)!
        c.drawLinearGradient(reflection, start: CGPoint(x: offset, y: 16),
                             end: CGPoint(x: offset, y: 44), options: [])
        c.restoreGState()

        // Branches behind the paper reach down to the rail. Leave the
        // moon clear in the second pane.
        c.clip(to: CGRect(x: offset, y: 0, width: 600, height: 21))
        soften(1.9, 0.52)
        c.setLineWidth(7.2)
        c.move(to: CGPoint(x: 4, y: -6))
        c.addLine(to: CGPoint(x: 33, y: 26))
        c.move(to: CGPoint(x: 29, y: -6))
        c.addLine(to: CGPoint(x: 54, y: 26))
        c.move(to: CGPoint(x: 52, y: -8))
        c.addLine(to: CGPoint(x: 79, y: 23))
        c.strokePath()
        c.setLineWidth(3.4)
        c.move(to: CGPoint(x: 19, y: -5))
        c.addLine(to: CGPoint(x: 87, y: 22))
        c.move(to: CGPoint(x: 151, y: -4))
        c.addQuadCurve(to: CGPoint(x: 206, y: 15), control: CGPoint(x: 175, y: 9))
        c.strokePath()
        leaf(x: 32, y: 1, radius: 19, angle: 1.05, onPaper: true)
        leaf(x: 62, y: 8, radius: 19, angle: 2.82, onPaper: true)
        leaf(x: 235, y: 6, radius: 24, angle: 0.33, onPaper: true)
    }

    private struct Room {
        let dark: Bool
        let source = CGPoint(x: 216, y: 85)

        func tone(_ sun: UInt32, _ moon: UInt32) -> Color {
            Color(themeHex: dark ? moon : sun)
        }

        func lightOnRush(in c: inout GraphicsContext) {
            // Light falls across the entire floor, uninterrupted at joins.
            c.fill(Path(Plan.floor), with: .radialGradient(
                Gradient(stops: [
                    .init(color: tone(0xFFF5E2, 0x687F9C), location: 0),
                    .init(color: tone(0xEAD9C4, 0x465E79), location: 0.13),
                    .init(color: tone(0xD9C8B1, 0x293B51), location: 0.26),
                    .init(color: tone(0xD1BEA5, 0x141E2C), location: 0.55),
                    .init(color: tone(0xD4C0A7, 0x0C1420), location: 1)
                ]), center: source, startRadius: 4, endRadius: 1370))
            if !dark {
                // Low daylight catches the ridges between the broad shadows,
                // including the light from panes beyond the left jamb.
                var rays = c
                rays.clip(to: Path(Plan.floor))
                rays.concatenate(CGAffineTransform(a: 1, b: 0, c: projectionSlope, d: 1, tx: 0, ty: 0))
                let sun = Color(themeHex: 0xFFF4DD)
                let shade = Color(themeHex: 0x826347)
                let glow = Gradient(colors: [.clear, shade.opacity(0.21), .clear, sun.opacity(0.26),
                                             sun.opacity(0.45), sun.opacity(0.24), .clear])
                let panes: [(CGFloat, CGFloat)] = [(-748, 219), (-532, 185), (-350, 178),
                                                   (-173, 140), (-62, 177), (122, 123)]
                for (x, width) in panes {
                    let beam = CGRect(x: x, y: Plan.floor.minY, width: width, height: Plan.floor.height)
                    rays.fill(Path(beam), with: .linearGradient(glow, startPoint: beam.origin,
                                                              endPoint: CGPoint(x: beam.maxX, y: beam.minY)))
                }
            }
        }

        func mats(in c: inout GraphicsContext, daylight: Image?) {
            if let daylight {
                c.draw(daylight, in: Plan.floor)
            } else {
                lightOnRush(in: &c)
            }
            let seam = tone(0x251910, 0x02050C)
            let horizontal = c.resolve(Image(uiImage: StudioRoom.rush.horizontal))
            let vertical = c.resolve(Image(uiImage: StudioRoom.rush.vertical))
            let cloth = c.resolve(Image(uiImage: StudioRoom.cloth))
            let mat = CGRect(x: 0, y: 0, width: Plan.unit * 2, height: Plan.unit)
            let hem = CGRect(x: 0, y: 0, width: mat.width, height: Plan.binding)
            for (index, rect) in Plan.mats.enumerated() {
                // Use the same local coordinates for the weave, heri and seam.
                let upright = rect.height > rect.width
                let rush = upright ? vertical : horizontal
                var layer = c
                layer.translateBy(x: rect.midX, y: rect.midY)
                if upright { layer.rotate(by: .degrees(90)) }
                if index.isMultiple(of: 2) { layer.scaleBy(x: -1, y: 1) }
                layer.translateBy(x: -mat.midX, y: -mat.midY)
                layer.clip(to: Path(mat))
                var texture = layer
                texture.blendMode = .overlay
                texture.opacity = dark ? 0.49 : 0.61
                let sample = CGRect(x: -CGFloat(13 + index * 67 % 162), y: -CGFloat(6 + index * 43 % 86),
                                    width: rush.size.width + CGFloat(index % 3) * 5,
                                    height: rush.size.height + CGFloat(index % 4) * 3)
                texture.draw(rush, in: sample)
                // Keep a little occlusion between the rows even in the
                // brightest daylight where overlay alone approaches white.
                if !dark {
                    texture.blendMode = .multiply
                    texture.opacity = 0.081
                    texture.draw(rush, in: sample)
                }

                // The two folds catch light on opposite sides of the join.
                // A short shadow falls into the straw at the inner lip.
                for bottom in [false, true] {
                    var edge = layer
                    if bottom {
                        edge.translateBy(x: 0, y: mat.height)
                        edge.scaleBy(x: 1, y: -1)
                    }
                    let lip = CGRect(x: 0, y: hem.height, width: hem.width, height: 5)
                    edge.fill(Path(lip), with: .linearGradient(
                        Gradient(colors: [seam.opacity(bottom ? 0.16 : 0.34), .clear]),
                        startPoint: lip.origin, endPoint: CGPoint(x: 0, y: lip.maxY)))
                    edge.fill(Path(hem), with: .linearGradient(
                        Gradient(stops: [
                            .init(color: seam, location: 0),
                            .init(color: tone(0x897361, 0x0E141E), location: 0.15),
                            .init(color: tone(0xAD9989, 0x202B3D), location: bottom ? 0.74 : 0.38),
                            .init(color: tone(0x988375, 0x1A2534), location: 0.88),
                            .init(color: bottom ? tone(0xC4AF99, 0x27354B) : seam, location: 1)
                        ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: hem.height)))
                    edge.clip(to: Path(hem))
                    edge.blendMode = .overlay
                    edge.opacity = dark ? 0.23 : 0.29
                    edge.draw(cloth, in: CGRect(x: -CGFloat(index * 24 + (bottom ? 18 : 0)), y: -2,
                                                width: cloth.size.width, height: cloth.size.height))
                }
                // Short ends meet directly. The visible crease includes half
                // of each adjoining mat and turns at the rounded corners.
                for x in [mat.minX, mat.maxX] {
                    let inset: CGFloat = x == 0 ? 9 : -9
                    let edge = CGRect(x: min(x, x + inset), y: 0, width: 9, height: mat.height)
                    layer.fill(Path(edge), with: .linearGradient(
                        Gradient(stops: [.init(color: seam, location: 0),
                                         .init(color: seam.opacity(0.78), location: 0.15),
                                         .init(color: seam.opacity(0.15), location: 0.44),
                                         .init(color: .clear, location: 1)]),
                        startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: x + inset, y: 0)))
                }
                let outline = Path(roundedRect: mat.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2)
                layer.stroke(outline, with: .color(seam.opacity(0.62)), lineWidth: 0.88)
            }
            c.fill(Path(Plan.floor), with: .linearGradient(
                Gradient(colors: [.clear, .black.opacity(dark ? 0.38 : 0.068)]),
                startPoint: CGPoint(x: 610, y: 0), endPoint: CGPoint(x: 1250, y: 0)))
        }

        func floorTimber(_ rect: CGRect, upright: Bool = false,
                         offset: CGFloat = 0, in c: GraphicsContext) {
            var board = c
            board.translateBy(x: upright ? rect.maxX : rect.minX, y: rect.minY)
            if upright { board.rotate(by: .degrees(90)) }
            let width = upright ? rect.height : rect.width
            let depth = upright ? rect.width : rect.height
            let face = CGRect(x: 0, y: 0, width: width, height: depth)
            let cut = tone(0x452917, 0x060508)
            let gradient = Gradient(stops: [
                .init(color: cut, location: 0),
                .init(color: tone(0x875533, 0x100F12), location: 0.045),
                .init(color: tone(0xD4A372, 0x1B1B1F), location: 0.12),
                .init(color: tone(0xC4915F, 0x17181C), location: 0.76),
                .init(color: tone(0xDFB183, 0x202026), location: 0.935),
                .init(color: cut, location: 1)
            ])
            board.clip(to: Path(face))
            board.fill(Path(face), with: .linearGradient(gradient, startPoint: .zero,
                                                        endPoint: CGPoint(x: 0, y: depth)))
            let wood = StudioRoom.wood
            let section = CGRect(x: -min(offset, wood.size.width - width), y: -(wood.size.height - depth) / 2,
                                 width: wood.size.width, height: wood.size.height)
            board.blendMode = .softLight
            board.opacity = 0.84
            board.draw(Image(uiImage: wood), in: section)
        }

        // Reflections on the worn wood stretch along the lip of the sill.
        func glint(_ color: Color, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, in c: GraphicsContext) {
            var light = c
            light.translateBy(x: x, y: y)
            light.scaleBy(x: width / 2, y: height / 2)
            light.fill(Path(CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(
                Gradient(colors: [color, color.opacity(0.68), .clear]), center: .zero, startRadius: 0, endRadius: 1))
        }

        func frame(in c: inout GraphicsContext) {
            let floor = Plan.floor
            let bottom = CGRect(x: floor.minX, y: floor.maxY, width: floor.width,
                                height: Plan.size.height - floor.maxY)
            floorTimber(bottom, in: c)
            for x in [CGFloat(0), floor.maxX] {
                let post = CGRect(x: x, y: floor.minY, width: floor.minX, height: Plan.size.height - floor.minY)
                floorTimber(post, upright: true, offset: x == 0 ? 0 : 403, in: c)
            }
            // Recess the rush slightly inside the frame.
            var recess = c
            // The projecting sill covers the top of the recess.
            recess.clip(to: Path(CGRect(x: 0, y: 82.8, width: Plan.size.width, height: floor.height)))
            recess.clip(to: Path(floor))
            recess.stroke(Path(floor), with: .color(.black.opacity(0.13)), lineWidth: 14)
            recess.stroke(Path(floor), with: .color(.black.opacity(0.46)), lineWidth: 5)

            let paper = CGRect(x: 0, y: 0, width: Plan.size.width, height: 34)
            let moon = CGPoint(x: source.x + 28, y: 12)
            c.fill(Path(paper), with: .radialGradient(
                Gradient(stops: [
                    .init(color: tone(0xFFFFF9, 0x7087A6), location: 0),
                    .init(color: tone(0xFBF5ED, 0x41536D), location: 0.18),
                    .init(color: tone(0xE9DDD2, 0x324259), location: 0.48),
                    .init(color: tone(0xDACBBE, 0x202B3F), location: 1)
                ]), center: moon, startRadius: 0, endRadius: 640))
            if dark {
                c.fill(Path(paper), with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(themeHex: 0xDDE8FF).opacity(0.26), location: 0),
                        .init(color: Color(themeHex: 0xCCE3FF).opacity(0.24), location: 0.47),
                        .init(color: Color(themeHex: 0xB9D9FC).opacity(0.08), location: 0.53),
                        .init(color: .clear, location: 1)
                    ]), center: moon, startRadius: 0, endRadius: 52))
            }
            var fibers = c
            fibers.blendMode = .softLight
            fibers.opacity = dark ? 0.44 : 0.55
            fibers.draw(Image(uiImage: StudioRoom.paper), in: paper)
            sill(in: c)
            if !dark {
                glint(Color(themeHex: 0xFFF0D4).opacity(0.27), x: 33, y: 231, width: 66, height: 276, in: c)
            }
        }

        func plank(_ span: ClosedRange<CGFloat>, _ rows: [(CGFloat, UInt32, UInt32)], in c: GraphicsContext) {
            guard let top = rows.first?.0, let bottom = rows.last?.0 else { return }
            let stops = rows.map { y, day, night in
                Gradient.Stop(color: tone(day, night), location: (y - top) / (bottom - top))
            }
            let rect = CGRect(x: span.lowerBound, y: top, width: span.upperBound - span.lowerBound,
                              height: bottom - top)
            c.fill(Path(rect), with: .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: 0, y: top),
                                                    endPoint: CGPoint(x: 0, y: bottom)))
        }

        func woodGrain(_ rect: CGRect, offset: CGFloat, in c: GraphicsContext) {
            var grain = c
            grain.clip(to: Path(rect))
            grain.opacity = dark ? 0.62 : 0.39
            grain.blendMode = .softLight
            let slice = CGRect(origin: CGPoint(x: 0, y: rect.minY - offset), size: StudioRoom.wood.size)
            grain.draw(Image(uiImage: StudioRoom.wood), in: slice)
        }

        func panels(in c: GraphicsContext) {
            let width = Plan.size.width
            let front = Track.front.foot
            // Cut the channel across the sill before seating the two front
            // rails. Outside the doors its rear wall and worn lip are visible.
            plank(0...width, [
                (front - 9.1, 0xA9774C, 0x17171B), (front - 7.9, 0xB78150, 0x20212A),
                (front - 7.3, 0x59341F, 0x070609), (front - 5, 0x50301C, 0x050507),
                (front - 2.4, 0x734321, 0x0E0C11), (front - 1.1, 0x97653C, 0x17181D),
                (front, 0xC58E57, 0x272933), (front + 1.5, 0x986338, 0x131316)
            ], in: c)
            let runner = CGRect(x: 0, y: front - 9, width: width, height: 10)
            woodGrain(runner, offset: 23, in: c)
            let light = tone(0xFFE7BC, 0xA3BCE4)
            glint(light.opacity(0.48), x: 233, y: front, width: 187, height: 2.8, in: c)
            glint(light.opacity(0.24), x: 114, y: front - 8, width: 186, height: 2.6, in: c)
            glint(light.opacity(0.14), x: 1245, y: front, width: 207, height: 2, in: c)

            func rail(_ span: ClosedRange<CGFloat>, on track: Track, offset: CGFloat) {
                let y = track.ledge, foot = track.foot
                let top = CGRect(x: span.lowerBound, y: y, width: span.upperBound - span.lowerBound,
                                 height: track.bevel - y)
                let face = CGRect(x: top.minX, y: top.maxY, width: top.width, height: foot - top.maxY)
                plank(span, [
                    (y, 0x987151, 0x191920), (y + 0.95, 0xB18761, 0x1B1C22),
                    (y + 4.4, 0xBD9064, 0x1A181D), (y + 8.4, 0xB9895F, 0x1B191D),
                    (y + 9.8, 0xCCA171, 0x323440), (y + 11.15, 0x916038, 0x0E0C0F),
                    (y + 13.4, 0x976534, 0x100F13), (foot - 3.5, 0x86502A, 0x0D0C10),
                    (foot - 1.6, 0x70411F, 0x09080C), (foot - 0.4, 0x4A2B17, 0x030305),
                    (foot, 0x482614, 0x040305)
                ], in: c)
                woodGrain(top, offset: offset, in: c)
                woodGrain(face, offset: offset + 19, in: c)
                reflections(on: top, in: c)
                let shade = CGRect(x: top.minX, y: foot - 0.2, width: top.width, height: track == .rear ? 4.8 : 6.7)
                c.fill(Path(shade), with: .linearGradient(
                    Gradient(colors: [.black.opacity(dark ? 0.81 : 0.56), .black.opacity(0.14), .clear]),
                    startPoint: CGPoint(x: 0, y: shade.minY), endPoint: CGPoint(x: 0, y: shade.maxY)))
            }

            // The cuts lie underneath the sloped outer stiles of the two
            // sliding doors. Each rail has its own horizontal grain.
            rail(0...slidingSpan.lowerBound, on: .rear, offset: 6)
            rail(slidingSpan.upperBound...width, on: .rear, offset: 24)
            rail(slidingSpan.lowerBound...meeting, on: .front, offset: 14)
            rail(meeting...slidingSpan.upperBound, on: .front, offset: 30)
        }

        func sill(in c: GraphicsContext) {
            let width = Plan.size.width
            // The lip of the fixed sill projects slightly over the mat.
            plank(0...width, [
                (43, 0x794824, 0x060509), (45, 0x734326, 0x0B0A0E),
                (47, 0x8D5C37, 0x121116), (50.5, 0xAB7747, 0x19181C),
                (57, 0x87522C, 0x0E0D10), (63, 0x935F36, 0x151316), (72, 0xA57749, 0x1B191E),
                (79, 0xA77749, 0x09080A), (80.2, 0xAA794D, 0x09080B),
                (81.2, 0x805832, 0x08070A), (82.2, 0x472B19, 0x030305), (83.3, 0x543625, 0x040406)
            ], in: c)
            woodGrain(CGRect(x: 0, y: 43, width: width, height: 37.6), offset: 16.4, in: c)
            reflections(in: c)

            let falloff = Gradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(dark ? 0.045 : 0), location: 0.31),
                .init(color: .black.opacity(dark ? 0.25 : 0.055), location: 0.89),
                .init(color: .black.opacity(dark ? 0.14 : 0.045), location: 1)
            ])
            c.fill(Path(CGRect(x: 0, y: 43, width: width, height: 40.4)),
                   with: .linearGradient(falloff, startPoint: .zero, endPoint: CGPoint(x: width, y: 0)))
            let shadow = Gradient(colors: [
                .black.opacity(dark ? 0.76 : 0.36), .black.opacity(dark ? 0.72 : 0.18), .clear
            ])
            c.fill(Path(CGRect(x: 0, y: 83, width: width, height: 10)),
                   with: .linearGradient(shadow, startPoint: CGPoint(x: 0, y: 83), endPoint: CGPoint(x: 0, y: 93)))
        }

        // Reflections break at the bevel. The moon lights the paper and
        // the sill immediately below it. Daylight also catches the worn lip.
        func reflections(on panel: CGRect? = nil, in c: GraphicsContext) {
            let warm = tone(0xFFF0D7, 0xA9A4A2)
            var surface = c
            func sheen(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ opacity: Double) {
                glint(warm.opacity(opacity), x: x, y: y, width: width, height: height, in: surface)
            }

            if let panel {
                surface.clip(to: Path(panel))
                surface.translateBy(x: 0, y: panel.minY - Track.front.ledge)
                if dark {
                    sheen(86, 35, 158, 21, 0.30)
                    sheen(244, 37, 153, 35, 0.64)
                    sheen(254, 39, 91, 17, 0.21)
                    sheen(368, 37, 96, 17, 0.19)
                } else {
                    sheen(93, 34, 157, 21, 0.78)
                    sheen(242, 35.6, 216, 28, 0.90)
                    sheen(376, 37, 115, 20, 0.71)
                }
                return
            }

            surface.clip(to: Path(CGRect(x: 0, y: 41.4, width: Plan.size.width, height: dark ? 37.5 : 40)))
            if dark {
                sheen(238, 43.3, 165, 5, 0.045)
                sheen(247, 63, 151, 12, 0.11)
                sheen(88, 67, 175, 33, 0.055)
                sheen(254, 74, 142, 33, 0.31)
                sheen(258, 77, 164, 11, 0.30)
                sheen(155, 78, 60, 9, 0.19)
            } else {
                sheen(228, 43.2, 141, 7, 0.19)
                sheen(123, 62, 181, 14, 0.25)
                sheen(257, 63, 135, 13, 0.69)
                sheen(264, 62.1, 132, 3.8, 0.55)
                sheen(109, 68, 192, 40, 0.24)
                sheen(395, 62, 119, 26, 0.13)
                sheen(266, 76.6, 143, 14, 0.56)
                sheen(265, 80, 131, 4.8, 0.56)
                sheen(157, 78, 70, 9, 0.69)
                sheen(68, 78.7, 138, 2.6, 0.20)
                sheen(345, 80.6, 136, 3.4, 0.37)
                sheen(404, 80, 26, 2.2, 0.33)
                sheen(568, 80, 202, 2.75, 0.24)
                sheen(957, 80, 312, 3.4, 0.19)
                sheen(1164, 79.3, 47, 2, 0.29)
            }
        }

        func light(in c: inout GraphicsContext) {
            let patch = CGRect(x: 0, y: 0, width: 1200, height: 1000)
            var shadow = c.resolve(Image(uiImage: StudioRoom.projection).renderingMode(.template))
            shadow.shading = .radialGradient(
                Gradient(colors: [tone(0x5E5148, 0x081731).opacity(dark ? 0.79 : 0.45),
                                  tone(0x66584B, 0x081632).opacity(dark ? 0.52 : 0.35), .clear]),
                center: source, startRadius: 90, endRadius: 827)
            var shade = c
            shade.blendMode = .multiply
            shade.draw(shadow, in: patch)
        }

        func screen(in c: GraphicsContext) {
            panels(in: c)
            let contacts = StudioRoom.paint(screenSize, draw: StudioRoom.contactShadows)
            c.draw(Image(uiImage: contacts), in: CGRect(origin: .zero, size: screenSize))
            for bar in screenTimbers {
                if bar.kind == .meeting {
                    // The two doors share a track but each has its own grain
                    // and its own bevel at the meeting edge.
                    let gap = CGRect(x: meeting - 1, y: 0, width: 2, height: bar.height)
                    c.fill(Path(gap), with: .color(tone(0x946135, 0x0E0C0E)))
                    face(of: bar, top: bar.top.lowerBound...meeting, base: bar.base.lowerBound...meeting, in: c)
                    face(of: bar, top: meeting...bar.top.upperBound, base: meeting...bar.base.upperBound, in: c)
                    c.fill(Path(gap), with: .color(tone(0x411F0B, 0x040305).opacity(dark ? 0.92 : 0.64)))
                } else {
                    side(of: bar, in: c)
                    face(of: bar, top: bar.top, base: bar.base, in: c)
                }
            }
        }

        // Shade across the timber, perpendicular to its lean. This keeps the
        // highlight the same distance from a sloping edge all the way down.
        func across(_ line: Gradient, from start: CGFloat, to end: CGFloat, slope: CGFloat) -> GraphicsContext.Shading {
            let dx = (end - start) / (1 + slope * slope)
            return .linearGradient(line, startPoint: CGPoint(x: start, y: 0),
                                   endPoint: CGPoint(x: start + dx, y: -slope * dx))
        }

        func side(of bar: Upright, in c: GraphicsContext) {
            // Slightly underlap the front face so adjacent antialiased
            // paths cannot leave a line of bright paper along the corner.
            let overlap: CGFloat = bar.side > 0 ? 0.8 : -0.8
            let outer = bar.edge + bar.side
            let slope = (bar.corner - bar.edge) / bar.height
            let face = Path { path in
                path.move(to: CGPoint(x: bar.edge - overlap, y: 0))
                path.addLine(to: CGPoint(x: outer, y: 0))
                path.addLine(to: CGPoint(x: bar.innerCorner, y: bar.shoulder))
                path.addLine(to: CGPoint(x: bar.edge + slope * bar.sideHeight - overlap, y: bar.sideHeight))
                path.closeSubpath()
            }
            let cut = tone(0x623D1D, 0x040305)
            let wood = Gradient(stops: [
                .init(color: cut, location: 0),
                .init(color: tone(0x995F30, 0x0F0D10), location: 0.43),
                .init(color: tone(0xB48351, 0x171519), location: 0.73),
                .init(color: cut, location: 1)
            ])
            c.fill(face, with: across(wood, from: bar.edge, to: outer, slope: slope))
            if bar.post {
                var light = c
                light.clip(to: face)
                glint(tone(0xF9D89E, 0x3A3026).opacity(0.30), x: bar.corner - 15 * slope,
                      y: 33, width: 16, height: 29, in: light)
                glint(tone(0x482407, 0x020204).opacity(0.62), x: bar.innerCorner, y: bar.shoulder,
                      width: 10, height: 17, in: light)
            }
        }

        func face(of bar: Upright, top: ClosedRange<CGFloat>, base: ClosedRange<CGFloat>, in c: GraphicsContext) {
            let slope = (base.lowerBound + base.upperBound - top.lowerBound - top.upperBound) / (2 * bar.height)
            let front = Path { path in
                path.move(to: CGPoint(x: top.lowerBound, y: 0))
                path.addLine(to: CGPoint(x: top.upperBound, y: 0))
                path.addLine(to: CGPoint(x: base.upperBound, y: bar.height))
                path.addLine(to: CGPoint(x: base.lowerBound, y: bar.height))
                path.closeSubpath()
            }
            let colors: Gradient
            if bar.kind == .meeting {
                let left = top.lowerBound == bar.top.lowerBound
                colors = Gradient(stops: [
                    .init(color: tone(left ? 0x76512C : 0x68421E, 0x0E0D10), location: 0),
                    .init(color: tone(left ? 0xB17741 : 0xDBA874, left ? 0x202027 : 0x42414C), location: 0.095),
                    .init(color: tone(left ? 0xB47D49 : 0xA16A36, left ? 0x262630 : 0x1B1A20), location: 0.19),
                    .init(color: tone(left ? 0xAA7542 : 0x966437, left ? 0x191920 : 0x17171C), location: 0.77),
                    .init(color: tone(left ? 0xCA935D : 0x956435, left ? 0x35353F : 0x17161B), location: 0.90),
                    .init(color: tone(left ? 0x58361B : 0x51321A, 0x09080A), location: 1)
                ])
            } else {
                let cut = tone(0x623D1D, 0x040305)
                let stile = bar.kind == .stile
                colors = Gradient(stops: [
                    .init(color: cut, location: 0),
                    .init(color: tone(0xB2814C, stile ? 0x302E34 : 0x171518), location: bar.post ? 0.043 : 0.11),
                    .init(color: tone(bar.side > 0 ? 0xB47D49 : 0xAA7240, stile ? 0x1B1B21 : 0x111013), location: 0.17),
                    .init(color: tone(bar.side > 0 ? 0xA56B38 : 0x956132, stile ? 0x17171C : 0x111114), location: 0.70),
                    .init(color: tone(0x81522C, 0x0D0C0F), location: 0.95),
                    .init(color: cut, location: 1)
                ])
            }
            c.fill(front, with: across(colors, from: top.lowerBound, to: top.upperBound, slope: slope))

            var grain = c
            grain.clip(to: front)
            grain.concatenate(CGAffineTransform(a: 1, b: 0, c: slope, d: 1, tx: top.lowerBound, ty: 0))
            grain.rotate(by: .degrees(90))
            grain.blendMode = .softLight
            grain.opacity = bar.kind == .meeting ? 0.32 : 0.65
            let origin = CGPoint(x: -top.upperBound * 0.9, y: -40)
            grain.draw(Image(uiImage: StudioRoom.wood), in: CGRect(origin: origin, size: StudioRoom.wood.size))

            if bar.kind == .stile && bar.track == .rear {
                // The forward stile shields the last few millimeters of
                // the stationary one from the light coming into the room.
                let shadow = Gradient(colors: [.black.opacity(0.07), .black.opacity(0.16), .black.opacity(0.81)])
                let start = bar.side > 0 ? top.lowerBound : top.upperBound
                c.fill(front, with: across(shadow, from: start, to: start + (bar.side > 0 ? 12 : -12), slope: slope))
            }

            // Both the face and return catch a little of the reflected light.
            if bar.kind != .meeting {
                var light = c
                light.clip(to: front)
                let bevel = Path { path in
                    path.move(to: CGPoint(x: top.lowerBound + 0.8, y: 0))
                    path.addLine(to: CGPoint(x: base.lowerBound + 0.8, y: bar.height))
                }
                let highlight = tone(0xF4CD93, bar.post ? 0x5C5557 : 0x413631)
                light.stroke(bevel, with: .color(highlight.opacity(bar.side < 0 ? 0.46 : 0.30)),
                             lineWidth: bar.post ? 0.9 : 0.57)
                if !dark && bar.post {
                    glint(Color(themeHex: 0xFFF1CE).opacity(0.22), x: base.lowerBound + 1, y: bar.height - 2,
                          width: 4, height: 5, in: light)
                }
                glint(tone(0xF9D39E, 0x18161A).opacity(bar.side > 0 ? 0.20 : 0.09),
                      x: top.lowerBound + slope * 35 + 7.5, y: 35, width: 24, height: 26, in: light)
            }
            let shade = Gradient(colors: [.clear, .black.opacity(0.05), .black.opacity(0.30)])
            c.fill(front, with: .linearGradient(shade, startPoint: CGPoint(x: 0, y: bar.height - 4.7),
                                                endPoint: CGPoint(x: 0, y: bar.height)))
            let contact = CGRect(x: base.lowerBound, y: bar.height - 0.25,
                                 width: base.upperBound - base.lowerBound, height: 1)
            c.fill(Path(contact), with: .color(tone(0x411F0B, 0x040305).opacity(bar.post ? 0.56 : 0.47)))
        }
    }
}

private extension StudioRoom {
    static func makeKaya(dark: Bool) -> BoardTexture {
        let side: CGFloat = 1024
        let image = paint(CGSize(width: side, height: side), opaque: true) { c in
            func wash(_ colors: [UInt32]) {
                let ramp = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                      colors: colors.map { UIColor(Color(themeHex: $0)).cgColor } as CFArray,
                                      locations: [0, 0.24, 0.58, 1])!
                c.drawLinearGradient(ramp, start: .zero, end: CGPoint(x: side, y: side), options: [])
            }
            wash(dark ? [0x706A66, 0x6C6050, 0x695A45, 0x685944]
                      : [0xEBC37E, 0xE5B971, 0xD8A963, 0xCEA35E])

            // Give neighboring rings the same wandering contour. Shorter
            // fibers interrupt each ring at different points along its length.
            var random = StudioGrain()
            let shadow = UIColor(Color(themeHex: dark ? 0x332619 : 0x62320E))
            let glint = UIColor(Color(themeHex: 0xFFF3CA))
            let surface = CGRect(x: 0, y: 0, width: side, height: side)
            random.stipple(c, in: surface, columns: 142, rows: 14, opacity: dark ? 0.021 : 0.075)
            random.stipple(c, in: surface, columns: 446, rows: 92, opacity: dark ? 0.033 : 0.078)
            func fiber(_ x: CGFloat, width: CGFloat, alpha: CGFloat, pale: Bool,
                       start: CGFloat = -24, length: CGFloat = 1072) {
                let opacity = alpha * (dark ? (pale ? 0.37 : 0.85) : 1)
                c.setFillColor((pale ? glint : shadow).withAlphaComponent(opacity).cgColor)
                let steps = max(3, Int(length / 14))
                var back = [CGPoint]()
                back.reserveCapacity(steps + 1)
                for i in 0...steps {
                    let y = start + length * CGFloat(i) / CGFloat(steps)
                    let drift = 14 * sin(x * 0.009 + y * 0.003)
                    let wave = 4 * sin(x * 0.027 - y * 0.0055) + 0.8 * sin(x * 0.064 + y * 0.018)
                    let center = x + drift + wave + (random.next() - 0.5) * 0.95
                    let taper = min(CGFloat(min(i, steps - i)) * 0.73, 1)
                    let radius = width * taper * 0.5
                    let p = CGPoint(x: center - radius, y: y)
                    if i == 0 { c.move(to: p) } else { c.addLine(to: p) }
                    back.append(CGPoint(x: center + radius, y: y))
                }
                for point in back.reversed() { c.addLine(to: point) }
                c.fillPath()
            }

            // Broad amber and straw-colored bands beneath the latewood.
            var x: CGFloat = -40
            while x < side + 40 {
                let span = 12 + random.next() * 32
                let pale = random.next() > 0.5
                let alpha = (0.010 + random.next() * 0.021) * (pale ? 1.7 : 1)
                for scale: CGFloat in [1.25, 0.82, 0.36] {
                    fiber(x, width: span * scale, alpha: alpha, pale: pale)
                }
                x += span * 0.75
            }

            x = -24
            while x < side + 24 {
                let spacing = 3.4 + random.next() * 7.6
                let strength = 0.25 + 0.75 * random.next()
                fiber(x, width: 1.5 + spacing * 0.21, alpha: 0.045 * strength, pale: false)
                fiber(x, width: 0.55 + random.next(), alpha: 0.116 * strength, pale: false)
                fiber(x - 1.4, width: 1.1, alpha: 0.084 * strength, pale: true)
                for _ in 0..<22 {
                    let offset = random.next() * spacing
                    let pale = random.next() > 0.52
                    let opacity: CGFloat = pale ? 0.255 : 0.167
                    fiber(x + offset, width: 0.4 + random.next() * 1.3,
                          alpha: opacity * random.next(), pale: pale,
                          start: random.next() * (side + 120) - 120, length: 9 + random.next() * 174)
                }
                x += spacing
            }

            // Short pores break up the continuous streaks, even at phone
            // scale. The seed and all strand positions match across modes.
            random.stipple(c, in: surface, columns: 824, rows: 407, opacity: dark ? 0.032 : 0.062)
            random.stipple(c, in: surface, columns: 980, rows: 918, opacity: dark ? 0.011 : 0.021)
            // Bound the grain against charcoal grid lines in both modes.
            // Pale night coordinates also need a ceiling on the near corner.
            c.setBlendMode(.lighten)
            wash(dark ? [0x665F57, 0x695B49, 0x685B47, 0x685B46]
                      : [0xCCA46B, 0xC69F65, 0xC59D61, 0xB48B54])
            if dark {
                c.setBlendMode(.darken)
                wash([0x737071, 0x806E5C, 0x7C6C56, 0x77634D])
            }
        }
        return BoardTexture(image: image, mapping: .board, brightensCoordinateMargins: !dark)
    }
}

/// Deterministic grain for the room, kaya and slate. Each material starts
/// from the same seed in both appearances so its texture stays in place.
struct StudioGrain {
    var seed: UInt32 = 1049

    mutating func next() -> CGFloat {
        seed = seed &* 1664525 &+ 1013904223
        return CGFloat(seed >> 8) / 16777216
    }

    // Interpolate a field of independent values at the scale of the
    // material. A narrow, tall sample follows a fiber along the grain.
    mutating func stipple(_ c: CGContext, in rect: CGRect, columns: Int, rows: Int, opacity: CGFloat) {
        var samples = Data(count: rows * columns)
        samples.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) in
            for i in pixels.indices {
                seed = seed &* 1664525 &+ 1013904223
                pixels[i] = UInt8(seed >> 24)
            }
        }
        guard let provider = CGDataProvider(data: samples as CFData),
              let field = CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: columns, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { return }
        c.saveGState()
        c.setBlendMode(.overlay)
        c.setAlpha(opacity)
        c.interpolationQuality = .high
        c.draw(field, in: rect)
        c.restoreGState()
    }
}
