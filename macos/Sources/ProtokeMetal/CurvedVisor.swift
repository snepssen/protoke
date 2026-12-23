import Foundation
import Metal
import simd

/// One stable surface grid and an interned coverage table for the entire track.
final class CurvedVisor {
    private struct Geometry: Decodable {
        let width: Float, height: Float, depth: Float, taper: Float, slope: Float, wrap: Float, curl: Float

        var valid: Bool {
            (0.8...1.5).contains(width) && (0.42...0.8).contains(height)
                && (0.2...0.8).contains(depth) && (0...0.28).contains(taper) && (-0.4...0.4).contains(slope)
                && (0.25...1).contains(wrap) && (0.25...1).contains(curl)
        }
    }

    private struct Track: Decodable {
        let schema: String
        let sampleRate: Int, fps: Int, columns: Int, rows: Int, stride: Int, patternCount: Int
        let patterns: Data
        let frames: [[Float]]
        let bounds: SIMD4<Float>, color: SIMD3<Float>
        let scale: Float, placement: Float, shell: Float, reflectivity: Float
        let horizontalCenter: Float?
        let curvature: Float, verticalCurvature: Float
        let glow: Bool
        let geometry: Geometry?
    }

    struct Light {
        var rotation: SIMD4<Float>
        var bounds: SIMD4<Float>
        var appearance: SIMD4<Float>
        var channels: SIMD4<Float>
        var grid: SIMD4<UInt32>
        var surface: SIMD4<Float>
        var shape: SIMD4<Float>
    }

    private let track: Track
    let masks: any MTLBuffer
    var nativeBytes: Int { masks.length }
    static let pathSuffix = ".visor.json"

    init(file: URL, device: any MTLDevice) throws {
        let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 100_000_000 else { throw RenderFailure.resource("The visor track exceeds its asset budget.") }
        let t = try JSONDecoder().decode(Track.self,from:Data(contentsOf:file))
        guard t.schema == "protoke.visor/1", (16_000...192_000).contains(t.sampleRate),
              t.fps == 48, (20...160).contains(t.columns), (1...240).contains(t.rows),
              t.stride == (t.rows*t.columns+3)/4, (1...500_000).contains(t.patternCount),
              t.patterns.count == t.patternCount*t.stride, !t.frames.isEmpty, t.frames.count<=500_000,
              t.frames.allSatisfy({ row in
                  row.count == 9 && row.allSatisfy { $0.isFinite && abs($0)<=500_000 } &&
                  row[8] == row[8].rounded() && row[8]>=0 && row[8]<Float(t.patternCount)
              }), t.bounds.x < t.bounds.z, t.bounds.y < t.bounds.w,
              (0...1).contains(t.horizontalCenter ?? 0.5), t.geometry?.valid != false,
              [t.scale,t.placement,t.shell,t.reflectivity,t.curvature,t.verticalCurvature].allSatisfy({ $0.isFinite && (0...1.2).contains($0) })
        else { throw RenderFailure.resource("The visor track is invalid.") }
        guard let buffer = t.patterns.withUnsafeBytes({ bytes -> (any MTLBuffer)? in
            guard let base = bytes.baseAddress else { return nil }
            return device.makeBuffer(bytes:base,length:bytes.count,options:.storageModeShared)
        }) else { throw RenderFailure.resource("The visor LED grid could not be allocated.") }
        track=t
        masks=buffer
    }

    func pose(time: Int64, width: Int, height: Int) -> (rect: SIMD4<Float>, color: SIMD4<Float>, light: Light) {
        let tc = Double(time)*Double(track.sampleRate)/1_000_000
        let sample = max(0,tc)
        let position = min(Double(track.frames.count-1),sample*Double(track.fps)/Double(track.sampleRate))
        let index = Int(position), fraction = Float(position-Double(index))
        let a = track.frames[index], b = track.frames[min(index+1,track.frames.count-1)]
        func at(_ k: Int) -> Float { a[k]+(b[k]-a[k])*fraction }
        let scale = min(Float(width),Float(height)*1.35)*track.scale
        let sx = scale/Float(width), sy = scale/Float(height)
        let cx = (track.horizontalCenter ?? 0.5)+at(3)*sx, cy = track.placement+at(4)*sy
        let box = SIMD4<Float>(cx-sx*0.68,cy-sy*0.68,sx*1.36,sy*1.36)
        let surface = track.geometry.map { SIMD4($0.width,$0.height,$0.depth,$0.taper) } ?? .zero
        let shape = track.geometry.map { SIMD4($0.slope,$0.wrap,$0.curl,1) } ?? .zero
        let light = Light(rotation: SIMD4(at(0),at(1),at(2),fraction),
                          bounds: track.bounds,
                          appearance: SIMD4(track.shell,track.reflectivity,track.curvature,track.verticalCurvature),
                          channels: SIMD4(at(5),at(6),at(7),track.glow ? 1 : 0),
                          grid: SIMD4(UInt32(track.columns),UInt32(track.rows),UInt32(Int(a[8])*track.stride),
                                      UInt32(Int(b[8])*track.stride)), surface: surface, shape: shape)
        return (box,SIMD4(track.color.x,track.color.y,track.color.z,1),light)
    }
}
