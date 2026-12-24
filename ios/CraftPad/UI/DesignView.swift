import PDFKit
import PhotosUI
import SwiftUI
import simd

/// One design window, laid out as iPad CAD apps are:
/// - sidebar: the elements of the design (sketches and bodies), each with its eye;
/// - left rail: the tools for the mode you are in, as icons (names on hover and long-press);
/// - top right: the view gizmo (tap an axis to look along it);
/// - right: the panel for the step in hand, or the history when asked for;
/// - beside a pick: what can be done with it; bottom: a one-line hint.
struct DesignView: View {
    @ObservedObject var store: EngineStore
    /// Back to the project library; nil when the editor is shown on its own.
    var onClose: (() -> Void)? = nil
    /// Writes the design again after a save that failed.
    var onRetrySave: (() -> Void)? = nil
    @Environment(\.undoManager) private var systemUndoManager
    @State private var columns: NavigationSplitViewVisibility = .automatic
    @State private var squeezePalette = false
    /// A photo picked for a reference image, read into a file once picked.
    @State private var photoItem: PhotosPickerItem?

    /// The session's undo manager when the editor was opened from the library, else the system's.
    private var undoManager: UndoManager? { store.undoManager ?? systemUndoManager }

    private var valueTitle: String {
        switch store.activeTool?.kind {
        case .fillet?: "Radio"
        case .shell?: "Espesor"
        case .scale?: "Factor"
        case .patternLinear?, .sketchPatternLinear?:
            store.activeTool?.patternDistanceMode == .total ? "Distancia total" : "Separación"
        case .box?, .cylinder?, .cone?: "Altura"
        case .sphere?: "Radio"
        case .constructPlane?: "Desfase"
        default: "Distancia"
        }
    }

    /// The unit of the open tool's value: a scale factor is unitless, the rest are millimetres.
    private var valueUnit: String {
        store.activeTool?.kind == .scale ? "×" : "mm"
    }

    /// The calculator for whichever value was tapped: the arrow's, the draft angle, or a turn.
    private var calculatorSpec: CalculatorSpec? {
        if let entry = store.numberEntry { return entry }
        if let entry = store.patternEntryOpen, let tool = store.activeTool, tool.kind.isPattern {
            switch entry {
            case .angle:
                return CalculatorSpec(id: "patternAngle",
                                      title: tool.patternAngleMode == .total ? "Ángulo total" : "Ángulo entre copias",
                                      unit: "°", initial: tool.angle,
                                      hint: "Grados del patrón. Un valor negativo invierte el sentido de giro.") { v in
                    guard v != 0 else { return }
                    if v < 0 { store.activeTool?.patternReversed.toggle() }
                    store.activeTool?.angle = min(max(abs(v), 0.1), 360)
                }
            case .quantity:
                return CalculatorSpec(id: "patternQuantity", title: "Cantidad", unit: "×", initial: Double(tool.count + 1),
                                      hint: "Número total de instancias, incluida la original.") { v in
                    let n = Self.count(v)
                    if n >= 2 { store.activeTool?.count = min(n - 1, 359) }
                }
            case .quantity2:
                return CalculatorSpec(id: "patternQuantity2", title: "Cantidad · dirección 2", unit: "×", initial: Double(tool.count2 + 1),
                                      hint: "Número total de instancias en la segunda dirección, incluida la original.") { v in
                    let n = Self.count(v)
                    if n >= 2 { store.activeTool?.count2 = min(n - 1, 99) }
                }
            case .distance, .distance2:
                let second = entry == .distance2
                let total = (second ? tool.patternDistanceMode2 : tool.patternDistanceMode) == .total
                return CalculatorSpec(id: second ? "patternDistance2" : "patternDistance",
                                      title: (total ? "Distancia total" : "Separación") + (second ? " 2" : ""),
                                      unit: "mm", initial: second ? tool.spacing2 : tool.spacing,
                                      hint: total ? "Distancia desde la primera hasta la última copia." : "Distancia entre copias consecutivas.") { v in
                    guard v > 0 else { return }
                    if second { store.activeTool?.spacing2 = v } else { store.activeTool?.spacing = v }
                }
            }
        }
        if let field = store.toolFieldEntry, let tool = store.activeTool {
            return CalculatorSpec(id: "tool\(field.rawValue)", title: field.title(tool.kind), unit: field.unit,
                                  initial: field.value(tool), hint: field.hint) { v in
                guard var t = store.activeTool else { return }
                if field.set(v, on: &t) { store.activeTool = t }
            }
        }
        if let entry = store.sketchToolEntry {
            switch entry {
            case .polygonSides:
                return CalculatorSpec(id: "polygonSides", title: "Lados del polígono", unit: "", initial: Double(store.polygonSides),
                                      hint: "De 3 a 64 lados.") { v in
                    let n = Self.count(v)
                    if n >= 3 { store.polygonSides = min(n, 64) }
                }
            case .textHeight:
                return CalculatorSpec(id: "textHeight", title: "Altura del texto", unit: "mm", initial: store.textSettings.height,
                                      hint: "Altura de las mayúsculas, en milímetros.") { v in
                    if v > 0 { store.textSettings.height = min(v, 10_000) }
                }
            case .filletRadius:
                return CalculatorSpec(id: "sketchFillet", title: "Radio del redondeo", unit: "mm", initial: store.filletRadius,
                                      hint: "El mismo radio en todas las esquinas elegidas.") { v in
                    if v > 0 { store.filletRadius = v }
                }
            case .chamferDistance:
                return CalculatorSpec(id: "sketchChamfer", title: store.chamferMode == .equal ? "Distancia del chaflán" : "Distancia sobre la primera línea",
                                      unit: "mm", initial: store.chamferDistance,
                                      hint: "Desde la esquina hasta donde empieza el corte.") { v in
                    if v > 0 { store.chamferDistance = v }
                }
            case .chamferDistance2:
                return CalculatorSpec(id: "sketchChamfer2", title: "Distancia sobre la segunda línea", unit: "mm",
                                      initial: store.chamferDistance2, hint: "Desde la esquina, por la otra línea.") { v in
                    if v > 0 { store.chamferDistance2 = v }
                }
            case .chamferAngle:
                return CalculatorSpec(id: "sketchChamferAngle", title: "Ángulo del chaflán", unit: "°", initial: store.chamferAngle,
                                      hint: "Desde la primera línea, entre 0 y 180°.") { v in
                    if v > 0, v < 180 { store.chamferAngle = v }
                }
            }
        }
        if let param = store.featureInputEntry, let edit = store.featureEdit,
           let input = edit.inputs.first(where: { $0.param == param }) {
            let degrees = input.unit == "deg" || input.unit == "°"
            return CalculatorSpec(id: "feature\(edit.id)\(param)", title: "\(input.label) de \(edit.name)",
                                  unit: degrees ? "°" : input.unit, initial: input.value ?? 0,
                                  hint: "Al aceptar se recalcula esta operación y todo lo que viene después.") { v in
                store.setFeatureInput(param, expression: Self.expression(v, unit: input.unit))
            }
        }
        if store.sectionOffsetEntry, let s = store.section {
            return CalculatorSpec(id: "sectionOffset", title: "Desfase del corte", unit: "mm", initial: s.offset,
                                  hint: "Milímetros desde \(s.name.hasPrefix("Plano") ? "el origen" : "la cara"), por la flecha del corte; negativo, al otro lado.") { v in
                store.setSectionOffset(v)
            }
        }
        if let entry = store.gizmoEntry, store.gizmoKey == EngineStore.sectionKey {
            return CalculatorSpec(id: "sectionGizmo\(entry.axis.rawValue)\(entry.ring)",
                                  title: entry.ring ? "Inclinar el corte" : "Desplazar el corte", unit: entry.ring ? "°" : "mm",
                                  initial: entry.applied ?? (entry.ring ? 15 : 5),
                                  hint: entry.ring ? "Grados en el sentido de la flecha curva; negativo, al revés." : "Milímetros por la flecha; negativo, al revés.") { v in
                store.applyGizmoEntry(entry, value: v)
            }
        }
        if let entry = store.gizmoEntry {
            let what = entry.ring ? "Girar sobre \(entry.axis.rawValue)" : "Mover en \(entry.axis.rawValue)"
            return CalculatorSpec(id: "gizmo\(entry.axis.rawValue)\(entry.ring)", title: what, unit: entry.ring ? "°" : "mm",
                                  initial: entry.applied ?? (entry.ring ? 90 : 10),
                                  hint: entry.applied != nil
                                    ? "Cambia cuánto se movió en ese último paso."
                                    : entry.ring ? "Positivo gira en el sentido de las flechas del anillo; negativo, al revés."
                                                 : "Milímetros por la flecha; negativo, al revés.") { v in
                store.applyGizmoEntry(entry, value: v)
            }
        }
        if let axis = store.rotateEntryAxis {
            return CalculatorSpec(id: "rotate\(axis.rawValue)", title: "Girar sobre \(axis.rawValue)", unit: "°", initial: 90,
                                  hint: "Positivo gira en el sentido de las flechas del anillo; negativo, al revés.") { v in
                if v != 0 { store.applyRotation(axis: axis, degrees: v) }
            }
        }
        if store.taperEntryOpen, let tool = store.activeTool {
            return CalculatorSpec(id: "taper", title: "Ángulo de inclinación", unit: "°", initial: tool.taper,
                                  hint: "Inclinación de las paredes: positivo abre hacia fuera, negativo cierra hacia dentro. 0 = recto.") { v in
                store.activeTool?.taper = min(max(v, -89), 89)
            }
        }
        if store.valueEntryOpen, let tool = store.activeTool, let v = tool.draggedValue {
            let edge = store.edgeToolOpen
            let signed = tool.kind == .extrude || tool.kind == .offsetFace || tool.kind == .constructPlane
            let isScale = tool.kind == .scale
            return CalculatorSpec(id: "value", title: valueTitle, unit: valueUnit, initial: edge ? abs(v) : v,
                                  hint: edge ? "Tamaño del \(tool.kind == .fillet ? "redondeo" : "chaflán") en milímetros. Para cambiar entre redondeo y chaflán, arrastra la flecha hacia el otro lado."
                                             : isScale ? "Factor sin unidades: 2 duplica el tamaño, 0,5 lo reduce a la mitad."
                                             : signed ? "Milímetros. Un valor negativo va hacia el otro lado." : "Milímetros.") { v in
                if store.edgeToolOpen {
                    guard v > 0 else { return }
                    // The size only: Redondeo or Chaflán stays as it is.
                    if store.activeTool?.kind == .fillet { store.activeTool?.radius = v } else { store.activeTool?.distance = v }
                    store.settleEdgeValue()
                } else if v > 0 || (signed && v < 0) {
                    store.activeTool?.setDraggedValue(v)
                }
            }
        }
        return nil
    }

    /// A number as the engine's expression, in the input's own unit.
    static func expression(_ v: Double, unit: String) -> String {
        let n = plainNumber(v)
        switch unit {
        case "mm": return "\(n) mm"
        case "deg", "°": return "\(n) deg"
        default: return n
        }
    }

    /// A number as the engine reads it: a point, no grouping, no exponent, whatever its size.
    static func plainNumber(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(0...10)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    /// How many of something the calculator was given, whatever was typed: `Int` of a number
    /// past its range ends the app.
    static func count(_ v: Double) -> Int { Int(min(max(v.rounded(), 0), 100_000)) }

    private func closeCalculator() {
        store.numberEntry = nil
        store.featureInputEntry = nil
        store.sketchToolEntry = nil
        store.rotateEntryAxis = nil
        store.gizmoEntry = nil
        store.sectionOffsetEntry = false
        store.taperEntryOpen = false
        store.valueEntryOpen = false
        store.toolFieldEntry = nil
        store.patternEntryOpen = nil
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            ElementsSidebar(store: store, closeForTool: { columns = .detailOnly })
                .navigationTitle("Elementos")
        } detail: {
            ZStack {
                ViewportView(store: store, onSqueeze: { _ in
                    // The squeeze palette holds the sketch's drawing tools: only inside a sketch.
                    if store.sketch != nil { squeezePalette.toggle() }
                })
                    .ignoresSafeArea(edges: .bottom)

                // The sketch's constraint markers and the snap's label sit on the drawing, under
                // the bars and panels: a marker beside the left edge must not cover the rail.
                if store.sketch != nil {
                    GeometryReader { _ in
                        ForEach(store.constraintMarkers) { m in ConstraintMarkerView(store: store, marker: m) }
                        if let snap = store.snapIndicator { SnapLabel(snap: snap) }
                    }
                }

                HStack(alignment: .top) {
                    IconRail(store: store)
                    Spacer()
                    if let op = store.sketchOp, store.sketch != nil {
                        SketchOpPanel(store: store, op: op)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if store.sketchAttributesOpen, store.sketch != nil {
                        SketchAttributesPanel(store: store)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if store.activeTool?.kind == .rotate {
                        // Girar has no dialog: the rings in the model do it. Only a hint and Listo.
                        RotateHUD(store: store)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if store.activeTool?.kind == .move {
                        // Mover has no dialog: the arrows, the rings and the bar under them do it.
                        if store.moveGizmo == nil {
                            Label("Elige uno o más cuerpos, o un boceto, para moverlos.", systemImage: "hand.tap")
                                .font(.callout).padding(10)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                    } else if store.activeTool?.kind == .extrude {
                        // Extruir has no dialog: the arrow, the angle arc and their fields do it.
                        ExtrudeBar(store: store)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if store.activeTool?.kind.isPattern == true {
                        Color.clear.frame(width: 0, height: 0)
                    } else if let tool = store.activeTool, tool.kind.isPrimitive || tool.kind.isConstruct || tool.kind.isGuided || tool.kind.isFaceTool {
                        BuildToolCard(store: store, tool: tool)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if let tool = store.activeTool {
                        ToolPanel(store: store, tool: tool)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if store.measuring {
                        MeasurePanel(store: store)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if store.sectionEditing, store.section != nil {
                        SectionPanel(store: store)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if store.canvasPanel, !store.canvases.isEmpty {
                        ReferenceImagePanel(store: store)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if let panel = store.panel {
                        PanelCard(store: store, panel: panel)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if let edit = store.featureEdit {
                        FeatureEditPanel(store: store, edit: edit)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if store.showVariables {
                        VariablesPanel(store: store)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if store.showHistory {
                        HistoryPanel(store: store)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else {
                        VStack(alignment: .trailing, spacing: 12) {
                            AxisGizmo(store: store)
                            if let info = store.constraintInfo {
                                ConstraintsPanel(store: store, info: info)
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxHeight: .infinity, alignment: .top)

                VStack(spacing: 8) {
                    Spacer()
                    if let tool = store.activeTool, tool.kind.isPattern {
                        PatternBar(store: store, tool: tool)
                    }
                    if store.sketch != nil, SketchToolBar.shows(store.tool) {
                        SketchToolBar(store: store)
                    }
                    if store.sketch != nil, store.showLooseEnds {
                        LooseEndsBar(store: store)
                    }
                    if store.showHints { CoachCard(store: store) }
                }
                .padding(.bottom, 16)

                // The tool's value beside its arrow. What can be done with a pick is in the left
                // bar, not in a card beside it.
                GeometryReader { geo in
                    if let p = store.handleScreenPoint {
                        if store.activeTool?.kind == .extrude {
                            TaperArcHandle(store: store, tip: p, base: store.handleScreenBase ?? CGPoint(x: p.x, y: p.y + 50))
                        }
                        HandleValueBubble(store: store, point: p, base: store.handleScreenBase)
                    }
                    if let p = store.patternCenterScreenPoint, store.activeTool?.kind.isCircularPattern == true {
                        PatternCenterDot().position(p)
                    }
                    if store.activeTool?.kind == .rotate, let p = store.rotateBubblePoint {
                        RotateAngleBubble(store: store, point: p)
                    }
                    if store.moveGizmo != nil {
                        MoveGizmoOverlay(store: store, size: geo.size)
                    }
                    if store.measuring, let p = store.measureLabelScreen, let text = store.measurement?.headline {
                        MeasureLabel(store: store, text: text).position(x: p.x, y: p.y - 26)
                    }
                }

                if let spec = calculatorSpec {
                    CalculatorPad(spec: spec) { closeCalculator() }
                        // A pad opened while the last one still fades out must not inherit its expression.
                        .id(spec.id)
                        .transition(.opacity)
                }

                if squeezePalette, store.sketch != nil {
                    // Pencil Pro squeeze: the drawing tools, big, in the middle of the canvas.
                    ToolPalette(store: store) { squeezePalette = false }
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .overlay(alignment: .top) { MessageBanner(store: store, onRetrySave: onRetrySave) }
            .fileImporter(isPresented: $store.importOpen, allowedContentTypes: ImportKind.contentTypes) { result in
                switch result {
                case .success(let url): store.importFile(url)
                case .failure(let error): store.message = "No se pudo abrir el archivo: \(error.localizedDescription)"
                }
            }
            .modifier(FormulaAlert(store: store))
            .sheet(item: $store.textPlacement) { _ in
                TextSheet(store: store)
            }
            .sheet(item: $store.shareItem) { item in
                ShareSheet(urls: item.urls).ignoresSafeArea()
            }
            .sheet(isPresented: $store.showDrawings) { DrawingsSheet(store: store) }
            .background {
                // Its own view: one view can't hold two file pickers.
                Color.clear
                    .fileImporter(isPresented: $store.imageImportOpen, allowedContentTypes: ImportKind.imageTypes) { result in
                        switch result {
                        case .success(let url): store.importFile(url)
                        case .failure(let error): store.message = "No se pudo abrir la imagen: \(error.localizedDescription)"
                        }
                    }
                    .photosPicker(isPresented: $store.photoPickerOpen, selection: $photoItem, matching: .images)
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                photoItem = nil
                Task { await store.importPhoto(item) }
            }
            // An alert: only its buttons close it, so the picture is still there when one runs.
            .alert("¿En qué plano va la imagen?", isPresented: Binding(get: { store.imageAwaitingPlane != nil }, set: { _ in })) {
                Button("En planta (XY): vista desde arriba") { store.placeAwaitingImage(on: "XY") }
                Button("En alzado (XZ): vista de frente") { store.placeAwaitingImage(on: "XZ") }
                Button("De perfil (YZ): vista lateral") { store.placeAwaitingImage(on: "YZ") }
                Button("Cancelar", role: .cancel) { store.cancelAwaitingImage() }
            } message: {
                Text("Para ponerla sobre una cara, toca la cara antes de insertar la imagen; dentro de un boceto va en su plano.")
            }
            .toolbar { toolbar }
            .navigationBarTitleDisplayMode(.inline)
        }
        .environment(\.openCalculator) { store.numberEntry = $0 }
        .accessibilityHidden(store.openDrawing != nil)
        .overlay {
            // The drawing covers the whole editor, toolbar included, until Listo.
            if store.openDrawing != nil {
                DrawingScreen(store: store)
                    .background(Color(uiColor: .systemBackground))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.openDrawing?.id)
        .onAppear { if store.undoManager == nil { store.undoManager = systemUndoManager } }
        .onChange(of: systemUndoManager) { _, new in if let new { store.undoManager = new } }
        .animation(.snappy, value: store.panel)
        .animation(.snappy, value: store.activeTool?.kind)
        .animation(.snappy, value: store.sketch?.token)
        .animation(.snappy, value: squeezePalette)
        .animation(.easeOut(duration: 0.15), value: calculatorSpec?.id)
        .animation(.snappy, value: store.showHistory)
        .onChange(of: store.sketch?.token) { _, token in
            if token == nil { squeezePalette = false }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let onClose {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: onClose) {
                    Label("Proyectos", systemImage: "chevron.left")
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if store.busy { ProgressView() }
            Button { store.importOpen = true } label: { Label("Importar", systemImage: "square.and.arrow.down") }
                .disabled(store.busy)
                .help("Importar STL, 3MF, OBJ, STEP, IGES, glTF, USDZ o SVG")
            ExportMenu(store: store)
            Button { undoManager?.undo() } label: { Label("Deshacer", systemImage: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: .command)
            Button { undoManager?.redo() } label: { Label("Rehacer", systemImage: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            Toggle(isOn: $store.fingerDraws) {
                Label("Dibujar con el dedo", systemImage: "hand.draw")
            }
            .toggleStyle(.button)
            .help("Sin Apple Pencil: un dedo dibuja, dos giran la vista y tres la desplazan")
            if store.sketch != nil || store.tool.isSketchTool {
                Toggle(isOn: $store.snapEnabled) { Label("Ajuste a puntos", systemImage: "scope") }
                    .toggleStyle(.button)
                    .help("Ajustar a extremos, puntos medios, centros, cruces, curvas, horizontal y vertical")
            }
            Toggle(isOn: $store.showHints) { Label("Ayuda", systemImage: "lightbulb") }
                .toggleStyle(.button)
                .help("Mostrar u ocultar la ayuda de abajo")
            Toggle(isOn: $store.showHistory) { Label("Historial", systemImage: "clock.arrow.circlepath") }
                .toggleStyle(.button)
                .help("Historial de operaciones")
        }
    }
}

// MARK: - Left: the icon rail

private extension View {
    /// A single-key shortcut that can be taken off entirely (not just ignored) while a text
    /// entry or calculator owns the keyboard.
    @ViewBuilder func shortcut(_ key: KeyEquivalent, enabled: Bool) -> some View {
        if enabled { keyboardShortcut(key, modifiers: []) } else { self }
    }
}

/// The tools for the mode you are in, as icons: Shapr3D's left bar. Names show on Pencil hover
/// and pointer hover (`help`), and are read by VoiceOver; menus hold the rest.
struct IconRail: View {
    @ObservedObject var store: EngineStore
    @AppStorage("railShowsLabels") private var labels = false

    var body: some View {
        let keys = !store.shortcutsBlocked
        VStack(alignment: .leading, spacing: 4) {
            if store.sketch != nil {
                if !store.sketchSelection.isEmpty, store.sketchOp == nil {
                    SketchSelectionTools(store: store)
                } else {
                    // On a short screen (an 11-inch iPad on its side) the drawing tools scroll.
                    ViewThatFits(in: .vertical) {
                        sketchTools(keys: keys)
                        ScrollView(.vertical, showsIndicators: false) { sketchTools(keys: keys) }
                    }
                }
                // No Listo: every change is already in the sketch. A tap on empty space (or
                // Escape) stops working on it.
                Button("Salir del boceto") { store.finishSketch() }
                    .shortcut(.escape, enabled: keys)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            } else if !store.selection.isEmpty, store.activeTool == nil, store.panel == nil, store.faceTarget == nil {
                SelectionTools(store: store)
            } else {
                IconButton(symbol: "square.and.pencil", title: "Nuevo boceto", selected: store.panel == .newSketch, keyHint: "S") {
                    store.activeTool = nil
                    store.panel = store.panel == .newSketch ? nil : .newSketch
                }
                .shortcut("s", enabled: keys)
                // Drawing tools straight away: the stroke makes its sketch (on the face under
                // it, or on the ground).
                ForEach(Tool.drawing) { tool in
                    IconButton(symbol: tool.symbol, title: tool.title, selected: store.tool == tool,
                               keyHint: Self.hint(Self.key(for: tool))) {
                        store.panel = nil
                        store.activeTool = nil
                        store.selection = []
                        store.tool = store.tool == tool ? .select : tool
                    }
                    .shortcut(Self.key(for: tool), enabled: keys)
                }
                RailDivider()
                ForEach(ToolKind.rail) { kind in
                    IconButton(symbol: kind.symbol, title: kind.title, selected: store.activeTool?.kind == kind,
                               enabled: Self.available(kind, store), keyHint: Self.hint(Self.key(for: kind))) {
                        if store.activeTool?.kind == kind { store.cancelTool() } else { store.open(kind) }
                    }
                    .shortcut(Self.key(for: kind), enabled: keys)
                }
                IconButton(symbol: "ruler", title: "Medir", selected: store.measuring) { store.toggleMeasure() }
                RailDivider()
                // Sketch, Insert, Construct, Transform, Tools, Modes (Constraints only in a sketch).
                ForEach(Catalog.railMenus) { group in
                    RailMenu(group: group, store: store)
                }
            }
            RailDivider()
            RailLabelsToggle(shown: $labels)
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .environment(\.railLabels, labels)
    }

    @ViewBuilder private func sketchTools(keys: Bool) -> some View {
        VStack(spacing: 4) {
            ForEach(Tool.sketchRail) { tool in
                IconButton(symbol: tool.symbol, title: tool.title, selected: store.tool == tool,
                           keyHint: Self.hint(Self.key(for: tool))) { store.tool = tool }
                    .shortcut(Self.key(for: tool), enabled: keys)
            }
            RailDivider()
            RailMenu(group: Catalog.menus[1], store: store) // constraints
            IconFlyout(symbol: "waveform.path.ecg", title: "Análisis del boceto", items: [
                FlyoutItem(symbol: "waveform.path", title: store.showCombs ? "Ocultar peines de curvatura" : "Peines de curvatura",
                           selected: store.showCombs) { store.showCombs.toggle() },
                FlyoutItem(symbol: "circle.dashed", title: store.showLooseEnds ? "Ocultar extremos abiertos" : "Extremos abiertos",
                           selected: store.showLooseEnds) { store.showLooseEnds.toggle() },
            ], selected: store.showCombs || store.showLooseEnds)
        }
    }

    private static func hint(_ key: KeyEquivalent) -> String? {
        key == " " ? nil : String(key.character)
    }

    /// A tool is offered once there is something it could work on.
    private static func available(_ kind: ToolKind, _ store: EngineStore) -> Bool {
        switch kind {
        case .extrude: !store.sketchLayers.isEmpty || !store.meshes.isEmpty
        case .revolve: !store.sketchLayers.isEmpty
        default: !store.meshes.isEmpty
        }
    }

    private static func key(for kind: ToolKind) -> KeyEquivalent {
        switch kind {
        case .extrude: "e"
        case .revolve: "o"
        case .fillet: "f"
        case .chamfer: "h"
        case .shell: "k"
        default: " "
        }
    }

    private static func key(for tool: Tool) -> KeyEquivalent {
        switch tool {
        case .select: "v"
        case .line: "l"
        case .arc: "a"
        case .spline: "s"
        case .rectangle: "r"
        case .circle: "c"
        case .ellipse: "e"
        case .polygon: "g"
        case .slot: "o"
        case .text: "w"
        case .point: "p"
        case .fillet: "f"
        case .chamfer: "h"
        case .project: "j"
        case .bridge: "b"
        case .intersect: "i"
        case .trim: "t"
        case .extend: "x"
        case .split: "d"
        }
    }
}

/// Whether the rail shows each icon's name beside it (remembered), and whether the icon sits
/// inside a flyout (a popover clips anything drawn outside it, so a name shows inline there).
private struct RailLabelsKey: EnvironmentKey { static let defaultValue = false }
private struct InFlyoutKey: EnvironmentKey { static let defaultValue = false }
private struct InPopoverKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Inside a rail menu's popover: names always show, at their own width, so the popover
    /// keeps one size (a name appearing on hover resized it under the pointer, over and over).
    var inPopover: Bool {
        get { self[InPopoverKey.self] }
        set { self[InPopoverKey.self] = newValue }
    }
    var railLabels: Bool {
        get { self[RailLabelsKey.self] }
        set { self[RailLabelsKey.self] = newValue }
    }
    var inFlyout: Bool {
        get { self[InFlyoutKey.self] }
        set { self[InFlyoutKey.self] = newValue }
    }
}

/// A square icon button for the rail, 46 points: big enough for a finger, small enough that
/// the whole rail fits beside the model. With names on, the name sits to the icon's right (the
/// icon keeps its size); with names off, it shows as a tooltip beside the icon after the Pencil
/// or the pointer rests on it for 0.3 s, or after a long press of the finger.
struct IconButton: View {
    let symbol: String
    let title: String
    var selected = false
    var enabled = true
    var tint: Color = .accentColor
    var keyHint: String? = nil
    let action: () -> Void

    @Environment(\.railLabels) private var labels
    @Environment(\.inFlyout) private var inFlyout
    @Environment(\.inPopover) private var inPopover
    @State private var tip = false
    @State private var hoverTask: Task<Void, Never>?
    @State private var pressedForTip = false

    private var color: Color { selected ? tint : (tint == .accentColor ? Color.primary : tint) }

    var body: some View {
        Button {
            // A long press only shows the name: it does not also run the tool.
            if pressedForTip { pressedForTip = false; return }
            tip = false
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 46, height: 46)
                    .background(selected ? tint.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 11))
                    .foregroundStyle(color)
                if inPopover {
                    Text(title)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.trailing, 6)
                } else if labels || (inFlyout && tip) {
                    // A fixed column: a long name shrinks a little, then is cut, never wider.
                    Text(title)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .truncationMode(.tail)
                        // Its own height always: squeezed rows (a scrolling rail) must not shrink it.
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 132, alignment: .leading)
                        .padding(.trailing, 4)
                }
            }
            // The whole row takes the touch, not only the glyph's drawn pixels: a plain button
            // hit-tests only what it draws, so a finger beside a thin icon missed it.
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 11))
        .hoverEffect(.highlight)
        .onHover { inside in
            hoverTask?.cancel()
            // Names already showing (or shown inline in a list, where a name appearing would
            // move the row under the pointer and flicker): no hover tip.
            if inside, !labels, !inFlyout, !inPopover {
                hoverTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    if !Task.isCancelled { withAnimation(.easeOut(duration: 0.12)) { tip = true } }
                }
            } else {
                withAnimation(.easeOut(duration: 0.1)) { tip = false }
            }
        }
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
            guard !labels, !inPopover else { return }
            pressedForTip = true
            if inFlyout { tip = true } else { withAnimation(.easeOut(duration: 0.12)) { tip = true } }
            hoverTask?.cancel()
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { tip = false }
                pressedForTip = false
            }
        })
        .overlay(alignment: .leading) {
            if tip, !labels, !inFlyout, !inPopover {
                RailTooltip(title: title, keyHint: keyHint)
                    .offset(x: 60)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .zIndex(tip ? 1 : 0)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .accessibilityLabel(title)
    }
}

/// The name beside a rail icon, with its key if it has one.
struct RailTooltip: View {
    let title: String
    var keyHint: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.footnote.weight(.semibold))
            if let keyHint {
                Text(keyHint.uppercased())
                    .font(.caption2.monospaced().weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

/// The rail's last button: shows or hides the names beside the icons.
struct RailLabelsToggle: View {
    @Binding var shown: Bool

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { shown.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: shown ? "chevron.left.2" : "chevron.right.2")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 46, height: 30)
                if shown {
                    Text("Ocultar nombres").font(.caption).frame(width: 132, alignment: .leading)
                }
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(shown ? "Ocultar nombres de las herramientas" : "Mostrar nombres de las herramientas")
    }
}

/// One of the menus, as a rail icon: its entries open beside it, to the right, as icons.
struct RailMenu: View {
    let group: MenuGroup
    @ObservedObject var store: EngineStore

    var body: some View {
        IconFlyout(symbol: group.symbol, title: group.title,
                   items: group.entries.map { entry in
                       FlyoutItem(symbol: entry.symbol, title: entry.ready ? entry.title : "\(entry.title) · próximamente",
                                  enabled: entry.ready, destructive: entry.symbol == "trash") { entry.run(store) }
                   })
    }
}

/// One icon of a flyout.
struct FlyoutItem: Identifiable {
    let symbol: String
    let title: String
    var enabled = true
    var destructive = false
    var selected = false
    let action: @MainActor () -> Void
    var id: String { title + symbol }
}

/// A rail icon whose choices open to its right, as a column of icons (names on hover and for
/// VoiceOver), and close once one is picked.
struct IconFlyout: View {
    let symbol: String
    let title: String
    let items: [FlyoutItem]
    var selected = false
    @State private var open = false

    var body: some View {
        IconButton(symbol: symbol, title: title, selected: selected || open) { open.toggle() }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrowtriangle.right.fill")
                    .font(.system(size: 5)).foregroundStyle(.secondary).padding(4)
                    .allowsHitTesting(false)
            }
            .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { item in
                        IconButton(symbol: item.symbol, title: item.title, selected: item.selected,
                                   tint: item.destructive ? .red : .accentColor) {
                            open = false
                            item.action()
                        }
                        .opacity(item.enabled ? 1 : 0.4)
                    }
                }
                .padding(6)
                .environment(\.inFlyout, true)
                .environment(\.inPopover, true)
                .environment(\.railLabels, false)
                .transaction { $0.animation = nil }
                .presentationCompactAdaptation(.popover)
            }
    }
}

struct RailDivider: View {
    var body: some View { Divider().frame(width: 30).padding(.vertical, 2) }
}

struct ModeHeader: View {
    let title: String
    let subtitle: String?
    let color: Color

    var body: some View {
        VStack(spacing: 1) {
            Text(title.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(color)
            if let subtitle { Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(.bottom, 4)
    }
}

/// A tool: icon with its name under it, 76 × 64 points.
struct ToolButton: View {
    let symbol: String
    let title: String
    var selected = false
    var enabled = true
    var tint: Color = .accentColor
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 22, weight: .medium))
                Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: 76, height: 64)
            .background(selected ? tint.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(selected ? tint : (tint == .accentColor ? .primary : tint))
        }
        .buttonStyle(.plain)
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 14))
        .hoverEffect(.highlight) // Pencil hover and the trackpad pointer light it up
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}

/// Pencil Pro squeeze palette.
struct ToolPalette: View {
    @ObservedObject var store: EngineStore
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Tool.drawing) { tool in
                ToolButton(symbol: tool.symbol, title: tool.title, selected: store.tool == tool) {
                    store.tool = tool
                    dismiss()
                }
            }
        }
        .padding(12)
        .background(.thickMaterial, in: Capsule())
        .shadow(radius: 12)
    }
}

// MARK: - Top: what to do next

/// One line saying what the next step is, worked out from where the design is.
struct CoachCard: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        let (icon, text) = step
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.tint).font(.footnote)
            Text(text).font(.footnote).lineLimit(2)
            Button { store.showHints = false } label: { Image(systemName: "xmark").font(.caption2) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .accessibilityLabel("Ocultar ayuda")
        }
        .padding(.leading, 12)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .frame(maxWidth: 560)
        .animation(.snappy, value: text)
    }

    private var step: (String, String) {
        if let _ = store.sketch {
            switch store.tool {
            case .select:
                return ("cursorarrow", store.sketchSelection.isEmpty
                        ? "Toca líneas para seleccionarlas, o arrastra el Pencil para seleccionar por área."
                        : "Arrastra lo seleccionado para moverlo, o usa el menú de al lado.")
            case .trim: return ("scissors", "Toca el tramo de línea que sobra: se corta hasta donde cruza con otra.")
            case .extend: return ("arrow.up.right", "Toca cerca del extremo de una línea: se alarga hasta la siguiente.")
            case .split: return ("line.diagonal.arrow", "Toca una línea donde cruza con otra para partirla en dos.")
            case .arc where store.arcMode == .tangent:
                return ("rainbow", store.clickCount == 0
                        ? "Empieza en el extremo de una línea o de un arco y arrastra (o toca) hasta donde acaba el arco."
                        : "Toca donde acaba el arco: sale tangente a la curva.")
            case .arc:
                return ("rainbow", ["Arrastra (o toca dos veces) del inicio al final del arco.",
                                    "Toca el final del arco.",
                                    "Toca (o arrastra) un tercer punto para darle la curva."][min(store.clickCount, 2)])
            case .spline:
                return ("scribble", store.clickCount < 2
                        ? "Toca o traza los puntos de la curva (\(store.splineMode.title.lowercased()))."
                        : "Sigue añadiendo puntos. Toca el último otra vez para terminar, o el primero para cerrarla.")
            case .ellipse:
                return ("oval", ["Arrastra del centro hasta el extremo del eje mayor.",
                                 "Toca el extremo del eje mayor.",
                                 "Toca (o arrastra) para fijar el ancho de la elipse."][min(store.clickCount, 2)])
            case .polygon:
                return ("hexagon", store.clickCount == 0
                        ? "Arrastra del centro hacia una esquina: \(store.polygonSides) lados (cámbialo abajo)."
                        : "Toca donde va una esquina del polígono.")
            case .slot:
                return ("capsule", ["Arrastra del centro de un extremo al del otro.",
                                    "Toca el centro del otro extremo.",
                                    "Toca (o arrastra) para fijar el ancho de la ranura."][min(store.clickCount, 2)])
            case .text: return ("textformat", "Toca donde empieza el texto (su línea base).")
            case .fillet, .chamfer:
                let symbol = store.tool.symbol
                return (symbol, store.cornerPicks.isEmpty
                        ? "Toca una o más esquinas (los cuadraditos grises) para \(store.tool == .fillet ? "redondearlas" : "cortarlas")."
                        : "Arrastra la flecha o toca para escribir el valor. Aplicar (o un toque fuera) lo deja hecho.")
            case .project:
                return ("square.on.square.dashed", "Toca una arista o una cara del modelo: entra en el boceto unida a él.")
            case .bridge:
                return (store.tool.symbol, store.bridgeStart == nil
                        ? "Toca el extremo de una curva (los cuadraditos grises)."
                        : "Toca el extremo de otra curva: se unen con una curva \(store.bridgeContinuity == .g1 ? "tangente" : "con la misma curvatura").")
            case .intersect:
                return (store.tool.symbol, "Toca un cuerpo: entra en el boceto la sección que le hace el plano del boceto.")
            case .point: return ("smallcircle.filled.circle", "Toca donde va el punto: se ajusta a extremos, centros y curvas.")
            default: break
            }
            switch (store.activeCurveCount, store.activeProfiles) {
            case (0, _):
                switch store.tool {
                case .rectangle: return ("rectangle", "Arrastra con el Pencil de una esquina a la otra.")
                case .circle: return ("circle", "Arrastra con el Pencil del centro hacia el borde.")
                default: return ("line.diagonal", "Traza segmentos con el Pencil; toca el primer punto para cerrar la figura.")
                }
            case (_, 0):
                return ("exclamationmark.circle", "La figura no está cerrada todavía: cierra el contorno para poder extruirlo.")
            case (_, let n):
                return ("checkmark.circle", "\(n == 1 ? "1 contorno cerrado" : "\(n) contornos cerrados"). Sigue dibujando, o toca una zona para extruirla.")
            }
        }
        if store.tool.isSketchTool {
            return (store.tool.symbol, "Dibuja sobre la cuadrícula o sobre una cara: el boceto se crea solo.")
        }
        if let tool = store.activeTool {
            if let problem = store.toolProblem { return (tool.kind.symbol, problem) }
            switch tool.kind {
            case .extrude: return (tool.kind.symbol, "Arrastra la flecha naranja, o tócala (o su valor) para escribir la distancia.")
            case .revolve: return (tool.kind.symbol, "Elige el eje y el ángulo; la vista previa se actualiza sola.")
            case .patternLinear: return (tool.kind.symbol, "Elige la dirección, la distancia y la cantidad; arrastra la flecha naranja.")
            case .patternCircular: return (tool.kind.symbol, "Elige cantidad, ángulo y centro de giro.")
            case .sketchPatternLinear, .sketchPatternCircular:
                return (tool.kind.symbol, "Elige cantidad, distancia o ángulo, y pulsa Aceptar para crear el patrón.")
            case .fillet, .chamfer: return (tool.kind.symbol, "Toca aristas (o arrastra el Pencil sobre un área) y ajusta el valor.")
            case .shell: return (tool.kind.symbol, "Toca las caras que quieres abrir y ajusta el espesor.")
            case .offsetFace: return (tool.kind.symbol, "Toca las caras y arrastra la flecha, o escribe la distancia.")
            case .union, .subtract, .intersect:
                return (tool.kind.symbol, "Toca el cuerpo que se queda y luego los otros; mira el resultado en naranja.")
            default: return (tool.kind.symbol, "Ajusta los valores en el panel; el resultado se ve en naranja antes de aceptar.")
            }
        }
        if store.measuring {
            return ("ruler", store.measurePicks.count == 1
                    ? "Toca otro elemento para medir la distancia, el ángulo o centro a centro. Las esquinas se imantan."
                    : "Medir: toca una arista, una cara o una esquina (se imanta). La etiqueta naranja copia su valor.")
        }
        if store.sectionEditing, store.section != nil {
            return ("square.split.diagonal", "Vista de sección: la flecha azul desplaza el corte, las curvas lo inclinan y el punto blanco, arrastrado a una esquina, lo hace pasar por ella.")
        }
        if store.panel == .newSketch { return ("square.and.pencil", "Elige dónde dibujar: un plano, o una cara que hayas tocado.") }
        if store.selectionIsExtrudable {
            return ("arrow.up", "Arrastra la flecha naranja para extruir, o tócala para escribir la distancia. Revolución: en la barra izquierda.")
        }
        if store.meshes.isEmpty && store.sketchLayers.isEmpty {
            return ("1.circle", "Elige línea, rectángulo o círculo y dibuja: el boceto se crea solo, en la cuadrícula o en la cara que toques.")
        }
        if store.meshes.isEmpty {
            return ("2.circle", "Toca dentro de una figura para extruirla, o una línea del boceto para editarla.")
        }
        return ("hand.tap", "Toca caras o aristas, o una línea de un boceto para editarlo: en la barra izquierda aparece lo que puedes hacer. Pencil arrastrado: selección por área.")
    }
}

struct MessageBanner: View {
    @ObservedObject var store: EngineStore
    var onRetrySave: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            if let problem = store.saveProblem {
                // Stays until a save works: what is drawn now is not in the file.
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive.badge.xmark").foregroundStyle(.red)
                    Text("Los cambios no se están guardando: \(problem)").font(.callout)
                        .frame(maxWidth: 420, alignment: .leading)
                    if let onRetrySave { Button("Reintentar", action: onRetrySave).buttonStyle(.bordered) }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
            if let isolated = store.isolatedBodies {
                // Aislar in effect: the way back is always in sight.
                Button { store.exitIsolation() } label: {
                    Label(isolated.count == 1 ? "Aislado: «\(isolated[0])» · Salir del aislamiento"
                                              : "Aislados: \(isolated.count) cuerpos · Salir del aislamiento",
                          systemImage: "scope")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 14).frame(minHeight: 40)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 64)
                .accessibilityLabel("Salir del aislamiento")
            }
            if let cut = store.section, !store.sectionEditing {
                // A cut in effect: what it is, back to its card, or off.
                HStack(spacing: 4) {
                    Button { store.toggleSection() } label: {
                        Label("Vista de sección: \(cut.name)", systemImage: "square.split.diagonal")
                            .font(.callout.weight(.semibold))
                            .padding(.leading, 14).padding(.trailing, 6).frame(minHeight: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Editar la vista de sección")
                    Button { store.endSection() } label: {
                        Image(systemName: "xmark").font(.callout.weight(.bold)).frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Quitar la vista de sección")
                }
                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                .background(.regularMaterial, in: Capsule())
                .padding(.top, store.isolatedBodies == nil ? 64 : 0)
            }
            banner
        }
    }

    @ViewBuilder private var banner: some View {
        if let message = store.message {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).font(.callout).frame(maxWidth: 520, alignment: .leading)
                Button { store.message = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).frame(width: 44, height: 44)
            }
            .padding(.leading, 14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.top, store.isolatedBodies == nil && (store.section == nil || store.sectionEditing) ? 64 : 0)
            .transition(.move(edge: .top).combined(with: .opacity))
            .task(id: message) {
                try? await Task.sleep(for: .seconds(8))
                if store.message == message { store.message = nil }
            }
        }
    }
}

// MARK: - Shapr3D's menus

/// One entry of a menu or of the context menu. `ready` entries run; the others are there so
/// the interface is complete, and say so when tapped.
struct MenuEntry: Identifiable {
    let title: String
    let symbol: String
    var ready = false
    var run: @MainActor (EngineStore) -> Void = { _ in }
    var id: String { title }

    static func soon(_ title: String, _ symbol: String) -> MenuEntry {
        MenuEntry(title: title, symbol: symbol, ready: false) { $0.comingSoon(title) }
    }

    /// A sketch constraint: applies at once with the picked curves, or waits for the next taps.
    static func constraint(_ kind: SketchConstraintKind, title: String? = nil) -> MenuEntry {
        MenuEntry(title: title ?? kind.title, symbol: "ruler", ready: true) { $0.chooseConstraint(kind) }
    }

    static func tool(_ kind: ToolKind, title: String? = nil) -> MenuEntry {
        MenuEntry(title: title ?? kind.title, symbol: kind.symbol, ready: true) { $0.open(kind) }
    }

    /// Medir, from a menu: what is picked is measured at once.
    static var measure: MenuEntry {
        MenuEntry(title: "Medir", symbol: "ruler", ready: true) { $0.toggleMeasure() }
    }

    /// A curve operation of the sketch (Desfase, Simetría) on the curves picked in it.
    static func sketchOp(_ kind: SketchOp.Kind, title: String? = nil) -> MenuEntry {
        MenuEntry(title: title ?? kind.title, symbol: kind.symbol, ready: true) { store in
            if let id = store.sketch?.id {
                store.startSketchOp(kind, sketch: id, curves: store.sketchSelection.isEmpty ? nil : store.sketchSelection)
            } else if let id = store.selection.compactMap(\.sketchID).first {
                store.startSketchOp(kind, sketch: id, curves: nil)
            } else {
                store.message = "\(kind.title): toca un boceto (o edítalo y elige sus curvas) y vuelve a elegirlo."
            }
        }
    }

    /// A drawing tool: inside a sketch it switches to it; outside, it asks where to sketch first.
    static func draw(_ tool: Tool) -> MenuEntry {
        MenuEntry(title: tool.title, symbol: tool.symbol, ready: true) { store in
            // No sketch needed first: the stroke makes one where it is drawn. Whatever was
            // open or picked for a feature goes, so the next touch draws and nothing else.
            store.panel = nil
            store.cancelTool()
            store.pendingConstraint = nil
            if store.sketch == nil { store.selection = [] }
            store.tool = tool
        }
    }
}

struct MenuGroup: Identifiable {
    let title: String
    let symbol: String
    let entries: [MenuEntry]
    var id: String { title }
}

/// The menus, in Shapr3D's order (Sketch, Constraints, Insert, Construct, Transform, Tools,
/// Modes), with SolidCraft's implementations where the iPad app has them. On the main actor,
/// like the store it reads and the views that ask it.
@MainActor
enum Catalog {
    static let menus: [MenuGroup] = [
        MenuGroup(title: "Más de boceto", symbol: "pencil.and.scribble", entries: [
            MenuEntry(title: "Nuevo boceto", symbol: "plus.square", ready: true) { $0.panel = .newSketch },
            .draw(.line), .draw(.arc), .draw(.spline),
            .draw(.rectangle), .draw(.circle), .draw(.ellipse), .draw(.polygon),
            .draw(.slot), .draw(.text), .draw(.point),
            .sketchOp(.offset), .draw(.project),
            .tool(.sketchPatternLinear, title: "Patrón lineal"),
            .tool(.sketchPatternCircular, title: "Patrón circular"),
            .draw(.trim), .draw(.split), .draw(.fillet), .draw(.chamfer),
            .sketchOp(.mirror, title: "Simetría de boceto"),
        ]),
        MenuGroup(title: "Restricciones", symbol: "ruler", entries: [
            .constraint(.length, title: "Cota"), .constraint(.coincident),
            .constraint(.horizontal), .constraint(.vertical),
            .constraint(.parallel), .constraint(.perpendicular), .constraint(.tangent),
            .constraint(.equal), .constraint(.concentric), .constraint(.collinear),
            .constraint(.midpoint), .constraint(.symmetric), .constraint(.fixed),
        ]),
        MenuGroup(title: "Insertar", symbol: "plus.square.on.square", entries: [
            MenuEntry(title: "Importar archivo (STL, 3MF, STEP, SVG, DXF…)", symbol: "square.and.arrow.down", ready: true) { $0.importOpen = true },
            MenuEntry(title: "Imagen de referencia desde Fotos", symbol: "photo", ready: true) { $0.photoPickerOpen = true },
            MenuEntry(title: "Imagen de referencia desde Archivos", symbol: "photo.on.rectangle", ready: true) { $0.imageImportOpen = true },
            MenuEntry(title: "Ajustar imágenes de referencia", symbol: "slider.horizontal.3", ready: true) { $0.openCanvasPanel() },
            .tool(.box), .tool(.cylinder), .tool(.sphere), .tool(.cone), .tool(.torus),
            MenuEntry(title: "Variables y expresiones", symbol: "function", ready: true) {
                $0.showHistory = false
                $0.closeFeatureEdit()
                $0.showVariables = true
            },
            .soon("Proyecto", "folder"),
        ]),
        MenuGroup(title: "Construir", symbol: "square.3.layers.3d", entries: [
            .tool(.constructPlane), .tool(.constructAxis), .tool(.constructPoint),
        ]),
        MenuGroup(title: "Transformar", symbol: "move.3d", entries: [
            .tool(.move), .tool(.rotate), .tool(.scale), .tool(.mirror),
            .tool(.patternLinear, title: "Patrón lineal"), .tool(.patternCircular, title: "Patrón circular"),
            .tool(.align),
        ]),
        MenuGroup(title: "Herramientas", symbol: "hammer", entries: [
            .tool(.extrude), .tool(.revolve), .tool(.sweep),
            .tool(.loft), .tool(.fillet), .tool(.chamfer), .tool(.shell),
            .tool(.offsetFace), .tool(.union), .tool(.subtract), .tool(.intersect),
            .tool(.splitBody), .tool(.splitFace), .tool(.replaceFace), .tool(.edgeOffset),
            .tool(.draft), .tool(.hole), .tool(.thread),
        ]),
        MenuGroup(title: "Modos", symbol: "eye.circle", entries: [
            MenuEntry(title: "Aislar", symbol: "scope", ready: true) { $0.isolate() },
            MenuEntry(title: "Salir del aislamiento", symbol: "scope", ready: true) { $0.exitIsolation() },
            MenuEntry(title: "Vista de sección", symbol: "square.split.diagonal", ready: true) { $0.toggleSection() }, .measure,
            MenuEntry(title: "Planos 2D", symbol: "doc.richtext", ready: true) { store in
                store.loadDrawings()
                store.showDrawings = true
            },
            MenuEntry(title: "Mostrar ocultos", symbol: "eye", ready: true) { $0.showHidden() },
        ]),
    ]

    /// The menus of the model's left bar: without Constraints (a sketch's), and without what
    /// the bar already shows as its own icon (Nuevo boceto, Línea, Rectángulo, Círculo, Extruir,
    /// Revolución, Redondear, Chaflán, Vaciar), so no tool is there twice.
    static var railMenus: [MenuGroup] {
        // By menu: the sketch's Chaflán is not the solid's.
        let sketchOnRail = Set(["Nuevo boceto"] + Tool.drawing.map(\.title))
        let solidOnRail = Set(ToolKind.rail.map(\.title))
        return menus.filter { $0.title != "Restricciones" }.map { group in
            let skip = group.title == "Herramientas" ? solidOnRail : (group.title == menus[0].title ? sketchOnRail : [])
            return MenuGroup(title: group.title, symbol: group.symbol, entries: group.entries.filter { !skip.contains($0.title) })
        }
    }

    /// What can be done with the selection, Shapr3D-style. Extrude and Revolve are not here:
    /// they are in the left bar, and an extrudable pick shows the arrow at once.
    static func context(for selection: [Selection], store: EngineStore) -> [MenuEntry] {
        guard let first = selection.first else { return [] }
        let delete = MenuEntry(title: "Eliminar", symbol: "trash", ready: true) { $0.deleteSelection() }
        let hide = MenuEntry(title: "Ocultar", symbol: "eye.slash", ready: true) { $0.hideSelection() }
        let selectBody = MenuEntry(title: "Seleccionar cuerpo", symbol: "cube", ready: true) { $0.selectBody() }
        let bodyTools: [MenuEntry] = [.tool(.move), .tool(.rotate), .tool(.scale), .tool(.mirror)]
        switch first {
        case .sketch(let id, _):
            var out: [MenuEntry] = []
            if let layer = store.sketchLayers.first(where: { $0.id == id }) {
                out.append(MenuEntry(title: "Editar boceto", symbol: "pencil", ready: true) { $0.edit(layer) })
            }
            let shown = store.sketchLayers.first { $0.id == id }?.visible ?? true
            let name = store.sketchLayers.first { $0.id == id }?.name ?? "Boceto"
            out += [MenuEntry(title: "Proyectar sobre cara", symbol: "arrow.down.to.line", ready: true) {
                        $0.pickFace(for: .project, sketch: id, name: name)
                    },
                    MenuEntry(title: "Relieve o grabado en cara", symbol: "square.stack.3d.up", ready: true) {
                        $0.pickFace(for: .emboss, sketch: id, name: name)
                    }]
            out.append(.tool(.rotate, title: "Girar boceto en 3D"))
            out.append(.tool(.scale, title: "Escalar boceto"))
            out += [MenuEntry(title: "Mover boceto", symbol: "move.3d", ready: true) { store in
                        store.moveCopy = false
                        store.message = "Arrastra una flecha para mover «\(name)» o una flecha curva para girarlo; toca la cifra para escribirla."
                    },
                    MenuEntry(title: "Copiar boceto", symbol: "doc.on.doc", ready: true) { store in
                        store.moveCopy = true
                        store.message = "«Copia» activada: arrastra una flecha y se crea una copia de «\(name)» donde la sueltes."
                    },
                    MenuEntry(title: "Simetría de boceto", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", ready: true) {
                        $0.startSketchOp(.mirror, sketch: id, curves: nil)
                    },
                    .tool(.sweep), .tool(.loft),
                    MenuEntry(title: "Exportar a DXF", symbol: "square.and.arrow.up", ready: true) {
                        $0.exportSketch(id, name: name, format: "dxf")
                    },
                    MenuEntry(title: "Exportar a SVG", symbol: "square.and.arrow.up", ready: true) {
                        $0.exportSketch(id, name: name, format: "svg")
                    },
                    shown ? hide : MenuEntry(title: "Mostrar", symbol: "eye", ready: true) { $0.showSketch(id) },
                    delete]
            return out
        case .profile(let id, let name, _, let profileCurves):
            return [MenuEntry(title: "Seleccionar boceto entero", symbol: "pencil.and.outline", ready: true) { $0.selection = [.sketch(id: id, name: name)] },
                    MenuEntry(title: "Desfase", symbol: "square.on.square.dashed", ready: true) {
                        $0.startSketchOp(.offset, sketch: id, curves: profileCurves)
                    },
                    .tool(.sweep), .tool(.loft),
                    MenuEntry(title: "Ocultar boceto", symbol: "eye.slash", ready: true) { $0.hideSelection() },
                    MenuEntry(title: "Eliminar boceto", symbol: "trash", ready: true) { $0.deleteSelection() }]
        case .face:
            return [MenuEntry(title: "Boceto aquí", symbol: "square.and.pencil", ready: true) { $0.startSketchOnSelectedFace() },
                    .tool(.offsetFace), .tool(.shell),
                    MenuEntry(title: "Eliminar cara", symbol: "trash", ready: true) { $0.deleteSelection() },
                    .tool(.splitFace), .tool(.draft), .tool(.hole), .tool(.thread), .tool(.align),
                    .tool(.replaceFace), .tool(.edgeOffset), .tool(.splitBody),
                    selectBody, .tool(.move, title: "Mover cuerpo"), .tool(.rotate, title: "Girar cuerpo en 3D"),
                    .tool(.scale, title: "Escalar cuerpo"),
                    .measure,
                    MenuEntry(title: "Vista de sección", symbol: "square.split.diagonal", ready: true) { $0.toggleSection() }]
        case .edge:
            return [.tool(.fillet), .tool(.chamfer), .tool(.edgeOffset), selectBody, .tool(.move, title: "Mover cuerpo"),
                    .tool(.rotate, title: "Girar cuerpo en 3D"), .tool(.scale, title: "Escalar cuerpo"),
                    .soon("Barrido (trayecto)", "point.topleft.down.to.point.bottomright.curvepath"), .measure]
        case .body(let name):
            var out = bodyTools
            if store.meshBodies.contains(name) {
                out.insert(MenuEntry(title: "Convertir en sólido", symbol: "cube.fill", ready: true) { $0.convertMeshToSolid() }, at: 0)
            }
            if store.selectedBodies.count >= 2 {
                out += [.tool(.union), .tool(.subtract), .tool(.intersect)]
            } else {
                out.append(MenuEntry(title: "Combinar… (toca otro cuerpo)", symbol: "square.on.square", ready: true) {
                    $0.message = "Toca otro cuerpo para añadirlo a la selección; luego elige Unión, Restar o Intersecar."
                })
            }
            out += [.tool(.splitBody),
                    MenuEntry(title: "Aislar", symbol: "scope", ready: true) { $0.isolate() },
                    .soon("Apariencia", "paintpalette"),
                    MenuEntry(title: "Renombrar", symbol: "character.cursor.ibeam", ready: store.selectedBodies.count == 1) { store in
                        guard let body = store.selectedBodies.first else { return }
                        store.formulaEntry = .init(title: "Renombrar cuerpo", message: "El nuevo nombre de «\(body)».",
                                                   name: nil, initial: body) { _, text, _ in store.renameBody(body, to: text) }
                    },
                    hide, delete]
            return out
        case .feature(let id, _):
            guard let item = store.timeline.first(where: { $0.id == id }) else { return [] }
            return [MenuEntry(title: "Editar", symbol: "slider.horizontal.3", ready: store.canEdit(item)) { $0.beginEdit(item) },
                    MenuEntry(title: item.suppressed ? "Activar" : "Suprimir", symbol: item.suppressed ? "eye" : "eye.slash",
                              ready: true) { $0.setSuppressed(item, !item.suppressed) },
                    delete]
        }
    }
}

/// The top bar's menus.
struct MainMenus: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        ForEach(Catalog.menus) { group in
            Menu {
                ForEach(group.entries) { entry in
                    Button { entry.run(store) } label: {
                        Label(entry.ready ? entry.title : "\(entry.title) · próximamente", systemImage: entry.symbol)
                    }
                }
            } label: {
                Label(group.title, systemImage: group.symbol).labelStyle(.titleAndIcon)
            }
        }
    }
}

/// The open tool's value as a field beside its arrow: it follows the drag, and a tap opens the
/// calculator.
struct HandleValueBubble: View {
    @ObservedObject var store: EngineStore
    let point: CGPoint
    var base: CGPoint?

    var body: some View {
        if let value = store.activeTool?.draggedValue {
            let kind = store.activeTool?.kind
            let prefix: String? = switch kind {
            case .fillet?: "Redondeo"
            case .chamfer?: "Chaflán"
            case .extrude?: "Distancia"
            case .scale?: "Factor"
            case .patternLinear?, .sketchPatternLinear?:
                store.activeTool?.patternDistanceMode == .total ? "Total" : "Separación"
            case .box?, .cylinder?, .cone?: "Altura"
            case .sphere?: "Radio"
            case .constructPlane?: "Desfase"
            default: nil
            }
            let shown = kind == .fillet || kind == .chamfer ? abs(value) : value
            Button { store.valueEntryOpen = true } label: {
                ValueField(label: prefix, value: shown, unit: kind == .scale ? "×" : "mm", tint: .orange)
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .position(placement)
        }
    }

    /// Beside the arrow's middle, on its right-hand side, clear of the angle arc over the tip.
    private var placement: CGPoint {
        guard let base, hypot(point.x - base.x, point.y - base.y) > 8 else { return CGPoint(x: point.x + 70, y: point.y - 10) }
        let len = hypot(point.x - base.x, point.y - base.y)
        let d = CGPoint(x: (point.x - base.x) / len, y: (point.y - base.y) / len)
        var side = CGPoint(x: -d.y, y: d.x)
        if side.x < 0 { side = CGPoint(x: -side.x, y: -side.y) }
        let mid = CGPoint(x: (point.x + base.x) / 2, y: (point.y + base.y) / 2)
        return CGPoint(x: mid.x + side.x * 78, y: mid.y + side.y * 40)
    }
}

/// A value shown like a text field: white, outlined in the tool's colour, with its unit.
struct ValueField: View {
    let label: String?
    let value: Double
    let unit: String
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            if let label { Text(label).font(.caption.weight(.semibold)).foregroundStyle(tint) }
            Text(value.formatted(.number.precision(.fractionLength(0...2))))
                .font(.body.monospacedDigit().weight(.semibold))
                .foregroundStyle(.primary)
            Text(unit).font(.caption).foregroundStyle(.secondary)
            Image(systemName: "plus.forwardslash.minus").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(tint, lineWidth: 2))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        .fixedSize()
    }
}

/// Over the extrude arrow's tip: a curved line with an arrowhead at each end. Dragging along it
/// tilts the walls (draft angle); its field shows the angle and opens the calculator.
struct TaperArcHandle: View {
    @ObservedObject var store: EngineStore
    let tip: CGPoint
    let base: CGPoint
    @State private var startTaper: Double?
    @State private var dragging = false

    private static let radius: CGFloat = 34
    private static let span = 38.0   // degrees each side of the arrow's direction

    /// The arrow's direction on screen, as an angle (up if it points at the viewer).
    private var heading: Double {
        let dx = tip.x - base.x, dy = tip.y - base.y
        return hypot(dx, dy) < 6 ? -Double.pi / 2 : atan2(Double(dy), Double(dx))
    }

    /// The arc's centre: a little behind the tip, so the arc sits just over the head.
    private var centre: CGPoint {
        let h = heading
        return CGPoint(x: tip.x - cos(h) * 6, y: tip.y - sin(h) * 6)
    }

    private func point(at angle: Double, radius r: CGFloat = radius) -> CGPoint {
        CGPoint(x: centre.x + cos(angle) * r, y: centre.y + sin(angle) * r)
    }

    var body: some View {
        let h = heading, span = Self.span * .pi / 180
        let taper = store.activeTool?.taper ?? 0
        let colour = Color(red: 0.98, green: 0.45, blue: 0.05)
        ZStack {
            arcPath(h: h, span: span).stroke(Color.black.opacity(0.55), style: StrokeStyle(lineWidth: dragging ? 8.5 : 7, lineCap: .round))
            arcPath(h: h, span: span).stroke(colour, style: StrokeStyle(lineWidth: dragging ? 5 : 4, lineCap: .round))
            ForEach([-1.0, 1.0], id: \.self) { side in
                head(at: h + side * span, side: side).fill(colour)
                head(at: h + side * span, side: side).stroke(Color.black.opacity(0.55), lineWidth: 1.2)
            }
            // The wide band a finger grabs.
            arcPath(h: h, span: span + 0.15)
                .stroke(Color.white.opacity(0.001), style: StrokeStyle(lineWidth: 38, lineCap: .round))
                .contentShape(arcPath(h: h, span: span + 0.15).strokedPath(StrokeStyle(lineWidth: 38, lineCap: .round)))
                .gesture(drag)

            Button { store.taperEntryOpen = true } label: {
                ValueField(label: "Ángulo", value: taper, unit: "°", tint: colour)
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .position(point(at: h, radius: Self.radius + 32))
        }
    }

    private func arcPath(h: Double, span: Double) -> Path {
        Path { p in
            p.addArc(center: centre, radius: Self.radius, startAngle: .radians(h - span), endAngle: .radians(h + span), clockwise: false)
        }
    }

    /// An arrowhead at the arc's end, pointing along it, away from the middle.
    private func head(at angle: Double, side: Double) -> Path {
        let tipPt = point(at: angle + side * 0.22)
        let tangent = CGPoint(x: -sin(angle) * side, y: cos(angle) * side)
        let normal = CGPoint(x: cos(angle), y: sin(angle))
        let back = CGPoint(x: tipPt.x - tangent.x * 11, y: tipPt.y - tangent.y * 11)
        return Path { p in
            p.move(to: tipPt)
            p.addLine(to: CGPoint(x: back.x + normal.x * 6.5, y: back.y + normal.y * 6.5))
            p.addLine(to: CGPoint(x: back.x - normal.x * 6.5, y: back.y - normal.y * 6.5))
            p.closeSubpath()
        }
    }

    /// Along the arc: half a degree of draft per degree turned about the tip, in 0.5° steps.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .local)
            .onChanged { g in
                if startTaper == nil { startTaper = store.activeTool?.taper ?? 0; dragging = true }
                let a0 = atan2(Double(g.startLocation.y - centre.y), Double(g.startLocation.x - centre.x))
                let a1 = atan2(Double(g.location.y - centre.y), Double(g.location.x - centre.x))
                var d = (a1 - a0) * 180 / .pi
                if d > 180 { d -= 360 } else if d < -180 { d += 360 }
                let v = ((startTaper ?? 0) + d * 0.5) * 2
                store.activeTool?.taper = min(max(v.rounded() / 2, -60), 60)
            }
            .onEnded { _ in startTaper = nil; dragging = false }
    }
}

/// Extruir's only card: Nuevo cuerpo/Añadir/Cortar, the direction, what is wrong, Cancelar and Aceptar.
struct ExtrudeBar: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        let tool = store.activeTool
        let facesPicked = store.selection.contains(where: \.isFace)
        VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: ToolKind.extrude.symbol).foregroundStyle(.tint)
                Picker("Operación", selection: Binding(get: { store.activeTool?.cut ?? false }, set: { store.activeTool?.cut = $0 })) {
                    Text(facesPicked ? "Añadir" : "Nuevo cuerpo").tag(false)
                    Text("Cortar").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 190)
                Menu {
                    Picker("Dirección", selection: direction) {
                        Label("Normal", systemImage: "arrow.up").tag(0)
                        Label("Invertida", systemImage: "arrow.down").tag(1)
                        Label("Simétrica", systemImage: "arrow.up.and.down").tag(2)
                    }
                    if !facesPicked {
                        Toggle("Dejar el boceto visible", isOn: $store.keepSketchesVisible)
                    }
                    if (tool?.taper ?? 0) != 0 {
                        Button("Quitar la inclinación", systemImage: "arrow.counterclockwise") { store.activeTool?.taper = 0 }
                    }
                } label: {
                    Image(systemName: direction.wrappedValue == 2 ? "arrow.up.and.down" : direction.wrappedValue == 1 ? "arrow.down" : "arrow.up")
                        .frame(width: 30, height: 30)
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                if store.busy { ProgressView().controlSize(.small) }
                Button(role: .cancel) { store.cancelTool() } label: {
                    Image(systemName: "xmark").frame(width: 30, height: 30)
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.escape, modifiers: [])
                Button { store.commitTool() } label: {
                    Label("Aceptar", systemImage: "checkmark").fontWeight(.semibold).frame(height: 30)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(store.toolProblem != nil && store.previewMeshes == nil)
            }
            if let problem = store.toolProblem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.orange)
                    .frame(maxWidth: 400, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
    }

    private var direction: Binding<Int> {
        Binding(get: { store.activeTool.map { $0.symmetric ? 2 : ($0.flipped ? 1 : 0) } ?? 0 },
                set: { v in store.activeTool?.symmetric = v == 2; store.activeTool?.flipped = v == 1 })
    }
}

// MARK: - Pattern bar (linear / circular on-canvas controls)

/// A dropdown-style menu button used by the pattern bar.
struct PatternDropdown: View {
    let title: String
    /// (title, selected, action)
    let options: [(title: String, selected: Bool, action: () -> Void)]

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { i in
                Button { options[i].action() } label: {
                    if options[i].selected { Label(options[i].title, systemImage: "checkmark") }
                    else { Text(options[i].title) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(title).font(.callout.weight(.medium))
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
    }
}

/// A pattern value shown as a tappable field; tapping opens the calculator.
struct PatternValueButton: View {
    let label: String
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.callout.monospacedDigit().weight(.semibold))
                Image(systemName: "plus.forwardslash.minus").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(Color(.systemBackground).opacity(0.72), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
    }
}

/// The three axis arrows of a pattern. For a circular solid pattern, tapping the active
/// axis again flips the direction of the turn.
struct PatternAxisArrows: View {
    @ObservedObject var store: EngineStore
    let axes: [WorldAxis]
    let circular: Bool
    let linearSecond: Bool

    /// The manipulator's own colour, the same for every axis.
    private func colour(_ axis: WorldAxis) -> Color { .orange }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(axes) { axis in
                let active = linearSecond ? store.activeTool?.patternAxis2 == axis
                    : (circular ? store.activeTool?.patternAxis == axis : store.activeTool?.patternAxis1 == axis)
                let reversed = circular && active && (store.activeTool?.patternReversed ?? false)
                Button {
                    guard var tool = store.activeTool else { return }
                    if linearSecond {
                        tool.patternAxis2 = axis
                    } else if circular {
                        if tool.patternAxis == axis { tool.patternReversed.toggle() }
                        else { tool.patternAxis = axis; tool.patternReversed = false }
                    } else {
                        tool.patternAxis1 = axis
                    }
                    store.activeTool = tool
                } label: {
                    HStack(spacing: 3) {
                        Text(axis.rawValue).font(.caption.weight(.bold))
                        if circular {
                            Image(systemName: reversed ? "arrow.counterclockwise" : "arrow.clockwise")
                                .font(.caption2.weight(.semibold))
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 38)
                    .foregroundStyle(colour(axis))
                    .background((active ? colour(axis).opacity(0.20) : Color.clear), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(active ? colour(axis) : Color.clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .help(circular ? "Eje \(axis.rawValue): toca otra vez para cambiar el sentido" : "Dirección \(axis.rawValue)")
                .accessibilityLabel("Eje \(axis.rawValue)")
            }
        }
    }
}

/// The draggable dot for a circular pattern's centre of rotation.
struct PatternCenterDot: View {
    var body: some View {
        ZStack {
            Circle().fill(Color(.systemBackground)).frame(width: 24, height: 24)
            Circle().stroke(Color.orange, lineWidth: 3).frame(width: 24, height: 24)
            Circle().fill(Color.orange).frame(width: 8, height: 8)
            Rectangle().fill(Color.orange.opacity(0.75)).frame(width: 34, height: 2)
            Rectangle().fill(Color.orange.opacity(0.75)).frame(width: 2, height: 34)
        }
        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
        .allowsHitTesting(false)
        .accessibilityLabel("Centro de giro")
    }
}

/// Compact controls floating over the viewport while a pattern tool is open.
struct PatternBar: View {
    @ObservedObject var store: EngineStore
    let tool: ToolState

    private var isSketch: Bool { tool.kind.isSketchPattern }
    private var isCircular: Bool { tool.kind.isCircularPattern }
    private var distanceMode: PatternMeasureMode { tool.patternDistanceMode }
    private var angleText: String {
        let v = tool.angle
        return v.formatted(.number.precision(.fractionLength(0...2)))
    }
    private var distanceText: String {
        tool.spacing.formatted(.number.precision(.fractionLength(0...2)))
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if isCircular {
                    PatternDropdown(title: tool.patternAngleMode.title, options: PatternMeasureMode.allCases.map { mode in
                        (mode.title, tool.patternAngleMode == mode, { store.setPatternAngleMode(mode) })
                    })
                    PatternValueButton(label: "Ángulo", value: "\(angleText)°") {
                        store.patternEntryOpen = .angle
                    }
                    if !isSketch {
                        PatternAxisArrows(store: store, axes: WorldAxis.allCases, circular: true, linearSecond: false)
                    }
                    PatternValueButton(label: "Cantidad", value: "\(tool.count + 1)×") {
                        store.patternEntryOpen = .quantity
                    }
                    PatternDropdown(title: tool.patternOrientation.title, options: PatternOrientation.allCases.map { orientation in
                        (orientation.title, tool.patternOrientation == orientation, { store.activeTool?.patternOrientation = orientation })
                    })
                } else {
                    PatternDropdown(title: distanceMode.title, options: PatternMeasureMode.allCases.map { mode in
                        (mode.title, distanceMode == mode, { store.setPatternDistanceMode(mode) })
                    })
                    PatternValueButton(label: distanceMode == .total ? "Total" : "Separación",
                                       value: "\(distanceText) mm") {
                        store.patternEntryOpen = .distance
                    }
                    PatternAxisArrows(store: store, axes: isSketch ? [.x, .y] : WorldAxis.allCases,
                                      circular: false, linearSecond: false)
                    PatternValueButton(label: "Cantidad", value: "\(tool.count + 1)×") {
                        store.patternEntryOpen = .quantity
                    }
                }
                moreMenu
                Divider().frame(height: 28)
                Button { store.cancelTool() } label: {
                    Image(systemName: "xmark").fontWeight(.semibold).frame(width: 36, height: 38)
                }
                .buttonStyle(.bordered)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("Cancelar")
                Button { store.commitTool() } label: {
                    Image(systemName: "checkmark").fontWeight(.semibold).frame(width: 44, height: 38)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .disabled(store.toolProblem != nil && store.previewMeshes == nil && !isSketch)
                .accessibilityLabel("Aceptar")
            }
            if !isCircular, tool.patternSecondDirection {
                HStack(spacing: 8) {
                    Text("Dirección 2").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    PatternDropdown(title: tool.patternDistanceMode2.title, options: PatternMeasureMode.allCases.map { mode in
                        (mode.title, tool.patternDistanceMode2 == mode, { store.activeTool?.patternDistanceMode2 = mode })
                    })
                    PatternValueButton(label: tool.patternDistanceMode2 == .total ? "Total" : "Separación",
                                       value: "\(tool.spacing2.formatted(.number.precision(.fractionLength(0...2)))) mm") {
                        store.patternEntryOpen = .distance2
                    }
                    PatternAxisArrows(store: store, axes: isSketch ? [.x, .y] : WorldAxis.allCases,
                                      circular: false, linearSecond: true)
                    PatternValueButton(label: "Cantidad", value: "\(tool.count2 + 1)×") {
                        store.patternEntryOpen = .quantity2
                    }
                }
            }
            if isCircular, isSketch {
                Text("Arrastra el punto naranja del boceto para mover el centro de giro.")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if isCircular {
                Text("Arrastra el punto naranja para mover el centro de giro.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if isSketch, let problem = store.toolProblem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let problem = store.toolProblem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
    }

    private var moreMenu: some View {
        Menu {
            if !isCircular {
                Button(tool.patternSecondDirection ? "Quitar segunda dirección" : "Añadir segunda dirección") {
                    store.activeTool?.patternSecondDirection.toggle()
                }
            }
            if !isSketch {
                Divider()
                Button {
                    store.activeTool?.patternJoin = false
                } label: {
                    Label("Resultado: cuerpo nuevo", systemImage: tool.patternJoin ? "circle" : "checkmark")
                }
                Button {
                    store.activeTool?.patternJoin = true
                } label: {
                    Label("Resultado: unir", systemImage: tool.patternJoin ? "checkmark" : "circle")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3).frame(width: 36, height: 38)
        }
        .menuOrder(.fixed)
        .buttonStyle(.bordered)
        .accessibilityLabel("Más opciones")
    }
}

// MARK: Calculator

/// What the calculator edits: its title and unit, the value it starts from, and where the
/// result goes.
struct CalculatorSpec {
    let id: String
    let title: String
    let unit: String
    let initial: Double
    let hint: String
    let apply: (Double) -> Void
}

private struct OpenCalculatorKey: EnvironmentKey {
    static let defaultValue: (CalculatorSpec) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Opens the calculator for a number: the only way a number is typed anywhere in the app.
    var openCalculator: (CalculatorSpec) -> Void {
        get { self[OpenCalculatorKey.self] }
        set { self[OpenCalculatorKey.self] = newValue }
    }
}

/// A number in a panel: shows its value, and a tap opens the calculator to change it.
struct NumberButton: View {
    let title: String
    let value: Double
    var unit = "mm"
    var hint = ""
    var digits = 2
    let apply: (Double) -> Void
    @Environment(\.openCalculator) private var openCalculator

    private var shown: String { value.formatted(.number.precision(.fractionLength(0...digits)).grouping(.never)) }

    var body: some View {
        Button {
            openCalculator(CalculatorSpec(id: UUID().uuidString, title: title, unit: unit, initial: value, hint: hint, apply: apply))
        } label: {
            Text(shown)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8).padding(.horizontal, 6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("\(title): \(shown) \(unit)")
    }
}

/// A keypad that takes a number or a sum (12,5 + 3 × 2, with brackets): the result shows as it
/// is typed, and Aceptar sets it.
struct CalculatorPad: View {
    let spec: CalculatorSpec
    let close: () -> Void
    @State private var expression = ""
    /// Showing the old value: the first digit typed replaces it, an operator carries on from it.
    @State private var fresh = true

    private var result: Double? { CalcExpression.evaluate(expression) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea().onTapGesture { close() }
            VStack(spacing: 12) {
                HStack {
                    Text(spec.title).font(.headline)
                    Spacer()
                    Button { close() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                VStack(alignment: .trailing, spacing: 4) {
                    Text(expression.isEmpty ? "0" : expression)
                        .font(.system(size: 30, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(fresh ? .secondary : .primary)
                        .lineLimit(1).minimumScaleFactor(0.4)
                    Text(result.map { "= \(format($0)) \(spec.unit)" } ?? (expression.isEmpty ? " " : "Expresión incompleta"))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(result == nil ? Color.orange : Color.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(12)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))

                let rows: [[String]] = [["C", "(", ")", "⌫"], ["7", "8", "9", "÷"], ["4", "5", "6", "×"],
                                        ["1", "2", "3", "−"], ["±", "0", ",", "+"]]
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(rows, id: \.self) { row in
                        GridRow {
                            ForEach(row, id: \.self) { key in
                                if Self.isDigit(key) {
                                    // Digits: a solid key with dark text, so they never read as disabled.
                                    Button { press(key) } label: {
                                        Text(key).font(.title2.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .frame(maxWidth: .infinity, minHeight: 50)
                                            .background(Self.digitKeyFill, in: RoundedRectangle(cornerRadius: 10))
                                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.22)))
                                            .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                                            .contentShape(RoundedRectangle(cornerRadius: 10))
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    Button { press(key) } label: {
                                        Text(key).font(.title2.weight(.medium))
                                            .frame(maxWidth: .infinity, minHeight: 50)
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(Self.isOperator(key) ? .orange : key == "C" || key == "⌫" ? .red : .gray)
                                }
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    Button { if let r = result { expression = format(r); fresh = false } } label: {
                        Text("=").font(.title2.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.bordered).tint(.orange)
                    Button { accept() } label: {
                        Label("Aceptar", systemImage: "checkmark").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(result == nil)
                    .keyboardShortcut(.return, modifiers: [])
                }
                Text(spec.hint).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .frame(width: 340)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
            .shadow(color: .black.opacity(0.2), radius: 20, y: 8)
        }
        .onAppear { expression = format(spec.initial); fresh = true }
        .background(KeyCatcher(onKey: press, onReturn: accept, onEscape: close).frame(width: 0, height: 0))
    }

    /// Solid, opaque fill for the digit keys: white over the light material, a raised grey over
    /// the dark one, so they read as live keys in both modes.
    private static let digitKeyFill = Color(uiColor: UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(white: 0.30, alpha: 1) : UIColor.white
    })

    private static func isDigit(_ k: String) -> Bool { ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", ",", "±"].contains(k) }

    private static func isOperator(_ k: String) -> Bool { ["+", "−", "×", "÷", "(", ")"].contains(k) }

    private func format(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(0...4)).grouping(.never))
    }

    private func accept() {
        guard let r = result else { return }
        spec.apply(r)
        close()
    }

    private func press(_ key: String) {
        switch key {
        case "C": expression = ""; fresh = false
        case "⌫": if fresh { expression = "" } else if !expression.isEmpty { expression.removeLast() }; fresh = false
        case "±":
            if let v = Double(expression.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")) {
                expression = format(-v)
            } else if expression.hasPrefix("−(") && expression.hasSuffix(")") {
                expression = String(expression.dropFirst(2).dropLast())
            } else if !expression.isEmpty {
                expression = "−(\(expression))"
            }
            fresh = false
        default:
            let carriesOn = ["+", "−", "×", "÷", ")"].contains(key)
            if fresh && !carriesOn { expression = "" }
            expression += key
            fresh = false
        }
    }
}

/// Typing on a hardware keyboard into the calculator: digits, operators, Return and Escape.
private struct KeyCatcher: UIViewRepresentable {
    let onKey: (String) -> Void
    let onReturn: () -> Void
    let onEscape: () -> Void

    func makeUIView(context: Context) -> KeyView {
        let v = KeyView()
        // More than once: an alert or popover that is still closing takes the keyboard back.
        for delay in [0, 0.3, 0.6, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak v] in
                guard let v, v.window != nil, !v.isFirstResponder else { return }
                v.becomeFirstResponder()
            }
        }
        return v
    }

    func updateUIView(_ v: KeyView, context: Context) {
        v.onKey = onKey; v.onReturn = onReturn; v.onEscape = onEscape
    }

    final class KeyView: UIView {
        var onKey: (String) -> Void = { _ in }
        var onReturn: () -> Void = {}
        var onEscape: () -> Void = {}
        override var canBecomeFirstResponder: Bool { true }
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            var handled = false
            for press in presses {
                guard let key = press.key else { continue }
                switch key.keyCode {
                case .keyboardReturnOrEnter, .keypadEnter: onReturn(); handled = true
                case .keyboardEscape: onEscape(); handled = true
                case .keyboardDeleteOrBackspace: onKey("⌫"); handled = true
                default:
                    let map: [String: String] = ["*": "×", "/": "÷", "-": "−", ".": ",", "x": "×"]
                    // With Shift applied: * + ( ) are shifted digits on most keyboards.
                    let c = key.characters
                    let k = map[c] ?? c
                    if "0123456789,+−×÷()".contains(k), k.count == 1 { onKey(k); handled = true }
                }
            }
            if !handled { super.pressesBegan(presses, with: event) }
        }
    }
}

/// Reads and works out what the calculator shows: numbers with a comma or a point, + − × ÷,
/// brackets and a leading minus. Nil when it is not a whole expression.
enum CalcExpression {
    static func evaluate(_ text: String) -> Double? {
        let chars = Array(text.replacingOccurrences(of: " ", with: ""))
        guard !chars.isEmpty else { return nil }
        var i = 0
        func peek() -> Character? { i < chars.count ? chars[i] : nil }
        func number() -> Double? {
            var s = ""
            while let c = peek(), c.isNumber || c == "," || c == "." { s.append(c == "," ? "." : c); i += 1 }
            return Double(s)
        }
        func factor() -> Double? {
            guard let c = peek() else { return nil }
            if c == "−" || c == "-" { i += 1; return factor().map { -$0 } }
            if c == "+" { i += 1; return factor() }
            if c == "(" {
                i += 1
                guard let v = sum() else { return nil }
                if peek() == ")" { i += 1 }   // an unclosed bracket closes at the end
                return v
            }
            return number()
        }
        func product() -> Double? {
            guard var v = factor() else { return nil }
            while let c = peek(), c == "×" || c == "÷" || c == "*" || c == "/" {
                i += 1
                guard let r = factor() else { return nil }
                if c == "×" || c == "*" { v *= r } else { guard r != 0 else { return nil }; v /= r }
            }
            return v
        }
        func sum() -> Double? {
            guard var v = product() else { return nil }
            while let c = peek(), c == "+" || c == "−" || c == "-" {
                i += 1
                guard let r = product() else { return nil }
                v = c == "+" ? v + r : v - r
            }
            return v
        }
        let v = sum()
        // Anything left over ("2(3" aside, which closes itself) makes it not a whole expression.
        guard let v, i == chars.count, v.isFinite else { return nil }
        return v
    }
}

/// What the point being drawn snaps to, beside it: "Extremo", "Punto medio", "Centro"…
struct SnapLabel: View {
    let snap: SnapIndicator

    var body: some View {
        Label(snap.kind.title, systemImage: snap.kind.symbol)
            .font(.caption2.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color(red: 0.10, green: 0.55, blue: 0.30), in: Capsule())
            .foregroundStyle(.white)
            .fixedSize()
            .position(x: snap.point.x + 52, y: snap.point.y - 26)
            .allowsHitTesting(false)
    }
}

/// The angle beside the finger while a ring turns, and after: tapping it types the angle.
struct RotateAngleBubble: View {
    @ObservedObject var store: EngineStore
    let point: CGPoint

    private var axis: WorldAxis { store.rotateDragAxis ?? store.activeTool?.rotationAxis ?? .z }
    /// The arrows' orange, dark enough for white text.
    private let colour = Color(red: 0.88, green: 0.42, blue: 0.04)

    var body: some View {
        let angle = store.activeTool?.rotation ?? 0
        Button { store.rotateEntryAxis = axis } label: {
            HStack(spacing: 4) {
                Text(axis.rawValue).fontWeight(.bold)
                Text(store.rotateDragAxis == nil ? "Escribir…" : "\(angle.formatted(.number.precision(.fractionLength(0))))°")
            }
            .font(.callout.monospacedDigit().weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(colour, in: Capsule())
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .position(point)
    }
}

/// Mover's field beside the finger: the distance or angle so far; tapping it types the exact
/// value on that axis.
struct GizmoValueField: View {
    @ObservedObject var store: EngineStore
    let field: EngineStore.GizmoField

    /// The arrows' orange, dark enough for white text.
    private let colour = Color(red: 0.88, green: 0.42, blue: 0.04)

    var body: some View {
        let text = field.ring ? "\(field.value.formatted(.number.precision(.fractionLength(0...1))))°"
                              : "\(field.value.formatted(.number.precision(.fractionLength(0...2)))) mm"
        Button {
            store.gizmoEntry = EngineStore.GizmoEntry(axis: field.axis, ring: field.ring, applied: field.applied ? field.value : nil)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: field.ring ? "arrow.triangle.2.circlepath" : "move.3d").font(.caption.weight(.bold))
                Text(store.gizmoKey == EngineStore.sectionKey ? (field.ring ? "Inclinar" : "Mover") : field.axis.rawValue).fontWeight(.bold)
                Text(text)
                if store.moveCopy { Image(systemName: "plus.square.on.square").font(.caption) }
            }
            .font(.callout.monospacedDigit().weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(colour, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.7), lineWidth: 1))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .accessibilityLabel("Valor de \(field.ring ? "giro" : "movimiento") en \(field.axis.rawValue): \(text)")
        .position(field.point)
    }
}

/// Mover's field, pivot dot and bar, over the view.
struct MoveGizmoOverlay: View {
    @ObservedObject var store: EngineStore
    let size: CGSize

    private var field: EngineStore.GizmoField? {
        guard var f = store.gizmoField else { return nil }
        // Once applied, the field rides beside the manipulator where it went.
        if f.applied, let c = store.gizmoCentreScreen { f.point = CGPoint(x: c.x + 70, y: c.y - 125) }
        return f
    }

    var body: some View {
        ZStack {
            if let f = field { GizmoValueField(store: store, field: f) }
            if let c = store.gizmoCentreScreen {
                GizmoPivotDot(moved: store.gizmoPivot != nil && store.gizmoPivot?.key == store.gizmoKey).position(c)
                MoveGizmoBar(store: store)
                    .position(x: min(max(c.x, 170), size.width - 170), y: min(max(c.y + 150, 60), size.height - 40))
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Mover's pivot: a white dot ringed in dark, filled orange once it is moved off the middle.
struct GizmoPivotDot: View {
    let moved: Bool
    var body: some View {
        Circle()
            .fill(moved ? Color.orange : Color.white)
            .frame(width: 16, height: 16)
            .overlay(Circle().stroke(Color.black.opacity(0.75), lineWidth: 2))
            .shadow(color: .black.opacity(0.3), radius: 2)
            .allowsHitTesting(false)
            .accessibilityLabel("Punto de giro")
    }
}

/// Under Mover's manipulator: «Copia», snap and Listo.
struct MoveGizmoBar: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        HStack(spacing: 6) {
            if store.gizmoKey == EngineStore.sectionKey {
                Button { store.flipSection() } label: { Label("Invertir", systemImage: "arrow.up.arrow.down") }
                    .help("Muestra el otro lado del corte")
            } else {
                Toggle(isOn: $store.moveCopy) {
                    Label("Copia", systemImage: store.moveCopy ? "plus.square.fill.on.square.fill" : "plus.square.on.square")
                }
                .toggleStyle(.button)
                .tint(store.moveCopy ? .orange : .accentColor)
                .help("Al mover, deja el original y mueve una copia, que queda seleccionada")
            }
            Toggle(isOn: $store.gizmoSnap) {
                Label("Imán", systemImage: "ruler")
            }
            .toggleStyle(.button)
            .help("Pasos de 1 mm y de 15°")
            Button { store.closeMoveGizmo() } label: { Text("Listo").fontWeight(.semibold) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.escape, modifiers: [])
        }
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
        .padding(6)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .fixedSize()
    }
}

/// Girar en 3D's only card: what turns, how, typed angles per axis, and Listo.
struct RotateHUD: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "rotate.3d").foregroundStyle(.tint)
                Text(store.rotateSketch.map { "Girar «\($0.name)»" } ?? "Girar en 3D").font(.headline).lineLimit(1)
                Spacer()
                if store.busy { ProgressView().controlSize(.small) }
                Button { store.cancelTool() } label: {
                    Text("Listo").fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.escape, modifiers: [])
            }
            Text("Arrastra un anillo para girar; la etiqueta dice sobre qué eje. Salta de 15° en 15°; al soltar se aplica.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text("Escribir ángulo:").font(.caption).foregroundStyle(.secondary)
                ForEach(WorldAxis.allCases) { axis in
                    Button(axis.rawValue) { store.rotateEntryAxis = axis }
                        .buttonStyle(.bordered).controlSize(.small)
                        .tint(.orange)
                }
            }
            if store.selection.isEmpty {
                Label("Elige un cuerpo o un boceto para girarlo.", systemImage: "hand.tap")
                    .font(.caption).foregroundStyle(.orange)
            } else if let problem = store.toolProblem, store.activeTool?.rotation ?? 0 != 0 {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(width: 290)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Editing the curves of a sketch

/// The left bar while something is picked: only what applies to the pick, as icons (names on
/// hover and for VoiceOver). Items still to come sit in «Más», which opens to the right.
struct SelectionTools: View {
    @ObservedObject var store: EngineStore

    /// Extrude and Revolve lived in the bar beside the card; with the card gone they lead.
    private var entries: [MenuEntry] {
        var out = Catalog.context(for: store.selection, store: store)
        if store.selectionIsExtrudable { out.insert(.tool(.extrude), at: 0) }
        if store.selection.first?.sketchID != nil, store.selectionIsExtrudable { out.insert(.tool(.revolve), at: 1) }
        return out
    }

    var body: some View {
        let ready = entries.filter(\.ready)
        let later = entries.filter { !$0.ready }
        VStack(alignment: .leading, spacing: 4) {
            SelectionHeader(title: title) { store.selection = [] }
            RailDivider()
            // All of it when it fits; else it scrolls (a face has more than a short screen holds).
            ViewThatFits(in: .vertical) {
                list(ready: ready, later: later)
                ScrollView { list(ready: ready, later: later) }
                    .scrollIndicators(.hidden)
                    // The list clips what reaches past it, so a name on hover shows inside the row.
                    .environment(\.inFlyout, true)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private func list(ready: [MenuEntry], later: [MenuEntry]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let sketchPattern = patternDomain {
                PatternChoiceRows(store: store, isSketch: sketchPattern)
            }
            ForEach(ready) { entry in
                IconButton(symbol: entry.symbol, title: entry.title,
                           tint: entry.symbol == "trash" ? .red : .accentColor) { entry.run(store) }
            }
            if !later.isEmpty {
                IconFlyout(symbol: "ellipsis.circle", title: "Más",
                           items: later.map { entry in
                               FlyoutItem(symbol: entry.symbol, title: "\(entry.title) · próximamente", enabled: false) { entry.run(store) }
                           })
            }
        }
    }

    /// Whether the picked object takes a sketch pattern (curves/profiles) or a solid one.
    private var patternDomain: Bool? {
        guard let first = store.selection.first else { return nil }
        switch first {
        case .profile, .sketch: return true
        case .body, .face, .edge: return false
        case .feature: return nil
        }
    }

    private var title: String {
        let n = store.selection.count
        switch store.selection.first {
        case .sketch(_, let name)?: return name
        case .profile(_, let name, _, _)?: return n == 1 ? "Región de \(name)" : "\(n) regiones de \(name)"
        case .face?: return n == 1 ? "Cara" : "\(n) caras"
        case .edge?: return n == 1 ? "Arista" : "\(n) aristas"
        case .body(let name)?: return n == 1 ? name : "\(n) cuerpos"
        case .feature(_, let name)?: return name
        case nil: return ""
        }
    }
}

/// The left bar while curves are picked in the sketch being edited.
struct SketchSelectionTools: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        let counts = store.sketchSelectionCounts
        let hasCurves = counts.curves > 0
        VStack(alignment: .leading, spacing: 4) {
            SelectionHeader(title: store.sketchSelectionTitle) { store.sketchSelection = [] }
            RailDivider()
            if !store.sketchAttributeFields.isEmpty {
                IconButton(symbol: "slider.horizontal.3", title: "Atributos", selected: store.sketchAttributesOpen) {
                    store.sketchOp = nil
                    store.sketchAttributesOpen = true
                }
            }
            if !store.sketchSelection.isEmpty {
                PatternChoiceRows(store: store, isSketch: true)
            }
            ForEach(SketchOp.Kind.allCases) { kind in
                // Offset and Construction only make sense on curves; with points only they are
                // not offered (the engine would refuse them).
                if kind != .offset || hasCurves {
                    // Mover and Copiar are the manipulator in the sketch: arrows along its axes
                    // and a ring about its normal, with «Copia» on for Copiar.
                    let gizmo = kind == .move || kind == .copy
                    IconButton(symbol: kind.symbol, title: kind == .move ? "Mover/Rotar" : kind.title,
                               selected: gizmo && store.sketchMoveGizmo && store.moveCopy == (kind == .copy)) {
                        store.sketchAttributesOpen = false
                        if gizmo {
                            store.openSketchMoveGizmo(copy: kind == .copy)
                        } else {
                            store.sketchMoveGizmo = false
                            store.sketchOp = SketchOp(kind: kind)
                        }
                    }
                }
            }
            if hasCurves {
                IconButton(symbol: "line.3.horizontal.decrease", title: "Construcción") { store.toggleConstruction() }
            }
            IconButton(symbol: "trash", title: "Eliminar", tint: .red) { store.deleteSketchSelection() }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// What is picked (its name on hover and for VoiceOver), as the button that drops the pick.
struct SelectionHeader: View {
    let title: String
    let clear: () -> Void

    var body: some View {
        IconButton(symbol: "xmark.circle", title: "Quitar selección: \(title)", action: clear)
    }
}

/// One named tool in the left bar.
struct RailRow: View {
    let title: String
    let symbol: String
    var destructive = false
    var trailingSymbol: String? = nil
    var indented = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RailRowLabel(title: title, symbol: symbol, destructive: destructive,
                         trailingSymbol: trailingSymbol, indented: indented)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }
}

struct RailRowLabel: View {
    let title: String
    let symbol: String
    var destructive = false
    var trailingSymbol: String? = nil
    var indented = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(width: 26)
            Text(title).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let trailingSymbol {
                Image(systemName: trailingSymbol).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, indented ? 28 : 10)
        .padding(.trailing, 10)
        .frame(minHeight: 42)
        .contentShape(Rectangle())
        .foregroundStyle(destructive ? Color.red : Color.primary)
    }
}

/// The left bar's single «Patrón» entry: its Lineal and Circular choices open to its right.
struct PatternChoiceRows: View {
    @ObservedObject var store: EngineStore
    let isSketch: Bool

    var body: some View {
        IconFlyout(symbol: "square.grid.3x3", title: "Patrón", items: [
            FlyoutItem(symbol: ToolKind.patternLinear.symbol, title: "Patrón lineal") {
                store.open(isSketch ? .sketchPatternLinear : .patternLinear)
            },
            FlyoutItem(symbol: ToolKind.patternCircular.symbol, title: "Patrón circular") {
                store.open(isSketch ? .sketchPatternCircular : .patternCircular)
            },
        ], selected: [.patternLinear, .patternCircular, .sketchPatternLinear, .sketchPatternCircular]
            .contains(store.activeTool?.kind))
    }
}

/// Attributes of the picked sketch object (or its driving dimensions): edit a circle's radius or
/// diameter, a line's length, an arc's radius/arc length, or an existing dimension's value.
struct SketchAttributesPanel: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        let fields = store.sketchAttributeFields
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3").font(.title3).foregroundStyle(.tint)
                Text(store.sketchSelectionTitle).font(.headline)
                Spacer()
                Button { store.sketchAttributesOpen = false } label: {
                    Image(systemName: "xmark").frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .clipShape(Circle())
                .accessibilityLabel("Cerrar")
            }
            if fields.isEmpty {
                Text("Este objeto no tiene atributos editables aquí.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(fields) { field in
                    LengthField(title: field.title, value: Binding(
                        get: { field.value },
                        set: { store.setSketchAttribute(field, to: $0) }))
                }
                Text("Los cambios crean o actualizan la cota correspondiente del boceto.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 330)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
}

/// The values of a curve operation: move/copy by dx, dy; rotate by an angle; and so on.
struct SketchOpPanel: View {
    @ObservedObject var store: EngineStore
    let op: SketchOp

    private var binding: Binding<SketchOp> {
        Binding(get: { store.sketchOp ?? op }, set: { store.sketchOp = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: op.kind.symbol).font(.title3).foregroundStyle(.tint)
                Text(op.kind.title).font(.headline)
                Spacer()
                Text(store.sketchSelectionTitle)
                    .font(.footnote).foregroundStyle(.secondary)
            }
            switch op.kind {
            case .move, .copy:
                LengthField(title: "Horizontal (x del boceto)", value: binding.dx, allowsNegative: true)
                LengthField(title: "Vertical (y del boceto)", value: binding.dy, allowsNegative: true)
                Text("También puedes arrastrar lo seleccionado con la herramienta Seleccionar.")
                    .font(.caption).foregroundStyle(.secondary)
            case .rotate:
                HStack {
                    Slider(value: binding.angle, in: -180...180, step: 1)
                    NumberButton(title: "Ángulo", value: op.angle, unit: "°") { binding.angle.wrappedValue = $0 }.frame(width: 64)
                    Text("°").foregroundStyle(.secondary)
                }
                Text("Gira sobre el centro de lo seleccionado.").font(.caption).foregroundStyle(.secondary)
            case .scale:
                HStack {
                    Slider(value: binding.factor, in: 0.1...5, step: 0.05)
                    Text("×").foregroundStyle(.secondary)
                    NumberButton(title: "Factor", value: op.factor, unit: "×") { if $0 > 0 { binding.factor.wrappedValue = $0 } }
                        .frame(width: 64)
                }
            case .mirror:
                Picker("Eje", selection: binding.mirrorAxis) {
                    Text("Eje y del boceto").tag("y")
                    Text("Eje x del boceto").tag("x")
                }
                .pickerStyle(.segmented)
            case .offset:
                LengthField(title: "Distancia", value: binding.distance)
                Toggle("Hacia el otro lado", isOn: binding.flipped)
            }
            HStack {
                Button("Cancelar", role: .cancel) { store.sketchOp = nil }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.escape, modifiers: [])
                Button { store.applySketchOp() } label: {
                    Text("Aceptar").frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(16)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
}


// MARK: - Top right: the view cube

/// A cube turned as the model is, as in Shapr3D. Tap a face to look straight at it, an edge for
/// the view between its two faces, a corner for the three-quarter view from it; drag the cube to
/// turn the view. The house goes back to the isometric view. The X, Y and Z axes come out of its
/// corner, so the cube also says which way they run.
struct AxisGizmo: View {
    @ObservedObject var store: EngineStore

    private struct Face {
        let id: String
        let label: String
        let normal: SIMD3<Double>
        /// Its corners, counter-clockwise seen from outside.
        let corners: [SIMD3<Double>]
        let view: StandardView
    }

    private static let faces: [Face] = [
        Face(id: "top", label: "SUPERIOR", normal: [0, 0, 1],
             corners: [[-1, -1, 1], [1, -1, 1], [1, 1, 1], [-1, 1, 1]], view: .top),
        Face(id: "bottom", label: "INFERIOR", normal: [0, 0, -1],
             corners: [[-1, 1, -1], [1, 1, -1], [1, -1, -1], [-1, -1, -1]], view: .bottom),
        Face(id: "front", label: "FRONTAL", normal: [0, -1, 0],
             corners: [[-1, -1, -1], [1, -1, -1], [1, -1, 1], [-1, -1, 1]], view: .front),
        Face(id: "back", label: "POSTERIOR", normal: [0, 1, 0],
             corners: [[1, 1, -1], [-1, 1, -1], [-1, 1, 1], [1, 1, 1]], view: .back),
        Face(id: "right", label: "DERECHA", normal: [1, 0, 0],
             corners: [[1, -1, -1], [1, 1, -1], [1, 1, 1], [1, -1, 1]], view: .right),
        Face(id: "left", label: "IZQUIERDA", normal: [-1, 0, 0],
             corners: [[-1, 1, -1], [-1, -1, -1], [-1, -1, 1], [-1, 1, 1]], view: .left),
    ]

    /// One of the nine parts of a face: its middle (the face), a strip along an edge, or a
    /// corner square. Parts that touch the same edge or corner give the same view.
    private struct Cell: Identifiable {
        /// The view direction, rounded to whole steps: (0,0,1) top, (1,-1,0) an edge, (1,1,1) a corner.
        let dir: SIMD3<Int>
        let face: Face
        let points: [CGPoint]
        var id: String { "\(face.id) \(dir.x) \(dir.y) \(dir.z)" }
        var path: Path {
            Path { p in
                p.move(to: points[0])
                for q in points.dropFirst() { p.addLine(to: q) }
                p.closeSubpath()
            }
        }
        /// Its face's middle, rather than an edge or a corner.
        var isMiddle: Bool { dir == AxisGizmo.whole(face.normal) }
        var view: StandardView {
            isMiddle ? face.view : .direction(SIMD3<Double>(Double(dir.x), Double(dir.y), Double(dir.z)))
        }
    }

    private struct Shown: Identifiable {
        let face: Face
        let facing: Double
        let cells: [Cell]
        var id: String { face.id }
    }

    static func whole(_ v: SIMD3<Double>) -> SIMD3<Int> {
        // A direction component is -1, 0 or 1; never let a non-finite value trap Int(...).
        func component(_ x: Double) -> Int {
            guard x.isFinite else { return 0 }
            return Int(min(max(x.rounded(), -1), 1))
        }
        return SIMD3<Int>(component(v.x), component(v.y), component(v.z))
    }

    private struct AxisLine: Identifiable {
        let id: String
        let dir: SIMD3<Double>
        let color: Color
    }

    private let half: CGFloat = 30      // the cube's half size on screen
    private let box: CGFloat = 150      // the gizmo's frame
    /// Where a face's middle ends and its edge strips begin, from -1 to 1 across it.
    private let inner = 0.45
    /// How much a drag on the cube turns the view, against one on the model.
    private let dragGain: CGFloat = 2.5

    /// The part under the finger, pointer or Pencil, lit up.
    @State private var hot: String?
    @State private var lastDrag: CGSize?

    var body: some View {
        let b = store.cameraBasis
        let toEye = -b.forward
        // Faces toward the camera only, nearest last so it is drawn (and hit) on top.
        let shown: [Shown] = Self.faces
            .map { (face: $0, facing: simd_dot($0.normal, toEye)) }
            .filter { $0.facing > 0.02 }
            .sorted { $0.facing < $1.facing }
            .map { Shown(face: $0.face, facing: $0.facing, cells: parts(of: $0.face, b)) }
        let cells: [Cell] = shown.flatMap(\.cells)
        VStack(spacing: 6) {
            ZStack {
                axes(b)
                ForEach(shown) { item in
                    let face = item.face, facing = item.facing
                    let pts = face.corners.map { point($0, b) }
                    let shape = polygon(pts)
                    shape.fill(Color(white: 0.97 - 0.12 * (1 - facing)))
                    // The edge strips, faintly, so it is clear they can be tapped too.
                    ForEach(item.cells.filter { !$0.isMiddle }) { cell in
                        cell.path.stroke(Color(white: 0.8), lineWidth: 0.5)
                    }
                    shape.stroke(Color(white: 0.55), lineWidth: 1)
                    if facing > 0.35 {
                        Text(face.label)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color(white: 0.3))
                            .position(centre(pts))
                            .allowsHitTesting(false)
                    }
                }
                // The lit part: on every face it touches, so an edge or corner lights up whole.
                if let hot, let lit = cells.first(where: { $0.id == hot }) {
                    ForEach(cells.filter { $0.dir == lit.dir }) { cell in
                        cell.path.fill(Color.accentColor.opacity(0.35))
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(width: box, height: box)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let moved = hypot(g.translation.width, g.translation.height)
                        if lastDrag == nil && moved < 6 {
                            hot = cell(at: g.startLocation, in: cells)?.id
                            return
                        }
                        // A drag: turn the view, as a drag on the model does.
                        hot = nil
                        let last = lastDrag ?? .zero
                        lastDrag = g.translation
                        store.pendingOrbit.width += (g.translation.width - last.width) * dragGain
                        store.pendingOrbit.height += (g.translation.height - last.height) * dragGain
                        store.orbitTick &+= 1
                    }
                    .onEnded { g in
                        defer { lastDrag = nil; hot = nil }
                        guard lastDrag == nil, let c = cell(at: g.location, in: cells) else { return }
                        store.viewRequest = c.view
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hot = cell(at: p, in: cells)?.id
                case .ended: hot = nil
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Cubo de vista")
            .accessibilityHint("Toca una cara, una arista o una esquina para cambiar la vista")
            Button { store.viewRequest = .iso } label: {
                Image(systemName: "house").font(.footnote).frame(width: 32, height: 32)
            }
            .buttonStyle(.bordered)
            .clipShape(Circle())
            .help("Vista isométrica y encuadrar")
            .accessibilityLabel("Vista isométrica")
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    }

    /// A face cut in a three by three grid: the middle, four edge strips and four corners.
    private func parts(of face: Face, _ b: (right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>)) -> [Cell] {
        let c = face.corners
        let u = (c[1] - c[0]) / 2, v = (c[3] - c[0]) / 2
        let bands: [(Int, Double, Double)] = [(-1, -1, -inner), (0, -inner, inner), (1, inner, 1)]
        var out: [Cell] = []
        for (i, u0, u1) in bands {
            for (j, v0, v1) in bands {
                let corners3 = [(u0, v0), (u1, v0), (u1, v1), (u0, v1)].map { face.normal + $0.0 * u + $0.1 * v }
                let d = face.normal + Double(i) * u + Double(j) * v
                out.append(Cell(dir: Self.whole(d), face: face, points: corners3.map { point($0, b) }))
            }
        }
        return out
    }

    /// The front-most part under a point.
    private func cell(at p: CGPoint, in cells: [Cell]) -> Cell? {
        cells.last { $0.path.contains(p) }
    }

    private func polygon(_ pts: [CGPoint]) -> Path {
        Path { path in
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.addLine(to: p) }
            path.closeSubpath()
        }
    }

    /// X, Y and Z from the cube's back-left-bottom corner, past its edges, with their letters.
    private func axes(_ b: (right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>)) -> some View {
        let o: SIMD3<Double> = [-1, -1, -1]
        let list = [AxisLine(id: "X", dir: [1, 0, 0], color: .red), AxisLine(id: "Y", dir: [0, 1, 0], color: .green),
                    AxisLine(id: "Z", dir: [0, 0, 1], color: .blue)]
        return ZStack {
            ForEach(list) { axis in
                let name = axis.id, color = axis.color
                let a = point(o, b), e = point(o + axis.dir * 2.9, b)
                Path { p in
                    p.move(to: a)
                    p.addLine(to: e)
                }
                .stroke(color, lineWidth: 2)
                Text(name)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(color)
                    .position(x: e.x + (e.x - a.x) * 0.12, y: e.y + (e.y - a.y) * 0.12)
            }
        }
        .allowsHitTesting(false)
    }

    private func point(_ v: SIMD3<Double>, _ b: (right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>)) -> CGPoint {
        CGPoint(x: box / 2 + CGFloat(simd_dot(v, b.right)) * half, y: box / 2 - CGFloat(simd_dot(v, b.up)) * half)
    }

    private func centre(_ pts: [CGPoint]) -> CGPoint {
        CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(pts.count), y: pts.map(\.y).reduce(0, +) / CGFloat(pts.count))
    }
}

// MARK: - Right: the history, when asked for

/// An operation of the history open for editing: each of its numbers (a tap opens the
/// calculator), new/join/cut where it has that choice, and what the rebuild said.
struct FeatureEditPanel: View {
    @ObservedObject var store: EngineStore
    let edit: EngineStore.FeatureEdit

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Editar \(edit.name)", systemImage: "slider.horizontal.3").font(.headline).lineLimit(1)
                Spacer()
                Button("Listo") { store.closeFeatureEdit() }
                    .buttonStyle(.borderedProminent)
            }
            if edit.inputs.isEmpty && edit.operation == nil {
                Text("Esta operación no tiene valores que se puedan cambiar aquí. Puedes suprimirla o eliminarla desde el historial.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(edit.inputs) { input in
                HStack(spacing: 6) {
                    Button { store.featureInputEntry = input.param } label: {
                        HStack {
                            Text(input.label)
                            Spacer()
                            Text(Self.shown(input)).monospacedDigit().foregroundStyle(Color.accentColor)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(input.label): \(Self.shown(input))")
                    // A formula: variables and the other numbers by name.
                    Button {
                        store.formulaEntry = EngineStore.FormulaEntry(
                            title: "\(input.label) de \(edit.name)",
                            message: "Una fórmula con variables, por ejemplo «ancho * 2» o «alto + 5 mm».",
                            initial: input.expression) { _, text, _ in store.setFeatureInput(input.param, expression: text) }
                    } label: {
                        Image(systemName: "function").frame(width: 38, height: 40)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fórmula para \(input.label)")
                }
            }
            if let op = edit.operation {
                Picker("Resultado", selection: Binding(get: { op }, set: { store.setFeatureOperation($0) })) {
                    ForEach(EngineStore.operations, id: \.self) { Text(EngineStore.operationTitle($0)).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if let error = edit.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
            } else if let warning = edit.warning {
                Label(warning, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Text("Cada cambio recalcula esta operación y todo lo que viene después. Deshacer lo revierte.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if let item = store.timeline.first(where: { $0.id == edit.id }) {
                    Button { store.setSuppressed(item, !item.suppressed) } label: {
                        Label(item.suppressed ? "Activar" : "Suprimir", systemImage: item.suppressed ? "eye" : "eye.slash")
                    }
                    Spacer()
                    Button(role: .destructive) { store.delete(item) } label: { Label("Eliminar", systemImage: "trash") }
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(14)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    /// The value as it stands, with the formula when it is one.
    static func shown(_ input: EngineStore.FeatureEdit.Input) -> String {
        let unit = input.unit == "deg" ? "°" : input.unit == "mm" ? " mm" : input.unit.isEmpty ? "" : " \(input.unit)"
        let number = input.value.map { v in
            String(format: v.rounded() == v ? "%.0f" : "%.2f", v).replacingOccurrences(of: ".", with: ",")
        } ?? input.expression
        let plain = Double(input.expression.replacingOccurrences(of: " mm", with: "").replacingOccurrences(of: " deg", with: "")) != nil
        return plain ? number + unit : "\(number)\(unit) = \(input.expression)"
    }
}

/// The design's variables: a name and a number or formula each; operations and other
/// variables use them by name, and a change recomputes what uses them.
struct VariablesPanel: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Variables", systemImage: "function").font(.headline)
                Spacer()
                Button { add() } label: { Image(systemName: "plus").frame(width: 32, height: 32) }
                    .buttonStyle(.bordered).clipShape(Circle())
                    .accessibilityLabel("Nueva variable")
                Button { store.showVariables = false } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }
                    .buttonStyle(.bordered).clipShape(Circle())
                    .accessibilityLabel("Cerrar variables")
            }
            if store.variables.isEmpty {
                Text("Aún no hay variables. Crea una con «+» (por ejemplo «ancho = 40 mm») y úsala por su nombre en los valores de una operación: botón ƒ en «Editar».")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(store.variables) { v in
                        HStack(spacing: 6) {
                            Button { change(v) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(v.name).font(.body.monospaced())
                                        Spacer()
                                        Text(Self.value(v)).monospacedDigit().foregroundStyle(Color.accentColor)
                                    }
                                    if Double(v.expression.replacingOccurrences(of: " mm", with: "")) == nil {
                                        Text("= \(v.expression)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                    if let error = v.error {
                                        Text(error).font(.caption).foregroundStyle(.red)
                                    }
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button { changeNumber(v) } label: { Label("Escribir un número", systemImage: "plus.forwardslash.minus") }
                                Button { changeFormula(v) } label: { Label("Escribir una fórmula", systemImage: "function") }
                                Button { rename(v) } label: { Label("Renombrar", systemImage: "character.cursor.ibeam") }
                                Button(role: .destructive) { store.deleteVariable(v.name) } label: { Label("Eliminar", systemImage: "trash") }
                            }
                            Menu {
                                Button { changeNumber(v) } label: { Label("Escribir un número", systemImage: "plus.forwardslash.minus") }
                                Button { changeFormula(v) } label: { Label("Escribir una fórmula", systemImage: "function") }
                                Button { rename(v) } label: { Label("Renombrar", systemImage: "character.cursor.ibeam") }
                                Button(role: .destructive) { store.deleteVariable(v.name) } label: { Label("Eliminar", systemImage: "trash") }
                            } label: {
                                Image(systemName: "ellipsis").frame(width: 32, height: 40)
                            }
                            .accessibilityLabel("Más opciones de \(v.name)")
                        }
                    }
                }
            }
            .frame(maxHeight: 360)
            Text("Toca una variable para cambiarla: todo lo que la usa se recalcula. Deshacer lo revierte.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    private func add() {
        store.formulaEntry = EngineStore.FormulaEntry(
            title: "Nueva variable", message: "Un nombre sin espacios y qué clase de valor tiene. El número se escribe después, en la calculadora.",
            name: "", initial: "", withUnits: true, nameOnly: true) { name, _, unit in
            let name = (name ?? "").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            guard let unit else { return addFormula(name) }
            store.numberEntry = CalculatorSpec(id: UUID().uuidString, title: name, unit: unit == "deg" ? "°" : unit, initial: 0,
                                               hint: "El valor de la variable «\(name)».") { v in
                store.addVariable(name: name, expression: DesignView.expression(v, unit: unit), unit: unit)
            }
        }
    }

    /// A new variable worked out from others: the letters of their names need a text field.
    private func addFormula(_ name: String) {
        store.openFormula(EngineStore.FormulaEntry(
            title: "Fórmula de \(name)", message: "Una fórmula con otras variables, por ejemplo «ancho / 2».",
            initial: "", withUnits: true) { _, text, unit in store.addVariable(name: name, expression: text, unit: unit) })
    }

    /// A number opens the calculator; a formula, its text.
    private func change(_ v: EngineStore.Variable) {
        if ConstraintEditor.isPlainNumber(v.expression) || v.expression.isEmpty { changeNumber(v) } else { changeFormula(v) }
    }

    private func changeNumber(_ v: EngineStore.Variable) {
        store.numberEntry = CalculatorSpec(id: UUID().uuidString, title: v.name, unit: v.unit == "deg" ? "°" : v.unit,
                                           initial: v.value ?? 0, hint: "Todo lo que usa la variable se recalcula.") { x in
            store.changeVariable(v.name, expression: DesignView.expression(x, unit: v.unit))
        }
    }

    private func changeFormula(_ v: EngineStore.Variable) {
        store.formulaEntry = EngineStore.FormulaEntry(
            title: v.name, message: "Una fórmula con otras variables.", initial: v.expression) { _, text, _ in
            store.changeVariable(v.name, expression: text)
        }
    }

    private func rename(_ v: EngineStore.Variable) {
        store.formulaEntry = EngineStore.FormulaEntry(
            title: "Renombrar \(v.name)", message: "Lo que la usa sigue usándola con el nombre nuevo.", initial: v.name) { _, text, _ in
            store.renameVariable(v.name, to: text)
        }
    }

    static func value(_ v: EngineStore.Variable) -> String {
        guard let x = v.value else { return v.expression }
        let n = String(format: x.rounded() == x ? "%.0f" : "%.2f", x).replacingOccurrences(of: ".", with: ",")
        return v.unit == "mm" ? "\(n) mm" : v.unit == "deg" ? "\(n)°" : n
    }
}

/// The text fields of a formula entry, as an alert (a name too, for a new variable).
struct FormulaAlert: ViewModifier {
    @ObservedObject var store: EngineStore
    @State private var name = ""
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .alert(store.formulaEntry?.title ?? "", isPresented: Binding(
                get: { store.formulaEntry != nil },
                set: { if !$0 { store.formulaEntry = nil } }
            ), presenting: store.formulaEntry) { entry in
                if entry.name != nil {
                    TextField("Nombre", text: $name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                if !entry.nameOnly {
                    TextField("Texto", text: $text)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("Cancelar", role: .cancel) { store.formulaEntry = nil }
                if entry.withUnits {
                    // The kind of value: a bare number is a length otherwise.
                    Button("Longitud (mm)") { accept(entry, unit: "mm") }
                    Button("Ángulo (°)") { accept(entry, unit: "deg") }
                    Button("Sin unidad") { accept(entry, unit: "") }
                    if entry.nameOnly { Button("Una fórmula…") { accept(entry, unit: nil) } }
                } else {
                    Button("Aceptar") { accept(entry, unit: nil) }
                }
            } message: { entry in
                Text(entry.message)
            }
            .onChange(of: store.formulaEntry?.id) { _, _ in
                name = store.formulaEntry?.name ?? ""
                text = store.formulaEntry?.initial ?? ""
            }
    }

    private func accept(_ entry: EngineStore.FormulaEntry, unit: String?) {
        store.formulaEntry = nil
        entry.apply(entry.name == nil ? nil : name, text, unit)
    }


}

struct HistoryPanel: View {
    @ObservedObject var store: EngineStore
    @State private var picking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Historial", systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                Button { picking.toggle() } label: { Image(systemName: "folder.badge.plus").frame(width: 32, height: 32) }
                    .buttonStyle(.bordered)
                    .clipShape(Circle())
                    .accessibilityLabel(picking ? "Dejar de elegir para agrupar" : "Agrupar operaciones")
                Button { store.showHistory = false } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }
                    .buttonStyle(.bordered)
                    .clipShape(Circle())
                    .accessibilityLabel("Cerrar historial")
            }
            .padding(14)
            TimelineSidebar(store: store, picking: $picking)
                .scrollContentBackground(.hidden)
        }
        .frame(width: 300, height: 480)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
}


// MARK: - Sketch tool options

/// Under the sketch, for the tools that have a choice: the arc's and the spline's way of
/// drawing, the polygon's sides, the text's size and font.
struct SketchToolBar: View {
    @ObservedObject var store: EngineStore

    static func shows(_ tool: Tool) -> Bool { [.arc, .spline, .polygon, .text, .fillet, .chamfer, .bridge].contains(tool) }

    var body: some View {
        HStack(spacing: 8) {
            switch store.tool {
            case .arc:
                PatternDropdown(title: store.arcMode.title, options: ArcMode.allCases.map { mode in
                    (mode.title, store.arcMode == mode, { store.arcMode = mode })
                })
            case .spline:
                PatternDropdown(title: store.splineMode.title, options: SplineMode.allCases.map { mode in
                    (mode.title, store.splineMode == mode, { store.splineMode = mode })
                })
                if store.clickCount >= 2 {
                    Button("Terminar") { store.endSpline() }
                        .buttonStyle(.borderedProminent)
                }
            case .polygon:
                PatternValueButton(label: "Lados", value: "\(store.polygonSides)") { store.sketchToolEntry = .polygonSides }
                PatternDropdown(title: store.polygonMode.title, options: PolygonMode.allCases.map { mode in
                    (mode.title, store.polygonMode == mode, { store.polygonMode = mode })
                })
            case .text:
                PatternValueButton(label: "Altura",
                                   value: "\(store.textSettings.height.formatted(.number.precision(.fractionLength(0...2)))) mm") {
                    store.sketchToolEntry = .textHeight
                }
                PatternDropdown(title: TextSettings.title(store.textSettings.font), options: TextSettings.fonts.map { font in
                    (TextSettings.title(font), store.textSettings.font == font, { store.textSettings.font = font })
                })
            case .bridge:
                PatternDropdown(title: store.bridgeContinuity.title, options: BridgeContinuity.allCases.map { c in
                    (c.title, store.bridgeContinuity == c, { store.bridgeContinuity = c })
                })
            case .fillet:
                PatternValueButton(label: "Radio", value: Self.mm(store.filletRadius)) { store.sketchToolEntry = .filletRadius }
                applyButton
            case .chamfer:
                PatternDropdown(title: store.chamferMode.title, options: ChamferMode.allCases.map { mode in
                    (mode.title, store.chamferMode == mode, { store.chamferMode = mode })
                })
                PatternValueButton(label: store.chamferMode == .equal ? "Distancia" : "Distancia 1",
                                   value: Self.mm(store.chamferDistance)) { store.sketchToolEntry = .chamferDistance }
                if store.chamferMode == .twoDistances {
                    PatternValueButton(label: "Distancia 2", value: Self.mm(store.chamferDistance2)) { store.sketchToolEntry = .chamferDistance2 }
                }
                if store.chamferMode == .distanceAngle {
                    PatternValueButton(label: "Ángulo",
                                       value: "\(store.chamferAngle.formatted(.number.precision(.fractionLength(0...1))))°") {
                        store.sketchToolEntry = .chamferAngle
                    }
                }
                applyButton
            default:
                EmptyView()
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.1), radius: 8, y: 2)
    }
}

extension SketchToolBar {
    static func mm(_ v: Double) -> String { "\(v.formatted(.number.precision(.fractionLength(0...2)))) mm" }

    /// Rounds or cuts the picked corners; greyed out until one is picked.
    @ViewBuilder var applyButton: some View {
        Button(store.cornerPicks.count > 1 ? "Aplicar (\(store.cornerPicks.count))" : "Aplicar") { store.applyCorners() }
            .buttonStyle(.borderedProminent)
            .disabled(store.cornerPicks.isEmpty)
    }
}

/// With «Extremos abiertos» on: how many ends are open (red) or only touching (orange), and a
/// button that ties the touching ones so the profile stays closed.
struct LooseEndsBar: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        let a = store.sketchAnalysis
        HStack(spacing: 10) {
            if a.openEnds.isEmpty && a.untiedEnds.isEmpty {
                Label("Sin extremos abiertos", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                if !a.openEnds.isEmpty {
                    Label(a.openEnds.count == 1 ? "1 extremo abierto" : "\(a.openEnds.count) extremos abiertos",
                          systemImage: "circle.dashed").foregroundStyle(.red)
                }
                if !a.untiedEnds.isEmpty {
                    Label(a.untiedEnds.count == 1 ? "1 sin unir" : "\(a.untiedEnds.count) sin unir",
                          systemImage: "circle.dashed").foregroundStyle(.orange)
                    Button("Unir") { store.tieLooseEnds() }.buttonStyle(.borderedProminent)
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.1), radius: 8, y: 2)
    }
}

/// What a text says, its size and font, before it goes into the sketch.
struct TextSheet: View {
    @ObservedObject var store: EngineStore
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    /// The calculator, over the sheet itself: the editor's would open under it.
    @State private var number: CalculatorSpec?
    @State private var detent = PresentationDetent.medium

    var body: some View {
        NavigationStack {
            Form {
                Section("Texto") {
                    TextField("Texto", text: $store.textSettings.text, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($focused)
                }
                Section("Tamaño y fuente") {
                    HStack {
                        Text("Altura")
                        Spacer()
                        NumberButton(title: "Altura del texto", value: store.textSettings.height,
                                     hint: "Altura de las mayúsculas, en milímetros.") { v in
                            if v > 0 { store.textSettings.height = min(v, 10_000) }
                        }
                        .frame(width: 90)
                        Text("mm").foregroundStyle(.secondary)
                    }
                    Picker("Fuente", selection: $store.textSettings.font) {
                        ForEach(TextSettings.fonts, id: \.self) { font in
                            Text(TextSettings.title(font)).tag(font)
                        }
                    }
                    Toggle("Negrita", isOn: $store.textSettings.bold)
                    Toggle("Cursiva", isOn: $store.textSettings.italic)
                }
            }
            .navigationTitle("Texto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { store.textPlacement = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Insertar") { store.addText() }
                        .disabled(store.textSettings.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || store.textSettings.height <= 0)
                }
            }
            .onAppear { focused = true }
        }
        .environment(\.openCalculator) { spec in
            focused = false
            detent = .large   // the pad is taller than half a screen
            number = spec
        }
        .overlay {
            if let spec = number {
                CalculatorPad(spec: spec) { number = nil; detent = .medium }.id(spec.id)
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
    }
}

/// Medir's results: what is picked, its measures (each one copied with a tap), and what to do
/// next. Taps in the model pick: one item shows its data, two what lies between them.
struct MeasurePanel: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Medir", systemImage: "ruler").font(.headline)
                Spacer()
                Button { store.clearMeasure() } label: { Text("Limpiar") }
                    .buttonStyle(.bordered).disabled(store.measurePicks.isEmpty)
                Button { store.stopMeasure() } label: { Text("Listo").fontWeight(.semibold) }
                    .buttonStyle(.borderedProminent)
            }
            if let m = store.measurement {
                Text(m.title).font(.subheadline.weight(.semibold))
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(m.rows) { row in
                            Button { copy(row.value, row.label) } label: {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(row.label).foregroundStyle(.secondary)
                                    Spacer(minLength: 8)
                                    Text(row.value).monospacedDigit().multilineTextAlignment(.trailing)
                                    Image(systemName: "doc.on.doc").font(.caption).foregroundStyle(.tertiary)
                                }
                                .font(.callout)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(row.label): \(row.value). Copiar")
                        }
                    }
                }
                .frame(maxHeight: 380)
                HStack {
                    if store.measurePicks.count == 1, let first = store.measurePicks.first, first.body != nil, !Self.isBody(first) {
                        Button { store.measureWholeBody() } label: { Label("Medir el cuerpo", systemImage: "cube") }
                            .buttonStyle(.bordered)
                    }
                    if store.measurePicks.contains(where: Self.isBody) {
                        Button { density() } label: { Label("Densidad", systemImage: "scalemass") }
                            .buttonStyle(.bordered)
                        if store.measureDensity != nil {
                            Button("La del material") { store.measureDensity = nil }.buttonStyle(.bordered)
                        }
                    }
                }
            } else {
                Text(store.measurePicks.isEmpty
                     ? "Toca una arista, una cara o un vértice para ver sus medidas; toca un segundo elemento para medir la distancia y el ángulo entre los dos."
                     : "Midiendo…")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Toca una fila para copiar su valor. Un tercer toque empieza de nuevo; tocar algo elegido lo quita.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private static func isBody(_ p: EngineStore.MeasurePick) -> Bool {
        if case .body = p { true } else { false }
    }

    private func copy(_ value: String, _ label: String) {
        UIPasteboard.general.string = value
        store.message = "Copiado: \(label) \(value)"
    }

    private func density() {
        store.numberEntry = CalculatorSpec(id: UUID().uuidString, title: "Densidad", unit: "g/cm³", initial: store.measureDensity ?? 0,
                                           hint: "Para la masa: por ejemplo 1,24 (PLA), 1,04 (ABS), 7,85 (acero), 2,70 (aluminio). 0: la del material del cuerpo.") { v in
            store.measureDensity = v > 0 ? v : nil
        }
    }
}

/// The measure's main value beside what it measures, in the model; a tap copies it.
struct MeasureLabel: View {
    @ObservedObject var store: EngineStore
    let text: String

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            store.message = "Copiado: \(text)"
        } label: {
            Text(text).font(.callout.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Color.orange))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Medida \(text). Copiar")
    }
}

/// Vista de sección's card: where the cut goes, how far, which side is drawn, and the way out.
/// The manipulator in the view slides it (the arrow) and tilts it (the curved arrows).
struct SectionPanel: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Vista de sección", systemImage: "square.split.diagonal").font(.headline)
                Spacer()
                Button { store.closeSectionEditing() } label: { Text("Listo").fontWeight(.semibold) }
                    .buttonStyle(.borderedProminent)
            }
            if let s = store.section {
                Text(s.name).font(.subheadline).foregroundStyle(.secondary)
                Picker("Plano", selection: Binding<EngineStore.SectionPlane?>(get: { s.kind }, set: { if let p = $0 { store.setSection(p) } })) {
                    ForEach(EngineStore.SectionPlane.allCases, id: \.self) { p in Text(p.rawValue).tag(Optional(p)) }
                }
                .pickerStyle(.segmented)
                Button { store.sectionOffsetEntry = true } label: {
                    HStack {
                        Text("Desfase").foregroundStyle(.secondary)
                        Spacer()
                        Text("\(EngineStore.num(s.offset, 2)) mm").monospacedDigit().fontWeight(.semibold)
                        Image(systemName: "keyboard").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Desfase del corte: \(EngineStore.num(s.offset, 2)) milímetros. Escribir")
                HStack {
                    Button { store.flipSection() } label: { Label("Invertir lado", systemImage: "arrow.up.arrow.down") }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button(role: .destructive) { store.endSection() } label: { Label("Quitar corte", systemImage: "xmark") }
                        .buttonStyle(.bordered)
                }
            }
            Text("Arrastra la flecha azul para desplazar el corte y las flechas curvas para inclinarlo; toca el valor que aparece para escribirlo. «Cara» lo pone paralelo a la cara plana que hayas tocado. Solo cambia la vista: el modelo no cambia.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Planos 2D

/// Planos 2D: the design's drawings, and a new one on A4, A3 or Letter.
struct DrawingsSheet: View {
    @ObservedObject var store: EngineStore
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: EngineStore.DrawingSummary?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(EngineStore.DrawingPaper.allCases) { paper in
                        Button { store.createDrawing(paper) } label: {
                            Label("Nuevo plano en \(paper.rawValue) horizontal", systemImage: "doc.badge.plus")
                        }
                    }
                    Button { store.createDrawing(.a4, portrait: true) } label: {
                        Label("Nuevo plano en A4 vertical", systemImage: "doc.badge.plus")
                    }
                } header: {
                    Text("Nuevo plano")
                } footer: {
                    Text("Con las vistas de frente, superior, lateral e isométrica del modelo, a una escala que cabe, y el cajetín. El plano se guarda con el diseño y se vuelve a dibujar cuando cambia el modelo.")
                }
                Section("Planos de este diseño") {
                    if store.drawings.isEmpty {
                        Text("Todavía no hay planos.").foregroundStyle(.secondary)
                    }
                    ForEach(store.drawings) { d in
                        Button { store.openDrawing(d) } label: {
                            HStack {
                                Label(d.name, systemImage: "doc.richtext")
                                Spacer()
                                Text(d.sheets == 1 ? "1 hoja" : "\(d.sheets) hojas").foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) { deleting = d } label: { Label("Eliminar", systemImage: "trash") }
                        }
                        .contextMenu {
                            Button(role: .destructive) { deleting = d } label: { Label("Eliminar", systemImage: "trash") }
                        }
                    }
                }
            }
            .navigationTitle("Planos 2D")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } }
            }
            .confirmationDialog("¿Eliminar «\(deleting?.name ?? "")»?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Eliminar el plano", role: .destructive) {
                    if let d = deleting { store.deleteDrawing(d) }
                    deleting = nil
                }
            } message: {
                Text("Se puede deshacer desde el diseño.")
            }
        }
        .onAppear { store.loadDrawings() }
    }
}

/// A drawing on its own screen: the sheet, the tools to pick, move views and dimension, the
/// paper and title block, and Listo back to the model.
struct DrawingScreen: View {
    @ObservedObject var store: EngineStore
    @State private var renaming = false
    @State private var newName = ""
    @State private var titleBlockOpen = false

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            ZStack(alignment: .bottom) {
                SheetPDFView(store: store)
                    .background(Color(white: 0.85))
                hint
            }
        }
        .overlay(alignment: .top) { banner }
        .alert("Nombre del plano", isPresented: $renaming) {
            TextField("Nombre", text: $newName)
            Button("Cancelar", role: .cancel) {}
            Button("Aceptar") { store.renameDrawing(newName) }
        }
        .sheet(isPresented: $titleBlockOpen) { TitleBlockSheet(store: store) }
        .sheet(item: $store.drawingShare) { item in ShareSheet(urls: item.urls).ignoresSafeArea() }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Button { store.closeDrawing() } label: { Text("Listo").fontWeight(.semibold) }
                .buttonStyle(.borderedProminent)
            Button {
                newName = store.openDrawing?.name ?? ""
                renaming = true
            } label: {
                Label(store.openDrawing?.name ?? "Plano", systemImage: "pencil").lineLimit(1)
            }
            .buttonStyle(.plain)
            .font(.headline)
            .layoutPriority(-1)
            if store.drawingBusy { ProgressView().controlSize(.small) }
            Spacer(minLength: 8)
            Picker("Herramienta", selection: $store.drawingMode) {
                ForEach(EngineStore.DrawingMode.allCases) { m in Label(m.rawValue, systemImage: m.symbol).tag(m) }
            }
            .pickerStyle(.segmented)
            .frame(minWidth: 320, maxWidth: 400)
            .onChange(of: store.drawingMode) { _, _ in store.cancelAngle() }
            if store.drawingMode == .dimension {
                Picker("Círculos", selection: $store.roundDimension) {
                    ForEach(EngineStore.RoundDimension.allCases) { r in Text(r.rawValue).tag(r) }
                }
                .pickerStyle(.menu)
                .fixedSize()
            }
            Spacer(minLength: 8)
            if store.drawingPicked != nil {
                Button(role: .destructive) { store.deleteDrawingPicked() } label: { Label("Eliminar", systemImage: "trash") }
                    .buttonStyle(.bordered)
            }
            Button { store.undoDrawing() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(store.drawingUndo.isEmpty)
                .accessibilityLabel("Deshacer en el plano")
            Menu {
                Button { store.toggleHiddenLines() } label: {
                    Label(store.drawingHidden ? "Quitar las líneas ocultas" : "Mostrar las líneas ocultas", systemImage: "square.dashed")
                }
                Divider()
                ForEach(EngineStore.DrawingPaper.allCases) { paper in
                    Button("\(paper.rawValue) horizontal") { store.setDrawingPaper(paper, portrait: false) }
                    Button("\(paper.rawValue) vertical") { store.setDrawingPaper(paper, portrait: true) }
                }
            } label: {
                Label("Hoja", systemImage: "doc")
            }
            .labelStyle(.iconOnly)
            Button { titleBlockOpen = true } label: { Label("Cajetín", systemImage: "tablecells") }
                .labelStyle(.iconOnly)
            DrawingExportMenu(store: store)
                .labelStyle(.iconOnly)
        }
        .lineLimit(1)
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var hintText: String {
        switch store.drawingMode {
        case .select: "Toca una vista o una cota para elegirla; «Eliminar» la quita. Pellizca para acercar."
        case .move: "Arrastra una vista para moverla: las que están alineadas con ella la siguen."
        case .dimension: "Toca una arista de una vista: una recta da su longitud; un círculo o arco, su radio o diámetro; el contorno de un cilindro, su diámetro."
        case .angle: store.angleFirstPending ? "Ahora toca la segunda arista, en la misma vista." : "Toca dos aristas rectas de una vista para acotar el ángulo entre ellas."
        }
    }

    private var hint: some View {
        Text(hintText)
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 18)
            .allowsHitTesting(false)
    }

    @ViewBuilder private var banner: some View {
        if let m = store.message {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(m).font(.callout).frame(maxWidth: 520, alignment: .leading)
                Button { store.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).frame(width: 40, height: 40)
            }
            .padding(.leading, 14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.top, 70)
            .task(id: m) {
                try? await Task.sleep(for: .seconds(8))
                if store.message == m { store.message = nil }
            }
        }
    }
}

/// The title block's cells, typed over their values (empty gives the value back).
struct TitleBlockSheet: View {
    @ObservedObject var store: EngineStore
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(EngineStore.titleCells, id: \.name) { cell in
                        LabeledContent(cell.label) {
                            TextField(cell.label, text: Binding(get: { values[cell.name] ?? "" }, set: { values[cell.name] = $0 }))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                } footer: {
                    Text("La escala, la masa, la hoja y las unidades salen del modelo. Deja un campo vacío para volver a su valor.")
                }
            }
            .navigationTitle("Cajetín")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Aceptar") {
                        let before = store.drawingCells
                        let changed = values.filter { before[$0.key] != $0.value }
                        if !changed.isEmpty { store.setTitleCells(changed) }
                        dismiss()
                    }
                }
            }
        }
        .onAppear { values = store.drawingCells }
    }
}

/// The sheet drawn by the engine as a PDF page: pinch and drag to look, taps pick or dimension,
/// and in «Mover vistas» a drag on a view moves it.
struct SheetPDFView: UIViewRepresentable {
    @ObservedObject var store: EngineStore

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.displayMode = .singlePage
        v.displaysPageBreaks = false
        v.autoScales = true
        v.backgroundColor = UIColor(white: 0.85, alpha: 1)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.delegate = context.coordinator
        v.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        v.addGestureRecognizer(pan)
        // The page's own scrolling waits for a view drag to decline.
        for case let scroll as UIScrollView in v.subviews { scroll.panGestureRecognizer.require(toFail: pan) }
        context.coordinator.own = [tap, pan]
        context.coordinator.dropDoubleTaps(in: v)
        context.coordinator.pdfView = v
        return v
    }

    func updateUIView(_ v: PDFView, context: Context) {
        context.coordinator.store = store
        context.coordinator.show(store.drawingPDF)
        context.coordinator.marks()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var store: EngineStore
        weak var pdfView: PDFView?
        private var shown: Data?
        private var marksOn: [PDFAnnotation] = []
        private var dragging: (id: String, rect: CGRect, start: CGPoint)?
        private var dragOffset = CGPoint.zero

        init(store: EngineStore) { self.store = store }

        /// Ours, which stay on.
        var own: [UIGestureRecognizer] = []

        /// The page's text selection and double-tap zoom would take a second tap made quickly
        /// after a first (two edges for an angle) as a double tap: the sheet isn't text to
        /// select, so only scrolling, pinching and our own gestures stay.
        func dropDoubleTaps(in view: UIView) {
            for g in view.gestureRecognizers ?? [] where !own.contains(g) {
                if view is UIScrollView, g is UIPanGestureRecognizer || g is UIPinchGestureRecognizer { continue }
                g.isEnabled = false
            }
            for sub in view.subviews { dropDoubleTaps(in: sub) }
        }

        static let ptPerMM = 72.0 / 25.4

        /// A new page keeps the zoom and place it had.
        func show(_ data: Data?) {
            guard let v = pdfView, let data, data != shown, let doc = PDFDocument(data: data) else { return }
            let first = shown == nil
            let scale = v.scaleFactor
            let dest = v.currentDestination
            shown = data
            v.document = doc
            dropDoubleTaps(in: v)
            marksOn = []
            if first {
                v.autoScales = true
            } else {
                v.autoScales = false
                v.scaleFactor = scale
                if let dest, let page = doc.page(at: 0) { v.go(to: PDFDestination(page: page, at: dest.point)) }
            }
        }

        private var page: PDFPage? { pdfView?.document?.page(at: 0) }

        private func mm(_ viewPoint: CGPoint) -> CGPoint? {
            guard let v = pdfView, let page else { return nil }
            let p = v.convert(viewPoint, to: page)
            let box = page.bounds(for: .mediaBox)
            return CGPoint(x: (p.x - box.minX) / Self.ptPerMM, y: (p.y - box.minY) / Self.ptPerMM)
        }

        private func pageRect(_ mm: CGRect) -> CGRect {
            let box = page?.bounds(for: .mediaBox) ?? .zero
            let k = Self.ptPerMM
            return CGRect(x: box.minX + mm.minX * k, y: box.minY + mm.minY * k, width: mm.width * k, height: mm.height * k)
        }

        /// The pick, and the view being dragged, outlined on the page.
        func marks() {
            guard let page else { return }
            for a in marksOn { page.removeAnnotation(a) }
            marksOn = []
            func outline(_ r: CGRect, _ colour: UIColor) {
                let a = PDFAnnotation(bounds: pageRect(r).insetBy(dx: -4, dy: -4), forType: .square, withProperties: nil)
                a.color = colour
                let border = PDFBorder()
                border.lineWidth = 2
                a.border = border
                page.addAnnotation(a)
                marksOn.append(a)
            }
            if let d = dragging {
                outline(d.rect.offsetBy(dx: dragOffset.x, dy: dragOffset.y), .systemOrange)
            } else if let p = store.drawingPicked {
                outline(p.rect, .systemBlue)
            }
        }

        private func band() -> Double {
            let scale = max(pdfView?.scaleFactor ?? 1, 0.05)
            return min(max(14 / scale / Self.ptPerMM, 0.5), 12)
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let p = mm(g.location(in: pdfView)) else { return }
            Task { @MainActor in store.drawingTap(at: p, band: band()) }
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let v = pdfView, let p = mm(g.location(in: v)) else { return }
            switch g.state {
            case .began:
                guard let view = viewUnder(p) else { return }
                dragging = (view.id, view.rect, p)
                dragOffset = .zero
            case .changed:
                guard let d = dragging else { return }
                dragOffset = CGPoint(x: p.x - d.start.x, y: p.y - d.start.y)
                marks()
            case .ended:
                if let d = dragging {
                    let c = CGPoint(x: d.rect.midX + dragOffset.x, y: d.rect.midY + dragOffset.y)
                    let id = d.id
                    Task { @MainActor in store.moveDrawingView(id, to: c) }
                }
                dragging = nil
                marks()
            default:
                dragging = nil
                marks()
            }
        }

        private func viewUnder(_ p: CGPoint) -> EngineStore.SheetObject? {
            store.drawingObjects.filter { $0.kind == "view" && $0.rect.insetBy(dx: -3, dy: -3).contains(p) }
                .min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g is UIPanGestureRecognizer else { return true }
            guard store.drawingMode == .move, let v = pdfView, let p = mm(g.location(in: v)) else { return false }
            return viewUnder(p) != nil
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            g is UITapGestureRecognizer
        }
    }
}

/// The sheet as a file for the share sheet: PDF, SVG or DXF.
struct DrawingExportMenu: View {
    @ObservedObject var store: EngineStore

    var body: some View {
        Menu {
            Button { store.exportDrawing("pdf") } label: { Label("PDF (para imprimir)", systemImage: "doc.richtext") }
            Button { store.exportDrawing("svg") } label: { Label("SVG", systemImage: "photo") }
            Button { store.exportDrawing("dxf") } label: { Label("DXF (AutoCAD y otros)", systemImage: "square.and.pencil") }
        } label: {
            Label("Exportar", systemImage: "square.and.arrow.up")
        }
    }
}

// MARK: - Imágenes de referencia

/// The reference images: the list, and one being adjusted (size, turn, opacity, place).
struct ReferenceImagePanel: View {
    @ObservedObject var store: EngineStore
    @State private var opacity = 0.5
    @State private var angle = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Imágenes de referencia", systemImage: "photo").font(.headline).lineLimit(1)
                Spacer()
                Button { store.canvasPanel = false } label: { Text("Listo").fontWeight(.semibold) }
                    .buttonStyle(.borderedProminent)
            }
            if let c = store.editedCanvas {
                editor(c)
            } else {
                list
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onAppear { load(store.editedCanvas) }
        .onChange(of: store.editedCanvas) { _, c in load(c) }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(store.canvases, id: \.id) { c in
                HStack {
                    Button { store.canvasEditing = c.id } label: {
                        Label(c.name, systemImage: "photo").lineLimit(1)
                        Spacer()
                        Text("\(EngineStore.num(c.width, 1)) mm").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .buttonStyle(.plain)
                    Button { store.editCanvas(c.id, ["visible": !c.visible]) } label: {
                        Image(systemName: c.visible ? "eye" : "eye.slash").frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(c.visible ? "Ocultar «\(c.name)»" : "Mostrar «\(c.name)»")
                }
                .padding(.vertical, 2)
            }
            Text("Toca una imagen para ajustar su tamaño, giro y opacidad.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func editor(_ c: CanvasItem) -> some View {
        HStack {
            if store.canvases.count > 1 {
                Button { store.canvasEditing = nil } label: { Image(systemName: "chevron.left").frame(width: 32, height: 32).contentShape(Rectangle()) }
                    .accessibilityLabel("Todas las imágenes")
            }
            Text(c.name).font(.subheadline).lineLimit(1)
            Spacer()
            Button { store.editCanvas(c.id, ["visible": !c.visible]) } label: {
                Image(systemName: c.visible ? "eye" : "eye.slash").frame(width: 36, height: 32).contentShape(Rectangle())
            }
            .accessibilityLabel(c.visible ? "Ocultar" : "Mostrar")
            Button { store.editCanvas(c.id, ["locked": !c.locked]) } label: {
                Image(systemName: c.locked ? "lock.fill" : "lock.open").frame(width: 36, height: 32).contentShape(Rectangle())
            }
            .accessibilityLabel(c.locked ? "Desbloquear" : "Bloquear")
        }
        // Escala: the real width of what the picture shows.
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Ancho").foregroundStyle(.secondary)
                Spacer()
                NumberButton(title: "Ancho de la imagen", value: c.width, hint: "El ancho real de lo que muestra la imagen.") { w in
                    if w > 0, abs(w - c.width) > 1e-6 { store.setCanvasWidth(c.id, w) }
                }
                .frame(width: 90)
                Text("mm").foregroundStyle(.secondary)
            }
            let tall = c.pixels.count == 2 && c.pixels[0] > 0 ? c.width * Double(c.pixels[1]) / Double(c.pixels[0]) : 0
            Text("Alto \(EngineStore.num(tall, 1)) mm, según la proporción de la imagen.").font(.caption).foregroundStyle(.secondary)
        }
        .disabled(c.locked)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Opacidad").foregroundStyle(.secondary)
                Spacer()
                NumberButton(title: "Opacidad", value: opacity * 100, unit: "%", hint: "De 5 a 100.", digits: 0) { v in
                    opacity = min(max(v / 100, 0.05), 1)
                    store.editCanvas(c.id, ["opacity": opacity])
                }
                .frame(width: 64)
                Text("%").foregroundStyle(.secondary)
            }
            Slider(value: $opacity, in: 0.05...1) { editing in
                if !editing { store.editCanvas(c.id, ["opacity": opacity]) }
            }
            .accessibilityLabel("Opacidad")
        }
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Giro").foregroundStyle(.secondary)
                Spacer()
                Button { turn(c, by: -90) } label: { Image(systemName: "rotate.left").frame(width: 36, height: 32).contentShape(Rectangle()) }
                    .accessibilityLabel("Girar 90° a la izquierda")
                Button { turn(c, by: 90) } label: { Image(systemName: "rotate.right").frame(width: 36, height: 32).contentShape(Rectangle()) }
                    .accessibilityLabel("Girar 90° a la derecha")
                NumberButton(title: "Giro de la imagen", value: angle, unit: "°") { turn(c, to: $0) }.frame(width: 64)
                Text("°").foregroundStyle(.secondary)
            }
            Slider(value: $angle, in: -180...180, step: 1) { editing in
                if !editing { store.editCanvas(c.id, ["angle": angle]) }
            }
            .accessibilityLabel("Giro")
        }
        .disabled(c.locked)
        HStack(spacing: 6) {
            Text("Centro").foregroundStyle(.secondary)
            Spacer()
            let x = c.center.first ?? 0, y = c.center.count > 1 ? c.center[1] : 0
            NumberButton(title: "Centro en x", value: x) { store.editCanvas(c.id, ["center": [$0, y]]) }.frame(width: 80)
            NumberButton(title: "Centro en y", value: y) { store.editCanvas(c.id, ["center": [x, $0]]) }.frame(width: 80)
            Text("mm").foregroundStyle(.secondary)
        }
        .disabled(c.locked)
        HStack {
            Spacer()
            Button(role: .destructive) { store.deleteCanvas(c.id) } label: { Label("Eliminar", systemImage: "trash") }
                .buttonStyle(.bordered)
                .disabled(c.locked)
        }
        Text("Para que la imagen tenga su medida real, escribe el ancho de lo que muestra. Bloquéala para que no se mueva mientras dibujas encima.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func load(_ c: CanvasItem?) {
        guard let c else { return }
        opacity = Double(c.opacity)
        angle = c.angle
    }

    private func turn(_ c: CanvasItem, by degrees: Double) { turn(c, to: angle + degrees) }

    private func turn(_ c: CanvasItem, to degrees: Double) {
        let a = degrees.remainder(dividingBy: 360)
        angle = a
        store.editCanvas(c.id, ["angle": a])
    }
}
