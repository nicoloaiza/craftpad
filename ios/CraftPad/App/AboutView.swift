import SwiftUI

/// The licence texts the app carries: SolidCraft's come from the engine it is built with, the rest
/// from the bundle.
enum LicenceDocument: String, CaseIterable, Identifiable {
    case craftPad, craftPadLibraries
    case solidCraftNotice, solidCraftMIT, solidCraftApache, solidCraftLibraries

    static let own: [Self] = [.craftPad, .craftPadLibraries]
    static let solidCraft: [Self] = [.solidCraftNotice, .solidCraftMIT, .solidCraftApache, .solidCraftLibraries]

    var id: Self { self }

    var title: String {
        switch self {
        case .craftPad: "Licencia de CraftPad (MIT)"
        case .craftPadLibraries: "Bibliotecas de CraftPad"
        case .solidCraftNotice: "Avisos (NOTICE)"
        case .solidCraftMIT: "Licencia MIT"
        case .solidCraftApache: "Licencia Apache 2.0"
        case .solidCraftLibraries: "Bibliotecas y fuentes de SolidCraft"
        }
    }

    var text: String {
        switch self {
        case .craftPad: Self.bundled("LICENSE-MIT", nil)
        case .craftPadLibraries: Self.bundled("THIRD-PARTY-CRAFTPAD", "txt")
        case .solidCraftNotice: engineLicences().notice
        case .solidCraftMIT: engineLicences().mit
        case .solidCraftApache: engineLicences().apache
        case .solidCraftLibraries: engineLicences().thirdParty
        }
    }

    private static func bundled(_ name: String, _ ext: String?) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("CraftPad", value: version)
                    LabeledContent("Motor SolidCraft", value: engineVersion())
                } footer: {
                    Text("CraftPad es un cliente no oficial de SolidCraft. No está afiliado a sus mantenedores ni cuenta con su respaldo.")
                }
                Section("CraftPad") { links(LicenceDocument.own) }
                Section("SolidCraft") { links(LicenceDocument.solidCraft) }
                Section("Código fuente") {
                    Link("CraftPad", destination: URL(string: "https://github.com/nicoloaiza/craftpad")!)
                    Link("SolidCraft", destination: URL(string: "https://github.com/tangency-labs/solidcraft")!)
                    Link("UniFFI (MPL-2.0)", destination: URL(string: "https://github.com/mozilla/uniffi-rs")!)
                }
            }
            .navigationTitle("Acerca de")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: LicenceDocument.self) { LicenceTextView(document: $0) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } }
            }
        }
    }

    private func links(_ documents: [LicenceDocument]) -> some View {
        ForEach(documents) { NavigationLink($0.title, value: $0) }
    }
}

private struct LicenceTextView: View {
    let document: LicenceDocument
    @State private var blocks: [String]?

    var body: some View {
        Group {
            if let blocks { LongText(blocks: blocks) } else { ProgressView() }
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let document = document
            blocks = await Task.detached { document.text.lineBlocks(of: 40) }.value
        }
    }
}

/// The text in blocks, laid out as they scroll in. One `Text` would lay out the whole megabyte of
/// licences at once, and a `UITextView` that long hangs the app when VoiceOver reads the screen.
private struct LongText: View {
    let blocks: [String]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(blocks.indices, id: \.self) { index in
                    Text(verbatim: blocks[index])
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
        }
    }
}

extension String {
    /// The text cut every `count` lines; joining the blocks with a line break gives it back.
    func lineBlocks(of count: Int) -> [String] {
        let lines = split(separator: "\n", omittingEmptySubsequences: false)
        return stride(from: 0, to: lines.count, by: count).map {
            lines[$0..<Swift.min($0 + count, lines.count)].joined(separator: "\n")
        }
    }
}
