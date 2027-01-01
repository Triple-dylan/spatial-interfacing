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
    private var started = false
    public var lastPluckDetectTime: TimeInterval?
    public var lastPluckLatencyMs: Double?

    public init(voiceCount: Int = 16, sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        self.poly = KarplusPolyEngine(voiceCount: voiceCount, sampleRate: sampleRate)
    }

    public func start() throws {
        guard !started else { return }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let node = Self.makeSourceNode(format: format, poly: poly)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1.0
        try engine.start()
        sourceNode = node
        started = true
    }

    /// Build the source node off the MainActor inheritance path.
    nonisolated private static func makeSourceNode(
        format: AVAudioFormat,
        poly: KarplusPolyEngine
    ) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let samples = poly.render(frameCount: Int(frameCount))
            if let buf = abl.first?.mData?.assumingMemoryBound(to: Float.self) {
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
        let amplitude = 0.25 + 0.6 * max(0, min(1, velocity))
        poly.noteOn(frequency: frequency, amplitude: amplitude)
        lastPluckLatencyMs = (CACurrentMediaTime() - detectedAt) * 1000
    }

    public var activeVoices: Int { poly.activeCount }
}
