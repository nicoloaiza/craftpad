import MetalKit
import SwiftUI
import simd

/// The 3D view: SwiftUI's bridge to the Metal canvas.
struct ViewportView: UIViewRepresentable {
    @ObservedObject var store: EngineStore
    /// Called with the hover point (or nil) when the Pencil Pro is squeezed.
    var onSqueeze: (CGPoint?) -> Void = { _ in }

    func makeCoordinator() -> ViewportCoordinator { ViewportCoordinator(store: store) }

    func makeUIView(context: Context) -> CADCanvasView {
        let view = CADCanvasView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: CADCanvasView, context: Context) {
        let c = context.coordinator
        c.onSqueeze = onSqueeze
        view.fingerDraws = store.fingerDraws
        // A drawing tool picked with a finger draws with the finger until a Pencil shows up.
        view.drawingToolActive = store.tool.isSketchTool && store.activeTool == nil
        c.sync()
    }
}

/// Turns canvas input into camera moves, picks and sketch commands.
@MainActor
final class ViewportCoordinator: NSObject, CADCanvasInput {
    let store: EngineStore
    var onSqueeze: (CGPoint?) -> Void = { _ in }
    private weak var view: CADCanvasView?
    private var renderer: ViewportRenderer?
    private var uploadedVersion = -1
    private var framed = false
    private var facedSketch: UUID?
    /// Canvas pictures being read from the engine for their textures.
    private var loadingImages: Set<String> = []

    // The stroke in progress, in sketch coordinates.
    private var strokeStart: SIMD2<Double>?
    private var strokeStartPoint: CGPoint = .zero
    private var strokeCurrent: SIMD2<Double>?
    /// The line tool's polyline so far (kept by the store, which commits it on finish).
    private var polyline: [SIMD2<Double>] {
        get { store.openPolyline }
        set { store.openPolyline = newValue }
    }
    /// The points placed so far of an arc, spline, ellipse, polygon or slot (kept by the store).
    private var clicks: [SIMD2<Double>] {
        get { store.openClicks }
        set { store.openClicks = newValue }
    }
    /// Places a point of a several-point shape, with what it snapped to.
    private func addClick(_ p: SIMD2<Double>, snap: SketchSnap?) {
        clicks.append(p)
        if let snap { store.openClickSnaps[clicks.count - 1] = snap }
    }
    private func clickSnap(_ i: Int) -> SketchSnap? { store.openClickSnaps[i] }
    private var hoverPoint: SIMD2<Double>?
    /// What the point being placed snapped to, and what the stroke's first point did.
    private var currentSnap: SketchSnap?
    private var startSnap: SketchSnap?
    /// Whether the last touch came from the Pencil: its snap reach is smaller than a finger's.
    private var lastPencil = false

    /// Model mode: what the stroke in progress is doing.
    private enum ModelStroke {
        /// Dragging the tool's 3D arrow: the value it started from.
        case handle(start: Double)
        /// Dragging one of Girar's rings: its axis, and screen points per radian along it.
        case ring(axis: WorldAxis, perRadian: CGVector)
        /// Dragging a circular pattern's centre point.
        case patternCenter(start: SIMD3<Double>)
        /// A Pencil drag over the model: a selection box.
        case box
        /// Mover's manipulator: an arrow (screen points per millimetre along it) or a ring
        /// (screen points per radian of turn).
        case gizmo(axis: WorldAxis, ring: Bool, per: CGVector)
        /// Mover's pivot, dragged over what is picked: where it may snap.
        case pivot(snaps: [SIMD3<Double>])
    }
    private var modelStroke: ModelStroke?

    /// Sketch mode, with a tool that works on existing curves: what the stroke is doing.
    private enum CurveStroke {
        /// Dragging the picked curves: where the drag started on the sketch plane.
        case move(from: SIMD2<Double>)
        /// A drag over empty sketch: a selection box.
        case box
        /// A tap (or short stroke) for trim, extend, split or picking.
        case tap
        /// Dragging a sketch fillet's or chamfer's arrow: the size at the start, millimetres of
        /// its middle's distance from the corner per unit of size, and screen points per
        /// millimetre along the arrow.
        case corner(start: Double, perValue: Double, axis: CGVector)
    }
    private var curveStroke: CurveStroke?
    private let boxLayer = CAShapeLayer()
    private var uploadedPreview = -1

    init(store: EngineStore) { self.store = store }

    func attach(to view: CADCanvasView) {
        self.view = view
        view.input = self
        guard let made = ViewportRenderer(view: view) else { return }
        renderer = made
        made.onFirstBounds = { [weak self] lo, hi in
            guard let self, !self.framed else { return }
            self.renderer?.camera.fit(min: lo, max: hi)
            self.framed = true
        }
        view.delegate = made
        // Draw on demand, not at 60/120 Hz: a CAD view that is not moving should not use battery.
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        boxLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
        boxLayer.strokeColor = UIColor.systemBlue.cgColor
        boxLayer.lineWidth = 1.5
        boxLayer.lineDashPattern = [6, 4]
        view.layer.addSublayer(boxLayer)
        sync()
    }

    /// Pulls the store's state into the renderer and redraws.
    func sync() {
        guard let renderer, let view else { return }
        if store.meshVersion != uploadedVersion {
            uploadedVersion = store.meshVersion
            // Built off the main thread; the first bounds arrive through onFirstBounds.
            renderer.setMeshes(store.meshes)
        }
        if let view = store.viewRequest {
            renderer.camera.set(view)
            if view == .iso, let bounds = renderer.bounds { renderer.camera.fit(min: bounds.0, max: bounds.1) }
            DispatchQueue.main.async { [store] in store.viewRequest = nil }
        }
        if store.pendingOrbit != .zero {
            let d = store.pendingOrbit
            store.pendingOrbit = .zero
            renderer.camera.orbit(dx: Double(d.width), dy: Double(d.height))
            view.setNeedsDisplay()
        }
        publishCamera()
        if store.previewVersion != uploadedPreview {
            uploadedPreview = store.previewVersion
            renderer.setPreview(store.previewMeshes)
        }
        renderer.handleSegments = handleSegments()
        renderer.handleArrow = handleArrow()
        renderer.gizmoArrows = gizmoArrows()
        renderer.curvedArrows = curvedArrows()
        renderer.handleActive = { if case .handle = modelStroke { true } else { false } }()
        renderer.gizmoLines = gizmoLines() + measureLines()
        renderer.analysisLines = analysisLines()
        applySection()
        publishHandlePoint()
        publishMeasureLabel()
        publishConstraintMarkers()
        renderer.sketchSegments = store.sketchSegments
        renderer.selectedCurveSegments = store.sketchSelection.flatMap { store.activeCurves[$0] ?? [] }.map { SIMD3<Float>($0) }
        // A whole sketch picked lights up; picked regions are filled instead.
        let selectedSketch = store.selection.compactMap { s -> UInt64? in
            if case .sketch(let id, _) = s { return id }
            return nil
        }.first
        renderer.selectedProfiles = store.selection.compactMap { s -> SketchProfile? in
            guard case .profile(let id, _, let index, _) = s else { return nil }
            return store.sketchLayers.first { $0.id == id }?.profileShapes.first { $0.index == index }
        }
        // Hidden sketches (an extrude hides the one it uses) are not drawn, unless picked.
        // The sketch being worked on is drawn on its own (in blue, with its picks).
        renderer.finishedSketchSegments = store.visibleSketches
            .filter { $0.id != selectedSketch && ($0.id != store.sketch?.id || store.sketch == nil) }.flatMap(\.segments)
        renderer.selectedSketchSegments = store.sketchLayers.first { $0.id == selectedSketch }?.segments ?? []
        renderer.sketchPlane = store.sketch?.plane
        syncReferenceImages(renderer)
        renderer.selection = store.measuring ? store.measureHighlight : store.selection
        if let sketch = store.sketch, facedSketch != sketch.token {
            facedSketch = sketch.token
            // Only a sketch begun from «Nuevo boceto» turns the view; a tapped one stays as seen.
            if sketch.alignView { renderer.camera.face(sketch.plane) }
        } else if store.sketch == nil {
            facedSketch = nil
            polyline = []
        }
        updatePreview()
        view.setNeedsDisplay()
    }

    /// Imágenes de referencia: where each is, and its picture loaded once per change of bytes.
    private func syncReferenceImages(_ renderer: ViewportRenderer) {
        let shown = store.canvases.filter { $0.visible && $0.opacity > 0 }
        renderer.keepImages(Set(store.canvases.map(\.id)))
        renderer.referenceImages = shown.map { c in
            let f = c.corners
            let corners = stride(from: 0, to: min(f.count, 12), by: 3).map { SIMD3<Float>(f[$0], f[$0 + 1], f[$0 + 2]) }
            return (c.id, corners, c.opacity, store.canvasPanel && store.canvasEditing == c.id)
        }
        for c in shown where !renderer.hasImage(c.id, key: c.imageKey) && !loadingImages.contains(c.id) {
            loadingImages.insert(c.id)
            let id = c.id, key = c.imageKey
            store.canvasImage(id) { [weak self, weak renderer] data in
                self?.loadingImages.remove(id)
                guard let data, let renderer else { return }
                renderer.setImage(id, key: key, data: data)
                self?.view?.setNeedsDisplay()
            }
        }
    }

    private var size: CGSize { view?.bounds.size ?? .zero }

    // MARK: - Points on the sketch plane

    /// Where the point being placed lands, with what it snapped to (`currentSnap`). Closing the
    /// loop comes first, then the sketch's points, midpoints, centres, crossings, curves, the
    /// line's horizontal and vertical, the axes, and last the grid. `from` is the previous point
    /// of a line; `excluding` the curves being moved.
    private func sketchPoint(_ p: CGPoint, snap: Bool = true, from prev: SIMD2<Double>? = nil,
                             excluding: Set<String> = []) -> SIMD2<Double>? {
        currentSnap = nil
        guard let renderer, let plane = store.sketch?.plane,
              let hit = plane.intersect(renderer.camera.ray(at: p, in: size)) else { publishSnap(); return nil }
        let local = plane.local(hit)
        let mmPerPoint = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height))
        // Closing a loop beats everything: within 14 points of the polyline's first point.
        if let first = polyline.first, polyline.count >= 2, simd_distance(local, first) < mmPerPoint * 14 {
            currentSnap = SketchSnap(at: first, kind: .loopStart)
            publishSnap()
            return first
        }
        // A spline closes on its first point the same way.
        if store.tool == .spline, let first = clicks.first, clicks.count >= 3, simd_distance(local, first) < mmPerPoint * 14 {
            currentSnap = SketchSnap(at: first, kind: .loopStart)
            publishSnap()
            return first
        }
        guard snap, store.snapEnabled else { publishSnap(); return local }
        if let s = objectSnap(screen: p, local: local, from: prev, excluding: excluding) {
            currentSnap = s
            publishSnap()
            return s.at
        }
        publishSnap()
        return GridSnap.snap(local, spacing: GridSnap.spacing(millimetresPerPoint: mmPerPoint))
    }

    /// The best snap within a fingertip (or a Pencil tip) of the touch, in tiers: points first,
    /// then midpoints, then crossings and quadrants, then the nearest place on a curve, then
    /// horizontal or vertical from the previous point, then the axes.
    private func objectSnap(screen p: CGPoint, local: SIMD2<Double>, from prev: SIMD2<Double>?,
                            excluding: Set<String>) -> SketchSnap? {
        guard let renderer, let plane = store.sketch?.plane else { return nil }
        let info = store.constraintInfo?.editing == true ? store.constraintInfo : nil
        let radius: CGFloat = lastPencil ? 12 : 22
        func dist(_ q: SIMD2<Double>) -> CGFloat {
            guard let sp = renderer.camera.project(plane.world(q), in: size) else { return .infinity }
            return hypot(sp.x - p.x, sp.y - p.y)
        }
        var best: (tier: Int, d: CGFloat, snap: SketchSnap)?
        func offer(_ snap: SketchSnap, _ tier: Int, reach: CGFloat = 1) {
            let d = dist(snap.at)
            guard d <= radius * reach else { return }
            if best == nil || tier < best!.tier || (tier == best!.tier && d < best!.d) { best = (tier, d, snap) }
        }
        let geometry = (info?.geometry ?? []).filter { !excluding.contains($0.id) }
        let movedPoints = Set((info?.geometry ?? []).filter { excluding.contains($0.id) }.flatMap { [$0.start, $0.end, $0.center].compactMap { $0 } })
        let centres = Set(geometry.compactMap(\.center))
        // Points: ends, centres, loose points, the origin; and the polyline being drawn.
        for (id, at) in info?.points ?? [:] where !movedPoints.contains(id) {
            offer(SketchSnap(at: at, kind: id == "origin" ? .origin : centres.contains(id) ? .center : .endpoint, links: [.point(id)]), 0)
        }
        if info == nil { offer(SketchSnap(at: .zero, kind: .origin), 0) }
        for v in polyline.dropFirst() { offer(SketchSnap(at: v, kind: .endpoint), 0) }
        for v in clicks { offer(SketchSnap(at: v, kind: .endpoint), 0) }
        // Midpoints of lines.
        let lines = geometry.filter { $0.type == "line" && $0.startAt != nil && $0.endAt != nil }
        for l in lines { offer(SketchSnap(at: (l.startAt! + l.endAt!) / 2, kind: .midpoint, links: [.midpoint(l.id)]), 1) }
        // Circles and arcs: quadrants.
        let rounds = geometry.filter { ($0.type == "circle" || $0.type == "arc") && $0.centerAt != nil && $0.radius != nil }
        for c in rounds {
            for k in 0..<4 {
                let a = Double(k) * .pi / 2
                guard Self.onArc(c, angle: a) else { continue }
                offer(SketchSnap(at: c.centerAt! + c.radius! * SIMD2(cos(a), sin(a)), kind: .quadrant, links: [.onCurve(c.id)]), 2)
            }
        }
        // Nearest place on each curve; the curves near the touch are also tried for crossings.
        var near: [SketchCurveGeo] = []
        for g in lines + rounds {
            guard let q = Self.nearest(on: g, to: local) else { continue }
            if dist(q) <= radius * 2 { near.append(g) }
            offer(SketchSnap(at: q, kind: .onCurve, links: [.onCurve(g.id)]), 3)
        }
        // Curves with no simple geometry (splines from an SVG…): along their drawn polyline.
        let simple = Set((lines + rounds).map(\.id))
        for (id, pts) in store.activeCurves where !simple.contains(id) && !excluding.contains(id) {
            var i = 0
            while i + 1 < pts.count {
                defer { i += 2 }
                let a = plane.local(pts[i]), b = plane.local(pts[i + 1])
                let ab = b - a, l2 = simd_length_squared(ab)
                guard l2 > 1e-12 else { continue }
                let t = min(max(simd_dot(local - a, ab) / l2, 0), 1)
                offer(SketchSnap(at: a + t * ab, kind: .onCurve, links: [.onCurve(id)]), 3)
            }
        }
        for i in near.indices {
            for j in near.indices where j > i {
                for q in Self.intersections(near[i], near[j]) {
                    offer(SketchSnap(at: q, kind: .intersection, links: [.onCurve(near[i].id), .onCurve(near[j].id)]), 2)
                }
            }
        }
        if let prev {
            // The foot of the perpendicular from the previous point onto a line.
            for l in lines {
                let a = l.startAt!, ab = l.endAt! - a, l2 = simd_length_squared(ab)
                guard l2 > 1e-12 else { continue }
                let t = simd_dot(prev - a, ab) / l2
                let foot = a + t * ab
                guard t > 0, t < 1, simd_distance(foot, prev) > 1e-6 else { continue }
                offer(SketchSnap(at: foot, kind: .perpendicular, links: [.onCurve(l.id), .perpendicular(l.id)]), 2)
            }
            offer(SketchSnap(at: [local.x, prev.y], kind: .horizontal, links: [.horizontal]), 4, reach: 0.7)
            offer(SketchSnap(at: [prev.x, local.y], kind: .vertical, links: [.vertical]), 4, reach: 0.7)
        }
        // The axes pull only from close by: they cross the whole view.
        offer(SketchSnap(at: [local.x, 0], kind: .axisX), 5, reach: 0.5)
        offer(SketchSnap(at: [0, local.y], kind: .axisY), 5, reach: 0.5)
        return best?.snap
    }

    /// Whether an angle (radians) lies on an arc, which runs anticlockwise from start to end.
    private static func onArc(_ g: SketchCurveGeo, angle: Double) -> Bool {
        guard g.type == "arc", let c = g.centerAt, let s = g.startAt, let e = g.endAt else { return true }
        let a0 = atan2(s.y - c.y, s.x - c.x), a1 = atan2(e.y - c.y, e.x - c.x)
        func wrap(_ x: Double) -> Double { let m = x.truncatingRemainder(dividingBy: 2 * .pi); return m < 0 ? m + 2 * .pi : m }
        return wrap(angle - a0) <= wrap(a1 - a0) + 1e-9
    }

    private static func nearest(on g: SketchCurveGeo, to p: SIMD2<Double>) -> SIMD2<Double>? {
        if g.type == "line", let a = g.startAt, let b = g.endAt {
            let ab = b - a, l2 = simd_length_squared(ab)
            guard l2 > 1e-12 else { return a }
            return a + min(max(simd_dot(p - a, ab) / l2, 0), 1) * ab
        }
        guard let c = g.centerAt, let r = g.radius, simd_distance(p, c) > 1e-9 else { return nil }
        let d = simd_normalize(p - c)
        guard onArc(g, angle: atan2(d.y, d.x)) else { return nil }
        return c + r * d
    }

    /// Where two curves cross (lines as segments, circles and arcs whole or in range).
    private static func intersections(_ g: SketchCurveGeo, _ h: SketchCurveGeo) -> [SIMD2<Double>] {
        func onSegment(_ l: SketchCurveGeo, _ q: SIMD2<Double>) -> Bool {
            guard let a = l.startAt, let b = l.endAt else { return false }
            let t = simd_dot(q - a, b - a) / max(simd_length_squared(b - a), 1e-12)
            return t >= -1e-9 && t <= 1 + 1e-9
        }
        func onRound(_ c: SketchCurveGeo, _ q: SIMD2<Double>) -> Bool {
            guard let o = c.centerAt else { return false }
            return onArc(c, angle: atan2(q.y - o.y, q.x - o.x))
        }
        switch (g.type == "line", h.type == "line") {
        case (true, true):
            guard let a = g.startAt, let b = g.endAt, let c = h.startAt, let d = h.endAt else { return [] }
            let r = b - a, s = d - c
            let den = r.x * s.y - r.y * s.x
            guard abs(den) > 1e-12 else { return [] }
            let t = ((c.x - a.x) * s.y - (c.y - a.y) * s.x) / den
            let q = a + t * r
            return onSegment(g, q) && onSegment(h, q) ? [q] : []
        case (true, false), (false, true):
            let (l, c) = g.type == "line" ? (g, h) : (h, g)
            guard let a = l.startAt, let b = l.endAt, let o = c.centerAt, let rad = c.radius else { return [] }
            let d = b - a, f = a - o
            let A = simd_dot(d, d), B = 2 * simd_dot(f, d), C = simd_dot(f, f) - rad * rad
            let disc = B * B - 4 * A * C
            guard A > 1e-12, disc >= 0 else { return [] }
            let sq = disc.squareRoot()
            return [(-B - sq) / (2 * A), (-B + sq) / (2 * A)].map { a + $0 * d }.filter { onSegment(l, $0) && onRound(c, $0) }
        case (false, false):
            guard let o1 = g.centerAt, let r1 = g.radius, let o2 = h.centerAt, let r2 = h.radius else { return [] }
            let dv = o2 - o1, dd = simd_length(dv)
            guard dd > 1e-9, dd <= r1 + r2, dd >= abs(r1 - r2) else { return [] }
            let a = (r1 * r1 - r2 * r2 + dd * dd) / (2 * dd)
            let hh = max(r1 * r1 - a * a, 0).squareRoot()
            let m = o1 + a * dv / dd, perp = SIMD2(-dv.y, dv.x) / dd
            return [m + hh * perp, m - hh * perp].filter { onRound(g, $0) && onRound(h, $0) }
        }
    }

    /// Hands the snap's screen point and kind to the label, when it changed.
    private func publishSnap() {
        var next: SnapIndicator?
        if let snap = currentSnap, snap.kind != .grid, let renderer, let plane = store.sketch?.plane,
           let sp = renderer.camera.project(plane.world(snap.at), in: size) {
            next = SnapIndicator(point: sp, kind: snap.kind)
        }
        let old = store.snapIndicator
        let same: Bool = switch (old, next) {
        case (nil, nil): true
        case let (a?, b?): a.kind == b.kind && hypot(a.point.x - b.point.x, a.point.y - b.point.y) < 0.5
        default: false
        }
        guard !same else { return }
        DispatchQueue.main.async { [store] in store.snapIndicator = next }
    }

    private func clearSnap() {
        currentSnap = nil
        publishSnap()
    }

    /// The selected curves' point nearest a touch (within a fingertip), so a move carries that
    /// point onto what it snaps to; else the touch itself on the plane.
    private func grabPoint(_ p: CGPoint) -> SIMD2<Double>? {
        guard let renderer, let plane = store.sketch?.plane,
              let hit = plane.intersect(renderer.camera.ray(at: p, in: size)) else { return nil }
        let radius: CGFloat = lastPencil ? 12 : 22
        let picked = Set(store.sketchSelection)
        var best: (CGFloat, SIMD2<Double>)?
        for g in store.constraintInfo?.geometry ?? [] where picked.contains(g.id) {
            for q in [g.startAt, g.endAt, g.centerAt].compactMap({ $0 }) {
                guard let sp = renderer.camera.project(plane.world(q), in: size) else { continue }
                let d = hypot(sp.x - p.x, sp.y - p.y)
                if d <= radius, d < (best?.0 ?? .infinity) { best = (d, q) }
            }
        }
        return best?.1 ?? plane.local(hit)
    }

    // MARK: - Strokes

    func strokeBegan(at point: CGPoint, pencil: Bool) {
        strokeStartPoint = point
        lastPencil = pencil
        if hitsPivot(at: point) {
            modelStroke = .pivot(snaps: store.gizmoPivotSnaps())
            return
        }
        if let hit = gizmoHit(at: point) {
            modelStroke = .gizmo(axis: hit.axis, ring: hit.ring, per: hit.per)
            store.beginGizmoDrag(hit.axis, ring: hit.ring)
            redraw()
            return
        }
        if let start = patternCenterHandle(at: point) {
            modelStroke = .patternCenter(start: start)
            return
        }
        if store.sketch != nil, !store.tool.isSketchTool {
            // Select: a drag that starts on a picked curve moves the picked curves; elsewhere
            // it draws a box. Trim, extend and split act on the curve under a tap.
            if store.tool.picksCorners, let stroke = cornerStroke(at: point) {
                curveStroke = stroke
            } else if store.tool == .select, let id = curve(at: point, pencil: pencil), store.sketchSelection.contains(id),
               let start = grabPoint(point) {
                curveStroke = .move(from: start)
            } else {
                curveStroke = store.tool == .select ? .box : .tap
            }
            return
        }
        if store.tool.isSketchTool, polyline.isEmpty, clicks.isEmpty { sketchForStroke(at: point) }
        guard store.tool.isSketchTool, store.sketch != nil else {
            strokeStart = nil
            if store.rotateHandle != nil, store.moveGizmo == nil, let hit = ringHit(at: point) {
                modelStroke = .ring(axis: hit.axis, perRadian: hit.perRadian)
                store.beginRingDrag(hit.axis)
            } else if hitsHandle(at: point), let value = store.handleValue {
                modelStroke = .handle(start: value)
                store.beginEdgeDrag()
            } else if store.sketch == nil {
                modelStroke = .box
            }
            return
        }
        // A line continues from the polyline's last point; the stroke only says where it goes.
        strokeStart = store.tool == .line ? (polyline.last ?? sketchPoint(point)) : sketchPoint(point)
        startSnap = currentSnap
        if store.tool == .line, polyline.isEmpty, let s = strokeStart {
            polyline = [s]
            if let snap = startSnap { store.openPolylineSnaps[0] = snap }
        }
        strokeCurrent = strokeStart
        updatePreview()
    }

    func strokeMoved(to point: CGPoint, predicted: CGPoint?, pencil: Bool) {
        switch curveStroke {
        case .move(let from):
            if let now = sketchPoint(predicted ?? point, excluding: Set(store.sketchSelection)) { showMoveGhost(by: now - from) }
            return
        case .box:
            let r = CGRect(x: min(point.x, strokeStartPoint.x), y: min(point.y, strokeStartPoint.y),
                           width: abs(point.x - strokeStartPoint.x), height: abs(point.y - strokeStartPoint.y))
            boxLayer.path = r.width > 10 || r.height > 10 ? UIBezierPath(rect: r).cgPath : nil
            return
        case .tap:
            return
        case .corner(let start, let perValue, let axis):
            let len2 = max(axis.dx * axis.dx + axis.dy * axis.dy, 1e-6)
            let mm = ((point.x - strokeStartPoint.x) * axis.dx + (point.y - strokeStartPoint.y) * axis.dy) / len2
            let value = (start * perValue + Double(mm)) / perValue
            // Never down to nothing: a tenth of a millimetre at least, in tenths.
            // Short of the largest size that fits, so the round stays on the corner's sides.
            let fits = store.maxCornerValue
            store.cornerValue = min(max((value * 10).rounded() / 10, 0.1), fits.isFinite ? (fits * 0.999 * 10).rounded(.down) / 10 : .infinity)
            return
        case nil:
            break
        }
        switch modelStroke {
        case .handle(let start):
            dragHandle(from: start, to: point)
            return
        case .gizmo(_, let ring, let v):
            store.updateGizmoDrag(gizmoValue(ring: ring, per: v, to: point), at: point)
            redraw()
            return
        case .pivot(let snaps):
            dragPivot(to: point, snaps: snaps)
            return
        case .ring(_, let v):
            let len2 = max(v.dx * v.dx + v.dy * v.dy, 400)
            let radians = ((point.x - strokeStartPoint.x) * v.dx + (point.y - strokeStartPoint.y) * v.dy) / len2
            if store.activeTool?.kind == .patternCircular {
                store.setPatternSweep(Double(radians) * 180 / .pi)
            } else {
                store.setRotation(Double(radians) * 180 / .pi)
                store.rotateBubblePoint = CGPoint(x: point.x + 36, y: point.y - 44)
            }
            redraw()
            return
        case .patternCenter(let start):
            dragPatternCenter(from: strokeStartPoint, to: point, start: start)
            return
        case .box:
            let r = CGRect(x: min(point.x, strokeStartPoint.x), y: min(point.y, strokeStartPoint.y),
                           width: abs(point.x - strokeStartPoint.x), height: abs(point.y - strokeStartPoint.y))
            boxLayer.path = r.width > 10 || r.height > 10 ? UIBezierPath(rect: r).cgPath : nil
            return
        case nil:
            break
        }
        guard strokeStart != nil else { return }
        // The predicted point shortens the felt latency; the real one is used when the stroke ends.
        strokeCurrent = sketchPoint(predicted ?? point, from: store.tool == .line ? polyline.last : nil)
        updatePreview()
    }

    func strokeEnded(at point: CGPoint, pencil: Bool) {
        let moved = hypot(point.x - strokeStartPoint.x, point.y - strokeStartPoint.y)
        if case .pivot(let snaps)? = modelStroke {
            modelStroke = nil
            if moved >= 3 { dragPivot(to: point, snaps: snaps) }
            redraw()
            return
        }
        if case .gizmo(let axis, let ring, let v)? = modelStroke {
            modelStroke = nil
            if moved < 6 {
                // A tap on an arrow or a ring: type how far it goes.
                store.endGizmoDrag(apply: false)
                store.gizmoEntry = EngineStore.GizmoEntry(axis: axis, ring: ring, applied: nil)
            } else {
                store.updateGizmoDrag(gizmoValue(ring: ring, per: v, to: point), at: point)
                store.endGizmoDrag(apply: true)
            }
            redraw()
            return
        }
        if case .patternCenter(let start)? = modelStroke {
            if moved >= 2 { dragPatternCenter(from: strokeStartPoint, to: point, start: start) }
            modelStroke = nil
            redraw()
            return
        }
        if let stroke = curveStroke {
            curveStroke = nil
            boxLayer.path = nil
            moveGhost = []
            renderer?.previewSegments = []
            switch stroke {
            case .move(let from):
                if moved >= 6, let to = sketchPoint(point, excluding: Set(store.sketchSelection)) {
                    store.moveSketchSelection(by: to - from)
                } else {
                    tapCurve(at: point, pencil: pencil)
                }
            case .corner where moved < 6:
                // A tap on the arrow: type the size.
                store.sketchToolEntry = store.tool == .fillet ? .filletRadius : .chamferDistance
            case .corner:
                break
            case .box where moved >= 10:
                boxSelectCurves(CGRect(x: min(point.x, strokeStartPoint.x), y: min(point.y, strokeStartPoint.y),
                                       width: abs(point.x - strokeStartPoint.x), height: abs(point.y - strokeStartPoint.y)))
            default:
                if moved < 10 { tapCurve(at: point, pencil: pencil) }
            }
            clearSnap()
            redraw()
            return
        }
        if !store.tool.isSketchTool || store.sketch == nil {
            let stroke = modelStroke
            modelStroke = nil
            boxLayer.path = nil
            switch stroke {
            case .handle(let start):
                if moved < 6 {
                    // A tap on the arrow: type the value.
                    store.armHandleTool()
                    store.valueEntryOpen = true
                } else {
                    dragHandle(from: start, to: point)
                    store.settleEdgeValue()
                }
            case .patternCenter:
                break
            case .ring:
                store.endRingDrag(apply: moved >= 6)
                redraw()
            case .box where moved >= 10:
                boxSelect(CGRect(x: min(point.x, strokeStartPoint.x), y: min(point.y, strokeStartPoint.y),
                                 width: abs(point.x - strokeStartPoint.x), height: abs(point.y - strokeStartPoint.y)))
            default:
                // A stroke that barely moved is a tap: pick.
                if moved < 10 { pick(at: point, pencil: pencil) }
            }
            return
        }
        guard let start = strokeStart,
              let end = sketchPoint(point, from: store.tool == .line ? polyline.last : nil) else { return cancelStroke() }
        let endSnap = currentSnap
        clearSnap()
        switch store.tool {
        case .line:
            if let first = polyline.first, polyline.count >= 3, end == first {
                store.addPolyline(polyline, closed: true, snaps: store.openPolylineSnaps)
                polyline = []
            } else if moved < 10, polyline.count >= 2, let last = polyline.last, simd_distance(end, last) < 1e-9 {
                // Tapping the last point again ends an open polyline.
                store.endLine()
            } else if simd_distance(end, start) > 1e-9 {
                polyline.append(end)
                if let snap = endSnap { store.openPolylineSnaps[polyline.count - 1] = snap }
            }
        case .rectangle:
            // A tap with a little jitter is not a rectangle: it has to be dragged.
            if moved >= 6 { store.addRectangle(from: start, to: end, snaps: (startSnap, endSnap)) }
        case .circle:
            if moved >= 6 { store.addCircle(center: start, radius: simd_distance(start, end), snap: startSnap) }
        case .point:
            store.addPoint(end, snap: endSnap)
        case .text:
            store.beginText(at: end)
        case .arc, .spline, .ellipse, .polygon, .slot:
            clickToolEnded(start: start, end: end, dragged: moved >= 6, startSnap: startSnap, endSnap: endSnap)
        case .select, .trim, .extend, .split, .fillet, .chamfer, .project, .bridge, .intersect:
            break // handled as curve strokes, above
        }
        strokeStart = nil
        strokeCurrent = nil
        updatePreview()
        view?.setNeedsDisplay()
    }

    /// A stroke (or tap) of a shape that takes several points. A drag gives two at once (its
    /// start and end); a tap gives one. The shape is made when its last point comes.
    private func clickToolEnded(start: SIMD2<Double>, end: SIMD2<Double>, dragged: Bool,
                                startSnap: SketchSnap?, endSnap: SketchSnap?) {
        let tool = store.tool
        // The first stroke of a shape: a drag places its first two points.
        if clicks.isEmpty, dragged, simd_distance(start, end) > 1e-9 {
            addClick(start, snap: startSnap)
        }
        switch tool {
        case .arc where store.arcMode == .tangent:
            // It has to leave the end of a line or arc.
            let from = clicks.first.map { _ in clickSnap(0) } ?? endSnap
            let id = from?.links.compactMap { link -> String? in if case .point(let id) = link { id } else { nil } }.first
            guard let id, store.tangentLeaving(id) != nil else {
                clicks = []
                store.message = "El arco tangente empieza en el extremo de una línea o de un arco: toca uno."
                return
            }
            if clicks.isEmpty {
                addClick(end, snap: endSnap)
            } else {
                clicks = []
                store.addTangentArc(from: id, to: end, snap: endSnap)
            }
        case .arc:
            if clicks.count < 2 {
                if clicks.last.map({ simd_distance($0, end) > 1e-9 }) ?? true { addClick(end, snap: endSnap) }
            } else {
                let (a, b) = (clicks[0], clicks[1])
                let snaps = [clickSnap(0), clickSnap(1), endSnap]
                clicks = []
                store.addArc(start: a, end: b, through: end, snaps: snaps)
            }
        case .ellipse, .slot:
            if clicks.count < 2 {
                if clicks.last.map({ simd_distance($0, end) > 1e-9 }) ?? true { addClick(end, snap: endSnap) }
            } else {
                let (a, b) = (clicks[0], clicks[1])
                let side = SketchShapes.distance(end, toLine: a, b)
                let snaps = [clickSnap(0), clickSnap(1)]
                clicks = []
                if tool == .ellipse {
                    store.addEllipse(center: a, major: b, minorRadius: side, snap: snaps[0])
                } else {
                    store.addSlot(from: a, to: b, width: side * 2, snaps: snaps)
                }
            }
        case .polygon:
            if clicks.isEmpty {
                addClick(end, snap: endSnap)
            } else {
                let c = clicks[0], snap = clickSnap(0)
                clicks = []
                store.addPolygon(center: c, vertex: end, snap: snap)
            }
        case .spline:
            if let first = clicks.first, clicks.count >= 3, simd_distance(end, first) < 1e-9 {
                store.endSpline(closed: true)
            } else if let last = clicks.last, simd_distance(end, last) < 1e-9 {
                // Tapping the last point again ends it.
                if clicks.count >= 2 { store.endSpline() }
            } else {
                addClick(end, snap: endSnap)
            }
        default:
            break
        }
    }

    func strokeCancelled() {
        curveStroke = nil
        if case .gizmo? = modelStroke { store.endGizmoDrag(apply: false) }
        if case .ring? = modelStroke { store.endRingDrag(apply: false) }
        modelStroke = nil
        boxLayer.path = nil
        cancelStroke()
    }

    private func cancelStroke() {
        clearSnap()
        strokeStart = nil
        strokeCurrent = nil
        updatePreview()
        view?.setNeedsDisplay()
    }

    func hover(at point: CGPoint?) {
        // `UIHoverGestureRecognizer` reports Pencil hover and trackpad/mouse hover alike; keep
        // the reach of the last touch instead of shrinking it for a pointer hover.
        hoverPoint = point.flatMap {
            store.sketch != nil && store.tool.isSketchTool ? sketchPoint($0, from: store.tool == .line ? polyline.last : nil) : nil
        }
        if hoverPoint == nil, strokeStart == nil { clearSnap() }
        updatePreview()
        view?.setNeedsDisplay()
    }

    private func updatePreview() {
        guard let renderer, let plane = store.sketch?.plane else {
            moveGhost = []
            renderer?.previewSegments = []
            return
        }
        if case .move? = curveStroke {
            renderer.previewSegments = moveGhost
            return
        }
        moveGhost = []
        var lines: [(SIMD2<Double>, SIMD2<Double>)] = []
        for (a, b) in zip(polyline, polyline.dropFirst()) { lines.append((a, b)) }
        let current = strokeCurrent ?? (strokeStart == nil ? hoverPoint : nil)
        if let s = strokeStart ?? (store.tool == .line ? polyline.last : nil), let c = current {
            switch store.tool {
            case .line:
                lines.append((s, c))
            case .rectangle where strokeStart != nil:
                let corners: [SIMD2<Double>] = [s, [c.x, s.y], c, [s.x, c.y]]
                for i in 0..<4 { lines.append((corners[i], corners[(i + 1) % 4])) }
            case .circle where strokeStart != nil:
                let r = simd_distance(s, c)
                let n = 72
                for i in 0..<n {
                    let a0 = Double(i) / Double(n) * 2 * .pi, a1 = Double(i + 1) / Double(n) * 2 * .pi
                    lines.append((s + r * SIMD2(cos(a0), sin(a0)), s + r * SIMD2(cos(a1), sin(a1))))
                }
            default:
                break
            }
        }
        if store.tool.takesClicks, current != nil || !clicks.isEmpty {
            // The shape so far: the placed points, and the one under the Pencil (or the drag's
            // end). With a finger there is no hover: between taps the placed points show alone.
            var pts = clicks
            if pts.isEmpty, let s = strokeStart, let c = current, simd_distance(s, c) > 1e-9 { pts = [s] }
            let c = current ?? pts.last!
            let mark = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height)) * 4
            for q in clicks {
                lines.append((q + [-mark, -mark], q + [mark, mark])); lines.append((q + [-mark, mark], q + [mark, -mark]))
            }
            func path(_ q: [SIMD2<Double>]) { for (a, b) in zip(q, q.dropFirst()) { lines.append((a, b)) } }
            func dashed(_ a: SIMD2<Double>, _ b: SIMD2<Double>) {
                let d = b - a, len = simd_length(d)
                guard len > 1e-9 else { return }
                let step = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height)) * 6
                var t = 0.0
                while t < len { lines.append((a + t / len * d, a + min(t + step, len) / len * d)); t += step * 2 }
            }
            switch store.tool {
            case .arc where store.arcMode == .tangent:
                let id = (clicks.isEmpty ? startSnap : clickSnap(0))?.links
                    .compactMap { link -> String? in if case .point(let id) = link { id } else { nil } }.first
                if let start = pts.first, let id, let t = store.tangentLeaving(id) {
                    path(SketchShapes.tangentArc(start: start, dir: t.dir, end: c))
                }
            case .arc:
                if pts.count == 1 { lines.append((pts[0], c)) }
                if pts.count >= 2 { path(SketchShapes.arc(start: pts[0], end: pts[1], through: c)) }
            case .ellipse:
                if pts.count == 1 { dashed(pts[0], c) }
                if pts.count >= 2 {
                    dashed(2 * pts[0] - pts[1], pts[1])
                    path(SketchShapes.ellipse(center: pts[0], major: pts[1], minor: SketchShapes.distance(c, toLine: pts[0], pts[1])))
                }
            case .slot:
                if pts.count == 1 { dashed(pts[0], c) }
                if pts.count >= 2 {
                    dashed(pts[0], pts[1])
                    path(SketchShapes.slot(pts[0], pts[1], width: 2 * SketchShapes.distance(c, toLine: pts[0], pts[1])))
                }
            case .polygon:
                if let center = pts.first {
                    dashed(center, c)
                    path(SketchShapes.polygon(center: center, vertex: c, sides: store.polygonSides,
                                              circumscribed: store.polygonMode == .circumscribed))
                }
            case .spline:
                let all = pts + [c]
                let closed = all.count >= 4 && simd_distance(c, all[0]) < 1e-9
                let shown = closed ? Array(all.dropLast()) : all
                if store.splineMode == .fit {
                    path(SketchShapes.throughPoints(shown, closed: closed))
                } else {
                    for (a, b) in zip(shown, shown.dropFirst()) { dashed(a, b) }
                    path(SketchShapes.controlled(shown, closed: closed))
                }
            default:
                break
            }
        }
        // Fillet and chamfer: what each picked corner becomes.
        if store.tool.picksCorners {
            for id in store.cornerPicks {
                guard let c = store.corner(id), let shape = store.cornerShape(c) else { continue }
                for (a, b) in zip(shape.path, shape.path.dropFirst()) { lines.append((a, b)) }
            }
        }
        // Where the next point would land: a small cross, or the snap's own mark.
        if let c = current {
            let r = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height)) * 6
            func ring(_ rr: Double, _ n: Int = 24) {
                for i in 0..<n {
                    let a0 = Double(i) / Double(n) * 2 * .pi, a1 = Double(i + 1) / Double(n) * 2 * .pi
                    lines.append((c + rr * SIMD2(cos(a0), sin(a0)), c + rr * SIMD2(cos(a1), sin(a1))))
                }
            }
            func polygon(_ pts: [SIMD2<Double>]) {
                for i in pts.indices { lines.append((c + pts[i], c + pts[(i + 1) % pts.count])) }
            }
            switch currentSnap?.kind {
            case .endpoint?, .loopStart?: polygon([[-r, -r], [r, -r], [r, r], [-r, r]])
            case .midpoint?: polygon([[0, r * 1.2], [-r, -r * 0.7], [r, -r * 0.7]])
            case .center?, .origin?:
                ring(r)
                lines.append((c - [r * 1.6, 0], c + [r * 1.6, 0])); lines.append((c - [0, r * 1.6], c + [0, r * 1.6]))
            case .quadrant?: polygon([[0, r * 1.3], [r * 1.3, 0], [0, -r * 1.3], [-r * 1.3, 0]])
            case .intersection?:
                lines.append((c + [-r, -r], c + [r, r])); lines.append((c + [-r, r], c + [r, -r]))
            case .onCurve?, .perpendicular?: ring(r * 0.9)
            default:
                lines.append((c - [r, 0], c + [r, 0]))
                lines.append((c - [0, r], c + [0, r]))
            }
            // Horizontal or vertical from the previous point: a guide line back to it.
            if let prev = store.tool == .line ? polyline.last : nil,
               currentSnap?.kind == .horizontal || currentSnap?.kind == .vertical || currentSnap?.kind == .perpendicular {
                let d = c - prev, len = simd_length(d)
                if len > 1e-9 {
                    let u = d / len
                    var t = 0.0
                    while t < len { lines.append((prev + t * u, prev + min(t + r, len) * u)); t += r * 2 }
                }
            }
        }
        renderer.previewSegments = lines.flatMap { [SIMD3<Float>(plane.world($0.0)), SIMD3<Float>(plane.world($0.1))] }
    }

    // MARK: - Picking

    func tapped(at point: CGPoint) {
        // In a sketch, a finger tap picks (or trims, extends, splits) a curve too.
        if store.sketch != nil, !store.tool.isSketchTool {
            tapCurve(at: point, pencil: false)
            redraw()
        } else {
            pick(at: point, pencil: false)
        }
    }

    /// While a circular pattern waits for its centre, the next tap picks it there instead of
    /// changing the selection. Returns true when the tap was used for that.
    private func pickPatternCenter(at point: CGPoint, pencil: Bool) -> Bool {
        guard store.patternCenterPicking else { return false }
        guard let renderer, let tool = store.activeTool else {
            store.patternCenterPicking = false
            return false
        }
        if tool.kind == .sketchPatternCircular {
            guard let plane = store.sketch?.plane,
                  let hit = plane.intersect(renderer.camera.ray(at: point, in: size)) else { return true }
            let local = plane.local(hit)
            var best: (CGFloat, SIMD2<Double>)?
            if let info = store.constraintInfo {
                var candidates = Array(info.points.values)
                for g in info.geometry {
                    if let c = g.centerAt { candidates.append(c) }
                    if let s = g.startAt { candidates.append(s) }
                    if let e = g.endAt { candidates.append(e) }
                }
                let reach: CGFloat = pencil ? 12 : 22
                for q in candidates {
                    guard let sp = renderer.camera.project(plane.world(q), in: size) else { continue }
                    let d = hypot(sp.x - point.x, sp.y - point.y)
                    if d <= reach, d < (best?.0 ?? .infinity) { best = (d, q) }
                }
            }
            let chosen = best?.1 ?? local
            store.activeTool?.patternCenter = SIMD3<Double>(chosen.x, chosen.y, 0)
            store.patternCenterPicking = false
            store.message = "Centro de giro elegido."
            redraw()
            return true
        }
        if tool.kind == .patternCircular {
            let radius: CGFloat = pencil ? 12 : 20
            let hit = ViewportPicker.pick(at: point, in: size, camera: renderer.camera,
                                          meshes: store.meshes, edgeRadius: radius)
            switch hit {
            case .face(let body, _, let p, _):
                store.activeTool?.patternCenterRef = PatternCenterRef(kind: .face, body: body,
                                                                      point: [p.x, p.y, p.z])
                store.patternCenterPicking = false
                store.message = "Centro de giro elegido en una cara de «\(body)»."
                return true
            case .edge(let body, let p):
                store.activeTool?.patternCenterRef = PatternCenterRef(kind: .edge, body: body,
                                                                      point: [p.x, p.y, p.z])
                store.patternCenterPicking = false
                store.message = "Centro de giro elegido en una arista de «\(body)»."
                return true
            default:
                store.message = "Toca una arista recta o circular, o una cara cilíndrica/redonda, para elegir el centro de giro."
                return true
            }
        }
        store.patternCenterPicking = false
        return false
    }

    private func pick(at point: CGPoint, pencil: Bool) {
        if pickPatternCenter(at: point, pencil: pencil) { return }
        guard let renderer, store.sketch == nil else { return }
        if store.measuring {
            measurePick(at: point, pencil: pencil, camera: renderer.camera)
            return
        }
        if let kind = store.activeTool?.kind, kind.isPrimitive || kind.isConstruct || kind.isGuided || kind.isFaceTool {
            toolPick(at: point, pencil: pencil, kind: kind, camera: renderer.camera)
            return
        }
        store.contextPoint = point
        let radius: CGFloat = pencil ? 12 : 24
        // A sketch's curves lie on top of everything, so they are tried first.
        // Lines win only when the tap is right on them: a tap a little inside a shape means the
        // shape (the region), which is what is picked far more often.
        // A tap on a sketch's line works on that sketch at once, with the line picked.
        if let (layer, curve) = otherSketchCurve(at: point, pencil: pencil) {
            store.focus(layer, curve: curve)
            store.tool = .select
            return
        }
        // Inside a closed region of a sketch: that region alone (extrude just the circle).
        if case let (layer, profile)? = ViewportPicker.profile(at: point, in: size, camera: renderer.camera, layers: store.visibleSketches),
           !faceInFront(of: layer, at: point, camera: renderer.camera) {
            let hit = Selection.profile(sketch: layer.id, name: layer.name, index: profile.index, curves: profile.curves)
            if let i = store.selection.firstIndex(of: hit) {
                store.selection.remove(at: i)
            } else if store.selection.allSatisfy({ $0.isProfile && $0.sketchID == layer.id }) {
                store.selection.append(hit) // more regions of the same sketch
            } else {
                store.selection = [hit]
            }
            return
        }
        let hit = ViewportPicker.pick(at: point, in: size, camera: renderer.camera, meshes: store.meshes,
                              edgeRadius: radius)
        guard let hit else {
            // A fillet or chamfer being adjusted is done with a tap on empty space.
            if store.edgeToolOpen, store.previewMeshes != nil {
                store.commitTool()
                return
            }
            // Mover is left with a tap on empty space, as with Listo.
            if store.activeTool?.kind == .move {
                store.closeMoveGizmo()
                store.selection = []
                return
            }
            // So is a pattern: the empty tap accepts it, as Aceptar does.
            if store.activeTool?.kind.isPattern == true {
                store.commitTool()
                return
            }
            store.selection = []
            return
        }
        // With bodies picked, a tap on another body adds it (to combine them); on a picked
        // one, removes it.
        if case .body? = store.selection.first {
            let name: String? = switch hit {
            case .face(let b, _, _, _), .edge(let b, _): b
            default: nil
            }
            if let name {
                let picked = Selection.body(name: name)
                if let i = store.selection.firstIndex(of: picked) { store.selection.remove(at: i) } else { store.selection.append(picked) }
                return
            }
        }
        // Faces add up with faces and edges with edges (fillet several at once, open several
        // faces in a shell); a tap on a picked one removes it; a different kind starts over.
        if let i = store.selection.firstIndex(where: { Self.samePick($0, hit) }) {
            store.selection.remove(at: i)
        } else if store.selection.allSatisfy({ $0.isEdge == hit.isEdge && $0.isFace == hit.isFace }) {
            store.selection.append(hit)
        } else {
            store.selection = [hit]
        }
    }

    /// A tap while a primitive or a construction tool is open: where the primitive stands, or a
    /// reference to build from. A tap on nothing accepts what is ready.
    private func toolPick(at point: CGPoint, pencil: Bool, kind: ToolKind, camera: OrbitCamera) {
        let radius: CGFloat = pencil ? 12 : 22
        let ray = camera.ray(at: point, in: size)
        if kind.isGuided {
            guidedPick(at: point, pencil: pencil, kind: kind, camera: camera, radius: radius)
            return
        }
        if kind.isFaceTool {
            faceToolPick(at: point, pencil: pencil, kind: kind, camera: camera, radius: radius)
            return
        }
        if kind.isPrimitive {
            if let face = ViewportPicker.face(along: ray, meshes: store.meshes) {
                store.placePrimitive(on: face, ground: nil)
            } else if let g = SketchPlane.xy.intersect(ray) {
                store.placePrimitive(on: nil, ground: g)
            }
            return
        }
        if let item = constructionItem(at: point, within: radius, camera: camera) {
            store.toggleConstructRef(.item(name: item.name, kind: item.kind))
            return
        }
        if let v = nearestVertex(to: point, within: radius, camera: camera) {
            store.toggleConstructRef(.vertex(v))
            return
        }
        switch ViewportPicker.pick(at: point, in: size, camera: camera, meshes: store.meshes, edgeRadius: radius) {
        case .edge(_, let p)?: store.toggleConstructRef(.edge(p))
        case .face(_, _, let p, let n)?: store.toggleConstructRef(.face(point: p, normal: n))
        default:
            // On nothing: done, if it builds.
            if !(store.activeTool?.constructRefs.isEmpty ?? true), store.toolProblem == nil, !store.constructionPreview.isEmpty {
                store.commitTool()
            }
        }
    }

    /// Barrido and Recubrir. A figure is a closed region of a sketch (a tap inside it) or a
    /// planar face; a sweep's path is the sketch lines or body edges tapped after its figure.
    /// A tap on nothing accepts, once it builds.
    /// Dividir cuerpo/cara, reemplazar cara, desfase de arista: what each tap is depends on
    /// what is already picked; a tap on nothing accepts once the preview is ready.
    private func faceToolPick(at point: CGPoint, pencil: Bool, kind: ToolKind, camera: OrbitCamera, radius: CGFloat) {
        guard let tool = store.activeTool else { return }
        let hit = ViewportPicker.pick(at: point, in: size, camera: camera, meshes: store.meshes, edgeRadius: radius)
        let store = self.store
        let accept = { if store.toolProblem == nil, store.previewMeshes != nil { store.commitTool() } }
        func facePick() -> FacePick? {
            guard case .face(let body, _, let p, let n)? = hit else { return nil }
            return FacePick(body: body, point: p, normal: n)
        }
        switch kind {
        case .edgeOffset:
            if case .edge(_, let p)? = hit { store.setOffsetEdge(p); return }
            if let f = facePick() { store.toggleFacePick(f); return }
            accept()
        case .splitBody:
            if tool.faceBody == nil {
                switch hit {
                case .face(let body, _, _, _)?, .edge(let body, _)?: store.setFaceBody(body)
                default: break
                }
                return
            }
            if let (layer, curve) = sketchCutter(at: point, pencil: pencil) {
                store.setCutter(.sketch(id: layer.id, name: layer.name, curves: curve.isEmpty ? [] : [curve]))
                return
            }
            if let f = facePick() { store.setCutter(.face(body: f.body, point: f.point, normal: f.normal)); return }
            accept()
        case .hole, .thread, .draft:
            if let f = facePick() { store.toggleFacePick(f); return }
            if hit == nil { accept() }
        case .align:
            // An edge under the finger hides the face it bounds: the face is what Alinear takes.
            let underFace: Selection? = {
                if case .edge? = hit { return ViewportPicker.pick(at: point, in: size, camera: camera, meshes: store.meshes, edgeRadius: 0) }
                return hit
            }()
            // The moving body's faces: another face of it is the new moving face; a face of
            // another body is where it goes.
            if case .face(let body, let index, let p, let n)? = underFace {
                let f = FacePick(body: body, point: p, normal: n)
                if let moving = tool.facePicks.first, moving.body != f.body {
                    guard store.isFlatFace(body: body, face: index) else {
                        store.message = "Alinear apoya sobre una cara plana: toca una cara plana del otro cuerpo, o elige un plano."
                        return
                    }
                    store.setCutter(.face(body: f.body, point: f.point, normal: f.normal))
                } else if tool.facePicks.isEmpty {
                    // The first tap names the body that moves: its best face is chosen (the
                    // bottom one, or the one facing the target), and another tap changes it.
                    store.setAlignBody(f.body)
                } else {
                    store.toggleFacePick(f)
                }
                return
            }
            if case .edge(let b, _)? = hit {
                if tool.facePicks.isEmpty { store.setAlignBody(b) }
                return
            }
            if hit == nil { accept() }
        case .splitFace, .replaceFace:
            if kind == .splitFace, !tool.facePicks.isEmpty, let (layer, curve) = sketchCutter(at: point, pencil: pencil) {
                store.setCutter(.sketch(id: layer.id, name: layer.name, curves: curve.isEmpty ? [] : [curve]))
                return
            }
            if let f = facePick() {
                // The faces first; then a face that is not one of them is where it goes (or what cuts).
                let picked = tool.facePicks.contains { $0.same(f) }
                let sameBody = tool.facePicks.first.map { $0.body == f.body } ?? true
                if tool.facePicks.isEmpty || picked || (kind == .splitFace && tool.cutter == nil && sameBody) {
                    store.toggleFacePick(f)
                } else {
                    store.setCutter(.face(body: f.body, point: f.point, normal: f.normal))
                }
                return
            }
            if hit == nil { accept() }
        default: break
        }
    }

    private func guidedPick(at point: CGPoint, pencil: Bool, kind: ToolKind, camera: OrbitCamera, radius: CGFloat) {
        guard let tool = store.activeTool else { return }
        func region() -> FeatureSection? {
            guard case let (layer, profile)? = ViewportPicker.profile(at: point, in: size, camera: camera, layers: store.visibleSketches),
                  !faceInFront(of: layer, at: point, camera: camera) else { return nil }
            return .region(sketch: layer.id, name: layer.name, index: profile.index, curves: profile.curves)
        }
        let hit = ViewportPicker.pick(at: point, in: size, camera: camera, meshes: store.meshes, edgeRadius: radius)
        func face() -> FeatureSection? {
            guard case .face(let body, _, let p, let n)? = hit else { return nil }
            return .face(point: p, normal: n, body: body)
        }
        if kind == .loft {
            if let section = region() ?? face() {
                store.toggleLoftSection(section)
            } else if store.toolProblem == nil, store.previewMeshes != nil {
                store.commitTool()
            }
            return
        }
        // Barrido: first its figure; then the path, with a tap right on a line or an edge.
        if tool.sweepProfile == nil {
            if let section = region() ?? face() { store.setSweepProfile(section) }
            return
        }
        if let (layer, curve) = otherSketchCurve(at: point, pencil: pencil) {
            store.toggleSweepPiece(.curve(sketch: layer.id, name: layer.name, id: curve))
            return
        }
        if case .edge(let body, let p)? = hit {
            store.toggleSweepPiece(.edge(body: body, point: p))
            return
        }
        // Inside another figure, before any path: that one is the figure instead.
        if tool.sweepPath.isEmpty, let section = region() ?? face() {
            store.setSweepProfile(section)
            return
        }
        if hit == nil, region() == nil, store.toolProblem == nil, store.previewMeshes != nil {
            store.commitTool()
        }
    }

    /// A body's corner (an end of one of its edges) near the tap, in front of the faces.
    /// Medir: a corner near the tap first (it snaps), else the edge or face under it.
    private func measurePick(at point: CGPoint, pencil: Bool, camera: OrbitCamera) {
        let radius: CGFloat = pencil ? 12 : 24
        if let v = nearestVertex(to: point, within: radius, camera: camera),
           let body = store.meshes.first(where: { mesh in
               let pts = mesh.edgePoints
               return Swift.stride(from: 0, to: pts.count - 2, by: 3).contains { k in
                   simd_distance(SIMD3<Double>(Double(pts[k]), Double(pts[k + 1]), Double(pts[k + 2])), v) < 1e-4
               }
           })?.name {
            store.measureTap(.vertex(body: body, point: v))
            redraw()
            return
        }
        guard let hit = ViewportPicker.pick(at: point, in: size, camera: camera, meshes: store.meshes, edgeRadius: radius) else { return }
        switch hit {
        case .face, .edge: store.measureTap(.pick(hit))
        default: break
        }
        redraw()
    }

    /// Medir's lines: the shortest distance (orange) and centre to centre (dashed blue), each
    /// with short end ticks, and a cross on each picked corner.
    private func measureLines() -> [(points: [SIMD3<Float>], color: SIMD4<Float>)] {
        guard store.measuring, let renderer else { return [] }
        var out: [(points: [SIMD3<Float>], color: SIMD4<Float>)] = []
        let d = Float(renderer.camera.millimetresPerPoint(viewHeight: Double(size.height)))
        let up = SIMD3<Float>(renderer.camera.basis.up), right = SIMD3<Float>(renderer.camera.basis.right)
        func cross(_ p: SIMD3<Float>) -> [SIMD3<Float>] {
            let k = d * 6
            return [p - up * k, p + up * k, p - right * k, p + right * k]
        }
        func thick(_ pts: [SIMD3<Float>]) -> [SIMD3<Float>] {
            [SIMD3<Float>.zero, up * d * 0.7, -up * d * 0.7, right * d * 0.7, -right * d * 0.7].flatMap { o in pts.map { $0 + o } }
        }
        if let line = store.measurement?.line, line.count == 2 {
            let a = SIMD3<Float>(line[0]), b = SIMD3<Float>(line[1])
            out.append((thick([a, b]) + cross(a) + cross(b), SIMD4(1.0, 0.55, 0.05, 1)))
        }
        if let line = store.measurement?.centreLine, line.count == 2 {
            let a = SIMD3<Float>(line[0]), b = SIMD3<Float>(line[1])
            var dashes: [SIMD3<Float>] = []
            let n = 24
            for i in Swift.stride(from: 0, to: n, by: 2) {
                dashes += [a + (b - a) * Float(i) / Float(n), a + (b - a) * Float(i + 1) / Float(n)]
            }
            out.append((dashes + cross(a) + cross(b), SIMD4(0.15, 0.45, 1.0, 1)))
        }
        for p in store.measurePicks {
            if case .vertex(_, let v) = p { out.append((thick(cross(SIMD3<Float>(v))), SIMD4(1.0, 0.55, 0.05, 1))) }
        }
        return out
    }

    /// Vista de sección: the cut for drawing and for picking (with the drag in hand).
    private func applySection() {
        let clip = store.sectionLive?.clip
        renderer?.clipPlane = clip.map { SIMD4<Float>($0) }
        ViewportPicker.clip = clip
    }

    private func publishMeasureLabel() {
        let p = store.measuring ? store.measurement?.anchor.flatMap { renderer?.camera.project($0, in: size) } : nil
        let old = store.measureLabelScreen
        let same = switch (p, old) {
        case (nil, nil): true
        case let (a?, b?): hypot(a.x - b.x, a.y - b.y) < 0.5
        default: false
        }
        if !same { DispatchQueue.main.async { [store] in store.measureLabelScreen = p } }
    }

    private func nearestVertex(to point: CGPoint, within radius: CGFloat, camera: OrbitCamera) -> SIMD3<Double>? {
        var best: (CGFloat, SIMD3<Double>)?
        for mesh in store.meshes {
            let pts = mesh.edgePoints
            let n = pts.count / 3
            let starts = mesh.edgeStarts.map { min(max(Int($0), 0), n) } + [n]
            for e in 0..<max(starts.count - 1, 0) {
                let a = starts[e], b = starts[e + 1]
                guard b - a >= 2 else { continue }
                for k in [a, b - 1] {
                    let w = SIMD3<Double>(Double(pts[3 * k]), Double(pts[3 * k + 1]), Double(pts[3 * k + 2]))
                    guard !ViewportPicker.cut(w), let sp = camera.project(w, in: size) else { continue }
                    let d = hypot(sp.x - point.x, sp.y - point.y)
                    if d <= radius * 0.7, d < (best?.0 ?? .infinity) { best = (d, w) }
                }
            }
        }
        guard let best else { return nil }
        // Hidden behind a face: not the one meant.
        if let sp = camera.project(best.1, in: size),
           case .face(_, _, let hit, _)? = ViewportPicker.face(along: camera.ray(at: sp, in: size), meshes: store.meshes),
           simd_distance(hit, camera.eye) + camera.millimetresPerPoint(viewHeight: Double(size.height)) * 4 < simd_distance(best.1, camera.eye) {
            return nil
        }
        return best.1
    }

    /// Half the side of a construction plane's square, on screen-constant terms.
    private func planeHalf(_ camera: OrbitCamera) -> Double {
        camera.millimetresPerPoint(viewHeight: Double(size.height)) * 70
    }

    /// The construction plane, axis or point drawn under the tap: points first, then axes,
    /// then planes (inside their square).
    private func constructionItem(at point: CGPoint, within radius: CGFloat, camera: OrbitCamera) -> ConstructionItem? {
        let items = store.constructions
        func v(_ a: [Float]) -> SIMD3<Double> { SIMD3<Double>(a.map(Double.init)) }
        for c in items where c.kind == "point" && c.origin.count == 3 {
            if let sp = camera.project(v(c.origin), in: size), hypot(sp.x - point.x, sp.y - point.y) <= radius { return c }
        }
        let reach = camera.millimetresPerPoint(viewHeight: Double(size.height)) * 400
        for c in items where c.kind == "axis" && c.origin.count == 3 && c.dirX.count == 3 {
            let o = v(c.origin), d = simd_normalize(v(c.dirX))
            guard let a = camera.project(o - d * reach, in: size), let b = camera.project(o + d * reach, in: size) else { continue }
            let abx = b.x - a.x, aby = b.y - a.y
            let t = max(0, min(1, ((point.x - a.x) * abx + (point.y - a.y) * aby) / max(abx * abx + aby * aby, 1)))
            if hypot(a.x + t * abx - point.x, a.y + t * aby - point.y) <= radius { return c }
        }
        let half = planeHalf(camera)
        let ray = camera.ray(at: point, in: size)
        for c in items where c.kind == "plane" && c.origin.count == 3 && c.dirX.count == 3 && c.dirY.count == 3 {
            let plane = SketchPlane(origin: v(c.origin), xDir: v(c.dirX), yDir: v(c.dirY), standardName: nil)
            guard let hit = plane.intersect(ray) else { continue }
            let l = plane.local(hit)
            if abs(l.x) <= half, abs(l.y) <= half {
                // Not when a body face is in front of it.
                if case .face(_, _, let f, _)? = ViewportPicker.face(along: ray, meshes: store.meshes),
                   simd_distance(f, ray.origin) < simd_distance(hit, ray.origin) { continue }
                return c
            }
        }
        return nil
    }

    private static func samePick(_ a: Selection, _ b: Selection) -> Bool {
        switch (a, b) {
        case let (.edge(ba, pa), .edge(bb, pb)): ba == bb && simd_distance(pa, pb) < 0.5
        case let (.face(ba, fa, _, _), .face(bb, fb, _, _)): ba == bb && fa == fb
        default: false
        }
    }

    /// Whether a body face hides the sketch region under the point. A sketch drawn on a face
    /// lies on it, so the face only hides it from a little in front (a few points' worth).
    private func faceInFront(of layer: SketchLayer, at point: CGPoint, camera: OrbitCamera) -> Bool {
        let ray = camera.ray(at: point, in: size)
        guard let planeHit = layer.plane.intersect(ray),
              case .face(_, _, let faceHit, _)? = ViewportPicker.face(along: ray, meshes: store.meshes) else { return false }
        let slack = camera.millimetresPerPoint(viewHeight: Double(size.height)) * 4
        return simd_distance(faceHit, ray.origin) + slack < simd_distance(planeHit, ray.origin)
    }

    // MARK: - Curves of the sketch being edited

    /// The active sketch's curve nearest the point, within a fingertip (or a Pencil tip), and
    /// not behind a face of the model there.
    private func curve(at point: CGPoint, pencil: Bool) -> String? {
        let radius: CGFloat = pencil ? 12 : 22
        return nearestVisible(store.activeCurves.map { ($0.key, $0.value) }, at: point, radius: radius)
    }

    /// Of the curves (id, world segment pairs) within `radius` of the point on screen, the
    /// nearest one whose nearest spot no face of the model hides: a curve seen through a body
    /// is not what a tap on the body means.
    private func nearestVisible<ID>(_ curves: [(ID, [SIMD3<Double>])], at point: CGPoint, radius: CGFloat) -> ID? {
        guard let renderer else { return nil }
        var near: [(d: CGFloat, id: ID, at: SIMD3<Double>)] = []
        for (id, pts) in curves {
            var best: (CGFloat, SIMD3<Double>)?
            var i = 0
            while i + 1 < pts.count {
                defer { i += 2 }
                guard let a = renderer.camera.project(pts[i], in: size),
                      let b = renderer.camera.project(pts[i + 1], in: size) else { continue }
                let abx = b.x - a.x, aby = b.y - a.y
                let len2 = max(abx * abx + aby * aby, 1e-6)
                let t = min(max(((point.x - a.x) * abx + (point.y - a.y) * aby) / len2, 0), 1)
                let d = hypot(a.x + t * abx - point.x, a.y + t * aby - point.y)
                if d <= radius, d < (best?.0 ?? .infinity) {
                    best = (d, pts[i] + Double(t) * (pts[i + 1] - pts[i]))
                }
            }
            if let best { near.append((best.0, id, best.1)) }
        }
        for c in near.sorted(by: { $0.d < $1.d }) where !hiddenByModel(c.at, camera: renderer.camera) {
            return c.id
        }
        return nil
    }

    /// Whether a face of the model lies between the eye and `p` (with a few points of slack,
    /// so a curve drawn on a face is not hidden by that face).
    private func hiddenByModel(_ p: SIMD3<Double>, camera: OrbitCamera) -> Bool {
        guard !store.meshes.isEmpty else { return false }
        let eye = camera.eye, toward = p - eye, dist = simd_length(toward)
        guard dist > 1e-9 else { return false }
        let ray = Ray(origin: eye, direction: toward / dist)
        guard case .face(_, _, let hit, _)? = ViewportPicker.face(along: ray, meshes: store.meshes) else { return false }
        let slack = camera.millimetresPerPoint(viewHeight: Double(size.height)) * 4
        return simd_distance(hit, eye) + slack < dist
    }

    /// Select: toggles the curve. Trim, extend, split: acts on it where it was tapped.
    private func tapCurve(at point: CGPoint, pencil: Bool) {
        if pickPatternCenter(at: point, pencil: pencil) { return }
        // Fillet and chamfer: a tap on a corner picks it (or lets it go); elsewhere, with
        // corners picked, it applies them, as Aplicar does.
        if store.tool.picksCorners {
            if let pid = sketchPointID(at: point, pencil: pencil), store.corner(pid) != nil {
                store.toggleCorner(pid)
            } else if !store.cornerPicks.isEmpty {
                store.applyCorners()
            } else {
                store.message = "Toca una esquina: un punto donde se unen dos líneas o arcos."
            }
            return
        }
        // Bridge: two taps on curve ends join them.
        if store.tool == .bridge {
            if let pid = sketchPointID(at: point, pencil: pencil) {
                store.pickBridgeEnd(pid)
            } else if store.bridgeStart != nil {
                store.bridgeStart = nil
            } else {
                store.message = "Toca el extremo de una curva, y después el de otra: se unen con una curva suave."
            }
            return
        }
        // Intersection: where the sketch plane cuts the body tapped.
        if store.tool == .intersect {
            guard let renderer,
                  let hit = ViewportPicker.pick(at: point, in: size, camera: renderer.camera, meshes: store.meshes,
                                                edgeRadius: pencil ? 12 : 24) else {
                store.message = "Toca un cuerpo: entra en el boceto la sección que le hace su plano."
                return
            }
            store.intersect(hit)
            return
        }
        // Project: an edge or a face of the model comes into the sketch.
        if store.tool == .project {
            guard let renderer,
                  let hit = ViewportPicker.pick(at: point, in: size, camera: renderer.camera, meshes: store.meshes,
                                                edgeRadius: pencil ? 12 : 24) else {
                store.message = "Toca una arista o una cara del modelo para proyectarla en el boceto."
                return
            }
            store.project(hit)
            return
        }
        // A point (an end, a centre, a loose point) is picked before the curve under it.
        if store.tool == .select, let pid = sketchPointID(at: point, pencil: pencil) {
            store.contextPoint = point
            if let i = store.sketchSelection.firstIndex(of: pid) {
                store.sketchSelection.remove(at: i)
            } else {
                store.sketchSelection.append(pid)
            }
            return
        }
        guard let id = curve(at: point, pencil: pencil) else {
            // A line of another sketch: work on that one.
            if let (layer, curve) = otherSketchCurve(at: point, pencil: pencil) {
                store.focus(layer, curve: store.tool == .select ? curve : nil)
                return
            }
            guard store.tool == .select, store.pendingConstraint == nil else { return }
            if !store.sketchSelection.isEmpty {
                store.sketchSelection = []
            } else {
                // Nothing picked and nothing here: leave the sketch and pick what is under the
                // tap (a region to extrude, a face).
                store.leaveSketch()
                pick(at: point, pencil: pencil)
            }
            return
        }
        store.contextPoint = point
        if store.tool == .select {
            if let i = store.sketchSelection.firstIndex(of: id) {
                store.sketchSelection.remove(at: i)
            } else {
                store.sketchSelection.append(id)
            }
        } else if let at = sketchPoint(point, snap: false) {
            store.act(store.tool, on: id, at: at)
        }
    }

    /// The nearest line of a shown sketch other than the one worked on, right under the tap
    /// (a tap a little inside a shape means the shape, as before).
    private func otherSketchCurve(at point: CGPoint, pencil: Bool) -> (SketchLayer, String)? {
        let radius: CGFloat = pencil ? 8 : 14
        var curves: [((SketchLayer, String), [SIMD3<Double>])] = []
        for layer in store.visibleSketches where layer.id != store.sketch?.id {
            for (id, pts) in layer.curveSegments { curves.append(((layer, id), pts)) }
        }
        // Behind a solid is not what the user is pointing at (checked where the curve is, so a
        // 3D curve on a face's far side is left out too).
        return nearestVisible(curves, at: point, radius: radius)
    }

    /// A sketch line near the tap, or else a 3D curve of a sketch (an edge offset, a
    /// projection), which names the whole sketch: its id comes with an empty curve.
    private func sketchCutter(at point: CGPoint, pencil: Bool) -> (SketchLayer, String)? {
        if let hit = otherSketchCurve(at: point, pencil: pencil) { return hit }
        var pieces: [((SketchLayer, String), [SIMD3<Double>])] = []
        for layer in store.visibleSketches where layer.id != store.sketch?.id {
            var i = 0
            while i + 1 < layer.segments.count {
                pieces.append(((layer, ""), [SIMD3<Double>(layer.segments[i]), SIMD3<Double>(layer.segments[i + 1])]))
                i += 2
            }
        }
        return nearestVisible(pieces, at: point, radius: pencil ? 8 : 14)
    }

    /// The sketch a drawing stroke goes into. With none, a new one: on the face under the
    /// touch, else on the ground (XY). While drawing in one, a face of the model in front of its
    /// plane at the touch starts a new sketch on that face.
    private func sketchForStroke(at point: CGPoint) {
        guard let renderer else { return }
        let ray = renderer.camera.ray(at: point, in: size)
        let face = ViewportPicker.face(along: ray, meshes: store.meshes)
        guard let current = store.sketch else {
            if case .face(_, _, let hit, let normal)? = face {
                store.focusNew(on: .onFace(point: hit, normal: normal), alignView: false)
            } else {
                store.focusNew(on: .xy, alignView: false)
            }
            return
        }
        guard case .face(_, _, let hit, let normal)? = face else { return }
        let n = simd_normalize(normal), plane = current.plane
        let coplanar = abs(abs(simd_dot(n, plane.normal)) - 1) < 1e-4 && abs(simd_dot(hit - plane.origin, plane.normal)) < 1e-3
        if coplanar { return }
        let slack = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height)) * 4
        if let onPlane = plane.intersect(ray), simd_distance(onPlane, ray.origin) <= simd_distance(hit, ray.origin) + slack { return }
        store.focusNew(on: .onFace(point: hit, normal: normal), alignView: false)
    }

    /// The sketch point nearest the touch, within a fingertip (smaller than a curve's reach, so a
    /// tap on a line away from its ends still picks the line).
    private func sketchPointID(at point: CGPoint, pencil: Bool) -> String? {
        guard let renderer, let plane = store.sketch?.plane, let info = store.constraintInfo, info.editing else { return nil }
        let radius: CGFloat = pencil ? 10 : 18
        var best: (CGFloat, String)?
        for id in info.pointOrder {
            guard let at = info.points[id], let sp = renderer.camera.project(plane.world(at), in: size) else { continue }
            let d = hypot(sp.x - point.x, sp.y - point.y)
            if d <= radius, d < (best?.0 ?? .infinity) { best = (d, id) }
        }
        return best?.1
    }

    /// Curves wholly inside the box join the selection.
    private func boxSelectCurves(_ box: CGRect) {
        guard let renderer else { return }
        let inside = store.activeCurves.filter { _, pts in
            !pts.isEmpty && pts.allSatisfy { p in renderer.camera.project(p, in: size).map { box.contains($0) } ?? false }
        }.map(\.key)
        store.contextPoint = CGPoint(x: box.maxX, y: box.midY)
        store.sketchSelection += inside.filter { !store.sketchSelection.contains($0) }
    }

    /// The picked curves drawn where the drag would put them.
    /// The picked curves where a move would put them. Kept apart from the drawing preview so
    /// anything that redraws the preview meanwhile (a snap label, the store changing) keeps it.
    private var moveGhost: [SIMD3<Float>] = []

    private func showMoveGhost(by d: SIMD2<Double>) {
        guard let plane = store.sketch?.plane else { return }
        let offset = plane.xDir * d.x + plane.yDir * d.y
        moveGhost = store.sketchSelection.flatMap { store.activeCurves[$0] ?? [] }.map { SIMD3<Float>($0 + offset) }
        updatePreview()
        view?.setNeedsDisplay()
    }

    // MARK: - Box selection

    /// Edges wholly inside the box, as Fusion and Shapr3D's window selection: drag the Pencil
    /// over the model to pick many edges for a fillet or chamfer at once.
    private func boxSelect(_ box: CGRect) {
        guard let renderer else { return }
        var picked: [Selection] = []
        for mesh in store.meshes {
            let pts = mesh.edgePoints
            let n = pts.count / 3
            // Clamp the FFI's offsets: a malformed mesh must not index past the edge buffer.
            let starts = mesh.edgeStarts.map { min(max(Int($0), 0), n) } + [n]
            for e in 0..<max(starts.count - 1, 0) where starts[e] < starts[e + 1] {
                var world: [SIMD3<Double>] = []
                var inside = true
                for k in starts[e]..<starts[e + 1] {
                    guard k * 3 + 2 < pts.count else { inside = false; break }
                    let w = SIMD3<Double>(Double(pts[k * 3]), Double(pts[k * 3 + 1]), Double(pts[k * 3 + 2]))
                    guard let sp = renderer.camera.project(w, in: size), box.contains(sp) else {
                        inside = false
                        break
                    }
                    world.append(w)
                }
                guard inside, let first = world.first, let last = world.last else { continue }
                // A point inside the edge, not at a corner several edges share.
                let mid = world.count == 2 ? (first + last) / 2 : world[world.count / 2]
                picked.append(.edge(body: mesh.name, point: mid))
            }
        }
        if picked.isEmpty {
            store.message = "No hay aristas enteras dentro del recuadro."
        } else {
            store.selection = store.selection.filter(\.isEdge) + picked.filter { p in !store.selection.contains { Self.samePick($0, p) } }
        }
    }

    // MARK: - The tool's 3D arrow

    /// The arrow is the same size on screen whatever the distance: it sits where the extrusion
    /// ends and moves with it, but does not stretch with it (Shapr3D's arrow).
    private static let arrowPoints = 52.0

    private var handleTip: (origin: SIMD3<Double>, tip: SIMD3<Double>, direction: SIMD3<Double>)? {
        guard let renderer, let h = store.toolHandle, let value = store.handleValue else { return nil }
        let length = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height)) * Self.arrowPoints
        // The edge arrow stays on the edge, pointing out: in rounds, out chamfers.
        if store.edgeHandle != nil, store.activeTool == nil || store.edgeToolOpen {
            return (h.origin, h.origin + h.direction * length, h.direction)
        }
        // A linear pattern's arrow sits at the end of its distance (the gap to the first copy,
        // or with Total the span to the last), from the object's centre: dragging it sets it.
        let base = h.origin + h.direction * value
        // A negative (reversed) extrude points its arrow the other way.
        let dir = value < 0 ? -h.direction : h.direction
        return (base, base + dir * length, dir)
    }

    /// The arrow of a sketch fillet or chamfer: at the middle of the first picked corner's
    /// round (or cut), pointing into the corner's angle. Dragging it sets the size for all.
    private var cornerArrow: (base: SIMD3<Double>, tip: SIMD3<Double>, direction: SIMD3<Double>,
                              corner: SketchCorner, middle: SIMD2<Double>)? {
        guard store.tool.picksCorners, let renderer, let plane = store.sketch?.plane else { return nil }
        for id in store.cornerPicks {
            guard let c = store.corner(id), let bis = c.bisector, let shape = store.cornerShape(c) else { continue }
            let length = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height)) * Self.arrowPoints
            let dir = simd_normalize(plane.xDir * bis.x + plane.yDir * bis.y)
            let base = plane.world(shape.middle)
            return (base, base + dir * length, dir, c, shape.middle)
        }
        return nil
    }

    /// A touch on the corner arrow starts dragging it.
    private func cornerStroke(at point: CGPoint) -> CurveStroke? {
        guard let renderer, let arrow = cornerArrow,
              let a = renderer.camera.project(arrow.base, in: size),
              let b = renderer.camera.project(arrow.tip, in: size) else { return nil }
        let abx = b.x - a.x, aby = b.y - a.y
        let len2 = max(abx * abx + aby * aby, 1)
        let t = min(max(((point.x - a.x) * abx + (point.y - a.y) * aby) / len2, -0.3), 1.3)
        guard hypot(a.x + t * abx - point.x, a.y + t * aby - point.y) < 26 else { return nil }
        // Screen points per millimetre along the arrow.
        guard let c = renderer.camera.project(arrow.base + arrow.direction * 10, in: size) else { return nil }
        let axis = CGVector(dx: (c.x - a.x) / 10, dy: (c.y - a.y) / 10)
        let value = store.cornerValue
        let perValue = simd_distance(arrow.middle, arrow.corner.at) / value
        guard value > 0, perValue > 1e-9 else { return nil }
        return .corner(start: value, perValue: perValue, axis: axis)
    }

    /// Whether a touch at `point` lands on the arrow, so it drags the value instead of moving
    /// the view. Generous: a fingertip is about 44 points.
    func hitsHandle(at point: CGPoint) -> Bool {
        if hitsPivot(at: point) || gizmoHit(at: point) != nil { return true }
        if patternCenterHandle(at: point) != nil { return true }
        if cornerStroke(at: point) != nil { return true }
        if hitsRing(at: point) { return true }
        guard let renderer, let h = handleTip,
              let a = renderer.camera.project(h.origin, in: size),
              let b = renderer.camera.project(h.tip, in: size) else { return false }
        let abx = b.x - a.x, aby = b.y - a.y
        let len2 = max(abx * abx + aby * aby, 1)
        // A little past the tip and the base too: the arrow is drawn with a head and a ball.
        // In points, not a share of the length, so a short or foreshortened arrow stays easy to grab.
        let len = sqrt(len2)
        let t = min(max(((point.x - a.x) * abx + (point.y - a.y) * aby) / len2, -16 / len), 1 + 22 / len)
        return hypot(a.x + t * abx - point.x, a.y + t * aby - point.y) < 36
    }

    /// Keeps the value label next to the arrow's tip. Sent on the next turn of the run loop:
    /// this runs while SwiftUI updates the view, which must not change state it reads.
    private func publishHandlePoint() {
        let gc = store.moveGizmo.flatMap { renderer?.camera.project($0.centre, in: size) }
        let oldGC = store.gizmoCentreScreen
        let sameGC = switch (gc, oldGC) {
        case (nil, nil): true
        case let (a?, b?): hypot(a.x - b.x, a.y - b.y) < 0.5
        default: false
        }
        if !sameGC { DispatchQueue.main.async { [store] in store.gizmoCentreScreen = gc } }
        let p = handleTip.flatMap { renderer?.camera.project($0.tip, in: size) }
        let base = handleTip.flatMap { renderer?.camera.project($0.origin, in: size) }
        if base.map({ b in store.handleScreenBase.map { hypot($0.x - b.x, $0.y - b.y) >= 0.5 } ?? true }) ?? (store.handleScreenBase != nil) {
            DispatchQueue.main.async { [store] in store.handleScreenBase = base }
        }
        let old = store.handleScreenPoint
        let same = switch (p, old) {
        case (nil, nil): true
        case let (a?, b?): hypot(a.x - b.x, a.y - b.y) < 0.5
        default: false
        }
        if !same { DispatchQueue.main.async { [store] in store.handleScreenPoint = p } }
        let pc = store.patternCenterWorld.flatMap { renderer?.camera.project($0, in: size) }
        let oldPC = store.patternCenterScreenPoint
        let samePC = switch (pc, oldPC) {
        case (nil, nil): true
        case let (a?, b?): hypot(a.x - b.x, a.y - b.y) < 0.5
        default: false
        }
        if !samePC { DispatchQueue.main.async { [store] in store.patternCenterScreenPoint = pc } }
    }

    /// The circular pattern's centre handle under a touch (within a fingertip), if any.
    private func patternCenterHandle(at point: CGPoint) -> SIMD3<Double>? {
        guard store.activeTool?.kind.isCircularPattern == true,
              let renderer, let center = store.patternCenterWorld,
              let sp = renderer.camera.project(center, in: size),
              hypot(sp.x - point.x, sp.y - point.y) <= 28 else { return nil }
        return center
    }

    /// Moves the circular pattern's centre point with a drag: in the sketch plane for sketch
    /// patterns, or in the screen plane through the point for solid patterns.
    private func dragPatternCenter(from startPoint: CGPoint, to point: CGPoint, start: SIMD3<Double>) {
        guard let renderer, let kind = store.activeTool?.kind else { return }
        if kind == .sketchPatternCircular, let plane = store.sketch?.plane ?? store.sketchLayers.first(where: { $0.id == store.sketch?.id })?.plane,
           let hit = plane.intersect(renderer.camera.ray(at: point, in: size)) {
            let local = plane.local(hit)
            store.activeTool?.patternCenter = SIMD3<Double>(local.x, local.y, 0)
            redraw()
            return
        }
        let ray0 = renderer.camera.ray(at: startPoint, in: size)
        let normal = simd_normalize(ray0.direction)
        func planeHit(_ p: CGPoint) -> SIMD3<Double>? {
            let r = renderer.camera.ray(at: p, in: size)
            let denom = simd_dot(r.direction, normal)
            guard abs(denom) > 1e-9 else { return nil }
            let t = simd_dot(start - r.origin, normal) / denom
            return t > 0 ? r.origin + r.direction * t : nil
        }
        guard let first = planeHit(startPoint), let now = planeHit(point) else { return }
        store.activeTool?.patternCenter = start + (now - first)
        redraw()
    }

    private func dragHandle(from start: Double, to point: CGPoint) {
        // Measured along the normal, not the arrow, so a drag through zero carries on smoothly
        // into negative (reversed) values.
        guard let renderer, let h = handleTip, let normal = store.toolHandle?.direction,
              let a = renderer.camera.project(h.origin, in: size),
              let b = renderer.camera.project(h.origin + normal * 10, in: size) else { return }
        // Points per millimetre along the arrow as it appears on screen.
        let axis = CGVector(dx: b.x - a.x, dy: b.y - a.y)
        let len = hypot(axis.dx, axis.dy) / 10
        guard len > 0.01 else { return }
        let ux = axis.dx / (len * 10), uy = axis.dy / (len * 10)
        let moved = (point.x - strokeStartPoint.x) * ux + (point.y - strokeStartPoint.y) * uy
        // The first drag of a waiting arrow opens Extrude.
        if store.activeTool == nil { store.armHandleTool() }
        store.activeTool?.setDraggedValue(start + Double(moved / len))
        redraw()
    }

    // MARK: - Girar en 3D: three rings, one per axis

    /// The rings' radius on screen, in points, whatever the zoom.
    private static let ringPoints = 110.0
    private static let ringSteps = 72

    private static func axisVector(_ a: WorldAxis) -> SIMD3<Double> {
        SIMD3(a.vector[0], a.vector[1], a.vector[2])
    }

    /// One ring in the world: a circle about `axis` through the centre, as `ringSteps + 1`
    /// points from angle 0 to 2π. Turning by +θ about the axis moves a point along increasing angle.
    private func ring(_ axis: WorldAxis, radiusScale: Double = 1) -> [SIMD3<Double>]? {
        guard let renderer, let h = store.rotateHandle else { return nil }
        let r = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height)) * Self.ringPoints * radiusScale
        let a = store.moveGizmo != nil ? store.gizmoAxisVector(axis) : Self.axisVector(axis)
        var u = simd_cross(a, [0, 0, 1])
        if simd_length(u) < 1e-6 { u = simd_cross(a, [1, 0, 0]) }
        u = simd_normalize(u)
        let v = simd_cross(a, u)
        return (0...Self.ringSteps).map { i in
            let t = Double(i) / Double(Self.ringSteps) * 2 * .pi
            return h.centre + r * (cos(t) * u + sin(t) * v)
        }
    }

    /// The ring under a touch (within a fingertip), and on it how many screen points one radian
    /// of turn moves the finger, as a vector: dragging along it turns the positive way.
    private func ringHit(at point: CGPoint) -> (axis: WorldAxis, perRadian: CGVector)? {
        guard let renderer else { return nil }
        var best: (WorldAxis, CGVector, CGFloat)?
        for axis in store.moveGizmo?.rings ?? WorldAxis.allCases {
            guard let pts = ring(axis) else { continue }
            let screen = pts.map { renderer.camera.project($0, in: size) }
            for i in 0..<(screen.count - 1) {
                guard let a = screen[i], let b = screen[i + 1] else { continue }
                let abx = b.x - a.x, aby = b.y - a.y
                let len2 = max(abx * abx + aby * aby, 1)
                let t = min(max(((point.x - a.x) * abx + (point.y - a.y) * aby) / len2, 0), 1)
                let d = hypot(a.x + t * abx - point.x, a.y + t * aby - point.y)
                if d < 32, best == nil || d < best!.2 {
                    let step = 2 * CGFloat.pi / CGFloat(Self.ringSteps)
                    best = (axis, CGVector(dx: abx / step, dy: aby / step), d)
                }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    func hitsRing(at point: CGPoint) -> Bool { store.rotateHandle != nil && store.moveGizmo == nil && ringHit(at: point) != nil }

    /// The spokes of a turn and a sketch's curves where they will go (the rings and arrows
    /// themselves are solid: `curvedArrows`).
    private func gizmoLines() -> [(points: [SIMD3<Float>], color: SIMD4<Float>)] {
        var out = sketchPointLines()
        if store.sketch != nil, let id = store.selectedConstraintID,
           let item = store.constraintInfo?.items.first(where: { $0.id == id }) {
            // The tapped constraint's curves, in blue and thick: what it ties.
            let pts = item.curves.flatMap { store.activeCurves[$0] ?? [] }.map { SIMD3<Float>($0) }
            guard let renderer else { return [(pts, SIMD4(0.10, 0.55, 1.0, 1))] }
            let d = Float(renderer.camera.millimetresPerPoint(viewHeight: Double(size.height)))
            let up = SIMD3<Float>(renderer.camera.basis.up), right = SIMD3<Float>(renderer.camera.basis.right)
            let thick = [SIMD3<Float>.zero, up * d, -up * d, right * d, -right * d].flatMap { o in pts.map { $0 + o } }
            out.append((thick, SIMD4(0.10, 0.55, 1.0, 1)))
            return out
        }
        guard store.rotateHandle != nil else { return out }
        if store.moveGizmo != nil { return out + moveGizmoTurnLines() }
        if let h = store.rotateHandle, h.angle != 0 {
            // Spokes: where the turn started and where it is now, in the ring in hand.
            if let pts = ring(store.rotateHandleAxis) {
                let start = pts[0]
                let q = simd_quatd(angle: h.angle * .pi / 180, axis: h.axis)
                let spokes = [h.centre, start, h.centre, h.centre + q.act(start - h.centre)].map { SIMD3<Float>($0) }
                out.append((spokes, SIMD4(0.95, 0.40, 0.05, 1)))
            }
        }
        out.append((store.rotatePreviewSegments, SIMD4(0.95, 0.45, 0.05, 1)))
        return out
    }

    // MARK: - Mover: arrows per axis, with the rings

    /// Mover's arrows on screen: from a little out of the middle to near the rings, and while
    /// one is dragged, carried along by the drag.
    private func gizmoArrowGeometry() -> [(axis: WorldAxis, base: SIMD3<Double>, tip: SIMD3<Double>, direction: SIMD3<Double>)] {
        guard let g = store.moveGizmo, let renderer else { return [] }
        let r = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height))
        var centre = g.centre
        if let d = store.gizmoDrag, !d.ring { centre += g.vector(d.axis) * d.value }
        return g.arrows.map { axis in
            let v = g.vector(axis)
            return (axis, centre + v * (r * 26), centre + v * (r * 92), v)
        }
    }

    private func gizmoArrows() -> [(base: SIMD3<Double>, tip: SIMD3<Double>, direction: SIMD3<Double>, color: SIMD4<Float>, active: Bool)] {
        let drag = store.gizmoDrag
        return gizmoArrowGeometry().compactMap { a in
            // While a ring turns, the arrows step aside; while an arrow slides, only it shows.
            if let drag, drag.ring || drag.axis != a.axis { return nil }
            return (a.base, a.tip, a.direction, drag != nil ? ViewportRenderer.activeArrowColor : Self.orange, drag != nil)
        }
    }

    /// The manipulator's arrow or ring under a touch (arrows first: they are inside the rings).
    private func gizmoHit(at point: CGPoint) -> (axis: WorldAxis, ring: Bool, per: CGVector)? {
        guard store.moveGizmo != nil, let renderer else { return nil }
        var best: (WorldAxis, CGVector, CGFloat)?
        for a in gizmoArrowGeometry() {
            guard let p = renderer.camera.project(a.base, in: size), let q = renderer.camera.project(a.tip, in: size),
                  let m = renderer.camera.project(a.base + a.direction * 10, in: size) else { continue }
            let abx = q.x - p.x, aby = q.y - p.y
            let len2 = abx * abx + aby * aby
            // An arrow seen end on cannot be dragged: its ring and the other arrows can.
            guard len2 > 18 * 18 else { continue }
            let len = sqrt(len2)
            let t = min(max(((point.x - p.x) * abx + (point.y - p.y) * aby) / len2, -10 / len), 1 + 18 / len)
            let d = hypot(p.x + t * abx - point.x, p.y + t * aby - point.y)
            if d < 26, best == nil || d < best!.2 {
                best = (a.axis, CGVector(dx: (m.x - p.x) / 10, dy: (m.y - p.y) / 10), d)
            }
        }
        if let best { return (best.0, false, best.1) }
        if let hit = turnArrowHit(at: point) { return (hit.axis, true, hit.perRadian) }
        return nil
    }

    /// Mover's turn arrows: per axis a short curved arrow, pointed at both ends, in the quarter
    /// between the two slide arrows across that axis (the quarter facing the camera), just
    /// outside their tips. Points from one end to the other, and the frame it is drawn in.
    private static let turnRadius = 118.0
    private static let turnHalfSpan = 24.0 * .pi / 180
    private func turnArrow(_ axis: WorldAxis, radiusScale: Double = 1) -> [SIMD3<Double>]? {
        guard let g = store.moveGizmo, let renderer else { return nil }
        let mm = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height))
        let r = mm * Self.turnRadius * radiusScale
        let (e1, e2) = turnFrame(axis, g: g, eye: renderer.camera.eye)
        let steps = 16
        return (0...steps).map { i in
            let t = .pi / 4 - Self.turnHalfSpan + 2 * Self.turnHalfSpan * Double(i) / Double(steps)
            return g.centre + r * (cos(t) * e1 + sin(t) * e2)
        }
    }

    /// The two directions across `axis` whose quarter faces the camera.
    private func turnFrame(_ axis: WorldAxis, g: EngineStore.MoveGizmo, eye: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        let others: [WorldAxis] = switch axis {
        case .x: [.y, .z]
        case .y: [.z, .x]
        case .z: [.x, .y]
        }
        let toEye = eye - g.centre
        var e1 = g.vector(others[0]), e2 = g.vector(others[1])
        // In a sketch the plane's own axes: only the turn about its normal, in the quarter
        // between its two arrows.
        if g.arrows.count != 2 {
            if simd_dot(e1, toEye) < 0 { e1 = -e1 }
            if simd_dot(e2, toEye) < 0 { e2 = -e2 }
        }
        return (e1, e2)
    }

    /// While Mover turns something: the spokes from where it started, and where it will be.
    private func moveGizmoTurnLines() -> [(points: [SIMD3<Float>], color: SIMD4<Float>)] {
        guard let g = store.moveGizmo, let d = store.gizmoDrag, d.ring,
              let start = ring(d.axis, radiusScale: Self.turnRadius / Self.ringPoints)?.first else { return [] }
        let q = simd_quatd(angle: d.value * .pi / 180, axis: g.vector(d.axis))
        let spokes = [g.centre, start, g.centre, g.centre + q.act(start - g.centre)].map { SIMD3<Float>($0) }
        return [(spokes, SIMD4(0.95, 0.40, 0.05, 1)), (store.gizmoPreviewSegments, SIMD4(0.95, 0.45, 0.05, 1))]
    }

    /// The extrusion arrow's orange, for every arrow and ring of the manipulator (a colour per
    /// axis made them harder to read); brighter in hand.
    private static let orange = ViewportRenderer.arrowColor

    /// Mover's curved turn arrows (while one turns, its whole ring as a guide), or Girar's and a
    /// circular pattern's three rings with heads the way each turns.
    private func curvedArrows() -> [ViewportRenderer.CurvedArrow] {
        guard store.rotateHandle != nil, let renderer,
              !(store.sketch != nil && store.selectedConstraintID != nil) else { return [] }
        let mm = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height))
        if let g = store.moveGizmo {
            if let d = store.gizmoDrag {
                guard d.ring, let path = ring(d.axis, radiusScale: Self.turnRadius / Self.ringPoints) else { return [] }
                return [.init(path: path, color: ViewportRenderer.activeArrowColor, radius: 1.8)]
            }
            return g.rings.compactMap { axis in
                guard let path = turnArrow(axis), path.count > 1 else { return nil }
                // Each head goes on along the curve, its tip on it too.
                let n = path.count, step = simd_distance(path[0], path[1])
                let turn = 2 * Self.turnHalfSpan / Double(n - 1) * (17 * mm / step)
                let about = simd_normalize(simd_cross(path[0] - g.centre, path[n - 1] - g.centre))
                func beyond(_ p: SIMD3<Double>, _ a: Double) -> SIMD3<Double> {
                    g.centre + simd_quatd(angle: a, axis: about).act(p - g.centre)
                }
                return .init(path: path, heads: [(path[n - 1], beyond(path[n - 1], turn)), (path[0], beyond(path[0], -turn))],
                             color: Self.orange)
            }
        }
        // A circular pattern's chosen axis stays lit between drags.
        let dragging = store.rotateDragAxis ?? (store.activeTool?.kind == .patternCircular ? store.activeTool?.patternAxis : nil)
        return WorldAxis.allCases.compactMap { axis in
            guard let path = ring(axis) else { return nil }
            let active = dragging == axis
            var color = active ? ViewportRenderer.activeArrowColor : Self.orange
            color.w = dragging == nil || active ? 1 : 0.25
            // Heads at two places on the ring, pointing the positive way.
            let heads = [Self.ringSteps / 8, Self.ringSteps * 5 / 8].map { i in
                (from: path[i], tip: path[i] + simd_normalize(path[i + 1] - path[i - 1]) * mm * 15)
            }
            return .init(path: path, heads: heads, color: color, radius: active ? 2.8 : 2, headRadius: active ? 8 : 6.5)
        }
    }

    /// The curved turn arrow under a touch (generous: a fingertip and then some), with how many
    /// screen points one radian of positive turn moves the finger there.
    private func turnArrowHit(at point: CGPoint) -> (axis: WorldAxis, perRadian: CGVector)? {
        guard let g = store.moveGizmo, let renderer else { return nil }
        var best: (WorldAxis, CGVector, CGFloat)?
        for axis in g.rings {
            guard let pts = turnArrow(axis) else { continue }
            let screen = pts.map { renderer.camera.project($0, in: size) }
            for i in 0..<(screen.count - 1) {
                guard let a = screen[i], let b = screen[i + 1] else { continue }
                let abx = b.x - a.x, aby = b.y - a.y
                let len2 = max(abx * abx + aby * aby, 1)
                let t = min(max(((point.x - a.x) * abx + (point.y - a.y) * aby) / len2, -0.6), 1.6)
                let d = hypot(a.x + t * abx - point.x, a.y + t * aby - point.y)
                guard d < 34, best == nil || d < best!.2 else { continue }
                // Positive turn about the axis moves a point along axis × (p − centre).
                let p = pts[i]
                let tangent = simd_cross(g.vector(axis), p - g.centre)
                guard let s0 = renderer.camera.project(p, in: size),
                      let s1 = renderer.camera.project(p + tangent * 0.01, in: size) else { continue }
                best = (axis, CGVector(dx: (s1.x - s0.x) / 0.01, dy: (s1.y - s0.y) / 0.01), d)
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// Whether a touch lands on the manipulator's pivot (the dot in its middle).
    private func hitsPivot(at point: CGPoint) -> Bool {
        guard let g = store.moveGizmo, store.gizmoDrag == nil, let renderer,
              let c = renderer.camera.project(g.centre, in: size) else { return false }
        return hypot(c.x - point.x, c.y - point.y) <= 18
    }

    /// Moves the pivot under the finger: onto a corner, an edge's middle or a flat face's middle
    /// near it, else onto the picked bodies' surface (or the sketch plane), else it stays.
    private func dragPivot(to point: CGPoint, snaps: [SIMD3<Double>]) {
        guard let renderer else { return }
        let camera = renderer.camera
        var best: (SIMD3<Double>, CGFloat)?
        for p in snaps {
            guard let sp = camera.project(p, in: size) else { continue }
            let d = hypot(sp.x - point.x, sp.y - point.y)
            if d < 22, best == nil || d < best!.1 { best = (p, d) }
        }
        if let best {
            store.setGizmoPivot(best.0)
        } else if store.sketchGizmoOn, let plane = store.sketch?.plane, let hit = plane.intersect(camera.ray(at: point, in: size)) {
            store.setGizmoPivot(hit)
        } else if let layer = store.rotateSketch, store.gizmoKey?.hasPrefix("k:") == true,
                  let hit = layer.plane.intersect(camera.ray(at: point, in: size)) {
            store.setGizmoPivot(hit)
        } else if case .face(_, _, let p, _)? = ViewportPicker.face(along: camera.ray(at: point, in: size), meshes: store.gizmoMeshes) {
            store.setGizmoPivot(p)
        }
        redraw()
    }

    /// Millimetres along the arrow, or degrees about the ring, for the finger at `point`.
    private func gizmoValue(ring: Bool, per v: CGVector, to point: CGPoint) -> Double {
        let len2 = max(v.dx * v.dx + v.dy * v.dy, ring ? 400 : 0.0001)
        let along = Double(((point.x - strokeStartPoint.x) * v.dx + (point.y - strokeStartPoint.y) * v.dy) / len2)
        if ring {
            var deg = (along * 180 / .pi).truncatingRemainder(dividingBy: 360)
            if deg > 180 { deg -= 360 } else if deg < -180 { deg += 360 }
            return store.gizmoSnap ? (deg / 15).rounded() * 15 : deg.rounded()
        }
        return store.gizmoSnap ? along.rounded() : (along * 10).rounded() / 10
    }

    /// Only Escalar's preview of the scaled outline is drawn as lines here; the arrow is a solid
    /// mesh the renderer builds from `handleArrow`.
    private func handleSegments() -> [SIMD3<Float>] {
        if store.activeTool?.kind == .scale { return store.scalePreviewSegments }
        // The linear pattern's distance as a shaft from the object's centre to its arrow.
        if store.activeTool?.kind == .patternLinear, let h = store.toolHandle, let v = store.handleValue {
            return [SIMD3<Float>(h.origin), SIMD3<Float>(h.origin + h.direction * v)]
        }
        return []
    }

    private func handleArrow() -> (base: SIMD3<Double>, tip: SIMD3<Double>, direction: SIMD3<Double>)? {
        if let arrow = cornerArrow { return (arrow.base, arrow.tip, arrow.direction) }
        if store.activeTool?.kind == .scale { return nil }
        return handleTip.map { ($0.origin, $0.tip, $0.direction) }
    }

    /// The construction planes (a square with a smaller one in it), axes (a long line) and
    /// points (a small diamond): blue, the one being made orange, the references picked green.
    private func constructionLines() -> [(points: [SIMD3<Float>], color: SIMD4<Float>)] {
        guard let renderer else { return [] }
        let camera = renderer.camera
        let mmpp = camera.millimetresPerPoint(viewHeight: Double(size.height))
        let half = planeHalf(camera)
        func v(_ a: [Float]) -> SIMD3<Double> { SIMD3<Double>(a.map(Double.init)) }
        // The plane being made is drawn where its reference was tapped, not at the engine's origin
        // for it (often a far corner of the face).
        let focus: SIMD3<Double>? = store.activeTool?.constructRefs.lazy.compactMap { r -> SIMD3<Double>? in
            switch r {
            case .face(let p, _), .edge(let p), .vertex(let p): p
            default: nil
            }
        }.first
        func lines(_ c: ConstructionItem, near: SIMD3<Double>? = nil) -> [SIMD3<Float>] {
            guard c.origin.count == 3 else { return [] }
            var o = v(c.origin)
            switch c.kind {
            case "plane":
                guard c.dirX.count == 3, c.dirY.count == 3 else { return [] }
                let x = v(c.dirX), y = v(c.dirY)
                if let f = near {
                    let n = simd_normalize(simd_cross(x, y))
                    o = f - n * simd_dot(f - o, n)
                }
                var out: [SIMD3<Float>] = []
                for h in [half, half * 0.96] {
                    let q = [o - x * h - y * h, o + x * h - y * h, o + x * h + y * h, o - x * h + y * h]
                    for i in 0..<4 { out += [SIMD3<Float>(q[i]), SIMD3<Float>(q[(i + 1) % 4])] }
                }
                // A short tick out of the middle: which side is up.
                let n = simd_normalize(simd_cross(x, y))
                out += [SIMD3<Float>(o), SIMD3<Float>(o + n * mmpp * 18)]
                return out
            case "axis":
                guard c.dirX.count == 3 else { return [] }
                let d = simd_normalize(v(c.dirX)), reach = mmpp * 400
                // Dashed.
                var out: [SIMD3<Float>] = []
                let step = mmpp * 10
                var t = -reach
                while t < reach {
                    out += [SIMD3<Float>(o + d * t), SIMD3<Float>(o + d * min(t + step * 0.6, reach))]
                    t += step
                }
                return out
            default:
                let r = mmpp * 9
                let e: [SIMD3<Double>] = [[r, 0, 0], [0, r, 0], [0, 0, r]]
                var out: [SIMD3<Float>] = []
                for a in e { out += [SIMD3<Float>(o - a), SIMD3<Float>(o + a)] }
                return out
            }
        }
        var out: [(points: [SIMD3<Float>], color: SIMD4<Float>)] = []
        let picked = Set((store.activeTool?.constructRefs ?? []).compactMap { r -> String? in
            if case .item(let name, _) = r { return name }
            return nil
        })
        let shown = store.constructions.filter { !picked.contains($0.name) }.flatMap { lines($0) }
        if !shown.isEmpty { out.append((shown, SIMD4(0.25, 0.45, 0.90, 0.85))) }
        let chosen = store.constructions.filter { picked.contains($0.name) }.flatMap { lines($0) }
        if !chosen.isEmpty { out.append((chosen, SIMD4(0.15, 0.65, 0.30, 1))) }
        let made = store.constructionPreview.flatMap { lines($0, near: focus) }
        if !made.isEmpty { out.append((made, SIMD4(0.95, 0.45, 0.05, 1))) }
        // References tapped on the model: a marker at each.
        var marks: [SIMD3<Float>] = []
        for r in store.activeTool?.constructRefs ?? [] {
            let at: SIMD3<Double>
            switch r {
            case .face(let p, _), .edge(let p), .vertex(let p): at = p
            default: continue
            }
            let k = mmpp * 7
            let e: [SIMD3<Double>] = [[k, 0, 0], [0, k, 0], [0, 0, k]]
            for a in e { marks += [SIMD3<Float>(at - a), SIMD3<Float>(at + a)] }
        }
        if !marks.isEmpty { out.append((marks, SIMD4(0.15, 0.65, 0.30, 1))) }
        return out
    }

    /// Curvature combs of the sketch being edited: the teeth, and the line through their tips.
    private func analysisLines() -> [(points: [SIMD3<Float>], color: SIMD4<Float>)] {
        var out = constructionLines() + guidedLines()
        guard store.sketch != nil else { return out }
        let a = store.sketchAnalysis
        if !a.teeth.isEmpty { out.append((a.teeth.map { SIMD3<Float>($0) }, SIMD4(0.72, 0.52, 0.88, 0.9))) }
        if !a.envelope.isEmpty { out.append((a.envelope.map { SIMD3<Float>($0) }, SIMD4(0.50, 0.15, 0.75, 1))) }
        return out
    }

    /// What Barrido and Recubrir have picked, in green: each figure's outline (a face's, as a
    /// cross where it was tapped), and the path's lines; edges of the path get a cross too.
    private func guidedLines() -> [(points: [SIMD3<Float>], color: SIMD4<Float>)] {
        guard let renderer, let tool = store.activeTool, tool.kind.isGuided || tool.kind.isFaceTool else { return [] }
        let mmpp = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height))
        if tool.kind.isFaceTool {
            func mark(_ p: SIMD3<Double>) -> [SIMD3<Float>] {
                let r = mmpp * 8
                let axes: [SIMD3<Double>] = [[r, 0, 0], [0, r, 0], [0, 0, r]]
                return axes.flatMap { a in [SIMD3<Float>(p - a), SIMD3<Float>(p + a)] }
            }
            let picked = tool.facePicks.flatMap { mark($0.point) }
            var cut: [SIMD3<Float>] = tool.offsetEdge.map(mark) ?? []
            switch tool.cutter {
            case .face(_, let p, _)?: cut += mark(p)
            case .sketch(let id, _, let curves)?:
                let layer = store.sketchLayers.first { $0.id == id }
                if curves.isEmpty {
                    cut += (layer?.segments ?? []).map { SIMD3<Float>($0) }
                } else {
                    for c in curves { cut += (layer?.curveSegments[c] ?? []).map { SIMD3<Float>($0) } }
                }
            default: break
            }
            var out: [(points: [SIMD3<Float>], color: SIMD4<Float>)] = []
            if !picked.isEmpty { out.append((picked, SIMD4(0.15, 0.65, 0.30, 1))) }
            if !cut.isEmpty { out.append((cut, SIMD4(0.10, 0.55, 0.85, 1))) }
            return out
        }
        func cross(_ p: SIMD3<Double>, _ n: SIMD3<Double>? = nil) -> [SIMD3<Float>] {
            let r = mmpp * 8
            let axes: [SIMD3<Double>] = [[r, 0, 0], [0, r, 0], [0, 0, r]]
            return axes.flatMap { a in [SIMD3<Float>(p - a), SIMD3<Float>(p + a)] }
        }
        func outline(_ s: FeatureSection) -> [SIMD3<Float>] {
            switch s {
            case .region(let id, _, let index, _):
                guard let layer = store.sketchLayers.first(where: { $0.id == id }),
                      let profile = layer.profileShapes.first(where: { $0.index == index }) else { return [] }
                return profile.boundary.map { SIMD3<Float>(layer.plane.world($0)) }
            case .face(let p, let n, _): return cross(p, n)
            }
        }
        var picked: [SIMD3<Float>] = []
        let sections = tool.kind == .sweep ? [tool.sweepProfile].compactMap { $0 } : tool.loftSections
        for s in sections { picked += outline(s) }
        var path: [SIMD3<Float>] = []
        for piece in tool.sweepPath {
            switch piece {
            case .curve(let id, _, let curve):
                path += (store.sketchLayers.first { $0.id == id }?.curveSegments[curve] ?? []).map { SIMD3<Float>($0) }
            case .edge(_, let p): path += cross(p)
            }
        }
        var out: [(points: [SIMD3<Float>], color: SIMD4<Float>)] = []
        if !picked.isEmpty { out.append((picked, SIMD4(0.15, 0.65, 0.30, 1))) }
        if !path.isEmpty { out.append((path, SIMD4(0.10, 0.55, 0.85, 1))) }
        return out
    }

    /// Small squares on picked sketch points (orange), and on every point (grey) while a
    /// constraint that takes points waits for them.
    private func sketchPointLines() -> [(points: [SIMD3<Float>], color: SIMD4<Float>)] {
        guard let renderer, let plane = store.sketch?.plane, let info = store.constraintInfo, info.editing else { return [] }
        let d = renderer.camera.millimetresPerPoint(viewHeight: Double(size.height))
        func square(_ at: SIMD2<Double>, _ h: Double) -> [SIMD3<Float>] {
            let c: [SIMD2<Double>] = [at + [-h, -h], at + [h, -h], at + [h, h], at + [-h, h]]
            var out: [SIMD3<Float>] = []
            for i in 0..<4 { out += [SIMD3<Float>(plane.world(c[i])), SIMD3<Float>(plane.world(c[(i + 1) % 4]))] }
            // Filled look: a smaller square inside.
            let e: [SIMD2<Double>] = [at + [-h / 2, -h / 2], at + [h / 2, -h / 2], at + [h / 2, h / 2], at + [-h / 2, h / 2]]
            for i in 0..<4 { out += [SIMD3<Float>(plane.world(e[i])), SIMD3<Float>(plane.world(e[(i + 1) % 4]))] }
            return out
        }
        var out: [(points: [SIMD3<Float>], color: SIMD4<Float>)] = []
        if store.tool == .bridge {
            // Where a bridge can start or end (grey), and the end picked first (orange).
            let ends = info.pointOrder.filter { $0 != store.bridgeStart && store.isCurveEnd($0) }
            out.append((ends.compactMap { info.points[$0] }.flatMap { square($0, d * 3) }, SIMD4(0.35, 0.35, 0.40, 1)))
            if let id = store.bridgeStart, let at = info.points[id] {
                out.append((square(at, d * 5), SIMD4(0.95, 0.40, 0.05, 1)))
            }
        }
        // Open (red) and untied (orange) ends, ringed. The combs are thin lines, apart.
        let a = store.sketchAnalysis
        func ring(_ at: SIMD2<Double>, _ r: Double) -> [SIMD3<Float>] {
            let n = 20
            return (0..<n).flatMap { i -> [SIMD3<Float>] in
                let a0 = Double(i) / Double(n) * 2 * .pi, a1 = Double(i + 1) / Double(n) * 2 * .pi
                return [SIMD3<Float>(plane.world(at + r * SIMD2(cos(a0), sin(a0)))),
                        SIMD3<Float>(plane.world(at + r * SIMD2(cos(a1), sin(a1))))]
            }
        }
        if !a.openEnds.isEmpty {
            out.append((a.openEnds.flatMap { ring($0, d * 9) + ring($0, d * 7) }, SIMD4(0.90, 0.15, 0.15, 1)))
        }
        if !a.untiedEnds.isEmpty {
            out.append((a.untiedEnds.flatMap { ring($0, d * 9) + ring($0, d * 7) }, SIMD4(0.95, 0.55, 0.05, 1)))
        }
        if store.tool.picksCorners {
            // Where fillet and chamfer can work (grey), and the corners picked (orange).
            let all = store.sketchCorners.filter { !store.cornerPicks.contains($0.id) }.flatMap { square($0.at, d * 3) }
            out.append((all, SIMD4(0.35, 0.35, 0.40, 1)))
            let picked = store.cornerPicks.compactMap { info.points[$0] }.flatMap { square($0, d * 5) }
            out.append((picked, SIMD4(0.95, 0.40, 0.05, 1)))
        }
        if store.pendingConstraint == .coincident || store.pendingConstraint == .midpoint {
            let all = info.pointOrder.compactMap { info.points[$0] }.flatMap { square($0, d * 3) }
            out.append((all, SIMD4(0.35, 0.35, 0.40, 1)))
        }
        // Loose points (the point tool's) always show, as small squares.
        let loose = info.loosePoints.filter { !store.sketchSelection.contains($0) }.compactMap { info.points[$0] }.flatMap { square($0, d * 3) }
        if !loose.isEmpty { out.append((loose, SIMD4(0.15, 0.35, 0.85, 1))) }
        let picked = store.sketchSelection.compactMap { info.points[$0] }.flatMap { square($0, d * 5) }
        if !picked.isEmpty { out.append((picked, SIMD4(0.95, 0.40, 0.05, 1))) }
        return out
    }

    // MARK: - Constraint markers

    /// Puts a small marker beside every constrained curve of the sketch being edited (stacked
    /// outwards when a curve has several), and hands their screen points to the overlay.
    private func publishConstraintMarkers() {
        var out: [ConstraintMarker] = []
        if store.sketch != nil, let info = store.constraintInfo, info.editing, let renderer {
            var slots: [String: Int] = [:]
            for item in info.items {
                var primary = true
                // A tie of points (coincident, midpoint, on a curve) is marked at its point.
                let kind = item.kind.lowercased()
                if kind == "coincident" || kind == "midpoint" || kind == "point_on_curve",
                   let pid = item.points.first(where: { $0 != "origin" }) ?? item.points.first,
                   let at = info.points[pid], let plane = store.sketch?.plane,
                   let sp = renderer.camera.project(plane.world(at), in: size) {
                    let slot = slots[pid, default: 0]
                    slots[pid] = slot + 1
                    let p = CGPoint(x: sp.x + 16 + CGFloat(slot) * 28, y: sp.y - 18)
                    out.append(ConstraintMarker(id: item.id + "@" + pid, item: item, point: p, primary: true))
                    continue
                }
                for curve in item.curves.sorted() {
                    guard let pts = store.activeCurves[curve], pts.count >= 2 else { continue }
                    var k = pts.count / 2
                    if k % 2 == 1 { k -= 1 }
                    let a = pts[k], b = pts[min(k + 1, pts.count - 1)]
                    guard let sa = renderer.camera.project(a, in: size), let sb = renderer.camera.project(b, in: size),
                          let sm = renderer.camera.project((a + b) / 2, in: size) else { continue }
                    var nx = -(sb.y - sa.y), ny = sb.x - sa.x
                    let l = hypot(nx, ny)
                    if l < 1e-3 { nx = 0; ny = -1 } else { nx /= l; ny /= l }
                    if ny > 0 || (abs(ny) < 1e-3 && nx < 0) { nx = -nx; ny = -ny }
                    let slot = slots[curve, default: 0]
                    slots[curve] = slot + 1
                    let off = 20 + CGFloat(slot) * 30
                    let p = CGPoint(x: sm.x + nx * off, y: sm.y + ny * off)
                    guard p.x > -40, p.y > -40, p.x < size.width + 40, p.y < size.height + 40 else { continue }
                    out.append(ConstraintMarker(id: item.id + "@" + curve, item: item, point: p, primary: primary))
                    primary = false
                }
            }
        }
        let old = store.constraintMarkers
        let same = old.count == out.count && zip(old, out).allSatisfy { o, n in
            o.id == n.id && o.item == n.item && hypot(o.point.x - n.point.x, o.point.y - n.point.y) < 0.5
        }
        guard !same else { return }
        DispatchQueue.main.async { [store] in store.constraintMarkers = out }
    }

    // MARK: - Navigation

    func orbit(dx: CGFloat, dy: CGFloat) {
        renderer?.camera.orbit(dx: Double(dx), dy: Double(dy))
        redraw()
    }

    func pan(dx: CGFloat, dy: CGFloat) {
        renderer?.camera.pan(dx: Double(dx), dy: Double(dy), viewHeight: Double(size.height))
        redraw()
    }

    func zoom(by scale: CGFloat) {
        renderer?.camera.zoom(by: Double(scale))
        redraw()
    }

    func fitView() {
        guard let renderer else { return }
        if let bounds = renderer.bounds { renderer.camera.fit(min: bounds.0, max: bounds.1) }
        redraw()
    }

    /// Sends the camera's axes to the gizmo when the view has turned (not on every pan or zoom).
    private func publishCamera() {
        guard let renderer else { return }
        let b = renderer.camera.basis
        let old = store.cameraBasis
        guard simd_distance(b.right, old.right) > 1e-3 || simd_distance(b.up, old.up) > 1e-3 else { return }
        DispatchQueue.main.async { [store] in store.cameraBasis = b }
    }

    private func redraw() {
        publishCamera()
        renderer?.handleSegments = handleSegments()
        renderer?.handleArrow = handleArrow()
        renderer?.gizmoArrows = gizmoArrows()
        renderer?.curvedArrows = curvedArrows()
        renderer?.handleActive = { if case .handle = modelStroke { true } else { false } }()
        renderer?.gizmoLines = gizmoLines() + measureLines()
        renderer?.analysisLines = analysisLines()
        applySection()
        publishHandlePoint()
        publishMeasureLabel()
        publishConstraintMarkers()
        updatePreview()
        view?.setNeedsDisplay()
    }

    func undo() { store.undoManager?.undo() }
    func redo() { store.undoManager?.redo() }

    func pencilTap() {
        // Double-tap swaps between the current tool and the last one, as in drawing apps.
        let previous = store.previousTool
        if previous.isSketchTool, store.sketch == nil { return }
        store.tool = previous
    }

    func pencilSqueeze(at point: CGPoint?) { onSqueeze(point) }
}
