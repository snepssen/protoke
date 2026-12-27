import Foundation
import Testing
@testable import ProtokeDirector
@testable import ProtokeStudio

private func word(_ text: String, _ start: Double, _ end: Double, _ more: (String, PyValue)...) -> PyDict {
    PyDict([("text", .str(text)), ("start", .float(start)), ("end", .float(end))] + more)
}

/// A word in parts that each begin where the last ends.
private func parted(_ parts: [String], _ times: [Double]) -> PyDict {
    let text = parts.joined()
    var before = ""
    let cues = parts.enumerated().map { i, part -> PyValue in
        defer { before += part }
        return .dict(PyDict([("start", .float(times[i])), ("end", .float(times[i + 1])), ("prefix", .str(before)), ("active", .str(part)),
                             ("suffix", .str(String(text.dropFirst(before.count + part.count))))]))
    }
    return word(text, times[0], times.last!, ("karaokeUnits", .list(cues)))
}

private struct Event { let layer: Int, start, end: String, kind, place, text: String }

@Suite struct FixedFocusTests {
    private func draw(_ words: [PyDict], lines: [[Int]]? = nil, _ look: [(String, PyValue)] = [], format: String = "landscape") throws -> [Event] {
        var settings = PyDict([("lyricDisplay", "focus")] + look)
        Look.normalise(&settings, defaults: PyDict())
        let timeline = Timeline(words: words, lines: lines)
        let text = FixedFocus.document(timeline, .init(PyDict([("lyricDisplay", "focus")] + look)), colours: .init(), font: "Arial", format: try .named(format), pause: 1.2)
        return text.split(separator: "\n").filter { $0.hasPrefix("Dialogue: ") }.map { row in
            let fields = row.dropFirst(10).split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false).map(String.init), body = fields[8]
            let close = body.firstIndex(of: "}")!
            return Event(layer: Int(fields[0])!, start: fields[1], end: fields[2], kind: fields[3], place: String(body[...close]),
                         text: String(body[body.index(after: close)...]))
        }
    }
    private func bare(_ text: String) -> String { text.replacing(/\{[^}]*\}/, with: "") }
    private func anchor(_ events: [Event]) -> [Event] { events.filter { $0.kind == "Active" } }
    /// The upcoming text that can be seen: what follows the last mark that ends the unseen part.
    private func next(_ events: [Event]) -> [Event] {
        events.filter { $0.kind == "Inactive" }.map { event in
            let seen = (event.place + event.text).components(separatedBy: "{\\1a").last!
            return Event(layer: event.layer, start: event.start, end: event.end, kind: event.kind, place: event.place, text: "{\\1a" + seen)
        }
    }

    private let song = [word("Every", 1, 1.3), word("word", 1.3, 1.7), word("lands", 1.7, 2.4), word("right", 2.4, 2.9), word("here", 2.9, 3.6)]

    @Test func theActiveTextNeverLeavesItsAnchorWhateverFollows() throws {
        var places: Set<String> = [], shown: Set<[String]> = []
        for ahead in ["none", "segments", "words"] {
            for count in 1...5 {
                for flow in ["horizontal", "vertical"] {
                    for place in ["right", "below"] {
                        let events = try draw(song, [("focusAhead", .str(ahead)), ("focusCount", .int(count)), ("focusFlow", .str(flow)), ("focusNextPlace", .str(place))])
                        places.formUnion(anchor(events).map(\.place))
                        shown.insert(anchor(events).map { "\($0.start) \($0.end) \($0.text)" })
                    }
                }
            }
        }
        #expect(places == ["{\\an5\\pos(576,799)}"])
        #expect(shown.count == 1)
    }

    @Test func eachUnitReplacesTheLastAtItsOwnTime() throws {
        let events = anchor(try draw(song, [("focusAhead", "none")]))
        #expect(events.map { bare($0.text) } == ["Every", "word", "lands", "right", "here"])
        #expect(events.map(\.start) == ["0:00:01.00", "0:00:01.30", "0:00:01.70", "0:00:02.40", "0:00:02.90"])
        // It leaves with the voice.
        #expect(events[4].text.contains("&H00D4FF&") && events[4].end == "0:00:03.60")
    }

    @Test func lookAheadShowsAsMuchAsWasAsked() throws {
        for count in 1...5 {
            let events = next(try draw(song, [("focusCount", .int(count)), ("focusSize", 0.08), ("focusX", 0.2), ("focusWidth", 0.3)]))
            // Before the voice starts, then beside each word but the last.
            #expect(events.map { bare($0.text) } == (0..<5).map { song[$0..<min(5, $0 + count)].map(\.text).joined(separator: " ") })
            #expect(events[0].start == "0:00:00.35" && events[0].end == "0:00:01.00")
            #expect(next(try draw(song, [("focusCount", .int(count)), ("focusFlow", "vertical"), ("focusY", 0.4)])).filter { $0.start == "0:00:01.00" }.count == min(4, count))
        }
        #expect(next(try draw(song, [("focusAhead", "none")])).isEmpty)
    }

    @Test func segmentsAndWordsAheadAreDifferentThings() throws {
        let words = [parted(["beau", "ti", "ful"], [1, 1.4, 1.7, 2.2]), word("day", 2.2, 3)]
        let parts = try draw(words, [("focusAhead", "segments"), ("focusCount", 2)])
        #expect(anchor(parts).map { bare($0.text) } == ["beau", "ti", "ful", "day"])
        #expect(next(parts).map { bare($0.text) } == ["beau ti", "ti ful", "ful day", "day"])
        #expect(next(try draw(words, [("focusCount", 2)])).map { bare($0.text) } == ["beautiful day", "day", "day", "day"])
    }

    @Test func aSoundTooShortToReadStaysWithTheNext() throws {
        let words = [parted(["s", "t", "ay", "s"], [1, 1.03, 1.05, 1.6, 1.64])]
        let events = anchor(try draw(words))
        #expect(events.map { bare($0.text) } == ["stays"] && events[0].start == "0:00:01.00" && events[0].end == "0:00:01.64")
        #expect(anchor(try draw([parted(["s", "tay", "ing"], [1, 1.03, 1.5, 1.8])])).map { bare($0.text) } == ["stay", "ing"])
    }

    @Test func aWordThatFillsLetterByLetterDoesNotGrow() throws {
        func cue(_ active: String, _ start: Double, _ end: Double) -> PyValue { .dict(PyDict([("start", .float(start)), ("end", .float(end)), ("prefix", ""), ("active", .str(active)), ("suffix", "")])) }
        let held = word("ohh", 1, 4, ("karaokeUnits", .list([cue("o", 1, 2), cue("oh", 2, 3), cue("ohh", 3, 4)])))
        let events = anchor(try draw([held]))
        #expect(events.map { bare($0.text) } == ["ohh"])
        #expect(events[0].start == "0:00:01.00" && events[0].end == "0:00:04.00")
    }

    @Test func silenceIsShownAsSilence() throws {
        let events = try draw([word("before", 1, 1.5), word("after", 11, 11.5)])
        #expect(anchor(events).map(\.end) == ["0:00:01.50", "0:00:11.50"])
        // Nothing is announced across the pause, and the next words return just before the voice.
        #expect(next(events).map(\.start) == ["0:00:00.35", "0:00:10.35"])
        // A pause too short to see does not make the text blink.
        #expect(anchor(try draw([word("one", 1, 1.5), word("two", 1.53, 2)])).map(\.end) == ["0:00:01.53", "0:00:02.00"])
    }

    @Test func aWordTooShortToReadIsShownWithItsNeighbour() throws {
        #expect(anchor(try draw([word("a", 1, 1.03), word("cat", 1.03, 1.5)])).map { bare($0.text) } == ["a cat"])
        #expect(anchor(try draw([word("cat", 1, 1.5), word("a", 1.5, 1.53)])).map { bare($0.text) } == ["cat a"])
        // Hand timing is exact.
        let hand = anchor(try draw([word("a", 1, 1.03, ("manual", true)), word("cat", 1.03, 1.5)]))
        #expect(hand.map { bare($0.text) } == ["a", "cat"] && hand[0].end == "0:00:01.03")
    }

    @Test func aWordWithNoLengthStillAppears() throws {
        for words in [[word("I", 1, 1), word("extraordinarily", 1, 2)], [word("extraordinarily", 1, 2), word("so", 2, 2)]] {
            let text = anchor(try draw(words, [("focusSize", 0.3)])).map { bare($0.text) }.joined(separator: " ")
            for w in words { #expect(text.contains(w.text)) }
        }
    }

    @Test func aWordWithoutATimeIsNeverHighlighted() throws {
        let events = anchor(try draw([word("sung", 1, 2), word("maybe", 2, 4, ("timing_reliable", false)), word("again", 3, 4)]))
        #expect(events.map { bare($0.text) } == ["sung", "maybe", "again"])
        #expect(!events[1].text.contains("&H00D4FF&") && events[1].end == "0:00:03.00" && events[2].start == "0:00:03.00")
    }

    @Test func aPhraseStaysWholeAndGrowsAwayFromTheUpcomingText() throws {
        let fast = "all of these are sung much too fast to follow".split(separator: " ").enumerated().map { word(String($1), 1 + Double($0) * 0.1, 1.1 + Double($0) * 0.1, ("presentation", "phrase")) }
        let events = anchor(try draw(fast + [word("done", 4, 5)], lines: [Array(0..<10), [10]])).filter { $0.start == "0:00:01.00" }
        #expect(events.count > 1 && events.map { bare($0.text) }.joined(separator: " ") == "all of these are sung much too fast to follow")
        #expect(events.last?.place == "{\\an5\\pos(576,799)}")
        #expect(Set(events.map(\.end)) == ["0:00:02.00"])
    }

    @Test func oneSizeForTheWholeSongThatTheLongestWordFits() throws {
        func size(_ words: [PyDict], _ look: [(String, PyValue)] = [], _ format: String) throws -> Int {
            let text = FixedFocus.document(Timeline(words: words, lines: nil), .init(PyDict(look)), colours: .init(), font: "Arial", format: try .named(format), pause: 1.2)
            return Int(text.split(separator: "\n").first { $0.hasPrefix("Style: Active,") }!.split(separator: ",")[2])!
        }
        #expect(try size(song, [], "landscape") == 130)
        #expect(try size(song, [], "portrait") == 130)
        #expect(try size(song, [("focusWidth", 0.2)], "landscape") < 130)
        let long = song + [word("Supercalifragilisticexpialidocious", 4, 6)]
        #expect(try size(long, [], "portrait") < 60)
        #expect(try size(song, [("focusSize", 0.2)], "landscape") == 216)
    }

    @Test func placesAreSharesOfThePicture() throws {
        let look: [(String, PyValue)] = [("focusX", 0.25), ("focusY", 0.5), ("focusAlign", "left"), ("focusNextX", 0.1), ("focusNextY", -0.315),
                                         ("focusNextPlace", "below")]
        #expect(anchor(try draw(song, look))[0].place == "{\\an4\\pos(480,540)}")
        #expect(next(try draw(song, look))[0].place == "{\\an4\\pos(672,324)}")
        #expect(anchor(try draw(song, look, format: "portrait"))[0].place == "{\\an4\\pos(270,960)}")
        // Upcoming lines above the anchor grow upwards.
        let above = next(try draw(song, look + [("focusFlow", "vertical")])).filter { $0.start == "0:00:01.00" }.map(\.place)
        #expect(above == ["{\\an4\\pos(672,324)}", "{\\an4\\pos(672,250)}", "{\\an4\\pos(672,176)}"])
    }

    @Test func eachTextHasItsBoxAndStaysInIt() throws {
        // Words of every length: the active text keeps its anchor and what follows always starts at the same edge.
        let mixed = ["I", "extraordinary", "a", "wonderful", "go", "now"].enumerated().map { word($1, 1 + Double($0), 2 + Double($0)) }
        for (side, start) in [("left", 0.74), ("center", 0.52), ("right", 0.3)] as [(String, Double)] {
            for ahead in ["words", "segments"] {
                let events = try draw(mixed, [("focusAlign", .str(side)), ("focusAhead", .str(ahead)), ("focusCount", 1), ("focusWidth", 0.44)]).filter { $0.kind == "Inactive" }
                // (0.34 + 0.3) letters of upcoming text between the boxes.
                let between: Double = 0.64 * 0.42 * 0.12 * 1080, x = Int((start * 1920 + between).rounded())
                #expect(events.count > 1 && Set(events.map(\.place)).count == 1 && events[0].place.hasPrefix("{\\an4\\pos(\(x),799)"))
                // As tall as the active text, so both stand on one baseline.
                #expect(events.allSatisfy { ($0.place + $0.text).contains("{\\rActive\\alpha&HFF&\\fscx1}\\h{\\rInactive}") })
            }
        }
        let stack = try draw(song, [("focusFlow", "vertical")]).filter { $0.kind == "Inactive" && $0.start == "0:00:01.00" }
        #expect(next(stack).map { bare($0.text) } == ["word", "lands", "right"] && Set(stack.map { $0.place.split(separator: ",")[0] }).count == 1 && Set(stack.map(\.place)).count == 3)
    }

    @Test func activeTextFitsItsBox() throws {
        for width in [0.2, 0.44, 0.9] {
            let text = FixedFocus.document(Timeline(words: song + [word("extraordinary", 4, 5)], lines: nil), .init(PyDict([("focusWidth", .float(width)), ("focusX", 0.5), ("focusSize", 0.4)])),
                                           colours: .init(), font: "Arial", format: try .named("landscape"), pause: 1.2)
            let size = Double(text.split(separator: "\n").first { $0.hasPrefix("Style: Active,") }!.split(separator: ",")[2])!
            #expect(LyricLayout.readingWidth("extraordinary") * size <= width * 1920 + 8)
        }
    }

    @Test func upcomingTextThatWouldLeaveThePictureIsNotShown() throws {
        func shown(_ look: [(String, PyValue)]) throws -> [String] { next(try draw(song, look + [("focusCount", 5)])).filter { $0.start == "0:00:01.00" }.map { bare($0.text) } }
        #expect(try shown([("focusX", 0.2), ("focusWidth", 0.3)]) == ["word lands right here"])
        #expect(try shown([("focusX", 0.6)]) == ["word"])
        #expect(try shown([("focusAlign", "right"), ("focusX", 0.95)]).isEmpty)
    }

    @Test func textThatRunsLeftKeepsTheNextNearest() throws {
        let rows = try draw([word("שלום", 1, 2), word("עולם", 2, 3)]).filter { $0.kind == "Inactive" }
        #expect(rows[0].text.contains("\u{200E}") && !rows[0].text.isEmpty)
        #expect(try draw(song).allSatisfy { !$0.text.contains("\u{200E}") })
    }

    @Test func settingsOutOfRangeAreBroughtBackAndOldLooksHaveLines() {
        var settings = PyDict([("lyricDisplay", "spinning"), ("focusX", 7), ("focusCount", 40), ("focusAlign", 3)])
        Look.normalise(&settings, defaults: PyDict([("focusX", 0.5), ("focusY", 0.74)]))
        #expect(settings["lyricDisplay"] == "lines" && settings["focusX"] == 0.95 && settings["focusY"] == 0.74 && settings["focusCount"] == 5 && settings["focusAlign"] == "center")
        let old = SongOpener.Project(settings: PyDict([("accent", "#123456")]), stems: [], direction: nil, inputs: [:], document: nil, checksum: nil, assets: [:])
        let opened = SongOpener.settings(.init(audio: "/none.wav", settings: PyDict(), project: old), PyDict([("lyricDisplay", "focus")]), defaults: PyDict([("lyricDisplay", "lines")]))
        #expect(opened["lyricDisplay"] == "lines" && opened["accent"] == "#123456")
    }

    @Test func lingeringTextNeverDelaysTheNext() throws {
        let words = [word("one", 1, 1.5), word("two", 2, 2.5), word("three", 9, 9.5)]
        let short = anchor(try draw(words, [("focusLinger", 0.2)])), long = anchor(try draw(words, [("focusLinger", 2)]))
        #expect(short.map { "\($0.start) \($0.end)" }.prefix(3) == ["0:00:01.00 0:00:01.50", "0:00:01.50 0:00:01.70", "0:00:02.00 0:00:02.50"])
        #expect(long[1].end == "0:00:02.00" && long[2].start == "0:00:02.00" && long[3].end == "0:00:04.50")
        #expect(short[0].text.contains("&H00D4FF&") && short[1].text.contains("&HFFFFFF&"))
    }

    /// Boxes somebody moved into each other: a very long word is never drawn over the text that follows it.
    @Test func upcomingTextWaitsWhileALongWordCoversIt() throws {
        let words = [word("NEVERTHELESS", 1, 2), word("so", 2, 2.5), word("it", 2.5, 3)]
        let close: [(String, PyValue)] = [("focusAlign", "left"), ("focusX", 0.1), ("focusWidth", 0.6), ("focusSize", 0.3), ("focusNextX", -0.3)]
        let apart = next(try draw(words)), together = next(try draw(words, close))
        #expect(apart.contains { $0.start == "0:00:01.00" })
        #expect(!together.contains { $0.start == "0:00:01.00" })
    }

    @Test func variedColoursChangeWithTheLine() {
        var colours = LyricSubtitles.Colours()
        #expect(LyricSubtitles.varied(colours, lines: [[0, 1], [2]], 3) == [nil, nil, nil])
        colours.choices = ["#FF0000", "#00FF00"]
        let found = LyricSubtitles.varied(colours, lines: [[0, 1], [2]], 3)
        #expect(found[0] != nil && found[0] == found[1] && found[2] != nil && found[1] != found[2])
    }

    @Test func effectsStayAndMovementBecomesLight() {
        func route(_ name: String, _ amount: Double) -> PyValue { .dict(PyDict([("signal", "voice"), ("parameter", .str(name)), ("combine", "add"), ("amount", .float(amount))])) }
        let routes = [route("glow", 0.55), route("opacity", -0.2), route("y", -0.008), route("scale", 0.5)]
        var recipe = PyDict([("layers", .list(["text", "image"].map { .dict(PyDict([("kind", .str($0)), ("routes", .list(routes))])) }))])
        FixedFocus.hold(&recipe)
        let layers = recipe["layers"]!.listValue!, held = layers[0]["routes"]!.listValue!
        #expect(layers[1]["routes"] == .list(routes) && Array(held[0..<2]) == Array(routes[0..<2]))
        #expect(held.map { $0["parameter"]!.string! } == ["glow", "opacity", "glow", "glow"])
        #expect(held[2]["amount"] == 0.7 && held[3]["amount"] == 1.4 && held[2]["signal"] == "voice")
    }
}
