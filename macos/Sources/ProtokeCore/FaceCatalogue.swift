public struct FacePreset: Decodable, Identifiable, Sendable {
    public let name: String
    public let label: String
    public let builtin: Bool
    public let dials: StudioSettings
    public var id: String { name }
}

public struct FaceCatalogue: Decodable, Sendable {
    public let presets: [FacePreset]
}

public struct FaceFrames: Decodable, Sendable {
    public struct Frame: Decodable, Sendable {
        public let shapes: [[[Double]]]
        public let offset: [Double]
        public let tilt: Double
    }

    public let frames: [Frame]
    public let fps: Double
    public let unit: Double
}
