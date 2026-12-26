import XCTest
import Combine
import CodexCore
@testable import CodexUsage

@MainActor final class LocalizationTests: XCTestCase {
    func testAllBundledLanguagesAndFormatArgumentsMatch() throws {
        let table = Localizer.translations
        let english = try XCTUnwrap(table["en-US"])
        XCTAssertEqual(Set(table.keys), Set(AppLanguage.resourceIDs))
        XCTAssertGreaterThan(english.count, 100)
        XCTAssertTrue(LocalizationResourceValidation.isValid(table: table))
        for language in AppLanguage.resourceIDs {
            let strings = try XCTUnwrap(table[language])
            XCTAssertEqual(Set(strings.keys), Set(english.keys))
            for (key, value) in strings {
                XCTAssertFalse(value.isEmpty)
                XCTAssertEqual(LocalizationResourceValidation.arguments(in: try XCTUnwrap(english[key])),
                               LocalizationResourceValidation.arguments(in: value), "\(language): \(key)")
            }
        }
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["fr-FR", "de-DE"]), "fr")
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["ja-JP"]), "ja")
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["en_GB", "ru-RU"]), "en-US")
        XCTAssertEqual(AppLanguage.system.resolved(preferred: []), "en-US")
        XCTAssertEqual(AppLanguage.ru.resolved(preferred: ["de-DE"]), "ru")
    }
    func testEnglishUSIdentityAndLegacySavedChoiceMigration() throws {
        XCTAssertEqual(AppLanguage.en.rawValue, "en-US")
        XCTAssertEqual(AppLanguage.en.title, "English (US)")
        XCTAssertEqual(Localizer(language: .en).text("Icon colour"), "Icon color")
        XCTAssertEqual(Localizer(language: .en).text("Percentage colour"), "Percentage color")
        XCTAssertEqual(Localizer(language: .system, preferredLanguages: ["ar-SA"]).text("Icon colour"), "Icon color")
        XCTAssertEqual(Localizer(language: .de).text("Icon colour"), "Symbolfarbe")
        XCTAssertEqual(Localizer(language: .ru).text("Icon colour"), "Цвет значка")
        for (saved, expected) in [("en", AppLanguage.en), ("en-US", .en), ("system", .system),
                                  ("de", .de), ("ru", .ru), ("unknown", .system)] {
            let name = "CodexUsage.LanguageMigrationTests." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.set(saved, forKey: "appLanguage")
            let store = UsageStore(defaults: defaults, schedulingEnabled: false)
            defer { store.shutdown() }
            XCTAssertEqual(store.language, expected)
            XCTAssertEqual(defaults.string(forKey: "appLanguage"), saved, "Loading must not rewrite a saved choice")
            store.language = .en
            XCTAssertEqual(defaults.string(forKey: "appLanguage"), "en-US")
        }
        let name = "CodexUsage.MissingLanguageTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UsageStore(defaults: defaults, schedulingEnabled: false)
        defer { store.shutdown() }
        XCTAssertEqual(store.language, .system)
        XCTAssertNil(defaults.object(forKey: "appLanguage"))
    }
    func testSettingsLanguageOrderHasSystemFirstAndCollatesNativeNames() {
        XCTAssertEqual(AppLanguage.settingsOrder.map(\.title),
                       ["System", "Deutsch", "English (US)", "Español", "Français", "Italiano", "Português",
                        "Türkçe", "Русский", "Українська", "한국어", "日本語", "简体中文"])
        XCTAssertEqual(Set(AppLanguage.settingsOrder), Set(AppLanguage.allCases))
    }
    func testCanonicalLanguageChoicesAndSavedIDsRemainExplicitWithoutRewriting() throws {
        XCTAssertEqual(AppLanguage.allCases.map(\.rawValue),
                       ["system", "en-US", "de", "ru", "uk", "es", "it", "fr", "tr", "pt-BR", "zh-Hans", "ja", "ko"])
        XCTAssertEqual(AppLanguage.allCases.map(\.title),
                       ["System", "English (US)", "Deutsch", "Русский", "Українська", "Español", "Italiano",
                        "Français", "Türkçe", "Português", "简体中文", "日本語", "한국어"])
        for saved in AppLanguage.allCases.map(\.rawValue) + ["en", "zh-Hant", "pt-PT", "invalid"] {
            let name = "CodexUsage.M2SavedLanguage." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.set(saved, forKey: "appLanguage")
            defaults.set("untouched", forKey: "unrelatedPreference")
            let before = defaults.persistentDomain(forName: name) as NSDictionary?
            let store = UsageStore(defaults: defaults, schedulingEnabled: false)
            defer { store.shutdown() }
            XCTAssertEqual(store.language, AppLanguage.saved(saved))
            XCTAssertTrue(AppLanguage.settingsOrder.contains(store.language))
            XCTAssertEqual(defaults.string(forKey: "appLanguage"), saved)
            XCTAssertEqual(defaults.persistentDomain(forName: name) as NSDictionary?, before)
            if let explicit = AppLanguage(rawValue: saved) { XCTAssertEqual(store.language, explicit) }
        }
        XCTAssertEqual(AppLanguage.saved("en"), .en)
        XCTAssertEqual(AppLanguage.saved("zh-Hant"), .system)
        XCTAssertEqual(AppLanguage.saved("pt-PT"), .system)
    }
    func testOrderedSystemResolutionHonorsChineseScriptBeforeRegion() {
        let mapping: [(String, String)] = [
            ("en", "en-US"), ("EN_gb", "en-US"), ("en-AU", "en-US"),
            ("de-AT", "de"), ("ru-RU", "ru"), ("uk-UA", "uk"), ("es-MX", "es"),
            ("it-IT", "it"), ("fr-CA", "fr"), ("tr-TR", "tr"),
            ("pt", "pt-BR"), ("pt-PT", "pt-BR"), ("PT_br", "pt-BR"),
            ("ja-JP", "ja"), ("ko-KR", "ko"), ("zh", "zh-Hans"),
            ("zh-CN", "zh-Hans"), ("zh-SG", "zh-Hans"), ("zh_Hans", "zh-Hans"),
            ("zh-Hans-TW", "zh-Hans"), ("zh-Hans-HK", "zh-Hans"), ("ZH_hAnS_mo", "zh-Hans")
        ]
        for (preferred, expected) in mapping {
            XCTAssertEqual(AppLanguage.system.resolved(preferred: [preferred, "de-DE"]), expected, preferred)
        }
        for unsupported in ["zh-Hant", "zh-Hant-CN", "zh-Hant-TW", "zh-Hant-HK", "zh-Hant-MO",
                            "zh-TW", "zh-HK", "zh-MO", "zh-Latn-CN", "ar-SA", "", "xx-ZZ"] {
            XCTAssertEqual(AppLanguage.system.resolved(preferred: [unsupported, "uk-UA", "en-US"]), "uk", unsupported)
        }
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["zh-Hant-CN", "pt-PT", "ja-JP"]), "pt-BR")
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["ar-SA", "zh-TW", "ko-KR"]), "ko")
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["zh-Hant", "ar-SA"]), "en-US")
        XCTAssertEqual(AppLanguage.system.resolved(preferred: []), "en-US")
        XCTAssertEqual(AppLanguage.zhHans.resolved(preferred: ["zh-Hant", "de-DE"]), "zh-Hans")
    }
    func testExpandedFormattingLocalesPreserveSystemRegionsAndScriptCompatibility() {
        for (language, code, region) in [(AppLanguage.en, "en", "US"), (.ptBR, "pt", "BR")] {
            let explicit = Localizer(language: language, formattingLocale: Locale(identifier: "de_DE"))
            XCTAssertEqual(explicit.locale.language.languageCode?.identifier, code)
            XCTAssertEqual(explicit.locale.region?.identifier, region)
        }
        for identifier in ["pt_PT", "fr_CA", "ja_JP", "zh_Hans_SG", "uk_UA@numbers=latn"] {
            let current = Locale(identifier: identifier)
            let system = Localizer(language: .system, preferredLanguages: [identifier], formattingLocale: current)
            XCTAssertEqual(system.locale, current, identifier)
        }
        let chinese = Localizer(language: .system, preferredLanguages: ["zh-Hans-TW"],
                                formattingLocale: Locale(identifier: "zh_Hant_TW"))
        XCTAssertEqual(chinese.resolvedLanguageID, "zh-Hans")
        XCTAssertEqual(chinese.locale.language.script?.identifier, "Hans")
        XCTAssertEqual(chinese.locale.region?.identifier, "TW")
        let portuguese = Localizer(language: .system, preferredLanguages: ["pt-PT"],
                                   formattingLocale: Locale(identifier: "de_DE"))
        XCTAssertEqual(portuguese.resolvedLanguageID, "pt-BR")
        XCTAssertEqual(portuguese.locale.language.languageCode?.identifier, "pt")
        XCTAssertEqual(portuguese.locale.region?.identifier, "DE")
        XCTAssertFalse(portuguese.locale.identifier.contains("BR_DE"))
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            let localizer = Localizer(language: language, formattingLocale: Locale(identifier: language.rawValue))
            XCTAssertFalse(localizer.date(date).isEmpty)
            XCTAssertFalse(localizer.time(date).isEmpty)
            XCTAssertFalse(localizer.compactReset(date).isEmpty)
            XCTAssertFalse(localizer.percent(37).isEmpty)
            let formatter = DateFormatter(); formatter.locale = localizer.locale
            formatter.dateStyle = .short; formatter.timeStyle = .short
            XCTAssertEqual(localizer.date(date), formatter.string(from: date))
        }
    }
    func testResetAndVerificationUseTheMacClockAndLocalCalendarYear() throws {
        let iso = ISO8601DateFormatter()
        let now = try XCTUnwrap(iso.date(from: "2026-12-31T23:15:00Z"))
        let reset = try XCTUnwrap(iso.date(from: "2027-01-01T01:30:45Z"))
        let pacific = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func readable(_ value: String) -> String {
            value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        for (localeID, localTime, localSeconds, utcTime) in [
            ("en-GB-u-hc-h12", "5:30 PM", "5:30:45 PM", "1:30 AM"),
            ("en-GB-u-hc-h23", "17:30", "17:30:45", "01:30"),
        ] {
            let clockLocale = Locale(identifier: localeID)
            let local = Localizer(language: .en, formattingLocale: clockLocale, timeZone: pacific)
            let crossYear = Localizer(language: .en, formattingLocale: clockLocale, timeZone: utc)
            XCTAssertEqual(readable(local.time(reset)), localTime)
            XCTAssertTrue(readable(local.date(reset)).contains(localTime))
            XCTAssertTrue(readable(local.date(reset, seconds: true)).contains(localSeconds))
            XCTAssertEqual(readable(local.compactReset(reset, now: now)), "Dec 31 at " + localTime)
            let nextYear = readable(crossYear.compactReset(reset, now: now))
            XCTAssertTrue(nextYear.contains("Jan 1, 27"), nextYear)
            XCTAssertTrue(nextYear.hasSuffix(utcTime), nextYear)
            XCTAssertEqual(readable(crossYear.time(reset)), utcTime)
        }

        let japanese = Localizer(language: .ja, formattingLocale: Locale(identifier: "en-US-u-hc-h12"),
                                 timeZone: utc)
        XCTAssertTrue(japanese.compactReset(reset, now: now).contains("午前1:30"))
        XCTAssertTrue(japanese.date(reset, seconds: true).contains("午前1:30:45"))
        XCTAssertEqual(japanese.time(reset), "午前1:30")
    }

    func testTranslationIdentityAndFormattingLocaleRemainSeparate() {
        let explicit = Localizer(language: .en, preferredLanguages: ["de-DE"],
                                 formattingLocale: Locale(identifier: "de_DE"))
        XCTAssertEqual(explicit.resolvedLanguageID, "en-US")
        XCTAssertEqual(explicit.locale.language.languageCode?.identifier, "en")
        XCTAssertEqual(explicit.locale.region?.identifier, "US")
        for identifier in ["en_GB", "en_US@numbers=arab"] {
            let current = Locale(identifier: identifier)
            let system = Localizer(language: .system, preferredLanguages: ["en-GB"], formattingLocale: current)
            XCTAssertEqual(system.resolvedLanguageID, "en-US")
            XCTAssertEqual(system.locale, current, "Compatible System formatting must remain intact")
        }
        for (preferred, expectedCode) in [(["en-GB"], "en"), (["de-DE"], "de"), (["ru-RU"], "ru"), (["ja-JP"], "ja")] {
            let system = Localizer(language: .system, preferredLanguages: preferred,
                                   formattingLocale: Locale(identifier: "fr_CA"))
            XCTAssertEqual(system.locale.language.languageCode?.identifier, expectedCode)
            XCTAssertEqual(system.locale.region?.identifier, "CA")
            XCTAssertFalse(system.locale.identifier.contains("US_CA"))
        }
        let german = Localizer(language: .de, formattingLocale: Locale(identifier: "en_US"))
        XCTAssertEqual(german.resolvedLanguageID, "de")
        XCTAssertEqual(german.locale.language.languageCode?.identifier, "de")
        XCTAssertEqual(german.text("Settings"), "Einstellungen")
    }
    func testDefaultsAndSavedChoicesPreserveIntervalAndIcon() throws {
        let name = "CodexUsage.SettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = UsageStore(defaults: defaults, schedulingEnabled: false)
        defer { first.shutdown() }
        XCTAssertEqual(first.interval, 5)
        XCTAssertTrue(first.showIcon)
        XCTAssertTrue(first.touchBarEnabled)
        XCTAssertTrue(first.automaticTouchBar)
        XCTAssertEqual(first.language, .system)
        first.interval = 15
        first.showIcon = false
        first.touchBarEnabled = false
        first.automaticTouchBar = false
        first.language = .ru
        let second = UsageStore(defaults: defaults, schedulingEnabled: false)
        defer { second.shutdown() }
        XCTAssertEqual(second.interval, 15)
        XCTAssertFalse(second.showIcon)
        XCTAssertFalse(second.touchBarEnabled)
        XCTAssertFalse(second.automaticTouchBar)
        XCTAssertEqual(second.language, .ru)
    }
    func testIconActionNamesAreLocalizedWithoutEllipses() {
        for (language, settings, quit) in [(AppLanguage.en, "Settings", "Quit"), (.de, "Einstellungen", "Beenden"), (.ru, "Настройки", "Выйти")] {
            let localizer = Localizer(language: language)
            XCTAssertEqual(localizer.text("Settings"), settings)
            XCTAssertEqual(localizer.text("Quit"), quit)
            XCTAssertNil(Localizer.translations[language.rawValue]?["Settings…"])
        }
    }
    func testLanguageUpdatesErrorsWithoutReadingAccountOrRescheduling() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        store.refresh(); await gate.waitForStart()
        await gate.finish(.failure(ClientError.signedOut)); await store.waitForRefresh()
        let next = store.nextRefreshAt
        store.language = .ru
        XCTAssertEqual(store.error, "Вход в Codex не выполнен.")
        store.language = .de
        XCTAssertEqual(store.error, "Codex ist nicht angemeldet.")
        XCTAssertEqual(store.nextRefreshAt, next)
        let count = await gate.calls; XCTAssertEqual(count, 1)
        XCTAssertNil(store.lastVerifiedAt)
    }
    func testClockAndLocaleInvalidationPreservesVerifiedStateAndScheduling() async throws {
        let gate = FetchGate()
        let clock = UsageStoreTests.Clock()
        let store = try isolatedUsageStore(gate, testCase: self, clock: clock)
        defer { store.shutdown() }
        store.refresh(); await gate.waitForStart()
        let snapshot = try UsageStoreTests().snapshot(clock: clock, usageJSON:
            #"{"rateLimits":{"primary":{"usedPercent":17,"resetsAt":1800000000}}}"#)
        await gate.finish(.success(snapshot)); await store.waitForRefresh()
        let next = store.nextRefreshAt
        let reset = try XCTUnwrap(store.visibleSnapshot?.usage.main?.primary?.resetDate)
        let utc = Localizer(language: .en, timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: 0)))
        let east = Localizer(language: .en, timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: 7200)))
        XCTAssertNotEqual(utc.compactReset(reset), east.compactReset(reset))
        XCTAssertNotEqual(utc.time(snapshot.fetchedAt), east.time(snapshot.fetchedAt))
        var notifications = 0
        let observer = store.objectWillChange.sink { notifications += 1 }
        store.refreshPresentationLocale()
        XCTAssertEqual(notifications, 1)
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.resetDate, reset)
        XCTAssertEqual(store.snapshot?.fetchedAt, snapshot.fetchedAt)
        XCTAssertEqual(store.visibleSnapshot?.plan, snapshot.plan)
        XCTAssertEqual(store.lastVerifiedAt, snapshot.fetchedAt)
        XCTAssertEqual(store.lastUsageAt, snapshot.fetchedAt)
        XCTAssertEqual(store.nextRefreshAt, next)
        XCTAssertFalse(store.refreshing)
        XCTAssertNil(store.error)
        store.language = .en
        let explicitNotifications = notifications
        store.refreshPresentationLocale()
        XCTAssertEqual(notifications, explicitNotifications + 1, "Explicit languages still follow the Mac clock")
        XCTAssertEqual(store.language, .en)
        XCTAssertEqual(store.visibleSnapshot?.fetchedAt, snapshot.fetchedAt)
        XCTAssertEqual(store.nextRefreshAt, next)
        let calls = await gate.calls
        XCTAssertEqual(calls, 1)
        withExtendedLifetime(observer) {}
    }
    func testAllLanguageChoicesPreserveFailureBackoffAndAccountFetchBoundary() async throws {
        let gate = FetchGate(); let clock = UsageStoreTests.Clock()
        let store = try isolatedUsageStore(gate, testCase: self, clock: clock)
        defer { store.shutdown() }
        for _ in 0..<3 {
            store.refresh(); await gate.waitForStart()
            await gate.finish(.failure(ClientError.timeout)); await store.waitForRefresh()
        }
        let deadline = store.nextRefreshAt
        let delay = store.nextRefreshDelay
        XCTAssertEqual(delay, 1200)
        for language in AppLanguage.allCases {
            store.language = language
            store.refreshPresentationLocale()
            await Task.yield()
            XCTAssertEqual(store.nextRefreshAt, deadline)
            XCTAssertEqual(store.nextRefreshDelay, delay)
            XCTAssertNil(store.snapshot)
            XCTAssertNil(store.lastVerifiedAt)
            XCTAssertNil(store.lastUsageAt)
            XCTAssertEqual(store.error, store.localizer.clientError(.timeout))
            XCTAssertEqual(store.usageStateLabel, store.text("Unavailable"))
            XCTAssertFalse(store.refreshing)
        }
        // Every account/usage operation enters through this injected fetch boundary.
        let calls = await gate.calls
        XCTAssertEqual(calls, 3)
    }
    func testReportedDurationsMissingValuesAndExpiredResetsInEachLanguage() throws {
        let window = try RPC.decode(RateWindow.self, data: Data(#"{"windowDurationMins":77}"#.utf8))
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            let l = Localizer(language: language)
            XCTAssertTrue(l.windowLabel(window).contains("77"))
            XCTAssertEqual(l.remaining(window), l.text("Unavailable"))
            XCTAssertEqual(TimeFormatting.relative(Date(timeIntervalSince1970: 1), now: Date(), localizer: l), l.text("Reset time passed; awaiting refreshed usage"))
        }
        XCTAssertEqual(AppInfo.officialUsageURL?.absoluteString, "https://chatgpt.com/codex/settings/usage")
        XCTAssertEqual(AppInfo.display(bundle: Bundle(for: LocalizationTests.self)), "QuotaTile dev (local)")
    }
    func testSchedulingRemainsCompletionAnchoredAndIntervalChangeReschedules() async throws {
        let gate = FetchGate(); let clock = UsageStoreTests.Clock()
        let store = try isolatedUsageStore(gate, testCase: self, clock: clock)
        defer { store.shutdown() }
        store.refresh(); await gate.waitForStart()
        clock.advance(20)
        await gate.finish(.success(try UsageStoreTests().snapshot(clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
        for interval in [1, 5, 15, 30] {
            store.interval = interval
            XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(Double(interval * 60)))
        }
        let count = await gate.calls; XCTAssertEqual(count, 1)
    }
}
