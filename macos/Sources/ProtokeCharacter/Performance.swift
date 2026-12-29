import Foundation
import ProtokeNumerics

struct RestingFace: Decodable {
    let eye, mouth: [Double], sharpness: Double
    func face() throws -> Face {
        guard let eye = Eye(eye), let mouth = Mouth(mouth) else { throw CharacterError("The resting face needs six dials.") }
        return Face(eye: eye, mouth: mouth, sharpness: sharpness)
    }
}

/// `face_performance.Performance`: one pose per character frame, from the
/// lyrics, the voice, the music and the director's scenes.
struct Performance: Decodable {
    struct Controls: Decodable {
        let expression, head, rhythm, glow, articulation, eyes, brightnessMin, brightnessMax: Double
        let reduceMotion, reduceFlashing, hue: Bool
        let interpretations: Set<String>
    }
    struct Projection: Decodable {
        struct Entry: Decodable { let text: String, start, end: Int, cuts: [Double] }
        let rate: Double, words: [Entry]
    }
    struct Scene: Decodable { let start, movement, gaze, light: Double }
    struct Tempo: Decodable { let bpm, phase, confidence: Double }
    /// The director's choreography for the head, from the song's score. Its way across the picture is drawn elsewhere.
    struct Dance: Decodable {
        let rate: Double, roll, turn, lift: Packed
        /// Degrees of yaw, pitch and roll. The face turns a little towards where it comes from, as the accepted looks do.
        func at(_ time: Double) -> (yaw: Double, pitch: Double, roll: Double) {
            let last = roll.values.count - 1
            guard last > 0, turn.values.count > last, lift.values.count > last else { return (0, 0, 0) }
            let place = min(Double(last), max(0, time * rate)), i = min(last - 1, Int(place)), part = place - Double(i)
            func value(_ values: [Double]) -> Double { values[i] + (values[i + 1] - values[i]) * part }
            return (-value(turn.values) * 104, value(lift.values) * 150, value(roll.values) * 180 / .pi)
        }
    }

    let duration, sampleRate: Double
    let words: [Word]
    let controls: Controls
    let seed: Int
    let blink, motion: Double
    /// Whether the voice may move the mouth where no lyric does.
    let vocalMouth: Bool
    let tempo: Tempo
    let projection: Projection?
    let scenes: [Scene]?
    let cues: Cues
    let dance: Dance?

    static let fps = 48

    /// `articulation`: visemes in time order; `locked` ones follow hand edits.
    func articulation() throws -> [(start: Double, end: Double, viseme: String, locked: Bool)] {
        struct Identity: Hashable { let text: String, start, end: Int }
        var observed: [Identity: [Double]] = [:]
        for entry in projection?.words ?? [] {
            observed[Identity(text: entry.text, start: entry.start, end: entry.end)] = entry.cuts.map { $0 / projection!.rate }
        }
        var result: [(start: Double, end: Double, viseme: String, locked: Bool)] = []
        for word in words where word.reliable && !word.untimed {
            let (a, b) = try word.timed()
            if b <= a { continue }
            var spans = try Visemes.timeline([word])
            let authored = word.visemes.filter { Visemes.shapes[$0.label] != nil && a <= $0.start && $0.start < $0.end && $0.end <= b }
            if !authored.isEmpty {
                spans = authored.map { VisemeSpan(start: $0.start, end: $0.end, viseme: $0.label) }
            } else if !observed.isEmpty, !word.locked, !word.measured, spans.count > 1 {
                let rate = projection!.rate
                let cuts = observed[Identity(text: word.text, start: Int(even(a * rate)), end: Int(even(b * rate)))] ?? []
                var edges = spans.map(\.start) + [b], used: Set<Double> = []
                for i in 1..<(edges.count - 1) {
                    let nearby = cuts.filter {
                        !used.contains($0) && edges[i - 1] + 0.030 <= $0 && $0 <= edges[i + 1] - 0.030 && abs($0 - edges[i]) <= 0.075
                    }
                    if let best = nearby.min(by: { (abs($0 - edges[i]), $0) < (abs($1 - edges[i]), $1) }) {
                        edges[i] = best
                        used.insert(best)
                    }
                }
                spans = spans.indices.map { VisemeSpan(start: edges[$0], end: edges[$0 + 1], viseme: spans[$0].viseme) }
            }
            for span in spans {
                let end = pyMin(span.end, b)
                if span.start < end { result.append((span.start, end, span.viseme, word.locked || !authored.isEmpty)) }
            }
        }
        return result.stablySorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// `director_inputs.character_intent`, eased across scene changes.
    func intent(_ time: Double, starts: [Double]) -> Scene? {
        guard let scenes, !scenes.isEmpty else { return nil }
        let index = bisectRight(starts, time) - 1, scene = scenes[max(0, index)]
        guard index > 0, time < scene.start + 1.2 else { return scene }
        var t = pyMin(1, pyMax(0, (time - scene.start) / 1.2))
        t = t * t * (3 - 2 * t)
        let old = scenes[index - 1]
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return Scene(start: scene.start, movement: mix(old.movement, scene.movement), gaze: mix(old.gaze, scene.gaze),
                     light: mix(old.light, scene.light))
    }

    private static func smooth(_ value: Double) -> Double {
        let t = clamp(value)
        return t * t * (3 - 2 * t)
    }

    private static func personalised(_ rest: Mouth, _ target: Mouth) -> Mouth {
        let trait = 0.20 + 0.55 * (1 - clamp(target.aperture))
        return Mouth(rest.width * trait + target.width * (1 - trait), target.aperture,
                     rest.curve * trait + target.curve * (1 - trait), rest.skew * trait, rest.jag * trait, rest.weight)
    }

    /// The poses, `VisorMotion.fields` doubles each.
    func poses(_ resting: Face) throws -> [Double] {
        let c = controls, tau = 2 * Double.pi, fps = Double(Self.fps), rest = resting.mouth
        var random = PythonRandom(seed: UInt64(seed))
        let phase = 0 + (tau - 0) * random.random(), glance = 0 + (tau - 0) * random.random()
        let blinks = Blinks(duration: duration, seed: seed, every: blink)
        let spans = try articulation(), starts = spans.map(\.start), sceneStarts = scenes?.map(\.start) ?? []
        var envelopes = [Double](repeating: 0, count: 10)
        var mouth = rest, mouthRests = true
        var activityAge = 0.0, lastPulse = -10.0, lastRestart = -10.0, pulseTrain = 0.0, referencePitch = 0.0
        var resonance: String?
        let rhythmic = clamp((tempo.confidence - 0.55) / 1.45)
        let count = max(0, Int((duration * fps).rounded(.up)) + 1)
        guard count <= 48 * 60 * 60 * 24 else { throw CharacterError("The song is too long.") }
        var out: [Double] = []
        out.reserveCapacity(count * VisorMotion.fields)
        for i in 0..<count {
            let time = even(Double(i) * sampleRate / fps) / sampleRate
            let cue = cues.at(time), level = cue.level, energy = cue.energy, pitch = cue.pitch
            let j = bisectRight(starts, time) - 1
            var s = j >= 0 && time < spans[j].end ? spans[j] : nil
            if j > 0, s == nil || !s!.locked {
                let known = spans[j - 1]
                if known.locked && known.start <= time && time < known.end { s = known }
            }
            let on = cue.active || s != nil ? cue.attack : 0
            if on > 0.52 && time - lastPulse > 0.078 {
                pulseTrain = time - lastPulse < 0.28 ? pyMin(3, pulseTrain + 1) : 1
                lastPulse = time
            } else if time - lastPulse > 0.31 {
                pulseTrain = 0
            }
            if on >= 0.70 && cue.continuity < 0.44 && cue.release > 0.45 && time - lastRestart > 0.08 { lastRestart = time }
            var target = rest, targetRests = true, pulsing = false
            if let s {
                if s.viseme != "rest" { target = Self.personalised(rest, Visemes.shapes[s.viseme]!); targetRests = false }
                if !s.locked && Visemes.vowels.contains(s.viseme) && 0 <= time - lastRestart && time - lastRestart < 0.11 {
                    target.aperture = target.aperture * (0.76 + 0.24 * Self.smooth((time - lastRestart) / 0.11))
                }
            } else if cue.active && vocalMouth {
                var tag = c.interpretations.contains(cue.tag) ? cue.tag : ""
                if resonance == nil || on > 0.68 { resonance = tag == "low resonance" || tag == "narrow tone" ? tag : "continuous" }
                if tag != "frication" { tag = resonance! }
                let shape: Mouth
                if tag == "low resonance" { shape = Mouth(0.76, 0.035, 0.40) }
                else if tag == "narrow tone" { shape = Mouth(0.36, 0.34, 0.15) }
                else if tag == "frication" || cue.frication > 0.60 && c.interpretations.contains("frication") { shape = Visemes.shapes["ff"]! }
                else if pulseTrain >= 2 && c.interpretations.contains("pulses") {
                    shape = Mouth(0.73, 0.19 + 0.25 * exp(-(time - lastPulse) / 0.065), 0.53)
                    pulsing = true
                }
                else if pitch > 0 || cue.continuity > 0.54 { shape = Mouth(0.77, 0.42, 0.31) }
                else { shape = Mouth(0.73, 0.16, 0.34) }
                target = Self.personalised(rest, shape)
                targetRests = false
            }
            if targetRests { resonance = nil }
            if pitch > 0 {
                if referencePitch == 0 { referencePitch = pitch }
                referencePitch += (pitch - referencePitch) * 0.015
            }
            let bend = pitch > 0 && referencePitch != 0 ? clamp(log2(pitch / referencePitch) * 2.1, -1, 1) : 0
            if !targetRests && (s == nil || (!s!.locked && Visemes.vowels.contains(s!.viseme))) {
                let expressive = c.interpretations.contains("register") ? bend * 0.028 * c.expression : 0
                target.aperture = clamp(target.aperture + expressive)
            }
            if targetRests && !zip(mouth.values, rest.values).contains(where: { abs($0 - $1) >= 0.002 }) {
                mouth = rest
                mouthRests = true
            } else {
                var seconds = targetRests ? 0.072 : 0.044 - 0.019 * c.articulation
                if targetRests && cue.release > 0.4 { seconds *= 0.78 }
                mouth = mouth.blended(target, 1 - exp(-1 / (fps * seconds)))
                mouthRests = false
            }
            activityAge = targetRests ? 0 : activityAge + 1 / fps
            let vocal = cue.active || s != nil ? 1.0 : 0.0
            let sustained = Self.smooth((activityAge - 0.45) / 1.25) * (0.55 + 0.45 * power(sin(time * 0.66 + phase), 2))
            var move = (0.08 + 0.92 * Self.smooth(energy)) * c.head * motion
            move *= c.reduceMotion ? 0.25 : 1
            let scene = intent(time, starts: sceneStarts)
            if let scene { move *= scene.movement }
            let beat = tau * (time - tempo.phase) * tempo.bpm / 60, slow = time * 0.63 + phase
            let retrigger = c.interpretations.contains("retrigger") ? on : 0
            let musical = clamp(0.72 * energy + 0.18 * cue.impact + 0.10 * rhythmic)
            let light0 = 0.50 * energy + 0.30 * level * vocal + 0.20 * retrigger
            let eye0 = 0.26 * c.eyes + 0.23 * c.eyes * sustained - 0.17 * energy * c.eyes
            let yaw0 = move * (0.72 * sin(slow) + 0.20 * sin(time * 0.32 + glance))
            let pitch0 = move * (0.42 * cos(slow * 0.76) + 0.14 * bend)
            let aims = [vocal, musical, bend, light0, clamp(eye0, -0.28, 0.65), yaw0, pitch0,
                        move * sin(slow * 0.91 + glance), move, 0.14 * retrigger + 0.36 * cue.impact]
            let speeds = [0.095, 0.40, 0.115, c.reduceFlashing ? 0.22 : 0.13, 0.34, 0.29, 0.26, 0.38, 0.55, 0.18]
            for k in 0..<10 { envelopes[k] = envelopes[k] + (aims[k] - envelopes[k]) * (1 - exp(-1 / (fps * speeds[k]))) }
            let vocalSmooth = envelopes[0], energySmooth = envelopes[1], pitchSmooth = envelopes[2], light = envelopes[3]
            let eye = envelopes[4], yaw = envelopes[5], lean = envelopes[6], roll = envelopes[7], travel = envelopes[8], accent = envelopes[9]
            let blink = blinks.openness(time)
            let squint = eye * c.expression * (0.45 + 0.55 * vocalSmooth) + 0.13 * sustained * c.eyes * c.expression
            let asymmetry = 0.065 * sin(slow * 0.48) * c.eyes * c.expression
            let nod = power(cos(beat), 3) * rhythmic * c.rhythm * energySmooth
            let glancing = c.eyes * c.expression * (c.reduceMotion ? 0.25 : 1)
            var gazeX = 2.9 * glancing * (0.69 * sin(slow * 0.58 + glance) - 0.30 * yaw)
            let gazeY = 1.9 * glancing * (0.60 * cos(slow * 0.67) + 0.25 * pitchSmooth)
            if let scene { gazeX = gazeX + scene.gaze * glancing }
            // The eyes lead the head a little.
            let step = dance?.at(time)
            if let step { gazeX = gazeX - 0.16 * step.yaw * glancing }
            let pulse = pulsing ? 0.009 * exp(-(time - lastPulse) / 0.1) : 0
            let low = c.brightnessMin, high = c.brightnessMax
            let amount = c.glow * (c.reduceFlashing ? 0.48 : 0.87) * (scene?.light ?? 1)
            out.append(mouthRests ? 1 : 0)
            out += mouth.values
            out.append(clamp((1 - squint + asymmetry) * blink, 0, 1.14))
            out.append(clamp((1 - squint - asymmetry) * blink, 0, 1.14))
            out.append(gazeX)
            out.append(gazeY)
            out.append(clamp(23 * yaw, -28, 28) + (step?.yaw ?? 0))
            out.append(clamp(16 * lean + 2.6 * nod * travel, -19, 19) + (step?.pitch ?? 0))
            out.append(clamp(5 * roll, -7, 7) + (step?.roll ?? 0))
            out.append(0.034 * travel * sin(slow))
            out.append(0.019 * travel * sin(2 * slow) + 0.012 * nod * travel + pulse * travel)
            out.append(clamp(low + (high - low) * (0.26 + amount * (light + accent * 0.36)), low, high))
            out.append(clamp(low + (high - low) * (0.45 + amount * (energySmooth * 0.36 + accent * 0.15)), low, high))
            out.append(c.hue ? pitchSmooth * 0.13 * c.glow : 0)
        }
        return out
    }
}

/// `face_performance.Cues`: what the voice and music are doing at a time.
struct Cues: Decodable {
    struct Music: Decodable { let waveform, bands: Packed, origin: Double }
    struct Stem: Decodable { let intensity: Packed, offset: Double }
    struct Native: Decodable {
        let lead: Bool
        /// Ten values per observation; NaN where the analysis has none.
        let trajectory, onsets, releases: Packed
    }
    struct Cue {
        var level = 0.0, active = false, attack = 0.0, release = 0.0, continuity = 0.0, pitch = 0.0, frication = 0.0
        var tag = "activity", energy = 0.0, impact = 0.0
    }
    let rate, step: Double
    let vocals: Vocals?
    let music: Music?
    let native: Native?
    let stems: [Stem]
    private var samples: [Double] = []

    private enum CodingKeys: String, CodingKey { case rate, step, vocals, music, native, stems }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rate = try c.decode(Double.self, forKey: .rate)
        step = try c.decode(Double.self, forKey: .step)
        vocals = try c.decodeIfPresent(Vocals.self, forKey: .vocals)
        music = try c.decodeIfPresent(Music.self, forKey: .music)
        native = try c.decodeIfPresent(Native.self, forKey: .native)
        stems = try c.decode([Stem].self, forKey: .stems)
        let trace = native?.trajectory.values ?? []
        guard trace.count % 10 == 0, (music?.bands.values.count ?? 0) % 4 == 0 else { throw CharacterError("The cues are incomplete.") }
        samples = stride(from: 0, to: trace.count, by: 10).map { trace[$0] }
    }

    func at(_ time: Double) -> Cue {
        var cue = Cue()
        let vocals = vocals.flatMap { $0.levels.isEmpty ? nil : $0 }
        if let vocals {
            cue.level = vocals.level(time)
            cue.active = vocals.singing(time)
            if let e = vocals.evidence {
                let i = vocals.index(time)
                if i >= 0 && i < vocals.levels.count {
                    cue.tag = vocals.tag(i, e)
                    cue.pitch = e.f0.values[i]
                    cue.continuity = e.continuity.values[i]
                    cue.attack = e.attack.values[i]
                    cue.release = e.release.values[i]
                    cue.frication = cue.tag == "frication" ? 0.8 : 0
                }
            }
        }
        if let native, !samples.isEmpty {
            let sample = even(time * rate), i = max(0, bisectRight(samples, sample) - 1) * 10, row = native.trajectory.values
            func value(_ k: Int, _ missing: Double) -> Double { row[i + k].isNaN ? missing : row[i + k] }
            let measured = value(1, 0)
            if measured != 0 { cue.pitch = measured }
            cue.continuity = value(2, cue.continuity)
            cue.frication = value(3, cue.frication)
            if native.lead {
                let level = row[i + 5]
                cue.active = cue.active || row[i + 4] != 0 && level > -46 || cue.frication > 0.73 && level > -34
                let steady = value(6, 0) > 0.69 && value(7, 0) < 2.6 && value(8, 0) < 2.6
                if ["unknown", "activity", "voiced"].contains(cue.tag), steady, cue.frication < 0.32 {
                    if 0 < cue.pitch && cue.pitch < 230 { cue.tag = "low resonance" } else if cue.pitch > 870 { cue.tag = "narrow tone" }
                }
            }
            let onsets = native.onsets.values, releases = native.releases.values
            let l = bisectRight(onsets, sample) - 1, r = bisectRight(releases, sample) - 1
            if l >= 0, 0 <= sample - onsets[l], sample - onsets[l] < 0.038 * rate, value(9, 0) > 0.27 { cue.attack = pyMax(0.65, cue.attack) }
            if r >= 0, 0 <= sample - releases[r], sample - releases[r] < 0.038 * rate { cue.release = pyMax(0.55, cue.release) }
        } else if let vocals, cue.active, vocals.evidence == nil {
            cue.attack = clamp(9 * (cue.level - vocals.level(time - 0.055)))
        }
        if let music {
            let wave = music.waveform.values, i = Int((time - music.origin) * 50)
            if i >= 0 && i < wave.count { cue.energy = clamp(wave[i] / 100) }
            let bands = music.bands.values
            if !bands.isEmpty {
                let j = Int((time - music.origin) * 20)
                if j > 0 && j < bands.count / 4 {
                    cue.impact = clamp(pySum((0..<4).map { pyMax(0, bands[j * 4 + $0] - bands[j * 4 - 4 + $0]) }) / 120)
                }
            }
        }
        for stem in stems {
            let values = stem.intensity.values, j = Int((time * 1e6 - stem.offset) / step)
            if j > 0 && j < values.count { cue.impact = pyMax(cue.impact, clamp((values[j] - values[j - 1]) * 2)) }
        }
        return cue
    }
}
