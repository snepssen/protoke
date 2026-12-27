import Foundation
import ProtokeProject

/// What this computer can prepare a song with: the recognisers, the
/// analysers and their models. Finding out starts tools and reads checksums,
/// so it is asked for only when something is prepared.
public struct PreparationTools: Sendable {
    public struct Recogniser: Sendable {
        public let name: String, label: String
        /// The pinned model's revision, a part of what its words are kept under.
        public let revision: String
        /// The program and arguments up to the samples.
        public let command: [String]
        /// The runtime inside the app, when it runs here.
        public let runtime: String?
        public let hasModel: Bool
        /// Python packages whose words for the same model stay valid.
        public let earlier: [[(name: String, version: String)]]
        public init(name: String, label: String, revision: String, command: [String], runtime: String?, hasModel: Bool, earlier: [[(name: String, version: String)]]) {
            (self.name, self.label, self.revision, self.command, self.runtime, self.hasModel, self.earlier) = (name, label, revision, command, runtime, hasModel, earlier)
        }
        public var isUsable: Bool { runtime != nil && hasModel && !command.isEmpty }
    }

    /// One analysis of `protokealign`, and whether it can run.
    public struct Analysis: Sendable {
        /// `ready`, or the status a stage reports instead (`stage_health.py`).
        public var state = StageStatus.runtimeAbsent
        public var folder = ""
        public init(state: String = StageStatus.runtimeAbsent, folder: String = "") { (self.state, self.folder) = (state, folder) }
    }

    /// Splits a recording into the voice and the rest.
    public struct Separator: Sendable {
        /// The program and arguments up to the outputs.
        public let command: [String]
        /// The model and runtime, a part of what the voice is kept under.
        public let identity: String
        public let hasModel: Bool
        public init(command: [String], identity: String, hasModel: Bool) { (self.command, self.identity, self.hasModel) = (command, identity, hasModel) }
    }

    /// Best first.
    public var recognisers: [Recogniser] = []
    /// Whether MacWhisper's command-line tool is installed.
    public var hasMacWhisper = false
    public var separator: Separator?
    public var aligner: String?
    /// The ONNX Runtime `protokealign` opens.
    public var alignerRuntime: String?
    public var music = Analysis(), phonemes = Analysis()
    public var espeak: String?
    public var pilot: String?, pilotModels = ""
    /// The model for experimental timing inside words, if there is one.
    public var wordSounds: String?
    /// For the tools: where they find what belongs to them.
    public var environment: [String: String]?
    public init() {}
}

/// The words of `stage_health.py` for what a stage did.
public enum StageStatus {
    public static let succeeded = "succeeded", reused = "reused", disabled = "disabled", kept = "kept", notNeeded = "not-needed", fallback = "fallback"
    public static let modelAbsent = "model-absent", modelIncompatible = "model-incompatible", runtimeAbsent = "runtime-absent"
    public static let runtimeIncompatible = "runtime-incompatible", qualification = "qualification-mismatch", failed = "failed", ready = "ready"
}
