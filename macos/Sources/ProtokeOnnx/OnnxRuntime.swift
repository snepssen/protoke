import COnnxRuntime
import Foundation

public struct OnnxError: LocalizedError {
    public let errorDescription: String?
    public init(_ description: String) { errorDescription = description }
}

/// The part of ONNX Runtime's C API that Protoke's models need, on the CPU.
public final class OnnxRuntime {
    public let version: String
    fileprivate let api: OrtApi
    fileprivate var environment: OpaquePointer?
    fileprivate var memory: OpaquePointer?

    public init(library: URL) throws {
        var version: UnsafePointer<CChar>?, reason: UnsafePointer<CChar>?
        guard let api = protoke_ort_api(library.path, &version, &reason) else {
            throw OnnxError("ONNX Runtime could not be opened: \(reason.map { String(cString: $0) } ?? "unknown reason")")
        }
        self.api = api.pointee
        self.version = version.map { String(cString: $0) } ?? "unknown"
        try check(self.api.CreateEnv(ORT_LOGGING_LEVEL_WARNING, "protoke", &environment))
        try check(self.api.CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memory))
    }

    /// The runtime an app bundles, or the one `PROTOKE_ONNX_LIBRARY` names.
    public static func library(besides executable: URL?, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let named = environment["PROTOKE_ONNX_LIBRARY"], !named.isEmpty { return URL(fileURLWithPath: named) }
        let folder = executable?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        return ["Frameworks/libonnxruntime.dylib", "lib/libonnxruntime.so", "lib/onnxruntime.dll"].compactMap { folder?.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    deinit {
        if let memory { api.ReleaseMemoryInfo(memory) }
        if let environment { api.ReleaseEnv(environment) }
    }

    fileprivate func check(_ status: OpaquePointer?) throws {
        guard let status else { return }
        defer { api.ReleaseStatus(status) }
        throw OnnxError("ONNX Runtime: \(api.GetErrorMessage(status).map { String(cString: $0) } ?? "unknown error")")
    }
}

/// A tensor owned by the runtime, or one that borrows Swift storage for as
/// long as `owner` lives.
public final class Tensor {
    fileprivate let runtime: OnnxRuntime
    fileprivate let value: OpaquePointer
    private let storage: UnsafeMutableRawPointer?
    public let shape: [Int]

    fileprivate init(runtime: OnnxRuntime, owned value: OpaquePointer) throws {
        self.runtime = runtime
        self.value = value
        storage = nil
        var info: OpaquePointer?, count = 0
        try runtime.check(runtime.api.GetTensorTypeAndShape(value, &info))
        defer { runtime.api.ReleaseTensorTypeAndShapeInfo(info) }
        try runtime.check(runtime.api.GetDimensionsCount(info, &count))
        var dimensions = [Int64](repeating: 0, count: count)
        try runtime.check(runtime.api.GetDimensions(info, &dimensions, count))
        shape = dimensions.map(Int.init)
    }

    public init<Element>(_ runtime: OnnxRuntime, _ elements: [Element], shape: [Int]) throws {
        let type: ONNXTensorElementDataType
        switch Element.self {
        case is Float.Type: type = ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT
        case is Int64.Type: type = ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64
        case is Int32.Type: type = ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32
        default: throw OnnxError("Unsupported tensor type.")
        }
        guard elements.count == shape.reduce(1, *) else { throw OnnxError("A tensor's size does not match its shape.") }
        let bytes = elements.count * MemoryLayout<Element>.stride
        let storage = UnsafeMutableRawPointer.allocate(byteCount: max(bytes, 1), alignment: 64)
        elements.withUnsafeBytes { if let base = $0.baseAddress { storage.copyMemory(from: base, byteCount: bytes) } }
        var value: OpaquePointer?
        do {
            try runtime.check(runtime.api.CreateTensorWithDataAsOrtValue(
                runtime.memory, storage, bytes, shape.map(Int64.init), shape.count, type, &value))
        } catch {
            storage.deallocate()
            throw error
        }
        guard let value else { storage.deallocate(); throw OnnxError("ONNX Runtime returned no tensor.") }
        self.runtime = runtime
        self.value = value
        self.storage = storage
        self.shape = shape
    }

    deinit {
        runtime.api.ReleaseValue(value)
        storage?.deallocate()
    }

    /// The elements in place. The caller names the type the model declares.
    public func withElements<Element, Result>(_: Element.Type, _ body: (UnsafeBufferPointer<Element>) throws -> Result) throws -> Result {
        var data: UnsafeMutableRawPointer?
        try runtime.check(runtime.api.GetTensorMutableData(value, &data))
        let count = shape.reduce(1, *)
        guard let data else { throw OnnxError("A tensor holds no data.") }
        return try body(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Element.self), count: count))
    }
}

public final class OnnxSession {
    public let runtime: OnnxRuntime
    private var session: OpaquePointer?

    /// `threads` of nil leaves the choice to the runtime. Without `optimised`
    /// the model's operations run exactly as they were saved.
    public init(_ runtime: OnnxRuntime, model: URL, threads: Int? = nil, optimised: Bool = true) throws {
        self.runtime = runtime
        var options: OpaquePointer?
        try runtime.check(runtime.api.CreateSessionOptions(&options))
        defer { runtime.api.ReleaseSessionOptions(options) }
        if let threads { try runtime.check(runtime.api.SetIntraOpNumThreads(options, Int32(threads))) }
        try runtime.check(runtime.api.SetSessionGraphOptimizationLevel(options, optimised ? ORT_ENABLE_ALL : ORT_DISABLE_ALL))
        #if os(Windows)
        try model.path.withCString(encodedAs: UTF16.self) { try runtime.check(runtime.api.CreateSession(runtime.environment, $0, options, &session)) }
        #else
        try runtime.check(runtime.api.CreateSession(runtime.environment, model.path, options, &session))
        #endif
    }

    deinit { if let session { runtime.api.ReleaseSession(session) } }

    /// The declared shape of an input; free dimensions are -1.
    public func inputShape(_ name: String) throws -> [Int] {
        var count = 0
        try runtime.check(runtime.api.SessionGetInputCount(session, &count))
        var allocator: UnsafeMutablePointer<OrtAllocator>?
        try runtime.check(runtime.api.GetAllocatorWithDefaultOptions(&allocator))
        for index in 0..<count {
            var text: UnsafeMutablePointer<CChar>?
            try runtime.check(runtime.api.SessionGetInputName(session, index, allocator, &text))
            guard let text else { continue }
            let found = String(cString: text) == name
            try runtime.check(runtime.api.AllocatorFree(allocator, text))
            guard found else { continue }
            var info: OpaquePointer?, tensor: OpaquePointer?, rank = 0
            try runtime.check(runtime.api.SessionGetInputTypeInfo(session, index, &info))
            defer { runtime.api.ReleaseTypeInfo(info) }
            try runtime.check(runtime.api.CastTypeInfoToTensorInfo(info, &tensor))
            try runtime.check(runtime.api.GetDimensionsCount(tensor, &rank))
            var dimensions = [Int64](repeating: 0, count: rank)
            try runtime.check(runtime.api.GetDimensions(tensor, &dimensions, rank))
            return dimensions.map(Int.init)
        }
        throw OnnxError("The model has no input named \(name).")
    }

    /// `releasingMemory` returns working memory to the system after the run,
    /// which bounds the peak when a long song is processed in windows.
    public func run(_ inputs: [(String, Tensor)], outputs: [String], releasingMemory: Bool = false) throws -> [Tensor] {
        var options: OpaquePointer?
        if releasingMemory {
            try runtime.check(runtime.api.CreateRunOptions(&options))
            try runtime.check(runtime.api.AddRunConfigEntry(options, "memory.enable_memory_arena_shrinkage", "cpu:0"))
        }
        defer { if let options { runtime.api.ReleaseRunOptions(options) } }
        let inputNames = inputs.map { strdup($0.0) }, outputNames = outputs.map { strdup($0) }
        defer { (inputNames + outputNames).forEach { free($0) } }
        let values = inputs.map { Optional($0.1.value) }
        var results = [OpaquePointer?](repeating: nil, count: outputs.count)
        try withExtendedLifetime(inputs) {
            try runtime.check(runtime.api.Run(session, options, inputNames.map { UnsafePointer($0) }, values, values.count,
                                              outputNames.map { UnsafePointer($0) }, outputs.count, &results))
        }
        return try results.map {
            guard let value = $0 else { throw OnnxError("The model returned no output.") }
            return try Tensor(runtime: runtime, owned: value)
        }
    }
}
