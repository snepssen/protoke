// swift-tools-version: 6.0
import PackageDescription
import class Foundation.ProcessInfo

var dependencies: [Package.Dependency] = []

var products: [Product] = [
    .library(name: "ProtokeCore", targets: ["ProtokeCore"]),
    .library(name: "ProtokeComposition", targets: ["ProtokeComposition"]),
    .library(name: "ProtokePhonetics", targets: ["ProtokePhonetics"]),
    .library(name: "ProtokePerformance", targets: ["ProtokePerformance"]),
    .executable(name: "protokecheck", targets: ["protokecheck"]),
]
var targets: [Target] = [
    .target(name: "ProtokeCore"),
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
products.append(.executable(name: "protokealign", targets: ["protokealign"]))
var acoustics: [Target.Dependency] = ["ProtokePhonetics", "ProtokePerformance"]
if let runtime = ProcessInfo.processInfo.environment["PROTOKE_ONNX_PACKAGE"], !runtime.isEmpty {
    dependencies.append(.package(name: "protoke-onnx", path: runtime))
    acoustics.append(.product(name: "onnxruntime", package: "protoke-onnx"))
}
targets.append(.target(name: "ProtokeAcoustics", dependencies: acoustics))
targets.append(.executableTarget(name: "protokealign", dependencies: ["ProtokeAcoustics", "ProtokePhonetics", "ProtokePerformance"]))
targets.append(.executableTarget(name: "ProtokeMac", dependencies: ["ProtokeCore", "ProtokeAcoustics", "ProtokePhonetics", "ProtokeMetal", "ProtokeComposition"]))
#endif

let package = Package(
    name: "Protoke",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
