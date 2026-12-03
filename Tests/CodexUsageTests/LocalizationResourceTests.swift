import XCTest
@testable import CodexUsage

final class LocalizationResourceTests: XCTestCase {
    func testProjectFormatsAcceptLiteralPercentAndTypedPositionalReordering() {
        let source = LocalizationResourceValidation.arguments(in: "%@ has %ld items (100%%)")
        XCTAssertEqual(source, [.object, .integer])
        XCTAssertEqual(LocalizationResourceValidation.arguments(in: "%2$ld items for %1$@ (100%%)"), source)
        XCTAssertEqual(String(format: "%2$ld items for %1$@ (100%%)", "Codex", 7), "7 items for Codex (100%)")
        XCTAssertEqual(LocalizationResourceValidation.arguments(in: "No format"), [])
        XCTAssertEqual(LocalizationResourceValidation.arguments(in: "100%%"), [])
        XCTAssertEqual(LocalizationResourceValidation.arguments(in: "%ldh %ldm"), [.integer, .integer])
    }

    func testMalformedUnsafeOrAmbiguousFormatsAreRejectedWithoutFormattingThem() {
        for value in ["%", "%s", "%d", "%n", "%lld", "%f", "%*ld", "%02ld", "%1$",
                      "%0$@", "%01$@", "%2$@", "%1$@ %1$@", "%1$@ %3$ld",
                      "%1$@ %ld", "%@ %2$ld", "%999999999999999999999$@"] {
            XCTAssertNil(LocalizationResourceValidation.arguments(in: value), value)
        }
    }

    func testResourceGateRejectsIncompleteEmptyExtraAndWrongTypeOrIndexTables() {
        let valid = Localizer.translations
        XCTAssertTrue(LocalizationResourceValidation.isValid(table: valid))
        var changed = valid
        changed.removeValue(forKey: "ja")
        XCTAssertFalse(LocalizationResourceValidation.isValid(table: changed))
        changed = valid; changed["zh-Hant"] = valid["zh-Hans"]
        XCTAssertFalse(LocalizationResourceValidation.isValid(table: changed))
        for value in ["", " \n", "%ld", "%2$@", "%1$ld", "%1$@ %1$@", "%@ %ld"] {
            changed = valid; changed["ja"]?["%@ remaining"] = value
            XCTAssertFalse(LocalizationResourceValidation.isValid(table: changed), value)
        }
        changed = valid; changed["ja"]?.removeValue(forKey: "Settings")
        XCTAssertFalse(LocalizationResourceValidation.isValid(table: changed))
        changed = valid; changed["ja"]?["Unexpected key"] = "Extra"
        XCTAssertFalse(LocalizationResourceValidation.isValid(table: changed))
        changed = valid; changed["ja"]?["Usage %@ · Verified %@"] = "%2$@ · %1$@"
        XCTAssertTrue(LocalizationResourceValidation.isValid(table: changed))
        changed = valid; changed["ja"]?["Usage %@ · Verified %@"] = "%2$ld · %1$@"
        XCTAssertFalse(LocalizationResourceValidation.isValid(table: changed))
    }

    func testSourceManifestAndDevelopmentLanguageMatchCanonicalResources() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let manifest = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertTrue(LocalizationResourceValidation.isValid(manifest: manifest))
        XCTAssertEqual(Set(AppLanguage.resourceIDs), Set(Localizer.translations.keys))
        let package = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        XCTAssertTrue(package.contains("defaultLocalization: \"en-US\""))
        var changed = manifest
        changed["CFBundleDevelopmentRegion"] = "en"
        XCTAssertFalse(LocalizationResourceValidation.isValid(manifest: changed))
        changed = manifest; changed["CFBundleLocalizations"] = AppLanguage.resourceIDs + ["de"]
        XCTAssertFalse(LocalizationResourceValidation.isValid(manifest: changed))
        changed = manifest; changed["CFBundleLocalizations"] = AppLanguage.resourceIDs.filter { $0 != "ko" }
        XCTAssertFalse(LocalizationResourceValidation.isValid(manifest: changed))
        changed = manifest; changed["CFBundleLocalizations"] = AppLanguage.resourceIDs + ["zh-Hant"]
        XCTAssertFalse(LocalizationResourceValidation.isValid(manifest: changed))
    }

    func testEnglishAndEveryTranslationMustPreserveStableCallerKeyArguments() {
        for wrongFormat in ["%ld left", "Remaining allowance"] {
            var changed = Localizer.translations
            for language in AppLanguage.resourceIDs {
                changed[language]?["%@ remaining"] = wrongFormat
            }
            // The stable key is the Swift caller's contract even if every value agrees.
            XCTAssertFalse(LocalizationResourceValidation.isValid(table: changed), wrongFormat)
        }
    }
}
