import CoreGraphics
import Vision

struct ConductingHand {
    private(set) var level = 0.45
    private(set) var position: CGPoint?
    private var lastPosition: CGPoint?
    private var pendingRise: Double?

    @discardableResult
    mutating func update(_ hands: [TrackedHand], allowWideMove: Bool = false) -> Bool {
        let previous = position
        var best: (point: CGPoint, distance: CGFloat)?
        for hand in hands {
            let joints = hand.joints
            guard let wrist = joints[.wrist], let knuckle = joints[.middleMCP],
                  wrist.x.isFinite, wrist.y.isFinite, knuckle.x.isFinite, knuckle.y.isFinite else { continue }
            let point = CGPoint(x: (wrist.x + knuckle.x) / 2, y: (wrist.y + knuckle.y) / 2)
            let distance = lastPosition.map { abs(point.x - $0.x) + 0.28 * abs(point.y - $0.y) } ?? (1 - point.x)
            if best == nil || distance < (best?.distance ?? .infinity) {
                best = (point, distance)
            }
        }
        guard let point = best?.point else {
            position = nil
            pendingRise = nil
            return previous != nil
        }
        if !allowWideMove, let previous, abs(point.x - previous.x) > 0.25 {
            // A different palm can briefly be the only detection. Hold the level while it is acquired.
            position = nil
            pendingRise = nil
            return true
        }
        let target = min(1, max(0, (0.78 - Double(point.y)) / 0.56))
        if previous.map({ hypot(point.x - $0.x, point.y - $0.y) > 0.0025 }) ?? true {
            position = point
        }
        let returning = previous == nil && lastPosition != nil
        lastPosition = point
        if returning, target > level + 0.018 {
            pendingRise = target
            return true
        }
        if let pendingRise, target > level + 0.018, target < pendingRise - 0.12 {
            self.pendingRise = target
            return true
        }
        pendingRise = nil
        let oldLevel = level
        // The audio mixer already slews gain. Only filter small camera jitter here.
        if target == 0 || target == 1 || abs(target - level) > 0.018 {
            level = target
        }
        return level != oldLevel || position != previous
    }

    mutating func setManual(_ newLevel: Double) {
        guard newLevel.isFinite else { return }
        level = min(1, max(0, newLevel))
        pendingRise = nil
    }

    mutating func clearTracking() {
        position = nil
        lastPosition = nil
        pendingRise = nil
    }
}
