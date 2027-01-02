import Foundation

/// Which instrument the strings sound like.
public enum Instrument: String, CaseIterable, Sendable, Identifiable {
    case acousticGuitar
    case electricGuitar
    case harp

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .acousticGuitar: return "Acoustic"
        case .electricGuitar: return "Electric"
        case .harp: return "Harp"
        }
    }

    public static let `default` = Instrument.acousticGuitar
}
