import CoreText
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import simd

/// What the Pencil (or a finger, in finger-drawing mode) does in the viewport while sketching.
enum Tool: String, CaseIterable, Identifiable {
    case select, line, arc, spline, rectangle, circle, ellipse, polygon, slot, text, point, fillet, chamfer, project, bridge, intersect, trim, extend, split
    var id: String { rawValue }

    /// Tools that draw new curves (or points, or text).
    var isSketchTool: Bool { !(self == .select || picksCurves) }
    /// Tools that act on the curve you tap.
    var picksCurves: Bool { [.trim, .extend, .split, .fillet, .chamfer, .project, .bridge, .intersect].contains(self) }
    /// Tools that work on the corners where two curves meet.
    var picksCorners: Bool { self == .fillet || self == .chamfer }
    /// Tools whose shape takes more than one stroke or tap: the points so far wait in
    /// `EngineStore.openClicks` until the last one comes.
    var takesClicks: Bool { [.arc, .spline, .ellipse, .polygon, .slot].contains(self) }
    static let drawing: [Tool] = [.line, .rectangle, .circle]
    /// The sketch mode's left bar: pick, draw, then cut and grow.
    static let sketchRail: [Tool] = [.select, .line, .arc, .spline, .rectangle, .circle, .ellipse, .polygon,
                                     .slot, .text, .point, .fillet, .chamfer, .bridge, .project, .intersect,
                                     .trim, .extend, .split]

    var title: String {
        switch self {
        case .select: "Seleccionar"
        case .line: "Línea"
        case .arc: "Arco"
        case .spline: "Spline"
        case .rectangle: "Rectángulo"
        case .circle: "Círculo"
        case .ellipse: "Elipse"
        case .polygon: "Polígono"
        case .slot: "Ranura"
        case .text: "Texto"
        case .point: "Punto"
        case .fillet: "Redondeo"
        case .chamfer: "Chaflán"
        case .project: "Proyectar"
        case .bridge: "Curva puente"
        case .intersect: "Intersección"
        case .trim: "Recortar"
        case .extend: "Extender"
        case .split: "Dividir"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .line: "line.diagonal"
        case .arc: "rainbow"
        case .spline: "scribble"
        case .rectangle: "rectangle"
        case .circle: "circle"
        case .ellipse: "oval"
        case .polygon: "hexagon"
        case .slot: "capsule"
        case .text: "textformat"
        case .point: "smallcircle.filled.circle"
        case .fillet: "square.dashed.inset.filled"
        case .chamfer: "skew"
        case .project: "square.on.square.dashed"
        case .bridge: "point.topleft.down.to.point.bottomright.curvepath"
        case .intersect: "square.split.diagonal"
        case .trim: "scissors"
        case .extend: "arrow.up.right.and.arrow.down.left.rectangle"
        case .split: "line.diagonal.arrow"
        }
    }
}

/// How the arc tool draws: through three points, or leaving the end of a curve tangent to it.
enum ArcMode: String, CaseIterable, Identifiable {
    case threePoint, tangent
    var id: String { rawValue }
    var title: String { self == .threePoint ? "3 puntos" : "Tangente" }
}

/// How the spline tool reads its points: the curve passes through them, or they pull it.
enum SplineMode: String, CaseIterable, Identifiable {
    case fit, control
    var id: String { rawValue }
    var title: String { self == .fit ? "Interpolada" : "Puntos de control" }
}

/// A polygon's size: to its corners (inscribed in the circle) or to its sides' middles.
enum PolygonMode: String, CaseIterable, Identifiable {
    case inscribed, circumscribed
    var id: String { rawValue }
    var title: String { self == .inscribed ? "Inscrito" : "Circunscrito" }
}

/// How smoothly a bridge curve meets the curves it joins: tangent (G1) up to matching their
/// curvature and its rates of change (G2…G4).
enum BridgeContinuity: String, CaseIterable, Identifiable {
    case g1, g2, g3, g4
    var id: String { rawValue }
    var title: String {
        switch self {
        case .g1: "Tangente (G1)"
        case .g2: "Curvatura (G2)"
        case .g3: "G3"
        case .g4: "G4"
        }
    }
}

/// The sketch analyses shown while editing: open and untied ends (sketch coordinates), and
/// curvature combs (world segments, two points each).
struct SketchAnalysis: Equatable {
    var openEnds: [SIMD2<Double>] = []
    var untiedEnds: [SIMD2<Double>] = []
    var teeth: [SIMD3<Double>] = []
    var envelope: [SIMD3<Double>] = []
}

/// A sketch tool value typed in the calculator.
enum SketchToolEntry: Equatable {
    case polygonSides, textHeight, filletRadius, chamferDistance, chamferDistance2, chamferAngle
}

/// How a sketch chamfer is measured: one distance on both sides, two distances, or a distance
/// and an angle (both from the corner's first line).
enum ChamferMode: String, CaseIterable, Identifiable {
    case equal, twoDistances, distanceAngle
    var id: String { rawValue }
    var title: String {
        switch self {
        case .equal: "Distancia igual"
        case .twoDistances: "Dos distancias"
        case .distanceAngle: "Distancia y ángulo"
        }
    }
}

/// A corner of the sketch being rounded or cut: where it is, and the two lines' directions
/// from it (in the engine's order: `a` is the first of the two curves). Only corners of two
/// lines have them; one with an arc is rounded too, without its shape shown beforehand.
struct SketchCorner {
    let id: String
    let at: SIMD2<Double>
    /// Unit directions along the first and second line, away from the corner, and their lengths.
    let lines: (u: SIMD2<Double>, v: SIMD2<Double>, lu: Double, lv: Double)?
    /// The points at the lines' other ends (a side shared with another picked corner holds
    /// only half of each).
    var far: (String?, String?) = (nil, nil)

    /// Half the angle between the lines.
    var halfAngle: Double? {
        guard let l = lines else { return nil }
        let c = min(max(simd_dot(l.u, l.v), -1), 1)
        let h = acos(c) / 2
        return h > 1e-3 && h < .pi / 2 - 1e-3 ? h : nil
    }
    /// The direction into the corner's angle (between the lines).
    var bisector: SIMD2<Double>? {
        guard let l = lines, halfAngle != nil else { return nil }
        return simd_normalize(l.u + l.v)
    }
}

/// Where a text goes and what it says, while its sheet is open.
struct TextPlacement: Identifiable, Equatable {
    let id = UUID()
    let at: SIMD2<Double>
}

/// The text tool's settings, kept for the next text.
struct TextSettings: Equatable {
    var text = "Texto"
    var height = 5.0
    /// An installed family; nil is the engine's own Liberation Sans.
    var font: String?
    var bold = false
    var italic = false

    /// The families worth offering: the engine's own and a few the iPad always has.
    static let allFonts: [String?] = [nil, "Helvetica", "Helvetica Neue", "Avenir Next", "Futura", "Courier New", "Georgia", "Times New Roman"]
    /// Those offered: only families whose file the app can read (the engine reads the file
    /// itself, so a font the system draws from somewhere out of reach would fail).
    static let fonts: [String?] = allFonts.filter { family in
        guard let family else { return true }
        guard let url = fontURL(family) else { return false }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    /// The file a family's regular face is in, as the system has it; nil when the system has
    /// no such family (CoreText then hands back a stand-in with another name).
    static func fontURL(_ family: String) -> URL? {
        let font = CTFontCreateWithName(family as CFString, 12, nil)
        let got = CTFontCopyFamilyName(font) as String
        guard got.caseInsensitiveCompare(family) == .orderedSame else { return nil }
        return CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL
    }
    static func title(_ font: String?) -> String { font ?? "Liberation Sans (incluida)" }
}

/// Something picked in the viewport or the history.
enum Selection: Equatable {
    /// A face: the point is where the pick hit it, on the face itself.
    case face(body: String, face: UInt32, point: SIMD3<Double>, normal: SIMD3<Double>)
    /// An edge: a point on it, which is what SolidCraft's edge parameters take.
    case edge(body: String, point: SIMD3<Double>)
    /// A finished sketch, picked on one of its curves or in the history.
    case sketch(id: UInt64, name: String)
    /// One closed region of a finished sketch, picked by tapping inside it: extrude or revolve
    /// just that region (a circle among other shapes) instead of the whole sketch.
    case profile(sketch: UInt64, name: String, index: Int, curves: [String])
    /// Any other feature, picked in the history.
    case feature(id: UInt64, name: String)
    /// A whole body (from a face's context menu: "Seleccionar cuerpo").
    case body(name: String)

    var isFace: Bool { if case .face = self { true } else { false } }
    var isEdge: Bool { if case .edge = self { true } else { false } }
    var isProfile: Bool { if case .profile = self { true } else { false } }
    var sketchID: UInt64? {
        switch self {
        case .sketch(let id, _), .profile(let id, _, _, _): id
        default: nil
        }
    }
    var featureID: UInt64? {
        switch self {
        case .sketch(let id, _), .feature(let id, _), .profile(let id, _, _, _): id
        default: nil
        }
    }
}

/// A sketch's curves, ready to draw.
struct SketchLayer: Identifiable, Equatable {
    let id: UInt64
    var name: String
    var plane: SketchPlane
    /// Pairs of world points, one pair per segment.
    var segments: [SIMD3<Float>]
    /// Closed regions the solver found: what an extrude can use.
    var profiles: Int
    var profileShapes: [SketchProfile]
    /// Shown in the model. SolidCraft hides a sketch once an extrude uses it; a hidden sketch
    /// is still listed, so picking it in the history shows it and lets you edit it.
    var visible: Bool = true
    /// Its curves' ids: what Escalar transforms.
    var curves: [String] = []
    /// Each curve as world segment pairs: what a tap on a sketch line is tested against.
    var curveSegments: [String: [SIMD3<Double>]] = [:]
    /// Drawn (non-construction) curves, for the active sketch's count.
    var curveCount: Int = 0
}

/// The sketch being worked on: the one whose curves are picked and that new curves go into.
/// It is not an engine edit session: every sketch command names it by id, so the rest of the
/// design stays as it is and every sketch stays shown. `id` is nil for a sketch that has no
/// curves yet: the engine makes it with its first curve.
struct ActiveSketch: Equatable {
    /// Tells one sketch from the next, even when SolidCraft reuses a name.
    let token = UUID()
    var id: UInt64?
    var name: String
    var plane: SketchPlane
    /// Turn the view to face it (a sketch begun from «Nuevo boceto»), not when it is just tapped.
    var alignView = false
}

/// The ids the engine gave sketches made by their first curve, by focus token: read on the
/// worker, so a second stroke queued before the first one's reply goes into the same sketch.
private final class MadeSketches: @unchecked Sendable {
    private var ids: [UUID: UInt64] = [:]
    private let lock = NSLock()
    func get(_ token: UUID) -> UInt64? { lock.lock(); defer { lock.unlock() }; return ids[token] }
    func set(_ token: UUID, _ id: UInt64) { lock.lock(); ids[token] = id; lock.unlock() }
}

/// The floating panel open over the viewport, besides a tool's (see `activeTool`).
enum Panel: Equatable {
    case newSketch
    /// Emboss or deboss a sketch onto the face picked at `point`.
    case emboss(sketch: UInt64, name: String, body: String, point: SIMD3<Double>)
}

/// A sketch waiting for the face it goes onto: the next face tapped is the target.
struct FaceAction: Equatable {
    enum Kind { case project, emboss }
    let kind: Kind
    let sketch: UInt64
    let name: String
}

/// Runs the engine's work, one job at a time and in order, on a thread of its own. The kernel
/// asks for an 8 MB stack (fillets and shells on curved faces go very deep), and a dispatch
/// queue's threads have about half a megabyte: overflowing one ends the app, with no error to
/// catch. Every call that evaluates a design must go through one of these.
final class EngineWorker: @unchecked Sendable {
    /// Twice what the kernel asks for. It is address space: only what is used takes memory.
    static let stackSize = 16 << 20

    private final class State: @unchecked Sendable {
        let condition = NSCondition()
        var jobs: [() -> Void] = []
        var stopped = false
    }

    private let state = State()

    init(name: String, qos: QualityOfService = .userInitiated) {
        let state = self.state
        let thread = Thread {
            while true {
                state.condition.lock()
                while state.jobs.isEmpty, !state.stopped { state.condition.wait() }
                guard !state.jobs.isEmpty else { state.condition.unlock(); return }
                // Taken out before running, so what a job holds is released when it ends.
                var job: (() -> Void)? = state.jobs.removeFirst()
                state.condition.unlock()
                autoreleasepool {
                    job?()
                    job = nil
                }
            }
        }
        thread.name = name
        thread.stackSize = Self.stackSize
        thread.qualityOfService = qos
        thread.start()
    }

    /// The jobs already queued (a save, say) still run; then the thread ends.
    deinit {
        state.condition.lock()
        state.stopped = true
        state.condition.signal()
        state.condition.unlock()
    }

    func async(_ job: @escaping () -> Void) {
        state.condition.lock()
        state.jobs.append(job)
        state.condition.signal()
        state.condition.unlock()
    }
}

/// The JSON the engine takes. `JSONSerialization` raises an exception Swift can't catch, which
/// ends the app, when a number is infinite or not a number: that is checked first.
enum EngineJSON {
    struct InvalidValue: LocalizedError {
        var errorDescription: String? { "Hay un valor que no es un número válido. Revísalo e inténtalo de nuevo." }
    }

    static func encode(_ object: Any) throws -> String {
        guard JSONSerialization.isValidJSONObject(object) else { throw InvalidValue() }
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
}

/// The UniFFI object is thread-safe (the session is behind a Rust mutex); this box only tells
/// Swift's concurrency checking so.
private final class EngineBox: @unchecked Sendable {
    let engine: CraftEngine
    init(_ engine: CraftEngine) { self.engine = engine }
}

/// The design as the UI sees it. Every engine call runs on one serial background queue so the
/// main thread never waits on the kernel while a finger or the Pencil is down.
@MainActor
final class EngineStore: ObservableObject {
    private let box: EngineBox
    private let madeSketches = MadeSketches()
    private let worker = EngineWorker(name: "solidcraft.engine")
    /// Human names of the engine commands, for the system undo menu.
    private let commandLabels: [String: String]
    /// Commands/operations in flight: `busy` stays true until the last one finishes.
    private var busyCount = 0

    @Published private(set) var meshes: [BodyMesh] = []
    /// Bumped with every new set of meshes, so the viewport uploads only when they change.
    @Published private(set) var meshVersion = 0
    @Published private(set) var timeline: [TimelineItem] = []
    /// The folders of the history.
    @Published private(set) var timelineGroups: [TimelineGroupItem] = []
    /// The Elementos list's body order and groups, as the engine keeps them.
    @Published private(set) var bodyBrowser = BodyBrowser(order: [], groups: [])
    /// The bodies Aislar keeps shown, while it is in effect (from this app).
    @Published var isolatedBodies: [String]?
    /// Every sketch in the design, the one being worked on included.
    @Published private(set) var sketchLayers: [SketchLayer] = []
    @Published private(set) var busy = false
    @Published var message: String?
    /// Files just written by Export, offered in the share sheet (Save to Files, AirDrop, a slicer).
    @Published var shareItem: ShareItem?
    /// Bodies that came in from a mesh file (STL, 3MF, OBJ…), which «Convertir en sólido» can rebuild.
    @Published var meshBodies: Set<String> = []
    /// Opens the system file picker for Import.
    @Published var importOpen = false
    /// Set by «Proyectar sobre cara» and «Relieve»: the next face tapped is where the sketch goes.
    @Published var faceTarget: FaceAction?
    /// Escalar was opened by an import: its Cancel reads «Omitir», and closing it drops the pick
    /// (so no extrude arrow is left on an imported sketch).
    @Published var importScaling = false
    /// The constraints of the sketch being edited, or of the picked sketch, for the panel under the cube.
    @Published private(set) var constraintInfo: ConstraintInfo?
    @Published var panel: Panel?

    @Published var tool: Tool = .select {
        didSet {
            guard oldValue != tool else { return }
            previousTool = oldValue
            // A polyline or spline left open when the tool changes is kept, not lost; the
            // first points of another shape are dropped.
            if oldValue == .line { endLine() }
            if oldValue == .spline { endSpline() } else { openClicks = [] }
            if oldValue.picksCorners != tool.picksCorners || !tool.picksCorners { cornerPicks = [] }
            bridgeStart = nil
        }
    }
    /// The arc, spline and polygon tools' ways of drawing, and the polygon's sides.
    @Published var arcMode: ArcMode = .threePoint { didSet { openClicks = [] } }
    @Published var splineMode: SplineMode = .fit
    @Published var polygonMode: PolygonMode = .inscribed
    @Published var polygonSides = 6
    /// The text tool: its settings, and where the text being written goes (its sheet is open).
    @Published var textSettings = TextSettings()
    @Published var textPlacement: TextPlacement?
    /// A sketch tool value open in the calculator.
    @Published var sketchToolEntry: SketchToolEntry?
    /// Sketch fillet and chamfer: the corners picked (point ids), and the sizes, kept for the
    /// next corners. Nothing changes until Aplicar (or a tap on empty space).
    @Published var cornerPicks: [String] = []
    @Published var filletRadius = 2.0
    @Published var chamferMode: ChamferMode = .equal
    @Published var chamferDistance = 2.0
    @Published var chamferDistance2 = 3.0
    @Published var chamferAngle = 45.0
    /// Bridge curve: the first end picked (a point id), and how smooth the join is.
    @Published var bridgeStart: String?
    @Published var bridgeContinuity: BridgeContinuity = .g1
    /// Analyses of the sketch being edited, refreshed with it: curvature combs, open ends.
    @Published var showCombs = false { didSet { if oldValue != showCombs { analysisChanged(clearCombs: !showCombs) } } }
    @Published var showLooseEnds = false { didSet { if oldValue != showLooseEnds { analysisChanged() } } }
    @Published private(set) var sketchAnalysis = SketchAnalysis()
    /// The points placed so far of a shape that takes several (an arc, a spline, an ellipse…),
    /// and what each snapped to. `clickCount` mirrors their number for the hints.
    var openClicks: [SIMD2<Double>] = [] {
        didSet {
            if openClicks.isEmpty { openClickSnaps = [:] }
            if clickCount != openClicks.count { clickCount = openClicks.count }
        }
    }
    var openClickSnaps: [Int: SketchSnap] = [:]
    @Published private(set) var clickCount = 0
    private(set) var previousTool: Tool = .line
    /// With no Pencil paired, one finger draws and navigation moves to two and three fingers.
    @Published var fingerDraws = false

    @Published private(set) var sketch: ActiveSketch?
    /// The active sketch's curves, as world-space segment pairs for the overlay.
    @Published private(set) var sketchSegments: [SIMD3<Float>] = []
    /// Closed regions in the active sketch.
    @Published private(set) var activeProfiles = 0
    /// Curves in the active sketch.
    @Published private(set) var activeCurveCount = 0
    /// The active sketch's curves by id, as world segment pairs: what taps are tested against.
    @Published private(set) var activeCurves: [String: [SIMD3<Double>]] = [:]
    /// Curves picked inside the sketch being edited (select tool), by id.
    @Published var sketchSelection: [String] = [] {
        didSet {
            if pendingConstraint != nil, sketchSelection != oldValue { advancePendingConstraint() }
            if activeTool?.kind.isSketchPattern == true, sketchSelection != oldValue { schedulePreview() }
            if sketchSelection.isEmpty {
                sketchAttributesOpen = false
                if sketchMoveGizmo { sketchMoveGizmo = false; gizmoField = nil }
            }
        }
    }
    /// A constraint chosen before all its curves were picked: the next taps complete it.
    @Published var pendingConstraint: SketchConstraintKind?
    /// The constraint whose marker (or chip) was tapped: its curves light up, its editor opens.
    @Published var selectedConstraintID: String?
    /// The markers beside the constrained curves of the sketch being edited, on screen.
    @Published var constraintMarkers: [ConstraintMarker] = []
    /// The panel for an operation on the picked curves (move, rotate, offset…).
    @Published var sketchOp: SketchOp?
    /// The attributes panel for the picked sketch curve (radius, diameter, length…).
    @Published var sketchAttributesOpen = false
    /// The next tap on the model/sketch picks a circular pattern's centre of rotation.
    @Published var patternCenterPicking = false
    @Published var selection: [Selection] = [] {
        didSet {
            if activeTool != nil, selection != oldValue {
                if let tool = activeTool, selection.contains(where: \.isFace) != oldValue.contains(where: \.isFace) {
                    let aimed = aimedExtrude(tool, from: nil)
                    if aimed != tool { activeTool = aimed }
                }
                schedulePreview()
            }
            if selection.first?.sketchID != oldValue.first?.sketchID { reloadConstraints() }
            if let action = faceTarget, case .face(let body, let face, let point, _)? = selection.first(where: \.isFace) {
                faceTarget = nil
                applyFaceAction(action, body: body, face: face, point: point)
            }
        }
    }

    /// Where the context menu for the selection opens: the last pick, in view points.
    @Published var contextPoint: CGPoint?
    /// Where the open tool's arrow is on screen, for its value label; nil when off screen.
    @Published var handleScreenPoint: CGPoint?
    /// Where the arrow's base is on screen: with the tip, which way the arrow points there.
    @Published var handleScreenBase: CGPoint?
    /// The circular pattern's draggable centre point, projected on screen.
    @Published var patternCenterScreenPoint: CGPoint?
    /// The numeric entry dialog (the calculator) for the arrow's value.
    @Published var valueEntryOpen = false
    /// A value of a primitive or construction tool being typed with the calculator.
    @Published var toolFieldEntry: ToolField?
    /// Any other number being typed (a panel's field, a dimension, a variable…): the calculator.
    @Published var numberEntry: CalculatorSpec?
    /// Why the design could not be written to its file; nil once a save works.
    @Published var saveProblem: String?
    /// The calculator for the extrusion's draft angle.
    @Published var taperEntryOpen = false
    /// Which pattern value the calculator is editing, if any.
    @Published var patternEntryOpen: PatternEntry?
    /// The calculator or a constraint popover is taking text: single-letter shortcuts stay off.
    var shortcutsBlocked: Bool {
        valueEntryOpen || taperEntryOpen || rotateEntryAxis != nil || selectedConstraintID != nil || patternEntryOpen != nil
            || numberEntry != nil || toolFieldEntry != nil || featureInputEntry != nil || sketchToolEntry != nil
            || gizmoEntry != nil || sectionOffsetEntry
    }

    /// A Shapr3D tool that has its menu entry but no implementation in the iPad app yet.
    func comingSoon(_ name: String) {
        message = "«\(name)» todavía no está en la app de iPad. Está en el menú para ver cómo queda la interfaz."
    }

    /// The bodies the selection stands for: picked bodies, else the bodies of picked faces and
    /// edges, in pick order, each once.
    var selectedBodies: [String] {
        var out: [String] = []
        for s in selection {
            let name: String?
            switch s {
            case .body(let b), .face(let b, _, _, _), .edge(let b, _): name = b
            default: name = nil
            }
            if let name, !out.contains(name) { out.append(name) }
        }
        return out
    }

    /// The centre of the selected bodies' bounding box: what Move turns about and Scale grows from.
    var bodiesCentre: SIMD3<Double>? {
        let names = Set(selectedBodies)
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for mesh in meshes where names.contains(mesh.name) {
            var i = 0
            while i + 2 < mesh.positions.count {
                let p = SIMD3<Float>(mesh.positions[i], mesh.positions[i + 1], mesh.positions[i + 2])
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
                i += 3
            }
        }
        return lo.x.isFinite ? SIMD3<Double>((lo + hi) / 2) : nil
    }

    // MARK: - Layout and view

    /// The history panel on the right, shown only when asked for.
    @Published var showHistory = false
    /// The camera's axes as the gizmo draws them: right, up and forward, in world space. Sent by
    /// the viewport when the view turns.
    @Published var cameraBasis: (right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>) =
        ([1, 0, 0], [0, 0, 1], [0, 1, 0])
    /// A view the gizmo asked for; the viewport takes it and clears it.
    @Published var viewRequest: StandardView?
    /// A drag on the view cube waiting to turn the camera, in points; the viewport takes it.
    var pendingOrbit: CGSize = .zero
    /// Bumped when pendingOrbit grows, so the viewport updates.
    @Published var orbitTick = 0
    /// The hint at the bottom; can be turned off.
    @Published var showHints: Bool = UserDefaults.standard.object(forKey: "showHints") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showHints, forKey: "showHints") }
    }

    /// Every body, shown or hidden, in the model's order, from the engine: a body keeps its row
    /// when its eye is toggled (it used to drop to the end, so the next tap on the same row
    /// hid the body that had moved up), and hidden bodies stay listed after reopening.
    @Published private(set) var bodyItems: [BodyItem] = []

    var bodyList: [BodyEntry] {
        bodyItems.map { BodyEntry(name: $0.name, visible: $0.visible) }
    }

    func setBodyVisible(_ name: String, _ visible: Bool) {
        run("browser.visibility", ["visible": visible, "items": [name]]) { _ in
            if visible { self.hiddenItems.removeAll { $0 == name } } else if !self.hiddenItems.contains(name) { self.hiddenItems.append(name) }
        }
    }

    /// From the elements list: a tap adds the body to the bodies already selected, or takes it
    /// away; with something else selected (a face, a sketch) it starts a new selection.
    func toggleBodyInSelection(_ name: String) {
        let onlyBodies = selection.allSatisfy { if case .body = $0 { true } else { false } }
        if !onlyBodies { selection = [.body(name: name)]; return }
        if let i = selection.firstIndex(of: .body(name: name)) {
            selection.remove(at: i)
        } else {
            selection.append(.body(name: name))
        }
    }

    /// The selected bodies (in the list or the model), shown or hidden in one step.
    func setSelectedBodiesVisible(_ visible: Bool) {
        let names = selectedBodies
        guard !names.isEmpty else { return }
        run("browser.visibility", ["visible": visible, "items": names]) { _ in
            if visible { self.hiddenItems.removeAll { names.contains($0) } }
            else { self.hiddenItems += names.filter { !self.hiddenItems.contains($0) } }
        }
    }

    /// Renames a body (features that use it follow): one undo step.
    func renameBody(_ old: String, to new: String) {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != old else { return }
        run("body.rename", ["body": old, "name": name]) { reply in
            let given = ((reply as? [String: Any])?["name"] as? String) ?? name
            self.selection = self.selection.map { $0 == .body(name: old) ? .body(name: given) : $0 }
            self.hiddenItems = self.hiddenItems.map { $0 == old ? given : $0 }
        }
    }

    /// Renames a sketch in the history: one undo step.
    func renameSketch(_ id: UInt64, to new: String) {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, sketchLayers.first(where: { $0.id == id })?.name != name else { return }
        run("timeline.rename", ["feature": id, "name": name])
    }

    func setSketchVisible(_ id: UInt64, _ visible: Bool) {
        if !visible {
            // A hidden sketch is out of the way entirely: not worked on, not picked.
            if sketch?.id == id { finishSketch() }
            selection.removeAll { $0.sketchID == id }
        }
        run("browser.visibility", ["visible": visible, "items": [id]])
    }

    /// Sketches drawn in the model and open to taps there.
    var visibleSketches: [SketchLayer] { sketchLayers.filter(\.visible) }

    /// Shows a hidden sketch again (an extrude hides the sketch it uses).
    func showSketch(_ id: UInt64) {
        run("browser.visibility", ["visible": true, "items": [id]])
    }

    /// Bodies hidden from this app, so "Mostrar ocultos" can bring them back.
    @Published private(set) var hiddenItems: [String] = []

    /// Deletes what is selected: bodies (from here on in the history), faces (the gap healed),
    /// or a sketch.
    func deleteSelection() {
        guard let first = selection.first else { return }
        switch first {
        case .body:
            run("solid.remove", ["bodies": selectedBodies]) { _ in self.selection = [] }
        case .face:
            let faces = selection.compactMap { s -> [Double]? in
                if case .face(_, _, let p, _) = s { return [p.x, p.y, p.z] }
                return nil
            }
            run("face.delete", ["faces": faces]) { _ in self.selection = [] }
        case .sketch(let id, _), .profile(let id, _, _, _), .feature(let id, _):
            run("timeline.delete", ["feature": id]) { _ in self.selection = [] }
        case .edge:
            message = "Una arista no se elimina sola: elimina la cara o el cuerpo, o redondéala."
        }
    }

    /// Hides the selected bodies or sketch in this view (the document keeps them).
    func hideSelection() {
        var items: [Any] = []
        switch selection.first {
        case .sketch(let id, _)?, .profile(let id, _, _, _)?: items = [id]
        case .some: items = selectedBodies
        case nil: return
        }
        let names = items.map { "\($0)" }
        run("browser.visibility", ["visible": false, "items": items]) { _ in
            self.hiddenItems += names.filter { !self.hiddenItems.contains($0) }
            self.selection = []
        }
    }

    func showHidden() {
        // Hidden bodies too, also those hidden before the design was reopened.
        let hiddenBodies = bodyItems.filter { !$0.visible }.map(\.name).filter { !hiddenItems.contains($0) }
        guard !hiddenItems.isEmpty || !hiddenBodies.isEmpty else {
            message = "No hay nada oculto desde esta app."
            return
        }
        let items: [Any] = hiddenItems.map { UInt64($0).map { $0 as Any } ?? $0 } + hiddenBodies
        run("browser.visibility", ["visible": true, "items": items]) { _ in self.hiddenItems = [] }
    }

    /// Picks the body a picked face belongs to.
    func selectBody() {
        guard let body = selection.compactMap({ s -> String? in
            switch s {
            case .face(let b, _, _, _), .edge(let b, _): return b
            default: return nil
            }
        }).first else { return }
        selection = [.body(name: body)]
    }

    /// The modelling tool open, if any. Every change re-runs the live preview.
    private var edgeHandleCache: (key: String, value: (origin: SIMD3<Double>, direction: SIMD3<Double>)?)?
    private var edgeLimitCache: [String: Double?] = [:]
    /// The last fillet or chamfer value the engine could build, to go back to.
    private var lastValidEdgeTool: ToolState?
    private var restoreEdgeValueOnFailure = false

    @Published var activeTool: ToolState? {
        didSet {
            // Assigned only when it differs; an observer's own assignment does not run it again.
            if let tool = activeTool, tool != oldValue {
                let aimed = aimedExtrude(tool, from: oldValue)
                if aimed != tool { activeTool = aimed }
            }
            if activeTool == nil {
                previewMeshes = nil
                previewVersion += 1
                toolProblem = nil
                pendingPreview = nil
            } else if activeTool != oldValue {
                if let kind = activeTool?.kind, kind != .patternCircular, kind != .sketchPatternCircular {
                    patternCenterPicking = false
                }
                schedulePreview()
            }
        }
    }
    /// The model as it would be after the open tool runs; drawn instead of `meshes`.
    @Published private(set) var previewMeshes: [BodyMesh]?
    /// The construction planes, axes and points shown, as the engine evaluates them.
    @Published private(set) var constructions: [ConstructionItem] = []
    /// What the open construction tool will make (drawn in orange until Aceptar).
    @Published private(set) var constructionPreview: [ConstructionItem] = []
    @Published private(set) var previewVersion = 0
    /// Why the open tool can't run yet (what to pick, or a value out of range, or the
    /// engine's own refusal of the preview).
    @Published private(set) var toolProblem: String?
    private var previewGeneration = 0
    /// One engine preview runs at a time; newer changes wait in `pendingPreview` (latest wins),
    /// so dragging a value never piles slow previews up ahead of the next real command.
    private var previewInFlight = false
    private var pendingPreview: (generation: Int, script: String)?

    /// The line tool's polyline being drawn: each Pencil stroke adds a segment. Not published:
    /// the viewport draws it itself, and redrawing SwiftUI on every stroke would be waste.
    var openPolyline: [SIMD2<Double>] = [] {
        didSet { if openPolyline.isEmpty { openPolylineSnaps = [:] } }
    }
    /// What each vertex of the open polyline snapped to, by index: constraints to add with it.
    var openPolylineSnaps: [Int: SketchSnap] = [:]

    /// Snapping to points, midpoints, centres, curves… while drawing in a sketch.
    @Published var snapEnabled: Bool = UserDefaults.standard.object(forKey: "snapEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(snapEnabled, forKey: "snapEnabled") }
    }
    /// What the point being placed snaps to, on screen, for the small label beside it.
    @Published var snapIndicator: SnapIndicator?

    /// The window's undo manager, so iPad's three-finger undo/redo and ⌘Z reach the engine,
    /// and so the document knows it has changes to autosave.
    weak var undoManager: UndoManager?

    /// Nonisolated: documents are read on a background queue. The first load is sent to the
    /// main actor.
    nonisolated init(engine: CraftEngine) {
        self.box = EngineBox(engine)
        var labels: [String: String] = [:]
        for c in (try? engine.commands()) ?? [] where !c.label.isEmpty { labels[c.id] = c.label }
        self.commandLabels = labels
        Task { @MainActor [weak self] in self?.tidyOpenedDesign() }
    }

    private func beginBusy() {
        busyCount += 1
        if !busy { busy = true }
    }

    private func endBusy() {
        busyCount = max(busyCount - 1, 0)
        if busyCount == 0, busy { busy = false }
    }

    /// A design saved by an earlier version of the app while a sketch was open comes back with
    /// its history rolled back to that sketch: no bodies show, and new sketches would go before
    /// the rest. Closes any open sketch and rolls the history to its end; when that changed
    /// nothing, its undo step is taken back, so Deshacer starts where the design was.
    private func tidyOpenedDesign() {
        let box = self.box
        worker.async {
            let e = box.engine
            let startDepth = e.undoDepth()
            if (try? e.execute(command: "sketch.inspect", paramsJson: "{}")) != nil {
                _ = try? e.execute(command: "sketch.finish", paramsJson: "{}")
            }
            /// What the design shows, as a fingerprint: every body's name and geometry and the
            /// history. Equal vertex counts are not enough (a moved body keeps its count).
            func shape() -> Int {
                var h = Hasher()
                for m in (try? e.displayMeshes()) ?? [] {
                    h.combine(m.name)
                    for v in m.positions { h.combine(v.bitPattern) }
                    h.combine(m.indices.count)
                }
                for item in (try? e.timeline()) ?? [] {
                    h.combine(item.id)
                    h.combine(item.suppressed)
                }
                return h.finalize()
            }
            let before = shape()
            let afterFinish = e.undoDepth()
            // Taken back only if it recorded a step and changed nothing: with no step, an undo
            // would take back the design's own last change.
            if (try? e.execute(command: "timeline.roll_to_end", paramsJson: "{}")) != nil,
               e.undoDepth() > afterFinish, shape() == before {
                Self.rollBack(box, to: afterFinish)
            }
            // Register exactly the steps tidy really left, so the system undo stack and the
            // engine's history stay in step; otherwise the next undo would take back tidy's
            // roll_to_end (or finish) instead of the user's last edit.
            let steps = Int(e.undoDepth() - startDepth)
            Task { @MainActor in
                if steps > 0 { self.registerUndo(named: "timeline.roll_to_end", steps: steps) }
                self.refresh()
            }
        }
    }

    // MARK: - What the UI asks about

    /// The sketch the next extrude or revolve uses: the selected one, or — with nothing picked
    /// — the last one in the history. With an incompatible pick (an edge, a body, a feature) it
    /// does not silently fall back to some other sketch: the tool asks for a sketch or region.
    var extrudeTarget: SketchLayer? {
        if let id = selection.compactMap(\.sketchID).first, let layer = sketchLayers.first(where: { $0.id == id }) {
            return layer
        }
        guard selection.isEmpty else { return nil }
        return sketchLayers.last(where: { $0.profiles > 0 }) ?? sketchLayers.last
    }

    var selectedEdges: Int { selection.filter(\.isEdge).count }

    func isSelected(_ item: TimelineItem) -> Bool { selection.contains { $0.featureID == item.id } }

    // MARK: - Running commands

    /// Runs a command on the worker; `done` gets its JSON reply on the main thread.
    func run(_ command: String, _ params: [String: Any] = [:], undoable: Bool? = nil,
             done: (@MainActor (Any?) -> Void)? = nil, failed: (@MainActor () -> Void)? = nil) {
        var params = params
        // Sketch commands go to the sketch being worked on, by id: no edit session is open.
        if command.hasPrefix("sketch."), !Self.sessionCommands.contains(command), params["sketch"] == nil,
           let id = sketch?.id ?? sketch.flatMap({ madeSketches.get($0.token) }) {
            params["sketch"] = id
        }
        // Sketch-only commands refresh just the sketch they name; the cached inspection of the
        // other sketches is kept (the body fingerprint still catches a sketch that drives a
        // feature and rebuilds its body).
        let refreshSketches: Set<UInt64>?
        if command.hasPrefix("sketch.") || command == "parameters.change" {
            if let n = params["sketch"] as? NSNumber, command.hasPrefix("sketch.") {
                refreshSketches = [n.uint64Value]
            } else if command.hasPrefix("sketch."), let id = sketch?.id {
                // Commands that create or finish their own session still refresh every sketch
                // unless they name the active one (kept up to date above).
                refreshSketches = Self.sessionCommands.contains(command) ? nil : [id]
            } else {
                refreshSketches = nil
            }
        } else {
            refreshSketches = nil
        }
        let json: String
        do {
            json = try EngineJSON.encode(params)
        } catch {
            message = error.localizedDescription
            failed?()
            return
        }
        beginBusy()
        // Recorded as many engine steps as the command really left (none for one that records
        // nothing, two for one that grouped a sketch change), unless the caller registers them.
        let records = undoable ?? true
        let box = self.box
        worker.async {
            let depth = box.engine.undoDepth()
            let result = Result { try box.engine.execute(command: command, paramsJson: json) }
            let steps = Int(box.engine.undoDepth() - depth)
            Task { @MainActor in
                self.endBusy()
                self.lastRunSteps = max(steps, 0)
                switch result {
                case .success(let text):
                    if records, steps > 0 { self.registerUndo(named: command, steps: steps) }
                    self.refresh(sketches: refreshSketches)
                    done?(try? JSONSerialization.jsonObject(with: Data(text.utf8)))
                case .failure(let error):
                    self.message = Self.describe(error)
                    self.refresh(sketches: refreshSketches)
                    failed?()
                }
            }
        }
    }

    /// Runs a short sequence of commands as one user action (for a Uniform circular pattern,
    /// which copies with a move per instance). All steps are grouped into one system undo step;
    /// a failure rolls the engine back to where the sequence started.
    func runBatch(_ commands: [(String, [String: Any])], named: String? = nil,
                  done: (@MainActor () -> Void)? = nil, failed: (@MainActor () -> Void)? = nil) {
        guard !commands.isEmpty else { done?(); return }
        var encoded: [(String, String)] = []
        for (command, params) in commands {
            do {
                let json = try EngineJSON.encode(params)
                encoded.append((command, json))
            } catch {
                message = error.localizedDescription
                failed?()
                return
            }
        }
        beginBusy()
        let box = self.box
        worker.async {
            let depth = box.engine.undoDepth()
            let result = Result<String, Error> {
                var last = ""
                do {
                    for (command, json) in encoded { last = try box.engine.execute(command: command, paramsJson: json) }
                    return last
                } catch {
                    var tries = 0
                    while box.engine.undoDepth() > depth, tries < 64 {
                        guard (try? box.engine.undo()) != nil else { break }
                        tries += 1
                    }
                    throw error
                }
            }
            let steps = Int(box.engine.undoDepth() - depth)
            let sketchIDs: Set<UInt64> = Set(encoded.compactMap { command, json in
                guard command.hasPrefix("sketch."),
                      let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                      let n = obj["sketch"] as? NSNumber else { return nil }
                return n.uint64Value
            })
            Task { @MainActor in
                self.endBusy()
                self.lastRunSteps = max(steps, 0)
                switch result {
                case .success:
                    if steps > 0 { self.registerUndo(named: named ?? encoded.first?.0 ?? "batch", steps: steps) }
                    self.refresh(sketches: sketchIDs.isEmpty ? nil : sketchIDs)
                    done?()
                case .failure(let error):
                    self.message = Self.describe(error)
                    self.refresh(sketches: sketchIDs.isEmpty ? nil : sketchIDs)
                    failed?()
                }
            }
        }
    }

    /// Writes the design as `.sc` bytes to `url` on the engine's serial queue, so saving never
    /// blocks the main thread and always runs after the commands queued before it.
    func save(to url: URL, completion: (@MainActor (Result<Void, Error>) -> Void)? = nil) {
        let box = self.box
        worker.async {
            let result: Result<Void, Error> = Result {
                let data = try box.engine.saveDesign()
                try data.write(to: url, options: .atomic)
            }
            if let completion {
                Task { @MainActor in completion(result) }
            }
        }
    }

    /// The engine undo steps the last `run` left, for callers that register a chain as one.
    private var lastRunSteps = 0

    /// Commands that open, close or make a sketch themselves, and those given their sketch.
    private static let sessionCommands: Set<String> = ["sketch.create", "sketch.edit", "sketch.finish", "sketch.cancel",
                                                       "sketch.insert_svg", "sketch.insert_dxf", "sketch.redefine", "sketch.transform",
                                                       "sketch.project_to_surface"]

    /// One pending refresh, merged with any others requested while a refresh is running.
    private struct RefreshRequest {
        var allSketches = false
        var sketches: Set<UInt64> = []
        mutating func merge(_ other: RefreshRequest) {
            allSketches = allSketches || other.allSketches
            sketches.formUnion(other.sketches)
        }
    }
    private var pendingRefresh: RefreshRequest?
    private var refreshRunning = false
    /// Fingerprint of the bodies last sent to the viewport (see `CraftEngine.displayFingerprint`).
    private var lastMeshFingerprint: UInt64?

    /// Reloads what the views draw: bodies, the history, and the sketches that changed. Meshing
    /// and inspecting happen on the worker; while a refresh is in flight, further requests merge
    /// into one more pass, so a burst of strokes does not queue a full inspection each.
    /// `sketches`: the sketch ids whose curves changed; nil means every sketch.
    func refresh(sketches: Set<UInt64>? = nil) {
        let request = RefreshRequest(allSketches: sketches == nil, sketches: sketches ?? [])
        if pendingRefresh == nil { pendingRefresh = request } else { pendingRefresh!.merge(request) }
        if !refreshRunning { drainRefresh() }
    }

    private func drainRefresh() {
        guard let request = pendingRefresh else { refreshRunning = false; return }
        pendingRefresh = nil
        refreshRunning = true
        let box = self.box
        let activeID = sketch?.id
        // Cached layers let a sketch-only change skip inspecting all the other sketches.
        let cachedLayers = Dictionary(uniqueKeysWithValues: sketchLayers.map { ($0.id, $0) })
        let previousFingerprint = lastMeshFingerprint
        worker.async {
            // Cheap: if no drawn body changed (e.g. a sketch stroke on a sketch no feature
            // uses), skip meshing, the FFI copy and the GPU upload entirely.
            let fingerprint = try? box.engine.displayFingerprint()
            let bodyChanged = fingerprint == nil || fingerprint != previousFingerprint
            let meshes: [BodyMesh]? = bodyChanged ? ((try? box.engine.displayMeshes()) ?? []) : nil
            // Every mesh body, hidden or shown: «Convertir en sólido» must stay available on a
            // hidden or just-reopened body. Cheap enough to ask every refresh.
            let meshNames: Set<String>? = try? Set(box.engine.meshBodies())
            let bodyItems = (try? box.engine.bodyList()) ?? []
            let timeline = (try? box.engine.timeline()) ?? []
            let groups = (try? box.engine.timelineGroups()) ?? []
            let browser = (try? box.engine.bodyBrowser()) ?? BodyBrowser(order: [], groups: [])
            let constructions = ((try? box.engine.constructionGeometry()) ?? []).filter(\.visible)
            let canvases = (try? box.engine.canvases()) ?? []
            var layers: [SketchLayer] = []
            for item in timeline where item.kind == "Sketch" && !item.suppressed {
                let dirty = request.allSketches || request.sketches.contains(item.id) || item.id == activeID || cachedLayers[item.id] == nil
                if !dirty, let cached = cachedLayers[item.id], cached.name == item.name {
                    layers.append(cached)
                    continue
                }
                guard let text = try? box.engine.execute(command: "sketch.inspect", paramsJson: "{\"sketch\": \(item.id)}"),
                      let g = SketchGeometry(inspectReply: text, lines: try? box.engine.sketchCurves(sketch: item.id))
                else { continue }
                // The regions' real outlines come from the solver: where shapes overlap, a region is
                // made of pieces of curves, and testing taps against whole curves would also pick
                // its neighbours.
                let outlines = (try? box.engine.sketchProfiles(sketch: item.id)) ?? []
                let shapes = g.profileShapes.compactMap { p -> SketchProfile? in
                    guard let o = outlines.first(where: { Int($0.index) == p.index }) else { return p }
                    return p.withOutline(o.loops, on: g.plane)
                }
                // 3D curves (projected onto faces, included edges) are not in the planar
                // geometry; their polylines come apart, as segment pairs.
                var segments = g.segments
                for wire in (try? box.engine.sketchWires(sketch: item.id)) ?? [] {
                    var i = 0
                    while i + 5 < wire.count {
                        segments.append(SIMD3(wire[i], wire[i + 1], wire[i + 2]))
                        segments.append(SIMD3(wire[i + 3], wire[i + 4], wire[i + 5]))
                        i += 3
                    }
                }
                layers.append(SketchLayer(id: item.id, name: item.name, plane: g.plane, segments: segments,
                                          profiles: g.profiles, profileShapes: shapes, visible: g.visible,
                                          curves: g.curveIDs, curveSegments: g.curveSegments, curveCount: g.curveCount))
            }
            // The active sketch is one of the layers above: no second inspect.
            let activeLayer = activeID.flatMap { id in layers.first { $0.id == id } }
            Task { @MainActor in
                // Only touch the viewport's meshes when they really changed: a sketch stroke or a
                // visibility toggle must not rebuild every GPU buffer.
                if let meshes, self.meshes != meshes {
                    self.meshes = meshes
                    self.meshVersion += 1
                }
                if bodyChanged { self.lastMeshFingerprint = fingerprint }
                // From the engine, so it holds after reopening, undo and redo.
                if let meshNames, self.meshBodies != meshNames { self.meshBodies = meshNames }
                if self.bodyItems != bodyItems { self.bodyItems = bodyItems }
                self.timeline = timeline
                if self.timelineGroups != groups { self.timelineGroups = groups }
                if self.bodyBrowser != browser { self.bodyBrowser = browser }
                // Undone, or everything shown again: Aislar is no longer in effect.
                if self.isolatedBodies != nil, bodyItems.allSatisfy(\.visible) { self.isolatedBodies = nil }
                if self.constructions != constructions { self.constructions = constructions }
                if self.canvases != canvases {
                    self.canvases = canvases
                    // The one being adjusted is gone (undone, deleted): back to the list.
                    if let id = self.canvasEditing, !canvases.contains(where: { $0.id == id }) { self.canvasEditing = nil }
                    if canvases.isEmpty { self.canvasPanel = false }
                }
                self.sketchLayers = layers
                // The sketch worked on is gone (undone, deleted): stop working on it.
                if let id = self.sketch?.id,
                   !timeline.contains(where: { $0.id == id && !$0.suppressed }) || layers.contains(where: { $0.id == id && !$0.visible }) {
                    self.finishSketch()
                }
                if let activeLayer, self.sketch?.id == activeLayer.id {
                    self.sketchSegments = activeLayer.segments
                    self.activeProfiles = activeLayer.profiles
                    self.activeCurveCount = activeLayer.curveCount
                    self.activeCurves = activeLayer.curveSegments
                    // Curves that no longer exist (trimmed, deleted, undone) drop out of the pick.
                    self.sketchSelection.removeAll { activeLayer.curveSegments[$0] == nil }
                    self.sketch?.name = activeLayer.name
                    // The engine's own plane: exact for a sketch attached to a face.
                    self.sketch?.plane = activeLayer.plane
                }
                // Drop picks of features that no longer exist (after undo or delete).
                let ids = Set(timeline.map(\.id))
                self.selection.removeAll { s in s.featureID.map { !ids.contains($0) } ?? false }
                self.reloadConstraints()
                self.refreshRunning = false
                if self.pendingRefresh != nil { self.drainRefresh() }
            }
        }
    }

    nonisolated static func describe(_ error: Error) -> String {
        if let e = error as? CraftError {
            switch e {
            case .Engine(let m), .Json(let m), .File(let m), .TooLarge(let m): return m
            case .Poisoned: return "El motor se detuvo tras un error interno. Vuelve a abrir el diseño."
            }
        }
        return error.localizedDescription
    }

    // MARK: - Undo

    /// One system undo step for `steps` engine steps (an extrude and the show of its sketch
    /// undo together).
    private func registerUndo(named command: String, steps: Int = 1) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.engineUndo(steps) }
        }
        undoManager.setActionName(commandLabels[command] ?? command)
    }

    private func engineUndo(_ steps: Int = 1) {
        gizmoField = nil
        for _ in 0..<max(steps, 1) { run("edit.undo", undoable: false) }
        reloadFeatureEdit()
        undoManager?.registerUndo(withTarget: self) { store in MainActor.assumeIsolated { store.engineRedo(steps) } }
    }

    private func engineRedo(_ steps: Int = 1) {
        gizmoField = nil
        for _ in 0..<max(steps, 1) { run("edit.redo", undoable: false) }
        reloadFeatureEdit()
        undoManager?.registerUndo(withTarget: self) { store in MainActor.assumeIsolated { store.engineUndo(steps) } }
    }

    /// Keep a sketch shown after an extrude or revolve uses it, so its other shapes can be
    /// extruded too. SolidCraft hides it, as the desktop app does; this shows it again.
    @Published var keepSketchesVisible: Bool = UserDefaults.standard.object(forKey: "keepSketchesVisible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepSketchesVisible, forKey: "keepSketchesVisible") }
    }

    // MARK: - Selecting

    /// A tap on a history row.
    func select(_ item: TimelineItem) {
        leaveSketch()
        // From the history there is no pick point: the menu opens near the history's side.
        contextPoint = CGPoint(x: 140, y: 240)
        if isSelected(item) {
            selection = []
        } else {
            selection = [item.kind == "Sketch" ? .sketch(id: item.id, name: item.name) : .feature(id: item.id, name: item.name)]
        }
    }

    // MARK: - Sketching

    /// «Nuevo boceto»: draws on `plane` from now on; the sketch is made with its first curve.
    func startSketch(on plane: SketchPlane) {
        focusNew(on: plane, alignView: true)
        if !tool.isSketchTool { tool = .rectangle }
    }

    /// Sketches on the picked face, if a flat face is selected.
    func startSketchOnSelectedFace() {
        guard case .face(_, _, let point, let normal)? = selection.first(where: { $0.isFace }) else {
            message = "Primero toca una cara plana de la pieza; luego «Boceto en esta cara»."
            return
        }
        startSketch(on: .onFace(point: point, normal: normal))
    }

    /// Works on a sketch that is there (a tap on one of its lines, or «Editar boceto»): its
    /// curves can be picked, moved and constrained at once. No session, no Terminar.
    func edit(_ layer: SketchLayer) {
        focus(layer)
        if !tool.isSketchTool { tool = .select }
    }

    /// Works on `layer`, with `curve` picked if given.
    func focus(_ layer: SketchLayer, curve: String? = nil) {
        if sketch?.id == layer.id {
            if let curve { sketchSelection = [curve] }
            return
        }
        leaveSketch(resetTool: false)
        selection = []
        panel = nil
        activeTool = nil
        sketch = ActiveSketch(id: layer.id, name: layer.name, plane: layer.plane)
        sketchSelection = curve.map { [$0] } ?? []
        refresh(sketches: [layer.id])
    }

    /// Draws on `plane` in a sketch that does not exist yet.
    func focusNew(on plane: SketchPlane, alignView: Bool) {
        leaveSketch(resetTool: false)
        selection = []
        panel = nil
        activeTool = nil
        sketch = ActiveSketch(name: "Boceto", plane: plane, alignView: alignView)
    }

    /// Stops working on the sketch: what was drawn is already in it; it stays shown.
    /// Stops working on the sketch. `resetTool` (the default) also goes back to Seleccionar, so
    /// a drawing or trimming tool does not stay armed for what comes next (a feature tool, a
    /// history row); moving to another sketch keeps it.
    func leaveSketch(resetTool: Bool = true) {
        if sketchMoveGizmo { sketchMoveGizmo = false; gizmoField = nil; gizmoDrag = nil }
        if resetTool, tool != .select { tool = .select }
        guard let leaving = sketch else { return }
        endLine()
        endSpline()
        openClicks = []
        textPlacement = nil
        cornerPicks = []
        bridgeStart = nil
        // A sketch the app made for a stroke and whose curves were all deleted again goes too.
        if let id = leaving.id, madeSketches.get(leaving.token) == id, activeCurveCount == 0, openPolyline.isEmpty, openClicks.isEmpty {
            run("timeline.delete", ["feature": id])
        }
        sketch = nil
        sketchSelection = []
        sketchOp = nil
        sketchAttributesOpen = false
        patternCenterPicking = false
        pendingConstraint = nil
        selectedConstraintID = nil
        sketchSegments = []
        activeCurves = [:]
        activeProfiles = 0
        activeCurveCount = 0
        constraintMarkers = []
        snapIndicator = nil
        reloadConstraints()
    }

    /// «Listo»: stops working on the sketch. Nothing is lost or left to save.
    func finishSketch() {
        leaveSketch()
        tool = .select
    }

    /// Escape: the same as Listo (every change is already kept; Deshacer undoes them).
    func cancelSketch() { finishSketch() }

    // MARK: - Editing curves in the sketch

    /// Trim, extend or split the curve tapped at `at` (sketch coordinates).
    func act(_ tool: Tool, on curve: String, at p: SIMD2<Double>) {
        let command: String
        switch tool {
        case .trim: command = "sketch.trim"
        case .extend: command = "sketch.extend"
        case .split: command = "sketch.break"
        default: return
        }
        run(command, ["curve": curve, "at": [p.x, p.y]])
    }

    // MARK: - Sketch corners (fillet, chamfer)

    /// The corner at point `id`: two lines or arcs of the sketch end there.
    func corner(_ id: String) -> SketchCorner? {
        guard let info = constraintInfo, id != "origin", let at = info.points[id] else { return nil }
        let meeting = info.geometry.filter { ($0.type == "line" || $0.type == "arc") && ($0.start == id || $0.end == id) }
        guard meeting.count == 2 else { return nil }
        guard meeting.allSatisfy({ $0.type == "line" }) else { return SketchCorner(id: id, at: at, lines: nil) }
        let far = (meeting[0].start == id ? meeting[0].end : meeting[0].start,
                   meeting[1].start == id ? meeting[1].end : meeting[1].start)
        func away(_ g: SketchCurveGeo) -> (SIMD2<Double>, Double)? {
            guard let far = g.start == id ? g.endAt : g.startAt else { return nil }
            let d = far - at, l = simd_length(d)
            return l > 1e-9 ? (d / l, l) : nil
        }
        guard let a = away(meeting[0]), let b = away(meeting[1]) else { return SketchCorner(id: id, at: at, lines: nil) }
        return SketchCorner(id: id, at: at, lines: (a.0, b.0, a.1, b.1), far: far)
    }

    /// Every corner of the sketch being edited, to show where the tool can work.
    var sketchCorners: [SketchCorner] {
        (constraintInfo?.pointOrder ?? []).compactMap { corner($0) }
    }

    func toggleCorner(_ id: String) {
        guard corner(id) != nil else {
            message = "Toca una esquina: un punto donde se unen dos líneas o arcos."
            return
        }
        if let i = cornerPicks.firstIndex(of: id) { cornerPicks.remove(at: i) } else { cornerPicks.append(id) }
    }

    /// The fillet's or chamfer's main size: the radius, or the first distance.
    var cornerValue: Double {
        get { tool == .fillet ? filletRadius : chamferDistance }
        set {
            guard newValue > 1e-6 else { return }
            if tool == .fillet {
                filletRadius = newValue
            } else {
                // Two distances keep their ratio when the arrow scales the chamfer.
                if chamferMode == .twoDistances { chamferDistance2 *= newValue / chamferDistance }
                chamferDistance = newValue
            }
        }
    }

    /// What the corner becomes, as a polyline in sketch coordinates (an arc or a straight
    /// cut), with its middle, where the arrow sits. Nil for a corner whose shape is not drawn
    /// beforehand (with an arc) or a size that does not fit.
    func cornerShape(_ c: SketchCorner, value: Double? = nil) -> (path: [SIMD2<Double>], middle: SIMD2<Double>)? {
        guard let l = c.lines, let h = c.halfAngle, let bis = c.bisector else { return nil }
        let v = value ?? cornerValue
        if tool == .fillet {
            let setback = v / tan(h)
            guard setback < min(l.lu, l.lv) + 1e-9 else { return nil }
            let center = c.at + bis * (v / sin(h))
            let t1 = c.at + l.u * setback, t2 = c.at + l.v * setback
            let a0 = atan2(t1.y - center.y, t1.x - center.x)
            var a1 = atan2(t2.y - center.y, t2.x - center.x)
            // The short way round, from one tangent point to the other.
            while a1 - a0 > .pi { a1 -= 2 * .pi }
            while a1 - a0 < -.pi { a1 += 2 * .pi }
            let n = 24
            let path = (0...n).map { i -> SIMD2<Double> in
                let a = a0 + (a1 - a0) * Double(i) / Double(n)
                return center + v * SIMD2(cos(a), sin(a))
            }
            return (path, center - bis * v)
        }
        let d1 = v
        let d2: Double
        switch chamferMode {
        case .equal: d2 = v
        case .twoDistances: d2 = chamferDistance2 * (value.map { $0 / chamferDistance } ?? 1)
        case .distanceAngle:
            // The cut leaves line a at `angle`; the triangle's third angle gives the other side.
            let alpha = chamferAngle * .pi / 180, third = .pi - 2 * h - alpha
            guard third > 1e-3 else { return nil }
            d2 = d1 * sin(alpha) / sin(third)
        }
        guard d1 < l.lu + 1e-9, d2 < l.lv + 1e-9 else { return nil }
        let t1 = c.at + l.u * d1, t2 = c.at + l.v * d2
        return ([t1, t2], (t1 + t2) / 2)
    }

    /// The largest size that still fits every picked corner of two lines (the round or cut
    /// cannot run past the end of a side), so dragging the arrow stops there.
    var maxCornerValue: Double {
        var best = Double.infinity
        for id in cornerPicks {
            guard let c = corner(id), var l = c.lines, let h = c.halfAngle else { continue }
            if let f = c.far.0, cornerPicks.contains(f) { l.lu /= 2 }
            if let f = c.far.1, cornerPicks.contains(f) { l.lv /= 2 }
            if tool == .fillet {
                best = min(best, min(l.lu, l.lv) * tan(h))
                continue
            }
            switch chamferMode {
            case .equal: best = min(best, min(l.lu, l.lv))
            case .twoDistances: best = min(best, l.lu, l.lv * chamferDistance / max(chamferDistance2, 1e-9))
            case .distanceAngle:
                let alpha = chamferAngle * .pi / 180, third = .pi - 2 * h - alpha
                guard third > 1e-3 else { continue }
                best = min(best, l.lu, l.lv * sin(third) / max(sin(alpha), 1e-9))
            }
        }
        return best
    }

    /// Rounds or cuts the picked corners, all alike, as one undo step.
    func applyCorners() {
        let corners = cornerPicks.filter { corner($0) != nil }
        guard !corners.isEmpty else { cornerPicks = []; return }
        let command: String
        var params: [String: Any] = ["points": corners]
        if tool == .fillet {
            command = "sketch.fillet"
            params["radius"] = filletRadius
        } else {
            params["distance"] = chamferDistance
            switch chamferMode {
            case .equal: command = "sketch.chamfer.equal_distance"
            case .twoDistances:
                command = "sketch.chamfer.two_distance"
                params["distance2"] = chamferDistance2
            case .distanceAngle:
                command = "sketch.chamfer.distance_angle"
                params["angle"] = chamferAngle
            }
        }
        run(command, params, done: { _ in self.cornerPicks = [] })
    }

    // MARK: - Bridge curves, sections, analyses

    /// Whether point `id` is where a curve of the sketch starts or ends.
    func isCurveEnd(_ id: String) -> Bool {
        guard id != "origin", let info = constraintInfo else { return false }
        return info.geometry.contains {
            $0.type != "circle" && !info.linkedCurves.contains($0.id) && ($0.start == id || $0.end == id)
        }
    }

    /// A tap on a curve's end: the first one waits; the second joins them with a smooth curve.
    func pickBridgeEnd(_ id: String) {
        guard isCurveEnd(id) else {
            message = "Toca el extremo de una curva abierta: una línea, un arco o una spline."
            return
        }
        guard let first = bridgeStart else { bridgeStart = id; return }
        bridgeStart = nil
        guard first != id else { return }
        run("sketch.blend_curve", ["a": first, "b": id, "continuity": bridgeContinuity.rawValue])
    }

    /// Where the sketch plane cuts a body: the section comes into the sketch, linked.
    func intersect(_ hit: Selection) {
        let body: String
        switch hit {
        case .face(let b, _, _, _), .edge(let b, _): body = b
        default: return
        }
        runDrawing("sketch.intersect", ["refs": [["body": body]]], snaps: [], editing: true)
    }

    /// Ties every end that only touches another curve by position.
    func tieLooseEnds() {
        run("sketch.loose_ends.tie", [:])
    }

    private func analysisChanged(clearCombs: Bool = false) {
        if clearCombs {
            let box = self.box
            worker.async { _ = try? box.engine.execute(command: "inspect.curvature_comb", paramsJson: "{\"clear\": true}") }
        }
        reloadConstraints()
    }

    /// The analyses asked for, read on the worker for sketch `id` (whose curves `info` lists).
    nonisolated static func analysis(of id: UInt64, info: ConstraintInfo?, combs: Bool, ends: Bool,
                                     engine: CraftEngine) -> SketchAnalysis {
        var out = SketchAnalysis()
        func call(_ command: String, _ params: [String: Any]) -> [String: Any]? {
            guard let json = try? EngineJSON.encode(params),
                  let text = try? engine.execute(command: command, paramsJson: json) else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        }
        func vec2(_ a: Any?) -> SIMD2<Double>? {
            guard let a = a as? [NSNumber], a.count >= 2 else { return nil }
            return SIMD2(a[0].doubleValue, a[1].doubleValue)
        }
        func vec3(_ a: Any?) -> SIMD3<Double>? {
            guard let a = a as? [NSNumber], a.count >= 3 else { return nil }
            return SIMD3(a[0].doubleValue, a[1].doubleValue, a[2].doubleValue)
        }
        if ends, let r = call("sketch.loose_ends", ["sketch": id]) {
            out.openEnds = (r["open"] as? [[String: Any]] ?? []).compactMap { vec2($0["at"]) }
            out.untiedEnds = (r["untied"] as? [[String: Any]] ?? []).compactMap { vec2($0["at"]) }
        }
        // Straight lines have no curvature: only the curved ones get a comb.
        let curved = (info?.curveKinds ?? [:])
            .filter { $0.value != "line" && $0.value != "point" && !(info?.linkedCurves.contains($0.key) ?? false) }
            .map(\.key).sorted()
        if combs, !curved.isEmpty, let r = call("inspect.curvature_comb", ["sketch": id, "curves": curved, "density": 30]) {
            for comb in r["combs"] as? [[String: Any]] ?? [] {
                for tooth in comb["teeth"] as? [[Any]] ?? [] {
                    guard tooth.count == 2, let a = vec3(tooth[0]), let b = vec3(tooth[1]) else { continue }
                    out.teeth += [a, b]
                }
                let tips = (comb["envelope"] as? [Any] ?? []).compactMap { vec3($0) }
                for (a, b) in zip(tips, tips.dropFirst()) { out.envelope += [a, b] }
            }
        }
        return out
    }

    // MARK: - Projecting the model into the sketch

    /// Brings a model edge (or a face's edges) into the sketch being edited as linked curves:
    /// they follow the model when it changes.
    func project(_ hit: Selection) {
        let ref: [String: Any]
        switch hit {
        case .edge(let body, let p): ref = ["edge": [p.x, p.y, p.z], "body": body]
        case .face(let body, _, let p, _): ref = ["face": [p.x, p.y, p.z], "body": body]
        default: return
        }
        // A sketch begun from «Nuevo boceto» is only made with its first curve: this can be it.
        runDrawing("sketch.project", ["refs": [ref]], snaps: [])
    }

    func deleteSketchSelection() {
        guard !sketchSelection.isEmpty else { return }
        run("sketch.delete", ["entities": sketchSelection]) { _ in self.sketchSelection = [] }
    }

    func toggleConstruction() {
        // Only curves: a picked point id is not a curve and the engine refuses it.
        let curves = sketchSelection.filter { constraintInfo?.kind(of: $0) != "point" }
        guard !curves.isEmpty else {
            message = "Selecciona una o más curvas para cambiar su construcción."
            return
        }
        run("sketch.construction", ["curves": curves])
    }

    /// Moves (or copies) the picked curves by `d` in sketch coordinates.
    func moveSketchSelection(by d: SIMD2<Double>, copy: Bool = false) {
        guard !sketchSelection.isEmpty, simd_length(d) > 1e-9 else { return }
        var params: [String: Any] = ["entities": sketchSelection, "translate": [d.x, d.y]]
        if copy { params["copy"] = true }
        run("sketch.move", params)
    }

    /// The picked curve ids (points are not curves: offset and construction only take curves).
    var sketchSelectedCurves: [String] { sketchSelection.filter { activeCurves[$0] != nil } }
    /// How many picked ids are points and how many are curves.
    var sketchSelectionCounts: (curves: Int, points: Int) {
        let points = sketchSelection.filter { activeCurves[$0] == nil && constraintInfo?.points[$0] != nil }.count
        return (sketchSelection.count - points, points)
    }

    /// A readable name for a sketch curve type.
    static func sketchKindTitle(_ type: String) -> String {
        switch type.lowercased() {
        case "line": "Línea"
        case "circle": "Círculo"
        case "arc": "Arco"
        case "ellipse": "Elipse"
        case "spline": "Spline"
        case "point": "Punto"
        default: "Curva"
        }
    }

    /// What is picked in the sketch, by its real kind (a circle is not called a line).
    var sketchSelectionTitle: String {
        let counts = sketchSelectionCounts
        if sketchSelection.count == 1, let id = sketchSelection.first {
            if counts.curves == 1, let info = constraintInfo {
                return Self.sketchKindTitle(info.kind(of: id))
            }
            return "Punto"
        }
        var parts: [String] = []
        if counts.curves > 0 { parts.append(counts.curves == 1 ? "1 curva" : "\(counts.curves) curvas") }
        if counts.points > 0 { parts.append(counts.points == 1 ? "1 punto" : "\(counts.points) puntos") }
        return parts.joined(separator: ", ")
    }

    /// Editable attributes for the picked sketch object(s): its radius, diameter, length… plus
    /// any driving dimensions already on it.
    var sketchAttributeFields: [SketchAttributeField] {
        guard let info = constraintInfo, !sketchSelection.isEmpty else { return [] }
        let picked = Set(sketchSelection)
        var fields: [SketchAttributeField] = []
        var coveredDimensions = Set<String>()
        if sketchSelection.count == 1, let id = sketchSelection.first, let geom = info.geometry.first(where: { $0.id == id }) {
            let existing = info.items.filter { $0.curves.contains(id) && $0.param != nil }
            switch geom.type.lowercased() {
            case "line":
                if let a = geom.startAt, let b = geom.endAt {
                    if let dim = existing.first(where: { $0.kind.lowercased().contains("length") }) {
                        coveredDimensions.insert(dim.id)
                    }
                    fields.append(SketchAttributeField(id: "line-length", title: "Longitud",
                                                       value: simd_distance(a, b), unit: "mm",
                                                       target: .curveAttribute(curve: id, kind: .length)))
                }
            case "circle":
                if let radius = geom.radius ?? geom.centerAt.flatMap({ c in geom.startAt.map { simd_distance($0, c) } }) {
                    for dim in existing where dim.kind.lowercased().contains("radius") || dim.kind.lowercased().contains("diameter") {
                        coveredDimensions.insert(dim.id)
                    }
                    fields.append(SketchAttributeField(id: "circle-radius", title: "Radio",
                                                       value: radius, unit: "mm",
                                                       target: .curveAttribute(curve: id, kind: .radius)))
                    fields.append(SketchAttributeField(id: "circle-diameter", title: "Diámetro",
                                                       value: radius * 2, unit: "mm",
                                                       target: .curveAttribute(curve: id, kind: .diameter)))
                }
            case "arc":
                if let radius = geom.radius ?? geom.centerAt.flatMap({ c in geom.startAt.map { simd_distance($0, c) } }) {
                    for dim in existing where dim.kind.lowercased().contains("radius") || dim.kind.lowercased().contains("diameter") {
                        coveredDimensions.insert(dim.id)
                    }
                    fields.append(SketchAttributeField(id: "arc-radius", title: "Radio",
                                                       value: radius, unit: "mm",
                                                       target: .curveAttribute(curve: id, kind: .radius)))
                }
                if let c = geom.centerAt, let s = geom.startAt, let e = geom.endAt {
                    let a0 = atan2(s.y - c.y, s.x - c.x), a1 = atan2(e.y - c.y, e.x - c.x)
                    var sweep = a1 - a0
                    while sweep <= 0 { sweep += 2 * .pi }
                    let radius = simd_distance(s, c)
                    for dim in existing where dim.kind.lowercased().contains("arc_length") {
                        coveredDimensions.insert(dim.id)
                    }
                    fields.append(SketchAttributeField(id: "arc-length", title: "Longitud de arco",
                                                       value: radius * sweep, unit: "mm",
                                                       target: .curveAttribute(curve: id, kind: .arcLength)))
                }
            default:
                break
            }
        }
        for item in info.items where item.param != nil && item.value != nil
            && !item.curves.isDisjoint(with: picked) && !coveredDimensions.contains(item.id) {
            fields.append(SketchAttributeField(id: "dim:\(item.id)", title: item.title,
                                               value: item.value ?? 0, unit: item.isAngle ? "°" : "mm",
                                               target: .dimension(item)))
        }
        return fields
    }

    /// Sets an intrinsic curve attribute (creating a driving dimension if needed) or an existing
    /// dimension's value.
    func setSketchAttribute(_ field: SketchAttributeField, to value: Double) {
        guard value > 0 else { return }
        switch field.target {
        case .dimension(let item):
            setDimension(item, to: "\(value)")
        case .curveAttribute(let curve, let kind):
            let existing = constraintInfo?.items.filter { $0.curves.contains(curve) && $0.param != nil } ?? []
            switch kind {
            case .length, .arcLength:
                let match = kind == .length
                    ? existing.first { $0.kind.lowercased().contains("length") }
                    : existing.first { $0.kind.lowercased().contains("arc_length") }
                if let match {
                    setDimension(match, to: "\(value)")
                    return
                }
                run("sketch.dimension", ["entities": [curve],
                                         "type": kind == .arcLength ? "arc_length" : "length",
                                         "value": value, "scale_sketch": false])
            case .radius, .diameter:
                if let dim = existing.first(where: { $0.kind.lowercased().contains("radius") || $0.kind.lowercased().contains("diameter") }) {
                    let asDiameter = dim.kind.lowercased().contains("diameter")
                    let v = kind == .radius ? (asDiameter ? value * 2 : value) : (asDiameter ? value : value / 2)
                    setDimension(dim, to: "\(v)")
                    return
                }
                run("sketch.dimension", ["entities": [curve],
                                         "type": kind == .radius ? "radius" : "diameter",
                                         "value": value, "scale_sketch": false])
            }
        }
    }

    /// Opens a curve operation (Desfase, Simetría) of `sketch` from a menu: the sketch is
    /// opened for editing with `curves` picked (all its curves when nil).
    func startSketchOp(_ kind: SketchOp.Kind, sketch id: UInt64, curves: [String]?) {
        guard let layer = sketchLayers.first(where: { $0.id == id }) else { return }
        let picked = curves ?? layer.curves
        guard !picked.isEmpty else {
            message = "«\(layer.name)» solo tiene líneas tomadas de un cuerpo: \(kind.title) necesita curvas dibujadas en el boceto."
            return
        }
        if sketch?.id != id { edit(layer) }
        sketchSelection = picked
        sketchMoveGizmo = false
        sketchAttributesOpen = false
        sketchOp = SketchOp(kind: kind)
    }

    /// Runs the open curve operation's panel.
    func applySketchOp() {
        guard let op = sketchOp, !sketchSelection.isEmpty else { return }
        let ids = sketchSelection
        let centre = selectionCentre
        switch op.kind {
        case .move, .copy:
            moveSketchSelection(by: [op.dx, op.dy], copy: op.kind == .copy)
        case .rotate:
            run("sketch.move", ["entities": ids, "angle": op.angle, "center": [centre.x, centre.y]])
        case .scale:
            run("sketch.scale", ["entities": ids, "base": [centre.x, centre.y], "factor": op.factor])
        case .mirror:
            run("sketch.mirror", ["entities": ids, "line": op.mirrorAxis])
        case .offset:
            let curves = sketchSelectedCurves
            guard !curves.isEmpty else {
                message = "Desfase necesita una o más curvas (no solo puntos)."
                return
            }
            run("sketch.offset", ["curves": curves, "distance": op.distance * (op.flipped ? -1 : 1)])
        }
        sketchOp = nil
    }

    /// The middle of what is picked, in sketch coordinates: what rotate and scale turn about.
    /// Points count too (with only points picked it is their middle, not the sketch origin).
    var selectionCentre: SIMD2<Double> {
        guard let plane = sketch?.plane else { return .zero }
        var pts = sketchSelection.flatMap { activeCurves[$0] ?? [] }
        for id in sketchSelection {
            if let p = constraintInfo?.points[id] { pts.append(plane.world(p)) }
        }
        guard !pts.isEmpty else { return .zero }
        return Self.boxCentre(pts.map(plane.local))
    }

    /// The middle of the box around some points. Not their average: a curve is drawn with many
    /// more points than a line, and would pull it to its side.
    nonisolated static func boxCentre(_ pts: [SIMD2<Double>]) -> SIMD2<Double> {
        guard let first = pts.first else { return .zero }
        return (pts.reduce(first) { simd_min($0, $1) } + pts.reduce(first) { simd_max($0, $1) }) / 2
    }

    /// Sends the open polyline as it is, without closing it.
    func endLine() {
        let points = openPolyline
        let snaps = openPolylineSnaps
        openPolyline = []
        if points.count >= 2 { addPolyline(points, closed: false, snaps: snaps) }
    }

    func addPolyline(_ points: [SIMD2<Double>], closed: Bool, snaps: [Int: SketchSnap] = [:]) {
        guard points.count >= 2 else { return }
        let pending = snaps.sorted { $0.key < $1.key }.compactMap { i, snap -> PendingSnap? in
            guard points.indices.contains(i), !snap.links.isEmpty else { return nil }
            return PendingSnap(at: points[i], from: i > 0 ? points[i - 1] : nil, links: snap.links)
        }
        runDrawing("sketch.line", ["points": points.map { [$0.x, $0.y] }, "closed": closed], snaps: pending)
    }

    func addRectangle(from a: SIMD2<Double>, to b: SIMD2<Double>, snaps: (SketchSnap?, SketchSnap?) = (nil, nil)) {
        guard abs(a.x - b.x) > 1e-6, abs(a.y - b.y) > 1e-6 else { return }
        let corners: [SIMD2<Double>] = [a, [b.x, a.y], b, [a.x, b.y]]
        // Corners only take the point-to-point links: the sides are horizontal and vertical already.
        var bySide: [Int: SketchSnap] = [:]
        for (i, snap) in [(0, snaps.0), (2, snaps.1)] {
            guard var snap else { continue }
            snap.links = snap.links.filter(\.isPointLink)
            bySide[i] = snap
        }
        addPolyline(corners, closed: true, snaps: bySide)
    }

    func addCircle(center: SIMD2<Double>, radius: Double, snap: SketchSnap? = nil) {
        guard radius > 1e-6 else { return }
        let pending = snap.map { [PendingSnap(at: center, from: nil, links: $0.links.filter(\.isPointLink))] } ?? []
        runDrawing("sketch.circle.center", ["center": [center.x, center.y], "diameter": radius * 2], snaps: pending)
    }

    /// The snaps of some of a shape's points, as ties for the point alone.
    private func pointSnaps(_ pairs: [(SIMD2<Double>, SketchSnap?)]) -> [PendingSnap] {
        pairs.compactMap { at, snap in
            guard let snap else { return nil }
            let links = snap.links.filter(\.isPointLink)
            return links.isEmpty ? nil : PendingSnap(at: at, from: nil, links: links)
        }
    }

    /// An arc from `start` to `end` through `through`.
    func addArc(start: SIMD2<Double>, end: SIMD2<Double>, through: SIMD2<Double>, snaps: [SketchSnap?] = []) {
        guard simd_distance(start, end) > 1e-6, SketchShapes.circle(start, through, end) != nil else {
            message = "Los tres puntos del arco están en línea: mueve el tercero hacia un lado."
            return
        }
        let s = snaps + Array(repeating: nil, count: max(0, 3 - snaps.count))
        runDrawing("sketch.arc.three_point", ["start": [start.x, start.y], "end": [end.x, end.y], "through": [through.x, through.y]],
                   snaps: pointSnaps([(start, s[0]), (end, s[1]), (through, s[2])]))
    }

    /// An arc that leaves the end point `startID` tangent to its curve and ends at `end`.
    func addTangentArc(from startID: String, to end: SIMD2<Double>, snap: SketchSnap? = nil) {
        runDrawing("sketch.arc.tangent", ["start": startID, "end": [end.x, end.y]], snaps: pointSnaps([(end, snap)]))
    }

    /// The spline tool's points so far, made into a spline (closed when it ended on its first point).
    func endSpline(closed: Bool = false) {
        let points = openClicks
        let snaps = openClickSnaps
        openClicks = []
        let need = closed ? (splineMode == .fit ? 3 : 4) : 2
        guard points.count >= need else { return }
        var params: [String: Any] = ["points": points.map { [$0.x, $0.y] }]
        if closed { params["periodic"] = true }
        runDrawing(splineMode == .fit ? "sketch.spline.fit_point" : "sketch.spline.control_point", params,
                   snaps: splineMode == .fit ? pointSnaps(points.indices.map { (points[$0], snaps[$0]) }) : [])
    }

    /// An ellipse: its centre, one end of its major axis, and its minor radius.
    func addEllipse(center: SIMD2<Double>, major: SIMD2<Double>, minorRadius: Double, snap: SketchSnap? = nil) {
        let r = simd_distance(center, major)
        guard r > 1e-6, minorRadius > 1e-6 else { return }
        // The engine wants the major axis the longer one: a wide drag across it swaps them.
        var major = major, minor = minorRadius
        if minor > r {
            let u = (major - center) / r
            major = center + SIMD2(-u.y, u.x) * minor
            minor = r
        }
        runDrawing("sketch.ellipse", ["center": [center.x, center.y], "major": [major.x, major.y], "minor_radius": minor],
                   snaps: pointSnaps([(center, snap)]))
    }

    /// A regular polygon about `center`, with a corner (inscribed) or a side's middle
    /// (circumscribed) toward `vertex`.
    func addPolygon(center: SIMD2<Double>, vertex: SIMD2<Double>, snap: SketchSnap? = nil) {
        let d = vertex - center, r = simd_length(d)
        guard r > 1e-6 else { return }
        let angle = atan2(d.y, d.x) * 180 / .pi
        runDrawing(polygonMode == .inscribed ? "sketch.polygon.inscribed" : "sketch.polygon.circumscribed",
                   ["center": [center.x, center.y], "radius": r, "sides": polygonSides, "angle": angle],
                   snaps: pointSnaps([(center, snap)]))
    }

    /// A slot between the centres of its two round ends, `width` across.
    func addSlot(from p0: SIMD2<Double>, to p1: SIMD2<Double>, width: Double, snaps: [SketchSnap?] = []) {
        guard simd_distance(p0, p1) > 1e-6, width > 1e-6 else { return }
        let s = snaps + Array(repeating: nil, count: max(0, 2 - snaps.count))
        runDrawing("sketch.slot.center_to_center", ["p0": [p0.x, p0.y], "p1": [p1.x, p1.y], "width": width],
                   snaps: pointSnaps([(p0, s[0]), (p1, s[1])]))
    }

    /// A loose point.
    func addPoint(_ at: SIMD2<Double>, snap: SketchSnap? = nil) {
        runDrawing("sketch.point", ["point": [at.x, at.y]], snaps: pointSnaps([(at, snap)]))
    }

    /// Opens the text sheet for a text starting at `at`.
    func beginText(at: SIMD2<Double>) {
        textPlacement = TextPlacement(at: at)
    }

    /// Writes the text of the open sheet with the text tool's settings.
    func addText() {
        guard let place = textPlacement else { return }
        textPlacement = nil
        let t = textSettings
        guard !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var params: [String: Any] = ["text": t.text, "at": [place.at.x, place.at.y], "height": t.height]
        if let font = t.font { params["font"] = font }
        if t.bold { params["bold"] = true }
        if t.italic { params["italic"] = true }
        runDrawing("sketch.text", params, snaps: [], editing: true)
    }

    /// The tangent direction leaving a curve's end point, for the tangent arc's preview: along
    /// a line, away from its other end; at an arc's end, square to its radius, away from the arc.
    func tangentLeaving(_ pointID: String) -> (at: SIMD2<Double>, dir: SIMD2<Double>)? {
        guard let info = constraintInfo, let at = info.points[pointID] else { return nil }
        for g in info.geometry where g.start == pointID || g.end == pointID {
            let other = g.start == pointID ? g.endAt : g.startAt
            if g.type == "line", let other {
                let d = at - other
                if simd_length(d) > 1e-9 { return (at, simd_normalize(d)) }
            } else if g.type == "arc", let c = g.centerAt, let other {
                let r = at - c
                var t = SIMD2(-r.y, r.x)
                if simd_dot(t, at - other) < 0 { t = -t }
                if simd_length(t) > 1e-9 { return (at, simd_normalize(t)) }
            }
        }
        return nil
    }

    /// Draws, then ties the new points to what they snapped to (coincident, midpoint, on a
    /// curve, horizontal…), all as one undo step. A tie the solver refuses is left out quietly.
    /// With no sketch yet (the first curve on a plane or a face), the sketch is made first, in
    /// the same undo step; on a face, the points are moved into the frame the engine gives it.
    private func runDrawing(_ command: String, _ params: [String: Any], snaps: [PendingSnap], editing: Bool = false) {
        guard let target = sketch else { return }
        beginBusy()
        let box = self.box, made = self.madeSketches
        let token = target.token, plane = target.plane, knownID = target.id
        worker.async {
            func call(_ command: String, _ params: [String: Any]) throws -> [String: Any] {
                let json = try EngineJSON.encode(params)
                let text = try box.engine.execute(command: command, paramsJson: json)
                return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
            }
            let depth = box.engine.undoDepth()
            var newID: UInt64?
            var usedID: UInt64?
            let drawn = Result<Void, Error> {
                var params = params, snaps = snaps
                var id = knownID ?? made.get(token)
                // The sketch may be gone (undone, deleted) or hidden since: then a new one.
                if let have = id {
                    let timeline = (try? box.engine.timeline()) ?? []
                    let alive = timeline.contains { $0.id == have && $0.kind == "Sketch" && !$0.suppressed }
                    let shown = (try? box.engine.execute(command: "sketch.inspect", paramsJson: "{\"sketch\": \(have)}"))
                        .flatMap { SketchGeometry(inspectReply: $0) }?.visible ?? false
                    if !alive || !shown { id = nil }
                }
                if id == nil {
                    // A face that is not flat takes the plane touching it.
                    var reply: [String: Any]
                    do {
                        reply = try call("sketch.create", ["plane": plane.commandValue, "project_edges": false])
                    } catch where plane.facePoint != nil {
                        var tangent = plane
                        tangent.facePoint = nil
                        reply = try call("sketch.create", ["plane": tangent.commandValue, "project_edges": false])
                    }
                    _ = try? call("sketch.finish", [:])
                    guard let madeID = (reply["sketch"] as? NSNumber)?.uint64Value else {
                        throw CraftError.Engine(message: "El motor no devolvió el boceto nuevo.")
                    }
                    made.set(token, madeID)
                    newID = madeID
                    id = madeID
                }
                guard let id else { return }
                usedID = id
                // On a face (or any plane but the standard ones) the engine's frame can differ
                // from the one the points were taken in: move them into it.
                if plane.standardName == nil,
                   let text = try? box.engine.execute(command: "sketch.inspect", paramsJson: "{\"sketch\": \(id)}"),
                   let engine = SketchGeometry(inspectReply: text)?.plane, engine != plane {
                    let map = { (q: SIMD2<Double>) -> SIMD2<Double> in engine.local(plane.world(q)) }
                    if let pts = params["points"] as? [[Double]] {
                        params["points"] = pts.map { p -> [Double] in let m = map([p[0], p[1]]); return [m.x, m.y] }
                    }
                    for key in ["center", "start", "end", "through", "major", "p0", "p1", "point", "at"] {
                        if let c = params[key] as? [Double], c.count == 2 {
                            let m = map([c[0], c[1]])
                            params[key] = [m.x, m.y]
                        }
                    }
                    // A turn measured in the app's frame (a polygon's first corner) turns with it.
                    if let a = params["angle"] as? Double, params["sides"] != nil {
                        let o = map(.zero), x = map([1, 0]) - o
                        params["angle"] = a + atan2(x.y, x.x) * 180 / .pi
                    }
                    snaps = snaps.map { PendingSnap(at: map($0.at), from: $0.from.map(map), links: $0.links) }
                }
                params["sketch"] = id
                if editing {
                    // A few commands (text) only work in the sketch being edited.
                    _ = try call("sketch.edit", ["sketch": id])
                    defer { _ = try? call("sketch.finish", [:]) }
                    _ = try call(command, params)
                } else {
                    _ = try call(command, params)
                }
                guard !snaps.isEmpty,
                      let reply = try? box.engine.execute(command: "sketch.inspect", paramsJson: "{\"sketch\": \(id)}"),
                      let info = ConstraintInfo(inspectReply: reply, editing: true) else { return }
                for (c, p) in Self.snapCommands(snaps, info) {
                    var p = p
                    p["sketch"] = id
                    _ = try? call(c, p)
                }
            }
            // Counted, not assumed: what the engine really recorded (see CraftEngine.undoDepth).
            let steps = Int(box.engine.undoDepth() - depth)
            Task { @MainActor in
                self.endBusy()
                if steps > 0 { self.registerUndo(named: command, steps: steps) }
                if case .failure(let error) = drawn { self.message = Self.describe(error) }
                if let newID, self.sketch?.token == token {
                    self.sketch?.id = newID
                    self.sketch?.name = "Boceto"
                }
                // Only the sketch that was drawn in changed: the other sketches' layers are reused.
                self.refresh(sketches: usedID.map { [$0] } ?? nil)
            }
        }
    }

    /// The constraint commands that tie freshly drawn points to their snaps.
    nonisolated static func snapCommands(_ snaps: [PendingSnap], _ info: ConstraintInfo) -> [(String, [String: Any])] {
        var out: [(String, [String: Any])] = []
        func point(at p: SIMD2<Double>, not other: String?) -> String? {
            info.pointOrder.last { id in id != other && (info.points[id].map { simd_distance($0, p) < 1e-6 } ?? false) }
        }
        func line(from a: SIMD2<Double>, to b: SIMD2<Double>) -> String? {
            info.geometry.last { g in
                guard g.type == "line", let s = g.startAt, let e = g.endAt else { return false }
                return (simd_distance(s, a) < 1e-6 && simd_distance(e, b) < 1e-6) || (simd_distance(s, b) < 1e-6 && simd_distance(e, a) < 1e-6)
            }?.id
        }
        for snap in snaps {
            for link in snap.links {
                switch link {
                case .point(let target):
                    // Landing exactly on a point usually merges the two; tie them only if not.
                    if info.points[target] != nil, let p = point(at: snap.at, not: target) {
                        out.append(("sketch.constraint.coincident", ["a": p, "b": target]))
                    }
                case .midpoint(let l):
                    if let p = point(at: snap.at, not: nil) { out.append(("sketch.constraint.midpoint", ["a": p, "b": l])) }
                case .onCurve(let c):
                    if let p = point(at: snap.at, not: nil) { out.append(("sketch.constraint.coincident", ["a": p, "b": c])) }
                case .horizontal, .vertical:
                    if let from = snap.from, let l = line(from: from, to: snap.at) {
                        out.append((link == .horizontal ? "sketch.constraint.horizontal" : "sketch.constraint.vertical", ["line": l]))
                    }
                case .perpendicular(let other):
                    if let from = snap.from, let l = line(from: from, to: snap.at) {
                        out.append(("sketch.constraint.perpendicular", ["a": l, "b": other]))
                    }
                }
            }
        }
        return out
    }

    // MARK: - Features

    /// Opens a tool, keeping the current selection as what it works on.
    func open(_ kind: ToolKind) {
        // A sketch pattern works on the sketch being edited, so it keeps that sketch open.
        if !kind.isSketchPattern { leaveSketch() }
        lastValidEdgeTool = nil
        restoreEdgeValueOnFailure = false
        panel = nil
        sketchOp = nil
        sketchAttributesOpen = false
        patternCenterPicking = false
        patternEntryOpen = nil
        rotateBubblePoint = nil
        rotateEntryAxis = nil
        valueEntryOpen = false
        toolFieldEntry = nil
        numberEntry = nil
        taperEntryOpen = false
        var tool = ToolState(kind: kind)
        if let last = lastValues[kind] { tool = last }
        // Revolving about a picked edge is the natural reading when an edge is selected.
        if kind == .revolve, selection.contains(where: \.isEdge) { tool.axis = .pickedEdge }
        // A circular pattern's point starts on the selected object/objects and can be dragged.
        if kind == .patternCircular, let c = bodiesCentre { tool.patternCenter = c }
        if kind == .sketchPatternCircular {
            let c = selectionCentre
            if c != .zero { tool.patternCenter = SIMD3<Double>(c.x, c.y, 0) }
        }
        if kind.isPrimitive {
            // On the face picked, if one is; else on the grid at the origin.
            tool.primitiveBase = .zero
            tool.primitiveUp = [0, 0, 1]
            tool.primitiveBody = nil
            tool.primitiveOperation = .new
            if case .face(let body, _, let p, let n)? = selection.first(where: \.isFace) {
                tool.primitiveBase = p
                tool.primitiveUp = simd_normalize(n)
                tool.primitiveBody = body
            }
        }
        if kind.isConstruct {
            // What is picked is where it starts from.
            tool.constructRefs = selection.compactMap { s -> ConstructRef? in
                switch s {
                case .face(_, _, let p, let n): .face(point: p, normal: n)
                case .edge(_, let p): .edge(p)
                default: nil
                }
            }
        }
        if kind.isGuided {
            tool.sweepPath = []
            tool.loftSections = []
            tool.sweepProfile = nil
            tool.primitiveOperation = .new
            tool.guidedBodies = meshes.map(\.name)
            // What is picked is where it starts: figures and planar faces, in the order picked.
            let picked = selection.compactMap { s -> FeatureSection? in
                switch s {
                case .profile(let id, let name, let index, let curves): .region(sketch: id, name: name, index: index, curves: curves)
                case .face(let body, _, let p, let n): .face(point: p, normal: n, body: body)
                case .sketch(let id, let name):
                    sketchLayers.first { $0.id == id && $0.profiles > 0 }.map { _ in .region(sketch: id, name: name, index: 0, curves: []) }
                default: nil
                }
            }
            if kind == .sweep { tool.sweepProfile = picked.first } else { tool.loftSections = picked }
        }
        if kind.isFaceTool {
            tool.faceBody = nil
            tool.facePicks = []
            tool.cutter = nil
            tool.offsetEdge = nil
            for s in selection {
                switch s {
                case .face(let body, _, let p, let n):
                    if kind == .splitBody { tool.faceBody = tool.faceBody ?? body } else { tool.facePicks.append(FacePick(body: body, point: p, normal: n)) }
                case .edge(let body, let p):
                    if kind == .edgeOffset { tool.offsetEdge = p }
                    if kind == .splitBody { tool.faceBody = tool.faceBody ?? body }
                case .body(let name):
                    if kind == .splitBody { tool.faceBody = tool.faceBody ?? name }
                    if kind == .align, tool.facePicks.isEmpty, let f = bestPlanarFace(of: name, facing: nil) {
                        tool.facePicks = [f]
                        tool.alignAutoFace = true
                    }
                default: break
                }
            }
            if kind.takesOneFace { tool.facePicks = Array(tool.facePicks.prefix(1)) }
        }
        if kind.isPrimitive || kind.isConstruct || kind.isGuided || kind.isFaceTool { selection = [] }
        activeTool = tool
    }

    /// Stands the open primitive on a face (to join or cut it, if asked) or on the grid.
    func placePrimitive(on face: Selection?, ground: SIMD3<Double>?) {
        guard var tool = activeTool, tool.kind.isPrimitive else { return }
        if case .face(let body, _, let p, let n)? = face {
            tool.primitiveBase = p
            tool.primitiveUp = simd_normalize(n)
            tool.primitiveBody = body
        } else if let g = ground {
            tool.primitiveBase = g
            tool.primitiveUp = [0, 0, 1]
            tool.primitiveBody = nil
            tool.primitiveOperation = .new
        } else {
            return
        }
        activeTool = tool
    }

    /// Barrido: the figure to sweep (replacing the one there was).
    func setSweepProfile(_ section: FeatureSection?) {
        guard var tool = activeTool, tool.kind == .sweep else { return }
        tool.sweepProfile = section
        activeTool = tool
    }

    /// Barrido: a piece of the path, added at the end or taken away.
    func toggleSweepPiece(_ piece: PathPiece) {
        guard var tool = activeTool, tool.kind == .sweep else { return }
        if let i = tool.sweepPath.firstIndex(where: { $0.same(piece) }) {
            tool.sweepPath.remove(at: i)
        } else {
            tool.sweepPath.append(piece)
        }
        activeTool = tool
    }

    /// Recubrir: a figure added as the next section, or taken away.
    func toggleLoftSection(_ section: FeatureSection) {
        guard var tool = activeTool, tool.kind == .loft else { return }
        if let i = tool.loftSections.firstIndex(where: { $0.same(section) }) {
            tool.loftSections.remove(at: i)
        } else if tool.loftSections.count < 50 {
            tool.loftSections.append(section)
        }
        activeTool = tool
    }

    /// The open face tool's body, faces, edge or cutter, set from a tap or a chip.
    func setFaceBody(_ body: String?) {
        guard var tool = activeTool, tool.kind.isFaceTool else { return }
        tool.faceBody = body
        activeTool = tool
    }

    func toggleFacePick(_ face: FacePick) {
        guard var tool = activeTool, tool.kind.isFaceTool else { return }
        tool.alignAutoFace = false
        if let i = tool.facePicks.firstIndex(where: { $0.same(face) }) {
            tool.facePicks.remove(at: i)
        } else if tool.kind.takesOneFace {
            tool.facePicks = [face]
        } else {
            tool.facePicks.append(face)
        }
        activeTool = tool
    }

    func setOffsetEdge(_ point: SIMD3<Double>?) {
        guard var tool = activeTool, tool.kind == .edgeOffset else { return }
        tool.offsetEdge = point
        activeTool = tool
    }

    /// Sets the cutter; a sketch line of the same sketch is added to (or taken from) the lines.
    func setCutter(_ cutter: Cutter?) {
        guard var tool = activeTool, tool.kind.isFaceTool else { return }
        if case .sketch(let id, let name, let curves)? = cutter, case .sketch(let had, _, let old)? = tool.cutter, had == id, tool.kind == .splitBody {
            var merged = old
            for c in curves { if let i = merged.firstIndex(of: c) { merged.remove(at: i) } else { merged.append(c) } }
            tool.cutter = merged.isEmpty ? nil : .sketch(id: id, name: name, curves: merged)
        } else if cutter != nil, cutter == tool.cutter {
            tool.cutter = nil
        } else {
            tool.cutter = cutter
        }
        // Alinear: a face the app chose turns to the one that best faces where it goes.
        if tool.kind == .align, tool.alignAutoFace, let body = tool.facePicks.first?.body,
           let target = Self.alignTargetNormal(tool.cutter), let f = bestPlanarFace(of: body, facing: target) {
            tool.facePicks = [f]
        }
        activeTool = tool
    }

    /// Picks the moving body first (Alinear): its best face is chosen, and can be changed.
    func setAlignBody(_ body: String) {
        guard var tool = activeTool, tool.kind == .align,
              let f = bestPlanarFace(of: body, facing: Self.alignTargetNormal(tool.cutter)) else { return }
        tool.facePicks = [f]
        tool.alignAutoFace = true
        activeTool = tool
    }

    private static func alignTargetNormal(_ cutter: Cutter?) -> SIMD3<Double>? {
        switch cutter {
        case .face(_, _, let n)?: return simd_normalize(n)
        case .plane("XY")?: return [0, 0, 1]
        case .plane("XZ")?: return SketchPlane.xz.normal
        case .plane("YZ")?: return [1, 0, 0]
        default: return nil
        }
    }

    /// A flat face of a body, from its display mesh: the one whose outward normal points most
    /// against `target` (so it can rest on it), or the bottom one with no target; larger wins a
    /// tie. Its point is inside the face (the middle of its biggest triangle).
    func bestPlanarFace(of body: String, facing target: SIMD3<Double>?) -> FacePick? {
        let goal = target ?? [0, 0, 1]
        let best = faceShapes(of: body).values.filter(\.flat).min { x, y in
            let dx = simd_dot(x.normal, goal), dy = simd_dot(y.normal, goal)
            return abs(dx - dy) > 1e-6 ? dx < dy : x.area > y.area
        }
        return best.map { FacePick(body: body, point: $0.point, normal: $0.normal) }
    }

    /// Whether a face of a body (by its B-rep index) is flat, from its display mesh.
    func isFlatFace(body: String, face: UInt32) -> Bool {
        faceShapes(of: body)[face]?.flat ?? false
    }

    struct FaceShape { var normal: SIMD3<Double>; var area = 0.0; var flat = true; var big = 0.0; var point = SIMD3<Double>() }

    /// Each face of a body's display mesh: its outward normal, area, whether it is flat, and a
    /// point inside it (the middle of its biggest triangle).
    func faceShapes(of body: String) -> [UInt32: FaceShape] {
        guard let mesh = meshes.first(where: { $0.name == body }) else { return [:] }
        let pos = mesh.positions, idx = mesh.indices
        func v(_ i: UInt32) -> SIMD3<Double> {
            let k = Int(i) * 3
            return SIMD3(Double(pos[k]), Double(pos[k + 1]), Double(pos[k + 2]))
        }
        var faces: [UInt32: FaceShape] = [:]
        for t in 0..<min(mesh.triangleFaces.count, idx.count / 3) {
            let a = v(idx[3 * t]), b = v(idx[3 * t + 1]), c = v(idx[3 * t + 2])
            let cr = simd_cross(b - a, c - a)
            let area = simd_length(cr) / 2
            guard area > 1e-9 else { continue }
            var n = cr / (2 * area)
            // Outward by the mesh's own normals, whatever the winding.
            let k = Int(idx[3 * t]) * 3
            if k + 2 < mesh.normals.count {
                let vn = SIMD3(Double(mesh.normals[k]), Double(mesh.normals[k + 1]), Double(mesh.normals[k + 2]))
                if simd_dot(vn, n) < 0 { n = -n }
            }
            let id = mesh.triangleFaces[t]
            var acc = faces[id] ?? FaceShape(normal: n)
            if simd_dot(acc.normal, n) < 0.999 { acc.flat = false }
            acc.area += area
            if area > acc.big { acc.big = area; acc.point = (a + b + c) / 3 }
            faces[id] = acc
        }
        return faces
    }

    /// Adds a reference to the open construction tool, or takes it away if it is there.
    func toggleConstructRef(_ ref: ConstructRef) {
        guard var tool = activeTool, tool.kind.isConstruct else { return }
        if let i = tool.constructRefs.firstIndex(where: { Self.sameRef($0, ref) }) {
            tool.constructRefs.remove(at: i)
        } else {
            // Three references is the most any method takes: the oldest goes.
            if tool.constructRefs.count >= 3 { tool.constructRefs.removeFirst() }
            tool.constructRefs.append(ref)
        }
        activeTool = tool
    }

    private static func sameRef(_ a: ConstructRef, _ b: ConstructRef) -> Bool {
        switch (a, b) {
        case let (.face(p, _), .face(q, _)): simd_distance(p, q) < 0.5
        case let (.edge(p), .edge(q)), let (.vertex(p), .vertex(q)): simd_distance(p, q) < 0.5
        default: a == b
        }
    }

    /// The sketch a sketch pattern works on: the sketch being edited, or the picked sketch/profile.
    private var sketchPatternLayer: SketchLayer? {
        if let id = sketch?.id, let layer = sketchLayers.first(where: { $0.id == id }) { return layer }
        if let id = selection.compactMap(\.sketchID).first, let layer = sketchLayers.first(where: { $0.id == id }) { return layer }
        return nil
    }

    private func toolTarget(_ kind: ToolKind) -> SketchLayer? {
        kind.isSketchPattern ? sketchPatternLayer : extrudeTarget
    }

    /// The circular pattern's centre in world space (the draggable point's position).
    var patternCenterWorld: SIMD3<Double>? {
        guard let tool = activeTool, tool.kind.isCircularPattern else { return nil }
        if tool.kind == .sketchPatternCircular {
            guard let plane = sketch?.plane ?? sketchPatternLayer?.plane else { return nil }
            return plane.world(SIMD2(tool.patternCenter.x, tool.patternCenter.y))
        }
        return tool.patternCenter
    }

    /// The engine commands a tool will run now: one for ordinary tools, or one copy move per
    /// instance for a Uniform circular pattern.
    private func toolCommands(_ tool: ToolState) -> Result<[(String, [String: Any])], ToolProblem> {
        if tool.kind == .patternCircular, tool.patternOrientation == .uniform {
            guard !selectedBodies.isEmpty else { return .failure(.pick("Selecciona un cuerpo.")) }
            guard let c = bodiesCentre else { return .failure(.pick("No encuentro el centro del objeto.")) }
            return tool.uniformCircularCommands(bodies: selectedBodies, anchor: c)
        }
        if tool.kind == .sketchPatternCircular, tool.patternOrientation == .uniform {
            guard let target = sketchPatternLayer else { return .failure(.pick("Selecciona un objeto de un boceto.")) }
            // The middle of what is copied, also when a whole sketch is picked without opening it.
            let ids = ToolState.sketchPatternEntities(selection: selection, target: target, sketchEntities: sketchSelection)
            let pts = ids.flatMap { target.curveSegments[$0] ?? [] }.map { target.plane.local($0) }
            return tool.uniformSketchCommands(selection: selection, target: target, sketchEntities: sketchSelection,
                                              anchor: pts.isEmpty ? selectionCentre : Self.boxCentre(pts))
        }
        switch tool.command(selection: selection, target: toolTarget(tool.kind), bodies: selectedBodies,
                            centre: bodiesCentre, onlyBody: meshes.count == 1 ? meshes.first?.name : nil,
                            sketchEntities: sketchSelection) {
        case .success(let (command, params)):
            // An edge's offset is a 3D curve: it goes in a sketch of its own, one undo step.
            if tool.kind == .edgeOffset {
                return .success([("sketch.create", ["plane": "XY"]), (command, params), ("sketch.finish", [:])])
            }
            if let ring = ringOnFace(tool, params) { return .success(ring) }
            return .success([(command, params)])
        case .failure(let problem): return .failure(problem)
        }
    }

    /// The values each tool was last used with, so the next use starts from them.
    private var lastValues: [ToolKind: ToolState] = [:]

    func cancelTool() {
        activeTool = nil
        constructionPreview = []
        patternCenterPicking = false
        patternEntryOpen = nil
        rotateDragAxis = nil
        rotateBubblePoint = nil
        rotateEntryAxis = nil
        valueEntryOpen = false
        toolFieldEntry = nil
        numberEntry = nil
        taperEntryOpen = false
        if importScaling {
            importScaling = false
            selection = []
        }
    }

    /// Extruir's direction and operation, kept in step so neither does nothing. A picked face
    /// pushed out adds and pushed in cuts (its own body has nothing to cut outside, nor to add
    /// inside), whichever of the two was changed. A sketch that starts to cut goes to the side
    /// where there is material, when there is only on one; the direction can be changed after.
    private func aimedExtrude(_ tool: ToolState, from old: ToolState?) -> ToolState {
        guard tool.kind == .extrude, !tool.symmetric else { return tool }
        let old = old?.kind == .extrude ? old : nil
        var tool = tool
        if selection.contains(where: \.isFace) {
            if let old, old.cut == tool.cut, old.flipped != tool.flipped { tool.cut = tool.flipped } else { tool.flipped = tool.cut }
            return tool
        }
        guard tool.cut != (old?.cut ?? false), let side = materialSide else { return tool }
        // Cutting goes into the material; back to a new body, out of it.
        tool.flipped = tool.cut ? side < 0 : side > 0
        return tool
    }

    /// Which side of the sketch to extrude has a body: 1 along its normal, -1 behind it, nil
    /// for none or both.
    private var materialSide: Int? {
        guard let target = extrudeTarget, !target.segments.isEmpty else { return nil }
        let regions = Self.pickedRegions(selection, of: target)
        let shapes = target.profileShapes.filter { regions.isEmpty || regions.contains($0.index) }
        let points = shapes.isEmpty ? [ToolState.centre(of: target)] : shapes.map { SIMD3<Double>($0.centroid) }
        let n = target.plane.normal
        func hits(_ d: SIMD3<Double>) -> Bool {
            points.contains { ViewportPicker.face(along: Ray(origin: $0 + d * 0.01, direction: d), meshes: meshes) != nil }
        }
        let front = hits(n), behind = hits(-n)
        return front == behind ? nil : (front ? 1 : -1)
    }

    private static func pickedRegions(_ selection: [Selection], of target: SketchLayer) -> [Int] {
        ToolState.regions(selection, of: target) ?? []
    }

    /// The engine's ring always lies flat: on a face that is not level it is made apart, turned
    /// to lie on the face, and then joined or cut. One undo step.
    private func ringOnFace(_ tool: ToolState, _ params: [String: Any]) -> [(String, [String: Any])]? {
        let up = tool.primitiveGrowth
        let turn = simd_cross(SIMD3<Double>(0, 0, 1), up)
        guard tool.kind == .torus, simd_length(turn) > 1e-6, let centre = params["center"] else { return nil }
        let taken = Set(bodyItems.map(\.name))
        let name = taken.contains("Toroide") ? (2...).lazy.map { "Toroide \($0)" }.first { !taken.contains($0) }! : "Toroide"
        var ring = params
        ring["operation"] = "new"
        ring["targets"] = nil
        ring["body_name"] = name
        let axis = simd_normalize(turn)
        let degrees = atan2(simd_length(turn), up.z) * 180 / .pi
        var out: [(String, [String: Any])] = [
            ("solid.torus", ring),
            ("solid.move", ["bodies": [name], "translate": [0, 0, 0], "angle": "\(degrees) deg",
                            "axis": [axis.x, axis.y, axis.z], "origin": centre]),
        ]
        if let targets = params["targets"] as? [String], let target = targets.first, let operation = params["operation"] {
            out.append(("solid.combine", ["target": target, "tools": [name], "operation": operation]))
        }
        return out
    }

    /// Runs the open tool for real: one command, one undo step.
    func commitTool() {
        guard let tool = activeTool else { return }
        if let problem = edgeValueProblem {
            toolProblem = problem
            return
        }
        // Accepting the import's Escalar unchanged keeps the import as it came.
        if importScaling, tool.kind == .scale,
           tool.scaleUniform ? tool.factor == 1 : (tool.scaleFactors == [1, 1, 1]) {
            cancelTool()
            return
        }
        switch toolCommands(tool) {
        case .failure(let problem):
            toolProblem = problem.message
        case .success(let commands):
            guard let first = commands.first else { return }
            lastValues[tool.kind] = tool
            let finish: @MainActor () -> Void = {
                self.activeTool = nil
                self.constructionPreview = []
                self.selection = []
                if tool.kind.isSketchPattern { self.sketchSelection = [] }
                self.importScaling = false
            }
            if commands.count > 1 {
                runBatch(commands, named: tool.kind.command,
                         done: { finish() }, failed: {})
                return
            }
            let (command, params) = first
            // The sketch an extrude or revolve used stays shown: the extrude and the show are
            // two engine steps, undone as one.
            if keepSketchesVisible, tool.kind == .extrude || tool.kind == .revolve, let sketchID = params["sketch"] as? UInt64 {
                run(command, params, undoable: false) { _ in
                    let first = self.lastRunSteps
                    let register = {
                        let steps = first + self.lastRunSteps
                        if steps > 0 { self.registerUndo(named: command, steps: steps) }
                        finish()
                    }
                    self.run("browser.visibility", ["visible": true, "items": [sketchID]], undoable: false,
                             done: { _ in register() }, failed: { register() })
                }
            } else {
                run(command, params) { _ in finish() }
            }
        }
    }

    /// Debounced: while a value is being dragged, only the last change is previewed.
    private func schedulePreview() {
        previewGeneration += 1
        let generation = previewGeneration
        guard var tool = activeTool else { return }
        if let problem = edgeValueProblem {
            previewMeshes = nil
            previewVersion += 1
            toolProblem = problem
            // Back to the last value that worked, or else to just under the limit.
            guard restoreEdgeValueOnFailure, let good = edgeFallback(for: tool), good != tool else { return }
            let size = good.kind == .fillet ? good.radius : good.distance
            message = "\(problem) Vuelvo a \(size.formatted(.number.precision(.fractionLength(0...2)))) mm."
            activeTool = good
            // Assigning `activeTool` here usually runs its didSet, which schedules this same
            // preview for the restored value. Swift suppresses the observer when this runs
            // inside didSet (a panel field changed the value), so carry on ourselves then.
            if previewGeneration != generation { return }
            tool = good
            toolProblem = nil
            previewMeshes = nil
            previewVersion += 1
        }
        let built = toolCommands(tool)
        guard case .success(let commands) = built, !commands.isEmpty else {
            if case .failure(let problem) = built { toolProblem = problem.message }
            previewMeshes = nil
            previewVersion += 1
            return
        }
        // Sketch commands have no bodies to preview in orange: the sketch updates on Aceptar.
        if commands.allSatisfy({ $0.0.hasPrefix("sketch.") }) {
            previewMeshes = nil
            previewVersion += 1
            toolProblem = nil
            return
        }
        if tool.kind.isConstruct, let (command, params) = commands.first {
            previewMeshes = nil
            previewVersion += 1
            guard let json = try? EngineJSON.encode(params) else {
                constructionPreview = []
                toolProblem = EngineJSON.InvalidValue().errorDescription
                return
            }
            let known = Set(constructions.map(\.id))
            let box = self.box
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self, generation == self.previewGeneration else { return }
                self.worker.async {
                    let result = Result { try box.engine.previewConstruction(command: command, paramsJson: json) }
                    Task { @MainActor in
                        guard generation == self.previewGeneration, self.activeTool?.kind.isConstruct == true else { return }
                        switch result {
                        case .success(let items):
                            self.constructionPreview = items.filter { !known.contains($0.id) }
                            self.toolProblem = self.constructionPreview.isEmpty ? "Con eso no sale nada: toca otra referencia." : nil
                        case .failure(let error):
                            self.constructionPreview = []
                            self.toolProblem = Self.describe(error)
                        }
                    }
                }
            }
            return
        }
        let payload: [[String: Any]] = commands.map { ["command": $0.0, "params": $0.1] }
        guard let script = try? EngineJSON.encode(payload) else {
            previewMeshes = nil
            previewVersion += 1
            toolProblem = EngineJSON.InvalidValue().errorDescription
            return
        }
        let request = (generation: generation, script: script)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, generation == self.previewGeneration else { return }
            self.dispatchPreview(request)
        }
    }

    /// A value the picked edges can take, to replace one past the limit or refused by the
    /// engine: the last one that worked if it still fits these edges and is the same kind,
    /// else just under the limit.
    private func edgeFallback(for tool: ToolState) -> ToolState? {
        guard tool.kind == .fillet || tool.kind == .chamfer else { return nil }
        let limit = edgeValueLimit
        if let last = lastValidEdgeTool, last.kind == tool.kind {
            let value = last.kind == .fillet ? last.radius : last.distance
            if limit == nil || value < limit! - 1e-6 { return last }
        }
        guard let limit, limit > 0.2 else { return nil }
        var clamped = tool
        let v = ((limit - 0.1) * 10).rounded(.down) / 10
        if clamped.kind == .fillet { clamped.radius = v } else { clamped.distance = v }
        return clamped
    }

    /// Runs a preview on the engine's serial queue. While one runs, only the newest waiting
    /// request is kept: intermediate values of a drag are dropped instead of queued.
    private func dispatchPreview(_ request: (generation: Int, script: String)) {
        guard request.generation == previewGeneration, activeTool != nil else { return }
        if previewInFlight {
            pendingPreview = request
            return
        }
        previewInFlight = true
        let box = self.box
        worker.async {
            let result = Result { try box.engine.previewMeshesBatch(commandsJson: request.script) }
            Task { @MainActor in
                self.finishPreview(request.generation, result: result)
            }
        }
    }

    private func finishPreview(_ generation: Int, result: Result<[BodyMesh], Error>) {
        previewInFlight = false
        if generation == previewGeneration, let active = activeTool {
            switch result {
            case .success(let meshes):
                previewMeshes = meshes
                toolProblem = nil
                if edgeToolOpen { lastValidEdgeTool = active }
            case .failure(let error):
                previewMeshes = nil
                toolProblem = Self.describe(error)
                // Too big a radius: say so, and go back to the last one that worked.
                if edgeToolOpen, restoreEdgeValueOnFailure, let good = edgeFallback(for: active), good != active {
                    let size = good.kind == .fillet ? good.radius : good.distance
                    let what = good.kind == .fillet ? "Ese radio" : "Esa distancia"
                    let text = Self.describe(error)
                    // The engine says how far it would go: "...builds at a distance of 9.99 mm".
                    var limit = ""
                    if let r = text.range(of: #"builds at an? (radius|distance) of ([0-9.]+) mm"#, options: .regularExpression),
                       let n = text[r].split(separator: " ").dropLast().last {
                        limit = " (como mucho, unos \(n.replacingOccurrences(of: ".", with: ",")) mm)"
                    }
                    message = "\(what) no cabe en la arista\(limit). Vuelvo a \(size.formatted(.number.precision(.fractionLength(0...2)))) mm."
                    toolProblem = nil
                    activeTool = good
                }
            }
            previewVersion += 1
        }
        if let pending = pendingPreview {
            pendingPreview = nil
            if pending.generation == previewGeneration, activeTool != nil {
                dispatchPreview(pending)
            }
        }
    }

    /// Where the open tool's 3D arrow sits and which way it points, if it has one.
    ///
    /// Shown as soon as something extrudable is picked, before any tool is open (Shapr3D): drag
    /// it and Extrude opens with that distance; tap it and Extrude opens with the value dialog.
    var toolHandle: (origin: SIMD3<Double>, direction: SIMD3<Double>)? {
        // A whole sketch picked shows Mover's manipulator; its regions still extrude by a tap
        // inside them (that picks the region, and its arrow).
        if activeTool == nil, gizmoKey?.hasPrefix("k:") == true { return nil }
        // Picked edges: the arrow that rounds them one way and chamfers them the other.
        if let tool = activeTool, tool.kind == .fillet || tool.kind == .chamfer { return edgeHandle }
        if let tool = activeTool, tool.kind.isPrimitive {
            guard tool.kind != .torus else { return nil }
            let up = tool.primitiveGrowth
            // A sphere's arrow starts at its centre and drags its radius.
            if tool.kind == .sphere { return (tool.primitiveBase + up * tool.primitiveRadius, up) }
            return (tool.primitiveBase, up)
        }
        if let tool = activeTool, tool.kind == .constructPlane {
            guard tool.constructValue == .offset, let ref = tool.constructRefs.first else { return nil }
            switch ref {
            case .face(let p, let n): return (p, simd_normalize(n))
            case .origin(let name):
                return (.zero, name == "XY" ? [0, 0, 1] : (name == "XZ" ? [0, 1, 0] : [1, 0, 0]))
            case .item(let name, _):
                guard let c = constructions.first(where: { $0.name == name }), c.dirX.count == 3, c.dirY.count == 3 else { return nil }
                let x = SIMD3<Double>(c.dirX.map(Double.init)), y = SIMD3<Double>(c.dirY.map(Double.init))
                return (SIMD3<Double>(c.origin.map(Double.init)), simd_normalize(simd_cross(x, y)))
            default: return nil
            }
        }
        if let tool = activeTool, tool.kind == .patternLinear {
            guard let c = bodiesCentre else { return nil }
            let v = tool.patternAxis1.vector
            return (c, SIMD3<Double>(v[0], v[1], v[2]))
        }
        if activeTool == nil, sketch == nil, let h = edgeHandle { return h }
        let sign: Double
        if let tool = activeTool {
            guard tool.kind == .extrude || tool.kind == .offsetFace else { return nil }
            // Along the normal always: the value is signed, so a reversed extrude sits behind.
            sign = 1
        } else {
            guard sketch == nil, selectionIsExtrudable else { return nil }
            sign = 1
        }
        if case .face(_, _, let p, let n)? = selection.first(where: \.isFace) {
            return (p, simd_normalize(n) * sign)
        }
        guard let target = extrudeTarget, !target.segments.isEmpty else { return nil }
        let picked = selection.compactMap { s -> SIMD3<Float>? in
            if case .profile(let id, _, let index, _) = s, id == target.id {
                return target.profileShapes.first { $0.index == index }?.centroid
            }
            return nil
        }
        let centre: SIMD3<Double>
        if let first = picked.first {
            centre = SIMD3<Double>(picked.dropFirst().reduce(first, +) / Float(picked.count))
        } else {
            centre = SIMD3<Double>(target.segments.reduce(SIMD3<Float>.zero, +) / Float(target.segments.count))
        }
        return (centre, target.plane.normal * sign)
    }

    /// The sketch Girar works on, when a sketch (not bodies) is picked.
    var rotateSketch: SketchLayer? {
        guard let id = selection.compactMap(\.sketchID).first else { return nil }
        return sketchLayers.first { $0.id == id }
    }

    /// Girar's ring: where it turns about, the axis, and the angle so far.
    var rotateHandle: (centre: SIMD3<Double>, axis: SIMD3<Double>, angle: Double)? {
        if let g = moveGizmo {
            let turning = gizmoDrag?.ring == true ? gizmoDrag : nil
            return (g.centre, g.vector(turning?.axis ?? g.rings.first ?? .z), turning?.value ?? 0)
        }
        guard let tool = activeTool else { return nil }
        if tool.kind == .patternCircular, let c = patternCenterWorld {
            // A circular pattern's rings sit on its pivot: the one dragged picks the axis, and
            // the way and how far it is dragged set the turn (the spokes show the sweep).
            let v = tool.patternAxis.vector
            // The spokes follow the finger: the whole span (Total) or the turn to the first copy (Espaciado).
            return (c, SIMD3<Double>(v[0], v[1], v[2]), (tool.patternReversed ? -1 : 1) * min(tool.angle, 360))
        }
        guard tool.kind == .rotate else { return nil }
        let v = tool.rotationAxis.vector
        let axis = SIMD3<Double>(v[0], v[1], v[2])
        if let layer = rotateSketch { return (ToolState.centre(of: layer), axis, tool.rotation) }
        guard let c = bodiesCentre else { return nil }
        return (c, axis, tool.rotation)
    }

    /// A picked sketch's curves where Girar would put them (pairs of world points).
    var rotatePreviewSegments: [SIMD3<Float>] {
        guard let h = rotateHandle, h.angle != 0, let layer = rotateSketch else { return [] }
        let q = simd_quatd(angle: h.angle * .pi / 180, axis: h.axis)
        return layer.segments.map { SIMD3<Float>(h.centre + q.act(SIMD3<Double>($0) - h.centre)) }
    }


    // MARK: - Mover: the manipulator in the view

    /// Mover's manipulator: an arrow per axis to slide, a ring per axis to turn, about the
    /// middle of what is picked. Bodies and whole sketches slide along the world axes; picked
    /// curves of the sketch being edited slide along its two axes and turn about its normal.
    struct MoveGizmo {
        var centre: SIMD3<Double>
        var basis: [WorldAxis: SIMD3<Double>]
        var arrows: [WorldAxis]
        var rings: [WorldAxis]
        func vector(_ a: WorldAxis) -> SIMD3<Double> { basis[a] ?? [0, 0, 1] }
    }

    /// A drag in progress on the manipulator: the axis, arrow or ring, and the value so far
    /// (millimetres or degrees).
    struct GizmoDrag: Equatable {
        var axis: WorldAxis
        var ring: Bool
        var value: Double
    }

    /// What the field beside the manipulator shows: the last move (or the one in hand).
    struct GizmoField: Equatable {
        var point: CGPoint
        var axis: WorldAxis
        var ring: Bool
        var value: Double
        /// Already applied: typing a value changes that move instead of making a new one.
        var applied: Bool
    }

    /// What the calculator types for the manipulator: a new move, or a change to the last one.
    struct GizmoEntry: Equatable {
        var axis: WorldAxis
        var ring: Bool
        var applied: Double?
    }

    /// Mover on picked curves inside the sketch being edited.
    @Published var sketchMoveGizmo = false
    /// Snap: millimetre steps along an arrow, 15° steps on a ring.
    @Published var gizmoSnap = true
    /// «Copia»: each move leaves the original and moves a copy, which becomes the pick.
    @Published var moveCopy = false
    @Published var gizmoDrag: GizmoDrag?
    @Published var gizmoField: GizmoField?
    @Published var gizmoEntry: GizmoEntry?
    /// The manipulator's middle on screen (the Copia button sits under it).
    @Published var gizmoCentreScreen: CGPoint?

    /// The manipulator shows on picked curves of the sketch being edited: when Mover is chosen,
    /// or on a plain pick with Seleccionar (no other tool or panel open).
    var sketchGizmoOn: Bool {
        guard sketch != nil, !sketchSelection.isEmpty else { return false }
        if sketchMoveGizmo { return true }
        return activeTool == nil && sketchOp == nil && tool == .select && pendingConstraint == nil && !sketchAttributesOpen
    }

    /// Whole bodies picked (no faces or edges): the manipulator's bodies.
    var gizmoBodies: [String]? {
        guard !selection.isEmpty else { return nil }
        var names: [String] = []
        for item in selection {
            guard case .body(let name) = item else { return nil }
            names.append(name)
        }
        return names
    }

    /// What the manipulator works on, as a key: the pivot belongs to it.
    var gizmoKey: String? {
        if sectionEditing, section != nil, sketch == nil, activeTool == nil, !measuring { return Self.sectionKey }
        if sketchGizmoOn { return "s:" + sketchSelection.joined(separator: ",") }
        guard sketch == nil, activeTool == nil || activeTool?.kind == .move else { return nil }
        if selection.count == 1, case .sketch(let id, _)? = selection.first { return "k:\(id)" }
        if let names = gizmoBodies { return "b:" + names.joined(separator: ",") }
        return nil
    }

    /// The point moves and turns go about, once moved off the middle, and what it belongs to.
    @Published var gizmoPivot: (key: String, point: SIMD3<Double>)?

    /// The manipulator's middle before any pivot is moved.
    var gizmoDefaultCentre: SIMD3<Double>? {
        if gizmoKey == Self.sectionKey { return section?.origin }
        if sketchGizmoOn, let plane = sketch?.plane { return plane.world(selectionCentre) }
        if let layer = rotateSketch, gizmoKey?.hasPrefix("k:") == true { return ToolState.centre(of: layer) }
        return gizmoBodies != nil ? bodiesCentre : nil
    }

    var moveGizmo: MoveGizmo? {
        if gizmoKey == Self.sectionKey, let s = section {
            // The cut: one arrow along its normal, a curved arrow per tilt axis.
            return MoveGizmo(centre: s.origin, basis: [.x: s.u, .y: s.v, .z: s.normal], arrows: [.z], rings: [.x, .y])
        }
        guard let key = gizmoKey, let fallback = gizmoDefaultCentre else { return nil }
        let centre = gizmoPivot?.key == key ? gizmoPivot!.point : fallback
        let world: [WorldAxis: SIMD3<Double>] = [.x: [1, 0, 0], .y: [0, 1, 0], .z: [0, 0, 1]]
        if key.hasPrefix("s:"), let plane = sketch?.plane {
            return MoveGizmo(centre: centre, basis: [.x: plane.xDir, .y: plane.yDir, .z: plane.normal], arrows: [.x, .y], rings: [.z])
        }
        return MoveGizmo(centre: centre, basis: world, arrows: WorldAxis.allCases, rings: WorldAxis.allCases)
    }

    func setGizmoPivot(_ p: SIMD3<Double>) {
        guard let key = gizmoKey else { return }
        if key == Self.sectionKey {
            // The cut's middle dragged onto a point: the plane goes through it.
            section?.origin = p
            return
        }
        gizmoPivot = (key, p)
    }

    /// Where the pivot may snap as it is dragged: the picked bodies' corners, edge middles and
    /// flat faces' middles (or the picked curves' ends and middles, or the sketch's).
    func gizmoPivotSnaps() -> [SIMD3<Double>] {
        var out: [SIMD3<Double>] = []
        if let c = gizmoDefaultCentre { out.append(c) }
        if sketchGizmoOn {
            for id in sketchSelection {
                guard let seg = activeCurves[id], let a = seg.first, let b = seg.last else { continue }
                out += [a, b, seg[seg.count / 2]]
            }
            return out
        }
        if let layer = rotateSketch, gizmoKey?.hasPrefix("k:") == true {
            let pts = layer.segments.map { SIMD3<Double>($0) }
            out += Swift.stride(from: 0, to: pts.count, by: 2).map { pts[$0] }
            return out
        }
        for name in gizmoBodies ?? (gizmoKey == Self.sectionKey ? meshes.map(\.name) : []) {
            guard let mesh = meshes.first(where: { $0.name == name }) else { continue }
            let pts = mesh.edgePoints
            let n = pts.count / 3
            func at(_ k: Int) -> SIMD3<Double> { SIMD3(Double(pts[k * 3]), Double(pts[k * 3 + 1]), Double(pts[k * 3 + 2])) }
            let starts = mesh.edgeStarts.map { min(max(Int($0), 0), n) } + [n]
            for e in 0..<max(starts.count - 1, 0) where starts[e] < starts[e + 1] {
                let first = starts[e], last = starts[e + 1] - 1
                let a = at(first), b = at(last)
                out.append(a)
                if last > first {
                    out.append(b)
                    // A straight edge's middle is between its ends; a curve's, its middle point.
                    out.append(last - first == 1 ? (a + b) / 2 : at((first + last) / 2))
                }
            }
            // Flat faces' middles: area-weighted, from the display triangles.
            let pos = mesh.positions, idx = mesh.indices
            func v(_ i: UInt32) -> SIMD3<Double> { let k = Int(i) * 3; return SIMD3(Double(pos[k]), Double(pos[k + 1]), Double(pos[k + 2])) }
            var sums: [UInt32: (SIMD3<Double>, Double)] = [:]
            for t in 0..<min(mesh.triangleFaces.count, idx.count / 3) {
                let a = v(idx[3 * t]), b = v(idx[3 * t + 1]), c = v(idx[3 * t + 2])
                let area = simd_length(simd_cross(b - a, c - a)) / 2
                let id = mesh.triangleFaces[t]
                let acc = sums[id] ?? (.zero, 0)
                sums[id] = (acc.0 + (a + b + c) / 3 * area, acc.1 + area)
            }
            let shapes = faceShapes(of: name)
            for (id, sum) in sums where sum.1 > 1e-9 && shapes[id]?.flat == true { out.append(sum.0 / sum.1) }
        }
        return out
    }

    /// The picked bodies, curves or sketch, for the pivot's drag on them.
    var gizmoMeshes: [BodyMesh] {
        let names = Set(gizmoBodies ?? (gizmoKey == Self.sectionKey ? meshes.map(\.name) : []))
        return meshes.filter { names.contains($0.name) }
    }

    /// The gizmo's axis as a world direction (world axes when there is none).
    func gizmoAxisVector(_ axis: WorldAxis) -> SIMD3<Double> {
        moveGizmo?.vector(axis) ?? SIMD3(axis.vector[0], axis.vector[1], axis.vector[2])
    }

    func openSketchMoveGizmo(copy: Bool) {
        sketchOp = nil
        sketchAttributesOpen = false
        gizmoField = nil
        moveCopy = copy
        sketchMoveGizmo = true
    }

    /// Listo: the manipulator goes, with the pick.
    func closeMoveGizmo() {
        if gizmoKey == Self.sectionKey {
            closeSectionEditing()
            return
        }
        sketchMoveGizmo = false
        gizmoDrag = nil
        gizmoField = nil
        gizmoEntry = nil
        if activeTool?.kind == .move { cancelTool() }
        if sketch != nil { sketchSelection = [] } else { selection = [] }
    }

    func beginGizmoDrag(_ axis: WorldAxis, ring: Bool) {
        gizmoDrag = GizmoDrag(axis: axis, ring: ring, value: 0)
        if ring { rotateDragAxis = axis }
    }

    /// The value in hand, as the finger goes: an outline shows where it goes.
    func updateGizmoDrag(_ value: Double, at point: CGPoint) {
        guard var d = gizmoDrag else { return }
        d.value = value
        gizmoDrag = d
        gizmoField = GizmoField(point: CGPoint(x: point.x + 40, y: point.y - 46), axis: d.axis, ring: d.ring, value: value, applied: false)
    }

    /// The finger left the manipulator: the move is applied as one step.
    func endGizmoDrag(apply: Bool) {
        let d = gizmoDrag
        gizmoDrag = nil
        rotateDragAxis = nil
        guard apply, let d, abs(d.value) > 1e-9 else { gizmoField = nil; return }
        applyGizmo(axis: d.axis, ring: d.ring, value: d.value, copy: moveCopy)
        if var f = gizmoField { f.applied = true; f.value = d.value; gizmoField = f }
    }

    /// The typed value: a new move along the axis, or what the last move becomes.
    func applyGizmoEntry(_ entry: GizmoEntry, value: Double) {
        if let done = entry.applied {
            let delta = value - done
            if abs(delta) > 1e-9 { applyGizmo(axis: entry.axis, ring: entry.ring, value: delta, copy: false) }
        } else if abs(value) > 1e-9 {
            applyGizmo(axis: entry.axis, ring: entry.ring, value: value, copy: moveCopy)
        }
        let point = gizmoField?.point ?? gizmoCentreScreen.map { CGPoint(x: $0.x + 60, y: $0.y - 60) } ?? CGPoint(x: 400, y: 400)
        gizmoField = GizmoField(point: point, axis: entry.axis, ring: entry.ring, value: value, applied: true)
    }

    /// Slides (millimetres) or turns (degrees) what is picked about the pivot, as one undo
    /// step; with a copy, the copy moves and becomes the pick. The pivot goes along.
    func applyGizmo(axis: WorldAxis, ring: Bool, value: Double, copy: Bool) {
        if gizmoKey == Self.sectionKey {
            applySectionGizmo(axis: axis, ring: ring, value: value)
            return
        }
        guard let g = moveGizmo else { return }
        let v = g.vector(axis)
        let pivotAfter = ring ? g.centre : g.centre + v * value
        let keepPivot = gizmoPivot != nil
        func settle() { if keepPivot { setGizmoPivot(pivotAfter) } }
        if sketchGizmoOn, let plane = sketch?.plane {
            var p: [String: Any] = ["entities": sketchSelection]
            if ring {
                let c = plane.local(g.centre)
                p["angle"] = value
                p["center"] = [c.x, c.y]
            } else {
                p["translate"] = axis == .x ? [value, 0] : [0, value]
            }
            if copy { p["copy"] = true }
            run("sketch.move", p) { reply in
                if copy, let created = (reply as? [String: Any])?["created"] as? [String: Any] {
                    let curves = created["curves"] as? [String] ?? []
                    let made = curves.isEmpty ? (created["points"] as? [String] ?? []) : curves
                    if !made.isEmpty { self.sketchSelection = made }
                }
                settle()
            }
            return
        }
        if let layer = rotateSketch, gizmoKey?.hasPrefix("k:") == true {
            // A sketch with only lines taken from a body (projected or offset) follows that
            // body: moving its plane leaves them where they are.
            guard !layer.curves.isEmpty else {
                message = "«\(layer.name)» solo tiene líneas tomadas de un cuerpo: siguen a ese cuerpo y no se mueven con el boceto. Mueve el cuerpo, o edita el boceto y dibuja sus líneas."
                gizmoField = nil
                return
            }
            let pl = layer.plane
            func moved(_ pl: SketchPlane) -> SketchPlane {
                if ring {
                    let q = simd_quatd(angle: value * .pi / 180, axis: v)
                    return SketchPlane(origin: g.centre + q.act(pl.origin - g.centre), xDir: simd_normalize(q.act(pl.xDir)),
                                       yDir: simd_normalize(q.act(pl.yDir)), standardName: nil)
                }
                return SketchPlane(origin: pl.origin + v * value, xDir: pl.xDir, yDir: pl.yDir, standardName: nil)
            }
            let kept = selection
            guard copy else {
                run("sketch.redefine", ["sketch": layer.id, "plane": moved(pl).commandValue, "flip": false]) { _ in
                    if self.selection.isEmpty { self.selection = kept }
                    settle()
                }
                return
            }
            // Copia: the sketch is duplicated (its curves come along), the duplicate is moved
            // and picked, all as one undo step.
            run("timeline.copy", ["features": [layer.id]], undoable: false)
            let t = v * value
            var params: [String: Any] = [:]
            if !ring { params["translate"] = [t.x, t.y, t.z] }
            run("timeline.paste", params, undoable: false, done: { reply in
                let pasted = ((reply as? [String: Any])?["pasted"] as? [[String: Any]])?.first
                guard let id = (pasted?["id"] as? NSNumber)?.uint64Value else {
                    self.message = "No se pudo copiar «\(layer.name)»."
                    return
                }
                let name = pasted?["name"] as? String ?? layer.name
                let pasteSteps = self.lastRunSteps
                @MainActor func pick() {
                    self.selection = [.sketch(id: id, name: name)]
                    settle()
                }
                guard ring else {
                    self.registerUndo(named: "timeline.paste", steps: pasteSteps)
                    pick()
                    return
                }
                self.run("sketch.redefine", ["sketch": id, "plane": moved(pl).commandValue, "flip": false], undoable: false, done: { _ in
                    self.registerUndo(named: "timeline.paste", steps: pasteSteps + self.lastRunSteps)
                    pick()
                }, failed: {
                    self.registerUndo(named: "timeline.paste", steps: pasteSteps)
                    pick()
                })
            }, failed: { self.gizmoField = nil })
            return
        }
        guard let bodies = gizmoBodies, !bodies.isEmpty else { return }
        var p: [String: Any] = ["bodies": bodies]
        if ring {
            p["translate"] = [0, 0, 0]
            p["angle"] = "\(value) deg"
            p["axis"] = [v.x, v.y, v.z]
            p["origin"] = [g.centre.x, g.centre.y, g.centre.z]
        } else {
            let t = v * value
            p["translate"] = [t.x, t.y, t.z]
        }
        if copy {
            p["copy"] = true
            // «Body3 (2)», «Body3 (3)»…: numbered from the original's name, not «Body3 (2) (2)».
            var taken = Set(meshes.map(\.name))
            p["body_names"] = bodies.map { name -> String in
                var base = name
                while let r = base.range(of: #" \(\d+\)$"#, options: .regularExpression) { base.removeSubrange(r) }
                var n = 2
                while taken.contains("\(base) (\(n))") { n += 1 }
                taken.insert("\(base) (\(n))")
                return "\(base) (\(n))"
            }
        }
        let kept = selection
        run("solid.move", p) { reply in
            if copy, let made = (reply as? [String: Any])?["created_bodies"] as? [String], !made.isEmpty {
                self.selection = made.map { .body(name: $0) }
            } else if self.selection.isEmpty {
                self.selection = kept
            }
            settle()
        }
    }

    /// While the manipulator is dragged: a sketch's curves (or the picked ones) where they go.
    var gizmoPreviewSegments: [SIMD3<Float>] {
        guard let d = gizmoDrag, abs(d.value) > 1e-9, let g = moveGizmo, gizmoKey != Self.sectionKey else { return [] }
        var pts: [SIMD3<Double>] = []
        if sketchGizmoOn {
            pts = sketchSelection.flatMap { activeCurves[$0] ?? [] }
        } else if let layer = rotateSketch, gizmoKey?.hasPrefix("k:") == true {
            pts = layer.segments.map { SIMD3<Double>($0) }
        } else {
            // The bodies' edges, as an outline of where they go.
            for mesh in gizmoMeshes {
                let e = mesh.edgePoints
                let n = e.count / 3
                func at(_ k: Int) -> SIMD3<Double> { SIMD3(Double(e[k * 3]), Double(e[k * 3 + 1]), Double(e[k * 3 + 2])) }
                let starts = mesh.edgeStarts.map { min(max(Int($0), 0), n) } + [n]
                for i in 0..<max(starts.count - 1, 0) where starts[i] + 1 < starts[i + 1] {
                    for k in starts[i]..<(starts[i + 1] - 1) { pts += [at(k), at(k + 1)] }
                }
            }
        }
        let v = g.vector(d.axis)
        if d.ring {
            let q = simd_quatd(angle: d.value * .pi / 180, axis: v)
            return pts.map { SIMD3<Float>(g.centre + q.act($0 - g.centre)) }
        }
        return pts.map { SIMD3<Float>($0 + v * d.value) }
    }

    /// Girar's angle from a drag on a ring: in 15° steps (a slow, careful drag past a step
    /// still lands on it), wrapped to ±180.
    func setRotation(_ degrees: Double) {
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        let step = (d / 15).rounded() * 15
        activeTool?.rotation = abs(d - step) < 4 ? step : d.rounded()
    }

    /// The ring in hand while one is dragged (nil otherwise).
    @Published var rotateDragAxis: WorldAxis?
    /// Where the angle bubble sits on screen while a ring is dragged, and after, until the next.
    @Published var rotateBubblePoint: CGPoint?
    /// The axis whose angle is being typed in (the alert is shown while set).
    @Published var rotateEntryAxis: WorldAxis?

    /// The axis the rings' spokes and arrows go about: Girar's, or a circular pattern's.
    var rotateHandleAxis: WorldAxis {
        if moveGizmo != nil { return gizmoDrag?.axis ?? .z }
        return activeTool?.kind == .patternCircular ? (activeTool?.patternAxis ?? .z) : (activeTool?.rotationAxis ?? .z)
    }

    /// A circular pattern's angle from a drag on a ring: its size (15° steps, 1° to 360°) and,
    /// by the way it went, the sense of the turn.
    func setPatternSweep(_ degrees: Double) {
        guard var tool = activeTool, tool.kind == .patternCircular, abs(degrees) >= 1 else { return }
        let d = min(abs(degrees), 360)
        let step = (d / 15).rounded() * 15
        var sweep = max(1, abs(d - step) < 4 ? step : d.rounded())
        // Total: the drag is the span of all the copies. Espaciado: it is the turn between two
        // copies, kept short of the last copy landing back on the original.
        if tool.patternAngleMode == .spacing {
            let most = (360 / Double(max(tool.count, 1))).nextDown.rounded(.down)
            sweep = min(sweep, max(1, most))
        }
        tool.angle = sweep
        tool.patternReversed = degrees < 0
        activeTool = tool
    }

    /// Total ↔ Espaciado for a circular pattern, keeping the copies where they are: Total is
    /// the span of all of them (360° shares the turn among all), Espaciado the turn between two.
    func setPatternAngleMode(_ mode: PatternMeasureMode) {
        guard var tool = activeTool, tool.patternAngleMode != mode else { return }
        let gaps = Double(max(tool.count, 1))
        if mode == .spacing {
            let full = abs(tool.angle - 360) < 1e-6
            tool.angle = full ? 360 / (gaps + 1) : tool.angle / gaps
        } else {
            tool.angle = min(tool.angle * gaps, 360)
        }
        tool.angle = (tool.angle * 100).rounded() / 100
        tool.patternAngleMode = mode
        activeTool = tool
    }

    /// Total ↔ Espaciado for a linear pattern, keeping the copies where they are: Total runs
    /// from the original to the last copy, Espaciado is the gap between two.
    func setPatternDistanceMode(_ mode: PatternMeasureMode) {
        guard var tool = activeTool, tool.patternDistanceMode != mode else { return }
        let gaps = Double(max(tool.count, 1))
        tool.spacing = ((mode == .spacing ? tool.spacing / gaps : tool.spacing * gaps) * 100).rounded() / 100
        tool.patternDistanceMode = mode
        activeTool = tool
    }

    func beginRingDrag(_ axis: WorldAxis) {
        if activeTool?.kind == .patternCircular {
            activeTool?.patternAxis = axis
            rotateDragAxis = axis
            return
        }
        guard activeTool?.kind == .rotate else { return }
        activeTool?.rotationAxis = axis
        activeTool?.rotation = 0
        rotateDragAxis = axis
    }

    /// The finger left the ring: the turn so far is applied as one undo step (a tap applies nothing).
    func endRingDrag(apply: Bool) {
        let axis = rotateDragAxis
        rotateDragAxis = nil
        // A pattern's rings only set its values; Aceptar makes it.
        if activeTool?.kind == .patternCircular { return }
        guard apply, let axis, let angle = activeTool?.rotation, angle != 0 else {
            activeTool?.rotation = 0
            return
        }
        applyRotation(axis: axis, degrees: angle)
    }

    /// Turns the picked bodies or sketch by `degrees` about `axis` through their centre, as one
    /// undo step, and keeps Girar open on the same pick for the next turn.
    func applyRotation(axis: WorldAxis, degrees: Double) {
        guard var tool = activeTool, tool.kind == .rotate, degrees != 0 else { return }
        tool.rotationAxis = axis
        tool.rotation = degrees
        activeTool = tool
        switch tool.command(selection: selection, target: extrudeTarget, bodies: selectedBodies, centre: bodiesCentre,
                     onlyBody: meshes.count == 1 ? meshes.first?.name : nil) {
        case .failure(let problem):
            toolProblem = problem.message
            activeTool?.rotation = 0
        case .success(let (command, params)):
            let kept = selection
            run(command, params) { _ in
                self.activeTool?.rotation = 0
                // The same bodies or sketch stay picked, so the rings stay on them.
                if self.selection.isEmpty { self.selection = kept }
            }
        }
    }

    /// The value the arrow stands for: the open tool's, or 0 while it only waits to be dragged.
    var handleValue: Double? {
        if let tool = activeTool { return tool.draggedValue }
        return toolHandle == nil ? nil : 0
    }

    /// Picked regions, a sketch with closed shapes, or faces: what the arrow can extrude.
    var selectionIsExtrudable: Bool {
        guard let first = selection.first else { return false }
        switch first {
        case .profile, .face: return true
        case .sketch(let id, _): return sketchLayers.first { $0.id == id }.map { $0.profiles > 0 } ?? false
        default: return false
        }
    }

    /// The arrow was grabbed with no tool open: open Extrude, starting from nothing.
    func armExtrude() {
        guard activeTool == nil else { return }
        open(.extrude)
        activeTool?.distance = 0.01
    }

    /// The first drag (or tap) of a waiting arrow opens its tool: Redondear on picked edges
    /// (the drag's direction then picks Redondear or Chaflán), Extruir otherwise.
    func armHandleTool() {
        guard activeTool == nil else { return }
        if edgeHandle != nil { open(.fillet) } else { armExtrude() }
    }

    // MARK: Edge arrow (Shapr3D): drag in for a fillet, out for a chamfer

    /// Whether the open tool rounds or chamfers edges.
    var edgeToolOpen: Bool { activeTool?.kind == .fillet || activeTool?.kind == .chamfer }

    /// Where the edge arrow sits: the middle of the first picked edge, pointing out of the body
    /// between its two faces.
    var edgeHandle: (origin: SIMD3<Double>, direction: SIMD3<Double>)? {
        guard sketch == nil, !selection.isEmpty, selection.allSatisfy(\.isEdge),
              case .edge(let body, let p)? = selection.first,
              let mesh = meshes.first(where: { $0.name == body }) else { return nil }
        let key = "\(body)|\(p)|\(mesh.positions.count)|\(mesh.edgePoints.count)|\(meshVersion)"
        if let cached = edgeHandleCache, cached.key == key { return cached.value }
        let frame = Self.edgeFrame(mesh: mesh, near: p)
        let value = frame.map { ($0.origin, $0.direction) }
        edgeHandleCache = (key, value)
        return value
    }

    /// The largest fillet radius or chamfer size the picked edges can take: the narrowest of
    /// the faces beside them, measured across the edge. The engine builds nonsense past it for
    /// a fillet (it cuts through the body), so the app stops there itself.
    var edgeValueLimit: Double? {
        var limit: Double?
        for case .edge(let body, let p) in selection {
            guard let mesh = meshes.first(where: { $0.name == body }) else { continue }
            let key = "\(body)|\(p)|\(mesh.positions.count)|\(mesh.edgePoints.count)|\(meshVersion)"
            let l: Double?
            if let cached = edgeLimitCache[key] { l = cached } else {
                l = Self.edgeFrame(mesh: mesh, near: p)?.limit
                edgeLimitCache[key] = l
            }
            if let l { limit = min(limit ?? l, l) }
        }
        return limit
    }

    /// Why the open fillet or chamfer cannot be built as it stands, or nil.
    var edgeValueProblem: String? {
        guard let tool = activeTool, tool.kind == .fillet || tool.kind == .chamfer, let limit = edgeValueLimit else { return nil }
        let value = tool.kind == .fillet ? tool.radius : tool.distance
        guard value >= limit - 1e-6 else { return nil }
        let what = tool.kind == .fillet ? "Ese radio" : "Esa distancia"
        return "\(what) no cabe en la arista (tiene que ser menor que \(limit.formatted(.number.precision(.fractionLength(0...2)))) mm)."
    }

    /// The middle of the mesh edge through `p`, and the outward direction halfway between the
    /// faces that meet there (the sum of their normals).
    static func edgeFrame(mesh: BodyMesh, near p: SIMD3<Double>) -> (origin: SIMD3<Double>, direction: SIMD3<Double>, limit: Double?)? {
        let pts = mesh.edgePoints
        let n = pts.count / 3
        func pt(_ i: Int) -> SIMD3<Double> {
            let j = min(max(i, 0), max(n - 1, 0)) * 3
            guard j + 2 < pts.count else { return .zero }
            return SIMD3(Double(pts[j]), Double(pts[j + 1]), Double(pts[j + 2]))
        }
        func segDist(_ q: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            let ab = b - a
            let t = min(max(simd_dot(q - a, ab) / max(simd_length_squared(ab), 1e-18), 0), 1)
            return simd_distance(q, a + t * ab)
        }
        // Clamp the FFI's offsets: a malformed mesh must not index past the edge buffer.
        let starts = mesh.edgeStarts.map { min(max(Int($0), 0), n) } + [n]
        var best: (d: Double, e: Int)?
        for e in 0..<max(starts.count - 1, 0) {
            let a = starts[e], b = starts[e + 1]
            guard b - a >= 2 else { continue }
            var k = a
            while k + 1 < b {
                let d = segDist(p, pt(k), pt(k + 1))
                if d < (best?.d ?? .infinity) { best = (d, e) }
                k += 1
            }
        }
        guard let best else { return nil }
        // The middle of the edge by length, and its direction there.
        let a = starts[best.e], b = starts[best.e + 1]
        guard a >= 0, b <= n, a * 3 + 2 < pts.count else { return nil }
        var total = 0.0
        for k in a..<(b - 1) { total += simd_distance(pt(k), pt(k + 1)) }
        var mid = pt(a), tangent = SIMD3<Double>(1, 0, 0), walked = 0.0
        for k in a..<(b - 1) {
            let l = simd_distance(pt(k), pt(k + 1))
            if walked + l >= total / 2 || k == b - 2 {
                let t = l > 0 ? (total / 2 - walked) / l : 0
                mid = pt(k) + min(max(t, 0), 1) * (pt(k + 1) - pt(k))
                if l > 0 { tangent = (pt(k + 1) - pt(k)) / l }
                break
            }
            walked += l
        }
        // The triangles with a side along the edge there belong to its two faces.
        let pos = mesh.positions, idx = mesh.indices
        func v(_ i: UInt32) -> SIMD3<Double> {
            let j = Int(i) * 3
            guard j >= 0, j + 2 < pos.count else { return .zero }
            return SIMD3(Double(pos[j]), Double(pos[j + 1]), Double(pos[j + 2]))
        }
        let tol = max(total * 1e-4, 1e-3)
        var normals: [SIMD3<Double>] = []
        // Each face beside the edge, with the way across it, away from the edge.
        var across: [UInt32: SIMD3<Double>] = [:]
        var i = 0
        while i + 2 < idx.count {
            let t0 = v(idx[i]), t1 = v(idx[i + 1]), t2 = v(idx[i + 2])
            let tri = i / 3
            i += 3
            guard segDist(mid, t0, t1) < tol || segDist(mid, t1, t2) < tol || segDist(mid, t2, t0) < tol else { continue }
            let c = simd_cross(t1 - t0, t2 - t0)
            guard simd_length(c) > 1e-12 else { continue }
            var n = simd_normalize(c)
            n -= simd_dot(n, tangent) * tangent
            guard simd_length(n) > 1e-6 else { continue }
            n = simd_normalize(n)
            if !normals.contains(where: { simd_dot($0, n) > 0.999 }) { normals.append(n) }
            if tri < mesh.triangleFaces.count {
                var d = simd_normalize(simd_cross(n, tangent))
                if simd_dot((t0 + t1 + t2) / 3 - mid, d) < 0 { d = -d }
                across[mesh.triangleFaces[tri]] = across[mesh.triangleFaces[tri]] ?? d
            }
        }
        guard !normals.isEmpty else { return nil }
        let sum = normals.reduce(SIMD3<Double>.zero, +)
        let dir = simd_length(sum) > 1e-6 ? simd_normalize(sum) : normals[0]
        // How far each of those faces reaches across from the edge; the narrowest wins.
        var reach: [UInt32: Double] = [:]
        if !across.isEmpty {
            var j = 0
            while j + 2 < idx.count {
                let tri = j / 3
                if tri < mesh.triangleFaces.count, let d = across[mesh.triangleFaces[tri]] {
                    let f = mesh.triangleFaces[tri]
                    for k in 0..<3 { reach[f] = max(reach[f] ?? 0, simd_dot(v(idx[j + k]) - mid, d)) }
                }
                j += 3
            }
        }
        let limit = reach.values.filter { $0 > 1e-6 }.min()
        return (mid, dir, limit)
    }

    /// The arrow let go (or a value typed): from now on a value the engine refuses goes back to
    /// the last one it took.
    func settleEdgeValue() {
        restoreEdgeValueOnFailure = true
        // A value past the limit was refused before the finger lifted: go back now.
        if edgeValueProblem != nil { schedulePreview() }
    }
    func beginEdgeDrag() { restoreEdgeValueOnFailure = false }

    func setSuppressed(_ item: TimelineItem, _ suppressed: Bool) {
        run("timeline.suppress", ["feature": item.id, "suppressed": suppressed])
    }

    func delete(_ item: TimelineItem) {
        if featureEdit?.id == item.id { featureEdit = nil }
        run("timeline.delete", ["feature": item.id])
    }

    // MARK: - Folders of the history

    /// A folder id as the timeline commands take it: a number, or the text of a newer id.
    private static func groupID(_ id: String) -> Any { UInt64(id).map { $0 as Any } ?? id }

    /// Every feature of a folder, its nested folders' too.
    func features(in group: TimelineGroupItem) -> [UInt64] {
        var out = group.features
        for child in timelineGroups where child.parent == group.id { out += features(in: child) }
        return out
    }

    /// The folders a feature row belongs to, outermost first.
    func groupOf(_ feature: UInt64) -> TimelineGroupItem? {
        for g in timelineGroups where g.parent == nil {
            if features(in: g).contains(feature) { return g }
        }
        return nil
    }

    /// Makes a folder of the picked operations (they must follow one another).
    func groupFeatures(_ ids: [UInt64], name: String) {
        let ordered = timeline.map(\.id).filter { ids.contains($0) }
        guard !ordered.isEmpty else { return }
        var params: [String: Any] = ["features": ordered]
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { params["name"] = trimmed }
        let positions = ordered.compactMap { id in timeline.firstIndex { $0.id == id } }
        if let lo = positions.min(), let hi = positions.max(), hi - lo + 1 != positions.count {
            message = "Un grupo junta operaciones seguidas del historial: elige las que van una tras otra."
            return
        }
        run("timeline.group", params)
    }

    func renameGroup(_ group: TimelineGroupItem, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != group.name else { return }
        run("timeline.rename_group", ["group": Self.groupID(group.id), "name": trimmed])
    }

    /// Takes the folder away; its operations stay in the history.
    func ungroup(_ group: TimelineGroupItem) {
        run("timeline.ungroup", ["group": Self.groupID(group.id)])
    }

    /// Suppresses (or brings back) every operation of the folder, in one step.
    func setGroupSuppressed(_ group: TimelineGroupItem, _ suppressed: Bool) {
        run("timeline.suppress", ["groups": [Self.groupID(group.id)], "suppressed": suppressed])
    }

    func groupSuppressed(_ group: TimelineGroupItem) -> Bool {
        let ids = Set(features(in: group))
        let items = timeline.filter { ids.contains($0.id) }
        return !items.isEmpty && items.allSatisfy(\.suppressed)
    }

    // MARK: - Imágenes de referencia

    /// The design's reference images (canvases), as the engine places them.
    @Published private(set) var canvases: [CanvasItem] = []
    /// The reference-image panel, on the one being adjusted (nil: the list).
    @Published var canvasPanel = false
    @Published var canvasEditing: String?
    /// A picked picture waiting for the plane it goes on.
    @Published var imageAwaitingPlane: URL?
    @Published var imageImportOpen = false
    @Published var photoPickerOpen = false

    static let imageExtensions = ["png", "jpg", "jpeg", "heic", "heif"]

    var editedCanvas: CanvasItem? { canvases.first { $0.id == canvasEditing } }

    /// A photo or picture to draw over: on the sketch being edited, on the picked face, else
    /// on the plane asked for. HEIC (the camera's) is turned into JPEG, which the engine reads.
    func importImage(_ file: URL) {
        var local = file
        if !["png", "jpg", "jpeg"].contains(file.pathExtension.lowercased()) {
            guard let image = UIImage(contentsOfFile: file.path), let jpeg = image.jpegData(compressionQuality: 0.9) else {
                message = "No se pudo leer la imagen «\(file.lastPathComponent)»."
                return
            }
            local = file.deletingPathExtension().appendingPathExtension("jpg")
            do { try jpeg.write(to: local, options: .atomic) } catch {
                message = "No se pudo preparar la imagen: \(error.localizedDescription)"
                return
            }
        }
        if let plane = sketch?.plane {
            placeImage(local, plane: plane.commandValue, whereText: "en el plano del boceto")
        } else if case .face(_, _, let point, let normal)? = selection.first(where: { $0.isFace }) {
            placeImage(local, plane: ["face": [point.x, point.y, point.z]] as [String: Any], whereText: "sobre la cara seleccionada",
                       fallback: SketchPlane.onFace(point: point, normal: normal).commandValue)
        } else {
            imageAwaitingPlane = local
        }
    }

    /// A photo from the library: its data written to a file (HEIC turned to JPEG by importImage).
    func importPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            message = "No se pudo leer la foto."
            return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Importar/\(UUID().uuidString)", isDirectory: true)
        let kind = item.supportedContentTypes.first { $0.conforms(to: .png) } != nil ? "png"
            : item.supportedContentTypes.first { $0.conforms(to: .jpeg) } != nil ? "jpg" : "heic"
        let file = dir.appendingPathComponent("Foto.\(kind)")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file)
        } catch {
            message = "No se pudo guardar la foto: \(error.localizedDescription)"
            return
        }
        importImage(file)
    }

    /// The picked picture, on a standard plane (planta XY, alzado XZ, perfil YZ).
    func placeAwaitingImage(on plane: String) {
        guard let file = imageAwaitingPlane else { return }
        imageAwaitingPlane = nil
        let names = ["XY": "en planta (XY)", "XZ": "en alzado (XZ)", "YZ": "de perfil (YZ)"]
        placeImage(file, plane: plane, whereText: names[plane] ?? "en \(plane)")
    }

    func cancelAwaitingImage() {
        if let file = imageAwaitingPlane { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        imageAwaitingPlane = nil
    }

    private func placeImage(_ file: URL, plane: Any, whereText: String, fallback: Any? = nil) {
        // As wide as the model is, so the picture and the part can be lined up; 100 mm without one.
        var width = 100.0
        if let (lo, hi) = modelBounds {
            let size = hi - lo
            width = max(20, (max(size.x, max(size.y, size.z)) * 1.2).rounded())
        }
        let name = file.deletingPathExtension().lastPathComponent
        let params: [String: Any] = ["path": file.path, "plane": plane, "width": width, "opacity": 0.5, "name": name]
        let cleanup = { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        run("canvas.insert", params, undoable: true) { reply in
            cleanup()
            let root = reply as? [String: Any]
            if let id = root?["canvas"] { self.canvasEditing = "\(id)" }
            self.canvasPanel = true
            self.message = "Imagen «\(name)» \(whereText), al \(Int(0.5 * 100)) % de opacidad. Ajusta su tamaño, giro y opacidad en el panel."
        } failed: {
            if let fallback {
                var again = params
                again["plane"] = fallback
                self.run("canvas.insert", again, undoable: true) { reply in
                    cleanup()
                    if let id = (reply as? [String: Any])?["canvas"] { self.canvasEditing = "\(id)" }
                    self.canvasPanel = true
                    self.message = "Imagen «\(name)» \(whereText)."
                } failed: { cleanup() }
            } else {
                cleanup()
            }
        }
    }

    /// One change to a reference image (centre, width, angle, opacity, visible, locked, name):
    /// one undo step.
    func editCanvas(_ id: String, _ set: [String: Any]) {
        var p = set
        p["canvas"] = id
        run("canvas.edit", p, undoable: true)
    }

    /// Calibrar: the picture's width set so that it is `width` mm across, keeping its centre.
    func setCanvasWidth(_ id: String, _ width: Double) {
        guard width > 0.01 else { return }
        editCanvas(id, ["width": width])
    }

    func deleteCanvas(_ id: String) {
        canvasEditing = nil
        run("canvas.delete", ["canvas": id], undoable: true) { _ in
            if self.canvases.isEmpty { self.canvasPanel = false }
        }
    }

    /// The picture's bytes, read on the engine's queue, for the viewport's texture.
    func canvasImage(_ id: String, done: @escaping @MainActor (Data?) -> Void) {
        let box = self.box
        worker.async {
            let data = try? box.engine.canvasImage(id: id)
            Task { @MainActor in done(data) }
        }
    }

    func openCanvasPanel() {
        guard !canvases.isEmpty else {
            message = "Este diseño no tiene imágenes de referencia: inserta una con «Imagen de referencia»."
            return
        }
        if canvasEditing == nil || editedCanvas == nil { canvasEditing = canvases.count == 1 ? canvases[0].id : nil }
        canvasPanel = true
    }

    // MARK: - Planos 2D

    /// A drawing of the design, as the list shows it.
    struct DrawingSummary: Identifiable, Equatable {
        let id: String
        var name: String
        var sheets: Int
    }

    /// Something drawn on the sheet, with where it sits in paper millimetres.
    struct SheetObject: Equatable {
        let id: String
        let kind: String
        let rect: CGRect
    }

    enum DrawingPaper: String, CaseIterable, Identifiable {
        case a4 = "A4", a3 = "A3", letter = "Carta"
        var id: String { rawValue }
        var size: [String: Any] {
            switch self {
            case .a4: ["standard": "a4"]
            case .a3: ["standard": "a3"]
            case .letter: ["custom": ["sides_mm": [279.4, 215.9]]]
            }
        }
        var template: String { self == .a3 ? "iso-a3-part" : "iso-a4-part" }
    }

    enum DrawingMode: String, CaseIterable, Identifiable {
        case select = "Elegir", move = "Mover vistas", dimension = "Cota", angle = "Ángulo"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .select: "hand.point.up.left"
            case .move: "arrow.up.and.down.and.arrow.left.and.right"
            case .dimension: "ruler"
            case .angle: "angle"
            }
        }
    }

    enum RoundDimension: String, CaseIterable, Identifiable {
        case auto = "Automática", radius = "Radio", diameter = "Diámetro"
        var id: String { rawValue }
    }

    /// The title block cells the app lets one type, with their names in Spanish.
    static let titleCells: [(name: String, label: String)] = [
        ("title", "Título"), ("identification_number", "Número de plano"), ("created_by", "Dibujado por"),
        ("approved_by", "Aprobado por"), ("date_of_issue", "Fecha"), ("material", "Material"),
        ("finish", "Acabado"), ("legal_owner", "Propietario"), ("revision", "Revisión"),
    ]

    @Published var drawings: [DrawingSummary] = []
    @Published var showDrawings = false
    /// The drawing open on its own screen.
    @Published var openDrawing: DrawingSummary?
    @Published private(set) var drawingSheet: String?
    @Published private(set) var drawingSheetSize = CGSize(width: 297, height: 210)
    @Published private(set) var drawingPDF: Data?
    @Published private(set) var drawingObjects: [SheetObject] = []
    @Published private(set) var drawingCells: [String: String] = [:]
    /// The sheet's base view (the others are projected from it and follow its style).
    @Published private(set) var drawingBaseView: String?
    /// Hidden edges drawn dashed in the views.
    @Published private(set) var drawingHidden = false
    @Published var drawingMode: DrawingMode = .select
    @Published var roundDimension: RoundDimension = .auto
    /// What a tap in Elegir picked: a view, a dimension…
    @Published var drawingPicked: SheetObject?
    /// Ángulo: the first edge tapped, waiting for the second.
    @Published private(set) var angleFirst: [String: Any]?
    @Published private(set) var drawingBusy = false
    private var drawingTapTask: Task<Void, Never>?
    /// A file from the drawing screen for the share sheet (its own: the editor below has one).
    @Published var drawingShare: ShareItem?
    /// Engine steps of each change made on the drawing screen, for its own Deshacer.
    @Published private(set) var drawingUndo: [Int] = []

    struct DrawingFailure: Error { let text: String }

    /// One engine command on the worker. Drawing commands go straight to the engine: the model
    /// isn't refreshed while a drawing is open (its commands wait for drawing.close).
    func engineCall(_ command: String, _ params: [String: Any] = [:]) async throws -> (reply: [String: Any], steps: Int) {
        let json = try EngineJSON.encode(params)
        let box = self.box
        return try await withCheckedThrowingContinuation { cont in
            worker.async {
                let depth = box.engine.undoDepth()
                do {
                    let text = try box.engine.execute(command: command, paramsJson: json)
                    let steps = Int(box.engine.undoDepth() - depth)
                    let reply = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
                    cont.resume(returning: (reply, max(steps, 0)))
                } catch {
                    cont.resume(throwing: DrawingFailure(text: Self.describe(error)))
                }
            }
        }
    }

    func loadDrawings() {
        Task {
            guard let r = try? await engineCall("drawing.list") else { return }
            drawings = (r.reply["drawings"] as? [[String: Any]] ?? []).compactMap { d in
                guard let id = d["id"] as? String else { return nil }
                return DrawingSummary(id: id, name: d["name"] as? String ?? "Plano", sheets: (d["sheets"] as? NSNumber)?.intValue ?? 1)
            }
        }
    }

    /// Nuevo plano: the front, top, right and isometric views fitted on the paper, with the
    /// title block, then opened.
    func createDrawing(_ paper: DrawingPaper, portrait: Bool = false) {
        guard !meshes.isEmpty else {
            message = "Primero haz un cuerpo: el plano dibuja las vistas del modelo."
            return
        }
        if measuring { stopMeasure() }
        cancelTool()
        Task {
            do {
                drawingBusy = true
                defer { drawingBusy = false }
                let name = "Plano \(drawings.count + 1)"
                let made = try await engineCall("drawing.create", ["name": name, "template": paper.template, "standard_views": true, "reply": "short"])
                guard let id = made.reply["id"] as? String else { return }
                let sheet = ((made.reply["sheets"] as? [[String: Any]])?.first?["id"] as? String)
                if let sheet, paper == .letter || portrait {
                    var p: [String: Any] = ["sheet": sheet, "orientation": portrait ? "portrait" : "landscape"]
                    if paper == .letter { p["size"] = paper.size }
                    _ = try await engineCall("drawing.sheet.set", p)
                }
                // Hidden edges dashed, as a workshop drawing has them.
                let ins = try await engineCall("drawing.inspect").reply
                let sheetInfo = (ins["sheets"] as? [[String: Any]])?.first
                let views = sheetInfo?["views"] as? [[String: Any]] ?? []
                if let base = views.first(where: { $0["kind"] as? String == "base" })?["id"] as? String {
                    _ = try? await engineCall("drawing.view.edit", ["view": base, "set": ["visual_style": "visible_hidden"]])
                }
                await composeTitleCells()
                drawingUndo = []
                drawingMode = .select
                openDrawing = DrawingSummary(id: id, name: name, sheets: 1)
                showDrawings = false
                await reloadDrawing()
                loadDrawings()
            } catch {
                message = (error as? DrawingFailure)?.text ?? "No se pudo crear el plano."
            }
        }
    }

    func openDrawing(_ d: DrawingSummary) {
        if measuring { stopMeasure() }
        cancelTool()
        Task {
            do {
                _ = try await engineCall("drawing.open", ["drawing": d.id, "reply": "short"])
                await composeTitleCells()
                drawingUndo = []
                drawingMode = .select
                openDrawing = d
                showDrawings = false
                await reloadDrawing()
            } catch {
                message = (error as? DrawingFailure)?.text ?? "No se pudo abrir el plano."
            }
        }
    }

    /// Listo: back to the model, which takes commands again.
    func closeDrawing() {
        Task {
            _ = try? await engineCall("drawing.close")
            openDrawing = nil
            drawingPDF = nil
            drawingPicked = nil
            angleFirst = nil
            drawingUndo = []
            loadDrawings()
            refresh()
        }
    }

    func deleteDrawing(_ d: DrawingSummary) {
        Task {
            do {
                _ = try await engineCall("drawing.delete", ["drawing": d.id])
                loadDrawings()
            } catch {
                message = (error as? DrawingFailure)?.text ?? "No se pudo eliminar el plano."
            }
        }
    }

    /// The open drawing's sheet again: its size, title block, where each thing sits, and the
    /// page itself, drawn from the model as it is now.
    func reloadDrawing() async {
        do {
            let ins = try await engineCall("drawing.inspect").reply
            guard let sheet = (ins["sheets"] as? [[String: Any]])?.first, let sid = sheet["id"] as? String else { return }
            if let name = ins["name"] as? String, var d = openDrawing { d.name = name; openDrawing = d }
            drawingSheet = sid
            if let s = sheet["size_mm"] as? [Double], s.count == 2 { drawingSheetSize = CGSize(width: s[0], height: s[1]) }
            var cells: [String: String] = [:]
            for c in sheet["title_block_cells"] as? [[String: Any]] ?? [] {
                if let n = c["name"] as? String { cells[n] = c["text"] as? String ?? "" }
            }
            drawingCells = cells
            let views = sheet["views"] as? [[String: Any]] ?? []
            drawingBaseView = views.first(where: { $0["kind"] as? String == "base" })?["id"] as? String
            if let base = drawingBaseView,
               let seen = try? await engineCall("drawing.view.inspect", ["view": base]).reply,
               let style = (seen["settings"] as? [String: Any])?["visual_style"] as? [String: Any] {
                drawingHidden = (style["value"] as? String)?.contains("hidden") ?? false
            }
            let scene = try await engineCall("drawing.scene", ["sheet": sid]).reply
            drawingObjects = (scene["objects"] as? [[String: Any]] ?? []).compactMap { o in
                guard let id = o["object"] as? String, let kind = o["kind"] as? String, kind != "drawing_border",
                      let b = o["bounds_mm"] as? [String: Any], let lo = b["min"] as? [Double], let hi = b["max"] as? [Double],
                      lo.count == 2, hi.count == 2 else { return nil }
                return SheetObject(id: id, kind: kind, rect: CGRect(x: lo[0], y: lo[1], width: hi[0] - lo[0], height: hi[1] - lo[1]))
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("craftpad-plano.pdf")
            _ = try await engineCall("drawing.export", ["sheet": sid, "format": "pdf", "path": url.path, "stamp": false])
            drawingPDF = try? Data(contentsOf: url)
            if let picked = drawingPicked { drawingPicked = drawingObjects.first { $0.id == picked.id } }
        } catch {
            message = (error as? DrawingFailure)?.text ?? "No se pudo dibujar el plano."
        }
    }

    /// A change to the drawing, one Deshacer step, then the sheet again.
    @discardableResult
    private func drawingChange(_ command: String, _ params: [String: Any]) async -> [String: Any]? {
        do {
            let r = try await engineCall(command, params)
            if r.steps > 0 { drawingUndo.append(r.steps) }
            await reloadDrawing()
            return r.reply
        } catch {
            message = (error as? DrawingFailure)?.text ?? "No se pudo cambiar el plano."
            return nil
        }
    }

    func undoDrawing() {
        guard let steps = drawingUndo.popLast() else { return }
        let box = self.box
        Task {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                worker.async {
                    for _ in 0..<steps { try? box.engine.undo() }
                    cont.resume()
                }
            }
            drawingPicked = nil
            await reloadDrawing()
        }
    }

    func setDrawingPaper(_ paper: DrawingPaper, portrait: Bool) {
        guard let sheet = drawingSheet else { return }
        Task {
            let r = await drawingChange("drawing.sheet.set", ["sheet": sheet, "size": paper.size, "orientation": portrait ? "portrait" : "landscape"])
            if let out = r?["outside"] as? [Any], !out.isEmpty {
                message = "Alguna vista queda fuera de la hoja o sobre el cajetín: muévela con «Mover vistas»."
            }
        }
    }

    /// The title block: each typed cell shown over its value; empty gives the value back.
    func setTitleCells(_ values: [String: String]) {
        guard let sheet = drawingSheet else { return }
        var overrides: [String: Any] = [:]
        for (k, v) in values {
            let t = v.trimmingCharacters(in: .whitespaces)
            overrides[k] = t.isEmpty ? NSNull() : t
        }
        Task { await drawingChange("drawing.sheet.set", ["sheet": sheet, "title_block_overrides": overrides]) }
    }

    func renameDrawing(_ name: String) {
        let t = name.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        Task { await drawingChange("drawing.set", ["name": t]) }
    }

    func moveDrawingView(_ id: String, to centre: CGPoint) {
        Task {
            let r = await drawingChange("drawing.view.move", ["view": id, "to_mm": [Double(centre.x), Double(centre.y)]])
            if let out = r?["outside"] as? [Any], !out.isEmpty { message = "La vista queda fuera de la hoja o sobre el cajetín." }
        }
    }

    /// A tap on the sheet, in paper millimetres, as the mode says: pick, or dimension what is there.
    func drawingTap(at p: CGPoint, band: Double) {
        guard let sheet = drawingSheet else { return }
        let point = [Double(p.x), Double(p.y)]
        // Taps made while the sheet is redrawn wait their turn instead of being lost.
        let previous = drawingTapTask
        drawingTapTask = Task {
            await previous?.value
            drawingBusy = true
            defer { drawingBusy = false }
            switch drawingMode {
            case .select, .move:
                let hit = try? await engineCall("drawing.scene.hit", ["sheet": sheet, "point_mm": point, "band_mm": band]).reply
                if let h = hit?["hit"] as? [String: Any], let id = h["object"] as? String {
                    drawingPicked = drawingObjects.first { $0.id == id }
                } else {
                    drawingPicked = nil
                }
            case .dimension, .angle:
                guard let r = try? await engineCall("drawing.scene.line", ["sheet": sheet, "point_mm": point, "band_mm": band]).reply,
                      let line = r["line"] as? [String: Any], let view = line["view"] as? String,
                      let body = line["body"] as? String, let source = line["source"] as? [String: Any] else {
                    message = "Toca una línea de una vista."
                    return
                }
                let kind = source["kind"] as? String
                if drawingMode == .angle {
                    guard kind == "edge", let index = source["edge"] else {
                        message = "El ángulo se mide entre dos aristas rectas."
                        return
                    }
                    guard let first = angleFirst else {
                        angleFirst = ["body": body, "index": index, "view": view]
                        return
                    }
                    angleFirst = nil
                    guard first["view"] as? String == view else {
                        message = "Las dos aristas del ángulo tienen que estar en la misma vista."
                        return
                    }
                    let a: [String: Any] = ["body": first["body"] ?? body, "index": first["index"] ?? 0]
                    await drawingChange("drawing.dimension.add", ["view": view, "kind": ["angle": ["a": a, "b": ["body": body, "index": index]]]])
                    return
                }
                if kind == "silhouette", let face = source["face"] {
                    // A cylinder seen side on: its diameter between the two outlines.
                    await drawingChange("drawing.dimension.add", ["view": view, "kind": ["cylinder": ["face": ["body": body, "index": face]]]])
                    return
                }
                guard let index = source["edge"] else { return }
                let edge: [String: Any] = ["body": body, "index": index]
                var radial: [String: Any] = ["edge": edge]
                if roundDimension != .auto { radial["diameter"] = roundDimension == .diameter }
                // A round edge seen face on: its radius or diameter; otherwise its length.
                if let r = try? await engineCall("drawing.dimension.add", ["view": view, "kind": ["radial": radial]]) {
                    if r.steps > 0 { drawingUndo.append(r.steps) }
                    await reloadDrawing()
                    return
                }
                if roundDimension != .auto {
                    message = "Esa línea no es un círculo ni un arco visto de frente: se acota su longitud."
                }
                await drawingChange("drawing.dimension.add", ["view": view, "kind": ["length": ["edge": edge]]])
            }
        }
    }

    func deleteDrawingPicked() {
        guard let picked = drawingPicked, let drawing = openDrawing?.id else { return }
        drawingPicked = nil
        Task { await drawingChange("selection.delete", ["items": [["type": "drawing", "drawing": drawing, "object": picked.id]]]) }
    }

    func cancelAngle() { angleFirst = nil }

    /// The sketch Exportar offers in 2D: the one picked, else the one being edited.
    var exportableSketch: (id: UInt64, name: String)? {
        if case .sketch(let id, let name)? = selection.first { return (id, name) }
        if let id = sketch?.id { return (id, sketchLayers.first { $0.id == id }?.name ?? "Boceto") }
        return nil
    }

    /// A sketch as a DXF (millimetres, true arcs and circles) or SVG, to the share sheet.
    func exportSketch(_ id: UInt64, name: String, format: String) {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: "-")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Bocetos", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let r = try await engineCall("sketch.export_\(format)", ["sketch": NSNumber(value: id)]).reply
                guard let text = r[format] as? String else { throw DrawingFailure(text: "El motor no devolvió el \(format.uppercased()).") }
                let url = folder.appendingPathComponent(safe.isEmpty ? "Boceto" : safe).appendingPathExtension(format)
                try Data(text.utf8).write(to: url, options: .atomic)
                shareItem = ShareItem(urls: [url])
            } catch {
                message = (error as? DrawingFailure)?.text ?? "No se pudo exportar el boceto: \(error.localizedDescription)"
            }
        }
    }

    /// A file name from iPad can come decomposed (n + combining tilde), which the sheet's
    /// lettering draws over the next letter («Disenõ»): the title block gets the composed form.
    private func composeTitleCells() async {
        guard let ins = try? await engineCall("drawing.inspect").reply,
              let sheet = (ins["sheets"] as? [[String: Any]])?.first, let sid = sheet["id"] as? String else { return }
        var fixed: [String: Any] = [:]
        for c in sheet["title_block_cells"] as? [[String: Any]] ?? [] {
            guard let n = c["name"] as? String, let t = c["text"] as? String else { continue }
            let composed = t.precomposedStringWithCanonicalMapping
            if composed.unicodeScalars.count != t.unicodeScalars.count { fixed[n] = composed }
        }
        if !fixed.isEmpty { _ = try? await engineCall("drawing.sheet.set", ["sheet": sid, "title_block_overrides": fixed]) }
    }

    func toggleHiddenLines() {
        guard let base = drawingBaseView else { return }
        Task { await drawingChange("drawing.view.edit", ["view": base, "set": ["visual_style": drawingHidden ? "visible" : "visible_hidden"]]) }
    }

    var angleFirstPending: Bool { angleFirst != nil }

    /// The sheet as a PDF (vector, real text), SVG or DXF (millimetres, layers by line kind),
    /// to the share sheet.
    func exportDrawing(_ format: String) {
        guard let sheet = drawingSheet else { return }
        let base = (openDrawing?.name ?? "Plano").replacingOccurrences(of: "/", with: "-")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Planos", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(base).\(format)")
        try? FileManager.default.removeItem(at: url)
        Task {
            do {
                var p: [String: Any] = ["sheet": sheet, "format": format]
                if format == "pdf" { p["path"] = url.path }
                let r = try await engineCall("drawing.export", p).reply
                if format != "pdf" {
                    guard let text = r[format] as? String else { throw DrawingFailure(text: "El motor no devolvió el \(format.uppercased()).") }
                    try Data(text.utf8).write(to: url, options: .atomic)
                }
                drawingShare = ShareItem(urls: [url])
            } catch {
                message = (error as? DrawingFailure)?.text ?? "No se pudo exportar el plano: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Vista de sección

    /// A view-only cut through the model: everything on the side the normal points to is not
    /// drawn, and where the plane goes through a body the cut is filled and hatched. Nothing
    /// in the model or its history changes.
    struct SectionCut: Equatable {
        /// A point of the plane (the manipulator sits on it).
        var origin: SIMD3<Double>
        /// The side not drawn (before «Invertir»).
        var normal: SIMD3<Double>
        /// Two directions in the plane: the tilt axes.
        var u: SIMD3<Double>
        var v: SIMD3<Double>
        /// Where the offset is counted from: the origin for XY/XZ/YZ, the face for a face.
        var reference: SIMD3<Double>
        var flipped = false
        var name: String
        /// Which of XY/XZ/YZ/Cara it is on; nil once tilted.
        var kind: SectionPlane?

        /// How far the plane is from where it started, along its normal.
        var offset: Double { simd_dot(origin - reference, normal) }
        /// The side drawn is where dot(n, p) ≤ w: the normal and w the shader takes.
        var clip: SIMD4<Double> {
            let n = flipped ? -normal : normal
            return SIMD4(n, simd_dot(n, origin))
        }
    }

    @Published var section: SectionCut?
    /// The cut's panel and manipulator are open.
    @Published var sectionEditing = false
    @Published var sectionOffsetEntry = false
    static let sectionKey = "x:section"

    /// The cut as drawn: with the manipulator's drag in hand.
    var sectionLive: SectionCut? {
        guard var s = section else { return nil }
        if let d = gizmoDrag, gizmoKey == Self.sectionKey { s = Self.moved(s, axis: d.axis, ring: d.ring, value: d.value) }
        return s
    }

    /// The plane slid along its normal (millimetres) or tilted about one of its axes (degrees).
    static func moved(_ s: SectionCut, axis: WorldAxis, ring: Bool, value: Double) -> SectionCut {
        var s = s
        if !ring {
            s.origin += s.normal * value
            return s
        }
        let about = axis == .x ? s.u : s.v
        let q = simd_quatd(angle: value * .pi / 180, axis: simd_normalize(about))
        s.normal = simd_normalize(q.act(s.normal))
        s.u = simd_normalize(q.act(s.u))
        s.v = simd_normalize(q.act(s.v))
        // A tilted plane counts its offset from where it turns.
        s.reference = s.origin
        if !s.name.hasSuffix(" (inclinado)") { s.name += " (inclinado)" }
        s.kind = nil
        return s
    }

    /// The whole model's box (every body drawn).
    var modelBounds: (SIMD3<Double>, SIMD3<Double>)? {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for mesh in meshes {
            var i = 0
            while i + 2 < mesh.positions.count {
                let p = SIMD3<Float>(mesh.positions[i], mesh.positions[i + 1], mesh.positions[i + 2])
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
                i += 3
            }
        }
        return lo.x.isFinite ? (SIMD3<Double>(lo), SIMD3<Double>(hi)) : nil
    }

    enum SectionPlane: String, CaseIterable { case xy = "XY", xz = "XZ", yz = "YZ", face = "Cara" }

    /// The picked flat face, if one is picked: what «Cara» cuts parallel to.
    var sectionFace: (point: SIMD3<Double>, normal: SIMD3<Double>, body: String)? {
        for s in selection {
            if case .face(let body, let face, let point, let normal) = s, faceShapes(of: body)[face]?.flat ?? true {
                return (point, simd_normalize(normal), body)
            }
        }
        return nil
    }

    /// Vista de sección from Modos: on (through the middle of the model, parallel to the
    /// picked flat face if there is one, else XY), its panel back, or off.
    func toggleSection() {
        if section != nil, sectionEditing {
            endSection()
            return
        }
        if section != nil {
            sectionEditing = true
            return
        }
        guard !meshes.isEmpty else {
            message = "No hay cuerpos que cortar."
            return
        }
        if measuring { stopMeasure() }
        cancelTool()
        panel = nil
        showHistory = false
        showVariables = false
        closeFeatureEdit()
        setSection(sectionFace != nil ? .face : .xy)
        sectionEditing = true
    }

    /// Puts the cut on one of the main planes, or parallel to the picked face, through the
    /// middle of the model.
    func setSection(_ plane: SectionPlane) {
        guard let box = modelBounds else { return }
        let mid = (box.0 + box.1) / 2
        let flipped = false
        switch plane {
        case .xy: section = SectionCut(origin: [0, 0, mid.z], normal: [0, 0, 1], u: [1, 0, 0], v: [0, 1, 0], reference: .zero, flipped: flipped, name: "Plano XY", kind: .xy)
        case .xz: section = SectionCut(origin: [0, mid.y, 0], normal: [0, 1, 0], u: [0, 0, 1], v: [1, 0, 0], reference: .zero, flipped: flipped, name: "Plano XZ", kind: .xz)
        case .yz: section = SectionCut(origin: [mid.x, 0, 0], normal: [1, 0, 0], u: [0, 1, 0], v: [0, 0, 1], reference: .zero, flipped: flipped, name: "Plano YZ", kind: .yz)
        case .face:
            guard let f = sectionFace else {
                message = "Toca una cara plana y vuelve a elegir «Cara»."
                return
            }
            let n = f.normal
            let helper: SIMD3<Double> = abs(n.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]
            let u = simd_normalize(simd_cross(helper, n)), v = simd_cross(n, u)
            // Parallel to the face, through the middle of the model (the face itself would cut nothing).
            let origin = f.point + n * simd_dot(mid - f.point, n)
            section = SectionCut(origin: origin, normal: n, u: u, v: v, reference: f.point, flipped: flipped, name: "Paralelo a una cara de «\(f.body)»", kind: .face)
            selection = []
        }
        // The manipulator sits where the plane meets the model's middle; the half toward the
        // camera is the one not drawn, so the cut faces the view.
        if let s = section {
            section?.origin = mid - s.normal * simd_dot(mid - s.origin, s.normal)
            section?.flipped = simd_dot(s.normal, cameraBasis.forward) > 0
        }
    }

    func setSectionOffset(_ value: Double) {
        guard var s = section else { return }
        s.origin += s.normal * (value - s.offset)
        section = s
    }

    func flipSection() { section?.flipped.toggle() }

    /// Listo: the cut stays, the panel and manipulator go.
    func closeSectionEditing() {
        sectionEditing = false
        gizmoDrag = nil
        gizmoField = nil
        gizmoEntry = nil
    }

    /// Quitar: the whole model again.
    func endSection() {
        closeSectionEditing()
        section = nil
    }

    func applySectionGizmo(axis: WorldAxis, ring: Bool, value: Double) {
        guard let s = section else { return }
        section = Self.moved(s, axis: axis, ring: ring, value: value)
    }

    // MARK: - Medir

    /// What Medir has picked: a face or edge (as tapped, for its highlight), a vertex, or a body.
    enum MeasurePick: Equatable {
        case pick(Selection)
        case vertex(body: String, point: SIMD3<Double>)
        case body(String)

        var body: String? {
            switch self {
            case .pick(.face(let b, _, _, _)), .pick(.edge(let b, _)), .vertex(let b, _), .body(let b): b
            default: nil
            }
        }

        /// The engine's measure item.
        var item: [String: Any]? {
            func v(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z] }
            switch self {
            case .pick(.face(let b, _, let p, _)): return ["type": "face", "body": b, "point": v(p)]
            case .pick(.edge(let b, let p)): return ["type": "edge", "body": b, "point": v(p)]
            case .vertex(let b, let p): return ["type": "vertex", "body": b, "point": v(p)]
            case .body(let b): return ["type": "body", "body": b]
            default: return nil
            }
        }
    }

    struct MeasureRow: Identifiable, Equatable {
        let label: String
        let value: String
        var id: String { label }
    }

    /// The measure shown: its rows, the line drawn for a distance, and the label in the view.
    struct Measurement: Equatable {
        var title: String
        var rows: [MeasureRow]
        var headline: String?
        var line: [SIMD3<Double>]?
        var centreLine: [SIMD3<Double>]?
        var anchor: SIMD3<Double>?
    }

    @Published var measuring = false
    @Published private(set) var measurePicks: [MeasurePick] = []
    @Published private(set) var measurement: Measurement?
    /// Where the measure's label goes on screen (from the viewport).
    @Published var measureLabelScreen: CGPoint?

    /// The density Medir uses for the mass, in g/cm³; nil: each body's material.
    var measureDensity: Double? {
        get { UserDefaults.standard.object(forKey: "craftpad.measureDensity") as? Double }
        set {
            if let newValue, newValue > 0 { UserDefaults.standard.set(newValue, forKey: "craftpad.measureDensity") }
            else { UserDefaults.standard.removeObject(forKey: "craftpad.measureDensity") }
            runMeasure()
        }
    }

    /// Medir: opens it (what is picked is measured first) or closes it.
    func toggleMeasure() {
        if measuring {
            stopMeasure()
            return
        }
        cancelTool()
        panel = nil
        showHistory = false
        showVariables = false
        closeFeatureEdit()
        var first: [MeasurePick] = []
        for s in selection.prefix(2) {
            switch s {
            case .face, .edge: first.append(.pick(s))
            case .body(let b): first.append(.body(b))
            default: break
            }
        }
        selection = []
        measurePicks = first
        measuring = true
        runMeasure()
    }

    func stopMeasure() {
        measuring = false
        measurePicks = []
        measurement = nil
        measureLabelScreen = nil
    }

    func clearMeasure() {
        measurePicks = []
        measurement = nil
    }

    /// A tap while measuring: one pick shows its data, a second one what lies between the two,
    /// a third starts again. A tap on a picked item takes it away.
    func measureTap(_ pick: MeasurePick) {
        if let i = measurePicks.firstIndex(where: { Self.samePlace($0, pick) }) {
            measurePicks.remove(at: i)
        } else if measurePicks.count >= 2 {
            measurePicks = [pick]
        } else {
            measurePicks.append(pick)
        }
        runMeasure()
    }

    /// The whole body of the first pick, measured on its own.
    func measureWholeBody() {
        guard let b = measurePicks.first?.body else { return }
        measurePicks = [.body(b)]
        runMeasure()
    }

    private static func samePlace(_ a: MeasurePick, _ b: MeasurePick) -> Bool {
        switch (a, b) {
        case (.pick(.face(let x, let f, _, _)), .pick(.face(let y, let g, _, _))): return x == y && f == g
        case (.pick(.edge(let x, let p)), .pick(.edge(let y, let q))): return x == y && simd_distance(p, q) < 0.5
        case (.vertex(let x, let p), .vertex(let y, let q)): return x == y && simd_distance(p, q) < 1e-6
        case (.body(let x), .body(let y)): return x == y
        default: return false
        }
    }

    /// The highlight of what Medir picked, as a selection the renderer draws.
    var measureHighlight: [Selection] {
        measurePicks.compactMap { p -> Selection? in
            switch p {
            case .pick(let s): s
            case .body(let b): .body(name: b)
            case .vertex: nil
            }
        }
    }

    private func runMeasure() {
        guard measuring else { return }
        let picks = measurePicks
        guard !picks.isEmpty else {
            measurement = nil
            return
        }
        // A body alone: the whole body's properties.
        if picks.count == 1, case .body(let b) = picks[0] {
            run("inspect.measure", ["bodies": [b]], undoable: false, done: { reply in
                guard let row = ((reply as? [String: Any])?["bodies"] as? [[String: Any]])?.first else { return }
                self.measurement = self.bodyMeasurement(b, row)
            }, failed: { self.measurement = Measurement(title: b, rows: [MeasureRow(label: "Error", value: "No se pudo medir")]) })
            return
        }
        let items = picks.compactMap(\.item)
        run("inspect.measure", ["items": items], undoable: false, done: { reply in
            guard let r = reply as? [String: Any] else { return }
            self.measurement = picks.count == 1 ? self.singleMeasurement(picks[0], r) : self.pairMeasurement(picks, r)
        }, failed: { self.measurement = nil })
    }

    // Formatting, Spanish style: a comma, at most 3 decimals, no trailing zeros.
    static func num(_ v: Double, _ digits: Int = 2) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = digits
        f.usesGroupingSeparator = true
        let clean = abs(v) < 1e-9 ? 0 : v
        return f.string(from: NSNumber(value: clean)) ?? String(clean)
    }
    static func mm(_ v: Double) -> String { "\(num(v)) mm" }
    static func point(_ p: [Double]) -> String { p.map { num($0) }.joined(separator: "; ") }
    private static func vec(_ any: Any?) -> SIMD3<Double>? {
        guard let a = any as? [Any], a.count == 3 else { return nil }
        let d = a.compactMap { ($0 as? NSNumber)?.doubleValue }
        return d.count == 3 ? SIMD3(d[0], d[1], d[2]) : nil
    }
    private static func dbl(_ any: Any?) -> Double? { (any as? NSNumber)?.doubleValue }

    private func bodyMeasurement(_ b: String, _ r: [String: Any]) -> Measurement {
        var rows: [MeasureRow] = []
        let volume = Self.dbl(r["volume_mm3"])
        if let v = volume { rows.append(MeasureRow(label: "Volumen", value: "\(Self.num(v)) mm³ (\(Self.num(v / 1000, 3)) cm³)")) }
        if let a = Self.dbl(r["area_mm2"]) { rows.append(MeasureRow(label: "Área", value: "\(Self.num(a)) mm²")) }
        let density = measureDensity ?? Self.dbl(r["density_g_cm3"])
        if let v = volume, let d = density {
            rows.append(MeasureRow(label: "Masa", value: "\(Self.num(v / 1000 * d)) g"))
            let material = (r["material"] as? String).map { $0 == "Default" ? "material por defecto" : $0 } ?? ""
            rows.append(MeasureRow(label: "Densidad", value: "\(Self.num(d, 3)) g/cm³" + (measureDensity == nil && !material.isEmpty ? " (\(material))" : "")))
        }
        if let c = r["center_of_mass"] as? [Double] { rows.append(MeasureRow(label: "Centro de masa", value: Self.point(c))) }
        var anchor: SIMD3<Double>? = Self.vec(r["center_of_mass"])
        if let bbox = r["bbox"] as? [String: Any], let lo = Self.vec(bbox["min"]), let hi = Self.vec(bbox["max"]) {
            let d = hi - lo
            rows.append(MeasureRow(label: "Caja envolvente", value: "\(Self.num(d.x)) × \(Self.num(d.y)) × \(Self.num(d.z)) mm"))
            rows.append(MeasureRow(label: "Desde", value: Self.point([lo.x, lo.y, lo.z])))
            rows.append(MeasureRow(label: "Hasta", value: Self.point([hi.x, hi.y, hi.z])))
            if anchor == nil { anchor = (lo + hi) / 2 }
        }
        if r["closed"] as? Bool == false { rows.append(MeasureRow(label: "Aviso", value: "Cuerpo abierto: sin volumen ni masa")) }
        return Measurement(title: "Cuerpo «\(b)»", rows: rows,
                           headline: volume.map { "\(Self.num($0 / 1000, 3)) cm³" }, anchor: anchor)
    }

    private func itemRows(_ it: [String: Any]) -> [MeasureRow] {
        var rows: [MeasureRow] = []
        if let l = Self.dbl(it["length_mm"]), it["round"] as? String != "circle" { rows.append(MeasureRow(label: "Longitud", value: Self.mm(l))) }
        if let a = Self.dbl(it["area_mm2"]) { rows.append(MeasureRow(label: "Área", value: "\(Self.num(a)) mm²")) }
        if let p = Self.dbl(it["perimeter_mm"]) { rows.append(MeasureRow(label: "Perímetro", value: Self.mm(p))) }
        if let r = Self.dbl(it["radius"]) { rows.append(MeasureRow(label: "Radio", value: Self.mm(r))) }
        if let d = Self.dbl(it["diameter"]) { rows.append(MeasureRow(label: "Diámetro", value: Self.mm(d))) }
        if let c = Self.dbl(it["circumference"]), it["round"] as? String == "circle" { rows.append(MeasureRow(label: "Circunferencia", value: Self.mm(c))) }
        if let a = Self.dbl(it["arc_length"]) { rows.append(MeasureRow(label: "Longitud del arco", value: Self.mm(a))) }
        if let a = Self.dbl(it["angle_deg"]) { rows.append(MeasureRow(label: "Ángulo del arco", value: "\(Self.num(a))°")) }
        if let c = it["center"] as? [Double] { rows.append(MeasureRow(label: "Centro", value: Self.point(c))) }
        if let p = it["position"] as? [Double] {
            rows += [MeasureRow(label: "X", value: Self.mm(p[0])), MeasureRow(label: "Y", value: Self.mm(p[1])), MeasureRow(label: "Z", value: Self.mm(p[2]))]
        }
        return rows
    }

    private static func kindTitle(_ it: [String: Any]) -> String {
        switch it["type"] as? String {
        case "face": it["round"] as? String == "cylinder" ? "Cara cilíndrica" : (it["planar"] as? Bool == true ? "Cara plana" : "Cara")
        case "edge": it["round"] as? String == "circle" ? "Arista circular" : (it["round"] != nil ? "Arista curva" : "Arista")
        case "vertex": "Vértice"
        case "body": "Cuerpo"
        default: "Elemento"
        }
    }

    private func singleMeasurement(_ pick: MeasurePick, _ r: [String: Any]) -> Measurement {
        let it = (r["items"] as? [[String: Any]])?.first ?? [:]
        let rows = itemRows(it)
        var anchor: SIMD3<Double>?
        switch pick {
        case .pick(.face(_, _, let p, _)), .pick(.edge(_, let p)), .vertex(_, let p): anchor = p
        default: anchor = nil
        }
        if let c = Self.vec(it["center"]), it["round"] as? String == "circle" { anchor = c }
        var headline = rows.first.map { $0.label == "X" ? "\(Self.point(it["position"] as? [Double] ?? []))" : $0.value }
        // Round faces and edges: their diameter says most.
        if let d = Self.dbl(it["diameter"]) { headline = "Ø \(Self.mm(d))" }
        return Measurement(title: Self.kindTitle(it) + (pick.body.map { " de «\($0)»" } ?? ""), rows: rows, headline: headline, anchor: anchor)
    }

    private func pairMeasurement(_ picks: [MeasurePick], _ r: [String: Any]) -> Measurement {
        var rows: [MeasureRow] = []
        var headline: String?
        var line: [SIMD3<Double>]?
        var centre: [SIMD3<Double>]?
        var anchor: SIMD3<Double>?
        if let d = Self.dbl(r["distance_mm"]) {
            rows.append(MeasureRow(label: "Distancia mínima", value: Self.mm(d)))
            headline = Self.mm(d)
            if let a = Self.vec(r["from"]), let b = Self.vec(r["to"]) {
                if d > 1e-6 { line = [a, b] }
                anchor = (a + b) / 2
            }
            if let delta = Self.vec(r["delta"]) {
                rows += [MeasureRow(label: "ΔX", value: Self.mm(abs(delta.x))), MeasureRow(label: "ΔY", value: Self.mm(abs(delta.y))),
                         MeasureRow(label: "ΔZ", value: Self.mm(abs(delta.z)))]
            }
        }
        if let a = Self.dbl(r["angle_deg"]) {
            rows.append(MeasureRow(label: "Ángulo", value: "\(Self.num(a))°"))
            if (Self.dbl(r["distance_mm"]) ?? 0) < 1e-6 { headline = "\(Self.num(a))°" }
        }
        if let c = Self.dbl(r["center_distance"]) {
            rows.append(MeasureRow(label: "Centro a centro", value: Self.mm(c)))
            if let a = Self.vec(r["center_from"]), let b = Self.vec(r["center_to"]) { centre = [a, b] }
            if let delta = Self.vec(r["center_delta"]) {
                rows.append(MeasureRow(label: "Δ centros", value: "\(Self.num(abs(delta.x))); \(Self.num(abs(delta.y))); \(Self.num(abs(delta.z))) mm"))
            }
            if line == nil, let c2 = centre { anchor = (c2[0] + c2[1]) / 2; headline = Self.mm(c) }
        }
        if let m = Self.dbl(r["max"]) { rows.append(MeasureRow(label: "Distancia máxima", value: Self.mm(m))) }
        // Each item's own data, below.
        for (i, it) in ((r["items"] as? [[String: Any]]) ?? []).enumerated() {
            let name = "\(i + 1). " + Self.kindTitle(it)
            let own = itemRows(it)
            if let first = own.first { rows.append(MeasureRow(label: name, value: "\(first.label): \(first.value)")) }
        }
        if anchor == nil {
            switch picks[0] {
            case .pick(.face(_, _, let p, _)), .pick(.edge(_, let p)), .vertex(_, let p): anchor = p
            default: break
            }
        }
        return Measurement(title: "Entre dos elementos", rows: rows, headline: headline, line: line, centreLine: centre, anchor: anchor)
    }

    // MARK: - Aislar

    /// Shows only the picked bodies (those of picked faces and edges too); the rest come back
    /// with «Salir del aislamiento».
    func isolate(_ bodies: [String]? = nil) {
        let names = bodies ?? selectedBodies
        guard !names.isEmpty else {
            message = "Aislar necesita uno o más cuerpos: tócalos en el modelo o en Elementos."
            return
        }
        run("browser.visibility", ["visible": true, "items": names, "isolate": true]) { _ in
            self.isolatedBodies = names
            self.message = names.count == 1
                ? "Solo se ve «\(names[0])». Toca «Salir del aislamiento» para ver el resto."
                : "Solo se ven \(names.count) cuerpos. Toca «Salir del aislamiento» para ver el resto."
        }
    }

    func exitIsolation() {
        run("browser.unisolate", [:], done: { _ in
            self.isolatedBodies = nil
            self.message = nil
        },
            failed: {
                self.isolatedBodies = nil
                self.message = "No hay ningún aislamiento en curso."
            })
    }

    // MARK: - Elementos: order and groups of the bodies

    /// One row of the bodies list: a group's header, or a body (inside a group or not).
    enum BodyRow: Identifiable, Hashable {
        case group(BodyGroupItem, depth: Int)
        case body(String, group: String?, depth: Int)
        var id: String {
            switch self {
            case .group(let g, _): "#" + g.id
            case .body(let name, _, _): name
            }
        }
    }

    /// The bodies in the list's order: the saved order first (groups with what they hold),
    /// then groups and bodies it does not mention, in the order they were made.
    var bodyRows: [BodyRow] {
        let existing = Set(bodyItems.map(\.name))
        var placed = Set<String>()
        var out: [BodyRow] = []
        let groups = bodyBrowser.groups
        func emitGroup(_ g: BodyGroupItem, depth: Int) {
            guard !placed.contains("#" + g.id) else { return }
            placed.insert("#" + g.id)
            out.append(.group(g, depth: depth))
            for key in g.entries { emit(key, group: g.id, depth: depth + 1) }
            for child in groups where child.parent == g.id { emitGroup(child, depth: depth + 1) }
        }
        func emit(_ key: String, group: String?, depth: Int) {
            if key.hasPrefix("#") {
                if let g = groups.first(where: { "#" + $0.id == key }) { emitGroup(g, depth: depth) }
            } else if existing.contains(key), !placed.contains(key) {
                placed.insert(key)
                out.append(.body(key, group: group, depth: depth))
            }
        }
        for key in bodyBrowser.order { emit(key, group: nil, depth: 0) }
        for g in groups where g.parent == nil { emitGroup(g, depth: 0) }
        for b in bodyItems { emit(b.name, group: nil, depth: 0) }
        return out
    }

    /// Every body of a group, its nested groups' too.
    func bodies(in group: BodyGroupItem) -> [String] {
        var out = group.entries.filter { !$0.hasPrefix("#") }
        for child in bodyBrowser.groups where child.parent == group.id { out += bodies(in: child) }
        return out
    }

    /// The top-level entries in the list's order: body names and "#<group id>".
    private var topLevelKeys: [String] {
        bodyRows.compactMap { row in
            switch row {
            case .group(let g, let depth): depth == 0 ? "#" + g.id : nil
            case .body(let name, let group, _): group == nil ? name : nil
            }
        }
    }

    private static func browserKey(_ key: String) -> Any {
        key.hasPrefix("#") ? groupID(String(key.dropFirst())) : key
    }

    func groupBodies(_ names: [String], name: String) {
        guard !names.isEmpty else { return }
        var params: [String: Any] = ["folder": "bodies", "items": names]
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { params["name"] = n }
        run("browser.group", params)
    }

    func renameBodyGroup(_ group: BodyGroupItem, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != group.name else { return }
        run("browser.rename_group", ["group": Self.groupID(group.id), "name": n])
    }

    func ungroupBodies(_ group: BodyGroupItem) {
        run("browser.ungroup", ["group": Self.groupID(group.id)])
    }

    func setBodyGroupVisible(_ group: BodyGroupItem, _ visible: Bool) {
        let names = bodies(in: group)
        guard !names.isEmpty else { return }
        run("browser.visibility", ["visible": visible, "items": names]) { _ in
            if visible { self.hiddenItems.removeAll { names.contains($0) } } else {
                self.hiddenItems += names.filter { !self.hiddenItems.contains($0) }
            }
        }
    }

    /// Takes a body out of its group, to the top level (at the end).
    func moveBodyOutOfGroup(_ name: String) {
        run("browser.move", ["folder": "bodies", "items": [name]])
    }

    func moveBody(_ name: String, into group: BodyGroupItem) {
        run("browser.move", ["folder": "bodies", "items": [name], "group": Self.groupID(group.id)])
    }

    /// Whether an entry (a body, or "#<group id>") can go up or down in the list it is in.
    func canMoveEntry(_ key: String, up: Bool) -> Bool {
        let list = siblings(of: key)
        guard let i = list.firstIndex(of: key) else { return false }
        return up ? i > 0 : i < list.count - 1
    }

    /// Subir / Bajar: one place up or down in its group, or in the list.
    func moveEntry(_ key: String, up: Bool) {
        var list = siblings(of: key)
        guard let i = list.firstIndex(of: key) else { return }
        let j = up ? i - 1 : i + 1
        guard list.indices.contains(j) else { return }
        if let group = containingGroup(of: key) {
            // In a group: before the entry it goes above (or at the end).
            list.remove(at: i)
            var params: [String: Any] = ["folder": "bodies", "items": [Self.browserKey(key)], "group": Self.groupID(group.id)]
            if j < list.count { params["before"] = Self.browserKey(list[j]) }
            run("browser.move", params)
        } else {
            list.swapAt(i, j)
            run("browser.order", ["folder": "bodies", "order": list.map(Self.browserKey)])
        }
    }

    private func containingGroup(of key: String) -> BodyGroupItem? {
        if key.hasPrefix("#") {
            let id = String(key.dropFirst())
            guard let parent = bodyBrowser.groups.first(where: { $0.id == id })?.parent else { return nil }
            return bodyBrowser.groups.first { $0.id == parent }
        }
        return bodyBrowser.groups.first { $0.entries.contains(key) }
    }

    private func siblings(of key: String) -> [String] {
        guard let group = containingGroup(of: key) else { return topLevelKeys }
        let existing = Set(bodyItems.map(\.name))
        return group.entries.filter { $0.hasPrefix("#") || existing.contains($0) }
    }

    // MARK: - Variables

    /// A variable of the design (made by hand, not an operation's own number).
    struct Variable: Equatable, Identifiable {
        let name: String
        var expression: String
        var value: Double?
        let unit: String
        var error: String?
        var usedBy: [String]
        var id: String { name }
    }
    @Published var variables: [Variable] = []
    @Published var showVariables = false {
        didSet { if showVariables { loadVariables() } }
    }

    func loadVariables() {
        run("parameters.list", [:], undoable: false) { reply in
            let rows = ((reply as? [String: Any])?["parameters"] as? [[String: Any]]) ?? []
            self.variables = rows.filter { ($0["source"] as? String) != "feature" }.compactMap { row in
                guard let name = row["name"] as? String else { return nil }
                return Variable(name: name, expression: row["expression"] as? String ?? "",
                                value: row["value"] as? Double, unit: row["unit"] as? String ?? "",
                                error: row["error"] as? String,
                                usedBy: (row["used_by"] as? [Any])?.map { "\($0)" } ?? [])
            }
        }
    }

    /// Adds a variable: a name and a number or formula ("8 mm", "ancho * 2").
    func addVariable(name: String, expression: String, unit: String?) {
        let n = name.trimmingCharacters(in: .whitespaces), e = expression.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !e.isEmpty else { return }
        var params: [String: Any] = ["name": n, "expression": e]
        if let unit { params["unit"] = unit }
        run("parameters.add", params) { _ in self.loadVariables() } failed: { self.loadVariables() }
    }

    func changeVariable(_ name: String, expression: String) {
        let e = expression.trimmingCharacters(in: .whitespaces)
        guard !e.isEmpty else { return }
        run("parameters.change", ["name": name, "expression": e]) { _ in
            self.loadVariables()
            self.reloadFeatureEdit()
        } failed: { self.loadVariables() }
    }

    func renameVariable(_ name: String, to newName: String) {
        let n = newName.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != name else { return }
        run("parameters.rename", ["name": name, "new_name": n]) { _ in self.loadVariables() } failed: { self.loadVariables() }
    }

    /// Refused by the engine while an operation or another variable uses it (it says which).
    func deleteVariable(_ name: String) {
        run("parameters.delete", ["name": name]) { _ in self.loadVariables() } failed: { self.loadVariables() }
    }

    /// A text field for a formula (a variable's, or an operation's number), as an alert.
    struct FormulaEntry: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        var name: String?
        let initial: String
        /// For a new variable: the kind of value, picked with the button that accepts it.
        var withUnits = false
        /// Only the name is asked for: its number comes next, in the calculator.
        var nameOnly = false
        let apply: (String?, String, String?) -> Void
    }
    @Published var formulaEntry: FormulaEntry?

    /// Shows a formula's text field once the popover or alert it was asked from has closed:
    /// one still closing would swallow it.
    func openFormula(_ entry: FormulaEntry) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            formulaEntry = entry
        }
    }

    // MARK: - Editing an operation of the history

    /// An operation of the history open for editing: its numbers (each one a named parameter
    /// of the engine, so a change recomputes everything after it), its kind of result where it
    /// has one, and what the last rebuild said.
    struct FeatureEdit: Equatable {
        struct Input: Equatable, Identifiable {
            let label: String
            let param: String
            var expression: String
            var value: Double?
            let unit: String
            var id: String { param }
        }
        let id: UInt64
        var name: String
        let kind: String
        var inputs: [Input]
        /// new_body / join / cut / intersect, where the operation chooses one.
        var operation: String?
        var error: String?
        var warning: String?
    }
    @Published var featureEdit: FeatureEdit?
    /// The input whose calculator is open.
    @Published var featureInputEntry: String?

    /// Whether an operation of the history has something to edit here (a sketch is edited in
    /// its own way, by opening it).
    func canEdit(_ item: TimelineItem) -> Bool { item.kind != "Sketch" }

    /// Opens an operation for editing: reads its numbers from the engine.
    func beginEdit(_ item: TimelineItem) {
        guard canEdit(item) else { return }
        leaveSketch()
        selection = []
        activeTool = nil
        panel = nil
        loadEdit(id: item.id, name: item.name, kind: item.kind)
    }

    /// After undo or redo the open operation shows its numbers as they are now (or closes, when
    /// the undo took it away).
    func reloadFeatureEdit() {
        guard let edit = featureEdit else { return }
        featureInputEntry = nil
        loadEdit(id: edit.id, name: edit.name, kind: edit.kind, quiet: true)
    }

    private func loadEdit(id: UInt64, name: String, kind: String, quiet: Bool = false) {
        // Runs after whatever is queued (an undo), on the engine's worker, in order.
        run("timeline.inspect", ["feature": id], undoable: false, done: { reply in
            guard let r = reply as? [String: Any] else { return }
            self.run("parameters.list", [:], undoable: false) { list in
                var values: [String: Double] = [:]
                if let rows = (list as? [String: Any])?["parameters"] as? [[String: Any]] {
                    for row in rows {
                        if let n = row["name"] as? String, let v = row["value"] as? Double { values[n] = v }
                    }
                }
                let inputs = ((r["inputs"] as? [[String: Any]]) ?? []).compactMap { i -> FeatureEdit.Input? in
                    guard let param = i["param"] as? String else { return nil }
                    let expression = i["expression"] as? String ?? ""
                    return FeatureEdit.Input(label: Self.inputTitle(i["label"] as? String ?? param), param: param,
                                             expression: expression, value: values[param] ?? Double(expression),
                                             unit: i["unit"] as? String ?? "")
                }
                let definition = r["definition"] as? [String: Any]
                let op = definition?["operation"] as? String
                self.featureEdit = FeatureEdit(id: id, name: r["name"] as? String ?? name, kind: kind, inputs: inputs,
                                               operation: op.flatMap { Self.operations.contains($0) ? $0 : nil },
                                               error: (r["error"] as? String).map(Self.rebuildError),
                                               warning: r["warning"] as? String)
            }
        }, failed: {
            // The operation is gone (undone or deleted): nothing left to edit.
            self.featureEdit = nil
            if quiet { self.message = nil }
        })
    }

    /// Changes one number of the open operation (a number, or a formula with variables):
    /// one undo step; the engine rebuilds it and everything after it.
    func setFeatureInput(_ param: String, expression: String) {
        guard let edit = featureEdit else { return }
        run("parameters.change", ["name": param, "expression": expression]) { reply in
            self.afterEdit(edit, reply: reply)
        } failed: {
            self.loadEdit(id: edit.id, name: edit.name, kind: edit.kind)
        }
    }

    /// New body, join, cut or intersect, for an operation that makes or changes bodies.
    func setFeatureOperation(_ operation: String) {
        guard let edit = featureEdit, edit.operation != operation else { return }
        run("timeline.edit", ["feature": edit.id, "set": ["operation": operation]]) { reply in
            self.afterEdit(edit, reply: reply)
        } failed: {
            self.loadEdit(id: edit.id, name: edit.name, kind: edit.kind)
        }
    }

    private func afterEdit(_ edit: FeatureEdit, reply: Any?) {
        // Operations after this one that now fail: said in plain words, with the first reason.
        if let failing = (reply as? [String: Any])?["failing"] as? [[String: Any]], !failing.isEmpty {
            let names = failing.compactMap { f -> String? in
                guard let n = f["feature"] else { return nil }
                if let id = n as? UInt64 ?? (n as? NSNumber)?.uint64Value { return timeline.first { $0.id == id }?.name ?? "#\(id)" }
                return "\(n)"
            }
            let why = (failing.first?["error"] as? String).map(Self.rebuildError) ?? ""
            message = "Con este cambio ya no se pueden recalcular: \(names.joined(separator: ", ")). \(why) Deshacer lo devuelve."
        }
        loadEdit(id: edit.id, name: edit.name, kind: edit.kind)
    }

    func closeFeatureEdit() {
        featureEdit = nil
        featureInputEntry = nil
    }

    static let operations = ["new_body", "join", "cut", "intersect"]
    static func operationTitle(_ op: String) -> String {
        switch op {
        case "new_body": "Nuevo"
        case "join": "Unir"
        case "cut": "Restar"
        case "intersect": "Intersecar"
        default: op
        }
    }

    /// The engine's error, said so a person knows what happened.
    static func rebuildError(_ error: String) -> String {
        "No se pudo recalcular: \(error)"
    }

    /// Spanish names for the engine's input labels; anything else keeps its own.
    static func inputTitle(_ label: String) -> String {
        let names: [String: String] = [
            "Distance": "Distancia", "Distance 2": "Distancia 2", "Second distance": "Segunda distancia",
            "Radius": "Radio", "Angle": "Ángulo", "Thickness": "Espesor", "Count": "Copias",
            "Spacing": "Espaciado", "Total": "Total", "Diameter": "Diámetro", "Depth": "Profundidad",
            "Length": "Largo", "Width": "Ancho", "Height": "Alto", "Taper": "Inclinación",
            "Draft angle": "Ángulo de desmoldeo", "Offset": "Desfase", "Scale": "Escala",
            "Factor": "Factor", "Pitch": "Paso", "Twist": "Giro", "Major radius": "Radio mayor",
            "Minor radius": "Radio menor", "Top radius": "Radio superior", "Bottom radius": "Radio inferior",
            "Count 2": "Copias 2", "Spacing 2": "Espaciado 2", "Turns": "Vueltas",
        ]
        return names[label] ?? label
    }
}

// MARK: - Modelling tools (kept in this file: the Xcode project lists files one by one)


/// The modelling tools, each with a panel of its own (UI/ToolPanels.swift).
enum ToolKind: String, CaseIterable, Identifiable {
    case extrude, revolve, fillet, chamfer, shell, offsetFace
    case move, rotate, scale, mirror, patternLinear, patternCircular
    case sketchPatternLinear, sketchPatternCircular
    case union, subtract, intersect
    case box, cylinder, sphere, cone, torus
    case constructPlane, constructAxis, constructPoint
    case sweep, loft
    case splitBody, splitFace, replaceFace, edgeOffset
    case align, draft, hole, thread
    var id: String { rawValue }

    /// Dividir cuerpo, dividir cara, reemplazar cara y desfase de arista: faces, edges and a
    /// cutting plane, face or sketch line, tapped one after another.
    var isFaceTool: Bool { [.splitBody, .splitFace, .replaceFace, .edgeOffset, .align, .draft, .hole, .thread].contains(self) }
    /// Face tools that work on one face at a time: a new tap replaces it.
    var takesOneFace: Bool { [.replaceFace, .edgeOffset, .align, .hole].contains(self) }

    /// Barrido and Recubrir: built from figures, faces and curves tapped one after another.
    var isGuided: Bool { self == .sweep || self == .loft }

    /// Caja, cilindro, esfera, cono y toroide: a body placed on the grid or on a face.
    var isPrimitive: Bool { [.box, .cylinder, .sphere, .cone, .torus].contains(self) }
    /// Planes, axes and points of construction, from the references tapped.
    var isConstruct: Bool { [.constructPlane, .constructAxis, .constructPoint].contains(self) }

    /// Patterns of sketch curves and points (engine sketch.pattern.*) rather than 3D bodies.
    var isSketchPattern: Bool { self == .sketchPatternLinear || self == .sketchPatternCircular }
    var isSolidPattern: Bool { self == .patternLinear || self == .patternCircular }
    var isPattern: Bool { isSketchPattern || isSolidPattern }
    var isCircularPattern: Bool { self == .patternCircular || self == .sketchPatternCircular }
    var isLinearPattern: Bool { self == .patternLinear || self == .sketchPatternLinear }

    /// The modelling tools in the left bar; the rest live in the menus and the context menu.
    static let rail: [ToolKind] = [.extrude, .revolve, .fillet, .chamfer, .shell]

    var title: String {
        switch self {
        case .extrude: "Extruir"
        case .revolve: "Revolución"
        case .fillet: "Redondear"
        case .chamfer: "Chaflán"
        case .shell: "Vaciar"
        case .offsetFace: "Desfasar cara"
        case .move: "Mover/Rotar"
        case .rotate: "Girar en 3D"
        case .scale: "Escalar"
        case .mirror: "Simetría"
        case .patternLinear, .sketchPatternLinear: "Patrón lineal"
        case .patternCircular, .sketchPatternCircular: "Patrón circular"
        case .union: "Unión"
        case .subtract: "Restar"
        case .intersect: "Intersecar"
        case .box: "Caja"
        case .cylinder: "Cilindro"
        case .sphere: "Esfera"
        case .cone: "Cono"
        case .torus: "Toroide"
        case .constructPlane: "Plano de construcción"
        case .constructAxis: "Eje de construcción"
        case .constructPoint: "Punto de construcción"
        case .sweep: "Barrido"
        case .loft: "Recubrir"
        case .splitBody: "Dividir cuerpo"
        case .splitFace: "Dividir cara"
        case .replaceFace: "Reemplazar cara"
        case .edgeOffset: "Desfase de arista"
        case .align: "Alinear"
        case .draft: "Desmoldeo"
        case .hole: "Agujero"
        case .thread: "Rosca"
        }
    }

    var symbol: String {
        switch self {
        case .extrude: "square.stack.3d.up"
        case .revolve: "arrow.triangle.2.circlepath"
        case .fillet: "rectangle.roundedtop"
        case .chamfer: "pentagon"
        case .shell: "cube.transparent"
        case .offsetFace: "square.stack"
        case .move: "move.3d"
        case .rotate: "rotate.3d"
        case .scale: "arrow.up.left.and.arrow.down.right"
        case .mirror: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .patternLinear, .sketchPatternLinear: "square.grid.3x1.below.line.grid.1x2"
        case .patternCircular, .sketchPatternCircular: "circle.grid.cross"
        case .union: "square.fill.on.square.fill"
        case .subtract: "square.on.square.dashed"
        case .intersect: "square.on.square.intersection.dashed"
        case .box: "cube"
        case .cylinder: "cylinder"
        case .sphere: "globe"
        case .cone: "cone"
        case .torus: "smallcircle.circle"
        case .constructPlane: "square.3.layers.3d"
        case .constructAxis: "line.diagonal"
        case .constructPoint: "smallcircle.filled.circle"
        case .sweep: "point.topleft.down.to.point.bottomright.filled.curvepath"
        case .loft: "square.stack.3d.forward.dottedline"
        case .splitBody: "rectangle.split.2x1"
        case .splitFace: "rectangle.split.1x2"
        case .replaceFace: "rectangle.2.swap"
        case .edgeOffset: "square.on.square.dashed"
        case .align: "align.horizontal.center"
        case .draft: "trapezoid.and.line.vertical"
        case .hole: "circle.circle"
        case .thread: "screwdriver"
        }
    }

    var command: String {
        switch self {
        case .extrude: "solid.extrude"
        case .revolve: "solid.revolve"
        case .fillet: "solid.fillet"
        case .chamfer: "solid.chamfer"
        case .shell: "solid.shell"
        case .offsetFace: "solid.offset_face"
        case .move, .rotate: "solid.move"
        case .scale: "solid.scale"
        case .mirror: "solid.mirror"
        case .patternLinear: "solid.pattern.rectangular"
        case .patternCircular: "solid.pattern.circular"
        case .sketchPatternLinear: "sketch.pattern.rectangular"
        case .sketchPatternCircular: "sketch.pattern.circular"
        case .union, .subtract, .intersect: "solid.combine"
        case .box: "solid.box"
        case .cylinder: "solid.cylinder"
        case .sphere: "solid.sphere"
        case .cone: "solid.cone"
        case .torus: "solid.torus"
        case .constructPlane: "construct.plane"
        case .constructAxis: "construct.axis"
        case .constructPoint: "construct.point"
        case .sweep: "solid.sweep"
        case .loft: "solid.loft"
        case .splitBody: "solid.split_body"
        case .splitFace: "solid.split_face"
        case .replaceFace: "solid.replace_face"
        case .edgeOffset: "surface.offset_curve"
        case .align: "solid.align"
        case .draft: "solid.draft"
        case .hole: "solid.hole"
        case .thread: "solid.thread"
        }
    }

    /// What has to be picked first, in words.
    var needs: String {
        switch self {
        case .extrude: "un boceto con una figura cerrada, o una cara plana"
        case .revolve: "un boceto con una figura cerrada"
        case .fillet, .chamfer: "una o más aristas"
        case .shell: "las caras que quieres abrir (o ninguna, para un sólido hueco cerrado)"
        case .offsetFace: "una o más caras"
        case .move, .mirror, .patternLinear, .patternCircular: "un cuerpo (o una cara o arista suya)"
        case .scale: "un cuerpo (o una cara o arista suya) o un boceto"
        case .rotate: "un cuerpo (o una cara o arista suya) o un boceto"
        case .sketchPatternLinear, .sketchPatternCircular: "uno o más objetos del boceto (círculos, líneas, arcos…)"
        case .union, .subtract, .intersect: "dos o más cuerpos: el primero es el que se queda"
        case .box, .cylinder, .sphere, .cone, .torus: "un punto de la cuadrícula o de una cara"
        case .constructPlane: "una cara plana, un plano, una arista o puntos"
        case .constructAxis: "una arista, una cara redonda, dos puntos o dos planos"
        case .constructPoint: "una esquina, una arista, un círculo o planos"
        case .sweep: "una figura cerrada o una cara plana, y después las líneas o aristas de su recorrido"
        case .loft: "dos o más figuras cerradas o caras planas, en orden"
        case .splitBody: "un cuerpo, y después un plano, una cara o una línea de boceto que lo corte"
        case .splitFace: "una o más caras, y después un plano, una cara o un boceto que las corte"
        case .replaceFace: "una cara plana, y después el plano o la cara paralela donde llevarla"
        case .edgeOffset: "una cara y una arista suya"
        case .align: "una cara del cuerpo que se mueve, y después la cara o el plano donde va"
        case .draft: "las caras que se inclinan"
        case .hole: "el punto de una cara donde va el agujero"
        case .thread: "una cara redonda (un eje o un agujero)"
        }
    }

    /// Tools that work on whole bodies.
    var onBodies: Bool {
        switch self {
        case .move, .rotate, .scale, .mirror, .patternLinear, .patternCircular, .union, .subtract, .intersect: true
        default: false
        }
    }
}

enum WorldAxis: String, CaseIterable, Identifiable {
    case x = "X", y = "Y", z = "Z"
    var id: String { rawValue }
    var vector: [Double] {
        switch self {
        case .x: [1, 0, 0]
        case .y: [0, 1, 0]
        case .z: [0, 0, 1]
        }
    }
}

enum MirrorPlane: String, CaseIterable, Identifiable {
    case yz = "YZ", xz = "XZ", xy = "XY"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .yz: "YZ (izquierda/derecha)"
        case .xz: "XZ (delante/detrás)"
        case .xy: "XY (arriba/abajo)"
        }
    }
}

enum RevolveAxis: String, CaseIterable, Identifiable {
    case sketchX = "x", sketchY = "y", worldX = "X", worldY = "Y", worldZ = "Z", pickedEdge = "edge"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sketchX: "Eje x del boceto"
        case .sketchY: "Eje y del boceto"
        case .worldX: "Eje X"
        case .worldY: "Eje Y"
        case .worldZ: "Eje Z"
        case .pickedEdge: "Arista seleccionada"
        }
    }
}

/// What sets the copies along a pattern direction or around a circle: the gap between
/// neighbours (Separación) or the span from the original to the last copy (Total).
enum PatternMeasureMode: String, CaseIterable, Identifiable {
    case spacing, total
    var id: String { rawValue }
    var title: String { self == .spacing ? "Separación" : "Total" }
}

/// How a circular pattern orients its copies: Girado turns each copy about its own centre as it
/// goes around; Uniforme only moves them around the centre, keeping the original orientation.
enum PatternOrientation: String, CaseIterable, Identifiable {
    case uniform, rotated
    var id: String { rawValue }
    var title: String { self == .uniform ? "Uniforme" : "Girado" }
}

/// A pattern value being typed with the calculator.
enum PatternEntry: Equatable {
    case angle, quantity, distance
    case quantity2, distance2
}

enum ShellDirection: String, CaseIterable, Identifiable {
    case inside, outside, both
    var id: String { rawValue }
    var title: String {
        switch self {
        case .inside: "Hacia dentro"
        case .outside: "Hacia fuera"
        case .both: "Ambos lados"
        }
    }
}

/// A face or edge picked on the model for a circular pattern's centre of rotation. The engine
/// follows that geometry's own axis (a straight/circular edge, or a cylinder/cone/torus face).
struct PatternCenterRef: Equatable {
    enum Kind { case face, edge }
    let kind: Kind
    let body: String
    let point: [Double]
}

/// A value of a primitive or a construction tool, typed with the calculator.
enum ToolField: String, Identifiable {
    case length, width, height, radius, topRadius, tube, offset, angle, position, twist, endScale, edgeDistance
    case draftAngle, holeDiameter, holeDepth
    var id: String { rawValue }

    func title(_ kind: ToolKind) -> String {
        switch self {
        case .length: "Largo (X)"
        case .width: "Ancho (Y)"
        case .height: kind == .box ? "Alto (Z)" : "Altura"
        case .radius: kind == .torus ? "Radio del anillo" : "Radio"
        case .topRadius: "Radio de arriba"
        case .tube: "Radio del tubo"
        case .offset: "Desfase"
        case .angle: "Ángulo"
        case .position: "Posición en la arista"
        case .twist: "Giro a lo largo"
        case .endScale: "Escala al final"
        case .edgeDistance: "Distancia"
        case .draftAngle: "Ángulo"
        case .holeDiameter: "Diámetro"
        case .holeDepth: "Profundidad"
        }
    }

    var unit: String {
        switch self {
        case .angle, .twist, .draftAngle: "°"
        case .position: ""
        case .endScale: "×"
        default: "mm"
        }
    }

    var hint: String {
        switch self {
        case .offset: "Milímetros desde la referencia. Negativo va hacia el otro lado."
        case .angle: "Grados que gira el plano sobre la línea."
        case .position: "De 0 (un extremo) a 1 (el otro); 0,5 es la mitad."
        case .topRadius: "0 acaba en punta."
        case .twist: "Grados que gira la figura de un extremo al otro del recorrido; 0 no gira."
        case .endScale: "Tamaño de la figura al final: 1 igual, 0,5 la mitad, 2 el doble."
        case .edgeDistance: "Milímetros desde la arista, medidos sobre la cara."
        case .draftAngle: "Grados que se inclinan las caras respecto a la dirección de desmoldeo."
        case .holeDepth: "Milímetros desde la cara; 0 atraviesa todo el cuerpo."
        default: "Milímetros."
        }
    }

    /// The fields each tool shows.
    static func fields(_ tool: ToolState) -> [ToolField] {
        switch tool.kind {
        case .box: [.length, .width, .height]
        case .cylinder: [.radius, .height]
        case .cone: [.radius, .topRadius, .height]
        case .sphere: [.radius]
        case .torus: [.radius, .tube]
        case .sweep: [.twist, .endScale]
        case .loft, .splitBody, .splitFace, .replaceFace: []
        case .edgeOffset: [.edgeDistance]
        case .draft: [.draftAngle]
        case .hole: tool.holeThread.isEmpty ? [.holeDiameter, .holeDepth] : [.holeDepth]
        case .align, .thread: []
        default:
            switch tool.constructValue {
            case .offset?: [.offset]
            case .angle?: [.angle]
            case .position?: [.position]
            case nil: []
            }
        }
    }

    func value(_ t: ToolState) -> Double {
        switch self {
        case .length: t.boxSize.x
        case .width: t.boxSize.y
        case .height: t.kind == .box ? t.boxSize.z : t.primitiveHeight
        case .radius: t.primitiveRadius
        case .topRadius: t.topRadius
        case .tube: t.tubeRadius
        case .offset: t.constructOffset
        case .angle: t.constructAngle
        case .position: t.constructPosition
        case .twist: t.sweepTwist
        case .endScale: t.sweepScale
        case .edgeDistance: t.edgeOffsetDistance
        case .draftAngle: t.draftAngle
        case .holeDiameter: t.holeDiameter
        case .holeDepth: t.holeDepth
        }
    }

    /// Sets it if it can take `v`; false otherwise.
    @discardableResult
    func set(_ v: Double, on t: inout ToolState) -> Bool {
        switch self {
        case .offset: t.constructOffset = v
        case .angle: t.constructAngle = v
        case .twist:
            guard abs(v) <= 1440 else { return false }
            t.sweepTwist = v
        case .endScale:
            guard v >= 0.01, v <= 100 else { return false }
            t.sweepScale = v
        case .topRadius:
            guard v >= 0 else { return false }
            t.topRadius = v
        case .position:
            guard v >= 0, v <= 1 else { return false }
            t.constructPosition = v
        case .draftAngle:
            guard abs(v) > 0, abs(v) < 89 else { return false }
            t.draftAngle = v
        case .holeDepth:
            guard v >= 0 else { return false }
            t.holeDepth = v
        default:
            guard v > 0 else { return false }
            switch self {
            case .length: t.boxSize.x = v
            case .width: t.boxSize.y = v
            case .height: if t.kind == .box { t.boxSize.z = v } else { t.primitiveHeight = v }
            case .radius: t.primitiveRadius = v
            case .edgeDistance: t.edgeOffsetDistance = v
            case .holeDiameter: t.holeDiameter = v
            default: t.tubeRadius = v
            }
        }
        return true
    }
}

/// What a primitive does with the body it is placed on.
enum PrimitiveOperation: String, CaseIterable, Identifiable {
    case new, join, cut
    var id: String { rawValue }
    var title: String {
        switch self {
        case .new: "Cuerpo nuevo"
        case .join: "Unir"
        case .cut: "Restar"
        }
    }
}

/// A figure a sweep or loft is made from: a closed region of a sketch, or a planar face.
enum FeatureSection: Equatable {
    case region(sketch: UInt64, name: String, index: Int, curves: [String])
    case face(point: SIMD3<Double>, normal: SIMD3<Double>, body: String)

    var title: String {
        switch self {
        case .region(_, let name, _, _): "Figura de \(name)"
        case .face(_, _, let body): "Cara de \(body)"
        }
    }

    var symbol: String {
        switch self {
        case .region: "pencil.and.outline"
        case .face: "square.fill"
        }
    }

    var body: String? {
        if case .face(_, _, let b) = self { return b }
        return nil
    }

    func same(_ o: FeatureSection) -> Bool {
        switch (self, o) {
        case let (.region(a, _, i, _), .region(b, _, j, _)): a == b && i == j
        case let (.face(p, _, _), .face(q, _, _)): simd_distance(p, q) < 0.5
        default: false
        }
    }
}

/// A face tapped for a face tool.
struct FacePick: Equatable {
    let body: String
    let point: SIMD3<Double>
    let normal: SIMD3<Double>
    func same(_ o: FacePick) -> Bool { body == o.body && simd_distance(point, o.point) < 1e-6 }
}

/// What splits a body or faces, or where a replaced face goes: an origin or construction
/// plane, a face of a body (its surface extended), or lines of a sketch.
enum Cutter: Equatable {
    case plane(String)
    case face(body: String, point: SIMD3<Double>, normal: SIMD3<Double>)
    case sketch(id: UInt64, name: String, curves: [String])

    var title: String {
        switch self {
        case .plane(let name): "Plano \(name)"
        case .face(let body, _, _): "Cara de \(body)"
        case .sketch(_, let name, let curves):
            curves.isEmpty ? "Boceto \(name)" : curves.count > 1 ? "\(curves.count) líneas de \(name)" : "Línea de \(name)"
        }
    }
    var symbol: String {
        switch self {
        case .plane: "square.3.layers.3d"
        case .face: "square.fill"
        case .sketch: "pencil.and.outline"
        }
    }
}

/// A piece of a sweep's path: a curve of a sketch, or an edge of a body.
enum PathPiece: Equatable {
    case curve(sketch: UInt64, name: String, id: String)
    case edge(body: String, point: SIMD3<Double>)

    func same(_ o: PathPiece) -> Bool {
        switch (self, o) {
        case let (.curve(a, _, i), .curve(b, _, j)): a == b && i == j
        case let (.edge(a, p), .edge(b, q)): a == b && simd_distance(p, q) < 0.5
        default: false
        }
    }
}

/// How a sweep's profile turns along the path.
enum SweepOrientation: String, CaseIterable, Identifiable {
    case perpendicular, parallel
    var id: String { rawValue }
    var title: String {
        switch self {
        case .perpendicular: "Gira con el recorrido"
        case .parallel: "Sin girar"
        }
    }
}

/// Something a construction plane, axis or point is built from, as tapped.
enum ConstructRef: Equatable {
    /// An origin plane (XY, XZ, YZ) or axis (X, Y, Z).
    case origin(String)
    case face(point: SIMD3<Double>, normal: SIMD3<Double>)
    case edge(SIMD3<Double>)
    case vertex(SIMD3<Double>)
    /// A construction plane, axis or point already made, by name.
    case item(name: String, kind: String)

    /// As `construct.plane|axis|point` take it in `refs`.
    var json: Any {
        switch self {
        case .origin(let n): n
        case .face(let p, _): ["face": [p.x, p.y, p.z]]
        case .edge(let p): ["edge": [p.x, p.y, p.z]]
        case .vertex(let p): ["vertex": [p.x, p.y, p.z]]
        case .item(let n, _): n
        }
    }

    var title: String {
        switch self {
        case .origin(let n): n.count == 2 ? "Plano \(n)" : "Eje \(n)"
        case .face: "Cara"
        case .edge: "Arista"
        case .vertex: "Punto"
        case .item(let n, _): n
        }
    }

    var symbol: String {
        switch self {
        case .origin(let n): n.count == 2 ? "square.3.layers.3d" : "line.diagonal"
        case .face: "square.fill"
        case .edge: "line.diagonal"
        case .vertex: "smallcircle.filled.circle"
        case .item(_, let k): k == "plane" ? "square.3.layers.3d" : (k == "axis" ? "line.diagonal" : "smallcircle.filled.circle")
        }
    }

    /// A plane a new plane can be offset from: a flat face, an origin or construction plane.
    var isPlanar: Bool {
        switch self {
        case .origin(let n): n.count == 2
        case .face: true
        case .item(_, let k): k == "plane"
        default: false
        }
    }

    /// A line a plane can turn about: an edge, an origin or construction axis.
    var isLine: Bool {
        switch self {
        case .origin(let n): n.count == 1
        case .edge: true
        case .item(_, let k): k == "axis"
        default: false
        }
    }
}

/// The value a construction tool asks for with its references.
enum ConstructValue {
    case offset, angle, position
    var title: String {
        switch self {
        case .offset: "Desfase"
        case .angle: "Ángulo"
        case .position: "Posición en la arista"
        }
    }
}

/// An open tool: its values and what it works on. Building the command from it is pure, so the
/// same parameters drive the live preview and the final run.
struct ToolState: Equatable {
    var kind: ToolKind
    var distance: Double = 10
    var angle: Double = 360
    var radius: Double = 2
    var thickness: Double = 2
    var cut = false
    var flipped = false
    var symmetric = false
    /// Extrude: the side walls' draft angle in degrees (positive: the far end is larger).
    var taper: Double = 0
    var axis: RevolveAxis = .sketchY
    var shellDirection: ShellDirection = .inside
    // Move/Rotate
    var translate: SIMD3<Double> = .zero
    var rotation: Double = 0
    var rotationAxis: WorldAxis = .z
    // Scale
    var factor: Double = 1.5
    /// Off: a factor per axis (X, Y, Z for bodies; the sketch's x and y for a sketch).
    var scaleUniform = true
    var scaleFactors: SIMD3<Double> = [1, 1, 1]
    /// Scale from the world origin (a sketch: its own origin) instead of the object's middle.
    var scaleAboutOrigin = false
    // Mirror
    var mirrorPlane: MirrorPlane = .yz
    var keepOriginal = true
    var joinResult = false
    // Patterns
    /// Copies besides the original (the engine's count is this plus one).
    var count: Int = 2
    /// Direction 1 distance (a gap in Separación mode, the first-to-last span in Total mode).
    var spacing: Double = 20
    /// Direction 1 axis for a linear pattern.
    var patternAxis1: WorldAxis = .x
    var patternDistanceMode: PatternMeasureMode = .spacing
    /// Optional second linear direction.
    var patternSecondDirection = false
    var patternAxis2: WorldAxis = .y
    /// Copies besides the original along the second direction.
    var count2: Int = 1
    var spacing2: Double = 20
    var patternDistanceMode2: PatternMeasureMode = .spacing
    /// Circular pattern: total angle or angle between neighbours, around `patternAxis` through
    /// `patternCenter`.
    var patternAngleMode: PatternMeasureMode = .total
    var patternAxis: WorldAxis = .z
    /// Direction sign for circular patterns (tapping the active axis arrow flips it).
    var patternReversed = false
    /// Orientation of circular copies: Girado turns them, Uniforme keeps them as drawn.
    var patternOrientation: PatternOrientation = .rotated
    /// Centre of rotation: world coordinates for solid patterns (the draggable point),
    /// sketch coordinates [x,y] for sketch patterns.
    var patternCenter: SIMD3<Double> = .zero
    /// Optional face/edge reference from earlier builds (kept for command compatibility).
    var patternCenterRef: PatternCenterRef?
    /// Join the copies where they touch or overlap (Resultado: Unir) instead of new bodies.
    var patternJoin = false
    // Union/subtract/intersect
    var keepTools = false
    // Primitives: sizes, and where they stand (on the grid, or on a face of `primitiveBody`).
    /// Caja: length (x), width (y), height (z).
    var boxSize: SIMD3<Double> = [20, 20, 20]
    /// Cylinder, cone and sphere radius; the torus's major radius.
    var primitiveRadius: Double = 10
    /// Cone: the top's radius (0 ends in a point).
    var topRadius: Double = 0
    var primitiveHeight: Double = 20
    /// Torus: the tube's radius.
    var tubeRadius: Double = 3
    /// The point it stands on, and the way up from there (the face's normal, or +Z).
    var primitiveBase: SIMD3<Double> = .zero
    var primitiveUp: SIMD3<Double> = [0, 0, 1]
    var primitiveBody: String?
    var primitiveOperation: PrimitiveOperation = .new
    // Construction
    var constructRefs: [ConstructRef] = []
    /// Barrido: the figure, its path, and how it goes along it.
    var sweepProfile: FeatureSection?
    var sweepPath: [PathPiece] = []
    var sweepOrientation: SweepOrientation = .perpendicular
    /// Degrees the figure turns over the whole path.
    var sweepTwist: Double = 0
    /// The figure's size at the end, against its size at the start.
    var sweepScale: Double = 1
    /// Recubrir: the figures, in order.
    var loftSections: [FeatureSection] = []
    /// Every body when the tool opened: what joining or cutting works on when no face says.
    var guidedBodies: [String] = []
    /// Dividir cuerpo: the body. Dividir/reemplazar cara and desfase de arista: the faces.
    var faceBody: String?
    var facePicks: [FacePick] = []
    /// What splits (a plane, a face, sketch lines), or where a replaced face goes.
    var cutter: Cutter?
    /// Desfase de arista: the edge (a point on it) and how far into the face.
    var offsetEdge: SIMD3<Double>?
    var edgeOffsetDistance: Double = 2
    /// Desmoldeo: degrees the faces lean.
    var draftAngle: Double = 3
    /// Agujero: plain (a diameter) or tapped (a thread such as "M4"); depth 0 goes through.
    var holeDiameter: Double = 5
    var holeDepth: Double = 0
    var holeThread: String = ""
    /// Rosca: cut into the body (for printing), or only listed.
    var threadModeled: Bool = true
    /// Alinear: the faces meet (false) or point the same way (true).
    var alignFlip: Bool = false
    /// Alinear: only bring the face into the target's plane (no resting on it, no centring).
    var alignOnlyPlane: Bool = false
    /// Alinear: the moving face was chosen by the app (it follows the target), not tapped.
    var alignAutoFace: Bool = false

    /// The body a guided tool joins or cuts: the one under a face it uses, else all.
    var guidedTargets: [String] {
        let faces = (kind == .sweep ? [sweepProfile].compactMap { $0 } : loftSections).compactMap(\.body)
        return faces.isEmpty ? guidedBodies : Array(Set(faces)).sorted()
    }
    var constructOffset: Double = 10
    var constructAngle: Double = 45
    /// Along an edge, 0…1.
    var constructPosition: Double = 0.5

    /// The value the references call for: an offset from one plane, an angle about a line, a
    /// place along one edge; nil when they fix it alone (a midplane, three points…).
    var constructValue: ConstructValue? {
        let r = constructRefs
        switch kind {
        case .constructPlane:
            if r.count == 1, r[0].isPlanar { return .offset }
            if r.count == 1, r[0].isLine { return .angle }
            if r.count == 2, r.contains(where: \.isLine), r.contains(where: \.isPlanar) { return .angle }
            return nil
        case .constructPoint:
            if r.count == 1, case .edge = r[0] { return .position }
            return nil
        default: return nil
        }
    }

    /// Which way the primitive grows from its base: out of the face, or into it when it cuts.
    var primitiveGrowth: SIMD3<Double> {
        let up = simd_normalize(primitiveUp)
        return primitiveOperation == .cut && primitiveBody != nil ? -up : up
    }

    /// Which of the box's sizes (0 length, 1 width, 2 height) runs up from its base: its arrow
    /// drags that one.
    var boxUpAxis: Int {
        let u = simd_abs(primitiveUp)
        return u.x >= u.y && u.x >= u.z ? 0 : (u.y >= u.z ? 1 : 2)
    }

    /// The size along `up` of the primitive, so it stands on its base instead of sinking in.
    private var primitiveRise: Double {
        switch kind {
        case .box:
            let u = simd_normalize(primitiveUp)
            return abs(u.x) * boxSize.x + abs(u.y) * boxSize.y + abs(u.z) * boxSize.z
        case .sphere: return 2 * primitiveRadius
        case .torus: return 2 * tubeRadius
        default: return primitiveHeight
        }
    }

    /// The sketch curves/points a sketch pattern works on: the picked sketch selection, or the
    /// curves of the picked profile/sketch in the main selection.
    static func sketchPatternEntities(selection: [Selection], target: SketchLayer?, sketchEntities: [String]) -> [String] {
        var ids = sketchEntities
        if ids.isEmpty, let target {
            let fromProfiles = selection.compactMap { s -> [String]? in
                if case .profile(_, _, _, let curves) = s { return curves }
                return nil
            }.flatMap { $0 }
            if !fromProfiles.isEmpty {
                ids = fromProfiles
            } else if selection.contains(where: { s in
                if case .sketch(let id, _) = s { return id == target.id }
                return false
            }) {
                ids = target.curves
            }
        }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// The total angular span (or spacing) for circular patterns and the step between copies.
    private func circularStep() -> Result<Double, ToolProblem> {
        guard count >= 1 else { return .failure(.value("Hace falta 1 copia o más.")) }
        guard angle > 0, angle <= 360 else { return .failure(.value("El ángulo va de 0 a 360°.")) }
        let step: Double
        if patternAngleMode == .spacing {
            let total = angle * Double(count)
            // At exactly 360° the last copy lands on the original.
            guard total < 360 - 1e-6 else {
                return .failure(.value("Con ese ángulo entre copias y esa cantidad, la última copia llega a 360° o más."))
            }
            step = angle
        } else {
            let full = abs(angle - 360) < 1e-6
            step = full ? angle / Double(count + 1) : angle / Double(count)
        }
        return .success(patternReversed ? -step : step)
    }

    /// Uniform solid circular pattern: copies moved around the centre without turning, one
    /// `solid.move` copy command per instance. `anchor` is the selected bodies' centre.
    func uniformCircularCommands(bodies: [String], anchor: SIMD3<Double>) -> Result<[(String, [String: Any])], ToolProblem> {
        guard !bodies.isEmpty else { return .failure(.pick("Selecciona un cuerpo.")) }
        guard case .success(let step) = circularStep() else { return .failure(circularStepFailure()) }
        let axis = patternAxis.vector
        let a = simd_normalize(SIMD3<Double>(axis[0], axis[1], axis[2]))
        let rel = anchor - patternCenter
        var out: [(String, [String: Any])] = []
        for i in 1...count {
            let q = simd_quatd(angle: step * Double(i) * .pi / 180, axis: a)
            let delta = q.act(rel) - rel
            out.append(("solid.move", ["bodies": bodies,
                                       "translate": [delta.x, delta.y, delta.z],
                                       "copy": true]))
        }
        return .success(out)
    }

    private func circularStepFailure() -> ToolProblem {
        if case .failure(let p) = circularStep() { return p }
        return .value("No se pudo calcular el ángulo.")
    }

    /// Uniform sketch circular pattern: copies translated around the centre without turning.
    func uniformSketchCommands(selection: [Selection], target: SketchLayer?,
                               sketchEntities: [String], anchor: SIMD2<Double>) -> Result<[(String, [String: Any])], ToolProblem> {
        guard let target else { return .failure(.pick("Selecciona un objeto de un boceto.")) }
        let ids = Self.sketchPatternEntities(selection: selection, target: target, sketchEntities: sketchEntities)
        guard !ids.isEmpty else { return .failure(.pick("Selecciona un círculo, una línea u otro objeto del boceto.")) }
        guard case .success(let step) = circularStep() else { return .failure(circularStepFailure()) }
        let center = SIMD2<Double>(patternCenter.x, patternCenter.y)
        let rel = anchor - center
        var out: [(String, [String: Any])] = []
        for i in 1...count {
            let a = step * Double(i) * .pi / 180
            let rotated = SIMD2<Double>(rel.x * cos(a) - rel.y * sin(a), rel.x * sin(a) + rel.y * cos(a))
            let delta = rotated - rel
            out.append(("sketch.move", ["sketch": target.id, "entities": ids,
                                        "translate": [delta.x, delta.y], "copy": true]))
        }
        return .success(out)
    }

    /// The command and its parameters for the current selection, or why it can't run yet.
    func command(selection: [Selection], target: SketchLayer?, bodies: [String] = [],
                 centre: SIMD3<Double>? = nil, onlyBody: String? = nil,
                 sketchEntities: [String] = []) -> Result<(String, [String: Any]), ToolProblem> {
        let faces = selection.compactMap { s -> [Double]? in
            if case .face(_, _, let p, _) = s { return [p.x, p.y, p.z] }
            return nil
        }
        let edges = selection.compactMap { s -> [Double]? in
            if case .edge(_, let p) = s { return [p.x, p.y, p.z] }
            return nil
        }
        /// The body every picked face or edge is on, when they share one: named, so a point on
        /// an edge two bodies share (or a hidden body under it) is not refused or misread.
        let pickedBody: String? = {
            let owners = Set(selection.compactMap { s -> String? in
                switch s {
                case .face(let b, _, _, _), .edge(let b, _): b
                default: nil
                }
            })
            return owners.count == 1 ? owners.first : nil
        }()
        var p: [String: Any] = [:]
        switch kind {
        case .extrude:
            guard distance > 0 else { return .failure(.value("La distancia tiene que ser mayor que 0.")) }
            p["distance"] = distance
            if !faces.isEmpty {
                // Push/pull: extrude the picked planar faces themselves, into the body they are
                // on, so the body grows (or, cutting, shrinks) instead of a new one appearing.
                if faces.count == 1 { p["face"] = faces[0] } else { p["faces"] = faces }
                let owners = selection.compactMap { s -> String? in
                    if case .face(let b, _, _, _) = s { return b }
                    return nil
                }
                if let body = owners.first {
                    p["face_body"] = body
                    p["targets"] = Array(Set(owners))
                }
                p["operation"] = cut ? "cut" : "join"
            } else if let target {
                guard target.profiles > 0 else { return .failure(.pick("«\(target.name)» no tiene una figura cerrada.")) }
                p["sketch"] = target.id
                if let regions = Self.regions(selection, of: target) { p["profiles"] = regions }
                // From a sketch: a new body of its own unless cutting into an existing one.
                p["operation"] = cut ? "cut" : "new"
            } else {
                return .failure(.pick("Selecciona \(kind.needs)."))
            }
            if symmetric { p["direction"] = "symmetric" } else if flipped { p["direction"] = "negative" }
            if abs(taper) >= 0.01 {
                guard abs(taper) < 89 else { return .failure(.value("El ángulo tiene que estar entre −89° y 89°.")) }
                p["taper"] = "\(taper)deg"
            }
        case .revolve:
            guard let target else { return .failure(.pick("Selecciona \(kind.needs).")) }
            guard target.profiles > 0 else { return .failure(.pick("«\(target.name)» no tiene una figura cerrada.")) }
            guard angle > 0, angle <= 360 else { return .failure(.value("El ángulo va de 0 a 360°.")) }
            p["sketch"] = target.id
            if let regions = Self.regions(selection, of: target) { p["profiles"] = regions }
            if axis == .pickedEdge {
                guard let e = edges.first else { return .failure(.pick("Toca una arista recta para usarla de eje.")) }
                p["axis"] = ["edge": e]
            } else {
                p["axis"] = axis.rawValue
            }
            p["angle"] = "\(angle) deg"
            if symmetric { p["direction"] = "symmetric" }
            // A new body unless cutting into an existing one; explicit so it does not
            // depend on the engine's default operation.
            p["operation"] = cut ? "cut" : "new"
        case .fillet:
            guard !edges.isEmpty else { return .failure(.pick("Selecciona \(kind.needs).")) }
            guard radius > 0 else { return .failure(.value("El radio tiene que ser mayor que 0.")) }
            p["edges"] = edges
            p["radius"] = radius
            if let pickedBody { p["body"] = pickedBody }
        case .chamfer:
            guard !edges.isEmpty else { return .failure(.pick("Selecciona \(kind.needs).")) }
            guard distance > 0 else { return .failure(.value("La distancia tiene que ser mayor que 0.")) }
            p["edges"] = edges
            p["distance"] = distance
            if let pickedBody { p["body"] = pickedBody }
        case .shell:
            guard thickness > 0 else { return .failure(.value("El espesor tiene que ser mayor que 0.")) }
            p["faces"] = faces
            p["thickness"] = thickness
            p["direction"] = shellDirection.rawValue
            if let pickedBody {
                p["body"] = pickedBody
            } else if faces.isEmpty {
                // No face to open: a closed hollow body, the one picked or the only one.
                guard let body = bodies.count == 1 ? bodies[0] : onlyBody else {
                    return .failure(.pick("Toca las caras que quieres abrir, o selecciona el cuerpo que vaciar."))
                }
                p["body"] = body
            }
        case .offsetFace:
            guard !faces.isEmpty else { return .failure(.pick("Selecciona \(kind.needs).")) }
            p["faces"] = faces
            p["distance"] = distance * (flipped ? -1 : 1)
            if let pickedBody { p["body"] = pickedBody }
        case .rotate:
            // A picked sketch turns with its plane; otherwise the picked bodies turn.
            if let id = selection.compactMap(\.sketchID).first {
                guard let layer = target, layer.id == id else { return .failure(.pick("No encuentro el boceto seleccionado.")) }
                guard let turned = Self.turned(layer, by: rotation, about: rotationAxis) else {
                    return .failure(.value("Escribe un ángulo o arrastra el anillo."))
                }
                return .success(("sketch.redefine", ["sketch": id, "plane": turned.commandValue, "flip": false]))
            }
            guard !bodies.isEmpty else { return .failure(.pick("Selecciona \(kind.needs).")) }
            guard rotation != 0 else { return .failure(.value("Escribe un ángulo o arrastra el anillo.")) }
            p["bodies"] = bodies
            p["translate"] = [0, 0, 0]
            p["angle"] = "\(rotation) deg"
            p["axis"] = rotationAxis.vector
            if let centre { p["origin"] = [centre.x, centre.y, centre.z] }
        case .scale where selection.first?.sketchID != nil:
            guard let layer = target, layer.id == selection.first?.sketchID else { return .failure(.pick("No encuentro el boceto seleccionado.")) }
            guard !layer.curves.isEmpty else { return .failure(.pick("El boceto no tiene curvas que escalar.")) }
            let c = scaleAboutOrigin ? SIMD2<Double>(0, 0) : layer.plane.local(Self.centre(of: layer))
            p["sketch"] = layer.id
            p["entities"] = layer.curves
            p["center"] = [c.x, c.y]
            if scaleUniform {
                guard factor > 0, factor != 1 else { return .failure(.value("El factor tiene que ser mayor que 0 y distinto de 1.")) }
                p["factor"] = factor
            } else {
                guard scaleFactors.x > 0, scaleFactors.y > 0, scaleFactors.x != 1 || scaleFactors.y != 1 else {
                    return .failure(.value("Cada factor tiene que ser mayor que 0, y alguno distinto de 1."))
                }
                p["scale_x"] = scaleFactors.x
                p["scale_y"] = scaleFactors.y
            }
            return .success(("sketch.transform", p))
        case .sketchPatternLinear, .sketchPatternCircular:
            guard let target else { return .failure(.pick("Selecciona un objeto de un boceto.")) }
            let ids = Self.sketchPatternEntities(selection: selection, target: target, sketchEntities: sketchEntities)
            guard !ids.isEmpty else { return .failure(.pick("Selecciona un círculo, una línea u otro objeto del boceto.")) }
            p["sketch"] = target.id
            p["entities"] = ids
            let axis2D: (WorldAxis) -> [Double] = { axis in
                switch axis {
                case .x: [1, 0]
                case .y: [0, 1]
                case .z: [0, 1]
                }
            }
            if kind == .sketchPatternLinear {
                guard count >= 1, spacing > 0 else { return .failure(.value("Hace falta 1 copia o más y una distancia mayor que 0.")) }
                p["count"] = count + 1
                p["dir"] = axis2D(patternAxis1)
                if patternDistanceMode == .total {
                    p["distance1"] = "count_extent"
                    p["extent1"] = spacing
                } else {
                    p["spacing"] = spacing
                }
                if patternSecondDirection {
                    guard count2 >= 1, spacing2 > 0 else { return .failure(.value("La segunda dirección necesita 1 copia o más y una distancia mayor que 0.")) }
                    p["dir2"] = axis2D(patternAxis2)
                    p["count2"] = count2 + 1
                    if patternDistanceMode2 == .total {
                        p["distance2"] = "count_extent"
                        p["extent2"] = spacing2
                    } else {
                        p["spacing2"] = spacing2
                    }
                }
            } else {
                guard count >= 1 else { return .failure(.value("Hace falta 1 copia o más.")) }
                guard angle > 0, angle <= 360 else { return .failure(.value("El ángulo va de 0 a 360°.")) }
                p["center"] = [patternCenter.x, patternCenter.y]
                p["count"] = count + 1
                if patternReversed { p["reversed"] = true }
                if patternAngleMode == .spacing {
                    let total = angle * Double(count)
                    // A span of exactly 360° is read as a full turn shared among all, so the
                    // last copy on the original (or past it) is refused.
                    guard total < 360 - 1e-6 else {
                        return .failure(.value("Con ese ángulo entre copias y esa cantidad, la última copia llega a 360° o más."))
                    }
                    p["angle"] = "\(total) deg"
                } else {
                    p["angle"] = "\(angle) deg"
                }
            }
        case .move, .scale, .mirror, .patternLinear, .patternCircular:
            guard !bodies.isEmpty else { return .failure(.pick("Selecciona \(kind.needs).")) }
            p["bodies"] = bodies
            let origin = scaleAboutOrigin && kind == .scale ? [0.0, 0, 0] : centre.map { [$0.x, $0.y, $0.z] }
            switch kind {
            case .move:
                guard translate != .zero || rotation != 0 else { return .failure(.value("Escribe un desplazamiento o un giro.")) }
                p["translate"] = [translate.x, translate.y, translate.z]
                if rotation != 0 {
                    p["angle"] = "\(rotation) deg"
                    p["axis"] = rotationAxis.vector
                    if let origin { p["origin"] = origin } // turn about the body's own centre
                }
            case .scale:
                if scaleUniform {
                    guard factor > 0, factor != 1 else { return .failure(.value("El factor tiene que ser mayor que 0 y distinto de 1.")) }
                    p["factor"] = factor
                } else {
                    let f = scaleFactors
                    guard f.x > 0, f.y > 0, f.z > 0, f != [1, 1, 1] else {
                        return .failure(.value("Cada factor tiene que ser mayor que 0, y alguno distinto de 1."))
                    }
                    p["factors"] = [f.x, f.y, f.z]
                }
                if let origin { p["origin"] = origin }
            case .mirror:
                p["plane"] = mirrorPlane.rawValue
                if joinResult { p["combine"] = true }
            case .patternLinear:
                guard count >= 1, spacing > 0 else { return .failure(.value("Hace falta 1 copia o más y una distancia mayor que 0.")) }
                p["dir1"] = patternAxis1.vector
                // The engine's count includes the original; the field counts the copies.
                p["count1"] = count + 1
                if patternDistanceMode == .total {
                    p["distance1"] = "count_extent"
                    p["extent1"] = spacing
                } else {
                    p["spacing1"] = spacing
                }
                if patternSecondDirection {
                    guard count2 >= 1, spacing2 > 0 else { return .failure(.value("La segunda dirección necesita 1 copia o más y una distancia mayor que 0.")) }
                    p["dir2"] = patternAxis2.vector
                    p["count2"] = count2 + 1
                    if patternDistanceMode2 == .total {
                        p["distance2"] = "count_extent"
                        p["extent2"] = spacing2
                    } else {
                        p["spacing2"] = spacing2
                    }
                }
                if patternJoin { p["join"] = true }
            case .patternCircular:
                guard count >= 1 else { return .failure(.value("Hace falta 1 copia o más.")) }
                guard angle > 0, angle <= 360 else { return .failure(.value("El ángulo va de 0 a 360°.")) }
                if let ref = patternCenterRef {
                    switch ref.kind {
                    case .face: p["axis"] = ["face": ref.point, "body": ref.body]
                    case .edge: p["axis"] = ["edge": ref.point]
                    }
                } else {
                    p["axis"] = ["origin": [patternCenter.x, patternCenter.y, patternCenter.z],
                                 "dir": patternAxis.vector]
                }
                if patternReversed { p["reversed"] = true }
                p["count"] = count + 1
                if patternAngleMode == .spacing {
                    // The engine takes the total span from the original to the last copy;
                    // `count` is the number of gaps after the original.
                    let total = angle * Double(count)
                    // A span of exactly 360° is read as a full turn shared among all, so the
                    // last copy on the original (or past it) is refused.
                    guard total < 360 - 1e-6 else {
                        return .failure(.value("Con ese ángulo entre copias y esa cantidad, la última copia llega a 360° o más."))
                    }
                    p["angle"] = "\(total) deg"
                } else {
                    p["angle"] = "\(angle) deg"
                }
                if patternJoin { p["join"] = true }
            default:
                break
            }
        case .union, .subtract, .intersect:
            guard bodies.count >= 2 else { return .failure(.pick("Selecciona \(kind.needs).")) }
            p["target"] = bodies[0]
            p["tools"] = Array(bodies.dropFirst())
            p["operation"] = kind == .union ? "join" : (kind == .subtract ? "cut" : "intersect")
            if keepTools { p["keep_tools"] = true }
        case .box, .cylinder, .sphere, .cone, .torus:
            let up = primitiveGrowth
            let b = primitiveBase
            let mid = b + up * (primitiveRise / 2)
            func xyz(_ v: SIMD3<Double>) -> [Double] { [v.x, v.y, v.z].map { ($0 * 1000).rounded() / 1000 } }
            switch kind {
            case .box:
                guard boxSize.min() > 0 else { return .failure(.value("Las medidas tienen que ser mayores que 0.")) }
                p["length"] = boxSize.x
                p["width"] = boxSize.y
                p["height"] = boxSize.z
                p["center"] = xyz(mid)
            case .cylinder, .cone:
                guard primitiveRadius > 0, primitiveHeight > 0 else { return .failure(.value("El radio y la altura tienen que ser mayores que 0.")) }
                p["radius"] = primitiveRadius
                p["height"] = primitiveHeight
                p["base"] = xyz(b)
                // Not rounded: on a slanted face a tall cylinder would lean.
                p["axis"] = [up.x, up.y, up.z]
                if kind == .cone {
                    guard topRadius >= 0 else { return .failure(.value("El radio de arriba no puede ser negativo.")) }
                    if topRadius > 0 { p["top_radius"] = topRadius }
                }
            case .sphere:
                guard primitiveRadius > 0 else { return .failure(.value("El radio tiene que ser mayor que 0.")) }
                p["radius"] = primitiveRadius
                p["center"] = xyz(mid)
            default:
                guard primitiveRadius > 0, tubeRadius > 0 else { return .failure(.value("Los radios tienen que ser mayores que 0.")) }
                guard tubeRadius < primitiveRadius else { return .failure(.value("El tubo tiene que ser más fino que el radio del anillo.")) }
                p["major"] = primitiveRadius
                p["minor"] = tubeRadius
                p["center"] = xyz(mid)
            }
            if primitiveOperation == .new || primitiveBody == nil {
                p["operation"] = "new"
            } else {
                p["operation"] = primitiveOperation.rawValue
                p["targets"] = [primitiveBody!]
            }
        case .sweep:
            guard let profile = sweepProfile else { return .failure(.pick("Toca una figura cerrada de un boceto, o una cara plana.")) }
            guard !sweepPath.isEmpty else { return .failure(.pick("Ahora toca las líneas o aristas del recorrido, en orden.")) }
            switch profile {
            case .region(let id, _, let index, _):
                p["sketch"] = id
                p["profiles"] = [index]
            case .face(let at, _, let body):
                p["face"] = [at.x, at.y, at.z]
                p["face_body"] = body
            }
            let edges = sweepPath.compactMap { piece -> (String, SIMD3<Double>)? in
                if case .edge(let b, let at) = piece { return (b, at) }
                return nil
            }
            if edges.count == sweepPath.count {
                guard Set(edges.map(\.0)).count == 1 else { return .failure(.pick("Las aristas del recorrido tienen que ser de un mismo cuerpo.")) }
                p["path_body"] = edges[0].0
                p["path_edges"] = edges.map { [$0.1.x, $0.1.y, $0.1.z] }
            } else {
                guard edges.isEmpty else { return .failure(.pick("El recorrido es de líneas de boceto o de aristas, no de las dos.")) }
                var first: UInt64?
                p["path"] = sweepPath.compactMap { piece -> [String: Any]? in
                    guard case .curve(let sketch, _, let id) = piece else { return nil }
                    if first == nil { first = sketch }
                    return ["sketch": sketch, "curve": id]
                }
                p["path_sketch"] = first
            }
            if sweepOrientation == .parallel { p["orientation"] = "parallel" }
            if abs(sweepTwist) >= 0.01 {
                guard abs(sweepTwist) <= 1440 else { return .failure(.value("El giro va hasta 4 vueltas (1440°).")) }
                p["twist"] = "\(sweepTwist)deg"
            }
            if abs(sweepScale - 1) >= 0.0001 {
                guard sweepScale >= 0.01, sweepScale <= 100 else { return .failure(.value("La escala final va de 0,01 a 100.")) }
                p["scale"] = sweepScale
            }
            guidedOperation(&p)
        case .loft:
            guard loftSections.count >= 2 else {
                return .failure(.pick(loftSections.isEmpty ? "Toca la primera figura cerrada o cara plana." : "Toca la siguiente figura o cara."))
            }
            p["sections"] = loftSections.map { section -> [String: Any] in
                switch section {
                case .region(let id, _, let index, _): ["sketch": id, "profiles": [index]]
                case .face(let at, _, let body): ["face": [at.x, at.y, at.z], "body": body]
                }
            }
            guidedOperation(&p)
        case .splitBody:
            guard let body = faceBody else { return .failure(.pick("Toca el cuerpo que quieres dividir.")) }
            guard let cutter else { return .failure(.pick("Ahora toca un plano, una cara o una línea de boceto que lo corte.")) }
            p["body"] = body
            switch cutter {
            case .plane(let name): p["plane"] = name
            case .face(let b, let at, _): p["tool"] = ["body": b, "point": [at.x, at.y, at.z]]
            case .sketch(let id, _, let curves):
                p["sketch"] = id
                if !curves.isEmpty { p["curves"] = curves }
            }
        case .splitFace:
            guard let first = facePicks.first else { return .failure(.pick("Toca las caras que quieres dividir.")) }
            guard facePicks.allSatisfy({ $0.body == first.body }) else { return .failure(.pick("Las caras tienen que ser de un mismo cuerpo.")) }
            guard let cutter else { return .failure(.pick("Ahora toca un plano, una cara de otro cuerpo o una línea de boceto.")) }
            p["faces"] = facePicks.map { [$0.point.x, $0.point.y, $0.point.z] }
            p["body"] = first.body
            switch cutter {
            case .plane(let name): p["plane"] = name
            case .face(let b, let at, _): p["tool"] = ["body": b, "point": [at.x, at.y, at.z]]
            case .sketch(let id, _, _): p["sketch"] = id
            }
        case .replaceFace:
            guard let first = facePicks.first else { return .failure(.pick("Toca la cara plana que quieres reemplazar.")) }
            guard let cutter else { return .failure(.pick("Ahora toca la cara paralela o el plano donde llevarla.")) }
            p["faces"] = facePicks.map { [$0.point.x, $0.point.y, $0.point.z] }
            p["body"] = first.body
            switch cutter {
            case .plane(let name): p["target"] = name
            case .face(_, let at, _): p["target_face"] = [at.x, at.y, at.z]
            case .sketch: return .failure(.pick("El destino es un plano o una cara, no un boceto."))
            }
        case .edgeOffset:
            guard let face = facePicks.first else { return .failure(.pick("Toca la cara sobre la que va la línea.")) }
            guard let edge = offsetEdge else { return .failure(.pick("Ahora toca una arista de esa cara.")) }
            guard edgeOffsetDistance > 0 else { return .failure(.value("La distancia tiene que ser mayor que 0.")) }
            p["face"] = [face.point.x, face.point.y, face.point.z]
            p["body"] = face.body
            p["from"] = ["edge": [edge.x, edge.y, edge.z], "body": face.body]
            p["distance"] = edgeOffsetDistance
        case .align:
            guard let face = facePicks.first else { return .failure(.pick("Toca una cara del cuerpo que quieres mover.")) }
            guard let cutter else { return .failure(.pick("Ahora toca la cara donde va, o elige un plano.")) }
            p["bodies"] = [face.body]
            let from = [face.point.x, face.point.y, face.point.z]
            switch cutter {
            case .plane(let name):
                p["from_face"] = from
                p["to_plane"] = name
            case .face(let b, let at, _):
                guard b != face.body else { return .failure(.pick("La cara de destino tiene que ser de otro cuerpo."))}
                let to = [at.x, at.y, at.z]
                if alignOnlyPlane {
                    p["from_face"] = from
                    p["to_face"] = to
                } else {
                    // Face centre onto face centre: the faces touch, facing each other, centred.
                    p["from"] = ["snap": "face_center", "at": from] as [String: Any]
                    p["to"] = ["snap": "face_center", "at": to] as [String: Any]
                }
            case .sketch: return .failure(.pick("El destino es una cara o un plano."))
            }
            if alignFlip { p["flip"] = true }
        case .draft:
            guard let first = facePicks.first else { return .failure(.pick("Toca las caras que se inclinan.")) }
            guard facePicks.allSatisfy({ $0.body == first.body }) else { return .failure(.pick("Las caras tienen que ser de un mismo cuerpo.")) }
            p["faces"] = facePicks.map { [$0.point.x, $0.point.y, $0.point.z] }
            p["body"] = first.body
            p["angle"] = "\(draftAngle)deg"
            switch cutter {
            case .plane(let name)?: p["neutral"] = name
            case .face(_, let at, let n)?: p["neutral"] = ["origin": [at.x, at.y, at.z], "normal": [n.x, n.y, n.z]]
            default: p["neutral"] = "XY"
            }
        case .hole:
            guard let face = facePicks.first else { return .failure(.pick("Toca el punto de una cara donde va el agujero.")) }
            p["position"] = [face.point.x, face.point.y, face.point.z]
            p["targets"] = [face.body]
            if holeThread.isEmpty { p["diameter"] = holeDiameter } else { p["thread"] = holeThread }
            if holeDepth > 0 { p["depth"] = holeDepth }
        case .thread:
            guard !facePicks.isEmpty else { return .failure(.pick("Toca una cara redonda: un eje o un agujero.")) }
            p["faces"] = facePicks.map { ["body": $0.body, "point": [$0.point.x, $0.point.y, $0.point.z]] }
            if threadModeled { p["modeled"] = true }
        case .constructPlane, .constructAxis, .constructPoint:
            guard !constructRefs.isEmpty else { return .failure(.pick("Toca \(kind.needs).")) }
            p["refs"] = constructRefs.map(\.json)
            switch constructValue {
            case .offset?: p["with"] = ["offset": constructOffset]
            case .angle?: p["with"] = ["angle": "\(constructAngle)deg"]
            case .position?:
                guard constructPosition >= 0, constructPosition <= 1 else { return .failure(.value("La posición va de 0 a 1.")) }
                p["with"] = ["t": constructPosition]
            case nil: break
            }
        }
        return .success((kind.command, p))
    }

    /// Cuerpo nuevo, or joined to / cut from the bodies it works on.
    private func guidedOperation(_ p: inout [String: Any]) {
        let targets = guidedTargets
        if primitiveOperation == .new || targets.isEmpty {
            p["operation"] = "new"
        } else {
            p["operation"] = primitiveOperation.rawValue
            p["targets"] = targets
        }
    }

    /// The picked regions of `target`, as the extrude and revolve `profiles` parameter, by
    /// index; nil for none picked, which means the whole sketch. By index, not by curves: where
    /// a circle overlaps a rectangle, three regions are all made of pieces of the same two
    /// curves, and naming the curves would not say which one.
    static func regions(_ selection: [Selection], of target: SketchLayer) -> [Int]? {
        let picked = selection.compactMap { s -> Int? in
            if case .profile(let id, _, let index, _) = s, id == target.id { return index }
            return nil
        }
        return picked.isEmpty ? nil : picked
    }

    /// The value the 3D arrow drags, if this tool has one.
    var draggedValue: Double? {
        switch kind {
        // Signed: below zero is the other way (Invertida).
        case .extrude, .offsetFace: flipped ? -distance : distance
        // Signed along the edge arrow: in (negative) rounds, out (positive) chamfers.
        case .chamfer: distance
        case .fillet: -radius
        case .shell: thickness
        case .scale: factor
        case .patternLinear: spacing
        case .box: boxSize[boxUpAxis]
        case .cylinder, .cone: primitiveHeight
        case .sphere: primitiveRadius
        case .constructPlane where constructValue == .offset: constructOffset
        default: nil
        }
    }

    /// Extrude and Offset Face take a signed distance: a negative one goes the other way.
    /// Symmetric extrusions stay symmetric and only take its size.
    var signedDistance: Double {
        get { flipped && !symmetric ? -distance : distance }
        set { setSignedDistance(newValue) }
    }

    mutating func setSignedDistance(_ v: Double) {
        let size = max(0.01, abs(v))
        if !symmetric { flipped = v < 0 }
        distance = size
    }

    /// The middle of a sketch's drawn curves in the world: what Girar turns a sketch about.
    static func centre(of layer: SketchLayer) -> SIMD3<Double> {
        guard !layer.segments.isEmpty else { return layer.plane.origin }
        // Curves off the plane (projected onto a body) keep their own height in it.
        let plane = layer.plane, n = plane.normal
        let pts = layer.segments.map { SIMD3<Double>($0) }
        let heights = pts.map { simd_dot($0 - plane.origin, n) }
        return plane.world(EngineStore.boxCentre(pts.map(plane.local))) + n * ((heights.min()! + heights.max()!) / 2)
    }

    /// A sketch's plane turned by `degrees` about a world axis through the sketch's middle; nil
    /// for no turn. The curves keep their place in the plane, so they turn with it.
    static func turned(_ layer: SketchLayer, by degrees: Double, about axis: WorldAxis) -> SketchPlane? {
        guard abs(degrees) > 1e-9 else { return nil }
        let a = SIMD3<Double>(axis.vector[0], axis.vector[1], axis.vector[2])
        let q = simd_quatd(angle: degrees * .pi / 180, axis: a)
        let c = centre(of: layer)
        let pl = layer.plane
        return SketchPlane(origin: c + q.act(pl.origin - c), xDir: simd_normalize(q.act(pl.xDir)),
                           yDir: simd_normalize(q.act(pl.yDir)), standardName: nil)
    }

    mutating func setDraggedValue(_ v: Double) {
        if kind == .fillet || kind == .chamfer {
            // Crossing zero switches between Redondear and Chaflán.
            let r = (v * 10).rounded() / 10
            if r < 0 {
                kind = .fillet
                radius = -r
            } else if r > 0 {
                kind = .chamfer
                distance = r
            }
            return
        }
        if kind == .extrude || kind == .offsetFace {
            setSignedDistance((v * 10).rounded() / 10)
            return
        }
        if kind == .constructPlane {
            // Signed: below the plane is the other side.
            constructOffset = (v * 10).rounded() / 10
            return
        }
        if kind.isPrimitive {
            let r = max(0.1, (v * 10).rounded() / 10)
            switch kind {
            case .box: boxSize[boxUpAxis] = r
            case .sphere: primitiveRadius = r
            default: primitiveHeight = r
            }
            return
        }
        let v = max(0.01, (v * 10).rounded() / 10)
        switch kind {
        case .chamfer: distance = v
        case .fillet: radius = v
        case .shell: thickness = v
        case .scale: factor = v
        case .patternLinear: spacing = v
        default: break
        }
    }
}

enum ToolProblem: Error, Equatable {
    /// Something still has to be selected.
    case pick(String)
    /// A value is out of range.
    case value(String)

    var message: String {
        switch self {
        case .pick(let m), .value(let m): m
        }
    }
}


/// An operation on the curves picked in a sketch, with its values.
struct SketchOp: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case move, copy, rotate, scale, mirror, offset
        var id: String { rawValue }
        var title: String {
            switch self {
            case .move: "Mover"
            case .copy: "Copiar"
            case .rotate: "Girar en el plano"
            case .scale: "Escalar"
            case .mirror: "Simetría"
            case .offset: "Desfase"
            }
        }
        var symbol: String {
            switch self {
            case .move: "arrow.up.and.down.and.arrow.left.and.right"
            case .copy: "doc.on.doc"
            case .rotate: "rotate.right"
            case .scale: "arrow.up.left.and.arrow.down.right"
            case .mirror: "arrow.left.and.right.righttriangle.left.righttriangle.right"
            case .offset: "square.on.square.dashed"
            }
        }
    }
    var kind: Kind
    var dx: Double = 10
    var dy: Double = 0
    var angle: Double = 90
    var factor: Double = 2
    /// `x` or `y`: the sketch axis to mirror across.
    var mirrorAxis = "y"
    var distance: Double = 2
    var flipped = false
}


/// The views the gizmo offers: looking along an axis, or the default three-quarter view.
enum StandardView: Equatable {
    case top, bottom, front, back, right, left, iso
    /// Looking from a direction (from the target toward the eye): the cube's edges and corners.
    case direction(SIMD3<Double>)

    var title: String {
        switch self {
        case .top: "Superior"
        case .bottom: "Inferior"
        case .front: "Frontal"
        case .back: "Posterior"
        case .right: "Derecha"
        case .left: "Izquierda"
        case .iso: "Isométrica"
        case .direction: "Diagonal"
        }
    }
}


/// A body in the elements list.
struct BodyEntry: Identifiable, Equatable {
    let name: String
    let visible: Bool
    var id: String { name }
}


// MARK: - Export

/// What Export can write. All go through the engine's `file.export`; the extension picks the writer.
enum ExportFormat: String, CaseIterable, Identifiable {
    case stl, threeMF = "3mf", obj, step, iges = "igs", glb, usdz

    var id: String { rawValue }
    var fileExtension: String { rawValue }

    var title: String {
        switch self {
        case .stl: "STL"
        case .threeMF: "3MF"
        case .obj: "OBJ"
        case .step: "STEP"
        case .iges: "IGES"
        case .glb: "glTF (GLB)"
        case .usdz: "USDZ"
        }
    }

    var detail: String {
        switch self {
        case .stl: "Malla para impresión 3D"
        case .threeMF: "Impresión 3D, con colores y unidades"
        case .obj: "Malla con colores (.mtl)"
        case .step: "Sólido exacto para otros programas CAD"
        case .iges: "Sólido exacto, formato clásico"
        case .glb: "Web, juegos y realidad aumentada"
        case .usdz: "Vista rápida y realidad aumentada de Apple"
        }
    }

    var symbol: String {
        switch self {
        case .stl, .threeMF: "printer"
        case .obj: "cube"
        case .step, .iges: "cube.transparent"
        case .glb: "globe"
        case .usdz: "arkit"
        }
    }

    /// Options beyond the path: binary STL, and a USDZ made for viewing (meshes and pictures).
    var extraParams: [String: Any] {
        switch self {
        case .stl: ["format": "stl"]
        case .usdz: ["purpose": "distribution"]
        default: [:]
        }
    }
}

/// Files to hand to the share sheet.
struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]
}

extension EngineStore {
    /// Writes the design (or only the selected bodies) in `format` to a temporary folder, then
    /// offers the file in the share sheet. OBJ also writes its `.mtl`, and both are shared.
    func export(_ format: ExportFormat, selectionOnly: Bool) {
        let bodies = selectionOnly ? selectedBodies : []
        if selectionOnly && bodies.isEmpty {
            message = "Selecciona primero los cuerpos que quieres exportar."
            return
        }
        if meshes.isEmpty {
            message = "No hay cuerpos que exportar todavía."
            return
        }
        let box = self.box
        beginBusy()
        worker.async {
            let result = Result<[URL], Error> {
                let fm = FileManager.default
                // Each export in its own folder: an earlier export's share sheet may still be
                // open, so its files must stay where they are.
                let root = fm.temporaryDirectory.appendingPathComponent("Exportar", isDirectory: true)
                let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                var name = ((try? box.engine.designName()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if bodies.count == 1 { name = bodies[0] }
                name = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: "-")
                if name.isEmpty { name = "Diseño" }
                let file = dir.appendingPathComponent(name).appendingPathExtension(format.fileExtension)
                var params = format.extraParams
                params["path"] = file.path
                if !bodies.isEmpty { params["bodies"] = bodies }
                let json = try EngineJSON.encode(params)
                _ = try box.engine.execute(command: "file.export", paramsJson: json)
                let written = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                    .sorted { $0.pathExtension == format.fileExtension && $1.pathExtension != format.fileExtension }
                guard !written.isEmpty else { throw CraftError.File(message: "El motor no escribió ningún archivo.") }
                return written
            }
            Task { @MainActor in
                self.endBusy()
                switch result {
                case .success(let urls): self.shareItem = ShareItem(urls: urls)
                case .failure(let error): self.message = "No se pudo exportar \(format.title): \(Self.describe(error))"
                }
            }
        }
    }
}


// MARK: - Import

/// What a picked file becomes, by its extension.
enum ImportKind {
    /// Mesh bodies (`file.insert_mesh`).
    case mesh
    /// Exact solids (`file.insert_step`).
    case brep
    /// Curves in a sketch (`sketch.insert_svg`).
    case svg
    /// Curves in a sketch (`sketch.insert_dxf`).
    case dxf
    /// A reference image (`canvas.insert`).
    case image

    static let meshExtensions = ["stl", "3mf", "obj", "glb", "gltf", "ply", "usdz", "usd", "usda", "usdc"]
    static let brepExtensions = ["step", "stp", "igs", "iges", "3dm"]
    static let svgExtensions = ["svg"]
    static let dxfExtensions = ["dxf"]

    init?(fileExtension ext: String) {
        let e = ext.lowercased()
        if Self.meshExtensions.contains(e) { self = .mesh }
        else if Self.brepExtensions.contains(e) { self = .brep }
        else if Self.svgExtensions.contains(e) { self = .svg }
        else if Self.dxfExtensions.contains(e) { self = .dxf }
        else if EngineStore.imageExtensions.contains(e) { self = .image }
        else { return nil }
    }

    /// Whether it can come in while a sketch is being edited (into it, or on its plane).
    var fitsInSketch: Bool { self == .svg || self == .dxf || self == .image }

    /// The pictures the «Imagen de referencia» picker offers.
    static var imageTypes: [UTType] { [.png, .jpeg, .heic, .image] }

    /// The types the file picker offers.
    static var contentTypes: [UTType] {
        var types: [UTType] = [.usdz, .svg, .png, .jpeg, .heic]
        for e in meshExtensions + brepExtensions + dxfExtensions {
            if let t = UTType(filenameExtension: e), !types.contains(t) { types.append(t) }
        }
        return types
    }
}

extension EngineStore {
    /// Brings a picked file into the design: meshes as mesh bodies, STEP/IGES/Rhino as exact
    /// solids. The file is copied into the app's temporary folder first, as the picker's URL
    /// is only readable while it is open, and the design keeps a copy, not a link.
    func importFile(_ url: URL) {
        guard let kind = ImportKind(fileExtension: url.pathExtension) else {
            message = "La app no sabe importar archivos .\(url.pathExtension)."
            return
        }
        if sketch != nil, !kind.fitsInSketch {
            message = "Dentro de un boceto solo se puede importar SVG, DXF o una imagen. Termina el boceto para importar mallas o sólidos."
            return
        }
        // Copy off the main thread: a large STEP/STL would freeze touch and Pencil input.
        let fm = FileManager.default
        beginBusy()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<URL, Error> {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // Each import in its own folder: a queued import's file must not be deleted by
                // the next one while the engine still has to read it.
                let root = fm.temporaryDirectory.appendingPathComponent("Importar", isDirectory: true)
                let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let local = dir.appendingPathComponent(url.lastPathComponent)
                try fm.copyItem(at: url, to: local)
                return local
            }
            Task { @MainActor in
                switch result {
                case .success(let local):
                    if self.sketch != nil, !kind.fitsInSketch {
                        try? fm.removeItem(at: local.deletingLastPathComponent())
                        self.message = "Dentro de un boceto solo se puede importar SVG, DXF o una imagen. Termina el boceto para importar mallas o sólidos."
                        self.endBusy()
                        return
                    }
                    switch kind {
                    case .mesh: self.importMesh(local)
                    case .brep: self.importSolid(local)
                    case .svg: self.importSVG(local)
                    case .dxf: self.importSVG(local, format: "dxf")
                    case .image: self.importImage(local)
                    }
                    // Drop the copy's hold: the import's own keeps `busy` true until it ends.
                    self.endBusy()
                case .failure(let error):
                    self.endBusy()
                    self.message = "No se pudo leer el archivo: \(error.localizedDescription)"
                }
            }
        }
    }

    private func importMesh(_ file: URL) {
        let before = Set(meshes.map(\.name))
        let cleanup = { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        run("file.insert_mesh", ["path": file.path], undoable: true) { _ in
            cleanup()
            self.afterImport(before: before, file: file, mesh: true)
        } failed: {
            cleanup()
        }
    }

    private func importSolid(_ file: URL) {
        let before = Set(meshes.map(\.name))
        let cleanup = { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        run("file.insert_step", ["path": file.path, "link": false], undoable: true) { _ in
            cleanup()
            self.afterImport(before: before, file: file, mesh: false)
        } failed: {
            cleanup()
        }
    }

    /// Once the meshes have reloaded: selects what came in and says what it is.
    private func afterImport(before: Set<String>, file: URL, mesh: Bool) {
        let box = self.box
        worker.async {
            let names = ((try? box.engine.displayMeshes()) ?? []).map(\.name).filter { !before.contains($0) }
            Task { @MainActor in
                self.selection = names.map { .body(name: $0) }
                if !names.isEmpty { self.openImportScale() }
                let what = names.count == 1 ? "1 cuerpo" : "\(names.count) cuerpos"
                self.message = mesh
                    ? "Importado «\(file.lastPathComponent)»: \(what) de malla. Para redondear, vaciar o perforar, tócalo y elige «Convertir en sólido»."
                    : "Importado «\(file.lastPathComponent)»: \(what) sólido(s), listos para editar."
            }
        }
    }

    /// Rebuilds a mesh body as an editable solid (`mesh.convert`).
    func convertMeshToSolid() {
        guard let body = selectedBodies.first else { return }
        run("mesh.convert", ["body": body, "repair": true], undoable: true) { _ in
            self.message = "«\(body)» ya es un sólido editable."
        }
    }

    /// Brings an SVG in as sketch curves, and nothing else (no solid, no projection):
    /// - while a sketch is being edited, into that sketch, on its plane;
    /// - else on the plane of the picked sketch, as a new sketch;
    /// - else on the picked face (attached when flat; on a round face, the plane touching it);
    /// - else on the ground plane (XY).
    /// Centred on the sketch's origin at the drawing's own size. It is not selected afterwards,
    /// so the extrude arrow a picked sketch shows does not sit under the next touch: a drag to
    /// turn the view that started on that arrow extruded the drawing.
    func importSVG(_ file: URL, format: String = "svg") {
        let label = format.uppercased()
        let activeID = sketch?.id
        let intoActive = activeID != nil
        var planes: [Any] = [SketchPlane.xy.commandValue]
        var whereText = "en el plano XY"
        if let plane = sketch?.plane, !intoActive {
            // A sketch begun but still empty: a new sketch on its plane.
            planes = [plane.commandValue]
            whereText = "en el plano del boceto"
            leaveSketch()
        } else if intoActive {
            planes = []
            whereText = "en el boceto que estás editando"
        } else if let id = selection.first?.sketchID, let layer = sketchLayers.first(where: { $0.id == id }) {
            planes = [layer.plane.commandValue]
            whereText = "en el plano de «\(layer.name)»"
        } else if case .face(_, _, let point, let normal)? = selection.first(where: { $0.isFace }) {
            var tangent = SketchPlane.onFace(point: point, normal: normal)
            planes = [tangent.commandValue]
            tangent.facePoint = nil
            planes.append(tangent.commandValue)
            whereText = "sobre la cara seleccionada"
        }
        activeTool = nil
        if !intoActive { selection = [] }
        let before = Set(timeline.map(\.id))
        let box = self.box
        beginBusy()
        worker.async {
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            let depth = box.engine.undoDepth()
            let result = Result<(curves: [String], sketch: UInt64?), Error> {
                func call(_ command: String, _ params: [String: Any]) throws -> [String: Any] {
                    let json = try EngineJSON.encode(params)
                    let text = try box.engine.execute(command: command, paramsJson: json)
                    return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
                }
                /// The open sketch's curve ids (none open: empty).
                func openCurves() -> Set<String> {
                    let curves = (try? call("sketch.inspect", [:]))?["curves"] as? [[String: Any]] ?? []
                    return Set(curves.compactMap { $0["id"] as? String })
                }
                /// Inserts the drawing into the open sketch, or a new one on `plane`; returns the
                /// curves it added (from the reply, else what the sketch gained) and the sketch
                /// it made, if any.
                func insert(_ plane: Any?) throws -> (curves: [String], sketch: UInt64?) {
                    let had = openCurves()
                    var params: [String: Any] = ["path": file.path, "align": "center", "at": [0, 0]]
                    if let plane { params["plane"] = plane }
                    let root = try call("sketch.insert_\(format)", params)
                    var curves = (root["created"] as? [String: Any])?["curves"] as? [String] ?? []
                    if curves.isEmpty { curves = openCurves().subtracting(had).sorted() }
                    return (curves, (root["created_sketch"] as? NSNumber)?.uint64Value)
                }
                if let activeID {
                    // The insert reads the open sketch: open it just for this.
                    _ = try call("sketch.edit", ["sketch": activeID])
                    defer { _ = try? call("sketch.finish", [:]) }
                    return try insert(nil)
                }
                // A failed insert changes nothing (no sketch is left open), so the next plane
                // is tried as if it were the first.
                var lastError: Error?
                for plane in planes {
                    do {
                        let made = try insert(plane)
                        _ = try call("sketch.finish", [:])
                        return made
                    } catch {
                        lastError = error
                        if (try? call("sketch.inspect", [:])) != nil { _ = try? call("sketch.cancel", [:]) }
                        Self.rollBack(box, to: depth)
                    }
                }
                throw lastError ?? CraftError.Engine(message: "No hay un plano donde ponerlo.")
            }
            if case .failure = result { Self.rollBack(box, to: depth) }
            let steps = Int(box.engine.undoDepth() - depth)
            Task { @MainActor in
                self.endBusy()
                switch result {
                case .success(let made):
                    if steps > 0 { self.registerUndo(named: "sketch.insert_\(format)", steps: steps) }
                    let dirty: Set<UInt64>? = (made.sketch ?? activeID).map { [$0] }
                    self.refresh(sketches: dirty)
                    self.message = "\(label) importado \(whereText), solo como boceto: \(made.curves.count) curvas. Ajusta su tamaño, o «Omitir»."
                    if intoActive {
                        // In the sketch being edited: its new curves, picked, with the sketch's own Scale.
                        if !made.curves.isEmpty {
                            self.sketchSelection = made.curves
                            self.sketchOp = SketchOp(kind: .scale)
                        }
                    } else {
                        // Once the history has the new sketch, open Escalar on it.
                        let box = self.box
                        self.worker.async {
                            let items = (try? box.engine.timeline()) ?? []
                            let item = made.sketch.flatMap { id in items.first { $0.id == id } }
                                ?? items.last { $0.kind == "Sketch" && !before.contains($0.id) }
                            Task { @MainActor in
                                guard let item else { return }
                                self.selection = [.sketch(id: item.id, name: item.name)]
                                self.openImportScale()
                            }
                        }
                    }
                case .failure(let error):
                    self.message = "No se pudo importar el \(label): \(Self.describe(error))"
                    self.refresh()
                }
            }
        }
    }

    /// Takes the engine's undo history back to `depth` (see `CraftEngine.undoDepth`): what a
    /// failed sequence of commands left there (a sketch opened and cancelled is two steps) must
    /// not be what the next Deshacer takes back. Worker queue only.
    fileprivate nonisolated static func rollBack(_ box: EngineBox, to depth: Int64) {
        var tries = 0
        while box.engine.undoDepth() > depth, tries < 32 {
            guard (try? box.engine.undo()) != nil else { break }
            tries += 1
        }
    }

    // MARK: - Sketch onto a face

    /// Waits for the face a sketch goes onto (plane or curved: cylinder, sphere…).
    func pickFace(for kind: FaceAction.Kind, sketch id: UInt64, name: String) {
        selection = []
        panel = nil
        activeTool = nil
        faceTarget = FaceAction(kind: kind, sketch: id, name: name)
        message = kind == .project
            ? "Toca la cara sobre la que proyectar «\(name)». Puede ser plana o curva."
            : "Toca la cara donde hacer el relieve o grabado de «\(name)»."
    }

    private func applyFaceAction(_ action: FaceAction, body: String, face: UInt32, point: SIMD3<Double>) {
        switch action.kind {
        case .project: projectSketch(action.sketch, name: action.name, body: body, face: face, point: point)
        case .emboss: panel = .emboss(sketch: action.sketch, name: action.name, body: body, point: point)
        }
    }

    /// Projects every curve of a sketch onto a face, along the sketch's normal, as linked 3D
    /// curves of a new sketch (`sketch.project_to_surface`). They follow the face's shape, so
    /// on a cylinder or a sphere they bend with it, and stay linked if the sketch changes.
    ///
    /// A round face can be met on both sides of the sketch (a sketch through a cylinder's axis);
    /// the engine then picks a side on its own. So the result is checked against the tapped
    /// point and, when it landed on the far side, made again from a point of the same face on
    /// the other side of the sketch plane, keeping whichever lies nearer the tap.
    private func projectSketch(_ id: UInt64, name: String, body: String, face: UInt32, point: SIMD3<Double>) {
        guard let source = sketchLayers.first(where: { $0.id == id }) else {
            message = "No encuentro el boceto «\(name)»."
            return
        }
        let plane = source.plane
        let alternate = Self.otherSidePoint(of: meshes.first { $0.name == body }, face: face, tap: point, plane: plane)
        let box = self.box
        beginBusy()
        worker.async {
            func call(_ command: String, _ params: [String: Any]) throws -> [String: Any] {
                let json = try EngineJSON.encode(params)
                let text = try box.engine.execute(command: command, paramsJson: json)
                return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
            }
            let depth = box.engine.undoDepth()
            /// Projects into a new sketch, left open; returns how far its curves are from the tap.
            /// A failed try leaves nothing behind, not even its undo steps.
            func attempt(_ at: SIMD3<Double>, _ list: [[String: Any]]) throws -> Double {
                do {
                    _ = try call("sketch.create", ["plane": plane.commandValue])
                    _ = try call("sketch.project_to_surface", ["curves": list, "face": [at.x, at.y, at.z],
                                                               "body": body, "direction": "sketch"])
                } catch {
                    Self.rollBack(box, to: depth)
                    throw error
                }
                let wires = (try? call("sketch.inspect", [:]))?["wires"] as? [[String: Any]] ?? []
                var sum = SIMD3<Double>.zero, n = 0.0
                for w in wires {
                    for key in ["start", "end"] {
                        if let v = w[key] as? [Double], v.count == 3 { sum += SIMD3(v[0], v[1], v[2]); n += 1 }
                    }
                }
                return n > 0 ? simd_distance(sum / n, point) : 0
            }
            let result = Result<Int, Error> {
                let inspect = try call("sketch.inspect", ["sketch": id])
                let curves = (inspect["curves"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
                guard !curves.isEmpty else { throw CraftError.Engine(message: "El boceto no tiene curvas.") }
                guard curves.count <= 500 else { throw CraftError.Engine(message: "El boceto tiene más de 500 curvas; simplifícalo antes de proyectarlo.") }
                let list = curves.map { ["sketch": id, "curve": $0] as [String: Any] }
                let first = try attempt(point, list)
                if let alternate {
                    // One try at a time: the first is taken back (by undo, which leaves no
                    // steps, unlike Cancel) and made again only if the other side is no nearer.
                    Self.rollBack(box, to: depth)
                    let second = (try? attempt(alternate, list)) ?? .infinity
                    if second < first {
                        _ = try call("sketch.finish", [:])
                        return curves.count
                    }
                    Self.rollBack(box, to: depth)
                    _ = try attempt(point, list)
                }
                _ = try call("sketch.finish", [:])
                return curves.count
            }
            if case .failure = result { Self.rollBack(box, to: depth) }
            let steps = Int(box.engine.undoDepth() - depth)
            Task { @MainActor in
                self.endBusy()
                self.refresh()
                switch result {
                case .success(let n):
                    if steps > 0 { self.registerUndo(named: "sketch.project_to_surface", steps: steps) }
                    self.message = "Proyectadas \(n) curvas de «\(name)» sobre la cara."
                case .failure(let error):
                    self.message = "No se pudo proyectar: \(Self.describe(error))"
                }
            }
        }
    }

    /// A point of the same face across the sketch plane from the tap, about where the tap's
    /// mirror image is; nil when the face lies on one side only.
    private static func otherSidePoint(of mesh: BodyMesh?, face: UInt32, tap: SIMD3<Double>, plane: SketchPlane) -> SIMD3<Double>? {
        guard let mesh else { return nil }
        let n = plane.normal
        let side = simd_dot(tap - plane.origin, n)
        guard abs(side) > 1e-6 else { return nil }
        let mirror = tap - 2 * side * n
        var best: (SIMD3<Double>, Double)?
        let p = mesh.positions, idx = mesh.indices
        for (t, f) in mesh.triangleFaces.enumerated() where f == face {
            guard 3 * t + 2 < idx.count else { break }
            // A corner, not the middle: corners lie on the real surface, a curved face's
            // triangle middles a little inside it.
            let i = Int(idx[3 * t]) * 3
            guard i + 2 < p.count else { return nil }
            let c = SIMD3(Double(p[i]), Double(p[i + 1]), Double(p[i + 2]))
            guard simd_dot(c - plane.origin, n) * side < 0 else { continue }
            let d = simd_distance(c, mirror)
            if best == nil || d < best!.1 { best = (c, d) }
        }
        return best?.0
    }

    /// Raises (emboss) or cuts (deboss) a sketch's regions into the face: planar faces, cylinder
    /// walls and other faces rounded like a cylinder (`solid.emboss`).
    func emboss(sketch id: UInt64, body: String, point: SIMD3<Double>, depth: Double, deboss: Bool) {
        panel = nil
        run("solid.emboss", ["sketch": id, "depth": depth, "mode": deboss ? "deboss" : "emboss",
                             "face": [point.x, point.y, point.z], "targets": [body]], undoable: true) { _ in
            self.message = deboss ? "Grabado hecho." : "Relieve hecho."
        }
    }
}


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
    private func advancePendingConstraint() {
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

// MARK: - Scale

extension EngineStore {
    /// Opens Escalar on what was just imported (the current pick), at ×1.
    func openImportScale() {
        panel = nil
        var tool = ToolState(kind: .scale)
        tool.factor = 1
        activeTool = tool
        importScaling = true
    }

    /// The picked sketch, when Escalar works on a sketch.
    var scaleSketch: SketchLayer? { rotateSketch }

    /// The size of what Escalar works on, in mm: the bodies' box (X, Y, Z), or the sketch's
    /// drawing along its own x and y (z 0).
    var selectionSize: SIMD3<Double>? {
        if let layer = scaleSketch {
            guard !layer.segments.isEmpty else { return nil }
            var lo = SIMD2<Double>(repeating: .infinity), hi = SIMD2<Double>(repeating: -.infinity)
            for p in layer.segments {
                let q = layer.plane.local(SIMD3<Double>(p))
                lo = simd_min(lo, q); hi = simd_max(hi, q)
            }
            return [hi.x - lo.x, hi.y - lo.y, 0]
        }
        let names = Set(selectedBodies)
        guard !names.isEmpty else { return nil }
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for mesh in meshes where names.contains(mesh.name) {
            var i = 0
            while i + 2 < mesh.positions.count {
                let p = SIMD3<Float>(mesh.positions[i], mesh.positions[i + 1], mesh.positions[i + 2])
                lo = simd_min(lo, p); hi = simd_max(hi, p)
                i += 3
            }
        }
        return lo.x.isFinite ? SIMD3<Double>(hi - lo) : nil
    }

    /// A picked sketch's curves where Escalar would put them (pairs of world points).
    var scalePreviewSegments: [SIMD3<Float>] {
        guard let tool = activeTool, tool.kind == .scale, let layer = scaleSketch else { return [] }
        let sx = tool.scaleUniform ? tool.factor : tool.scaleFactors.x
        let sy = tool.scaleUniform ? tool.factor : tool.scaleFactors.y
        guard sx > 0, sy > 0, sx != 1 || sy != 1 else { return [] }
        let pl = layer.plane
        let c = tool.scaleAboutOrigin ? pl.origin : ToolState.centre(of: layer)
        let n = pl.normal
        return layer.segments.map { p in
            let d = SIMD3<Double>(p) - c
            let q = c + sx * simd_dot(d, pl.xDir) * pl.xDir + sy * simd_dot(d, pl.yDir) * pl.yDir + simd_dot(d, n) * n
            return SIMD3<Float>(q)
        }
    }
}
