import SwiftUI

/// The feature history. Tap a row to select it (a sketch lights up in the model and can be
/// extruded or edited); swipe or long-press for suppress and delete.
struct TimelineSidebar: View {
    @ObservedObject var store: EngineStore
    /// Picking operations to put in a folder.
    @Binding var picking: Bool
    @State private var picked: Set<UInt64> = []
    @State private var folded: Set<String> = []

    /// A row of the list: a folder's header (where its first operation is), or an operation.
    private enum Row: Identifiable {
        case group(TimelineGroupItem, count: Int)
        case item(TimelineItem, index: Int, inGroup: Bool)
        var id: String {
            switch self {
            case .group(let g, _): "g\(g.id)"
            case .item(let i, _, _): "f\(i.id)"
            }
        }
    }

    private var rows: [Row] {
        var out: [Row] = []
        var shown: Set<String> = []
        for (index, item) in store.timeline.enumerated() {
            if let g = store.groupOf(item.id) {
                if !shown.contains(g.id) {
                    shown.insert(g.id)
                    out.append(.group(g, count: store.features(in: g).count))
                }
                if !folded.contains(g.id) { out.append(.item(item, index: index, inGroup: true)) }
            } else {
                out.append(.item(item, index: index, inGroup: false))
            }
        }
        return out
    }

    var body: some View {
        List {
            if store.timeline.isEmpty {
                ContentUnavailableView("Sin operaciones", systemImage: "cube",
                                       description: Text("Cada boceto y cada operación aparece aquí, en orden."))
            }
            ForEach(rows) { row in
                switch row {
                case .group(let g, let count): groupRow(g, count: count)
                case .item(let item, let index, let inGroup): itemRow(item, index: index, inGroup: inGroup)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            if picking {
                HStack {
                    Button("Cancelar") { picking = false; picked = [] }
                    Spacer()
                    Button("Agrupar (\(picked.count))") {
                        let ids = Array(picked)
                        store.formulaEntry = EngineStore.FormulaEntry(
                            title: "Nuevo grupo", message: "Un nombre para el grupo (puedes dejarlo vacío).",
                            initial: "Grupo") { _, name, _ in store.groupFeatures(ids, name: name) }
                        picking = false
                        picked = []
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(picked.isEmpty)
                }
                .padding(10)
                .background(.regularMaterial)
            }
        }
    }

    @ViewBuilder private func groupRow(_ g: TimelineGroupItem, count: Int) -> some View {
        let isFolded = folded.contains(g.id)
        let suppressed = store.groupSuppressed(g)
        Button {
            if isFolded { folded.remove(g.id) } else { folded.insert(g.id) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                    .font(.caption.weight(.semibold)).frame(width: 14).foregroundStyle(.secondary)
                Image(systemName: isFolded ? "folder" : "folder.fill")
                    .foregroundStyle(suppressed ? Color.secondary : Color.accentColor)
                Text(g.name).fontWeight(.semibold).strikethrough(suppressed)
                Spacer()
                Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Grupo \(g.name), \(count) operaciones, \(isFolded ? "plegado" : "desplegado")")
        .swipeActions(edge: .trailing) {
            Button { store.ungroup(g) } label: { Label("Desagrupar", systemImage: "folder.badge.minus") }
                .tint(.orange)
            Button { rename(g) } label: { Label("Renombrar", systemImage: "pencil") }
                .tint(.blue)
        }
        .contextMenu {
            Button { rename(g) } label: { Label("Renombrar grupo", systemImage: "pencil") }
            Button { store.setGroupSuppressed(g, !suppressed) } label: {
                Label(suppressed ? "Activar el grupo" : "Suprimir el grupo", systemImage: suppressed ? "eye" : "eye.slash")
            }
            Button { store.ungroup(g) } label: { Label("Desagrupar", systemImage: "folder.badge.minus") }
        }
    }

    private func rename(_ g: TimelineGroupItem) {
        store.formulaEntry = EngineStore.FormulaEntry(title: "Renombrar grupo", message: "El nombre nuevo del grupo.",
                                                      initial: g.name) { _, name, _ in store.renameGroup(g, to: name) }
    }

    @ViewBuilder private func itemRow(_ item: TimelineItem, index: Int, inGroup: Bool) -> some View {
        Button {
            if picking {
                if picked.contains(item.id) { picked.remove(item.id) } else { picked.insert(item.id) }
            } else if store.canEdit(item) {
                // An operation opens for editing; a sketch is selected (and can be opened).
                store.beginEdit(item)
            } else {
                store.select(item)
            }
        } label: {
            HStack(spacing: 8) {
                if picking {
                    Image(systemName: picked.contains(item.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(picked.contains(item.id) ? Color.accentColor : .secondary)
                }
                row(item, index: index)
            }
            .padding(.leading, inGroup ? 18 : 0)
        }
        .buttonStyle(.plain)
        .listRowBackground(store.isSelected(item) ? Color.accentColor.opacity(0.15) : nil)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { store.delete(item) } label: { Label("Eliminar", systemImage: "trash") }
            Button { store.setSuppressed(item, !item.suppressed) } label: {
                Label(item.suppressed ? "Activar" : "Suprimir", systemImage: item.suppressed ? "eye" : "eye.slash")
            }
            .tint(.gray)
        }
        .contextMenu { menu(item) }
    }

    private func row(_ item: TimelineItem, index: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(for: item.kind))
                .frame(width: 28)
                .foregroundStyle(item.suppressed ? Color.secondary : Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).strikethrough(item.suppressed)
                Text(Self.label(for: item.kind)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if store.sketch?.id == item.id {
                Text("editando").font(.caption2.weight(.semibold)).foregroundStyle(.blue)
            }
            Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func menu(_ item: TimelineItem) -> some View {
        if item.kind == "Sketch", let layer = store.sketchLayers.first(where: { $0.id == item.id }) {
            Button {
                store.selection = [.sketch(id: item.id, name: item.name)]
                store.open(.extrude)
            } label: { Label("Extruir", systemImage: "square.stack.3d.up") }
            Button { store.edit(layer) } label: { Label("Editar boceto", systemImage: "pencil") }
        }
        if store.canEdit(item) {
            Button { store.beginEdit(item) } label: { Label("Editar", systemImage: "slider.horizontal.3") }
        }
        Button { store.setSuppressed(item, !item.suppressed) } label: {
            Label(item.suppressed ? "Activar" : "Suprimir", systemImage: item.suppressed ? "eye" : "eye.slash")
        }
        Button(role: .destructive) { store.delete(item) } label: { Label("Eliminar", systemImage: "trash") }
    }

    /// Spanish names for SolidCraft's feature types; anything else keeps its own.
    private static func label(for kind: String) -> String {
        switch kind {
        case "Sketch": "Boceto"
        case "Extrude": "Extrusión"
        case "Fillet": "Redondeo"
        case "Chamfer": "Chaflán"
        case "Revolve": "Revolución"
        case "Hole": "Agujero"
        case "Shell": "Vaciado"
        case "BoxFeature": "Caja"
        case "CylinderFeature": "Cilindro"
        case "ConeFeature": "Cono"
        case "SphereFeature": "Esfera"
        case "TorusFeature": "Toroide"
        case "ConstructionPlane": "Plano de construcción"
        case "ConstructionAxis": "Eje de construcción"
        case "ConstructionPoint": "Punto de construcción"
        case "SweepFeature": "Barrido"
        case "LoftFeature": "Recubrir"
        case "SplitBodyFeature": "Dividir cuerpo"
        case "SplitFaceFeature": "Dividir cara"
        case "ReplaceFaceFeature": "Reemplazar cara"
        case "AlignFeature": "Alinear"
        case "DraftFeature": "Desmoldeo"
        case "HoleFeature": "Agujero"
        case "ThreadFeature": "Rosca"
        default: kind
        }
    }

    /// SF Symbols for SolidCraft's feature types. Anything else gets a generic cube.
    private static func symbol(for kind: String) -> String {
        switch kind {
        case let k where k.contains("Sketch"): "pencil.and.outline"
        case let k where k.contains("Extrude"): "square.stack.3d.up"
        case let k where k.contains("Revolve"): "arrow.triangle.2.circlepath"
        case let k where k.contains("Fillet"): "rectangle.roundedtop"
        case let k where k.contains("Chamfer"): "pentagon"
        case "BoxFeature": "cube"
        case "CylinderFeature": "cylinder"
        case "ConeFeature": "cone"
        case "SphereFeature": "globe"
        case "TorusFeature": "smallcircle.circle"
        case "ConstructionPlane": "square.3.layers.3d"
        case "ConstructionAxis": "line.diagonal"
        case "ConstructionPoint": "smallcircle.filled.circle"
        case "SweepFeature": "point.topleft.down.to.point.bottomright.curvepath"
        case "LoftFeature": "square.stack.3d.forward.dottedline"
        case "SplitBodyFeature": "rectangle.split.2x1"
        case "SplitFaceFeature": "rectangle.split.1x2"
        case "ReplaceFaceFeature": "rectangle.2.swap"
        case "AlignFeature": "align.horizontal.center"
        case "DraftFeature": "trapezoid.and.line.vertical"
        case "HoleFeature": "circle.circle"
        case "ThreadFeature": "screwdriver"
        case let k where k.contains("Hole"): "circle.circle"
        case let k where k.contains("Shell"): "cube.transparent"
        case let k where k.contains("Pattern"): "square.grid.3x3"
        case let k where k.contains("Mirror"): "arrow.left.and.right.righttriangle.left.righttriangle.right"
        default: "cube"
        }
    }
}

/// The design's elements, as Shapr3D's left list: sketches and bodies, each with its eye. Tap
/// to select it in the model; the eye hides or shows it.
struct ElementsSidebar: View {
    @ObservedObject var store: EngineStore
    /// Hides the list so the tool's panel and the model can be reached (in portrait the list
    /// covers the model, and a tap outside it only closes it).
    var closeForTool: () -> Void = {}
    @State private var query = ""
    /// The row being renamed (a body's name, or "sketch:<id>") and the name typed so far.
    @State private var renaming: String?
    @State private var draft = ""
    @FocusState private var nameFocused: Bool
    /// The body groups shown folded.
    @State private var foldedGroups = Set<String>()

    var body: some View {
        List {
            if store.sketchLayers.isEmpty && store.bodyList.isEmpty {
                ContentUnavailableView("Diseño vacío", systemImage: "cube",
                                       description: Text("Los bocetos y cuerpos que crees aparecen aquí."))
            }
            let picked = store.selection.compactMap { s -> String? in if case .body(let b) = s { b } else { nil } }
            if !picked.isEmpty { Section { actions(picked) } }
            let sketches = store.sketchLayers.filter { matches($0.name) }
            if !sketches.isEmpty {
                Section("Bocetos") {
                    ForEach(sketches) { layer in
                        let key = "sketch:\(layer.id)"
                        row(name: layer.name, key: key, symbol: "pencil.and.outline", visible: layer.visible,
                            selected: store.selection.contains { $0.sketchID == layer.id },
                            toggle: { store.setSketchVisible(layer.id, !layer.visible) },
                            commit: { store.renameSketch(layer.id, to: $0) }) {
                            store.contextPoint = CGPoint(x: 140, y: 240)
                            store.selection = [.sketch(id: layer.id, name: layer.name)]
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                if let item = store.timeline.first(where: { $0.id == layer.id }) { store.delete(item) }
                            } label: { Label("Eliminar", systemImage: "trash") }
                            Button { startRenaming(key, layer.name) } label: { Label("Renombrar", systemImage: "pencil") }
                                .tint(.blue)
                        }
                        .contextMenu {
                            Button { store.edit(layer) } label: { Label("Editar boceto", systemImage: "pencil.and.outline") }
                            Button { startRenaming(key, layer.name) } label: { Label("Renombrar", systemImage: "pencil") }
                            Button(role: .destructive) {
                                if let item = store.timeline.first(where: { $0.id == layer.id }) { store.delete(item) }
                            } label: { Label("Eliminar", systemImage: "trash") }
                        }
                    }
                }
            }
            let visibleByName = Dictionary(store.bodyList.map { ($0.name, $0.visible) }, uniquingKeysWith: { a, _ in a })
            let rows = bodyRows()
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { r in
                        switch r {
                        case .group(let g, let depth):
                            groupRow(g, depth: depth)
                        case .body(let name, let group, let depth):
                            bodyRow(name, group: group, depth: depth, visible: visibleByName[name] ?? true, picked: picked)
                        }
                    }
                } header: {
                    Text("Cuerpos")
                } footer: {
                    Text("Toca varios cuerpos para seleccionarlos juntos; desliza a la izquierda para renombrar o eliminar. Mantén pulsado un cuerpo para subirlo, bajarlo, aislarlo o moverlo a un grupo.")
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $query, placement: .sidebar, prompt: "Buscar elementos")
    }

    /// The bodies' rows: in the list's order with their groups, or, while searching, the bodies
    /// whose name matches, without groups.
    private func bodyRows() -> [EngineStore.BodyRow] {
        let all = store.bodyRows
        if !query.isEmpty {
            return all.compactMap { r in
                if case .body(let name, _, _) = r, matches(name) { return .body(name, group: nil, depth: 0) }
                return nil
            }
        }
        // Folded groups hide what they hold, nested groups included.
        var out: [EngineStore.BodyRow] = []
        var hiddenBelow: Int?
        for r in all {
            let depth: Int
            switch r {
            case .group(_, let d): depth = d
            case .body(_, _, let d): depth = d
            }
            if let h = hiddenBelow {
                if depth > h { continue }
                hiddenBelow = nil
            }
            out.append(r)
            if case .group(let g, let d) = r, foldedGroups.contains(g.id) { hiddenBelow = d }
        }
        return out
    }

    private func groupRow(_ g: BodyGroupItem, depth: Int) -> some View {
        let folded = foldedGroups.contains(g.id)
        let names = store.bodies(in: g)
        let shown = names.contains { n in store.bodyList.first { $0.name == n }?.visible ?? true }
        return HStack(spacing: 10) {
            Button {
                if folded { foldedGroups.remove(g.id) } else { foldedGroups.insert(g.id) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: folded ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12)
                    Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                    Text(g.name).fontWeight(.semibold)
                    Spacer()
                    Text("\(names.count)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { store.setBodyGroupVisible(g, !shown) } label: {
                Image(systemName: shown ? "eye" : "eye.slash").foregroundStyle(shown ? Color.accentColor : Color.secondary)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(shown ? "Ocultar el grupo \(g.name)" : "Mostrar el grupo \(g.name)")
        }
        .padding(.leading, CGFloat(depth) * 16)
        .frame(minHeight: 40)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Grupo \(g.name), \(names.count) cuerpos, \(folded ? "plegado" : "desplegado")")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button { store.ungroupBodies(g) } label: { Label("Desagrupar", systemImage: "folder.badge.minus") }
            Button { renameGroup(g) } label: { Label("Renombrar", systemImage: "pencil") }.tint(.blue)
        }
        .contextMenu {
            Button { renameGroup(g) } label: { Label("Renombrar grupo", systemImage: "pencil") }
            Button { store.selection = names.map { .body(name: $0) } } label: { Label("Seleccionar sus cuerpos", systemImage: "checkmark.circle") }
            Button { store.isolate(names) } label: { Label("Aislar el grupo", systemImage: "scope") }
            Button { store.setBodyGroupVisible(g, !shown) } label: {
                Label(shown ? "Ocultar el grupo" : "Mostrar el grupo", systemImage: shown ? "eye.slash" : "eye")
            }
            moveButtons("#" + g.id)
            Button { store.ungroupBodies(g) } label: { Label("Desagrupar", systemImage: "folder.badge.minus") }
        }
    }

    private func bodyRow(_ name: String, group: String?, depth: Int, visible: Bool, picked: [String]) -> some View {
        row(name: name, key: name, symbol: "cube.fill", visible: visible,
            selected: picked.contains(name),
            toggle: { store.setBodyVisible(name, !visible) },
            commit: { store.renameBody(name, to: $0) }) {
            store.contextPoint = CGPoint(x: 140, y: 240)
            store.toggleBodyInSelection(name)
        }
        .padding(.leading, CGFloat(depth) * 16)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                store.selection = [.body(name: name)]
                store.deleteSelection()
            } label: { Label("Eliminar", systemImage: "trash") }
            Button { startRenaming(name, name) } label: { Label("Renombrar", systemImage: "pencil") }
                .tint(.blue)
        }
        .contextMenu {
            Button { startRenaming(name, name) } label: { Label("Renombrar", systemImage: "pencil") }
            Button { store.isolate([name]) } label: { Label("Aislar", systemImage: "scope") }
            moveButtons(name)
            let others = store.bodyBrowser.groups.filter { $0.id != group }
            if !others.isEmpty {
                Menu {
                    ForEach(others, id: \.id) { g in
                        Button(g.name) { store.moveBody(name, into: g) }
                    }
                } label: { Label("Mover a un grupo", systemImage: "folder") }
            }
            if group != nil {
                Button { store.moveBodyOutOfGroup(name) } label: { Label("Sacar del grupo", systemImage: "folder.badge.minus") }
            }
            Button {
                newGroup([name])
            } label: { Label("Nuevo grupo con este cuerpo", systemImage: "folder.badge.plus") }
            Button(role: .destructive) {
                store.selection = [.body(name: name)]
                store.deleteSelection()
            } label: { Label("Eliminar", systemImage: "trash") }
        }
    }

    @ViewBuilder private func moveButtons(_ key: String) -> some View {
        if query.isEmpty {
            if store.canMoveEntry(key, up: true) {
                Button { store.moveEntry(key, up: true) } label: { Label("Subir", systemImage: "arrow.up") }
            }
            if store.canMoveEntry(key, up: false) {
                Button { store.moveEntry(key, up: false) } label: { Label("Bajar", systemImage: "arrow.down") }
            }
        }
    }

    private func renameGroup(_ g: BodyGroupItem) {
        store.formulaEntry = .init(title: "Renombrar grupo", message: "El nuevo nombre de «\(g.name)».",
                                   name: nil, initial: g.name) { _, text, _ in store.renameBodyGroup(g, to: text) }
    }

    private func newGroup(_ names: [String]) {
        store.formulaEntry = .init(title: "Nuevo grupo", message: "Un nombre para el grupo de \(names.count == 1 ? "«\(names[0])»" : "\(names.count) cuerpos").",
                                   name: nil, initial: "Grupo") { _, text, _ in store.groupBodies(names, name: text) }
    }

    /// What the selected bodies can do, all at once: the first one picked is the one that stays
    /// in Unión, Restar and Intersecar.
    private func actions(_ picked: [String]) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(picked.count == 1 ? "1 cuerpo seleccionado" : "\(picked.count) cuerpos seleccionados").font(.subheadline.weight(.semibold))
                Text(picked.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Menu {
                if picked.count >= 2 {
                    Section("Combinar (se queda «\(picked[0])»)") {
                        Button { closeForTool(); store.open(.union) } label: { Label("Unión", systemImage: ToolKind.union.symbol) }
                        Button { closeForTool(); store.open(.subtract) } label: { Label("Restar", systemImage: ToolKind.subtract.symbol) }
                        Button { closeForTool(); store.open(.intersect) } label: { Label("Intersecar", systemImage: ToolKind.intersect.symbol) }
                    }
                }
                Section {
                    ForEach([ToolKind.move, .rotate, .scale, .mirror, .patternLinear, .patternCircular]) { kind in
                        Button { closeForTool(); store.open(kind) } label: { Label(kind.title, systemImage: kind.symbol) }
                    }
                    if picked.count == 1 {
                        Button { closeForTool(); store.open(.splitBody) } label: { Label(ToolKind.splitBody.title, systemImage: ToolKind.splitBody.symbol) }
                    }
                }
                Section {
                    Button { store.isolate(picked) } label: { Label("Aislar", systemImage: "scope") }
                    Button { newGroup(picked) } label: { Label("Agrupar", systemImage: "folder.badge.plus") }
                    Button { store.setSelectedBodiesVisible(false) } label: { Label("Ocultar", systemImage: "eye.slash") }
                    Button { store.setSelectedBodiesVisible(true) } label: { Label("Mostrar", systemImage: "eye") }
                    if picked.count == 1 {
                        Button { startRenaming(picked[0], picked[0]) } label: { Label("Renombrar", systemImage: "pencil") }
                    }
                    Button(role: .destructive) { store.deleteSelection() } label: { Label("Eliminar", systemImage: "trash") }
                }
                Button { store.selection = [] } label: { Label("Quitar selección", systemImage: "xmark.circle") }
            } label: {
                Label("Acciones", systemImage: "ellipsis.circle").labelStyle(.iconOnly).font(.title2)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Acciones de la selección")
        }
    }

    private func startRenaming(_ key: String, _ name: String) {
        draft = name
        renaming = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { nameFocused = true }
    }

    private func finishRenaming(_ commit: (String) -> Void) {
        guard renaming != nil else { return }
        let text = draft
        renaming = nil
        commit(text)
    }

    private func matches(_ name: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query)
    }

    private func row(name: String, key: String, symbol: String, visible: Bool, selected: Bool,
                     toggle: @escaping () -> Void, commit: @escaping (String) -> Void,
                     select: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            if renaming == key {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 24)
                TextField("Nombre", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .submitLabel(.done)
                    .autocorrectionDisabled()
                    .onSubmit { finishRenaming(commit) }
                    .onKeyPress(.escape) { renaming = nil; return .handled }
                    .onChange(of: nameFocused) { _, focused in
                        if !focused, renaming == key { finishRenaming(commit) }
                    }
                    .frame(minHeight: 40)
            } else {
                Button(action: select) {
                    HStack(spacing: 10) {
                        Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 24)
                        Text(name).foregroundStyle(visible ? Color.primary : Color.secondary)
                        Spacer()
                        if selected { Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Color.accentColor) }
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button(action: toggle) {
                Image(systemName: visible ? "eye" : "eye.slash")
                    .foregroundStyle(visible ? Color.secondary : Color(.tertiaryLabel))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(visible ? "Ocultar \(name)" : "Mostrar \(name)")
        }
        .listRowBackground(selected ? Color.accentColor.opacity(0.15) : nil)
    }
}
