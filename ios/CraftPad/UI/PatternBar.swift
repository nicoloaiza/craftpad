import SwiftUI
import simd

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
            .frame(minHeight: 44)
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
            .frame(minHeight: 44)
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
                    .frame(minHeight: 44)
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
                    Image(systemName: "xmark").fontWeight(.semibold).frame(width: 44, height: 44)
                }
                .buttonStyle(.bordered)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("Cancelar")
                Button { store.commitTool() } label: {
                    Image(systemName: "checkmark").fontWeight(.semibold).frame(width: 44, height: 44)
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
            if isCircular {
                Text(isSketch ? "Arrastra el punto naranja del boceto para mover el centro de giro."
                              : "Arrastra el punto naranja para mover el centro de giro.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let problem = store.toolProblem {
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
            Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
        }
        .menuOrder(.fixed)
        .buttonStyle(.bordered)
        .accessibilityLabel("Más opciones")
    }
}
