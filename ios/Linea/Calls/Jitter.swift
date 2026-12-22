import Foundation

// Orders incoming RTP and absorbs network delay. The wait grows when packets arrive
// late and shrinks again after a calm period. One unit is one 20 ms frame.
struct JitterBuffer {
    enum Output {
        case frame(RTPFrame, spliced: Bool)
        case lost
        case empty
    }

    static let range = 2...15
    private static let limit = 25

    private(set) var target = range.lowerBound
    private(set) var lost = 0
    private(set) var late = 0
    private(set) var skipped = 0
    private var frames: [Int: RTPFrame] = [:]
    private var source: UInt32?
    private var next: Int?
    private var newest = 0
    private var buffering = true
    private var stalled = 0
    private var calm = 0
    private var excess = 0

    private var depth: Int {
        guard let first = next ?? frames.keys.min(), !frames.isEmpty else { return 0 }
        return newest - first + 1
    }

    mutating func push(_ frame: RTPFrame) {
        var step = Int(Int16(bitPattern: frame.sequence &- UInt16(truncatingIfNeeded: newest)))
        if source != frame.source || abs(step) > 1000 {
            frames.removeAll()
            source = frame.source
            next = nil
            newest = Int(frame.sequence)
            step = 0
            buffering = true
            stalled = 0
        }
        let index = newest + step
        if let next, index < next {
            late += 1
            raise(1)
            return
        }
        // Waiting longer helps with delayed packets, not with packets that never arrive.
        if stalled > 0 {
            if index == next { raise(stalled) }
            stalled = 0
        }
        frames[index] = frame
        newest = max(newest, index)
    }

    // starving: the player is about to run out of audio.
    mutating func pull(starving: Bool) -> Output {
        if buffering {
            guard !frames.isEmpty, newest - (frames.keys.min() ?? newest) + 1 >= target else { return stall(starving) }
            buffering = false
            next = frames.keys.min()
        }
        guard var index = next else { return .empty }
        var spliced = false
        if depth > Self.limit {
            index = newest - Self.limit + 1
            skipped += index - (next ?? index)
            frames = frames.filter { $0.key >= index }
            spliced = true
        }
        if frames.isEmpty { return stall(starving) }
        // Recover the normal delay little by little after a burst.
        excess = depth > target + 2 ? excess + 1 : 0
        if excess >= 8 {
            excess = 0
            if frames.removeValue(forKey: index) != nil { skipped += 1 }
            index += 1
            spliced = true
        }
        if let frame = frames.removeValue(forKey: index) {
            next = index + 1
            calm += 1
            if calm >= 500 {
                calm = 0
                target = max(Self.range.lowerBound, target - 1)
            }
            return .frame(frame, spliced: spliced)
        }
        // A later packet is here: this one is lost, unless it can still arrive in time.
        guard starving || newest - index + 1 >= target else {
            next = index
            return .empty
        }
        next = index + 1
        lost += 1
        return .lost
    }

    private mutating func stall(_ starving: Bool) -> Output {
        guard starving, next != nil else { return .empty }
        buffering = true
        guard stalled < 5 else { return .empty }
        stalled += 1
        return .lost
    }

    private mutating func raise(_ frames: Int) {
        target = min(Self.range.upperBound, target + frames)
        calm = 0
    }
}

// Fills short gaps by repeating the last voice period while it fades out.
struct Concealer {
    private static let history = 480
    private static let blend = 40
    private static let fade = 480
    private var past = [Float](repeating: 0, count: history)
    private var period: [Float] = []
    private var position = 0

    mutating func conceal(_ count: Int) -> [Float] {
        if period.isEmpty {
            period = lastPeriod()
            position = 0
        }
        let start = position
        position += count
        return (start..<position).map { period[$0 % period.count] * max(0, 1 - Float($0) / Float(Self.fade)) }
    }

    // Real audio again: blend it with the prediction to avoid a click.
    mutating func hear(_ samples: [Float], spliced: Bool = false) -> [Float] {
        var result = samples
        if spliced || !period.isEmpty {
            let count = min(Self.blend, samples.count)
            for (i, old) in conceal(count).enumerated() {
                let weight = Float(i + 1) / Float(count + 1)
                result[i] = old * (1 - weight) + samples[i] * weight
            }
        }
        period = []
        past = Array((past + result).suffix(Self.history))
        return result
    }

    // Best match for the last 10 ms, looking 5 to 20 ms back (50 to 200 Hz).
    private func lastPeriod() -> [Float] {
        let window = 80
        let tail = past.count - window
        var best = (lag: 160, score: Float(0))
        for lag in 40...160 {
            var cross: Float = 0
            var energy: Float = 1e-9
            for i in tail..<past.count {
                cross += past[i] * past[i - lag]
                energy += past[i - lag] * past[i - lag]
            }
            let score = cross / energy.squareRoot()
            if score > best.score { best = (lag, score) }
        }
        return Array(past.suffix(best.lag))
    }
}
