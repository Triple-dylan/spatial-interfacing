import AVFoundation
import Foundation
import QuartzCore

/// AVAudioEngine wrapper around KarplusPolyEngine. Small IO buffer for low latency.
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
        let poly = self.poly
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let samples = poly.render(frameCount: Int(frameCount))
            if let buf = abl.first?.mData?.assumingMemoryBound(to: Float.self) {
                for i in 0..<Int(frameCount) {
                    buf[i] = i < samples.count ? samples[i] : 0
                }
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1.0
        try engine.start()
        sourceNode = node
        started = true
    }

    public func pluck(frequency: Double, detectedAt: TimeInterval = CACurrentMediaTime()) {
        lastPluckDetectTime = detectedAt
        poly.noteOn(frequency: frequency)
        lastPluckLatencyMs = (CACurrentMediaTime() - detectedAt) * 1000
    }

    public var activeVoices: Int { poly.activeCount }
}
