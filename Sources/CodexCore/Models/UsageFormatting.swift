import Foundation

public enum UsageFormatting {
    public static func percent(_ remaining: Double, locale: Locale = .current) -> String {
        (remaining / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
}
