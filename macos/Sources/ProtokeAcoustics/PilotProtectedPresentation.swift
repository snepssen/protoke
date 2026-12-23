import Foundation

enum PilotProtectedPresentation {
    struct Piece: Codable, Equatable {
        let startSample: Int
        let endSample: Int
        let text: String
        let startKind: String
    }

    struct Word: Codable, Equatable {
        let text: String
        let startSample: Int
        let endSample: Int
        let presentation: [String:[Piece]]
    }

    private struct Slot: Hashable {
        let group: Int
        let side: Int
        init(_ role: PilotRole) { group = role.group; side = role.side }
    }

    static func resolve(_ words: [PilotWord], _ baseline: [PilotCompetingClaims.Claim],
                        _ trial: [PilotCompetingClaims.Claim], window: PilotOwnershipWindow) -> [[PilotRole]] {
        var active = baseline.map(\.roles)
        let additions = baseline.indices.flatMap { i -> [(Int,PilotRole)] in
            guard !words[i].locked, baseline[i].route.groups == trial[i].route.groups else { return [] }
            return trial[i].roles.map { (i,$0) }
        }.sorted {
            if $0.1.support != $1.1.support { return $0.1.support > $1.1.support }
            return ($0.0,$0.1.group,-$0.1.side,$0.1.sample) < ($1.0,$1.1.group,-$1.1.side,$1.1.sample)
        }
        let rate = window.rate
        for (i,candidate) in additions {
            if active[i].contains(where:{ Slot($0) == Slot(candidate) }) { continue }
            let orderConflict = active[i].contains { old in
                if old.group == candidate.group {
                    return old.side == 0 ? old.sample >= candidate.sample : candidate.sample >= old.sample
                }
                let (l,r) = old.group < candidate.group ? (old,candidate) : (candidate,old)
                let allowance = l.side == 1 && r.side == 0 ? 0.020*rate : 0
                return Double(l.sample-r.sample) > allowance
            }
            if orderConflict { continue }
            let family = baseline[i].route.groups[candidate.group].family
            func observation(_ e: PilotRole) -> PilotAssociation {
                let items = e.ids.map { window.evidence.observations[$0-1].span }
                let span = PilotInterval(start:items.map(\.start).min()!,end:items.map(\.end).max()!)
                return PilotAssociation(ids:e.ids,span:span,onset:0,release:0,utility:0)
            }
            let new = observation(candidate)
            let contested = (max(0,i-2)..<min(words.count,i+3)).contains { j in
                active[j].contains { edge in
                    let old = observation(edge)
                    let shared = !Set(new.ids).isDisjoint(with:old.ids)
                    if i == j && candidate.group == edge.group {
                        if shared { return false }
                        let other = candidate.side == 1 ? abs(new.span.start-old.span.start) : abs(new.span.end-old.span.end)
                        return Double(other) > 0.020*rate || Double(new.span.overlap(old.span)) <
                            0.65*Double(min(new.span.length,old.span.length))
                    }
                    if i == j && shared { return true }
                    let otherFamily = baseline[j].route.groups[edge.group].family
                    let relation = i <= j ? window.relationship(new,family,old,otherFamily,
                        words[i].endSample,words[j].startSample) : window.relationship(old,otherFamily,new,family,
                        words[j].endSample,words[i].startSample)
                    return relation == .shared || relation == .competing
                }
            }
            if !contested { active[i].append(candidate) }
        }
        return active
    }

    private static func preferred(_ roles: [PilotRole]) -> [PilotRole] {
        let groups = Dictionary(grouping:roles,by:\.transition)
        return groups.keys.sorted().compactMap { i in
            groups[i]?.max { ($0.support,-$0.side) < ($1.support,-$1.side) }
        }
    }

    private static func distinct(_ roles: [PilotRole], word: PilotWord, rate: Double) -> [PilotRole] {
        var last = word.startSample
        return roles.filter { e in
            if Double(e.sample-last) < 0.012*rate || Double(word.endSample-e.sample) < 0.012*rate { return false }
            last = e.sample
            return true
        }
    }

    static func cuts(word: PilotWord, baseline: [PilotRole], resolved: [PilotRole], rate: Double) -> [PilotRole] {
        let keep = distinct(preferred(baseline),word:word,rate:rate)
        let preferredSamples = Dictionary(uniqueKeysWithValues:keep.map { ($0.transition,$0.sample) })
        var chosen = [Int:PilotRole]()
        for edge in resolved where preferredSamples[edge.transition] == edge.sample {
            chosen[edge.transition] = edge
        }
        for e in resolved.sorted(by:{ ($0.support,-$0.side) > ($1.support,-$1.side) }) {
            if chosen[e.transition] != nil { continue }
            let left = chosen.values.filter { $0.transition < e.transition }.map(\.sample).max() ?? word.startSample
            let right = chosen.values.filter { $0.transition > e.transition }.map(\.sample).min() ?? word.endSample
            if Double(e.sample-left) >= 0.012*rate && Double(right-e.sample) >= 0.012*rate { chosen[e.transition] = e }
        }
        return distinct(chosen.values.sorted(by:{ $0.transition < $1.transition }),word:word,rate:rate)
    }

    static func project(_ word: PilotWord, claim: PilotCompetingClaims.Claim, active: [PilotRole],
                        rate: Double, rules: [String:String]) -> Word? {
        guard let language = word.language, !active.isEmpty,
              claim.route.text.folding(options:.caseInsensitive,locale:nil) ==
                word.text.folding(options:.caseInsensitive,locale:nil) else { return nil }
        let groups = claim.route.groups
        let mapping = PilotGraphemeMapping(word:word.text, groups:groups, language:language, rules:rules,
                                            reduced:claim.route.kind.hasPrefix("reduction") || claim.route.kind.hasPrefix("reduced"))
        let cuts = cuts(word:word,baseline:claim.roles,resolved:active,rate:rate)
        let vowels = groups.indices.filter { groups[$0].family == .vowel }
        let starts = [0]+zip(vowels,vowels.dropFirst()).map { max($0+1,$1-1) }
        let ends = Array(starts.dropFirst())+[groups.count]
        let internalTransitions = Set(cuts.map(\.transition))
        var syllables = Set<Int>()
        if vowels.count > 1 {
            for i in vowels.indices where (internalTransitions.contains(starts[i]) || internalTransitions.contains(ends[i])) &&
                active.contains(where:{ $0.group == vowels[i] }) { syllables.insert(starts[i]) }
        }
        let clusters = Array(word.text)
        let observed = cuts.filter { mapping.transitions[$0.transition] != nil }
        let byMode = [
            "adaptive": observed,
            "sound": observed.filter { mapping.unambiguous[$0.transition-1] && mapping.unambiguous[$0.transition] },
            "syllable": observed.filter { syllables.contains($0.transition) }
        ]
        var modes = [String:[Piece]]()
        for (mode,roles) in byMode {
            var points = [(0,word.startSample,"published-word")]
            for e in roles {
                let c = mapping.transitions[e.transition]!
                if c > points.last!.0 && e.sample > points.last!.1 && e.sample < word.endSample {
                    points.append((c,e.sample,"observed-internal"))
                }
            }
            if points.count == 1 { continue }
            points.append((clusters.count,word.endSample,"published-word"))
            modes[mode] = zip(points,points.dropFirst()).map { a,b in
                Piece(startSample:a.1,endSample:b.1,text:String(clusters[a.0..<b.0]),startKind:a.2)
            }
        }
        guard !modes.isEmpty else { return nil }
        return Word(text:word.text,startSample:word.startSample,endSample:word.endSample,presentation:modes)
    }
}
