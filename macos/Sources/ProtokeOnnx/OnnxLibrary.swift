import Foundation
/// The runtime itself is acoustic-core's. Whoever imports this module gets it along.
@_exported import ModelRuntime

extension OnnxRuntime {
    /// The runtime an app bundles, or the one `PROTOKE_ONNX_LIBRARY` names.
    public static func library(besides executable: URL?, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let named = environment["PROTOKE_ONNX_LIBRARY"], !named.isEmpty { return URL(fileURLWithPath: named) }
        let folder = executable?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        return ["Frameworks/libonnxruntime.dylib", "lib/libonnxruntime.so", "lib/onnxruntime.dll"].compactMap { folder?.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
