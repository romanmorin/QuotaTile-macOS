import Foundation

/// Validates only the project's %@, %ld, %% and positional-reordering syntax.
enum LocalizationResourceValidation {
    enum Argument: Equatable { case object, integer }

    static func arguments(in value: String) -> [Argument]? {
        let characters = Array(value)
        var cursor = 0
        var positional: Bool?
        var arguments: [Int: Argument] = [:]
        while cursor < characters.count {
            guard characters[cursor] == "%" else { cursor += 1; continue }
            cursor += 1
            guard cursor < characters.count else { return nil }
            if characters[cursor] == "%" { cursor += 1; continue }
            let start = cursor
            while cursor < characters.count, characters[cursor].isASCII,
                  characters[cursor].isNumber { cursor += 1 }
            let hasIndex = cursor > start
            let index: Int
            if hasIndex {
                guard characters[start] != "0", cursor < characters.count,
                      characters[cursor] == "$",
                      let parsed = Int(String(characters[start..<cursor])), parsed > 0 else { return nil }
                index = parsed
                cursor += 1
            } else { index = arguments.count + 1 }
            if let positional, positional != hasIndex { return nil }
            positional = hasIndex
            guard cursor < characters.count else { return nil }
            let argument: Argument
            if characters[cursor] == "@" {
                argument = .object
                cursor += 1
            } else if characters[cursor] == "l", cursor + 1 < characters.count,
                      characters[cursor + 1] == "d" {
                argument = .integer
                cursor += 2
            } else { return nil }
            guard arguments[index] == nil else { return nil }
            arguments[index] = argument
        }
        guard !arguments.isEmpty else { return [] }
        // No gaps, duplicate argument references or out-of-range positions.
        guard Set(arguments.keys) == Set(1...arguments.count) else { return nil }
        return (1...arguments.count).compactMap { arguments[$0] }
    }

    static func isValid(table: [String: [String: String]]) -> Bool {
        guard Set(table.keys) == Set(AppLanguage.resourceIDs),
              let english = table[AppLanguage.en.rawValue], !english.isEmpty else { return false }
        let keys = Set(english.keys)
        for strings in table.values {
            guard Set(strings.keys) == keys else { return false }
            for (key, value) in strings {
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let expected = arguments(in: key),
                      let actual = arguments(in: value), actual == expected else { return false }
            }
        }
        return true
    }

    static func isValid(manifest: [String: Any]) -> Bool {
        guard manifest["CFBundleDevelopmentRegion"] as? String == AppLanguage.en.rawValue,
              let localizations = manifest["CFBundleLocalizations"] as? [String] else { return false }
        return localizations.count == AppLanguage.resourceIDs.count &&
            Set(localizations) == Set(AppLanguage.resourceIDs)
    }
}
