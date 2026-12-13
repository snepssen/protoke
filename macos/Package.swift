// swift-tools-version: 6.0
import PackageDescription
import class Foundation.ProcessInfo

var dependencies: [Package.Dependency] = []

var products: [Product] = [
    .library(name: "ProtokeCore", targets: ["ProtokeCore"]),
    .library(name: "ProtokePhonetics", targets: ["ProtokePhonetics"]),
    .executable(name: "protokecheck", targets: ["protokecheck"]),
]
var targets: [Target] = [
    .target(name: "ProtokeCore"),
    .target(name: "ProtokePhonetics"),
    .executableTarget(name: "protokecheck", dependencies: ["ProtokeCore"]),
    .testTarget(name: "ProtokeCoreTests", dependencies: ["ProtokeCore"]),
    .testTarget(name: "ProtokePhoneticsTests", dependencies: ["ProtokePhonetics"]),
]
#if os(macOS)
products.append(.executable(name: "ProtokeMac", targets: ["ProtokeMac"]))
products.append(.executable(name: "protokealign", targets: ["protokealign"]))
var acoustics: [Target.Dependency] = ["ProtokePhonetics"]
if let runtime = ProcessInfo.processInfo.environment["PROTOKE_ONNX_PACKAGE"], !runtime.isEmpty {
    dependencies.append(.package(name: "protoke-onnx", path: runtime))
    acoustics.append(.product(name: "onnxruntime", package: "protoke-onnx"))
}
targets.append(.target(name: "ProtokeAcoustics", dependencies: acoustics))
targets.append(.executableTarget(name: "protokealign", dependencies: ["ProtokeAcoustics", "ProtokePhonetics"]))
targets.append(.executableTarget(name: "ProtokeMac", dependencies: ["ProtokeCore", "ProtokeAcoustics", "ProtokePhonetics"]))
#endif

let package = Package(
    name: "Protoke",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
