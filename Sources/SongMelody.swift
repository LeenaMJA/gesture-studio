import Accelerate
import Foundation

struct SongMelodyFrame {
    let time: Double
    let midi: Double?
    let confidence: Float
    let level: Float
}

enum SongMelodyTracker {
    static func analyze(
        samples: [Float],
        sampleRate: Double,
        isolated: Bool,
        cancelled: () -> Bool
    ) throws -> [SongMelodyFrame] {
        guard !samples.isEmpty, sampleRate.isFinite, (8_000...96_000).contains(sampleRate) else { return [] }
        if cancelled() { throw CancellationError() }
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
        let minimumLevel = min(0.0035, max(0.000_02, peak * 0.007))
        let analyzer = try PitchAnalysis(sampleRate: sampleRate, isolated: isolated)
        let hop = max(1, Int((sampleRate * 0.020).rounded()))
        var rows: [PitchRow] = []
        rows.reserveCapacity((samples.count + hop - 1) / hop)
        for center in stride(from: 0, to: samples.count, by: hop) {
            if cancelled() { throw CancellationError() }
            let level = analyzer.load(samples: samples, center: center)
            let estimates = level >= minimumLevel ? analyzer.candidates() : []
            let row = PitchRow.follow(estimates, level: level, previous: rows.last, isolated: isolated)
            rows.append(row)
        }
        if cancelled() { throw CancellationError() }
        var result = Array(
            repeating: SongMelodyFrame(time: 0, midi: nil, confidence: 0, level: 0),
            count: rows.count
        )
        let finalScores = rows.last?.scores ?? []
        var index = finalScores.indices.max { finalScores[$0] < finalScores[$1] } ?? 0
        for frame in rows.indices.reversed() {
            let row = rows[frame]
            let chosen = row.candidates[index]
            result[frame] = SongMelodyFrame(
                time: Double(frame * hop) / sampleRate,
                midi: chosen?.midi,
                confidence: chosen?.confidence ?? 0,
                level: row.level
            )
            index = row.links[index]
        }
        return result
    }
}

private struct PitchEstimate {
    let midi: Double
    let strength: Float
    let confidence: Float
}

private struct PitchRow {
    let candidates: [PitchEstimate?]
    let scores: [Float]
    let links: [Int]
    let level: Float

    static func follow(
        _ estimates: [PitchEstimate], level: Float, previous: PitchRow?, isolated: Bool
    ) -> PitchRow {
        let candidates: [PitchEstimate?] = [nil] + estimates.map(Optional.some)
        var scores: [Float] = []
        var links: [Int] = []
        for candidate in candidates {
            let emission = candidate?.strength ?? (isolated ? 0.32 : 0.34)
            guard let previous else {
                scores.append(emission)
                links.append(0)
                continue
            }
            var score = -Float.infinity
            var link = 0
            for index in previous.candidates.indices {
                let value = previous.scores[index] - transition(from: previous.candidates[index], to: candidate)
                if value > score {
                    score = value
                    link = index
                }
            }
            scores.append(score + emission)
            links.append(link)
        }
        let maximum = scores.max() ?? 0
        return PitchRow(candidates: candidates, scores: scores.map { $0 - maximum }, links: links, level: level)
    }

    private static func transition(from: PitchEstimate?, to: PitchEstimate?) -> Float {
        switch (from, to) {
        case (nil, nil):
            return 0
        case (nil, _), (_, nil):
            return 0.18
        case let (old?, new?):
            let interval = Float(abs(old.midi - new.midi))
            return min(0.39, max(0, interval - 0.45) * 0.040)
        }
    }
}

private final class PitchAnalysis {
    private let sampleRate: Double
    private let isolated: Bool
    private let length: Int
    private let size: Int
    private let logSize: vDSP_Length
    private let setup: FFTSetup
    private let lowLag: Int
    private let highLag: Int
    private let region: Range<Int>
    private let window: [Float]
    private let preEmphasis: [Float]
    private let bins: [PitchCandidate]
    private var real: [Float]
    private var imag: [Float]
    private var energy: [Double]
    private var cumulativeDifference: [Double]
    private var amplitude: [Float]
    private var spectralPeaks: [SpectralPeak]
    private var strengths: [Float]
    private var refined: [Double]
    private var agreements: [Int]

    init(sampleRate: Double, isolated: Bool) throws {
        self.sampleRate = sampleRate
        self.isolated = isolated
        length = max(512, Int((sampleRate * (isolated ? 0.060 : 0.085)).rounded()))
        logSize = vDSP_Length(ceil(log2(Double(2 * length))))
        size = 1 << Int(logSize)
        guard let plan = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else {
            throw MelodyAnalysisError.initialization
        }
        setup = plan
        lowLag = max(2, Int(sampleRate / 1_440))
        highLag = min(length - 3, Int(sampleRate / 56))
        let binWidth = sampleRate / Double(size)
        let top = min(size / 2 - 1, Int(7_000 / binWidth))
        region = max(1, Int(95 / binWidth))..<top
        let windowLength = length
        window = (0..<windowLength).map { index in
            Float(0.5 - 0.5 * cos(2 * .pi * Double(index) / Double(windowLength - 1)))
        }
        preEmphasis = (0..<(size / 2)).map { bin in
            // Keep bass notes usable, while reducing their tendency to mask the lead in a mix.
            let frequency = Double(bin) * binWidth
            return Float(0.35 + 0.65 * frequency * frequency / (frequency * frequency + 210 * 210))
        }
        bins = stride(from: 41.0, through: 87.0, by: 0.25).map { midi in
            let frequency = 440 * pow(2, (midi - 69) / 12)
            let offsets = (1...8).map { harmonic -> PitchPartial in
                let bin = frequency * Double(harmonic) / binWidth
                return PitchPartial(bin: bin, index: Int(bin.rounded()), tolerance: 1.25 + bin * 0.007)
            }
            return PitchCandidate(midi: midi, partials: offsets)
        }
        real = Array(repeating: 0, count: size)
        imag = Array(repeating: 0, count: size)
        energy = Array(repeating: 0, count: length + 1)
        cumulativeDifference = Array(repeating: 1, count: highLag + 2)
        amplitude = Array(repeating: 0, count: size / 2)
        spectralPeaks = Array(repeating: .empty, count: size / 2)
        strengths = Array(repeating: 0, count: bins.count)
        refined = Array(repeating: 0, count: bins.count)
        agreements = Array(repeating: 0, count: bins.count)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func load(samples: [Float], center: Int) -> Float {
        // Track the centered window so detected notes and exported audio share a time origin.
        let start = center - length / 2
        let lower = max(0, start)
        let upper = min(samples.count, start + length)
        var mean = 0.0
        if isolated {
            for index in lower..<upper { mean += Double(samples[index]) }
            mean /= Double(max(1, upper - lower))
        }
        var level = 0.0
        for index in 0..<length {
            let source = start + index
            let value = (source >= lower && source < upper) ? samples[source] - Float(mean) : 0
            level += Double(value * value)
            if isolated {
                energy[index + 1] = level
                real[index] = value
            } else {
                real[index] = value * window[index]
            }
        }
        real.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.advanced(by: length).update(repeating: 0, count: size - length)
        }
        return min(1, Float(sqrt(level / Double(max(1, upper - lower)))))
    }

    func candidates() -> [PitchEstimate] {
        imag.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.update(repeating: 0, count: size)
        }
        transform(direction: FFTDirection(FFT_FORWARD))
        return isolated ? isolatedCandidates() : mixedCandidates()
    }

    private func transform(direction: FFTDirection) {
        real.withUnsafeMutableBufferPointer { realPointer in
            imag.withUnsafeMutableBufferPointer { imagPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imagPointer.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, logSize, direction)
            }
        }
    }

    // The FFT gives the autocorrelation for every period. The two prefix energies
    // then give the squared difference used by the YIN period estimator.
    private func isolatedCandidates() -> [PitchEstimate] {
        for index in 0..<size {
            real[index] = real[index] * real[index] + imag[index] * imag[index]
            imag[index] = 0
        }
        transform(direction: FFTDirection(FFT_INVERSE))
        var sum = 0.0
        for lag in 1...highLag + 1 {
            let correlation = Double(real[lag]) / Double(size)
            let difference = max(0, energy[length - lag] + energy[length] - energy[lag] - 2 * correlation)
            sum += difference
            cumulativeDifference[lag] = sum > 0.000_000_001 ? difference * Double(lag) / sum : 1
        }
        var lowest = 1.0
        var best = lowLag
        for lag in lowLag...highLag {
            let difference = cumulativeDifference[lag]
            if difference < lowest {
                lowest = difference
                best = lag
            }
            if difference < 0.16 && difference <= cumulativeDifference[lag + 1] {
                best = lag
                break
            }
        }
        let difference = cumulativeDifference[best]
        guard difference < 0.36 else { return [] }
        let correction = Self.parabolicOffset(
            cumulativeDifference[best - 1], difference, cumulativeDifference[best + 1]
        )
        let frequency = sampleRate / (Double(best) + correction)
        let confidence = Float(1 - difference)
        return [PitchEstimate(
            midi: 69 + 12 * log2(frequency / 440),
            strength: confidence,
            confidence: confidence
        )]
    }

    // Find tonal peaks and score harmonic patterns across possible pitches. The
    // contour pass resolves brief ambiguous frames from their neighbors.
    private func mixedCandidates() -> [PitchEstimate] {
        var maximum: Float = 0
        var power: Float = 0
        for bin in region.lowerBound - 1...region.upperBound {
            let magnitude = sqrt(real[bin] * real[bin] + imag[bin] * imag[bin]) * preEmphasis[bin]
            amplitude[bin] = magnitude
            maximum = max(maximum, magnitude)
            power += magnitude * magnitude
        }
        guard maximum > 0.000_01, maximum * maximum > power * 0.014 else { return [] }
        for bin in region {
            let center = amplitude[bin]
            let left = amplitude[bin - 1]
            let right = amplitude[bin + 1]
            if center > left && center >= right && center > maximum * 0.035 {
                let offset = Self.parabolicOffset(
                    log(Double(max(left, 0.000_000_01))),
                    log(Double(center)),
                    log(Double(max(right, 0.000_000_01)))
                )
                spectralPeaks[bin] = SpectralPeak(bin: Double(bin) + offset, amplitude: center / maximum)
            } else {
                spectralPeaks[bin] = .empty
            }
        }
        for index in bins.indices {
            let estimate = score(bins[index])
            strengths[index] = estimate.score
            refined[index] = estimate.pitch
            agreements[index] = estimate.count
        }
        let strongest = strengths.max() ?? 0
        guard strongest >= 0.71 else { return [] }
        let potential = strengths.indices.filter { index in
            let strength = strengths[index]
            return strength >= max(0.58, strongest * 0.48) &&
                (index == 0 || strength > strengths[index - 1]) &&
                (index + 1 == strengths.count || strength >= strengths[index + 1])
        }
        var result: [PitchEstimate] = []
        for index in potential.sorted(by: { strengths[$0] > strengths[$1] }) {
            guard result.count < 7 else { break }
            let midi = refined[index]
            guard !result.contains(where: { abs($0.midi - midi) < 0.60 }) else { continue }
            let relative = strengths[index] / strongest
            let evidence = min(1, strengths[index] / 2.6)
            let support = min(1, Float(agreements[index]) / 4)
            let confidence = min(1, 0.25 * relative + 0.5 * evidence + 0.25 * support)
            let strength = min(1, 0.35 * relative + 0.45 * evidence + 0.20 * support)
            result.append(PitchEstimate(midi: midi, strength: strength, confidence: confidence))
        }
        return result
    }

    private func score(_ candidate: PitchCandidate) -> (score: Float, pitch: Double, count: Int) {
        let weights: [Float] = [0.92, 0.92, 0.82, 0.68, 0.56, 0.48, 0.41, 0.36]
        var total: Float = 0
        var fundamental: Float = 0
        var odd: Float = 0
        var count = 0
        var cents = 0.0
        var pitchWeight = 0.0
        for (number, partial) in candidate.partials.enumerated() {
            guard region.contains(partial.index) else { continue }
            let radius = max(2, Int(partial.tolerance.rounded(.up)))
            let lower = max(region.lowerBound, partial.index - radius)
            let upper = min(region.upperBound - 1, partial.index + radius)
            var strength: Float = 0
            var tuning = 0.0
            for index in lower...upper {
                let peak = spectralPeaks[index]
                guard peak.amplitude > 0 else { continue }
                let distance = abs(peak.bin - partial.bin)
                let proximity = Float(max(0, 1 - distance / partial.tolerance))
                let weight = sqrt(peak.amplitude) * proximity
                if weight > strength {
                    strength = weight
                    tuning = 12 * log2(peak.bin / partial.bin)
                }
            }
            let weighted = strength * weights[number]
            total += weighted
            if number == 0 { fundamental = strength }
            if number % 2 == 0 { odd += weighted }
            if strength > 0.17 { count += 1 }
            if abs(tuning) < 0.46 {
                cents += tuning * Double(weighted)
                pitchWeight += Double(weighted)
            }
        }
        if fundamental < 0.18, odd < 0.55 {
            total *= 0.58
        }
        // A single sine-like spectral peak is weaker evidence than a contour
        // supported by several partials, but remains usable as a lead.
        if count < 2 { total *= 0.89 }
        total *= 1 + Float(max(0, count - 4)) * 0.10
        if candidate.midi < 60 {
            total *= 1 - Float(60 - candidate.midi) * 0.023
        }
        let pitch = candidate.midi + (pitchWeight > 0 ? cents / pitchWeight : 0)
        return (total, pitch, count)
    }

    private static func parabolicOffset(_ left: Double, _ center: Double, _ right: Double) -> Double {
        let curvature = left - 2 * center + right
        guard abs(curvature) > 0.000_000_001 else { return 0 }
        return min(0.5, max(-0.5, (left - right) / (2 * curvature)))
    }
}

private struct PitchCandidate {
    let midi: Double
    let partials: [PitchPartial]
}

private struct PitchPartial {
    let bin: Double
    let index: Int
    let tolerance: Double
}

private struct SpectralPeak {
    let bin: Double
    let amplitude: Float

    static let empty = SpectralPeak(bin: 0, amplitude: 0)
}

private enum MelodyAnalysisError: LocalizedError {
    case initialization

    var errorDescription: String? { "Melody analysis could not start." }
}
