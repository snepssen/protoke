import ProtokePhonetics

public enum RepetitionAudio {
    public static func prepare(_ input: AcousticInput) throws -> PerformanceWaveform {
        let rate = 8000
        let audio = try AnalysisAudio.prepare(input, rate: rate)
        let samples = audio.window(start: 0, count: Int(audio.sampleCount), normalize: false)
        return PerformanceWaveform(samples: samples, sampleRate: rate)
    }
}
