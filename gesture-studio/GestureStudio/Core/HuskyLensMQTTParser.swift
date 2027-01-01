import Foundation

/// Parsed HuskyLens Hand Recognition (algorithm 8) message from MQTT topic `usr/result/8`.
public struct HuskyLensHandMessage: Equatable, Sendable {
    public var algorithm: Int
    public var maxID: Int
    public var hands: [HuskyLensHand]
    public var rawJSON: String

    public init(algorithm: Int, maxID: Int, hands: [HuskyLensHand], rawJSON: String) {
        self.algorithm = algorithm
        self.maxID = maxID
        self.hands = hands
        self.rawJSON = rawJSON
    }
}

public struct HuskyLensHand: Equatable, Sendable {
    public var id: Int
    public var xCenter: Double
    public var yCenter: Double
    public var width: Double
    public var height: Double
    public var name: String
    /// 21 keypoints in MediaPipe / DFRobot order (wrist … pinky tip), video-pixel coords.
    public var joints: [Vec2]

    public init(
        id: Int,
        xCenter: Double,
        yCenter: Double,
        width: Double,
        height: Double,
        name: String,
        joints: [Vec2]
    ) {
        self.id = id
        self.xCenter = xCenter
        self.yCenter = yCenter
        self.width = width
        self.height = height
        self.name = name
        self.joints = joints
    }
}

public enum HuskyLensJointName: String, CaseIterable, Sendable {
    case wrist
    case thumbCMC = "thumb_cmc"
    case thumbMCP = "thumb_mcp"
    case thumbIP = "thumb_ip"
    case thumbTip = "thumb_tip"
    case indexMCP = "index_finger_mcp"
    case indexPIP = "index_finger_pip"
    case indexDIP = "index_finger_dip"
    case indexTip = "index_finger_tip"
    case middleMCP = "middle_finger_mcp"
    case middlePIP = "middle_finger_pip"
    case middleDIP = "middle_finger_dip"
    case middleTip = "middle_finger_tip"
    case ringMCP = "ring_finger_mcp"
    case ringPIP = "ring_finger_pip"
    case ringDIP = "ring_finger_dip"
    case ringTip = "ring_finger_tip"
    case pinkyMCP = "pinky_finger_mcp"
    case pinkyPIP = "pinky_finger_pip"
    case pinkyDIP = "pinky_finger_dip"
    case pinkyTip = "pinky_finger_tip"

    public var jointIndex: JointIndex {
        switch self {
        case .wrist: return .wrist
        case .thumbCMC: return .thumbCMC
        case .thumbMCP: return .thumbMP
        case .thumbIP: return .thumbIP
        case .thumbTip: return .thumbTip
        case .indexMCP: return .indexMCP
        case .indexPIP: return .indexPIP
        case .indexDIP: return .indexDIP
        case .indexTip: return .indexTip
        case .middleMCP: return .middleMCP
        case .middlePIP: return .middlePIP
        case .middleDIP: return .middleDIP
        case .middleTip: return .middleTip
        case .ringMCP: return .ringMCP
        case .ringPIP: return .ringPIP
        case .ringDIP: return .ringDIP
        case .ringTip: return .ringTip
        case .pinkyMCP: return .littleMCP
        case .pinkyPIP: return .littlePIP
        case .pinkyDIP: return .littleDIP
        case .pinkyTip: return .littleTip
        }
    }
}

/// Parses HuskyLens MQTT JSON. Drops exact duplicate payloads.
public final class HuskyLensMQTTParser: @unchecked Sendable {
    public static let handTopic = "usr/result/8"
    public static let videoWidth = 1280.0
    public static let videoHeight = 720.0

    private var lastCanonical: Data?

    public init() {}

    public func reset() { lastCanonical = nil }

    /// Returns nil for malformed JSON, empty identical duplicates, or non-hand algorithms.
    public func parse(payload: String) -> HuskyLensHandMessage? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        guard let canonical = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            return nil
        }
        if canonical == lastCanonical { return nil }
        let algorithm = intValue(obj["algorithm"]) ?? 8
        guard algorithm == 8 else { return nil }
        let maxID = intValue(obj["max_id"]) ?? 0
        let results = obj["results"] as? [Any] ?? []
        var hands: [HuskyLensHand] = []
        for item in results {
            guard let dict = item as? [String: Any],
                  let hand = parseHand(dict) else { continue }
            hands.append(hand)
        }
        lastCanonical = canonical
        return HuskyLensHandMessage(
            algorithm: algorithm,
            maxID: maxID,
            hands: hands,
            rawJSON: trimmed
        )
    }

    /// Parse without mutating duplicate state (for tests / batch).
    public static func parseOnce(_ payload: String) -> HuskyLensHandMessage? {
        HuskyLensMQTTParser().parse(payload: payload)
    }

    private func parseHand(_ dict: [String: Any]) -> HuskyLensHand? {
        let id = intValue(dict["id"]) ?? 0
        let xCenter = doubleValue(dict["xCenter"]) ?? 0
        let yCenter = doubleValue(dict["yCenter"]) ?? 0
        let width = doubleValue(dict["width"]) ?? 0
        let height = doubleValue(dict["height"]) ?? 0
        let name = dict["name"] as? String ?? ""
        var joints = [Vec2](repeating: .zero, count: 21)

        if let named = parseNamedJoints(dict) {
            joints = named
        } else if let extended = parseExtendedJoints(dict["extended"]) {
            joints = extended
        } else {
            // Empty / box-only result — still accept with zeros if id present.
            return HuskyLensHand(
                id: id, xCenter: xCenter, yCenter: yCenter,
                width: width, height: height, name: name, joints: joints
            )
        }
        return HuskyLensHand(
            id: id, xCenter: xCenter, yCenter: yCenter,
            width: width, height: height, name: name, joints: joints
        )
    }

    private func parseNamedJoints(_ dict: [String: Any]) -> [Vec2]? {
        var joints = [Vec2](repeating: .zero, count: 21)
        var found = 0
        for name in HuskyLensJointName.allCases {
            guard let pair = dict[name.rawValue] as? [Any], pair.count >= 2,
                  let x = doubleValue(pair[0]), let y = doubleValue(pair[1]) else { continue }
            joints[name.jointIndex.rawValue] = Vec2(x, y)
            found += 1
        }
        return found >= 5 ? joints : nil
    }

    /// `extended`: 84 bytes as JSON number array, or base64 string of 84 LE int16 pairs.
    private func parseExtendedJoints(_ value: Any?) -> [Vec2]? {
        guard let value else { return nil }
        var bytes: [UInt8] = []
        if let arr = value as? [Any] {
            bytes = arr.compactMap { intValue($0).map { UInt8(truncatingIfNeeded: $0) } }
        } else if let str = value as? String {
            if let data = Data(base64Encoded: str) {
                bytes = [UInt8](data)
            } else {
                // Hex dump fallback
                let hex = str.replacingOccurrences(of: " ", with: "")
                if hex.count == 168, let data = Data(hexString: hex) {
                    bytes = [UInt8](data)
                }
            }
        }
        guard bytes.count >= 84 else { return nil }
        var joints = [Vec2](repeating: .zero, count: 21)
        for i in 0..<21 {
            let o = i * 4
            let x = Int16(bitPattern: UInt16(bytes[o]) | (UInt16(bytes[o + 1]) << 8))
            let y = Int16(bitPattern: UInt16(bytes[o + 2]) | (UInt16(bytes[o + 3]) << 8))
            joints[i] = Vec2(Double(x), Double(y))
        }
        return joints
    }

    private func intValue(_ any: Any?) -> Int? {
        switch any {
        case let i as Int: return i
        case let i as Int64: return Int(i)
        case let d as Double: return Int(d)
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s)
        default: return nil
        }
    }

    private func doubleValue(_ any: Any?) -> Double? {
        switch any {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let i as Int64: return Double(i)
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }
}

private extension Data {
    init?(hexString: String) {
        let chars = Array(hexString)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            let pair = String(chars[i..<i + 2])
            guard let b = UInt8(pair, radix: 16) else { return nil }
            bytes.append(b)
            i += 2
        }
        self = Data(bytes)
    }
}

public enum MirrorMapping {
    /// Mirror a video-pixel point horizontally in a frame of `width`.
    public static func mirrorVideoPoint(_ p: Vec2, width: Double) -> Vec2 {
        Vec2(width - p.x, p.y)
    }

    public static func mirrorJoints(_ joints: [Vec2], width: Double) -> [Vec2] {
        joints.map { mirrorVideoPoint($0, width: width) }
    }

    /// Map video pixels into a view with aspect-fill, optionally mirrored first.
    public static func videoPointToView(
        _ videoPoint: Vec2,
        videoSize: Vec2,
        viewSize: Vec2,
        mirrored: Bool
    ) -> Vec2 {
        let p = mirrored ? mirrorVideoPoint(videoPoint, width: videoSize.x) : videoPoint
        let nx = p.x / max(videoSize.x, 1)
        let ny = p.y / max(videoSize.y, 1)
        return PreviewMapping.captureDevicePointToView(
            Vec2(nx, ny),
            videoSize: videoSize,
            viewSize: viewSize,
            mirrored: false // already mirrored in video space
        )
    }
}
