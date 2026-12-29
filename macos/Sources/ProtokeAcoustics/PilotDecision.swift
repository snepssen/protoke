import Foundation

/// The occurrence engine's thresholds. The defaults are the qualified E24 pilot's and stay in force unless a
/// decision file is named. The file is versioned and hashed on its own, apart from the weights.
struct PilotDecision: Decodable, Equatable {
    let schema: String
    let onset: Float
    let release: Float
    let state: Double
    let spacingMs: Double
    let accept: Double

    static let qualified = PilotDecision(schema: "protoke.e36.decision/1", onset: 0.38, release: 0.38, state: 0.32, spacingMs: 68, accept: 0.50)

    static func load(_ file: URL) throws -> Self {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size < 1_000_000 else { throw NativeAcousticPilot.Failure.model }
        let d = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file)), open = 0.0..<1.0
        guard d.schema == qualified.schema, d.onset > 0, d.onset < 1, d.release > 0, d.release < 1, open.contains(d.state), open.contains(d.accept),
              (28...200).contains(d.spacingMs) else { throw NativeAcousticPilot.Failure.model }
        return d
    }
}
