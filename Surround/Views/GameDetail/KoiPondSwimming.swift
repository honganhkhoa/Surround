import CoreGraphics
import Foundation

struct KoiPondSwimPose: Equatable {
    let center: CGPoint
    let length: CGFloat
    /// Clockwise in the scene's coordinates. Zero points right.
    let heading: Double
    let beat: Double
    let tailAmplitude: CGFloat
    let bend: CGFloat
}

private struct SwimRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var bits = state
        bits = (bits ^ (bits >> 30)) &* 0xBF58476D1CE4E5B9
        bits = (bits ^ (bits >> 27)) &* 0x94D049BB133111EB
        return bits ^ (bits >> 31)
    }

    mutating func unit() -> Double {
        Double(next() >> 11) / 9_007_199_254_740_992
    }
}

/// Conservative cross-sections of the three portraits in their neutral glide pose.
/// Each interval is in body lengths, from the head at -0.5 to the tail at +0.5.
private struct SwimOutline {
    let asset: String
    /// Registration of the straight spine in the neutral swimming portrait.
    let spine: CGFloat
    let sections: [CGRect]

    static let kohaku = SwimOutline("KoiPondKohaku", spine: 0.102,
                                   widths: [0.00...0.21, -0.16...0.33, -0.01...0.19, 0.01...0.18])
    static let sanke = SwimOutline("KoiPondSanke", spine: 0.055,
                                  widths: [-0.08...0.19, -0.21...0.36, -0.09...0.19, -0.06...0.15])
    static let gold = SwimOutline("KoiPondGold", spine: 0.055,
                                 widths: [-0.06...0.17, -0.25...0.28, -0.04...0.18, -0.02...0.14])

    private init(_ asset: String, spine: CGFloat, widths: [ClosedRange<CGFloat>]) {
        self.asset = asset
        self.spine = spine
        let rows: [CGFloat] = [-0.51, -0.35, 0.18, 0.36, 0.51]
        sections = widths.enumerated().map { i, x in
            CGRect(x: x.lowerBound, y: rows[i], width: x.upperBound - x.lowerBound, height: rows[i + 1] - rows[i])
        }
    }

    func footprint(center: CGPoint = .zero, heading: CGFloat, length: CGFloat, flex: ClosedRange<CGFloat>) -> CGRect {
        let c = cos(heading), s = sin(heading)
        var result = CGRect.null
        for section in sections {
            // A rigid head and progressively stronger flex aft of the gills,
            // matching the squared displacement in KoiPondSwimmer's strips.
            let t = max(0, (section.maxY + 0.20) / 0.71)
            let left = section.minX + min(0, flex.lowerBound) * t * t
            let right = section.maxX + max(0, flex.upperBound) * t * t
            let halfWidth = (right - left) / 2, midX = (left + right) / 2
            let dx = length * (abs(s) * halfWidth + abs(c) * section.height / 2)
            let dy = length * (abs(c) * halfWidth + abs(s) * section.height / 2)
            let x = center.x - length * (s * midX + c * section.midY)
            let y = center.y + length * (c * midX - s * section.midY)
            result = result.union(CGRect(x: x - dx, y: y - dy, width: 2 * dx, height: 2 * dy))
        }
        return result
    }
}

/// Each resident has its own sequence of strokes, drifts and glides. Integrate
/// speed against the swim clock so seeking or resuming needs no frame history.
private struct SwimGait {
    private enum Pattern: CaseIterable {
        case surge, cruise, drift, flick, doubleKick
    }

    private struct Phase {
        let start, duration, distance, startSpeed, endSpeed: Double
        let period, strength: Double
        let firstBeat: Int
        let strokeDurations: [Double]
    }

    struct Sample {
        let travelTime, beat, amplitude: Double
    }

    private let phases: [Phase]
    private let duration, offset, paceScale: Double
    private let beatCount: Int

    init(submerged: Bool, rhythm: Double, phase: Double, random: inout SwimRandom) {
        let basePeriod = (submerged ? 1.24 : 1.04) + 0.22 * rhythm
        var phases: [Phase] = [], time = 0.0, distance = 0.0, beat = 0
        func move(to speed: Double, period: Double, strokes count: Int = 0, strength: Double = 0) {
            let previous = phases.last?.endSpeed ?? 1
            let strokes = (0..<count).map { _ in period * (0.84 + 0.32 * random.unit()) }
            let span = count == 0 ? period : strokes.reduce(0, +)
            phases.append(Phase(start: time, duration: span, distance: distance,
                                startSpeed: previous, endSpeed: speed, period: period, strength: strength,
                                firstBeat: beat, strokeDurations: strokes))
            distance += span * (previous + speed) / 2
            time += span
            beat += count
        }

        // Every fish tries all five patterns before the next shuffle. Avoid
        // repeating a pattern at a shuffle boundary or when the sequence loops.
        var first: Pattern?, previous: Pattern?
        for round in 0..<4 {
            var patterns = Pattern.allCases.shuffled(using: &random)
            if patterns.first == previous { patterns.swapAt(0, 1) }
            if round == 3, patterns.last == first { patterns.swapAt(patterns.count - 1, patterns.count - 2) }
            first = first ?? patterns.first
            previous = patterns.last
            for pattern in patterns {
                let period = basePeriod * (0.88 + 0.24 * random.unit())
                switch pattern {
                case .surge:
                    move(to: 1.52 + 0.26 * random.unit(), period: period,
                         strokes: 2 + Int(3 * random.unit()), strength: 0.82 + 0.18 * random.unit())
                    move(to: 1, period: 2.0 + 1.8 * random.unit())
                case .cruise:
                    // Shallow, sustained beats hold speed without a burst.
                    move(to: 1, period: period * 1.15, strokes: 3 + Int(3 * random.unit()),
                         strength: 0.38 + 0.16 * random.unit())
                case .drift:
                    // Lose momentum, make one small correction, then ease away.
                    move(to: 0.29, period: 1.6 + random.unit())
                    move(to: 0.29, period: period * 1.55, strokes: 1, strength: 0.24)
                    move(to: 1, period: period, strokes: 2, strength: 0.55)
                case .flick:
                    move(to: 1.64 + 0.20 * random.unit(), period: period * 0.86, strokes: 1, strength: 0.98)
                    move(to: 1, period: 3.8 + 1.6 * random.unit())
                case .doubleKick:
                    move(to: 1.42, period: period, strokes: 1, strength: 0.84)
                    move(to: 1.10, period: 0.48 + 0.32 * random.unit())
                    move(to: 1.66, period: period * 0.90, strokes: 1, strength: 0.96)
                    move(to: 1, period: 2.2 + 1.3 * random.unit())
                }
            }
        }
        self.phases = phases
        duration = time
        paceScale = time / distance
        offset = phase * time
        beatCount = beat
    }

    private func position(at elapsed: TimeInterval) -> (index: Int, local: Double, cycle: Double) {
        let shifted = elapsed + offset, cycle = floor(shifted / duration)
        let local = shifted - cycle * duration
        var low = 0, high = phases.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if local < phases[middle].start { high = middle - 1 } else { low = middle }
        }
        return (low, local, cycle)
    }

    /// A crest can outlast the short pause between two kicks. Look back
    /// through just the phases touched by its lifetime, even across the wrap.
    func forEachTailSweep(at elapsed: TimeInterval, within lifetime: TimeInterval, _ visit: (TimeInterval) -> Void) {
        var (index, local, _) = position(at: elapsed)
        while true {
            let phase = phases[index]
            var age = local - phase.start
            if phase.strength > 0.6 {
                for period in phase.strokeDurations {
                    for sweep in [age - period / 2, age - period] where sweep >= 0 && sweep < lifetime && sweep <= elapsed {
                        visit(sweep)
                    }
                    age -= period
                    if age < 0 { break }
                }
            }
            guard local - phase.start < lifetime, local - phase.start <= elapsed else { return }
            if index == 0 {
                index = phases.count
                local += duration
            }
            index -= 1
        }
    }

    func at(_ elapsed: TimeInterval) -> Sample {
        let (index, local, cycle) = position(at: elapsed)
        let phase = phases[index], time = local - phase.start
        let u = time / phase.duration
        // Integrate smoothstep between adjacent speeds. Normalize the entire
        // cycle once so lingering never changes the route's mean pace.
        let meanSpeed = phase.startSpeed + (phase.endSpeed - phase.startSpeed) * u * u * (1 - 0.5 * u)
        let travelTime = elapsed - local + (phase.distance + time * meanSpeed) * paceScale
        var beat = cycle * Double(beatCount) + Double(phase.firstBeat)
        guard !phase.strokeDurations.isEmpty else {
            return Sample(travelTime: travelTime, beat: 2 * .pi * beat, amplitude: 0)
        }

        var strokeTime = time
        for period in phase.strokeDurations {
            if strokeTime < period {
                let fraction = strokeTime / period
                // Match the phase derivative at neighbouring strokes of different lengths.
                beat += fraction + (period / phase.period - 1) * sin(2 * .pi * fraction) / (2 * .pi)
                break
            }
            beat += 1
            strokeTime -= period
        }
        let ramp = min(1, time / max(0.30, 0.34 * phase.period), (phase.duration - time) / (0.45 * phase.period))
        let amplitude = phase.strength * ramp * ramp * (3 - 2 * ramp)
        return Sample(travelTime: travelTime, beat: 2 * .pi * beat, amplitude: amplitude)
    }
}

private struct Swimmer {
    enum Placement {
        case board(x: CGFloat, y: CGFloat, size: CGFloat, across: Bool)
        case outer(x: CGFloat, above: Bool, size: CGFloat, railY: CGFloat)
    }

    let id: KoiPondSwimRoute.ID
    let outline: SwimOutline
    let placement: Placement
    let submerged: Bool
    let opacity: Double
    let pace, phase, bias, sizeFactor: CGFloat
    let gait: SwimGait
    let clockwise: Bool

    init(_ id: KoiPondSwimRoute.ID, _ outline: SwimOutline, _ placement: Placement,
         opacity: Double, random: inout SwimRandom) {
        self.id = id
        self.outline = outline
        self.placement = placement
        if case .board = placement { submerged = true } else { submerged = false }
        self.opacity = opacity
        pace = submerged ? 0.050 + 0.015 * random.unit() : 0.080 + 0.020 * random.unit()
        phase = random.unit()
        let rhythm = random.unit(), strokePhase = random.unit()
        bias = random.unit() - 0.5
        sizeFactor = 0.94 + 0.10 * random.unit()
        clockwise = random.unit() < 0.5
        var gaitRandom = SwimRandom(state: random.state ^ 0xAEE3A35BA216029F)
        gait = SwimGait(submerged: submerged, rhythm: rhythm, phase: strokePhase, random: &gaitRandom)
    }
}

private struct CourseSample {
    let point: CGPoint
    let heading: CGFloat
    let curvature: CGFloat
}

/// A periodic cubic B-spline. Tabulate arc length once so swimming speed
/// stays even around the bend and across knots with unequal spacing.
private struct SwimCourse {
    let knots: [CGPoint]
    let distances: [CGFloat]
    private static let steps = 16

    init(_ knots: [CGPoint]) {
        self.knots = knots
        var previous = Self.sample(knots, at: 0).point
        var table: [CGFloat] = [0]
        for i in 1...(knots.count * Self.steps) {
            let point = Self.sample(knots, at: CGFloat(i) / CGFloat(Self.steps)).point
            table.append(table[table.count - 1] + hypot(point.x - previous.x, point.y - previous.y))
            previous = point
        }
        distances = table
    }

    private static func sample(_ knots: [CGPoint], at position: CGFloat) -> CourseSample {
        let n = knots.count, index = Int(position), t = position - CGFloat(index)
        let a = knots[(index + n - 1) % n], b = knots[index % n]
        let c = knots[(index + 1) % n], d = knots[(index + 2) % n]
        func axis(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
            let p = (a + 4 * b + c) / 6, q = (c - a) / 2
            let r = (a - 2 * b + c) / 2, s = (-a + 3 * b - 3 * c + d) / 6
            return (p + t * (q + t * (r + t * s)), q + t * (2 * r + 3 * t * s), 2 * r + 6 * t * s)
        }
        let x = axis(a.x, b.x, c.x, d.x), y = axis(a.y, b.y, c.y, d.y)
        let v = hypot(x.1, y.1)
        return CourseSample(point: CGPoint(x: x.0, y: y.0), heading: atan2(y.1, x.1),
                            curvature: (x.1 * y.2 - y.1 * x.2) / max(0.000001, v * v * v))
    }

    func at(distance: CGFloat) -> CourseSample {
        var low = 0, high = distances.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if distances[middle] <= distance { low = middle } else { high = middle }
        }
        let fraction = (distance - distances[low]) / (distances[high] - distances[low])
        return Self.sample(knots, at: (CGFloat(low) + fraction) / CGFloat(Self.steps))
    }
}

/// A moving fish may finish its current passage before the next layout takes
/// effect. A leg is a value snapshot, so repeated resizes never form a chain.
private struct SwimLeg {
    let course: SwimCourse
    let length, speed: CGFloat
    var initialLap: CGFloat
    var initialTime: TimeInterval
    var tangent: CourseSample?

    var duration: TimeInterval { course.distances.last! / speed }

    func lap(at time: TimeInterval) -> CGFloat {
        let turns = initialLap + (time - initialTime) / duration
        return turns - floor(turns)
    }

    func sample(at time: TimeInterval) -> CourseSample {
        guard let tangent else { return course.at(distance: lap(at: time) * course.distances.last!) }
        let distance = speed * (time - initialTime)
        return CourseSample(point: CGPoint(x: tangent.point.x + distance * cos(tangent.heading),
                                           y: tangent.point.y + distance * sin(tangent.heading)),
                            heading: tangent.heading,
                            curvature: tangent.curvature * max(0, 1 - abs(distance) / (0.5 * length)))
    }

    /// On a tangent, crossing a rectangle padded by one full body length
    /// guarantees that the entire silhouette is outside the physical window.
    func rayExit(at time: TimeInterval, direction: CGFloat, in window: CGRect) -> TimeInterval {
        let here = sample(at: time), padded = window.insetBy(dx: -length - 2, dy: -length - 2)
        let dx = direction * cos(here.heading), dy = direction * sin(here.heading)
        let x = dx == 0 ? .infinity : ((dx > 0 ? padded.maxX : padded.minX) - here.point.x) / dx
        let y = dy == 0 ? .infinity : ((dy > 0 ? padded.maxY : padded.minY) - here.point.y) / dy
        return time + direction * max(0, min(x, y)) / speed
    }

    /// Walk the arc-length table toward an exit, or backward to the entrance
    /// for this fish's selected passage. Refine the crossing so a new fish
    /// starts just outside the window. This runs only when the layout changes.
    func hiddenTime(from time: TimeInterval, direction: CGFloat, in window: CGRect,
                    outline: SwimOutline, clearanceTime: TimeInterval = 0.6) -> TimeInterval? {
        let margin = 2 + speed * clearanceTime
        let edge = window.insetBy(dx: -margin, dy: -margin)
        func hidden(_ sample: CourseSample) -> Bool {
            !outline.footprint(center: sample.point, heading: sample.heading,
                               length: length, flex: -0.29...0.29).intersects(edge)
        }
        let here = sample(at: time)
        if hidden(here) { return time }
        if tangent != nil { return rayExit(at: time, direction: direction, in: window) }
        let distances = course.distances, last = distances.count - 1
        let total = distances[last], start = lap(at: time) * total
        let next = distances.firstIndex { $0 >= start } ?? last
        var index = direction > 0 ? next % last : (next + last - 1) % last
        var inside: CGFloat = 0
        for _ in 0..<last {
            var outside = direction * (distances[index] - start)
            if outside < 0 { outside += total }
            if hidden(course.at(distance: distances[index])) {
                for _ in 0..<7 {
                    let middle = (inside + outside) / 2
                    if hidden(sample(at: time + direction * middle / speed)) { outside = middle }
                    else { inside = middle }
                }
                return time + direction * outside / speed
            }
            inside = outside
            index = (index + (direction > 0 ? 1 : last - 1)) % last
        }
        return nil
    }
}

struct KoiPondSwimRoute: Identifiable {
    /// Identity and compositing depth belong to the individual, including when
    /// two surface koi share the same portrait.
    enum ID: CaseIterable {
        case submergedSanke, submergedGold, submergedKohaku
        case upperKohaku, lowerSanke, surfaceGold, leftKohaku

        var spreadsStartingPosition: Bool {
            self == .submergedKohaku || self == .surfaceGold || self == .leftKohaku
        }
    }

    var id: ID { swimmer.id }
    var spine: CGFloat { swimmer.outline.spine }

    let assetName: String
    let submerged: Bool
    let opacity: Double
    var length: CGFloat { destination.length }
    var speed: CGFloat { destination.speed }
    /// Where the fish is guided through clear water; its journey can extend
    /// beyond this opening and behind real foreground objects.
    let habitat: CGRect
    private(set) var visibleWater: CGRect
    /// One circuit on the intended course at the fish's mean pace.
    var duration: TimeInterval { destination.duration }
    private let swimmer: Swimmer
    private let startingLap: CGFloat
    /// Prefer a clear view and a diagonal heading at the start of a visit.
    let openingScore: CGFloat
    private var destination: SwimLeg
    private var departure: (leg: SwimLeg, ends: TimeInterval)?
    private var approach: (leg: SwimLeg, ends: TimeInterval)?
    private var retires = false

    fileprivate init(_ swimmer: Swimmer, guide: CGRect, window: CGRect, startObstacles: [CGRect],
                     length: CGFloat, knots: [CGPoint], startNear target: CGPoint, startingWater: CGRect? = nil) {
        self.swimmer = swimmer
        assetName = swimmer.outline.asset
        submerged = swimmer.submerged
        opacity = swimmer.opacity
        habitat = guide
        visibleWater = window
        let course = SwimCourse(knots)
        let total = course.distances.last!

        // Choose a visible pose on the actual curve. A resident starts here,
        // while an arriving fish follows the same passage in from the edge.
        let potentialFlex: ClosedRange<CGFloat> = -0.29...0.29
        var bestScore = -CGFloat.infinity, bestLap = swimmer.phase, bestOpening: CGFloat = 0
        for distance in course.distances {
            let sample = course.at(distance: distance)
            guard guide.contains(sample.point) else { continue }
            let body = swimmer.outline.footprint(center: sample.point, heading: sample.heading, length: length,
                                                 flex: potentialFlex)
            let visible = body.intersection(window)
            let covered = startObstacles.reduce(CGFloat(0)) { sum, rect in
                let overlap = visible.intersection(rect)
                return sum + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
            let fraction = max(0, (visible.width * visible.height - covered) / (body.width * body.height))
            let lap = distance / total
            let delta = abs(swimmer.phase - lap)
            let outsideOpening = startingWater.map { !$0.contains(sample.point) } ?? false
            // Favor a diagonal glide where there's room, without sacrificing
            // an unobstructed view for a particular heading.
            let opening = fraction * 2.5 + 0.45 * abs(sin(2 * sample.heading)) - (outsideOpening ? 2 : 0)
            // A clipped tail can rule this entire portrait out of the opening
            // school. Prefer enough space for a full sweep, even on a glide.
            let clearance: CGFloat = window.contains(body) ? 0.45 : 0
            let score = opening + clearance - hypot(sample.point.x - target.x, sample.point.y - target.y) / max(1, length)
                - 0.5 * min(delta, 1 - delta)
            if score > bestScore {
                bestScore = score
                bestLap = lap
                bestOpening = opening
            }
        }
        startingLap = bestLap
        openingScore = bestOpening
        destination = SwimLeg(course: course, length: length, speed: length * swimmer.pace,
                              initialLap: bestLap, initialTime: swimmer.gait.at(0).travelTime)
    }

    mutating func startInOpenWater(at elapsed: TimeInterval) {
        destination.initialLap = startingLap
        destination.initialTime = swimmer.gait.at(elapsed).travelTime
        departure = nil
        approach = nil
        retires = false
    }

    private func leg(at time: TimeInterval) -> SwimLeg {
        if let departure, retires || time < departure.ends { return departure.leg }
        if let approach, time < approach.ends { return approach.leg }
        return destination
    }

    func isPresent(at elapsed: TimeInterval) -> Bool {
        guard retires, let departure else { return true }
        return swimmer.gait.at(elapsed).travelTime < departure.ends
    }

    mutating func enterFromEdge(at elapsed: TimeInterval) {
        beginPassage(at: swimmer.gait.at(elapsed).travelTime)
    }

    private mutating func beginPassage(at time: TimeInterval) {
        departure = nil
        approach = nil
        retires = false
        destination.initialLap = startingLap
        destination.initialTime = time
        if let gate = destination.hiddenTime(from: time, direction: -1, in: visibleWater, outline: swimmer.outline,
                                             clearanceTime: 0.4 + 1.6 * swimmer.phase) {
            destination.initialLap = destination.lap(at: gate)
        } else {
            // If a course is entirely inside this window, approach its chosen
            // point on the incoming tangent before joining the circuit.
            var incoming = destination
            incoming.tangent = incoming.sample(at: time)
            let outside = incoming.rayExit(at: time, direction: -1, in: visibleWater)
            let arrival = time + (time - outside)
            incoming.initialTime = arrival
            destination.initialTime = arrival
            approach = (incoming, arrival)
        }
    }

    private func outgoing(at time: TimeInterval, in window: CGRect) -> (leg: SwimLeg, ends: TimeInterval) {
        var current = leg(at: time)
        if let exit = current.hiddenTime(from: time, direction: 1, in: window, outline: swimmer.outline) {
            return (current, exit)
        }
        // A larger viewport can contain the entire old circuit. Leave on its
        // current tangent at the same speed, easing the remaining tail bend.
        let point = current.sample(at: time)
        current.initialLap = current.lap(at: time)
        current.initialTime = time
        current.tangent = point
        return (current, current.rayExit(at: time, direction: 1, in: window))
    }

    mutating func continueFrom(_ previous: Self, at elapsed: TimeInterval) {
        guard previous.isPresent(at: elapsed) else { enterFromEdge(at: elapsed); return }
        let time = swimmer.gait.at(elapsed).travelTime
        let outgoing = previous.outgoing(at: time, in: visibleWater)
        beginPassage(at: outgoing.ends)
        if outgoing.ends > time { departure = outgoing }
    }

    func departing(in window: CGRect, at elapsed: TimeInterval) -> Self? {
        guard isPresent(at: elapsed) else { return nil }
        let time = swimmer.gait.at(elapsed).travelTime
        let outgoing = outgoing(at: time, in: window)
        guard outgoing.ends > time else { return nil }
        var leaving = self
        leaving.visibleWater = window
        leaving.departure = outgoing
        leaving.retires = true
        return leaving
    }

    func pose(at seconds: TimeInterval) -> KoiPondSwimPose {
        let gait = swimmer.gait.at(seconds), active = leg(at: gait.travelTime)
        let sample = active.sample(at: gait.travelTime)
        let steering = max(-0.10, min(0.10, sample.curvature * active.length * 0.075))
        return KoiPondSwimPose(center: sample.point, length: active.length, heading: sample.heading,
                               beat: gait.beat, tailAmplitude: gait.amplitude, bend: steering * gait.amplitude)
    }

    static let rippleLifetime: TimeInterval = 1.25

    /// Sample the pose at the push, so the ripple stays in that patch of
    /// water even when the koi turns. No per-frame trail or second clock.
    func forEachTailRipple(at elapsed: TimeInterval, _ visit: (KoiPondSwimPose, Double) -> Void) {
        guard !submerged, elapsed > 0, isPresent(at: elapsed) else { return }
        swimmer.gait.forEachTailSweep(at: elapsed, within: Self.rippleLifetime) { age in
            let push = pose(at: elapsed - age)
            if push.tailAmplitude > 0.6 { visit(push, age / Self.rippleLifetime) }
        }
    }

    func bounds(at seconds: TimeInterval) -> CGRect {
        guard isPresent(at: seconds) else { return .null }
        return bounds(for: pose(at: seconds))
    }

    func bounds(for pose: KoiPondSwimPose) -> CGRect {
        let lateralBeat = 0.184 * pose.tailAmplitude
        let flex = (pose.bend - lateralBeat)...(pose.bend + lateralBeat)
        return swimmer.outline.footprint(center: pose.center, heading: pose.heading, length: pose.length, flex: flex)
    }
}

struct KoiPondSwimSchool {
    private let swimmers: [Swimmer]

    var drawingOrder: [KoiPondSwimRoute.ID] {
        KoiPondSwimRoute.ID.allCases
    }

    init(seed: UInt64) {
        var random = SwimRandom(state: seed)
        swimmers = [
            Swimmer(.submergedSanke, .sanke, .board(x: 0.32, y: 0.39, size: 0.30, across: true),
                    opacity: 0.66, random: &random),
            Swimmer(.submergedGold, .gold, .board(x: 0.68, y: 0.66, size: 0.28, across: false),
                    opacity: 0.76, random: &random),
            Swimmer(.upperKohaku, .kohaku, .outer(x: 0.81, above: true, size: 1.0, railY: 0.28),
                    opacity: 0.80, random: &random),
            Swimmer(.lowerSanke, .sanke, .outer(x: 0.19, above: false, size: 0.91, railY: 0.70),
                    opacity: 0.80, random: &random),
            Swimmer(.surfaceGold, .gold, .outer(x: 0.82, above: false, size: 0.82, railY: 0.50),
                    opacity: 0.79, random: &random),
            Swimmer(.submergedKohaku, .kohaku, .board(x: 0.25, y: 0.75, size: 0.24, across: false),
                    opacity: 0.64, random: &random),
            Swimmer(.leftKohaku, .kohaku, .outer(x: 0.18, above: true, size: 0.88, railY: 0.12),
                    opacity: 0.76, random: &random)
        ]
    }

    func routes(in window: CGRect, gameArea: CGRect, board: CGRect, detailed: Bool,
                avoiding reservations: [CGRect], regularWidth: Bool = false) -> [KoiPondSwimRoute] {
        let water = gameArea.intersection(window)
        guard !water.isEmpty, !board.isEmpty else { return [] }
        let startObstacles = reservations.filter { !$0.isEmpty } + (detailed ? [] : [board])
        let blocked = startObstacles.map { $0.insetBy(dx: -2, dy: -2) }
        let side = min(board.width, board.height)
        var routes: [KoiPondSwimRoute] = []
        // The first five share their seed and identity across all width classes.
        let roster = swimmers.prefix(regularWidth ? swimmers.count : 5)
        func startingObstacles(for swimmer: Swimmer) -> [CGRect] {
            guard swimmer.id.spreadsStartingPosition else { return startObstacles }
            // Prefer a separate patch at the start. Its path can later cross
            // another koi, and foreground controls remain physical cover.
            return startObstacles + routes.map { $0.bounds(at: 0).insetBy(dx: -3, dy: -3) }
        }
        if detailed {
            // The two depths share the entire board. Long chords cross instead
            // of partitioning the glass into two little pools.
            let guide = board.intersection(water)
            if !guide.isEmpty, !Self.openings(in: guide, avoiding: blocked).isEmpty {
                for swimmer in roster {
                    guard case let .board(x, y, size, across) = swimmer.placement else { continue }
                    let length = side * size * swimmer.sizeFactor
                    let horizontal = guide.width > 1.6 * guide.height || (across && guide.height < 1.6 * guide.width)
                    let start = CGPoint(x: guide.minX + guide.width * (x + 0.47 * swimmer.bias),
                                        y: guide.minY + guide.height * (y + 0.48 * (swimmer.phase - 0.5)))
                    let knots = Self.passages(through: guide, in: window, horizontal: horizontal,
                                              length: length, swimmer: swimmer)
                    routes.append(KoiPondSwimRoute(swimmer, guide: guide, window: window,
                                                  startObstacles: startingObstacles(for: swimmer), length: length, knots: knots, startNear: start))
                }
            }
        }

        let requested = min(190, min(water.width, water.height) * 0.25)
        let outside = Self.openings(in: water.insetBy(dx: 2, dy: 2), avoiding: blocked + [board.insetBy(dx: -2, dy: -2)])
        for swimmer in roster {
            guard case let .outer(x, upper, size, railY) = swimmer.placement else { continue }
            let length = requested * swimmer.sizeFactor * size
            let target = CGPoint(x: board.minX + board.width * (x + 0.16 * swimmer.bias),
                                 y: upper ? board.minY - 0.38 * length : board.maxY + 0.75 * length)
            var candidates = outside
            if upper && detailed {
                // Outside the chip, the upper current can dip into the glass
                // and emerge again without having to turn at the board edge.
                let edge = CGRect(x: board.minX, y: board.minY - length,
                                  width: board.width, height: length + board.height * 0.22).intersection(water)
                candidates += Self.openings(in: edge, avoiding: blocked).filter {
                    $0.minY < board.minY - max(12, length * 0.30) && $0.maxY > board.minY + 0.18 * length
                }
            }
            let guide = Self.channel(in: candidates, toward: target, length: length)
            // In Closed Duo the tree can fill the game area. Enter and leave
            // the exposed lower rail through the *physical* side of the screen.
            let left = water.minX - window.minX, right = window.maxX - water.maxX
            let railWidth = max(left, right)
            if (guide.map { min($0.width, $0.height) } ?? 0) < 0.22 * length,
               window.height > window.width, railWidth >= max(30, window.width * 0.09),
               railWidth < window.width * 0.30 {
                let rightRail = right >= left
                let rail = CGRect(x: rightRail ? water.maxX : window.minX, y: window.minY + window.height * 0.55,
                                  width: railWidth, height: window.height * 0.33)
                let start = CGPoint(x: rail.midX, y: rail.minY + rail.height * (railY + 0.30 * swimmer.bias))
                let knots = Self.railPassages(through: rail, right: rightRail, length: length, swimmer: swimmer)
                routes.append(KoiPondSwimRoute(swimmer, guide: rail, window: window,
                                              startObstacles: startingObstacles(for: swimmer), length: length, knots: knots, startNear: start))
            } else if let guide {
                let horizontal = guide.width >= guide.height
                let crossesUpperRim = upper && detailed && horizontal && guide.minY < board.minY && guide.maxY > board.minY
                let entry = crossesUpperRim
                    ? CGRect(x: guide.minX, y: guide.minY, width: guide.width, height: board.minY - guide.minY)
                    : guide
                let glass = detailed ? board.intersection(water) : nil
                let knots = Self.passages(through: entry, in: window, horizontal: horizontal,
                                          length: length, swimmer: swimmer, adjoiningGlass: glass)
                let startX = swimmer.id.spreadsStartingPosition ? target.x : entry.minX + entry.width * (0.50 + 0.80 * swimmer.bias)
                let start = CGPoint(x: min(entry.maxX, max(entry.minX, startX)),
                                    y: entry.minY + entry.height * (0.50 + 0.64 * (swimmer.phase - 0.5)))
                routes.append(KoiPondSwimRoute(swimmer, guide: guide, window: window,
                                              startObstacles: startingObstacles(for: swimmer), length: length, knots: knots, startNear: start, startingWater: entry))
            }
        }
        return routes
    }

    private static func channel(in gaps: [CGRect], toward target: CGPoint, length: CGFloat) -> CGRect? {
        var best: CGRect?, bestScore = -CGFloat.infinity
        for gap in gaps {
            let long = max(gap.width, gap.height), short = min(gap.width, gap.height)
            guard long >= 0.65 * length, short >= max(7, 0.17 * length) else { continue }
            let dx = max(gap.minX - target.x, target.x - gap.maxX, 0)
            let dy = max(gap.minY - target.y, target.y - gap.maxY, 0)
            // Reward a long visible reach before the fish passes behind a
            // player. A narrow band can readily accommodate a sideways pass.
            let score = 0.65 * min(long, 4.6 * length) + 0.77 * min(short, length)
                - 0.80 * hypot(dx, dy)
            if score > bestScore { best = gap; bestScore = score }
        }
        return best
    }

    private enum Edge {
        case left, right, top, bottom

        var opposite: Self {
            switch self {
            case .left: .right
            case .right: .left
            case .top: .bottom
            case .bottom: .top
            }
        }

        func point(on rect: CGRect, fraction: CGFloat) -> CGPoint {
            switch self {
            case .left: CGPoint(x: rect.minX, y: rect.minY + fraction * rect.height)
            case .right: CGPoint(x: rect.maxX, y: rect.minY + fraction * rect.height)
            case .top: CGPoint(x: rect.minX + fraction * rect.width, y: rect.minY)
            case .bottom: CGPoint(x: rect.minX + fraction * rect.width, y: rect.maxY)
            }
        }

        // Leave room to bank on a passage between adjacent edges. A pair
        // of openings close to their shared corner would make a koi pivot.
        func crossingFraction(toward next: Self, sample: CGFloat) -> CGFloat {
            if next == opposite { return 0.13 + 0.74 * sample }
            return (next == .left || next == .top ? 0.42 : 0.14) + 0.44 * sample
        }

        /// Measure clearance from the physical edge, even when the board is inset.
        func beyond(_ window: CGRect, alignedWith point: CGPoint, by distance: CGFloat) -> CGPoint {
            switch self {
            case .left: CGPoint(x: window.minX - distance, y: point.y)
            case .right: CGPoint(x: window.maxX + distance, y: point.y)
            case .top: CGPoint(x: point.x, y: window.minY - distance)
            case .bottom: CGPoint(x: point.x, y: window.maxY + distance)
            }
        }

        func inward(from point: CGPoint, by reach: CGFloat) -> CGPoint {
            switch self {
            case .left: CGPoint(x: point.x + reach, y: point.y)
            case .right: CGPoint(x: point.x - reach, y: point.y)
            case .top: CGPoint(x: point.x, y: point.y + reach)
            case .bottom: CGPoint(x: point.x, y: point.y - reach)
            }
        }

        /// Shift the knots on opposite sides of an opening along the bank.
        /// The spline's tangent then carries the nose naturally across the rim.
        func crossing(at point: CGPoint, toward other: CGPoint, in water: CGRect,
                      window: CGRect, length: CGFloat, random: inout SwimRandom) -> (outside: CGPoint, inside: CGPoint) {
            let sideways = self == .left || self == .right
            let span = sideways ? abs(other.x - point.x) : abs(other.y - point.y)
            let drift = sideways ? other.y - point.y : other.x - point.x
            let reach = span * (0.22 + 0.19 * random.unit())
            // Lean toward the other end of the passage by roughly 9–45°.
            let slope = (drift < 0 ? -1.0 : 1.0) * (0.15 + 0.85 * random.unit())
            let outside = beyond(window, alignedWith: point, by: 0.85 * length)
            let inside = inward(from: point, by: reach)
            let run = hypot(outside.x - point.x, outside.y - point.y)
            // An inset passage can have a long approach. Keep the crossing
            // on its selected bank and the inner knot in the available water.
            func slide(_ p: CGPoint, by offset: CGFloat, within area: CGRect) -> CGPoint {
                switch self {
                case .left, .right: CGPoint(x: p.x, y: min(area.maxY, max(area.minY, p.y + offset)))
                case .top, .bottom: CGPoint(x: min(area.maxX, max(area.minX, p.x + offset)), y: p.y)
                }
            }
            return (slide(outside, by: -run * slope, within: window),
                    slide(inside, by: reach * slope, within: water))
        }
    }

    /// Aim for different banks over a visit. A koi can cross the open water
    /// in one pass and bear into the glass on the next. Each turn back toward
    /// the pond connects two points beyond the same physical screen edge.
    private static func passages(through guide: CGRect, in window: CGRect, horizontal: Bool,
                                 length: CGFloat, swimmer: Swimmer, adjoiningGlass: CGRect? = nil) -> [CGPoint] {
        var random = SwimRandom(state: Double(swimmer.phase).bitPattern)
        let near: Edge = horizontal ? .left : .top
        let first = swimmer.clockwise ? near : near.opposite, far = first.opposite
        let glass = adjoiningGlass.flatMap { $0.isEmpty ? nil : $0 }
        let side: Edge
        if let glass {
            side = horizontal ? (glass.midY > guide.midY ? .bottom : .top) : (glass.midX > guide.midX ? .right : .left)
        } else {
            side = horizontal ? (random.unit() < 0.5 ? .bottom : .top) : (random.unit() < 0.5 ? .right : .left)
        }

        let edges: [Edge]
        if swimmer.submerged {
            edges = [first, far, side, first, side.opposite, far]
        } else if glass != nil {
            edges = [first, far, first, side, far]
        } else {
            edges = [first, far, first, far]
        }

        // Leave room for long glides between the changes in bearing. The
        // unequal reaches place the bend early or late on each approach.
        var knots: [CGPoint] = []
        for i in edges.indices {
            let from = edges[i], to = edges[(i + 1) % edges.count]
            let fromWater = from == side ? glass ?? guide : guide
            let toWater = to == side ? glass ?? guide : guide
            let entry = from.point(on: fromWater, fraction: from.crossingFraction(toward: to, sample: random.unit()))
            let exit = to.point(on: toWater, fraction: to.crossingFraction(toward: from, sample: random.unit()))
            let dx = exit.x - entry.x, dy = exit.y - entry.y
            let distance = max(1, hypot(dx, dy))
            let (incoming, approach) = from.crossing(at: entry, toward: exit, in: fromWater,
                                                     window: window, length: length, random: &random)
            let (outgoing, departure) = to.crossing(at: exit, toward: entry, in: toWater,
                                                   window: window, length: length, random: &random)
            let water = fromWater.union(toWater)
            let width = from.opposite == to ? min(water.width, water.height) : min(abs(dx), abs(dy)) * 0.50
            let innerChord = hypot(departure.x - approach.x, departure.y - approach.y)
            let sweep = min(width * (0.12 + 0.18 * random.unit()), innerChord * 0.16)
            let cross = random.unit() < 0.5 ? -sweep : sweep
            let t = 0.31 + 0.38 * random.unit()
            func bend(at fraction: CGFloat, offset: CGFloat) -> CGPoint {
                let x = approach.x + (departure.x - approach.x) * fraction - dy / distance * offset
                let y = approach.y + (departure.y - approach.y) * fraction + dx / distance * offset
                return CGPoint(x: min(water.maxX, max(water.minX, x)), y: min(water.maxY, max(water.minY, y)))
            }
            knots += [incoming, entry, approach]
            // Alternate direct passages, single bows and lazy S-turns. The
            // second bend needs room to straighten out before the next bank.
            let passage = (i + Int(swimmer.phase * 3)) % 3
            if passage == 2, from.opposite == to, innerChord > 1.25 * length, width > length {
                knots.append(bend(at: 0.32, offset: 0.72 * cross))
                knots.append(bend(at: 0.68, offset: -0.72 * cross))
            } else {
                knots.append(bend(at: t, offset: passage == 0 ? 0 : cross))
            }
            knots += [departure, exit, outgoing, to.beyond(window, alignedWith: outgoing, by: 1.54 * length)]
        }
        return knots
    }

    private static func railPassages(through rail: CGRect, right: Bool, length: CGFloat,
                                     swimmer: Swimmer) -> [CGPoint] {
        let edge = right ? rail.maxX : rail.minX, sign: CGFloat = right ? 1 : -1
        func point(_ outside: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: edge + sign * outside, y: rail.minY + y * rail.height)
        }
        var random = SwimRandom(state: Double(swimmer.phase).bitPattern)
        var knots: [CGPoint] = []
        for leg in 0..<4 {
            let down = (leg.isMultiple(of: 2)) == swimmer.clockwise
            func y(_ t: CGFloat) -> CGFloat { down ? t : 1 - t }
            let depth = rail.width * (0.35 + 0.41 * random.unit())
            knots += [point(1.8 * length, y(-0.12)), point(0.78 * length, y(-0.08)),
                      point(-0.20 * depth, y(0.04)), point(-depth, y(0.19 + 0.17 * random.unit())),
                      point(-depth * (0.61 + 0.36 * random.unit()), y(0.56 + 0.23 * random.unit())),
                      point(-0.46 * depth, y(0.91)),
                      point(0.77 * length, y(1.05)), point(1.72 * length, y(1.12))]
        }
        return knots
    }

    /// Maximal clear rectangles retain both the horizontal and vertical
    /// passages around each chip. Prune nested rectangles after every cut.
    private static func openings(in area: CGRect, avoiding obstacles: [CGRect]) -> [CGRect] {
        guard !area.isEmpty else { return [] }
        var gaps = [area]
        for obstacle in obstacles where obstacle.intersects(area) {
            let cut = gaps.flatMap { gap -> [CGRect] in
                let overlap = gap.intersection(obstacle)
                guard !overlap.isEmpty else { return [gap] }
                return [
                    CGRect(x: gap.minX, y: gap.minY, width: gap.width, height: overlap.minY - gap.minY),
                    CGRect(x: gap.minX, y: overlap.maxY, width: gap.width, height: gap.maxY - overlap.maxY),
                    CGRect(x: gap.minX, y: gap.minY, width: overlap.minX - gap.minX, height: gap.height),
                    CGRect(x: overlap.maxX, y: gap.minY, width: gap.maxX - overlap.maxX, height: gap.height)
                ].filter { $0.width >= 4 && $0.height >= 4 }
            }
            gaps = []
            for rect in cut.sorted(by: { $0.width * $0.height > $1.width * $1.height })
                where !gaps.contains(where: { $0.contains(rect) }) { gaps.append(rect) }
        }
        return gaps
    }
}
