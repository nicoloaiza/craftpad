import CoreGraphics
import simd

/// What lies under a point of the view. Runs on the CPU over the display meshes: a tap is one
/// ray, so this stays well under a frame even for large parts.
enum ViewportPicker {
    /// Vista de sección: what lies where dot(xyz, p) > w is not drawn, so it is not picked.
    static var clip: SIMD4<Double>?

    static func cut(_ p: SIMD3<Double>) -> Bool {
        guard let c = clip else { return false }
        return simd_dot(SIMD3(c.x, c.y, c.z), p) > c.w + 1e-6
    }

    /// Slab test against an axis-aligned box: rejects a whole body before touching its triangles.
    static func rayHitsBox(_ ray: Ray, _ lo: SIMD3<Double>, _ hi: SIMD3<Double>) -> Bool {
        let o = ray.origin, d = ray.direction
        var tMin = 0.0, tMax = Double.infinity
        for axis in 0..<3 {
            let a = axis == 0 ? o.x : axis == 1 ? o.y : o.z
            let dir = axis == 0 ? d.x : axis == 1 ? d.y : d.z
            let l = axis == 0 ? lo.x : axis == 1 ? lo.y : lo.z
            let h = axis == 0 ? hi.x : axis == 1 ? hi.y : hi.z
            if abs(dir) < 1e-12 {
                if a < l || a > h { return false }
            } else {
                var t1 = (l - a) / dir, t2 = (h - a) / dir
                if t1 > t2 { swap(&t1, &t2) }
                tMin = max(tMin, t1)
                tMax = min(tMax, t2)
                if tMin > tMax { return false }
            }
        }
        return true
    }

    private static func screenBox(_ lo: SIMD3<Double>, _ hi: SIMD3<Double>,
                                  camera: OrbitCamera, size: CGSize) -> CGRect? {
        var rect: CGRect?
        for x in [lo.x, hi.x] {
            for y in [lo.y, hi.y] {
                for z in [lo.z, hi.z] {
                    guard let p = camera.project(SIMD3(x, y, z), in: size) else { continue }
                    rect = rect.map { $0.union(CGRect(origin: p, size: .zero)) } ?? CGRect(origin: p, size: .zero)
                }
            }
        }
        return rect
    }

    private static func validBounds(_ mesh: BodyMesh) -> (SIMD3<Double>, SIMD3<Double>)? {
        guard mesh.boundsMin.count == 3, mesh.boundsMax.count == 3 else { return nil }
        let lo = SIMD3<Double>(Double(mesh.boundsMin[0]), Double(mesh.boundsMin[1]), Double(mesh.boundsMin[2]))
        let hi = SIMD3<Double>(Double(mesh.boundsMax[0]), Double(mesh.boundsMax[1]), Double(mesh.boundsMax[2]))
        return lo.x.isFinite && hi.x.isFinite ? (lo, hi) : nil
    }

    /// An edge within `edgeRadius` points wins over the face under the point, since edges are
    /// thin and faces are not. A Pencil tip is precise, so its radius is about half a finger's.
    static func pick(at point: CGPoint, in size: CGSize, camera: OrbitCamera,
                     meshes: [BodyMesh], edgeRadius: CGFloat) -> Selection? {
        if let edge = nearestEdge(to: point, in: size, camera: camera, meshes: meshes, within: edgeRadius) {
            return edge
        }
        return face(along: camera.ray(at: point, in: size), meshes: meshes)
    }

    static func face(along ray: Ray, meshes: [BodyMesh]) -> Selection? {
        var best: (t: Double, body: String, face: UInt32, normal: SIMD3<Double>)?
        let o = ray.origin, d = ray.direction
        for mesh in meshes {
            if let (lo, hi) = validBounds(mesh), !rayHitsBox(ray, lo, hi) { continue }
            let p = mesh.positions, idx = mesh.indices
            var tri = 0
            var i = 0
            while i + 2 < idx.count {
                defer { i += 3; tri += 1 }
                let a = vertex(p, idx[i]), b = vertex(p, idx[i + 1]), c = vertex(p, idx[i + 2])
                // Cheap per-triangle AABB rejection before Möller–Trumbore.
                let tlo = simd_min(simd_min(a, b), c), thi = simd_max(simd_max(a, b), c)
                if !rayHitsBox(ray, tlo, thi) { continue }
                // Möller–Trumbore.
                let e1 = b - a, e2 = c - a
                let h = simd_cross(d, e2)
                let det = simd_dot(e1, h)
                if abs(det) < 1e-12 { continue }
                let inv = 1 / det
                let s = o - a
                let u = inv * simd_dot(s, h)
                if u < 0 || u > 1 { continue }
                let q = simd_cross(s, e1)
                let v = inv * simd_dot(d, q)
                if v < 0 || u + v > 1 { continue }
                let t = inv * simd_dot(e2, q)
                if t > 1e-9, t < (best?.t ?? .infinity), !cut(o + t * d) {
                    var n = simd_normalize(simd_cross(e1, e2))
                    if simd_dot(n, d) > 0 { n = -n }
                    let face = tri < mesh.triangleFaces.count ? mesh.triangleFaces[tri] : UInt32.max
                    best = (t, mesh.name, face, n)
                }
            }
        }
        guard let best else { return nil }
        return .face(body: best.body, face: best.face, point: o + best.t * d, normal: best.normal)
    }

    static func nearestEdge(to point: CGPoint, in size: CGSize, camera: OrbitCamera,
                            meshes: [BodyMesh], within radius: CGFloat) -> Selection? {
        var best: (distance: CGFloat, body: String, world: SIMD3<Double>)?
        for mesh in meshes {
            if let (lo, hi) = validBounds(mesh), let box = screenBox(lo, hi, camera: camera, size: size),
               !box.insetBy(dx: -radius, dy: -radius).contains(point) { continue }
            let pts = mesh.edgePoints
            let n = pts.count / 3
            // Clamp the FFI's offsets: a malformed mesh must not index past the edge buffer.
            let starts = mesh.edgeStarts.map { min(max(Int($0), 0), n) } + [n]
            for e in 0..<max(starts.count - 1, 0) {
                let start = starts[e], end = starts[e + 1]
                guard end - start >= 2 else { continue }
                var k = start
                while k + 1 < end {
                    defer { k += 1 }
                    let wa = vertex(pts, UInt32(k)), wb = vertex(pts, UInt32(k + 1))
                    guard let sa = camera.project(wa, in: size), let sb = camera.project(wb, in: size) else { continue }
                    let (dist, t) = distance(from: point, toSegment: sa, sb)
                    if dist <= radius, dist < (best?.distance ?? .infinity), !cut(wa + Double(t) * (wb - wa)) {
                        best = (dist, mesh.name, wa + Double(t) * (wb - wa))
                    }
                }
            }
        }
        guard let best else { return nil }
        // An edge hidden behind a face in front of it is not what the user is pointing at.
        // Looked at along the edge point itself, not the finger: a finger a few points off an
        // edge lands on a face seen at a slant, whose hit is well behind the edge.
        let at = camera.project(best.world, in: size) ?? point
        let ray = camera.ray(at: at, in: size)
        if case .face(_, _, let hit, _)? = face(along: ray, meshes: meshes),
           simd_distance(hit, camera.eye) + camera.millimetresPerPoint(viewHeight: Double(size.height)) * 4
            < simd_distance(best.world, camera.eye) {
            return nil
        }
        return .edge(body: best.body, point: best.world)
    }

    /// The sketch with a curve within `radius` points of the tap, nearest first.
    static func nearestSketch(to point: CGPoint, in size: CGSize, camera: OrbitCamera,
                              layers: [SketchLayer], within radius: CGFloat) -> SketchLayer? {
        var best: (distance: CGFloat, layer: SketchLayer)?
        for layer in layers {
            var i = 0
            while i + 1 < layer.segments.count {
                defer { i += 2 }
                let a = SIMD3<Double>(layer.segments[i]), b = SIMD3<Double>(layer.segments[i + 1])
                guard let sa = camera.project(a, in: size), let sb = camera.project(b, in: size) else { continue }
                let (d, _) = distance(from: point, toSegment: sa, sb)
                if d <= radius, d < (best?.distance ?? .infinity) { best = (d, layer) }
            }
        }
        return best?.layer
    }

    /// The smallest closed sketch region under the point, nearest sketch first: a circle drawn
    /// inside a rectangle is picked as the circle, the ring around it as the rectangle.
    static func profile(at point: CGPoint, in size: CGSize, camera: OrbitCamera,
                        layers: [SketchLayer]) -> (SketchLayer, SketchProfile)? {
        let ray = camera.ray(at: point, in: size)
        var best: (depth: Double, area: Double, layer: SketchLayer, profile: SketchProfile)?
        for layer in layers {
            guard let hit = layer.plane.intersect(ray) else { continue }
            let local = layer.plane.local(hit)
            let depth = simd_distance(hit, ray.origin)
            for p in layer.profileShapes where p.contains(local) {
                let better = best.map { b in depth < b.depth - 1e-6 || (abs(depth - b.depth) <= 1e-6 && p.area < b.area) } ?? true
                if better { best = (depth, p.area, layer, p) }
            }
        }
        return best.map { ($0.layer, $0.profile) }
    }

    private static func vertex(_ p: [Float], _ i: UInt32) -> SIMD3<Double> {
        let j = Int(i) * 3
        guard j + 2 < p.count else { return .zero }
        return SIMD3(Double(p[j]), Double(p[j + 1]), Double(p[j + 2]))
    }

    private static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> (CGFloat, CGFloat) {
        let abx = b.x - a.x, aby = b.y - a.y
        let len2 = abx * abx + aby * aby
        var t: CGFloat = len2 > 0 ? ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2 : 0
        t = min(max(t, 0), 1)
        let x = a.x + t * abx - p.x, y = a.y + t * aby - p.y
        return ((x * x + y * y).squareRoot(), t)
    }
}
