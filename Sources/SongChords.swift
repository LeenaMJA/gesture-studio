import Accelerate
import Foundation

struct SongChord: Equatable {
    enum Quality: String, CaseIterable {
        case major, minor, diminished, augmented, sus2, sus4

        var intervals: [Int] {
            switch self {
            case .major: return [0, 4, 7]
            case .minor: return [0, 3, 7]
            case .diminished: return [0, 3, 6]
            case .augmented: return [0, 4, 8]
            case .sus2: return [0, 2, 7]
            case .sus4: return [0, 5, 7]
            }
        }

        fileprivate var suffix: String {
            switch self {
            case .major: return ""
            case .minor: return "m"
            case .diminished: return "dim"
            case .augmented: return "aug"
            case .sus2: return "sus2"
            case .sus4: return "sus4"
            }
        }
    }

    private static let noteNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    let root: Int
    let quality: Quality

    var pitchClasses: [Int] { quality.intervals.map { Self.pitchClass(root + $0) } }
    var name: String { Self.noteNames[Self.pitchClass(root)] + quality.suffix }

    fileprivate static func pitchClass(_ note: Int) -> Int {
        let remainder = note % 12
        return remainder < 0 ? remainder + 12 : remainder
    }
}

struct SongChordFrame {
    let time: Double
    let chord: SongChord?
}

enum SongChordAnalyzer {
    static func analyze(
        samples: [Float], sampleRate: Double, cancelled: () -> Bool
    ) throws -> [SongChordFrame] {
        guard !cancelled() else { throw CancellationError() }
        guard !samples.isEmpty, sampleRate.isFinite, (4_000...384_000).contains(sampleRate) else {
            return [SongChordFrame(time: 0, chord: nil)]
        }
        let logLength = Int(ceil(log2(sampleRate * 0.35)))
        guard let spectrum = ChordSpectrum(sampleRate: sampleRate, logLength: logLength) else {
            throw AnalysisError.spectrumUnavailable
        }

        let hop = max(1, Int((sampleRate * 0.10).rounded()))
        let frameCount = 1 + (samples.count - 1) / hop
        let templates = (0..<12).flatMap { root in
            SongChord.Quality.allCases.map { quality in Template(chord: SongChord(root: root, quality: quality)) }
        }
        let unknown = templates.count
        let stateCount = unknown + 1
        var previous = [Float](repeating: 0, count: stateCount)
        var next = previous
        var origins = [UInt8](repeating: 0, count: stateCount * frameCount)

        for frameIndex in 0..<frameCount {
            guard !cancelled() else { throw CancellationError() }
            let chroma = spectrum.chroma(samples: samples, center: frameIndex * hop)
            let bestChord = templates.indices.max { previous[$0] < previous[$1] }!
            let originOffset = frameIndex * stateCount

            for index in templates.indices {
                var path = previous[index]
                var origin = index
                if previous[bestChord] - 0.49 > path {
                    path = previous[bestChord] - 0.49
                    origin = bestChord
                }
                if previous[unknown] - 0.28 > path {
                    path = previous[unknown] - 0.28
                    origin = unknown
                }
                next[index] = path + chordScore(templates[index], chroma)
                origins[originOffset + index] = UInt8(origin)
            }
            let enterUnknown = previous[bestChord] - 0.28
            if enterUnknown > previous[unknown] {
                next[unknown] = enterUnknown + 0.76
                origins[originOffset + unknown] = UInt8(bestChord)
            } else {
                next[unknown] = previous[unknown] + 0.76
                origins[originOffset + unknown] = UInt8(unknown)
            }
            swap(&previous, &next)
        }

        var index = previous.indices.max { previous[$0] < previous[$1] }!
        var states = [Int](repeating: unknown, count: frameCount)
        for frameIndex in (0..<frameCount).reversed() {
            states[frameIndex] = index
            index = Int(origins[frameIndex * stateCount + index])
        }
        var timeline: [SongChordFrame] = []
        for frameIndex in states.indices where frameIndex == 0 || states[frameIndex] != states[frameIndex - 1] {
            let time = max(0, (Double(frameIndex * hop) - Double(hop) * 0.5) / sampleRate)
            let chord = states[frameIndex] == unknown ? nil : templates[states[frameIndex]].chord
            timeline.append(SongChordFrame(time: time, chord: chord))
        }
        return timeline
    }

    private enum AnalysisError: LocalizedError {
        case spectrumUnavailable

        var errorDescription: String? { "The song’s chord analysis could not start." }
    }

    private struct Template {
        let chord: SongChord
        let root: Int
        let color: Int
        let fifth: Int
        let prior: Float

        init(chord: SongChord) {
            self.chord = chord
            let pitches = chord.pitchClasses
            root = pitches[0]
            color = pitches[1]
            fifth = pitches[2]
            prior = chord.quality == .major || chord.quality == .minor ? 0 : -0.065
        }
    }

    private static func chordScore(_ template: Template, _ frame: ChordChroma) -> Float {
        let root = frame.pitch[template.root]
        let color = frame.pitch[template.color]
        let fifth = frame.pitch[template.fifth]
        let coverage = root + color + fifth
        let weakest = min(root, color, fifth)
        let bass = frame.bass[template.root] * 0.18
            + (frame.bass[template.color] + frame.bass[template.fifth]) * 0.035
        let missing = max(0, 0.055 - weakest) * 8
        return coverage * 1.10 + weakest * 0.82 + bass - missing + template.prior
    }
}

private struct ChordChroma {
    var pitch = [Float](repeating: 0, count: 12)
    var bass = [Float](repeating: 0, count: 12)
}

private final class ChordSpectrum {
    private let setup: FFTSetup
    private let exponent: vDSP_Length
    private let size: Int
    private let centerRadius: Int
    private let hertzPerBin: Double
    private let window: [Float]
    private var real: [Float]
    private var imaginary: [Float]
    private var power: [Float]
    private var peaks: [Peak] = []

    private struct Peak {
        let hertz: Double
        let note: Double
        let magnitude: Float
    }

    init?(sampleRate: Double, logLength: Int) {
        exponent = vDSP_Length(logLength)
        guard let setup = vDSP_create_fftsetup(exponent, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        size = 1 << logLength
        centerRadius = max(1, Int(sampleRate * 0.028))
        hertzPerBin = sampleRate / Double(size)
        var taper = [Float](repeating: 0, count: size)
        vDSP_hann_window(&taper, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        window = taper
        real = [Float](repeating: 0, count: size / 2)
        imaginary = real
        power = real
        peaks.reserveCapacity(256)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    func chroma(samples: [Float], center: Int) -> ChordChroma {
        var result = ChordChroma()
        // A short energy gate limits how far the centered FFT looks across a silent gap.
        let gateStart = max(0, center - centerRadius)
        let gateEnd = min(samples.count, center + centerRadius)
        var gateEnergy: Float = 0
        for index in gateStart..<gateEnd {
            let value = samples[index]
            if value.isFinite { gateEnergy += value * value }
        }
        guard gateEnergy / Float(gateEnd - gateStart) > 0.000_000_18 else { return result }

        let start = center - size / 2
        var energy: Float = 0
        for pair in real.indices {
            let even = start + pair * 2
            let odd = even + 1
            let a: Float = samples.indices.contains(even) ? samples[even] : 0
            let b: Float = samples.indices.contains(odd) ? samples[odd] : 0
            let evenValue = (a.isFinite ? a : 0) * window[pair * 2]
            let oddValue = (b.isFinite ? b : 0) * window[pair * 2 + 1]
            real[pair] = evenValue
            imaginary[pair] = oddValue
            energy += evenValue * evenValue + oddValue * oddValue
        }
        guard energy / Float(size) > 0.000_000_09 else { return result }

        let transformSize = vDSP_Length(size / 2)
        real.withUnsafeMutableBufferPointer { rp in
            imaginary.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, exponent, FFTDirection(kFFTDirection_Forward))
                vDSP_zvmags(&split, 1, &power, 1, transformSize)
            }
        }
        getSpectralPeaks()
        guard let largest = peaks.map(\.magnitude).max(), largest > 0 else { return result }
        let cutoff = largest * 0.037
        let prominent = peaks.filter { $0.magnitude >= cutoff }
        guard !isSinglePitch(prominent, strongest: largest) else { return result }

        var tuningX = 0.0
        var tuningY = 0.0
        var tuningWeight = 0.0
        for peak in prominent where (160...1_600).contains(peak.hertz) && peak.magnitude > largest * 0.08 {
            let phase = (peak.note - peak.note.rounded()) * 2 * Double.pi
            let weight = Double(peak.magnitude)
            tuningX += cos(phase) * weight
            tuningY += sin(phase) * weight
            tuningWeight += weight
        }
        let tuningIsStable = hypot(tuningX, tuningY) > tuningWeight * 0.53
        let offset = tuningIsStable ? atan2(tuningY, tuningX) / (2 * Double.pi) : 0
        for peak in prominent {
            let adjusted = peak.note - offset
            let note = adjusted.rounded()
            let confidence = Float(max(0, 1 - pow(abs(adjusted - note) / 0.54, 2)))
            let pitchClass = SongChord.pitchClass(Int(note))
            let weight = pow(peak.magnitude / largest, 0.74) * confidence
            let trebleAttenuation = Float(min(1, pow(470 / peak.hertz, 0.65)))
            result.pitch[pitchClass] += weight * trebleAttenuation
            if peak.hertz < 250 {
                let bassWeight = Float(min(1, pow(79 / peak.hertz, 1.55)))
                result.bass[pitchClass] += weight * bassWeight
            }
        }
        normalize(&result.pitch)
        normalize(&result.bass)
        return result
    }

    private func isSinglePitch(_ peaks: [Peak], strongest: Float) -> Bool {
        // A bright instrument can supply the apparent root, third, and fifth through its
        // overtones. Require independent spectral energy before testing chord templates.
        let independentEnergy = peaks.reduce(Float(0)) { $0 + $1.magnitude } * 0.045
        for fundamental in peaks where fundamental.magnitude >= strongest * 0.22 {
            var outside: Float = 0
            for peak in peaks {
                let partial = max(1, (peak.hertz / fundamental.hertz).rounded())
                let expected = fundamental.hertz * partial
                let tolerance = max(hertzPerBin * 0.8, expected * 0.011)
                if abs(peak.hertz - expected) > tolerance { outside += peak.magnitude }
                if outside >= independentEnergy { break }
            }
            if outside < independentEnergy { return true }
        }
        return false
    }

    private func getSpectralPeaks() {
        peaks.removeAll(keepingCapacity: true)
        let first = max(2, Int(ceil(40 / hertzPerBin)))
        let last = min(power.count - 2, Int(4_000 / hertzPerBin))
        guard first <= last else { return }
        for bin in first...last {
            let measured = power[bin]
            guard measured > 0, measured > power[bin - 1], measured >= power[bin + 1] else { continue }
            // Log-parabolic interpolation reduces nearest-note errors between FFT bins.
            let left = log(max(Float.leastNormalMagnitude, power[bin - 1]))
            let mid = log(measured)
            let right = log(max(Float.leastNormalMagnitude, power[bin + 1]))
            let curvature = left - 2 * mid + right
            let shift = curvature < 0 ? 0.5 * (left - right) / curvature : 0
            let hertz = (Double(bin) + Double(shift)) * hertzPerBin
            let note = 69 + 12 * log2(hertz / 440)
            peaks.append(Peak(hertz: hertz, note: note, magnitude: exp((mid - 0.25 * (left - right) * shift) / 2)))
        }
    }

    private func normalize(_ vector: inout [Float]) {
        let sum = vector.reduce(0, +)
        guard sum > 0 else { return }
        for index in vector.indices { vector[index] /= sum }
    }
}
