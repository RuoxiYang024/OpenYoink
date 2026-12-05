import Foundation

/// Three-tier sensitivity for the drag edge trigger.
enum TriggerSensitivity: String, CaseIterable, Sendable, Codable {
    /// Hardest to trigger (longest dwell, narrowest band).
    case low
    case medium
    /// Easiest to trigger.
    case high
}

extension TriggerSensitivity {
    /// Dwell time before the drag edge trigger fires (low 0.4 s, medium 0.2 s,
    /// high 0.1 s; higher sensitivity = shorter dwell).
    var edgeDwellTime: TimeInterval {
        switch self {
        case .low: return 0.4
        case .medium: return 0.2
        case .high: return 0.1
        }
    }

    /// Width of the edge band in points (low 6, medium 10, high 16).
    var edgeBandWidth: CGFloat {
        switch self {
        case .low: return 6
        case .medium: return 10
        case .high: return 16
        }
    }
}
