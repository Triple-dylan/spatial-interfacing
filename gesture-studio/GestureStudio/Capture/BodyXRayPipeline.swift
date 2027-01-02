import AVFoundation
import CoreImage
import Foundation
import QuartzCore
import Vision

/// One analysed camera frame for the X-ray window.
public struct BodySnapshot: @unchecked Sendable {
    /// The camera picture the points were found in.
    public var pixelBuffer: CVPixelBuffer
    /// Picture size after orientation.
    public var videoSize: Vec2
    /// Face and body points, Vision normalized (origin bottom-left, y up).
    public var points: [String: Vec2]
    /// Where the person is (white) in the picture, same size and orientation as the picture.
    public var personMask: CGImage?
    public var timestamp: TimeInterval
}

/// Finds the face, body joints and person outline in camera frames, off the main
/// thread and only while the X-ray window is open. Frames that arrive while the
/// last one is still being analysed are skipped.
public final class BodyXRayPipeline: @unchecked Sendable {
    public var minConfidence: Float = 0.3

    private let queue = DispatchQueue(label: "com.dylandahl.gesturestudio.xray-vision", qos: .userInitiated)
    private let busy = AtomicBool()
    private let lock = NSLock()
    private var latest: BodySnapshot?
    private var sequence: UInt64 = 0
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    private let faceRequest = VNDetectFaceLandmarksRequest()
    private let bodyRequest = VNDetectHumanBodyPoseRequest()
    private let maskRequest: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    public init() {}

    public func reset() {
        lock.lock()
        latest = nil
        lock.unlock()
    }

    /// Newest result and a counter that changes with every new result.
    public func snapshot() -> (BodySnapshot, UInt64)? {
        lock.lock()
        defer { lock.unlock() }
        guard let latest else { return nil }
        return (latest, sequence)
    }

    public func submit(_ sampleBuffer: CMSampleBuffer, orientation: CGImagePropertyOrientation) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard busy.testAndSet() else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        nonisolated(unsafe) let buffer = pixelBuffer
        queue.async { [weak self] in
            defer { self?.busy.clear() }
            self?.analyse(buffer, orientation: orientation, timestamp: time.isFinite ? time : CACurrentMediaTime())
        }
    }

    private func analyse(_ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, timestamp: TimeInterval) {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([faceRequest, bodyRequest, maskRequest])
        } catch {
            return
        }
        let w = Double(CVPixelBufferGetWidth(pixelBuffer))
        let h = Double(CVPixelBufferGetHeight(pixelBuffer))
        let swap = orientation == .left || orientation == .right || orientation == .leftMirrored || orientation == .rightMirrored
        let videoSize = swap ? Vec2(h, w) : Vec2(w, h)

        var points: [String: Vec2] = [:]
        if let face = faceRequest.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }),
           let lm = face.landmarks {
            func centre(_ region: VNFaceLandmarkRegion2D?) -> Vec2? {
                guard let region, region.pointCount > 0 else { return nil }
                let pts = region.normalizedPoints
                var sx = 0.0, sy = 0.0
                for p in pts { sx += Double(p.x); sy += Double(p.y) }
                let n = Double(pts.count)
                let bb = face.boundingBox
                return Vec2(Double(bb.minX) + sx / n * Double(bb.width), Double(bb.minY) + sy / n * Double(bb.height))
            }
            // Vision names face parts from the viewer's side; the rig only needs the pair.
            if let l = centre(lm.leftEye), let r = centre(lm.rightEye) {
                points["eye_a"] = l
                points["eye_b"] = r
            }
            if let m = centre(lm.innerLips) ?? centre(lm.outerLips) { points["mouth"] = m }
            if let n = centre(lm.nose) { points["nose"] = n }
        }
        if let pose = bodyRequest.results?.first, let all = try? pose.recognizedPoints(.all) {
            let map: [(VNHumanBodyPoseObservation.JointName, String)] = [
                (.leftShoulder, "shoulder_L"), (.rightShoulder, "shoulder_R"),
                (.leftElbow, "elbow_L"), (.rightElbow, "elbow_R"),
                (.leftWrist, "wrist_L"), (.rightWrist, "wrist_R"),
                (.leftHip, "hip_L"), (.rightHip, "hip_R"),
                (.leftKnee, "knee_L"), (.rightKnee, "knee_R"),
                (.leftAnkle, "ankle_L"), (.rightAnkle, "ankle_R"),
            ]
            for (name, key) in map {
                guard let p = all[name], p.confidence >= minConfidence else { continue }
                points[key] = Vec2(Double(p.location.x), Double(p.location.y))
            }
        }
        var mask: CGImage?
        if let obs = maskRequest.results?.first {
            let img = CIImage(cvPixelBuffer: obs.pixelBuffer)
            mask = ciContext.createCGImage(img, from: img.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        }
        let snap = BodySnapshot(pixelBuffer: pixelBuffer, videoSize: videoSize, points: points, personMask: mask, timestamp: timestamp)
        lock.lock()
        latest = snap
        sequence &+= 1
        lock.unlock()
    }
}

extension BodySnapshot {
    /// Face and body points in view points, with the eye pair labelled to match
    /// the shoulders (so the skull and rib cage agree on which way is left).
    public func viewPoints(viewSize: Vec2, mirrored: Bool) -> [String: Vec2] {
        var out: [String: Vec2] = [:]
        for (k, v) in points {
            out[k] = PreviewMapping.visionPointToView(v, videoSize: videoSize, viewSize: viewSize, mirrored: mirrored)
        }
        if let a = out.removeValue(forKey: "eye_a"), let b = out.removeValue(forKey: "eye_b") {
            var left = a, right = b
            if let sl = out["shoulder_L"], let sr = out["shoulder_R"] {
                // Person's left eye sits on the same side as their left shoulder.
                if (sl.x - sr.x) * (a.x - b.x) < 0 { swap(&left, &right) }
            } else if (a.x < b.x) != mirrored {
                // Without shoulders: in a mirrored preview the person's left is on screen-left.
                swap(&left, &right)
            }
            out["eye_L"] = left
            out["eye_R"] = right
        }
        return out
    }
}
