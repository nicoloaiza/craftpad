import Foundation
import simd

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
                p["axis"] = ["origin": [patternCenter.x, patternCenter.y, patternCenter.z],
                             "dir": patternAxis.vector]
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
    case top, bottom, front, back, right, left, iso, fit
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
        case .fit: "Encuadrar"
        case .direction: "Diagonal"
        }
    }
}
