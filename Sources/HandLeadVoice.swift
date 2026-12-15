import Foundation

/// A monophonic instrument with sample-smoothed note and gate changes.
final class HandLeadVoice {
    private static let tableSize = 1024
    private static let fundamental = wave { sin($0) }
    private static let lead = wave { angle in
        (sin(angle) + 0.18 * sin(2 * angle) - 0.065 * sin(3 * angle) + 0.025 * sin(4 * angle)) / 1.14
    }

    private let fundamental: [Float]
    private let lead: [Float]
    private let pitchSteps: [Double]
    private let glideFrames: Int
    private let attack: Float
    private let release: Float
    private var note: Int?
    private var playing = false
    private var phase = 0.0
    private var phaseStep = 0.0
    private var targetStep = 0.0
    private var glideStep = 0.0
    private var remainingGlide = 0
    private var envelope: Float = 0

    init(sampleRate: Double) {
        fundamental = Self.fundamental
        lead = Self.lead
        pitchSteps = (0...127).map { 440 * exp2(Double($0 - 69) / 12) / sampleRate }
        glideFrames = max(1, Int((sampleRate * 0.008).rounded()))
        attack = Float(1 / (sampleRate * 0.010))
        release = Float(1 / (sampleRate * 0.042))
    }

    func setNote(_ note: Int?) {
        guard note != self.note else { return }
        self.note = note
        guard let note, pitchSteps.indices.contains(note), pitchSteps[note] < 0.5 else {
            playing = false
            return
        }

        playing = true
        targetStep = pitchSteps[note]
        if envelope == 0 {
            phase = 0
            phaseStep = targetStep
            remainingGlide = 0
        } else {
            glideStep = (targetStep - phaseStep) / Double(glideFrames)
            remainingGlide = glideFrames
        }
    }

    func nextSample() -> Float {
        envelope = playing ? min(1, envelope + attack) : max(0, envelope - release)
        guard envelope > 0 else { return 0 }

        if remainingGlide > 0 {
            phaseStep += glideStep
            remainingGlide -= 1
            if remainingGlide == 0 { phaseStep = targetStep }
        }
        let signal: Float
        // Roll off the extra harmonics before the fourth harmonic reaches Nyquist.
        if phaseStep >= 0.12 {
            signal = sample(fundamental)
        } else if phaseStep > 0.10 {
            let pure = sample(fundamental)
            let color = Float((0.12 - phaseStep) / 0.02)
            signal = pure + color * (sample(lead) - pure)
        } else {
            signal = sample(lead)
        }
        phase += phaseStep
        if phase >= 1 { phase -= 1 }
        let gain = envelope * envelope * (3 - 2 * envelope)
        return 0.24 * signal * gain
    }

    private func sample(_ wave: [Float]) -> Float {
        let position = phase * Double(Self.tableSize)
        let index = Int(position)
        let blend = Float(position - Double(index))
        return wave[index] + blend * (wave[index + 1] - wave[index])
    }

    private static func wave(_ makeSample: (Double) -> Double) -> [Float] {
        (0...tableSize).map { Float(makeSample(2 * .pi * Double($0) / Double(tableSize))) }
    }
}
