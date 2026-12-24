import SwiftUI

/// The panel for the step in hand, floating at the right so the model stays visible and the
/// Pencil can keep picking while it is open.
struct PanelCard: View {
    @ObservedObject var store: EngineStore
    let panel: Panel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button { store.panel = nil } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }
                    .buttonStyle(.bordered)
                    .clipShape(Circle())
                    .accessibilityLabel("Cerrar")
            }
            switch panel {
            case .newSketch: NewSketchContent(store: store)
            case .emboss(let sketch, _, let body, let point):
                EmbossContent(store: store, sketch: sketch, bodyName: body, point: point)
            }
        }
        .padding(16)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    private var title: String {
        switch panel {
        case .newSketch: "Nuevo boceto"
        case .emboss(_, let name, _, _): "Relieve de «\(name)»"
        }
    }
}

/// Where a new sketch goes.
private struct NewSketchContent: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Un boceto es un dibujo 2D sobre un plano. Después lo extruyes para hacer un sólido.")
                .font(.footnote).foregroundStyle(.secondary)
            choice("Planta (XY)", "Dibujar sobre el suelo", "square.bottomhalf.filled") { store.startSketch(on: .xy) }
            choice("Alzado (XZ)", "Dibujar de frente", "square.lefthalf.filled") { store.startSketch(on: .xz) }
            choice("Perfil (YZ)", "Dibujar de lado", "square.righthalf.filled") { store.startSketch(on: .yz) }
            // Construction planes: sketched on by name, so the sketch follows the plane.
            ForEach(store.constructions.filter { $0.kind == "plane" && $0.origin.count == 3 && $0.dirX.count == 3 && $0.dirY.count == 3 }, id: \.id) { c in
                choice("Plano «\(c.name)»", "Un plano de construcción", "square.3.layers.3d") {
                    let v = { (a: [Float]) in SIMD3<Double>(a.map(Double.init)) }
                    store.startSketch(on: SketchPlane(origin: v(c.origin), xDir: v(c.dirX), yDir: v(c.dirY), standardName: c.name))
                }
            }
            let face = store.selection.contains(where: \.isFace)
            choice("En la cara seleccionada", face ? "Encima de la cara que tocaste" : "Primero toca una cara plana",
                   "cube.transparent") { store.startSketchOnSelectedFace() }
                .disabled(!face)
                .opacity(face ? 1 : 0.4)
        }
    }

    private func choice(_ title: String, _ detail: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 56)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }
}

/// A length in mm: its value, which opens the calculator, between big −/+ buttons.
struct LengthField: View {
    let title: String
    @Binding var value: Double
    /// Lets the minus button and the calculator go below zero (a signed distance).
    var allowsNegative = false
    /// Unit shown beside the field (mm for lengths, ° for angles).
    var unit: String = "mm"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button {
                    var v = (value - step).rounded(toPlaces: 3)
                    // Step over zero, which no tool takes, straight to the other side.
                    if allowsNegative, abs(v) < 1e-9 { v = -step }
                    value = allowsNegative ? v : max(0, v)
                } label: {
                    Image(systemName: "minus").frame(width: 40, height: 40)
                }
                .buttonStyle(.bordered)
                NumberButton(title: title, value: value, unit: unit, digits: 3) { v in
                    value = allowsNegative ? v : max(0, v)
                }
                .font(.title3)
                Text(unit).foregroundStyle(.secondary)
                Button {
                    var v = (value + step).rounded(toPlaces: 3)
                    if allowsNegative, abs(v) < 1e-9 { v = step }
                    value = v
                } label: {
                    Image(systemName: "plus").frame(width: 40, height: 40)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    /// Steps of about a tenth of the value: 0.1 below 1 mm, 1 below 10, 5 below 100…
    private var step: Double {
        switch value {
        case ..<1: 0.1
        case ..<10: 1
        case ..<100: 5
        default: 10
        }
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let m = pow(10, Double(places))
        return (self * m).rounded() / m
    }
}

// MARK: - Tool panels (kept in this file: the Xcode project lists files one by one)


/// The open tool's panel, at the right over the model. Each tool has its own controls; all
/// share the same frame: what it works on, its values, the preview's state, OK and Cancel.
/// The model keeps taking picks while it is open, and the preview follows every change.
struct ToolPanel: View {
    @ObservedObject var store: EngineStore
    let tool: ToolState

    private var binding: Binding<ToolState> {
        Binding(get: { store.activeTool ?? tool }, set: { new in
            store.activeTool = new
            // A value typed or stepped past what the edges take goes back to the last good
            // one, as dragging the arrow does; otherwise the preview stays empty and
            // «Aceptar» disabled.
            if new.kind == .fillet || new.kind == .chamfer { store.settleEdgeValue() }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: tool.kind.symbol).font(.title3).foregroundStyle(.tint)
                Text(store.importScaling ? "Tamaño de lo importado" : tool.kind.title).font(.headline)
                Spacer()
                if store.busy { ProgressView().controlSize(.small) }
            }

            TargetRow(store: store, tool: tool)

            switch tool.kind {
            case .extrude:
                ExtrudeControls(tool: binding, facesPicked: store.selection.contains(where: \.isFace))
                if !store.selection.contains(where: \.isFace) {
                    Toggle("Dejar el boceto visible", isOn: $store.keepSketchesVisible)
                }
            case .revolve:
                RevolveControls(tool: binding)
                Toggle("Dejar el boceto visible", isOn: $store.keepSketchesVisible)
            case .fillet, .chamfer:
                Picker("Tipo", selection: binding.kind) {
                    Text("Redondeo").tag(ToolKind.fillet)
                    Text("Chaflán").tag(ToolKind.chamfer)
                }
                .pickerStyle(.segmented)
                if tool.kind == .fillet {
                    LengthField(title: "Radio", value: binding.radius)
                } else {
                    LengthField(title: "Distancia", value: binding.distance)
                }
                Text("Arrastra la flecha de la arista: hacia dentro redondea, hacia fuera hace chaflán.")
                    .font(.footnote).foregroundStyle(.secondary)
            case .shell: ShellControls(tool: binding)
            case .offsetFace: OffsetControls(tool: binding)
            case .move: MoveControls(tool: binding)
            case .rotate: RotateControls(tool: binding, sketch: store.rotateSketch?.name)
            case .scale: ScaleControls(tool: binding, size: store.selectionSize, sketch: store.scaleSketch != nil)
            case .mirror: MirrorControls(tool: binding)
            case .patternLinear:
                LinearPatternControls(tool: binding, isSketch: false)
            case .patternCircular:
                CircularPatternControls(store: store, tool: binding, isSketch: false)
            case .sketchPatternLinear:
                LinearPatternControls(tool: binding, isSketch: true)
            case .sketchPatternCircular:
                CircularPatternControls(store: store, tool: binding, isSketch: true)
            case .union, .subtract, .intersect: Toggle("Conservar los cuerpos que se usan", isOn: binding.keepTools)
            case .box, .cylinder, .sphere, .cone, .torus, .constructPlane, .constructAxis, .constructPoint, .sweep, .loft,
            .splitBody, .splitFace, .replaceFace, .edgeOffset, .align, .draft, .hole, .thread:
                EmptyView() // BuildToolCard shows these
            }

            if let problem = store.toolProblem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if store.previewMeshes != nil {
                Label("Vista previa en naranja", systemImage: "eye").font(.footnote).foregroundStyle(.secondary)
            }

            HStack {
                Button(store.importScaling ? "Omitir" : "Cancelar", role: .cancel) { store.cancelTool() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.escape, modifiers: [])
                Button {
                    store.commitTool()
                } label: {
                    Text("Aceptar").frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(store.toolProblem != nil && store.previewMeshes == nil && !store.importScaling
                          && !(tool.kind == .scale && store.scaleSketch != nil))
            }
            .controlSize(.large)
        }
        .padding(16)
        .frame(width: 330)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
}

/// What the tool works on, and how to change it.
private struct TargetRow: View {
    @ObservedObject var store: EngineStore
    let tool: ToolState

    var body: some View {
        let (icon, text) = describe()
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 20)
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    /// The whole sketch, or the regions of it that are picked.
    private static func sketchText(_ t: SketchLayer, _ store: EngineStore, extra: String) -> String {
        let regions = store.selection.filter { $0.isProfile && $0.sketchID == t.id }.count
        if regions == 0 {
            return "\(t.name) entero · toca dentro de una figura para usar solo esa\(extra)"
        }
        return "\(regions == 1 ? "1 región" : "\(regions) regiones") de \(t.name) · toca más figuras para sumarlas"
    }

    private func describe() -> (String, String) {
        let faces = store.selection.filter(\.isFace).count
        let edges = store.selectedEdges
        switch tool.kind {
        case .extrude:
            if faces > 0 { return ("square.fill", faces == 1 ? "1 cara (empujar/tirar)" : "\(faces) caras (empujar/tirar)") }
            if let t = store.extrudeTarget { return ("pencil.and.outline", Self.sketchText(t, store, extra: " o una cara")) }
        case .revolve:
            if let t = store.extrudeTarget { return ("pencil.and.outline", Self.sketchText(t, store, extra: "")) }
        case .fillet, .chamfer:
            if edges > 0 {
                return ("line.diagonal", "\(edges) arista\(edges == 1 ? "" : "s") · toca para sumar o quitar; arrastra el Pencil para un área")
            }
        case .offsetFace:
            if faces > 0 { return ("square.fill", "\(faces) cara\(faces == 1 ? "" : "s") · toca para sumar o quitar") }
        case .rotate, .scale where store.rotateSketch != nil:
            if let t = store.rotateSketch { return ("pencil.and.outline", "Boceto «\(t.name)»") }
            let bodies = store.selectedBodies
            if !bodies.isEmpty { return ("cube", bodies.joined(separator: ", ")) }
        case .move, .scale, .mirror, .patternLinear, .patternCircular:
            let bodies = store.selectedBodies
            if !bodies.isEmpty { return ("cube", bodies.joined(separator: ", ")) }
        case .sketchPatternLinear, .sketchPatternCircular:
            let picked = store.sketchSelection
            if !picked.isEmpty { return ("pencil.and.outline", store.sketchSelectionTitle) }
            if case .profile(_, let name, _, _)? = store.selection.first {
                return ("pencil.and.outline", "Región de \(name)")
            }
            if case .sketch(_, let name)? = store.selection.first {
                return ("pencil.and.outline", name)
            }
        case .union, .subtract, .intersect:
            let bodies = store.selectedBodies
            if bodies.count >= 2 {
                return ("cube", "\(bodies[0]) ← \(bodies.dropFirst().joined(separator: ", ")) · el primero se queda")
            }
            if bodies.count == 1 { return ("cube", "\(bodies[0]) · toca otro cuerpo para combinarlo") }
        case .box, .cylinder, .sphere, .cone, .torus, .constructPlane, .constructAxis, .constructPoint, .sweep, .loft,
            .splitBody, .splitFace, .replaceFace, .edgeOffset, .align, .draft, .hole, .thread:
            break
        case .shell:
            return ("cube.transparent", faces == 0 ? "Sin caras abiertas: sólido hueco cerrado. Toca caras para abrirlas."
                                                   : "\(faces) cara\(faces == 1 ? "" : "s") abierta\(faces == 1 ? "" : "s") · toca para sumar o quitar")
        }
        return ("hand.tap", "Selecciona \(tool.kind.needs).")
    }
}

private struct ExtrudeControls: View {
    @Binding var tool: ToolState
    let facesPicked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LengthField(title: tool.symmetric ? "Distancia · o arrastra la flecha naranja"
                                              : "Distancia (negativa: hacia el otro lado) · o arrastra la flecha",
                        value: $tool.signedDistance, allowsNegative: !tool.symmetric)
            Picker("Operación", selection: $tool.cut) {
                Text(facesPicked ? "Añadir" : "Nuevo cuerpo").tag(false)
                Text("Cortar").tag(true)
            }
            .pickerStyle(.segmented)
            Picker("Dirección", selection: direction) {
                Text("Normal").tag(0)
                Text("Invertida").tag(1)
                Text("Simétrica").tag(2)
            }
            .pickerStyle(.segmented)
        }
    }

    private var direction: Binding<Int> {
        Binding(get: { tool.symmetric ? 2 : (tool.flipped ? 1 : 0) },
                set: { tool.symmetric = $0 == 2; tool.flipped = $0 == 1 })
    }
}

private struct RevolveControls: View {
    @Binding var tool: ToolState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Ángulo").font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    Slider(value: $tool.angle, in: 1...360, step: 1)
                    NumberButton(title: "Ángulo", value: tool.angle, unit: "°", hint: "De 1 a 360 grados.") { v in
                        tool.angle = min(max(v, 1), 360)
                    }
                    .frame(width: 64)
                    Text("°").foregroundStyle(.secondary)
                }
                HStack {
                    ForEach([90.0, 180.0, 270.0, 360.0], id: \.self) { a in
                        Button("\(Int(a))°") { tool.angle = a }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            Picker("Eje", selection: $tool.axis) {
                ForEach(RevolveAxis.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Toggle("Simétrica", isOn: $tool.symmetric)
            Picker("Operación", selection: $tool.cut) {
                Text("Nuevo cuerpo").tag(false)
                Text("Cortar").tag(true)
            }
            .pickerStyle(.segmented)
        }
    }
}

private struct ShellControls: View {
    @Binding var tool: ToolState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LengthField(title: "Espesor", value: $tool.thickness)
            Picker("Dirección", selection: $tool.shellDirection) {
                ForEach(ShellDirection.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }
}


// MARK: - Controls of the body and face tools

private struct OffsetControls: View {
    @Binding var tool: ToolState
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LengthField(title: "Distancia · o arrastra la flecha", value: $tool.signedDistance, allowsNegative: true)
            Picker("Sentido", selection: $tool.flipped) {
                Text("Hacia fuera").tag(false)
                Text("Hacia dentro").tag(true)
            }
            .pickerStyle(.segmented)
        }
    }
}

private struct MoveControls: View {
    @Binding var tool: ToolState
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Desplazar").font(.subheadline).foregroundStyle(.secondary)
            AxisField(label: "X", value: $tool.translate.x)
            AxisField(label: "Y", value: $tool.translate.y)
            AxisField(label: "Z", value: $tool.translate.z)
            Text("Girar sobre su centro").font(.subheadline).foregroundStyle(.secondary).padding(.top, 4)
            HStack {
                Slider(value: $tool.rotation, in: -180...180, step: 1)
                NumberButton(title: "Ángulo", value: tool.rotation, unit: "°") { tool.rotation = $0 }.frame(width: 64)
                Text("°").foregroundStyle(.secondary)
            }
            Picker("Eje", selection: $tool.rotationAxis) {
                ForEach(WorldAxis.allCases) { Text("Eje \($0.rawValue)").tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }
}

/// Girar: an axis, an angle (typed, slid or dragged on the ring in the view) and quick turns.
private struct RotateControls: View {
    @Binding var tool: ToolState
    let sketch: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(sketch.map { "Gira el boceto «\($0)» en 3D, sobre su centro." } ?? "Gira los cuerpos seleccionados sobre su centro.")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("Eje", selection: $tool.rotationAxis) {
                ForEach(WorldAxis.allCases) { Text("Eje \($0.rawValue)").tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Text("Ángulo")
                Spacer()
                NumberButton(title: "Ángulo", value: tool.rotation, unit: "°") { tool.rotation = $0 }.frame(width: 80)
                Text("°").foregroundStyle(.secondary)
            }
            Slider(value: $tool.rotation, in: -180...180, step: 1)
            HStack {
                ForEach([-90.0, 90.0, 180.0], id: \.self) { step in
                    Button(step > 0 ? "+\(Int(step))°" : "\(Int(step))°") {
                        var d = tool.rotation + step
                        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
                        tool.rotation = d
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                }
            }
            Text("También puedes arrastrar el anillo naranja en la vista.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// One signed coordinate in mm.
private struct AxisField: View {
    let label: String
    @Binding var value: Double
    var body: some View {
        HStack {
            Text(label).font(.body.weight(.semibold)).frame(width: 20)
            NumberButton(title: label, value: value, digits: 3) { value = $0 }
            Text("mm").foregroundStyle(.secondary)
            Stepper("", value: $value, step: 1).labelsHidden()
        }
    }
}

private struct ScaleControls: View {
    @Binding var tool: ToolState
    /// The object's size now, mm (a sketch: its x and y, z 0).
    let size: SIMD3<Double>?
    let sketch: Bool

    private var axes: [(String, WritableKeyPath<SIMD3<Double>, Double>)] {
        sketch ? [("Ancho", \.x), ("Alto", \.y)] : [("X", \.x), ("Y", \.y), ("Z", \.z)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let size {
                Text("Tamaño actual: " + axes.map { fmt(size[keyPath: $0.1]) }.joined(separator: " × ") + " mm")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle("Proporcional", isOn: $tool.scaleUniform)
            if tool.scaleUniform {
                HStack {
                    Text("Factor")
                    Spacer()
                    NumberButton(title: "Factor", value: tool.factor, unit: "×",
                                 hint: "2 duplica el tamaño; 0,5 lo reduce a la mitad.", digits: 4) { if $0 > 0 { tool.factor = $0 } }
                        .frame(width: 80)
                    Text("= \(fmt(tool.factor * 100)) %").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Slider(value: $tool.factor, in: 0.1...5, step: 0.05)
                HStack {
                    ForEach([0.5, 2.0, 10.0, 25.4], id: \.self) { f in
                        Button(f == 25.4 ? "pulg→mm" : "× \(f.formatted())") { tool.factor = f }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            if let size {
                Text(tool.scaleUniform ? "O escribe el tamaño final de un lado:" : "Tamaño final por eje:")
                    .font(.subheadline).foregroundStyle(.secondary)
                ForEach(axes, id: \.0) { axis in
                    let now = size[keyPath: axis.1]
                    if now > 1e-6 {
                        HStack {
                            Text(axis.0).frame(width: 52, alignment: .leading)
                            let final = target(axis.1, now)
                            NumberButton(title: "Tamaño final: \(axis.0)", value: final.wrappedValue) { final.wrappedValue = $0 }
                            Text("mm").foregroundStyle(.secondary)
                            if !tool.scaleUniform {
                                Text("× \(fmt(tool.scaleFactors[keyPath: axis.1]))").font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
                            }
                        }
                    }
                }
            }
            Picker("Desde", selection: $tool.scaleAboutOrigin) {
                Text("Su centro").tag(false)
                Text(sketch ? "Origen del boceto" : "Origen").tag(true)
            }
            .pickerStyle(.segmented)
        }
    }

    /// The final size along one axis: setting it sets the factor (all of them when proportional).
    private func target(_ axis: WritableKeyPath<SIMD3<Double>, Double>, _ now: Double) -> Binding<Double> {
        Binding(
            get: { now * (tool.scaleUniform ? tool.factor : tool.scaleFactors[keyPath: axis]) },
            set: { v in
                guard v > 0 else { return }
                let f = v / now
                if tool.scaleUniform { tool.factor = f } else { tool.scaleFactors[keyPath: axis] = f }
            })
    }

    private func fmt(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }
}

private struct MirrorControls: View {
    @Binding var tool: ToolState
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Plano", selection: $tool.mirrorPlane) {
                ForEach(MirrorPlane.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Toggle("Unir con el original", isOn: $tool.joinResult)
        }
    }
}

private struct LinearPatternControls: View {
    @Binding var tool: ToolState
    var isSketch = false

    private var axes: [WorldAxis] { isSketch ? [.x, .y] : WorldAxis.allCases }
    private var quantity: Binding<Int> {
        Binding(get: { tool.count + 1 }, set: { tool.count = max(1, $0 - 1) })
    }
    private var quantity2: Binding<Int> {
        Binding(get: { tool.count2 + 1 }, set: { tool.count2 = max(1, $0 - 1) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Stepper("Cantidad: \(tool.count + 1) (incluye el original)", value: quantity, in: 2...100)
            Picker("Tipo de distancia", selection: $tool.patternDistanceMode) {
                ForEach(PatternMeasureMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            LengthField(title: tool.patternDistanceMode == .total ? "Distancia total" : "Separación",
                        value: $tool.spacing)
            VStack(alignment: .leading, spacing: 4) {
                Text(isSketch ? "Dirección 1 (ejes del boceto)" : "Dirección 1")
                    .font(.subheadline).foregroundStyle(.secondary)
                Picker("Dirección 1", selection: $tool.patternAxis1) {
                    ForEach(axes) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Toggle("Segunda dirección", isOn: $tool.patternSecondDirection)
            if tool.patternSecondDirection {
                Divider()
                Stepper("Cantidad 2: \(tool.count2 + 1) (incluye el original)", value: quantity2, in: 2...100)
                Picker("Tipo de distancia 2", selection: $tool.patternDistanceMode2) {
                    ForEach(PatternMeasureMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LengthField(title: tool.patternDistanceMode2 == .total ? "Distancia total 2" : "Separación 2",
                            value: $tool.spacing2)
                Picker("Dirección 2", selection: $tool.patternAxis2) {
                    ForEach(axes) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if !isSketch {
                Divider()
                Picker("Resultado", selection: $tool.patternJoin) {
                    Text("Cuerpo nuevo").tag(false)
                    Text("Unir").tag(true)
                }
                .pickerStyle(.segmented)
                Text("Arrastra la flecha naranja para ajustar la distancia de la dirección 1.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("El patrón mantiene las restricciones del boceto y se aplica al pulsar Aceptar.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct CircularPatternControls: View {
    @ObservedObject var store: EngineStore
    @Binding var tool: ToolState
    var isSketch = false

    private var quantity: Binding<Int> {
        Binding(get: { tool.count + 1 }, set: { tool.count = max(1, $0 - 1) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Stepper("Cantidad: \(tool.count + 1) (incluye el original)", value: quantity, in: 2...360)
            Picker("Tipo de ángulo", selection: $tool.patternAngleMode) {
                ForEach(PatternMeasureMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            LengthField(title: tool.patternAngleMode == .total ? "Ángulo total" : "Ángulo entre copias",
                        value: $tool.angle, unit: "°")
            VStack(alignment: .leading, spacing: 6) {
                Text("Centro de giro").font(.subheadline).foregroundStyle(.secondary)
                if isSketch {
                    if store.patternCenterPicking {
                        Text("Toca un punto o el centro de un círculo en el boceto.")
                            .font(.footnote).foregroundStyle(.orange)
                        Button("Cancelar selección") { store.patternCenterPicking = false }
                            .buttonStyle(.bordered).controlSize(.small)
                    } else {
                        Text("Sin elegir: centro del boceto.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Elegir centro en el boceto") { store.patternCenterPicking = true }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                } else {
                    if store.patternCenterPicking {
                        Text("Toca una arista recta o circular, o una cara cilíndrica/redonda, para usarla como eje y centro de giro.")
                            .font(.footnote).foregroundStyle(.orange)
                        Button("Cancelar selección") { store.patternCenterPicking = false }
                            .buttonStyle(.bordered).controlSize(.small)
                    } else if let ref = tool.patternCenterRef {
                        Text(ref.kind == .face ? "Cara de «\(ref.body)»" : "Arista de «\(ref.body)»")
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Button("Elegir otro") { store.patternCenterPicking = true }
                                .buttonStyle(.bordered).controlSize(.small)
                            Button("Quitar") { tool.patternCenterRef = nil }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    } else {
                        Text("Sin elegir: gira alrededor del eje \(tool.patternAxis.rawValue) de la escena.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Picker("Eje", selection: $tool.patternAxis) {
                            ForEach(WorldAxis.allCases) { Text("Eje \($0.rawValue)").tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Button("Elegir centro en el modelo") { store.patternCenterPicking = true }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            if !isSketch {
                Divider()
                Picker("Resultado", selection: $tool.patternJoin) {
                    Text("Cuerpo nuevo").tag(false)
                    Text("Unir").tag(true)
                }
                .pickerStyle(.segmented)
            } else {
                Text("El patrón mantiene las restricciones del boceto y se aplica al pulsar Aceptar.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}


// MARK: - Export

/// The top bar's Export menu: every format for the whole design, and again for the selection.
struct ExportMenu: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        Menu {
            Section("Exportar el diseño") {
                ForEach(ExportFormat.allCases) { format in
                    Button { store.export(format, selectionOnly: false) } label: {
                        Label { Text(format.title); Text(format.detail) } icon: { Image(systemName: format.symbol) }
                    }
                }
            }
            let picked = store.selectedBodies
            if !picked.isEmpty {
                Section(picked.count == 1 ? "Exportar «\(picked[0])»" : "Exportar \(picked.count) cuerpos seleccionados") {
                    ForEach(ExportFormat.allCases) { format in
                        Button { store.export(format, selectionOnly: true) } label: {
                            Label(format.title, systemImage: format.symbol)
                        }
                    }
                }
            }
            Section("En 2D") {
                if let (id, name) = store.exportableSketch {
                    Button { store.exportSketch(id, name: name, format: "dxf") } label: {
                        Label { Text("«\(name)» a DXF"); Text("Líneas, arcos y círculos en milímetros") } icon: { Image(systemName: "square.and.pencil") }
                    }
                    Button { store.exportSketch(id, name: name, format: "svg") } label: {
                        Label { Text("«\(name)» a SVG"); Text("Para corte láser, vinilo o web") } icon: { Image(systemName: "photo") }
                    }
                }
                Button {
                    store.loadDrawings()
                    store.showDrawings = true
                } label: {
                    Label { Text("Plano 2D a PDF, SVG o DXF…"); Text("Abre un plano y usa su botón Exportar") } icon: { Image(systemName: "doc.richtext") }
                }
            }
        } label: {
            Label("Exportar", systemImage: "square.and.arrow.up")
        }
        .menuOrder(.fixed)
        .disabled((store.meshes.isEmpty && store.sketchLayers.isEmpty) || store.busy)
        .help("Exportar a STL, 3MF, OBJ, STEP, IGES, glTF o USDZ; bocetos y planos a DXF, SVG o PDF")
    }
}

/// The system share sheet for exported files: Save to Files, AirDrop, Mail, or open in a slicer.
struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}


// MARK: - Emboss

/// Depth and direction for embossing a sketch onto the picked face.
private struct EmbossContent: View {
    @ObservedObject var store: EngineStore
    let sketch: UInt64
    let bodyName: String
    let point: SIMD3<Double>
    @State private var depth = 1.0
    @State private var deboss = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Las regiones cerradas del boceto se elevan sobre la cara o se graban en ella. Funciona en caras planas y en paredes cilíndricas.")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("Modo", selection: $deboss) {
                Text("Relieve").tag(false)
                Text("Grabado").tag(true)
            }
            .pickerStyle(.segmented)
            HStack {
                Text("Profundidad")
                Spacer()
                NumberButton(title: "Profundidad", value: depth) { if $0 > 0 { depth = $0 } }.frame(width: 80)
                Text("mm").foregroundStyle(.secondary)
            }
            Stepper("", value: $depth, in: 0.1...100, step: 0.5).labelsHidden()
            Button {
                store.emboss(sketch: sketch, body: bodyName, point: point, depth: depth, deboss: deboss)
            } label: {
                Label(deboss ? "Grabar" : "Hacer relieve", systemImage: "checkmark").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(depth <= 0)
        }
    }
}


// MARK: - Constraints, under the view cube

/// One icon per kind of constraint, so the panel stays small (names in tooltips).
/// A constraint's own icon, drawn here (SF Symbols has no CAD constraint set, and the nearest
/// symbols looked alike). One per kind: horizontal, vertical, parallel, perpendicular, tangent,
/// coincident, concentric, equal, collinear, symmetric, fixed, midpoint, point on curve,
/// length, distance, angle, radius, diameter.
struct ConstraintGlyph: View {
    let kind: String
    var size: CGFloat = 18
    var color: Color = .primary

    /// The kind an action offered in the panel adds, by its Spanish title.
    static func kind(action title: String) -> String {
        switch title {
        case "Horizontal", "Todas horizontales": "horizontal"
        case "Vertical", "Todas verticales": "vertical"
        case "Paralela", "Paralelas": "parallel"
        case "Perpendicular": "perpendicular"
        case "Tangente": "tangent"
        case "Igual", "Iguales": "equal"
        case "Concéntrica", "Concéntricas": "concentric"
        case "Colineal", "Colineales": "collinear"
        case "Coincidente": "coincident"
        case "Simétrica", "Simetría": "symmetric"
        case "Punto medio": "midpoint"
        case "Fijar": "fixed"
        case "Longitud": "length"
        case "Distancia": "distance"
        case "Radio": "radius"
        case "Diámetro": "diameter"
        case "Ángulo": "angle"
        default: title.lowercased()
        }
    }

    /// The engine's type names vary in case and spelling (`Fix`, `fixed`, `horizontal_distance`…).
    private var normal: String {
        let k = kind.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
        if k.contains("diameter") || k.contains("diámetro") { return "diameter" }
        if k.contains("radius") || k.contains("radio") || k == "radial" { return "radius" }
        if k.contains("angle") || k.contains("ángulo") || k == "arcsweep" { return "angle" }
        if k.contains("distance") || k.contains("distancia") { return "distance" }
        if k.contains("length") || k.contains("longitud") { return "length" }
        if k.contains("perpendicular") { return "perpendicular" }
        if k.contains("parallel") { return "parallel" }
        if k.contains("horizontal") { return "horizontal" }
        if k.contains("vertical") { return "vertical" }
        if k.contains("tangent") { return "tangent" }
        if k.contains("concentric") { return "concentric" }
        if k.contains("collinear") { return "collinear" }
        if k.contains("coincident") { return "coincident" }
        if k.contains("midpoint") { return "midpoint" }
        if k.contains("symmetr") { return "symmetric" }
        if k.contains("fix") || k.contains("lock") || k.contains("ground") { return "fixed" }
        if k.contains("equal") { return "equal" }
        if k.contains("oncurve") || k.contains("online") || k.contains("onarc") || k.contains("oncircle") { return "pointoncurve" }
        return k
    }

    var body: some View {
        let kind = normal
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            ctx.translateBy(x: (sz.width - s) / 2, y: (sz.height - s) / 2)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
            let w = max(1.3, s * 0.09)
            let thin = StrokeStyle(lineWidth: w * 0.75, lineCap: .round, lineJoin: .round)
            let line = StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round)
            let shade = GraphicsContext.Shading.color(color)
            func stroke(_ path: Path, _ style: StrokeStyle? = nil) { ctx.stroke(path, with: shade, style: style ?? line) }
            func seg(_ a: CGPoint, _ b: CGPoint, _ style: StrokeStyle? = nil) {
                stroke(Path { $0.move(to: a); $0.addLine(to: b) }, style)
            }
            func dot(_ c: CGPoint, _ r: CGFloat = 0.09) {
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r * s, y: c.y - r * s, width: 2 * r * s, height: 2 * r * s)), with: shade)
            }
            func circle(_ c: CGPoint, _ r: CGFloat, _ style: StrokeStyle? = nil) {
                stroke(Path(ellipseIn: CGRect(x: c.x - r * s, y: c.y - r * s, width: 2 * r * s, height: 2 * r * s)), style)
            }
            func arrowHead(at tip: CGPoint, from: CGPoint) {
                let dx = tip.x - from.x, dy = tip.y - from.y, l = max(hypot(dx, dy), 0.001)
                let ux = dx / l, uy = dy / l, a = 0.16 * s, b = 0.09 * s
                ctx.fill(Path {
                    $0.move(to: tip)
                    $0.addLine(to: CGPoint(x: tip.x - ux * a - uy * b, y: tip.y - uy * a + ux * b))
                    $0.addLine(to: CGPoint(x: tip.x - ux * a + uy * b, y: tip.y - uy * a - ux * b))
                    $0.closeSubpath()
                }, with: shade)
            }
            func letter(_ t: String, at c: CGPoint, size f: CGFloat) {
                ctx.draw(Text(t).font(.system(size: f * s, weight: .bold, design: .rounded)).foregroundColor(color), at: c)
            }
            switch kind {
            case "horizontal":
                seg(p(0.1, 0.62), p(0.9, 0.62)); dot(p(0.1, 0.62)); dot(p(0.9, 0.62))
                letter("H", at: p(0.5, 0.3), size: 0.42)
            case "vertical":
                seg(p(0.38, 0.1), p(0.38, 0.9)); dot(p(0.38, 0.1)); dot(p(0.38, 0.9))
                letter("V", at: p(0.74, 0.5), size: 0.42)
            case "parallel":
                seg(p(0.2, 0.9), p(0.5, 0.1)); seg(p(0.5, 0.9), p(0.8, 0.1))
            case "perpendicular":
                seg(p(0.1, 0.86), p(0.9, 0.86)); seg(p(0.5, 0.86), p(0.5, 0.12))
                stroke(Path { $0.move(to: p(0.5, 0.66)); $0.addLine(to: p(0.7, 0.66)); $0.addLine(to: p(0.7, 0.86)) }, thin)
            case "tangent":
                circle(p(0.5, 0.44), 0.32); seg(p(0.06, 0.76), p(0.94, 0.76)); dot(p(0.5, 0.76), 0.08)
            case "coincident":
                seg(p(0.12, 0.88), p(0.5, 0.5)); seg(p(0.5, 0.5), p(0.92, 0.3)); circle(p(0.5, 0.5), 0.15, thin); dot(p(0.5, 0.5), 0.07)
            case "concentric":
                circle(p(0.5, 0.5), 0.40); circle(p(0.5, 0.5), 0.21); dot(p(0.5, 0.5), 0.06)
            case "equal":
                seg(p(0.18, 0.36), p(0.82, 0.36)); seg(p(0.18, 0.64), p(0.82, 0.64))
            case "collinear":
                seg(p(0.06, 0.82), p(0.4, 0.58)); seg(p(0.6, 0.44), p(0.94, 0.2))
                stroke(Path { $0.move(to: p(0.4, 0.58)); $0.addLine(to: p(0.6, 0.44)) }, StrokeStyle(lineWidth: w * 0.6, lineCap: .round, dash: [w * 0.6, w * 1.4]))
                dot(p(0.4, 0.58), 0.07); dot(p(0.6, 0.44), 0.07)
            case "symmetric":
                stroke(Path { $0.move(to: p(0.5, 0.04)); $0.addLine(to: p(0.5, 0.96)) }, StrokeStyle(lineWidth: w * 0.7, lineCap: .round, dash: [w * 1.2, w * 1.2]))
                ctx.fill(Path { $0.move(to: p(0.38, 0.5)); $0.addLine(to: p(0.08, 0.26)); $0.addLine(to: p(0.08, 0.74)); $0.closeSubpath() }, with: shade)
                stroke(Path { $0.move(to: p(0.62, 0.5)); $0.addLine(to: p(0.92, 0.26)); $0.addLine(to: p(0.92, 0.74)); $0.closeSubpath() })
            case "fixed":
                stroke(Path { $0.addRoundedRect(in: CGRect(x: 0.2 * s, y: 0.46 * s, width: 0.6 * s, height: 0.44 * s), cornerSize: CGSize(width: 0.08 * s, height: 0.08 * s)) })
                stroke(Path { $0.move(to: p(0.33, 0.46)); $0.addLine(to: p(0.33, 0.32))
                    $0.addArc(center: p(0.5, 0.32), radius: 0.17 * s, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                    $0.addLine(to: p(0.67, 0.46)) })
                dot(p(0.5, 0.66), 0.06)
            case "midpoint":
                seg(p(0.06, 0.6), p(0.94, 0.6)); seg(p(0.06, 0.48), p(0.06, 0.72), thin); seg(p(0.94, 0.48), p(0.94, 0.72), thin)
                dot(p(0.5, 0.6), 0.11)
                seg(p(0.5, 0.18), p(0.5, 0.36), thin)
            case "pointoncurve":
                stroke(Path { $0.move(to: p(0.06, 0.8)); $0.addQuadCurve(to: p(0.94, 0.8), control: p(0.5, -0.1)) })
                dot(p(0.5, 0.36), 0.11)
            case "length":
                seg(p(0.08, 0.84), p(0.92, 0.84), thin)
                seg(p(0.08, 0.3), p(0.08, 0.92), thin); seg(p(0.92, 0.3), p(0.92, 0.92), thin)
                seg(p(0.22, 0.5), p(0.78, 0.5)); arrowHead(at: p(0.1, 0.5), from: p(0.5, 0.5)); arrowHead(at: p(0.9, 0.5), from: p(0.5, 0.5))
            case "distance":
                dot(p(0.14, 0.86), 0.1); dot(p(0.86, 0.14), 0.1)
                seg(p(0.3, 0.7), p(0.7, 0.3)); arrowHead(at: p(0.24, 0.76), from: p(0.5, 0.5)); arrowHead(at: p(0.76, 0.24), from: p(0.5, 0.5))
            case "angle":
                seg(p(0.1, 0.86), p(0.92, 0.86)); seg(p(0.1, 0.86), p(0.72, 0.16))
                stroke(Path { $0.addArc(center: p(0.1, 0.86), radius: 0.5 * s, startAngle: .degrees(-48.5), endAngle: .degrees(0), clockwise: false) }, thin)
                arrowHead(at: p(0.6, 0.86 - 0.02), from: p(0.6, 0.6))
            case "radius":
                circle(p(0.5, 0.5), 0.42); dot(p(0.5, 0.5), 0.06)
                seg(p(0.5, 0.5), p(0.8, 0.2), thin); arrowHead(at: p(0.8, 0.2), from: p(0.5, 0.5))
                letter("R", at: p(0.38, 0.68), size: 0.36)
            case "diameter":
                circle(p(0.5, 0.5), 0.34); seg(p(0.12, 0.88), p(0.88, 0.12))
            default:
                // A chain link: a constraint of a kind with no drawing of its own.
                stroke(Path { $0.addRoundedRect(in: CGRect(x: 0.04 * s, y: 0.32 * s, width: 0.56 * s, height: 0.36 * s), cornerSize: CGSize(width: 0.18 * s, height: 0.18 * s)) })
                stroke(Path { $0.addRoundedRect(in: CGRect(x: 0.4 * s, y: 0.32 * s, width: 0.56 * s, height: 0.36 * s), cornerSize: CGSize(width: 0.18 * s, height: 0.18 * s)) })
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The constraints of the sketch in hand, as Shapr3D and MakerSVG do them. While editing:
/// every constraint as an icon (lit when the picked curves are enough, waiting for more curves
/// otherwise), then those the sketch has. A finished sketch: only those it has.
struct ConstraintsPanel: View {
    @ObservedObject var store: EngineStore
    let info: ConstraintInfo

    private static let columns = [GridItem(.adaptive(minimum: 36), spacing: 4)]

    var body: some View {
        let picked = Set(info.editing ? store.sketchSelection : [])
        let shown = picked.isEmpty ? info.items : info.items.filter { !$0.curves.isDisjoint(with: picked) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ConstraintGlyph(kind: "perpendicular", size: 16, color: .accentColor)
                Text("Restricciones").font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: info.fullyConstrained ? "checkmark.seal.fill" : "seal")
                    .foregroundStyle(info.fullyConstrained ? .green : .secondary)
                    .help(status)
                    .accessibilityLabel(status)
                if !info.fullyConstrained, let dof = info.dof {
                    Text("\(dof)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).help(status)
                }
            }
            if info.editing {
                LazyVGrid(columns: Self.columns, spacing: 4) {
                    ForEach(SketchConstraintKind.allCases.filter { !$0.isDimension }) { kindButton($0) }
                }
                LazyVGrid(columns: Self.columns, spacing: 4) {
                    ForEach(SketchConstraintKind.allCases.filter(\.isDimension)) { kindButton($0) }
                }
                if let pending = store.pendingConstraint {
                    HStack(alignment: .top, spacing: 6) {
                        Text("«\(pending.title)»: toca \(pending.needs)\(store.sketchSelection.isEmpty ? "" : " (llevas \(store.sketchSelection.count))").")
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button { store.cancelPendingConstraint() } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("Cancelar")
                    }
                    .padding(6)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                } else if store.sketchSelection.isEmpty {
                    Text("Elige una restricción y toca las curvas, o toca primero las curvas.")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !shown.isEmpty {
                Divider()
                Text(picked.isEmpty ? "En el boceto" : "De lo seleccionado").font(.caption2).foregroundStyle(.secondary)
                LazyVGrid(columns: Self.columns, spacing: 4) {
                    ForEach(shown) { item in ConstraintChip(store: store, item: item) }
                }
            }
        }
        .padding(10)
        .frame(width: 214)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func kindButton(_ kind: SketchConstraintKind) -> some View {
        let status = store.constraintStatus(kind)
        let pending = store.pendingConstraint == kind
        let ready: Bool, possible: Bool
        switch status {
        case .ready: ready = true; possible = true
        case .needsMore: ready = false; possible = true
        case .invalid: ready = false; possible = false
        }
        return Button { store.chooseConstraint(kind) } label: {
            ConstraintGlyph(kind: kind.rawValue, size: 20, color: pending ? .white : (ready ? .accentColor : .primary))
                .frame(width: 36, height: 36)
                .background(pending ? Color.accentColor : (ready ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemFill)),
                            in: RoundedRectangle(cornerRadius: 8))
                .opacity(possible || pending ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .help(kind.title + (ready ? "" : " — toca \(kind.needs)"))
        .accessibilityLabel(kind.title)
    }

    private var status: String {
        if info.fullyConstrained { return "Totalmente definido" }
        if let dof = info.dof { return dof == 1 ? "1 grado libre" : "\(dof) grados libres" }
        return "Restricciones"
    }
}

/// An existing constraint: its icon (a dimension also its value, small). Tap: its curves light
/// up in the drawing and its editor opens (value, Quitar).
private struct ConstraintChip: View {
    @ObservedObject var store: EngineStore
    let item: SketchConstraintItem
    @State private var open = false

    var body: some View {
        let selected = store.selectedConstraintID == item.id
        Button {
            store.selectedConstraintID = item.id
            // Its marker in the drawing opens the editor; with none on screen, the chip does.
            open = !store.constraintMarkers.contains { $0.item.id == item.id && $0.primary }
        } label: {
            VStack(spacing: 0) {
                ConstraintGlyph(kind: item.kind, size: item.value != nil && item.param != nil ? 16 : 20,
                                color: selected ? .white : .primary)
                if let v = item.value, item.param != nil {
                    Text(ConstraintEditor.short(v)).font(.system(size: 9).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundStyle(selected ? .white : .primary)
                }
            }
            .frame(width: 36, height: 36)
            .background(selected ? Color.blue : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .help(ConstraintEditor.tooltip(item))
        .accessibilityLabel(ConstraintEditor.tooltip(item))
        .popover(isPresented: $open) {
            ConstraintEditor(store: store, item: item) { open = false }
        }
        .onChange(of: open) { _, now in if !now, store.selectedConstraintID == item.id { store.selectedConstraintID = nil } }
    }
}

/// A constraint's editor, from its marker or its chip: name, value (dimensions), Quitar.
struct ConstraintEditor: View {
    @ObservedObject var store: EngineStore
    let item: SketchConstraintItem
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label { Text(item.title) } icon: { ConstraintGlyph(kind: item.kind, size: 20) }.font(.headline)
            if item.param != nil {
                HStack {
                    // The calculator opens over the drawing, once this popover is out of its way.
                    Button { close(); store.numberEntry = numberSpec } label: {
                        HStack {
                            Text("Valor")
                            Spacer()
                            Text(Self.format(item)).monospacedDigit().foregroundStyle(Color.accentColor).lineLimit(1)
                            Text(item.unit).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Valor: \(Self.format(item)) \(item.unit)")
                    Button { close(); store.openFormula(formula) } label: {
                        Image(systemName: "function").frame(width: 38, height: 40)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fórmula")
                }
            }
            Button(role: .destructive) { store.deleteConstraint(item); close() } label: {
                Label("Quitar restricción", systemImage: "trash")
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(width: 250)
    }

    private var numberSpec: CalculatorSpec {
        CalculatorSpec(id: UUID().uuidString, title: item.title, unit: item.unit, initial: item.value ?? 0,
                       hint: "Al aceptar, el boceto se ajusta a esta medida.") { v in
            store.setDimension(item, to: DesignView.plainNumber(v))
        }
    }

    private var formula: EngineStore.FormulaEntry {
        EngineStore.FormulaEntry(title: item.title, message: "Una fórmula con variables, por ejemplo «ancho / 2».",
                                 initial: Self.format(item)) { _, text, _ in store.setDimension(item, to: text) }
    }

    static func tooltip(_ item: SketchConstraintItem) -> String {
        if let v = item.value, item.param != nil { return "\(item.title): \(short(v))\(item.isAngle ? "°" : " mm")" }
        return item.title
    }

    static func short(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
    }

    /// What it shows, and what the formula's field starts with: the expression when it is one
    /// (a formula or a parameter name), else the value.
    static func format(_ item: SketchConstraintItem) -> String {
        if let e = item.expression?.trimmingCharacters(in: .whitespaces), !e.isEmpty, !isPlainNumber(e) { return e }
        if let v = item.value { return v.formatted(.number.precision(.fractionLength(0...3)).grouping(.never)) }
        return item.expression ?? ""
    }

    /// "12.5", "12,5 mm", "30 deg": a number with at most a unit after it.
    static func isPlainNumber(_ e: String) -> Bool {
        e.range(of: #"^-?[0-9]+([.,][0-9]+)?\s*(mm|deg|°|rad)?$"#, options: .regularExpression) != nil
    }
}

/// A constraint's marker beside its curve in the drawing. Tap: its curves light up in blue and,
/// from its first marker, its editor opens.
struct ConstraintMarkerView: View {
    @ObservedObject var store: EngineStore
    let marker: ConstraintMarker

    var body: some View {
        let item = marker.item
        let selected = store.selectedConstraintID == item.id
        let dimension = item.param != nil && item.value != nil
        Button {
            store.selectedConstraintID = selected ? nil : item.id
        } label: {
            HStack(spacing: 2) {
                ConstraintGlyph(kind: item.kind, size: 14, color: selected ? .white : .primary)
                if dimension, let v = item.value {
                    Text(ConstraintEditor.short(v)).font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(selected ? .white : .primary)
                }
            }
            .padding(.horizontal, dimension ? 6 : 4)
            .frame(minWidth: 24, minHeight: 24)
            .background(selected ? Color.blue : Color(.systemBackground).opacity(0.92), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Color.blue : Color.secondary.opacity(0.5), lineWidth: 1))
            .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .help(ConstraintEditor.tooltip(item))
        .accessibilityLabel(ConstraintEditor.tooltip(item))
        .popover(isPresented: Binding(get: { selected && marker.primary },
                                      set: { if !$0, store.selectedConstraintID == item.id { store.selectedConstraintID = nil } })) {
            ConstraintEditor(store: store, item: item) { store.selectedConstraintID = nil }
        }
        .position(marker.point)
    }
}

// MARK: - Primitives and construction geometry

/// The card of a primitive (Caja, Cilindro…) or of a construction plane, axis or point: where
/// it goes or what it is built from, its values as fields that open the calculator, and Aceptar.
struct BuildToolCard: View {
    @ObservedObject var store: EngineStore
    let tool: ToolState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: tool.kind.symbol).font(.title3).foregroundStyle(.tint)
                Text(tool.kind.title).font(.headline)
                Spacer()
                if store.busy { ProgressView().controlSize(.small) }
            }
            if tool.kind.isPrimitive { placement } else if tool.kind.isGuided { guided } else if tool.kind.isFaceTool { faceTool } else { references }

            ForEach(ToolField.fields(tool)) { field in
                HStack {
                    Text(field.title(tool.kind)).font(.subheadline).foregroundStyle(Color.secondary)
                    Spacer()
                    Button { store.toolFieldEntry = field } label: {
                        ValueField(label: nil, value: field.value(tool), unit: field.unit, tint: .orange)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.lift)
                    .accessibilityLabel(field.title(tool.kind))
                }
            }

            if tool.kind == .hole {
                HStack {
                    Text("Rosca").font(.subheadline).foregroundStyle(Color.secondary)
                    Spacer()
                    Picker("Rosca", selection: binding(\.holeThread)) {
                        Text("Sin rosca").tag("")
                        ForEach(["M2", "M2.5", "M3", "M4", "M5", "M6", "M8", "M10", "M12"], id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
            }
            if tool.kind == .thread {
                Toggle("Rosca real, para imprimir", isOn: binding(\.threadModeled)).font(.subheadline)
            }
            if tool.kind == .align {
                Toggle("Solo plano (sin apoyar ni centrar)", isOn: binding(\.alignOnlyPlane)).font(.subheadline)
                Toggle("Dar la vuelta", isOn: binding(\.alignFlip)).font(.subheadline)
            }
            if tool.kind == .sweep {
                Picker("Orientación", selection: binding(\.sweepOrientation)) {
                    ForEach(SweepOrientation.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            if (tool.kind.isPrimitive && tool.primitiveBody != nil) || (tool.kind.isGuided && !tool.guidedTargets.isEmpty) {
                Picker("Operación", selection: binding(\.primitiveOperation)) {
                    ForEach(PrimitiveOperation.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            if let problem = store.toolProblem, tool.kind.isPrimitive || !tool.constructRefs.isEmpty
                || tool.sweepProfile != nil || !tool.loftSections.isEmpty
                || (tool.kind.isFaceTool && faceToolComplete) {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if ready {
                Label("Vista previa en naranja", systemImage: "eye").font(.footnote).foregroundStyle(.secondary)
            }

            HStack {
                Button("Cancelar", role: .cancel) { store.cancelTool() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.escape, modifiers: [])
                Button { store.commitTool() } label: {
                    Text("Aceptar").frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(!ready)
            }
            .controlSize(.large)
        }
        .padding(16)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    private var ready: Bool {
        guard store.toolProblem == nil else { return false }
        return tool.kind.isPrimitive || tool.kind.isGuided || tool.kind.isFaceTool ? store.previewMeshes != nil : !store.constructionPreview.isEmpty
    }

    private func binding<V>(_ path: WritableKeyPath<ToolState, V>) -> Binding<V> {
        Binding(get: { (store.activeTool ?? tool)[keyPath: path] },
                set: { v in store.activeTool?[keyPath: path] = v })
    }

    private var placement: some View {
        let where_ = tool.primitiveBody.map { "Sobre una cara de «\($0)»" } ?? "Sobre la cuadrícula"
        return VStack(alignment: .leading, spacing: 4) {
            Label(where_, systemImage: tool.primitiveBody == nil ? "grid" : "square.fill").font(.subheadline)
            Text(tool.kind == .torus ? "Toca la cuadrícula o una cara para moverlo."
                                     : "Toca la cuadrícula o una cara para moverla; arrastra la flecha para la \(tool.kind == .sphere ? "medida" : "altura").")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Barrido: the figure and the path; Recubrir: the figures, numbered in order.
    private var guided: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(guidedHint).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            let rows: [(String, String, () -> Void)] = {
                if tool.kind == .sweep {
                    var out: [(String, String, () -> Void)] = []
                    if let profile = tool.sweepProfile {
                        out.append((profile.symbol, profile.title, { store.setSweepProfile(nil) }))
                    }
                    for piece in tool.sweepPath {
                        switch piece {
                        case .curve(_, let name, _): out.append(("point.topleft.down.to.point.bottomright.curvepath", "Recorrido: línea de \(name)", { store.toggleSweepPiece(piece) }))
                        case .edge(let body, _): out.append(("line.diagonal", "Recorrido: arista de \(body)", { store.toggleSweepPiece(piece) }))
                        }
                    }
                    return out
                }
                return tool.loftSections.enumerated().map { i, section in
                    ("\(i + 1).circle", section.title, { store.toggleLoftSection(section) })
                }
            }()
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8) {
                            Image(systemName: row.0).foregroundStyle(.green).frame(width: 18)
                            Text(row.1).font(.subheadline).lineLimit(1)
                            Spacer()
                            Button(action: row.2) { Image(systemName: "xmark.circle.fill").frame(width: 30, height: 30).contentShape(Rectangle()) }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .accessibilityLabel("Quitar \(row.1)")
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var guidedHint: String {
        if tool.kind == .loft {
            return tool.loftSections.isEmpty ? "Toca dentro de una figura cerrada de un boceto, o una cara plana."
                                             : "Toca la siguiente figura o cara, en orden. Toca el vacío para aceptar."
        }
        if tool.sweepProfile == nil { return "Toca dentro de una figura cerrada de un boceto, o una cara plana." }
        return tool.sweepPath.isEmpty ? "Ahora toca las líneas de boceto o las aristas del recorrido, en orden."
                                      : "Toca más tramos del recorrido, o el vacío para aceptar."
    }

    /// Dividir cuerpo/cara, reemplazar cara, desfase de arista: what is picked, and the planes
    /// that cut (the origin planes and construction planes are not faces to tap).
    private var faceTool: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(faceHint).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if ![.edgeOffset, .hole, .thread].contains(tool.kind), tool.faceBody != nil || !tool.facePicks.isEmpty {
                let planes = ["XY", "XZ", "YZ"] + store.constructions.filter { $0.kind == "plane" }.map(\.name)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(planes, id: \.self) { name in
                            let on = tool.cutter == .plane(name)
                            Button { store.setCutter(.plane(name)) } label: {
                                Text(name).frame(minWidth: 22, minHeight: 30)
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .tint(on ? .blue : .secondary)
                            .controlSize(.small)
                        }
                    }
                }
            }
            let rows: [(String, String, Color, () -> Void)] = {
                var out: [(String, String, Color, () -> Void)] = []
                if let body = tool.faceBody { out.append(("cube", body, .green, { store.setFaceBody(nil) })) }
                for face in tool.facePicks {
                    out.append(("square.fill", "Cara de \(face.body)", .green, { store.toggleFacePick(face) }))
                }
                if let edge = tool.offsetEdge { out.append(("line.diagonal", "Arista", .blue, { store.setOffsetEdge(nil) })) ; _ = edge }
                if let cutter = tool.cutter {
                    let prefix = switch tool.kind {
                    case .replaceFace: "Destino: "
                    case .align: "Hasta: "
                    case .draft: "Neutro: "
                    default: "Corta: "
                    }
                    out.append((cutter.symbol, prefix + cutter.title, .blue, { store.setCutter(nil) }))
                }
                return out
            }()
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8) {
                            Image(systemName: row.0).foregroundStyle(row.2).frame(width: 18)
                            Text(row.1).font(.subheadline).lineLimit(1)
                            Spacer()
                            Button(action: row.3) { Image(systemName: "xmark.circle.fill").frame(width: 30, height: 30).contentShape(Rectangle()) }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .accessibilityLabel("Quitar \(row.1)")
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    /// Everything a face tool needs is picked: a problem now is the engine's, worth showing
    /// (before, the hint above already says what to tap).
    private var faceToolComplete: Bool {
        switch tool.kind {
        case .splitBody: tool.faceBody != nil && tool.cutter != nil
        case .edgeOffset: !tool.facePicks.isEmpty && tool.offsetEdge != nil
        case .draft, .hole, .thread: !tool.facePicks.isEmpty
        default: !tool.facePicks.isEmpty && tool.cutter != nil
        }
    }

    private var faceHint: String {
        switch tool.kind {
        case .splitBody:
            if tool.faceBody == nil { return "Toca el cuerpo que quieres dividir." }
            if tool.cutter == nil { return "Ahora elige un plano, o toca una cara o una línea de boceto que lo corte." }
            if case .sketch(_, _, let curves)? = tool.cutter, !curves.isEmpty {
                return "Toca el vacío para aceptar; otra línea del mismo boceto se suma al corte."
            }
            return "Toca el vacío para aceptar."
        case .splitFace:
            if tool.facePicks.isEmpty { return "Toca las caras que quieres dividir." }
            return tool.cutter == nil ? "Toca más caras, o elige un plano, una cara de otro cuerpo o una línea de boceto que las corte."
                                      : "Toca el vacío para aceptar."
        case .replaceFace:
            if tool.facePicks.isEmpty { return "Toca la cara plana que quieres reemplazar." }
            return tool.cutter == nil ? "Ahora toca la cara paralela donde llevarla, o elige un plano."
                                      : "Toca el vacío para aceptar."
        case .align:
            if tool.facePicks.isEmpty {
                return tool.cutter == nil ? "Toca el cuerpo que quieres mover (o una cara suya)."
                                          : "Ahora toca el cuerpo que se mueve: se elige su mejor cara."
            }
            if tool.cutter == nil {
                return tool.alignAutoFace ? "La cara verde es la que se apoya; toca otra del mismo cuerpo para cambiarla. Ahora toca la cara de otro cuerpo donde va, o elige un plano."
                                          : "Ahora toca la cara de otro cuerpo donde va, o elige un plano."
            }
            return tool.alignOnlyPlane ? "Toca el vacío para aceptar."
                                       : "Se apoya centrada sobre la otra cara. Toca otra cara del cuerpo verde para cambiarla, o el vacío para aceptar."
        case .draft:
            if tool.facePicks.isEmpty { return "Toca las caras que se inclinan." }
            return tool.cutter == nil ? "Toca más caras. Se inclinan respecto al suelo (XY); elige otro plano neutro si quieres. Toca el vacío para aceptar."
                                      : "Toca más caras, o el vacío para aceptar."
        case .hole:
            return tool.facePicks.isEmpty ? "Toca el punto de una cara donde va el agujero."
                                          : "Toca otro punto para moverlo, o el vacío para aceptar."
        case .thread:
            return tool.facePicks.isEmpty ? "Toca una cara redonda: un eje o un agujero. La medida se elige sola."
                                          : "Toca más caras redondas, o el vacío para aceptar."
        default:
            if tool.facePicks.isEmpty { return tool.offsetEdge == nil ? "Toca la cara sobre la que va la línea, y una arista suya." : "Ahora toca la cara (la línea entra en ella)." }
            return tool.offsetEdge == nil ? "Ahora toca una arista de esa cara." : "La línea queda en un boceto nuevo. Toca el vacío para aceptar."
        }
    }

    /// The origin planes or axes, as buttons: they are not in the model to tap.
    private var origins: [String] {
        switch tool.kind {
        case .constructAxis: ["X", "Y", "Z", "XY", "XZ", "YZ"]
        case .constructPoint: ["XY", "XZ", "YZ"]
        default: ["XY", "XZ", "YZ", "X", "Y", "Z"]
        }
    }

    private var references: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Toca \(tool.kind.needs). Toca lo mismo otra vez para quitarlo; toca el vacío para aceptar.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                ForEach(origins, id: \.self) { name in
                    let on = tool.constructRefs.contains(.origin(name))
                    // Finger-sized: the chip is small, its touch area is not.
                    Button { store.toggleConstructRef(.origin(name)) } label: {
                        Text(name).frame(minWidth: 22, minHeight: 30)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(on ? .green : .secondary)
                    .controlSize(.small)
                }
            }
            if !tool.constructRefs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(tool.constructRefs.enumerated()), id: \.offset) { _, ref in
                        HStack(spacing: 8) {
                            Image(systemName: ref.symbol).foregroundStyle(.green).frame(width: 18)
                            Text(ref.title).font(.subheadline)
                            Spacer()
                            Button { store.toggleConstructRef(ref) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}
