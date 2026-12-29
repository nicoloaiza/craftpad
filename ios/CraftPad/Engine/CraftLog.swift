import OSLog

/// Categorised diagnostics for the parts of CraftPad that talk to the engine or the file system.
/// Errors that are shown to the user are also logged here, so a problem can be diagnosed from
/// the device console without reproducing it interactively.
enum CraftLog {
    static let engine = Logger(subsystem: "dev.nicoloaiza.CraftPad", category: "engine")
    static let render = Logger(subsystem: "dev.nicoloaiza.CraftPad", category: "render")
    static let io = Logger(subsystem: "dev.nicoloaiza.CraftPad", category: "io")
    static let ui = Logger(subsystem: "dev.nicoloaiza.CraftPad", category: "ui")
}
