import CoreGraphics
import Foundation

/// MediaPipe / Vision-compatible 21-joint hand landmark indices.
public enum JointIndex: Int, CaseIterable, Sendable {
    case wrist = 0
    case thumbCMC = 1, thumbMP = 2, thumbIP = 3, thumbTip = 4
    case indexMCP = 5, indexPIP = 6, indexDIP = 7, indexTip = 8
    case middleMCP = 9, middlePIP = 10, middleDIP = 11, middleTip = 12
    case ringMCP = 13, ringPIP = 14, ringDIP = 15, ringTip = 16
    case littleMCP = 17, littlePIP = 18, littleDIP = 19, littleTip = 20
}

public enum HandChirality: String, Sendable, Equatable {
    case left
    case right
    case unknown
}

public struct Vec2: Equatable, Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public init(cg: CGPoint) {
        self.x = Double(cg.x)
        self.y = Double(cg.y)
    }

    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }

    public static let zero = Vec2(0, 0)

    public static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x + b.x, a.y + b.y) }
    public static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x - b.x, a.y - b.y) }
    public static func * (a: Vec2, s: Double) -> Vec2 { Vec2(a.x * s, a.y * s) }
}

/// One observed hand in a single frame (view coordinates unless noted).
public struct ObservedHand: Equatable, Sendable {
    public var joints: [Vec2]           // 21 points, smoothed for UI
    public var rawJoints: [Vec2]        // unsmoothed — pinch commit + pluck
    public var chirality: HandChirality
    public var confidence: Double
    /// Stable device-side hand id from HuskyLens when available.
    public var deviceHandID: Int?

    public init(
        joints: [Vec2],
        rawJoints: [Vec2]? = nil,
        chirality: HandChirality = .unknown,
        confidence: Double = 1.0,
        deviceHandID: Int? = nil
    ) {
        precondition(joints.count == 21, "expected 21 joints")
        self.joints = joints
        self.rawJoints = rawJoints ?? joints
        self.chirality = chirality
        self.confidence = confidence
        self.deviceHandID = deviceHandID
    }

    public func joint(_ index: JointIndex) -> Vec2 { joints[index.rawValue] }
    public func rawJoint(_ index: JointIndex) -> Vec2 { rawJoints[index.rawValue] }

    public var wrist: Vec2 { joint(.wrist) }
    public var centroid: Vec2 {
        let sum = joints.reduce(Vec2.zero) { $0 + $1 }
        return sum * (1.0 / Double(joints.count))
    }

    public var handSize: Double {
        max(1.0, Geometry.dist(joint(.wrist), joint(.middleMCP)))
    }

    public var pinchPoint: Vec2 {
        Geometry.midpoint(rawJoint(.thumbTip), rawJoint(.indexTip))
    }
}

/// Persistent track with gesture state attached to `id` (not Vision array index).
public struct HandTrack: Equatable, Sendable {
    public var id: Int
    public var hand: ObservedHand
    public var pinching: Bool
    public var pinchStarted: Bool
    public var pinchEnded: Bool
    public var pinchFill: Double
    public var fourFingerPinching: Bool
    public var fourFingerStarted: Bool
    public var fourFingerEnded: Bool
    public var fourFingerSpread: Double
    public var prevIndexTip: Vec2?
    public var prevMiddleTip: Vec2?
    public var prevRingTip: Vec2?
    public var prevLittleTip: Vec2?
    public var lastSeenSequence: UInt64
    public var missingMs: Double

    public init(
        id: Int,
        hand: ObservedHand,
        pinching: Bool = false,
        pinchStarted: Bool = false,
        pinchEnded: Bool = false,
        pinchFill: Double = 0,
        fourFingerPinching: Bool = false,
        fourFingerStarted: Bool = false,
        fourFingerEnded: Bool = false,
        fourFingerSpread: Double = 0,
        prevIndexTip: Vec2? = nil,
        prevMiddleTip: Vec2? = nil,
        prevRingTip: Vec2? = nil,
        prevLittleTip: Vec2? = nil,
        lastSeenSequence: UInt64 = 0,
        missingMs: Double = 0
    ) {
        self.id = id
        self.hand = hand
        self.pinching = pinching
        self.pinchStarted = pinchStarted
        self.pinchEnded = pinchEnded
        self.pinchFill = pinchFill
        self.fourFingerPinching = fourFingerPinching
        self.fourFingerStarted = fourFingerStarted
        self.fourFingerEnded = fourFingerEnded
        self.fourFingerSpread = fourFingerSpread
        self.prevIndexTip = prevIndexTip
        self.prevMiddleTip = prevMiddleTip
        self.prevRingTip = prevRingTip
        self.prevLittleTip = prevLittleTip
        self.lastSeenSequence = lastSeenSequence
        self.missingMs = missingMs
    }
}

/// One consumed hand-tracking result. Identified by `sequence` so the render
/// loop cannot re-process the same snapshot.
public struct HandFrame: Equatable, Sendable {
    public var sequence: UInt64
    public var timestamp: TimeInterval
    public var tracks: [HandTrack]
    public var viewSize: Vec2

    public init(sequence: UInt64, timestamp: TimeInterval, tracks: [HandTrack], viewSize: Vec2) {
        self.sequence = sequence
        self.timestamp = timestamp
        self.tracks = tracks
        self.viewSize = viewSize
    }
}
