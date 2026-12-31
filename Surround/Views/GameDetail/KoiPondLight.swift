import Accelerate
import SwiftUI

/// The surface slope is the sum of travelling waves. Split sin(space - time)
/// into two spatial maps per speed, so a frame needs only six scalar weights.
/// The maps are shared across windows, sizes and appearances.
enum KoiPondLight {
    /// Home, previews and the first frame of a game share one surface.
    static let still = reflection(at: 0)

    private static let side = 224
    private static let count = side * side
    private static let bands: [(sine: [Float], cosine: [Float])] = {
        // Frequencies across and down the square pond, slope and initial phase.
        let waves: [[(Float, Float, Float, Float)]] = [
            [(-2.3, 8.2, 0.44, 0.3), (3.7, 10.6, 0.32, 2.1), (-10.1, -7.3, 0.27, 0.34)],
            [(-4.8, 16.3, 0.48, 4.3), (-8.3, 18.4, 0.35, 1.7), (1.2, 23.7, 0.36, 3.2),
             (-13.2, -19.1, 0.22, -1.36), (-19.3, 28.9, 0.18, 4.9)],
            [(-6.8, 26.5, 0.34, 0.7), (-9.4, 37.2, 0.21, 5.3), (17.8, 34.1, 0.15, 1.5),
             (-2.1, 45.6, 0.17, 2.3)]
        ]
        let step = 2 * Float.pi / Float(side)
        let row = vDSP.ramp(withInitialValue: step / 2, increment: step, count: side)
        let x = Array(repeating: row, count: side).flatMap { $0 }
        let y = row.flatMap { Array(repeating: $0, count: side) }
        var s = [Float](repeating: 0, count: count)
        var c = s
        return waves.map { group in
            var sine = [Float](repeating: 0, count: count)
            var cosine = sine
            for (across, down, amplitude, phase) in group {
                let angles = vDSP.add(vDSP.multiply(across, x), vDSP.add(phase, vDSP.multiply(down, y)))
                vForce.sincos(angles, sinResult: &s, cosResult: &c)
                vDSP.add(multiplication: (s, amplitude), sine, result: &sine)
                vDSP.add(multiplication: (c, amplitude), cosine, result: &cosine)
            }
            return (sine, cosine)
        }
    }()

    static func phase(at elapsed: TimeInterval) -> Double {
        elapsed.truncatingRemainder(dividingBy: 16) * (.pi / 8)
    }

    /// Only slopes facing the sky catch light. Rasterize one low-resolution
    /// alpha plane for this instant, independent of the size of the display.
    static func reflection(at elapsed: TimeInterval) -> CGImage? {
        let phase = Float(phase(at: elapsed))
        guard let mask = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                   bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let pixels = mask.data else { return nil }
        // Keep one local work buffer for the entire pass. The rasterizer owns
        // its output and never shares mutable storage between simultaneous games.
        let n = vDSP_Length(count)
        withUnsafeTemporaryAllocation(of: Float.self, capacity: count) { buffer in
            let slope = buffer.baseAddress!
            vDSP_vclr(slope, 1, n)
            for (index, band) in bands.enumerated() {
                let angle = Float(index + 1) * phase
                var a = cos(angle), b = -sin(angle)
                vDSP_vsma(band.sine, 1, &a, slope, 1, slope, 1, n)
                vDSP_vsma(band.cosine, 1, &b, slope, 1, slope, 1, n)
            }
            var low: Float = 0, high: Float = 1.9, gain: Float = 70
            vDSP_vclip(slope, 1, &low, &high, slope, 1, n)
            vDSP_vsq(slope, 1, slope, 1, n)
            vDSP_vsmul(slope, 1, &gain, slope, 1, n)
            vDSP_vfixu8(slope, 1, pixels.assumingMemoryBound(to: UInt8.self), 1, n)
        }
        return mask.makeImage()
    }
}

/// A reflected crescent beside the lilies. The opening layout picks a patch
/// of water and the game keeps its frame in window coordinates.
struct KoiPondMoon {
    let frame: CGRect
}

extension KoiPondMoon {
    init?(in viewport: CGRect, avoiding obstacles: [CGRect]) {
        let short = min(viewport.width, viewport.height)
        guard short > 0, short.isFinite else { return nil }
        let landscape = viewport.width > viewport.height
        let target = CGPoint(x: viewport.minX + (landscape ? short * 0.41 : viewport.width * 0.54),
                             y: viewport.minY + short * (landscape ? 0.18 : 0.21))
        let size = min(106, short * 0.145)
        var openings = [viewport.insetBy(dx: 6, dy: 6)]
        for obstacle in obstacles where !obstacle.isEmpty {
            openings = openings.flatMap { $0.subtractingPondObstacle(obstacle.insetBy(dx: -4, dy: -4)) }
        }
        var best: CGRect?
        var score = -CGFloat.infinity
        for gap in openings {
            let side = min(size, gap.width, gap.height)
            // The picker composes the entire pond in a 128-point swatch.
            guard side >= max(12, size * 0.42) else { continue }
            let x = min(max(target.x - side / 2, gap.minX), gap.maxX - side)
            let y = min(max(target.y - side / 2, gap.minY), gap.maxY - side)
            let distance = hypot(x + side / 2 - target.x, y + side / 2 - target.y)
            let value = side - distance * 0.30
            if value > score {
                score = value
                best = CGRect(x: x, y: y, width: side, height: side)
            }
        }
        guard let best, score > 0 else { return nil }
        frame = best
    }

    /// Intersect two offset discs a row at a time. The same small waves that
    /// break the tips into slivers scatter their light across the surrounding water.
    func draw(in context: GraphicsContext, at elapsed: TimeInterval, excluding faces: [CGRect] = []) {
        let phase = KoiPondLight.phase(at: elapsed)
        let radius = frame.width * 0.41
        var light = context
        light.opacity *= 0.78
        for face in faces { light.clip(to: Path(face), options: .inverse) }
        light.translateBy(x: frame.midX + radius * 0.13, y: frame.midY - radius * 0.10)
        let bloom = radius * 2.5
        light.fill(Path(CGRect(x: -bloom, y: -bloom, width: 2 * bloom, height: 2 * bloom)),
                   with: .radialGradient(Gradient(colors: [Color(themeHex: 0x77CCFF).opacity(0.36), .clear]),
                                         center: .zero, startRadius: 0, endRadius: bloom))
        var shine = Path(), ice = Path(), haze = Path()
        let dy = radius / 48
        for row in -80...80 {
            let y = Double(row) / 48
            let wave = sin(y * 22 - 2 * phase) + 0.65 * sin(y * 47 + 3 * phase)
            let chop = sin(y * 119 - 4 * phase) + 0.6 * sin(y * 183 + phase)
            let u = y + 0.019 * wave
            let shift = radius * (0.063 * wave + 0.043 * chop)
            let left = -sqrt(max(0, 1 - u * u))
            let cut = abs(u + 0.27) < 1 ? 0.42 - sqrt(1 - (u + 0.27) * (u + 0.27)) : 1
            let right = min(-left, cut)
            let mid = (left + right) * radius * 0.5 + shift
            let width = (right - left) * radius
            let level = CGFloat(row) * dy
            if width > 0 {
                let span = width * (1 + 0.12 * chop)
                let strip = CGRect(x: mid - span / 2, y: level, width: span, height: dy * 1.2)
                ice.addRect(strip)
                shine.addRect(strip.insetBy(dx: 0, dy: dy * min(0.6, max(0, -0.45 * chop))))
                haze.addEllipse(in: strip.insetBy(dx: -radius * (0.27 + 0.13 * wave), dy: -dy))
            }
            if chop > 0 {
                let span = radius * 0.27 * chop * (1 - abs(y) * 0.49)
                let x = radius * (sin(64 * y + phase) * 0.93 - 0.22)
                haze.addEllipse(in: CGRect(x: x - span, y: level, width: span * 2, height: dy * 1.6))
            }
        }
        light.fill(haze, with: .color(Color(themeHex: 0xA9E6FF).opacity(0.26)))
        light.fill(ice, with: .color(Color(themeHex: 0xC7ECFF).opacity(0.45)))
        light.fill(shine, with: .color(Color(themeHex: 0xEBFAFF).opacity(0.68)))
    }
}

/// The still center of the reflected moon, in the same global space as the
/// game controls. The ripples stay in the pond's timeline.
struct KoiPondMoonlight: Equatable {
    let center: CGPoint
    let reach: CGFloat

    func intensity(atDistance distance: CGFloat) -> Double {
        let t = max(0, 1 - distance / reach)
        return t * t * (3 - 2 * t)
    }

    func local(to frame: CGRect) -> Self? {
        guard !frame.isEmpty, reach > 0,
              frame.insetBy(dx: -reach, dy: -reach).contains(center) else { return nil }
        return Self(center: CGPoint(x: center.x - frame.minX, y: center.y - frame.minY), reach: reach)
    }

    /// The photograph supplies the reflection. Cool the moon-facing half
    /// gradually, with the strongest tint at the rim and none at the center.
    func drawStoneTint(in context: GraphicsContext, rect: CGRect, color: StoneColor) {
        let dx = center.x - rect.midX, dy = center.y - rect.midY
        let distance = hypot(dx, dy)
        let radius = rect.width / 2
        guard distance < reach, distance > 0, radius > 0 else { return }
        // Fade through zero if a moving board carries the stone across the moon.
        let gain = intensity(atDistance: distance) * min(1, distance / radius)
        let tint = Color(themeHex: color == .black ? 0x93CFFF : 0xB6E0FF)
        let rim = CGPoint(x: rect.midX + dx * radius / distance, y: rect.midY + dy * radius / distance)
        context.fill(Path(ellipseIn: rect), with: .linearGradient(
            Gradient(colors: [tint.opacity(0), tint.opacity(0.09 * gain)]),
            startPoint: CGPoint(x: rect.midX, y: rect.midY), endPoint: rim))
    }
}

struct KoiPondMoonlightKey: PreferenceKey {
    static let defaultValue: KoiPondMoonlight? = nil

    static func reduce(value: inout KoiPondMoonlight?, nextValue: () -> KoiPondMoonlight?) {
        value = nextValue() ?? value
    }
}

extension EnvironmentValues {
    @Entry var koiPondMoonlight: KoiPondMoonlight? = nil
}

/// Sample the same light on each material. The broader wash stays behind
/// the ink and the brightest part is confined to the polished edge.
struct KoiPondSheen<Surface: InsettableShape>: View {
    let shape: Surface
    var boardRim: CGFloat?
    @Environment(\.koiPondMoonlight) private var moonlight

    var body: some View {
        if let moonlight {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                if let light = moonlight.local(to: frame) {
                    let center = UnitPoint(x: light.center.x / frame.width, y: light.center.y / frame.height)
                    let silver = Color(themeHex: 0xABE3FF)
                    let tint = boardRim == nil ? 0.055 : 0.12
                    shape.fill(RadialGradient(colors: [silver.opacity(tint), silver.opacity(tint * 0.65), .clear],
                                              center: center, startRadius: 0, endRadius: light.reach))
                    // A narrow reflection catches only the edge facing the source.
                    let nearest = CGPoint(x: min(frame.width, max(0, light.center.x)),
                                          y: min(frame.height, max(0, light.center.y)))
                    let gain = light.intensity(atDistance: hypot(nearest.x - light.center.x, nearest.y - light.center.y))
                    let focus = UnitPoint(x: nearest.x / frame.width, y: nearest.y / frame.height)
                    let span = boardRim == nil ? min(108, max(32, min(frame.width, frame.height) * 1.2)) : light.reach * 0.40
                    // Mask the gradient with a solid stroke. A gradient stroke
                    // allocated a board-sized bitmap even for this thin rim.
                    RadialGradient(colors: [
                        Color(themeHex: 0xEDFBFF).opacity(gain), silver.opacity(gain * 0.54), .clear
                    ], center: focus, startRadius: 0, endRadius: span)
                    .mask(shape.strokeBorder(.white, lineWidth: boardRim ?? 1.25))
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
