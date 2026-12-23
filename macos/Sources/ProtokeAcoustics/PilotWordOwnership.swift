import Foundation

struct PilotPhoneGroup: Codable, Equatable {
    let family: PilotAcousticFamily
    let phones: [String]
}

struct PilotPronunciation: Codable {
    let text: String
    let kind: String
    let groups: [PilotPhoneGroup]
    let penalty: Double
    var canonical: Bool { kind == "recognised" || kind == "supplied" }
}

struct PilotWord: Codable {
    let text: String
    let startSample: Int
    let endSample: Int
    let recognised: String?
    let supplied: String?
    let language: String?
    let locked: Bool
    var span: PilotInterval { PilotInterval(start:startSample,end:endSample) }
}

struct PilotTimedWord: Decodable {
    let text: String
    let start: Double
    let end: Double
    let recognised: String?
    let supplied: String?
    let language: String?
    let locked: Bool

    func samples(rate: Int, length: Int64) -> PilotWord? {
        let a = (start*Double(rate)).rounded(.toNearestOrEven)
        let b = (end*Double(rate)).rounded(.toNearestOrEven)
        guard a.isFinite, b.isFinite, a >= 0, b >= a, b <= Double(length) else { return nil }
        return PilotWord(text:text,startSample:Int(a),endSample:Int(b),recognised:recognised,supplied:supplied,
                         language:language,locked:locked)
    }
}

struct PilotAssociation: Codable, Equatable {
    let ids: [Int]
    let span: PilotInterval
    let onset: Double
    let release: Double
    let utility: Double
    func sample(_ side: Int) -> Int { side == 0 ? span.start : span.end }
    func support(_ side: Int) -> Double { side == 0 ? onset : release }

    func precedes(_ other: Self, rate: Double) -> Bool {
        span.start < other.span.start && Double(span.end-other.span.start) <= 0.012*rate &&
            Set(ids).isDisjoint(with:other.ids)
    }
}

struct PilotRole: Codable, Equatable {
    let group: Int
    let side: Int
    let sample: Int
    let ids: [Int]
    let support: Double
    var transition: Int { group+side }
}

struct PilotWordPath {
    let route: PilotPronunciation
    let groups: [PilotAssociation?]
    let forward: [PilotAssociation?]
    let backward: [PilotAssociation?]
    let score: Double
}

final class PilotOwnershipWindow {
    enum Relation { case independent, renewed, shared, competing }

    let evidence: PilotOccurrences
    var rate: Double { Double(evidence.f.rate) }
    var step: Double { evidence.f.step }
    let temporal: Bool

    private struct EdgeKey: Hashable {
        let sample: Int
        let family: PilotAcousticFamily
        let side: Int
    }
    private var endpoints = [EdgeKey:Double]()

    init(_ evidence: PilotOccurrences, temporal: Bool) {
        self.evidence = evidence
        self.temporal = temporal
    }

    func family(_ id: Int,_ family: PilotAcousticFamily) -> Double {
        guard family != .unknown else { return 0 }
        let occurrence = evidence.observations[id-1]
        return (temporal ? occurrence.temporal : occurrence.family)[family.index]
    }

    private func endpoint(_ sample: Int,_ family: PilotAcousticFamily,_ side: Int) -> Double {
        let key = EdgeKey(sample:sample,family:family,side:side)
        if let value = endpoints[key] { return value }
        let f = evidence.f, i = f.index(Double(sample))
        let n = max(1,Int((0.018/step).rounded(.toNearestOrEven)))
        let pre = max(0,i-n)...i, post = i...min(f.frames-1,i+n), near = pre.lowerBound...post.upperBound
        func mean(_ frames: ClosedRange<Int>,_ column: Int) -> Float {
            frames.reduce(Float(0)) { $0+f.x($1,column) } / Float(frames.count)
        }
        let before = pre.map { f.x($0,0) }, after = post.map { f.x($0,0) }
        let dip = Double(min(before.max()!,after.max()!)-min(before.min()!,after.min()!))
        let hint: Double
        switch family {
        case .noise:
            let maxFrication = near.map { f.p($0,4) }.max()!
            hint = 0.65*Double(maxFrication) + 0.35*min(1,Double(abs(mean(post,8)-mean(pre,8)))/12)
        case .closure:
            hint = 0.55*min(1,dip/18) + 0.45*min(1,Double(near.map { f.x($0,4) }.max()!)/10)
        case .vowel,.nasal:
            let shape = (40..<60).map { (mean(post,$0)-mean(post,30))-(mean(pre,$0)-mean(pre,30)) }
            let voice = Double(abs(mean(post,90)-mean(pre,90)))
            hint = 0.40*voice + 0.40*min(1,Double(PilotOccurrenceFeatures.deviation(shape))/14) +
                0.20*Double(1-evidence.coherence[i*5+1])
        default:
            hint = min(1,dip/16)
        }
        let value = 0.72*evidence.curves[i][side]+0.28*hint
        endpoints[key] = value
        return value
    }

    func options(_ route: PilotPronunciation, _ word: PilotInterval, bounds: ClosedRange<Double>) -> [[PilotAssociation]] {
        let halo = 0.100*rate, a = Double(word.start), b = Double(word.end)
        let lo = max(a-halo,bounds.lowerBound), hi = min(b+halo,bounds.upperBound)
        let items = evidence.observations
        let left = items.partitionPoint { Double($0.span.start) >= lo }
        let right = items.partitionPoint { Double($0.span.start) >= hi+1 }
        let raw = items[left..<max(left,right)].filter { Double($0.span.end) <= hi && Double($0.span.length) >= 0.022*rate }
        return route.groups.enumerated().map { i,g in
            var candidates = [PilotAssociation]()
            let expected = (Double(i)+0.5)/Double(route.groups.count)
            let atoms = raw.filter { family($0.id,g.family) >= 0.35 }
            func include(_ span: PilotInterval,_ ids: [Int],_ probability: Double,_ score: Double,_ penalty: Double) {
                let s = Double(span.start), t = Double(span.end)
                if t-s > b-a+halo || min(t,b+halo*0.35) <= max(s,a-halo*0.35) { return }
                let onset = endpoint(span.start,g.family,0), release = endpoint(span.end,g.family,1)
                let position = abs((s+t)/2-(a+expected*max(b-a,1)))/max(0.11*rate,b-a)
                let excursion = (max(0,a-s)+max(0,t-b))/max(1,halo)
                let utility = 0.80*probability+0.20*score+0.17*(onset+release)-0.44 -
                    (0.22*position+0.11*excursion+penalty)
                if utility > -0.18 {
                    candidates.append(PilotAssociation(ids:ids,span:span,onset:onset,release:release,utility:utility))
                }
            }
            for u in atoms { include(u.span,[u.id],family(u.id,g.family),u.score,0) }
            if g.family == .vowel || g.family == .nasal {
                for u in atoms {
                    let others = atoms.filter { v in
                        let delta = Double(v.span.start-u.span.end)
                        return delta >= -0.008*rate && delta <= 0.017*rate && v.span.end > u.span.end
                    }.sorted { abs($0.span.start-u.span.end) < abs($1.span.start-u.span.end) }
                    for v in others.prefix(2) {
                        let j = evidence.f.index(Double(v.span.start+u.span.end)/2)
                        if evidence.restart[j] >= 0.25 || evidence.coherence[5*j+1] < 0.56 { continue }
                        include(PilotInterval(start:u.span.start,end:v.span.end),[u.id,v.id],
                                min(family(u.id,g.family),family(v.id,g.family)),min(u.score,v.score),0.10)
                    }
                }
            }
            return Array(candidates.sorted {
                if $0.utility != $1.utility { return $0.utility > $1.utility }
                if $0.span != $1.span { return $0.span < $1.span }
                return $0.ids.lexicographicallyPrecedes($1.ids)
            }.prefix(12))
        }
    }

    func anchored(_ options: [[PilotAssociation]], _ word: PilotInterval) -> [[PilotAssociation]] {
        var anchor: (Int,PilotAssociation)?
        for (i,candidates) in options.enumerated() where i > 0 && i < options.count-1 {
            guard let u = candidates.first, u.span.start >= word.start, u.span.end <= word.end,
                  u.utility >= 0.38, min(u.onset,u.release) >= 0.49 else { continue }
            let alternative = candidates.dropFirst().first {
                Set($0.ids).isDisjoint(with:u.ids) && ($0.span.start >= u.span.end || $0.span.end <= u.span.start)
            }
            if let alternative, u.utility-alternative.utility < 0.14 { continue }
            if anchor == nil || u.utility > anchor!.1.utility { anchor = (i,u) }
        }
        guard let (index,span) = anchor else { return options }
        return options.enumerated().map { i,rows in
            if i == index { return [span] }
            return rows.filter { i < index ? $0.precedes(span,rate:rate) : span.precedes($0,rate:rate) }
        }
    }

    func directional(_ options: [[PilotAssociation]], reverse: Bool) -> [PilotAssociation?] {
        var result = [PilotAssociation?](repeating:nil,count:options.count), last: PilotAssociation?
        for i in reverse ? Array(options.indices.reversed()) : Array(options.indices) {
            let selected = options[i].first { q in
                guard q.utility >= -0.09 else { return false }
                guard let last else { return true }
                return reverse ? q.precedes(last,rate:rate) : last.precedes(q,rate:rate)
            }
            if let selected { result[i] = selected; last = selected }
        }
        return result
    }

    func joint(_ options: [[PilotAssociation]]) -> (path: [PilotAssociation?], score: Double) {
        struct State {
            let total: Double
            let path: [PilotAssociation?]
            let last: PilotAssociation?
        }
        // Preserve insertion order for equivalent offers, as in the reference decoder.
        var states = [State(total:0,path:[],last:nil)]
        for candidates in options {
            var tails = states.map { State(total:$0.total-0.24,path:$0.path+[nil],last:$0.last) }
            var index = Dictionary(uniqueKeysWithValues:tails.enumerated().map { ($0.element.last?.ids ?? [],$0.offset) })
            for q in candidates {
                let valid = states.filter { $0.last?.precedes(q,rate:rate) ?? true }
                guard let best = valid.max(by:{ $0.total < $1.total }) else { continue }
                let offer = State(total:best.total+q.utility,path:best.path+[q],last:q)
                if let i = index[q.ids] {
                    if offer.total > tails[i].total { tails[i] = offer }
                } else {
                    index[q.ids] = tails.count
                    tails.append(offer)
                }
            }
            states = tails
        }
        let best = states.max(by:{ $0.total < $1.total })!
        return (best.path,best.total)
    }

    func relationship(_ a: PilotAssociation,_ fa: PilotAcousticFamily,_ b: PilotAssociation,
                      _ fb: PilotAcousticFamily,_ leftEnd: Int,_ rightStart: Int) -> Relation? {
        let shared = !Set(a.ids).isDisjoint(with:b.ids), n = Double(a.span.overlap(b.span))
        if !shared && n == 0 { return nil }
        let fraction = n/Double(max(1,min(a.span.length,b.span.length)))
        if !shared && (fraction < 0.38 || n <= 0.020*rate) { return .independent }
        let near = abs(Double(max(a.span.start,b.span.start))-Double(leftEnd+rightStart)/2) <= 0.068*rate
        let kinds: Set<PilotAcousticFamily> = [.vowel,.noise,.nasal]
        let dual = fa != fb && kinds.contains(fa) && kinds.contains(fb) &&
            (a.ids+b.ids).contains { min(family($0,fa),family($0,fb)) >= 0.37 }
        if near && dual && Double(max(a.span.length,b.span.length)) <= 0.24*rate { return .shared }
        if !shared && fraction < 0.76 && near && fa == fb {
            let i = evidence.f.index(Double(b.span.start))
            if evidence.restart[i] >= 0.34 && Double(b.span.start-a.span.start) >= 0.032*rate { return .renewed }
        }
        return .competing
    }
}
