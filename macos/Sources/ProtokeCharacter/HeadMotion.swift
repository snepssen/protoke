import Foundation
import ProtokeNumerics

/// `face_expression.HeadMotion`: where the invisible head points.
struct HeadMotion {
    let tempo, beatPhase, amount, beat, phase: Double

    init(tempo: Double, beatPhase: Double, amount: Double, confidence: Double, seed: Int) {
        self.tempo = pyMax(40, pyMin(tempo, 240))
        self.beatPhase = beatPhase
        self.amount = pyMax(0, amount)
        beat = pyMax(0, pyMin(1, (confidence - 0.6) / (2.0 - 0.6)))
        phase = Double(seed % 1000) / 1000 * (2 * Double.pi)
    }

    /// Sideways and downwards as fractions of the face, and the tilt in degrees.
    func at(_ time: Double) -> [Double] {
        if amount <= 0 { return [0, 0, 0] }
        let tau = 2 * Double.pi, beats = (time - beatPhase) * tempo / 60
        let nod = power((cos(tau * beats) + 1) / 2, 2)
        let breath = sin(tau * time / 4.7) * 0.34
        let bob = (nod - 0.4) * beat + breath * (1 - beat)
        let sway = sin(tau * beats / 8 + phase), tilt = sin(tau * beats / 6 + phase * 0.7), drift = sin(tau * time / 17.3 + phase)
        let freedom = amount * 1.0
        return [0.011 * freedom * (sway * 0.7 + drift * 0.3), 0.022 * freedom * bob, 1.2 * freedom * (tilt * 0.75 + drift * 0.25)]
    }
}
