import Accelerate
import Foundation

/// One audio tap owns this tracker. All scratch storage is prepared before rendering starts.
final class LivePitchTracker {
    private let rate: Double
    private let decimation: Int
    private let inputPole: Float
    private let highPassPole: Float
    private let comparisonLength: Int
    private let minimumLag: Int
    private let maximumLag: Int
    private let hop: Int
    private let capacity: Int
    private let history: UnsafeMutablePointer<Float>
    private let frame: UnsafeMutablePointer<Float>
    private let difference: UnsafeMutablePointer<Float>

    private var firstFilter: Float = 0
    private var secondFilter: Float = 0
    private var previousInput: Float = 0
    private var highPass: Float = 0
    private var bucket: Float = 0
    private var bucketCount = 0
    private var head = 0
    private var retained = 0
    private var elapsed = 0
    private var note: Int?
    private var candidate: Int?
    private var misses = 0
    private(set) var preciseMIDI: Double?

    init(sampleRate: Double) {
        let sourceRate = sampleRate.isFinite && (8_000...384_000).contains(sampleRate) ? sampleRate : 48_000
        let divisor = max(1, Int((sourceRate / 11_000).rounded()))
        let analysisRate = sourceRate / Double(divisor)
        let comparison = Int((analysisRate * 0.026).rounded())
        let longestPeriod = Int((analysisRate / 62).rounded(.up))
        let historySize = comparison + longestPeriod + 1
        decimation = divisor
        rate = analysisRate
        inputPole = Float(exp(-2 * Double.pi * 2_700 / sourceRate))
        highPassPole = Float(exp(-2 * Double.pi * 42 / sourceRate))
        comparisonLength = comparison
        minimumLag = max(3, Int((analysisRate / 1_050).rounded(.down)))
        maximumLag = longestPeriod
        hop = Int((analysisRate * 0.012).rounded())
        capacity = historySize
        history = .allocate(capacity: historySize)
        frame = .allocate(capacity: historySize)
        difference = .allocate(capacity: longestPeriod + 2)
        history.initialize(repeating: 0, count: historySize)
        frame.initialize(repeating: 0, count: historySize)
        difference.initialize(repeating: 1, count: longestPeriod + 2)
    }

    deinit {
        history.deinitialize(count: capacity)
        frame.deinitialize(count: capacity)
        difference.deinitialize(count: maximumLag + 2)
        history.deallocate()
        frame.deallocate()
        difference.deallocate()
    }

    /// Between analyses this returns the last estimate. Sustained unvoiced input clears it.
    func process(_ samples: UnsafePointer<Float>, count: Int) -> Int? {
        for index in 0..<max(0, count) {
            let sample = samples[index].isFinite ? samples[index] : 0
            highPass = sample - previousInput + highPassPole * highPass
            previousInput = sample
            firstFilter += (1 - inputPole) * (highPass - firstFilter)
            secondFilter += (1 - inputPole) * (firstFilter - secondFilter)
            bucket += secondFilter
            bucketCount += 1
            guard bucketCount == decimation else { continue }

            history[head] = bucket / Float(decimation)
            head += 1
            if head == capacity { head = 0 }
            bucket = 0
            bucketCount = 0
            if retained < capacity { retained += 1 }
            elapsed += 1
            if retained == capacity, elapsed >= hop {
                elapsed = 0
                update(estimate())
            }
        }
        return note
    }

    private func estimate() -> Double? {
        let tail = capacity - head
        frame.update(from: history.advanced(by: head), count: tail)
        frame.advanced(by: tail).update(from: history, count: head)

        var meanSquare: Float = 0
        vDSP_measqv(frame, 1, &meanSquare, vDSP_Length(capacity))
        guard meanSquare > 0.000_000_25 else { return nil }

        // Cumulative mean-normalized difference as in YIN (de Cheveigné and Kawahara, 2002).
        var sum: Float = 0
        for lag in 1...(maximumLag + 1) {
            var distance: Float = 0
            vDSP_distancesq(frame, 1, frame.advanced(by: lag), 1, &distance, vDSP_Length(comparisonLength))
            sum += distance
            difference[lag] = sum > 0 ? distance * Float(lag) / sum : 1
        }

        var selected = 0
        var best = 0
        var bestCost: Float = 1
        for lag in minimumLag...maximumLag {
            let cost = difference[lag]
            guard cost < difference[lag - 1], cost <= difference[lag + 1] else { continue }
            if cost < bestCost {
                best = lag
                bestCost = cost
            }
            if cost < 0.14, selected == 0 { selected = lag }
        }
        if selected == 0 {
            guard bestCost < 0.21 else { return nil }
            selected = best
        } else if best > selected {
            let ratio = Double(best) / Double(selected)
            let isPeriodMultiple = ratio > 1.8 && abs(ratio - ratio.rounded()) < 0.12
            if isPeriodMultiple, bestCost + 0.033 < difference[selected] {
                selected = best
            }
        }

        let left = difference[selected - 1]
        let center = difference[selected]
        let right = difference[selected + 1]
        let curvature = 2 * (left - 2 * center + right)
        let offset = curvature > 0.0001 ? max(-0.5, min(0.5, (left - right) / curvature)) : 0
        let frequency = rate / (Double(selected) + Double(offset))
        guard (60...1_100).contains(frequency) else { return nil }
        return 69 + 12 * log2(frequency / 440)
    }

    private func update(_ pitch: Double?) {
        guard let pitch else {
            misses += 1
            candidate = nil
            if misses >= 2 {
                note = nil
                preciseMIDI = nil
            }
            return
        }
        misses = 0
        preciseMIDI = pitch
        if let note, abs(pitch - Double(note)) < 0.68 {
            candidate = nil
            return
        }
        let rounded = Int(pitch.rounded())
        if note == nil || candidate == rounded {
            note = rounded
            candidate = nil
        } else {
            candidate = rounded
        }
    }
}
