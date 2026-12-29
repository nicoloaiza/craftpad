import Foundation
import simd

/// A closed region of a sketch: what an extrude or revolve can use on its own (tap inside it).
struct SketchProfile: Equatable {
    let index: Int
    let area: Double
    /// The curves of its outer loop: how the extrude names it, so it still finds the region
    /// after the sketch's other curves change.
    let curves: [String]
    /// Pairs of sketch-plane points: the outer loop and its holes. A point is inside when a ray
    /// from it crosses these an odd number of times, so the pairs need no order.
    let boundary: [SIMD2<Double>]
    /// The same, in world space, for drawing.
    let world: [SIMD3<Float>]
    let centroid: SIMD3<Float>

    /// The same region with the solver's own outline (loops of sketch-plane x, y pairs), for
    /// taps and drawing; the outline from whole curves is only a fallback.
    func withOutline(_ loops: [[Float]], on plane: SketchPlane) -> SketchProfile {
        var boundary: [SIMD2<Double>] = []
        for l in loops {
            var i = 0
            while i + 3 < l.count {
                boundary.append([Double(l[i]), Double(l[i + 1])])
                boundary.append([Double(l[i + 2]), Double(l[i + 3])])
                i += 2
            }
        }
        guard !boundary.isEmpty else { return self }
        return SketchProfile(index: index, area: area, curves: curves, boundary: boundary,
                             world: boundary.map { SIMD3<Float>(plane.world($0)) }, centroid: centroid)
    }

    func contains(_ p: SIMD2<Double>) -> Bool {
        var inside = false
        var i = 0
        while i + 1 < boundary.count {
            let a = boundary[i], b = boundary[i + 1]
            if (a.y > p.y) != (b.y > p.y) {
                let x = a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x)
                if x > p.x { inside.toggle() }
            }
            i += 2
        }
        return inside
    }
}

/// The active sketch as `sketch.inspect` reports it, turned into line segments for the overlay.
/// Curves come from the engine's own sampling (`sketchCurves`) when given: every kind,
/// splines, ellipses and conics too. Without it, lines, circles and arcs are worked out here.
/// Construction curves are drawn dashed.
struct SketchGeometry {
    var id: UInt64?
    var name: String
    var plane: SketchPlane
    /// Pairs of world points, one pair per segment.
    var segments: [SIMD3<Float>]
    /// Closed regions an extrude can use.
    var profiles: Int
    var profileShapes: [SketchProfile]
    /// Each curve's segments (pairs of world points), by the curve's id: what a tap in the sketch
    /// is tested against, and what is drawn highlighted when the curve is selected.
    var curveSegments: [String: [SIMD3<Double>]]
    /// Drawn (non-construction) curves.
    var curveCount: Int
    /// Every curve's id, construction ones too: what a transform of the whole sketch names.
    var curveIDs: [String]
    var visible: Bool

    init?(inspectReply text: String, lines: [SketchCurveLine]? = nil) {
        guard let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let planeJSON = (root["world_plane"] ?? root["plane"]) as? [String: Any],
              let origin = Self.vec3(planeJSON["origin"]),
              let xDir = Self.vec3(planeJSON["x_dir"]),
              let yDir = Self.vec3(planeJSON["y_dir"])
        else { return nil }
        let plane = SketchPlane(origin: origin, xDir: xDir, yDir: yDir, standardName: nil)
        self.plane = plane
        id = (root["id"] as? NSNumber)?.uint64Value
        name = root["name"] as? String ?? "Boceto"
        profiles = (root["profiles"] as? [Any])?.count ?? 0
        visible = root["visible"] as? Bool ?? true
        var curves = 0

        var points: [String: SIMD3<Double>] = [:]
        for p in root["points"] as? [[String: Any]] ?? [] {
            if let id = p["id"] as? String, let world = Self.vec3(p["world"]) { points[id] = world }
        }

        var out: [SIMD3<Float>] = []
        var curveID = ""
        var dashed = false
        var byCurve: [String: [SIMD3<Double>]] = [:]
        /// A construction curve is drawn as dashes along it, 2 mm on, 1.5 mm off (it is still
        /// tested whole against taps).
        var dashLeft = 0.0, dashOn = true
        func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>) {
            byCurve[curveID, default: []].append(contentsOf: [a, b])
            guard dashed else {
                out.append(SIMD3<Float>(a))
                out.append(SIMD3<Float>(b))
                return
            }
            let length = simd_distance(a, b)
            guard length > 1e-9 else { return }
            var t = 0.0
            while t < length {
                if dashLeft <= 0 { dashOn.toggle(); dashLeft = dashOn ? 2.0 : 1.5 }
                let step = min(dashLeft, length - t)
                if dashOn {
                    out.append(SIMD3<Float>(a + (b - a) * (t / length)))
                    out.append(SIMD3<Float>(a + (b - a) * ((t + step) / length)))
                }
                t += step
                dashLeft -= step
            }
        }
        func arc(center: SIMD3<Double>, radius: Double, from a0: Double, sweep: Double) {
            let steps = max(8, Int(abs(sweep) / (2 * .pi) * 72))
            var last = center + radius * (cos(a0) * plane.xDir + sin(a0) * plane.yDir)
            for i in 1...steps {
                let a = a0 + sweep * Double(i) / Double(steps)
                let next = center + radius * (cos(a) * plane.xDir + sin(a) * plane.yDir)
                add(last, next)
                last = next
            }
        }
        var sampled: [String: [Float]] = [:]
        for line in lines ?? [] where line.points.count >= 4 { sampled[line.id] = line.points }

        var ids: [String] = []
        for curve in root["curves"] as? [[String: Any]] ?? [] {
            curveID = curve["id"] as? String ?? ""
            if !curveID.isEmpty { ids.append(curveID) }
            dashed = curve["construction"] as? Bool == true
            dashLeft = 2.0
            dashOn = true
            if !dashed { curves += 1 }
            if let pts = sampled[curveID] {
                var last = plane.world(SIMD2(Double(pts[0]), Double(pts[1])))
                var i = 2
                while i + 1 < pts.count {
                    let next = plane.world(SIMD2(Double(pts[i]), Double(pts[i + 1])))
                    add(last, next)
                    last = next
                    i += 2
                }
                continue
            }
            switch curve["type"] as? String {
            case "line":
                if let s = (curve["start"] as? String).flatMap({ points[$0] }),
                   let e = (curve["end"] as? String).flatMap({ points[$0] }) {
                    add(s, e)
                }
            case "circle":
                if let c = (curve["center"] as? String).flatMap({ points[$0] }),
                   let r = curve["radius"] as? Double {
                    arc(center: c, radius: r, from: 0, sweep: 2 * .pi)
                }
            case "arc":
                if let c = (curve["center"] as? String).flatMap({ points[$0] }),
                   let s = (curve["start"] as? String).flatMap({ points[$0] }),
                   let e = (curve["end"] as? String).flatMap({ points[$0] }) {
                    let cl = plane.local(c), sl = plane.local(s) - cl, el = plane.local(e) - cl
                    let a0 = atan2(sl.y, sl.x)
                    var sweep = atan2(el.y, el.x) - a0
                    if sweep <= 0 { sweep += 2 * .pi } // sketch arcs run counter-clockwise
                    arc(center: c, radius: simd_length(sl), from: a0, sweep: sweep)
                }
            default:
                // Not sampled by the engine (an older reply): its defining points, joined, so
                // it is at least seen and can be tapped.
                let ref = (curve["points"] as? [String]) ?? ["start", "center", "major", "end"].compactMap { curve[$0] as? String }
                let pts = ref.compactMap { points[$0] }
                for (a, b) in zip(pts, pts.dropFirst()) { add(a, b) }
            }
        }
        curveIDs = ids
        segments = out
        curveCount = curves

        var shapes: [SketchProfile] = []
        for (n, p) in (root["profiles"] as? [[String: Any]] ?? []).enumerated() {
            let outer = p["curves"] as? [String] ?? []
            let holes = (p["holes"] as? [[String]] ?? []).flatMap { $0 }
            let world = (outer + holes).flatMap { byCurve[$0] ?? [] }
            guard !world.isEmpty else { continue }
            let c = (p["centroid_sketch"] as? [Double]).flatMap { $0.count == 2 ? SIMD2($0[0], $0[1]) : nil }
            shapes.append(SketchProfile(
                index: (p["index"] as? NSNumber)?.intValue ?? n,
                area: (p["area_mm2"] as? NSNumber)?.doubleValue ?? 0,
                curves: outer,
                boundary: world.map { plane.local($0) },
                world: world.map { SIMD3<Float>($0) },
                centroid: SIMD3<Float>(c.map { plane.world($0) } ?? world[0])))
        }
        profileShapes = shapes
        curveSegments = byCurve
    }

    private static func vec3(_ any: Any?) -> SIMD3<Double>? {
        guard let a = any as? [Double], a.count == 3 else {
            // JSON integers arrive as NSNumber, which [Double] already covers; anything else is
            // not a point.
            return nil
        }
        return SIMD3(a[0], a[1], a[2])
    }
}

/// Shapes the sketch tools preview while they are drawn, in sketch coordinates, as polylines.
enum SketchShapes {
    /// The circle through three points (nil when they are in line).
    static func circle(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> (center: SIMD2<Double>, radius: Double)? {
        let d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
        let scale = max(simd_length(b - a), simd_length(c - a), 1e-9)
        guard abs(d) > 1e-9 * scale * scale else { return nil }
        let a2 = simd_length_squared(a), b2 = simd_length_squared(b), c2 = simd_length_squared(c)
        let center = SIMD2((a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d,
                           (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d)
        return (center, simd_distance(center, a))
    }

    /// The arc from `start` to `end` passing through `through` (a line when they are in line).
    static func arc(start: SIMD2<Double>, end: SIMD2<Double>, through: SIMD2<Double>, segments n: Int = 48) -> [SIMD2<Double>] {
        guard let (c, r) = circle(start, through, end) else { return [start, end] }
        func ang(_ p: SIMD2<Double>) -> Double { atan2(p.y - c.y, p.x - c.x) }
        let a0 = ang(start)
        func ccw(_ p: SIMD2<Double>) -> Double {
            var d = ang(p) - a0
            while d < 0 { d += 2 * .pi }
            return d
        }
        // Counter-clockwise from start: if the end comes before the middle point, go the other way.
        var sweep = ccw(end)
        if ccw(through) > sweep { sweep -= 2 * .pi }
        return (0...n).map { i in
            let a = a0 + sweep * Double(i) / Double(n)
            return c + r * SIMD2(cos(a), sin(a))
        }
    }

    /// The arc leaving `start` along `dir` that ends at `end`.
    static func tangentArc(start: SIMD2<Double>, dir: SIMD2<Double>, end: SIMD2<Double>, segments n: Int = 48) -> [SIMD2<Double>] {
        let d = end - start
        let normal = SIMD2(-dir.y, dir.x)
        let k = simd_dot(normal, d)
        guard abs(k) > 1e-9 else { return [start, end] }
        let r = simd_length_squared(d) / (2 * k) // signed: to the left of `dir` when positive
        let c = start + normal * r
        let a0 = atan2(start.y - c.y, start.x - c.x)
        var a1 = atan2(end.y - c.y, end.x - c.x)
        // Turning left (r > 0) goes counter-clockwise.
        if r > 0 { while a1 < a0 { a1 += 2 * .pi } } else { while a1 > a0 { a1 -= 2 * .pi } }
        let rr = abs(r)
        return (0...n).map { i in
            let a = a0 + (a1 - a0) * Double(i) / Double(n)
            return c + rr * SIMD2(cos(a), sin(a))
        }
    }

    /// A closed ellipse: centre, one end of an axis, and the other axis' half length.
    static func ellipse(center: SIMD2<Double>, major: SIMD2<Double>, minor: Double, segments n: Int = 72) -> [SIMD2<Double>] {
        let u = major - center, a = simd_length(u)
        guard a > 1e-9 else { return [] }
        let e = u / a, f = SIMD2(-e.y, e.x)
        return (0...n).map { i in
            let t = Double(i) / Double(n) * 2 * .pi
            return center + e * (a * cos(t)) + f * (minor * sin(t))
        }
    }

    /// A regular polygon: `vertex` is a corner (inscribed) or a side's middle (circumscribed).
    static func polygon(center: SIMD2<Double>, vertex: SIMD2<Double>, sides: Int, circumscribed: Bool) -> [SIMD2<Double>] {
        let d = vertex - center, r = simd_length(d)
        guard r > 1e-9, sides >= 3 else { return [] }
        let step = 2 * .pi / Double(sides)
        let a0 = atan2(d.y, d.x) - (circumscribed ? step / 2 : 0)
        let rr = circumscribed ? r / cos(step / 2) : r
        return (0...sides).map { i in
            let a = a0 + step * Double(i)
            return center + rr * SIMD2(cos(a), sin(a))
        }
    }

    /// A slot: the two round ends' centres and its width.
    static func slot(_ p0: SIMD2<Double>, _ p1: SIMD2<Double>, width: Double, segments n: Int = 24) -> [SIMD2<Double>] {
        let d = p1 - p0, len = simd_length(d)
        guard len > 1e-9, width > 1e-9 else { return [p0, p1] }
        let r = width / 2, base = atan2(d.y, d.x)
        var out: [SIMD2<Double>] = []
        for i in 0...n { let a = base - .pi / 2 + .pi * Double(i) / Double(n); out.append(p1 + r * SIMD2(cos(a), sin(a))) }
        for i in 0...n { let a = base + .pi / 2 + .pi * Double(i) / Double(n); out.append(p0 + r * SIMD2(cos(a), sin(a))) }
        out.append(out[0])
        return out
    }

    /// Distance from `p` to the line through `a` and `b`.
    static func distance(_ p: SIMD2<Double>, toLine a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let d = b - a, len = simd_length(d)
        guard len > 1e-12 else { return simd_distance(p, a) }
        return abs(d.x * (p.y - a.y) - d.y * (p.x - a.x)) / len
    }

    /// A smooth curve through the points (centripetal-free Catmull–Rom), for the fit spline's preview.
    static func throughPoints(_ pts: [SIMD2<Double>], closed: Bool = false, segments n: Int = 16) -> [SIMD2<Double>] {
        guard pts.count >= 3 else { return pts }
        let count = pts.count
        func p(_ i: Int) -> SIMD2<Double> {
            if closed { return pts[((i % count) + count) % count] }
            return pts[min(max(i, 0), count - 1)]
        }
        var out: [SIMD2<Double>] = [pts[0]]
        for i in 0..<(closed ? count : count - 1) {
            let p0 = p(i - 1), p1 = p(i), p2 = p(i + 1), p3 = p(i + 2)
            for k in 1...n {
                let t = Double(k) / Double(n), t2 = t * t, t3 = t2 * t
                let a = 2 * p1, b = p2 - p0, c = 2 * p0 - 5 * p1 + 4 * p2 - p3, d = -p0 + 3 * p1 - 3 * p2 + p3
                out.append(0.5 * (a + b * t + c * t2 + d * t3))
            }
        }
        return out
    }

    /// A clamped uniform B-spline of degree up to 3 pulled by the control points (or closed).
    static func controlled(_ pts: [SIMD2<Double>], closed: Bool = false, segments n: Int = 96) -> [SIMD2<Double>] {
        var cps = pts
        let degree = min(3, cps.count - 1)
        guard degree >= 1 else { return pts }
        if closed { cps += cps.prefix(degree) }
        let m = cps.count
        var knots: [Double]
        if closed {
            knots = (0..<(m + degree + 1)).map(Double.init)
        } else {
            knots = Array(repeating: 0, count: degree + 1)
            let inner = m - degree - 1
            if inner > 0 { for i in 1...inner { knots.append(Double(i)) } }
            knots += Array(repeating: Double(inner + 1), count: degree + 1)
        }
        let t0 = knots[degree], t1 = knots[m]
        func point(_ t: Double) -> SIMD2<Double> {
            var k = degree
            while k < m - 1, t >= knots[k + 1] { k += 1 }
            var d = (0...degree).map { cps[k - degree + $0] }
            for r in stride(from: 1, through: degree, by: 1) {
                for j in stride(from: degree, through: r, by: -1) {
                    let i = k - degree + j
                    let den = knots[i + degree - r + 1] - knots[i]
                    let a = den == 0 ? 0 : (t - knots[i]) / den
                    d[j] = (1 - a) * d[j - 1] + a * d[j]
                }
            }
            return d[degree]
        }
        return (0...n).map { point(t0 + (t1 - t0) * Double($0) / Double(n)) }
    }
}
