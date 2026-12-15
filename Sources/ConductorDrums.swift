import Foundation

/// A small drum kit that runs only when the arrangement supplies sixteenth-note triggers.
/// Sample synthesis and storage are completed before the render starts.
final class ConductorDrums {
    private struct Voice {
        var position = 0
        var gain: Float = 0
        private var oldPosition = 0
        private var oldGain: Float = 0
        private var tailRemaining = 0

        mutating func trigger(gain: Float, fadeFrames: Int) {
            if self.gain != 0 {
                oldPosition = position
                oldGain = self.gain
                tailRemaining = fadeFrames
            }
            position = 0
            self.gain = gain
        }

        mutating func next(from waveform: [Float], fadeFrames: Int) -> Float {
            var output: Float = 0
            if gain != 0 {
                if position < waveform.count {
                    output = waveform[position] * gain
                    position += 1
                } else {
                    gain = 0
                }
            }
            if tailRemaining > 0 {
                if oldPosition < waveform.count {
                    output += waveform[oldPosition] * oldGain * Float(tailRemaining) / Float(fadeFrames)
                    oldPosition += 1
                    tailRemaining -= 1
                } else {
                    tailRemaining = 0
                }
            }
            return output
        }
    }

    private struct Noise {
        private var state: UInt32

        init(_ seed: UInt32) {
            state = seed
        }

        mutating func next() -> Double {
            state = 1_664_525 &* state &+ 1_013_904_223
            return Double(state >> 8) / 8_388_608 - 1
        }
    }

    private struct Kit {
        let kick: [Float]
        let snare: [Float]
        let closedHat: [Float]
        let openHat: [Float]

        init(rate: Double) {
            kick = ConductorDrums.makeKick(rate: rate)
            snare = ConductorDrums.makeSnare(rate: rate)
            closedHat = ConductorDrums.makeHat(rate: rate, tail: 0.036)
            openHat = ConductorDrums.makeHat(rate: rate, tail: 0.089)
        }
    }

    // Lazy, read-only kits cover the bundled demo and the usual hardware rate.
    // An uncommon device rate gets its own kit without growing a process-wide cache.
    private static let kit44100 = Kit(rate: 44_100)
    private static let kit48000 = Kit(rate: 48_000)
    private let fadeFrames: Int
    private let kit: Kit
    private var kick = Voice()
    private var snare = Voice()
    private var closedHat = Voice()
    private var openHat = Voice()

    init(sampleRate: Double) {
        let rate = sampleRate.isFinite && (8_000...384_000).contains(sampleRate) ? sampleRate : 48_000
        fadeFrames = max(1, Int((0.004 * rate).rounded()))
        switch rate {
        case 44_100: kit = Self.kit44100
        case 48_000: kit = Self.kit48000
        default: kit = Kit(rate: rate)
        }
    }

    func trigger(step: Int, bar: Int, density: Float) {
        guard (0..<16).contains(step) else { return }
        let density = density.isFinite ? min(1, max(0, density)) : 0
        let lift = 0.78 + 0.22 * density
        let fill = bar % 4 == 3 && density > 0.75

        // The groove leaves beats two and four clear for the snare.
        switch step {
        case 0:
            kick.trigger(gain: 0.087 * lift, fadeFrames: fadeFrames)
        case 8:
            kick.trigger(gain: 0.071 * lift, fadeFrames: fadeFrames)
        case 6 where density > 0.38:
            kick.trigger(gain: 0.043 * lift, fadeFrames: fadeFrames)
        case 11 where density > 0.63 && !bar.isMultiple(of: 2):
            kick.trigger(gain: 0.036 * lift, fadeFrames: fadeFrames)
        default:
            break
        }

        if step == 4 || step == 12 {
            snare.trigger(gain: (step == 12 ? 0.079 : 0.072) * lift, fadeFrames: fadeFrames)
        } else if (step == 7 && density > 0.70) || (step == 15 && fill) {
            snare.trigger(gain: 0.021 * lift, fadeFrames: fadeFrames)
        }

        if step == 14 && density > 0.56 && !fill {
            openHat.trigger(gain: 0.031 * lift, fadeFrames: fadeFrames)
        } else if step.isMultiple(of: 4) || (step.isMultiple(of: 2) && density > 0.20) {
            let hatAccent: Float = step.isMultiple(of: 4) ? 0.75 : 1
            closedHat.trigger(gain: 0.031 * lift * hatAccent, fadeFrames: fadeFrames)
        } else if density > 0.80 && (step == 3 || step == 11 || (step == 13 && fill)) {
            closedHat.trigger(gain: 0.014 * lift, fadeFrames: fadeFrames)
        }
    }

    func nextSample() -> Float {
        let sample = kick.next(from: kit.kick, fadeFrames: fadeFrames)
            + snare.next(from: kit.snare, fadeFrames: fadeFrames)
            + closedHat.next(from: kit.closedHat, fadeFrames: fadeFrames)
            + openHat.next(from: kit.openHat, fadeFrames: fadeFrames)
        let magnitude = abs(sample)
        guard magnitude > 0.14 else { return sample }
        let excess = magnitude - 0.14
        let bounded = 0.14 + 0.03 * excess / (excess + 0.03)
        return sample < 0 ? -bounded : bounded
    }

    func reset() {
        kick = Voice()
        snare = Voice()
        closedHat = Voice()
        openHat = Voice()
    }

    private static func makeKick(rate: Double) -> [Float] {
        let duration = 0.28
        let count = Int(rate * duration)
        var result = [Float](repeating: 0, count: count)
        var phase = 0.0
        var noise = Noise(0x24a9)
        var lowNoise = 0.0
        let filter = lowpass(1_200, rate: rate)
        for frame in result.indices {
            let time = Double(frame) / rate
            let tone = 47 + 109 * exp(-time / 0.017)
            phase += tone * 2 * .pi / rate
            lowNoise += filter * (noise.next() - lowNoise)
            let body = (0.86 * sin(phase) + 0.08 * sin(2 * phase)) * exp(-time / 0.080)
            let beater = 0.16 * lowNoise * exp(-time / 0.008)
            result[frame] = Float((body + beater) * taper(time, duration: duration, attack: 0.0018))
        }
        return result
    }

    private static func makeSnare(rate: Double) -> [Float] {
        let duration = 0.27
        let count = Int(rate * duration)
        var result = [Float](repeating: 0, count: count)
        var noise = Noise(0x6fac)
        var low = 0.0
        var high = 0.0
        let highpassStep = lowpass(800, rate: rate)
        let lowpassStep = lowpass(6_300, rate: rate)
        for frame in result.indices {
            let time = Double(frame) / rate
            let raw = noise.next()
            low += highpassStep * (raw - low)
            high += lowpassStep * (raw - low - high)
            let wires = 0.94 * high * exp(-time / 0.069)
            let shell = (0.27 * sin(2 * .pi * 179 * time) + 0.14 * sin(2 * .pi * 241 * time))
                * exp(-time / 0.034)
            result[frame] = Float((wires + shell) * taper(time, duration: duration, attack: 0.0019))
        }
        return result
    }

    private static func makeHat(rate: Double, tail: Double) -> [Float] {
        let duration = 3.5 * tail
        let count = Int(rate * duration)
        var result = [Float](repeating: 0, count: count)
        var noise = Noise(tail > 0.05 ? 0x7704 : 0x5571)
        var low = 0.0
        var high = 0.0
        let highpassStep = lowpass(min(4_500, 0.24 * rate), rate: rate)
        let lowpassStep = lowpass(12_500, rate: rate)
        let shimmer1 = min(6_973, 0.40 * rate)
        let shimmer2 = min(5_695, 0.31 * rate)
        for frame in result.indices {
            let time = Double(frame) / rate
            let raw = noise.next()
            low += highpassStep * (raw - low)
            high += lowpassStep * (raw - low - high)
            let metal = 0.075 * (sin(2 * .pi * shimmer1 * time) + sin(2 * .pi * shimmer2 * time))
            result[frame] = Float((high + metal) * exp(-time / tail) * taper(time, duration: duration, attack: 0.002))
        }
        return result
    }

    private static func lowpass(_ frequency: Double, rate: Double) -> Double {
        1 - exp(-2 * .pi * min(frequency, 0.45 * rate) / rate)
    }

    private static func taper(_ time: Double, duration: Double, attack: Double) -> Double {
        min(1, time / attack) * min(1, max(0, (duration - time) * 180))
    }
}
