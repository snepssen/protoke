import Foundation

/// Whether this machine holds the exact E24-qualified acoustic combination:
/// the `protokepilot` helper, eSpeak NG and both weight files, each matching
/// the SHA-256 sealed in `qualification.json`. The native form of
/// `acoustic_pilot._fresh_assets`, with the reason when it is not ready.
///
/// This only reads. It never changes a model, threshold or seal.
public struct AcousticQualification: Sendable {
    public static let schema = "protoke.e24.qualification/1"
    public static let projection = "protoke.e24.native-projection/1"
    public static let policy = "E22-strict-additive"

    /// Which weights the studio uses. The licensed profile holds only models trained on licensed or
    /// synthesised voices. It is off unless `PROTOKE_ACOUSTIC_PROFILE=licensed`.
    public enum Profile: String, Sendable {
        case pilot, licensed
        var folder: String { self == .pilot ? "acoustic-pilot-e24" : "acoustic-licensed-e36" }
        var schema: String { self == .pilot ? AcousticQualification.schema : "protoke.e36.qualification/1" }
        /// What the seal must say was checked.
        var checks: [String] { self == .pilot ? ["archiveParity", "freshAudioParity"] : ["referenceParity"] }
        var files: [String: String] {
            ["spectral": "e9-e10.json", "ownership": "ownership.json"].merging(self == .pilot ? [:] : ["decision": "decision.json"]) { a, _ in a }
        }
    }

    public enum Status: Equatable, Sendable {
        case qualified(identities: [String: String], profiles: [OrderedJSON])
        /// Not ready, and why, in words a user can act on.
        case unavailable(String)
    }

    public let helper: URL?
    public let models: URL
    public let espeak: URL?

    public init(helper: URL?, models: URL, espeak: URL?) {
        self.helper = helper
        self.models = models
        self.espeak = espeak
    }

    /// The folder decides, so a pilot seal can never vouch for the licensed models or the other way round.
    public var profile: Profile { models.lastPathComponent == Profile.licensed.folder ? .licensed : .pilot }

    /// The occurrence thresholds that belong to the licensed models. The pilot keeps its built-in ones.
    public var decision: URL? { profile == .licensed ? models.appendingPathComponent("decision.json") : nil }

    /// Where the studio looks: below `PROTOKE_E24_MODELS`, else below the user cache.
    public static func defaultModels(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let named = environment["PROTOKE_E24_MODELS"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        return (named ?? userCache(environment: environment)).appendingPathComponent((environment["PROTOKE_ACOUSTIC_PROFILE"].flatMap(Profile.init(rawValue:)) ?? .pilot).folder)
    }

    /// `platform_support.cache_dir()`.
    public static func userCache(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let home = Locations.home(environment)
        #if os(macOS)
        return home.appendingPathComponent("Library/Caches/protoke")
        #elseif os(Windows)
        return URL(fileURLWithPath: environment["LOCALAPPDATA"] ?? home.path).appendingPathComponent("protoke")
        #else
        let base = environment["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".cache")
        return base.appendingPathComponent("protoke")
        #endif
    }

    public func check() -> Status {
        guard let helper, FileManager.default.isExecutableFile(atPath: helper.path) else {
            return .unavailable("The native acoustic helper is not installed with this build.")
        }
        guard let espeak else { return .unavailable("eSpeak NG is not installed, so written lyrics cannot be turned into expected sounds.") }
        let files = profile.files.mapValues { models.appendingPathComponent($0) }
        guard files.values.allSatisfy({ TrackDiscovery.isFile($0.path) }) else {
            return .unavailable("The qualified acoustic models are not installed.")
        }
        guard let data = try? Data(contentsOf: models.appendingPathComponent("qualification.json")),
              let seal = try? OrderedJSON.parse(data),
              seal["schema"]?.text == profile.schema, seal["projection"]?.text == Self.projection,
              seal["policy"]?.text == Self.policy, profile.checks.allSatisfy({ seal[$0] == .bool(true) }),
              let sealed = seal["identities"]?.fields else {
            return .unavailable("The acoustic qualification record is missing or from another release.")
        }
        var identities: [String: String] = [:]
        for (name, url) in files.merging(["helper": helper, "espeak": espeak], uniquingKeysWith: { a, _ in a }) {
            guard let digest = try? FileIdentity.sha256(of: url.resolvingSymlinksInPath()) else {
                return .unavailable("Could not read \(url.lastPathComponent).")
            }
            identities[name] = digest
        }
        // Python compares the two dicts whole: no missing, extra or different entry.
        let expected = Dictionary(sealed.map { ($0.0, $0.1.text ?? "") }, uniquingKeysWith: { _, b in b })
        guard expected == identities else {
            let changed = identities.keys.filter { expected[$0] != identities[$0] }.sorted()
            return .unavailable("This combination is not the qualified one (\(changed.joined(separator: ", ")) differ). Existing lyric timing stays active.")
        }
        return .qualified(identities: identities, profiles: seal["profiles"]?.items ?? [])
    }

    /// `shutil.which`, also searching the usual package-manager folders a GUI app's PATH lacks.
    public static func locate(_ program: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let usual = Paths.isWindows ? [] : ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        return (Paths.list(environment["PATH"]) + usual).lazy.map { URL(fileURLWithPath: $0).appendingPathComponent(Paths.program(program)) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
