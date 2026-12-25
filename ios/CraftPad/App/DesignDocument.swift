import Combine
import Foundation
import UIKit
import UniformTypeIdentifiers

extension UTType {
    /// A SolidCraft design (`.sc`), declared in Info.plist as an exported type (see project.yml).
    static let solidCraftDesign = UTType(exportedAs: "io.solidcraft.design")
}

/// Keeps one editor per design across all windows, so two open windows cannot overwrite the
/// same `.sc` file with competing autosaves.
final class OpenDocumentRegistry {
    static let shared = OpenDocumentRegistry()
    private let lock = NSLock()
    private var paths: Set<String> = []

    func claim(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        guard !paths.contains(path) else { return false }
        paths.insert(path)
        return true
    }

    func release(_ url: URL) {
        let path = url.standardizedFileURL.path
        lock.lock()
        paths.remove(path)
        lock.unlock()
    }
}

/// One design open in the editor: its engine, its file and its undo manager, with autosave.
/// The project library opens and closes these; the engine itself holds the model.
@MainActor
final class ProjectSession: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL
    let store: EngineStore
    let undoManager = UndoManager()

    /// When the design was last written to its file, and what went wrong if a save failed.
    @Published private(set) var lastSaved: Date?
    @Published private(set) var saveError: String?

    private var cancellables = Set<AnyCancellable>()
    private var saveTask: Task<Void, Never>?

    /// Fails when the same design is already open in another window (autosave would collide).
    init?(url: URL, engine: CraftEngine) {
        guard OpenDocumentRegistry.shared.claim(url) else { return nil }
        self.url = url
        self.store = EngineStore(engine: engine)
        self.store.undoManager = undoManager
        // Any change the store publishes schedules a save; the debounce keeps a drag or a
        // stroke from writing the file on every frame.
        store.objectWillChange
            .sink { [weak self] _ in self?.scheduleSave() }
            .store(in: &cancellables)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Writes the design now (on the engine's serial queue), then calls `completion` on main.
    func saveNow(completion: (@MainActor (_ problem: String?) -> Void)? = nil) {
        saveTask?.cancel()
        saveTask = nil
        store.save(to: url) { [weak self] result in
            var problem: String?
            if case .failure(let error) = result { problem = EngineStore.describe(error) }
            if let self {
                if problem == nil { self.lastSaved = Date() }
                self.saveError = problem
                // Only when it changes: publishing it schedules another save.
                if self.store.saveProblem != problem { self.store.saveProblem = problem }
            }
            completion?(problem)
        }
    }

    /// Saves any pending change and waits for the write before calling `completion`.
    /// It gets what went wrong, or nil once the design is in its file.
    func flush(then completion: @escaping @MainActor (_ problem: String?) -> Void) {
        saveNow(completion: completion)
    }

    deinit { OpenDocumentRegistry.shared.release(url) }

    /// Saves as the app leaves the screen, asking the system for the time to finish writing.
    func saveInBackground() {
        let app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard task != .invalid else { return }
            app.endBackgroundTask(task)
            task = .invalid
        }
        task = app.beginBackgroundTask(withName: "Guardar diseño") { MainActor.assumeIsolated { end() } }
        saveNow { _ in end() }
    }

    // MARK: - Off the main thread

    /// Opens a `.sc` (or old `.solidcraft`) file into an engine. Safe to call on a background queue.
    nonisolated static func loadEngine(from url: URL) throws -> CraftEngine {
        let data = try Data(contentsOf: url)
        return try CraftEngine.openDesign(bytes: data)
    }

    /// Creates a new empty design and writes its file. Safe to call on a background queue.
    nonisolated static func createProject(at url: URL, name: String) throws -> CraftEngine {
        let engine = try CraftEngine.newDesign(name: name)
        let data = try engine.saveDesign()
        try data.write(to: url, options: .atomic)
        return engine
    }
}
