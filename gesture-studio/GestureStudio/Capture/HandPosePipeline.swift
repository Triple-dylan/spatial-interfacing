import AVFoundation
import Foundation
import QuartzCore
import Vision

/// Runs VNDetectHumanHandPoseRequest off the main thread and publishes HandFrames.
public final class HandPosePipeline: @unchecked Sendable {
    public var maximumHandCount = 2
    public var minConfidence: Float = 0.3
    public var mirrored = true
    public var videoSize = Vec2(1920, 1080)
    public var viewSize = Vec2(1280, 800)

    private let request: VNDetectHumanHandPoseRequest
    private let handler = VNSequenceRequestHandler()
    private let lock = NSLock()
    private var tracker = HandTracker()
    private var sequence: UInt64 = 0
    private var lastTimestamp: TimeInterval = 0
    public let mailbox = HandFrameMailbox()

    public var onVisionMs: ((Double) -> Void)?

    public init() {
        request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = maximumHandCount
    }

    public func reset() {
        lock.lock()
        tracker.reset()
        sequence = 0
        lastTimestamp = 0
        mailbox.reset()
        lock.unlock()
    }

    public func process(sampleBuffer: CMSampleBuffer, orientation: CGImagePropertyOrientation) {
        let t0 = CACurrentMediaTime()
        do {
            try handler.perform([request], on: sampleBuffer, orientation: orientation)
        } catch {
            return
        }
        let visionMs = (CACurrentMediaTime() - t0) * 1000
        onVisionMs?(visionMs)

        guard let observations = request.results else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let observed = observations.compactMap { obs -> ObservedHand? in
            makeHand(from: obs)
        }

        lock.lock()
        sequence &+= 1
        let seq = sequence
        let dt: Double
        if lastTimestamp == 0 {
            dt = 1.0 / 60.0
        } else {
            dt = max(1.0 / 120.0, timestamp - lastTimestamp)
        }
        lastTimestamp = timestamp
        let tracks = tracker.update(
            observations: observed,
            sequence: seq,
            timestamp: timestamp,
            dt: dt
        )
        let frame = HandFrame(sequence: seq, timestamp: timestamp, tracks: tracks, viewSize: viewSize)
        mailbox.publish(frame)
        lock.unlock()
    }

    private func makeHand(from observation: VNHumanHandPoseObservation) -> ObservedHand? {
        guard let points = try? observation.recognizedPoints(.all) else { return nil }
        var joints = [Vec2](repeating: .zero, count: 21)
        var ok = false
        let map: [(VNHumanHandPoseObservation.JointName, JointIndex)] = [
            (.wrist, .wrist),
            (.thumbCMC, .thumbCMC), (.thumbMP, .thumbMP), (.thumbIP, .thumbIP), (.thumbTip, .thumbTip),
            (.indexMCP, .indexMCP), (.indexPIP, .indexPIP), (.indexDIP, .indexDIP), (.indexTip, .indexTip),
            (.middleMCP, .middleMCP), (.middlePIP, .middlePIP), (.middleDIP, .middleDIP), (.middleTip, .middleTip),
            (.ringMCP, .ringMCP), (.ringPIP, .ringPIP), (.ringDIP, .ringDIP), (.ringTip, .ringTip),
            (.littleMCP, .littleMCP), (.littlePIP, .littlePIP), (.littleDIP, .littleDIP), (.littleTip, .littleTip),
        ]
        for (name, idx) in map {
            guard let p = points[name], p.confidence >= minConfidence else { continue }
            ok = true
            let vision = Vec2(Double(p.location.x), Double(p.location.y))
            let view = PreviewMapping.visionPointToView(
                vision,
                videoSize: videoSize,
                viewSize: viewSize,
                mirrored: mirrored
            )
            joints[idx.rawValue] = view
        }
        guard ok else { return nil }
        let chirality: HandChirality
        switch observation.chirality {
        case .left: chirality = .left
        case .right: chirality = .right
        default: chirality = .unknown
        }
        return ObservedHand(
            joints: joints,
            rawJoints: joints,
            chirality: chirality,
            confidence: Double(observation.confidence)
        )
    }
}
