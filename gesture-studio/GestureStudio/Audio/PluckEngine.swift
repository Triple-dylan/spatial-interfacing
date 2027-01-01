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
    /// Room around the harp.
    private let reverb = AVAudioUnitReverb()
    private var started = false
    public var lastPluckDetectTime: TimeInterval?
    public var lastPluckLatencyMs: Double?

    public init(voiceCount: Int = 24, sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        self.poly = KarplusPolyEngine(voiceCount: voiceCount, sampleRate: sampleRate)
    }

    public func start() throws {
        guard !started else { return }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let node = Self.makeSourceNode(format: format, poly: poly)
        Self.configureBody(body)
        reverb.loadFactoryPreset(.mediumHall)
        reverb.wetDryMix = 26
        engine.attach(node)
        engine.attach(body)
        engine.attach(reverb)
        engine.connect(node, to: body, format: format)
        engine.connect(body, to: reverb, format: format)
        engine.connect(reverb, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1.0
        try engine.start()
        sourceNode = node
        started = true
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
