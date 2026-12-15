import AVFoundation
import Foundation

enum SongProcessingStep: String {
    case reading = "Reading audio…"
    case chords = "Finding chord changes…"
    case melody = "Tracking the melody…"
    case rendering = "Building harmonies…"
}

final class ProcessedSong: @unchecked Sendable {
    let folder: URL
    let original: URL
    let harmony: URL
    let name: String
    let frameCount: Int
    let chords: [SongChordFrame]
    let melody: [SongMelodyFrame]
    let notes: [SongHarmonyNoteFrame]
    let waveform: [Float]
    let harmonyWaveform: [Float]
    let hasHarmony: Bool
    let usesVocalStem: Bool

    var duration: Double { Double(frameCount) / SongAudio.sampleRate }

    init(folder: URL, original: URL, harmony: URL, name: String, frameCount: Int, chords: [SongChordFrame],
         melody: [SongMelodyFrame], notes: [SongHarmonyNoteFrame],
         waveform: [Float], harmonyWaveform: [Float], hasHarmony: Bool, usesVocalStem: Bool) {
        self.folder = folder
        self.original = original
        self.harmony = harmony
        self.name = name
        self.frameCount = frameCount
        self.chords = chords
        self.melody = melody
        self.notes = notes
        self.waveform = waveform
        self.harmonyWaveform = harmonyWaveform
        self.hasHarmony = hasHarmony
        self.usesVocalStem = usesVocalStem
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

enum SongAudio {
    static let sampleRate = 44_100.0
    static let analysisRate = sampleRate / 2
    private static let chunkFrames: AVAudioFrameCount = 16_384
    private static let waveformBins = 2_400

    static func process(file: URL, vocalStem: URL?, progress: (SongProcessingStep) -> Void) throws -> ProcessedSong {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GestureStudio-\(UUID())",
                                                                                   isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            progress(.reading)
            let originalURL = folder.appendingPathComponent("Song.wav")
            let harmonyURL = folder.appendingPathComponent("Harmonies.wav")
            let mix = try decode(file, canonicalURL: originalURL, keepFullRate: false)
            let stem = try vocalStem.map { try decode($0, canonicalURL: nil, keepFullRate: true) }
            if let stem, abs(stem.frameCount - mix.frameCount) > Int(sampleRate * 2) {
                throw SongError.problem("The vocal stem should start at the same time and have the same length as the song.")
            }
            progress(.chords)
            let chords = try SongChordAnalyzer.analyze(samples: mix.analysis, sampleRate: analysisRate,
                                                       cancelled: { Task.isCancelled })
            progress(.melody)
            let melody = try SongMelodyTracker.analyze(samples: stem?.analysis ?? mix.analysis,
                                                      sampleRate: analysisRate, isolated: stem != nil,
                                                      cancelled: { Task.isCancelled })
            progress(.rendering)
            let notes = try SongHarmonyRenderer.plan(chords: chords, melody: melody, cancelled: { Task.isCancelled })
            let harmony = try SongHarmonyRenderer.render(chords: chords, melody: melody, leadStem: stem?.fullRate,
                                                         sampleRate: sampleRate, frameCount: mix.frameCount,
                                                         plan: notes,
                                                         cancelled: { Task.isCancelled })
            guard harmony.count == mix.frameCount else {
                throw SongError.problem("The generated track did not match the length of the song.")
            }
            let harmonyWaveform = try writeHarmony(harmony, to: harmonyURL)
            try Task.checkCancellation()
            return ProcessedSong(folder: folder, original: originalURL, harmony: harmonyURL,
                                 name: file.deletingPathExtension().lastPathComponent,
                                 frameCount: mix.frameCount, chords: chords, melody: melody, notes: notes,
                                 waveform: mix.waveform,
                                 harmonyWaveform: harmonyWaveform, hasHarmony: harmonyWaveform.contains { $0 > 0.002 },
                                 usesVocalStem: stem != nil)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private struct DecodedTrack {
        var frameCount = 0
        var analysis: [Float] = []
        var fullRate: [Float] = []
        var waveform = [Float](repeating: 0, count: waveformBins)
    }

    private static func readFile(_ url: URL) throws -> AVAudioFile {
        try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    private static func decode(_ url: URL, canonicalURL: URL?, keepFullRate: Bool) throws -> DecodedTrack {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let file: AVAudioFile
        do { file = try readFile(url) }
        catch { throw SongError.problem("Couldn’t read \(url.lastPathComponent). Choose an unprotected audio file.") }
        let input = file.processingFormat
        guard file.length > 0, input.sampleRate > 0, input.channelCount > 0 else {
            throw SongError.problem("The file has no readable audio.")
        }
        let estimate = ceil(Double(file.length) * sampleRate / input.sampleRate)
        // The analyzer holds mono working buffers. Bound their allocation to the machine's RAM.
        let memoryBudget = Double(ProcessInfo.processInfo.physicalMemory) / 12
        guard estimate.isFinite, estimate < Double(UInt32.max) / 8, estimate * 20 < memoryBudget else {
            throw SongError.problem("This file is too long to analyze with the available memory. Try a shorter section.")
        }
        let estimatedFrames = max(1, Int(estimate))
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: min(2, input.channelCount)),
              let incoming = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: chunkFrames) else {
            throw SongError.problem("The song uses an unsupported audio format.")
        }
        let output = try canonicalURL.map { try floatWriter($0, format: pcm) }
        var track = DecodedTrack()
        track.analysis.reserveCapacity(estimatedFrames / 2 + 1)
        if keepFullRate { track.fullRate.reserveCapacity(estimatedFrames) }
        var twoBack: Float = 0
        var oneBack: Float = 0

        func consume(_ buffer: AVAudioPCMBuffer) throws {
            try Task.checkCancellation()
            let count = Int(buffer.frameLength)
            guard count > 0, let channels = buffer.floatChannelData else { return }
            let first = channels[0]
            let second = pcm.channelCount > 1 ? channels[1] : first
            for index in 0..<count {
                let left = first[index].isFinite ? first[index] : 0
                let right = second[index].isFinite ? second[index] : 0
                first[index] = left
                second[index] = right
                let mid = 0.5 * (left + right)
                let frame = track.frameCount + index
                if frame.isMultiple(of: 2) {
                    track.analysis.append(0.25 * (twoBack + mid) + 0.5 * oneBack)
                }
                twoBack = oneBack
                oneBack = mid
                if keepFullRate { track.fullRate.append(mid) }
                let bin = min(waveformBins - 1, frame * waveformBins / estimatedFrames)
                track.waveform[bin] = max(track.waveform[bin], abs(left), abs(right))
            }
            if let output { try output.write(from: buffer) }
            track.frameCount += count
        }

        if input == pcm {
            while file.framePosition < file.length {
                try file.read(into: incoming)
                guard incoming.frameLength > 0 else { break }
                try consume(incoming)
            }
        } else {
            guard let converter = AVAudioConverter(from: input, to: pcm),
                  let outgoing = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: chunkFrames) else {
                throw SongError.problem("Couldn’t convert the audio format.")
            }
            converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            var stopped = false
            var inputError: Error?
            while !stopped {
                try Task.checkCancellation()
                outgoing.frameLength = 0
                var error: NSError?
                let status = converter.convert(to: outgoing, error: &error) { requested, state in
                    if inputError != nil || file.framePosition >= file.length {
                        state.pointee = .endOfStream
                        return nil
                    }
                    do {
                        try file.read(into: incoming, frameCount: min(requested, incoming.frameCapacity))
                    } catch {
                        inputError = error
                        state.pointee = .endOfStream
                        return nil
                    }
                    state.pointee = incoming.frameLength > 0 ? .haveData : .endOfStream
                    return incoming.frameLength > 0 ? incoming : nil
                }
                if let inputError { throw inputError }
                if let error { throw error }
                switch status {
                case .haveData, .inputRanDry:
                    try consume(outgoing)
                    stopped = outgoing.frameLength == 0 && file.framePosition >= file.length
                case .endOfStream:
                    try consume(outgoing)
                    stopped = true
                case .error:
                    throw SongError.problem("The song’s audio could not be decoded.")
                @unknown default:
                    throw SongError.problem("The audio converter returned an unknown result.")
                }
            }
        }
        guard track.frameCount >= Int(sampleRate / 8) else {
            throw SongError.problem("The audio file is too short to find a chord and melody.")
        }
        return track
    }

    private static func writeHarmony(_ samples: [Float], to url: URL) throws -> [Float] {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames),
              let channel = buffer.floatChannelData?[0] else { throw SongError.problem("Couldn’t create a harmony track.") }
        let file = try floatWriter(url, format: format)
        var waveform = [Float](repeating: 0, count: waveformBins)
        for start in stride(from: 0, to: samples.count, by: Int(chunkFrames)) {
            try Task.checkCancellation()
            let count = min(Int(chunkFrames), samples.count - start)
            for index in 0..<count {
                let sample = samples[start + index]
                channel[index] = sample.isFinite ? sample : 0
                let bin = (start + index) * waveformBins / samples.count
                waveform[bin] = max(waveform[bin], abs(channel[index]))
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
        }
        return waveform
    }

    private static func floatWriter(_ url: URL, format: AVAudioFormat) throws -> AVAudioFile {
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        return try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                               interleaved: false)
    }

    static func export(_ song: ProcessedSong, to destination: URL, harmonyOnly: Bool, originalGain: Float,
                       harmonyGain: Float) throws {
        let accessed = destination.startAccessingSecurityScopedResource()
        defer { if accessed { destination.stopAccessingSecurityScopedResource() } }
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".gesture-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: stage) }
        try writeExport(song, to: stage, harmonyOnly: harmonyOnly, originalGain: originalGain, harmonyGain: harmonyGain)
        try Task.checkCancellation()
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: stage)
        } else {
            try fileManager.moveItem(at: stage, to: destination)
        }
    }

    private static func writeExport(_ song: ProcessedSong, to destination: URL, harmonyOnly: Bool, originalGain: Float,
                                    harmonyGain: Float) throws {
        let original = try readFile(song.original)
        let harmony = try readFile(song.harmony)
        let targetChannels = harmonyOnly ? 1 : original.processingFormat.channelCount
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: targetChannels),
              let mix = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: chunkFrames),
              let originalBuffer = AVAudioPCMBuffer(pcmFormat: original.processingFormat, frameCapacity: chunkFrames),
              let harmonyBuffer = AVAudioPCMBuffer(pcmFormat: harmony.processingFormat, frameCapacity: chunkFrames),
              let mixed = mix.floatChannelData,
              let dry = originalBuffer.floatChannelData,
              let voices = harmonyBuffer.floatChannelData?[0] else { throw SongError.problem("Couldn’t prepare the WAV.") }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: targetChannels, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ]
        let writer = try AVAudioFile(forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32,
                                     interleaved: false)
        var framesWritten = 0
        while framesWritten < song.frameCount {
            try Task.checkCancellation()
            let requested = AVAudioFrameCount(min(Int(chunkFrames), song.frameCount - framesWritten))
            try harmony.read(into: harmonyBuffer, frameCount: requested)
            // A successful AVAudioFile read can return a partial block before EOF.
            var count = harmonyBuffer.frameLength
            if !harmonyOnly && count > 0 {
                try original.read(into: originalBuffer, frameCount: count)
                if originalBuffer.frameLength < count {
                    count = originalBuffer.frameLength
                    harmony.framePosition = AVAudioFramePosition(framesWritten) + AVAudioFramePosition(count)
                }
            }
            guard count > 0 else {
                throw SongError.problem("A temporary audio track ended early. Rebuild the harmonies and try again.")
            }
            for channel in 0..<Int(targetChannels) {
                for index in 0..<Int(count) {
                    let voice = voices[index]
                    let sample = harmonyOnly ? voice : dry[channel][index] * originalGain + voice * harmonyGain
                    mixed[channel][index] = max(-0.999, min(0.999, sample))
                }
            }
            mix.frameLength = count
            try writer.write(from: mix)
            framesWritten += Int(count)
        }
    }
}

enum SongError: LocalizedError {
    case problem(String)

    var errorDescription: String? {
        switch self { case .problem(let message): message }
    }
}
