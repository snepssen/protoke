import Foundation

/// Per-user folders, as `platform_support.config_dir` and `cache_dir` choose
/// them, so native and Python code share one set of settings, presets,
/// diagnostics and caches. A cache may be deleted; the configuration folder
/// (face presets, diagnostics) may not.
public enum Locations {
    /// `HOME`, as Python's `expanduser` reads it.
    public static func home(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        environment["HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
    }

    public static func configuration(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let home = home(environment)
        #if os(macOS)
        return home.appendingPathComponent("Library/Application Support/protoke")
        #elseif os(Windows)
        return URL(fileURLWithPath: environment["APPDATA"] ?? home.path).appendingPathComponent("protoke")
        #else
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".config")
        return base.appendingPathComponent("protoke")
        #endif
    }

    public static func cache(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        AcousticQualification.userCache(environment: environment)
    }

    /// `diagnostics.session_directory()`.
    public static func diagnostics(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let root = environment["PROTOKE_DIAGNOSTICS_ROOT"], !root.isEmpty { return URL(fileURLWithPath: root) }
        return configuration(environment: environment).appendingPathComponent("diagnostics")
    }

    /// Remember the folder of the last opened project for Support's recovery,
    /// as `Session.remember_project` does. Failure is ignored, as there.
    public static func rememberProject(_ manifest: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let folder = diagnostics(environment: environment)
        let value = OrderedJSON.object([("folder", .string((ProjectManifest.realPath(manifest.path) as NSString).deletingLastPathComponent))])
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? writeAtomically(value.serialized(), to: folder.appendingPathComponent("last-project.json"))
    }
}
