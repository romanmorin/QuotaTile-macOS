import XCTest
import SwiftUI
@testable import CodexCore
@testable import CodexUsage

@MainActor final class UsageViewTests: XCTestCase {
    func testUnfilledRailSeparatesFromBothBackgroundsAndKeepsTheFill() throws {
        for dark in [false, true] {
            var separations = [CGFloat]()
            var fills = [NSColor]()
            for options in [UsageAccessibility(), UsageAccessibility(reduceTransparency: true),
                            UsageAccessibility(increaseContrast: true)] {
                let rail = UsageProgressRail(remaining: 50, accessibilityText: "50%")
                    .frame(width: 160).padding(10)
                    .background(dark ? Color.black : Color.white)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.usageAccessibility, options)
                let host = NSHostingView(rootView: rail)
                host.frame.size = host.fittingSize
                let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                func sample(_ x: Int) throws -> NSColor {
                    try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
                }
                let background = try sample(2)
                let track = try sample(bitmap.pixelsWide * 3 / 4)
                separations.append(abs(track.greenComponent - background.greenComponent))
                fills.append(try sample(bitmap.pixelsWide / 4))
                withExtendedLifetime(window) {}
            }
            XCTAssertGreaterThan(separations[0], 0.12)
            XCTAssertGreaterThanOrEqual(separations[1], separations[0])
            XCTAssertGreaterThan(separations[2], separations[0])
            XCTAssertEqual(fills[0], fills[1])
            XCTAssertEqual(fills[0], fills[2])
        }
    }

    func testAvailableResetsKeepZeroSeparateFromMissingAndFromTheBalance() throws {
        let english = Localizer(language: .en)
        func summary(_ json: String) throws -> ResetCredits? {
            try JSONDecoder().decode(UsageResponse.self, from: Data(json.utf8)).rateLimitResetCredits
        }
        for json in [#"{"rateLimits":{"credits":{"hasCredits":true,"balance":"42"}}}"#,
                     #"{"rateLimitResetCredits":null}"#, #"{"rateLimitResetCredits":{}}"#,
                     #"{"rateLimitResetCredits":{"availableCount":null}}"#] {
            XCTAssertNil(english.availableResets(try summary(json)))
        }
        for count in [0, 1, 2, 12345] {
            let value = try summary(#"{"rateLimitResetCredits":{"availableCount":\#(count)}}"#)
            for language in AppLanguage.allCases where language != .system {
                let localizer = Localizer(language: language)
                let label = try XCTUnwrap(localizer.availableResets(value))
                let number = count.formatted(.number.locale(localizer.locale))
                XCTAssertEqual(label.components(separatedBy: number).count, 2, label)
                XCTAssertFalse(label.contains("%@"))
                if language == .en {
                    XCTAssertEqual(label, "Available usage limit resets: \(count == 12345 ? "12,345" : String(count))")
                }
            }
        }
    }

    func testCreditRowShowsOneEnglishPhraseWithoutRounding() throws {
        let long = String(repeating: "123", count: 135) + ".987654321"
        let groupedLong = Array(repeating: "123", count: 135).joined(separator: ",") + ".987654321"
        let tiny = "0." + String(repeating: "0", count: 60) + "7"
        let examples = [
            ("2468.00000000000", "2,468 credits remaining"), ("2468.2500", "2,468.25 credits remaining"),
            ("1", "1 credit remaining"), ("1.000", "1 credit remaining"), ("001.0200", "001.02 credits remaining"),
            ("+42.005600", "+42.0056 credits remaining"), ("-0.00", "-0 credits remaining"),
            ("0", "0 credits remaining"), ("1200", "1,200 credits remaining"),
            (long + "0000", groupedLong + " credits remaining"), (tiny + "00", tiny + " credits remaining")
        ]
        for (balance, expected) in examples {
            let credits = try fixtureCredits(balance)
            let row = UsageDataView.creditRowText(credits, localizer: Localizer(language: .en))
            XCTAssertEqual(row.label, expected)
            XCTAssertNil(row.detail, "A numeric balance must appear in only one phrase")
            XCTAssertEqual(credits.balance, balance)
        }
    }

    func testCreditRowPreservesOpaqueUnlimitedAvailableAndHiddenStates() throws {
        let english = Localizer(language: .en)
        for balance in ["", "unavailable", "1.20e3", " 12.300 ", "2,468.00", "12,3400", "sample 12.3400",
                        "١٢.٣٠", ".2500", "2468.", "12.4.00", "-.00"] {
            let row = UsageDataView.creditRowText(try fixtureCredits(balance), localizer: english)
            XCTAssertEqual(row.label, "Credits")
            XCTAssertEqual(row.detail, balance)
        }
        let unlimited = try JSONDecoder().decode(Credits.self, from: Data(#"{"hasCredits":false,"unlimited":true,"balance":"42.00"}"#.utf8))
        let missing = try JSONDecoder().decode(Credits.self, from: Data(#"{"hasCredits":true,"balance":null}"#.utf8))
        let hidden = try JSONDecoder().decode(Credits.self, from: Data(#"{"hasCredits":false,"balance":"42.00"}"#.utf8))
        XCTAssertTrue(unlimited.visible)
        let unlimitedRow = UsageDataView.creditRowText(unlimited, localizer: Localizer(language: .de))
        XCTAssertEqual(unlimitedRow.label, "Credits")
        XCTAssertEqual(unlimitedRow.detail, "Unbegrenzt")
        XCTAssertTrue(missing.visible)
        let missingRow = UsageDataView.creditRowText(missing, localizer: Localizer(language: .de))
        XCTAssertEqual(missingRow.label, "Credits")
        XCTAssertEqual(missingRow.detail, "Verfügbar")
        XCTAssertFalse(hidden.visible)
    }

    func testCreditRowLocalizesEverySupportedLanguageAndRespectsRegionalGrouping() throws {
        let balance = try fixtureCredits("12345.2500")
        let single = try fixtureCredits("1.000")
        let expectations: [(AppLanguage, String, String)] = [
            (.en, "12,345.25 credits remaining", "1 credit remaining"),
            (.de, "Guthaben von 12.345,25 Credits", "Guthaben von 1 Credit"),
            (.ru, "Остаток кредитов: 12\u{00a0}345,25", "Остался 1 кредит"),
            (.uk, "Залишок кредитів: 12\u{00a0}345,25", "Залишився 1 кредит"),
            (.es, "Quedan 12.345,25 créditos", "Queda 1 crédito"),
            (.it, "Rimangono 12.345,25 crediti", "Rimane 1 credito"),
            (.fr, "Crédits restants\u{00a0}: 12\u{202f}345,25", "1 crédit restant"),
            (.tr, "12.345,25 kredi kaldı", "1 kredi kaldı"),
            (.ptBR, "Restam 12.345,25 créditos", "Resta 1 crédito"),
            (.zhHans, "剩余 12,345.25 点", "剩余 1 点"),
            (.zhHant, "剩餘 12,345.25 點", "剩餘 1 點"),
            (.id, "Tersisa 12.345,25 kredit", "Tersisa 1 kredit"),
            (.vi, "Còn 12.345,25 tín dụng", "Còn 1 tín dụng"),
            (.ja, "残り 12,345.25 クレジット", "残り 1 クレジット"),
            (.ko, "12,345.25 크레딧 남음", "1 크레딧 남음")
        ]
        XCTAssertEqual(Set(expectations.map { $0.0 }), Set(AppLanguage.allCases.filter { $0 != .system }))
        for (language, plural, singular) in expectations {
            let localizer = Localizer(language: language)
            XCTAssertEqual(UsageDataView.creditRowText(balance, localizer: localizer).label, plural)
            XCTAssertEqual(UsageDataView.creditRowText(single, localizer: localizer).label, singular)
        }
        let india = Localizer(language: .system, preferredLanguages: ["en-IN"], formattingLocale: Locale(identifier: "en_IN"))
        let spanish = Localizer(language: .system, preferredLanguages: ["es-ES"], formattingLocale: Locale(identifier: "es_ES"))
        XCTAssertEqual(india.creditsRemaining("1234567.2500"), "12,34,567.25 credits remaining")
        XCTAssertEqual(spanish.creditsRemaining("2468.2500"), "Quedan 2468,25 créditos")
    }

    func testGermanBalanceKeepsPrecisionWithoutPromisingAvailability() throws {
        let german = Localizer(language: .de, formattingLocale: Locale(identifier: "de_DE"))
        for (raw, expected) in [
            ("1.000", "Guthaben von 1 Credit"),
            ("42", "Guthaben von 42 Credits"),
            ("12345.2500", "Guthaben von 12.345,25 Credits"),
            ("0.00000000000000000000700", "Guthaben von 0,000000000000000000007 Credits")
        ] {
            for restricted in [false, true] {
                let row = UsageDataView.creditRowText(try fixtureCredits(raw), localizer: german, restricted: restricted)
                XCTAssertEqual(row.label, expected)
                XCTAssertNil(row.detail)
            }
        }
    }

    func testLocalizedCreditRowsFitTheNativeUsageLayout() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        let snapshot = try UsageStoreTests().snapshot(usageJSON:
            #"{"rateLimits":{"primary":{"usedPercent":26},"credits":{"hasCredits":true,"balance":"123456789012345678901234567890.00000000000000000000700"}}}"#)
        store.refresh()
        await gate.waitForStart()
        await gate.finish(.success(snapshot))
        await store.waitForRefresh()
        for language in AppLanguage.allCases where language != .system {
            store.language = language
            try render(store, name: "credits-\(language.rawValue)", scheme: .light)
        }
    }

    private func fixtureCredits(_ balance: String) throws -> Credits {
        let data = try JSONSerialization.data(withJSONObject: ["hasCredits": true, "balance": balance])
        return try JSONDecoder().decode(Credits.self, from: data)
    }

    func testLightAndDarkLayoutsWithLongMetadataAndMissingFields() async throws {
        let account = try RPC.decode(AccountResponse.self, data: Data(#"{"account":{"type":"chatgpt","planType":"A future subscription plan with a deliberately long descriptive name"}}"#.utf8))
        let usage = try RPC.decode(UsageResponse.self, data: Data(#"{"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":17,"windowDurationMins":300}},"unknown-bucket":{"limitName":"A new allowance with a long name","primary":{"usedPercent":95,"windowDurationMins":77},"secondary":{"usedPercent":30,"windowDurationMins":10080}}}}"#.utf8))
        let snapshot = Snapshot(account: try XCTUnwrap(account.account), usage: usage, fetchedAt: Date(), acquiredAt: .now, executable: "/test", version: "codex-cli test")
        let store = UsageStore(schedulingEnabled: false, fetch: { snapshot })
        store.refresh(); await store.waitForRefresh()
        for scheme in [ColorScheme.light, .dark] {
            try render(store, name: scheme == .light ? "long-light" : "long-dark", scheme: scheme)
        }
    }
    func testLoadingAndErrorLayouts() async throws {
        let gate = FetchGate()
        let store = UsageStore(schedulingEnabled: false, fetch: { try await gate.fetch() })
        store.refresh(); await gate.waitForStart()
        try render(store, name: "loading-light", scheme: .light)
        await gate.finish(.failure(ClientError.unsupported)); await store.waitForRefresh()
        try render(store, name: "error-dark", scheme: .dark)
    }
    func testRefreshingExpiredAndNoWindowLayoutsInBothAppearances() async throws {
        let gate = FetchGate()
        let clock = UsageStoreTests.Clock()
        let store = UsageStore(schedulingEnabled: false, now: { clock.date }, instant: { clock.instant }, fetch: { try await gate.fetch() })
        let account = try RPC.decode(AccountResponse.self, data: Data(#"{"account":{"type":"chatgpt","planType":"future_plan"}}"#.utf8))
        let usage = try RPC.decode(UsageResponse.self, data: Data(#"{"rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":77,"resetsAt":1},"secondary":{"windowDurationMins":300},"credits":{"hasCredits":true,"balance":"12.34"}},"rateLimitResetCredits":{"availableCount":3}}"#.utf8))
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(Snapshot(account: try XCTUnwrap(account.account), usage: usage, fetchedAt: clock.date, acquiredAt: clock.instant, executable: "/test", version: "test")))
        await store.waitForRefresh()
        store.refresh(); await gate.waitForStart()
        for scheme in [ColorScheme.light, .dark] { try render(store, name: "refreshing-\(scheme)", scheme: scheme) }
        clock.advance(3600); store.updateFreshness()
        for scheme in [ColorScheme.light, .dark] { try render(store, name: "expired-\(scheme)", scheme: scheme) }
        let empty = try RPC.decode(UsageResponse.self, data: Data(#"{"rateLimitResetCredits":{"availableCount":3}}"#.utf8))
        await gate.finish(.success(Snapshot(account: try XCTUnwrap(account.account), usage: empty, fetchedAt: clock.date, acquiredAt: clock.instant, executable: "/test", version: "test")))
        await store.waitForRefresh()
        for scheme in [ColorScheme.light, .dark] { try render(store, name: "no-windows-\(scheme)", scheme: scheme) }
    }
    func testStatusItemWidthBoundForLocalizedPercentages() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let appearance = MenuAppearance()
        for locale in ["en_US", "de_DE", "fr_FR", "ar"] {
            let title = [100.0, 100].map { UsageFormatting.percent($0, locale: Locale(identifier: locale)) }.joined(separator: " · ")
            for showIcon in [true, false] {
                MenuRenderer.update(item, title: title, showIcon: showIcon, appearance: appearance, systemOverride: true)
                XCTAssertLessThanOrEqual(item.length, 160)
                XCTAssertGreaterThanOrEqual(item.length, 32)
            }
        }
    }
    func testPlanPresentationPreservesReturnedLimitsInEveryLanguage() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        // Supported wire values, followed by an explicitly synthetic future identifier.
        let plans = ["free", "go", "plus", "pro", "prolite", "promax", "team",
                     "self_serve_business_prolite", "self_serve_business_usage_based", "business", "ent26",
                     "enterprise_cbp_automation", "enterprise_cbp_usage_based", "enterprise",
                     "edu", "edu_plus", "edu_pro", "unknown", "synthetic_future_plan"]
        let payloads = [
            #"{"rateLimits":null}"#,
            #"{"rateLimits":{"secondary":{"usedPercent":17,"windowDurationMins":77}}}"#,
            #"{"rateLimits":{"primary":{"usedPercent":80,"windowDurationMins":300},"secondary":{"usedPercent":91,"windowDurationMins":10080}}}"#,
            #"{"rateLimits":{"credits":{"hasCredits":true,"balance":"synthetic-credit"}}}"#,
            #"{"rateLimitResetCredits":{"availableCount":2}}"#,
            #"{"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":100,"windowDurationMins":300}},"extra":{"primary":{"usedPercent":30,"windowDurationMins":77},"secondary":{"windowDurationMins":10080}}},"futureField":true}"#
        ]
        let bar = TouchBarUsageHost(store: store)
        bar.frame.size = NSSize(width: 844, height: 30)
        for language in [AppLanguage.en, .de, .ru] {
            store.language = language
            for (index, plan) in plans.enumerated() {
                let snapshot = try UsageStoreTests().snapshot(plan: plan, usageJSON: payloads[index % payloads.count])
                store.refresh(); await gate.waitForStart()
                await gate.finish(.success(snapshot)); await store.waitForRefresh()
                XCTAssertEqual(store.visibleSnapshot?.account.planType, plan)
                XCTAssertEqual(store.planTitle, store.localizer.planTitle(plan))
                XCTAssertNotNil(store.lastVerifiedAt)
                let expected = snapshot.usage.main?.windows.map { $0.remaining.map { store.localizer.percent($0) } ?? "—" } ?? []
                XCTAssertEqual(store.menuTitle, expected.isEmpty ? "—" : expected.joined(separator: " · "))
                bar.updateContent(); bar.layoutSubtreeIfNeeded()
                for value in expected where value != "—" {
                    XCTAssertTrue(bar.accessibilityLabel()?.contains(value) == true)
                }
                let panel = UsagePresentationController(store: store, settings: {})
                let window = NSWindow(contentViewController: panel)
                window.setContentSize(panel.preferredContentSize)
                XCTAssertEqual(panel.view.bounds.width, 360)
                XCTAssertLessThanOrEqual(panel.view.bounds.height, 620)
                try render(store, name: "plan-\(plan)-\(language.rawValue)", scheme: .light)
            }
            XCTAssertEqual(store.localizer.planTitle("pro"), "Pro")
            XCTAssertEqual(store.localizer.planTitle("prolite"), "Pro")
            XCTAssertEqual(store.localizer.planTitle("promax"), "Pro (Max)")
            XCTAssertEqual(store.localizer.planTitle("unknown"), store.text("Unknown plan"))
            XCTAssertEqual(store.localizer.planTitle(nil), store.text("Unknown plan"))
            XCTAssertEqual(store.localizer.planTitle("synthetic_future_plan"), "synthetic_future_plan")
        }
    }
    private func render(_ store: UsageStore, name: String, scheme: ColorScheme) throws {
        let view = UsageView(store: store, settings: {})
            .environment(\.colorScheme, scheme)
            .background(scheme == .dark ? Color.black : Color.white)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, 360, accuracy: 1)
        XCTAssertGreaterThan(host.bounds.height, 100)
        XCTAssertLessThan(host.bounds.height, 1200)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["CODEX_USAGE_RENDER_REVIEW"] {
            let destination = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: destination.appendingPathComponent(name + ".png"))
        }
    }
}
