import MetalKit
import simd

/// Must match `Uniforms` in Shaders.metal.
private struct Uniforms {
    var viewProjection: simd_float4x4
    var eye: SIMD4<Float>
    var color: SIMD4<Float>
    var highlight: SIMD4<Float>
    /// Vista de sección: only where dot(xyz, p) <= w is drawn; (0, 0, 0, 1) draws everything.
    var clip: SIMD4<Float>
    var depthBias: Float
    /// How many picked faces of the body are in the `selectedFaces` buffer (buffer 2).
    var selectedCount: UInt32
}

/// One body on the GPU.
struct GPUBody {
    let name: String
    let vertices: MTLBuffer
    let indices: MTLBuffer
    let indexCount: Int
    let edges: MTLBuffer?
    let edgeVertexCount: Int
    let color: SIMD4<Float>
    /// Centre of the body's bounds, to draw see-through bodies from the farthest to the nearest.
    let center: SIMD3<Float>
    /// World bounds of the uploaded mesh, reused to compute the whole scene's bounds.
    let bounds: (SIMD3<Double>, SIMD3<Double>)
    /// Fingerprint of the mesh these buffers were built from, to reuse them when unchanged.
    let fingerprint: UInt64
}

/// Draws bodies, their edges, the active sketch and the stroke in progress.
final class ViewportRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let bodyPipeline: MTLRenderPipelineState
    private let linePipeline: MTLRenderPipelineState
    private let depthOn: MTLDepthStencilState
    private let depthOff: MTLDepthStencilState
    /// Depth test without writing: see-through bodies must not hide each other.
    private let depthReadOnly: MTLDepthStencilState
    /// Region fills: triangles fanned from a point inside flip the stencil, so each pixel ends
    /// up odd only inside the region (holes included), whatever order the boundary comes in;
    /// the cover pass then colours the odd pixels and clears them.
    private let fanPipeline: MTLRenderPipelineState
    private let stencilFlip: MTLDepthStencilState
    private let stencilCover: MTLDepthStencilState
    /// Vista de sección: a body's hidden-side-cut parity into the stencil, then the cap where
    /// it is odd (and in front), clearing it as it goes.
    private let bodyStencilPipeline: MTLRenderPipelineState
    private let capPipeline: MTLRenderPipelineState
    private let capCover: MTLDepthStencilState
    /// Imágenes de referencia: textured quads, see-through by their opacity.
    private let imagePipeline: MTLRenderPipelineState
    private let textureLoader: MTKTextureLoader
    /// Each picture's texture by canvas id, kept while its bytes stay the same (`key`).
    private var imageTextures: [String: (key: UInt64, texture: MTLTexture)] = [:]
    /// The reference images to draw: corners bl, br, tr, tl in the world, and opacity.
    var referenceImages: [(id: String, corners: [SIMD3<Float>], opacity: Float, highlighted: Bool)] = []
    /// The cut plane (normal, w), or nil for the whole model.
    var clipPlane: SIMD4<Float>?
    private var bodies: [GPUBody] = []
    /// The model as the open tool would leave it; drawn instead of `bodies` while set.
    private var previewBodies: [GPUBody]?
    /// The uploaded meshes' bounding box, for "fit view".
    private(set) var bounds: (SIMD3<Double>, SIMD3<Double>)?
    /// Called on the main thread when the first meshes' bounds arrive, for framing the view.
    var onFirstBounds: ((SIMD3<Double>, SIMD3<Double>) -> Void)?

    /// GPU buffers are built on this queue; only the finished `GPUBody` array is applied on main.
    private let buildQueue = DispatchQueue(label: "solidcraft.render.build", qos: .userInitiated)
    /// The view to redraw once a background build has been applied on the main thread.
    private weak var redrawTarget: MTKView?
    private var meshRequest = 0
    private var previewRequest = 0
    /// A tiny always-bound buffer for faces when a body has no picked faces.
    private let emptyFaceBuffer: MTLBuffer
    /// Picked face ids per body, rebuilt only when the selection changes.
    private var faceBuffers: [String: MTLBuffer] = [:]
    private var faceCounts: [String: UInt32] = [:]

    // Frame scratch buffers: drawLines/drawTriangles/fill reuse a small ring of buffers instead
    // of allocating an MTLBuffer every call. Three frames in flight at most; a semaphore guards
    // a slot from being overwritten while the GPU still reads it.
    private let inFlight = DispatchSemaphore(value: 3)
    private var frameSlot = 0
    private var scratchPools: [[MTLBuffer]] = [[], [], []]
    private var scratchCursor = [0, 0, 0]
    private var currentSlot = 0

    var camera = OrbitCamera()
    /// Pairs of world points: the active sketch's curves.
    var sketchSegments: [SIMD3<Float>] = []
    /// Pairs of world points: finished sketches, and the selected one drawn over them.
    var finishedSketchSegments: [SIMD3<Float>] = []
    var selectedSketchSegments: [SIMD3<Float>] = []
    /// Pairs of world points: the stroke the Pencil is drawing now, and the hover cursor.
    var previewSegments: [SIMD3<Float>] = []
    /// Pairs of world points: the open tool's 3D arrow.
    var handleSegments: [SIMD3<Float>] = []
    /// Coloured lines on top of everything: measures, construction and turn guides.
    /// Drawn as bands a few points wide, so they read at a glance.
    var gizmoLines: [(points: [SIMD3<Float>], color: SIMD4<Float>)] = []
    /// Thin lines over everything: the sketch analyses (curvature combs).
    var analysisLines: [(points: [SIMD3<Float>], color: SIMD4<Float>)] = []
    /// The tool's 3D arrow (extrude, fillet/chamfer…): a solid shaded arrow, always on top.
    var handleArrow: (base: SIMD3<Double>, tip: SIMD3<Double>, direction: SIMD3<Double>)?
    /// Mover's arrows, one per axis (the one in hand bigger).
    var gizmoArrows: [(base: SIMD3<Double>, tip: SIMD3<Double>, direction: SIMD3<Double>, color: SIMD4<Float>, active: Bool)] = []
    /// Every arrow's orange, and in hand. Brighter than a body of the same colour: the lighting
    /// is made for grey parts.
    static let arrowColor = SIMD4<Float>(1.25, 0.62, 0.10, 1)
    static let activeArrowColor = SIMD4<Float>(1.25, 0.82, 0.30, 1)
    /// Round bars along a curve with cone heads: the turn arrows and rings, lit and outlined
    /// like the straight arrows. Sizes in points on screen.
    struct CurvedArrow {
        var path: [SIMD3<Double>]
        /// Each head: the middle of its base, and its tip.
        var heads: [(from: SIMD3<Double>, tip: SIMD3<Double>)] = []
        var color: SIMD4<Float>
        var radius = 2.8
        var headRadius = 8.0
    }
    var curvedArrows: [CurvedArrow] = []
    /// The arrow is in hand: drawn a little bigger and brighter.
    var handleActive = false
    var sketchPlane: SketchPlane?
    var selection: [Selection] = [] {
        didSet { if oldValue != selection { rebuildFaceBuffers() } }
    }
    /// Pairs of world points: curves picked in the sketch being edited.
    var selectedCurveSegments: [SIMD3<Float>] = []
    /// Picked sketch regions, filled.
    var selectedProfiles: [SketchProfile] = []

    static let sampleCount = 4

    init?(view: MTKView) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary()
        else { return nil }
        self.device = device
        self.queue = queue
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float_stencil8
        view.sampleCount = Self.sampleCount
        view.clearColor = MTLClearColor(red: 0.93, green: 0.94, blue: 0.95, alpha: 1)

        func pipeline(_ v: String, _ f: String, blend: Bool, writesColor: Bool = true) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: v)
            d.fragmentFunction = library.makeFunction(name: f)
            d.colorAttachments[0].pixelFormat = view.colorPixelFormat
            if !writesColor { d.colorAttachments[0].writeMask = [] }
            d.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            d.stencilAttachmentPixelFormat = view.depthStencilPixelFormat
            d.rasterSampleCount = Self.sampleCount
            if blend {
                let c = d.colorAttachments[0]!
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .sourceAlpha
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let body = pipeline("body_vertex", "body_fragment", blend: true),
              let line = pipeline("line_vertex", "line_fragment", blend: true),
              let fan = pipeline("line_vertex", "line_fragment", blend: false, writesColor: false),
              let bodyStencil = pipeline("body_vertex", "body_fragment", blend: false, writesColor: false),
              let cap = pipeline("line_vertex", "cap_fragment", blend: false),
              let image = pipeline("image_vertex", "image_fragment", blend: true)
        else { return nil }
        imagePipeline = image
        textureLoader = MTKTextureLoader(device: device)
        bodyStencilPipeline = bodyStencil
        capPipeline = cap
        bodyPipeline = body
        linePipeline = line
        fanPipeline = fan

        let flip = MTLDepthStencilDescriptor()
        flip.depthCompareFunction = .always
        flip.isDepthWriteEnabled = false
        let flipFace = MTLStencilDescriptor()
        flipFace.stencilCompareFunction = .always
        flipFace.depthStencilPassOperation = .invert
        flip.frontFaceStencil = flipFace
        flip.backFaceStencil = flipFace
        let cover = MTLDepthStencilDescriptor()
        cover.depthCompareFunction = .always
        cover.isDepthWriteEnabled = false
        let coverFace = MTLStencilDescriptor()
        coverFace.stencilCompareFunction = .notEqual
        coverFace.depthStencilPassOperation = .zero
        cover.frontFaceStencil = coverFace
        cover.backFaceStencil = coverFace
        let capDesc = MTLDepthStencilDescriptor()
        capDesc.depthCompareFunction = .lessEqual
        capDesc.isDepthWriteEnabled = true
        let capFace = MTLStencilDescriptor()
        capFace.stencilCompareFunction = .notEqual
        capFace.depthStencilPassOperation = .zero
        capFace.depthFailureOperation = .zero
        capDesc.frontFaceStencil = capFace
        capDesc.backFaceStencil = capFace
        guard let stencilFlip = device.makeDepthStencilState(descriptor: flip),
              let stencilCover = device.makeDepthStencilState(descriptor: cover),
              let capCover = device.makeDepthStencilState(descriptor: capDesc)
        else { return nil }
        self.capCover = capCover
        self.stencilFlip = stencilFlip
        self.stencilCover = stencilCover

        let on = MTLDepthStencilDescriptor()
        on.depthCompareFunction = .lessEqual
        on.isDepthWriteEnabled = true
        let off = MTLDepthStencilDescriptor()
        off.depthCompareFunction = .always
        off.isDepthWriteEnabled = false
        let readOnly = MTLDepthStencilDescriptor()
        readOnly.depthCompareFunction = .lessEqual
        readOnly.isDepthWriteEnabled = false
        guard let depthOn = device.makeDepthStencilState(descriptor: on),
              let depthOff = device.makeDepthStencilState(descriptor: off),
              let depthReadOnly = device.makeDepthStencilState(descriptor: readOnly),
              let emptyFace = device.makeBuffer(length: 16, options: .storageModeShared)
        else { return nil }
        self.depthOn = depthOn
        self.depthOff = depthOff
        self.depthReadOnly = depthReadOnly
        self.emptyFaceBuffer = emptyFace
        self.redrawTarget = view
        super.init()
    }

    /// Rebuilds the per-body picked-face buffers only when the selection changed.
    private func rebuildFaceBuffers() {
        var byBody: [String: [UInt32]] = [:]
        for s in selection {
            if case .face(let body, let face, _, _) = s, face != UInt32.max {
                byBody[body, default: []].append(face)
            }
        }
        var buffers: [String: MTLBuffer] = [:]
        var counts: [String: UInt32] = [:]
        for (body, faces) in byBody where !faces.isEmpty {
            guard let buf = device.makeBuffer(length: max(faces.count * 4, 4), options: .storageModeShared) else { continue }
            faces.withUnsafeBytes { raw in
                if let base = raw.baseAddress { buf.contents().copyMemory(from: base, byteCount: faces.count * 4) }
            }
            buffers[body] = buf
            counts[body] = UInt32(faces.count)
        }
        faceBuffers = buffers
        faceCounts = counts
    }

    /// Uploads new meshes on the background build queue; unchanged bodies reuse their GPU
    /// buffers. Bounds and the body list are applied on the main thread when ready.
    func setMeshes(_ meshes: [BodyMesh]) {
        meshRequest += 1
        let generation = meshRequest
        let previous = Dictionary(uniqueKeysWithValues: bodies.map { ($0.name, $0) })
        let device = self.device
        buildQueue.async { [weak self] in
            let (made, box) = Self.makeBodies(meshes, device: device, reusing: previous)
            DispatchQueue.main.async {
                guard let self, generation == self.meshRequest else { return }
                let first = self.bounds == nil
                self.bodies = made
                // None once the last body is gone: framing must not aim at a deleted one.
                self.bounds = box
                if first, let box { self.onFirstBounds?(box.0, box.1) }
                self.redrawTarget?.setNeedsDisplay()
            }
        }
    }

    /// The open tool's result, or nil to show the model as it is. Building the preview's GPU
    /// buffers happens off the main thread; an older preview is kept until the new one is ready.
    func setPreview(_ meshes: [BodyMesh]?) {
        previewRequest += 1
        let generation = previewRequest
        guard let meshes else {
            previewBodies = nil
            return
        }
        let previous = Dictionary(uniqueKeysWithValues: (previewBodies ?? []).map { ($0.name, $0) })
        let device = self.device
        buildQueue.async { [weak self] in
            let (made, _) = Self.makeBodies(meshes, device: device, reusing: previous)
            DispatchQueue.main.async {
                guard let self, generation == self.previewRequest else { return }
                self.previewBodies = made
                self.redrawTarget?.setNeedsDisplay()
            }
        }
    }

    /// Builds the GPU buffers for `meshes`, reusing `previous` for every body whose mesh is
    /// unchanged. Vertices are split per (vertex, face) so a vertex shared by several faces
    /// carries the right face id for the highlight. Safe to call off the main thread.
    static func makeBodies(_ meshes: [BodyMesh], device: MTLDevice,
                                   reusing previous: [String: GPUBody]) -> ([GPUBody], (SIMD3<Double>, SIMD3<Double>)?) {
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        let made: [GPUBody] = meshes.compactMap { mesh in
            if let old = previous[mesh.name], old.fingerprint == mesh.fingerprint {
                lo = simd_min(lo, old.bounds.0)
                hi = simd_max(hi, old.bounds.1)
                return old
            }
            let count = mesh.positions.count / 3
            guard count > 0, !mesh.indices.isEmpty else { return nil }
            let triCount = min(mesh.triangleFaces.count, mesh.indices.count / 3)
            guard triCount > 0 else { return nil }
            var interleaved = [Float]()
            interleaved.reserveCapacity(triCount * 3 * 7)
            var newIndices = [UInt32]()
            newIndices.reserveCapacity(triCount * 3)
            // Keyed by (original vertex, face): shared corners get one vertex per face.
            var cornerIndex: [CornerKey: UInt32] = [:]
            var sum = SIMD3<Double>.zero
            var bodyLo = SIMD3<Double>(repeating: .infinity)
            var bodyHi = SIMD3<Double>(repeating: -.infinity)
            var used = 0
            for t in 0..<triCount {
                let i0 = Int(mesh.indices[t * 3]), i1 = Int(mesh.indices[t * 3 + 1]), i2 = Int(mesh.indices[t * 3 + 2])
                // Hostile/broken meshes must not index past the position buffer.
                guard i0 >= 0, i1 >= 0, i2 >= 0, i0 < count, i1 < count, i2 < count else { continue }
                let face = mesh.triangleFaces[t]
                for i in [i0, i1, i2] {
                    let key = CornerKey(vertex: i, face: face)
                    if let existing = cornerIndex[key] {
                        newIndices.append(existing)
                        continue
                    }
                    guard interleaved.count / 7 < Int(UInt32.max) else { continue }
                    let index = UInt32(interleaved.count / 7)
                    cornerIndex[key] = index
                    let p = SIMD3<Double>(Double(mesh.positions[i * 3]), Double(mesh.positions[i * 3 + 1]), Double(mesh.positions[i * 3 + 2]))
                    bodyLo = simd_min(bodyLo, p)
                    bodyHi = simd_max(bodyHi, p)
                    sum += p
                    used += 1
                    interleaved.append(contentsOf: mesh.positions[(i * 3)..<(i * 3 + 3)])
                    if mesh.normals.count >= i * 3 + 3 {
                        interleaved.append(contentsOf: mesh.normals[(i * 3)..<(i * 3 + 3)])
                    } else {
                        interleaved.append(contentsOf: [0, 0, 1])
                    }
                    interleaved.append(Float(face))
                    newIndices.append(index)
                }
            }
            lo = simd_min(lo, bodyLo)
            hi = simd_max(hi, bodyHi)
            guard used > 0, bodyLo.x.isFinite, bodyHi.x.isFinite, !newIndices.isEmpty,
                  let vb = device.makeBuffer(bytes: interleaved, length: interleaved.count * 4),
                  let ib = device.makeBuffer(bytes: newIndices, length: newIndices.count * 4)
            else { return nil }
            let edgeLines = Self.lineList(points: mesh.edgePoints, starts: mesh.edgeStarts)
            let eb = edgeLines.isEmpty ? nil : device.makeBuffer(bytes: edgeLines, length: edgeLines.count * 4)
            let c = mesh.color.count >= 3 ? SIMD3<Float>(mesh.color[0], mesh.color[1], mesh.color[2]) : [0.72, 0.74, 0.77]
            return GPUBody(name: mesh.name, vertices: vb, indices: ib, indexCount: newIndices.count,
                           edges: eb, edgeVertexCount: edgeLines.count / 3, color: SIMD4(c, mesh.opacity),
                           center: SIMD3<Float>(sum / Double(used)), bounds: (bodyLo, bodyHi),
                           fingerprint: mesh.fingerprint)
        }
        return (made, lo.x.isFinite ? (lo, hi) : nil)
    }

    private struct CornerKey: Hashable {
        let vertex: Int
        let face: UInt32
    }

    /// Polylines as a line list (two points per segment).
    private static func lineList(points: [Float], starts: [UInt32]) -> [Float] {
        let n = points.count / 3
        let bounds = starts.map { min(max(Int($0), 0), n) } + [n]
        var out = [Float]()
        for e in 0..<max(bounds.count - 1, 0) {
            var k = bounds[e]
            while k + 1 < bounds[e + 1], (k + 1) * 3 + 2 < points.count {
                guard k >= 0, k * 3 + 2 < points.count else { break }
                out.append(contentsOf: points[(k * 3)..<(k * 3 + 3)])
                out.append(contentsOf: points[((k + 1) * 3)..<((k + 1) * 3 + 3)])
                k += 1
            }
        }
        return out
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let enc = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        // One of three scratch-buffer slots, only after the GPU finished with it three frames ago.
        inFlight.wait()
        currentSlot = frameSlot
        frameSlot = (frameSlot + 1) % 3
        scratchCursor[currentSlot] = 0
        let semaphore = inFlight
        buffer.addCompletedHandler { _ in semaphore.signal() }
        let size = view.bounds.size
        let vp = camera.projectionMatrix(aspect: Double(size.width / max(size.height, 1))) * camera.viewMatrix()
        let e = camera.eye
        var u = Uniforms(viewProjection: vp, eye: SIMD4(Float(e.x), Float(e.y), Float(e.z), 1),
                         color: .zero, highlight: SIMD4(0.10, 0.45, 0.95, 1), clip: Self.noClip, depthBias: 0, selectedCount: 0)
        let cut = clipPlane
        u.clip = cut ?? Self.noClip

        // Bodies: opaque first, see-through after, so glass shows what is behind it.
        enc.setDepthStencilState(depthOn)
        enc.setRenderPipelineState(bodyPipeline)
        enc.setCullMode(.none)
        // With a preview, the result is drawn and the model as it is shows through faintly, so
        // what the tool adds or removes is plain to see.
        let preview = previewBodies
        var drawn: [(GPUBody, SIMD4<Float>)] = []
        if let preview {
            drawn = preview.map { b in (b, SIMD4(simd_mix(SIMD3(b.color.x, b.color.y, b.color.z), SIMD3(0.98, 0.62, 0.25), SIMD3(repeating: 0.35)), b.color.w)) }
            drawn += bodies.map { b in (b, SIMD4(b.color.x, b.color.y, b.color.z, 0.18)) }
        } else {
            // A picked body is tinted all over.
            drawn = bodies.map { b in
                guard selection.contains(.body(name: b.name)) else { return (b, b.color) }
                let tint = simd_mix(SIMD3(b.color.x, b.color.y, b.color.z), SIMD3<Float>(0.10, 0.45, 0.95), SIMD3(repeating: 0.45))
                return (b, SIMD4(tint, b.color.w))
            }
        }
        // Opaque bodies first (writing depth). See-through bodies after, farthest first, with
        // depth read-only so one glass body never hides another behind it.
        let opaque = drawn.filter { $0.1.w >= 0.999 }
        let glass = drawn.filter { $0.1.w < 0.999 }.sorted {
            simd_distance(SIMD3<Double>($0.0.center), e) > simd_distance(SIMD3<Double>($1.0.center), e)
        }
        // Faces drawn a pixel's worth of their own slope further back, so the lines on them show
        // whole without the lines having to come much closer (see `lineBias`).
        enc.setDepthBias(0, slopeScale: 1.5, clamp: 5e-5)
        for (group, state) in [(opaque, depthOn), (glass, depthReadOnly)] {
            enc.setDepthStencilState(state)
            for (body, color) in group {
                u.color = color
                u.selectedCount = faceCounts[body.name] ?? 0
                enc.setVertexBuffer(body.vertices, offset: 0, index: 0)
                enc.setVertexBuffer(faceBuffers[body.name] ?? emptyFaceBuffer, offset: 0, index: 2)
                enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: body.indexCount, indexType: .uint32,
                                          indexBuffer: body.indices, indexBufferOffset: 0)
            }
            if cut != nil, state === depthOn { drawCaps(opaque, enc, &u) }
        }

        enc.setDepthBias(0, slopeScale: 0, clamp: 0)

        // Edges, a hair in front of their faces.
        enc.setDepthStencilState(depthOn)
        enc.setRenderPipelineState(linePipeline)
        u.selectedCount = 0
        u.depthBias = Self.lineBias
        u.color = SIMD4(0.12, 0.13, 0.15, 0.9)
        for body in preview ?? bodies {
            guard let edges = body.edges else { continue }
            enc.setVertexBuffer(edges, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: body.edgeVertexCount)
        }

        drawReferenceImages(enc, &u)
        u.clip = Self.noClip

        // The ground grid on XY and the axes, behind everything else: where the origin is and
        // which way is up. Hidden while sketching, where the sketch's own grid takes over.
        if sketchPlane == nil {
            u.depthBias = 0
            let (minor, major, axes) = groundGrid(viewHeight: Double(size.height))
            drawLines(minor, color: SIMD4(0.55, 0.58, 0.62, 0.18), enc, &u)
            drawLines(major, color: SIMD4(0.50, 0.53, 0.58, 0.40), enc, &u)
            drawLines(Array(axes[0..<2]), color: SIMD4(0.85, 0.25, 0.25, 0.8), enc, &u)
            drawLines(Array(axes[2..<4]), color: SIMD4(0.25, 0.65, 0.30, 0.8), enc, &u)
            drawLines(Array(axes[4..<6]), color: SIMD4(0.25, 0.40, 0.90, 0.8), enc, &u)
        }

        // Finished sketches: drawn where they are, so a part in front hides them.
        u.depthBias = 2 * Self.lineBias
        u.clip = cut ?? Self.noClip
        drawLines(finishedSketchSegments, color: SIMD4(0.20, 0.30, 0.50, 0.85), enc, &u)
        u.clip = Self.noClip

        // Sketch grid, the selected and the active sketch, strokes and picked edges stay
        // visible through the part.
        enc.setDepthStencilState(depthOff)
        u.depthBias = 0
        for profile in selectedProfiles {
            fill(profile, color: SIMD4(0.10, 0.45, 0.95, 0.28), enc, &u)
        }
        enc.setDepthStencilState(depthOff)
        enc.setRenderPipelineState(linePipeline)
        drawLines(selectedSketchSegments + selectedProfiles.flatMap(\.world), color: SIMD4(0.10, 0.45, 0.95, 1), enc, &u)
        if let plane = sketchPlane {
            drawLines(gridSegments(on: plane, viewHeight: Double(size.height)), color: SIMD4(0.35, 0.45, 0.6, 0.25), enc, &u)
        }
        drawLines(sketchSegments, color: SIMD4(0.05, 0.35, 0.85, 1), enc, &u)
        drawLines(selectedCurveSegments, color: SIMD4(0.98, 0.62, 0.0, 1), enc, &u)
        for line in analysisLines { drawLines(line.points, color: line.color, enc, &u) }
        drawLines(previewSegments, color: SIMD4(0.95, 0.45, 0.05, 1), enc, &u)
        drawLines(handleSegments, color: SIMD4(0.95, 0.40, 0.05, 1), enc, &u)
        let mmpp = camera.millimetresPerPoint(viewHeight: Double(size.height))
        for line in gizmoLines {
            // A dark rim under each band keeps it apart from faces of the same colour.
            drawTriangles(bands(line.points, width: 6.5 * mmpp), color: SIMD4(0.08, 0.09, 0.10, 0.55), enc, &u)
            drawTriangles(bands(line.points, width: 4 * mmpp), color: line.color, enc, &u)
        }
        // The farthest first, as they are drawn over each other.
        let eyeAt = camera.eye
        for a in curvedArrows.sorted(by: { Self.distance($0, eyeAt) > Self.distance($1, eyeAt) }) {
            drawCurvedArrow(a, mmpp: mmpp, enc, &u)
        }
        if let arrow = handleArrow { drawArrow(arrow, mmpp: mmpp, enc, &u) }
        for a in gizmoArrows {
            drawArrow((a.base, a.tip, a.direction), mmpp: mmpp, enc, &u, color: a.color, active: a.active)
        }
        enc.setRenderPipelineState(linePipeline)
        drawLines(edgeMarkers(viewHeight: Double(size.height)), color: SIMD4(0.10, 0.45, 0.95, 1), enc, &u)

        enc.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    /// How far lines come forward, in depth-buffer units. The near plane is at 1% of the camera's
    /// distance, so this times 100 is the fraction of that distance: 0.04% (0.08 mm seen from
    /// 200 mm). At 4%, the back edges of anything thinner than 8 mm showed through its front.
    static let lineBias: Float = 4e-6

    static let noClip = SIMD4<Float>(0, 0, 0, 1)

    /// Vista de sección's caps: per opaque body, its drawn fragments flip the stencil (with no
    /// depth test, so every crossing behind each pixel counts); where the count is odd, the
    /// pixel's point on the plane is inside the body, and a big square on the plane, hatched,
    /// is drawn there (in front of what lies behind, hidden by what lies in front).
    /// Whether the picture of `id` with bytes `key` is on the GPU.
    func hasImage(_ id: String, key: UInt64) -> Bool { imageTextures[id]?.key == key }

    /// A canvas's picture as a texture, upright (EXIF turned), at most 2048 px on a side.
    func setImage(_ id: String, key: UInt64, data: Data) {
        guard let image = UIImage(data: data) else { return }
        let side = max(image.size.width, image.size.height)
        let scale = min(1, 2048 / max(side, 1))
        let size = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        // 8 bits a channel: a wide-range (16-bit float) picture is not one the loader takes.
        format.preferredRange = .standard
        let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let cg = upright.cgImage else { return }
        let texture: MTLTexture
        do {
            texture = try textureLoader.newTexture(cgImage: cg, options: [
                .origin: MTKTextureLoader.Origin.topLeft, .SRGB: false, .generateMipmaps: true,
            ])
        } catch {
            return
        }
        imageTextures[id] = (key, texture)
    }

    /// Textures of canvases no longer in the design.
    func keepImages(_ ids: Set<String>) {
        imageTextures = imageTextures.filter { ids.contains($0.key) }
    }

    private func drawReferenceImages(_ enc: MTLRenderCommandEncoder, _ u: inout Uniforms) {
        let shown = referenceImages.filter { $0.corners.count == 4 && imageTextures[$0.id] != nil }
        guard !shown.isEmpty else { return }
        // Read-only depth: a part in front hides the picture, the picture hides nothing.
        enc.setDepthStencilState(depthReadOnly)
        enc.setRenderPipelineState(imagePipeline)
        u.depthBias = Self.lineBias / 2
        for image in shown {
            guard let texture = imageTextures[image.id]?.texture else { continue }
            let c = image.corners
            let uv: [SIMD2<Float>] = [[0, 1], [1, 1], [1, 0], [0, 0]]
            var flat: [Float] = []
            for i in [0, 1, 2, 0, 2, 3] { flat += [c[i].x, c[i].y, c[i].z, uv[i].x, uv[i].y] }
            u.color = SIMD4(1, 1, 1, image.opacity)
            enc.setVertexBytes(flat, length: flat.count * MemoryLayout<Float>.stride, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentTexture(texture, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
        u.depthBias = 0
        enc.setDepthStencilState(depthOn)
        enc.setRenderPipelineState(linePipeline)
        // The one being adjusted, outlined.
        let outlined = shown.filter(\.highlighted)
        if !outlined.isEmpty {
            enc.setDepthStencilState(depthOff)
            for image in outlined {
                let c = image.corners
                drawLines([c[0], c[1], c[1], c[2], c[2], c[3], c[3], c[0]], color: SIMD4(0.10, 0.45, 0.95, 0.9), enc, &u)
            }
            enc.setDepthStencilState(depthOn)
        }
    }

    private func drawCaps(_ opaque: [(GPUBody, SIMD4<Float>)], _ enc: MTLRenderCommandEncoder, _ u: inout Uniforms) {
        guard let cut = clipPlane, let box = bounds else { return }
        let n = SIMD3<Double>(Double(cut.x), Double(cut.y), Double(cut.z))
        guard simd_length(n) > 0.5 else { return }
        let mid = (box.0 + box.1) / 2
        let centre = mid - n * (simd_dot(n, mid) - Double(cut.w))
        let helper: SIMD3<Double> = abs(n.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]
        let a = simd_normalize(simd_cross(helper, n)), b = simd_cross(n, a)
        let half = max(simd_length(box.1 - box.0), 1) * 1.5
        // In steps, with types: Xcode 16.4 gives up on the four sums in one literal.
        let ha: SIMD3<Double> = a * half, hb: SIMD3<Double> = b * half
        let low: SIMD3<Double> = centre - hb, high: SIMD3<Double> = centre + hb
        let corners: [SIMD3<Double>] = [low - ha, low + ha, high + ha, high - ha]
        var quad: [Float] = []
        for i in [0, 1, 2, 0, 2, 3] { quad += [Float(corners[i].x), Float(corners[i].y), Float(corners[i].z)] }
        guard let quadBuffer = scratchBuffer(quad) else { return }
        let keepHighlight = u.highlight
        enc.setStencilReferenceValue(0)
        for (body, color) in opaque {
            // The body's parity, clipped as drawn.
            u.clip = cut
            u.selectedCount = 0
            enc.setRenderPipelineState(bodyStencilPipeline)
            enc.setDepthStencilState(stencilFlip)
            enc.setVertexBuffer(body.vertices, offset: 0, index: 0)
            enc.setVertexBuffer(emptyFaceBuffer, offset: 0, index: 2)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: body.indexCount, indexType: .uint32,
                                      indexBuffer: body.indices, indexBufferOffset: 0)
            // The cap, in the body's colour, a little darker, with darker hatching.
            let base = SIMD3(color.x, color.y, color.z)
            u.clip = Self.noClip
            u.color = SIMD4(base * 0.78 + SIMD3(repeating: 0.04), 1)
            u.highlight = SIMD4(base * 0.42, 1)
            u.depthBias = 0
            enc.setRenderPipelineState(capPipeline)
            enc.setDepthStencilState(capCover)
            enc.setVertexBuffer(quadBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
        u.highlight = keepHighlight
        u.clip = cut
        enc.setRenderPipelineState(bodyPipeline)
    }

    /// A buffer for this frame's vertex data, taken from the current slot's reusable pool and
    /// grown only when it is too small. The slot is not reused until the GPU signals the
    /// command buffer that used it has completed.
    private func scratchBuffer(_ floats: [Float]) -> MTLBuffer? {
        guard !floats.isEmpty else { return nil }
        let slot = currentSlot
        let i = scratchCursor[slot]
        let bytes = floats.count * 4
        let buffer: MTLBuffer
        if i < scratchPools[slot].count {
            let current = scratchPools[slot][i]
            if current.length >= bytes {
                buffer = current
            } else {
                guard let bigger = device.makeBuffer(length: bytes, options: .storageModeShared) else { return nil }
                scratchPools[slot][i] = bigger
                buffer = bigger
            }
        } else {
            guard let fresh = device.makeBuffer(length: bytes, options: .storageModeShared) else { return nil }
            scratchPools[slot].append(fresh)
            buffer = fresh
        }
        scratchCursor[slot] = i + 1
        floats.withUnsafeBytes { raw in
            if let base = raw.baseAddress { buffer.contents().copyMemory(from: base, byteCount: bytes) }
        }
        return buffer
    }

    private func fill(_ profile: SketchProfile, color: SIMD4<Float>, _ enc: MTLRenderCommandEncoder, _ u: inout Uniforms) {
        var fan: [Float] = []
        let c = profile.centroid
        var i = 0
        while i + 1 < profile.world.count {
            for p in [c, profile.world[i], profile.world[i + 1]] { fan += [p.x, p.y, p.z] }
            i += 2
        }
        guard let buffer = scratchBuffer(fan) else { return }
        u.color = color
        enc.setVertexBuffer(buffer, offset: 0, index: 0)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setStencilReferenceValue(0)
        enc.setRenderPipelineState(fanPipeline)
        enc.setDepthStencilState(stencilFlip)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: fan.count / 3)
        enc.setRenderPipelineState(linePipeline)
        enc.setDepthStencilState(stencilCover)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: fan.count / 3)
    }

    private func drawLines(_ points: [SIMD3<Float>], color: SIMD4<Float>, _ enc: MTLRenderCommandEncoder, _ u: inout Uniforms) {
        guard points.count >= 2 else { return }
        var flat = [Float]()
        flat.reserveCapacity(points.count * 3)
        for p in points { flat.append(p.x); flat.append(p.y); flat.append(p.z) }
        u.color = color
        let bytes = flat.count * 4
        // setVertexBytes is for small data; long strokes and dense sketches get a buffer.
        if bytes <= 4096 {
            enc.setVertexBytes(flat, length: bytes, index: 0)
        } else if let b = scratchBuffer(flat) {
            enc.setVertexBuffer(b, offset: 0, index: 0)
        } else { return }
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: points.count / 2 * 2)
    }

    // MARK: The solid arrow

    /// Flat-coloured triangles (pairs of nothing: each three points one triangle).
    private func drawTriangles(_ points: [SIMD3<Float>], color: SIMD4<Float>, _ enc: MTLRenderCommandEncoder, _ u: inout Uniforms) {
        guard points.count >= 3 else { return }
        enc.setRenderPipelineState(linePipeline)
        enc.setDepthStencilState(depthOff)
        var flat = [Float]()
        flat.reserveCapacity(points.count * 3)
        for p in points { flat += [p.x, p.y, p.z] }
        guard let b = scratchBuffer(flat) else { return }
        u.color = color
        u.depthBias = 0
        enc.setVertexBuffer(b, offset: 0, index: 0)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: points.count / 3 * 3)
    }

    /// Line segments (pairs of points) as bands `width` wide facing the camera.
    private func bands(_ points: [SIMD3<Float>], width: Double) -> [SIMD3<Float>] {
        let eye = camera.eye
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(points.count * 3)
        var i = 0
        while i + 1 < points.count {
            let a = SIMD3<Double>(points[i]), b = SIMD3<Double>(points[i + 1])
            i += 2
            let d = b - a
            guard simd_length(d) > 1e-12 else { continue }
            var side = simd_cross(d, eye - (a + b) / 2)
            guard simd_length(side) > 1e-12 else { continue }
            side = simd_normalize(side) * (width / 2)
            // A little longer each way, so the bands of a ring meet without gaps.
            let ext = simd_normalize(d) * (width / 4)
            let a0 = a - ext, b0 = b + ext
            out += [a0 - side, a0 + side, b0 + side, a0 - side, b0 + side, b0 - side].map { SIMD3<Float>($0) }
        }
        return out
    }

    /// One triangle of the arrow with its normal.
    private typealias ArrowTriangle = (a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>, na: SIMD3<Double>, nb: SIMD3<Double>, nc: SIMD3<Double>)

    /// A shaded orange arrow, a sphere at its base, over a dark outline; the same size on screen
    /// whatever the zoom, and on top of everything (back-to-front, no depth test).
    private func drawArrow(_ arrow: (base: SIMD3<Double>, tip: SIMD3<Double>, direction: SIMD3<Double>), mmpp: Double,
                           _ enc: MTLRenderCommandEncoder, _ u: inout Uniforms,
                           color: SIMD4<Float>? = nil, active: Bool? = nil) {
        let handleActive = active ?? self.handleActive
        let k = mmpp * (handleActive ? 1.2 : 1)
        let dir = simd_normalize(arrow.direction)
        let length = simd_distance(arrow.base, arrow.tip)
        guard length > 1e-9 else { return }
        let base = arrow.base, tip = arrow.tip
        let headLength = min(17 * k, length * 0.42)
        let headStart = tip - dir * headLength
        let shaftR = 2.8 * k, headR = 8 * k, ballR = 5.5 * k
        let rim = 2 * k

        func parts(grow g: Double) -> [ArrowTriangle] {
            Self.sphere(centre: base, radius: ballR + g)
                + Self.cylinder(from: base, to: headStart + dir * (g * 0.5), radius: shaftR + g)
                + Self.cone(from: headStart - dir * g, to: tip + dir * (g * 1.8), radius: headR + g)
        }
        // The outline: everything a little bigger, flat and dark.
        let halo = parts(grow: rim).flatMap { [SIMD3<Float>($0.a), SIMD3<Float>($0.b), SIMD3<Float>($0.c)] }
        drawTriangles(halo, color: SIMD4(0.10, 0.06, 0.03, 0.80), enc, &u)

        drawLit(parts(grow: 0), color: color ?? (handleActive ? Self.activeArrowColor : Self.arrowColor), enc, &u)
    }

    private static func distance(_ a: CurvedArrow, _ eye: SIMD3<Double>) -> Double {
        a.path.isEmpty ? 0 : simd_distance(a.path.reduce(.zero, +) / Double(a.path.count), eye)
    }

    private func drawCurvedArrow(_ arrow: CurvedArrow, mmpp k: Double, _ enc: MTLRenderCommandEncoder, _ u: inout Uniforms) {
        guard arrow.path.count > 1 else { return }
        let eye = camera.eye
        func parts(grow g: Double) -> [ArrowTriangle] {
            var out = Self.tube(arrow.path, radius: arrow.radius * k + g)
            for h in arrow.heads where simd_distance(h.from, h.tip) > 1e-9 {
                let d = simd_normalize(h.tip - h.from)
                out += Self.cone(from: h.from - d * g, to: h.tip + d * (g * 1.8), radius: arrow.headRadius * k + g)
            }
            // Only what faces the camera: a faded ring must not show its own far side.
            return out.filter { simd_dot($0.na + $0.nb + $0.nc, eye - ($0.a + $0.b + $0.c) / 3) > 0 }
        }
        let rim = min(2, arrow.radius * 0.72) * k
        let halo = parts(grow: rim).flatMap { [SIMD3<Float>($0.a), SIMD3<Float>($0.b), SIMD3<Float>($0.c)] }
        drawTriangles(halo, color: SIMD4(0.10, 0.06, 0.03, 0.92 * arrow.color.w), enc, &u)
        drawLit(parts(grow: 0), color: arrow.color, enc, &u)
    }

    /// Triangles lit like the bodies, far ones first, over everything.
    private func drawLit(_ parts: [ArrowTriangle], color: SIMD4<Float>, _ enc: MTLRenderCommandEncoder, _ u: inout Uniforms) {
        let eye = camera.eye
        let tris = parts.sorted { simd_distance(($0.a + $0.b + $0.c) / 3, eye) > simd_distance(($1.a + $1.b + $1.c) / 3, eye) }
        var flat = [Float]()
        flat.reserveCapacity(tris.count * 21)
        for t in tris {
            for (p, n) in [(t.a, t.na), (t.b, t.nb), (t.c, t.nc)] {
                flat += [Float(p.x), Float(p.y), Float(p.z), Float(n.x), Float(n.y), Float(n.z), -10]
            }
        }
        guard let buffer = scratchBuffer(flat) else { return }
        enc.setRenderPipelineState(bodyPipeline)
        enc.setDepthStencilState(depthOff)
        u.color = color
        u.selectedCount = 0
        u.depthBias = 0
        enc.setVertexBuffer(buffer, offset: 0, index: 0)
        enc.setVertexBuffer(emptyFaceBuffer, offset: 0, index: 2)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: tris.count * 3)
    }

    private static func frame(_ axis: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        let helper: SIMD3<Double> = abs(axis.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]
        let x = simd_normalize(simd_cross(axis, helper))
        return (x, simd_cross(axis, x))
    }

    private static let arrowSides = 24

    private static func cylinder(from a: SIMD3<Double>, to b: SIMD3<Double>, radius r: Double) -> [ArrowTriangle] {
        let axis = simd_normalize(b - a)
        let (x, y) = frame(axis)
        var out: [ArrowTriangle] = []
        for i in 0..<arrowSides {
            let t0 = Double(i) / Double(arrowSides) * 2 * .pi, t1 = Double(i + 1) / Double(arrowSides) * 2 * .pi
            let n0 = cos(t0) * x + sin(t0) * y, n1 = cos(t1) * x + sin(t1) * y
            out.append((a + r * n0, b + r * n0, b + r * n1, n0, n0, n1))
            out.append((a + r * n0, b + r * n1, a + r * n1, n0, n1, n1))
        }
        return out
    }

    /// A round bar along a curve, smooth across its joints; closed when it ends where it starts.
    private static func tube(_ path: [SIMD3<Double>], radius r: Double) -> [ArrowTriangle] {
        let sides = 16, n = path.count
        let closed = n > 3 && simd_distance(path[0], path[n - 1]) < r * 0.01
        func along(_ i: Int) -> SIMD3<Double> {
            let before = i > 0 ? path[i - 1] : closed ? path[n - 2] : path[0]
            let after = i < n - 1 ? path[i + 1] : closed ? path[1] : path[n - 1]
            return simd_normalize(after - before)
        }
        // One direction carried along the curve, so the bar does not twist.
        var x = frame(along(0)).0
        let rings: [[SIMD3<Double>]] = (0..<n).map { i in
            let t = along(i)
            x = simd_normalize(x - simd_dot(x, t) * t)
            let y = simd_cross(t, x)
            return (0...sides).map { j in
                let a = Double(j) / Double(sides) * 2 * .pi
                return cos(a) * x + sin(a) * y
            }
        }
        var out: [ArrowTriangle] = []
        out.reserveCapacity((n - 1) * sides * 2)
        for i in 0..<(n - 1) {
            for j in 0..<sides {
                let a = rings[i][j], b = rings[i + 1][j], c = rings[i + 1][j + 1], d = rings[i][j + 1]
                out.append((path[i] + r * a, path[i + 1] + r * b, path[i + 1] + r * c, a, b, c))
                out.append((path[i] + r * a, path[i + 1] + r * c, path[i] + r * d, a, c, d))
            }
        }
        return out
    }

    private static func cone(from a: SIMD3<Double>, to tip: SIMD3<Double>, radius r: Double) -> [ArrowTriangle] {
        let h = simd_distance(a, tip)
        let axis = simd_normalize(tip - a)
        let (x, y) = frame(axis)
        var out: [ArrowTriangle] = []
        for i in 0..<arrowSides {
            let t0 = Double(i) / Double(arrowSides) * 2 * .pi, t1 = Double(i + 1) / Double(arrowSides) * 2 * .pi
            let e0 = cos(t0) * x + sin(t0) * y, e1 = cos(t1) * x + sin(t1) * y
            // The side's normal leans toward the tip by the cone's slope.
            let n0 = simd_normalize(e0 * h + axis * r), n1 = simd_normalize(e1 * h + axis * r)
            out.append((a + r * e0, tip, a + r * e1, n0, simd_normalize(n0 + n1), n1))
            // The flat back of the head.
            out.append((a, a + r * e1, a + r * e0, -axis, -axis, -axis))
        }
        return out
    }

    private static func sphere(centre c: SIMD3<Double>, radius r: Double) -> [ArrowTriangle] {
        let rings = 10, sides = 16
        func p(_ i: Int, _ j: Int) -> SIMD3<Double> {
            let th = Double(i) / Double(rings) * .pi, ph = Double(j) / Double(sides) * 2 * .pi
            return [sin(th) * cos(ph), sin(th) * sin(ph), cos(th)]
        }
        var out: [ArrowTriangle] = []
        for i in 0..<rings {
            for j in 0..<sides {
                let a = p(i, j), b = p(i + 1, j), cc = p(i + 1, j + 1), d = p(i, j + 1)
                out.append((c + r * a, c + r * b, c + r * cc, a, b, cc))
                out.append((c + r * a, c + r * cc, c + r * d, a, cc, d))
            }
        }
        return out
    }

    /// A small cross at each picked edge point.
    private func edgeMarkers(viewHeight: Double) -> [SIMD3<Float>] {
        let r = camera.millimetresPerPoint(viewHeight: viewHeight) * 8
        let (right, up, _) = camera.basis
        var out: [SIMD3<Float>] = []
        for s in selection {
            guard case .edge(_, let p) = s else { continue }
            for d in [right + up, right - up] {
                out.append(SIMD3<Float>(p - r * d))
                out.append(SIMD3<Float>(p + r * d))
            }
        }
        return out
    }

    /// The XY ground grid around the point the camera looks at: minor lines at the zoom's
    /// spacing, every fifth one major, and the X, Y and Z axes through the origin.
    private func groundGrid(viewHeight: Double) -> (minor: [SIMD3<Float>], major: [SIMD3<Float>], axes: [SIMD3<Float>]) {
        let spacing = GridSnap.spacing(millimetresPerPoint: camera.millimetresPerPoint(viewHeight: viewHeight))
        let n = 60
        let half = Double(n) * spacing
        let cx = (camera.target.x / spacing).rounded() * spacing, cy = (camera.target.y / spacing).rounded() * spacing
        var minor: [SIMD3<Float>] = [], major: [SIMD3<Float>] = []
        for i in -n...n {
            let x = cx + Double(i) * spacing, y = cy + Double(i) * spacing
            // Guard the conversion: a huge/odd zoom must not trap Int(...).
            let gx = (x / spacing).rounded(), gy = (y / spacing).rounded()
            let xMajor = gx.isFinite && abs(gx) < 1e9 && Int(gx) % 5 == 0
            let yMajor = gy.isFinite && abs(gy) < 1e9 && Int(gy) % 5 == 0
            let vx: [SIMD3<Float>] = [SIMD3(Float(x), Float(cy - half), 0), SIMD3(Float(x), Float(cy + half), 0)]
            let vy: [SIMD3<Float>] = [SIMD3(Float(cx - half), Float(y), 0), SIMD3(Float(cx + half), Float(y), 0)]
            if xMajor { major += vx } else { minor += vx }
            if yMajor { major += vy } else { minor += vy }
        }
        let l = Float(half * 1.2)
        let axes: [SIMD3<Float>] = [[-l, 0, 0], [l, 0, 0], [0, -l, 0], [0, l, 0], [0, 0, 0], [0, 0, l / 3]]
        return (minor, major, axes)
    }

    /// A grid on the sketch plane whose spacing follows the zoom (1, 2 or 5 × a power of ten).
    private func gridSegments(on plane: SketchPlane, viewHeight: Double) -> [SIMD3<Float>] {
        let spacing = GridSnap.spacing(millimetresPerPoint: camera.millimetresPerPoint(viewHeight: viewHeight))
        let centre = plane.local(camera.target)
        let half = Double(30) * spacing
        let cx = (centre.x / spacing).rounded() * spacing, cy = (centre.y / spacing).rounded() * spacing
        var out: [SIMD3<Float>] = []
        for i in -30...30 {
            let x = cx + Double(i) * spacing, y = cy + Double(i) * spacing
            out.append(SIMD3<Float>(plane.world([x, cy - half])))
            out.append(SIMD3<Float>(plane.world([x, cy + half])))
            out.append(SIMD3<Float>(plane.world([cx - half, y])))
            out.append(SIMD3<Float>(plane.world([cx + half, y])))
        }
        return out
    }
}

enum GridSnap {
    /// About 24 points between grid lines at the current zoom, rounded to 1, 2 or 5 × 10ⁿ mm.
    static func spacing(millimetresPerPoint: Double) -> Double {
        let raw = max(millimetresPerPoint * 24, 1e-4)
        let p = pow(10, floor(log10(raw)))
        for m in [1.0, 2.0, 5.0, 10.0] where raw <= m * p { return m * p }
        return 10 * p
    }

    static func snap(_ p: SIMD2<Double>, spacing: Double) -> SIMD2<Double> {
        [(p.x / spacing).rounded() * spacing, (p.y / spacing).rounded() * spacing]
    }
}
