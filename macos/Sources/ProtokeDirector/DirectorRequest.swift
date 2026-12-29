import Foundation
import ProtokeNumerics

public struct DirectorError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// One planning request, as the `protoke director plan` command reads it:
///
///     {"structure": {...}, "words": [...], "artwork": {...} | null,
///      "character": {...}, "native": {...}, "identity": {...},
///      "controls": {"intensity", "creativity", "aesthetic", "seed", "profile",
///                   "reducedMotion", "reducedFlashing", "artwork", "pitch",
///                   "locks", "width", "height"},
///      "composition": null | {"settings": {...}, "hasArtwork": bool},
///      "previous": plan | null, "still": false}
///
/// The answer is `{"plan": ..., "structure": ..., "summary": ...}`: the same
/// plan `director.plan26` returns and the enhanced structure that
/// `director_inputs.snapshot` stores. A still request answers
/// `{"plan": static_plan(layout)}`.
public enum DirectorRequest {
    public static func run(_ request: PyValue) throws -> PyDict {
        guard let r = request.dictValue else { throw DirectorError("The request is not an object.") }
        let controlsIn = r.get("controls", .dict(PyDict()))
        var c = Director.Controls()
        func text(_ key: String, _ fallback: String) throws -> String {
            let value = controlsIn.get(key, .str(fallback))
            guard let s = value.string else { throw DirectorError("Control \(key) must be text.") }
            return s
        }
        c.intensity = try text("intensity", c.intensity)
        c.creativity = try text("creativity", c.creativity)
        c.aesthetic = try text("aesthetic", c.aesthetic)
        c.profile = try text("profile", c.profile)
        c.artwork = try text("artwork", c.artwork)
        c.pitch = try text("pitch", c.pitch)
        c.generation = try text("generation", c.generation)
        if c.generation == "e58" {
            c.look = try text("look", c.look)
            c.dance = try text("dance", c.dance)
            c.subjects = try text("subjects", c.subjects)
            c.tier = try text("tier", c.tier)
            c.banks = [try text("bankLeft", c.banks[0]), try text("bankRight", c.banks[1])]
        }
        guard case .int(let seed) = controlsIn.get("seed", .int(1)) else { throw DirectorError("The seed must be an integer.") }
        c.seed = seed
        c.reducedMotion = controlsIn.get("reducedMotion", .bool(false)).truthy
        c.reducedFlashing = controlsIn.get("reducedFlashing", .bool(true)).truthy
        c.locks = controlsIn.get("locks", .list([])).listValue ?? []
        c.width = controlsIn.get("width", .int(1920))
        c.height = controlsIn.get("height", .int(1080))
        guard c.width.isNumber, c.height.isNumber else { throw DirectorError("The format must be numeric.") }

        let words = r.get("words", .list([])).listValue ?? []
        let artwork = r.get("artwork")
        var composition: PyDict?
        if let spec = r["composition"]?.dictValue {
            composition = Director.compositionLayout(spec.get("settings", .dict(PyDict())).dictValue ?? PyDict(),
                                                     artwork: artwork, hasWords: !words.isEmpty,
                                                     width: c.width.number!, height: c.height.number!,
                                                     hasArtwork: spec.get("hasArtwork").truthy)
        }
        if r.get("still").truthy {
            guard let composition else { throw DirectorError("A still plan needs a composition.") }
            return PyDict([("plan", .dict(Director.staticPlan(composition)))])
        }
        guard let structure = r["structure"]?.dictValue else { throw DirectorError("The request has no structure.") }
        let inputs = try DirectorInputs.fromAnalysis(
            structure: structure, words: words, artwork: artwork,
            character: r["character"]?.dictValue ?? PyDict(), native: r["native"]?.dictValue ?? PyDict(),
            identity: r["identity"]?.dictValue ?? PyDict())
        let plan = try Director.plan26(inputs, c, previous: r["previous"]?.dictValue, composition: composition)
        return PyDict([("plan", .dict(plan)), ("structure", .dict(inputs.structure)),
                       ("summary", .str(Director.summary(plan)))])
    }

    /// One composition request, as `protoke director compile` reads it:
    ///
    ///     {"plan": {...}, "structure": {...}, "artwork": {...} | null, "acoustic": bool,
    ///      "cover": path | null, "lyrics": path | null, "face": path | null,
    ///      "equaliser": path | null, "cache": folder, "duration": seconds}
    ///
    /// The answer is `{"layers": [...], "signals": [...], "assets": [...]}`; the
    /// caller draws each asset whose file does not exist yet.
    public static func compile(_ request: PyValue) throws -> PyDict {
        guard let plan = request["plan"]?.dictValue, let cache = request["cache"]?.string else {
            throw DirectorError("The request has no plan or cache folder.")
        }
        func path(_ key: String) throws -> String? {
            switch request.get(key) {
            case .none: return nil
            case .str(let value): return value
            default: throw DirectorError("\(key) must be a path.")
            }
        }
        return try DirectorCompiler.compile(.init(
            plan: plan, structure: request["structure"]?.dictValue ?? PyDict(), cover: path("cover"), lyrics: path("lyrics"),
            face: path("face"), equaliser: path("equaliser"), artwork: request.get("artwork"),
            acoustic: request.get("acoustic").truthy, cache: cache, duration: request.get("duration"))).dictionary
    }
}
