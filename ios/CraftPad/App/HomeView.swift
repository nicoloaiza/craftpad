import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// Why a library operation was refused, with a message ready to show.
private struct LibraryMessage: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// One project file or folder in the library list.
struct LibraryItem: Identifiable, Hashable {
    let url: URL
    /// Project files show their name without the extension; folders their own name.
    let name: String
    let isFolder: Bool
    let modified: Date?
    let size: Int64?

    var id: URL { url }
}

/// The projects in the app's Documents folder: files (`.sc` and older SolidCraft formats) and
/// folders. The list is per folder; recent projects are the files of the folder, newest first.
@MainActor
final class DocumentLibrary: ObservableObject {
    nonisolated static let designExtensions: Set<String> = ["sc", "solidcraft", "scprt", "scasm"]

    let root: URL
    @Published private(set) var currentFolder: URL
    @Published private(set) var items: [LibraryItem] = []

    init() {
        let fm = FileManager.default
        var documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        documents = documents.standardizedFileURL
        try? fm.createDirectory(at: documents, withIntermediateDirectories: true)
        root = documents
        currentFolder = documents
        reload()
        loadTrash()
    }

    var isAtRoot: Bool { currentFolder.standardizedFileURL == root.standardizedFileURL }
    var folders: [LibraryItem] { items.filter(\.isFolder) }
    var projects: [LibraryItem] { items.filter { !$0.isFolder } }

    func reload() {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
        var found: [LibraryItem] = []
        let urls = (try? FileManager.default.contentsOfDirectory(at: currentFolder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        for url in urls {
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }
            let values = try? url.resourceValues(forKeys: keys)
            let isFolder = values?.isDirectory ?? false
            let ext = url.pathExtension.lowercased()
            if isFolder {
                found.append(LibraryItem(url: url, name: name, isFolder: true,
                                         modified: values?.contentModificationDate, size: nil))
            } else if Self.designExtensions.contains(ext) {
                let base = url.deletingPathExtension().lastPathComponent
                found.append(LibraryItem(url: url, name: base.isEmpty ? name : base, isFolder: false,
                                         modified: values?.contentModificationDate,
                                         size: values?.fileSize.map(Int64.init)))
            }
        }
        let folders = found.filter(\.isFolder).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let projects = found.filter { !$0.isFolder }.sorted {
            switch ($0.modified, $1.modified) {
            case let (a?, b?) where a != b: return a > b
            default: return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        items = folders + projects
    }

    func enter(_ folder: URL) {
        guard folder.standardizedFileURL != currentFolder.standardizedFileURL else { return }
        currentFolder = folder.standardizedFileURL
        reload()
    }

    func goUp() {
        guard !isAtRoot else { return }
        let parent = currentFolder.deletingLastPathComponent().standardizedFileURL
        currentFolder = parent.path.hasPrefix(root.path) ? parent : root
        reload()
    }

    @discardableResult
    func createFolder(named raw: String) -> Result<URL, Error> {
        let name = Self.sanitized(raw)
        guard !name.isEmpty else { return .failure(LibraryMessage(message: "Escribe un nombre para la carpeta.")) }
        let url = currentFolder.appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            return .failure(LibraryMessage(message: "Ya existe una carpeta con ese nombre."))
        }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            reload()
            return .success(url)
        } catch {
            return .failure(error)
        }
    }

    @discardableResult
    func rename(_ item: LibraryItem, to raw: String) -> Result<URL, Error> {
        let cleaned = Self.sanitized(raw)
        guard !cleaned.isEmpty else { return .failure(LibraryMessage(message: "Escribe un nombre.")) }
        let ext = item.isFolder ? "" : item.url.pathExtension
        var base = cleaned
        if !item.isFolder, !ext.isEmpty, base.lowercased().hasSuffix(".\(ext.lowercased())") {
            base = String(base.dropLast(ext.count + 1))
        }
        guard !base.isEmpty else { return .failure(LibraryMessage(message: "Escribe un nombre.")) }
        var destination = item.url.deletingLastPathComponent().appendingPathComponent(base)
        if !item.isFolder, !ext.isEmpty { destination = destination.appendingPathExtension(ext) }
        if destination.standardizedFileURL == item.url.standardizedFileURL { return .success(destination) }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            return .failure(LibraryMessage(message: "Ya existe un elemento con ese nombre."))
        }
        do {
            try FileManager.default.moveItem(at: item.url, to: destination)
            reload()
            return .success(destination)
        } catch {
            return .failure(error)
        }
    }

    /// Moves the files/folders given to the trash; returns one message per item that could not
    /// be moved.
    func delete(_ urls: [URL]) -> [String] {
        var errors: [String] = []
        let fm = FileManager.default
        for url in urls {
            do {
                let entry = trashRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: entry, withIntermediateDirectories: true)
                let origin = Self.relativePath(of: url.deletingLastPathComponent(), in: root)
                let note = ["origin": origin, "deleted": ISO8601DateFormatter().string(from: Date())]
                try JSONSerialization.data(withJSONObject: note).write(to: entry.appendingPathComponent(Self.trashNote))
                try fm.moveItem(at: url, to: entry.appendingPathComponent(url.lastPathComponent))
            } catch {
                errors.append("«\(url.lastPathComponent)»: \(error.localizedDescription)")
            }
        }
        reload()
        loadTrash()
        return errors
    }

    // MARK: - Trash

    /// A project or folder in the trash, with where it was and when it went.
    struct TrashItem: Identifiable, Hashable {
        let entry: URL
        let item: URL
        let name: String
        let isFolder: Bool
        let origin: String
        let deleted: Date
        var id: URL { entry }
    }

    /// How long the trash keeps what is put in it.
    nonisolated static let trashDays = 30
    private nonisolated static let trashNote = "papelera.json"
    /// Hidden, so neither the list nor the Files app shows it.
    var trashRoot: URL { root.appendingPathComponent(".Papelera", isDirectory: true) }
    @Published private(set) var trash: [TrashItem] = []

    /// Reads the trash, emptying what is older than `trashDays` first.
    func loadTrash() {
        let fm = FileManager.default
        var found: [TrashItem] = []
        let entries = (try? fm.contentsOfDirectory(at: trashRoot, includingPropertiesForKeys: nil)) ?? []
        let limit = Date().addingTimeInterval(-Double(Self.trashDays) * 86_400)
        for entry in entries {
            let data = try? Data(contentsOf: entry.appendingPathComponent(Self.trashNote))
            let note = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
            let deleted = note["deleted"].flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
            let content = ((try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { $0.lastPathComponent != Self.trashNote }
            guard let item = content.first else {
                try? fm.removeItem(at: entry)
                continue
            }
            if deleted < limit {
                try? fm.removeItem(at: entry)
                continue
            }
            let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let base = item.deletingPathExtension().lastPathComponent
            found.append(TrashItem(entry: entry, item: item, name: isFolder ? item.lastPathComponent : (base.isEmpty ? item.lastPathComponent : base),
                                   isFolder: isFolder, origin: note["origin"] ?? "", deleted: deleted))
        }
        trash = found.sorted { $0.deleted > $1.deleted }
    }

    /// Puts trashed items back where they were (or at the top when that folder is gone), under
    /// a free name.
    func restore(_ items: [TrashItem]) -> [String] {
        let fm = FileManager.default
        var errors: [String] = []
        for t in items {
            var folder = t.origin.isEmpty ? root : root.appendingPathComponent(t.origin, isDirectory: true)
            var isDir: ObjCBool = false
            if !fm.fileExists(atPath: folder.path, isDirectory: &isDir) || !isDir.boolValue { folder = root }
            let ext = t.item.pathExtension
            let destination: URL
            if t.isFolder {
                var url = folder.appendingPathComponent(t.item.lastPathComponent, isDirectory: true)
                var n = 2
                while fm.fileExists(atPath: url.path) {
                    url = folder.appendingPathComponent("\(t.item.lastPathComponent) \(n)", isDirectory: true)
                    n += 1
                }
                destination = url
            } else {
                destination = Self.uniqueURL(base: t.item.deletingPathExtension().lastPathComponent, ext: ext, in: folder)
            }
            do {
                try fm.moveItem(at: t.item, to: destination)
                try? fm.removeItem(at: t.entry)
            } catch {
                errors.append("«\(t.name)»: \(error.localizedDescription)")
            }
        }
        reload()
        loadTrash()
        return errors
    }

    /// Deletes trashed items for good.
    func purge(_ items: [TrashItem]) -> [String] {
        var errors: [String] = []
        for t in items {
            do { try FileManager.default.removeItem(at: t.entry) } catch {
                errors.append("«\(t.name)»: \(error.localizedDescription)")
            }
        }
        loadTrash()
        return errors
    }

    nonisolated static func relativePath(of folder: URL, in root: URL) -> String {
        let f = folder.standardizedFileURL.path, r = root.standardizedFileURL.path
        guard f.hasPrefix(r) else { return "" }
        return String(f.dropFirst(r.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Copies the picked files into the current folder, off the main thread.
    func importProjects(from urls: [URL], completion: @escaping @MainActor ([String]) -> Void) {
        let folder = currentFolder
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var errors: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let ext = url.pathExtension.lowercased()
                guard DocumentLibrary.designExtensions.contains(ext) else {
                    errors.append("«\(url.lastPathComponent)» no es un proyecto de CraftPad (.sc).")
                    continue
                }
                let rawBase = url.deletingPathExtension().lastPathComponent
                let base = DocumentLibrary.sanitized(rawBase).isEmpty ? "Diseño" : DocumentLibrary.sanitized(rawBase)
                let destination = DocumentLibrary.uniqueURL(base: base, ext: ext, in: folder)
                do {
                    try fm.copyItem(at: url, to: destination)
                } catch {
                    errors.append("«\(url.lastPathComponent)»: \(error.localizedDescription)")
                }
            }
            Task { @MainActor in completion(errors) }
        }
    }

    // MARK: - Filenames

    /// A name safe for a file or folder on disk (no path separators or control characters).
    nonisolated static func sanitized(_ raw: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t")
        let name = raw.components(separatedBy: bad)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "." || name == ".." { return "" }
        return name
    }

    /// `base.ext`, or `base 2.ext`, `base 3.ext`… when the name is taken in `folder`.
    nonisolated static func uniqueURL(base: String, ext: String, in folder: URL) -> URL {
        let base = base.isEmpty ? "Diseño" : base
        let fm = FileManager.default
        var url = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }
}

/// Carries an engine across the background-to-main boundary (UniFFI objects are thread-safe).
private final class EngineTransfer: @unchecked Sendable {
    let engine: CraftEngine
    init(_ engine: CraftEngine) { self.engine = engine }
}

/// Opening a design evaluates all of it, so it needs the engine's deep stack (see EngineWorker).
private let openingWorker = EngineWorker(name: "craftpad.open")

// MARK: - Home

/// The start screen: create a document with +, import a project, make folders, and see the
/// folder's projects as cards with a preview, selectable (to delete them together) and renameable.
struct HomeView: View {
    @StateObject private var library = DocumentLibrary()
    @State private var selection = Set<URL>()
    @State private var session: ProjectSession?
    @State private var loading = false

    @State private var showImporter = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: LibraryItem?
    @State private var renameText = ""
    @State private var confirmDelete = false
    @State private var showTrash = false
    @State private var showAbout = false
    @State private var errorMessage: String?
    /// Why the open design could not be saved when leaving it.
    @State private var closeProblem: String?

    @Environment(\.scenePhase) private var scenePhase
    private let columns = [GridItem(.adaptive(minimum: 190, maximum: 250), spacing: 20, alignment: .top)]

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                Divider().opacity(0.35)
                content
                    .alert("Renombrar", isPresented: Binding(get: { renameTarget != nil },
                                                             set: { if !$0 { renameTarget = nil } })) {
                        TextField("Nombre", text: $renameText)
                        Button("Renombrar") { applyRename() }
                        Button("Cancelar", role: .cancel) { renameTarget = nil }
                    } message: {
                        if let target = renameTarget {
                            Text(target.isFolder ? "Nuevo nombre de la carpeta." : "Nuevo nombre del proyecto.")
                        }
                    }
            }
            if loading {
                Color.black.opacity(0.12).ignoresSafeArea()
                ProgressView("Abriendo…")
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .fullScreenCover(item: $session) { open in
            DesignView(store: open.store, onClose: { close(open) }, onRetrySave: { open.saveNow() })
                .alert("No se pudo guardar el diseño", isPresented: Binding(get: { closeProblem != nil },
                                                                            set: { if !$0 { closeProblem = nil } })) {
                    Button("Reintentar") { close(open) }
                    Button("Salir sin guardar", role: .destructive) { leave(open) }
                    Button("Seguir editando", role: .cancel) {}
                } message: {
                    Text("\(closeProblem ?? "")\nSi sales ahora, pierdes los últimos cambios.")
                }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.solidCraftDesign, .data],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                loading = true
                library.importProjects(from: urls) { errors in
                    loading = false
                    if !errors.isEmpty { errorMessage = errors.joined(separator: "\n") }
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .alert("CraftPad", isPresented: Binding(get: { errorMessage != nil },
                                                set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(isPresented: $showTrash) {
            TrashView(library: library) { errors in
                if !errors.isEmpty { errorMessage = errors.joined(separator: "\n") }
            }
        }
        .sheet(isPresented: $showAbout) { AboutView() }
        .onChange(of: library.currentFolder) { _, _ in selection.removeAll() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                library.reload()
                let existing = Set(library.items.map(\.url))
                selection = selection.filter { existing.contains($0) }
            } else if let session {
                session.saveInBackground()
            }
        }
        .onOpenURL { url in
            let internalFile = url.standardizedFileURL.path.hasPrefix(library.root.path)
            if internalFile {
                library.reload()
                return
            }
            loading = true
            library.importProjects(from: [url]) { errors in
                loading = false
                if !errors.isEmpty { errorMessage = errors.joined(separator: "\n") }
            }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            if !library.isAtRoot {
                Button { library.goUp() } label: {
                    Label("Proyectos", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(library.isAtRoot ? "CraftPad" : library.currentFolder.lastPathComponent)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            if !library.items.isEmpty {
                Button { toggleSelectAll() } label: {
                    Label(allSelected ? "Deseleccionar todo" : "Seleccionar todo",
                          systemImage: allSelected ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help(allSelected ? "Quitar la selección de todo" : "Seleccionar todos los proyectos y carpetas")

                Button(role: .destructive) { confirmDelete = true } label: {
                    Label(selection.isEmpty ? "Eliminar" : "Eliminar (\(selection.count))", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(selection.isEmpty)
                .help(selection.isEmpty ? "Selecciona proyectos para eliminarlos" : "Eliminar los proyectos seleccionados")
                .confirmationDialog(deleteTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button(selection.count == 1 ? "Eliminar \(selection.count) elemento" : "Eliminar \(selection.count) elementos",
                           role: .destructive) {
                        deleteSelected()
                    }
                    Button("Cancelar", role: .cancel) {}
                } message: {
                    Text("\(selection.count == 1 ? "El elemento seleccionado se mueve" : "Los \(selection.count) elementos seleccionados se mueven") a la papelera: puedes recuperarl\(selection.count == 1 ? "o" : "os") durante \(DocumentLibrary.trashDays) días desde Más opciones → Papelera.")
                }
            }
            Menu {
                Button { showImporter = true } label: {
                    Label("Importar proyecto…", systemImage: "square.and.arrow.down")
                }
                Button {
                    newFolderName = ""
                    showNewFolder = true
                } label: {
                    Label("Crear carpeta", systemImage: "folder.badge.plus")
                }
                Button {
                    library.loadTrash()
                    showTrash = true
                } label: {
                    Label(library.trash.isEmpty ? "Papelera" : "Papelera (\(library.trash.count))", systemImage: "trash")
                }
                Divider()
                Button { showAbout = true } label: {
                    Label("Acerca de CraftPad", systemImage: "info.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Más opciones")
            .help("Importar proyecto o crear carpeta")

            Button { createDocument() } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.accentColor))
                    .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Nuevo documento")
            .help("Crear un documento nuevo")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial)
        .alert("Nueva carpeta", isPresented: $showNewFolder) {
            TextField("Nombre de la carpeta", text: $newFolderName)
            Button("Crear") { createFolder() }
            Button("Cancelar", role: .cancel) { newFolderName = "" }
        } message: {
            Text("Se creará dentro de \(library.isAtRoot ? "CraftPad" : "«\(library.currentFolder.lastPathComponent)»").")
        }
    }

    private var subtitle: String {
        let folders = library.folders.count
        let projects = library.projects.count
        var parts: [String] = []
        parts.append(projects == 1 ? "1 proyecto" : "\(projects) proyectos")
        if folders > 0 { parts.append(folders == 1 ? "1 carpeta" : "\(folders) carpetas") }
        if !selection.isEmpty {
            parts.insert(selection.count == 1 ? "1 seleccionado" : "\(selection.count) seleccionados", at: 0)
        }
        return parts.joined(separator: " · ")
    }

    private var allSelected: Bool {
        !library.items.isEmpty && library.items.allSatisfy { selection.contains($0.url) }
    }

    private var deleteTitle: String {
        selection.count == 1 ? "¿Eliminar el proyecto seleccionado?" : "¿Eliminar los \(selection.count) proyectos seleccionados?"
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if library.items.isEmpty {
            emptyState
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !library.folders.isEmpty {
                        sectionHeader("Carpetas")
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                            ForEach(library.folders) { item in
                                FolderCard(
                                    item: item,
                                    selected: selection.contains(item.url),
                                    onOpen: { library.enter(item.url) },
                                    onToggle: { toggleSelection(item) },
                                    onRename: { startRename(item) }
                                )
                            }
                        }
                    }
                    if !library.projects.isEmpty {
                        sectionHeader("Proyectos recientes")
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                            ForEach(library.projects) { item in
                                ProjectCard(
                                    item: item,
                                    selected: selection.contains(item.url),
                                    onOpen: { open(item) },
                                    onToggle: { toggleSelection(item) },
                                    onRename: { startRename(item) }
                                )
                            }
                        }
                    } else if !library.folders.isEmpty {
                        Text("No hay proyectos en esta carpeta todavía. Toca + para crear uno o importa un archivo .sc.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 62, weight: .light))
                .foregroundStyle(.secondary)
            Text(library.isAtRoot ? "Aún no hay proyectos" : "Esta carpeta está vacía")
                .font(.title2.bold())
            Text("Toca el botón + para crear un documento nuevo, o usa el menú ⋯ para importar un proyecto o crear una carpeta.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.bold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
    }

    // MARK: Actions

    private func toggleSelection(_ item: LibraryItem) {
        if selection.contains(item.url) {
            selection.remove(item.url)
        } else {
            selection.insert(item.url)
        }
    }

    private func toggleSelectAll() {
        if allSelected {
            selection.removeAll()
        } else {
            selection = Set(library.items.map(\.url))
        }
    }

    private func startRename(_ item: LibraryItem) {
        renameText = item.name
        renameTarget = item
    }

    private func applyRename() {
        guard let target = renameTarget else { return }
        let old = target.url
        let result = library.rename(target, to: renameText)
        renameTarget = nil
        switch result {
        case .success(let renamed):
            // Keep a renamed selected item selected, under its new URL.
            if selection.remove(old) != nil { selection.insert(renamed) }
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func createFolder() {
        let result = library.createFolder(named: newFolderName)
        showNewFolder = false
        newFolderName = ""
        if case .failure(let error) = result { errorMessage = error.localizedDescription }
    }

    private func deleteSelected() {
        guard !selection.isEmpty else { return }
        let errors = library.delete(Array(selection))
        selection.removeAll()
        if !errors.isEmpty { errorMessage = errors.joined(separator: "\n") }
    }

    private func createDocument() {
        guard !loading else { return }
        loading = true
        let folder = library.currentFolder
        openingWorker.async {
            let url = DocumentLibrary.uniqueURL(base: "Diseño", ext: "sc", in: folder)
            let name = url.deletingPathExtension().lastPathComponent
            do {
                let engine = try ProjectSession.createProject(at: url, name: name)
                let box = EngineTransfer(engine)
                Task { @MainActor in
                    loading = false
                    library.reload()
                    selection.removeAll()
                    guard let opened = ProjectSession(url: url, engine: box.engine) else {
                        CraftLog.ui.warning("Apertura duplicada bloqueada: \(name, privacy: .public)")
                        errorMessage = "«\(name)» ya está abierto en otra ventana. Ciérralo allí antes de abrirlo de nuevo."
                        return
                    }
                    session = opened
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    loading = false
                    errorMessage = "No se pudo crear el documento: \(message)"
                }
            }
        }
    }

    private func open(_ item: LibraryItem) {
        guard !loading else { return }
        loading = true
        let url = item.url
        let name = item.name
        openingWorker.async {
            do {
                let engine = try ProjectSession.loadEngine(from: url)
                let box = EngineTransfer(engine)
                Task { @MainActor in
                    loading = false
                    guard let opened = ProjectSession(url: url, engine: box.engine) else {
                        CraftLog.ui.warning("Apertura duplicada bloqueada: \(name, privacy: .public)")
                        errorMessage = "«\(name)» ya está abierto en otra ventana. Ciérralo allí antes de abrirlo de nuevo."
                        return
                    }
                    session = opened
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    loading = false
                    errorMessage = "No se pudo abrir «\(name)»: \(message)"
                }
            }
        }
    }

    private func close(_ open: ProjectSession) {
        open.flush { problem in
            // Not saved: the design stays open, and leaving without its changes is asked first.
            if let problem { closeProblem = problem } else { leave(open) }
        }
    }

    private func leave(_ open: ProjectSession) {
        if session?.id == open.id { session = nil }
        library.reload()
    }
}

// MARK: - Cards

private struct SelectBadge: View {
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(selected ? Color.accentColor : Color.white.opacity(0.94))
                    .frame(width: 26, height: 26)
                    .shadow(color: .black.opacity(0.20), radius: 2, y: 1)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Circle()
                        .strokeBorder(Color.secondary.opacity(0.55), lineWidth: 1.5)
                        .frame(width: 26, height: 26)
                }
            }
            .frame(width: 40, height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selected ? "Deseleccionar" : "Seleccionar")
    }
}

private struct ProjectThumbnailView: View {
    let item: LibraryItem
    @State private var image: UIImage?
    @State private var loaded = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(uiColor: .secondarySystemBackground), Color(uiColor: .tertiarySystemFill)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !loaded {
                ProgressView().controlSize(.small).tint(.secondary)
            } else {
                Image(systemName: "cube.transparent")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 142)
        .clipped()
        .task(id: item.modified) {
            if let cached = ThumbnailLoader.shared.cached(for: item.url, modified: item.modified) {
                image = cached
                loaded = true
                return
            }
            loaded = false
            let rendered = await ThumbnailLoader.shared.image(for: item.url, modified: item.modified)
            if !Task.isCancelled {
                image = rendered
                loaded = true
            }
        }
    }
}

private struct ProjectCard: View {
    let item: LibraryItem
    let selected: Bool
    let onOpen: () -> Void
    let onToggle: () -> Void
    let onRename: () -> Void

    private var detail: String {
        var parts: [String] = []
        if let modified = item.modified {
            parts.append(modified.formatted(.relative(presentation: .named)))
        }
        if let size = item.size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                ProjectThumbnailView(item: item)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(selected ? Color.accentColor : Color.primary.opacity(0.08),
                                    lineWidth: selected ? 3 : 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onTapGesture(perform: onOpen)
                SelectBadge(selected: selected, action: onToggle)
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onOpen)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Button(action: onRename) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel("Renombrar \(item.name)")
                .help("Cambiar el nombre")
            }
        }
        .contextMenu {
            Button(action: onOpen) { Label("Abrir", systemImage: "folder") }
            Button(action: onRename) { Label("Renombrar", systemImage: "pencil") }
            Button(action: onToggle) {
                Label(selected ? "Deseleccionar" : "Seleccionar", systemImage: selected ? "checkmark.circle.fill" : "checkmark.circle")
            }
        }
    }
}

private struct FolderCard: View {
    let item: LibraryItem
    let selected: Bool
    let onOpen: () -> Void
    let onToggle: () -> Void
    let onRename: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                ZStack {
                    LinearGradient(colors: [Color.accentColor.opacity(0.16), Color.accentColor.opacity(0.06)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "folder.fill")
                        .font(.system(size: 52, weight: .regular))
                        .foregroundStyle(Color.accentColor.opacity(0.85))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 142)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(selected ? Color.accentColor : Color.primary.opacity(0.08),
                                lineWidth: selected ? 3 : 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onTapGesture(perform: onOpen)
                SelectBadge(selected: selected, action: onToggle)
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onOpen)
                    Text("Carpeta")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(action: onRename) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel("Renombrar carpeta \(item.name)")
                .help("Cambiar el nombre")
            }
        }
        .contextMenu {
            Button(action: onOpen) { Label("Abrir carpeta", systemImage: "folder") }
            Button(action: onRename) { Label("Renombrar", systemImage: "pencil") }
            Button(action: onToggle) {
                Label(selected ? "Deseleccionar" : "Seleccionar", systemImage: selected ? "checkmark.circle.fill" : "checkmark.circle")
            }
        }
    }
}

/// The projects and folders deleted in the last days: restore them, or delete them for good.
struct TrashView: View {
    @ObservedObject var library: DocumentLibrary
    let report: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmEmpty = false
    @State private var purgeTarget: DocumentLibrary.TrashItem?

    var body: some View {
        NavigationStack {
            List {
                if library.trash.isEmpty {
                    ContentUnavailableView("La papelera está vacía", systemImage: "trash",
                                           description: Text("Los proyectos que elimines se quedan aquí \(DocumentLibrary.trashDays) días."))
                }
                ForEach(library.trash) { t in
                    HStack(spacing: 12) {
                        Image(systemName: t.isFolder ? "folder.fill" : "doc.fill").foregroundStyle(Color.accentColor).frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.name)
                            Text(detail(t)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Restaurar") { report(library.restore([t])) }
                            .buttonStyle(.bordered)
                    }
                    .frame(minHeight: 44)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { purgeTarget = t } label: { Label("Eliminar", systemImage: "trash") }
                        Button { report(library.restore([t])) } label: { Label("Restaurar", systemImage: "arrow.uturn.backward") }
                            .tint(.blue)
                    }
                    .contextMenu {
                        Button { report(library.restore([t])) } label: { Label("Restaurar", systemImage: "arrow.uturn.backward") }
                        Button(role: .destructive) { purgeTarget = t } label: { Label("Eliminar definitivamente", systemImage: "trash") }
                    }
                }
            }
            .navigationTitle("Papelera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Vaciar", role: .destructive) { confirmEmpty = true }.disabled(library.trash.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } }
            }
            .confirmationDialog("¿Vaciar la papelera?", isPresented: $confirmEmpty, titleVisibility: .visible) {
                Button("Eliminar \(library.trash.count) para siempre", role: .destructive) { report(library.purge(library.trash)) }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Lo que hay en la papelera se borra y no se puede recuperar.")
            }
            .confirmationDialog("¿Eliminar «\(purgeTarget?.name ?? "")» para siempre?",
                                isPresented: Binding(get: { purgeTarget != nil }, set: { if !$0 { purgeTarget = nil } }),
                                titleVisibility: .visible) {
                Button("Eliminar para siempre", role: .destructive) {
                    if let t = purgeTarget { report(library.purge([t])) }
                    purgeTarget = nil
                }
                Button("Cancelar", role: .cancel) { purgeTarget = nil }
            } message: {
                Text("No se puede recuperar.")
            }
        }
    }

    private func detail(_ t: DocumentLibrary.TrashItem) -> String {
        let when = t.deleted.formatted(.relative(presentation: .named))
        let left = max(0, DocumentLibrary.trashDays - (Calendar.current.dateComponents([.day], from: t.deleted, to: Date()).day ?? 0))
        let place = t.origin.isEmpty ? "CraftPad" : "«\(t.origin)»"
        return "Eliminado \(when) · estaba en \(place) · se borra en \(left) días"
    }
}
