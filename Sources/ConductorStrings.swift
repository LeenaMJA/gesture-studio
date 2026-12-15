import Foundation

/// A bowed three-part bed with continuous oscillators and stepwise chord inversions.
final class ConductorStrings {
    private struct Voice {
        var note = 0
        var phase = 0.0
        var shadowPhase = 0.0
        var vibratoPhase = 0.0
        var speed = 0.0
        var targetSpeed = 0.0

        mutating func tune(_ nextNote: Int, rate: Double) {
            note = nextNote
            targetSpeed = ConductorInstrumentTable.frequency(nextNote) / rate
            if speed == 0 { speed = targetSpeed }
        }

        mutating func sample(wave: [Float], sine: [Float], glide: Double,
                              vibratoSpeed: Double, detune: Double) -> Float {
            speed += (targetSpeed - speed) * glide
            let vibrato = Double(ConductorInstrumentTable.sample(sine, at: vibratoPhase)) * 0.005
            let main = ConductorInstrumentTable.sample(wave, at: phase)
            let shadow = ConductorInstrumentTable.sample(wave, at: shadowPhase)
            ConductorInstrumentTable.advance(&phase, by: speed * (1 + vibrato))
            ConductorInstrumentTable.advance(&shadowPhase, by: speed * (detune - vibrato * 0.62))
            ConductorInstrumentTable.advance(&vibratoPhase, by: vibratoSpeed)
            return 0.76 * main + 0.24 * shadow
        }
    }

    private let rate: Double
    private let wave: [Float]
    private let sine: [Float]
    private let swell: Float
    private let fade: Float
    private let glide: Double
    private var first = Voice(shadowPhase: 0.18, vibratoPhase: 0.19)
    private var second = Voice(phase: 0.23, shadowPhase: 0.56, vibratoPhase: 0.67)
    private var third = Voice(phase: 0.52, shadowPhase: 0.75, vibratoPhase: 0.42)
    private var chordRoot: Int?
    private var chordMinor = false
    private var envelope: Float = 0

    init(sampleRate: Double) {
        let rate = ConductorInstrumentTable.renderRate(sampleRate)
        self.rate = rate
        // Leave bandwidth for the highest inversion and its vibrato, even at 8 kHz.
        let harmonics = min(12, max(3, Int(rate * 0.43 / ConductorInstrumentTable.frequency(74))))
        let weights = [1.0, 0.53, 0.34, 0.24, 0.14, 0.10, 0.079, 0.064, 0.042, 0.031, 0.026, 0.019]
        wave = ConductorInstrumentTable.wave { phase in
            var value = 0.0
            for partial in 1...harmonics {
                let order = Double(partial)
                value += weights[partial - 1] * sin(order * phase + 0.013 * (order - 1) * order)
            }
            return value
        }
        sine = ConductorInstrumentTable.wave { sin($0) }
        swell = Float(-expm1(-1 / (0.097 * rate)))
        fade = Float(-expm1(-1 / (0.144 * rate)))
        glide = -expm1(-1 / (0.008 * rate))
    }

    func setChord(root: Int, minor: Bool) {
        let root = Self.pitchClass(root)
        guard chordRoot != root || chordMinor != minor else { return }
        let thirdClass = (root + (minor ? 3 : 4)) % 12
        let fifthClass = (root + 7) % 12
        var low = root + 48
        var mid = low + (minor ? 3 : 4)
        var high = low + 7
        var best = Int.max
        let alreadyVoiced = chordRoot != nil
        for a in 51...65 {
            let aClass = a % 12
            guard aClass == root || aClass == thirdClass || aClass == fifthClass else { continue }
            for b in (a + 2)...min(70, a + 9) {
                let bClass = b % 12
                guard bClass != aClass, bClass == root || bClass == thirdClass || bClass == fifthClass else { continue }
                let cClass = root + thirdClass + fifthClass - aClass - bClass
                let lowerBound = b + 2
                let upperBound = min(74, min(a + 14, b + 9))
                guard lowerBound <= upperBound else { continue }
                for c in lowerBound...upperBound where c % 12 == cClass {
                    let position = abs(a - 55) + abs(b - 61) + abs(c - 67)
                    let motion = alreadyVoiced
                        ? abs(first.note - a) + abs(second.note - b) + abs(third.note - c)
                        : 0
                    let cost = position + 3 * motion + (aClass == root ? 0 : 2)
                    if cost < best {
                        best = cost
                        low = a
                        mid = b
                        high = c
                    }
                }
            }
        }
        first.tune(low, rate: rate)
        second.tune(mid, rate: rate)
        third.tune(high, rate: rate)
        chordRoot = root
        chordMinor = minor
    }

    func nextSample(level: Float) -> Float {
        guard chordRoot != nil else { return 0 }
        let target = ConductorInstrumentTable.unit(level)
        envelope += (target - envelope) * (target > envelope ? swell : fade)
        if target == 0 && envelope < 0.0001 { envelope = 0 }
        guard envelope > 0 else { return 0 }
        let low = first.sample(wave: wave, sine: sine, glide: glide, vibratoSpeed: 4.81 / rate, detune: 1.0027)
        let mid = second.sample(wave: wave, sine: sine, glide: glide, vibratoSpeed: 5.21 / rate, detune: 0.9967)
        let high = third.sample(wave: wave, sine: sine, glide: glide, vibratoSpeed: 5.63 / rate, detune: 1.0042)
        return (0.39 * low + 0.34 * mid + 0.27 * high) * envelope * 0.13
    }

    func reset() {
        chordRoot = nil
        chordMinor = false
        envelope = 0
        first = Voice(shadowPhase: 0.18, vibratoPhase: 0.19)
        second = Voice(phase: 0.23, shadowPhase: 0.56, vibratoPhase: 0.67)
        third = Voice(phase: 0.52, shadowPhase: 0.75, vibratoPhase: 0.42)
    }

    private static func pitchClass(_ note: Int) -> Int { (note % 12 + 12) % 12 }
}

/// A short, rounded reed-like answer. Two oscillators let adjacent notes overlap cleanly.
final class ConductorReply {
    private struct Note {
        var phase = 0.0
        var speed = 0.0
        var envelope: Float = 0
        var target: Float = 0
        var hold = 0
        var releaseRequested = false
        var pendingSpeed = 0.0
        var pendingAccent: Float = 0

        mutating func trigger(speed: Double, accent: Float, hold: Int) {
            if envelope > 0.0003 {
                pendingSpeed = speed
                pendingAccent = accent
                releaseRequested = true
                target = 0
            } else {
                self = Note(speed: speed, target: accent, hold: hold)
            }
        }

        mutating func release() {
            pendingSpeed = 0
            pendingAccent = 0
            target = 0
            releaseRequested = true
        }

        mutating func sample(wave: [Float], attack: Float, decay: Float, release: Float,
                              shortRelease: Float, nextHold: Int) -> Float {
            let step = releaseRequested ? (pendingAccent > 0 ? shortRelease : release) : attack
            envelope += (target - envelope) * step
            if hold > 0 { hold -= 1 } else { target *= decay }
            if envelope < 0.0003 && target < 0.0003 {
                if pendingAccent > 0 {
                    self = Note(speed: pendingSpeed, target: pendingAccent, hold: nextHold)
                } else {
                    self = Note()
                }
                return 0
            }
            let value = ConductorInstrumentTable.sample(wave, at: phase) * envelope
            ConductorInstrumentTable.advance(&phase, by: speed)
            return value
        }
    }

    private let rate: Double
    private let wave: [Float]
    private let attack: Float
    private let decay: Float
    private let releaseStep: Float
    private let shortRelease: Float
    private let hold: Int
    private var first = Note()
    private var second = Note()

    init(sampleRate: Double) {
        let rate = ConductorInstrumentTable.renderRate(sampleRate)
        self.rate = rate
        // The reply can reach E6. Keep the lowest supported rate free of aliased upper partials.
        let harmonics = min(6, max(1, Int(rate * 0.43 / ConductorInstrumentTable.frequency(88))))
        let weights = [1.0, 0.23, 0.31, 0.075, 0.14, 0.037]
        wave = ConductorInstrumentTable.wave { phase in
            var value = 0.0
            for partial in 1...harmonics {
                value += weights[partial - 1] * sin(Double(partial) * phase)
            }
            return value
        }
        attack = Float(-expm1(-1 / (0.011 * rate)))
        decay = Float(exp(-1 / (0.128 * rate)))
        releaseStep = Float(-expm1(-1 / (0.021 * rate)))
        shortRelease = Float(-expm1(-1 / (0.004 * rate)))
        hold = Int(rate * 0.034)
    }

    func trigger(note: Int, accent: Float) {
        let accent = ConductorInstrumentTable.unit(accent)
        guard accent > 0 else { return }
        let speed = ConductorInstrumentTable.frequency(min(88, max(40, note))) / rate
        if first.envelope + first.target <= second.envelope + second.target {
            first.trigger(speed: speed, accent: accent, hold: hold)
        } else {
            second.trigger(speed: speed, accent: accent, hold: hold)
        }
    }

    func release() {
        first.release()
        second.release()
    }

    func nextSample() -> Float {
        let a = first.sample(wave: wave, attack: attack, decay: decay, release: releaseStep,
                             shortRelease: shortRelease, nextHold: hold)
        let b = second.sample(wave: wave, attack: attack, decay: decay, release: releaseStep,
                              shortRelease: shortRelease, nextHold: hold)
        return (a + b) * 0.07
    }

    func reset() {
        first = Note()
        second = Note()
    }
}

private enum ConductorInstrumentTable {
    private static let length = 1024

    static func renderRate(_ rate: Double) -> Double {
        rate.isFinite && (8_000...384_000).contains(rate) ? rate : 48_000
    }

    static func frequency(_ midi: Int) -> Double {
        440 * exp2((Double(midi) - 69) / 12)
    }

    static func unit(_ value: Float) -> Float { value.isFinite ? min(1, max(0, value)) : 0 }

    static func wave(_ shape: (Double) -> Double) -> [Float] {
        var samples = (0...length).map { Float(shape(2 * .pi * Double($0) / Double(length))) }
        var peak: Float = 0
        for sample in samples { peak = max(peak, abs(sample)) }
        if peak > 0 {
            for index in samples.indices { samples[index] /= peak }
        }
        samples[length] = samples[0]
        return samples
    }

    static func sample(_ table: [Float], at phase: Double) -> Float {
        let position = phase * Double(length)
        let index = Int(position)
        return table[index] + Float(position - Double(index)) * (table[index + 1] - table[index])
    }

    static func advance(_ phase: inout Double, by step: Double) {
        phase += step
        if phase >= 1 { phase -= 1 }
    }
}
