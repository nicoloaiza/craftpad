import Foundation
import simd
import UniformTypeIdentifiers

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
                case .failure(let error):
                    CraftLog.io.error("Export \(format.title, privacy: .public): \(String(describing: error), privacy: .public)")
                    self.message = "No se pudo exportar \(format.title): \(Self.describe(error))"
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
    static let imageExtensions = ["png", "jpg", "jpeg", "heic", "heif"]

    init?(fileExtension ext: String) {
        let e = ext.lowercased()
        if Self.meshExtensions.contains(e) { self = .mesh }
        else if Self.brepExtensions.contains(e) { self = .brep }
        else if Self.svgExtensions.contains(e) { self = .svg }
        else if Self.dxfExtensions.contains(e) { self = .dxf }
        else if Self.imageExtensions.contains(e) { self = .image }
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
        beginBusy()
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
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
                        try? FileManager.default.removeItem(at: local.deletingLastPathComponent())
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
                    CraftLog.io.error("Import file: \(String(describing: error), privacy: .public)")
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
            // The names only: copying every mesh for them was slow, and past the triangle limit
            // it failed and reported no bodies.
            let names = ((try? box.engine.bodyList()) ?? []).filter(\.visible).map(\.name).filter { !before.contains($0) }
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
    nonisolated static func rollBack(_ box: EngineBox, to depth: Int64) {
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

    func applyFaceAction(_ action: FaceAction, body: String, face: UInt32, point: SIMD3<Double>) {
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
