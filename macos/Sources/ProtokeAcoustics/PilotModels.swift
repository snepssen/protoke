import Accelerate
import Foundation

/// Local privately exported E9/E10 tensors. Training and Python are never used
/// during analysis. A licensed installation may omit the research weights.
public struct PilotModelBundle: Decodable, Sendable {
    struct Layer: Decodable, Sendable {
        let input: Int
        let output: Int
        let dilation: Int
        let taps: [[Float]]
        let bias: [Float]
    }

    struct Network: Decodable, Sendable {
        let mean: [Float]
        let scale: [Float]
        let layers: [Layer]

        var context: Int { layers.reduce(0) { $0 + (($1.taps.count - 1) / 2) * $1.dilation } }

        func valid(input: Int, output: Int) -> Bool {
            guard mean.count == input, scale.count == input,
                  mean.allSatisfy(\.isFinite), scale.allSatisfy({ $0.isFinite && $0 >= 0.01 }),
                  (1...8).contains(layers.count), layers.last?.output == output else { return false }
            var channels = input
            for l in layers {
                guard l.input == channels, (1...96).contains(l.output), (1...24).contains(l.dilation),
                      [1,5].contains(l.taps.count), l.bias.count == l.output,
                      l.bias.allSatisfy(\.isFinite), l.taps.allSatisfy({
                        $0.count == l.input * l.output && $0.allSatisfy(\.isFinite)
                      }) else { return false }
                channels = l.output
            }
            return true
        }

        func predict(_ x: [Float], frames: Int, chunk: Int) throws -> [Float] {
            let count = layers.last!.output, width = mean.count
            let context = self.context
            var result = [Float](repeating: 0, count: frames * count)
            for i in stride(from: 0, to: frames, by: chunk) {
                try Task.checkCancellation()
                let end = min(i+chunk,frames), start = max(0,i-context), length = min(frames,end+context)-start
                var features = Array(x[(start*width)..<((start+length)*width)])
                for n in 0..<length {
                    for j in mean.indices {
                        let p = n*width+j
                        features[p] = max(-5,min(5,(features[p]-mean[j])/scale[j]))
                    }
                }
                for (j,layer) in layers.enumerated() {
                    features = Self.convolve(features, length: length, layer: layer, final: j == layers.count - 1)
                }
                result.replaceSubrange((i*count)..<(end*count),with:
                    features[((i-start)*count)..<((end-start)*count)])
            }
            return result
        }

        private static func convolve(_ input: [Float], length: Int, layer: Layer, final: Bool) -> [Float] {
            let n = layer.input, m = layer.output
            var output = [Float](repeating: 0, count: length*m)
            for row in 0..<length {
                for j in 0..<m { output[row*m+j] = layer.bias[j] }
            }
            input.withUnsafeBufferPointer { a in
                output.withUnsafeMutableBufferPointer { result in
                    for (tap,w) in layer.taps.enumerated() {
                        let shift = (tap - layer.taps.count/2) * layer.dilation
                        let source = max(0,shift), target = max(0,-shift), rows = length - abs(shift)
                        if rows <= 0 { continue }
                        w.withUnsafeBufferPointer { b in
                            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans,
                                Int32(rows), Int32(m), Int32(n), 1, a.baseAddress! + source*n, Int32(n),
                                b.baseAddress!, Int32(m), 1, result.baseAddress! + target*m, Int32(m))
                        }
                    }
                    for i in result.indices {
                        let raw = result[i]
                        let p = 1 / (1 + exp(-raw))
                        result[i] = final ? p : raw * p
                    }
                }
            }
            return output
        }
    }

    let schema: String
    public let identity: String
    let e9: Network
    let e10: Network
    let threshold: Float

    public static func load(_ file: URL) throws -> Self {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size < 8_000_000 else { throw NativeAcousticPilot.Failure.model }
        let model = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard model.schema == "protoke.e23.private-research-tensors/1",
              !model.identity.isEmpty, (0...1).contains(model.threshold),
              model.e9.valid(input: 94, output: 5), model.e10.valid(input: 66, output: 3)
        else { throw NativeAcousticPilot.Failure.model }
        return model
    }

    struct Predictions {
        let direct: [Float]
        let context: [Float]
        let continuity: [Float]
    }

    func predict(_ x: [Float], frames: Int, chunk: Int) throws -> Predictions {
        let context = try Self.context(x, count: frames)
        let direct = try e9.predict(x, frames: frames, chunk: chunk)
        let u = try e10.predict(context, frames: frames, chunk: chunk)
        var continuity = [Float](repeating: 0, count: frames * 6)
        for i in 0..<frames {
            let a = 5*i, b = 6*i, j = 3*i
            for s in 0..<2 { continuity[b+s] = (0.85*direct[a+s]+0.15*u[j+s])*(1-0.65*u[j+2]) }
            for s in 2..<5 { continuity[b+s] = direct[a+s] }
            continuity[b+5] = u[j+2]
        }
        return Predictions(direct: direct, context: context, continuity: continuity)
    }

    private static func reflected(_ i: Int, count: Int) -> Int {
        let period = 2 * count
        let u = ((i % period) + period) % period
        return u < count ? u : period - 1 - u
    }

    static func context(_ x: [Float], count: Int) throws -> [Float] {
        let channels = 66
        var context = [Float](repeating: 0, count: count*channels)
        let wid = 94
        let env = (0..<count).map { x[$0*wid+30] }
        let pitch = (0..<count).map { x[$0*wid+91]*500 }
        let voice = (0..<count).map { x[$0*wid+90] }
        let logPitch = pitch.map { log2(max(55,$0)) }
        let melScale = 21.0 / log1p(10000.0 / 700)
        func means(_ values: [Float], radius: Int) -> [Float] {
            var prefix = [Double](repeating: 0, count: values.count+radius*2+1)
            for i in 0..<(prefix.count-1) {
                prefix[i+1] = prefix[i] + Double(values[reflected(i-radius,count:count)])
            }
            return (0..<count).map { Float((prefix[$0+2*radius+1] - prefix[$0])/Double(2*radius+1)) }
        }
        for i in 0..<count {
            let r = i*channels, j = i*wid
            for k in 0..<10 { context[r+k] = x[j+30+k] }
            for k in 0..<20 { context[r+10+k] = x[j+40+k] - env[i] }
            for k in 0..<10 {
                let u = max(0,min(18.999,log1p(Double(pitch[i])*Double(k+1)/700)*melScale-1))
                let lo = Int(u), value = context[r+10+lo]
                context[r+30+k] = Float(Double(value)+(u-Double(lo))*Double(context[r+11+lo]-value))*voice[i]
            }
            for k in 0..<4 { context[r+40+k] = x[j+90+k] }
        }
        for (j,lag) in [8,20,40].enumerated() {
            try Task.checkCancellation()
            let smoothedVoice = means(voice,radius:lag)
            for i in 0..<count {
                let a = max(0,i-lag), b = min(count-1,i+lag), r = i*channels+44+j*6
                func spread(_ from: Int, _ width: Int) -> Float {
                    var sum: Float = 0, sq: Float = 0
                    for k in from..<(from+width) {
                        let change = context[b*channels+k] - context[a*channels+k]
                        sum += change
                        sq += change*change
                    }
                    let n = Float(width)
                    return sqrt(max(0,(sq - sum*sum/n)/n))
                }
                context[r] = smoothedVoice[i]
                context[r+1] = spread(10,20)
                context[r+2] = spread(30,10)
                context[r+3] = (logPitch[b]-logPitch[a])*voice[a]*voice[b]
                context[r+4] = env[b]-env[a]
                context[r+5] = min(env[a],env[b])-env[i]
            }
        }
        let base = zip(env,means(env,radius:50)).map(-)
        for (j,lag) in [50,67,80,100].enumerated() {
            let product = (0..<count).map { base[$0] * base[min(count-1,$0+lag)] }
            let smooth = means(product,radius:50)
            for i in 0..<count { context[i*channels+62+j] = smooth[i] }
        }
        return context
    }
}
