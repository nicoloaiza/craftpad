import CoreGraphics
import CryptoKit
import UIKit
import simd

/// Loads and caches the preview image of a design file, rendered off the main thread.
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private let cache = NSCache<NSString, UIImage>()
    /// Drawing a preview opens the design, so it needs the engine's deep stack (see EngineWorker).
    private let queue = EngineWorker(name: "craftpad.project-thumbnails", qos: .utility)
    private let guardrail = ThumbnailGuard()
    /// Kept between launches, so Home does not open every design again to draw its card.
    private let store = ThumbnailStore()
    private let lock = NSLock()
    private var inFlight: [String: [(UIImage?) -> Void]] = [:]
    private var failed = Set<String>()

    private init() {
        cache.countLimit = 60
    }

    private static func key(_ url: URL, _ modified: Date?) -> String {
        "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)"
    }

    func cached(for url: URL, modified: Date?) -> UIImage? {
        cache.object(forKey: Self.key(url, modified) as NSString)
    }

    /// Calls `completion` on the main thread with the preview (nil when the file can't be read).
    func load(for url: URL, modified: Date?, completion: @escaping (UIImage?) -> Void) {
        let key = Self.key(url, modified)
        if let image = cache.object(forKey: key as NSString) {
            completion(image)
            return
        }
        lock.lock()
        if failed.contains(key) {
            lock.unlock()
            completion(nil)
            return
        }
        if inFlight[key] != nil {
            inFlight[key]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[key] = [completion]
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            var drawn = self.store.image(key).map(ProjectThumbnail.Outcome.image)
            if drawn == nil {
                drawn = self.guardrail.run(key) { ProjectThumbnail.render(url) }
                if case .image(let image)? = drawn { self.store.save(image, key) }
            }
            let outcome = drawn ?? .undrawable
            var image: UIImage?
            if case .image(let made) = outcome { image = made }
            if image == nil { CraftLog.io.warning("No thumbnail for \(url.lastPathComponent, privacy: .public)") }
            DispatchQueue.main.async {
                if let image {
                    self.cache.setObject(image, forKey: key as NSString)
                }
                self.lock.lock()
                let callbacks = self.inFlight.removeValue(forKey: key) ?? []
                // A file that could not be read (still coming down from iCloud, say) is tried again.
                if case .undrawable = outcome { self.failed.insert(key) }
                self.lock.unlock()
                for callback in callbacks { callback(image) }
            }
        }
    }

    func image(for url: URL, modified: Date?) async -> UIImage? {
        await withCheckedContinuation { continuation in
            load(for: url, modified: modified) { continuation.resume(returning: $0) }
        }
    }
}

/// Keeps a design whose preview ends the app from ending it at every launch: a mark is left on
/// disk while one is drawn. A mark found later is not proof (the app may just have been closed
/// at that moment), but a design marked twice gets no preview until its file changes.
final class ThumbnailGuard {
    private let file: URL
    /// How many times each design was left half drawn.
    private var unfinished: [String: Int]

    /// Used from the thumbnails' own thread only.
    init(folder: URL? = nil) {
        let dir = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        file = dir.appendingPathComponent("miniaturas-pendientes.json")
        unfinished = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))) ?? [:]
    }

    func run<T>(_ key: String, _ draw: () -> T?) -> T? {
        guard unfinished[key, default: 0] < 2 else { return nil }
        unfinished[key, default: 0] += 1
        write()
        defer { unfinished[key] = nil; write() }
        return draw()
    }

    private func write() {
        if unfinished.isEmpty { try? FileManager.default.removeItem(at: file); return }
        try? JSONEncoder().encode(unfinished).write(to: file, options: .atomic)
    }
}

/// The previews on disk, in Caches: one PNG per design and date, so a saved design gets a new one.
/// Used from the thumbnails' own thread only.
final class ThumbnailStore {
    private let folder: URL
    private let limit: Int

    init(folder: URL? = nil, limit: Int = 300) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.folder = folder ?? caches.appendingPathComponent("miniaturas-v1", isDirectory: true)
        self.limit = limit
    }

    private func file(_ key: String) -> URL {
        // Without the app's container, whose path changes with an update.
        let own = key.replacingOccurrences(of: NSHomeDirectory(), with: "")
        let name = SHA256.hash(data: Data(own.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".png")
    }

    func image(_ key: String) -> UIImage? {
        guard let data = try? Data(contentsOf: file(key)) else { return nil }
        return UIImage(data: data)?.preparingForDisplay()
    }

    func save(_ image: UIImage, _ key: String) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try image.pngData()?.write(to: file(key), options: .atomic)
            prune()
        } catch {
            CraftLog.io.warning("Thumbnail not kept: \(String(describing: error), privacy: .public)")
        }
    }

    /// The oldest go first once there are too many: earlier dates of a design, or deleted ones.
    private func prune() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        guard files.count > limit else { return }
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        for old in files.map({ ($0, date($0)) }).sorted(by: { $0.1 < $1.1 }).prefix(files.count - limit) {
            try? FileManager.default.removeItem(at: old.0)
        }
    }
}

/// Draws a small preview of a `.sc` design with Core Graphics: the bodies shaded and edged like
/// the viewport, or the sketch curves for a sketch-only design.
enum ProjectThumbnail {
    static let size = CGSize(width: 480, height: 300)

    enum Outcome {
        case image(UIImage)
        /// The design itself has no preview: too big, or the engine cannot open or mesh it.
        case undrawable
        /// The file could not be read this time.
        case unreadable
    }

    static func render(_ url: URL) -> Outcome {
        // Huge designs are not loaded just to draw a card.
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let bytes = values.fileSize, bytes > 120_000_000 { return .undrawable }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        // A failure here is not an empty design: no picture, rather than a wrong one.
        guard let engine = try? CraftEngine.openDesign(bytes: data),
              let meshes = try? engine.displayMeshes(),
              let timeline = try? engine.timeline() else { return .undrawable }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext
            drawBackground(ctx)
            if !meshes.isEmpty {
                draw(meshes: meshes, in: ctx)
            } else {
                drawSketches(engine: engine, timeline: timeline, in: ctx)
            }
        }
        return .image(image)
    }

    // MARK: - Background

    private static func drawBackground(_ ctx: CGContext) {
        let colors = [
            UIColor(red: 0.95, green: 0.96, blue: 0.97, alpha: 1).cgColor,
            UIColor(red: 0.88, green: 0.90, blue: 0.92, alpha: 1).cgColor,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        } else {
            ctx.setFillColor(UIColor(white: 0.93, alpha: 1).cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        // A faint grid, as under the viewport's ground plane.
        ctx.setStrokeColor(UIColor(white: 0.45, alpha: 0.10).cgColor)
        ctx.setLineWidth(1)
        for x in stride(from: 0.0, through: size.width, by: 24.0) {
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: size.height))
        }
        for y in stride(from: 0.0, through: size.height, by: 24.0) {
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: size.width, y: y))
        }
        ctx.strokePath()
    }

    private static func drawPlaceholderIcon(_ ctx: CGContext) {
        let config = UIImage.SymbolConfiguration(pointSize: 64, weight: .light)
        guard let symbol = UIImage(systemName: "cube.transparent", withConfiguration: config)?
            .withTintColor(UIColor(white: 0.45, alpha: 0.55), renderingMode: .alwaysOriginal) else { return }
        let rect = CGRect(x: (size.width - symbol.size.width) / 2,
                          y: (size.height - symbol.size.height) / 2,
                          width: symbol.size.width, height: symbol.size.height)
        symbol.draw(in: rect)
    }

    private static func camera(fitting lo: SIMD3<Double>, _ hi: SIMD3<Double>) -> OrbitCamera {
        var camera = OrbitCamera()
        camera.yaw = -.pi / 4
        camera.pitch = .pi / 6
        camera.fit(min: lo, max: hi)
        // Leave a little air around the piece, like the viewport's fit.
        camera.distance *= 1.08
        return camera
    }

    // MARK: - Bodies

    private static func draw(meshes: [BodyMesh], in ctx: CGContext) {
        var lo = SIMD3<Double>(repeating: .infinity)
        var hi = SIMD3<Double>(repeating: -.infinity)
        for mesh in meshes {
            var i = 0
            while i + 2 < mesh.positions.count {
                let p = SIMD3<Double>(Double(mesh.positions[i]), Double(mesh.positions[i + 1]), Double(mesh.positions[i + 2]))
                if p.x.isFinite, p.y.isFinite, p.z.isFinite {
                    lo = simd_min(lo, p)
                    hi = simd_max(hi, p)
                }
                i += 3
            }
        }
        guard lo.x.isFinite, hi.x.isFinite else {
            drawPlaceholderIcon(ctx)
            return
        }
        let camera = camera(fitting: lo, hi)
        let eye = camera.eye
        let key = simd_normalize(SIMD3<Double>(0.4, 0.3, 1.0))
        let triangleCount = meshes.reduce(0) { $0 + $1.indices.count / 3 }

        if triangleCount <= 10_000 {
            var triangles: [(depth: Double, color: UIColor, a: CGPoint, b: CGPoint, c: CGPoint)] = []
            triangles.reserveCapacity(min(triangleCount, 10_000))
            for mesh in meshes {
                let vertices = vertices(of: mesh)
                let screen = vertices.map { camera.project($0, in: size) }
                let base = baseColor(of: mesh)
                let alpha = CGFloat(max(0.35, min(1.0, mesh.opacity)))
                var t = 0
                while t + 2 < mesh.indices.count {
                    defer { t += 3 }
                    let ia = Int(mesh.indices[t]), ib = Int(mesh.indices[t + 1]), ic = Int(mesh.indices[t + 2])
                    guard ia < vertices.count, ib < vertices.count, ic < vertices.count,
                          let a = screen[ia], let b = screen[ib], let c = screen[ic] else { continue }
                    let pa = vertices[ia], pb = vertices[ib], pc = vertices[ic]
                    let normalRaw = simd_cross(pb - pa, pc - pa)
                    let length = simd_length(normalRaw)
                    guard length > 1e-12 else { continue }
                    var normal = normalRaw / length
                    let centre = (pa + pb + pc) / 3
                    let toEye = simd_normalize(eye - centre)
                    if simd_dot(normal, toEye) < 0 { normal = -normal }
                    let diffuse = 0.55 * max(simd_dot(normal, toEye), 0) + 0.35 * max(simd_dot(normal, key), 0) + 0.18
                    let half = simd_normalize(toEye + key)
                    let specular = 0.16 * pow(max(simd_dot(normal, half), 0), 40)
                    let shaded = UIColor(red: min(1, CGFloat(base.x * diffuse + specular)),
                                         green: min(1, CGFloat(base.y * diffuse + specular)),
                                         blue: min(1, CGFloat(base.z * diffuse + specular)),
                                         alpha: alpha)
                    triangles.append((simd_distance(centre, eye), shaded, a, b, c))
                }
            }
            // Painter's algorithm: far triangles first.
            triangles.sort { $0.depth > $1.depth }
            ctx.setLineJoin(.round)
            for tri in triangles {
                let path = CGMutablePath()
                path.move(to: tri.a)
                path.addLine(to: tri.b)
                path.addLine(to: tri.c)
                path.closeSubpath()
                ctx.addPath(path)
                ctx.setFillColor(tri.color.cgColor)
                ctx.setStrokeColor(tri.color.cgColor)
                ctx.setLineWidth(0.6)
                ctx.drawPath(using: .fillStroke)
            }
        }

        // Edges over the faces.
        ctx.setStrokeColor(UIColor(red: 0.12, green: 0.13, blue: 0.15, alpha: 0.82).cgColor)
        ctx.setLineWidth(1.0)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        var drawnSegments = 0
        for mesh in meshes {
            let pts = mesh.edgePoints
            let starts = mesh.edgeStarts.map(Int.init) + [pts.count / 3]
            for e in 0..<max(starts.count - 1, 0) {
                var k = starts[e]
                var hasPoint = false
                ctx.beginPath()
                while k < starts[e + 1], k * 3 + 2 < pts.count, drawnSegments < 40_000 {
                    let p = SIMD3<Double>(Double(pts[k * 3]), Double(pts[k * 3 + 1]), Double(pts[k * 3 + 2]))
                    if let screen = camera.project(p, in: size) {
                        if hasPoint { ctx.addLine(to: screen) } else { ctx.move(to: screen); hasPoint = true }
                    } else {
                        hasPoint = false
                    }
                    k += 1
                    drawnSegments += 1
                }
                ctx.strokePath()
            }
        }
    }

    private static func vertices(of mesh: BodyMesh) -> [SIMD3<Double>] {
        var out: [SIMD3<Double>] = []
        out.reserveCapacity(mesh.positions.count / 3)
        var i = 0
        while i + 2 < mesh.positions.count {
            out.append(SIMD3(Double(mesh.positions[i]), Double(mesh.positions[i + 1]), Double(mesh.positions[i + 2])))
            i += 3
        }
        return out
    }

    private static func baseColor(of mesh: BodyMesh) -> SIMD3<Double> {
        guard mesh.color.count >= 3 else { return SIMD3(0.72, 0.74, 0.77) }
        return SIMD3(Double(mesh.color[0]), Double(mesh.color[1]), Double(mesh.color[2]))
    }

    // MARK: - Sketch-only designs

    private static func drawSketches(engine: CraftEngine, timeline: [TimelineItem], in ctx: CGContext) {
        var pairs: [(SIMD3<Double>, SIMD3<Double>)] = []
        var plane: SketchPlane?
        for item in timeline where item.kind == "Sketch" && !item.suppressed {
            let json = "{\"sketch\": \(item.id)}"
            guard let text = try? engine.execute(command: "sketch.inspect", paramsJson: json),
                  let geometry = SketchGeometry(inspectReply: text, lines: try? engine.sketchCurves(sketch: item.id)) else { continue }
            if plane == nil { plane = geometry.plane }
            var i = 0
            while i + 1 < geometry.segments.count {
                pairs.append((SIMD3<Double>(geometry.segments[i]), SIMD3<Double>(geometry.segments[i + 1])))
                i += 2
            }
        }
        guard !pairs.isEmpty, let plane else {
            drawPlaceholderIcon(ctx)
            return
        }
        var lo = SIMD3<Double>(repeating: .infinity)
        var hi = SIMD3<Double>(repeating: -.infinity)
        for (a, b) in pairs {
            lo = simd_min(lo, simd_min(a, b))
            hi = simd_max(hi, simd_max(a, b))
        }
        guard lo.x.isFinite, hi.x.isFinite else {
            drawPlaceholderIcon(ctx)
            return
        }
        var camera = camera(fitting: lo, hi)
        let fitted = camera.distance
        camera.face(plane)
        camera.target = (lo + hi) / 2
        camera.distance = fitted

        ctx.setStrokeColor(UIColor(red: 0.05, green: 0.35, blue: 0.85, alpha: 1).cgColor)
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        var last: CGPoint?
        for (a, b) in pairs {
            guard let sa = camera.project(a, in: size), let sb = camera.project(b, in: size) else {
                last = nil
                continue
            }
            // Continue the subpath only where the previous segment ended here; otherwise move.
            if let previous = last, hypot(previous.x - sa.x, previous.y - sa.y) < 0.75 {
                ctx.addLine(to: sb)
            } else {
                ctx.move(to: sa)
                ctx.addLine(to: sb)
            }
            last = sb
        }
        ctx.strokePath()
    }
}
