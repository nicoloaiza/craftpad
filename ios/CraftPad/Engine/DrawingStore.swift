import Foundation
import SwiftUI
import simd

extension EngineStore {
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
                    CraftLog.engine.error("Drawing command \(command, privacy: .public): \(String(describing: error), privacy: .public)")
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
        let epoch = nextDrawingEpoch()
        drawingBusy = true
        Task {
            do {
                defer { if self.isDrawingEpoch(epoch) { drawingBusy = false } }
                let name = "Plano \(drawings.count + 1)"
                let made = try await engineCall("drawing.create", ["name": name, "template": paper.template, "standard_views": true, "reply": "short"])
                guard self.isDrawingEpoch(epoch), let id = made.reply["id"] as? String else { return }
                let sheet = ((made.reply["sheets"] as? [[String: Any]])?.first?["id"] as? String)
                if let sheet, paper == .letter || portrait {
                    var p: [String: Any] = ["sheet": sheet, "orientation": portrait ? "portrait" : "landscape"]
                    if paper == .letter { p["size"] = paper.size }
                    _ = try await engineCall("drawing.sheet.set", p)
                    // Another drawing was opened meanwhile: these commands would land on it.
                    guard self.isDrawingEpoch(epoch) else { return }
                }
                // Hidden edges dashed, as a workshop drawing has them.
                let ins = try await engineCall("drawing.inspect").reply
                guard self.isDrawingEpoch(epoch) else { return }
                let sheetInfo = (ins["sheets"] as? [[String: Any]])?.first
                let views = sheetInfo?["views"] as? [[String: Any]] ?? []
                if let base = views.first(where: { $0["kind"] as? String == "base" })?["id"] as? String {
                    _ = try? await engineCall("drawing.view.edit", ["view": base, "set": ["visual_style": "visible_hidden"]])
                    guard self.isDrawingEpoch(epoch) else { return }
                }
                await composeTitleCells()
                guard self.isDrawingEpoch(epoch) else { return }
                drawingUndo = []
                drawingMode = .select
                openDrawing = DrawingSummary(id: id, name: name, sheets: 1)
                showDrawings = false
                await reloadDrawing()
                loadDrawings()
            } catch {
                guard self.isDrawingEpoch(epoch) else { return }
                message = (error as? DrawingFailure)?.text ?? "No se pudo crear el plano."
            }
        }
    }

    func openDrawing(_ d: DrawingSummary) {
        if measuring { stopMeasure() }
        cancelTool()
        let epoch = nextDrawingEpoch()
        Task {
            do {
                _ = try await engineCall("drawing.open", ["drawing": d.id, "reply": "short"])
                await composeTitleCells()
                guard self.isDrawingEpoch(epoch) else { return }
                drawingUndo = []
                drawingMode = .select
                openDrawing = d
                showDrawings = false
                await reloadDrawing()
            } catch {
                guard self.isDrawingEpoch(epoch) else { return }
                message = (error as? DrawingFailure)?.text ?? "No se pudo abrir el plano."
            }
        }
    }

    /// Listo: back to the model, which takes commands again.
    func closeDrawing() {
        let epoch = nextDrawingEpoch()
        Task {
            _ = try? await engineCall("drawing.close")
            guard self.isDrawingEpoch(epoch) else { return }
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
        // Not a new epoch: a drawing being made or opened meanwhile goes on.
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
        let epoch = drawingEpoch
        func current() -> Bool { isDrawingEpoch(epoch) }
        do {
            let ins = try await engineCall("drawing.inspect").reply
            guard current(), let sheet = (ins["sheets"] as? [[String: Any]])?.first, let sid = sheet["id"] as? String else { return }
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
            guard current() else { return }
            let scene = try await engineCall("drawing.scene", ["sheet": sid]).reply
            guard current() else { return }
            drawingObjects = (scene["objects"] as? [[String: Any]] ?? []).compactMap { o in
                guard let id = o["object"] as? String, let kind = o["kind"] as? String, kind != "drawing_border",
                      let b = o["bounds_mm"] as? [String: Any], let lo = b["min"] as? [Double], let hi = b["max"] as? [Double],
                      lo.count == 2, hi.count == 2 else { return nil }
                return SheetObject(id: id, kind: kind, rect: CGRect(x: lo[0], y: lo[1], width: hi[0] - lo[0], height: hi[1] - lo[1]))
            }
            // One folder per reload: another open window must not replace this sheet's PDF.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Planos", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Only read back below: without this every redraw of the sheet left one behind.
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("craftpad-plano.pdf")
            _ = try await engineCall("drawing.export", ["sheet": sid, "format": "pdf", "path": url.path, "stamp": false])
            guard current() else { return }
            drawingPDF = try? Data(contentsOf: url)
            if let picked = drawingPicked { drawingPicked = drawingObjects.first { $0.id == picked.id } }
        } catch {
            // Closed meanwhile: the engine has no drawing open, which is no news to anyone.
            guard current() else { return }
            message = (error as? DrawingFailure)?.text ?? "No se pudo dibujar el plano."
        }
    }

    /// A change to the drawing, one Deshacer step, then the sheet again.
    @discardableResult
    func drawingChange(_ command: String, _ params: [String: Any]) async -> [String: Any]? {
        let epoch = drawingEpoch
        do {
            let r = try await engineCall(command, params)
            guard isDrawingEpoch(epoch) else { return nil }
            if r.steps > 0 { drawingUndo.append(r.steps) }
            await reloadDrawing()
            return r.reply
        } catch {
            guard isDrawingEpoch(epoch) else { return nil }
            message = (error as? DrawingFailure)?.text ?? "No se pudo cambiar el plano."
            return nil
        }
    }

    func undoDrawing() {
        guard let steps = drawingUndo.popLast() else { return }
        let box = self.box
        let epoch = drawingEpoch
        Task {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                worker.async {
                    for _ in 0..<steps {
                        do { try box.engine.undo() } catch {
                            CraftLog.engine.error("Drawing undo: \(String(describing: error), privacy: .public)")
                            break
                        }
                    }
                    cont.resume()
                }
            }
            guard isDrawingEpoch(epoch) else { return }
            drawingPicked = nil
            await reloadDrawing()
        }
    }

    func isDrawingEpoch(_ epoch: Int) -> Bool { epoch == drawingEpoch }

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
        let epoch = drawingEpoch
        drawingTapTask = Task {
            await previous?.value
            guard self.isDrawingEpoch(epoch) else { return }
            drawingBusy = true
            defer { if self.isDrawingEpoch(epoch) { drawingBusy = false } }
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
    func composeTitleCells() async {
        let epoch = drawingEpoch
        guard let ins = try? await engineCall("drawing.inspect").reply, isDrawingEpoch(epoch),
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
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(base).\(format)")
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
}
