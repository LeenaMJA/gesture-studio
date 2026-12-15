import Foundation

/// Pitch-synchronous overlap-add for a single voice. Each grain is copied at its
/// original sample rate, so changing epoch spacing leaves the vowel resonances in place.
final class LiveFormantShifter {
    private static let alignmentReferenceCapacity = 24

    private struct Epoch {
        let time: Double
        let period: Double
        let confidence: Float
    }

    private final class Voice {
        let samples: UnsafeMutablePointer<Float>
        let weights: UnsafeMutablePointer<Float>
        private let capacity: Int
        var nextStart: Double?
        var level: Float = 0

        init(capacity: Int) {
            self.capacity = capacity
            samples = .allocate(capacity: capacity)
            weights = .allocate(capacity: capacity)
            samples.initialize(repeating: 0, count: capacity)
            weights.initialize(repeating: 0, count: capacity)
        }

        deinit {
            samples.deinitialize(count: capacity)
            weights.deinitialize(count: capacity)
            samples.deallocate()
            weights.deallocate()
        }
    }

    private let tracker: LivePitchTracker
    private let sampleRate: Double
    private let delay: Int
    private let batchSize: Int
    private let transition: Float
    private let history: UnsafeMutablePointer<Float>
    private let alignmentReference: UnsafeMutablePointer<Float>
    private let mask: Int
    private let upperVoice: Voice
    private let lowerVoice: Voice
    private let hann: [Float]
    private var historyCount = 0
    private var pendingAnalysisFrames = 0
    private var analysisPeriod: Double?
    private var lastEpoch: Double?
    private var epochs = Array(repeating: Epoch(time: -1, period: 0, confidence: 0), count: 256)
    private var epochHead = 0
    private var epochCount = 0

    private(set) var inputNote: Int?
    var inputMIDI: Double? { tracker.preciseMIDI }

    init(sampleRate: Double, maximumFrames _: Int) {
        let rate = sampleRate.isFinite && (8_000...384_000).contains(sampleRate) ? sampleRate : 48_000
        self.sampleRate = rate
        tracker = LivePitchTracker(sampleRate: rate)
        delay = Int((rate * 0.040).rounded())
        transition = Float(1 - exp(-1 / (rate * 0.006)))
        batchSize = max(1, min(128, Int(rate * 0.0025)))

        var capacity = 1
        while capacity < Int(rate * 0.128) { capacity *= 2 }
        mask = capacity - 1
        history = .allocate(capacity: capacity)
        history.initialize(repeating: 0, count: capacity)
        alignmentReference = .allocate(capacity: Self.alignmentReferenceCapacity)
        alignmentReference.initialize(repeating: 0, count: Self.alignmentReferenceCapacity)
        upperVoice = Voice(capacity: capacity)
        lowerVoice = Voice(capacity: capacity)
        hann = (0...1024).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / 1024)) }
    }

    deinit {
        history.deinitialize(count: mask + 1)
        history.deallocate()
        alignmentReference.deinitialize(count: Self.alignmentReferenceCapacity)
        alignmentReference.deallocate()
    }

    /// Both arrays receive wet audio only. Loss of periodicity stops creating epochs,
    /// so sibilants and background noise remain on the unprocessed path.
    func process(
        input: UnsafePointer<Float>, upper: UnsafeMutablePointer<Float>, lower: UnsafeMutablePointer<Float>,
        count: Int, upperInterval: Float?, lowerInterval: Float?
    ) {
        guard count > 0 else { return }
        let upperScale = Self.periodScale(for: upperInterval)
        let lowerScale = Self.periodScale(for: lowerInterval)
        var offset = 0
        while offset < count {
            let length = min(batchSize - pendingAnalysisFrames, count - offset)
            for index in offset..<(offset + length) {
                let sample = input[index]
                history[historyCount & mask] = sample.isFinite ? sample : 0
                historyCount += 1
            }

            inputNote = tracker.process(input.advanced(by: offset), count: length)
            pendingAnalysisFrames += length
            let analysisDue = pendingAnalysisFrames == batchSize

            let firstTime = historyCount - length
            for index in 0..<length {
                let time = firstTime + index
                // Commit analysis on the same sample for every hardware buffer size.
                if analysisDue && index == length - 1 { recordEpochs() }
                upper[offset + index] = next(upperVoice, at: time, scale: upperScale)
                lower[offset + index] = next(lowerVoice, at: time, scale: lowerScale)
            }
            if analysisDue { pendingAnalysisFrames = 0 }
            offset += length
        }
    }

    private static func periodScale(for interval: Float?) -> Double? {
        guard let interval, interval.isFinite else { return nil }
        return exp2(-Double(min(10, max(-10, interval))) / 12)
    }

    private func recordEpochs() {
        guard let pitch = tracker.preciseMIDI else {
            analysisPeriod = nil
            lastEpoch = nil
            return
        }

        let measured = sampleRate / (440 * exp2((pitch - 69) / 12))
        let period: Double
        if let previous = analysisPeriod, abs(measured - previous) < 0.12 * previous {
            period = previous * 0.43 + measured * 0.57
        } else {
            period = measured
        }

        let jump = analysisPeriod.map { abs($0 - measured) > $0 * 0.24 } ?? false
        analysisPeriod = period
        let lookahead = max(3, Int(period * 0.42))
        let latest = historyCount - lookahead - 1
        if jump { lastEpoch = nil }

        if lastEpoch == nil {
            // The detector identifies a vowel using a trailing window. Backfill still
            // available samples so the first harmony grain can use the vowel's onset.
            let previousMark = epochCount == 0 ? -1 : Int(epochs[(epochHead - 1) & 255].time)
            let first = max(1, previousMark + Int(period * 0.7), historyCount - delay)
            let end = min(latest, first + Int(period))
            guard first <= end else { return }
            var peak = first
            for index in first...end where abs(sample(at: index)) > abs(sample(at: peak)) {
                peak = index
            }
            lastEpoch = Double(peak)
            storeEpoch(at: Double(peak), period: period, confidence: 1)
        }

        while let previous = lastEpoch {
            let predicted = previous + period
            guard predicted <= Double(latest) else { break }
            let aligned = alignEpoch(predicted, previous: previous, period: period)
            lastEpoch = aligned.time
            storeEpoch(at: aligned.time, period: period, confidence: aligned.confidence)
        }
    }

    private func alignEpoch(_ predicted: Double, previous: Double, period: Double) -> (time: Double, confidence: Float) {
        let search = max(2, Int(period * 0.19))
        let span = max(2, Int(period * 0.18))
        let step = max(1, search / 10)
        let strideLength = max(1, span / 6)
        let sampleCount = 2 * span / strideLength + 1
        // The reference half of the comparison is identical for each candidate.
        // This stride uses at most 23 reference samples, including the small-span case.
        for index in 0..<sampleCount {
            let offset = index * strideLength - span
            alignmentReference[index] = interpolatedSample(at: previous + Double(offset))
        }

        func cost(at shift: Double) -> Float {
            let candidate = predicted + shift
            let floor = Int(candidate.rounded(.down))
            let fraction = Float(candidate - Double(floor))
            var distance: Float = 0
            var energy: Float = 0
            for index in 0..<sampleCount {
                let read = floor - span + index * strideLength
                let reference = alignmentReference[index]
                let first = sample(at: read)
                let comparison = first + (sample(at: read + 1) - first) * fraction
                let error = reference - comparison
                distance += error * error
                energy += reference * reference + comparison * comparison
            }
            let position = Float(shift) / Float(search)
            return distance / max(energy, 0.000_001) + 0.000_12 * position * position
        }

        var best = 0
        var bestCost = cost(at: 0)
        for shift in stride(from: -search, through: search, by: step) {
            let value = cost(at: Double(shift))
            if value < bestCost {
                best = shift
                bestCost = value
            }
        }
        let coarse = best
        for shift in max(-search, coarse - step)...min(search, coarse + step) {
            let value = cost(at: Double(shift))
            if value < bestCost {
                best = shift
                bestCost = value
            }
        }
        let left = Double(cost(at: Double(best) - 1))
        let right = Double(cost(at: Double(best) + 1))
        let curvature = 2 * (left - 2 * Double(bestCost) + right)
        let offset = curvature > 0.000_000_01 ? max(-0.5, min(0.5, (left - right) / curvature)) : 0
        let position = Double(best) + offset
        // A stale pitch estimate may still be present at the start of a breath. Fade
        // poorly matching cycles at the grain level so they can't become a repeated buzz.
        let match = min(1, max(0, (0.30 - cost(at: position)) / 0.22))
        return (predicted + position, match * match * (3 - 2 * match))
    }

    private func storeEpoch(at time: Double, period: Double, confidence: Float) {
        epochs[epochHead] = Epoch(time: time, period: period, confidence: confidence)
        epochHead = (epochHead + 1) & 255
        epochCount = min(epochs.count, epochCount + 1)
    }

    private func epoch(near time: Double, available: Int) -> Epoch? {
        var nearest: Epoch?
        var distance = Double.infinity
        for offset in 1..<(epochCount + 1) {
            let epoch = epochs[(epochHead - offset) & 255]
            let delta = abs(epoch.time - time)
            if delta >= distance { break }
            nearest = epoch
            distance = delta
        }
        guard let nearest, distance < nearest.period * 0.72,
              nearest.time - nearest.period - 1 >= Double(max(0, available - mask)),
              nearest.time + nearest.period + 2 < Double(available) else { return nil }
        return nearest
    }

    private func next(_ voice: Voice, at time: Int, scale: Double?) -> Float {
        if let scale {
            if voice.nextStart == nil { voice.nextStart = Double(time) }
            if let start = voice.nextStart, start <= Double(time) {
                let previousPeriod = epochCount > 0 ? epochs[(epochHead - 1) & 255].period : sampleRate / 200
                let guess = analysisPeriod ?? previousPeriod
                let query = start + guess - Double(delay)
                if let mark = epoch(near: query, available: time + 1) {
                    addGrain(to: voice, start: start, now: time, epoch: mark)
                    voice.nextStart = start + mark.period * scale
                } else {
                    voice.nextStart = Double(time + max(1, Int(sampleRate * 0.001)))
                }
            }
        } else {
            voice.nextStart = nil
        }

        voice.level += ((scale == nil ? 0 : 1) - voice.level) * transition
        let index = time & mask
        let sample = voice.samples[index] / max(0.68, voice.weights[index])
        voice.samples[index] = 0
        voice.weights[index] = 0
        return sample * voice.level
    }

    private func addGrain(to voice: Voice, start: Double, now: Int, epoch: Epoch) {
        let radius = Int(epoch.period.rounded())
        let duration = radius * 2
        let fraction = Double(now) - start
        let source = epoch.time - Double(radius) + fraction
        let sourceFloor = Int(source.rounded(.down))
        let subSample = Float(source - Double(sourceFloor))
        let windowStep = 1024 / Double(duration)
        var first = sample(at: sourceFloor)
        for offset in 0..<duration {
            let next = sample(at: sourceFloor + offset + 1)
            let value = first + (next - first) * subSample
            let weight = hann[min(1024, Int((Double(offset) + fraction) * windowStep))]
            let index = (now + offset) & mask
            voice.samples[index] += value * weight * epoch.confidence
            voice.weights[index] += weight
            first = next
        }
    }

    private func sample(at index: Int) -> Float {
        guard index >= 0 else { return 0 }
        return history[index & mask]
    }

    private func interpolatedSample(at position: Double) -> Float {
        let floor = Int(position.rounded(.down))
        let first = sample(at: floor)
        return first + (sample(at: floor + 1) - first) * Float(position - Double(floor))
    }
}
