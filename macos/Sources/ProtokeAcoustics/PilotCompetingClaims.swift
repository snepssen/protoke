import Foundation

struct PilotCompetingClaims {
    let words: [PilotWord]
    let window: PilotOwnershipWindow
    var rate: Double { window.rate }

    struct Claim: Codable {
        let route: PilotPronunciation
        let observations: [[Int]]
        let roles: [PilotRole]
    }

    private struct PathKey: Hashable {
        let route: String
        let ids: [[Int]]
    }

    func decode(lattices: [[PilotPronunciation]], preferred: [String?]? = nil) throws -> [Claim] {
        let catalogs = try words.indices.map { i in
            try Task.checkCancellation()
            return catalog(lattices[i],i,preferred:preferred?[i])
        }
        let paths = try solve(catalogs)
        var contested = [Set<Int>](repeating:[],count:words.count)
        // The beam looks back two words. The frozen publication check looks back four.
        for i in words.indices {
            for j in i+1..<min(i+5,words.count) {
                for (a,b,relation) in relations(paths[i],paths[j],i,j) where relation == .shared || relation == .competing {
                    contested[i].insert(a)
                    contested[j].insert(b)
                }
            }
        }
        return paths.enumerated().map { i,path in
            var roles = [PilotRole]()
            if path.route.canonical {
                for (j,group) in path.groups.enumerated() {
                    guard let group, let f = path.forward[j], let b = path.backward[j],
                          !contested[i].contains(j),
                          group.ids.contains(where:{ window.family($0,path.route.groups[j].family) >= 0.35 })
                    else { continue }
                    for side in 0..<2 where (0..<path.groups.count).contains(j+side) && j+side > 0 {
                        let s = group.sample(side)
                        let distances = [f,b].map { Double(abs($0.sample(side)-s)) }
                        if Double(s-words[i].startSample) >= 0.012*rate && Double(words[i].endSample-s) >= 0.012*rate &&
                           distances.max()! <= 0.010*rate && group.support(side) >= 0.39 {
                            roles.append(PilotRole(group:j,side:side,sample:s,ids:group.ids,support:group.support(side)))
                        }
                    }
                }
            }
            return Claim(route:path.route,observations:path.groups.map { $0?.ids ?? [] },roles:roles)
        }
    }

    private func limits(_ i: Int) -> ClosedRange<Double> {
        let lo = i == 0 ? 0 : Double(words[i-1].startSample)+0.025*rate
        let hi = i+1 == words.count ? Double(window.evidence.f.sampleCount) : Double(words[i+1].endSample)-0.025*rate
        return lo...max(lo,hi)
    }

    private func fitted(_ groups: [PilotAssociation?], _ route: PilotPronunciation, _ word: PilotInterval) -> Double {
        let width = Double(max(1,word.length))
        let total = groups.reduce(0.0) { score,q in
            guard let q else { return score-0.24 }
            let overlap = Double(q.span.overlap(word)), extent = Double(max(1,q.span.length))
            return score+q.utility-0.12*(1-overlap/extent)-0.03*max(0,extent/width-1)
        }
        return total/Double(max(1,groups.count))-route.penalty
    }

    func preferred(_ lattice: [PilotPronunciation], _ i: Int) -> String? {
        let word = words[i].span, outer = limits(i)
        let routes = lattice.filter { !$0.groups.isEmpty }
        let paths = routes.map { window.joint(window.anchored(window.options($0,word,bounds:outer),word)) }
        return choose(routes,paths,word) ?? "unresolved"
    }

    private func choose(_ routes: [PilotPronunciation], _ paths: [(path:[PilotAssociation?],score:Double)],
                        _ word: PilotInterval) -> String? {
        var best: (String,Double)?
        for (j,route) in routes.enumerated() {
            if route.kind == "stutter" || route.kind == "repeat" {
                let f = window.evidence.f
                guard window.evidence.restart[f.upper(Double(word.start))..<f.upper(Double(word.end))]
                    .contains(where:{ $0 >= 0.33 }) else { continue }
            }
            let score = paths[j].score/Double(route.groups.count)-route.penalty
            if best == nil || score > best!.1 { best = (route.kind,score) }
        }
        return best?.0
    }

    private func catalog(_ lattice: [PilotPronunciation], _ i: Int, preferred: String?) -> [PilotWordPath] {
        let word = words[i].span, outer = limits(i)
        let valid = word.length > 0 ? lattice.filter { !$0.groups.isEmpty } : []
        let tables = valid.map { window.options($0,word,bounds:outer) }
        let fixed = tables.map { window.anchored($0,word) }
        let joint = fixed.map { window.joint($0) }
        let selected = preferred ?? choose(valid,joint,word)
        let useful = valid.indices.filter { valid[$0].canonical || valid[$0].kind == selected ||
            valid[$0].kind.hasPrefix("reduction") }.prefix(3)
        var options = [PilotWordPath]()
        for j in useful {
            let route = valid[j], groups = joint[j].path
            let forward = window.directional(fixed[j],reverse:false), backward = window.directional(fixed[j],reverse:true)
            var variants = [groups,window.joint(tables[j]).path,forward,backward]
            if j == useful.first || route.kind == selected {
                for (k,g) in groups.enumerated() {
                    guard let g else { continue }
                    var partial = groups
                    partial[k] = nil
                    variants.append(partial)
                    var altered = tables[j]
                    altered[k] = altered[k].filter { Set(g.ids).isDisjoint(with:$0.ids) }
                    variants.append(window.joint(altered).path)
                }
            }
            options += variants.map { PilotWordPath(route:route,groups:$0,forward:forward,backward:backward,
                                                      score:fitted($0,route,word)) }
        }
        var seen = Set<PathKey>(), keep = [PilotWordPath]()
        for path in options.sorted(by:{ $0.score > $1.score }) {
            let ids = path.groups.map { $0?.ids ?? [] }
            if ids.allSatisfy(\.isEmpty) || !seen.insert(PathKey(route:path.route.kind,ids:ids)).inserted { continue }
            keep.append(path)
            if keep.count >= 10 { break }
        }
        let canonical = useful.first.map { valid[$0] } ??
            PilotPronunciation(text:words[i].text,kind:"unresolved",groups:[],penalty:0)
        let blank = [PilotAssociation?](repeating:nil,count:canonical.groups.count)
        return keep+[PilotWordPath(route:canonical,groups:blank,forward:blank,backward:blank,score:-0.24)]
    }

    private func relations(_ left: PilotWordPath, _ right: PilotWordPath, _ i: Int, _ j: Int)
        -> [(Int,Int,PilotOwnershipWindow.Relation)] {
        var result = [(Int,Int,PilotOwnershipWindow.Relation)]()
        for (aIndex,a) in left.groups.enumerated() {
            guard let a else { continue }
            for (bIndex,b) in right.groups.enumerated() {
                guard let b, let status = window.relationship(a,left.route.groups[aIndex].family,
                    b,right.route.groups[bIndex].family,words[i].endSample,words[j].startSample) else { continue }
                let interior = aIndex != left.groups.count-1 || bIndex != 0
                result.append((aIndex,bIndex,status == .shared && interior ? .competing : status))
            }
        }
        return result
    }

    private func solve(_ catalogs: [[PilotWordPath]]) throws -> [PilotWordPath] {
        struct Key: Hashable { let earlier: Int, earlierPath: Int, path: Int }
        struct Backtrack { let choice: Int, previous: Int }
        struct Beam {
            let score: Double
            let tail: Int
            let choices: [Int]
            let rank: Int
        }
        var history = [Backtrack]()
        var beam = [Beam(score:0,tail:-1,choices:[],rank:0)]
        for (i,catalog) in catalogs.enumerated() {
            try Task.checkCancellation()
            var next = [(score:Double,parent:Beam,choice:Int)](), cache = [Key:Double]()
            for path in beam {
                for (j,q) in catalog.enumerated() {
                    var loss = 0.0
                    for (n,choice) in path.choices.enumerated() {
                        let k = i-path.choices.count+n
                        let key = Key(earlier:k,earlierPath:choice,path:j)
                        if let value = cache[key] { loss += value; continue }
                        let penalty = relations(catalogs[k][choice],q,k,i).reduce(0.0) {
                            $0 + ($1.2 == .competing ? 0.75 : $1.2 == .shared ? 0.10 : 0)
                        }
                        cache[key] = penalty
                        loss += penalty
                    }
                    next.append((path.score+q.score-loss,path,j))
                }
            }
            let kept = next.sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                return ($0.parent.rank,$0.choice) < ($1.parent.rank,$1.choice)
            }.prefix(12)
            let lexical = kept.sorted { ($0.parent.rank,$0.choice) < ($1.parent.rank,$1.choice) }
            beam = kept.map { row in
                let rank = lexical.firstIndex { ($0.parent.rank,$0.choice) == (row.parent.rank,row.choice) }!
                history.append(Backtrack(choice:row.choice,previous:row.parent.tail))
                return Beam(score:row.score,tail:history.count-1,choices:Array((row.parent.choices+[row.choice]).suffix(2)),
                            rank:rank-lexical.startIndex)
            }
        }
        var tail = beam[0].tail
        return catalogs.reversed().map { catalog in
            let node = history[tail]
            tail = node.previous
            return catalog[node.choice]
        }.reversed()
    }
}
