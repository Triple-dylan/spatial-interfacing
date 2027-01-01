import Foundation

/// Visible vibration of one harp string: a damped 1-D wave on fixed ends.
///
/// `y[i]` is the sideways offset in screen points at evenly spaced points
/// from end A (i = 0) to end B (i = count - 1). Both ends stay pinned at 0.
/// The wave runs far slower than the audio pitch so the eye can follow it,
/// but higher notes still shimmer faster than low ones.
public struct StringVibration: Equatable, Sendable {
    public static let pointCount = 33

    public private(set) var y: [Double]
    public private(set) var v: [Double]

    /// Amplitude halves roughly every 0.35 s (visual decay, not audio).
    public var damping: Double = 4.0
    /// Largest offset a pluck or push may cause, in points.
    public var maxOffset: Double = 46

    public init() {
        y = [Double](repeating: 0, count: Self.pointCount)
        v = [Double](repeating: 0, count: Self.pointCount)
    }

    /// Largest current offset, used for glow and width.
    public var amplitude: Double {
        y.reduce(0) { max($0, abs($1)) }
    }

    public var isResting: Bool {
        amplitude < 0.05 && v.reduce(0) { max($0, abs($1)) } < 0.5
    }

    /// Visible fundamental for an audio pitch: ~5 Hz for low notes up to ~14 Hz high.
    public static func visualFrequency(forAudio freq: Double) -> Double {
        Geometry.clamp(freq / 45.0, 5.0, 14.0)
    }

    /// Pluck like a real string: pull a triangle out at `t` (0 = end A, 1 = end B)
    /// by `offset` points (sign picks the side), then let go.
    public mutating func pluck(at t: Double, offset: Double) {
        let n = Self.pointCount
        let tt = Geometry.clamp(t, 0.06, 0.94)
        let peak = Geometry.clamp(offset, -maxOffset, maxOffset)
        for i in 1..<(n - 1) {
            let x = Double(i) / Double(n - 1)
            let shape = x <= tt ? x / tt : (1 - x) / (1 - tt)
            // Add to what is already moving so fast strums build up.
            y[i] = Geometry.clamp(y[i] + peak * shape, -maxOffset, maxOffset)
            v[i] *= 0.3
        }
    }

    /// A fingertip resting against the string bends it locally toward `offset`.
    public mutating func push(at t: Double, offset: Double, strength: Double = 0.35) {
        let n = Self.pointCount
        let target = Geometry.clamp(offset, -maxOffset, maxOffset)
        let width = 0.18
        for i in 1..<(n - 1) {
            let x = Double(i) / Double(n - 1)
            let d = (x - t) / width
            let w = exp(-d * d)
            y[i] += (target * w - y[i]) * strength * w
        }
    }

    /// Advance the wave by `dt` seconds for a string whose audio pitch is `freq`.
    public mutating func step(dt: Double, freq: Double) {
        guard dt > 0 else { return }
        if isResting {
            for i in y.indices { y[i] = 0; v[i] = 0 }
            return
        }
        let n = Self.pointCount
        let dx = 1.0 / Double(n - 1)
        // Fundamental of a fixed string is c / (2L) with L = 1.
        let c = 2.0 * Self.visualFrequency(forAudio: freq)
        // Stable explicit steps need c * h <= dx; keep a safety margin.
        let maxStep = 0.8 * dx / c
        let steps = max(1, Int(ceil(min(dt, 0.05) / maxStep)))
        let h = min(dt, 0.05) / Double(steps)
        let k = c * c / (dx * dx)
        var acc = [Double](repeating: 0, count: n)
        for _ in 0..<steps {
            for i in 1..<(n - 1) {
                acc[i] = k * (y[i - 1] - 2 * y[i] + y[i + 1]) - damping * v[i]
            }
            for i in 1..<(n - 1) {
                v[i] += acc[i] * h
                y[i] += v[i] * h
            }
        }
        y[0] = 0
        y[n - 1] = 0
    }

    /// Screen points along the string with the vibration applied.
    public func points(from a: Vec2, to b: Vec2) -> [Vec2] {
        let n = Self.pointCount
        let d = b - a
        let len = max(Geometry.dist(a, b), 1e-6)
        let normal = Vec2(-d.y / len, d.x / len)
        return (0..<n).map { i in
            let x = Double(i) / Double(n - 1)
            return a + d * x + normal * y[i]
        }
    }
}

/// Neon colors for strings: hue follows pitch, so a string changes color live
/// while it is stretched and snaps to its note's color when the note changes.
public enum StringColor {
    /// 0 for the lowest note (C3) to 1 for the highest (C6).
    public static func pitchPosition(freq: Double) -> Double {
        let low = PitchMapping.midiToFreq(Double(PitchMapping.defaultRootMIDI))
        let high = PitchMapping.midiToFreq(
            Double(PitchMapping.defaultRootMIDI + 12 * PitchMapping.defaultOctaves)
        )
        return Geometry.clamp(log2(freq / low) / log2(high / low), 0, 1)
    }

    /// Continuous position from length alone (longer = lower), for smooth color while stretching.
    public static func lengthPosition(lengthPx: Double, viewWidth: Double, viewHeight: Double) -> Double {
        let diag = Geometry.screenDiagonal(width: viewWidth, height: viewHeight)
        let minLen = max(48.0, diag * 0.05)
        guard diag > minLen else { return 0 }
        return 1 - Geometry.clamp((lengthPx - minLen) / (diag - minLen), 0, 1)
    }

    /// Hue in 0...1: violet for low notes through pink, red, orange, yellow, green to cyan for high.
    public static func hue(position: Double) -> Double {
        let h = 0.80 + 0.70 * Geometry.clamp(position, 0, 1)
        return h - floor(h)
    }
}
