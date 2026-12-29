import Foundation
import ProtokeNumerics

/// The casting of "e58" plans: which effect leads in each scene, in which colours, and how far anything goes.
///
/// It is written into the plan, so a saved song keeps it when these tables change. The curves themselves are made from it and
/// from the song's sound (`PerformanceStage` in ProtokeStudio). The renderers only draw.
extension Director {
    /// Behind a character, long strips or banks of bars. Over an artwork, its own lamps and sky.
    static let looks = ["auto", "silk", "relay"]
    static let dances = ["automatic", "infinity", "sway", "nod", "still"]

    /// How far things move, and how much light there is. A moderate cinematic song has the looks as the owner accepted them.
    static let reach: [String: Double] = ["low": 0.55, "moderate": 1, "high": 1.15, "maximum": 1.35]
    static let shine: [String: Double] = ["low": 0.75, "moderate": 1, "high": 1.1, "maximum": 1.2]
    static let manner: [String: (move: Double, light: Double)] = ["precision": (0.3, 0.6), "gentle": (0.7, 0.85), "cinematic": (1, 1), "electronic": (1.1, 1.1), "party": (1.25, 1.15)]

    // MARK: Colours

    /// Linear light in the places the effects expect: five of the song's own, hot sparks, six strips, two sides of the stage,
    /// two banks, a lamp and its reflection, the sky and its answer, two fireworks, a fuse and its glow.
    /// Written as text, because long tables of numbers take the compiler minutes.
    private static func colours(_ dyes: String, _ sides: String, _ banks: String, sky: String = "0.086 0.46 1 / 1 0.21 0.43 / 1 0.052 0.32 / 0.04 0.77 1") -> [[Double]] {
        [dyes, sides, banks, "1 0.31 0.062 / 0.93 0.65 0.31", sky, "1 0.53 0.2 / 1 0.54 0.18"].flatMap { (part: String) -> [[Double]] in
            part.split(separator: "/").map { (colour: Substring) -> [Double] in colour.split(separator: " ").map { Double($0)! } }
        }
    }
    private static let accepted = colours("0.98 0.33 0.041 / 0.95 0.053 0.31 / 0.050 0.79 0.92 / 0.49 0.16 0.99 / 0.66 0.27 0.87 / 0.19 0.42 1", "0.13 0.009 0.08 / 0.008 0.08 0.23",
                                          "0.018 0.85 0.58 / 1 0.112 0.014")
    /// The first is where a song begins and returns to. The others are for other parts of it.
    static let stageColours: [String: [[[Double]]]] = [
        "elegant": [accepted, colours("0.95 0.053 0.31 / 0.050 0.79 0.92 / 0.98 0.33 0.041 / 0.19 0.42 1 / 0.49 0.16 0.99 / 0.66 0.27 0.87", "0.10 0.02 0.14 / 0.015 0.10 0.17", "0.49 0.16 0.99 / 1 0.33 0.041")],
        "wild": [accepted, colours("0.02 0.95 0.50 / 1 0.09 0.55 / 0.10 0.50 1 / 1 0.52 0.02 / 0.65 0.10 1 / 0.08 0.92 0.95", "0.16 0 0.12 / 0 0.06 0.28", "1 0.05 0.50 / 0.04 0.52 1", sky: "0 0.75 0.85 / 1 0.08 0.80 / 1 0.04 0.70 / 0.02 0.95 0.75"),
                 colours("1 0.42 0.02 / 0.95 0.03 0.12 / 1 0.72 0.10 / 0.62 0.05 0.95 / 1 0.15 0.45 / 0.20 0.35 1", "0.17 0.025 0.01 / 0.05 0.01 0.20", "1 0.40 0.02 / 0.55 0.06 1", sky: "0.42 0.12 1 / 1 0.42 0.04 / 1 0.30 0.02 / 0.55 0.08 1")],
        "lovely": [colours("1 0.52 0.42 / 1 0.36 0.55 / 0.55 0.80 0.95 / 0.72 0.52 1 / 0.98 0.62 0.80 / 0.60 0.72 1", "0.15 0.04 0.07 / 0.06 0.05 0.17", "1 0.42 0.55 / 0.50 0.55 1", sky: "0.48 0.60 1 / 1 0.42 0.55 / 1 0.38 0.52 / 0.60 0.72 1"),
                   colours("0.55 0.92 0.80 / 1 0.62 0.48 / 0.98 0.78 0.55 / 0.62 0.62 1 / 1 0.50 0.66 / 0.52 0.85 1", "0.04 0.09 0.10 / 0.13 0.05 0.10", "0.45 0.85 0.78 / 1 0.55 0.48", sky: "0.40 0.82 0.78 / 1 0.58 0.46 / 1 0.52 0.42 / 0.45 0.88 0.80")],
        "simple": [colours("0.85 0.88 0.95 / 0.95 0.80 0.45 / 0.55 0.68 0.85 / 0.75 0.80 0.90 / 0.90 0.86 0.75 / 0.45 0.55 0.75", "0.05 0.05 0.07 / 0.03 0.05 0.10", "0.62 0.74 0.90 / 0.92 0.80 0.52", sky: "0.50 0.66 0.90 / 0.92 0.82 0.66 / 0.95 0.85 0.65 / 0.70 0.82 1")],
    ]

    /// Words of fireworks. One alone may mean anything; two different ones do not.
    private static let sparks: Set<String> = ["firework", "fireworks", "rocket", "rockets", "sparkler", "sparklers", "fuse", "boom", "countdown"]

    // MARK: Casting

    /// Adds `performance` for the song and `stage` for each scene.
    static func addPerformance(to plan: inout PyDict, _ structure: PyDict, _ sections: [PyValue], _ c: Controls, words: [PyValue], previous: PyDict?) {
        guard var scenes = plan["scenes"]?.listValue?.map({ $0.dictValue! }), !scenes.isEmpty, let level = creativity[c.creativity] else { return }
        let manner = manner[c.profile] ?? (1, 1), composition = plan["layout"]?["composition"]?.string ?? "protogen", isPicture = plan["background"]?.string == "artwork"
        func number(_ value: Double) -> PyValue { .float(pyRound(value, 4)) }
        let light = (shine[c.intensity] ?? 1) * manner.light
        let heard = Set(words.flatMap { word in (word["text"]?.string ?? "").lowercased().split { !$0.isLetter }.map(String.init) })
        let sets = stageColours[c.aesthetic] ?? [accepted], roles = scenes.map { $0["role"]?.string ?? "flow" }
        let own = (structure["provenance"]?["sources"]?.listValue ?? []).compactMap { $0["role"]?.string }.filter { !["master", "vocals", "backing-vocals", "drums", "percussion", "effects"].contains($0) }
        let move = min(1.6, (reach[c.intensity] ?? 1) * manner.move), busy = min(1, max(0, (move - 1) / 0.6))
        let look = isPicture ? "hearth" : looks.contains(c.look) ? c.look : "auto"

        // The first effect of a song that keeps to one, and of the quiet parts of one that changes. The seed picks among three castings.
        let calm = own.count >= 2 || level > 0 ? "ribbons" : "towers", casting = (c.seed / 3768) % 3
        var leads: [String] = [], seen: [String: Int] = [:]
        for role in roles {
            let loud = ["drop", "peak"].contains(role) || level >= 2 && role == (casting == 1 ? "flow" : casting == 2 ? "build" : "instrumental")
            var lead = look == "silk" ? "ribbons" : look == "relay" ? "towers" : level == 0 ? calm : loud ? "towers" : calm
            // No effect leads three scenes in a row in a song that may change.
            if look == "auto", level >= 2, leads.suffix(2) == [lead, lead] { lead = lead == "ribbons" ? "towers" : "ribbons" }
            leads.append(lead)
        }
        // A song that may change grows towards its last climax: each loud part goes a little further, and the last one brings both effects.
        let loud = roles.indices.filter { roles[$0] == "drop" || roles[$0] == "peak" }, last = loud.last
        for i in scenes.indices {
            let role = roles[i], turn = loud.firstIndex(of: i) ?? 0, part = loud.count > 1 ? Double(turn) / Double(loud.count - 1) : 1, label = sections.indices.contains(i) ? (try? labelText(sections[i])) ?? role : role, times = seen[label, default: 0]
            seen[label] = times + 1
            let isLoud = ["drop", "peak", "instrumental"].contains(role), isQuiet = ["intro", "quiet", "breakdown", "outro"].contains(role)
            var gains: [(String, PyValue)] = []
            if !isPicture {
                // In loud parts a lively profile, or a daring one, lets the other effect join.
                let climax = level >= 2 && i == last && loud.count > 1 ? 0.5 : 0
                let other = look == "auto" && isLoud ? max(level >= 3 ? 0.4 : 0, busy >= 0.9 ? 0.5 : 0, climax) : 0
                for name in ["ribbons", "towers"] { gains.append((name, number(leads[i] == name ? (isQuiet && look == "auto" ? 0.88 : 1) : other))) }
            }
            // The accepted dance lets the music choose. A song with more freedom also nods and stands still.
            var dance = dances.contains(c.dance) ? c.dance : "automatic"
            if dance == "automatic", look == "auto" || look == "hearth", level >= 1 {
                if role == "breakdown" { dance = "still" } else if role == "flow", (times + casting) % 2 == 1 { dance = "nod" } else if role == "drop" || role == "peak" { dance = turn % 3 == 1 && i != last ? "sway" : "infinity" }
            }
            // Colours come back with their part of the song, and only a free director changes them.
            let set = level < 2 || c.aesthetic == "elegant" && look != "auto" ? 0 : role == "drop" || role == "peak" ? (sets.count - 1 + turn) % sets.count : isQuiet || role == "flow" ? 0 : min(1, sets.count - 1)
            scenes[i]["stage"] = .dict(PyDict([("lead", .str(isPicture ? (isLoud ? "sky" : "lamps") : leads[i])), ("gains", .dict(PyDict(gains))), ("strips", .int(look == "auto" && isQuiet ? 4 : 6)),
                                               ("shift", number(look == "auto" ? [0, -0.03, 0.03][times % 3] : 0)), ("colours", .int(set)), ("grow", number(look != "auto" || level < 2 ? 1 : i == last ? 1.22 : loud.contains(i) ? 0.88 + 0.24 * part : 0.8)), ("sky", number(isLoud ? 1 : isQuiet ? 0.55 : 0.8)), ("dance", .str(dance))]))
        }
        // What the owner of the song wants to keep comes from the plan before.
        let locks = c.locks.compactMap(\.string), before = previous?["scenes"]?.listValue ?? []
        let isKept = locks.contains("palette") && previous?["performance"]?["colours"]?.truthy == true
        for (key, lock) in [("colours", "palette"), ("dance", "character")] where locks.contains(lock) {
            for i in scenes.indices.prefix(before.count) { if let value = before[i]["stage"]?[key], var stage = scenes[i]["stage"]?.dictValue { stage[key] = value; scenes[i]["stage"] = .dict(stage) } }
        }
        plan["version"] = 4
        plan["scenes"] = .list(scenes.map(PyValue.dict))
        plan["performance"] = .dict(PyDict([
            ("version", 1), ("look", .str(look)), ("face", .bool(composition != "artwork")), ("tier", .str(c.tier)),
            ("move", number(move)), ("busy", number(busy)), ("light", number(c.reducedFlashing ? min(1, light) : min(1.35, light))),
            ("reduced", .bool(c.reducedMotion)), ("banks", .list(c.banks.map(PyValue.str))),
            ("subjects", .str(c.artwork == "static" ? "still" : c.artwork == "protect" ? "lighting" : c.subjects)),
            ("sparks", .bool(heard.intersection(sparks).count >= 2)), ("snow", .bool((plan["themes"]?.listValue ?? []).contains { $0["theme"]?.string == "winter" })),
            ("colours", isKept ? previous!["performance"]!["colours"]! : .list(sets.map { .list($0.map { .list($0.map { .float($0) }) }) })),
        ]))
    }
}
