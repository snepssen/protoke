import Foundation
import ProtokeProject

/// Download progress as `progress:FRACTION MESSAGE` lines on standard error,
/// a few times a second.
final class InstallReport: @unchecked Sendable {
    private let model: PinnedModel
    private let lock = NSLock()
    private var last = Date.distantPast

    init(_ model: PinnedModel) { self.model = model }

    func arrived(_ bytes: Int64) {
        lock.lock()
        defer { lock.unlock() }
        guard bytes == model.bytes || Date().timeIntervalSince(last) > 0.25 else { return }
        last = Date()
        let fraction = Double(bytes) / Double(max(1, model.bytes))
        let text = "Downloading the \(model.title) · \(Self.size(bytes)) of \(Self.size(model.bytes))"
        FileHandle.standardError.write(Data("progress:\(fraction) \(text)\n".utf8))
    }

    private static func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.2f GB", Double(bytes) / 1e9) : "\(bytes / 1_000_000) MB"
    }
}
