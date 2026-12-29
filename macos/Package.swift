// swift-tools-version: 6.0
import PackageDescription
import class Foundation.ProcessInfo

var dependencies: [Package.Dependency] = []

var products: [Product] = [
    .library(name: "ProtokeCore", targets: ["ProtokeCore"]),
    .library(name: "ProtokeComposition", targets: ["ProtokeComposition"]),
    .library(name: "ProtokePhonetics", targets: ["ProtokePhonetics"]),
    .library(name: "ProtokePerformance", targets: ["ProtokePerformance"]),
    .library(name: "ProtokeProject", targets: ["ProtokeProject"]),
    .library(name: "ProtokeDirector", targets: ["ProtokeDirector"]),
    .library(name: "ProtokeCharacter", targets: ["ProtokeCharacter"]),
    .library(name: "ProtokeVoice", targets: ["ProtokeVoice"]),
    .library(name: "ProtokeRecognition", targets: ["ProtokeRecognition"]),
    .library(name: "ProtokeSeparation", targets: ["ProtokeSeparation"]),
    .library(name: "ProtokeBackend", targets: ["ProtokeBackend"]),
    .executable(name: "protokecheck", targets: ["protokecheck"]),
    .executable(name: "protoke", targets: ["protoke"]),
    .executable(name: "protokealign", targets: ["protokealign"]),
]
// macOS brings SQLite as a module. Elsewhere it is opened at run time, like ONNX Runtime.
#if os(macOS)
let sqlite: [Target.Dependency] = []
#else
let sqlite: [Target.Dependency] = ["CSQLite"]
#endif
// The experimental pilot is qualified on the Mac alone and is never built elsewhere.
#if os(macOS)
let pilot: [String] = []
#else
let pilot = ["CompetingClaims", "Decision", "FFT", "Features", "GraphemeMapping", "Models", "OccurrenceFeatures", "Occurrences", "OwnershipModels", "Pitch",
             "PronunciationAnalysis", "PronunciationLattice", "ProtectedPresentation", "Syllables", "WordOwnership"].map { "Pilot\($0).swift" } + ["NativeAcousticPilot.swift"]
#endif
// What is heard in a sound is acoustic-core's work: running models, phonemes, and where sounds start inside words.
// Exactly this version, because its answers were compared. PROTOKE_ACOUSTIC_CORE names a folder to work on it instead.
if let folder = ProcessInfo.processInfo.environment["PROTOKE_ACOUSTIC_CORE"], !folder.isEmpty {
    dependencies.append(.package(path: folder))
} else {
    dependencies.append(.package(url: "https://github.com/snepssen/acoustic-core", exact: "0.3.2"))
}
func core(_ name: String) -> Target.Dependency { .product(name: name, package: "acoustic-core") }
let acoustics: [Target.Dependency] = [core("AcousticSignal"), core("PhonemeRecognition"), core("SoundTiming"), "ProtokePhonetics", "ProtokePerformance", "ProtokeOnnx", "ProtokeAudio", "ProtokeNumerics", "ProtokeProject"]
var targets: [Target] = [
    .target(name: "ProtokeCore"),
    // Projects, discovery, qualification and helpers: Foundation only, so the
    // macOS, Linux and command-line clients share one implementation.
    .target(name: "ProtokeProject", dependencies: ["CPlatform"]),
    // The few things Foundation does not do the same way everywhere, for POSIX and Windows.
    .target(name: "CPlatform", linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
    .testTarget(name: "ProtokeProjectTests", dependencies: ["ProtokeProject", "CPlatform"]),
    // Python's random, round and sum, bit for bit: shared by the ports below.
    .target(name: "ProtokeNumerics"),
    .target(name: "ProtokeDirector", dependencies: ["ProtokeProject", "ProtokeNumerics"]),
    .testTarget(name: "ProtokeDirectorTests", dependencies: ["ProtokeDirector", "ProtokeNumerics"]),
    .target(name: "ProtokeCharacter", dependencies: ["ProtokeProject", "ProtokeNumerics"]),
    .testTarget(name: "ProtokeCharacterTests", dependencies: ["ProtokeCharacter", "ProtokeNumerics"]),
    .target(name: "ProtokeAudio"),
    .testTarget(name: "ProtokeAudioTests", dependencies: ["ProtokeAudio"]),
    // What the performer hears: the voice, the beat and the acoustic evidence.
    .target(name: "ProtokeVoice", dependencies: ["ProtokeAudio", "ProtokeNumerics"]),
    .testTarget(name: "ProtokeVoiceTests", dependencies: ["ProtokeVoice", "ProtokeNumerics"]),
    // ONNX Runtime is opened at run time, never linked. This says where Protoke keeps it.
    .target(name: "ProtokeOnnx", dependencies: [core("ModelRuntime")], exclude: ["ONNX-Runtime-LICENSE.txt"]),
    .target(name: "ProtokeRecognition", dependencies: ["ProtokeOnnx", "ProtokeNumerics"]),
    .testTarget(name: "ProtokeRecognitionTests", dependencies: ["ProtokeRecognition", "ProtokeOnnx"]),
    // The voice and its accompaniment out of a mix. It knows nothing of songs or projects.
    .target(name: "ProtokeSeparation", dependencies: ["ProtokeOnnx", "ProtokeAudio", "ProtokeNumerics"]),
    .testTarget(name: "ProtokeSeparationTests", dependencies: ["ProtokeSeparation", "ProtokeAudio"]),
    // A prepared song: its document, timing, lyric display and composition.
    .target(name: "ProtokeStudio", dependencies: ["ProtokeComposition", "ProtokePerformance", "ProtokeProject", "ProtokeNumerics", "ProtokeDirector", "ProtokeCharacter", "ProtokeVoice", "ProtokeAudio"]),
    .testTarget(name: "ProtokeStudioTests", dependencies: ["ProtokeComposition", "ProtokeStudio", "ProtokeDirector", "ProtokeProject", "ProtokeNumerics"]),
    // The studio's operations without Python, behind the interface in ProtokeCore.
    .target(name: "ProtokeBackend", dependencies: sqlite + ["CPlatform", "ProtokeCore", "ProtokeProject", "ProtokeCharacter", "ProtokeNumerics", "ProtokeOnnx", "ProtokeStudio", "ProtokeDirector"]),
    .testTarget(name: "ProtokeBackendTests", dependencies: ["ProtokeBackend", "ProtokeCore", "ProtokeDirector", "ProtokeProject"]),
    .executableTarget(name: "protoke", dependencies: ["CPlatform", "ProtokeBackend", "ProtokeCore", "ProtokeProject", "ProtokeStudio", "ProtokeDirector", "ProtokeCharacter", "ProtokeRecognition", "ProtokeOnnx", "ProtokeAudio", "ProtokeVoice", "ProtokeSeparation"]),
    // The music-lyrics and phoneme models, and what the analysis hears between words.
    .target(name: "ProtokeAcoustics", dependencies: acoustics, exclude: pilot),
    .testTarget(name: "ProtokeAcousticsTests", dependencies: [core("SoundTiming"), "ProtokeAcoustics", "ProtokeNumerics"]),
    .executableTarget(name: "protokealign", dependencies: ["ProtokeAcoustics", "ProtokePhonetics", "ProtokePerformance", "ProtokeProject"]),
    .target(name: "ProtokeComposition"),
    .testTarget(name: "ProtokeCompositionTests", dependencies: ["ProtokeComposition"]),
    .target(name: "ProtokePhonetics"),
    .target(name: "ProtokePerformance"),
    .testTarget(name: "ProtokePerformanceTests", dependencies: ["ProtokePerformance"]),
    .executableTarget(name: "protokecheck", dependencies: ["ProtokeCore"]),
    .testTarget(name: "ProtokeCoreTests", dependencies: ["ProtokeCore"]),
    .testTarget(name: "ProtokePhoneticsTests", dependencies: ["ProtokePhonetics"]),
]
#if os(macOS)
products.append(.executable(name: "ProtokeMac", targets: ["ProtokeMac"]))
products.append(.executable(name: "protokerender", targets: ["protokerender"]))
targets.append(.target(name: "ProtokeASS"))
targets.append(.target(name: "ProtokeMetal", dependencies: ["ProtokeComposition", "ProtokeASS"]))
targets.append(.executableTarget(name: "protokerender", dependencies: ["ProtokeMetal", "ProtokeComposition"]))
products.append(.executable(name: "protokepilot", targets: ["protokepilot"]))
targets.append(.executableTarget(name: "protokepilot", dependencies: ["ProtokeAcoustics"]))
targets.append(.executableTarget(name: "ProtokeMac", dependencies: ["ProtokeBackend", "ProtokeCore", "ProtokeProject", "ProtokeAcoustics", "ProtokePhonetics", "ProtokeMetal", "ProtokeComposition"]))

// Speech recognition on MLX, only when asked for: PROTOKE_MLX_SWIFT=1 fetches the
// release its words were compared on, and a path uses a checkout already here
// (with swift-numerics beside it). Without it the app recognises with ONNX.
if let source = ProcessInfo.processInfo.environment["PROTOKE_MLX_SWIFT"], !source.isEmpty {
    if source == "1" {
        dependencies.append(.package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.32.3"))
    } else {
        dependencies.append(.package(path: source))
        dependencies.append(.package(path: source + "/../swift-numerics"))
    }
    let mlx = Target.Dependency.product(name: "MLX", package: "mlx-swift")
    products.append(.executable(name: "protokehear", targets: ["protokehear"]))
    targets.append(.target(name: "ProtokeMLX", dependencies: ["ProtokeRecognition", mlx], exclude: ["LICENSE-parakeet-mlx.txt"]))
    targets.append(.executableTarget(name: "protokehear", dependencies: ["ProtokeMLX", "ProtokeRecognition"]))
    targets.append(.testTarget(name: "ProtokeMLXTests", dependencies: ["ProtokeMLX", "ProtokeRecognition", mlx]))
}
#else
targets.append(.target(name: "CSQLite", dependencies: ["CPlatform"]))
#endif

let package = Package(
    name: "Protoke",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
