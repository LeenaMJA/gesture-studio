import Foundation

struct LiveArrangementSnapshot: Equatable {
    let chordRoot: Int?
    let chordMinor: Bool
    let chordMask: UInt16?
    let beat: Int
    let bassLevel: Float
    let keysLevel: Float
    let beatLevel: Float
    let isFollowing: Bool
    let beatProgress: Float
    var stringsLevel: Float = 0
    var replyLevel: Float = 0
    var replyNote: Int? = nil

    static var idle: Self {
        Self(chordRoot: nil, chordMinor: false, chordMask: nil, beat: 0,
             bassLevel: 0, keysLevel: 0, beatLevel: 0, isFollowing: false, beatProgress: 0)
    }
}

/// The audio render thread owns the band, its shared beat, and its short melody memory.
final class LiveArrangement {
    private struct Chord: Equatable {
        let root: Int
        let minor: Bool

        var mask: UInt16 {
            let third = (root + (minor ? 3 : 4)) % 12
            let fifth = (root + 7) % 12
            return (1 << root) | (1 << third) | (1 << fifth)
        }
    }

    private struct Degree {
        let root: Int
        let minor: Bool
    }

    private struct Oscillator {
        var phase = 0.0
        var speed = 0.0

        mutating func sample(from table: [Float]) -> Float {
            let value = LiveArrangement.sample(table, phase: phase)
            phase += speed
            if phase >= 1 { phase -= 1 }
            return value
        }
    }

    private struct Triad {
        var first = Oscillator()
        var second = Oscillator()
        var third = Oscillator()

        mutating func sample(from table: [Float]) -> Float {
            0.40 * first.sample(from: table) + 0.33 * second.sample(from: table) + 0.27 * third.sample(from: table)
        }
    }

    private static let tableSize = 1024
    // Prefer the tonic and common supporting chords when several chords fit the same note.
    private let majorDegrees: [Degree] = [
        Degree(root: 0, minor: false), Degree(root: 5, minor: false),
        Degree(root: 7, minor: false), Degree(root: 9, minor: true),
        Degree(root: 2, minor: true), Degree(root: 4, minor: true)
    ]
    private let minorDegrees: [Degree] = [
        Degree(root: 0, minor: true), Degree(root: 5, minor: true),
        Degree(root: 7, minor: true), Degree(root: 8, minor: false),
        Degree(root: 3, minor: false), Degree(root: 10, minor: false)
    ]

    private let samplesPerSecond: Double
    private let noteHoldFrames: Int
    private let chordMotionFrames: Int
    private let chordHoldFrames: Int
    private let replyDelayFrames: Int
    private let silenceHoldFrames: Int
    private let attack: Float
    private let release: Float
    private let meterStep: Float
    private let chordStep: Float
    private let bassStep: Double
    private let noteAttack: Float
    private let bassDecay: Float
    private let keysDecay: Float
    private let keysWave: [Float]
    private let bassWave: [Float]
    private let drums: ConductorDrums
    private let strings: ConductorStrings
    private let reply: ConductorReply

    private var enabled = false
    private var tonic = 0
    private var minor = false
    private var phaseStep: Double
    private var incomingNote: Int?
    private var pitchFrames = 0
    private var resolvedPitch = false
    private var silentFrames = 0
    private var proposedChord: Chord?
    private var chord: Chord?

    private var running = false
    private var beat = 0
    private var bar = 0
    private var phase = 0.0
    private var subdivision = 0
    private var chordFrames = 0
    private var voicedPulses = 0
    private var phraseGain: Float = 0
    private var keys = Triad()
    private var previousKeys = Triad()
    private var blend: Float = 1
    private var bass = Oscillator()
    private var bassTarget = 0.0
    private var keysEnvelope: Float = 0
    private var bassEnvelope: Float = 0
    private var keysTarget: Float = 0
    private var bassHit: Float = 0
    private var motif = [0, 0, 0, 0]
    private var motifEnd = 0
    private var motifCount = 0
    private var repliesPlayed = 0
    private var nextReplyAt = 0
    private var performingReply: Int?
    private var keysMeter: Float = 0
    private var bassMeter: Float = 0
    private var beatMeter: Float = 0
    private var stringsMeter: Float = 0
    private var replyMeter: Float = 0

    init(sampleRate: Double) {
        let rate = sampleRate.isFinite && (8_000...384_000).contains(sampleRate) ? sampleRate : 48_000
        samplesPerSecond = rate
        phaseStep = 92 / (60 * rate)
        noteHoldFrames = Int(0.048 * rate)
        // Start the band quickly, then require a stronger cue to change its harmony.
        chordMotionFrames = Int(0.13 * rate)
        chordHoldFrames = Int(0.25 * rate)
        replyDelayFrames = Int(0.235 * rate)
        silenceHoldFrames = Int(1.52 * rate)
        attack = Float(1 - exp(-1 / (0.023 * rate)))
        release = Float(1 - exp(-1 / (0.046 * rate)))
        meterStep = Float(1 - exp(-1 / (0.047 * rate)))
        chordStep = Float(1 / (0.043 * rate))
        bassStep = 1 - exp(-1 / (0.010 * rate))
        noteAttack = Float(1 - exp(-1 / (0.006 * rate)))
        bassDecay = Float(exp(-1 / (0.29 * rate)))
        keysDecay = Float(exp(-1 / (0.22 * rate)))
        keysWave = Self.wave { (sin($0) + 0.19 * sin(2 * $0) - 0.075 * sin(3 * $0) + 0.033 * sin(5 * $0)) / 1.30 }
        bassWave = Self.wave { (sin($0) + 0.26 * sin(2 * $0) + 0.13 * sin(3 * $0)) / 1.39 }
        drums = ConductorDrums(sampleRate: rate)
        strings = ConductorStrings(sampleRate: rate)
        reply = ConductorReply(sampleRate: rate)
    }

    var currentChordMask: UInt16? {
        enabled && running ? chord?.mask : nil
    }

    var hasTail: Bool {
        running || phraseGain > 0
    }

    var snapshot: LiveArrangementSnapshot {
        guard hasTail else { return .idle }
        return LiveArrangementSnapshot(
            chordRoot: enabled && running ? chord?.root : nil,
            chordMinor: enabled && running && chord?.minor == true,
            chordMask: currentChordMask,
            beat: running ? beat : 0,
            bassLevel: min(1, bassMeter * 14),
            keysLevel: min(1, keysMeter * 18),
            beatLevel: min(1, beatMeter * 24),
            isFollowing: running && incomingNote != nil && proposedChord != nil,
            beatProgress: running ? Float(phase) : 0,
            stringsLevel: min(1, stringsMeter * 25),
            replyLevel: min(1, replyMeter * 24),
            replyNote: replyMeter > 0.0006 ? performingReply : nil
        )
    }

    func update(note: Int?, enabled: Bool, tonic: Int, minor: Bool, tempo: Float) {
        guard enabled else {
            if self.enabled {
                self.enabled = false
                running = false
                incomingNote = nil
                proposedChord = nil
                resolvedPitch = false
                pitchFrames = 0
                reply.release()
            }
            return
        }
        let nextTonic = (tonic % 12 + 12) % 12
        let nextNote = note.flatMap { (28...99).contains($0) ? $0 : nil }
        if incomingNote != nextNote {
            if nextNote == nil {
                repliesPlayed = 0
                nextReplyAt = replyDelayFrames
            } else if incomingNote == nil {
                reply.release()
            }
        }
        if !self.enabled || self.tonic != nextTonic || self.minor != minor || incomingNote != nextNote {
            incomingNote = nextNote
            proposedChord = nil
            resolvedPitch = false
            pitchFrames = 0
        }
        self.enabled = true
        self.tonic = nextTonic
        self.minor = minor
        let bpm = tempo.isFinite ? min(160, max(52, tempo)) : 92
        phaseStep = Double(bpm) / (60 * samplesPerSecond)
    }

    func nextSample() -> Float {
        if enabled {
            trackMelody()
        }
        if running {
            advanceBeat()
        }
        if !running && phraseGain == 0 { return 0 }

        let target: Float = running ? 1 : 0
        phraseGain += (target - phraseGain) * (running ? attack : release)
        if !running && phraseGain < 0.0002 {
            reset()
            return 0
        }

        var keysSignal = keys.sample(from: keysWave)
        if blend < 1 {
            let trailing = previousKeys.sample(from: keysWave)
            keysSignal = trailing + blend * (keysSignal - trailing)
            blend = min(1, blend + chordStep)
        }
        keysEnvelope += (keysTarget - keysEnvelope) * noteAttack
        bassEnvelope += (bassHit - bassEnvelope) * noteAttack
        keysTarget *= keysDecay
        bassHit *= bassDecay
        bass.speed += (bassTarget - bass.speed) * bassStep

        let keysOutput = 0.070 * keysSignal * (0.58 + 0.42 * keysEnvelope) * phraseGain
        let bassOutput = 0.104 * bass.sample(from: bassWave) * (0.08 + 0.92 * bassEnvelope) * phraseGain
        let beatOutput = 0.60 * drums.nextSample() * phraseGain
        let stringsOutput = 0.50 * strings.nextSample(level: running ? 0.23 + 0.28 * density : 0) * phraseGain
        let replyOutput = 0.39 * reply.nextSample() * phraseGain

        keysMeter += (abs(keysOutput) - keysMeter) * meterStep
        bassMeter += (abs(bassOutput) - bassMeter) * meterStep
        beatMeter += (abs(beatOutput) - beatMeter) * meterStep
        stringsMeter += (abs(stringsOutput) - stringsMeter) * meterStep
        replyMeter += (abs(replyOutput) - replyMeter) * meterStep
        return keysOutput + bassOutput + beatOutput + stringsOutput + replyOutput
    }

    private var density: Float { 0.16 + Float(voicedPulses) * 0.0045 }

    private func trackMelody() {
        guard let incomingNote else {
            if running {
                silentFrames += 1
                if silentFrames >= silenceHoldFrames {
                    running = false
                    motifCount = 0
                    voicedPulses = 0
                    reply.release()
                }
            }
            return
        }
        silentFrames = 0
        if pitchFrames < chordMotionFrames {
            pitchFrames += 1
        }
        if !resolvedPitch, pitchFrames >= noteHoldFrames {
            remember(incomingNote)
            proposedChord = chooseChord(for: incomingNote % 12)
            resolvedPitch = true
        }
        if !running, let proposedChord {
            applyChord(proposedChord)
            running = true
            phase = 0
            beat = 1
            bar = 0
            subdivision = 0
            playPulse()
        }
    }

    private func remember(_ note: Int) {
        let last = (motifEnd + motif.count - 1) % motif.count
        if motifCount > 0 && motif[last] == note { return }
        motif[motifEnd] = note
        motifEnd = (motifEnd + 1) % motif.count
        motifCount = min(motif.count, motifCount + 1)
    }

    private func chooseChord(for pitch: Int) -> Chord? {
        let degrees = minor ? minorDegrees : majorDegrees
        let noteMask = UInt16(1) << pitch
        var firstMatch: Chord?
        for degree in degrees {
            let candidate = Chord(root: (tonic + degree.root) % 12, minor: degree.minor)
            guard candidate.mask & noteMask != 0 else { continue }
            if candidate == chord { return candidate }
            if firstMatch == nil { firstMatch = candidate }
        }
        return firstMatch
    }

    private func advanceBeat() {
        if chordFrames < chordHoldFrames { chordFrames += 1 }
        phase += phaseStep
        if phase >= 1 {
            phase -= 1
            subdivision = 0
            if beat == 4 {
                beat = 1
                bar = (bar + 1) % 1024
            } else {
                beat += 1
            }
            playPulse(chordChanged: preparePendingChord())
        } else if subdivision < 3, phase >= Double(subdivision + 1) * 0.25 {
            subdivision += 1
            playPulse(chordChanged: subdivision == 2 && preparePendingChord())
        }
    }

    private func preparePendingChord() -> Bool {
        guard chordFrames >= chordHoldFrames, pitchFrames >= chordMotionFrames,
              let proposedChord, proposedChord != chord else { return false }
        applyChord(proposedChord)
        return true
    }

    private func applyChord(_ chord: Chord) {
        if self.chord != nil && phraseGain > 0 {
            previousKeys = keys
            blend = 0
        }
        self.chord = chord
        chordFrames = 0
        let root = 48 + chord.root
        let third = root + (chord.minor ? 3 : 4)
        let fifth = root + 7
        // Keep the chord compact and below most sung notes.
        let bassNote = root > 54 ? root - 12 : root
        keys.first.speed = frequency(bassNote + 12) / samplesPerSecond
        keys.second.speed = frequency(third > 63 ? third - 12 : third) / samplesPerSecond
        keys.third.speed = frequency(fifth > 64 ? fifth - 12 : fifth) / samplesPerSecond
        strings.setChord(root: chord.root, minor: chord.minor)
    }

    private func playPulse(chordChanged: Bool = false) {
        guard let chord else { return }
        if incomingNote != nil { voicedPulses = min(voicedPulses + 1, 40) }
        let step = 4 * (beat - 1) + subdivision
        drums.trigger(step: step, bar: bar, density: density)
        let root = (chord.root <= 7 ? 36 : 24) + chord.root
        if chordChanged {
            keysTarget = subdivision == 0 ? 0.84 : 0.66
            hitBass(root, strength: subdivision == 0 ? 0.76 : 0.54)
        } else if subdivision == 0 {
            keysTarget = beat.isMultiple(of: 2) ? 0.46 : 0.86
            switch beat {
            case 1: hitBass(root, strength: 0.88)
            case 3: hitBass(root, strength: 0.71)
            case 4 where bar.isMultiple(of: 2): hitBass(root + 7, strength: 0.49)
            default: break
            }
        }
        playReplyIfReady(over: chord)
    }

    private func hitBass(_ note: Int, strength: Float) {
        bassTarget = frequency(note) / samplesPerSecond
        if bass.speed == 0 { bass.speed = bassTarget }
        bassHit = strength
    }

    private func playReplyIfReady(over chord: Chord) {
        guard incomingNote == nil, silentFrames >= nextReplyAt, motifCount >= 2, repliesPlayed < 2 else { return }
        let first = (motifEnd + motif.count - 2) % motif.count
        let anchor = motif[(first + repliesPlayed) % motif.count]
        let note = replyPitch(near: anchor, chord: chord, avoid: performingReply)
        performingReply = note
        reply.trigger(note: note, accent: repliesPlayed == 0 ? 0.72 : 0.54)
        repliesPlayed += 1
        nextReplyAt = silentFrames + Int(max(0.5 / phaseStep, 0.24 * samplesPerSecond))
    }

    private func replyPitch(near anchor: Int, chord: Chord, avoid: Int?) -> Int {
        var reference = anchor
        while reference < 57 { reference += 12 }
        while reference > 77 { reference -= 12 }
        let allowed = chord.mask
        var best = reference
        var bestCost = Int.max
        for pitch in max(55, reference - 6)...min(80, reference + 6) {
            guard allowed & (UInt16(1) << (pitch % 12)) != 0 else { continue }
            // Keep the sung contour when possible, but avoid pressing the same key twice.
            let cost = abs(reference - pitch) + (pitch == avoid ? 4 : 0)
            if cost < bestCost {
                best = pitch
                bestCost = cost
            }
        }
        return best
    }

    private func reset() {
        chord = nil
        phraseGain = 0
        beat = 0
        bar = 0
        phase = 0
        subdivision = 0
        chordFrames = 0
        voicedPulses = 0
        blend = 1
        bassEnvelope = 0
        keysEnvelope = 0
        bassHit = 0
        keysTarget = 0
        bass.speed = 0
        motifCount = 0
        repliesPlayed = 0
        performingReply = nil
        keysMeter = 0
        bassMeter = 0
        beatMeter = 0
        stringsMeter = 0
        replyMeter = 0
        drums.reset()
        strings.reset()
        reply.reset()
    }

    private func frequency(_ midi: Int) -> Double {
        440 * exp2((Double(midi) - 69) / 12)
    }

    private static func wave(_ makeSample: (Double) -> Double) -> [Float] {
        (0...tableSize).map { Float(makeSample(2 * .pi * Double($0) / Double(tableSize))) }
    }

    private static func sample(_ table: [Float], phase: Double) -> Float {
        let position = phase * Double(tableSize)
        let index = Int(position)
        let difference = table[index + 1] - table[index]
        return table[index] + Float(position - Double(index)) * difference
    }
}
