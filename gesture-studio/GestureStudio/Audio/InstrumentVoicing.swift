import Foundation

/// How one instrument's strings are plucked and ring.
public struct Voicing: Sendable {
    /// Seconds for a note to fall 60 dB, by pitch.
    public var decay: @Sendable (Double) -> Double
    /// Loop-filter weight by velocity (lower is brighter).
    public var damping: @Sendable (Double) -> Double
    /// Pluck-burst smoothing by velocity (higher is darker).
    public var excitationSmooth: @Sendable (Double) -> Double
    /// Where the string is plucked, as a fraction of its length from the end.
    public var pluckPosition: Double
    /// Second, slightly detuned string (beating, like two strings or a course).
    public var twinCents: Double
    public var twinLevel: Double
    /// Magnetic pickup position as a fraction of the string (nil: no pickup).
    public var pickupPosition: Double?
    /// A short scrape of pick noise at the start of the note.
    public var pickNoise: Double
    public var attackMs: Double

    public static func forInstrument(_ i: Instrument) -> Voicing {
        switch i {
        case .harp: return .harp
        case .acousticGuitar: return .acoustic
        case .electricGuitar: return .electric
        }
    }

    public static let harp = Voicing(
        decay: { f in Geometry.clamp(6.0 - 0.004 * f, 2.2, 5.5) },
        damping: { v in 0.5 - 0.22 * v },
        excitationSmooth: { v in 0.75 - 0.6 * v },
        pluckPosition: 1.0 / 7.0,
        twinCents: 3.5, twinLevel: 0.32,
        pickupPosition: nil, pickNoise: 0, attackMs: 3
    )

    /// Steel-string acoustic: bright pick near the bridge, rings 2–4 s.
    public static let acoustic = Voicing(
        decay: { f in Geometry.clamp(4.8 - 0.0055 * f, 1.4, 4.2) },
        damping: { v in 0.5 - 0.1 * v },
        excitationSmooth: { v in 0.82 - 0.3 * v },
        pluckPosition: 1.0 / 8.0,
        twinCents: 1.2, twinLevel: 0.22,
        pickupPosition: nil, pickNoise: 0.05, attackMs: 0.8
    )

    /// Electric: long sustain, picked up near the neck, then driven through the amp.
    public static let electric = Voicing(
        decay: { f in Geometry.clamp(7.5 - 0.004 * f, 3.5, 7.0) },
        damping: { v in 0.45 - 0.12 * v },
        excitationSmooth: { v in 0.55 - 0.5 * v },
        pluckPosition: 1.0 / 6.0,
        twinCents: 0.8, twinLevel: 0.1,
        pickupPosition: 0.22, pickNoise: 0.03, attackMs: 0.8
    )
}

/// Standard RBJ biquad.
struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var z1 = 0.0, z2 = 0.0

    enum Kind { case lowpass, highpass, bandpass, peaking(db: Double) }

    init(_ kind: Kind, frequency: Double, q: Double, sampleRate: Double) {
        let w = 2 * Double.pi * min(frequency, sampleRate * 0.45) / sampleRate
        let cw = cos(w), sw = sin(w)
        let alpha = sw / (2 * q)
        var nb0 = 1.0, nb1 = 0.0, nb2 = 0.0, na0 = 1.0, na1 = 0.0, na2 = 0.0
        switch kind {
        case .lowpass:
            nb0 = (1 - cw) / 2; nb1 = 1 - cw; nb2 = (1 - cw) / 2
            na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .highpass:
            nb0 = (1 + cw) / 2; nb1 = -(1 + cw); nb2 = (1 + cw) / 2
            na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .bandpass:
            nb0 = alpha; nb1 = 0; nb2 = -alpha
            na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case let .peaking(db):
            let a = pow(10, db / 40)
            nb0 = 1 + alpha * a; nb1 = -2 * cw; nb2 = 1 - alpha * a
            na0 = 1 + alpha / a; na1 = -2 * cw; na2 = 1 - alpha / a
        }
        b0 = nb0 / na0; b1 = nb1 / na0; b2 = nb2 / na0; a1 = na1 / na0; a2 = na2 / na0
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// What happens to the strings' sound after they're summed: a guitar's wooden body,
/// or an electric guitar's pickup, amp drive and speaker. The harp's body is done by
/// the audio engine's EQ, so it passes straight through here.
struct ToneStage {
    let instrument: Instrument
    private var modes: [(Biquad, Double)] = []
    private var post: [Biquad] = []
    private var pre: [Biquad] = []
    private var drive = 1.0
    private var outGain = 1.0
    private var dry = 1.0

    init(_ instrument: Instrument, sampleRate sr: Double) {
        self.instrument = instrument
        switch instrument {
        case .harp:
            break
        case .acousticGuitar:
            // Air, top-plate and back resonances of a dreadnought body.
            modes = [
                (Biquad(.bandpass, frequency: 100, q: 9, sampleRate: sr), 2.2),
                (Biquad(.bandpass, frequency: 204, q: 11, sampleRate: sr), 1.65),
                (Biquad(.bandpass, frequency: 390, q: 8, sampleRate: sr), 0.9),
                (Biquad(.bandpass, frequency: 1100, q: 2.5, sampleRate: sr), 0.25),
            ]
            dry = 0.75
            post = [
                // Warm low end, a little less boxiness, some sparkle, top rolled off.
                Biquad(.peaking(db: 9), frequency: 120, q: 0.8, sampleRate: sr),
                Biquad(.peaking(db: -2), frequency: 700, q: 1.0, sampleRate: sr),
                Biquad(.peaking(db: 2), frequency: 2800, q: 1.0, sampleRate: sr),
                Biquad(.lowpass, frequency: 5000, q: 0.707, sampleRate: sr),
                Biquad(.highpass, frequency: 60, q: 0.707, sampleRate: sr),
            ]
            outGain = 0.6
        case .electricGuitar:
            pre = [
                Biquad(.highpass, frequency: 80, q: 0.707, sampleRate: sr),
                // Pickup coil resonance.
                Biquad(.lowpass, frequency: 3400, q: 2.2, sampleRate: sr),
            ]
            drive = 3.2
            post = [
                // Speaker cabinet.
                Biquad(.peaking(db: 4), frequency: 160, q: 0.8, sampleRate: sr),
                Biquad(.peaking(db: 2), frequency: 1200, q: 0.9, sampleRate: sr),
                Biquad(.lowpass, frequency: 4800, q: 0.707, sampleRate: sr),
                Biquad(.highpass, frequency: 70, q: 0.707, sampleRate: sr),
            ]
            outGain = 0.25
        }
    }

    mutating func process(_ x: Double) -> Double {
        switch instrument {
        case .harp:
            return x
        case .acousticGuitar:
            var y = dry * x
            for i in modes.indices { y += modes[i].1 * modes[i].0.process(x) }
            for i in post.indices { y = post[i].process(y) }
            return y * outGain
        case .electricGuitar:
            var y = x
            for i in pre.indices { y = pre[i].process(y) }
            // Light, warm overdrive: asymmetric soft clip.
            let bias = 0.15
            y = tanh(drive * y + bias) - tanh(bias)
            for i in post.indices { y = post[i].process(y) }
            return y * outGain
        }
    }
}
