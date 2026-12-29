import Foundation
import CoreFoundation
import simd

// MARK: - Constraints

/// An editable attribute shown when a sketch object is picked (radius, diameter, length, or a
/// driving dimension already on it).
struct SketchAttributeField: Identifiable {
    enum Target {
        case dimension(SketchConstraintItem)
        case curveAttribute(curve: String, kind: CurveAttributeKind)
    }
    enum CurveAttributeKind { case length, radius, diameter, arcLength }
    let id: String
    let title: String
    let value: Double
    let unit: String
    let target: Target
}

/// One constraint or dimension of a sketch, as `sketch.inspect` lists it.
struct SketchConstraintItem: Identifiable, Equatable {
    let id: String
    let kind: String
    let title: String
    /// The parameter a dimension drives, and its expression and value.
    let param: String?
    let expression: String?
    let value: Double?
    /// The curves it ties, by id.
    let curves: Set<String>
    /// The points it ties (coincident, midpoint, symmetry…), by id.
    var points: [String] = []

    /// The engine's angle dimensions (their values are radians; the app shows degrees).
    static let angleKinds: Set<String> = ["angle", "line_angle", "arc_sweep"]
    var isAngle: Bool { Self.angleKinds.contains(kind.lowercased()) }
    /// The unit a bare number in the editor means.
    var unit: String { isAngle ? "°" : "mm" }
}

/// A curve of the sketch being edited, in sketch coordinates: what snapping aims at.
struct SketchCurveGeo: Equatable {
    let id: String
    let type: String
    let start: String?, end: String?, center: String?
    let startAt: SIMD2<Double>?, endAt: SIMD2<Double>?, centerAt: SIMD2<Double>?
    let radius: Double?
}

/// A sketch's constraints, and its curves' kinds (line, circle, arc…), for the panel.
struct ConstraintInfo: Equatable {
    let sketch: UInt64
    let name: String
    let editing: Bool
    let items: [SketchConstraintItem]
    let curveKinds: [String: String]
    let fullyConstrained: Bool
    let dof: Int?
    /// Every point of the sketch (ends, centres, loose points, the origin), in sketch coordinates.
    let points: [String: SIMD2<Double>]
    let pointOrder: [String]
    /// Lines, circles and arcs as geometry, for snapping.
    let geometry: [SketchCurveGeo]
    /// Points that belong to no curve (drawn with the point tool), the origin left out.
    let loosePoints: [String]
    /// Curves that follow something else (text, projections, sections): not drawn by hand.
    let linkedCurves: Set<String>

    /// A picked id's kind: a curve's type, or "point".
    func kind(of id: String) -> String { curveKinds[id] ?? (points[id] != nil ? "point" : "") }

    init?(inspectReply text: String, editing: Bool) {
        guard let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let id = (root["id"] as? NSNumber)?.uint64Value else { return nil }
        sketch = id
        name = root["name"] as? String ?? "Boceto"
        self.editing = editing
        fullyConstrained = root["fully_constrained"] as? Bool ?? false
        dof = (root["dof"] as? NSNumber)?.intValue
        let curves = root["curves"] as? [[String: Any]] ?? []
        let curveIDs = curves.map { $0["id"] as? String ?? "" }
        var kinds: [String: String] = [:]
        for c in curves {
            if let id = c["id"] as? String { kinds[id] = c["type"] as? String ?? "" }
        }
        curveKinds = kinds
        linkedCurves = Set(curves.compactMap { c -> String? in
            guard let id = c["id"] as? String, let link = c["link"], !(link is NSNull) else { return nil }
            return id
        })
        let pointList = root["points"] as? [[String: Any]] ?? []
        let pointIDs = pointList.map { $0["id"] as? String ?? "" }
        func vec(_ any: Any?) -> SIMD2<Double>? {
            guard let a = any as? [NSNumber], a.count >= 2 else { return nil }
            return SIMD2(a[0].doubleValue, a[1].doubleValue)
        }
        var pts: [String: SIMD2<Double>] = [:]
        for p in pointList { if let id = p["id"] as? String, let at = vec(p["at"]) { pts[id] = at } }
        points = pts
        pointOrder = pointIDs
        var owned: Set<String> = ["origin"]
        for c in curves {
            for k in ["start", "end", "center"] { if let p = c[k] as? String { owned.insert(p) } }
            for p in c["points"] as? [String] ?? [] { owned.insert(p) }
        }
        // Points of linked geometry (text, projections) are the link's, not loose.
        for p in pointList where !(p["link"] == nil || p["link"] is NSNull) {
            if let id = p["id"] as? String { owned.insert(id) }
        }
        loosePoints = pointIDs.filter { !owned.contains($0) && !$0.isEmpty }
        geometry = curves.compactMap { c in
            guard let id = c["id"] as? String else { return nil }
            // A spline lists its points: its first and last are its ends, unless it closes.
            let pts = (c["closed"] as? Bool ?? false) ? [] : (c["points"] as? [String] ?? [])
            return SketchCurveGeo(id: id, type: c["type"] as? String ?? "",
                                  start: c["start"] as? String ?? pts.first, end: c["end"] as? String ?? pts.last,
                                  center: c["center"] as? String,
                                  startAt: vec(c["start_at"]), endAt: vec(c["end_at"]), centerAt: vec(c["center_at"]),
                                  radius: (c["radius"] as? NSNumber)?.doubleValue)
        }
        let curveKeys: Set<String> = ["l", "l1", "l2", "a", "b", "c", "c1", "c2", "e", "curve", "line", "circle", "arc"]
        let pointKeys: Set<String> = ["p", "q", "p1", "p2", "point", "pt"]
        var found: [SketchConstraintItem] = (root["constraints"] as? [[String: Any]] ?? []).compactMap { c in
            guard let id = c["id"] as? String else { return nil }
            var tied = Set<String>()
            var tiedPoints: [String] = []
            for (k, v) in c {
                // `NSNumber(0) is Bool` holds in Swift, so a real JSON bool is told apart by its type.
                guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { continue }
                let i = n.intValue
                if curveKeys.contains(k), curveIDs.indices.contains(i) { tied.insert(curveIDs[i]) }
                if pointKeys.contains(k), pointIDs.indices.contains(i) {
                    let pid = pointIDs[i]
                    tiedPoints.append(pid)
                    let owner = String(pid.split(separator: ".").first ?? Substring(pid))
                    if kinds[owner] != nil { tied.insert(owner) }
                }
            }
            let kind = c["type"] as? String ?? ""
            let name = c["name"] as? String ?? kind
            var value = (c["value"] as? NSNumber)?.doubleValue
            // An angle's value comes in radians; its expression (and the panel) in degrees.
            if SketchConstraintItem.angleKinds.contains(kind.lowercased()), let v = value { value = v * 180 / .pi }
            return SketchConstraintItem(id: id, kind: kind, title: Self.title(name: name, kind: kind), param: c["param"] as? String,
                                        expression: c["expression"] as? String, value: value,
                                        curves: tied, points: tiedPoints.sorted())
        }
        // Fijar is a flag on the curve, not a constraint: shown (and removed) as one all the same.
        // `fixed` is also true for a linked curve (a projection, an include): that one is held by
        // its link, not by a Fija that could be removed. And a curve a Fix constraint already
        // lists is not listed twice.
        let fixedByConstraint = Set(found.filter { $0.kind.lowercased() == "fix" }.flatMap(\.curves))
        for c in curves where c["fixed"] as? Bool == true && c["link"] == nil {
            guard let cid = c["id"] as? String, !fixedByConstraint.contains(cid) else { continue }
            found.append(SketchConstraintItem(id: Self.fixedPrefix + cid, kind: "fixed", title: "Fija", param: nil,
                                              expression: nil, value: nil, curves: [cid]))
        }
        items = found
    }

    static let fixedPrefix = "fixed:"

    static func title(name: String, kind: String) -> String {
        switch kind.lowercased() {
        case "coincident": "Coincidente"
        case "horizontal": "Horizontal"
        case "vertical": "Vertical"
        case "parallel": "Paralela"
        case "perpendicular": "Perpendicular"
        case "tangent": "Tangente"
        case "equal": "Igual"
        case "fix", "fixed": "Fija"
        case "concentric": "Concéntrica"
        case "collinear": "Colineal"
        case "midpoint": "Punto medio"
        case "symmetry", "symmetric": "Simétrica"
        case "point_on_curve", "on_curve": "Sobre la curva"
        case "length": "Longitud"
        case "distance", "distance_x", "distance_y", "horizontal_distance", "vertical_distance": "Distancia"
        case "radius": "Radio"
        case "diameter": "Diámetro"
        case "angle", "line_angle": "Ángulo"
        case "arc_sweep": "Barrido"
        case "arc_length": "Longitud de arco"
        default: kind.contains("distance") ? "Distancia" : name
        }
    }
}

/// A constraint the picked curves could take.
struct ConstraintAction: Identifiable {
    let title: String
    let symbol: String
    let command: String
    let params: [String: Any]
    var id: String { title }
}

extension EngineStore {
    /// Reads the constraints of the sketch being edited, else of the picked sketch.
    func reloadConstraints() {
        let editing = sketch != nil
        let id = sketch?.id ?? selection.first?.sketchID
        guard let id else {
            if constraintInfo != nil { constraintInfo = nil }
            if sketchAnalysis != SketchAnalysis() { sketchAnalysis = SketchAnalysis() }
            return
        }
        let box = self.box
        let combs = showCombs, ends = showLooseEnds
        worker.async {
            let reply = try? box.engine.execute(command: "sketch.inspect", paramsJson: "{\"sketch\": \(id)}")
            let info = reply.flatMap { ConstraintInfo(inspectReply: $0, editing: editing) }
            let analysis = editing && (combs || ends)
                ? Self.analysis(of: id, info: info, combs: combs, ends: ends, engine: box.engine) : SketchAnalysis()
            Task { @MainActor in
                if self.sketchAnalysis != analysis { self.sketchAnalysis = analysis }
                // Only for the sketch still worked on: a slower reply for one left meanwhile
                // must not overwrite the next one's.
                let still = self.sketch?.id ?? self.selection.first?.sketchID
                guard still == id, (self.sketch != nil) == editing else {
                    if still == nil { self.constraintInfo = nil }
                    return
                }
                self.constraintInfo = info
            }
        }
    }

    /// What a constraint would do with the curves picked now.
    func constraintStatus(_ kind: SketchConstraintKind) -> SketchConstraintKind.Status {
        guard let info = constraintInfo, info.editing else { return .invalid("Edita un boceto para añadir restricciones.") }
        return kind.status(picked: sketchSelection, kinds: sketchSelection.map { info.kind(of: $0) })
    }

    /// A tap on a constraint in the panel: applied at once when the picked curves are enough,
    /// else it waits for the curves still missing (tapped next, in the drawing).
    func chooseConstraint(_ kind: SketchConstraintKind) {
        selectedConstraintID = nil
        if pendingConstraint == kind {
            pendingConstraint = nil
            return
        }
        switch constraintStatus(kind) {
        case .ready(let commands):
            pendingConstraint = nil
            applyConstraint(kind, commands)
        case .needsMore:
            pendingConstraint = kind
            // The missing curves are picked with taps, so drawing stops.
            if tool != .select { tool = .select }
        case .invalid(let why):
            pendingConstraint = nil
            message = why
        }
    }

    /// The pick changed while a constraint waits for curves.
    func advancePendingConstraint() {
        guard let kind = pendingConstraint, !sketchSelection.isEmpty else { return }
        switch constraintStatus(kind) {
        case .ready(let commands):
            pendingConstraint = nil
            applyConstraint(kind, commands)
        case .needsMore:
            break
        case .invalid(let why):
            message = why
            sketchSelection.removeLast()
        }
    }

    func cancelPendingConstraint() { pendingConstraint = nil }

    private func applyConstraint(_ kind: SketchConstraintKind, _ commands: [(String, [String: Any])]) {
        for (i, (command, params)) in commands.enumerated() {
            run(command, params, done: { _ in
                if i == commands.count - 1 {
                    self.sketchSelection = []
                    self.reloadConstraints()
                }
            })
        }
    }

    /// Removes a constraint or dimension from its sketch.
    func deleteConstraint(_ item: SketchConstraintItem) {
        guard let info = constraintInfo else { return }
        var params: [String: Any] = ["entities": [item.id]]
        if !info.editing { params["sketch"] = info.sketch }
        if selectedConstraintID == item.id { selectedConstraintID = nil }
        if item.id.hasPrefix(ConstraintInfo.fixedPrefix) {
            var unfix: [String: Any] = ["entities": Array(item.curves), "fixed": false]
            if !info.editing { unfix["sketch"] = info.sketch }
            run("sketch.constraint.fix", unfix) { _ in self.reloadConstraints() }
            return
        }
        run("sketch.delete", params) { _ in self.reloadConstraints() }
    }

    /// Sets a dimension's value (a number in the design's units, or an expression).
    func setDimension(_ item: SketchConstraintItem, to text: String) {
        guard let param = item.param else { return }
        var expression = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "°", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !expression.isEmpty else { return }
        // A bare number means degrees for an angle and millimetres otherwise, as the panel shows.
        if Double(expression) != nil { expression += item.isAngle ? " deg" : " mm" }
        run("parameters.change", ["name": param, "expression": expression], undoable: true) { _ in self.reloadConstraints() }
    }
}


/// What a point being drawn snapped to.
enum SnapKind: String, Equatable {
    case endpoint, midpoint, center, quadrant, intersection, onCurve, origin, axisX, axisY
    case horizontal, vertical, perpendicular, loopStart, grid

    var title: String {
        switch self {
        case .endpoint: "Extremo"
        case .midpoint: "Punto medio"
        case .center: "Centro"
        case .quadrant: "Cuadrante"
        case .intersection: "Intersección"
        case .onCurve: "Sobre la curva"
        case .origin: "Origen"
        case .axisX: "Eje X"
        case .axisY: "Eje Y"
        case .horizontal: "Horizontal"
        case .vertical: "Vertical"
        case .perpendicular: "Perpendicular"
        case .loopStart: "Cerrar"
        case .grid: "Cuadrícula"
        }
    }

    var symbol: String {
        switch self {
        case .endpoint, .loopStart: "square"
        case .midpoint: "triangle"
        case .center, .origin: "plus.circle"
        case .quadrant: "diamond"
        case .intersection: "xmark"
        case .onCurve: "circle.dotted"
        case .axisX, .axisY: "line.diagonal"
        case .horizontal: "arrow.left.and.right"
        case .vertical: "arrow.up.and.down"
        case .perpendicular: "angle"
        case .grid: "grid"
        }
    }
}

/// A constraint a snapped point brings with it once drawn.
enum SnapLink: Equatable {
    case point(String), midpoint(String), onCurve(String), perpendicular(String), horizontal, vertical

    /// Ties of the point itself (not of the line drawn to it).
    var isPointLink: Bool {
        switch self {
        case .point, .midpoint, .onCurve: true
        default: false
        }
    }
}

/// Where a point being drawn lands, what it snapped to, and the ties that brings.
struct SketchSnap: Equatable {
    var at: SIMD2<Double>
    var kind: SnapKind
    var links: [SnapLink] = []
}

/// A drawn point and the ties to add for it; `from` is the previous vertex (for its line).
struct PendingSnap {
    let at: SIMD2<Double>
    let from: SIMD2<Double>?
    let links: [SnapLink]
}

/// The snap label on screen.
struct SnapIndicator: Equatable {
    let point: CGPoint
    let kind: SnapKind
}

/// A marker beside a constrained curve, in view points. A constraint on two curves has one by
/// each; `primary` is the one its editor opens from.
struct ConstraintMarker: Identifiable, Equatable {
    let id: String
    let item: SketchConstraintItem
    let point: CGPoint
    let primary: Bool
}

/// The constraints and dimensions the panel offers, in its order.
enum SketchConstraintKind: String, CaseIterable, Identifiable {
    case horizontal, vertical, coincident, midpoint, parallel, perpendicular, tangent, equal, concentric, collinear, symmetric, fixed
    case length, distance, angle, radius, diameter

    var id: String { rawValue }
    var isDimension: Bool { [.length, .distance, .angle, .radius, .diameter].contains(self) }

    var title: String {
        switch self {
        case .horizontal: "Horizontal"
        case .vertical: "Vertical"
        case .coincident: "Coincidente"
        case .midpoint: "Punto medio"
        case .parallel: "Paralela"
        case .perpendicular: "Perpendicular"
        case .tangent: "Tangente"
        case .equal: "Igual"
        case .concentric: "Concéntrica"
        case .collinear: "Colineal"
        case .symmetric: "Simétrica"
        case .fixed: "Fijar"
        case .length: "Longitud"
        case .distance: "Distancia"
        case .angle: "Ángulo"
        case .radius: "Radio"
        case .diameter: "Diámetro"
        }
    }

    /// What to pick, for the hint while it waits.
    var needs: String {
        switch self {
        case .horizontal, .vertical: "una o más líneas"
        case .coincident: "dos puntos, dos líneas, dos círculos o arcos, o un punto y una curva"
        case .midpoint: "un punto y una línea"
        case .parallel, .perpendicular, .collinear: "dos líneas"
        case .tangent: "una línea y un círculo o arco, o dos círculos"
        case .equal: "dos o más líneas, o dos o más círculos"
        case .concentric: "dos círculos o arcos"
        case .symmetric: "dos curvas y después la línea que hace de eje"
        case .fixed: "las curvas que no deben moverse"
        case .length: "una línea"
        case .distance: "dos curvas"
        case .angle: "dos líneas"
        case .radius, .diameter: "un círculo o arco"
        }
    }

    /// How many curves it takes at least.
    var picks: Int {
        switch self {
        case .horizontal, .vertical, .fixed, .length, .radius, .diameter: 1
        case .symmetric: 3
        default: 2
        }
    }

    enum Status {
        case ready([(String, [String: Any])])
        case needsMore(Int)
        case invalid(String)
    }

    /// Checks the picked curves (and their kinds: line, circle, arc…) against what it takes.
    func status(picked: [String], kinds: [String]) -> Status {
        let line = { (k: String) in k == "line" }
        let round = { (k: String) in k == "circle" || k == "arc" }
        let wrong = Status.invalid("«\(title)» necesita \(needs).")
        let missing = max(picks - picked.count, 0)
        if picked.isEmpty { return .needsMore(picks) }
        switch self {
        case .horizontal, .vertical:
            guard kinds.allSatisfy(line) else { return wrong }
            let command = self == .horizontal ? "sketch.constraint.horizontal" : "sketch.constraint.vertical"
            return .ready(picked.map { (command, ["line": $0]) })
        case .parallel, .perpendicular, .collinear:
            guard kinds.allSatisfy(line) else { return wrong }
            if missing > 0 { return .needsMore(missing) }
            let command = "sketch.constraint.\(rawValue)"
            return .ready(picked.dropFirst().map { (command, ["a": picked[0], "b": $0]) })
        case .tangent:
            guard picked.count <= 2 else { return wrong }
            if missing > 0 { return kinds.allSatisfy { line($0) || round($0) } ? .needsMore(missing) : wrong }
            guard kinds.contains(where: round) else { return wrong }
            return .ready([("sketch.constraint.tangent", ["a": picked[0], "b": picked[1]])])
        case .equal:
            guard kinds.allSatisfy(line) || kinds.allSatisfy(round) else { return wrong }
            if missing > 0 { return .needsMore(missing) }
            if picked.count == 2 { return .ready([("sketch.constraint.equal", ["a": picked[0], "b": picked[1]])]) }
            return .ready([("sketch.constraint.equal", ["curves": picked])])
        case .concentric:
            guard kinds.allSatisfy(round) else { return wrong }
            if missing > 0 { return .needsMore(missing) }
            return .ready(picked.dropFirst().map { ("sketch.constraint.concentric", ["a": picked[0], "b": $0]) })
        case .symmetric:
            guard picked.count <= 3 else { return wrong }
            if missing > 0 { return .needsMore(missing) }
            guard line(kinds[2]), kinds[0] == kinds[1] || (round(kinds[0]) && round(kinds[1])) else { return wrong }
            return .ready([("sketch.constraint.symmetry", ["a": picked[0], "b": picked[1], "line": picked[2]])])
        case .coincident:
            guard picked.count <= 2 else { return wrong }
            if kinds.contains("point") {
                if missing > 0 { return .needsMore(missing) }
                // The point goes first; with two points either order works.
                let (a, b) = kinds[0] == "point" ? (picked[0], picked[1]) : (picked[1], picked[0])
                return .ready([("sketch.constraint.coincident", ["a": a, "b": b])])
            }
            // Two straight lines (made collinear) or two circles/arcs (concentric and equal) are
            // accepted by the engine's Coincident too.
            guard kinds.allSatisfy(line) || kinds.allSatisfy(round) else { return wrong }
            if missing > 0 { return .needsMore(missing) }
            return .ready([("sketch.constraint.coincident", ["a": picked[0], "b": picked[1]])])
        case .midpoint:
            guard picked.count <= 2, kinds.allSatisfy({ $0 == "point" || line($0) }),
                  kinds.filter({ $0 == "point" }).count <= 1, kinds.filter(line).count <= 1 else { return wrong }
            if missing > 0 { return .needsMore(missing) }
            let (a, b) = kinds[0] == "point" ? (picked[0], picked[1]) : (picked[1], picked[0])
            return .ready([("sketch.constraint.midpoint", ["a": a, "b": b])])
        case .fixed:
            return .ready([("sketch.constraint.fix", ["entities": picked])])
        case .length:
            guard picked.count == 1, line(kinds[0]) else { return wrong }
            return .ready([("sketch.dimension", ["entities": picked, "type": "length"])])
        case .radius, .diameter:
            guard picked.count == 1, round(kinds[0]) else { return wrong }
            return .ready([("sketch.dimension", ["entities": picked, "type": rawValue])])
        case .angle:
            guard picked.count <= 2, kinds.allSatisfy(line) else { return wrong }
            if missing > 0 { return .needsMore(missing) }
            return .ready([("sketch.dimension", ["entities": picked, "type": "angle"])])
        case .distance:
            guard picked.count <= 2 else { return wrong }
            if missing > 0 { return .needsMore(missing) }
            return .ready([("sketch.dimension", ["entities": picked])])
        }
    }
}
