// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = [
    .library(name: "ProtokeCore", targets: ["ProtokeCore"]),
    .executable(name: "protokecheck", targets: ["protokecheck"]),
]
var targets: [Target] = [
    .target(name: "ProtokeCore"),
    .executableTarget(name: "protokecheck", dependencies: ["ProtokeCore"]),
    .testTarget(name: "ProtokeCoreTests", dependencies: ["ProtokeCore"]),
]
#if os(macOS)
products.append(.executable(name: "ProtokeMac", targets: ["ProtokeMac"]))
targets.append(.executableTarget(name: "ProtokeMac", dependencies: ["ProtokeCore"]))
#endif

let package = Package(
    name: "Protoke",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
