import Foundation

/// Frame-domain measurements at the original E9 sample hop.
struct PilotOccurrenceFeatures {
    let x: [Float], p: [Float], z: [Float], context: [Float]
    let frames: Int, rate: Int, hop: Int, sampleCount: Int
    let short: [[Float]], mel: [[Float]], cepstrum: [[Float]], longCepstrum: [[Float]]

    init(x: [Float], p: [Float], z: [Float], context: [Float], rate: Int, hop: Int, sampleCount: Int) {
        self.x = x
        self.p = p
        self.z = z
        self.context = context
        self.frames = x.count / 94
        self.rate = rate
        self.hop = hop
        self.sampleCount = sampleCount
        let n = x.count / 94
        short = (0..<n).map { i in
            let a = i * 94
            return Array(x[a..<a+6]) + x[a+6..<a+10].map { $0 - x[a] }
        }
        mel = (0..<n).map { i in
            let a = i * 94
            return x[a+40..<a+60].map { $0 - x[a+30] }
        }
        cepstrum = Self.dct(mel, coefficients: 9)
        let long = (0..<n).map { i in
            let a = i * 94
            return x[a+70..<a+90].map { $0 - x[a+60] }
        }
        longCepstrum = Self.dct(long, coefficients: 8)
    }

    var step: Double { Double(hop) / Double(rate) }
    func clamp(_ frame: Int) -> Int { min(frames-1,max(0,frame)) }
    func index(_ sample: Double) -> Int { clamp(Int(ceil(sample / Double(hop)))) }
    func upper(_ sample: Double) -> Int { min(frames,max(0,Int(ceil(sample / Double(hop))))) }
    func x(_ i: Int,_ col: Int) -> Float { x[clamp(i)*94+col] }
    func p(_ i: Int,_ col: Int) -> Float { p[clamp(i)*5+col] }
    func z(_ i: Int,_ col: Int) -> Float { z[clamp(i)*6+col] }
    func xRow(_ i: Int,_ cols: Range<Int>) -> [Float] {
        let a = clamp(i)*94
        return Array(x[a+cols.lowerBound..<a+cols.upperBound])
    }

    static func reflect(_ i: Int,_ count: Int) -> Int {
        let u = (i % (2*count) + 2*count) % (2*count)
        return u < count ? u : 2*count-1-u
    }

    static func dct(_ rows: [[Float]], coefficients: Int) -> [[Float]] {
        let width = rows[0].count
        // The same operations in the same order, in steps: Xcode 26 gives up on them in one expression.
        let kernel: [[Float]] = (1...coefficients).map { (k: Int) -> [Float] in
            (0..<width).map { (i: Int) -> Float in
                let angle: Double = Double.pi * (Double(i)+0.5) * Double(k) / Double(width)
                return Float(sqrt(2/Double(width)) * cos(angle))
            }
        }
        return rows.map { x in kernel.map { w in zip(x,w).reduce(0) { $0+$1.0*$1.1 } } }
    }

    static func filter(_ rows: [[Float]], weights: [Double]) -> [[Float]] {
        let radius = weights.count / 2, n = rows.count, width = rows[0].count
        let total = weights.reduce(0,+)
        return (0..<n).map { i in
            var values = [Double](repeating:0,count:width)
            for (lag,w) in weights.enumerated() {
                let v = rows[reflect(i+lag-radius,n)]
                for k in v.indices { values[k] += Double(v[k])*w }
            }
            return values.map { Float($0/total) }
        }
    }

    static func gaussian(_ sigma: Double) -> [Double] {
        let radius = Int(4*sigma+0.5)
        return (-radius...radius).map { exp(-0.5 * pow(Double($0)/sigma,2)) }
    }

    static func deviation(_ x: [Float]) -> Float {
        let mean = x.reduce(0,+) / Float(x.count)
        return sqrt(x.reduce(0) { $0 + ($1-mean)*($1-mean) } / Float(x.count))
    }

    func levelRange(_ i: Int,_ radius: Int) -> (low: Float, high: Float) {
        var low = Float.infinity, high = -Float.infinity
        for n in i-radius...i+radius {
            let value = x[Self.reflect(n,frames)*94]
            low = min(low,value)
            high = max(high,value)
        }
        return (low,high)
    }

    func stateInput() -> [Float] {
        let fast = Self.filter(short, weights: Self.gaussian(2))
        let shape = Self.filter(cepstrum, weights: Self.gaussian(3))
        return (0..<frames).flatMap { i -> [Float] in
            let slope = zip(fast[clamp(i+4)],fast[clamp(i-4)]).map(-)
            let movement = zip(shape[clamp(i+7)],shape[clamp(i-7)]).map(-)
            return short[i] + slope + cepstrum[i] + longCepstrum[i] + movement + xRow(i,30..<36) + [x(i,90)]
        }
    }

    func novelty(_ i: Int,_ axis: Int) -> Float {
        var total: Float = 0
        for offset in [0,30,60] {
            let gate = min(1,max(0,(max(x(i+2,offset),x(i-2,offset))+56)/20))
            let up = x(i,offset+2+axis), down = x(i,offset+3-axis)
            total += (0.60*up + 0.15*down + 0.50*x(i,offset+5))*gate
        }
        return total / 3
    }

    func endpointInput(_ i: Int) -> [Float] {
        var level = [x(i,0)]
        let start = i*66
        var features = xRow(i,1..<10) + xRow(i,31..<40) + xRow(i,90..<94)
        features += context[start+44..<start+62]
        features += p[i*5..<i*5+5]
        features += [z(i,0),z(i,1),z(i,5)]
        let range = levelRange(i,8)
        let shape = Self.deviation(zip(mel[clamp(i+10)],mel[clamp(i-10)]).map(-))
        let contrast = abs(p(i+10,4)-p(i-10,4))
        let relief = min(1,max(0,(shape-3)/6,(range.high-range.low-6)/13,contrast,(0.6-z(i,5))*1.9))
        for axis in 0..<2 { features.append(z(i,axis)*(1-relief) + p(i,axis)*1.1*relief) }
        features += [novelty(i,0),novelty(i,1)]
        for lag in [3,9,20] {
            let left = x(i-lag,0), right = x(i+lag,0), extent = levelRange(i,lag)
            level += [left,right,right-left,min(left,right)-x(i,0),extent.high-extent.low]
            let delta = zip(mel[clamp(i+lag)],mel[clamp(i-lag)]).map(-)
            features += [Self.deviation(delta),p(i-lag,0),p(i-lag,1),p(i+lag,0),p(i+lag,1)]
        }
        return level + features
    }

    func harmonic(_ i: Int) -> [Float] { Array(context[i*66+30..<i*66+40]) }

    func familyGrid() -> [[Float]] {
        (0..<frames).map { i in
            short[i] + xRow(i,31..<36) + mel[i] + cepstrum[i] + longCepstrum[i] + [x(i,90)]
        }
    }

    func familyInput(_ i: Int, raw: [[Float]], smooth: [[Float]]) -> [Float] {
        raw[i] + harmonic(i) + zip(smooth[i],smooth[clamp(i-16)]).map(-) +
            zip(smooth[clamp(i+16)],smooth[i]).map(-)
    }

    func identityGrid() -> [[Float]] {
        (0..<frames).map { i in
            cepstrum[i] + longCepstrum[i].prefix(4) + short[i] + xRow(i,31..<34) +
                [x(i,90),p(i,4)] + harmonic(i)
        }
    }

    func segment(_ a: Double,_ b: Double) -> Range<Int> {
        let l = index(a)
        return l..<max(l+1,upper(b))
    }
}
