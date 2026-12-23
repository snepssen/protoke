import Foundation
import ProtokeDirector
import ProtokeNumerics

/// What FFmpeg is told to draw for the Compatibility renderer
/// (`video_effects.py`, `lyrics_engine.ass_excerpt`).
enum Compatibility {
    private static func fixed(_ value: Double, _ digits: Int = 3) -> String { String(format: "%.\(digits)f", value) }

    /// A file name inside a subtitles filter: FFmpeg reads it twice, each time with its own quoting.
    static func escaped(_ path: String) -> String {
        let option = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ":", with: "\\:").replacingOccurrences(of: "'", with: "\\'")
        return String(option.unicodeScalars.flatMap { "\\'[],;".unicodeScalars.contains($0) ? ["\\", $0] : [$0] }.map(Character.init))
    }

    private static func edgeGlow(_ accent: String, _ strength: Double) -> String {
        [(0, 0.11), (10, 0.085), (20, 0.063), (30, 0.044), (40, 0.028), (50, 0.014)].map { inset, alpha in
            "drawbox=x=\(inset):y=\(inset):w=iw-\(inset * 2):h=ih-\(inset * 2):color=0x\(accent)@\(fixed(alpha * strength)):t=10"
        }.joined(separator: ",")
    }

    /// The whole picture, and which sound goes with it. The face is drawn over
    /// every treatment of the artwork, and the lyrics over the face.
    static func graph(_ width: Int, _ height: Int, _ settings: PyDict, lyrics: String, face: String?, equaliser: String?,
                      party commands: String?, motion: PartyMotion.Map?) -> (filters: String, audio: String) {
        let mode = settings.text("visualMode", "ambient"), accent = PreparedState.hex(settings["accent"])
        let party = mode == "party" && commands != nil, extreme = party && settings.flag("extremeMode")
        let controls = settings["motionControls"]?.dictValue
        var video = "fps=60"
        if !["still", "party"].contains(mode) {
            video += ",zoompan=z='1.035+0.006*sin(on/55)':x='iw/2-(iw/zoom/2)+sin(on/49)*5':y='ih/2-(ih/zoom/2)+cos(on/61)*5':d=1:s=\(width)x\(height):fps=60"
                + ",eq=brightness='0.010*sin(2*PI*t/4.2)':saturation=1.05:eval=frame," + edgeGlow(accent, 0.68)
        }
        var graph = ["[0:v]\(video)[base]"], audio = "1:a:0"
        // The equaliser is always drawn from the song's analysis, so only its shader needs the sound itself.
        let shader = extreme && equaliser != nil
        if party, let commands {
            graph = ["[0:v]fps=60,sendcmd=f=\(commands),split[clean][motion]"] + (motion?.filters(width, height) ?? [])
            var effects: [String] = [], source = motion == nil ? "motion" : "warped"
            if controls?.flag("hue") ?? true {
                let hue = "hue@party=h=0:s=\(extreme ? "1.78" : "1.34")"
                if let controls {
                    graph.append("[\(source)]split[hue_base][hue_in];[hue_in]\(hue)[hue_out]")
                    graph.append("[hue_out][hue_base]blend=all_mode=normal:all_opacity=\(fixed(controls.number("hueStrength", 0)))[colour]")
                    source = "colour"
                } else { effects.append(hue) }
            }
            if extreme { effects += ["rgbashift=rh=9:rv=-4:bh=-9:bv=4:edge=wrap", "eq@flash=brightness=-0.035:contrast=1.16:saturation=1.45"] }
            if controls == nil { effects.append(edgeGlow(accent, extreme ? 1.72 : 1.28)) }
            graph.append("[\(source)]\(effects.isEmpty ? "null" : effects.joined(separator: ","))[wet]")
        }
        if shader {
            graph.append("[1:a]asplit=2[audioout][shadersource]")
            audio = "[audioout]"
            graph.append("[shadersource]showspectrum=s=320x180:slide=scroll:mode=combined:color=rainbow:scale=cbrt:fscale=log:saturation=2:gain=3:fps=30,"
                         + "tmix=frames=8,gblur=sigma=5,scale=\(width):\(height):flags=fast_bilinear,format=yuv420p[shader]")
            graph.append("[wet][shader]blend=all_mode=screen:all_opacity=0.34[reactive]")
        }
        if party { graph.append("[\(shader ? "reactive" : "wet")][clean]blend@party=all_mode=normal:all_opacity=0[base]") }
        var last = "base"
        if party, controls?.flag("lights") == true {
            graph.append("[base]split[unlit][light_in]")
            graph.append("[light_in]\(edgeGlow(accent, extreme ? 1.72 : 1.28))[lit]")
            graph.append("[lit][unlit]blend@lights=all_mode=normal:all_opacity=0[light_base]")
            last = "light_base"
        }
        for (track, name) in [(equaliser, "decorated"), (face, "faced"), (Optional(lyrics), "video")] {
            guard let track else { continue }
            graph.append("[\(last)]subtitles=\(escaped(track))[\(name)]")
            last = name
        }
        return (graph.joined(separator: ";"), audio)
    }

    /// The timed changes of party light and colour (`video_effects.party_command_script`).
    static func commands(_ strength: [(time: Double, level: Double)], _ beats: [Double], extreme: Bool, offset: Int, _ controls: PyDict?) -> String {
        guard let end = strength.last else { return "" }
        let last = strength.count - 1, rate = last > 0 ? 1 / strength[1].time : 60
        var commands: [Int: [String]] = [:], opacity: Double?, light: Double?, beat = -1
        for frame in stride(from: 0, to: max(1, Int((end.time * 60).rounded(.up))), by: 2) {
            let level = pyRound(strength[min(last, pyRoundInt(Double(frame) * rate / 60))].level, 3)
            if level != opacity {
                commands[frame] = ["blend@party all_opacity \(fixed(level))"]
                opacity = level
            }
            guard let controls, controls.flag("lights") else { continue }
            let time = Double(frame) / 60
            while beat + 1 < beats.count, beats[beat + 1] <= time { beat += 1 }
            let phase = beat < 0 ? time * 2
                : Double(offset + beat) + (time - beats[beat]) / max(0.24, beat + 1 < beats.count ? beats[beat + 1] - beats[beat] : 0.5)
            let pulse = 0.38 + 0.62 * (1 + cos(2 * Double.pi * phase * controls.number("lightsSpeed", 1))) / 2
            let lit = pyRound(level * pulse * controls.number("lightsStrength", 1), 3)
            if lit != light {
                commands[frame, default: []].append("blend@lights all_opacity \(fixed(lit))")
                light = lit
            }
        }
        let hue = controls?.flag("hue") ?? true, step = (extreme ? 83 : 57) * (controls?.number("hueSpeed", 1) ?? 1)
        func angle(_ number: Int) -> String { fixed((Double(number) * step).truncatingRemainder(dividingBy: 360)) }
        if offset > 0, hue { commands[0, default: []].append("hue@party h \(angle(offset))") }
        for (index, time) in beats.enumerated() {
            let frame = Int((time * 60).rounded(.up))
            if hue { commands[frame, default: []].append("hue@party h \(angle(offset + index + 1))") }
            if extreme, strength[min(last, pyRoundInt(time * rate))].level > 0.3 {
                commands[frame, default: []].append("eq@flash brightness 0.20")
                commands[frame + 3, default: []].append("eq@flash brightness -0.035")
            }
        }
        return commands.keys.sorted().map { "\(fixed(max(0, Double($0) / 60 - 0.000001), 6)) \(commands[$0]!.joined(separator: ", "));\n" }.joined()
    }

    // MARK: Excerpts

    private static func seconds(_ clock: Substring) -> Double {
        clock.split(separator: ":").reduce(0) { $0 * 60 + (Double($1.trimmingCharacters(in: .whitespaces)) ?? 0) }
    }

    /// The events of a subtitle track in one stretch of the song, on that stretch's own clock.
    static func excerpt(_ document: String, from start: Double, length: Double) -> String {
        document.split(separator: "\n", omittingEmptySubsequences: false).dropLast(document.hasSuffix("\n") ? 1 : 0).compactMap { line -> String? in
            guard line.hasPrefix("Dialogue:") else { return String(line) }
            var fields = line.split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false)
            let a = seconds(fields[1]) - start, b = seconds(fields[2]) - start, low = max(0, a), high = min(length, b)
            guard high - low >= 0.01 else { return nil }
            var text = String(fields[3])
            if text.hasPrefix("Face,"), low > a || high < b { text = clipped(text, (low - a) / (b - a), (high - a) / (b - a)) }
            fields[1] = Substring(LyricSubtitles.time(low))
            fields[2] = Substring(LyricSubtitles.time(high))
            fields[3] = Substring(text)
            return fields.joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }

    private static let move = try! NSRegularExpression(pattern: #"\\move\(([-.\d]+),([-.\d]+),([-.\d]+),([-.\d]+)\)"#)
    private static let tilt = try! NSRegularExpression(pattern: #"\\frz([-.\d]+)\\t\(\\frz([-.\d]+)\)"#)

    /// Keeps a face moving and tilting as it did when its cue is cut at either end.
    private static func clipped(_ text: String, _ begin: Double, _ end: Double) -> String {
        func replace(_ pattern: NSRegularExpression, _ text: String, _ made: ([Double]) -> String) -> String {
            var text = text
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                let values = (1..<match.numberOfRanges).map { Double(text[Range(match.range(at: $0), in: text)!]) ?? 0 }
                text.replaceSubrange(Range(match.range, in: text)!, with: made(values))
            }
            return text
        }
        func between(_ a: Double, _ b: Double, _ t: Double) -> String { fixed(a + (b - a) * t) }
        let moved = replace(move, text) { v in
            "\\move(\(between(v[0], v[2], begin)),\(between(v[1], v[3], begin)),\(between(v[0], v[2], end)),\(between(v[1], v[3], end)))"
        }
        return replace(tilt, moved) { v in "\\frz\(between(v[0], v[1], begin))\\t(\\frz\(between(v[0], v[1], end)))" }
    }
}

extension MusicAnalysis {
    /// A stretch of the song, as loud as it is within the whole (`audio_visuals.excerpt`).
    func excerpt(from start: Double, length: Double) -> MusicAnalysis {
        func part<Row>(_ rows: [Row], _ rate: Double) -> [Row] {
            let first = min(rows.count, pyRoundInt(start * rate))
            return Array(rows[first..<min(rows.count, first + Int((length * rate).rounded(.up)))])
        }
        return MusicAnalysis(duration: length, bands: part(bands, Equaliser.fps), strength: part(strength, 80).enumerated().map { (Double($0) / 80, $1.level) },
                             beats: beats.filter { start <= $0 && $0 < start + length }.map { $0 - start }, beatOffset: beats.filter { $0 < start }.count,
                             vocals: vocals.map { part($0, Equaliser.fps) }, motion: motion, origin: origin + start)
    }
}
