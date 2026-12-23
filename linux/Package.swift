// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ProtokeLinux",
    products: [.executable(name: "ProtokeGTK", targets: ["ProtokeGTK"])],
    dependencies: [.package(path: "../macos")],
    targets: [
        .systemLibrary(name: "CGtk", pkgConfig: "gtk4", providers: [.apt(["libgtk-4-dev"])]),
        .systemLibrary(name: "CGStreamer", pkgConfig: "gstreamer-1.0", providers: [.apt(["libgstreamer1.0-dev"])]),
        .executableTarget(name: "ProtokeGTK", dependencies: [
            "CGtk", "CGStreamer", .product(name: "ProtokeCore", package: "macos"),
            .product(name: "ProtokeBackend", package: "macos"), .product(name: "ProtokeProject", package: "macos")
        ]),
    ],
    // GTK serializes signal handlers on GLib's main loop.
    swiftLanguageModes: [.v5]
)
