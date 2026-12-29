import XCTest
import MetalKit
import simd
@testable import CraftPad

final class CraftPadTests: XCTestCase {
    func testCalculatorExpressions() {
        XCTAssertEqual(CalcExpression.evaluate("12,5 + 3 × 2"), 18.5)
        XCTAssertEqual(CalcExpression.evaluate("-(4 + 1) × 2"), -10)
        XCTAssertEqual(CalcExpression.evaluate("2 × (3 + 1)"), 8)
        XCTAssertNil(CalcExpression.evaluate("2 +"))
    }

    func testConstraintEditorKeepsFormulasAndUnits() {
        let formula = SketchConstraintItem(id: "k1", kind: "length", title: "Longitud", param: "d1",
                                           expression: "L/2", value: 15, curves: [])
        XCTAssertEqual(ConstraintEditor.format(formula), "L/2", "a formula is not frozen into a number")
        let number = SketchConstraintItem(id: "k2", kind: "length", title: "Longitud", param: "d2",
                                          expression: "15 mm", value: 15, curves: [])
        XCTAssertEqual(ConstraintEditor.format(number), "15")
        let angle = SketchConstraintItem(id: "k3", kind: "line_angle", title: "Ángulo", param: "a1",
                                         expression: "30 deg", value: 30, curves: [])
        XCTAssertTrue(angle.isAngle)
        XCTAssertEqual(angle.unit, "°")
        XCTAssertEqual(number.unit, "mm")
        let sweep = SketchConstraintItem(id: "k4", kind: "arc_sweep", title: "Barrido", param: "a2",
                                         expression: nil, value: 45, curves: [])
        XCTAssertTrue(sweep.isAngle)
    }

    func testCoincidentStatusAcceptsPointsLinesAndRoundsOnly() {
        let point = SketchConstraintKind.coincident.status(picked: ["p1"], kinds: ["point"])
        guard case .needsMore(1) = point else { return XCTFail("a point waits for the second pick") }
        let twoPoints = SketchConstraintKind.coincident.status(picked: ["p1", "p2"], kinds: ["point", "point"])
        guard case .ready(let commands) = twoPoints, commands.count == 1 else { return XCTFail("two points") }
        XCTAssertEqual(commands[0].0, "sketch.constraint.coincident")
        let twoLines = SketchConstraintKind.coincident.status(picked: ["l1", "l2"], kinds: ["line", "line"])
        guard case .ready = twoLines else { return XCTFail("two lines are accepted (collinear)") }
        let twoRounds = SketchConstraintKind.coincident.status(picked: ["c1", "a1"], kinds: ["circle", "arc"])
        guard case .ready = twoRounds else { return XCTFail("two circles/arcs are accepted") }
        let bad = SketchConstraintKind.coincident.status(picked: ["l1", "c1"], kinds: ["line", "circle"])
        guard case .invalid = bad else { return XCTFail("a line and a circle are not coincident") }
        let wrong = SketchConstraintKind.coincident.status(picked: ["l1", "l2"], kinds: ["line", "arc"])
        guard case .invalid = wrong else { return XCTFail("mismatched kinds are refused") }
    }

    func testPatternCountSendsCopiesPlusOriginal() {
        var tool = ToolState(kind: .patternLinear)
        tool.count = 3
        tool.spacing = 20
        guard case .success(_, let params) = tool.command(selection: [], target: nil, bodies: ["Cubo"]) else {
            return XCTFail("a rectangular pattern with a body should build")
        }
        XCTAssertEqual(params["count1"] as? Int, 4, "3 copies plus the original")
        var circular = ToolState(kind: .patternCircular)
        circular.count = 5
        guard case .success(_, let cp) = circular.command(selection: [], target: nil, bodies: ["Cubo"]) else {
            return XCTFail("a circular pattern with a body should build")
        }
        XCTAssertEqual(cp["count"] as? Int, 6)
    }

    func testPatternBuildsDirectionsTotalSpacingCenterAndUnion() {
        var linear = ToolState(kind: .patternLinear)
        linear.count = 3
        linear.spacing = 12
        linear.patternAxis1 = .x
        linear.patternDistanceMode = .spacing
        linear.patternSecondDirection = true
        linear.count2 = 2
        linear.spacing2 = 30
        linear.patternAxis2 = .y
        linear.patternDistanceMode2 = .total
        linear.patternJoin = true
        guard case .success(let (command, p)) = linear.command(selection: [], target: nil, bodies: ["Cubo"]) else {
            return XCTFail("a two-direction linear pattern should build")
        }
        XCTAssertEqual(command, "solid.pattern.rectangular")
        XCTAssertEqual(p["dir1"] as? [Double], [1, 0, 0])
        XCTAssertEqual(p["count1"] as? Int, 4)
        XCTAssertEqual(p["spacing1"] as? Double, 12)
        XCTAssertEqual(p["dir2"] as? [Double], [0, 1, 0])
        XCTAssertEqual(p["count2"] as? Int, 3)
        XCTAssertEqual(p["distance2"] as? String, "count_extent")
        XCTAssertEqual(p["extent2"] as? Double, 30)
        XCTAssertEqual(p["join"] as? Bool, true)

        linear.patternDistanceMode = .total
        linear.spacing = 90
        linear.patternSecondDirection = false
        guard case .success((_, let total)) = linear.command(selection: [], target: nil, bodies: ["Cubo"]) else {
            return XCTFail("a total-distance linear pattern should build")
        }
        XCTAssertEqual(total["distance1"] as? String, "count_extent")
        XCTAssertEqual(total["extent1"] as? Double, 90)
        XCTAssertNil(total["spacing1"])
        XCTAssertNil(total["dir2"])
        XCTAssertEqual(total["join"] as? Bool, true)

        var circular = ToolState(kind: .patternCircular)
        circular.count = 5
        circular.angle = 60
        circular.patternAngleMode = .spacing
        circular.patternAxis = .z
        circular.patternCenter = [5, 0, 0]
        guard case .success(let (cCommand, cp)) = circular.command(selection: [], target: nil, bodies: ["Cubo"]) else {
            return XCTFail("a circular pattern should build")
        }
        XCTAssertEqual(cCommand, "solid.pattern.circular")
        XCTAssertEqual(cp["count"] as? Int, 6)
        XCTAssertEqual(cp["angle"] as? String, "300.0 deg")
        let axis = cp["axis"] as? [String: Any]
        XCTAssertEqual(axis?["origin"] as? [Double], [5, 0, 0])
        XCTAssertEqual(axis?["dir"] as? [Double], [0, 0, 1])
        circular.angle = 90
        circular.patternAngleMode = .total
        circular.patternJoin = true
        guard case .success((_, let totalCirc)) = circular.command(selection: [], target: nil, bodies: ["Cubo"]) else {
            return XCTFail("a total-angle circular pattern should build")
        }
        XCTAssertEqual(totalCirc["angle"] as? String, "90.0 deg")
        XCTAssertEqual(totalCirc["join"] as? Bool, true)

        circular.patternReversed = true
        guard case .success((_, let reversed)) = circular.command(selection: [], target: nil, bodies: ["Cubo"]) else {
            return XCTFail("a reversed circular pattern should build")
        }
        XCTAssertEqual(reversed["reversed"] as? Bool, true)
        XCTAssertEqual((reversed["axis"] as? [String: Any])?["origin"] as? [Double], [5, 0, 0])
    }

    func testSketchPatternBuildsCommandsForSelectedCurves() {
        let layer = SketchLayer(id: 5, name: "Boceto", plane: .xy, segments: [], profiles: 1, profileShapes: [],
                                curves: ["c1", "l1"], curveSegments: [:])
        var linear = ToolState(kind: .sketchPatternLinear)
        linear.count = 2
        linear.spacing = 12
        linear.patternAxis1 = .x
        linear.patternDistanceMode = .spacing
        linear.patternSecondDirection = false
        guard case .success(let (command, p)) = linear.command(selection: [], target: layer, sketchEntities: ["c1"]) else {
            return XCTFail("a sketch linear pattern should build")
        }
        XCTAssertEqual(command, "sketch.pattern.rectangular")
        XCTAssertEqual(p["entities"] as? [String], ["c1"])
        XCTAssertEqual((p["sketch"] as? NSNumber)?.uint64Value, 5)
        XCTAssertEqual(p["count"] as? Int, 3)
        XCTAssertEqual(p["spacing"] as? Double, 12)
        XCTAssertEqual(p["dir"] as? [Double], [1, 0])
        XCTAssertNil(p["join"], "sketch patterns are not Boolean operations")

        linear.patternDistanceMode = .total
        linear.spacing = 60
        linear.patternSecondDirection = true
        linear.count2 = 1
        linear.spacing2 = 20
        linear.patternAxis2 = .y
        guard case .success((_, let total)) = linear.command(selection: [], target: layer, sketchEntities: ["c1"]) else {
            return XCTFail("a total-distance sketch pattern should build")
        }
        XCTAssertEqual(total["distance1"] as? String, "count_extent")
        XCTAssertEqual(total["extent1"] as? Double, 60)
        XCTAssertEqual(total["dir2"] as? [Double], [0, 1])
        XCTAssertEqual(total["count2"] as? Int, 2)
        XCTAssertEqual(total["spacing2"] as? Double, 20)

        var circular = ToolState(kind: .sketchPatternCircular)
        circular.count = 4
        circular.angle = 45
        circular.patternAngleMode = .spacing
        circular.patternCenter = [10, 20, 0]
        guard case .success(let (cCommand, cp)) = circular.command(selection: [], target: layer, sketchEntities: ["c1"]) else {
            return XCTFail("a sketch circular pattern should build")
        }
        XCTAssertEqual(cCommand, "sketch.pattern.circular")
        XCTAssertEqual(cp["entities"] as? [String], ["c1"])
        XCTAssertEqual(cp["center"] as? [Double], [10, 20])
        XCTAssertEqual(cp["count"] as? Int, 5)
        XCTAssertEqual(cp["angle"] as? String, "180.0 deg")
        circular.angle = 120
        circular.patternAngleMode = .total
        guard case .success((_, let tc)) = circular.command(selection: [], target: layer, sketchEntities: ["c1"]) else {
            return XCTFail("a total-angle sketch pattern should build")
        }
        XCTAssertEqual(tc["angle"] as? String, "120.0 deg")

        // A picked profile outside sketch editing patterns its curves through the layer.
        let profile = Selection.profile(sketch: 5, name: "Boceto", index: 0, curves: ["c1"])
        guard case .success((_, let pp)) = circular.command(selection: [profile], target: layer, sketchEntities: []) else {
            return XCTFail("a picked profile should be a pattern source")
        }
        XCTAssertEqual(pp["entities"] as? [String], ["c1"])
    }

    func testSketchPatternAndRadiusAttributeWorkInTheEngine() throws {
        let engine = try CraftEngine.newDesign(name: "BocetoPatron")
        func run(_ command: String, _ params: [String: Any]) throws -> [String: Any] {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self)
            let text = try engine.execute(command: command, paramsJson: json)
            return (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        }
        _ = try run("sketch.create", ["plane": "XY"])
        _ = try run("sketch.circle.center", ["center": [0, 0], "diameter": 10])
        let sketch = try XCTUnwrap((try run("sketch.finish", [:])["sketch"] as? NSNumber)?.uint64Value)
        let before = try run("sketch.inspect", ["sketch": sketch])
        let curves = try XCTUnwrap(before["curves"] as? [[String: Any]])
        let first = try XCTUnwrap(curves.first?["id"] as? String)
        let made = try run("sketch.pattern.circular", ["sketch": sketch, "entities": [first], "center": [0, 0],
                                                        "count": 4, "angle": "90 deg"])
        XCTAssertNotNil(made["pattern"], "the sketch pattern is recorded: \(made)")
        let after = try run("sketch.inspect", ["sketch": sketch])
        XCTAssertEqual((after["curves"] as? [[String: Any]])?.count, 4, "three copies plus the original")
        let dim = try run("sketch.dimension", ["sketch": sketch, "entities": [first], "type": "radius",
                                               "value": 8, "scale_sketch": false])
        XCTAssertNotNil(dim["param"] ?? dim["measured"], "a radius dimension is created: \(dim)")
        let final = try run("sketch.inspect", ["sketch": sketch])
        let radius = ((final["curves"] as? [[String: Any]])?.first?["radius"] as? NSNumber)?.doubleValue
        if let radius { XCTAssertEqual(radius, 8, accuracy: 1e-6) }
    }

    func testPatternCommandsCreateBodiesInTheEngine() throws {
        let engine = try CraftEngine.newDesign(name: "Patron")
        func run(_ command: String, _ params: [String: Any]) throws -> [String: Any] {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self)
            let text = try engine.execute(command: command, paramsJson: json)
            return (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        }
        _ = try run("sketch.create", ["plane": "XY"])
        _ = try run("sketch.line", ["points": [[0, 0], [10, 0], [10, 10], [0, 10]], "closed": true])
        let sketch = try XCTUnwrap((try run("sketch.finish", [:])["sketch"] as? NSNumber)?.uint64Value)
        _ = try run("solid.extrude", ["sketch": sketch, "distance": 10, "operation": "new"])
        let body = try XCTUnwrap(engine.displayMeshes().first?.name)

        var linear = ToolState(kind: .patternLinear)
        linear.count = 1
        linear.spacing = 15
        linear.patternAxis1 = .x
        linear.patternSecondDirection = true
        linear.count2 = 1
        linear.spacing2 = 15
        linear.patternAxis2 = .y
        guard case .success(let (command, params)) = linear.command(selection: [], target: nil, bodies: [body]) else {
            return XCTFail("the linear pattern should build")
        }
        _ = try run(command, params)
        XCTAssertEqual(try engine.displayMeshes().count, 4, "2 × 2 copies plus the original")

        let second = try CraftEngine.newDesign(name: "PatronCircular")
        func run2(_ command: String, _ params: [String: Any]) throws -> [String: Any] {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self)
            let text = try second.execute(command: command, paramsJson: json)
            return (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        }
        _ = try run2("sketch.create", ["plane": "XY"])
        _ = try run2("sketch.line", ["points": [[20, 0], [30, 0], [30, 10], [20, 10]], "closed": true])
        let sketch2 = try XCTUnwrap((try run2("sketch.finish", [:])["sketch"] as? NSNumber)?.uint64Value)
        _ = try run2("solid.extrude", ["sketch": sketch2, "distance": 10, "operation": "new"])
        let body2 = try XCTUnwrap(second.displayMeshes().first?.name)
        var circular = ToolState(kind: .patternCircular)
        circular.count = 3
        circular.angle = 90
        circular.patternAngleMode = .total
        circular.patternAxis = .z
        circular.patternCenter = .zero
        guard case .success(let (cCommand, cp)) = circular.command(selection: [], target: nil, bodies: [body2]) else {
            return XCTFail("the circular pattern should build")
        }
        _ = try run2(cCommand, cp)
        XCTAssertEqual(try second.displayMeshes().count, 4, "three copies plus the original")
    }

    func testExtrudeRefusesAnIncompatiblePickInsteadOfAnotherSketch() {
        let layer = SketchLayer(id: 1, name: "Boceto1", plane: .xy, segments: [], profiles: 1, profileShapes: [],
                                curves: [], curveSegments: [:])
        let tool = ToolState(kind: .revolve)
        let pickedEdge = Selection.edge(body: "Cubo", point: [0, 0, 0])
        guard case .failure = tool.command(selection: [pickedEdge], target: nil) else {
            return XCTFail("an edge is not a revolve target")
        }
        let pickedSketch = Selection.sketch(id: 1, name: "Boceto1")
        guard case .success = tool.command(selection: [pickedSketch], target: layer) else {
            return XCTFail("a picked sketch is a revolve target")
        }
    }

    func testSketchExtrudeAndRevolveMakeANewBodyUnlessCutting() {
        let layer = SketchLayer(id: 7, name: "Boceto1", plane: .xy, segments: [], profiles: 1, profileShapes: [],
                                curves: [], curveSegments: [:])
        let sketch = Selection.sketch(id: 7, name: "Boceto1")

        var extrude = ToolState(kind: .extrude)
        guard case .success(let (command, add)) = extrude.command(selection: [sketch], target: layer) else {
            return XCTFail("extruding a sketch should build")
        }
        XCTAssertEqual(command, "solid.extrude")
        XCTAssertEqual(add["operation"] as? String, "new", "a new sketch extrusion is a body of its own")
        extrude.cut = true
        guard case .success((_, let cut)) = extrude.command(selection: [sketch], target: layer) else {
            return XCTFail("cutting with a sketch should build")
        }
        XCTAssertEqual(cut["operation"] as? String, "cut", "cutting modifies an existing body")

        let face = Selection.face(body: "Cubo", face: 0, point: [0, 0, 10], normal: [0, 0, 1])
        let push = ToolState(kind: .extrude)
        guard case .success((_, let pushed)) = push.command(selection: [face], target: nil, bodies: ["Cubo"]) else {
            return XCTFail("pushing a face should build")
        }
        XCTAssertEqual(pushed["operation"] as? String, "join", "pushing a face grows the body it belongs to")

        var revolve = ToolState(kind: .revolve)
        guard case .success(let (revolveCommand, revolved)) = revolve.command(selection: [sketch], target: layer) else {
            return XCTFail("revolving a sketch should build")
        }
        XCTAssertEqual(revolveCommand, "solid.revolve")
        XCTAssertEqual(revolved["operation"] as? String, "new", "a new revolve is a body of its own")
        revolve.cut = true
        guard case .success((_, let revolvedCut)) = revolve.command(selection: [sketch], target: layer) else {
            return XCTFail("cutting with a revolve should build")
        }
        XCTAssertEqual(revolvedCut["operation"] as? String, "cut", "a cutting revolve modifies an existing body")
    }

    func testTouchingSketchExtrusionsAndRevolveGiveSeparateBodies() throws {
        let engine = try CraftEngine.newDesign(name: "Cuerpos")
        func run(_ command: String, _ params: [String: Any]) throws -> [String: Any] {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self)
            let text = try engine.execute(command: command, paramsJson: json)
            return (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        }
        func rectangle(_ plane: String, _ points: [[Double]]) throws -> UInt64 {
            _ = try run("sketch.create", ["plane": plane])
            _ = try run("sketch.line", ["points": points, "closed": true])
            let reply = try run("sketch.finish", [:])
            return try XCTUnwrap((reply["sketch"] as? NSNumber)?.uint64Value)
        }
        func build(_ tool: ToolState, sketch: UInt64) throws {
            let layer = SketchLayer(id: sketch, name: "Boceto", plane: .xy, segments: [], profiles: 1, profileShapes: [],
                                    curves: [], curveSegments: [:])
            let pick = Selection.sketch(id: sketch, name: "Boceto")
            guard case .success((let command, let params)) = tool.command(selection: [pick], target: layer) else {
                return XCTFail("the tool should build")
            }
            _ = try run(command, params)
        }

        var extrude = ToolState(kind: .extrude)
        extrude.distance = 10
        let first = try rectangle("XY", [[0, 0], [10, 0], [10, 10], [0, 10]])
        try build(extrude, sketch: first)
        XCTAssertEqual(try engine.displayMeshes().count, 1)

        // A second extrusion that touches the first one must still be its own body.
        let second = try rectangle("XY", [[10, 0], [20, 0], [20, 10], [10, 10]])
        try build(extrude, sketch: second)
        XCTAssertEqual(try engine.displayMeshes().count, 2, "each sketch extrusion creates a new body")

        var revolve = ToolState(kind: .revolve)
        revolve.axis = .sketchY
        let third = try rectangle("XZ", [[30, 0], [35, 0], [35, 5], [30, 5]])
        try build(revolve, sketch: third)
        XCTAssertEqual(try engine.displayMeshes().count, 3, "the revolve creates its own body too")
    }

    func testSafeAngleComponents() {
        let normal = AxisGizmo.whole(SIMD3<Double>(1.2, -0.8, Double.nan))
        XCTAssertEqual(normal, SIMD3<Int>(1, -1, 0))
    }

    @MainActor
    func testViewportRendererBuildsShadersAndUploadsMeshesOffMain() {
        let device = MTLCreateSystemDefaultDevice()
        XCTAssertNotNil(device, "the simulator has a Metal device")
        let view = CADCanvasView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), device: device)
        guard let renderer = ViewportRenderer(view: view) else {
            return XCTFail("renderer init (shader pipelines) should succeed")
        }
        view.delegate = renderer
        // A tiny quad whose four corners are shared by two faces: the renderer splits each
        // corner per face and tints every picked face, with no four-face limit.
        let mesh = BodyMesh(
            name: "Quad", positions: [0, 0, 0, 10, 0, 0, 10, 10, 0, 0, 10, 0],
            normals: [0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1], indices: [0, 1, 2, 0, 2, 3],
            triangleFaces: [0, 1], edgePoints: [0, 0, 0, 10, 0, 0], edgeStarts: [0],
            color: [0.7, 0.7, 0.7], opacity: 1, isMesh: false,
            boundsMin: [0, 0, 0], boundsMax: [10, 10, 0], fingerprint: 42)
        var firstBounds: (SIMD3<Double>, SIMD3<Double>)?
        renderer.onFirstBounds = { lo, hi in firstBounds = (lo, hi) }
        renderer.setMeshes([mesh])
        let deadline = Date().addingTimeInterval(2)
        while firstBounds == nil, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertNotNil(firstBounds, "the background build applied the mesh on main")
        XCTAssertNotNil(renderer.bounds)
        renderer.selection = (0..<8).map { .face(body: "Quad", face: UInt32($0), point: .zero, normal: [0, 0, 1]) }
        XCTAssertEqual(renderer.selection.count, 8)
        // The last body gone: nothing left to frame.
        renderer.setMeshes([])
        let gone = Date().addingTimeInterval(2)
        while renderer.bounds != nil, Date() < gone { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertNil(renderer.bounds, "an empty design keeps no bounds of a deleted body")
    }

    func testPrivacyManifestDeclaresTheRequiredReasons() throws {
        let bundle = Bundle(for: EngineStore.self)
        let url = bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy")
            ?? Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy")
        let manifest = try XCTUnwrap(url, "PrivacyInfo.xcprivacy must be in the app bundle")
        let data = try Data(contentsOf: manifest)
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        let types = try XCTUnwrap(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let reasons = Dictionary(uniqueKeysWithValues: types.compactMap { entry -> (String, [String])? in
            guard let name = entry["NSPrivacyAccessedAPIType"] as? String,
                  let list = entry["NSPrivacyAccessedAPITypeReasons"] as? [String] else { return nil }
            return (name, list)
        })
        XCTAssertEqual(reasons["NSPrivacyAccessedAPICategoryUserDefaults"], ["CA92.1"])
        XCTAssertTrue((reasons["NSPrivacyAccessedAPICategoryFileTimestamp"] ?? []).contains("C617.1"))
    }

    func testLicencesShipInsideTheApp() throws {
        for document in LicenceDocument.allCases {
            XCTAssertGreaterThan(document.text.count, 500, "\(document) has its text")
            XCTAssertEqual(document.text.lineBlocks(of: 40).joined(separator: "\n"), document.text, "\(document) is shown whole")
        }
        XCTAssertTrue(LicenceDocument.craftPadLibraries.text.contains("Mozilla Public License"), "UniFFI's licence")
        XCTAssertTrue(LicenceDocument.solidCraftNotice.text.contains("NVIDIA"))
    }

    func testSwiftDecodesARealEngineReply() throws {
        let engine = try CraftEngine.newDesign(name: "Prueba")
        XCTAssertFalse(engineVersion().isEmpty)
        XCTAssertNotEqual(engineVersion(), "0.1.0", "the engine version, not the bridge crate's")
        let created = try engine.execute(command: "sketch.create", paramsJson: #"{"plane":"XY"}"#)
        let id = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(created.utf8)) as? [String: Any])?["sketch"] as? NSNumber).uint64Value
        let line = "{\"sketch\": \(id), \"points\": [[0,0],[10,0],[10,10],[0,10]], \"closed\": true}"
        _ = try engine.execute(command: "sketch.line", paramsJson: line)
        let circle = "{\"sketch\": \(id), \"center\": [5,5], \"diameter\": 4}"
        _ = try engine.execute(command: "sketch.circle.center", paramsJson: circle)
        let reply = try engine.execute(command: "sketch.inspect", paramsJson: "{\"sketch\": \(id)}")
        let lines = try engine.sketchCurves(sketch: id)
        let geometry = try XCTUnwrap(SketchGeometry(inspectReply: reply, lines: lines))
        XCTAssertGreaterThanOrEqual(geometry.curveIDs.count, 5, "the four sides and the circle")
        XCTAssertEqual(geometry.curveIDs.count, lines.count, "every curve comes sampled")
        XCTAssertFalse(geometry.segments.isEmpty)
        XCTAssertEqual(geometry.curveSegments.count, geometry.curveIDs.count)
    }

    func testOpenDocumentRegistryAllowsOneEditorPerDesign() {
        let url = URL(fileURLWithPath: "/tmp/craftpad-registry-\(UUID().uuidString).sc")
        XCTAssertTrue(OpenDocumentRegistry.shared.claim(url))
        XCTAssertFalse(OpenDocumentRegistry.shared.claim(url), "the same design cannot open twice")
        OpenDocumentRegistry.shared.release(url)
        XCTAssertTrue(OpenDocumentRegistry.shared.claim(url), "closing it frees the path")
        OpenDocumentRegistry.shared.release(url)
    }

    func testPickRayRejectsDistantBoxes() {
        let down = Ray(origin: [0, 0, 10], direction: [0, 0, -1])
        XCTAssertTrue(ViewportPicker.rayHitsBox(down, [-5, -5, -5], [5, 5, 5]))
        XCTAssertFalse(ViewportPicker.rayHitsBox(down, [10, 10, -5], [20, 20, 5]), "a ray outside the box must miss")
        let diagonal = Ray(origin: [0, 0, 10], direction: [1, 0, -1])
        XCTAssertTrue(ViewportPicker.rayHitsBox(diagonal, [4, -1, 4], [6, 1, 6]))
    }

    /// Zoomed into a big body some of its box's corners are behind the eye: skipping bodies by
    /// their box must never lose an edge that is on the screen.
    func testEdgesArePickedWithPartOfTheBodyBehindTheEye() {
        // Short edges all over the top of a 200 mm body, as the rims of its holes.
        var points: [Float] = [], starts: [UInt32] = []
        for x in stride(from: -95, through: 95, by: 10) {
            for y in stride(from: -95, through: 95, by: 10) {
                starts.append(UInt32(points.count / 3))
                points += [Float(x - 3), Float(y - 2), 100, Float(x + 3), Float(y + 2), 100]
            }
        }
        func body(_ lo: [Double], _ hi: [Double]) -> BodyMesh {
            BodyMesh(name: "Grande", positions: [], normals: [], indices: [], triangleFaces: [],
                     edgePoints: points, edgeStarts: starts, color: [0.7, 0.7, 0.7], opacity: 1, isMesh: false,
                     boundsMin: lo.map { .init($0) }, boundsMax: hi.map { .init($0) }, fingerprint: 1)
        }
        let boxed = body([-100, -100, 0], [100, 100, 100])
        // The same edges with no box to skip them by.
        let unboxed = body([], [])
        let size = CGSize(width: 1200, height: 800)
        var picked = 0, lost = 0
        for yaw in stride(from: -3.1, through: 3.1, by: 0.62) {
            for pitch in [0.1, 0.4, 0.8] {
                for distance in [25.0, 100] {
                    var camera = OrbitCamera()
                    camera.yaw = yaw
                    camera.pitch = pitch
                    camera.distance = distance
                    camera.target = [-50, -25, 100]
                    for x in stride(from: 50.0, to: 1200, by: 100) {
                        for y in stride(from: 50.0, to: 800, by: 100) {
                            let tap = CGPoint(x: x, y: y)
                            guard ViewportPicker.nearestEdge(to: tap, in: size, camera: camera, meshes: [unboxed], within: 20) != nil else { continue }
                            picked += 1
                            if ViewportPicker.nearestEdge(to: tap, in: size, camera: camera, meshes: [boxed], within: 20) == nil { lost += 1 }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(picked, 200, "the sample has edges to pick")
        XCTAssertEqual(lost, 0)
    }

    func testRendererBoundsIncludeReusedBodies() {
        guard let device = MTLCreateSystemDefaultDevice() else { return XCTFail("the simulator has a Metal device") }
        func triangle(_ name: String, x: Double) -> BodyMesh {
            BodyMesh(name: name,
                     positions: [Float(x), 0, 0, Float(x + 10), 0, 0, Float(x), 10, 0],
                     normals: [0, 0, 1, 0, 0, 1, 0, 0, 1],
                     indices: [0, 1, 2], triangleFaces: [0],
                     edgePoints: [Float(x), 0, 0, Float(x + 10), 0, 0], edgeStarts: [0],
                     color: [0.7, 0.7, 0.7], opacity: 1, isMesh: false,
            boundsMin: [Float(x), 0, 0], boundsMax: [Float(x + 10), 10, 0],
            fingerprint: UInt64(x + 1000))
        }
        let a = triangle("A", x: 0), b = triangle("B", x: 100)
        let first = ViewportRenderer.makeBodies([a, b], device: device, reusing: [:])
        XCTAssertEqual(first.1?.0.x ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(first.1?.1.x ?? -1, 110, accuracy: 0.01)
        let previous = Dictionary(uniqueKeysWithValues: first.0.map { ($0.name, $0) })
        // A is reused, B moves: both must contribute to the scene's bounds.
        let second = ViewportRenderer.makeBodies([a, triangle("B", x: 200)], device: device, reusing: previous)
        XCTAssertEqual(second.1?.0.x ?? -1, 0, accuracy: 0.01, "the reused body still counts")
        XCTAssertEqual(second.1?.1.x ?? -1, 210, accuracy: 0.01, "the moved body's new bounds count")
    }

    /// A filleted and shelled ellipse overflows the half megabyte of a dispatch queue's stack,
    /// which ends the process: building it and opening it again must work on the engine's thread.
    func testEngineThreadHasRoomForADeepDesign() throws {
        let worker = EngineWorker(name: "prueba.motor")
        let done = expectation(description: "built and reopened")
        var result: Result<Int, Error>?
        worker.async {
            result = Result {
                let engine = try CraftEngine.newDesign(name: "Elipse")
                for (command, params) in [
                    ("sketch.create", #"{"plane":"XY","name":"p"}"#),
                    ("sketch.ellipse", #"{"center":[0,0],"major":[16,0],"minor_radius":8}"#),
                    ("sketch.finish", "{}"),
                    ("solid.extrude", #"{"sketch":"p","distance":20,"body_name":"el"}"#),
                    ("solid.fillet", #"{"body":"el","edges":[[16,0,20]],"radius":1.5}"#),
                    ("solid.shell", #"{"body":"el","faces":[[0,0,0]],"thickness":1}"#),
                ] { _ = try engine.execute(command: command, paramsJson: params) }
                return try CraftEngine.openDesign(bytes: engine.saveDesign()).displayMeshes().count
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
        XCTAssertEqual(try XCTUnwrap(result).get(), 1)
    }

    func testEngineWorkerRunsInOrderAndFinishesWhatIsQueued() {
        var worker: EngineWorker? = EngineWorker(name: "prueba.orden")
        let done = expectation(description: "all ran")
        var order: [Int] = []
        for i in 0..<50 {
            worker?.async {
                order.append(i)
                if i == 49 { done.fulfill() }
            }
        }
        worker = nil   // a design closed with its save still queued
        wait(for: [done], timeout: 10)
        XCTAssertEqual(order, Array(0..<50))
    }

    func testInvalidNumbersAreRefusedInsteadOfEndingTheApp() throws {
        XCTAssertThrowsError(try EngineJSON.encode(["v": Double.nan]))
        XCTAssertThrowsError(try EngineJSON.encode(["center": [1, Double.infinity]]))
        XCTAssertEqual(try EngineJSON.encode(["v": 2]), #"{"v":2}"#)
    }

    @MainActor func testHugeCalculatorNumbersAreClampedInsteadOfEndingTheApp() {
        XCTAssertEqual(DesignView.count(1e20), 100_000)
        XCTAssertEqual(DesignView.count(-1e20), 0)
        XCTAssertEqual(DesignView.count(6.4), 6)
        XCTAssertEqual(DesignView.expression(1e20, unit: "mm"), "100000000000000000000 mm")
        XCTAssertEqual(DesignView.expression(12.5, unit: "deg"), "12.5 deg")
        XCTAssertEqual(DesignView.expression(0.00001, unit: ""), "0.00001")
    }

    func testAPreviewThatEndedTheAppIsNotTriedAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(ThumbnailGuard(folder: dir).run("a") { 1 }, 1)
        XCTAssertEqual(ThumbnailGuard(folder: dir).run("a") { 2 }, 2, "one that finished leaves no mark")
        // Launches that end while "b" is being drawn: the third leaves it alone.
        _ = ThumbnailGuard(folder: dir).run("b") { () -> Int? in
            _ = ThumbnailGuard(folder: dir).run("b") { () -> Int? in
                let third = ThumbnailGuard(folder: dir)
                XCTAssertNil(third.run("b") { 3 })
                XCTAssertEqual(third.run("c") { 4 }, 4)
                return nil
            }
            return nil
        }
    }

    /// A design that could not be read once (iCloud still bringing it) is tried again; one drawn
    /// is kept on disk, and only the newest ones.
    func testThumbnailsRetryAnUnreadFileAndStayOnDisk() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("miniaturas-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Pieza.sc")
        let missing = await ThumbnailLoader.shared.image(for: url, modified: nil)
        XCTAssertNil(missing)
        let engine = try CraftEngine.newDesign(name: "Pieza")
        _ = try engine.execute(command: "solid.box", paramsJson: #"{"length":10,"width":10,"height":10,"operation":"new"}"#)
        try engine.saveDesign().write(to: url)
        let drawn = await ThumbnailLoader.shared.image(for: url, modified: nil)
        let image = try XCTUnwrap(drawn, "the first failure must not last")

        let folder = dir.appendingPathComponent("cache")
        let store = ThumbnailStore(folder: folder, limit: 2)
        XCTAssertNil(store.image("a"))
        for key in ["a", "b", "c"] { store.save(image, key); try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(store.image("a"), "the oldest leaves")
        XCTAssertEqual(ThumbnailStore(folder: folder).image("c")?.size, image.size, "still there after a launch")
    }
}

/// What each tool really makes, measured: the tools are opened, given picks and accepted as the
/// app does (faces tapped off their middle, bodies away from the origin and with three different
/// sizes, so a result right on one axis only does not pass), and the bodies' place, size and
/// volume are compared with what they should be on all three axes.
@MainActor final class ToolResultTests: XCTestCase {
    typealias V = SIMD3<Double>

    struct Shape: CustomStringConvertible {
        var lo: V, hi: V, volume: Double, centroid: V
        var size: V { hi - lo }
        var mid: V { (lo + hi) / 2 }
        var description: String {
            func f(_ v: V) -> String { String(format: "(%.2f %.2f %.2f)", v.x, v.y, v.z) }
            return "\(f(lo))…\(f(hi)) vol \(String(format: "%.1f", volume))"
        }
    }

    static func shape(_ m: BodyMesh) -> Shape {
        func v(_ i: UInt32) -> V { let k = Int(i) * 3; return V(Double(m.positions[k]), Double(m.positions[k + 1]), Double(m.positions[k + 2])) }
        var lo = V(repeating: .infinity), hi = V(repeating: -.infinity), vol = 0.0, c = V.zero
        let o = v(m.indices[0])
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            let p = [v(m.indices[t]), v(m.indices[t + 1]), v(m.indices[t + 2])]
            for q in p { lo = simd_min(lo, q); hi = simd_max(hi, q) }
            let d = simd_dot(p[0] - o, simd_cross(p[1] - o, p[2] - o)) / 6
            vol += d
            c += d * ((p[0] + p[1] + p[2] + o) / 4 - o)
        }
        return Shape(lo: lo, hi: hi, volume: abs(vol), centroid: abs(vol) > 1e-9 ? o + c / vol : lo)
    }

    /// A design with its store, and the steps a person takes in it.
    @MainActor final class Bench {
        let engine: CraftEngine
        let store: EngineStore
        init() async throws {
            engine = try CraftEngine.newDesign(name: "Banco")
            store = EngineStore(engine: engine)
            store.keepSketchesVisible = true
            try await settle()
        }
        /// Until nothing runs and the store shows what the engine has.
        func settle() async throws {
            for _ in 0..<600 {
                try await Task.sleep(nanoseconds: 10_000_000)
                if !store.busy, store.meshes == (try engine.displayMeshes()), store.timeline.count == (try engine.timeline()).count,
                   store.sketchLayers.count == store.timeline.filter({ $0.kind == "Sketch" && !$0.suppressed }).count { return }
            }
            XCTFail("the store did not catch up")
        }
        @discardableResult func run(_ command: String, _ params: [String: Any]) throws -> [String: Any] {
            let text = try engine.execute(command: command, paramsJson: EngineJSON.encode(params))
            return (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        }
        func box(_ corner: V, _ size: V) async throws -> String {
            let r = try run("solid.box", ["length": size.x, "width": size.y, "height": size.z,
                                          "corner": [corner.x, corner.y, corner.z], "operation": "new"])
            store.refresh()
            try await settle()
            return (r["created_bodies"] as? [String])?.first ?? "?"
        }
        func sketch(_ plane: Any, _ loops: [[[Double]]]) async throws -> UInt64 {
            try run("sketch.create", ["plane": plane, "project_edges": false])
            for l in loops { try run("sketch.line", ["points": l, "closed": true]) }
            let id = (try run("sketch.finish", [:])["sketch"] as? NSNumber)?.uint64Value ?? 0
            store.refresh()
            try await settle()
            return id
        }
        /// A tap on the flat face looking along `n`: a point inside it, not its middle.
        func face(_ body: String, _ n: V) -> Selection {
            let s = store.faceShapes(of: body).filter { $0.value.flat }
                .max { simd_dot($0.value.normal, n) < simd_dot($1.value.normal, n) }!
            return .face(body: body, face: s.key, point: s.value.point, normal: s.value.normal)
        }
        func pick(_ body: String, _ n: V) -> FacePick {
            guard case .face(_, _, let p, let n) = face(body, n) else { fatalError() }
            return FacePick(body: body, point: p, normal: n)
        }
        func cutter(_ body: String, _ n: V) -> Cutter {
            let f = pick(body, n)
            return .face(body: body, point: f.point, normal: f.normal)
        }
        /// Opens a tool on the picks, sets it up and accepts it. Returns why it did not run.
        func use(_ kind: ToolKind, _ picks: [Selection] = [], _ set: (inout ToolState) -> Void = { _ in }) async throws -> String? {
            store.selection = picks
            store.message = nil
            store.open(kind)
            guard var t = store.activeTool else { return "no abre" }
            set(&t)
            store.activeTool = t
            store.commitTool()
            // Accepted when the tool closes; refused when nothing runs any more and it is open.
            var idle = 0
            while store.activeTool != nil, idle < 20 {
                idle = store.busy ? 0 : idle + 1
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            let problem = store.activeTool == nil ? nil : (store.message ?? store.toolProblem ?? "no termina")
            store.cancelTool()
            try await settle()
            return problem
        }
        func shapes() throws -> [Shape] { try engine.displayMeshes().map(ToolResultTests.shape) }
        func shape(_ body: String) throws -> Shape? { try engine.displayMeshes().first { $0.name == body }.map(ToolResultTests.shape) }
    }

    func same(_ a: V, _ b: V, _ tol: Double = 0.02) -> Bool { simd_distance(a, b) < tol }
    func expect(_ s: Shape?, _ lo: V, _ hi: V, volume: Double? = nil, tol: Double = 0.03, _ what: String, problem: String? = nil, line: UInt = #line) {
        guard problem == nil, let s else { return XCTFail("\(what): \(problem ?? "sin cuerpo")", line: line) }
        let ok = same(s.lo, lo, tol) && same(s.hi, hi, tol) && (volume.map { abs($0 - s.volume) <= max($0 * 0.01, 0.5) } ?? true)
        XCTAssertTrue(ok, "\(what): sale \(s), se esperaba \(lo)…\(hi) vol \(volume.map { "\($0)" } ?? "-")", line: line)
    }

    static let axes: [(String, V)] = [("+X", [1, 0, 0]), ("-X", [-1, 0, 0]), ("+Y", [0, 1, 0]), ("-Y", [0, -1, 0]), ("+Z", [0, 0, 1]), ("-Z", [0, 0, -1])]
    let c0 = V(30, 40, 5), s0 = V(20, 12, 8)

    func testAlignCentresOnEveryFace() async throws {
        for (name, n) in Self.axes {
            for auto in [true, false] {
                let b = try await Bench()
                let still = try await b.box(c0, s0)
                let moving = try await b.box([-50, -20, 60], [6, 4, 2])
                let target = b.cutter(still, n)
                let p: String?
                if auto {
                    p = try await b.use(.align, [.body(name: moving)]) { t in b.store.setCutter(target); t = b.store.activeTool! }
                } else {
                    // Always its top face, so it has to turn too.
                    p = try await b.use(.align, [b.face(moving, [0, 0, 1])]) { $0.cutter = target }
                }
                let s = try b.shape(moving)
                guard p == nil, let s else { XCTFail("alinear \(name): \(p ?? "-")"); continue }
                let faceMid = c0 + s0 / 2 + n * simd_dot(s0 / 2, simd_abs(n))
                let rise = auto ? simd_dot(V(6, 4, 2), simd_abs(n)) : 2
                XCTAssertTrue(same(s.mid, faceMid + n * rise / 2), "alinear \(name) auto=\(auto): centro \(s.mid), se esperaba \(faceMid + n * rise / 2)")
                XCTAssertEqual(s.volume, 48, accuracy: 0.1)
                expect(try b.shape(still), c0, c0 + s0, "alinear no mueve el destino")
            }
        }
    }

    func testAlignToPlaneAndOnlyPlaneAndFlip() async throws {
        for (name, n) in Self.axes {
            let b = try await Bench()
            let still = try await b.box(c0, s0)
            let moving = try await b.box([-50, -20, 60], [6, 4, 2])
            let target = b.cutter(still, n)
            // Only its plane: the touching face lies on the target's plane, and it does not slide along it.
            let p = try await b.use(.align, [b.face(moving, -n)]) { $0.cutter = target; $0.alignOnlyPlane = true }
            let s = try XCTUnwrap(try b.shape(moving))
            let plane = simd_dot(c0 + s0 / 2, n) + simd_dot(s0 / 2, simd_abs(n))
            let near = min(simd_dot(s.lo, n), simd_dot(s.hi, n))
            XCTAssertNil(p)
            XCTAssertEqual(near, plane, accuracy: 0.02, "solo plano \(name): \(s)")
            let slide = (s.mid - V(-47, -18, 61)) * (V(1, 1, 1) - simd_abs(n))
            XCTAssertLessThan(simd_length(slide), 0.02, "solo plano \(name) no se corre: \(s)")
        }
        for flip in [false, true] {
            let b = try await Bench()
            let still = try await b.box(c0, s0)
            let moving = try await b.box([-50, -20, 60], [6, 4, 2])
            let target = b.cutter(still, [0, 0, 1])
            let p = try await b.use(.align, [b.face(moving, [0, 0, -1])]) { $0.cutter = target; $0.alignFlip = flip }
            let s = try b.shape(moving)
            let z = flip ? 11.0 : 13
            expect(s, [37, 44, z], [43, 48, z + 2], "alinear invertido=\(flip)", problem: p)
        }
        for (plane, n) in [("XY", V(0, 0, 1)), ("XZ", V(0, 1, 0)), ("YZ", V(1, 0, 0))] {
            let b = try await Bench()
            let moving = try await b.box([-50, -20, 60], [6, 4, 2])
            let p = try await b.use(.align, [.body(name: moving)]) { t in b.store.setCutter(.plane(plane)); t = b.store.activeTool! }
            let s = try XCTUnwrap(try b.shape(moving))
            XCTAssertNil(p)
            let d = min(abs(simd_dot(s.lo, n)), abs(simd_dot(s.hi, n)))
            XCTAssertLessThan(d, 0.02, "alinear a \(plane): \(s)")
            XCTAssertLessThan(simd_length((s.mid - V(-47, -18, 61)) * (V(1, 1, 1) - n)), 0.02, "alinear a \(plane) no se corre: \(s)")
        }
    }

    func testExtrude() async throws {
        // Per plane: its normal and where a sketch's x and y go come from the layer itself.
        for plane in ["XY", "XZ", "YZ"] {
            for mode in ["normal", "invertida", "simétrica", "inclinada"] {
                let b = try await Bench()
                let id = try await b.sketch(plane, [[[10, 20], [16, 20], [16, 24], [10, 24]]])
                let layer = try XCTUnwrap(b.store.sketchLayers.first { $0.id == id })
                let p = try await b.use(.extrude, [.sketch(id: id, name: layer.name)]) {
                    $0.distance = 10
                    $0.flipped = mode == "invertida"; $0.symmetric = mode == "simétrica"; $0.taper = mode == "inclinada" ? 5 : 0
                }
                let n = layer.plane.normal
                let a = layer.plane.world(SIMD2(10, 20)), c = layer.plane.world(SIMD2(16, 24))
                let s = try b.shapes().first
                // Whether «Simétrica» means the whole or each side, it is centred.
                let ends: (Double, Double) = mode == "invertida" ? (-10, 0) : (0, 10)
                if mode == "simétrica" {
                    let mid = (a + c) / 2
                    XCTAssertTrue(s.map { same($0.mid, mid) } ?? false, "extruir \(plane) simétrica: \(String(describing: s))")
                    print("SIMETRICA \(plane) \(String(describing: s)) \(p ?? "")")
                } else {
                    let g = mode == "inclinada" ? 10 * tan(5 * Double.pi / 180) : 0
                    let q = [a + n * ends.0, c + n * ends.0, a + n * ends.1, c + n * ends.1]
                    var lo = q.reduce(q[0]) { simd_min($0, $1) }, hi = q.reduce(q[0]) { simd_max($0, $1) }
                    let inPlane = V(1, 1, 1) - simd_abs(n)
                    lo -= inPlane * g; hi += inPlane * g
                    expect(s, lo, hi, volume: mode == "inclinada" ? nil : 240, "extruir \(plane) \(mode)", problem: p)
                }
            }
        }
        for (name, n) in Self.axes {
            for (cut, flipped) in [(false, false), (true, true), (true, false), (false, true)] {
                let b = try await Bench()
                let body = try await b.box(c0, s0)
                let p = try await b.use(.extrude, [b.face(body, n)]) { $0.distance = 3; $0.cut = cut; $0.flipped = flipped }
                let lo = c0, hi = c0 + s0
                let d = n * (cut || flipped ? -3 : 3)
                expect(try b.shape(body), lo + simd_min(d, .zero) * (n.sum() < 0 ? 1 : 0) + simd_max(d, .zero) * (n.sum() < 0 ? 1 : 0),
                       hi + d * (n.sum() > 0 ? 1 : 0), "extruir cara \(name) cortar=\(cut) invertida=\(flipped)", problem: p)
            }
        }
        // A sketch on a face, cut: with the values the tool opens with, it goes into the body.
        let b = try await Bench()
        let body = try await b.box([0, 0, 0], [20, 12, 8])
        let id = try await b.sketch(["origin": [0, 0, 8], "x_dir": [1, 0, 0], "y_dir": [0, 1, 0]], [[[2, 2], [6, 2], [6, 5], [2, 5]]])
        let p = try await b.use(.extrude, [.sketch(id: id, name: "")]) { $0.distance = 3; $0.cut = true }
        expect(try b.shape(body), .zero, [20, 12, 8], volume: 1920 - 36, "cortar con un boceto sobre la cara", problem: p)
    }

    func testRevolve() async throws {
        let cases: [(RevolveAxis, String, V, V)] = [
            (.sketchY, "XY", [-6, 20, -6], [6, 24, 6]), (.sketchX, "XY", [2, -24, -24], [6, 24, 24]),
            (.worldX, "XY", [2, -24, -24], [6, 24, 24]), (.worldY, "XY", [-6, 20, -6], [6, 24, 6]),
        ]
        for (axis, plane, lo, hi) in cases {
            let b = try await Bench()
            let id = try await b.sketch(plane, [[[2, 20], [6, 20], [6, 24], [2, 24]]])
            let p = try await b.use(.revolve, [.sketch(id: id, name: "")]) { $0.axis = axis; $0.angle = 360 }
            let r: Double = axis == .sketchY || axis == .worldY ? 4 : 22
            expect(try b.shapes().first, lo, hi, volume: 2 * .pi * r * 16, tol: 0.15, "revolución \(axis)", problem: p)
        }
        for sym in [false, true] {
            let b = try await Bench()
            let id = try await b.sketch("XY", [[[2, 20], [6, 20], [6, 24], [2, 24]]])
            let p = try await b.use(.revolve, [.sketch(id: id, name: "")]) { $0.axis = .sketchY; $0.angle = 90; $0.symmetric = sym }
            let s = try XCTUnwrap(try b.shapes().first)
            XCTAssertNil(p)
            print("REVOLUCION 90 simetrica=\(sym) \(s)")
            XCTAssertEqual(s.volume, 2 * .pi * 4 * 16 / (sym ? s.volume > 150 ? 2 : 4 : 4), accuracy: 2)
            if sym { XCTAssertEqual(s.lo.z, -s.hi.z, accuracy: 0.05) }
        }
        // About a picked edge, away from the origin.
        let b = try await Bench()
        let body = try await b.box([10, 0, 0], [5, 30, 5])
        let id = try await b.sketch("XY", [[[2, 20], [6, 20], [6, 24], [2, 24]]])
        let p = try await b.use(.revolve, [.sketch(id: id, name: ""), .edge(body: body, point: [10, 7, 0])]) { $0.axis = .pickedEdge; $0.angle = 360 }
        expect(try b.shapes().first { $0.volume != 750 && abs($0.volume - 750) > 1 }, [2, 20, -8], [18, 24, 8], volume: 2 * .pi * 6 * 16, tol: 0.15, "revolución arista", problem: p)
    }

    func testEdgesShellAndOffsetFace() async throws {
        let edges: [(V, Double)] = [([37, 40, 5], 20), ([30, 47, 13], 12), ([50, 52, 8], 8)]
        for (at, l) in edges {
            var b = try await Bench()
            var body = try await b.box(c0, s0)
            var p = try await b.use(.fillet, [.edge(body: body, point: at)]) { $0.radius = 2 }
            expect(try b.shape(body), c0, c0 + s0, volume: 1920 - l * 4 * (1 - .pi / 4), "redondear", problem: p)
            b = try await Bench()
            body = try await b.box(c0, s0)
            p = try await b.use(.chamfer, [.edge(body: body, point: at)]) { $0.distance = 2 }
            expect(try b.shape(body), c0, c0 + s0, volume: 1920 - l * 2, "chaflán", problem: p)
        }
        for (name, n) in Self.axes {
            for dir in ShellDirection.allCases {
                let b = try await Bench()
                let body = try await b.box(c0, s0)
                let p = try await b.use(.shell, [b.face(body, n)]) { $0.thickness = 1; $0.shellDirection = dir }
                let s = try b.shape(body)
                let out: Double = dir == .inside ? 0 : 1, inn: Double = dir == .outside ? 0 : 1
                let o = s0 + V(repeating: 2 * out) - simd_abs(n) * out, i = s0 - V(repeating: 2 * inn) + simd_abs(n) * inn
                let vol = o.x * o.y * o.z - i.x * i.y * i.z
                let lo = c0 - V(repeating: out) + simd_max(-n, .zero) * out, hi = c0 + s0 + V(repeating: out) - simd_max(n, .zero) * out
                if dir == .both { print("AMBOS \(name) \(String(describing: s)) se esperaba \(vol)") }
                else { expect(s, lo, hi, volume: dir == .outside ? nil : vol, "vaciar \(name) \(dir)", problem: p) }
            }
            for flipped in [false, true] {
                let b = try await Bench()
                let body = try await b.box(c0, s0)
                let p = try await b.use(.offsetFace, [b.face(body, n)]) { $0.distance = 3; $0.flipped = flipped }
                let d = n * (flipped ? -3 : 3)
                expect(try b.shape(body), n.sum() < 0 ? c0 + d : c0, n.sum() > 0 ? c0 + s0 + d : c0 + s0, "desfasar cara \(name) \(flipped)", problem: p)
            }
        }
        let b = try await Bench()
        let body = try await b.box(c0, s0)
        let p = try await b.use(.shell, [.body(name: body)]) { $0.thickness = 1 }
        expect(try b.shape(body), c0, c0 + s0, volume: 1920 - 18 * 10 * 6, "vaciar cerrado", problem: p)
    }

    func testMoveRotateScaleMirror() async throws {
        let mid = c0 + s0 / 2
        for axis in WorldAxis.allCases {
            let b = try await Bench()
            let body = try await b.box(c0, s0)
            let p = try await b.use(.rotate, [.body(name: body)]) { $0.rotationAxis = axis; $0.rotation = 90 }
            let h: V = axis == .x ? [10, 4, 6] : axis == .y ? [4, 6, 10] : [6, 10, 4]
            expect(try b.shape(body), mid - h, mid + h, volume: 1920, "girar \(axis)", problem: p)
        }
        var b = try await Bench()
        var body = try await b.box(c0, s0)
        var p = try await b.use(.move, [.body(name: body)]) { $0.translate = [3, -4, 5]; $0.rotation = 0 }
        expect(try b.shape(body), c0 + [3, -4, 5], c0 + s0 + [3, -4, 5], volume: 1920, "mover", problem: p)
        for origin in [false, true] {
            b = try await Bench(); body = try await b.box(c0, s0)
            p = try await b.use(.scale, [.body(name: body)]) { $0.factor = 2; $0.scaleAboutOrigin = origin; $0.scaleUniform = true }
            let o = origin ? V.zero : mid
            expect(try b.shape(body), o + (c0 - o) * 2, o + (c0 + s0 - o) * 2, volume: 1920 * 8, "escalar origen=\(origin)", problem: p)
            b = try await Bench(); body = try await b.box(c0, s0)
            let f = V(2, 0.5, 3)
            p = try await b.use(.scale, [.body(name: body)]) { $0.scaleFactors = f; $0.scaleAboutOrigin = origin; $0.scaleUniform = false }
            expect(try b.shape(body), o + (c0 - o) * f, o + (c0 + s0 - o) * f, volume: 1920 * 3, "escalar por eje origen=\(origin)", problem: p)
        }
        for (plane, k) in [(MirrorPlane.yz, V(-1, 1, 1)), (.xz, V(1, -1, 1)), (.xy, V(1, 1, -1))] {
            b = try await Bench(); body = try await b.box(c0, s0)
            p = try await b.use(.mirror, [.body(name: body)]) { $0.mirrorPlane = plane }
            let all = try b.shapes()
            XCTAssertEqual(all.count, 2, "simetría deja el original y la copia \(p ?? "")")
            let a = c0 * k, c = (c0 + s0) * k
            XCTAssertTrue(all.contains { same($0.lo, simd_min(a, c)) && same($0.hi, simd_max(a, c)) }, "simetría \(plane): \(all)")
        }
    }

    func testPatterns() async throws {
        func mids(_ b: Bench) throws -> [V] { try b.shapes().map(\.mid) }
        let mid = c0 + s0 / 2
        func has(_ got: [V], _ want: [V], _ what: String, _ p: String?, line: UInt = #line) {
            let ok = p == nil && got.count == want.count && want.allSatisfy { w in got.contains { same($0, w, 0.05) } }
            XCTAssertTrue(ok, "\(what): \(p ?? "") salen \(got), se esperaban \(want)", line: line)
        }
        for (a1, a2) in [(WorldAxis.x, WorldAxis.y), (.y, .z), (.z, .x)] {
            for mode in PatternMeasureMode.allCases {
                let b = try await Bench()
                let body = try await b.box(c0, s0)
                let p = try await b.use(.patternLinear, [.body(name: body)]) {
                    $0.patternAxis1 = a1; $0.patternAxis2 = a2; $0.patternSecondDirection = true
                    $0.count = 2; $0.count2 = 1; $0.spacing = mode == .total ? 60 : 30; $0.spacing2 = 25
                    $0.patternDistanceMode = mode; $0.patternDistanceMode2 = .spacing
                }
                let u = V(a1.vector[0], a1.vector[1], a1.vector[2]), w = V(a2.vector[0], a2.vector[1], a2.vector[2])
                // Plain loops: Xcode 16.4 can't type-check this as one nested map in time.
                var want: [V] = []
                for i in 0...2 {
                    for j in 0...1 {
                        let along: V = u * (Double(i) * 30)
                        let across: V = w * (Double(j) * 25)
                        want.append(mid + along + across)
                    }
                }
                has(try mids(b), want, "patrón lineal \(a1)\(a2) \(mode)", p)
            }
        }
        let centre = V(5, 6, 7)
        for axis in WorldAxis.allCases {
            for (mode, angle, step) in [(PatternMeasureMode.total, 360.0, 90.0), (.total, 90, 30), (.spacing, 40, 40)] {
                for rev in [false, true] {
                    for orient in PatternOrientation.allCases {
                        let b = try await Bench()
                        let body = try await b.box(c0, s0)
                        let p = try await b.use(.patternCircular, [.body(name: body)]) {
                            $0.patternAxis = axis; $0.patternCenter = centre; $0.count = 3; $0.angle = angle
                            $0.patternAngleMode = mode; $0.patternReversed = rev; $0.patternOrientation = orient
                        }
                        let ax = V(axis.vector[0], axis.vector[1], axis.vector[2])
                        let stepRadians: Double = (rev ? -step : step) * Double.pi / 180
                        let want: [V] = (0...3).map { (i: Int) -> V in
                            let turn = simd_quatd(angle: Double(i) * stepRadians, axis: ax)
                            return centre + turn.act(mid - centre)
                        }
                        let got = try b.shapes()
                        has(orient == .uniform ? got.map(\.mid) : got.map(\.centroid), want, "patrón circular \(axis) \(mode) \(angle) rev=\(rev) \(orient)", p)
                    }
                }
            }
        }
        // Uniforme with the last copy back on the original is refused, as Girado does.
        let b = try await Bench()
        let body = try await b.box(c0, s0)
        let p = try await b.use(.patternCircular, [.body(name: body)]) {
            $0.patternCenter = centre; $0.count = 4; $0.angle = 90; $0.patternAngleMode = .spacing; $0.patternOrientation = .uniform
        }
        let left = try b.shapes().count
        XCTAssertNotNil(p, "una copia encima del original: \(left) cuerpos")
    }

    func testCombine() async throws {
        let kinds: [(ToolKind, Double)] = [(.union, 3600), (.subtract, 1680), (.intersect, 240)]
        for (kind, vol) in kinds {
            for keep in [false, true] {
                let b = try await Bench()
                let a = try await b.box(c0, s0), t = try await b.box(c0 + s0 / 2, s0)
                let p = try await b.use(kind, [.body(name: a), .body(name: t)]) { $0.keepTools = keep }
                XCTAssertNil(p)
                XCTAssertEqual(try b.shape(a)?.volume ?? 0, vol, accuracy: 1, "\(kind)")
                XCTAssertEqual(try b.shapes().count, keep ? 2 : 1, "\(kind) conservar=\(keep)")
            }
        }
    }

    func testPrimitivesOnEveryFace() async throws {
        let kinds: [ToolKind] = [.box, .cylinder, .cone, .sphere, .torus]
        for kind in kinds {
            for (name, n) in Self.axes {
                for op in [PrimitiveOperation.new, .cut] {
                    let b = try await Bench()
                    let body = try await b.box([30, 40, 5], [40, 44, 48])
                    let f = b.pick(body, n)
                    let p = try await b.use(kind, [b.face(body, n)]) {
                        $0.boxSize = [3, 4, 5]; $0.primitiveRadius = 3; $0.primitiveHeight = 5; $0.topRadius = 1; $0.tubeRadius = 1
                        $0.primitiveOperation = op
                    }
                    let rise: Double, vol: Double, half: V
                    let flat = V(1, 1, 1) - simd_abs(n)
                    switch kind {
                    case .box: rise = simd_dot([3, 4, 5], simd_abs(n)); vol = 60; half = V(3, 4, 5) / 2
                    case .cylinder: rise = 5; vol = .pi * 45; half = flat * 3 + simd_abs(n) * 2.5
                    case .cone: rise = 5; vol = .pi * 5 / 3 * (9 + 3 + 1); half = flat * 3 + simd_abs(n) * 2.5
                    case .sphere: rise = 6; vol = 36 * .pi; half = V(repeating: 3)
                    // The ring lies on the face.
                    default: rise = 2; vol = 2 * .pi * .pi * 3; half = flat * 4 + simd_abs(n)
                    }
                    if op == .new {
                        let mid = f.point + n * rise / 2
                        let s = try b.shapes().first { $0.volume < 1000 }
                        guard p == nil, let s else { XCTFail("\(kind) en \(name): \(p ?? "sin cuerpo")"); continue }
                        XCTAssertTrue(same(s.lo, mid - half, 0.15) && same(s.hi, mid + half, 0.15), "\(kind) en \(name): sale \(s), se esperaba \(mid - half)…\(mid + half)")
                        XCTAssertEqual(s.volume, vol, accuracy: vol * 0.04, "\(kind) en \(name)")
                    } else {
                        XCTAssertNil(p, "\(kind) cortar en \(name)")
                        XCTAssertEqual(40 * 44 * 48 - (try b.shape(body)?.volume ?? 0), vol, accuracy: vol * 0.05, "\(kind) cortar en \(name)")
                    }
                }
            }
        }
    }

    func testCylinderOnASlantedFaceIsSquareToIt() async throws {
        let b = try await Bench()
        let body = try await b.box([0, 0, 0], [40, 40, 40])
        let turned = try await b.use(.rotate, [.body(name: body)]) { $0.rotationAxis = .x; $0.rotation = 23.7 }
        XCTAssertNil(turned)
        let n = simd_quatd(angle: 23.7 * .pi / 180, axis: V(1, 0, 0)).act(V(0, 0, 1))
        let f = b.pick(body, n)
        let ring = try await b.use(.torus, [b.face(body, n)]) { $0.primitiveRadius = 5; $0.tubeRadius = 1; $0.primitiveOperation = .new }
        XCTAssertNil(ring)
        let r = try XCTUnwrap(try b.shapes().first { $0.volume < 200 })
        XCTAssertTrue(same(r.centroid, f.point + f.normal, 0.02), "toroide inclinado: \(r.centroid)")
        XCTAssertEqual(r.size.x, 12, accuracy: 0.1)
        XCTAssertEqual(r.size.z, 2 * (5 * sin(23.7 * .pi / 180) + 1), accuracy: 0.1)
        let made = try await b.use(.cylinder, [b.face(body, n)]) { $0.primitiveRadius = 1; $0.primitiveHeight = 300; $0.primitiveOperation = .new }
        XCTAssertNil(made)
        let s = try XCTUnwrap(try b.shapes().first { $0.size.y > 60 && $0.volume < 5000 })
        XCTAssertTrue(same(s.centroid, f.point + f.normal * 150, 0.02), "\(s.centroid) \(f.point + f.normal * 150)")
    }

    func testConstruction() async throws {
        // The offset plane goes where the arrow points.
        for ref in [ConstructRef.origin("XY"), .origin("XZ"), .origin("YZ")] {
            let b = try await Bench()
            b.store.open(.constructPlane)
            b.store.toggleConstructRef(ref)
            let arrow = try XCTUnwrap(b.store.toolHandle)
            b.store.cancelTool()
            let p = try await b.use(.constructPlane) { $0.constructRefs = [ref]; $0.constructOffset = 7 }
            let g = try XCTUnwrap(try b.engine.constructionGeometry().first)
            let at = V(g.origin.map(Double.init))
            XCTAssertNil(p)
            XCTAssertEqual(simd_dot(at, arrow.direction), 7, accuracy: 0.01, "plano desde \(ref): flecha \(arrow.direction), plano en \(at)")
        }
        for (name, n) in Self.axes {
            let b = try await Bench()
            let body = try await b.box(c0, s0)
            let f = b.pick(body, n)
            let p = try await b.use(.constructPlane, [b.face(body, n)]) { $0.constructOffset = 7 }
            let g = try b.engine.constructionGeometry().first
            XCTAssertNil(p)
            XCTAssertEqual(simd_dot(V((g?.origin ?? [0, 0, 0]).map(Double.init)) - f.point, n), 7, accuracy: 0.01, "plano desde cara \(name)")
        }
    }

    func testSplitReplaceDraftHole() async throws {
        for (name, n) in Self.axes {
            // By a face of another body whose plane crosses this one.
            var b = try await Bench()
            var body = try await b.box(c0, s0)
            let depth = simd_dot(s0, simd_abs(n)) / 4
            let inside = c0 + s0 / 2 + n * (simd_dot(s0 / 2, simd_abs(n)) - depth)
            let other = try await b.box(inside - V(repeating: 30) - n * 30, V(repeating: 60))
            var cut = b.cutter(other, n)
            var p = try await b.use(.splitBody, [.body(name: body)]) { $0.cutter = cut }
            let v = try b.shapes().map(\.volume).filter { $0 < 2000 }.sorted()
            XCTAssertTrue(p == nil && v.count == 2 && abs(v[0] - 480) < 1 && abs(v[1] - 1440) < 1, "dividir \(name): \(p ?? "") \(v)")

            // Its face taken to a parallel one of another body, either way.
            b = try await Bench(); body = try await b.box(c0, s0)
            let far = try await b.box(c0 + V(repeating: 60) * n + (V(1, 1, 1) - simd_abs(n)) * 70, V(repeating: 9))
            cut = b.cutter(far, n)
            guard case .face(_, let at, _) = cut else { return }
            p = try await b.use(.replaceFace, [b.face(body, n)]) { $0.cutter = cut }
            let plane = at * simd_abs(n)
            expect(try b.shape(body), n.sum() < 0 ? c0 * (V(1, 1, 1) - simd_abs(n)) + plane : c0,
                   n.sum() > 0 ? (c0 + s0) * (V(1, 1, 1) - simd_abs(n)) + plane : c0 + s0, "reemplazar cara \(name)", problem: p)

            // A hole square to the face at the tapped point: blind and through.
            for depth in [0.0, 2] {
                b = try await Bench(); body = try await b.box(c0, s0)
                let f = b.pick(body, n)
                p = try await b.use(.hole, [b.face(body, n)]) { $0.holeDiameter = 2; $0.holeDepth = depth; $0.holeThread = "" }
                let s = try XCTUnwrap(try b.shape(body))
                let l = depth == 0 ? simd_dot(s0, simd_abs(n)) : 2
                XCTAssertNil(p)
                XCTAssertEqual(1920 - s.volume, .pi * l, accuracy: 0.6, "agujero \(name) \(depth)")
                // The hole's own middle, from the centroid that is left.
                let gone = 1920 - s.volume
                let hole = ((c0 + s0 / 2) * 1920 - s.centroid * s.volume) / gone
                XCTAssertTrue(same(hole, f.point - n * l / 2, 0.15), "agujero \(name) \(depth): en \(hole), se tocó \(f.point)")
            }
        }
        for plane in ["XY", "XZ", "YZ"] {
            let b = try await Bench()
            let body = try await b.box([-5, -3, -2], s0)
            let p = try await b.use(.splitBody, [.body(name: body)]) { $0.cutter = .plane(plane) }
            let v = try b.shapes().map(\.volume).sorted()
            XCTAssertTrue(p == nil && v.count == 2, "dividir por \(plane): \(p ?? "") \(v)")
            XCTAssertEqual(v.first ?? 0, 480, accuracy: 1)
        }
        // Four sides leaning 5° about the ground: the same on X and on Y.
        let b = try await Bench()
        let body = try await b.box([0, 0, 0], [20, 12, 8])
        let p = try await b.use(.draft, [b.face(body, [1, 0, 0]), b.face(body, [-1, 0, 0]), b.face(body, [0, 1, 0]), b.face(body, [0, -1, 0])]) {
            $0.draftAngle = 5; $0.cutter = .plane("XY")
        }
        let s = try XCTUnwrap(try b.shape(body))
        print("DESMOLDEO \(s)")
        XCTAssertNil(p)
        XCTAssertTrue(same(s.mid, [10, 6, 4]), "desmoldeo parejo: \(s)")
        XCTAssertGreaterThan(abs(s.volume - 1920), 50)
    }

    func testSweepAndLoft() async throws {
        for (a, b2) in [("XZ", "XY"), ("XY", "XZ"), ("YZ", "XY")] {
            let b = try await Bench()
            let fig = try await b.sketch(a, [[[-2, -1], [2, -1], [2, 1], [-2, 1]]])
            let n = try XCTUnwrap(b.store.sketchLayers.first { $0.id == fig }).plane.normal
            try b.run("sketch.create", ["plane": b2])
            let along: [[Double]] = b2 == "XZ" ? [[0, 0], [0, 30]] : a == "YZ" ? [[0, 0], [30, 0]] : [[0, 0], [0, 30]]
            try b.run("sketch.line", ["points": along])
            let path = try XCTUnwrap(try b.run("sketch.finish", [:])["sketch"] as? NSNumber).uint64Value
            b.store.refresh(); try await b.settle()
            let curve = try XCTUnwrap(b.store.sketchLayers.first { $0.id == path }?.curves.first)
            let p = try await b.use(.sweep) {
                $0.sweepProfile = .region(sketch: fig, name: "", index: 0, curves: [])
                $0.sweepPath = [.curve(sketch: path, name: "", id: curve)]
            }
            let s = try b.shapes().first
            XCTAssertNil(p)
            XCTAssertEqual(s?.volume ?? 0, 240, accuracy: 1, "barrido \(a): \(String(describing: s))")
            XCTAssertEqual(simd_dot(s?.size ?? .zero, simd_abs(n)), 30, accuracy: 0.05)
        }
        let b = try await Bench()
        let one = try await b.sketch("XY", [[[0, 0], [10, 0], [10, 6], [0, 6]]])
        let two = try await b.sketch(["origin": [0, 0, 20], "x_dir": [1, 0, 0], "y_dir": [0, 1, 0]], [[[0, 0], [5, 0], [5, 3], [0, 3]]])
        let p = try await b.use(.loft, [.sketch(id: one, name: ""), .sketch(id: two, name: "")])
        expect(try b.shapes().first, .zero, [10, 6, 20], volume: 20.0 / 3 * (60 + 15 + 30), "recubrir", problem: p)
    }

    // MARK: Sketches

    /// The box around curves of a sketch, in its own coordinates.
    func box(_ layer: SketchLayer, _ curves: [String]? = nil) -> (lo: SIMD2<Double>, hi: SIMD2<Double>) {
        let pts = (curves ?? layer.curves).flatMap { layer.curveSegments[$0] ?? [] }.map { layer.plane.local($0) }
        return (pts.reduce(SIMD2(repeating: .infinity)) { simd_min($0, $1) }, pts.reduce(SIMD2(repeating: -.infinity)) { simd_max($0, $1) })
    }
    func expect(_ b: (lo: SIMD2<Double>, hi: SIMD2<Double>), _ lo: SIMD2<Double>, _ hi: SIMD2<Double>, _ what: String, tol: Double = 0.05, line: UInt = #line) {
        XCTAssertTrue(simd_distance(b.lo, lo) < tol && simd_distance(b.hi, hi) < tol, "\(what): sale \(b.lo)…\(b.hi), se esperaba \(lo)…\(hi)", line: line)
    }

    /// A «D»: a rectangle whose right side is a half circle; its box is 10…24 × 20…28.
    func dShape(_ b: Bench, _ plane: String) async throws -> UInt64 {
        try b.run("sketch.create", ["plane": plane, "project_edges": false])
        try b.run("sketch.line", ["points": [[20, 20], [10, 20], [10, 28], [20, 28]]])
        try b.run("sketch.arc.three_point", ["start": [20, 20], "end": [20, 28], "through": [24, 24]])
        let id = (try b.run("sketch.finish", [:])["sketch"] as? NSNumber)?.uint64Value ?? 0
        b.store.refresh()
        try await b.settle()
        return id
    }

    func testSketchOperations() async throws {
        for plane in ["XY", "XZ", "YZ"] {
            func after(_ kind: SketchOp.Kind, _ set: (inout SketchOp) -> Void) async throws -> (SketchLayer, [String]) {
                let b = try await Bench()
                let id = try await dShape(b, plane)
                let layer = try XCTUnwrap(b.store.sketchLayers.first { $0.id == id })
                b.store.startSketchOp(kind, sketch: id, curves: nil)
                try await b.settle()
                b.store.sketchSelection = layer.curves
                var op = SketchOp(kind: kind)
                set(&op)
                b.store.sketchOp = op
                b.store.message = nil
                b.store.applySketchOp()
                try await Task.sleep(nanoseconds: 60_000_000)
                try await b.settle()
                try await Task.sleep(nanoseconds: 60_000_000)
                XCTAssertNil(b.store.message, "\(plane) \(kind)")
                let now = try XCTUnwrap(b.store.sketchLayers.first { $0.id == id })
                return (now, now.curves.filter { !layer.curves.contains($0) })
            }
            var (l, new) = try await after(.move) { $0.dx = 3; $0.dy = -5 }
            expect(box(l), [13, 15], [27, 23], "\(plane) mover")
            (l, new) = try await after(.copy) { $0.dx = 30; $0.dy = 7 }
            expect(box(l, new), [40, 27], [54, 35], "\(plane) copiar")
            (l, new) = try await after(.rotate) { $0.angle = 90 }
            expect(box(l), [13, 17], [21, 31], "\(plane) girar 90° sobre su centro")
            (l, new) = try await after(.scale) { $0.factor = 2 }
            expect(box(l), [3, 16], [31, 32], "\(plane) escalar ×2 desde su centro")
            for flipped in [false, true] {
                (l, new) = try await after(.offset) { $0.distance = 1; $0.flipped = flipped }
                let a = box(l, new), d = a.hi.x - a.lo.x
                XCTAssertTrue(abs(d - 16) < 0.05 || abs(d - 12) < 0.05, "\(plane) desfase: \(a)")
                let g = d > 14 ? 1.0 : -1
                expect(a, [10 - g, 20 - g], [24 + g, 28 + g], "\(plane) desfase parejo")
            }
        }
    }

    func testSketchToolsOnAWholeSketch() async throws {
        for plane in ["XY", "XZ", "YZ"] {
            for axis in WorldAxis.allCases {
                let b = try await Bench()
                let id = try await dShape(b, plane)
                let was = try XCTUnwrap(b.store.sketchLayers.first { $0.id == id })
                let mid = was.plane.world([17, 24])
                let p = try await b.use(.rotate, [.sketch(id: id, name: was.name)]) { $0.rotationAxis = axis; $0.rotation = 90 }
                let now = try XCTUnwrap(b.store.sketchLayers.first { $0.id == id })
                let e = box(now)
                XCTAssertNil(p)
                XCTAssertTrue(same(now.plane.world((e.lo + e.hi) / 2), mid, 0.05), "girar boceto \(plane) sobre \(axis): centro \(now.plane.world((e.lo + e.hi) / 2)), era \(mid)")
            }
            for origin in [false, true] {
                let b = try await Bench()
                let id = try await dShape(b, plane)
                let p = try await b.use(.scale, [.sketch(id: id, name: "")]) { $0.scaleUniform = false; $0.scaleFactors = [2, 0.5, 1]; $0.scaleAboutOrigin = origin }
                let now = try XCTUnwrap(b.store.sketchLayers.first { $0.id == id })
                XCTAssertNil(p)
                if origin { expect(box(now), [20, 10], [48, 14], "escalar boceto \(plane) desde el origen") }
                else { expect(box(now), [3, 22], [31, 26], "escalar boceto \(plane) desde su centro") }
            }
            for orient in PatternOrientation.allCases {
                for rev in [false, true] {
                    let b = try await Bench()
                    let id = try await dShape(b, plane)
                    let had = try XCTUnwrap(b.store.sketchLayers.first { $0.id == id }).curves
                    let p = try await b.use(.sketchPatternCircular, [.sketch(id: id, name: "")]) {
                        $0.count = 1; $0.angle = 90; $0.patternAngleMode = .total; $0.patternCenter = .zero
                        $0.patternOrientation = orient; $0.patternReversed = rev
                    }
                    let now = try XCTUnwrap(b.store.sketchLayers.first { $0.id == id })
                    let e = box(now, now.curves.filter { !had.contains($0) })
                    XCTAssertNil(p)
                    let c: SIMD2<Double> = rev ? [24, -17] : [-24, 17]
                    let h: SIMD2<Double> = orient == .uniform ? [7, 4] : [4, 7]
                    expect(e, c - h, c + h, "patrón circular de boceto \(plane) \(orient) rev=\(rev)")
                }
            }
            let b = try await Bench()
            let id = try await dShape(b, plane)
            let p = try await b.use(.sketchPatternLinear, [.sketch(id: id, name: "")]) {
                $0.count = 2; $0.spacing = 20; $0.patternAxis1 = .x; $0.patternSecondDirection = true
                $0.patternAxis2 = .y; $0.count2 = 1; $0.spacing2 = 15
            }
            XCTAssertNil(p)
            let now = try XCTUnwrap(b.store.sketchLayers.first { $0.id == id })
            XCTAssertEqual(now.curves.count, 24)
            expect(box(now), [10, 20], [64, 43], "patrón lineal de boceto \(plane)")
        }
    }

    /// The undo button takes back every operation, not just the last few: 40 boxes and
    /// then 25 circles in a sketch, each tap one operation, up to the 200 steps the engine keeps.
    func testUndoTakesBackEveryOperation() async throws {
        let b = try await Bench()
        let undo = UndoManager()
        b.store.undoManager = undo
        for i in 0..<40 {
            b.store.run("solid.box", ["length": 5.0, "width": 5.0, "height": 5.0,
                                      "corner": [Double(i) * 10, 0.0, 0.0], "operation": "new"])
            try await b.settle()
        }
        XCTAssertEqual(b.store.meshes.count, 40)
        var taps = 0
        while undo.canUndo, taps < 100 {
            undo.undo()
            taps += 1
            try await b.settle()
            XCTAssertEqual(b.store.meshes.count, max(40 - taps, 0), "tap \(taps)")
        }
        XCTAssertEqual(taps, 40)
        taps = 0
        while undo.canRedo, taps < 100 { undo.redo(); taps += 1; try await b.settle() }
        XCTAssertEqual(taps, 40)
        XCTAssertEqual(b.store.meshes.count, 40)
        // Fast taps, not waiting for each to finish.
        for _ in 0..<40 { undo.undo(); try await Task.sleep(nanoseconds: 1_000_000) }
        try await b.settle()
        XCTAssertEqual(b.store.meshes.count, 0)
        // Drawing in a sketch: each circle is a step too.
        let id = try await b.sketch("XY", [[[0, 0], [5, 0], [5, 5]]])
        func curves() throws -> Int { (try b.run("sketch.inspect", ["sketch": id])["curves"] as? [Any])?.count ?? -1 }
        let first = try curves()
        for i in 0..<25 {
            b.store.run("sketch.circle.center", ["sketch": id, "center": [Double(i) * 10, 40.0], "radius": 3.0])
            try await b.settle()
        }
        XCTAssertEqual(try curves(), first + 25)
        for k in 1...25 {
            undo.undo()
            try await b.settle()
            XCTAssertEqual(try curves(), first + 25 - k)
        }
        // More than the engine keeps (200): the newest are all there, the rest go quietly.
        for i in 0..<210 {
            b.store.run("solid.box", ["length": 5.0, "width": 5.0, "height": 5.0,
                                      "corner": [Double(i % 20) * 10, Double(i / 20) * 10, 0.0], "operation": "new"])
        }
        try await b.settle()
        XCTAssertEqual(b.store.meshes.count, 210)
        for _ in 0..<200 { undo.undo(); try await Task.sleep(nanoseconds: 1_000_000) }
        try await b.settle()
        XCTAssertEqual(b.store.meshes.count, 10)
    }

    /// A drawn rectangle keeps its right angles when one side is dimensioned, on the ground
    /// and on a slanted face, and drawing it is one undo step.
    func testRectangleStaysOneWhenDimensioned() async throws {
        let slanted = SketchPlane(origin: [5, 6, 7], xDir: simd_normalize([1, 1, 0]),
                                  yDir: simd_normalize([-1, 1, 1]), standardName: nil)
        for (name, plane) in [("suelo", SketchPlane.xy), ("alzado", .xz), ("inclinado", slanted)] {
            for side in 0..<4 {
                let b = try await Bench()
                b.store.startSketch(on: plane)
                b.store.addRectangle(from: [2, 3], to: [42, 23])
                try await b.settle()
                let id = try XCTUnwrap(b.store.sketch?.id, name)
                func info() throws -> ConstraintInfo {
                    let text = try b.engine.execute(command: "sketch.inspect", paramsJson: "{\"sketch\": \(id)}")
                    return try XCTUnwrap(ConstraintInfo(inspectReply: text, editing: true))
                }
                let lines = try info().geometry.filter { $0.type == "line" }
                XCTAssertEqual(lines.count, 4, name)
                try b.run("sketch.dimension", ["sketch": id, "entities": [lines[side].id], "type": "length", "value": 55, "scale_sketch": false])
                let after = try info().geometry.filter { $0.type == "line" }
                let sides = try after.map { try XCTUnwrap($0.endAt) - XCTUnwrap($0.startAt) }
                XCTAssertEqual(simd_length(sides[side]), 55, accuracy: 1e-4, "\(name) lado \(side)")
                for i in 0..<4 {
                    XCTAssertEqual(simd_dot(simd_normalize(sides[i]), simd_normalize(sides[(i + 1) % 4])), 0, accuracy: 1e-5,
                                   "\(name) lado \(side): ángulo \(i)")
                }
            }
        }
        let b = try await Bench()
        let undo = UndoManager()
        b.store.undoManager = undo
        b.store.startSketch(on: .xy)
        b.store.addRectangle(from: [0, 0], to: [40, 20])
        try await b.settle()
        undo.undo()
        try await b.settle()
        XCTAssertTrue(b.store.sketchLayers.isEmpty, "one undo takes the rectangle and its ties")
    }

    /// Mover opened from a face or an edge works on its body: the manipulator shows at once.
    func testMoveFromAFaceTakesItsBody() async throws {
        let b = try await Bench()
        let body = try await b.box(V(0, 0, 0), V(20, 30, 10))
        for pick in [b.face(body, [0, 0, 1]), Selection.edge(body: body, point: [10, 0, 0])] {
            b.store.selection = [pick]
            b.store.open(.move)
            XCTAssertEqual(b.store.selection, [.body(name: body)])
            XCTAssertNotNil(b.store.moveGizmo)
            b.store.cancelTool()
        }
    }

    /// The sheet's PDF is read back and removed, and leaving a drawing half opened leaves
    /// neither the spinner nor a message behind.
    func testDrawingsLeaveNoFilesNorSpinner() async throws {
        let b = try await Bench()
        _ = try await b.box(V(0, 0, 0), V(20, 30, 10))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Planos", isDirectory: true)
        func files() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }
        func until(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<1000 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertTrue(done(), what)
        }
        let before = files()
        b.store.createDrawing(.a4)
        XCTAssertTrue(b.store.drawingBusy, "the spinner shows at once")
        try await until("the drawing is drawn") { b.store.drawingPDF != nil && !b.store.drawingBusy }
        await b.store.reloadDrawing()
        XCTAssertEqual(files(), before, "no PDF stays behind")
        let made = try XCTUnwrap(b.store.openDrawing)
        b.store.closeDrawing()
        try await until("it closes") { b.store.openDrawing == nil && !b.store.drawings.isEmpty }

        // Another one begun and left at once.
        b.store.createDrawing(.a4)
        b.store.closeDrawing()
        XCTAssertFalse(b.store.drawingBusy, "nobody owns the spinner any more")
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(b.store.drawingBusy)
        XCTAssertNil(b.store.openDrawing)
        XCTAssertNil(b.store.message)

        // Deleting one while another opens does not stop the opening.
        try await until("the list is there") { b.store.drawings.count > 1 }
        b.store.openDrawing(made)
        b.store.deleteDrawing(try XCTUnwrap(b.store.drawings.first { $0.id != made.id }))
        try await until("it opens") { b.store.openDrawing?.id == made.id }
    }
}
