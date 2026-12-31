import UIKit

/// Cache the faces at material resolution. The board supplies cast shadows,
/// phone-size shoulder shading and marks independently of the artwork.
enum StudioStones {
    private static let material = StudioMaterial<StoneImages>()
    static var day: StoneImages { material.value(dark: false) { faces(moonlit: false) } }
    static var night: StoneImages { material.value(dark: true) { faces(moonlit: true) } }

    static func discard(dark: Bool) {
        material.discard(dark: dark)
    }

    private static func faces(moonlit: Bool) -> StoneImages {
        func variants(_ color: StoneColor) -> [UIImage] {
            (0..<4).map { face(color, variant: $0, moonlit: moonlit, pixels: 256) }
        }
        return StoneImages(black: variants(.black), white: variants(.white),
                           largeArtwork: .init { color, variant in
                               face(color, variant: variant, moonlit: moonlit, pixels: 384)
                           })
    }

    private static func face(_ color: StoneColor, variant: Int, moonlit: Bool, pixels: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: pixels, height: pixels), format: format)
        return renderer.image { output in
            let context = output.cgContext
            let half = pixels / 2
            // Work in stone radii. A single silhouette after all the layers
            // keeps the same antialiased edge at either resolution.
            context.translateBy(x: half, y: half)
            context.scaleBy(x: half * 0.94, y: half * 0.94)
            light(context, shell: color == .white, moonlit: moonlit)
            context.saveGState()
            if color == .white {
                growthLines(context, variant: variant)
            } else {
                slateGrain(context, variant: variant, moonlit: moonlit)
            }
            context.restoreGState()
            context.setBlendMode(.clear)
            context.addRect(CGRect(x: -2, y: -2, width: 4, height: 4))
            context.addEllipse(in: CGRect(x: -1, y: -1, width: 2, height: 2))
            context.fillPath(using: .evenOdd)
        }
    }

    private static func light(_ context: CGContext, shell: Bool, moonlit: Bool) {
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
        }
        func radial(from center: CGPoint, radius: CGFloat, _ colors: [CGColor], _ stops: [CGFloat]) {
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      colors: colors as CFArray, locations: stops)!
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                       endCenter: center, endRadius: radius, options: .drawsAfterEndLocation)
        }
        if shell {
            // Broad diffuse light across the ivory, turning more quickly
            // into shade toward the lower right. Keep the center clear.
            radial(from: CGPoint(x: -0.94, y: -0.97), radius: 2.35, moonlit
                   ? [color(192, 198, 207), color(185, 191, 199), color(177, 180, 186),
                      color(165, 167, 171), color(154, 155, 159), color(133, 132, 136), color(117, 115, 120)]
                   : [color(255, 254, 251), color(251, 247, 241), color(238, 233, 228),
                      color(224, 220, 216), color(207, 203, 199), color(180, 176, 171), color(153, 145, 140)],
                   [0.14, 0.34, 0.57, 0.70, 0.80, 0.91, 1])
        } else {
            // Daylight wraps across the slate, perpendicular to the line
            // from the window. Keep the peak and lower rim in place.
            let highlight = CGPoint(x: -0.46, y: -0.49)
            context.saveGState()
            if !moonlit {
                context.translateBy(x: highlight.x, y: highlight.y)
                context.rotate(by: -.pi / 4)
                context.scaleBy(x: 1.145, y: 0.987)
                context.rotate(by: .pi / 4)
                context.translateBy(x: -highlight.x, y: -highlight.y)
            }
            radial(from: highlight, radius: 1.7, moonlit
                   ? [color(72, 82, 99), color(56, 65, 82), color(30, 39, 54),
                      color(19, 26, 39), color(13, 19, 29), color(8, 13, 20)]
                   : [color(135, 137, 138), color(118, 120, 122), color(60, 63, 64),
                      color(41, 45, 45), color(23, 25, 24), color(20, 20, 18)],
                   [0, 0.11, 0.27, 0.47, 0.78, 0.97])
            context.restoreGState()
        }
        // Tighten the lower shoulder. Moonlight grazes the opposite lip
        // in a narrow crescent, without drawing a halo around the stone.
        radial(from: CGPoint(x: -0.06, y: -0.06), radius: 1.085,
               [color(31, 23, 16, 0), color(31, 23, 16, shell ? 0.08 : 0.26)], [0.84, 1])
        if moonlit {
            let reflection: CGFloat = shell ? 0.22 : 0.67
            radial(from: CGPoint(x: 0.22, y: 0.22), radius: 1.31,
                   [color(174, 201, 233, 0), color(174, 201, 233, reflection * 0.14),
                    color(174, 201, 233, reflection * 0.61), color(174, 201, 233, reflection)],
                   [0.76, 0.83, 0.925, 1])
        }
    }

    private static func growthLines(_ context: CGContext, variant: Int) {
        var grain = StudioGrain(seed: UInt32(variant + 1) * 7919)
        // Only the shell turns. The upper-left light is fixed in the room.
        context.rotate(by: [0, 23, -18, 70][variant] * .pi / 180)
        var y: CGFloat = -1.08
        while y < 1.05 {
            let bow = 0.064 - y * 0.039 + grain.next() * 0.036
            let width = 0.008 + grain.next() * 0.024
            let strength = 0.11 + grain.next() * 0.15
            func band(_ weight: CGFloat, _ alpha: CGFloat) {
                let reach: CGFloat = 1.1
                let rise = bow * reach * reach
                context.setStrokeColor(CGColor(srgbRed: 0.37, green: 0.29, blue: 0.23, alpha: alpha))
                context.setLineWidth(weight)
                context.move(to: CGPoint(x: -reach, y: y + rise))
                context.addQuadCurve(to: CGPoint(x: reach, y: y + rise),
                                     control: CGPoint(x: 0, y: y - rise))
                context.strokePath()
            }
            // Two curves follow the band's parabola and meet at both tips.
            // Each control point contributes half its offset at the midpoint,
            // so the deposit reaches its full thickness there.
            func deposit(_ offset: CGFloat, _ weight: CGFloat, _ alpha: CGFloat,
                         start: CGFloat, end: CGFloat) {
                let base = y + offset
                let a = CGPoint(x: start, y: base + bow * start * start)
                let b = CGPoint(x: end, y: base + bow * end * end)
                let mid = (start + end) / 2
                let control = base + bow * start * end
                context.setFillColor(CGColor(srgbRed: 0.37, green: 0.29, blue: 0.23, alpha: alpha))
                context.move(to: a)
                context.addQuadCurve(to: b, control: CGPoint(x: mid, y: control + weight))
                context.addQuadCurve(to: a, control: CGPoint(x: mid, y: control - weight))
                context.fillPath()
            }
            // Narrow deposits cluster along a shared curve. Let some
            // bands resolve as a single thread at phone scale.
            band(width * 1.7, strength * 0.22)
            band(width, strength * 0.68)
            var offset = width * 0.5
            let direction: CGFloat = grain.next() < 0.5 ? -1 : 1
            let count = 1 + Int(grain.next() * 3)
            for _ in 0..<count {
                offset += 0.012 + grain.next() * 0.017
                deposit(direction * offset, 0.005 + grain.next() * 0.007, 0.07 + grain.next() * 0.10,
                        start: -1.1 + grain.next() * 0.59, end: 1.1 - grain.next() * 0.59)
            }
            for _ in 0..<9 {
                let start = grain.next() * 2.3 - 1.3
                deposit((grain.next() - 0.5) * width, width * 0.55, strength * 0.42,
                        start: start, end: start + 0.04 + grain.next() * 0.37)
            }
            y += 0.084 + grain.next() * 0.18
        }
    }

    private static func slateGrain(_ context: CGContext, variant: Int, moonlit: Bool) {
        var grain = StudioGrain(seed: UInt32(variant + 1) * 5393)
        let face = CGRect(x: -1, y: -1, width: 2, height: 2)
        // The coarser mineral variation survives downsampling. Keep the
        // finer grain faint across the reflection from the window.
        let layers: [(Int, CGFloat)] = moonlit
            ? [(10, 0.052), (36, 0.033), (83, 0.021)]
            : [(10, 0.067), (36, 0.039), (83, 0.020)]
        for (side, opacity) in layers {
            grain.stipple(context, in: face, columns: side, rows: side, opacity: opacity)
        }
    }
}
