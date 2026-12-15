import AVFoundation
import Foundation

enum LiveAudioTests {
    private static let rates = [16_000.0, 44_100, 48_000, 96_000]
    private static let phrase: [(note: Int?, seconds: Double)] = [
        (nil, 0.08), (60, 0.68), (62, 0.76), (67, 0.56), (nil, 2.05)
    ]

    static func handInstrument() throws {
        for rate in rates {
            let solo = try renderHand(rate: rate, packets: [256], band: false)
            let uneven = try renderHand(rate: rate, packets: [1, 17, 251, 63, 512], band: false)
            try expect(solo.samples == uneven.samples, "Hand lead depends on audio buffer size at \(rate) Hz")
            try expect(solo.samples.prefix(Int(rate * 0.08)).allSatisfy { $0 == 0 }, "Lead made sound before the first note")
            try expect(solo.samples[Int(rate * 2.124)...].allSatisfy { $0 == 0 }, "Lead did not release to silence")
            try expect(solo.samples.allSatisfy { $0.isFinite && abs($0) < 0.25 }, "Lead lost headroom at \(rate) Hz")
            let maxStep = zip(solo.samples, solo.samples.dropFirst()).map { abs($0 - $1) }.max() ?? 0
            try expect(maxStep < 0.055, "Hand transition stepped by \(maxStep) in one sample at \(rate) Hz")

            var start = 0.0
            for (note, duration) in phrase {
                if let note {
                    let range = Int(rate * (start + 0.025))..<Int(rate * (start + duration - 0.025))
                    let measured = try estimateFrequency(solo.samples[range], rate: rate)
                    let cents = 1_200 * log2(measured / hertz(Double(note)))
                    try expect(abs(cents) < 0.05, "MIDI \(note) was off by \(cents) cents at \(rate) Hz")
                }
                start += duration
            }

            let band = try renderHand(rate: rate, packets: [256], band: true)
            let unevenBand = try renderHand(rate: rate, packets: [256, 3, 127, 511, 35], band: true)
            try expect(band.samples == unevenBand.samples, "Backing depends on buffer size at \(rate) Hz")
            try expect(band.roots.contains(0) && band.roots.contains(7) && band.followed,
                       "Band did not follow the C-to-G change at \(rate) Hz (roots \(band.roots.sorted()))")
            try expect(min(band.bass, band.drums, band.strings) > 0.02, "An accompaniment part stayed silent")
            try expect(band.samples.allSatisfy { $0.isFinite && abs($0) < 0.55 }, "Backing lost headroom at \(rate) Hz")
            try expect(band.samples.suffix(Int(rate * 0.01)).allSatisfy { $0 == 0 }, "Backing never faded out")

            let quiet = try renderHand(rate: rate, packets: [256], band: false, level: 0.25)
            let quietRatio = peak(quiet.samples) / peak(solo.samples)
            try expect(abs(quietRatio - 0.25) < 0.002, "Hand fader should affect a solo lead")
            let muted = try renderHand(rate: rate, packets: [256], band: true, monitor: 0)
            try expect(peak(muted.samples) == 0 && muted.roots == band.roots, "Muted output must leave the arrangement live")
        }
    }

    static func vocalRender() throws {
        for rate in rates {
            let fixed = try renderVocal(rate: rate, packets: [256])
            let uneven = try renderVocal(rate: rate, packets: [1, 19, 781, 127, 40, 431, 61])
            try expect(fixed.samples == uneven.samples, "Vocal playback changed across callback sizes at \(rate) Hz")
            try expect(fixed.samples.allSatisfy { $0.isFinite && abs($0) <= 0.65 }, "Vocal mix exceeded limit at \(rate) Hz")
            try expect(fixed.voiced && fixed.harmonized, "Vocal pitch or the shifted harmony never registered at \(rate) Hz")
            try monitorRamp(rate: rate)
        }
    }

    static func bandTiming() throws {
        for rate in rates {
            let band = LiveArrangement(sampleRate: rate)
            var reply: [Int] = []
            func note(_ midi: Int?) { band.update(note: midi, enabled: true, tonic: 0, minor: false, tempo: 86) }
            func render(_ seconds: Double) throws {
                for frame in 0..<Int(rate * seconds) {
                    let sample = band.nextSample()
                    try expect(sample.isFinite && abs(sample) < 0.42, "Invalid backing sample")
                    guard frame.isMultiple(of: Int(rate * 0.005)),
                          let note = band.snapshot.replyNote, reply.last != note else { continue }
                    try expect(((band.currentChordMask ?? 0) & (1 << (note % 12))) != 0, "Reply note is outside the backing chord")
                    reply.append(note)
                }
            }

            note(60)
            var onset: Int?
            for frame in 0..<Int(rate * 0.20) {
                if abs(band.nextSample()) > 0.000_01 && onset == nil { onset = frame }
            }
            try expect(onset.map { Double($0) / rate < 0.055 } == true, "Backing took over 55 ms to start at \(rate) Hz")
            try expect(band.snapshot.chordRoot == 0, "First note should start on C major")
            note(62)
            try render(0.25)
            try expect(band.snapshot.chordRoot == 7, "Backing did not change to G within 250 ms")
            note(nil)
            try render(2.7)
            try expect(band.snapshot == .idle && !band.hasTail, "Arrangement should return to its idle state")

            reply.removeAll()
            for pitch in [60, 64, 67] {
                note(pitch)
                try render(0.29)
            }
            try expect(reply.isEmpty, "Band played a reply over the lead phrase")
            note(nil)
            try render(0.22)
            try expect(reply.isEmpty, "A short breath triggered a reply")
            try render(0.91)
            try expect(reply == [64, 67], "Expected E4–G4 reply, got \(reply)")
            note(64)
            try render(0.5)
            try expect(reply == [64, 67] && band.snapshot.replyNote == nil, "New lead note should take over from the band reply")
        }
    }

    private struct HandRender {
        var samples: [Float] = []
        var roots: Set<Int> = []
        var followed = false
        var bass: Float = 0
        var drums: Float = 0
        var strings: Float = 0
    }

    private static func renderHand(rate: Double, packets: [Int], band: Bool, level: Float = 1,
                                   monitor: Float = 1) throws -> HandRender {
        let render = try RenderBuffer(rate: rate, capacity: packets.max()!, hand: true) {
            $0.setConductor(enabled: band, level: level, tonic: 0, minor: false, tempo: 120)
            $0.setMonitorGain(monitor)
        }
        var result = HandRender()
        result.samples.reserveCapacity(Int(rate * 4.2))
        var packet = 0
        var endTime = 0.0
        for (note, duration) in phrase {
            render.parameters.setHandNote(note)
            endTime += duration
            let end = Int((endTime * rate).rounded())
            while result.samples.count < end {
                let count = min(end - result.samples.count, packets[packet % packets.count])
                packet += 1
                // An output-only graph should ignore upstream samples even when they are nonzero.
                render.samples.update(repeating: 0.99, count: count)
                render.process(count)
                result.samples.append(contentsOf: UnsafeBufferPointer(start: render.samples, count: count))
                let notes = render.parameters.notes
                try expect(notes.input == note && notes.upper == nil && notes.lower == nil,
                           "Hand telemetry reported a vocal harmony or incorrect MIDI pitch")
                let arrangement = render.parameters.arrangement
                if let root = arrangement.chordRoot { result.roots.insert(root) }
                result.followed = result.followed || arrangement.isFollowing
                result.bass = max(result.bass, arrangement.bassLevel)
                result.drums = max(result.drums, arrangement.beatLevel)
                result.strings = max(result.strings, arrangement.stringsLevel)
            }
        }
        return result
    }

    private static func renderVocal(rate: Double, packets: [Int]) throws -> (samples: [Float], voiced: Bool, harmonized: Bool) {
        let render = try RenderBuffer(rate: rate, capacity: packets.max()!) {
            $0.set(harmony: 0.60, tremolo: 0.10, rate: 5)
            $0.setVoicing(.diatonicPair(tonic: 0, minor: false))
        }
        let frameCount = Int(rate * 1.2)
        var output: [Float] = []
        output.reserveCapacity(frameCount)
        var voiced = false
        var harmonized = false
        var packet = 0
        while output.count < frameCount {
            let count = min(frameCount - output.count, packets[packet % packets.count])
            packet += 1
            for frame in 0..<count {
                let index = output.count + frame
                let time = Double(index) / rate
                let frequency = time < 0.60 ? 220.0 : hertz(60)
                let phase = 2 * Double.pi * frequency * time
                let value = (0.30..<0.38).contains(time) ? 0 : 0.34 * sin(phase) + 0.11 * sin(2 * phase)
                render.samples[frame] = index == 330 ? .nan : Float(value)
            }
            render.process(count)
            output.append(contentsOf: UnsafeBufferPointer(start: render.samples, count: count))
            voiced = voiced || render.parameters.notes.input != nil
            harmonized = harmonized || render.parameters.harmonyLevel > 0.008
        }
        return (output, voiced, harmonized)
    }

    private static func monitorRamp(rate: Double) throws {
        let blockSize = 1024
        let render = try RenderBuffer(rate: rate, capacity: blockSize) { $0.setMonitorGain(0.12) }
        render.samples.update(repeating: 0.7, count: blockSize)
        render.process(blockSize)
        let safeLevel: Float = 0.85 * 0.7 * 0.12
        try expect(abs(render.samples[blockSize - 1] - safeLevel) < 0.0001, "Unexpected speaker protection gain")
        render.parameters.setMonitorGain(0)
        render.samples.update(repeating: 0.7, count: blockSize)
        render.process(blockSize)
        let silence = (0..<blockSize).first { render.samples[$0] == 0 }
        try expect(silence.map { $0 < Int(rate * 0.004) + 2 } == true, "Monitor mute did not finish within 4 ms")
        try expect(render.samples[0] > 0 && render.samples[0] < safeLevel, "Monitor mute was not ramped")
        try expect(render.parameters.inputLevel > 0 && render.parameters.level < render.parameters.inputLevel,
                   "Monitor mute stopped input telemetry")
    }

    private static func estimateFrequency(_ samples: ArraySlice<Float>, rate: Double) throws -> Double {
        var crossings: [Double] = []
        for index in samples.indices.dropFirst() {
            let previous = samples[index - 1]
            let current = samples[index]
            if previous <= 0 && current > 0 {
                crossings.append(Double(index - 1) + Double(-previous / (current - previous)))
            }
        }
        guard crossings.count >= 2, let first = crossings.first, let last = crossings.last else {
            throw TestFailure("Signal did not contain enough whole periods to measure pitch")
        }
        return Double(crossings.count - 1) * rate / (last - first)
    }

    private static func peak(_ samples: [Float]) -> Float { samples.reduce(0) { max($0, abs($1)) } }

    private struct RenderBuffer {
        let parameters = VocalParameters()
        let dsp: VocalDSP
        let buffer: AVAudioPCMBuffer
        let samples: UnsafeMutablePointer<Float>

        init(rate: Double, capacity: Int, hand: Bool = false, setup: (VocalParameters) -> Void) throws {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)),
                  let samples = buffer.floatChannelData?[0] else { throw TestFailure("Could not allocate test audio buffer") }
            self.buffer = buffer
            self.samples = samples
            setup(parameters)
            dsp = VocalDSP(parameters: parameters, sampleRate: rate, channels: 1, maxFrames: capacity, handLead: hand)
        }

        func process(_ count: Int) {
            buffer.frameLength = AVAudioFrameCount(count)
            dsp.process(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), frames: count)
        }
    }
}
