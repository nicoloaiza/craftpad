import simd

/// A sketch plane in world millimetres, as SolidCraft defines it
/// (skills/solidcraft-modeling/reference.md, "Sketch planes").
struct SketchPlane: Equatable {
    var origin: SIMD3<Double>
    var xDir: SIMD3<Double>
    var yDir: SIMD3<Double>
    /// The name SolidCraft knows a standard plane by; nil for a plane on a face.
    var standardName: String?
    /// For a plane on a face: the picked point, so SolidCraft attaches the sketch to the face
    /// and it follows the face when earlier features change.
    var facePoint: SIMD3<Double>? = nil

    var normal: SIMD3<Double> { simd_normalize(simd_cross(xDir, yDir)) }

    static let xy = SketchPlane(origin: .zero, xDir: [1, 0, 0], yDir: [0, 1, 0], standardName: "XY")
    /// XZ's sketch y is world -Z, so its normal (x × y) is +Y.
    static let xz = SketchPlane(origin: .zero, xDir: [1, 0, 0], yDir: [0, 0, -1], standardName: "XZ")
    static let yz = SketchPlane(origin: .zero, xDir: [0, 1, 0], yDir: [0, 0, 1], standardName: "YZ")

    /// A plane on a picked flat face: the tap point as origin, axes in the face.
    static func onFace(point: SIMD3<Double>, normal: SIMD3<Double>) -> SketchPlane {
        let n = simd_normalize(normal)
        // World Z projected into the face is the most natural "up"; for a face facing up or
        // down, world Y is.
        let up: SIMD3<Double> = abs(n.z) > 0.9 ? [0, 1, 0] : [0, 0, 1]
        let y = simd_normalize(up - simd_dot(up, n) * n)
        let x = simd_normalize(simd_cross(y, n))
        return SketchPlane(origin: point, xDir: x, yDir: y, standardName: nil, facePoint: point)
    }

    /// The `plane` parameter of `sketch.create`.
    var commandValue: Any {
        if let standardName { return standardName }
        if let facePoint { return ["face": array(facePoint)] }
        return ["origin": array(origin), "x_dir": array(xDir), "y_dir": array(yDir)]
    }

    func world(_ p: SIMD2<Double>) -> SIMD3<Double> { origin + p.x * xDir + p.y * yDir }

    func local(_ w: SIMD3<Double>) -> SIMD2<Double> {
        let d = w - origin
        return [simd_dot(d, xDir), simd_dot(d, yDir)]
    }

    /// Where a ray meets the plane, if it does in front of the eye.
    func intersect(_ ray: Ray) -> SIMD3<Double>? {
        let n = normal
        let denom = simd_dot(n, ray.direction)
        guard abs(denom) > 1e-9 else { return nil }
        let t = simd_dot(origin - ray.origin, n) / denom
        return t > 0 ? ray.origin + t * ray.direction : nil
    }

    private func array(_ v: SIMD3<Double>) -> [Double] { [v.x, v.y, v.z] }
}

struct Ray {
    var origin: SIMD3<Double>
    var direction: SIMD3<Double>
}
