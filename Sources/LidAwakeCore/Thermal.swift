import Foundation

/// The Mac's thermal pressure, mirroring `ProcessInfo.ThermalState`.
public enum ThermalLevel: String, Codable, Comparable, CaseIterable, Sendable {
    case nominal, fair, serious, critical

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .critical
        }
    }

    public static func current() -> ThermalLevel { ThermalLevel(ProcessInfo.processInfo.thermalState) }

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rank < b.rank }
}

/// Heat rule: allow sleep once the Mac reaches this thermal level.
public enum HeatLevel: String, Codable, CaseIterable, Sendable {
    case off, serious, critical

    /// The thermal level that trips the rule, or nil when the rule is off.
    public var threshold: ThermalLevel? {
        switch self {
        case .off: return nil
        case .serious: return .serious
        case .critical: return .critical
        }
    }

    public func isTripped(by thermal: ThermalLevel) -> Bool { threshold.map { thermal >= $0 } ?? false }
}
