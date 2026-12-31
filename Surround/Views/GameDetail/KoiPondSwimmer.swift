import SwiftUI

enum KoiPondSwimmer {
    private static let maximumReach: CGFloat = 0.115

    private static func tailOffset(at t: CGFloat, reach: CGFloat, phase: Double, turn: CGFloat) -> CGFloat {
        let stroke = reach * (1.6 - 0.6 * t) * sin(phase - 4.8 * t)
        return t * t * (turn + stroke)
    }

    /// A short, tapered crest on the side the fin swept toward. The light
    /// spreads away from the tip, with a faint trough on its trailing edge.
    static func drawTailRipples(in context: GraphicsContext, route: KoiPondSwimRoute, at elapsed: TimeInterval) {
        route.forEachTailRipple(at: elapsed) { push, age in
            let length = push.length
            guard route.visibleWater.insetBy(dx: -length, dy: -length).contains(push.center) else { return }
            let sweep = tailOffset(at: 1, reach: maximumReach * push.tailAmplitude, phase: push.beat, turn: push.bend)
            var water = context
            water.clip(to: Path(route.visibleWater))
            water.translateBy(x: push.center.x, y: push.center.y)
            water.rotate(by: .radians(push.heading + .pi / 2))
            water.scaleBy(x: length, y: length)
            water.translateBy(x: route.spine + sweep, y: 0.49)
            if sweep < push.bend { water.scaleBy(x: -1, y: 1) }

            let radius = 0.025 + 0.23 * age
            let start = CGPoint(x: -radius * 0.42, y: radius * 0.75)
            let end = CGPoint(x: radius, y: -radius * 0.55)
            var crest = Path()
            crest.move(to: start)
            crest.addQuadCurve(to: end, control: CGPoint(x: radius * 0.92, y: radius * 0.86))
            // Smooth attack followed by a longer decay through the glide.
            water.opacity *= (push.tailAmplitude - 0.6) / 0.4 * 6.75 * age * (1 - age) * (1 - age)
            func reflection(_ color: Color) -> GraphicsContext.Shading {
                .linearGradient(Gradient(colors: [.clear, color, .clear]), startPoint: start, endPoint: end)
            }
            water.stroke(crest, with: reflection(Color(themeHex: 0xD1FFF7).opacity(0.055)), lineWidth: 0.038)
            water.stroke(crest, with: reflection(Color.white.opacity(0.14)), lineWidth: 0.012)
            water.translateBy(x: 0.012, y: 0.014)
            water.stroke(crest, with: reflection(Color(themeHex: 0x082934).opacity(0.13)), lineWidth: 0.016)
        }
    }

    /// The pond is behind the native controls, boards and shoreline. Their
    /// painted shapes determine which parts of a passing fish remain visible.
    static func draw(in context: GraphicsContext, route: KoiPondSwimRoute, at elapsed: TimeInterval,
                     glass: [CGRect] = [], silhouette: Color = .clear) {
        guard route.isPresent(at: elapsed) else { return }
        let pose = route.pose(at: elapsed)
        guard route.visibleWater.insetBy(dx: -pose.length, dy: -pose.length).contains(pose.center) else { return }

        var water = context
        water.clip(to: Path(route.visibleWater))
        func paint(in layer: GraphicsContext, tint: Color? = nil) {
            draw(in: layer, asset: route.assetName, center: pose.center, length: pose.length,
                 heading: pose.heading, tailPhase: pose.beat, amplitude: pose.tailAmplitude,
                 bend: pose.bend, opacity: route.opacity, tint: tint)
        }
        // A route can cross any pane. Clip the *same* stroke on both sides
        // of the cut, so the nose can lose its markings before the tail.
        let extent = route.bounds(for: pose).insetBy(dx: -1, dy: -1)
        var panes = Path()
        for face in glass where face.intersects(extent) {
            if face.contains(extent) {
                paint(in: water, tint: silhouette)
                return
            }
            panes.addRect(face)
        }
        if !panes.isEmpty {
            var deep = water
            deep.clip(to: panes)
            paint(in: deep, tint: silhouette)
            water.clip(to: panes, options: .inverse)
        }
        paint(in: water)
    }

    /// Heading is in canvas radians (right = 0, down = π/2). Bend is the
    /// signed steering displacement at the tip, as a fraction of body length.
    static func draw(in context: GraphicsContext, asset: String, center: CGPoint,
                     length: CGFloat, heading: Double, tailPhase: Double,
                     amplitude: CGFloat = 1, bend: CGFloat = 0, opacity: Double = 1, tint: Color? = nil) {
        guard length > 0, opacity > 0 else { return }
        var image = context.resolve(Image(decorative: asset + "Swim", bundle: KoiPond.bundle))
        if let tint { image.shading = .color(tint) }
        guard image.size.height > 0, image.size.width > 0 else { return }
        // Each neutral portrait shares a centered 180 × 255 canvas, with 250
        // source pixels per body length. Its photographed head points straight up.
        let photo = CGRect(x: -0.36, y: -0.51, width: 0.72, height: 1.02)
        var water = context
        water.opacity *= min(1, opacity)
        water.translateBy(x: center.x, y: center.y)
        water.rotate(by: .radians(heading + .pi / 2))
        water.scaleBy(x: length, y: length)

        let reach = maximumReach * min(max(amplitude, 0), 1)
        let turn = min(max(bend, -0.16), 0.16)
        if reach == 0 && turn == 0 {
            water.draw(image, in: photo)
            return
        }

        let halfWidth = photo.width / 2 + abs(turn) + reach + 0.01
        water.clip(to: Path(CGRect(x: -halfWidth, y: -0.51, width: 2 * halfWidth, height: 1.02)))
        water.drawLayer { layer in
            // Rotated clip rectangles can cover the same edge pixel. Copying the
            // shared texture into this transparent layer keeps its original alpha
            // at the join. The complete fish is composited onto the water once.
            func band(from top: CGFloat, to bottom: CGFloat, offset: CGFloat, next: CGFloat) {
                var strip = layer
                strip.blendMode = .copy
                strip.clip(to: Path(CGRect(x: -halfWidth, y: top, width: 2 * halfWidth, height: bottom - top)),
                           style: FillStyle(antialiased: false))
                let shear = (next - offset) / (bottom - top)
                strip.concatenate(CGAffineTransform(a: 1, b: 0, c: shear, d: 1,
                                                    tx: offset - shear * top, ty: 0))
                strip.draw(image, in: photo)
            }

            // The wave travels from the shoulder through the trunk to the
            // tail. Starting with zero slope keeps the rigid head continuous.
            let shoulder: CGFloat = -0.20
            band(from: -0.51, to: shoulder, offset: 0, next: 0)
            var y = shoulder
            var offset: CGFloat = 0
            let segments = 14
            for index in 1...segments {
                let t = CGFloat(index) / CGFloat(segments)
                let nextY = shoulder + 0.71 * t
                let next = tailOffset(at: t, reach: reach, phase: tailPhase, turn: turn)
                band(from: y, to: nextY, offset: offset, next: next)
                y = nextY
                offset = next
            }
        }
    }
}
