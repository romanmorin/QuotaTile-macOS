import AppKit

/// Severity of a verified, unrounded remaining percentage.
public enum UsageSeverity: Equatable, Sendable {
    case unavailable
    case normal
    case low
    case critical

    public init(remaining: Double?) {
        guard let remaining, remaining.isFinite, (0...100).contains(remaining) else {
            self = .unavailable
            return
        }
        if remaining <= 10 { self = .critical }
        else if remaining <= 20 { self = .low }
        else { self = .normal }
    }

    public var color: NSColor {
        switch self {
        case .unavailable: .separatorColor
        case .normal: .controlAccentColor
        case .low: .systemOrange
        case .critical: .systemRed
        }
    }
}
