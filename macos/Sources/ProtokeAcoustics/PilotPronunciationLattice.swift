import Foundation

struct PilotPronunciationLattice {
    private let espeak: URL
    private let reductions: [String:[[String]]]
    private var pronunciations = [String:[String]]()

    init(espeak: URL, reductions: [String:[[String]]]) {
        self.espeak = espeak
        self.reductions = reductions
    }

    private static func token(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of:"’",with:"'")
            .filter { $0.isLetter || $0.isNumber || $0 == "'" }
            .trimmingCharacters(in:CharacterSet(charactersIn:"'"))
    }

    private mutating func phones(_ text: String) throws -> [String] {
        let word = Self.token(text)
        if let known = pronunciations[word] { return known }
        guard !word.isEmpty, word.count <= 80 else { return [] }
        let process = Process(), pipe = Pipe()
        process.executableURL = espeak
        process.arguments = ["-q","--ipa=1","-v","en-us","--",word]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw NativeAcousticPilot.Failure.pronunciation }
        try Task.checkCancellation()
        let symbols = String(decoding:data,as:UTF8.self).replacingOccurrences(of:"ˈ",with:"")
            .replacingOccurrences(of:"ˌ",with:"").split { $0 == "_" || $0.isWhitespace }.map(String.init)
        pronunciations[word] = symbols
        return symbols
    }

    private static func family(_ phone: String) -> PilotAcousticFamily {
        if phone.contains(where:{ "aeiouɑɐɒæɛɜɚɝəɪʊɔʌɨʉɘɵɯɤʏøœɞɶ".contains($0) }) { return .vowel }
        if ["m","n","ŋ","ɲ"].contains(phone.trimmingCharacters(in:CharacterSet(charactersIn:"ː"))) { return .nasal }
        if phone.contains(where:{ "szʃʒfvhθðxɦç".contains($0) }) { return .noise }
        if phone.contains(where:{ "ptkbdɡgɾʔ".contains($0) }) { return .closure }
        return .unknown
    }

    private static func grouped(_ phones: [String]) -> [PilotPhoneGroup] {
        var groups = [PilotPhoneGroup]()
        for phone in phones {
            let kind = family(phone)
            if let last = groups.last, kind == last.family && kind != .unknown {
                groups[groups.count-1] = PilotPhoneGroup(family:kind,phones:last.phones+[phone])
            } else {
                groups.append(PilotPhoneGroup(family:kind,phones:[phone]))
            }
        }
        return groups
    }

    mutating func routes(_ word: PilotWord) throws -> [PilotPronunciation] {
        var result = [PilotPronunciation]()
        func add(_ text: String, _ sequence: [String], _ kind: String, _ penalty: Double) {
            if sequence.isEmpty || sequence.count > 80 { return }
            let groups = Self.grouped(sequence)
            if !result.contains(where:{ $0.kind == kind && $0.groups == groups }) {
                result.append(PilotPronunciation(text:text,kind:kind,groups:groups,penalty:penalty))
            }
        }
        guard word.language == "en-US" else { return [] }
        let recognised = word.recognised ?? word.text
        for (label,value) in [("recognised",recognised as String?),("supplied",word.supplied)] {
            guard let text = value, label != "supplied" || Self.token(text) != Self.token(recognised) else { continue }
            let sequence = try phones(text)
            add(text,sequence,label,label == "recognised" ? 0 : 0.16)
            for variant in reductions[Self.token(text)] ?? [] {
                add(text,variant[1].split(separator:"_").map(String.init),"reduction:"+variant[0],0.18)
            }
            if sequence.count > 2, let last = sequence.last, ["t","d","h"].contains(last) {
                add(text,Array(sequence.dropLast()),"reduced-final",0.24)
            }
            if label == "recognised", !sequence.isEmpty, sequence.count <= 11 {
                let nucleus = sequence.firstIndex { Self.family($0) == .vowel }.map { $0+1 } ?? 1
                add(text,sequence.prefix(nucleus)+sequence,"stutter",0.42)
                add(text,sequence+sequence,"repeat",0.60)
                if nucleus < sequence.count { add(text,Array(sequence.prefix(nucleus)),"fragment",0.40) }
            }
        }
        result.append(PilotPronunciation(text:recognised,kind:"omission",groups:[],penalty:0.60))
        return result
    }
}
