import CoreGraphics
import simd

/// A turntable camera around a target, Z up as in SolidCraft. Distances are in millimetres.
struct OrbitCamera {
    var target: SIMD3<Double> = .zero
    var distance: Double = 200
    /// Around world Z, radians.
    var yaw: Double = -.pi / 4
    /// Above the XY plane, radians; kept short of the poles so "up" stays defined.
    var pitch: Double = .pi / 6
    var fieldOfView: Double = 40 * .pi / 180

    var eye: SIMD3<Double> {
        let c = cos(pitch)
        return target + distance * SIMD3(c * cos(yaw), c * sin(yaw), sin(pitch))
    }

    mutating func orbit(dx: Double, dy: Double) {
        yaw -= dx * 0.008
        pitch = min(max(pitch + dy * 0.008, -1.55), 1.55)
    }

    /// Moves the target so the point under the fingers follows them.
    mutating func pan(dx: Double, dy: Double, viewHeight: Double) {
        let worldPerPoint = 2 * distance * tan(fieldOfView / 2) / max(viewHeight, 1)
        let (right, up, _) = basis
        target += (-dx * right + dy * up) * worldPerPoint
    }

    mutating func zoom(by scale: Double) {
        distance = min(max(distance / max(scale, 0.01), 0.5), 1e6)
    }

    /// Frames a box so it fills about two thirds of the view.
    mutating func fit(min lo: SIMD3<Double>, max hi: SIMD3<Double>) {
        target = (lo + hi) / 2
        let radius = max(simd_length(hi - lo) / 2, 1)
        distance = radius / sin(fieldOfView / 2) * 1.2
    }

    /// One of the standard views, about the same target and distance (Z up, X to the right in
    /// the top and front views, as in Shapr3D and SolidCraft).
    mutating func set(_ view: StandardView) {
        switch view {
        case .top: (yaw, pitch) = (-.pi / 2, 1.55)
        case .bottom: (yaw, pitch) = (-.pi / 2, -1.55)
        case .front: (yaw, pitch) = (-.pi / 2, 0)
        case .back: (yaw, pitch) = (.pi / 2, 0)
        case .right: (yaw, pitch) = (0, 0)
        case .left: (yaw, pitch) = (.pi, 0)
        case .iso: (yaw, pitch) = (-.pi / 4, .pi / 6)
        case .fit: break // framing only changes target and distance
        case .direction(let d):
            let n = simd_normalize(d)
            pitch = min(max(asin(min(max(n.z, -1), 1)), -1.55), 1.55)
            yaw = abs(n.z) > 0.999 ? -.pi / 2 : atan2(n.y, n.x)
        }
    }

    /// Looks straight at a sketch plane, so drawing on it is drawing on paper.
    mutating func face(_ plane: SketchPlane) {
        let n = plane.normal
        pitch = asin(min(max(n.z, -0.999), 0.999))
        if abs(n.z) < 0.999 { yaw = atan2(n.y, n.x) }
        target = plane.origin
    }

    var basis: (right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>) {
        let forward = simd_normalize(target - eye)
        let worldUp: SIMD3<Double> = [0, 0, 1]
        var right = simd_cross(forward, worldUp)
        if simd_length(right) < 1e-9 { right = [1, 0, 0] }
        right = simd_normalize(right)
        let up = simd_cross(right, forward)
        return (right, up, forward)
    }

    func viewMatrix() -> simd_float4x4 {
        let (r, u, f) = basis
        let e = eye
        return floatMatrix(rows: [
            SIMD4(r.x, r.y, r.z, -simd_dot(r, e)),
            SIMD4(u.x, u.y, u.z, -simd_dot(u, e)),
            SIMD4(-f.x, -f.y, -f.z, simd_dot(f, e)),
            SIMD4(0, 0, 0, 1),
        ])
    }

    func projectionMatrix(aspect: Double) -> simd_float4x4 {
        // Near and far follow the distance, so a 2 mm part and a 2 m frame both stay sharp.
        let near = max(distance * 0.01, 0.01), far = distance * 100
        let y = 1 / tan(fieldOfView / 2), x = y / max(aspect, 0.01)
        let z = far / (near - far)
        return floatMatrix(rows: [
            SIMD4(x, 0, 0, 0),
            SIMD4(0, y, 0, 0),
            SIMD4(0, 0, z, z * near),
            SIMD4(0, 0, -1, 0),
        ])
    }

    /// The ray through a point of the view, in points from its top left.
    func ray(at p: CGPoint, in size: CGSize) -> Ray {
        let (r, u, f) = basis
        let h = tan(fieldOfView / 2)
        let ndcX = (2 * Double(p.x) / max(Double(size.width), 1) - 1) * h * Double(size.width / max(size.height, 1))
        let ndcY = (1 - 2 * Double(p.y) / max(Double(size.height), 1)) * h
        return Ray(origin: eye, direction: simd_normalize(f + ndcX * r + ndcY * u))
    }

    /// A world point in view points, or nil behind the eye.
    func project(_ w: SIMD3<Double>, in size: CGSize) -> CGPoint? {
        let (r, u, f) = basis
        let d = w - eye
        let z = simd_dot(d, f)
        guard z > 1e-6 else { return nil }
        let h = tan(fieldOfView / 2)
        let aspect = Double(size.width / max(size.height, 1))
        let x = simd_dot(d, r) / (z * h * aspect)
        let y = simd_dot(d, u) / (z * h)
        return CGPoint(x: (x + 1) / 2 * Double(size.width), y: (1 - y) / 2 * Double(size.height))
    }

    /// How many millimetres one view point covers at the target.
    func millimetresPerPoint(viewHeight: Double) -> Double {
        2 * distance * tan(fieldOfView / 2) / max(viewHeight, 1)
    }
}

/// A float matrix from rows computed in doubles (the camera works in doubles so large parts
/// keep their precision; the GPU takes floats).
private func floatMatrix(rows: [SIMD4<Double>]) -> simd_float4x4 {
    simd_float4x4(rows: rows.map { SIMD4<Float>($0) })
}
