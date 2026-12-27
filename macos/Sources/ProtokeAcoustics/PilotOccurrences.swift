import Foundation

struct PilotInterval: Hashable, Comparable, Codable {
    let start: Int
    let end: Int
    static func < (a: Self,b: Self) -> Bool { (a.start,a.end) < (b.start,b.end) }
    var length: Int { end-start }
    func overlap(_ other: Self) -> Int { max(0,min(end,other.end)-max(start,other.start)) }
    func iou(_ other: Self) -> Double {
        Double(overlap(other)) / Double(max(1,max(end,other.end)-min(start,other.start)))
    }
}

struct PilotOccurrence: Codable {
    let id: Int
    let span: PilotInterval
    let score: Double
    let sources: [String]
    let family: [Double]
    let temporal: [Double]
    let selected: Bool
}

enum PilotAcousticFamily: String, Codable, CaseIterable {
    case breath, closure, nasal, noise, vowel, unknown
    var index: Int { Self.allCases.firstIndex(of:self)! }
}

struct PilotOccurrences {
    let f: PilotOccurrenceFeatures
    let coherence: [Float]
    let state: [Double]
    let restart: [Double]
    let curves: [[Double]]
    let observations: [PilotOccurrence]
    let openStarts: [Int]
    let openReleases: [Int]
    let restartSamples: [Int]
    /// Start and end scores per frame. Never published.
    var learned: [[Float]] = []

    static func analyse(_ f: PilotOccurrenceFeatures, model: PilotOwnershipModels, chunk: Int,
                        decision: PilotDecision = .qualified) throws -> Self {
        let n = f.frames, rate = Double(f.rate), step = f.step
        let coherence = try model.state.predict(f.stateInput(),frames:n,chunk:chunk)
        let mix = [0.24,0.40,0.24,0.09,0.03]
        let gated = (0..<n).map { i in
            let change = zip(coherence[i*5..<i*5+5],mix).reduce(1.0) { $0-Double($1.0)*$1.1 }
            return change*Double(min(1,max(0,(f.levelRange(i,8).high+62)/30)))
        }
        let weights = PilotOccurrenceFeatures.gaussian(1.5)
        let sum = weights.reduce(0,+), radius = weights.count / 2
        let state = (0..<n).map { i in
            weights.enumerated().reduce(0.0) {
                $0 + $1.element*gated[PilotOccurrenceFeatures.reflect(i+$1.offset-radius,n)]
            } / sum
        }
        func inside(_ i: Int) -> Bool {
            Double(i*f.hop) > 0.025*rate && Double(i*f.hop) < Double(f.sampleCount)-0.025*rate
        }
        let anchors = NativeAcousticPilot.peaks(state,threshold:decision.state,separation:decision.spacingMs*0.001/step)
            .filter(inside).map { $0*f.hop }
        let regions = zip(anchors,anchors.dropFirst()).map { PilotInterval(start:$0,end:$1) }
        var learned = [[Float](),[Float]()]
        for i in 0..<n {
            if i.isMultiple(of:chunk) { try Task.checkCancellation() }
            let p = model.forest(model.endpoint,f.endpointInput(i),outputs:2)
            for k in 0..<2 { learned[k].append(Float(p[k])) }
        }
        let edges = zip(learned,[decision.onset,decision.release]).map {
            NativeAcousticPilot.peaks($0,hop:step,threshold:$1).filter(inside).map { $0*f.hop }
        }
        let spectral = (0..<2).map { j in
            NativeAcousticPilot.peaks((0..<n).map { f.novelty($0,j) },hop:step,threshold:model.noveltyFloor).map { $0*f.hop }
        }
        let base = link(edges, rate: rate)
        let protected = Set(base)
        let proximity = (edges+spectral).map { samples in
            var k = 0
            return (0..<n).map { i -> Double in
                let t = i*f.hop
                while k+1 < samples.count && abs(samples[k+1]-t) < abs(samples[k]-t) { k += 1 }
                guard !samples.isEmpty else { return 0 }
                return max(0,1-Double(abs(samples[k]-t))/(0.020*rate))
            }
        }
        let level = PilotOccurrenceFeatures.filter((0..<n).map { [f.x($0,0)] },weights:[1,1,1,1,1])
        var restart = [Double](), curves = [[Double]]()
        for i in 0..<n {
            if i.isMultiple(of:chunk) { try Task.checkCancellation() }
            let before = level[f.clamp(i-6)][0], after = level[f.clamp(i+6)][0]
            let quiet = f.levelRange(i,3).low
            let dip = min(before,after)-quiet
            let displacement = PilotOccurrenceFeatures.deviation(zip(f.mel[f.clamp(i+5)],f.mel[f.clamp(i-5)]).map(-))
            let attack = max(0,after-quiet), release = max(0,before-quiet)
            let pitchSeen = f.x(i-8,90)*f.x(i+8,90)
            let pitchStep = 12*abs(log2(max(0.11,f.x(i+8,91))/max(0.11,f.x(i-8,91))))*pitchSeen
            var row = [state[i]] + coherence[i*5..<i*5+5].map(Double.init)
            row += [f.x(i,0),before,after,dip,displacement,attack,release].map(Double.init)
            row += f.p[i*5..<i*5+5].map(Double.init)
            row += f.xRow(i,2..<6).map(Double.init)
            row += [f.x(i,90),f.x(i+6,90)-f.x(i-6,90),pitchSeen,pitchStep].map(Double.init)
            row += proximity.map { $0[i] }
            curves.append([model.predict(0,row),model.predict(1,row)])
            let interruption = dip >= 7 && attack >= 8
            let broadband = (displacement >= 6 && attack >= 6 && f.x(i,2) >= 2.5) || (f.p(i,4) >= 0.66 && attack >= 7)
            let corroborated = proximity[0][i] >= 0.35 || f.p(i,0) >= 0.36 || state[i] >= 0.32
            restart.append((interruption || broadband) && corroborated ?
                0.35*state[i] + 0.35*Double(f.p(i,0)) + 0.30*Double(min(1,attack/18)) : 0)
        }
        let (pool,restarts) = variants(f,regions:regions,base:base,restart:restart,curves:curves)
        let raw = f.familyGrid()
        let smooth = PilotOccurrenceFeatures.filter(raw,weights:[Double](repeating:1,count:9))
        let identity = f.identityGrid()
        var cache = [Int:[Double]](), observations = [PilotOccurrence]()
        var scores = [PilotInterval:Double]()
        for (i,span) in pool.keys.sorted().enumerated() {
            if i.isMultiple(of:chunk) { try Task.checkCancellation() }
            let sources = pool[span]!
            let atoms = intervalFeatures(span, f:f, base:base, sources:sources, state:state,
                                         restart:restart, coherence:coherence, curves:curves)
            let score = model.predict(2,atoms)
            scores[span] = score
            var average = [Float](repeating:0,count:5)
            for k in 1...4 {
                let centre = f.index(Double(span.start)+Double(k)*(Double(span.length)/5))
                let prob: [Double]
                if let value = cache[centre] { prob = value } else {
                    let row = f.familyInput(centre,raw:raw,smooth:smooth)
                    prob = model.families.map { model.forest($0,row,outputs:1)[0] }
                    cache[centre] = prob
                }
                for j in average.indices { average[j] += Float(prob[j]) / 4 }
            }
            let family = average.map(Double.init)
            let temporal = guarded(span,f:f,grid:identity,prior:family,model:model)
            observations.append(PilotOccurrence(id:i+1,span:span,score:score,sources:sources.sorted(),
                                                family:family,temporal:temporal,selected:false))
        }
        var selected = protected
        let ranked = scores.keys.sorted { scores[$0] == scores[$1] ? $0 < $1 : scores[$0]! > scores[$1]! }
        // Bucket by start and covered time. Only overlapping spans can compete.
        var buckets = [Int:Set<PilotInterval>]()
        let size = max(1,f.rate/8)
        func add(_ p: PilotInterval) {
            for i in p.start/size...p.end/size { buckets[i,default:[]].insert(p) }
        }
        for p in base { add(p) }
        for p in ranked where scores[p]! >= decision.accept && !selected.contains(p) {
            let competing = (p.start/size...p.end/size).contains { i in
                buckets[i,default:[]].contains { q in
                    let common = Double(p.overlap(q))
                    return p.iou(q) >= 0.42 || (common > 0.030*rate && common >= 0.72*Double(min(p.length,q.length)))
                }
            }
            if !competing { selected.insert(p); add(p) }
        }
        observations = observations.map { PilotOccurrence(id:$0.id,span:$0.span,score:$0.score,sources:$0.sources,
            family:$0.family,temporal:$0.temporal,selected:selected.contains($0.span)) }
        return Self(f:f,coherence:coherence,state:state,restart:restart,curves:curves,observations:observations,
                    openStarts:Set(edges[0]).subtracting(base.map(\.start)).sorted(),
                    openReleases:Set(edges[1]).subtracting(base.map(\.end)).sorted(),restartSamples:restarts,learned:learned)
    }

    static func link(_ edges: [[Int]], rate: Double) -> [PilotInterval] {
        var used = Set<Int>(), i = 0
        return edges[0].enumerated().compactMap { j,a in
            while i < edges[1].count && (Double(edges[1][i]) < Double(a)+0.012*rate || used.contains(edges[1][i])) { i += 1 }
            guard i < edges[1].count else { return nil }
            let b = edges[1][i]
            if j+1 < edges[0].count && Double(b) > Double(edges[0][j+1])+0.020*rate { return nil }
            used.insert(b)
            return PilotInterval(start:a,end:b)
        }
    }

    private static func variants(_ f: PilotOccurrenceFeatures, regions: [PilotInterval], base: [PilotInterval],
                                 restart: [Double], curves: [[Double]]) -> ([PilotInterval:Set<String>],[Int]) {
        let rate = Double(f.rate)
        let peaks = NativeAcousticPilot.peaks(restart,threshold:0.28,separation:0.024/f.step)
        let flanks: [PilotInterval]
        if let first = regions.first, let last = regions.last {
            flanks = [PilotInterval(start:0,end:first.start),PilotInterval(start:last.end,end:f.sampleCount)]
        } else {
            flanks = [PilotInterval(start:0,end:f.sampleCount)]
        }
        var derived = [PilotInterval](), confirmed = [Int](), index = 0
        for span in (regions+flanks).sorted() {
            var anchors = [span.start,span.end], local = [Int]()
            while index < peaks.count && peaks[index]*f.hop < span.end {
                let frame = peaks[index]
                if frame*f.hop > span.start { local.append(frame) }
                index += 1
            }
            for i in local.sorted(by:{ restart[$0] > restart[$1] }) {
                let t = i*f.hop
                if anchors.allSatisfy({ Double(abs(t-$0)) >= 0.024*rate }) {
                    anchors.append(t)
                    confirmed.append(t)
                }
            }
            if anchors.count < 3 { continue }
            anchors.sort()
            if span.start == 0 { anchors.removeFirst() }
            if span.end == f.sampleCount { anchors.removeLast() }
            derived += zip(anchors,anchors.dropFirst()).map { PilotInterval(start:$0,end:$1) }
        }
        func best(_ sample: Int,_ axis: Int) -> Int {
            let width = 0.045*rate, target = Double(sample)
            let frames = f.upper(target-width)..<f.upper(target+width)
            var top = -Double.infinity, best = sample
            for i in frames {
                let s = Double(i*f.hop)
                if s < 0.025*rate || s > Double(f.sampleCount)-0.025*rate { continue }
                let score = curves[i][axis]-0.15*abs(s-target)/width
                if score > top { top = score; best = i*f.hop }
            }
            return best
        }
        var pool = [PilotInterval:Set<String>]()
        for span in base { pool[span,default:[]].insert("protected") }
        let regular = Set(regions)
        for span in regions+derived {
            let family = regular.contains(span) ? "state" : "restart"
            pool[span,default:[]].insert(family)
            let a = best(span.start,0), b = best(span.end,1)
            for (l,r) in [(a,span.end),(span.start,b),(a,b)] {
                let next = PilotInterval(start:l,end:r)
                if next != span && Double(next.length) >= 0.018*rate { pool[next,default:[]].insert("owned-"+family) }
            }
        }
        return (pool,confirmed.sorted())
    }

    private static func intervalFeatures(_ span: PilotInterval, f: PilotOccurrenceFeatures, base: [PilotInterval],
                                         sources: Set<String>, state: [Double], restart: [Double],
                                         coherence: [Float], curves: [[Double]]) -> [Double] {
        let a = span.start, b = span.end, rate = Double(f.rate)
        let i = f.index(Double(a)), j = f.index(Double(b))
        let frames = i..<max(i+1,j)
        // Base intervals are in onset order. The closest four can only come from each adjacent four.
        let k = base.partitionPoint { $0.start >= a }
        let nearby = base[max(0,k-4)..<min(base.count,k+5)].filter { $0 != span }
            .sorted { abs($0.start-a) < abs($1.start-a) }.prefix(4)
        let before = nearby.filter { $0.start < a }.map(\.end).max() ?? a
        let after = nearby.filter { $0.start > a }.map(\.start).min() ?? b
        var output = [curves[i][0],curves[j][1],state[i],state[j]]
        output += (0..<5).map { k in Double(frames.reduce(Float(0)) { $0+coherence[$1*5+k] }/Float(frames.count)) }
        let mean = frames.reduce(Float(0)) { $0+f.x($1,0) }/Float(frames.count)
        output += [Double(mean),Double(f.p(i,0)),Double(f.p(j,1)),restart[i],restart[j],log1p(1000*Double(span.length)/rate)]
        output += [min(0.3,max(-0.3,Double(a-before)/rate)),min(0.3,max(-0.3,Double(after-b)/rate))]
        output.append(nearby.map { span.iou($0) }.max() ?? 0)
        output += ["protected","state","restart","owned-state","owned-restart"].map { sources.contains($0) ? 1 : 0 }
        return output
    }

    private static func guarded(_ span: PilotInterval, f: PilotOccurrenceFeatures, grid: [[Float]],
                                prior: [Double], model: PilotOwnershipModels) -> [Double] {
        let a = Double(span.start), b = Double(span.end), rate = Double(f.rate)
        func mean(_ frames: Range<Int>) -> [Float] {
            var values = [Float](repeating:0,count:38)
            for i in frames { for j in values.indices { values[j] += grid[i][j] } }
            return values.map { $0/Float(frames.count) }
        }
        let whole = f.segment(a,b), center = mean(whole)
        var variance = [Float](repeating:0,count:38)
        for i in whole {
            for j in variance.indices {
                let d = grid[i][j]-center[j]
                variance[j] += d*d
            }
        }
        let isolated = (center + variance.map { sqrt($0/Float(whole.count)) }).map(Double.init)
        let width = (b-a)/3
        let onset = mean(f.segment(a,a+width)), body = mean(f.segment(a+width,a+2*width))
        let release = mean(f.segment(a+2*width,b))
        let before = mean(f.segment(a-0.038*rate,a-0.008*rate))
        let after = mean(f.segment(b+0.008*rate,b+0.038*rate))
        let trajectory = (zip(onset,body).map(-)+zip(release,body).map(-)).map(Double.init)
        let flanks = (zip(onset,before).map(-)+zip(after,release).map(-)).map(Double.init)
        let order = prior.indices.sorted { prior[$0] > prior[$1] }
        if prior[order[0]]-prior[order[1]] >= 0.32 { return prior }
        let temporal = model.temporal.predict(isolated+trajectory+[log1p(1000*(b-a)/rate)]+flanks)
        let choice = temporal.indices.max { temporal[$0] < temporal[$1] }!
        if choice == order[0] || temporal[choice] < 0.78 { return prior }
        let local = model.isolated.predict(isolated)
        guard local.indices.max(by:{ local[$0] < local[$1] }) == choice else { return prior }
        return zip(prior,temporal).map { 0.40*$0+0.60*$1 }
    }
}

extension RandomAccessCollection where Index == Int {
    func partitionPoint(where predicate: (Element) -> Bool) -> Int {
        var lo = startIndex, hi = endIndex
        while lo < hi {
            let mid = lo + (hi-lo)/2
            if predicate(self[mid]) { hi = mid } else { lo = mid+1 }
        }
        return lo
    }
}
