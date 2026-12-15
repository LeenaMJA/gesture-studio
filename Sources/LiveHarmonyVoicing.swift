struct LiveHarmonyIntervals: Equatable {
    let upper: Float?
    let lower: Float?

    static var silent: Self { Self(upper: nil, lower: nil) }
}

enum LiveHarmonyVoicing: Equatable {
    case fifth
    case diatonicThird(tonic: Int, minor: Bool)
    case diatonicPair(tonic: Int, minor: Bool)
    case chordTones

    var semitonesWithoutPitch: Float {
        switch self {
        case .fifth: 7
        case .diatonicThird, .diatonicPair, .chordTones: -3
        }
    }

    func semitones(forMIDI midi: Int) -> Float {
        let pair = intervals(forMIDI: midi, chordMask: nil)
        return pair.lower ?? pair.upper ?? semitonesWithoutPitch
    }

    func intervals(
        forMIDI midi: Int,
        chordMask: UInt16?,
        previousUpper: Int? = nil,
        previousLower: Int? = nil
    ) -> LiveHarmonyIntervals {
        switch self {
        case .fifth:
            return LiveHarmonyIntervals(upper: 7, lower: nil)
        case let .diatonicThird(tonic, minor):
            let lower = Self.scaleThird(from: midi, tonic: tonic, minor: minor, direction: -1)
            return LiveHarmonyIntervals(upper: nil, lower: lower)
        case let .diatonicPair(tonic, minor):
            let lower = Self.scaleThird(from: midi, tonic: tonic, minor: minor, direction: -1)
            let upper = Self.scaleThird(from: midi, tonic: tonic, minor: minor, direction: 1)
            return LiveHarmonyIntervals(upper: upper, lower: lower)
        case .chordTones:
            guard let chordMask, chordMask != 0 else { return .silent }
            return Self.chordPair(lead: midi, mask: chordMask, previousUpper: previousUpper,
                                  previousLower: previousLower)
        }
    }

    private static func scaleThird(from midi: Int, tonic: Int, minor: Bool, direction: Int) -> Float? {
        // Pitch classes relative to the tonic, in major and natural minor.
        let scale: UInt16 = minor ? 0x5AD : 0xAB5
        let leadClass = pitchClass(midi - pitchClass(tonic))
        for distance in 3...4 where contains(leadClass + distance * direction, in: scale) {
            return Float(distance * direction)
        }
        // The lead can be chromatic. Keep the added voice in key and avoid a semitone clash.
        if contains(leadClass + 5 * direction, in: scale) { return Float(5 * direction) }
        if contains(leadClass + 2 * direction, in: scale) { return Float(2 * direction) }
        return nil
    }

    private static func chordPair(
        lead: Int, mask: UInt16, previousUpper: Int?, previousLower: Int?
    ) -> LiveHarmonyIntervals {
        var bestUpper: Int?
        var bestLower: Int?
        var bestCost = Int.max
        for up in 2...10 where contains(lead + up, in: mask) {
            for down in 2...10 where contains(lead - down, in: mask) {
                guard pitchClass(lead + up) != pitchClass(lead - down) else { continue }
                let cost = 5 * (abs(up - 4) + abs(down - 4))
                    + (previousUpper.map { abs(lead + up - $0) } ?? 0)
                    + (previousLower.map { abs(lead - down - $0) } ?? 0)
                if cost < bestCost {
                    bestCost = cost
                    bestUpper = up
                    bestLower = down
                }
            }
        }
        if let bestUpper, let bestLower {
            return LiveHarmonyIntervals(upper: Float(bestUpper), lower: -Float(bestLower))
        }
        // A two-note or partial chord can offer only one distinct note near the lead.
        var single = LiveHarmonyIntervals.silent
        var singleCost = Int.max
        for distance in 2...10 {
            let cost = abs(distance - 4)
            guard cost < singleCost else { continue }
            if contains(lead - distance, in: mask) {
                single = LiveHarmonyIntervals(upper: nil, lower: -Float(distance))
                singleCost = cost
            } else if contains(lead + distance, in: mask) {
                single = LiveHarmonyIntervals(upper: Float(distance), lower: nil)
                singleCost = cost
            }
        }
        return single
    }

    private static func contains(_ note: Int, in mask: UInt16) -> Bool {
        mask & (UInt16(1) << pitchClass(note)) != 0
    }

    private static func pitchClass(_ midi: Int) -> Int {
        (midi % 12 + 12) % 12
    }
}
