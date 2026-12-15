import CoreGraphics
import Foundation

enum GestureTests {
    static func pitchAndVolume() throws {
        var melody = HandMelody()
        try expect(HandMelody.laneCount == 8, "Hand lead must display one octave")
        for tonic in -12...12 {
            let root = 60 + (tonic % 12 + 12) % 12
            let major = [0, 2, 4, 5, 7, 9, 11, 12].map { root + $0 }
            let minor = [0, 2, 3, 5, 7, 8, 10, 12].map { root + $0 }
            try expect(HandMelody.notes(tonic: tonic, minor: false) == major, "Wrong major scale for tonic \(tonic)")
            try expect(HandMelody.notes(tonic: tonic, minor: true) == minor, "Wrong minor scale for tonic \(tonic)")
            for lane in 0..<HandMelody.laneCount {
                let center = (HandMelody.boundary(before: lane) + HandMelody.boundary(before: lane + 1)) / 2
                for height in [0.10, 0.90] {
                    let selected = melody.update(CGPoint(x: center, y: height))
                    try expect(selected == lane, "Displayed lane \(lane) selected \(String(describing: selected))")
                    try expect(melody.note(tonic: tonic, minor: true) == minor[lane], "Incorrect MIDI note in lane \(lane)")
                }
            }
        }

        var hand = ConductingHand()
        hand.update([palm(0.06, 0.76)], allowWideMove: true)
        try expect(hand.level < 0.05 && melody.update(hand.position) == 0, "Lower-left palm should select the quiet first note")
        hand.update([palm(0.06, 0.26)], allowWideMove: true)
        try expect(hand.level > 0.90 && melody.update(hand.position) == 0, "Vertical movement changed the note")
        let upperLevel = hand.level
        hand.update([palm(0.92, 0.26)], allowWideMove: true)
        try expect(hand.level == upperLevel && melody.update(hand.position) == 7, "Horizontal jump must change pitch on the first frame and preserve level")
        hand.setManual(1.5)
        hand.setManual(.nan)
        try expect(hand.level == 1, "Manual level should clamp and reject nonfinite input")
    }

    static func boundariesAndLoss() throws {
        var melody = HandMelody()
        try expect(HandMelody.boundary(before: 0) == 0 && HandMelody.boundary(before: 8) == 1,
                   "Lane boundaries must cover the camera viewport")
        for lane in 1..<HandMelody.laneCount {
            let split = HandMelody.boundary(before: lane)
            for direction in [-1, 1] {
                let sign = CGFloat(direction)
                let expected = direction < 0 ? lane - 1 : lane
                melody.update(CGPoint(x: split + sign * 0.035, y: 0.5))
                for wobble in [-0.008, 0.005, -0.006, 0.012, -0.008] {
                    try expect(melody.update(CGPoint(x: split + wobble, y: 0.5)) == expected,
                               "Position jitter retriggered lead note at split \(lane)")
                }
            }
        }
        var hand = ConductingHand()
        hand.update([palm(0.5, 0.4)])
        let lastLevel = hand.level
        hand.update([])
        try expect(hand.level == lastLevel && hand.position == nil, "Missing geometry should hold the level and release the position")
        try expect(melody.update(hand.position) == nil && melody.note(tonic: 0, minor: false) == nil,
                   "Losing the hand should clear the selected note")
        try expect(melody.update(CGPoint(x: CGFloat.nan, y: 0.5)) == nil, "Invalid position must not select a note")
        try expect(melody.update(CGPoint(x: -2, y: 0.5)) == 0, "Positions before the frame should clamp to its first pitch")
        try expect(melody.update(CGPoint(x: 2, y: 0.5)) == 7, "Positions after the frame should clamp to its last pitch")
    }

    static func cameraCadence() throws {
        for sourceRate in [24.0, 29.97, 30, 60, 120] {
            var cadence = HandFrameCadence()
            let frames = Int(sourceRate * 10)
            var admitted = 0
            for frame in 0..<frames {
                let timestamp = Double(frame) / sourceRate
                if cadence.admits(presentationTime: timestamp, arrival: timestamp + 1) { admitted += 1 }
            }
            try expect(abs(admitted - min(frames, 300)) <= 1, "Camera admitted \(admitted) of \(frames) frames at \(sourceRate) fps")
        }
        var cadence = HandFrameCadence()
        try expect(cadence.admits(presentationTime: 5, arrival: 8), "First valid frame was skipped")
        try expect(!cadence.admits(presentationTime: 5, arrival: 8.01), "Duplicate timestamp was admitted")
        try expect(!cadence.admits(presentationTime: 4.95, arrival: 8.02), "Out-of-order timestamp was admitted")
        try expect(cadence.admits(presentationTime: 0, arrival: 9), "Capture clock restart after a gap stalled tracking")
        try expect(cadence.admits(presentationTime: .nan, arrival: 9.1), "Missing presentation time should fall back to arrival time")
        try expect(!cadence.admits(presentationTime: .nan, arrival: .nan), "Invalid timestamps should be rejected")
    }

    static func pinchEffects() throws {
        var motion = HandMotion()
        let open = HandSample(joints: [:], center: CGPoint(x: 0.26, y: 0.5), fingertipGap: 1.22)
        let pinch = HandSample(joints: [:], center: CGPoint(x: 0.71, y: 0.5), fingertipGap: 0.17)
        for frame in 0..<18 { _ = motion.update([pinch, open], at: Double(frame) / 30) }
        let held = motion.update([pinch, open], at: 0.6)
        try expect(held.hands.map(\.side) == [.harmony, .tremolo] && held.harmony > 0.95 && held.tremolo > 0.95,
                   "An open left hand and a pinched right hand should control separate effects")
        let missed = motion.update([], at: 0.64)
        try expect(missed.harmony == held.harmony && missed.tremolo == held.tremolo, "Single lost frame cut the effects")
        for frame in 20..<47 { _ = motion.update([], at: Double(frame) / 30) }
        let lost = motion.update([], at: 1.60)
        try expect(lost.hands.isEmpty && lost.harmony == 0 && lost.tremolo == 0, "Lost hands should release both effects")
    }

    private static func palm(_ x: CGFloat, _ y: CGFloat) -> TrackedHand {
        TrackedHand(side: .harmony, joints: [.wrist: CGPoint(x: x, y: y + 0.04),
                                           .middleMCP: CGPoint(x: x, y: y - 0.04)])
    }
}
