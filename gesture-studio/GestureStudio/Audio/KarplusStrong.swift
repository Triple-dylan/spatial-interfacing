import Foundation

/// One Karplus–Strong delay line: fractional (allpass) tuning, a two-tap loop
/// filter whose weight sets brightness, and a per-note loop gain for sustain.
struct KarplusLine {
    var delay: [Double]
    var writeIndex = 0
    var integerDelay = 2
    var allpassCoeff = 0.0
    var allpassState = 0.0
    var filterState = 0.0
    /// Weight of the previous sample in the loop filter: 0.5 is the classic
    /// dull average, lower keeps more high harmonics (brighter, longer shimmer).
    var damping = 0.5
    var loopGain = 0.996

    init(maxDelay: Int) {
        delay = [Double](repeating: 0, count: maxDelay)
    }

    mutating func tune(frequency: Double, sampleRate: Double, damping: Double, decaySeconds: Double) {
        self.damping = damping
        // The two-tap loop filter adds `damping` samples of delay; tune the rest with the allpass.
        let period = sampleRate / max(frequency, 20)
        let tuningDelay = max(2.0, period - damping)
        integerDelay = max(2, min(delay.count - 3, Int(floor(tuningDelay))))
        let frac = tuningDelay - Double(integerDelay)
        allpassCoeff = (1.0 - frac) / (1.0 + frac)
        allpassState = 0
        filterState = 0
        // Loop gain so the note falls 60 dB in `decaySeconds`, making up for what the
        // loop filter itself takes off the fundamental each pass.
        let w = 2 * Double.pi * max(frequency, 20) / sampleRate
        let filterGain = sqrt((1 - damping) * (1 - damping) + damping * damping
            + 2 * damping * (1 - damping) * cos(w))
        let target = pow(10.0, -3.0 / (max(frequency, 20) * max(decaySeconds, 0.1)))
        loopGain = min(0.9999, target / max(filterGain, 1e-6))
        for i in delay.indices { delay[i] = 0 }
    }

    mutating func load(_ excitation: [Double]) {
        let n = min(integerDelay, excitation.count)
        for i in 0..<n { delay[i] = excitation[i] }
        writeIndex = integerDelay % delay.count
    }

    mutating func next() -> Double {
        let readIndex = (writeIndex - integerDelay + delay.count) % delay.count
        let delayed = delay[readIndex]
        let tuned = allpassCoeff * delayed + allpassState
        allpassState = delayed - allpassCoeff * tuned
        let filtered = (1 - damping) * tuned + damping * filterState
        filterState = tuned
        delay[writeIndex] = filtered * loopGain
        writeIndex = (writeIndex + 1) % delay.count
        return filtered
    }
}

/// Plucked harp string: a main Karplus–Strong line plus a quieter twin tuned a
/// few cents sharp (natural beating), excited by filtered noise shaped for the
/// pluck point, with velocity setting both loudness and brightness.
public final class KarplusVoice {
    public let sampleRate: Double
    public private(set) var frequency: Double
    public private(set) var active = false
    public private(set) var age: UInt64 = 0

    private var main: KarplusLine
    private var twin: KarplusLine
    private var twinLevel = 0.32
    /// Recent string output, for the pickup's position comb.
    private var history = [Double](repeating: 0, count: 4096)
    private var historyIndex = 0
    private var pickupDelay = 0
    private var pickNoiseSamples = 0
    private var pickNoiseLevel = 0.0
    private var pickNoiseState: UInt64 = 1
    private var pickNoisePrev = 0.0
    private var attackSamplesRemaining = 0
    private var attackTotal = 0
    private var envelope = 0.0

    /// How many cents the twin line is tuned above the main one.
    public static let twinDetuneCents = 3.5

    public init(sampleRate: Double = 48_000, maxDelay: Int = 4096) {
        self.sampleRate = sampleRate
        self.frequency = 440
        self.main = KarplusLine(maxDelay: maxDelay)
        self.twin = KarplusLine(maxDelay: maxDelay)
    }

    /// Seconds for a note to fall 60 dB: low notes ring longer, like a harp.
    public static func decaySeconds(for frequency: Double) -> Double {
        Geometry.clamp(6.0 - 0.004 * frequency, 2.2, 5.5)
    }

    /// Trigger a new note. `velocity` 0...1 (harder = brighter); `amplitude` is the level.
    public func pluck(frequency: Double, amplitude: Double = 0.7, velocity: Double = 0.7, attackMs: Double? = nil,
                      voicing: Voicing = .harp) {
        self.frequency = frequency
        let v = Geometry.clamp(velocity, 0, 1)
        let decay = voicing.decay(frequency)
        // Harder plucks keep more high harmonics.
        let damping = Geometry.clamp(voicing.damping(v), 0.05, 0.5)
        main.tune(frequency: frequency, sampleRate: sampleRate, damping: damping, decaySeconds: decay)
        let twinFreq = frequency * pow(2.0, voicing.twinCents / 1200.0)
        twin.tune(frequency: twinFreq, sampleRate: sampleRate, damping: min(0.5, damping + 0.05), decaySeconds: decay * 0.8)
        twinLevel = voicing.twinLevel

        let smooth = Geometry.clamp(voicing.excitationSmooth(v), 0, 0.95)
        let n = main.integerDelay
        main.load(Self.excitation(count: n, amplitude: amplitude, velocity: v, seed: UInt64(frequency * 1000),
                                  smooth: smooth, pluckPosition: voicing.pluckPosition))
        twin.load(Self.excitation(count: twin.integerDelay, amplitude: amplitude, velocity: v,
                                  seed: UInt64(frequency * 1000) ^ 0xA5A5, smooth: smooth, pluckPosition: voicing.pluckPosition))

        if let pos = voicing.pickupPosition {
            pickupDelay = max(1, min(history.count - 1, Int((2 * pos * sampleRate / max(frequency, 20)).rounded())))
        } else {
            pickupDelay = 0
        }
        for i in history.indices { history[i] = 0 }
        historyIndex = 0
        pickNoiseLevel = voicing.pickNoise * amplitude * (0.5 + 0.5 * v)
        pickNoiseSamples = voicing.pickNoise > 0 ? Int(sampleRate * 0.006) : 0
        pickNoiseState = UInt64(frequency * 7919) | 1
        pickNoisePrev = 0

        attackTotal = max(1, Int(sampleRate * (attackMs ?? voicing.attackMs) / 1000.0))
        attackSamplesRemaining = attackTotal
        envelope = amplitude
        active = true
        age = 0
    }

    /// Noise burst, low-passed more for soft plucks, with a comb notch for a
    /// pluck point about 1/7 along the string (a warm harp tone), zero mean.
    static func excitation(count n: Int, amplitude: Double, velocity: Double, seed: UInt64,
                           smooth smoothing: Double? = nil, pluckPosition: Double = 1.0 / 7.0) -> [Double] {
        guard n > 0 else { return [] }
        var state = seed ^ 0x9E3779B97F4A7C15
        var raw = [Double](repeating: 0, count: n)
        for i in 0..<n {
            state = state &* 6364136223846793005 &+ 1
            raw[i] = Double(state >> 11) / Double(1 << 53) * 2 - 1
        }
        // One-pole low-pass: softer plucks are darker.
        let smooth = smoothing ?? (0.75 - 0.6 * velocity)
        var lp = 0.0
        for i in 0..<n {
            lp = smooth * lp + (1 - smooth) * raw[i]
            raw[i] = lp
        }
        // Pluck-position comb.
        let p = max(1, Int(Double(n) * pluckPosition))
        var shaped = [Double](repeating: 0, count: n)
        for i in 0..<n {
            shaped[i] = raw[i] - raw[(i - p + n) % n]
        }
        let mean = shaped.reduce(0, +) / Double(n)
        let peak = shaped.reduce(0) { max($0, abs($1 - mean)) }
        let scale = peak > 1e-9 ? amplitude / peak : 0
        return shaped.map { ($0 - mean) * scale }
    }

    private func nextSample() -> Double {
        var sample = main.next() + twinLevel * twin.next()
        if pickupDelay > 0 {
            // A magnetic pickup hears the string at one point along it.
            let past = history[(historyIndex - pickupDelay + history.count) % history.count]
            history[historyIndex] = sample
            historyIndex = (historyIndex + 1) % history.count
            sample = 0.6 * (sample - past)
        }
        if pickNoiseSamples > 0 {
            pickNoiseState = pickNoiseState &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(pickNoiseState >> 11) / Double(1 << 53) * 2 - 1
            let bright = white - pickNoisePrev
            pickNoisePrev = white
            let t = Double(pickNoiseSamples) / (sampleRate * 0.006)
            sample += bright * pickNoiseLevel * t * t
            pickNoiseSamples -= 1
        }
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
            // Slow envelope follower: stop only once the note has truly died away.
            envelope = max(abs(sample), envelope * 0.9997)
            if attackSamplesRemaining == 0, envelope < 2e-4, age > UInt64(sampleRate * 0.1) {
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
    private var voicing: Voicing = .forInstrument(.default)
    private var tone: ToneStage
    public private(set) var instrument: Instrument = .default

    public init(voiceCount: Int = 16, sampleRate: Double = 48_000, instrument: Instrument = .default) {
        self.sampleRate = sampleRate
        self.voices = (0..<voiceCount).map { _ in KarplusVoice(sampleRate: sampleRate) }
        self.instrument = instrument
        self.voicing = .forInstrument(instrument)
        self.tone = ToneStage(instrument, sampleRate: sampleRate)
    }

    /// Switch instruments; ringing notes keep their old voicing but get the new body.
    public func setInstrument(_ i: Instrument) {
        lock.lock(); defer { lock.unlock() }
        guard i != instrument else { return }
        instrument = i
        voicing = .forInstrument(i)
        tone = ToneStage(i, sampleRate: sampleRate)
    }

    public var activeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return voices.filter(\.active).count
    }

    @discardableResult
    public func noteOn(frequency: Double, amplitude: Double = 0.7, velocity: Double = 0.7) -> Int {
        lock.lock(); defer { lock.unlock() }
        if let idx = voices.firstIndex(where: { !$0.active }) {
            voices[idx].pluck(frequency: frequency, amplitude: amplitude, velocity: velocity, voicing: voicing)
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
        voices[oldestIdx].pluck(frequency: frequency, amplitude: amplitude, velocity: velocity, voicing: voicing)
        return oldestIdx
    }

    public func render(frameCount: Int) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        var buffer = [Float](repeating: 0, count: frameCount)
        for v in voices where v.active {
            v.render(into: &buffer, frameCount: frameCount)
        }
        // Body or amp, then a gentle soft clip so several strings at once saturate
        // smoothly instead of clicking.
        for i in buffer.indices {
            let shaped = tone.process(Double(buffer[i]))
            buffer[i] = Float(tanh(shaped * 0.9))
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
