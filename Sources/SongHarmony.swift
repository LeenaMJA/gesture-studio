import Foundation

struct SongHarmonyNoteFrame {
    let time: Double
    let upper: Double?
    let lower: Double?
}

enum SongHarmonyRenderer {
    static func render(
        chords: [SongChordFrame],
        melody: [SongMelodyFrame],
        leadStem: [Float]?,
        sampleRate: Double,
        frameCount: Int,
        plan: [SongHarmonyNoteFrame]? = nil,
        cancelled: () -> Bool
    ) throws -> [Float] {
        guard frameCount > 0, sampleRate >= 8_000, sampleRate.isFinite else { return [] }
        let notes: [SongHarmonyNoteFrame]
        if let plan, plan.count == melody.count {
            notes = plan
        } else {
            notes = try Self.plan(chords: chords, melody: melody, cancelled: cancelled)
        }
        let events = try makeEvents(melody: melody, notes: notes, sampleRate: sampleRate, cancelled: cancelled)
        var output = [Float](repeating: 0, count: frameCount)
        guard events.contains(where: { $0.voicing != nil }) else { return output }

        if let leadStem {
            try renderStem(leadStem, events: events, sampleRate: sampleRate, into: &output, cancelled: cancelled)
        } else {
            try renderGuide(events: events, sampleRate: sampleRate, into: &output, cancelled: cancelled)
        }
        let fadeLength = min(output.count, Int(sampleRate * 0.018))
        for distanceFromEnd in 0..<fadeLength {
            output[output.count - distanceFromEnd - 1] *= Float(distanceFromEnd) / Float(fadeLength)
        }
        return output
    }

    private struct Voicing {
        let upper: Int
        let lower: Int
    }

    private struct Event {
        let frame: Int
        let voicing: Voicing?
        let leadFrequency: Double
        let upperFrequency: Double
        let lowerFrequency: Double
        let level: Float
    }

    static func plan(
        chords: [SongChordFrame], melody: [SongMelodyFrame], cancelled: () -> Bool = { false }
    ) throws -> [SongHarmonyNoteFrame] {
        var chordIndex = 0
        var lastVoicing: Voicing?
        var lastVoicedTime = -Double.infinity
        var notes: [SongHarmonyNoteFrame] = []
        notes.reserveCapacity(melody.count)

        for (index, note) in melody.enumerated() {
            if index.isMultiple(of: 128), cancelled() { throw CancellationError() }
            while chordIndex + 1 < chords.count, chords[chordIndex + 1].time <= note.time {
                chordIndex += 1
            }
            let chord = !chords.isEmpty && chords[chordIndex].time <= note.time ? chords[chordIndex].chord : nil
            guard let chord, let midi = note.midi, midi.isFinite, (22...100).contains(midi),
                  note.confidence.isFinite, note.confidence > 0, note.level.isFinite, note.level > 0.001,
                  let voicing = choose(
                    for: Int(midi.rounded()),
                    pitchClasses: chord.pitchClasses,
                    previous: note.time - lastVoicedTime < 0.22 ? lastVoicing : nil
                  ) else {
                notes.append(SongHarmonyNoteFrame(time: note.time, upper: nil, lower: nil))
                continue
            }
            let bend = (midi - midi.rounded()) * 0.72
            notes.append(SongHarmonyNoteFrame(
                time: note.time, upper: Double(voicing.upper) + bend, lower: Double(voicing.lower) + bend
            ))
            lastVoicing = voicing
            lastVoicedTime = note.time
        }
        return notes
    }

    private static func makeEvents(
        melody: [SongMelodyFrame], notes: [SongHarmonyNoteFrame], sampleRate: Double, cancelled: () -> Bool
    ) throws -> [Event] {
        var events: [Event] = []
        events.reserveCapacity(notes.count)
        for (index, pair) in zip(melody, notes).enumerated() {
            if index.isMultiple(of: 128), cancelled() { throw CancellationError() }
            let (source, target) = pair
            guard target.time.isFinite else { continue }
            let frame = Int((max(0, target.time) * sampleRate).rounded())
            guard let midi = source.midi, let upper = target.upper, let lower = target.lower else {
                if events.last?.voicing != nil {
                    events.append(Event(
                        frame: frame, voicing: nil,
                        leadFrequency: 0, upperFrequency: 0, lowerFrequency: 0, level: 0
                    ))
                }
                continue
            }
            events.append(Event(
                frame: frame,
                voicing: Voicing(upper: Int(upper.rounded()), lower: Int(lower.rounded())),
                leadFrequency: frequency(for: midi),
                upperFrequency: frequency(for: upper),
                lowerFrequency: frequency(for: lower),
                level: source.level
            ))
        }
        return events
    }

    private static func choose(for lead: Int, pitchClasses: [Int], previous: Voicing?) -> Voicing? {
        let leadClass = lead % 12
        let upper = (lead + 1...lead + 10).filter { pitchClasses.contains($0 % 12) }
        let lower = (lead - 10...lead - 1).filter { pitchClasses.contains($0 % 12) }
        var best: Voicing?
        var bestCost = Double.infinity

        func intervalCost(_ interval: Int) -> Double {
            0.53 * Double(abs(interval - 4)) + (interval == 1 ? 2.2 : 0)
        }

        for high in upper {
            for low in lower {
                var cost = intervalCost(high - lead) + intervalCost(lead - low)
                if high % 12 == low % 12 { cost += 10 }
                if high % 12 == leadClass || low % 12 == leadClass { cost += 10 }
                if let previous {
                    cost += 0.16 * Double(abs(high - previous.upper) + abs(low - previous.lower))
                }
                if cost < bestCost {
                    bestCost = cost
                    best = Voicing(upper: high, lower: low)
                }
            }
        }
        return best
    }

    private static func frequency(for midi: Double) -> Double {
        440 * exp2((midi - 69) / 12)
    }

    private struct GuideVoice {
        var phase = 0.0
        var step = 0.0
        var targetStep = 0.0
        var gain: Float = 0
        var targetGain: Float = 0
        var midi: Int?
        var table: [Float] = []
        var previousTable: [Float] = []
        var toneBlend: Float = 1

        mutating func set(note: Int, frequency: Double, gain: Float, tables: [Int: [Float]], sampleRate: Double) {
            targetStep = frequency / sampleRate
            targetGain = gain
            if step == 0 { step = targetStep }
            if midi != note, let nextTable = tables[note] {
                previousTable = table
                table = nextTable
                toneBlend = previousTable.isEmpty ? 1 : 0
                midi = note
            }
        }

        mutating func next(pitchSmoothing: Double, gainSmoothing: Float, toneSmoothing: Float) -> Float {
            gain += (targetGain - gain) * gainSmoothing
            if gain < 0.000_01, targetGain == 0 {
                gain = 0
                return 0
            }
            step += (targetStep - step) * pitchSmoothing
            phase += step
            if phase >= 1 { phase -= 1 }
            let current = sample(table)
            guard toneBlend < 1 else { return current * gain }
            toneBlend = min(1, toneBlend + toneSmoothing)
            return (sample(previousTable) * (1 - toneBlend) + current * toneBlend) * gain
        }

        private func sample(_ waveform: [Float]) -> Float {
            let position = phase * Double(waveform.count - 1)
            let index = Int(position)
            let fraction = Float(position - Double(index))
            return waveform[index] + (waveform[index + 1] - waveform[index]) * fraction
        }
    }

    private static func renderGuide(
        events: [Event], sampleRate: Double, into output: inout [Float], cancelled: () -> Bool
    ) throws {
        let voicings = events.compactMap(\.voicing)
        let upperTables = makeWavetables(for: Set(voicings.map(\.upper)), bright: true, sampleRate: sampleRate)
        let lowerTables = makeWavetables(for: Set(voicings.map(\.lower)), bright: false, sampleRate: sampleRate)
        let pitchSmoothing = 1 - exp(-1 / (sampleRate * 0.008))
        let gainSmoothing = Float(1 - exp(-1 / (sampleRate * 0.027)))
        let toneSmoothing = Float(1 / (sampleRate * 0.014))
        var upper = GuideVoice()
        var lower = GuideVoice()
        var eventIndex = 0

        for frame in output.indices {
            if frame.isMultiple(of: 4096), cancelled() { throw CancellationError() }
            while eventIndex < events.count, events[eventIndex].frame <= frame {
                let event = events[eventIndex]
                if let voicing = event.voicing {
                    let gain = min(0.26, event.level * 1.75)
                    upper.set(note: voicing.upper, frequency: event.upperFrequency, gain: gain,
                              tables: upperTables, sampleRate: sampleRate)
                    lower.set(note: voicing.lower, frequency: event.lowerFrequency, gain: gain * 0.78,
                              tables: lowerTables, sampleRate: sampleRate)
                } else {
                    upper.targetGain = 0
                    lower.targetGain = 0
                }
                eventIndex += 1
            }
            output[frame] = upper.next(pitchSmoothing: pitchSmoothing, gainSmoothing: gainSmoothing,
                                       toneSmoothing: toneSmoothing) +
                            lower.next(pitchSmoothing: pitchSmoothing, gainSmoothing: gainSmoothing,
                                       toneSmoothing: toneSmoothing)
        }
    }

    // Vowel envelopes enrich the fundamental without imitating words in the source.
    private static func makeWavetables(for notes: Set<Int>, bright: Bool, sampleRate: Double) -> [Int: [Float]] {
        let tableLength = 1024
        var tables: [Int: [Float]] = [:]
        for note in notes {
            let fundamental = frequency(for: Double(note))
            let bandLimit = min(4500, sampleRate * 0.43)
            let harmonics = max(1, min(20, Int(bandLimit / fundamental)))
            let firstFormant = bright ? 630.0 : 445.0
            let secondFormant = bright ? 1_120.0 : 890.0
            let weights = (1...harmonics).map { harmonic -> Double in
                let frequency = fundamental * Double(harmonic)
                let body = exp(-pow((frequency - firstFormant) / 230, 2))
                let vowel = exp(-pow((frequency - secondFormant) / 280, 2))
                let air = exp(-pow((frequency - 2300) / 460, 2))
                return (0.42 + 1.3 * body + 0.85 * vowel + 0.29 * air) / pow(Double(harmonic), 1.3)
            }
            var table = [Float](repeating: 0, count: tableLength + 1)
            var peak: Float = 0
            for index in 0..<tableLength {
                let phase = 2 * Double.pi * Double(index) / Double(tableLength)
                let value = weights.enumerated().reduce(0.0) { sum, overtone in
                    sum + overtone.element * sin(Double(overtone.offset + 1) * phase)
                }
                table[index] = Float(value)
                peak = max(peak, abs(table[index]))
            }
            for index in 0..<tableLength { table[index] /= peak }
            table[tableLength] = table[0]
            tables[note] = table
        }
        return tables
    }

    private struct StemVoice {
        var phase: Double
        var ratio = 1.0
        var targetRatio = 1.0
        var gain: Float = 0
        var targetGain: Float = 0

        mutating func next(
            _ stem: [Float], frame: Int, grainLength: Double, pitchSmoothing: Double, gainSmoothing: Float
        ) -> Float {
            gain += (targetGain - gain) * gainSmoothing
            if gain < 0.000_01, targetGain == 0 {
                gain = 0
                return 0
            }
            ratio += (targetRatio - ratio) * pitchSmoothing
            phase += (ratio - 1) / grainLength
            if phase < 0 { phase += 1 }
            if phase >= 1 { phase -= 1 }
            let otherPhase = phase < 0.5 ? phase + 0.5 : phase - 0.5
            let currentPosition = Double(frame)
            let weight = Float(0.5 - 0.5 * cos(2 * .pi * phase))
            // Two staggered read heads overlap at every frame and each wraps at zero gain.
            let first = Self.sample(stem, at: currentPosition + (phase - 0.5) * grainLength)
            let second = Self.sample(stem, at: currentPosition + (otherPhase - 0.5) * grainLength)
            return (weight * first + (1 - weight) * second) * gain
        }

        private static func sample(_ samples: [Float], at position: Double) -> Float {
            guard position >= 0, position < Double(samples.count - 1) else { return 0 }
            let index = Int(position)
            let fraction = Float(position - Double(index))
            return samples[index] + (samples[index + 1] - samples[index]) * fraction
        }
    }

    private static func renderStem(
        _ stem: [Float], events: [Event], sampleRate: Double,
        into output: inout [Float], cancelled: () -> Bool
    ) throws {
        let pitchSmoothing = 1 - exp(-1 / (sampleRate * 0.008))
        let grainSmoothing = 1 - exp(-1 / (sampleRate * 0.016))
        let gainSmoothing = Float(1 - exp(-1 / (sampleRate * 0.025)))
        let nominalGrain = sampleRate * 0.046
        var grainLength = nominalGrain
        var targetGrain = nominalGrain
        var upper = StemVoice(phase: 0)
        var lower = StemVoice(phase: 0.25)
        var eventIndex = 0

        for frame in output.indices {
            if frame.isMultiple(of: 4096), cancelled() { throw CancellationError() }
            while eventIndex < events.count, events[eventIndex].frame <= frame {
                let event = events[eventIndex]
                if event.voicing != nil {
                    upper.targetRatio = event.upperFrequency / event.leadFrequency
                    lower.targetRatio = event.lowerFrequency / event.leadFrequency
                    upper.targetGain = 0.49
                    lower.targetGain = 0.37
                    // An even number of lead periods keeps the crossfading read heads in phase.
                    let leadPeriod = sampleRate / event.leadFrequency
                    targetGrain = max(2, 2 * (nominalGrain / (2 * leadPeriod)).rounded()) * leadPeriod
                } else {
                    upper.targetGain = 0
                    lower.targetGain = 0
                }
                eventIndex += 1
            }
            grainLength += (targetGrain - grainLength) * grainSmoothing
            output[frame] = upper.next(stem, frame: frame, grainLength: grainLength,
                                       pitchSmoothing: pitchSmoothing, gainSmoothing: gainSmoothing) +
                            lower.next(stem, frame: frame, grainLength: grainLength,
                                       pitchSmoothing: pitchSmoothing, gainSmoothing: gainSmoothing)
        }
    }
}
