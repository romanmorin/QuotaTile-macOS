import Foundation

public enum DiagnosticSanitizer {
    public static func identifier(_ value: String?) -> String {
        guard let value, value.count <= 60, !value.isEmpty,
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }) else { return "Unavailable / redacted" }
        return value
    }
}
