import SwiftUI
import simd

private extension View {
    /// A single-key shortcut that can be taken off entirely (not just ignored) while a text
    /// entry or calculator owns the keyboard.
    @ViewBuilder func shortcut(_ key: KeyEquivalent, enabled: Bool) -> some View {
        if enabled { keyboardShortcut(key, modifiers: []) } else { self }
    }
}

/// The tools for the mode you are in, as icons: the left bar. Names show on Pencil hover
/// and pointer hover (`help`), and are read by VoiceOver; menus hold the rest.
struct IconRail: View {
    @ObservedObject var store: EngineStore
    @AppStorage("railShowsLabels") private var labels = false

    var body: some View {
        let keys = !store.shortcutsBlocked
        VStack(alignment: .leading, spacing: 4) {
            if store.sketch != nil {
                if !store.sketchSelection.isEmpty, store.sketchOp == nil {
                    fitted { SketchSelectionTools(store: store) }
                } else {
                    fitted { sketchTools(keys: keys) }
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
                fitted { mainTools(keys: keys) }
            }
            RailDivider()
            RailLabelsToggle(shown: $labels)
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .environment(\.railLabels, labels)
    }

    /// All of it when it fits; else it scrolls. On a short screen (an 11-inch iPad on its side)
    /// a taller bar would push itself and the view cube up over the toolbar.
    private func fitted<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let tools = content()
        return ViewThatFits(in: .vertical) {
            tools
            // The scroll clips what reaches past it, so a name on hover shows inside the row.
            // The indicator flashes: the last icon may end right at the edge, with more below.
            ScrollView(.vertical) { tools }
                .scrollIndicatorsFlash(onAppear: true)
                .fixedSize(horizontal: true, vertical: false)
                .environment(\.inFlyout, true)
        }
    }

    private func mainTools(keys: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
struct RailLabelsKey: EnvironmentKey { static let defaultValue = false }
struct InFlyoutKey: EnvironmentKey { static let defaultValue = false }
struct InPopoverKey: EnvironmentKey { static let defaultValue = false }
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
        .buttonStyle(PressWatchingStyle(changed: pressChanged))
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
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Held for 0.45 s: the name shows, and letting go does not run the tool.
    private func pressChanged(_ down: Bool) {
        guard !labels, !inPopover else { return }
        if down {
            hoverTask?.cancel()
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                if Task.isCancelled { return }
                pressedForTip = true
                if inFlyout { tip = true } else { withAnimation(.easeOut(duration: 0.12)) { tip = true } }
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { tip = false }
            }
        } else if pressedForTip {
            // After the button's own action, which looks at it.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                pressedForTip = false
            }
        } else {
            hoverTask?.cancel()
        }
    }
}

/// A plain button that tells when it is pressed and let go. A long-press gesture on the button
/// would keep the scroll view it is in from scrolling; this does not.
struct PressWatchingStyle: ButtonStyle {
    let changed: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .onChange(of: configuration.isPressed) { _, down in changed(down) }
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

/// A rail icon whose choices open to its right, as a column of icons with their names, and
/// close once one is picked.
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

/// The left bar's single «Patrón» entry: Lineal and Circular open to its right.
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
