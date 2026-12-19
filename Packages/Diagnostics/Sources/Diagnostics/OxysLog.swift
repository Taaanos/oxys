import os

/// Unified logging categories for Oxys under `OxysLog.subsystem` (B-48).
public enum OxysLogCategory: String, CaseIterable, Sendable {
    case canvas = "canvas"
    case loupe = "loupe"
    case navigation = "navigation"
    case pipeline = "pipeline"
    case sidecar = "sidecar"
    case commands = "commands"
    case export = "export"
    case similarity = "similarity"
}

/// Centralized Apple Unified Logging (`os.Logger`) definitions without disk log files (B-48).
public enum OxysLog: Sendable {
    public static let subsystem = Perf.subsystem

    public static let canvas = Logger(subsystem: subsystem, category: OxysLogCategory.canvas.rawValue)
    public static let loupe = Logger(subsystem: subsystem, category: OxysLogCategory.loupe.rawValue)
    public static let navigation = Logger(subsystem: subsystem, category: OxysLogCategory.navigation.rawValue)
    public static let pipeline = Logger(subsystem: subsystem, category: OxysLogCategory.pipeline.rawValue)
    public static let sidecar = Logger(subsystem: subsystem, category: OxysLogCategory.sidecar.rawValue)
    public static let commands = Logger(subsystem: subsystem, category: OxysLogCategory.commands.rawValue)
    public static let export = Logger(subsystem: subsystem, category: OxysLogCategory.export.rawValue)
    public static let similarity = Logger(subsystem: subsystem, category: OxysLogCategory.similarity.rawValue)

    public static func logger(for category: OxysLogCategory) -> Logger {
        switch category {
        case .canvas: canvas
        case .loupe: loupe
        case .navigation: navigation
        case .pipeline: pipeline
        case .sidecar: sidecar
        case .commands: commands
        case .export: export
        case .similarity: similarity
        }
    }
}
