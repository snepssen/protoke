import Foundation
import Metal
import MetalKit
import ProtokeComposition

/// The stage: effects drawn one after another in 16-bit linear light, over an artwork or behind a character.
/// `portable/src/stage/mod.rs` does the same for the other systems, from the same shaders.
///
/// What moves when is decided before a song is drawn, and stands in its score. This only draws.
final class MetalStage {
    /// The places of `Stage` in `prelude.wgsl`, as numbers.
    private static let head = 8, colours = StageShaders.colours * 4, places = StageShaders.places, events = StageShaders.events * 4
    private static let size = head + colours + places + events

    private struct Pass { let pipeline: any MTLRenderPipelineState, out: String?, scale: Float, inputs: [String] }
    private struct Effect { let doc: Composition.Stage.Effect, made: StageShaders.Effect, passes: [Pass], score: PerformanceScore }
    private struct Room { let size: SIMD2<Int>, light: [any MTLTexture], parts: [[String: any MTLTexture]] }

    private let device: any MTLDevice, doc: Composition.Stage, score: PerformanceScore
    private let begin, finish: any MTLRenderPipelineState
    private let effects: [Effect], black, noise: any MTLTexture, art, regions, matte, letters: (any MTLTexture)?
    private let clamp, wrap: any MTLSamplerState
    private var room: Room?
    private(set) var bytes = 0

    init(_ doc: Composition.Stage, baseURL: URL, device: any MTLDevice, output: MTLPixelFormat) throws {
        (self.doc, self.device) = (doc, device)
        func place(_ path: String) -> URL { path.hasPrefix("/") ? URL(fileURLWithPath: path) : baseURL.appendingPathComponent(path) }
        let score = try Self.score(place(doc.score))
        self.score = score
        let loader = MTKTextureLoader(device: device)
        func picture(_ path: String?) throws -> (any MTLTexture)? {
            guard let path else { return nil }
            let texture = try loader.newTexture(URL: place(path), options: [.SRGB: false, .origin: MTKTextureLoader.Origin.topLeft])
            guard texture.width <= 4096, texture.height <= 4096 else { throw RenderFailure.resource("Artwork exceeds the native texture budget. Prepare a smaller image.") }
            return texture
        }
        (art, regions, matte, letters) = (try picture(doc.art), try picture(doc.regions), try picture(doc.matte), try picture(doc.letters))
        func small(_ side: Int, _ data: [UInt8]) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: false)
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else { throw RenderFailure.resource("The stage could not be allocated.") }
            texture.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: data, bytesPerRow: side * 4)
            return texture
        }
        black = try small(1, [0, 0, 0, 255])
        noise = try small(16, Self.lattice(UInt32(truncatingIfNeeded: score.seed) &+ 7))
        func sampler(_ mode: MTLSamplerAddressMode) throws -> any MTLSamplerState {
            let descriptor = MTLSamplerDescriptor()
            (descriptor.minFilter, descriptor.magFilter, descriptor.sAddressMode, descriptor.tAddressMode) = (.linear, .linear, mode, mode)
            guard let made = device.makeSamplerState(descriptor: descriptor) else { throw RenderFailure.resource("The stage could not be allocated.") }
            return made
        }
        (clamp, wrap) = (try sampler(.clampToEdge), try sampler(.repeat))
        let made = try doc.effects.map { item -> (Composition.Stage.Effect, StageShaders.Effect, PerformanceScore) in
            guard let effect = StageShaders.effects[item.effect] else { throw RenderFailure.unavailable("Unknown stage effect \(item.effect).") }
            let known = Set(effect.params.map(\.0))
            guard known.isSuperset(of: (item.values ?? [:]).keys), known.isSuperset(of: (item.tracks ?? [:]).keys), known.isSuperset(of: (item.scale ?? [:]).keys) else {
                throw RenderFailure.unavailable("The stage effect \(item.effect) was given something it does not have.")
            }
            let own = try item.score.map { try Self.score(place($0)) } ?? score
            for track in (item.tracks ?? [:]).values where own.tracks[track] == nil { throw RenderFailure.resource("The score has no track \(track).") }
            for track in [doc.mood, doc.castX, doc.castY].compactMap({ $0 }) where score.tracks[track] == nil { throw RenderFailure.resource("The score has no track \(track).") }
            return (item, effect, own)
        }
        let pipelines = try Self.pipelines(Set(doc.effects.map(\.effect)), device: device, output: output)
        (begin, finish) = (pipelines["begin"]![0], pipelines["finish"]![0])
        effects = made.map { item, effect, own in
            let passes = effect.particles > 0 ? [StageShaders.Pass(out: nil, scale: 1, inputs: [])] : effect.passes
            return Effect(doc: item, made: effect, passes: zip(passes, pipelines[item.effect]!).map { Pass(pipeline: $1, out: $0.out, scale: $0.scale, inputs: $0.inputs) }, score: own)
        }
    }

    // MARK: Kept between compositions

    // A change of the look makes a new compositor. Neither the shaders nor the score are prepared again for it.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: [any MTLRenderPipelineState]] = [:]
    nonisolated(unsafe) private static var recent: [(path: String, size: Int, score: PerformanceScore)] = []

    private static func score(_ url: URL) throws -> PerformanceScore {
        // A score's file is named after its content.
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        if let known = lock.withLock({ recent.first { $0.path == url.path && $0.size == size } }) { return known.score }
        let score = try PerformanceScore(Data(contentsOf: url))
        lock.withLock { recent = Array(([(url.path, size, score)] + recent).prefix(3)) }
        return score
    }

    private static func pipelines(_ effects: Set<String>, device: any MTLDevice, output: MTLPixelFormat) throws -> [String: [any MTLRenderPipelineState]] {
        let names = ["begin", "finish"] + effects.sorted()
        func key(_ name: String) -> String { "\(device.registryID) \(output.rawValue) \(name)" }
        let missing = lock.withLock { names.filter { known[key($0)] == nil } }
        let results = UnsafeResults(count: missing.count)
        DispatchQueue.concurrentPerform(iterations: missing.count) { i in results.values[i] = Result { try make(missing[i], device: device, output: output) } }
        for (name, result) in zip(missing, results.values) { let made = try result!.get(); lock.withLock { known[key(name)] = made } }
        return lock.withLock { Dictionary(uniqueKeysWithValues: names.map { ($0, known[key($0)]!) }) }
    }
    /// Each slot is written by one iteration only.
    private final class UnsafeResults: @unchecked Sendable {
        let values: UnsafeMutableBufferPointer<Result<[any MTLRenderPipelineState], any Error>?>
        init(count: Int) { values = .allocate(capacity: count); values.initialize(repeating: nil) }
        deinit { values.deinitialize(); values.deallocate() }
    }

    private static func make(_ name: String, device: any MTLDevice, output: MTLPixelFormat) throws -> [any MTLRenderPipelineState] {
        let effect = StageShaders.effects[name]
        let library = try device.makeLibrary(source: effect?.source ?? (name == "begin" ? StageShaders.begin : StageShaders.finish), options: nil)
        func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, adds: Bool = false) throws -> any MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            (descriptor.vertexFunction, descriptor.fragmentFunction) = (library.makeFunction(name: vertex), library.makeFunction(name: fragment))
            let target = descriptor.colorAttachments[0]!
            target.pixelFormat = format
            if adds {
                target.isBlendingEnabled = true
                (target.sourceRGBBlendFactor, target.destinationRGBBlendFactor) = (.one, .oneMinusSourceAlpha)
                (target.sourceAlphaBlendFactor, target.destinationAlphaBlendFactor) = (.one, .oneMinusSourceAlpha)
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard let effect else { return [try pipeline("screen", name, name == "begin" ? .rgba16Float : output)] }
        if effect.particles > 0 { return [try pipeline("dots", "dotted", .rgba16Float, adds: true)] }
        // naga ends a name with an underscore when it ends with a digit.
        return try effect.passes.indices.map { try pipeline("screen", "stage\($0)_", .rgba16Float) }
    }

    /// The lattice of four smooth noises, 16 × 16: `wave4` draws the curves between its points.
    static func lattice(_ seed: UInt32) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16 * 16 * 4)
        for channel in 0..<4 {
            var s = seed &* 747_796_405 &+ 2_891_336_453 &* UInt32(channel + 1)
            for cell in 0..<256 {
                s ^= s << 13; s ^= s >> 17; s ^= s << 5
                out[cell * 4 + channel] = UInt8(s >> 24)
            }
        }
        return out
    }

    // MARK: A frame

    /// Where the character stands at a time, away from its own place.
    func cast(at time: Int64) -> SIMD2<Float> { SIMD2(doc.castX.map { score.value($0, at: time) } ?? 0, doc.castY.map { score.value($0, at: time) } ?? 0) }

    private func texture(_ size: SIMD2<Int>) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size.x, height: size.y, mipmapped: false)
        (descriptor.usage, descriptor.storageMode) = ([.renderTarget, .shaderRead], .private)
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw RenderFailure.resource("The stage could not be allocated.") }
        bytes += texture.allocatedSize
        return texture
    }

    private func room(_ size: SIMD2<Int>) throws -> Room {
        if let room, room.size == size { return room }
        room = nil
        bytes = 0
        let made = Room(size: size, light: [try texture(size), try texture(size)], parts: try effects.map { effect in
            var parts: [String: any MTLTexture] = [:]
            for pass in effect.passes {
                guard let name = pass.out else { continue }
                func part(_ v: Int) -> Int { max(2, Int((Float(v) * pass.scale).rounded())) }
                parts[name] = try texture(SIMD2(part(size.x), part(size.y)))
            }
            return parts
        })
        room = made
        return made
    }

    /// Draws one frame into `target`: the stage, the character where the effects put it, and the lyrics over it all.
    func draw(time: Int64, face: any MTLTexture, lyrics: any MTLTexture, backdrop: (any MTLTexture)? = nil, into target: any MTLTexture, with command: any MTLCommandBuffer) throws {
        let size = SIMD2(target.width, target.height), room = try room(size), full = SIMD2(Float(size.x), Float(size.y))
        let seconds = Double(time) / 1_000_000, clock = doc.clock ?? 0
        var base = [Float](repeating: 0, count: Self.size)
        base[0] = full.x; base[1] = full.y; base[2] = Float(seconds - clock); base[3] = Float(score.seed); base[4] = full.x; base[5] = full.y
        // Between two sets of colours, part of each.
        let sets = [doc.colours] + (doc.moods ?? []), mood = min(Float(sets.count - 1), max(0, doc.mood.map { score.value($0, at: time) } ?? 0))
        let first = sets[Int(mood)], second = sets[min(sets.count - 1, Int(mood) + 1)], part = mood - mood.rounded(.down)
        for i in first.indices {
            for c in 0..<3 { base[Self.head + i * 4 + c] = first[i][c] + (second[i][c] - first[i][c]) * part }
            base[Self.head + i * 4 + 3] = 1
        }
        for i in 0..<StageShaders.events { base[Self.head + Self.colours + Self.places + i * 4] = -1e6 }

        func paint(_ pipeline: any MTLRenderPipelineState, _ values: [Float], _ source: any MTLTexture, _ named: [any MTLTexture], into view: any MTLTexture, keeps: Bool = false, dots: Int = 0) throws {
            let pass = MTLRenderPassDescriptor(), attachment = pass.colorAttachments[0]!
            (attachment.texture, attachment.loadAction, attachment.storeAction) = (view, keeps ? .load : dots > 0 ? .clear : .dontCare, .store)
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw RenderFailure.resource("Could not start the Metal render pass.") }
            encoder.setRenderPipelineState(pipeline)
            let textures: [(any MTLTexture)?] = [source, backdrop ?? art ?? black, regions ?? black, matte ?? black, noise, face, lyrics] + (0..<3).map { $0 < named.count ? named[$0] : black } + [letters ?? black]
            encoder.setFragmentTextures(textures, range: 0..<11)
            encoder.setFragmentSamplerStates([clamp, wrap], range: 0..<2)
            values.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
            if dots > 0 {
                encoder.setVertexTextures(textures, range: 0..<11)
                encoder.setVertexSamplerStates([clamp, wrap], range: 0..<2)
                values.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: dots)
            } else { encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
            encoder.endEncoding()
        }

        var live = 0
        try paint(begin, base, black, [], into: room.light[live])
        for (effect, parts) in zip(effects, room.parts) {
            var own = base, isDark = false
            for (i, (name, standard)) in effect.made.params.enumerated() {
                let value = (effect.doc.tracks?[name].map { effect.score.value($0, at: time) } ?? effect.doc.values?[name] ?? standard) * (effect.doc.scale?[name] ?? 1)
                own[Self.head + Self.colours + i] = value
                if name == "gain", value <= 0 { isDark = true }
            }
            // An effect that gives nothing now costs nothing.
            if isDark { continue }
            if let events = effect.doc.events {
                for (i, event) in effect.score.latest(events, at: seconds, count: StageShaders.events).enumerated() {
                    let at = Self.head + Self.colours + Self.places + i * 4
                    own[at] = Float(Double(event.x) - clock); own[at + 1] = event.y; own[at + 2] = event.z; own[at + 3] = event.w
                }
            }
            for pass in effect.passes {
                let out = pass.out.flatMap { parts[$0] }, named = pass.inputs.compactMap { parts[$0] }
                own[0] = Float(out?.width ?? size.x); own[1] = Float(out?.height ?? size.y)
                if effect.made.particles > 0 { try paint(pass.pipeline, own, room.light[1 - live], named, into: room.light[live], keeps: true, dots: effect.made.particles) }
                else if let out { try paint(pass.pipeline, own, room.light[live], named, into: out) }
                else { try paint(pass.pipeline, own, room.light[live], named, into: room.light[1 - live]); live = 1 - live }
            }
        }
        try paint(finish, base, room.light[live], [], into: target)
    }
}
