import AVFoundation
import Foundation

enum SongTests {
    static func chords() throws {
        let rate = 22_050.0
        let section = Int(rate * 1.15)
        let sequence: [[Int]] = [[], [48, 60, 64, 67], [53, 60, 65, 69], [45, 57, 60, 64],
                                 [50, 57, 62, 65], [43, 59, 62, 67], [47, 59, 62, 65], []]
        let expected: [String?] = [nil, "C", "F", "Am", "Dm", "G", "Bdim", nil]
        var random = Noise()
        for detune in [0.0, 0.33, -0.36] {
            let signal = sequence.flatMap { notes -> [Float] in
                let pitches = notes.map { hertz(Double($0) + detune) }
                return (0..<section).map { frame in
                    guard !notes.isEmpty else { return 0 }
                    let time = Double(frame) / rate
                    let envelope = min(1, time / 0.027, Double(section - frame) / (rate * 0.042))
                    var mix = 0.0
                    for (index, pitch) in pitches.enumerated() {
                        let phase = time * pitch * 2 * Double.pi + Double(index) * 0.78
                        let tone = sin(phase) + 0.55 * sin(phase * 2) + 0.36 * sin(phase * 3)
                            + 0.32 * sin(phase * 4) + 0.23 * sin(phase * 5)
                        mix += tone * (index == 0 ? 0.18 : 0.11)
                    }
                    return Float(mix * envelope) + random.next() * 0.015
                }
            }
            let result = try SongChordAnalyzer.analyze(samples: signal, sampleRate: rate, cancelled: { false })
            let names = result.map { $0.chord?.name }
            try expect(names == expected, "Incorrect progression at \(detune) semitone detune: \(names)")
            for (index, frame) in result.enumerated() {
                let expectedTime = Double(index * section) / rate
                try expect(abs(frame.time - expectedTime) < 0.23, "Chord boundary shifted from \(expectedTime) s to \(frame.time) s")
            }
        }
        let tone: [Float] = (0..<Int(rate)).map { index in
            let phase = Double(index) * 2 * Double.pi * hertz(52) / rate
            var sample = 0.0
            for harmonic in 1...8 {
                let partial = Double(harmonic)
                sample += sin(partial * phase) / partial
            }
            return Float(sample * 0.28)
        }
        let noise = tone.map { _ in random.next() * 0.25 }
        for samples in [tone, noise] {
            let result = try SongChordAnalyzer.analyze(samples: samples, sampleRate: rate, cancelled: { false })
            try expect(result.count == 1 && result.first?.chord == nil, "Unaccompanied tone or noise was labeled as a chord")
        }
        try expectCancellation {
            _ = try SongChordAnalyzer.analyze(samples: tone, sampleRate: rate, cancelled: { true })
        }
    }

    static func melody() throws {
        let rate = 22_050.0
        let notes: [Int?] = [62, 65, 69, nil, 64, 67, 71, 73, 57, 60, 64]
        let backing = [[48, 52, 55], [50, 53, 57], [53, 57, 60], [48, 52, 55], [45, 48, 52]]
        let beatLength = 0.4
        let frameCount = Int(Double(notes.count) * beatLength * rate)
        var phase = 0.0
        var lead: [Float] = []
        var mix: [Float] = []
        for index in 0..<frameCount {
            let time = Double(index) / rate
            let beat = Int(time / beatLength)
            let offset = time - Double(beat) * beatLength
            let envelope = min(1, offset / 0.02, (beatLength - offset) / 0.025)
            var voice = 0.0
            if let note = notes[beat] {
                let vibrato = 0.095 * sin(2 * .pi * time * 5.7)
                phase += 2 * .pi * hertz(Double(note) + vibrato) / rate
                let partials = [0.47, 0.76, 0.52, 0.38, 0.23, 0.24, 0.18, 0.11]
                voice = partials.enumerated().reduce(0) {
                    $0 + $1.element * sin(phase * Double($1.offset + 1))
                }
            }
            var chords = 0.0
            for (position, pitch) in backing[beat % backing.count].enumerated() {
                let angle = 2 * Double.pi * time * hertz(Double(pitch))
                let tone = sin(angle) + 0.35 * sin(2 * angle) + 0.18 * sin(3 * angle) + 0.09 * sin(5 * angle)
                chords += (position == 0 ? 0.19 : 0.12) * tone
            }
            lead.append(Float(0.34 * voice * envelope))
            mix.append(Float((0.30 * voice + chords) * envelope))
        }
        for (samples, isolated) in [(lead, true), (mix, false)] {
            let result = try SongMelodyTracker.analyze(samples: samples, sampleRate: rate, isolated: isolated, cancelled: { false })
            let stable = result.compactMap { frame -> (expected: Int, midi: Double?)? in
                let beat = min(notes.count - 1, Int(frame.time / beatLength))
                let offset = frame.time - Double(beat) * beatLength
                guard (0.10..<0.30).contains(offset), let note = notes[beat] else { return nil }
                return (note, frame.midi)
            }
            let correct = stable.filter { point in point.midi.map { abs($0 - Double(point.expected)) < 0.45 } ?? false }.count
            try expect(!stable.isEmpty && correct >= 9 * stable.count / 10,
                       "Tracked \(correct)/\(stable.count) stable melody frames with isolated=\(isolated)")
            if isolated {
                let rest = result.filter { (1.33..<1.47).contains($0.time) }
                try expect(!rest.isEmpty && rest.allSatisfy { $0.midi == nil }, "The isolated melody filled a rest with pitch")
            }
        }
        var noise = Noise()
        let silence = [Float](repeating: 0, count: Int(rate))
        for samples in [silence, silence.map({ _ in noise.next() * 0.10 })] {
            let result = try SongMelodyTracker.analyze(samples: samples, sampleRate: rate, isolated: false, cancelled: { false })
            try expect(!result.isEmpty && result.allSatisfy { $0.midi == nil }, "Silence or noise reported a melody")
        }
        try expectCancellation {
            _ = try SongMelodyTracker.analyze(samples: mix, sampleRate: rate, isolated: false, cancelled: { true })
        }
    }

    static func pipeline(resources: URL) throws {
        let source = resources.appendingPathComponent("Demo Song.wav")
        let vocal = resources.appendingPathComponent("Demo Lead.wav")
        let backing = resources.appendingPathComponent("Demo Backing.wav")
        let original = try inspect(source)
        let lead = try inspect(vocal)
        let bed = try inspect(backing)
        try expect(original.frames > 0 && original.frames == lead.frames && original.frames == bed.frames,
                   "Demo tracks must stay sample aligned")
        try expect(lead.channels == 1 && original.channels == 2 && bed.channels == 2,
                   "Incorrect demo track layout")
        try expect([original, lead, bed].allSatisfy { $0.rate == 44_100 && $0.peak > 0.015 && $0.peak < 1 },
                   "A demo track is silent, clipped, or at the wrong sample rate")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gesture-tests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mixExport = directory.appendingPathComponent("mix.wav")
        let harmonyExport = directory.appendingPathComponent("harmonies.wav")
        for stem in [nil, vocal] as [URL?] {
            var steps: [SongProcessingStep] = []
            let song = try SongAudio.process(file: source, vocalStem: stem) { steps.append($0) }
            try expect(steps == [.reading, .chords, .melody, .rendering], "Unexpected import progress order")
            try expect(song.frameCount == original.frames && song.usesVocalStem == (stem != nil), "Wrong imported frame count or stem mode")
            try expect(song.hasHarmony && song.melody.count == song.notes.count, "Missing generated harmonies or timeline")
            let activeChords = Set(song.chords.compactMap(\.chord?.name))
            try expect(activeChords.count >= 3, "Demo chords collapsed to \(activeChords.sorted())")
            var voiced = 0
            for event in song.notes {
                guard let upper = event.upper, let lower = event.lower else { continue }
                voiced += 1
                guard let chord = song.chords.last(where: { $0.time <= event.time })?.chord else {
                    throw TestFailure("Harmony sounded without an active chord")
                }
                let actual = [upper, lower].map { Int($0.rounded()) % 12 }
                try expect(actual[0] != actual[1] && Set(actual).isSubset(of: chord.pitchClasses),
                           "Harmony \(actual) fell outside \(chord.name) at \(event.time) s")
            }
            try expect(voiced > song.notes.count / 5, "Too few chord-aware harmony frames: \(voiced)/\(song.notes.count)")

            for (destination, harmonyOnly) in [(mixExport, false), (harmonyExport, true)] {
                try SongAudio.export(song, to: destination, harmonyOnly: harmonyOnly, originalGain: 0.8, harmonyGain: 0.5)
                let exported = try inspect(destination)
                try expect(exported.frames == song.frameCount && exported.channels == (harmonyOnly ? 1 : 2),
                           "WAV export changed the frame count or channel layout")
                try expect(exported.bits == 16 && exported.rate == 44_100 && (0.012..<1).contains(exported.peak),
                           "WAV export was clipped, silent, or encoded unexpectedly")
            }
        }

        let shortStem = directory.appendingPathComponent("short-stem.wav")
        try writeSilence(to: shortStem, rate: 48_000, frames: 48_000)
        do {
            _ = try SongAudio.process(file: source, vocalStem: shortStem, progress: { _ in })
            throw TestFailure("A mismatched vocal stem was accepted")
        } catch let error as SongError {
            try expect(error.localizedDescription.contains("same length"), "Unexpected stem mismatch message")
        }
        let silent = try SongAudio.process(file: shortStem, vocalStem: nil, progress: { _ in })
        try expect(abs(silent.frameCount - 44_100) <= 1 && !silent.hasHarmony,
                   "48 kHz input did not resample cleanly to 44.1 kHz silence")
        try SongAudio.export(silent, to: mixExport, harmonyOnly: false, originalGain: 1, harmonyGain: 1)
        let replacement = try inspect(mixExport)
        try expect(replacement.frames == silent.frameCount && replacement.peak == 0,
                   "Replacing an existing WAV left its previous samples behind")
    }

    private struct AudioFileInfo {
        let frames: Int
        let channels: Int
        let rate: Double
        let bits: UInt32
        let peak: Float
    }

    private static func inspect(_ url: URL) throws -> AudioFileInfo {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192), let data = buffer.floatChannelData else {
            throw TestFailure("Could not allocate a reading buffer for \(url.lastPathComponent)")
        }
        var framesRead = 0
        var peak: Float = 0
        while framesRead < Int(file.length) {
            try file.read(into: buffer)
            let count = Int(buffer.frameLength)
            try expect(count > 0, "Unexpected EOF in \(url.lastPathComponent)")
            for channel in 0..<Int(format.channelCount) {
                for frame in 0..<count {
                    let sample = data[channel][frame]
                    try expect(sample.isFinite, "Nonfinite sample in \(url.lastPathComponent)")
                    peak = max(peak, abs(sample))
                }
            }
            framesRead += count
        }
        return AudioFileInfo(frames: framesRead, channels: Int(format.channelCount), rate: format.sampleRate,
                             bits: file.fileFormat.streamDescription.pointee.mBitsPerChannel, peak: peak)
    }

    private static func writeSilence(to url: URL, rate: Double, frames: Int) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0] else { throw TestFailure("Could not allocate silence fixture") }
        buffer.frameLength = AVAudioFrameCount(frames)
        samples.update(repeating: 0, count: frames)
        let writer = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                     interleaved: false)
        try writer.write(from: buffer)
    }

    private struct Noise {
        private var state: UInt64 = 92_773

        mutating func next() -> Float {
            state = 2_862_933_555_777_941_757 &* state &+ 3_037_000_493
            return Float(state >> 35) / Float(1 << 28) - 1
        }
    }
}
