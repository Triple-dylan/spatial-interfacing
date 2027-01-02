import AVFoundation
import Foundation
import QuartzCore

/// AVAudioEngine wrapper around KarplusPolyEngine. Small IO buffer for low latency.
///
/// The AVAudioSourceNode render block runs on the CoreAudio IO thread. Building it
/// from a MainActor-isolated context crashed; construct the node in a nonisolated
/// static helper with an @Sendable render block.
@MainActor
public final class PluckEngine {
    private let engine = AVAudioEngine()
    private let poly: KarplusPolyEngine
    private let sampleRate: Double
    private var sourceNode: AVAudioSourceNode?
    /// Warm wooden-body resonance.
    private let body = AVAudioUnitEQ(numberOfBands: 3)
    /// Room around the instrument.
    private let reverb = AVAudioUnitReverb()
    private var started = false
    public var lastPluckDetectTime: TimeInterval?
    public var lastPluckLatencyMs: Double?

    public private(set) var instrument: Instrument

    public init(voiceCount: Int = 24, sampleRate: Double = 48_000, instrument: Instrument = .default) {
        self.sampleRate = sampleRate
        self.instrument = instrument
        self.poly = KarplusPolyEngine(voiceCount: voiceCount, sampleRate: sampleRate, instrument: instrument)
    }

    /// Change what the strings sound like.
    public func setInstrument(_ i: Instrument) {
        instrument = i
        poly.setInstrument(i)
        Self.applyRoom(for: i, body: body, reverb: reverb)
    }

    /// The harp's body is this EQ; the guitars do their own body or amp in the string
    /// engine, so the EQ steps aside. Each gets its own room.
    nonisolated private static func applyRoom(for i: Instrument, body: AVAudioUnitEQ, reverb: AVAudioUnitReverb) {
        switch i {
        case .harp:
            body.bypass = false
            reverb.loadFactoryPreset(.mediumHall)
            reverb.wetDryMix = 26
        case .acousticGuitar:
            body.bypass = true
            reverb.loadFactoryPreset(.mediumRoom)
            reverb.wetDryMix = 16
        case .electricGuitar:
            body.bypass = true
            reverb.loadFactoryPreset(.plate)
            reverb.wetDryMix = 20
        }
    }

    public func start() throws {
        guard !started else { return }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        try buildGraph(format: format)
        try engine.start()
        started = true
    }

    private func buildGraph(format: AVAudioFormat) throws {
        let node = Self.makeSourceNode(format: format, poly: poly)
        Self.configureBody(body)
        Self.applyRoom(for: instrument, body: body, reverb: reverb)
        engine.attach(node)
        engine.attach(body)
        engine.attach(reverb)
        engine.connect(node, to: body, format: format)
        engine.connect(body, to: reverb, format: format)
        engine.connect(reverb, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1.0
        sourceNode = node
    }

    /// Plays notes through the same sound chain without speakers and returns the
    /// stereo result (left, right), for listening tests and sound samples.
    public static func renderOffline(
        instrument: Instrument,
        notes: [(time: Double, frequency: Double, velocity: Double)],
        seconds: Double,
        sampleRate: Double = 48_000
    ) throws -> (left: [Float], right: [Float]) {
        let pe = PluckEngine(sampleRate: sampleRate, instrument: instrument)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let chunk: AVAudioFrameCount = 512
        try pe.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: chunk)
        try pe.buildGraph(format: format)
        try pe.engine.start()
        defer { pe.engine.stop() }
        let total = Int(seconds * sampleRate)
        var left: [Float] = [], right: [Float] = []
        left.reserveCapacity(total); right.reserveCapacity(total)
        let buffer = AVAudioPCMBuffer(pcmFormat: pe.engine.manualRenderingFormat, frameCapacity: chunk)!
        var pending = notes.sorted { $0.time < $1.time }
        var rendered = 0
        while rendered < total {
            let now = Double(rendered) / sampleRate
            while let n = pending.first, n.time <= now {
                pending.removeFirst()
                pe.pluck(frequency: n.frequency, velocity: n.velocity)
            }
            let frames = AVAudioFrameCount(min(Int(chunk), total - rendered))
            let status = try pe.engine.renderOffline(frames, to: buffer)
            guard status == .success, let data = buffer.floatChannelData else { break }
            let n = Int(buffer.frameLength)
            left.append(contentsOf: UnsafeBufferPointer(start: data[0], count: n))
            right.append(contentsOf: UnsafeBufferPointer(start: data[buffer.format.channelCount > 1 ? 1 : 0], count: n))
            rendered += n
        }
        return (left, right)
    }

    /// Resonances of a small harp body: warm low-mid boost, a little presence,
    /// and the harsh top end rolled off.
    nonisolated private static func configureBody(_ eq: AVAudioUnitEQ) {
        let bands = eq.bands
        bands[0].filterType = .parametric
        bands[0].frequency = 210
        bands[0].bandwidth = 1.0
        bands[0].gain = 4.5
        bands[1].filterType = .parametric
        bands[1].frequency = 880
        bands[1].bandwidth = 1.2
        bands[1].gain = 2.0
        bands[2].filterType = .highShelf
        bands[2].frequency = 6500
        bands[2].gain = -5
        for band in bands { band.bypass = false }
        eq.globalGain = -2
    }

    /// Build the source node off the MainActor inheritance path.
    nonisolated private static func makeSourceNode(
        format: AVAudioFormat,
        poly: KarplusPolyEngine
    ) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let samples = poly.render(frameCount: Int(frameCount))
            // Same signal to every channel (the reverb spreads it into stereo).
            for channel in abl {
                guard let buf = channel.mData?.assumingMemoryBound(to: Float.self) else { continue }
                for i in 0..<Int(frameCount) {
                    buf[i] = i < samples.count ? samples[i] : 0
                }
            }
            return noErr
        }
    }

    /// `velocity` 0...1: harder strums are louder.
    public func pluck(
        frequency: Double,
        velocity: Double = 0.7,
        detectedAt: TimeInterval = CACurrentMediaTime()
    ) {
        lastPluckDetectTime = detectedAt
        let v = max(0, min(1, velocity))
        let amplitude = 0.22 + 0.5 * v
        poly.noteOn(frequency: frequency, amplitude: amplitude, velocity: v)
        lastPluckLatencyMs = (CACurrentMediaTime() - detectedAt) * 1000
    }

    public var activeVoices: Int { poly.activeCount }
}
