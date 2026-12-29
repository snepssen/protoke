import Foundation
import Metal
import MetalKit
import ProtokeASS
import ProtokeComposition

public enum RenderFailure: LocalizedError {
    case unavailable(String), resource(String), encoder(String)
    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .resource(let message), .encoder(let message): message
        }
    }
}

struct Quad {
    var rect: SIMD4<Float>
    var uv = SIMD4<Float>(0, 0, 1, 1)
    var color = SIMD4<Float>(repeating: 1)
    var effects = SIMD4<Float>(repeating: 0)
    var grading = SIMD4<Float>(repeating: 0)
    var light = SIMD4<Float>(repeating: 0)
    var tint = SIMD4<Float>(repeating: 0)
}

/// Owns the subtitle shaper, glyph cache and coverage atlas for one ordered layer.
private final class ASSLayer {
    let source: OpaquePointer
    let device: any MTLDevice
    let width: Int
    let height: Int
    var atlas: (any MTLTexture)?
    var quads = [Quad]()
    var dimensions = [SIMD2<Int32>]()
    var uploaded = 0
    private struct Slot {
        let rect: SIMD4<Int32>
        var bytes: [UInt8]
    }
    private var previousCoverage: [Slot] = []

    init(path: String, library: String, width: Int, height: Int, device: any MTLDevice) throws {
        let handle: OpaquePointer?
        if let fontPath = ProcessInfo.processInfo.environment["PROTOKE_RENDER_FONT"] {
            let fontURL = URL(fileURLWithPath: fontPath)
            let scriptURL = URL(fileURLWithPath: path)
            guard (try fontURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 16 * 1024 * 1024,
                  (try scriptURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 64 * 1024 * 1024 else {
                throw RenderFailure.resource("The provided font or ASS asset exceeds the renderer’s input budget.")
            }
            let font = try Data(contentsOf: fontURL, options: [.mappedIfSafe])
            let script = try Data(contentsOf: scriptURL, options: [.mappedIfSafe])
            handle = script.withUnsafeBytes { text in
                font.withUnsafeBytes { face in
                    pt_ass_open_memory(library, text.bindMemory(to: UInt8.self).baseAddress, text.count,
                                       Int32(width), Int32(height), face.bindMemory(to: UInt8.self).baseAddress, face.count)
                }
            }
        } else {
            handle = pt_ass_open(library, path, Int32(width), Int32(height))
        }
        guard let source = handle else {
            throw RenderFailure.unavailable("The libass runtime could not open a prepared composition layer.")
        }
        self.source = source
        self.width = width
        self.height = height
        self.device = device
    }

    deinit { pt_ass_close(source) }

    func update(time: Int64) throws {
        var changed: Int32 = 0
        var item = pt_ass_frame(source, time / 1000, &changed)
        guard changed != 0 || atlas == nil else { return }
        var masks = [PTASSImage]()
        while let current = item {
            let image = current.pointee
            item = image.next.map { UnsafePointer($0) }
            if image.w > 0, image.h > 0, image.bitmap != nil { masks.append(image) }
        }
        let sizes = masks.map { SIMD2($0.w, $0.h) }
        let repacking = sizes != dimensions
        let upload = changed != 1 || repacking || atlas == nil
        if repacking { previousCoverage.removeAll(keepingCapacity: true) }
        dimensions = sizes
        quads.removeAll(keepingCapacity: true)
        guard !masks.isEmpty else { previousCoverage.removeAll(keepingCapacity: true); return }
        let side = 4096
        var x = 0, y = 0, row = 0
        var slots = [(Int, Int)]()
        for mask in masks {
            let w = Int(mask.w), h = Int(mask.h)
            guard w <= side, h <= side else { throw RenderFailure.resource("A subtitle mask is larger than the atlas.") }
            if x + w > side { x = 0; y += row; row = 0 }
            slots.append((x, y))
            row = max(row, h)
            x += w
        }
        let required = y + row
        guard required <= side else { throw RenderFailure.resource("Subtitle coverage exceeds the per-layer texture budget.") }
        let growing = atlas?.height ?? 0 < required
        if growing {
            previousCoverage.removeAll(keepingCapacity: true)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: side,
                height: min(side, max(required * 2, 128)), mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = .shaderRead
            atlas = device.makeTexture(descriptor: descriptor)
        }
        guard let atlas else { throw RenderFailure.resource("Could not allocate the subtitle coverage atlas.") }
        for (index, mask) in masks.enumerated() {
            let w = Int(mask.w), h = Int(mask.h)
            let (left, top) = slots[index]
            let n = w * h
            let region = MTLRegionMake2D(left, top, w, h)
            if (upload || growing), let bitmap = mask.bitmap {
                let position = SIMD4(Int32(left), Int32(top), mask.w, mask.h)
                while previousCoverage.count <= index {
                    previousCoverage.append(Slot(rect: .zero, bytes: []))
                }
                let stride = Int(mask.stride)
                var identical = previousCoverage[index].rect == position
                if identical {
                    identical = previousCoverage[index].bytes.withUnsafeBytes { buffer in
                        guard let old = buffer.baseAddress else { return false }
                        if stride == w { return memcmp(old, bitmap, n) == 0 }
                        return (0..<h).allSatisfy { memcmp(old + $0 * w, bitmap + $0 * stride, w) == 0 }
                    }
                }
                if !identical {
                    if previousCoverage[index].rect != position {
                        previousCoverage[index] = Slot(rect: position, bytes: [UInt8](repeating: 0, count: n))
                    }
                    previousCoverage[index].bytes.withUnsafeMutableBytes { bytes in
                        guard let dst = bytes.baseAddress else { return }
                        if stride == w {
                            memcpy(dst, bitmap, n)
                        } else {
                            for line in 0..<h { memcpy(dst + w * line, bitmap + stride * line, w) }
                        }
                        atlas.replace(region: region, mipmapLevel: 0, withBytes: dst, bytesPerRow: w)
                    }
                    uploaded += n
                }
            }
            let c = mask.color
            let color = SIMD4<Float>(Float((c >> 24) & 255), Float((c >> 16) & 255),
                                     Float((c >> 8) & 255), Float(255 - (c & 255))) / 255
            let rect = SIMD4(Float(mask.dst_x) / Float(width), Float(mask.dst_y) / Float(height),
                             Float(w) / Float(width), Float(h) / Float(height))
            let uv = SIMD4(Float(left) / Float(atlas.width), Float(top) / Float(atlas.height),
                           Float(w) / Float(atlas.width), Float(h) / Float(atlas.height))
            quads.append(Quad(rect: rect, uv: uv, color: color))
        }
    }
}

public struct CompositorMetrics: Codable {
    public var frameCount = 0
    public var gpuSeconds = 0.0
    public var coverageSeconds = 0.0
    public var layerUploadsBytes = 0
    public var peakFrameUploadBytes = 0
    public var visorUploadsBytes = 0
    public var visorGeometryBytes = 0
    public var assetAndAtlasBytes = 0
}

/// A single submission at a time gives preview and export the same reusable textures.
public final class MetalCompositor {
    private enum Source {
        case image(any MTLTexture), ass(ASSLayer), curved(CurvedVisor), solid, particles
    }

    public let device: any MTLDevice
    public let composition: Composition
    public private(set) var metrics = CompositorMetrics()
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let visorPipeline: (any MTLRenderPipelineState)?
    private let layers: [Source]
    private var signals: [String: Composition.Signal]
    private var automationRoutes: [String: [Composition.Route]]?

    // Preview calls this on its render thread between frames. The export recipe
    // uses the same signal values and route evaluator.
    public func setAutomation(_ patch: Composition.AutomationPatch) {
        signals = Dictionary(patch.signals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        automationRoutes = patch.routes
    }

    private func routes(for layer: Composition.Layer) -> [Composition.Route]? {
        automationRoutes.map { $0[layer.kind.rawValue] ?? [] }
    }
    private let blank: any MTLTexture
    private let artworkBytes: Int
    private let stage: MetalStage?
    /// The character and the lyrics on their own, for a stage.
    private var cast: [any MTLTexture] = []

    public static func libassPath() -> String? {
        let custom = ProcessInfo.processInfo.environment["PROTOKE_LIBASS"]
        // The app and its tools share one folder, beside the libraries of an app built with its own.
        let own = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Frameworks/Media/libass.9.dylib").path
        return [custom, own, "/opt/homebrew/opt/libass/lib/libass.9.dylib",
                "/usr/local/opt/libass/lib/libass.9.dylib"].compactMap { $0 }
            .first { FileManager.default.isReadableFile(atPath: $0) }
    }

    public init(composition: Composition, baseURL: URL, device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()) throws {
        try composition.validate()
        guard let device, let queue = device.makeCommandQueue() else {
            throw RenderFailure.unavailable("A Metal device is unavailable on this Mac.")
        }
        self.device = device
        self.queue = queue
        self.composition = composition
        signals = composition.signalIndex
        let hasCurved = composition.layers.contains { $0.kind == .visor && $0.asset?.hasSuffix(CurvedVisor.pathSuffix) == true }
        let library = try device.makeLibrary(source: hasCurved ? Self.shader+"\n"+Self.visorShader : Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "makeQuad")
        descriptor.fragmentFunction = library.makeFunction(name: "paintQuad")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        if hasCurved {
            descriptor.fragmentFunction = library.makeFunction(name:"paintVisor")
            visorPipeline = try device.makeRenderPipelineState(descriptor:descriptor)
        } else {
            visorPipeline = nil
        }
        let pixel = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        pixel.storageMode = .shared
        guard let blank = device.makeTexture(descriptor: pixel) else {
            throw RenderFailure.resource("Could not allocate the compositor placeholder.")
        }
        var white: UInt8 = 255
        blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &white, bytesPerRow: 1)
        self.blank = blank

        let loader = MTKTextureLoader(device: device)
        func asset(_ path: String) -> URL {
            path.hasPrefix("/") ? URL(fileURLWithPath: path) : baseURL.appendingPathComponent(path)
        }
        var sources = [Source]()
        var textures: [URL: any MTLTexture] = [:]
        for layer in composition.layers {
            guard layer.blend == nil || layer.blend == "normal", layer.mask == nil else {
                throw RenderFailure.unavailable("This blend mode or mask requires the compatibility renderer.")
            }
            switch layer.kind {
            case .image:
                let path = asset(layer.asset!)
                if let texture = textures[path] {
                    sources.append(.image(texture))
                    continue
                }
                let texture = try loader.newTexture(URL: path, options: [.SRGB: false, .origin: MTKTextureLoader.Origin.topLeft])
                guard texture.width <= 4096, texture.height <= 4096 else {
                    throw RenderFailure.resource("Artwork exceeds the native texture budget. Prepare a smaller image.")
                }
                textures[path] = texture
                sources.append(.image(texture))
            case .visor where layer.asset?.hasSuffix(CurvedVisor.pathSuffix) == true:
                sources.append(.curved(try CurvedVisor(file:asset(layer.asset!),device:device)))
            case .text, .visor, .waveform:
                guard let ass = Self.libassPath() else {
                    throw RenderFailure.unavailable("Native text and visor rendering require the local libass runtime.")
                }
                sources.append(.ass(try ASSLayer(path: asset(layer.asset!).path, library: ass,
                    width: composition.width, height: composition.height, device: device)))
            case .solid: sources.append(.solid)
            case .particles: sources.append(.particles)
            case .video: throw RenderFailure.unavailable("Video layers require the compatibility renderer.")
            }
        }
        layers = sources
        stage = try composition.stage.map { try MetalStage($0, baseURL: baseURL, device: device, output: attachment.pixelFormat) }
        artworkBytes = textures.values.reduce(0) { $0 + $1.allocatedSize }
        metrics.visorGeometryBytes = layers.reduce(0) { total, source in
            if case .curved(let visor) = source { return total+visor.nativeBytes }
            return total
        }
        metrics.assetAndAtlasBytes = artworkBytes + metrics.visorGeometryBytes
    }

    public func render(time: Int64, into target: any MTLTexture, drawable: (any MTLDrawable)? = nil, intensity: Double? = nil) throws {
        guard let command = queue.makeCommandBuffer() else {
            throw RenderFailure.resource("Could not start a Metal command buffer.")
        }
        let started = ProcessInfo.processInfo.systemUptime
        for source in layers {
            if case .ass(let track) = source { try track.update(time: time) }
        }
        metrics.coverageSeconds += ProcessInfo.processInfo.systemUptime - started
        if let stage {
            if cast.first?.width != target.width || cast.first?.height != target.height {
                cast = try (0..<(composition.front > 0 ? 3 : 2)).map { _ in
                    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: target.width, height: target.height, mipmapped: false)
                    (descriptor.usage, descriptor.storageMode) = ([.renderTarget, .shaderRead], .private)
                    guard let texture = device.makeTexture(descriptor: descriptor) else { throw RenderFailure.resource("The stage could not be allocated.") }
                    return texture
                }
            }
            let front = composition.front, over = composition.layers.indices.dropFirst(front)
            if front > 0 { try paint(Array(composition.layers.indices.prefix(front)), time: time, into: cast[2], isClear: false, intensity: intensity, command: command) }
            try paint(over.filter { composition.layers[$0].kind == .visor }, time: time, into: cast[0], isClear: true, intensity: intensity, command: command)
            try paint(over.filter { composition.layers[$0].kind != .visor }, time: time, into: cast[1], isClear: true, intensity: intensity, command: command)
            try stage.draw(time: time, face: cast[0], lyrics: cast[1], backdrop: front > 0 ? cast[2] : nil, into: target, with: command)
        } else {
            try paint(Array(composition.layers.indices), time: time, into: target, isClear: layers.count == 1 && visorPipeline != nil, intensity: intensity, command: command)
        }
        if let drawable { command.present(drawable) }
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        metrics.frameCount += 1
        metrics.gpuSeconds += max(0, command.gpuEndTime - command.gpuStartTime)
        let previous = metrics.layerUploadsBytes
        var upload = 0
        var visorUpload = 0
        for (layer, source) in zip(composition.layers, layers) {
            if case .ass(let track) = source {
                upload += track.uploaded
                if layer.kind == .visor { visorUpload += track.uploaded }
            }
        }
        metrics.layerUploadsBytes = upload
        metrics.visorUploadsBytes = visorUpload
        metrics.peakFrameUploadBytes = max(metrics.peakFrameUploadBytes, upload - previous)
        metrics.assetAndAtlasBytes = layers.reduce(artworkBytes + metrics.visorGeometryBytes + (stage?.bytes ?? 0)) { bytes, source in
            if case .ass(let track) = source { bytes + (track.atlas?.allocatedSize ?? 0) } else { bytes }
        }
    }

    /// Draws layers in their order into a picture.
    private func paint(_ indices: [Int], time: Int64, into target: any MTLTexture, isClear: Bool, intensity: Double?, command: any MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, isClear ? 0 : 1)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderFailure.resource("Could not start the Metal render pass.")
        }
        encoder.setRenderPipelineState(pipeline)
        let t = Float(time) / 1_000_000
        let level = intensity ?? composition.automationIntensity ?? 1
        let place = stage?.cast(at: time) ?? .zero
        let width = Float(target.width)
        for index in indices {
            let layer = composition.layers[index], source = layers[index]
            switch source {
            case .image(let texture):
                draw([quad(layer, time: time, intensity: level, texture: texture)], texture: texture, mode: 0, time: t, width: width, encoder: encoder)
            case .ass(let track):
                if let atlas = track.atlas, !track.quads.isEmpty {
                    var items = layer.values == nil && layer.curves == nil && layer.routes == nil && layer.rect == nil
                        && layer.color == nil && (routes(for: layer)?.isEmpty ?? true) ? track.quads : transformCoverage(track.quads, layer: layer, time: time, intensity: level)
                    if layer.kind == .visor, place != .zero { for i in items.indices { items[i].rect.x += place.x; items[i].rect.y += place.y } }
                    draw(items, texture: atlas, mode: 1, time: t, width: width, encoder: encoder)
                }
            case .curved(let visor):
                let pose = visor.pose(time:time,width:target.width,height:target.height)
                let appearance = quad(layer,time:time,intensity:level)
                var light = pose.light
                var geometry = Quad(rect:pose.rect+SIMD4(place.x,place.y,0,0),color:pose.color*appearance.color)
                var globals = SIMD4(width/Float(target.height),t,0,width)
                encoder.setRenderPipelineState(visorPipeline!)
                encoder.setVertexBytes(&geometry,length:MemoryLayout<Quad>.stride,index:0)
                encoder.setVertexBytes(&globals,length:MemoryLayout.size(ofValue:globals),index:1)
                encoder.setFragmentBytes(&light,length:MemoryLayout<CurvedVisor.Light>.stride,index:2)
                encoder.setFragmentBuffer(visor.masks,offset:0,index:3)
                encoder.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4)
                encoder.setRenderPipelineState(pipeline)
            case .solid:
                draw([quad(layer, time: time, intensity: level)], texture: blank, mode: 2, time: t, width: width, encoder: encoder)
            case .particles:
                draw(particles(layer, time: time, intensity: level), texture: blank, mode: layer.values?["fall"] == nil ? 2 : 3, time: t, width: width, encoder: encoder)
            }
        }
        encoder.endEncoding()
    }

    private func draw(_ quads: [Quad], texture: any MTLTexture, mode: Float, time: Float, width: Float,
                      encoder: any MTLRenderCommandEncoder) {
        var uniforms = SIMD4(Float(composition.width) / Float(composition.height), time, mode, width)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout.size(ofValue: uniforms), index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout.size(ofValue: uniforms), index: 1)
        encoder.setFragmentTexture(texture, index: 0)
        quads.withUnsafeBufferPointer { data in
            guard let start = data.baseAddress else { return }
            for index in stride(from: 0, to: data.count, by: 32) {
                let count = min(32, data.count - index)
                encoder.setVertexBytes(start + index, length: count * MemoryLayout<Quad>.stride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            }
        }
    }

    private func quad(_ layer: Composition.Layer, time: Int64, intensity: Double, texture: (any MTLTexture)? = nil) -> Quad {
        func value(_ parameter: Composition.Parameter) -> Float {
            let number = layer.value(parameter, at: time, signals: signals, intensity: intensity, override: routes(for: layer))
            return number.isFinite ? Float(min(64, max(-64, number))) : 0
        }
        let geometry = layer.rect ?? [0, 0, 1, 1]
        var rect = SIMD4<Float>(Float(geometry[0]), Float(geometry[1]), Float(geometry[2]), Float(geometry[3]))
        let ambient = layer.ambient == true
        let tick = Float(time) * 0.00006
        let scale = value(.scale) * (ambient ? 1.035 + 0.006 * sin(tick / 55) : 1)
        let dx = ambient ? -sin(tick / 49) * 5 / Float(composition.width) : 0
        let dy = ambient ? -cos(tick / 61) * 5 / Float(composition.height) : 0
        rect.x += value(.x) + dx - (scale - 1) * rect.z / 2
        rect.y += value(.y) + dy - (scale - 1) * rect.w / 2
        rect.z *= scale
        rect.w *= scale
        let c = layer.color ?? [1, 1, 1, 1]
        var q = Quad(rect: rect, color: SIMD4(Float(c[0]), Float(c[1]), Float(c[2]), Float(c[3]) * value(.opacity)),
                     effects: SIMD4(value(.rotation), value(.glow), value(.distortion), value(.blur)))
        let exposure = value(.exposure) + (ambient ? 0.014 * sin(tick / 60 * 2 * .pi / 4.2) : 0)
        q.grading = SIMD4(exposure, value(.contrast), value(.saturation), value(.hue))
        q.light = SIMD4(value(.light), value(.vignette), ambient ? 0.08 : 0, 0)
        if let tint = layer.lightColor { q.tint = SIMD4(Float(tint[0]), Float(tint[1]), Float(tint[2]), 1) }
        if let texture {
            let input = Float(texture.width) / Float(texture.height)
            let output = rect.z * Float(composition.width) / (rect.w * Float(composition.height))
            let horizontal = min(1, output / input), vertical = min(1, input / output)
            q.uv = SIMD4((1 - horizontal) / 2, (1 - vertical) / 2, horizontal, vertical)
        }
        return q
    }

    private func transformCoverage(_ coverage: [Quad], layer: Composition.Layer, time: Int64, intensity: Double) -> [Quad] {
        let transform = quad(layer, time: time, intensity: intensity)
        let bounds = transform.rect
        let ratio = Float(composition.width) / Float(composition.height)
        let c = cos(transform.effects.x), s = sin(transform.effects.x)
        return coverage.map { original in
            var item = original
            let a = original.rect
            let width = a.z * bounds.z, height = a.w * bounds.w
            let x = (a.x + a.z / 2 - 0.5) * bounds.z * ratio
            let y = (a.y + a.w / 2 - 0.5) * bounds.w
            item.rect = SIMD4(bounds.x + bounds.z / 2 + (x * c - y * s) / ratio - width / 2,
                              bounds.y + bounds.w / 2 + x * s + y * c - height / 2, width, height)
            item.color *= transform.color
            item.effects = transform.effects
            return item
        }
    }

    private func particles(_ layer: Composition.Layer, time: Int64, intensity: Double) -> [Quad] {
        let settings = quad(layer, time: time, intensity: intensity)
        let seconds = Float(time) / 1_000_000
        var seed = composition.seed
        func random() -> Float {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            return Float(seed >> 8) / 16_777_216
        }
        let emission = layer.value(.emission, at: time, signals: signals, intensity: intensity, override: routes(for: layer))
        let count = emission.isFinite ? Int(max(0, min(2, emission)) * 48) : 0
        let fall: Float = layer.values?["fall"] != nil
            ? Float(layer.value(.fall, at: time, signals: signals, intensity: intensity, override: routes(for: layer))) : -1
        return (0..<count).map { _ in
            let x = random(), y = random()
            let size = 0.002 + 0.008 * random(), speed = 0.02 + 0.11 * random()
            let rise = y + seconds * speed * fall
            let phase = rise - floor(rise)
            let drift = layer.values?["fall"] == nil ? 0 : sin(seconds * speed * 7 + y * 20) * 0.022
            let rect = SIMD4(settings.rect.x + (x + drift) * settings.rect.z,
                             settings.rect.y + phase * settings.rect.w, size, size)
            return Quad(rect: rect, color: settings.color, effects: settings.effects)
        }
    }
}
