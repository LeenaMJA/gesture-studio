import Foundation

struct HandMelody {
    static let laneCount = 8
    static let startX: CGFloat = 0.08
    static let endX: CGFloat = 0.92

    private static let major = [0, 2, 4, 5, 7, 9, 11, 12]
    private static let naturalMinor = [0, 2, 3, 5, 7, 8, 10, 12]
    private static let laneWidth = (endX - startX) / CGFloat(laneCount)
    private static let hysteresis: CGFloat = 0.16

    private(set) var lane: Int?

    @discardableResult
    mutating func update(_ position: CGPoint?) -> Int? {
        guard let x = position?.x, x.isFinite else {
            clear()
            return nil
        }

        let coordinate = (x - Self.startX) / Self.laneWidth
        // Extend the active lane at both boundaries so a resting hand stays on pitch.
        if let lane,
           coordinate >= CGFloat(lane) - Self.hysteresis,
           coordinate < CGFloat(lane + 1) + Self.hysteresis {
            return lane
        }

        let clamped = min(max(coordinate, 0), CGFloat(Self.laneCount - 1))
        let nextLane = Int(clamped)
        lane = nextLane
        return nextLane
    }

    func note(tonic: Int, minor: Bool) -> Int? {
        guard let lane else { return nil }
        let scale = minor ? Self.naturalMinor : Self.major
        return Self.rootNote(tonic) + scale[lane]
    }

    static func notes(tonic: Int, minor: Bool) -> [Int] {
        let root = rootNote(tonic)
        let scale = minor ? naturalMinor : major
        return scale.map { root + $0 }
    }

    static func boundary(before lane: Int) -> CGFloat {
        if lane <= 0 { return 0 }
        if lane >= laneCount { return 1 }
        return startX + CGFloat(lane) * laneWidth
    }

    mutating func clear() {
        lane = nil
    }

    private static func rootNote(_ tonic: Int) -> Int {
        60 + (tonic % 12 + 12) % 12
    }
}
