import CoreVideo
import Foundation
import QuartzCore
import Vision

/// What Vision found in one camera frame, in Vision's normalized coordinates
/// (0...1, origin bottom-left), plus a person mask for the soft-tissue glow.
public struct AnatomyObservation: @unchecked Sendable {
    /// [screen-agnostic left eye, right eye, mouth] per face.
    public var faces: [[Vec2]]
    public var bodies: [[BodyJoint: Vec2]]
    public var videoSize: Vec2
    public var timestamp: Double
    public var personMask: CVPixelBuffer?
    public var serial: UInt64
}

/// Runs face landmarks, full body pose and person segmentation on camera frames
/// while an X-ray box is open. Drops frames it can't keep up with, so the
/// skeleton always follows the newest frame.
public final class AnatomyPipeline: @unchecked Sendable {
    public let enabled = AtomicBool()
    private let busy = AtomicBool()
    private let queue = DispatchQueue(label: "com.dylandahl.gesturestudio.anatomy", qos: .userInteractive)
    private let lock = NSLock()
    private var latest: AnatomyObservation?
    private var serial: UInt64 = 0
    private var frameCount: UInt64 = 0
    private var lastMask: CVPixelBuffer?

    private let faceRequest = VNDetectFaceLandmarksRequest()
    private let bodyRequest = VNDetectHumanBodyPoseRequest()
    private let maskRequest: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    public var minConfidence: Float = 0.25
    public private(set) var lastMs: Double = 0

    public init() {}

    public func reset() {
        lock.lock()
        latest = nil
        lastMask = nil
        lock.unlock()
    }

    /// Newest result, if any.
    public func take() -> AnatomyObservation? {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }

    /// Hand a camera frame over; skipped if disabled or still busy with the last one.
    public func submit(_ pixelBuffer: CVPixelBuffer, timestamp: Double) {
        guard enabled.isSet, busy.testAndSet() else { return }
        nonisolated(unsafe) let buffer = pixelBuffer
        queue.async { [self] in
            run(buffer, timestamp: timestamp)
            busy.clear()
        }
    }

    private func run(_ buffer: CVPixelBuffer, timestamp: Double) {
        let t0 = CACurrentMediaTime()
        frameCount &+= 1
        // The soft-tissue mask changes slowly; every other frame is plenty.
        let wantMask = frameCount % 2 == 0 || lastMask == nil
        var requests: [VNRequest] = [faceRequest, bodyRequest]
        if wantMask { requests.append(maskRequest) }
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            return
        }
        let faces = (faceRequest.results ?? []).compactMap(Self.face)
        let bodies = (bodyRequest.results ?? []).compactMap { self.body($0) }
        if wantMask, let mask = maskRequest.results?.first?.pixelBuffer {
            lastMask = mask
        }
        let size = Vec2(Double(CVPixelBufferGetWidth(buffer)), Double(CVPixelBufferGetHeight(buffer)))
        lastMs = (CACurrentMediaTime() - t0) * 1000
        lock.lock()
        serial &+= 1
        latest = AnatomyObservation(
            faces: faces, bodies: bodies, videoSize: size, timestamp: timestamp,
            personMask: lastMask, serial: serial
        )
        lock.unlock()
    }

    private static func centroid(_ region: VNFaceLandmarkRegion2D?, in box: CGRect) -> Vec2? {
        guard let region, region.pointCount > 0 else { return nil }
        var sx = 0.0, sy = 0.0
        for p in region.normalizedPoints {
            sx += Double(p.x)
            sy += Double(p.y)
        }
        let n = Double(region.pointCount)
        return Vec2(Double(box.minX) + sx / n * Double(box.width), Double(box.minY) + sy / n * Double(box.height))
    }

    private static func face(_ obs: VNFaceObservation) -> [Vec2]? {
        guard let lm = obs.landmarks else { return nil }
        let box = obs.boundingBox
        guard let le = centroid(lm.leftPupil, in: box) ?? centroid(lm.leftEye, in: box),
              let re = centroid(lm.rightPupil, in: box) ?? centroid(lm.rightEye, in: box),
              let mouth = centroid(lm.outerLips, in: box) ?? centroid(lm.innerLips, in: box)
        else { return nil }
        return [le, re, mouth]
    }

    private func body(_ obs: VNHumanBodyPoseObservation) -> [BodyJoint: Vec2]? {
        guard let points = try? obs.recognizedPoints(.all) else { return nil }
        let map: [(VNHumanBodyPoseObservation.JointName, BodyJoint)] = [
            (.nose, .nose), (.neck, .neck),
            (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
            (.leftElbow, .leftElbow), (.rightElbow, .rightElbow),
            (.leftWrist, .leftWrist), (.rightWrist, .rightWrist),
            (.root, .root), (.leftHip, .leftHip), (.rightHip, .rightHip),
            (.leftKnee, .leftKnee), (.rightKnee, .rightKnee),
            (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle),
        ]
        var out: [BodyJoint: Vec2] = [:]
        for (name, joint) in map {
            guard let p = points[name], p.confidence >= minConfidence else { continue }
            out[joint] = Vec2(Double(p.location.x), Double(p.location.y))
        }
        return out.isEmpty ? nil : out
    }
}

public enum AnatomyMapping {
    /// Vision-normalized observation → view coordinates, matching how hands are mapped.
    public static func frame(_ obs: AnatomyObservation, viewSize: Vec2, mirrored: Bool) -> AnatomyFrame {
        func v(_ p: Vec2) -> Vec2 {
            PreviewMapping.visionPointToView(p, videoSize: obs.videoSize, viewSize: viewSize, mirrored: mirrored)
        }
        let faces = obs.faces.compactMap { f -> FaceAnatomy? in
            guard f.count == 3 else { return nil }
            return FaceAnatomy(leftEye: v(f[0]), rightEye: v(f[1]), mouth: v(f[2]))
        }
        let bodies = obs.bodies.map { b in BodyAnatomy(joints: b.mapValues(v)) }
        return AnatomyFrame(faces: faces, bodies: bodies)
    }
}
