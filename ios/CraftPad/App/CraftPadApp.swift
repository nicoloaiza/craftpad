import CoreText
import SwiftUI

@main
struct CraftPadApp: App {
    init() { Self.shareSystemFonts() }

    /// The engine looks for installed fonts in a few folders it knows on each desktop system;
    /// on the iPad it is told where the system's fonts are, so sketch text can use them by name:
    /// the whole system font folder (Core, CoreAddition, WebFonts…: Georgia lives in WebFonts),
    /// and the folder of each family the text tool offers, wherever the system keeps it.
    private static func shareSystemFonts() {
        guard getenv("SOLIDCRAFT_FONT_DIRS") == nil else { return }
        var dirs: [String] = []
        func add(_ url: URL) {
            let path = url.path
            if !dirs.contains(path), FileManager.default.isReadableFile(atPath: path) { dirs.append(path) }
        }
        if let helvetica = TextSettings.fontURL("Helvetica") {
            // …/Fonts/Core/Helvetica.ttc → …/Fonts
            add(helvetica.deletingLastPathComponent().deletingLastPathComponent())
        }
        for case let family? in TextSettings.allFonts {
            if let url = TextSettings.fontURL(family) {
                let dir = url.deletingLastPathComponent()
                if !dirs.contains(where: { dir.path.hasPrefix($0 + "/") }) { add(dir) }
            }
        }
        setenv("SOLIDCRAFT_FONT_DIRS", dirs.joined(separator: ":"), 1)
    }

    var body: some Scene {
        // The app opens on its own project library (recent projects as cards, folders, import
        // and new document), and a project opens the editor over it.
        WindowGroup {
            HomeView()
        }
    }
}
