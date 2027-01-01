import Foundation

/// Karplus–Strong string with fractional delay (allpass tuning) and a short attack ramp.
public final class KarplusVoice {
    public let sampleRate: Double
    public private(set) var frequency: Double
    public private(set) var active = false
    public private(set) var age: UInt64 = 0

    private var delay: [Double]
    private var writeIndex = 0
    private var integerDelay = 2
    private var allpassCoeff = 0.0
    private var allpassState = 0.0
    private var filterState = 0.0
    private var attackSamplesRemaining = 0
    private var attackTotal = 0
    private var amplitude = 1.0

    public init(sampleRate: Double = 48_000, maxDelay: Int = 4096) {
        self.sampleRate = sampleRate
        self.frequency = 440
        self.delay = [Double](repeating: 0, count: maxDelay)
    }

    /// Trigger a new note. Does not stop other voices — caller allocates.
    public func pluck(frequency: Double, amplitude: Double = 0.7, attackMs: Double = 3.0) {
        self.frequency = frequency
        self.amplitude = amplitude
        // Loop filter (avg) adds ~0.5 sample; tune remaining delay with allpass.
        let period = sampleRate / max(frequency, 20)
        let tuningDelay = max(2.0, period - 0.5)
        integerDelay = max(2, min(delay.count - 3, Int(floor(tuningDelay))))
        let frac = tuningDelay - Double(integerDelay)
        // First-order allpass for fractional delay: coeff = (1-frac)/(1+frac)
        allpassCoeff = (1.0 - frac) / (1.0 + frac)
        allpassState = 0
        filterState = 0
        for i in delay.indices { delay[i] = 0 }

        let n = integerDelay
        var seed: UInt64 = UInt64(frequency * 1000) ^ 0x9E3779B97F4A7C15
        for i in 0..<n {
            seed = seed &* 6364136223846793005 &+ 1
            let unit = Double(seed >> 11) / Double(1 << 53)
            delay[i] = (unit * 2 - 1) * amplitude
        }
        // Next write sits just past the excitation so the first read sees delay[0],
        // not a zero sample at the far end of the buffer.
        writeIndex = n % delay.count
        attackTotal = max(1, Int(sampleRate * attackMs / 1000.0))
        attackSamplesRemaining = attackTotal
        active = true
        age = 0
    }

    private func nextSample() -> Double {
        let readIndex = (writeIndex - integerDelay + delay.count) % delay.count
        let delayed = delay[readIndex]
        // Allpass fractional delay
        let tuned = allpassCoeff * delayed + allpassState
        allpassState = delayed - allpassCoeff * tuned
        // One-pole averaging loop filter
        let filtered = 0.5 * (tuned + filterState)
        filterState = tuned
        delay[writeIndex] = filtered * 0.996
        writeIndex = (writeIndex + 1) % delay.count

        var sample = filtered
        if attackSamplesRemaining > 0 {
            let env = 1.0 - Double(attackSamplesRemaining) / Double(attackTotal)
            sample *= env
            attackSamplesRemaining -= 1
        }
        return sample
    }

    public func render(into buffer: inout [Float], frameCount: Int, start: Int = 0) {
        guard active else { return }
        for i in 0..<frameCount {
            age &+= 1
            let sample = nextSample()
            let idx = start + i
            if idx < buffer.count {
                buffer[idx] += Float(sample)
            }
            if attackSamplesRemaining == 0, abs(filterState) < 1e-5, age > UInt64(sampleRate * 0.05) {
                active = false
                return
            }
        }
    }

    /// Render `frameCount` mono samples for offline analysis.
    public func renderExclusive(frameCount: Int) -> [Float] {
        var buffer = [Float](repeating: 0, count: frameCount)
        let keepActive = active
        active = true
        for i in 0..<frameCount {
            age &+= 1
            buffer[i] = Float(nextSample())
        }
        active = keepActive
        return buffer
    }
}

/// Polyphonic allocator: new plucks never cut a ringing note until the voice cap forces oldest-steal.
public final class KarplusPolyEngine: @unchecked Sendable {
    public let voices: [KarplusVoice]
    public let sampleRate: Double
    private let lock = NSLock()

    public init(voiceCount: Int = 16, sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        self.voices = (0..<voiceCount).map { _ in KarplusVoice(sampleRate: sampleRate) }
    }

    public var activeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return voices.filter(\.active).count
    }

    @discardableResult
    public func noteOn(frequency: Double, amplitude: Double = 0.7) -> Int {
        lock.lock(); defer { lock.unlock() }
        if let idx = voices.firstIndex(where: { !$0.active }) {
            voices[idx].pluck(frequency: frequency, amplitude: amplitude)
            return idx
        }
        var oldestIdx = 0
        var oldestAge = voices[0].age
        for i in 1..<voices.count {
            if voices[i].age > oldestAge {
                oldestAge = voices[i].age
                oldestIdx = i
            }
        }
        voices[oldestIdx].pluck(frequency: frequency, amplitude: amplitude)
        return oldestIdx
    }

    public func render(frameCount: Int) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        var buffer = [Float](repeating: 0, count: frameCount)
        for v in voices where v.active {
            v.render(into: &buffer, frameCount: frameCount)
        }
        for i in buffer.indices {
            buffer[i] = max(-1, min(1, buffer[i]))
        }
        return buffer
    }
}

/// Estimate fundamental via autocorrelation. Returns Hz or nil.
public enum PitchDetector {
    public static func autocorrelationFundamental(
        samples: [Float],
        sampleRate: Double,
        minHz: Double = 60,
        maxHz: Double = 2000
    ) -> Double? {
        let n = samples.count
        guard n > 32 else { return nil }
        let maxLag = min(n - 1, Int(sampleRate / minHz))
        let minLag = max(2, Int(sampleRate / maxHz))
        guard maxLag > minLag else { return nil }

        let mean = samples.reduce(0.0) { $0 + Double($1) } / Double(n)
        let centered = samples.map { Double($0) - mean }

        var bestLag = minLag
        var bestCorr = -Double.infinity
        for lag in minLag...maxLag {
            var corr = 0.0
            var normA = 0.0
            var normB = 0.0
            let count = n - lag
            for i in 0..<count {
                let a = centered[i]
                let b = centered[i + lag]
                corr += a * b
                normA += a * a
                normB += b * b
            }
            let denom = sqrt(normA * normB) + 1e-12
            let r = corr / denom
            if r > bestCorr {
                bestCorr = r
                bestLag = lag
            }
        }
        guard bestCorr > 0.2 else { return nil }

        // Parabolic interpolation around best lag for sub-sample period.
        let lag = bestLag
        func corrAt(_ L: Int) -> Double {
            var c = 0.0
            var na = 0.0
            var nb = 0.0
            let count = n - L
            for i in 0..<count {
                let a = centered[i]
                let b = centered[i + L]
                c += a * b
                na += a * a
                nb += b * b
            }
            return c / (sqrt(na * nb) + 1e-12)
        }
        var refined = Double(lag)
        if lag > minLag, lag < maxLag {
            let y0 = corrAt(lag - 1)
            let y1 = corrAt(lag)
            let y2 = corrAt(lag + 1)
            let denom = (y0 - 2 * y1 + y2)
            if abs(denom) > 1e-12 {
                refined = Double(lag) + 0.5 * (y0 - y2) / denom
            }
        }
        return sampleRate / refined
    }

    public static func centsError(expected: Double, actual: Double) -> Double {
        guard expected > 0, actual > 0 else { return .infinity }
        return 1200.0 * log2(actual / expected)
    }
}
