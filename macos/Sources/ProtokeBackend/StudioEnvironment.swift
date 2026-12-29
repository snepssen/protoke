import Foundation
import ProtokeProject

/// Where the parts of this installation are. Protoke needs no Python. A
/// developer can name a checkout in `PROTOKE_BACKEND` to have its Python
/// service do what is not native; it is never looked for.
public struct StudioEnvironment: Sendable {
    /// Includes the tools' variables and the usual program folders in `PATH`.
    public let variables: [String: String]
    /// The checkout with the Python service, when one was named.
    public let backend: URL?
    /// The FFmpeg inside this app, if it was built with one.
    let bundledFFmpeg: URL?
    /// The interpreter the service would run on. Looked at, never run, here.
    public let python: PythonInstallation?
    /// No Python, whatever is installed: neither run nor looked for.
    public var nativeOnly: Bool { backend == nil }
    /// The packages Protoke once recognised songs with. Their versions are read, to find those words again.
    public let packages: PythonInstallation

    /// - executables: the folder with Protoke's own tools.
    public init(executables: URL?, variables base: [String: String] = ProcessInfo.processInfo.environment) {
        let files = FileManager.default
        let given = Paths.list(base.first { $0.key.uppercased() == "PATH" }?.value)
        #if os(macOS)
        // The Finder gives an app a bare PATH.
        // The app's own eSpeak NG comes last: the acoustic pilot was qualified with an installed one.
        let helpers = executables?.deletingLastPathComponent().appendingPathComponent("Helpers").path
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] + given + [helpers].compactMap { $0 }.filter { files.isExecutableFile(atPath: $0 + "/espeak-ng") }
        #elseif os(Windows)
        // The installer of eSpeak NG does not add it to PATH.
        let folders = given + ["ProgramFiles", "ProgramFiles(x86)"].compactMap { base[$0].map { Paths.normalised($0) + "/eSpeak NG" } }
        #else
        // The person's own order comes first: an active virtual environment is on it.
        let folders = given + ["/usr/local/bin", "/usr/bin", "/bin"].filter { !given.contains($0) }
        #endif
        var variables = base
        // Windows writes it `Path`, and a program must not be given both.
        for key in base.keys where key.uppercased() == "PATH" { variables[key] = nil }
        variables["PATH"] = Paths.joined(folders)
        for (name, tool) in ["PROTOKE_PHONETIC_CLI": "protokealign", "PROTOKE_RENDER_CLI": "protokerender", "PROTOKE_E23_CLI": "protokepilot",
                             "PROTOKE_DIRECTOR_CLI": "protoke", "PROTOKE_PORTABLE_RENDER": "protoke-render"] {
            if let path = executables?.appendingPathComponent(Paths.program(tool)).path, files.isExecutableFile(atPath: path) { variables[name] = path }
        }
        // An app built with its own FFmpeg and libass uses those.
        if let own = executables?.deletingLastPathComponent().appendingPathComponent("Helpers").appendingPathComponent(Paths.program("ffmpeg")), files.isExecutableFile(atPath: own.path) { bundledFFmpeg = own } else { bundledFFmpeg = nil }
        self.variables = variables

        let named = base["PROTOKE_NATIVE_ONLY"] == "1" ? nil : base["PROTOKE_BACKEND"].flatMap { files.isReadableFile(atPath: $0 + "/app.py") ? $0 : nil }
        backend = named.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let own = Locations.configuration(environment: base).appendingPathComponent("python/bin/python")
        packages = PythonInstallation(executable: named.map { URL(fileURLWithPath: $0 + "/.venv/bin/python") } ?? own, ignored: named == nil)
        let candidates = [base["PROTOKE_PYTHON"], named.map { $0 + "/.venv/bin/python" }].compactMap { $0 } + [own.path] + folders.map { $0 + "/python3" }
        python = named == nil ? nil : candidates.first { files.isExecutableFile(atPath: $0) }.map { PythonInstallation(executable: URL(fileURLWithPath: $0), home: Locations.home(base)) }
    }

    public var configuration: URL { Locations.configuration(environment: variables) }
    public var cache: URL { Locations.cache(environment: variables) }

    /// A tool named by its variable, if it can run.
    func tool(_ variable: String) -> URL? {
        variables[variable].flatMap { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
    }

    /// The installed model for experimental timing inside words. Only macOS measures sounds this way.
    var wordSoundsModel: String? {
        #if os(macOS)
        let found = ModelStore(environment: variables).status(ModelCatalogue.wordSounds)
        return found.state == .ready ? found.folder.appendingPathComponent("word-sounds.json").path : nil
        #else
        return nil
        #endif
    }

    /// `shutil.which`.
    func which(_ program: String) -> URL? {
        Paths.list(variables["PATH"]).lazy.map { URL(fileURLWithPath: $0).appendingPathComponent(Paths.program(program)) }
            .first { Self.isProgram($0) }
    }

    static func isProgram(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && !folder.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
    }

    static var isAppleSilicon: Bool {
        #if os(macOS) && arch(arm64)
        true
        #else
        false
        #endif
    }
}

/// A Python installation as files on disk. Finding out what is installed by
/// running it is exactly what native code must not do.
public struct PythonInstallation: Sendable {
    public let executable: URL
    private let ignored: Bool
    /// Where `pip install --user` puts packages, below this home folder.
    private let home: URL?

    init(executable: URL, ignored: Bool = false, home: URL? = nil) {
        self.executable = executable
        self.ignored = ignored
        self.home = home
    }

    var exists: Bool { !ignored && FileManager.default.fileExists(atPath: executable.path) }
    var resolved: String { executable.resolvingSymlinksInPath().path }

    /// Whether `import name` would find a package.
    func has(_ name: String) -> Bool {
        exists && packageFolders.contains { packages in
            [name, name + ".py"].contains { FileManager.default.fileExists(atPath: packages.appendingPathComponent($0).path) }
        }
    }

    /// The release of an installed distribution, by the folder that records it. This reads names
    /// only, so it also answers where Python itself is not to be used.
    func version(of distribution: String) -> String? {
        let start = distribution.replacingOccurrences(of: "-", with: "_") + "-", end = ".dist-info"
        return packageFolders.lazy.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }
            .first { $0.lowercased().hasPrefix(start) && $0.hasSuffix(end) }.map { String($0.dropFirst(start.count).dropLast(end.count)) }
    }

    private var packageFolders: [URL] {
        let library = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib")
        // One prefix may hold several versions; the interpreter's own name says which it is.
        let own = (resolved as NSString).lastPathComponent
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: library.path)) ?? []).filter { $0.hasPrefix("python3.") }
        let chosen = versions.contains(own) ? [own] : versions
        let folders = chosen.map { library.appendingPathComponent($0).appendingPathComponent("site-packages") }
        #if os(macOS)
        return folders
        #else
        // Debian and Ubuntu keep the system's packages elsewhere. A virtual environment sees only its own.
        let isolated = FileManager.default.fileExists(atPath: library.deletingLastPathComponent().appendingPathComponent("pyvenv.cfg").path)
        guard !isolated else { return folders }
        return folders + [library.appendingPathComponent("python3/dist-packages")] + chosen.flatMap { version in
            [URL(fileURLWithPath: "/usr/local/lib/\(version)/dist-packages")]
                + (home.map { [$0.appendingPathComponent(".local/lib/\(version)/site-packages")] } ?? [])
        }
        #endif
    }
}

/// Answers of Protoke's own tools and FFmpeg, asked once per file version.
actor ToolReports {
    private let environment: StudioEnvironment
    private var answers: [String: Data] = [:]
    private var ffmpeg: URL?

    init(_ environment: StudioEnvironment) { self.environment = environment }

    /// Standard output of a quick query, or nil when it failed. Failures are asked again.
    func answer(_ tool: URL?, _ arguments: [String], timeout: Double) async -> Data? {
        guard let tool, let stamp = FileStamp(tool) else { return nil }
        let key = ([tool.path, "\(stamp.modified)", "\(stamp.size)"] + arguments).joined(separator: "\u{0}")
        if let known = answers[key] { return known }
        guard let result = try? await HelperProcess(tool, arguments, environment: environment.variables, timeout: timeout, captureOutput: true).run() else { return nil }
        answers[key] = result.output
        return result.output
    }

    func report(_ tool: URL?, _ arguments: [String], timeout: Double) async -> OrderedJSON? {
        await answer(tool, arguments, timeout: timeout).flatMap { try? OrderedJSON.parse($0) }
    }

    func forget() { answers = [:] }

    /// `platform_support.find_ffmpeg`: a build that has the subtitles filter.
    func findFFmpeg() async -> URL? {
        if let ffmpeg, StudioEnvironment.isProgram(ffmpeg) { return ffmpeg }
        var candidates = [environment.variables["LYRIC_VIDEO_FFMPEG"], environment.bundledFFmpeg?.path].compactMap { $0 }
        #if os(macOS)
        candidates += ["/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg", "/usr/local/opt/ffmpeg-full/bin/ffmpeg"]
        #endif
        candidates += [environment.which("ffmpeg")?.path].compactMap { $0 }
        #if os(macOS)
        candidates += ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        #elseif !os(Windows)
        candidates += ["/usr/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/snap/bin/ffmpeg"]
        #endif
        var seen = Set<String>()
        for path in candidates where !path.isEmpty && seen.insert(path).inserted {
            let probe = HelperProcess(URL(fileURLWithPath: path), ["-hide_banner", "-h", "filter=subtitles"],
                                      environment: environment.variables, timeout: 10, captureOutput: true)
            guard let result = try? await probe.run(), !String(decoding: result.output, as: UTF8.self).contains("Unknown filter"),
                  !result.errorTail.contains("Unknown filter") else { continue }
            ffmpeg = URL(fileURLWithPath: path)
            return ffmpeg
        }
        return nil
    }
}
